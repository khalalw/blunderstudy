import Foundation

public enum ReplyEffect: String, Codable, Sendable, CaseIterable {
    case full = "Fully punished", partial = "Partly punished", missed = "Unpunished"
    case unknown = "Unclear reply", absent = "No reply recorded", forced = "Forced reply"

    var classified: Bool { self == .full || self == .partial || self == .missed }
}

/// Keep a legal comparison even when several root moves rule out a drill.
public struct EpisodeLine: Codable, Sendable, Equatable {
    public let moves: [String]
    let earlier: [String]
    let proof: PuzzleCheck
    // A verified alternative is usable for this role without becoming a puzzle.
    var alternatives: MixedProof?
    public var trainable: Bool { proof.accepted || alternatives != nil }

    func plan(_ board: Position) -> PuzzlePlan? {
        // Keep the complete line for comparison. Only ask for proven turns.
        let singleTurn: Bool
        if case let .unique(steps) = proof { singleTurn = steps.count == 1 }
        else { singleTurn = alternatives != nil }
        return PuzzlePlan(root: board, best: moves, earlier: singleTurn ? Array(earlier.prefix(1)) : earlier)
    }

    func valid(_ board: Position) -> Bool {
        guard board.legalMoves.count > 1 || !trainable,
              let plan = plan(board), board.replay(moves) != nil, board.replay(earlier) != nil
        else { return false }
        return proof.valid(at: board, plan: plan)
    }
}

public struct MistakeEpisode: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let gameID: String
    public let ply: Int
    public let prevention: EpisodeLine
    public let punishment: EpisodeLine
    public let effect: ReplyEffect
    public let consequence: String
    public let exact: Bool
    public let checked: Date
    public let engine: String
    let sourceDate: Date
    public var prevent: Exercise { .game(gameID, ply) }
    public var punish: Exercise { .punish(gameID, ply) }

    func valid(in item: LibraryGame) -> Bool {
        guard item.id == gameID, item.game.moves.indices.contains(ply),
              item.game.positions[ply].turn == item.side, !consequence.isEmpty,
              prevention.moves.first != item.game.moves[ply].uci,
              (effect == .absent) == (ply + 1 == item.game.moves.count) else { return false }
        for (key, line) in [(prevent, prevention), (punish, punishment)] {
            guard let decision = Decision(key, library: [item]), line.valid(decision.position) else { return false }
            if let proof = line.alternatives {
                guard !line.proof.accepted, proof.kind == .plans, proof.choices.first?.bestLine == line.moves,
                      proof.choices.filter({ $0.grade == .sound }).count > 1,
                      proof.choices.contains(where: { $0.grade == .miss }), proof.valid(decision) else { return false }
            }
        }
        return true
    }
}

struct EpisodeCheck: Codable, Sendable {
    let episode: MistakeEpisode?
    var version = 1
    var current: Bool { version == 1 }

    func valid(in item: LibraryGame, at ply: Int, source: ReviewedMove) -> Bool {
        guard source.assessment.grade == .miss else { return false }
        guard let episode else { return true }
        return episode.ply == ply && episode.sourceDate == source.checked && episode.valid(in: item)
    }
}

enum EpisodeDetector {
    // A prior two-budget miss is a nomination. Neither the result nor the
    // opponent's move is available to either root search.
    static func candidate(_ source: ReviewedMove, at board: Position) -> Bool {
        let saved = source.assessment
        return saved.grade == .miss && saved.stable && saved.witness != nil &&
            board.legalMoves.count > 1 && (board.needsTables || saved.scores?.usable == true)
    }

    private struct Root {
        let line: LabLine
        let best: Move
        let trial: MixedTrial?
        let tables: LabChoices?
        var trials: [MixedTrial] = []
        var continuation: [String] { trial?.late.moves ?? [best.uci] }
        var earlier: [String] { trial?.early.moves ?? [best.uci] }
        var goal: LabOutcome? {
            if let trial { return LabEstimate.consensus([trial.early, trial.late]) }
            return tables?.before
        }

