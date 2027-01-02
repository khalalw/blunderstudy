import CSQLite
import Foundation

public struct ExampleInvitation: Sendable, Identifiable {
    public let id: UUID
    public let example: UnfamiliarExample
    public let skill: ExampleSkill
}

/// First displayed outcome for one unfamiliar puzzle. A missing detector
/// denotes a published answer with no independent skill verification.
public struct ExampleFeedback: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let exampleID: String
    public let board: String
    public let skill: ExampleSkill
    public let submitted: Date
    public let feedback: Date
    public let grade: Assessment.Grade?
    public let hint: Bool
    public let fromCSV: Bool
    let method: Int
    let detector: Int?
    public let rules: Int
    public let engine: String
    public let profile: AnalysisProfile?
    public let budgets: [Int]?
    public let exact: Bool
    public internal(set) var interactions: [Int: TrainingContext]?

    public var qualifies: Bool { detector != nil && grade != nil && !hint }
}

public enum ExampleProgress: Equatable, Sendable {
    case reply
    case missed
    case solved
}

public struct ExampleSummary: Sendable {
    public internal(set) var results = [ExampleSkill: ExampleResult]()
    public internal(set) var previousFirstMoves = 0
    public internal(set) var available = [ExampleSkill: Int]()
    public internal(set) var verified = [ExampleSkill: Int]()
    public internal(set) var unreadable = 0
}

public enum ExampleSource: String, CaseIterable, Sendable {
    case all = "All", collection = "Game databases", lichess = "Lichess"

    fileprivate func includes(_ example: UnfamiliarExample) -> Bool {
        self == .all || example.fromCSV == (self == .lichess)
    }
}

/// Narrow the choices for a new turn without rewriting the proof used by
/// saved turns. A rule 3 endgame may still be eligible for other skills.
fileprivate struct ExampleCandidate: Sendable {
    let example: UnfamiliarExample
    let skills: [ExampleSkill]

    init?(_ example: UnfamiliarExample) {
        self.example = example
        if !example.fromCSV, example.phaseMethod == GamePhases.Rule.sixPieces.rawValue,
           GamePhases(example.puzzle.line.boards).endgameStart == nil {
            skills = example.skills.filter { $0 != .endgame }
        } else {
            skills = example.skills
        }
        if skills.isEmpty { return nil }
    }
}

/// A read-only shortlist, with no draw, grade, reservation or player-facing details.
public struct ExampleCandidates: Sendable {
    fileprivate let store: ReferencePuzzleStore
    let history: ReferenceExposure
    fileprivate let range: ClosedRange<Int>
    fileprivate let linked: Set<String>?
    fileprivate let links: ReferenceLinks
    fileprivate let records: ExampleRecords
    fileprivate let rows: [ExampleCandidate]

    package func hasExamples(from source: ExampleSource) -> Bool {
        rows.contains { source.includes($0.example) }
    }

    // Compare the exact input rows under the invitation's write lock. An import,
    // removal, edited proof or new exposure in another window invalidates the list.
    // Answers affect the rating band, which is always read at the time of the draw.
    fileprivate func matches(_ db: Connection) throws -> Bool {
        guard try ReferenceLinks(db) == links else { return false }
        for table in ExampleTable.allCases {
            let saved = records.rows[table] ?? [:]
            var count = 0
            var unchanged = true
            try db.records(table.query) { key, data in
                try Task.checkCancellation()
                if saved[key] != data { unchanged = false }
                count += 1
            }
            guard unchanged, count == saved.count else { return false }
        }
        return true
    }
}

// Keep just one bounded copy while solving. Very large catalogs still use
// the streaming live selector, without retaining every proof between turns.
fileprivate struct ExampleRecords: Sendable {
    private(set) var rows = [ExampleTable: [String: Data]]()
    private var remaining = 16 * 1024 * 1024
    var fits: Bool { remaining >= 0 }

    mutating func add(_ table: ExampleTable, _ key: String, _ data: Data) {
        guard fits else { return }
        remaining -= key.utf8.count + data.count
        if fits { rows[table, default: [:]][key] = data }
        else { rows.removeAll() }
    }
}

fileprivate enum ExampleTable: CaseIterable, Sendable {
    case puzzles, examples
    var query: String {
        switch self {
        case .puzzles: "SELECT id,record FROM puzzles"
        case .examples: "SELECT id,record FROM examples WHERE csv<>2"
        }
    }
}

