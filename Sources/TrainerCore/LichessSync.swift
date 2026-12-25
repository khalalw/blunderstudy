import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LichessState: Codable, Sendable {
    public let username: String
    let cutoff: Int64?
    public var offlineOnly: Bool { !connected && cutoff == nil }
    public internal(set) var connected = true
    public internal(set) var paused = false
    public internal(set) var allHistory = false
    public internal(set) var generation = UUID()
    public internal(set) var failure: SyncFailure?
    public internal(set) var lastSuccess: Date?
    public internal(set) var nextCheck: Date?
    var retries = 0
    var lastReconciliation: Date?
    var cursor: Window?

    static func disconnected(_ username: String, at now: Date) -> Self {
        let cutoff = Int64((now.timeIntervalSince1970 - 90 * 86400) * 1000)
        return Self(username: username, cutoff: cutoff, connected: false, paused: true)
    }

    struct Window: Codable, Sendable {
        let started: Date
        let since: Int64?
        var until: Int64
        let reconcile: Bool
    }

    func window(at now: Date, manual: Bool) -> Window {
        if let cursor { return cursor }
        // Export bounds use creation time. Recheck the overlap for late finishes,
        // and occasionally revisit the full selected range, including correspondence.
        let full = manual || lastSuccess == nil || now.timeIntervalSince(lastReconciliation ?? .distantPast) >= 30 * 86400
        var since = allHistory ? nil : cutoff
        if !full, let lastSuccess {
            since = max(since ?? 0, Int64((lastSuccess.timeIntervalSince1970 - 7 * 86400) * 1000))
        }
        return Window(started: now, since: since, until: Int64(now.timeIntervalSince1970 * 1000), reconcile: full)
    }
}

public enum LichessSync {
    public static func username(_ text: String) -> String? {
        guard let name = ChessSync.username(text), (2...30).contains(name.count),
              name.contains(where: \.isLetter) else { return nil }
        return name
    }

