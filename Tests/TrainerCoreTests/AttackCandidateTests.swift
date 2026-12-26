import Foundation
import Testing
@testable import TrainerCore

struct AttackCandidateTests {
    private func attack(_ fen: String, _ move: String) throws -> MaterialProbe {
        let before = try Position(fen: fen)
        return MaterialProbe(position: before.playing(try #require(before.parse(move))), previous: before)
    }

    @Test func tradeCountsTheDefenseBeforeTheRecapture() throws {
        let defense = ["d4h4", "g8f7", "a1a2", "c7c6", "a2a3", "f7e6"]
        // Rxh4 gxh4 exchanges rooks. Qxh4 gxh4 loses four points.
        for piece in ["R", "Q"] {
            let base = try attack("6kr/2p5/8/6p1/3\(piece)4/8/1P6/K7 b - - 0 1", "h8h4")
            #expect(base.board.replay(defense) != nil)
            #expect(base.forPreview(revision: 12).defenseProblem(defense, target: 27, preview: true) != nil)
            let candidate = base.forPreview(revision: 13)
            #expect((candidate.defenseProblem(defense, target: 27, preview: true) == nil) == (piece == "R"))
            #expect(candidate.defenseProblem(defense, target: 27, preview: false) != nil)
        }
    }

    @Test func uniqueLargerLossStillRequiresSafetyOfBothPieces() throws {
        // Nc6 forks b4 and d4. Qc3 also protects the bishop. Qb3 abandons it.
        let base = try attack("1n4k1/p6p/8/8/1QPB4/8/8/1N4K1 b - - 0 1", "b8c6")
        #expect(base.forPreview(revision: 12).targets == [25, 27])
        let candidate = base.forPreview(revision: 13)
        #expect(candidate.targets == [25] && candidate.neglect != nil)
        #expect(candidate.quietCandidates.allSatisfy { !base.targets.contains($0.from) })
        let tail = ["h7h6", "g1f2", "a7a6", "f2e2", "g8f7"]
        #expect(candidate.defenseProblem(["b4c3"] + tail, target: 25, preview: true) == nil)
        #expect(candidate.board.replay(["b4b3"] + tail) != nil)
        #expect(candidate.defenseProblem(["b4b3"] + tail, target: 25, preview: true) != nil)
        let tie = try attack("1n4k1/p6p/8/8/1RPR4/8/8/1N4K1 b - - 0 1", "b8c6")
        #expect(tie.forPreview(revision: 13).neglect == nil)
    }

    @Test func replayAllowsSecondVisitsAndRejectsAvailableClaims() throws {
        let cycle = ["g1f3", "g8f6", "f3g1", "f6g8"]
        let repeated = try LabLine(initialFEN: Position().fen, prefix: cycle)
        #expect(!repeated.supportsAttack(revision: 12))
        #expect(repeated.supportsAttack(revision: 13))
        #expect(!repeated.supportsProof(cycle + ["e2e4", "e7e5"], defense: true, revision: 13))
        #expect(repeated.supportsProof(["e2e4", "e7e5", "b1c3", "b8c6", "g1f3", "g8f6"],
                                      defense: true, revision: 13))
        for length in [7, 8] {
            let claim = try LabLine(initialFEN: Position().fen, prefix: Array((cycle + cycle).prefix(length)))
            #expect(!claim.supportsAttack(revision: 13))
        }
        let missing = try LabLine(start: repeated.board)
        #expect(!missing.supportsAttack(revision: 13))
    }

    @Test func quietRiskPreservesTiesAndIncludesRecoveryAwayFromTheTarget() throws {
        let board = try Position(fen: "6k1/2p5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1")
        let moves = try ["g1h3", "b1a3", "b1c3", "d4e3"].map { try #require(board.parse($0)) }
        let attack = try #require(board.afterPass?.parse("e5d4"))
        let ranked = board.rankQuietMoves(moves, attacks: [attack, attack], minimumGain: 2)
        #expect(ranked.map(\.move.uci) == ["b1a3", "g1h3", "b1c3", "d4e3"])
        #expect(ranked.map(\.risk) == [0, 2, 2, 3])

        // ...bxa6 answers Rxa6. A noncapturing promotion still counts as recovery.
        let guarded = try Position(fen: "6k1/1pp5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1")
        let promotion = try Position(fen: "6k1/P1p5/n7/4p3/3B4/8/1PP3PP/1N2K1N1 w - - 0 1")
        #expect(guarded.rankQuietMoves([moves[0]], attacks: [attack], minimumGain: 2).first?.risk == 1)
        #expect(promotion.rankQuietMoves([moves[0]], attacks: [attack], minimumGain: 2).first?.risk == 2)
    }

    @Test func cancelledWitnessExchangesAreIncomplete() async throws {
        let board = try Position(fen: "6k1/2p5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1")
        let quiet = try #require(board.parse("b1a3"))
        let attack = try #require(board.afterPass?.parse("e5d4"))
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(board.recoveryStop(after: quiet, capture: attack) == .exchangeIncomplete)
            #expect(board.rankQuietMoves([quiet], attacks: [attack], minimumGain: 2).first?.risk == 3)
        }.value
    }

