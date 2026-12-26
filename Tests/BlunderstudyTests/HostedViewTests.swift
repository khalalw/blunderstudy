import AppKit
import Testing

extension NSView {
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
