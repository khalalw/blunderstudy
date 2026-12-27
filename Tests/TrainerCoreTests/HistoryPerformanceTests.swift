import Foundation
import Testing
@testable import TrainerCore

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
        print("Synthetic year · \(action) · practice \(bytes) bytes · save ms median \(times[10]) p95 \(times[19])")
    }
    func puzzles(_ initial: Practice, label: String) throws {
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
    try puzzles(practice, label: "puzzle without Lab, repertoire or baselines")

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

    try puzzles(practice, label: "puzzle")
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
