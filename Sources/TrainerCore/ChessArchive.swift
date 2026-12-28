import Foundation

extension LibraryGame {
    /// Check the original PGN rating before conversion so invalid values cannot become usable.
    func lichessRating(validPGNRange: ClosedRange<Int> = 1...Int.max) -> Int? {
        let key = side == .white ? "WhiteElo" : "BlackElo"
        guard let rating = game.tags[key].flatMap(Int.init), validPGNRange.contains(rating) else { return nil }
        return game.lichessEquivalent(of: rating)
    }
}

extension Game {
    /// Approximate the Lichess scale for ranking and sparring timing. Keep the original Elo for display.
    func lichessEquivalent(of rating: Int) -> Int {
        guard id.hasPrefix("chesscom-live-") else { return rating }
        let speed = self.speed ?? TimeUse.controlSeconds(self).map { clock in
            // Chess.com estimates the time available to each player over 40 moves.
            let seconds = clock.base + 40 * clock.increment
            if seconds < 180 { return "bullet" }
            return seconds < 600 ? "blitz" : "rapid"
        }
        switch speed {
        case "blitz": return Int((0.655 * Double(rating) + 770).rounded())
        case "rapid": return Int((0.74 * Double(rating) + 687).rounded())
        default: return rating
        }
    }
}

/// Metadata from a user-supplied monthly file. Never treat a file as authenticated.
/// Preserve the PGN separately so it goes through the same replay path on reopen.
struct ChessArchiveRecord: Codable, Equatable, Sendable {
    struct Player: Codable, Equatable {
        let username: String
        let result: String
    }

    let url: String
    let uuid: String?
    let white: Player
    let black: Player
    let rules: String
    let time_control: String
    let rated: Bool?
    let time_class: String?
    let end_time: Int
    let start_time: Int?
    let fen: String?
    let status: String?
    let game_status: String?

    var finish: Date { Date(timeIntervalSince1970: TimeInterval(end_time)) }

    private var result: String? {
        let losses = ["checkmated", "timeout", "resigned", "lose", "abandoned"]
        let draws = ["agreed", "repetition", "stalemate", "insufficient", "50move", "timevsinsufficient"]
        if white.result == "win", losses.contains(black.result) { return "1-0" }
        if black.result == "win", losses.contains(white.result) { return "0-1" }
        if draws.contains(white.result), white.result == black.result { return "1/2-1/2" }
        return nil
    }

    func validate(_ game: Game, now: Date) throws {
        guard rules == "chess", game.positions.first == Position(),
              [status, game_status].compactMap({ $0 }).allSatisfy({ ["finished", "completed", "ended", "final"].contains($0) }),
              let result, result == game.tags["Result"], let last = game.positions.last else {
            throw StorageError("Expected a completed standard game with matching results.")
        }
        // The public URL may be numeric while the PGN Link ends in the
        // archive's UUID. Require the right host, game kind and corroborating ID.
        let parts = game.id.split(separator: "-", maxSplits: 2)
        let number = url.split(separator: "/").last ?? ""
        guard parts.count == 3, parts[0] == "chesscom",
              (1...24).contains(number.count), number.allSatisfy({ $0.isASCII && $0.isNumber }),
              ["www.chess.com", "chess.com"].contains(where: {
                  url == "https://\($0)/game/\(parts[1])/\(number)"
              }),
              parts[2] == number || (uuid.flatMap(UUID.init(uuidString:))?.uuidString.lowercased() == String(parts[2])),
              ![white.username, black.username].contains(where: { $0.isEmpty || $0 == "?" }),
              white.username.caseInsensitiveCompare(black.username) != .orderedSame,
              game.tags["White"]?.caseInsensitiveCompare(white.username) == .orderedSame,
              game.tags["Black"]?.caseInsensitiveCompare(black.username) == .orderedSame,
              game.tags["TimeControl"] == time_control, !time_control.isEmpty else {
            throw StorageError("Game link, players or time control disagree with the PGN.")
        }
        let timesError = StorageError("Invalid or conflicting game times.")
        guard end_time > 0, finish <= now, start_time.map({ $0 > 0 && $0 <= end_time }) ?? true,
              game.pgnFinish == nil || game.pgnFinish == finish else { throw timesError }
        if let start = game.pgnStart {
            guard start <= finish else { throw timesError }
            if let start_time, start.timeIntervalSince1970 != Double(start_time) { throw timesError }
        }
        if let rated, let tag = game.tags["Rated"]?.lowercased(),
           !(rated ? ["yes", "true", "1"] : ["no", "false", "0"]).contains(tag) {
            throw StorageError("Rated status disagrees with the PGN.")
        }
        let terminal = last.legalMoves.isEmpty
        let mate = [white.result, black.result].contains("checkmated")
        guard mate == (terminal && last.inCheck), (white.result == "stalemate") == (terminal && !last.inCheck) else {
            throw StorageError("The reported ending disagrees with the final position.")
        }
        if let fen {
            guard let final = try? Position(fen: fen), final.practiceKey == last.practiceKey,
                  final.fen.split(separator: " ").suffix(2) == last.fen.split(separator: " ").suffix(2) else {
                throw StorageError("The final position disagrees with the PGN.")
            }
        }
    }
}

