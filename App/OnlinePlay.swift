import Foundation
import Observation
import TrainerCore

/// All provider calls are isolated from the engines and the training library.
/// Tests use synthetic streams and never issue an authenticated request.
protocol OnlineService: Sendable {
    func account() async throws -> String
    func playing() async throws -> [String]
    func stillPlaying(_ id: String) async throws -> Bool
    func seek(_ clock: LichessRapid, rated: Bool) async throws
    func starts(onConnected: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error>
    func game(_ id: String) -> AsyncThrowingStream<LichessBoardUpdate, Error>
    func move(_ uci: String, game id: String) async throws
    func resign(_ id: String) async throws
    func abort(_ id: String) async throws
}

extension LichessBoardClient: OnlineService {}

@MainActor @Observable final class OnlinePlay {
    enum Phase {
        case lobby, authorizing, restoring, signingOut, checking, searching, connecting, playing, interrupted, finished, legacyReturn
    }
    enum Save { case waiting, saving, saved, unavailable }

    // No credentials, sensor reports, clock history or in-progress moves in the ticket.
    private struct Ticket: Codable {
        let owner: String
        let id: String?
    }
    private static let legacyKey = "play.browserHandoff"
    private static let key = "play.unfinishedLichess"
    private static let loginKey = "play.savedLichessLogin"
    private static let origin = ContinuousClock.now
    static var now: Duration { origin.duration(to: .now) }
    private let defaults: UserDefaults
    private var ticket: Ticket? {
        didSet {
            if let ticket, let data = try? JSONEncoder().encode(ticket) { defaults.set(data, forKey: Self.key) }
            else { defaults.removeObject(forKey: Self.key) }
        }
    }
    let sensor = OnlineSensor()
    private let store: any LichessCredentialStore
    private let login: any LichessLogin
    private let makeClient: (String) -> any OnlineService
    private var triedRestore = false
    private var savedID: UUID? {
        didSet { defaults.set(savedID?.uuidString, forKey: Self.loginKey) }
    }
    var hasSavedLogin: Bool { savedID != nil }
    private(set) var loginWarning: String?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var service: (any OnlineService)?
    @ObservationIgnored private var channel: Task<Void, Never>?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    private var generation = UUID()
    private(set) var phase: Phase = .lobby
    private(set) var account: String?
    private(set) var game: OnlineGame?
    private(set) var chessnut = false
    private(set) var notice: String?
    private(set) var save: Save = .waiting
    var preset: LichessRapid? = .fifteen
    var customClock = LichessRapid.tenFive
    var clock: LichessRapid { preset ?? customClock }

    // Keep the previous increment when possible, otherwise select the nearest
    // rapid increment. Update both fields together so a seek is always valid.
    var customBase: Int {
        get { customClock.baseSeconds }
        set {
            let current = customClock.increment
            let options = LichessRapid.choices(for: newValue)
            if let closest = options.min(by: { abs($0.increment - current) < abs($1.increment - current) }) {
                customClock = closest
            }
        }
    }

    var rated = false
    var hideBoard = false
    var locked: Bool { phase != .lobby && phase != .finished }
    var canSearch: Bool { account != nil && phase == .lobby && (!chessnut || sensor.ready) }
    var gameID: String? { ticket?.id ?? game?.id }

    init(defaults: UserDefaults = .standard, store: any LichessCredentialStore = LichessKeychain(),
         login: any LichessLogin = LichessBoardLogin(),
         makeClient: @escaping (String) -> any OnlineService = { LichessBoardClient(token: $0) }) {
        self.defaults = defaults
        self.store = store
        self.login = login
        self.makeClient = makeClient
        savedID = defaults.string(forKey: Self.loginKey).flatMap(UUID.init(uuidString:))
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Ticket.self, from: data) {
            ticket = saved
            phase = .interrupted
            notice = "Sign back in with the same account to check the unfinished game."
        } else if defaults.bool(forKey: Self.legacyKey) {
            // Older builds could open a game externally. An upgrade cannot confirm it ended.
            phase = .legacyReturn
        }
    }

    private func cancelTasks() {
        generation = UUID()
        channel?.cancel()
        seeking?.cancel()
        sending?.cancel()
        channel = nil
        seeking = nil
        sending = nil
        sensor.suspend()
    }

