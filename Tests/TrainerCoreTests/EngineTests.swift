import Foundation
import Testing
@testable import TrainerCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct EngineTests {
    private let initial = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    private func fixture(_ searches: String, network: String? = nil) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let script = """
        #!/bin/sh
        while IFS= read -r line; do
            case "$line" in
                uci)
                    echo "id name Stockfish \(network == nil ? "fixture" : "19 SmallNet")"
                    \(network.map { "echo 'option name EvalFile type string default \($0)'" } ?? "")
                    echo "option name UCI_ShowWDL type check default false"
                    echo "option name MultiPV type spin default 1 min 1 max 5"
                    echo uciok ;;
                isready) echo readyok ;;
                go*) \(searches) ;;
                quit) exit 0 ;;
            esac
        done
        """
        // A parallel engine launch must not inherit this writer and cause ETXTBSY.
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o700)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try writer.write(contentsOf: Data(script.utf8))
        try writer.close()
        return file
    }

    @Test func localStockfishGetsOnlyTheEngineEnvironment() async throws {
        let file = try fixture("""
            [ "$PATH" = /usr/bin:/bin ] && [ "$LC_ALL" = C ] || exit 1
            [ -z "$BLUNDERSTUDY_TEST_SECRET$SSH_AUTH_SOCK$CFFIXED_USER_HOME" ] || exit 1
            echo "info depth 1 score cp 0 pv e2e4"
            echo "bestmove e2e4"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try await EngineProbe.check(file) == "Stockfish fixture")
    }

    @Test @MainActor func explorationPublishesWholeLegalDepthsOnly() async throws {
        let file = try fixture("""
            echo "info depth 1 multipv 1 score cp 50 wdl 40 950 10 pv g1f3"
            echo "info depth 2 multipv 2 score cp 22 wdl 40 950 10 pv c2c4"
            echo "info depth 3 multipv 1 score cp 25 wdl 40 950 10 pv e2e4"
            echo "info depth 3 multipv 2 score cp 20 wdl 40 950 10 pv e2e4"
            echo "info depth 4 multipv 1 score cp 22 wdl 40 950 10 pv e2e4 e7e5"
            echo "info depth 4 multipv 2 score cp 14 wdl 40 950 10 pv d2d4 d7d5"
            echo "info depth 5 multipv 1 score cp 19 lowerbound wdl 40 950 10 pv b1c3"
            echo "bestmove e2e4"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var profile = AnalysisProfile(.quick)
        profile.lines = 2
        var updates = [[CandidateLine]]()
        let rows = try await EngineAnalysis.explore(executable: file, line: LabLine(start: Position()), profile: profile) {
            updates.append($0)
        }
        #expect(updates.count == 1)
        #expect(updates.first?.map(\.depth) == [4, 4])
        #expect(updates.first?.map(\.san) == [["e4", "e5"], ["d4", "d5"]])
        #expect(rows.map(\.moves) == updates.first?.map(\.moves))
        #expect(rows.map(\.score) == ["+0.22", "+0.14"])
    }

    @Test @MainActor func blackRootUsesWhiteScoresInLiveAndFinalLines() async throws {
        let file = try fixture("""
            echo "info depth 4 multipv 1 score mate 3 wdl 1000 0 0 pv e7e5"
            echo "info depth 4 multipv 2 score cp 748 wdl 999 1 0 pv c7c5 g1f3"
            echo "info depth 4 multipv 3 score cp 0 wdl 0 1000 0 pv e7e6"
            echo "info depth 4 multipv 4 score cp -42 wdl 5 950 45 pv c7c6"
            echo "info depth 4 multipv 5 score mate -2 wdl 0 0 1000 pv d7d6"
            echo "bestmove e7e5"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        var profile = AnalysisProfile(.quick)
        profile.lines = 5
        let line = try LabLine(initialFEN: initial, prefix: ["e2e4"])
        var updates = [[String]]()
        let rows = try await EngineAnalysis.explore(executable: file, line: line, profile: profile) {
            updates.append($0.map(\.score))
        }
        let expected = ["−M3", "-7.48", "0.00", "+0.42", "M2"]
        #expect(updates == [expected])
        #expect(rows.map(\.score) == expected)
        #expect(rows.first?.moves.first == "e7e5")
    }

    @Test @MainActor func illegalIntermediateVariationNeverReachesTheBoard() async throws {
        let file = try fixture("""
            echo "info depth 1 score cp 19 wdl 40 950 10 pv e2e4 e2e3"
            echo "info depth 2 score cp 18 wdl 40 950 10 pv d2d4"
            echo "bestmove d2d4"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await EngineAnalysis.explore(executable: file, line: LabLine(start: Position()), profile: .init(.quick)) { _ in
                Issue.record("Published an invalid variation")
            }
            Issue.record("An illegal intermediate line was accepted")
        } catch EngineProbe.Failure.invalidResponse {}
    }

    @Test func validatesAlternativeAndCachesByHistory() async throws {
        let file = try fixture("""
            case "$line" in
                *searchmoves*d2d4) root=d2d4 ;;
                *) root=e2e4 ;;
            esac
            echo "$line" >> "$0.log"
            echo "info depth 12 score cp 20 wdl 40 950 10 nodes 2000 pv $root e7e5"
            echo "info depth 13 score cp -800 upperbound wdl 0 0 1000 nodes 3000 pv $root d7d5"
            echo "bestmove $root"
        """)
        let log = file.appendingPathExtension("log")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: log)
        }
        let result = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4")
        #expect(result.stable)
        #expect(result.verdict == "Sound choice")
        #expect(result.playedLine == ["d2d4", "e7e5"])
        let replay = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4")
        #expect(result == replay)
        let requests = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(requests.count == 6)
        for budget in [200_000, 600_000] {
            for root in ["d2d4", "e2e4"] {
                #expect(requests.contains("go nodes \(budget) searchmoves \(root)"))
            }
        }
        _ = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: ["g1f3", "g8f6", "f3g1", "f6g8"], move: "d2d4")
        let after = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(after.count == 12)
        _ = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4", refresh: true)
        let refreshed = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(refreshed.count == 18)
    }

    private func reviewFixture() throws -> URL {
        try fixture("""
            if test "$line" = "go infinite"; then
                echo 'info depth 1'
                read -r stop
                echo 'bestmove e2e4'
            else
                echo 1 >> "$0.log"
                case "$line" in
                    *searchmoves*d2d4) root=d2d4; score='-300 wdl 0 50 950' ;;
                    *) root=e2e4; score='100 wdl 600 400 0' ;;
                esac
                echo "info depth 12 score cp $score nodes 2000 pv $root e7e5"
                echo "bestmove $root"
            fi
        """).resolvingSymlinksInPath()
    }

    @MainActor @Test func checkingAnOpponentMoveSavesFreshLinesWithoutCreatingPlayerResults() async throws {
        let file = try reviewFixture()
        let log = file.appendingPathExtension("log")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            for url in [file, log] { try? FileManager.default.removeItem(at: url) }
        }
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.d4 e5 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        try await engine.connect(file)
        try await library.checkMove(0, in: item, using: engine)
        let requests = try String(contentsOf: log, encoding: .utf8)
        try #require(!requests.isEmpty)
        try await library.checkMove(0, in: item, using: engine)
        #expect(try String(contentsOf: log, encoding: .utf8) == requests + requests)
        let job = try #require(library.analyses[item.id])
        let result = try #require(job.reportMove(at: 0)?.assessment)
        #expect(result.bestLine == ["e2e4", "e7e5"] && result.playedLine == ["d2d4", "e7e5"])
        #expect(result.replayComparison(mover: .white) == "+1.0 → -3.0")
        #expect(result.replayComparison(mover: .black) == "-1.0 → +3.0")
        #expect(job.earlier?[0]?.count == 1 && job.results.isEmpty)
        #expect(job.validate(in: item))
        #expect(!GameReport(item: item, analysis: job).canPractice(0, item: item))
    }

    private func reviewDecision(_ history: String) throws -> Decision {
        let pgn = Data("\(history) 3.e4 e5 1-0".utf8)
        let game = try #require(PGN.parse(pgn).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        return try #require(Decision(.game(item.id, 4), library: [item]))
    }

    @MainActor @Test func repeatReviewMissRequiresTheSameHistory() async throws {
        let file = try reviewFixture()
        let log = file.appendingPathExtension("log")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            for url in [file, log] { try? FileManager.default.removeItem(at: url) }
        }
        try await engine.connect(file)
        let first = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        let other = try reviewDecision("1.Nc3 Nc6 2.Nb1 Nb8")
        #expect(first.position.fen == other.position.fen && first.prefix != other.prefix)
        let move = try #require(first.position.parse("d4"))
        let miss = try await engine.checkReview(nil, decision: first, move: move)
        #expect(miss.stable && miss.grade == .miss)
        let searches = try String(contentsOf: log, encoding: .utf8)
        #expect(!searches.isEmpty)
        let repeated = try await engine.checkReview(nil, decision: first, move: move)
        #expect(repeated == miss)
        #expect(try String(contentsOf: log, encoding: .utf8) == searches)
        _ = try await engine.checkReview(nil, decision: other, move: move)
        #expect(try String(contentsOf: log, encoding: .utf8) == searches + searches)
    }

    @Test func humanChanceBandsAndDisagreement() async throws {
        for (first, second, verdict) in [
            (60, 60, "Sound choice"), (110, 110, "Sound choice"),
            (111, 111, "Better move available"), (111, 110, "Worth reviewing")
        ] {
            let file = try fixture("""
                case "$line" in
                    *searchmoves*d2d4) root=d2d4; gap=0 ;;
                    *600000*) root=e2e4; gap=\(second) ;;
                    *) root=e2e4; gap=\(first) ;;
                esac
                echo "info depth 10 score cp $gap wdl $gap $((1000-gap)) 0 pv $root"
                echo "bestmove $root"
            """)
            defer { try? FileManager.default.removeItem(at: file) }
            let result = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4")
            #expect(result.verdict == verdict)
            #expect(result.stable == (verdict != "Worth reviewing"))
        }
    }

    private func trainingFixture(agree: Bool, loss: Int = 180) throws -> URL {
        // Both budgets use identical WDL values, even for a large centipawn loss.
        // When they disagree on the best move, the earlier check prefers c4.
        try fixture("""
            case "$line" in
                "go nodes 20000") root=\(agree ? "e2e4" : "c2c4"); score=0 ;;
                *searchmoves*d2d4) root=d2d4; score=-\(loss) ;;
                *600000*searchmoves*c2c4) root=c2c4; score=-20 ;;
                *searchmoves*c2c4) root=c2c4; score=20 ;;
                *) root=e2e4; score=0 ;;
            esac
            case "$line" in *600000*) reply=d7d5 ;; *) reply=e7e5 ;; esac
            echo "info depth 12 score cp $score wdl 0 1000 0 pv $root $reply"
            echo "bestmove $root"
        """)
    }

    @Test(arguments: [true, false])
    func trainingOnlyMissKeepsAgreedReviewLinesForEitherSide(agree: Bool) async throws {
        let file = try trainingFixture(agree: agree)
        defer { try? FileManager.default.removeItem(at: file) }
        let game = try #require(PGN.parse(Data("1.d4 d5 1/2-1/2".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let mine = try await EngineAnalysis.review(executable: file, decision: decision, verify: {})
        let theirs = try await EngineAnalysis.reviewReply(executable: file, game: game, at: 0, worker: EngineWorker())
        for result in [mine, theirs] {
            #expect(result.trainingGrade == .miss && !result.stable && result.grade == nil)
            #expect(result.bestLine == ["e2e4", "d7d5"])
            #expect(result.playedLine == ["d2d4", "d7d5"])
            let earlier = SearchWitness(discovery: "e2e4", best: ["e2e4", "e7e5"], played: ["d2d4", "e7e5"])
            #expect(result.witness == (agree ? earlier : nil))
            #expect(!decision.acceptsReview(result))
        }
        var job = GameAnalysis(item)
        try job.record(.init(assessment: mine, engine: "Fixture", checked: .now), at: 0, in: item)
        let review = GameReport(item: item, analysis: job)
        #expect(review.turningPoints == [0] && review.canPractice(0, item: item) == agree)
        #expect(!PersonalPuzzles.candidate(decision.exercise, item: item, job: job))
        let other = LibraryGame(game: game, side: .black, imported: .distantPast)
        var report = GameAnalysis(other)
        try report.recordReply(.init(assessment: theirs, engine: "Fixture", checked: .now), at: 0, in: other)
        #expect(report.reportMove(at: 0)?.assessment == theirs)
    }

    private func oldReviews(_ item: LibraryGame) throws -> GameAnalysis {
        let game = item.game
        var job = GameAnalysis(item)
        func legacy(_ ply: Int, best: String, miss: Bool = true, paired: Bool = false) throws {
            let played = game.moves[ply].uci
            let top = try #require(SearchLine("info depth 12 score cp 0 wdl 0 1000 0 pv \(best)"))
            let move = try #require(SearchLine("info depth 12 score cp \(miss ? -180 : -20) wdl 0 1000 0 pv \(played)"))
            let pair = ReviewStanding(Comparison(best: top, played: move, practiceTolerance: false))
            var result = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "", stable: false,
                scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 1000, agreed: true),
                reviewEvidence: .init(early: pair, late: pair, playedWasBest: false))
            if paired { result.witness = SearchWitness(discovery: best, best: [best], played: [played]) }
            let review = ReviewedMove(assessment: result, engine: "Old remote", checked: .distantPast)
            let data = try JSONEncoder().encode(review)
            var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["witnessCheck"] = nil
            let old = try JSONDecoder().decode(ReviewedMove.self, from: JSONSerialization.data(withJSONObject: json))
            if item.side == game.positions[ply].turn {
                try job.record(old, at: ply, in: item)
            } else {
                try job.recordReply(old, at: ply, in: item)
            }
        }
        try legacy(0, best: "e2e4")
        try legacy(1, best: "g8f6", miss: false)
        try legacy(2, best: "g1f3", paired: true)
        return job
    }

    @Test func failedWitnessCheckKeepsTheReviewAndDoesNotRepeat() throws {
        let game = try #require(PGN.parse(Data("1.d4 d5 2.c4 e6 1/2-1/2".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = try oldReviews(item)
        let old = try #require(job.results[0])
        #expect(job.needsWitnessCheck(at: 0))
        job.markWitnessCheckFailed(at: 0)
        let saved = try JSONDecoder().decode(GameAnalysis.self, from: JSONEncoder().encode(job))
        #expect(!saved.needsWitnessCheck(at: 0))
        #expect(saved.results[0]?.assessment == old.assessment && saved.results[0]?.checked == old.checked)
        #expect(saved.earlier == nil)
    }

    @MainActor @Test(arguments: [true, false])
    func missingWitnessRechecksOnlyOldMissAndSurvivesRestart(player: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("Library.sqlite")
        let fixture = try trainingFixture(agree: player, loss: player ? 20 : 180)
        let engine = LocalEngine()
        let pool = AnalysisPool()
        defer {
            pool.stop()
            engine.disconnect()
            try? FileManager.default.removeItem(at: fixture)
            try? FileManager.default.removeItem(at: folder)
        }
        try await engine.connect(fixture)
        // No castling rights, so the book badge cannot hide a changed evaluation.
        let game = try #require(PGN.parse(Data("""
        [SetUp "1"]
        [FEN "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w - - 0 1"]

        1.d4 d5 2.c4 e6 3.Nc3 Nf6 1/2-1/2
        """.utf8)).games.first)
        let item = LibraryGame(game: game, side: player ? .white : .black, imported: .distantPast)
        let key = Exercise.game(item.id, 0)
        let job = try oldReviews(item)
        var practice = Practice()
        if player {
            practice.start(items: [key], minutes: 5)
            let answered = practice.submit(game.moves[0], library: [item], analyses: [item.id: job])
            try #require(answered)
            practice.finish()
            practice.scheduleReview(key, days: 5)
        }
        let store = try LocalStore(file: file)
        try store.save(adding: [item.record], practice: JSONEncoder().encode(practice), revision: 0, analyses: [job])
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.problem == nil && !library.hasQueuedAnalysis)
        func update(_ library: Library, idle: Bool = true) async {
            await pool.update(library: library, engine: engine, hold: nil, puzzles: false, mixed: false,
                              episodes: false, recheckWitnesses: idle)
        }
        await update(library, idle: false)
        #expect(pool.running.isEmpty)
        await update(library)
        let cancelled = try #require(pool.running[0])
        pool.stopWitnessChecks()
        await cancelled.task.value
        #expect(library.analyses[item.id]?.needsWitnessCheck(at: 0) == true)
        library.edit { $0.start(items: [.game(item.id, item.playerPlies[1])], minutes: 5) }
        await update(library)
        #expect(pool.running.isEmpty)
        library.edit { $0.finish() }

        let resumed = Library()
        await resumed.open(file: file)
        await update(resumed)
        let work = try #require(pool.running[0])
        #expect(work.kind == .witness && work.ticket.ply == 0 && pool.running.count == 1)
        await work.task.value
        let done = Library()
        await done.open(file: file)
        let saved = try #require(done.analyses[item.id])
        let result = try #require(saved.reportMove(at: 0))
        #expect(result.engine == engine.name)
        #expect(saved.earlier?.count == 1 && saved.earlier?[0]?.count == 1)
        #expect(saved.earlier?[0]?.first?.engine == "Old remote")
        #expect(game.quality(at: 0, analysis: job) == .mistake)
        #expect(game.quality(at: 0, analysis: saved) == .mistake)
        #expect(saved.results.keys.sorted() == job.results.keys.sorted())
        #expect(result.assessment.trainingGrade == (player ? .sound : .miss))
        if player {
            #expect(done.practice.attempts == practice.attempts)
            #expect(done.practice.dueDate(key) == practice.dueDate(key))
        } else {
            #expect(result.assessment.witness == nil && saved.results[0] == nil)
        }
        await update(done)
        #expect(pool.running.isEmpty && !done.hasQueuedAnalysis)
    }

    @Test func puzzleAlternativesUseSavedCandidateAndSameHumanThreshold() async throws {
        for (gap, cp, grade) in [(200, 45, Assessment.Grade.sound), (201, 45, .sound), (80, 120, .miss), (80, 0, nil)] {
            let file = try fixture("""
                echo "$line" >> "$0.log"
                case "$line" in
                    *searchmoves*d2d4) root=d2d4; gap=0; cp=0 ;;
                    *) root=e2e4; gap=\(gap); cp=\(cp)
                       if [ "$cp" = 0 ]; then
                           case "$line" in *600000*) cp=120 ;; *) cp=45 ;; esac
                       fi ;;
                esac
                echo "info depth 10 score cp $cp wdl $gap $((1000-gap)) 0 pv $root"
                echo "bestmove $root"
            """)
            let log = file.appendingPathExtension("log")
            defer {
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: log)
            }
            let result = try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [],
                                                        move: "d2d4", puzzleSolution: "e2e4")
            #expect(result.grade == grade && result.stable == (grade != nil))
            let searches = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            #expect(searches.count == (grade == nil ? 6 : 4))
            #expect(searches.allSatisfy { $0.contains("searchmoves") })
            if grade == .sound {
                #expect(result.verdict == "Good alternative")
                let ordinary = try await EngineAnalysis.check(executable: file, initialFEN: initial,
                                                              prefix: [], move: "d2d4")
                #expect(ordinary.grade == grade)
            }
        }
    }

    @Test(arguments: [false, true])
    func deeperPuzzleCheckRetainsBothRootsAtTheSharedBudget(parallel: Bool) async throws {
        let file = try fixture("""
            echo "$line" >> "$0.log"
            root=${line##* }
            case "$line" in
                "go nodes 200000 searchmoves e2e4") cp=160 ;;
                "go nodes 600000 searchmoves e2e4") cp=25 ;;
                "go nodes 1200000 searchmoves e2e4") cp=30 ;;
                "go nodes 200000 searchmoves d2d4") cp=0 ;;
                "go nodes 200000 searchmoves g1f3") cp=150 ;;
                *d2d4) cp=150 ;;
                *) cp=-150 ;;
            esac
            echo "info depth 12 score cp $cp wdl 0 1000 0 pv $root e7e5"
            echo "bestmove $root"
        """)
        let log = file.appendingPathExtension("log")
        defer {
            for url in [file, log] { try? FileManager.default.removeItem(at: url) }
        }
        let cache = EngineAnalysis.Cache()
        let worker = EngineWorker(), helper = parallel ? EngineWorker() : nil
        func check(_ move: String, refresh: Bool = false) async throws -> Assessment {
            try await EngineAnalysis.grade(executable: file, initialFEN: initial, prefix: [], move: move,
                                           refresh: refresh, puzzleSolution: "e2e4", worker: worker,
                                           cache: cache, puzzleWorker: helper)
        }
        func commands() throws -> [String] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        func searches(_ move: String) -> [String] {
            [200_000, 600_000, 1_200_000].map { "go nodes \($0) searchmoves \(move)" }
        }

        // d4 overtakes the saved move at 600k. Its score must never become e4's.
        let first = try await check("d2d4")
        #expect(first.grade == .sound && first.best == "d2d4")
        #expect(first.comparisonBudgets == [600_000, 1_200_000])
        #expect(try commands().sorted() == (searches("d2d4") + searches("e2e4")).sorted())
        let key = try EngineAnalysis.request(file, initial, [], "d2d4", puzzleSolution: "e2e4")
        let pair = try #require(await cache.solution(for: key, budgets: [600_000, 1_200_000]))
        #expect(pair.map(\.centipawns) == [25, 30])
        let second = try await check("g1f3")
        #expect(second.grade == .miss && second.best == "e2e4")
        #expect(try commands().dropFirst(6).sorted() == searches("g1f3").sorted())
        #expect(try await check("g1f3", refresh: true) == second)
        #expect(try commands().dropFirst(9).sorted() == (searches("g1f3") + searches("e2e4")).sorted())
    }

    @Test func puzzleReusesOnlyTheCheckedSolutionPair() async throws {
        let file = try fixture("""
            echo "$line" >> "$0.log"
            root=${line##* }
            case "$root" in
                e2e4) cp=150 ;;
                d2d4) cp=200 ;;
                *) cp=0 ;;
            esac
            echo "info depth 10 score cp $cp wdl 0 1000 0 pv $root e7e5"
            echo "bestmove $root"
        """)
        let log = file.appendingPathExtension("log")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: log)
        }
        func check(_ move: String, solution: String = "e2e4", prefix: [String] = [],
                   refresh: Bool = false) async throws -> Assessment {
            try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: prefix,
                                           move: move, refresh: refresh, puzzleSolution: solution)
        }
        func searches() throws -> [Substring] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        }

        // The submitted move can outrank the reference. Cache the actual reference.
        #expect(try await check("d2d4").best == "d2d4")
        #expect(try searches().count == 4)
        let second = try await check("g1f3")
        #expect(second.best == "e2e4" && second.grade == .miss)
        #expect(try searches().dropFirst(4) == ["go nodes 200000 searchmoves g1f3", "go nodes 600000 searchmoves g1f3"])
        #expect(try await check("g1f3", refresh: true) == second)
        _ = try await check("c2c4", solution: "d2d4")
        _ = try await check("b1c3", prefix: ["g1f3", "g8f6", "f3g1", "f6g8"])
        #expect(try searches().count == 18)
    }

    @Test(arguments: [false, true])
    func puzzleReplyUsesBothBudgetsAtTheMissedTurn(split: Bool) async throws {
        let file = try fixture("""
            case "$line" in
                *d2f3) root=d2f3; pv="g7g6"; score="cp 0 wdl 0 1000 0" ;;
                *) root=a2a3; pv="d8d2 h2h3 g7g6 f1e1 f8g7 e1f1 f7f6"
                   if [ "\(split)" = true ]; then
                       case "$line" in *200000*) pv="a7a6" ;; esac
                   fi
                   score="cp -380 wdl 0 0 1000" ;;
            esac
            echo "info depth 15 score $score pv $root $pv"
            echo "bestmove $root"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        let fen = "3r2k1/p4ppp/8/8/8/8/P2N3P/6K1 w - - 0 1"
        let prefix = ["g1f1", "g8f8"]
        let root = try Position(fen: fen)
        let line = try LabLine(initialFEN: fen, prefix: prefix)
        let move = try #require(line.board.parse("a3"))
        let reply = try #require(line.board.playing(move).parse("Rxd2"))
        let check = try await EngineAnalysis.check(executable: file, initialFEN: fen, prefix: prefix,
                                                   move: move.uci, puzzleSolution: "d2f3")
        #expect(check.stable && check.grade == .miss && check.witness == nil)
        let expected: PracticeReplyEvidence? = split ? nil : .capture(reply)
        #expect(check.practiceReply(at: line, prefix: [], move: move) == expected)
        let moves = prefix + ["d2f3"]
        let plan = try #require(PuzzlePlan(root: root, best: moves, earlier: moves))
        var run = PuzzleRun(line: moves, ply: 2)
        _ = run.accept(move)
        let result = PuzzleResult(run: run, plan: plan, root: root, retry: false)
        let saved = try #require(result.assessment(check, root: root))
        let restored = try JSONDecoder().decode(Assessment.self, from: JSONEncoder().encode(saved))
        #expect(restored.practiceReply(at: line, prefix: prefix, move: move) == expected)
        #expect(restored.practiceReply(at: line, prefix: [], move: move) == nil)
        #expect(restored.witness == nil)
    }

    private func puzzleFixture(network: String? = nil) throws -> URL {
        try fixture("""
            if test "$line" = "go infinite"; then
                echo 'info depth 1'
                read -r stop
                echo 'bestmove e2e4'
            else
                echo "$$ $line" >> "$0.log"
                root=${line##* }
                case "$line" in
                    *600000*) if test -f "$0.block"; then
                        : > "$0.$root"
                        read -r stop
                        echo "$stop" > "$0.$root"
                    fi ;;
                esac
                case "$root" in
                    e2e4) score='100 wdl 600 400 0' ;;
                    *) score='-300 wdl 0 50 950' ;;
                esac
                echo "info depth 12 score cp $score nodes 2000 pv $root e7e5"
                echo "bestmove $root"
            fi
        """, network: network)
    }

    @MainActor @Test func personalPuzzlePreparesOnlyTheCurrentSolution() async throws {
        let file = try puzzleFixture()
        let log = file.appendingPathExtension("log")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            for url in [file, log] { try? FileManager.default.removeItem(at: url) }
        }
        func searches() throws -> [[Substring]] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
        }
        try await engine.connect(file)
        let decision = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        var run = PuzzleRun(line: ["g1f3", "g8f6", "e2e4"], ply: 2)
        engine.updatePool(hold: .lowPower, reduced: false)
        try await engine.preparePuzzleSolution(run, decision: decision)
        #expect(!FileManager.default.fileExists(atPath: log.path))
        engine.updatePool(hold: nil, reduced: false)
        try await engine.preparePuzzleSolution(run, decision: decision)
        try await engine.preparePuzzleSolution(run, decision: decision)
        let prepared = try searches()
        #expect(prepared.map { $0[3] } == ["200000", "600000"])
        #expect(prepared.allSatisfy { $0.last == "e2e4" })
        let board = try #require(run.position(from: decision.position))
        let move = try #require(board.parse("d4"))
        _ = run.accept(move)
        let check = try await engine.checkPuzzle(run, decision: decision)
        #expect(check.grade == .miss && check.best == "e2e4")
        let answer = try searches().dropFirst(2)
        #expect(answer.map { $0[3] }.sorted() == ["200000", "600000"])
        #expect(answer.allSatisfy { $0.last == "d2d4" })
        if engine.workerCount > 1 { #expect(Set(answer.map { $0[0] }).count == 2) }

        // A fresh comparison must check both roots again, even with both caches populated.
        engine.updatePool(hold: nil, reduced: true)
        let fresh = try await engine.evaluate(position: board, initial: decision.initialFEN,
                                               prefix: decision.prefix + run.prefix, move: move,
                                               refresh: true, puzzleSolution: "e2e4")
        #expect(fresh == check)
        let repeated = try searches().dropFirst(4)
        #expect(repeated.compactMap { $0.last }.sorted() == ["d2d4", "d2d4", "e2e4", "e2e4"])
        #expect(Set(repeated.map { $0[0] }).count == 1)
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func interruptedPuzzleSearchNeverSeedsAPartialSolution(preparing: Bool, smallNet: Bool) async throws {
        let primary = try puzzleFixture()
        let file = smallNet ? try puzzleFixture(network: "nn-61e7af4bb97d.nnue") : primary
        let log = file.appendingPathExtension("log")
        let block = file.appendingPathExtension("block")
        let solution = file.appendingPathExtension("e2e4")
        let played = file.appendingPathExtension("d2d4")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            for url in [primary, primary.appendingPathExtension("log"), file, log, block, solution, played] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        try await engine.connect(primary)
        if smallNet { try await engine.connectSmallNet(file) { PracticeMissCache() } }
        let decision = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        let turn = PuzzleRun(line: ["e2e4"])
        var pending = turn
        _ = pending.accept(try #require(decision.position.parse("d4")))
        try Data().write(to: block)
        let task = Task {
            if preparing { try await engine.preparePuzzleSolution(turn, decision: decision) }
            else { _ = try await engine.checkPuzzle(pending, decision: decision, personal: true) }
        }
        defer { task.cancel() }
        let markers = preparing ? [solution] : engine.workerCount > 1 ? [played, solution] : [played]
        let limit = ContinuousClock.now + .seconds(3)
        while !markers.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(markers.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        for marker in markers {
            let command = try String(contentsOf: marker, encoding: .utf8)
            #expect(command == "stop\n")
        }
        #expect(engine.usesSmallNet == smallNet)
        if smallNet { #expect(!FileManager.default.fileExists(atPath: primary.appendingPathExtension("log").path)) }
        try FileManager.default.removeItem(at: block)
        try FileManager.default.removeItem(at: log)
        let check = try await engine.checkPuzzle(pending, decision: decision, personal: true)
        #expect(check.grade == .miss)
        let commands = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(commands.map { $0.drop(while: { $0 != " " }).dropFirst() }.sorted() == [
            "go nodes 200000 searchmoves d2d4", "go nodes 200000 searchmoves e2e4",
            "go nodes 600000 searchmoves d2d4", "go nodes 600000 searchmoves e2e4",
        ])
    }

    @MainActor @Test func alternatingPuzzleEnginesKeepTheirForegroundProcesses() async throws {
        let full = try puzzleFixture()
        let small = try puzzleFixture(network: "nn-61e7af4bb97d.nnue")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            for file in [full, small] {
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: file.appendingPathExtension("log"))
            }
        }
        try await engine.connect(full)
        try await engine.connectSmallNet(small) { PracticeMissCache() }
        let decision = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        func submit(_ move: String, personal: Bool) async throws -> Set<String> {
            let log = (personal ? small : full).appendingPathExtension("log")
            var run = PuzzleRun(line: ["e2e4"])
            _ = run.accept(try #require(decision.position.parse(move)))
            let result = try await engine.checkPuzzle(run, decision: decision, personal: personal)
            #expect(result.puzzleEngine == (personal ? EngineProbe.smallNetName : nil))
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            let pids = Set(lines.map { String($0.prefix(while: { $0 != " " })) })
            #expect(pids.count == min(2, engine.workerCount))
            try FileManager.default.removeItem(at: log)
            return pids
        }
        let primary = try await submit("d4", personal: false)
        let helper = try await submit("d4", personal: true)
        #expect(primary.isDisjoint(with: helper))
        #expect(try await submit("c4", personal: false) == primary)
        #expect(try await submit("c4", personal: true) == helper)
    }

    @Test func illegalEarlyPuzzleLineCannotSeedAnotherComparison() async throws {
        let file = try fixture("""
            root=${line##* }
            case "$line" in
                *200000*e2e4) reply=e2e3 ;;
                *) reply=e7e5 ;;
            esac
            echo "info depth 10 score cp 0 wdl 0 1000 0 pv $root $reply"
            echo "bestmove $root"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        for move in ["d2d4", "g1f3"] {
            await #expect(throws: EngineProbe.Failure.invalidResponse) {
                try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [],
                                               move: move, puzzleSolution: "e2e4")
            }
        }
    }

    @Test func rejectsMalformedResponses() async throws {
        for record in [
            "info depth 8 score cp -20 lowerbound wdl 10 950 40 pv e2e4",
            "info depth 8 score cp -20 wdl 999 999 40 pv e2e4",
            "info depth 8 score cp -20 wdl 10 950 40 pv e2e4 illegal",
            "info depth 8 score cp -20 wdl 10 950 40 pv e2e4"
        ] {
            let file = try fixture("echo '\(record)'; echo 'bestmove e2e4'")
            defer { try? FileManager.default.removeItem(at: file) }
            // The last fixture ignores searchmoves, so even though its first line parses it must fail.
            await #expect(throws: EngineProbe.Failure.invalidResponse) {
                try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4")
            }
        }
    }

    @Test func refusesCommandInjection() async {
        let file = URL(fileURLWithPath: "/missing")
        await #expect(throws: EngineProbe.Failure.invalidRequest) {
            try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: ["e2e4\nquit"], move: "e7e5")
        }
        await #expect(throws: EngineProbe.Failure.invalidRequest) {
            try await EngineAnalysis.check(executable: file, initialFEN: initial + "\nquit", prefix: [], move: "e2e4")
        }
    }

    @Test func survivesEngineExitDuringSearch() async throws {
        let file = try fixture("exit 2")
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await EngineAnalysis.check(executable: file, initialFEN: initial, prefix: [], move: "d2d4")
        }
    }

    private var trapBoard: Position {
        get throws {
            try LabLine(initialFEN: initial, prefix: [
                "e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "f8c5", "d2d3", "g8f6", "b5c6", "d7c6"
            ]).board
        }
    }

    @Test(arguments: [
        (300, -100, 100, "d8d4", ThreatVerdict.trap("Nxe5 runs into Qd4")),
        (300, -100, 100, "", .unavailable), // Missing reply.
        (300, -100, 150, "d8d4", .win),     // Capturing beats a pass.
        (-50, -100, 10, "d8d4", .win),      // Below the mistake threshold.
        (900, 310, -400, "d8d4", .win)      // Both searches retain a clear win.
    ])
    func threatRequiresAMistakeAndNoGainOverPassing(best: Int, capture: Int, opponent: Int,
                                                    reply: String, expected: ThreatVerdict) async throws {
        let file = try fixture("""
            case "$line" in
                *searchmoves*f3e5) score=\(capture); pv="f3e5 \(reply)"; checked=1 ;;
                *searchmoves*) score=\(best); pv=e1g1 ;;
                *)
                    if [ "$checked" = 1 ]; then score=\(opponent); pv=d8e7
                    else score=\(best); pv=e1g1; fi ;;
            esac
            echo "info depth 12 score cp $score wdl 0 1000 0 pv $pv"
            echo "bestmove ${pv%% *}"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        let board = try trapBoard
        let move = try #require(board.parse("Nxe5"))
        let results = try await MixedSearch.traps(file, board: board, captures: [move], worker: EngineWorker())
        #expect(results[move] == expected)
    }

    @Test func threatInCheckCannotUseAnIllegalPassAsEvidence() async throws {
        let file = try fixture("""
            case "$line" in
                *searchmoves*e1e2) score=-300; pv="e1e2 d4c3" ;;
                *) score=0; pv=c2e2 ;;
            esac
            echo "info depth 12 score cp $score wdl 0 1000 0 pv $pv"
            echo "bestmove ${pv%% *}"
        """)
        defer { try? FileManager.default.removeItem(at: file) }
        let board = try Position(fen: "7k/8/8/8/3p4/2R5/2R1r3/4K3 w - - 0 1")
        let king = try #require(board.parse("Kxe2"))
        let rook = try #require(board.parse("Rxe2"))
        let results = try await MixedSearch.traps(file, board: board, captures: [king, rook], worker: EngineWorker())
        #expect(results == [king: .unavailable, rook: .win])
    }

    @MainActor @Test func threatChecksSkipQuickStepsAndReuseOnlyThisConnection() async throws {
        // Count actual UCI searches, excluding the handshake on each connection.
        let file = try fixture("""
            if [ "$line" != 'go infinite' ] && [ -z "$searched" ]; then
                echo search >> "$0.search"
                searched=1
            fi
            echo "info depth 12 score cp 300 wdl 1000 0 0 pv d4c3"
            echo "bestmove d4c3"
        """)
        let marker = file.appendingPathExtension("search")
        let engine = LocalEngine()
        defer {
            engine.disconnect()
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: marker)
        }
        try await engine.connect(file)
        let start = try Position(fen: "k3r3/8/8/8/3p4/2R5/P3N3/4K3 b - - 0 1")
        let capture = try #require(start.parse("d4c3"))
        let boards = try LabLine(initialFEN: start.fen, prefix: ["a8b8", "a2a3", "b8a8", "a3a4"]).boards
        for board in boards.dropLast() {
            let step = Task { try await engine.checkThreats(board, moves: [capture]) }
            try await Task.sleep(for: .milliseconds(40))
            step.cancel()
            await #expect(throws: CancellationError.self) { try await step.value }
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))

        func check(_ board: Position, searches: Int) async throws {
            let results = try await engine.checkThreats(board, moves: [capture])
            #expect(results == [capture: .win])
            #expect(try String(contentsOf: marker, encoding: .utf8) == String(repeating: "search\n", count: searches))
        }
        try await check(boards[4], searches: 1)
        try await check(start, searches: 2)
        try await check(boards[4], searches: 2)
        try await engine.connect(file)
        try await check(boards[4], searches: 3)
        engine.disconnect()
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await engine.checkThreats(boards[4], moves: [capture])
        }
        try await engine.connect(file)
        try await check(boards[4], searches: 4)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishChecksThreatsForEitherTurnAndKeepsAFreeRook() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        defer { engine.disconnect() }
        let board = try trapBoard
        let take = try #require(board.parse("Nxe5"))
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await engine.checkThreats(board, moves: [take])
        }
        try await engine.connect(URL(fileURLWithPath: binary))
        let other = try #require(board.afterPass)
        for root in [board, other] {
            let captures = ThreatMap(root).candidates.map(\.move)
            try #require(captures.contains(take))
            let verdicts = try await engine.checkThreats(root, moves: captures)
            #expect(verdicts[take] == .trap("Nxe5 runs into Qd4"))
        }
        let free = try Position(fen: "k3r3/8/8/8/3p4/2R5/4N3/4K3 b - - 0 1")
        let captures = ThreatMap(free).candidates.map(\.move)
        try #require(captures.map(\.uci) == ["d4c3"])
        let verdicts = try await engine.checkThreats(free, moves: captures)
        #expect(verdicts[captures[0]] == .win)
    }

    @MainActor @Test func whyNotLeavingMidSearchCancelsWithoutAnAnswer() async throws {
        let file = try fixture("""
            echo 'info depth 1 score cp 30 wdl 40 950 10 pv e2e4 e7e5'
            if test "$line" != 'go infinite'; then : > "$0.search"; fi
            read -r stop
            echo 'bestmove e2e4'
        """)
        let marker = file.appendingPathExtension("search")
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let engine = LocalEngine(preferences: defaults)
        defer {
            engine.disconnect()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: marker)
        }
        try await engine.connect(file)
        let line = try LabLine(start: Position())
        let best = try #require(line.board.parse("e2e4"))
        let move = try #require(line.board.parse("d2d4"))
        let search = Task { try await engine.whyNot(line, move: move, best: best) }
        defer { search.cancel() }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        search.cancel()
        await #expect(throws: CancellationError.self) { try await search.value }
        #expect(engine.url != nil)
    }

    @Test @MainActor func idleExpiryTerminatesTheProcessAndReuseCancelsExpiry() async throws {
        let file = try fixture("""
            echo $$ > "$0.pid"
            echo 'info depth 10 score cp 2 wdl 1 998 1 pv e2e4'
            echo 'bestmove e2e4'
        """)
        let marker = file.appendingPathExtension("pid")
        defer {
            try? FileManager.default.removeItem(at: marker)
            try? FileManager.default.removeItem(at: file)
        }
        let pool = AnalysisWorkers(limit: 1, idleTimeout: .milliseconds(150))
        func search(_ worker: EngineWorker) async throws -> Int32 {
            _ = try await EngineAnalysis.grade(executable: file, initialFEN: initial, prefix: [],
                                                move: "e2e4", refresh: true, worker: worker)
            let text = try String(contentsOf: marker, encoding: .utf8)
            return try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let pid = try await pool.run(.routine) { try await search($0) }
        try await pool.run(.requested) { worker in
            // Keep this reservation across the original deadline.
            try await Task.sleep(for: .milliseconds(250))
            #expect(try await search(worker) == pid)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(pid, 0) == -1)
        #expect(try await pool.run(.routine) { try await search($0) } != pid)
    }

    @Test func cancelAndRestart() async throws {
        let worker = EngineWorker()
        let cycles = ProcessInfo.processInfo.environment["ENGINE_STRESS"] == "1" ? 100 : 1
        let file = try fixture("""
            echo $$ >> "$0.pids"
            if test -f "$0.search"; then
                echo 'info depth 12 score cp 20 wdl 40 950 10 nodes 2000 pv e2e4 e7e5'
                echo 'bestmove e2e4'
            else
                echo 'info depth 12 score cp 20 wdl 40 950 10 nodes 2000 pv d2d4 d7d5'
                : > "$0.search"
                read -r stop
                echo 'bestmove d2d4'
            fi
        """)
        let log = file.appendingPathExtension("pids")
        let marker = file.appendingPathExtension("search")
        defer {
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: marker)
        }
        for cycle in 0..<cycles {
            // Different fullmove counters keep every new request out of the result cache.
            let fen = String(initial.dropLast(1)) + String(cycle + 1)
            let check = Task {
                try await EngineAnalysis.grade(executable: file, initialFEN: fen, prefix: [], move: "e2e4", worker: worker)
            }
            defer { check.cancel() }
            let limit = ContinuousClock.now + .seconds(3)
            while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(5))
            }
            if !FileManager.default.fileExists(atPath: marker.path) {
                check.cancel()
                _ = try await check.value
                Issue.record("No in-flight marker at cycle \(cycle)")
                return
            }
            check.cancel()
            await #expect(throws: CancellationError.self) { try await check.value }
            let recovered = try await EngineAnalysis.grade(executable: file, initialFEN: fen, prefix: [], move: "e2e4", worker: worker)
            #expect(recovered.best == "e2e4")
            try FileManager.default.removeItem(at: marker)
        }
        let pids = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(Set(pids).count == 1)
    }

    @Test func discardsUnresponsiveProcessAfterCancelledSearch() async throws {
        let file = try fixture("""
            if ! test -f "$0.search"; then
                : > "$0.search"
                read -r stop
                exit 1
            fi
            echo 'info depth 10 score cp 2 wdl 1 998 1 pv e2e4'
            echo 'bestmove e2e4'
        """)
        let worker = EngineWorker()
        let marker = file.appendingPathExtension("search")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: marker)
        }
        let task = Task {
            try await EngineAnalysis.grade(executable: file, initialFEN: initial, prefix: [], move: "e2e4", worker: worker)
        }
        defer { task.cancel() }
        let limit = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let result = try await EngineAnalysis.grade(executable: file, initialFEN: initial, prefix: [], move: "e2e4", worker: worker)
        #expect(result.best == "e2e4")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishChecksBothPerspectives() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let file = URL(fileURLWithPath: path)
        let black = try await EngineAnalysis.check(
            executable: file, initialFEN: initial, prefix: ["f2f3", "e7e5", "g2g4"], move: "d8h4"
        )
        #expect(black.bestLine == ["d8h4"])
        #expect(black.playedLine == black.bestLine)
        #expect(black.verdict == "Forced mate")
        #expect(black.grade == .sound)
        #expect(black.searchProfile == AnalysisProfile(.standard))
        #expect(black.comparisonBudgets == [200_000, 600_000])
        let white = try await EngineAnalysis.check(
            executable: file, initialFEN: initial, prefix: ["f2f3", "e7e5"], move: "g2g4"
        )
        #expect(white.playedLine.prefix(2) == ["g2g4", "d8h4"])
        #expect(white.best != "g2g4")
        #expect(white.verdict == "Mate threat")
        #expect(white.grade == .miss)
        #expect(black.stable && white.stable)
    }
}

