import Foundation

public enum LichessBoardError: Error, Equatable, Sendable {
    case unauthorized, rateLimited, rejected, unsupported, invalid, offline
}

/// Only a full snapshot identifies the players. The move list is always the
/// complete UCI prefix. A POST acknowledgement never creates a new position.
public struct LichessBoardUpdate: Equatable, Sendable {
    public let whiteID: String?
    public let blackID: String?
    public let moves: String
    public let status: String
    public let winner: String?
    public let wtime: Int
    public let btime: Int
    public let winc: Int
    public let binc: Int
    public let expirationMS: Int?

    public var validStatus: Bool {
        guard winner == nil || winner == "white" || winner == "black" else { return false }
        switch status {
        case "created", "started", "aborted", "draw", "stalemate", "insufficientMaterialClaim":
            return winner == nil
        case "mate", "resign", "cheat": return winner != nil
        case "timeout", "outoftime", "noStart", "unknownFinish": return true
        default: return false
        }
    }

    public init(whiteID: String? = nil, blackID: String? = nil, moves: String, status: String, winner: String? = nil,
                wtime: Int, btime: Int, winc: Int, binc: Int, expirationMS: Int? = nil) {
        self.whiteID = whiteID
        self.blackID = blackID
        self.moves = moves
        self.status = status
        self.winner = winner
        self.wtime = wtime
        self.btime = btime
        self.winc = winc
        self.binc = binc
        self.expirationMS = expirationMS
    }
}

#if os(macOS)
/// Human play only. This client uses the supplied token only at the
/// explicitly named lichess.org endpoints. No game export or engine calls.
public struct LichessBoardClient: Sendable {
    private let token: String
    private let testProtocol: URLProtocol.Type?
    // Retrying a saved login builds a new client. Keep any pending cooldown.
    private static let productionLimits = RateLimit()
    private let limits: RateLimit

    public init(token: String) {
        self.token = token
        testProtocol = nil
        limits = Self.productionLimits
    }

    init(token: String, testProtocol: URLProtocol.Type) {
        self.token = token
        self.testProtocol = testProtocol
        limits = RateLimit()
    }

    public func account() async throws -> String {
        let account: Player = try await json("account")
        guard let id = account.humanID else { throw LichessBoardError.unsupported }
        return id
    }

    public func playing() async throws -> [String] {
        let list = try await ongoing()
        guard list.count < 50 else { throw LichessBoardError.invalid }
        return list.filter(\.supported).map(\.gameId)
    }

    /// Do not mistake a filter change or a truncated list for a finished game.
    public func stillPlaying(_ id: String) async throws -> Bool {
        guard Self.validID(id) else { throw LichessBoardError.invalid }
        let list = try await ongoing()
        if list.contains(where: { $0.gameId == id }) { return true }
        guard list.count < 50 else { throw LichessBoardError.invalid }
        return false
    }

    private func ongoing() async throws -> [Preview] {
        struct List: Decodable { let nowPlaying: [Preview]; let nbMyTurn: Int }
        let list: List = try await json("account/playing?nb=50")
        let ids = list.nowPlaying.map(\.gameId)
        guard ids.count <= 50, (0...ids.count).contains(list.nbMyTurn),
              ids.allSatisfy(Self.validID), Set(ids).count == ids.count else { throw LichessBoardError.invalid }
        return list.nowPlaying
    }

    /// Lichess ends the seek stream on pairing *or* expiry. Only the event
    /// stream or an account check can identify a game. Cancellation closes the seek.
    public func seek(_ clock: LichessRapid, rated: Bool) async throws {
        let minutes = clock.baseSeconds.isMultiple(of: 60)
            ? String(clock.baseSeconds / 60) : String(Double(clock.baseSeconds) / 60)
        let form = "time=\(minutes)&increment=\(clock.increment)&rated=\(rated)&variant=standard"
        try await receive("board/seek", post: form, streaming: true) { bytes in
            for try await byte in bytes {
                try Task.checkCancellation()
                guard byte == 10 || byte == 13 else { throw LichessBoardError.invalid }
            }
        }
    }

