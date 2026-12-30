import Foundation
import Testing
@testable import TrainerCore

/// Time the two saves triggered by stepping to an analyzed decision, then
/// revisit the same moves. Hold the game fixed as exposure history grows.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_HISTORY"] == "1"))
func syntheticReplayPerformance() async throws {
    let game = try InsightsTests().game("""
        1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 d6 8.c3 O-O 9.h3 Nb8 10.d4 Nbd7
        11.c4 c6 12.Nc3 Bb7 13.a3 h6 14.Be3 Re8 15.Qc2 Bf8 16.Rad1 Qc7 17.Ba2 Rac8 18.b4 Qb8 19.Qd3 exd4
        20.Bxd4 c5 21.bxc5
        """, id: 123)
    let decisions = game.playerPlies.map { Exercise.game(game.id, $0) }
    try #require(decisions.count == 21)
    // Unrelated attempts must not be rescanned when a view or reveal is saved.
    for (count, attempts) in [(0, 0), (1_000, 0), (5_000, 0), (0, 50_000)] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Replay.sqlite")
        var practice = Practice(), log = ObservationLog()
        practice.attempts = (0..<attempts).map { i in
            Attempt(id: UUID(), exercise: decisions[0], submitted: game.imported.addingTimeInterval(Double(i)),
                    uci: "e2e4", san: "e4")
        }
        practice.mixedViews = (0..<count).map { i in
            let at = game.imported.addingTimeInterval(Double(i))
            let index = i % decisions.count
            log.reveal(decisions[index], board: game.game.positions[2 * index], at: at)
            return MixedView(exercise: decisions[index], session: UUID(), at: at)
        }
        practice.measurements = log
        let store = try LocalStore(file: file)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(practice), revision: 0)
        for pass in 1...2 {
            let library = Library()
            await library.open(file: file)
            try #require(library.ready && !library.temporary && library.problem == nil)
            var times = [Double]()
            for decision in decisions {
                let start = ProcessInfo.processInfo.systemUptime
                library.sawDecision(decision)
                library.revealedSolution(decision)
                times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            }
            let saved = try #require(store.snapshot(recover: true).practice)
            try #require(saved.attempts.count == attempts)
            try #require(saved.mixedViews?.count == count + decisions.count)
            try #require(saved.measurements?.reveals.count == count + pass * decisions.count)
            times.sort()
            print("Synthetic replay · \(count) prior views and reveals · \(attempts) attempts · pass \(pass) · ms median \(times[10]) p95 \(times[19])")
        }
    }
}

