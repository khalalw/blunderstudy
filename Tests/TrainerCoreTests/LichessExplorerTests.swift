#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import TrainerCore

/// Intercept all destinations, including malformed requests. Only synthetic
/// positions, aggregate counts and placeholder credentials are used here.
private final class ExplorerFixture: URLProtocol, @unchecked Sendable {
    static let stopped = Mutex(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var mode: String { String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7)) }

    override func startLoading() {
        guard let url = request.url, url.host == "explorer.lichess.org", url.scheme == "https", url.port == nil,
              request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              request.value(forHTTPHeaderField: "User-Agent")?.contains("Blunderstudy") == true,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true
        else { return respond("", status: 401) }
        let full = #"{"white":4,"draws":3,"black":2,"moves":[{"uci":"e2e4","san":"e4","white":2,"draws":1,"black":0}]}"#
        let queued = #"{"white":0,"draws":0,"black":0,"moves":[],"queuePosition":5}"#
        switch mode {
        case "expired": respond("", status: 401)
        case "forbidden": respond("", status: 403)
        case "missing": respond("", status: 404)
        case "queueFull": respond("", status: 503)
        case "redirect": respond("", status: 307)
        case "limit": respond("", status: 429, retry: "2")
        case "longer": respond("", status: 429, retry: "150")
        case "empty": respond("\n", stream: true)
        case "truncated": respond(queued + "\n" + full, stream: true)
        case "badType": respond(full)
        case "oversize": respond(String(repeating: " ", count: 256 * 1024) + full + "\n", stream: true)
        case "hold": respond(queued + "\n", stream: true, hold: true)
        default:
            if url.path == "/player" {
                respond("\n\(queued)\r\n\n\(full)\n", stream: true)
            } else {
                respond(full)
            }
        }
    }

    override func stopLoading() {
        if mode == "hold" { Self.stopped.withLock { $0 = true } }
    }

    private func respond(_ body: String, status: Int = 200, stream: Bool = false, hold: Bool = false, retry: String? = nil) {
        var fields = ["Content-Type": stream ? "application/x-ndjson" : "application/json"]
        fields["Retry-After"] = retry
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = Data(body.utf8)
        client?.urlProtocol(self, didLoad: data.prefix(12))
        if data.count > 12 { client?.urlProtocol(self, didLoad: data.dropFirst(12)) }
        if !hold { client?.urlProtocolDidFinishLoading(self) }
    }
}

struct LichessExplorerTests {
    @Test func sessionStoresNoCredentialsCookiesOrResponses() {
        let session = gameDataSession(testProtocol: ExplorerFixture.self)
        defer { session.invalidateAndCancel() }
        let config = session.configuration
        #expect(!config.httpShouldSetCookies && config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil && config.urlCache == nil)
    }

