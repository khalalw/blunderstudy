import Foundation
import Testing
@testable import TrainerCore

extension GameAnalysis {
    // Three distinct comparison positions per opening keep the three-game minimum testable.
    mutating func recordSoundMiddlegame(in item: LibraryGame) throws {
        for ply in [20, 22, 24] {
            try #require(item.game.phases.at(ply) == .middle)
            let move = item.game.moves[ply].uci
            let review = GameReportTests().move(played: move, best: move, before: 1100, after: 1100)
            try record(review, at: ply, in: item)
        }
    }
}

struct InsightsTests {
    private let time = Date(timeIntervalSince1970: 1_795_000_000)

    // 10.Ra2 leaves three white pieces on the back rank before the comparison positions.
    static let intoMiddlegame = " d6 3.a3 Nf6 4.b3 Nc6 5.Bb2 Bd7 6.c3 Qc8 7.Qc2 Rb8 8.a4 Nd8 9.Na3 Ng8 10.Ra2 Ra8" +
        " 11.g3 Nf6 12.Bg2 Bc6 13.O-O"

    static func middlegameMove(missed: Bool = false) -> ReviewedMove {
        GameReportTests().move(played: "g2g3", best: missed ? "g2g4" : "g2g3", before: 1100, after: missed ? 500 : 1100)
    }

    func game(_ moves: String, id: Int, side: BoardPerspective = .white, clock: String = "600+5",
                      result: String = "1-0", end: Date? = nil) throws -> LibraryGame {
        let link = "https://www.chess.com/game/live/\(id)"
        let text = """
        [Link "\(link)"]
        [White "Student"]
        [Black "Opponent"]
        [TimeControl "\(clock)"]

        \(moves) \(result)
        """
        var game = try #require(PGN.parse(Data(text.utf8)).games.first)
        if let end {
            let epoch = Int(end.timeIntervalSince1970)
            let archive = ChessArchiveRecord(url: link, uuid: nil, white: .init(username: "Student", result: "win"),
                black: .init(username: "Opponent", result: "resigned"), rules: "chess", time_control: clock, rated: true,
                time_class: "rapid", end_time: epoch, start_time: epoch - 600, fen: nil, status: nil, game_status: nil)
            game.archive = archive
            game.sync = SyncLink(archive: archive, raw: game.raw, received: end, hasFile: false)
        }
        return LibraryGame(game: game, side: side, imported: end ?? time)
    }

