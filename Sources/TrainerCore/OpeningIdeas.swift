import Foundation

enum OpeningIdeas {
    /// The last move is the one being explained. Earlier moves identify the
    /// position, so another move order can reach the same lesson.
    static let entries: [(line: String, text: String)] = [
        ("e4", "e4 gives the bishop on f1 a path to c4 or b5. The pawn also controls d5 and f5."),
        ("d4", "d4 puts a pawn in the center with the queen behind it. It also frees the bishop on c1."),
        ("c4", "c4 controls d5 from the flank. White can still choose how far to advance the d-pawn."),
        ("Nf3", "Nf3 controls d4 and e5 without moving a pawn. The knight also clears g1 for castling."),

        ("e4 e5", "e5 challenges White for control of the center. From e5 the pawn covers d4 and f4."),
        ("e4 e5 Nf3", "Nf3 develops the knight with an attack on the undefended pawn on e5."),
        ("e4 e5 Nf3 Nc6", "Nc6 protects e5 while developing a knight. The knight and the e5 pawn both control d4."),
        ("e4 e5 Nf3 Nc6 Bc4", "Bc4 aims at f7, a pawn defended only by the king. White has also cleared the way to castle kingside."),
        ("e4 e5 Nf3 Nc6 Bc4 Bc5", "Bc5 targets f2 and joins the knight on c6 and the pawn on e5 in controlling d4."),
        ("e4 e5 Nf3 Nc6 Bc4 Bc5 c3", "c3 prepares to support a pawn on d4. It also takes c3 away from the knight on b1."),
        ("e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6", "Nf6 attacks e4 while White’s pawn on c3 supports a future d4. Black can now castle kingside."),
        ("e4 e5 Nf3 Nc6 Bc4 Nf6", "Nf6 attacks e4 and keeps the bishop on f8 free to develop to c5 or e7."),
        ("e4 e5 Nf3 Nc6 Bb5", "Bb5 attacks the knight defending e5. The pawn on d7 still stands between that knight and the king."),

        ("d4 d5", "d5 controls e4 and opens the diagonal from c8 to h3 for Black’s bishop."),
        ("d4 d5 c4", "c4 challenges the pawn on d5. If Black takes on c4, the d-pawn stops controlling e4."),
        ("d4 d5 c4 e6", "e6 supports d5 and opens a diagonal for the bishop on f8. The bishop on c8 now has less room."),
        ("d4 d5 c4 e6 Nc3", "Nc3 adds a second attacker to d5 and supports a future e4."),

        ("e4 c5", "c5 contests d4 with a flank pawn. An exchange on d4 can give Black a half-open c-file."),
        ("e4 e6", "e6 prepares to challenge e4 with d5. Black would then have a pawn ready to recapture on d5."),
        ("e4 c6", "c6 prepares to support a pawn on d5. Once the d-pawn advances, the bishop on c8 has a route to f5.")
    ]

    static let byPosition: [Data: [Move: String]] = {
        var index: [Data: [Move: String]] = [:]
        for entry in entries {
            let moves = entry.line.split(separator: " ")
            var board = Position()
            for (ply, token) in moves.enumerated() {
                guard let move = board.parse(String(token)) else { break }
                if ply == moves.count - 1 {
                    index[board.referenceKey, default: [:]][move] = entry.text
                } else {
                    board = board.playing(move)
                }
            }
        }
        return index
    }()
}

extension MoveComment {
    var openingIdea: String? { OpeningIdeas.byPosition[before.referenceKey]?[move] }
}
