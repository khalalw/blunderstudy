import CSQLite
import Foundation
import FSRS
import Observation

/// Only the verified prefix travels to Stockfish. The next game move and result
/// have no role in nomination, selection of a solution or adjudication.
public struct ReferenceOrigin: Codable, Hashable, Sendable {
    public let digest: String
    public let row: Int
    public let ply: Int
    public let label: String
    var lichessID: String?

    // The archive address remains the replay and scan identity. The public
    // game ID is an additional familiarity key shared with CSV and personal games.
    var gameKey: String { "\(digest)/\(row)" }
    var key: String { "\(gameKey)/\(ply)" }
    var gameKeys: [String] {
        guard let alias = lichessID.flatMap(Self.lichessKey) else { return [gameKey] }
        return [gameKey, alias]
    }

    static func lichessKey(_ id: String) -> String? {
        guard id.utf8.count == 8, id != "analysis", id != "training",
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "lichess/" + id
    }

    var valid: Bool {
        digest.utf8.count == 64 && digest.allSatisfy { $0.isASCII && $0.isHexDigit }
            && row >= 0 && (0..<4096).contains(ply)
            && (lichessID == nil || lichessID.flatMap(Self.lichessKey) != nil)
    }
}

public struct ReferenceCandidate: Sendable {
    let line: LabLine
    let origin: ReferenceOrigin
    let priority: Int

    // Rank inexpensive leads first. A hanging piece, check or promotion
    // never qualifies on its own. Both sides use exactly the same screen.
    static func priority(_ board: Position) -> Int {
        let legal = board.legalMoves
        guard legal.count > 1 else { return 0 }
        var value = board.inCheck ? 3 : 0
        for move in legal {
            let next = board.playing(move)
            if next.inCheck {
                if next.legalMoves.isEmpty { return 9 }
                value = max(value, board.captures(move) ? 5 : 2)
            }
            if move.promotion != nil { value = max(value, 6) }
            if board.captures(move), board.winsExchange(move) { value = max(value, 4) }
        }
        return value
    }

    static func scan(_ game: ReferenceGame, digest: String, summary: ReferenceSummary,
                     skipping checked: Set<String>,
                     include: (Position, Int) -> Bool = { _, _ in true }) throws -> [Self] {
        if let id = summary.lichessID, ReferenceOrigin.lichessKey(id) == nil { throw LabError.invalid }
        var result = [(Int, ReferenceOrigin)]()
        for ply in game.moves.indices {
            try Task.checkCancellation()
            let origin = ReferenceOrigin(digest: digest, row: summary.id, ply: ply,
                                         label: "\(summary.white) – \(summary.black)", lichessID: summary.lichessID)
            guard !checked.contains(origin.key), include(game.positions[ply], ply) else { continue }
            let priority = priority(game.positions[ply])
            guard priority > 0 else { continue }
            result.append((priority, origin))
        }
        let trace = try LabLine.reference(game, at: game.moves.count)
        let ranked = result.sorted { ($0.0, $0.1.ply) > ($1.0, $1.1.ply) }
        return ranked.lazy.compactMap { value, origin -> Self? in
            let line = trace.prefix(origin.ply)
            guard line.ended == nil, !line.claimable, line.clock <= origin.ply else { return nil }
            return Self(line: line, origin: origin, priority: value)
        }.prefix(12).map { $0 }
    }
}

public struct ReferenceAttempt: Codable, Sendable, Equatable {
    public let date: Date
    public let move: String?
    public let hint: Bool
    public let grade: Assessment.Grade?
    public let blind: Bool
    public internal(set) var interactions: [Int: TrainingContext]?
}

/// One playable root across collections. Only its original legal history is
/// used for evaluation. Additional transpositions are links, never new proofs.
public struct ReferencePuzzle: Identifiable, Codable, Sendable {
    public var id: String { line.key }
    public let line: LabLine
    public var board: Position { line.board }
    public let proof: MixedProof?
    private var publishedMove: String?
    public var best: String { proof?.choices.first?.best ?? publishedMove ?? "" }
    public let engine: String
    public private(set) var origins: [ReferenceOrigin]
    var gameKeys: Set<String> { Set(origins.flatMap(\.gameKeys)) }
    public private(set) var first: ReferenceAttempt?
    public private(set) var latest: ReferenceAttempt?
    private(set) var latestRetry: TrainingContext?
    public private(set) var retired = false
    private var card: Card?
    public var due: Date? {
        guard !retired, let card else { return nil }
        // An inconclusive return changes no FSRS parameters. Do not score a
        // memorized answer immediately after showing the solution.
        if let latest, latest.grade == nil { return max(card.due, latest.date.addingTimeInterval(86400)) }
        return card.due
    }

