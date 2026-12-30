import Foundation
import Testing
@testable import TrainerCore

struct MaterialTests {
    let time = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ answer: String, name: String = "One", control: String = "600", opening: String = "1.e4 e5 2.Qh5 Nf6") throws -> LibraryGame {
        let data = Data("""
        [Event "\(name)"]
        [White "Student"]
        [Black "Opponent"]
        [TimeControl "\(control)"]
        [Result "1-0"]

        \(opening) \(answer) 1-0
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        return LibraryGame(game: game, side: .white, imported: time)
    }

    func search(_ played: [String], loss: Bool, stable: Bool = true) -> MaterialSearch {
        let best = ["h5e5", "f8e7", "e5f4", "b8c6", "g1f3", "d7d5"]
        let score = Assessment(best: best[0], bestLine: best, playedLine: played,
                               verdict: "Fixture", detail: "", stable: stable,
                               grade: stable ? (loss ? .miss : .sound) : nil,
                               witness: stable ? .init(discovery: best[0], best: best, played: played) : nil)
        return MaterialSearch(assessment: score, earlierBest: best, earlierPlayed: played,
                              decisiveLoss: loss, sound: !loss)
    }

    let neglected = ["b1c3", "f6h5", "c3d5", "c7c6", "d5c3", "d7d6"]
    let defended = ["h5e5", "f8e7", "e5f4", "b8c6", "g1f3", "d7d5"]

    @Test func freezeBeforeSeeingAnswer() throws {
        var detections = [MaterialReview]()
        for answer in ["Nc3", "Qxe5+"] {
            let entry = try item(answer)
            let probe = MaterialProbe(position: entry.game.positions[4], previous: entry.game.positions[3])
            #expect(probe.targets == [39])
            #expect(probe.neglect?.uci == "b1c3")
            let detection = probe.confirm(search(neglected, loss: true))
            detections.append(detection)
            #expect(detection.example != nil)
            let exposed = answer == "Nc3"
            let review = probe.score(detection, played: search(exposed ? neglected : defended, loss: exposed))
            #expect(review.outcome == (exposed ? .exposed : .protected))
            #expect(review.targetDescription(in: probe.board) == "Queen on h5")
            #expect(probe.score(detection, played: search(neglected, loss: true, stable: false)).outcome == .uncertain)
            #expect(probe.score(detection, played: search(defended, loss: true)).outcome == .uncertain)
            #expect(probe.confirm(search(Array(neglected.prefix(3)), loss: true)).example == nil)
        }
        #expect(detections.first == detections.last)
    }

    @Test func displayStopsAtDeadMaterialWithoutChangingStoredEvidence() throws {
        let board = try Position(fen: "7k/8/8/8/8/8/1r6/K7 w - - 0 1")
        let line = ["a1b2", "h8g8", "b2c2"]
        #expect(board.replay(line)?.count == 3)
        let displayed = board.replayForDisplay(line)
        #expect(displayed.count == 1 && displayed.first?.position.deadMaterial == true)
        #expect(displayed.first?.position.replayForDisplay(["h8g8"]).isEmpty == true)
    }

    @Test func rejectsPinnedAttackerAndMultipleTargets() throws {
        // Black's knight on e7 attacks f5, but moving it would expose its king to Re1.
        let before = try Position(fen: "4k3/8/2n5/5Q2/8/8/3P4/K3R3 b - - 0 1")
        let pinned = try Position(fen: "4k3/4n3/8/5Q2/8/8/3P4/K3R3 w - - 1 2")
        let probe = MaterialProbe(position: pinned, previous: before)
        #expect(probe.targets == [37])
        #expect(probe.neglect == nil)
        #expect(pinned.immediateThreats(to: 37).isEmpty)
        let start = try Position(fen: "1n2k3/8/8/8/1R1B4/8/3P4/4K3 b - - 0 1")
        let fork = start.playing(try #require(start.parse("Nc6")))
        let double = MaterialProbe(position: fork, previous: start)
        #expect(double.targets.count == 2)
        #expect(double.neglect == nil)
        #expect(MaterialProbe(position: fork, previous: fork).confirm(nil).outcome == .clear)
    }

    @Test func discoveredAttackAndBlackPerspective() throws {
        let before = try Position(fen: "4k3/8/8/8/3q4/8/K2N4/3R4 w - - 0 1")
        let after = before.playing(try #require(before.parse("Nf3")))
        let probe = MaterialProbe(position: after, previous: before)
        #expect(probe.targets == [27])
        #expect(probe.confirm(nil).targetDescription(in: after) == "Queen on d4")
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishExaminesSameAttackWithDifferentAnswers() async throws {
        let engine = LocalEngine()
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path).resolvingSymlinksInPath())
        let library = Library()
        library.useTemporaryLibrary()
        let held = try item("Qxe5+")
        let exposed = try item("Nc3")
        library.confirmImport([held, exposed])
        try await library.checkMove(4, in: held, using: engine)
        try await library.checkMove(4, in: exposed, using: engine)
        let safe = try #require(library.analyses[held.id]?.results[4]?.assessment.material)
        let risk = try #require(library.analyses[exposed.id]?.results[4]?.assessment.material)
        #expect(safe.outcome == .protected)
        #expect(risk.outcome == .exposed)
        #expect(safe.example?.neglect.prefix(2) == risk.example?.neglect.prefix(2))
        #expect(safe.example?.neglect.prefix(2) == ["b1c3", "f6h5"])
        #expect(safe.example?.defense.first == "h5e5")
        #expect(library.practice.attempts.isEmpty)
    }
}

extension MaterialTests {
    private func assessed(_ entry: LibraryGame) throws -> Assessment {
        let ply = entry.game.moves.count - 1
        let probe = MaterialProbe(position: entry.game.positions[ply], previous: entry.game.positions[ply - 1])
        let trial = search(neglected, loss: true)
        let actual = entry.game.moves[ply].uci == neglected[0] ? trial : search(defended, loss: false)
        var result = actual.assessment
        let decision = try #require(Decision(.game(entry.id, ply), library: [entry]))
        result.material = probe.scoreAttack(probe.confirm(trial), played: actual, decision: decision)
        return result
    }

    private func job(_ entry: LibraryGame) throws -> GameAnalysis {
        var job = GameAnalysis(entry)
        try job.record(ReviewedMove(assessment: assessed(entry), engine: "Fixture", checked: time), at: entry.game.moves.count - 1, in: entry)
        return job
    }

    @Test func immediateMixedSelectionAndDisputes() throws {
        let exposed = try item("Nc3")
        let protected = try item("Qxe5+", opening: "1.e3 e5 2.Qh5 Nf6")
        let repeatPosition = try item("Nc3", name: "Repeat")
        let fillers = try ["1.d4 d5 2.c4", "1.c4 e6 2.Nc3", "1.Nf3 d5 2.e4", "1.b3 c5 2.Bb2"].map { text in
            let game = try #require(PGN.parse(Data((text + " 1-0").utf8)).games.first)
            return LibraryGame(game: game, side: .white, imported: time)
        }
        let selected = [exposed, protected, repeatPosition]
        let entries = selected + fillers
        var jobs = try Dictionary(uniqueKeysWithValues: selected.map { ($0.id, try job($0)) })
        let history = MaterialHistory(items: entries, analyses: jobs)
        #expect(history.rows.count == 3)
        #expect(history.screened == 3)
        #expect(history.complete == 0)
        #expect(history.total == 17)
        #expect(!history.repeatedExposure)
        for item in fillers { jobs[item.id] = try confirmedPracticeAnalysis(item) }
        let practice = Practice()
        let mixed = practice.queue(personal: true, library: entries, minutes: 10, now: time, analyses: jobs)
        #expect(mixed.count == 6)
        #expect(mixed.contains(.game(protected.id, 4)))
        #expect(mixed.contains(.game(exposed.id, 4)) != mixed.contains(.game(repeatPosition.id, 4)))
        #expect(Set(mixed.compactMap(\.gameID)).count == mixed.count)
        jobs[protected.id]?.toggleDispute(4)
        let adjusted = practice.queue(personal: true, library: entries, minutes: 10, now: time, analyses: jobs)
        #expect(!adjusted.contains(.game(protected.id, 4)))

        var bookmarked = practice
        bookmarked.scheduleReview(.game(protected.id, 4), days: 1, now: time)
        let saved = bookmarked.savedReviews(in: entries, analyses: jobs, now: time)
        #expect(saved.available.isEmpty && saved.waiting.isEmpty)
    }

    @Test func priorityRequiresTenDifferentPositionsAndThreeGames() throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for white in ["a3", "a4"] {
            for black in ["a6", "a5", "b6", "b5", "h6"] {
                let answer = games.count < 3 ? "Nc3" : "Qxe5+"
                let entry = try item(answer, opening: "1.\(white) \(black) 2.e4 e5 3.Qh5 Nf6")
                var analysis = try job(entry)
                let sound = GameReportTests().move(played: "e2e4", best: "e2e4", before: 1100, after: 1100)
                try analysis.record(sound, at: 2, in: entry)
                games.append(entry)
                jobs[entry.id] = analysis
                let history = MaterialHistory(items: games, analyses: jobs)
                #expect(history.repeatedExposure == (games.count >= 10))
            }
        }
        let set = Practice().queue(personal: true, library: games, minutes: 10,
                                   now: time, analyses: jobs)
        #expect(set.count == 6)
        #expect(set.filter { if case .game(_, 6) = $0 { return true }; return false }.count == 3)
        jobs[games[0].id]?.toggleDispute(6)
        #expect(!MaterialHistory(items: games, analyses: jobs).repeatedExposure)
    }

    @Test func reviewPoolsAndRepeatedPositions() throws {
        let games = try (1...12).map { try item("Nc3", name: "Example \($0)") }
        let jobs = try Dictionary(uniqueKeysWithValues: games.map { ($0.id, try job($0)) })
        #expect(!MaterialHistory(items: games, analyses: jobs).repeatedExposure)
        let zero = try item("Nc3", control: "600+0")
        let increment = try item("Nc3", control: "600+5")
        #expect(MaterialPool(games[0]) == MaterialPool(zero))
        #expect(MaterialPool(zero) != MaterialPool(increment))
        #expect(MaterialPool(zero).rated == "Rating status unknown")
    }

    @MainActor @Test func disputesSurviveReopenAndLegacyReviewsCanBeScreened() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let entry = try item("Nc3")
        let reviewed = try job(entry)
        var legacy = GameAnalysis(entry)
        var result = try assessed(entry)
        result.material = nil
        try legacy.record(ReviewedMove(assessment: result, engine: "Fixture", checked: time), at: 4, in: entry)
        let old = try JSONDecoder().decode(GameAnalysis.self, from: JSONEncoder().encode(legacy))
        #expect(old.pending(in: entry).contains(4))
        #expect(!reviewed.pending(in: entry).contains(4))
        let probe = MaterialProbe(position: entry.game.positions[4], previous: entry.game.positions[3])
        result.material = probe.confirm(search(neglected, loss: true))
        try legacy.record(ReviewedMove(assessment: result, engine: "Fixture", checked: time), at: 4, in: entry)
        legacy.toggleDispute(4)
        let history = MaterialHistory(items: [entry], analyses: [entry.id: legacy])
        #expect(history.screened == 0 && history.rows.first?.disputed == true)
        #expect(!legacy.pending(in: entry).contains(4))
        legacy.toggleDispute(4)
        #expect(legacy.pending(in: entry).contains(4))
        let store = try LocalStore(file: file)
        try store.save(adding: [entry.record], practice: JSONEncoder().encode(Practice()), revision: 0, analyses: [reviewed])
        let library = Library()
        await library.open(file: file)
        library.toggleDispute(gameID: entry.id, ply: 4)
        let reopened = Library()
        await reopened.open(file: file)
        let restored = try #require(reopened.analyses[entry.id])
        #expect(restored.disputed(4))
        #expect(restored.results[4]?.assessment.material?.outcome == .exposed)
        #expect(reopened.games.first?.game.raw == entry.game.raw)
        reopened.toggleDispute(gameID: entry.id, ply: 4)
        #expect(reopened.analyses[entry.id]?.disputed(4) == false)
    }
}

/// Independent counts from python-chess 1.11.2 over both sides of the 100 synthetic
/// reference games. This checks move legality and attack geometry, not human labels.
@Test func referenceAttackScreen() throws {
    let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
    let report = PGN.parse(try Data(contentsOf: url))
    var decisions = 0, attacks = 0, multiple = 0, single = 0, clean = 0, trials = 0
    for game in report.games {
        for ply in game.moves.indices {
            let position = game.positions[ply]
            let previous = ply > 0 ? game.positions[ply - 1] : nil
            let probe = MaterialProbe(position: position, previous: previous)
            decisions += 1
            guard let target = probe.targets.first else { continue }
            attacks += 1
            if probe.targets.count > 1 { multiple += 1; continue }
            guard !position.inCheck, position.legalMoves.count > 1 else { continue }
            single += 1
            let captures = position.immediateThreats(to: target)
            if !captures.isEmpty { clean += 1 }
            guard let quiet = probe.neglect else { continue }
            let threats = position.exchangeThreats(to: target)
            trials += 1
            #expect(position.legalMoves.contains(quiet))
            let reply = position.playing(quiet)
            #expect(reply.legalMoves.contains { threats.contains($0) && $0.to == target && reply.winsExchange($0) })
        }
    }
    let counts: [Int] = [decisions, attacks, multiple, single, clean]
    #expect(counts == [4200, 617, 113, 452, 218])
    #expect(trials > 0 && trials <= single)
    print("Counterexamples nominated for Stockfish in \(trials) of \(decisions) synthetic decisions")
}

extension MaterialTests {
    @Test func recoveringAPawnBringsTheLossBelowTheThreshold() throws {
        let bytes = Data("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 1-0".utf8)
        let game = try #require(PGN.parse(bytes).games.first)
        let board = game.positions[12]
        let probe = MaterialProbe(position: board, previous: game.positions[11])
        // Nc3 would permit an immediate knight recapture. The probe chooses d3.
        #expect(probe.neglect?.uci == "d2d3")
        let defense = ["a4b3", "e8g8", "c2c3", "c6a5", "b3c2", "d7d5"]
        let line = ["d2d3", "b5a4", "d3d4", "d7d6", "d4d5", "c6b8", "c2c4", "e8g8", "d1a4"]
        #expect(board.replay(line)?.last?.san == "Qxa4")
        #expect(board.replay(defense) != nil)
        let result = Assessment(best: defense[0], bestLine: defense, playedLine: line,
                                verdict: "Fixture", detail: "", stable: true)
        let trial = MaterialSearch(assessment: result, earlierBest: defense, earlierPlayed: line,
                                   decisiveLoss: true, sound: false)
        #expect(probe.confirm(trial).outcome == .uncertain)
        #expect(probe.confirm(trial).example == nil)
    }
}

@Test func practiceKeyOnlySeparatesPlayableEnPassant() throws {
    for (placement, same) in [("8/8/8/r4pPK/8/8/8/4k3", true), ("8/8/8/5pPK/8/8/8/4k3", false)] {
        let ep = try Position(fen: "\(placement) w - f6 0 50")
        let ordinary = try Position(fen: "\(placement) w - - 10 70")
        #expect((ep.practiceKey == ordinary.practiceKey) == same)
    }
}

extension MaterialTests {
    @MainActor @Test func bulkPlayerAnalysisSkipsCheckedGamesAndPreservesActiveJobs() throws {
        let checked = try item("e5", opening: "1.e4")
        let pending = try item("d5", opening: "1.d4")
        let active = try item("Nc3")
        let paused = try item("Qxe5+")
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([checked, pending, active, paused])
        var complete = GameAnalysis(checked)
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["e2e4"],
                                verdict: "", detail: "", stable: true, material: .init([], .clear, "Fixture"))
        try complete.record(.init(assessment: result, engine: "Fixture", checked: time), at: 0, in: checked)
        library.checkpoint([complete])
        library.setAnalysis(.queued, for: [active, paused])
        library.setAnalysis(.paused, for: [paused])
        let before = library.analyses
        let dashboard = GameDashboard(games: library.games, analyses: before)
        #expect(dashboard.items.filter { library.canQueuePlayerMoves(in: $0) }.map(\.id) == [pending.id])

        // The queue must recheck eligibility even if the view's snapshot is old.
        library.queuePlayerMoves(for: dashboard.items)
        for item in [checked, active, paused] {
            #expect(library.analyses[item.id]?.generation == before[item.id]?.generation)
        }
        #expect(library.analyses[checked.id]?.state == .idle)
        #expect(library.analyses[paused.id]?.state == .paused)
        #expect(library.analyses[active.id]?.analyzesBothSides == true)
        let queued = try #require(library.analyses[pending.id])
        #expect(queued.state == .queued && !queued.analyzesBothSides)
        #expect(queued.pendingAnalysis(in: pending) == [0])
        library.setAnalysis(.paused, for: [pending])
        library.setAnalysis(.queued, for: [pending])
        #expect(library.analyses[pending.id]?.pendingAnalysis(in: pending) == [0])

        library.setAnalysis(.queued, for: [checked])
        #expect(library.analyses[checked.id]?.pendingAnalysis(in: checked) == [1])
    }

    @Test func dashboardCombinesClocksWithoutMergingMeasurementPools() throws {
        let held = try item("Qxe5+", control: "600+0")
        let missed = try item("Nc3", control: "900+10")
        let games = [held, missed]
        var jobs = try Dictionary(uniqueKeysWithValues: games.map { ($0.id, try job($0)) })
        #expect(GameDashboard.Scope.options(in: games) == [.all])
        let combined = GameDashboard(games: games, analyses: jobs)
        #expect(combined.wins == 2 && combined.undated == 2 && combined.history.screened == 2)
        #expect(combined.resolved == 2 && combined.protected.first?.item.id == held.id)
        #expect(combined.exposed.first?.id == .game(missed.id, 4))
        let exact = GameDashboard(games: games, analyses: jobs, pool: MaterialPool(held), days: nil)
        #expect(exact.items.map(\.id) == [held.id] && exact.resolved == 1 && exact.exposed.isEmpty)
        jobs[missed.id]?.toggleDispute(4)
        let revised = GameDashboard(games: games, analyses: jobs)
        #expect(revised.resolved == 1 && revised.disputed.count == 1 && revised.exposed.isEmpty)
    }

    @Test func dashboardKeepsSparringSeparateAndCanNarrowByPlayerOrDate() throws {
        let untimed = try item("Nc3", control: "-")
        let data = Data("""
        [White "Second"]
        [Black "Other"]
        [EndDate "2025.01.01"]
        [EndTime "12:00:00"]
        [Timezone "UTC"]

        1.e4 e5 0-1

        [\(PGN.sparringTag) "BD0F46B6-AB1A-4930-A7DF-A7A893623182"]
        [White "Student"]
        [Black "Maia"]

        1.d4 d5 1/2-1/2
        """.utf8)
        let parsed = PGN.parse(data).games
        try #require(parsed.count == 2)
        let second = LibraryGame(game: parsed[0], side: .white, imported: time)
        let spar = LibraryGame(game: parsed[1], side: .white, imported: time)
        let games = [untimed, second, spar]
        let player = GameDashboard.Scope.player(source: "PGN", name: "second")
        #expect(GameDashboard.Scope.options(in: games) == [.all, player, .player(source: "PGN", name: "student"), .sparring])
        #expect(GameDashboard.Scope.options(in: [spar]) == [.sparring])
        #expect(GameDashboard.Scope.options(in: []).isEmpty)
        let all = GameDashboard(games: games, analyses: [:], now: time)
        #expect(all.items.map(\.id) == [second.id, untimed.id])
        #expect(all.wins == 1 && all.losses == 1 && all.draws == 0)
        #expect(GameDashboard(games: games, analyses: [:], scope: .sparring).items.map(\.id) == [spar.id])
        #expect(GameDashboard(games: games, analyses: [:], scope: player).items.map(\.id) == [second.id])
        let end = try #require(second.game.playedAt)
        #expect(GameDashboard(games: games, analyses: [:], days: 7, now: end).items.map(\.id) == [second.id])
        #expect(GameDashboard(games: games, analyses: [:], days: 7, now: time).items.isEmpty)
        #expect(GameDashboard(games: games, analyses: [:], now: end.addingTimeInterval(-1)).items.map(\.id) == [untimed.id])
    }

    @Test func dashboardSeparatesDisputesAndMissingDates() throws {
        let held = try item("Qxe5+")
        let missed = try item("Nc3")
        let entries = [held, missed]
        var jobs = try Dictionary(uniqueKeysWithValues: entries.map { ($0.id, try job($0)) })
        let pool = MaterialPool(held)
        let month = GameDashboard(games: entries, analyses: jobs, pool: pool, days: 30, now: time)
        #expect(month.undated == 2 && month.items.isEmpty)
        let all = GameDashboard(games: entries, analyses: jobs, pool: pool, days: nil)
        #expect(all.resolved == 2 && all.protected.first?.item.id == held.id)
        #expect(all.exposed.first?.id == .game(missed.id, 4))
        jobs[missed.id]?.toggleDispute(4)
        let revised = GameDashboard(games: entries, analyses: jobs, pool: pool, days: nil)
        #expect(revised.exposed.isEmpty && revised.resolved == 1 && revised.disputed.count == 1)
    }
}
