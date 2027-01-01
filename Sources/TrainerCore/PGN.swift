import Foundation

public struct Game: Identifiable, Sendable {
    public let id: String
    // Older builds fingerprinted UUID links and Lichess /game/ URLs. Keep those database keys for existing attempts.
    var legacyKey: String?
    var legacyFingerprint: String { Reader.fingerprint(raw) }
    public let raw: Data
    public let tags: [String: String]
    /// Derived once for the personal library. Never serialized into the PGN.
    public fileprivate(set) var openingName: String?
    /// The initial position is index zero. Each move adds one position.
    public let positions: [Position]
    public let phases: GamePhases
    public let moves: [Move]
    public let san: [String]
    /// Remaining clock text following each main-line move. Missing data stays nil.
    public let clocks: [String?]
    let pgnFinish: Date?
    var archive: ChessArchiveRecord?
    var sync: SyncLink?
    var metadata: ChessArchiveRecord? { sync?.archive ?? archive }
    var lichess: LichessRecord? { sync?.lichess }
    public var rated: Bool? { lichess?.rated ?? metadata?.rated }
    public var speed: String? { lichess?.speed ?? metadata?.time_class }
    public var fromArchive: Bool { archive != nil }
    /// Lichess records the last move, which can precede a resignation or flag.
    public var playedAt: Date? { lichess?.lastMove ?? finishedAt }
    public var finishedAt: Date? {
        if let lichess, ["mate", "stalemate"].contains(lichess.status) { return lichess.lastMove }
        return metadata?.finish ?? pgnFinish
    }

    public var replayClocks: [String?] {
        guard let lichess else { return clocks }
        guard let readings = lichess.moveClocks else { return Array(repeating: nil, count: moves.count) }
        return readings.map { value in
            String(format: "%d:%02d:%02d.%02d", value / 360000, value / 6000 % 60, value / 100 % 60, value % 100)
        }
    }
    public var startedAt: Date? {
        if let lichess { return lichess.start }
        if let start = metadata?.start_time { return Date(timeIntervalSince1970: TimeInterval(start)) }
        return pgnStart
    }
    /// Calendar day only. A diagram or import date cannot establish game order.
    var pgnDay: Date? {
        for key in ["UTCDate", "Date"] {
            if let day = tags[key], let date = Reader.utcDate(day, "00:00:00") { return date }
        }
        return nil
    }
    var pgnStart: Date? {
        guard let date = tags["UTCDate"], let time = tags["UTCTime"] else { return nil }
        return Reader.utcDate(date, time)
    }
}

public struct PGNReport: Sendable {
    public let games: [Game]
    public let errors: [String]
}

public enum PGN {
    public static let maximumBytes = 16 * 1024 * 1024
    static let studyTag = "Blunderstudy"
    static let sparringTag = "BlunderstudySparring"
    static let privacyTag = "BlunderstudyLocalOnly"

