import Foundation
import Testing
@testable import TrainerCore

struct SimilarDecisionsTests {
    private func game(_ rook: String, _ played: String, clock: String = "600", opponent: String = "Oak",
                      verified: Bool = true) throws -> (LibraryGame, GameAnalysis) {
        let pgn = """
        [White "Student"]
        [Black "\(opponent)"]
        [TimeControl "\(clock)"]
        [SetUp "1"]
        [FEN "6k1/5ppp/8/8/8/8/5PPP/\(rook) w - - 0 1"]

        1.\(played) 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let best = try #require(game.positions[0].legalMoves.first { game.positions[0].isMatingLine([$0.uci]) }).uci
        let actual = game.moves[0].uci
        let outcome = best == actual ? 2000 : 1000
        let assessment = Assessment(best: best, bestLine: [best], playedLine: [actual], verdict: "", detail: "",
                                    stable: true, grade: best == actual ? .sound : .miss,
                                    witness: verified ? SearchWitness(discovery: best, best: [best], played: [actual]) : nil,
                                    scores: MatchedScores(earlyBest: 2000, earlyPlayed: outcome, best: 2000, played: outcome, agreed: true))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 0, in: item)
        return (item, job)
    }

    @Test func mixesDifferentGamesButProtectsEveryScheduledOrReservedBoard() throws {
        let pairs = try [game("3R2K1", "h3"), game("R5K1", "Ra8#"), game("2R3K1", "Rc3"),
                         game("1R4K1", "Rb8#", clock: "180"), game("4R1K1", "Re8#", verified: false),
                         game("R5K1", "Ra8#", opponent: "Ash")]
        let games = pairs.map(\.0)
        let jobs = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, $0.1) })
        let ids = games.map { Exercise.game($0.id, 0) }
        var practice = Practice()
        let now = Date.now
        func select() -> SimilarDecisions? {
            practice.similarDecisions(to: ids[0], games: games, analyses: jobs, now: now)
        }
        // Two games share the same starting position.
        // Protect both copies, even when the scheduled copy is already due.
        let matched = try #require(select())
        #expect(matched.title == "Checkmate" && matched.referenceSkill == .mate)
        #expect(matched.others.count == 2 && matched.sound == 1)
        #expect(matched.first.grade == .miss && matched.first.idea.contains("Rd8#"))
        #expect(Set(matched.others.map(\.grade)) == [.miss, .sound])
        practice.scheduleReview(ids[5], days: 1, now: now.addingTimeInterval(-172800))
        #expect(select()?.others.map(\.id) == [ids[2]])
        practice.reservations = [ids[2]: now.addingTimeInterval(10)]
        #expect(select() == nil)
        practice.reservations = nil
        practice.toggleFinding(.skill(.mate), at: ids[2])
        #expect(select() == nil)
        practice.toggleFinding(.skill(.mate), at: ids[2])
        practice.start(items: [ids[0], ids[2]], minutes: 5, games: games, analyses: jobs)
        #expect(select() == nil && practice.attempts.isEmpty)
        practice.active = nil
        practice.toggleFinding(.skill(.mate), at: ids[0])
        #expect(select() == nil)
        #expect(!matched.current(matched.first, games: games.indexed, analyses: jobs, practice: practice))
    }

    @Test func boardFactsRequireTheActualCaptureAndAnOpenFile() throws {
        func observation(_ fen: String, _ move: String, _ theme: DecisionTheme, ep: String = "-") throws -> String? {
            let pgn = """
            [SetUp "1"]
            [FEN "\(fen) w - \(ep) 0 1"]

            1.\(move) 1-0
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            let best = game.moves[0]
            let result = Assessment(best: best.uci, bestLine: [best.uci], playedLine: [best.uci], verdict: "",
                                    detail: "", stable: true, grade: .sound)
            return theme.observation(GameMoment(item: item, ply: 0), best: best, result: result)
        }
        let file = "6k1/p4ppp/8/8/8/8/P4PPP/R5K1"
        #expect(try observation(file, "Rd1", .openFile)?.contains("open d-file") == true)
        #expect(try observation(file, "Rf1", .openFile) == nil)
        let ep = "8/4k3/8/3pP3/4K3/8/6P1/8"
        for theme in [DecisionTheme.checkingCapture, .inCheck] {
            #expect(try observation(ep, "exd6+", theme, ep: "d6")?.contains("pawn en passant") == true)
        }
        let check = "6k1/5p1p/8/8/6p1/8/5P1P/3R2K1"
        #expect(try observation(check, "Rd8+", .checkingCapture) == nil)
        #expect(try observation(check, "Rd3", .checkingCapture) == nil)
        #expect(try observation("6k1/5p1p/8/8/3R2p1/8/5P1P/6K1", "Rxg4+", .checkingCapture)?.contains("a pawn with check") == true)
    }

    @Test func publishedTagAloneCannotSupplyAReferenceComparison() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("examples.sqlite"))
        let row = PuzzleRow(id: "Queen", fen: "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1",
                            moves: ["a4a3", "e6g8", "f8g8", "h6f7"], rating: 1100, themes: "mate",
                            url: "", digest: String(repeating: "a", count: 64), row: 1)
        let example = try #require(try row.publishedExample())
        try await store.cache(example)
        let history = try ReferenceExposure(games: [], practice: Practice())
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                       range: 1000...1600, requiringProof: true) == nil)
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .all, range: 1000...1600) != nil)
    }
}
