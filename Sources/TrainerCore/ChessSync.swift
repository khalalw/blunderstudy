import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One public contact for provider requests, independent of the player's account or device.
package let blunderstudyUserAgent = "Blunderstudy (macOS; +https://github.com/khalalw/blunderstudy)"

public struct SyncState: Codable, Sendable {
    public internal(set) var username: String?
    public internal(set) var paused = false
    public internal(set) var connected = false
    public internal(set) var allHistory = false
    public internal(set) var lastSuccess: Date?
    public internal(set) var nextCheck: Date?
    public internal(set) var failure: SyncFailure?
    public internal(set) var generation = UUID()
    fileprivate var authorizedUsername: String?
    public var authorized: Bool {
        guard connected, let username, ChessSync.username(username) == username else { return false }
        return authorizedUsername == username
    }
    public var canEditUsername: Bool { !connected && since == nil }
    public var offlineOnly: Bool { username != nil && canEditUsername }

    mutating func connect(_ name: String, at now: Date) {
        username = name
        authorizedUsername = name
        connected = true
        paused = false
        generation = UUID()
        if since == nil { since = now.addingTimeInterval(-90 * 86400) }
    }

    mutating func setPaused(_ paused: Bool, disconnect: Bool) {
        generation = UUID()
        self.paused = paused || disconnect
        if disconnect {
            connected = false
            authorizedUsername = nil
        }
    }

    // Only populated for the original single-account snapshot.
    var lichess: LichessState?
    // A single-game export can be throttled before a history account exists.
    var lichessExportRetry: Date?
    var since: Date?
    var deleted = Set<String>()
    var validators = [String: Validator]()
    var retries = 0

    struct Validator: Codable, Sendable {
        let etag: String?
        let modified: String?
    }
}

public enum SyncFailure: String, Codable, LocalizedError, Sendable {
    case offline, limited, denied, missing, server, invalid, conflict, storage, permission
    public var errorDescription: String? {
        switch self {
        case .offline: "Offline. Your saved games remain available."
        case .limited: "The provider requested a delay. Refresh will resume automatically."
        case .denied: "Access denied. Automatic checks have stopped."
        case .missing: "Account or archive not found. Check the username."
        case .server: "The service is unavailable. Refresh will retry."
        case .invalid: "Unexpected game data. This batch was left unchanged."
        case .conflict: "Conflicting game records. Check the existing game and side before retrying."
        case .storage: "Could not save the archive. Check the library and retry."
        case .permission: "Automatic sync isn’t enabled for this account."
        }
    }
}

struct ArchiveResponse: Sendable {
    var data = Data()
    var status = 200
    var etag: String?
    var modified: String?
    var retryAfter: String?
    var maxAge: TimeInterval = 0
}

typealias ArchiveFetch = @Sendable (URLRequest) async throws -> ArchiveResponse

/// Chess.com sync only uses the completed-game archives.
public enum ChessSync {
    public static func username(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (1...64).contains(name.utf8.count),
              name.utf8.allSatisfy({ "abcdefghijklmnopqrstuvwxyz0123456789_-".utf8.contains($0) }) else { return nil }
        return name
    }

    static func base(_ name: String) -> String { "https://api.chess.com/pub/player/\(name)/games/" }

    static func month(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d/%02d", parts.year!, parts.month!)
    }

    static func months(_ bytes: Data, name: String, since: Date?) throws -> [String] {
        struct Index: Decodable { let archives: [String] }
        guard bytes.count <= 256 * 1024, let index = try? JSONDecoder().decode(Index.self, from: bytes),
              index.archives.count <= 1200 else { throw SyncFailure.invalid }
        let root = base(name)
        let first = since.map(month) ?? ""
        var result = Set<String>()
        for value in index.archives {
            let suffix = String(value.suffix(7))
            guard value == root + suffix, suffix.range(of: #"^[0-9]{4}/(0[1-9]|1[0-2])$"#,
                                                        options: .regularExpression) != nil else { throw SyncFailure.invalid }
            if suffix >= first { result.insert(suffix) }
        }
        return result.sorted(by: >)
    }

