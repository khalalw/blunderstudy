import Foundation

/// The independent file, when present, remains the primary record. Keep both PGNs
/// even if a provider adds notation or comments to a replay we already know.
struct SyncLink: Codable, Equatable, Sendable {
    let archive: ChessArchiveRecord?
    let raw: Data
    let received: Date
    var hasFile: Bool
    var lichess: LichessRecord? = nil
    var boardInput: LichessBoardInput? = nil
    var username: String? = nil
    // Usually the first player's export is the only source. A second,
    // matching export adds another owner without changing perspective.
    var owners: Set<String>? = nil

    func participant(_ side: BoardPerspective) -> String? {
        if let lichess {
            return side == .white ? lichess.players.white.user?.id : lichess.players.black.user?.id
        }
        return (side == .white ? archive?.white.username : archive?.black.username)?.lowercased()
    }

    func matches(_ game: Game, source: Game) throws {
        if let lichess {
            guard archive == nil, game.archive == nil, game.moves == source.moves else { throw SyncFailure.conflict }
            do { try lichess.validate(game, received: received) } catch { throw SyncFailure.conflict }
            return
        }
        guard let archive, source.id == game.id, game.moves == source.moves,
              game.positions.first == source.positions.first,
              game.archive?.rated == nil || game.archive?.rated == archive.rated,
              game.archive?.time_class == nil || game.archive?.time_class == archive.time_class,
              game.archive?.finish == nil || game.archive?.finish == archive.finish else {
            throw SyncFailure.conflict
        }
        do { try archive.validate(game, now: received) } catch { throw SyncFailure.conflict }
    }

    func validate(_ game: Game, primary: PGNReport) throws {
        // Use the original single-game parse, before applying a legacy key or
        // archive metadata. A merged file can have the same moves but different bytes.
        let report = primary.games.first?.raw == raw ? primary : PGN.parse(raw)
        guard report.errors.isEmpty, report.games.count == 1, let source = report.games.first,
              hasFile || (game.raw == raw && game.archive == archive) else { throw SyncFailure.conflict }
        if let lichess {
            try lichess.validate(source, received: received)
        } else {
            try archive?.validate(source, now: received)
        }
        try matches(game, source: source)
        if let owners {
            let players = Set([participant(.white), participant(.black)].compactMap { $0 })
            guard !owners.isEmpty, owners.isSubset(of: players) else { throw SyncFailure.conflict }
        }
    }
}

public extension LibraryGame {
    var synced: Bool { game.sync != nil }
    var syncedFromLichess: Bool { game.lichess != nil }
    var hasFile: Bool { game.sync?.hasFile ?? true }

    var syncUsername: String? { game.sync?.participant(side) }

    var syncUsernames: Set<String> {
        if let owners = game.sync?.owners { return owners }
        if let name = syncUsername { return [name] }
        return []
    }

    func syncedBy(_ username: String) -> Bool {
        game.sync?.owners?.contains(username.lowercased()) ?? (syncUsername == username.lowercased())
    }

    var automaticPractice: Bool {
        guard synced else { return true }
        return game.rated == true && (game.speed == "rapid" || game.speed == "blitz")
    }
}

extension Library {
    public func isDisputed(_ exercise: Exercise) -> Bool {
        guard let id = exercise.gameID, let ply = exercise.sourcePly else { return false }
        return analyses[id]?.disputed(ply) == true || (exercise.isPunishment && practice.pairDisputed(exercise))
    }

    func merge(_ incoming: [LibraryGame], fromSync: Bool, analyze: Bool, state: SyncState) throws {
        var snapshot = accounts
        snapshot.primary = state
        try merge(incoming, fromSync: fromSync, analyze: analyze, state: snapshot)
    }

