import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct MeasurementTests {
    @Test func priorAttemptsRespectTranspositionsAndCastlingRights() throws {
        let source = try InsightsTests().game("1.Nf3 Nf6 2.Ng1 Ng8 3.e4", id: 1)
        let lostRights = try InsightsTests().game("1.Nf3 Nf6 2.Rg1 Ng8 3.Rh1 Nf6 4.Ng1 Ng8 5.e4", id: 2)
        let fresh = try InsightsTests().game("1.e4 e5", id: 3)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([source, lostRights, fresh])
        for (item, ply, expected) in [(lostRights, 8, false), (source, 4, true)] {
            let target = Exercise.game(fresh.id, 0)
            try #require(library.edit {
                $0 = Practice()
                $0.attempts = [Attempt(id: UUID(), exercise: .game(item.id, ply), submitted: .distantPast,
                                       uci: "e2e4", san: "e4")]
                $0.start(items: [target], minutes: 5)
            })
            library.displayExercise(target, rate: 0)
            #expect(library.practice.measurements?.records.last?.priorBoard == expected)
        }
    }

    @Test func selectionsAreNotExposuresAndResumeIsIdempotent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.sqlite")
        let library = Library()
        await library.open(file: file)
        let items = Sample.all.prefix(2).map { Exercise.sample($0.id) }
        library.edit { $0.start(items: items, minutes: 10) }
        #expect(library.practice.measurements?.records.count == 2)
        library.displayExercise(items[0])
        let reopened = Library()
        await reopened.open(file: file)
        reopened.displayExercise(items[0])
        let records = try #require(reopened.practice.measurements?.records)
        #expect(records[0].events.map(\.kind) == [.selected, .displayed])
        #expect(records[0].priorBoard == false)
        #expect(records[1].priorBoard == nil)
        reopened.edit { $0.finish() }
        reopened.edit { $0.start(items: items, minutes: 10) }
        reopened.displayExercise(items[0])
        #expect(reopened.practice.measurements?.records[2].priorBoard == true)
        #expect(reopened.practice.measurements?.records[1].events.map(\.kind) == [.selected, .closed])
        #expect(reopened.practice.attempts.isEmpty)
    }

    @Test func feedbackSeparateFromCommitAndRemovalClearsRecords() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(PracticeTests().bytes).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let key = Exercise.game(item.id, 2)
        library.edit { $0.start(items: [key], minutes: 5) }
        library.displayExercise(key, rate: 0)
        library.edit { $0.submit(game.moves[2], library: [item]) }
        let answer = try #require(library.practice.answer)
        let before = try #require(library.practice.measurements?.records.first)
        #expect(before.move == answer.uci)
        #expect(before.pool == MaterialPool(item))
        #expect(!before.has(.feedback))
        library.displayedFeedback(answer.id)
        library.displayedFeedback(answer.id, solution: true)
        library.displayedFeedback(answer.id)
        let events = try #require(library.practice.measurements?.records.first?.events)
        #expect(events.map(\.kind) == [.selected, .displayed, .committed, .feedback, .solution])
        #expect(events.map(\.order) == [1, 2, 3, 4, 5])
        library.remove(item)
        #expect(library.practice.measurements?.records.isEmpty == true)
    }

    @Test func relatedLabBoardsRemainReserved() throws {
        let seed = try LabTests().sample()
        let mirror = LabExercise(source: .study("Mirror"),
            line: try LabLine(start: Position(fen: "8/5P1k/5K2/8/8/8/8/8 w - - 0 1")),
            goal: .win, evidence: EndgameTables.catalog)
        var catalog = LabCatalog()
        catalog.add(seed, reserve: true)
        catalog.add(mirror)
        #expect(catalog.entries.count == 2)
        #expect(catalog.entries.allSatisfy { $0.reserved })
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.startLab(seed))
        let run = try #require(library.lab.current)
        library.displayLab(run)
        #expect(library.leaveLab(run.token, end: true))
        #expect(library.startLab(mirror))
        library.displayLab(try #require(library.lab.current))
        #expect(library.practice.measurements?.records.last?.priorBoard == false)
        #expect(library.practice.measurements?.records.last?.priorFamily == true)
    }
}
