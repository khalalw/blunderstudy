import Foundation

enum MixedDetector {
    static func detect(_ line: LabLine, executable: URL, worker: EngineWorker) async throws -> MixedProof? {
        guard line.ended == nil, line.board.legalMoves.count > 1, !line.claimable,
              line.clock <= line.moves.count else { return nil }
        if line.board.needsTables {
            return exact(line.board, choices: try await EndgameTables.shared.choices(line), allowPlans: true)
        }
        guard line.supportsEstimate else { return nil }
        let trials = try await MixedSearch.candidates(executable, line: line, worker: worker)
        if let decision = practical(line, trials: trials) { return decision }
        // Classifying a handful of tries cannot rule out a second good answer.
        guard var proof = classify(line, trials: trials),
              let top = trials.first(where: { $0.move.uci == proof.best }),
              let evidence = try await PuzzleCheck.compare(executable, line: line, move: top.move,
                                                            worker: worker, searched: top) else { return nil }
        proof.uniqueness = evidence
        return proof
    }

    /// Require two independently sound moves and a genuine choice that
    /// forfeits the objective. A close ranking alone is not a lesson.
    static func practical(_ line: LabLine, trials: [MixedTrial]) -> MixedProof? {
        guard trials.count >= 3, let top = trials.max(by: { $1.late.preferred(to: $0.late) }),
              top.both({ ($0.mate ?? 1) > 0 && $0.expected >= 900 }),
              top.early.agrees(with: top.late),
              trials.allSatisfy({ $0.early.expected <= top.early.expected + 60 }) else { return nil }
        let ranked = [top] + trials.filter { $0.move != top.move }
        let choices = ranked.compactMap { trial -> Assessment? in
            guard trial.early.agrees(with: trial.late) else { return nil }
            let answer = trial.assessment(against: top, practical: true)
            guard answer.grade != nil, answer.stable else { return nil }
            return answer
        }
        guard choices.first?.playedLine.first == top.move.uci,
              choices.filter({ $0.grade == .sound }).count >= 2,
              choices.contains(where: { $0.grade == .miss && $0.playedLine.count > 1 }) else { return nil }
        return MixedProof(kind: .plans, choices: choices, exact: false)
    }

    static func exact(_ board: Position, choices: LabChoices, allowPlans: Bool = false) -> MixedProof? {
        guard let goal = choices.before, goal != .loss, let best = choices.best, board.legalMoves.count > 1,
              Set(choices.results.keys) == Set(board.legalMoves), choices.results[best] == goal else { return nil }
        let unique = PuzzleCheck.unique(choices, at: board, move: best)
        let kind: MixedKind
        if !unique {
            guard allowPlans, choices.results.values.contains(where: { !$0.preserves(goal) }) else { return nil }
            kind = .plans
        } else if "Kk".contains(board.pieces[best.from]), !board.captures(best), !board.inCheck,
           board.pieces.allSatisfy({ "KkPp ".contains($0) }),
           choices.results.contains(where: { "Pp".contains(board.pieces[$0.key.from]) }),
           choices.results.allSatisfy({ !"Pp".contains(board.pieces[$0.key.from]) || !$0.value.preserves(goal) }) {
            kind = .waiting
        } else if board.inCheck || goal == .draw {
            kind = .defense
        } else if board.captures(best) {
            kind = .transition
        } else if best.promotion != nil || board.playing(best).inCheck {
            kind = .tactic
        } else { return nil }
        // Retain every legal root, so play needs neither an engine nor a table download.
        let roots = [best] + choices.results.keys.filter { $0 != best }.sorted { a, b in
            func priority(_ move: Move) -> Int { kind == .waiting && "Pp".contains(board.pieces[move.from]) ? 0 : 1 }
            return (priority(a), a.uci) < (priority(b), b.uci)
        }
        let results = roots.compactMap { move -> Assessment? in
            guard let outcome = choices.results[move] else { return nil }
            let kept = outcome.preserves(goal)
            return Assessment(best: best.uci, bestLine: [best.uci], playedLine: [move.uci],
                              verdict: kept ? "Result preserved" : "Result changed",
                              detail: "Local tables · \(goal.rawValue) before, \(outcome.rawValue.lowercased()) after your move.",
                              stable: true, grade: kept ? .sound : .miss, firstMove: .exact(goal, outcome),
                              puzzleFeedback: .exact(goal, outcome))
        }
        return MixedProof(kind: kind, choices: results, exact: true, uniqueness: unique ? .table(EndgameTables.catalog) : nil)
    }

