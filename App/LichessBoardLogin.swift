import AppKit
import AuthenticationServices
import CryptoKit
import TrainerCore

struct LichessGrant: Codable, Sendable {
    let token: String
    let expiresAt: Date

    var usable: Bool { expiresAt > Date() && LichessAuthorization.valid(token) }
}

@MainActor protocol LichessLogin {
    func signIn() async throws -> LichessGrant
    func cancel()
    func revoke(_ token: String) async throws
}

/// A separate, single-use PKCE request for each browser presentation. The
/// completed-game importer never sees this credential or its verifier.
struct LichessAuthorization {
    enum Failure: LocalizedError {
        case invalid, unavailable, limited

        var errorDescription: String? {
            switch self {
            case .invalid: "Lichess couldn’t confirm this sign-in. Please sign in again."
            case .unavailable: "Couldn’t complete the Lichess request. Check your connection and try again."
            case .limited: "Lichess asked us to wait. Try again in a minute."
            }
        }
    }

    // Lichess accepts dotted schemes for native clients. ASWebAuthenticationSession
    // delivers the callback only to the requesting session, without a global URL handler.
    enum Client: String {
        case board = "local.blunderstudy.board"
        case explorer = "local.blunderstudy.explorer"

        var redirect: String { "\(rawValue)://oauth/callback" }
        var scope: String? { self == .board ? "board:play" : nil }
    }

    static let scheme = Client.board.rawValue
    static let redirect = Client.board.redirect
    static let tokenURL = URL(string: "https://lichess.org/api/token")!
    private let client: Client
    private let state = random()
    private let verifier = random()

    init(_ client: Client = .board) {
        self.client = client
    }

    private static func random() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { base64URL(Data($0)) }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private var clientFields: [URLQueryItem] {
        [.init(name: "client_id", value: client.rawValue), .init(name: "redirect_uri", value: client.redirect)]
    }

    var url: URL {
        var items = clientFields + [
            .init(name: "response_type", value: "code"),
            .init(name: "state", value: state), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.challenge(verifier))
        ]
        if let scope = client.scope { items.append(.init(name: "scope", value: scope)) }
        return URL(string: "https://lichess.org/oauth")!.appending(queryItems: items)
    }

    func exchange(_ callback: URL) throws -> URLRequest {
        guard var parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { throw Failure.invalid }
        parts.query = nil
        guard parts.string == client.redirect, items.filter({ $0.name == "state" }) == [.init(name: "state", value: state)]
        else { throw Failure.invalid }
        let codes = items.filter { $0.name == "code" }
        if items.contains(where: { $0.name == "error" }) {
            if codes.isEmpty && items.contains(.init(name: "error", value: "access_denied")) { throw CancellationError() }
            throw Failure.invalid
        }
        guard codes.count == 1, let code = codes[0].value, Self.valid(code) else { throw Failure.invalid }
        var form = URLComponents()
        form.queryItems = clientFields + [.init(name: "grant_type", value: "authorization_code"),
                                          .init(name: "code", value: code), .init(name: "code_verifier", value: verifier)]
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        return request
    }

    fileprivate static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4096 &&
            value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    static func grant(_ data: Data, now: Date = Date(), client: Client = .board) throws -> LichessGrant {
        struct Grant: Decodable {
            let access_token: String
            let token_type: String
            let expires_in: Int
            let scope: String?
        }
        guard let grant = try? JSONDecoder().decode(Grant.self, from: data),
              grant.token_type.lowercased() == "bearer", grant.expires_in > 0, valid(grant.access_token),
              grant.scope == nil || grant.scope == (client.scope ?? "") else { throw Failure.invalid }
        return LichessGrant(token: grant.access_token, expiresAt: now.addingTimeInterval(TimeInterval(grant.expires_in)))
    }

    static func revocation(_ token: String) throws -> URLRequest {
        guard valid(token) else { throw Failure.invalid }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "DELETE"
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}

@MainActor final class LichessBoardLogin: NSObject, LichessLogin, ASWebAuthenticationPresentationContextProviding {
    private let client: LichessAuthorization.Client
    private var active: UUID?
    private var browser: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var exchange: URLSession?

    init(_ client: LichessAuthorization.Client = .board) {
        self.client = client
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? ASPresentationAnchor()
    }

    func signIn() async throws -> LichessGrant {
        try Task.checkCancellation()
        cancel()
        let id = UUID()
        active = id
        defer { if active == id { cancel() } }
        return try await withTaskCancellationHandler {
            let request = LichessAuthorization(client)
            let callback = try await authorize(request.url, id: id)
            try Task.checkCancellation()
            guard active == id else { throw CancellationError() }
            let session = Self.session()
            exchange = session
            let data = try await Self.send(request.exchange(callback), using: session, expecting: 200)
            try Task.checkCancellation()
            guard active == id else { throw CancellationError() }
            return try LichessAuthorization.grant(data, client: client)
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.active == id { self?.cancel() }
            }
        }
    }

    func cancel() {
        active = nil
        browser?.cancel()
        browser = nil
        pending?.resume(throwing: CancellationError())
        pending = nil
        exchange?.invalidateAndCancel()
        exchange = nil
    }

    func revoke(_ token: String) async throws {
        let session = Self.session()
        defer { session.invalidateAndCancel() }
        _ = try await Self.send(LichessAuthorization.revocation(token), using: session, expecting: 204)
    }

    // AuthenticationServices can call back on a private queue. The callback
    // itself must be safe to enter there, before it hops to the main actor.
    nonisolated static func browserCallback(
        _ receive: @escaping @MainActor @Sendable (Result<URL, Error>) -> Void
    ) -> @Sendable (URL?, Error?) -> Void {
        { callback, error in
            Task { @MainActor in
                if let callback, error == nil { receive(.success(callback)) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    receive(.failure(CancellationError()))
                } else { receive(.failure(LichessAuthorization.Failure.unavailable)) }
            }
        }
    }

    private func authorize(_ url: URL, id: UUID) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let completion = Self.browserCallback { [weak self] result in
                guard let self, self.active == id, let waiting = self.pending else { return }
                self.pending = nil
                self.browser = nil
                waiting.resume(with: result)
            }
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(client.rawValue),
                                                     completionHandler: completion)
            session.prefersEphemeralWebBrowserSession = client == .explorer
            session.presentationContextProvider = self
            browser = session
            pending = continuation
            if !session.start() {
                pending = nil
                continuation.resume(throwing: LichessAuthorization.Failure.unavailable)
            }
        }
    }

    private static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }

    private final class Direct: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func send(_ request: URLRequest, using session: URLSession, expecting status: Int) async throws -> Data {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: Direct())
            guard let http = response as? HTTPURLResponse else { throw LichessAuthorization.Failure.invalid }
            if http.statusCode == 429 { throw LichessAuthorization.Failure.limited }
            guard http.statusCode == status else { throw LichessAuthorization.Failure.invalid }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 16_384 else { throw LichessAuthorization.Failure.invalid }
                data.append(byte)
            }
            return data
        } catch let error as LichessAuthorization.Failure { throw error }
        catch URLError.cancelled { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            throw LichessAuthorization.Failure.unavailable
        }
    }
}