    // A selection decision must not invalidate a stored invitation, its
    // first attempt, or the ability to resume a previously issued turn.
    var eligibleForStudy: Bool { proof?.choices.first?.alreadyLostForStudy == false }

    func available(at now: Date) -> Bool {
        !retired && (latest == nil || due.map { $0 <= now } == true)
    }
    var revision = UUID()

    public var solution: Move? { board.parse(best) }

    public var explanation: String {
        guard let proof else { return "Follow the published Lichess line." }
        let previous = line.boards.dropLast().last
        let screen = TacticalLine(root: board, previous: previous, previousMove: line.moves.last)
        if let best = proof.choices.first, let earlier = best.witness?.best {
            let shared = TacticalLine.agreed(earlier, best.bestLine)
            if let fact = screen.facts(shared).first { return fact.text }
        }
        return proof.exact ? proof.choices[0].detail : proof.kind.explanation
    }

    init?(candidate: ReferenceCandidate, proof: MixedProof, engine: String) {
        self.line = candidate.line
        self.proof = proof
        self.engine = engine
        origins = [candidate.origin]
        guard valid else { return nil }
    }

    init(published move: String, line: LabLine, origin: ReferenceOrigin) {
        self.line = line
        origins = [origin]
        engine = "Lichess published line"
        proof = nil
        publishedMove = move
    }

    // Published answers belong only to the CSV store. A collection puzzle
    // must still pass the independent discovery and uniqueness checks below.
    var validPublishedRoot: Bool {
        guard proof == nil, let publishedMove, origins.count == 1, let origin = origins.first,
              origin.valid, origin.ply == 1, origin.label.hasPrefix("Lichess · "),
              line.moves.count == 1, let start = line.boards.first, start.reversibleCount < 8,
              board.legalMoves.count > 1, board.parse(publishedMove)?.uci == publishedMove else { return false }
        return first == nil && latest == nil && card == nil && !retired
    }

    var valid: Bool {
        guard let proof, publishedMove == nil, !origins.isEmpty, origins.first?.ply == line.moves.count, origins.allSatisfy(\.valid),
              Set(origins.map(\.key)).count == origins.count,
              line.ended == nil, !line.claimable, line.clock <= line.moves.count,
              board.legalMoves.count > 1, proof.uniqueness != nil, proof.valid(on: board),
              !proof.choices.dropFirst().contains(where: { $0.firstMove?.grade == .sound }),
              let best = board.parse(proof.best), first == nil ? latest == nil : latest != nil else { return false }
        switch proof.kind {
        case .tactic, .defense, .prevention: break
        case .transition, .exchange, .simplify:
            guard board.captures(best) && (board.winsExchange(best) || proof.exact) else { return false }
        default: return false
        }
        return [first, latest].compactMap { $0 }.allSatisfy { attempt in
            if attempt.hint { return attempt.grade == .miss && attempt.move == nil }
            guard let move = attempt.move, board.parse(move)?.uci == move else { return false }
            return move != proof.best || attempt.grade == .sound
        }
    }

    public func cached(_ move: Move) -> Assessment? { proof?.match(move) }

    func mateAssessment(_ move: Move) -> Assessment? {
        guard let solution, proof?.uniqueness != nil else { return nil }
        return line.mateAssessment(move: move, solution: solution, verified: true)
    }

    mutating func restoreMiss(_ attempt: ReferenceAttempt?) {
        first = attempt
        latest = attempt
    }

    mutating func retire() { retired = true }

    mutating func link(_ source: ReferenceOrigin) {
        guard !origins.contains(where: { $0.key == source.key }) else { return }
        origins.append(source)
    }

