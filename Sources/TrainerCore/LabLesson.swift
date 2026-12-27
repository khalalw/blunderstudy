import Foundation

/// A second move from the same probe. Missing children never count as failed moves.
struct LabComparison: Codable, Sendable, Equatable {
    let uci: String?
    let outcome: LabOutcome?
    let wins: Int?
    let holds: Int?

    init(_ options: LabChoices, board: Position, played: Move) {
        let complete = options.results.count == board.legalMoves.count
        wins = complete ? options.results.values.filter { $0 == .win }.count : nil
        holds = complete ? options.results.values.filter { $0 != .loss }.count : nil
        let other: Move?
        if let best = options.best, options.results[played] != options.results[best] {
            other = best
        } else {
            // Prefer a concrete trap, especially promoting the same pawn to another piece.
            func order(_ move: Move) -> (Int, Int, Int, String) {
                let cost = options.results[move] == options.results[played] ? 1 : 0
                let related = move.from != played.from ? 2 : move.to == played.to ? 0 : 1
                return (cost, related, move.promotion == "q" ? 0 : 1, move.uci)
            }
            other = options.results.keys.filter { $0 != played }.min { order($0) < order($1) }
        }
        uci = other?.uci
        outcome = other.flatMap { options.results[$0] }
    }
}

public struct LabLesson: Sendable {
    public struct Example: Sendable {
        public let move: Move
        public let position: Position
        public let notation: String
        public let outcome: LabOutcome
        public let title: String
        public let detail: String

        init(board: Position, move: Move, outcome: LabOutcome) {
            self.move = move
            self.outcome = outcome
            notation = board.san(move)
            position = board.playing(move)
            (title, detail) = Self.explain(board, move, position)
        }

        static func opposition(before: Position, move: Move, after: Position) -> Int? {
            guard before.pieces[move.from].uppercased() == "K",
                  let king = after.pieces.firstIndex(of: before.turn == .white ? "k" : "K"),
                  after.pieces.allSatisfy({ " KkPp".contains($0) }) else { return nil }
            let dx = abs(king % 8 - move.to % 8), dy = abs(king / 8 - move.to / 8)
            let middle = (king + move.to) / 2
            return ((dx == 2 && dy == 0) || (dy == 2 && dx == 0)) && after.pieces[middle] == " " ? middle : nil
        }

