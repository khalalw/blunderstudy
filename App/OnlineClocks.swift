import SwiftUI
import TrainerCore

/// Display only. Even a local reading of zero has no effect on play.
struct OnlineClockReading {
    let milliseconds: Int

    var low: Bool { milliseconds <= 60_000 }

    // Round up so even the last millisecond is visibly positive.
    private var tenths: Int { (milliseconds + 99) / 100 }
    private var seconds: Int { (milliseconds + 999) / 1_000 }

    var display: String {
        if tenths > 0, tenths < 100 {
            return String(format: "0:%02d.%d", tenths / 10, tenths % 10)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var spoken: String {
        if tenths < 100, tenths % 10 != 0 {
            return "\(tenths / 10).\(tenths % 10) seconds"
        }
        let minutes = seconds / 60
        return (minutes == 0 ? "" : Desk.count(minutes, "minute") + " ") + Desk.count(seconds % 60, "second")
    }

    static func increment(_ update: LichessBoardUpdate, for side: BoardPerspective) -> String {
        let milliseconds = side == .white ? update.winc : update.binc
        if milliseconds == 0 { return "No increment" }
        return "+\((Double(milliseconds) / 1000).formatted())s per move"
    }
}

struct OnlineClocks: View {
    let game: OnlineGame
    let side: BoardPerspective
    // In clocks-only mode the square board area sets the type size.
    var width: CGFloat? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let now = OnlinePlay.now
            VStack(spacing: width == nil ? 10 : 20) {
                face(side == .white ? .black : .white, at: now)
                face(side, at: now)
            }
            .padding(.horizontal, width == nil ? 0 : 24)
        }
    }

    private func face(_ color: BoardPerspective, at now: Duration) -> some View {
        let mine = color == side
        let active = game.position.turn == color
        let time = OnlineClockReading(milliseconds: game.remaining(color, at: now))
        let warning = mine && time.low
        let urgentDigits = warning || (!mine && time.milliseconds <= 20_000)
        let tint = warning ? Desk.warning : Desk.accent
        let filled = active && mine
        let label = "\(mine ? "You" : game.opponent)  ·  \(color.rawValue.capitalized)"
        let large = width != nil
        let digits = width.map { $0 * (mine ? 0.23 : 0.17) } ?? (mine ? 68 : 34)
        let stacked = mine || large
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))

        return layout {
            HStack(spacing: 6) {
                if active { Image(systemName: "play.fill").font(.caption) }
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if warning { Label("Low time", systemImage: "hourglass").fixedSize() }
            }
            .font(large ? .title2.weight(.semibold) : .headline)
            .foregroundStyle(filled ? Desk.actionLabel : (active || warning ? tint : Desk.muted))
            Text(time.display)
                .font(.system(size: digits, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(height: digits * 1.15)
                .foregroundStyle(filled ? Desk.actionLabel : (urgentDigits ? Desk.warning : Color.primary))
                .layoutPriority(1)
        }
        .padding(.horizontal, large ? 24 : 16)
        .padding(.vertical, large ? 22 : (mine ? 14 : 8))
        .background(filled ? (warning ? Desk.warning : Desk.actionFill) : Desk.inset,
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(active || warning ? tint : .clear, lineWidth: 2) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(time.spoken)\(active && game.pending == nil ? ", to move" : "")\(urgentDigits ? ", low time" : "")")
    }
}