        func checked(executable: URL, worker: EngineWorker) async throws -> EpisodeLine? {
            guard let plan = PuzzlePlan(root: line.board, best: continuation, earlier: earlier) else { return nil }
            var alternatives: MixedProof?
            let proof: PuzzleCheck
            if line.board.legalMoves.count < 2 {
                proof = .withheld
            } else if let tables {
                proof = PuzzleCheck.unique(tables, at: line.board, move: best)
                    ? .unique([.table(EndgameTables.catalog)]) : .withheld
                if !proof.accepted {
                    alternatives = MixedDetector.exact(line.board, choices: tables, allowPlans: true)
                }
            } else if let goal, let verified = MixedDetector.practical(line, trials: trials),
                      verified.best == best.uci, verified.choices.allSatisfy({ choice in
                          guard choice.grade == .sound else { return true }
                          guard let root = trials.first(where: { $0.move.uci == choice.playedLine.first }) else { return false }
                          return LabEstimate.consensus([root.early, root.late]) == goal
                      }) {
                proof = .withheld
                alternatives = verified
            } else {
                proof = try await PuzzleCheck.verify(line, plan: plan, executable: executable, worker: worker,
                                                     allowFirstTurnOnly: true)
            }
            return EpisodeLine(moves: continuation, earlier: earlier, proof: proof, alternatives: alternatives)
        }
    }

    private static func discover(_ line: LabLine, executable: URL,
                                 worker: EngineWorker) async throws -> Root? {
        let board = line.board
        guard line.ended == nil, !line.claimable, line.clock <= line.moves.count else { return nil }
        if board.needsTables {
            let choices = try await EndgameTables.shared.choices(line)
            guard let move = choices.best, choices.before != .loss else { return nil }
            return Root(line: line, best: move, trial: nil, tables: choices)
        }
        guard line.supportsEstimate else { return nil }
        let trials = try await MixedSearch.candidates(executable, line: line, worker: worker)
        guard let top = trials.max(by: { $1.late.preferred(to: $0.late) }),
              top.early.agrees(with: top.late), top.both({ $0.expected >= 900 && ($0.mate ?? 1) > 0 }),
              trials.allSatisfy({ !$0.early.preferred(to: top.early) }) else { return nil }
        return Root(line: line, best: top.move, trial: top, tables: nil, trials: trials)
    }

    private static func evaluate(_ move: Move, root: Root, executable: URL,
                                 worker: EngineWorker) async throws -> MixedTrial? {
        if let trial = root.trials.first(where: { $0.move == move }) {
            return trial.early.agrees(with: trial.late) ? trial : nil
        }
        let trials = try await MixedSearch.trials(executable, line: root.line, worker: worker,
                                                  grading: [move], restricted: true)
        guard let actual = trials.first, actual.early.agrees(with: actual.late),
              try await MixedSearch.compatible(actual, line: root.line) else { return nil }
        return actual
    }

