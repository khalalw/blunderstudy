import SwiftUI
import TrainerCore

struct TimeUseView: View {
    let item: LibraryGame
    let ply: Int
    let go: (Int) -> Void
    private var game: Game { item.game }

    var body: some View {
        let report = TimeUse(item)
        let peak = max(1, report.longest)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Your clock").font(.headline)
                Spacer()
                Text("\(report.measured.count) of \(report.discretionary.count) timed").monospacedDigit()
            }
            Text("Clock changes include increments and server adjustments. Forced moves and uncertain readings are excluded.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("MOVE")
                Spacer()
                Text("LEFT BEFORE").frame(width: 84)
                Text("USED").frame(width: 60, alignment: .trailing)
            }.font(Desk.caption).foregroundStyle(Desk.muted)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(report.readings) { row in
                            let number = game.positions[row.id].fen.split(separator: " ").last ?? ""
                            let move = "\(number)\(item.side == .white ? "." : "…") \(game.san[row.id])"
                            let before = row.before.map(ClockReading.format) ?? "—"
                            let used = row.forced ? "Forced" : row.charged.map(ClockReading.duration) ?? "—"
                            Button { go(row.id + 1) } label: {
                                VStack(spacing: 4) {
                                    HStack {
                                        Text(move).fontWeight(.medium)
                                        Spacer()
                                        Text(before).frame(width: 84).foregroundStyle(Desk.muted)
                                        Text(used).frame(width: 60, alignment: .trailing)
                                    }.monospacedDigit()
                                    GeometryReader { size in
                                        Capsule().fill(Desk.accent)
                                            .frame(width: size.size.width * CGFloat(row.charged ?? 0) / CGFloat(peak))
                                    }.frame(height: 3)
                                }
                                .padding(6).contentShape(Rectangle())
                                .background(ply == row.id + 1 ? Desk.accent.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).id(row.id)
                            .accessibilityLabel("\(move), \(before) before, \(used) used")
                        }
                    }
                }
                .onChange(of: ply, initial: true) { _, p in
                    if let last = report.readings.last(where: { $0.id < p }) { proxy.scrollTo(last.id) }
                }
            }
        }
    }
}
