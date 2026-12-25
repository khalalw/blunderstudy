#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct PreparationSourcesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ moves: String, side: BoardPerspective = .white, clock: String = "600+5",
                      extra: String = "") throws -> LibraryGame {
        let pgn = """
        [White "Student"]
        [Black "Guest"]
        [TimeControl "\(clock)"]
        [WhiteElo "1732"]
        \(extra)

        \(moves) 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: now)
    }

    private func find(_ ends: [Position], personal: LibraryGame? = nil, games: [LibraryGame] = [],
                      analyses: [String: GameAnalysis] = [:], practice: Practice = Practice(),
                      sources: [ReferenceSource] = [], excluding: Set<String> = []) async throws -> PreparationSearch {
        try await PreparationSearch.find(ends: ends, side: personal?.side ?? .white, pool: personal.map(MaterialPool.init),
                                         games: games, analyses: analyses, practice: practice, sources: sources,
                                         directory: folder, excluding: excluding)
    }

    @Test func transpositionsKeepOneActualHistoryAndWithholdTheExample() async throws {
        let first = try item("1. Nf3 d5 2. d4 Nf6 3. c4")
        let second = try item("1. d4 d5 2. Nf3 Nf6 3. Bf4")
        let ends = [first.game.positions[3], second.game.positions[3]]
        let games = [second, first]
        let search = try await find(ends, personal: first, games: games)
        try #require(search.samples.count == 1 && !search.partial)
        let sample = search.samples[0]
        #expect(sample.line.moves == Array(second.game.moves.prefix(4)))
        #expect(sample.line.board == second.game.positions[4])
        #expect(sample.example == second.game.moves[4])
        #expect(sample.label.contains("Move 3") && sample.label.contains("Student") && !sample.label.contains("1732"))
        #expect(sample.available(in: games.indexed, analyses: [:]))
        #expect(!sample.available(in: [first].indexed, analyses: [:]))
        #expect(try await find(ends, personal: first, games: games, excluding: [sample.line.board.practiceKey]).samples.isEmpty)
        #expect(try await find(ends, games: games).samples.isEmpty)
    }

    @Test func exactSidePoolAndFollowingMoveAreRequired() async throws {
        let game = try item("1. e4 c5 2. Nf3 d6", side: .black)
        let end = game.game.positions[2]
        let wrong = try item("1. e4 c5 2. Nf3 d6")
        let other = try item("1. e4 c5 2. Nc3 e6", side: .black, clock: "600+0")
        let short = try item("1. e4 c5 2. Nf3", side: .black)
        let skipped = try await find([end], personal: game, games: [wrong, other, short])
        #expect(skipped.samples.isEmpty)
        let found = try await find([end], personal: game, games: [game])
        let sample = try #require(found.samples.first)
        #expect(sample.line.board.turn == .black && sample.line.moves.last?.uci == "g1f3" && sample.example.uci == "d7d6")
        #expect(try await find([game.game.positions[1]], personal: game, games: [game]).samples.isEmpty)
    }

    @Test func manualEligibilityMustStillHoldAtCommit() async throws {
        let url = "https://www.chess.com/game/live/123"
        let imported = try item("1. e4 e5 2. Nf3", extra: "[Link \"\(url)\"]")
        var game = imported.game
        let end = Int(imported.imported.timeIntervalSince1970)
        let archive = ChessArchiveRecord(url: url, uuid: nil, white: .init(username: "Student", result: "win"),
                                         black: .init(username: "Guest", result: "resigned"), rules: "chess",
                                         time_control: "600+5", rated: false, time_class: "rapid", end_time: end,
                                         start_time: end - 600, fen: nil, status: nil, game_status: nil)
        game.sync = SyncLink(archive: archive, raw: game.raw, received: imported.imported, hasFile: false)
        let synced = LibraryGame(game: game, side: .white, imported: imported.imported)
        let ends = [game.positions[1]]
        #expect(try await find(ends, personal: synced, games: [synced]).samples.isEmpty)
        var practice = Practice()
        practice.scheduleReview(.game(synced.id, 2), days: 2, now: now)
        let found = try await find(ends, personal: synced, games: [synced], practice: practice)
        let sample = try #require(found.samples.first)
        #expect(sample.available(in: [synced].indexed, analyses: [:], practice: practice))
        practice.scheduleReview(.game(synced.id, 2), days: nil, now: now)
        #expect(!sample.available(in: [synced].indexed, analyses: [:], practice: practice))
    }

    @Test func insufficientHistoryAndRepetitionCannotBecomeCandidates() async throws {
        let custom = try item("21. Nf3 Nf6", side: .black, extra: "[SetUp \"1\"]\n[FEN \"\(Position().practiceKey) 8 21\"]")
        #expect(try await find([Position()], personal: custom, games: [custom]).samples.isEmpty)
        let repeated = try item("1. Nf3 Nf6 2. Ng1 Ng8 3. e4")
        #expect(try await find([repeated.game.positions[3]], personal: repeated, games: [repeated]).samples.isEmpty)
    }

    @Test func newDisputesInvalidateASelectedDecision() async throws {
        let fixture = MaterialTests()
        let game = try fixture.item("Nc3")
        let ends = [game.game.positions[3]]
        let before = try await find(ends, personal: game, games: [game])
        let sample = try #require(before.samples.first)
        let probe = MaterialProbe(position: game.game.positions[4], previous: game.game.positions[3])
        let trial = fixture.search(fixture.neglected, loss: true)
        var assessment = trial.assessment
        let decision = try #require(Decision(.game(game.id, 4), library: [game]))
        assessment.material = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
        var analysis = GameAnalysis(game)
        try analysis.record(.init(assessment: assessment, engine: "Fixture", checked: now), at: 4, in: game)
        analysis.toggleDispute(4)
        #expect(!sample.available(in: [game].indexed, analyses: [game.id: analysis]))
        let after = try await find(ends, personal: game, games: [game], analyses: [game.id: analysis])
        #expect(after.samples.isEmpty)
    }

    private func reference(_ name: String, _ records: [LibraryGame]) async throws -> ReferenceSource {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name + ".pgn")
        let text = records.map { String(decoding: $0.game.raw, as: UTF8.self) }.joined(separator: "\n\n")
        try Data(text.utf8).write(to: file)
        return try await ReferenceSource.importPGN(file, directory: folder)
    }

    @Test func partialAndMissingIndexesRemainReadOnlyAndRevalidateBeforeCommit() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try item("1. e4 e5 2. Nf3")
        let second = try item("1. e4 c5 2. Nc3")
        let end = first.game.positions[1]
        let source = try await reference("Club", [first, second])
        let index = ReferenceIndex(source: source, directory: folder, batchSize: 1)
        let empty = try await find([end], sources: [source])
        #expect(empty.samples.isEmpty && empty.partial)
        #expect(try await index.status().indexed == 0)
        _ = try await index.advance()
        let prefix = try await find([end], sources: [source])
        try #require(prefix.samples.count == 1 && prefix.partial)
        let sample = prefix.samples[0]
        #expect(sample.label.contains("Club") && sample.label.contains("Game 1") && !sample.label.contains("1732"))
        #expect(sample.line.moves.last?.uci == "e7e5" && sample.example.uci == "g1f3")
        #expect(sample.available(in: [:], analyses: [:]))
        _ = try await index.advance()
        let complete = try await find([end], personal: first, games: [first], sources: [source, source])
        #expect(complete.samples.count == 2 && !complete.partial)
        var retained = source
        retained.retained = true
        #expect(try await find([end], sources: [retained]).samples.isEmpty)
        try FileManager.default.removeItem(at: source.file)
        #expect(!sample.available(in: [:], analyses: [:]))
        let missing = try await find([end], sources: [source])
        #expect(missing.samples.isEmpty && missing.partial)
    }

    @Test func commonFirstCollectionCannotCrowdOutOtherRepliesOrBypassIdentity() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try item("1. e4 e5 2. Nf3")
        let second = try item("1. e4 c5 2. Nc3", extra: "[Site \"https://lichess.org/Ab12Cd34\"]")
        let sources = try await [reference("Common", Array(repeating: first, count: 51)), reference("Other", [second])]
        for source in sources { _ = try await ReferenceIndex(source: source, directory: folder).advance() }
        let ends = [first.game.positions[1]]
        let both = try await find(ends, sources: sources)
        #expect(Set(both.samples.compactMap { $0.line.moves.last?.uci }) == ["e7e5", "c7c5"] && both.partial)
        let alias = try #require(both.samples.first { $0.line.moves.last?.uci == "c7c5" })
        #expect(!alias.available(in: [second].indexed, analyses: [:]))
        let filtered = try await find(ends, games: [second], sources: sources)
        #expect(filtered.samples.count == 1 && filtered.samples.first?.line.moves.last?.uci == "e7e5")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await find(ends, sources: sources)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
}
#endif