    /// Recognize game links without opening the URL. Existing game imports
    /// keep historical keys, including eight-letter routes that overlap site
    /// navigation. Those routes do not identify a game in independent PGNs.
    static func providerGameID(_ tags: [String: String], legacyKeys: Bool = false) -> String? {
        for tag in ["Link", "Site"] {
            guard let text = tags[tag], let url = URL(string: text),
                  ["https", "http"].contains(url.scheme?.lowercased()) else { continue }
            let parts = url.path.split(separator: "/")
            if ["chess.com", "www.chess.com"].contains(url.host?.lowercased()),
               parts.count == 3, parts[0] == "game", ["live", "daily"].contains(parts[1]),
               url.user == nil, url.password == nil, url.port == nil {
                if parts[2].count <= 24, parts[2].allSatisfy({ $0.isASCII && $0.isNumber }) {
                    return "chesscom-\(parts[1])-\(parts[2])"
                }
                if let uuid = UUID(uuidString: String(parts[2])) {
                    return "chesscom-\(parts[1])-\(uuid.uuidString.lowercased())"
                }
            }
            if url.host?.lowercased() == "lichess.org" {
                let route = parts.first == "game" ? parts.dropFirst() : parts[...]
                if let code = route.first, code.count == 8,
                   legacyKeys || parts.first == "game" || (code != "analysis" && code != "training"),
                   route.count == 1 || (route.count == 2 && ["white", "black"].contains(route.last ?? "")),
                   code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    return "lichess-\(code)"
                }
            }
        }
        return nil
    }

    /// Parse untrusted file contents off the main thread. The importer never
    /// follows URLs, loads files from tags or sends game data to an engine.
    public static func parse(_ data: Data) -> PGNReport {
        guard data.count <= maximumBytes else {
            return PGNReport(games: [], errors: ["Split this PGN into files of 16 MB or less."])
        }
        let cancelled = PGNReport(games: [], errors: ["Import canceled."])
        guard !Task.isCancelled else { return cancelled }
        var reader = Reader(bytes: Array(data))
        var games: [Game] = []
        var errors: [String] = []
        var plies = 0
        if reader.bytes.starts(with: [0xef, 0xbb, 0xbf]) { reader.index = 3 }
        reader.skipSpaces()
        var start = 0
        while reader.index < reader.bytes.count {
            if Task.isCancelled { return cancelled }
            let number = games.count + errors.count + 1
            guard number <= 5_000, plies < 150_000 else {
                errors.append("Import stopped before game \(number). Split the remaining games into smaller files.")
                break
            }
            do {
                var game = try reader.readGame(start: start)
                game.openingName = OpeningNames.last(in: game.positions, tags: game.tags)
                plies += game.moves.count
                games.append(game)
            } catch {
                if Task.isCancelled { return cancelled }
                errors.append("Game \(number) — \(error)")
                reader.recover(after: start)
            }
            start = reader.index
        }
        guard !Task.isCancelled else { return cancelled }
        if games.isEmpty && errors.isEmpty { errors.append("This file contains no games.") }
        return PGNReport(games: games, errors: errors)
    }
}

private struct Reader {
    private struct Invalid: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    let bytes: [UInt8]
    var index = 0
    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    @discardableResult private mutating func take(_ byte: UInt8) -> Bool {
        guard next == byte else { return false }
        index += 1
        return true
    }

    mutating func skipSpaces() {
        while let byte = next, [9, 10, 11, 12, 13, 32].contains(byte) {
            index += 1
            if index.isMultiple(of: 4096), Task.isCancelled { index = bytes.count; return }
        }
    }

    private mutating func skipLine() {
        while let byte = next, byte != 10, byte != 13 {
            index += 1
            if index.isMultiple(of: 4096), Task.isCancelled { index = bytes.count; return }
        }
        skipSpaces()
    }

    /// Resynchronize at the next header block. A bad record must neither
    /// invalidate previous games nor let its remaining moves through.
    mutating func recover(after start: Int) {
        index = start
        var sawBody = false
        var sawEvent = false
        while index < bytes.count {
            skipSpaces()
            let event = bytes[index...].starts(with: "[Event ".utf8)
            if next == 91 {
                if sawBody || (sawEvent && event) { return }
                sawEvent = sawEvent || event
            } else if index > start || !bytes.starts(with: [0xef, 0xbb, 0xbf]) {
                sawBody = true
            }
            skipLine()
        }
    }

    private func decode(_ slice: ArraySlice<UInt8>) -> String {
        if let utf8 = String(validating: slice, as: UTF8.self) { return utf8 }
        // Legacy PGN files may contain ISO-8859-1 names and comments.
        return String(slice.map { Character(UnicodeScalar($0)) })
    }

