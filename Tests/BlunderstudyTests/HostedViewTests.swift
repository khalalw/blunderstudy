import AppKit
import Testing

extension NSView {
    // Exercise the same named options and selection that VoiceOver uses.
    var segmentedGroups: [AnyObject] {
        func groups(in children: [Any]) -> [AnyObject] {
            children.flatMap { child -> [AnyObject] in
                let element = child as AnyObject
                if element.accessibilityRole?() == .tabGroup { return [element] }
                return groups(in: element.accessibilityChildren?() ?? [])
            }
        }
        return groups(in: accessibilityChildren() ?? [])
    }

    func segments(containing label: String) -> [AnyObject]? {
        for group in segmentedGroups {
            let options = (group.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            if options.contains(where: { $0.accessibilityLabel?() == label }) { return options }
        }
        for hit in visibleControls(named: label) {
            guard let parent = hit.accessibilityParent?() as AnyObject?,
                  parent.accessibilityRole?() == .tabGroup else { continue }
            return (parent.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        }
        return nil
    }

    // Scroll areas may omit SwiftUI controls from their children in an offscreen window.
    // Hit-test the visible rows even when several controls share one native subview.
    func visibleControls(named label: String) -> [AnyObject] {
        guard let window else { return [] }
        var matches: [AnyObject] = []
        var frames: Set<NSRect> = []
        for y in stride(from: CGFloat(8), to: bounds.height, by: 16) {
            for x in stride(from: CGFloat(20), to: bounds.width, by: 50) {
                let point = window.convertPoint(toScreen: convert(CGPoint(x: x, y: y), to: nil))
                guard let hit = accessibilityHitTest(point) as AnyObject?, hit.accessibilityLabel?() == label,
                      let frame = hit.accessibilityFrame?(), frames.insert(frame).inserted else { continue }
                matches.append(hit)
            }
        }
        return matches
    }

    func pressSegment(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let option = segments(containing: label)?.first { $0.accessibilityLabel?() == label }
        try #require(option?.accessibilityPerformPress?() == true, "Could not select \(label)", sourceLocation: sourceLocation)
    }

    // An offscreen SwiftUI host can defer observed changes until its next layout.
    // Flush the layout before dispatching another shortcut or reading accessibility.
    func refreshHost() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // Let asynchronous view tasks finish without repeating the input that started them.
    func waitForUI(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            refreshHost()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        try #require(condition(), sourceLocation: sourceLocation)
    }
}
