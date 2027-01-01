import Foundation
import Observation

/// The library owns the finished reports. Views own their in-flight work and
/// the snapshot currently on screen, including during a background save.
@MainActor @Observable
package final class InsightReportCache {
    package struct Context: Equatable {
        fileprivate let owner: ObjectIdentifier
        fileprivate let day: Date
        fileprivate let tables: Int
        fileprivate let generation: Int
    }

    private var generation = 0
    package var context: Context {
        Context(owner: ObjectIdentifier(self), day: Calendar.current.startOfDay(for: .now),
                tables: EndgameTables.shared.installationGeneration, generation: generation)
    }

    // Matching both generic types keeps reports that share a filter separate.
    private struct Entry<Key: Equatable, Output: Sendable> {
        let key: Key
        let value: Output
    }
    @ObservationIgnored private var entries: [Any] = []

    package func value<Key: Equatable, Output: Sendable>(for key: Key, as type: Output.Type) -> Output? {
        guard let index = entries.firstIndex(where: { ($0 as? Entry<Key, Output>)?.key == key }),
              let hit = entries.remove(at: index) as? Entry<Key, Output> else { return nil }
        entries.append(hit)
        return hit.value
    }

    package func insert<Key: Equatable, Output: Sendable>(_ value: Output, for key: Key) {
        guard !Task.isCancelled else { return }
        entries.removeAll { ($0 as? Entry<Key, Output>)?.key == key }
        entries.append(Entry(key: key, value: value))
        if entries.count > 8 { entries.removeFirst() }
    }

    func removeAll() { entries.removeAll() }

    /// Retire in-flight requests too. Ordinary saves use the library revision
    /// and leave the current same-filter refresh running.
    package func invalidate() {
        removeAll()
        generation += 1
    }
}