extension EngineTests {
    #if os(macOS)
    @MainActor @Test func smallNetChecksOnlyPersonalPuzzlesAndKeepsSeparateEvidence() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let full = try puzzleFixture()
        let small = try puzzleFixture(network: "nn-61e7af4bb97d.nnue")
        let directory = small.appendingPathExtension("cache")
        let connection = EngineConnection(preferences: prefs, missCacheDirectory: directory)
        let engine = connection.engine
        defer {
            connection.disconnect()
            prefs.removePersistentDomain(forName: domain)
            for file in [full, small, full.appendingPathExtension("log"), small.appendingPathExtension("log"), directory] {
                try? FileManager.default.removeItem(at: file)
            }
        }
        func count(_ file: URL) -> Int {
            (try? String(contentsOf: file.appendingPathExtension("log"), encoding: .utf8).split(separator: "\n").count) ?? 0
        }
        await connection.restore(included: full, smallNet: small) {}
        try #require(engine.usesSmallNet && engine.url == full)
        await #expect(throws: EngineProbe.Failure.wrongEngine) { try await engine.connect(small) }
        #expect(engine.url == full && engine.usesSmallNet)
        let decision = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        var run = PuzzleRun(line: ["e2e4"])
        try await engine.preparePuzzleSolution(run, decision: decision)
        #expect(count(small) == 2 && count(full) == 0)
        _ = run.accept(try #require(decision.position.parse("d4")))
        let personal = try await engine.checkPuzzle(run, decision: decision, personal: true)
        #expect(personal.grade == .miss && personal.puzzleEngine == "Stockfish 19 SmallNet")
        #expect(count(small) == 4 && count(full) == 0)
        let other = try await engine.checkPuzzle(run, decision: decision)
        #expect(other.puzzleEngine == nil && count(full) == 4)

        // Only the full engine's previously verified solution can be reused.
        try FileManager.default.removeItem(at: small)
        var another = PuzzleRun(line: ["e2e4"])
        _ = another.accept(try #require(decision.position.parse("c4")))
        let fallback = try await engine.checkPuzzle(another, decision: decision, personal: true)
        #expect(fallback.grade == .miss && fallback.puzzleEngine == "Stockfish fixture")
        #expect(!engine.usesSmallNet && count(full) == 6 && count(small) == 4)
        #expect(engine.url == full)
    }

    @MainActor @Test func rejectsWrongSmallNetAndHonorsDisconnect() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let full = try puzzleFixture(), wrong = try puzzleFixture(network: "other.nnue")
        defer {
            prefs.removePersistentDomain(forName: domain)
            for file in [full, wrong] { try? FileManager.default.removeItem(at: file) }
        }
        let connection = EngineConnection(preferences: prefs)
        await connection.restore(included: full, smallNet: wrong) {}
        #expect(connection.engine.url == full && !connection.engine.usesSmallNet)
        connection.disconnect()
        let reopened = EngineConnection(preferences: prefs)
        await reopened.restore(included: full, smallNet: wrong) { Issue.record("Checked a disconnected engine") }
        #expect(reopened.engine.url == nil && !reopened.engine.usesSmallNet)
    }
    #endif

