import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct LabCatalogTests {
    let fen = "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"

    @Test func previewKeepsBlindPositionsHiddenAndNeverCommitsAReview() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        let line = try LabLine(start: Position(fen: "8/5pk1/1r4p1/3p4/3P4/2R3P1/5PK1/8 b - - 0 1"))
        let blind = LabExercise(source: .reference("fixture", 1, 0), line: line, goal: .draw, evidence: "Fixture")
        var saved = LabExercise(source: .study("Private title"), line: line, goal: .draw, evidence: "Fixture")
        saved.savedByPlayer = true
        func preview() async throws -> LabSuggestion? {
            try await library.labPreview(linked: ["fixture"], engineAvailable: true, at: now)
        }
        try #require(library.edit { $0.editLab { $0.insert(blind) } })
        #expect(try await preview() == nil)
        try #require(library.edit { $0.editLab { $0.insert(saved) } })
        #expect(try await library.labPreview(linked: [], engineAvailable: false, at: now) == nil)
        // A different source with the same layout must not replace the selected history.
        #expect(try await preview() == nil)
        let ready = try #require(try await library.labPreview(linked: [], engineAvailable: true, at: now))
        #expect(ready.exercise == saved && ready.selection == .fresh && ready.exercise.side == .black)
        try #require(library.edit { practice in
            practice.editLab { book in
                book.schedule(saved, success: false, at: now, in: LabRun(seed: saved, selection: .fresh, now: now))
            }
        })
        let revision = library.changeNumber
        let book = library.lab
        #expect(try await preview() == nil)
        let due = try #require(try await library.labPreview(linked: [], engineAvailable: true,
                                                         at: now.addingTimeInterval(86400)))
        #expect(due.selection == .due && due.exercise == saved)
        let task = Task { try await library.labPreview(linked: [], engineAvailable: true) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(library.changeNumber == revision && library.lab == book)
        #expect(library.practice.measurements == nil && library.practice.attempts.isEmpty)
    }

    @Test func studyRequiresACompleteHistoryAndOfflineSource() async throws {
        let study = try await LabStudy.parse(name: "  Composition  ", original: Data(fen.utf8), ply: 0)
        #expect(study.source == .study("Composition"))
        let prefix = "[SetUp \"1\"]\n[FEN \"5k2/8/8/3K4/8/8/8/R7 w - - 0 1\"]\n\n1.Ra2 Ke8 "
        let raw = Data((prefix + "1-0\n").utf8)
        let pgn = try await LabStudy.parse(name: "Club", original: raw, ply: 1)
        #expect(pgn.line.clock == 1 && pgn.line.moves.count == 1 && pgn.original == raw)
        for text in [prefix + "*", "8/k1P5/2K5/8/8/8/8/8 w - - 3 1", "unplayable", Position().fen] {
            await #expect(throws: LabError.self) {
                _ = try await LabStudy.parse(name: "Demo", original: Data(text.utf8), ply: 0)
            }
        }
    }

    @Test func differentHistoriesRemainDistinctAfterGrouping() throws {
        let root = try LabLine(start: Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"))
        var second = root
        for text in ["Ra2", "Ke8", "Ra1", "Kf8"] {
            second.append(try #require(second.board.parse(text)))
        }
        var book = LabBook()
        let a = LabExercise(source: .reference("a", 7, 0), line: root, goal: .win, evidence: "test")
        let b = LabExercise(source: .reference("b", 8, 4), line: second, goal: .win, evidence: "test")
        book.insert(a)
        book.insert(a)
        book.insert(b)
        #expect(book.positions(linked: ["a", "b"]).count == 1)
        #expect(book.positions(linked: ["a", "b"]).first?.choices.map { $0.line.clock } == [0,4])
        #expect(book.positions(linked: ["b"]).first?.choices.first?.source == b.source)
        #expect(book.positions(linked: ["c"]).isEmpty)
        let personal = LabExercise(source: .personal("game", 0), line: root, goal: .win, evidence: "test")
        book.insert(personal)
        book.removeGame("game")
        #expect(book.positions(linked: []).isEmpty)
        #expect(book.positions(linked: ["a", "b"]).first?.choices.count == 2)
    }

    private func repeatedEnding() throws -> Game {
        // White loses until the rook steps next to the king on c2.
        let pgn = """
        [SetUp "1"]
        [FEN "7k/8/8/8/8/3r4/8/K7 w - - 0 1"]
        [Result "1/2-1/2"]

        1.Kb1 Rd4 2.Ka1 Rd2 3.Kb1 Rc2 4.Ka1 Rd2 5.Kb1 Rc2
        6.Ka1 Rd2 7.Kb1 Rc2 8.Ka1 Rd2 9.Kb1 Rc2 10.Ka1 Rd2 11.Kb1 Rc2 1/2-1/2
        """
        return try #require(PGN.parse(Data(pgn.utf8)).games.first)
    }

    @Test func incrementalHistoryStopsAtAutomaticDraw() throws {
        let game = try repeatedEnding()
        var line = try LabLine(start: game.positions[0])
        let legal = line.advance(to: 1, in: [Move(0, 63)])
        #expect(!legal)
        for ply in [0, 2, 4, 6] {
            let advanced = line.advance(to: ply, in: game.moves)
            #expect(advanced)
            #expect(line.boards == Array(game.positions.prefix(ply + 1)))
        }
        let candidate = line
        let finished = line.advance(to: game.moves.count, in: game.moves)
        #expect(!finished)
        #expect(line.ended == .draw && line.moves.count == 20)
        #expect(candidate.ended == nil && candidate.moves.count == 6)
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func laterGoalSurvivesAutomaticDrawInSuffix() async throws {
        let game = try repeatedEnding()
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let tables = EndgameTables.shared
        let starters = try await tables.starters(games: [item], practice: Practice(), analyses: [:])
        let seed = try #require(starters.first { $0.source == .personal(item.id, 6) })
        #expect(seed.goal == .draw && seed.line.moves == Array(game.moves.prefix(6)))

        let row = ReferenceRecord(id: 1, fen: game.positions[0].fen, result: "1/2-1/2",
            plies: game.moves.count, data: try ReferenceReplay.pack(game.san, from: game.positions[0]).moves,
            white: nil, black: nil, event: nil, year: nil)
        let (_, results) = try await tables.scanRows([row], digest: "test", from: LabScan(), capacity: 1)
        #expect(results.first?.source == .reference("test", 1, 1))
        #expect(results.first?.goal == .win)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func realScanCancellationRestartAndRelink() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func makeSource(_ name: String) async throws -> ReferenceSource {
            let url = folder.appendingPathComponent(name + ".pgn")
            let pgn = """
                [Event "Opening \(name)"]

                1. e4 1-0

                [Event "Unfinished"]

                1. e4 *

                [Event "Ending"]
                [SetUp "1"]
                [FEN "\(fen)"]

                1. c8=Q 1/2-1/2
                """
            try Data(pgn.utf8).write(to: url)
            let source = try await ReferenceSource.importPGN(url, directory: folder)
            #expect(source.count == 2 && source.skipped == 1)
            return source
        }
        let a = try await makeSource("a")
        let b = try await makeSource("b")
        let file = folder.appendingPathComponent("lab.sqlite")
        let initial = Library()
        await initial.open(file: file)
        #expect(try await initial.scanLab(a, limit: 1))
        let first = initial.lab.scan(a.id)
        #expect(first.checked == 1 && first.rejected == 0 && first.cursor == 1 && !first.complete)
        let cancelled = Task { try await initial.scanLab(a) }
        cancelled.cancel()
        do { _ = try await cancelled.value; Issue.record("Cancelled work was published") }
        catch is CancellationError {}
        let resumed = Library()
        await resumed.open(file: file)
        #expect(resumed.lab.scan(a.id) == first)
        #expect(try await resumed.scanLab(a))
        #expect(resumed.lab.scan(a.id).complete && resumed.lab.scan(a.id).checked == 2)
        #expect(resumed.lab.scan(a.id).cursor == 3 && resumed.lab.scan(a.id).rejected == 0)
        #expect(resumed.lab.scan(b.id).checked == 0)
        #expect(try await resumed.scanLab(b))
        let both: Set<String> = [a.id,b.id]
        #expect(resumed.lab.positions(linked: both).first?.choices.count == 2)
        let study = try await LabStudy.parse(name: "Own", original: Data(fen.utf8), ply: 0)
        try await resumed.saveStudy(study, using: LocalEngine())
        try FileManager.default.removeItem(at: a.file)
        #expect(throws: (any Error).self) { try a.checkFile() }
        let final = Library()
        await final.open(file: file)
        let choices = final.lab.positions(linked: [b.id])
        #expect(choices.count == 1 && choices.first?.choices.count == 2)
        #expect(final.lab.catalog?.entries.last?.original == study.original)
        #expect(final.games.isEmpty && final.lab.history.isEmpty && final.practice.schedule.isEmpty)
    }
    #endif
}
