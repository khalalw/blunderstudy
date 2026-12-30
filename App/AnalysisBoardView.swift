import SwiftUI
import TrainerCore

/// The sidebar retains a session for the life of the window. Linked boards
/// have their own temporary lines and pause state.
@MainActor @Observable
final class AnalysisSession {
    var tree: AnalysisBoard
    var flipped = false
    var paused = false

    init(_ tree: AnalysisBoard) { self.tree = tree }

    func reset(to position: Position, side: BoardPerspective) throws {
        tree = try AnalysisBoard(start: position)
        flipped = side == .black
        paused = false
    }
}

struct LinkedAnalysis {
    let session: AnalysisSession
    let side: BoardPerspective?
    let library: Library?
    let gameID: String?
    let reference: Bool
    let threatAccess: ThreatAccess
}

extension EnvironmentValues {
    @Entry var linkedAnalysis: Binding<LinkedAnalysis?>?
}

extension Binding where Value == LinkedAnalysis? {
    /// Validate a reply against the visible position before presenting the temporary tree.
    @MainActor func openAnalysis(_ tree: AnalysisBoard, adding reply: Move? = nil, from visible: Position? = nil,
                                 side: BoardPerspective?, library: Library? = nil, gameID: String? = nil,
                                 reference: Bool = false, threatAccess: ThreatAccess = .review) throws {
        guard wrappedValue == nil else { return }
        var tree = tree
        if let reply {
            guard tree.position == visible, tree.play(reply) else { throw LabError.invalid }
        }
        wrappedValue = LinkedAnalysis(session: AnalysisSession(tree), side: side, library: library,
                                      gameID: gameID, reference: reference, threatAccess: threatAccess)
    }
}

/// Keep the source mounted so Back restores its exact ply, scroll and selections.
/// Place this around the whole workspace, including any controls above the board.
private struct AnalysisHost: ViewModifier {
    let backTitle: String
    let gameReview: Bool
    @State private var active: LinkedAnalysis?

    func body(content: Content) -> some View {
        content
            .environment(\.linkedAnalysis, $active)
            .workspaceCovered(active != nil)
            .overlay {
                if let active {
                    AnalysisBoardView(session: active.session, perspective: active.side,
                                      library: active.library, gameID: active.gameID, reference: active.reference,
                                      gameReview: gameReview, threatAccess: active.threatAccess,
                                      backTitle: backTitle, onBack: { self.active = nil })
                }
            }
    }
}

extension View {
    @ViewBuilder func analysisHost(_ backTitle: String, enabled: Bool = true, gameReview: Bool = false) -> some View {
        if enabled { modifier(AnalysisHost(backTitle: backTitle, gameReview: gameReview)) }
        else { self }
    }
}

/// Build the exact prefix only on request. A puzzle supplies its visible moves
/// from the feedback screen, never an unseen continuation.
struct AnalysisLink: View {
    var title = "Analysis board"
    var side: BoardPerspective?
    var library: Library?
    var gameID: String?
    var reference = false
    enum Style { case standard, inline, inherited }
    var style: Style = .standard
    var begin: () throws -> AnalysisBoard = { try AnalysisBoard() }
    @Environment(\.linkedAnalysis) private var destination
    @Environment(\.linkedThreatAccess) private var threatAccess
    @State private var failed = false

    private var launch: some View {
        Button(title, systemImage: "arrow.triangle.branch") {
            guard let destination else { return }
            do {
                try destination.openAnalysis(begin(), side: side, library: library, gameID: gameID,
                                             reference: reference, threatAccess: threatAccess)
            } catch { failed = true }
        }
    }

    var body: some View {
        Group {
            switch style {
            case .standard: launch.buttonStyle(DeskButton())
            case .inline: launch.buttonStyle(QuietButton())
            case .inherited: launch
            }
        }
        .alert("Couldn’t replay this position", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
        .disabled(destination == nil)
    }
}

extension AnalysisBoard {
    var turnStatus: String {
        if history.ended != nil {
            if position.legalMoves.isEmpty { return position.inCheck ? "Checkmate" : "Stalemate" }
            return "Draw"
        }
        if !canPlay { return "End of line" }
        return "\(position.turn.rawValue.capitalized) to move"
    }
}

struct CopyFEN: View {
    let position: Position

    var body: some View {
        Button("Copy FEN", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(position.fen, forType: .string)
        }.help("Copy the current position as FEN")
    }
}

struct AnalysisBoardView: View {
    let session: AnalysisSession
    var perspective: BoardPerspective?
    let library: Library?
    var gameID: String?
    var reference = false
    var gameReview = false
    var threatAccess = ThreatAccess.review
    var backTitle = "Back"
    @State private var reading: AnalysisReading?
    var onBack: (() -> Void)?
    private var tree: AnalysisBoard { session.tree }
    @Environment(LocalEngine.self) private var engine
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    @State private var showSettings = false
    @State private var notice: String?
    @State private var setup: PositionEditor.Source?

