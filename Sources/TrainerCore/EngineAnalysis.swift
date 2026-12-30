import Foundation

public struct Assessment: Sendable, Codable, Equatable {
    public let best: String
    public let bestLine: [String]
    public let playedLine: [String]
    public let verdict: String
    public let detail: String
    /// Agreement at both budgets. This is not an exact outcome or a personal win probability.
    public let stable: Bool
    public enum Grade: String, Codable, Sendable { case sound, miss }
    /// On a saved game move this is the historical verdict. Use GameAnalysis.grade(at:) to count mistakes.
    public internal(set) var grade: Grade? = nil
    public internal(set) var material: MaterialReview? = nil
    /// Supplemental opportunity evidence for completed-game review only.
    public internal(set) var attackPreview: MaterialReview? {
        get {
            if let preview = liveDeparture ?? witnessPreview ?? departurePreview { return preview }
            if let preview = focusedPreview ?? defensePreview ?? recapturePreview { return preview }
            return exchangePreview ?? revisedAttackPreview ?? legacyAttackPreview
        }
        set {
            legacyAttackPreview = newValue?.detector == 3 ? newValue : nil
            revisedAttackPreview = (4...5).contains(newValue?.detector ?? 0) ? newValue : nil
            exchangePreview = (6...7).contains(newValue?.detector ?? 0) ? newValue : nil
            recapturePreview = newValue?.detector == 8 ? newValue : nil
            defensePreview = newValue?.detector == 9 ? newValue : nil
            focusedPreview = newValue?.detector == 10 ? newValue : nil
            departurePreview = newValue?.detector == 11 ? newValue : nil
            witnessPreview = newValue?.detector == MaterialReview.previousVersion ? newValue : nil
            liveDeparture = newValue?.current == true ? newValue : nil
        }
    }

    // Older readers reject unfamiliar detector versions in their original fields.
    // Store new proofs separately so older builds can still open the baseline analysis.
    var legacyAttackPreview: MaterialReview?
    var revisedAttackPreview: MaterialReview?
    var exchangePreview: MaterialReview?
    var recapturePreview: MaterialReview?
    var defensePreview: MaterialReview?
    var focusedPreview: MaterialReview?
    var departurePreview: MaterialReview?
    var witnessPreview: MaterialReview?
    var liveDeparture: MaterialReview?
    enum CodingKeys: String, CodingKey {
        case best, bestLine, playedLine, verdict, detail, stable, grade, material
        case legacyAttackPreview = "attackPreview"
        case revisedAttackPreview, exchangePreview, recapturePreview, defensePreview, focusedPreview, departurePreview, witnessPreview, liveDeparture
        case mateOpportunity, witness, tacticalTrace, searchProfile, replyLine
        case comparisonBudgets, scores, comparison, exactReview, firstMove, reviewEvidence, puzzleFeedback, puzzleEngine
    }
    /// Only from unrestricted root discovery, before the played move is scored.
    public internal(set) var mateOpportunity: [String]? = nil
    // The earlier search of a submitted move can support a reply without
    // establishing independent discovery of the best move at the puzzle root.
    var replyLine: [String]? = nil
    /// Agreed unrestricted candidate and the earlier matched-budget evidence.
    /// Older analyses have no witness and cannot generate a personal puzzle.
    public internal(set) var witness: SearchWitness?
    public internal(set) var tacticalTrace: [String]? = nil
    public internal(set) var searchProfile: AnalysisProfile? = nil
    public internal(set) var comparisonBudgets: [Int]? = nil
    public internal(set) var scores: MatchedScores? = nil
    public internal(set) var comparison: MoveComparison? = nil
    public internal(set) var exactReview: Bool? = nil
    var firstMove: Soundness? = nil
    var reviewEvidence: ReviewEvidence? = nil
    public internal(set) var puzzleFeedback: PuzzleFeedback? = nil
    public internal(set) var puzzleEngine: String? = nil
}

public struct SearchWitness: Sendable, Codable, Equatable {
    let discovery: String
    let best: [String]
    let played: [String]

    func valid(move: Move, best root: String, legal: ([String]) -> Bool) -> Bool {
        discovery == root && best.first == root && played.first == move.uci &&
        legal(best) && (played == best || legal(played))
    }
}

public enum EngineAnalysis {
    typealias Failure = EngineProbe.Failure

    /// The caller validates the completed game, replays the prefix and checks move legality.
    /// Keeping the root position fixed means every score is from the player's perspective.
    public static func check(executable: URL, initialFEN: String, prefix: [String], move: String,
                             refresh: Bool = false, puzzleSolution: String? = nil) async throws -> Assessment {
        try await grade(executable: executable, initialFEN: initialFEN, prefix: prefix, move: move,
                        refresh: refresh, puzzleSolution: puzzleSolution, worker: EngineWorker())
    }

    static func grade(executable: URL, initialFEN: String, prefix: [String], move: String,
                      refresh: Bool = false, puzzleSolution: String? = nil, worker: EngineWorker,
                      cache: Cache = .shared, puzzleWorker: EngineWorker? = nil) async throws -> Assessment {
        let key = try request(executable, initialFEN, prefix, move, puzzleSolution: puzzleSolution)
        if !refresh, let result = await cache.lookup(key), puzzleSolution == nil || result.stable {
            try Task.checkCancellation()
            return result
        }
        let result: Assessment
        if let solution = puzzleSolution {
            let line = try LabLine(initialFEN: initialFEN, prefix: prefix)
            guard line.ended == nil, line.board.parse(solution)?.uci == solution,
                  line.board.parse(move)?.uci == move else { throw Failure.invalidRequest }
            let puzzle = PuzzleSearch(key: key, board: line.board, cache: cache, refresh: refresh,
                                      worker: worker, helper: puzzleWorker)
            let first = try await puzzle.pass()
            if first.assessment.stable {
                result = first.assessment
            } else {
                try Task.checkCancellation()
                result = try await puzzle.pass(continuing: first.last).assessment
            }
        } else {
            result = try await search(key, worker: worker, training: true).assessment
        }
        try Task.checkCancellation()
        await cache.store(result, for: key)
        return result
    }