    // Only Play and unfinished-game recovery may read Keychain. A failed
    // attempt remounts the lobby, so never retry automatically on appearance.
    func restoreIfNeeded() {
        if !triedRestore { retryRestore() }
    }

    func retryRestore() {
        guard let savedID, account == nil, phase == .lobby || phase == .interrupted else { return }
        triedRestore = true
        cancelTasks()
        phase = .restoring
        notice = nil
        let epoch = generation
        channel = Task {
            do {
                try Task.checkCancellation()
                let grant = try await store.load(savedID)
                guard epoch == generation else { return }
                guard let grant, grant.usable else {
                    fail(LichessBoardError.unauthorized)
                    return
                }
                authenticate(makeClient(grant.token), grant: grant, restoring: true)
            } catch {
                guard epoch == generation else { return }
                fail(error, message: "Couldn’t read your login from Keychain. Allow access and retry.")
            }
        }
    }

    func signIn() {
        guard account == nil, phase == .lobby || phase == .interrupted else { return }
        triedRestore = true
        cancelTasks()
        phase = .authorizing
        notice = nil
        let epoch = generation
        channel = Task {
            do {
                let grant = try await login.signIn()
                guard generation == epoch else { return }
                authenticate(makeClient(grant.token), grant: grant)
            } catch {
                guard generation == epoch else { return }
                fail(error, message: error is CancellationError ? "Sign-in cancelled." : "Couldn’t sign in to Lichess.")
            }
        }
    }

    func cancelLogin() {
        guard phase == .authorizing || phase == .restoring else { return }
        if phase == .authorizing { login.cancel() }
        fail(CancellationError(), message: "Sign-in cancelled.")
    }

    func authenticate(_ client: any OnlineService, grant: LichessGrant? = nil, restoring: Bool = false) {
        cancelTasks()
        let epoch = generation
        phase = restoring ? .restoring : .checking
        channel = Task {
            do {
                try Task.checkCancellation()
                let id = try await client.account()
                guard epoch == generation else { return }
                guard ticket == nil || ticket?.owner == id else {
                    fail(CancellationError(), message: "Use the account that started this game.")
                    return
                }
                loginWarning = nil
                if !restoring, let grant {
                    await remember(grant, epoch: epoch)
                    guard epoch == generation else { return }
                }
                token = grant?.token
                account = id
                service = client
                recover()
            } catch {
                guard epoch == generation else { return }
                fail(error, message: "Couldn’t reach Lichess. Check your connection and retry.")
            }
        }
    }

    // Publish the reference only after account validation and a completed
    // write. A stale completion can only delete its own unique item.
    private func remember(_ grant: LichessGrant, epoch: UUID) async {
        let id = UUID()
        do {
            try await store.save(grant, id: id)
            guard epoch == generation else {
                try? await store.remove(id)
                return
            }
            replaceSavedLogin(with: id)
        } catch {
            guard epoch == generation else { return }
            replaceSavedLogin(with: nil)
            loginWarning = "Keychain couldn’t save this login. You’re signed in until you quit."
        }
    }

    @discardableResult
    private func replaceSavedLogin(with id: UUID?) -> Task<Void, Never>? {
        let old = savedID
        savedID = id
        guard let old else { return nil }
        return Task {
            do { try await store.remove(old) }
            catch { loginWarning = "An old login may remain in Keychain. Search for “Lichess Play” in Keychain Access." }
        }
    }

    func signOut() {
        guard phase == .lobby else { return }
        cancelTasks()
        loginWarning = nil
        let removal = replaceSavedLogin(with: nil)
        account = nil
        service = nil
        sensor.disconnect()
        chessnut = false
        rated = false
        notice = nil
        let access = token
        self.token = nil
        let epoch = generation
        phase = .signingOut
        channel = Task {
            await removal?.value
            guard generation == epoch else { return }
            if let access {
                do { try await login.revoke(access) }
                catch {
                    guard generation == epoch else { return }
                    notice = "Signed out here. Remove the grant in Lichess account settings."
                }
            } else {
                notice = "Automatic sign-in is off. You can remove access in Lichess settings."
            }
            guard generation == epoch else { return }
            phase = .lobby
        }
    }

