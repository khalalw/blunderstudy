import AppKit

// Match the Dusk rook. The app and the Applications folder are real Finder icons.
let bounds = NSRect(x: 0, y: 0, width: 600, height: 352)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 704,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = bounds.size
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

let indigo = NSColor(srgbRed: 0.18, green: 0.17, blue: 0.30, alpha: 1)
let purple = NSColor(srgbRed: 0.43, green: 0.31, blue: 0.79, alpha: 1)
let lilac = NSColor(srgbRed: 0.91, green: 0.89, blue: 1, alpha: 1)
NSGradient(starting: .white, ending: lilac)!.draw(in: bounds, angle: 305)
for x in stride(from: 0, to: 600, by: 40) {
    for y in stride(from: -16, to: 352, by: 40) where ((x + y + 16) / 40).isMultiple(of: 2) {
        let distance = min(x + y + 16, 560 - x + 344 - y)
        if distance < 220 {
            purple.withAlphaComponent(0.08 * (1 - CGFloat(distance) / 220)).setFill()
            NSRect(x: x, y: y, width: 40, height: 40).fill()
        }
    }
}

func centered(_ string: String, at y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let text = NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
    ])
    text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: bounds.height - y - text.size().height / 2))
}
centered("Install Blunderstudy", at: 55, size: 27, weight: .bold, color: indigo)
centered("Drag Blunderstudy to Applications.", at: 87, size: 16, weight: .regular, color: indigo)

let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 264, y: 160))
arrow.line(to: NSPoint(x: 336, y: 160))
arrow.move(to: NSPoint(x: 316, y: 180))
arrow.line(to: NSPoint(x: 336, y: 160))
arrow.line(to: NSPoint(x: 316, y: 140))
arrow.lineWidth = 6
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
purple.setStroke()
arrow.stroke()
try bitmap.representation(using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!
    .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