    mutating func record(_ move: Move?, result: Assessment?, retry: Bool, blind: Bool, now: Date,
                         schedule: Bool = true, context: TrainingContext? = nil) throws {
        guard let proof, retry ? (!retired && latest?.grade == .miss) : available(at: now) else { throw LabError.invalid }
        if let move {
            guard board.legalMoves.contains(move) else { throw LabError.invalid }
            if let result {
                guard Decision.validate(result, on: board, for: move),
                      cached(move) != nil || (result.comparisonBudgets == MixedSearch.budgets && result.scores != nil)
                      || result == mateAssessment(move)
                else { throw LabError.invalid }
                if result.stable && result.grade == .sound && move.uci != proof.best { retired = true }
            }
        } else if retry || result != nil { throw LabError.invalid }
        // Retry can retire an ambiguous puzzle but cannot rewrite any score or date.
        latestRetry = retry ? context : nil
        if retry { return }
        let grade: Assessment.Grade? = move == nil ? .miss : result?.stable == true ? result?.grade : nil
        let attempt = ReferenceAttempt(date: now, move: move?.uci, hint: move == nil,
                                       grade: grade, blind: blind && first == nil, interactions: context.map { [0: $0] })
        if first == nil { first = attempt }
        latest = attempt
        guard schedule, let grade, !retired, card != nil || grade == .miss else { return }
        let old = card ?? FSRSDefaults().createEmptyCard(now: now)
        var updated = try Practice.scheduler.next(card: old, now: now, grade: grade == .miss ? .again : .good).card
        if grade == .miss {
            updated.due = now.addingTimeInterval(86400)
            updated.scheduledDays = 1
        }
        card = updated
    }
}

public struct ReferenceDeck: Sendable {
    public internal(set) var puzzles = [ReferencePuzzle]()
    public internal(set) var unreadable = 0
    var checked = Set<String>()
    var links = ReferenceLinks()
    var seen: Set<String> { links.seen }
    var cursors = [String: Int]()
    var rotation = [String]()

    /// Never give the player a second decision from a game they just reviewed.
    public static func round(_ ready: [ReferencePuzzle], limit: Int = 5) -> [ReferencePuzzle] {
        round(ready, limit: limit, sources: [:])
    }

    public func practiceRound(_ ready: [ReferencePuzzle]) -> [ReferencePuzzle] {
        Self.round(ready, limit: 5, sources: links.sources)
    }

    static func round(_ ready: some Sequence<ReferencePuzzle>, limit: Int, sources: [String: Set<String>]) -> [ReferencePuzzle] {
        guard limit > 0 else { return [] }
        var games = Set<String>()
        var result = [ReferencePuzzle]()
        for puzzle in ready where puzzle.eligibleForStudy {
            let links = sources[puzzle.id] ?? puzzle.gameKeys
            guard games.isDisjoint(with: links) else { continue }
            result.append(puzzle)
            if result.count == limit { break }
            games.formUnion(links)
        }
        return result
    }

    public var blindGrades: [Assessment.Grade] {
        puzzles.compactMap { $0.first?.blind == true ? $0.first?.grade : nil }
    }

    public func ready(at now: Date = .now) -> [ReferencePuzzle] {
        puzzles.filter { $0.eligibleForStudy && $0.available(at: now) }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }
}

/// Both the live store and a restored store use these definitions. Feedback
/// is optional until a qualifying first attempt has been displayed.
enum PuzzleTable: String, CaseIterable {
    case puzzles, visits, checked, seen, related, examples, exampleLinks, classified, invitations, dailyTurns, rotation
    case pendingExampleFeedback

    var definition: String {
        switch self {
        case .puzzles, .dailyTurns: "id TEXT PRIMARY KEY, record BLOB NOT NULL"
        case .visits: "id TEXT, record BLOB NOT NULL"
        case .checked, .seen, .related, .classified: "id TEXT PRIMARY KEY"
        case .examples: "id TEXT PRIMARY KEY, csv INTEGER, record BLOB"
        case .exampleLinks: "id TEXT, game TEXT, PRIMARY KEY(id, game)"
        case .invitations: "id TEXT PRIMARY KEY, record BLOB"
        case .rotation: "id TEXT PRIMARY KEY, cursor INTEGER NOT NULL"
        case .pendingExampleFeedback: "id TEXT PRIMARY KEY, exampleID TEXT NOT NULL, shown REAL NOT NULL"
        }
    }

