import SwiftUI
import TrainerCore

/// Keep the comparison beside the verdict and distinguish it from advancing
/// the session. Return still advances and arrows still scrub the visible line.
struct CompareMoves: View {
    let move: String
    var showingBest: Bool?
    let compare: () -> Void
    let yourLine: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Compare \(move)", systemImage: "arrow.left.arrow.right", action: compare)
                .buttonStyle(LineButton(emphasized: showingBest ?? true))
                .accessibilityAddTraits(showingBest == true ? .isSelected : [])
                .help("Show the line starting with \(move)")
            Button("Your line", action: yourLine)
                .buttonStyle(LineButton(emphasized: showingBest == false)).fixedSize()
                .accessibilityAddTraits(showingBest == false ? .isSelected : [])
                .help("Return to your move")
        }
    }

    private struct LineButton: ButtonStyle {
        let emphasized: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 7)
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(emphasized ? Desk.accent : Color.primary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(emphasized ? Desk.accent.opacity(0.11) : Desk.inset, in: shape)
                .overlay { shape.strokeBorder(emphasized ? Desk.accent.opacity(0.8) : Desk.rule) }
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.68 : 1)
        }
    }
}

/// The arrow keys belong to the replay even while a segment has focus.
struct PracticeComparison: View {
    enum Kind { case answer, game, example }

    let move: String
    let played: String
    let showingBest: Bool
    var ply = 0
    var kind = Kind.answer
    let compare: () -> Void
    let yourLine: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            segment(kind == .example ? "Example" : "Solution", move, selected: showingBest, action: compare)
                .accessibilityLabel("Compare \(move)")
                .help("Show the line starting with \(move)")
            segment(kind == .game ? "Your game" : "Yours", played, selected: !showingBest, action: yourLine)
                .accessibilityLabel(kind == .game ? "Your game" : "Your line")
                .accessibilityValue(played)
                .help(kind == .game ? "Replay the move from your game" : "Return to your move")
        }
        .padding(2)
        .background(Desk.base, in: RoundedRectangle(cornerRadius: 7))
    }

    private func segment(_ title: String, _ san: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                Text(title).font(.caption)
                Text(san).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(SegmentButton(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension Replay {
    @MainActor func practiceControls(_ step: Binding<Int>, playback: Binding<UUID?>? = nil,
                                     comparison: PracticeComparison? = nil, played: String? = nil,
                                     onReplaySolution: (() -> Void)? = nil) -> some View {
        ReplayControls(replay: self, step: step, playback: playback, onReplaySolution: onReplaySolution,
                       comparison: comparison?.move == comparison?.played ? nil : comparison, played: played)
    }
}

extension ComparisonReplay {
    func summary(opponent: Bool) -> String {
        let gain = opponent ? -materialChange : materialChange
        if isExchange { return gain > 0 ? "Gained the exchange" : "Lost the exchange" }
        return gain > 0 ? "Gained \(gain) material points" : "Lost \(-gain) material points"
    }
}

extension EnvironmentValues {
    @Entry var playingSolution = false
}

extension ReplaySpeed {
    // One continuous slide per ply. Keep the shorter manual scrub timing.
    var solutionDuration: Double {
        switch self {
        case .fast: 0.15
        case .normal: 0.24
        case .slow: 0.38
        case .off: 0.4
        }
    }
}

/// Pair each step icon with its unmodified arrow key. The surrounding
/// replay controls own the hit targets, bounds and playback behavior.
struct MoveStepButton: View {
    enum Direction { case back, forward }

    let direction: Direction
    var title: LocalizedStringKey?
    let action: () -> Void

    var body: some View {
        let back = direction == .back
        let label: LocalizedStringKey = title ?? (back ? "Back" : "Forward")
        Button(label, systemImage: back ? "chevron.left" : "chevron.right", action: action)
            .keyboardShortcut(back ? .leftArrow : .rightArrow, modifiers: [])
    }
}

/// A manual step always takes over. The task belongs to the visible replay,
/// so closing it, changing the line or moving on cancels the sequence.
struct ReplayControls: View {
    let replay: Replay
    @Binding var step: Int
    let playback: Binding<UUID?>?
    let onReplaySolution: (() -> Void)?
    var comparison: PracticeComparison?
    var played: String?
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        guard let played, replay.currentSAN == played else { return replay.label }
        return played
    }

    var body: some View {
        HStack(spacing: 6) {
            MoveStepButton(direction: .back, title: "Previous") { seek(by: -1) }
                .disabled(replay.current == 0)
            if let comparison {
                comparison
            } else {
                Text(label).monospacedDigit()
                    .frame(maxWidth: .infinity)
            }
            MoveStepButton(direction: .forward, title: "Next move") { seek(by: 1) }
                .disabled(replay.current == replay.count)
            if let playback, replay.count > 1 || onReplaySolution != nil {
                if playback.wrappedValue == nil {
                    Button(onReplaySolution == nil ? "Replay line" : "Replay solution", systemImage: "play.fill") {
                        onReplaySolution?()
                        step = 0
                        playback.wrappedValue = UUID()
                    }.help(onReplaySolution == nil ? "Replay the line from the start" : "Replay solution")
                } else {
                    Button("Stop replay", systemImage: "stop.fill") { playback.wrappedValue = nil }
                        .help("Stop on this move")
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(DeskButton(inset: comparison == nil ? 12 : 8))
        .task(id: playback?.wrappedValue) {
            guard let playback, let id = playback.wrappedValue else { return }
            do {
                // Mount the position before its first animated transition.
                try await Task.sleep(for: .milliseconds(70))
                let end = replay.playbackEnd(from: step)
                while playback.wrappedValue == id && step < end {
                    try Task.checkCancellation()
                    step += 1
                    let duration = reduceMotion ? 0.4 : speed.solutionDuration
                    try await Task.sleep(for: .seconds(duration + 0.025))
                }
                if playback.wrappedValue == id { playback.wrappedValue = nil }
            } catch { return }
        }
        if let comparison, replay.current != comparison.ply + 1 {
            Text(replay.label).font(.callout).monospacedDigit()
                .foregroundStyle(Desk.muted).frame(maxWidth: .infinity)
        }
        if let playback, playback.wrappedValue == nil, replay.current == replay.previewEnd, replay.current < replay.count {
            HStack(spacing: 6) {
                if let pause = replay.pause {
                    Text(pause.summary(opponent: replay.opponentComparison)).font(.callout.weight(.medium))
                }
                Spacer(minLength: 0)
                Button("Play rest", systemImage: "play.fill") { playback.wrappedValue = UUID() }
                    .buttonStyle(QuietButton()).fixedSize()
                    .help("Continue to the end of this line")
            }
        }
    }

    private func seek(by delta: Int) {
        playback?.wrappedValue = nil
        // A held shortcut may repeat before the next view update.
        step = min(replay.count, max(0, min(step, replay.count) + delta))
    }
}
