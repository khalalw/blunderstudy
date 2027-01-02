import Foundation
import Testing
@testable import TrainerCore

struct PracticePartsTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Practice.sqlite") }
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    private func game() throws -> LibraryGame {
        try InsightsTests().game("1.e4 e5 2.Nf3 Nc6 3.Bb5", id: 123, end: date.addingTimeInterval(-3600))
    }

    private func openings(_ game: LibraryGame, _ practice: Practice) -> [OpeningEntry] {
        OpeningCoverage(games: [game], analyses: [:], practice: practice, pool: MaterialPool(game),
                        side: .white, days: nil, now: date).entries
    }

    private func populated(_ game: LibraryGame, personal: Bool = false) throws -> Practice {
        var value = Practice()
        let pool = MaterialPool(game)
        let source: LabSource = personal ? .personal(game.id, 4) : .study("Rook")
        let line = try LabLine(start: Position(fen: "7k/8/8/8/8/8/8/RK6 w - - 0 1"))
        let move = try #require(line.board.parse("Kc2"))
        let search = try #require(SearchLine("info depth 15 score cp 600 wdl 1000 0 0 pv b1c2 h8g8"))
        let estimate = LabEstimate(budgets: [100, 200], best: [search, search], played: [search, search], identity: "Synthetic")
        let seed = LabExercise(source: source, line: line, goal: .win, evidence: "Synthetic", estimate: estimate,
                               savedByPlayer: true, studyID: UUID(), referenceLichessID: "Example1")
        var run = LabRun(seed: seed, selection: .chosen, now: date, settings: .init(mode: .coach))
        run.hints = [LabHint(ply: 0, at: date, square: move.from)]
        run.previousReplies = [line.key: ["g8h8", "h8g8"]]
        run.relatedTo = seed.key
        run.seconds = 7
        let options = LabChoices(before: .win, results: [move: .win], principal: move)
        let comparison = LabComparison(options, board: line.board, played: move)
        run.decisions = [LabDecision(ply: 0, submitted: date, before: .win, after: .win, best: move.uci,
                                     reply: "h8g8", evidence: "Synthetic", estimate: estimate, comparison: comparison)]
        run.push(move, now: date)
        run.stop = .checkpoint
        run.checks = [LabCheck(id: UUID(), ply: 0, submitted: date)]
        run.lessonAt = date
        run.endedOnMiss = false
        run.feedback = date
        run.finished = date
        run.result = .win
        var current = LabRun(seed: seed, selection: .fresh, now: date)
        current.pending = move.uci
        current.submitted = date
        let view = LabView(at: date, screen: .history, source: source, run: run.id, ply: 0,
                           family: line.board.labFamily, key: line.key, practiceKey: line.board.practiceKey)
        let baseline = LabBaseline(run: run.id, at: date, pool: pool, goal: .win, technique: "Rook",
            grader: "Synthetic", version: 2, games: [game.id], known: [game.id], analyzed: [game.id])
        var metadata = LabMetadata(title: "Rook")
        metadata.notes = "\u{feff}Original notes"
        metadata.source = "Manual"
        metadata.book = true
        metadata.author = "Fixture"
        metadata.location = "Page 2"
        metadata.collection = "Endings"
        metadata.concepts = "Rook"
        metadata.tags = "Technique"
        metadata.phase = .endgame
        metadata.objective = .convert
        let entry = LabEntry(seed: seed, original: Data([0xef, 0xbb, 0xbf, 0x41]), reserved: true, added: date, metadata: metadata)
        let scan = LabScan(cursor: 3, checked: 2, rejected: 1, complete: true)
        let catalog = LabCatalog(entries: [entry], scans: ["ref": scan], deferred: [source: date])
        var book = LabBook(current: current, history: [run], catalog: catalog, views: [view], baselines: [baseline])
        book.schedule(seed, success: false, at: date, in: current)
        book.cards[seed.key]?.path = LabPath(stage: .defense, available: date)
        try #require(book.valid && book.cards.count == 1)
        value.labRecord = book
        let context = TrainingContext(presentation: .digital, input: .screen, checkAlerts: true, decisionSeconds: 3)
        for entry in openings(game, value) {
            value.prepare(game.game.moves[entry.example.ply], for: entry)
        }
        for entry in openings(game, value) {
            let reply = try #require(entry.prepared)
            let recalled = value.recall(reply, for: entry, now: date, context: context)
            try #require(recalled)
        }
        try #require(value.repertoire?.count == 2)
        let item = Exercise.game(game.id, 4)
        value.start(items: [item], minutes: 5)
        let submitted = value.submit(game.game.moves[4], library: [game], now: date)
        try #require(submitted)
        let answer = try #require(value.answer)
        value.finish()
        value.scheduleReview(item, days: 3, now: date)
        value.sawDecision(item, session: nil, now: date)
        value.measurements = ObservationLog()
        value.measurements?.reveal(item, board: game.game.positions[4], at: date)
        value.measurements?.reveal(item, board: game.game.positions[4], at: date.addingTimeInterval(60))
        value.registrations = [TransferAnchor(pool: pool, feedback: date, source: item, detector: MaterialReview.version,
            engine: "Synthetic", baseline: [game.id], known: [game.id], attemptID: answer.id, coverage: 1, method: 2)]
        value.skillBaselines = [SkillBaseline(pool: pool, skills: [.skill(.fork), .skill(.pin)], source: .unfamiliar(UUID()),
            feedback: date, policy: 1, detector: MaterialReview.version, rules: ReviewedMove.rulesVersion,
            engine: "Synthetic", profile: nil, budgets: nil, games: [game.id], analyzed: [game.id])]
        return value
    }

    // Recreate the prior on-disk shape, including the old journals where applicable.
    private func legacy(_ value: Practice, game: LibraryGame, version: Int) throws -> Data {
        _ = try LocalStore(file: file)
        return try Connection.transaction(path: file.path) { db in
            var head = value
            if version >= 27 {
                // Both versions kept reminders inline. Only v28 split the replay rows.
                var parts = value
                parts.reminders = nil
                if version == 27 {
                    parts.mixedViews = nil
                    parts.measurements = nil
                } else {
                    head.mixedViews = nil
                    head.measurements?.reveals = []
                }
                try PracticeParts.write(from: Practice(), to: parts, initial: true, in: db)
                try db.run("DROP TABLE reminders")
                if version == 27 {
                    for table in PracticeParts.reviewTables { try db.run("DROP TABLE \(table)") }
                }
                head.labRecord = nil
                head.repertoire = nil
                head.registrations = nil
                head.skillBaselines = nil
            } else {
                for table in PracticeParts.tables { try db.run("DROP TABLE \(table)") }
            }
            if version < 23 { try db.run("DROP TABLE studies") }
            let encoder = JSONEncoder()
            try db.run("INSERT INTO games VALUES (?,?)", key: game.id, data: encoder.encode(game.record))
            if version < 15 {
                for table in PracticeHistory.Table.allCases { try db.run("DROP TABLE \(table.rawValue)") }
            } else {
                for (slot, attempt) in value.attempts.enumerated() {
                    try db.run("INSERT INTO attempts(slot,record) VALUES (\(slot),?)", data: encoder.encode(attempt))
                }
                head.attempts = []
                head.historyLengths = [value.attempts.count, 0, 0]
                if version >= 23 { head.historyLengths?.append(0) }
            }
            let saved = try encoder.encode(head)
            try db.run("INSERT INTO practice VALUES (1,?)", data: saved)
            try db.run("PRAGMA user_version = \(version)")
            return saved
        }
    }

    @Test(arguments: [14, 15, 22, 23, 24, 25, 26, 27, 28])
    func migratesAllPartsIncludingDuplicateIDs(_ version: Int) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        var expected = try populated(game)
        // Preserve an intended draw claim, which cannot coexist with a pending move.
        var line = try LabLine(start: Position(fen: "7k/8/8/8/8/8/8/RK6 b - - 0 1"))
        for san in ["Kg8", "Kc2", "Kh8", "Kb1", "Kg8", "Kc2", "Kh8"] {
            line.append(try #require(line.board.parse(san)))
        }
        let seed = LabExercise(source: .study("Claim"), line: line, goal: .win, evidence: "Synthetic")
        var claim = LabRun(seed: seed, selection: .chosen, now: date)
        claim.claimMove = try #require(line.intendedClaims.first?.uci)
        claim.result = .draw
        claim.finished = date
        expected.labRecord?.history.append(claim)
        var duplicate = try #require(expected.lab.history.first)
        duplicate.seconds += 5
        expected.labRecord?.history.append(duplicate)
        var baseline = try #require(expected.lab.baselines?.first)
        baseline.analyzed = []
        expected.labRecord?.baselines?.append(baseline)
        let bytes = try legacy(expected, game: game, version: version)
        let store = try LocalStore(file: file)
        #expect(try store.snapshot().practice == expected)
        let exported = try #require(store.read().practice)
        #expect(try JSONDecoder().decode(Practice.self, from: exported) == expected)
        #expect(try LocalStore(file: file).read().practice == exported)
        let copy = try LocalStore(file: folder.appendingPathComponent("Copy.sqlite"))
        try copy.save(adding: [game.record], practice: exported, revision: 0)
        #expect(try copy.snapshot().practice == expected)
        try Connection.transaction(path: file.path) { db in
            let head = try JSONDecoder().decode(Practice.self, from: #require(try db.practiceData()))
            #expect(!PracticeParts.inline(head) && head.historyLengths == [1, 0, 0, 0])
            #expect(head.mixedViews == nil && head.measurements?.reveals.isEmpty == true)
            #expect(head.reminders == nil)
            #expect(try db.number("SELECT count(*) FROM reminders") == expected.schedule.count)
            #expect(try db.number("SELECT count(*) FROM mixed_views") == 1)
            #expect(try db.number("SELECT count(*) FROM reveals") == 2)
            #expect(try db.number("SELECT count(*) FROM attempts") == 1)
            #expect(try db.number("PRAGMA user_version") == LocalStore.schemaVersion)
            try db.run("INSERT INTO attempts(slot,record) VALUES (9,X'ff')")
        }
        _ = try HistoryCleanup.compact(file)
        #expect(try store.read().practice == exported)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v\(version + 1)-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { (db: Connection) throws -> Void in
            #expect(try db.practiceData() == bytes)
            #expect(try db.number("PRAGMA user_version") == version)
        }
    }

    @Test(arguments: [26, 27, 28])
    func migrationFailureRollsBackTablesHeadAndRevision(_ version: Int) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        let saved = try legacy(populated(game), game: game, version: version)
        try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TRIGGER fail BEFORE INSERT ON practice BEGIN SELECT RAISE(ABORT,'stop'); END")
        }
        let bytes = try Data(contentsOf: file)
        #expect(throws: StorageError.self) { try LocalStore(file: file) }
        #expect(try Data(contentsOf: file) == bytes)
        try Connection.transaction(path: file.path) { db in
            #expect(try db.number("PRAGMA user_version") == version)
            #expect(try db.number("SELECT revision FROM changes") == 0)
            #expect(try db.practiceData() == saved)
            var added = ["reminders"]
            if version < 28 { added += PracticeParts.reviewTables }
            if version < 27 { added = PracticeParts.tables }
            for table in added {
                #expect(try db.number("SELECT count(*) FROM sqlite_schema WHERE name='\(table)'") == 0)
            }
            try db.run("DROP TRIGGER fail")
        }
        #expect(try LocalStore(file: file).snapshot().practice?.lab.history.count == 1)
    }

    @Test(arguments: [false, true])
    func migrationDistinguishesLegacyFromClearedSchedule(_ cleared: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        var value = try populated(game)
        try #require(value.attempts.last?.revisit == true)
        value.reminders = cleared ? [:] : nil
        _ = try legacy(value, game: game, version: 28)
        let store = try LocalStore(file: file)
        let restored = try #require(store.snapshot().practice)
        #expect(restored == value)
        #expect(restored.schedule.isEmpty == cleared)
        let bytes = try #require(store.read().practice)
        #expect(try JSONDecoder().decode(Practice.self, from: bytes) == value)
    }

    @Test func migrationKeepsCardsOverridesAndReplaySequences() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        var value = try populated(game)
        let item = Exercise.game(game.id, 2)
        let move = game.game.moves[2]
        let answer = Attempt(id: UUID(), exercise: item, submitted: date, uci: move.uci, san: game.game.san[2])
        value.attempts.append(answer)
        value.grade(answer, result: .miss, library: [game], analyses: [:])
        value.scheduleReview(item, days: 14, now: date)
        try #require(value.schedule[item]?.card?.reps == 1)
        value.scheduleReview(.punish(game.id, 2), days: 3, now: date)
        value.scheduleReview(.sample(Sample.all[0].id), days: 4, now: date)
        _ = try legacy(value, game: game, version: 28)
        try Connection.transaction(path: file.path) { db in
            for table in PracticeParts.reviewTables { try db.run("UPDATE \(table) SET seq = seq + 10") }
        }
        let store = try LocalStore(file: file)
        #expect(try store.snapshot().practice == value)
        let bytes = try #require(store.read().practice)
        #expect(try JSONDecoder().decode(Practice.self, from: bytes) == value)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("SELECT count(*) FROM reminders") == 4)
            #expect(try db.number("SELECT count(*) FROM mixed_views WHERE seq = 11") == 1)
            #expect(try db.number("SELECT count(*) FROM reveals WHERE seq IN (11,12)") == 2)
        }
    }

    @MainActor @Test(arguments: ["DELETE FROM reveals", "UPDATE mixed_views SET record=X'ff'",
                                 "CREATE TABLE reminders (id TEXT PRIMARY KEY, record BLOB NOT NULL)"], [false, true])
    func inconsistentTablesBlockReminderMigration(damage: String, legacySchedule: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        var practice = try populated(game)
        if legacySchedule { practice.reminders = nil }
        _ = try legacy(practice, game: game, version: 28)
        try Connection.transaction(path: file.path) { try $0.run(damage) }
        let bytes = try Data(contentsOf: file)
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.temporary && library.problem != nil)
        #expect(library.games.map(\.id) == [game.id])
        let notice = library.problem
        library.remove(game)
        #expect(library.games.isEmpty && library.problem == notice)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
    }

    @MainActor @Test func v29KeepsPausedPlayerChecksAndSplitReminders() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let practice = try populated(game)
        var job = GameAnalysis(game)
        job.set(.paused)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(practice), revision: 0, analyses: [job])
        let original = try Connection.transaction(path: file.path) { db in
            try db.run("PRAGMA user_version = 29")
            return try db.practiceData()
        }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem == nil)
        #expect(library.practice == practice)
        let paused = try #require(library.analyses[game.id])
        #expect(paused.state == .paused && paused.pendingAnalysis(in: game) == game.playerPlies)
        #expect(throws: StorageError.self) { try store.checkpoint([job], revision: 1) }
        _ = try LocalStore(file: file)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == LocalStore.schemaVersion)
            #expect(try db.number("SELECT revision FROM changes") == 2)
            #expect(try db.practiceData() == original)
        }
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v30-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == 29)
            #expect(try LocalStore.snapshot(db, recover: false).practice == practice)
        }
    }

    @MainActor @Test(arguments: [29, LocalStore.schemaVersion])
    func mismatchedReminderKeyProtectsTheOriginal(_ version: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(populated(game)), revision: 0)
        try Connection.transaction(path: file.path) { db in
            try db.run("UPDATE reminders SET id = ?", key: PracticeParts.ReminderRow.key(.game(game.id, 2)))
            try db.run("PRAGMA user_version = \(version)")
        }
        let bytes = try Data(contentsOf: file)
        #expect(throws: StorageError.self) { try store.read() }
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.temporary && library.problem != nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @MainActor @Test(arguments: [27, 28], ["DELETE FROM practice", "DELETE FROM practice_parts",
                                          "UPDATE practice_parts SET record=X'ff'", "DELETE FROM lab_runs"])
    func damagedSplitCannotLoseExistingPartsDuringUpgrade(version: Int, damage: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        _ = try legacy(populated(game), game: game, version: version)
        try Connection.transaction(path: file.path) { try $0.run(damage) }
        let bytes = try Data(contentsOf: file)
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.temporary && library.problem != nil)
        #expect(library.games.map(\.id) == [game.id])
        library.remove(game)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
    }

    @MainActor @Test(arguments: PracticeParts.tables + ["practice"], [false, true])
    func missingOrDamagedPartsProtectTheOriginal(_ table: String, _ missing: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(populated(game)), revision: 0)
        try Connection.transaction(path: file.path) { db in
            try db.run(missing ? "DELETE FROM \(table)" : "UPDATE \(table) SET record=X'ff'")
        }
        let bytes = try Data(contentsOf: file)
        #expect(throws: StorageError.self) { try store.read() }
        #expect(throws: StorageError.self) { try HistoryCleanup.compact(file) }
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.temporary && library.problem != nil)
        #expect(try Data(contentsOf: file) == bytes)
    }
}

