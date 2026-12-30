import Foundation
import Testing
@testable import TrainerCore

struct SparringRecordTests {
    private let started = Date(timeIntervalSince1970: 1_735_689_590)
    private var finished: Date { started.addingTimeInterval(30) }

    private func line(_ moves: [String], start: Position = Position()) throws -> LabLine {
        var history = try LabLine(start: start)
        for move in moves { history.append(try #require(history.board.parse(move))) }
        return history
    }

    private func record(_ line: LabLine, _ ending: SparringEnding, plies: Int? = nil,
                        side: BoardPerspective = .white, opponent: String = "Maia",
                        level: Int = 1500, id: UUID = UUID(), control: SparringTimeControl? = nil,
                        clocks: [Int] = []) throws -> LibraryGame {
        try LibraryGame.sparring(line: line, plies: plies ?? line.moves.count, side: side, opponent: opponent,
                                 level: level, coached: false, assisted: false, ending: ending,
                                 id: id, started: started, finished: finished, control: control, clocks: clocks)
    }

    @Test func checkmateHasRealSideDatesAndNoSyntheticRating() throws {
        let history = try line(["f3", "e5", "g4", "Qh4#"])
        let item = try record(history, .board, side: .black)
        #expect(item.isSparring && !item.synced)
        #expect(item.side == .black && item.opponent == "Maia")
        #expect(item.name(.black) == "You")
        #expect(item.game.tags["WhiteType"] == "program")
        #expect(item.game.tags["Result"] == "0-1")
        #expect(item.game.tags["Termination"] == "Checkmate")
        #expect(item.game.tags["TimeControl"] == "-" && item.timeControl == "Untimed")
        #expect(item.game.clocks.allSatisfy { $0 == nil } && item.game.tags["SparringFlagged"] == nil)
        #expect(item.game.tags["SparringLevel"] == "1500")
        #expect(item.game.tags["SparringCoached"] == "no")
        #expect(item.game.tags["SparringAssisted"] == "no")
        #expect(item.game.tags["WhiteElo"] == nil && item.game.tags["BlackElo"] == nil)
        #expect(item.game.tags["FEN"] == nil && item.game.tags["SetUp"] == nil)
        #expect(item.game.startedAt == started && item.game.finishedAt == finished)
        let analyses = [item.id: try confirmedPracticeAnalysis(item, at: 3)]
        #expect(Practice().queue(personal: true, library: [item], minutes: 10, now: finished,
                                 analyses: analyses) == [.game(item.id, 3)])
        #expect(item.automaticPractice && !item.transferEligible)
        #expect(item.game.positions == history.boards)
        #expect(item.playerPlies == [1, 3])
    }

    @Test func timedBlackStartKeepsOnlySparringClocksIncludingTheLastIncrement() throws {
        let history = try line(["f3", "e5", "g4", "Qh4#"])
        let control = try #require(SparringTimeControl(base: 900, increment: 10))
        let item = try record(history, .board, plies: 3, side: .black, opponent: "Stockfish", level: 10,
                              control: control, clocks: [90_035, 90_999, 91_035])
        #expect(item.game.tags["TimeControl"] == "900+10" && item.timeControl == "15+10")
        #expect(item.game.tags["Termination"] == "Checkmate")
        #expect(item.game.replayClocks == ["0:15:00.35", "0:15:09.99", "0:15:10.35"])
        let pgn = String(decoding: item.game.raw, as: UTF8.self)
        #expect(pgn.contains("1... e5 {[%clk 0:15:00.35]} 2. g4 {[%clk 0:15:09.99]} Qh4# {[%clk 0:15:10.35]} 0-1"))
        #expect(item.game.positions.elementsEqual(history.boards.dropFirst()))
        #expect(item.isSparring && !item.transferEligible && item.sourceCategory == "Sparring")
    }