/// Opt in for a local timing comparison. Never read the player's library.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_HISTORY"] == "1"))
func syntheticYearPerformance() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dbFile = file.appendingPathComponent("Year.sqlite")
    defer { try? FileManager.default.removeItem(at: file) }
    let library = Library()
    await library.open(file: dbFile)
    let now = Date()
    // Vary the opening so saved replies refer to distinct positions in the imported games.
    let lines = ["e4", "d4", "c4", "g3", "f4"].flatMap { first in
        ["e5", "d5", "c5", "e6", "d6"].flatMap { reply in
            ["Nc3", "b3", "h3", "a3"].flatMap { second in
                ["Nf6", "Nc6", "a6", "b6", "g6"].map { "1.\(first) \(reply) 2.\(second) \($0) 3.Nf3" }
            }
        }
    }
    let clocks = ["600", "600+5", "900+10"]
    let games = try (0..<3000).map { i in
        try InsightsTests().game(lines[i % lines.count], id: 10_000_000_000 + i, clock: clocks[i % clocks.count],
                                 end: now.addingTimeInterval(Double(i - 3000) * 10512))
    }
    try library.merge(games, fromSync: true, analyze: false, state: library.syncState)
    try #require(library.games.count == 3000 && library.games.allSatisfy { $0.transferEligible })
    let index = games.indexed
    let pools = games.prefix(3).map(MaterialPool.init)
    let pool = pools[0]
    let item = Exercise.sample(Sample.all[0].id)
    var practice = Practice(), log = ObservationLog()
    var seen = Set<String>()
    for n in 0..<5000 {
        let date = now.addingTimeInterval(Double(n - 5000) * 6307)
        // One new miss per ten attempts (~10 per week). Revisit when FSRS says due.
        let miss = n.isMultiple(of: 10)
        let exercise = miss ? Exercise.game(games[n / 10].id, 4) : practice.due(at: date).first ?? item
        let decision = try #require(Decision(exercise, library: index))
        let board = decision.position
        let move = try #require(miss ? board.legalMoves.first { $0 != decision.example } : decision.example)
        practice.start(items: [exercise], minutes: 5, now: date)
        let session = try #require(practice.active?.observationID)
        log.select(.exercise(exercise), session: session, mode: .daily, position: board, family: board.practiceKey,
                   pool: exercise.gameID.flatMap { index[$0] }.map(MaterialPool.init), guided: false, retry: false, now: date)
        let prior = !seen.insert(board.practiceKey).inserted
        log.records[n].priorFamily = prior
        log.records[n].priorBoard = prior
        log.records[n].invitation = Invitation(eligible: true, rate: 0, draw: 20)
        log.mark(n, .displayed, at: date)
        let submitted = practice.submit(move, library: index, now: date)
        try #require(submitted)
        let answer = try #require(practice.answer)
        if exercise.gameID != nil {
            let best = decision.example.uci
            let grade = Assessment(best: best, bestLine: [best], playedLine: [move.uci], verdict: "Synthetic",
                                   detail: "", stable: true, grade: miss ? .miss : .sound)
            practice.record(grade, for: answer.id, library: index)
        }
        log.records[n].answer = answer.id
        log.records[n].move = move.uci
        for kind in [TrainingObservation.Event.Kind.committed, .feedback, .closed] { log.mark(n, kind, at: date) }
        practice.finish()
    }
    practice.measurements = log
    try #require(practice.schedule.values.filter { $0.card != nil }.count == 500)

    func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    func timed(_ save: () -> Bool) throws -> Double {
        let start = clock()
        let saved = save()
        let elapsed = clock() - start
        try #require(saved)
        return elapsed
    }
    func report(_ action: String, _ samples: [Double]) throws {
        try #require(samples.count == 21)
        let times = samples.sorted()
        let bytes = try Connection.transaction(path: dbFile.path) { try $0.number("SELECT length(record) FROM practice") }
        print("Synthetic year · \(action) · practice \(bytes) bytes · ms median \(times[10]) p95 \(times[19])")
    }
    func puzzles(_ initial: Practice, label: String, in library: Library) throws {
        let move = try #require(Decision(item, library: [])?.position.legalMoves.first)
        try #require(library.edit { $0 = initial })
        var times = [Double]()
        for sample in 1...21 {
            try #require(library.edit { $0.start(items: [item], minutes: 5) })
            library.displayExercise(item, rate: 0)
            times.append(try timed { library.edit { _ = $0.submit(move, library: []) } })
            try #require(library.practice.answer != nil)
            if sample == 21 { try report(label, times) }
            try #require(library.edit { $0.finish() })
        }
    }
    try puzzles(practice, label: "puzzle without Lab, repertoire or baselines", in: library)

    // First qualifying feedback halfway through the year. Each pool keeps its
    // own 90-day snapshot and the transfer anchor also freezes all known IDs.
    let midpoint = now.addingTimeInterval(-182 * 86_400)
    practice.registrations = try pools.map { pool in
        let answer = try #require(practice.attempts.first { attempt in
            attempt.submitted >= midpoint && attempt.exercise.gameID.flatMap { index[$0] }.map(MaterialPool.init) == pool
        })
        let known = games.filter { $0.imported <= answer.submitted }
        let baseline = known.filter { MaterialPool($0) == pool && SkillBaseline.eligible($0, at: answer.submitted) }
        return TransferAnchor(pool: pool, feedback: answer.submitted, source: answer.exercise,
            detector: MaterialReview.version, engine: "Synthetic", baseline: Set(baseline.map(\.id)),
            known: Set(known.map(\.id)), attemptID: answer.id, coverage: 0, method: 2)
    }
    // Four unfamiliar skills, one new topic a week, captured in all three pools.
    for (week, skill) in [ExampleSkill.fork, .pin, .skewer, .mate].enumerated() {
        let date = midpoint.addingTimeInterval(Double(week) * 7 * 86_400)
        let event = ExampleFeedback(id: UUID(), exampleID: "synthetic-\(week)", board: lines[week], skill: skill,
            submitted: date, feedback: date, grade: .sound, hint: false, fromCSV: false, method: SkillBaseline.method,
            detector: MaterialReview.version, rules: ReviewedMove.rulesVersion, engine: "Synthetic",
            profile: nil, budgets: nil, exact: false)
        practice.sawExampleFeedback(event, games: games, analyses: [:])
    }
    try #require(practice.registrations?.count == 3 && practice.skillBaselines?.count == 12)
    let encoder = JSONEncoder()
    let registrations = try encoder.encode(practice.registrations).count
    let skills = try encoder.encode(practice.skillBaselines).count
    print("Synthetic year · 3 registrations \(registrations) bytes · 12 skill baselines \(skills) bytes · combined \(registrations + skills) bytes")

    // One completed rook ending a day, with a recorded decision for each player move.
    let line = try LabLine(start: Position(fen: "7k/8/8/8/8/8/8/RK6 w - - 0 1"))
    let seed = LabExercise(source: .study("Rook mate"), line: line, goal: .win, evidence: "Synthetic")
    var book = LabBook()
    var views = [LabView]()
    for day in 1...365 {
        let date = now.addingTimeInterval(Double(day - 366) * 86_400)
        var run = LabRun(seed: seed, selection: .chosen, now: date)
        for san in "Kc2 Kg8 Kd3 Kf8 Ke4 Ke8 Kd5 Kd8 Kd6 Kc8 Kc6 Kb8 Ra2 Kc8 Ra8#".split(separator: " ") {
            let move = try #require(run.line.board.parse(String(san)))
            let at = date.addingTimeInterval(Double(run.ply + 1) * 5)
            if run.canMove {
                run.decisions.append(LabDecision(ply: run.ply, submitted: at, before: .win, after: .win,
                                                 best: move.uci, reply: nil, evidence: "Synthetic"))
            }
            run.push(move, now: at)
        }
        try #require(run.result == .win)
        book.history.append(run)
        // Replay four in five endings once, including the starting board.
        if !day.isMultiple(of: 5) {
            let finished = try #require(run.finished)
            for (ply, board) in run.line.boards.enumerated() {
                views.append(LabView(at: finished.addingTimeInterval(Double(ply + 1) * 2), screen: .history,
                                     source: seed.source, run: run.id, ply: ply, family: board.labFamily,
                                     key: board.referenceKey.base64EncodedString(), practiceKey: board.practiceKey))
            }
        }
    }
    book.views = views
    practice.labRecord = book

    // About ten new replies per week, each drilled once to include its review card.
    func openings() -> [OpeningEntry] {
        OpeningCoverage(games: games, analyses: [:], practice: practice, pool: pool, side: .white, days: nil).entries
    }
    for entry in openings() where entry.example.ply == 4 {
        practice.prepare(entry.example.item.game.moves[4], for: entry)
    }
    for entry in openings() where entry.example.ply == 4 {
        let reply = try #require(entry.prepared)
        let recalled = practice.recall(reply, for: entry, now: entry.example.item.imported)
        try #require(recalled)
    }
    try #require(practice.repertoire?.count == 500)
    print("Synthetic year · \(practice.schedule.count) reminders · \(book.history.count) Lab runs · \(views.count) views · 500 replies")

    // Three passes through the seven turns with replies. Simulate the check, not the saves.
    let finished = try #require(book.history.last)
    var plays = [Double](), checks = [Double](), replies = [Double](), turns = [Double]()
    for _ in 0..<3 {
        try #require(library.edit { $0 = practice })
        try #require(library.startLab(seed, selection: .chosen))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 0)
        for ply in stride(from: 0, to: finished.ply - 1, by: 2) {
            let move = finished.line.moves[ply], reply = finished.line.moves[ply + 1]
            let submitted = Date()
            let verdict = LabDecision(ply: ply, submitted: submitted, before: .win, after: .win,
                                      best: move.uci, reply: nil, evidence: "Synthetic")
            let token = try #require(library.lab.current?.token)
            let play = try timed { library.playLab(move, token: token, now: submitted) }
            plays.append(play)
            if plays.count == 21 { try report("Lab play", plays) }
            let pending = try #require(library.lab.current?.token)
            let check = try timed { library.applyLab(.checked(verdict), token: pending) }
            checks.append(check)
            if checks.count == 21 { try report("Lab check", checks) }
            let checked = try #require(library.lab.current?.token)
            let response = try timed { library.applyLab(.reply(reply), token: checked) }
            replies.append(response)
            turns.append(play + check + response)
        }
        if turns.count == 21 {
            try report("Lab reply", replies)
            try report("Lab turn (play + check + reply)", turns)
        }
        // Close the observation before restoring the original 5,000-record log.
        let last = try #require(library.lab.current)
        try #require(library.leaveLab(last.token, end: true))
    }

    try puzzles(practice, label: "puzzle", in: library)
    var steps = [Double]()
    for step in 1...21 {
        let ply = step <= finished.ply ? step : 2 * finished.ply - step
        let board = finished.line.boards[ply]
        steps.append(try timed {
            library.sawLabBoard(board, source: seed.source, screen: .history, ply: ply, run: finished.id)
        })
    }
    try #require(library.lab.views?.count == views.count + 21)
    try report("Lab review step", steps)

    var recalls = [Double]()
    for entry in openings().filter({ $0.ready(at: now) }).prefix(21) {
        let move = try #require(entry.prepared)
        var recorded = false
        recalls.append(try timed { library.edit { recorded = $0.recall(move, for: entry, now: now) } })
        try #require(recorded)
    }
    try report("repertoire recall", recalls)

    let start = clock()
    let dashboards = pools.map { GameDashboard(games: games, analyses: [:], pool: $0, days: nil) }
    let second = clock()
    let history = MaterialHistory(items: games, analyses: [:])
    let third = clock()
    let explorers = pools.map { OpeningExplorer(games: games, analyses: [:], pool: $0, side: .white, days: nil, path: []) }
    let end = clock()
    #expect(dashboards.map { $0.items.count } == [1000, 1000, 1000] && history.rows.isEmpty)
    #expect(explorers.map(\.reached) == [1000, 1000, 1000])
    print("Synthetic year ms · dashboard \(second - start) material \(third - second) openings \(end - third)")
    let reopened = Library()
    await reopened.open(file: dbFile)
    #expect(reopened.ready && reopened.games.count == 3000 && reopened.practice.attempts.count == 5021)
    #expect(reopened.practice.lab.history.count == 365 && reopened.practice.repertoire?.count == 500)
    #expect(reopened.practice.lab.views?.count == views.count + 21 && reopened.practice.schedule.count == 500)
    #expect(reopened.practice.repertoire?.values.filter { $0.card?.reps == 2 }.count == 21)
    #expect(reopened.practice.registrations?.count == 3 && reopened.practice.skillBaselines?.count == 12)
    let compactStart = clock()
    let result = try HistoryCleanup.compact(dbFile)
    #expect(result.before.removable > 0 && result.after.removable == 0)
    #expect(result.after.journals.map(\.live) == [5021, 5021, 0])
    print("Synthetic year cleanup ms \(clock() - compactStart) · rows \(result.before.removable) · bytes \(result.before.bytes) → \(result.after.bytes)")

    let scaled = Library()
    await scaled.open(file: dbFile)
    // The recorded games were practiced at ply four. Use a different pair of
    // opening moves each time so the display path must check the full history.
    try #require(scaled.edit { $0 = practice })
    var displays = [Double]()
    for n in 0..<21 {
        let fresh = Exercise.game(games[n * 20].id, 2)
        try #require(scaled.edit { $0.start(items: [fresh], minutes: 5) })
        let before = clock()
        scaled.displayExercise(fresh, rate: 0)
        displays.append(clock() - before)
        let i = try #require(scaled.practice.currentObservation)
        try #require(scaled.practice.measurements?.records[i].priorBoard == false)
        try #require(scaled.edit { $0.finish() })
    }
    try report("unseen board including save", displays)

    // Scale the answer journal alone, leaving the same reminders and observations.
    for n in 0..<45_000 {
        let game = games[n % games.count]
        practice.attempts.append(Attempt(id: UUID(), exercise: .game(game.id, 4), submitted: now,
            uci: game.game.moves[4].uci, san: game.game.san[4]))
    }
    try #require(practice.attempts.count == 50_000)
    try puzzles(practice, label: "puzzle at 50,000 attempts", in: scaled)
}

