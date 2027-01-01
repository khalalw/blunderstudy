import Foundation

/// These are observations about the board and the agreed move. They never
/// assign a cause to a miss or promote a theme to automatic daily practice.
enum DecisionTheme: String, CaseIterable, Sendable {
    case defense = "Attacked pieces"
    case mate = "Checkmate"
    case fork = "Fork"
    case pin = "Pin"
    case skewer = "Skewer"
    case hanging = "Hanging pieces"
    case checkingCapture = "Capture with check"
    case openFile = "Rook on an open file"
    case inCheck = "In check"

    func observation(_ moment: GameMoment, best: Move, result: Assessment) -> String? {
        let board = moment.position
        var captured: String {
            let target = board.pieces[best.to]
            return target == " " ? "pawn en passant" : TacticalOpportunity.role(target)
        }
        switch self {
        case .defense:
            guard let attack = result.material, attack.current, attack.resolved,
                  attack.example?.defense.first == best.uci else { return nil }
            let target = attack.targetDescription(in: board)
            guard !target.isEmpty else { return nil }
            return "\(target) under attack. One defense is \(board.san(best))."
        case .mate:
            if board.isMatingLine([best.uci]) {
                return "The \(TacticalOpportunity.role(board.pieces[best.from])) on \(squareName(best.from)) has mate with \(board.san(best))."
            }
            guard let line = result.mateOpportunity, line.first == best.uci,
                  board.isMatingLine(line), let last = board.replay(line)?.last else { return nil }
            return "The mating line starts with \(board.san(best)) and ends with \(last.san)."
        case .fork, .pin, .skewer:
            guard let skill = Skill(rawValue: rawValue) else { return nil }
            return TacticalOpportunity.confirmed(skill, in: moment, assessment: result)?.practiceIdea
        case .hanging:
            let prior = moment.ply > 0 ? moment.item.game.positions[moment.ply - 1] : nil
            guard result.winsHangingPiece(on: board, previous: prior) else { return nil }
            return "\(board.san(best)) takes the loose \(TacticalOpportunity.role(board.pieces[best.to])) on \(squareName(best.to))."
        case .checkingCapture:
            guard board.captures(best), board.playing(best).inCheck else { return nil }
            return "\(board.san(best)) takes a \(captured) with check."
        case .openFile:
            guard "Rr".contains(board.pieces[best.from]), best.from % 8 != best.to % 8,
                  !board.inCheck, !board.forcing(best),
                  (0..<8).allSatisfy({ !"Pp".contains(board.pieces[$0 * 8 + best.to % 8]) }) else { return nil }
            return "\(board.san(best)) brings the rook from \(squareName(best.from)) to the open \(squareName(best.to).prefix(1))-file."
        case .inCheck:
            guard board.inCheck else { return nil }
            let action = board.captures(best) ? "captures a \(captured)" :
                "Kk".contains(board.pieces[best.from]) ? "moves the king" : "blocks the check"
            return "\(board.san(best)) \(action) to get out of check."
        }
    }
}

package struct SimilarDecisions: Identifiable, Sendable {
    package struct Example: Identifiable, Sendable {
        package let moment: GameMoment
        package let grade: Assessment.Grade
        package let solution: Assessment
        package let idea: String
        package var id: Exercise { moment.id }
    }

    package let first: Example
    package let others: [Example]
    package let title: String
    package var id: Exercise { first.id }
    package var referenceSkill: ExampleSkill? { ExampleSkill(rawValue: title) }
    package var sound: Int { ([first] + others).count { $0.grade == .sound } }

    /// Opening a comparison records exposure, which itself advances the library
    /// revision. Check the actual sources and proofs while the set is open.
    package func current(_ example: Example, games: [String: LibraryGame], analyses: [String: GameAnalysis],
                         practice: Practice) -> Bool {
        let item = example.moment.item
        guard let live = games[item.id], live.automaticPractice, !live.isSparring,
              live.game.raw == item.game.raw, live.side == item.side, MaterialPool(live) == MaterialPool(item) else { return false }
        return !practice.insightDisputed(example.id) && example.moment.grade(in: analyses) == example.grade &&
            analyses[item.id]?.results[example.moment.ply]?.assessment == example.solution
    }
}

