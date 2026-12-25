import Foundation
import Testing
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct MixedLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_LIBRARY_COPY"] != nil &&
                   ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func prepareOnDisposableCopy() async throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(env["VERIFY_LIBRARY_COPY"]))
        let scratch = directory.appendingPathComponent("mixed-check.sqlite")
        try FileManager.default.copyItem(at: directory.appendingPathComponent("snapshot.sqlite"), to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let lib = Library()
        await lib.open(file: scratch)
        try #require(lib.ready)
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(env["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let count = lib.games.count, attempts = lib.practice.attempts.count
        if lib.practice.active != nil { lib.edit { $0.finish() } }
        if let current = lib.lab.current { _ = lib.leaveLab(current.token, end: true) }
        let limit = Int(env["VERIFY_MIXED_LIMIT"] ?? "") ?? 3
        var checked = 0
        for _ in 0..<limit {
            guard let ticket = lib.nextMixed(engine: engine) else { break }
            await lib.prepareMixed(ticket, using: engine)
            let saved = lib.analyses[ticket.gameID]?.mixed?[ticket.ply] != nil
            try #require(saved)
            checked += 1
        }
        var puzzles = 0
        for _ in 0..<3 {
            guard let ticket = lib.nextPuzzle(engine: engine) else { break }
            await lib.preparePuzzle(ticket, using: engine)
            let saved = lib.analyses[ticket.gameID]?.puzzleChecks?[ticket.ply] != nil
            try #require(saved)
            puzzles += 1
        }
        let reopened = Library()
        await reopened.open(file: scratch)
        try #require(reopened.ready)
        let deck = MixedDeck(games: reopened.games, analyses: reopened.analyses, practice: reopened.practice)
        print("Mixed sample", checked, "checked,", deck.qualified, "qualified,", deck.several, "multi-answer,", deck.items.count, "ready")
        let deckAfter = await reopened.personalPuzzles()
        print("Puzzle sample", puzzles, "checked,", deckAfter.ready, "ready")
        #expect(reopened.games.count == count)
        #expect(reopened.practice.attempts.count == attempts)
        #expect(deck.checked >= checked)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func unlistedSoundMoveWithRealStockfish() async throws {
        let engine = LocalEngine()
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        // Exercise the same unlisted move path used by practical decisions.
        let game = try #require(PGN.parse(Data("1. e4 e5 2. Nf3 Nc6 1/2-1/2".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        func saved(_ best: String) -> Assessment {
            Assessment(best: best, bestLine: [best], playedLine: [best], verdict: "",
                       detail: "", stable: true, grade: .sound,
                       witness: SearchWitness(discovery: best, best: [best], played: [best]))
        }
        let move = try #require(decision.position.parse("Nf3"))
        let answer = try await engine.checkReview(saved("e2e4"), decision: decision, move: move)
        #expect(answer.grade == .sound && answer.verdict == "Good alternative")
        #expect(answer.comparisonBudgets == MixedSearch.budgets)
        #expect(decision.validate(answer, for: move))

        // 1.f3 can fall just below the ten-point threshold. After 1.e4 e5,
        // 2.Ba6 lets the b7 pawn take a free bishop.
        let second = try #require(Decision(.game(item.id, 2), library: [item]))
        let weak = try #require(second.position.parse("Ba6"))
        let loss = try await engine.checkReview(saved("g1f3"), decision: second, move: weak)
        #expect(loss.grade == .miss)
        #expect(second.validate(loss, for: weak))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func oneClearTacticSurvivesChallengerSearch() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let line = try LabLine(start: Position(fen: "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"))
        let proof = try await MixedDetector.detect(line, executable: URL(fileURLWithPath: path), worker: EngineWorker())
        #expect(proof?.best == "e2e8")
        #expect(proof?.uniqueness != nil)
        #expect(proof?.choices.filter { $0.grade == .sound }.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func exactChoicesAreAvailableOffline() async throws {
        let several = try LabLine(start: Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"))
        let wins = try await EndgameTables.shared.choices(several)
        #expect(wins.results.values.filter { $0 == .win }.count > 1)
        #expect(MixedDetector.exact(several.board, choices: wins) == nil)
        let line = try LabLine(start: Position(fen: "4k3/8/8/8/8/8/r7/K7 w - - 0 1"))
        let source = try await EndgameTables.shared.choices(line)
        let proof = try #require(MixedDetector.exact(line.board, choices: source))
        #expect(proof.exact && proof.best == "a1a2")
        #expect(proof.uniqueness != nil)
        #expect(proof.choices.count == line.board.legalMoves.count)
        for (move, outcome) in source.results {
            #expect(proof.match(move)?.grade == (outcome == .draw ? .sound : .miss))
        }
    }
}