extension ReferencePuzzleStore {
    private static let unclassifiedQuery = """
        SELECT record FROM puzzles WHERE id NOT IN (SELECT id FROM classified)
        AND id NOT IN (SELECT id FROM seen)
        """

    /// Do not create a reference database or decode proofs just to check for work.
    public func hasUnclassified() throws -> Bool {
        guard hasStorage else { return false }
        return try access { try $0.number("SELECT EXISTS(\(Self.unclassifiedQuery))") == 1 }
    }

    /// Existing collection scans already paid for the uniqueness proof.
    /// Recheck their motifs and the pre-answer defense opportunity once.
    func unclassified(limit: Int) throws -> [ReferencePuzzle] {
        try access { db in
            var batch = [ReferencePuzzle]()
            try db.query("\(Self.unclassifiedQuery) ORDER BY rowid DESC LIMIT \(limit)") { data in
                let puzzle = try JSONDecoder().decode(ReferencePuzzle.self, from: data)
                guard puzzle.valid else { throw LabError.invalid }
                batch.append(puzzle)
            }
            return batch
        }
    }

    func cache(_ example: UnfamiliarExample?, collection: String? = nil) throws {
        try access { db in
            if let collection { try db.run("INSERT OR IGNORE INTO classified VALUES (?)", key: collection) }
            guard let example else { return }
            guard example.valid, example.fromCSV == (collection == nil) else { throw LabError.invalid }
            if let game = example.game {
                try db.run("INSERT OR IGNORE INTO exampleLinks VALUES (?1, CAST(?2 AS TEXT))",
                           key: example.id, data: Data(game.utf8))
            }
            // A position shared with a collection gets a single canonical proof.
            if example.fromCSV, try current(example.id, in: db) != nil { return }
            // A collection can supersede an imported nomination, but never
            // replace the published line behind an existing invitation.
            let conflict = example.fromCSV ? "DO NOTHING" :
                "DO UPDATE SET csv=0,record=excluded.record WHERE examples.csv<>2 AND NOT EXISTS (SELECT 1 FROM invitations WHERE id=?1)"
            try db.run("INSERT INTO examples VALUES (?1,\(example.fromCSV ? 1 : 0),?2) ON CONFLICT(id) \(conflict)",
                       key: example.id, data: JSONEncoder().encode(example))
        }
    }

    func removeImportedExamples() throws {
        // Preserve exposure, the first-try ledger and reserved starter rows.
        // Reimport cannot make a previously shown position fresh.
        try access { db in
            try db.run("INSERT OR IGNORE INTO related SELECT game FROM exampleLinks JOIN seen USING(id)")
            try db.run("DELETE FROM examples WHERE csv=1")
            try db.run("DELETE FROM exampleLinks WHERE id NOT IN (SELECT id FROM examples WHERE csv=2)")
        }
    }

    // A CSV invitation records its first result once. Ignore incomplete,
    // legacy first-move-only and unrated database visits. A retry never
    // replaces that initial result, even when it finishes the line.
    func difficulty() throws -> PuzzleDifficulty { try access(Self.difficulty) }

    private static func difficulty(_ db: Connection) throws -> PuzzleDifficulty {
        var level = PuzzleDifficulty()
        let decoder = JSONDecoder()
        try db.records("""
            SELECT rating, record FROM (
                SELECT i.rowid AS issued, i.record, json_extract(CAST(e.record AS TEXT), '$.rating') AS rating
                FROM invitations i JOIN examples e ON e.id=i.id
                WHERE e.csv IN (1,2) AND json_valid(CAST(e.record AS TEXT)) AND json_valid(CAST(i.record AS TEXT))
                AND json_extract(CAST(i.record AS TEXT), '$.firstAttemptPly') IS NOT NULL
                ORDER BY i.rowid DESC LIMIT 100
            ) WHERE rating IS NOT NULL ORDER BY issued
            """) { value, data in
            guard let rating = Int(value), (1...5000).contains(rating),
                  let visit = try? decoder.decode(ExampleVisit.self, from: data),
                  visit.ply != nil, let attempt = visit.attempt, attempt.blind, let grade = attempt.grade else { return }
            level.record(rating: rating, solved: grade == .sound)
        }
        try Task.checkCancellation()
        return level
    }