@MainActor @Test func migratesHistoryAndAppendsOnlyEditedSlots() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("Practice.sqlite")
    _ = try LocalStore(file: file)
    let item = Exercise.sample(Sample.all[0].id)
    let decision = try #require(Decision(item, library: []))
    let move = try #require(decision.position.legalMoves.first)
    var practice = Practice()
    for _ in 0..<3 {
        practice.start(items: [item], minutes: 5)
        _ = practice.submit(move, library: [])
        practice.finish()
    }
    for n in 0..<8 { practice.scheduleReview(.game("example", n), days: 3) }
    let original = try JSONEncoder().encode(practice)
    try Connection.transaction(path: file.path) { db in
        for name in ["attempts", "observations", "thinking_history"] { try db.run("DROP TABLE \(name)") }
        try db.run("INSERT INTO practice VALUES (1,?)", data: original)
        try db.run("PRAGMA user_version=14")
    }
    let library = Library()
    await library.open(file: file)
    try #require(library.ready && library.practice.attempts == practice.attempts)
    let backup = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.hasPrefix("Before-v15-") })
    let data = try Connection.transaction(path: backup.path) { try $0.practiceData() }
    #expect(data == original)
    try #require(library.edit { $0.attempts[1].reflection = "Rechecked" })
    try #require(library.edit { $0.start(items: [item], minutes: 5) })
    library.displayExercise(item, rate: 0)
    try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
        #expect(try db.number("SELECT COUNT(*) FROM attempts") == 4)
        #expect(try db.number("SELECT COUNT(*) FROM observations") >= 2)
        #expect(try db.number("PRAGMA user_version") == LocalStore.schemaVersion)
    }
    let store = try LocalStore(file: file)
    let exported = try #require(store.read().practice)
    let decoded = try JSONDecoder().decode(Practice.self, from: exported)
    #expect(decoded.attempts == library.practice.attempts)
    #expect(decoded.measurements?.records == library.practice.measurements?.records)
    for _ in 0..<5 { #expect(try store.read().practice == exported) }
    let reopened = Library()
    await reopened.open(file: file)
    #expect(reopened.practice.attempts == library.practice.attempts)
    #expect(reopened.practice.measurements?.records == library.practice.measurements?.records)
    try Connection.transaction(path: file.path) { db in
        try db.run("UPDATE attempts SET record=X'ff' WHERE seq=(SELECT max(seq) FROM attempts)")
    }
    let broken = Library()
    await broken.open(file: file)
    try #require(broken.ready && broken.problem?.contains("attempts") == true)
    let retained = library.practice.attempts.filter { $0.id != practice.attempts[1].id }
    #expect(broken.practice.attempts == retained)
    let originalFile = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.hasPrefix("Before-recovery-") })
    #expect(try Connection.transaction(path: originalFile.path) {
        try $0.number("SELECT count(*) FROM attempts WHERE record = X'ff'") == 1
    })
    try #require(broken.edit { $0.finish() })
    let again = Library()
    await again.open(file: file)
    #expect(again.ready && again.problem == nil && again.practice.attempts == retained)
}

