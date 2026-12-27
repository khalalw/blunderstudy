import Foundation
import CSQLite

/// The practice row holds the current session, metadata and lengths. These
/// journals append only changed slots, including late grades and corrections.
/// Shrinking a list removes its tail logically. Reuse appends a newer version.
struct PracticeHistory {
    let old: Practice
    let new: Practice

    enum Table: String, CaseIterable {
        case attempts, observations, thoughts = "thinking_history"
    }

    static func migrate(_ db: Connection, from version: Int, practice: Practice?, previous: Practice) throws {
        try PracticeParts.create(db, from: version)
        if version < 23 {
            try db.run("CREATE TABLE IF NOT EXISTS studies (slot INTEGER PRIMARY KEY, id TEXT NOT NULL, record BLOB NOT NULL)")
        }
        if version < 15 {
            for table in Table.allCases {
                let name = table.rawValue
                try db.run("CREATE TABLE \(name) (seq INTEGER PRIMARY KEY, slot INTEGER NOT NULL, record BLOB NOT NULL)")
                try db.run("CREATE INDEX \(name)_latest ON \(name)(slot, seq DESC)")
            }
        }
        guard let practice else { return }
        var expected = practice
        let history = PracticeHistory(old: Practice(), new: practice)
        if version >= 27 {
            // Keep the validated split, journal lengths and original sequence numbers.
            expected = previous
            if version == 27 {
                expected.mixedViews = practice.mixedViews
                expected.measurements = practice.measurements
            }
            expected.reminders = practice.reminders
            try PracticeHistory(old: previous, new: expected).writeHead(expected, db, initial: false, migrating: true)
        } else if try PracticeParts.present(db) {
            // Never overwrite a partially populated split or merge it with inline data.
            var restored = practice
            try PracticeParts.restore(db, into: &restored, recover: true)
            return
        } else if version < 15 {
            expected = head(practice)
            try history.write(db, initial: true)
        } else {
            // Migrate only the inline values. The existing journal and study
            // lengths must survive even though the corresponding arrays are empty.
            if version < 23, expected.historyLengths?.count == Table.allCases.count {
                try history.writeStudies(db)
                expected.historyLengths?.append(practice.studies.count)
                expected.notebook = nil
            }
            guard expected.historyLengths?.count == 4, expected.notebook == nil else { throw PracticeParts.failure }
            try history.writeHead(expected, db, initial: true)
        }
        // Compare the reconstructed head before committing. Even invalid but
        // decodable records must survive unchanged for subsequent isolation.
        guard let bytes = try db.practiceData(),
              var restored = try? JSONDecoder().decode(Practice.self, from: bytes) else { throw PracticeParts.failure }
        try PracticeParts.restore(db, into: &restored, recover: true)
        guard restored == expected else { throw PracticeParts.failure }
    }

