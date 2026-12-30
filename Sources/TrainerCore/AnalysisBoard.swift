import Foundation

/// A temporary variation tree. Stockfish gets only the path to the current position.
public struct AnalysisBoard: Sendable, Identifiable {
    public let id = UUID()
    public private(set) var history: LabLine
    private let start: Int

    /// An edge belongs to a path, even when two paths reach the same position.
    public struct Step: Identifiable, Sendable {
        public let id: Int
        public let move: Move
        public let san: String
    }

    private var branches: [[Step]] = [[]]
    private var trail = [0]
    // Allocate the recorded path first. Its node IDs equal their plies.
    private var game: [Step]?
    public var currentID: Int { trail[ply] }
    public var root: Position { history.boards[start] }
    /// First deviation from the recorded moves, even if the boards later transpose.
    public private(set) var gameFork: Int?
    public var position: Position { history.board }
    public var ply: Int { history.moves.count - start }
    public var lastMove: Move? { ply > 0 ? history.moves.last : nil }
    public var canPlay: Bool { history.ended == nil && history.moves.count < 8192 }

    public var continuations: [Move] { branches[currentID].map(\.move) }

    /// Outside game review the most recently played line takes the first slot.
    public var mainLine: [Step] {
        if let game { return game }
        return branches[0].first.map(line) ?? []
    }

    public func variations(after id: Int) -> [[Step]] {
        guard branches.indices.contains(id) else { return [] }
        // After the recorded game's last move every reply is a variation.
        let skip = id == game?.count ? 0 : 1
        return branches[id].dropFirst(skip).map(line)
    }

    private func line(from first: Step) -> [Step] {
        var result = [first]
        var node = first.id
        while let next = branches[node].first {
            result.append(next)
            node = next.id
        }
        return result
    }

    public init(start position: Position = Position()) throws {
        try self.init(line: LabLine(start: position))
    }