    @MainActor @Test func interactiveCheckRunsBesideBlockedWorkerAndInvalidatesStaleMove() async throws {
        let file = try fixture("""
            if test "$line" != "go infinite" && ! test -f "$0.search"; then
                : > "$0.search"
                read -r stop
            fi
            echo 'info depth 12 score cp 20 wdl 40 950 10 nodes 2000 pv e2e4 e7e5'
            echo 'bestmove e2e4'
        """)
        let marker = file.appendingPathExtension("search")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: marker)
        }
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item], analyze: true)
        let engine = LocalEngine()
        try await engine.connect(file)
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        let background = Task { await library.analyze(ticket, using: engine) }
        defer { background.cancel() }
        let limit = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        let epoch = engine.backgroundSession
        try await library.checkMove(0, in: item, using: engine)
        #expect(epoch == engine.backgroundSession)
        background.cancel()
        await background.value
        #expect(library.analysisProblem == nil)
        #expect(library.analyses[item.id]?.results.count == 1)
        let next = try #require(library.nextAnalysis(engine: engine, hold: nil))
        #expect(next.ply == 2)
        engine.disconnect()
        await library.analyze(next, using: engine)
        #expect(library.analysisProblem == nil)
        #expect(library.analyses[item.id]?.results.count == 1)
    }
}

