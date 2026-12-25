import Foundation

extension Position {
    /// A legal capture of a loose piece, excluding an immediate takeback.
    /// Only a verified best move can establish the theme for a game or puzzle.
    func takesHangingPiece(_ move: Move, previous: Position?) -> Bool {
        guard "NBRQnbrq".contains(pieces[move.to]) else { return false }
        if let previous, previous.pieces[move.to] != " ", previous.pieces[move.to] != pieces[move.to] {
            return false
        }
        return !playing(move).legalMoves.contains { $0.to == move.to }
    }
}

extension Assessment {
    func winsHangingPiece(on board: Position, previous: Position?) -> Bool {
        guard stable, let witness, let move = board.parse(best),
              board.takesHangingPiece(move, previous: previous) else { return false }
        let balance = board.balance(for: board.turn)
        return [witness.best, bestLine].allSatisfy { line in
            guard line.first == best, let steps = board.replay(line) else { return false }
            return steps.allSatisfy { $0.position.balance(for: board.turn) > balance }
        }
    }
}

/// Only allow public puzzle rows and already verified reference games.
/// A personal position is familiar as soon as the game is imported.
enum ExampleInput: Sendable {
    case csv(PuzzleRow)
    case collection(ReferencePuzzle)

    func verify(executable: URL, worker: EngineWorker, engine: String,
                check: @Sendable () async throws -> Void) async throws -> UnfamiliarExample? {
        let line: LabLine
        let nominations: [ExampleSkill]
        switch self {
        case .csv(let row):
            line = try row.root()
            nominations = ExampleSkill.nominations(row.themes)
        case .collection(let puzzle):
            line = puzzle.line
            nominations = ExampleSkill.allCases
        }
        let board = line.board
        guard line.supportsEstimate, !line.claimable, board.legalMoves.count > 1 else { return nil }
        let geometry = TacticalProbe(board, ply: line.moves.count)
        let mates = geometry.options[.mate] ?? []
        guard mates.count < 2 else { return nil }
        var attack: MaterialReview?
        if nominations.contains(.defense), let previous = line.boards.dropLast().last {
            let probe = MaterialProbe(position: board, previous: previous)
            if probe.forPreview.neglect != nil {
                let frozen = try await EngineAnalysis.detectMaterial(executable: executable,
                    initialFEN: line.boards[0].fen, prefix: line.moves.map(\.uci), probe: probe,
                    tactics: TacticalLine(root: board, previous: previous, previousMove: line.moves.last),
                    profile: .init(.standard), worker: worker, verify: check)
                if let finding = frozen.preview, finding.current, finding.example != nil {
                    attack = finding
                }
            }
        }
        guard nominations.contains(where: { skill in
            if skill == .defense { return attack != nil }
            if skill == .hanging {
                let previous = line.boards.dropLast().last
                return board.legalMoves.contains { board.takesHangingPiece($0, previous: previous) }
            }
            return skill == .mate || skill.motif.flatMap { geometry.options[$0] } != nil
        }) else { return nil }

        // No source answer participates in discovery or the all-rivals search.
        try await check()
        let puzzle: ReferencePuzzle
        var rating: Int?, game: String?, solution: [String]?
        switch self {
        case .csv(let row):
            let origin = ReferenceOrigin(digest: row.digest, row: row.row, ply: 1, label: "Lichess · \(row.id)")
            let candidate = ReferenceCandidate(line: line, origin: origin, priority: 0)
            guard let proof = try await MixedDetector.detect(line, executable: executable, worker: worker),
                  let verified = ReferencePuzzle(candidate: candidate, proof: proof, engine: engine),
                  row.moves.dropFirst().first == proof.best else { return nil }
            guard let moves = row.solution(for: verified) else { return nil }
            solution = moves
            puzzle = verified
            rating = row.rating
            game = row.game
        case .collection(let saved):
            guard saved.first == nil, !saved.retired, saved.valid else { return nil }
            puzzle = saved
        }
        // Require a concrete payoff for new labels. Previously saved examples
        // retain their original geometric check when reopened.
        let skills = nominations.filter { skill in
            guard UnfamiliarExample.matches(skill, puzzle, geometry, attack) else { return false }
            guard let motif = skill.motif, motif.materialTactic else { return true }
            guard let answer = puzzle.proof.choices.first else { return false }
            return TacticalOpportunity.confirmed(motif, history: puzzle.line, assessment: answer) != nil
        }
        guard !skills.isEmpty else { return nil }
        let example = UnfamiliarExample(puzzle: puzzle, skills: skills, attack: attack, rating: rating,
                                        game: game, solution: solution)
        return example.valid ? example : nil
    }
}

