import Foundation

public extension Library {
    private var labJobs: LabJobs { LabJobs(library: self) }

    func refreshEndings(using tables: EndgameTables = .shared) async -> Int? {
        await labJobs.refreshEndings(using: tables)
    }

    func suggestLab(using engine: LocalEngine, linked: Set<String>, at now: Date = .now) async throws -> LabSuggestion? {
        try await labJobs.suggestLab(using: engine, linked: linked, at: now)
    }

    /// Only show positions the player has already encountered. Looking at Play
    /// must not run a search, expose a transfer test or spend a practice turn.
    func labPreview(linked: Set<String>, engineAvailable: Bool, at now: Date = .now) async throws -> LabSuggestion? {
        try Task.checkCancellation()
        guard lab.current == nil else { return nil }
        if let due = try await dueLabReview(linked: linked, engineAvailable: engineAvailable, at: now) {
            return due
        }

        // Leave progression and any unseen material to the normal draw at Start.
        guard !lab.cards.values.contains(where: { card in
            guard let path = card.path else { return false }
            return path.stage != nil && path.available <= now
        }) else { return nil }
        // nextLab considers personal positions before studies. Without a search
        // we can only promise a study when no personal candidate can precede it.
        guard lab.catalogCount > 0 else { return nil }
        let seen = lab.seenPositions
        let saved = lab.positions(linked: linked).flatMap(\.choices)
        guard let seed = saved.first(where: {
            (games.isEmpty || $0.source.gameID != nil) && !seen.contains($0.line.key) &&
                ($0.line.board.smallEnding || engineAvailable) && validForLab($0)
        }), seed.savedByPlayer == true,
            !practice.reservedReviewBoards(in: gamesByID, at: now).contains(seed.line.board.practiceKey)
        else { return nil }
        return try await labReview([seed], selection: .fresh, linked: linked, engineAvailable: engineAvailable)
    }

    /// Preview and launch must agree on eligibility, even if a collection or its tables are offline.
    func dueLabReview(linked: Set<String>, engineAvailable: Bool, at now: Date = .now) async throws -> LabSuggestion? {
        try await labReview(practice.dueLabReviews(in: gamesByID, at: now), selection: .due,
                            linked: linked, engineAvailable: engineAvailable)
    }

    func confidentLabReview(linked: Set<String>, engineAvailable: Bool) async throws -> LabSuggestion? {
        let practice = practice, analyses = analyses
        let misses = await Task.detached { practice.confidentEndings(analyses: analyses) }.value
        return try await labReview(misses, selection: .chosen, linked: linked, engineAvailable: engineAvailable)
    }

    private func labReview(_ candidates: [LabExercise], selection: LabSelection,
                           linked: Set<String>, engineAvailable: Bool) async throws -> LabSuggestion? {
        guard lab.current == nil else { return nil }
        for seed in candidates {
            try Task.checkCancellation()
            guard validForLab(seed), seed.source.collection.map(linked.contains) ?? true,
                  seed.line.board.smallEnding || engineAvailable else { continue }
            do { try await seed.checkTables() } catch { continue }
            try Task.checkCancellation()
            return LabSuggestion(exercise: seed, selection: selection, relatedTo: nil)
        }
        try Task.checkCancellation()
        return nil
    }

    func nextLab(using engine: LocalEngine, linked: Set<String> = [], at now: Date = .now) async throws -> LabExercise? {
        try await labJobs.nextLab(using: engine, linked: linked, at: now)
    }

    func saveStudy(_ study: LabStudy, metadata: LabMetadata? = nil, using engine: LocalEngine) async throws {
        try await labJobs.saveStudy(study, metadata: metadata, using: engine)
    }

    func saveLabPosition(_ item: LibraryGame, ply: Int, using engine: LocalEngine) async throws {
        try await labJobs.saveLabPosition(item, ply: ply, using: engine)
    }

    #if os(macOS)
    @discardableResult
    func scanLab(_ source: ReferenceSource, limit: Int = 128) async throws -> Bool {
        try await labJobs.scanLab(source, limit: limit)
    }
    #endif
}

/// Coordinate engine, table and collection work. Recheck the relevant source
/// or cursor before asking the library to publish a result.
@MainActor
private struct LabJobs {
    let library: Library

