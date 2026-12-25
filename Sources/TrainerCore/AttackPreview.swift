import Foundation

enum AttackCheck: Sendable {
    case baseline, automatic, recheck
}

/// One diagnostic per withheld or negative preview. Keep counts independent
/// of the wording in the review panel and of the scored v2 result.
enum PreviewStop: String, Codable, Sendable {
    case noNewAttack, multipleTargets, inCheck, forced
    case noLegalCapture, exchangeDisproved, defenderMoved, exchangeIncomplete, noQuiet
    case history, castling, tablesUnavailable, tableProof, timeout
    case unstable, noLoss, mate, verifiedMate, differentReplies, otherTarget, shortLine
    case materialRecovered, recoveryRemoved, differentDefenses, noSafeDefense
    case captureUnclear, captureRefuted, captureStands
}

/// Exact outcomes are always from the attacked player's perspective.
public struct MaterialTableProof: Codable, Equatable, Sendable {
    public let before: LabOutcome
    public let afterCapture: LabOutcome
    let catalog: String
}

extension LabLine {
    /// A previous visit alone does not allow a draw claim. The candidate
    /// requires the complete reversible prefix and checks the actual history
    /// again at every ply, including claims by an intended move.
    func supportsAttack(revision: Int) -> Bool {
        guard revision >= 13, !board.needsTables else { return supportsEstimate }
        guard ended == nil, clock < 99, clock <= moves.count, !claimable, intendedClaims.isEmpty else { return false }
        // An intended fifth visit is reported as automatic rather than claimable.
        // Reject an earlier third visit within the complete reversible prefix.
        // The proof below checks each subsequent ply for claims and endings.
        if revision >= 14 && clock >= 8 {
            var visits = [Data: Int]()
            for position in boards.suffix(clock + 1) {
                let key = position.referenceKey
                visits[key, default: 0] += 1
                if visits[key] == 3 { return false }
            }
        }
        return true
    }

    /// Count only playable plies. A draw or an available claim cannot prove
    /// sustained loss. Keep the existing exception for a short mating defense.
    func supportsProof(_ moves: [String], defense: Bool, revision: Int = MaterialReview.version) -> Bool {
        guard supportsAttack(revision: revision), let steps = board.replay(moves), !steps.isEmpty else { return false }
        var line = self
        for (index, step) in steps.enumerated() {
            line.append(step.move)
            if let end = line.ended {
                guard index == steps.count - 1, end == .loss else { return false }
                return defense ? steps.count % 2 == 1 : steps.count >= 6 && steps.count % 2 == 0
            }
            if line.claimable || !line.intendedClaims.isEmpty { return false }
        }
        return steps.count >= 6
    }
}

extension Comparison {
    /// At either extreme of the WDL scale a real loss can leave the estimated
    /// outcome unchanged. This corroborates a material proof only, never a grade.
    func supportsMaterialLoss(earlier: Comparison) -> Bool {
        let values = [earlier.best, earlier.played, best, played].map(\.expected)
        guard values.allSatisfy({ $0 <= 100 }) || values.allSatisfy({ $0 >= 1900 }) else { return false }
        return prefersMaterialDefense(earlier: earlier)
    }

    func prefersMaterialDefense(earlier: Comparison) -> Bool {
        guard best.root == earlier.best.root, played.root == earlier.played.root else { return false }
        return [earlier, self].allSatisfy { pair in
            guard let defense = pair.best.centipawns, let neglect = pair.played.centipawns else { return false }
            return defense - neglect >= 100 && pair.best.expected >= pair.played.expected
        }
    }
}

