import Foundation

/// Evidence about a completed game's move, separate from its overall grade.
public struct MaterialReview: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        case clear, neutral, uncertain, protected, exposed
    }

    // Proof revisions belong to saved evidence, independent of app releases.
    static let version = 15
    static let previousVersion = 12
    static let baselineVersion = 2
    let detector: Int
    public let targets: [Int]
    public let outcome: Outcome
    public let reason: String
    public let example: MaterialExample?
    /// A quiet departure creates this loss. It is never a pre-existing threat.
    public let abandonedDefense: MaterialExample?
    public let tableProof: MaterialTableProof?
    let previewStop: PreviewStop?

    init(_ targets: [Int], _ outcome: Outcome, _ reason: String, example: MaterialExample? = nil,
         detector: Int = MaterialReview.version, tableProof: MaterialTableProof? = nil, previewStop: PreviewStop? = nil,
         abandonedDefense: MaterialExample? = nil) {
        self.detector = detector
        self.targets = targets
        self.outcome = outcome
        self.reason = reason
        self.example = example
        self.tableProof = tableProof
        self.previewStop = previewStop
        self.abandonedDefense = abandonedDefense
    }

    public var current: Bool { detector == Self.version }
    var supportedPrimary: Bool { current || detector == Self.previousVersion }

    public var resolved: Bool { outcome == .protected || outcome == .exposed }

    public func targetDescription(in position: Position) -> String {
        targets.compactMap { square -> String? in
            guard position.pieces.indices.contains(square) else { return nil }
            let label = BoardPerspective.white.label(at: BoardPerspective.white.cell(for: square))
            let names = ["Q": "Queen", "R": "Rook", "B": "Bishop", "N": "Knight"]
            guard let name = names[position.pieces[square].uppercased()] else { return nil }
            return "\(name) on \(label)"
        }.joined(separator: ", ")
    }

    func valid(for decision: Decision) -> Bool {
        let board = decision.position
        let expected = decision.previous.map { board.newTargets(after: $0) } ?? []
        if supportedPrimary {
            guard previewStop == nil, abandonedDefense == nil, (outcome == .clear) == targets.isEmpty else { return false }
            if example == nil {
                guard !resolved, tableProof == nil else { return false }
                return targets == expected || (outcome == .uncertain && expected.count == 2 &&
                    MaterialProbe(position: board, previous: decision.previous).forPreview(revision: detector).targets == targets)
            }
            guard resolved || outcome == .uncertain else { return false }
            if tableProof != nil, resolved {
                let branch = outcome == .exposed ? example?.neglect : example?.defense
                guard branch?.first == decision.example.uci else { return false }
            }
            return validExample(for: decision, originalTargets: expected, primary: true)
        }
        guard (1...Self.baselineVersion).contains(detector), tableProof == nil, previewStop == nil, abandonedDefense == nil,
              targets == expected, (outcome == .clear) == targets.isEmpty else { return false }
        guard let example else { return !resolved }
        guard targets.count == 1, let target = targets.first,
              let line = board.replay(example.neglect), line.count >= 2,
              line[1].move.to == target, line[0].move.from != target,
              !example.defense.isEmpty, board.replay(example.defense) != nil else { return false }
        return true
    }
}

public struct MaterialExample: Codable, Sendable, Equatable {
    public let neglect: [String]
    public let defense: [String]
}

/// Both searches evaluate the same root, with identical budgets for each candidate.
struct MaterialSearch: Sendable {
    let assessment: Assessment
    let earlierBest: [String]
    let earlierPlayed: [String]
    let decisiveLoss: Bool
    let sound: Bool
    var matingLine: [String]? = nil
    var independentRoot: String? = nil
    var tacticalTrace: [String] = []
    var materialOnlyLoss = false
    var materialPreference = false
    var adverseMate = false
    var bestHasMate = false
    var pairedDefenses: [MaterialDefense] = []
    // Retain the actual matched scores for one supplemental defense comparison.
    var defenseReference: (first: Comparison, last: Comparison)? = nil
    var agreesOnChoice: Bool {
        independentRoot == assessment.best && earlierBest.first == assessment.best
    }
}

/// A discovered defense searched at both budgets, each time against the same quiet move.
struct MaterialDefense: Sendable {
    let early: Comparison
    let late: Comparison

