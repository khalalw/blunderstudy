#if os(macOS)
import CryptoKit
#endif
import Foundation
import Testing
@testable import TrainerCore

struct ReferenceTests {
    private func game(_ bytes: [UInt8], _ plies: Int, fen: String? = nil, result: String = "1-0") throws -> ReferenceGame {
        try ReferenceGame(.init(id: 0, fen: fen, result: result, plies: plies, data: Data(bytes),
                                white: nil, black: nil, event: nil, year: nil))
    }

    @Test func legalReplayAndMalformedRecords() throws {
        let row = try game([12,28,52,36], 2)
        #expect(row.san == ["e4", "e5"])
        #expect(try game([4,6,60,58], 2, fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1").san == ["O-O", "O-O-O"])
        #expect(try game([48,120], 1, fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1").san == ["a8=N"])
        #expect(try game([36,43], 1, fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1").san == ["exd6"])
        for invalid: [UInt8] in [[],[12],[12,92],[12,28,1],[12,36],[140,28],[12,156],[12,28,255,255]] {
            #expect(throws: (any Error).self) { try game(invalid, 1) }
        }
        #expect(throws: (any Error).self) { try game([12,28], 1, result: "*") }
        #expect(throws: (any Error).self) { try game([12,28], 2) }
        let mate: [UInt8] = [13,21,52,36,14,30,59,31]
        #expect(throws: (any Error).self) { try game(mate, 4) }
        #expect(try game(mate, 4, result: "0-1").san.last == "Qh4#")
    }

    @Test func exactPositionIdentity() throws {
        let a = try game([6,21,51,35,11,27], 3)
        let b = try game([11,27,51,35,6,21], 3)
        #expect(a.positions[3].referenceKey == b.positions[3].referenceKey)
        let ep = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1")
        let noEP = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - - 0 1")
        #expect(ep.referenceKey != noEP.referenceKey)
        // A pinned pawn cannot capture, and an a-file target must not wrap to h.
        for fen in ["8/8/8/r4pPK/8/8/8/4k3 w - f6 0 50", "4k3/8/8/p7/7P/8/8/4K3 w - a6 0 2"] {
            let noTarget = try Position(fen: fen.replacingOccurrences(of: " [af]6 ", with: " - ", options: .regularExpression))
            #expect(try Position(fen: fen).referenceKey == noTarget.referenceKey)
        }
        let noCastle = try Position(fen: Position().fen.replacingOccurrences(of: "KQkq", with: "-"))
        #expect(noCastle.referenceKey != Position().referenceKey)
    }

