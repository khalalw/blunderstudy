import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct LabLessonTests {
    private func example(_ fen: String, _ san: String) throws -> LabLine {
        var line = try LabLine(start: Position(fen: fen))
        line.append(try #require(line.board.parse(san)))
        return line
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func comparePromotionWithStalemateInBothDirections() async throws {
        let fen = "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"
        for san in ["c8=R", "c8=Q"] {
            let line = try example(fen, san)
            let decision = try await EndgameTables.shared.decision(in: line.prefix(0), move: line.moves[0],
                                                                   submitted: .now, coach: true)
            let lesson = try #require(LabLesson(decision, in: line))
            let other = try #require(lesson.alternative)
            #expect(lesson.exact && lesson.played.position == line.board)
            #expect(lesson.played.title == (san == "c8=R" ? "Promotion" : "Stalemate"))
            #expect(other.title == (san == "c8=R" ? "Stalemate" : "Promotion"))
            #expect(other.outcome == (san == "c8=R" ? .draw : .win))
            #expect(line.boards[0].playing(other.move) == other.position)
            #expect(lesson.scope != nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func onlyCoachPausesAfterQuietMoveAndResumeDoesNotChangeTheLine() async throws {
        let line = try example("4k3/R3p3/8/3K4/8/8/8/8 w - - 0 1", "Ke6")
        let tables = EndgameTables.shared
        let seed = try await tables.exercise(line.prefix(0), source: .study("Rook"))
        for mode in LabMode.allCases {
            let lib = Library()
            lib.useTemporaryLibrary()
            try #require(lib.startLab(seed, settings: LabSettings(mode: mode)))
            let first = try #require(lib.lab.current)
            try #require(lib.playLab(line.moves[0], token: first.token))
            let pending = try #require(lib.lab.current)
            let work = try await tables.advance(pending)
            try #require(lib.applyLab(work, token: pending.token))
            let checked = try #require(lib.lab.current)
            #expect(checked.firstMiss == nil && checked.finished == nil && lib.lab.cards.isEmpty)
            #expect(checked.needsWork == (mode == .play))
            #expect((checked.decisions.last?.comparison != nil) == (mode == .coach))
            if mode == .coach {
                #expect(checked.stop == .checkpoint && !checked.canFinishLesson)
                lib.continueLab(checked.token, finishLesson: true)
                #expect(lib.lab.current?.stop == .checkpoint)
                try #require(lib.leaveLab(checked.token, end: false))
                let data = try JSONEncoder().encode(lib.lab.current)
                let saved = try JSONDecoder().decode(LabRun.self, from: data)
                #expect(saved.valid && saved.stop == .checkpoint)
                let grade = try #require(saved.decisions.first)
                let lesson = try #require(LabLesson(grade, in: saved.line))
                #expect(lesson.played.outcome == .win && lesson.alternative?.outcome == .draw)
                #expect(lesson.scope == "16 of 18 legal moves win.")
                lib.continueLab(checked.token)
                #expect(lib.lab.current?.stop == .checkpoint)
                lib.continueLab(saved.token)
            }
            let active = try #require(lib.lab.current)
            #expect(active.needsWork && active.line.board == line.board && active.decisions.count == 1)
            #expect(!active.lessonCompleted && active.result == nil)
            try #require(lib.applyLab(try await tables.advance(active), token: active.token))
            #expect(lib.lab.current?.canMove == true && lib.lab.current?.ply == 2)
        }
    }

    @Test func noInventedAlternativeOrCountFromPartialEvidence() throws {
        let line = try example("8/4k3/8/3K4/4P3/8/8/8 w - - 0 1", "Ke5")
        let options = LabChoices(before: .draw, results: [line.moves[0]: .draw], principal: line.moves[0])
        var decision = LabDecision(ply: 0, submitted: .now, before: .draw, after: .draw, best: nil,
                                   reply: nil, evidence: EndgameTables.catalog)
        decision.comparison = LabComparison(options, board: line.boards[0], played: line.moves[0])
        let lesson = try #require(LabLesson(decision, in: line))
        #expect(lesson.scope == nil && lesson.alternative == nil)
        #expect(lesson.played.title == "Direct opposition")
        let ungraded = LabDecision(ply: 0, submitted: .now, before: .draw, after: nil, best: nil,
                                   reply: nil, evidence: "History unresolved")
        #expect(LabLesson(ungraded, in: line) == nil)
    }

    @Test func blackPerspectiveAndEstimatesDoNotImplyExhaustiveCoverage() throws {
        let line = try example("8/8/8/3k4/3p4/8/8/6K1 b - - 0 1", "d3")
        let verdict = LabDecision(ply: 0, submitted: .now, before: .win, after: .win, best: "d5c4",
                                  reply: nil, evidence: "fixture")
        let lesson = try #require(LabLesson(verdict, in: line))
        #expect(!lesson.exact && lesson.scope == nil && lesson.played.detail.contains("2 ranks"))
        #expect(lesson.alternative?.outcome == .win)
    }
}