    @Test func witnessCannotBlockAnOtherwiseSoundCountercapture() throws {
        func stop(_ fen: String, _ quiet: String, _ capture: String) throws -> PreviewStop? {
            let board = try Position(fen: fen)
            let move = try #require(board.parse(quiet))
            let take = try #require(board.playing(move).parse(capture))
            #expect(board.legalThreats(to: take.to).contains(take))
            return board.recoveryStop(after: move, capture: take)
        }
        // Na3 blocks Rxa6, but in the third position ...bxa6 would win the rook.
        let open = "6k1/2p5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1"
        #expect(try stop(open, "b1a3", "e5d4") == .recoveryRemoved)
        #expect(try stop(open, "b1c3", "e5d4") == nil)
        #expect(try stop("6k1/1pp5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1", "b1a3", "e5d4") == nil)
        #expect(try stop("rn2k1n1/1pp3pp/8/3b4/4P3/N7/2P5/6K1 b - - 0 1", "b8a6", "e4d5") == .recoveryRemoved)
        // Eight knights can trade on d4. Do not infer safety from an exhausted search.
        #expect(try stop("8/1r5k/P1N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1",
                         "h7h8", "a6b7") == .exchangeIncomplete)
    }

    @Test func twoMaterialComparisonsCannotAssignAnUnstableGrade() async throws {
        let prefix = ["e2e4", "e7e5", "d1h5", "g8f6"]
        let history = try LabLine(initialFEN: Position().fen, prefix: prefix)
        let base = MaterialProbe(position: history.board, previous: history.boards.dropLast().last)
        func comparison(_ score: String, _ wdl: String = "0 0 1000") throws -> Comparison {
            let best = try #require(SearchLine("info depth 20 score cp -135 wdl 0 160 840 pv h5e5 f8e7 e5f4 b8c6 g1f3 d7d5"))
            let played = try #require(SearchLine("info depth 20 score \(score) wdl \(wdl) pv b1c3 f6h5 c3d5 c7c6 d5c3 d7d6"))
            return Comparison(best: best, played: played, practiceTolerance: false)
        }
        let early = try comparison("cp -235"), late = try comparison("cp -430")
        #expect(late.prefersMaterialDefense(earlier: early))
        #expect(!late.supportsMaterialLoss(earlier: early))
        #expect(try !late.prefersMaterialDefense(earlier: comparison("cp -234")))
        #expect(try !late.prefersMaterialDefense(earlier: comparison("mate -5")))
        #expect(try !late.prefersMaterialDefense(earlier: comparison("cp -300", "0 180 820")))
        let answer = late.assessment(earlier: early)
        #expect(!answer.stable && answer.grade == nil)
        let trial = MaterialSearch(assessment: answer, earlierBest: early.best.moves, earlierPlayed: early.played.moves,
                                   decisiveLoss: false, sound: false, materialPreference: true)
        for version in [12, 13] {
            let probe = base.forPreview(revision: version)
            let result = try await probe.preview(initialFEN: Position().fen, prefix: prefix,
                baseline: base.confirm(nil), trials: ["b1c3": trial]) { _, _ in throw LabError.invalid }
            #expect(result.detector == version && !result.resolved)
            #expect((result.example != nil) == (version == 13))
        }
    }

    @Test func fifthOccurrenceCannotHideBehindAnAutomaticDraw() throws {
        // The queen on d2 is newly attacked. ...Nb8 would restore the initial
        // board for the fifth time and terminate the game automatically.
        let fen = "1n4kr/p5p1/8/8/8/8/3q2P1/RN4K1 w - - 0 1"
        let cycle = ["a1a2", "h8h7", "a2a1", "h7h8"]
        let prefix = cycle + cycle + cycle + ["b1c3", "b8c6", "c3b1"]
        let line = try LabLine(initialFEN: fen, prefix: prefix)
        #expect(line.supportsAttack(revision: 13))
        #expect(!line.supportsAttack(revision: 14))
        let fifth = try LabLine(initialFEN: fen, prefix: prefix + ["c6b8"])
        #expect(fifth.ended == .draw)
        let second = try LabLine(initialFEN: fen, prefix: cycle)
        #expect(second.supportsAttack(revision: 14))
        #expect(!second.supportsProof(cycle + ["b1c3", "b8c6"], defense: true, revision: 14))
        #expect(try !LabLine(start: second.board).supportsAttack(revision: 14))
    }

    @Test func defenseCannotConcedeTwoPointsAgainstAThreePointThreat() throws {
        // ...Bg6 attacks the rook. Rxh4 gxh4 loses the exchange. After f3,
        // even if Black waits, ...Bxe4 fxe4 is still available for two points.
        let fen = "6k1/2p2b2/8/6p1/4R2n/8/1P3P2/K7 b - - 0 1"
        let base = try attack(fen, "f7g6")
        let candidate = base.forPreview(revision: 14)
        #expect(candidate.minimumGain == 3 && candidate.targets == [28])
        let played = ["e4h4", "g5h4", "a1a2", "c7c6", "a2a3", "g8f7"]
        let unplayed = ["f2f3", "c7c6", "a1a2", "g8f7", "a2a3", "f7g8"]
        for line in [played, unplayed] {
            #expect(base.board.replay(line) != nil)
            #expect(base.forPreview(revision: 13).defenseProblem(line, target: 28, preview: true) == nil)
            #expect(candidate.defenseProblem(line, target: 28, preview: true) != nil)
            #expect(candidate.defenseProblem(line, target: 28, preview: false) == nil)
        }
        let safe = ["e4e3", "c7c6", "a1a2", "g8f7", "a2a3", "f7g8"]
        #expect(candidate.defenseProblem(safe, target: 28, preview: true) == nil)
    }

    @Test func anotherDefenseMustCompeteAtBothBudgets() throws {
        let fixture = MaterialTests()
        func line(_ moves: [String], cp: Int, wins: Int) throws -> SearchLine {
            try #require(SearchLine("info depth 16 score cp \(cp) wdl \(wins) 0 \(1000-wins) pv \(moves.joined(separator: " "))"))
        }
        let loss = try line(fixture.neglected, cp: -300, wins: 0)
        let best = try line(["h5h3"], cp: 0, wins: 500)
        let pair = Comparison(best: best, played: loss, practiceTolerance: false)
        let save = try line(fixture.defended, cp: -99, wins: 470)
        let trial = try #require(MaterialDefense(candidate: save, late: save, first: pair, last: pair)?.trial)
        #expect(trial.decisiveLoss && trial.assessment.playedLine == fixture.neglected)
        #expect(trial.earlierBest == fixture.defended && trial.assessment.bestLine == fixture.defended)
        for bad in [try line(fixture.defended, cp: -100, wins: 470),
                    try line(fixture.defended, cp: -50, wins: 469), best, loss] {
            #expect(MaterialDefense(candidate: save, late: bad, first: pair, last: pair) == nil)
            #expect(MaterialDefense(candidate: bad, late: save, first: pair, last: pair) == nil)
        }
    }

    @Test func secondDefenseUsesTheSameNeglectAndNeverGradesIt() async throws {
        let fixture = MaterialTests()
        let game = try fixture.item("Nc3").game
        let base = MaterialProbe(position: game.positions[4], previous: game.positions[3])
        let probe = base.forPreview(revision: 15)
        let failed = ["g1f3", "f6h5", "b1c3", "c7c6", "c3d5", "d7d6"]
        let result = Assessment(best: failed[0], bestLine: failed, playedLine: fixture.neglected,
                                verdict: "", detail: "", stable: true)
        let trial = MaterialSearch(assessment: result, earlierBest: failed, earlierPlayed: fixture.neglected,
                                   decisiveLoss: true, sound: false)
        let choices = probe.defenseCandidates(excluding: ["h5h3"])
        #expect(choices.contains("h5e5") && !choices.contains("h5h3") && !choices.contains("g1f3"))
        let prefix = game.moves.prefix(4).map(\.uci)
        func run(_ revision: Int, _ candidate: MaterialSearch) async throws -> MaterialReview {
            try await base.forPreview(revision: revision).preview(initialFEN: game.positions[0].fen, prefix: prefix,
                baseline: base.confirm(nil), trials: ["b1c3": trial], alternativeDefense: { quiet, original in
                    #expect(quiet.uci == "b1c3" && original.earlierBest == failed && revision == 15)
                    return candidate
                }) { _, _ in throw LabError.invalid }
        }
        let good = fixture.search(fixture.neglected, loss: true)
        let accepted = try await run(15, good)
        #expect(accepted.example == MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        #expect(!accepted.resolved && accepted.detector == 15)
        #expect(try await run(14, good).example == nil)
        #expect(try await run(15, trial).example == nil)
        #expect(try await run(15, fixture.search(failed, loss: true)).example == nil)
        await #expect(throws: CancellationError.self) {
            _ = try await probe.preview(initialFEN: game.positions[0].fen, prefix: prefix, baseline: base.confirm(nil),
                trials: ["b1c3": trial], alternativeDefense: { _, _ in throw CancellationError() }) { _, _ in throw LabError.invalid }
        }
    }

    @Test func survivingCaptureNeedsAnImmediateDurableAnswer() async throws {
        // Nc4 opens the b-file to the rook. If the pawn takes the bishop,
        // Rxb6 wins a knight. The published branch must show that answer.
        let fen = "6k1/2p5/1n2p3/8/3B4/8/1N4PP/1R2K1N1 b - - 0 1"
        let base = try attack(fen, "e6e5")
        let probe = base.forPreview(revision: 15)
        let defense = ["b2c4", "b6c8", "d4e3", "c7c6", "g1f3", "g8f7"]
        let quiet = ["g1h3", "e5d4", "h3f4", "c7c6", "f4e6", "g8f7"]
        let recovery = ["e5d4", "b1b6", "g8f7", "g1f3", "c7c6"]
        func search(_ best: [String], _ loss: [String]) -> MaterialSearch {
            let assessment = Assessment(best: best[0], bestLine: best, playedLine: loss,
                                        verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: assessment, earlierBest: best, earlierPlayed: loss,
                                  decisiveLoss: true, sound: false)
        }
        let witness = search(defense, quiet)
        func check(_ forced: MaterialSearch) async throws -> MaterialReview {
            try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: base.confirm(nil),
                trials: [quiet[0]: witness], forceCapture: { save, capture in
                    #expect(save.uci == defense[0] && capture.uci == quiet[1])
                    return forced
                }) { _, _ in throw LabError.invalid }
        }
        let refuted = search(Array(defense.dropFirst()), recovery)
        let result = try await check(refuted)
        #expect(result.example?.defense == [defense[0]] + recovery)
        #expect(result.example?.neglect == quiet && !result.resolved)
        let history = try LabLine(initialFEN: fen, prefix: ["e6e5"])
        #expect(result.validExample(history: history, previous: history.boards.first,
                                    originalTargets: base.targets, primary: true))
        var mate = refuted
        mate.bestHasMate = true
        #expect(try await check(mate).example == nil)
        let delayed = ["e5d4", "g1f3", "g8f7", "b1b6", "c7c6"]
        #expect(try await check(search(Array(defense.dropFirst()), delayed)).example == nil)
        let different = MaterialSearch(assessment: refuted.assessment, earlierBest: refuted.earlierBest,
            earlierPlayed: ["e5d4", "c4b6", "g8f7", "g1f3", "c7c6"], decisiveLoss: true, sound: false)
        #expect(try await check(different).example == nil)
    }

    @Test func finalQuietMustProveALossWithoutMate() async throws {
        let fen = "6k1/2p5/4p3/8/3B4/8/1PP3PP/1N2K1N1 b - - 0 1"
        let base = try attack(fen, "e6e5")
        let candidate = base.forPreview(revision: 15)
        let first = try #require(candidate.neglect)
        let second = try #require(candidate.alternate)
        let third = try #require(candidate.thirdQuiet())
        let last = try #require(candidate.nextQuiet(excluding: [first, second, third]))
        let defense = ["d4e3", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        func trial(_ move: Move, mate: Bool) -> MaterialSearch {
            let loss = move == last ? [move.uci, "e5d4", "e1f2", "c7c6", "f2e1", "g8f7"] :
                [move.uci, "g8f7", "e1f2", "c7c6", "f2e1", "f7g8"]
            let answer = Assessment(best: defense[0], bestLine: defense, playedLine: loss,
                                    verdict: "", detail: "", stable: true)
            return MaterialSearch(assessment: answer, earlierBest: defense, earlierPlayed: loss,
                                  decisiveLoss: true, sound: false, adverseMate: mate)
        }
        for (revision, earlierMate, mate) in [(14, false, false), (15, false, true), (15, false, false), (15, true, false)] {
            let trials = [first.uci: trial(first, mate: earlierMate), second.uci: trial(second, mate: earlierMate)]
            var calls = [Move]()
            let result = try await base.forPreview(revision: revision).preview(
                initialFEN: fen, prefix: ["e6e5"], baseline: base.confirm(nil), trials: trials
            ) { quiet, deeper in
                #expect(!deeper)
                calls.append(quiet)
                return trial(quiet, mate: quiet == last ? mate : earlierMate)
            }
            let extended = revision == 15 && !earlierMate
            #expect(calls == (extended ? [third, last] : [third]))
            if extended && !mate {
                #expect(result.example?.neglect.first == last.uci && !result.resolved)
            } else {
                #expect(result.example == nil && result.previewStop == (earlierMate ? .mate : .otherTarget))
            }
        }
    }
}
