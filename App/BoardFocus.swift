import SwiftUI
import TrainerCore

// Only the uncovered board can ask the workspace to hide its navigation.
struct BoardFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

struct FocusBoard<Content: View>: View {
    let available: Bool
    var clock: AnyView?
    @ViewBuilder let content: (Bool) -> Content
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.isEnabled) private var enabled
    @State var requested = false

    var body: some View {
        let canFocus = available && online?.locked == false
        let active = requested && canFocus
        VStack(spacing: 0) {
            if active {
                HStack(spacing: 16) {
                    clock
                    Spacer(minLength: 0)
                    Button("Exit Focus", systemImage: "arrow.down.right.and.arrow.up.left") {
                        requested = false
                    }
                    .buttonStyle(DeskButton())
                }
                .padding(.horizontal, 18).padding(.vertical, 6)
                .background(Desk.base)
            }
            content(active)
        }
        .toolbar {
            if enabled && canFocus && !active {
                ToolbarItem(placement: .primaryAction) {
                    Button("Focus mode", systemImage: "viewfinder") { requested = true }
                        .labelStyle(.iconOnly)
                        .help("Focus mode hides the sidebar and side panels")
                }
                .boardToolbarStyle()
            }
        }
        .preference(key: BoardFocusKey.self, value: enabled && active)
        .onChange(of: canFocus) { if !canFocus { requested = false } }
    }
}

extension View {
    // Keep the original inspector alive. It owns running searches, Sparring
    // clocks, physical input and existing Escape and arrow-key bindings.
    func collapseInspector(_ collapsed: Bool) -> some View {
        frame(width: collapsed ? 0 : nil)
            .clipped()
            .opacity(collapsed ? 0 : 1)
            .allowsHitTesting(!collapsed)
            .accessibilityHidden(collapsed)
    }
}

struct ReplayClocks: View {
    let game: Game
    let ply: Int

    var body: some View {
        let readings = game.replayClocks
        let last = (max(0, ply - 2)..<ply).clamped(to: readings.indices)
        if last.contains(where: { readings[$0] != nil }) {
            ForEach([BoardPerspective.white, .black], id: \.self) { side in
                let index = last.first { game.positions[$0].turn == side }
                Text(side.rawValue.capitalized + "  " + (index.flatMap { readings[$0] } ?? "—"))
                    .monospacedDigit().fontWeight(.medium).frame(minWidth: 116, alignment: .leading)
            }
        }
    }
}
