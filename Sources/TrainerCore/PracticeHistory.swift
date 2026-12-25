import Foundation
import CSQLite

/// The practice row holds the current session, schedules and lengths. These
/// journals append only changed slots, including late grades and corrections.
/// Shrinking a list removes its tail logically. Reuse appends a newer version.
struct PracticeHistory {
    let old: Practice
    let new: Practice

    enum Table: String, CaseIterable {
        case attempts, observations, thoughts = "thinking_history"
    }

    static func migrate(_ db: Connection, from version: Int) throws {
        try db.run("CREATE TABLE IF NOT EXISTS studies (slot INTEGER PRIMARY KEY, id TEXT NOT NULL, record BLOB NOT NULL)")
        if version < 15 {
            for table in Table.allCases {
                let name = table.rawValue
                try db.run("CREATE TABLE \(name) (seq INTEGER PRIMARY KEY, slot INTEGER NOT NULL, record BLOB NOT NULL)")
                try db.run("CREATE INDEX \(name)_latest ON \(name)(slot, seq DESC)")
            }
        }
        let saved = try db.practiceData()
        guard let saved, let practice = try? JSONDecoder().decode(Practice.self, from: saved) else { return }
        let history = PracticeHistory(old: Practice(), new: practice)
        if version < 15 {
            try history.write(db)
        } else if practice.historyLengths?.count == Table.allCases.count {
            // The previous head already points to journals. Its empty arrays
            // must not reset their lengths or append a second version.
            try history.writeHead(practice, db)
        }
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
        try PracticeHistory(old: Practice(), new: practice).write(db)
    }

    func write(_ db: Connection) throws {
        let encoder = JSONEncoder()
        func append<T: Encodable & Equatable>(_ table: Table, _ before: [T], _ after: [T]) throws {
            try changed(before, after) { i, value in
                try db.run("INSERT INTO \(table.rawValue)(slot,record) VALUES (\(i),?)", data: encoder.encode(value))
            }
        }
        try append(.attempts, old.attempts, new.attempts)
        try append(.observations, old.measurements?.records ?? [], new.measurements?.records ?? [])
        try append(.thoughts, old.thoughts, new.thoughts)
        var head = new
        head.historyLengths = [new.attempts.count, new.measurements?.records.count ?? 0, new.thoughts.count]
        head.attempts = []
        head.measurements?.records = []
        head.thinkingHistory = nil
        try writeHead(head, db)
    }

    // Keep just the current version of each study. Retaining every edit
    // would duplicate the original PGN and returned analyses on every save.
    private func writeHead(_ practice: Practice, _ db: Connection) throws {
        let encoder = JSONEncoder()
        let studies = practice.studies
        try changed(old.studies, studies) { slot, study in
            try db.run("INSERT OR REPLACE INTO studies VALUES (\(slot), ?, ?)",
                       key: study.id.uuidString, data: encoder.encode(study))
        }
        if old.studies.count > studies.count {
            try db.run("DELETE FROM studies WHERE slot >= \(studies.count)")
        }
        var head = practice
        head.historyLengths?.append(studies.count)
        head.notebook = nil
        try db.run("INSERT OR REPLACE INTO practice VALUES (1,?)", data: encoder.encode(head))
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
        func read<T: Decodable>(_ table: Table, count: Int) throws -> [T] {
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
            try db.statement(sql) { statement in
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, sqlite3_column_int64(statement, 0) == Int64(expected) else { throw failure }
                    expected += 1
                    let count = Int(sqlite3_column_bytes(statement, 1))
                    let data = sqlite3_column_blob(statement, 1).map { Data(bytes: $0, count: count) } ?? Data()
                    if let value = try? decoder.decode(T.self, from: data) {
                        rows.append(value)
                        if document != nil { original.append(try JSONSerialization.jsonObject(with: data)) }
                    } else if !recover || sqlite3_errcode(db.handle) == SQLITE_NOMEM { throw failure }
                }
            }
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
            document.removeValue(forKey: "historyLengths")
            var data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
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
