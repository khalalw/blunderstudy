import Foundation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

/// A cancelled transport can still drain buffered data or report a rate limit.
@MainActor private final class ExplorerFixtureLogin: LichessLogin, LichessCredentialStore, ExplorerClient {
    var saved = [UUID: LichessGrant]()
    var revoked = [String]()
    var loads = 0
    var requests = [ExplorerQuery]()
    var failure: ExplorerError?
    var hold = false
    var queued = false
    var pending: CheckedContinuation<Void, Never>?
    var update: (@Sendable (ExplorerResult) async -> Void)?
    let partial = ExplorerResult(white: 1, draws: 0, black: 0, branches: [], queuePosition: 3)
    let final = ExplorerResult(white: 4, draws: 3, black: 2, branches: [], queuePosition: 0)

    func signIn() async throws -> LichessGrant { .init(token: "fixture_explorer", expiresAt: .distantFuture) }
    func cancel() {}
    func revoke(_ token: String) async throws { revoked.append(token) }
    func load(_ id: UUID) async throws -> LichessGrant? { loads += 1; return saved[id] }
    func save(_ grant: LichessGrant, id: UUID) async throws { saved[id] = grant }
    func remove(_ id: UUID) async throws { saved.removeValue(forKey: id) }

    func lookup(_ query: ExplorerQuery, token: String,
                update: @escaping @Sendable (ExplorerResult) async -> Void) async throws -> ExplorerResult {
        #expect(token == "fixture_explorer")
        requests.append(query)
        if hold {
            self.update = update
            await update(partial)
            await withCheckedContinuation { pending = $0 }
            await update(final)
        }
        if let failure { throw failure }
        return queued ? partial : final
    }