    private nonisolated func addResults(_ db: Connection, summary: inout ExampleSummary,
                                        window: DateInterval? = nil, now: Date = .now) throws {
        try db.records("SELECT id,record FROM invitations") { _, data in
            guard let visit = try? JSONDecoder().decode(ExampleVisit.self, from: data) else {
                summary.unreadable += 1
                return
            }
            try Task.checkCancellation()
            guard let attempt = visit.attempt, let grade = attempt.grade else { return }
            if let window {
                guard attempt.blind, !attempt.hint, attempt.date >= window.start, attempt.date < window.end,
                      attempt.date <= now else { return }
            }
            if visit.ply == nil {
                summary.previousFirstMoves += 1
            }
            summary.results[visit.skill, default: ExampleResult()].attempted += 1
            if grade == .sound { summary.results[visit.skill, default: ExampleResult()].solved += 1 }
        }
    }

    /// Period reports are read only. No invitation, database creation or migrations.
    public nonisolated func exampleResults(in window: DateInterval, now: Date = .now) throws -> ExampleSummary {
        try savedResults(in: window, now: now)
    }

    private nonisolated func savedResults(in window: DateInterval?, now: Date) throws -> ExampleSummary {
        try readExamples { db in
            var summary = ExampleSummary()
            if let db { try addResults(db, summary: &summary, window: window, now: now) }
            return summary
        }
    }

    /// Read-only access for views. The all-time summary includes hints
    /// as misses, while the period summary counts blind unaided tries only.
    package func savedExampleResults(in window: DateInterval? = nil) throws -> ExampleSummary {
        try savedResults(in: window, now: .now)
    }

    public func exampleResults() throws -> ExampleSummary {
        try access { db in
            var summary = ExampleSummary()
            try addResults(db, summary: &summary)
            return summary
        }
    }

    private func selectExamples(_ db: Connection, excluding history: ReferenceExposure?, source: ExampleSource,
                                range: ClosedRange<Int>, combinationsOnly: Bool, includeStats: Bool = false, supplyOnly: Bool = false,
                                linked: Set<String>? = nil,
                                onReady: (ExampleCandidate) -> Void = { _ in }) throws -> ExampleSummary {
        var summary = ExampleSummary()
        if includeStats { try addResults(db, summary: &summary) }
        return try Self.collect(excluding: history, source: source, range: range, combinationsOnly: combinationsOnly,
                                linked: linked, links: ReferenceLinks(db), starters: supplyOnly ? [:] : starterPuzzles(),
                                includeStats: includeStats, summary: summary, records: { table, read in
                                    try db.records(table.query, row: read)
                                }, onReady: onReady)
    }

    private static func collect(excluding history: ReferenceExposure?, source: ExampleSource,
                                range: ClosedRange<Int>, combinationsOnly: Bool, linked: Set<String>?,
                                links initial: ReferenceLinks, starters: [String: UnfamiliarExample],
                                includeStats: Bool = false, summary initialSummary: ExampleSummary = .init(),
                                records: @escaping (ExampleTable, (String, Data) throws -> Void) throws -> Void,
                                onPuzzle: (ReferencePuzzle, Set<String>) -> Void = { _, _ in },
                                onReady: (ExampleCandidate) -> Void) throws -> ExampleSummary {
        var summary = initialSummary
        var puzzleLinks = initial
        // The optional import worker maintains its own target even when the
        // starter set is full. Join aliases before checking any source.
        for (key, row) in starters {
            if let game = row.game {
                puzzleLinks.sources[key, default: []].insert(game)
                if puzzleLinks.seen.contains(key) { puzzleLinks.related.insert(game) }
            }
        }
        // Include older collections and links added since the skill check.
        var connectedIDs = Set<String>()
        try records(.puzzles) { key, data in
            try Task.checkCancellation()
            guard let row = try? JSONDecoder().decode(ReferencePuzzle.self, from: data), row.id == key,
                  row.origins.allSatisfy(\.valid) else {
                summary.unreadable += 1
                puzzleLinks.seen.insert(key)
                return
            }
            puzzleLinks.include(row)
            if let linked, row.origins.contains(where: { linked.contains($0.digest) }) {
                connectedIDs.insert(key)
                onPuzzle(row, puzzleLinks.sources[key] ?? [])
            }
        }
        let links = puzzleLinks
        let connected = connectedIDs
        func consider(_ key: String, _ example: UnfamiliarExample, summary: inout ExampleSummary) {
            if let rating = example.rating {
                guard source != .collection, range.contains(rating), !links.collectionIDs.contains(key) else { return }
                guard example.solution != nil else { summary.unreadable += 1; return }
            } else if source == .lichess || !links.collectionIDs.contains(key) || linked != nil && !connected.contains(key) { return }
            if combinationsOnly && (example.solution?.count ?? 0) < 3 { return }
            for skill in example.skills { summary.verified[skill, default: 0] += 1 }
            guard example.puzzle.proof == nil || example.puzzle.eligibleForStudy,
                  links.fresh(example.puzzle, excluding: history, solution: example.solution),
                  let candidate = ExampleCandidate(example) else { return }
            onReady(candidate)
            for skill in candidate.skills { summary.available[skill, default: 0] += 1 }
        }
        var installed = Set<String>()
        try records(.examples) { key, data in
            try Task.checkCancellation()
            installed.insert(key)
            guard includeStats || !links.seen.contains(key) else { return }
            guard let example = try? JSONDecoder().decode(UnfamiliarExample.self, from: data),
                  example.id == key, example.valid else {
                summary.unreadable += 1
                return
            }
            consider(key, example, summary: &summary)
        }
        for (key, row) in starters where !installed.contains(key) {
            try Task.checkCancellation()
            consider(key, row, summary: &summary)
        }
        return summary
    }

