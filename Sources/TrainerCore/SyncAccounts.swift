import Foundation

/// One SQLite snapshot. Deletion keys and provider throttles outlive the
/// account that received them. Cursors and permission belong to one name.
struct SyncAccounts: Codable, Sendable {
    private var version = 1
    var chess = [SyncState]()
    var lichess = [LichessState]()
    var deleted = Set<String>()
    var chessRetry: Date?
    var lichessRetry: Date?
    var retainedAccountHistory = false

    /// Bridge the original single-account API and its on-disk representation.
    var primary: SyncState {
        get {
            var state = chess.first ?? SyncState()
            state.lichess = lichess.first
            state.lichessExportRetry = lichessRetry
            state.deleted = deleted
            return state
        }
        set {
            var account = newValue
            deleted = account.deleted
            lichessRetry = account.lichessExportRetry
            lichess.replaceSubrange(lichess.indices.prefix(1), with: [account.lichess].compactMap { $0 })
            account.lichess = nil
            account.lichessExportRetry = nil
            account.deleted.removeAll()
            chess.replaceSubrange(chess.indices.prefix(1), with: account.username == nil ? [] : [account])
        }
    }

    func encoded() throws -> Data {
        // Keep single-profile libraries readable by existing builds. Once
        // that would lose settings or reject retained games, use an envelope
        // that those readers will treat as protected sync settings.
        if chess.count <= 1, lichess.count <= 1, lichess.first?.offlineOnly != true,
           !retainedAccountHistory, chessRetry == nil {
            return try JSONEncoder().encode(primary)
        }
        return try JSONEncoder().encode(self)
    }

    static func read(_ bytes: Data) throws -> Self {
        let decoder = JSONDecoder()
        var accounts = Self()
        if let legacy = try? decoder.decode(SyncState.self, from: bytes) {
            accounts.primary = legacy
        } else {
            accounts = try decoder.decode(Self.self, from: bytes)
        }
        let names = accounts.chess.compactMap(\.username)
        guard accounts.version == 1, Set(names).count == accounts.chess.count,
              names.allSatisfy({ ChessSync.username($0) == $0 }),
              Set(accounts.lichess.map(\.username)).count == accounts.lichess.count,
              accounts.lichess.allSatisfy({ LichessSync.username($0.username) == $0.username &&
                  (!$0.connected || $0.cutoff != nil) })
        else { throw SyncFailure.invalid }
        return accounts
    }

    var chessRetryAfter: Date? {
        let deadlines = chess.compactMap { $0.failure == .limited ? $0.nextCheck : nil }
        return (deadlines + [chessRetry].compactMap { $0 }).max()
    }

    var lichessRetryAfter: Date? {
        let deadlines = lichess.compactMap { $0.failure == .limited ? $0.nextCheck : nil }
        return (deadlines + [lichessRetry].compactMap { $0 }).max()
    }
}

extension Library {
    public internal(set) var syncState: SyncState {
        get { accounts.primary }
        set { accounts.primary = newValue }
    }

    public var chessAccounts: [SyncState] { accounts.chess }
    public var lichessAccounts: [LichessState] { accounts.lichess }
    public var lichessState: LichessState? { lichessAccounts.first }
    public var chessRetryAfter: Date? { accounts.chessRetryAfter }
    public var lichessRetryAfter: Date? { accounts.lichessRetryAfter }

    func shouldRefresh(manual: Bool, failure: SyncFailure?, next: Date?, now: Date) -> Bool {
        if let next, next > now, !manual || failure == .limited { return false }
        if !manual, let failure, ![.limited, .offline, .server].contains(failure) { return false }
        return true
    }

    /// An anonymous export or a response received after account removal
    /// still throttles the provider. No account or cursor gets recreated.
    func saveProviderDelay(_ reply: ArchiveResponse, lichess: Bool, now: Date) throws {
        let retry = now.addingTimeInterval(ChessSync.retrySeconds(reply.retryAfter, now: now))
        var state = accounts
        if lichess { state.lichessRetry = retry } else { state.chessRetry = retry }
        guard save(practice, state: state, providerDelayOnly: true) else { throw SyncFailure.storage }
    }