    /// Prefix-only production detector. The audit and the game reviewer use
    /// this same entry point before either can score the recorded answer.
    static func detectMaterial(executable: URL, initialFEN: String, prefix: [String], probe: MaterialProbe,
                               tactics: TacticalLine, profile: AnalysisProfile, worker: EngineWorker,
                               attackCheck: AttackCheck = .automatic, diagnoseDefense: Bool = false,
                               revision: Int = MaterialReview.version, cache: ReviewSearchCache? = nil,
                               verify: @Sendable () async throws -> Void) async throws ->
        (baseline: MaterialReview, trials: [String: MaterialSearch], preview: MaterialReview?, extraTrials: Int, defenseChecks: Int) {
        var trials = [String: MaterialSearch]()
        var frozen = probe.confirm(nil)
        // A quiet move may fail for an unrelated reason. Try one different
        // piece before abstaining. Neither choice has access to the answer.
        for move in [probe.neglect, probe.alternate].compactMap({ $0 }) {
            try Task.checkCancellation()
            if !trials.isEmpty { try await verify() }
            let trial = try await search(request(executable, initialFEN, prefix, move.uci), worker: worker,
                                         tactics: tactics, profile: profile, materialDefenses: attackCheck != .baseline, cache: cache)
            trials[move.uci] = trial
            frozen = probe.confirm(trial, alternateTrial: move == probe.alternate)
            if frozen.example != nil { break }
        }
        try Task.checkCancellation()
        guard attackCheck != .baseline else { return (frozen, trials, nil, 0, 0) }
        var extraTrials = 0
        var defenseChecks = 0
        let candidate = probe.forPreview(revision: revision)
        let preview = try await candidate.preview(initialFEN: initialFEN, prefix: prefix, baseline: frozen,
            trials: trials, allowRetry: attackCheck == .recheck, forceCapture: { defense, capture in
                // This child position tests a single surviving capture. Never
                // pass a search from it back to the player's grader.
                guard diagnoseDefense || revision >= 15, defenseChecks == 0, probe.board.legalMoves.contains(defense) else { return nil }
                let child = probe.board.playing(defense)
                guard !child.needsTables, child.legalMoves.contains(capture), child.captures(capture) else { return nil }
                try await verify()
                defenseChecks += 1
                let key = try request(executable, initialFEN, prefix + [defense.uci], capture.uci)
                let check = try await search(key, worker: worker, profile: profile)
                try await verify()
                let lines = [check.earlierPlayed, check.assessment.playedLine, check.earlierBest, check.assessment.bestLine]
                guard lines.allSatisfy({ !$0.isEmpty && child.replay($0) != nil }),
                      check.earlierPlayed.first == capture.uci, check.assessment.playedLine.first == capture.uci
                else { throw Failure.invalidResponse }
                return check
            }, alternativeDefense: { quiet, trial in
                guard let pair = trial.defenseReference,
                      let budgets = trial.assessment.comparisonBudgets, budgets.count == 2,
                      pair.first.played.root == quiet.uci, pair.last.played.root == quiet.uci else { return nil }
                let options = candidate.defenseCandidates(excluding: [quiet.uci, pair.first.best.root, pair.last.best.root])
                guard !options.isEmpty else { return nil }
                try await verify()
                defenseChecks += 1
                let key = try request(executable, initialFEN, prefix, quiet.uci)
                let alternate = try await worker.run(key, timeout: .seconds(90), profile: profile) { session in
                    let choice = try await session.search(key.position, nodes: budgets[0], among: options)
                    guard options.contains(choice.root), probe.board.replay(choice.moves) != nil else { throw Failure.invalidResponse }
                    let early = try await session.search(key.position, nodes: budgets[0], only: choice.root)
                    let late = try await session.search(key.position, nodes: budgets[1], only: choice.root)
                    guard probe.board.replay(early.moves) != nil, probe.board.replay(late.moves) != nil else {
                        throw Failure.invalidResponse
                    }
                    return MaterialDefense(candidate: early, late: late, first: pair.first, last: pair.last)
                }
                try await verify()
                return alternate?.trial
            }) { move, deeper in
            try await verify()
            extraTrials += 1
            return try await search(request(executable, initialFEN, prefix, move.uci),
                                    worker: worker, deeper: deeper, tactics: tactics, profile: profile, materialDefenses: true, cache: cache)
        }
        try Task.checkCancellation()
        return (frozen, trials, preview, extraTrials, defenseChecks)
    }

