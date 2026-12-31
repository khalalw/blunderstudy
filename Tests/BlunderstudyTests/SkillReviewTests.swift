import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

struct SkillReviewTests {
    @Test(arguments: [false, true])
    func recommendationUsesItsOwnDenominatorAndKeepsFullGroupAccessible(aboveBaseline: Bool) throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for (index, move) in ["a4", "b3", "e4", "e3", "f4", "f3", "g4", "g3", "h3", "h4", "a4", "a3"].enumerated() {
            let text = """
            [Link "https://www.chess.com/game/live/\(index)"]
            [White "Student"]
            [Black "Opponent"]
            [TimeControl "600"]

            1.\(move) e6 2.d4 Bb4+ 3.c3 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            let grade: Assessment.Grade? = index == 11 ? nil : (index < 6 || index == 10 ? .miss : .sound)
            let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["c2c3"], verdict: "Fixture",
                                    detail: "", stable: grade != nil, grade: grade)
            let other: Assessment.Grade? = aboveBaseline ? .sound : grade
            let baseline = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["d2d4"], verdict: "Fixture",
                                      detail: "", stable: other != nil, grade: other)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: baseline, engine: "Fixture", checked: .now), at: 2, in: item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
            jobs[item.id] = job
            games.append(item)
        }
        let data = SkillReport(items: games.reversed(), analyses: jobs)
        let full = try #require(SkillReview(group: .check).selection(in: data, endings: [:]))
        #expect(!full.suggested && full.rows.count == 12 && full.summary.misses == 7)
        if !aboveBaseline {
            #expect(data.recommendation == nil)
            #expect(SkillReview().selection(in: data, endings: [:])?.suggested == false)
            return
        }
        let priority = try #require(data.recommendation)
        #expect(priority.id == .check)
        let suggested = try #require(SkillReview().selection(in: data, endings: [:]))
        #expect(suggested.suggested && suggested.summary.id == priority.id)
        #expect(suggested.rows.count == priority.resolved && suggested.rows.count == 10)
        #expect(Set(suggested.rows.map { $0.moment.position.practiceKey }).count == 10)
        let misses = try #require(SkillReview(missesOnly: true).selection(in: data, endings: [:]))
        #expect(misses.rows.count == priority.misses && priority.misses == 6)
    }

    @MainActor @Test func practiceUsesOnlyTheSelectedTypeAndGrade() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = """
        [White "Student"]
        [Black "Maple"]
        [SetUp "1"]
        [FEN "r2q2k1/5ppp/8/8/8/8/5PPP/3Q2KR w - - 0 1"]

        1.Qxd8+ Rxd8 2.h3 h6 3.h4 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            let played = game.moves[ply].uci
            let miss = ply != 4
            let best = miss ? "h2h4" : played
            let after = miss ? 700 : 1300
            let assessment = Assessment(best: best, bestLine: [best], playedLine: [played],
                verdict: "", detail: "", stable: true, grade: miss ? .miss : .sound,
                witness: SearchWitness(discovery: best, best: [best], played: [played]),
                scores: MatchedScores(earlyBest: 1300, earlyPlayed: after, best: 1300, played: after, agreed: true))
            try job.record(ReviewedMove(assessment: assessment, engine: "Fixture", checked: .now), at: ply, in: item)
        }
        library.confirmImport([item], analyze: false)
        library.checkpoint([job])
        let data = SkillReport(items: [item], analyses: [item.id: job])
        let review = SkillReview(group: .end, missesOnly: true, endgameType: .rook)
        let filtered = try #require(review.selection(in: data, endings: data.endgamesByType))
        #expect(filtered.rows.map(\.moment.ply) == [2])
        #expect(filtered.summary.resolved == 2 && filtered.summary.sound == 1)

        var opened = false
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = ReportScope(pool: MaterialPool(item), days: 0)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 760, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ReportBody(library: library, scope: scope)
            .workspaceHost(WorkspaceNavigation()).environment(library)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(\.accessibilityEnabled, true).environment(\.openPractice, { opened = true }))
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ label: String) async throws {
            func control() -> AnyObject? { host.visibleControls { $0 == label || $0.hasPrefix(label + ",") }.first }
            try await host.waitForUI { control() != nil }
            try #require(control()?.accessibilityPerformPress?() == true)
        }
        try await press("Endgame")
        try await press("Rook, 1 sound out of 2 graded")
        try await press("Misses only")
        try await press("Practice 1 move")
        try await host.waitForUI { opened }
        #expect(library.practice.active?.items == [.game(item.id, 2)])
        #expect(library.practice.attempts.isEmpty)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func playOutAWinOpensTheLabBeforeBlacksMiss() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = """
        [White "Maple"]
        [Black "Student"]
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/8/8/5PPP/6K1 w - - 0 1"]

        1.Kh1 h6 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        var job = GameAnalysis(item)
        let assessment = Assessment(best: "a8a1", bestLine: ["a8a1"], playedLine: ["h7h6"],
            verdict: "", detail: "", stable: true, grade: .miss,
            witness: SearchWitness(discovery: "a8a1", best: ["a8a1"], played: ["h7h6"]),
            scores: MatchedScores(earlyBest: 2000, earlyPlayed: 1000, best: 2000, played: 1000, agreed: true))
        try job.record(ReviewedMove(assessment: assessment, engine: "Fixture", checked: .now), at: 1, in: item)
        library.confirmImport([item], analyze: false)
        library.checkpoint([job])

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = LocalEngine(preferences: defaults)
        defer { engine.disconnect() }
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        var opened = false
        let scope = ReportScope(pool: MaterialPool(item), days: 0)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 760, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ReportBody(library: library, scope: scope)
            .workspaceHost(WorkspaceNavigation()).environment(library).defaultAppStorage(defaults)
            .environment(engine).environment(\.accessibilityEnabled, true).environment(\.openLab, { opened = true }))
        window.contentView = host
        defer { window.contentView = nil }
        let action = "Play out a win"
        try await host.waitForUI { !host.visibleControls(named: action).isEmpty }
        try #require(host.visibleControls(named: action).first?.accessibilityPerformPress?() == true)
        try await host.waitForUI { opened }
        let run = try #require(library.standaloneLab)
        #expect(run.seed.source == .personal(item.id, 1))
        #expect(run.seed.goal == .win && run.seed.side == .black && run.estimated)
        #expect(run.line.board == game.positions[1] && run.line.moves == [game.moves[0]])
        #expect(run.decisions.isEmpty && library.practice.active == nil)
    }
}