    @Test func onlyPositionAndRelevantFiltersLeaveTheMac() throws {
        let board = try Position(fen: Position().practiceKey + " 19 48")
        func fields(_ query: ExplorerQuery) throws -> [String: String] {
            let request = try query.request(token: "fixture")
            let url = try #require(request.url)
            #expect(url.path == "/\(query.source.rawValue)")
            #expect(request.value(forHTTPHeaderField: "Accept") == (query.source == .player ? "application/x-ndjson" : "application/json"))
            let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        let masters = try ExplorerQuery(position: board, source: .masters, speed: "rapid", rating: 1200, player: "Guest")
        #expect(try masters == ExplorerQuery(position: Position(), source: .masters))
        #expect(try fields(masters) == ["fen": Position().fen, "topGames": "0"])
        let lichess = try ExplorerQuery(position: board, source: .lichess, since: 2020, speed: "rapid", rating: 0,
                                        player: "Guest", color: .black, mode: "casual")
        #expect(try fields(lichess) == ["fen": Position().fen, "since": "2020", "speeds": "rapid", "ratings": "0",
                                        "topGames": "0", "recentGames": "0"])
        let player = try ExplorerQuery(position: board, source: .player, speed: "blitz", rating: 1800,
                                       player: " Guest ", color: .black, mode: "rated")
        #expect(try fields(player) == ["fen": Position().fen, "player": "guest", "color": "black", "modes": "rated",
                                       "speeds": "blitz", "recentGames": "0"])
        let ep = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 74")
        #expect(try fields(ExplorerQuery(position: ep, source: .masters))["fen"] == "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1")
    }

    @Test func malformedInputsAreRejectedBeforeSending() throws {
        let board = Position()
        #expect(throws: ExplorerError.invalid) { try ExplorerQuery(position: board, source: .masters, since: 1800) }
        #expect(throws: ExplorerError.invalid) { try ExplorerQuery(position: board, source: .lichess, rating: 1320) }
        #expect(throws: ExplorerError.invalid) { try ExplorerQuery(position: board, source: .lichess, speed: "bad") }
        #expect(throws: ExplorerError.invalid) { try ExplorerQuery(position: board, source: .player, player: "guest&play=e2e4") }
        #expect(throws: ExplorerError.invalid) { try ExplorerQuery(position: board, source: .player, player: "guest", mode: "both") }
        let query = try ExplorerQuery(position: board, source: .lichess)
        for value in ["", "a\nb", String(repeating: "x", count: 4097)] {
            #expect(throws: ExplorerError.unauthorized) { try query.request(token: value) }
        }
    }

    @Test func legalDistinctMovesAndConsistentCounts() throws {
        let board = try Position(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
        let row = #"{"uci":"e1h1","san":"O-O","white":1,"draws":0,"black":1}"#
        let long = row.replacingOccurrences(of: "e1h1", with: "e1c1").replacingOccurrences(of: "O-O", with: "O-O-O")
        func parse(_ rows: String, white: Int = 2) throws -> ExplorerResult {
            let json = #"{"white":\#(white),"draws":0,"black":2,"moves":[\#(rows)]}"#
            return try ExplorerResult.decode(Data(json.utf8), at: board)
        }
        let sample = try parse(row + "," + long)
        #expect(sample.branches.map(\.id) == ["e1g1", "e1c1"])
        #expect(try parse("", white: 4_500_000_000).total == 4_500_000_002)
        #expect(throws: ExplorerError.invalid) { try parse(row, white: -1) }
        #expect(throws: ExplorerError.invalid) { try parse(row, white: Int.max) }
        #expect(throws: ExplorerError.invalid) { try parse(row + "," + long, white: 1) }
        #expect(throws: ExplorerError.invalid) { try parse(row + "," + row.replacingOccurrences(of: "e1h1", with: "e1g1")) }
        #expect(throws: ExplorerError.invalid) { try parse(row.replacingOccurrences(of: "O-O", with: "O-O-O")) }
        #expect(throws: ExplorerError.invalid) { try parse(row.replacingOccurrences(of: "e1h1", with: "e1e1")) }
    }

    @Test func singleJSONAndSuccessivePlayerSnapshots() async throws {
        let api = LichessExplorer(testProtocol: ExplorerFixture.self)
        for source in [ExplorerSource.masters, .lichess] {
            let query = try ExplorerQuery(position: Position(), source: source)
            let result = try await api.lookup(query, token: "fixture") { _ in Issue.record("Unexpected stream") }
            #expect(result.total == 9 && result.branches.first?.total == 3)
        }
        let player = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        let snapshots = Mutex([ExplorerResult]())
        let final = try await api.lookup(player, token: "fixture") { sample in snapshots.withLock { $0.append(sample) } }
        #expect(snapshots.withLock { $0.map(\.total) } == [0, 9])
        #expect(snapshots.withLock { $0.first?.queuePosition } == 5)
        #expect(final.total == 9 && final.queuePosition == nil && final.branches.first?.id == "e2e4")
        for (token, error) in [("expired", ExplorerError.unauthorized), ("forbidden", .denied),
                               ("missing", .missing), ("queueFull", .unavailable), ("redirect", .invalid),
                               ("empty", .invalid), ("truncated", .invalid), ("badType", .invalid), ("oversize", .invalid)] {
            await #expect(throws: error) { try await api.lookup(player, token: token) }
        }
    }

    @Test func providerDelaySurvivesClientReplacement() async throws {
        let start = Date(timeIntervalSince1970: 1_735_700_000)
        let players = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        let masters = try ExplorerQuery(position: Position(), source: .masters)
        for (token, seconds) in [("limit", 60.0), ("longer", 150.0)] {
            let limit = LichessExplorer.Limit()
            let deadline = start.addingTimeInterval(seconds)
            let client = LichessExplorer(testProtocol: ExplorerFixture.self, limit: limit) { start }
            await #expect(throws: ExplorerError.limited(deadline)) { try await client.lookup(players, token: token) }
            let early = LichessExplorer(testProtocol: ExplorerFixture.self, limit: limit) { deadline.addingTimeInterval(-1) }
            await #expect(throws: ExplorerError.limited(deadline)) { try await early.lookup(masters, token: "fixture") }
            let later = LichessExplorer(testProtocol: ExplorerFixture.self, limit: limit) { deadline }
            #expect(try await later.lookup(masters, token: "fixture").total == 9)
        }
    }

    @Test func cancelClosesAnActiveStreamAndReleasesTheRequestSlot() async throws {
        let query = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        let api = LichessExplorer(testProtocol: ExplorerFixture.self)
        let received = Mutex(false)
        ExplorerFixture.stopped.withLock { $0 = false }
        let task = Task { try await api.lookup(query, token: "hold") { _ in received.withLock { $0 = true } } }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(4)
        while !received.withLock({ $0 }) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(received.withLock { $0 })
        await #expect(throws: ExplorerError.unavailable) { try await api.lookup(query, token: "fixture") }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        while !ExplorerFixture.stopped.withLock({ $0 }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ExplorerFixture.stopped.withLock { $0 })
        #expect(try await api.lookup(query, token: "fixture").total == 9)
    }
}
#endif