    private func changed<T: Equatable>(_ before: [T], _ after: [T], write: (Int, T) throws -> Void) rethrows {
        if after.isEmpty { return }
        if before.count == after.count && before.withUnsafeBufferPointer({ a in
            after.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress }
        }) { return }
        for i in after.indices where i >= before.count || before[i] != after[i] {
            try write(i, after[i])
        }
    }

    // Full imports and recovery have no reliable previous slot mapping.
    static func replace(_ practice: Practice, in db: Connection) throws {
        try db.run("DELETE FROM studies")
        for table in PracticeParts.tables { try db.run("DELETE FROM \(table)") }
        try PracticeHistory(old: Practice(), new: practice).write(db, initial: true)
    }

    func write(_ db: Connection) throws {
        let initial = try db.number("SELECT EXISTS(SELECT 1 FROM practice)") == 0
        if initial {
            guard old == Practice(), try !PracticeParts.present(db) else { throw PracticeParts.failure }
        } else {
            guard try db.number("SELECT count(*) FROM practice_parts") == 1 else { throw PracticeParts.failure }
        }
        try write(db, initial: initial)
    }

    private func write(_ db: Connection, initial: Bool) throws {
        let encoder = JSONEncoder()
        func append<T: Encodable & Equatable>(_ table: Table, _ before: [T], _ after: [T]) throws {
            try changed(before, after) { i, value in
                try db.run("INSERT INTO \(table.rawValue)(slot,record) VALUES (\(i),?)", data: encoder.encode(value))
            }
        }
        try append(.attempts, old.attempts, new.attempts)
        try append(.observations, old.measurements?.records ?? [], new.measurements?.records ?? [])
        try append(.thoughts, old.thoughts, new.thoughts)
        try writeStudies(db)
        try writeHead(Self.head(new), db, initial: initial)
    }

    private static func head(_ value: Practice) -> Practice {
        var head = value
        head.historyLengths = [value.attempts.count, value.measurements?.records.count ?? 0,
                               value.thoughts.count, value.studies.count]
        head.attempts = []
        head.measurements?.records = []
        head.thinkingHistory = nil
        head.notebook = nil
        return head
    }

    // Keep just the current version of each study. Retaining every edit
    // would duplicate the original PGN and returned analyses on every save.
    private func writeStudies(_ db: Connection) throws {
        let encoder = JSONEncoder()
        let studies = new.studies
        try changed(old.studies, studies) { slot, study in
            try db.run("INSERT OR REPLACE INTO studies VALUES (\(slot), ?, ?)",
                       key: study.id.uuidString, data: encoder.encode(study))
        }
        if old.studies.count > studies.count {
            try db.run("DELETE FROM studies WHERE slot >= \(studies.count)")
        }
    }

    private func writeHead(_ practice: Practice, _ db: Connection, initial: Bool, migrating: Bool = false) throws {
        try PracticeParts.write(from: old, to: new, initial: initial, in: db)
        func inline(_ value: Practice) -> Practice {
            var copy = value
            copy.labRecord = nil
            copy.repertoire = nil
            copy.registrations = nil
            copy.skillBaselines = nil
            copy.mixedViews = nil
            copy.measurements?.reveals = []
            copy.reminders = nil
            return copy
        }
        let head = inline(practice)
        if initial || migrating || head != inline(Self.head(old)) {
            try db.run("INSERT OR REPLACE INTO practice VALUES (1,?)", data: JSONEncoder().encode(head))
        }
    }

    static func restore(_ head: Practice, db: Connection, recover: Bool,
                        skipped: inout [String: Int], export: inout Data?) throws -> Practice {
        let failure = StorageError("Practice history is incomplete. No saved records were replaced.")
        guard let lengths = head.historyLengths, lengths.count == 4, lengths.allSatisfy({ $0 >= 0 }),
              head.notebook == nil,
              lengths[1] == 0 || head.measurements != nil else { throw failure }
        // Strict store reads export the logical JSON record. Reuse the stored
        // order of sets and non-string dictionary keys, which encode as arrays.
        // Normal app startup decodes directly and never builds this export.
        var document = try export.map { bytes -> [String: Any] in
            guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw failure }
            return object
        }
        let decoder = JSONDecoder()
        func read<T: Decodable & Sendable>(_ table: Table, count: Int) throws -> [T] {
            guard count > 0 else { return [] }
            let sql = """
                SELECT slot, record FROM \(table.rawValue) AS h
                WHERE slot < \(count) AND seq = (
                    SELECT max(seq) FROM \(table.rawValue) WHERE slot = h.slot
                ) ORDER BY slot
                """
            var rows = [T]()
            var original = [Any]()
            var expected = 0

            // Keep exports, short journals and thinking history on the serial
            // path. Only the caller steps SQLite and checks slot continuity.
            let chunkSize = 128
            let workers = recover && document == nil && table != .thoughts && count > chunkSize
                ? Library.validationWorkers : 0
            let byteLimit = 1024 * 1024
            var batch = [Data]()
            var batchBytes = 0
            func decodeBatch() throws {
                guard !batch.isEmpty else { return }
                let chunks = stride(from: 0, to: batch.count, by: chunkSize).map {
                    batch[$0..<min($0 + chunkSize, batch.count)]
                }
                let decoded = try Library.validationMap(chunks, workers: workers) { chunk in
                    let decoder = JSONDecoder()
                    return chunk.compactMap { try? decoder.decode(T.self, from: $0) }
                }
                // validationMap preserves chunk order. The final count below
                // accounts for every undecodable record across all batches.
                for chunk in decoded { rows.append(contentsOf: chunk) }
                batch.removeAll(keepingCapacity: true)
                batchBytes = 0
            }
            try db.statement(sql) { statement in
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, sqlite3_column_int64(statement, 0) == Int64(expected) else { throw failure }
                    expected += 1
                    let count = Int(sqlite3_column_bytes(statement, 1))
                    // Drain before copying an oversized record and read it alone.
                    if workers > 0 && batchBytes + count > byteLimit {
                        try decodeBatch()
                        try Task.checkCancellation()
                    }
                    let data = sqlite3_column_blob(statement, 1).map { Data(bytes: $0, count: count) } ?? Data()
                    // A failed blob allocation is not a damaged row. Check
                    // before stepping again, while SQLite still has the error.
                    if data.isEmpty && sqlite3_errcode(db.handle) == SQLITE_NOMEM { throw failure }
                    if workers > 0 && count <= byteLimit {
                        batch.append(data)
                        batchBytes += count
                        if batch.count == workers * chunkSize { try decodeBatch() }
                    } else if let value = try? decoder.decode(T.self, from: data) {
                        rows.append(value)
                        if document != nil { original.append(try JSONSerialization.jsonObject(with: data)) }
                    } else if !recover { throw failure }
                }
            }
            try decodeBatch()
            guard expected == count, !rows.isEmpty else { throw failure }
            if count != rows.count { skipped[table.rawValue] = count - rows.count }
            if document != nil {
                switch table {
                case .attempts: document?["attempts"] = original
                case .thoughts: document?["thinkingHistory"] = original
                case .observations:
                    guard var log = document?["measurements"] as? [String: Any] else { throw failure }
                    log["records"] = original
                    document?["measurements"] = log
                }
            }
            return rows
        }
        var result = head
        var fields = try PracticeParts.restore(db, into: &result, recover: recover, exporting: export != nil)
        result.historyLengths = nil
        result.attempts = try read(.attempts, count: lengths[0])
        result.measurements?.records = try read(.observations, count: lengths[1])
        if lengths[2] > 0 { result.thinkingHistory = try read(.thoughts, count: lengths[2]) }
        let count = lengths[3]
        guard try db.number("SELECT EXISTS(SELECT 1 FROM studies WHERE slot < 0 OR slot >= \(count))") == 0 else {
            throw failure
        }
        var studies = [Study]()
        var seen = 0
        try db.records("SELECT id, record FROM studies ORDER BY slot") { id, bytes in
            seen += 1
            if let study = try? decoder.decode(Study.self, from: bytes), study.id.uuidString == id {
                studies.append(study)
            } else if !recover { throw failure }
        }
        // An INTEGER PRIMARY KEY is unique. The range and row count together
        // establish contiguous slots even when one row cannot be decoded.
        guard seen == count, count == 0 || !studies.isEmpty else { throw failure }
        if count > studies.count { skipped["studies"] = count - studies.count }
        if count > 0 { result.notebook = studies }
        if var document {
            func encode(_ object: [String: Any], adding fields: [String]) throws -> Data {
                var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                guard !fields.isEmpty else { return data }
                guard data.count > 2, data.popLast() == UInt8(ascii: "}") else { throw failure }
                data.append(contentsOf: ("," + fields.joined(separator: ",") + "}").utf8)
                return data
            }
            document.removeValue(forKey: "historyLengths")
            if !fields.measurements.isEmpty {
                guard var log = document.removeValue(forKey: "measurements") as? [String: Any] else { throw failure }
                log.removeValue(forKey: "reveals")
                let data = try encode(log, adding: fields.measurements)
                fields.head.append("\"measurements\":" + String(decoding: data, as: UTF8.self))
            }
            var data = try encode(document, adding: fields.head)
            if !studies.isEmpty {
                // JSONSerialization strips leading U+FEFF when reading a
                // string, changing PGN bytes. Keep the notebook in Codable.
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                guard data.count > 2, data.popLast() == UInt8(ascii: "}") else { throw failure }
                data.append(contentsOf: ",\"notebook\":".utf8)
                data.append(try encoder.encode(studies))
                data.append(UInt8(ascii: "}"))
            }
            export = data
        }
        return result
    }
}

extension Connection {
    func practiceData() throws -> Data? {
        var value: Data?
        try query("SELECT record FROM practice WHERE id = 1") { value = $0 }
        return value
    }
}
