import Foundation

// Review screens can expose a different board from the one that was practiced.
public enum LabScreen: String, Codable, Sendable { case review, history, source, reference, study }

struct LabView: Codable, Sendable, Equatable {
    let at: Date
    let screen: LabScreen
    let source: LabSource
    let run: UUID?
    let ply: Int
    let family: String
    let key: String
    let practiceKey: String?
}

struct LabBaseline: Codable, Sendable, Equatable {
    let run: UUID
    let at: Date
    let pool: MaterialPool
    let goal: LabOutcome
    let technique: String?
    let grader: String
    let version: Int
    var games: Set<String>
    var known: Set<String>
    var analyzed: Set<String>
}

extension LabBook {
    mutating func register(_ run: LabRun, games: [LibraryGame], analyses: [String:GameAnalysis], now: Date) {
        guard run.selection != .retry, !run.assisted,
              let id = run.seed.source.gameID, let item = games.first(where: { $0.id == id }), item.transferEligible,
              let grade = run.firstMiss ?? run.decisions.first,
              grade.kept(run.seed.goal) != nil, grade.submitted <= now else { return }
        let pool = MaterialPool(item)
        guard !(baselines ?? []).contains(where: {
            $0.pool == pool && $0.goal == run.seed.goal && $0.technique == run.seed.technique &&
                $0.grader == grade.evidence && $0.version == run.version
        }) else { return }
        let recent = games.filter { candidate in
            guard candidate.transferEligible, MaterialPool(candidate) == pool, candidate.imported <= now,
                  let end = candidate.game.finishedAt else { return false }
            return end <= now && end >= now.addingTimeInterval(-90 * 86400)
        }
        let ids = Set(recent.map(\.id))
        let anchor = LabBaseline(run: run.id, at: now, pool: pool, goal: run.seed.goal,
                                 technique: run.seed.technique, grader: grade.evidence, version: run.version,
                                 games: ids, known: Set(games.map(\.id)),
                                 analyzed: ids.filter { analyses[$0]?.results.isEmpty == false })
        baselines = (baselines ?? []) + [anchor]
    }
}

extension Practice {
    var labProtectedBoards: Set<String> {
        guard let run = lab.current else { return [] }
        return [run.seed.line.board.practiceKey, run.line.board.practiceKey]
    }
}

extension Exercise {
    func matchesAnyBoard(_ boards: Set<String>, in games: some GameLookup) -> Bool {
        // Sample positions have no game or source ply.
        guard !boards.isEmpty, let key = practiceKey(in: games) ?? Decision(self, library: games)?.position.practiceKey
        else { return false }
        return boards.contains(key)
    }
}

public extension Library {
    // A study title, notes or even a result count can cue a paused decision.
    // Include the rest of the set, which has already been selected for play.
    var hiddenLabBoards: Set<String> {
        var keys = practice.labProtectedBoards
        if case .study = practice.daily?.current, practice.daily?.studyAnswered == false,
           let key = practice.daily?.slot?.use.board { keys.insert(key) }
        if let slot = practice.daily?.slot, slot.kind == .reference {
            if let key = slot.use.board { keys.insert(key) }
            keys.formUnion(slot.protectedBoards ?? [])
        }
        if let set = practice.active {
            for exercise in set.items.dropFirst(set.cursor) {
                if let board = Decision(exercise, library: gamesByID)?.position {
                    keys.insert(board.practiceKey)
                    if exercise == set.current, let position = set.run?.position(from: board) {
                        keys.insert(position.practiceKey)
                    }
                }
            }
        }
        return keys
    }

    func canPreviewLab(_ board: Position) -> Bool {
        !hiddenLabBoards.contains(board.practiceKey)
    }

    @discardableResult
    func sawLabBoard(_ board: Position, source: LabSource, screen: LabScreen, ply: Int,
                     run: UUID? = nil, now: Date = .now) -> Bool {
        guard !Task.isCancelled, ply >= 0, screen != .study || canPreviewLab(board) else { return false }
        let key = board.referenceKey.base64EncodedString()
        if screen == .reference {
            guard board.smallEnding, lab.views?.contains(where: { $0.key == key }) != true else { return false }
        }
        let recent = lab.views?.last
        if recent?.key == key, recent?.run == run, recent?.screen == screen, recent?.ply == ply,
           recent?.source == source { return true }
        let view = LabView(at: now, screen: screen, source: source, run: run, ply: ply,
                           family: board.labFamily, key: key, practiceKey: board.practiceKey)
        return edit { $0.editLab { book in
            if book.views == nil { book.views = [] }
            book.views?.append(view)
        } }
    }

    func saveLabTime(_ id: UUID, seconds: Double) {
        guard seconds > 0, seconds.isFinite, lab.current?.id == id else { return }
        edit { $0.editLab { $0.current?.seconds += seconds } }
    }
}
