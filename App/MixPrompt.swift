import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var blindMix = false
    @Entry var practiceKeys = true
}

// Scope letter keys to visible actions. Keep each button's normal Return
// binding and leave the promotion selector's N for a knight untouched.
extension View {
    func practiceKey(_ key: KeyEquivalent, when active: Bool = true, action: @escaping () -> Void) -> some View {
        background { if active { PracticeKey(key: key, action: action) } }
    }
}

private struct PracticeKey: View {
    let key: KeyEquivalent
    let action: () -> Void
    @Environment(\.practiceKeys) private var available
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if available && enabled {
            Button {
                if let event = NSApp.currentEvent, event.type == .keyDown,
                   event.isARepeat || event.window?.firstResponder is NSText { return }
                action()
            } label: { Color.clear }
            .keyboardShortcut(key, modifiers: [])
            .buttonStyle(.plain).focusable(false)
            .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct MixPrompt: View {
    let turn: BoardPerspective
    let hint: (() -> Void)?
    let skip: () -> Void
    var scored = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TurnHeading(turn: turn)
            Text("Play the move you would choose in a game.").foregroundStyle(.secondary)
            Divider()
            HintButton(scored: scored, action: hint).buttonStyle(DeskButton(wide: true))
            Button("Skip position", action: skip).buttonStyle(.plain).foregroundStyle(Desk.muted)
                .practiceKey("s", action: skip).help("Skip position (S)")
        }
    }
}

struct MixFinish: ToolbarContent {
    let disabled: Bool
    let finish: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            FinishSessionButton(finish: finish)
                .help("End session (Esc)").keyboardShortcut(.cancelAction).disabled(disabled)
        }
        .boardToolbarStyle()
    }
}

/// Recognizing a position preserves its review. A due-only set skips it
/// rather than introducing a new position.
struct DecisionPrompt: View {
    let library: Library
    let decision: Decision
    let unscored: Bool
    let hint: (() -> Void)?
    @State private var noReplacement = false
    @AppStorage(PieceMovement.key) private var pieceMovement = PieceMovement.both

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TurnHeading(turn: decision.position.turn)
            Text("Play the move you would choose in a game.").foregroundStyle(.secondary)
            Divider()
            HintButton(scored: !unscored, action: hint).buttonStyle(DeskButton(wide: true))
            let action = library.practice.active?.reviewsOnly == true ? "Skip position" : "Try another"
            Button(action, action: replace)
                .practiceKey("s", action: replace)
                .buttonStyle(.plain).foregroundStyle(Desk.muted)
                .help("I remember this position (S)").accessibilityLabel("I remember this · \(action)")
            if noReplacement {
                Text("No other eligible position right now.").font(.callout).foregroundStyle(.secondary)
            }
            Text(pieceMovement.guidance).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func replace() {
        library.edit { practice in
            noReplacement = !practice.replaceRemembered(library: library.games, analyses: library.analyses)
        }
    }
}
