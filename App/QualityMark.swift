import SwiftUI
import TrainerCore

extension MoveQuality {
    enum Glyph {
        case text(String), symbol(String), check
    }

    var badgeStyle: (glyph: Glyph, color: Color) {
        switch self {
        case .brilliant: (.text("!!"), Desk.color(0x00647C, 0x1EC8F0))
        case .only: (.text("1"), Desk.color(0x5743A2, 0xC3B3FF))
        case .great: (.text("!"), Desk.color(0x406515, 0x9DD552))
        case .book: (.symbol("text.justify"), Desk.accent)
        case .best: (.symbol("star.fill"), Desk.color(0x55505F, 0xC2BECC))
        case .excellent: (.symbol("hand.thumbsup.fill"), Desk.color(0x55505F, 0xC2BECC))
        case .good: (.check, Desk.color(0x55505F, 0xC2BECC))
        case .forced: (.symbol("arrow.right"), Desk.color(0x4A5365, 0xAAB5CB))
        case .inaccuracy: (.text("?!"), Desk.color(0x5147A8, 0xA6A6FF))
        case .mistake: (.text("?"), Desk.rose)
        case .missed: (.symbol("nosign"), Desk.color(0x8D327F, 0xF2A0E8))
        case .blunder: (.text("??"), Desk.color(0x9B252D, 0xFF8383))
        }
    }
}

private extension View {
    func moveBadge(color: Color, diameter: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: diameter * 0.25, style: .continuous)
        return foregroundStyle(color)
            .frame(width: diameter, height: diameter)
            .background {
                shape.fill(Desk.surface)
                shape.fill(color.opacity(0.18))
            }
    }
}

struct QualityMark: View {
    let quality: MoveQuality
    var diameter: CGFloat = 19
    var onBoard = false

    var body: some View {
        let style = quality.badgeStyle
        Group {
            switch style.glyph {
            case .check:
                ResultBadge.correct.icon(diameter: diameter)
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: diameter * 0.53, weight: .semibold))
                    .moveBadge(color: style.color, diameter: diameter)
            case .text(let glyph):
                Text(glyph)
                    .font(.system(size: diameter * (glyph.count > 1 ? 0.59 : 0.69), weight: .heavy))
                    .moveBadge(color: style.color, diameter: diameter)
            }
        }
        .shadow(color: .black.opacity(onBoard ? 0.35 : 0), radius: 2, y: 1)
        .accessibilityLabel(quality.rawValue).help(quality.rawValue)
    }
}
