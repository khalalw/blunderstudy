import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct LabTests {
    let fen = "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"
    func sample() throws -> LabExercise {
        LabExercise(source: .study("Promotion"), line: try LabLine(start: Position(fen: fen)), goal: .win,
                    evidence: EndgameTables.catalog)
    }

    @Test func rulesApplyBeforeTableCoverage() throws {
        var line = try LabLine(start: Position())
        for n in 1...4 {
            for move in ["Nf3", "Nf6", "Ng1", "Ng8"] { line.append(try #require(line.board.parse(move))) }
            #expect(line.claimable == (n >= 2))
            #expect(line.ended == (n == 4 ? .draw : nil))
        }
        let mate = try LabLine(start: Position(fen: "k6R/8/1K6/8/8/8/8/8 b - - 150 89"))
        #expect(mate.ended == .loss)
        let limit = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 150 89"))
        #expect(limit.ended == .draw)
        let possible = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/8/6NN w - - 0 1"))
        #expect(possible.ended == nil)
        let unknown = LabExercise(source: .study("Missing history"), line: try LabLine(start:
            Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 7 89")), goal: .win, evidence: "")
        #expect(!unknown.valid)
    }

    @Test func pendingMoveSurvivesReopeningWithoutSpendingAnotherReview() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("lab.sqlite")
        let now = Date.now
        let key = Exercise.sample("sample-01")
        let first = Library()
        await first.open(file: file)
        first.edit {
            $0.start(items: [key], minutes: 5)
            $0.scheduleReview(key, days: 2, now: now)
        }
        let seed = try sample()
        #expect(first.startLab(seed))
        first.labOnScreen = true
        let run = try #require(first.lab.current)
        let queen = try #require(run.line.board.parse("c8=Q"))
        #expect(first.playLab(queen, token: run.token, now: now))
        #expect(!first.playLab(queen, token: run.token))
        let resumed = Library()
        await resumed.open(file: file)
        let pending = try #require(resumed.lab.current)
        #expect(resumed.hasPausedLab && !resumed.labOnScreen && !resumed.labBlocksOtherPractice)
        #expect(pending.id == run.id && pending.pending == queen.uci)
        let verdict = LabWork.checked(LabDecision(ply: 0, submitted: now, before: .win, after: .draw,
                                                   best: "c7c8r", reply: nil, evidence: seed.evidence))
        #expect(resumed.applyLab(verdict, token: pending.token))
        #expect(!resumed.applyLab(verdict, token: pending.token))
        let final = Library()
        await final.open(file: file)
        let answer = try #require(final.lab.current)
        #expect(answer.result == .draw && answer.firstMiss?.ply == 0 && answer.decisions.count == 1)
        #expect(final.lab.due(at: now.addingTimeInterval(86399)).isEmpty)
        #expect(final.lab.due(at: now.addingTimeInterval(86401)).count == 1)
        #expect(final.retryLab(answer.token))
        #expect(final.lab.current?.selection == .retry && final.lab.history.count == 1)
        #expect(final.practice.active?.current == key)
        #expect(final.practice.dueDate(key) == first.practice.dueDate(key))
    }

    @Test func invalidPendingAndHintAreRejected() throws {
        var run = LabRun(seed: try sample(), selection: .fresh, now: .now)
        run.pending = "c7c8r"
        #expect(!run.valid)
        run.pending = nil
        run.hints = [LabHint(ply: -1, at: .now, square: 517)]
        #expect(!run.valid)
    }

    @Test func coachEndsBeforeReplyAndAllowsRetry() throws {
        let seed = try sample()
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.startLab(seed, settings: LabSettings(mode: .coach)))
        let move = try #require(seed.line.board.parse("Kd7"))
        let now = Date.now
        let run = try #require(library.lab.current)
        #expect(library.playLab(move, token: run.token, now: now))
        let work = LabWork.checked(.init(ply: 0, submitted: now, before: .win, after: .draw,
                                        best: "c7c8r", reply: nil, evidence: "fixture"))
        #expect(library.applyLab(work, token: try #require(library.lab.current?.token)))
        let paused = try #require(library.lab.current)
        #expect(paused.stoppedOnMiss && paused.reviewPly == 1)
        #expect(!paused.needsWork && !paused.canMove)
        library.continueLab(paused.token)
        let active = try #require(library.lab.current)
        #expect(!active.needsWork && active.finished != nil)
        #expect(!library.applyLab(.reply(try #require(active.line.board.legalMoves.first)), token: paused.token))
        #expect(library.lab.cards.count == 1)
        #expect(library.retryLab(active.token))
        #expect(library.lab.current?.line.board == seed.line.board)
        #expect(library.lab.current?.selection == .retry)
        #expect(library.lab.history.first?.result == nil)
    }

    @Test func hintRecordedBeforeHelpAndRetryIsUnscored() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let seed = try sample()
        let move = try #require(seed.line.board.parse("c8=R"))
        #expect(library.startLab(seed))
        let first = try #require(library.lab.current)
        #expect(library.revealLabHint(move, token: first.token))
        let second = try #require(library.lab.current)
        #expect(second.assisted && second.hintSquare == move.from)
        #expect(!library.revealLabHint(move, token: second.token))
        #expect(library.lab.cards.count == 1)
        #expect(library.lab.cards[seed.key]?.card.reps == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func sameVerdictEveryStrengthAndCheckpointIsNotWin() async throws {
        let tables = EndgameTables.shared
        let seed = try sample()
        for strength in LabDifficulty.allCases {
            let lib = Library()
            lib.useTemporaryLibrary()
            #expect(lib.startLab(seed, settings: LabSettings(mode: .coach, difficulty: strength)))
            let initial = try #require(lib.lab.current)
            let hint = try await tables.hint(initial)
            #expect(hint.uci == "c7c8r")
            #expect(lib.playLab(hint, token: initial.token))
            let active = try #require(lib.lab.current)
            let check = try await tables.advance(active)
            #expect(lib.applyLab(check, token: active.token))
            let stopped = try #require(lib.lab.current)
            #expect(stopped.stop == .checkpoint && stopped.firstMiss == nil)
            lib.continueLab(stopped.token, finishLesson: true)
            #expect(lib.lab.current?.lessonCompleted == true)
            #expect(lib.lab.current?.result == nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func reducedStrengthUsesSeparateLegalReply() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        var run = LabRun(seed: try sample(), selection: .fresh, now: .now, settings: LabSettings(difficulty: .practice))
        run.push(try #require(run.line.board.parse("c8=R")), now: .now)
        let reply = try await engine.labAdvance(run)
        guard case let .reply(move) = reply else { Issue.record("Missing reply"); return }
        #expect(move.uci == "a7a6")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func claimsNeverReplaceAnAvailableMate() async throws {
        var line = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1"))
        for move in ["Rh2", "Kb8", "Rh1", "Ka8", "Rh2", "Kb8", "Rh1"] {
            line.append(try #require(line.board.parse(move)))
        }
        let repeatMove = try #require(line.board.parse("Ka8"))
        #expect(line.intendedClaims.contains(repeatMove))
        line.append(repeatMove)
        #expect(line.claimable)
        let choices = try await EndgameTables.shared.choices(line)
        #expect(choices.before == .win && choices.best?.uci == "h1h8")
        let choices2 = LabChoices(before: nil, results: [repeatMove:.draw], principal: nil)
        #expect(choices2.defense() == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func exactPlayAndEquivalentMoves() async throws {
        let tables = EndgameTables.shared
        let seeds = try await tables.starters(games: [], practice: Practice(), analyses: [:])
        #expect(seeds.contains { $0.goal == .draw && $0.side == .black })
        let rook = try LabLine(start: Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1"))
        let options = try await tables.choices(rook)
        #expect(options.results.values.filter { $0 == .win }.count > 1)
        let lib = Library()
        lib.useTemporaryLibrary()
        let seed = try sample()
        let alternatives = try await tables.choices(seed.line)
        #expect(alternatives.results[try #require(seed.line.board.parse("c8=Q"))] == .draw)
        #expect(alternatives.results[try #require(seed.line.board.parse("c8=R"))] == .win)
        #expect(lib.startLab(seed))
        for notation in ["c8=R", "Ka6", "Ra8#"] {
            let run = try #require(lib.lab.current)
            #expect(run.side == .white)
            if run.canMove {
                let move = try #require(run.line.board.parse(notation))
                #expect(lib.playLab(move, token: run.token))
            }
            let current = try #require(lib.lab.current)
            let work = try await tables.advance(current)
            #expect(lib.applyLab(work, token: current.token))
        }
        #expect(lib.lab.current?.result == .win)
        #expect(lib.lab.current?.firstMiss == nil)
        #expect(lib.lab.cards.isEmpty)
    }
}