    /// Only completed game review requests a material screen. It never shares a cached
    /// assessment with a practice move, which might disclose the game's answer.
    static func review(executable: URL, decision: Decision, profile: AnalysisProfile = .init(.standard),
                       attackCheck: AttackCheck = .automatic, cache: ReviewSearchCache? = nil,
                       worker: EngineWorker = EngineWorker(), verify: @Sendable () async throws -> Void) async throws -> Assessment {
        let probe = MaterialProbe(position: decision.position, previous: decision.previous)
        let tactics = TacticalLine(root: decision.position, previous: decision.previous, previousMove: decision.previousMove)
        let (frozen, trials, preview, extraTrials, _) = try await detectMaterial(executable: executable, initialFEN: decision.initialFEN,
            prefix: decision.prefix, probe: probe, tactics: tactics, profile: profile, worker: worker,
            attackCheck: attackCheck, cache: cache, verify: verify)
        let actual = decision.example.uci
        var played: MaterialSearch
        if let trial = trials[actual], trial.assessment.grade == .miss {
            played = trial
        } else {
            if !trials.isEmpty || extraTrials > 0 { try await verify() }
            played = try await search(request(executable, decision.initialFEN, decision.prefix, actual), worker: worker,
                                      review: decision.position, tactics: tactics, profile: profile, cache: cache)
        }
        // Only spend the extra search on a confirmed defense or an unstable
        // solution to a consequential miss. Never promote an unclear grade.
        if (frozen.example != nil && !played.assessment.stable) ||
            (played.assessment.grade == .miss && !played.agreesOnChoice) {
            try Task.checkCancellation()
            try await verify()
            played = try await search(request(executable, decision.initialFEN, decision.prefix, actual), worker: worker,
                                      deeper: true, review: decision.position, tactics: tactics, profile: profile, cache: cache)
        }
        var result = played.assessment
        result.tacticalTrace = played.tacticalTrace.isEmpty ? nil : played.tacticalTrace
        if let preview {
            result.material = probe.forPreview.scoreAttack(preview, played: played, decision: decision)
            // A departure creates a loss. It cannot prove an existing threat.
            if preview.abandonedDefense != nil { result.attackPreview = preview }
        } else {
            result.material = probe.score(frozen, played: played)
        }
        if let witness = reviewWitness(played) {
            guard witness.valid(move: decision.example, best: result.best, legal: decision.position.hasLegalLine) else {
                throw Failure.invalidResponse
            }
            result.witness = witness
        }
        if let line = played.matingLine, decision.position.isMatingLine(line) {
            result.mateOpportunity = line
        }
        if let comparison = result.comparison, !comparison.valid(for: result, at: decision.position) {
            throw Failure.invalidResponse
        }
        return result
    }

    static func reviewReply(executable: URL, game: Game, at ply: Int, worker: EngineWorker,
                            cache: ReviewSearchCache? = nil) async throws -> Assessment {
        let board = game.positions[ply]
        let move = game.moves[ply]
        let key = try request(executable, game.positions[0].fen, game.moves.prefix(ply).map(\.uci), move.uci)
        let checked = try await search(key, worker: worker, review: board, cache: cache)
        var result = checked.assessment
        result.witness = reviewWitness(checked)
        guard Decision.validate(result, on: board, for: move) else { throw Failure.invalidResponse }
        return result
    }

    private static func reviewWitness(_ search: MaterialSearch) -> SearchWitness? {
        let result = search.assessment
        guard let root = search.independentRoot, search.agreesOnChoice,
              (result.stable && result.grade != nil) || result.trainingGrade == .miss else { return nil }
        return SearchWitness(discovery: root, best: search.earlierBest, played: search.earlierPlayed)
    }

    /// Read-only analysis. A free board can show progress from the same bounded
    /// search. Each update must be a complete, legally replayed MultiPV iteration.
    typealias ExplorationUpdate = @MainActor @Sendable ([CandidateLine]) throws -> Void

    static func explore(executable: URL, line: LabLine, profile: AnalysisProfile,
                        worker: EngineWorker = EngineWorker(), updates: ExplorationUpdate? = nil) async throws -> [CandidateLine] {
        guard profile.valid else { throw Failure.invalidRequest }
        let legal = line.board.legalMoves
        guard line.ended == nil, let first = legal.first else { return [] }
        let key = try request(executable, line.boards[0].fen, line.moves.map(\.uci), first.uci)
        let count = min(legal.count, profile.lines)
        return try await worker.run(key, timeout: .seconds(60), profile: profile, lines: count) { session in
            try await candidates(session, key: key, history: line, legal: legal, count: count,
                                 nodes: profile.preset.nodes, updates: updates)
        }
    }

    private static func candidates(_ session: UCISession, key: CacheKey, history: LabLine, legal: [Move],
                                   count: Int, nodes: Int, updates: ExplorationUpdate?) async throws -> [CandidateLine] {
        try await session.send("ucinewgame")
        try await session.ready()
        try await session.startSearch("\(key.position)\ngo nodes \(nodes)")
        var batch = [Int: SearchLine]()
        var depth = 0
        var complete = [SearchLine]()
        var completeDepth = 0
        var nextUpdate = ContinuousClock.now
        while true {
            let message = try await session.line()
            if message.hasPrefix("bestmove ") {
                session.finishSearch()
                guard let best = message.split(separator: " ").dropFirst().first,
                      legal.contains(where: { $0.uci == best }), complete.count == count else { throw Failure.invalidResponse }
                break
            }
            guard let line = SearchLine(message) else { continue }
            let parts = message.split(separator: " ")
            guard let next = Int(parts[2]), next >= depth else { continue }
            var rank = 1
            if let i = parts.firstIndex(of: "multipv") {
                guard i + 1 < parts.count, let value = Int(parts[i + 1]),
                      (1...count).contains(value) else { throw Failure.invalidResponse }
                rank = value
            }
            if next > depth || rank == 1 { batch.removeAll(); depth = next }
            batch[rank] = line
            if batch.count == count, Set(batch.values.map(\.root)).count == count {
                complete = (1...count).compactMap { batch[$0] }
                completeDepth = depth
                if let updates, ContinuousClock.now >= nextUpdate {
                    let rows = try validatedCandidates(complete, depth: depth, history: history)
                    try await updates(rows)
                    nextUpdate = .now + .milliseconds(100)
                }
            }
        }
        return try validatedCandidates(complete, depth: completeDepth, history: history)
    }

