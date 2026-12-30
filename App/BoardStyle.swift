import SwiftUI
import TrainerCore

enum ReplaySpeed: String, CaseIterable {
    case off = "Off", fast = "Fast", normal = "Normal", slow = "Slow"

    var duration: Double {
        switch self {
        case .off: 0
        case .fast: 0.08
        case .normal: 0.14
        case .slow: 0.25
        }
    }
}

enum BoardTheme: String, CaseIterable {
    case dusk = "Dusk", slate = "Slate", sage = "Sage"

    case burl = "Burl", olmo = "Olmo", marble = "Marble", terrazzo = "Terrazzo"
    case felt = "Felt", blueprint = "Blueprint", leather = "Leather", zellige = "Zellige"

    static let defaultTheme = BoardTheme.dusk
    // Keep selection independent of the window appearance and the last move.
    static let action = Desk.lavender

    private var palette: (UInt32, UInt32) {
        switch self {
        case .dusk: (0x9896B4, 0x353751)
        case .slate: (0x788a9c, 0x293345)
        case .sage: (0xebede3, 0x829c8f)
        case .burl: (0xd9aa77, 0x603926)
        case .olmo: (0xecdab1, 0x92401a)
        case .marble: (0xf7f5ef, 0x636b77)
        case .terrazzo: (0xefebe6, 0x3f49a7)
        case .felt: (0xe6dfcf, 0x275c4c)
        case .blueprint: (0x5b94e2, 0x1f468d)
        case .leather: (0xccb08c, 0x734635)
        case .zellige: (0xe9e3d8, 0x2d7981)
        }
    }

    func rimOpacity(for piece: Character) -> Double {
        guard self != .sage, piece.isLowercase else { return 0 }
        return self == .dusk ? 0.85 : 0.65
    }

    var dark: Bool { self == .dusk || self == .slate || self == .blueprint }
    var highlight: Color {
        if self == .dusk { return Color(nsColor: BoardAnnotations.Ink.lilac.color) }
        return dark ? .cyan : .yellow
    }

    var lastMoveHighlight: Color { highlight.opacity(0.38) }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    func targetInk(cell: Int) -> Color {
        (cell / 8 + cell % 8).isMultiple(of: 2) || self == .sage ? .black : .white
    }

    // Tint the opposite square color toward a stronger contrast on muted boards.
    func coordinateInk(cell: Int, increasedContrast: Bool, lastMove: Bool = false) -> Color {
        let lightSquare = (cell / 8 + cell % 8).isMultiple(of: 2)
        if increasedContrast { return targetInk(cell: cell) }
        if self == .dusk && lastMove && !lightSquare { return .white }
        if self == .dusk { return color(lightSquare ? 0x1B1B2B : 0xD5D5EE) }
        // Both Sage swatches are too light for small white lettering.
        if self == .sage { return color(palette.1).mix(with: .black, by: lightSquare ? 0.5 : 0.8) }
        if lightSquare { return color(palette.1).mix(with: .black, by: dark ? 0.50 : 0.25) }
        return color(palette.0).mix(with: .white, by: self == .slate ? 0.32 : 0.60)
    }