public struct UnfamiliarExample: Codable, Sendable, Identifiable {
    public let puzzle: ReferencePuzzle
    public let skills: [ExampleSkill]
    let attack: MaterialReview?
    let rating: Int?
    let game: String?
    // The published puzzle ends on a solver turn. The search PV may end earlier
    // or contain unrelated play after the combination.
    public internal(set) var solution: [String]? = nil
    public var id: String { puzzle.id }
    public var fromCSV: Bool { rating != nil }

    static func matches(_ skill: ExampleSkill, _ puzzle: ReferencePuzzle, _ geometry: TacticalProbe,
                        _ attack: MaterialReview?) -> Bool {
        guard let move = puzzle.solution, let answer = puzzle.proof.choices.first else { return false }
        switch skill {
        case .hanging:
            return answer.winsHangingPiece(on: puzzle.board, previous: puzzle.line.boards.dropLast().last)
        case .endgame:
            return geometry.options[.end] != nil
        case .defense:
            // Collection and CSV nominations are cached once. Reopen their
            // original proof without promoting it to the current detector.
            guard let attack, attack.supportedPrimary, let target = attack.targets.first,
                  attack.example?.defense.first == move.uci else { return false }
            let line = puzzle.line
            guard let prior = line.boards.dropLast().last,
                  attack.validExample(history: line, previous: prior,
                                      originalTargets: line.board.newTargets(after: prior), primary: true) else { return false }
            if puzzle.proof.exact { return attack.tableProof != nil }
            let probe = MaterialProbe(position: line.board, previous: prior).forPreview(revision: attack.detector)
            let check = probe.minimumGain == 2 ? probe : probe.twoPointPreview
            guard let early = answer.witness?.best else { return false }
            return [early, answer.bestLine].allSatisfy {
                line.supportsProof($0, defense: true, revision: attack.detector) &&
                    check.defenseProblem($0, target: target, preview: true) == nil
            }
        case .mate:
            if geometry.options[.mate] == [move] { return true }
            guard let early = answer.witness?.best else { return false }
            return puzzle.board.isMatingLine(early) && puzzle.board.isMatingLine(answer.bestLine)
        default:
            return skill.motif.flatMap { geometry.options[$0] }?.contains(move) == true
        }
    }

    var valid: Bool {
        guard puzzle.valid, puzzle.line.supportsEstimate, !skills.isEmpty else { return false }
        if let solution {
            guard fromCSV, solution.count <= 255, !solution.count.isMultiple(of: 2),
                  solution.first == puzzle.proof.best,
                  let frames = puzzle.board.replay(solution), frames.count == solution.count,
                  !skills.contains(.mate) || frames.last?.san.hasSuffix("#") == true else { return false }
            var history = puzzle.line
            for (token, frame) in zip(solution, frames) {
                guard frame.move.uci == token, history.ended == nil, !history.claimable else { return false }
                history.append(frame.move)
            }
        }
        let probe = TacticalProbe(puzzle.board, ply: puzzle.line.moves.count, candidate: puzzle.proof.best)
        return (probe.options[.mate]?.count ?? 0) < 2 && skills.allSatisfy { Self.matches($0, puzzle, probe, attack) }
    }
}

public struct ExampleResult: Sendable {
    public internal(set) var solved = 0
    public internal(set) var attempted = 0
}