    private mutating func readTags() throws -> [String: String] {
        var tags: [String: String] = [:]
        while take(91) { // [
            skipSpaces()
            let start = index
            while let c = next, (65...90).contains(c) || (97...122).contains(c)
                || (48...57).contains(c) || c == 95 {
                index += 1
                guard index - start < 100 else { throw Invalid("Invalid PGN tag.") }
            }
            guard index > start, tags.count < 512 else {
                throw Invalid("Invalid PGN tag.")
            }
            let name = decode(bytes[start..<index])
            guard tags[name] == nil else { throw Invalid("Duplicate PGN tag.") }
            skipSpaces()
            guard take(34) else { throw Invalid("Expected a quoted tag value.") }
            var value: [UInt8] = []
            while let byte = next, byte != 34 {
                guard value.count < 16_384, byte >= 32 else { throw Invalid("Invalid PGN tag value.") }
                if take(92) { // backslash
                    guard next == 34 || next == 92 else { throw Invalid("Invalid tag escape.") }
                }
                value.append(bytes[index])
                index += 1
            }
            guard take(34) else { throw Invalid("Unclosed PGN tag.") }
            tags[name] = decode(value[...])
            skipSpaces()
            guard take(93) else { throw Invalid("Missing closing tag bracket.") }
            skipSpaces()
        }
        return tags
    }

    private mutating func annotation(readClock: Bool) throws -> String? {
        let start = index
        while let c = next, c != 125 {
            guard index - start < 262_144 else { throw Invalid("Comment too long.") }
            // A missing closing brace must not silently absorb another game's
            // headers and resume at that game's first clock annotation.
            if c == 91, index > start, bytes[index - 1] == 10 || bytes[index - 1] == 13,
               bytes[index...].starts(with: "[Event ".utf8) {
                throw Invalid("Unclosed comment before the next game.")
            }
            index += 1
        }
        guard take(125) else { throw Invalid("Unclosed comment.") }
        guard readClock else { return nil }
        let comment = decode(bytes[start..<(index - 1)])
        guard let prefix = comment.range(of: "[%clk "),
              let end = comment[prefix.upperBound...].firstIndex(of: "]") else { return nil }
        let value = comment[prefix.upperBound..<end].trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.utf8.count <= 32,
              value.allSatisfy({ "0123456789:.".contains($0) }) else { return nil }
        return value
    }

    private mutating func word() throws -> String {
        let start = index
        while let c = next, c > 32, ![36, 40, 41, 59, 91, 123, 125].contains(c) {
            guard index - start < 128 else { throw Invalid("Invalid move token.") }
            index += 1
        }
        guard index > start else { throw Invalid("Unexpected character in moves.") }
        let token = decode(bytes[start..<index])
        // Accept both spaced and joined move numbers, including 23...Qd8.
        let rest = token.drop(while: { $0.isNumber })
        if rest.first == "." { return String(rest.drop(while: { $0 == "." })) }
        return token
    }

    mutating func readGame(start: Int) throws -> Game {
        var positions = [Position](), moves = [Move](), san = [String]()
        let record = try readRecord(start: start, keepClocks: true) { initial, tokens in
            var position = initial
            positions.append(initial)
            for step in try initial.native.replay(tokens, uci: false) {
                position = Position(step.board)
                positions.append(position)
                moves.append(Move(step.move))
                san.append(step.notation)
            }
            return position
        }
        return Game(id: record.id, raw: record.raw, tags: record.tags, positions: positions, phases: GamePhases(positions),
                    moves: moves, san: san, clocks: record.clocks, pgnFinish: Self.finishDate(record.tags))
    }

    mutating func readReference(start: Int) throws -> ReferenceReplay {
        var packed = Data()
        let record = try readRecord(start: start, keepClocks: false) { initial, tokens in
            // A first-turn flag can be a valid record but has no moves to index.
            guard !tokens.isEmpty else { return initial }
            let replay = try ReferenceReplay.pack(tokens, from: initial)
            packed = replay.moves
            return replay.final
        }
        return ReferenceReplay(id: record.id, raw: record.raw, tags: record.tags, packed: packed)
    }

