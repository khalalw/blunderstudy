import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct AppearanceTests {
    private func sample(_ pixels: NSBitmapImageRep, x: Int) throws -> Color {
        // ImageRenderer writes sRGB. Avoid converting the calibrated colorAt tag a second time.
        let value = try #require(pixels.colorAt(x: x, y: 10))
        return Color(.sRGB, red: value.redComponent, green: value.greenComponent, blue: value.blueComponent)
    }

    private func contrast(_ a: Color, _ b: Color, in environment: EnvironmentValues) -> Float {
        func luminance(_ color: Color) -> Float {
            let rgb = color.resolve(in: environment)
            return 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func textAndControlsRemainLegible(_ scheme: ColorScheme) {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        for surface in [Desk.base, Desk.surface, Desk.inset] {
            for ink in [Desk.accent, Desk.muted, Desk.rose, Desk.mint, Desk.cyan, Desk.warning] {
                #expect(contrast(ink, surface, in: environment) >= 4.5)
            }
        }
        #expect(contrast(Desk.actionLabel, Desk.primaryFill, in: environment) >= 4.5)
        #expect(contrast(Desk.actionLabel, Desk.actionFill, in: environment) >= 4.5)
        #expect(contrast(.white, Desk.segmentFill, in: environment) >= 4.5)
        #expect(contrast(Desk.segmentText, Desk.segmentActive, in: environment) >= 4.5)
        #expect(contrast(Desk.segmentEdge, Desk.segmentActive, in: environment) >= 3)
        #expect(contrast(Desk.segmentEdge, Desk.base, in: environment) >= 3)
        #expect(contrast(Desk.lavender, Desk.coal, in: environment) >= 4.5)
        #expect(BoardTheme.action.resolve(in: environment) == Desk.lavender.resolve(in: environment))
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func onlyTheSelectedSegmentHasAnOutline(scheme: ColorScheme, rated: Bool) throws {
        let row = SegmentedChoice(title: "Game", selection: .constant(rated), options: [("Casual", false), ("Rated", true)])
            .frame(width: 288).environment(\.colorScheme, scheme)
        let pixels = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: row).cgImage))
        // Sample the leading edge of each option and the track just outside the first one.
        let start = try sample(pixels, x: 2)
        let middle = try sample(pixels, x: 144)
        let track = try sample(pixels, x: 0)
        let environment = EnvironmentValues()
        #expect(contrast(rated ? middle : start, track, in: environment) >= 3)
        #expect(contrast(rated ? start : middle, track, in: environment) < 1.1)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func quietButtonContrast(_ scheme: ColorScheme) throws {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        for surface in [Desk.base, Desk.surface, Desk.inset] {
            for tone in QuietButton.Tone.allCases {
                let swatch = tone.fill.frame(width: 20, height: 20)
                    .background(surface).environment(\.colorScheme, scheme)
                let pixels = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: swatch).cgImage))
                let background = try sample(pixels, x: 10)
                let ratio = contrast(tone.text, background, in: environment)
                #expect(ratio >= 4.5)
                #expect(contrast(Desk.accent, background, in: environment) >= 3)
            }
        }
    }

    @Test func duskSquaresAndInsideCoordinatesStayDistinct() throws {
        let theme = BoardTheme.defaultTheme
        #expect(theme == .dusk)
        #expect(BoardTheme(rawValue: "Slate") == .slate)
        let renderer = ImageRenderer(content: theme.surface(size: 20))
        let pixels = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let environment = EnvironmentValues()
        let light = try sample(pixels, x: 10)
        let dark = try sample(pixels, x: 30)
        #expect(contrast(light, dark, in: environment) >= 3)
        for increased in [false, true] {
            let rank = theme.coordinateInk(cell: 0, increasedContrast: increased)
            let file = theme.coordinateInk(cell: 56, increasedContrast: increased)
            #expect(contrast(rank, light, in: environment) >= 4.5)
            #expect(contrast(file, dark, in: environment) >= 4.5)
        }
    }

    @Test func practiceAndReviewChecksStayGreenInBothAppearances() throws {
        let environment = EnvironmentValues()
        var green: Color?
        for scheme in [ColorScheme.light, .dark] {
            let row = HStack(spacing: 0) {
                PracticeMark.correct.badge.icon(diameter: 40)
                QualityMark(quality: .good, diameter: 40)
                PracticeMark.miss.badge.icon(diameter: 40)
            }.environment(\.colorScheme, scheme)
            let pixels = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: row).cgImage))
            for x in [0, 40] {
                #expect(pixels.colorAt(x: x + 3, y: 3)?.alphaComponent == 0)
                let fill = try sample(pixels, x: x + 20)
                let rgb = fill.resolve(in: environment)
                #expect(rgb.green > max(rgb.red, rgb.blue))
                #expect(contrast(fill, .white, in: environment) >= 3)
                // Adjacent gradient samples can differ by one 8-bit level.
                if let green { #expect(contrast(fill, green, in: environment) < 1.02) }
                green = fill
                let stroke = try #require(pixels.colorAt(x: x + 17, y: 27))
                #expect(min(stroke.redComponent, stroke.greenComponent, stroke.blueComponent) > 0.95)
            }
            let miss = try sample(pixels, x: 100).resolve(in: environment)
            #expect(miss.red > miss.green)
        }
    }

    @Test func duskLastMoveAndAnnotationsUseDifferentColors() throws {
        let theme = BoardTheme.dusk
        #expect(BoardAnnotations.Ink.defaultArrow == .amber)
        let environment = EnvironmentValues()
        let lilac = Color(red: 212/255, green: 166/255, blue: 1)
        #expect(theme.highlight.resolve(in: environment) == lilac.resolve(in: environment))
        let board = theme.surface(size: 20, lastMove: (0, 1, theme.lastMoveHighlight))
        let pixels = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: board).cgImage))
        for cell in 0...1 {
            let square = try sample(pixels, x: 10 + 20 * cell)
            let label = theme.coordinateInk(cell: cell, increasedContrast: false, lastMove: true)
            #expect(contrast(label, square, in: environment) >= 4.5)
        }
    }

    @Test func quietTargetsAreSmallDiscsAndCapturesLeaveAClearCenter() throws {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        let dot = LegalMoveMarker(target: .quiet).path(in: rect)
        #expect(dot.boundingRect == CGRect(x: 40, y: 40, width: 40, height: 40))
        #expect(dot.contains(CGPoint(x: 60, y: 60)))
        let capture = LegalMoveMarker(target: .capture)
        #expect(capture.path(in: rect).boundingRect == rect)
        // Path.contains disagrees across macOS versions at the ellipse's midline.
        // Check the actual even-odd fill at the center, rim and corner.
        let marker = capture.fill(Color.black, style: FillStyle(eoFill: true))
            .frame(width: rect.width, height: rect.height)
        let pixels = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: marker).cgImage))
        #expect(pixels.colorAt(x: 60, y: 60)?.alphaComponent == 0)
        #expect(pixels.colorAt(x: 60, y: 7)?.alphaComponent == 0)
        #expect(pixels.colorAt(x: 60, y: 4)?.alphaComponent == 1)
        #expect(pixels.colorAt(x: 12, y: 12)?.alphaComponent == 1)
        #expect(BoardTheme.dusk.targetInk(cell: 0) == .black)
        #expect(BoardTheme.dusk.targetInk(cell: 1) == .white)
    }
}