    static func retrySeconds(_ value: String?, now: Date) -> Double {
        guard let value else { return 3600 }
        if let seconds = Int(value) { return max(60, Double(seconds)) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return max(60, format.date(from: value)?.timeIntervalSince(now) ?? 3600)
    }

    static func parse(_ data: Data, name: String, since: Date?, month: String) async throws -> [LibraryGame] {
        let report = try ChessArchive.parse(data, standardOnly: true)
        guard report.errors.isEmpty else { throw SyncFailure.invalid }
        var items = [LibraryGame]()
        for game in report.games {
            try Task.checkCancellation()
            guard let metadata = game.archive, self.month(metadata.finish) == month else { throw SyncFailure.invalid }
            let white = metadata.white.username.lowercased() == name
            guard white != (metadata.black.username.lowercased() == name) else { throw SyncFailure.invalid }
            if let since, metadata.finish < since { continue }
            items.append(LibraryGame(game: game, side: white ? .white : .black, imported: .now))
        }
        return items
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

#if os(macOS)
private func requestArchive(_ request: URLRequest, state: SyncState) async throws -> ArchiveResponse {
    guard state.authorized, !state.paused, let name = state.username,
          let address = request.url?.absoluteString, address.hasPrefix(ChessSync.base(name)) else {
        throw SyncFailure.permission
    }
    let endpoint = String(address.dropFirst(ChessSync.base(name).count))
    guard endpoint == "archives" || endpoint.range(of: #"^[0-9]{4}/(0[1-9]|1[0-2])$"#,
                                                      options: .regularExpression) != nil else {
        throw SyncFailure.invalid
    }
    return try await fetchCompletedGames(request)
}

/// Each history or explorer request owns a disposable, non-redirecting session.
func gameDataSession(testProtocol: URLProtocol.Type? = nil) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    if let testProtocol { config.protocolClasses = [testProtocol] }
    return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
}

func fetchCompletedGames(_ request: URLRequest) async throws -> ArchiveResponse {
    let session = gameDataSession()
    defer { session.invalidateAndCancel() }
    let (stream, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw SyncFailure.invalid }
    var bytes = Data()
    if http.statusCode == 200 {
        let lichess = request.url?.host == "lichess.org"
        let singleGame = lichess && request.url?.path.hasPrefix("/game/export/") == true
        if lichess, http.mimeType != (singleGame ? "application/json" : "application/x-ndjson") {
            throw SyncFailure.invalid
        }
        let limit = singleGame ? 1024 * 1024 : 16 * 1024 * 1024
        for try await byte in stream {
            if bytes.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard bytes.count < limit else { throw SyncFailure.invalid }
            bytes.append(byte)
        }
    }
    let age = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased().split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("max-age=") }
    return ArchiveResponse(data: bytes, status: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"),
                           modified: http.value(forHTTPHeaderField: "Last-Modified"),
                           retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                           maxAge: age.flatMap { Double($0.dropFirst(8)) } ?? 0)
}
#endif

private typealias ChessArchiveFetch = @Sendable (URLRequest, SyncState) async throws -> ArchiveResponse

extension Library {
    /// The original single-account controls edit only the first profile.
    @discardableResult
    public func saveLocalUsername(_ input: String?) -> Bool {
        guard ready, !temporary, syncState.canEditUsername else { return false }
        let name = input.flatMap(ChessSync.username)
        guard input == nil || name != nil, !chessAccounts.dropFirst().contains(where: { $0.username == name })
        else { return false }
        var next = accounts
        next.primary.username = name
        return save(practice, state: next)
    }

    public func connectSync(_ input: String, authorizationConfirmed: Bool, now: Date = .now) {
        guard authorizationConfirmed, ready, !temporary, let name = ChessSync.username(input),
              !syncState.connected, syncState.canEditUsername || syncState.username == name,
              !chessAccounts.dropFirst().contains(where: { $0.username == name }) else { return }
        var next = accounts
        next.primary.connect(name, at: now)
        _ = save(practice, state: next)
    }

    public func setSyncPaused(_ paused: Bool, disconnect: Bool = false) {
        guard let name = syncState.username else { return }
        setAccountPaused(paused, username: name, lichess: false, disconnect: disconnect)
    }

    #if os(macOS)
    public func refreshSync(manual: Bool = false, allHistory: Bool = false, username: String? = nil) async {
        await refreshChess(manual: manual, allHistory: allHistory, username: username, now: nil,
                           spacing: .seconds(1), fetch: requestArchive)
    }
    #endif

    func refresh(manual: Bool = false, allHistory: Bool = false, username: String? = nil, now fixedTime: Date? = nil,
                 spacing: Duration = .seconds(1), fetch: ArchiveFetch) async {
        await refreshChess(manual: manual, allHistory: allHistory, username: username, now: fixedTime,
                           spacing: spacing) { request, _ in try await fetch(request) }
    }