extension MaterialProbe {
    /// Freeze opportunity evidence before scoring the game move.
    /// A hypothetical line never supplies a move grade or puzzle solution.
    func preview(initialFEN: String, prefix: [String], baseline: MaterialReview,
                 trials: [String: MaterialSearch], tables: EndgameTables = .shared,
                 allowRetry: Bool = false,
                 forceCapture: (_ defense: Move, _ capture: Move) async throws -> MaterialSearch? = { _, _ in nil },
                 alternativeDefense: (Move, MaterialSearch) async throws -> MaterialSearch? = { _, _ in nil },
                 search: (Move, _ deeper: Bool) async throws -> MaterialSearch) async throws -> MaterialReview {
        try Task.checkCancellation()
        func result(_ reason: String, _ example: MaterialExample? = nil, proof: MaterialTableProof? = nil,
                    stop: PreviewStop? = nil) -> MaterialReview {
            MaterialReview(targets, .uncertain, reason, example: example,
                           detector: revision, tableProof: proof, previewStop: stop)
        }
        guard neglect != nil, let target = targets.first else {
            if incompleteExchange {
                return result("The exchange search reached its limit.", stop: .exchangeIncomplete)
            }
            let screen = minimumGain == 2 ? confirm(nil) : baseline
            let stop: PreviewStop
            if targets.isEmpty { stop = .noNewAttack }
            else if board.legalMoves.count < 2 { stop = .forced }
            else if board.inCheck { stop = .inCheck }
            else if targets.count > 1 { stop = .multipleTargets }
            else if board.legalThreats(to: targets[0]).isEmpty { stop = .noLegalCapture }
            else if screen.outcome == .neutral {
                stop = hasAbandonedDefenderExample() ? .defenderMoved : .exchangeDisproved
            } else { stop = .noQuiet }
            if stop == .defenderMoved,
               let lesson = try await abandonedDefenderExample(initialFEN: initialFEN, prefix: prefix, search: search) {
                return MaterialReview(targets, .neutral,
                    "The piece is defended here. Moving its only defender allows a capture with no immediate recapture.",
                    detector: revision, abandonedDefense: lesson)
            }
            return MaterialReview(targets, screen.outcome, screen.reason, detector: revision,
                                  previewStop: stop)
        }
        guard let history = try? LabLine(initialFEN: initialFEN, prefix: prefix),
              history.board == board, history.supportsAttack(revision: revision) else {
            return result("The move history cannot rule out an earlier ending or draw claim.", stop: .history)
        }
        if board.needsTables {
            guard board.smallEnding else { return result("The castling rights prevent an exact check.", stop: .castling) }
            do {
                if let (example, proof) = try await tables.attackedPiece(history, target: target, quiet: quietCandidates) {
                    let change = proof.before == .draw ? "a draw into a loss" :
                        (proof.afterCapture == .draw ? "a win into a draw" : "a win into a loss")
                    return result("In this example, allowing the capture turns \(change). Moving the piece preserves the original result.",
                                  example, proof: proof)
                }
                return result("The tables did not establish both a worse result after capture and a safe defense.", stop: .tableProof)
            } catch LabError.unavailable, EndgameTables.Failure.unavailable {
                return result("No verified endgame table result is available for this position.", stop: .tablesUnavailable)
            }
        }

        var recapture: MaterialReview?
        var partialLoss: MaterialReview?
        lazy var twoPoint = twoPointPreview
        var stop: PreviewStop?
        var surviving: (defense: Move, capture: Move, witness: MaterialSearch)?
        var needsDefense: (move: Move, trial: MaterialSearch)?

        func example(_ witness: MaterialSearch, _ reason: String) -> MaterialReview {
            let example = MaterialExample(neglect: witness.assessment.playedLine, defense: witness.assessment.bestLine)
            let message = witness.materialOnlyLoss ?
                "The defense saves material. Both lines still have a similar expected result." :
                revision >= 13 && !witness.decisiveLoss ?
                "Both searches support a material saving. The change in expected result is unclear." : reason
            return result(message, example)
        }

        func supported(_ trial: MaterialSearch, _ move: Move, _ reason: String) -> MaterialReview? {
            // A different defense can still work if it was competitive at both
            // budgets.
            for witness in [trial] + trial.pairedDefenses.map(\.trial) {
                switch inspect(witness, move: move, target: target, history: history) {
                case .verified:
                    return example(witness, reason)
                case .recaptured:
                    if recapture == nil {
                        recapture = example(witness, "Both searches confirm the material loss after immediate recaptures.")
                    }
                case let .unanswered(defense, capture):
                    if surviving == nil { surviving = (defense, capture, witness) }
                    if needsDefense == nil { needsDefense = (move, trial) }
                case let .stopped(issue):
                    if needsDefense == nil, issue == .noSafeDefense { needsDefense = (move, trial) }
                    if issue == .materialRecovered {
                        // A pawn recovered after losing a minor piece can leave
                        // a real two-point loss. Recheck the entire proof at
                        // that floor, including both defenses. Prefer v9 proof.
                        if minimumGain == 3, partialLoss == nil, twoPoint.quietCandidates.contains(move) {
                            switch twoPoint.inspect(witness, move: move, target: target, history: history) {
                            case .verified, .recaptured:
                                partialLoss = example(witness, "Both searches show a loss of at least two points even after recovering material.")
                            default: break
                            }
                        }
                    }
                    if stop == nil || issue == .exchangeIncomplete { stop = issue }
                }
            }
            return nil
        }

        // Reuse the original two comparisons when possible. A single deeper
        // pair is allowed only if the target capture appeared in a trial.
        var retryMove: Move?
        var attempted = Set<Move>()
        for move in [neglect, alternate].compactMap({ $0 }) {
            let trial: MaterialSearch
            if let saved = trials[move.uci] {
                trial = saved
            } else if minimumGain == 2 {
                // These supplemental trials must never be reused to grade the game move.
                try Task.checkCancellation()
                do {
                    trial = try await search(move, false)
                } catch EngineProbe.Failure.timedOut {
                    try Task.checkCancellation()
                    return result("The additional exchange check timed out.", stop: .timeout)
                }
                try Task.checkCancellation()
            } else {
                continue
            }
            attempted.insert(move)
            if let review = supported(trial, move, "Both searches support this capture and defense.") { return review }
            if allowRetry, retryMove == nil, !trial.assessment.stable || trial.earlierBest.first != trial.assessment.best,
               [trial.earlierPlayed, trial.assessment.playedLine].contains(where: { moves in
                   moves.count >= 2 && moves.first == move.uci && moves[1].dropFirst(2).prefix(2) == squareName(target)
               }) {
                retryMove = move
            }
        }
        // A third ordinary quiet move is a preview witness only. Keep it out of
        // the v2 trials that may later be reused when grading the played move.
        if let recapture { return recapture }
        if attempted.count == 2, partialLoss == nil, let thirdQuiet = thirdQuiet() {
            attempted.insert(thirdQuiet)
            try Task.checkCancellation()
            do {
                let trial = try await search(thirdQuiet, false)
                try Task.checkCancellation()
                if let review = supported(trial, thirdQuiet, "Both searches verify the third quiet example and its defense.") {
                    return review
                }
            } catch EngineProbe.Failure.timedOut {
                try Task.checkCancellation()
                stop = .timeout
            }
        }
        if let recapture { return recapture }
        if let partialLoss { return partialLoss }
        // Spend one further quiet trial on a concrete competing exchange or
        // recovery. A mate signal, short line or unstable reply is insufficient.
        // A failed defense instead needs a different saving move.
        if revision >= 15, !attempted.isEmpty, needsDefense == nil,
           let issue = stop, [.otherTarget, .materialRecovered, .recoveryRemoved].contains(issue),
           let quiet = nextQuiet(excluding: attempted) {
            try Task.checkCancellation()
            do {
                let trial = try await search(quiet, false)
                try Task.checkCancellation()
                if let review = supported(trial, quiet, "Both searches verify a different quiet example and its defense.") {
                    return review
                }
                if let review = recapture ?? partialLoss { return review }
            } catch EngineProbe.Failure.timedOut {
                try Task.checkCancellation()
                stop = .timeout
            }
        }
        if let retryMove {
            try Task.checkCancellation()
            let deeper: MaterialSearch
            do {
                deeper = try await search(retryMove, true)
            } catch EngineProbe.Failure.timedOut {
                // The optional investigation must not pause a playable game.
                try Task.checkCancellation()
                return result("The extra check timed out. The threat remains unconfirmed.", stop: .timeout)
            }
            try Task.checkCancellation()
            if let review = supported(deeper, retryMove, "Two deeper searches agree on the capture and a defense.") {
                return review
            }
        }
        if let recapture { return recapture }
        if let partialLoss { return partialLoss }
        try Task.checkCancellation()
        if let surviving, stop != .exchangeIncomplete {
            // Through v14 the child search is diagnostic only. The v15
            // candidate also checks the actual refutation at both budgets.
            do {
                let check = try await forceCapture(surviving.defense, surviving.capture)
                try Task.checkCancellation()
                stop = captureStatus(check, defense: surviving.defense, capture: surviving.capture, history: history)
                if revision >= 15, stop == .captureRefuted, let check,
                   let line = refutation(check, witness: surviving.witness, defense: surviving.defense,
                                         capture: surviving.capture, history: history) {
                    return result("After the defense, taking the piece allows an immediate recovery.",
                                  MaterialExample(neglect: surviving.witness.assessment.playedLine, defense: line))
                }
            } catch EngineProbe.Failure.timedOut {
                try Task.checkCancellation()
                stop = .timeout
            }
        }
        if revision >= 15, let (move, trial) = needsDefense, stop != .exchangeIncomplete, stop != .timeout {
            do {
                try Task.checkCancellation()
                let alternate = try await alternativeDefense(move, trial)
                try Task.checkCancellation()
                if let alternate, alternate.earlierPlayed == trial.earlierPlayed,
                   alternate.assessment.playedLine == trial.assessment.playedLine {
                    if let review = supported(alternate, move, "Both searches verify another defense against this loss.") {
                        return review
                    }
                    if let review = recapture ?? partialLoss { return review }
                }
            } catch EngineProbe.Failure.timedOut {
                try Task.checkCancellation()
                stop = .timeout
            }
        }
        return result("The checks could not verify a sustained loss and defense within playable moves.",
                      stop: stop ?? .noSafeDefense)
    }

