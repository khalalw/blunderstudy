import Foundation

/// Text and collection filters apply within one source. FEN matching can
/// optionally include both move counters instead of the reference board key.
struct StudyTerms {
    let query: LabSearch
    private let position: Position?
    private let terms: [String]

    init?(_ query: LabSearch) {
        self.query = query
        var words = query.text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first?.filter({ $0 == "/" }).count == 7 {
            guard words.count >= 6, let board = try? Position(fen: words.prefix(6).joined(separator: " ")) else { return nil }
            position = board
            words.removeFirst(6)
        } else {
            position = nil
        }
        terms = words
    }

    func matches(_ board: Position) -> Bool {
        guard let position else { return true }
        return query.exactFEN ? board.fen == position.fen : board.referenceKey == position.referenceKey
    }

    func matches(_ details: LabMetadata, extra: @autoclosure () -> [String]) -> Bool {
        guard query.concept.isEmpty || details.conceptNames.contains(where: { $0.caseInsensitiveCompare(query.concept) == .orderedSame }),
              query.collection.isEmpty || details.collection.caseInsensitiveCompare(query.collection) == .orderedSame else { return false }
        guard !terms.isEmpty else { return true }
        let fields = [details.title, details.source, details.author, details.location, details.collection,
                      details.concepts, details.tags, details.notes] + extra()
        return terms.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
    }
}

public struct StudyMatch: Identifiable, Sendable {
    public let study: Study
    public let phase: StudyPhase?
    public let lastPractice: Date?
    public let newPositions: Int
    public let review: Date?
    public var id: UUID { study.id }
}

public extension Practice {
    func searchStudies(_ query: LabSearch, games: [String:LibraryGame], hidden: Set<String> = [],
                       now: Date = .now) async throws -> [StudyMatch] {
        guard query.exact == nil, query.goal == nil, let terms = StudyTerms(query) else { return [] }
        var last = [Exercise:Date]()
        for attempt in attempts {
            try Task.checkCancellation()
            last[attempt.exercise] = max(last[attempt.exercise] ?? .distantPast, attempt.submitted)
        }
        var labs = [UUID:Date](), reviews = [UUID:Date]()
        for run in lab.history + [lab.current].compactMap({ $0 }) where run.attempted {
            if let id = run.seed.studyID { labs[id] = max(labs[id] ?? .distantPast, run.started) }
        }
        for card in lab.cards.values {
            if let id = card.exercise.studyID { reviews[id] = min(reviews[id] ?? .distantFuture, card.card.due) }
        }
        let reserved = reservedReviewBoards(in: games, at: now)
        var newPositions = [UUID:Int]()
        for link in studyCards ?? [] {
            if let last = link.card?.lastReview {
                labs[link.studyID] = max(labs[link.studyID] ?? .distantPast, last)
            }
            guard !reserved.contains(link.decision.key) else { continue }
            // Before the first grade, the date tells us when practice can start.
            if link.group == .new {
                if link.due <= now { newPositions[link.studyID, default: 0] += 1 }
                continue
            }
            reviews[link.studyID] = min(reviews[link.studyID] ?? .distantFuture, link.due)
        }
        let scheduled = schedule
        var matches = [StudyMatch]()
        for study in studies {
            try Task.checkCancellation()
            let item = study.gameID.flatMap { games[$0] }
            guard let board = study.position(in: item, at: []), terms.matches(board),
                  hidden.isEmpty || study.valid(in: item, hidden: hidden) else { continue }
            let details = study.metadata
            switch query.origin {
            case .any: break
            case .personal where item != nil: break
            case .book where details.book: break
            case .imported where study.document != nil: break
            default: continue
            }
            // Only a linked study has a game history leading to its root.
            let phase = details.phase ?? item.flatMap { StudyPhase(rawValue: $0.game.phases.at(study.ply).rawValue) }
                ?? (board.labEnding ? .endgame : nil)
            guard query.phase == nil || query.phase == phase, query.objective == nil || query.objective == details.objective else { continue }
            let material = board.labMaterial
            let materialName = material.name.replacingOccurrences(of: " endgames", with: "")
            let provenance = study.document?.provenance ?? item?.game.tags["Opening"] ?? ""
            guard query.material == .any || query.material == material.kind,
                  terms.matches(details, extra: [provenance, materialName, phase?.rawValue ?? "", details.objective?.rawValue ?? ""] +
                    study.nodes.flatMap { [$0.note] + ($0.beforeComments ?? []) }) else { continue }
            let practiced = [study.source.flatMap { last[$0] }, labs[study.id]].compactMap { $0 }.max()
            let review = [study.source.flatMap { scheduled[$0]?.due }, reviews[study.id]].compactMap { $0 }.min()
            switch query.activity {
            case .any: break
            case .due: guard let review, review <= now else { continue }
            case .attempted: guard practiced != nil else { continue }
            case .new: guard practiced == nil else { continue }
            }
            matches.append(StudyMatch(study: study, phase: phase, lastPractice: practiced,
                                      newPositions: newPositions[study.id] ?? 0, review: review))
        }
        return matches.sorted { a, b in
            switch query.order {
            case .added: break
            case .title:
                let order = a.study.title.localizedStandardCompare(b.study.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .studied:
                if a.study.updated != b.study.updated { return a.study.updated > b.study.updated }
            case .practiced:
                if a.lastPractice != b.lastPractice { return (a.lastPractice ?? .distantPast) > (b.lastPractice ?? .distantPast) }
            }
            return a.study.created > b.study.created
        }
    }
}

public extension Library {
    /// Verify the visible legal prefix only. A manual goal is never proof.
    /// Reuse Lab grading and scheduling, keeping notebook metadata in one place.
    func startStudyEnding(_ study: Study, engine: LocalEngine, settings: LabSettings) async throws {
        guard let document = study.document, let saved = practice.studies.first(where: { $0.id == study.id }),
              saved.document == document, saved.path == study.path else { throw LabError.changed }
        let line = try saved.legalLine(in: nil)
        guard line.board.labEnding, line.ended == nil, line.clock <= line.moves.count,
              canPreviewLab(line.board) else { throw LabError.invalid }
        var seed = try await engine.labSeed(line, source: .study(document.title))
        try Task.checkCancellation()
        seed.savedByPlayer = true
        seed.studyID = study.id
        guard let current = practice.studies.first(where: { $0.id == study.id }),
              current.document == document, current.path == saved.path, current.updated == saved.updated,
              startLab(seed, selection: .chosen, settings: settings) else { throw LabError.changed }
    }

    func canBrowse(_ study: Study) -> Bool {
        let hidden = hiddenLabBoards
        return hidden.isEmpty || study.valid(in: study.gameID.flatMap { gamesByID[$0] }, hidden: hidden)
    }
}

public extension LabBook {
    func studyRuns(_ id: UUID) -> [LabRun] {
        history.filter { $0.seed.studyID == id && $0.attempted }
    }
}

public extension Study {
    mutating func updateMetadata(_ details: LabMetadata) throws {
        metadata = try details.checked(notebook: true)
    }
}