    /// Run behind the engine queue. Practice saves can proceed during a scan,
    /// but never overwrite a newer analysis, dispute or deletion.
    func refreshEndings(using tables: EndgameTables) async -> Int? {
        guard library.ready, library.busy == nil, library.analysisProblem == nil,
              !library.gameAnalysisActive, !Task.isCancelled else { return nil }
        let start = library.analysisChangeNumber
        let installation = tables.installationGeneration
        guard let changes = try? await tables.updates(games: library.games, analyses: library.analyses) else { return nil }
        let committed = await library.checkpoint {
            guard library.ready, library.analysisChangeNumber == start, tables.installationGeneration == installation,
                  library.busy == nil, library.analysisProblem == nil,
                  !library.gameAnalysisActive else { return [] }
            return changes
        }
        // publishAnalyses assigns one dictionary entry per changed game.
        let expected = start + changes.count
        guard !Task.isCancelled, changes.isEmpty || committed, library.analysisChangeNumber == expected,
              tables.installationGeneration == installation, library.analysisProblem == nil else { return nil }
        return expected
    }

    private func earlier(_ root: LabExercise, engine: LocalEngine) async throws -> LabExercise? {
        let end = root.line.moves.count
        for distance in [6,4,2] where distance <= end {
            try Task.checkCancellation()
            let line = root.line.prefix(end - distance)
            guard line.board.turn == root.side, line.key != root.line.key, line.board.labEnding,
                  line.board.legalMoves.count > 1, line.board.smallEnding || engine.url != nil else { continue }
            do {
                var seed = try await engine.labSeed(line, source: root.earlierSource(at: end - distance))
                seed.savedByPlayer = root.savedByPlayer
                seed.studyID = root.studyID
                seed.referenceLichessID = root.referenceLichessID
                if seed.goal == root.goal, library.validForLab(seed) { return seed }
            } catch LabError.noGoal { continue }
            catch LabError.invalid { continue }
        }
        return nil
    }

    func suggestLab(using engine: LocalEngine, linked: Set<String>, at now: Date) async throws -> LabSuggestion? {
        func available(_ seed: LabExercise) -> Bool {
            library.validForLab(seed) && (seed.source.collection.map(linked.contains) ?? true)
                && (seed.line.board.smallEnding || engine.url != nil)
        }
        if let due = try await library.dueLabReview(linked: linked, engineAvailable: engine.url != nil, at: now) {
            return due
        }
        let next = library.lab.cards.values.compactMap { card -> (LabExercise,LabPath)? in
            guard let path = card.path, path.stage != nil, path.available <= now, available(card.exercise) else { return nil }
            return (card.exercise, path)
        }.sorted { $0.1.available < $1.1.available }
        for (root, path) in next {
            try Task.checkCancellation()
            switch path.stage {
            case .leadIn, .defense:
                if path.stage == .leadIn, let seed = try await earlier(root, engine: engine) {
                    return LabSuggestion(exercise: seed, selection: .leadIn, relatedTo: root.key)
                }
                return LabSuggestion(exercise: root, selection: .defense, relatedTo: root.key)
            case .unfamiliar:
                guard root.technique != nil else { continue }
                var probes = try await EndgameTables.shared.unseenStudies()
                probes += (library.lab.catalog?.entries ?? []).filter { $0.heldBack && available($0.seed) }.map(\.seed)
                if let seed = library.unfamiliar(for: root, from: probes) {
                    return LabSuggestion(exercise: seed, selection: .unfamiliar, relatedTo: root.key)
                }
            default: continue
            }
        }
        guard let seed = try await nextLab(using: engine, linked: linked, at: now) else { return nil }
        return LabSuggestion(exercise: seed, selection: .fresh, relatedTo: nil)
    }

