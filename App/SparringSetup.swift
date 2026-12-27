import AppKit
import Combine
import SwiftUI
import TrainerCore

/// Play and “Play this out” share the same setup controls.
struct SparringSetup: View {
    private let openGames: (() -> Void)?
    private let board: AnalysisBoard?
    private let perspective: BoardPerspective
    private let backTitle: String
    private enum ColorChoice { case white, black, random }
    @State private var color: ColorChoice
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @State private var useChessnut = false
    private var chessnut: Bool { chessnutEnabled && useChessnut }
    @AppStorage("sparring.maia") private var maia = true
    @AppStorage("sparring.elo") private var elo = 1500
    @AppStorage("sparring.skill") private var skill = 6
    @State private var coaching = false
    @State private var timing = SparringTimeChoice()
    @State private var installed: Bool?
    @State private var installationCheck = 0
    @State private var editing = false
    @State private var problem: String?
    @Environment(LocalEngine.self) private var engine
    @Environment(\.playLocalGame) private var play
    @Environment(\.closeWorkspace) private var close

    init(openGames: (() -> Void)? = nil, board: AnalysisBoard? = nil, side: BoardPerspective = .white,
         backTitle: String = "Back to game") {
        self.backTitle = backTitle
        self.openGames = openGames
        self.board = board
        perspective = side
        _color = State(initialValue: side == .white ? .white : .black)
    }

    private var usesCoaching: Bool { coaching && !timing.timed }
    private var missingStockfish: Bool { (!maia || usesCoaching) && engine.url == nil }
    private var ready: Bool { (!maia || installed == true) && !missingStockfish && timing.valid }
    private var startTitle: String { chessnut ? "Connect Chessnut" : "Start game" }

