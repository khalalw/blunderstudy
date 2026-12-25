import Foundation
import Testing
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct StudyVerificationTests {
    let fixture = MixedDecisionTests()
    let mate = "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"

    @Test func practicalUsesEvidenceAndIgnoresAuthoredLine() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let engine = LocalEngine()
        let line = try fixture.line("e4 e5 Nf3 Nc6")
        let first = try fixture.trial(line, "Bc4 Nf6 O-O Be7", 550)
        let alternative = try fixture.trial(line, "Nc3 Nf6 Bc4 Be7", 495)
        let miss = try fixture.trial(line, "Nxe5 Nxe5", 130)
        let proof = try #require(MixedDetector.practical(line, trials: [first, alternative, miss]))
        #expect(StudyProof.qualify(proof, at: line.board, mode: .tactical) == nil)
        let evidence = try #require(StudyProof.qualify(proof, at: line.board, mode: .practical))
        var study = try Study.importing("1. e4 e5 2. Nf3 Nc6 3. Nxe5!! {Best} *", metadata: .init(title: "Source"))
        study.go(line.moves.map(\.uci))
        try #require(library.saveStudy(study))
        let revision = try #require(library.practice.studies.first?.updated)
        let notebook = StudyVerification.Notebook(id: study.id, revision: revision, path: study.path)
        let run = StudyVerification(notebook: notebook, connection: nil, evidence: evidence, root: line,
                                    history: line, mode: .practical, source: "Fixture")
        let accepted = try await library.answerVerification(run, move: alternative.move, engine: engine)
        #expect(accepted.feedback?.grade == .sound && accepted.feedback?.title == "Sound alternative")
        let rejected = try await library.answerVerification(run, move: miss.move, engine: engine)
        #expect(rejected.feedback?.grade == .miss)
        let revealed = try await library.answerVerification(run, move: nil, engine: engine)
        #expect(revealed.feedback?.grade == nil && revealed.feedback?.solution == "Bc4")
        for result in [revealed, rejected, accepted] {
            #expect(result.feedback?.alternatives == ["Nc3"])
            #expect(result.feedback?.explanation.localizedCaseInsensitiveContains("compare") == false)
        }
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
        #expect(library.practice.studyCards?.isEmpty != false && library.games.isEmpty && library.analyses.isEmpty)
        #expect(library.practice.studies.first?.path == study.path)
        #expect(library.practice.studies.first?.updated == revision)
        #expect(library.practice.measurements?.studyViews?.contains { $0.board == accepted.position.practiceKey } == true)
        await #expect(throws: LabError.self) { try await library.answerVerification(rejected, move: first.move, engine: engine) }
        study.note = "New note"
        try #require(library.saveStudy(study, now: revision.addingTimeInterval(1)))
        #expect(!library.canShowVerification(run, engine: engine))
        await #expect(throws: LabError.self) { try await library.answerVerification(run, move: first.move, engine: engine) }
    }

    @Test func insufficientHistoryTerminalAndAmbiguousEvidenceStayUnavailable() throws {
        let missing = try LabLine(start: Position(fen: mate.replacingOccurrences(of: "0 1", with: "7 4")))
        let repeated = try fixture.line("Nf3 Nf6 Ng1 Ng8")
        let terminal = try fixture.line("f3 e5 g4 Qh4#")
        for invalid in [missing, repeated, terminal] {
            #expect(throws: StorageError.self) { try StudyProof.checkHistory(invalid) }
        }
        let line = try fixture.line("f3 e5 g4")
        let win = try fixture.trial(line, "Qh4#", 1000, mate: 1)
        let other = try fixture.trial(line, "Nc6", 550)
        var proof = try #require(MixedDetector.classify(line, trials: [win, other]))
        #expect(StudyProof.qualify(proof, at: line.board, mode: .tactical) == nil)
        #expect(StudyProof.qualify(proof, at: line.board, mode: .practical) == nil)
        proof.uniqueness = .engine(gap: 201, runner: ["b8c6"])
        #expect(StudyProof.qualify(proof, at: line.board, mode: .tactical)?.solution == ["d8h4"])
        proof.uniqueness = .engine(gap: 201, runner: ["b8b1"])
        #expect(StudyProof.qualify(proof, at: line.board, mode: .tactical) == nil)
    }

    @Test func canceledAndDisconnectedRequestsNeverManufactureProof() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let engine = LocalEngine()
        let value = try Study(position: Position(fen: mate), metadata: .init(title: "Diagram"))
        try #require(library.saveStudy(value))
        await #expect(throws: StorageError.self) {
            try await library.verifyStudy(value.id, path: [], mode: .practical, engine: engine)
        }
        let task = Task {
            try await library.verifyStudy(value.id, path: [], mode: .tactical, engine: engine)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(library.practice.attempts.isEmpty && library.practice.studies.first?.nodes.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stoppingAnActiveLocalCheckLeavesTheStudyUntouched() async throws {
        let engine = LocalEngine()
        let location = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: location))
        defer { engine.disconnect() }
        let library = Library()
        library.useTemporaryLibrary()
        let value = try Study(position: Position(), metadata: .init(title: "Cancellation"))
        try #require(library.saveStudy(value))
        let revision = library.practice.studies.first?.updated
        let request = Task {
            try await library.verifyStudy(value.id, path: [], mode: .practical, engine: engine)
        }
        for _ in 0..<100 where !engine.interactiveAnalysisActive { try await Task.sleep(for: .milliseconds(5)) }
        try #require(engine.interactiveAnalysisActive)
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(!engine.interactiveAnalysisActive)
        #expect(library.practice.studies.first?.updated == revision && library.practice.attempts.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func localStockfishVerifiesAndPlaysTheLegalLine() async throws {
        let engine = LocalEngine()
        let location = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: location))
        defer { engine.disconnect() }
        let library = Library()
        library.useTemporaryLibrary()
        let value = try Study(position: Position(fen: mate), metadata: .init(title: "Diagram"))
        try #require(library.saveStudy(value))
        let verified = try await library.verifyStudy(value.id, path: [], mode: .tactical, engine: engine)
        let run = try #require(verified)
        #expect(run.evidence.solution.first == "e2e8" && run.feedback == nil)
        var turn = run
        while turn.feedback == nil {
            let move = try #require(turn.position.parse(turn.evidence.solution[turn.ply]))
            turn = try await library.answerVerification(turn, move: move, engine: engine)
        }
        #expect(turn.feedback?.grade == .sound)
        #expect(library.practice.schedule.isEmpty && library.practice.attempts.isEmpty && library.games.isEmpty)
        #expect(engine.workerRunning == 0 && !engine.workerPuzzleRunning)
        engine.disconnect()
        #expect(!library.canShowVerification(run, engine: engine))
    }
}