    func create(attached: Bool = false) -> String {
        "CREATE TABLE IF NOT EXISTS \(attached ? "puzzleStore." : "")\(rawValue) (\(definition))"
    }
}

/// The personal store, its revision and practice blob are never opened here.
/// One row per verified position and one append per scored visit.
public actor ReferencePuzzleStore {
    public static let shared = ReferencePuzzleStore(file: AppPaths.references.appendingPathComponent("puzzles-v1.sqlite"),
                                                    includeStarters: true)
    let includeStarters: Bool
    var starters: [String: UnfamiliarExample]?
    private let file: URL
    private var scanning = false
    var preparingExamples = false
    var removingExamples = false

    public init(file: URL, includeStarters: Bool = false) {
        self.file = file
        self.includeStarters = includeStarters
    }

    var hasExamples: Bool { includeStarters || hasStorage }
    var hasStorage: Bool { FileManager.default.fileExists(atPath: file.path) }

    // Stay off the store actor, including when another window is writing.
    // Never create a database or migrate tables for a speculative read.
    nonisolated func readExamples<T>(_ body: (Connection?) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file.path) else { return try body(nil) }
        return try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            sqlite3_busy_timeout(db.handle, 0)
            return try db.transaction(readOnly: true) { try body($0) }
        }
    }

    func access<T>(_ body: (Connection) throws -> T) throws -> T {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try Connection.transaction(path: file.path) { db in
            for table in PuzzleTable.allCases where table != .pendingExampleFeedback {
                try db.run(table.create())
            }
            let result = try body(db)
            try Task.checkCancellation()
            return result
        }
    }

    /// A scheduled card and its first visit are saved together. Look up only visited
    /// roots and replay a proof only if its card could already be due.
    public func dueReviews(linked: Set<String>, now: Date) throws -> [ReferencePuzzle] {
        try Task.checkCancellation()
        guard !linked.isEmpty, hasStorage else { return [] }
        struct Schedule: Decodable { let card: Card? }
        return try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            var puzzles = [ReferencePuzzle]()
            let decoder = JSONDecoder()
            try db.records("SELECT id, record FROM puzzles WHERE id IN (SELECT id FROM visits)") { key, data in
                try Task.checkCancellation()
                guard let scheduled = try? decoder.decode(Schedule.self, from: data),
                      let card = scheduled.card, card.due <= now,
                      let puzzle = try? decoder.decode(ReferencePuzzle.self, from: data),
                      puzzle.id == key, let due = puzzle.due, due <= now,
                      puzzle.origins.contains(where: { linked.contains($0.digest) }),
                      puzzle.eligibleForStudy, puzzle.valid else { return }
                puzzles.append(puzzle)
            }
            try Task.checkCancellation()
            return puzzles.sorted { ($0.due ?? .distantFuture, $0.id) < ($1.due ?? .distantFuture, $1.id) }
        }
    }

    public func load() throws -> ReferenceDeck {
        try access { db in
            var deck = ReferenceDeck()
            deck.links = try ReferenceLinks(db)
            try db.statement("SELECT id,record FROM puzzles ORDER BY rowid DESC") { statement in
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw db.failure }
                    guard let key = sqlite3_column_text(statement, 0),
                          let puzzle = try? decode(statement, column: 1, key: String(cString: key)) else {
                        deck.unreadable += 1
                        continue
                    }
                    deck.links.include(puzzle)
                    deck.puzzles.append(puzzle)
                }
            }
            try db.query("SELECT id FROM checked") { deck.checked.insert(String(decoding: $0, as: UTF8.self)) }
            try db.statement("SELECT id,cursor FROM rotation ORDER BY rowid") { statement in
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, let key = sqlite3_column_text(statement, 0) else { throw db.failure }
                    let digest = String(cString: key)
                    deck.rotation.append(digest)
                    deck.cursors[digest] = Int(sqlite3_column_int64(statement, 1))
                }
            }
            return deck
        }
    }

    nonisolated func current(_ key: String, in db: Connection) throws -> ReferencePuzzle? {
        try db.statement("SELECT record FROM puzzles WHERE id = ?") { statement in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw db.failure }
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW else { throw db.failure }
            return try decode(statement, column: 0, key: key)
        }
    }

    private nonisolated func decode(_ statement: OpaquePointer, column: Int32, key: String) throws -> ReferencePuzzle {
        guard let bytes = sqlite3_column_blob(statement, column) else { throw LabError.invalid }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        let puzzle = try JSONDecoder().decode(ReferencePuzzle.self, from: data)
        guard puzzle.id == key, puzzle.valid else { throw StorageError("Unreadable puzzle. The original is unchanged.") }
        return puzzle
    }

    func save(_ puzzle: ReferencePuzzle, in db: Connection) throws -> ReferencePuzzle {
        var copy = puzzle
        copy.revision = UUID()
        try write(copy, in: db)
        return copy
    }

    private func write(_ puzzle: ReferencePuzzle, in db: Connection) throws {
        guard puzzle.valid else { throw LabError.invalid }
        try db.run("INSERT OR REPLACE INTO puzzles VALUES (?,?)", key: puzzle.id, data: JSONEncoder().encode(puzzle))
    }

    @discardableResult
    func finish(_ candidate: ReferenceCandidate, puzzle: ReferencePuzzle?) throws -> Bool {
        try access { db in
            // A second window may already have committed this origin. The
            // marker and any proof or link share the same transaction.
            try db.run("INSERT OR IGNORE INTO checked VALUES (?)", key: candidate.origin.key)
            guard sqlite3_changes(db.handle) == 1 else { return false }
            let existing = try current(candidate.line.key, in: db)
            if var copy = existing {
                copy.link(candidate.origin)
                // An extra replay link leaves the proof and grade untouched.
                // Keep the revision held by a paused daily turn.
                try write(copy, in: db)
            } else if let puzzle {
                guard puzzle.origins.first == candidate.origin, puzzle.line.moves == candidate.line.moves,
                      puzzle.line.boards.first == candidate.line.boards.first else { throw LabError.invalid }
                _ = try save(puzzle, in: db)
            }
            return existing == nil && puzzle != nil
        }
    }

    func markSeen(_ board: Position, in db: Connection) throws {
        if board.needsTables { try db.run("INSERT OR IGNORE INTO related VALUES (?)", key: board.labFamily) }
        try db.run("INSERT OR IGNORE INTO seen VALUES (?)", key: board.referenceKey.base64EncodedString())
    }

    @discardableResult
    public func expose(_ board: Position) throws -> Bool {
        try access { db in
            try markSeen(board, in: db)
            return sqlite3_changes(db.handle) == 1
        }
    }

    /// A position viewed in the game browser spends the whole game, even
    /// when another archive or puzzle CSV supplies a different ply later.
    public func expose(_ board: Position, digest: String, row: Int, lichessID: String?) throws {
        let origin = ReferenceOrigin(digest: digest, row: row, ply: 0, label: "", lichessID: lichessID)
        guard origin.valid else { throw LabError.invalid }
        try access { db in
            try markSeen(board, in: db)
            for key in origin.gameKeys {
                try db.run("INSERT OR IGNORE INTO related VALUES (?)", key: key)
            }
        }
    }

    public func answer(_ puzzle: ReferencePuzzle, move: Move?, result: Assessment?, blind: Bool,
                       retry: Bool = false, now: Date = .now, turnID: UUID? = nil,
                       context: TrainingContext? = nil) throws -> ReferencePuzzle {
        try access { db in
            guard var stored = try current(puzzle.id, in: db), stored.revision == puzzle.revision,
                  !stored.retired else { throw StorageError("This puzzle changed. Reopen the set to refresh it.") }
            let pending = try turnID.flatMap { try cursor($0, in: db) }
            try stored.record(move, result: move.flatMap(stored.cached) ?? result, retry: retry, blind: blind,
                              now: now, context: pending?.pending == nil ? context : pending?.pendingContext)
            if !retry, let attempt = stored.latest {
                try db.run("INSERT INTO visits VALUES (?,?)", key: stored.id, data: JSONEncoder().encode(attempt))
            }
            let updated = try save(stored, in: db)
            if let turnID {
                try recordDailyReference(turnID, in: db, puzzle: updated, move: move,
                                         result: move.flatMap(puzzle.cached) ?? result, retry: retry)
            }
            return updated
        }
    }
}