    /// After the target falls, a capture and its immediate recapture on that
    /// square can straddle the threshold. Never skip a free move or a promotion.
    func lossSurvivesRecaptures(_ moves: [String]) -> Bool {
        guard let steps = board.replay(moves), steps.count >= 6 else { return false }
        let ceiling = board.balance(for: board.turn) - Int(minimumGain)
        for i in 1..<steps.count where steps[i].position.balance(for: board.turn) > ceiling {
            let capture = steps[i].move
            guard i.isMultiple(of: 2), i + 1 < steps.count,
                  capture.promotion == nil, steps[i - 1].position.pieces[capture.to] != " ",
                  steps[i + 1].move.to == capture.to, steps[i + 1].move.promotion == nil,
                  steps[i + 1].position.balance(for: board.turn) <= ceiling else { return false }
        }
        return true
    }

    private enum Evidence {
        case verified, recaptured, unanswered(Move, Move), stopped(PreviewStop)
    }

    private func inspect(_ witness: MaterialSearch, move: Move, target: Int, history: LabLine) -> Evidence {
        let result = witness.assessment
        if witness.adverseMate {
            // A mating continuation cannot prove a material opportunity.
            let verified = witness.hasVerifiedMatingLoss(on: board, after: move)
                && history.supportsProof(witness.earlierPlayed, defense: false, revision: revision)
                && history.supportsProof(result.playedLine, defense: false, revision: revision)
            return .stopped(verified ? .verifiedMate : .mate)
        }
        guard witness.earlierBest.first == result.best, result.bestLine.first == result.best else {
            return .stopped(.differentDefenses)
        }
        let materialEvidence = witness.materialOnlyLoss || (revision >= 13 && witness.materialPreference)
        guard result.stable || materialEvidence else { return .stopped(.unstable) }
        guard witness.decisiveLoss || materialEvidence else { return .stopped(.noLoss) }
        guard result.playedLine.count >= 6, witness.earlierPlayed.count >= 6 else { return .stopped(.shortLine) }
        guard result.playedLine.prefix(2).elementsEqual(witness.earlierPlayed.prefix(2)) else {
            return .stopped(.differentReplies)
        }
        guard result.playedLine.first == move.uci, let capture = board.playing(move).parse(result.playedLine[1]),
              capture.to == target else { return .stopped(.otherTarget) }
        guard let passed = board.afterPass, passed.legalMoves.contains(capture) else { return .stopped(.otherTarget) }
        for position in [passed, board.playing(move)] {
            switch position.exchangeResult(capture, minimum: minimumGain) {
            case .incomplete: return .stopped(.exchangeIncomplete)
            case .disproved: return .stopped(.exchangeDisproved)
            case .proved: break
            }
        }
        if revision >= 13, let stop = board.recoveryStop(after: move, capture: capture) {
            return .stopped(stop)
        }
        let defenses = [witness.earlierBest, result.bestLine]
        guard history.supportsProof(result.playedLine, defense: false, revision: revision),
              history.supportsProof(witness.earlierPlayed, defense: false, revision: revision),
              defenses.allSatisfy({ history.supportsProof($0, defense: true, revision: revision) })
        else { return .stopped(.history) }
        var unanswered: Move?
        for line in defenses {
            switch defenseProblem(line, target: target, preview: true) {
            case .unsafe: return .stopped(.noSafeDefense)
            case .incomplete: return .stopped(.exchangeIncomplete)
            case let .unanswered(defense, reply):
                guard reply == capture, !board.playing(defense).needsTables else { return .stopped(.noSafeDefense) }
                unanswered = defense
            case nil: break
            }
        }
        if losesTarget(witness, target: target) {
            if let unanswered { return .unanswered(unanswered, capture) }
            return .verified
        }
        guard losesTarget(witness, target: target, requireSustained: false),
              lossSurvivesRecaptures(witness.earlierPlayed), lossSurvivesRecaptures(result.playedLine) else {
            return .stopped(unanswered == nil ? .materialRecovered : .noSafeDefense)
        }
        if let unanswered { return .unanswered(unanswered, capture) }
        return .recaptured
    }
}

