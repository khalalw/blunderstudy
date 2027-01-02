import Foundation
import Testing
@testable import TrainerCore

struct PersonalLessonTests {
    @Test func aShortPersonalSolutionExplainsTheTimingBeforeNamingTheGameMove() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "8/8/1p6/6k1/1P6/P7/8/4K3 b - - 0 1"]

        1...Kf4 2.a4 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let best = ["b6b5"], played = game.moves.map(\.uci)
        let saved = Assessment(best: best[0], bestLine: best, playedLine: played, verdict: "", detail: "",
                               stable: true, grade: .miss,
                               witness: SearchWitness(discovery: best[0], best: best, played: played))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: saved, engine: "Fixture", checked: .distantPast), at: 0, in: item)
        let move = try #require(decision.position.parse(best[0]))
        let answer = Attempt(id: UUID(), exercise: decision.exercise, submitted: .distantPast,
                             uci: best[0], san: "b5", assessment: saved.matchingSolution(move))
        let idea = try #require(PracticeLesson.line(from: decision.position, moves: best))
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]) ==
                "\(idea) In your game, you played Kf4.")
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job],
                                    concise: true) == "\(idea) In your game, you played Kf4.")
        var accepted = saved
        accepted.grade = .sound
        let same = Attempt(id: UUID(), exercise: decision.exercise, submitted: .distantPast,
                           uci: played[0], san: "Kf4", assessment: accepted)
        #expect(PracticeLesson.idea(for: same, decision: decision, analyses: [item.id: job],
                                    showingSolution: true, concise: true) == idea)
    }

    @Test func originalMistakeStaysWithItsGameAndSolution() throws {
        for (pgn, ply, best, alternative) in [
            ("1.f3 e5 2.g4 Qh4# 0-1", 2, "e2e4", "g2g3"),
            ("1.e4 e5 2.Bc4 Nc6 3.Qh5 Nf6 4.Qxf7# 1-0", 5, "g7g6", "d8e7")
        ] {
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: game.positions[ply].turn, imported: .distantPast)
            let exercise = Exercise.game(item.id, ply)
            let decision = try #require(Decision(exercise, library: [item]))
            let played = game.moves[ply...].map(\.uci)
            let original = Assessment(best: best, bestLine: [best], playedLine: played, verdict: "", detail: "",
                                      stable: true, grade: .miss,
                                      witness: SearchWitness(discovery: best, best: [best], played: played))
            var job = GameAnalysis(item)
            try job.record(.init(assessment: original, engine: "Fixture", checked: .distantPast), at: ply, in: item)
            let solution = try #require(decision.position.parse(best))
            var answer = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: best,
                                 san: decision.position.san(solution), assessment: original.matchingSolution(solution))
            let note = try #require(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]))
            #expect(note.contains("In your game, you played \(game.san[ply])"))
            #expect(note.contains(game.san[ply + 1]))
            #expect(PracticeLesson.reportRetry(decision: decision, solution: original,
                                               analyses: [item.id: job]) == note)
            #expect(PracticeLesson.solvedRetry(decision: decision, solution: [best], analyses: [item.id: job]) == note)
            for unrelated in [[played[0]], [alternative], [best, "a1a8"]] {
                #expect(PracticeLesson.solvedRetry(decision: decision, solution: unrelated, analyses: [item.id: job]) == nil)
            }
            #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:])?.contains("In your game") != true)
            let missed = try #require(PracticeLesson.reportRetry(decision: decision, solution: original,
                                                                  analyses: [item.id: job], answer: original))
            #expect(missed == "After \(game.san[ply]), \(game.san[ply + 1]) is checkmate.")
            #expect(!missed.contains("In your game"))
            let miss = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: played[0],
                               san: game.san[ply], assessment: original)
            for solution in [false, true] {
                let feedback = try #require(PracticeLesson.idea(for: miss, decision: decision,
                                                               analyses: [item.id: job],
                                                               showingSolution: solution, concise: true))
                #expect(feedback.hasPrefix("\(missed) \(answer.san) ") && !feedback.contains("In your game"))
                let corrected = try #require(PracticeLesson.idea(for: answer, decision: decision,
                                                                analyses: [item.id: job],
                                                                showingSolution: solution, concise: true))
                #expect(corrected == note)
                if best == "e2e4" {
                    let benefit = "e4 controls d5 and opens a diagonal for the bishop on f1."
                    #expect(feedback == "\(missed) \(benefit)")
                    #expect(corrected == "\(benefit) In your game, you played g4, allowing Qh4#.")
                }
            }
            answer.assessment?.grade = nil
            #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]) == nil)

            let choice = Assessment(best: best, bestLine: [best], playedLine: [alternative], verdict: "", detail: "",
                                    stable: true, grade: .sound)
            let other = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: alternative,
                                san: "", assessment: choice)
            let own = PracticeLesson.idea(for: other, decision: decision, analyses: [item.id: job])
            #expect(PracticeLesson.reportRetry(decision: decision, solution: original,
                                               analyses: [item.id: job], answer: choice) == own)
            #expect(own == PracticeLesson.line(from: decision.position, moves: [alternative]))
        }
    }

    @Test func disputedMaterialMissWithholdsRetryContext() throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3 Nxh5")
        let decision = try #require(Decision(.game(item.id, 4), library: [item]))
        var saved = fixture.search(fixture.neglected, loss: true).assessment
        saved.material = MaterialReview([39], .exposed, "Queen on h5",
                                        example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: saved, engine: "Fixture", checked: .distantPast), at: 4, in: item)
        func lesson() -> String? {
            PracticeLesson.solvedRetry(decision: decision, solution: saved.bestLine, analyses: [item.id: job])
        }
        #expect(lesson()?.contains("In your game") == true)
        job.toggleDispute(4)
        try #require(job.disputed(4))
        #expect(lesson() == nil)
    }

    @Test func takingAQueenComesBeforeAnIncidentalAttackByAnotherPiece() throws {
        let white = try Position(fen: "r1b2r2/ppp1Nppk/6qp/2Q1P2n/3n4/8/P4PPP/R1B1R1K1 w - - 2 19")
        let black = try Position(fen: "r1b1r1k1/p4ppp/8/3N4/2q1p2N/6QP/PPP1nPPK/R1B2R2 b - - 2 19")
        for (board, move) in [(white, "e7g6"), (black, "e2g3")] {
            let note = try #require(PracticeLesson.line(from: board, moves: [move]))
            #expect(note.contains("takes the queen"))
            #expect(!note.contains("fork"))
        }
    }

    @Test func publishedForkNamesTheRookThatIsActuallyTaken() throws {
        let board = try Position(fen: "4r3/1bk2pQp/1p1q4/pP3P1r/P1Pp3P/3P2P1/5R1K/R7 w - - 1 31")
        let note = try #require(PracticeLesson.line(from: board, moves: ["g7f7", "e8e7", "f7h5"]))
        #expect(note.contains("rook on h5") && !note.contains("rook on e8"))
        let trade = try Position(fen: "3k1r2/R7/4p3/4p2p/P2p4/6K1/5PP1/8 w - - 0 35")
        let text = try #require(PracticeLesson.line(from: trade, moves: ["a7a8", "d8e7", "a8f8", "e7f8", "a4a5"]))
        #expect(text.contains("Kxf8 takes back") && !text.contains("wins"))
    }

    @Test func disputeWithholdsPersonalFeedback() throws {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 6)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = game.moves[6...].map(\.uci)
        let proof = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "", detail: "",
                               stable: true, grade: .sound, material: MaterialReview([18], .uncertain, "Knight on c3"),
                               witness: SearchWitness(discovery: line[0], best: line, played: line))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: proof, engine: "Fixture", checked: .distantPast), at: 6, in: item)
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: line[0], san: "Qh5",
                             assessment: proof.matchingSolution(decision.example))
        let full = try #require(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]))
        #expect(full.contains("Qxf7#"))
        answer.assessment = Assessment(best: line[0], bestLine: [line[0]], playedLine: [line[0]],
                                       verdict: "", detail: "", stable: true, grade: .sound)
        let short = PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]) ?? ""
        #expect(!short.contains("Qxf7#") && !short.contains("Nf6"))
        job.toggleDispute(6)
        try #require(job.disputed(6))
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [item.id: job]) == nil)
    }
}
