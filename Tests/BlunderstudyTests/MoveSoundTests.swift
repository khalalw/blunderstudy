import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor @Suite(.serialized)
struct MoveSoundTests {
    @Test func bundledEffectsDecodeWithoutPlayback() throws {
        #expect(SettingsTopic.matches("move sounds") == [.moveSounds])
        for sound in MoveSound.allCases {
            let file = try #require(sound.resource)
            let sample = try #require(NSSound(contentsOf: file, byReference: false))
            #expect(sample.duration > 0 && sample.duration < 0.25)
        }
    }

    @Test func onlyLegalSingleStepsProduceEffects() throws {
        for (fen, notation, expected) in [
            (Position().fen, "e2e4", MoveSound.move),
            ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", "e5d6", .capture),
            ("4k3/8/8/8/8/8/8/4K2R w K - 0 2", "e1g1", .castle)
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.parse(notation))
            let from = ReplayFrame(position: board, ply: 0, lastMove: nil)
            let to = ReplayFrame(position: board.playing(move), ply: 1, lastMove: move)
            let jump = ReplayFrame(position: to.position, ply: 3, lastMove: move)
            #expect(MoveSound.effect(from: from, to: to, in: .sparring) == expected)
            #expect(MoveSound.effect(from: to, to: from, in: .sparring) == nil)
            #expect(MoveSound.effect(from: to, to: from, in: .replay) == expected)
            #expect(MoveSound.effect(from: from, to: jump, in: .analysis) == nil)
            #expect(MoveSound.effect(from: from, to: from, in: .replay) == nil)
        }
    }

    @Test func silentByDefaultAndDuringPracticeCaptureOrOnlinePlay() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let start = Position()
        let move = try #require(start.parse("e4"))
        let window = NSWindow(contentRect: CGRect(x: -3800, y: -3800, width: 440, height: 440),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func step(_ context: MoveSound.Context?, covered: Bool = false) -> [MoveSound] {
            var effects = [MoveSound]()
            let play = OnlinePlay(defaults: defaults)
            func board(_ ply: Int) -> some View {
                ChessBoard(position: ply == 0 ? start : start.playing(move), side: .white,
                           highlight: ply == 0 ? nil : move, replayPly: ply, sound: context)
                    .defaultAppStorage(defaults).environment(play)
                    .environment(\.playMoveSound, { effects.append($0) })
                    .disabled(covered)
            }
            let host = NSHostingView(rootView: board(0))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            #expect(effects.isEmpty)
            for ply in [1, 1] {
                host.rootView = board(ply)
                host.layoutSubtreeIfNeeded()
            }
            return effects
        }
        #expect(step(.replay).isEmpty)
        defaults.set(true, forKey: "moveSounds")
        #expect(step(nil).isEmpty)
        #expect(step(.analysis, covered: true).isEmpty)
        #expect(step(.replay) == [.move])
        #expect(step(.analysis) == [.move])
        #expect(step(.sparring) == [.move])
        defaults.set(true, forKey: "play.browserHandoff")
        #expect(step(.replay).isEmpty)
    }
}
