import Foundation

extension LabExercise {
    var referenceGameKeys: Set<String> {
        guard case let .reference(digest, row, _) = source else { return [] }
        var keys: Set<String> = ["\(digest)/\(row)"]
        if let alias = referenceLichessID.flatMap(ReferenceOrigin.lichessKey) { keys.insert(alias) }
        return keys
    }
}

/// Join all origins by board, including transpositions discovered after a
/// first visit. Only unfamiliar selection consults this view, never FSRS.
struct ReferenceLinks: Equatable, Sendable {
    var seen = Set<String>()
    var related = Set<String>()
    var sources = [String: Set<String>]()
    var collectionIDs = Set<String>()

    init() {}

    init(_ db: Connection) throws {
        try db.query("SELECT id FROM seen") { seen.insert(String(decoding: $0, as: UTF8.self)) }
        try db.query("SELECT id FROM related") { related.insert(String(decoding: $0, as: UTF8.self)) }
        try db.records("SELECT id,game FROM exampleLinks") { key, data in
            let game = String(decoding: data, as: UTF8.self)
            sources[key, default: []].insert(game)
            if seen.contains(key) { related.insert(game) }
        }
    }

    mutating func include(_ puzzle: ReferencePuzzle) {
        let key = puzzle.id
        collectionIDs.insert(key)
        sources[key, default: []].formUnion(puzzle.gameKeys)
        if seen.contains(key) || puzzle.first != nil || puzzle.retired {
            // A visit excludes the game but is not itself a recorded display.
            related.formUnion(sources[key] ?? [])
            if puzzle.board.needsTables { related.insert(puzzle.board.labFamily) }
        }
    }

    func fresh(_ puzzle: ReferencePuzzle, excluding history: ReferenceExposure?, solution: [String]? = nil) -> Bool {
        let board = puzzle.board
        let games = sources[puzzle.id] ?? puzzle.gameKeys
        return !seen.contains(puzzle.id) && history?.contains(board) != true
            && (!board.needsTables || !related.contains(board.labFamily))
            && related.isDisjoint(with: games) && history?.linkedGames.isDisjoint(with: games) != false
            && !puzzle.exposes(history?.labProtectedBoards ?? [], solution: solution)
    }
}

extension ReferencePuzzle {
    // The lead-in and later turns of a combination can reveal a held board
    // even when the first decision is new.
    func exposes(_ protected: Set<String>, solution: [String]? = nil) -> Bool {
        guard !protected.isEmpty else { return false }
        if line.boards.suffix(2).contains(where: { protected.contains($0.practiceKey) }) { return true }
        guard let moves = solution ?? proof?.choices.first?.bestLine else { return false }
        return board.replay(moves)?.contains { protected.contains($0.position.practiceKey) } == true
    }
}

extension Library {
    package func availableReferencePuzzles(_ puzzles: [ReferencePuzzle]) -> [ReferencePuzzle] {
        let protected = practice.labProtectedBoards
        guard !protected.isEmpty else { return puzzles }
        return puzzles.filter { !$0.exposes(protected) }
    }
}

/// Membership only. Never copy personal boards or player identities to the reference database.
public struct ReferenceExposure: Equatable, Sendable {
    let labProtectedBoards: Set<String>
    private var boards = Set<Data>()
    var linkedGames = Set<String>()
    private var displayed = Set<String>()
    private var families = ChangedPosition.families

    static func gameKey(_ item: LibraryGame) -> String? {
        guard item.game.id.hasPrefix("lichess-") else { return nil }
        return ReferenceOrigin.lichessKey(String(item.game.id.dropFirst(8)))
    }

    init(games: [LibraryGame], practice: Practice) throws {
        labProtectedBoards = practice.labProtectedBoards
        for item in games {
            try Task.checkCancellation()
            if let key = Self.gameKey(item) { linkedGames.insert(key) }
            for board in item.game.positions {
                boards.insert(board.referenceKey)
                if board.needsTables { families.insert(board.labFamily) }
            }
        }
        if let log = practice.measurements {
            displayed.formUnion(log.records.lazy.filter { $0.has(.displayed) }.map(\.board))
            displayed.formUnion(log.records.lazy.filter { $0.has(.displayed) }.map(\.family))
            displayed.formUnion(log.reveals.map(\.board))
            displayed.formUnion(log.studyViews?.map(\.board) ?? [])
        }
        for attempt in practice.attempts where attempt.exercise.gameID == nil {
            if let decision = Decision(attempt.exercise, library: []) { boards.insert(decision.position.referenceKey) }
        }
        for view in practice.lab.views ?? [] {
            if let key = Data(base64Encoded: view.key) { boards.insert(key) }
            families.insert(view.family)
        }
        func mark(_ board: Position) {
            boards.insert(board.referenceKey)
            if board.needsTables { families.insert(board.labFamily) }
        }
        for run in practice.lab.history + [practice.lab.current].compactMap({ $0 }) {
            try Task.checkCancellation()
            linkedGames.formUnion(run.seed.referenceGameKeys)
            for board in run.line.boards.dropFirst(run.start) { mark(board) }
        }
        for entry in practice.lab.catalog?.entries ?? [] {
            try Task.checkCancellation()
            mark(entry.seed.line.board)
        }
    }