    // Blend the relief once under the board. The preview crops the same top-left squares.
    @MainActor func surface(size: CGFloat, lastMove: (from: Int, to: Int, tint: Color)? = nil) -> some View {
        let (light, dark) = palette
        return Canvas { context, _ in
            for row in 0..<8 {
                for column in 0..<8 {
                    let rgb = (row + column).isMultiple(of: 2) ? light : dark
                    let tile = Path(CGRect(x: CGFloat(column) * size, y: CGFloat(row) * size,
                                           width: size, height: size))
                    context.fill(tile, with: .color(color(rgb)), style: FillStyle(antialiased: false))
                    let cell = row * 8 + column
                    if let lastMove, cell == lastMove.from || cell == lastMove.to {
                        context.fill(tile, with: .color(lastMove.tint), style: FillStyle(antialiased: false))
                    }
                }
            }
        }
        .frame(width: size * 8, height: size * 8)
        .overlay {
            if self != .dusk && self != .slate && self != .sage,
               let image = boardImage("boards/" + rawValue.lowercased() + ".webp") {
                Image(nsImage: image).resizable().blendMode(.hardLight)
            }
        }
        .compositingGroup().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Coordinates stay on their squares when a piece is lifted or sliding.
struct BoardSquareContent: View {
    let cell: Int
    let label: String
    let size: CGFloat
    let theme: BoardTheme
    let inside: Bool
    let pieces: PieceSet
    let piece: Character
    var showLabels = true
    var lifted = false
    var lastMove = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let edge = showLabels && (cell % 8 == 0 || cell >= 56)
        ZStack {
            if edge { coordinates }
            if piece != " " {
                let figure = pieces.figure(piece, on: theme)
                if lifted {
                    figure.opacity(0.25)
                } else if edge && inside && !reduceTransparency && contrast != .increased {
                    // Let a little ink show through only where a glyph crosses the piece.
                    figure.frame(width: size, height: size).mask {
                        Color.white.overlay { coordinates.opacity(0.18).blendMode(.destinationOut) }
                            .compositingGroup()
                    }
                } else {
                    figure
                }
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var coordinates: some View {
        Color.clear
            .overlay(alignment: inside ? .topLeading : .leading) {
                if cell % 8 == 0 {
                    Text(String(label.suffix(1)))
                        .offset(x: inside ? size * 0.05 : -16, y: inside ? size * 0.035 : 0)
                }
            }
            .overlay(alignment: inside ? .bottomTrailing : .bottom) {
                if cell >= 56 {
                    Text(String(label.prefix(1)))
                        .offset(x: inside ? -size * 0.045 : 0, y: inside ? -size * 0.025 : 19)
                }
            }
            .font(inside ? .system(size: max(9, size * 0.20), weight: .semibold) : .caption.monospacedDigit())
            .foregroundStyle(inside ? theme.coordinateInk(cell: cell, increasedContrast: contrast == .increased,
                                                         lastMove: lastMove) : Color.primary)
    }
}

@MainActor private let boardImages: NSCache<NSString, NSImage> = {
    let images = NSCache<NSString, NSImage>()
    images.totalCostLimit = 48 * 1024 * 1024
    return images
}()

@MainActor private func boardImage(_ name: String) -> NSImage? {
    if let cached = boardImages.object(forKey: name as NSString) { return cached }
    let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
    guard let file = bundle.url(forResource: name, withExtension: nil, subdirectory: "Pieces"),
          let image = NSImage(contentsOf: file) else { return nil }
    let rep = image.representations.first
    let bytes: Int
    if name.hasSuffix(".svg") {
        // Vector reps report zero pixels and have widely different intrinsic sizes.
        // Use a common point size and budget for a cached 2× rendering.
        image.size = NSSize(width: 160, height: 160)
        bytes = 320 * 320 * 4
    } else {
        bytes = (rep?.pixelsWide ?? 1) * (rep?.pixelsHigh ?? 1) * 4
    }
    boardImages.setObject(image, forKey: name as NSString, cost: bytes)
    return image
}

@MainActor enum PieceSet: String, CaseIterable {
    case mellow = "Mellow", sahne = "Sahne", kosal = "Kosal", mindTheCheck = "MindTheCheck"
    case classicStaunton = "Classic Staunton", modernStaunton = "Modern Staunton"
    case mtcStaunton = "MTC Staunton", meridianShaded = "Meridian Shaded"
    case caliente = "Caliente", calienteWood = "Caliente Wood"

    static let defaultSet = PieceSet.mellow

    func image(_ piece: Character) -> NSImage? {
        let format = self == .mellow ? "webp" : "svg"
        let folder = rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
        let name = (piece.isUppercase ? "w" : "b") + piece.uppercased()
        return boardImage("\(folder)/\(name).\(format)")
    }

    func figureImage(_ piece: Character) -> NSImage? {
        guard piece != " " else { return nil }
        let fallback: PieceSet = self == .defaultSet ? .sahne : .defaultSet
        return image(piece) ?? fallback.image(piece)
    }

    @ViewBuilder func figure(_ piece: Character, on theme: BoardTheme) -> some View {
        if let image = figureImage(piece) {
            Image(nsImage: image).resizable().scaledToFit()
                .shadow(color: .white.opacity(theme.rimOpacity(for: piece)), radius: 0.7)
        }
    }
}
