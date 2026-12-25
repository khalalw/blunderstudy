import Foundation
import Testing
@testable import TrainerCore

struct MomentTests {
    let fixture = MixedDecisionTests()
    let french = "1.e4 e6 2.d4 d5 3.e5 c5 4.c3 Nc6 1-0"

    @Test func contactRequiresTwoRealChoicesOnTheSamePawn() throws {
        let board = try fixture.line("e4 e6 d4 d5").board
        let contact = try #require(CenterChoice(board))
        #expect(contact.captures.map(board.san) == ["exd5"])
        #expect(contact.pushes.map(board.san) == ["e5"])
        #expect(contact.explain(contact.pushes[0], on: board)?.contains("block each other") == true)
        #expect(contact.explain(contact.captures[0], on: board)?.contains("half-open") == true)
        let wait = try #require(board.parse("Nc3"))
        #expect(contact.waiting.contains(wait))
        let caro = try fixture.line("e4 c6 d4 d5").board
        let open = try #require(CenterChoice(caro))
        #expect(open.explain(open.pushes[0], on: caro)?.contains("gains space") == true)
        let pinned = try Position(fen: "4r1k1/8/4p3/3p4/4P3/8/8/4K3 w - - 0 1")
        let pin = try Position(fen: "4r1k1/8/8/3p4/4P3/8/8/4K3 w - - 0 1")
        #expect(CenterChoice(pinned) != nil && CenterChoice(pin) == nil)
        let other = try fixture.line("d4 Nf6 c4 e6 Nc3 d5").board
        #expect(CenterChoice(other)?.captures.map(other.san).contains("cxd5") == true)
        let black = try fixture.line("e4 c5 d4").board
        #expect(CenterChoice(black)?.captures.map(black.san).contains("cxd4") == true)
    }

    @Test func positionsSurviveOppositeResultsAndMultipleSoundPlans() throws {
        let a = try fixture.fixture(french)
        let b = try fixture.fixture("1.e4 e6 2.d4 d5 3.exd5 exd5 0-1")
        #expect(MomentReport(item: a, analysis: nil).centers.contains(4))
        #expect(MomentReport(item: b, analysis: nil).centers.contains(4))
        let prefix = try fixture.line("e4 e6 d4 d5")
        let push = try fixture.trial(prefix, "e5 c5", 550)
        let take = try fixture.trial(prefix, "exd5 exd5", 515)
        let wait = try fixture.trial(prefix, "Nc3 Nf6", 210)
        let narrow = MomentStudy(trials: [push, wait], engine: "Fixture")
        let flexible = MomentStudy(trials: [push, take, wait], engine: "Fixture")
        #expect(narrow.finding == .narrow && flexible.finding == .flexible)
        #expect(flexible.match(take.move)?.grade == .sound)
        let conflict = try fixture.trial(prefix, "e5 c5", 550, early: 100)
        #expect(MomentStudy(trials: [conflict, wait], engine: "Fixture").finding == .unclear)
        let d = try #require(Decision(.game(a.id, 4), library: [a]))
        #expect(flexible.valid(d))
        let different = try #require(Decision(.game(a.id, 0), library: [a]))
        #expect(!flexible.valid(different))
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realCentralComparisonAndPersistence() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Library.sqlite")
        let lib = Library()
        await lib.open(file: file)
        let item = try fixture.fixture(french)
        lib.confirmImport([item])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let key = Exercise.game(item.id, 4)
        let study = try await lib.checkMoment(key, using: engine)
        let roots = Set(study.choices.compactMap { $0.playedLine.first })
        #expect(roots.isSuperset(of: ["e4e5", "e4d5"]) && roots.count >= 3)
        let restored = Library()
        await restored.open(file: file)
        #expect(restored.analyses[item.id]?.moment(at: 4)?.choices == study.choices)
        let task = Task { try await lib.checkMoment(.game(item.id, 6), using: engine) }
        task.cancel()
        _ = try? await task.value
        #expect(lib.analyses[item.id]?.moment(at: 6) == nil)
    }
}
