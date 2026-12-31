import Foundation
import Testing
@testable import TrainerCore

@MainActor struct EndgameConversionTests {
    private func game(_ guest: String, small: Bool = false, clock: String = "600") throws -> LibraryGame {
        let fen = small ? "r5k1/8/8/8/3K4/8/8/8 w - - 0 1" : "7k/8/6p1/8/8/8/1PP5/R5K1 w - - 0 1"
        let moves = small ? "1.Kd5 Ra7 2.Ke5 Ra6 1-0" : "1.Ra2 Kg7 2.Ra3 Kh7 3.Ra4 Kg7 4.Ra5 Kh7 5.Ra6 1/2-1/2"
        let pgn = """
        [White "\(small ? guest : "Student")"]
        [Black "\(small ? "Student" : guest)"]
        [TimeControl "\(clock)"]
        [SetUp "1"]
        [FEN "\(fen)"]

        \(moves)
        """
        let parsed = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: parsed, side: small ? .black : .white, imported: .distantPast)
    }

    private func reviewedLibrary(_ games: [LibraryGame], misses: Set<Exercise> = [], equal: Set<Exercise> = []) throws -> Library {
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport(games)
        for item in games {
            var job = GameAnalysis(item)
            for ply in item.playerPlies {
                let id = Exercise.game(item.id, ply)
                let played = item.game.moves[ply]
                let other = item.game.positions[ply].legalMoves.first { $0 != played }
                let best = misses.contains(id) ? try #require(other) : played
                let before = equal.contains(id) ? 1000 : 1900
                let move = GameReportTests().move(played: played.uci, best: best.uci, before: before,
                                                  after: played == best ? before : before - 500)
                try job.record(move, at: ply, in: item)
            }
            library.checkpoint([job])
        }
        return library
    }

    @Test func prefersExactMissAndKeepsTheOriginalLosingGamesSideHistoryAndSettings() async throws {
        let small = try game("A", small: true), larger = try game("B")
        let miss = GameMoment(item: small, ply: 3)
        let other = GameMoment(item: larger, ply: 0)
        let library = try reviewedLibrary([small, larger], misses: [miss.id, other.id], equal: [miss.id])
        let settings = LabSettings(mode: .coach, difficulty: .practice, skill: 4)
        let choices = [other, GameMoment(item: small, ply: 1), miss]
        let started = try await library.startEndgameConversion(choices, revision: library.changeNumber,
                                                               settings: settings) { line, source in
            #expect(source == .personal(small.id, 3))
            #expect(line.moves == Array(small.game.moves.prefix(3)))
            return LabExercise(source: source, line: line, goal: .win, evidence: EndgameTables.catalog)
        }
        let run = try #require(library.lab.current)
        #expect(started && run.side == .black && run.line.board == miss.position)
        #expect(run.preferences == settings && run.selection == .chosen && run.canMove)
        #expect(library.practice.attempts.isEmpty && library.lab.cards.isEmpty)
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion(choices, revision: library.changeNumber, settings: settings) { _, _ in
                throw LabError.invalid
            }
        }
        #expect(library.lab.current == run)
    }

    @Test func missedRookEndingWithPawnsComesBeforeSoundQueenEnding() async throws {
        let pgn = """
        [White "Student"]
        [Black "A"]
        [TimeControl "600"]
        [SetUp "1"]
        [FEN "7k/8/8/8/8/8/8/1Q4K1 w - - 0 1"]

        1.Qb7 1-0
        """
        let parsed = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let queen = LibraryGame(game: parsed, side: .white, imported: .distantPast)
        let rook = try game("B")
        let library = try reviewedLibrary([queen, rook], misses: [.game(rook.id, 0)])
        let choices = [GameMoment(item: queen, ply: 0), GameMoment(item: rook, ply: 0)]
        let started = try await library.startEndgameConversion(choices, revision: library.changeNumber,
                                                               settings: .init()) { line, source in
            #expect(source == .personal(rook.id, 0))
            return LabExercise(source: source, line: line, goal: .win, evidence: "Fixture")
        }
        #expect(started && library.lab.current?.seed.source == .personal(rook.id, 0))
    }

    @Test func threeFailedEstimatesStillAllowASoundTableWin() async throws {
        let small = try game("A", small: true), larger = try game("B")
        let library = try reviewedLibrary([small, larger], misses: [.game(larger.id, 0)])
        let table = GameMoment(item: small, ply: 1)
        // Leave extra larger endings after the third check to exercise the budget guard.
        let choices = [table] + larger.playerPlies.map { GameMoment(item: larger, ply: $0) }
        var checked = [LabSource]()
        let started = try await library.startEndgameConversion(choices, revision: library.changeNumber,
                                                               settings: .init()) { line, source in
            checked.append(source)
            guard line.board.needsTables else { throw LabError.noGoal }
            return LabExercise(source: source, line: line, goal: .win, evidence: EndgameTables.catalog)
        }
        #expect(checked.first == .personal(larger.id, 0))
        #expect(checked.count == 4 && checked.last == .personal(small.id, 1))
        #expect(started && library.lab.current?.seed.source == .personal(small.id, 1))
    }

    @Test func estimatesRequireAnEarlierWinningScoreAndAreBoundedEvenAcrossTranspositions() async throws {
        let first = try game("A"), second = try game("B")
        let equal = [first, second].map { Exercise.game($0.id, 0) }
        let library = try reviewedLibrary([first, second], equal: Set(equal))
        let rows = [first, second].flatMap { item in item.playerPlies.map { GameMoment(item: item, ply: $0) } }
        let revision = library.changeNumber
        var visited = [Int]()
        let started = try await library.startEndgameConversion(rows, revision: revision, settings: .init()) { line, source in
            visited.append(line.moves.count)
            if visited.count == 1 { throw LabError.noGoal }
            return LabExercise(source: source, line: line, goal: .draw, evidence: "Fixture")
        }
        #expect(!started && visited.count == 3 && Set(visited).count == 3)
        #expect(!visited.contains(0) && library.lab.current == nil && revision == library.changeNumber)
    }

    @Test func missingTablesNeverFallBackToEstimatingTheSameBoard() async throws {
        let small = try game("A", small: true), larger = try game("B")
        let exact = GameMoment(item: small, ply: 1), estimate = GameMoment(item: larger, ply: 2)
        let library = try reviewedLibrary([small, larger], misses: [exact.id])
        let revision = library.changeNumber
        await #expect(throws: LabError.unavailable) {
            try await library.startEndgameConversion([exact], revision: revision, settings: .init()) { _, _ in
                throw LabError.unavailable
            }
        }
        var checked = [LabSource]()
        let started = try await library.startEndgameConversion([estimate, exact], revision: revision, settings: .init()) {
            line, source in
            checked.append(source)
            if line.board.needsTables { throw LabError.unavailable }
            return LabExercise(source: source, line: line, goal: .win, evidence: "Fixture")
        }
        #expect(checked == [.personal(small.id, 1), .personal(larger.id, 2)])
        #expect(started && library.lab.current?.seed.source == .personal(larger.id, 2))
    }

    @Test func respectsDisputesAndHoldsAcrossGamesAndLabCards() async throws {
        let original = try game("A"), copy = try game("B")
        let library = try reviewedLibrary([original, copy])
        let line = try LabLine(start: original.game.positions[0], moves: Array(original.game.moves.prefix(2)))
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .win, evidence: "Fixture")
        let now = Date.now
        try #require(library.edit { practice in
            practice.scheduleReview(.game(original.id, 0), days: 1, now: now)
            practice.reservations = [.game(original.id, 4): .distantFuture]
            practice.toggleFinding(.conversion, at: .game(copy.id, 6))
            practice.toggleFinding(.skill(.middle), at: .game(copy.id, 8))
            practice.editLab {
                $0.schedule(seed, success: false, at: now, in: LabRun(seed: seed, selection: .chosen, now: now))
            }
        })
        let rows = copy.game.moves.indices.map { GameMoment(item: copy, ply: $0) }
        let started = try await library.startEndgameConversion(rows, revision: library.changeNumber, settings: .init()) {
            _, _ in throw LabError.invalid
        }
        #expect(!started && library.lab.current == nil && library.lab.cards.count == 1)
    }

    @Test func requiresOneCurrentSampleAndRechecksAfterSuspension() async throws {
        let first = try game("A"), second = try game("B", clock: "180")
        let library = try reviewedLibrary([first, second])
        let a = GameMoment(item: first, ply: 0), b = GameMoment(item: second, ply: 0)
        let revision = library.changeNumber
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion([a, b], revision: revision, settings: .init()) { _, _ in
                throw LabError.invalid
            }
        }
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion([a], revision: revision, settings: .init()) { line, source in
                library.edit { $0.toggleFinding(.conversion, at: a.id) }
                return LabExercise(source: source, line: line, goal: .win, evidence: "Fixture")
            }
        }
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion([a], revision: revision, settings: .init()) { _, _ in
                throw LabError.invalid
            }
        }
        #expect(library.lab.current == nil)
    }

    @Test func aSavedWinCannotSubstituteForAnEngineOrOverridePractice() async throws {
        let item = try game("A")
        let library = try reviewedLibrary([item])
        let move = GameMoment(item: item, ply: 0)
        let engine = LocalEngine()
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await library.startEndgameConversion([move], revision: library.changeNumber, using: engine, settings: .init())
        }
        library.pending = ImportBatch(game: item.game, existing: [])
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion([move], revision: library.changeNumber, using: engine, settings: .init())
        }
        library.pending = nil
        try #require(library.beginDecisions([move.id], minutes: 0))
        await #expect(throws: LabError.changed) {
            try await library.startEndgameConversion([move], revision: library.changeNumber, using: engine, settings: .init())
        }
        #expect(library.practice.active?.current == move.id && library.lab.current == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func tableWinCanStartWithAnEqualReviewAndStockfishDisconnected() async throws {
        let item = try game("A", small: true), larger = try game("B")
        let moment = GameMoment(item: item, ply: 1)
        let library = try reviewedLibrary([item, larger], equal: [moment.id])
        let choices = [GameMoment(item: larger, ply: 0), moment]
        let started = try await library.startEndgameConversion(choices, revision: library.changeNumber,
                                                               using: LocalEngine(), settings: .init())
        let run = try #require(library.standaloneLab)
        #expect(started && !run.estimated && run.seed.goal == .win && run.side == .black)
        #expect(run.line.board == moment.position && run.seed.source == .personal(item.id, 1))
    }

    @Test func cancellationDuringVerificationCannotCommit() async throws {
        let item = try game("A")
        let library = try reviewedLibrary([item])
        let rows = item.playerPlies.map { GameMoment(item: item, ply: $0) }
        let revision = library.changeNumber
        let task = Task {
            try await library.startEndgameConversion(rows, revision: revision, settings: .init()) { line, source in
                withUnsafeCurrentTask { $0?.cancel() }
                return LabExercise(source: source, line: line, goal: .win, evidence: "Fixture")
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(library.lab.current == nil && library.changeNumber == revision)
    }
}
