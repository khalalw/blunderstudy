import Foundation

/// The detector gets only a legal prefix, never the next move or the result.
public enum MixedKind: String, Codable, CaseIterable, Sendable {
    case tactic = "Winning tactic"
    case defense = "Necessary defense"
    case improvement = "Quiet improvement"
    case prevention = "Prophylaxis"
    case exchange = "Favorable exchange"
    case decline = "Trade to avoid"
    case temptation = "Unsound sacrifice"
    case waiting = "Waiting move"
    case plans = "Several sound moves"
    case simplify = "Simplification"
    case transition = "Endgame transition"

    public var explanation: String {
        switch self {
        case .tactic: "Follow the forcing line to see what it wins."
        case .defense: "Compare the safe response with the cost of overlooking the threat."
        case .improvement: "See how the quiet move improves your position and what the other move allows."
        case .prevention: "A natural move allows a concrete threat. Compare what the quieter move prevents."
        case .exchange: "Taking and allowing the recapture holds up better than the decline shown here."
        case .decline: "Look one move beyond the recapture. Keeping the pieces works better here."
        case .temptation: "The offer can be accepted. The attack falls short after the reply shown."
        case .waiting: "Moving the king first preserves the result. Pushing the pawn now gives it away."
        case .plans: "Compare two moves that hold up with the reply that makes the other choice costly."
        case .simplify: "Exchanging pieces keeps the advantage. Compare the line with more pieces on the board."
        case .transition: "Follow the capture into the ending and compare the alternative."
        }
    }
}

public struct MixedProof: Codable, Sendable, Equatable {
    public let kind: MixedKind
    public let choices: [Assessment]
    public let exact: Bool
    // Absent on historical attempts and proposals awaiting a challenger search.
    var uniqueness: PuzzleCheck.Step?
    public var best: String { choices[0].best }

    public var examples: [Assessment] {
        guard exact || kind == .plans else { return Array(choices.prefix(3)) }
        return Array(choices.filter { $0.grade == .sound }.prefix(2)) +
            choices.filter { $0.grade == .miss }.prefix(1)
    }

    func match(_ move: Move) -> Assessment? { choices.first { $0.playedLine.first == move.uci } }

    /// Old proofs can establish the solution but lack centipawns for a
    /// different move. Check that new submission using the current rule.
    func trainingMatch(_ move: Move) -> Assessment? {
        guard let answer = match(move), exact || move.uci == best || answer.hasTrainingScores else { return nil }
        return answer
    }

    func valid(_ decision: Decision) -> Bool {
        valid(on: decision.position)
    }

    func valid(on board: Position) -> Bool {
        let roots = choices.compactMap { $0.playedLine.first }
        guard let first = choices.first, first.grade == .sound, first.playedLine == first.bestLine,
              choices.count >= 2, Set(roots).count == choices.count,
              exact == board.needsTables,
              !exact || choices.count == board.legalMoves.count else { return false }
        if let uniqueness {
            guard kind != .plans, choices.dropFirst().allSatisfy({ $0.grade == .miss }),
                  uniqueness.valid(at: board, solution: best) else { return false }
        }
        return choices.allSatisfy { result in
            guard let root = result.playedLine.first, let move = board.parse(root),
                  result.bestLine == first.bestLine, result.stable, result.grade != nil,
                  exact || (result.comparisonBudgets == MixedSearch.budgets && result.witness != nil)
            else { return false }
            return Decision.validate(result, on: board, for: move)
        }
    }
}

extension Position {
    func captures(_ move: Move) -> Bool {
        pieces[move.to] != " " || ("Pp".contains(pieces[move.from]) && move.from % 8 != move.to % 8)
    }

    func exchangeOffer(_ move: Move) -> Bool {
        guard "BNRQbnrq".contains(pieces[move.to]), "BNRQbnrq".contains(pieces[move.from]) else { return false }
        let after = playing(move)
        return after.legalMoves.contains { $0.to == move.to && after.playing($0).balance(for: turn) == balance(for: turn) }
    }

