import Foundation
import Testing
@testable import Blunderstudy

struct LichessKeychainTests {
    @Test func explorerUsesItsOwnServiceEvenWithAPrivatePlayAlias() {
        // Check the namespace without accessing the login Keychain.
        let explorer = LichessKeychain.explorer()
        #expect(explorer.service == "local.blunderstudy.explorer.lichess")
        #expect(explorer.label == "Blunderstudy · Lichess Explorer")
        for play in [LichessKeychain(), LichessKeychain(service: "local.previous.board.lichess")] {
            #expect(play.service != explorer.service)
            #expect(play.label == "Blunderstudy · Lichess Play")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_LICHESS_KEYCHAIN"] == "1"))
    func syntheticGrantSurvivesReopeningUntilRemoved() async throws {
        let service = "local.blunderstudy.test.lichess.\(UUID().uuidString)"
        let store = LichessKeychain(service: service)
        let id = UUID()
        let grant = LichessGrant(token: "synthetic_only", expiresAt: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(try await store.load(id) == nil)
        try await store.save(grant, id: id)
        do {
            let reopened = LichessKeychain(service: service)
            let loaded = try await reopened.load(id)
            #expect(loaded?.token == grant.token)
            #expect(loaded?.expiresAt == grant.expiresAt)
            #expect(try await reopened.load(UUID()) == nil)
        } catch {
            try await store.remove(id)
            throw error
        }
        try await store.remove(id)
        #expect(try await store.load(id) == nil)
        try await store.remove(id)
    }
}
