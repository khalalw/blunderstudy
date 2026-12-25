import Foundation
import TrainerCore

/// Only arm input after the user has matched the exact position for this turn.
/// A reading on connect, takeback, or return from analysis is never itself a move.
struct ChessnutSync {
    enum Action: Equatable {
        case ready
        case play(Move)
        case adjust(Set<Int>, reply: String?)
        case rookFirst
    }

    private var matched: UUID?
    private var session: UUID?
    private(set) var orientation: BoardPerspective?

    mutating func disarm() {
        matched = nil
    }

    /// Update setup readiness before a Start action can run. During play,
    /// only timed moves bypass the usual settling delay.
    mutating func immediateReading(_ raw: ChessnutPlacement?, game: inout LocalGame, at now: Duration) {
        guard game.preparing || game.timed else { return }
        guard let raw else {
            disarm()
            if game.boardLink != .screen { game.setBoard(.disconnected, at: now) }
            return
        }
        switch read(raw, game: game) {
        case .ready: game.setBoard(.linked, at: now)
        case .play(let move):
            if game.timed { game.play(move, at: now) }
        case .adjust, .rookFirst:
            if game.preparing { game.setBoard(.waiting, at: now) }
        }
    }

    mutating func read(_ raw: ChessnutPlacement, game: LocalGame) -> Action {
        let tree = game.tree
        let action = read(raw, position: tree.position, sessionID: game.sessionID, revision: game.boardRevision,
                          accepting: game.myTurn && game.sparring != nil)
        guard case .adjust(let squares, _) = action else { return action }
        let changed = logical(squares)
        // A reply can involve more than two lights, e.g. castling or en passant.
        var reply: String?
        let line = tree.history
        if matched == nil, tree.lastMove != nil, let previous = line.boards.dropLast().last, previous.turn != game.side,
           changed.allSatisfy({ previous.pieces[$0] != tree.position.pieces[$0] }) {
            reply = line.notation(line.moves.count - 1)
        }
        return .adjust(squares, reply: reply)
    }

    private(set) var facing: BoardPerspective = .white
    var armed: Bool { matched != nil }

    /// Rotation is its own inverse. LED addresses and sensor addresses use the same layout.
    func logical(_ squares: Set<Int>) -> Set<Int> {
        facing == .white ? squares : Set(squares.map { 63 - $0 })
    }

    /// Both practice and Sparring compare complete legal successors against an
    /// app-owned board. Only that owner may commit the proposed move.
    mutating func read(_ raw: ChessnutPlacement, position: Position, sessionID: UUID, revision: UUID,
                       accepting: Bool, override: BoardPerspective? = nil) -> Action {
        if session != sessionID {
            session = sessionID
            orientation = override
            disarm()
        }
        if orientation == nil {
            orientation = raw.matchingOrientation(for: position)
        }
        // Guide setup with the closer layout. Partial matches never arm
        // input or release a clock hold.
        if let orientation {
            facing = orientation
        } else {
            let normal = raw.differences(from: position)
            let rotated = raw.oriented(.black).differences(from: position)
            facing = rotated.count < normal.count ? .black : .white
        }
        let placement = raw.oriented(facing)
        let changed = placement.differences(from: position)
        if changed.isEmpty, orientation != nil {
            matched = revision
            return .ready
        }
        if matched != nil, raw.matchingOrientation(for: position) != nil {
            // The expected board is now upside down. Require a fresh match
            // at the locked orientation before accepting a move.
            disarm()
        }
        if matched == revision && accepting {
            if let move = placement.move(from: position) { return .play(move) }
            if placement.isRookFirstCastle(from: position) { return .rookFirst }
        } else {
            matched = nil
        }

        return .adjust(logical(changed), reply: nil)
    }

}
