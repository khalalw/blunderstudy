import Foundation
import Testing
@testable import TrainerCore

struct ReferenceIdentityTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let alias = "lichess/Qa2Bc345"
    private var store: ReferencePuzzleStore { ReferencePuzzleStore(file: root.appendingPathComponent("proofs.sqlite")) }

    // A synthetic game with the same mate available at two distinct decisions.
    // 1.f3 e5 2.g4 Nc6 3.a3 Qh4#
    private func puzzle(_ digest: String, at ply: Int, id: String? = "Qa2Bc345") throws -> ReferencePuzzle {
        let row = ReferenceRecord(id: 7, fen: nil, result: "0-1", plies: 6,
            data: Data([13,21,52,36,14,30,57,42,8,16,59,31]), white: "A", black: "B", event: nil, year: nil, lichessID: id)
        let leads = try ReferenceCandidate.scan(ReferenceGame(row), digest: digest, summary: row.summary, skipping: [])
        let candidate = try #require(leads.first { $0.origin.ply == ply })
        let choices = ["d8h4", "b7b6"].map { move in
            Assessment(best: "d8h4", bestLine: ["d8h4"], playedLine: [move], verdict: "Fixture", detail: "",
                       stable: true, grade: move == "d8h4" ? .sound : .miss,
                       witness: SearchWitness(discovery: "d8h4", best: ["d8h4"], played: [move]),
                       comparisonBudgets: MixedSearch.budgets)
        }
        let proof = MixedProof(kind: .tactic, choices: choices, exact: false,
                               uniqueness: .engine(gap: 300, runner: ["b7b6"]))
        return try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
    }

    private func add(_ puzzle: ReferencePuzzle, to store: ReferencePuzzleStore) async throws {
        let lead = ReferenceCandidate(line: puzzle.line, origin: puzzle.origins[0], priority: 9)
        if try await store.finish(lead, puzzle: puzzle) {
            let example = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: nil, game: nil)
            try await store.cache(example, collection: puzzle.id)
        }
    }

    @Test func immutableAddressesAndCaseSensitiveAliases() throws {
        let legacy = try puzzle(a, at: 3, id: nil)
        let old = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: old, as: UTF8.self).contains("lichessID"))
        let decoded = try JSONDecoder().decode(ReferencePuzzle.self, from: old)
        #expect(decoded.valid && decoded.gameKeys == ["\(a)/7"])
        let first = try puzzle(a, at: 3)
        let later = try puzzle(b, at: 5)
        #expect(first.id == legacy.id && first.origins[0].key == legacy.origins[0].key)
        #expect(first.gameKeys == ["\(a)/7", alias])
        #expect(first.id != later.id && ReferenceDeck.round([first, later]).count == 1)
        let distinct = try puzzle(b, at: 5, id: "qa2Bc345")
        #expect(ReferenceDeck.round([first, distinct]).count == 2)
        for bad in ["", "analysis", "training", "Q/2Bc345", "Qa2Bc345more"] {
            #expect(throws: LabError.self) { try puzzle(a, at: 3, id: bad) }
        }
    }

    @Test func personalGameAndViewedReferenceExcludeOtherPliesButKeepDueCards() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = self.store
        let first = try puzzle(a, at: 3)
        let later = try puzzle(b, at: 5)
        try await add(later, to: store)
        let pgn = "[Site \"https://lichess.org/game/Qa2Bc345/white\"]\n\n1.f3 e5 0-1"
        var game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        game.legacyKey = "legacy-key"
        let personal = LibraryGame(game: game, side: .white, imported: .distantPast)
        let history = try ReferenceExposure(games: [personal], practice: Practice())
        #expect(history.linkedGames.contains(alias) && !history.contains(later.board))
        #expect(try await store.exampleSummary(excluding: history).available.isEmpty)
        #expect(try await store.exampleSummary().available == [.mate: 1])
        try await store.expose(first.board, digest: a, row: 7, lichessID: "Qa2Bc345")
        let deck = try await store.load()
        #expect(deck.links.related.isSuperset(of: first.gameKeys))
        #expect(!deck.seen.contains(later.id) && !deck.links.fresh(later, excluding: nil))
        #expect(try await store.exampleSummary().available.isEmpty)

        let saved = try #require(deck.puzzles.first)
        let scheduled = try await store.answer(saved, move: nil, result: nil, blind: false)
        let due = try #require(scheduled.due)
        let turn = UUID()
        _ = try #require(try await store.beginDue(scheduled, turnID: turn, now: due))
        try await add(try puzzle(a, at: 5), to: store)
        let resumed = try #require(try await self.store.dailyReference(turn))
        #expect(resumed.puzzle.revision == scheduled.revision)
        #expect(resumed.puzzle.origins.count == 2 && resumed.puzzle.due == due)
        let choices = try await store.dailyChoices(excluding: history, range: 1000...1600, linked: [a], now: due)
        #expect(choices.due.count == 1 && choices.due.first?.due == due && choices.due.first?.first?.grade == .miss)
        #expect(choices.sources[later.id] == ["\(a)/7", "\(b)/7", alias])
        #expect(try await store.dueReviews(linked: [b], now: due).map(\.id) == [later.id])
    }

    @Test(arguments: [true, false])
    func csvAndCollectionShareNoveltyAcrossPliesAndImportOrders(csvFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = self.store
        let history = try ReferenceExposure(games: [], practice: Practice())
        let first = try puzzle(a, at: 3, id: nil)
        let csv = UnfamiliarExample(puzzle: first, skills: [.mate], attack: nil, rating: 1200,
                                    game: alias, solution: ["d8h4"])
        let later = try puzzle(b, at: 5)
        if csvFirst { try await store.cache(csv) } else { try await add(later, to: store) }
        let visit = try #require(try await store.invite(.mate, focus: nil, excluding: history,
                                                        source: .all, range: 1000...1600))
        #expect(visit.example.fromCSV == csvFirst)
        if csvFirst { try await add(later, to: store) } else { try await store.cache(csv) }
        #expect(try await store.exampleSummary(excluding: history).available.isEmpty)
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .all, range: 1000...1600) == nil)
        try await store.removeImportedExamples()
        let reopened = try await self.store.load()
        #expect(reopened.links.related.contains(alias))
        #expect(!reopened.links.fresh(later, excluding: history))
    }

    @Test func labGameIsSpentOnPracticeOnly() throws {
        let line = try LabLine(start: Position(fen: "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"))
        let seed = LabExercise(source: .reference(a, 7, 0), line: line, goal: .win, evidence: "Fixture",
                               referenceLichessID: "Qa2Bc345")
        var practice = Practice()
        practice.editLab { $0.insert(seed) }
        #expect(try ReferenceExposure(games: [], practice: practice).linkedGames.isEmpty)
        practice.editLab { $0.start(seed, selection: .fresh, relatedTo: nil, settings: .init(), now: .now) }
        #expect(try ReferenceExposure(games: [], practice: practice).linkedGames == ["\(a)/7", alias])
    }
}