    private static func validatedCandidates(_ lines: [SearchLine], depth: Int, history: LabLine) throws -> [CandidateLine] {
        try lines.map { candidate in
            try Task.checkCancellation()
            guard candidate.moves.count <= 256, let replay = history.board.replay(candidate.moves) else {
                throw Failure.invalidResponse
            }
            guard let score = ReviewEvaluation(candidate).forWhite(mover: history.board.turn) else {
                throw Failure.invalidResponse
            }
            var line = history
            var length = 0
            for step in replay {
                if line.ended != nil { break }
                line.append(step.move)
                length += 1
            }
            return CandidateLine(depth: depth, moves: Array(candidate.moves.prefix(length)),
                                 san: replay.prefix(length).map(\.san), evaluation: score)
        }
    }

    // Only the dedicated opponent worker receives a reduced skill setting.
    // Use the actual bestmove here. At lower strength the PV need not start with it.
    static func practiceReply(_ executable: URL, line: LabLine, level: Int, worker: EngineWorker) async throws -> Move {
        guard let first = line.board.legalMoves.first, (0...19).contains(level) else { throw Failure.invalidRequest }
        let key = try request(executable, line.boards[0].fen, line.moves.map(\.uci), first.uci)
        return try await worker.run(key, timeout: .seconds(15), profile: .init(.quick)) { session in
            guard session.options.contains("Skill Level") else { throw Failure.invalidResponse }
            try await session.send("setoption name Skill Level value \(level)")
            try await session.send("ucinewgame")
            try await session.ready()
            try await session.startSearch("\(key.position)\ngo nodes 40000")
            while true {
                let response = try await session.line()
                if response.hasPrefix("bestmove ") {
                    session.finishSearch()
                    guard let uci = response.split(separator: " ").dropFirst().first,
                          let move = line.board.legalMoves.first(where: { $0.uci == uci }) else {
                        throw Failure.invalidResponse
                    }
                    return move
                }
            }
        }
    }

    static func request(_ executable: URL, _ initialFEN: String, _ prefix: [String], _ move: String,
                                puzzleSolution: String? = nil) throws -> CacheKey {
        try Task.checkCancellation()
        guard initialFEN.utf8.count < 160,
              initialFEN.split(separator: " ").count == 6,
              initialFEN.utf8.allSatisfy({ "prnbqkPRNBQK/0123456789 wabcdefgh-".utf8.contains($0) }),
              prefix.count <= 20_000, prefix.allSatisfy(validMove), validMove(move),
              puzzleSolution.map(validMove) ?? true
        else { throw Failure.invalidRequest }

        let position = "position fen \(initialFEN)" + (prefix.isEmpty ? "" : " moves " + prefix.joined(separator: " "))
        return try CacheKey(executable: executable, position: position, move: move, puzzleSolution: puzzleSolution)
    }

    static func puzzleLines(_ key: CacheKey, on board: Position, budgets: [Int],
                            worker: EngineWorker) async throws -> [SearchLine] {
        try await worker.run(key, timeout: .seconds(30), profile: .init(.standard)) { session in
            try await session.puzzleLines(key, on: board, budgets: budgets)
        }
    }

    /// Each search still gets a cleared, single-threaded engine. Split by move
    /// when both roots need work, or by budget when the reference is ready.
    private struct PuzzleSearch: Sendable {
        let key: CacheKey
        let board: Position
        let cache: Cache
        let refresh: Bool
        let worker: EngineWorker
        let helper: EngineWorker?

        // Keep both roots, even when the submitted move beats the reference.
        struct Pair: Sendable {
            let played: SearchLine
            let solution: SearchLine

            var comparison: Comparison {
                Comparison(best: solution.preferred(to: played) ? solution : played,
                           played: played, practiceTolerance: true)
            }
        }

        func pass(continuing previous: Pair? = nil) async throws -> (assessment: Assessment, last: Pair) {
            let profile = AnalysisProfile(.standard)
            let nodes = profile.preset.nodes
            let budgets = previous == nil ? [nodes, 3 * nodes] : [3 * nodes, 6 * nodes]
            let cached = refresh ? nil : await cache.solution(for: key, budgets: budgets)
            // The second pass starts at the exact budget we just validated.
            // Carry it within this attempt only, including on a forced refresh.
            let needed = previous == nil ? budgets : [budgets[1]]
            let reference = key.solutionKey
            let (played, solution) = try await worker.run(key, timeout: .seconds(30), profile: profile) { session in
                if let helper, let cached, previous == nil {
                    async let early = puzzleLines(key, on: board, budgets: [budgets[0]], worker: helper)
                    let late = try await session.puzzleLines(key, on: board, budgets: [budgets[1]])
                    return (try await early + late, cached)
                }
                if let helper, cached == nil, reference != key {
                    async let pair = puzzleLines(reference, on: board, budgets: needed, worker: helper)
                    let moves = try await session.puzzleLines(key, on: board, budgets: needed)
                    return (moves, try await pair)
                }
                let moves = try await session.puzzleLines(key, on: board, budgets: needed)
                if reference == key { return (moves, moves) }
                if let cached { return (moves, cached) }
                return (moves, try await session.puzzleLines(reference, on: board, budgets: needed))
            }
            try Task.checkCancellation()
            guard let move = played.last, let saved = solution.last else { throw Failure.invalidResponse }
            let first = previous ?? Pair(played: played[0], solution: solution[0])
            let last = Pair(played: move, solution: saved)
            if cached == nil {
                await cache.storeSolution([first.solution, last.solution], for: key, budgets: budgets)
            }
            let early = first.comparison
            var result = assessed(early, last.comparison, training: true, profile: profile, budgets: budgets)
            result.retainReply(from: early)
            return (result, last)
        }
    }