    /// Screen checks, captures, promotions, new threats and pawn contact. A pawn
    /// challenging another pawn (including a blocked lever) also needs a search.
    func forcing(_ move: Move) -> Bool {
        if captures(move) || move.promotion != nil { return true }
        let after = playing(move)
        if after.inCheck || after.newlyAttacked(after: self) { return true }
        guard "Pp".contains(pieces[move.from]) else { return false }
        let enemy: Character = turn == .white ? "p" : "P"
        let ahead = move.to + (turn == .white ? 8 : -8)
        guard pieces.indices.contains(ahead) else { return false }
        if pieces[ahead] == enemy { return true }
        for square in [ahead - 1, ahead + 1] {
            guard pieces.indices.contains(square), square / 8 == ahead / 8 else { continue }
            if pieces[square] == enemy { return true }
        }
        return false
    }

    /// Require a positive positional feature, even when the engine sees equality.
    public func activity(_ move: Move) -> String? {
        let home = turn == .white ? 0 : 7
        func centrality(_ i: Int) -> Int { abs(2 * (i / 8) - 7) + abs(2 * (i % 8) - 7) }
        switch pieces[move.from].uppercased() {
        case "B", "N":
            if move.from / 8 == home && move.to / 8 != home && (1...6).contains(move.to % 8) { return "Develop" }
        case "R":
            if (0..<8).allSatisfy({ !"Pp".contains(pieces[$0 * 8 + move.to % 8]) }),
               move.from % 8 != move.to % 8 { return "Use the open file" }
        case "K":
            if abs(move.from - move.to) == 2 { return "Castle" }
            if labEnding && centrality(move.to) < centrality(move.from) { return "Activate the king" }
        case "P":
            if [3,4].contains(move.to % 8), (3...4).contains(move.to / 8) { return "Occupy the center" }
        default: break
        }
        if "BNbn".contains(pieces[move.from]), centrality(move.to) + 2 <= centrality(move.from) {
            return "Centralize"
        }
        return nil
    }
}

/// Each trial was searched alone at both budgets. Discovery scores never enter grading.
struct MixedTrial: Sendable {
    let move: Move
    let early: SearchLine
    let late: SearchLine

    func assessment(against best: Self, practical: Bool = false) -> Assessment {
        let first = Comparison(best: best.early, played: early, practiceTolerance: practical)
        let last = Comparison(best: best.late, played: late, practiceTolerance: practical)
        var answer = practical ? last.reviewAnswer(earlier: first, saved: move == best.move ? nil : best.move.uci)
            : last.assessment(earlier: first, training: true)
        answer.reviewEvidence = ReviewEvidence(early: ReviewStanding(first), late: ReviewStanding(last),
                                               playedWasBest: move == best.move)
        answer.searchProfile = .init(.standard)
        answer.comparisonBudgets = MixedSearch.budgets
        answer.witness = SearchWitness(discovery: best.move.uci, best: best.early.moves, played: early.moves)
        answer.scores = MatchedScores(earlyBest: best.early.expected, earlyPlayed: early.expected,
                                      best: best.late.expected, played: late.expected, agreed: answer.stable)
        return answer
    }

    func both(_ condition: (SearchLine) -> Bool) -> Bool { condition(early) && condition(late) }
}

public enum ThreatVerdict: Equatable, Sendable {
    case win, trap(String), unavailable
}

enum MixedSearch {
    static let budgets = [200_000, 600_000]

    /// Freeze the same independent alternatives for drills and both sides of
    /// a mistake. A capture crossing into table coverage needs confirmation.
    static func candidates(_ executable: URL, line: LabLine, worker: EngineWorker) async throws -> [MixedTrial] {
        let choices = try await trials(executable, line: line, worker: worker)
        for trial in choices where line.board.playing(trial.move).needsTables {
            guard try await compatible(trial, line: line) else { return [] }
        }
        try Task.checkCancellation()
        return choices
    }

