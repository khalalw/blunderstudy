import Foundation
import Testing
@testable import TrainerCore

struct AnalysisBoardTests {
    @Test func gameReviewKeepsTheRecordedReplyFirstAndTheSearchOnTheSelectedPath() throws {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 1-0".utf8)).games.first)
        var tree = try AnalysisBoard(reviewing: game, ply: 2, continuation: ["g1f3", "g8f6"])
        #expect(tree.notation == ["1.e4", "e5", "2.Nf3", "Nf6"])
        #expect(tree.gameFork == 3)
        #expect(tree.history.moves.map(\.uci) == ["e2e4", "e7e5", "g1f3", "g8f6"])
        #expect(tree.continuations.isEmpty)
        tree.goBack(to: 3)
        #expect(tree.gameFork == nil && tree.continuations.first == game.moves[3])
        #expect(tree.continuations.map(\.uci) == ["b8c6", "g8f6"])
        try tree.openVariation(["g8f6", "f3e5"])
        #expect(tree.continuations.map(\.uci) == ["f3e5"])
        tree.goBack(to: 0)
        #expect(tree.position == game.positions[0] && tree.lastMove == nil)
        for (ply, move) in game.moves.enumerated() {
            let next = try #require(tree.continuations.first)
            #expect(next == move)
            #expect(tree.continuations.filter { $0 == move }.count == 1)
            let advanced = tree.play(next)
            try #require(advanced)
            #expect(tree.position == game.positions[ply + 1])
        }
        #expect(tree.continuations.isEmpty)
        tree.goBack(to: 3)
        let alternative = try #require(tree.continuations.last)
        let revisited = tree.play(alternative)
        #expect(revisited && tree.continuations.map(\.uci) == ["f3e5"])
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: game, ply: game.moves.count + 1) }
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: game, ply: 1, continuation: ["e2e4"]) }
    }

    @Test func selectingSubLinesRestoresTheWholePathAndKeepsTheGameIntact() throws {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        var tree = try AnalysisBoard(reviewing: game, ply: 1)
        let main = tree.mainLine
        #expect(main.map(\.san) == game.san)
        try tree.openVariation(["c7c5", "g1f3", "d7d6"])
        try tree.openVariation(["b1c3", "b8c6"])
        tree.goBack(to: 1)
        try tree.openVariation(["e7e6", "d2d4"])
        #expect(tree.variations(after: main[0].id).map { $0.map(\.san) } == [["e6", "d4"], ["c5", "Nc3", "Nc6"]])
        let sicilian = try #require(tree.variations(after: main[0].id).last)
        tree.select([main[0]] + sicilian)
        #expect(tree.notation == ["1.e4", "c5", "2.Nc3", "Nc6"])
        tree.goBack(to: 2)
        #expect(tree.continuations.map(\.uci) == ["b1c3", "g1f3"])
        tree.select(main)
        #expect(tree.gameFork == nil && tree.position == game.positions.last)
        try tree.openVariation(["f1b5"])
        #expect(tree.gameFork == main.count)
        #expect(tree.variations(after: main[3].id).first?.first?.san == "Bb5")
        #expect(tree.mainLine.map(\.san) == game.san)
        tree.select([main[0], main[3]])
        #expect(tree.notation.last == "3.Bb5")
    }

    @Test func reviewStopsAtAutomaticDrawWithoutLosingEarlierMoves() throws {
        let pgn = "1.Nf3 Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 Ng8 5.Nf3 Nf6 6.Ng1 Ng8 7.Nf3 Nf6 8.Ng1 Ng8 9.e4 1/2-1/2"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        var tree = try AnalysisBoard(reviewing: game, ply: 2)
        #expect(tree.mainLine.count == 16)
        tree.select(tree.mainLine)
        #expect(!tree.canPlay && tree.continuations.isEmpty)
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: game, ply: 17) }
    }

    @Test func transposingDoesNotSpliceTheGameIntoAnotherBranch() throws {
        let game = try #require(PGN.parse(Data("1.Nf3 Nf6 2.Nc3 Nc6 3.e4 e5 1-0".utf8)).games.first)
        var tree = try AnalysisBoard(reviewing: game, ply: 0, continuation: ["b1c3", "b8c6", "g1f3", "g8f6"])
        #expect(tree.position == game.positions[4])
        #expect(tree.gameFork == 0 && tree.continuations.isEmpty)
        tree.goBack(to: 0)
        #expect(tree.continuations.map(\.uci) == ["g1f3", "b1c3"])
    }

    @Test func referenceReviewKeepsTheStartAndTheUnplayedReply() throws {
        let game = try ReferenceGame(.init(id: 1, fen: nil, result: "1-0", plies: 2, data: Data([12,28,52,36]),
                                           white: nil, black: nil, event: nil, year: nil))
        var tree = try AnalysisBoard(reviewing: game, ply: 1)
        #expect(tree.history.moves == [game.moves[0]])
        #expect(tree.continuations == [game.moves[1]])
        tree.goBack(to: 0)
        #expect(tree.position == game.positions[0] && tree.continuations == [game.moves[0]])
    }

    @Test func labReviewBranchesOnlyFromTheVisibleCompletedLine() throws {
        let board = Position()
        let root = try LabLine(start: board, moves: [#require(board.parse("e4"))])
        let seed = LabExercise(source: .study("Test"), line: root, goal: .draw, evidence: "Synthetic")
        var run = LabRun(seed: seed, selection: .chosen, now: .now)
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: run, through: run.start) }
        for san in ["c5", "Nf3"] { run.line.append(try #require(run.line.board.parse(san))) }
        run.finished = .now
        let alternative = try #require(root.board.parse("e5"))
        var tree = try AnalysisBoard(reviewing: run, through: 2, alternative: alternative)
        #expect(tree.position == root.board.playing(alternative))
        #expect(tree.ply == 1 && tree.continuations.isEmpty)
        tree.goBack(to: 0)
        #expect(tree.position == root.board && tree.continuations == [alternative])
        #expect(run.line.moves.map(\.uci) == ["e2e4", "c7c5", "g1f3"])
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: run, through: 4) }
        #expect(throws: LabError.invalid) { try AnalysisBoard(reviewing: run, through: 1, alternative: alternative) }
    }

    @Test func steppingBackKeepsSiblingMovesAndEngineContinuations() throws {
        var tree = try AnalysisBoard()
        try tree.openVariation(["e2e4", "c7c5", "g1f3"])
        #expect(tree.ply == 1 && tree.notation == ["1.e4"])
        #expect(tree.continuations.map(\.uci) == ["c7c5"])
        let e5 = try #require(tree.position.parse("e5"))
        let playedE5 = tree.play(e5)
        #expect(playedE5)
        tree.goBack(to: 1)
        #expect(tree.continuations.map(\.uci) == ["e7e5", "c7c5"])
        let c5 = try #require(tree.continuations.last)
        let playedC5 = tree.play(c5)
        #expect(playedC5)
        #expect(tree.continuations.map(\.uci) == ["g1f3"])
        tree.goBack(to: 1)
        #expect(tree.continuations.map(\.uci) == ["c7c5", "e7e5"])
        #expect(throws: LabError.self) { try tree.openVariation(["e7e6", "e7e6"]) }
        #expect(tree.ply == 1 && tree.continuations.count == 2)
        tree.goBack(to: -1)
        #expect(tree.ply == 1)
        tree.goBack(to: 0)
        #expect(tree.position == Position() && tree.lastMove == nil)
        let illegal = tree.play(e5)
        #expect(!illegal)
    }

    @Test func puzzleSuppliesOnlyItsHistoryAndVisibleMoves() throws {
        let item = try MaterialTests().item("Nc3")
        let decision = try #require(Decision(.game(item.id, 4), library: [item]))
        let visible = ["h5e5", "f8e7"]
        var tree = try AnalysisBoard(decision: decision, continuation: visible)
        #expect(tree.history.moves.map(\.uci) == decision.prefix + visible)
        #expect(tree.notation == ["3.Qxe5+", "Be7"])
        #expect(tree.ply == 2 && tree.continuations.isEmpty)
        tree.goBack(to: 0)
        #expect(tree.position == decision.position)
        #expect(tree.continuations.map(\.uci) == ["h5e5"])
        #expect(!tree.continuations.contains(decision.example))
        let reference = try AnalysisBoard(line: tree.history, continuation: visible)
        #expect(reference.history.moves.map(\.uci) == decision.prefix + visible)
        #expect(throws: LabError.self) { try AnalysisBoard(game: item.game, ply: -1) }
    }

    @Test func specialMovesAndTerminalGuards() throws {
        let start = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 b Qk - 0 13")
        var castle = try AnalysisBoard(start: start)
        try castle.openVariation(["e8g8", "e1c1"])
        #expect(castle.notation == ["13…O-O"])
        #expect(castle.position.pieces[61] == "r")
        let long = try #require(castle.continuations.first)
        let castled = castle.play(long)
        #expect(castled)
        #expect(castle.position.pieces[3] == "R")
        var promotion = try AnalysisBoard(start: Position(fen: "7k/2P5/8/8/8/8/8/K7 w - - 0 1"))
        try promotion.openVariation(["c7c8n"])
        #expect(promotion.position.pieces[58] == "N" && !promotion.canPlay)
        let extra = try #require(promotion.position.legalMoves.first)
        let continued = promotion.play(extra)
        #expect(!continued)
        promotion.goBack(to: 0)
        #expect(throws: LabError.self) { try promotion.openVariation(["c7c8b", "h8h7"]) }
        #expect(promotion.continuations.map(\.uci) == ["c7c8n"])
    }

    @Test func sourceRepetitionSurvivesBranching() throws {
        let game = try #require(PGN.parse(Data("1.Nf3 Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 Ng8 1/2-1/2".utf8)).games.first)
        var tree = try AnalysisBoard(game: game, ply: 7)
        let move = game.moves[7]
        let repeated = tree.play(move)
        #expect(repeated && tree.history.claimable)
        tree.goBack(to: 0)
        #expect(!tree.history.claimable && tree.history.moves.count == 7)
        let replayed = tree.play(move)
        #expect(replayed && tree.history.claimable)
    }

    @Test(arguments: [4, 5]) @MainActor
    func viewingRootOrSubmittedBoardCannotGradeOrLeaveAnExposedPromptBlind(ply: Int) throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try MaterialTests().item("Nc3")
        library.confirmImport([item], analyze: false)
        let exercise = Exercise.game(item.id, 4)
        library.edit { $0.start(items: [exercise], minutes: 5) }
        library.displayExercise(exercise, rate: 100)
        library.edit { $0.submit(item.game.moves[4], library: [item]) }
        let prompt = try #require(library.practice.confidencePrompt)
        library.sawAnalysisBoard(Position(), gameID: nil)
        #expect(library.practice.confidencePrompt?.exposed == false)
        library.sawAnalysisBoard(item.game.positions[ply], gameID: nil)
        #expect(library.practice.confidencePrompt?.exposed == true)
        #expect(!library.respondToConfidence(prompt.id, probability: 75))
        library.sawAnalysisBoard(item.game.positions[5], gameID: item.id)
        library.sawAnalysisBoard(item.game.positions[5], gameID: item.id)
        #expect(library.practice.measurements?.studyViews?.count == 1)
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
        #expect(library.practice.studies.isEmpty && library.games.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    @MainActor func localStockfishCanFollowAFreeVariation() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let engine = LocalEngine(preferences: defaults)
        try await engine.connect(URL(fileURLWithPath: path))
        let connection = try #require(engine.interactiveSession)
        engine.interactive = AnalysisProfile(.standard, interactive: true)
        var tree = try AnalysisBoard()
        try tree.openVariation(["d2d4", "g8f6"])
        let line = tree.history
        var updates = [[CandidateLine]]()
        let rows = try await engine.explore(line: line) { updates.append($0) }
        let first = try #require(rows.first)
        let early = try #require(updates.first?.first)
        #expect(early.depth < first.depth)
        for batch in updates {
            #expect(batch.count == engine.interactive.lines)
            #expect(Set(batch.map(\.depth)).count == 1)
            #expect(Set(batch.compactMap { $0.moves.first }).count == batch.count)
            #expect(batch.allSatisfy { line.board.replay($0.moves)?.map(\.san) == $0.san })
        }
        #expect(rows.count == engine.interactive.lines)
        #expect(tree.position.replay(first.moves)?.map(\.san) == first.san)
        try tree.openVariation(first.moves)
        #expect(tree.ply == 2 && tree.lastMove?.uci == first.moves.first)
        let draw = try AnalysisBoard(start: Position(fen: "7k/8/8/8/8/8/8/K7 w - - 0 1"))
        let empty = try await engine.explore(line: draw.history) { _ in Issue.record("Updated a finished board") }
        #expect(empty.isEmpty)

        var cancelledUpdates = 0
        do {
            _ = try await engine.explore(line: line) { _ in
                cancelledUpdates += 1
                engine.interactive = AnalysisProfile(.quick, interactive: true)
            }
            Issue.record("Returned results after changing the profile")
        } catch is CancellationError {}
        #expect(cancelledUpdates == 1)
        #expect(!engine.interactiveAnalysisActive)
        #expect(try await engine.explore(line: tree.history).count == 1)
        engine.disconnect()
        #expect(engine.interactiveSession == nil)
        try await engine.connect(URL(fileURLWithPath: path))
        #expect(engine.interactiveSession != connection)
    }
}