    private static func assessed(_ first: Comparison, _ last: Comparison, training: Bool,
                                 profile: AnalysisProfile, budgets: [Int]) -> Assessment {
        var assessment = last.assessment(earlier: first, training: training)
        assessment.searchProfile = profile
        assessment.comparisonBudgets = budgets
        if assessment.grade == .miss {
            let gap = min(first.best.expected - first.played.expected, last.best.expected - last.played.expected)
            if gap > 0 {
                assessment.comparison = MoveComparison(gap: gap, floor: min(first.played.expected, last.played.expected),
                                                       otherLine: [], sacrifice: false)
            }
        }
        return assessment
    }

    private static func search(_ key: CacheKey, worker: EngineWorker, deeper: Bool = false, training: Bool = false,
                               review board: Position? = nil, tactics: TacticalLine? = nil,
                               profile: AnalysisProfile = .init(.standard), materialDefenses: Bool = false,
                               cache: ReviewSearchCache? = nil) async throws -> MaterialSearch {
        let nodes = profile.preset.nodes
        return try await worker.run(key, timeout: .seconds(nodes > 200_000 ? 180 : 30), profile: profile) { session in
            let query = ReviewSearch(session: session, position: key.position, board: board ?? tactics?.root,
                                      profile: profile, cache: cache)
            return try await compare(query, key: key, profile: profile, deeper: deeper, training: training,
                                     board: board, tactics: tactics, materialDefenses: materialDefenses)
        }
    }

    private static func compare(_ query: ReviewSearch, key: CacheKey, profile: AnalysisProfile, deeper: Bool,
                                training: Bool, board: Position?, tactics: TacticalLine?, materialDefenses: Bool) async throws -> MaterialSearch {
        let move = key.move
        let nodes = profile.preset.nodes

        // Broad candidate discovery. Never compare the unrestricted score with a restricted score.
        var discoveries = [SearchLine]()
        var candidates = [move]
        for budget in (deeper ? [nodes, 3 * nodes] : [nodes / 10, nodes]) {
            let candidate = try await query.search(nodes: budget)
            discoveries.append(candidate)
            if !candidates.contains(candidate.root) { candidates.append(candidate.root) }
        }

        // Freeze concrete opportunities before any restricted search scores the answer.
        var trace = [String]()
        if let tactics, discoveries.count == 2 {
            let common = TacticalLine.agreed(discoveries[0].moves, discoveries[1].moves)
            if !tactics.facts(common).isEmpty { trace = common }
        }
        // Every candidate gets identical budgets with cleared search state, including unlisted moves.
        var comparisons = [Comparison]()
        var defenseLines = [String: [SearchLine]]()
        let budgets = deeper ? [3 * nodes, 6 * nodes] : [nodes, 3 * nodes]
        for budget in budgets {
            let played = try await query.search(nodes: budget, only: move)
            var best = played
            for candidate in candidates.dropFirst() {
                let alternative = try await query.search(nodes: budget, only: candidate)
                if materialDefenses { defenseLines[candidate, default: []].append(alternative) }
                if alternative.preferred(to: best) { best = alternative }
            }
            comparisons.append(Comparison(best: best, played: played, practiceTolerance: false))
        }

        let first = comparisons[0], last = comparisons[1]
        var assessment = assessed(first, last, training: training, profile: profile, budgets: budgets)
        assessment.scores = MatchedScores(earlyBest: first.best.expected, earlyPlayed: first.played.expected,
            best: last.best.expected, played: last.played.expected,
            agreed: first.best.root == last.best.root && first.best.agrees(with: last.best)
                && first.played.agrees(with: last.played) && first.outcome == last.outcome)
        assessment.reviewEvidence = ReviewEvidence(early: ReviewStanding(first), late: ReviewStanding(last),
                                                   playedWasBest: first.best.root == move && last.best.root == move)
        if board != nil, assessment.grade == nil, first.best.root == last.best.root,
           first.best.agrees(with: last.best), first.played.agrees(with: last.played),
           comparisons.allSatisfy({ $0.smallLoss }) {
            assessment.comparison = MoveComparison(gap: min(first.best.expected - first.played.expected,
                                                            last.best.expected - last.played.expected),
                                                   floor: min(first.played.expected, last.played.expected),
                                                   otherLine: [], sacrifice: false)
        } else if let board, assessment.grade == .sound, discoveries.count == 2,
                  discoveries.allSatisfy({ $0.root == move }), comparisons.allSatisfy({ $0.best.root == move }) {
            assessment.comparison = try await compareNext(query, board: board,
                                                         played: comparisons.map(\.played), budgets: budgets)
        }
        try Task.checkCancellation()
        return MaterialSearch(assessment: assessment, earlierBest: first.best.moves,
                              earlierPlayed: first.played.moves,
                              decisiveLoss: assessment.stable && last.outcome == .loss,
                              sound: assessment.stable && last.outcome == .close,
                              matingLine: discoveries.allSatisfy { ($0.mate ?? 0) > 0 && $0.root == discoveries.first?.root }
                                  ? discoveries.last?.moves : nil,
                              independentRoot: discoveries.last?.root, tacticalTrace: trace,
                              materialOnlyLoss: materialDefenses && last.supportsMaterialLoss(earlier: first),
                              materialPreference: materialDefenses && last.prefersMaterialDefense(earlier: first),
                              adverseMate: first.played.mate != nil || last.played.mate != nil,
                              bestHasMate: first.best.mate != nil || last.best.mate != nil,
                              pairedDefenses: [last.best.root, first.best.root].compactMap { root in
                                  guard first.best.root != last.best.root, let pair = defenseLines[root], pair.count == 2 else { return nil }
                                  return MaterialDefense(early: pair[0], late: pair[1], first: first, last: last)
                              }, defenseReference: materialDefenses ? (first, last) : nil)
    }