    @discardableResult
    public func addOfflineAccount(_ input: String, lichess: Bool) -> Bool {
        guard ready, !temporary else { return false }
        var next = accounts
        if lichess {
            guard let name = LichessSync.username(input), !next.lichess.contains(where: { $0.username == name }) else {
                return false
            }
            next.lichess.append(LichessState(username: name, cutoff: nil, connected: false))
        } else {
            guard let name = ChessSync.username(input), !next.chess.contains(where: { $0.username == name }) else {
                return false
            }
            var account = SyncState()
            account.username = name
            next.chess.append(account)
        }
        return save(practice, state: next)
    }

    @discardableResult
    public func addChessAccount(_ input: String, authorizationConfirmed: Bool, now: Date = .now) -> Bool {
        guard ready, !temporary, authorizationConfirmed, let name = ChessSync.username(input) else { return false }
        var next = accounts
        if let index = next.chess.firstIndex(where: { $0.username == name }) {
            guard !next.chess[index].authorized else { return false }
            next.chess[index].connect(name, at: now)
        } else {
            var account = SyncState()
            account.connect(name, at: now)
            next.chess.append(account)
        }
        return save(practice, state: next)
    }

    @discardableResult
    public func addLichessAccount(_ input: String, confirmed: Bool, now: Date = .now) -> Bool {
        guard confirmed, ready, !temporary, let name = LichessSync.username(input) else { return false }
        var next = accounts
        let index = next.lichess.firstIndex { $0.username == name } ?? next.lichess.endIndex
        if index == next.lichess.endIndex {
            next.lichess.append(.disconnected(name, at: now))
        }
        guard !next.lichess[index].connected else { return false }
        if next.lichess[index].offlineOnly { next.lichess[index] = .disconnected(name, at: now) }
        next.lichess[index].connected = true
        next.lichess[index].paused = false
        next.lichess[index].generation = UUID()
        return save(practice, state: next)
    }

    @discardableResult
    public func setAccountPaused(_ paused: Bool, username: String, lichess: Bool, disconnect: Bool = false) -> Bool {
        guard ready, !temporary else { return false }
        var next = accounts
        if lichess {
            guard let name = LichessSync.username(username),
                  let index = next.lichess.firstIndex(where: { $0.username == name && $0.connected }) else { return false }
            next.lichess[index].generation = UUID()
            next.lichess[index].paused = paused || disconnect
            next.lichess[index].connected = !disconnect
        } else {
            guard let name = ChessSync.username(username),
                  let index = next.chess.firstIndex(where: { $0.username == name && $0.connected }) else { return false }
            next.chess[index].setPaused(paused, disconnect: disconnect)
        }
        return save(practice, state: next)
    }

    @discardableResult
    public func removeAccount(username: String, lichess: Bool, deleteGames: Bool = false) -> Bool {
        guard ready, !temporary, let name = lichess ? LichessSync.username(username) : ChessSync.username(username)
        else { return false }
        var next = accounts
        if lichess {
            guard let index = next.lichess.firstIndex(where: { $0.username == name }) else { return false }
            next.lichessRetry = lichessRetryAfter
            next.lichess.remove(at: index)
        } else {
            guard let index = next.chess.firstIndex(where: { $0.username == name }) else { return false }
            next.chessRetry = chessRetryAfter
            next.chess.remove(at: index)
        }
        if deleteGames { return deleteSyncedGames(username: name, lichess: lichess, state: next) }
        // In the old format a Lichess link relied on the single account for
        // validating its side. Preserve that evidence before forgetting it.
        var retained = [LibraryGame]()
        for item in games where item.syncedFromLichess == lichess && item.syncedBy(name) {
            next.retainedAccountHistory = true
            guard lichess, item.game.sync?.username == nil else { continue }
            var game = item.game
            game.sync?.username = name
            retained.append(LibraryGame(game: game, side: item.side, imported: item.imported))
        }
        guard save(practice, updating: retained, state: next) else { return false }
        if !retained.isEmpty {
            let byID = retained.indexed
            games = games.map { byID[$0.id] ?? $0 }
        }
        return true
    }
}
