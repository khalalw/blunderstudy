import Foundation

/// A saved observation about the original game, never a practice grade or a transfer label.
public struct ReviewedMove: Codable, Sendable, Equatable {
    public let assessment: Assessment
    public let engine: String
    public let checked: Date
    // Decodes as nil for historical results lacking move comparisons.
    private(set) var compared: Bool? = true
    // Absent on older reviews. A new search can legitimately find no agreed line.
    enum WitnessCheck: String, Codable { case current, rechecked, unavailable }
    fileprivate(set) var witnessCheck: WitnessCheck? = .current
    // Both cores implement the same rule set. Old records implicitly use v1.
    static let rulesVersion = 1
    private(set) var rules: Int? = Self.rulesVersion

    var stale: Bool {
        (rules ?? 1) < Self.rulesVersion || compared != true ||
            assessment.material?.detector != MaterialReview.version
    }
}

public extension LibraryGame {
    var playerPlies: [Int] {
        game.moves.indices.filter { game.positions[$0].turn == side }
    }
}

/// Derive progress from committed moves so a cursor can never outrun a saved line.
public struct GameAnalysis: Codable, Sendable {
    public enum State: String, Codable, Sendable { case queued, paused, idle }

    public let gameID: String
    public private(set) var state = State.idle
    public private(set) var results: [Int: ReviewedMove] = [:]
    // Keep opponent moves out of player metrics and puzzles.
    private var replies: [Int: ReviewedMove]?
    // Missing on older queues. A resume keeps the scope of the original request.
    private var requestedReplies: Bool?
    // A completed game retains its place in this batch. Otherwise finishing
    // one recent report would promote another old game into the first ten.
    private(set) var queueBatch: UUID?
    public var analyzesBothSides: Bool { state == .idle || requestedReplies == true }
    private(set) var earlier: [Int: [ReviewedMove]]?
    private(set) var endings: [Int: [EndingReview]]?

    private(set) var episodes: [Int: EpisodeCheck]?
    private(set) var mixed: [Int: MixedReview]?
    private(set) var moments: [Int: MomentStudy]?
    private(set) var puzzleChecks: [Int: PuzzleCheck]?
    // Missing means not yet checked. An empty array preserves the original cutoff.
    private(set) var puzzleFollowUps: [Int: [PuzzleCheck.Step]]?

    func puzzlePlan(at ply: Int, root: Position) -> PuzzlePlan? {
        guard let solution = results[ply]?.assessment else { return nil }
        return PuzzlePlan(root: root, solution: solution, extraTurns: puzzleFollowUps?[ply]?.count ?? 0)
    }

    private func validFollowUps(_ steps: [PuzzleCheck.Step], at ply: Int, in item: LibraryGame) -> Bool {
        guard case let .unique(base) = puzzleChecks?[ply], let solution = results[ply]?.assessment,
              item.game.moves.indices.contains(ply) else { return false }
        let root = item.game.positions[ply]
        guard let plan = PuzzlePlan(root: root, solution: solution, extraTurns: steps.count) else { return false }
        return PuzzleCheck.unique(base + steps).valid(at: root, plan: plan)
    }

    mutating func recordFollowUps(_ steps: [PuzzleCheck.Step], at ply: Int, in item: LibraryGame) throws {
        guard gameID == item.id, !disputed(ply), validFollowUps(steps, at: ply, in: item)
        else { throw EngineProbe.Failure.invalidResponse }
        if puzzleFollowUps == nil { puzzleFollowUps = [:] }
        puzzleFollowUps?[ply] = steps
        generation = UUID()
    }

    public func moment(at ply: Int) -> MomentStudy? {
        disputed(ply) ? nil : moments?[ply]
    }

    mutating func recordMoment(_ study: MomentStudy, decision: Decision) throws {
        guard case let .game(id, ply) = decision.exercise, id == gameID, !disputed(ply),
              study.valid(decision) else { throw EngineProbe.Failure.invalidResponse }
        if moments == nil { moments = [:] }
        moments?[ply] = study
        generation = UUID()
    }

    mutating func recordEpisode(_ check: EpisodeCheck, at ply: Int, in item: LibraryGame) throws {
        guard item.id == gameID, let source = results[ply], !disputed(ply),
              check.valid(in: item, at: ply, source: source) else { throw EngineProbe.Failure.invalidResponse }
        if episodes == nil { episodes = [:] }
        episodes?[ply] = check
        generation = UUID()
    }

