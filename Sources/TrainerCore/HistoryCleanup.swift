import Foundation
import CSQLite

/// Offline maintenance only. Never create, migrate or automatically repair the input.
public enum HistoryCleanup {
    public struct Journal: Equatable, Sendable {
        public let name: String
        public let live: Int
        public let inactiveSlots: Int
        public let inactiveRows: Int
        public let superseded: Int
    }

    public struct Report: Equatable, Sendable {
        public let journals: [Journal]
        public let bytes: Int
        public let freePages: Int
        let revision: Int

        public var removable: Int {
            journals.reduce(0) { $0 + $1.inactiveRows + $1.superseded }
        }
    }

    public struct Result: Sendable {
        public let before: Report
        public let after: Report
        public let backup: URL?
    }

    // A maintenance reload must never create a missing library, migrate
    // an older file or isolate a record that just failed verification.
    struct CheckedLibrary: Sendable {
        let report: Report
        let games: [LibraryGame]
        let practice: Practice
        let analyses: [String: GameAnalysis]
        let accounts: SyncAccounts
    }

    public static func inspect(_ file: URL) throws -> Report {
        try checked(file).report
    }

    static func checked(_ file: URL) throws -> CheckedLibrary {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            try db.transaction(readOnly: true, audit)
        }
    }

    public static func compact(_ file: URL, expectedRevision: Int? = nil) throws -> Result {
        let folder = file.deletingLastPathComponent()
        let backup = folder.appendingPathComponent("Before-cleanup-\(UUID().uuidString).sqlite")
        let before = try Connection.open(path: file.path, flags: SQLITE_OPEN_READWRITE) { db -> Report in
            let report = try db.transaction { db in
                let report = try audit(db).report
                guard expectedRevision == nil || expectedRevision == report.revision else {
                    throw StorageError("The library changed. Review the reloaded library before trying again.")
                }
                guard report.removable > 0 || report.freePages > 0 else { return report }
                let disk = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
                guard let available = disk[.systemFreeSize] as? NSNumber,
                      available.int64Value / 3 >= report.bytes else {
                    throw StorageError("Cleanup needs free space for a backup and two working copies.")
                }
                // Set permissions before SQLite writes any private data.
                try Data().write(to: backup, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                try db.backup(to: backup)
                guard try inspect(backup) == report else {
                    throw StorageError("The rollback copy did not match the library. Cleanup stopped.")
                }
                try prune(db, report: report)
                return report
            }
            // VACUUM cannot run inside the deletion transaction. A retry can
            // reclaim free pages even if the previous process quit here.
            if report.removable > 0 || report.freePages > 0 {
                do { try db.run("VACUUM") } catch {
                    throw StorageError("History was pruned but compaction failed. Keep \(backup.lastPathComponent) and inspect the library for free pages.")
                }
            }
            return report
        }
        if before.removable == 0 && before.freePages == 0 {
            return Result(before: before, after: before, backup: nil)
        }
        guard let after = try? inspect(file), after.revision == before.revision + 1,
              after.removable == 0, after.journals.map(\.live) == before.journals.map(\.live) else {
            throw StorageError("Could not verify the reopened library. Preserve it and \(backup.lastPathComponent) before continuing.")
        }
        return Result(before: before, after: after, backup: backup)
    }

    static func prune(_ db: Connection, report: Report) throws {
        guard try db.number("SELECT revision FROM changes") == report.revision else {
            throw StorageError("Library changed. Inspect it again before cleanup.")
        }
        for journal in report.journals {
            let name = journal.name
            try db.run("""
                DELETE FROM \(name) AS h
                WHERE slot >= \(journal.live) OR EXISTS (
                    SELECT 1 FROM \(name) newer WHERE newer.slot = h.slot AND newer.seq > h.seq
                )
                """)
            guard try db.number("SELECT changes()") == journal.inactiveRows + journal.superseded,
                  try db.number("SELECT count(*) FROM \(name)") == journal.live else {
                throw StorageError("Unexpected history length. Cleanup stopped.")
            }
        }
        try db.run("UPDATE changes SET revision = revision + 1")
        let checked = try audit(db).report
        guard checked.removable == 0, checked.journals.map(\.live) == report.journals.map(\.live) else {
            throw StorageError("Live history did not match. Cleanup stopped.")
        }
    }

    static func audit(_ db: Connection) throws -> CheckedLibrary {
        guard try db.number("PRAGMA user_version") == LocalStore.schemaVersion,
              try db.number("SELECT count(*) FROM changes") == 1,
              try db.number("SELECT count(*) FROM changes WHERE typeof(revision)='integer' AND revision BETWEEN 0 AND \(Int.max - 1)") == 1,
              try db.number("SELECT count(*) FROM sqlite_schema WHERE type='trigger'") == 0,
              try db.number("SELECT count(*) FROM pragma_integrity_check WHERE integrity_check != 'ok'") == 0,
              try db.number("SELECT count(*) FROM pragma_foreign_key_check") == 0 else {
            throw StorageError("This operation requires a healthy, current Blunderstudy library.")
        }
        // Use the app's validation path, but refuse even a single isolated row.
        // A head with no lengths must never turn an existing journal into an empty one.
        let tables = PracticeHistory.Table.allCases
        var lengths = Array(repeating: 0, count: tables.count)
        if let bytes = try db.practiceData() {
            guard let head = try? JSONDecoder().decode(Practice.self, from: bytes),
                  let values = head.historyLengths, values.count == tables.count + 1,
                  head.notebook == nil, !PracticeParts.inline(head),
                  head.attempts.isEmpty, head.thoughts.isEmpty, head.measurements?.records.isEmpty != false else {
                throw StorageError("Missing or inconsistent practice history lengths.")
            }
            // The final count belongs to current studies. The snapshot
            // validates them, but they have no obsolete versions to prune.
            lengths = Array(values.prefix(tables.count))
        }
        var snapshot = try LocalStore.snapshot(db, recover: true)
        let (games, practice, analyses, accounts) = try Library.validated(&snapshot)
        let index = games.indexed
        guard snapshot.failureCount == 0, snapshot.protected.isEmpty,
              practice.reviewList.allSatisfy({ Decision($0, library: index) != nil }),
              practice.attempts.allSatisfy({ attempt in
                  guard let board = Decision(attempt.exercise, library: index)?.position else { return false }
                  guard let move = attempt.uci else { return attempt.hint != nil }
                  return board.parse(move)?.uci == move
              }),
              lengths == [practice.attempts.count, practice.measurements?.records.count ?? 0, practice.thoughts.count] else {
            throw StorageError("Library validation failed. Damaged records cannot be repaired or removed here.")
        }
        let journals = try zip(tables, lengths).map { table, count in
            let name = table.rawValue
            guard try db.number("SELECT EXISTS(SELECT 1 FROM \(name) WHERE typeof(slot) != 'integer' OR slot < 0)") == 0 else {
                throw StorageError("Invalid practice slot.")
            }
            let inactive = try db.number("SELECT count(*) FROM \(name) WHERE slot >= \(count)")
            let slots = try db.number("SELECT count(DISTINCT slot) FROM \(name) WHERE slot >= \(count)")
            let total = try db.number("SELECT count(*) FROM \(name)")
            return Journal(name: name, live: count, inactiveSlots: slots, inactiveRows: inactive,
                           superseded: total - inactive - count)
        }
        let bytes = try db.number("PRAGMA page_count") * db.number("PRAGMA page_size")
        let report = try Report(journals: journals, bytes: bytes,
                                freePages: db.number("PRAGMA freelist_count"), revision: snapshot.revision)
        return CheckedLibrary(report: report, games: games, practice: practice, analyses: analyses, accounts: accounts)
    }
}
