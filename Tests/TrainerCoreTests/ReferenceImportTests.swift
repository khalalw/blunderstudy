#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct ReferenceImportTests {
    @Test func fileBoundariesDoNotChangePGNRecords() throws {
        let data = Data(("""
        [Event "École"]
        [Site "https://lichess.org/aBCdef12"]

        1. e4 {Note} (1. d4) e5 1-0

        [Event "Unfinished"]
        1. d4 *

        [Event "Malformed"]
        1. e4 1-0 junk

        [Event "Followup"]
        1. Nf3 Nc6 1/2-1/2
        """ + "\n").utf8)
        let expected = PGN.parse(data)
        try #require(expected.games.count == 2)
        for cut in 1..<data.count {
            var chunks = [Data(data.prefix(cut)),Data(data.dropFirst(cut))].makeIterator()
            var games = [Game?]()
            try PGN.stream(read: { chunks.next() }) { games.append($0) }
            #expect(games.map { $0?.tags["Event"] } == ["École",nil,nil,"Followup"])
            #expect(games.compactMap { $0?.raw } == expected.games.map(\.raw))
        }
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
        try Connection.transaction(path: source.file.path) { db in
            try db.query("SELECT raw FROM games") { raw in #expect(raw == data) }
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
