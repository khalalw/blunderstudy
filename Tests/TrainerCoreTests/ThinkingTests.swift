import Foundation
import Testing
@testable import TrainerCore

struct ThinkingTests {
    let fixture = MixedDecisionTests()
    let french = "1.e4 e6 2.d4 d5 3.e5 c5 1-0"

    func timed() throws -> LibraryGame {
        let pgn = """
        [TimeControl "600+5"]
        1.e4 e6 2.d4 {[%clk 0:09:55.25]} d5 3.e5 {[%clk 0:09:30]} c5 1-0
        """
        return try LibraryGame(game: #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white,
                               imported: fixture.now)
    }

    @Test func contactIsIndependentOfStakesAndOfTheGameSwing() throws {
        let game = try timed(), exercise = Exercise.game(game.id, 4)
        let decision = try #require(Decision(exercise, library: [game]))
        let prefix = try fixture.line("e4 e6 d4 d5")
        let push = try fixture.trial(prefix, "e5 c5", 550)
        let take = try fixture.trial(prefix, "exd5 exd5", 520)
        let bad = try fixture.trial(prefix, "f3 dxe4", 130)
        var job = GameAnalysis(game)
        try job.recordMoment(MomentStudy(trials: [push, take, bad], engine: "Fixture"), decision: decision)
        let report = MomentReport(item: game, analysis: job)
        #expect(report.centers == [4] && report.narrow.isEmpty)
        #expect(report.studies[4]?.finding == .flexible)
        try job.recordMoment(MomentStudy(trials: [push, bad], engine: "Fixture"), decision: decision)
        #expect(MomentReport(item: game, analysis: job).narrow == [4])
        #expect(GameReport(item: game, analysis: job).turningPoints.isEmpty)
        let unstable = try fixture.trial(prefix, "f3 dxe4", 420, early: 460)
        #expect(MomentStudy(trials: [push, unstable], engine: "Fixture").finding != .narrow)
    }

    @Test func newPositionsRespectSavedReviewsClockCoverageAndRelatedBoards() throws {
        let game = try timed(), games = [game]
        var p = Practice()
        p.startThinking(mode: .calculation, clock: .original, games: [try fixture.fixture(french)], analyses: [:], now: fixture.now)
        #expect(p.active == nil)
        p.startThinking(mode: .recognition, clock: .original, games: games, analyses: [:], now: fixture.now)
        #expect(p.active?.items == [.game(game.id, 4)])
        p.finish()
        p.scheduleReview(.game(game.id, 4), days: 1, now: fixture.now)
        p.startThinking(mode: .recognition, clock: .original, games: games, analyses: [:], now: fixture.now)
        #expect(p.active == nil)
        let a = try fixture.fixture("1.e4 e5 2.Nf3 1-0")
        let b = try fixture.fixture("1.e4 e5 2.Nc3 0-1")
        p.startThinking(mode: .recognition, clock: .shared, games: [a,b], analyses: [:], now: fixture.now)
        #expect(p.active?.items.count == 1)
    }

