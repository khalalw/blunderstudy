import AppKit
import SwiftUI
import TrainerCore

/// Keep the diagram in place as setup gives way to study details.
struct PositionCanvas<Header: View, Board: View>: View {
    @ViewBuilder let header: () -> Header
    @ViewBuilder let board: (CGFloat) -> Board

    var body: some View {
        GeometryReader { bounds in
            let headerHeight: CGFloat = 32
            let gap: CGFloat = 12
            let available = min(bounds.size.width, bounds.size.height - headerHeight - gap)
            let unit = max(1, floor(available / 8))
            VStack(spacing: gap) {
                header().frame(height: headerHeight)
                board(unit).frame(width: unit * 8, height: unit * 8)
            }
            .frame(width: unit * 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 28)
    }
}

extension View {
    func positionInspector() -> some View {
        self
            .padding(20)
            .frame(width: 380)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Desk.surface)
            .overlay(alignment: .leading) { Rectangle().fill(Desk.rule).frame(width: 1) }
    }
}

/// A setup can be incomplete. Only a validated position leaves the editor.
struct PositionEditor: View {
    enum Source: Identifiable {
        case manual, chessnut
        var id: Self { self }
    }

    let play: Bool
    let playTitle: () -> String
    let submit: (Position, BoardPerspective) -> Void
    private let studyCapture: Binding<Bool>?
    @State private var confirmedFEN: String?
    @State private var player: BoardPerspective
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @AppStorage("pieceSet") private var pieces = PieceSet.defaultSet
    @AppStorage("boardTheme") private var theme = BoardTheme.defaultTheme
    @AppStorage("boardCoordinatesInside") private var inside = false
    @State private var draft: PositionDraft
    @State private var selectedSource: Source
    private var source: Source { chessnutEnabled ? selectedSource : .manual }
    @State private var preview: ChessnutPlacement?
    @State private var copiedDiagram = false
    @State private var tool: Character
    @State private var flipped = false
    @State private var cursor = 36
    @FocusState private var focused: Bool
    @State private var inputError: String?
    @Environment(Library.self) private var library
    @Environment(\.linkedAnalysis) private var analysis
    @State private var controlsHeight: CGFloat?

    init(initial: Position?, flipped: Bool = false, source: Source = .manual,
         play: Bool = false, player: BoardPerspective = .white,
         playTitle: @escaping () -> String = { "Play Stockfish" }, studyCapture: Binding<Bool>? = nil,
         submit: @escaping (Position, BoardPerspective) -> Void) {
        _draft = State(initialValue: PositionDraft(initial))
        _selectedSource = State(initialValue: source)
        _flipped = State(initialValue: flipped)
        _tool = State(initialValue: initial == nil ? "K" : " ")
        _player = State(initialValue: player)
        self.play = play
        self.playTitle = playTitle
        self.submit = submit
        self.studyCapture = studyCapture
    }

    private var side: BoardPerspective {
        let base = play ? player : BoardPerspective.white
        if !flipped { return base }
        return base == .white ? .black : .white
    }