    static func trials(_ executable: URL, line: LabLine, worker: EngineWorker,
                       grading: [Move] = [], restricted: Bool = false, moments: Bool = false,
                       stockfishOnly: Bool = false) async throws -> [MixedTrial] {
        let board = line.board
        let moves = board.legalMoves
        guard let first = moves.first, grading.allSatisfy(moves.contains), stockfishOnly || !board.needsTables,
              line.ended == nil else { throw EngineProbe.Failure.invalidRequest }
        let key = try EngineAnalysis.request(executable, line.boards[0].fen, line.moves.map(\.uci), first.uci)
        return try await worker.run(key, timeout: .seconds(60), profile: .init(.standard)) { session in
            func discover(_ group: [Move], nodes: Int = 60_000) async throws -> Move {
                if group.count == 1 { return group[0] }
                let root = try await session.search(key.position, nodes: nodes,
                    among: group.count == moves.count ? [] : group.map(\.uci)).checked(in: board).root
                guard let move = group.first(where: { $0.uci == root }) else { throw EngineProbe.Failure.invalidResponse }
                return move
            }
            let leader = restricted ? grading.first ?? first : try await discover(moves, nodes: budgets[0])
            var roots = [leader]
            if restricted {
                guard grading.count == 1 else { throw EngineProbe.Failure.invalidRequest }
            } else if moments {
                let others = moves.filter { $0 != leader }
                guard !others.isEmpty else { return [] }
                for budget in [50_000, budgets[0]] {
                    let runner = try await discover(others, nodes: budget)
                    if !roots.contains(runner) { roots.append(runner) }
                }
                if let contact = CenterChoice(board) {
                    for move in contact.captures + contact.pushes where !roots.contains(move) { roots.append(move) }
                    if !contact.waiting.isEmpty && !roots.contains(where: contact.waiting.contains) {
                        roots.append(try await discover(contact.waiting))
                    }
                }
            } else if grading.isEmpty {
                let threats = MaterialProbe(position: board, previous: line.boards.dropLast().last)
                if let neglect = threats.neglect, neglect != leader { roots.append(neglect) }
                let forcing = moves.filter(board.forcing)
                let trades = moves.filter(board.exchangeOffer)
                let quiet = moves.filter { !forcing.contains($0) }
                let breaks = forcing.filter { "Pp".contains(board.pieces[$0.from]) && !board.captures($0) }
                // A plausible checking sacrifice can be much weaker than the
                // best forcing move. Search it independently before seeing play.
                let offers = forcing.filter { move in
                    guard board.captures(move), "NBRQnbrq".contains(board.pieces[move.from]) else { return false }
                    let child = board.playing(move)
                    return child.inCheck && child.legalMoves.contains { $0.to == move.to }
                }
                // Two captures of the same piece can have opposite consequences,
                // even when several other moves preserve a win.
                let otherCaptures = board.captures(leader)
                    ? moves.filter { $0.to == leader.to && $0.from != leader.from } : []
                let groups = [moves.filter { $0 != leader }, forcing, offers, otherCaptures, breaks, trades, moves.filter { !trades.contains($0) },
                              quiet.filter { board.activity($0) != nil && $0.from != leader.from }]
                for group in groups where !group.isEmpty && !roots.contains(where: group.contains) {
                    roots.append(try await discover(group))
                }
            } else {
                let other = try await discover(moves, nodes: budgets[0] / 10)
                for move in [other] + grading where !roots.contains(move) { roots.append(move) }
            }
            var trials = [MixedTrial]()
            for move in roots {
                try Task.checkCancellation()
                let early = try await session.search(key.position, nodes: budgets[0], only: move.uci).checked(in: board)
                let late = try await session.search(key.position, nodes: budgets[1], only: move.uci).checked(in: board)
                trials.append(MixedTrial(move: move, early: early, late: late))
            }
            return trials
        }
    }

    static func grade(_ executable: URL, line: LabLine, reference: Move?, move: Move,
                      worker: EngineWorker, reviewing: Bool) async throws -> Assessment {
        let trials = try await trials(executable, line: line, worker: worker, grading: [reference, move].compactMap { $0 })
        let assessment = try compare(trials, reference: reference, move: move, reviewing: reviewing)
        for trial in trials where line.board.playing(trial.move).needsTables {
            guard try await compatible(trial, line: line) else { throw LabError.unavailable }
        }
        return assessment
    }

