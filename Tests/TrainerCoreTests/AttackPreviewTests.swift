import Foundation
import Testing
@testable import TrainerCore

struct AttackPreviewTests {
    private let root = "6kr/8/8/8/3Q4/8/1P6/K7 b - - 0 1"
    private func fixture(_ ending: String) throws -> LibraryGame {
        let data = Data("[SetUp \"1\"]\n[FEN \"\(root)\"]\n\n1...Rh4 2.\(ending)".utf8)
        let game = try #require(PGN.parse(data).games.first)
        return LibraryGame(game: game, side: .white, imported: .now)
    }

    private func ending(_ fen: String, _ attack: String, tables: EndgameTables = .shared) async throws -> MaterialReview {
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse(attack)))
        let probe = MaterialProbe(position: board, previous: start)
        return try await probe.preview(initialFEN: fen, prefix: [attack], baseline: probe.confirm(nil), trials: [:],
                                       tables: tables) { _, _ in
            Issue.record("A small ending must stay out of the speculative retry.")
            throw LabError.invalid
        }
    }

    @Test func terminalAndClaimableMovesDoNotPadProofs() throws {
        let dead = try LabLine(start: Position(fen: "7k/8/8/8/8/8/1r6/K7 w - - 0 1"))
        let pastDraw = ["a1b2", "h8g8", "b2c2", "g8h8", "c2b2", "h8g8"]
        #expect(dead.board.replay(pastDraw)?.count == 6)
        #expect(!dead.supportsProof(pastDraw, defense: false))
        #expect(!dead.supportsProof(pastDraw, defense: true))
        let start = try LabLine(start: Position())
        let repeatLine = ["g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8"]
        #expect(!start.supportsProof(repeatLine, defense: true))
        let mate = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1"))
        #expect(mate.supportsProof(["h1h8"], defense: true))
        #expect(!mate.supportsProof(["h1h8"], defense: false))
    }

    @Test func missingTablesAndUnknownHistoryWithhold() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let missing = try await ending(root, "h8h4", tables: EndgameTables(directory: folder))
        #expect(missing.example == nil && missing.outcome == .uncertain)
        let unknown = try await ending("6kr/8/8/8/3Q4/8/1P6/K7 b - - 37 1", "h8h4")
        #expect(unknown.example == nil && unknown.reason.contains("history"))
    }

    @Test func oneDeeperPairIsIndependentOfTheAnswer() async throws {
        let fixture = MaterialTests()
        let unstable = fixture.search(fixture.neglected, loss: true, stable: false)
        var candidates = [MaterialReview]()
        for answer in ["Qxe5+", "Nc3"] {
            let item = try fixture.item(answer)
            let decision = try #require(Decision(.game(item.id, 4), library: [item]))
            let probe = MaterialProbe(position: decision.position, previous: decision.previous)
            let baseline = probe.confirm(unstable)
            var tries = [String]()
            let preview = try await probe.preview(initialFEN: decision.initialFEN, prefix: decision.prefix,
                baseline: baseline, trials: ["b1c3": unstable], allowRetry: true) { move, deeper in
                #expect(deeper)
                tries.append(move.uci)
                return fixture.search(fixture.neglected, loss: true)
            }
            #expect(tries == ["b1c3"])
            #expect(baseline.example == nil && baseline.detector == 2)
            #expect(preview.validPreview(for: decision, baseline: baseline))
            #expect(!preview.resolved && preview.current && preview.detector == MaterialReview.version)
            #expect(preview.example?.neglect == fixture.neglected)
            candidates.append(preview)
        }
        #expect(candidates.first == candidates.last)
    }

    @Test func swappedDefenseNeedsTwoCompetitiveScoresAndPlayableProof() async throws {
        let fixture = MaterialTests()
        let game = try fixture.item("Nc3").game
        let probe = MaterialProbe(position: game.positions[4], previous: game.positions[3])
        func line(_ moves: [String], _ wins: Int) throws -> SearchLine {
            try #require(SearchLine("info depth 16 score cp 10 wdl \(wins) 0 \(1000-wins) pv \(moves.joined(separator: " "))"))
        }
        let loss = try line(fixture.neglected, 0)
        let save = try line(fixture.defended, 500)
        let other = try line(["h5h3"], 505)
        let early = Comparison(best: save, played: loss, practiceTolerance: false)
        let late = Comparison(best: other, played: loss, practiceTolerance: false)
        #expect(MaterialDefense(early: save, late: try line(fixture.defended, 400), first: early, last: late) == nil)
        #expect(MaterialDefense(early: save, late: other, first: early, last: late) == nil)
        var trial = MaterialSearch(assessment: late.assessment(earlier: early), earlierBest: save.moves,
                                   earlierPlayed: loss.moves, decisiveLoss: true, sound: false)
        let frozen = probe.confirm(trial)
        #expect(frozen.example == nil)
        trial.pairedDefenses = [try #require(MaterialDefense(early: save, late: save, first: early, last: late))]
        let preview = try await probe.preview(initialFEN: game.positions[0].fen, prefix: game.moves.prefix(4).map(\.uci),
            baseline: frozen, trials: ["b1c3": trial]) { _, _ in throw LabError.invalid }
        #expect(preview.example?.defense == fixture.defended)
    }

    @Test func kingStepsOnlyFillAnEmptyPreviewOutsideTables() async throws {
        let fen = "6kr/pp6/8/8/3Q4/8/8/K7 b - - 0 1"
        let before = try Position(fen: fen)
        let board = before.playing(try #require(before.parse("h8h4")))
        let original = MaterialProbe(position: board, previous: before)
        #expect(original.neglect == nil && !board.needsTables)
        let preview = original.forPreview
        #expect(preview.neglect != nil && preview.quietCandidates.allSatisfy { $0.from == 0 })
        #expect(preview.alternate != nil && preview.alternate != preview.neglect)
        let baseline = original.confirm(nil)
        let loss = ["a1a2", "h4d4", "a2b3", "d4g4", "b3c3", "g8f7"]
        let save = ["d4h4", "g8f7", "h4h7", "f7e6", "h7b7", "e6e5"]
        let review = try await preview.preview(initialFEN: fen, prefix: ["h8h4"],
                                               baseline: baseline, trials: [:]) { move, deeper in
            #expect(move.uci == loss.first && !deeper)
            let value = Assessment(best: save[0], bestLine: save, playedLine: loss, verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: value, earlierBest: save, earlierPlayed: loss,
                                  decisiveLoss: true, sound: false)
        }
        #expect(review.example == MaterialExample(neglect: loss, defense: save))
        #expect(!review.resolved && baseline.example == nil && !baseline.resolved)
        let pgn = Data("""
        [SetUp "1"]
        [FEN "\(fen)"]

        1...Rh4 2.Ka2 Rxd4 0-1
        """.utf8)
        let game = try #require(PGN.parse(pgn).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let decision = try #require(Decision(.game(item.id, 1), library: [item]))
        let value = Assessment(best: save[0], bestLine: save, playedLine: loss, verdict: "", detail: "", stable: true)
        let actual = MaterialSearch(assessment: value, earlierBest: save, earlierPlayed: loss, decisiveLoss: true, sound: false)
        let scored = preview.scoreAttack(review, played: actual, decision: decision)
        #expect(scored.current && scored.outcome == .exposed && scored.valid(for: decision))
        let different = MaterialSearch(assessment: value, earlierBest: save, earlierPlayed: save, decisiveLoss: true, sound: false)
        #expect(preview.scoreAttack(review, played: different, decision: decision).outcome == .uncertain)
        let short = MaterialExample(neglect: Array(loss.prefix(2)), defense: save)
        #expect(!MaterialReview(review.targets, .exposed, "", example: short).valid(for: decision))
        await #expect(throws: CancellationError.self) {
            _ = try await preview.preview(initialFEN: fen, prefix: ["h8h4"], baseline: original.confirm(nil),
                                          trials: [:]) { _, _ in throw CancellationError() }
        }
        let small = try Position(fen: "6kr/8/8/8/3Q4/8/8/K7 b - - 0 1")
        let ending = small.playing(try #require(small.parse("h8h4")))
        #expect(MaterialProbe(position: ending, previous: small).forPreview.neglect == nil)
        let ordinary = try Position(fen: "6kr/pp6/8/8/3Q4/8/1P6/K7 b - - 0 1")
        let attacked = ordinary.playing(try #require(ordinary.parse("h8h4")))
        let candidates = MaterialProbe(position: attacked, previous: ordinary).twoPointPreview.quietCandidates
        #expect(!candidates.isEmpty && candidates.allSatisfy { $0.from != 0 })
    }

    @Test func thirdQuietAtEqualRiskAlsoChecksMixedFailures() async throws {
        // The queen can always take a6. Every quiet move faces a recovery.
        let fen = "6k1/1pp5/n3p3/Q7/3B4/8/1PP3PP/1N2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start)
        #expect(probe.neglect?.uci == "b1c3" && probe.alternate?.uci == "g1h3")
        let third = try #require(probe.thirdQuiet())
        let defense = ["d4e3", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        func trial(_ line: [String]) -> MaterialSearch {
            let result = Assessment(best: defense[0], bestLine: defense, playedLine: line,
                                    verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: result, earlierBest: defense, earlierPlayed: line,
                                  decisiveLoss: true, sound: false)
        }
        var trials = ["b1c3": trial(["b1c3", "e5d4", "a5a6", "g8f7", "g1f3", "c7c6"]),
                      "g1h3": trial(["g1h3", "e5d4", "a5a6", "g8f7", "b1c3", "c7c6"])]
        let line = [third.uci, "e5d4", "g1f3", "c7c6", "b1c3", "g8f7"]
        var calls = [Move]()
        let result = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: probe.confirm(nil),
                                              trials: trials) { move, deeper in
            #expect(!deeper)
            calls.append(move)
            return trial(line)
        }
        #expect(calls == [third] && result.example?.neglect == line)
        trials["g1h3"] = trial(["g1h3", "g8f7"])
        let mixed = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: probe.confirm(nil),
                                            trials: trials) { move, deeper in
            #expect(!deeper && move == third)
            return trial(line)
        }
        #expect(mixed.example?.neglect == line)
    }

    @Test func supplementalQuietCanPreventCounterplayElsewhere() async throws {
        // The rook on a1 can recover a knight on a6, unless Na3 blocks its file.
        let fen = "6k1/1pp5/n3p3/8/3B4/8/1PP3PP/RN2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start)
        #expect(probe.neglect?.uci == "b1c3" && probe.alternate?.uci == "g1h3")
        let third = try #require(probe.thirdQuiet())
        #expect(third.uci == "b1a3")
        let defense = ["d4e3", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        func trial(_ line: [String]) -> MaterialSearch {
            let result = Assessment(best: defense[0], bestLine: defense, playedLine: line,
                                    verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: result, earlierBest: defense, earlierPlayed: line,
                                  decisiveLoss: true, sound: false)
        }
        let trials = ["b1c3": trial(["b1c3", "e5d4", "a1a6", "g8f7", "g1f3", "c7c6"]),
                      "g1h3": trial(["g1h3", "g8f7"])]
        let improved = ["b1a3", "e5d4", "g1f3", "c7c6", "a3c4", "g8f7"]
        var calls = [Move]()
        let preview = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: probe.confirm(nil),
                                              trials: trials) { move, deeper in
            #expect(!deeper)
            calls.append(move)
            return trial(improved)
        }
        #expect(calls == [third] && preview.example?.neglect == improved)
        #expect(preview.previewStop == nil && probe.confirm(trials["b1c3"]).example == nil)
    }

    @Test func unfinishedExchangeCannotCountAsANegativeOrASafeDefense() async throws {
        // A knight opens two rooks against a heavily defended rook. Every
        // original capture exceeds the local search budget.
        let fen = "3r4/3r3k/2NnN3/1N6/3R4/1N3N2/2N1N3/7K b - - 0 1"
        let before = try Position(fen: fen)
        let position = before.playing(try #require(before.parse("d6f5")))
        let probe = MaterialProbe(position: position, previous: before)
        let frozen = probe.confirm(nil)
        #expect(frozen.outcome == .neutral && frozen.targets == [27])
        let result = try await probe.forPreview.preview(initialFEN: fen, prefix: ["d6f5"], baseline: frozen,
                                                       trials: [:]) { _, _ in throw LabError.invalid }
        #expect(result.outcome == .uncertain && result.previewStop == .exchangeIncomplete)
        #expect(result.example == nil && frozen.detector == 2 && frozen.previewStop == nil)

        let defense = try Position(fen: "8/7k/2N1n3/1N3n2/8/1N1R1n2/2N1n3/7K w - - 0 1")
        let save = MaterialProbe(position: defense, previous: nil)
        let line = ["d3d4", "h7h8", "h1g2", "h8g8", "g2f2", "g8f8"]
        #expect(save.defenseProblem(line, target: 19, preview: false) == nil)
        guard case .incomplete = save.defenseProblem(line, target: 19, preview: true) else {
            Issue.record("An unanswered exchange must not verify the proposed defense.")
            return
        }
    }

    @Test func survivingCaptureRequiresOneMatchedRefutation() async throws {
        let fen = "6k1/1pp5/n3p3/8/3B4/8/1PP3PP/RN2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start)
        let quiet = ["b1c3", "e5d4", "g1f3", "c7c6", "c3b1", "g8f7"]
        // b3 does not remove the pawn attack. A search preferring ...Kf7
        // still needs to account for the original ...exd4.
        let defense = ["b2b3", "g8f7", "d4e3", "c7c6", "b1c3", "f7e6"]
        func trial(_ best: [String], _ played: [String], loss: Bool) -> MaterialSearch {
            let result = Assessment(best: best[0], bestLine: best, playedLine: played,
                                    verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: result, earlierBest: best, earlierPlayed: played,
                                  decisiveLoss: loss, sound: !loss)
        }
        let original = trial(defense, quiet, loss: true)
        let frozen = probe.confirm(original)
        #expect(frozen.example == nil)
        let recovers = ["e5d4", "a1a6", "g8f7", "g1f3", "c7c6"]
        let loses = ["e5d4", "g1f3", "c7c6", "b1c3", "g8f7"]
        let refuted = trial(Array(defense.dropFirst()), recovers, loss: true)
        let disagreed = MaterialSearch(assessment: refuted.assessment, earlierBest: refuted.earlierBest,
                                       earlierPlayed: loses, decisiveLoss: true, sound: false)
        let stands = trial(loses, loses, loss: false)
        for (check, expected) in [(refuted, PreviewStop.captureRefuted), (disagreed, .captureUnclear),
                                  (stands, .captureStands)] {
            var checks = 0
            let review = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: frozen,
                trials: ["b1c3": original], forceCapture: { defense, capture in
                    checks += 1
                    #expect(defense.uci == "b2b3" && capture.uci == "e5d4")
                    return check
                }) { _, _ in throw LabError.invalid }
            #expect(checks == 1 && review.outcome == .uncertain)
            if expected == .captureRefuted {
                #expect(review.example?.neglect == quiet)
                #expect(review.example?.defense == [defense[0]] + recovers)
                #expect(review.previewStop == nil)
                let old = try await probe.forPreview(revision: 12).preview(
                    initialFEN: fen, prefix: ["e6e5"], baseline: frozen, trials: ["b1c3": original],
                    forceCapture: { _, _ in check }) { _, _ in throw LabError.invalid }
                #expect(old.example == nil && old.previewStop == .captureRefuted)
            } else {
                #expect(review.example == nil && review.previewStop == expected)
            }
        }
        var mate = original
        mate.adverseMate = true
        let withheld = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: frozen,
            trials: ["b1c3": mate], forceCapture: { _, _ in throw LabError.invalid }) { _, _ in throw LabError.invalid }
        #expect(withheld.example == nil && withheld.previewStop == .mate)
        await #expect(throws: CancellationError.self) {
            _ = try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: frozen,
                trials: ["b1c3": original], forceCapture: { _, _ in throw CancellationError() }) { _, _ in throw LabError.invalid }
        }
    }

    @Test func exchangeRequiresAnImmediateRecaptureAtBothBudgets() async throws {
        let fen = "r5k1/1pp5/n3p3/8/3B4/8/1PP3PP/RN2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start)
        let quiet = try #require(probe.neglect)
        #expect(quiet.uci == "b1c3")
        let defense = ["d4e3", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        let exchange = ["b1c3", "e5d4", "a1a6", "a8a6", "g1f3", "c7c6"]
        let delayed = ["b1c3", "e5d4", "a1a6", "g8f7", "g1f3", "a8a6"]
        let elsewhere = ["b1c3", "e5d4", "a1a6", "d4c3", "g1f3", "c7c6"]
        let noReply = ["b1c3", "e5d4", "g1f3", "c7c6", "c3b1", "b7b6", "a1a6"]
        func preview(_ early: [String], _ late: [String]) async throws -> MaterialReview {
            try #require(board.replay(early) != nil && board.replay(late) != nil)
            let value = Assessment(best: defense[0], bestLine: defense, playedLine: late,
                                   verdict: "", detail: "", stable: true)
            let trial = MaterialSearch(assessment: value, earlierBest: defense, earlierPlayed: early,
                                       decisiveLoss: true, sound: false)
            let baseline = probe.confirm(trial)
            #expect(baseline.example == nil && baseline.detector == 2)
            return try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline,
                                           trials: [quiet.uci: trial]) { other, deeper in
                // A failed recovery can trigger one extra v15 witness.
                #expect(other.uci != quiet.uci && !deeper)
                return MaterialSearch(assessment: value, earlierBest: [other.uci],
                                      earlierPlayed: [other.uci], decisiveLoss: false, sound: false)
            }
        }
        let review = try await preview(exchange, exchange)
        #expect(review.example?.neglect == exchange && review.detector == MaterialReview.version && !review.resolved)
        for unproven in [delayed, elsewhere, noReply] {
            let a = try await preview(unproven, exchange)
            let b = try await preview(exchange, unproven)
            #expect(a.example == nil && b.example == nil)
        }
    }

    @Test(arguments: [false, true])
    func materialOnlyEvidenceRequiresBothExtremeScoresAndNeverGrades(_ winning: Bool) async throws {
        let fixture = MaterialTests()
        let game = try fixture.item("Nc3").game
        let probe = MaterialProbe(position: game.positions[4], previous: game.positions[3])
        func comparison(_ gap: Int, central: Bool = false, mate: Bool = false) throws -> Comparison {
            let wdl = central ? "0 1000 0" : winning ? "1000 0 0" : "0 0 1000"
            let base = winning ? 600 : -400
            let score = mate ? "mate -7" : "cp \(base - gap)"
            let best = try #require(SearchLine("info depth 20 score cp \(base) wdl \(wdl) pv \(fixture.defended.joined(separator: " "))"))
            let played = try #require(SearchLine("info depth 20 score \(score) wdl \(wdl) pv \(fixture.neglected.joined(separator: " "))"))
            return Comparison(best: best, played: played, practiceTolerance: false)
        }
        let early = try comparison(100), late = try comparison(200)
        #expect(late.supportsMaterialLoss(earlier: early))
        #expect(try !late.supportsMaterialLoss(earlier: comparison(99)))
        #expect(try !late.supportsMaterialLoss(earlier: comparison(120, central: true)))
        #expect(try !late.supportsMaterialLoss(earlier: comparison(120, mate: true)))
        let value = late.assessment(earlier: early)
        #expect(!value.stable && value.grade == nil)
        let trial = MaterialSearch(assessment: value, earlierBest: early.best.moves, earlierPlayed: early.played.moves,
                                   decisiveLoss: false, sound: false, materialOnlyLoss: true)
        let baseline = probe.confirm(trial)
        #expect(baseline.example == nil && !baseline.resolved)
        let result = try await probe.preview(initialFEN: game.positions[0].fen, prefix: game.moves.prefix(4).map(\.uci),
            baseline: baseline, trials: ["b1c3": trial]) { _, _ in throw LabError.invalid }
        #expect(result.example?.neglect == fixture.neglected && result.reason.contains("saves material"))
        #expect(!result.resolved && result.current)
    }

    @Test func twoPointExchangeIsOnlyAnOpportunityAfterBothProofs() async throws {
        // The bishop can be taken for a pawn. Reclaiming the pawn still leaves a two-point loss.
        let fen = "6k1/1pp5/4p3/8/3B4/4P3/1PP3PP/RN2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start)
        let baseline = probe.confirm(nil)
        #expect(baseline.outcome == .neutral && probe.neglect == nil)
        #expect(board.exchangeThreats(to: 27).isEmpty)
        #expect(board.exchangeThreats(to: 27, minimum: 2).map(\.uci) == ["e5d4"])
        let preview = probe.forPreview
        #expect(preview.neglect?.uci == "b1c3")
        let defense = ["d4c5", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        let loss = ["b1c3", "e5d4", "e3d4", "g8f7", "g1f3", "c7c6"]
        let value = Assessment(best: defense[0], bestLine: defense, playedLine: loss,
                               verdict: "", detail: "", stable: true)
        let trial = MaterialSearch(assessment: value, earlierBest: defense, earlierPlayed: loss,
                                   decisiveLoss: true, sound: false)
        let result = try await preview.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline, trials: [:]) { move, deeper in
            #expect(move.uci == "b1c3" && !deeper)
            return trial
        }
        #expect(result.example?.neglect == loss && !result.resolved)
        #expect(probe.confirm(trial) == baseline)
        let inconsistent = MaterialSearch(assessment: value, earlierBest: defense,
            earlierPlayed: Array(loss.prefix(4)), decisiveLoss: true, sound: false)
        let withheld = try await preview.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline, trials: [:]) { _, _ in
            inconsistent
        }
        #expect(withheld.outcome == .uncertain && withheld.example == nil)
        let timeout = try await preview.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline, trials: [:]) { _, _ in
            throw EngineProbe.Failure.timedOut
        }
        #expect(timeout.example == nil && timeout.reason.contains("timed out"))
        await #expect(throws: CancellationError.self) {
            _ = try await preview.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline,
                trials: [:]) { _, _ in throw CancellationError() }
        }
    }

    @Test func newestAvailableAttackPreviewTakesPrecedence() {
        var result = MaterialTests().search([], loss: false).assessment
        result.legacyAttackPreview = MaterialReview([0], .uncertain, "Old", detector: 3)
        result.focusedPreview = MaterialReview([0], .uncertain, "Focused", detector: 10)
        result.liveDeparture = MaterialReview([0], .uncertain, "Current", detector: MaterialReview.version)
        #expect(result.attackPreview == result.liveDeparture)
        result.liveDeparture = nil
        #expect(result.attackPreview == result.focusedPreview)
        result.focusedPreview = nil
        #expect(result.attackPreview == result.legacyAttackPreview)
    }

    @Test func previewVersionsRoundTripWithoutExposingNewProofsToOlderReaders() throws {
        struct OldFields: Decodable {
            var attackPreview: MaterialReview?
            var revisedAttackPreview: MaterialReview?
            var exchangePreview: MaterialReview?
            var recapturePreview: MaterialReview?
            var defensePreview: MaterialReview?
            var focusedPreview: MaterialReview?
            var departurePreview: MaterialReview?
        }
        var result = MaterialTests().search([], loss: false).assessment
        for version in Array(3...MaterialReview.previousVersion) + [MaterialReview.version] {
            result.attackPreview = MaterialReview([0], .uncertain, "Fixture", detector: version)
            let data = try JSONEncoder().encode(result)
            #expect(result.attackPreview?.detector == version)
            #expect(try JSONDecoder().decode(Assessment.self, from: data) == result)
            let old = try JSONDecoder().decode(OldFields.self, from: data)
            #expect(old.attackPreview?.detector == (version == 3 ? 3 : nil))
            #expect(old.revisedAttackPreview?.detector == ((4...5).contains(version) ? version : nil))
            #expect(old.exchangePreview?.detector == ((6...7).contains(version) ? version : nil))
            #expect(old.recapturePreview?.detector == (version == 8 ? 8 : nil))
            #expect(old.defensePreview?.detector == (version == 9 ? 9 : nil))
            #expect(old.focusedPreview?.detector == (version == 10 ? 10 : nil))
            #expect(old.departurePreview?.detector == (version == 11 ? 11 : nil))
        }
    }

    @Test func retryNeedsTargetAndBothPlayableLines() async throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3")
        let probe = MaterialProbe(position: item.game.positions[4], previous: item.game.positions[3])
        let unstable = fixture.search(fixture.neglected, loss: true, stable: false)
        let baseline = probe.confirm(unstable)
        let prefix = item.game.moves.prefix(4).map(\.uci)
        let start = item.game.positions[0].fen
        let automatic = try await probe.preview(initialFEN: start, prefix: prefix, baseline: baseline,
                                                 trials: ["b1c3": unstable]) { _, _ in
            Issue.record("Routine analysis must not launch the extra comparison.")
            return fixture.search(fixture.neglected, loss: true)
        }
        #expect(automatic.example == nil)
        let other = fixture.search(["b1c3", "d7d6"], loss: false, stable: false)
        let ignored = try await probe.preview(initialFEN: start, prefix: prefix, baseline: baseline,
                                               trials: ["b1c3": other], allowRetry: true) { _, _ in
            Issue.record("An unrelated reply must not trigger a retry.")
            return unstable
        }
        #expect(ignored.example == nil)
        let result = try await probe.preview(initialFEN: start, prefix: prefix, baseline: baseline,
                                              trials: ["b1c3": unstable], allowRetry: true) { _, _ in
            fixture.search(Array(fixture.neglected.prefix(3)), loss: true)
        }
        #expect(result.example == nil)
        let timeout = try await probe.preview(initialFEN: start, prefix: prefix, baseline: baseline,
                                               trials: ["b1c3": unstable], allowRetry: true) { _, _ in throw EngineProbe.Failure.timedOut }
        #expect(timeout.example == nil && !timeout.resolved)
        await #expect(throws: CancellationError.self) {
            _ = try await probe.preview(initialFEN: start, prefix: prefix, baseline: baseline,
                                        trials: ["b1c3": unstable], allowRetry: true) { _, _ in throw CancellationError() }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func tablesRequireBothARealLossAndASave() async throws {
        let white = try await ending(root, "h8h4")
        let black = try await ending("k7/1p6/8/3q4/8/8/8/6KR w - - 0 1", "h1h5")
        for candidate in [white, black] {
            let proof = try #require(candidate.tableProof)
            #expect(proof.before == .win && proof.afterCapture == .loss)
            #expect(candidate.detector == MaterialReview.version && !candidate.resolved)
            #expect(candidate.example?.neglect.count == 2 && candidate.example?.defense.count == 1)
        }
        let drawn = try await ending("6k1/8/7b/8/3N4/8/1N6/K7 b - - 0 1", "h6g7")
        #expect(drawn.example == nil && drawn.tableProof == nil)
        let equal = try await ending("6kr/8/8/8/3R4/2K5/1P6/8 b - - 0 1", "h8h4")
        #expect(equal.example == nil && equal.outcome == .neutral)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1" &&
                              ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func storedTableProofIsSeparateFromGradesAndRegistrations() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let sf = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var proofs = [MaterialExample]()
        for answer in ["b3 Rxd4 0-1", "Qxh4 1-0"] {
            let item = try fixture(answer)
            let decision = try #require(Decision(.game(item.id, 1), library: [item]))
            let result = try await EngineAnalysis.review(executable: sf, decision: decision, verify: {})
            let preview = try #require(result.material)
            let baseline = MaterialProbe(position: decision.position, previous: decision.previous).confirm(nil)
            #expect(preview.current && preview.tableProof != nil && result.attackPreview == nil)
            #expect(preview.valid(for: decision))
            let reversed = MaterialReview(preview.targets, .uncertain, "Invalid proof", example: preview.example,
                detector: 3, tableProof: MaterialTableProof(before: .loss, afterCapture: .win, catalog: EndgameTables.catalog))
            #expect(!reversed.validPreview(for: decision, baseline: baseline))
            #expect(baseline.detector == 2 && baseline.tableProof == nil)
            let comparison = try await EngineAnalysis.check(executable: sf, initialFEN: root,
                prefix: decision.prefix, move: decision.example.uci, refresh: true)
            #expect(result.grade == comparison.grade && result.scores == comparison.scores)
            proofs.append(try #require(preview.example))
            var job = GameAnalysis(item)
            try job.record(ReviewedMove(assessment: result, engine: "Stockfish", checked: .now), at: 1, in: item)
            #expect(!job.queueUpgrade(in: item) && job.pending(in: item).isEmpty)
            if proofs.count == 1 {
                let store = try LocalStore(file: file)
                try store.save(adding: [item.record], practice: JSONEncoder().encode(Practice()), revision: 0, analyses: [job])
                let library = Library()
                await library.open(file: file)
                try #require(library.ready && !library.temporary && library.problem == nil)
                #expect(library.analyses[item.id]?.results[1]?.assessment.material == preview)
                #expect(library.practice.attempts.isEmpty && library.practice.registrations == nil)
                let history = MaterialHistory(items: [item], analyses: library.analyses)
                #expect(history.rows.first?.review == preview)
            }
        }
        #expect(proofs.first == proofs.last)
    }
}
