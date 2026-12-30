import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy

@MainActor
struct PieceSetTests {
    @Test func retiredChoicesUseMellowAndAvailableChoicesSurvive() throws {
        let suite = "PieceSetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func preference() -> PieceSet {
            AppStorage(wrappedValue: PieceSet.defaultSet, "pieceSet", store: defaults).wrappedValue
        }
        #expect(preference() == .mellow)
        for name in ["Tatiana", "Staunty", "Cardinal", "Glass", "Staunton", "Spatial", "Livius",
                     "Flat", "Fold", "Font Awesome", "Mochi", "Material Design", "Chessnut",
                     "Poppy", "Bop", "Pebble", "Loop", "Bitty"] {
            defaults.set(name, forKey: "pieceSet")
            #expect(preference() == .mellow)
        }
        for set in PieceSet.allCases {
            defaults.set(set.rawValue, forKey: "pieceSet")
            #expect(preference() == set)
        }
    }

    @Test func allPiecesRenderBeforeFallback() throws {
        #expect(PieceSet.allCases.map(\.rawValue) == [
            "Mellow", "Sahne", "Kosal", "MindTheCheck", "Classic Staunton",
            "Modern Staunton", "MTC Staunton", "Meridian Shaded", "Caliente", "Caliente Wood"
        ])
        for set in PieceSet.allCases {
            var drawings = Set<Data>()
            for piece in "KQRBNPkqrbnp" {
                let label = "\(set.rawValue) \(piece)"
                let image = try #require(set.image(piece), "\(label) is missing")
                let size = 60
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32))
                let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
                let bounds = CGRect(x: 0, y: 0, width: size, height: size)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.cgContext.clear(bounds)
                image.draw(in: bounds)
                NSGraphicsContext.restoreGraphicsState()

                let bytes = Data(bytes: try #require(bitmap.bitmapData), count: size * size * 4)
                let opaque = stride(from: 3, to: bytes.count, by: 4).count { bytes[$0] > 127 }
                #expect(opaque > size * size / 10, "\(label) rendered blank or too small")
                #expect(opaque < size * size * 3 / 4, "\(label) lost its transparent background")
                #expect(drawings.insert(bytes).inserted, "\(label) duplicates another piece")
            }
        }
    }
}
