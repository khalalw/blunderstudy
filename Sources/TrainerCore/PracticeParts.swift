import Foundation

/// One small manifest per practice head. An absent collection and an empty one
/// are distinct. Counts detect missing rows even when deletion left sequence gaps.
struct PracticeParts: Codable, Equatable {
    let hasLab: Bool
    let current: UUID?
    let runs: Int
    let views: Int?
    let cards: Int
    let entries: Int?
    let scans: [String: LabScan]?
    let deferred: [LabSource: Date]?
    let baselines: Int?
    let replies: Int?
    let registrations: Int?
    let skills: Int?
    let mixedViews: Int?
    let reveals: Int?
    let reminders: Int?

    init(_ practice: Practice) {
        let lab = practice.lab
        hasLab = practice.labRecord != nil
        current = lab.current?.id
        runs = lab.history.count
        views = lab.views?.count
        cards = lab.cards.count
        entries = lab.catalog?.entries.count
        scans = lab.catalog?.scans
        deferred = lab.catalog?.deferred
        baselines = lab.baselines?.count
        replies = practice.repertoire?.count
        registrations = practice.registrations?.count
        skills = practice.skillBaselines?.count
        mixedViews = practice.mixedViews?.count
        reveals = practice.measurements?.reveals.count
        reminders = practice.reminders?.count
    }

    static let reviewTables = ["mixed_views", "reveals"]
    static let ordered = ["lab_runs", "lab_views", "lab_entries", "lab_baselines", "registrations", "skill_baselines"] + reviewTables
    static let keyed = ["lab_cards", "repertoire", "reminders"]
    static let singletons = ["lab_current", "practice_parts"]
    static let tables = ordered + keyed + singletons
    static let failure = StorageError("Saved practice data is missing or damaged. No records were reset.")

    private static func exists(_ table: String, in version: Int) -> Bool {
        if table == "reminders" { return version >= 29 }
        if reviewTables.contains(table) { return version >= 28 }
        return version >= 27
    }

    static func create(_ db: Connection, from version: Int) throws {
        for table in ordered where !exists(table, in: version) {
            try db.run("CREATE TABLE IF NOT EXISTS \(table) (seq INTEGER PRIMARY KEY CHECK(seq > 0), record BLOB NOT NULL)")
        }
        for table in keyed where !exists(table, in: version) {
            try db.run("CREATE TABLE IF NOT EXISTS \(table) (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL)")
        }
        for table in singletons where !exists(table, in: version) {
            try db.run("CREATE TABLE IF NOT EXISTS \(table) (id INTEGER PRIMARY KEY CHECK(id = 1), record BLOB NOT NULL)")
        }
    }

    static func present(_ db: Connection, version: Int = LocalStore.schemaVersion) throws -> Bool {
        let available = tables.filter { exists($0, in: version) }
        let query = available.map { "SELECT 1 FROM \($0)" }.joined(separator: " UNION ALL ")
        return try db.number("SELECT EXISTS(\(query))") != 0
    }

    static func inline(_ value: Practice) -> Bool {
        value.labRecord != nil || value.repertoire != nil || value.registrations != nil || value.skillBaselines != nil ||
            value.mixedViews != nil || value.measurements?.reveals.isEmpty == false || value.reminders != nil
    }

    // The key addresses a single row. Keep the typed exercise in the record
    // as well so moving a valid card to a different key fails validation.
    struct ReminderRow: Codable {
        let exercise: Exercise
        let reminder: Practice.Reminder

        static func key(_ exercise: Exercise) -> String {
            switch exercise {
            case .sample(let id): return "sample:\(id)"
            case let .game(id, ply): return "game:\(ply):\(id)"
            case let .punish(id, ply): return "punish:\(ply):\(id)"
            }
        }
    }