    private func refreshChess(manual: Bool, allHistory: Bool, username: String?, now fixed: Date?,
                              spacing: Duration, fetch: ChessArchiveFetch) async {
        guard ready, !temporary, busy == nil, pending == nil, syncProgress == nil else { return }
        defer { syncProgress = nil }
        for account in chessAccounts {
            let now = fixed ?? Date.now
            guard !Task.isCancelled, (chessRetryAfter ?? .distantPast) <= now else { return }
            guard account.authorized, !account.paused, let name = account.username,
                  username == nil || name == username.flatMap(ChessSync.username),
                  shouldRefresh(manual: manual, failure: account.failure, next: account.nextCheck, now: now)
            else { continue }
            if syncProgress != nil {
                do { try await Task.sleep(for: spacing) } catch { return }
            }
            syncProgress = "Checking completed games…"
            await ChessSync.refresh(self, account: account, allHistory: allHistory, now: fixed,
                                    spacing: spacing, fetch: fetch)
        }
    }
}

extension ChessSync {
    @MainActor
    fileprivate static func refresh(_ library: Library, account start: SyncState, allHistory: Bool,
                                    now fixedTime: Date?, spacing: Duration, fetch: ChessArchiveFetch) async {
        // Tests freeze the wall clock. Real delays start when the response arrives.
        var now: Date { fixedTime ?? Date.now }
        guard let name = start.username, let cutoff = start.since else { return }
        @discardableResult
        func current() throws -> Int {
            try Task.checkCancellation()
            guard library.busy == nil, library.pending == nil,
                  let index = library.chessAccounts.firstIndex(where: {
                    $0.username == name && $0.generation == start.generation && $0.authorized && !$0.paused
                  }) else { throw CancellationError() }
            return index
        }
        var delay: TimeInterval = 12 * 3600
        var retry: TimeInterval = 3600
        func get(_ path: String, validator: SyncState.Validator? = nil) async throws -> ArchiveResponse {
            try current()
            guard let url = URL(string: ChessSync.base(name) + path) else { throw SyncFailure.invalid }
            var request = URLRequest(url: url, timeoutInterval: 45)
            request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(validator?.etag, forHTTPHeaderField: "If-None-Match")
            request.setValue(validator?.modified, forHTTPHeaderField: "If-Modified-Since")
            let reply = try await fetch(request, start)
            if reply.status == 429, (try? current()) == nil {
                try library.saveProviderDelay(reply, lichess: false, now: now)
                throw CancellationError()
            }
            try current()
            delay = max(delay, reply.maxAge)
            switch reply.status {
            case 200: return reply
            case 304 where validator?.etag != nil || validator?.modified != nil: return reply
            case 401, 403: throw SyncFailure.denied
            case 404, 410: throw SyncFailure.missing
            case 429:
                retry = ChessSync.retrySeconds(reply.retryAfter, now: now)
                throw SyncFailure.limited
            case 500...599: throw SyncFailure.server
            default: throw SyncFailure.invalid
            }
        }
        do {
            if allHistory && !start.allHistory {
                let index = try current()
                var state = library.accounts
                state.chess[index].allHistory = true
                // Revisit even the partial first month and do not reuse its 304.
                state.chess[index].validators.removeAll()
                guard library.save(library.practice, state: state) else { throw SyncFailure.storage }
            }
            let since = allHistory || start.allHistory ? nil : cutoff
            let index = try await get("archives")
            let months = try ChessSync.months(index.data, name: name, since: since)
            for (offset, month) in months.enumerated() {
                try await Task.sleep(for: spacing)
                let validator = library.chessAccounts[try current()].validators[month]
                library.syncProgress = "Checking month \(offset + 1) of \(months.count)…"
                let reply = try await get(month, validator: validator)
                if reply.status == 304 { continue }
                let items = try await ChessSync.parse(reply.data, name: name, since: since, month: month)
                var state = library.accounts
                state.chess[try current()].validators[month] = .init(etag: reply.etag, modified: reply.modified)
                try library.merge(items, fromSync: true, analyze: true, state: state)
            }
            let position = try current()
            var state = library.accounts
            state.chess[position].failure = nil
            state.chess[position].retries = 0
            state.chess[position].lastSuccess = now
            state.chess[position].nextCheck = now.addingTimeInterval(delay)
            _ = library.save(library.practice, state: state)
        } catch is CancellationError { return }
        catch {
            guard let index = try? current() else { return }
            let failure = error as? SyncFailure ?? (error is URLError ? .offline : .invalid)
            var state = library.accounts
            var account = state.chess[index]
            account.failure = failure
            account.retries = min(8, account.retries + 1)
            if failure == .offline || failure == .server {
                retry = min(3600, 30 * pow(2, Double(account.retries))) + Double.random(in: 0...15)
            }
            account.nextCheck = [.limited, .offline, .server].contains(failure) ? now.addingTimeInterval(retry) : nil
            state.chess[index] = account
            _ = library.save(library.practice, state: state)
        }
    }
}