    /// Search the entire remaining legal set. If the two searches select
    /// different alternatives, the played move has to beat both at both budgets.
    static func compareNext(_ query: ReviewSearch, board: Position,
                                    played: [SearchLine], budgets: [Int], puzzle: Bool = false) async throws -> MoveComparison? {
        let others = board.legalMoves.map(\.uci).filter { $0 != played[0].root }
        let eligible = played.allSatisfy { $0.expected >= 900 }
        let mayBeGreat = !puzzle && played.map(ReviewEvaluation.init).allSatisfy { $0.chance > 25 && $0.chance < 97 }
        guard !others.isEmpty, eligible || mayBeGreat else { return nil }
        var runners = [others[0]]
        if others.count > 1 {
            let short = try await query.search(nodes: 50_000, among: others)
            let long = try await query.search(nodes: 200_000, among: others)
            guard others.contains(short.root), others.contains(long.root),
                  board.replay(short.moves) != nil, board.replay(long.moves) != nil else { return nil }
            runners = short.root == long.root ? [long.root] : [long.root, short.root]
        }
        var gap = 2001
        var edge: Double = 100
        var line = [String]()
        for runner in runners {
            try Task.checkCancellation()
            let first = try await query.search(nodes: budgets[0], only: runner)
            let last = try await query.search(nodes: budgets[1], only: runner)
            guard first.agrees(with: last), !puzzle || ((first.mate ?? 0) <= 0 && (last.mate ?? 0) <= 0),
                  board.replay(first.moves) != nil, board.replay(last.moves) != nil
            else { return nil }
            let lead = min(played[0].expected - first.expected, played[1].expected - last.expected)
            let firstEdge = ReviewEvaluation(played[0]).chance - ReviewEvaluation(first).chance
            let lastEdge = ReviewEvaluation(played[1]).chance - ReviewEvaluation(last).chance
            edge = min(edge, firstEdge, lastEdge)
            guard (eligible && lead >= 120) || (mayBeGreat && edge >= 15) else { return nil }
            if lead < gap { gap = lead; line = last.moves }
        }
        guard (eligible && gap >= 120) || (mayBeGreat && edge >= 15) else { return nil }
        return MoveComparison(gap: max(0, gap), floor: min(played[0].expected, played[1].expected),
                              otherLine: line, sacrifice: played.allSatisfy { board.showsSacrifice($0.moves) },
                              reviewEdge: !puzzle && edge >= 0 ? edge : nil)
    }

    static func validMove(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 4 || (bytes.count == 5 && "qrbn".utf8.contains(bytes[4])) else { return false }
        return (97...104).contains(bytes[0]) && (49...56).contains(bytes[1])
            && (97...104).contains(bytes[2]) && (49...56).contains(bytes[3])
            && !(bytes[0] == bytes[2] && bytes[1] == bytes[3])
    }

    // The executable, full history and requested alternative all matter.
    struct CacheKey: Hashable, Encodable, Sendable {
        let executable: URL
        let position: String
        private(set) var move: String
        let puzzleSolution: String?
        let modified: Date?
        let size: Int?
        let inode: UInt64?

        var solutionKey: Self {
            var key = self
            if let puzzleSolution { key.move = puzzleSolution }
            return key
        }

        init(executable: URL, position: String, move: String, puzzleSolution: String?) throws {
            guard executable.isFileURL else { throw Failure.invalidFile }
            self.executable = executable.resolvingSymlinksInPath()
            self.position = position
            self.move = move
            self.puzzleSolution = puzzleSolution
            let info = try FileManager.default.attributesOfItem(atPath: self.executable.path)
            modified = info[.modificationDate] as? Date
            size = info[.size] as? Int
            inode = info[.systemFileNumber] as? UInt64
        }
    }