    func waitForStream() async throws {
        for _ in 0..<100 {
            if pending != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw ExplorerError.unavailable
    }

    func finish() {
        pending?.resume()
        pending = nil
    }
}

@Suite(.serialized) @MainActor
struct ExplorerSessionTests {
    private let name = UUID().uuidString
    private let defaults: UserDefaults
    private let fixture = ExplorerFixtureLogin()
    private let library = Library()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: name))
    }

    private func session() -> ExplorerSession {
        ExplorerSession(defaults: defaults, store: fixture, login: fixture, client: fixture)
    }

    @Test func explicitLookupLazyRestoreAndSeparateSignOut() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        let id = UUID()
        defaults.set(id.uuidString, forKey: "play.savedLichessLogin")
        fixture.saved[id] = .init(token: "fixture_play", expiresAt: .distantFuture)
        library.useTemporaryLibrary()
        let first = session()
        let query = try ExplorerQuery(position: Position(), source: .masters)
        first.lookup(query, in: library)
        #expect(!first.connected && first.work == nil)
        first.signIn(in: library)
        await first.work?.value
        #expect(first.connected && fixture.requests.isEmpty && fixture.saved.count == 2)
        let restored = session()
        #expect(restored.connected && fixture.loads == 0)
        restored.lookup(query, in: library)
        await restored.work?.value
        #expect(fixture.loads == 1 && fixture.requests == [query])
        #expect(restored.result?.total == 9 && !restored.cached)
        restored.signOut(in: library)
        await restored.work?.value
        #expect(restored.result == nil && !session().connected)
        #expect(fixture.revoked == ["fixture_explorer"])
        #expect(fixture.saved.count == 1 && fixture.saved[id]?.token == "fixture_play")
        #expect(defaults.string(forKey: "play.savedLichessLogin") == id.uuidString)
        restored.signIn(in: library)
        await restored.work?.value
        restored.lookup(query, in: library)
        await restored.work?.value
        #expect(fixture.requests == [query, query])
    }

    @Test func cancelledStreamsCannotPublishOrPopulateTheCache() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        library.useTemporaryLibrary()
        let active = session()
        active.signIn(in: library)
        await active.work?.value
        let player = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        let black = try ExplorerQuery(position: Position(), source: .player, player: "guest", color: .black)
        fixture.hold = true
        active.lookup(player, in: library)
        try await fixture.waitForStream()
        #expect(active.result?.total == 1)
        let stale = try #require(fixture.update)
        active.cancel()
        active.lookup(black, in: library)
        #expect(active.result == nil && fixture.requests == [player] && library.lichessProgress != nil)
        fixture.finish()
        await active.work?.value
        #expect(active.result == nil && library.lichessProgress == nil)
        active.lookup(player, in: library)
        try await fixture.waitForStream()
        await stale(fixture.final)
        #expect(active.result?.total == 1)
        fixture.finish()
        await active.work?.value
        #expect(active.result?.total == 9)
        active.lookup(player, in: library)
        #expect(active.cached && active.work == nil && active.result?.total == 9)
        fixture.hold = false
        active.lookup(black, in: library)
        await active.work?.value
        #expect(!active.cached && fixture.requests == [player, player, black])
    }

    @Test func queuedPlayerSnapshotAtEOFIsNeverCached() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        library.useTemporaryLibrary()
        let active = session()
        active.signIn(in: library)
        await active.work?.value
        let query = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        fixture.queued = true
        active.lookup(query, in: library)
        await active.work?.value
        #expect(active.result?.queuePosition == 3)
        fixture.queued = false
        active.lookup(query, in: library)
        await active.work?.value
        #expect(!active.cached && active.result?.total == 9 && fixture.requests == [query, query])
    }

    @Test func lateRateLimitPersistsAcrossLibraryReopen() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Library.sqlite")
        await library.open(file: file)
        let active = session()
        active.signIn(in: library)
        await active.work?.value
        let player = try ExplorerQuery(position: Position(), source: .player, player: "guest")
        fixture.hold = true
        active.lookup(player, in: library)
        try await fixture.waitForStream()
        let blocked: ArchiveFetch = { _ in
            Issue.record("Attempted to retrieve a game during a lookup or cooldown")
            throw SyncFailure.invalid
        }
        await #expect(throws: SyncFailure.storage) {
            try await library.fetchLichessGame(id: "test0001", fetch: blocked)
        }
        let start = Date()
        active.cancel()
        fixture.failure = .limited(start.addingTimeInterval(1))
        fixture.finish()
        await active.work?.value
        #expect(active.notice == nil && active.result == nil)
        let reopened = Library()
        await reopened.open(file: file)
        let deadline = try #require(reopened.lichessRetryAfter)
        #expect(deadline.timeIntervalSince(start) >= 60)
        await #expect(throws: SyncFailure.limited) {
            try await reopened.fetchLichessGame(id: "test0001", fetch: blocked)
        }
        fixture.hold = false
        active.lookup(player, in: reopened)
        await active.work?.value
        #expect(fixture.requests == [player] && active.notice != nil)
    }

    @Test func temporaryLibraryRetainsCooldownAcrossSessions() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        library.useTemporaryLibrary()
        let active = session()
        active.signIn(in: library)
        await active.work?.value
        let query = try ExplorerQuery(position: Position(), source: .masters)
        fixture.failure = .limited(.now.addingTimeInterval(120))
        active.lookup(query, in: library)
        await active.work?.value
        let reopened = Library()
        reopened.useTemporaryLibrary()
        let retry = session()
        fixture.failure = nil
        retry.lookup(query, in: reopened)
        await retry.work?.value
        #expect(retry.notice != nil && fixture.requests == [query])
    }

    @Test func denialKeepsLoginButExpiredAccessForgetsIt() async throws {
        defer { defaults.removePersistentDomain(forName: name) }
        library.useTemporaryLibrary()
        let active = session()
        active.signIn(in: library)
        await active.work?.value
        let query = try ExplorerQuery(position: Position(), source: .lichess)
        fixture.failure = .denied
        active.lookup(query, in: library)
        await active.work?.value
        #expect(active.connected && active.notice != nil)
        fixture.failure = .unauthorized
        active.lookup(query, in: library)
        await active.work?.value
        #expect(!active.connected && fixture.saved.isEmpty && !session().connected)
    }
}