extension EndgameTables {
    /// A legal capture must realize the opponent's best outcome after neglect.
    /// A material count or a change caused by some other reply is insufficient.
    func attackedPiece(_ history: LabLine, target: Int, quiet: [Move]) throws -> (MaterialExample, MaterialTableProof)? {
        let board = history.board
        let choices = try choices(history)
        guard let before = choices.before, before != .loss,
              try read(history.boards, at: history.moves.count)?.labOutcome == before else { return nil }
        let saves = choices.results.keys.filter { $0.from == target && choices.results[$0] == before }
        guard let save = saves.sorted(by: { $0.uci < $1.uci }).first(where: { move in
            !board.playing(move).legalMoves.contains { $0.to == move.to }
        }) else { return nil }

        let threats = board.exchangeThreats(to: target)
        for move in quiet {
            try Task.checkCancellation()
            guard let after = choices.results[move], after.rank < before.rank else { continue }
            var left = history
            left.append(move)
            guard left.supportsEstimate else { continue }
            let captures = left.board.legalMoves.filter { threats.contains($0) && left.board.winsExchange($0) }
            for capture in captures.sorted(by: { $0.uci < $1.uci }) {
                var taken = left
                taken.append(capture)
                guard !taken.board.legalMoves.contains(where: { $0.to == target }),
                      try read(taken.boards, at: taken.moves.count)?.labOutcome == after else { continue }
                let example = MaterialExample(neglect: [move.uci, capture.uci], defense: [save.uci])
                return (example, MaterialTableProof(before: before, afterCapture: after, catalog: Self.catalog))
            }
        }
        return nil
    }
}

