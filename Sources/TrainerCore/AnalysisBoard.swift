import Foundation

/// A temporary variation tree. Only moves played here or explicitly opened
/// by the player enter the tree. Earlier game moves stay in Stockfish's history.
public struct AnalysisBoard: Sendable, Identifiable {
    public let id = UUID()
    public private(set) var history: LabLine
    private let start: Int
    // Each branch stores one edge per move, including transpositions reached by different paths.
    private var branches: [[(move: Move, child: Int)]] = [[]]
    private var trail = [0]
    public var position: Position { history.board }
    public var ply: Int { history.moves.count - start }
    public var continuations: [Move] { branches[trail[ply]].map(\.move) }
    public var lastMove: Move? { ply > 0 ? history.moves.last : nil }
    public var canPlay: Bool { history.ended == nil && history.moves.count < 8192 }

    public init(start position: Position = Position()) throws {
        try self.init(line: LabLine(start: position))
    }

    public init(game: Game, ply: Int, continuation: [String] = []) throws {
        guard game.positions.indices.contains(ply) else { throw LabError.invalid }
        try self.init(line: LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply))),
                      continuation: continuation)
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
        let node = trail[ply]
        let child: Int
        if let index = branches[node].firstIndex(where: { $0.move == move }) {
            child = branches[node].remove(at: index).child
        } else {
            child = branches.count
            branches.append([])
        }
        branches[node].insert((move, child), at: 0)
        trail.append(child)
        history.append(move)
        return true
    }

    public mutating func goBack(to ply: Int) {
        guard (0...self.ply).contains(ply) else { return }
        trail.removeLast(self.ply - ply)
        history = history.prefix(start + ply)
    }

    /// Install a selected engine line atomically. Show only its first move
    /// until the user steps forward or chooses another reply.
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
