import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct TodayContinuationTests {
    private func complete(_ library: Library) throws -> PracticeSet {
        let item = Exercise.sample(Sample.all[0].id)
        let decision = try #require(Decision(item, library: []))
        #expect(library.edit {
            $0.start(items: [item], minutes: 5)
            $0.submit(decision.example, library: [])
            $0.advance()
        })
        let set = try #require(library.practice.active)
        try #require(set.current == nil)
        return set
    }

    @Test func dueLaunchUsesSameCardAndStaleSummaryCannotReplacePractice() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = LabProgressionTests()
        let seed = try fixture.missedPosition()
        #expect(library.startLab(seed, now: fixture.start))
        let hint = try #require(seed.line.board.parse("Ra8"))
        let token = try #require(library.lab.current?.token)
        #expect(library.revealLabHint(hint, token: token, now: fixture.start))
        let next = try #require(library.lab.current?.token)
        #expect(library.leaveLab(next, end: true, now: fixture.start))
        let set = try complete(library)
        let revision = library.changeNumber
        let date = library.lab.cards[seed.key]?.card.due
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        let automatic = await library.continuation(after: set, linked: [], engineAvailable: false,
                                                   range: 1000...1600, store: store)
        guard case .similar = automatic else { Issue.record("Expected a non-Lab follow-up"); return }
        let result = await library.continuation(after: set, linked: [], engineAvailable: false,
                                               range: 1000...1600, store: store, includeEndgames: true)
        guard case .ending(let suggestion) = result else { Issue.record("Expected due ending"); return }
        #expect(suggestion.exercise.source == seed.source && suggestion.selection == .due)
        #expect(library.changeNumber == revision)
        #expect(library.startLab(suggestion.exercise, selection: suggestion.selection, after: set))
        #expect(library.practice.active == nil && library.practice.attempts.count == 1)
        #expect(library.lab.cards[seed.key]?.card.due == date)
        let newer = try complete(library)
        #expect(!library.finishToday(set))
        #expect(library.finishToday(newer))
        #expect(!library.finishToday(newer))
    }

    @Test func deliberateStudyAndViewedLargeBoardsAreNotBlind() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let board = try Position(fen: "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1")
        #expect(!board.needsTables)
        #expect(try !ReferenceExposure(games: [], practice: library.practice).contains(board))
        #expect(library.sawLabBoard(board, source: .study("Local"), screen: .study, ply: 0))
        #expect(try ReferenceExposure(games: [], practice: library.practice).contains(board))
        #expect(library.practice.attempts.isEmpty && library.lab.cards.isEmpty)
        let seed = try LabTests().sample()
        #expect(library.startLab(seed, selection: .chosen))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 100)
        #expect(library.practice.labConfidencePrompt == nil)
        #expect(library.practice.measurements?.records.last?.guided == true)
        #expect(library.practice.measurements?.records.last?.policy == 2)
        #expect(library.practice.measurements?.valid(in: [:]) == true)
        #expect(!library.canPreviewLab(seed.line.board))
        #expect(!library.sawLabBoard(seed.line.board, source: seed.source, screen: .study, ply: 0))
        #expect(library.lab.views?.count == 1)
    }

    @Test func progressHidesBothPausedPromptsUntilClosed() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = Exercise.sample(Sample.all[0].id)
        #expect(library.edit { $0.start(items: [item], minutes: 5) })
        library.displayExercise(item, rate: 100)
        #expect(library.startLab(try LabTests().sample()))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 100)
        func visible() -> [Forecast] { library.practice.forecasts(analyses: [:], hidingActive: true) }
        #expect(visible().isEmpty)
        let move = try #require(run.line.board.parse("c8=R"))
        #expect(library.playLab(move, token: run.token))
        #expect(library.practice.labConfidencePrompt != nil)
        #expect(visible().isEmpty && library.practice.forecasts(analyses: [:]).count == 2)
        #expect(library.leaveLab(try #require(library.lab.current).token, end: true))
        #expect(visible().map(\.mode) == [.lab])
        #expect(library.edit { $0.finish() })
        #expect(visible().count == 2)
    }

    @Test func previewCannotCuePausedOrUpcomingDecision() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let items = Sample.all.prefix(2).map { Exercise.sample($0.id) }
        #expect(library.edit { $0.start(items: items, minutes: 5) })
        for item in items {
            let board = try #require(Decision(item, library: [])?.position)
            #expect(!library.sawLabBoard(board, source: .study("Preview"), screen: .study, ply: 0))
        }
        #expect(library.lab.views == nil)
    }

    @Test func missingTablesLeaveTheSummaryIntact() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let summary = try complete(library)
        let seed = try LabTests().sample()
        let missing = EndgameTables(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await #expect(throws: LabError.unavailable) { try await seed.checkTables(using: missing) }
        #expect(library.practice.completed(summary) && library.lab.current == nil)
    }

    @Test func v16UpgradePreservesSessionAndBacksUpOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("library.sqlite")
        let library = Library()
        await library.open(file: file)
        let set = try complete(library)
        let first = try #require(library.practice.attempts.first)
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 16") }
        for _ in 0..<2 {
            let reopened = Library()
            await reopened.open(file: file)
            #expect(reopened.ready && !reopened.temporary)
            #expect(reopened.practice.attempts.first?.id == first.id && reopened.practice.completed(set))
        }
        let backups = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v17-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == 16)
            #expect(try db.number("SELECT COUNT(*) FROM attempts") == 1)
        }
    }
}
