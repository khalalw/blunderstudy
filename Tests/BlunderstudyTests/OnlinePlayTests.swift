import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import TrainerCore
@testable import Blunderstudy

/// Drive only the provider boundary. There is no network, login or personal library.
private final class BoardServiceFixture: OnlineService {
    struct State: Sendable {
        var account = "synthetic"
        var accountChecks = 0
        var accountError: LichessBoardError?
        var active: [String] = []
        var checked: [String] = []
        var offline = false
        var connected: (@Sendable () -> Void)?
        var starts: AsyncThrowingStream<String, Error>.Continuation?
        var games: [String] = []
        var frames: AsyncThrowingStream<LichessBoardUpdate, Error>.Continuation?
        var seeks: [String] = []
        var cancelled = false
        var posts: [String] = []
    }

    let state = Mutex(State())
    var snapshot: State { state.withLock { $0 } }

    func account() async throws -> String {
        state.withLock { $0.accountChecks += 1 }
        if let error = snapshot.accountError { throw error }
        return snapshot.account
    }

    func playing() async throws -> [String] {
        if snapshot.offline { throw LichessBoardError.offline }
        return snapshot.active
    }

    func stillPlaying(_ id: String) async throws -> Bool {
        state.withLock { $0.checked.append(id) }
        if snapshot.offline { throw LichessBoardError.offline }
        return snapshot.active.contains(id)
    }

    func starts(onConnected: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        let (stream, sink) = AsyncThrowingStream<String, Error>.makeStream()
        state.withLock {
            $0.connected = onConnected
            $0.starts = sink
        }
        return stream
    }

    func seek(_ clock: LichessRapid, rated: Bool) async throws {
        state.withLock { $0.seeks.append("\(clock.label) \(rated)") }
        defer { state.withLock { $0.cancelled = Task.isCancelled } }
        try await Task.sleep(for: .seconds(60))
    }

    func game(_ id: String) -> AsyncThrowingStream<LichessBoardUpdate, Error> {
        let (stream, sink) = AsyncThrowingStream<LichessBoardUpdate, Error>.makeStream()
        state.withLock {
            $0.games.append(id)
            $0.frames = sink
        }
        return stream
    }

    func move(_ uci: String, game id: String) async throws {
        state.withLock { $0.posts.append("\(id) \(uci)") }
    }

    func resign(_ id: String) async throws { state.withLock { $0.posts.append("\(id) resign") } }
    func abort(_ id: String) async throws { state.withLock { $0.posts.append("\(id) abort") } }
}

@MainActor
private final class BoardLoginFixture: LichessLogin, LichessCredentialStore {
    enum Failure: Error { case denied }
    var grants: [UUID: LichessGrant] = [:]
    var denied = false
    var pauseSave = false
    var pauseRemoval = false
    var pending: CheckedContinuation<Void, Never>?
    var signIns = 0
    var loads = 0
    var writes = 0
    var revocations = 0

    func signIn() async throws -> LichessGrant {
        signIns += 1
        return LichessGrant(token: "example_only", expiresAt: .now.addingTimeInterval(3600))
    }

    func cancel() {}

    func revoke(_ token: String) async throws {
        revocations += 1
        if denied { throw LichessBoardError.offline }
    }

    func load(_ id: UUID) async throws -> LichessGrant? {
        loads += 1
        if denied { throw Failure.denied }
        return grants[id]
    }

    func save(_ grant: LichessGrant, id: UUID) async throws {
        if denied { throw Failure.denied }
        if pauseSave {
            pauseSave = false
            // Simulate a Keychain call that completes despite task cancellation.
            await withCheckedContinuation { pending = $0 }
        }
        grants[id] = grant
        writes += 1
    }

    func remove(_ id: UUID) async throws {
        if denied { throw Failure.denied }
        if pauseRemoval { await withCheckedContinuation { pending = $0 } }
        grants[id] = nil
    }
}

@MainActor
struct OnlinePlayTests {
    private let server = BoardServiceFixture()
    private let login = BoardLoginFixture()
    private let suite = "OnlinePlayTests." + UUID().uuidString

