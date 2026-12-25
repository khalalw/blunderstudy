import Foundation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

/// Synthetic placings through the actual answer path. No Bluetooth discovery,
/// device commands, personal database or network activity.
@Suite(.serialized) @MainActor
struct PhysicalPracticeTests {
    private func placement(_ position: Position) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces)))
    }

    @Test func setupAndReconnectionCannotAnswerASample() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let item = Exercise.sample("sample-01")
        let decision = try #require(Decision(item, library: []))
        library.edit { $0.start(items: [item], minutes: 10) }
        library.displayExercise(item, rate: 0)
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        board.select(true)
        let owner = UUID()
        defer { board.leave(owner) }
        var submissions = 0
        board.mount(TrainingTurn(id: "sample", position: decision.position, phase: .answer) { move in
            submissions += 1
            library.edit(context: board.interaction) { $0.submit(move, library: []) }
        }, owner: owner)
        let start = try placement(decision.position)
        let after = try placement(decision.position.playing(decision.example))
        board.receive(after)
        await board.waitForSettlement()
        board.receive(start)
        board.receive(after)
        board.receive(nil)
        board.receive(after)
        await board.waitForSettlement()
        #expect(submissions == 0 && library.practice.attempts.isEmpty)
        #expect(library.practice.measurements?.records.first?.interactions == nil)

        board.receive(start)
        board.receive(after)
        await board.waitForSettlement()
        board.receive(after)
        await board.waitForSettlement()
        #expect(submissions == 1 && library.practice.attempts.count == 1)
        #expect(library.practice.answer?.uci == decision.example.uci)
        let record = try #require(library.practice.measurements?.records.first)
        #expect(record.interactions?[0]?.input == .chessnut)
        #expect(record.events.filter { $0.kind == .committed }.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func capturedStudyHasOneHistoryThroughPhysicalMissAndScreenRetry() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = folder.appendingPathComponent("study.sqlite")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let start = try Position(fen: "8/8/8/3k4/4p3/4P3/5K2/8 b - - 0 1")
        let rotated = try placement(start).oriented(.black)
        var draft = try PositionDraft(diagram: rotated.oriented(.black).pieces)
        draft.turn = .black
        var metadata = LabMetadata(title: "Blocked pawns — King penetration and zugzwang")
        metadata.collection = "Pawn endings"
        metadata.concepts = "Blocked pawns, king penetration, outflanking, zugzwang"
        metadata.objective = .convert
        let study = try Study(position: draft.position(), metadata: metadata, captured: true)
        let library = Library()
        await library.open(file: file)
        try #require(library.saveStudy(study))
        var query = LabSearch()
        query.collection = "pawn endings"
        query.text = "BLOCK outflank"
        let results = try await library.practice.searchStudies(query, games: [:])
        let saved = try #require(results.first?.study)
        #expect(saved.id == study.id && saved.document?.fen == start.fen)
        try await library.startStudyEnding(saved, engine: LocalEngine(preferences: defaults),
                                           settings: LabSettings(difficulty: .maximum))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 0)
        #expect(run.side == .black && run.seed.goal == .win)
        #expect(run.seed.studyID == saved.id && run.seed.evidence == EndgameTables.catalog)

        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        let owner = UUID()
        defer { board.leave(owner) }
        board.select(true)
        board.focus(true)
        let miss = try #require(start.parse("Kd6"))
        let after = try placement(start.playing(miss)).oriented(.black)
        board.mount(TrainingTurn(id: run.id.uuidString, position: start, phase: .answer) { move in
            library.playLab(move, token: run.token, context: board.interaction)
        }, owner: owner)
        board.receive(rotated)
        #expect(board.orientation == .black && board.focused)
        board.receive(after)
        await board.waitForSettlement()
        board.receive(nil)
        board.leave(owner)
        let resumed = Library()
        await resumed.open(file: file)
        let pending = try #require(resumed.lab.current)
        #expect(pending.pending == miss.uci && pending.decisions.isEmpty)
        let verdict = try await EndgameTables.shared.advance(pending)
        try #require(resumed.applyLab(verdict, token: pending.token))
        #expect(!resumed.applyLab(verdict, token: pending.token))
        let graded = try #require(resumed.lab.current)
        let first = try #require(graded.firstMiss)
        #expect(first.exact && first.before == .win && first.after == .draw && first.best == "d5c4")
        let due = try #require(resumed.lab.cards[run.seed.key]?.card.due)
        #expect(due == first.submitted.addingTimeInterval(86400))

        try #require(resumed.retryLab(graded.token))
        let retry = try #require(resumed.lab.current)
        resumed.displayLab(retry, rate: 0)
        board.select(false)
        board.mount(TrainingTurn(id: retry.id.uuidString, position: start, phase: .answer), owner: owner)
        let correct = try #require(start.parse("Kc4"))
        try #require(resumed.playLab(correct, token: retry.token, context: board.interaction))
        let second = try #require(resumed.lab.current)
        let check = try await EndgameTables.shared.advance(second)
        try #require(resumed.applyLab(check, token: second.token))
        let waiting = try #require(resumed.lab.current)
        #expect(waiting.firstMiss == nil && waiting.decisions.first?.kept(.win) == true)
        let reply = try await EndgameTables.shared.advance(waiting)
        try #require(resumed.applyLab(reply, token: waiting.token))
        let active = try #require(resumed.lab.current)
        let move = try #require(active.line.moves.last)
        board.select(true)
        board.mount(TrainingTurn(id: "copy", position: active.line.board, phase: .answer,
                                 previous: waiting.line.board, lastMove: move) { _ in
            Issue.record("Copying the reply must never submit another decision")
        }, owner: owner)
        board.receive(try placement(waiting.line.board))
        #expect(board.status == .copying(waiting.line.board.san(move)))
        board.receive(try placement(active.line.board))
        await board.waitForSettlement()
        #expect(board.status == .ready)
        try #require(resumed.leaveLab(active.token, end: true))
        let final = Library()
        await final.open(file: file)
        #expect(final.lab.history.map(\.selection) == [.chosen, .retry])
        #expect(final.lab.cards.count == 1 && final.lab.cards[run.seed.key]?.card.due == due)
        #expect(final.practice.studies.first?.id == saved.id)
        let records = try #require(final.practice.measurements?.records)
        #expect(records.compactMap { $0.interactions?[0]?.input } == [.chessnut, .screen])
        #expect(records.last?.priorBoard == true)
    }
}
