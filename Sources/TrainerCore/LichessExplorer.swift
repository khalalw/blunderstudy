#if os(macOS)
import Foundation
import Synchronization

public enum ExplorerSource: String, CaseIterable, Sendable {
    case masters, lichess, player
}

public enum ExplorerError: Error, Equatable, Sendable {
    case unauthorized, denied, limited(Date), invalid, unavailable, missing, busy
}

/// Only fields that will be sent contribute to the cache key. In particular,
/// move order, clock values and the user’s choice in another tab stay local.
public struct ExplorerQuery: Hashable, Sendable {
    public static let speeds = ["ultraBullet", "bullet", "blitz", "rapid", "classical", "correspondence"]
    public static let ratings = [0, 1000, 1200, 1400, 1600, 1800, 2000, 2200, 2500]

    public let source: ExplorerSource
    fileprivate let fen: String
    private let filters: [URLQueryItem]

    public init(position: Position, source: ExplorerSource, since: Int? = nil, speed: String? = nil,
                rating: Int? = nil, player: String? = nil, color: BoardPerspective = .white,
                mode: String? = nil) throws {
        self.source = source
        fen = position.practiceKey + " 0 1"
        var items = [URLQueryItem]()
        if let since {
            guard (1952...3000).contains(since) else { throw ExplorerError.invalid }
            items.append(URLQueryItem(name: "since", value: String(since)))
        }
        if source != .masters, let speed {
            guard Self.speeds.contains(speed) else { throw ExplorerError.invalid }
            items.append(URLQueryItem(name: "speeds", value: speed))
        }
        if source == .lichess, let rating {
            guard Self.ratings.contains(rating) else { throw ExplorerError.invalid }
            items.append(URLQueryItem(name: "ratings", value: String(rating)))
        }
        if source == .player {
            guard let name = player.flatMap(LichessSync.username) else { throw ExplorerError.invalid }
            items.append(URLQueryItem(name: "player", value: name))
            items.append(URLQueryItem(name: "color", value: color.rawValue))
            if let mode {
                guard mode == "rated" || mode == "casual" else { throw ExplorerError.invalid }
                items.append(URLQueryItem(name: "modes", value: mode))
            }
        }
        filters = items
    }

    fileprivate var mime: String { source == .player ? "application/x-ndjson" : "application/json" }

    func request(token: String) throws -> URLRequest {
        guard (1...4096).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw ExplorerError.unauthorized }
        var endpoint = URLComponents(string: "https://explorer.lichess.org/\(source.rawValue)")!
        var items = [URLQueryItem(name: "fen", value: fen)] + filters
        if source != .player { items.append(URLQueryItem(name: "topGames", value: "0")) }
        if source != .masters { items.append(URLQueryItem(name: "recentGames", value: "0")) }
        endpoint.queryItems = items
        guard let url = endpoint.url else { throw ExplorerError.invalid }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(mime, forHTTPHeaderField: "Accept")
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}

public struct ExplorerResult: Sendable {
    public let white, draws, black: Int
    public let branches: [ReferenceBranch]
    public let queuePosition: Int?
    public var total: Int { white + draws + black }

    // Ignore ratings, player identities, opening names and embedded games.
    private struct Snapshot: Decodable {
        struct Row: Decodable {
            let uci, san: String
            let white, draws, black: Int
        }
        let white, draws, black: Int
        let moves: [Row]
        let queuePosition: Int?
    }

    static func decode(_ data: Data, at position: Position) throws -> Self {
        let counts = 0...(Int.max / 3)
        guard let result = try? JSONDecoder().decode(Snapshot.self, from: data),
              counts.contains(result.white), counts.contains(result.draws), counts.contains(result.black),
              (0...Int(Int32.max)).contains(result.queuePosition ?? 0), result.moves.count <= 256 else { throw ExplorerError.invalid }

        // Only the most frequent moves may be returned. Each reported outcome
        // must fit within the corresponding total for the whole position.
        var white = result.white, draws = result.draws, black = result.black
        var seen = Set<Move>()
        var branches = [ReferenceBranch]()
        for row in result.moves {
            try Task.checkCancellation()
            guard (0...white).contains(row.white), (0...draws).contains(row.draws), (0...black).contains(row.black),
                  row.white + row.draws + row.black > 0,
                  let move = position.parse(row.san), position.san(move) == row.san,
                  move.uci == row.uci || (row.san.hasPrefix("O-O") && castles[row.uci] == move.uci),
                  seen.insert(move).inserted else { throw ExplorerError.invalid }
            white -= row.white
            draws -= row.draws
            black -= row.black
            branches.append(ReferenceBranch(move: move, white: row.white, draws: row.draws, black: row.black))
        }
        return Self(white: result.white, draws: result.draws, black: result.black,
                    branches: branches, queuePosition: result.queuePosition)
    }