#if os(macOS)
public extension ReferenceSource {
    func replay(_ origin: ReferenceOrigin, matching board: Position) async throws -> ReferenceGame {
        guard origin.digest == id else { throw LabError.changed }
        var summary = ReferenceSummary(id: origin.row, white: "", black: "", event: "", year: nil, result: "")
        summary.ply = origin.ply
        return try await replay(summary, matching: board)
    }
}

public struct ReferenceBatch: Sendable, Equatable {
    public var examined = 0
    public var added = 0
    public var linked = 0
    public var skipped = 0
    public var more = false
    public var games = 0
}

/// Keep the batch, its search budget and its ordered checkpoints alive while
/// game work borrows the engines. Only unfinished searches need to restart.
@MainActor public final class ReferenceScanPriority {
    private let waiting: @MainActor () -> Bool
    private var active = [UUID: Task<ReferencePuzzle?, Error>]()

    package init(waiting: @escaping @MainActor () -> Bool) {
        self.waiting = waiting
    }

    package func interrupt() {
        for task in active.values { task.cancel() }
    }

    func waitUntilReady() async throws {
        try Task.checkCancellation()
        while waiting() {
            // Observe before suspending, including when a short recheck ends
            // before the canceled engine has finished draining its reply.
            let (changes, signal) = AsyncStream<Void>.makeStream()
            let blocked = withObservationTracking { waiting() } onChange: { signal.finish() }
            if blocked { for await _ in changes {} }
            try Task.checkCancellation()
        }
    }