    init?(early: SearchLine, late: SearchLine, first: Comparison, last: Comparison) {
        guard first.best.root != last.best.root,
              [first.best.root, last.best.root].contains(early.root) else { return nil }
        self.init(candidate: early, late: late, first: first, last: last)
    }

    /// A supplementary defense must be competitive with the best move at
    /// each budget before it can be compared with the original quiet move.
    init?(candidate early: SearchLine, late: SearchLine, first: Comparison, last: Comparison) {
        guard early.root == late.root, first.played.root == last.played.root,
              early.root != first.played.root,
              Comparison(best: first.best, played: early, practiceTolerance: false).outcome == .close,
              Comparison(best: last.best, played: late, practiceTolerance: false).outcome == .close
        else { return nil }
        self.early = Comparison(best: early, played: first.played, practiceTolerance: false)
        self.late = Comparison(best: late, played: last.played, practiceTolerance: false)
    }

    var trial: MaterialSearch {
        let assessment = late.assessment(earlier: early)
        return MaterialSearch(assessment: assessment, earlierBest: early.best.moves, earlierPlayed: early.played.moves,
                              decisiveLoss: assessment.stable && late.outcome == .loss, sound: false,
                              materialOnlyLoss: late.supportsMaterialLoss(earlier: early),
                              materialPreference: late.prefersMaterialDefense(earlier: early),
                              adverseMate: early.played.mate != nil || late.played.mate != nil)
    }
}

/// No access to the answer, later moves, game outcome or practice history.
struct MaterialProbe: Sendable {
    let board: Position
    let targets: [Int]
    let neglect: Move?
    let reason: String
    let minimumGain: UInt8
    private let otherTarget: Int?
    private(set) var revision = MaterialReview.version
    private var neutral = false
    private(set) var alternate: Move?
    private(set) var quietCandidates: [Move] = []
    private(set) var incompleteExchange = false

    init(position: Position, previous: Position?) {
        self.init(position: position, targets: previous.map { position.newTargets(after: $0) } ?? [], minimumGain: 3)
    }

    func forPreview(revision: Int) -> MaterialProbe {
        var probe = self
        probe.revision = revision
        return probe.forPreview
    }

    /// Only the preview can search two-point exchanges or isolate a single
    /// losing exchange among two attacks. Neither supplies trials for v2.
    var forPreview: MaterialProbe {
        guard !board.needsTables, minimumGain == 3 else { return self }
        if neutral || (targets.count == 1 && neglect == nil && !incompleteExchange &&
                       !board.inCheck && board.legalMoves.count > 1) {
            return twoPointPreview
        }
        guard targets.count == 2, !board.inCheck, board.legalMoves.count > 1,
              let passed = board.afterPass else { return self }
        // Two profitable attacks can still have one uniquely costlier target.
        // The upper bound is a queen captured with promotion to a queen.
        var captures = passed.legalMoves.filter { targets.contains($0.to) }
        for minimum in UInt8(2)...17 {
            var winning = [Move]()
            for capture in captures {
                switch passed.exchangeResult(capture, minimum: minimum) {
                case .incomplete: return self
                case .disproved: continue
                case .proved: winning.append(capture)
                }
            }
            guard let focus = winning.first?.to else { return self }
            if winning.allSatisfy({ $0.to == focus }), let other = targets.first(where: { $0 != focus }) {
                return MaterialProbe(position: board, targets: [focus], minimumGain: 2, otherTarget: other,
                                     revision: revision, doubleThreat: minimum > 2)
            }
            guard revision >= 13 else { return self }
            captures = winning
        }
        return self
    }

    var twoPointPreview: MaterialProbe {
        MaterialProbe(position: board, targets: targets, minimumGain: 2, revision: revision)
    }

    /// The quiet move must leave the second piece alone. A defense can move
    /// it, but must not trade one exposed piece for another.
    private static func keepsSafe(_ square: Int, after move: Move, on after: Position,
                                  piece: Character, minimum: UInt8 = 2) -> Bool {
        let destination = move.from == square ? move.to : square
        return after.pieces[destination] == piece && after.legalMoves.allSatisfy {
            $0.to != destination || after.exchangeResult($0, minimum: minimum) == .disproved
        }
    }