enum ChessArchive {
    private struct File: Decodable {
        enum Key: CodingKey { case games }
        enum Field: CodingKey { case pgn, rules }
        let report: PGNReport

        init(from decoder: Decoder) throws {
            var rows = try decoder.container(keyedBy: Key.self).nestedUnkeyedContainer(forKey: .games)
            var games = [Game]()
            var issues = [String]()
            var plies = 0
            let now = Date.now
            while !rows.isAtEnd {
                guard !Task.isCancelled else { throw CancellationError() }
                let index = rows.currentIndex + 1
                guard index <= 5_000, plies < 150_000 else {
                    issues.append("Stopped at record \(index). Split the remaining archive into smaller files.")
                    break
                }
                let row = try rows.superDecoder()
                do {
                    if decoder.userInfo[ChessArchive.standardOnlyKey] as? Bool == true,
                       let rules = try? row.container(keyedBy: Field.self).decode(String.self, forKey: .rules),
                       ["chess960", "bughouse", "kingofthehill", "threecheck", "crazyhouse", "oddschess"].contains(rules) {
                        continue
                    }
                    let metadata = try ChessArchiveRecord(from: row)
                    let pgn = try row.container(keyedBy: Field.self).decode(String.self, forKey: .pgn)
                    let parsed = PGN.parse(Data(pgn.utf8))
                    guard parsed.errors.isEmpty, parsed.games.count == 1, var game = parsed.games.first else {
                        throw StorageError("Expected one completed, legally replayable PGN.")
                    }
                    plies += game.moves.count
                    try metadata.validate(game, now: now)
                    game.archive = metadata
                    games.append(game)
                } catch let error as StorageError {
                    issues.append("Record \(index) — \(error.localizedDescription)")
                } catch {
                    issues.append("Record \(index) — Missing or malformed game fields.")
                }
            }
            report = PGNReport(games: games, errors: issues)
        }
    }

    private static let standardOnlyKey = CodingUserInfoKey(rawValue: "standardOnly")!
    static func parse(_ data: Data, standardOnly: Bool = false) throws -> PGNReport {
        guard data.count <= 16 * 1024 * 1024 else { throw StorageError("Choose an archive of 16 MB or less.") }
        let decoder = JSONDecoder()
        decoder.userInfo[standardOnlyKey] = standardOnly
        do { return try decoder.decode(File.self, from: data).report }
        catch is CancellationError { throw CancellationError() }
        catch { throw StorageError("Choose a Chess.com monthly JSON archive containing a games list.") }
    }
}
