import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct LabAnalysisTests {
    @Test func agreementRequiresAnOutcomeNotJustExpectedPoints() throws {
        func score(_ cp: Int, _ stats: String) throws -> SearchLine {
            try #require(SearchLine("info depth 18 score cp \(cp) wdl \(stats) pv d2d4 d7d5"))
        }
        let win = try score(700, "1000 0 0")
        let smaller = try score(260, "968 32 0")
        let draw = try score(0, "0 1000 0")
        let volatile = try score(0, "500 0 500")
        #expect(volatile.expected == draw.expected)
        #expect(LabEstimate.consensus([win, smaller]) == .win)
        #expect(LabEstimate.consensus([draw, volatile]) == nil)
        #expect(LabEstimate.consensus([draw, win]) == nil)
        #expect(LabEstimate.consensus([volatile, volatile]) == nil)
        let verdict = LabDecision(ply: 1, submitted: .now, before: .win, after: .win,
                                  best: nil, reply: nil, evidence: "simulation")
        #expect(verdict.kept(.win) == true)
        #expect(verdict.kept(.draw) == true)
    }

    @Test func playWaitsForCheckBeforeOpponentAndIgnoresStaleGrades() throws {
        let lib = Library()
        lib.useTemporaryLibrary()
        let line = try LabLine(start: Position(fen: "7k/8/6p1/8/8/8/1PP5/R5K1 w - - 0 1"))
        let exercise = LabExercise(source: .study("Rook"), line: line, goal: .win, evidence: "simulation")
        #expect(lib.startLab(exercise))
        let run = try #require(lib.lab.current)
        let move = try #require(line.board.parse("Ra3"))
        #expect(lib.playLab(move, token: run.token))
        let played = try #require(lib.lab.current)
        let check = try #require(played.waiting)
        let reply = try #require(played.line.board.legalMoves.first)
        #expect(!played.needsWork && !played.canMove && played.line.moves.last == move)
        #expect(!lib.applyLab(.reply(reply), token: played.token))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: false))
        let resumed = try #require(lib.lab.current?.waiting)
        #expect(resumed.id != check.id)
        let token = lib.lab.current?.token
        let unresolved = LabDecision(ply: check.ply, submitted: check.submitted, before: .win, after: nil,
                                     best: nil, reply: nil, evidence: "simulation")
        #expect(!lib.finishLabCheck(unresolved, id: check.id))
        #expect(lib.finishLabCheck(unresolved, id: resumed.id))
        #expect(!lib.finishLabCheck(unresolved, id: check.id))
        let released = try #require(lib.lab.current)
        #expect(token != released.token && released.needsWork)
        #expect(lib.applyLab(.reply(reply), token: released.token))
        #expect(lib.lab.current?.uncertain == true && lib.lab.cards.isEmpty)
    }

    @Test func deferredVerdictsStopOnlyOnLossOfObjective() throws {
        let line = try LabLine(start: Position(fen: "7k/8/6p1/8/8/8/1PP5/R5K1 w - - 0 1"))
        for goal in [LabOutcome.win, .draw] {
            for outcome in [LabOutcome.win, .draw, .loss] {
                let lib = Library()
                lib.useTemporaryLibrary()
                let exercise = LabExercise(source: .study("Rook"), line: line, goal: goal, evidence: "simulation")
                try #require(lib.startLab(exercise))
                let move = try #require(line.board.parse("Ra3"))
                try #require(lib.playLab(move, token: try #require(lib.lab.current).token))
                let check = try #require(lib.lab.current?.waiting)
                let decision = LabDecision(ply: check.ply, submitted: check.submitted, before: goal, after: outcome,
                                           best: nil, reply: nil, evidence: "simulation")
                try #require(lib.finishLabCheck(decision, id: check.id))
                let run = try #require(lib.lab.current)
                let missed = outcome == .loss || (goal == .win && outcome == .draw)
                #expect(run.stoppedOnMiss == missed)
                #expect(run.needsWork != missed)
                #expect(run.result == nil && run.valid)
                #expect(lib.lab.cards.count == (missed ? 1 : 0))
                #expect(!lib.finishLabCheck(decision, id: check.id))
            }
        }
    }

    @Test func candidatesAvailableAtImportAndDoNotContainOriginalReplies() async throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"7k/8/6p1/8/8/8/1PP5/R5K1 w - - 0 1\"]\n\n1.Ra3 Kh7 1/2-1/2"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let choices = try await LabCandidate.personal(in: [item], analyses: [:], practice: Practice(), at: item.imported)
        #expect(choices.count == 1 && choices.first?.line.moves.isEmpty == true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1" &&
                   ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func compareLocalEngineAgainstHeldOutOutcomes() async throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"]))
        let engine = LocalEngine()
        try await engine.connect(url)
        defer { engine.disconnect() }
        var resolved = 0
        for fen in ["k7/8/1K6/8/8/8/8/7R w - - 0 1", "7k/6r1/8/8/8/8/1R6/K7 w - - 0 1",
                    "8/k1P5/2K5/8/8/8/8/8 w - - 0 1", "8/4k3/8/4K3/4P3/8/8/8 w - - 0 1"] {
            let line = try LabLine(start: Position(fen: fen))
            let prediction = try await engine.estimateLab(line, actual: nil)
            let exact = try await EndgameTables.shared.choices(line)
            if let value = prediction.before {
                #expect(value == exact.before)
                resolved += 1
            }
        }
        print("Lab calibration sample: \(resolved) graded, \(4 - resolved) withheld.")
        #expect(resolved >= 2)
        let game = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/6pP/6Rr w - - 0 1"))
        let seed = LabExercise(source: .study("Transition"), line: game, goal: .win, evidence: "simulation")
        var run = LabRun(seed: seed, selection: .chosen, now: .now, settings: .init(mode: .coach))
        run.pending = try #require(game.board.parse("Rxg2")).uci
        run.submitted = .now
        let verdict = try await engine.checkLab(run)
        let exact = await EndgameTables.shared.probe([game.board, game.board.playing(try #require(game.board.parse("Rxg2")))], at: 1)
        #expect(verdict.after == exact?.labOutcome.opposite)
        #expect(!verdict.exact)
    }
}
