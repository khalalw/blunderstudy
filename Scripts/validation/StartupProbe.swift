// Linked only into the temporary Release app by startup.py.
import AppKit
import SwiftUI
import TrainerCore

@main @MainActor
enum StartupProbe {
    private static let environment = ProcessInfo.processInfo.environment
    private static let start = UInt64(environment["PROBE_START"] ?? "") ?? 0
    private static var ms: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6 }
    private static var times: [String: Double] = [:]
    private static var last: Double?
    private static var empty = false
    private static var monitor = DispatchSource.makeTimerSource(queue: .main)

    static func main() {
        guard start > 0, let home = environment["CFFIXED_USER_HOME"], home == environment["HOME"],
              URL(fileURLWithPath: home).lastPathComponent.hasPrefix("startup-home-"),
              Bundle.main.bundleIdentifier?.hasPrefix("local.startup-probe.") == true,
              AppPaths.support.path == home + "/Library/Application Support/Blunderstudy",
              AppPaths.caches.path == home + "/Library/Caches/Blunderstudy" else { exit(2) }
        mark("entry")
        monitor.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        monitor.setEventHandler { sample() }
        monitor.resume()
        BlunderstudyApp.main()
    }

    static func mark(_ name: String) {
        if times[name] == nil { times[name] = ms }
    }

    static func count(_ name: String) {
        times[name, default: 0] += 1
        if name == "plans" { times["plan"] = nil }
    }

    static func opened(_ library: Library) {
        guard library.ready, !library.temporary, library.problem == nil,
              library.chessAccounts.isEmpty, library.lichessAccounts.isEmpty else { exit(3) }
        empty = library.games.isEmpty
        times["games"] = Double(library.games.count)
        mark("opened")
    }

    static func badge(_ count: Int) {
        times["reviews"] = Double(count)
        mark("badge")
    }

    static func preview() {
        mark("firstPlan")
        times["plan"] = ms
    }

    // Dispatch latency is a proxy for stalls, including any scheduling delay.
    // Count only gaps after visibility. The app may spend longer entering its run loop.
    private static func sample() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        let now = ms
        if let last {
            recordGap(now - last - 5, at: now)
        } else {
            mark("visible")
            window.orderBack(nil)
        }
        last = now
        if times["appeared"] != nil && times["board"] == nil {
            window.displayIfNeeded()
            CATransaction.flush()
            mark("board")
        }
        let early = environment["PROBE_EARLY"] != nil
        let ready = times["badge"] != nil && times["plan"] != nil && (empty || times["habit"] != nil)
        if times["key"] == nil, times["board"] != nil, early || ready {
            window.displayIfNeeded()
            CATransaction.flush()
            mark(early ? "early" : "today")
            recordGap(ms - now - 5, at: ms)
            resources(prefix: "")
            times["maxGap"] = times["throughGap"] ?? 0
            var heap = malloc_statistics_t()
            malloc_zone_statistics(nil, &heap)
            times["heap"] = Double(heap.size_in_use)
            if let path = environment["PROBE_CAPTURE"] { inspect(window, path) }
            if environment["PROBE_IDLE"] != nil {
                monitor.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    mark("idleStart")
                    resources(prefix: "settled.")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 125) {
                        mark("idleEnd")
                        resources(prefix: "idle.")
                        finish()
                    }
                }
                return
            }
            if environment["PROBE_PRACTICE"] == nil { finish() }
            // Send only to this synthetic window, even when another app is active.
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            mark("key")
            if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
        }
    }

    private static func resources(prefix: String) {
        times[prefix + "mainCPU"] = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
        times[prefix + "cpu"] = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        times[prefix + "peakRSS"] = Double(usage.ru_maxrss)
    }

    private static func recordGap(_ gap: Double, at now: Double) {
        if gap > times["throughGap", default: 0] {
            times["throughGap"] = gap
            times["gapEnd"] = now
        }
    }

    static func practice() {
        guard times["key"] != nil else { return }
        DispatchQueue.main.async {
            NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.displayIfNeeded()
            CATransaction.flush()
            mark("practice")
            if let last { recordGap(ms - last - 5, at: ms) }
            resources(prefix: "practice.")
            finish()
        }
    }

    private static func finish() -> Never {
        monitor.cancel()
        times.merge(PlanningProbe.read()) { _, measured in measured }
        times["recommendationOnlyMS"] = (times["recommendationsMS"] ?? 0) - (times["reportMS"] ?? 0)
        FileHandle.standardOutput.write(try! JSONEncoder().encode(times))
        exit(0)
    }

    private static func inspect(_ window: NSWindow, _ path: String) {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(4) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