    private mutating func readRecord(start: Int, keepClocks: Bool,
                                     replay: (Position, [String]) throws -> Position) throws
        -> (id: String, raw: Data, tags: [String: String], clocks: [String?]) {
        while next == 37 || next == 59 { skipLine() }
        let tags = try readTags()
        let variant = tags["Variant"]?.lowercased() ?? "standard"
        guard ["standard", "chess", "normal", "from position"].contains(variant) else {
            throw Invalid("Only standard chess is supported.")
        }
        guard ["0", "1"].contains(tags["SetUp"] ?? "0"),
              (tags["SetUp"] != "1" && variant != "from position") || tags["FEN"] != nil,
              tags["SetUp"] != "0" || tags["FEN"] == nil else {
            throw Invalid("Inconsistent SetUp and FEN tags.")
        }
        for (key, status) in tags where ["status", "gamestatus", "termination"].contains(key.lowercased()) {
            guard Self.permitsCompletedGame(key: key, value: status) else {
                throw Invalid("Only completed games with a recognized final status can be imported.")
            }
        }
        var position: Position
        if let fen = tags["FEN"] {
            do { position = try Position(fen: fen) }
            catch { throw Invalid("Invalid starting FEN.") }
        } else {
            position = Position()
        }
        var tokens = [String]()
        var clocks: [String?] = []
        var depth = 0
        var result: String?
        while index < bytes.count {
            try Task.checkCancellation()
            let beforeSpace = index
            skipSpaces()
            guard let c = next else { break }
            if c == 91 { break } // Next game's tag roster
            if c == 59 || c == 37 { skipLine(); continue }
            if take(123) {
                if let clock = try annotation(readClock: depth == 0 && result == nil && !clocks.isEmpty) {
                    clocks[clocks.count - 1] = clock
                }
                continue
            }
            if result != nil {
                // Headerless games in a collection still require a line boundary.
                guard bytes[beforeSpace..<index].contains(where: { $0 == 10 || $0 == 13 }),
                      bytes[index...].starts(with: "1.".utf8) else {
                    throw Invalid("Unexpected text following the result.")
                }
                break
            }
            if take(40) {
                depth += 1
                guard depth <= 64 else { throw Invalid("Too many nested variations.") }
                continue
            }
            if take(41) {
                depth -= 1
                guard depth >= 0 else { throw Invalid("Unexpected variation terminator.") }
                continue
            }
            if take(36) {
                let nag = index
                while let d = next, (48...57).contains(d) {
                    index += 1
                    if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                }
                guard index > nag else { throw Invalid("Invalid annotation glyph.") }
                continue
            }
            var token = try word()
            if depth > 0 || token.isEmpty { continue }
            if token == "*" { throw Invalid("Only completed games can be imported.") }
            if ["1-0", "0-1", "1/2-1/2"].contains(token) {
                result = token
                continue
            }
            while token.last == "!" || token.last == "?" { token.removeLast() }
            if token.isEmpty || token == "e.p." { continue }
            guard tokens.count < 2_048 else { throw Invalid("Too many moves.") }
            tokens.append(token.replacingOccurrences(of: "0", with: "O"))
            if keepClocks { clocks.append(nil) }
        }
        try Task.checkCancellation()
        do {
            position = try replay(position, tokens)
        } catch let failure as RustBoard.InvalidPly {
            throw Invalid("Illegal or ambiguous move at ply \(failure.number).")
        }
        guard depth == 0 else { throw Invalid("Unclosed variation.") }
        guard let result, !tokens.isEmpty || PGN.firstTurnFlag(tags: tags, result: result, start: position)
        else { throw Invalid("Missing moves or final result.") }
        guard tags["Result"] == nil || tags["Result"] == result else {
            throw Invalid("Result tag and final result disagree.")
        }
        if position.legalMoves.isEmpty {
            let terminal = position.inCheck ? (position.turn == .white ? "0-1" : "1-0") : "1/2-1/2"
            guard result == terminal else { throw Invalid("Result conflicts with the final position.") }
        }
        let raw = Data(bytes[start..<index])
        var metadata = tags
        metadata["Result"] = result
        return (PGN.providerGameID(tags, legacyKeys: true) ?? Self.fingerprint(raw), raw, metadata, clocks)
    }

