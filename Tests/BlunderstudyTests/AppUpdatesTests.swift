import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct AppUpdatesTests {
    private let identifier = "io.github.khalalw.blunderstudy"
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func simulated(_ request: URLRequest, tag: String = "v0.10.0", status: Int = 200,
                           draft: Bool = false, prerelease: Bool = false) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        #expect(url.absoluteString == "https://api.github.com/repos/khalalw/blunderstudy/releases/latest")
        #expect(request.httpMethod == "GET")
        #expect(request.allHTTPHeaderFields == ["User-Agent": blunderstudyUserAgent])
        #expect(request.httpBody == nil)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease, "html_url": "https://example.invalid/download"
        ])
        return (data, response)
    }

    @Test func versionsAndSettingsSearch() {
        #expect(AppVersion("v0.1.0") == AppVersion("0.1.0"))
        for tag in ["", "v", "v.1.0", "0.2", "0.2.", "0..2", "1.2.3.4", "1.+2.3", "-1.2.3", "V1.2.3",
                    "0.2.0-rc1", "0.2.0 ", "0.2.0/../", "1.2.3?x", "１.2.3", "999999999999999999999.1.1"] {
            #expect(AppVersion(tag) == nil)
        }
        #expect(SettingsTopic.matches("updates").first == .updates)
        #expect(SettingsTopic.matches("Check for new versions once a day") == [.updates])
        #expect(SettingsTopic.updates.pane == .resources)
    }

    @Test(arguments: ["0.9.0", "v0.8.1", "v0.10.0", "1.0.0", "0.9.1"])
    func stableReleases(tag: String) async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.9.0") {
            try simulated($0, tag: tag)
        }
        updates.choose(true)
        await updates.check(manual: false, locked: false)
        #expect(updates.latest != nil)
        if ["0.9.0", "v0.8.1"].contains(tag) {
            #expect(updates.available == nil)
        } else {
            let available = try #require(updates.notice)
            #expect(available.page.absoluteString == "https://github.com/khalalw/blunderstudy/releases/tag/\(tag)")
            #expect(!available.label.hasPrefix("v"))
        }
    }

    @Test(arguments: ["offline", "404", "403", "429", "draft", "prerelease", "badTag"])
    func failuresWaitAcrossLaunches(failure: String) async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calls = 0
        let fetch: AppUpdates.Fetch = { request in
            calls += 1
            if failure == "offline" { throw URLError(.notConnectedToInternet) }
            return try simulated(request, tag: failure == "badTag" ? "0.2.0-beta" : "v0.2.0",
                                 status: Int(failure) ?? 200, draft: failure == "draft", prerelease: failure == "prerelease")
        }
        let first = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0", fetch: fetch)
        first.choose(true)
        await first.check(manual: false, locked: false, now: now)
        #expect(first.latest == nil && first.notice == nil)
        let next = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0", fetch: fetch)
        await next.check(manual: false, locked: false, now: now.addingTimeInterval(86_399))
        #expect(calls == 1)
        await next.check(manual: false, locked: false, now: now.addingTimeInterval(86_400))
        #expect(calls == 2)
    }

    @Test(arguments: [false, true])
    func manualRefreshAfterAnHourResetsDailyTimer(offline: Bool) async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calls = 0
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0") { request in
            calls += 1
            if calls == 1 && offline { throw URLError(.notConnectedToInternet) }
            return try simulated(request, tag: calls == 1 ? "0.1.0" : "0.2.0")
        }
        updates.choose(true)
        let first = await updates.check(manual: false, locked: false, now: now)
        #expect(first == (offline ? .failed : .upToDate))
        let later = now.addingTimeInterval(3600)
        let result = await updates.check(manual: true, locked: false, now: later)
        let newer = try #require(AppVersion("0.2.0"))
        #expect(result == .newer(newer) && updates.notice == newer && calls == 2)
        await updates.check(manual: false, locked: false, now: later.addingTimeInterval(86_399))
        #expect(calls == 2)
        await updates.check(manual: false, locked: false, now: later.addingTimeInterval(86_400))
        #expect(calls == 3)
    }

    @Test func repeatedClicksReuseOnlyTheLastMinuteAndFailuresKeepTheNotice() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calls = 0
        let fetch: AppUpdates.Fetch = { request in
            calls += 1
            if calls > 1 { throw URLError(.notConnectedToInternet) }
            return try simulated(request, tag: "0.2.0")
        }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0", fetch: fetch)
        updates.choose(true)
        let first = await updates.check(manual: true, locked: false, now: now)
        let second = await updates.check(manual: true, locked: false, now: now.addingTimeInterval(59))
        let known = try #require(updates.notice)
        #expect(first == .newer(known) && second == first && calls == 1)
        updates.manualRequest = UUID()
        updates.manualResult = await updates.check(manual: true, locked: false, now: now.addingTimeInterval(60))
        #expect(calls == 2 && updates.manualResult == .failed && updates.notice == known)
        let reopened = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0", fetch: fetch)
        let last = await reopened.check(manual: true, locked: false, now: now.addingTimeInterval(61))
        #expect(last == .failed && calls == 2 && reopened.notice == known)
    }

    @Test func manualCheckWaitsForPendingReplyAndKeepsKnownVersion() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calls = 0
        var reply: CheckedContinuation<Void, Never>?
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0") { request in
            calls += 1
            if calls == 2 { await withCheckedContinuation { reply = $0 } }
            return try simulated(request, tag: calls == 1 ? "0.2.0" : "0.1.0")
        }
        updates.choose(true)
        await updates.check(manual: false, locked: false, now: now)
        let tomorrow = now.addingTimeInterval(86_400)
        let automatic = Task { await updates.check(manual: false, locked: false, now: tomorrow) }
        let deadline = ContinuousClock.now + .seconds(2)
        while reply == nil && ContinuousClock.now < deadline { await Task.yield() }
        let pending = try #require(reply)
        updates.manualRequest = UUID()
        #expect(updates.checking && updates.notice?.label == "0.2.0")
        Task { pending.resume() }
        let manual = await updates.check(manual: true, locked: false, now: tomorrow)
        #expect(manual == .upToDate && calls == 2 && updates.notice == nil)
        #expect(await automatic.value == manual)
    }

    @Test func cancellationDiscardsLateReplies() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.1.0") { request in
            withUnsafeCurrentTask { $0?.cancel() }
            return try simulated(request)
        }
        updates.choose(true)
        let result = await Task { await updates.check(manual: false, locked: false) }.value
        #expect(result == .failed && !updates.checking && updates.latest == nil)
    }

    @Test func manualInstallerRequiresAPublicVersionAndAChoice() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.8.1")
        updates.installer = {}
        #expect(updates.showUpdate == nil)
        updates.choose(false)
        #expect(updates.showUpdate != nil)
        updates.installer = nil
        #expect(updates.showUpdate == nil)

        for (bundle, version) in [("private.test", "0.8.1"), (identifier, "invalid")] {
            let unsupported = AppUpdates(defaults: defaults, identifier: bundle, version: version)
            unsupported.installer = {}
            #expect(unsupported.showUpdate == nil)
        }
    }

    @Test func pendingImportDefersRelaunchWithoutRepeatingTheTodayOffer() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.9.0") {
            try simulated($0)
        }
        updates.choose(true)
        await updates.check(manual: false, locked: false)
        let version = try #require(updates.notice)
        let online = OnlinePlay(defaults: defaults)
        let library = Library(preferences: defaults)
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        library.pending = ImportBatch(game: game, existing: [])
        #expect(!updates.shouldRelaunch(online: online, library: library))
        #expect(updates.showsInstallOnQuit(online: online) && updates.notice == nil)
        updates.dismissInstallOnQuit()
        #expect(!updates.showsInstallOnQuit(online: online) && updates.notice == nil)
        #expect(!updates.shouldRelaunch(online: online, library: library))
        #expect(updates.showsInstallOnQuit(online: online))
        updates.skip(version)
        #expect(!updates.showsInstallOnQuit(online: online) && updates.notice == nil)
    }

    @Test func choiceBuildLockAndSkipping() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var calls = 0
        let fetch: AppUpdates.Fetch = { request in
            calls += 1
            return try simulated(request, tag: calls == 1 ? "v0.10.0" : "0.11.0")
        }
        let updates = AppUpdates(defaults: defaults, identifier: identifier, version: "0.9.0", fetch: fetch)
        for manual in [false, true] { await updates.check(manual: manual, locked: false, now: now) }
        updates.choose(false)
        await updates.check(manual: false, locked: false, now: now)
        updates.choose(true)
        for manual in [false, true] { await updates.check(manual: manual, locked: true, now: now) }
        let other = AppUpdates(defaults: defaults, identifier: "private.test", version: "0.9.0", fetch: fetch)
        await other.check(manual: false, locked: false, now: now)
        #expect(calls == 0)
        await updates.check(manual: false, locked: false, now: now)
        let version = try #require(updates.notice)
        updates.skip(version)
        let next = AppUpdates(defaults: defaults, identifier: identifier, version: "0.9.0", fetch: fetch)
        await next.check(manual: true, locked: false, now: now.addingTimeInterval(59))
        #expect(calls == 1 && next.notice == nil && next.available == version)
        await next.check(manual: false, locked: false, now: now.addingTimeInterval(86_400))
        #expect(next.notice?.label == "0.11.0")
        next.choose(false)
        #expect(next.notice == nil)
        await next.check(manual: true, locked: false, now: now.addingTimeInterval(172_800))
        #expect(calls == 3 && next.available != nil)
    }
}