    // Ordered collections have no unique domain key. In particular, old runs
    // and their baselines can legitimately repeat the same UUID.
    static func write(from old: Practice, to new: Practice, initial: Bool, in db: Connection) throws {
        let encoder = JSONEncoder()
        func ordered<T: Encodable & Equatable>(_ table: String, _ before: [T], _ after: [T],
                                                matching: (T, T) -> Bool) throws {
            guard before != after else { return }
            if after.isEmpty {
                try db.run("DELETE FROM \(table)")
                guard try db.number("SELECT changes()") == before.count else { throw failure }
                return
            }
            var previous = before
            if after.count < before.count {
                // Delete by old offset, descending, without renumbering survivors.
                // A game removal can also edit the membership of retained baselines.
                let removed = before.count - after.count
                let offsets = after.difference(from: before, by: matching).removals.compactMap { change -> Int? in
                    if case let .remove(index, _, _) = change { return index }
                    return nil
                }
                for offset in offsets.prefix(removed).reversed() {
                    try db.run("DELETE FROM \(table) WHERE seq = (SELECT seq FROM \(table) ORDER BY seq LIMIT 1 OFFSET \(offset))")
                    guard try db.number("SELECT changes()") == 1 else { throw failure }
                    previous.remove(at: offset)
                }
            }
            for i in previous.indices where previous[i] != after[i] {
                try db.run("UPDATE \(table) SET record = ? WHERE seq = (SELECT seq FROM \(table) ORDER BY seq LIMIT 1 OFFSET \(i))",
                           data: encoder.encode(after[i]))
                guard try db.number("SELECT changes()") == 1 else { throw failure }
            }
            for row in after.dropFirst(previous.count) {
                try db.run("INSERT INTO \(table)(record) VALUES (?)", data: encoder.encode(row))
            }
        }
        func keyed<K: Hashable, V: Equatable>(_ table: String, _ before: [K: V], _ after: [K: V],
                                             key: (K) throws -> String, record: (K, V) throws -> Data) throws {
            guard before != after else { return }
            for id in before.keys where after[id] == nil {
                try db.run("DELETE FROM \(table) WHERE id = ?", key: key(id))
                guard try db.number("SELECT changes()") == 1 else { throw failure }
            }
            for (id, value) in after where before[id] != value {
                let sql = before[id] == nil ? "INSERT INTO \(table) VALUES (?, ?)" : "UPDATE \(table) SET record = ?2 WHERE id = ?1"
                try db.run(sql, key: key(id), data: record(id, value))
                guard try db.number("SELECT changes()") == 1 else { throw failure }
            }
        }
        let a = old.lab, b = new.lab
        try ordered("lab_runs", a.history, b.history, matching: ==)
        try ordered("lab_views", a.views ?? [], b.views ?? [], matching: ==)
        try ordered("lab_entries", a.catalog?.entries ?? [], b.catalog?.entries ?? [], matching: ==)
        // Match surviving snapshots before comparing their edited game sets.
        try ordered("lab_baselines", a.baselines ?? [], b.baselines ?? []) { $0.run == $1.run && $0.at == $1.at }
        try ordered("registrations", old.registrations ?? [], new.registrations ?? []) { $0.attemptID == $1.attemptID }
        try ordered("skill_baselines", old.skillBaselines ?? [], new.skillBaselines ?? []) {
            $0.source == $1.source && $0.pool == $1.pool && $0.skills == $1.skills
        }
        try ordered("mixed_views", old.mixedViews ?? [], new.mixedViews ?? [], matching: ==)
        try ordered("reveals", old.measurements?.reveals ?? [], new.measurements?.reveals ?? [], matching: ==)
        try keyed("lab_cards", a.cards, b.cards, key: { $0 }) { _, card in try encoder.encode(card) }
        try keyed("repertoire", old.repertoire ?? [:], new.repertoire ?? [:], key: openingKey) { _, reply in
            try encoder.encode(reply)
        }
        try keyed("reminders", old.reminders ?? [:], new.reminders ?? [:], key: ReminderRow.key) { exercise, reminder in
            try encoder.encode(ReminderRow(exercise: exercise, reminder: reminder))
        }
        if a.current != b.current {
            if let run = b.current {
                let sql = a.current == nil ? "INSERT INTO lab_current VALUES (1, ?)" : "UPDATE lab_current SET record = ? WHERE id = 1"
                try db.run(sql, data: encoder.encode(run))
            } else {
                try db.run("DELETE FROM lab_current")
            }
            guard try db.number("SELECT changes()") == 1 else { throw failure }
        }
        let parts = PracticeParts(new)
        if initial || parts != PracticeParts(old) {
            let sql = initial ? "INSERT INTO practice_parts VALUES (1, ?)" : "UPDATE practice_parts SET record = ? WHERE id = 1"
            try db.run(sql, data: encoder.encode(parts))
            guard try db.number("SELECT changes()") == 1 else { throw failure }
        }
    }