    public func episode(at ply: Int) -> MistakeEpisode? {
        guard !disputed(ply), let check = episodes?[ply], check.current else { return nil }
        return check.episode
    }

    mutating func recordPuzzle(_ check: PuzzleCheck, at ply: Int, in item: LibraryGame) throws {
        guard gameID == item.id, !disputed(ply), let review = results[ply],
              check.valid(at: item.game.positions[ply], solution: review.assessment) else {
            throw EngineProbe.Failure.invalidResponse
        }
        if puzzleChecks == nil { puzzleChecks = [:] }
        puzzleFollowUps?[ply] = nil
        puzzleChecks?[ply] = check
        generation = UUID()
    }

    mutating func recordMixed(_ review: MixedReview, at ply: Int, in item: LibraryGame) throws {
        guard gameID == item.id, results[ply] != nil, !disputed(ply),
              review.current, review.valid(item, ply: ply) else { throw EngineProbe.Failure.invalidResponse }
        if mixed == nil { mixed = [:] }
        mixed?[ply] = review
        generation = UUID()
    }

    public func hasEnding(at ply: Int) -> Bool { ending(at: ply) != nil }

    func ending(at ply: Int) -> EndingReview? {
        guard !disputed(ply), let move = reportMove(at: ply),
              let latest = endings?[ply]?.last, latest.applies(to: move) else { return nil }
        return latest
    }

    mutating func add(_ review: EndingReview, at ply: Int) {
        guard !disputed(ply), let move = reportMove(at: ply),
              review.applies(to: move), ending(at: ply) == nil else { return }
        if endings == nil { endings = [:] }
        endings?[ply, default: []].append(review)
        generation = UUID()
    }

    private mutating func preserve(_ ply: Int) {
        guard let previous = reportMove(at: ply) else { return }
        if earlier == nil { earlier = [:] }
        earlier?[ply, default: []].append(previous)
    }

    public func reportMove(at index: Int) -> ReviewedMove? {
        results[index] ?? replies?[index]
    }

    /// The current verdict for the mover, including the opponent in a game report.
    public func grade(at ply: Int) -> Assessment.Grade? {
        guard !disputed(ply) else { return nil }
        if let ending = ending(at: ply), let goal = ending.before?.labOutcome,
           let after = ending.played?.labOutcome {
            guard goal != .loss else { return nil }
            return after.opposite.preserves(goal) ? .sound : .miss
        }
        if let mixed = mixed?[ply], mixed.qualified?.exact == true { return mixed.original }
        if episode(at: ply)?.exact == true { return .miss }
        return reportMove(at: ply)?.assessment.trainingGrade
    }

    func needsWitnessCheck(at ply: Int) -> Bool {
        guard let review = reportMove(at: ply), review.witnessCheck == nil,
              review.assessment.witness == nil, review.assessment.trainingGrade == .miss,
              review.assessment.exactReview != true, !disputed(ply), !hasEnding(at: ply),
              mixed?[ply]?.qualified?.exact != true, episode(at: ply)?.exact != true else { return false }
        return true
    }

    // Filling in evaluations on older reviews would also relabel later replies
    // that depend on the previous move. Keep the original inputs for badges only.
    func badgeAssessment(at ply: Int) -> Assessment? {
        guard let review = reportMove(at: ply) else { return nil }
        if review.witnessCheck == .rechecked, let previous = earlier?[ply]?.last { return previous.assessment }
        return review.assessment
    }

    mutating func finishWitnessCheck(at ply: Int, with review: ReviewedMove, in item: LibraryGame) throws {
        var review = review
        review.witnessCheck = .rechecked
        if let old = results[ply] {
            // An independent mixed check never used either ungraded verdict.
            let independent = mixed?[ply]
            try record(review, at: ply, in: item, screening: true)
            if !old.assessment.stable && !review.assessment.stable { mixed?[ply] = independent }
        } else {
            try recordReply(review, at: ply, in: item)
        }
        generation = UUID()
    }

    mutating func markWitnessCheckFailed(at ply: Int) {
        results[ply]?.witnessCheck = .unavailable
        replies?[ply]?.witnessCheck = .unavailable
        generation = UUID()
    }

