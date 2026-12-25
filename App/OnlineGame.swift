import Foundation
import TrainerCore

/// Only server events advance this line. No analysis board, guessed reply,
/// local adjudication, move recommendation or premove exists in this mode.
struct OnlineGame {
    let id: String
    let account: String
    private(set) var side: BoardPerspective?
    private(set) var opponent = ""
    private(set) var position = Position()
    private(set) var moves = [Move]()
    private var castlePlies = Set<Int>()
    private(set) var lastSAN: String?
    private(set) var update: LichessBoardUpdate?
    private(set) var received = Duration.zero
    private(set) var input: LichessBoardInput?
    private var unknownInput = false

    enum Command: Equatable {
        case move(Move, LichessBoardInput)
        case resign, abort
    }

    private(set) var pending: Command?
    var myTurn: Bool { update?.status == "started" && position.turn == side && pending == nil }
    var finished: Bool {
        guard let update else { return false }
        return update.status != "started" && update.status != "created"
    }
    var result: String? {
        guard let update, finished, !moves.isEmpty, !["aborted","noStart","unknownFinish"].contains(update.status)
        else { return nil }
        switch update.winner {
        case "white": return "1-0"
        case "black": return "0-1"
        default: return "1/2-1/2"
        }
    }

    init(id: String, account: String) {
        self.id = id
        self.account = account
    }

    mutating func request(_ command: Command) -> Bool {
        guard pending == nil, update?.status == "started" else { return false }
        switch command {
        case .move(let move, _):
            guard myTurn, position.legalMoves.contains(move) else { return false }
        case .abort: guard moves.count < 2 else { return false }
        case .resign: guard moves.count >= 2 else { return false }
        }
        pending = command
        return true
    }

    mutating func receive(_ frame: LichessBoardUpdate, at now: Duration) throws {
        guard !finished, frame.validStatus, !(update?.status == "started" && frame.status == "created")
        else { throw LichessBoardError.invalid }
        var next = self
        let snapshot = frame.whiteID != nil || frame.blackID != nil
        if snapshot {
            guard let white = frame.whiteID, let black = frame.blackID, white != black,
                  white == account || black == account else { throw LichessBoardError.invalid }
            let player: BoardPerspective = white == account ? .white : .black
            let other = white == account ? black : white
            guard side == nil || (side == player && opponent == other) else { throw LichessBoardError.invalid }
            next.side = player
            next.opponent = other
        } else if side == nil { throw LichessBoardError.invalid }

        let list = frame.moves.split(separator: " ")
        guard list.count >= moves.count, list.count <= 2048 else { throw LichessBoardError.invalid }
        for (ply, token) in list.enumerated() {
            let uci = String(token)
            if ply < moves.count {
                guard moves[ply].uci == uci || (castlePlies.contains(ply) && Self.castles[uci] == moves[ply].uci) else {
                    throw LichessBoardError.invalid
                }
                continue
            }
            let before = next.position
            // The Board stream can encode a castle as king-to-rook.
            let move = before.legalMoves.first { $0.uci == uci } ?? Self.castles[uci].flatMap { castle in
                before.legalMoves.first { $0.uci == castle && before.pieces[$0.from].lowercased() == "k" }
            }
            guard let move else { throw LichessBoardError.invalid }
            if abs(move.from - move.to) == 2, before.pieces[move.from].lowercased() == "k" {
                next.castlePlies.insert(ply)
            }
            if before.turn == next.side {
                if case .move(let proposed, let source) = next.pending, proposed == move, !next.unknownInput {
                    next.input = next.input == nil || next.input == source ? source : .mixed
                } else {
                    // A replay after a relaunch or a move in another client
                    // cannot be attributed to this screen or physical board.
                    next.unknownInput = true
                    next.input = nil
                }
            }
            if case .move = next.pending { next.pending = nil }
            next.lastSAN = before.san(move)
            next.position = before.playing(move)
            next.moves.append(move)
        }
        if snapshot || next.moves.count != moves.count || frame != update { next.received = now }
        next.update = frame
        if snapshot || next.finished { next.pending = nil }
        self = next
    }

    private static let castles = ["e1h1":"e1g1", "e1a1":"e1c1", "e8h8":"e8g8", "e8a8":"e8c8"]

    func remaining(_ color: BoardPerspective, at now: Duration) -> Int {
        guard let update else { return 0 }
        let value = color == .white ? update.wtime : update.btime
        guard update.status == "started", moves.count >= 2, position.turn == color else { return value }
        return max(0, value - elapsed(at: now))
    }

    func firstMove(at now: Duration) -> Int? {
        guard !finished, let limit = update?.expirationMS else { return nil }
        return max(0, limit - elapsed(at: now))
    }

    private func elapsed(at now: Duration) -> Int {
        let delta = max(Duration.zero, now - received).components
        return Int(delta.seconds) * 1000 + Int(delta.attoseconds / 1_000_000_000_000_000)
    }
}
