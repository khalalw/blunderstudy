import SwiftUI
import TrainerCore

/// The timeline only requests redraws. Both faces read the same monotonic instant.
struct SparringClockView: View {
    let clock: SparringClock
    let player: BoardPerspective
    let opponent: String
    let finished: Bool
    var horizontal = false

    private var running: Bool { !finished && !clock.paused && clock.flagged == nil }

    var body: some View {
        if running {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                faces(at: SparringClock.now)
            }
        } else {
            faces(at: SparringClock.now)
        }
    }

    private func faces(at now: Duration) -> some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 6))
        return layout {
            face(opponent, side: player == .white ? .black : .white, at: now)
            face("You", side: player, at: now)
        }
    }

    private func face(_ name: String, side: BoardPerspective, at now: Duration) -> some View {
        let time = SparringClock.centiseconds(clock.remaining(side, at: now))
        let active = running && clock.turn == side
        let low = time <= min(30, max(5, clock.control.base / 5)) * 100
        let warning = low && time > 0 && !finished
        let accent = low ? Desk.warning : Desk.accent
        let label = "\(name) · \(side.rawValue.capitalized)"
        let icon = time == 0 ? "flag.fill" : active ? "play.fill" :
            clock.paused && clock.turn == side ? "pause.fill" : "circle"
        let state = time == 0 ? "Out of time" : finished ? "Final" : clock.paused ? "Paused" :
            active ? "Running" : "Waiting"

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(Desk.caption).frame(width: 14)
                .foregroundStyle(active || time == 0 ? accent : Desk.muted)
            Text(label).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 2)
            if warning {
                Image(systemName: "hourglass").foregroundStyle(Desk.warning)
            }
            Text(Self.display(time))
                .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(low ? Desk.warning : Color.primary)
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal, 12).frame(height: 44)
        .background(active ? accent.opacity(0.10) : Desk.inset, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(active ? accent : Desk.rule) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(state), \(Self.spoken(time))\(warning ? ", low time" : "")")
    }

    /// A positive balance must never look like a flag.
    private static func display(_ time: Int) -> String {
        if time > 0 && time < 1000 {
            let tenths = (time + 9) / 10
            return String(format: "0:%02d.%d", tenths / 10, tenths % 10)
        }
        let seconds = (time + 99) / 100
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private static func spoken(_ time: Int) -> String {
        let seconds = (time + 99) / 100
        let minutes = seconds / 60
        return (minutes == 0 ? "" : Desk.count(minutes, "minute") + " ") + Desk.count(seconds % 60, "second")
    }
}