    /// Start sparring or a position search with the prefix alone.
    public init(game: Game, ply: Int, continuation: [String] = []) throws {
        guard game.positions.indices.contains(ply) else { throw LabError.invalid }
        try self.init(line: LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply))),
                      continuation: continuation)
    }

    /// Only completed game replays offer the recorded continuation. Practice
    /// and puzzle feedback must never supply the unseen moves of a game.
    public init(reviewing game: Game, ply: Int, continuation: [String] = []) throws {
        try self.init(start: game.positions[0], moves: game.moves, san: game.san, ply: ply)
        try add(continuation)
    }

    public init(reviewing game: ReferenceGame, ply: Int) throws {
        try self.init(start: game.positions[0], moves: game.moves, san: game.san, ply: ply)
    }

    private init(start: Position, moves: [Move], san: [String], ply: Int) throws {
        try self.init(start: start)
        // Stop at an automatic draw even if the imported score continues.
        var replay = history
        _ = replay.advance(to: moves.count, in: moves)
        guard replay.boards.indices.contains(ply), san.count == moves.count else { throw LabError.invalid }
        let recorded = replay.moves.enumerated().map { Step(id: $0 + 1, move: $1, san: san[$0]) }
        game = recorded
        branches = recorded.map { [$0] } + [[]]
        trail = Array(0...ply)
        history = replay.prefix(ply)
    }

    public init(decision: Decision, continuation: [String]) throws {
        try self.init(line: decision.replayLine(), continuation: continuation)
    }

    /// A finished Lab review can branch from the visible comparison instead
    /// of the move played. Never include later moves or change the saved run.
    public init(reviewing run: LabRun, through index: Int, alternative: Move? = nil) throws {
        guard run.finished != nil, run.waiting == nil, (run.start...run.ply).contains(index),
              alternative == nil || index > run.start else { throw LabError.invalid }
        try self.init(line: run.seed.line)
        for ply in run.start..<index {
            let move = ply == index - 1 ? alternative ?? run.line.moves[ply] : run.line.moves[ply]
            guard play(move) else { throw LabError.invalid }
        }
    }

    public init(line: LabLine, continuation: [String] = []) throws {
        history = line
        start = line.moves.count
        try add(continuation)
    }

    public var notation: [String] {
        (start..<history.moves.count).map { i in
            let before = history.boards[i]
            let number = before.turn == .white ? "\(before.fullmoveNumber)." :
                (i == start ? "\(before.fullmoveNumber)…" : "")
            return number + history.notation(i)
        }
    }

    @discardableResult public mutating func play(_ move: Move) -> Bool {
        guard canPlay, position.legalMoves.contains(move) else { return false }
        let node = currentID
        let recorded = gameFork == nil && ply < (game?.count ?? 0)
        let step: Step
        if let index = branches[node].firstIndex(where: { $0.move == move }) {
            step = branches[node][index]
            if !recorded && index > 0 {
                branches[node].remove(at: index)
                branches[node].insert(step, at: 0)
            }
        } else {
            step = Step(id: branches.count, move: move, san: position.san(move))
            branches[node].insert(step, at: recorded ? 1 : 0)
            branches.append([])
        }
        if let game, gameFork == nil, step.id > game.count { gameFork = ply }
        trail.append(step.id)
        history.append(move)
        return true
    }

    /// Reuse the tree when returning to the game or joining a report preview.
    /// Validate the whole path before changing the visible position.
    public mutating func seekGame(to ply: Int, continuation: [String] = []) throws {
        guard let game, (0...game.count).contains(ply) else { throw LabError.invalid }
        var next = self
        let common = min(gameFork ?? self.ply, ply)
        if common < self.ply { next.goBack(to: common) }
        for step in game[common..<ply] {
            guard next.play(step.move) else { throw LabError.invalid }
        }
        if !continuation.isEmpty { try next.add(continuation) }
        self = next
    }

    /// Jump between two displayed lines via their shared prefix.
    public mutating func select(_ path: [Step]) {
        let common = zip(trail.dropFirst(), path).prefix { $0 == $1.id }.count
        var next = self
        next.goBack(to: common)
        for step in path.dropFirst(common) {
            guard next.branches[next.currentID].contains(where: { $0.id == step.id && $0.move == step.move }),
                  next.play(step.move) else { return }
        }
        self = next
    }

    public mutating func goBack(to ply: Int) {
        guard (0...self.ply).contains(ply) else { return }
        if let gameFork, ply <= gameFork { self.gameFork = nil }
        trail.removeLast(self.ply - ply)
        history = history.prefix(start + ply)
    }

    /// Install the full line atomically, advancing the board by one move.
    public mutating func openVariation(_ moves: [String]) throws {
        guard !moves.isEmpty else { throw LabError.invalid }
        var next = self
        try next.add(moves)
        next.goBack(to: ply + 1)
        self = next
    }

    private mutating func add(_ moves: [String]) throws {
        guard moves.count <= 256, let steps = position.replay(moves) else { throw LabError.invalid }
        for step in steps {
            guard play(step.move) else { throw LabError.invalid }
        }
    }
}

public extension Library {
    /// Track familiarity with a personal study board. A free setup never creates
    /// a game, grade or scheduled card. Revisiting a waiting exercise breaks the blind.
    func sawAnalysisBoard(_ board: Position, gameID: String?, now: Date = .now) {
        let key = board.practiceKey
        let study = gameID.flatMap { id -> String? in
            guard gamesByID[id] != nil,
                  practice.measurements?.studyViews?.contains(where: { $0.gameID == id && $0.board == key }) != true
            else { return nil }
            return id
        }
        let exposed = [practice.currentObservation, practice.labObservation].compactMap { $0 }.filter { index in
            guard let row = practice.measurements?.records[index], row.has(.displayed),
                  !row.has(.solution), row.answer == nil else { return false }
            if row.board == key { return true }
            // A pasted FEN can go straight to the submitted move without ever
            // visiting the exercise root. Follow only the player's own line.
            guard let prompt = row.pending else { return false }
            switch row.origin {
            case .exercise(let exercise):
                let root = Decision(exercise, library: gamesByID)?.position
                let line = practice.active?.thinking?.draft.line ?? [prompt.move]
                return root?.replay(line)?.contains { $0.position.practiceKey == key } == true
            case .lab:
                guard let root = lab.current?.seed.line.board else { return false }
                return prompt.preview(from: root)?.position.practiceKey == key
            }
        }
        guard study != nil || !exposed.isEmpty else { return }
        edit { state in
            if let study {
                if state.measurements == nil { state.measurements = ObservationLog() }
                state.measurements?.studyView(study, board: board, at: now)
            }
            for index in exposed { state.measurements?.mark(index, .solution, at: now) }
        }
    }
}