    func nextLab(using engine: LocalEngine, linked: Set<String>, at now: Date) async throws -> LabExercise? {
        var starters: [LabExercise] = []
        do {
            starters = try await EndgameTables.shared.starters(games: library.games, practice: library.practice,
                                                               analyses: library.analyses)
        } catch LabError.unavailable {
            if engine.url == nil { throw LabError.unavailable }
        }
        let seen = library.lab.seenPositions
        let saved = library.lab.positions(linked: linked).flatMap(\.choices).filter {
            library.validForLab($0) && ($0.line.board.smallEnding ? !starters.isEmpty : engine.url != nil)
        }
        starters.insert(contentsOf: saved, at: 0)
        if let personal = starters.first(where: {
            $0.source.gameID != nil && !seen.contains($0.line.key) && library.validForLab($0)
        }) {
            return personal
        }
        if engine.url != nil {
            let candidates = try await LabCandidate.personal(in: library.games, analyses: library.analyses,
                                                             practice: library.practice, at: now)
            for candidate in candidates.prefix(3) {
                try Task.checkCancellation()
                do {
                    let seed = try await engine.labSeed(candidate.line, source: candidate.source)
                    if library.validForLab(seed) { return seed }
                } catch LabError.noGoal {
                    try Task.checkCancellation()
                    library.edit { $0.editLab { book in
                        if book.catalog == nil { book.catalog = LabCatalog() }
                        var later = book.catalog?.deferred?.filter { $0.value > now } ?? [:]
                        later[candidate.source] = now.addingTimeInterval(86_400)
                        book.catalog?.deferred = later
                    } }
                }
            }
        }
        let scheduled = Set(library.lab.cards.values.map { $0.exercise.line.key })
        var queued = Set<String>()
        let choices = starters.filter { !scheduled.contains($0.line.key) && queued.insert($0.line.key).inserted }
        return library.chooseLab(choices)
    }

    func saveStudy(_ study: LabStudy, metadata: LabMetadata?, using engine: LocalEngine) async throws {
        let details = try metadata?.checked()
        var seed = try await engine.labSeed(study.line, source: study.source)
        try Task.checkCancellation()
        seed.savedByPlayer = true
        if library.lab.catalog?.entries.contains(where: { $0.matches(seed, original: study.original) }) == true {
            throw StorageError("This study is already saved. Open its details to edit it.")
        }
        guard library.edit({ $0.editLab { $0.insert(seed, original: study.original, metadata: details) } })
        else { throw LabError.unavailable }
    }

    func saveLabPosition(_ item: LibraryGame, ply: Int, using engine: LocalEngine) async throws {
        guard item.game.positions.indices.contains(ply), item.game.positions[ply].turn == item.side,
              item.game.positions[ply].labEnding else { throw LabError.invalid }
        let line = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(ply)))
        var seed = try await engine.labSeed(line, source: .personal(item.id, ply))
        try Task.checkCancellation()
        seed.savedByPlayer = true
        guard library.games.contains(where: { $0.id == item.id && $0.side == item.side }),
              library.analyses[item.id]?.disputed(ply) != true else { throw LabError.changed }
        guard library.edit({ $0.editLab { $0.insert(seed) } }) else { throw LabError.unavailable }
    }

    #if os(macOS)
    // The cursor and all accepted prefixes commit together. A reconnect with a
    // different digest always gets its own cursor and can never replace a source.
    func scanLab(_ source: ReferenceSource, limit: Int) async throws -> Bool {
        let previous = library.lab.scan(source.id)
        guard !source.isArchive, !previous.complete, (1...512).contains(limit) else { return false }
        let seen = library.lab.seenPositions
        let queued = (library.lab.catalog?.entries ?? []).filter {
            $0.seed.source.collection == source.id && !seen.contains($0.seed.line.key)
        }
        let capacity = 16 - queued.count
        guard capacity > 0 else { return false }
        let rows = try await source.chunk(after: previous.cursor, limit: limit)
        let (progress, positions) = try await EndgameTables.shared.scanRows(rows, digest: source.id,
                                                                           from: previous, capacity: capacity)
        try Task.checkCancellation()
        try source.checkFile()
        guard previous == library.lab.scan(source.id) else { return false }
        var next = progress
        next.complete = next.cursor == source.maximumID || (rows.count < limit && progress.checked - previous.checked == rows.count)
        var catalog = library.lab.catalog ?? LabCatalog()
        catalog.scans[source.id] = next
        var reserve = !queued.contains(where: \.reserved)
        for seed in positions {
            // Keep the first suggestion playable. Hold a different board back for transfer.
            let hold = reserve && catalog.entries.contains { $0.seed.source.collection == source.id }
                && !seen.contains(seed.line.key) && !catalog.entries.contains { $0.seed.line.key == seed.line.key }
            catalog.add(seed, reserve: hold)
            if hold { reserve = false }
        }
        guard library.edit({ $0.editLab { $0.catalog = catalog } }) else { throw LabError.unavailable }
        return true
    }
    #endif
}
