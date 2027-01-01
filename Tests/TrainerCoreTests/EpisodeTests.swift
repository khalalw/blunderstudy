import Foundation
import Testing
@testable import TrainerCore

struct EpisodeTests {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let day: TimeInterval = 86400

    private func sample() throws -> (LibraryGame, GameAnalysis, MistakeEpisode) {
        let pgn = """
        [SetUp "1"]
        [FEN "1k6/8/8/K7/4P3/8/8/8 w - - 0 1"]
        [TimeControl "600+5"]

        1.Kb4 Ka7 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: now)
        let source = GameReportTests().move(played: "a5b4", best: "a5b6", before: 2000, after: 1000)
        func line(_ uci: String) -> EpisodeLine {
            EpisodeLine(moves: [uci], earlier: [uci], proof: .unique([.table(EndgameTables.catalog)]))
        }
        let pair = MistakeEpisode(id: UUID(), gameID: item.id, ply: 0, prevention: line("a5b6"),
            punishment: line("b8c8"), effect: .missed, consequence: "A win became a draw.", exact: true,
            checked: now, engine: "Fixture", sourceDate: source.checked)
        var job = GameAnalysis(item)
        try job.record(source, at: 0, in: item)
        try job.recordEpisode(EpisodeCheck(episode: pair), at: 0, in: item)
        return (item, job, pair)
    }

    @Test(arguments: [PairMode.attackFirst, .defendFirst])
    func bothOrdersKeepOneScore(_ mode: PairMode) throws {
        let (item, job, pair) = try sample()
        let jobs = [item.id: job]
        var p = Practice()
        let first = mode == .attackFirst ? pair.punish : pair.prevent
        let next = try #require(first.sibling)
        #expect(PairDeck(games: [item], analyses: jobs, practice: p, mode: mode, now: now).items == [first])
        p.startPairs(mode, count: 1, games: [item], analyses: jobs, now: now)
        #expect(p.active?.items == [first, next])
        #expect(p.active?.pair?.priorView == false)
        let position = try #require(Decision(first, library: [item]))
        #expect(position.position.turn == (mode == .attackFirst ? .black : .white))
        #expect(position.prefix.count == (mode == .attackFirst ? 1 : 0))
        p.sawDecision(first, session: pair.id, now: now)
        let hint = p.requestHint(for: first, expectedPly: 0, library: [item], analyses: jobs, now: now)
        #expect(hint && p.answer?.score == .miss)
        let id = try #require(p.answer?.id)
        let hinted = try #require(p.answer?.hint)
        let move = try #require(position.position.parse(hinted))
        let retry = p.playRetry(move, attempt: id, expectedPly: 0, library: [item])
        #expect(retry && p.active?.retry?.outcome == .matched && p.answer?.score == .miss)
        p.advance()
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.active?.current == next && p.active?.pair?.guided == true && p.active?.pair?.related == true)
        let follow = p.requestHint(for: next, expectedPly: 0, library: [item], analyses: jobs, now: now)
        #expect(follow && p.answer?.score == nil && p.reviewList == [first])
        #expect(p.dueDate(first) == now.addingTimeInterval(day))
        #expect(p.attempts.compactMap(\.score) == [.miss])
        #expect(p.validPuzzleHistory(in: [item]))
        #expect(job.results[0]?.assessment.grade == .miss)
        p.removeGame(item.id)
        #expect(p.active == nil && p.attempts.isEmpty && p.reviewList.isEmpty)
    }

    @Test func namedDrillsNeverCountAsBlindEvenWithDailySpacing() throws {
        let (item, job, pair) = try sample()
        let jobs = [item.id: job]
        var named = Practice()
        named.startPairs(.mixed, count: 1, games: [item], analyses: jobs, now: now)
        let restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(named))
        #expect(restored.active?.pair?.blindFirst == false)
        var daily = Practice()
        daily.start(items: [pair.punish], minutes: 5, games: [item], analyses: jobs, now: now)
        let prompt = try #require(daily.active?.pair)
        #expect(prompt.blindFirst)
        let bytes = try JSONEncoder().encode(prompt)
        var old = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        old.removeValue(forKey: "fromDaily")
        let legacy = try JSONDecoder().decode(PairAssignment.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(!legacy.blindFirst)
    }

    @Test func delayedSiblingAndComparison() throws {
        let (item, job, pair) = try sample()
        let jobs = [item.id: job]
        var p = Practice()
        func deck(_ days: Double) -> [Exercise] {
            PairDeck(games: [item], analyses: jobs, practice: p, now: now.addingTimeInterval(days * day)).items
        }
        p.startPairs(.later, count: 1, delay: 3, games: [item], analyses: jobs, now: now)
        let answer = try #require(item.game.positions[1].parse("b8c8"))
        p.playPuzzle(answer, exercise: pair.punish, expectedPly: 0, seconds: 4, library: [item], analyses: jobs, now: now)
        #expect(p.answer?.score == .sound && p.reviewList.isEmpty)
        p.finish()
        #expect(deck(0).isEmpty && deck(2).isEmpty && deck(3) == [pair.prevent])
        p.sawComparison(pair, now: now)
        p.start(items: [pair.prevent, pair.punish], minutes: 5, games: [item], analyses: jobs, now: now.addingTimeInterval(3 * day))
        #expect(p.active?.items == [pair.prevent])
        #expect(p.active?.pair?.priorView == true && p.active?.pair?.related == true)
        #expect(p.active?.pair?.blindFirst == false)
        p.finish()
        p.togglePairDispute(pair)
        #expect(deck(4).isEmpty)
        #expect(EpisodeReport(items: [item], analyses: jobs, practice: p).disputed == 1)
        p.togglePairDispute(pair)
        let report = EpisodeReport(items: [item], analyses: jobs, practice: p)
        #expect(report.screened == 1 && report.classified == 1 && report.unpunished == 1)
        var updated = job
        try updated.record(try #require(job.results[0]), at: 0, in: item)
        #expect(updated.episode(at: 0) == nil && p.validPuzzleHistory(in: [item]))
    }

    @Test func equivalentPunishmentsUseTheSavedObjective() throws {
        let (item, job, baseline) = try sample()
        let board = item.game.positions[1]
        let best = try #require(board.parse("Kc8"))
        let equivalent = try #require(board.parse("Kb7"))
        // Synthetic equivalent reply. Only the real table test asserts chess outcomes.
        var outcomes = Dictionary(uniqueKeysWithValues: board.legalMoves.map { ($0, LabOutcome.loss) })
        outcomes[best] = .draw
        outcomes[equivalent] = .draw
        let choices = LabChoices(before: .draw, results: outcomes, principal: best)
        let proof = try #require(MixedDetector.exact(board, choices: choices, allowPlans: true))
        #expect(proof.uniqueness == nil && MixedDetector.exact(board, choices: choices) == nil)
        let attack = EpisodeLine(moves: [best.uci], earlier: [best.uci], proof: .withheld, alternatives: proof)
        let pair = MistakeEpisode(id: UUID(), gameID: item.id, ply: 0, prevention: baseline.prevention,
            punishment: attack, effect: .missed, consequence: baseline.consequence, exact: true,
            checked: now, engine: "Fixture", sourceDate: baseline.sourceDate)
        var invalid = attack
        invalid.alternatives = MixedProof(kind: .plans, choices: [], exact: true)
        let broken = MistakeEpisode(id: pair.id, gameID: item.id, ply: 0, prevention: baseline.prevention,
            punishment: invalid, effect: .missed, consequence: baseline.consequence, exact: true,
            checked: now, engine: "Fixture", sourceDate: baseline.sourceDate)
        #expect(!broken.valid(in: item))
        var revised = job
        try revised.recordEpisode(EpisodeCheck(episode: pair), at: 0, in: item)
        let jobs = [item.id: revised]
        var p = Practice()
        p.startPairs(.punish, count: 1, games: [item], analyses: jobs, now: now)
        p.submit(equivalent, library: [item], analyses: jobs, now: now)
        #expect(p.answer?.score == .sound && p.ambiguousPuzzles.isEmpty)
        #expect(p.validPuzzleHistory(in: [item]))
    }

    @Test func fromOpponentView() {
        #expect(EpisodeDetector.classify(baseline: .loss, best: .win, obtained: .draw) == .partial)
        #expect(EpisodeDetector.classify(baseline: .draw, best: .win, obtained: .win) == .full)
        #expect(EpisodeDetector.classify(baseline: .draw, best: .win, obtained: .loss) == .missed)
        #expect(EpisodeDetector.classify(baseline: .draw, best: .draw, obtained: .draw) == .unknown)
    }

    @Test func firstTurnEvidenceOnlySupportsTheFirstTurn() throws {
        let board = try Position(fen: "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1")
        let line = ["e2e8", "a8e8", "e1e8"]
        let full = try #require(PuzzlePlan(root: board, best: line, earlier: line))
        let first = PuzzleCheck.unique([.engine(gap: 500, runner: ["e2a2"])])
        #expect(full.line == line && !first.valid(at: board, plan: full))
        let role = EpisodeLine(moves: line, earlier: line, proof: first)
        #expect(role.valid(board) && role.plan(board)?.line == ["e2e8"])
        #expect(role.moves == line)
        let both = PuzzleCheck.unique([.engine(gap: 500, runner: ["e2a2"]),
                                       .engine(gap: 500, runner: ["e1a1"])])
        let combination = EpisodeLine(moves: line, earlier: line, proof: both)
        #expect(combination.valid(board) && combination.plan(board)?.line == line)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishSeparatesTheMissFromTheReplyOnReopen() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library.sqlite")
        let library = Library()
        await library.open(file: file)
        let pgn = """
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"]
        [TimeControl "600+5"]

        1.Ra2 Rxa2 0-1
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: Date.now.addingTimeInterval(-3 * day))
        library.confirmImport([item])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path))
        defer { if engine.url != nil { engine.disconnect() } }
        try await library.checkMove(0, in: item, using: engine)
        let queuedGame = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let queued = LibraryGame(game: queuedGame, side: .black, imported: .now)
        library.confirmImport([queued], analyze: true)
        #expect(library.nextAnalysis(engine: engine, hold: nil) != nil)
        #expect(library.nextEpisode(engine: engine) == nil)
        library.setAnalysis(.paused, for: [queued])
        let ticket = try #require(library.nextEpisode(engine: engine))
        await library.prepareEpisode(ticket, using: engine)
        #expect(library.analyses[queued.id]?.state == .paused)
        let reopened = Library()
        await reopened.open(file: file)
        let episode = try #require(reopened.analyses[item.id]?.episode(at: 0))
        #expect(!episode.exact && episode.effect == .missed)
        #expect(episode.prevention.moves.first == "e2e8")
        #expect(reopened.nextEpisode(engine: engine) == nil)
        #expect(reopened.practice.attempts.isEmpty)
        let proof = try #require(episode.punishment.alternatives)
        let position = game.positions[1]
        let queen = try #require(position.parse("Qxa2"))
        #expect(proof.match(queen)?.grade == .sound)
        #expect(proof.match(game.moves[1])?.grade == .miss)
        let other = try #require(position.legalMoves.first { $0 != queen && proof.match($0)?.grade == .sound })
        engine.disconnect()
        var practice = reopened.practice
        practice.startPairs(.punish, count: 1, games: [item], analyses: reopened.analyses)
        for move in [queen, other] {
            var attempt = practice
            attempt.submit(move, library: [item], analyses: reopened.analyses)
            #expect(attempt.answer?.score == .sound && attempt.validPuzzleHistory(in: [item]))
        }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func actualTablesDoNotNeedStockfishOrAReply() async throws {
        let (item, job, pair) = try sample()
        let before = try LabLine(start: item.game.positions[0])
        let source = try #require(job.results[0])
        let after = item.game.positions[1]
        for (reply, expected) in [("Kc8", ReplyEffect.full), ("Ka7", .missed), ("", .absent)] {
            let checked = try await EpisodeDetector.check(source, prefix: before, played: item.game.moves[0],
                reply: after.parse(reply), gameID: item.id, executable: URL(filePath: "/missing"),
                worker: EngineWorker(), engine: "Offline")
            #expect(checked.episode?.effect == expected)
            #expect(checked.episode?.prevention.moves == ["a5b6"] && checked.episode?.punishment.moves == ["b8c8"])
        }
        let engine = LocalEngine()
        let decision = try #require(Decision(pair.punish, library: [item]))
        var run = PuzzleRun(line: ["b8c8"])
        _ = run.accept(item.game.moves[1])
        let check = try await engine.checkPuzzle(run, decision: decision)
        #expect(check.exactReview == true && check.grade == .miss)
    }

    @Test @MainActor func reviewStartsOnlyTheSelectedPunishment() async throws {
        let (item, job, pair) = try sample()
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.checkpoint([job])
        func plan() async -> GamePractice? {
            await GamePractice.prepare(item, practice: library.practice,
                                       games: library.games, analyses: library.analyses, now: now)
        }
        let initial = try #require(await plan())
        #expect(initial.punishments == [pair.ply])
        #expect(!library.beginGamePractice(initial, now: initial.nextChange))
        try #require(library.beginGamePractice(initial, now: now))
        #expect(library.practice.active?.pair?.blindFirst == false)
        library.edit { $0.finish() }
        library.edit { $0.togglePairDispute(pair, now: now) }
        #expect(!library.beginGamePractice(initial, punish: pair, now: now))
        #expect(await plan()?.punishments == [])
        library.edit { $0.togglePairDispute(pair, now: now) }
        library.edit { $0.scheduleReview(pair.punish, days: 2, now: now) }
        #expect(!library.beginGamePractice(initial, punish: pair, now: now))
        #expect(await plan()?.punishments == [])
        library.edit { $0.scheduleReview(pair.punish, days: nil, now: now) }
        let current = try #require(await plan())
        try #require(library.beginGamePractice(current, punish: pair, now: now))
        #expect(library.practice.active?.items == [pair.punish])
        #expect(library.practice.active?.pair?.mode == .punish)
        #expect(library.practice.active?.pair?.blindFirst == false)
        #expect(await plan() == nil)
        #expect(library.practice.validSession(in: [item]))
    }
}
