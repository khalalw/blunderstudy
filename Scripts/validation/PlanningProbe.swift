// Linked only into the disposable TrainerCore by startup.py.
import Darwin
import Synchronization

public enum PlanningProbe {
    private static let totals = Mutex([String: Double]())
    public static func read() -> [String: Double] { totals.withLock { $0 } }

    static var ms: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }

    static func add(_ name: String, _ value: Double = 1) {
        totals.withLock { $0[name, default: 0] += value }
    }

    // Number builds in order, without recording player or game identifiers.
    static func built(since start: Double, games: Int) {
        let elapsed = ms - start
        totals.withLock {
            $0["builds", default: 0] += 1
            let index = Int($0["builds"]!)
            $0["build\(index)Games"] = Double(games)
            $0["build\(index)MS"] = elapsed
            $0["reportMS", default: 0] += elapsed
            if Task.isCancelled { $0["cancelledBuilds", default: 0] += 1 }
        }
    }
}