    private func session(_ body: @MainActor (OnlinePlay, UserDefaults) async throws -> Void) async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let play = OnlinePlay(defaults: defaults)
        defer {
            play.suspend()
            defaults.removePersistentDomain(forName: suite)
        }
        play.authenticate(server)
        #expect(play.locked)
        try await body(play, defaults)
    }

    private func until(_ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            try #require(ContinuousClock.now < deadline, sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func frame(_ moves: String, full: Bool = false, status: String = "started") -> LichessBoardUpdate {
        LichessBoardUpdate(whiteID: full ? "synthetic" : nil, blackID: full ? "other" : nil,
                           moves: moves, status: status, winner: status == "resign" ? "black" : nil,
                           wtime: 600_000, btime: 600_000, winc: 0, binc: 0)
    }

    private func withLogin(_ body: @MainActor (OnlinePlay, @MainActor () -> OnlinePlay) async throws -> Void) async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        func launch() -> OnlinePlay {
            OnlinePlay(defaults: defaults, store: login, login: login, makeClient: { [server] _ in server })
        }
        let play = launch()
        defer {
            play.suspend()
            defaults.removePersistentDomain(forName: suite)
        }
        play.signIn()
        try await body(play, launch)
    }

    @Test func rememberedLoginChecksTheAccountOnlyWhenPlayOpens() async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch && play.hasSavedLogin }
            let next = launch()
            #expect(!next.locked && next.account == nil && next.hasSavedLogin)
            #expect(login.loads == 0 && server.snapshot.accountChecks == 1)
            next.restoreIfNeeded()
            next.restoreIfNeeded()
            try await until { next.canSearch }
            #expect(next.account == "synthetic" && login.signIns == 1 && login.loads == 1)
            #expect(server.snapshot.accountChecks == 2 && server.snapshot.seeks.isEmpty && server.snapshot.posts.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func expiredOrRejectedLoginIsForgotten(expired: Bool) async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch && play.hasSavedLogin }
            if expired {
                login.grants = login.grants.mapValues { LichessGrant(token: $0.token, expiresAt: .distantPast) }
            } else {
                server.state.withLock { $0.accountError = .unauthorized }
            }
            let next = launch()
            next.restoreIfNeeded()
            try await until { !next.locked && !next.hasSavedLogin && login.grants.isEmpty }
            #expect(next.account == nil && server.snapshot.accountChecks == (expired ? 1 : 2))
        }
    }

    @Test(arguments: [false, true])
    func temporaryOutageOrDeniedReadCanRetryWithoutTheBrowser(denied: Bool) async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch && play.hasSavedLogin }
            login.denied = denied
            if !denied { server.state.withLock { $0.accountError = .offline } }
            let next = launch()
            next.restoreIfNeeded()
            try await until { login.loads == 1 && !next.locked }
            next.restoreIfNeeded() // Remounting the lobby must not prompt again.
            #expect(next.account == nil && next.hasSavedLogin)
            #expect(!next.locked && login.loads == 1)
            login.denied = false
            server.state.withLock { $0.accountError = nil }
            next.retryRestore()
            try await until { next.canSearch }
            #expect(next.account == "synthetic" && login.signIns == 1)
        }
    }

    @Test(arguments: [LichessBoardError.unauthorized, .unsupported])
    func streamErrorsKeepTheGameLockedAndOnlyForgetInvalidAccess(_ error: LichessBoardError) async throws {
        server.state.withLock { $0.active = ["test0008"] }
        try await withLogin { play, launch in
            try await until { server.snapshot.frames != nil }
            server.snapshot.frames?.finish(throwing: error)
            try await until { play.phase == .interrupted }
            let revoked = error == .unauthorized
            let next = launch()
            #expect(play.locked && next.locked && next.gameID == "test0008")
            #expect((play.account == nil) == revoked)
            #expect(next.hasSavedLogin == !revoked)
            if revoked { try await until { login.grants.isEmpty } }
            else { #expect(login.grants.count == 1) }
        }
    }

    @Test func failedSaveKeepsTheCurrentSessionUsable() async throws {
        login.denied = true
        try await withLogin { play, launch in
            try await until { play.canSearch }
            #expect(play.loginWarning != nil && !play.hasSavedLogin && !launch().hasSavedLogin)
        }
    }

    @Test func cancelledRestoreWaitsForManualRetryAndForgettingDoesNotNeedTheBrowser() async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch }
            let next = launch()
            next.restoreIfNeeded()
            next.cancelLogin()
            next.restoreIfNeeded()
            #expect(next.phase == .lobby && next.hasSavedLogin)
            login.pauseRemoval = true
            next.signOut()
            try await until { login.pending != nil }
            #expect(!launch().hasSavedLogin && next.phase == .signingOut)
            login.pending?.resume()
            login.pending = nil
            try await until { !next.locked }
            #expect(next.account == nil && login.grants.isEmpty && login.revocations == 0)
            #expect(login.signIns == 1 && server.snapshot.accountChecks == 1)
        }
    }

    @Test func lateSaveAfterSuspensionCannotReplaceANewerLogin() async throws {
        login.pauseSave = true
        try await withLogin { play, launch in
            try await until { login.pending != nil }
            defer { login.pending?.resume() }
            play.suspend()
            let next = launch()
            next.signIn()
            try await until { next.canSearch && next.hasSavedLogin }
            let current = Set(login.grants.keys)
            login.pending?.resume()
            login.pending = nil
            try await until { login.writes == 2 && Set(login.grants.keys) == current }
            let restored = launch()
            restored.restoreIfNeeded()
            try await until { restored.canSearch }
            #expect(login.signIns == 2)
        }
    }

    @Test func rememberedLoginCannotClearAnotherPlayersGame() async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch && play.hasSavedLogin }
            server.state.withLock { $0.active = ["test0007"] }
            play.recover()
            try await until { server.snapshot.frames != nil }
            play.suspend()
            server.state.withLock { $0.account = "different" }
            let next = launch()
            defer { next.suspend() }
            next.restoreIfNeeded()
            try await until { server.snapshot.accountChecks == 2 && next.phase == .interrupted }
            #expect(next.locked && next.account == nil && launch().gameID == "test0007")
            #expect(server.snapshot.checked.isEmpty && server.snapshot.games == ["test0007"])
            server.state.withLock { $0.account = "synthetic" }
            next.signIn()
            try await until { server.snapshot.games.count == 2 }
            #expect(next.locked && server.snapshot.checked == ["test0007"])
        }
    }

    @Test(arguments: [false, true])
    func signOutSurvivesRelaunchEvenWhenRemovalAndRevocationFail(denied: Bool) async throws {
        try await withLogin { play, launch in
            try await until { play.canSearch && play.hasSavedLogin }
            login.denied = denied
            play.signOut()
            try await until { login.revocations == 1 && !play.locked }
            #expect(!play.hasSavedLogin && play.account == nil && login.grants.isEmpty == !denied)
            if denied { #expect(play.notice != nil || play.loginWarning != nil) }
            login.denied = false
            let next = launch()
            next.restoreIfNeeded()
            #expect(!next.locked && !next.hasSavedLogin && next.account == nil)
            #expect(login.loads == 0 && server.snapshot.accountChecks == 1)
        }
    }

    @Test func previousBrowserGameRequiresConfirmationOnlyOnce() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "play.browserHandoff")
        let play = OnlinePlay(defaults: defaults)
        #expect(play.phase == .legacyReturn && play.locked && !play.canSearch)
        play.suspend()
        let restored = OnlinePlay(defaults: defaults)
        #expect(restored.phase == .legacyReturn && restored.locked)
        restored.confirmPreviousGameEnded()
        #expect(restored.phase == .lobby && !restored.locked)
        #expect(defaults.object(forKey: "play.browserHandoff") == nil)
        #expect(!OnlinePlay(defaults: defaults).locked)
    }

    @Test func previousGameConfirmationCannotDismissLichessRecovery() async throws {
        server.state.withLock { $0.active = ["test0006"] }
        try await session { play, defaults in
            try await until { server.snapshot.frames != nil }
            play.suspend()
            defaults.set(true, forKey: "play.browserHandoff")
            let restored = OnlinePlay(defaults: defaults)
            restored.confirmPreviousGameEnded()
            #expect(restored.phase == .interrupted && restored.locked)
            #expect(OnlinePlay(defaults: defaults).gameID == "test0006")
        }
    }

    @Test func changingCustomBasePreservesTheNearestRapidIncrement() throws {
        let play = OnlinePlay(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(play.clock == .fifteen)
        play.preset = nil
        #expect(play.clock == .tenFive)
        play.customBase = 720
        #expect(play.clock.label == "12+5")
        play.customBase = 90
        #expect(play.clock.label == "1:30+10")
        play.customBase = 1440
        #expect(play.clock.label == "24+1")
        play.customBase = 1500
        #expect(play.clock.label == "24+1")
        play.preset = .ten
        #expect(play.clock == .ten)
        play.preset = nil
        #expect(play.clock.label == "24+1")
    }

    @Test(arguments: [true, false])
    func seekUsesChosenClockAndRatingBeforeConnecting(custom: Bool) async throws {
        try await session { play, _ in
            play.preset = custom ? nil : .tenFive
            play.customClock = try #require(LichessRapid(baseSeconds: 90, increment: 15))
            play.rated = custom
            try await until { play.canSearch }
            play.search()
            play.preset = .fifteen
            play.rated.toggle()
            try await until { server.snapshot.starts != nil }
            server.snapshot.connected?()
            try await until { !server.snapshot.seeks.isEmpty }
            #expect(server.snapshot.seeks == [custom ? "1:30+15 true" : "10+5 false"])
        }
    }

    @Test func deferredUpdateWaitsForProviderConfirmationBeforeShowingInstallOnQuit() async throws {
        server.state.withLock { $0.active = ["test0009"] }
        try await session { play, defaults in
            let library = Library(preferences: defaults)
            library.useTemporaryLibrary()
            let updates = AppUpdates(defaults: defaults)
            try await until { server.snapshot.frames != nil }
            let frames = try #require(server.snapshot.frames)
            frames.yield(frame("e2e4 e7e5", full: true))
            try await until { play.phase == .playing }

            #expect(!updates.shouldRelaunch(online: play, library: library))
            #expect(!updates.showsInstallOnQuit(online: play))
            play.send(.resign)
            try await until { server.snapshot.posts == ["test0009 resign"] }
            #expect(!updates.showsInstallOnQuit(online: play))

            frames.yield(frame("e2e4 e7e5", status: "resign"))
            try await until { play.phase == .finished }
            #expect(updates.showsInstallOnQuit(online: play))
            #expect(updates.shouldRelaunch(online: play, library: library))
        }
    }

    @Test func pairedSearchFollowsOnlyOnceAndWaitsForServerConfirmation() async throws {
        try await session { play, defaults in
            try await until { play.canSearch }
            #expect(play.account == "synthetic")
            play.preset = .ten
            play.rated = true
            play.search()
            play.search()
            try await until { server.snapshot.starts != nil }
            #expect(server.snapshot.seeks.isEmpty)
            let events = server.snapshot
            events.connected?()
            events.connected?()
            try await until { !server.snapshot.seeks.isEmpty }
            events.starts?.yield("test0001")
            events.starts?.yield("test0002")
            try await until { server.snapshot.frames != nil && server.snapshot.cancelled }
            #expect(server.snapshot.seeks == ["10+0 true"])
            #expect(server.snapshot.games == ["test0001"])
            let frames = try #require(server.snapshot.frames)
            frames.yield(frame("", full: true))
            try await until { play.phase == .playing }

            let move = try #require(Position().parse("e4"))
            play.send(.move(move, .chessnut))
            #expect(play.game?.pending == nil)
            play.send(.move(move, .screen))
            play.send(.move(move, .screen))
            play.send(.abort)
            try await until { !server.snapshot.posts.isEmpty }
            frames.yield(frame(""))
            try await until { play.game?.update == frame("") }
            #expect(play.game?.moves == [])
            #expect(play.game?.pending == .move(move, .screen))
            frames.yield(frame("e2e4"))
            frames.yield(frame("e2e4"))
            frames.yield(frame("e2e4 e7e5"))
            try await until { play.game?.moves.count == 2 }
            #expect(play.game?.input == .screen)
            play.send(.resign)
            play.send(.resign)
            try await until { server.snapshot.posts.count >= 2 }
            #expect(play.locked && OnlinePlay(defaults: defaults).locked)
            #expect(server.snapshot.posts == ["test0001 e2e4", "test0001 resign"])
            frames.yield(frame("e2e4 e7e5", status: "resign"))
            frames.yield(frame("e2e4 e7e5 g1f3"))
            try await until { play.phase == .finished }
            #expect(!play.locked && !OnlinePlay(defaults: defaults).locked)
            #expect(play.game?.moves.count == 2 && play.game?.result == "0-1")
            try await checkFinishedGameTabs(play, defaults: defaults)
            play.reset()
            #expect(play.canSearch && !play.rated && play.game == nil)
        }
    }

    private func checkFinishedGameTabs(_ play: OnlinePlay, defaults: UserDefaults) async throws {
        _ = NSApplication.shared
        let library = Library(preferences: defaults)
        library.useTemporaryLibrary()
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        for mode in PlayDestination.allCases {
            let host = NSHostingView(rootView:
                PlayView(library: library, page: .constant(.play), destination: .constant(mode))
                    .defaultAppStorage(defaults).environment(play).environment(LocalEngine(preferences: defaults))
                    .environment(\.accessibilityEnabled, true))
            host.sizingOptions = []
            window.contentView = host
            let action = mode == .lab ? "Start endgame" : mode == .sparring ? "Start game" : "Back to Play"
            try await host.waitForUI { whyNotControl(action, in: host) != nil }
            let square: String = switch mode {
            case .sparring: "e2, White Pawn"
            case .lab: "c3, White Rook"
            case .lichess: "e4, White Pawn"
            }
            #expect(whyNotControl(square, in: host) != nil)
            #expect(play.phase == .finished && play.game?.moves.count == 2)
        }
    }

    @Test func chessnutTenFiveWaitsForSetupAndUsesTheServerClock() async throws {
        try await session { play, _ in
            try await until { play.canSearch }
            play.preset = .tenFive
            play.setChessnut(true)
            play.search()
            #expect(!play.canSearch && play.phase == .lobby)
            let report = try #require(play.sensor.connection.immediateInput)
            let root = try #require(ChessnutPlacement(pieces: Array(Position().pieces)))
            report(root, .zero)
            try #require(play.canSearch)
            play.search()
            try await until { server.snapshot.starts != nil }
            server.snapshot.connected?()
            try await until { !server.snapshot.seeks.isEmpty }
            #expect(server.snapshot.seeks == ["10+5 false"])
            server.snapshot.starts?.yield("test0010")
            try await until { server.snapshot.frames != nil }
            server.snapshot.frames?.yield(LichessBoardUpdate(
                whiteID: "synthetic", blackID: "other", moves: "", status: "started",
                wtime: 600_000, btime: 600_000, winc: 5_000, binc: 5_000))
            try await until { play.phase == .playing }
            let update = try #require(play.game?.update)
            #expect(play.sensor.ready && server.snapshot.posts.isEmpty)
            #expect(OnlineClockReading.increment(update, for: .white) == "+\(5.0.formatted())s per move")
        }
    }

    @Test func createdToStartedArmsTheAlreadyMatchedPhysicalBoard() async throws {
        server.state.withLock { $0.active = ["test0005"] }
        try await session { play, _ in
            try await until { server.snapshot.frames != nil }
            let frames = try #require(server.snapshot.frames)
            let report = try #require(play.sensor.connection.immediateInput)
            let start = Position()
            let e4 = try #require(start.parse("e4"))
            let root = try #require(ChessnutPlacement(pieces: Array(start.pieces)))
            let after = try #require(ChessnutPlacement(pieces: Array(start.playing(e4).pieces)))
            play.setChessnut(true)
            frames.yield(frame("", full: true, status: "created"))
            try await until { play.game?.update?.status == "created" }
            report(root, .zero)
            report(after, .zero)
            await play.sensor.waitForSettlement()
            report(root, .zero)
            #expect(play.sensor.ready && play.game?.pending == nil && server.snapshot.posts.isEmpty)
            frames.yield(frame(""))
            try await until { play.game?.myTurn == true }
            report(after, .zero)
            report(after, .zero)
            await play.sensor.waitForSettlement()
            try #require(play.game?.pending == .move(e4, .chessnut))
            try await until { !server.snapshot.posts.isEmpty }
            frames.yield(frame("e2e4"))
            try await until { play.game?.moves.count == 1 }
            #expect(play.game?.input == .chessnut)
            #expect(server.snapshot.posts == ["test0005 e2e4"])
        }
    }

    @Test(arguments: [false, true])
    func interruptedBeforePostingASeekDoesNotLockRelaunch(preflightFails: Bool) async throws {
        try await session { play, defaults in
            try await until { play.canSearch }
            server.state.withLock { $0.offline = preflightFails }
            play.search()
            if preflightFails {
                try await until { play.notice != nil }
                #expect(server.snapshot.starts == nil)
            } else {
                try await until { server.snapshot.starts != nil }
                #expect(!OnlinePlay(defaults: defaults).locked)
                play.suspend()
                server.snapshot.connected?()
                await Task.yield()
            }
            #expect(server.snapshot.seeks.isEmpty)
            #expect(!OnlinePlay(defaults: defaults).locked)
        }
    }

    @Test(arguments: [false, true])
    func cancelledSeekReconcilesPossiblePairingAndIgnoresStaleEvents(paired: Bool) async throws {
        try await session { play, defaults in
            try await until { play.canSearch }
            play.search()
            try await until { server.snapshot.starts != nil }
            let events = server.snapshot
            events.connected?()
            try await until { !server.snapshot.seeks.isEmpty }
            play.cancelSearch()
            #expect(play.locked && OnlinePlay(defaults: defaults).locked)
            if paired { server.state.withLock { $0.active = ["test0003"] } }
            events.connected?()
            events.starts?.yield("obsolete")
            try await until { server.snapshot.cancelled && (paired ? server.snapshot.frames != nil : play.canSearch) }
            #expect(server.snapshot.seeks == ["15+10 false"])
            #expect(server.snapshot.games == (paired ? ["test0003"] : []))
            #expect(play.locked == paired)
            #expect(OnlinePlay(defaults: defaults).locked == paired)
        }
    }

    @Test func suspensionInvalidatesQueuedCommandAndResumeRequiresOriginalAccount() async throws {
        server.state.withLock { $0.active = ["test0004"] }
        try await session { play, defaults in
            try await until { server.snapshot.frames != nil }
            let old = try #require(server.snapshot.frames)
            old.yield(frame("", full: true))
            try await until { play.phase == .playing }
            play.send(.abort)
            #expect(play.game?.pending == .abort)
            // No main actor suspension between queueing the POST and losing this session.
            play.suspend()
            old.yield(frame("e2e4", status: "resign"))
            play.signOut()
            play.reset()
            #expect(play.locked && play.phase == .interrupted)
            let resumed = OnlinePlay(defaults: defaults)
            defer { resumed.suspend() }
            #expect(resumed.locked && resumed.gameID == "test0004" && resumed.game == nil)
            server.state.withLock { $0.account = "different" }
            resumed.authenticate(server)
            try await until { resumed.phase == .interrupted }
            #expect(resumed.account == nil && server.snapshot.checked.isEmpty)
            server.state.withLock {
                $0.account = "synthetic"
                $0.offline = true
            }
            resumed.authenticate(server)
            try await until { resumed.phase == .interrupted }
            #expect(resumed.locked && OnlinePlay(defaults: defaults).locked)
            server.state.withLock { $0.offline = false }
            resumed.recover()
            try await until { server.snapshot.games.count == 2 }
            server.snapshot.frames?.yield(frame("e2e4", full: true))
            try await until { resumed.phase == .playing }
            #expect(resumed.game?.input == nil && resumed.game?.moves.count == 1)
            #expect(server.snapshot.posts.isEmpty && server.snapshot.seeks.isEmpty)
            #expect(play.phase == .interrupted && play.game?.moves == [])
            resumed.suspend()
            server.state.withLock { $0.active = [] }
            resumed.recover()
            try await until { resumed.canSearch }
            #expect(server.snapshot.checked == Array(repeating: "test0004", count: 3))
            #expect(!OnlinePlay(defaults: defaults).locked)
        }
    }
}
