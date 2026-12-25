import AuthenticationServices
import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

struct LichessBoardLoginTests {
    private func field(_ key: String, in url: URL) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        return try #require(items?.first { $0.name == key }?.value)
    }

    @Test func publicClientOnlyAsksToPlayWithTheBoard() throws {
        let auth = LichessAuthorization()
        let url = auth.url
        #expect(url.scheme == "https" && url.host == "lichess.org" && url.path == "/oauth")
        #expect(try field("scope", in: url) == "board:play")
        #expect(try field("response_type", in: url) == "code")
        #expect(try field("code_challenge_method", in: url) == "S256")
        #expect(!url.absoluteString.contains("code_verifier"))
        let state = try field("state", in: url)
        let again = LichessAuthorization().url
        #expect(try field("state", in: again) != state)
        let challenge = try field("code_challenge", in: url)
        #expect(try field("code_challenge", in: again) != challenge)
        let redirect = try field("redirect_uri", in: url)
        #expect(try field("client_id", in: url) == "local.blunderstudy.board")
        #expect(redirect == "local.blunderstudy.board://oauth/callback")
        let callback = try #require(URL(string: "\(redirect)?code=example_code&state=\(state)"))
        let request = try auth.exchange(callback)
        #expect(request.url?.absoluteString == "https://lichess.org/api/token")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let form = try #require(URL(string: "https://example.invalid/?\(body)"))
        #expect(try field("client_id", in: form) == field("client_id", in: url))
        #expect(try field("redirect_uri", in: form) == redirect)
        #expect(try field("grant_type", in: form) == "authorization_code")
        #expect(try field("code", in: form) == "example_code")
        let verifier = try field("code_verifier", in: form)
        #expect(verifier.count == 43 && !url.absoluteString.contains(verifier))
        #expect(LichessAuthorization.challenge(verifier) == challenge)
        // RFC 7636, Appendix B.
        #expect(LichessAuthorization.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func explorerUsesSeparatePKCEAndNoScopes() throws {
        let auth = LichessAuthorization(.explorer)
        let url = auth.url
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(Set(items.map(\.name)) == ["client_id", "redirect_uri", "response_type", "state",
                                          "code_challenge", "code_challenge_method"])
        #expect(try field("client_id", in: url) == "local.blunderstudy.explorer")
        let redirect = try field("redirect_uri", in: url)
        #expect(redirect == "local.blunderstudy.explorer://oauth/callback")
        let state = try field("state", in: url)
        let callback = try #require(URL(string: "\(redirect)?code=example&state=\(state)"))
        let request = try auth.exchange(callback)
        #expect(request.url == LichessAuthorization.tokenURL)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == blunderstudyUserAgent)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let form = try #require(URL(string: "https://example.invalid/?\(body)"))
        let fields = try #require(URLComponents(url: form, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(Set(fields.map(\.name)) == ["client_id", "redirect_uri", "grant_type", "code", "code_verifier"])
        #expect(try field("client_id", in: form) == field("client_id", in: url))
        #expect(try field("redirect_uri", in: form) == redirect)
        let verifier = try field("code_verifier", in: form)
        #expect(try LichessAuthorization.challenge(verifier) == field("code_challenge", in: url))
        #expect(try field("code_challenge_method", in: url) == "S256")
    }

    @Test func clientsRejectEachOthersRedirectsEvenWithMatchingState() throws {
        let board = LichessAuthorization()
        let explorer = LichessAuthorization(.explorer)
        for (request, other) in [(board, explorer), (explorer, board)] {
            let redirect = try field("redirect_uri", in: other.url)
            let state = try field("state", in: request.url)
            let callback = try #require(URL(string: "\(redirect)?code=example&state=\(state)"))
            #expect(throws: LichessAuthorization.Failure.self) { try request.exchange(callback) }
        }
    }

    @Test func explorerRejectsEveryGrantedPermission() throws {
        func response(_ scope: String?) throws -> Data {
            var grant: [String: Any] = ["access_token": "synthetic_only", "token_type": "bearer", "expires_in": 60]
            grant["scope"] = scope
            return try JSONSerialization.data(withJSONObject: grant)
        }
        for scope in [nil, ""] {
            let grant = try LichessAuthorization.grant(response(scope), client: .explorer)
            #expect(grant.token == "synthetic_only")
        }
        for scope in ["board:play", "challenge:read", "board:play challenge:read", " "] {
            let data = try response(scope)
            #expect(throws: LichessAuthorization.Failure.self) {
                try LichessAuthorization.grant(data, client: .explorer)
            }
        }
        #expect(try LichessAuthorization.grant(response("board:play")).token == "synthetic_only")
        #expect(throws: LichessAuthorization.Failure.self) { try LichessAuthorization.grant(response("")) }
    }

    @Test func ambiguousWrongOrReplayedResponsesCannotBeExchanged() throws {
        let auth = LichessAuthorization()
        let redirect = try field("redirect_uri", in: auth.url)
        let state = try field("state", in: auth.url)
        let valid = "\(redirect)?state=\(state)&code=example"
        for invalid in ["\(redirect)?code=example", "\(redirect)?state=another&code=example",
                        "\(redirect)?state=\(state)&code=", "\(redirect)?state=\(state)&code=bad%0Acode",
                        valid + "&code=second", valid + "&state=\(state)", valid + "#fragment",
                        valid + "&error=access_denied", valid.replacingOccurrences(of: "callback", with: "other"),
                        valid.replacingOccurrences(of: "://oauth/", with: "://elsewhere/")] {
            let callback = try #require(URL(string: invalid))
            #expect(throws: LichessAuthorization.Failure.self) { try auth.exchange(callback) }
        }
        let old = try #require(URL(string: valid))
        #expect(throws: LichessAuthorization.Failure.self) { try LichessAuthorization().exchange(old) }
        let denied = try #require(URL(string: "\(redirect)?error=access_denied&state=\(state)"))
        #expect(throws: CancellationError.self) { try auth.exchange(denied) }
    }

    @Test func grantAndRevocationKeepCredentialsOffURLs() throws {
        let grant = #"{"token_type":"Bearer","access_token":"example_only","expires_in":1200}"#
        let now = Date(timeIntervalSince1970: 1_500_000_000)
        let value = try LichessAuthorization.grant(Data(grant.utf8), now: now)
        #expect(value.expiresAt == now.addingTimeInterval(1200))
        #expect(!value.usable)
        #expect(!LichessGrant(token: "invalid\nheader", expiresAt: .distantFuture).usable)
        let revoke = try LichessAuthorization.revocation(value.token)
        #expect(revoke.httpMethod == "DELETE" && revoke.url?.absoluteString == "https://lichess.org/api/token")
        #expect(revoke.value(forHTTPHeaderField: "User-Agent") == blunderstudyUserAgent)
        #expect(revoke.value(forHTTPHeaderField: "Authorization") == "Bearer example_only")
        #expect(revoke.httpBody == nil)
        for broken in [grant.replacingOccurrences(of: "1200", with: "0"),
                       grant.replacingOccurrences(of: "Bearer", with: "Basic"),
                       grant.replacingOccurrences(of: "example_only", with: "two words"),
                       grant.replacingOccurrences(of: "1200", with: #"1200,"scope":"challenge:write""#), "{}"] {
            #expect(throws: LichessAuthorization.Failure.self) { try LichessAuthorization.grant(Data(broken.utf8)) }
        }
        #expect(throws: LichessAuthorization.Failure.self) { try LichessAuthorization.revocation("untrusted\nvalue") }
    }

    @Test @MainActor func browserCanCompleteOffTheMainActor() async throws {
        func deliver(_ url: URL?, _ error: Error?) async throws -> URL {
            try await withCheckedThrowingContinuation { waiting in
                let callback = LichessBoardLogin.browserCallback { result in
                    MainActor.assertIsolated()
                    waiting.resume(with: result)
                }
                Task.detached { callback(url, error) }
            }
        }
        let url = try #require(URL(string: LichessAuthorization.redirect + "?code=example"))
        #expect(try await deliver(url, nil) == url)
        await #expect(throws: CancellationError.self) {
            try await deliver(nil, ASWebAuthenticationSessionError(.canceledLogin))
        }
        await #expect(throws: LichessAuthorization.Failure.self) { try await deliver(nil, nil) }
    }

    @Test(arguments: [LichessAuthorization.Client.board, .explorer])
    @MainActor func cancelledTaskDoesNotPresentOrMakeARequest(client: LichessAuthorization.Client) async {
        let login = LichessBoardLogin(client)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await login.signIn()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        login.cancel()
    }
}
