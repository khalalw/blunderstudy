import Foundation
import Testing
@testable import TrainerCore

struct ThinkingMigrationTests {
    // Construct the exact schema 23 shape before writing either the practice
    // head or the individual answer rows. No user's library is needed.
    private func legacy(_ draft: ThinkingDraft) throws -> ThinkingDraft {
        let bytes = try JSONEncoder().encode(draft)
        var fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for key in ["peek", "requestedPlies", "studying"] { fields.removeValue(forKey: key) }
        return try JSONDecoder().decode(ThinkingDraft.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @MainActor @Test(arguments: ThinkingDisplay.allCases)
    func migrateAndResumeSchema23(_ display: ThinkingDisplay) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Test.sqlite")
        let game = try ThinkingTests().timed(), key = Exercise.game(game.id, 4)
        let decision = try #require(Decision(key, library: [game]))
        let now = MixedDecisionTests().now
        var practice = Practice()
        let sample = Exercise.sample(Sample.all[0].id)
        practice.start(items: [sample], minutes: 5)
        try #require(practice.requestHint(for: sample, expectedPly: 0, library: [], analyses: [:], now: now) == true)
        practice.finish()
        let due = try #require(practice.dueDate(sample))

        // Archived promotion answers remain in the observation log on every save.
        let proof = ChangedProof(position: .whiteBase, line: try ChangedPosition.whiteBase.history(),
                                 winning: ["c7c8q", "c7c8r"], demonstration: "Kb6",
                                 queenLine: ["c7c8q", "a7b6"], rookLine: ["c7c8r", "a7a6"],
                                 catalog: EndgameTables.catalog, revision: 1)
        let archived = ChangedVisit(id: UUID(), proof: proof, guided: false, displayed: now,
                                    priorFamily: false, verdict: nil, verdictAt: nil,
                                    response: "c7c8r", committed: now)
        var log = practice.measurements ?? ObservationLog()
        log.changes = [archived]
        practice.measurements = log

        func start(_ view: ThinkingDisplay) throws -> ThinkingSet {
            let mode: ThinkingMode = view == .board ? .recognition : .calculation
            practice.startThinking(mode: mode, clock: .original, games: [game], analyses: [:], now: now, display: view)
            var draft = try legacy(#require(practice.active?.thinking?.draft))
            draft.seconds = 5
            if mode == .recognition { draft.decide(.think) }
            draft.confidence = 75
            try #require(draft.enter(mode == .recognition ? "e5" : "e5 c5", for: decision, mode: mode) == true)
            practice.active?.thinking?.draft = draft
            return try #require(practice.active?.thinking)
        }
        let fixture = MixedDecisionTests()
        let trial = try fixture.trial(fixture.line("e4 e6 d4 d5"), "e5 c5", 550)
        let grade = trial.assessment(against: trial, practical: true)
        for view in ThinkingDisplay.allCases {
            let set = try start(view)
            practice.saveThinking(set.draft, for: key, set: set.id, games: [game], commit: true, now: now)
            let answer = try #require(practice.thoughts.last)
            practice.recordThinking(grade, at: 0, id: answer.id, games: [game])
            practice.finish()
        }
        let pending = try start(display)
        let source = folder.appendingPathComponent("Original.sqlite")
        let old = try LocalStore(file: source)
        try old.save(adding: [game.record], practice: JSONEncoder().encode(practice), revision: 0)
        let original = try Connection.transaction(path: source.path) { db in
            try db.run("PRAGMA user_version = 23")
            return try db.practiceData()
        }
        try FileManager.default.copyItem(at: source, to: file)
        let library = Library()
        await library.open(file: file)
        #expect(library.games.first?.record == game.record)
        let restored = library.practice
        #expect(restored.attempts == practice.attempts && restored.dueDate(sample) == due)
        #expect(restored.thoughts == practice.thoughts && restored.thoughts.count == 3)
        #expect(restored.thoughts.allSatisfy { $0.draft.confidence == 75 && $0.checks[0]?.grade == .sound })
        #expect(ThinkingGroup.groups(restored.thoughts).allSatisfy { $0.peeked == nil })
        #expect(restored.changedVisits.first?.response == archived.response)
        var draft = try #require(restored.active?.thinking?.draft)
        #expect(draft == pending.draft && draft.peeked == nil && draft.studying == nil && draft.lineLimit == 3)
        if display == .blind {
            draft.display = .visualize
            #expect(draft.recordedDisplay == .blind && draft.peeked == true)
        }
        try #require(library.edit {
            $0.saveThinking(draft, for: key, set: pending.id, games: [game], commit: true, now: now)
        })
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.practice.thoughts.count == 4 && reopened.practice.thoughts.last?.draft == draft)
        #expect(reopened.practice.changedVisits.first?.id == archived.id)
        #expect(reopened.practice.changedVisits.first?.response == archived.response)
        #expect(reopened.practice.attempts == practice.attempts && reopened.practice.dueDate(sample) == due)
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == LocalStore.schemaVersion)
            #expect(try db.number("SELECT count(*) FROM thinking_history") == 4)
        }
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v24-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == 23)
            #expect(try db.practiceData() == original)
            #expect(try db.number("SELECT count(*) FROM thinking_history") == 3)
        }
    }
}
