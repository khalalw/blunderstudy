import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Library {
    #if os(macOS)
    /// One confirmed link supplies a game for file-style review. It does not
    /// establish account ownership, select a side or enable history sync.
    public func fetchLichessGame(id: String) async throws -> Game {
        try await fetchLichessGame(id: id, fetch: fetchCompletedGames)
    }
    #endif

    func fetchLichessGame(id: String, now fixed: Date? = nil, fetch: ArchiveFetch) async throws -> Game {
        guard ready, !temporary, busy == nil, pending == nil, lichessProgress == nil else { throw SyncFailure.storage }
        guard id.utf8.count == 8, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { throw SyncFailure.invalid }
        func current() throws {
            try Task.checkCancellation()
            guard busy == nil, pending == nil else { throw CancellationError() }
        }

        lichessProgress = "Fetching completed game…"
        defer { lichessProgress = nil }
        let endpoint = "https://lichess.org/game/export/\(id)?pgnInJson=true&clocks=true&opening=true&evals=false"
        var request = URLRequest(url: URL(string: endpoint)!, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await lichessExport(request, now: fixed, fetch: fetch, current: current)
        let game = try await LichessSync.singleGame(data, id: id, received: fixed ?? .now)
        try current()
        return game
    }

    /// Anonymous single-game requests share the provider delay with history
    /// sync, even when the user cancels while a 429 is in flight.
    func lichessExport(_ request: URLRequest, now fixed: Date?, fetch: ArchiveFetch,
                       current: () throws -> Void) async throws -> Data {
        try current()
        if let date = lichessRetryAfter, date > (fixed ?? .now) { throw SyncFailure.limited }
        var request = request
        request.setValue(blunderstudyUserAgent, forHTTPHeaderField: "User-Agent")
        let reply: ArchiveResponse
        do {
            reply = try await fetch(request)
        } catch {
            try current()
            if error is CancellationError { throw CancellationError() }
            throw error as? SyncFailure ?? .offline
        }
        if reply.status == 429 { try saveProviderDelay(reply, lichess: true, now: fixed ?? .now) }
        try current()
        switch reply.status {
        case 200:
            guard reply.data.count <= 1024 * 1024 else { throw SyncFailure.invalid }
            return reply.data
        case 401, 403: throw SyncFailure.denied
        case 404, 410: throw SyncFailure.missing
        case 429: throw SyncFailure.limited
        case 500...599: throw SyncFailure.server
        default: throw SyncFailure.invalid
        }
    }
}

extension LichessSync {
    fileprivate static func singleGame(_ data: Data, id: String, received: Date) async throws -> Game {
        struct Export: Decodable { let pgn: String }
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        guard let record = try? decoder.decode(LichessRecord.self, from: data), record.id == id,
              let export = try? decoder.decode(Export.self, from: data) else { throw SyncFailure.invalid }
        return try record.replay(export.pgn, received: received)
    }
}
