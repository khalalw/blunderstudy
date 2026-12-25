import Foundation
import Observation
import TrainerCore

protocol ExplorerClient: Sendable {
    func lookup(_ query: ExplorerQuery, token: String,
                update: @escaping @Sendable (ExplorerResult) async -> Void) async throws -> ExplorerResult
}

extension LichessExplorer: ExplorerClient {}

/// One owner across reference windows and source changes. A covered panel
/// cancels its operation, but retains the slot until the transport has stopped.
@MainActor @Observable final class ExplorerSession {
    private static let loginKey = "explorer.savedLichessLogin"
    private static let retryKey = "explorer.retryAfter"
    private let defaults: UserDefaults
    private let store: any LichessCredentialStore
    private let login: any LichessLogin
    private let client: any ExplorerClient
    private var savedID: UUID? {
        didSet { defaults.set(savedID?.uuidString, forKey: Self.loginKey) }
    }
    private var grant: LichessGrant?
    private var requestID = UUID()
    private var cache: [(query: ExplorerQuery, result: ExplorerResult, expires: Date)] = []
    private(set) var work: Task<Void, Never>?
    private(set) var query: ExplorerQuery?
    private(set) var result: ExplorerResult?
    private(set) var cached = false
    private(set) var notice: String?
    var connected: Bool { savedID != nil || grant != nil }

    init(defaults: UserDefaults = .standard, store: any LichessCredentialStore = LichessKeychain.explorer(),
         login: any LichessLogin = LichessBoardLogin(.explorer), client: any ExplorerClient = LichessExplorer()) {
        self.defaults = defaults
        self.store = store
        self.login = login
        self.client = client
        savedID = defaults.string(forKey: Self.loginKey).flatMap(UUID.init(uuidString:))
    }

    func cancel() {
        if let work {
            work.cancel()
            login.cancel()
        }
        clearResults()
    }

    private func clearResults() {
        requestID = UUID()
        query = nil
        result = nil
        cached = false
        notice = nil
    }

    func signIn(in library: Library) {
        guard !connected else { return }
        start(in: library) { [self] in
            let newGrant = try await login.signIn()
            try Task.checkCancellation()
            guard newGrant.usable else { throw ExplorerError.unauthorized }
            let id = UUID()
            do {
                try await store.save(newGrant, id: id)
            } catch {
                try Task.checkCancellation()
                grant = newGrant
                notice = "Keychain unavailable. Signed in for this session only."
                return
            }
            if Task.isCancelled {
                try? await store.remove(id)
                return
            }
            savedID = id
            grant = newGrant
        }
    }

    func signOut(in library: Library) {
        guard work == nil, connected else { return }
        let id = savedID, previous = grant
        forget()
        work = Task {
            defer { work = nil }
            var token = previous
            if let id {
                if token == nil { token = try? await store.load(id) }
                do { try await store.remove(id) }
                catch { notice = "Couldn’t remove the explorer login from Keychain." }
            }
            guard let token, token.usable, !Task.isCancelled else { return }
            do {
                try await request(in: library) { try await self.login.revoke(token.token) }
            } catch {
                if !Task.isCancelled {
                    notice = "Signed out here. Check authorized apps on Lichess to revoke explorer access."
                }
            }
        }
    }

    private func forget() {
        grant = nil
        savedID = nil
        cache.removeAll()
        clearResults()
    }

    func lookup(_ selection: ExplorerQuery, in library: Library) {
        guard connected, work == nil, library.showsOpeningNames else { return }
        clearResults()
        query = selection
        cache.removeAll { $0.expires <= .now }
        if let hit = cache.first(where: { $0.query == selection }) {
            cached = true
            result = hit.result
            return
        }
        start(in: library) { [self] in
            if grant == nil, let savedID {
                let restored = try await store.load(savedID)
                try Task.checkCancellation()
                grant = restored
            }
            guard let grant, grant.usable else { throw ExplorerError.unauthorized }
            let id = requestID
            let answer = try await client.lookup(selection, token: grant.token) { [weak self] partial in
                await self?.receive(partial, id: id)
            }
            try Task.checkCancellation()
            guard query == selection, library.showsOpeningNames else { return }
            result = answer
            // The Player stream ends with queue position zero. A positive
            // value still represents a waiting snapshot, even at EOF.
            guard (answer.queuePosition ?? 0) == 0 else { return }
            if cache.count >= 64 { cache.removeFirst() }
            cache.append((selection, answer, Date.now.addingTimeInterval(selection.source == .player ? 60 : 300)))
        }
    }

    private func receive(_ partial: ExplorerResult, id: UUID) {
        guard id == requestID, work?.isCancelled == false else { return }
        result = partial
    }

    private func start(in library: Library, operation: @escaping @MainActor () async throws -> Void) {
        guard work == nil, library.showsOpeningNames else { return }
        notice = nil
        work = Task {
            defer { work = nil }
            do {
                try await request(in: library, operation)
            } catch {
                guard !Task.isCancelled else { return }
                result = nil
                switch error {
                case is CancellationError: break
                case ExplorerError.unauthorized:
                    let id = savedID
                    forget()
                    notice = "Explorer access expired. Sign in again."
                    if let id { try? await store.remove(id) }
                case ExplorerError.limited(let until):
                    notice = "Lichess asked us to wait. Try again after \(until.formatted(date: .omitted, time: .standard))."
                case ExplorerError.denied:
                    notice = "Lichess denied this lookup. Check explorer access on Lichess."
                case ExplorerError.missing:
                    notice = "No player found. Check the Lichess username."
                case ExplorerError.invalid:
                    notice = "Lichess couldn’t provide valid results for this position."
                case ExplorerError.busy:
                    notice = "Wait for the current Lichess request to finish."
                case let failure as LichessAuthorization.Failure:
                    notice = failure.errorDescription
                default:
                    notice = "Explorer unavailable. Check your connection and try again."
                }
            }
        }
    }

    private func request(in library: Library, _ operation: @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        if let until = defaults.object(forKey: Self.retryKey) as? Date, until > .now {
            throw ExplorerError.limited(until)
        }
        do {
            try await library.withExplorerRequest {
                do { try await operation() }
                catch LichessAuthorization.Failure.limited { throw ExplorerError.limited(.now.addingTimeInterval(60)) }
            }
        } catch ExplorerError.limited(let until) {
            // A temporary or read-only recovery library cannot persist a cooldown.
            if library.temporary || (library.lichessRetryAfter ?? .distantPast) < until {
                defaults.set(until, forKey: Self.retryKey)
            }
            throw ExplorerError.limited(until)
        }
    }
}
