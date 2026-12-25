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
            Color(red: 0.78, green: 0.08, blue: 0.16).opacity(0.64)
        } else {
            RadialGradient(colors: [.red, .red.opacity(0.85), .red.opacity(0.12)],
                           center: .center, startRadius: 0, endRadius: size * 0.7)
        }
        Rectangle().strokeBorder(Color(red: 0.98, green: 0.24, blue: 0.22), lineWidth: 2)
    }

    @ViewBuilder func badges(side: BoardPerspective, size: CGFloat) -> some View {
        if let winner {
            ZStack {
                ResultBadge.fallenKing.mark(square, side: side, size: size)
                ResultBadge.crown.mark(winner, side: side, size: size)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Draw both silhouettes on the same 24-point grid so they stay legible on small boards.
private enum ResultBadge: Shape {
    case crown, fallenKing

    func mark(_ square: Int, side: BoardPerspective, size: CGFloat) -> some View {
        let diameter = size * 0.49
        let colors: [Color] = switch self {
        case .crown: [Color(red: 0.48, green: 0.79, blue: 0.28), Color(red: 0.20, green: 0.59, blue: 0.24)]
        case .fallenKing: [Color(red: 1, green: 0.34, blue: 0.24), Color(red: 0.86, green: 0.09, blue: 0.15)]
        }
        return Circle()
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: diameter * 0.035))
            .overlay {
                self.fill(.white, style: FillStyle(eoFill: true))
                    .padding(diameter * 0.16)
            }
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.33), radius: diameter * 0.06, y: diameter * 0.04)
            .position(badgeCenter(square: square, side: side, size: size, diameter: diameter))
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch self {
        case .crown:
            p.move(to: CGPoint(x: 1.5, y: 19))
            p.addLine(to: CGPoint(x: 0, y: 7))
            p.addQuadCurve(to: CGPoint(x: 1.6, y: 6.2), control: CGPoint(x: 0, y: 5))
            p.addLine(to: CGPoint(x: 6.8, y: 10.5))
            p.addLine(to: CGPoint(x: 11, y: 3))
            p.addQuadCurve(to: CGPoint(x: 13, y: 3), control: CGPoint(x: 12, y: 1.4))
            p.addLine(to: CGPoint(x: 17.2, y: 10.5))
            p.addLine(to: CGPoint(x: 22.4, y: 6.2))
            p.addQuadCurve(to: CGPoint(x: 24, y: 7), control: CGPoint(x: 24, y: 5))
            p.addLine(to: CGPoint(x: 22.5, y: 19))
            p.addQuadCurve(to: CGPoint(x: 1.5, y: 19), control: CGPoint(x: 12, y: 22))
            p.closeSubpath()
        case .fallenKing:
            p.move(to: CGPoint(x: 0, y: 10.5))
            for (x, y): (CGFloat, CGFloat) in [(2, 10.5), (2, 7.5), (5, 7.5), (5, 10.5), (8, 10.5)] {
                p.addLine(to: CGPoint(x: x, y: y))
            }
            p.addCurve(to: CGPoint(x: 20, y: 5), control1: CGPoint(x: 4, y: 0), control2: CGPoint(x: 14, y: -2))
            p.addLine(to: CGPoint(x: 24, y: 4))
            p.addLine(to: CGPoint(x: 24, y: 20))
            p.addLine(to: CGPoint(x: 20, y: 19))
            p.addCurve(to: CGPoint(x: 8, y: 13.5), control1: CGPoint(x: 14, y: 26), control2: CGPoint(x: 4, y: 24))
            for (x, y): (CGFloat, CGFloat) in [(5, 13.5), (5, 16.5), (2, 16.5), (2, 13.5), (0, 13.5)] {
                p.addLine(to: CGPoint(x: x, y: y))
            }
            p.closeSubpath()
            for y in [10, 14] {
                p.move(to: CGPoint(x: 12, y: y))
                p.addLine(to: CGPoint(x: 18, y: y))
                p.addQuadCurve(to: CGPoint(x: 12, y: y), control: CGPoint(x: 9, y: y == 10 ? 1 : 23))
                p.closeSubpath()
            }
        }
        return p.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

func badgeCenter(square: Int, side: BoardPerspective, size: CGFloat, diameter: CGFloat) -> CGPoint {
    let cell = side.cell(for: square)
    let x = CGFloat(cell % 8 + 1) * size - diameter * 0.22
    let y = CGFloat(cell / 8) * size + diameter * 0.22
    return CGPoint(x: min(size * 8 - diameter / 2, x), y: max(diameter / 2, y))
}