extension PracticePartsTests {
    @Test func everyStoredPartSurvivesAnIndependentEdit() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        var value = try populated(game)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(value), revision: 0)
        var revision = 1
        func change(_ edit: (inout Practice) throws -> Void) throws {
            let old = value
            try edit(&value)
            try #require(old != value)
            let history = PracticeHistory(old: old, new: value)
            try store.save(adding: [], removing: [], revision: revision, analyses: [], updating: [], sync: nil, history: history.write)
            revision += 1
            let reopened = try LocalStore(file: file).snapshot()
            try #require(reopened.practice == value && reopened.revision == revision)
        }
        let item = Exercise.game(game.id, 4)
        let key = try #require(value.repertoire?.keys.first)
        let card = try #require(value.lab.cards.keys.first)
        let source = try #require(value.lab.history.first?.seed.source)
        let study = try Study.importing("[Event \"Synthetic\"]\n\n1.e4 *", metadata: .init(title: "Line"))
        try change { $0.active = PracticeSet(items: [item], minutes: 5) }
        try change { $0.active?.elapsed = 7 }
        try change { $0.finish() }
        try change { $0.daily = DailySession(minutes: 10, count: 6, samples: false, seed: 1) }
        try change { $0.dailyCosts = [.ending: [15]] }
        try change { $0.measurements = ObservationLog() }
        let board = game.game.positions[4]
        try change {
            $0.measurements?.select(.exercise(item), session: UUID(), mode: .daily, position: board,
                family: board.practiceKey, pool: MaterialPool(game), guided: false, retry: false, now: date)
        }
        try change { $0.measurements?.records[0].priorBoard = true }
        try change { $0.measurements?.reveal(item, board: board, at: date) }
        try change { $0.gameAccounts = [item: [GameAccount(reason: .missed, note: "Idea", date: date)]] }
        try change { $0.patternEdits = [item: [PatternEdit(context: .material, disputed: true, date: date)]] }
        try change { $0.comparisons = [EpisodeView(source: item, episodeID: UUID(), date: date)] }
        try change { $0.pairDisputes = [item: date] }
        try change { $0.reservations = [item: date] }
        try change { $0.puzzleAlternatives = [item] }
        let fixture = ThinkingTests()
        let timed = try fixture.timed()
        var thinking = Practice()
        thinking.startThinking(mode: .recognition, clock: .original, games: [timed], analyses: [:], now: fixture.fixture.now)
        let set = try #require(thinking.active?.thinking)
        let exercise = Exercise.game(timed.id, 4)
        let decision = try #require(Decision(exercise, library: [timed]))
        var draft = set.draft
        draft.decide(.think)
        try #require(draft.enter("e5", for: decision, mode: set.mode) == true)
        thinking.saveThinking(draft, for: exercise, set: set.id, games: [timed], commit: true)
        try change { $0.thinkingHistory = thinking.thoughts }
        try change { $0.mixedViews?[0].recognized = true }
        try change { $0.mixedViews = [] }
        try change { $0.mixedViews = nil }
        try change { $0.mixedViews = [MixedView(exercise: item, session: nil, at: date)] }
        try change { $0.mixedDisputes = [item: date] }
        try change { $0.labRecord?.current?.seconds += 10 }
        try change { $0.labRecord?.history[0].seconds += 3 }
        let view = try #require(value.lab.views?.first)
        try change { $0.labRecord?.views?.append(view) }
        try change { $0.labRecord?.catalog?.entries[0].metadata?.notes = "Edited" }
        try change { $0.labRecord?.catalog?.scans["ref"]?.checked += 1 }
        try change { $0.labRecord?.catalog?.deferred?[source] = date.addingTimeInterval(123) }
        try change { $0.labRecord?.cards[card]?.path = nil }
        try change { $0.labRecord?.baselines?[0].analyzed = [] }
        try change { $0.registrations?[0].known = [] }
        try change { $0.skillBaselines?[0].analyzed = nil }
        try change { $0.repertoire?[key]?.latestRecall = nil }
        try change { $0.preparationResults = [key.key: .init(submitted: date, move: "e2e4", grade: .sound, reference: false)] }
        try change { $0.notebook = [study] }
        try change { $0.notebook?[0].note = "Plan" }
        let prompt = StudyDecision(key: Position().practiceKey, prefix: [], answers: ["e2e4"], paths: [["e2e4"]])
        try change { $0.studyCards = [StudyCard(studyID: study.id, decision: prompt, due: date)] }
        try change { $0.attempts[0].reflection = "Rechecked" }
        try change { $0.updateReminder(for: item) { _ in Practice.Reminder(due: date, manual: true) } }
        try change { $0.labRecord = LabBook() }
        try change { $0.labRecord = nil }
        try change { $0.repertoire = [:] }
        try change { $0.repertoire = nil }
    }

    @MainActor @Test func writesOnlyChangedRowsAndRejectsStaleWriters() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        var value = try populated(game)
        value.labRecord?.current = nil
        try store.save(adding: [game.record], practice: JSONEncoder().encode(value), revision: 0)
        let library = Library(), stale = Library()
        await library.open(file: file)
        await stale.open(file: file)
        let run = try #require(library.lab.history.first)
        try #require(library.startLab(run.seed, selection: .chosen))
        library.displayLab(try #require(library.lab.current), rate: 0)
        let watched = PracticeParts.tables + ["practice", "studies", "attempts", "observations", "thinking_history"]
        try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TABLE writes (name TEXT)")
            for table in watched {
                for event in ["INSERT", "UPDATE", "DELETE"] {
                    try db.run("CREATE TRIGGER log_\(event)_\(table) AFTER \(event) ON \(table) BEGIN INSERT INTO writes VALUES ('\(table)'); END")
                }
            }
        }
        func check(_ expected: [String]) throws {
            try Connection.transaction(path: file.path) { db in
                for table in watched {
                    let count = try db.number("SELECT count(*) FROM writes WHERE name='\(table)'")
                    #expect(count == expected.filter { $0 == table }.count, "\(table)")
                }
                try db.run("DELETE FROM writes")
            }
        }
        let move = try #require(run.line.moves.first)
        let token = try #require(library.lab.current?.token)
        try #require(library.playLab(move, token: token, now: date))
        try check(["lab_current", "observations", "practice"])
        let verdict = LabDecision(ply: 0, submitted: date, before: .win, after: .win, best: move.uci,
                                  reply: nil, evidence: EndgameTables.catalog)
        let pending = try #require(library.lab.current?.token)
        try #require(library.applyLab(.checked(verdict), token: pending))
        try check(["lab_current", "observations"])
        let checked = try #require(library.lab.current)
        let reply = try #require(checked.line.board.parse("Kg8"))
        try #require(library.applyLab(.reply(reply), token: checked.token))
        try check(["lab_current"])
        try #require(library.sawLabBoard(run.line.board, source: run.seed.source, screen: .history, ply: 1, run: run.id))
        try check(["lab_views", "practice_parts"])
        let entry = try #require(openings(game, library.practice).first)
        let prepared = try #require(entry.prepared)
        var recalled = false
        let due = try #require(entry.due)
        try #require(library.edit { recalled = $0.recall(prepared, for: entry, now: due) })
        try #require(recalled)
        try check(["repertoire"])
        let decision = Exercise.game(game.id, 0)
        library.sawDecision(decision)
        try check(["mixed_views", "practice_parts"])
        library.sawDecision(decision)
        try check([])
        for _ in 0..<2 {
            library.revealedSolution(decision)
            try check(["reveals", "practice_parts", "practice"])
        }
        try #require(library.edit { $0.scheduleReview(decision, days: 3, now: date) })
        try check(["reminders", "practice_parts"])
        try #require(library.edit { $0.scheduleReview(decision, days: 7, now: date) })
        try check(["reminders"])
        try #require(library.edit { $0.scheduleReview(decision, days: nil, now: date) })
        try check(["reminders", "practice_parts"])
        try #require(library.edit { $0.mixedViews?[0].recognized = true })
        try check(["mixed_views"])
        let copy = try JSONDecoder().decode(Practice.self, from: #require(try store.read().practice))
        #expect(copy == library.practice)
        try #require(library.edit { $0 = copy })
        try check([])
        #expect(!stale.edit { $0.labRecord = nil })
        try check([])
        #expect(try store.snapshot().practice == library.practice)
    }

    @MainActor @Test func failedEditRollsBackEarlierPartWrites() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let old = try populated(game)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(old), revision: 0)
        let library = Library()
        await library.open(file: file)
        try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TRIGGER fail BEFORE DELETE ON repertoire BEGIN SELECT RAISE(ABORT,'test'); END")
        }
        #expect(!library.edit { $0.labRecord = nil; $0.repertoire = nil })
        let saved = try store.snapshot()
        #expect(saved.revision == 1 && saved.practice == old && library.practice == old)
    }

    @MainActor @Test func failedHeadWriteRollsBackReminderAttemptAndReveal() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let old = try populated(game)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(old), revision: 0)
        let library = Library()
        await library.open(file: file)
        try #require(library.practice == old && !library.temporary)
        try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TRIGGER fail BEFORE INSERT ON practice BEGIN SELECT RAISE(ABORT,'test'); END")
        }
        let item = Exercise.game(game.id, 4)
        #expect(!library.edit {
            $0.scheduleReview(item, days: nil, now: date)
            $0.measurements?.reveal(item, board: game.game.positions[4], at: date)
        })
        let saved = try store.snapshot()
        #expect(saved.revision == 1 && saved.practice == old && library.practice == old)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("SELECT count(*) FROM attempts") == 1)
            #expect(try db.number("SELECT count(*) FROM reminders") == 1)
            #expect(try db.number("SELECT count(*) FROM reveals") == 2)
        }
    }

    @MainActor @Test func deletingGameCleansEveryPart() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let before = try populated(game, personal: true)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(before), revision: 0)
        let library = Library()
        await library.open(file: file)
        try #require(library.problem == nil && !library.temporary)
        let deletion = library.deletion(of: game)
        #expect(deletion.attempts == 1 && deletion.reviews == 2 && deletion.preparations == 2)
        #expect(deletion.endgameRuns == 1 && deletion.endings == 1 && deletion.endsLab)
        #expect(!deletion.endsSet && !deletion.replansToday)
        #expect(library.practice == before && library.games.count == 1)
        library.remove(deletion)
        let after = try #require(store.snapshot().practice)
        #expect(after == library.practice && library.games.isEmpty)
        #expect(after.lab.catalog?.deferred?.isEmpty == true && after.lab.scan("ref").checked == 2)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            for table in PracticeParts.tables where table != "practice_parts" {
                #expect(try db.number("SELECT count(*) FROM \(table)") == 0)
            }
            #expect(try db.number("SELECT count(*) FROM practice_parts") == 1)
        }
    }
}

