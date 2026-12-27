import CBlunderstudy
import Foundation
import Testing
@testable import TrainerCore

struct RustChessTests {
    @Test func practiceKeysMatchSavedHistory() throws {
        func original(_ position: Position) -> String {
            var fields = Array(position.fen.split(separator: " ").prefix(4))
            if fields[3] != "-", !position.legalMoves.contains(where: {
                position.pieces[$0.from].lowercased() == "p" && position.pieces[$0.to] == " " && $0.from % 8 != $0.to % 8
            }) { fields[3] = "-" }
            return fields.joined(separator: " ")
        }
        let fixture = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let games = PGN.parse(try Data(contentsOf: fixture)).games
        try #require(games.count == 100)
        for board in games.flatMap(\.positions) {
            #expect(board.practiceKey.utf8.elementsEqual(original(board).utf8))
        }
        for (fen, suffix) in [
            ("r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 17 42", " b KQkq -"),
            ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", " w - d6"),
            ("4k3/8/8/3p4/8/8/8/4K3 w - d6 0 2", " w - -"),
            ("k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", " w - -"),
        ] {
            let board = try Position(fen: fen)
            #expect(board.practiceKey.utf8.elementsEqual(original(board).utf8))
            #expect(board.practiceKey.hasSuffix(suffix))
        }
    }

