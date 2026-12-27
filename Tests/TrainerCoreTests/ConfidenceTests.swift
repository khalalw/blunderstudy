import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct ConfidenceTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func ratesAndEligibility() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for mode in TrainingMode.allCases {
            #expect(mode.confidenceRate(in: defaults) == 0)
            defaults.set(25, forKey: mode.confidenceKey)
            #expect(mode.confidenceRate(in: defaults) == 25)
        }
        #expect(ConfidencePrompt.probabilities == [10, 25, 50, 75, 90])
        #expect(Invitation(eligible: true, rate: 0, draw: 0).state == .disabled)
        #expect(Invitation(eligible: false, rate: 100, draw: 0).state == .ineligible)
        #expect(Invitation(eligible: true, rate: 25, draw: 24).state == .selected)
        #expect(Invitation(eligible: true, rate: 25, draw: 25).state == .outsideSample)
    }

    @Test func dueDecisionSurvivesRelaunchWithoutFeedbackOrResampling() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.sqlite")
        let library = Library()
        await library.open(file: file)
        let item = try ThinkingTests().timed()
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 4)
        let move = item.game.moves[4]
        library.edit {
            $0.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86400))
            $0.start(items: [exercise], minutes: 10)
        }
        library.displayExercise(exercise, now: now, rate: 25, draw: 24)
        library.edit { _ = $0.submit(move, library: [item], now: now) }
        let prompt = try #require(library.practice.confidencePrompt)
        #expect(prompt.move == move.uci && library.practice.attempts.isEmpty)
        let restored = Library()
        await restored.open(file: file)
        restored.displayExercise(exercise, rate: 0, draw: 99)
        #expect(restored.practice.confidencePrompt?.id == prompt.id)
        let board = try #require(restored.practice.confidencePrompt?.preview(from: item.game.positions[4]))
        #expect(board.position == item.game.positions[5] && board.highlight == move)
        #expect(board.side == .white && board.position.turn == .black)
        #expect(restored.practice.measurements?.records.first?.invitation?.draw == 24)
        #expect(!restored.respondToConfidence(prompt.id, probability: 80))
        #expect(!restored.respondToConfidence(UUID(), probability: 90))
        restored.edit { state in
            let second = !state.submit(move, library: [item])
            #expect(second)
            let hint = !state.requestHint(for: exercise, expectedPly: 0, library: [item], analyses: [:])
            #expect(hint)
        }
        #expect(restored.practice.attempts.isEmpty)
        restored.displayedConfidence(prompt.id, now: now.addingTimeInterval(2))
        #expect(restored.respondToConfidence(prompt.id, probability: 10, now: now.addingTimeInterval(12)))
        #expect(!restored.respondToConfidence(prompt.id, probability: 90))
        let row = try #require(restored.practice.measurements?.records.first)
        #expect(row.due == now && row.invitation?.probability == 10 && row.invitation?.latency == 10)
        #expect(row.invitation?.state == .answered && row.soundness == nil && !row.has(.feedback))
        #expect(restored.practice.answer?.submitted == now && restored.practice.attempts.count == 1)
        #expect(restored.practice.answer?.assessment == nil)
        let deferred = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
            verdict: "Fixture", detail: "", stable: true, grade: .sound, firstMove: .init(.matched, .sound))
        let id = try #require(row.answer)
        restored.edit { $0.finish() }
        restored.edit { $0.record(deferred, for: id, library: [item]) }
        #expect(restored.practice.measurements?.records.first?.soundness?.grade == .sound)
        #expect(restored.practice.measurements?.records.first?.invitation?.probability == 10)
    }

    @Test func blackMoveStaysAtBottomAndCachedGradeWaitsForSkip() throws {
        let item = try MixedDecisionTests().fixture("1.f3 e5 2.g4 Nc6 0-1", side: .black)
        let exercise = Exercise.game(item.id, 3)
        let root = item.game.positions[3]
        let mate = try #require(root.parse("Qh4#"))
        let proof = SearchWitness(discovery: mate.uci, best: [mate.uci], played: [item.game.moves[3].uci])
        let saved = Assessment(best: mate.uci, bestLine: proof.best, playedLine: proof.played,
                               verdict: "Fixture", detail: "", stable: true, grade: .miss, witness: proof)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: saved, engine: "Fixture", checked: now), at: 3, in: item)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.analyses = [item.id: job]
        library.edit { $0.start(items: [exercise], minutes: 5) }
        library.displayExercise(exercise, rate: 100)
        library.edit { $0.submit(mate, library: [item], analyses: library.analyses) }
        let prompt = try #require(library.practice.confidencePrompt)
        let board = try #require(prompt.preview(from: root))
        #expect(prompt.move == "d8h4" && board.highlight == mate)
        #expect(board.position == root.playing(mate) && board.side == .black)
        #expect(library.practice.attempts.isEmpty && library.practice.answer == nil)
        #expect(library.respondToConfidence(prompt.id, probability: nil))
        #expect(library.practice.answer?.assessment?.grade == .sound)
    }

    @Test(arguments: ThinkingDisplay.allCases)
    func calculationFreezesWholeLineAndAllowsSkip(_ display: ThinkingDisplay) throws {
        let item = try ThinkingTests().timed()
        let exercise = Exercise.game(item.id, 4)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.edit { $0.startThinking(mode: .calculation, clock: .original, games: [item],
                                       analyses: [:], now: ThinkingTests().fixture.now) }
        let set = try #require(library.practice.active?.thinking)
        library.displayExercise(exercise, session: set.id, rate: 100, draw: 99)
        let decision = try #require(Decision(exercise, library: [item]))
        var draft = ThinkingDraft()
        draft.display = display
        draft.seconds = 6
        let first = draft.enter("e5", for: decision, mode: .calculation)
        #expect(first)
        library.edit { $0.saveThinking(draft, for: exercise, set: set.id, games: [item], commit: true) }
        #expect(library.practice.confidencePrompt == nil)
        let reply = draft.enter("c5 c3", for: decision, mode: .calculation)
        #expect(reply)
        library.edit { $0.saveThinking(draft, for: exercise, set: set.id, games: [item], commit: true) }
        let prompt = try #require(library.practice.confidencePrompt)
        let pending = try #require(library.practice.forecasts(analyses: [:]).first)
        draft.undo()
        library.edit { $0.saveThinking(draft, for: exercise, set: set.id, games: [item], commit: false) }
        let frozen = try #require(library.practice.active?.thinking?.draft)
        let board = prompt.preview(from: decision.position, draft: frozen)
        #expect(prompt.move == "e4e5")
        switch display {
        case .blind: #expect(board == nil)
        case .visualize: #expect(board?.position == decision.position && board?.highlight == nil)
        case .board:
            #expect(board?.position == item.game.positions[6].replay(["c2c3"])?.last?.position)
            #expect(board?.highlight?.uci == "c2c3" && board?.side == .white)
        }
        #expect(library.practice.thoughts.isEmpty)
        #expect(library.respondToConfidence(prompt.id, probability: nil))
        let answer = try #require(library.practice.thoughts.first)
        #expect(pending.setting == library.practice.forecasts(analyses: [:]).first?.setting)
        #expect(answer.draft.line == ["e4e5", "c7c5", "c2c3"] && answer.draft.seconds == 6)
        #expect(answer.draft.display == display && answer.draft.confidence == nil)
        #expect(library.practice.measurements?.records.first?.invitation?.state == .skipped)
    }

    @Test func underpromotionStaysFrozenThroughLabPause() throws {
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.startLab(try LabTests().sample()))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 100)
        let rook = try #require(run.line.board.parse("c8=R"))
        #expect(library.playLab(rook, token: run.token, now: now, seconds: 7))
        let prompt = try #require(library.practice.labConfidencePrompt)
        #expect(prompt.move == "c7c8r" && library.lab.current?.pending == nil)
        #expect(library.lab.current?.ply == run.start && library.lab.current?.needsWork == false)
        #expect(!library.playLab(rook, token: run.token))
        #expect(!library.revealLabHint(rook, token: run.token))
        #expect(library.leaveLab(run.token, end: false))
        let board = try #require(library.practice.labConfidencePrompt?.preview(from: run.line.board))
        #expect(board.position.pieces[rook.from] == " " && board.position.pieces[rook.to] == "R")
        #expect(board.highlight == rook && board.side == run.side)
        #expect(library.lab.current?.needsWork == false && library.lab.current?.waiting == nil)
        #expect(library.respondToConfidence(prompt.id, probability: 75))
        #expect(library.lab.current?.pending == rook.uci && library.lab.current?.seconds == 7)
        #expect(library.practice.measurements?.records.first?.answer == run.id)
    }

    @Test func reopeningOldFeedbackExcludesPendingForecast() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = Exercise.sample(try #require(Sample.all.first?.id))
        let move = try #require(Decision(item, library: [])?.position.legalMoves.first)
        library.edit { $0.start(items: [item], minutes: 5) }
        library.displayExercise(item, rate: 0)
        library.edit { _ = $0.submit(move, library: []) }
        let original = try #require(library.practice.answer?.id)
        library.displayedFeedback(original)
        library.edit { $0.finish() }
        library.edit { $0.start(items: [item], minutes: 5) }
        library.displayExercise(item, rate: 100)
        library.edit { _ = $0.submit(move, library: []) }
        let prompt = try #require(library.practice.confidencePrompt)
        library.displayedFeedback(original)
        #expect(!library.respondToConfidence(prompt.id, probability: 90))
        #expect(library.respondToConfidence(prompt.id, probability: nil))
        #expect(library.practice.measurements?.records.last?.invitation?.state == .exposed)
    }

    @Test func solutionWhilePausedPreventsCleanForecast() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Paused.sqlite")
        let library = Library()
        await library.open(file: file)
        let item = try ThinkingTests().timed()
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 4)
        library.edit { $0.start(items: [exercise], minutes: 5) }
        library.displayExercise(exercise, rate: 100)
        library.edit { _ = $0.submit(item.game.moves[4], library: [item]) }
        let prompt = try #require(library.practice.confidencePrompt)
        library.revealedSolution(exercise)
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.practice.measurements == library.practice.measurements)
        #expect(reopened.practice.measurements?.reveals.map(\.exercise) == [exercise])
        #expect(!reopened.respondToConfidence(prompt.id, probability: 75))
        #expect(reopened.respondToConfidence(prompt.id, probability: nil))
        #expect(reopened.practice.measurements?.records.first?.invitation?.state == .exposed)
    }
}