    @ViewBuilder private var back: some View {
        if let onBack {
            WorkspaceBackButton(backTitle, escape: !showSettings) { onBack() }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if perspective == nil {
                HStack(spacing: 10) {
                    back
                    Text("Analyze").font(.displayTitle)
                    Text("Temporary lines").foregroundStyle(Desk.muted)
                    Spacer()
                    CopyFEN(position: tree.position)
                    Button("Flip", systemImage: "arrow.up.arrow.down") { session.flipped.toggle() }
                    Button("Set position…") { setup = .manual }
                    if chessnutEnabled && onBack == nil {
                        Button("From board…", systemImage: "square.grid.3x3") { setup = .chessnut }
                            .fixedSize()
                            .help("Copy a study position from a Chessnut Pro")
                    }
                }
                .buttonStyle(DeskButton(inset: 10))
                .padding(.horizontal, 22).padding(.vertical, 12)
                .workspaceDestination(item: $setup) { source in
                    PositionEditor(initial: tree.position, flipped: session.flipped, source: source) { position, side in
                        do {
                            try session.reset(to: position, side: side)
                            notice = nil
                        } catch { notice = error.localizedDescription }
                        setup = nil
                    }
                }
                Divider()
            }
            TrainingLayout(inspectorWidth: perspective == nil ? 300 : TrainingInspector.practice, allowsFocus: true) {
                let side = perspective ?? (session.flipped ? BoardPerspective.black : .white)
                ChessBoard(position: tree.position, side: side,
                           highlight: tree.lastMove, replayPly: tree.ply,
                           sound: perspective == nil || gameReview ? .analysis : nil,
                           play: tree.canPlay ? { play($0) } : nil)
                    .evaluationBar(boardScore, side: side)
            } inspector: {
                VStack(alignment: .leading, spacing: 12) {
                    if perspective != nil {
                        HStack {
                            back
                            Spacer()
                            CopyFEN(position: tree.position).buttonStyle(DeskButton())
                        }
                    }
                    HStack {
                        Text(tree.turnStatus).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let fork = tree.gameFork {
                            BackToFork { session.tree.goBack(to: fork) }
                        } else if tree.canPlay {
                            Text(perspective == nil ? "Play either side" : "Temporary analysis")
                                .font(.callout).foregroundStyle(Desk.muted)
                        }
                    }.frame(minHeight: 26)
                    if (perspective == nil || gameReview), let library, !library.showsOpeningNames {
                        HiddenOpening(library: library)
                    }
                    if tree.canPlay && setup == nil { analysis }
                    if let notice { Text(notice).foregroundStyle(Desk.accent) }
                    Divider()
                    navigation
                    ThreatControls()
                }
            }
            .threatReview(tree.position, previous: tree.history.boards.dropLast().last, access: threatAccess)
            .id(tree.id)
            .onPreferenceChange(AnalysisReading.Key.self) { reading = $0 }
        }
        .background(Desk.base)
        .onChange(of: tree.position, initial: true) { _, board in
            notice = nil
            library?.sawAnalysisBoard(board, gameID: gameID)
            if reference {
                Task { _ = try? await ReferencePuzzleStore.shared.expose(board) }
            }
        }
    }

    private var boardScore: WhiteEvaluation? {
        guard (perspective == nil || gameReview), library?.showsOpeningNames != false,
              tree.canPlay, setup == nil, !session.paused, let reading,
              reading.search == AnalysisSearch(tree, engine: engine) else { return nil }
        return reading.score
    }

    @ViewBuilder private var analysis: some View {
        if session.paused {
            HStack {
                Text("Analysis paused").foregroundStyle(Desk.muted)
                Spacer()
                Button("Resume", systemImage: "play.fill") { session.paused = false }
                    .buttonStyle(DeskButton())
            }
        } else {
            LiveAnalysis(tree: tree, showSettings: $showSettings, pause: { session.paused = true }) { moves in
                do { try session.tree.openVariation(moves) }
                catch { notice = "This variation can’t be played here." }
            }
        }
    }

    private var navigation: some View {
        let choices = tree.continuations
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button("Start", systemImage: "backward.end.fill") { session.tree.goBack(to: 0) }
                    .disabled(tree.ply == 0)
                Button("Back", systemImage: "chevron.left") { session.tree.goBack(to: tree.ply - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(tree.ply == 0)
                Spacer()
                let number = tree.position.fullmoveNumber
                Text(tree.gameFork == nil ? "Move \(number)" : "Variation · Move \(number)")
                    .font(.callout.monospacedDigit()).foregroundStyle(Desk.muted)
                Spacer()
                Button("Forward", systemImage: "chevron.right") {
                    if let next = tree.continuations.first { play(next) }
                }.keyboardShortcut(.rightArrow, modifiers: []).disabled(choices.isEmpty)
            }.labelStyle(.iconOnly).buttonStyle(DeskButton())
            if tree.currentID != 0 || !choices.isEmpty {
                let moves = tree.mainLine
                MoveList(root: tree.root, count: moves.count, ply: tree.ply, tree: tree,
                         select: { session.tree.select($0) }) { index in
                    let ply = index + (tree.root.turn == .black ? 1 : 0)
                    let side = ply.isMultiple(of: 2) ? "White" : "Black"
                    let label = "Move \(tree.root.fullmoveNumber + ply / 2), \(side)"
                    NotationButton(step: moves[index], label: label, selected: tree.currentID == moves[index].id) {
                        session.tree.select(Array(moves.prefix(index + 1)))
                    }
                }
                .containerRelativeFrame(.vertical) { height, _ in max(140, height - 392) }
                VariationReplies(tree: tree, play: play)
            }
        }
    }

    private func play(_ move: Move) {
        if !session.tree.play(move) { notice = "That move is unavailable." }
    }
}
