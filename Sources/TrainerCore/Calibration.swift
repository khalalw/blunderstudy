import Foundation

public enum ForecastGroup: String, CaseIterable, Sendable {
    case first = "First decisions", due = "Due returns", familiar = "Other practice"
}

public struct Forecast: Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let mode: TrainingMode
    public let group: ForecastGroup
    public let pool: MaterialPool?
    public let context: String
    public let method: String
    public let family: String
    public let gameID: String?
    public let probability: Int?
    public let grade: Assessment.Grade?
    public let status: String
    public let seconds: Double?
    public let latency: Double?
    public let replyProbability: Int?
    public let replyGrade: Assessment.Grade?
    public let followUp: Assessment.Grade?
    public let invited: Bool
    public let eligible: Bool
    public let move: String?
    public let exercise: Exercise?
    let run: UUID?
    public var included: Bool { probability != nil && grade != nil && eligible }
    public var surprise: Bool { included && grade == .miss && (probability ?? 0) >= 75 }
    public var cohort: String { setting + " · " + method }
    public var setting: String {
        [mode.rawValue, context, pool?.label ?? "Local"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public func position(in games: some GameLookup, practice: Practice) -> Position? {
        if let exercise { return Decision(exercise, library: games)?.position }
        return practice.lab.history.last { $0.id == run }?.seed.line.board
    }
}

extension TrainingObservation {
    var firstDate: Date? { events.first { $0.kind == .committed }?.at }
    var unaided: Bool {
        guard let commit = events.first(where: { $0.kind == .committed }),
              !guided, !retry, has(.displayed), invitation?.state != .exposed else { return false }
        return !events.contains { $0.order < commit.order && [.recognized, .hint, .solution, .feedback].contains($0.kind) }
    }
}

public extension Practice {
    func forecasts(analyses: [String: GameAnalysis], hidingActive: Bool = false) -> [Forecast] {
        let thinking = Dictionary(thoughts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let endings = Dictionary(lab.history.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var returns = [TrainingObservation.Origin: Set<Date>]()
        return (measurements?.records ?? []).compactMap { row in
            guard let display = row.events.first(where: { $0.kind == .displayed }), let invitation = row.invitation else { return nil }
            // Progress builds its filter labels from these rows. Source, role
            // and goal stay private while the corresponding decision is open.
            if hidingActive, !row.has(.closed),
               row.session == active?.observationID || row.session == lab.current?.id { return nil }
            let date = row.firstDate ?? display.at
            let exercise: Exercise?
            let context: String
            let thought = row.answer.flatMap { thinking[$0] }
            switch row.origin {
            case .exercise(let item):
                exercise = item
                if let thought {
                    context = thought.draft.context(mode: thought.mode, clock: thought.clock)
                } else {
                    context = row.context ?? (item.isPunishment ? "Attack" : item.gameID == nil ? "Sample" : "Player")
                }
            case .lab(let source):
                exercise = nil
                context = row.context ?? source.pool + " · " + (endings[row.session]?.seed.goal.rawValue ?? "In progress")
            }
            let disputed = exercise.map { item in
                mixedDisputed(item) || pairDisputed(item) || (item.gameID.flatMap { analyses[$0] }?.disputed(item.sourcePly ?? -1) == true)
            } ?? false
            var group: ForecastGroup = row.priorFamily == false ? .first : .familiar
            if let due = row.due, due <= date, row.scheduled == true, row.unaided,
               returns[row.origin, default: []].insert(due).inserted { group = .due }
            let eligible = !disputed && row.unaided && invitation.state != .ineligible &&
                invitation.state != .abandoned && invitation.state != .waiting
            let grade = eligible ? row.soundness?.grade : nil
            let status: String
            if disputed { status = "Disputed" }
            else if row.has(.hint) && !row.unaided { status = "Assisted" }
            else if row.retry || row.guided || row.has(.recognized) { status = "Guided, retry or recognized" }
            else if row.move == nil { status = row.has(.closed) ? "Abandoned" : "Unanswered" }
            else {
                switch invitation.state {
                case .ineligible, .exposed: status = "Excluded"
                case .disabled: status = "Disabled"
                case .outsideSample: status = "Unsampled"
                case .selected, .waiting: status = "Waiting"
                case .abandoned: status = "Abandoned"
                case .skipped: status = "Skipped"
                case .answered: status = row.soundness == nil ? "Pending" : grade?.rawValue.capitalized ?? "Unresolved"
                }
            }
            let method: String
            switch row.soundness?.source {
            case .table, .exactLoss: method = "Tablebase"
            case .matched, .saved, .estimatedLoss, .uncertain: method = "Engine estimate"
            default: method = "Unverified"
            }
            return Forecast(id: row.id, date: date, mode: row.mode, group: group, pool: row.pool,
                context: context, method: method, family: row.family, gameID: row.origin.gameID,
                probability: invitation.probability, grade: grade, status: status,
                seconds: row.activeSeconds, latency: invitation.latency, replyProbability: invitation.replyProbability,
                replyGrade: eligible ? thought?.checks[1]?.firstMove?.grade : nil,
                followUp: eligible ? thought?.checks[2]?.firstMove?.grade : nil,
                invited: invitation.displayed != nil || invitation.responded != nil,
                eligible: eligible, move: row.move, exercise: exercise, run: row.session)
        }.sorted { $0.date > $1.date }
    }

    func confidentEndings(analyses: [String: GameAnalysis]) -> [LabExercise] {
        let history = Dictionary(lab.history.map { ($0.id, $0.seed) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        return forecasts(analyses: analyses).compactMap { row in
            guard row.mode == .lab, let run = row.run, let seed = history[run],
                  row.grade != nil, seen.insert(row.family).inserted, row.surprise else { return nil }
            return seed
        }
    }

    func confidentMisses(games: [LibraryGame], analyses: [String: GameAnalysis], now: Date = .now) -> [Exercise] {
        let index = games.indexed
        var seen = Set<Exercise>()
        let held = familyHolds(at: now)
        let protected = labProtectedBoards
        return forecasts(analyses: analyses).compactMap { row in
            guard let item = row.exercise, row.eligible, row.grade != nil, seen.insert(item).inserted,
                  row.surprise, !held.contains(item), !item.matchesAnyBoard(protected, in: index) else { return nil }
            if let id = item.gameID {
                guard index[id] != nil, item.eligibleForStudy(in: index, analyses: analyses) else { return nil }
                if case .punish(_, let ply) = item, analyses[id]?.episode(at: ply)?.punishment.trainable != true { return nil }
            }
            return item
        }
    }
}

public struct Calibration: Sendable {
    public struct Level: Identifiable, Sendable {
        public let id: Int
        public let sound: Int
        public let total: Int
        public var observed: Double? { total == 0 ? nil : Double(sound) / Double(total) }
    }

    public let levels: [Level]
    public let count: Int
    public let sound: Int
    public let mean, gap, brier, deviation, discrimination: Double?

    public init(_ rows: [Forecast], reply: Bool = false) {
        self.init(rows.compactMap { row -> (Int, Bool)? in
            guard row.eligible, let p = reply ? row.replyProbability : row.probability,
                  let grade = reply ? row.replyGrade : row.grade else { return nil }
            return (p, grade == .sound)
        })
    }

    init(_ sample: [(Int, Bool)]) {
        levels = ConfidencePrompt.probabilities.map { p in
            let group = sample.filter { $0.0 == p }
            return Level(id: p, sound: group.filter(\.1).count, total: group.count)
        }
        count = sample.count
        sound = sample.filter(\.1).count
        guard count > 0 else {
            mean = nil; gap = nil; brier = nil; deviation = nil; discrimination = nil
            return
        }
        let n = Double(count)
        let expected = sample.reduce(0.0) { $0 + Double($1.0) / 100 }
        mean = expected / n
        gap = 100 * (expected - Double(sound)) / n
        brier = sample.reduce(0.0) { $0 + pow(Double($1.0) / 100 - ($1.1 ? 1 : 0), 2) } / n
        var absolute = 0.0, pairs = 0.0, misses = 0.0
        for level in levels {
            absolute += abs(Double(level.total * level.id) / 100 - Double(level.sound))
            let failures = Double(level.total - level.sound)
            pairs += (misses + failures / 2) * Double(level.sound)
            misses += failures
        }
        deviation = absolute / n
        discrimination = misses > 0 && sound > 0 ? pairs / (misses * Double(sound)) : nil
    }
}

public extension Practice {
    func forecastAssessment(_ id: UUID) -> Assessment? {
        guard let answer = measurements?.records.first(where: { $0.id == id })?.answer else { return nil }
        return attempts.last { $0.id == answer }?.assessment ?? thoughts.last { $0.id == answer }?.checks[0]
    }

    func previousForecast(for id: UUID) -> Int? {
        guard let rows = measurements?.records, let i = rows.lastIndex(where: { $0.answer == id }) else { return nil }
        return rows[..<i].last { $0.origin == rows[i].origin && $0.soundness?.grade == .miss &&
            ($0.invitation?.probability ?? 0) >= 75 && $0.unaided }?.invitation?.probability
    }
}
