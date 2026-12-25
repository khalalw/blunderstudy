import SwiftUI
import TrainerCore

/// A search diagram is deliberately incomplete. Keep the same coordinates,
/// pieces and keyboard conventions as the setup board.
struct ReferencePatternEditor<Results: View>: View {
    let position: Position
    let side: BoardPerspective
    @Binding var pattern: ReferencePattern
    let searching: Bool
    let submitted: Bool
    let checked: Int
    let search: () -> Void
    let stop: () -> Void
    @ViewBuilder let results: () -> Results

    @AppStorage("pieceSet") private var pieces = PieceSet.defaultSet
    @AppStorage("boardTheme") private var theme = BoardTheme.defaultTheme
    @AppStorage("boardCoordinatesInside") private var inside = false
    @State private var tool = ReferencePattern.Rule.piece("P")
    @State private var exclude = false
    @State private var cursor = 36
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 18) {
            PositionCanvas {
                HStack {
                    Menu("From board") {
                        Button("Copy pawns") { copy(pawns: true) }
                        Button("Copy all pieces") { copy(pawns: false) }
                    }.fixedSize()
                    Spacer()
                    Button("Reset pattern") { pattern = .init() }.disabled(pattern.isEmpty)
                }
            } board: { size in
                board(unit: size)
            }
            VStack(alignment: .leading, spacing: 10) {
                controls
                Divider()
                if searching {
                    ProgressView("Checked \(checked.formatted()) games on this page")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if submitted {
                    results()
                } else {
                    Text("Choose a tool, then mark squares. Unmarked squares allow anything. Search checks the whole collection, even without an index.")
                        .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .frame(width: 352)
        }
    }

    private func copy(pawns: Bool) {
        pattern = .init()
        for (square, piece) in position.pieces.enumerated() where piece != " " && (!pawns || piece.lowercased() == "p") {
            pattern[square] = .piece(piece)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(tool.label).font(.headline)
                Spacer()
                Toggle("Exclude piece", isOn: $exclude).toggleStyle(.checkbox)
                    .onChange(of: exclude) { _, _ in
                        if let piece = tool.figure { select(piece) }
                    }
            }
            ForEach(["KQRBNP", "kqrbnp"], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(Array(row), id: \.self) { piece in
                        let rule = exclude ? ReferencePattern.Rule.excluding(piece) : .piece(piece)
                        Button { select(piece) } label: {
                            pieces.figure(piece, on: theme).padding(3)
                                .frame(maxWidth: .infinity).frame(height: 37)
                                .background(tool == rule ? BoardTheme.action : Desk.color(0xE2DFEF, 0x8889A2),
                                            in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    if tool == rule { RoundedRectangle(cornerRadius: 5).strokeBorder(Desk.coal, lineWidth: 2) }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(rule.label)
                        .accessibilityAddTraits(tool == rule ? .isSelected : []).help(rule.label)
                    }
                }
            }
            HStack {
                ForEach([ReferencePattern.Rule.any, .empty, .occupied], id: \.self) { rule in
                    Button(rule.label) { tool = rule; focused = true }
                        .buttonStyle(DeskButton(primary: rule == tool, inset: 10))
                        .accessibilityAddTraits(rule == tool ? .isSelected : [])
                }
            }
            Picker("Isolated queen’s pawn", selection: $pattern.isolated) {
                Text("Off").tag(ReferencePattern.IsolatedQueenPawn.off)
                Text("White").tag(ReferencePattern.IsolatedQueenPawn.white)
                Text("Black").tag(ReferencePattern.IsolatedQueenPawn.black)
                Text("Either color").tag(ReferencePattern.IsolatedQueenPawn.either)
            }
            if pattern.isolated != .off {
                Text("A d-pawn with no friendly pawns on the c- or e-file.")
                    .font(.caption).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Picker("To move", selection: $pattern.turn) {
                    Text("Either").tag(nil as BoardPerspective?)
                    Text("White").tag(BoardPerspective.white as BoardPerspective?)
                    Text("Black").tag(BoardPerspective.black as BoardPerspective?)
                }
                Spacer()
                if searching {
                    Button("Stop search", action: stop).buttonStyle(DeskButton()).keyboardShortcut(.cancelAction)
                } else {
                    Button("Search", systemImage: "magnifyingglass", action: search)
                        .buttonStyle(DeskButton(primary: true)).disabled(pattern.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
    }

    private func board(unit: CGFloat) -> some View {
        ZStack {
            theme.surface(size: unit)
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { column in cell(row * 8 + column, unit: unit) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pattern board, \(side.rawValue) at the bottom")
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(action: keyPress)
        .help("Arrow keys move. K, Q, R, B, N and P select White pieces. Shift selects Black. Space marks a square. Delete makes it unrestricted.")
    }

    private func cell(_ index: Int, unit: CGFloat) -> some View {
        let rule = pattern[side.square(at: index)]
        let label = side.label(at: index)
        return ZStack {
            BoardSquareContent(cell: index, label: label, size: unit, theme: theme, inside: inside,
                               pieces: pieces, piece: rule.figure ?? " ")
            if let marker = rule.marker {
                Image(systemName: marker)
                    .font(.system(size: unit * (rule.figure == nil ? 0.38 : 0.76), weight: .bold))
                    .foregroundStyle(rule.figure == nil ? Desk.coal : Color.red)
                    .shadow(color: .white, radius: 1)
            }
            if focused && cursor == index {
                Rectangle().strokeBorder(Desk.coal, lineWidth: 4)
                Rectangle().strokeBorder(BoardTheme.action, lineWidth: 3)
            }
        }
        .frame(width: unit, height: unit).contentShape(Rectangle())
        .onTapGesture { place(tool, at: index) }
        .contextMenu {
            ForEach([ReferencePattern.Rule.any, .empty, .occupied], id: \.self) { choice in
                Button(choice.label) { place(choice, at: index) }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(label), \(rule.label)")
        .accessibilityAddTraits(.isButton).accessibilityHint("Mark as \(tool.label)")
        .accessibilityAction { place(tool, at: index) }
        .accessibilityAction(named: "Clear") { place(.any, at: index) }
    }

    private func select(_ piece: Character) {
        tool = exclude ? .excluding(piece) : .piece(piece)
        focused = true
    }

    private func place(_ rule: ReferencePattern.Rule, at index: Int) {
        cursor = index
        focused = true
        pattern[side.square(at: index)] = rule
    }

    private func keyPress(_ key: KeyPress) -> KeyPress.Result {
        guard key.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        switch key.key {
        case .leftArrow: if cursor % 8 > 0 { cursor -= 1 }
        case .rightArrow: if cursor % 8 < 7 { cursor += 1 }
        case .upArrow: if cursor >= 8 { cursor -= 8 }
        case .downArrow: if cursor < 56 { cursor += 8 }
        case .space: place(tool, at: cursor)
        case .delete, .deleteForward: place(.any, at: cursor)
        default:
            let letter = key.characters.lowercased()
            guard letter.count == 1, "kqrbnp".contains(letter) else { return .ignored }
            select(Character(key.modifiers.contains(.shift) ? letter : letter.uppercased()))
        }
        return .handled
    }
}

private extension ReferencePattern.Rule {
    var figure: Character? {
        switch self {
        case .piece(let piece), .excluding(let piece): piece
        default: nil
        }
    }

    var marker: String? {
        switch self {
        case .empty: "xmark"
        case .occupied: "circle.fill"
        case .excluding: "nosign"
        default: nil
        }
    }

    var label: String {
        switch self {
        case .any: return "Any"
        case .empty: return "Empty"
        case .occupied: return "Occupied"
        case .piece(let piece), .excluding(let piece):
            let name = switch piece.lowercased() {
            case "k": "king"
            case "q": "queen"
            case "r": "rook"
            case "b": "bishop"
            case "n": "knight"
            default: "pawn"
            }
            return (self == .piece(piece) ? "" : "No ") + (piece.isUppercase ? "White " : "Black ") + name
        }
    }
}
