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
    let feedback: Bool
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

    init(inspectorWidth: CGFloat, practice: Bool = false, physical: TrainingTurn? = nil, feedback: Bool = false,
         allowsFocus: Bool? = nil, focusClock: AnyView? = nil, fillsHeight: Bool = false,
         @ViewBuilder board: @escaping () -> Board,
         @ViewBuilder inspector: @escaping () -> Inspector,
         @ViewBuilder header: @escaping () -> Header = { EmptyView() },
         @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }) {
        self.inspectorWidth = inspectorWidth
        self.practice = practice
        self.feedback = feedback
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
            let boardTop = (bounds.size.height - edge) / 2 + ChessBoard.defaultCoordinateInset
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
                        controls(height: available.size.height, boardTop: boardTop)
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

    @ViewBuilder private var inputControls: some View {
        if chessnutEnabled, let physical, let trainingBoard {
            TrainingInputControls(board: trainingBoard, phase: physical.phase)
        }
    }

    private func controls(height: CGFloat, boardTop: CGFloat) -> some View {
        let inset: CGFloat = fillsHeight ? 14 : 26
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !feedback { inputControls }
                inspector()
                if feedback { inputControls }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Allow for the space above the capital letters of the heading.
            .padding(.top, feedback ? boardTop - 5 : inset)
            .padding(.bottom, feedback ? 32 : inset)
            // Bound the explanation or move list. Expanded tools can still outgrow the inspector.
            .frame(minHeight: practice ? min(height, 360) : height,
                   idealHeight: feedback || fillsHeight ? height : nil, alignment: .topLeading)
        }
        .defaultScrollAnchor(practice && physical?.phase != .feedback
                             ? UnitPoint(x: 0, y: 1 / 3) : .topLeading, for: .alignment)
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

/// Keep Return on retry until the player opts to see the solution.
struct PracticeActions: View {
    let retry: (() -> Void)?
    let nextTitle: String
    let next: (() -> Void)?
    var retryByDefault = false
    var checking = false

    var body: some View {
        HStack(spacing: 8) {
            if let retry {
                Button("Try again", action: retry)
                    .buttonStyle(DeskButton(primary: retryByDefault, wide: true))
                    .keyboardShortcut(retryByDefault ? .defaultAction : nil)
                    .practiceKey("r", action: retry).help("Try again (R)")
            }
            if let next {
                Button("Done", action: next)
                    .buttonStyle(DeskButton(primary: !retryByDefault, wide: true))
                    .keyboardShortcut(retryByDefault ? nil : .defaultAction)
                    .practiceKey("n", action: next).help("\(nextTitle) (N)")
                    .disabled(checking)
            }
        }
    }
}

/// The menu closes before a workspace or note opens. Keep both presentations
/// and the number shortcuts on the persistent feedback view.
struct PracticeMore<Actions: View>: View {
    var sparring: PracticeSparring?
    var expanded: Binding<Bool>?
    var reflection: PracticeReflection?
    @ViewBuilder let actions: () -> Actions
    @State private var playing = false
    @State private var noting = false

    var body: some View {
        Menu {
            actions()
            if let sparring {
                Button("Play this out against Maia", systemImage: "person.2") {
                    sparring.playback = nil
                    playing = true
                }
            }
            ThreatMenuToggle()
            if let reflection {
                Button(reflection.selected == nil ? "Add note…" : "Edit note…", systemImage: "square.and.pencil") {
                    noting = true
                }
            }
            if let expanded {
                Divider()
                Toggle("Position details", isOn: expanded)
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(Desk.muted)
        .workspaceDestination(isPresented: $playing) { sparring?.review }
        .popover(isPresented: $noting) {
            if let reflection {
                ReflectionChoices(selected: reflection.selected, save: save)
                    .padding(14)
                    .onExitCommand { noting = false }
            }
        }
        .practiceKey("1", when: reflection != nil) { save(.unseen) }
        .practiceKey("2", when: reflection != nil) { save(.misjudged) }
        .practiceKey("3", when: reflection != nil) { save(.rushed) }
        .practiceKey("4", when: reflection != nil) { save(.plan) }
        .onChange(of: reflection?.answer.id) { noting = false }
        ThreatControls(showsToggle: false)
    }

    private func save(_ reason: PracticeReason?) {
        noting = false
        reflection?.save(reason)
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