    /// Search for a different defense only among moves that address the
    /// threatened pieces immediately. A nomination still needs both searches.
    func defenseCandidates(excluding tried: Set<String>) -> [String] {
        guard let target = targets.first else { return [] }
        let initial = board.balance(for: board.turn)
        return board.legalMoves.compactMap { move in
            guard !tried.contains(move.uci) else { return nil }
            let after = board.playing(move)
            let earned = move.promotion == nil ? max(0, after.balance(for: board.turn) - initial) : 0
            for square in [target, otherTarget].compactMap({ $0 }) {
                guard Self.keepsSafe(square, after: move, on: after, piece: board.pieces[square],
                                     minimum: UInt8(2 + earned)) else { return nil }
            }
            return move.uci
        }.sorted()
    }

    private init(position: Position, targets: [Int], minimumGain: UInt8, otherTarget: Int? = nil,
                 revision: Int = MaterialReview.version, doubleThreat: Bool = false) {
        board = position
        self.revision = revision
        self.otherTarget = otherTarget
        self.targets = targets
        self.minimumGain = minimumGain
        guard !targets.isEmpty else {
            neglect = nil
            reason = "No new attack on a piece."
            return
        }
        guard targets.count == 1, let target = targets.first, !position.inCheck,
              position.legalMoves.count > 1 else {
            neglect = nil
            reason = "Multiple targets, check or a forced response complicate this position."
            return
        }
        // Nominate exactly the same proved exchanges for v2. Remember an
        // unfinished search separately so the preview can withhold a negative.
        var incomplete = false
        func wins(_ capture: Move, on board: Position) -> Bool {
            switch board.exchangeResult(capture, minimum: minimumGain) {
            case .proved: return true
            case .disproved: return false
            case .incomplete: incomplete = true; return false
            }
        }
        let attacks = position.afterPass.map { passed in
            passed.legalMoves.filter { $0.to == target && wins($0, on: passed) }
        } ?? []
        guard !attacks.isEmpty else {
            neglect = nil
            incompleteExchange = incomplete
            neutral = true
            reason = position.legalThreats(to: target).isEmpty ?
                "No legal capture of this piece." :
                "The local exchange does not establish a net loss of \(minimumGain == 2 ? "two" : "three") points."
            return
        }
        // Prefer development or a central pawn push, then other quiet moves.
        // The same attacker must already be free to capture before this move.
        let rank = position.turn == .white ? 0 : 7
        let choices = position.legalMoves.compactMap { move -> (Int, Move)? in
            guard move.from != target, move.from != otherTarget, position.pieces[move.to] == " ", move.promotion == nil else { return nil }
            let priority: Int
            switch position.pieces[move.from].uppercased() {
            case "N" where move.from / 8 == rank && [2, 5].contains(move.to % 8): priority = 0
            case "K" where abs(move.from - move.to) == 2: priority = 1
            case "B" where move.from / 8 == rank: priority = 2
            case "P" where [3, 4].contains(move.from % 8) && abs(move.from / 8 - rank) == 1
                && move.from % 8 == move.to % 8: priority = 3
            case "N", "B": priority = 4
            case "R": priority = 5
            case "P" where move.from % 8 == move.to % 8: priority = 6
            case "K" where minimumGain == 2: priority = 7
            default: return nil
            }
            let after = position.playing(move)
            guard !after.inCheck, !after.attacked(move.to, by: after.turn),
                  after.legalMoves.contains(where: { capture in
                      attacks.contains(capture) && wins(capture, on: after)
                  }) else { return nil }
            if let otherTarget {
                guard after.pieces[otherTarget] == position.pieces[otherTarget],
                      doubleThreat || Self.keepsSafe(otherTarget, after: move, on: after, piece: position.pieces[otherTarget])
                else { return nil }
            }
            return (priority, move)
        }
        // Ordinary king steps are last resorts. Keep them
        // out of the v2 search, exact endings and any existing quiet list.
        let ordinary = choices.filter { $0.0 < 7 }
        let ordered = (ordinary.isEmpty ? choices : ordinary).sorted { ($0.0, $0.1.uci) < ($1.0, $1.1.uci) }.map(\.1)
        incompleteExchange = incomplete
        // Only the two-point screen is specific to the review preview. The
        // three-point list also supplies v2 and the exact table checks.
        quietCandidates = minimumGain == 2 ?
            position.rankQuietMoves(ordered, attacks: attacks, minimumGain: minimumGain).map(\.move) : ordered
        neglect = quietCandidates.first
        let firstSource = quietCandidates.first?.from
        alternate = quietCandidates.dropFirst().first { $0.from != firstSource }
        if ordinary.isEmpty && alternate == nil {
            // The king may be the only other movable piece.
            alternate = quietCandidates.dropFirst().first
        }
        reason = "No quiet alternative demonstrates a losing exchange."
    }

