import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct LabSearchTests {
    let fen = "8/8/8/3k4/4p3/4P3/5K2/8 b - - 0 1"
    let title = "Blocked pawns — King penetration and zugzwang"

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func verifyFindEditAndResumeStudyWithRealTables() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.sqlite")
        let library = Library(), engine = LocalEngine()
        await library.open(file: file)
        var metadata = LabMetadata(title: title)
        metadata.concepts = "Blocked pawns, king penetration, outflanking, zugzwang"
        let study = try await LabStudy.parse(name: title, original: Data(fen.utf8), ply: 0)
        try await library.saveStudy(study, metadata: metadata, using: engine)
        let change = library.changeNumber
        var query = LabSearch()
        query.material = .pawns
        query.activity = .new
        query.origin = .imported
        query.goal = .win
        query.exact = true
        for text in [title, "zugZwa", "BLOCKED paw", "penetration outflank", "king and pawn", "KPvKP", fen,
                     "8/8/8/3k4/4p3/4P3/5K2/8 b - - 7 14"] {
            query.text = text
            let results = try await library.lab.search(query, linked: [:])
            #expect(results.count == 1 && results.first?.choices.count == 1)
        }
        let matches = try await library.lab.search(query, linked: [:])
        let item = try #require(matches.first?.choices.first)
        let seed = item.seed
        #expect(seed.side == .black && seed.goal == .win && item.exact)
        query.text = "8/8/8/3k4/4p3/4P3/5K2/8 w - - 0 1"
        #expect(try await library.lab.search(query, linked: [:]).isEmpty)
        #expect(library.changeNumber == change && library.lab.views == nil)
        let position = seed.line.board
        #expect(library.sawLabBoard(position, source: seed.source, screen: .study, ply: 0))
        #expect(library.startLab(seed, selection: .chosen))
        let run = try #require(library.lab.current)
        library.displayLab(run)
        #expect(library.practice.measurements?.records.last?.priorBoard == true)
        #expect(!library.canPreviewLab(position))
        #expect(!(library.sawLabBoard(position, source: seed.source, screen: .study, ply: 0)))
        #expect(try await library.lab.search(LabSearch(), linked: [:], hidden: library.hiddenLabBoards).isEmpty)
        let move = try await engine.labHint(run)
        #expect(library.revealLabHint(move, token: run.token))
        #expect(library.leaveLab(try #require(library.lab.current).token, end: true))
        let due = try #require(library.lab.cards[seed.key]?.card.due)
        metadata.title = "Winter study"
        metadata.source = "Original position"
        metadata.location = "Example 4"
        metadata.collection = "Tuesday"
        metadata.notes = "Look for a route"
        metadata.tags = "pawn wall, workshop"
        try library.updateLabMetadata(metadata, for: item)
        #expect(throws: LabError.changed) { try library.updateLabMetadata(metadata, for: item) }

        let restored = Library()
        await restored.open(file: file)
        #expect(restored.lab.history.map(\.id) == [run.id])
        #expect(restored.lab.history.first?.assisted == true)
        #expect(restored.lab.cards.count == 1 && restored.lab.cards[seed.key]?.card.due == due)
        #expect(restored.lab.catalog?.entries.count == 1 && restored.lab.catalog?.entries.first?.original == Data(fen.utf8))
        #expect(try ReferenceExposure(games: [], practice: restored.practice).contains(position))
        query = LabSearch()
        query.text = "WINTER route worksh EXAMPLE"
        query.concept = "Outflanking"
        query.collection = "tuesday"
        query.activity = .due
        #expect(try await restored.lab.search(query, linked: [:], now: due.addingTimeInterval(-1)).isEmpty)
        let found = try await restored.lab.search(query, linked: [:], now: due)
        let result = try #require(found.first?.choices.first)
        #expect(result.metadata == metadata && result.seed.source == seed.source && result.seed.key == seed.key)
        #expect(result.lastPractice == run.started)
        #expect(restored.startLab(result.seed, selection: .chosen, now: due))
        #expect(restored.revealLabHint(move, token: try #require(restored.lab.current).token, now: due))
        #expect(restored.lab.cards[seed.key]?.card.due == due && restored.lab.cards[seed.key]?.card.reps == 1)
        #expect(restored.lab.current?.selection == .chosen)
    }

    @Test func filterBySourceBeforeGroupingAndKeepHistoriesDistinct() async throws {
        let start = try LabLine(start: Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"))
        var revisited = start
        for token in ["Ra2", "Ke8", "Ra1", "Kf8"] {
            revisited.append(try #require(revisited.board.parse(token)))
        }
        let one = LabExercise(source: .study("Same label"), line: start, goal: .win, evidence: EndgameTables.catalog)
        let two = LabExercise(source: one.source, line: revisited, goal: .win, evidence: "Estimate")
        let ref = LabExercise(source: .reference("linked", 1, 0), line: start, goal: .win, evidence: EndgameTables.catalog)
        var details = LabMetadata(title: "Book position")
        details.author = "Silman"
        details.book = true
        details.location = "Chapter 3"
        details.concepts = "Lucena, lucena, Philidor"
        #expect(details.conceptNames == ["Lucena", "Philidor"])
        var book = LabBook()
        book.insert(one, original: Data([1]), metadata: details)
        book.insert(two, original: Data([2]), metadata: LabMetadata(title: "Second ending"))
        book.insert(ref)
        let date = Date.now
        var run = LabRun(seed: one, selection: .chosen, now: date)
        book.current = run
        let linked = ["linked": "Club"]
        var query = LabSearch()
        let all = try await book.search(query, linked: linked)
        #expect(all.count == 1 && all[0].choices.count == 3)
        query.text = "club"
        #expect(try await book.search(query, linked: [:]).isEmpty)
        query.origin = .reference
        #expect(try await book.search(query, linked: linked).first?.choices.first?.seed.source == ref.source)
        query.text = "second Silman"
        query.origin = .any
        #expect(try await book.search(query, linked: linked).isEmpty)
        query.text = "ROOK endgames Chapter 3 sil Luc"
        query.origin = .book
        query.activity = .attempted
        // A setup visit is distinct from a submitted move on that legal prefix.
        #expect(try await book.search(query, linked: linked).isEmpty)
        let move = try #require(start.board.parse("Ra2"))
        let played = run.play(move, now: date)
        try #require(played)
        book.current = run
        book.leave(end: true, seconds: 5, now: date)
        book.schedule(one, success: false, at: date, in: run)
        #expect(try await book.search(query, linked: linked).first?.choices.count == 1)
        query = LabSearch()
        query.activity = .due
        #expect(try await book.search(query, linked: linked, now: date.addingTimeInterval(86400)).first?.choices.count == 1)
        query.activity = .new
        query.exact = false
        let new = try await book.search(query, linked: linked)
        #expect(new.first?.choices.first?.seed.line.clock == 4)
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.edit { $0.labRecord = book })
        let match = try #require(new.first?.choices.first)
        var edit = match.metadata
        edit.notes = String(repeating: "z", count: 4097)
        #expect(throws: StorageError.self) { try library.updateLabMetadata(edit, for: match) }
        edit.notes = "test"
        try library.updateLabMetadata(edit, for: match)
        #expect(library.lab.catalog?.entries.first?.metadata == details)
        #expect(library.lab.catalog?.entries[1].metadata == edit)
    }

    @Test func manualSaveRemainsVisibleWithoutExposingReservedSibling() async throws {
        let line = try LabLine(start: Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"))
        let held = LabExercise(source: .reference("linked", 8, 0), line: line, goal: .win, evidence: EndgameTables.catalog)
        let mirror = try LabLine(start: Position(fen: "2k5/8/8/4K3/8/8/8/7R w - - 0 1"))
        var manual = LabExercise(source: .study("Manual"), line: mirror, goal: .win, evidence: EndgameTables.catalog)
        manual.savedByPlayer = true
        let other = try LabLine(start: Position(fen: "5k2/8/8/3K4/8/8/8/1R6 w - - 0 1"))
        let root = LabExercise(source: .study("Other"), line: other, goal: .win, evidence: EndgameTables.catalog)
        let library = Library()
        library.useTemporaryLibrary()
        var catalog = LabCatalog()
        catalog.add(held, reserve: true)
        #expect(library.edit { $0.editLab { $0.catalog = catalog } })
        #expect(library.unfamiliar(for: root, from: [held]) != nil)
        catalog.add(manual)
        let linked = ["linked":"Hidden"]
        #expect(library.edit { $0.editLab { $0.catalog = catalog } })
        let matches = try await library.lab.search(LabSearch(), linked: linked)
        #expect(matches.count == 1 && matches.first?.choices.first?.seed.source == manual.source)
        #expect(library.unfamiliar(for: root, from: [held]) == nil)
        catalog.entries[1].reserved = true
        #expect(library.edit { $0.editLab { $0.catalog = catalog } })
        #expect(library.lab.positions(linked: ["linked"]).first?.choices.first?.source == manual.source)
        #expect(library.unfamiliar(for: root, from: [held]) == nil)
    }

    @Test func legacyCatalogAndPausedRunSurviveEditingAnotherSource() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.sqlite")
        let library = Library()
        await library.open(file: file)
        let old = LabExercise(source: .study("Legacy"), line: try LabLine(start: Position(fen: fen)),
                              goal: .win, evidence: EndgameTables.catalog)
        let runSeed = LabExercise(source: .study("Paused"), line: try LabLine(start:
            Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1")), goal: .win, evidence: EndgameTables.catalog)
        // Nil optional fields are absent on disk, matching the pre-metadata catalog.
        let entries = [LabEntry(seed: old, original: Data(fen.utf8), reserved: false),
                       LabEntry(seed: runSeed, reserved: false)]
        #expect(library.edit { $0.editLab { $0.catalog = LabCatalog(entries: entries) } })
        #expect(library.startLab(runSeed, selection: .chosen))
        let run = try #require(library.lab.current)
        let second = Library()
        await second.open(file: file)
        let results = try await second.lab.search(LabSearch(), linked: [:], hidden: second.hiddenLabBoards)
        let item = try #require(results.first?.choices.first)
        #expect(results.count == 1 && item.metadata.title == "Legacy")
        try second.updateLabMetadata(LabMetadata(title: "Revised"), for: item)
        let last = Library()
        await last.open(file: file)
        #expect(last.lab.current?.id == run.id && last.lab.current?.token == run.token)
        #expect(last.lab.catalog?.entries.first?.added == nil)
        #expect(last.lab.catalog?.entries.first?.metadata?.title == "Revised")
        #expect(last.lab.history.isEmpty && last.lab.cards.isEmpty)
    }

    @Test func largeLibraryAndCancellation() async throws {
        let line = try LabLine(start: Position(fen: fen))
        let entries = (0..<5000).map { index in
            LabEntry(seed: LabExercise(source: .study("Study \(index)"), line: line, goal: .win,
                                       evidence: EndgameTables.catalog), reserved: false)
        }
        let book = LabBook(catalog: LabCatalog(entries: entries))
        var query = LabSearch()
        query.text = "Study 4999"
        let start = ContinuousClock.now
        let matches = try await book.search(query, linked: [:])
        print("Search 5,000 synthetic sources · \(start.duration(to: .now))")
        #expect(matches.count == 1 && matches.first?.choices.count == 1)
        let task = Task { try await book.search(LabSearch(), linked: [:]) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Canceled search returned results") }
        catch is CancellationError {}
    }
}