        // Describe observable changes separately from the outcome. Geometry alone
        // cannot establish that a particular feature caused the win or draw.
        private static func explain(_ before: Position, _ move: Move, _ after: Position) -> (String, String) {
            let replies = after.legalMoves
            if replies.isEmpty {
                return after.inCheck
                    ? ("Checkmate", "The king is in check and there is no legal escape.")
                    : ("Stalemate", "The king is safe but the other side has no legal move. Even a material advantage cannot win here.")
            }
            if after.deadMaterial {
                return ("Insufficient material", "Neither side has enough material left to give mate.")
            }
            let to = squareName(move.to)
            let piece = before.pieces[move.from].uppercased()
            let capture = before.pieces[move.to] != " "
            if let reply = replies.first(where: { $0.to == move.to && $0.promotion == nil }),
               !after.playing(reply).legalMoves.contains(where: { $0.to == move.to }) {
                return ("Exposed piece", "After \(after.san(reply)) you cannot recapture on \(to). Check which pieces protect the destination before you move.")
            }
            if move.promotion != nil {
                if replies.count == 1, let reply = replies.first {
                    return ("Promotion", "The new piece on \(to) leaves \(after.san(reply)) as the only legal reply. Compare what happens if you cover that escape too.")
                }
                let count = replies.count
                return ("Promotion", "The new piece on \(to) leaves \(count) legal replies. Compare the promotion choices for stalemate.")
            }
            if piece == "K", let king = after.pieces.firstIndex(of: before.turn == .white ? "k" : "K") {
                let dx = abs(king % 8 - move.to % 8), dy = abs(king / 8 - move.to / 8)
                if let middle = opposition(before: before, move: move, after: after) {
                    return ("Direct opposition", "The kings face each other across \(squareName(middle)). Neither can step there. The other side must move its king or spend a pawn move.")
                }
                let pawn: Character = before.turn == .white ? "P" : "p"
                if let target = after.pieces.indices.first(where: {
                    after.pieces[$0] == pawn && adjacent(move.to, $0) && !adjacent(move.from, $0)
                }) {
                    return ("King support", "From \(to) your king now protects the pawn on \(squareName(target)). The opposing king cannot take it while that protection holds.")
                }
                if after.pieces.allSatisfy({ " KkPp".contains($0) }),
                   let target = after.pieces.firstIndex(of: before.turn == .white ? "p" : "P"),
                   move.to == target + (before.turn == .white ? -8 : 8) {
                    return ("Blockade", "Your king stands directly in front of the pawn on \(squareName(target)). It cannot advance until the square clears.")
                }
                let enemyPawn: Character = before.turn == .white ? "p" : "P"
                if let target = after.pieces.indices.first(where: {
                    after.pieces[$0] == enemyPawn && adjacent(move.to, $0) && !adjacent(move.from, $0)
                }) {
                    return ("King activity", "From \(to) your king now attacks the pawn on \(squareName(target)). Check whether the other king can defend it without giving ground.")
                }
                let distance = max(dx, dy)
                if distance < max(abs(king % 8 - move.from % 8), abs(king / 8 - move.from / 8)) {
                    return ("King activity", "Your king moved closer to the king on \(squareName(king)). From \(to) it controls the neighboring squares, even those it cannot enter.")
                }
            }
            if piece == "P" && !capture {
                let steps = before.turn == .white ? 7 - move.to / 8 : move.to / 8
                return ("Pawn advance", "The pawn on \(to) is \(steps == 1 ? "one rank" : "\(steps) ranks") from promotion. Check whether its path is protected.")
            }
            if after.pieces.filter({ $0 != " " && $0.isUppercase == (after.turn == .white) }).count == 1 {
                let escapes = replies.map { squareName($0.to) }.sorted().joined(separator: ", ")
                return ("King confinement", "The lone king can move only to \(escapes). Count its escape squares before tightening the net.")
            }
            if capture {
                return ("Simplification", "Taking on \(to) removes a piece from the board. Compare the result after the capture with the result of keeping the tension.")
            }
            if after.inCheck {
                return ("Check", "Your opponent must answer the check. There \(replies.count == 1 ? "is one legal reply" : "are \(replies.count) legal replies").")
            }
            let controlled = after.pieces.indices.filter {
                !before.attacked($0, by: before.turn) && after.attacked($0, by: before.turn)
            }.map(squareName)
            if !controlled.isEmpty {
                return ("Square control", "New squares under your control include \(controlled.prefix(4).joined(separator: ", ")). Check which routes are now closed to the opposing king.")
            }
            return ("Piece activity", "From \(to) your piece leaves the opponent \(replies.count == 1 ? "one legal reply" : "\(replies.count) legal replies").")
        }

        private static func adjacent(_ a: Int, _ b: Int) -> Bool {
            max(abs(a % 8 - b % 8), abs(a / 8 - b / 8)) == 1
        }
    }

    public let played: Example
    public let alternative: Example?
    public let exact: Bool
    public let scope: String?

    public init?(_ decision: LabDecision, in line: LabLine) {
        guard line.moves.indices.contains(decision.ply), let before = decision.before,
              let after = decision.after else { return nil }
        let board = line.boards[decision.ply]
        let move = line.moves[decision.ply]
        played = Example(board: board, move: move, outcome: after)
        exact = decision.exact
        let comparison = decision.comparison
        if let token = comparison?.uci ?? decision.best, let other = board.parse(token), other != move {
            alternative = Example(board: board, move: other, outcome: comparison?.outcome ?? before)
        } else {
            alternative = nil
        }
        if before != .loss, let count = before == .win ? comparison?.wins : comparison?.holds {
            let total = board.legalMoves.count
            let verb = before == .win ? (count == 1 ? "wins" : "win") : (count == 1 ? "avoids losing" : "avoid losing")
            scope = total == 1 ? "Only one legal move." : "\(count) of \(total) legal moves \(verb)."
        } else {
            scope = nil
        }
    }
}