#if os(macOS)
extension EngineTests {
    @MainActor @Test func includedEngineFollowsPackageAndHonorsDisconnect() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let first = try reviewFixture()
        let updated = try reviewFixture()
        defer {
            prefs.removePersistentDomain(forName: domain)
            for file in [first, updated] { try? FileManager.default.removeItem(at: file) }
        }
        let source = EngineConnection(preferences: prefs)
        await source.restore(included: nil) { Issue.record("No package to verify") }
        #expect(source.engine.url == nil && source.message == nil)

        let packaged = EngineConnection(preferences: prefs)
        var checked = 0
        await packaged.restore(included: first) { checked += 1 }
        await packaged.restore(included: first) { checked += 1 }
        #expect(checked == 1 && packaged.engine.url == first)
        #expect(packaged.usingIncluded && !packaged.remembered && !packaged.engine.remoteScreening)

        let next = EngineConnection(preferences: prefs)
        await next.restore(included: updated) { checked += 1 }
        #expect(checked == 2 && next.engine.url == updated)
        next.disconnect()
        await next.approve(first, resolved: first, remember: false)
        #expect(next.engine.url == first && !next.usingIncluded)
        let after = EngineConnection(preferences: prefs)
        await after.restore(included: updated) { Issue.record("Reconnected after disconnect") }
        #expect(after.engine.url == nil && !after.remembered)

