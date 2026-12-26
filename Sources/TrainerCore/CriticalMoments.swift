import Foundation

/// A structural choice, independent of what happened in the game. A single blocked
/// file says nothing about whether the entire center can still be opened.
public struct CenterChoice: Sendable {
    public let captures: [Move]
    public let pushes: [Move]
    let waiting: [Move]

    public init?(_ board: Position) {
        let legal = board.legalMoves
        let center = [27, 28, 35, 36]
        let direction = board.turn == .white ? 8 : -8
        let enemy: Character = board.turn == .white ? "p" : "P"
        let pawnMoves = legal.filter { board.pieces[$0.from].lowercased() == "p" }
        var takes = [Move](), advances = [Move]()
        for capture in pawnMoves where capture.from % 8 != capture.to % 8 {
            let target = board.pieces[capture.to] == " " ? capture.to - direction : capture.to
            guard board.pieces[target] == enemy, center.contains(capture.from) || center.contains(target) else { continue }
            let pushes = pawnMoves.filter { $0.from == capture.from && $0.from % 8 == $0.to % 8 }
            guard !pushes.isEmpty else { continue }
            takes.append(capture)
            for move in pushes where !advances.contains(move) { advances.append(move) }
        }
        guard !takes.isEmpty else { return nil }
        captures = takes
        pushes = advances
        // En passant expires immediately. A different move cannot retain that option.
        waiting = legal.filter { move in
            takes.allSatisfy { board.pieces[$0.to] == enemy && move.from != $0.from && move.to != $0.to }
        }
    }

    enum PawnChange {
        case open, halfOpen, blocked(Int)
    }

    func pawnChange(_ move: Move, on board: Position, after child: Position) -> PawnChange? {
        if captures.contains(move) {
            let pawns = child.pieces.indices.filter { $0 % 8 == move.from % 8 && child.pieces[$0].lowercased() == "p" }
            if pawns.isEmpty { return .open }
            if !pawns.contains(where: { child.pieces[$0] == board.pieces[move.from] }) {
                return .halfOpen
            }
        }
        if pushes.contains(move) {
            let next = move.to + (board.turn == .white ? 8 : -8)
            if child.pieces.indices.contains(next), child.pieces[next] == (board.turn == .white ? "p" : "P") {
                return .blocked(next)
            }
        }
        return nil
    }

    public func explain(_ move: Move, on board: Position) -> String? {
        guard board.legalMoves.contains(move) else { return nil }
        let child = board.playing(move)
        let file = squareName(move.from).prefix(1)
        switch pawnChange(move, on: board, after: child) {
        case .open: return "The capture opens the \(file)-file. Which rook could use it?"
        case .halfOpen: return "The \(file)-file becomes half-open for you. Check the recapture."
        case .blocked(let next):
            return "The pawns on \(squareName(move.to)) and \(squareName(next)) block each other. Where is the next pawn break?"
        case nil: break
        }
        if captures.contains(move) {
            return "The pawn leaves \(squareName(move.from)). Check what can recapture on \(squareName(move.to))."
        }
        if pushes.contains(move) {
            return "The pawn gains space on \(squareName(move.to)). Check which pawn could challenge it."
        }
        if waiting.contains(move), let capture = captures.first {
            return "The pawns on \(squareName(capture.from)) and \(squareName(capture.to)) stay in contact. Who benefits if your opponent takes first?"
        }
        return nil
    }
}

public struct MomentStudy: Codable, Sendable {
    public enum Finding: String, Sendable {
        case narrow = "Narrow choice"
        case flexible = "Several sound moves"
        case unclear = "Unclear comparison"
    }

    public let choices: [Assessment]
    public let engine: String
    public let checked: Date
    let version: Int
    public var finding: Finding {
        guard choices.count >= 2, let leader = choices.first, leader.grade == .sound,
              let scores = leader.scores, min(scores.best, scores.earlyBest) >= 900 else { return .unclear }
        if choices.dropFirst().contains(where: { $0.grade == .sound }) { return .flexible }
        if choices.dropFirst().allSatisfy({ $0.grade == .miss && ($0.scores?.loss ?? 0) > 10 }) { return .narrow }
        return .unclear
    }

    /// Only the prefix and independent engine trials are available at this stage.
    init(trials: [MixedTrial], engine: String, now: Date = .now) {
        version = 1
        checked = now
        self.engine = engine
        guard trials.count >= 2, let top = trials.max(by: { $1.late.preferred(to: $0.late) }),
              top.early.agrees(with: top.late),
              trials.allSatisfy({ $0.early.expected <= top.early.expected + 60 }) else {
            choices = []
            return
        }
        let ordered = [top] + trials.filter { $0.move != top.move }
        choices = ordered.map { $0.assessment(against: top, practical: true) }
    }

