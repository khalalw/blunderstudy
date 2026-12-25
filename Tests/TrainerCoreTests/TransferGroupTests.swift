import Foundation
import Testing
@testable import TrainerCore

struct TransferGroupTests {
    private let end = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func allClocksKeepPlayersSeparateAndFilterByExactControl() throws {
        let fixture = InsightsTests()
        let moves = "1.e4 e5 2.Qh5 Nf6 3.Nc3"
        let first = try fixture.game(moves, id: 1, clock: "600", end: end)
        let same = try fixture.game(moves, id: 2, clock: "600+0", end: end)
        let otherPlayer = try fixture.game(moves, id: 3, side: .black, clock: "600", end: end)
        let increment = try fixture.game(moves, id: 4, clock: "600+5", end: end)
        let fileOnly = try fixture.game(moves, id: 5, clock: "900+10")
        let groups = TransferGroup.available(in: [first, same, otherPlayer, increment, fileOnly], practice: Practice())
        let all = TransferGroup.matching(groups, control: nil)
        #expect(all.count == 3)
        #expect(all.allSatisfy { !$0.registered })
        #expect(all.first { $0.pool == MaterialPool(first) }?.games == 2)
        let ten = TransferGroup.matching(groups, control: "600")
        #expect(Set(ten.map(\.pool)) == [MaterialPool(first), MaterialPool(otherPlayer)])
        #expect(ten.allSatisfy { $0.clock == "10+0" })
        #expect(TransferGroup.matching(groups, control: "600+5").map(\.pool) == [MaterialPool(increment)])
        #expect(TransferGroup.matching(groups, control: "900+10").isEmpty)
        #expect(TransferGroup.matching(groups, control: "?").isEmpty)
    }

    @Test func missingSyncEvidenceKeepsOnlyAnExistingRegisteredGroupVisible() throws {
        let source = try InsightsTests().game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 6, end: end)
        var file = source.game
        file.sync = nil
        let remaining = LibraryGame(game: file, side: source.side, imported: end)
        #expect(TransferGroup.available(in: [remaining], practice: Practice()).isEmpty)

        var practice = Practice()
        practice.registrations = [.init(pool: MaterialPool(source), feedback: end, source: .game(source.id, 4),
            detector: MaterialReview.version, engine: "Fixture", baseline: [source.id], known: [source.id],
            attemptID: UUID(), coverage: 1)]
        let groups = TransferGroup.available(in: [remaining], practice: practice)
        #expect(groups.count == 1)
        #expect(groups.first?.registered == true)
        #expect(groups.first?.games == 0)
        #expect(TransferGroup.available(in: [], practice: practice).isEmpty)
    }
}