        await after.useIncluded(updated) { checked += 1 }
        #expect(after.usingIncluded && !after.remembered && checked == 3)
        let relaunched = EngineConnection(preferences: prefs)
        await relaunched.restore(included: first) { checked += 1 }
        #expect(relaunched.engine.url == first && relaunched.usingIncluded && checked == 4)
        // A failed runtime signature check can disconnect LocalEngine directly.
        relaunched.engine.disconnect()
        #expect(!relaunched.usingIncluded)
    }

    @MainActor @Test func switchingBackToIncludedOnlyReplacesSavedChoiceAfterVerification() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let selected = try reviewFixture()
        let included = try reviewFixture()
        defer {
            prefs.removePersistentDomain(forName: domain)
            for file in [selected, included] { try? FileManager.default.removeItem(at: file) }
        }
        let connection = EngineConnection(preferences: prefs)
        await connection.approve(selected, resolved: selected, remember: true)
        await connection.useIncluded(included) { throw EngineProbe.Failure.invalidFile }
        #expect(connection.message != nil && connection.remembered && connection.engine.url == selected)
        let canceled = Task {
            await connection.useIncluded(included) { withUnsafeCurrentTask { $0?.cancel() } }
        }
        await canceled.value
        #expect(!connection.checking && connection.engine.url == selected && !connection.usingIncluded)
        #expect(EngineConnection(preferences: prefs).remembered)
        await connection.useIncluded(included) {}
        #expect(connection.usingIncluded && connection.engine.url == included && connection.message == nil)
        #expect(!EngineConnection(preferences: prefs).remembered)
    }

    @MainActor @Test func savedChoiceWinsEvenIfMissing() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let selected = try reviewFixture()
        let included = try reviewFixture()
        defer {
            prefs.removePersistentDomain(forName: domain)
            for file in [selected, included] { try? FileManager.default.removeItem(at: file) }
        }
        let first = EngineConnection(preferences: prefs)
        await first.approve(selected, resolved: selected, remember: true)
        let next = EngineConnection(preferences: prefs)
        await next.restore(included: included) { Issue.record("Overrode the selected engine") }
        #expect(next.engine.url == selected && !next.usingIncluded)
        try FileManager.default.removeItem(at: selected)
        let missing = EngineConnection(preferences: prefs)
        await missing.restore(included: included) { Issue.record("Replaced a missing engine") }
        #expect(missing.engine.url == nil && missing.remembered && missing.message != nil)
    }

    @MainActor @Test func includedEngineRejectsInvalidPackageAndRetriesCanceledLaunch() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let included = try reviewFixture()
        defer {
            prefs.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: included)
        }
        let damaged = EngineConnection(preferences: prefs)
        await damaged.restore(included: nil, packaged: true) { Issue.record("Missing executable") }
        #expect(damaged.engine.url == nil && damaged.message?.contains("Reinstall") == true)
        let invalid = EngineConnection(preferences: prefs)
        await invalid.restore(included: included) {
            try await IncludedStockfish.verify(in: included)
        }
        #expect(invalid.engine.url == nil && invalid.message != nil)
        let launch = EngineConnection(preferences: prefs)
        let task = Task {
            await launch.restore(included: included) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await task.value
        #expect(launch.engine.url == nil && launch.message == nil && !launch.checking)
        await launch.restore(included: included) {}
        #expect(launch.engine.url == included && launch.usingIncluded)
    }

    @MainActor @Test func rememberedEngineReusesAMissAfterReopening() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        let file = try reviewFixture()
        let log = file.appendingPathExtension("log")
        let directory = file.appendingPathExtension("cache")
        defer {
            prefs.removePersistentDomain(forName: domain)
            for url in [file, log, directory] { try? FileManager.default.removeItem(at: url) }
        }
        let decision = try reviewDecision("1.Nf3 Nf6 2.Ng1 Ng8")
        let move = try #require(decision.position.parse("d4"))
        let miss: Assessment
        do {
            let first = EngineConnection(preferences: prefs, missCacheDirectory: directory)
            await first.approve(file, resolved: file, remember: true)
            try #require(first.remembered)
            miss = try await first.engine.checkReview(nil, decision: decision, move: move)
            #expect(miss.stable && miss.grade == .miss)
        }
        let searches = try String(contentsOf: log, encoding: .utf8)
        #expect(!searches.isEmpty)
        let reopened = EngineConnection(preferences: prefs, missCacheDirectory: directory)
        await reopened.restore()
        try #require(reopened.engine.url == file)
        let repeated = try await reopened.engine.checkReview(nil, decision: decision, move: move)
        #expect(repeated == miss)
        #expect(try String(contentsOf: log, encoding: .utf8) == searches)
    }

    @MainActor @Test func remembersOnlyApprovedExecutable() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let file = try fixture("""
            echo 'info depth 1'
            read -r stop
            echo 'bestmove e2e4'
        """).resolvingSymlinksInPath()
        let link = file.appendingPathExtension("link")
        let marker = file.appendingPathExtension("unexpected")
        let manager = FileManager.default
        defer {
            for url in [file, link, marker] { try? manager.removeItem(at: url) }
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        let first = EngineConnection(preferences: prefs)
        await first.approve(link, resolved: file, remember: false)
        #expect(first.engine.url == file)
        let once = EngineConnection(preferences: prefs)
        await once.restore()
        #expect(once.engine.url == nil)

        await first.approve(link, resolved: file, remember: true)
        let next = EngineConnection(preferences: prefs)
        await next.restore()
        #expect(next.engine.url == file)
        #expect(next.remembered)
        next.disconnect()
        let forgotten = EngineConnection(preferences: prefs)
        await forgotten.restore()
        #expect(forgotten.engine.url == nil)
        #expect(!forgotten.remembered)

        await first.approve(link, resolved: file, remember: true)
        let replacement = try fixture("touch '\(marker.path)'\nexit 1")
        defer { try? manager.removeItem(at: replacement) }
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: replacement)
        let redirected = EngineConnection(preferences: prefs)
        await redirected.restore()
        #expect(redirected.engine.url == nil && redirected.message != nil)
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        try Data(contentsOf: replacement).write(to: file)
        let changed = EngineConnection(preferences: prefs)
        await changed.restore()
        #expect(changed.engine.url == nil && changed.message != nil)
        #expect(!manager.fileExists(atPath: marker.path))
        try manager.removeItem(at: file)
        let missing = EngineConnection(preferences: prefs)
        await missing.restore()
        #expect(missing.engine.url == nil && missing.message != nil)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func restoresRealStockfishFromSavedSelection() async throws {
        let domain = "EngineTests-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let file = URL(fileURLWithPath: path)
        let initial = EngineConnection(preferences: prefs)
        await initial.approve(file, resolved: file.resolvingSymlinksInPath(), remember: true)
        try #require(initial.engine.name != nil)
        let reopened = EngineConnection(preferences: prefs)
        await reopened.restore()
        #expect(reopened.engine.name == initial.engine.name)
        #expect(reopened.engine.url == file.resolvingSymlinksInPath())
        await reopened.approve(file, resolved: file.resolvingSymlinksInPath(), remember: false)
        #expect(!reopened.remembered)
        #expect(!EngineConnection(preferences: prefs).remembered)
    }
}
#endif
