import Testing
import TrainerCore
@testable import Blunderstudy

/// Feed settled placements through the same callback as Core Bluetooth.
/// No discovery, server requests or real game are involved.
@MainActor
struct OnlineSensorTests {
    private let start = Position()

    private func placement(_ position: Position, _ facing: BoardPerspective = .white) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces))).oriented(facing)
    }

    private func reading(_ pieces: [Character]) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: pieces))
    }

    @Test(arguments: BoardPerspective.allCases)
    func setupAndFirstTurnRequireTheExactBoard(_ facing: BoardPerspective) async throws {
        let sensor = OnlineSensor(delay: .zero)
        let report = try #require(sensor.connection.immediateInput)
        let move = try #require(start.parse("e4"))
        let root = try placement(start, facing)
        let after = try placement(start.playing(move), facing)
        var sent = [Move]()
        sensor.match(start, last: nil, submit: nil)
        report(root, .zero)
        #expect(sensor.ready && sensor.orientation == facing)
        report(after, .zero)
        #expect(!sensor.ready)
        sensor.match(start, last: nil) { sent.append($0) }
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(sent.isEmpty)

        report(root, .zero)
        report(after, .zero)
        // A clock-only snapshot must neither cancel this move nor
        // create a new submission opportunity on an old position.
        sensor.match(start, last: nil) { sent.append($0) }
        report(after, .zero)
        await sensor.waitForSettlement()
        sensor.match(start, last: nil) { sent.append($0) }
        report(root, .zero)
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(sent == [move])
    }

    @Test func liftingAPieceDoesNotIndicateWhetherItCanMove() throws {
        let sensor = OnlineSensor(delay: .zero)
        let report = try #require(sensor.connection.immediateInput)
        let root = try placement(start)
        sensor.match(start, last: nil) { _ in Issue.record("A lift is not a move") }
        var prompts = Set<String>()
        for piece in "PBp" {
            var pieces = root.pieces
            let square = try #require(pieces.firstIndex(of: piece))
            pieces[square] = " "
            report(root, .zero)
            report(try reading(pieces), .zero)
            prompts.insert(sensor.instruction)
        }
        #expect(prompts.count == 1)
    }

    @Test func copyMustBeSeenBeforeAReplyCanBeSubmitted() async throws {
        let sensor = OnlineSensor(delay: .zero)
        let report = try #require(sensor.connection.immediateInput)
        let first = try #require(start.parse("e4"))
        let before = start.playing(first)
        let reply = try #require(before.parse("d5"))
        let next = before.playing(reply)
        let capture = try #require(next.parse("exd5"))
        let after = try placement(next.playing(capture))
        var sent = [Move]()
        sensor.match(before, last: first, submit: nil)
        report(try placement(before), .zero)
        report(after, .zero)
        sensor.match(next, last: reply) { sent.append($0) }
        await sensor.waitForSettlement()
        #expect(sent.isEmpty && !sensor.ready)
        report(try placement(before), .zero)
        #expect(sensor.instruction.contains("Copy"))
        report(try placement(next), .zero)
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(sent == [capture])
    }

    @Test func disconnectSuspendRearrangementAndChangedTurnsCancelPendingMoves() async throws {
        let sensor = OnlineSensor(delay: .zero)
        let report = try #require(sensor.connection.immediateInput)
        let move = try #require(start.parse("e4"))
        let root = try placement(start)
        let after = try placement(start.playing(move))
        var sent = [Move]()
        func begin() {
            sensor.match(start, last: nil) { sent.append($0) }
            report(root, .zero)
            report(after, .zero)
        }
        begin()
        report(nil, .zero)
        #expect(sensor.orientation == nil && !sensor.ready)
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(sent.isEmpty)
        report(root.oriented(.black), .zero)
        #expect(sensor.orientation == .black && sensor.ready)
        sensor.disconnect()
        begin()
        sensor.suspend()
        report(root, .zero)
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(sent.isEmpty)
        begin()
        sensor.match(start.playing(move), last: move, submit: nil)
        #expect(sensor.ready)
        begin()
        var lifted = root.pieces
        lifted[move.from] = " "
        report(try reading(lifted), .zero)
        report(root, .zero)
        await sensor.waitForSettlement()
        #expect(sent.isEmpty)
        report(try reading(Array(repeating: " ", count: 64)), .zero)
        report(after, .zero)
        await sensor.waitForSettlement()
        #expect(!sensor.ready && sent.isEmpty)
        begin()
        await sensor.waitForSettlement()
        #expect(sent == [move])
    }

    @Test(arguments: [
        ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "O-O"),
        ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", "exd6"),
        ("8/k1P5/2K5/8/8/8/8/8 w - - 0 1", "c8=N")
    ])
    func completeSpecialMovesOnly(_ fixture: (String, String)) async throws {
        let sensor = OnlineSensor(delay: .zero)
        let report = try #require(sensor.connection.immediateInput)
        let root = try Position(fen: fixture.0)
        let move = try #require(root.parse(fixture.1))
        var sent = [Move]()
        sensor.match(root, last: nil) { sent.append($0) }
        report(try placement(root), .zero)
        if fixture.1 == "O-O" {
            let rook = try #require(root.parse("Rf1"))
            report(try placement(root.playing(rook)), .zero)
        } else if move.promotion != nil {
            var pieces = Array(root.pieces)
            pieces[move.to] = pieces[move.from]
            pieces[move.from] = " "
            report(try reading(pieces), .zero)
        }
        await sensor.waitForSettlement()
        #expect(sent.isEmpty)
        report(try placement(root.playing(move)), .zero)
        await sensor.waitForSettlement()
        #expect(sent == [move])
    }
}
