import Testing
@testable import TrainerCore

struct RepertoireGraphTests {
    private func chapter(_ moves: String, side: BoardPerspective = .white) throws -> Study {
        var value = try Study.importing(moves, metadata: LabMetadata(title: "Opening"))
        value.repertoireSide = side
        return value
    }

    @Test func transpositionsJumpBetweenDistinctHistoriesAndSurvivePromotion() throws {
        var study = try chapter("1.Nf3 (1.g3 d5 2.Nf3 {Pawn first} c5) d5 2.g3 {Knight first} Nf6 *")
        let knight = ["g1f3", "d7d5", "g2g3"], pawn = ["g2g3", "d7d5", "g1f3"]
        let graph = try StudyLineGraph(study: study, item: nil)
        #expect(graph.otherPaths(to: knight) == [pawn])
        #expect(graph.notation(pawn) == "1.g3 1…d5 2.Nf3")
        #expect(graph.positionCount == study.nodes.count - 1)
        study.go(knight)
        #expect(study.note == "Knight first")
        let first = try study.legalLine(in: nil)
        study.go(pawn)
        #expect(study.note == "Pawn first")
        let second = try study.legalLine(in: nil)
        #expect(first.clock != second.clock && first.board.practiceKey == second.board.practiceKey)
        study.go(["g2g3"])
        study.promoteBranch()
        let changed = try StudyLineGraph(study: study, item: nil)
        #expect(changed.layout().filter(\.node.main).map(\.id).last == pawn + ["c7c5"])
        #expect(changed.layout(folded: [["g2g3"]]).map(\.row) == [0, 0, 1, 1, 1, 1])
        #expect(changed.otherPaths(to: pawn) == [knight])
        study.removeBranch()
        #expect(try StudyLineGraph(study: study, item: nil).otherPaths(to: knight).isEmpty)
    }