    @Test func repertoireMergesPositionsAndSchedulesRecallIndependently() throws {
        let a = try game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 1)
        let b = try game("1.d4 Nf6 2.Nf3 d5 3.Bf4", id: 2)
        let c = try game("1.d4 Nf6 2.Nf3 d5 3.c4", id: 3, clock: "600")
        var practice = Practice()
        let now = a.imported
        func coverage(_ date: Date) -> OpeningCoverage {
            OpeningCoverage(games: [a,b,b,c], analyses: [:], practice: practice,
                            pool: MaterialPool(a), side: .white, days: nil, now: date)
        }
        let first = try #require(coverage(now).entries.first)
        #expect(first.games.count == 2 && first.path.count == 4)
        let prepared = try #require(first.position.parse("c4"))
        let other = try #require(first.position.parse("Bf4"))
        practice.prepare(prepared, for: first)
        let card = try #require(coverage(now).due(at: now).first)
        let missed = practice.recall(other, for: card, now: now)
        #expect(missed)
        let tooSoon = practice.recall(prepared, for: card, now: now)
        #expect(!tooSoon)
        #expect(practice.reviewList.isEmpty && practice.attempts.isEmpty)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let tomorrow = now.addingTimeInterval(86400)
        #expect(coverage(now).due(at: tomorrow.addingTimeInterval(-1)).isEmpty)
        let again = try #require(coverage(tomorrow).due(at: tomorrow).first)
        let recalled = practice.recall(prepared, for: again, now: tomorrow)
        #expect(recalled)
        #expect(coverage(tomorrow).due(at: tomorrow).isEmpty)
        practice.prepare(other, for: again)
        let stale = practice.recall(prepared, for: again, now: tomorrow)
        #expect(!stale)
        #expect(coverage(tomorrow).due(at: tomorrow).first?.prepared == other)
        practice.pruneRepertoire(in: [b])
        #expect(practice.repertoire?.count == 1)
        practice.pruneRepertoire(in: [c])
        #expect(practice.repertoire?.isEmpty == true)
    }

    @MainActor @Test func blackOpeningSurvivesReopenAndIsRemovedWithGame() async throws {
        let item = try game("1.e4 c5 2.Nf3 Nc6", id: 5, side: .black)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = Library()
        let file = url.appendingPathComponent("Library.sqlite")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        await library.open(file: file)
        library.confirmImport([item], analyze: false)
        let data = OpeningCoverage(games: library.games, analyses: [:], practice: library.practice,
                                   pool: MaterialPool(item), side: .black, days: nil, now: item.imported)
        let entry = try #require(data.entries.first)
        #expect(entry.position.turn == .black && entry.example.ply == 1)
        let choice = try #require(entry.position.parse("e5"))
        #expect(library.edit { $0.prepare(choice, for: entry) })
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.practice.repertoire?[entry.id]?.move == choice.uci)
        reopened.remove(item)
        #expect(reopened.practice.repertoire?.isEmpty == true)
    }

    @Test func transpositionsRetainOriginalPlyAndRespectPool() throws {
        let a = try game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 1)
        let b = try game("1.d4 Nf6 2.Nf3 d5 3.c4", id: 2, result: "0-1")
        let c = try game("1.d4 d5 2.Nf3 Nf6 3.Bf4", id: 3, result: "1/2-1/2")
        let other = try game("1.d4 d5 2.Nf3 Nf6 3.Bf4", id: 4, clock: "600")
        let black = try game("1.d4 d5 2.Nf3 Nf6 3.Bf4", id: 5, side: .black)
        let node = OpeningExplorer(games: [a,b,c,b,other,black], analyses: [:], pool: MaterialPool(a),
                                   side: .white, days: nil, path: Array(a.game.moves.prefix(4)))
        #expect(node.notation == ["Nf3","d5","d4","Nf6"])
        #expect(node.reached == 3)
        #expect(node.branches.map(\.san) == ["c4","Bf4"])
        let first = try #require(node.branches.first)
        #expect(first.wins == 1 && first.losses == 1 && first.games.contains { $0.id == .game(b.id, 4) })
        #expect(node.branches.last?.draws == 1)
        let otherSide = OpeningExplorer(games: [black], analyses: [:], pool: MaterialPool(black),
                                        side: .black, days: nil, path: [])
        #expect(otherSide.branches.first?.games.first?.ours == false)
    }

    @Test func repeatsAndUndatedGames() throws {
        let a = try game("1.Nf3 Nf6 2.Ng1 Ng8 3.e4", id: 6)
        func line(_ n: Int, days: Int? = nil) -> OpeningExplorer {
            OpeningExplorer(games: [a,a], analyses: [:], pool: MaterialPool(a), side: .white,
                            days: days, path: Array(a.game.moves.prefix(n)))
        }
        #expect(line(0).reached == 1 && line(0).branches.first?.san == "Nf3")
        #expect(line(4).branches.first?.san == "e4")
        #expect(line(5).ended == 1)
        #expect(line(0, days: 90).reached == 0)
    }

    @Test func legalPatternsAndBlockedLines() throws {
        func choices(_ position: String, _ skill: Skill) throws -> [String] {
            TacticalProbe(try Position(fen: position), ply: 20).options[skill]?.map(\.uci) ?? []
        }
        #expect(try choices("3k3r/8/8/4N3/8/8/8/4K3 w - - 0 1", .fork).contains("e5f7"))
        #expect(try choices("4k3/4q3/8/8/8/8/8/R6K w - - 0 1", .pin).contains("a1e1"))
        // The pawn blocks the king pin but is relatively pinned to the queen.
        #expect(try choices("4k3/4q3/4p3/8/8/8/8/R6K w - - 0 1", .pin).contains("a1e1"))
        #expect(try !choices("4k3/4p3/4p3/8/8/8/8/R6K w - - 0 1", .pin).contains("a1e1"))
        #expect(try choices("4q3/4k3/8/8/8/8/8/R6K w - - 0 1", .skewer).contains("a1e1"))
        #expect(try choices("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", .mate).contains("g6g7"))
        #expect(try choices("4k3/8/8/8/4n3/8/8/3K3R b - - 0 1", .fork).contains("e4f2"))
        #expect(TacticalProbe(Position(), ply: 0).options.keys.count == 1)
    }

    @Test func matingEvidenceMustEndInLegalMate() throws {
        let board = try Position(fen: "7k/8/5K2/6Q1/8/8/8/8 w - - 0 1")
        #expect(board.isMatingLine(["f6f7", "h8h7", "g5g7"]))
        #expect(!board.isMatingLine(["f6f7"]))
        #expect(!board.isMatingLine(["f6f7", "h8h7", "g5g1"]))
        #expect(!board.isMatingLine(["f6f7", "h8g7", "g5g7"]))
    }

    @Test func recommendationAndRadarNeedEvidence() throws {
        var items = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for white in ["e4","d4"] {
            for black in ["a5","a6","h6","e6","b6"] {
                let item = try game("1.\(white) \(black) 2.Nf3" + Self.intoMiddlegame, id: items.count)
                let best = "b1c3"
                let grade: Assessment.Grade = items.count < 3 ? .miss : .sound
                let result = Assessment(best: best, bestLine: [best], playedLine: ["g1f3"], verdict: "Fixture",
                    detail: "", stable: true, grade: grade, material: .init([], .clear, "Fixture"),
                    witness: .init(discovery: best, best: [best], played: ["g1f3"]))
                var job = GameAnalysis(item)
                try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: time), at: 2, in: item)
                jobs[item.id] = job
                items.append(item)
            }
        }
        let openingOnly = SkillReport(items: items, analyses: jobs)
        #expect(openingOnly.emptyMessage == "Nothing stands out from your usual mistakes.")
        #expect(openingOnly.groups[0].rate == 0.7 && openingOnly.recommendation == nil)
        #expect(openingOnly.recurring.isEmpty && openingOnly.patterns.allSatisfy { !$0.recurring })
        for item in items {
            try jobs[item.id]?.record(Self.middlegameMove(), at: 20, in: item)
        }
        // Three misses in ten versus none in ten is still too little evidence.
        let small = SkillReport(items: items, analyses: jobs)
        #expect(small.recurring.isEmpty && small.recommendation == nil)
        for item in items {
            try jobs[item.id]?.recordSoundMiddlegame(in: item)
        }
        let few = SkillReport(items: Array(items.prefix(9)), analyses: jobs)
        #expect(few.recommendation == nil && few.groups[0].rate == nil)
        let data = SkillReport(items: items + items, analyses: jobs)
        #expect(data.recommendation?.id == .opening && data.groups[0].rate == 0.7)
        let selected = Practice().queue(personal: true, library: items, minutes: 10, now: items[0].imported, analyses: jobs)
        #expect(selected.filter { items.prefix(3).map(\.id).contains($0.gameID ?? "") }.count >= 2)
    }

    @Test func prospectiveRegistrationAndNovelty() throws {
        let old = try game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 1, end: time.addingTimeInterval(-300000))
        let repeatGame = try game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 2, end: time.addingTimeInterval(700))
        let later = try game("1.e3 e5 2.Qh5 Nf6 3.Nc3", id: 3, end: time.addingTimeInterval(1500))
        let overlap = try game("1.a4 a5", id: 4, end: time.addingTimeInterval(10))
        let backfill = try game("1.h4 d6", id: 5, end: time.addingTimeInterval(-800))
        let other = try game("1.d4 d5", id: 6, clock: "600", end: time.addingTimeInterval(1900))
        let items = [old, repeatGame, later, overlap, backfill, other]
        let fixture = MaterialTests()
        var jobs = [String: GameAnalysis]()
        for item in items.prefix(3) {
            var job = GameAnalysis(item)
            let probe = MaterialProbe(position: item.game.positions[4], previous: item.game.positions[3])
            let trial = fixture.search(fixture.neglected, loss: true)
            var result = trial.assessment
            let decision = try #require(Decision(.game(item.id, 4), library: [item]))
            result.material = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
            try job.record(.init(assessment: result, engine: "Fixture", checked: time), at: 4, in: item)
            jobs[item.id] = job
        }
        var practice = Practice()
        practice.start(items: [.game(old.id, 4)], minutes: 10)
        practice.submit(old.game.moves[4], library: items, now: time)
        let id = try #require(practice.answer?.id)
        practice.sawFeedback(id, games: [old], analyses: jobs, now: time)
        #expect(!practice.hasBaseline(MaterialPool(old)))
        var assessment = fixture.search(fixture.neglected, loss: true).assessment
        assessment.grade = .miss
        practice.record(assessment, for: id, library: items)
        practice.sawFeedback(id, games: [old], analyses: jobs, now: time)
        practice.sawFeedback(id, games: items, analyses: jobs, now: time.addingTimeInterval(3000))
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        func report() -> TransferReport {
            TransferReport(games: items, analyses: jobs, practice: practice, pool: MaterialPool(old), now: time.addingTimeInterval(4000))
        }
        let data = report()
        #expect(data.feedback == time && data.before.resolved == 1 && data.before.items.count == 1)
        #expect(data.later.resolved == 1 && data.later.repeats.count == 1 && data.later.items.count == 2)
        #expect(data.excludedGames == 2 && data.trained == 1 && !data.later.enough)
        let cut = time.addingTimeInterval(1500)
        let earlier = PeriodReport(games: items, analyses: jobs, practice: practice, pool: MaterialPool(old),
            window: DateInterval(start: time, end: cut), now: time.addingTimeInterval(4000))
        #expect(earlier.transfer.later.rows.isEmpty && earlier.transfer.later.repeats.count == 1)
        #expect(earlier.later.first?.repeats == 1 && earlier.later.first?.choices.isEmpty == true)
        let after = PeriodReport(games: items, analyses: jobs, practice: practice, pool: MaterialPool(old),
            window: DateInterval(start: cut, duration: 1000), now: time.addingTimeInterval(4000))
        #expect(after.transfer.later.rows.map(\.item.id) == [later.id])
        #expect(after.games.map(\.id) == [later.id])
        let defense = try #require(after.later.first)
        #expect(defense.id == .material && defense.original?.id == id && defense.source.id == .game(old.id, 4))
        #expect(defense.choices.map(\.id) == [.game(later.id, 4)] && defense.graded == 1)
        jobs[old.id]?.toggleDispute(4)
        #expect(report().invalidated)
        let suspended = PeriodReport(games: items, analyses: jobs, practice: practice, pool: MaterialPool(old),
            window: DateInterval(start: time.addingTimeInterval(-310000), end: cut), now: time.addingTimeInterval(4000))
        #expect(suspended.skills.disputed == 1 && suspended.transfer.invalidated)
        #expect(suspended.later.isEmpty)
        practice.removeGame(old.id)
        #expect(!practice.hasBaseline(MaterialPool(old)))
    }

    @Test func calendarWindowsUseLocalBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        calendar.firstWeekday = 2
        let date = try #require(calendar.date(from: .init(year: 2026, month: 3, day: 8, hour: 12)))
        let week = ReportPeriod.week.interval(containing: date, calendar: calendar)
        #expect(week.duration == 167 * 3600)
        #expect(calendar.component(.weekday, from: week.start) == 2)
        let month = ReportPeriod.month.interval(containing: date, calendar: calendar)
        #expect(calendar.component(.day, from: month.start) == 1)
        #expect(calendar.component(.month, from: month.end) == 4)
        #expect(ReportPeriod.month.interval(containing: month.end, calendar: calendar).start == month.end)
    }

    @Test func retentionRequiresPriorDueCardAndExcludesEarlyGames() throws {
        let item = try game("1.e4 c5 2.Nf3", id: 42)
        let key = Exercise.game(item.id, 2)
        let start = item.imported
        var practice = Practice()
        func answer(_ grade: Assessment.Grade, offset: Double) throws {
            practice.finish()
            practice.start(items: [key], minutes: 10)
            practice.submit(item.game.moves[2], library: [item], now: start.addingTimeInterval(offset))
            let id = try #require(practice.answer?.id)
            let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["g1f3"],
                                    verdict: "", detail: "", stable: true, grade: grade)
            practice.record(result, for: id, library: [item])
        }
        try answer(.miss, offset: 0)
        try answer(.sound, offset: 86400 - 1)
        try answer(.sound, offset: 86400)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let window = DateInterval(start: start, duration: 86401)
        let data = PeriodReport(games: [item], analyses: [:], practice: practice, pool: MaterialPool(item),
                                window: window, now: window.end)
        #expect(data.games.isEmpty && data.undated == 1)
        #expect(data.retention.count == 1 && data.retention.first?.score == .sound)
        let other = try game("1.e4 c5 2.Nf3", id: 43, clock: "600")
        let different = PeriodReport(games: [item,other], analyses: [:], practice: practice, pool: MaterialPool(other),
                                    window: window, now: window.end)
        #expect(different.retention.isEmpty)
    }

    @Test func recurringGroupsNeedIndependentMissesInThePeriod() throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for white in ["e4","d4"] {
            for black in ["a5","a6","h6","e6","b6"] {
                let item = try game("1.\(white) \(black) 2.Nf3" + Self.intoMiddlegame, id: games.count,
                                    end: time.addingTimeInterval(Double(games.count)))
                let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["g1f3"],
                    verdict: "", detail: "", stable: true, grade: games.count < 3 ? .miss : .sound)
                var job = GameAnalysis(item)
                try job.record(.init(assessment: result, engine: "Fixture", checked: time), at: 2, in: item)
                try job.recordSoundMiddlegame(in: item)
                jobs[item.id] = job
                games.append(item)
            }
        }
        func data(_ duration: Double) -> PeriodReport {
            PeriodReport(games: games + games, analyses: jobs, practice: Practice(), pool: MaterialPool(games[0]),
                         window: DateInterval(start: time, duration: duration), now: time.addingTimeInterval(100))
        }
        #expect(data(9).skills.recurring.isEmpty)
        #expect(data(10).skills.recurring.first?.misses == 3)
        let corrected = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["g1f3"],
                                   verdict: "", detail: "", stable: true, grade: .sound)
        try jobs[games[0].id]?.record(.init(assessment: corrected, engine: "Fixture", checked: time), at: 2, in: games[0])
        #expect(data(10).skills.recurring.isEmpty)
    }

    @Test func chronologicalPatternsUseDistinctBoardsAndRespectCorrections() throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        let context = DecisionContext.skill(.opening)
        var practice = Practice()
        func add(_ moves: String, missed: Bool, clock: String = "600+5") throws {
            let item = try game(moves + Self.intoMiddlegame, id: games.count, clock: clock,
                                end: time.addingTimeInterval(Double(games.count)))
            let best = missed ? "b1c3" : "g1f3"
            let source = GameReportTests().move(played: "g1f3", best: best, before: 1100, after: missed ? 500 : 1100)
            var job = GameAnalysis(item)
            try job.record(source, at: 2, in: item)
            try job.record(Self.middlegameMove(missed: missed), at: 20, in: item)
            jobs[item.id] = job
            games.append(item)
        }
        for white in ["e4","d4"] {
            for black in ["a5","a6","h6","e6","b6","g6","c5"] {
                try add("1.\(white) \(black) 2.Nf3", missed: [0,1,2,12].contains(games.count))
            }
        }
        try add("1.e4 a5 2.Nf3", missed: true)
        func current() throws -> DecisionPattern {
            let data = SkillReport(items: games.reversed(), analyses: jobs, practice: practice)
            return try #require(data.patterns.first(where: { $0.id == context }))
        }
        // The same four misses in both phases satisfy the minimums but neither is above average.
        let tied = try current()
        #expect(tied.misses == 4 && tied.resolved == 14 && tied.laterMisses == 1)
        #expect(!tied.recurring && !tied.eligibleForFocus)
        #expect(SkillReport(items: games, analyses: jobs).recurring.isEmpty)
        for item in games {
            try jobs[item.id]?.recordSoundMiddlegame(in: item)
        }
        let initial = try current()
        #expect(initial.examples.allSatisfy { $0.context == context })
        #expect(initial.repeats == 1 && initial.misses == 4 && initial.resolved == 14)
        #expect(initial.earlier == 12 && initial.earlierMisses == 3)
        #expect(initial.later == 2 && initial.laterMisses == 1 && initial.eligibleForFocus)
        #expect(initial.recurring && initial.examples.filter { $0.grade == .sound }.count == 10)
        let key = Exercise.game(games[12].id, 2)
        let due = games.last!.imported
        let available = initial.reviewItems(practice: practice, games: games, analyses: jobs, now: due)
        #expect(available.count == 5 && Set(available.compactMap(\.gameID)).count == 5)
        #expect(available.contains(key))
        let line = try LabLine(start: games[12].game.positions[2])
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .draw, evidence: "Fixture")
        var paused = practice
        paused.editLab { $0.start(seed, selection: .chosen, relatedTo: nil, settings: .init(), now: due) }
        let reserved = initial.reviewItems(practice: paused, games: games, analyses: jobs, now: due)
        #expect(reserved.count == 5 && !reserved.contains(key))
        practice.scheduleReview(key, days: 4, now: due)
        #expect(!initial.reviewItems(practice: practice, games: games, analyses: jobs, now: due).contains(key))
        practice.toggleFinding(context, at: key)
        let excluded = try current()
        #expect(excluded.disputed == 1 && excluded.resolved == 13 && !excluded.eligibleForFocus)
        #expect(excluded.recurring && excluded.laterMisses == 0)
        #expect(!practice.contested(.material, at: key))
        practice.toggleFinding(context, at: key)
        #expect(try current().eligibleForFocus)
        try add("1.f4 e5 2.Nf3", missed: true, clock: "180")
        #expect(SkillReport(items: games, analyses: jobs).patterns.isEmpty)
    }

    @Test func gameAccountIsOptionalVersionedAndIndependent() throws {
        let item = try game("1.e4 a5 2.Nf3", id: 1)
        let key = Exercise.game(item.id, 2)
        var p = Practice()
        p.explain(key, reason: nil, note: "   ")
        p.explain(.punish(item.id, 2), reason: .deliberate, note: "")
        #expect(p.gameAccounts == nil)
        p.explain(key, reason: .missed, note: "", now: time)
        p.explain(key, reason: .calculation, note: " I saw the check. ")
        p.explain(key, reason: .calculation, note: "I saw the check.")
        p.toggleFinding(.skill(.opening), at: key)
        p.explain(key, reason: nil, note: "")
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        let history = p.accounts(for: key)
        #expect(history.count == 3 && history.first?.date == time && history.last?.reason == nil)
        #expect(history[1].note == "I saw the check.")
        #expect(p.attempts.isEmpty && p.reviewList.isEmpty && p.contested(.skill(.opening), at: key))
        p.removeGame(item.id)
        #expect(p.accounts(for: key).isEmpty && !p.contested(.skill(.opening), at: key))
    }

    @Test func sparseCountsNeverImplyImprovement() throws {
        func period(_ held: Int, _ n: Int) throws -> TransferPeriod {
            var period = TransferPeriod()
            for i in 0..<n {
                let item = try game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: i)
                let review = MaterialReview([39], i < held ? .protected : .exposed, "Fixture")
                period.rows.append(MaterialRow(item: item, ply: 4, review: review, disputed: false))
            }
            return period
        }
        let before = try period(12, 20), after = try period(6, 8)
        #expect(before.saves == 12 && before.resolved == 20 && !before.enough)
        #expect(after.saves == 6 && after.resolved == 8 && !after.enough)
    }
}
