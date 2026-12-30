import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct StudyDocumentTests {
    let fen = "8/8/8/3k4/4p3/4P3/5K2/8 b - - 0 1"

    @Test func studyFilesRequireRegularFilesAndRespectBothByteLimits() throws {
        let folder = FileManager.default.temporaryDirectory
        let file = folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for url in [folder, URL(fileURLWithPath: "/dev/null"), URL(string: "https://example.invalid/file.pgn")!] {
            #expect(throws: CocoaError.self) { try StudyDocument.readFile(url) }
            #expect(throws: CocoaError.self) { try StudyDocument.readFile(url, collection: true) }
        }
        let diagram = Data(fen.utf8)
        try diagram.write(to: file)
        #expect(try StudyDocument.readFile(file) == diagram)
        let single = Data(repeating: 32, count: StudyDocument.importLimit)
        try single.write(to: file)
        #expect(try StudyDocument.readFile(file).count == single.count)
        let batch = single + Data([10])
        try batch.write(to: file)
        #expect(throws: StorageError.self) { try StudyDocument.readFile(file) }
        #expect(try StudyDocument.readFile(file, collection: true) == batch)
        try Data(repeating: 32, count: StudyExchangeRecord.fileLimit + 1).write(to: file)
        #expect(throws: StorageError.self) { try StudyDocument.readFile(file, collection: true) }
    }

    var details: LabMetadata {
        var value = LabMetadata(title: "Blocked pawns — King penetration and zugzwang")
        value.collection = "Personal endings"
        value.source = "Notebook"
        value.author = "Example"
        value.location = "Chapter 4, p. 20"
        value.book = true
        value.concepts = "Blocked pawns, king penetration, outflanking, zugzwang"
        value.tags = "study, key squares"
        value.objective = .convert
        return value
    }

    @Test func diagramsKeepSeparateProvenanceAcrossSaveEditAndDeletion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.sqlite")
        let library = Library()
        await library.open(file: file)
        let board = try Position(fen: fen)
        var first = try Study(position: board, metadata: details, captured: true)
        var other = details
        other.source = "Duplicate example"
        other.location = "Page 83"
        let second = try Study.importing(fen, metadata: other)
        #expect(first.id != second.id && first.source == nil && first.document?.captured == true)
        #expect(library.saveStudy(first))
        #expect(library.saveStudy(second))
        #expect(library.practice.measurements?.studyViews?.count == 1)
        var edited = details
        edited.source = "New attribution"
        edited.title = "Later title"
        try first.updateMetadata(edited)
        first.note = "Walk around the wall"
        #expect(library.saveStudy(first))
        let copy = Library()
        await copy.open(file: file)
        #expect(copy.practice.studies.count == 2 && copy.games.isEmpty)
        let saved = try #require(copy.practice.studies.first)
        #expect(saved.id == first.id && saved.document?.source == "Notebook" && saved.metadata == edited)
        #expect(saved.note == first.note && saved.position(in: nil)?.fen == fen)
        #expect(copy.practice.attempts.isEmpty && copy.practice.schedule.isEmpty && copy.lab.cards.isEmpty)
        #expect(try ReferenceExposure(games: [], practice: copy.practice).contains(board))
        var query = LabSearch()
        query.text = "WALL EXamp OUTFLank p. 20 key Later"
        query.collection = "PERSONAL endings"
        query.origin = .book
        query.objective = .convert
        query.phase = .endgame
        query.material = .pawns
        #expect(try await copy.practice.searchStudies(query, games: [:]).map(\.id) == [first.id])
        query.text = "8/8/8/3k4/4p3/4P3/5K2/8 b - - 7 12"
        #expect(try await copy.practice.searchStudies(query, games: [:]).count == 2)
        query.exactFEN = true
        #expect(try await copy.practice.searchStudies(query, games: [:]).isEmpty)
        query.text = fen
        #expect(try await copy.practice.searchStudies(query, games: [:], hidden: [board.practiceKey]).isEmpty)
        #expect(copy.edit { $0.removeStudy(first.id) })
        #expect(copy.practice.studies.map(\.id) == [second.id])
    }

    @Test func annotatedOpenStudyRetainsBranchesAndRejectsBadMerges() async throws {
        let text = """
        [Event "Independent example"]
        [Result "*"]

        1. e4 e5 2. Nf3 Nc6 3. Bc4 {Develop} (3. Bb5 {Pressure} a6) 3... Bc5 *
        """
        var meta = LabMetadata(title: "Development")
        meta.phase = .opening
        meta.objective = .plan
        var value = try Study.importing(text, metadata: meta)
        let path = ["e2e4","e7e5","g1f3","b8c6"]
        let child = path + ["f1b5"]
        #expect(value.children(of: path).map(\.note) == ["Develop", "Pressure"])
        value.go(child)
        let position = try #require(value.position(in: nil))
        let line = try value.legalLine(in: nil)
        #expect(line.moves.map(\.uci) == child && line.board == position)
        #expect(try AnalysisBoard(line: line).history.moves == line.moves)
        let originalTree = try value.annotatedPGN(in: nil)
        for malformed in [text + " 1. e4", text.replacingOccurrences(of: "a6", with: "Qa9"), "[SetUp \"1\"]\n\n1. a4 *"] {
            do {
                try value.mergePGN(malformed, in: nil)
                Issue.record("Accepted malformed variation")
            } catch {}
            #expect(try value.annotatedPGN(in: nil) == originalTree)
        }
        value.note = "Keep both ideas"
        #expect(value.document?.original == text)
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.saveStudy(value))
        #expect(library.games.isEmpty && library.practice.attempts.isEmpty && library.lab.catalogCount == 0)
        #expect(try await library.practice.searchStudies(LabSearch(), games: [:], hidden: [position.practiceKey]).isEmpty)
        await #expect(throws: LabError.invalid) {
            try await library.startStudyEnding(value, engine: LocalEngine(), settings: LabSettings())
        }
        #expect(library.lab.current == nil)
    }

    @Test func mirroredStudyIsExcludedFromUnfamiliarLabPractice() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let root = try LabProgressionTests().missedPosition()
        let example = try Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1")
        let reflected = try Position(fen: "2k5/8/8/4K3/8/8/8/7R w - - 0 1")
        let option = LabExercise(source: .study("Other"), line: try LabLine(start: reflected),
                                 goal: .win, evidence: EndgameTables.catalog)
        #expect(library.unfamiliar(for: root, from: [option]) != nil)
        let value = try Study(position: example, metadata: .init(title: "Rook ending"))
        #expect(library.saveStudy(value))
        #expect(library.saveStudy(value, resumeSeconds: 1))
        #expect(library.lab.views?.count == 1 && library.unfamiliar(for: root, from: [option]) == nil)
        #expect(library.lab.cards.isEmpty && library.lab.history.isEmpty)
        #expect(library.startLab(option, selection: .chosen))
        let run = try #require(library.lab.current)
        library.displayLab(run)
        let observation = try #require(library.practice.measurements?.records.last)
        #expect(observation.priorBoard == false && observation.priorFamily == true)
    }

    @Test func browsingIsSeparateFromPracticeAndCreationOrder() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        let first = try Study.importing(fen, metadata: details, now: now)
        let second = try Study.importing(fen, metadata: details, now: now.addingTimeInterval(1))
        try #require(library.saveStudy(first, now: now))
        try #require(library.saveStudy(second, now: now.addingTimeInterval(1)))
        try #require(library.saveStudy(first, resumeSeconds: 3, now: now.addingTimeInterval(6)))
        var query = LabSearch()
        query.activity = .new
        #expect(try await library.practice.searchStudies(query, games: [:]).map(\.id) == [second.id, first.id])
        query.order = .studied
        #expect(try await library.practice.searchStudies(query, games: [:]).map(\.id) == [first.id, second.id])
    }

    @Test func endingSetupAloneIsNotAnAttempt() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let study = try Study.importing(fen, metadata: details)
        try #require(library.saveStudy(study))
        var seed = LabExercise(source: .study(study.title), line: try LabLine(start: Position(fen: fen)),
                               goal: .win, evidence: EndgameTables.catalog)
        seed.studyID = study.id
        try #require(library.startLab(seed, selection: .chosen))
        let run = try #require(library.lab.current)
        library.displayLab(run)
        try #require(library.leaveLab(run.token, end: true, seconds: 15))
        var query = LabSearch()
        query.activity = .new
        let unattempted = try await library.practice.searchStudies(query, games: [:])
        #expect(unattempted.first?.id == study.id && unattempted.first?.lastPractice == nil)
        #expect(library.lab.studyRuns(study.id).isEmpty && library.lab.cards.isEmpty)
    }

    @Test func newStudyPositionsDoNotHideTheNextReviewOrMakeAChapterDue() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        let study = try Study.importing("1. e4 e5 2. Nf3 *", metadata: .init(title: "Development"))
        try #require(library.saveStudy(study))
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
        try #require(library.enrollStudy(drill, now: now))
        var due = LabSearch()
        due.activity = .due
        let fresh = try await library.practice.searchStudies(LabSearch(), games: [:], now: now)
        #expect(fresh.first?.newPositions == 2 && fresh.first?.review == nil)
        #expect(try await library.practice.searchStudies(due, games: [:], now: now).isEmpty)

        try #require(library.beginStudyReviews(minutes: 5, now: now))
        let session = try #require(library.practice.daily)
        let prompt = try #require(library.studyPrompt)
        try #require(library.answerStudy(prompt, move: nil, session: session, now: now))
        try #require(library.advanceToday(session, seconds: 1, finish: true, now: now))
        let tomorrow = now.addingTimeInterval(86400)
        let mixed = try await library.practice.searchStudies(LabSearch(), games: [:], now: now)
        #expect(mixed.first?.newPositions == 1 && mixed.first?.review == tomorrow)
        #expect(try await library.practice.searchStudies(due, games: [:], now: now).isEmpty)
        let ready = try await library.practice.searchStudies(due, games: [:], now: tomorrow)
        #expect(ready.first?.id == study.id && ready.first?.newPositions == 1)
    }

    @Test func numericCastlingIsNotAMoveNumber() throws {
        let text = """
        [SetUp "1"]
        [FEN "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"]

        1.0-0 1...0-0-0 *
        """
        let study = try Study.importing(text, metadata: LabMetadata(title: "Both castles"))
        #expect(study.nodes.last?.id == ["e1g1", "e8c8"])
        let separate = text.replacingOccurrences(of: "1.0-0 1...0-0-0", with: "1. 0-0 0-0-0")
        let copy = try Study.importing(separate, metadata: LabMetadata(title: "Both castles"))
        #expect(copy.nodes.last?.id == study.nodes.last?.id)
    }

    @Test func legacyStudyDecodesWithOriginalSourceAndLongTitle() throws {
        let item = try ThinkingTests().timed()
        let title = String(repeating: "X", count: 160)
        let entry = try #require(Study(item: item, ply: 1, title: title))
        let data = try JSONEncoder().encode(entry)
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String:Any])
        old.removeValue(forKey: "metadata")
        old["title"] = title
        old["collection"] = "Archive"
        let restored = try JSONDecoder().decode(Study.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(restored.id == entry.id && restored.source == .game(item.id, 1))
        #expect(restored.title == title && restored.collection == "Archive" && restored.valid(in: item))
        #expect(restored.document == nil && !restored.valid(in: nil))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func verifyFromNotebookPreservesOneCardAndSurvivesMetadataChanges() async throws {
        let library = Library(), engine = LocalEngine()
        library.useTemporaryLibrary()
        var first = try Study.importing(fen, metadata: details)
        let duplicate = try Study.importing(fen, metadata: details)
        #expect(library.saveStudy(first))
        #expect(library.saveStudy(duplicate))
        try await library.startStudyEnding(first, engine: engine, settings: LabSettings())
        let run = try #require(library.lab.current)
        #expect(run.side == .black && run.seed.goal == .win && run.seed.studyID == first.id)
        #expect(!library.canBrowse(first) && !library.canBrowse(duplicate))
        library.displayLab(run)
        #expect(library.practice.measurements?.records.last?.priorBoard == true)
        let move = try await engine.labHint(run)
        #expect(library.revealLabHint(move, token: run.token))
        #expect(library.leaveLab(try #require(library.lab.current).token, end: true))
        let due = try #require(library.lab.cards[run.seed.key]?.card.due)
        first.collection = "Different shelf"
        first.title = "New label"
        #expect(library.saveStudy(first))
        var query = LabSearch()
        query.activity = .due
        #expect(try await library.practice.searchStudies(query, games: [:], now: due).map(\.id) == [first.id])
        #expect(library.lab.cards.count == 1 && library.lab.cards[run.seed.key]?.card.due == due)
        #expect(library.lab.studyRuns(first.id).map(\.id) == [run.id])
        #expect(library.lab.catalogCount == 0)
    }
}