    // A reversible composite key includes the entire pool, not just the FEN.
    private static func openingKey(_ id: OpeningID) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(id), as: UTF8.self)
    }

    /// On export reuse the validated JSON fragments verbatim. Re-encoding sets
    /// can change their order and JSONSerialization can drop leading U+FEFF.
    @discardableResult
    static func restore(_ db: Connection, into value: inout Practice, recover: Bool, version: Int = LocalStore.schemaVersion,
                        exporting: Bool = false) throws -> (head: [String], measurements: [String]) {
        var export: [String]? = exporting ? [] : nil
        let decoder = JSONDecoder()
        func decode<T: Decodable>(_ data: Data) throws -> T {
            guard let row = try? decoder.decode(T.self, from: data) else { throw failure }
            return row
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func json<T: Encodable>(_ item: T) throws -> String {
            String(decoding: try encoder.encode(item), as: UTF8.self)
        }
        func rows<T: Decodable>(_ table: String, _ count: Int?, _ name: String, into fields: inout [String]?) throws -> [T]? {
            var values = [T](), raw = [String]()
            try db.query("SELECT record FROM \(table) ORDER BY seq") { data in
                values.append(try decode(data))
                if fields != nil { raw.append(String(decoding: data, as: UTF8.self)) }
            }
            guard values.count == (count ?? 0) else { throw failure }
            guard count != nil else { return nil }
            fields?.append("\"\(name)\":[\(raw.joined(separator: ","))]")
            return values
        }

        var manifest: PracticeParts?
        try db.query("SELECT record FROM practice_parts WHERE id = 1") { manifest = try decode($0) }
        guard let parts = manifest, !inline(value) else { throw failure }
        var lab = LabBook()
        var labJSON: [String]? = export == nil ? nil : []
        try db.query("SELECT record FROM lab_current WHERE id = 1") { data in
            lab.current = try decode(data)
            labJSON?.append("\"current\":" + String(decoding: data, as: UTF8.self))
        }
        guard lab.current?.id == parts.current else { throw failure }
        lab.history = try rows("lab_runs", parts.runs, "history", into: &labJSON) ?? []
        lab.views = try rows("lab_views", parts.views, "views", into: &labJSON)
        lab.baselines = try rows("lab_baselines", parts.baselines, "baselines", into: &labJSON)
        var catalogJSON: [String]? = export == nil ? nil : []
        if let entries: [LabEntry] = try rows("lab_entries", parts.entries, "entries", into: &catalogJSON) {
            guard let scans = parts.scans else { throw failure }
            lab.catalog = LabCatalog(entries: entries, scans: scans, deferred: parts.deferred)
            if var fields = catalogJSON {
                fields.append("\"scans\":" + (try json(scans)))
                if let deferred = parts.deferred {
                    let pairs = try deferred.map { try json($0.key) + "," + json($0.value) }.sorted()
                    fields.append("\"deferred\":[\(pairs.joined(separator: ","))]")
                }
                labJSON?.append("\"catalog\":{\(fields.joined(separator: ","))}")
            }
        }
        var cards = [String]()
        try db.records("SELECT id, record FROM lab_cards ORDER BY id") { key, data in
            let card: LabCard = try decode(data)
            guard lab.cards.updateValue(card, forKey: key) == nil else { throw failure }
            if export != nil { cards.append(try json(key) + ":" + String(decoding: data, as: UTF8.self)) }
        }
        if parts.hasLab {
            value.labRecord = lab
            if var fields = labJSON {
                fields.append("\"cards\":{\(cards.joined(separator: ","))}")
                export?.append("\"labRecord\":{\(fields.joined(separator: ","))}")
            }
        }
        var replies = [OpeningID: Preparation](), raw = [String]()
        try db.records("SELECT id, record FROM repertoire ORDER BY id") { key, data in
            let id: OpeningID = try decode(Data(key.utf8))
            let reply: Preparation = try decode(data)
            guard try openingKey(id) == key, replies.updateValue(reply, forKey: id) == nil else { throw failure }
            // Opening coverage ignores an illegal reply. Preserve it for the
            // player to replace without making unrelated practice read-only.
            if !recover {
                guard let board = try? Position(fen: id.key + " 0 1"),
                      board.parse(reply.move)?.uci == reply.move else { throw failure }
            }
            if export != nil { raw.append(key + "," + String(decoding: data, as: UTF8.self)) }
        }
        guard replies.count == (parts.replies ?? 0), lab.cards.count == parts.cards else { throw failure }
        if parts.replies != nil {
            value.repertoire = replies
            export?.append("\"repertoire\":[\(raw.joined(separator: ","))]")
        }
        value.registrations = try rows("registrations", parts.registrations, "registrations", into: &export)
        value.skillBaselines = try rows("skill_baselines", parts.skills, "skillBaselines", into: &export)
        var nested: [String]? = exporting ? [] : nil
        if version >= 28 {
            value.mixedViews = try rows("mixed_views", parts.mixedViews, "mixedViews", into: &export)
            // Reveals belong inside measurements, alongside the observation records.
            let reveals: [ObservationLog.Reveal]? = try rows("reveals", parts.reveals, "reveals", into: &nested)
            value.measurements?.reveals = reveals ?? []
        }
        if version >= 29 {
            var schedule = [Exercise: Practice.Reminder]()
            var pairs = [String]()
            // Only export needs stable ordering. Let startup read in table order.
            let sql = "SELECT id, record FROM reminders" + (exporting ? " ORDER BY id" : "")
            try db.records(sql) { key, data in
                let row: ReminderRow = try decode(data)
                guard ReminderRow.key(row.exercise) == key,
                      schedule.updateValue(row.reminder, forKey: row.exercise) == nil else { throw failure }
                if exporting { pairs.append(try json(row.exercise) + "," + json(row.reminder)) }
            }
            guard schedule.count == (parts.reminders ?? 0) else { throw failure }
            if parts.reminders != nil {
                value.reminders = schedule
                export?.append("\"reminders\":[\(pairs.joined(separator: ","))]")
            }
        }
        // Recovery counts individual invalid Lab records before isolating them.
        guard PracticeParts(value) == parts, recover || lab.valid else { throw failure }
        return (export ?? [], nested ?? [])
    }
}