    func confirm(_ search: MaterialSearch?, alternateTrial: Bool = false) -> MaterialReview {
        guard let neglect = alternateTrial ? alternate : neglect, let search else {
            return MaterialReview(targets, targets.isEmpty ? .clear : (neutral ? .neutral : .uncertain), reason,
                                  detector: MaterialReview.baselineVersion)
        }
        let result = search.assessment
        guard provesExchange(search, neglect: neglect) else {
            return MaterialReview(targets, .uncertain, "The two searches could not establish a clean material loss and a safe alternative.",
                                  detector: MaterialReview.baselineVersion)
        }
        let example = MaterialExample(neglect: result.playedLine, defense: result.bestLine)
        return MaterialReview(targets, .uncertain, "A defense exists. The outcome of the actual move is inconclusive.",
                              example: example, detector: MaterialReview.baselineVersion)
    }

    private func provesExchange(_ search: MaterialSearch, neglect: Move) -> Bool {
        guard let target = targets.first else { return false }
        let result = search.assessment
        return result.playedLine.first == neglect.uci && result.stable && search.decisiveLoss &&
              search.earlierBest.first == result.best &&
              losesTarget(search, target: target) &&
              safe(result.bestLine, target: target) && safe(search.earlierBest, target: target)
    }

    /// Score only after detection is frozen. An unrelated engine loss cannot prove a miss.
    func score(_ detection: MaterialReview, played: MaterialSearch) -> MaterialReview {
        guard let example = detection.example, let target = targets.first,
              played.assessment.stable else { return detection }
        if played.decisiveLoss && losesTarget(played, target: target) {
            return MaterialReview(targets, .exposed,
                "Both searches found a capture of this piece with a sustained material loss.", example: example, detector: detection.detector)
        }
        if (played.sound || played.assessment.grade == .sound) && safe(played.assessment.playedLine, target: target)
            && safe(played.earlierPlayed, target: target) {
            return MaterialReview(targets, .protected,
                "The played move met the attack and held up in both searches.", example: example, detector: detection.detector)
        }
        return detection
    }

    func losesTarget(_ search: MaterialSearch, target: Int, requireSustained: Bool = true) -> Bool {
        let line = search.assessment.playedLine
        guard line.prefix(2).elementsEqual(search.earlierPlayed.prefix(2)) else { return false }
        let initial = board.balance(for: board.turn)
        for moves in [line, search.earlierPlayed] {
            guard let steps = board.replay(moves), steps.count >= 6,
                  steps[0].move.from != target, steps[0].position.balance(for: board.turn) == initial,
                  steps[1].move.to == target, board.exchangeThreats(to: target, minimum: minimumGain).contains(steps[1].move),
                  steps[0].position.winsExchange(steps[1].move, minimum: minimumGain),
                  !requireSustained || steps.dropFirst().allSatisfy({ $0.position.balance(for: board.turn) <= initial - Int(minimumGain) })
            else { return false }
        }
        return true
    }

    private func safe(_ line: [String], target: Int) -> Bool {
        defenseProblem(line, target: target, preview: false) == nil
    }

    enum DefenseProblem {
        case unsafe, incomplete, unanswered(Move, Move)
    }