extension PracticePartsTests {
    @MainActor @Test func deletingMiddleRowsKeepsSurvivorSequences() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        var value = try populated(game, personal: true)
        let unrelated = try populated(game).lab
        let view = try #require(unrelated.views?.first)
        let middle = try #require(value.lab.views?.first)
        let run = try #require(unrelated.history.first)
        value.labRecord?.views = [view, middle, view]
        let history = [run] + value.lab.history + [run]
        value.labRecord?.history = history
        let other = try ThinkingTests().timed()
        value.mixedViews = nil
        value.measurements = ObservationLog()
        for source in [other, game, other] {
            let item = Exercise.game(source.id, 4)
            value.sawDecision(item, session: UUID(), now: date)
            value.measurements?.reveal(item, board: source.game.positions[4], at: date)
        }
        try store.save(adding: [game.record, other.record], practice: JSONEncoder().encode(value), revision: 0)
        let library = Library()
        await library.open(file: file)
        library.remove(game)
        let restored = try #require(store.snapshot().practice)
        #expect(restored.lab.views == [view, view] && restored.lab.history == [run, run])
        #expect(restored.mixedViews == value.mixedViews?.filter { $0.exercise.gameID == other.id })
        #expect(restored.measurements?.reveals.map(\.order) == [1, 3])
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            for table in ["lab_runs", "lab_views"] + PracticeParts.reviewTables {
                #expect(try db.number("SELECT count(*) FROM \(table) WHERE seq IN (1,3)") == 2)
            }
        }
    }

    @MainActor @Test func isolationAllowsFirstPracticeSave() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        try store.save(adding: [game.record, good.record], removing: [], revision: 0,
                       analyses: [], updating: [], sync: nil) { _ in }
        try Connection.transaction(path: file.path) { db in
            try db.run("UPDATE games SET record=X'ff' WHERE id=?", key: game.id)
        }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem != nil)
        #expect(try store.snapshot().practice == nil)
        try #require(library.edit { $0.labRecord = LabBook() })
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.problem == nil && reopened.practice.labRecord == LabBook())
    }

    @MainActor @Test func isolationBacksUpAllPartsBeforeRemovingDamagedGame() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        var before = try populated(game, personal: true)
        let item = Exercise.game(good.id, 4)
        before.scheduleReview(item, days: 7, now: date)
        before.sawDecision(item, session: nil, now: date)
        before.measurements?.reveal(item, board: good.game.positions[4], at: date)
        try store.save(adding: [game.record, good.record], practice: JSONEncoder().encode(before), revision: 0)
        try Connection.transaction(path: file.path) { db in
            try db.run("UPDATE games SET record=X'ff' WHERE id=?", key: game.id)
        }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem != nil)
        let saved = try #require(store.snapshot().practice)
        #expect(saved.schedule.count == 1 && saved.schedule[item] == before.schedule[item])
        #expect(saved.mixedViews?.map(\.exercise) == [item])
        #expect(saved.measurements?.reveals.map(\.exercise) == [item])
        #expect(saved.lab.history.isEmpty && saved.lab.current == nil)
        #expect(saved.repertoire == before.repertoire)
        #expect(saved.registrations?.isEmpty == true && saved.skillBaselines?.isEmpty == true)
        let backup = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("Before-recovery-") })
        #expect(try LocalStore(file: backup).snapshot().practice == before)
    }
}

