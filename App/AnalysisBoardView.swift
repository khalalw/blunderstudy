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

struct AnalysisBoardView: View {
    let session: AnalysisSession
    var perspective: BoardPerspective?
    let library: Library?
    var gameID: String?
    var reference = false
    var gameReview = false
    var threatAccess = ThreatAccess.review
    var backTitle = "Back"
    @State private var reading: Reading?
    var onBack: (() -> Void)?
    private var tree: AnalysisBoard { session.tree }
    @Environment(LocalEngine.self) private var engine
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    @State private var showSettings = false
    @State private var notice: String?
    @State private var setup: PositionEditor.Source?

    private var copyFEN: some View {
        Button("Copy FEN") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tree.position.fen, forType: .string)
        }
    }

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
                    copyFEN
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
                            copyFEN.buttonStyle(DeskButton())
                        }
                    }
                    HStack {
                        Text(status).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let fork = tree.gameFork {
                            Button("Back to fork") { session.tree.goBack(to: fork) }
                                .buttonStyle(QuietButton())
                                .keyboardShortcut(.leftArrow, modifiers: .command)
                                .help("Return to the position where you left the game line  ⌘←")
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
            .onPreferenceChange(ReadingKey.self) { reading = $0 }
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
              let connection = engine.interactiveSession, reading.search == searchID(connection) else { return nil }
        return reading.score
    }

    private func searchID(_ connection: UUID) -> SearchID {
        SearchID(root: tree.id, connection: connection, profile: engine.interactive, moves: tree.history.moves)
    }

    fileprivate struct Reading: Equatable {
        let search: SearchID
        let score: WhiteEvaluation
    }

    fileprivate struct ReadingKey: PreferenceKey {
        static let defaultValue: Reading? = nil
        static func reduce(value: inout Reading?, nextValue: () -> Reading?) { value = nextValue() ?? value }
    }

    fileprivate struct SearchID: Hashable {
        let root: UUID
        let connection: UUID
        let profile: AnalysisProfile
        let moves: [Move]
    }

    @ViewBuilder private var analysis: some View {
        if let connection = engine.interactiveSession {
            if session.paused {
                HStack {
                    Text("Analysis paused").foregroundStyle(Desk.muted)
                    Spacer()
                    Button("Resume", systemImage: "play.fill") { session.paused = false }
                        .buttonStyle(DeskButton())
                }
            } else {
                @Bindable var settings = engine
                LiveSearch(line: tree.history, search: searchID(connection), pause: { session.paused = true },
                           settings: { showSettings = true }) { moves in
                    do { try session.tree.openVariation(moves) }
                    catch { notice = "This variation can’t be played here." }
                }
                // A new root resets the layout. Within it, the whole path matters
                // because identical diagrams can have different repetition histories.
                .id(searchID(connection))
                // Keep the editor open while its changes restart the search.
                .popover(isPresented: $showSettings, attachmentAnchor: .point(.topTrailing)) {
                    ProfileEditor(title: "Stockfish", profile: $settings.interactive, interactive: true)
                        .frame(width: 280).padding()
                        .onExitCommand { showSettings = false }
                }
            }
        } else {
            AnalysisSettingsLink { Text("Connect Stockfish in Settings") }.buttonStyle(DeskButton())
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
                AnalysisMoves(session: session)
            }
            if tree.gameFork != nil && choices.count > 1 {
                HStack {
                    Text("Replies").foregroundStyle(Desk.muted)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(choices, id: \.self) { move in
                                let san = tree.position.san(move)
                                Button(san) { play(move) }.buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }

    private var status: String {
        if tree.history.ended != nil {
            if tree.position.legalMoves.isEmpty { return tree.position.inCheck ? "Checkmate" : "Stalemate" }
            return "Draw"
        }
        if !tree.canPlay { return "End of line" }
        return "\(tree.position.turn.rawValue.capitalized) to move"
    }

    private func play(_ move: Move) {
        if !session.tree.play(move) { notice = "That move is unavailable." }
    }
}

/// Each visible path has its own results. Removing this view on navigation
/// or pause cancels the debounce and any in-flight Stockfish search.
private struct LiveSearch: View {
    let line: LabLine
    let search: AnalysisBoardView.SearchID
    let pause: () -> Void
    let settings: () -> Void
    let select: ([String]) -> Void
    @Environment(LocalEngine.self) private var engine
    @State private var candidates = [CandidateLine]()
    @State private var complete = false
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Stockfish").font(.headline)
                if error != nil {
                    Button("Retry", systemImage: "arrow.clockwise") { attempt += 1 }
                } else if let first = candidates.first {
                    Text("Depth \(first.depth)").monospacedDigit().foregroundStyle(Desk.muted)
                        .help("Positive scores favor White. Negative scores favor Black.")
                } else {
                    Text(complete ? "No lines" : "Analyzing…").foregroundStyle(Desk.muted)
                }
                Spacer()
                if !complete && error == nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Analyzing position")
                        .accessibilityHidden(candidates.isEmpty)
                }
                Button("Pause", systemImage: "pause.fill", action: pause)
                    .help("Pause automatic analysis on this board")
                Button("Analysis settings", systemImage: "slider.horizontal.3", action: settings)
                    .help("Stockfish settings")
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.callout).frame(minHeight: 20)
            if let error { Text(error).foregroundStyle(Desk.accent) }
            CandidateRows(candidates: candidates, select: select)
                .frame(minHeight: CGFloat(search.profile.lines) * CandidateRows.rowHeight, alignment: .topLeading)
        }
        .preference(key: AnalysisBoardView.ReadingKey.self, value: candidates.first.map {
            AnalysisBoardView.Reading(search: search, score: $0.evaluation)
        })
        .task(id: attempt) {
            error = nil
            complete = false
            candidates = []
            do {
                try await Task.sleep(for: .milliseconds(150))
                let result = try await engine.explore(line: line) { update in
                    if !Task.isCancelled { candidates = update }
                }
                try Task.checkCancellation()
                candidates = result
                complete = true
            } catch {
                guard !Task.isCancelled else { return }
                candidates = []
                self.error = error.localizedDescription
            }
        }
    }
}