    static func check(_ source: ReviewedMove, prefix: LabLine, played: Move, reply: Move?,
                      gameID: String, executable: URL, worker: EngineWorker, engine: String) async throws -> EpisodeCheck {
        try Task.checkCancellation()
        let withheld = EpisodeCheck(episode: nil)
        let saved = source.assessment
        guard candidate(source, at: prefix.board),
              let before = try await discover(prefix, executable: executable, worker: worker),
              prefix.board.legalMoves.contains(played), played != before.best, saved.playedLine.first == played.uci,
              before.tables != nil || before.best.uci == saved.best else { return withheld }
        var after = prefix
        after.append(played)
        if let goal = before.tables?.before {
            guard let outcome = before.tables?.results[played], !outcome.preserves(goal) else { return withheld }
        } else {
            guard let best = before.trial,
                  let actual = try await evaluate(played, root: before, executable: executable, worker: worker),
                  actual.assessment(against: best).grade == .miss else { return withheld }
        }
        guard let counter = try await discover(after, executable: executable, worker: worker),
              let consequence = contrast(before: before, counter: counter),
              let defense = try await before.checked(executable: executable, worker: worker),
              let attack = try await counter.checked(executable: executable, worker: worker) else { return withheld }
        try Task.checkCancellation()

        // Only now compare the historical reply. Its quality can never
        // determine whether the mistake was real or change the solutions.
        var effect = ReplyEffect.absent
        if let reply {
            guard after.board.legalMoves.contains(reply) else { throw LabError.invalid }
            if after.board.legalMoves.count == 1 { effect = .forced }
            else if let choices = counter.tables, let goal = before.goal, let best = choices.before,
                    let obtained = choices.results[reply] {
                effect = classify(baseline: goal.opposite, best: best, obtained: obtained)
            } else if let top = counter.trial, let prior = before.trial,
                      let actual = try await evaluate(reply, root: counter, executable: executable, worker: worker) {
                effect = classify(prior: prior, best: top, actual: actual)
            } else { effect = .unknown }
        }

        return EpisodeCheck(episode: MistakeEpisode(id: UUID(), gameID: gameID, ply: prefix.moves.count,
            prevention: defense, punishment: attack, effect: effect, consequence: consequence,
            exact: before.tables != nil, checked: .now, engine: engine, sourceDate: source.checked))
    }

    static func classify(baseline: LabOutcome, best: LabOutcome, obtained: LabOutcome) -> ReplyEffect {
        guard best.rank > baseline.rank else { return .unknown }
        if obtained == best { return .full }
        return obtained.rank > baseline.rank ? .partial : .missed
    }

    static func classify(prior: MixedTrial, best: MixedTrial, actual: MixedTrial) -> ReplyEffect {
        if actual.assessment(against: best).grade == .sound { return .full }
        if LabEstimate.consensus([best.early, best.late]) == .win &&
            LabEstimate.consensus([actual.early, actual.late]) == .win { return .full }
        guard actual.assessment(against: best).grade == .miss else { return .unknown }
        // Compare both sides from the opponent's viewpoint at the same budgets.
        return classify(earlyGain: actual.early.expected + prior.early.expected - 2000,
                        lateGain: actual.late.expected + prior.late.expected - 2000)
    }

    static func classify(earlyGain: Int, lateGain: Int) -> ReplyEffect {
        if min(earlyGain, lateGain) > 200 { return .partial }
        if max(earlyGain, lateGain) <= 60 { return .missed }
        return .unknown
    }

    private static func contrast(before: Root, counter: Root) -> String? {
        if let goal = before.goal, let result = counter.goal, !result.opposite.preserves(goal) {
            if goal == .draw { return "A draw was available. The move gave the other side a win." }
            return result == .win ? "A winning position became a loss." : "The move gave up a win and left a draw."
        }
        guard let best = before.trial, let reply = counter.trial,
              best.early.expected + reply.early.expected > 2200,
              best.late.expected + reply.late.expected > 2200 else { return nil }
        if reply.both({ ($0.mate ?? 0) > 0 && counter.line.board.isMatingLine($0.moves) }) {
            return "The move allowed a forced checkmate."
        }
        let side = before.line.board.turn
        func settled(_ board: Position, _ pv: [String]) -> Int? {
            guard let steps = board.replay(Array(pv.prefix(12))), steps.count >= 4 else { return nil }
            let balance = Set(steps.suffix(3).map { $0.position.balance(for: side) })
            guard balance.count == 1 else { return nil }
            return balance.first
        }
        var margins = [Int]()
        for (a, b) in [(best.early, reply.early), (best.late, reply.late)] {
            guard let safe = settled(before.line.board, a.moves),
                  let punished = settled(counter.line.board, b.moves) else { return nil }
            margins.append(safe - punished)
        }
        guard let gain = margins.min(), gain > 0 else { return nil }
        return "In both comparisons the stronger reply leaves you at least \(gain) material \(gain == 1 ? "point" : "points") worse off than the preventive line."
    }
}
