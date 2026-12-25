#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct ReferencePatternTests {
    private let fixture = """
    [Event "Rápid"]
    [White "Example"]
    [Black "Opponent"]
    [Date "2021.01.01"]

    1. e4 e6 2. d4 d5 3. exd5 exd5 4. c4 dxc4 5. Bxc4 1-0

    [Event "Unfinished"]

    1. e4 *

    [Event "Black isolated"]

    1. d4 d5 2. e4 e6 3. exd5 exd5 4. Nf3 c5 5. dxc5 0-1

    [Event "Repeated"]

    1. Nf3 Nf6 2. Ng1 Ng8 1/2-1/2
    """

    private func source(_ text: String, at root: URL) async throws -> ReferenceSource {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("test.pgn")
        try Data(text.utf8).write(to: url)
        return try await ReferenceSource.importPGN(url, directory: root)
    }

    @Test func isolatedPawnsAndSearchFilters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let games = try await source(fixture, at: root)
        #expect(games.count == 3 && games.skipped == 1)
        var p = ReferencePattern()
        p.isolated = .either
        let hits = try await games.search(p)
        #expect(hits.map(\.id) == [1, 3])
        #expect(hits.map(\.ply) == [8, 9])
        p.isolated = .black
        #expect(try await games.search(p).map(\.id) == [3])
        p.isolated = .white
        p[27] = .piece("P")
        p[26] = .excluding("P")
        p[28] = .empty
        let first = try #require(try await games.search(p).first)
        let replay = try await games.replay(first, matching: p)
        #expect(replay.positions[first.ply].pieces[26] == "p")
        var filter = ReferenceFilter()
        filter.player = "example"
        filter.event = "RÁPID"
        filter.result = "1-0"
        filter.year = "2021"
        #expect(try await games.search(p, filter: filter).map(\.ply) == [8])
        filter.year = "2020"
        #expect(try await games.search(p, filter: filter).isEmpty)
        p.turn = .black
        #expect(try await games.search(p).map(\.ply) == [9])
        await #expect(throws: StorageError.self) { try await games.replay(first, matching: p) }
        let saved = try await games.study(first, at: first.ply)
        #expect(saved.position(in: nil) == replay.positions[first.ply])
        #expect(saved.path == replay.moves.prefix(first.ply).map(\.uci))
        #expect(saved.document?.location.contains(games.id) == true)
        #expect(saved.metadata.location == "Game 1 · Ply 8")
        #expect(saved.gameID == nil)
        #expect(saved.valid(in: nil))
        let diagram = try await games.study(first, at: first.ply, diagram: true)
        #expect(diagram.position(in: nil) == replay.positions[first.ply])
        #expect(diagram.metadata.location == saved.metadata.location)
        #expect(diagram.document?.location == saved.document?.location)
        #expect(diagram.path.isEmpty && diagram.document?.original == nil)
    }

    @Test func placementParityAndSuffixValidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let games = try await source(fixture, at: root)
        let records = try await games.chunk(after: -1, limit: 10)
        let lines = try records.map(ReferenceGame.init)
        for piece in "KQRBNPkqrbnp" {
            for rule in [ReferencePattern.Rule.piece(piece), .excluding(piece), .empty, .occupied] {
                var pattern = ReferencePattern()
                let square = try #require(lines.first?.positions.first?.pieces.firstIndex(of: piece))
                pattern[square] = rule
                let hits = try await games.search(pattern)
                let expected = lines.map { $0.positions.firstIndex(where: pattern.matches) }
                #expect(hits.map(\.ply) == expected.compactMap { $0 })
            }
        }
        var pattern = ReferencePattern()
        pattern[6] = .piece("N")
        #expect(try await games.search(pattern).map(\.ply) == [0, 0, 0])
        let broken = ReferenceRecord(id: 5, fen: nil, result: "1-0", plies: 2,
                                     data: Data([12, 28, 0, 1]), white: nil, black: nil, event: nil, year: nil)
        #expect(throws: StorageError.self) {
            try broken.firstMatch(allowed: Array(repeating: 0x1fff, count: 64), turn: 0, isolated: 0)
        }
    }

    @Test func paginationAndCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let games = try await source(Array(repeating: "[Event \"Test\"]\n\n1. e4 1-0", count: 514)
            .joined(separator: "\n\n"), at: root)
        var p = ReferencePattern()
        p[28] = .occupied
        let hits = try await games.search(p)
        #expect(hits.count == 51)
        let next = try await games.search(p, after: hits[49].id)
        #expect(next.map(\.id) == Array(51...101))
        #expect(try await games.search(p, after: 512).map(\.id) == [513, 514])
        p[28] = .piece("n")
        let cancelled = Task { [p] in
            try await games.search(p) { count in
                if count == 512 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await games.search(p).isEmpty)
        var archive = games
        archive.retained = true
        await #expect(throws: LabError.self) { try await archive.search(p) }
    }
}
#endif