    public func contains(_ board: Position) -> Bool {
        boards.contains(board.referenceKey) || displayed.contains(board.practiceKey)
            || (board.needsTables && families.contains(board.labFamily))
    }
}

/// A feature describes the verified solution, never the reason for the miss.
struct ReferenceFocus: Sendable {
    enum Action: String, Sendable {
        case evade = "getting out of check"
        case check = "giving check"
        case capture = "capturing without check"
        case promote = "promoting a pawn"
        case quiet = "playing a non-capturing move without check"

        init(board: Position, move: Move) {
            if board.inCheck { self = .evade }
            else if move.promotion != nil { self = .promote }
            else if board.playing(move).inCheck { self = .check }
            else if board.captures(move) { self = .capture }
            else { self = .quiet }
        }
    }

    struct Target: Sendable {
        let context: Skill
        let action: Action
        let earlierGames: Int
        let laterGames: Int
        let pool: MaterialPool

        var explanation: String {
            "\(context.rawValue) · \(action.rawValue). This matched misses in \(earlierGames) earlier games and \(laterGames) in the newest fifth of one group (\(pool.label))."
        }
    }

    let targets: [Target]
    let emptyMessage: String

    init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice) async throws {
        let eligible = games.filter { $0.automaticPractice && $0.game.playedAt != nil }
        let confirmedEndings = await EndgameTables.shared.confirmedChoices(items: eligible, analyses: analyses)
        let groups = Dictionary(grouping: eligible, by: MaterialPool.init)
        var result = [Target]()
        var hasEnough = false
        for (pool, items) in groups {
            try Task.checkCancellation()
            let report = SkillReport(items: items, analyses: analyses, practice: practice, confirmedEndings: confirmedEndings)
            hasEnough = hasEnough || report.hasEnoughForRecurrence
            for pattern in report.patterns where pattern.eligibleForFocus {
                guard case .skill(let context) = pattern.id else { continue }
                var earlier = [Action: Set<String>](), later = [Action: Set<String>]()
                for row in pattern.examples where !row.disputed && row.grade == .miss {
                    let game = row.moment.item.id, board = row.moment.position
                    guard (context == .check) == board.inCheck,
                          let answer = analyses[game]?.results[row.moment.ply]?.assessment,
                          answer.witness?.best.first == answer.best, answer.scores?.usable == true,
                          answer.firstMove == nil || answer.firstMove?.grade == .miss,
                          let move = board.parse(answer.best) else { continue }
                    let action = Action(board: board, move: move)
                    if row.heldOut { later[action, default: []].insert(game) }
                    else { earlier[action, default: []].insert(game) }
                }
                for (action, past) in earlier where past.count >= 3 {
                    guard let recent = later[action], !recent.isEmpty else { continue }
                    result.append(Target(context: context, action: action, earlierGames: past.count,
                                         laterGames: recent.count, pool: pool))
                }
            }
        }
        try Task.checkCancellation()
        emptyMessage = SkillReport.emptyMessage(hasEnough: hasEnough)
        targets = result.sorted {
            (-$0.earlierGames, $0.context.rawValue, $0.action.rawValue, $0.pool.label) <
            (-$1.earlierGames, $1.context.rawValue, $1.action.rawValue, $1.pool.label)
        }
    }

    private func actions(_ board: Position, phase: Skill) -> [Target] {
        let context = board.inCheck ? .check : phase
        return targets.filter { $0.context == context }
    }

    func possible(_ board: Position, phase: Skill) -> Bool {
        let matches = actions(board, phase: phase)
        guard !matches.isEmpty else { return false }
        return board.legalMoves.contains { move in
            let action = Action(board: board, move: move)
            return matches.contains { $0.action == action }
        }
    }

    func match(_ puzzle: ReferencePuzzle) -> Target? {
        guard let best = puzzle.solution else { return nil }
        let action = Action(board: puzzle.board, move: best)
        let phase = GamePhases(puzzle.line.boards).at(puzzle.line.moves.count)
        return actions(puzzle.board, phase: phase).first { $0.action == action }
    }
}

extension ReferenceDeck {
    /// Manual sets can still include familiar positions. They cannot count
    /// toward the first blind score when either exposure record is missing.
    public func isFresh(_ puzzle: ReferencePuzzle, excluding history: ReferenceExposure?) -> Bool {
        guard let history else { return false }
        return puzzle.first == nil && !puzzle.retired && links.fresh(puzzle, excluding: history)
    }

    func matches(_ focus: ReferenceFocus, excluding history: ReferenceExposure) -> [ReferencePuzzle] {
        Self.round(puzzles.lazy.filter { puzzle in
            self.isFresh(puzzle, excluding: history) && focus.match(puzzle) != nil
        }, limit: 3, sources: links.sources)
    }
}

public extension ReferencePuzzleStore {
    nonisolated func exposure(games: [LibraryGame], practice: Practice) async throws -> ReferenceExposure {
        try ReferenceExposure(games: games, practice: practice)
    }
}
