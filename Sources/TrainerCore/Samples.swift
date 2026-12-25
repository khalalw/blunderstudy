/// Authored positions for offline practice. Each example illustrates one choice.
/// Neither the move nor its explanation is a grading rule.
public struct Sample: Sendable, Identifiable {
    public let id: String
    public let fen: String
    public let example: String
    public let note: String

    public static let all: [Sample] = [
        Sample(
            id: "sample-01",
            fen: "r1bqk2r/2ppbppp/p1n2n2/1p2p3/B3P3/5N2/PPPP1PPP/RNBQR1K1 w kq - 0 7",
            example: "a4b3",
            note: "Bb3 steps out of the b5 pawn’s reach and puts the bishop on the diagonal to f7."
        ),
        Sample(
            id: "sample-02",
            fen: "8/pp6/2p2k2/8/8/2P4K/PP6/8 b - - 2 38",
            example: "f6e5",
            note: "Ke5 brings the king closer to the queenside pawns. After Kg3, Ke4 keeps White’s king from reaching f3."
        ),
        Sample(
            id: "sample-03",
            fen: "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26",
            example: "d5e7",
            note: "Ne7+ escapes the c6 pawn and forks king and queen. After Kh8, Nxc8 trades the knight for the queen."
        ),
        Sample(
            id: "sample-04",
            fen: "2r3k1/pp3ppp/2p5/8/1b3B2/2P5/PP3PPP/4R1K1 b - - 0 31",
            example: "b4f8",
            note: "Bf8 saves the bishop from the c3 pawn and guards e7 against a rook invasion."
        ),
        Sample(
            id: "sample-05",
            fen: "rn1qk2r/pp2bppp/2p1pn2/3p1b2/8/3P1NP1/PPPNPPBP/R1BQ1RK1 w kq - 2 7",
            example: "c2c4",
            note: "c4 challenges the d5 pawn. If Black takes on c4, the knight on d2 can recapture and attack e5."
        ),
        Sample(
            id: "sample-06",
            fen: "4r1k1/ppp2pp1/7p/8/4P3/8/PPP2PPP/3R2K1 b - - 1 28",
            example: "e8e4",
            note: "Rxe4 takes the unguarded pawn. Check the back rank first. After Rd8+, the king can escape to h7."
        ),
        Sample(
            id: "sample-07",
            fen: "8/pp3k2/5ppp/4p3/4P3/2P2P2/PP4PP/6K1 w - - 2 27",
            example: "g1f2",
            note: "Kf2 starts the trip toward the center. From e3 the king can support e4 while the extra queenside pawn stays in reserve."
        ),
        Sample(
            id: "sample-08",
            fen: "r1b1kb1r/pp3ppp/1qn1p3/3pPn2/N2P4/5N2/PP2BPPP/R1BQK2R b KQkq - 4 9",
            example: "b6a5",
            note: "Qa5+ moves the queen out of the knight’s reach. The check runs through b4, c3 and d2 to the uncastled king."
        ),
        Sample(
            id: "sample-09",
            fen: "6k1/5ppp/8/2r5/8/8/5PPP/4R1K1 w - - 2 32",
            example: "e1e8",
            note: "Re8 is mate. Black’s own pawns close every exit on the seventh rank, and the rook on c5 cannot get between e8 and g8."
        ),
        Sample(
            id: "sample-10",
            fen: "r1bq1rk1/bpp2pp1/p1np1n1p/4p3/4P3/1BPP1N2/PP3PPP/R1BQRNK1 b - - 1 10",
            example: "c8e6",
            note: "Be6 develops the last bishop and offers an exchange. After Bxe6, the f7 pawn can recapture and help control d5."
        ),
        Sample(
            id: "sample-11",
            fen: "8/k1P5/2K5/8/8/8/8/8 w - - 1 54",
            example: "c7c8r",
            note: "A rook on c8 leaves a6 open. After Ka6, Ra8 is mate. A queen would also cover a6 and cause stalemate."
        ),
        Sample(
            id: "sample-12",
            fen: "r1bq1rk1/pp3ppp/2n1pn2/2pp4/1bPP4/P1NBPN2/1P3PPP/R1BQ1RK1 b - - 0 8",
            example: "b4c3",
            note: "Bxc3 exchanges the attacked bishop for a knight. After bxc3, White has doubled c-pawns but gains a second pawn supporting d4."
        ),
    ]
}