    func valid(_ decision: Decision) -> Bool {
        guard version == 1, !engine.isEmpty else { return false }
        if choices.isEmpty { return true }
        let roots = Set(choices.compactMap(\.playedLine.first))
        guard let first = choices.first, first.bestLine == first.playedLine, roots.count == choices.count,
              choices.count >= 2, choices.count <= decision.position.legalMoves.count else { return false }
        return choices.allSatisfy { choice in
            guard let root = choice.playedLine.first, let move = decision.position.parse(root),
                  choice.witness != nil, choice.bestLine == first.bestLine,
                  choice.comparisonBudgets == MixedSearch.budgets, let scores = choice.scores,
                  choice.grade == nil || (choice.stable && scores.usable) else { return false }
            return decision.validate(choice, for: move)
        }
    }

    public func match(_ move: Move) -> Assessment? {
        choices.first { $0.playedLine.first == move.uci && $0.stable && $0.grade != nil }
    }

    func trainingMatch(_ move: Move) -> Assessment? {
        guard let answer = match(move), move.uci == answer.best || answer.hasTrainingScores else { return nil }
        return answer
    }

    public func forcingDepth(on position: Position) -> Int {
        guard let lead = choices.first, let earlier = lead.witness?.best else { return 0 }
        var board = position, count = 0
        for (left, right) in zip(earlier, lead.bestLine) {
            guard left == right, let move = board.parse(left),
                  board.legalMoves.count == 1 || board.captures(move) || move.promotion != nil ||
                    board.playing(move).inCheck else { break }
            count += 1
            board = board.playing(move)
        }
        return count
    }

    static func examine(_ line: LabLine, executable: URL, worker: EngineWorker, engine: String) async throws -> Self {
        let none = MomentStudy(trials: [], engine: engine)
        guard line.supportsEstimate, !line.board.needsTables, line.board.legalMoves.count > 1 else { return none }
        let trials = try await MixedSearch.trials(executable, line: line, worker: worker, moments: true)
        for trial in trials where line.board.playing(trial.move).needsTables {
            guard try await MixedSearch.compatible(trial, line: line) else { return none }
        }
        try Task.checkCancellation()
        return MomentStudy(trials: trials, engine: engine)
    }
}

public struct MomentReport: Sendable {
    public let centers: [Int]
    public var narrow: [Int] { plies.filter { studies[$0]?.finding == .narrow } }
    public let plies: [Int]
    public let studies: [Int: MomentStudy]
    private let game: Game
    private let readings: [ClockReading]

    public init(item: LibraryGame, analysis: GameAnalysis?) {
        game = item.game
        let job = analysis?.gameID == item.id ? analysis : nil
        let eligible = item.playerPlies.filter {
            let board = item.game.positions[$0]
            return board.legalMoves.count > 1 && !board.needsTables && job?.disputed($0) != true
        }
        centers = eligible.filter { CenterChoice(item.game.positions[$0]) != nil }
        plies = eligible
        studies = (job?.moments ?? [:]).filter { eligible.contains($0.key) }
        readings = TimeUse(item).measured
    }

    public func comparison(at ply: Int) -> String? {
        guard let row = readings.first(where: { $0.id == ply }), let time = row.charged, let left = row.before else { return nil }
        let phase = MixedSample.phase(game.positions[ply], ply: ply)
        let controls = readings.compactMap { other -> Int? in
            let index = other.id
            guard index != ply, let start = other.before, abs(start - left) * 100 <= left * 15,
                  other.earlyWithTime == row.earlyWithTime, !centers.contains(index),
                  MixedSample.phase(game.positions[index], ply: index) == phase,
                  let study = studies[index], study.finding == .flexible,
                  study.forcingDepth(on: game.positions[index]) == 0, !game.positions[index].inCheck else { return nil }
            return other.charged
        }.sorted()
        let intro = row.earlyWithTime ? "Early, with time in hand" : "Clock use"
        let own = "\(intro) · \(ClockReading.duration(time)) used with \(ClockReading.format(left)) left."
        guard controls.count >= 2 else { return own + " Too few similar quiet turns to compare." }
        let median = (controls[(controls.count - 1) / 2] + controls[controls.count / 2]) / 2
        return own + " Median \(ClockReading.duration(median)) on \(controls.count) quiet turns at a similar clock."
    }
}
