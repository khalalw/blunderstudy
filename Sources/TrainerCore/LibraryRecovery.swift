import Foundation

extension Practice {
    /// Only decoded records can be checked individually. Never generate a new
    /// empty practice head to work around a failed decode.
    mutating func isolateInvalid(in games: [String: LibraryGame], skipped: inout [String: Int]) {
        func note(_ category: String, _ count: Int) {
            if count > 0 { skipped[category, default: 0] += count }
        }
        var ids = Set<UUID>()
        let savedStudies = studies.count
        notebook?.removeAll { study in
            guard study.valid(in: study.gameID.flatMap { games[$0] }) else { return true }
            return !ids.insert(study.id).inserted
        }
        note("studies", savedStudies - studies.count)
        let savedCards = studyCards?.count ?? 0
        reconcileStudyCards(checking: games)
        note("study reviews", savedCards - (studyCards?.count ?? 0))
        note("training observations", measurements?.isolateInvalid(in: games) ?? 0)
        note("endgame records", labRecord?.isolateInvalid() ?? 0)

        ids.removeAll()
        let savedThoughts = thoughts.count
        thinkingHistory?.removeAll { !Self.validThought($0, in: games) || !ids.insert($0.id).inserted }
        note("thinking records", savedThoughts - thoughts.count)

        ids.removeAll()
        let savedAttempts = attempts.count
        attempts.removeAll { !Self.validAttempt($0, in: games) || !ids.insert($0.id).inserted }
        note("attempts", savedAttempts - attempts.count)
        note("skill baselines", isolateSkillBaselines(in: games))
        if !validThinkingSession(in: games) || !validSession(in: games) {
            active = nil
            note("active sessions", 1)
        }
    }
}

extension LabBook {
    mutating func isolateInvalid() -> Int {
        let before = history.count + cards.count + (catalog?.entries.count ?? 0) + (current == nil ? 0 : 1)
        var removed = Set<UUID>()
        if let run = current, !run.valid {
            removed.insert(run.id)
            current = nil
        }
        history.removeAll { run in
            guard !run.valid else { return false }
            removed.insert(run.id)
            return true
        }
        baselines?.removeAll { removed.contains($0.run) }
        cards = cards.filter { $0.key == $0.value.exercise.key && $0.value.exercise.valid }
        catalog?.entries.removeAll { !$0.seed.valid }
        return before - history.count - cards.count - (catalog?.entries.count ?? 0) - (current == nil ? 0 : 1)
    }
}
