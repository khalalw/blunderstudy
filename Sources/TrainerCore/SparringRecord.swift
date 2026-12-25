import Foundation

public enum SparringEnding: Sendable, Equatable {
    case board
    case claimed(Move?)
    case resigned
    case flagged(BoardPerspective)
}

private let sparringEvent = "Blunderstudy Sparring"

private func flagResult(_ line: LabLine) -> String {
    let winner: BoardPerspective = line.board.turn == .white ? .black : .white
    guard line.canPossiblyMate(winner) else { return "1/2-1/2" }
    return winner == .white ? "1-0" : "0-1"
}

extension PGN {
    // Historical writers kept the session tag when the event name changed.
    // Require the full local header and one unambiguous session identifier.
    fileprivate static func localSparringID(_ tags: [String: String]) -> UUID? {
        let suffix = " Sparring"
        guard tags["Site"] == "Local", tags["Link"] == nil, let event = tags["Event"],
              event.hasSuffix(suffix), !event.dropLast(suffix.count).allSatisfy(\.isWhitespace) else { return nil }
        let names = tags.keys.filter { $0.hasSuffix("Sparring") }
        guard names.count == 1, let name = names.first, name != "Sparring",
              name != sparringTag || event == sparringEvent else { return nil }
        if name != sparringTag {
            guard let white = tags["White"], let black = tags["Black"],
                  white == "You" || black == "You",
                  ["Maia", "Stockfish"].contains(white == "You" ? black : white) else { return nil }
        }
        return tags[name].flatMap(UUID.init(uuidString:))
    }

    /// A first-turn flag has a real outcome but no legal move to write.
    static func firstTurnFlag(tags: [String: String], result: String, start: Position) -> Bool {
        guard localSparringID(tags) != nil,
              tags["Termination"] == "Time forfeit", tags["Result"] == result,
              tags["SparringFlagged"] == start.turn.rawValue.capitalized,
              let parts = tags["TimeControl"]?.split(separator: "+", omittingEmptySubsequences: false),
              parts.count == 2, let base = Int(parts[0]), let increment = Int(parts[1]),
              SparringTimeControl(base: base, increment: increment) != nil,
              let line = try? LabLine(start: start), line.ended == nil else { return false }
        // A FEN cannot prove the earlier visits. Check that the declared
        // repetition lies on a forced path with at least four 4-ply cycles.
        if let value = tags["SparringFivefoldIn"] {
            guard result == "1/2-1/2", let ply = Int(value), ply > 0 else { return false }
            let forced = line.forcedContinuation
            return forced.boards.indices.contains(ply) && forced.boards[ply].reversibleCount >= 16
                && flagResult(line) != result
        }
        return flagResult(line) == result
    }
}

public extension LibraryGame {
    // A user-supplied metadata tag cannot reclassify a provider game.
    fileprivate var sparringID: UUID? {
        guard game.id.hasPrefix("pgn-"), !synced, !game.fromArchive else { return nil }
        if let value = game.tags[PGN.sparringTag] { return UUID(uuidString: value) }
        return PGN.localSparringID(game.tags)
    }

    var isSparring: Bool { sparringID != nil }

    /// A private diagram stays local even if the rest of its header is missing
    /// or another writer appended a conflicting privacy marker.
    var requiresLocalAnalysis: Bool {
        game.tags.contains { name, value in
            name.lowercased().hasSuffix("localonly") &&
                value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yes"
        }
    }

