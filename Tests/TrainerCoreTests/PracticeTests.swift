import Foundation
import Testing
@testable import TrainerCore

struct PracticeTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let bytes = Data("""
    [Event "Test"]
    [White "Ada"]
    [Black "Grace"]
    [TimeControl "600+5"]
    [Result "1-0"]

    1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 1-0
    """.utf8)

    @MainActor @Test func directStartsAndResumeCheckTheExactPlyAndLeaveCalculationAlone() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(bytes).games.first)
        let item = LibraryGame(game: game, side: .white, imported: now)
        library.confirmImport([item], analyze: false)
        let checked = Exercise.game(item.id, 2), waiting = Exercise.game(item.id, 4)
        try #require(library.edit {
            $0.startThinking(mode: .calculation, clock: .untimed, games: [item], analyses: [:])
        })
        let calculation = try #require(library.practice.active)
        #expect(library.resumePractice() && library.practice.active == calculation)
        try #require(library.edit { $0.finish() })

        library.checkpoint([try confirmedPracticeAnalysis(item)])
        #expect(!library.beginDecisions([waiting], minutes: 0))
        #expect(library.practice.active == nil)
        try #require(library.beginDecisions([waiting, checked], minutes: 0))
        #expect(library.practice.active?.items == [checked])
        try #require(library.edit {
            $0.finish()
            // Simulate an unchecked standalone set saved by an older version.
            $0.scheduleReview(waiting, days: 1, now: now)
            $0.start(items: [waiting], minutes: 5)
        })
        #expect(!library.resumePractice())
        #expect(library.practice.active == nil && library.practice.attempts.isEmpty)
        #expect(library.practice.dueDate(waiting) == now.addingTimeInterval(86_400))
    }

    @Test func samplesAndLegalAlternatives() throws {
        #expect(Sample.all.count >= 10)
        #expect(Set(Sample.all.map(\.id)).count == Sample.all.count)
        var sides = Set<BoardPerspective>()
        for sample in Sample.all {
            let item = Exercise.sample(sample.id)
            let decision = try #require(Decision(item, library: []))
            sides.insert(decision.position.turn)
            let other = try #require(decision.position.legalMoves.first { $0 != decision.example })
            var practice = Practice()
            practice.start(items: [item], minutes: 10)
            let submitted = practice.submit(other, library: [])
            let duplicate = practice.submit(decision.example, library: [])
            #expect(submitted)
            #expect(!duplicate)
            #expect(practice.answer?.uci == other.uci)
            #expect(practice.attempts.count == 1)
        }
        #expect(sides.count == 2)
    }

    @Test func decisionHistoryStopsAtTheDisplayedTurn() throws {
        let game = try #require(PGN.parse(bytes).games.first)
        let entry = LibraryGame(game: game, side: .white, imported: now)
        for (exercise, ply) in [(Exercise.game(entry.id, 0), 0), (.game(entry.id, 8), 8), (.punish(entry.id, 8), 9)] {
            let decision = try #require(Decision(exercise, library: [entry]))
            #expect(decision.initialFEN == game.positions[0].fen)
            #expect(decision.prefix == game.moves.prefix(ply).map(\.uci))
            #expect(decision.position == game.positions[ply])
        }
        let sample = try #require(Decision(.sample(Sample.all[0].id), library: []))
        #expect(sample.initialFEN == sample.position.fen && sample.prefix.isEmpty)
    }

    @Test func personalQueueWaitsForAnalysisAndKeepsOriginalOrientation() throws {
        let report = PGN.parse(bytes)
        let game = try #require(report.games.first)
        let entry = LibraryGame(game: game, side: .white, imported: now)
        #expect(game.finishedAt == nil && !entry.transferEligible)
        #expect(Practice().queue(personal: true, library: [entry], minutes: 10, now: now).isEmpty)
        let analyses = [entry.id: try confirmedPracticeAnalysis(entry, at: 6)]
        let queue = Practice().queue(personal: true, library: [entry], minutes: 10, now: now, analyses: analyses)
        try #require(queue == [.game(entry.id, 6)])
        let decision = try #require(Decision(queue[0], library: [entry]))
        #expect(decision.position.turn == .white)
        #expect(decision.position.newlyAttacked(after: try #require(decision.previous)))
        #expect(entry.timeControl == "10+5")
        #expect(Decision(.game(game.id, 1), library: [entry]) == nil)
        let batch = ImportBatch(report: report, existing: [])
        #expect(batch.matching("grace", fallback: .white).first?.side == .black)
        #expect(batch.matching("unknown", fallback: .black).isEmpty)
        #expect(ImportBatch(report: report, existing: [entry]).duplicates == 1)
    }

    @MainActor @Test func endToEndReopen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("store.sqlite")
        let library = Library()
        await library.open(file: file)
        let source = dir.appendingPathComponent("import.pgn")
        try bytes.write(to: source)
        await library.reviewImport(source)
        let imported = try #require(library.pending?.games.first)
        let item = LibraryGame(game: imported, side: .black, imported: .now)
        library.confirmImport([item])
        library.checkpoint([try confirmedPracticeAnalysis(item, at: 3)])
        let started = await library.begin(personal: true, minutes: 15)
        #expect(started)
        let exercise = try #require(library.practice.active?.current)
        let decision = try #require(Decision(exercise, library: library.games))
        #expect(decision.position.turn == .black)
        library.edit { $0.submit(decision.example, library: library.games) }
        let id = try #require(library.practice.answer?.id)
        library.edit { $0.update(id) { $0.revisit = true } }
        let restored = Library()
        await restored.open(file: file)
        #expect(restored.games.first?.game.raw == bytes)
        #expect(restored.practice.answer?.id == id)
        #expect(restored.practice.reviewList == [exercise])
        restored.remove(item)
        let empty = Library()
        await empty.open(file: file)
        #expect(empty.ready)
        #expect(empty.games.isEmpty)
        #expect(empty.practice.attempts.isEmpty)
        #expect(empty.practice.active == nil)
    }
}

