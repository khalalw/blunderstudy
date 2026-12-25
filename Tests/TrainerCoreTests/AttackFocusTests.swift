import Foundation
import Testing
@testable import TrainerCore

struct AttackFocusTests {
    // Nc6 attacks a rook and a bishop. Only taking the rook wins material.
    private let fen = "1n4k1/p6p/8/8/1R1B4/4P3/8/1N4K1 b - - 0 1"
    private let loss = ["b1c3", "c6b4", "g1f2", "h7h6", "f2e2", "a7a6"]
    private let save = ["b4b3", "h7h6", "b1c3", "a7a6", "g1f2", "g8f7"]

    private func probe(_ initial: String) throws -> MaterialProbe {
        let start = try Position(fen: initial)
        return MaterialProbe(position: start.playing(try #require(start.parse("b8c6"))), previous: start)
    }

    private func decision(_ moves: String) throws -> Decision {
        let data = Data("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n1...Nc6 2.\(moves)".utf8)
        let game = try #require(PGN.parse(data).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        return try #require(Decision(.game(item.id, 1), library: [item]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func supplementalTrialsLeaveThePlayedMoveAssessmentIntact() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let worker = EngineWorker(quality: .utility)
        let item = try decision("Nc3 Nxb4 0-1")
        // The actual move is also the preview's quiet candidate. It must
        // receive the full review even if the preview already searched it.
        var checked = try await EngineAnalysis.review(executable: engine, decision: item, worker: worker, verify: {})
        let original = try await EngineAnalysis.review(executable: engine, decision: item, attackCheck: .baseline,
                                                       worker: worker, verify: {})
        #expect(checked.material?.example?.neglect.first == item.example.uci)
        #expect(checked.material?.detector == 15 && checked.attackPreview == nil)
        #expect(original.material?.detector == 2)
        checked.material = original.material
        #expect(checked == original)
    }

    @Test func focusIsIndependentOfAnswerAndReopensOnlyWithTheRightTarget() async throws {
        var previews = [MaterialReview]()
        for moves in ["Nc3 Nxb4 0-1", "Rb3 h6 1-0"] {
            let decision = try decision(moves)
            let base = MaterialProbe(position: decision.position, previous: decision.previous)
            let frozen = base.confirm(nil)
            #expect(base.targets == [25, 27] && base.neglect == nil && frozen.detector == 2 && !frozen.resolved)
            let focused = base.forPreview
            #expect(focused.targets == [25] && focused.minimumGain == 2)
            #expect(focused.quietCandidates.allSatisfy { !base.targets.contains($0.from) })
            let score = Assessment(best: save[0], bestLine: save, playedLine: loss, verdict: "", detail: "", stable: true)
            let trial = MaterialSearch(assessment: score, earlierBest: save, earlierPlayed: loss, decisiveLoss: true, sound: false)
            let preview = try await focused.preview(initialFEN: fen, prefix: ["b8c6"], baseline: frozen, trials: [:]) { move, deeper in
                #expect(move.uci == loss[0] && !deeper)
                return trial
            }
            #expect(preview.example?.neglect == loss && preview.validPreview(for: decision, baseline: frozen))
            #expect(preview.current && !preview.resolved && base.confirm(trial) == frozen)
            var recorded = score
            recorded.material = frozen
            recorded.attackPreview = preview
            let restored = try JSONDecoder().decode(Assessment.self, from: JSONEncoder().encode(recorded))
            #expect(restored.attackPreview == preview && restored.material == frozen && restored.grade == nil)
            let wrong = MaterialReview([27], .uncertain, "", example: preview.example, detector: 10)
            let old = MaterialReview([25], .uncertain, "", example: preview.example, detector: 9)
            #expect(!wrong.validPreview(for: decision, baseline: frozen))
            #expect(!old.validPreview(for: decision, baseline: frozen))
            let recovered = ["b1c3", "c6b4", "d4c5", "h7h6", "c5b4", "g8f7", "b4c5", "f7e8", "c5a7"]
            #expect(decision.position.replay(recovered) != nil)
            let changed = MaterialReview([25], .uncertain, "", example: MaterialExample(neglect: recovered, defense: save),
                                         detector: 10)
            #expect(!changed.validPreview(for: decision, baseline: frozen))
            previews.append(preview)
        }
        #expect(previews.first == previews.last)
    }

    @Test func genuineForkAndDefenseThatExposesSecondTargetAreRejected() throws {
        let fork = try probe("1n4k1/p6p/8/8/1R1R4/4P3/8/1N4K1 b - - 0 1")
        #expect(fork.forPreview.targets.count == 2 && fork.forPreview.neglect == nil)
        // Without e3, only the rook guards the bishop. Rb3 saves the rook but gives up the bishop.
        let unguarded = try probe("1n4k1/p6p/8/8/1R1B4/8/8/1N4K1 b - - 0 1").forPreview
        #expect(unguarded.targets == [25])
        #expect(unguarded.board.replay(save) != nil)
        #expect(unguarded.defenseProblem(save, target: 25, preview: true) != nil)

        // A quiet c4 cuts the rook off from the bishop. The same pawn on c3 is harmless.
        let blocked = try probe("1n4k1/p6p/8/8/1R1B4/8/2P5/1N4K1 b - - 0 1").forPreview
        #expect(blocked.board.parse("c2c4") != nil)
        #expect(blocked.quietCandidates.contains { $0.uci == "c2c3" })
        #expect(!blocked.quietCandidates.contains { $0.uci == "c2c4" })
    }
}