extension MaterialReview {
    /// Reopen without the tables installed. Check the recorded provenance and
    /// both legal branches, leaving the original game and its v2 review intact.
    func validPreview(for decision: Decision, baseline: MaterialReview?) -> Bool {
        if let abandonedDefense {
            guard detector == 11 || supportedPrimary, outcome == .neutral, example == nil, tableProof == nil, previewStop == nil,
                  let baseline, baseline.detector == Self.baselineVersion || (supportedPrimary && baseline.detector == detector),
                  baseline.outcome == .neutral, baseline.targets == targets,
                  let history = try? decision.replayLine(), history.supportsEstimate else { return false }
            let probe = MaterialProbe(position: decision.position, previous: decision.previous).forPreview(revision: detector)
            return probe.targets == targets && probe.validAbandonedDefenderExample(abandonedDefense, history: history)
        }
        guard (3...Self.previousVersion).contains(detector) || current, outcome == .uncertain,
              let baseline, baseline.detector == Self.baselineVersion,
              previewStop == nil || (detector >= 9 && example == nil),
              targets.count == 1 else { return false }
        guard example != nil else { return targets == baseline.targets && tableProof == nil && baseline.example != nil }
        return validExample(for: decision, originalTargets: baseline.targets)
    }

    func validExample(for decision: Decision, originalTargets: [Int], primary: Bool = false) -> Bool {
        guard let history = try? decision.replayLine() else { return false }
        return validExample(history: history, previous: decision.previous, originalTargets: originalTargets, primary: primary)
    }

