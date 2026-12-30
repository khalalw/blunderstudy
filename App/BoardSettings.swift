import SwiftUI
import TrainerCore

enum PieceMovement: String, CaseIterable {
    case clickOnly = "Click only", dragOnly = "Drag only", both = "Both"

    static let key = "pieceMovement"

    var guidance: String {
        switch self {
        case .clickOnly: "Click the piece, then its destination."
        case .dragOnly: "Drag the piece to its destination."
        case .both: "Click two squares or drag a piece."
        }
    }
}

struct BoardSettings: View {
    @AppStorage(ChessnutPreference.key) private var chessnutEnabled = ChessnutPreference.enabled()
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("pieceSet") private var pieces = PieceSet.defaultSet
    @AppStorage(PieceMovement.key) private var pieceMovement = PieceMovement.both
    @AppStorage("boardTheme") private var theme = BoardTheme.defaultTheme
    @AppStorage("boardArrowColor") private var arrowColor = ""
    @AppStorage("boardCoordinatesInside") private var inside = false
    @AppStorage("moveSounds") private var moveSounds = false
    @AppStorage("evaluationBar") private var evaluationBar = false
    @AppStorage("replaySpeed") private var replaySpeed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.boardMarkOpacity) private var markOpacity

    private var selection: BoardAnnotations.Ink? { BoardAnnotations.Ink(rawValue: arrowColor) }
    private var ink: BoardAnnotations.Ink { selection ?? .defaultArrow }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { area in
                preview(size: max(1, floor(area.size.width / 8)))
                    .frame(maxWidth: .infinity)
            }
            .aspectRatio(4, contentMode: .fit)
            .padding(.horizontal, 18)
            .padding(.bottom, 20)
            HStack {
                Picker("Pieces", selection: $pieces) {
                    ForEach(PieceSet.allCases, id: \.self) { Text($0.rawValue) }
                }
                Spacer()
                Picker("Squares", selection: $theme) {
                    ForEach(BoardTheme.allCases, id: \.self) { Text($0.rawValue) }
                }
            }
            .pickerStyle(.menu)
            .settingsTarget(.pieces)
            HStack {
                Text("Move pieces")
                Spacer()
                SegmentedChoice(title: "Move pieces", selection: $pieceMovement,
                                options: PieceMovement.allCases.map { ($0.rawValue, $0) })
                    .fixedSize()
            }
            .settingsTarget(.pieceMovement)
            Divider()
            palette.settingsTarget(.arrows)
            HStack {
                Text("Coordinates")
                Spacer()
                SegmentedChoice(title: "Coordinates", selection: $inside,
                                options: [("Outside", false), ("Inside", true)])
                    .fixedSize()
            }
            .settingsTarget(.coordinates)
            Divider()
            HStack {
                Text("Appearance")
                Spacer()
                SegmentedChoice(title: "Appearance", selection: $appearance,
                                options: ["System", "Light", "Dark"].map { ($0, $0) })
                    .fixedSize()
            }
            .settingsTarget(.appearance)
            HStack {
                Text("Replay speed")
                Spacer()
                SegmentedChoice(title: "Replay speed", selection: $replaySpeed,
                                options: ReplaySpeed.allCases.map { ($0.rawValue, $0) })
                    .fixedSize()
            }
            .disabled(reduceMotion)
            .settingsTarget(.replay)
            if reduceMotion {
                Text("Reduce Motion is on. Replay moves are instant.").font(.callout).foregroundStyle(Desk.muted)
            }
            Divider()
            Toggle(isOn: $chessnutEnabled) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chessnut").font(.headline)
                    Text("Show physical board controls in Play, training, studies and analysis. Connect when you’re ready.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityLabel("Chessnut")
            .accessibilityHint("Show physical board controls across the app.")
            .settingsTarget(.chessnut)
            Toggle("Evaluation bar", isOn: $evaluationBar)
                .toggleStyle(.switch)
                .help("Show White’s advantage beside the board in Analyze and completed games.")
                .settingsTarget(.evaluationBar)
            Toggle("Move sounds", isOn: $moveSounds)
                .toggleStyle(.switch)
                .help("Play sounds on this Mac during game replay, Analyze and local Sparring.")
                .settingsTarget(.moveSounds)
        }
    }

    private func preview(size: CGFloat) -> some View {
        let lineup = Array("kqr  bnpKQR  BNP")
        let move = (from: 3, to: 12, tint: theme.lastMoveHighlight)
        let side = BoardPerspective.white
        let color = ink
        let opacity = markOpacity
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<2) { row in
                GridRow {
                    ForEach(0..<8) { column in
                        let index = row * 8 + column
                        let cell = 48 + index
                        BoardSquareContent(cell: cell, label: side.label(at: cell), size: size, theme: theme,
                                           inside: inside, pieces: pieces, piece: lineup[index],
                                           lastMove: index == move.from || index == move.to)
                    }
                }
            }
        }
        .background {
            theme.surface(size: size, lastMove: move)
                .frame(width: 8 * size, height: 2 * size, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .overlay {
            Canvas { context, _ in
                var arrow = BoardAnnotations()
                arrow.begin(at: side.square(at: 11), ink: color)
                arrow.drag(to: side.square(at: 4))
                context.withCGContext { graphics in
                    arrow.preview?.draw(in: graphics, side: side, unit: size, opacity: opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var palette: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Arrow color")
                Text(ink.rawValue.capitalized).font(.caption).foregroundStyle(Desk.muted)
            }
            Spacer()
            Button("Auto") { arrowColor = "" }
                .buttonStyle(DeskButton(primary: selection == nil, inset: 10))
                .accessibilityLabel("Automatic, \(BoardAnnotations.Ink.defaultArrow.rawValue.capitalized)")
                .accessibilityAddTraits(selection == nil ? .isSelected : [])
                .help("Use the default arrow color. Right-click to highlight a square in red.")
            HStack(spacing: 1) {
                ForEach(BoardAnnotations.Ink.allCases, id: \.self) { choice in
                    let selected = selection == choice
                    Button {
                        arrowColor = choice.rawValue
                    } label: {
                        Circle().fill(Color(nsColor: choice.color))
                            .overlay { Circle().strokeBorder(.black.opacity(0.15)) }
                            .overlay {
                                if selected {
                                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(Desk.coal)
                                }
                            }
                            .frame(width: 21, height: 21)
                            .frame(width: 30, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.rawValue.capitalized)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(choice.rawValue.capitalized)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Arrow color")
    }
}