    var body: some View {
        let validation = Result { try draft.position() }
        let position = try? validation.get()
        HStack(spacing: 0) {
            canvas(position)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if studyCapture != nil {
                        WorkspaceBackButton("Back to studies", action: dismiss)
                    } else {
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DeskButton())
                    }
                    Spacer()
                    if chessnutEnabled {
                        Picker("Position source", selection: $selectedSource) {
                            Text("Manual").tag(Source.manual)
                            Text("Chessnut").tag(Source.chessnut)
                        }.labelsHidden().deskSegments()
                    }
                }
                controls(canCopy: position != nil)
                if source == .manual {
                    Divider()
                    actions(validation)
                }
            }
            .positionInspector()
        }
        .background(Desk.base)
        .onChange(of: chessnutEnabled, initial: true) {
            if !chessnutEnabled { selectedSource = .manual }
        }
        .onChange(of: draft.fen) { inputError = nil; confirmedFEN = nil }
        .onChange(of: source) { inputError = nil }
    }

    private func canvas(_ position: Position?) -> some View {
        let previewing = source == .chessnut && preview != nil
        return PositionCanvas {
            HStack(spacing: 8) {
                Text(source == .manual ? "Set position" : (previewing ? "Chessnut preview" : "Current draft"))
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if source == .manual {
                    Button("Clear board") { reset(PositionDraft()) }
                    Button("Starting position") { reset(PositionDraft(Position())) }
                }
                Button("Flip", systemImage: "arrow.up.arrow.down") { flipped.toggle() }
                    .labelStyle(.iconOnly)
                    .help("Flip the setup board")
            }.buttonStyle(DeskButton(inset: 10))
        } board: { unit in
            board(unit: unit, warning: previewing ? nil : KingWarning(position))
                .disabled(source != .manual)
                .allowsHitTesting(source == .manual)
        }
    }

    // Keep the actions beside the rules on tall screens and in reach on short ones.
    private func controls(canCopy: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch source {
                case .manual:
                    palette(canCopy: canCopy)
                    Divider()
                    settings
                case .chessnut:
                    ChessnutCapture(draft: draft.pieces, preview: $preview, onRead: readBoard)
                    if inputError != nil { errorMessage }
                    Divider()
                    Text("After copying, confirm whose turn it is and any remaining rights. The sensors can’t tell which pieces moved earlier.")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { controlsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: controlsHeight)
    }

    private var errorMessage: some View {
        HStack {
            Text(inputError ?? "").foregroundStyle(Desk.warning)
            Button("Dismiss error", systemImage: "xmark.circle") { inputError = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain)
        }
    }

    private var needsConfirmation: Bool { studyCapture != nil && copiedDiagram }
    private var confirmed: Bool { confirmedFEN == draft.fen }

    private var confirmation: Binding<Bool> {
        Binding(get: { confirmed }, set: { confirmedFEN = $0 ? draft.fen : nil })
    }

    private func actions(_ validation: Result<Position, Error>) -> some View {
        let position = try? validation.get()
        let finished = play && position.flatMap { try? LabLine(start: $0).ended } != nil
        let action = studyCapture != nil ? "Save study…" : play ? playTitle() : "Analyze"
        return VStack(alignment: .leading, spacing: 12) {
            if inputError != nil {
                errorMessage
            } else if case let .failure(error) = validation {
                Text(error.localizedDescription).foregroundStyle(Desk.accent)
            } else if finished {
                Text("This position has already ended.").foregroundStyle(Desk.warning)
            } else if needsConfirmation {
                Toggle("I confirmed the turn, rights and move counters", isOn: confirmation)
                    .toggleStyle(.checkbox)
            } else if studyCapture == nil {
                Text(play ? "You play \(player.rawValue.capitalized)" :
                    "Analyzing this position replaces your temporary lines.")
                    .foregroundStyle(Desk.muted)
            }
            HStack(spacing: 10) {
                if studyCapture != nil {
                    Button("Analyze now", systemImage: "arrow.triangle.branch") {
                        guard let current = readyPosition(), let analysis else { return }
                        do {
                            try analysis.openAnalysis(AnalysisBoard(start: current), side: side, library: library)
                        } catch { inputError = error.localizedDescription }
                    }
                    .buttonStyle(DeskButton(wide: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Explore temporary lines and return to this setup  ⌘↩")
                    .disabled(analysis == nil)
                }
                Button(action) {
                    guard let current = readyPosition() else { return }
                    studyCapture?.wrappedValue = copiedDiagram
                    submit(current, play ? player : side)
                }
                .buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
            }
            .disabled(position == nil || finished || inputError != nil || (needsConfirmation && !confirmed))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // Keyboard actions can outlive a body evaluation. Validate the latest draft for both paths.
    private func readyPosition() -> Position? {
        guard source == .manual, inputError == nil, !needsConfirmation || confirmed,
              let current = try? draft.position(),
              !play || (try? LabLine(start: current).ended) == nil else { return nil }
        return current
    }

    private func reset(_ value: PositionDraft, diagram: Bool = false) {
        draft = value
        tool = value.pieces.contains("K") ? " " : "K"
        copiedDiagram = diagram
        confirmedFEN = nil
        inputError = nil
    }

    private func readBoard(_ squares: [Character]) {
        guard source == .chessnut else { return }
        do {
            reset(try PositionDraft(diagram: squares), diagram: true)
            selectedSource = .manual
        } catch {
            inputError = "Couldn’t read the board. Check the pieces and try again."
        }
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else {
            inputError = "Copy a FEN before pasting."
            return
        }
        do {
            var copy = draft
            try copy.load(text.trimmingCharacters(in: .whitespacesAndNewlines))
            reset(copy)
        } catch {
            inputError = "Couldn’t paste FEN. \(error.localizedDescription)"
        }
    }

    private let pieceTile = Desk.color(0xE2DFEF, 0x8889A2)

    private func palette(canCopy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Paste FEN", systemImage: "doc.on.clipboard", action: paste)
                    .keyboardShortcut("v", modifiers: .command)
                Button("Copy FEN", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.fen, forType: .string)
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(!canCopy)
                Spacer()
                Button("Erase", systemImage: "eraser") { select(" ") }
                    .buttonStyle(DeskButton())
                    .overlay {
                        if tool == " " { RoundedRectangle(cornerRadius: 6).strokeBorder(Desk.accent) }
                    }
                    .accessibilityAddTraits(tool == " " ? .isSelected : [])
            }.buttonStyle(DeskButton(inset: 10))
            ForEach(["KQRBNP", "kqrbnp"], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(Array(row), id: \.self) { piece in
                        Button { select(piece) } label: {
                            pieces.figure(piece, on: theme)
                                .padding(3).frame(width: 50, height: 48)
                                .background(tool == piece ? BoardTheme.action : pieceTile, in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(tool == piece ? Desk.coal : Desk.rule, lineWidth: tool == piece ? 2 : 1)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(name(piece))
                        .accessibilityAddTraits(tool == piece ? .isSelected : [])
                        .help(name(piece))
                    }
                }
            }
            if copiedDiagram && chessnutEnabled {
                Label("Copied from Chessnut", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(Desk.accent)
            } else {
                Text("Choose a piece, then click a square. Right-click to erase.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }
    }

    private func select(_ piece: Character) {
        tool = piece
        focused = true
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("To move")
                    colors("Side to move", $draft.turn)
                }
                if play {
                    GridRow {
                        Text("Play as")
                        colors("Play as", $player).onChange(of: player) { flipped = false }
                    }
                }
            }
            if copiedDiagram {
                diagramCastling
            } else {
                Grid(alignment: .center, horizontalSpacing: 30, verticalSpacing: 7) {
                    GridRow {
                        Text("Castling").font(.headline).gridColumnAlignment(.leading)
                        Text("Kingside")
                        Text("Queenside")
                    }
                    GridRow {
                        Text("White")
                        castling("K", "White kingside")
                        castling("Q", "White queenside")
                    }
                    GridRow {
                        Text("Black")
                        castling("k", "Black kingside")
                        castling("q", "Black queenside")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Picker("En passant target", selection: $draft.enPassant) {
                Text("None").tag("-")
                ForEach(Array("abcdefgh"), id: \.self) { file in
                    let target = String(file) + (draft.turn == .white ? "6" : "3")
                    Text(target).tag(target)
                }
            }
            .help("The square crossed by the last pawn to advance two squares.")
            .onChange(of: draft.enPassant) { _, target in if target != "-" { draft.halfmove = 0 } }
            HStack {
                Stepper("Halfmove \(draft.halfmove)", value: $draft.halfmove, in: 0...Int(Int32.max))
                    .help("Half-moves since the last pawn move or capture")
                Spacer()
                Stepper("Fullmove \(draft.fullmove)", value: $draft.fullmove, in: 1...Int(Int32.max))
                    .help("Starts at 1 and increases after each Black move")
            }.monospacedDigit()
        }
    }

    @ViewBuilder private var diagramCastling: some View {
        let possible = draft.possibleCastling
        if possible.isEmpty {
            Label("No castling rights", systemImage: "shield.slash").foregroundStyle(Desk.muted)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Possible castling rights").font(.headline)
                    Spacer()
                    if possible.count > 1 {
                        Button(draft.castling == possible ? "Clear all" : "Allow all") {
                            draft.castling = draft.castling == possible ? [] : possible
                        }.buttonStyle(.plain).foregroundStyle(Desk.accent)
                    }
                }
                Text("Select only if the king and rook have never moved.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(["KQ", "kq"], id: \.self) { keys in
                    if keys.contains(where: possible.contains) {
                        HStack(spacing: 12) {
                            let side = keys == "KQ" ? "White" : "Black"
                            Text(side).frame(width: 46, alignment: .leading)
                            ForEach(Array(keys.filter(possible.contains)), id: \.self) { key in
                                let direction = key.lowercased() == "k" ? "Kingside" : "Queenside"
                                Toggle(direction, isOn: castlingBinding(key)).toggleStyle(.checkbox)
                                    .accessibilityLabel(side + " " + direction.lowercased())
                            }
                        }
                    }
                }
            }
        }
    }

    private func colors(_ title: String, _ selection: Binding<BoardPerspective>) -> some View {
        Picker(title, selection: selection) {
            Text("White").tag(BoardPerspective.white)
            Text("Black").tag(BoardPerspective.black)
        }.labelsHidden().deskSegments()
    }

    private func castling(_ key: Character, _ label: String) -> some View {
        Toggle(label, isOn: castlingBinding(key)).labelsHidden().toggleStyle(.checkbox)
            .help(label).disabled(!draft.canCastle(key))
    }

    private func castlingBinding(_ key: Character) -> Binding<Bool> {
        Binding(get: { draft.castling.contains(key) }, set: { enabled in
            if enabled { draft.castling.insert(key) }
            else { draft.castling.remove(key) }
        })
    }

    private func name(_ piece: Character) -> String {
        let figure = switch piece.lowercased() {
        case "k": "king"
        case "q": "queen"
        case "r": "rook"
        case "b": "bishop"
        case "n": "knight"
        case "p": "pawn"
        default: ""
        }
        if piece == " " { return "Empty" }
        return (piece.isUppercase ? "White " : "Black ") + figure
    }

    private func board(unit: CGFloat, warning: KingWarning?) -> some View {
        ZStack {
            theme.surface(size: unit)
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { column in
                            cell(row * 8 + column, unit: unit, warning: warning)
                        }
                    }
                }
            }
            warning?.badges(side: side, size: unit)
                .frame(width: unit * 8, height: unit * 8)
        }
        .overlay {
            SetupClicks { point, erase in
                if let square = side.square(at: point, cellSize: unit) {
                    place(erase ? " " : tool, at: square)
                }
            }.accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Setup board, \(side.rawValue) at the bottom")
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(action: keyPress)
        .help("Move with arrow keys. Choose K, Q, R, B, N or P for White, Shift for Black. Space places, Delete erases.")
    }

    private func cell(_ index: Int, unit: CGFloat, warning: KingWarning?) -> some View {
        let square = side.square(at: index)
        let label = side.label(at: index)
        let piece = source == .chessnut ? preview?.pieces[square] ?? draft.pieces[square] : draft.pieces[square]
        let check = warning?.square == square ? warning : nil
        return ZStack {
            Color.clear
            check?.background(size: unit)
            BoardSquareContent(cell: index, label: label, size: unit, theme: theme, inside: inside,
                               pieces: pieces, piece: piece)
            if focused && cursor == index {
                Rectangle().strokeBorder(Desk.coal, lineWidth: 4)
                Rectangle().strokeBorder(BoardTheme.action, lineWidth: 3)
            }
        }
        .frame(width: unit, height: unit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(name(piece))\(warning?.label(at: square) ?? "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(tool == " " ? "Erase" : "Place \(name(tool))")
        .accessibilityAction { place(tool, at: square) }
        .accessibilityAction(named: "Erase") { place(" ", at: square) }
    }

    private func place(_ piece: Character, at square: Int) {
        guard source == .manual else { return }
        cursor = side.cell(for: square)
        focused = true
        draft.place(piece, at: square)
    }

    private func keyPress(_ key: KeyPress) -> KeyPress.Result {
        guard key.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        switch key.key {
        case .leftArrow: if cursor % 8 > 0 { cursor -= 1 }
        case .rightArrow: if cursor % 8 < 7 { cursor += 1 }
        case .upArrow: if cursor >= 8 { cursor -= 8 }
        case .downArrow: if cursor < 56 { cursor += 8 }
        case .space: place(tool, at: side.square(at: cursor))
        case .delete, .deleteForward: place(" ", at: side.square(at: cursor))
        default:
            let letter = key.characters.lowercased()
            guard letter.count == 1, "kqrbnp".contains(letter) else { return .ignored }
            select(Character(key.modifiers.contains(.shift) ? letter : letter.uppercased()))
        }
        return .handled
    }
}

/// Handle both mouse buttons inside the grid without a window-wide event monitor.
private struct SetupClicks: NSViewRepresentable {
    let click: (CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.click = click }

    final class Surface: NSView {
        var click: ((CGPoint, Bool) -> Void)?
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) {
            click?(convert(event.locationInWindow, from: nil), event.modifierFlags.contains(.control))
        }
        override func rightMouseDown(with event: NSEvent) {
            click?(convert(event.locationInWindow, from: nil), true)
        }
    }
}