    func check(publicScan: Bool = false,
               _ search: @escaping @MainActor () async throws -> ReferencePuzzle?) async throws -> ReferencePuzzle? {
        let id = UUID()
        defer { active[id] = nil }
        var retryPreemption = publicScan
        while true {
            try Task.checkCancellation()
            let task = Task {
                try await waitUntilReady()
                return try await search()
            }
            active[id] = task
            do {
                return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            } catch is CancellationError {
                try Task.checkCancellation()
                if task.isCancelled || waiting() { continue }
                // A private worker can preempt an opportunistic scan and finish
                // a short check within one UI update. Revalidate access and the
                // engine session on one retry, never spin on a failed route.
                guard retryPreemption else { throw CancellationError() }
                retryPreemption = false
            }
        }
    }
}

public extension ReferencePuzzleStore {
    // Checkpoint only a completed comparison. Interrupted work stays eligible.
    // One bounded pass through the visible page prevents an unbounded engine job.
    func generate(source: ReferenceSource, rows: [ReferenceSummary], engine: LocalEngine,
                  publicScan: Bool = false,
                  priority: ReferenceScanPriority? = nil,
                  canScan: @escaping @MainActor @Sendable () -> Bool = { true },
                  progress: @MainActor @Sendable (ReferenceBatch) -> Void) async throws -> ReferenceBatch {
        guard await canScan() else { throw CancellationError() }
        guard !source.isArchive else { throw LabError.unavailable }
        guard !scanning else { throw StorageError("A reference scan is already running.") }
        scanning = true
        defer { scanning = false }
        let previous = try load()
        let ids = Set(rows.prefix(50).map(\.id))
        let records = try await source.records(Array(ids))
        try source.checkFile()
        return try await scan(source: source, records: records, previous: previous, missing: ids.count - records.count,
                              engine: engine, publicScan: publicScan, priority: priority, canScan: canScan, progress: progress)
    }

    private struct Scan {
        let source: ReferenceSource
        let engine: LocalEngine
        let epoch: UUID?
        let limit: Int
        let publicScan: Bool
        let priority: ReferenceScanPriority?
        let canScan: @MainActor @Sendable () -> Bool
        var saved: Set<String>
        var batch = ReferenceBatch()
        var searches = 0
        var pending = [ReferenceCandidate]()
        var capacity: Int { min(limit, 12 - searches, 5 - batch.added) }