    /// Count selectable proofs without reserving a board or reading past grades.
    /// Every combination is also eligible for ordinary practice.
    public func reserveCounts(excluding history: ReferenceExposure, range: ClosedRange<Int>) throws
        -> (ready: [ExampleSkill: Int], combinations: [ExampleSkill: Int]) {
        try access { db in
            var combinations = [ExampleSkill: Int]()
            let summary = try selectExamples(db, excluding: history, source: .all, range: range, combinationsOnly: false, supplyOnly: true, onReady: { row in
                if (row.example.solution?.count ?? 0) >= 3 {
                    for skill in row.skills { combinations[skill, default: 0] += 1 }
                }
            })
            return (summary.available, combinations)
        }
    }

    public func exampleSummary(excluding history: ReferenceExposure? = nil, source: ExampleSource = .all,
                               range: ClosedRange<Int> = 1000...1600, combinationsOnly: Bool = false) throws -> ExampleSummary {
        try access { try selectExamples($0, excluding: history, source: source, range: range,
                                        combinationsOnly: combinationsOnly, includeStats: true) }
    }

    // Bundled reservations (csv=2) use the immutable catalog. Only the exposure
    // links affect their availability. Check and read them in one transaction.
    private func starterLinks(_ db: Connection) throws -> ReferenceLinks? {
        let external = "SELECT EXISTS(SELECT 1 FROM puzzles) OR EXISTS(SELECT 1 FROM examples WHERE csv<>2)"
        guard try db.number(external) == 0 else { return nil }
        return try ReferenceLinks(db)
    }

    func matchesStarterLinks(_ prior: ReferenceLinks) -> Bool {
        guard hasStorage else { return prior == ReferenceLinks() }
        return (try? access { try starterLinks($0) == prior }) == true
    }

    /// Read the inputs now, leaving source, skill and difficulty choices to Next.
    /// Release the SQLite read lock and the store actor before replaying imported lines.
    package nonisolated func prepareExamples(excluding history: ReferenceExposure, range: ClosedRange<Int>,
                                             linked: Set<String>? = nil) async throws -> ExampleCandidates {
        try Task.checkCancellation()
        let starters: [String: UnfamiliarExample]
        if !includeStarters { starters = [:] }
        else if let cached = await self.starters { starters = cached }
        else {
            guard let loaded = try Self.readStarterPuzzles() else { throw LabError.unavailable }
            await cacheStarters(loaded)
            starters = loaded
        }
        let (links, records) = try readExamples { db in
            let links = try db.map(ReferenceLinks.init) ?? ReferenceLinks()
            var records = ExampleRecords()
            for table in ExampleTable.allCases {
                try db?.records(table.query) { key, data in
                    try Task.checkCancellation()
                    records.add(table, key, data)
                    guard records.fits else { throw LabError.unavailable }
                }
            }
            return (links, records)
        }
        var rows = [ExampleCandidate]()
        _ = try Self.collect(excluding: history, source: .all, range: range, combinationsOnly: false, linked: linked,
                             links: links, starters: starters, records: { table, read in
                                 for (key, data) in records.rows[table] ?? [:] { try read(key, data) }
                             }, onReady: { rows.append($0) })
        try Task.checkCancellation()
        return ExampleCandidates(store: self, history: history, range: range, linked: linked, links: links,
                                 records: records, rows: rows)
    }

