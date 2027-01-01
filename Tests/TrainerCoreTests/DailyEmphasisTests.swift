import Foundation
import Testing
@testable import TrainerCore

struct DailyEmphasisTests {
    private let resources = DailyResources(linked: [], range: 1000...1600, store: .shared)

    private func draw(_ emphasis: DailyEmphasis?, _ pool: [DailyChoice], seed: UInt64 = 37,
                      minutes: Int = 10) -> [DailyChoice] {
        let session = DailySession(minutes: minutes, count: 10, samples: false, seed: seed, emphasis: emphasis)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .now, session: session)
        var random = DailyRandom(state: seed)
        return planner.select(pool, using: &random)
    }

    @Test func mixIsBoundedWhenTheLibraryGrows() throws {
        let slot = DailySlot(kind: .decision, due: false, reason: "")
        let puzzle = DailySlot(kind: .reference, due: false, reason: "", skill: .pin)
        let examples = DailyChoice(slot: puzzle, due: nil, seconds: 60, available: 24)
        for count in [10, 3_000] {
            let pool = Array(repeating: DailyChoice(slot: slot, due: nil, seconds: 60), count: count) + [examples]
            #expect(draw(.games, pool).count { $0.slot.kind == .decision } == 9)
            #expect(draw(.variety, pool).count { $0.slot.kind == .decision } == 5)
            #expect(draw(nil, pool).count { $0.slot.kind == .decision } == 7)
            let short = draw(.variety, pool, minutes: 2)
            #expect(short.count == 2 && short.first?.slot.kind != short.last?.slot.kind)
            #expect(draw(.catchUp, pool).isEmpty)
        }
    }

    @Test func returnAfterTimeAwayKeepsDatesAndCapsIssuedTurnsAcrossResume() throws {
        let slot = DailySlot(kind: .decision, due: true, reason: "")
        let reviews = (0..<30).map { DailyChoice(slot: slot, due: Date(timeIntervalSince1970: Double($0)), seconds: 60) }
        #expect(draw(.catchUp, Array(reviews.reversed())).map(\.due) == reviews.prefix(3).map(\.due))
        var practice = Practice()
        practice.daily = DailySession(minutes: 0, count: 3, samples: false, seed: 37, emphasis: .catchUp)
        for i in 0..<3 {
            practice.daily?.slot = slot
            practice.daily?.current = .personal(UUID())
            practice.closeDailyTurn(completed: false, finish: false, now: .now)
            let session = try #require(practice.daily)
            practice.daily = try JSONDecoder().decode(DailySession.self, from: JSONEncoder().encode(session))
            #expect(practice.daily?.finished == (i == 2))
            #expect(practice.daily?.emphasis == .catchUp)
        }
        #expect(practice.attempts.isEmpty && practice.reviewList.isEmpty)
    }

    @Test func relatedBranchesWaitBehindOtherChoicesWithoutDisappearing() throws {
        func choice(_ key: String, _ parent: String, _ practical: Bool) -> DailyChoice {
            let use = DailyUse(board: key, precedingBoard: parent)
            let slot = DailySlot(kind: .decision, due: false, reason: "", use: use)
            return DailyChoice(slot: slot, due: nil, seconds: 60, original: .miss, practicalChoice: practical)
        }
        let pool = [choice("one", "start", true), choice("two", "start", true), choice("other", "different", false)]
        for seed in 1...10 {
            let choices = draw(.balanced, pool, seed: UInt64(seed))
            #expect(choices.count == 3)
            #expect(choices.first?.practicalChoice == true)
            #expect(choices[1].slot.use.board == "other")
        }
    }
}