    @Test func independentGamesAndMoveSets() throws {
        let fixture = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: fixture)
        let games = PGN.parse(data).games
        #expect(games.count == 100)
        for game in games {
            let row = ReferenceRecord(id: 1, fen: game.positions[0].fen, result: try #require(game.tags["Result"]),
                plies: game.moves.count, data: try ReferenceReplay.pack(game.san, from: game.positions[0]).moves,
                white: nil, black: nil, event: nil, year: nil)
            let replay = try ReferenceGame(row)
            #expect(replay.positions == game.positions)
            #expect(replay.moves == game.moves)
            #expect(replay.san == game.san)
            #expect(try row.indexEntries() == entries(replay))
            let start = try #require(RustBoard(game.positions[0].fen))
            let san = try start.replay(game.san, uci: false)
            let uci = try start.replay(game.moves.map(\.uci), uci: true)
            for i in game.moves.indices {
                let next = game.positions[i+1]
                let native = RustBoard(san[i].board)
                #expect(san[i].notation == game.san[i])
                #expect(uci[i].notation == game.san[i])
                #expect(Move(san[i].move) == game.moves[i])
                let squares = withUnsafeBytes(of: native.state.pieces) { String(decoding: $0, as: UTF8.self) }
                #expect(squares == String(next.pieces))
                #expect(native.state.check == (next.inCheck ? 1 : 0))
                #expect(Set(native.moves) == Set(next.legalMoves))
            }
        }
    }

    @Test func firstMateMatchesLegalSANOrder() throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let games = PGN.parse(try Data(contentsOf: url)).games
        #expect(games.count == 100)
        for position in games.flatMap(\.positions) {
            let expected = position.legalMoves.first { position.san($0).hasSuffix("#") }
            let mate = position.native.firstMate
            #expect(mate.map { Move($0.move) } == expected)
            #expect(mate?.notation == expected.map(position.san))
            #expect(mate.map { Position($0.board) } == expected.map(position.playing))
        }
    }

    @Test func firstMateHandlesPromotionsAndTerminalBoards() throws {
        let board = try Position(fen: "k7/7P/1K6/8/8/8/8/8 w - - 0 1")
        let mates = board.legalMoves.filter { board.san($0).hasSuffix("#") }
        #expect(mates.count == 2)
        let first = try #require(board.native.firstMate)
        #expect(Move(first.move) == mates.first)
        #expect(first.notation == board.san(mates[0]))
        #expect(st_first_mate(first.board).board.fullmove == 0)
        #expect(st_first_mate(STBoard()).board.fullmove == 0)
        let stalemate = try Position(fen: "k7/8/1QK5/8/8/8/8/8 b - - 0 1")
        #expect(stalemate.native.firstMate == nil)
    }

    @Test func rejectsSkippedAndAmbiguousMoves() throws {
        let board = try #require(RustBoard(Position().fen))
        for line in [["e4", "e5", "Nf3#"], ["e2e4", "bad"], ["e4", "e7e6", "e4"], ["e4+"], ["e4", "--"]] {
            #expect(throws: RustBoard.InvalidPly.self) { try board.replay(line, uci: false) }
        }
        #expect(throws: RustBoard.InvalidPly.self) { try board.replay(["e4"], uci: true) }
        #expect(try board.replay(["e2e4", "e5", "Nf3"], uci: false).map(\.notation) == ["e4", "e5", "Nf3"])
        #expect(MemoryLayout<STBoard>.size == 76)
        #expect(MemoryLayout<STStep>.stride == 96)
    }

    @Test func materialAndEndingEligibilityReadTheSnapshot() throws {
        for (fen, balance, small) in [
            ("4k3/8/8/8/8/8/8/4K2R w K - 0 1", 5, false),
            ("4k3/8/8/8/8/8/8/4K2R w - - 0 1", 5, true),
            ("4k3/8/2q5/8/8/8/1P6/1N2K3 b - - 0 1", -5, true),
            ("4k3/8/2q5/8/8/8/1P6/1NB1K3 b - - 0 1", -2, false),
            ("4k3/1p6/8/8/8/8/8/rnb1K2Q b - - 0 1", -3, false),
        ] {
            let board = try Position(fen: fen)
            #expect(board.balance(for: .white) == balance)
            #expect(board.balance(for: .black) == -balance)
            #expect(board.smallEnding == small)
        }
    }

    @Test func referenceKeysAndRejectedRecords() throws {
        for (offset, (fen, bytes, count, result)) in [
            (Position().fen, [UInt8](arrayLiteral:6,21,62,45,21,6,45,62),4,"1-0"),
            ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1",[4,6,60,58],2,"0-1"),
            ("4k3/P7/8/8/8/8/8/4K3 w - - 0 1",[48,120],1,"1-0"),
            ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1",[36,43],1,"1-0"),
            (Position().fen,[13,21,52,36,14,30,59,31],4,"1-0"),
            (Position().fen,[12,28,52,36],2,"1-0"),
            (Position().fen,[12,28,51,27,28,35],3,"1-0"),
        ].enumerated() {
            let row = ReferenceRecord(id: 1, fen: fen, result: result, plies: count, data: Data(bytes),
                                      white: nil, black: nil, event: nil, year: nil)
            let game = try? ReferenceGame(row)
            #expect((game != nil) == ![4,6].contains(offset))
            #expect((try? row.indexEntries()) == game.map(entries))
        }
    }

    @Test func allReferencePromotionRoles() throws {
        let fen = "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"
        let board = try Position(fen: fen)
        for role in "nbrq" {
            let move = try #require(board.parse("a7a8\(role)"))
            let row = ReferenceRecord(id: 1, fen: fen, result: "1-0", plies: 1,
                                      data: try ReferenceReplay.pack([move.uci], from: board).moves,
                                      white: nil, black: nil, event: nil, year: nil)
            let replayed = try ReferenceGame(row)
            #expect(replayed.moves == [move])
            #expect(try row.indexEntries() == entries(replayed))
        }
        #expect(throws: StorageError.self) { try ReferenceReplay.pack([], from: board) }
    }

    func entries(_ game: ReferenceGame) -> [ReferenceRecord.Entry] {
        var seen = Set<Data>()
        return game.positions.enumerated().compactMap { ply, board in
            guard seen.insert(board.referenceKey).inserted else { return nil }
            let next = game.moves.indices.contains(ply) ? game.moves[ply] : nil
            return ReferenceRecord.Entry(key: board.referenceKey, ply: ply, next: next)
        }
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_COLLECTIONS"] == "1"))
    func localReferenceComparison() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["REFERENCE_DIRECTORY"])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var seen = Set<String>()
        var records = 0, skipped = 0
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in files where file.pathExtension.lowercased() == "pgn" {
            let source = try await ReferenceSource.importPGN(file, directory: folder)
            guard seen.insert(source.id).inserted else { continue }
            for cursor in [-1, source.maximumID/2, max(0, source.maximumID-4096)] {
                for row in try await source.chunk(after: cursor, limit: 4096) {
                    let replayed = (try? ReferenceGame(row)).map(entries)
                    let indexed = try? row.indexEntries()
                    // Never print personal or reference game data on failure.
                    let matches = replayed == indexed
                    try #require(matches)
                    if replayed == nil { skipped += 1 }
                    records += 1
                }
            }
        }
        #expect(records > 0)
        print("Compared", records, "records from", seen.count, "collections. Both skipped", skipped)
    }
    #endif

    @Test func tacticalParityBeforeGrading() throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let games = PGN.parse(try Data(contentsOf: url)).games

        // Snapshot generated with the retired Swift rules on the public
        // fixture. Cover every legal choice, position key and tactical event.
        var snapshot: UInt64 = 14695981039346656037
        var additions = [Motif: Int]()
        func add(_ text: String) {
            for byte in text.utf8 { snapshot = (snapshot ^ UInt64(byte)) &* 1099511628211 }
            snapshot = (snapshot ^ 255) &* 1099511628211
        }
        for game in games {
            add(game.id)
            add(game.san.joined(separator: " "))
            for (i, position) in game.positions.enumerated() {
                add(position.fen)
                add(position.referenceKey.base64EncodedString())
                add(position.legalMoves.map(\.uci).sorted().joined(separator: " "))
                if i == 0 || i == game.moves.count { continue }
                let previous = game.positions[i-1]
                let moves = game.moves[i...].prefix(7).map(\.uci)
                let line = TacticalLine(root: position, previous: previous, previousMove: game.moves[i-1])
                add(position.newTargets(after: previous).map(String.init).joined(separator: ","))
                let facts = line.facts(moves)
                // Keep the old checksum intact and assert the additional
                // mechanisms separately on the same fixed public corpus.
                let legacy = facts.filter { fact in
                    let added = [.offer, .removal].contains(fact.motif) ||
                        (fact.motif == .intermediate && position.playing(game.moves[i]).legalMoves.count > 1)
                    if added { additions[fact.motif, default: 0] += 1 }
                    return !added
                }
                add(legacy.map { $0.motif.rawValue }.joined(separator: ","))
            }
        }
        #expect(additions == [.offer: 21, .removal: 1, .intermediate: 1])
        #expect(snapshot == 17_069_765_082_364_929_731)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_LIBRARY_COPY"] != nil))
    func savedHistoryOnPrivateSnapshot() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERIFY_LIBRARY_COPY"]))
        let original = root.appendingPathComponent("snapshot.sqlite")
        let scratch = root.appendingPathComponent("core-replay.sqlite")
        try FileManager.default.copyItem(at: original, to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let right = try LocalStore(file: scratch).read()
        let rust = Library()
        await rust.open(file: scratch)
        try #require(rust.ready)
        let records = Dictionary(uniqueKeysWithValues: right.games.map { ($0.id, $0) })
        let sameRecords = rust.games.count == records.count && rust.games.allSatisfy { records[$0.id] == $0.record }
        try #require(sameRecords)
        for item in rust.games {
            let start = item.game.positions[0]
            let steps = try start.native.replay(item.game.moves.map(\.uci), uci: true)
            let matches = steps.map(\.notation) == item.game.san &&
                steps.map { Position($0.board) } == Array(item.game.positions.dropFirst())
            try #require(matches)
        }
        guard ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1" else { return }

        // Only change this disposable working copy. Let pending imports go
        // first, then pause them to exercise the idle pass independently.
        if rust.hasQueuedAnalysis {
            let waiting = await rust.refreshEndings()
            try #require(waiting == nil)
            rust.setAnalysis(.paused, for: rust.games)
        }
        let scanned = await rust.refreshEndings()
        try #require(scanned != nil)
        let reopened = Library()
        await reopened.open(file: scratch)
        try #require(reopened.ready)
        let again = await reopened.refreshEndings()
        #expect(again == reopened.analysisChangeNumber)
        #expect(reopened.changeNumber == rust.changeNumber)
        let checked = try LocalStore(file: scratch).read()
        let unchanged = right.practice == checked.practice && right.sync == checked.sync &&
            right.games == checked.games
        try #require(unchanged)
        for item in rust.games {
            let key = item.id
            for ply in item.game.moves.indices {
                let preserved = rust.analyses[key]?.disputed(ply) == reopened.analyses[key]?.disputed(ply)
                    && rust.analyses[key]?.reportMove(at: ply)?.assessment ==
                    reopened.analyses[key]?.reportMove(at: ply)?.assessment
                try #require(preserved)
            }
        }
    }
}