    /// One batch, its checkpoint and any new analysis work share a single commit.
    func merge(_ incoming: [LibraryGame], fromSync: Bool, analyze: Bool, state: SyncAccounts) throws {
        finishPendingWrite()
        let existing = Dictionary(grouping: games, by: { $0.game.id })
        var added = [LibraryGame]()
        var updated = [String: LibraryGame]()
        var jobs = [GameAnalysis]()
        let batch = analyze ? analysisBatch : nil
        var seen = [String: LibraryGame]()
        for item in incoming {
            if fromSync && state.deleted.contains(item.game.id) { continue }
            if let other = seen.updateValue(item, forKey: item.id) {
                guard other.game.raw == item.game.raw, other.game.archive == item.game.archive,
                      other.game.lichess == item.game.lichess, other.side == item.side else { throw SyncFailure.conflict }
                continue
            }
            guard (existing[item.game.id]?.count ?? 0) <= 1 else { throw SyncFailure.conflict }
            let old = existing[item.game.id]?.first
            // Two tracked accounts may have played each other. Validate both
            // exports below and keep the first player's side and practice key.
            if let old, old.side != item.side, !fromSync || !old.synced { throw SyncFailure.conflict }
            var game = item.game
            var imported = item.imported
            if fromSync {
                guard game.archive != nil || game.lichess != nil else { throw SyncFailure.invalid }
                var link = game.sync ?? SyncLink(archive: game.archive, raw: game.raw, received: imported, hasFile: false)
                link.hasFile = old?.hasFile ?? false
                if link.lichess != nil { link.username = item.syncUsername }
                if let old {
                    try link.matches(old.game, source: game)
                    if let known = old.game.sync {
                        // A change to a PGN annotation or opening name leaves the first export intact.
                        guard known.archive == link.archive,
                              known.lichess?.agrees(with: link.lichess) ?? (link.lichess == nil && known.raw == game.raw)
                        else { throw SyncFailure.conflict }
                        guard let owner = link.participant(item.side), let original = old.syncUsername
                        else { throw SyncFailure.conflict }
                        let input = old.side == item.side && known.boardInput == nil ? link.boardInput : nil
                        if input != nil || !old.syncedBy(owner) {
                            var tagged = old.game
                            if let input { tagged.sync?.boardInput = input }
                            if !old.syncedBy(owner) {
                                tagged.sync?.owners = (known.owners ?? [original]).union([owner])
                                if known.lichess != nil { tagged.sync?.username = original }
                            }
                            updated[old.id] = LibraryGame(game: tagged, side: old.side, imported: old.imported)
                        }
                        continue
                    }
                    game = old.game
                    imported = old.imported
                }
                game.sync = link
            } else if let old {
                guard var link = old.game.sync, !link.hasFile else { throw SyncFailure.conflict }
                try link.matches(game, source: old.game)
                link.hasFile = true
                game.sync = link
                imported = old.imported
            }
            let merged = LibraryGame(game: game, side: item.side, imported: imported)
            if old == nil { added.append(merged) } else { updated[merged.id] = merged }
            if analyze {
                var job = analyses[merged.id] ?? GameAnalysis(merged)
                // Attaching a second source must not backfill a completed player-only job.
                let needsAnalysis = old == nil ? !game.moves.isEmpty : !job.pending(in: merged).isEmpty
                if job.state == .idle && needsAnalysis {
                    job.set(.queued, batch: batch)
                    jobs.append(job)
                }
            }
        }
        var next = practice
        for item in updated.values {
            if let old = gamesByID[item.id], old.transferEligible,
               !item.transferEligible || MaterialPool(item) != MaterialPool(old) {
                next.removeSkillGame(item.id)
            }
        }
        guard save(next, adding: added, jobs: jobs, updating: Array(updated.values), state: state)
        else { throw SyncFailure.storage }
        if !updated.isEmpty { games = games.map { updated[$0.id] ?? $0 } }
        games.insert(contentsOf: added, at: 0)
    }

    public func removeSyncedData(lichess: Bool = false) {
        if let name = lichess ? lichessState?.username : syncState.username {
            removeAccount(username: name, lichess: lichess, deleteGames: true)
        } else if !lichess {
            // Early Chess.com archives could precede an account binding.
            let names = Set(games.filter { !$0.syncedFromLichess }.compactMap(\.syncUsername))
            guard names.count == 1, let name = names.first else { return }
            _ = deleteSyncedGames(username: name, lichess: false, state: accounts)
        }
    }

    func deleteSyncedGames(username: String, lichess: Bool, state: SyncAccounts) -> Bool {
        func selected(_ item: LibraryGame) -> Bool {
            item.synced && item.syncedFromLichess == lichess && item.syncedBy(username)
        }
        var state = state
        var next = practice
        var deleted = Set<String>()
        var kept = [LibraryGame]()
        for item in games where selected(item) {
            if var owners = item.game.sync?.owners, owners.count > 1 {
                owners.remove(username)
                var game = item.game
                game.sync?.owners = owners
                state.retainedAccountHistory = true
                kept.append(LibraryGame(game: game, side: item.side, imported: item.imported))
            } else if item.hasFile {
                next.removeSkillGame(item.id)
                var file = item.game
                file.sync = nil
                kept.append(LibraryGame(game: file, side: item.side, imported: item.imported))
            } else {
                next.removeGame(item.id)
                deleted.insert(item.id)
            }
        }
        let replacements = kept.indexed
        let remaining = games.compactMap { deleted.contains($0.id) ? nil : replacements[$0.id] ?? $0 }
        next.pruneRepertoire(in: remaining)
        guard save(next, removing: Array(deleted), updating: kept, state: state) else { return false }
        games = remaining
        clearAnalysis(for: deleted)
        return true
    }
}
