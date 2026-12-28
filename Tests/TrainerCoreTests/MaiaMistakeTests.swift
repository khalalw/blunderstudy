#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MaiaMistakeTests {
    func game(white: String = "1200", black: String = "1987", side: BoardPerspective = .white,
              link: String = "?", control: String = "?", speed: String? = nil) throws -> LibraryGame {
        let pgn = """
        [Link "\(link)"]
        [TimeControl "\(control)"]
        [White "Alpha"]
        [Black "Beta"]
        [WhiteElo "\(white)"]
        [BlackElo "\(black)"]
        [Result "0-1"]

        1.f3 e5 2.g4 Qh4# 0-1
        """
        var game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        if let speed {
            game.archive = ChessArchiveRecord(url: link, uuid: nil, white: .init(username: "Alpha", result: "checkmated"),
                black: .init(username: "Beta", result: "win"), rules: "chess", time_control: control, rated: true,
                time_class: speed, end_time: 1000, start_time: nil, fen: nil, status: nil, game_status: nil)
        }
        return LibraryGame(game: game, side: side, imported: .distantPast)
    }

    func analysis(_ item: LibraryGame) throws -> GameAnalysis {
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
            verdict: "Miss", detail: "", stable: true, grade: .miss,
            witness: SearchWitness(discovery: "e2e4", best: ["e2e4"], played: ["g2g4", "d8h4"]),
            scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        return job
    }

    @Test func onlyConfirmedGameMissesAndPastMoves() throws {
        let item = try game()
        let job = try analysis(item)
        let rows = MaiaMistake.confirmed(in: [item], analyses: [item.id: job])
        let query = try #require(rows.first)
        #expect(rows.count == 1 && query.best == "e2e4")
        #expect(try query.history().moves.map(\.uci) == ["f2f3", "e7e5"])
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        raw["disputes"] = ["2": 42]
        let disputed = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: raw))
        #expect(disputed.disputed(2))
        #expect(MaiaMistake.confirmed(in: [item], analyses: [item.id: disputed]).isEmpty)
        #expect(MaiaMistake.confirmed(in: [item], analyses: [:]).isEmpty)
    }

    @MainActor @Test func onlyChangesToMistakesInvalidateRanks() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let initial = library.maiaRevision
        library.setAnalysis(.paused, for: [item])
        #expect(library.maiaRevision == initial)

        let job = try analysis(item)
        library.checkpoint([job])
        let ranked = library.maiaRevision
        #expect(ranked > initial)
        let id = Exercise.game(item.id, 2)
        let score = MaiaScore(best: "e2e4", first: "d2d4", rank: 2)
        library.maiaScores[id] = score
        library.checkpoint([job])
        #expect(library.maiaRevision == ranked)
        #expect(library.maiaScores[id] == score)

        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        raw["disputes"] = ["2": 42]
        let disputed = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: raw))
        library.checkpoint([disputed])
        #expect(library.maiaRevision > ranked && library.maiaScores.isEmpty)
        let removed = library.maiaRevision
        library.checkpoint([job])
        #expect(library.maiaRevision > removed)
        library.maiaScores[id] = score
        library.remove(item)
        #expect(library.maiaScores.isEmpty)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func ranksANewMistakeAndReusesDecodedScores() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        await library.open(file: root.appendingPathComponent("test.sqlite"))
        let item = try game()
        library.confirmImport([item])
        let file = root.appendingPathComponent("scores.json")
        library.maiaCache = MaiaScoreCache(file: file)
        library.checkpoint([try analysis(item)])
        await library.refreshMaiaRanks()
        let scores = library.maiaScores
        try #require(scores[.game(item.id, 2)]?.best == "e2e4")
        try FileManager.default.removeItem(at: file)
        library.clearMaiaRanks()
        await library.refreshMaiaRanks()
        #expect(library.maiaScores == scores)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func commonChoiceRequiresADifferentLegalMoveAndTheSameSolution() throws {
        let item = try game()
        let decision = try #require(Decision(.game(item.id, 2), library: [item]))
        let best = try #require(decision.position.parse("e2e4"))
        func choice(_ first: String, excluding: [String?] = [], solution: String = "e2e4") -> String? {
            MaiaScore(best: solution, first: first, rank: 2)
                .alternative(to: best, in: decision, excluding: excluding)?.uci
        }
        #expect(choice("d2d4") == "d2d4")
        #expect(choice("d2d4", excluding: [nil, "d2d4"]) == nil)
        #expect(choice("e2e4") == nil)
        #expect(choice("g2g4") == nil)
        #expect(choice("a1a8") == nil)
        #expect(choice("d2d4", solution: "d2d3") == nil)
    }

    @MainActor @Test func suggestionsDoNotCarryOverToLaterStepsOrRemovedResults() async throws {
        let item = try game()
        let exercise = Exercise.game(item.id, 2)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.checkpoint([try analysis(item)])
        library.maiaScores[exercise] = MaiaScore(best: "e2e4", first: "d2d4", rank: 2)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = try decision.replayLine()
        let best = try #require(line.board.parse("e2e4"))
        if MaiaOpponent.installed {
            #expect(library.commonChoice(for: exercise, at: line, best: best, excluding: [])?.uci == "d2d4")
        } else {
            #expect(library.commonChoice(for: exercise, at: line, best: best, excluding: []) == nil)
        }
        let later = try LabLine(initialFEN: line.boards[0].fen, prefix: decision.prefix + ["h2h3", "b8c6"])
        #expect(library.commonChoice(for: exercise, at: later, best: best, excluding: []) == nil)
        library.analyses = [:]
        #expect(library.commonChoice(for: exercise, at: line, best: best, excluding: []) == nil)
    }

    @Test func levelUsesOurSideAndStaysInRange() throws {
        func level(_ item: LibraryGame) -> Int {
            MaiaMistake(moment: .init(item: item, ply: item.side == .white ? 0 : 1), best: "e2e4").level
        }
        #expect(level(try game()) == 1200)
        #expect(level(try game(side: .black)) == 1987)
        #expect(level(try game(white: "500")) == 600)
        #expect(level(try game(black: "2550", side: .black)) == 2400)
        #expect(level(try game(white: "?")) == 1500)
    }

    @Test func chessComLevelsUseTheReportedSpeedBeforeClamping() throws {
        let link = "https://www.chess.com/game/live/12345"
        let blitz = try game(link: link, control: "600", speed: "blitz")
        let rapid = try game(side: .black, link: link, control: "300", speed: "rapid")
        #expect(MaiaMistake.level(for: blitz) == 1556)
        #expect(MaiaMistake.level(for: rapid) == 2157)
        #expect(blitz.game.tags["WhiteElo"] == "1200")
        #expect(rapid.game.tags["BlackElo"] == "1987")

        #expect(try MaiaMistake.level(for: game(white: "500", link: link, speed: "blitz")) == 1098)
        #expect(try MaiaMistake.level(for: game(white: "2450", link: link, speed: "blitz")) == 2375)
        #expect(try MaiaMistake.level(for: game(white: "500", link: link, speed: "bullet")) == 600)
        #expect(try MaiaMistake.level(for: game(white: "2350", link: link, speed: "rapid")) == 2400)
        #expect(try MaiaMistake.level(for: game(white: "?", link: link, speed: "rapid")) == 1500)
        #expect(try MaiaMistake.level(for: game(link: link, control: "600", speed: "bullet")) == 1200)
    }

    @Test func onlyChessComInfersMissingSpeedFromFortyMoves() throws {
        func level(_ control: String) throws -> Int {
            let item = try game(link: "https://www.chess.com/game/live/12345", control: control)
            return MaiaMistake.level(for: item)
        }
        #expect(try level("179") == 1200)
        #expect(try level("180") == 1556)
        #expect(try level("599") == 1556)
        #expect(try level("120+12") == 1575)
        #expect(try level("1/86400") == 1200)
        #expect(try level("600+?") == 1200)
        #expect(try MaiaMistake.level(for: game(link: "https://lichess.org/AbCd1234", control: "600+0")) == 1200)
        #expect(try MaiaMistake.level(for: game(control: "300")) == 1200)
    }
}
#endif