    static func classify(_ line: LabLine, trials: [MixedTrial]) -> MixedProof? {
        let board = line.board
        guard trials.count >= 2, let top = trials.max(by: { $1.late.preferred(to: $0.late) }),
              top.both({ ($0.mate ?? 1) > 0 && $0.expected >= 900 }) else { return nil }
        // Both budgets must support the same leader. An equal, better or
        // unresolved challenger cannot receive a stable loss against it.
        let resolved = trials.map { ($0, $0.assessment(against: top)) }
        guard resolved.allSatisfy({ $1.grade == ($0.move == top.move ? .sound : .miss) }) else { return nil }
        let misses = trials.filter { $0.move != top.move }
        guard let firstMiss = misses.first else { return nil }
        func proof(_ kind: MixedKind, _ example: MixedTrial) -> MixedProof {
            let ordered = [top.move, example.move]
            let choices = resolved.sorted {
                (ordered.firstIndex(of: $0.0.move) ?? 2) < (ordered.firstIndex(of: $1.0.move) ?? 2)
            }.map(\.1)
            return MixedProof(kind: kind, choices: choices, exact: false)
        }

        let probe = MaterialProbe(position: board, previous: line.boards.dropLast().last)
        if board.inCheck {
            return proof(.defense, firstMiss)
        }
        if let neglect = misses.first(where: { $0.move == probe.neglect }) {
            let search = MaterialSearch(assessment: neglect.assessment(against: top), earlierBest: top.early.moves,
                                        earlierPlayed: neglect.early.moves, decisiveLoss: true, sound: false)
            if probe.confirm(search).example != nil { return proof(.defense, neglect) }
        }
        // A developing move allows the same mating reply at both depths.
        // The preventive move must actually rule that reply out.
        if !board.forcing(top.move), let natural = misses.first(where: { trial in
            guard board.activity(trial.move) != nil, !board.forcing(trial.move),
                  trial.early.moves.count >= 2, trial.late.moves.count >= 2,
                  trial.early.moves[1] == trial.late.moves[1] else { return false }
            let protected = board.playing(top.move)
            let reply = trial.late.moves[1]
            let stillMates = protected.isMatingLine([reply])
            return !stillMates && trial.both { ($0.mate ?? 0) < 0 &&
                board.playing(trial.move).isMatingLine([reply]) }
        }) { return proof(.prevention, natural) }

        func trade(_ trial: MixedTrial) -> Bool {
            board.exchangeOffer(trial.move) && trial.both {
                guard let reply = board.replay(Array($0.moves.prefix(2))), reply.count == 2 else { return false }
                return reply[1].move.to == trial.move.to &&
                    reply[1].position.balance(for: board.turn) == board.balance(for: board.turn)
            }
        }
        if let sacrifice = misses.first(where: { trial in
            board.forcing(trial.move) && trial.both { board.showsSacrifice($0.moves) }
        }) { return proof(.temptation, sacrifice) }
        if board.captures(top.move), let decline = misses.first(where: { !board.captures($0.move) }) {
            let after = board.playing(top.move)
            if (!board.labEnding && after.labEnding) || (!board.needsTables && after.needsTables) {
                return proof(.transition, decline)
            }
            if trade(top) {
                if top.both({ $0.expected >= 1700 }) { return proof(.simplify, decline) }
                return proof(.exchange, decline)
            }
        }
        if !board.captures(top.move), let avoid = misses.first(where: trade) { return proof(.decline, avoid) }
        if top.both({ result in
            if (result.mate ?? 0) > 0 { return true }
            guard board.forcing(top.move), result.expected >= 1350,
                  let steps = board.replay(Array(result.moves.prefix(8))), steps.count >= 6 else { return false }
            return steps.suffix(4).allSatisfy { $0.position.balance(for: board.turn) >= board.balance(for: board.turn) + 3 }
        }) { return proof(.tactic, firstMiss) }

        // A clear material screen alone says nothing about whether the move is quiet.
        // Withhold ambiguous searches, urgent threats and positions with a viable forcing line.
        guard probe.targets.isEmpty, top.late.mate == nil,
              (300...1700).contains(top.late.expected),
              !board.pieces.indices.contains(where: { i in
                  "QRBNqrbn".contains(board.pieces[i]) && board.pieces[i].isUppercase == (board.turn == .white) &&
                      !board.exchangeThreats(to: i).isEmpty
              }),
              !board.forcing(top.move) else { return nil }
        func useful(_ trial: MixedTrial) -> Bool {
            board.activity(trial.move) != nil && abs(trial.early.expected - trial.late.expected) <= 80 &&
                trial.both { result in
                    guard let steps = board.replay(Array(result.moves.prefix(4))), steps.count == 4,
                          !steps[0].position.forcing(steps[1].move) else { return false }
                    return steps.allSatisfy { !$0.position.inCheck &&
                        $0.position.balance(for: board.turn) == board.balance(for: board.turn) }
                }
        }
        guard useful(top) else { return nil }
        return proof(.improvement, firstMiss)
    }
}
