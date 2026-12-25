import Foundation

/// A typed copy of the game export. The exact PGN lives alongside it in SyncLink.
struct LichessRecord: Codable, Equatable, Sendable {
    struct User: Codable, Equatable {
        let id: String
        let name: String
        let title: String?
    }

    struct Player: Codable, Equatable {
        let user: User?
        let aiLevel: Int?

        func matches(_ tag: String?) -> Bool {
            guard let tag else { return false }
            if let user {
                return aiLevel == nil && user.name.lowercased() == user.id &&
                    tag.lowercased() == user.id && ChessSync.username(user.id) == user.id
            }
            if let aiLevel { return tag == "lichess AI level \(aiLevel)" }
            return tag == "Anonymous"
        }
    }

    struct Players: Codable, Equatable {
        let white: Player
        let black: Player
    }

    struct Clock: Codable, Equatable {
        let initial: Int
        let increment: Int
    }

    let id: String
    let variant: String
    let rated: Bool
    let speed: String
    let players: Players
    let createdAt: Int64
    let lastMoveAt: Int64
    let status: String
    let winner: String?
    let clock: Clock?
    let daysPerTurn: Int?
    let clocks: [Int]?
    let moves: String
    var lastFen: String?

    /// The by-ID export and the history feed can differ in whether they
    /// supply a final FEN. Both exports must first pass legal replay.
    func agrees(with other: LichessRecord?) -> Bool {
        guard var other else { return false }
        if lastFen == nil || other.lastFen == nil { other.lastFen = lastFen }
        return self == other
    }

    var start: Date { Date(timeIntervalSince1970: Double(createdAt) / 1000) }
    var lastMove: Date { Date(timeIntervalSince1970: Double(lastMoveAt) / 1000) }
    var sites: [String] { ["https://lichess.org/\(id)", "https://lichess.org/game/\(id)"] }
    var humanPlayers: Bool {
        [players.white, players.black].allSatisfy { $0.user != nil && $0.user?.title != "BOT" }
    }

    func side(for username: String) throws -> BoardPerspective {
        let white = players.white.user?.id == username
        guard white != (players.black.user?.id == username) else { throw SyncFailure.invalid }
        return white ? .white : .black
    }

    private var control: String? {
        if let clock, clock.initial >= 0, clock.increment >= 0, daysPerTurn == nil {
            return "\(clock.initial)+\(clock.increment)"
        }
        guard speed == "correspondence", clock == nil else { return nil }
        return daysPerTurn.map { "\($0) day\($0 == 1 ? "" : "s") per move" } ?? "-"
    }

    /// Some endings include a final flag/resignation sample with no corresponding ply.
    var moveClocks: [Int]? {
        guard let clocks, let clock, (0...86400).contains(clock.initial),
              (0...86400).contains(clock.increment) else { return nil }
        let count = moves.split(separator: " ").count
        guard (count...count + 1).contains(clocks.count) else { return nil }
        var previous = [clock.initial * 100, clock.initial * 100]
        for (index, value) in clocks.prefix(count).enumerated() {
            let side = index % 2
            guard value >= 0, value <= previous[side] + 100 * clock.increment else { return nil }
            previous[side] = value
        }
        return Array(clocks.prefix(count))
    }

    private var finished: Bool {
        switch status {
        case "mate", "resign", "cheat": winner != nil
        case "stalemate", "draw", "insufficientMaterialClaim": winner == nil
        case "timeout", "outoftime": true // A flag with insufficient mating material can draw.
        default: false
        }
    }

    func replay(_ pgn: String, received: Date) throws -> Game {
        // Single-game exports can contain delayed moves from an active game.
        guard variant == "standard", finished else { throw SyncFailure.invalid }
        let raw = Data(pgn.utf8)
        let report = PGN.parse(raw)
        try Task.checkCancellation()
        guard report.errors.isEmpty, report.games.count == 1, let game = report.games.first,
              game.raw == raw, sites.contains(game.tags["Site"] ?? ""),
              game.pgnStart != nil else { throw SyncFailure.invalid }
        try validate(game, received: received)
        return game
    }