    @Test func firstTurnFlagsKeepSessionAndPrivacyTagsAcrossEventNames() throws {
        let id = UUID()
        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let item = try LibraryGame.sparring(line: line([]), plies: 0, side: .white, opponent: "Maia",
            level: 1500, coached: false, assisted: false, ending: .flagged(.white), id: id,
            started: started, finished: finished, control: control, localOnly: true)
        #expect(item.game.tags["Event"] == "Blunderstudy Sparring")
        let text = String(decoding: item.game.raw, as: UTF8.self)
        let archived = text.replacingOccurrences(of: "Blunderstudy Sparring", with: "Archive Edition Sparring")
            .replacingOccurrences(of: PGN.sparringTag, with: "OriginalSparring")
            .replacingOccurrences(of: PGN.privacyTag, with: "OriginalLocalOnly")
        let raw = Data(archived.utf8)
        let game = try #require(PGN.parse(raw).games.first)
        let copy = LibraryGame(game: game, side: .white, imported: finished)
        #expect(game.raw == raw && game.moves.isEmpty)
        #expect(game.tags["OriginalSparring"] == id.uuidString)
        #expect(copy.isSparring && copy.requiresLocalAnalysis && !copy.transferEligible)
        for invalid in [
            archived.replacingOccurrences(of: "Archive Edition Sparring", with: "Other event"),
            archived.replacingOccurrences(of: id.uuidString, with: "unknown"),
            archived.replacingOccurrences(of: "Maia", with: "Visitor"),
            "[Link \"https://lichess.org/abcdefgh\"]\n" + archived,
            "[SecondSparring \"\(UUID().uuidString)\"]\n" + archived
        ] {
            #expect(PGN.parse(Data(invalid.utf8)).games.isEmpty)
        }
        let unrelated = text.replacingOccurrences(of: "Blunderstudy Sparring", with: "Other event")
        #expect(PGN.parse(Data(unrelated.utf8)).games.isEmpty)
    }

    @Test(arguments: [
        "[Event \"Friendly\"]\n[Site \"Local\"]",
        "[Event \"Archive Sparring\"]\n[Site \"Other\"]",
        "[Event \"Archive Sparring\"]\n[Site \"Local\"]\n[Link \"https://lichess.org/abcdefgh\"]",
        "[Event \"Archive Sparring\"]\n[Site \"Local\"]\n[OtherSparring \"0DC025A2-E449-4C12-8F83-04C60ED6C68C\"]"
    ])
    func uncertainHistoryStillProtectsPrivatePositions(header: String) throws {
        let raw = Data("""
        \(header)
        [OriginalSparring "\(UUID().uuidString)"]
        [OriginalLocalOnly "yes"]
        [\(PGN.privacyTag) "no"]

        1.e4 e5 1/2-1/2
        """.utf8)
        let game = try #require(PGN.parse(raw).games.first)
        let item = LibraryGame(game: game, side: .white, imported: finished)
        let plan = BatchPlan(startedAt: started, stopAt: finished, hourlyUSDMills: 0,
                             budgetUSDCents: 0, allowCompletedGames: true)
        #expect(!item.isSparring && item.requiresLocalAnalysis)
        #expect(!plan.permits(item))
    }