    func validExample(history: LabLine, previous: Position?, originalTargets: [Int], primary: Bool) -> Bool {
        guard targets.count == 1, let target = targets.first, let example else { return false }
        let focused = originalTargets != targets
        guard !focused || (detector >= 10 && originalTargets.count == 2) else { return false }
        let board = history.board
        guard history.supportsAttack(revision: detector),
              let loss = board.replay(example.neglect), loss.count >= 2,
              let save = board.replay(example.defense)?.first,
              loss[0].move.from != target, board.pieces[loss[0].move.to] == " ",
              !loss[0].position.inCheck, board.legalThreats(to: target).contains(loss[1].move),
              loss[1].move.to == target else { return false }
        if focused || primary {
            let original = MaterialProbe(position: board, previous: previous)
            let probe = original.forPreview(revision: detector)
            guard original.targets == originalTargets, probe.targets == targets,
                  probe.quietCandidates.contains(loss[0].move) else { return false }
            // The saved attacker must be the one that passed both exchanges.
            // Only the sustained loss may be rechecked at a lower threshold.
            guard board.exchangeThreats(to: target, minimum: probe.minimumGain).contains(loss[1].move),
                  loss[0].position.winsExchange(loss[1].move, minimum: probe.minimumGain) else { return false }
            func supports(_ check: MaterialProbe) -> Bool {
                check.lossSurvivesRecaptures(example.neglect) &&
                check.defenseProblem(example.defense, target: target, preview: true) == nil
            }
            if tableProof == nil && !supports(probe) {
                guard probe.minimumGain == 3, probe.twoPointPreview.quietCandidates.contains(loss[0].move),
                      supports(probe.twoPointPreview) else { return false }
            }
        }
        if let proof = tableProof {
            var left = history
            left.append(loss[0].move)
            return left.supportsEstimate && board.smallEnding && proof.catalog == EndgameTables.catalog &&
                proof.before.rank > proof.afterCapture.rank && loss.count == 2 && example.defense.count == 1 &&
                save.move.from == target && !save.position.legalMoves.contains { $0.to == save.move.to } &&
                !loss[1].position.legalMoves.contains { $0.to == target }
        }
        if detector >= 13, board.recoveryStop(after: loss[0].move, capture: loss[1].move) != nil { return false }
        return !board.needsTables && history.supportsProof(example.neglect, defense: false, revision: detector)
            && history.supportsProof(example.defense, defense: true, revision: detector)
    }
}
