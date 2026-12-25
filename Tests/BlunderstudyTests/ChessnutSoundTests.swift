import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

/// Protocol and session simulations only. No scan or physical write.
struct ChessnutSoundTests {
    private let opponent = SparringOpponent.maia(elo: 1500)
    private let forced = "k6R/b1K5/8/8/8/8/8/8 b - - 0 1"

    @Test func nativeOneShotAndAnonymousConnectionConsent() {
        #expect(ChessnutProtocol.beep == Data([11, 4, 3, 232, 0, 200]))
        for name in ["Chessnut Pro", "Chessnut Air_1234"] {
            var sound = ChessnutSound(name: name, withoutResponse: true)
            sound.setEnabled(true)
            sound.confirm(heard: true)
            #expect(sound.state == .untested)
            sound.test { false }
            #expect(sound.state == .untested && sound.busy)
            sound.confirm(heard: true)
            #expect(sound.state == .untested && sound.busy)
            sound.test { true }
            #expect(sound.state == .confirming && !sound.busy)
            sound.test { Issue.record("Duplicate test"); return true }
            sound.confirm(heard: false)
            #expect(sound.state == .untested)
            sound.test { true }
            sound.confirm(heard: true)
            #expect(sound.state == .enabled)
            sound.setEnabled(false)
            #expect(sound.state == .muted)
            sound.confirm(heard: true)
            #expect(sound.state == .muted)
            sound.setEnabled(true)
            #expect(sound.state == .enabled)
            sound = ChessnutSound(name: name, withoutResponse: true)
            #expect(sound.state == .untested)
        }
    }

    @Test func onlyConfirmedBoardsRestoreTheirOwnChoice() throws {
        let suite = "ChessnutSoundTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        func connect(_ id: UUID, name: String = "Chessnut Pro", writable: Bool = true) -> ChessnutSound {
            ChessnutSound(name: name, withoutResponse: writable, boardID: id, defaults: defaults)
        }

        var sound = connect(first)
        sound.setEnabled(true)
        sound.test { false }
        sound.confirm(heard: true)
        #expect(connect(first).state == .untested)
        sound.test { true }
        #expect(connect(first).state == .untested)
        sound.confirm(heard: true)
        #expect(connect(first).state == .enabled)
        #expect(connect(first, name: "Chessnut Air").state == .enabled)
        #expect(connect(first, name: "Chessnut Move").state == .unavailable)
        #expect(connect(first, writable: false).state == .unavailable)
        #expect(connect(second).state == .untested)

        var other = connect(second)
        other.test { true }
        other.confirm(heard: true)
        other.setEnabled(false)
        #expect(connect(second).state == .muted)
        #expect(connect(first).state == .enabled)
        other = connect(second)
        other.setEnabled(true)
        #expect(connect(second).state == .enabled)