    @Test func rejectsFlagsAfterGameOverAndImpossiblyHighOrLowClocks() throws {
        let control = try #require(SparringTimeControl(base: 60, increment: 2))
        let history = try line(["e4", "e5", "Nf3"])
        #expect(throws: StorageError.self) { try record(history, .flagged(.black)) }
        #expect(throws: StorageError.self) { try record(history, .resigned, clocks: [6_100, 6_000, 201]) }
        #expect(throws: StorageError.self) {
            try record(history, .flagged(.white), control: control, clocks: [6_100, 6_000, 201])
        }
        for clocks in [[6_100], [6_100, 6_000, 200], [6_201, 6_000, 201], [5_900, 6_200, 6_101]] {
            #expect(throws: StorageError.self) {
                try record(history, .flagged(.black), control: control, clocks: clocks)
            }
        }
        let mate = try line(["f3", "e5", "g4", "Qh4#"])
        #expect(throws: StorageError.self) {
            try record(mate, .flagged(.white), control: control, clocks: [6_100, 6_000, 201, 300])
        }
    }

    @Test func flagAgainstBareKingDrawsWithoutInventingAMove() throws {
        let start = try Position(fen: "7k/8/8/8/8/8/2R5/2K5 b - - 0 27")
        let control = try #require(SparringTimeControl(base: 30, increment: 2))
        let item = try record(line(["Kg8"], start: start), .flagged(.white),
                              control: control, clocks: [201])
        #expect(item.game.tags["Result"] == "1/2-1/2")
        #expect(item.game.tags["Termination"] == "Time forfeit")
        #expect(item.game.tags["SparringFlagged"] == "White")
        #expect(item.timeControl == "0:30+2" && item.game.replayClocks == ["0:00:02.01"])
        #expect(item.game.san == ["Kg8"] && item.playerPlies.isEmpty)
        let raw = String(decoding: item.game.raw, as: UTF8.self)
        #expect(raw.contains("27... Kg8 {[%clk 0:00:02.01]} 1/2-1/2"))
    }

    @Test func flagDrawsWhenOnlyReplyForcesFivefoldEvenWithPrivatePrefix() throws {
        let start = try Position(fen: "1k6/8/2K5/8/8/8/8/R7 w - - 0 1")
        let cycle = ["Rh1", "Ka8", "Ra1+", "Kb8"]
        let earlier = try line(cycle + cycle + cycle.dropLast(), start: start)
        #expect(earlier.canPossiblyMate(.white))
        let history = try line(cycle + cycle + cycle + cycle.dropLast(), start: start)
        #expect(history.board.canPossiblyMate(.white))
        #expect(!history.canPossiblyMate(.white))
        let control = try #require(SparringTimeControl(base: 60, increment: 0))
        let later = try record(history, .flagged(.black), plies: 1, control: control, clocks: [4_500])
        #expect(later.game.tags["Result"] == "1/2-1/2" && later.game.san == ["Ra1+"])
        let first = try record(history, .flagged(.black), plies: 0, control: control)
        #expect(first.game.tags["Result"] == "1/2-1/2" && first.game.moves.isEmpty)
        #expect(first.game.tags["SparringFivefoldIn"] == "1")
        #expect(first.game.positions == [history.board])
        let raw = String(decoding: first.game.raw, as: UTF8.self)
        for replacement in ["", "[SparringFivefoldIn \"2\"]"] {
            let invalid = raw.replacingOccurrences(of: "[SparringFivefoldIn \"1\"]", with: replacement)
            #expect(PGN.parse(Data(invalid.utf8)).games.isEmpty)
        }
    }

    @MainActor @Test func reopensTimedAndUntimedGamesIncludingFirstTurnForfeits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Library.sqlite")
        let library = Library()
        await library.open(file: file)
        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let untimed = try record(line(["e4"]), .resigned)
        let first = try record(line([]), .flagged(.white), control: control)
        let later = try record(line(["d4", "d5", "c4"]), .flagged(.black),
                               control: control, clocks: [59_999, 57_000, 10])
        #expect(first.game.moves.isEmpty && first.game.tags["Result"] == "0-1")
        #expect(later.game.tags["Result"] == "1-0" && later.game.tags["SparringFlagged"] == "Black")
        #expect(later.timeControl == "10+0" && later.game.replayClocks == ["0:09:59.99", "0:09:30.00", "0:00:00.10"])
        let raw = String(decoding: first.game.raw, as: UTF8.self)
        #expect(PGN.parse(Data("0-1".utf8)).games.isEmpty)
        for (old, new) in [("0-1", "1-0"), ("Time forfeit", "Resignation"), ("600+0", "-"), ("Local", "Other")] {
            let bad = raw.replacingOccurrences(of: old, with: new)
            #expect(PGN.parse(Data(bad.utf8)).games.isEmpty)
        }
        for item in [untimed, first, later] { try library.saveSparring(item) }
        let reopened = Library()
        await reopened.open(file: file)
        try #require(reopened.ready && reopened.problem == nil && !reopened.temporary)
        for item in [untimed, first, later] {
            let stored = try #require(reopened.gamesByID[item.id])
            #expect(stored.isSparring && !stored.transferEligible)
            #expect(stored.game.raw == item.game.raw && stored.game.clocks == item.game.clocks)
            #expect(stored.game.positions == item.game.positions)
        }
        #expect(reopened.analyses[first.id] == nil)
        #expect(reopened.analyses[later.id]?.state == .queued)
    }

    @Test func fromGameUsesOnlyPlayedContinuationAndCorrectBlackMoveNumber() throws {
        let source = try line(["f3", "e5", "g4"])
        var tree = try AnalysisBoard(line: source)
        let alternative = try #require(tree.position.parse("Nc6"))
        let tried = tree.play(alternative)
        try #require(tried)
        tree.goBack(to: 0)
        let mate = try #require(tree.position.parse("Qh4#"))
        let finishedLine = tree.play(mate)
        try #require(finishedLine)
        let item = try LibraryGame.sparring(line: tree.history, plies: tree.ply, side: .black,
            opponent: "Stockfish", level: 20, coached: true, assisted: true, ending: .board,
            id: UUID(), started: started, finished: finished)
        #expect(item.game.tags["FEN"] == source.board.fen && item.game.tags["SetUp"] == "1")
        #expect(item.game.tags["SparringCoached"] == "yes" && item.game.tags["SparringAssisted"] == "yes")
        #expect(item.game.moves == [mate])
        #expect(item.playerPlies == [0])
        #expect(item.game.positions == [source.board, tree.position])
        #expect(item.opponent == "Stockfish")
        #expect(String(decoding: item.game.raw, as: UTF8.self).contains("\n\n2... Qh4# 0-1"))
    }

    @Test func repetitionClaimsUseFullHistoryAndNeverPlayTheIntendedMove() throws {
        let cycle = ["Nf3", "Nf6", "Ng1", "Ng8"]
        let before = try line(cycle + cycle.dropLast())
        let intended = try #require(before.board.parse("Ng8"))
        let claim = try record(before, .claimed(intended), plies: 3, side: .black)
        #expect(claim.game.tags["Result"] == "1/2-1/2")
        #expect(claim.game.tags["ClaimBy"] == "f6g8")
        #expect(claim.game.moves.count == 3)
        #expect(claim.game.positions.last == before.board)
        #expect(throws: StorageError.self) { try record(before, .claimed(nil), side: .black) }
        #expect(throws: StorageError.self) { try record(before, .claimed(intended), side: .white) }
        let wrong = try #require(before.board.parse("e5"))
        #expect(throws: StorageError.self) { try record(before, .claimed(wrong), side: .black) }

        let repeated = try line(cycle + cycle)
        let current = try record(repeated, .claimed(nil))
        #expect(current.game.tags["Result"] == "1/2-1/2" && current.game.tags["ClaimBy"] == nil)
        #expect(throws: StorageError.self) { try record(repeated, .board) }
        let automatic = try record(line(cycle + cycle + cycle + cycle), .board)
        #expect(automatic.game.tags["Result"] == "1/2-1/2")
    }

    @Test func resigningRequiresOwnMoveButCanHappenDuringOpponentTurn() throws {
        let one = try line(["e4"])
        let white = try record(one, .resigned)
        #expect(white.game.tags["Result"] == "0-1" && white.game.tags["Termination"] == "Resignation")
        #expect(throws: StorageError.self) { try record(one, .resigned, side: .black) }
        let two = try line(["e4", "e5"])
        let black = try record(two, .resigned, side: .black)
        #expect(black.game.tags["Result"] == "1-0")
        #expect(throws: StorageError.self) { try record(two, .resigned, plies: 1, side: .white) }
        let mate = try line(["f3", "e5", "g4", "Qh4#"])
        #expect(throws: StorageError.self) { try record(mate, .resigned) }
        #expect(throws: StorageError.self) { try record(mate, .claimed(nil)) }
    }

    @Test func rejectsUnfinishedOrUnverifiableRecords() throws {
        let history = try line(["e4"])
        #expect(throws: StorageError.self) { try record(history, .board) }
        for plies in [-1, 0, 2, 2049] {
            #expect(throws: StorageError.self) { try record(history, .resigned, plies: plies) }
        }
        #expect(throws: StorageError.self) { try record(history, .resigned, opponent: "Other") }
        #expect(throws: StorageError.self) { try record(history, .resigned, level: 2401) }
        #expect(throws: StorageError.self) { try record(history, .resigned, opponent: "Stockfish", level: 21) }
        #expect(throws: StorageError.self) {
            try LibraryGame.sparring(line: history, plies: 1, side: .white, opponent: "Maia", level: 600,
                                     coached: true, assisted: false, ending: .resigned, id: UUID(),
                                     started: finished, finished: started)
        }
    }

    @Test func importedTagCannotReclassifyProviderHistory() throws {
        let raw = Data("""
        [Site "https://lichess.org/abcdefgh"]
        [\(PGN.sparringTag) "\(UUID().uuidString)"]

        1.e4 e5 1/2-1/2
        """.utf8)
        let game = try #require(PGN.parse(raw).games.first)
        let item = LibraryGame(game: game, side: .black, imported: finished)
        #expect(!item.isSparring)
    }

    @MainActor @Test func storageQueuesOnceAndPreservesOriginalAcrossConflictsAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Library.sqlite")
        let library = Library()
        await library.open(file: file)
        let id = UUID()
        let history = try line(["e4", "c5"])
        let item = try record(history, .resigned, id: id)
        try library.saveSparring(item)
        let revision = library.changeNumber
        try library.saveSparring(item)
        #expect(library.changeNumber == revision)
        #expect(library.games.count == 1 && library.analyses[item.id]?.state == .queued)

        let conflict = try record(line(["d4"]), .resigned, id: id)
        #expect(throws: SyncFailure.conflict) { try library.saveSparring(conflict) }
        let ordinary = try #require(PGN.parse(Data("1. e4 0-1".utf8)).games.first)
        #expect(throws: SyncFailure.invalid) {
            try library.saveSparring(LibraryGame(game: ordinary, side: .white, imported: finished))
        }
        #expect(library.changeNumber == revision)

        let reopened = Library()
        await reopened.open(file: file)
        try #require(reopened.ready && reopened.problem == nil && !reopened.temporary)
        let restored = try #require(reopened.gamesByID[item.id])
        #expect(restored.isSparring && restored.game.raw == item.game.raw)
        #expect(restored.side == .white && restored.game.positions == history.boards)
        #expect(reopened.analyses[item.id]?.state == .queued)
        try reopened.saveSparring(item)
        #expect(reopened.games.count == 1)
        let another = try record(history, .resigned)
        try reopened.saveSparring(another)
        #expect(reopened.games.count == 2 && another.id != item.id)
    }
}
