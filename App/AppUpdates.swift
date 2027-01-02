import Foundation
import Observation
import TrainerCore

struct AppVersion: Comparable {
    let tag: String
    private let numbers: [Int]
    var label: String { numbers.map(String.init).joined(separator: ".") }

    init?(_ tag: String) {
        guard tag.wholeMatch(of: #/v?[0-9]+\.[0-9]+\.[0-9]+/#) != nil else { return nil }
        let numbers = tag.dropFirst(tag.hasPrefix("v") ? 1 : 0).split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        self.tag = tag
        self.numbers = numbers
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.numbers == rhs.numbers }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }

    // Only the validated tag can vary. Never follow an API-supplied link or asset.
    var page: URL { URL(string: "https://github.com/khalalw/blunderstudy/releases/tag/\(tag)")! }
}

private final class ReleaseSession: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request, delegate: ReleaseSession())
    }
}

@MainActor @Observable
final class AppUpdates {
    typealias Fetch = @MainActor (URLRequest) async throws -> (Data, URLResponse)
    private struct Release: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
    }

    let isPublic: Bool
    let current: AppVersion?
    private let defaults: UserDefaults
    private let fetch: Fetch
    enum Result: Equatable {
        case upToDate, newer(AppVersion), failed
    }

    var manualRequest: UUID? {
        didSet { manualResult = nil }
    }
    var manualResult: Result?
    @ObservationIgnored private var waiters: [CheckedContinuation<Result, Never>] = []
    private(set) var choice: Bool?
    private(set) var checking = false
    private(set) var latest: AppVersion?
    private var skipped: String?
    private var lastAttempt: Date?
    private enum Installation { case idle, onQuit, dismissed }
    private var installation = Installation.idle

    init(defaults: UserDefaults = .standard, identifier: String? = Bundle.main.bundleIdentifier,
         version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         fetch: @escaping Fetch = ReleaseSession.fetch) {
        self.defaults = defaults
        isPublic = identifier == "io.github.khalalw.blunderstudy"
        current = version.flatMap(AppVersion.init)
        self.fetch = fetch
        choice = defaults.object(forKey: "updates.daily") as? Bool
        skipped = defaults.string(forKey: "updates.skipped")
        lastAttempt = defaults.object(forKey: "updates.attempt") as? Date
        latest = defaults.string(forKey: "updates.latest").flatMap(AppVersion.init)
    }

    var installer: (@MainActor () -> Void)?
    var showUpdate: (@MainActor () -> Void)? {
        guard isPublic, choice != nil, current != nil else { return nil }
        return installer
    }

    var automatic: Bool { isPublic && choice == true }
    var available: AppVersion? {
        guard let current, let latest, latest > current else { return nil }
        return latest
    }
    var notice: AppVersion? {
        guard installation == .idle, automatic, let available, available.label != skipped else { return nil }
        if manualResult == .newer(available) { return nil }
        return available
    }

    // Sparkle keeps the prepared update until quit, even if the player dismisses the banner.
    func shouldRelaunch(online: OnlinePlay, library: Library) -> Bool {
        let allowed = !online.locked && library.busy == nil && library.pending == nil
        installation = allowed ? .idle : .onQuit
        return allowed
    }

    func showsInstallOnQuit(online: OnlinePlay) -> Bool {
        installation == .onQuit && !online.locked
    }

    func dismissInstallOnQuit() {
        installation = .dismissed
    }

    func choose(_ enabled: Bool) {
        if isPublic { manualRequest = nil }
        choice = enabled
        defaults.set(enabled, forKey: "updates.daily")
    }

    func skip(_ version: AppVersion) {
        installation = .idle
        skipped = version.label
        defaults.set(skipped, forKey: "updates.skipped")
    }

    private func remaining(at now: Date, manual: Bool = false) -> TimeInterval {
        guard let lastAttempt else { return 0 }
        return max(0, (manual ? 60 : 86_400) - now.timeIntervalSince(lastAttempt))
    }

    // The most recent attempt can fail while Today still has a valid release to show.
    private var lastResult: Result {
        guard defaults.bool(forKey: "updates.succeeded"), latest != nil else { return .failed }
        return available.map(Result.newer) ?? .upToDate
    }

    func monitor(online: OnlinePlay) async {
        while current != nil && automatic && !online.locked && !Task.isCancelled {
            await check(manual: false, locked: online.locked)
            do { try await Task.sleep(for: .seconds(max(1, remaining(at: .now)))) } catch { return }
        }
    }

    @discardableResult
    func check(manual: Bool, locked: Bool, now: Date = .now) async -> Result {
        guard !locked, !Task.isCancelled, choice != nil, manual || automatic, current != nil else { return .failed }
        if checking {
            return await withCheckedContinuation { waiters.append($0) }
        }
        guard remaining(at: now, manual: manual) == 0 else { return lastResult }

        // Every request, including a manual one, starts a new automatic interval.
        lastAttempt = now
        defaults.set(false, forKey: "updates.succeeded")
        defaults.set(now, forKey: "updates.attempt")
        checking = true
        defer {
            checking = false
            for waiter in waiters { waiter.resume(returning: lastResult) }
            waiters.removeAll()
        }

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/khalalw/blunderstudy/releases/latest")!)
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await fetch(request), !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, let version = AppVersion(release.tag_name) else { return .failed }
        latest = version
        defaults.set(version.tag, forKey: "updates.latest")
        defaults.set(true, forKey: "updates.succeeded")
        return lastResult
    }
}
