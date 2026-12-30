#if os(macOS)
import CSQLite
import Darwin
import Foundation
import Synchronization
@testable import TrainerCore

/// Replay individual stages against known-good synthetic records. No recovery
/// path or writes here. A decoder's input blobs are held outside its interval.
/// SQL probes materialize those blobs, unlike the streaming production reader.
struct StartupDecoding {
    let label: String

    static func run(file: URL, label: String) throws {
        let probe = Self(label: label)
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            guard try db.number("PRAGMA user_version") == LocalStore.schemaVersion, let data = try db.practiceData(),
                  let lengths = try JSONDecoder().decode(Practice.self, from: data).historyLengths,
                  lengths.count == 4 else { throw PracticeParts.failure }
            try probe.journal(db, "attempts", lengths[0], Attempt.self)
            try probe.journal(db, "observations", lengths[1], TrainingObservation.self)
            if label == "superseded" { return }
            // Attempt itself is one reference. Its Storage allocates space for
            // these inline Fields even when the corresponding options are nil.
            print("startup-stride \(label) pair=\(MemoryLayout<PairAssignment?>.stride) " +
                  "assessment=\(MemoryLayout<Assessment?>.stride) puzzle=\(MemoryLayout<PuzzleResult?>.stride) " +
                  "mixed=\(MemoryLayout<MixedAttempt?>.stride) review=\(MemoryLayout<ReviewedMove>.stride) " +
                  "observation=\(MemoryLayout<TrainingObservation>.stride)")
            try probe.games(db)
            try probe.analyses(db)
            try probe.reminders(db)
        }
    }

    private func measure<T: Collection>(_ name: String, bytes: Int = 0, _ body: () throws -> T) throws -> T {
        @Sendable func heap() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return stats.size_in_use
        }
        func time(_ clock: clockid_t) -> Double { Double(clock_gettime_nsec_np(clock)) / 1e6 }
        var elapsed = [Double](), cpu = [Double](), peak = [Int](), retained = [Int]()
        let expected = try body().count // Warm the codec, page cache and worker pool.
        for pass in 1...21 {
            try Task.checkCancellation()
            let high = Mutex(0)
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now(), repeating: .milliseconds(2))
            timer.setEventHandler { @Sendable in
                let current = heap()
                high.withLock { $0 = max($0, current) }
            }
            timer.resume()
            defer { timer.cancel() }
            let baseline = heap()
            let startCPU = time(CLOCK_PROCESS_CPUTIME_ID), start = time(CLOCK_MONOTONIC)
            let result = try body()
            let wall = time(CLOCK_MONOTONIC) - start, process = time(CLOCK_PROCESS_CPUTIME_ID) - startCPU
            let live = heap() - baseline
            let maximum = max(0, live, high.withLock { $0 } - baseline)
            guard result.count == expected else { throw PracticeParts.failure }
            elapsed.append(wall)
            cpu.append(process)
            retained.append(live)
            peak.append(maximum)
            if pass == 21 {
                print("startup-probe \(label) \(name) n=21 median=\(elapsed.sorted()[10]) p95=\(elapsed.sorted()[19]) " +
                      "cpu=\(cpu.sorted()[10]) peak=\(peak.sorted()[10]) retained=\(retained.sorted()[10]) " +
                      "rows=\(expected) bytes=\(bytes)")
                return result
            }
        }
        throw PracticeParts.failure
    }

    private func games(_ db: Connection) throws {
        let blobs = try measure("games.sql") {
            var rows = [Data]()
            try db.query("SELECT record FROM games ORDER BY rowid DESC") { rows.append($0) }
            return rows
        }
        let records = try measure("games.json", bytes: blobs.reduce(0) { $0 + $1.count }) {
            try decode(blobs, StoredGame.self)
        }
        // Primary PGN only. Use the replay stage in Library.validated to include
        // provider checks and the independent parse of any differing sync PGN.
        let games = try measure("games.replay") {
            let parsed = try Library.validationMap(records, workers: Library.validationWorkers) { record -> LibraryGame? in
                let result = PGN.parse(record.raw)
                guard result.errors.isEmpty, result.games.count == 1, var game = result.games.first,
                      game.id == record.id else { return nil }
                game.archive = record.archive
                game.sync = record.sync
                return LibraryGame(game: game, side: record.side, imported: record.imported)
            }
            var games = [LibraryGame]()
            for item in parsed {
                guard let item else { throw PracticeParts.failure }
                games.append(item)
            }
            return games
        }
        _ = try measure("games.index") { games.indexed }
        // Position and RustBoard are inline values. Capacity includes spare
        // elements, excludes buffer headers, and is contained in games.replay.
        let count = games.reduce(0) { $0 + $1.game.positions.count }
        let capacity = games.reduce(0) { $0 + $1.game.positions.capacity }
        let matching = records.filter { $0.sync?.raw == $0.raw }
        let repeatedBytes = matching.reduce(0) { $0 + $1.raw.count }
        print("startup-positions \(label) count=\(count) capacity=\(capacity) stride=\(MemoryLayout<Position>.stride) " +
              "samePGN=\(matching.count) sameBytes=\(repeatedBytes)")
    }

    private func analyses(_ db: Connection) throws {
        let blobs = try measure("analyses.sql") {
            var rows = [Data]()
            try db.query("SELECT record FROM game_analysis") { rows.append($0) }
            return rows
        }
        let jobs = try measure("analyses.json", bytes: blobs.reduce(0) { $0 + $1.count }) {
            try decode(blobs, GameAnalysis.self, workers: Library.validationWorkers, batch: 8)
        }
        _ = try measure("analyses.index") {
            var result = [String: GameAnalysis]()
            for job in jobs { result[job.gameID] = job }
            return result
        }
    }

    private func reminders(_ db: Connection) throws {
        let blobs = try measure("reminders.sql") {
            var rows = [(String, Data)]()
            try db.records("SELECT id, record FROM reminders") { rows.append(($0, $1)) }
            return rows
        }
        _ = try measure("reminders.json+index", bytes: blobs.reduce(0) { $0 + $1.1.count }) {
            var schedule = [Exercise: Practice.Reminder]()
            let decoder = JSONDecoder()
            for (key, value) in blobs {
                let row = try decoder.decode(PracticeParts.ReminderRow.self, from: value)
                guard key == PracticeParts.ReminderRow.key(row.exercise),
                      schedule.updateValue(row.reminder, forKey: row.exercise) == nil else { throw PracticeParts.failure }
            }
            return schedule
        }
    }

    private func journal<T: Codable & Sendable & Equatable>(_ db: Connection, _ table: String, _ count: Int,
                                                           _ type: T.Type) throws {
        func query(_ variant: String, _ sql: String) throws -> [Data] {
            try db.statement("EXPLAIN QUERY PLAN " + sql) { statement in
                while sqlite3_step(statement) == SQLITE_ROW {
                    print("startup-plan \(label) \(table).\(variant) \(String(cString: sqlite3_column_text(statement, 3)))")
                }
            }
            return try measure("\(table).\(variant)") {
                try db.statement(sql) { statement in
                    var rows = [Data]()
                    while true {
                        let status = sqlite3_step(statement)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, sqlite3_column_int64(statement, 0) == Int64(rows.count),
                              let data = sqlite3_column_blob(statement, 1) else { throw db.failure }
                        rows.append(Data(bytes: data, count: Int(sqlite3_column_bytes(statement, 1))))
                    }
                    guard rows.count == count else { throw PracticeParts.failure }
                    return rows
                }
            }
        }
        let blobs = try query("current", """
            SELECT slot, record FROM \(table) AS h
            WHERE slot < \(count) AND seq = (SELECT max(seq) FROM \(table) WHERE slot = h.slot)
            ORDER BY slot
            """)
        if label == "medium" || label == "superseded" {
            let grouped = try query("grouped", """
                SELECT latest.slot, h.record FROM
                    (SELECT slot, max(seq) AS seq FROM \(table) WHERE slot < \(count) GROUP BY slot) AS latest
                JOIN \(table) AS h ON h.seq = latest.seq ORDER BY latest.slot
                """)
            guard grouped == blobs else { throw PracticeParts.failure }
        }
        if label == "superseded" { return }

        let bytes = blobs.reduce(0) { $0 + $1.count }
        let reference = try measure("\(table).json", bytes: bytes) { try decode(blobs, type) }
        guard label == "medium" else { return }
        let reserved = try measure("\(table).reserved", bytes: bytes) { try decode(blobs, type, reserve: true) }
        guard reserved == reference else { throw PracticeParts.failure }
        for (workers, batch) in [(2, 128), (4, 128), (6, 128), (6, 8)] {
            let result = try measure("\(table).json-\(workers)x\(batch)", bytes: bytes) {
                try decode(blobs, type, workers: workers, batch: batch)
            }
            guard result == reference else { throw PracticeParts.failure }
        }
        // Compare decoders only. Encoding and conversion costs are excluded.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let binary = try reference.map { try encoder.encode($0) }
        let decoded = try measure("\(table).plist", bytes: binary.reduce(0) { $0 + $1.count }) {
            var values = [T]()
            let decoder = PropertyListDecoder()
            for data in binary { values.append(try decoder.decode(type, from: data)) }
            return values
        }
        guard decoded == reference else { throw PracticeParts.failure }
    }

    /// Keep ordering and independent row decodes. Bound each join to one
    /// slice per worker, like the production analysis path. No SQLite calls
    /// on workers. Damaged inputs fail the experiment.
    private func decode<T: Decodable & Sendable>(_ rows: [Data], _ type: T.Type,
                                                workers: Int = 1, batch: Int = 128, reserve: Bool = false) throws -> [T] {
        var values = [T]()
        if reserve { values.reserveCapacity(rows.count) }
        if workers == 1 {
            let decoder = JSONDecoder()
            for data in rows { values.append(try decoder.decode(type, from: data)) }
            return values
        }
        for start in stride(from: 0, to: rows.count, by: workers * batch) {
            let end = min(start + workers * batch, rows.count)
            let slices = stride(from: start, to: end, by: batch).map { rows[$0..<min($0 + batch, end)] }
            let decoded = try Library.validationMap(slices, workers: workers) { slice in
                let decoder = JSONDecoder()
                return slice.map { try? decoder.decode(T.self, from: $0) }
            }
            for chunk in decoded {
                for value in chunk {
                    guard let value else { throw PracticeParts.failure }
                    values.append(value)
                }
            }
        }
        return values
    }
}
#endif
