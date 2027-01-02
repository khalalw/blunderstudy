#if os(macOS)
import Foundation
import CSQLite

/// Only the first move at the original board can be compared with its
/// forecast. The app may grade the whole exercise differently.
struct MurphySubmission: Sendable {
    let id: UUID
    let exercise: Exercise
    let move: String
    let committed: Date
    let first: Bool
    let appGrade: Assessment.Grade?
    let firstMoveGrade: Assessment.Grade?
    var exactOriginal: Assessment.Grade?

    static func recorded(in practice: Practice, games: [String: LibraryGame]) throws -> [Self] {
        guard let records = practice.measurements?.records else { return [] }
        let attempts = Dictionary(practice.attempts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let thoughts = Dictionary(practice.thoughts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var labs = Dictionary(practice.lab.history.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let current = practice.lab.current { labs[current.id] = current }
        return try records.compactMap { row in
            try Task.checkCancellation()
            guard !row.retry, let move = row.move, let date = row.firstDate,
                  row.invitation?.state != .waiting, row.invitation?.state != .abandoned else { return nil }
            let exercise: Exercise
            let grade: Assessment.Grade?
            var exact: Assessment.Grade?
            switch row.origin {
            case .exercise(let source):
                guard case .game = source else { return nil }
                exercise = source
                if let id = row.answer, let attempt = attempts[id], attempt.exercise == source,
                   (attempt.uci ?? attempt.puzzle?.run.prefix.first) == move {
                    grade = attempt.score
                    if attempt.mixed?.proof.exact == true { exact = attempt.mixed?.original }
                } else if let id = row.answer, let thought = thoughts[id], thought.exercise == source, thought.draft.line.first == move {
                    grade = thought.checks[0]?.grade
                } else if row.answer == nil {
                    // A multi-move exercise may not have a final grade yet.
                    grade = nil
                } else { return nil }
            case .lab(.personal(let gameID, let ply)):
                guard let id = row.answer, let run = labs[id], let game = games[gameID]?.game, run.start == ply,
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
    var arm: MurphyPick.Arm?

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
    /// The observation ID belongs to a committed draw, never a preview.
    /// Pin the arm before display so a pause, skip or retry cannot redraw it.
    static func record(_ picks: [UUID: MurphyPick], file: URL) throws {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READWRITE) { db in
            guard try db.number("PRAGMA application_id") == applicationID else { return }
            try db.transaction { db in
                for (id, pick) in picks {
                    try db.run("INSERT OR IGNORE INTO picks2 VALUES (?,?)", key: id.uuidString,
                               data: JSONEncoder().encode(pick))
                }
            }
        }
    }

    private func picks() throws -> [String: MurphyPick] {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            var results = [String: MurphyPick]()
            try db.records("SELECT key, record FROM picks2") { key, bytes in
                try Task.checkCancellation()
                results[key] = try? JSONDecoder().decode(MurphyPick.self, from: bytes)
            }
            return results
        }
    }

    func answers() throws -> [String: MurphyAnswer] {
        try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            var results = [String: MurphyAnswer]()
            try db.records("SELECT key, record FROM answers2") { key, bytes in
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
                 analyses: [String: GameAnalysis], engine: MurphyEngine, stats: inout MurphyScoring.Stats) async throws {
        guard !submissions.isEmpty else { return }
        let saved = try answers()
        let picks = try picks()
        for submission in submissions {
            try Task.checkCancellation()
            guard case let .game(id, ply) = submission.exercise, let item = games[id],
                  let position = MurphyPosition(item), position.eligible(ply) else { continue }
            let recordID = submission.id.uuidString
            let pick = picks[recordID]
            let previous = saved[recordID]
            // Engine upgrades and corrected ratings cannot rewrite a draw.
            let key = pick?.forecast.key ?? previous?.key ?? position.key(at: ply, engine: engine.digest)
            guard let score = scores[key], let forecast = score.forecast, score.date < submission.committed,
                  (pick?.forecast.probability ?? forecast) == forecast else { continue }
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
                if stats.stopped { return }
                guard let result else { continue }
                miss = result
            }
            let disputed = practice.mixedDisputed(submission.exercise) || practice.pairDisputed(submission.exercise)
                || analyses[id]?.disputed(ply) == true
            let original = submission.exactOriginal ?? GameMoment(item: item, ply: ply).grade(in: analyses)
            let result = MurphyAnswer(key: key, nodes: MurphyEngine.Budget.answer.rawValue,
                forecast: forecast, appGrade: submission.appGrade,
                firstMoveGrade: submission.firstMoveGrade, miss: miss, first: submission.first,
                original: disputed ? nil : original, arm: pick?.arm ?? previous?.arm)
            guard result != previous else { continue }
            try Connection.transaction(path: file.path) { db in
                try Task.checkCancellation()
                try db.run("INSERT OR REPLACE INTO answers2 VALUES (?,?)", key: recordID, data: JSONEncoder().encode(result))
            }
        }
    }
}
#endif