    static func compare(_ trials: [MixedTrial], reference: Move?, move: Move, reviewing: Bool) throws -> Assessment {
        guard let actual = trials.first(where: { $0.move == move }),
              let top = trials.max(by: { $1.late.preferred(to: $0.late) }),
              let early = trials.max(by: { $1.early.preferred(to: $0.early) }) else { throw LabError.invalid }
        let first = Comparison(best: early.early, played: actual.early, practiceTolerance: reviewing)
        let last = Comparison(best: top.late, played: actual.late, practiceTolerance: reviewing)
        var assessment = reviewing ? last.reviewAnswer(earlier: first, saved: reference?.uci)
            : last.assessment(earlier: first, training: true)
        assessment.searchProfile = .init(.standard)
        assessment.comparisonBudgets = budgets
        if reference == nil || reference?.uci == assessment.best { assessment.retainReply(from: first) }
        return assessment
    }

    /// Share discovery and the pass baseline across all captures for one side.
    /// A missed better move alone doesn't refute a material gain.
    static func traps(_ executable: URL, board: Position, captures: [Move],
                      worker: EngineWorker) async throws -> [Move: ThreatVerdict] {
        // Pin the executable for both stages before the first suspension.
        let pass = board.afterPass
        let passKey: EngineAnalysis.CacheKey?
        if let pass, let first = pass.legalMoves.first {
            passKey = try EngineAnalysis.request(executable, pass.fen, [], first.uci)
        } else {
            passKey = nil
        }
        let trials = try await trials(executable, line: LabLine(start: board), worker: worker,
                                      grading: captures, stockfishOnly: true)
        var verdicts = [Move: ThreatVerdict]()
        var misses = [MixedTrial]()
        for trial in trials where captures.contains(trial.move) {
            let miss = try compare(trials, reference: nil, move: trial.move, reviewing: false).grade == .miss
            verdicts[trial.move] = miss ? .unavailable : .win
            if miss { misses.append(trial) }
        }
        // A miss remains unresolved if a pass is illegal or there is no
        // reply to show. Keep independently verified captures visible.
        guard !misses.isEmpty, let pass, let key = passKey else { return verdicts }
        let (early, late) = try await worker.run(key, timeout: .seconds(30), profile: .init(.standard)) { session in
            let early = try await session.search(key.position, nodes: budgets[0]).checked(in: pass)
            let late = try await session.search(key.position, nodes: budgets[1]).checked(in: pass)
            return (early, late)
        }
        for trial in misses {
            guard noBetter(trial.early, thanPassing: early), noBetter(trial.late, thanPassing: late) else {
                verdicts[trial.move] = .win
                continue
            }
            guard let uci = trial.late.moves.dropFirst().first else { continue }
            let after = board.playing(trial.move)
            guard let reply = after.parse(uci) else { throw EngineProbe.Failure.invalidResponse }
            verdicts[trial.move] = .trap("\(board.san(trial.move)) runs into \(after.san(reply))")
        }
        return verdicts
    }

    // The second search starts with the opponent. Compare from the original
    // mover's perspective, preserving forced wins and losses as endpoints.
    private static func noBetter(_ capture: SearchLine, thanPassing opponent: SearchLine) -> Bool {
        if let cp = capture.centipawns, let other = opponent.centipawns { return cp <= -other }
        if let mate = capture.mate { return mate < 0 }
        return (opponent.mate ?? 0) < 0
    }

    // A six-to-five capture needs agreement with the exact child after switching sides.
    static func compatible(_ trial: MixedTrial, line: LabLine) async throws -> Bool {
        var child = line
        child.append(trial.move)
        guard child.board.needsTables else { return true }
        let outcome: LabOutcome?
        if let end = child.ended { outcome = end }
        else { outcome = try await EndgameTables.shared.choices(child).before }
        guard let outcome else { return false }
        return LabEstimate.consensus([trial.early, trial.late]) == outcome.opposite
    }
}