    /// Validate the result against the full game history, including any repetitions
    /// before the chosen starting board. Only moves played in sparring enter the PGN.
    static func sparring(line: LabLine, plies: Int, side: BoardPerspective, opponent: String, level: Int,
                         coached: Bool, assisted: Bool, ending: SparringEnding, id: UUID,
                         started: Date, finished: Date,
                         control: SparringTimeControl? = nil, clocks: [Int] = [],
                         checkAlerts: Bool = false, localOnly: Bool = false) throws -> LibraryGame {
        let invalid = StorageError("This sparring game could not be verified as complete.")
        guard (0...2048).contains(plies), plies <= line.moves.count,
              plies > 0 || ending == .flagged(line.board.turn),
              started.timeIntervalSince1970.isFinite, finished.timeIntervalSince1970.isFinite, started <= finished,
              (opponent == "Maia" && (600...2400).contains(level)) ||
              (opponent == "Stockfish" && (0...20).contains(level)) else { throw invalid }

        let moves = line.moves.suffix(plies)
        let first = moves.startIndex
        let start = line.boards[first]
        guard line.prefix(first).ended == nil else { throw invalid }

        // Readings are the mover's post-increment balance, rounded up to
        // centiseconds. A legal move must precede the flag by a positive time.
        var readings: [String] = []
        if let control {
            guard !coached, !assisted, clocks.count == plies else { throw invalid }
            let added = control.increment * 100
            for (i, time) in clocks.enumerated() {
                let before = i < 2 ? control.base * 100 : clocks[i - 2]
                guard time > added, time <= before + added else { throw invalid }
                readings.append(String(format: "%d:%02d:%02d.%02d", time / 360000,
                                       time / 6000 % 60, time / 100 % 60, time % 100))
            }
        } else if !clocks.isEmpty { throw invalid }

        let result: String
        let termination: String
        var claim: Move?
        switch ending {
        case .board:
            guard let outcome = line.ended else { throw invalid }
            if outcome == .loss {
                result = line.board.turn == .white ? "0-1" : "1-0"
                termination = "Checkmate"
            } else {
                guard outcome == .draw else { throw invalid }
                result = "1/2-1/2"
                termination = line.board.legalMoves.isEmpty ? "Stalemate" : "Draw"
            }
        case .claimed(let intended):
            guard line.ended == nil, line.board.turn == side,
                  intended.map({ line.intendedClaims.contains($0) }) ?? line.claimable else { throw invalid }
            result = "1/2-1/2"
            termination = "Draw claimed"
            claim = intended
        case .resigned:
            guard line.ended == nil, moves.indices.contains(where: { line.boards[$0].turn == side })
            else { throw invalid }
            result = side == .white ? "0-1" : "1-0"
            termination = "Resignation"
        case .flagged(let loser):
            guard control != nil, line.ended == nil, line.board.turn == loser else { throw invalid }
            result = flagResult(line)
            termination = "Time forfeit"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        let begin = formatter.string(from: started).split(separator: " ")
        let end = formatter.string(from: finished).split(separator: " ")
        guard begin.count == 2, end.count == 2 else { throw invalid }

        // All tag values are controlled here. Never carry over source names,
        // links, ratings, comments or the original game's identifier.
        var header = """
        [Event "\(sparringEvent)"]
        [Site "Local"]
        [Date "\(begin[0])"]
        [Round "-"]
        [White "\(side == .white ? "You" : opponent)"]
        [Black "\(side == .black ? "You" : opponent)"]
        [Result "\(result)"]
        [WhiteType "\(side == .white ? "human" : "program")"]
        [BlackType "\(side == .black ? "human" : "program")"]
        [Rated "No"]
        [TimeControl "\(control.map { "\($0.base)+\($0.increment)" } ?? "-")"]
        [UTCDate "\(begin[0])"]
        [UTCTime "\(begin[1])"]
        [EndDate "\(end[0])"]
        [EndTime "\(end[1])"]
        [Timezone "UTC"]
        [Termination "\(termination)"]
        [\(PGN.sparringTag) "\(id.uuidString)"]
        [SparringLevel "\(level)"]
        [SparringCoached "\(coached ? "yes" : "no")"]
        [SparringCheckAlerts "\(checkAlerts ? "yes" : "no")"]
        [SparringAssisted "\(assisted ? "yes" : "no")"]
        """
        if localOnly { header += "\n[\(PGN.privacyTag) \"yes\"]" }
        if start.fen != Position().fen {
            header += "\n[SetUp \"1\"]\n[FEN \"\(start.fen)\"]"
        }
        if let claim { header += "\n[ClaimBy \"\(claim.uci)\"]" }
        if case .flagged(let loser) = ending {
            header += "\n[SparringFlagged \"\(loser.rawValue.capitalized)\"]"
            // A first-turn draw may depend on repetitions before Spar from here.
            // Save only the distance to the automatic draw, never the source line.
            if plies == 0, first > 0, result == "1/2-1/2", flagResult(try LabLine(start: start)) != result {
                let distance = line.forcedContinuation.moves.count - first
                header += "\n[SparringFivefoldIn \"\(distance)\"]"
            }
        }

        let san = moves.indices.map { ply in
            let board = line.boards[ply]
            let prefix = board.turn == .white ? "\(board.fullmoveNumber). " :
                (ply == first ? "\(board.fullmoveNumber)... " : "")
            let clock = control == nil ? "" : " {[%clk \(readings[ply - first])]}"
            return prefix + line.notation(ply) + clock
        }
        let text = (san + [result]).joined(separator: " ")
        let report = PGN.parse(Data("\(header)\n\n\(text)\n".utf8))
        guard report.errors.isEmpty, report.games.count == 1, let game = report.games.first,
              game.startedAt != nil, game.finishedAt != nil, game.moves.elementsEqual(moves),
              game.clocks.compactMap({ $0 }) == readings,
              game.positions.elementsEqual(line.boards[first...]) else { throw invalid }
        return LibraryGame(game: game, side: side, imported: finished)
    }
}

public extension Library {
    /// Saving twice is harmless. A different result or line under the same
    /// session UUID must never silently replace an already recorded game.
    func saveSparring(_ item: LibraryGame) throws {
        guard let id = item.sparringID, item.name(item.side) == "You",
              ["Maia", "Stockfish"].contains(item.opponent)
        else { throw SyncFailure.invalid }
        var saved = false
        for existing in games where existing.sparringID == id {
            guard !saved, existing.side == item.side, existing.game.raw == item.game.raw
            else { throw SyncFailure.conflict }
            saved = true
        }
        if saved { return }
        try merge([item], fromSync: false, analyze: true, state: syncState)
    }
}