    func defenseProblem(_ line: [String], target: Int, preview: Bool) -> DefenseProblem? {
        guard let steps = board.replay(line), let first = steps.first else { return .unsafe }
        let initial = board.balance(for: board.turn)
        // V14 requires the defense to avoid a two-point deficit even when
        // neglect costs more. Count material earned before a possible recapture.
        let limit: UInt8 = preview && revision >= 14 ? 2 : minimumGain
        let earned = first.position.balance(for: board.turn) - initial
        let offset = preview && revision >= 13 && first.move.promotion == nil && earned > 0 ? UInt8(earned) : 0
        if let otherTarget, !Self.keepsSafe(otherTarget, after: first.move, on: first.position,
                                            piece: board.pieces[otherTarget], minimum: 2 + offset) {
            return .unsafe
        }
        if steps.count < 6 { return board.isMatingLine(line) ? nil : .unsafe }
        let square = first.move.from == target ? first.move.to : target
        guard first.position.pieces[square] == board.pieces[target] else { return .unsafe }
        // Counterchecks and exchanges can leave a temporary deficit. Require
        // immediate recovery in each actual line, not just a possible recapture.
        for index in 0..<6 where steps[index].position.balance(for: board.turn) <= initial - Int(limit) {
            guard index % 2 == 1, index + 1 < steps.count,
                  steps[index + 1].position.balance(for: board.turn) > initial - Int(limit) else { return .unsafe }
        }
        // v2 asks if the line answered a capture on the square. The preview
        // also checks whether a specific attacker still has an untested capture.
        if !preview && steps[1].move.to == square { return nil }
        var unanswered: Move?
        for capture in first.position.legalMoves where capture.to == square {
            let verdict = first.position.exchangeResult(capture, minimum: offset > 0 ? 2 + offset : limit)
            if preview && verdict == .incomplete { return .incomplete }
            if verdict == .proved && capture != steps[1].move {
                if !preview { return .unsafe }
                if let previous = unanswered, previous.uci < capture.uci { continue }
                unanswered = capture
            }
        }
        return unanswered.map { .unanswered(first.move, $0) }
    }
}

extension MaterialProbe {
    /// Classify the original response independently of the hypothetical example.
    /// Keep the ordinary Stockfish grade even if the material outcome is unknown.
    func scoreAttack(_ detection: MaterialReview, played: MaterialSearch, decision: Decision) -> MaterialReview {
        func result(_ outcome: MaterialReview.Outcome, _ reason: String) -> MaterialReview {
            MaterialReview(targets, outcome, reason, example: detection.example, detector: revision, tableProof: detection.tableProof)
        }
        guard let example = detection.example, let target = targets.first else {
            return result(detection.outcome, detection.reason)
        }
        let unknown = result(.uncertain, "A defense exists. The effect of your move on this piece is unclear.")
        let actual = played.assessment
        guard actual.stable, actual.playedLine.first == decision.example.uci,
              played.earlierPlayed.first == decision.example.uci else { return unknown }

        if detection.tableProof != nil {
            // Only these exact branches were proved by the table lookup.
            if played.decisiveLoss && !played.adverseMate,
               [played.earlierPlayed, actual.playedLine].allSatisfy({ $0.starts(with: example.neglect) }) {
                return result(.exposed, "Your move allowed the tablebase capture and worsened the result.")
            }
            if played.sound && example.defense.first == decision.example.uci {
                return result(.protected, "Your move preserved the tablebase result.")
            }
            return unknown
        }
        guard let history = try? decision.replayLine(), history.supportsAttack(revision: revision) else { return unknown }
        // Keep both targets in the safety test for a focused double attack.
        let check = minimumGain == 2 ? self : twoPointPreview
        let lines = [played.earlierPlayed, actual.playedLine]
        if played.decisiveLoss && !played.adverseMate,
           check.losesTarget(played, target: target, requireSustained: false),
           let reply = board.replay(actual.playedLine)?.dropFirst().first?.move,
           (revision < 13 || board.recoveryStop(after: decision.example, capture: reply) == nil),
           lines.allSatisfy({ history.supportsProof($0, defense: false, revision: revision) && check.lossSurvivesRecaptures($0) }) {
            return result(.exposed, "Both searches found a capture of this piece with a sustained material loss.")
        }
        if (played.sound || actual.grade == .sound), lines.allSatisfy({
            history.supportsProof($0, defense: true, revision: revision) && check.defenseProblem($0, target: target, preview: true) == nil
        }) {
            return result(.protected, "The played move met the attack and held up in both searches.")
        }
        return unknown
    }
}
