#if os(macOS)
import Foundation
import CSQLite

/// Only the first move at the original board can be compared with its
/// forecast. The app may grade the whole exercise differently.
struct MurphySubmission: Codable, Sendable {
    let id: UUID
    let exercise: Exercise
    let move: String
    let committed: Date
    let first: Bool
    let appGrade: Assessment.Grade?
    let firstMoveGrade: Assessment.Grade?
    var exactOriginal: Assessment.Grade?

    // Takebacks are not new attempts in the practice journal. Observe an
    // actual, resolved retry at the root without writing to that journal.
    static func retry(from old: Practice, to new: Practice) -> Self? {
        guard let answer = new.answer, old.answer?.id == answer.id, case .game = answer.exercise,
              let before = old.active?.retry, before.run.ply == 0, before.outcome == nil,
              let after = new.active?.retry, after.run.line == before.run.line else { return nil }
        let move: String
        let grade: Assessment.Grade?
        if after.run.ply > 0 || after.outcome == .matched {
            guard let matched = after.run.line.first else { return nil }
            move = matched
            grade = .sound
        } else {
            guard let pending = after.run.pending, let outcome = after.outcome else { return nil }
            move = pending
            grade = outcome == .missed ? .miss : outcome == .alternative ? .sound : nil
        }
        return Self(id: after.run.requestID ?? UUID(), exercise: answer.exercise, move: move,
                    committed: .now, first: false, appGrade: grade, firstMoveGrade: grade)
    }