        func validate() async throws {
            try await priority?.waitUntilReady()
            guard await canScan(), await engine.backgroundSession == epoch else { throw CancellationError() }
            try Task.checkCancellation()
            try source.checkFile()
        }
    }

    // Each wave can fit even if every candidate qualifies. Completion order
    // must never choose which history supplies a proof or gets the last slot.
    private func verifyPending(_ work: inout Scan,
                               progress: @MainActor @Sendable (ReferenceBatch) -> Void) async throws {
        guard !work.pending.isEmpty else { return }
        try await work.validate()
        let wave = work.pending, engine = work.engine, publicScan = work.publicScan, canScan = work.canScan
        let priority = work.priority, epoch = work.epoch
        work.pending.removeAll()
        work.searches += wave.count
        typealias Proof = Result<ReferencePuzzle?, Error>
        try await withThrowingTaskGroup(of: (Int, Proof).self) { group in
            for (index, lead) in wave.enumerated() {
                group.addTask {
                    @MainActor func search() async throws -> ReferencePuzzle? {
                        guard !Task.isCancelled, canScan(), engine.backgroundSession == epoch else { throw CancellationError() }
                        return try await engine.referencePuzzle(lead, publicScan: publicScan)
                    }
                    do {
                        if let priority { return (index, .success(try await priority.check(publicScan: publicScan, search))) }
                        return (index, .success(try await search()))
                    }
                    catch { return (index, .failure(error)) }
                }
            }
            var results = [Int: Proof]()
            var next = 0
            while let (index, result) = try await group.next() {
                try Task.checkCancellation()
                results[index] = result
                while let answer = results.removeValue(forKey: next) {
                    let lead = wave[next]
                    next += 1
                    try await work.validate()
                    do {
                        if try finish(lead, puzzle: answer.get()) {
                            work.saved.insert(lead.line.key)
                            work.batch.added += 1
                        }
                        work.batch.examined += 1
                    } catch LabError.unavailable {
                        work.batch.skipped += 1
                    }
                    await progress(work.batch)
                }
            }
        }
    }

    private func scan(source: ReferenceSource, records: [ReferenceRecord], previous: ReferenceDeck,
                      missing: Int = 0, matching: ReferenceFocus? = nil, excluding: ReferenceExposure? = nil,
                      engine: LocalEngine, publicScan: Bool = false,
                      priority: ReferenceScanPriority? = nil,
                      canScan: @escaping @MainActor @Sendable () -> Bool,
                      progress: @MainActor @Sendable (ReferenceBatch) -> Void) async throws -> ReferenceBatch {
        // Keep a single candidate in flight on an explicitly selected public
        // page. The next game must never wait behind a wave of puzzle jobs.
        var work = Scan(source: source, engine: engine, epoch: await engine.backgroundSession,
                        limit: publicScan ? 1 : await engine.workerCount, publicScan: publicScan,
                        priority: priority, canScan: canScan, saved: Set(previous.puzzles.map(\.id)))
        work.batch.skipped = missing
        for row in records {
            try Task.checkCancellation()
            if work.capacity == 0 {
                work.batch.more = true
                break
            }
            work.batch.games += 1
            if matching != nil {
                let origin = ReferenceOrigin(digest: source.id, row: row.id, ply: 0, label: "", lichessID: row.lichessID)
                guard previous.links.related.isDisjoint(with: origin.gameKeys),
                      excluding?.linkedGames.isDisjoint(with: origin.gameKeys) != false else { continue }
            }
            let leads: [ReferenceCandidate]
            do {
                let game = try ReferenceGame(row)
                let phases = matching.map { _ in GamePhases(game.positions) }
                leads = try ReferenceCandidate.scan(game, digest: source.id,
                                                    summary: row.summary, skipping: previous.checked) { board, ply in
                    guard let matching, let phases else { return true }
                    let key = board.referenceKey.base64EncodedString()
                    return !previous.seen.contains(key) && excluding?.contains(board) != true
                        && matching.possible(board, phase: phases.at(ply))
                }
            } catch {
                try Task.checkCancellation()
                work.batch.skipped += 1
                continue
            }
            // A focused batch samples several games before spending its whole budget.
            for lead in leads.prefix(matching == nil ? 12 : 2) {
                try Task.checkCancellation()
                let key = lead.line.key
                // Resolve an earlier occurrence before linking a duplicate. If
                // it failed, this distinct legal history still gets its chance.
                if work.saved.contains(key) || work.pending.contains(where: { $0.line.key == key }) {
                    try await verifyPending(&work, progress: progress)
                }
                if work.saved.contains(key) {
                    try await work.validate()
                    try finish(lead, puzzle: nil)
                    work.batch.linked += 1
                    await progress(work.batch)
                } else {
                    guard work.capacity > 0 else {
                        work.batch.more = true
                        return work.batch
                    }
                    work.pending.append(lead)
                    if work.pending.count == work.capacity { try await verifyPending(&work, progress: progress) }
                }
            }
            if leads.count == 12 { work.batch.more = true }
        }
        try await verifyPending(&work, progress: progress)
        try await work.validate()
        return work.batch
    }

