import AppKit
import Testing
@testable import Blunderstudy

@MainActor
struct AppIconTests {
    @Test func developmentIconHasASquareMasterAndTransparentCorners() throws {
        let icon = try #require(BlunderstudyApp.appIcon)
        let image = try #require(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(image.width == image.height)
        #expect(image.width >= 1024)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let corner = try #require(bitmap.colorAt(x: 0, y: 0))
        let center = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2))
        #expect(corner.alphaComponent < 0.05)
        #expect(center.alphaComponent > 0.95)
    }
}