    public func starts(onConnected: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        struct Start: Decodable { let game: Preview }
        return stream("stream/event", connected: onConnected) { line, _ in
            let event: Event = try Self.decode(line)
            guard event.type == "gameStart" else { return nil }
            let start: Start = try Self.decode(line)
            guard Self.validID(start.game.gameId) else { throw LichessBoardError.invalid }
            return start.game.supported ? start.game.gameId : nil
        }
    }

    public func game(_ id: String) -> AsyncThrowingStream<LichessBoardUpdate, Error> {
        guard Self.validID(id) else { return AsyncThrowingStream { $0.finish(throwing: LichessBoardError.invalid) } }
        return stream("board/game/stream/\(id)", needsSnapshot: true) { line, first in
            let event: Event = try Self.decode(line)
            if first {
                guard event.type == "gameFull" else { throw LichessBoardError.invalid }
                let full: Full = try Self.decode(line)
                guard full.id == id else { throw LichessBoardError.invalid }
                guard full.variant.key == "standard", full.initialFen == "startpos",
                      Self.allowedSpeed(full.speed), full.daysPerTurn == nil,
                      let white = full.white.humanID, let black = full.black.humanID, white != black
                else { throw LichessBoardError.unsupported }
                return try full.state.update(white: white, black: black)
            }
            if event.type == "chatLine" || event.type == "opponentGone" { return nil }
            let state: State = try Self.decode(line)
            return try state.update()
        }
    }

    public func move(_ uci: String, game id: String) async throws {
        guard Self.validUCI(uci) else { throw LichessBoardError.invalid }
        try await command("move/\(uci)", game: id)
    }

    public func resign(_ id: String) async throws { try await command("resign", game: id) }
    public func abort(_ id: String) async throws { try await command("abort", game: id) }

    private func command(_ action: String, game id: String) async throws {
        struct Reply: Decodable { let ok: Bool }
        guard Self.validID(id) else { throw LichessBoardError.invalid }
        let reply: Reply = try await json("board/game/\(id)/\(action)", post: "")
        guard reply.ok else { throw LichessBoardError.rejected }
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 8 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func validUCI(_ value: String) -> Bool {
        value.wholeMatch(of: /[a-h][1-8][a-h][1-8][qrbn]?/) != nil && value.prefix(2) != value.dropFirst(2).prefix(2)
    }

    private static func allowedSpeed(_ speed: String) -> Bool { speed == "rapid" || speed == "classical" }

    private struct Event: Decodable { let type: String }
    private struct Variant: Decodable { let key: String }
    private struct Player: Decodable {
        let id, title: String?
        let ai, aiLevel: Int?

        var humanID: String? {
            guard let id, LichessSync.username(id) == id, title != "BOT", ai == nil, aiLevel == nil else { return nil }
            return id
        }
    }

    private struct Preview: Decodable {
        struct Compatibility: Decodable { let board: Bool? }
        struct Status: Decodable { let name: String }
        let gameId, speed: String
        let variant: Variant
        let opponent: Player
        let status: Status?
        let compat: Compatibility?

        var supported: Bool {
            variant.key == "standard" && allowedSpeed(speed) && opponent.humanID != nil && compat?.board != false &&
                (status == nil || status?.name == "started" || status?.name == "created")
        }
    }

    private struct Full: Decodable {
        let id, speed, initialFen: String
        let variant: Variant
        let white, black: Player
        let daysPerTurn: Int?
        let state: State
    }

    private struct State: Decodable {
        struct Expiration: Decodable { let millisToMove, idleMillis: Int }
        let type, moves, status: String
        let winner: String?
        let wtime, btime, winc, binc: Int
        let expiration: Expiration?

        func update(white: String? = nil, black: String? = nil) throws -> LichessBoardUpdate {
            let millis = 0...Int(Int32.max)
            guard type == "gameState", [wtime, btime, winc, binc].allSatisfy(millis.contains),
                  moves.utf8.count <= 2048 * 6, moves.split(separator: " ").allSatisfy({ validUCI(String($0)) })
            else { throw LichessBoardError.invalid }
            var remaining: Int?
            if let expiration {
                guard millis.contains(expiration.millisToMove), millis.contains(expiration.idleMillis)
                else { throw LichessBoardError.invalid }
                remaining = max(0, expiration.millisToMove - expiration.idleMillis)
            }
            let frame = LichessBoardUpdate(whiteID: white, blackID: black, moves: moves, status: status, winner: winner,
                                           wtime: wtime, btime: btime, winc: winc, binc: binc, expirationMS: remaining)
            guard frame.validStatus else { throw LichessBoardError.invalid }
            return frame
        }
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw LichessBoardError.invalid }
        return value
    }

