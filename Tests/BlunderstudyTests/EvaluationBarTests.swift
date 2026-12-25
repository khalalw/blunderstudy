import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct EvaluationBarTests {
    @Test func orientationChangesOnlyTheWhiteEdge() {
        let score = WhiteEvaluation(label: "+1.5", fraction: 0.64)
        let white = EvaluationBar(score: score, side: .white)
        let black = EvaluationBar(score: score, side: .black)
        #expect(white.whiteEdge == .bottom && black.whiteEdge == .top)
        #expect(white.score == black.score)
        #expect(SettingsTopic.matches("evaluation bar") == [.evaluationBar])
    }

    @Test func onlyAnEnabledUnlockedScoreHasAnAccessibleValue() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let score = WhiteEvaluation(label: "−M3", fraction: 0)
        let window = NSWindow(contentRect: CGRect(x: -3800, y: -3800, width: 400, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func value(_ current: WhiteEvaluation?) -> String? {
            let view = Color.clear.evaluationBar(current, side: .black)
                .defaultAppStorage(defaults).environment(OnlinePlay(defaults: defaults))
                .environment(\.accessibilityEnabled, true)
            let host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return (host.accessibilityChildren() ?? []).compactMap { element -> String? in
                return (element as AnyObject).accessibilityLabel?()
            }.first { $0.hasPrefix("White evaluation") }
        }
        #expect(value(score) == nil)
        defaults.set(true, forKey: "evaluationBar")
        #expect(value(score) == "White evaluation −M3")
        #expect(value(nil) == nil)
        defaults.set(true, forKey: "play.browserHandoff")
        #expect(value(score) == nil)
    }
}
