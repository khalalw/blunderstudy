import Foundation
import Testing
@testable import TrainerCore

struct EndgameCommentTests {
    @Test func changeUsesChildPerspectiveAndRequiresAProvenAlternative() {
        func note(_ root: EndgameOutcome, _ played: EndgameOutcome, _ other: EndgameOutcome?) -> String? {
            let comparison = EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                                          reviewed: .distantPast, checked: .distantPast, before: root,
                                          best: other, played: played)
            return comparison.resultChange(played: "Ke4", alternative: "Kd4")
        }
        #expect(note(.draw, .win, .draw) == "Ke4 turns a draw into a loss. Kd4 was better because it keeps the draw.")
        #expect(note(.win, .draw, .loss) == "Ke4 turns a win into a draw. Kd4 was better because it keeps the win.")
        #expect(note(.win, .win, nil) == "Ke4 turns a win into a loss.")
        #expect(note(.win, .draw, .draw) == "Ke4 turns a win into a draw.")
        #expect(note(.win, .loss, .draw) == nil)
        #expect(note(.draw, .draw, .win) == nil)
        #expect(note(.win, .claimableDraw, .loss) == nil)
        #expect(note(.fiftyMoveDraw, .win, .draw) == nil)
    }

    @Test func promotionCanStalemateTheOpponentOrLeaveAReply() throws {
        for (fen, queen, rook) in [
            ("8/k1P5/2K5/8/8/8/8/8 w - - 0 1", "c7c8q", "c7c8r"),
            ("8/8/8/8/8/2k5/K1p5/8 b - - 0 1", "c2c1q", "c2c1r")
        ] {
            let position = try Position(fen: fen)
            let text = try #require(PracticeLesson.line(from: position, moves: [queen]))
            #expect(text.contains("stalemate"))
            #expect(PracticeLesson.line(from: position, moves: [rook])?.contains("stalemate") == false)
        }
    }
}