extension PracticePartsTests {
    @MainActor @Test(arguments: [26, 27, 28, LocalStore.schemaVersion], ["run", "card", "key", "entry", "reply"])
    func recoverableRowsKeepOtherPracticeEditable(version: Int, damage: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        var expected = try populated(game)
        let card = try #require(expected.lab.cards.values.first)
        let invalid = LabExercise(source: .study("Invalid"), line: card.exercise.line, goal: .loss, evidence: "Synthetic")
        let opening = try #require(openings(game, expected).first)
        if damage == "reply" { expected.repertoire?[opening.id] = Preparation(move: "a1a8") }
        var original = expected
        switch damage {
        case "run":
            original.labRecord?.history.append(LabRun(seed: invalid, selection: .chosen, now: date))
        case "card":
            original.labRecord?.cards[invalid.key] = LabCard(exercise: invalid, card: card.card)
        case "key":
            original.labRecord?.cards["wrong"] = card
        case "entry":
            original.labRecord?.catalog?.add(invalid)
        default: break
        }
        if version < LocalStore.schemaVersion {
            _ = try legacy(original, game: game, version: version)
        } else {
            try LocalStore(file: file).save(adding: [game.record], practice: JSONEncoder().encode(original), revision: 0)
        }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary)
        #expect(library.practice == expected)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-recovery-") }
        if damage == "reply" {
            #expect(library.problem == nil && backups.isEmpty)
            let entries = openings(game, library.practice)
            #expect(entries.first?.prepared == nil && entries.last?.prepared != nil)
        } else {
            #expect(library.problem != nil && backups.count == 1)
            let backup = try LocalStore(file: #require(backups.first))
            #expect(try backup.snapshot(recover: true).practice == original)
        }
        try #require(library.edit { $0.labRecord?.current?.seconds += 1 })
        expected.labRecord?.current?.seconds += 1
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.ready && !reopened.temporary && reopened.problem == nil)
        #expect(reopened.practice == expected)
    }

    @MainActor @Test(arguments: [5, 6])
    func invalidRunsRespectIsolationLimit(_ count: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game(), store = try LocalStore(file: file)
        let expected = try populated(game)
        var original = expected
        let seed = try #require(expected.lab.current?.seed)
        for _ in 0..<count {
            var run = LabRun(seed: seed, selection: .chosen, now: date)
            run.pending = "a1a8"
            original.labRecord?.history.append(run)
        }
        try store.save(adding: [game.record], practice: JSONEncoder().encode(original), revision: 0)
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.temporary == (count > 5) && library.problem != nil)
        #expect(library.practice == expected)
        #expect(try store.snapshot(recover: true).practice == (count > 5 ? original : expected))
    }

    @MainActor @Test(arguments: [15, 22, 23, 26, 27, 28])
    func unreadableLegacyPracticeOpensGamesTemporarily(_ version: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        _ = try legacy(populated(game), game: game, version: version)
        try Connection.transaction(path: file.path) { db in
            try db.run("UPDATE practice SET record=X'ff'")
        }
        let bytes = try Data(contentsOf: file)
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.temporary && library.problem != nil)
        #expect(library.games.map(\.id) == [game.id])
        library.remove(game)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test(arguments: [26, 27, 28])
    func migrationRejectsChangedButDecodableRows(_ version: Int) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try game()
        _ = try legacy(populated(game), game: game, version: version)
        try Connection.transaction(path: file.path) { db in
            try db.run("""
                CREATE TRIGGER alter_run AFTER INSERT ON practice BEGIN
                    UPDATE lab_runs SET record = CAST(json_set(CAST(record AS TEXT), '$.seconds', 999) AS BLOB);
                END
                """)
        }
        let bytes = try Data(contentsOf: file)
        #expect(throws: StorageError.self) { try LocalStore(file: file) }
        #expect(try Data(contentsOf: file) == bytes)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == version)
        }
    }
}