private func syntheticGames(now: Date) throws -> [LibraryGame] {
    var random = DailyRandom(state: 42)
    var games = [LibraryGame]()
    let clocks = ["600", "600+5", "900+10"]
    while games.count < 3000 {
        var board = Position(), moves = [String]()
        for ply in 0..<24 {
            guard let move = board.legalMoves.randomElement(using: &random) else { break }
            let prefix = ply.isMultiple(of: 2) ? "\(ply / 2 + 1)." : ""
            moves.append(prefix + board.san(move))
            board = board.playing(move)
        }
        guard moves.count == 24, !board.legalMoves.isEmpty else { continue }
        let i = games.count
        let item = try InsightsTests().game(moves.joined(separator: " "), id: 10_000_000_000 + i,
            clock: clocks[i % clocks.count], end: now.addingTimeInterval(Double(i - 3000) * 10512))
        games.append(item)
    }
    return games
}

/// Legal, completed games with synthetic verdicts. Persist and reload them so
/// the benchmark exercises the same validation and ordering as a real library.
@MainActor
private func saveAnalyzedYear(to file: URL, now: Date) async throws {
    let library = Library()
    await library.open(file: file)
    let games = try syntheticGames(now: now)
    var jobs = [GameAnalysis]()
    var distinct = Set<String>()
    for (i, item) in games.enumerated() {
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            let root = item.game.positions[ply]
            distinct.insert(root.practiceKey)
            let played = item.game.moves[ply]
            let other = root.legalMoves.first { $0 != played }
            let miss = ply > 0 && (i + ply).isMultiple(of: 5) && other != nil
            let best = (miss ? other ?? played : played).uci
            let targets = ply == 0 ? [] : root.newTargets(after: item.game.positions[ply - 1])
            let result = Assessment(best: best, bestLine: [best], playedLine: [played.uci], verdict: "Synthetic",
                detail: "", stable: true, grade: miss ? .miss : .sound,
                material: .init(targets, targets.isEmpty ? .clear : .uncertain, "Synthetic"))
            try job.record(.init(assessment: result, engine: "Synthetic", checked: now), at: ply, in: item)
            if miss, ply == 10, let reply = item.game.positions[ply + 1].legalMoves.first(where: { $0 != item.game.moves[ply + 1] }) {
                func role(_ move: String, _ runner: String) -> EpisodeLine {
                    EpisodeLine(moves: [move], earlier: [move], proof: .unique([.engine(gap: 400, runner: [runner])]))
                }
                let pair = MistakeEpisode(id: UUID(), gameID: item.id, ply: ply, prevention: role(best, played.uci),
                    punishment: role(reply.uci, item.game.moves[ply + 1].uci), effect: .missed, consequence: "Synthetic",
                    exact: false, checked: now, engine: "Synthetic", sourceDate: now)
                try job.recordEpisode(EpisodeCheck(episode: pair), at: ply, in: item)
            }
        }
        jobs.append(job)
    }
    try #require(distinct.count > 28000)
    print("Analyzed year · \(distinct.count) distinct player positions")
    try library.merge(games, fromSync: true, analyze: false, state: library.syncState)
    var practice = Practice()
    for i in 0..<5000 {
        let item = games[i % games.count], ply = i < games.count ? 6 : 8
        let move = item.game.moves[ply]
        practice.attempts.append(Attempt(id: UUID(), exercise: .game(item.id, ply), submitted: now,
            uci: move.uci, san: item.game.positions[ply].san(move)))
    }
    try #require(library.save(practice, jobs: jobs))
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_HISTORY"] == "1"))
func syntheticAnalyzedYearPerformance() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Year.sqlite")
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    try await saveAnalyzedYear(to: file, now: now)
    // Select the scan path. No position can have six or fewer pieces in 24 plies.
    try "set-synthetic".write(to: folder.appendingPathComponent("CURRENT"), atomically: true, encoding: .utf8)
    let tables = EndgameTables(directory: folder)
    let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
    var samples = [String: [Double]]()
    func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    #if os(macOS)
    var peakRSS: UInt64 = 0
    #endif
    for _ in 1...21 {
        let library = Library()
        #if os(macOS)
        // Process high-water marks also include fixture construction and reports.
        // Sample resident bytes only while opening the library.
        let memory = Task.detached {
            var peak: UInt64 = 0
            repeat {
                var info = proc_taskinfo()
                let size = Int32(MemoryLayout.size(ofValue: info))
                if proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size {
                    peak = max(peak, info.pti_resident_size)
                }
                try? await Task.sleep(for: .milliseconds(5))
            } while !Task.isCancelled
            return peak
        }
        #endif
        let start = clock()
        await library.open(file: file)
        samples["open", default: []].append(clock() - start)
        #if os(macOS)
        memory.cancel()
        let resident = await memory.value
        try #require(resident > 0)
        peakRSS = max(peakRSS, resident)
        #endif
        try #require(library.ready && !library.temporary && library.problem == nil)
        try #require(library.games.count == 3000 && library.analyses.count == 3000 && library.practice.attempts.count == 5000)
        let original = library.practice
        let session = DailySession(minutes: 10, count: 10, samples: false, seed: 42)
        try #require(library.edit { $0.daily = session })
        var picks = [Exercise]()
        for label in ["first", "next"] {
            let daily = try #require(library.practice.daily)
            let before = clock()
            let chosen = try await library.nextToday(daily, linked: [], engineAvailable: false, range: 1000...1600,
                                                       store: store, now: now)
            samples[label, default: []].append(clock() - before)
            try #require(chosen)
            picks.append(try #require(library.practice.active?.current))
            let live = try #require(library.practice.daily)
            try #require(library.advanceToday(live, seconds: 20, completed: false, now: now))
        }
        try #require(library.edit { $0 = original })
        let scan = clock()
        let scanned = await library.refreshEndings(using: tables)
        samples["scan", default: []].append(clock() - scan)
        try #require(scanned != nil)
        let groups = Dictionary(grouping: library.games, by: MaterialPool.init)
        let before = clock()
        let reports = groups.values.map { SkillReport(items: $0, analyses: library.analyses, practice: original) }
        samples["skills", default: []].append(clock() - before)
        let counts = Skill.allCases.map { skill in
            reports.flatMap(\.groups).filter { $0.id == skill }.reduce(0) { $0 + $1.resolved }
        }
        try #require(reports.count == 3 && reports.reduce(0) { $0 + $1.checked } == 36000)
        // Seed 42 on the uncached planner, in Skill.allCases order.
        #expect(picks == [.game("chesscom-live-10000001802", 18), .punish("chesscom-live-10000000000", 10)])
        #expect(counts == [29973, 5992, 0, 402, 0, 0, 0, 163])
    }
    #if os(macOS)
    print("Analyzed year · peak open RSS \(peakRSS) bytes")
    #endif
    for (label, values) in samples.sorted(by: { $0.key < $1.key }) {
        let times = values.sorted()
        print("Analyzed year · \(label) ms median \(times[10]) p95 \(times[19])")
    }
}