    #if os(macOS)
    @Test func databaseRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("test.pgn")
        let pgn = """
            [Event "Club"]
            [Date "2020.04.01"]
            [White "E\u{301}xample"]
            [Black "Sample"]

            1. Nf3 (1. c4 (1. e4)) d5 2. d4 Nf6 1-0

            [Event "Illegal"]

            1. e5 0-1

            [Event "Club"]
            [White "Test"]
            [Black "Student"]

            1. d4 d5 2. Nf3 Nc6 0-1

            [Event "Unfinished"]

            1. e4 *

            [Event "Practice"]
            [White "A"]
            [Black "B"]

            1. Nf3 Nf6 2. Ng1 Ng8 1/2-1/2
            """
        try Data(pgn.utf8).write(to: url)
        let source = try await ReferenceSource.importPGN(url, directory: root)
        #expect(source.count == 3 && source.skipped == 2 && source.maximumID == 5)
        #expect(try await source.browse(ReferenceFilter()).map(\.id) == [1, 3, 5])
        let copy = root.appendingPathComponent("copy.pgn")
        try FileManager.default.copyItem(at: url, to: copy)
        let duplicate = try await ReferenceSource.importPGN(copy, directory: root)
        #expect(duplicate.id == source.id)
        #expect(try Data(contentsOf: url) == Data(pgn.utf8))
        var filter = ReferenceFilter()
        filter.player = "'; DROP TABLE games; --"
        #expect(try await source.browse(filter).isEmpty)
        filter.player = "éXAM"
        filter.year = "2020"
        filter.event = "club"
        filter.result = "1-0"
        let result = try await source.browse(filter)
        try #require(result.count == 1)
        let board = try await source.replay(result[0]).positions[3]
        let index = ReferenceIndex(source: source, directory: root, batchSize: 2)
        let emptyFile = root.appendingPathComponent("positions-v2-\(source.id).sqlite")
        try Data().write(to: emptyFile)
        #expect(try await index.status().cursor == -1)
        let batch = try await index.advance()
        #expect(batch.indexed == 2 && !batch.complete)
        let cancelled = Task { try await index.advance() }
        cancelled.cancel()
        do { _ = try await cancelled.value; Issue.record("Cancelled batch saved") }
        catch is CancellationError {}
        let resumed = ReferenceIndex(source: source, directory: root, batchSize: 2)
        #expect(try await resumed.status() == batch)
        _ = try await resumed.advance()
        let end = try await resumed.advance()
        #expect(end.complete && end.indexed == 3 && end.skipped == 0)
        let matches = try await resumed.lookup(board)
        #expect(matches.total == 2 && matches.branches.count == 2)
        #expect(matches.games.map(\.ply) == [3,3])
        #expect(try await source.replay(matches.games[1], matching: board).positions[3].referenceKey == board.referenceKey)
        #expect(try await resumed.lookup(board, filter: filter).total == 1)
        #expect(try await resumed.lookup(Position()).total == 3)
        try FileManager.default.removeItem(at: source.file)
        await #expect(throws: (any Error).self) { try await resumed.status() }
    }

    @Test func sparseCountsIncludeEveryContinuation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("threshold.pgn")
        let games = (0..<13).map { i in
            let move = i < 3 || i == 8 ? "e4" : (i >= 9 ? "c4" : "d4")
            let result = i < 4 ? "1-0" : "0-1"
            return "[Event \"Test\"]\n\n1. \(move) \(result)"
        }
        try Data(games.joined(separator: "\n\n").utf8).write(to: file)
        let source = try await ReferenceSource.importPGN(file, directory: folder)
        let index = ReferenceIndex(source: source, directory: folder, batchSize: 4)
        _ = try await index.advance()
        _ = try await index.advance()
        _ = try await index.advance()
        _ = try await index.advance()
        // d4's ending qualifies in batch two, e4's never does. A new root
        // move (c4) arrives in batch three and recurs once in batch four.
        let dbFile = folder.appendingPathComponent("positions-v2-\(source.id).sqlite")
        try Connection.transaction(path: dbFile.path) { db throws in
            #expect(try db.number("SELECT count(*) FROM frequent_totals") == 5)
            #expect(try db.number("SELECT white FROM frequent_totals WHERE first_batch=1 AND move=\(ReferenceIndex.code(Move(11, 27)))") == 1)
            #expect(try db.number("SELECT black FROM frequent_totals WHERE first_batch=3 AND move=\(ReferenceIndex.code(Move(10, 26)))") == 4)
            #expect(try db.number("SELECT black FROM frequent_totals WHERE first_batch=4 AND move=0") == 1)
        }
        let start = Position()
        let matches = try await index.lookup(start)
        #expect(matches.total == 13)
        #expect(matches.branches.map(\.id) == ["d2d4", "c2c4", "e2e4"])
        #expect(matches.branches.map(\.white) == [1, 0, 3])
        #expect(matches.branches.map(\.black) == [4, 4, 1])
        // Force the count query on a later page, including hits before
        // promotion, and check the entirely uncached case.
        let later = try await index.lookup(start, after: 7)
        #expect(later.branches.map(\.total) == [5, 4, 4])
        let d4 = start.playing(try #require(start.parse("d4")))
        let e4 = start.playing(try #require(start.parse("e4")))
        let c4 = start.playing(try #require(start.parse("c4")))
        #expect(try await index.lookup(c4, after: 11).ended == 4)
        #expect(try await index.lookup(d4, after: 4).ended == 5)
        #expect(try await index.lookup(e4, after: 4).ended == 4)
    }

    @Test func summaryParityPaginationAndInterruptedBuild() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("games.pgn")
        let games = (0..<123).map { i in
            let result = ["1-0", "0-1", "1/2-1/2"][i % 3]
            return "[Event \"All\"]\n[White \"First\"]\n[Black \"Second\"]\n[Date \"2024.06.01\"]\n\n1. e4 \(result)"
        }
        try Data(games.joined(separator: "\n\n").utf8).write(to: file)
        let source = try await ReferenceSource.importPGN(file, directory: folder)
        let index = ReferenceIndex(source: source, directory: folder, batchSize: 40)
        let dbFile = folder.appendingPathComponent("positions-v2-\(source.id).sqlite")
        let start = Position()
        let end = start.playing(try #require(start.parse("e4")))
        var all = ReferenceFilter()
        all.event = "All"
        func check(_ n: Int) async throws {
            let fast = try await index.lookup(start)
            let direct = try await index.lookup(start, filter: all)
            let a = try #require(fast.branches.first)
            let b = try #require(direct.branches.first)
            #expect(fast.total == n && direct.total == n && a.move == b.move)
            #expect(a.white == b.white && a.draws == b.draws && a.black == b.black)
            #expect(a.white == (n+2)/3 && a.draws == n/3 && a.black == (n+1)/3)
            let final = try await index.lookup(end)
            #expect(final.ended == n && final.branches.isEmpty)
            #expect(try await index.lookup(end, filter: all).ended == n)
        }
        let old = folder.appendingPathComponent("positions-v1-\(source.id).sqlite")
        let sentinel = Data("previous index".utf8)
        try sentinel.write(to: old)
        var status = try await index.advance()
        try await check(40)
        while status.indexed < 120 { status = try await index.advance() }
        try Connection.transaction(path: dbFile.path) { db in
            try db.run("CREATE TRIGGER interrupt BEFORE INSERT ON batches BEGIN SELECT RAISE(ABORT,'interrupted'); END")
        }
        await #expect(throws: StorageError.self) { try await index.advance() }
        #expect(try Data(contentsOf: old) == sentinel)
        try await check(120)
        let resumed = ReferenceIndex(source: source, directory: folder)
        #expect(try await resumed.status() == status)
        try Connection.transaction(path: dbFile.path) { try $0.run("DROP TRIGGER interrupt") }
        #expect(try await resumed.advance().complete)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        try await check(123)
        // The last three games still update both running totals.
        try Connection.transaction(path: dbFile.path) { db throws in
            #expect(try db.number("SELECT count(*) FROM frequent_totals") == 2)
            #expect(try db.number("SELECT sum(white+draws+black) FROM frequent_totals") == 246)
        }
        let first = try await index.lookup(start)
        #expect(first.games.map(\.id) == Array(1...51))
        #expect(try await index.lookup(start, after: 50).games.map(\.id) == Array(51...101))
        #expect(try await index.lookup(start, after: 100).games.map(\.id) == Array(101...123))
        #expect(try await index.lookup(start, filter: all, after: 100).games.map(\.id) == Array(101...123))

        // Simulate a collision in both the summary and the short-page path.
        try Connection.transaction(path: dbFile.path) { db in
            try db.run("UPDATE frequent_totals SET move=1 WHERE move!=0")
            try db.run("UPDATE hits SET packed=(packed & ~32767) | 1 WHERE move!=0")
        }
        #expect(try await index.lookup(start).branches.isEmpty)
        #expect(try await index.lookup(start, after: 100).games.isEmpty)
        #expect(try await index.lookup(start, filter: all).branches.isEmpty)
        await #expect(throws: StorageError.self) { try await source.replay(first.games[0], matching: end) }
    }

    @Test func matchesVersionOneAcrossFixture() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let source = try await ReferenceSource.importPGN(fixture, directory: folder)
        let index = ReferenceIndex(source: source, directory: folder, batchSize: 23)
        while try await !index.advance().complete {}
        var hash = SHA256()
        for game in PGN.parse(try Data(contentsOf: fixture)).games {
            for board in game.positions {
                let m = try await index.lookup(board)
                hash.update(data: Data("end \(m.ended)\n".utf8))
                for b in m.branches {
                    hash.update(data: Data("\(b.id) \(b.white) \(b.draws) \(b.black)\n".utf8))
                }
                for row in m.games {
                    hash.update(data: Data("\(row.id) \(row.ply) \(row.result)\n".utf8))
                }
            }
        }
        // Captured with the full-key v1 index at c5c048a, including first visits,
        // move order, outcomes, game IDs and plies at every fixture position.
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(digest == "d9df1b196bcca1c5f1d0cc485fa198d1d59dea6bbd84e674eddcb0d568eb66ca")
    }
    #endif
}