    static func request(for name: String, window: LichessState.Window, limit: Int) throws -> URLRequest {
        guard username(name) == name, (2...100).contains(limit),
              var url = URLComponents(string: "https://lichess.org/api/games/user/\(name)") else { throw SyncFailure.invalid }
        var items = [
            URLQueryItem(name: "ongoing", value: "false"), URLQueryItem(name: "finished", value: "true"),
            URLQueryItem(name: "pgnInJson", value: "true"), URLQueryItem(name: "clocks", value: "true"),
            URLQueryItem(name: "opening", value: "true"), URLQueryItem(name: "evals", value: "false"),
            URLQueryItem(name: "lastFen", value: "true"), URLQueryItem(name: "sort", value: "dateDesc"),
            URLQueryItem(name: "max", value: String(limit)), URLQueryItem(name: "until", value: String(window.until))
        ]
        if let since = window.since { items.append(URLQueryItem(name: "since", value: String(since))) }
        url.queryItems = items
        guard let endpoint = url.url else { throw SyncFailure.invalid }
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

extension Library {
    public func connectLichess(_ input: String, confirmed: Bool, now: Date = .now) {
        guard let name = LichessSync.username(input), lichessState == nil || lichessState?.username == name else { return }
        addLichessAccount(name, confirmed: confirmed, now: now)
    }

    public func setLichessPaused(_ paused: Bool, disconnect: Bool = false) {
        guard let name = lichessState?.username else { return }
        setAccountPaused(paused, username: name, lichess: true, disconnect: disconnect)
    }

    #if os(macOS)
    public func refreshLichess(manual: Bool = false, allHistory: Bool = false, username: String? = nil) async {
        await refreshLichess(manual: manual, allHistory: allHistory, username: username, fetch: fetchCompletedGames)
    }
    #endif

    func refreshLichess(manual: Bool = false, allHistory: Bool = false, username: String? = nil, now fixed: Date? = nil,
                        spacing: Duration = .seconds(1), limit: Int = 100, fetch: ArchiveFetch) async {
        guard ready, !temporary, busy == nil, pending == nil, lichessProgress == nil else { return }
        defer { lichessProgress = nil }
        for account in lichessAccounts {
            let now = fixed ?? Date.now
            guard !Task.isCancelled, (lichessRetryAfter ?? .distantPast) <= now else { return }
            guard account.connected, !account.paused, account.cutoff != nil,
                  username == nil || account.username == username.flatMap(LichessSync.username),
                  shouldRefresh(manual: manual, failure: account.failure, next: account.nextCheck, now: now)
            else { continue }
            if lichessProgress != nil {
                do { try await Task.sleep(for: spacing) } catch { return }
            }
            lichessProgress = "Checking completed games…"
            await LichessSync.refresh(self, account: account, manual: manual, allHistory: allHistory, now: fixed,
                                      spacing: spacing, limit: limit, fetch: fetch)
        }
    }
}

extension LichessSync {
    @MainActor
    static func refresh(_ library: Library, account start: LichessState, manual: Bool, allHistory: Bool, now fixed: Date?,
                        spacing: Duration, limit: Int, fetch: ArchiveFetch) async {
        var now: Date { fixed ?? .now }
        var account = start
        @discardableResult
        func current() throws -> Int {
            try Task.checkCancellation()
            guard library.busy == nil, library.pending == nil,
                  let index = library.lichessAccounts.firstIndex(where: {
                    $0.username == start.username && $0.generation == start.generation && $0.connected && !$0.paused
                  }) else { throw CancellationError() }
            return index
        }
        if allHistory && !account.allHistory {
            account.allHistory = true
            account.cursor = nil
        }
        var window = account.window(at: now, manual: manual)
        var retry: TimeInterval = 3600
        do {
            var pages = 0
            while true {
                try current()
                let request = try LichessSync.request(for: account.username, window: window, limit: limit)
                let reply = try await fetch(request)
                if reply.status == 429, (try? current()) == nil {
                    try library.saveProviderDelay(reply, lichess: true, now: now)
                    throw CancellationError()
                }
                try current()
                switch reply.status {
                case 200: break
                case 401, 403: throw SyncFailure.denied
                case 404, 410: throw SyncFailure.missing
                case 429:
                    retry = ChessSync.retrySeconds(reply.retryAfter, now: now)
                    throw SyncFailure.limited
                case 500...599: throw SyncFailure.server
                default: throw SyncFailure.invalid
                }
                let page = try await LichessSync.parse(reply.data, name: account.username, since: window.since,
                                                       until: window.until, now: now, limit: limit)
                let index = try current()
                // Copy the latest shared snapshot after each await. The other provider
                // and individual deletions may have committed while this request ran.
                var state = library.accounts
                var next = account
                next.failure = nil
                next.retries = 0
                if let until = page.nextUntil {
                    window.until = until
                    next.cursor = window
                    next.nextCheck = nil
                } else {
                    next.cursor = nil
                    next.lastSuccess = window.started
                    if window.reconcile { next.lastReconciliation = window.started }
                    next.nextCheck = max(now, window.started.addingTimeInterval(max(12 * 3600, reply.maxAge)))
                }
                state.lichess[index] = next
                try library.merge(page.items, fromSync: true, analyze: true, state: state)
                guard next.cursor != nil else { return }
                account = next
                pages += 1
                library.lichessProgress = "Checking older games · \(pages) batches saved…"
                try await Task.sleep(for: spacing)
            }
        } catch is CancellationError { return }
        catch {
            guard let index = try? current() else { return }
            let failure = error as? SyncFailure ?? (error is URLError ? .offline : .invalid)
            account.failure = failure
            account.retries = min(8, account.retries + 1)
            if failure == .offline || failure == .server {
                retry = min(3600, 30 * pow(2, Double(account.retries))) + Double.random(in: 0...15)
            }
            account.nextCheck = [.limited, .offline, .server].contains(failure) ? now.addingTimeInterval(retry) : nil
            var state = library.accounts
            state.lichess[index] = account
            _ = library.save(library.practice, state: state)
        }
    }
}

#if os(macOS)
extension Library {
    /// Share the history/export request slot and persisted provider cooldown.
    /// No explorer credentials or positions enter the sync snapshot.
    public func withExplorerRequest(_ operation: @MainActor () async throws -> Void) async throws {
        guard lichessProgress == nil else { throw ExplorerError.busy }
        if let until = lichessRetryAfter, until > .now { throw ExplorerError.limited(until) }
        lichessProgress = "Connecting to the opening explorer…"
        defer { lichessProgress = nil }
        do { try await operation() }
        catch ExplorerError.limited(let until) {
            // A stale request still counts, even if the user has changed boards.
            let deadline = max(until, .now.addingTimeInterval(60))
            var next = accounts
            next.lichessRetry = deadline
            _ = save(practice, state: next, providerDelayOnly: true)
            throw ExplorerError.limited(deadline)
        }
    }
}
#endif