#if os(macOS)
import CryptoKit
import Darwin
import Synchronization

// MEASURE_REMINDERS=1 swift test -c release --disable-automatic-resolution --no-parallel --filter syntheticReminderPerformance
// Use MEASURE_REMINDERS=reveal to run only the Games solution reveal at each size.
private struct ReminderFixture {
    static let now = Date(timeIntervalSince1970: 1_790_000_000)
    let cards: [(Exercise, Practice.Reminder)]
    let fresh: Exercise
    let games: [LibraryGame]
    let jobs: [GameAnalysis]
    let history: Practice

    init() throws {
        let games = try syntheticGames(now: Self.now.addingTimeInterval(-90 * 86400))
        self.games = games
        let index = games.indexed
        var seen = Set<String>(), items = [Exercise]()
        var jobs = [GameAnalysis]()
        for game in games {
            var job = GameAnalysis(game)
            for ply in game.playerPlies where ply >= 4 {
                let board = game.game.positions[ply], played = game.game.moves[ply]
                guard let best = board.legalMoves.first(where: { $0 != played }),
                      seen.insert(board.practiceKey).inserted else { continue }
                let exercise = Exercise.game(game.id, ply)
                // Both measured answers match an undisputed saved solution.
                if items.count < 2 {
                    guard board.newTargets(after: game.game.positions[ply - 1]).isEmpty else { continue }
                    let proof = SearchWitness(discovery: best.uci, best: [best.uci], played: [played.uci])
                    let result = Assessment(best: best.uci, bestLine: [best.uci], playedLine: [played.uci],
                        verdict: "Synthetic", detail: "", stable: true, grade: .miss,
                        material: .init([], .clear, "Synthetic"), witness: proof)
                    try job.record(.init(assessment: result, engine: "Synthetic", checked: Self.now), at: ply, in: game)
                    if items.count == 1 {
                        try job.recordPuzzle(.unique([.engine(gap: 350, runner: [played.uci])]), at: ply, in: game)
                    }
                } else if job.results.isEmpty {
                    let review = GameReportTests().move(played: played.uci, best: played.uci, before: 1000, after: 1000)
                    try job.record(review, at: ply, in: game)
                }
                items.append(exercise)
            }
            jobs.append(job)
        }
        self.jobs = jobs
        try #require(items.count > 25_000)
        fresh = items.remove(at: 1)

        // Generate once. Five cards consume ten attempts. Revisit at the actual FSRS
        // due date, including occasional lapses. Keep the full journals even when
        // only a prefix of these reminders is still scheduled.
        var graded = Practice()
        var cards = [(Exercise, Practice.Reminder)]()
        for (i, item) in items.prefix(25_000).enumerated() {
            let decision = try #require(Decision(item, library: index))
            let better = try #require(decision.position.legalMoves.first { $0 != decision.example })
            let reps = [1, 2, 1, 4, 2][i % 5]
            let age = [1, 2, 3, 24, 4][i % 5]
            var date = Self.now.addingTimeInterval(-Double(age * 86400 + i * 7919 % 86400))
            for rep in 0..<reps {
                let miss = rep == 0 || (rep == 2 && i.isMultiple(of: 3))
                let move = miss ? decision.example : better
                let attempt = Attempt(id: UUID(), exercise: item, submitted: date, uci: move.uci,
                    san: decision.position.san(move))
                graded.attempts.append(attempt)
                graded.grade(attempt, result: miss ? .miss : .sound, library: index, analyses: [:])
                graded.attempts[graded.attempts.count - 1].revisit = true
                let reminder = try #require(graded.schedule[item])
                try #require(reminder.card?.reps == rep + 1)
                try #require(date <= Self.now)
                date = reminder.due
            }
            cards.append((item, try #require(graded.schedule[item])))
        }
        self.cards = cards
        var log = ObservationLog()
        var history = Practice()
        history.attempts = graded.attempts.sorted { $0.submitted < $1.submitted }
        for (n, answer) in history.attempts.enumerated() {
            let board = try #require(Decision(answer.exercise, library: index)?.position)
            let date = answer.submitted
            log.select(.exercise(answer.exercise), session: UUID(), mode: .daily, position: board,
                       family: board.practiceKey, pool: answer.exercise.gameID.flatMap { index[$0] }.map(MaterialPool.init),
                       guided: false, retry: false, now: date)
            log.records[n].priorFamily = answer.wasDueReview == true
            log.records[n].priorBoard = answer.wasDueReview == true
            log.records[n].answer = answer.id
            log.records[n].move = answer.uci
            for kind in [TrainingObservation.Event.Kind.displayed, .committed, .feedback, .closed] {
                log.mark(n, kind, at: date)
            }
        }
        history.measurements = log
        self.history = history
    }

    func practice(_ count: Int) -> Practice {
        // Initialize the explicit schedule before attaching the legacy-compatible attempts.
        var practice = Practice()
        for (item, reminder) in cards.prefix(count) { practice.updateReminder(for: item) { _ in reminder } }
        practice.attempts = history.attempts
        practice.measurements = history.measurements
        return practice
    }
}

private func milliseconds(_ clock: clockid_t = CLOCK_MONOTONIC) -> Double {
    Double(clock_gettime_nsec_np(clock)) / 1e6
}

private func liveBytes() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

private struct ReminderSample {
    var wall = 0.0, mainCPU = 0.0, transaction = 0.0, codec = 0.0, compare = 0.0, copy = 0.0
    var bytes = 0, peak = 0, retained = 0

    // Deltas in live process heap with the immutable starting snapshot held.
    // Sample between endpoints as well, so temporary encoder buffers count.
    @MainActor
    mutating func measure(_ operation: @MainActor () async -> Void) async {
        let high = Mutex(0)
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: .milliseconds(2))
        timer.setEventHandler { @Sendable in
            let bytes = liveBytes()
            high.withLock { $0 = max($0, bytes) }
        }
        timer.resume()
        let baseline = liveBytes()
        let cpu = milliseconds(CLOCK_THREAD_CPUTIME_ID), start = milliseconds()
        await operation()
        wall = milliseconds() - start
        mainCPU = milliseconds(CLOCK_THREAD_CPUTIME_ID) - cpu
        retained = liveBytes() - baseline
        timer.cancel()
        peak = max(0, retained, high.withLock { $0 } - baseline)
    }

    static func report(_ count: Int, _ name: String, _ rows: [Self]) throws {
        try #require(rows.count == 21)
        func median<T: Comparable>(_ key: KeyPath<Self, T>) -> T { rows.map { $0[keyPath: key] }.sorted()[10] }
        let p95 = rows.map(\.wall).sorted()[19]
        print("FSRS \(count) \(name) n=21 ms median=\(median(\.wall)) p95=\(p95) mainCPU=\(median(\.mainCPU)) " +
              "transaction=\(median(\.transaction)) codec=\(median(\.codec)) compare=\(median(\.compare)) copy=\(median(\.copy)) " +
              "bytes=\(median(\.bytes)) peak=\(median(\.peak)) retained=\(median(\.retained))")
    }
}

// Replay probes separately from the user action. The store transaction includes
// comparison and JSON work. These measurements overlap and must not be added.
private extension ReminderSample {
    mutating func probeWrite(_ store: LocalStore, revision: Int, before: Practice, after: Practice,
                             changed: Exercise?, attempt: Int?, answer: Bool) throws {
        let history = PracticeHistory(old: before, new: after)
        let start = milliseconds()
        try store.save(adding: [], removing: [], revision: revision, analyses: [], updating: [], sync: nil,
                       history: history.write)
        transaction = milliseconds() - start
        bytes = try Connection.transaction(path: store.file.path) { try $0.number("SELECT length(record) FROM practice") }

        // A deletion binds just the key. Unrelated writes have no reminder payload.
        if let changed, let reminder = after.schedule[changed] {
            let encoding = milliseconds()
            let data = try JSONEncoder().encode(PracticeParts.ReminderRow(exercise: changed, reminder: reminder))
            codec = milliseconds() - encoding
            try #require(!data.isEmpty)
        }

        // Repeat just the copy-on-write mutations, without grading or searching.
        let copying = milliseconds()
        var value = before
        if let changed { value.updateReminder(for: changed) { _ in after.schedule[changed] } }
        if answer {
            value.attempts.append(after.attempts[before.attempts.count])
            if let i = before.currentObservation, let record = after.measurements?.records[i] {
                value.measurements?.records[i] = record
            }
        } else if let attempt {
            value.attempts[attempt] = after.attempts[attempt]
        } else if let reveal = after.measurements?.reveals.last {
            value.measurements?.reveals.append(reveal)
        }
        copy = milliseconds() - copying
        try #require(value.schedule == after.schedule && value.attempts.count == after.attempts.count)

        // Same buffer shortcut and slot comparisons as PracticeHistory.changed.
        func differences<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
            if a.count == b.count && a.withUnsafeBufferPointer({ x in
                b.withUnsafeBufferPointer { x.baseAddress == $0.baseAddress }
            }) { return 0 }
            var count = 0
            for i in b.indices where i >= a.count || a[i] != b[i] { count += 1 }
            return count
        }
        func head(_ p: Practice) -> Practice {
            var h = p
            h.historyLengths = [p.attempts.count, p.measurements?.records.count ?? 0, 0, 0]
            h.attempts = []
            h.measurements?.records = []
            h.mixedViews = nil
            h.measurements?.reveals = []
            h.reminders = nil
            return h
        }
        let comparing = milliseconds()
        let slots = differences(before.attempts, after.attempts) +
            differences(before.measurements?.records ?? [], after.measurements?.records ?? [])
        let headChanged = head(before) != head(after)
        let old = before.schedule, new = after.schedule
        var edits = 0
        if old != new {
            for id in old.keys where new[id] == nil { edits += 1 }
            for (id, reminder) in new where old[id] != reminder { edits += 1 }
        }
        compare = milliseconds() - comparing
        try #require(headChanged == (answer || changed == nil))
        try #require(edits == (changed == nil ? 0 : 1))
        try #require(slots == (answer ? 2 : attempt == nil ? 0 : 1))
    }