    /// Saved matches take precedence. Otherwise sample one small page from
    /// the least recently visited available source, retaining a cursor per digest.
    func personalized(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                      sources: [ReferenceSource], engine: LocalEngine,
                      canScan: @escaping @MainActor @Sendable () -> Bool = { true },
                      progress: @MainActor @Sendable (ReferenceBatch) -> Void) async throws -> ReferenceSelection {
        guard !scanning else { throw StorageError("A reference scan is already running.") }
        scanning = true
        defer { scanning = false }
        let focus = try await ReferenceFocus(games: games, analyses: analyses, practice: practice)
        guard !focus.targets.isEmpty else {
            return ReferenceSelection(message: focus.emptyMessage)
        }
        let history = try ReferenceExposure(games: games, practice: practice)
        let previous = try load()
        func selection(_ deck: ReferenceDeck, fallback: String) -> ReferenceSelection {
            let matches = deck.matches(focus, excluding: history)
            let reasons = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, focus.match($0)?.explanation ?? "") })
            return ReferenceSelection(puzzles: matches, reasons: reasons, message: matches.isEmpty ? fallback : nil)
        }
        let saved = selection(previous, fallback: "Link a collection to search for new examples.")
        let sources = sources.filter { !$0.isArchive }
        guard saved.puzzles.isEmpty, !sources.isEmpty else { return saved }
        guard await canScan() else {
            return ReferenceSelection(message: "No fresh saved matches. Try again after game analysis.")
        }
        guard await engine.url != nil else {
            return ReferenceSelection(message: "No fresh saved matches. Connect Stockfish to look for more.")
        }
        let ordered = sources.sorted {
            (previous.rotation.firstIndex(of: $0.id) ?? -1) < (previous.rotation.firstIndex(of: $1.id) ?? -1)
        }
        var unavailable: Error?
        for source in ordered {
            try Task.checkCancellation()
            let records: [ReferenceRecord]
            do {
                let cursor = previous.cursors[source.id] ?? -1
                let page = try await source.chunk(after: cursor, limit: 12)
                if page.isEmpty && cursor >= 0 {
                    records = try await source.chunk(after: -1, limit: 12)
                } else { records = page }
                try source.checkFile()
            } catch {
                try Task.checkCancellation()
                unavailable = error
                continue
            }
            let batch = try await scan(source: source, records: records, previous: previous,
                                       matching: focus, excluding: history, engine: engine, canScan: canScan, progress: progress)
            let next = records.prefix(batch.games).last?.id ?? -1
            try source.checkFile()
            try access { db in
                try db.run("INSERT OR REPLACE INTO rotation VALUES (?,\(next))", key: source.id)
            }
            await progress(batch)
            return selection(try load(), fallback: "No fresh match in this batch. Try the next batch or practice the regular set.")
        }
        throw unavailable ?? LabError.unavailable
    }
}

public struct ReferenceSelection: Sendable {
    public let puzzles: [ReferencePuzzle]
    public let reasons: [String: String]
    public let message: String?

    init(puzzles: [ReferencePuzzle] = [], reasons: [String: String] = [:], message: String?) {
        self.puzzles = puzzles
        self.reasons = reasons
        self.message = message
    }
}
#endif
