import Foundation
import Testing
@testable import TrainerCore

struct MixedDecisionTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let spanish = "1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 1-0"

    func fixture(_ moves: String, side: BoardPerspective = .white) throws -> LibraryGame {
        let game = try #require(PGN.parse(Data(("[White \"Test\"]\n[Black \"Fixture\"]\n\n" + moves).utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: now)
    }

    @Test func mixedSampleUsesThePhaseBeforeTheMove() throws {
        let item = try fixture("1.e4 b5 2.d3 h5 3.g4 f5 4.e5 h4 5.g5 1-0")
        let selected = MixedSample.plies(item, manual: [.game(item.id, 6)])
        // The pawn push is the last opening decision. White next acts in the middlegame.
        #expect(selected.sorted() == [6, 8])
    }

    func line(_ moves: String = "", fen: String? = nil) throws -> LabLine {
        var result = try LabLine(start: fen.map { try Position(fen: $0) } ?? Position())
        for token in moves.split(separator: " ") {
            let next = try #require(result.board.parse(String(token)), "Illegal fixture move \(token)")
            result.append(next)
        }
        return result
    }

    /// Synthetic WDL values exercise the gates independently of Stockfish version.
    func trial(_ line: LabLine, _ moves: String, _ score: Int, early: Int? = nil, mate: Int? = nil) throws -> MixedTrial {
        let prefix = try self.line(moves, fen: line.board.fen).moves
        func result(_ score: Int) throws -> SearchLine {
            let value = mate.map { "mate \($0)" } ?? "cp \((score - 500) / 2)"
            let message = "info depth 15 score \(value) wdl \(score) 0 \(1000-score) pv " + prefix.map(\.uci).joined(separator: " ")
            return try #require(SearchLine(message))
        }
        return try MixedTrial(move: #require(prefix.first), early: result(early ?? score), late: result(score))
    }

    func quiet(_ line: LabLine) throws -> [MixedTrial] {
        try [trial(line, "Bc4 Nf6 O-O Be7", 520), trial(line, "Nc3 Nf6 Bc4 Be7", 220)]
    }

    @Test func quietRequiresOneUsefulMoveAndStableResistance() throws {
        let root = try line("e4 e5 Nf3 Nc6")
        let good = try quiet(root)
        #expect(MixedDetector.classify(root, trials: good)?.kind == .improvement)
        #expect(MixedDetector.classify(root, trials: [good[0]]) == nil)
        let second = try trial(root, "Nc3 Nf6 Bc4 Be7", 510)
        let unstable = try trial(root, "Nc3 Nf6 Bc4 Be7", 510, early: 225)
        let idle = try trial(root, "a3 Nf6 h3 Be7", 510)
        let forcing = try trial(root, "Nxe5 Nxe5 d4 Nc6", 510)
        let reply = try trial(root, "Nc3 Nd4 Bc4 Be7", 510)
        for bad in [second, unstable, idle, forcing, reply] {
            #expect(MixedDetector.classify(root, trials: good + [bad]) == nil)
        }
        for bad in [idle, forcing, reply] {
            #expect(MixedDetector.classify(root, trials: [bad, good[1]]) == nil)
        }
        let start = try line()
        let plans = try [trial(start, "Nf3 Nf6 d4 d5", 520), trial(start, "d4 Nf6 Nf3 d5", 500)]
        #expect(MixedDetector.classify(start, trials: plans) == nil)
        let pawn = try line("e4 e6 d4 d5")
        #expect(pawn.board.forcing(try #require(pawn.board.parse("e5"))))
        #expect(pawn.board.forcing(try #require(pawn.board.parse("exd5"))))
        let lever = try line("e4 e5")
        #expect(lever.board.forcing(try #require(lever.board.parse("d4"))))
    }

    @Test func pawnContactStopsAtTheBoardEdge() throws {
        let white = try Position(fen: "4k3/8/8/8/7p/8/P7/4K3 w - - 0 1")
        let black = try Position(fen: "4k3/7p/8/P7/8/8/8/4K3 b - - 0 1")
        #expect(!white.forcing(try #require(white.parse("a4"))))
        #expect(!black.forcing(try #require(black.parse("h5"))))

        let blocked = try Position(fen: "4k3/8/8/p7/8/8/P7/4K3 w - - 0 1")
        #expect(blocked.forcing(try #require(blocked.parse("a4"))))
    }

    @Test func tacticalAndPreventiveDecisionsNeedConcreteReplies() throws {
        let mating = try line("f3 e5 g4")
        let win = try [trial(mating, "Qh4#", 1000, mate: 1), trial(mating, "Nc6", 550)]
        #expect(MixedDetector.classify(mating, trials: win)?.kind == .tactic)
        let check = try line(fen: "k3r3/ppp5/8/8/8/8/8/3QK3 w - - 0 1")
        let escape = try [trial(check, "Kf2", 520), trial(check, "Qe2 Rxe2+", 80)]
        #expect(MixedDetector.classify(check, trials: escape)?.kind == .defense)
        let quietThreat = try line(fen: "r5k1/8/8/8/8/4N3/5PPP/6K1 w - - 0 1")
        let save = try trial(quietThreat, "h3 Ra1 Kh2", 500)
        let neglect = try trial(quietThreat, "Nd5 Ra1#", 0, mate: -1)
        let guarded = MixedDetector.classify(quietThreat, trials: [save, neglect])
        #expect(guarded?.kind == .prevention)
        #expect(guarded?.choices.last?.playedLine.last == "a8a1")
        let sacrifice = try line("e4 e5 Nf3 Nc6 Bc4 d6")
        let choices = try [trial(sacrifice, "O-O Be7", 510), trial(sacrifice, "Bxf7+ Kxf7 Ng5+ Ke8 Nf3", 200)]
        #expect(MixedDetector.classify(sacrifice, trials: choices)?.kind == .temptation)
    }

    @Test func tradesRequireActualRecaptureAndADifferentPath() throws {
        let root = try line(fen: "3rk3/ppp5/8/8/8/8/8/3RK2R w - - 0 1")
        let enter = try trial(root, "Rxd8+ Kxd8", 625)
        let decline = try trial(root, "Rh2", 225)
        #expect(MixedDetector.classify(root, trials: [enter, decline])?.kind == .exchange)
        let close = try trial(root, "Rh2", 820)
        #expect(MixedDetector.classify(root, trials: [enter, close]) == nil)
        let avoid = try trial(root, "Rh2", 900)
        #expect(MixedDetector.classify(root, trials: [enter, avoid])?.kind == .decline)
        let simple = try trial(root, "Rxd8+ Kxd8", 950)
        #expect(MixedDetector.classify(root, trials: [simple, decline])?.kind == .simplify)
        let noRecapture = try trial(root, "Rxd8+ Kf7", 625)
        #expect(MixedDetector.classify(root, trials: [noRecapture, decline]) == nil)
        let crossing = try line(fen: "3rk3/p7/8/8/8/8/8/3RK2R w - - 0 1")
        let transitions = try [trial(crossing, "Rxd8+ Kxd8", 1000), trial(crossing, "Rh2", 400)]
        #expect(MixedDetector.classify(crossing, trials: transitions)?.kind == .transition)
    }

    @Test func waitingMoveNeedsEveryPushChecked() throws {
        let root = try line(fen: "8/4k3/8/8/4K3/4P3/8/8 w - - 0 1")
        let board = root.board
        let king = try #require(board.parse("Kd4"))
        let other = try line(fen: "8/4k3/8/8/3K4/4P3/8/8 w - - 0 1").board
        let best = try #require(other.parse("Ke4"))
        var results = Dictionary(uniqueKeysWithValues: other.legalMoves.map { ($0, LabOutcome.draw) })
        results[best] = .win
        let choices = LabChoices(before: .win, results: results, principal: best)
        let proof = try #require(MixedDetector.exact(other, choices: choices))
        #expect(proof.kind == .waiting)
        #expect(proof.match(best)?.grade == .sound)
        #expect(proof.match(king) == nil)
        let second = try #require(other.parse("Kc4"))
        #expect(proof.match(second)?.puzzleFeedback == .winToDraw)
        #expect(try choices.reviewAnswer(move: second, saved: best.uci).puzzleFeedback == .winToDraw)
        #expect(try choices.reviewAnswer(move: best, saved: best.uci).puzzleFeedback == nil)
        results[second] = .win
        #expect(MixedDetector.exact(other, choices: LabChoices(before: .win, results: results, principal: best)) == nil)
        results[second] = .draw
        results[try #require(other.parse("e4"))] = nil
        #expect(MixedDetector.exact(other, choices: LabChoices(before: .win, results: results, principal: best)) == nil)
    }

    func prepared(_ item: LibraryGame, at ply: Int = 4, original: Assessment.Grade = .sound) throws -> GameAnalysis {
        let root = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(ply)))
        var proof = try #require(MixedDetector.classify(root, trials: try quiet(root)))
        proof.uniqueness = .engine(gap: 600, runner: ["b1c3"])
        var job = GameAnalysis(item)
        let example = item.game.moves[ply].uci
        var result = Assessment(best: proof.best, bestLine: [proof.best], playedLine: [example], verdict: "",
                                detail: "", stable: true, grade: original)
        result.material = MaterialReview([], .clear, "Fixture")
        try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: now), at: ply, in: item)
        try job.recordMixed(MixedReview(proof: proof, original: original, engine: "Fixture", checked: now),
                            at: ply, in: item)
        return job
    }

    @Test func heldBoardsStayQualifiedButRetiredBoardsDoNot() throws {
        let first = try fixture(spanish), second = try fixture("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 1/2-1/2")
        let games = [first, second]
        let jobs = try [first.id: prepared(first), second.id: prepared(second)]
        let exercise = Exercise.game(first.id, 4)
        var practice = Practice()
        func deck(excluding: [Exercise] = []) -> MixedDeck {
            MixedDeck(games: games, analyses: jobs, practice: practice, now: now, excluding: excluding)
        }

        #expect(deck(excluding: [exercise]).items.isEmpty)
        practice.reservations = [exercise: now.addingTimeInterval(1)]
        let held = deck()
        #expect(held.qualified == 2 && held.items.isEmpty)
        practice.reservations = [exercise: now]
        #expect(deck().items.count == 1)
        practice.puzzleAlternatives = [exercise]
        let retired = deck()
        #expect(retired.checked == 2 && retired.qualified == 0 && retired.items.isEmpty)
    }

    @Test func freshDeckRespectsTranspositionsAndExistingSchedules() throws {
        let first = try fixture(spanish), second = try fixture("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 1/2-1/2")
        let games = [first, second]
        let jobs = try [first.id: prepared(first, original: .miss), second.id: prepared(second)]
        var practice = Practice()
        let a = Exercise.game(first.id, 4), b = Exercise.game(second.id, 4)
        func deck(_ time: Date) -> MixedDeck { MixedDeck(games: games, analyses: jobs, practice: practice, now: time) }
        #expect(deck(now).items.count == 1)
        practice.scheduleReview(a, days: 1, now: now)
        #expect(deck(now).items.isEmpty)
        let due = now.addingTimeInterval(86400)
        #expect(deck(due).items == [a])
        practice.startMixed(deck(due), count: 10)
        #expect(practice.active?.items == [a])
        let swapped = practice.replaceRemembered(library: games, analyses: jobs, now: due)
        #expect(!swapped)
        let choice = try #require(first.game.positions[4].parse("Bc4"))
        let accepted = practice.submit(choice, library: games, analyses: jobs, now: due)
        #expect(accepted)
        #expect(practice.answer?.mixed?.first == false)
        #expect(practice.answer?.score == .sound)
        let duplicate = practice.submit(choice, library: games, analyses: jobs, now: due)
        #expect(!duplicate)
        #expect(practice.dueDate(a)! > due)
        #expect(practice.dueDate(b) == nil)
        let report = MixedReport(games: games, analyses: jobs, practice: practice, pool: MaterialPool(first))
        #expect(report.originalSound == 1 && report.originalMiss == 1)
        #expect(report.rows.first?.excluded == 1)
    }

    @Test func exactOriginalOutranksAnUnscoredReport() throws {
        let fen = "8/4k3/8/8/3K4/4P3/8/8 w - - 0 1"
        let raw = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n1.Kc4 1/2-1/2"
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: now)
        let board = game.positions[0]
        let best = try #require(board.parse("Ke4"))
        var outcomes = Dictionary(uniqueKeysWithValues: board.legalMoves.map { ($0, LabOutcome.draw) })
        outcomes[best] = .win
        let proof = try #require(MixedDetector.exact(board, choices: LabChoices(before: .win, results: outcomes, principal: best)))
        let exercise = Exercise.game(item.id, 0)
        let mixed = MixedAttempt(set: UUID(), proof: proof, original: proof.match(game.moves[0])?.grade, first: true)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: now, uci: best.uci, san: "Ke4", mixed: mixed)
        var practice = Practice()
        practice.attempts = [answer]
        practice.record(try #require(proof.match(best)), for: answer.id, library: [item], analyses: [item.id: GameAnalysis(item)])
        #expect(practice.dueDate(exercise) == now.addingTimeInterval(3 * 86400))
    }

    @Test func correctingRecentMixedGameMissKeepsItsOriginalGrade() throws {
        let game = try fixture(spanish)
        let jobs = try [game.id: prepared(game, original: .miss)]
        let exercise = Exercise.game(game.id, 4)
        var practice = Practice()
        practice.startMixed(MixedDeck(games: [game], analyses: jobs, practice: practice, now: now), count: 1)
        let move = try #require(game.game.positions[4].parse("Bc4"))
        practice.submit(move, library: [game], analyses: jobs, now: now)
        #expect(practice.answer?.score == .sound && jobs[game.id]?.results[4]?.assessment.grade == .miss)
        #expect(practice.dueDate(exercise) == now.addingTimeInterval(3 * 86400))
    }

    @Test func offlineScoringRetryHintResumeAndRemoval() throws {
        let game = try fixture(spanish)
        let jobs = try [game.id: prepared(game)]
        let exercise = Exercise.game(game.id, 4)
        let move = try #require(game.game.positions[4].parse("Bc4"))
        var practice = Practice()
        func begin() {
            let deck = MixedDeck(games: [game], analyses: jobs, practice: practice, now: now)
            practice.startMixed(deck, count: 5)
        }
        begin()
        let session = try #require(practice.active?.mixed)
        practice.sawDecision(exercise, session: session, now: now)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        #expect(practice.validPuzzleHistory(in: [game]))
        let submitted = practice.submit(move, library: [game], analyses: jobs, now: now)
        #expect(submitted)
        #expect(practice.answer?.mixed?.first == true)
        #expect(practice.answer?.score == .sound)
        #expect(practice.dueDate(exercise) == nil)
        practice.finish()
        begin()
        let hinted = practice.requestHint(for: exercise, expectedPly: 0, library: [game], analyses: jobs, now: now)
        #expect(hinted)
        let answer = try #require(practice.answer)
        let due = practice.dueDate(exercise)
        #expect(answer.score == .miss && answer.mixed?.first == false && due != nil)
        let retried = practice.playRetry(move, attempt: answer.id, expectedPly: 0, library: [game])
        #expect(retried)
        #expect(practice.active?.retry?.outcome == .matched)
        #expect(practice.dueDate(exercise) == due)
        #expect(practice.validPuzzleHistory(in: [game]))
        let report = MixedReport(games: [game], analyses: jobs, practice: practice, pool: MaterialPool(game))
        #expect(report.rows.first?.sound == 1 && report.rows.first?.alternatives == 0)
        #expect(report.rows.first?.excluded == 1)
        practice.removeGame(game.id)
        #expect(practice.attempts.isEmpty && practice.active == nil && practice.mixedViews?.isEmpty == true)
    }

    @Test func missHoldsPlayedMoveUntilRetryAndSolvingItKeepsTheMiss() throws {
        let game = try fixture(spanish)
        let jobs = try [game.id: prepared(game)]
        var practice = Practice()
        practice.startMixed(MixedDeck(games: [game], analyses: jobs, practice: practice, now: now), count: 1)
        let board = game.game.positions[4]
        let missed = try #require(board.parse("Nc3"))
        let accepted = practice.submit(missed, library: [game], analyses: jobs, now: now)
        let original = try #require(practice.answer)
        let due = practice.dueDate(original.exercise)
        #expect(accepted && original.score == .miss && due != nil)
        #expect(practice.active?.retry?.run.position(from: board)?.fen == board.fen)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        #expect(practice.validPuzzleHistory(in: [game]))
        #expect(practice.active?.retry?.outcome == .missed && practice.active?.retry?.run.pending == missed.uci)
        practice.retryNow(original.id, library: [game])
        let solution = try #require(board.parse("Bc4"))
        let retried = practice.playRetry(solution, attempt: original.id, expectedPly: 0, library: [game])
        #expect(retried && practice.active?.retry?.outcome == .matched)
        #expect(practice.attempts.count == 1 && practice.answer?.score == .miss)
        #expect(practice.dueDate(original.exercise) == due)
        let report = MixedReport(games: [game], analyses: jobs, practice: practice, pool: MaterialPool(game))
        #expect(report.rows.first?.graded == 1 && report.rows.first?.sound == 0)
    }

    @Test func differentRetryMissReusesItsOwnSavedReplyAfterResume() throws {
        let game = try fixture("1.f3 e5 2.a3 Nc6 3.g4 Qh4# 0-1")
        let decision = try #require(Decision(.game(game.id, 4), library: [game]))
        let root = try decision.replayLine()
        let best = try trial(root, "e4 Nf6", 550)
        let first = try trial(root, "h3 Nf6", 100)
        let second = try trial(root, "g4 Qh4#", 0, mate: -1)
        let choices = [best, first, second].map { $0.assessment(against: best) }
        let proof = MixedProof(kind: .defense, choices: choices, exact: false,
                               uniqueness: .engine(gap: 600, runner: [first.move.uci]))
        var job = GameAnalysis(game)
        try job.record(ReviewedMove(assessment: choices[2], engine: "Fixture", checked: now), at: 4, in: game)
        try job.recordMixed(MixedReview(proof: proof, original: .miss, engine: "Fixture", checked: now),
                            at: 4, in: game)
        var practice = Practice()
        let jobs = [game.id: job]
        practice.startMixed(MixedDeck(games: [game], analyses: jobs, practice: practice, now: now), count: 1)
        practice.submit(first.move, library: [game], analyses: jobs, now: now)
        let answer = try #require(practice.answer)
        practice.retryNow(answer.id, library: [game], automatic: true)
        practice.playRetry(second.move, attempt: answer.id, expectedPly: 0, library: [game])
        try #require(practice.active?.retry?.outcome == .missed)
        practice.retryNow(answer.id, library: [game], automatic: true)
        let resumed = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let saved = try #require(resumed.savedRetryAnalysis(for: decision, analyses: [:]))
        let mate = try #require(root.board.playing(second.move).parse("Qh4#"))
        #expect(saved.practiceReply(at: root, prefix: [], move: second.move) == .checkmate(mate))
        #expect(resumed.answer == answer && resumed.attempts.count == 1)
    }

    @Test func legacyEvidenceAndSecondAnswersStayOutOfNewDrills() throws {
        let game = try fixture(spanish)
        var job = try prepared(game)
        let key = Exercise.game(game.id, 4)
        var proof = try #require(job.mixed?[4]?.proof)
        let decision = try #require(Decision(key, library: [game]))
        proof.uniqueness = .engine(gap: 200, runner: ["b1c3"])
        #expect(!proof.valid(decision))
        proof.uniqueness = nil
        let legacy = MixedReview(proof: proof, original: .sound, engine: "Fixture", checked: now, version: 1)
        let saved = try JSONDecoder().decode(MixedReview.self, from: JSONEncoder().encode(legacy))
        #expect(saved.valid(game, ply: 4) && !saved.current && saved.qualified == nil)
        #expect(throws: EngineProbe.Failure.self) { try job.recordMixed(saved, at: 4, in: game) }

        var practice = Practice()
        let jobs = [game.id: job]
        func deck() -> MixedDeck { MixedDeck(games: [game], analyses: jobs, practice: practice, now: now) }
        practice.startMixed(deck(), count: 1)
        _ = practice.submit(decision.example, library: [game], analyses: jobs, now: now)
        let answer = try #require(practice.answer)
        let sound = Assessment(best: proof.best, bestLine: [proof.best], playedLine: [decision.example.uci],
                               verdict: "Good alternative", detail: "", stable: true, grade: .sound)
        practice.record(sound, for: answer.id, library: [game])
        #expect(practice.answer?.score == .sound && practice.ambiguousPuzzles.contains(key))
        #expect(deck().items.isEmpty)
    }

    @Test func flaggedDecisionsStayInHistoryAndOutOfTheDeck() throws {
        let game = try fixture(spanish)
        let jobs = try [game.id: prepared(game)]
        var practice = Practice()
        func deck() -> MixedDeck { MixedDeck(games: [game], analyses: jobs, practice: practice, now: now) }
        practice.startMixed(deck(), count: 1)
        let exercise = try #require(practice.active?.current)
        let move = try #require(game.game.positions[4].parse("Bc4"))
        _ = practice.submit(move, library: [game], analyses: jobs, now: now)
        practice.toggleMixedDispute(exercise)
        #expect(deck().items.isEmpty)
        let report = MixedReport(games: [game], analyses: jobs, practice: practice, pool: MaterialPool(game))
        #expect(report.flagged == 1 && report.rows.first?.graded == 0)
        #expect(practice.answer?.score == .sound)
        practice.toggleMixedDispute(exercise)
        #expect(deck().items == [exercise])
    }

    @MainActor @Test func cancellationAndSourceChangesDiscardLateChecks() async throws {
        let item = try fixture(spanish)
        let lib = Library()
        lib.useTemporaryLibrary()
        lib.confirmImport([item])
        var job = try prepared(item)
        let saved = try #require(job.results[4])
        let proof = try #require(job.mixed?[4]?.proof)
        try job.record(saved, at: 4, in: item)
        lib.analyses[item.id] = job
        let ticket = AnalysisTicket(gameID: item.id, ply: 4, generation: job.generation, engineSession: UUID())
        await lib.prepareMixed(ticket, name: "Fixture") { prefix in
            #expect(prefix.moves == Array(item.game.moves.prefix(4)))
            throw CancellationError()
        }
        #expect(lib.analyses[item.id]?.mixed?[4] == nil && lib.mixedProblem == nil)
        await lib.prepareMixed(ticket, name: "Fixture") { _ in throw LabError.unavailable }
        #expect(lib.needsPracticeTables && lib.mixedProblem == nil)
        #expect(!lib.validPreparation(ticket, nil))
        lib.retryTables()
        #expect(!lib.needsPracticeTables && lib.validPreparation(ticket, nil))
        await lib.prepareMixed(ticket, name: "Fixture") { _ in
            lib.remove(item)
            return proof
        }
        #expect(lib.analyses[item.id] == nil && lib.games.isEmpty)
    }

    @Test func practicalKeepsAlternativesAndTheMistakeSeparate() throws {
        let item = try fixture(spanish)
        let prefix = try line("e4 e5 Nf3 Nc6")
        let a = try trial(prefix, "Bc4 Nf6 O-O Be7", 550)
        let b = try trial(prefix, "Nc3 Nf6 Bc4 Be7", 495)
        let c = try trial(prefix, "Nxe5 Nxe5", 130)
        #expect(MixedDetector.classify(prefix, trials: [a,b,c]) == nil)
        #expect(MixedDetector.practical(prefix, trials: [a,b]) == nil)
        let unstable = try trial(prefix, "Nxe5 Nxe5", 130, early: 540)
        #expect(MixedDetector.practical(prefix, trials: [a,b,unstable]) == nil)
        let proof = try #require(MixedDetector.practical(prefix, trials: [a,b,c]))
        #expect(proof.kind == .plans && proof.examples.map(\.grade) == [.sound, .sound, .miss])
        #expect(proof.match(b.move)?.verdict == "Good alternative")
        var job = try prepared(item)
        let review = MixedReview(proof: proof, original: .miss, engine: "Fixture", checked: now)
        try job.recordMixed(review, at: 4, in: item)
        let jobs = [item.id: job], key = Exercise.game(item.id, 4)
        var p = Practice()
        let strict = MixedDeck(games: [item], analyses: jobs, practice: p, now: now, mode: .precision)
        #expect(strict.items.isEmpty && strict.several == 1)
        let deck = MixedDeck(games: [item], analyses: jobs, practice: p, now: now)
        #expect(deck.items == [key])
        p.startMixed(deck, count: 1)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.active?.decisionMode == .practical)
        p.submit(b.move, library: [item], analyses: jobs, now: now)
        #expect(p.answer?.score == .sound && p.ambiguousPuzzles.isEmpty && p.reviewList.isEmpty)
        let report = MixedReport(games: [item], analyses: jobs, practice: p, pool: MaterialPool(item), mode: .practical)
        #expect(report.rows.first?.alternatives == 1 && report.originalMiss == 1)
        #expect(MixedReport(games: [item], analyses: jobs, practice: p, pool: MaterialPool(item), mode: .precision).rows.isEmpty)
        p.finish()
        p.startMixed(deck, count: 1)
        p.submit(c.move, library: [item], analyses: jobs, now: now)
        let miss = try #require(p.answer)
        #expect(miss.score == .miss && p.active?.retry != nil)
        p.retryNow(miss.id, library: [item])
        p.playRetry(b.move, attempt: miss.id, expectedPly: 0, library: [item])
        #expect(p.active?.retry?.outcome == .alternative && p.answer?.score == .miss)
        #expect(p.reviewList == [key] && p.ambiguousPuzzles.isEmpty && p.validPuzzleHistory(in: [item]))
    }

    @Test func heldBackBoardsAreRescreenedButOldProofsSurvive() throws {
        let item = try fixture(spanish)
        var old = try #require(prepared(item).mixed?[4])
        old.version = 2
        #expect(old.current)
        let withheld = MixedReview(proof: nil, original: nil, engine: "Fixture", checked: now, version: 2)
        #expect(!withheld.current && withheld.valid(item, ply: 4))
    }

    @Test func offlineUnknownStaysUngradedAndAbandonedBoardIsSeen() throws {
        let game = try fixture(spanish)
        let jobs = try [game.id: prepared(game)]
        var practice = Practice()
        for _ in 0...1 {
            practice.startMixed(MixedDeck(games: [game], analyses: jobs, practice: practice, now: now), count: 1)
            let set = try #require(practice.active)
            practice.sawDecision(try #require(set.current), session: set.mixed, now: now)
            if practice.mixedViews?.count == 1 { practice.finish() }
        }
        let accepted = practice.submit(game.game.moves[4], library: [game], analyses: jobs, now: now)
        #expect(accepted)
        #expect(practice.answer?.score == nil && practice.answer?.mixed?.first == false && practice.reviewList.isEmpty)
        #expect(practice.validPuzzleHistory(in: [game]))
    }
}
