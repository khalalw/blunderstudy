import AppKit
import SwiftUI
import TrainerCore

func pieceName(_ piece: Character) -> String {
    switch piece.lowercased() {
    case "k": "King"
    case "q": "Queen"
    case "r": "Rook"
    case "b": "Bishop"
    case "n": "Knight"
    case "p": "Pawn"
    default: "Empty"
    }
}

struct BoardInputBusy: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Captures tint the corners, leaving a clear opening around the piece.
struct LegalMoveMarker: Shape {
    let target: BoardInput.Target

    func path(in rect: CGRect) -> Path {
        switch target {
        case .quiet:
            return Path(ellipseIn: rect.insetBy(dx: rect.width / 3, dy: rect.height / 3))
        case .capture:
            var path = Path(rect)
            path.addEllipse(in: rect.insetBy(dx: rect.width * 0.05, dy: rect.height * 0.05))
            return path
        }
    }
}

/// The caller passes the player's color separately so a reply never flips the board.
struct ChessBoard: View {
    private let position: Position?
    private let pick: ((Int) -> Void)?
    private let illegal: (() -> Void)?
    private let labels: Bool
    @AppStorage("boardCoordinatesInside") private var inside = false
    private let feedback: CoordinateFeedback?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.threatDisplay) private var review
    private var threats: ThreatDisplay? { review?.position == position ? review : nil }
    private var interactive: Bool { enabled && (play != nil || pick != nil || threats != nil) && feedback?.correct != true }
    let side: BoardPerspective
    let highlight: Move?
    let warning: KingWarning?
    private let quality: MoveQuality?
    @Environment(\.practiceMark) private var practiceMark
    private var lessonMoves: [Move] = []
    private var lessonInk: BoardAnnotations.Ink?
    private let hintSquare: Int?
    let play: ((Move) -> Void)?
    private let input: BoardInput?
    private let replay: ReplayFrame?
    private var sound: MoveSound.Context?
    @AppStorage("moveSounds") private var moveSounds = false
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.playMoveSound) private var playMoveSound
    private var showsTargets = true
    private let coordinateInset: CGFloat

    init(position: Position, side: BoardPerspective, highlight: Move? = nil, replayPly: Int? = nil,
         sound: MoveSound.Context? = nil, quality: MoveQuality? = nil, hintSquare: Int? = nil,
         lessonMoves: [Move] = [], lessonInk: BoardAnnotations.Ink? = nil,
         inspectPieces: Bool = false, showsCheck: Bool = true, showsTargets: Bool = true,
         coordinateInset: CGFloat = 20, showsCoordinates: Bool = true, play: ((Move) -> Void)? = nil) {
        self.position = position
        self.side = side
        self.highlight = highlight
        self.sound = sound
        self.showsTargets = showsTargets
        self.coordinateInset = coordinateInset
        warning = showsCheck ? KingWarning(position) : nil
        self.quality = quality
        self.lessonMoves = lessonMoves
        self.lessonInk = lessonInk
        self.hintSquare = hintSquare
        self.play = play
        replay = replayPly.map { ReplayFrame(position: position, ply: $0, lastMove: highlight) }
        input = play != nil || inspectPieces ? BoardInput(position) : nil
        pick = nil
        illegal = nil
        labels = showsCoordinates
        feedback = nil
    }

    init(prompt: CoordinatePrompt, side: BoardPerspective, labels: Bool, feedback: CoordinateFeedback?,
         illegal: @escaping () -> Void, submit: @escaping (CoordinateAnswer) -> Void) {
        self.side = side
        self.labels = labels
        self.feedback = feedback
        coordinateInset = 20
        self.illegal = illegal
        replay = nil
        highlight = nil
        quality = nil
        hintSquare = nil
        if let board = prompt.position, case let .move(move) = prompt.answer {
            position = feedback?.correct == true ? board.playing(move) : board
            play = { submit(.move($0)) }
            input = feedback?.correct == true ? nil : BoardInput(board)
            pick = nil
        } else {
            position = nil
            input = nil
            play = nil
            pick = { submit(.square($0)) }
        }
        warning = KingWarning(position)
    }

    @State private var selected: Int?
    @State private var promotion: PromotionStrip?
    @State private var droppedMoves: [Move] = []
    @State private var promotionCell = 0
    @State private var cancelledDrag = false
    @FocusState private var focused: Bool
    @GestureState private var drag: DragGesture.Value? = nil

    @AppStorage("pieceSet") private var pieces = PieceSet.defaultSet
    @AppStorage(PieceMovement.key) private var pieceMovement = PieceMovement.both
    @AppStorage("boardTheme") private var theme = BoardTheme.defaultTheme
    @AppStorage("boardArrowColor") private var arrowColor = ""
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("replaySpeed") private var replaySpeed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playingSolution) private var playingSolution
    @State private var motion: Motion?
    @State private var observedReplay: ReplayFrame?

    private struct Motion: Identifiable {
        let id = UUID()
        let transition: ReplayFrame.Transition
        let duration: Double
    }

    private var lastMoveTint: (from: Int, to: Int, tint: Color)? {
        guard let highlight, quality != .best else { return nil }
        let tint = threats == nil ? (quality?.badgeStyle.color.opacity(0.34) ?? theme.lastMoveHighlight)
                                  : Color.teal.opacity(0.28)
        return (side.cell(for: highlight.from), side.cell(for: highlight.to), tint)
    }

    private var arrowInk: BoardAnnotations.Ink { .init(rawValue: arrowColor) ?? .defaultArrow }

    // A cached map can arrive before onChange decides whether to slide the pieces.
    private var threatMarks: ThreatDisplay? {
        guard let threats, threats.inspection == nil, replay == observedReplay, motion == nil else { return nil }
        return threats
    }

    private var arrows: BoardAnnotationLayer.Arrows? {
        if !lessonMoves.isEmpty { return .lesson(lessonMoves, lessonInk ?? arrowInk) }
        guard let threatMarks, !threatMarks.arrows.isEmpty else { return nil }
        return .threats(threatMarks.arrows)
    }

    var body: some View {
        GeometryReader { bounds in
            let size = bounds.size.width / 8
            let pressed = cancelledDrag ? nil : drag.flatMap { square($0.startLocation, size) }
            let source = input?.source(pressed: pressed, selected: selected)
            let targets = showsTargets ? (input?.targets(from: source) ?? [:]) : [:]
            let lift = pieceMovement != .clickOnly && pressed == source ? pressed : nil
            let hover = cancelledDrag || pieceMovement == .clickOnly ? nil : drag.flatMap { square($0.location, size) }
            ZStack(alignment: .topLeading) {
                theme.surface(size: size, lastMove: lastMoveTint)
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<8, id: \.self) { column in
                                let index = row * 8 + column
                                let logical = side.square(at: index)
                                cell(index, size: size, lifted: lift, source: source,
                                     target: targets[logical], hover: hover == logical)
                            }
                        }
                    }
                }
                if let motion {
                    // Removing an interrupted animation also fires its completion.
                    let finish: @MainActor () -> Void = { [id = motion.id, current = $motion] in
                        if current.wrappedValue?.id == id { current.wrappedValue = nil }
                    }
                    ReplayLayer(transition: motion.transition, side: side, pieces: pieces, theme: theme,
                                size: size, duration: motion.duration, finish: finish)
                        .frame(width: size * 8, height: size * 8)
                        .id(motion.id)
                        .onChange(of: size) { finish() }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // Badges can straddle several squares. Keep the entire badge above the ink.
                BoardAnnotationLayer(side: side, position: position, feedback: feedback, pieces: pieces,
                                     protectLabels: inside && labels && (reduceTransparency || contrast == .increased),
                                     ink: arrowInk, arrows: arrows, targets: threatMarks?.map.threats ?? []) { origin in
                    guard promotion == nil, input?.owns(origin) == true else { return false }
                    cancelledDrag = true
                    selected = nil
                    return true
                }
                .frame(width: size * 8, height: size * 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if let target = feedback?.target {
                    correction(square: target, target: true, size: size)
                }
                if let attempted = feedback?.attempted, attempted != feedback?.target {
                    correction(square: attempted, target: false, size: size)
                }
                if let practiceMark, let highlight {
                    let diameter = min(size * 0.48, max(16, size * 0.41))
                    practiceMark.badge(diameter: diameter)
                        .position(badgeCenter(square: highlight.to, side: side, size: size, diameter: diameter))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else if let quality, let highlight, highlight.to != warning?.winner {
                    let diameter = min(size * 0.48, max(16, size * 0.38))
                    QualityMark(quality: quality, diameter: diameter, onBoard: true)
                        .position(badgeCenter(square: highlight.to, side: side, size: size, diameter: diameter))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if practiceMark == nil || highlight?.to != warning?.winner {
                    warning?.badges(side: side, size: size)
                }
                if let lift, let drag, let position {
                    let origin = side.cell(for: lift)
                    pieces.figure(position.pieces[lift], on: theme)
                        .frame(width: size, height: size)
                        .scaleEffect(reduceMotion ? 1 : 1.05)
                        .offset(y: reduceMotion ? 0 : -size * 0.055)
                        .shadow(color: .black.opacity(0.45), radius: size * 0.055, y: size * 0.075)
                        .position(x: (CGFloat(origin % 8) + 0.5) * size + drag.translation.width,
                                  y: (CGFloat(origin / 8) + 0.5) * size + drag.translation.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHidden(promotion != nil)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { value, state, transaction in
                    transaction.disablesAnimations = true
                    state = value
                }
                .onEnded { value in
                    guard interactive, promotion == nil, !cancelledDrag, let start = square(value.startLocation, size) else { return }
                    focused = true
                    pointerRelease(start, square(value.location, size), dragged: isDragging(value))
                }, including: (interactive || input != nil) && promotion == nil ? .all : .none)
            .overlay {
                if let selected = threats?.selected, let inspection = threats?.inspection {
                    ThreatInspectionOverlay(selected: selected, inspection: inspection, side: side, size: size)
                }
            }
            .overlay(alignment: .topLeading) {
                if let promotion, let position {
                    promotionChoices(promotion, turn: position.turn, size: size)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(coordinateInset)
        .focusable(interactive)
        .focused($focused)
        .preference(key: BoardInputBusy.self, value: promotion != nil || drag != nil)
        .onKeyPress(phases: .down) { key in
            guard interactive, let promotion, key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            if key.key == .return || key.key == .space {
                if let choice = promotion.move(at: promotionCell) { promote(choice) }
                return .handled
            }
            guard let move = promotion.moves.first(where: { $0.promotion.map(String.init) == key.characters.lowercased() })
            else { return .ignored }
            promote(move)
            return .handled
        }
        .onChange(of: drag == nil) { _, ended in
            if ended { cancelledDrag = false }
        }
        .onKeyPress(.escape) {
            if promotion != nil {
                cancelPromotion()
                return .handled
            }
            if let threats, threats.selected != nil, drag == nil {
                threats.select(nil)
                return .handled
            }
            guard selected != nil || drag != nil else { return .ignored }
            cancelledDrag = drag != nil
            selected = nil
            return .handled
        }
        .onChange(of: threats != nil) { selected = nil }
        .onChange(of: pieceMovement) {
            selected = nil
            if drag != nil { cancelledDrag = true }
        }
        .onChange(of: position) { _, _ in
            selected = nil
            promotion = nil
            if drag != nil { cancelledDrag = true }
        }
        .onChange(of: interactive) {
            if !interactive {
                promotion = nil
                selected = nil
                if drag != nil { cancelledDrag = true }
            }
        }
        .onChange(of: replay, initial: true) { old, new in
            observedReplay = new
            guard old != new else { return }
            if let sound, enabled, moveSounds, online?.locked == false, let old, let new,
               let effect = MoveSound.effect(from: old, to: new, in: sound) {
                playMoveSound(effect)
            }
            // A drag already showed the journey. Consume it once so stepping
            // back and replaying the same move still animates.
            if !droppedMoves.isEmpty {
                let dropped = droppedMoves
                droppedMoves = []
                if let old, let new, new.ply == old.ply + 1,
                   let move = new.lastMove, dropped.contains(move) {
                    motion = nil
                    return
                }
            }
            guard !reduceMotion, replaySpeed != .off, let old, let new,
                  !playingSolution || new.ply > old.ply,
                  let transition = old.transition(to: new) else {
                motion = nil
                return
            }
            motion = Motion(transition: transition, duration: playingSolution ? replaySpeed.solutionDuration : replaySpeed.duration)
        }
        .onChange(of: side) { motion = nil; promotion = nil; selected = nil; droppedMoves = [] }
        .onChange(of: reduceMotion) { motion = nil }
        .onChange(of: replaySpeed) { motion = nil }
        .onDisappear { motion = nil; promotion = nil; droppedMoves = [] }
    }

    private func square(_ point: CGPoint, _ size: CGFloat) -> Int? {
        side.square(at: point, cellSize: size)
    }

    private func isDragging(_ value: DragGesture.Value) -> Bool {
        let distance = value.translation
        return distance.width * distance.width + distance.height * distance.height >= 16
    }

    private func pointerRelease(_ start: Int, _ end: Int?, dragged: Bool) {
        if let pick {
            if let end { pick(end) }
            return
        }
        let drop = dragged && start != end
        // Click-only needs both clicks for a move. The inspector still offers its piece menu.
        if pieceMovement == .clickOnly, play != nil {
            guard !drop else { return }
            threats?.select(nil)
            release(start, end, dragged: false)
        } else if let threats, !drop {
            selected = nil
            threats.inspect(start)
        } else if play != nil, drop || pieceMovement == .both {
            release(start, end, dragged: dragged)
        }
    }

    private func select(_ square: Int) {
        guard interactive, promotion == nil else { return }
        focused = true
        if let pick { pick(square) }
        else { release(square, square, dragged: false) }
    }

    private func release(_ start: Int, _ end: Int?, dragged: Bool) {
        guard let input else { return }
        let drop = replay != nil && dragged && start != end
        switch input.release(from: start, to: end, selected: selected, dragged: dragged, onIllegal: { illegal?() }) {
        case .select(let square):
            selected = dragged && (threats != nil || pieceMovement == .dragOnly) ? nil : square
        case .play(let move):
            selected = nil
            droppedMoves = drop ? [move] : []
            play?(move)
        case .promote(let choices):
            selected = nil
            guard let strip = PromotionStrip(choices, side: side) else { return }
            droppedMoves = drop ? choices : []
            promotionCell = strip.anchor
            promotion = strip
            focused = true
        }
    }

    private func cancelPromotion() {
        guard let pawn = promotion?.moves.first?.from else { return }
        promotion = nil
        droppedMoves = []
        let canClickToMove = pieceMovement == .clickOnly || (pieceMovement == .both && threats == nil)
        selected = canClickToMove ? pawn : nil
        focused = true
    }

    private func promote(_ move: Move) {
        guard interactive, promotion?.moves.contains(move) == true,
              position?.legalMoves.contains(move) == true else { return }
        promotion = nil
        play?(move)
    }

    private func cancelPromotionButton(_ size: CGFloat) -> some View {
        Button(action: cancelPromotion) {
            Image(systemName: "xmark").font(.system(size: size * 0.2, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size * 0.45).background(Desk.coal)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel("Cancel promotion")
        .accessibilityHint("Press Escape")
    }

    private func promotionChoices(_ strip: PromotionStrip, turn: BoardPerspective, size: CGFloat) -> some View {
        let destination = side.label(at: strip.anchor)
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture(perform: cancelPromotion)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                if strip.anchor >= 8 { cancelPromotionButton(size) }
                ForEach(strip.moves, id: \.uci) { move in
                    if let code = move.promotion, let cell = strip.cell(for: move) {
                        let figure = turn == .white ? Character(code.uppercased()) : code
                        let current = cell == promotionCell
                        Button { promote(move) } label: {
                            ZStack {
                                (current ? BoardTheme.action : theme.dark
                                    ? Color(red: 0.78, green: 0.83, blue: 0.88)
                                    : Color(red: 0.95, green: 0.94, blue: 0.83))
                                pieces.figure(figure, on: theme)
                                    .padding(size * 0.08)
                                if current {
                                    Rectangle().strokeBorder(Desk.coal, lineWidth: 2)
                                }
                            }
                            .frame(width: size, height: size)
                            .overlay(alignment: .topLeading) {
                                if size >= 42 {
                                    Text(code.uppercased()).font(.system(size: size * 0.16, weight: .bold))
                                        .foregroundStyle(Desk.coal).padding(size * 0.055)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .onHover { if $0 { promotionCell = cell } }
                        .accessibilityLabel("Promote on \(destination) to \(pieceName(code))")
                        .accessibilityHint("Press \(code.uppercased())")
                        .accessibilityAddTraits(current ? .isSelected : [])
                    }
                }
                if strip.anchor < 8 { cancelPromotionButton(size) }
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.09))
            .shadow(color: .black.opacity(0.45), radius: 7, y: 2)
            .offset(x: CGFloat(strip.start % 8) * size, y: strip.anchor < 8 ? 0 : 3.55 * size)
        }
    }

    @ViewBuilder
    private func marker(_ target: BoardInput.Target, cell: Int, hover: Bool) -> some View {
        let tint = theme.targetInk(cell: cell)
        let opacity: Double = if reduceTransparency { 1 }
            else if contrast == .increased { 0.7 }
            else { tint == .black ? 0.16 : 0.13 }
        if hover { tint.opacity(0.12) }
        LegalMoveMarker(target: target).fill(tint.opacity(opacity), style: FillStyle(eoFill: true))
    }

    private func correction(square: Int, target: Bool, size: CGFloat) -> some View {
        let cell = side.cell(for: square)
        let tint = target ? Color(red: 0.02, green: 0.32, blue: 0.22) : Color(red: 0.58, green: 0.12, blue: 0.04)
        return Rectangle().strokeBorder(tint, lineWidth: 3)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 2) {
                    Text(side.label(at: cell))
                    Image(systemName: target ? "checkmark" : "xmark")
                }
                .font(.system(size: max(10, size * 0.17), weight: .bold))
                .padding(3).foregroundStyle(.white).background(tint)
            }
            .frame(width: size, height: size)
            .offset(x: CGFloat(cell % 8) * size, y: CGFloat(cell / 8) * size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func cell(_ index: Int, size: CGFloat, lifted: Int?, source: Int?,
                      target: BoardInput.Target?, hover: Bool) -> some View {
        let square = side.square(at: index)
        let piece = position?.pieces[square] ?? " "
        let check = warning?.square == square ? warning : nil
        let mark = highlight?.to == square ? (practiceMark?.label ?? quality?.rawValue) : nil
        let label = side.label(at: index)
        let color = piece == " " ? "" : (piece.isUppercase ? "White " : "Black ")
        let hint = target == .capture ? ", legal capture" : (target == .quiet ? ", legal move" : "")
        let extra = threats?.label(at: square) ?? ""
        return ZStack {
            Color.clear.contentShape(Rectangle())
            if source == square { (threats == nil ? BoardTheme.action : Color.teal).opacity(0.64) }
            check?.background(size: size)
            if hintSquare == square {
                BoardTheme.action.opacity(0.5)
                Rectangle().strokeBorder(Desk.coal, lineWidth: max(3, size * 0.06) + 1)
                Rectangle().strokeBorder(BoardTheme.action, lineWidth: max(3, size * 0.06))
            }
            if let target { marker(target, cell: index, hover: hover).allowsHitTesting(false) }
            BoardSquareContent(cell: index, label: label, size: size, theme: theme, inside: inside, pieces: pieces,
                               piece: motion?.transition.covers(square) == true ? " " : piece,
                               showLabels: labels, lifted: lifted == square,
                               lastMove: quality == nil && (highlight?.from == square || highlight?.to == square))
            if source == square {
                Rectangle().strokeBorder(theme.dark ? Color.white : Color.black.opacity(0.72), lineWidth: 3)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(color)\(pieceName(piece))\(source == square ? ", selected" : "")\(hint)\(hintSquare == square ? ", hinted piece" : "")\(warning?.label(at: square) ?? "")\(mark.map { ", " + $0 } ?? "")\(extra)")
        .accessibilityActions {
            if interactive, let threats, piece != " " {
                Button("Inspect \(label)") { threats.inspect(square) }
            }
            if interactive && (play != nil || pick != nil) {
                Button("Select \(label)") { select(square) }
            }
        }
    }
}

/// Let the compositor slide the pieces while SwiftUI lays out the inspector.
/// The board and accessibility tree already describe the selected position.
struct ReplayLayer: NSViewRepresentable {
    let transition: ReplayFrame.Transition
    let side: BoardPerspective
    let pieces: PieceSet
    let theme: BoardTheme
    let size: CGFloat
    let duration: Double
    let finish: @MainActor () -> Void

    final class Surface: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface(frame: .zero)
        view.wantsLayer = true
        func sprite(_ piece: Character, at square: Int) -> CALayer {
            let layer = CALayer()
            layer.bounds.size = CGSize(width: size, height: size)
            layer.position = center(square)
            layer.contents = pieces.figureImage(piece)
            layer.contentsGravity = .resizeAspect
            layer.contentsScale = context.environment.displayScale
            layer.shadowColor = NSColor.white.cgColor
            layer.shadowOpacity = Float(theme.rimOpacity(for: piece))
            layer.shadowRadius = 0.7
            layer.shadowOffset = .zero
            view.layer?.addSublayer(layer)
            return layer
        }
        func animate(_ layer: CALayer, _ key: String, from: Any) {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.duration = duration
            // Linear time with the same smoothstep easing as the original slide.
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 1 / 3, 0, 2 / 3, 1)
            layer.add(animation, forKey: key)
        }
        // Wait for every sprite, including the rook when castling and any capture fade.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [finish] in
            Task { @MainActor in finish() }
        }
        if let capture = transition.captured {
            let layer = sprite(capture.piece, at: capture.square)
            layer.opacity = transition.backwards ? 1 : 0
            animate(layer, "opacity", from: 1 - layer.opacity)
        }
        for slide in transition.slides {
            animate(sprite(slide.piece, at: slide.to), "position", from: center(slide.from))
        }
        CATransaction.commit()
        return view
    }

    // Each motion owns a fresh surface. Unrelated view updates must not restart it.
    func updateNSView(_ view: Surface, context: Context) {}

    private func center(_ square: Int) -> CGPoint {
        let cell = side.cell(for: square)
        return CGPoint(x: (CGFloat(cell % 8) + 0.5) * size, y: (CGFloat(cell / 8) + 0.5) * size)
    }
}