    mutating func recordReply(_ review: ReviewedMove, at index: Int, in item: LibraryGame, screening: Bool = false) throws {
        guard item.id == gameID, Self.validReply(review, at: index, in: item) else {
            throw EngineProbe.Failure.invalidResponse
        }
        preserve(index)
        if replies == nil { replies = [:] }
        replies?[index] = review
        didRecord(in: item, screening: screening)
    }

    private static func validReply(_ review: ReviewedMove, at index: Int, in item: LibraryGame) -> Bool {
        let game = item.game
        guard game.moves.indices.contains(index), game.positions[index].turn != item.side,
              review.assessment.scores?.valid == true, review.assessment.material == nil,
              review.assessment.attackPreview == nil else { return false }
        let other = LibraryGame(game: game, side: game.positions[index].turn, imported: item.imported)
        guard let decision = Decision(.game(item.id, index), library: [other]) else { return false }
        return decision.validate(review.assessment, for: decision.example)
    }

    private var requestedRules: Int?
    private var requestedDetector: Int?
    private var requestedComparisons: Bool?
    private var disputes: [Int: Date]?
    public func disputed(_ ply: Int) -> Bool { disputes?[ply] != nil }

    mutating func toggleDispute(_ ply: Int) {
        guard let review = results[ply]?.assessment.material, !review.targets.isEmpty else { return }
        var edits = disputes ?? [:]
        edits[ply] = disputed(ply) ? nil : .now
        disputes = edits
        generation = UUID()
    }

    /// Player-only coverage for training and detector upgrades.
    public func pending(in item: LibraryGame) -> [Int] {
        item.playerPlies.filter {
            !disputed($0) && results[$0]?.stale != false
        }
    }

    func needsPlayerMoves(in item: LibraryGame) -> Bool {
        item.game.moves.indices.contains {
            item.game.positions[$0].turn == item.side && !disputed($0) && results[$0]?.stale != false
        }
    }

    func fullyChecked(in item: LibraryGame) -> Bool {
        state == .idle && !item.game.moves.indices.contains { needsAnalysis(at: $0, in: item) }
    }

    /// An idle game's next explicit request can fill earlier reports missing replies.
    public func pendingAnalysis(in item: LibraryGame) -> [Int] {
        item.game.moves.indices.filter { needsAnalysis(at: $0, in: item) }
    }

    func needsAnalysis(at ply: Int, in item: LibraryGame) -> Bool {
        item.game.moves.indices.contains(ply) && !disputed(ply) && unchecked(ply, in: item)
    }

    // Explicitly extending a running job keeps its player tickets and batch valid.
    mutating func includeReplies() {
        requestedReplies = true
    }

    package struct Missing: Sendable, Equatable {
        package var player = 0
        package var opponent = 0
        package var total: Int { player + opponent }
        package init() {}
    }

    /// Count both sides even when the current request only covers the player.
    package func missing(in item: LibraryGame) -> Missing {
        var counts = Missing()
        for ply in item.game.moves.indices where !disputed(ply) && unchecked(ply, in: item, bothSides: true) {
            if item.game.positions[ply].turn == item.side {
                counts.player += 1
            } else {
                counts.opponent += 1
            }
        }
        return counts
    }

    private func unchecked(_ ply: Int, in item: LibraryGame, bothSides: Bool? = nil) -> Bool {
        if item.game.positions[ply].turn == item.side { return results[ply]?.stale != false }
        return (bothSides ?? analyzesBothSides) && replies?[ply] == nil
    }

    // A completed older job opts into the new detector once. Explicit stops,
    // partially checked files, paused jobs and untouched imports stay untouched.
    mutating func queueUpgrade(in item: LibraryGame, batch: UUID? = nil) -> Bool {
        // Older releases could queue a disputed move. Leave the correction
        // in place and retire an empty queue without discarding its report.
        if state == .queued && pendingAnalysis(in: item).isEmpty {
            set(.idle)
            return true
        }
        // Older queued jobs join this batch without changing scope.
        // Leave paused records untouched until the player resumes them.
        if state == .queued, queueBatch == nil, let batch {
            queueBatch = batch
            return true
        }
        guard state == .idle, requestedDetector != MaterialReview.version || requestedComparisons != true ||
              (requestedRules ?? 1) < ReviewedMove.rulesVersion,
              requestedDetector != MaterialReview.version || item.playerPlies.allSatisfy({
                  results[$0]?.assessment.material?.detector == MaterialReview.version
              }),
              !pending(in: item).isEmpty,
              item.playerPlies.allSatisfy({ results[$0]?.assessment.material != nil }),
              // A stopped v12 refresh can still have an older result at
              // every ply. Only a finished job opted into automatic upgrades.
              requestedDetector != MaterialReview.previousVersion || item.playerPlies.allSatisfy({
                  disputed($0) || results[$0]?.assessment.material?.supportedPrimary == true
              }) else { return false }
        set(.queued, playerOnly: true, batch: batch)
        return true
    }