extension Practice {
    /// A short contrast set. Leave all scheduled boards (including due reviews)
    /// and the remaining turns in the player's session for their original owner.
    package func similarDecisions(to source: Exercise, games: [LibraryGame], analyses: [String: GameAnalysis],
                                  now: Date = .now) -> SimilarDecisions? {
        typealias Example = SimilarDecisions.Example
        guard case let .game(id, ply) = source, !Task.isCancelled,
              let origin = games.first(where: { $0.id == id }), origin.automaticPractice, !origin.isSparring,
              origin.game.moves.indices.contains(ply), !insightDisputed(source) else { return nil }
        let index = games.indexed
        func example(_ moment: GameMoment, themes: [DecisionTheme]) -> (DecisionTheme, Example)? {
            guard let job = analyses[moment.item.id], !job.disputed(moment.ply),
                  let saved = job.results[moment.ply]?.assessment, saved.stable, saved.witness != nil,
                  let best = moment.position.parse(saved.best) else { return nil }
            for theme in themes {
                guard let idea = theme.observation(moment, best: best, result: saved),
                      let decision = Decision(moment.id, library: index), decision.position.legalMoves.count > 1,
                      decision.savedReview(in: analyses) != nil,
                      moment.id.eligibleForStudy(in: index, analyses: analyses),
                      let grade = moment.grade(in: analyses), grade == saved.trainingGrade else { continue }
                if theme == .defense && saved.defenseGrade(for: grade) != grade { continue }
                return (theme, Example(moment: moment, grade: grade, solution: saved, idea: idea))
            }
            return nil
        }
        guard let (theme, first) = example(GameMoment(item: origin, ply: ply), themes: DecisionTheme.allCases) else { return nil }
        let pool = MaterialPool(origin)
        let protected = DeckExclusions(self, in: index, at: now, excluding: (active?.items ?? []) + [source],
                                       reserveEvenWhenDue: Set(schedule.keys))
        let recent = daily?.used ?? []
        let used = protected.excludedGames.union(recent.flatMap(\.allGames))
        var boards = protected.blockedBoards.union(recent.compactMap(\.board))
        let matches = games.filter {
            !used.contains($0.id) && $0.automaticPractice && !$0.isSparring &&
            analyses[$0.id]?.results.isEmpty == false && MaterialPool($0) == pool
        }.sorted {
            ($0.game.playedAt ?? $0.imported, $0.id) > ($1.game.playedAt ?? $1.imported, $1.id)
        }
        var distinct = Set<String>()
        var examples = [Example]()
        for item in matches where item.game.id != origin.game.id && distinct.insert(item.game.id).inserted {
            if Task.isCancelled || distinct.count > 60 { break }
            guard let job = analyses[item.id] else { continue }
            for index in item.playerPlies where job.results[index] != nil {
                if Task.isCancelled { return nil }
                let moment = GameMoment(item: item, ply: index)
                let board = moment.position.practiceKey
                guard !boards.contains(board), !insightDisputed(moment.id),
                      let (_, match) = example(moment, themes: [theme]), match.idea != first.idea else { continue }
                examples.append(match)
                boards.insert(board)
            }
        }
        guard !Task.isCancelled, !examples.isEmpty else { return nil }

        // When one game supplies both outcomes, choose its less common one
        // first so that a second game can still give us a contrast.
        let misses = examples.count { $0.grade == .miss }
        var wanted: Assessment.Grade = misses * 2 <= examples.count ? .miss : .sound
        var selected = [Example]()
        while selected.count < 3, let pick = examples.first(where: { $0.grade == wanted }) ?? examples.first {
            selected.append(pick)
            examples.removeAll { $0.moment.item.id == pick.moment.item.id || $0.idea == pick.idea }
            wanted = pick.grade == .miss ? .sound : .miss
        }
        return SimilarDecisions(first: first, others: selected.shuffled(), title: theme.rawValue)
    }
}