    @Test func repeatedBoardsAreFiniteAndBranchLayoutDoesNotOverlap() throws {
        let study = try chapter("1.Nf3 (1.d4 d5 (1...Nf6) 2.c4) (1.e4) Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 Ng8 *")
        let graph = try StudyLineGraph(study: study, item: nil)
        let loop = ["g1f3", "g8f6", "f3g1", "f6g8"]
        #expect(graph.otherPaths(to: []) == [loop, loop + loop])
        #expect(graph.layout().count == study.nodes.count)
        #expect(graph.layout(folded: [[]]).count == 1)
        #expect(graph.layout().last?.row == 3)
        #expect(graph.layout().last?.parentRow == 0)
        let end = try study.legalLine(in: nil, at: loop + loop)
        #expect(end.claimable)
        #expect(throws: LabError.self) {
            try StudyLineGraph(study: study, item: nil, hidden: [end.board.practiceKey])
        }
    }

    @Test(arguments: ["1.e4 a6 2.e5 h6 (2...d5 3.Nf3 h6) 3.Nf3 d5 *",
                      "1.h4 Nf6 2.Rh3 (2.Nf3 Ng8 3.Ng1) Ng8 3.Rh1 *"])
    func matchingPiecesKeepLegalEnPassantAndCastlingRightsDistinct(_ moves: String) throws {
        let study = try chapter(moves)
        let graph = try StudyLineGraph(study: study, item: nil)
        let ends = graph.layout().filter { $0.node.children.isEmpty }
        try #require(ends.count == 2)
        let first = try study.legalLine(in: nil, at: ends[0].id)
        let second = try study.legalLine(in: nil, at: ends[1].id)
        #expect(first.board.pieces == second.board.pieces && first.board.turn == second.board.turn)
        #expect(!graph.otherPaths(to: ends[0].id).contains(ends[1].id))
    }

    @Test func gameChaptersRetainPrefixAndRespectPoolsSideAndHiddenBranches() throws {
        let fixture = InsightsTests()
        let item = try fixture.game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 21)
        let other = try fixture.game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 22, clock: "300")
        let games = [item.id: item, other.id: other]
        var practice = Practice()
        func decision(_ source: LibraryGame) throws -> OpeningEntry {
            let coverage = OpeningCoverage(games: [source], analyses: [:], practice: practice,
                                           pool: MaterialPool(source), side: .white, days: nil)
            return try #require(coverage.entries.first { $0.path.count == 4 })
        }
        let gap = try decision(item)
        let proposed = try #require(gap.position.parse("Bf4"))
        practice.prepare(proposed, for: gap)
        let entry = try decision(item)
        let fromGame = try entry.makeChapter()
        #expect(entry.overlaps([item.game.positions[2].practiceKey]))
        #expect(!entry.overlaps([item.game.positions[5].practiceKey]))
        #expect(fromGame.gameID == item.id && fromGame.repertoireSide == .white && fromGame.ply == 0)
        #expect(fromGame.path == entry.path.map(\.uci))
        #expect(fromGame.children(of: fromGame.path).first?.id.last == proposed.uci)
        let book = try chapter("1.d4 Nf6 2.Nf3 d5 3.c4 *")
        var black = book
        black.repertoireSide = .black
        let sources = [fromGame, book, black, try decision(other).makeChapter()]
        func matches(_ hidden: Set<String>) throws -> [OpeningChapters.Match] {
            let index = try OpeningChapters(entries: [entry], studies: sources, games: games, side: .white,
                                            pool: MaterialPool(item), hidden: hidden)
            return index.matches[entry.id] ?? []
        }
        #expect(try matches([]).map(\.studyID) == [fromGame.id, book.id])
        #expect(try matches([]).map(\.replies) == [[proposed], [item.game.moves[4]]])
        #expect(try matches([entry.position.playing(proposed).practiceKey]).map(\.studyID) == [book.id])
    }

    @Test func shortBranchesCountTheSelectedSideFromTheLastSplit() throws {
        var study = try chapter("1.d4 d5 2.c4 e6 3.Nc3 Nf6 (3...c5 4.cxd5 exd5) (3...Be7) 4.Bg5 Be7 5.e3 O-O 6.Nf3 *")
        let white = try StudyLineGraph(study: study, item: nil)
        #expect(white.shortBranches.map(\.moves) == [0, 1])
        #expect(white.shortBranches.first?.id.last == "f8e7")
        #expect(white.shortBranches.last?.id.last == "e6d5")
        study.repertoireSide = .black
        let black = try StudyLineGraph(study: study, item: nil)
        #expect(black.shortBranches.map(\.moves) == [1, 2])
        study.repertoireSide = nil
        #expect(try StudyLineGraph(study: study, item: nil).shortBranches.isEmpty)

        let mate = try chapter("1.f3 e5 2.g4 Qh4# *")
        #expect(try StudyLineGraph(study: mate, item: nil).shortBranches.isEmpty)
    }

    @Test(arguments: BoardPerspective.allCases)
    func shortBranchesSkipAnEndingWhenAnotherMoveOrderContinues(_ side: BoardPerspective) throws {
        // The traversal visits the unfinished main line before the continuation.
        let study = try chapter("1.d4 (1.c4 Nf6 2.d4 e6) Nf6 2.c4 *", side: side)
        let graph = try StudyLineGraph(study: study, item: nil)
        let other = ["c2c4", "g8f6", "d2d4"]
        #expect(graph.otherPaths(to: study.mainLine) == [other])
        #expect(graph.shortBranches.map(\.id) == [other + ["e7e6"]])
    }

    @Test(arguments: BoardPerspective.allCases)
    func shortBranchesKeepBothMoveOrdersWhenNeitherContinues(_ side: BoardPerspective) throws {
        let study = try chapter("1.d4 (1.c4 Nf6 2.d4) Nf6 2.c4 *", side: side)
        let graph = try StudyLineGraph(study: study, item: nil)
        let other = ["c2c4", "g8f6", "d2d4"]
        #expect(graph.otherPaths(to: study.mainLine) == [other])
        #expect(graph.shortBranches.map(\.id) == [study.mainLine, other])
    }

    @Test func cancellationStopsGraphTraversal() async throws {
        let study = try chapter("1.e4 e5 *")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StudyLineGraph(study: study, item: nil)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