    func validate(_ game: Game, received: Date) throws {
        guard variant == "standard", finished, game.id == "lichess-\(id)", game.positions.first == Position(),
              game.tags["GameId"].map({ $0 == id }) ?? true,
              let site = game.tags["Site"], sites.contains(where: { [$0, $0 + "/white", $0 + "/black"].contains(site) }),
              players.white.matches(game.tags["White"]), players.black.matches(game.tags["Black"]),
              createdAt > 0, lastMoveAt >= createdAt, lastMove <= received,
              game.pgnStart.map({ $0.timeIntervalSince1970 == Double(createdAt / 1000) }) ?? true,
              game.pgnFinish.map({ $0.timeIntervalSince1970 == Double(lastMoveAt / 1000) }) ?? true,
              ["ultraBullet", "bullet", "blitz", "rapid", "classical", "correspondence"].contains(speed),
              let control, game.tags["TimeControl"] == control,
              game.san.joined(separator: " ") == moves, let last = game.positions.last else { throw SyncFailure.invalid }
        if let tag = game.tags["Rated"]?.lowercased(),
           !(rated ? ["yes", "true", "1"] : ["no", "false", "0"]).contains(tag) { throw SyncFailure.invalid }
        if let lastFen {
            guard let board = try? Position(fen: lastFen), board.practiceKey == last.practiceKey,
                  // Lichess exports position-only FENs with a placeholder fullmove number.
                  board.reversibleCount == last.reversibleCount
            else { throw SyncFailure.invalid }
        }
        let result: String
        switch winner {
        case "white": result = "1-0"
        case "black": result = "0-1"
        case nil: result = "1/2-1/2"
        default: throw SyncFailure.invalid
        }
        let terminal = last.legalMoves.isEmpty
        guard result == game.tags["Result"], (status == "mate") == (terminal && last.inCheck),
              (status == "stalemate") == (terminal && !last.inCheck) else { throw SyncFailure.invalid }
    }
}

extension LichessSync {
    struct Page {
        let items: [LibraryGame]
        let nextUntil: Int64?
    }

    /// Decode and legally replay off the UI actor before committing a page.
    static func parse(_ data: Data, name: String, since: Int64?, until: Int64, now: Date,
                      limit: Int) async throws -> Page {
        struct Header: Decodable {
            let createdAt: Int64
            let variant: String
            let status: String
            let pgn: String?
        }
        guard data.count <= 16 * 1024 * 1024, data.isEmpty || data.last == 10 else { throw SyncFailure.invalid }
        var items = [LibraryGame]()
        var oldest = until
        var count = 0, plies = 0
        let decoder = JSONDecoder()
        for line in data.split(separator: 10) {
            try Task.checkCancellation()
            if line.allSatisfy({ [9, 13, 32].contains($0) }) { continue }
            count += 1
            guard count <= limit, line.count <= 1024 * 1024,
                  let header = try? decoder.decode(Header.self, from: line),
                  header.createdAt > 0, header.createdAt >= (since ?? 0), header.createdAt <= oldest else {
                throw SyncFailure.invalid
            }
            oldest = header.createdAt
            guard header.variant == "standard", !["aborted", "noStart", "unknownFinish"].contains(header.status) else { continue }
            guard let pgn = header.pgn, let record = try? decoder.decode(LichessRecord.self, from: line) else {
                throw SyncFailure.invalid
            }
            var game = try record.replay(pgn, received: now)
            plies += game.moves.count
            guard plies <= 150_000 else { throw SyncFailure.invalid }
            game.sync = SyncLink(archive: nil, raw: game.raw, received: now, hasFile: false, lichess: record)
            items.append(LibraryGame(game: game, side: try record.side(for: name), imported: now))
        }
        // Repeat the boundary millisecond to avoid dropping equal creation times.
        let next = count == limit ? oldest + 1 : nil
        if let next, next >= until { throw SyncFailure.invalid }
        return Page(items: items, nextUntil: next)
    }
}