    private static func permitsCompletedGame(key: String, value: String) -> Bool {
        // Collapse separators so "in_progress", "in-progress" and "in progress" agree.
        let code = value.lowercased().filter { $0.isLetter || $0.isNumber }
        guard key.lowercased() == "termination" else {
            // Status codes are machine-readable. Unknown statuses need review.
            return ["finished", "completed", "ended", "final", "mate", "checkmate", "resign",
                    "resigned", "resignation", "stalemate", "draw", "drawn", "timeout", "outoftime",
                    "timeforfeit", "forfeit", "adjudicated"].contains(code)
        }
        // Termination can instead be a sentence, including a player's name.
        let nonterminal = ["abort", "unterminated", "ongoing", "inprogress", "unfinished", "incomplete",
                           "unplayed", "adjourn", "suspend", "postpon", "paused", "pending",
                           "interrupted", "notstarted", "notfinished", "cancelled", "canceled"]
        return !nonterminal.contains(where: code.contains)
            && !["", "created", "started", "nostart", "playing", "active", "live"].contains(code)
    }

    private static func finishDate(_ tags: [String: String]) -> Date? {
        // UTCDate and UTCTime ordinarily describe the start of a game.
        // A public game URL alone does not authenticate the export's timezone.
        let zones = tags.filter { $0.key.lowercased() == "timezone" }.values
        guard let date = tags["EndDate"], let time = tags["EndTime"], !zones.isEmpty,
              zones.allSatisfy({ ["UTC", "GMT"].contains($0.trimmingCharacters(in: .whitespaces).uppercased()) })
        else { return nil }
        return utcDate(date, time)
    }

    static func utcDate(_ date: String, _ time: String) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy.MM.dd HH:mm:ss"
        parser.isLenient = false
        let text = date + " " + time
        guard let instant = parser.date(from: text), parser.string(from: instant) == text else { return nil }
        return instant
    }

    static func fingerprint(_ raw: Data) -> String {
        // Stable FNV-1a fingerprint for local duplicate detection only.
        var hash: UInt64 = 14_695_981_039_346_656_037
        var end = raw.endIndex
        while end > 0, raw[end - 1] <= 32 { end -= 1 }
        for byte in raw[..<end] { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return "pgn-" + String(hash, radix: 16)
    }
}

#if os(macOS)
extension PGN {
    /// Reference files can be much larger than a personal import. Reuse the
    /// strict reader and carry one unfinished record across buffer boundaries.
    /// A rejected game still occupies its ordinal in the source.
    static func stream(read: () throws -> Data?, visit: (ReferenceReplay?) throws -> Void) throws {
        var pending = [UInt8]()
        var first = true
        while true {
            try Task.checkCancellation()
            let bytes = try read()
            let end = bytes?.isEmpty != false
            if let bytes { pending.append(contentsOf: bytes) }
            var reader = Reader(bytes: pending)
            if first && pending.starts(with: [0xef, 0xbb, 0xbf]) { reader.index = 3 }
            reader.skipSpaces()
            var start = 0
            while reader.index < pending.count {
                try Task.checkCancellation()
                let game: ReferenceReplay?
                do { game = try reader.readReference(start: start) }
                catch {
                    try Task.checkCancellation()
                    reader.recover(after: start)
                    game = nil
                }
                // Require another record boundary or actual EOF. In particular a
                // result at the end of a read may still have trailing garbage.
                if !end && reader.index == pending.count { break }
                guard reader.index > start else { throw StorageError("Cannot separate PGN records.") }
                try Task.checkCancellation()
                try visit(game)
                start = reader.index
                first = false
            }
            try Task.checkCancellation()
            if end { return }
            pending = Array(pending.dropFirst(start))
            guard pending.count <= 16 * 1024 * 1024 else {
                throw StorageError("A single reference PGN record exceeds 16 MB. Split the file and retry.")
            }
        }
    }
}
#endif