    func dailyChoices(excluding history: ReferenceExposure, range: ClosedRange<Int>, linked: Set<String>,
                      now: Date) throws
        -> (due: [ReferencePuzzle], ready: [ExampleSkill: Int], sources: [String: Set<String>],
            starterLinks: ReferenceLinks?, prepared: ExampleCandidates?) {
        func choices(_ db: Connection?) throws -> ([ReferencePuzzle], [ExampleSkill: Int], [String: Set<String>],
                                                   ReferenceLinks?, ExampleCandidates?) {
            var due = [ReferencePuzzle]()
            var sources = [String: Set<String>]()
            var records = ExampleRecords()
            var rows = [ExampleCandidate]()
            let stable: ReferenceLinks?
            if let db { stable = linked.isEmpty ? try starterLinks(db) : nil }
            else { stable = ReferenceLinks() }
            let links = try stable ?? db.map(ReferenceLinks.init) ?? ReferenceLinks()
            let summary = try Self.collect(excluding: history, source: .all, range: range, combinationsOnly: false,
                                           linked: linked, links: links, starters: starterPuzzles(), records: { table, read in
                try db?.records(table.query) { key, data in
                    records.add(table, key, data)
                    try read(key, data)
                }
            }, onPuzzle: { puzzle, keys in
                if let date = puzzle.due, date <= now, puzzle.valid, puzzle.eligibleForStudy,
                   !puzzle.exposes(history.labProtectedBoards) {
                    due.append(puzzle)
                    sources[puzzle.id] = keys
                }
            }, onReady: { if records.fits { rows.append($0) } })
            let prepared = records.fits && (!includeStarters || starters != nil)
                ? ExampleCandidates(store: self, history: history, range: range, linked: linked, links: links,
                                    records: records, rows: rows) : nil
            return (due.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }, summary.available,
                    sources, stable, prepared)
        }
        if !hasStorage { return try choices(nil) }
        return try access { try choices($0) }
    }

    public func invite(_ skill: ExampleSkill?, focus: ExampleFocus?, excluding history: ReferenceExposure,
                       source: ExampleSource, range: ClosedRange<Int>, combinationsOnly: Bool = false,
                       turnID: UUID? = nil, linked: Set<String>? = nil,
                       prepared: ExampleCandidates? = nil, requiringProof: Bool = false) throws -> ExampleInvitation? {
        try access { db -> ExampleInvitation? in
            try Task.checkCancellation()
            if let turnID, let existing = try restoreTurn(turnID, in: db) { return existing.invitation }
            var rows = [ExampleCandidate]()
            if let prepared, prepared.store === self, prepared.history == history,
               prepared.range == range, prepared.linked == linked, try prepared.matches(db) {
                rows = prepared.rows.filter {
                    source.includes($0.example) && (!combinationsOnly || ($0.example.solution?.count ?? 0) >= 3)
                }
            } else {
                _ = try selectExamples(db, excluding: history, source: source, range: range,
                                       combinationsOnly: combinationsOnly, linked: linked, onReady: { rows.append($0) })
            }
            // Published tags alone cannot establish the same opportunity as a game review.
            if requiringProof {
                rows.removeAll { candidate in
                    let puzzle = candidate.example.puzzle
                    guard let skill, candidate.skills.contains(skill), let proof = puzzle.proof?.choices.first else { return true }
                    if skill == .defense { return candidate.example.attack?.current != true }
                    guard let motif = skill.motif, motif.materialTactic else { return false }
                    return TacticalOpportunity.confirmed(motif, history: puzzle.line, assessment: proof) == nil
                }
            }
            let available = ExampleSkill.allCases.filter { label in rows.contains { $0.skills.contains(label) } }
            guard let label = skill ?? focus?.select(from: available) ?? available.randomElement() else { return nil }
            let matches = rows.compactMap { $0.skills.contains(label) ? $0.example : nil }
            guard var selected = matches.randomElement() else { return nil }
            if selected.fromCSV {
                let band = try Self.difficulty(db).band(within: range)
                let rated = matches.filter { $0.rating != nil }
                func distance(_ example: UnfamiliarExample) -> Int {
                    let rating = example.rating ?? 0
                    return max(0, band.lowerBound - rating, rating - band.upperBound)
                }
                let nearest = rated.map(distance).min()
                selected = rated.filter { distance($0) == nearest }.randomElement() ?? selected
            }
            try Task.checkCancellation()
            if starters?[selected.id]?.puzzle.revision == selected.puzzle.revision,
               let game = selected.game {
                // csv=2 is a bundled proof. Unlike csv=1 it survives removal
                // of an optional CSV, including while this turn is paused.
                try db.run("INSERT OR IGNORE INTO examples VALUES (?,2,?)", key: selected.id, data: JSONEncoder().encode(selected))
                try db.run("INSERT OR IGNORE INTO exampleLinks VALUES (?1, CAST(?2 AS TEXT))",
                           key: selected.id, data: Data(game.utf8))
            }
            if let turnID {
                try ReferenceCursor(key: selected.id, skill: label).save(turnID, in: db)
            }
            let invitation = ExampleInvitation(id: turnID ?? UUID(), example: selected, skill: label)
            let visit = ExampleVisit(invitation)
            // Reserve before display. Abandonment burns novelty without grading.
            try db.run("INSERT INTO invitations VALUES (?,?)", key: selected.id, data: JSONEncoder().encode(visit))
            try db.run("INSERT INTO seen VALUES (?)", key: selected.id)
            let board = selected.puzzle.board
            if board.needsTables { try db.run("INSERT OR IGNORE INTO related VALUES (?)", key: board.labFamily) }
            try db.run("INSERT OR IGNORE INTO related SELECT game FROM exampleLinks WHERE id=?", key: selected.id)
            if let collection = try current(selected.id, in: db) {
                for key in collection.gameKeys {
                    try db.run("INSERT OR IGNORE INTO related VALUES (?)", key: key)
                }
            }
            return invitation
        }
    }

    /// Commit the visit, exposed boards and optional daily cursor together.
    public func playExample(_ invitation: ExampleInvitation, at ply: Int, move: Move?,
                            now: Date = .now, context: TrainingContext? = nil) throws -> ExampleProgress {
        try access { db in
            let example = invitation.example
            var visit = try activeVisit(invitation, in: db)
            let (progress, exposed) = try visit.playPublished(example, at: ply, move: move, now: now, context: context)
            for position in exposed { try markSeen(position, in: db) }
            if var state = try cursor(invitation.id, in: db) {
                guard state.key == example.id, state.ply == ply else { throw LabError.changed }
                state.ply = visit.ply ?? ply
                state.answered = progress != .reply
                state.move = state.answered ? move?.uci : nil
                state.solved = progress == .solved
                state.retry = visit.attempt?.grade == .miss
                try state.save(invitation.id, in: db)
            }
            try save(visit, for: example.id, in: db)
            return progress
        }
    }

    func validateInvitation(_ invitation: ExampleInvitation, state: ReferenceCursor, in db: Connection) throws {
        let visit = try activeVisit(invitation, in: db, allowRetired: state.answered)
        guard (visit.ply ?? 0) == state.ply,
              !invitation.example.fromCSV || invitation.example.solution != nil && (visit.finished == true) == state.solved
        else { throw LabError.changed }
    }

    /// The cursor advances on retries. Only the original visit knows the
    /// solver’s first result and where a published line first diverged.
    func firstAnswer(_ invitation: ExampleInvitation, in db: Connection) throws -> (ReferenceAttempt, Int, Bool)? {
        let visit = try activeVisit(invitation, in: db, allowRetired: true)
        guard let answer = visit.attempt else { return nil }
        if invitation.example.fromCSV {
            guard let ply = visit.firstAttemptPly else { return nil }
            return (answer, ply, visit.retired)
        }
        return (answer, 0, visit.retired)
    }

    private func activeVisit(_ invitation: ExampleInvitation, in db: Connection, allowRetired: Bool = false) throws -> ExampleVisit {
        let visit = try db.statement("SELECT i.record FROM invitations i JOIN examples e ON i.id=e.id WHERE i.id=?") { stmt in
            guard sqlite3_bind_text(stmt, 1, invitation.example.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw LabError.changed }
            return try JSONDecoder().decode(ExampleVisit.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
        }
        guard visit.id == invitation.id, visit.skill == invitation.skill, !visit.retired || allowRetired else { throw LabError.changed }
        return visit
    }

    private func save(_ visit: ExampleVisit, for key: String, in db: Connection) throws {
        try db.run("UPDATE invitations SET record=?2 WHERE id=?1", key: key, data: JSONEncoder().encode(visit))
    }

    public func answerExample(_ invitation: ExampleInvitation, move: Move?, result: Assessment?,
                              retry: Bool = false, now: Date = .now, context: TrainingContext? = nil) throws -> ReferencePuzzle {
        try access { db in
            var visit = try activeVisit(invitation, in: db)
            let state = try cursor(invitation.id, in: db)
            let (puzzle, checked) = try visit.answerCollection(invitation.example, move: move, result: result,
                                                               retry: retry, now: now,
                                                               context: state?.pending == nil ? context : state?.pendingContext)
            if state != nil {
                try recordDailyReference(invitation.id, in: db, puzzle: puzzle, move: move, result: checked, retry: retry)
            }
            if puzzle.retired, var original = try current(puzzle.id, in: db) {
                original.retire()
                _ = try save(original, in: db)
            }
            try save(visit, for: puzzle.id, in: db)
            return puzzle
        }
    }

    /// Called by the visible outcome, including misses, hints and ungraded
    /// decisions. Never infer display from submission or a saved cursor.
    public func recordExampleFeedback(_ invitation: ExampleInvitation, at date: Date = .now) throws -> ExampleFeedback? {
        try access { db in
            var visit = try activeVisit(invitation, in: db, allowRetired: true)
            let example = invitation.example
            guard let event = visit.recordFeedback(for: example, at: date) else { return nil }
            try save(visit, for: example.id, in: db)
            if event.qualifies { try enqueueFeedback(event, in: db) }
            return event
        }
    }

    // A later display of the same skill may be the first for another pool.
    // Queue every qualifying visit atomically with its feedback. Only the
    // personal library knows which pools were eligible when it was shown.
    private static let feedbackQueue = PuzzleTable.pendingExampleFeedback.create()

    private func enqueueFeedback(_ event: ExampleFeedback, in db: Connection) throws {
        try db.run(Self.feedbackQueue)
        try db.statement("INSERT INTO pendingExampleFeedback VALUES (?,?,?)") { stmt in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(stmt, 1, event.id.uuidString, -1, transient) == SQLITE_OK,
                  sqlite3_bind_text(stmt, 2, event.exampleID, -1, transient) == SQLITE_OK,
                  sqlite3_bind_double(stmt, 3, event.feedback.timeIntervalSinceReferenceDate) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else { throw db.failure }
        }
    }

    public func pendingExampleFeedback() throws -> [ExampleFeedback] {
        guard hasStorage else { return [] }
        return try access { db in
            try db.run(Self.feedbackQueue)
            var result = [ExampleFeedback]()
            try db.records("""
                SELECT i.id, i.record FROM pendingExampleFeedback f JOIN invitations i ON i.id=f.exampleID
                ORDER BY f.shown, f.id
                """) { id, data in
                guard let visit = try? JSONDecoder().decode(ExampleVisit.self, from: data),
                      visit.attempt?.blind == true,
                      let event = visit.feedback, event.qualifies, event.exampleID == id, event.id == visit.id,
                      event.skill == visit.skill, event.submitted == visit.attempt?.date,
                      event.submitted <= event.feedback, event.grade == visit.attempt?.grade,
                      event.hint == visit.attempt?.hint else { return }
                result.append(event)
            }
            return result
        }
    }

    /// After a successful handoff, remove only the queue entry. Keep the
    /// original display and first-attempt result even across duplicate acks.
    public func acknowledgeExampleFeedback(_ id: UUID) throws {
        guard hasStorage else { return }
        try access { db in
            try db.run(Self.feedbackQueue)
            try db.run("DELETE FROM pendingExampleFeedback WHERE id=?", key: id.uuidString)
        }
    }
}