    actor Cache {
        static let shared = Cache()
        var entries: [(CacheKey, Assessment)] = []

        // A different submission still needs both of its own searches. Retain
        // only a completed, legally replayed pair for the exact reference root.
        private var solutions: [(key: CacheKey, budgets: [Int], lines: [SearchLine])] = []

        func solution(for key: CacheKey, budgets: [Int]) -> [SearchLine]? {
            let reference = key.solutionKey
            return solutions.last { $0.key == reference && $0.budgets == budgets }?.lines
        }

        func storeSolution(_ lines: [SearchLine], for key: CacheKey, budgets: [Int]) {
            guard !Task.isCancelled, lines.count == 2, lines.allSatisfy({ $0.root == key.puzzleSolution }) else { return }
            let reference = key.solutionKey
            solutions.removeAll { $0.key == reference && $0.budgets == budgets }
            if solutions.count == 32 { solutions.removeFirst() }
            solutions.append((reference, budgets, lines))
        }

        func lookup(_ key: CacheKey) -> Assessment? {
            entries.last(where: { $0.0 == key })?.1
        }

        func store(_ result: Assessment, for key: CacheKey) {
            entries.removeAll { $0.0 == key }
            if entries.count == 32 { entries.removeFirst() }
            entries.append((key, result))
        }
    }
}

/// Owned by a single connected LocalEngine. Serialize across suspension points,
/// including interrupted searches. Only the engine process survives between jobs.
actor EngineWorker {
    private let quality: QualityOfService
    private let batch: BatchWorker?
    init(quality: QualityOfService = .userInitiated, batch: BatchWorker? = nil) {
        self.quality = quality
        self.batch = batch
    }

    private var idle: UCISession?
    private var identity: EngineAnalysis.CacheKey?
    private var settings: AnalysisProfile?
    private var busy = false
    private var waiting = [CheckedContinuation<Void, Never>]()

    func run<T: Sendable>(_ key: EngineAnalysis.CacheKey, timeout: Duration,
                                      profile: AnalysisProfile, lines: Int = 1,
                                      operation: @Sendable (UCISession) async throws -> T) async throws -> T {
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        // The executable may have been replaced while this request waited.
        let current = try EngineAnalysis.CacheKey(executable: key.executable, position: key.position, move: key.move,
                                                   puzzleSolution: key.puzzleSolution)
        guard current == key else { throw EngineProbe.Failure.invalidFile }
        if batch != nil {
            guard key.puzzleSolution == nil, lines == 1, profile.threads == 1, profile.lines == 1 else {
                throw EngineProbe.Failure.invalidRequest
            }
        }
        let session: UCISession
        if let previous = identity, let existing = idle, existing.running,
           previous.executable == key.executable, previous.inode == key.inode,
           previous.modified == key.modified, previous.size == key.size {
            idle = nil
            session = existing
            session.begin(timeout: timeout)
        } else {
            idle?.close()
            idle = nil
            if let batch {
                session = try await batch.connect(timeout: timeout, quality: quality)
            } else {
                session = try UCISession(executable: key.executable, timeout: timeout, quality: quality)
                _ = try await session.identify()
            }
            identity = key
            settings = nil
        }
        do {
            var desired = profile
            desired.lines = lines
            if settings != desired {
                try await session.configure(profile, lines: lines)
                settings = desired
            }
            let result = try await operation(session)
            try Task.checkCancellation()
            idle = session
            return result
        } catch {
            if error is CancellationError, await session.recoverCancellation() {
                idle = session
            } else {
                session.close()
            }
            throw error
        }
    }
}

extension UCISession {
    func configure(_ profile: AnalysisProfile, lines: Int = 1) async throws {
        guard profile.valid else { throw Failure.invalidRequest }
        if batch != nil {
            guard lines == 1, profile.threads == 1 else { throw Failure.invalidRequest }
            batchMemory = profile.memory
            return
        }
        guard options.contains("UCI_ShowWDL") else { throw Failure.invalidResponse }
        try await send("setoption name UCI_ShowWDL value true")
        for (name, value, baseline) in [("Threads", profile.threads, 1), ("Hash", profile.memory, 16), ("MultiPV", lines, 1)] {
            if options.contains(name) {
                try await send("setoption name \(name) value \(value)")
            } else if value != baseline { throw Failure.invalidResponse }
        }
    }

    func puzzleLines(_ key: EngineAnalysis.CacheKey, on board: Position, budgets: [Int]) async throws -> [SearchLine] {
        var lines = [SearchLine]()
        for budget in budgets {
            try Task.checkCancellation()
            lines.append(try await search(key.position, nodes: budget, only: key.move).checked(in: board))
        }
        return lines
    }

    func search(_ position: String, nodes: Int, only move: String? = nil, among moves: [String] = []) async throws -> SearchLine {
        let allowed = move.map { [$0] } ?? moves
        let request: BatchPosition?
        if let batch {
            guard let validate = BatchWorker.validateTicket else { throw Failure.invalidRequest }
            try await validate()
            let root = try BatchPosition(position)
            try await startSearch(root.request(for: batch, nodes: nodes, hashMB: batchMemory, allowed: allowed))
            request = root
        } else {
            request = nil
            try await send("ucinewgame")
            try await ready()
            let restriction = allowed.isEmpty ? "" : " searchmoves " + allowed.joined(separator: " ")
            try await startSearch("\(position)\ngo nodes \(nodes)\(restriction)")
        }
        var latest: SearchLine?
        while true {
            let message = try await line()
            if message.hasPrefix("bestmove ") {
                finishSearch()
                let root = message.split(separator: " ").dropFirst().first
                guard let latest, move == nil || move == latest.root else { throw Failure.invalidResponse }
                // A node cutoff can return a new bound-only root. Use the last complete search
                // iteration for discovery, and require exact root agreement when validating.
                guard let root, EngineAnalysis.validMove(String(root)), move == nil || root == latest.root
                else { throw Failure.invalidResponse }
                try request?.validate(latest, bestMove: String(root), allowed: allowed)
                return latest
            }
            if let parsed = SearchLine(message) { latest = parsed }
        }
    }
}