public struct ExampleFocus: Sendable {
    public let games: Int
    public let misses: [ExampleSkill: Int]
    public let chances: [ExampleSkill: Int]
    public let rates: [ExampleSkill: Double]
    public let ranked: [ExampleSkill]

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice) {
        // Approximate PGN dates order this sample only. Never assign an import
        // date as the playing date or write it into the game.
        let dated = games.compactMap { item -> (Date, LibraryGame)? in
            guard item.automaticPractice, analyses[item.id]?.results.isEmpty == false,
                  let date = item.game.playedAt ?? item.game.startedAt ?? item.game.pgnDay else { return nil }
            return (date, item)
        }.sorted { ($0.0, $0.1.id) > ($1.0, $1.1.id) }
        var seen = Set<String>()
        var recent = [LibraryGame]()
        for (_, item) in dated where seen.insert(item.game.id).inserted {
            recent.append(item)
            if recent.count == 20 { break }
        }

        var chances = [ExampleSkill: Int](), misses = [ExampleSkill: Int]()
        var sources = [ExampleSkill: Set<String>]()
        for item in recent {
            for ply in item.playerPlies {
                if Task.isCancelled { break }
                let moment = GameMoment(item: item, ply: ply)
                for (skill, missed) in Self.opportunities(at: moment, analyses: analyses, practice: practice) {
                    sources[skill, default: []].insert(item.id)
                    chances[skill, default: 0] += 1
                    if missed { misses[skill, default: 0] += 1 }
                }
            }
        }
        self.init(games: recent.count, misses: misses, chances: chances, distinctGames: sources.mapValues(\.count))
    }

    /// Use the same confirmed opportunities and corrections for theme rates and personal picks.
    static func opportunities(at moment: GameMoment, analyses: [String: GameAnalysis],
                              practice: Practice) -> [ExampleSkill: Bool] {
        let item = moment.item, ply = moment.ply
        guard let job = analyses[item.id], job.gameID == item.id, !job.disputed(ply),
              let assessment = job.results[ply]?.assessment else { return [:] }
        var missed = [ExampleSkill: Bool]()
        let grade = moment.grade(in: analyses)
        if let attack = assessment.material, attack.current, !attack.targets.isEmpty,
           let defense = assessment.defenseGrade(for: grade), !practice.contested(.material, at: moment.id) {
            missed[.defense] = defense == .miss
        }
        guard let grade, moment.position.legalMoves.count > 1 else { return missed }
        let rows = SkillReport.examples(item: item, ply: ply, analyses: analyses)
        for (skill, row) in rows where row.engineChoice || skill == .end {
            guard let theme = ExampleSkill(rawValue: skill.rawValue),
                  !practice.contested(.skill(skill), at: moment.id) else { continue }
            missed[theme] = grade == .miss
        }
        if assessment.winsHangingPiece(on: moment.position, previous: ply > 0 ? item.game.positions[ply - 1] : nil) {
            missed[.hanging] = grade == .miss
        }
        return missed
    }

    init(games: Int, misses: [ExampleSkill: Int], chances: [ExampleSkill: Int], distinctGames: [ExampleSkill: Int]) {
        self.games = games
        self.misses = misses
        self.chances = chances
        var rates = [ExampleSkill: Double]()
        for (skill, total) in chances {
            guard let missed = misses[skill], missed >= 3,
                  SkillSummary.supportsRate(resolved: total, distinctGames: distinctGames[skill] ?? 0) else { continue }
            rates[skill] = Double(missed) / Double(total)
        }
        self.rates = rates
        ranked = ExampleSkill.allCases.filter { rates[$0] != nil }
            .sorted { rates[$0, default: 0] > rates[$1, default: 0] }
    }

    static let generalReason = "Try a verified idea in a new position."

    public func reason(for skill: ExampleSkill) -> String? {
        guard ranked.contains(skill), let missed = misses[skill], let total = chances[skill] else { return nil }
        let opportunity = switch skill {
        case .defense: "chances to save an attacked piece"
        case .fork: "forks"
        case .pin: "pins"
        case .skewer: "skewers"
        case .mate: "chances to give mate"
        case .hanging: "chances to take a hanging piece"
        case .endgame: "endgame decisions"
        }
        return "Picked because you missed \(missed) of \(total) \(opportunity) in recent games."
    }

    public func select(from available: [ExampleSkill], ticket: Int? = nil) -> ExampleSkill? {
        guard !available.isEmpty else { return nil }
        let eligible = ranked.filter(available.contains)
        guard !eligible.isEmpty else {
            return ticket.map { available[$0 % available.count] } ?? available.randomElement()
        }
        let total = eligible.reduce(0.0) { $0 + rates[$1, default: 0] }
        var number = ticket.map { Double($0 % 10_000) * total / 10_000 } ?? Double.random(in: 0..<total)
        for skill in eligible {
            number -= rates[skill, default: 0]
            if number < 0 { return skill }
        }
        return eligible.last
    }
}