    /// A seek ending is not proof it was cancelled. Always reconcile with
    /// the authenticated account, including after a quit or a broken stream.
    func recover(afterSearch: Bool = false, message: String? = nil) {
        guard let service else { return }
        cancelTasks()
        phase = .checking
        notice = nil
        let epoch = generation
        channel = Task {
            do {
                if afterSearch { try await Task.sleep(for: .milliseconds(800)) }
                if let id = ticket?.id {
                    let active = try await service.stillPlaying(id)
                    guard generation == epoch else { return }
                    if active {
                        follow(id)
                        return
                    }
                }
                let ids = try await service.playing()
                guard epoch == generation else { return }
                if let id = ids.first { follow(id); return }
                let ended = ticket?.id != nil
                ticket = nil
                game = nil
                phase = .lobby
                notice = message ?? (ended ? "This game ended. Use Sync to fetch completed games." : nil)
                prepareBoard()
            } catch {
                guard epoch == generation else { return }
                fail(error)
            }
        }
    }

    func search() {
        guard canSearch, let service else { return }
        let clock = clock
        let rated = rated
        cancelTasks()
        phase = .checking
        notice = nil
        let epoch = generation
        channel = Task {
            do {
                let ids = try await service.playing()
                guard generation == epoch else { return }
                if let id = ids.first { follow(id); return }
                phase = .searching
                prepareBoard()
                let stream = service.starts { [weak self] in
                    Task { @MainActor in self?.postSeek(epoch, clock: clock, rated: rated) }
                }
                for try await gameID in stream {
                    guard epoch == generation else { return }
                    follow(gameID)
                    return
                }
                throw LichessBoardError.offline
            } catch {
                guard epoch == generation else { return }
                searchStopped(error)
            }
        }
    }

    private func postSeek(_ epoch: UUID, clock: LichessRapid, rated: Bool) {
        guard generation == epoch, phase == .searching, seeking == nil, let service, let account else { return }
        guard !chessnut || sensor.ready else {
            recover(afterSearch: true, message: "Match the starting position before searching.")
            return
        }
        // Nothing before this point can have created a game. An offline
        // preflight must never strand a player outside their local library.
        ticket = Ticket(owner: account, id: nil)
        seeking = Task {
            do {
                try Task.checkCancellation()
                try await service.seek(clock, rated: rated)
                // Pairing can close the seek before gameStart reaches us.
                try await Task.sleep(for: .seconds(1))
                guard generation == epoch else { return }
                recover(message: "No pairing found. You can search again.")
            } catch {
                guard epoch == generation else { return }
                searchStopped(error)
            }
        }
    }

    private func searchStopped(_ error: Error) {
        if let reason = error as? LichessBoardError, reason == .rateLimited || reason == .unauthorized {
            fail(error)
        } else {
            recover(afterSearch: true, message: "Search stopped. Check your connection and time control.")
        }
    }

    func cancelSearch() {
        if phase == .searching { recover(afterSearch: true, message: "Search cancelled.") }
    }

    private func follow(_ id: String, retry: Int = 0) {
        guard let service, let account else { return }
        cancelTasks()
        let epoch = generation
        phase = .connecting
        notice = retry > 0 ? "Reconnecting to Lichess…" : nil
        ticket = Ticket(owner: account, id: id)
        if game?.id != id { game = OnlineGame(id: id, account: account) }
        channel = Task {
            var attempts = retry
            do {
                if retry > 0 { try await Task.sleep(for: .seconds(retry)) }
                try Task.checkCancellation()
                var first = true
                for try await frame in service.game(id) {
                    guard epoch == generation, var current = game else { return }
                    guard !first || frame.whiteID != nil else { throw LichessBoardError.invalid }
                    let previous = current.moves.count
                    let lastStatus = current.update?.status
                    try current.receive(frame, at: Self.now)
                    game = current
                    if current.finished {
                        cancelTasks()
                        ticket = nil
                        notice = nil
                        phase = .finished
                        sensor.disconnect()
                        return
                    }
                    if first || previous != current.moves.count || lastStatus != frame.status {
                        if current.pending == nil {
                            sending?.cancel()
                            sending = nil
                        }
                        phase = .playing
                        notice = nil
                        prepareBoard()
                    }
                    if !first { attempts = 0 }
                    first = false
                }
                throw LichessBoardError.offline
            } catch {
                guard epoch == generation else { return }
                if (error as? LichessBoardError) == .offline, attempts < 3 {
                    follow(id, retry: attempts + 1)
                } else {
                    fail(error)
                }
            }
        }
    }