    private func json<T: Decodable>(_ path: String, post: String? = nil) async throws -> T {
        try await receive(path, post: post) { bytes in
            var data = Data()
            for try await byte in bytes {
                guard data.count < 256 * 1024 else { throw LichessBoardError.invalid }
                data.append(byte)
            }
            return try Self.decode(data)
        }
    }

    /// Frame bytes before decoding, so an unfinished or oversized record
    /// cannot become a committed update on a broken connection.
    private func stream<Value: Sendable>(_ path: String, needsSnapshot: Bool = false,
                                        connected: @escaping @Sendable () -> Void = {},
                                        parse: @escaping @Sendable (Data, Bool) throws -> Value?)
        -> AsyncThrowingStream<Value, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(32)) { continuation in
            let task = Task {
                do {
                    try await receive(path, streaming: true) { bytes in
                        connected()
                        var line = Data()
                        var first = true
                        for try await byte in bytes {
                            try Task.checkCancellation()
                            if byte != 10 {
                                guard line.count < 64 * 1024 else { throw LichessBoardError.invalid }
                                line.append(byte)
                                continue
                            }
                            if line.last == 13 { line.removeLast() }
                            guard !line.isEmpty else { continue }
                            if let value = try parse(line, first) {
                                guard case .enqueued = continuation.yield(value) else { throw LichessBoardError.offline }
                            }
                            first = false
                            line.removeAll(keepingCapacity: true)
                        }
                        guard line.isEmpty, !needsSnapshot || !first else { throw LichessBoardError.offline }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private actor RateLimit {
        private var until = ContinuousClock.now
        func check() throws {
            if until > .now { throw LichessBoardError.rateLimited }
        }
        func wait(_ retry: String?) {
            let seconds = ChessSync.retrySeconds(retry ?? "60", now: .now)
            until = max(until, .now + .seconds(min(seconds, 86400)))
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Each operation owns its session. Cancelling a hanging seek must close
    /// that request immediately without disconnecting the separate event stream.
    private func receive<T>(_ path: String, post: String? = nil, streaming: Bool = false,
                            consume: (URLSession.AsyncBytes) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        try await limits.check()
        guard (1...4096).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw LichessBoardError.unauthorized }
        guard let url = URL(string: "https://lichess.org/api/\(path)") else { throw LichessBoardError.invalid }
        var request = URLRequest(url: url, timeoutInterval: streaming ? 30 : 12)
        let mime = streaming ? "application/x-ndjson" : "application/json"
        request.setValue(mime, forHTTPHeaderField: "Accept")
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(post.utf8)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        if let testProtocol { config.protocolClasses = [testProtocol] }
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: request)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.url == url else { throw LichessBoardError.invalid }
                switch http.statusCode {
                case 200: break
                case 401: throw LichessBoardError.unauthorized
                // A forbidden action alone does not invalidate the saved login.
                case 403: throw LichessBoardError.unsupported
                case 429:
                    await limits.wait(http.value(forHTTPHeaderField: "Retry-After"))
                    throw LichessBoardError.rateLimited
                case 400, 404: throw post == nil ? LichessBoardError.unsupported : .rejected
                case 500...599: throw LichessBoardError.offline
                default: throw LichessBoardError.invalid
                }
                guard http.mimeType == mime else { throw LichessBoardError.invalid }
                let result = try await consume(bytes)
                try Task.checkCancellation()
                return result
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw (error as? LichessBoardError) ?? .offline
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }
}
#endif
