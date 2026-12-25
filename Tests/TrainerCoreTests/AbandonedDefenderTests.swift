import Foundation
import Testing
@testable import TrainerCore

struct AbandonedDefenderTests {
    private let fen = "1k6/8/7b/8/3B4/2P5/P7/6K1 b - - 0 1"
    private let loss = ["c3c4", "g7d4", "g1g2", "b8c7", "a2a4", "c7c6"]
    private let save = ["d4g7", "b8c7", "g7d4", "c7d6", "g1f2", "d6d5"]

    private func probe() throws -> MaterialProbe {
        let history = try LabLine(initialFEN: fen, prefix: ["h6g7"])
        return MaterialProbe(position: history.board, previous: history.boards.first).forPreview
    }

    private func trial(stable: Bool = true, decisive: Bool = true, earlierLoss: [String]? = nil,
                       earlierSave: [String]? = nil) -> MaterialSearch {
        let assessment = Assessment(best: save[0], bestLine: save, playedLine: loss,
                                    verdict: "", detail: "", stable: stable)
        return MaterialSearch(assessment: assessment, earlierBest: earlierSave ?? save,
                              earlierPlayed: earlierLoss ?? loss, decisiveLoss: decisive, sound: false)
    }

    @Test func verifiedDepartureKeepsExistingThreatNeutral() async throws {
        let preview = try probe()
        var calls = [String]()
        let example = try await preview.abandonedDefenderExample(initialFEN: fen, prefix: ["h6g7"]) { move, deeper in
            calls.append(move.uci)
            #expect(!deeper)
            return trial()
        }
        #expect(calls == ["c3c4"])
        #expect(example == MaterialExample(neglect: loss, defense: save))
        #expect(preview.confirm(trial()).outcome == .neutral)
        #expect(preview.confirm(trial()).example == nil)
        let history = try LabLine(initialFEN: fen, prefix: ["h6g7"])
        let saved = try #require(example)
        #expect(preview.validAbandonedDefenderExample(saved, history: history))
        let unrelated = MaterialExample(neglect: ["a2a4", "g7d4", "g1g2", "b8c7", "c3c4", "c7c6"], defense: save)
        #expect(preview.board.replay(unrelated.neglect) != nil)
        #expect(!preview.validAbandonedDefenderExample(unrelated, history: history))
        #expect(!preview.validAbandonedDefenderExample(.init(neglect: loss, defense: loss), history: history))
    }

    @Test func bothBudgetsMustAgreeAndKeepTheLoss() async throws {
        let preview = try probe()
        let recovery = ["c3c4", "g7d4", "g1g2", "d4e3", "g2f3", "e3f4", "f3f4"]
        #expect(preview.board.replay(recovery) != nil)
        var mate = trial()
        mate.adverseMate = true
        var extreme = trial(decisive: false)
        extreme.materialOnlyLoss = true
        for rejected in [trial(stable: false), extreme, mate, trial(earlierLoss: save),
                         trial(earlierLoss: recovery), trial(earlierSave: Array(save.prefix(5)))] {
            let result = try await preview.abandonedDefenderExample(initialFEN: fen, prefix: ["h6g7"]) { _, _ in rejected }
            #expect(result == nil)
        }
    }

    @Test func departurePreviewReopensWithoutChangingTheBaselineOrSeeingTheAnswer() async throws {
        var findings = [MaterialReview]()
        for moves in ["c4 Bxd4 0-1", "Bxg7 Kc7 1-0"] {
            let data = Data("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n1...Bg7 2.\(moves)".utf8)
            let game = try #require(PGN.parse(data).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .now)
            let decision = try #require(Decision(.game(item.id, 1), library: [item]))
            let base = MaterialProbe(position: decision.position, previous: decision.previous)
            let frozen = base.confirm(nil)
            let review = try await base.forPreview.preview(initialFEN: fen, prefix: decision.prefix,
                baseline: frozen, trials: [:]) { _, _ in trial() }
            #expect(review.abandonedDefense == MaterialExample(neglect: loss, defense: save))
            #expect(review.validPreview(for: decision, baseline: frozen))
            #expect(review.example == nil && review.outcome == .neutral && !review.resolved)
            var score = trial().assessment
            score.material = base.forPreview.scoreAttack(review, played: trial(), decision: decision)
            score.attackPreview = review
            let restored = try JSONDecoder().decode(Assessment.self, from: JSONEncoder().encode(score))
            #expect(restored == score && restored.grade == nil && restored.focusedPreview == nil)
            #expect(restored.liveDeparture == review && restored.witnessPreview == nil)
            for version in [11, 12, 15] {
                let saved = MaterialReview(review.targets, .neutral, "", detector: version,
                                           abandonedDefense: review.abandonedDefense)
                #expect(saved.validPreview(for: decision, baseline: frozen))
                if version != 11 {
                    let primary = MaterialReview(review.targets, .neutral, "", detector: version)
                    #expect(saved.validPreview(for: decision, baseline: primary))
                    #expect(saved.validPreview(for: decision, baseline: score.material) == (version == 15))
                    var archived = score
                    archived.material = primary
                    archived.attackPreview = saved
                    let decoded = try JSONDecoder().decode(Assessment.self, from: JSONEncoder().encode(archived))
                    #expect(decoded.attackPreview == saved && decoded.material?.valid(for: decision) == true)
                    #expect((decoded.liveDeparture != nil) == (version == 15))
                }
                let fake = MaterialReview(review.targets, .neutral, "", detector: version,
                                          abandonedDefense: .init(neglect: save, defense: loss))
                #expect(!fake.validPreview(for: decision, baseline: frozen))
            }
            if moves.hasPrefix("c4") {
                var job = GameAnalysis(item)
                try job.record(.init(assessment: restored, engine: "Fixture", checked: .now), at: 1, in: item)
                let history = MaterialHistory(items: [item], analyses: [item.id: job])
                #expect(history.previewOnly.count == 1 && history.neutral == 1 && history.rows.isEmpty)
            }
            findings.append(review)
        }
        #expect(findings.first == findings.last)
    }

    @Test func historyTimeoutAndCancellation() async throws {
        let preview = try probe()
        let missing = try await preview.abandonedDefenderExample(initialFEN: fen, prefix: []) { _, _ in throw LabError.invalid }
        #expect(missing == nil)
        let timeout = try await preview.abandonedDefenderExample(initialFEN: fen, prefix: ["h6g7"]) { _, _ in
            throw EngineProbe.Failure.timedOut
        }
        #expect(timeout == nil)
        let task = Task {
            try await preview.abandonedDefenderExample(initialFEN: fen, prefix: ["h6g7"]) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return trial()
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
