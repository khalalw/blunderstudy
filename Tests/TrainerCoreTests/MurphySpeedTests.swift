#if os(macOS)
import Testing
@testable import TrainerCore

struct MurphySpeedTests {
    @Test func recordedSpeedTakesPrecedenceOverTheClock() throws {
        let fixture = MaiaMistakeTests()
        #expect(try MurphyPosition(fixture.game(control: "60", speed: "blitz")) != nil)
        #expect(try MurphyPosition(fixture.game(speed: "rapid")) != nil)
        for speed in ["ultraBullet", "bullet", "daily", "correspondence", "classical", "unknown", ""] {
            #expect(try MurphyPosition(fixture.game(control: "600", speed: speed)) == nil)
        }
    }

    @Test func absentSpeedUsesMurphysFortyMoveClockRange() throws {
        let fixture = MaiaMistakeTests()
        for control in ["180", "100+2", "300+0", "600", "900+10", "1499+0"] {
            #expect(try MurphyPosition(fixture.game(control: control)) != nil)
        }
        for control in ["60", "99+2", "900+15", "1800", "1/86400", "300+", "?", "-"] {
            #expect(try MurphyPosition(fixture.game(control: control)) == nil)
        }
        let daily = try fixture.game(link: "https://chess.com/game/daily/3456", control: "300")
        #expect(MurphyPosition(daily) == nil)
    }
}
#endif
