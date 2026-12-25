import Foundation
import Testing
import TrainerCore

struct BoardAnnotationTests {
    @Test func allArrowsFromBothSides() throws {
        for side in BoardPerspective.allCases {
            var knights = 0
            for start in 0..<64 {
                for end in 0..<64 {
                    var annotations = BoardAnnotations()
                    annotations.begin(at: side.square(at: start))
                    annotations.drag(to: side.square(at: end))
                    let mark = try #require(annotations.preview)
                    #expect(side.cell(for: mark.from) == start)
                    #expect(side.cell(for: mark.to) == end)
                    let dx = abs(start % 8 - end % 8)
                    let dy = abs(start / 8 - end / 8)
                    if dx * dy == 2 {
                        knights += 1
                        let corner = try #require(mark.bend)
                        let bend = side.cell(for: corner)
                        #expect(abs(start - bend) == (dx == 2 ? 2 : 16))
                        #expect(abs(end - bend) == (dx == 2 ? 8 : 1))
                    } else {
                        #expect(mark.bend == nil)
                    }
                }
            }
            #expect(knights == 336)
        }
    }

    @Test func multipleArrowsHighlightsAndCancellation() throws {
        var annotations = BoardAnnotations()
        annotations.begin(at: 62)
        annotations.drag(to: 45)
        let arrow = try #require(annotations.preview)
        #expect(arrow.bend == 46) // g8 → g6 → f6
        annotations.finish(at: 45)
        #expect(!annotations.drawing && annotations.preview == nil)
        annotations.begin(at: 45)
        annotations.finish(at: 45)
        #expect(annotations.marks.count == 2)
        #expect(annotations.marks.last?.from == annotations.marks.last?.to)
        annotations.begin(at: 1)
        annotations.drag(to: nil)
        #expect(annotations.preview == nil && annotations.drawing)
        annotations.drag(to: 18)
        #expect(annotations.preview?.to == 18)
        annotations.finish(at: nil)
        annotations.begin(at: 5)
        annotations.cancel()
        annotations.finish(at: 6)
        #expect(annotations.marks.count == 2)
        annotations.begin(at: 45)
        annotations.finish(at: 45)
        #expect(annotations.marks == [arrow])
        annotations.begin(at: 62)
        annotations.finish(at: 45)
        #expect(annotations.marks.isEmpty)
        annotations.begin(at: 0)
        annotations.finish(at: 63)
        annotations.begin(at: 63)
        annotations.clear()
        #expect(annotations.marks.isEmpty && !annotations.drawing && annotations.preview == nil)
    }

    @Test(arguments: [6, 21])
    func recolorThenToggleHighlightOrArrow(destination: Int) throws {
        var annotations = BoardAnnotations()
        annotations.begin(at: 6)
        annotations.finish(at: destination)
        let original = try #require(annotations.marks.first)
        #expect(original.ink == (destination == 6 ? .red : .amber))

        annotations.begin(at: 6, ink: .blue, highlight: .blue)
        annotations.drag(to: destination)
        let replacement = try #require(annotations.preview)
        #expect(replacement.hasSamePath(as: original) && replacement.ink == .blue)
        annotations.finish(at: nil)
        #expect(annotations.marks == [original])

        annotations.begin(at: 6, ink: .blue, highlight: .blue)
        annotations.drag(to: nil)
        annotations.finish(at: destination)
        #expect(annotations.marks == [replacement])
        annotations.begin(at: 6, ink: .blue, highlight: .blue)
        annotations.finish(at: destination)
        #expect(annotations.marks.isEmpty)
    }

    @Test func hitTestingAfterResize() {
        for side in BoardPerspective.allCases {
            for size: CGFloat in [35.5, 60, 82.125] {
                for cell in 0..<64 {
                    let point = CGPoint(x: (CGFloat(cell % 8) + 0.5) * size, y: (CGFloat(cell / 8) + 0.5) * size)
                    #expect(side.square(at: point, cellSize: size) == side.square(at: cell))
                }
                #expect(side.square(at: CGPoint(x: 0, y: 0), cellSize: size) == side.square(at: 0))
                #expect(side.square(at: CGPoint(x: -1, y: 0), cellSize: size) == nil)
                #expect(side.square(at: CGPoint(x: 0, y: 8 * size), cellSize: size) == nil)
                #expect(side.square(at: CGPoint(x: 8 * size, y: size), cellSize: size) == nil)
            }
        }
    }
}