extension PracticeTests {
    @Test func staleOrIllegalOutputCannotChangeNextAnswer() throws {
        var history = Practice()
        let items = Sample.all.prefix(2).map { Exercise.sample($0.id) }
        history.start(items: items, minutes: 10)
        let first = try #require(Decision(items[0], library: []))
        history.submit(first.example, library: [])
        let firstID = try #require(history.answer?.id)
        history.advance()
        let second = try #require(Decision(items[1], library: []))
        history.submit(second.example, library: [])
        let move = first.example.uci
        func assessment(_ pv: [String]) -> Assessment {
            Assessment(best: move, bestLine: pv, playedLine: [move], verdict: "Sample", detail: "", stable: true)
        }
        history.record(assessment([move, move]), for: firstID, library: [])
        #expect(history.attempts[0].assessment == nil)
        history.record(assessment([move]), for: firstID, library: [])
        #expect(history.attempts[0].assessment != nil)
        #expect(history.answer?.assessment == nil)
    }

    @Test func sampleSetSizesAndNovelty() {
        var practice = Practice()
        let first = practice.queue(personal: false, library: [], minutes: 10)
        #expect(first.count == 6)
        #expect(practice.queue(personal: false, library: [], minutes: 15).count == 9)
        practice.start(items: first, minutes: 10)
        for exercise in first {
            guard let decision = Decision(exercise, library: []) else {
                Issue.record("Missing sample")
                return
            }
            practice.submit(decision.example, library: [])
            practice.advance()
        }
        #expect(practice.active?.current == nil)
        practice.finish()
        let second = practice.queue(personal: false, library: [], minutes: 10)
        #expect(Set(first).isDisjoint(with: second))
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func checkEverySampleWithRealEngine() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path).resolvingSymlinksInPath())
        #expect(engine.name?.hasPrefix("Stockfish") == true)
        for sample in Sample.all {
            let decision = try #require(Decision(.sample(sample.id), library: []))
            let result = try await engine.evaluate(position: decision.position, initial: decision.initialFEN,
                                                   prefix: decision.prefix, move: decision.example)
            #expect(decision.validate(result, for: decision.example))
            #expect(result.verdict != "Mate threat")
        }
        engine.disconnect()
        #expect(engine.url == nil)
    }
}

extension PracticeTests {
    @Test func spacedReviewWaitsAndCanBeRetired() throws {
        let item = Exercise.sample("sample-01")
        let decision = try #require(Decision(item, library: []))
        var history = Practice()
        var date = now
        for interval in [1, 3, 7, 14, 30] {
            history.start(items: [item], minutes: 10)
            history.submit(decision.example, library: [], now: date)
            let attempt = try #require(history.answer)
            if interval > 1 {
                #expect(history.longerInterval(for: attempt) == interval)
            }
            history.update(attempt.id) {
                $0.revisit = true
                $0.intervalDays = interval
            }
            history.finish()
            date.addTimeInterval(Double(interval * 86400))
            let early = date.addingTimeInterval(-1)
            #expect(history.due(at: early).isEmpty)
            #expect(!history.queue(personal: false, library: [], minutes: 10, now: early).contains(item))
            #expect(history.due(at: date) == [item])
            #expect(history.queue(personal: false, library: [], minutes: 10, now: date).contains(item))
        }
        history.start(items: [item], minutes: 10)
        history.submit(decision.example, library: [], now: date)
        let finalID = try #require(history.answer?.id)
        history.update(finalID) { $0.revisit = false }
        #expect(history.reviewList.isEmpty)
    }
}

extension PracticeTests {
    @Test func attemptKeepsFlatJSONAndCopiesIndependently() throws {
        // Encoded with the original stored properties before copy-on-write storage.
        let json = Data("""
        {"activeSeconds":5,"assessment":{"best":"g1f3","bestLine":["g1f3"],"detail":"","grade":"sound",
        "playedLine":["g1f3"],"stable":true,"verdict":"Synthetic"},"exercise":{"game":{"_0":"synthetic","_1":2}},
        "id":"00000000-0000-0000-0000-000000000001","intervalDays":3,"manualOverride":false,
        "puzzleSet":"00000000-0000-0000-0000-000000000002","reflection":"Repeat","revisit":true,
        "san":"Nf3","submitted":86400,"uci":"g1f3","wasDueReview":true}
        """.utf8)
        let original = try JSONDecoder().decode(Attempt.self, from: json)
        let encoded = try JSONEncoder().encode(original)
        let saved = try #require(JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
        let legacy = try #require(JSONSerialization.jsonObject(with: json) as? NSDictionary)
        #expect(saved == legacy)
        var copy = original
        copy.assessment?.grade = .miss
        #expect(original.score == .sound && copy.score == .miss)
        #expect(original != copy)
        copy.assessment = original.assessment
        #expect(original == copy)
        var journal = [original, original]
        journal[0].reflection = "Changed"
        journal[0].revisit = false
        #expect(journal[1].reflection == "Repeat" && journal[1].revisit)
        #expect(try JSONDecoder().decode(Attempt.self, from: encoded) == original)
    }
}