#if os(macOS)
public struct ExampleBatch: Sendable {
    public fileprivate(set) var checked = 0
    public fileprivate(set) var unavailable = 0
    public fileprivate(set) var verified = [ExampleSkill: Int]()
}

public extension ReferencePuzzleStore {
    /// Upgrade only the derived examples, without re-importing the archive,
    /// changing past grades, or making a previously seen puzzle fresh.
    func recoverSolutions(from importer: PuzzleImport = .shared) async throws {
        let old = try access { db in
            var missing = [UnfamiliarExample]()
            try db.records("SELECT id,record FROM examples WHERE csv=1") { key, data in
                if let example = try? JSONDecoder().decode(UnfamiliarExample.self, from: data),
                   example.fromCSV, example.solution == nil, example.id == key, example.valid {
                    missing.append(example)
                }
            }
            return missing
        }
        guard !old.isEmpty else { return }
        let recovered = try await importer.recover(old)
        try access { db in
            for example in recovered {
                try db.run("UPDATE examples SET record=?2 WHERE id=?1 AND csv=1", key: example.id,
                           data: JSONEncoder().encode(example))
            }
        }
    }

    /// Clear proofs first so an interrupted cleanup still has a visible,
    /// retryable CSV entry. Exclude new verifications until staging is empty.
    func removeImports(_ importer: PuzzleImport = .shared) async throws {
        guard !preparingExamples, !removingExamples else { throw LabError.changed }
        removingExamples = true
        defer { removingExamples = false }
        try removeImportedExamples()
        try await importer.remove()
    }

