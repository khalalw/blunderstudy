import SwiftUI
import TrainerCore

extension MoveQuality {
    var badgeStyle: (glyph: String, symbol: Bool, color: Color) {
        switch self {
        case .brilliant: ("!!", false, Desk.color(0x00647C, 0x1EC8F0))
        case .only: ("1", false, Desk.color(0x5743A2, 0xC3B3FF))
        case .great: ("!", false, Desk.color(0x406515, 0x9DD552))
        case .book: ("text.justify", true, Desk.accent)
        case .best: ("star.fill", true, Desk.color(0x55505F, 0xC2BECC))
        case .excellent: ("hand.thumbsup.fill", true, Desk.color(0x55505F, 0xC2BECC))
        case .good: ("checkmark", true, Desk.color(0x55505F, 0xC2BECC))
        case .forced: ("arrow.right", true, Desk.color(0x4A5365, 0xAAB5CB))
        case .inaccuracy: ("?!", false, Desk.color(0x5147A8, 0xA6A6FF))
        case .mistake: ("?", false, Desk.rose)
        case .missed: ("nosign", true, Desk.color(0x8D327F, 0xF2A0E8))
        case .blunder: ("??", false, Desk.color(0x9B252D, 0xFF8383))
        }
    }
}

extension View {
    func moveBadge(color: Color, diameter: CGFloat, onBoard: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: diameter * 0.25, style: .continuous)
        return foregroundStyle(color)
            .frame(width: diameter, height: diameter)
            .background {
                shape.fill(Desk.surface)
                shape.fill(color.opacity(0.18))
            }
            .shadow(color: .black.opacity(onBoard ? 0.35 : 0), radius: 2, y: 1)
    }
}

struct QualityMark: View {
    let quality: MoveQuality
    var diameter: CGFloat = 19
    var onBoard = false

    var body: some View {
        let style = quality.badgeStyle
        Group {
            if style.symbol {
                Image(systemName: style.glyph)
                    .font(.system(size: diameter * 0.53, weight: .semibold))
            } else {
                Text(style.glyph)
                    .font(.system(size: diameter * (style.glyph.count > 1 ? 0.59 : 0.69), weight: .heavy))
            }
        }
        .moveBadge(color: style.color, diameter: diameter, onBoard: onBoard)
        .accessibilityLabel(quality.rawValue).help(quality.rawValue)
    }
}