    static func recorded(in practice: Practice, games: [String: LibraryGame]) throws -> [Self] {
        guard let records = practice.measurements?.records else { return [] }
        let attempts = Dictionary(practice.attempts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let thoughts = Dictionary(practice.thoughts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var labs = Dictionary(practice.lab.history.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let current = practice.lab.current { labs[current.id] = current }
        return try records.compactMap { row in
            try Task.checkCancellation()
            guard let id = row.answer, let move = row.move, let date = row.firstDate,
                  row.invitation?.state != .waiting, row.invitation?.state != .abandoned else { return nil }
            let exercise: Exercise
            let grade: Assessment.Grade?
            var exact: Assessment.Grade?
            switch row.origin {
            case .exercise(let source):
                guard case .game = source else { return nil }
                exercise = source
                if let attempt = attempts[id], attempt.exercise == source, attempt.uci == move {
                    grade = attempt.score
                    if attempt.mixed?.proof.exact == true { exact = attempt.mixed?.original }
                } else if let thought = thoughts[id], thought.exercise == source, thought.draft.line.first == move {
                    grade = thought.checks[0]?.grade
                } else if row.retry {
                    // Continuous repeats retain their first-move observation only.
                    grade = row.soundness?.grade
                } else { return nil }
            case .lab(.personal(let gameID, let ply)):
                guard let run = labs[id], let game = games[gameID]?.game, run.start == ply,
                      run.seed.line.boards.first == game.positions.first,
                      run.seed.line.moves.elementsEqual(game.moves.prefix(ply)) else { return nil }
                exercise = .game(gameID, ply)
                grade = run.decisions.first { $0.ply == ply }?.kept(run.seed.goal).map { $0 ? .sound : .miss }
            default: return nil
            }
            guard exercise.practicePosition(in: games)?.practiceKey == row.board else { return nil }
            return Self(id: row.id, exercise: exercise, move: move, committed: date,
                        first: row.unaided && row.priorBoard == false && row.priorFamily == false,
                        appGrade: grade, firstMoveGrade: row.soundness?.grade, exactOriginal: exact)
        }
    }
}

struct MurphyAnswer: Codable, Equatable {
    let key: String
    let nodes: Int
    let forecast: Double
    let appGrade: Assessment.Grade?
    let firstMoveGrade: Assessment.Grade?
    let miss: Bool
    let first: Bool
    let original: Assessment.Grade?

    // Both evaluations are independent of the shallow forecast. The
    // opponent is to move after the answer, so invert that evaluation.
    static func missed(in line: LabLine, move: Move, engine: MurphyEngine) async throws -> Bool {
        let before = try await engine.search(line, budget: .answer).winPercent
        var after = line
        after.append(move)
        let chance: Double
        switch after.ended {
        case .loss: chance = 100
        case .draw: chance = 50
        case .win: chance = 0
        case nil: chance = 100 - (try await engine.search(after, budget: .answer)).winPercent
        }
        return before - chance >= 10
    }
}

extension MurphyCache {
    // Only immediate retries lack their own durable practice observation.
    // Journal the move after a successful practice save. This path performs
    // no inference, starts no process and never creates a cache.
    static func enqueue(_ retry: MurphySubmission, file: URL) throws {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READWRITE) { db in
            guard try db.number("PRAGMA application_id") == 0x4D555231 else { return }
            try db.run("INSERT OR IGNORE INTO retries VALUES (?,?)", key: retry.id.uuidString,
                       data: JSONEncoder().encode(retry))
        }
    }

    func answers() throws -> [String: MurphyAnswer] {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            var results = [String: MurphyAnswer]()
            try db.records("SELECT key, record FROM answers") { key, bytes in
                try Task.checkCancellation()
                // Older shallow labels must be rechecked before reporting.
                if let answer = try? JSONDecoder().decode(MurphyAnswer.self, from: bytes),
                   answer.nodes == MurphyEngine.Budget.answer.rawValue { results[key] = answer }
            }
            return results
        }
    }

    /// Rejoin only forecasts already present before commitment. Late grades
    /// update the same row. They never cause a retrospective prediction.
    func observe(_ submissions: [MurphySubmission], games: [String: LibraryGame], practice: Practice,
                 analyses: [String: GameAnalysis], engine: MurphyEngine, stats: inout MurphyWatch.Stats) async throws {
        let retries = try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            var rows = [MurphySubmission]()
            try db.query("SELECT record FROM retries") { data in
                if let retry = try? JSONDecoder().decode(MurphySubmission.self, from: data), !retry.first {
                    rows.append(retry)
                }
            }
            return rows
        }
        guard !submissions.isEmpty || !retries.isEmpty else { return }
        let saved = try answers()
        var deferred = Set<UUID>()
        for submission in submissions + retries {
            try Task.checkCancellation()
            guard case let .game(id, ply) = submission.exercise, let item = games[id],
                  let position = MurphyPosition(item), position.eligible(ply) else { continue }
            let key = position.key(at: ply, engine: engine.digest)
            guard let score = scores[key], let forecast = score.forecast, score.date < submission.committed else { continue }
            let recordID = submission.id.uuidString
            let previous = saved[recordID]
            let miss: Bool
            if let previous {
                guard previous.key == key else { continue }
                miss = previous.miss
            } else {
                let line = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(ply)))
                guard line.ended == nil, let move = line.board.parse(submission.move), move.uci == submission.move else { continue }
                let result = try await stats.evaluate(key) {
                    try await MurphyAnswer.missed(in: line, move: move, engine: engine)
                }
                // Leave failed and unvisited retries in the journal. Any
                // successful checks already saved can be reused next time.
                if stats.stopped { return }
                guard let result else { deferred.insert(submission.id); continue }
                miss = result
            }
            let disputed = practice.mixedDisputed(submission.exercise) || practice.pairDisputed(submission.exercise)
                || analyses[id]?.disputed(ply) == true
            let original = submission.exactOriginal ?? GameMoment(item: item, ply: ply).grade(in: analyses)
            let result = MurphyAnswer(key: key, nodes: MurphyEngine.Budget.answer.rawValue,
                forecast: forecast, appGrade: submission.appGrade,
                firstMoveGrade: submission.firstMoveGrade, miss: miss, first: submission.first,
                original: disputed ? nil : original)
            guard result != previous else { continue }
            try Connection.transaction(path: file.path) { db in
                try Task.checkCancellation()
                try db.run("INSERT OR REPLACE INTO answers VALUES (?,?)", key: recordID, data: JSONEncoder().encode(result))
            }
        }
        if !retries.isEmpty {
            try Connection.transaction(path: file.path) { db in
                try Task.checkCancellation()
                for row in retries where !deferred.contains(row.id) {
                    try db.run("DELETE FROM retries WHERE key = ?", key: row.id.uuidString)
                }
            }
        }
    }
}
#endif
