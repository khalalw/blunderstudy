import Foundation
import Synchronization

/// A synchronous edit or quit can finish a checkpoint before its suspended
/// caller resumes. The worker must never wait for the main actor.
final class LibraryWrite: Sendable {
    private let group = DispatchGroup()
    private let failure = Mutex<Error?>(nil)

    init(on queue: DispatchQueue, _ operation: @escaping @Sendable () throws -> Void) {
        queue.async(group: group) { [self] in
            do { try operation() }
            catch { failure.withLock { $0 = error } }
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            group.notify(queue: .main) { continuation.resume() }
        }
    }

    func finish() throws {
        group.wait()
        if let error = failure.withLock({ $0 }) { throw error }
    }
}
