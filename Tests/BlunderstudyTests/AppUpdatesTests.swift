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
        for manual in [false, true] {
            await next.check(manual: manual, locked: false, now: now.addingTimeInterval(86_399))
        }
        #expect(calls == 1)
        await next.check(manual: false, locked: false, now: now.addingTimeInterval(86_400))
        #expect(calls == 2)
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
        await Task { await updates.check(manual: false, locked: false) }.value
        #expect(!updates.checking && updates.latest == nil)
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
        await next.check(manual: true, locked: false, now: now.addingTimeInterval(60))
        #expect(calls == 1 && next.notice == nil && next.available == version)
        await next.check(manual: false, locked: false, now: now.addingTimeInterval(86_400))
        #expect(next.notice?.label == "0.11.0")
        next.choose(false)
        #expect(next.notice == nil)
        await next.check(manual: true, locked: false, now: now.addingTimeInterval(172_800))
        #expect(calls == 3 && next.available != nil)
    }
}