    /// Each row commits independently. Only scanned collections need an engine.
    func prepareExamples(skill: ExampleSkill?, source: ExampleSource, range: ClosedRange<Int>,
                         engine: LocalEngine, importer: PuzzleImport = .shared, limit: Int = 15, combinationsOnly: Bool = false,
                         progress: @Sendable (ExampleBatch) -> Void = { _ in }) async throws -> ExampleBatch {
        guard !preparingExamples, !removingExamples, (1...500).contains(limit) else { throw LabError.changed }
        preparingExamples = true
        defer { preparingExamples = false }
        let epoch = await engine.backgroundSession
        var batch = ExampleBatch()
        func record(_ example: UnfamiliarExample?) {
            batch.checked += 1
            for item in example?.skills ?? [] { batch.verified[item, default: 0] += 1 }
            progress(batch)
        }
        func verify(_ input: ReferencePuzzle, on store: isolated ReferencePuzzleStore) async throws -> UnfamiliarExample? {
            let verified: UnfamiliarExample?
            do { verified = try await engine.verifyCollection(input) }
            catch LabError.unavailable {
                // Missing exact tables cannot authorize an estimated answer or
                // permanently block the rest of this queue.
                batch.unavailable += 1
                verified = nil
            }
            guard await engine.backgroundSession == epoch else { throw CancellationError() }
            try Task.checkCancellation()
            return verified
        }
        if source != .lichess && !combinationsOnly && epoch != nil {
            for puzzle in try unclassified(limit: source == .all ? max(1, limit / 3) : limit) {
                try Task.checkCancellation()
                let example = try await verify(puzzle, on: self)
                try cache(example, collection: puzzle.id)
                record(example)
            }
        }
        if source != .collection && batch.checked < limit {
            let skills = skill.map { [$0] } ?? ExampleSkill.allCases
            let count = limit - batch.checked
            var queues = [[PuzzleRow]]()
            let band = try difficulty().band(within: range)
            for item in skills {
                var queue = try await importer.pending(item, range: band, limit: count, combinationsOnly: combinationsOnly)
                if queue.isEmpty && band != range {
                    try Task.checkCancellation()
                    queue = try await importer.pending(item, range: range, limit: count, combinationsOnly: combinationsOnly)
                }
                queues.append(queue)
            }
            var seen = Set<String>()
            for index in 0..<count {
                for queue in queues where index < queue.count && batch.checked < limit {
                    try Task.checkCancellation()
                    let row = queue[index]
                    guard seen.insert(row.id).inserted else { continue }
                    let example = try row.publishedExample()
                    try Task.checkCancellation()
                    try cache(example)
                    try await importer.finish(row)
                    record(example)
                }
            }
        }
        return batch
    }
}
#endif
