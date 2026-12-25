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
    let games = try (0..<3000).map { i in
        let pgn = "[Event \"Synthetic \(i)\"]\n[White \"Student\"]\n[Black \"Example\"]\n\n1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: game, side: .white, imported: now.addingTimeInterval(Double(i - 3000) * 10512))
    }
    library.confirmImport(games)
    try #require(library.games.count == 3000)
    let item = Exercise.sample(Sample.all[0].id)
    let board = try #require(Decision(item, library: [])).position
    let move = try #require(board.legalMoves.first)
    var practice = Practice(), log = ObservationLog()
    for n in 0..<5000 {
        let date = now.addingTimeInterval(Double(n - 5000) * 6307)
        practice.start(items: [item], minutes: 5)
        let session = try #require(practice.active?.observationID)
        log.select(.exercise(item), session: session, mode: .daily, position: board, family: board.practiceKey,
                   pool: nil, guided: false, retry: false, now: date)
        log.records[n].priorFamily = n > 0
        log.records[n].priorBoard = n > 0
        log.records[n].invitation = Invitation(eligible: true, rate: 0, draw: 20)
        log.mark(n, .displayed, at: date)
        let submitted = practice.submit(move, library: [], now: date)
        try #require(submitted)
        log.records[n].answer = practice.answer?.id
        log.records[n].move = move.uci
        for kind in [TrainingObservation.Event.Kind.committed, .feedback, .closed] { log.mark(n, kind, at: date) }
        practice.finish()
    }
    practice.measurements = log
    try #require(library.edit { $0 = practice })
    func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    var times = [Double]()
    for _ in 0..<21 {
        try #require(library.edit { $0.start(items: [item], minutes: 5) })
        library.displayExercise(item, rate: 0)
        let start = clock()
        let saved = library.edit { _ = $0.submit(move, library: []) }
        times.append(clock() - start)
        try #require(saved && library.practice.answer != nil)
        try #require(library.edit { $0.finish() })
    }
    let pool = MaterialPool(games[0])
    let start = clock()
    let dashboard = GameDashboard(games: games, analyses: [:], pool: pool, days: nil)
    let second = clock()
    let history = MaterialHistory(items: games, analyses: [:])
    let third = clock()
    let explorer = OpeningExplorer(games: games, analyses: [:], pool: pool, side: .white, days: nil, path: [])
    let end = clock()
    #expect(dashboard.items.count == 3000 && history.rows.isEmpty && explorer.reached == 3000)
    print("Synthetic year ms · save median \(times.sorted()[10]) p95 \(times.sorted()[19]) dashboard \(second - start) material \(third - second) openings \(end - third)")
    let reopened = Library()
    await reopened.open(file: dbFile)
    #expect(reopened.ready && reopened.games.count == 3000 && reopened.practice.attempts.count == 5021)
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