    @Test func recognitionRequiresAnEarlyCallAndResumesWithoutASecondAnswer() throws {
        let game = try timed(), games = [game], key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: games))
        var p = Practice()
        p.startThinking(mode: .recognition, clock: .original, games: games, analyses: [:], now: fixture.now)
        let set = try #require(p.active?.thinking)
        #expect(p.submit(decision.example, library: games) == false)
        var draft = set.draft
        #expect(draft.enter("e5", for: decision, mode: set.mode) == false)
        draft.seconds = 5
        draft.decide(.think)
        draft.decide(.play)
        #expect(draft.enter("e5 c5", for: decision, mode: set.mode) == false)
        #expect(draft.enter("e4e5", for: decision, mode: set.mode) == true)
        p.saveThinking(draft, for: key, set: set.id, games: games, commit: false)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.active?.thinking?.draft == draft && p.validPuzzleHistory(in: games))
        draft.seconds = 601
        for _ in 0..<2 { p.saveThinking(draft, for: key, set: set.id, games: games, commit: true) }
        let answer = try #require(p.thoughts.first)
        #expect(answer.draft.call == .think && answer.draft.callSeconds == 5)
        #expect(answer.budget == 595.25 && answer.overBudget)
        #expect(answer.draft.confidence == nil)
        #expect(p.thoughts.count == 1 && p.attempts.isEmpty && p.reviewList.isEmpty)
        #expect(p.mixedViews?.count == 1)
        p.advanceThinking(UUID())
        #expect(p.active?.current == key)
        p.advanceThinking(answer.id)
        #expect(p.active?.current == nil && p.validThinking(in: games))
        p.removeGame(game.id)
        #expect(p.active == nil && p.thoughts.isEmpty && p.mixedViews?.isEmpty == true)
    }

    @Test func independentReplyCreditAfterBadFollowUp() throws {
        let game = try timed(), key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: [game]))
        var p = Practice()
        p.startThinking(mode: .calculation, clock: .original, games: [game], analyses: [:], now: fixture.now)
        let set = try #require(p.active?.thinking)
        var draft = set.draft
        #expect(draft.enter("e5 c5 e6 e7", for: decision, mode: set.mode) == false)
        #expect(draft.enter("e5 e4", for: decision, mode: set.mode) == false)
        #expect(draft.line.isEmpty)
        #expect(draft.enter("exd5", for: decision, mode: set.mode) == true)
        #expect(!draft.ready(for: decision, mode: .calculation))
        draft.keepCandidate()
        #expect(draft.enter("e5 c5 Qg4", for: decision, mode: set.mode) == true)
        #expect(draft.candidates == ["e4d5"])
        draft.note = "Compare pressure on d4."
        draft.display = .blind
        draft.confidence = 90
        p.saveThinking(draft, for: key, set: set.id, games: [game], commit: true)
        let id = try #require(p.thoughts.first?.id)
        let reply = try fixture.trial(fixture.line("e4 e6 d4 d5 e5"), "c5 c3", 510)
        let after = try fixture.line("e4 e6 d4 d5 e5 c5")
        let good = try fixture.trial(after, "c3 Nc6", 550), mistake = try fixture.trial(after, "Qg4 Nc6", 100)
        let score = reply.assessment(against: reply, practical: true)
        p.recordThinking(score, at: 0, id: id, games: [game])
        p.recordThinking(score, at: 1, id: id, games: [game])
        p.recordThinking(mistake.assessment(against: good, practical: true), at: 2, id: id, games: [game])
        let restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(restored.validPuzzleHistory(in: [game]))
        #expect(restored.active?.thinking?.draft.display == .blind)
        #expect(restored.thoughts.first?.draft.confidence == 90)
        #expect(restored.thoughts.first?.checks[0] == nil)
        #expect(restored.thoughts.first?.checks[1]?.grade == .sound)
        #expect(restored.thoughts.first?.checks[2]?.grade == .miss)
        let group = try #require(ThinkingGroup.groups(restored.thoughts).first)
        #expect(group.grades(at: 0).graded == 0)
        #expect(group.grades(at: 1).sound == 1 && group.grades(at: 1).graded == 1)
        #expect(group.grades(at: 2).sound == 0 && group.grades(at: 2).graded == 1)
    }

    @Test(arguments: [3, 5]) func sharedBudgetUsesOnlySubmittedThinkingTimeAndAcceptsMate(limit: Int) throws {
        let game = try fixture.fixture("1.f3 e5 2.g4 Qh4# 0-1", side: .black)
        let games = [game, try fixture.fixture("1.d4 d5 2.c4 1-0")]
        var p = Practice()
        p.startThinking(mode: .calculation, clock: .shared, games: games, analyses: [:],
                        now: fixture.now, display: .blind, lineLimit: limit)
        for i in 0..<2 {
            let session = try #require(p.active?.thinking)
            let exercise = try #require(p.active?.current)
            let decision = try #require(Decision(exercise, library: games))
            var draft = session.draft
            #expect(draft.display == .blind && draft.lineLimit == limit && draft.peeked == false)
            #expect(draft.studying == true && !draft.canEnter(for: decision, mode: session.mode))
            draft.hideAfterStudy()
            if decision.position.turn == .black {
                #expect(draft.enter("Qh4# g5", for: decision, mode: session.mode) == false)
                #expect(draft.enter("Qh4#", for: decision, mode: session.mode) == true)
                #expect(!draft.canEnter(for: decision, mode: session.mode))
            } else {
                #expect(draft.enter("c4 e6", for: decision, mode: session.mode) == true)
            }
            draft.seconds = 70
            p.saveThinking(draft, for: exercise, set: session.id, games: games, commit: true)
            let answer = try #require(p.thoughts.last)
            #expect(answer.budget == (i == 0 ? 120 : 50))
            #expect(answer.overBudget == (i == 1))
            p.advanceThinking(answer.id)
        }
        #expect(p.active?.thinking?.used == 140)
        let groups = ThinkingGroup.groups(p.thoughts)
        #expect(groups.count == 1 && groups.first?.lineLimit == limit && groups.first?.answers.count == 2)
    }

    @Test func fivePliesAndPeekSurviveCheckpointButDoNotCarryPeekToNextPosition() throws {
        let game = try timed(), games = [game], key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: games))
        var practice = Practice()
        practice.startThinking(mode: .calculation, clock: .original, games: games, analyses: [:],
                               now: fixture.now, display: .blind, lineLimit: 5)
        let set = try #require(practice.active?.thinking)
        var draft = set.draft
        #expect(draft.enter("e5 c5", for: decision, mode: set.mode) == false)
        #expect(!draft.ready(for: decision, mode: set.mode))
        draft.hideAfterStudy()
        draft.display = .visualize
        #expect(draft.peeked == true && draft.recordedDisplay == .blind && draft.line.isEmpty)
        draft.display = .board
        draft.display = .visualize
        #expect(draft.enter("e5 c5 c3 Nc6 Nf3 f6", for: decision, mode: set.mode) == false)
        #expect(draft.line.isEmpty)
        #expect(draft.enter("e5 c5 c3 Nc6 Nf3", for: decision, mode: set.mode) == true)
        #expect(draft.ready(for: decision, mode: set.mode) && !draft.canEnter(for: decision, mode: set.mode))
        var invalid = draft
        invalid.lineLimit = 3
        #expect(!invalid.ready(for: decision, mode: set.mode))
        invalid.lineLimit = 6
        #expect(!invalid.ready(for: decision, mode: set.mode))
        practice.saveThinking(draft, for: key, set: set.id, games: games, commit: false)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let saved = try #require(practice.active?.thinking?.draft)
        #expect(saved == draft && saved.recordedDisplay == .blind)
        practice.saveThinking(saved, for: key, set: set.id, games: games, commit: true)
        let answer = try #require(practice.thoughts.first)
        practice.advanceThinking(answer.id)
        let next = try #require(practice.active?.thinking?.draft)
        #expect(next.display == .visualize && next.lineLimit == 5 && next.peeked == false)
        #expect(practice.validThinking(in: games))
    }

    @Test func groupByDisplayLengthAndPeekWithoutMixingUngradedReplies() throws {
        let game = try timed(), key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: [game]))
        var practice = Practice()
        for limit in [3, 5] {
            for display in ThinkingDisplay.allCases {
                for peek in display == .board ? [false] : [false, true] {
                    practice.startThinking(mode: .calculation, clock: .original, games: [game], analyses: [:],
                                           now: fixture.now, display: display, lineLimit: limit)
                    let set = try #require(practice.active?.thinking)
                    var draft = set.draft
                    draft.hideAfterStudy()
                    if peek {
                        draft.display = .board
                        draft.display = display
                    }
                    #expect(draft.studying == false)
                    #expect(draft.peeked == peek)
                    #expect(draft.enter("e5 c5", for: decision, mode: set.mode) == true)
                    practice.saveThinking(draft, for: key, set: set.id, games: [game], commit: true)
                    practice.finish()
                }
            }
        }
        let groups = ThinkingGroup.groups(practice.thoughts)
        #expect(groups.count == 10)
        for group in groups {
            #expect(group.answers.count == 1)
            #expect(group.grades(at: 1).graded == 0)
            #expect(group.display == group.answers.first?.draft.display)
            #expect(group.peeked == group.answers.first?.draft.peeked)
            #expect(group.lineLimit == group.answers.first?.draft.lineLimit)
        }
    }

    @Test func traceUsesDisplayOrientation() throws {
        for side in BoardPerspective.allCases {
            for square in 0..<64 {
                let prompt = CoordinatePrompt(trace: square, side: side)
                let tokens = prompt.text.split(separator: " ")
                let start = try #require((0..<64).first { side.label(at: $0) == tokens[0] })
                let dx = try #require(Int(tokens[1].dropFirst())) * (tokens[1].first == "←" ? -1 : 1)
                let dy = try #require(Int(tokens[2].dropFirst())) * (tokens[2].first == "↑" ? -1 : 1)
                #expect(side.square(at: start + dx + dy * 8) == square)
                #expect(prompt.spoken.contains("Start at"))
            }
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func livePredictionsAreCancellableAndRestorable() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let db = file.appendingPathComponent("Test.sqlite")
        let game = try timed(), games = [game], key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: games))
        let library = Library()
        await library.open(file: db)
        library.confirmImport(games)
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        library.edit { $0.startThinking(mode: .calculation, clock: .original, games: games, analyses: [:],
                                        now: fixture.now, display: .visualize, lineLimit: 5) }
        let set = try #require(library.practice.active?.thinking)
        var draft = set.draft
        #expect(draft.enter("e5 c5 c3 Nc6 Nf3", for: decision, mode: set.mode) == true)
        library.edit { $0.saveThinking(draft, for: key, set: set.id, games: games, commit: true) }
        let id = try #require(library.practice.thoughts.first?.id)
        let task = Task { try await library.checkThinking(id, using: engine) }
        task.cancel()
        _ = try? await task.value
        #expect(library.practice.thoughts.first?.checks.isEmpty == true)
        try await library.checkThinking(id, using: engine)
        let reopened = Library()
        await reopened.open(file: db)
        let answer = try #require(reopened.practice.thoughts.first)
        #expect(answer.checks.count == 5 && reopened.practice.attempts.isEmpty)
        #expect(answer.checks[1]?.playedLine.first == "c7c5")
        #expect(answer.checks[2]?.playedLine.first == "c2c3")
        #expect(answer.checks[3]?.playedLine.first == "b8c6")
        #expect(answer.checks[4]?.playedLine.first == "g1f3")
    }
}