    // Explorer may encode castling with the rook square. Local moves always
    // use the king’s destination. Only accept the alias for a legal castle.
    private static let castles = ["e1h1": "e1g1", "e1a1": "e1c1", "e8h8": "e8g8", "e8a8": "e8c8"]
}

public actor LichessExplorer {
    /// Keep the limit across tab changes, cancellation and sign-in changes.
    final class Limit: Sendable {
        private let state = Mutex((active: false, until: Date.distantPast))

        func start(now: Date) throws {
            try state.withLock {
                if $0.until > now { throw ExplorerError.limited($0.until) }
                guard !$0.active else { throw ExplorerError.unavailable }
                $0.active = true
            }
        }

        func finish() { state.withLock { $0.active = false } }

        func wait(_ retry: String?, now: Date) -> Date {
            let deadline = now.addingTimeInterval(ChessSync.retrySeconds(retry ?? "60", now: now))
            state.withLock { $0.until = deadline }
            return deadline
        }
    }

    private static let sharedLimit = Limit()
    private let limit: Limit
    private let testProtocol: URLProtocol.Type?
    private let now: @Sendable () -> Date

    public init() {
        limit = Self.sharedLimit
        testProtocol = nil
        now = { .now }
    }

    init(testProtocol: URLProtocol.Type, limit: Limit = Limit(), now: @escaping @Sendable () -> Date = { .now }) {
        self.testProtocol = testProtocol
        self.limit = limit
        self.now = now
    }

    public func lookup(_ query: ExplorerQuery, token: String,
                       update: @escaping @Sendable (ExplorerResult) async -> Void = { _ in }) async throws -> ExplorerResult {
        try Task.checkCancellation()
        let request = try query.request(token: token)
        try limit.start(now: now())
        defer { limit.finish() }
        let session = gameDataSession(testProtocol: testProtocol)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.url == request.url else { throw ExplorerError.invalid }
                // An observed rate limit still applies if the caller changed position.
                if http.statusCode == 429 {
                    throw ExplorerError.limited(limit.wait(http.value(forHTTPHeaderField: "Retry-After"), now: now()))
                }
                try Task.checkCancellation()
                switch http.statusCode {
                case 200: break
                case 401: throw ExplorerError.unauthorized
                case 403: throw ExplorerError.denied
                case 404: throw query.source == .player ? ExplorerError.missing : .unavailable
                case 500...599: throw ExplorerError.unavailable
                default: throw ExplorerError.invalid
                }
                guard http.mimeType == query.mime else { throw ExplorerError.invalid }
                let position = try Position(fen: query.fen)
                let streaming = query.source == .player
                var data = Data()
                var latest: ExplorerResult?
                var size = 0
                for try await byte in bytes {
                    try Task.checkCancellation()
                    size += 1
                    guard size <= 2 * 1024 * 1024 else { throw ExplorerError.invalid }
                    if streaming && byte == 10 {
                        if data.last == 13 { data.removeLast() }
                        guard !data.isEmpty else { continue } // keepalive
                        let snapshot = try ExplorerResult.decode(data, at: position)
                        latest = snapshot
                        await update(snapshot)
                        data.removeAll(keepingCapacity: true)
                    } else {
                        guard data.count < 256 * 1024 else { throw ExplorerError.invalid }
                        data.append(byte)
                    }
                }
                try Task.checkCancellation()
                if !streaming { return try ExplorerResult.decode(data, at: position) }
                guard data.isEmpty, let latest else { throw ExplorerError.invalid }
                return latest
            } catch let error as ExplorerError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw ExplorerError.unavailable
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }
}
#endif