/// Stockfish can publish a final truncated PV with a bound at the node limit.
/// Use only complete, exact-score UCI records with a valid WDL triple.
struct SearchLine: Codable, Sendable, Equatable {
    let wins, draws, losses: Int
    let moves: [String]
    let centipawns: Int?
    let mate: Int?
    // WDL sums to 1,000. Use half-point units to compare the 3% and 10% boundaries exactly.
    let expected: Int
    var root: String { moves[0] }

    init?(_ message: String) {
        guard message.hasPrefix("info depth ") else { return nil }
        let parts = message.split(separator: " ")
        guard parts.count > 2, let depth = Int(parts[2]), depth > 0,
              !parts.contains("upperbound"), !parts.contains("lowerbound"),
              let score = parts.firstIndex(of: "score"), score + 2 < parts.count,
              let value = Int(parts[score + 2]), (-100_000...100_000).contains(value),
              let wdl = parts.firstIndex(of: "wdl"), wdl + 3 < parts.count,
              let wins = Int(parts[wdl + 1]), let draws = Int(parts[wdl + 2]), let losses = Int(parts[wdl + 3]),
              [wins, draws, losses].allSatisfy({ (0...1000).contains($0) }), wins + draws + losses == 1000,
              let pv = parts.firstIndex(of: "pv"), pv + 1 < parts.count
        else { return nil }
        switch parts[score + 1] {
        case "mate" where value != 0:
            mate = value
            centipawns = nil
        case "cp":
            centipawns = value
            mate = nil
        default: return nil
        }
        self.wins = wins
        self.draws = draws
        self.losses = losses
        expected = 2 * wins + draws
        moves = parts[(pv + 1)...].map(String.init)
        guard moves.allSatisfy(EngineAnalysis.validMove) else { return nil }
    }

    func preferred(to other: Self) -> Bool {
        if let mate, let theirs = other.mate {
            if mate.signum() != theirs.signum() { return mate > theirs }
            return mate < theirs
        }
        if let mate { return mate > 0 }
        if let theirs = other.mate { return theirs < 0 }
        if expected != other.expected { return expected > other.expected }
        return (centipawns ?? 0) > (other.centipawns ?? 0)
    }

    func agrees(with other: Self) -> Bool {
        mate?.signum() == other.mate?.signum() && abs(expected - other.expected) <= 300
    }
}

struct Comparison {
    let best: SearchLine
    let played: SearchLine
    let practiceTolerance: Bool

    enum Outcome {
        case allowsMate, findsMate, unclear, close, loss
    }

    var smallLoss: Bool {
        guard let top = best.centipawns, let actual = played.centipawns else { return false }
        return (61...200).contains(best.expected - played.expected) && (1..<100).contains(top - actual)
    }

    var outcome: Outcome {
        if let mate = played.mate {
            if mate > 0 { return .findsMate }
            return (best.mate ?? 0) < 0 ? .unclear : .allowsMate
        }
        let gap = best.expected - played.expected
        if gap > 200 { return .loss }
        if best.mate != nil { return .unclear }
        // At lopsided positions WDL rounds to 0 or 1 even after a material concession.
        if abs((best.centipawns ?? 0) - (played.centipawns ?? 0)) >= 100 { return .unclear }
        // Broader credit for an attempted solution or game review. Historical
        // grades and the initial screening of drills keep the 3% band.
        return practiceTolerance || gap <= 60 ? .close : .unclear
    }

    func decision(earlier: Self, training: Bool) -> Outcome {
        guard best.agrees(with: earlier.best), played.agrees(with: earlier.played) else { return .unclear }
        guard training, best.mate == nil, played.mate == nil else {
            return outcome == earlier.outcome ? outcome : .unclear
        }
        let pair = ReviewEvidence(early: ReviewStanding(earlier), late: ReviewStanding(self),
                                  playedWasBest: best.root == played.root && earlier.best.root == played.root)
        switch pair.centipawnGrade {
        case .sound: return .close
        case .miss: return .loss
        case nil: return .unclear
        }
    }

    func assessment(earlier: Self, training: Bool = false) -> Assessment {
        let decision = decision(earlier: earlier, training: training)
        let verdict: String
        let detail: String
        switch decision {
        case .findsMate:
            verdict = "Forced mate"
            detail = "Stockfish finds a forced mate for you after this move."
        case .allowsMate:
            verdict = "Mate threat"
            detail = "Your move allows a forced mate. Compare the alternative to see how the attack can be met."
        case .loss:
            verdict = "Better move available"
            detail = "Both checks found a stronger option. Compare your opponent’s replies in the two lines."
        case .close:
            verdict = practiceTolerance && best.root != played.root ? "Good alternative" : "Sound choice"
            detail = best.root == played.root
                ? "Both checks support this move. Follow the line to see the opponent’s response."
                : "Your move held up alongside the engine’s preferred move in both checks."
        case .unclear:
            verdict = "Worth reviewing"
            detail = "The searches do not support a clear grade. Explore the lines without counting this as a miss."
        }
        return Assessment(best: best.root, bestLine: best.moves, playedLine: played.moves,
                          verdict: verdict, detail: detail, stable: decision != .unclear,
                          grade: decision == .unclear ? nil : (decision == .loss || decision == .allowsMate ? .miss : .sound),
                          firstMove: .compare(earlier, self),
                          puzzleFeedback: puzzleFeedback(earlier: earlier, decision: decision))
    }
}
