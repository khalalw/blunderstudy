#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct PreparationDrillTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let library = Library()
    private let engine = LocalEngine()
    private let fixture = MixedDecisionTests()
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }
    private var store: ReferencePuzzleStore { ReferencePuzzleStore(file: folder.appendingPathComponent("References.sqlite")) }

    private func game(_ moves: String = "1.e4 e5 2.Nf3 Nc6 3.Nxe5 0-1", side: BoardPerspective = .white) throws -> LibraryGame {
        let item = try fixture.fixture(moves, side: side)
        return LibraryGame(game: item.game, side: side, imported: .distantPast)
    }

    private func saved(_ item: LibraryGame, at ply: Int) throws -> OpeningEntry {
        library.confirmImport([item])
        func entry() throws -> OpeningEntry {
            let coverage = OpeningCoverage(games: library.games, analyses: [:], practice: library.practice,
                                           pool: MaterialPool(item), side: item.side, days: nil)
            return try #require(coverage.entries.first { $0.example.ply == ply })
        }
        let gap = try entry()
        try #require(library.edit { $0.prepare(item.game.moves[ply], for: gap) })
        return try entry()
    }

    private func verify(_ line: LabLine) throws -> StudyVerification {
        #expect(line.moves.map(\.uci) == ["e2e4", "e7e5", "g1f3", "b8c6"])
        let best = try fixture.trial(line, "Bc4 Nf6 O-O Be7", 550)
        let alternative = try fixture.trial(line, "Nc3 Nf6 Bc4 Be7", 495)
        let miss = try fixture.trial(line, "Nxe5 Nxe5", 130)
        let proof = try #require(MixedDetector.practical(line, trials: [best, alternative, miss]))
        let evidence = try #require(StudyProof.qualify(proof, at: line.board, mode: .practical))
        return StudyVerification(notebook: nil, connection: nil, evidence: evidence, root: line,
                                 history: line, mode: .practical, source: "Synthetic verifier")
    }

    @Test(arguments: ["Nc3", "Nxe5"])
    func theGameMoveHasNoAuthorityAndRecallIsUnchanged(answer: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.open(file: file)
        let item = try game()
        let entry = try saved(item, at: 2)
        let move = try #require(entry.prepared)
        try #require(library.edit { _ = $0.recall(move, for: entry) })
        let due = try #require(library.practice.repertoire?[entry.id]?.card?.due)
        let run = PreparationDrill(target: .response(entry.id), side: .white, pool: MaterialPool(item),
                                   library: library, engine: engine, store: store)
        try await run.next(sources: [], directory: folder, verify: verify)
        let turn = try #require(run.current)
        #expect(turn.before == item.game.positions[3] && turn.reply == item.game.moves[3])
        #expect(turn.position == item.game.positions[4] && turn.feedback == nil)
        #expect(library.practice.preparationResults == nil && library.practice.attempts.isEmpty)
        let selected = try #require(turn.position.parse(answer))
        try run.commit(selected, turnID: turn.id)
        try await run.checkAnswer(turnID: turn.id)
        let feedback = try #require(run.current?.feedback)
        let expected: Assessment.Grade = answer == "Nc3" ? .sound : .miss
        #expect(feedback.decision.grade == expected && feedback.example == "Nxe5")
        #expect(feedback.decision.solution == "Bc4" && feedback.decision.alternatives == ["Nc3"])
        #expect(!feedback.reference && feedback.source.contains("Fixture"))
        #expect(throws: LabError.changed) { try run.commit(move, turnID: turn.id) }

        let reopened = Library()
        await reopened.open(file: file)
        let result = try #require(reopened.practice.preparationResults?[turn.position.practiceKey])
        #expect(result.grade == expected && result.move == selected.uci && !result.reference)
        #expect(reopened.practice.attempts.isEmpty && reopened.practice.schedule.isEmpty)
        #expect(reopened.practice.repertoire?[entry.id]?.card?.due == due)
        #expect(reopened.games.first?.game.raw == item.game.raw)
        let retry = PreparationDrill(target: .response(entry.id), side: .white, pool: MaterialPool(item),
                                     library: reopened, engine: engine, store: store)
        try await retry.next(sources: [], directory: folder) { _ in Issue.record("Repeated decision"); return nil }
        #expect(retry.current == nil && !retry.hasMore)
    }

    @Test(arguments: [true, false])
    func pausedEndingReservesOnlyItsOwnDrillPosition(matching: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        library.useTemporaryLibrary()
        let item = try game()
        let entry = try saved(item, at: 2)
        let target = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(4)))
        let other = try LabLine(start: Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"))
        let seed = LabExercise(source: .study("Fixture"), line: matching ? target : other, goal: .draw, evidence: "Fixture")
        try #require(library.startLab(seed))
        let drill = PreparationDrill(target: .response(entry.id), side: .white, pool: MaterialPool(item),
                                     library: library, engine: engine, store: store)
        try #require(drill.available)
        try await drill.next(sources: [], directory: folder) { line in
            #expect(!matching)
            return try verify(line)
        }
        #expect(drill.current?.position == (matching ? nil : target.board))
        #expect(library.hasPausedLab)
    }

    @Test func chapterUsesLocalReferenceAndRecordsExposureWithoutPersonalImport() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.open(file: file)
        let sourceFile = folder.appendingPathComponent("Club.pgn")
        try game().game.raw.write(to: sourceFile)
        let source = try await ReferenceSource.importPGN(sourceFile, directory: folder)
        _ = try await ReferenceIndex(source: source, directory: folder).advance()
        var chapter = try Study.importing("1.e4 e5 2.Nf3 *", metadata: .init(title: "Opening"))
        chapter.repertoireSide = .white
        try #require(library.saveStudy(chapter))
        let run = PreparationDrill(target: .chapter(chapter.id), side: .white, pool: nil,
                                   library: library, engine: engine, store: store)
        try await run.next(sources: [source], directory: folder, verify: verify)
        let turn = try #require(run.current)
        let selected = try #require(turn.position.parse("Nc3"))
        try run.commit(selected, turnID: turn.id)
        try await run.checkAnswer(turnID: turn.id)
        let feedback = try #require(run.current?.feedback)
        #expect(feedback.reference && feedback.source.contains("Club") && feedback.example == "Nxe5")
        #expect(library.practice.preparationResults?[turn.position.practiceKey]?.reference == true)
        #expect(library.games.isEmpty && library.practice.attempts.isEmpty && library.practice.studyCards == nil)
        #expect(library.practice.studies.first?.nodes == chapter.nodes)
        let deck = try await store.load()
        #expect(deck.seen.contains(turn.sample.line.key) && deck.puzzles.isEmpty)
    }

    @Test func missingTablesSkipTheCandidateAndLeavingAnUnansweredBoardRecordsOnlyExposure() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        library.useTemporaryLibrary()
        let item = try game()
        let entry = try saved(item, at: 2)
        func make() -> PreparationDrill {
            PreparationDrill(target: .response(entry.id), side: .white, pool: MaterialPool(item),
                             library: library, engine: engine, store: store)
        }
        let missing = make()
        try await missing.next(sources: [], directory: folder) { _ in throw LabError.unavailable }
        #expect(missing.current == nil && !missing.hasMore && missing.missingTables)
        let shown = make()
        try await shown.next(sources: [], directory: folder, verify: verify)
        try #require(shown.current != nil)
        let again = make()
        try await again.next(sources: [], directory: folder) { _ in Issue.record("Repeated exposure"); return nil }
        #expect(again.current == nil && !again.hasMore)
        #expect(library.practice.preparationResults == nil && library.practice.attempts.isEmpty)
    }

    @Test func noProofCancellationAndStaleSourceNeverSaveAnAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        library.useTemporaryLibrary()
        let item = try game()
        let entry = try saved(item, at: 2)
        func make() -> PreparationDrill {
            PreparationDrill(target: .response(entry.id), side: .white, pool: MaterialPool(item),
                             library: library, engine: engine, store: store)
        }
        let empty = make()
        try await empty.next(sources: [], directory: folder) { _ in nil }
        #expect(empty.current == nil && !empty.hasMore)
        let cancelled = make()
        let task = Task {
            try await cancelled.next(sources: [], directory: folder) { line in
                withUnsafeCurrentTask { $0?.cancel() }
                return try verify(line)
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cancelled.current == nil)
        let changed = make()
        try await changed.next(sources: [], directory: folder, verify: verify)
        let turn = try #require(changed.current)
        try changed.commit(turn.sample.example, turnID: turn.id)
        let interrupted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await changed.checkAnswer(turnID: turn.id)
        }
        await #expect(throws: CancellationError.self) { try await interrupted.value }
        let other = try #require(turn.position.parse("Nc3"))
        #expect(throws: LabError.changed) { try changed.commit(other, turnID: turn.id) }
        #expect(changed.current?.submitted == turn.sample.example && changed.current?.feedback == nil)
        try #require(library.edit { $0.prepare(nil, for: entry) })
        #expect(!changed.available)
        await #expect(throws: LabError.changed) { try await changed.checkAnswer(turnID: turn.id) }
        #expect(library.practice.preparationResults == nil && library.practice.attempts.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishChecksTheReplyBeforeSeeingTheGameMove() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: executable))
        defer { engine.disconnect() }
        library.useTemporaryLibrary()
        let start = "r5k1/5ppp/8/8/1q6/1P6/3R4/4R1K1 w - - 0 1"
        var chapter = try Study(position: Position(fen: start), metadata: .init(title: "Synthetic line"))
        chapter.repertoireSide = .white
        try chapter.add(#require(chapter.position(in: nil)?.parse("d2e2")), in: nil)
        try #require(library.saveStudy(chapter))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pgn = folder.appendingPathComponent("Source.pgn")
        try Data("[SetUp \"1\"]\n[FEN \"\(start)\"]\n\n1.Rde2 Qxb3 2.Rf2 0-1".utf8).write(to: pgn)
        let source = try await ReferenceSource.importPGN(pgn, directory: folder)
        _ = try await ReferenceIndex(source: source, directory: folder).advance()
        let run = PreparationDrill(target: .chapter(chapter.id), side: .white, pool: nil,
                                   library: library, engine: engine, store: store)
        try await run.next(sources: [source], directory: folder)
        let turn = try #require(run.current)
        #expect(turn.position.turn == .white && turn.reply.uci == "b4b3" && turn.feedback == nil)
        let winning = try #require(turn.position.parse("e2e8"))
        try run.commit(winning, turnID: turn.id)
        try await run.checkAnswer(turnID: turn.id)
        #expect(run.current?.feedback?.decision.grade == .sound && run.current?.feedback?.example == "Rf2")
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
    }
}
#endif
