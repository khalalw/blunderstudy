#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct ReferenceImportTests {
    @Test func fileBoundariesDoNotChangePGNRecords() throws {
        let data = Data(("""
        [Event "École"]
        [Site "https://lichess.org/aBCdef12"]

        1. e4 {Note [%clk 0:02:01]} (1. d4 {[%clk 0:03:02]}) e5 1-0

        [Event "Unfinished"]
        1. d4 *

        [Event "Malformed"]
        1. e4 1-0 junk

        [Event "Promotion"]
        [SetUp "1"]
        [FEN "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"]

        1.a8=R+ 1-0

        [Event "False check"]
        1. e4+ 1-0

        [Event "False mate"]
        1. e2e4# 1-0

        [Event "Wrong result"]
        1. f3 e5 2. g4 Qh4# 1-0

        [Event "Tag mismatch"]
        [Result "0-1"]
        1. Nf3 Nc6 1-0

        [Event "Followup"]
        1. f3 e7e5 2. g4 Qh4+ 0-1
        """ + "\n").utf8)
        let expected = PGN.parse(data)
        try #require(expected.games.count == 3)
        #expect(expected.games[0].clocks == ["0:02:01", nil])
        #expect(expected.errors.count == 6)
        let events = ["École", nil, nil, "Promotion", nil, nil, nil, nil, "Followup"]
        let packed = [Data([12, 28, 52, 36]), Data([176, 120]), Data([13, 21, 52, 36, 14, 30, 59, 31])]
        for cut in 1..<data.count {
            var chunks = [Data(data.prefix(cut)),Data(data.dropFirst(cut))].makeIterator()
            var games = [ReferenceReplay?]()
            try PGN.stream(read: { chunks.next() }) { games.append($0) }
            #expect(games.map { $0?.tags["Event"] } == events)
            #expect(games.compactMap { $0?.id } == expected.games.map(\.id))
            #expect(games.compactMap { $0?.tags } == expected.games.map(\.tags))
            #expect(games.compactMap { $0?.packed } == packed)
            #expect(games.compactMap { $0?.raw } == expected.games.map(\.raw))
        }
    }

    @Test func byteExactReimportsAcrossCollectionVersions() async throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: folder) }
        let input = folder.appendingPathComponent("demo.pgn")
        let bytes = Data("\u{feff}[Event \"Cafe\u{301}\"]\r\n\r\n1. e4 {é} (1.d4) e5 1-0\r\n\r\n1. c4 0-1\n".utf8)
        try bytes.write(to: input)
        let expected = PGN.parse(bytes).games.map(\.raw)
        try #require(expected.count == 2)
        #expect(expected.reduce(Data(), +) == bytes)
        let source = try await ReferenceSource.importPGN(input, directory: folder)
        #expect(try await ReferenceSource.importPGN(input, directory: folder) == source)
        for (i, game) in expected.enumerated() {
            #expect(try source.originalPGN(id: i + 1) == game)
        }
        try Connection.transaction(path: source.file.path) { db in
            try db.run("PRAGMA user_version=1")
            for (i, game) in expected.enumerated() {
                try db.run("UPDATE games SET raw=? WHERE id=\(i + 1)", data: game)
            }
        }
        let original = try Data(contentsOf: source.file)
        let legacy = try await ReferenceSource.importPGN(input, directory: folder)
        #expect(legacy.file == source.file && legacy.id == source.id)
        #expect(try legacy.originalPGN(id: 1) == expected[0])
        #expect(try legacy.originalPGN(id: 2) == expected[1])
        #expect(try await legacy.browse(.init()).count == 2)
        #expect(try Data(contentsOf: source.file) == original)
        try Connection.transaction(path: source.file.path) { db in
            try db.run("UPDATE games SET raw=X'00' WHERE id=2")
        }
        await #expect(throws: StorageError.self) { try await ReferenceSource.importPGN(input, directory: folder) }
    }

    @Test func sourceIntegrityAndRecovery() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let pgn = root.appendingPathComponent("demo.pgn")
        let directory = root.appendingPathComponent("Collections")
        try Data("1. e4 *".utf8).write(to: pgn)
        await #expect(throws: StorageError.self) { try await ReferenceSource.importPGN(pgn, directory: directory) }
        #expect(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
        let data = Data("[Site \"https://lichess.org/Ab12Cd34\"]\n\n1. e4 {raw} e5 1-0".utf8)
        try data.write(to: pgn)
        let cancel = Task {
            try await ReferenceSource.importPGN(pgn, directory: directory) { _,_ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancel.value }
        #expect(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
        let source = try await ReferenceSource.importPGN(pgn, directory: directory)
        let restored = try JSONDecoder().decode(ReferenceSource.self, from: JSONEncoder().encode(source))
        #expect(restored == source)
        let result = try #require(try await restored.browse(.init()).first)
        #expect(try await restored.replay(result).lichessID == "Ab12Cd34")
        #expect(try source.originalPGN(id: result.id) == data)
        try Connection.transaction(path: source.file.path) { db throws in
            #expect(try db.number("PRAGMA user_version") == 2)
            try db.query("SELECT raw FROM games") { raw in #expect(raw.starts(with: [0x28, 0xb5, 0x2f, 0xfd])) }
        }
        var archive = source
        archive.retained = true
        #expect(try await archive.replay(result).moves.count == 2)
        await #expect(throws: LabError.self) { try await archive.chunk(after: -1, limit: 1) }
        await #expect(throws: LabError.self) { try await archive.browse(.init()) }
        let invalid = Data("bad file".utf8)
        try invalid.write(to: source.file, options: .atomic)
        #expect(throws: StorageError.self) { try source.checkFile() }
        await #expect(throws: StorageError.self) { try await ReferenceSource.importPGN(pgn, directory: directory) }
        #expect(try Data(contentsOf: source.file) == invalid)
    }
}
#endif
