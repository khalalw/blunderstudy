import Testing
import Foundation
@testable import TrainerCore

struct StudyTests {
    let fixture = ThinkingTests()

    @Test func linkedStudyInheritsTheGamePhaseUnlessLabeled() async throws {
        let item = try InsightsTests().game("1.e4 b5 2.d3 h5 3.g4 f5 4.e5", id: 5)
        let study = try #require(Study(item: item, ply: 7, title: "Pawn advance"))
        var practice = Practice()
        practice.notebook = [study]
        var query = LabSearch()
        query.phase = .middlegame
        let games = [item.id: item]
        #expect(try await practice.searchStudies(query, games: games).map(\.id) == [study.id])
        practice.notebook?[0].metadata.phase = .opening
        #expect(try await practice.searchStudies(query, games: games).isEmpty)
        query.phase = .opening
        #expect(try await practice.searchStudies(query, games: games).map(\.id) == [study.id])
    }

    func play(_ line: String, _ study: inout Study, _ item: LibraryGame) throws {
        for san in line.split(separator: " ") {
            let move = try #require(study.position(in: item)?.parse(String(san)))
            try study.add(move, in: item)
        }
    }

    @Test func transpositionsKeepPathsAndNotesThroughPGN() throws {
        let item = try fixture.timed()
        var study = try #require(Study(item: item, ply: 0, title: "Center"))
        let original = item.game.raw
        study.note = "Initial {idea} 75% · %7B"
        try play("Nf3 d5 g3", &study, item)
        study.note = "Knight first"
        let first = study.path
        let board = try #require(study.position(in: item))
        study.go([])
        try play("g3 d5 Nf3", &study, item)
        study.note = "Pawn first\nOther order"
        let second = study.path
        #expect(second != first && study.position(in: item)?.practiceKey == board.practiceKey)
        study.go(["g2g3"])
        try play("e5", &study, item)
        study.promoteBranch()
        let text = try study.annotatedPGN(in: item)
        var copy = try #require(Study(item: item, ply: 0, title: "Imported"))
        try copy.mergePGN(text, in: item)
        #expect(try copy.annotatedPGN(in: item) == text)
        #expect(copy.note == "Initial {idea} 75% · %7B")
        copy.go(first)
        #expect(copy.note == "Knight first")
        copy.go(second)
        #expect(copy.note == "Pawn first\nOther order")
        copy.removeBranch()
        #expect(copy.nodes.contains { $0.id == first } && !copy.nodes.contains { $0.id == second })
        #expect(item.game.raw == original)
    }

    @Test func lineLimitCountsOnlyNewNodesAndRejectsPartialSaves() throws {
        let item = try fixture.timed()
        var study = try #require(Study(item: item, ply: 0, title: "Replies"))
        let start = item.game.positions[0]
        // Fill 510 moves, leaving room for only the first move of a new branch.
        outer: for first in start.legalMoves {
            let after = start.playing(first)
            for reply in after.legalMoves {
                for next in after.playing(reply).legalMoves {
                    study.go([])
                    try study.add([first, reply, next], in: item)
                    if study.nodes.count >= 511 { break outer }
                }
            }
        }
        while study.nodes.count > 511 { study.removeBranch() }
        study.go([])
        let saved = study
        let move = try #require(start.legalMoves.last)
        let reply = try #require(start.playing(move).legalMoves.first)
        #expect(throws: StorageError.self) { try study.add([move, reply], in: item) }
        #expect(study == saved)
        try study.add(move, in: item)
        study.go([])
        try study.add(move, in: item)
        #expect(study.nodes.count == 512)
    }

    @Test func wrongSourceIllegalAndPartialImportsAreAtomic() throws {
        let item = try fixture.timed()
        var study = try #require(Study(item: item, ply: 1, title: "Black"))
        try play("e6 d4 d5", &study, item)
        let text = try study.annotatedPGN(in: item)
        #expect(text.contains("1... e6"))
        #expect(!study.canPractice(item))
        #expect(study.matches(try #require(study.position(in: item)), in: item).contains(4))
        for invalid in [text.replacingOccurrences(of: "e6", with: "Qa9"), text + " (",
                        text.replacingOccurrences(of: "FEN", with: "X")] {
            do { try study.mergePGN(invalid, in: item); Issue.record("Bad study accepted") } catch {}
            #expect(try study.annotatedPGN(in: item) == text)
        }
    }

    @MainActor @Test func restoreCollectionsAndRemoveSource() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.sqlite")
        let library = Library()
        await library.open(file: file)
        let item = try fixture.timed()
        library.confirmImport([item])
        var study = try #require(Study(item: item, ply: 4, title: "French"))
        study.collection = "Opening"
        try play("e5", &study, item)
        study.note = "Try closing"
        #expect(library.saveStudy(study))
        #expect(library.saveStudy(study, resumeSeconds: 3))
        let restored = Library()
        await restored.open(file: file)
        let prior = try #require(restored.practice.studies.first)
        #expect(prior.returns == 1 && prior.note == "Try closing" && prior.path == study.path)
        let drill = try StudyDrill(study: prior, item: item, side: .white, start: [], lines: [prior.mainLine])
        try #require(restored.enrollStudy(drill))
        let deletion = restored.deletion(of: item)
        #expect(deletion.studies == 1 && deletion.attempts == 0)
        #expect(deletion.reviews == 1)
        restored.edit { $0.removeCollection("Opening") }
        restored.remove(deletion)
        #expect(restored.problem != nil)
        #expect(restored.practice.studies.first?.collection == "" && restored.games.count == 1)
        #expect(restored.practice.attempts.isEmpty && restored.practice.schedule.isEmpty)
        restored.remove(item)
        #expect(restored.practice.studyCards?.isEmpty != false)
        #expect(restored.practice.studies.isEmpty && restored.practice.measurements?.studyViews?.isEmpty == true)
    }
}
