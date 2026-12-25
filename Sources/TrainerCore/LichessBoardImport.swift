import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which inputs actually submitted moves here. An ordinary archive has no such evidence.
public enum LichessBoardInput: String, Codable, Sendable {
    case screen, chessnut, mixed
}

extension LibraryGame {
    public var lichessBoardInput: LichessBoardInput? { game.sync?.boardInput }
}

extension Library {
    #if os(macOS)
    /// Called only after a terminal server event. The stream is a cross-check,
    /// never the PGN or history record supplied to the analysis queue.
    @discardableResult
    public func importLichessBoardGame(id: String, username: String, side: BoardPerspective,
                                       moves: [Move], result: String, input: LichessBoardInput?) async throws -> LibraryGame {
        try await importLichessBoardGame(id: id, username: username, side: side, moves: moves, result: result,
                                          input: input, fetch: fetchCompletedGames)
    }
    #endif

    @discardableResult
    func importLichessBoardGame(id: String, username: String, side: BoardPerspective, moves: [Move],
                                result: String, input: LichessBoardInput?, now fixed: Date? = nil,
                                fetch: ArchiveFetch) async throws -> LibraryGame {
        var now: Date { fixed ?? .now }
        guard ready, !temporary, busy == nil, pending == nil, lichessProgress == nil else { throw SyncFailure.storage }
        guard let name = LichessSync.username(username), id.count == 8,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              !moves.isEmpty, ["1-0", "0-1", "1/2-1/2"].contains(result) else { throw SyncFailure.invalid }
        let gameID = "lichess-\(id)"
        let generation = lichessAccounts.first { $0.username == name }?.generation
        func current() throws {
            try Task.checkCancellation()
            guard lichessAccounts.first(where: { $0.username == name })?.generation == generation,
                  busy == nil, pending == nil else { throw CancellationError() }
            guard lichessAccounts.isEmpty || generation != nil, !accounts.deleted.contains(gameID),
                  !games.contains(where: { $0.game.id == gameID && $0.side != side })
            else { throw SyncFailure.conflict }
        }

        // By-ID export uses the same NDJSON representation as history sync.
        // Only the public ID goes into the body, never credentials or the move list.
        lichessProgress = "Saving completed game…"
        defer { lichessProgress = nil }
        let endpoint = "https://lichess.org/api/games/export/_ids?pgnInJson=true&clocks=true&opening=true&evals=false"
        var request = URLRequest(url: URL(string: endpoint)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data(id.utf8)
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        let data = try await lichessExport(request, now: fixed, fetch: fetch, current: current)
        guard data.split(separator: 10, maxSplits: 1).count == 1 else { throw SyncFailure.invalid }
        let page = try await LichessSync.parse(data, name: name, since: nil, until: Int64(now.timeIntervalSince1970 * 1000),
                                               now: now, limit: 2)
        try current()
        guard let item = page.items.first, item.game.id == gameID, item.side == side,
              item.game.moves == moves, item.game.tags["Result"] == result else { throw SyncFailure.invalid }

        // Preserve the existing identity and cursor without enabling history downloads.
        var state = accounts
        if state.lichess.isEmpty { state.lichess.append(.disconnected(name, at: now)) }
        state.lichessRetry = nil
        var game = item.game
        game.sync?.boardInput = input
        try merge([LibraryGame(game: game, side: side, imported: item.imported)], fromSync: true, analyze: true, state: state)
        guard let saved = games.first(where: { $0.game.id == gameID }) else { throw SyncFailure.storage }
        return saved
    }
}