    func send(_ action: OnlineGame.Command) {
        guard phase == .playing, let service, var game else { return }
        if case .move(_, let input) = action {
            guard input == (chessnut ? .chessnut : .screen) else { return }
        }
        guard game.request(action) else { return }
        self.game = game
        sensor.suspend()
        let epoch = generation
        sending = Task {
            do {
                try Task.checkCancellation()
                switch action {
                case .move(let move, _): try await service.move(move.uci, game: game.id)
                case .resign: try await service.resign(game.id)
                case .abort: try await service.abort(game.id)
                }
                // A successful POST alone is insufficient. If the stream
                // stalls request a fresh snapshot, never resend the move.
                try await Task.sleep(for: .seconds(5))
                try Task.checkCancellation()
                guard generation == epoch, self.game?.pending == action else { return }
                follow(game.id)
            } catch {
                guard !Task.isCancelled, generation == epoch, self.game?.pending == action else { return }
                if let error = error as? LichessBoardError, error == .rejected || error == .offline {
                    follow(game.id, retry: 1)
                } else { fail(error) }
            }
        }
    }

    func setChessnut(_ on: Bool) {
        chessnut = on
        hideBoard = false
        if on { prepareBoard() } else { sensor.disconnect() }
    }

    private func prepareBoard() {
        guard chessnut else { return }
        guard let game else {
            sensor.match(Position(), last: nil, submit: nil)
            return
        }
        guard phase == .playing, game.pending == nil else { return }
        let epoch = generation
        let sendMove: (Move) -> Void = { [weak self] move in
            guard let self, self.generation == epoch, self.game?.moves.count == game.moves.count else { return }
            self.send(.move(move, .chessnut))
        }
        sensor.match(game.position, last: game.moves.last, submit: game.myTurn ? sendMove : nil)
    }

    func suspend() {
        if phase == .authorizing || phase == .restoring { cancelLogin() }
        if phase == .searching || phase == .playing || phase == .connecting || phase == .checking {
            fail(LichessBoardError.offline)
        }
        sensor.disconnect()
    }

    func confirmPreviousGameEnded() {
        guard phase == .legacyReturn else { return }
        defaults.removeObject(forKey: Self.legacyKey)
        phase = .lobby
    }

    func reset() {
        guard phase == .finished, save != .saving else { return }
        game = nil
        phase = .lobby
        notice = nil
        rated = false
        save = .waiting
        hideBoard = false
        prepareBoard()
    }

    var importingResult: Bool {
        phase == .finished && game?.result != nil && (save == .waiting || save == .saving)
    }

    func importFinished(into library: Library) async {
        guard phase == .finished, save != .saving, save != .saved, let game, let side = game.side,
              let result = game.result else { return }
        save = .saving
        do {
            try await library.importLichessBoardGame(id: game.id, username: game.account, side: side,
                                                     moves: game.moves, result: result, input: game.input)
            save = .saved
        } catch {
            save = .unavailable
        }
    }

    private func fail(_ error: Error, message: String? = nil) {
        cancelTasks()
        switch error as? LichessBoardError {
        case .unauthorized:
            if phase == .restoring || token != nil { replaceSavedLogin(with: nil) }
            service = nil
            token = nil
            account = nil
            notice = "Sign in again to continue."
        case .rateLimited: notice = "Lichess requested a pause. Wait at least one minute before retrying."
        case .unsupported: notice = "This game or account is unavailable for standard human board play."
        case .invalid: notice = "Lichess sent an unexpected update. Check the game before continuing."
        default: notice = message ?? "Connection interrupted. Your clock may still be running."
        }
        phase = ticket == nil ? .lobby : .interrupted
        if phase == .lobby { prepareBoard() }
    }
}