    var body: some View {
        if let board {
            TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true) {
                ChessBoard(position: board.position, side: fixedSide ?? perspective, highlight: board.history.moves.last)
            } inspector: {
                VStack(alignment: .leading, spacing: 16) {
                    WorkspaceBackButton(backTitle, wide: true, action: close)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Play this out").font(.displayTitle).accessibilityAddTraits(.isHeader)
                        Text("Move \(board.position.fullmoveNumber) · \(board.position.turn.rawValue.capitalized) to move")
                            .foregroundStyle(Desk.muted)
                    }
                    controls
                    startButton.keyboardShortcut(.defaultAction)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Sparring", systemImage: "person.2")
                        .font(.trainingTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let openGames {
                        Button("From my games…", action: openGames)
                            .buttonStyle(QuietButton())
                            .help("Open a game, select a move and choose Play this out.")
                    }
                }
                controls
                HStack(spacing: 10) {
                    Button("Set position…", systemImage: "square.and.pencil") { editing = true }
                        .buttonStyle(DeskButton(wide: true)).fixedSize(horizontal: true, vertical: false)
                        .disabled(!ready)
                    startButton
                }.frame(maxHeight: .infinity, alignment: .bottom)
            }
            .workspaceDestination(isPresented: $editing) {
                PositionEditor(initial: nil, play: true, player: chooseSide(), playTitle: {
                    chessnut ? "Play on Chessnut" : (maia ? "Play Maia" : "Play Stockfish")
                }) { position, player in
                    editing = false
                    start(position: position, side: player)
                }
            }
        }
    }

    private var startButton: some View {
        Button { start(side: chooseSide()) } label: {
            ViewThatFits(in: .horizontal) {
                Label(startTitle, systemImage: chessnut ? "square.grid.3x3" : "play.fill")
                Text(startTitle).lineLimit(1).minimumScaleFactor(0.9)
            }
        }
        .buttonStyle(DeskButton(primary: true, wide: true))
        .disabled(!ready)
        .help("Play locally. Finished games are saved separately for review and puzzles.")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    fieldLabel("Opponent")
                    HStack(spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            SparringSegments(title: "Opponent", selection: $maia,
                                             options: [("Maia", true), ("Stockfish", false)])
                                .frame(minWidth: 154)
                            Picker("Opponent", selection: $maia) {
                                Text("Maia").tag(true)
                                Text("Stockfish").tag(false)
                            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                        }
                        strength.fixedSize()
                    }
                }
                GridRow {
                    fieldLabel("Play as")
                    SparringSegments(title: "Play as", selection: $color,
                                     options: [("White", .white), ("Black", .black), ("Random", .random)])
                }
                GridRow {
                    fieldLabel("Clock")
                    SparringSegments(title: "Clock", selection: $timing.preset,
                                     options: SparringTimeChoice.Preset.allCases.map { ($0.rawValue, $0) })
                        .help("Minutes per side + seconds added after each move")
                }
            }
            if timing.preset == .custom { SparringTimeFields(timing: $timing) }
            Divider()
            if chessnutEnabled {
                option("Use Chessnut", icon: "square.grid.3x3", isOn: $useChessnut)
                    .help("Set up the pieces either way. You can switch sides before play starts.")
            }
            if timing.timed {
                option("Instant replies", icon: "bolt", isOn: $timing.instant)
                    .help("Skip the wait after a move is chosen. Calculation still uses clock time.")
                Text("No takebacks or coaching. Analyze after the game.")
                    .font(.callout).foregroundStyle(Desk.muted)
            } else {
                option("Stockfish feedback", icon: "chart.xyaxis.line", isOn: $coaching)
                    .help("Pause for a local Stockfish estimate after each of your moves.")
            }
            if maia && installed == false {
                ResourcesSettingsLink { Text(MaiaOpponent.included ? "Maia needs repair. Check Resources." : "Set up Maia in Resources") }
                    .font(.callout)
            }
            if missingStockfish {
                AnalysisSettingsLink { Text("Connect local Stockfish in Settings") }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(Desk.warning) }
        }
        .task(id: installationCheck) {
            let available = await MaiaOpponent.verifiedInstallation()
            if !Task.isCancelled { installed = available }
        }
        .onChange(of: chessnutEnabled) { if !chessnutEnabled { useChessnut = false } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            installationCheck += 1
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).foregroundStyle(Desk.muted).fixedSize().accessibilityHidden(true)
    }

    @ViewBuilder private var strength: some View {
        if maia {
            Picker("Playing style", selection: $elo) {
                ForEach(Array(stride(from: 600, through: 2400, by: 100)), id: \.self) { level in
                    Text("≈ \(String(level)) Elo").tag(level)
                }
            }.labelsHidden()
                .help("Maia imitates human moves at this level. Actual strength varies.")
        } else {
            Picker("Stockfish skill", selection: $skill) {
                ForEach(0...20, id: \.self) { level in
                    Text("Skill \(level)").tag(level)
                }
            }.labelsHidden().help("Stockfish skill from 0 to 20")
        }
    }

    private func option(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 16).foregroundStyle(Desk.muted).accessibilityHidden(true)
                Text(title).font(.body)
                Spacer(minLength: 6)
            }
        }.toggleStyle(.switch).controlSize(.small).accessibilityLabel(title)
    }

    private var fixedSide: BoardPerspective? {
        switch color {
        case .white: .white
        case .black: .black
        case .random: nil
        }
    }

    private func chooseSide() -> BoardPerspective {
        fixedSide ?? (Bool.random() ? .white : .black)
    }

    private func start(position: Position = Position(), side: BoardPerspective) {
        if maia && !MaiaOpponent.installed { installed = false }
        guard ready else { return }
        do {
            let line = try board?.history ?? LabLine(start: position)
            let opponent: SparringOpponent = maia ? .maia(elo: elo) : .stockfish(skill: skill)
            play(try LocalGame(line: line, side: side, opponent: opponent, coaching: usesCoaching,
                               control: timing.control, instant: timing.timed && timing.instant, chessnut: chessnut))
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Keep native arrow keys and accessibility while distributing each row across the same width.
private struct SparringSegments<Value: Equatable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let options: [(String, Value)]

    func makeNSView(context: Context) -> NSSegmentedControl {
        let view = NSSegmentedControl(labels: options.map { $0.0 }, trackingMode: .selectOne,
                                      target: context.coordinator, action: #selector(Coordinator.choose))
        view.segmentDistribution = .fillEqually
        view.selectedSegmentBezelColor = NSColor(Desk.segmentFill)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setAccessibilityLabel(title)
        return view
    }

    func updateNSView(_ view: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        view.selectedSegment = options.firstIndex { $0.1 == selection } ?? -1
        view.isEnabled = context.environment.isEnabled
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject {
        var parent: SparringSegments
        init(parent: SparringSegments) { self.parent = parent }

        @objc func choose(_ control: NSSegmentedControl) {
            guard parent.options.indices.contains(control.selectedSegment) else { return }
            parent.selection = parent.options[control.selectedSegment].1
        }
    }
}

struct SparringLink: View {
    let item: LibraryGame
    let ply: Int
    @State private var showing = false

    var body: some View {
        Button("Play this out") { showing = true }
            .buttonStyle(DeskButton())
            .workspaceDestination(isPresented: $showing) {
                // Replay only the legal prefix so repetition and the move clock carry over.
                SparringReview(board: try? AnalysisBoard(game: item.game, ply: ply), side: item.side,
                               localOnly: item.requiresLocalAnalysis)
            }
    }
}

/// Keep the original game, filters and move selection mounted until Finish.
struct SparringReview: View {
    let board: AnalysisBoard?
    let side: BoardPerspective
    var backTitle = "Back to game"
    var localOnly = false
    @State private var game: LocalGame?
    @Environment(\.closeWorkspace) private var close

    var body: some View {
        if let game {
            LocalGameView(game: game, close: close)
        } else if let board, board.canPlay {
            SparringSetup(board: board, side: side, backTitle: backTitle)
                .environment(\.playLocalGame, { initial in
                    var next = initial
                    next.localOnly = localOnly
                    game = next
                })
        } else {
            ContentUnavailableView {
                Label("Choose an earlier move", systemImage: "backward.end")
            } description: {
                Text("Sparring needs a legal position where play can continue.")
            } actions: {
                WorkspaceBackButton(backTitle, action: close)
            }
        }
    }
}
