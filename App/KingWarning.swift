import SwiftUI
import TrainerCore

/// Board feedback follows the legal position, including every way to get
/// out of check. A lack of king moves alone does not establish mate.
struct KingWarning {
    let square: Int
    let winner: Int?
    var mate: Bool { winner != nil }

    func label(at cell: Int) -> String {
        if cell == square { return mate ? ", checkmate" : ", in check" }
        return cell == winner ? ", winner by checkmate" : ""
    }

    init?(_ position: Position?) {
        guard let position, let king = position.checkedKing else { return nil }
        square = king
        winner = position.legalMoves.isEmpty
            ? position.pieces.firstIndex(of: position.turn == .white ? "k" : "K")
            : nil
    }

    @ViewBuilder func background(size: CGFloat) -> some View {
        if mate {
            Color(red: 0.78, green: 0.08, blue: 0.16).opacity(0.26)
        } else {
            RadialGradient(colors: [.red, .red.opacity(0.85), .red.opacity(0.12)],
                           center: .center, startRadius: 0, endRadius: size * 0.7)
            Rectangle().strokeBorder(Color(red: 0.98, green: 0.24, blue: 0.22), lineWidth: 2)
        }
    }

    @ViewBuilder func badges(side: BoardPerspective, size: CGFloat) -> some View {
        if let winner {
            ZStack {
                ResultBadge.checkmate.mark(square, side: side, size: size)
                ResultBadge.crown.mark(winner, side: side, size: size)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Fixed colors keep the same result legible over the board in either window appearance.
enum ResultBadge: Shape {
    case correct, miss, crown, checkmate

    private var isPracticeMark: Bool { self == .correct || self == .miss }

    func boardDiameter(square: Int, side: BoardPerspective, size: CGFloat) -> CGFloat {
        // Keep the top-right badge smaller where both board edges meet.
        let topRight = side.cell(for: square) == 7
        if isPracticeMark { return size * (topRight ? 0.28 : 0.35) }
        return size * (topRight ? 0.39 : 0.49)
    }

    func mark(_ square: Int, side: BoardPerspective, size: CGFloat, padding: CGFloat = 0) -> some View {
        let diameter = boardDiameter(square: square, side: side, size: size)
        return icon(diameter: diameter)
            .shadow(color: .black.opacity(isPracticeMark ? 0.24 : 0.33), radius: diameter * 0.06, y: diameter * 0.04)
            .position(badgeCenter(square: square, side: side, size: size, diameter: diameter, padding: padding))
    }

    func icon(diameter: CGFloat) -> some View {
        let colors: [Color] = switch self {
        case .correct, .crown: [Color(red: 0.37, green: 0.69, blue: 0.20), Color(red: 0.14, green: 0.52, blue: 0.20)]
        case .miss, .checkmate: [Color(red: 1, green: 0.34, blue: 0.24), Color(red: 0.86, green: 0.09, blue: 0.15)]
        }
        return Circle()
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: diameter * 0.028))
            .overlay {
                self.fill(.white).padding(diameter * 0.16)
            }
            .frame(width: diameter, height: diameter)
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch self {
        case .correct:
            p.move(to: CGPoint(x: 3, y: 12.4))
            p.addLine(to: CGPoint(x: 9.5, y: 18.7))
            p.addLine(to: CGPoint(x: 21, y: 5.6))
        case .miss:
            p.move(to: CGPoint(x: 5, y: 5))
            p.addLine(to: CGPoint(x: 19, y: 19))
            p.move(to: CGPoint(x: 5, y: 19))
            p.addLine(to: CGPoint(x: 19, y: 5))
        case .crown:
            p.move(to: CGPoint(x: 2.2, y: 18.2))
            p.addLine(to: CGPoint(x: 0.15, y: 7.2))
            p.addQuadCurve(to: CGPoint(x: 1.7, y: 6.4), control: CGPoint(x: -0.15, y: 5.15))
            p.addLine(to: CGPoint(x: 6.8, y: 11.9))
            p.addLine(to: CGPoint(x: 11.05, y: 3.55))
            p.addQuadCurve(to: CGPoint(x: 12.95, y: 3.55), control: CGPoint(x: 12, y: 1.75))
            p.addLine(to: CGPoint(x: 17.2, y: 11.9))
            p.addLine(to: CGPoint(x: 22.3, y: 6.4))
            p.addQuadCurve(to: CGPoint(x: 23.85, y: 7.2), control: CGPoint(x: 24.15, y: 5.15))
            p.addLine(to: CGPoint(x: 21.8, y: 18.2))
            p.addQuadCurve(to: CGPoint(x: 20.5, y: 19.45), control: CGPoint(x: 21.65, y: 19.25))
            p.addQuadCurve(to: CGPoint(x: 3.5, y: 19.45), control: CGPoint(x: 12, y: 20.8))
            p.addQuadCurve(to: CGPoint(x: 2.2, y: 18.2), control: CGPoint(x: 2.35, y: 19.25))
            p.closeSubpath()
        case .checkmate:
            for x: CGFloat in [9.1, 17.3] {
                p.move(to: CGPoint(x: x, y: 2.5))
                p.addLine(to: CGPoint(x: x - 2.4, y: 21.5))
            }
            for (x, y): (CGFloat, CGFloat) in [(3.7, 8), (2.7, 16)] {
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x + 17.6, y: y))
            }
            p = p.strokedPath(StrokeStyle(lineWidth: 3.3, lineCap: .round))
        }
        if self == .correct || self == .miss {
            p = p.strokedPath(StrokeStyle(lineWidth: 4.75, lineCap: .round, lineJoin: .round))
        }
        return p.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

func badgeCenter(square: Int, side: BoardPerspective, size: CGFloat, diameter: CGFloat, padding: CGFloat = 0) -> CGPoint {
    let cell = side.cell(for: square)
    let x = CGFloat(cell % 8 + 1) * size - diameter * 0.22
    let y = CGFloat(cell / 8) * size + diameter * 0.22
    // Let move badges straddle the outer grid lines within the board's padding.
    let limit = diameter / 2 - padding
    return CGPoint(x: min(size * 8 - limit, x), y: max(limit, y))
}
