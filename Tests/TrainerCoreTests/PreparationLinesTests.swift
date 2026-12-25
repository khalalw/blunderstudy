import Foundation
import Testing
@testable import TrainerCore

struct PreparationLinesTests {
    private func chapter(_ text: String, side: BoardPerspective = .white) throws -> Study {
        var study = try Study.importing(text, metadata: LabMetadata(title: "Opening"))
        study.repertoireSide = side
        return study
    }

    private func entry(_ item: LibraryGame, at ply: Int) throws -> OpeningEntry {
        let entries = OpeningCoverage(games: [item], analyses: [:], practice: Practice(),
                                      pool: MaterialPool(item), side: item.side, days: nil, now: item.imported)
        return try #require(entries.entries.first { $0.example.ply == ply })
    }

    @Test func savedMoveCanDifferFromPlayAndRecallCanAlreadyBeDone() throws {
        let source = try InsightsTests().game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 1)
        let other = try InsightsTests().game("1.d4 Nf6 2.Nf3 d5 3.e3", id: 2)
        let gap = try entry(source, at: 4)
        let move = try #require(gap.position.parse("Bf4"))
        var practice = Practice()
        practice.prepare(move, for: gap)
        let saved = OpeningCoverage(games: [source], analyses: [:], practice: practice,
                                    pool: MaterialPool(source), side: .white, days: nil, now: source.imported)
        let due = try #require(saved.due(at: source.imported).first)
        let recalled = practice.recall(move, for: due, now: source.imported)
        try #require(recalled)
        let date = practice.repertoire?[gap.id]?.card?.due
        let target = PreparationTarget.response(gap.id)
        func collect(_ item: LibraryGame, hidden: Set<String> = []) throws -> PreparationLines {
            try PreparationLines.collect(target: target, side: .white, pool: MaterialPool(source),
                games: [item.id: item], practice: practice, hidden: hidden, now: source.imported)
        }
        let lines = try collect(other)
        try #require(lines.ends == [other.game.positions[4].playing(move)])
        #expect(lines.ends != [other.game.positions[5]])
        #expect(lines.covered == [gap.position.practiceKey])
        #expect(practice.repertoire?[gap.id]?.card?.due == date && date != nil)
        #expect(try collect(source).ends == [source.game.positions[4].playing(move)])
        #expect(throws: LabError.changed) { try collect(source, hidden: [source.game.positions[1].practiceKey]) }
        #expect(throws: LabError.changed) { try collect(source, hidden: [lines.ends[0].practiceKey]) }
        let wrongPool = try InsightsTests().game("1.Nf3 d5 2.d4 Nf6 3.c4", id: 3, clock: "600")
        #expect(throws: LabError.changed) { try collect(wrongPool) }
        practice.prepare(nil, for: gap)
        #expect(throws: LabError.changed) { try collect(source) }
    }

    @Test func opponentRepliesAlreadyPreparedByAnotherMoveOrderAreCovered() throws {
        let item = try InsightsTests().game("1.d4 Nf6 2.Nf3 d5 3.c4", id: 4)
        let decision = try entry(item, at: 4)
        let target = try chapter("1.Nf3 (1.d4 d5 2.Nf3) (1.e4 c5) d5 2.d4 *")
        let book = try chapter("1.d4 d5 2.Nf3 e6 3.Bf4 *")
        let wrongSide = try chapter("1.d4 d5 2.Nf3 c5 3.e3 *", side: .black)
        var practice = Practice()
        practice.notebook = [target, book, wrongSide]
        practice.prepare(item.game.moves[4], for: decision)
        func collect(_ pool: MaterialPool?) throws -> PreparationLines {
            try PreparationLines.collect(target: .chapter(target.id), side: .white, pool: pool,
                games: [item.id: item], practice: practice, hidden: [], now: item.imported)
        }
        let lines = try collect(MaterialPool(item))
        // Both move orders lead to one board. The e4 branch ends with Black's move.
        try #require(lines.ends.count == 1)
        let end = lines.ends[0]
        #expect(end.turn == .black)
        func after(_ reply: String) throws -> String {
            end.playing(try #require(end.parse(reply))).practiceKey
        }
        #expect(try lines.covered.contains(after("Nf6")))
        #expect(try lines.covered.contains(after("e6")))
        #expect(try !lines.covered.contains(after("c5")))
        #expect(!lines.covered.contains(end.practiceKey))
        let independent = try collect(nil)
        #expect(try !independent.covered.contains(after("Nf6")))
        #expect(try independent.covered.contains(after("e6")))
    }

    @Test func newlyImportedTargetsRemainCoveredWhileAvailableToDrill() throws {
        let item = try InsightsTests().game("1.e4 c5 2.Nf3 d6 3.d4", id: 7)
        let anchor = try chapter("1.e4 *")
        let gap = try entry(item, at: 2)
        var linked = try #require(Study(item: item, ply: 4, title: "Continuation"))
        linked.repertoireSide = .white
        try linked.add(item.game.moves[4], in: item)
        var practice = Practice()
        practice.notebook = [anchor, linked]
        practice.prepare(item.game.moves[2], for: gap)
        func collect(_ target: PreparationTarget) throws -> PreparationLines {
            try PreparationLines.collect(target: target, side: .white, pool: MaterialPool(item),
                games: [item.id: item], practice: practice, hidden: [], now: item.imported)
        }
        #expect(try collect(.response(gap.id)).ends == [item.game.positions[3]])
        #expect(try collect(.chapter(linked.id)).ends == [item.game.positions[5]])
        let lines = try collect(.chapter(anchor.id))
        #expect(lines.covered == Set([0, 2, 4].map { item.game.positions[$0].practiceKey }))
    }

    @Test func aDisputedGameCannotSupplyThePreparedMove() throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3")
        let gap = try entry(item, at: 4)
        let decision = try #require(Decision(.game(item.id, 4), library: [item]))
        let probe = MaterialProbe(position: decision.position, previous: decision.previous)
        let trial = fixture.search(fixture.neglected, loss: true)
        var result = trial.assessment
        result.material = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
        var analysis = GameAnalysis(item)
        try analysis.record(.init(assessment: result, engine: "Fixture", checked: item.imported), at: 4, in: item)
        analysis.toggleDispute(4)
        try #require(analysis.disputed(4))
        var practice = Practice()
        practice.prepare(item.game.moves[4], for: gap)
        #expect(throws: LabError.changed) {
            try PreparationLines.collect(target: .response(gap.id), side: .white, pool: MaterialPool(item),
                games: [item.id: item], practice: practice, hidden: [], now: item.imported, analyses: [item.id: analysis])
        }
    }

    @Test(arguments: [
        ("1.e4 a6 2.e5 h6 (2...d5 3.Nf3 h6) 3.Nf3 d5 *", BoardPerspective.black),
        ("1.h4 Nf6 2.Rh3 (2.Nf3 Ng8 3.Ng1) Ng8 3.Rh1 *", BoardPerspective.white)
    ])
    func effectiveEnPassantAndCastlingRightsDistinguishLeaves(moves: String, side: BoardPerspective) throws {
        let study = try chapter(moves, side: side)
        var practice = Practice()
        practice.notebook = [study]
        let lines = try PreparationLines.collect(target: .chapter(study.id), side: side, pool: nil,
            games: [:], practice: practice, hidden: [], now: .now)
        try #require(lines.ends.count == 2)
        #expect(lines.ends[0].pieces == lines.ends[1].pieces)
        #expect(lines.ends[0].practiceKey != lines.ends[1].practiceKey)
    }

    @Test func chapterNeedsItsPoolAndAvailableSourceButUsesItsPreferredSide() throws {
        let item = try InsightsTests().game("1.e4 c5 2.Nf3", id: 5)
        var study = try #require(Study(item: item, ply: 1, title: "As Black"))
        study.repertoireSide = .black
        try study.add(item.game.moves[1], in: item)
        var practice = Practice()
        practice.notebook = [study]
        let pool = MaterialPool(item)
        func collect(_ pool: MaterialPool?, side: BoardPerspective = .black, removed: Bool = false,
                     hidden: Set<String> = []) throws -> PreparationLines {
            try PreparationLines.collect(target: .chapter(study.id), side: side, pool: pool,
                games: removed ? [:] : [item.id: item], practice: practice, hidden: hidden,
                now: item.imported)
        }
        let lines = try collect(pool)
        #expect(lines.ends == [item.game.positions[2]])
        #expect(lines.covered == [item.game.positions[1].practiceKey])
        #expect(throws: LabError.changed) { try collect(pool, side: .white) }
        #expect(throws: LabError.changed) { try collect(pool, removed: true) }
        #expect(throws: LabError.changed) { try collect(pool, hidden: [item.game.positions[2].practiceKey]) }
        #expect(throws: LabError.changed) { try collect(nil) }
        let other = try InsightsTests().game("1.e4 c5 2.Nf3", id: 6, clock: "300")
        #expect(throws: LabError.changed) { try collect(MaterialPool(other)) }
    }

    @Test func terminalAndEmptyLinesSupplyNoReply() throws {
        let mate = try chapter("1.f3 e5 2.g4 Qh4# 0-1", side: .black)
        var empty = try Study(position: Position(), metadata: LabMetadata(title: "Empty"))
        empty.repertoireSide = .black
        var practice = Practice()
        practice.notebook = [mate, empty]
        for study in practice.studies {
            let lines = try PreparationLines.collect(target: .chapter(study.id), side: .black, pool: nil,
                games: [:], practice: practice, hidden: [], now: .now)
            #expect(lines.ends.isEmpty)
        }
    }

    @Test func cancellationPreservesCancellationError() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PreparationLines.collect(target: .chapter(UUID()), side: .white, pool: nil,
                games: [:], practice: Practice(), hidden: [], now: .now)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
