import Foundation
import Testing
@testable import TrainerCore

struct TimeUseTests {
    private func report(_ control: String, side: BoardPerspective = .white,
                        second: String = "0:05:03.25", extra: String = "") throws -> TimeUse {
        let text = """
        [TimeControl "\(control)"]
        \(extra)
        1. e4 {[%clk 0:05:01.5]} e5 {[%clk 0:04:56]}
        2. Nf3 {[%clk \(second)]} Nc6 {[%clk 0:04:50]}
        3. Bb5 {[%clk 0:04:50]} a6 {[%clk 0:04:48]} 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        return TimeUse(LibraryGame(game: game, side: side, imported: .now))
    }

    @Test func clocksUseThePreviousReadingForThatSide() throws {
        let white = try report("300+2")
        #expect(white.readings.map(\.before) == [nil, 30150, 30325])
        #expect(white.readings.map(\.charged) == [nil, 25, 1525])
        #expect(white.measured.allSatisfy { $0.earlyWithTime })
        let black = try report("300+2", side: .black)
        #expect(black.readings.map(\.charged) == [nil, 800, nil])
        #expect(try report("300", side: .black).readings.map(\.charged) == [nil, 600, 200])
    }

    @Test func uncertainChargesStayUnknown() throws {
        for invalid in ["", "0:00:00", "0:04:60", "0:05:03.51", "25:00:00", "0:1:2", "0:04:58.200"] {
            #expect(try report("300+2", second: invalid).measured.isEmpty)
        }
        for control in ["?", "40/7200:3600", "600d5", "600+4+2"] {
            #expect(try report(control).measured.isEmpty)
        }
        #expect(try report("300+2", extra: #"[Delay "2"]"#).measured.isEmpty)
        #expect(try report("300+2", extra: #"[BlackBerserk "true"]"#).measured.isEmpty)
        #expect(ClockReading.format(5999) == "0:59")
    }
}
