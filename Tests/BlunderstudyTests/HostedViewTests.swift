import AppKit
import Testing
@testable import Blunderstudy

// Dispatch through SwiftUI's shortcut registration without showing a window.
@MainActor func pressReplayArrow(_ key: Int, in window: NSWindow,
                                 modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> Bool {
    if !isRepeat { window.contentView?.refreshHost() }
    let character = String(try #require(Unicode.Scalar(key)))
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: isRepeat, keyCode: key == NSLeftArrowFunctionKey ? 123 : 124))
    return window.performKeyEquivalent(with: event)
}

@MainActor func pressPause(in window: NSWindow) throws {
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "p", charactersIgnoringModifiers: "p",
        isARepeat: false, keyCode: 35))
    try #require(window.performKeyEquivalent(with: event))
}

extension NSView {
    var replaySurface: ReplayLayer.Surface? {
        if let overlay = self as? ReplayLayer.Surface { return overlay }
        return subviews.lazy.compactMap { $0.replaySurface }.first
    }

    func expectSlide(replacing old: ReplayLayer.Surface? = nil, speed: ReplaySpeed,
                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        if speed == .off || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(replaySurface == nil, sourceLocation: sourceLocation)
            return
        }
        let surface = try #require(replaySurface, sourceLocation: sourceLocation)
        #expect(surface !== old, sourceLocation: sourceLocation)
        let slide = surface.layer?.sublayers?.last?.animation(forKey: "position")
        #expect(slide?.duration == speed.duration, sourceLocation: sourceLocation)
    }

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
        visibleControls { $0 == label }
    }

    func visibleControls(matching matchesLabel: (String) -> Bool) -> [AnyObject] {
        guard let window else { return [] }
        var matches: [AnyObject] = []
        var frames: Set<NSRect> = []
        for y in stride(from: CGFloat(8), to: bounds.height, by: 16) {
            for x in stride(from: CGFloat(20), to: bounds.width, by: 50) {
                let point = window.convertPoint(toScreen: convert(CGPoint(x: x, y: y), to: nil))
                guard let hit = accessibilityHitTest(point) as AnyObject?,
                      let label = hit.accessibilityLabel?(), matchesLabel(label),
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

    private var moreButton: NSPopUpButton? {
        if let button = self as? NSPopUpButton, button.accessibilityTitle() == "More", button.isEnabled {
            return button
        }
        return subviews.lazy.compactMap { $0.moreButton }.first
    }

    var hasMoreMenu: Bool { moreButton != nil }

    func moreMenuTitles(sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String] {
        try await withMoreMenu(sourceLocation: sourceLocation) { menu in
            menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title)
        }
    }

    func chooseMore(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await withMoreMenu(sourceLocation: sourceLocation) { menu in
            let item = try #require(menu.item(withTitle: title), "Missing \(title)", sourceLocation: sourceLocation)
            try #require(item.isEnabled && !item.isHidden, sourceLocation: sourceLocation)
            menu.performActionForItem(at: menu.index(of: item))
        }
        await Task.yield()
        refreshHost()
    }

    private func withMoreMenu<Result>(sourceLocation: SourceLocation, _ action: (NSMenu) throws -> Result) async throws -> Result {
        try await waitForUI({ hasMoreMenu }, sourceLocation: sourceLocation)
        let button = try #require(moreButton, sourceLocation: sourceLocation)
        let menu = try #require(button.menu, sourceLocation: sourceLocation)
        func populated() -> Bool {
            menu.items.contains { !$0.isHidden && !$0.title.isEmpty && $0.title != "More" }
        }
        // On macOS 15 the first click populates SwiftUI's menu. A second
        // click on the same offscreen button can block in native tracking.
        if #available(macOS 26, *) {
            menu.delegate?.menuWillOpen?(menu)
        } else if !populated() {
            menu.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil, afterDelay: 0, inModes: [.eventTracking])
            button.performClick(nil)
        }
        defer {
            if #available(macOS 26, *) { menu.delegate?.menuDidClose?(menu) }
        }
        try await waitForUI(populated, sourceLocation: sourceLocation)
        return try action(menu)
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
