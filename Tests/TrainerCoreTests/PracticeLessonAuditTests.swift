import Foundation
import Testing
@testable import TrainerCore

struct PracticeLessonAuditTests {
    /// Treat each authored position as a completed synthetic game so that
    /// sample notes cannot substitute for an explanation. No library access.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHECK_PRACTICE_LESSONS"] == "1"))
    func countMissExplanations() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let worker = EngineWorker()
        var concrete = 0, generic = 0
        for sample in Sample.all {
            let board = try Position(fen: sample.fen)
            let example = try #require(board.parse(sample.example))
            let text = """
            [SetUp "1"]
            [FEN "\(sample.fen)"]

            \(board.san(example)) 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let item = LibraryGame(game: game, side: board.turn, imported: .distantPast)
            let exercise = Exercise.game(item.id, 0)
            let decision = try #require(Decision(exercise, library: [item]))
            for move in board.legalMoves.sorted(by: { $0.uci < $1.uci }).prefix(8) {
                let result = try await EngineAnalysis.grade(executable: engine, initialFEN: sample.fen,
                                                            prefix: [], move: move.uci, refresh: true, worker: worker)
                guard result.stable, result.grade == .miss else { continue }
                try #require(decision.validate(result, for: move))
                let answer = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: move.uci,
                                     san: board.san(move), assessment: result)
                if PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) == nil {
                    generic += 1
                } else {
                    concrete += 1
                }
            }
        }
        try #require(concrete + generic > 0)
        print("concrete=\(concrete) generic=\(generic)")
    }
}
