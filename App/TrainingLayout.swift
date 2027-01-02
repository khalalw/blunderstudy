import SwiftUI
import TrainerCore

/// A forecast replaces the controls at the same width as the original task.
enum TrainingInspector {
    static let practice: CGFloat = 288
    static let thinking: CGFloat = 324
    static let lab: CGFloat = 278
}

/// Keep the status on one leading row. On macOS a labeled circular
/// ProgressView puts a small caption below the spinner.
struct MoveCheckProgress: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("Checking your move…").foregroundStyle(Desk.muted)
        }
    }
}

/// Only the window sets the board's bounds. Changes in feedback stay inside the inspector.
struct TrainingLayout<Board: View, Inspector: View, Header: View, Footer: View>: View {
    let inspectorWidth: CGFloat
    let practice: Bool
    let physical: TrainingTurn?
    let allowsFocus: Bool
    let focusClock: AnyView?
    let fillsHeight: Bool
    @Environment(\.trainingBoard) private var trainingBoard
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @State private var owner = UUID()
    @State private var boardBusy = false
    let board: () -> Board
    let inspector: () -> Inspector
    let header: () -> Header
    let footer: () -> Footer

    init(inspectorWidth: CGFloat, practice: Bool = false, physical: TrainingTurn? = nil,
         allowsFocus: Bool? = nil, focusClock: AnyView? = nil, fillsHeight: Bool = false,
         @ViewBuilder board: @escaping () -> Board,
         @ViewBuilder inspector: @escaping () -> Inspector,
         @ViewBuilder header: @escaping () -> Header = { EmptyView() },
         @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }) {
        self.inspectorWidth = inspectorWidth
        self.practice = practice
        self.physical = physical
        self.allowsFocus = allowsFocus ?? (physical?.phase == .answer && physical?.play != nil)
        self.focusClock = focusClock
        self.fillsHeight = fillsHeight
        self.board = board
        self.inspector = inspector
        self.header = header
        self.footer = footer
    }

    var body: some View {
        let usingBoard = physical != nil && trainingBoard?.enabled == true
        FocusBoard(available: allowsFocus && !usingBoard, clock: focusClock) { focused in
            layout(hideInspector: focused)
        }
    }

    private func layout(hideInspector: Bool) -> some View {
        GeometryReader { bounds in
            let reserved = hideInspector ? 0 : inspectorWidth + 56
            let edge = max(0, min(bounds.size.width - reserved, bounds.size.height))
            HStack(spacing: hideInspector ? 0 : 8) {
                let mounted = trainingBoard?.owner == owner && physical?.phase == .answer
                let focused = mounted && trainingBoard?.focused == true
                let syncing = mounted && trainingBoard?.awaitingSync == true
                let locked = focused || syncing
                let acceptsKeys = physical?.phase == .answer || physical?.phase == .feedback
                board().frame(width: edge, height: fillsHeight ? bounds.size.height : edge)
                    .transformEnvironment(\.threatDisplay) { if hideInspector { $0 = nil } }
                    .onPreferenceChange(BoardInputBusy.self) { boardBusy = $0 }
                    .disabled(locked)
                    .opacity(focused ? 0 : 1)
                    .accessibilityHidden(focused)
                    .allowsHitTesting(!locked)
                    .overlay {
                        if focused {
                            Label("Play on Chessnut", systemImage: "square.grid.3x3")
                                .foregroundStyle(Desk.muted).font(.trainingTitle)
                        }
                    }
                    .frame(maxWidth: .infinity)
                VStack(spacing: 0) {
                    header()
                    GeometryReader { available in
                        controls(height: available.size.height)
                    }
                    footer()
                }
                .frame(width: inspectorWidth, height: bounds.size.height)
                .padding(.horizontal, 24).background(Desk.surface)
                .environment(\.practiceKeys, acceptsKeys && !hideInspector && !boardBusy && !syncing)
                .overlay(alignment: .leading) { Rectangle().fill(Desk.rule).frame(width: 1) }
                .collapseInspector(hideInspector)
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
        .background(Desk.base)
        .background {
            if let physical, let trainingBoard {
                TrainingMount(board: trainingBoard, owner: owner, turn: physical)
            }
        }
    }

    private func controls(height: CGFloat) -> some View {
        // Keep short prompts still and let taller feedback scroll below any fixed header.
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if chessnutEnabled, let physical, let trainingBoard {
                    TrainingInputControls(board: trainingBoard, phase: physical.phase)
                }
                inspector()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, fillsHeight ? 14 : 26)
            // Give a nested move list a finite proposal. Taller content can still scroll.
            .frame(minHeight: practice ? min(height, 360) : height,
                   idealHeight: fillsHeight ? height : nil, alignment: .topLeading)
        }
        .defaultScrollAnchor(practice ? UnitPoint(x: 0, y: 1 / 3) : .topLeading, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: inspectorWidth, height: height)
    }
}

/// Leave the board and the way forward in place as the explanation changes.
struct FeedbackActions<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 14) {
            Divider()
            actions()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 18)
    }
}

struct PracticeExplore<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @AppStorage("showThreats") private var showThreats = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("Explore", systemImage: expanded ? "chevron.down" : "chevron.right") {
                expanded.toggle()
            }.buttonStyle(.plain).font(.headline)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help("Threats, analysis and practice against Maia when available")
            if expanded {
                ThreatControls()
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if showThreats { expanded = true } }
    }
}

// A hidden workspace page must never receive events from the board.
private struct TrainingMount: View {
    let board: TrainingBoard
    let owner: UUID
    let turn: TrainingTurn
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var scene

    private struct Request: Equatable {
        let active: Bool
        let id: String
        let position: Position
        let phase: TrainingTurn.Phase
        let move: Move?
        let playable: Bool
        let showingHint: Bool
    }

    var body: some View {
        let request = Request(active: enabled && scene == .active, id: turn.id, position: turn.position,
                              phase: turn.phase, move: turn.lastMove, playable: turn.play != nil,
                              showingHint: turn.showingHint)
        Color.clear
            .onChange(of: request, initial: true) {
                if request.active { board.mount(turn, owner: owner) }
                else { board.leave(owner) }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                if board.owner == owner { board.sleep() }
            }
            .onDisappear { board.leave(owner) }
    }
}
