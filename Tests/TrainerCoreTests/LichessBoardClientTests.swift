#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import TrainerCore

/// Intercept every scheme, including malformed destinations. No live transport,
/// credentials, personal games or provider payloads are used in these tests.
private final class BoardFixture: URLProtocol, @unchecked Sendable {
    static let seek = Mutex((started: false, stopped: false))
    static let game = Mutex((started: false, stopped: false))
    static let connected = Mutex(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var mode: String { String((request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst(7)) }

    override func startLoading() {
        guard let url = request.url, url.scheme == "https", url.host == "lichess.org", url.port == nil,
              request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              request.value(forHTTPHeaderField: "User-Agent")?.contains("Blunderstudy") == true
        else { return respond("", status: 401) }

        let game = #"{"gameId":"Ab12Cd34","variant":{"key":"standard"},"speed":"rapid","opponent":{"id":"guest"}}"#
        let other = game.replacingOccurrences(of: "Ab12Cd34", with: "Other001")
        let correspondence = other.replacingOccurrences(of: "rapid", with: "correspondence")
        let state = #"{"type":"gameState","moves":"","status":"started","wtime":600000,"btime":600000,"winc":0,"binc":0}"#
        let full = #"{"type":"gameFull","id":"Ab12Cd34","variant":{"key":"standard"},"initialFen":"startpos","speed":"rapid","white":{"id":"guest"},"black":{"id":"student"},"state":\#(state)}"#
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/account"):
            if mode == "expired" { return respond("", status: 401) }
            if mode == "limit" { return respond("", status: 429) }
            if mode == "bot" { return respond(#"{"id":"guest","title":"BOT"}"#) }
            respond(#"{"id":"student","rating":1500}"#)
        case ("GET", "/api/account/playing"):
            guard url.query == "nb=50" else { return respond("", status: 400) }
            var rows = "\(game),\(correspondence)"
            if mode == "truncated" {
                rows = (10...59).map { game.replacingOccurrences(of: "Ab12Cd34", with: "PlayID\($0)") }.joined(separator: ",")
            }
            if mode == "duplicate" { rows = "\(game),\(game)" }
            respond(#"{"nbMyTurn":0,"nowPlaying":[\#(rows)]}"#)
        case ("GET", "/api/stream/event"):
            let ignored = [correspondence, other.replacingOccurrences(of: "standard", with: "chess960"),
                           other.replacingOccurrences(of: #""id":"guest""#, with: #""id":null,"ai":1"#),
                           other.replacingOccurrences(of: #""speed":"rapid""#, with: #""speed":"rapid","compat":{"board":false}"#)]
            let events = (ignored + [game]).map { #"{"type":"gameStart","game":\#($0)}"# }
            respond("\n{\"type\":\"challenge\"}\n" + events.joined(separator: "\r\n") + "\n", streamed: true)
        case ("GET", "/api/board/game/stream/Ab12Cd34"):
            let line = state.replacingOccurrences(of: #""moves":"""#, with: #""moves":"e2e4","expiration":{"millisToMove":30000,"idleMillis":2134}"#)
            switch mode {
            case "open":
                respond(full + "\n", streamed: true, hold: true)
                Self.game.withLock { $0.started = true }
            case "empty": respond("\n", streamed: true)
            case "variant": respond(full.replacingOccurrences(of: "standard", with: "crazyhouse") + "\n", streamed: true)
            case "bot": respond(full.replacingOccurrences(of: #""id":"guest""#, with: #""id":"guest","title":"BOT""#) + "\n", streamed: true)
            case "mismatch": respond(full.replacingOccurrences(of: "Ab12Cd34", with: "Other001") + "\n", streamed: true)
            case "partial": respond(full, streamed: true)
            case "noFull": respond(line + "\n", streamed: true)
            case "tooLong": respond(String(repeating: "x", count: 65_537), streamed: true)
            case "badTime": respond(full.replacingOccurrences(of: "600000", with: "-1") + "\n", streamed: true)
            case "unknown": respond(full.replacingOccurrences(of: "started", with: "not-a-result") + "\n", streamed: true)
            case "badType": respond(full + "\n")
            case "redirect": respond("", status: 307)
            default:
                let last = line.replacingOccurrences(of: #""status":"started""#, with: #""status":"resign","winner":"white""#)
                respond("\n\(full)\n\n{\"type\":\"chatLine\"}\n\(line)\r\n{\"type\":\"opponentGone\"}\n\(last)\n", streamed: true)
            }
        case ("POST", "/api/board/seek"):
            let form: String
            if let input = request.httpBodyStream {
                input.open()
                defer { input.close() }
                var buffer = [UInt8](repeating: 0, count: 128)
                let count = input.read(&buffer, maxLength: 128)
                form = String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
            } else { form = String(decoding: request.httpBody ?? Data(), as: UTF8.self) }
            let expected = switch mode {
            case "hold": "time=15&increment=10&rated=true"
            case "tenFive": "time=10&increment=5&rated=true"
            case "zero": "time=0&increment=12&rated=false"
            case "quarter": "time=0.25&increment=12&rated=true"
            case "half": "time=0.5&increment=12&rated=false"
            case "threeQuarters": "time=0.75&increment=11&rated=false"
            case "ninety": "time=1.5&increment=10&rated=true"
            default: "time=10&increment=0&rated=false"
            }
            guard form == expected + "&variant=standard",
                  request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded"
            else { return respond("", status: 400) }
            respond("\n\n", streamed: true, hold: mode == "hold")
            if mode == "hold" { Self.seek.withLock { $0.started = true } }
        case ("POST", "/api/board/game/Ab12Cd34/move/e7e8n"),
             ("POST", "/api/board/game/Ab12Cd34/resign"),
             ("POST", "/api/board/game/Ab12Cd34/abort"):
            respond(#"{"ok":true}"#)
        case ("POST", "/api/board/game/Ab12Cd34/move/e2e4"): respond("", status: 400)
        case ("POST", "/api/board/game/Ab12Cd34/move/f2f4"): respond("", status: 403)
        case ("POST", "/api/board/game/Ab12Cd34/move/d2d4"): respond("", status: 503)
        default: respond("", status: 404)
        }
    }

    override func stopLoading() {
        if mode == "hold" { Self.seek.withLock { $0.stopped = true } }
        if mode == "open" { Self.game.withLock { $0.stopped = true } }
    }

    private func respond(_ body: String, status: Int = 200, streamed: Bool = false, hold: Bool = false) {
        let mime = streamed ? "application/x-ndjson" : "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime + "; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let bytes = Data(body.utf8)
        client?.urlProtocol(self, didLoad: bytes.prefix(17))
        if bytes.count > 17 { client?.urlProtocol(self, didLoad: bytes.dropFirst(17)) }
        if !hold { client?.urlProtocolDidFinishLoading(self) }
    }
}

struct LichessBoardClientTests {
    private func client(_ mode: String = "fixture") -> LichessBoardClient {
        LichessBoardClient(token: mode, testProtocol: BoardFixture.self)
    }

    @Test func authorizedAccountAndUnfilteredRecovery() async throws {
        let api = client()
        #expect(try await api.account() == "student")
        #expect(try await api.playing() == ["Ab12Cd34"])
        #expect(try await api.stillPlaying("Other001"))
        #expect(try await !api.stillPlaying("Other002"))
        for mode in ["duplicate", "truncated"] {
            await #expect(throws: LichessBoardError.invalid) { try await client(mode).stillPlaying("Other002") }
            await #expect(throws: LichessBoardError.invalid) { try await client(mode).playing() }
        }
        await #expect(throws: LichessBoardError.unsupported) { try await client("bot").account() }
        await #expect(throws: LichessBoardError.unauthorized) { try await client("line\nbreak").account() }
    }

    @Test func openingEventsPrecedeSeeksAndIgnoreIncompatibleGames() async throws {
        let api = client()
        var matches = [String]()
        for try await id in api.starts(onConnected: { BoardFixture.connected.withLock { $0 = true } }) {
            #expect(BoardFixture.connected.withLock { $0 })
            matches.append(id)
        }
        #expect(matches == ["Ab12Cd34"])
        try await api.seek(.ten, rated: false)
    }

    @Test func rapidChoicesCoverExactlyTheSupportedClocks() {
        let bases = (0..<1500).filter { $0.isMultiple(of: 60) || [15, 30, 45, 90].contains($0) }
        #expect(LichessRapid.bases == bases)
        var labels = Set<String>()
        for base in bases {
            let increments = (0...180).filter { (480...1499).contains(base + 40 * $0) }
            let clocks = LichessRapid.choices(for: base)
            #expect(clocks.map(\.increment) == increments)
            #expect(clocks.allSatisfy { $0.baseSeconds == base })
            labels.formUnion(clocks.map(\.label))
        }
        #expect(labels.count == 541)
        for base in [Int.min, -1, 1, 75, 105, 481, 1500, 10_800, Int.max] {
            #expect(LichessRapid.choices(for: base).isEmpty)
            #expect(LichessRapid(baseSeconds: base, increment: 12) == nil)
        }
        #expect(LichessRapid(baseSeconds: 600, increment: Int.min) == nil)
        #expect(LichessRapid(baseSeconds: 600, increment: Int.max) == nil)
        #expect(LichessRapid(baseSeconds: 480, increment: 0) != nil)
        #expect(LichessRapid(baseSeconds: 900, increment: 15) == nil)
    }

    @Test func rapidLabelsAndSeekFormsUseTheCorrectUnits() async throws {
        #expect(LichessRapid.ten.label == "10+0")
        #expect(LichessRapid.tenFive.label == "10+5")
        #expect(LichessRapid.fifteen.label == "15+10")
        try await client("tenFive").seek(.tenFive, rated: true)
        for (base, increment, rated, label, mode) in [
            (0, 12, false, "0+12", "zero"),
            (15, 12, true, "0:15+12", "quarter"),
            (30, 12, false, "0:30+12", "half"),
            (45, 11, false, "0:45+11", "threeQuarters"),
            (90, 10, true, "1:30+10", "ninety")
        ] {
            let clock = try #require(LichessRapid(baseSeconds: base, increment: increment))
            #expect(clock.label == label)
            try await client(mode).seek(clock, rated: rated)
        }
    }

    @Test func cancellingAHeldSeekClosesTheTransport() async throws {
        BoardFixture.seek.withLock { $0 = (false, false) }
        let task = Task { try await client("hold").seek(.fifteen, rated: true) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(4)
        while !BoardFixture.seek.withLock({ $0.started }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(BoardFixture.seek.withLock { $0.started })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        while !BoardFixture.seek.withLock({ $0.stopped }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(BoardFixture.seek.withLock { $0.stopped })
    }

    @Test func cancellingTheGameConsumerDisconnectsTheStream() async throws {
        BoardFixture.game.withLock { $0 = (false, false) }
        let task = Task { for try await _ in client("open").game("Ab12Cd34") {} }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(4)
        while !BoardFixture.game.withLock({ $0.started }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(BoardFixture.game.withLock { $0.started })
        task.cancel()
        while !BoardFixture.game.withLock({ $0.stopped }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(BoardFixture.game.withLock { $0.stopped })
    }

    @Test func fullSnapshotThenClockAndResultOnly() async throws {
        var updates = [LichessBoardUpdate]()
        for try await update in client().game("Ab12Cd34") { updates.append(update) }
        try #require(updates.count == 3)
        #expect(updates[0].whiteID == "guest" && updates[0].blackID == "student")
        #expect(updates[1].whiteID == nil && updates[1].moves == "e2e4")
        #expect(updates[1].wtime == 600000 && updates[1].expirationMS == 27866)
        #expect(updates[2].status == "resign" && updates[2].winner == "white")
    }

    @Test func invalidStreamCannotPublishAnUpdate() async {
        for (mode, error) in [("variant", LichessBoardError.unsupported), ("bot", .unsupported),
                              ("mismatch", .invalid), ("partial", .offline), ("empty", .offline), ("tooLong", .invalid),
                              ("noFull", .invalid), ("badTime", .invalid), ("unknown", .invalid),
                              ("badType", .invalid), ("redirect", .invalid)] {
            await #expect(throws: error) {
                for try await _ in client(mode).game("Ab12Cd34") { Issue.record("Unexpected update") }
            }
        }
    }

    @Test func onlyAnAuthenticationFailureInvalidatesTheGrant() async {
        await #expect(throws: LichessBoardError.unauthorized) { try await client("expired").account() }
        await #expect(throws: LichessBoardError.unsupported) { try await client().move("f2f4", game: "Ab12Cd34") }
    }

    @Test func onlyWellFormedExplicitCommandsAndNoBlindRetries() async throws {
        let api = client()
        try await api.move("e7e8n", game: "Ab12Cd34")
        try await api.abort("Ab12Cd34")
        try await api.resign("Ab12Cd34")
        await #expect(throws: LichessBoardError.invalid) { try await api.abort("..//foo?") }
        await #expect(throws: LichessBoardError.invalid) { try await api.move("e2e4?offeringDraw=true", game: "Ab12Cd34") }
        await #expect(throws: LichessBoardError.rejected) { try await api.move("e2e4", game: "Ab12Cd34") }
        await #expect(throws: LichessBoardError.offline) { try await api.move("d2d4", game: "Ab12Cd34") }
        let limited = client("limit")
        await #expect(throws: LichessBoardError.rateLimited) { try await limited.account() }
        await #expect(throws: LichessBoardError.rateLimited) { try await limited.resign("Ab12Cd34") }
    }
}
#endif
