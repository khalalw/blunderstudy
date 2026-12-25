import Foundation
import Testing
@testable import TrainerCore

struct CalibrationTests {
    @Test func levelsScoresAndMissingEvidence() {
        let empty = Calibration([(Int, Bool)]())
        #expect(empty.mean == nil && empty.gap == nil && empty.levels.allSatisfy { $0.observed == nil })
        let example = Calibration([(90,true), (90,true), (90,true), (90,false)])
        #expect(abs((example.brier ?? 0) - 0.21) < 0.000001)
        #expect(abs((example.gap ?? 0) - 15) < 0.000001)
        #expect(abs((example.deviation ?? 0) - 0.15) < 0.000001)
        #expect(example.discrimination == 0.5)
        let inverse = Calibration([(10,true), (90,false)])
        #expect(inverse.discrimination == 0 && inverse.gap == 0)
        #expect(Calibration([(90,true)]).discrimination == nil)
    }

    @MainActor @Test func ungradedInvitationsStayInCoverage() throws {
        let library = Library()
        library.useTemporaryLibrary()
        for (index, sample) in Sample.all.prefix(2).enumerated() {
            let item = Exercise.sample(sample.id)
            let move = try #require(Decision(item, library: [])?.position.legalMoves.first)
            library.edit { $0.start(items: [item], minutes: 5) }
            library.displayExercise(item, rate: 100)
            library.edit { _ = $0.submit(move, library: []) }
            let prompt = try #require(library.practice.confidencePrompt)
            library.displayedConfidence(prompt.id)
            if index == 0 {
                #expect(library.respondToConfidence(prompt.id, probability: 75))
                let id = try #require(library.practice.answer?.id)
                let check = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
                    verdict: "Fixture", detail: "", stable: true, grade: .sound, firstMove: .init(.matched, .sound))
                library.edit { $0.record(check, for: id, library: []) }
                library.edit { $0.finish() }
            }
        }
        let rows = library.practice.forecasts(analyses: [:])
        #expect(Set(rows.map(\.setting)).count == 1 && Set(rows.map(\.cohort)).count == 2)
        #expect(Set(rows.map(\.method)) == ["Engine estimate", "Unverified"])
        #expect(rows.filter(\.invited).count == 2 && Calibration(rows).count == 1)
    }

    @Test func clusterResamplingIsStableAndAbstainsOnSparseOrUniformSamples() throws {
        let a = (0..<25).map { GameCluster(saves: $0 % 2, n: 2) }
        let b = (0..<25).map { GameCluster(saves: 1 + $0 % 2, n: 2) }
        let result = try #require(TransferInterval(a,b))
        #expect(result.lower == TransferInterval(a,b)?.lower && result.lower < result.upper)
        #expect(TransferInterval([GameCluster(saves: 12, n: 20)], [GameCluster(saves: 6, n: 8)]) == nil)
        #expect(TransferInterval(a, Array(repeating: GameCluster(saves: 2, n: 2), count: 20)) == nil)
        #expect(TransferPeriod().sensitivity == nil)
    }

    @MainActor @Test func onlyVerifiedMissBreaksDueTieAndSecondReviewStaysSeparate() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date()
        let items = Sample.all.prefix(3).map { Exercise.sample($0.id) }
        for (key, probability) in zip(items, [75,90,50]) {
            library.edit { $0.start(items: [key], minutes: 5) }
            library.displayExercise(key, rate: 100)
            let board = try #require(Decision(key, library: [])?.position)
            let move = try #require(board.legalMoves.first)
            library.edit { _ = $0.submit(move, library: [], now: now) }
            let prompt = try #require(library.practice.confidencePrompt)
            library.displayedConfidence(prompt.id)
            #expect(library.respondToConfidence(prompt.id, probability: probability))
            let answer = try #require(library.practice.answer)
            let check = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
                verdict: "Fixture", detail: "", stable: true, grade: .miss, firstMove: .init(.matched, .miss))
            library.edit { $0.record(check, for: answer.id, library: []) }
            library.edit { $0.finish() }
        }
        let due = now.addingTimeInterval(86400)
        let state = library.practice
        #expect(state.forecasts(analyses: [:]).filter(\.surprise).count == 2)
        #expect(state.availableReviews(in: [], analyses: [:], now: due, dueOnly: true).first == items[1])
        #expect(state.dueDate(items[1]) == due)
        let item = items[1]
        library.edit { $0.start(items: [item], minutes: 5) }
        library.displayExercise(item, rate: 100)
        let move = try #require(Decision(item, library: [])?.position.legalMoves.first)
        library.edit { _ = $0.submit(move, library: [], now: due) }
        let prompt = try #require(library.practice.confidencePrompt)
        #expect(library.respondToConfidence(prompt.id, probability: 25, now: due))
        let rows = library.practice.forecasts(analyses: [:])
        #expect(rows.first?.group == .due && rows.first?.grade == nil)
        #expect(rows.filter { $0.group == .first }.count == 3)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func marginsRequireTwoWinningChoices() async throws {
        let data = Data("""
        [SetUp "1"]
        [FEN "8/k1P5/3K4/8/8/8/8/8 w - - 0 1"]

        1.c8=Q 1-0
        """.utf8)
        let item = try LibraryGame(game: #require(PGN.parse(data).games.first), side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id,0), library: [item]))
        let result = try await EndgameTables.shared.margins(decision, played: "c7c8q", alternative: "c7c8r")
        #expect(result.map(\.replies) == [1,3])
        let unsupported = try await EndgameTables.shared.margins(decision, played: "c7c8n", alternative: "c7c8r")
        #expect(unsupported.isEmpty)
    }
}