        let preferences = try #require(defaults.persistentDomain(forName: suite))
        #expect(preferences.count == 2)
        for key in preferences.keys {
            #expect(!key.contains(first.uuidString) && !key.contains(second.uuidString))
            defaults.set("unrecognized", forKey: key)
        }
        #expect(connect(first).state == .untested)
        #expect(connect(second).state == .untested)
    }

    @Test func retestPreservesMuteAndNoSoundRevokesConfirmation() throws {
        let suite = "ChessnutSoundTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        func connect() -> ChessnutSound {
            ChessnutSound(name: "Chessnut Pro", withoutResponse: true, boardID: id, defaults: defaults)
        }

        var sound = connect()
        sound.test { true }
        sound.confirm(heard: true)
        sound = connect()
        sound.test { false }
        #expect(sound.busy && sound.state == .enabled)
        sound.setEnabled(false)
        sound.test { true }
        #expect(!sound.busy && sound.state == .confirming && sound.keepMuted)
        sound.confirm(heard: true)
        #expect(connect().state == .muted)
        sound.setEnabled(true)
        sound.test { true }
        #expect(sound.state == .confirming && !sound.keepMuted)
        sound.confirm(heard: false)
        #expect(connect().state == .untested)
    }

    @MainActor @Test func unsupportedOrDisconnectedIsSilent() {
        for var sound in [ChessnutSound(name: "Chessnut Pro", withoutResponse: false),
                          ChessnutSound(name: "Chessnut Move", withoutResponse: true),
                          ChessnutSound()] {
            sound.test { Issue.record("Unsupported command"); return true }
            sound.confirm(heard: true)
            sound.setEnabled(true)
            #expect(sound.state == .unavailable)
        }
        let board = ChessnutConnection()
        board.testBuzzer()
        board.alertCheck()
        #expect(!board.checkAlertsEnabled && board.sound.state == .unavailable)
    }

    @Test func rematchRetainsStudyPrivacyAndResetsSoundHistory() throws {
        let start = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: opponent)
        game.localOnly = true
        game.setBoard(.linked)
        game.onSparringCheck = {}
        let mate = try #require(start.parse("Rh8#"))
        game.play(mate)
        let first = try game.completedGame()
        #expect(first.requiresLocalAnalysis && first.game.tags["SparringCheckAlerts"] == "yes")
        game.newGame()
        game.setBoard(.screen)
        game.startGame()
        game.play(mate)
        let second = try game.completedGame()
        #expect(second.requiresLocalAnalysis && second.game.tags["SparringCheckAlerts"] == "no")
    }

    @Test func playerCheckDoesNotRepeatOnUndoOrSetup() throws {
        let start = try Position(fen: forced)
        var game = try LocalGame(line: LabLine(start: start), side: .black, opponent: opponent, chessnut: true)
        var count = 0
        game.onSparringCheck = { count += 1 }
        game.setBoard(.linked)
        game.startGame()
        #expect(start.inCheck && count == 0 && start.legalMoves.count == 1)
        let block = try #require(start.parse("Bb8+"))
        game.play(block)
        game.play(block)
        #expect(count == 1 && game.tree.position.inCheck)
        game.play(try #require(game.tree.position.parse("Kd8")), replyTo: game.revision)
        #expect(count == 1)
        game.restart()
        game.setBoard(.disconnected)
        game.setBoard(.linked)
        #expect(count == 1)
        game.setBoard(.screen)
        game.play(block)
        #expect(count == 1)
    }

    @Test func timedOpponentCheckPrecedesCopyAndIgnoresStaleRepliesAndDuplicates() throws {
        let start = try Position(fen: forced)
        let block = try #require(start.parse("Bb8+"))
        let control = try #require(SparringTimeControl(base: 10, increment: 0))
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: opponent,
                                 control: control, chessnut: true, now: .zero)
        var count = 0
        game.onSparringCheck = { count += 1 }
        var sync = ChessnutSync()
        let initial = try #require(ChessnutPlacement(pieces: Array(start.pieces)))
        sync.immediateReading(initial, game: &game, at: .zero)
        let stale = game.revision
        game.startGame(at: .zero)
        game.play(block, replyTo: stale, at: .seconds(1))
        #expect(count == 0)
        game.play(block, replyTo: game.revision, at: .seconds(2))
        #expect(count == 1 && game.boardLink == .waiting && game.clock?.paused == true)
        let copy = try #require(ChessnutPlacement(pieces: Array(start.playing(block).pieces)))
        for reading in [copy, copy, nil, copy] {
            sync.immediateReading(reading, game: &game, at: .seconds(6))
        }
        #expect(count == 1 && game.boardLink == .linked && game.clock?.paused == false)
    }

    @Test func timedPhysicalMateBeepsOnceAndFlagWinsAtDeadline() throws {
        let start = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        let initial = try #require(ChessnutPlacement(pieces: Array(start.pieces)))
        let mate = try #require(start.parse("Rh8#"))
        let final = try #require(ChessnutPlacement(pieces: Array(start.playing(mate).pieces)))
        let control = try #require(SparringTimeControl(base: 10, increment: 0))
        for arrival in [9, 10] {
            var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: opponent,
                                     control: control, chessnut: true, now: .zero)
            var count = 0
            game.onSparringCheck = { count += 1 }
            var sync = ChessnutSync()
            sync.immediateReading(initial, game: &game, at: .zero)
            game.startGame(at: .zero)
            var lifted = Array(start.pieces)
            lifted[7] = " "
            let lift = try #require(ChessnutPlacement(pieces: lifted))
            for reading in [lift, initial, final, final] {
                sync.immediateReading(reading, game: &game, at: .seconds(arrival))
            }
            #expect(game.finished && count == (arrival == 9 ? 1 : 0))
            #expect((game.clock?.flagged == .white) == (arrival == 10))
            let record = try game.completedGame()
            #expect(record.game.tags["SparringCheckAlerts"] == (arrival == 9 ? "yes" : "no"))
            #expect(record.game.tags["SparringAssisted"] == "no")
        }
    }
}