    mutating func probeOpen(_ file: URL, practice: Practice, games: [String: LibraryGame]) throws {
        let start = milliseconds()
        let store = try LocalStore(file: file)
        let snapshot = try store.snapshot(recover: true)
        transaction = milliseconds() - start
        try #require(snapshot.revision > 0 && snapshot.practice?.schedule == practice.schedule)
        let data = try Connection.transaction(path: file.path) { try $0.practiceData() }
        bytes = try #require(data).count
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let encoded = try practice.schedule.map {
            try encoder.encode(PracticeParts.ReminderRow(exercise: $0.key, reminder: $0.value))
        }
        let decoding = milliseconds()
        var decoded = [Exercise: Practice.Reminder]()
        for data in encoded {
            let row = try decoder.decode(PracticeParts.ReminderRow.self, from: data)
            decoded[row.exercise] = row.reminder
        }
        codec = milliseconds() - decoding
        try #require(decoded == practice.schedule)
        // Open validates rather than diffing. Time the actual isolation pass
        // (including any copies made while checking the two journals).
        var copy = practice, skipped = [String: Int]()
        let validating = milliseconds()
        copy.isolateInvalid(in: games, skipped: &skipped)
        compare = milliseconds() - validating
        try #require(skipped.isEmpty)
    }
}