    public private(set) var generation = UUID()

    /// Even a restore of this same game must invalidate outstanding engine tickets.
    mutating func retireSearches() { generation = UUID() }

    package init(_ item: LibraryGame) { gameID = item.id }

    mutating func set(_ state: State, playerOnly: Bool = false, batch: UUID? = nil) {
        if self.state == .idle && state == .queued {
            requestedReplies = !playerOnly
            queueBatch = batch
        } else if state == .queued && queueBatch == nil {
            queueBatch = batch
        }
        requestedRules = ReviewedMove.rulesVersion
        requestedDetector = MaterialReview.version
        requestedComparisons = true
        self.state = state
        generation = UUID()
    }

    mutating func record(_ review: ReviewedMove, at ply: Int, in item: LibraryGame, screening: Bool = false) throws {
        guard item.id == gameID, !screening || !review.stale, Self.valid(review, at: ply, in: item) else {
            throw EngineProbe.Failure.invalidResponse
        }
        preserve(ply)
        results[ply] = review
        episodes?[ply] = nil
        mixed?[ply] = nil
        puzzleChecks?[ply] = nil
        puzzleFollowUps?[ply] = nil
        didRecord(in: item, screening: screening)
    }

    private mutating func didRecord(in item: LibraryGame, screening: Bool) {
        if !item.game.moves.indices.contains(where: { needsAnalysis(at: $0, in: item) }) {
            set(.idle)
        } else if !screening {
            // Sibling screeners share a generation until the queue is edited or complete.
            generation = UUID()
        }
    }

    func validate(in item: LibraryGame) -> Bool {
        // A disputed move can still be stale in an older saved queue.
        gameID == item.id && (state == .idle || item.game.moves.indices.contains { unchecked($0, in: item) })
            && (replies ?? [:]).allSatisfy { Self.validReply($0.value, at: $0.key, in: item) }
            && (episodes ?? [:]).allSatisfy { ply, check in
                guard let source = results[ply] else { return false }
                return check.valid(in: item, at: ply, source: source)
            }
            && (puzzleChecks ?? [:]).allSatisfy { ply, check in
                guard let source = results[ply], item.game.moves.indices.contains(ply) else { return false }
                return check.valid(at: item.game.positions[ply], solution: source.assessment)
            }
            && (puzzleFollowUps ?? [:]).allSatisfy { validFollowUps($0.value, at: $0.key, in: item) }
            && (moments ?? [:]).allSatisfy { ply, study in
                guard let decision = Decision(.game(item.id, ply), library: [item]) else { return false }
                return study.valid(decision)
            }
            && (mixed ?? [:]).allSatisfy { results[$0.key] != nil && $0.value.valid(item, ply: $0.key) }
            && results.allSatisfy { Self.valid($0.value, at: $0.key, in: item) }
    }

    private static func valid(_ review: ReviewedMove, at ply: Int, in item: LibraryGame) -> Bool {
        guard let decision = Decision(.game(item.id, ply), library: [item]) else { return false }
        return decision.validate(review.assessment, for: decision.example)
            && (review.assessment.material?.valid(for: decision) ?? true)
            && (review.assessment.attackPreview?.validPreview(for: decision, baseline: review.assessment.material) ?? true)
    }
}

public struct AnalysisTicket: Hashable, Sendable {
    public let gameID: String
    public let ply: Int
    let generation: UUID
    let engineSession: UUID
    // A draft ticket addresses a board, including the final position.
    var isDraft = false
}

public enum AnalysisHold: String, Sendable {
    case lowPower = "Paused in Low Power Mode"
    case hot = "Paused while your Mac cools"
    case sleeping = "Paused for sleep"
    case unknown = "Checking system conditions"

    public static func reason(lowPower: Bool, hot: Bool, sleeping: Bool) -> Self? {
        if sleeping { return .sleeping }
        if hot { return .hot }
        if lowPower { return .lowPower }
        return nil
    }
}
