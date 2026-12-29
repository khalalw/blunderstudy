import SwiftUI
import Foundation
import Observation
import TrainerCore

extension ReplaySpeed {
    // Give the previous position one slide duration before the move.
    // Preserve the longer viewing time for players who chose Slow.
    var setupDelay: Duration {
        switch self {
        case .off: .zero
        case .fast: .milliseconds(80)
        case .normal: .milliseconds(140)
        case .slow: .milliseconds(400)
        }
    }

    // ChessBoard starts its slide on the next view update.
    var settlingDelay: Duration { self == .off ? .zero : .seconds(duration + 0.05) }
}

/// Hold input until the opponent's recorded move has arrived on the board.
/// The presenting view owns the task and keeps the solver's orientation fixed.
@MainActor @Observable
final class PuzzleLeadIn {
    private(set) var active = true
    private(set) var before = true
    @ObservationIgnored private var request: UUID?

    func showsPrevious(enabled: Bool, speed: ReplaySpeed, reduceMotion: Bool) -> Bool {
        before && enabled && speed != .off && !reduceMotion
    }

    func start(from previous: Position?, move: Move?, to position: Position, enabled: Bool,
               speed: ReplaySpeed, reduceMotion: Bool) async {
        // A cancelled view can finish preparing after its replacement has started.
        guard !Task.isCancelled || request == nil else { return }
        let id = UUID()
        request = id
        defer {
            if request == id {
                request = nil
                before = false
                active = false
            }
        }
        before = true
        guard !Task.isCancelled, showsPrevious(enabled: enabled, speed: speed, reduceMotion: reduceMotion),
              let previous, let move, previous.legalMoves.contains(move), previous.playing(move) == position else { return }
        active = true
        do {
            try await Task.sleep(for: speed.setupDelay)
            guard request == id, !Task.isCancelled else { return }
            before = false
            try await Task.sleep(for: speed.settlingDelay)
        } catch { return }
    }
}

/// One optional setup move and the portion of the puzzle already shown.
/// Ply zero is always the first decision, even when the setup is absent.
struct PuzzleHistory {
    private let start: Position?
    private let root: ReplayFrame
    let played: [(position: Position, move: Move, san: String)]

    init(root: Position, previous: Position?, setup: Move?, moves: [String]) {
        if let previous, let setup, previous.legalMoves.contains(setup), previous.playing(setup) == root {
            start = previous
        } else {
            start = nil
        }
        self.root = ReplayFrame(position: root, ply: 0, lastMove: start == nil ? nil : setup)
        played = root.replay(moves) ?? []
    }

    var count: Int { played.count + (start == nil ? 0 : 1) }
    var prior: Position? { count == 0 ? nil : frame(stepsBack: 1).position }

    func frame(stepsBack: Int = 0) -> ReplayFrame {
        let ply = played.count - min(count, max(0, stepsBack))
        if ply < 0, let start { return ReplayFrame(position: start, ply: -1, lastMove: nil) }
        guard ply > 0 else { return root }
        let step = played[ply - 1]
        return ReplayFrame(position: step.position, ply: ply, lastMove: step.move)
    }
}

/// Count back from the live decision without changing the attempt or its clock.
@MainActor @Observable
final class PuzzleRewind {
    private(set) var distance = 0
    private(set) var playback: UUID?
    var previous: Bool { distance > 0 }
    var locked: Bool { previous || playback != nil }

    func back(limit: Int = 1) {
        guard playback == nil, distance < limit else { return }
        distance += 1
    }

    func start(limit: Int) {
        guard playback == nil, limit > 0 else { return }
        distance = limit
    }

    func forward() {
        guard playback == nil, previous else { return }
        if distance == 1 { play() }
        else { distance -= 1 }
    }

    func resume() {
        // A one-step return can still be animating when the live board appears.
        guard playback == nil else { return }
        if distance > 1 { distance = 0 }
        else { forward() }
    }

    func play() {
        guard playback == nil else { return }
        playback = UUID()
    }

    func pause() {
        if previous { playback = nil }
    }

    func animate(id: UUID, speed: ReplaySpeed, reduceMotion: Bool) async {
        guard playback == id else { return }
        defer {
            if playback == id {
                distance = 0
                playback = nil
            }
        }
        do {
            if !previous {
                distance = 1
                try await Task.sleep(for: .milliseconds(400))
            }
            while previous, playback == id {
                try Task.checkCancellation()
                distance -= 1
                if previous {
                    try await Task.sleep(for: .milliseconds(500))
                } else if !reduceMotion && speed != .off {
                    try await Task.sleep(for: speed.settlingDelay)
                }
            }
        } catch { return }
    }
}

struct PuzzleHistoryHeading: View {
    let rewind: PuzzleRewind
    let count: Int
    var font: Font = .displayTitle

    var body: some View {
        HStack {
            Text(rewind.distance == count ? "Starting position" : "Puzzle history").font(font)
                .minimumScaleFactor(0.8).lineLimit(1)
            Spacer()
            Text("\(count - rewind.distance) / \(count)").monospacedDigit().foregroundStyle(Desk.muted)
        }
    }
}

struct PuzzleMoveControls: View {
    let rewind: PuzzleRewind
    var count = 1
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playback = rewind.playback
        let multi = count > 1
        let line = rewind.distance > 1
        let pausing = playback != nil && multi && rewind.previous
        let shape = RoundedRectangle(cornerRadius: 7)
        HStack(spacing: 0) {
            if multi {
                Button("Start of puzzle", systemImage: "backward.end.fill") { rewind.start(limit: count) }
                    .frame(width: 34)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                    .disabled(rewind.distance >= count || playback != nil)
                    .help("Start of puzzle (⌘←)")
            }
            Button("Back", systemImage: "chevron.left") { rewind.back(limit: count) }
                .frame(width: multi ? 34 : 42)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(rewind.distance >= count || playback != nil)
                .help("Previous move (←)")
            Divider().frame(height: 18)
            Button {
                if pausing { rewind.pause() } else { rewind.play() }
            } label: {
                Label(pausing ? "Pause replay" : line ? "Replay line" : "Replay move",
                      systemImage: pausing ? "pause.fill" : "arrow.counterclockwise")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(playback != nil && !pausing)
            Divider().frame(height: 18)
            Button("Forward", systemImage: "chevron.right", action: rewind.forward)
                .frame(width: multi ? 34 : 42)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!rewind.previous || playback != nil)
                .help("Next move (→)")
            if multi {
                Button("Return to your turn", systemImage: "forward.end.fill", action: rewind.resume)
                    .frame(width: 34)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                    .disabled(!rewind.previous || playback != nil)
                    .help("Return to your turn (⌘→)")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PuzzleControlStyle(alignment: .center))
        .padding(2)
        .background(Desk.base, in: shape)
        .overlay { shape.strokeBorder(Desk.rule) }
        .task(id: playback) {
            if let playback { await rewind.animate(id: playback, speed: speed, reduceMotion: reduceMotion) }
        }
    }
}

/// Each control keeps its own hit area and focus inside the shared strip or list.
struct PuzzleControlStyle: ButtonStyle {
    var alignment: Alignment = .leading

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, alignment: alignment)
    }

    private struct Control: View {
        let configuration: Configuration
        let alignment: Alignment
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Desk.accent)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: alignment)
                .contentShape(Rectangle())
                .background(Desk.accent.opacity(configuration.isPressed ? 0.16 : hovered && enabled ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 5))
                .opacity(enabled ? 1 : 0.38)
                .onHover { hovered = $0 }
        }
    }
}