@MainActor @Test(.enabled(if: ["1", "reveal"].contains(ProcessInfo.processInfo.environment["MEASURE_REMINDERS"] ?? "")))
func syntheticReminderPerformance() async throws {
    let revealOnly = ProcessInfo.processInfo.environment["MEASURE_REMINDERS"] == "reveal"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Reminders.sqlite")
    let replay = folder.appendingPathComponent("Replay.sqlite")
    let fixture = try ReminderFixture()
    let now = ReminderFixture.now
    let library = Library()
    await library.open(file: file)
    try library.merge(fixture.games, fromSync: true, analyze: false, state: library.syncState)
    try #require(library.save(fixture.practice(1), jobs: fixture.jobs))
    let due = fixture.cards[0].0, fresh = fixture.fresh
    let games = library.gamesByID, jobs = library.analyses
    let removal = try #require(fixture.history.attempts.lastIndex { $0.exercise == due })

    // One card is a lower-cost control for writes. Keep openings free of
    // inactive journal rows from the repeated answers.
    for count in [500, 1000, 2000, 5000, 10000, 25000] where !revealOnly {
        let initial = fixture.practice(count)
        try #require(library.save(initial))
        var rows = [ReminderSample]()
        for pass in 0...21 {
            try Task.checkCancellation()
            let reopened = Library()
            var row = ReminderSample()
            await row.measure { await reopened.open(file: file) }
            try #require(reopened.ready && !reopened.temporary && reopened.problem == nil)
            try #require(reopened.games.count == 3000 && reopened.analyses.count == 3000)
            try #require(reopened.practice.attempts.count == 50_000 && reopened.practice.measurements?.records.count == 50_000)
            try #require(reopened.practice.schedule == initial.schedule && initial.schedule.count == count)
            try row.probeOpen(file, practice: reopened.practice, games: reopened.gamesByID)
            if pass > 0 { rows.append(row) }
        }
        try ReminderSample.report(count, "open", rows)
    }

    for count in [1, 500, 1000, 2000, 5000, 10000, 25000] {
        let initial = fixture.practice(count)
        try #require(initial.dueDate(due) ?? .distantFuture <= now && initial.dueDate(fresh) == nil)

        func run(_ name: String, answering item: Exercise? = nil, changed: Exercise? = nil,
                 attempt: Int? = nil, operation: @MainActor () -> Void) async throws {
            try #require(library.save(initial))
            if let item {
                if item == fresh {
                    let deck = PersonalPuzzles(games: library.games, analyses: jobs, practice: initial, now: now)
                    try #require(deck.items == [fresh])
                    try #require(library.edit { $0.startPuzzles(deck, count: 1) })
                } else {
                    try #require(library.edit { $0.start(items: [item], minutes: 5, now: now) })
                }
                library.displayExercise(item, now: now, rate: 0, draw: 42)
                try #require(library.practice.currentObservation != nil && !library.practice.awaitingFirstDisplay)
            }
            let before = library.practice
            var rows = [ReminderSample]()
            for pass in 0...21 {
                try Task.checkCancellation()
                if pass > 0 { try #require(library.save(before)) }
                let revision = library.changeNumber
                // No connection stays open across saves. Clone only this synthetic
                // pre-edit file so the second transaction sees the same revision.
                try FileManager.default.copyItem(at: file, to: replay)
                defer { try? FileManager.default.removeItem(at: replay) }
                let store = try LocalStore(file: replay)
                var row = ReminderSample()
                await row.measure { operation() }
                try #require(library.changeNumber == revision + 1 && library.problem == nil)
                let after = library.practice
                if let item {
                    try #require(after.answer?.exercise == item && after.answer?.score == .sound)
                    try #require((after.answer?.wasDueReview == true) == (item == due))
                    try #require((after.answer?.puzzleSet != nil) == (item == fresh))
                }
                try row.probeWrite(store, revision: revision, before: before, after: after,
                                   changed: changed, attempt: attempt, answer: item != nil)
                if pass > 0 { rows.append(row) }
            }
            try ReminderSample.report(count, name, rows)
        }

        // Games reveals the solution outside a practice session. All historical
        // observations are closed, so this changes disclosure history and order only.
        try await run("reveal") { library.revealedSolution(due) }
        let log = try #require(library.practice.measurements)
        try #require(log.reveals.map(\.exercise) == [due] && log.reveals.first?.order == log.order)
        let saved = try #require(try LocalStore(file: file).snapshot(recover: true).practice)
        try #require(saved.measurements?.reveals == log.reveals && saved.measurements?.order == log.order)
        try #require(saved.schedule == initial.schedule && saved.attempts.count == initial.attempts.count)
        if revealOnly { continue }

        for item in [due, fresh] {
            let decision = try #require(Decision(item, library: games))
            let best = try #require(decision.savedReview(in: jobs)?.best)
            let move = try #require(decision.position.parse(best))
            try await run(item == due ? "review" : "new", answering: item, changed: item == due ? item : nil) {
                library.edit { _ = $0.submit(move, library: games, analyses: jobs, now: now) }
            }
        }
        try await run("add", changed: fresh) { library.edit { $0.scheduleReview(fresh, days: 3, now: now) } }
        try await run("remove", changed: due, attempt: removal) { library.edit { $0.scheduleReview(due, days: nil, now: now) } }
        try await run("unrelated") {
            library.edit { $0.daily = DailySession(minutes: 10, count: 10, samples: false, seed: 42) }
        }
    }
}

// MEASURE_STARTUP=matrix swift test -c release --disable-automatic-resolution --no-parallel --filter syntheticStartupPerformance
// Other selections: all, axes, probes, or comma-separated fixture names (including legacy).
// STARTUP_EXPORT can name a new directory for the separate fresh-process app probe.
// Scripts/validation/startup_stages.py adds nested stage timers in a disposable copy.
// STARTUP_LATENCY_ONLY=1 omits the periodic heap and main-queue samplers. Use
// this control in an ordinary Release build to check the cost of instrumentation.
private func diskBytes() -> UInt64 {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    precondition(result == 0)
    return info.ri_diskio_bytesread
}

private func startupLog(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

@MainActor
private func startupSample(_ spec: StartupFixture, file: URL) async throws -> [String: Double] {
    let library = Library()
    #if STARTUP_PROBE
    _ = StartupProbe.take()
    #endif
    var values = [String: Double]()
    if ProcessInfo.processInfo.environment["STARTUP_LATENCY_ONLY"] == "1" {
        let reads = diskBytes(), cpu = milliseconds(CLOCK_PROCESS_CPUTIME_ID)
        let main = milliseconds(CLOCK_THREAD_CPUTIME_ID), start = milliseconds()
        await library.open(file: file)
        let elapsed = milliseconds() - start, thread = milliseconds(CLOCK_THREAD_CPUTIME_ID) - main
        values = ["wall": elapsed, "main": thread, "background": milliseconds(CLOCK_PROCESS_CPUTIME_ID) - cpu - thread,
                  "disk": Double(diskBytes() - reads)]
    } else {
        values = await sampledOpen(library, file: file)
    }
    #if STARTUP_PROBE
    values.merge(StartupProbe.take()) { _, measured in measured }
    #endif
    try #require(library.ready && !library.temporary && library.problem == nil)
    try #require(library.games.count == spec.games && library.analyses.count == spec.analyses)
    try #require(library.practice.attempts.count == spec.attempts)
    try #require((library.practice.measurements?.records.count ?? 0) == spec.observations)
    try #require(library.practice.schedule.count == spec.reminders)
    return values
}

@MainActor
private func sampledOpen(_ library: Library, file: URL) async -> [String: Double] {
    // Approximate blocking via the longest gap in a 5 ms main queue heartbeat.
    // The final interval includes publication even if the next tick hasn't run.
    let gaps = Mutex((last: milliseconds(), longest: 0.0))
    @Sendable func beat() {
        let now = milliseconds()
        gaps.withLock {
            $0.longest = max($0.longest, now - $0.last)
            $0.last = now
        }
    }
    let pulse = DispatchSource.makeTimerSource(queue: .main)
    pulse.schedule(deadline: .now(), repeating: .milliseconds(5))
    pulse.setEventHandler(handler: beat)
    pulse.resume()
    var row = ReminderSample()
    let reads = diskBytes(), cpu = milliseconds(CLOCK_PROCESS_CPUTIME_ID)
    await row.measure { await library.open(file: file) }
    let total = milliseconds(CLOCK_PROCESS_CPUTIME_ID) - cpu
    beat()
    pulse.cancel()
    let gap = gaps.withLock { $0.longest }
    return ["wall": row.wall, "main": row.mainCPU, "background": total - row.mainCPU,
            "gap": gap, "peak": Double(row.peak), "retained": Double(row.retained),
            "disk": Double(diskBytes() - reads)]
}

@MainActor
private func startupOpen(_ spec: StartupFixture, file: URL) async throws {
    let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    let free = try Connection.transaction(path: file.path) { try $0.number("PRAGMA freelist_count") }
    startupLog("fixture \(spec.label) bytes=\(bytes) freePages=\(free)")
    var samples = [[String: Double]]()
    for pass in 0...21 {
        try Task.checkCancellation()
        let row = try await startupSample(spec, file: file)
        guard pass > 0 else { continue }
        samples.append(row)
        let json = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        startupLog("open \(spec.label) \(pass) " + String(decoding: json, as: UTF8.self))
    }
    for key in samples[0].keys.sorted() {
        let values = samples.compactMap { $0[key] }.sorted()
        try #require(values.count == 21)
        startupLog("startup \(spec.label) \(key) n=21 median=\(values[10]) p95=\(values[19]) max=\(values[20])")
    }
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_STARTUP"] != nil))
func syntheticStartupPerformance() async throws {
    #if DEBUG
    throw StorageError("Use swift test -c release for startup benchmarks.")
    #else
    let env = ProcessInfo.processInfo.environment
    let requested = env["MEASURE_STARTUP"] ?? ""
    let selected: [StartupFixture]
    switch requested {
    case "matrix": selected = StartupFixture.matrix
    case "all": selected = StartupFixture.matrix + [.legacy] + StartupFixture.axes
    case "axes": selected = StartupFixture.axes
    case "probes": selected = [.legacy] + (StartupFixture.matrix + StartupFixture.axes).filter {
        ["medium", "superseded"].contains($0.label)
    }
    default:
        let names = requested.split(separator: ",").map(String.init)
        selected = (StartupFixture.matrix + [.legacy] + StartupFixture.axes).filter { names.contains($0.label) }
        try #require(!names.isEmpty && names.count == selected.count)
    }
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    let export = env["STARTUP_EXPORT"].map { URL(fileURLWithPath: $0) }
    // Let the launch probe catch a stale, swapped or overwritten export before starting the app.
    func copyFixture(_ file: URL, to export: URL) throws {
        let destination = export.appendingPathComponent(file.lastPathComponent)
        try files.copyItem(at: file, to: destination)
        let bytes = try Data(contentsOf: destination, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try digest.write(to: destination.appendingPathExtension("sha256"), atomically: true, encoding: .utf8)
    }
    if let export {
        try files.createDirectory(at: export, withIntermediateDirectories: false)
        // Reuse exactly the same exposure and first answer for both builds.
        let file = folder.appendingPathComponent("starter.sqlite")
        let store = ReferencePuzzleStore(file: file, includeStarters: true)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let visit = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1000...1600))
        try #require(try await store.playExample(visit, at: 0, move: nil) == .missed)
        try copyFixture(file, to: export)
    }
    for spec in selected {
        try Task.checkCancellation()
        let file = folder.appendingPathComponent(spec.label + ".sqlite")
        if spec.label == "legacy" {
            let fixture = try ReminderFixture()
            let library = Library()
            await library.open(file: file)
            try library.merge(fixture.games, fromSync: true, analyze: false, state: library.syncState)
            try #require(library.save(fixture.practice(spec.reminders), jobs: fixture.jobs))
        } else {
            try spec.write(file)
        }
        if let export { try copyFixture(file, to: export) }
        if requested == "probes" {
            try StartupDecoding.run(file: file, label: spec.label)
        } else {
            try await startupOpen(spec, file: file)
        }
    }
    #endif
}
#endif
