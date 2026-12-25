import Foundation

/// Player annotations belong to one catalog source, never to the verified
/// exercise or the (potentially shared) FSRS card.
public struct LabMetadata: Codable, Equatable, Sendable {
    public var title: String
    public var source = ""
    public var book = false
    public var author = ""
    public var location = ""
    public var collection = ""
    public var concepts = ""
    public var tags = ""
    public var notes = ""
    public var phase: StudyPhase?
    public var objective: StudyObjective?

    public init(title: String = "") { self.title = title }

    public var conceptNames: [String] {
        var seen = Set<String>()
        return concepts.split(separator: ",").compactMap {
            let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && seen.insert(name.lowercased()).inserted ? name : nil
        }
    }

    func checked(notebook: Bool = false, allowEmptyTitle: Bool = false) throws -> Self {
        var value = self
        for field in [\Self.title, \.source, \.author, \.location, \.collection, \.concepts, \.tags, \.notes] {
            value[keyPath: field] = value[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let limit = notebook ? 160 : 120
        guard (allowEmptyTitle || !value.title.isEmpty), title.count <= limit else {
            throw StorageError("Use a title of 1–\(limit) characters.")
        }
        guard [source, author, location, collection].allSatisfy({ $0.count <= 240 }),
              concepts.count <= 1024, tags.count <= 1024, notes.count <= 4096 else {
            throw StorageError("Use up to 4,096 characters for notes, 1,024 each for tags and concepts, and 240 for each source field.")
        }
        return value
    }
}

public struct LabSearch: Equatable, Sendable {
    public enum Origin: String, CaseIterable, Sendable {
        case any = "All sources", personal = "My games", imported = "Imported studies", book = "Books", reference = "Reference games"
    }
    public enum Material: String, CaseIterable, Sendable {
        case any = "All material", pawns = "King and pawn", rooks = "Rook", queens = "Queen"
        case bishops = "Bishop", knights = "Knight", mixed = "Mixed pieces"
    }
    public enum Activity: String, CaseIterable, Sendable {
        case any = "All practice", due = "Due for review", attempted = "Attempted", new = "Unattempted"
    }
    public enum Order: String, CaseIterable, Sendable {
        case added = "Recently added", studied = "Recently studied", practiced = "Recently practiced", title = "Title"
    }
    public var text = ""
    public var phase: StudyPhase?
    public var objective: StudyObjective?
    public var exactFEN = false
    public var origin = Origin.any
    public var material = Material.any
    public var activity = Activity.any
    public var goal: LabOutcome?
    public var exact: Bool?
    public var concept = ""
    public var collection = ""
    public var order = Order.added

    public init() {}
}

public struct LabMatch: Identifiable, Sendable {
    // A slot is only an address in this snapshot. Recheck the source, raw
    // bytes, line and saved annotations before acting on a search result.
    public let id: Int
    fileprivate let entry: LabEntry
    public var seed: LabExercise { entry.seed }
    public let metadata: LabMetadata
    public let provenance: String
    public let material: String
    public let lastPractice: Date?
    public let due: Bool
    public var exact: Bool { seed.evidence == EndgameTables.catalog }
}

public struct LabMatches: Identifiable, Sendable {
    public let id: String
    public let choices: [LabMatch]
}

extension Position {
    var labMaterial: (kind: LabSearch.Material, name: String) {
        let armies = pieces.filter { $0 != " " }
        let types = Set(armies.map { $0.uppercased() }).subtracting(["K", "P"])
        let kind: LabSearch.Material
        switch types {
        case []: kind = .pawns
        case ["R"]: kind = .rooks
        case ["Q"]: kind = .queens
        case ["B"]: kind = .bishops
        case ["N"]: kind = .knights
        default: kind = .mixed
        }
        let white = "KQRBNP".map { piece in String(armies.filter { $0 == piece }) }.joined()
        let black = "kqrbnp".map { piece in String(armies.filter { $0 == piece }) }.joined().uppercased()
        return (kind, kind.rawValue + " endgames · " + white + "v" + black)
    }
}

// Several legal histories can share a board and a scheduling key. Match
// the actual source prefix for visits and due dates, as startLab does.
private struct LabStart: Hashable {
    let studyID: UUID?
    let source: LabSource
    let fen: String
    let moves: [Move]
    init(_ seed: LabExercise) {
        studyID = seed.studyID
        source = seed.source
        fen = seed.line.boards[0].fen
        moves = seed.line.moves
    }
}

extension LabRun {
    /// A visit during board setup counts as exposure, never as solving.
    var attempted: Bool {
        pending != nil || ply > start || !decisions.isEmpty || assisted || result != nil
    }
}

extension LabBook {
    public var catalogCount: Int { catalog?.entries.count ?? 0 }

    public func search(_ query: LabSearch, linked: [String:String], hidden: Set<String> = [],
                       now: Date = .now) async throws -> [LabMatches] {
        try Task.checkCancellation()
        guard query.phase == nil || query.phase == .endgame, let terms = StudyTerms(query) else { return [] }
        var studied = [LabStart: Date]()
        if query.order == .studied {
            // Use the same source, board and ply as the catalog visit.
            // A note or view on an unrelated transposition is independent.
            let sources = Dictionary(grouping: views ?? [], by: \.source)
            for entry in catalog?.entries ?? [] {
                try Task.checkCancellation()
                let seed = entry.seed
                studied[LabStart(seed)] = sources[seed.source]?.last {
                    $0.screen == .study && $0.key == seed.line.key && $0.ply == seed.line.moves.count
                }?.at
            }
        }
        var visits = [LabStart:Date]()
        for run in history + [current].compactMap({ $0 }) where run.attempted {
            try Task.checkCancellation()
            let key = LabStart(run.seed)
            visits[key] = max(run.started, visits[key] ?? .distantPast)
        }
        var matches = [LabMatch]()
        for (slot, entry) in (catalog?.entries ?? []).enumerated() {
            try Task.checkCancellation()
            let seed = entry.seed, board = seed.line.board
            guard !entry.heldBack, hidden.isEmpty || !hidden.contains(board.practiceKey),
                  terms.matches(board),
                  query.objective == nil || query.objective == (seed.goal == .win ? .convert : .defend),
                  query.goal == nil || query.goal == seed.goal,
                  query.exact == nil || query.exact == (seed.evidence == EndgameTables.catalog) else { continue }
            var provenance = seed.source.label
            if let digest = seed.source.collection {
                guard let name = linked[digest] else { continue }
                provenance = name + " · " + provenance
            }
            let details = entry.metadata ?? LabMetadata(title: seed.source.label)
            switch (query.origin, seed.source) {
            case (.any, _), (.personal, .personal), (.reference, .reference), (.imported, .study): break
            case (.book, _) where details.book: break
            default: continue
            }
            let key = LabStart(seed)
            let last = visits[key]
            let due = cards[seed.key].map { $0.card.due <= now && LabStart($0.exercise) == key } ?? false
            switch query.activity {
            case .any: break
            case .due: guard due else { continue }
            case .attempted: guard last != nil else { continue }
            case .new: guard last == nil else { continue }
            }
            let material = board.labMaterial
            guard query.material == .any || query.material == material.kind else { continue }
            guard terms.matches(details, extra: [provenance, material.name]) else { continue }
            matches.append(LabMatch(id: slot, entry: entry, metadata: details, provenance: provenance,
                                    material: material.name, lastPractice: last, due: due))
        }
        matches.sort { a, b in
            switch query.order {
            case .title:
                let order = a.metadata.title.localizedStandardCompare(b.metadata.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .added:
                if a.entry.added != b.entry.added { return (a.entry.added ?? .distantPast) > (b.entry.added ?? .distantPast) }
            case .studied:
                let first = studied[LabStart(a.seed)] ?? .distantPast
                let second = studied[LabStart(b.seed)] ?? .distantPast
                if first != second { return first > second }
            case .practiced:
                if a.lastPractice != b.lastPractice { return (a.lastPractice ?? .distantPast) > (b.lastPractice ?? .distantPast) }
            }
            return a.id > b.id
        }
        try Task.checkCancellation()
        // Match individual histories first. A title on one source must not
        // combine with a note or due card belonging to a different source.
        let grouped = Dictionary(grouping: matches, by: { $0.seed.line.key })
        var seen = Set<String>()
        return matches.compactMap {
            let key = $0.seed.line.key
            guard seen.insert(key).inserted, let choices = grouped[key] else { return nil }
            return LabMatches(id: key, choices: choices)
        }
    }

    public func contains(_ match: LabMatch) -> Bool {
        guard let entries = catalog?.entries, entries.indices.contains(match.id) else { return false }
        let entry = entries[match.id]
        return !entry.heldBack && entry.matches(match.seed, original: match.entry.original)
            && entry.added == match.entry.added && entry.metadata == match.entry.metadata
    }
}

public extension Library {
    func updateLabMetadata(_ metadata: LabMetadata, for match: LabMatch) throws {
        let value = try metadata.checked()
        guard lab.contains(match), canPreviewLab(match.seed.line.board) else { throw LabError.changed }
        guard edit({ $0.editLab { $0.catalog?.entries[match.id].metadata = value } }) else {
            throw StorageError("Couldn’t save the study details.")
        }
    }
}
