#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

struct UnfamiliarTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let header = "Themes,Rating,Moves,FEN,PuzzleId,GameUrl,DailyDate"
    let setup = "rnbqkbnr/pppp1ppp/8/4p3/8/5P2/PPPPP1PP/RNBQKBNR w KQkq - 0 2"
    let defense = "6kr/8/8/8/3Q4/8/1P6/K7 b - - 0 1"
    let digest = String(repeating: "a", count: 64)

    private func csv(_ rows: [String], name: String = "a") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent(name + ".csv")
        try ([header] + rows).joined(separator: "\r\n").write(to: path, atomically: true, encoding: .utf8)
        return path
    }

    // One final raw block in a Zstandard frame with a 128 KiB window.
    private func zstdFrame(_ bytes: Data) -> Data {
        precondition(bytes.count <= 128 * 1024)
        var frame = Data([0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x38])
        let block = (bytes.count << 3) | 1
        for shift in [0, 8, 16] { frame.append(UInt8(truncatingIfNeeded: block >> shift)) }
        frame.append(bytes)
        return frame
    }

    private func row(_ id: String, _ fen: String, _ moves: String, _ tags: String) -> PuzzleRow {
        PuzzleRow(id: id, fen: fen, moves: moves.components(separatedBy: " "), rating: 1100,
                  themes: tags, url: "", digest: digest, row: 1)
    }

    func prepareQueenSacrifice(_ store: ReferencePuzzleStore) async throws -> (ReferenceCandidate, ReferencePuzzle) {
        let fen = "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1"
        let importer = PuzzleImport(file: folder.appendingPathComponent("import"))
        let file = try csv(["mate,1100,a4a3 e6g8 f8g8 h6f7,\(fen),Queen,https://lichess.org/abcdefgh,"])
        _ = try await importer.read(file)
        let rows = try await importer.pending(.mate, range: 1000...1600, limit: 1, combinationsOnly: true)
        let row = try #require(rows.first)
        let root = try row.root()
        let origin = ReferenceOrigin(digest: row.digest, row: row.row, ply: 1, label: "Lichess · Queen")
        let candidate = ReferenceCandidate(line: root, origin: origin, priority: 0)
        let line = Array(row.moves.dropFirst())
        let choices = [line, ["h6f5"]].map { moves in
            Assessment(best: "e6g8", bestLine: line, playedLine: moves, verdict: "Fixture", detail: "",
                       stable: true, grade: moves == line ? .sound : .miss,
                       witness: SearchWitness(discovery: "e6g8", best: line, played: moves),
                       comparisonBudgets: MixedSearch.budgets)
        }
        let proof = MixedProof(kind: .tactic, choices: choices, exact: false,
                               uniqueness: .engine(gap: 800, runner: ["h6f5"]))
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        var example = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: 1100, game: row.game)
        try await store.cache(example)
        try await importer.finish(row)
        #expect(try await store.exampleSummary().available.isEmpty)
        try await store.recoverSolutions(from: importer)
        #expect(try await store.exampleSummary(combinationsOnly: true).available == [.mate: 1])
        for bad in [["e6g8"], ["e6g8", "f8g8"], ["e6g8", "f8g8", "h6f5"], ["h6f7"]] {
            example.solution = bad
            #expect(!example.valid)
        }
        return (candidate, puzzle)
    }

    private func queenSacrifice(_ store: ReferencePuzzleStore) async throws -> ExampleInvitation {
        _ = try await prepareQueenSacrifice(store)
        let focus = ExampleFocus(games: [], analyses: [:], practice: Practice())
        let history = try ReferenceExposure(games: [], practice: Practice())
        let turn = try await store.invite(.mate, focus: focus, excluding: history, source: .all,
                                          range: 1000...1600, combinationsOnly: true)
        return try #require(turn)
    }

    @Test func aPausedEndingBlocksALaterSolverTurnWithoutSpendingThePuzzle() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let (_, puzzle) = try await prepareQueenSacrifice(store)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let range = 1000...1600
        let prepared = try await store.prepareExamples(excluding: history, range: range)
        var line = puzzle.line
        for move in ["e6g8", "f8g8"] { line.append(try #require(line.board.parse(move))) }
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .win, evidence: "Fixture")
        var practice = Practice()
        practice.editLab { $0.start(seed, selection: .chosen, relatedTo: nil, settings: .init(), now: .now) }
        let paused = try ReferenceExposure(games: [], practice: practice)
        #expect(!paused.contains(puzzle.board))
        #expect(try await store.exampleSummary(excluding: paused).available.isEmpty)
        #expect(try await store.invite(.mate, focus: nil, excluding: paused, source: .lichess,
                                       range: range, prepared: prepared) == nil)
        #expect(try await store.exampleSummary(excluding: history).available == [.mate: 1])
    }

    @Test func previewLeavesNoveltyAndSkillSelectionForTheLiveDraw() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("proofs")
        let store = ReferencePuzzleStore(file: file)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let range = 1000...1600
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await store.prepareExamples(excluding: history, range: range)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let empty = try await store.prepareExamples(excluding: history, range: range)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let (_, queen) = try await prepareQueenSacrifice(store)
        let prepared = try await store.prepareExamples(excluding: history, range: range)
        #expect(prepared.hasExamples(from: .lichess))
        #expect(!prepared.hasExamples(from: .collection))
        #expect(try await store.exampleSummary(excluding: history).available == [.mate: 1])
        #expect(try await store.invite(.pin, focus: nil, excluding: history, source: .all,
                                       range: range, prepared: prepared) == nil)
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .collection,
                                       range: range, prepared: prepared) == nil)
        var changed = history
        changed.linkedGames.insert("lichess/abcdefgh")
        #expect(try await store.invite(.mate, focus: nil, excluding: changed, source: .lichess,
                                       range: range, prepared: prepared) == nil)
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                       range: 1200...1600, prepared: prepared) == nil)
        // A new import must be visible even if the preview was empty.
        let selected = try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                              range: range, combinationsOnly: true, prepared: empty)
        #expect(selected?.example.id == queen.id)
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                       range: range, prepared: prepared) == nil)
        #expect(try await store.exampleResults().results.isEmpty)
    }

    @Test func previewRechecksAnEditedRecordAndReservationsInAnotherWindow() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("proofs")
        let store = ReferencePuzzleStore(file: file)
        let (_, queen) = try await prepareQueenSacrifice(store)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let range = 1000...1600
        let prepared = try await store.prepareExamples(excluding: history, range: range)
        let bytes = try Connection.transaction(path: file.path) { db in
            var saved = Data()
            try db.query("SELECT record FROM examples") { saved = $0 }
            try db.run("UPDATE examples SET record=X'ff'")
            return saved
        }
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                       range: range, prepared: prepared) == nil)
        try Connection.transaction(path: file.path) { try $0.run("UPDATE examples SET record=?", data: bytes) }
        let other = ReferencePuzzleStore(file: file)
        #expect(try await other.expose(queen.board))
        #expect(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                       range: range, prepared: prepared) == nil)
    }

    @Test func reserveCountsFollowPickerEligibilityWithoutSpendingNovelty() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let importer = PuzzleImport(file: folder.appendingPathComponent("import"))
        #expect(try await !store.hasUnclassified())
        #expect(try await !importer.inventory().hasFiles)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let (candidate, puzzle) = try await prepareQueenSacrifice(store)
        let history = try ReferenceExposure(games: [], practice: Practice())
        var linked = history
        linked.linkedGames.insert("lichess/abcdefgh")
        let range = 1000...1600
        let counts = try await store.reserveCounts(excluding: history, range: range)
        #expect(counts.ready == [.mate: 1] && counts.combinations == [.mate: 1])
        #expect(try await store.reserveCounts(excluding: history, range: 1200...1600).ready.isEmpty)
        #expect(try await store.reserveCounts(excluding: linked, range: range).combinations.isEmpty)
        #expect(try await store.exampleResults().results.isEmpty)

        // A new reference origin takes precedence over the imported proof.
        try await store.finish(candidate, puzzle: puzzle)
        #expect(try await store.hasUnclassified())
        #expect(try await store.reserveCounts(excluding: history, range: range).ready.isEmpty)
        let saved = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: nil, game: nil)
        try await store.cache(saved, collection: puzzle.id)
        #expect(try await !store.hasUnclassified())
        let available = try await store.reserveCounts(excluding: history, range: range)
        #expect(available.ready == [.mate: 1] && available.combinations.isEmpty)
        #expect(try await store.reserveCounts(excluding: linked, range: range).ready.isEmpty)
        let focus = ExampleFocus(games: [], analyses: [:], practice: Practice())
        let turn = try await store.invite(.mate, focus: focus, excluding: history, source: .all, range: range)
        #expect(turn != nil)
        #expect(try await store.reserveCounts(excluding: history, range: range).ready.isEmpty)
    }

    @Test func adaptiveBandRespectsRatingRange() {
        var level = PuzzleDifficulty()
        #expect(level.band(within: 1000...1600) == 1300...1500)
        for _ in 0..<12 { level.record(rating: 1500, solved: true) }
        #expect(level.band(within: 1000...1600) == 1500...1600)
        #expect(level.band(within: 2000...2000) == 2000...2000)
        for _ in 0..<25 { level.record(rating: 1200, solved: false) }
        #expect(level.band(within: 1000...1600) == 1000...1100)
    }

    @Test func mixPrefersTargetDifficultyThenUsesRemainingEligiblePuzzle() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let (_, easy) = try await prepareQueenSacrifice(store)
        let second = row("Second", "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1", "a4b4 e6g8 f8g8 h6f7", "mate")
        let origin = ReferenceOrigin(digest: digest, row: 2, ply: 1, label: "Lichess · Second")
        let candidate = ReferenceCandidate(line: try second.root(), origin: origin, priority: 0)
        let originalProof = try #require(easy.proof)
        let harder = try #require(ReferencePuzzle(candidate: candidate, proof: originalProof, engine: "Fixture"))
        try await store.cache(UnfamiliarExample(puzzle: harder, skills: [.mate], attack: nil, rating: 1450,
                                                game: nil, solution: Array(second.moves.dropFirst())))
        let history = try ReferenceExposure(games: [], practice: Practice())
        for puzzle in [harder, easy] {
            let prepared = try await store.prepareExamples(excluding: history, range: 1000...1600)
            let turn = try await store.invite(nil, focus: nil, excluding: history, source: .lichess,
                                              range: 1000...1600, prepared: prepared)
            #expect(turn?.example.id == puzzle.id)
        }
        #expect(try await store.difficulty().graded == 0)
    }

    @Test @MainActor func mixUsesAvailableSourcesOnceAndKeepsScoresSeparate() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        _ = try await prepareQueenSacrifice(store)
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture(fixture.spanish).game
        let item = LibraryGame(game: game, side: .white, imported: .now.addingTimeInterval(-72 * 3600))
        library.games = [item]
        library.analyses = [item.id: try fixture.prepared(item)]
        var previous = [Exercise]()
        var invitations = 0
        for _ in 0..<2 {
            let result = try await library.drawMix(excluding: previous, range: 1000...1600, store: store)
            switch try #require(result) {
            case .personal(let id, let exercise):
                #expect(library.practice.active?.decisionMode == .practical)
                #expect(!library.finishMixTurn(UUID()))
                #expect(library.practice.active?.current == exercise)
                #expect(library.finishMixTurn(id))
                previous.append(exercise)
            case .unfamiliar(let invitation):
                #expect(library.practice.active == nil)
                #expect(try await store.playExample(invitation, at: 0, move: nil) == .missed)
                invitations += 1
            }
        }
        #expect(previous == [.game(item.id, 4)] && invitations == 1)
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
        #expect(try await store.difficulty().graded == 1)
        let exhausted = try await library.drawMix(excluding: previous, range: 1000...1600, store: store)
        #expect(exhausted == nil)
    }

    @Test @MainActor func todayOnlyReservesAnInvitationAfterLeavingTheSummary() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        _ = try await prepareQueenSacrifice(store)
        let library = Library()
        library.useTemporaryLibrary()
        let item = Exercise.sample(Sample.all[0].id)
        let decision = try #require(Decision(item, library: []))
        #expect(library.edit {
            $0.start(items: [item], minutes: 5)
            $0.submit(decision.example, library: [])
            $0.advance()
        })
        let summary = try #require(library.practice.active)
        for _ in 0..<2 {
            let next = await library.continuation(after: summary, range: 1000...1600, store: store)
            guard case .mix = next else { Issue.record("Expected an available mix"); return }
        }
        #expect(try await store.exampleSummary().available == [.mate: 1])
        #expect(library.finishToday(summary))
        let turn = try await library.drawMix(excluding: summary.items, range: 1000...1600, store: store)
        guard case .unfamiliar = turn else { Issue.record("Expected an invitation"); return }
        #expect(try await store.exampleSummary().available.isEmpty)
        #expect(library.practice.attempts.count == 1 && library.practice.active == nil)
    }

    @Test @MainActor func mixPreviewWaitsForAnswerAndReservesOnlyAtNext() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        library.games = [item]
        library.analyses = [item.id: try fixture.prepared(item)]
        let range = 1000...1600
        let first = try await library.drawMix(excluding: [], range: range, store: store)
        guard case .personal(let id, let exercise) = first else { Issue.record("Missing practical turn"); return }
        #expect(library.mixRequest(excluding: [exercise], range: range, store: store) == nil)
        library.displayExercise(exercise, session: id, rate: 0)
        let move = try #require(item.game.positions[4].parse("Bc4"))
        #expect(library.edit { $0.submit(move, library: [item], analyses: library.analyses) })
        let answer = try #require(library.practice.answer)
        _ = try await prepareQueenSacrifice(store)
        let request = try #require(library.mixRequest(excluding: [exercise], range: range, store: store))
        let before = library.practice
        var preview = await library.prepareMix(request, store: store)
        #expect(preview != nil && library.practice == before)
        #expect(try await store.exampleSummary().available == [.mate: 1])
        let wrong = library.finishMixTurn(UUID(), prepared: &preview)
        #expect(!wrong && library.practice.answer?.id == answer.id)
        let finished = library.finishMixTurn(id, prepared: &preview)
        #expect(finished && preview != nil && library.practice.active == nil)
        let next = try await library.drawMix(excluding: [exercise], range: range, store: store, prepared: preview)
        guard case .unfamiliar = next else { Issue.record("Missing reference turn"); return }
        #expect(try await store.exampleSummary().available.isEmpty)
        #expect(library.practice.attempts == [answer])
    }

    @Test @MainActor func preparedMixRetainsPracticalDrawAndRejectsStaleInputs() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        let exercise = Exercise.game(item.id, 4)
        library.games = [item]
        library.analyses = [item.id: try fixture.prepared(item)]
        let range = 1000...1600
        let request = try #require(library.mixRequest(excluding: [], range: range, store: store))
        let preview = try #require(await library.prepareMix(request, store: store))
        let id = try #require(preview.personal?.mixed)
        #expect(library.practice.active == nil && library.practice.attempts.isEmpty)
        let excluded = try await library.drawMix(excluding: [exercise], range: range, store: store, prepared: preview)
        #expect(excluded == nil)
        let turn = try await library.drawMix(excluding: [], range: range, store: store, prepared: preview)
        guard case .personal(let selected, let chosen) = turn else { Issue.record("Missing practical draw"); return }
        #expect(selected == id && chosen == exercise)
        #expect(library.finishMixTurn(id))
        let fresh = try #require(library.mixRequest(excluding: [], range: range, store: store))
        let queued = try #require(await library.prepareMix(fresh, store: store))
        library.analyses = [:]
        let stale = try await library.drawMix(excluding: [], range: range, store: store, prepared: queued)
        #expect(stale == nil && library.practice.active == nil)
    }

    @Test @MainActor func mixPreviewExpiresWhenAReviewBecomesDue() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        let exercise = Exercise.game(item.id, 4)
        library.games = [item]
        library.analyses = [item.id: try fixture.prepared(item)]
        let before = Date.now.addingTimeInterval(-2 * 86400)
        #expect(library.edit { $0.scheduleReview(exercise, days: 1, now: before) })
        let range = 1000...1600
        let request = try #require(library.mixRequest(excluding: [], range: range, store: store))
        let preview = try #require(await library.prepareMix(request, store: store, now: before))
        #expect(preview.personal == nil)
        let turn = try await library.drawMix(excluding: [], range: range, store: store, prepared: preview)
        guard case .personal(_, let chosen) = turn else { Issue.record("Missed due review"); return }
        #expect(chosen == exercise)
    }

    @Test @MainActor func cancelledMixLeavesNoInvitation() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        _ = try await prepareQueenSacrifice(store)
        let library = Library()
        library.useTemporaryLibrary()
        let request = try #require(library.mixRequest(excluding: [], range: 1000...1600, store: store))
        let pending = Task { await library.prepareMix(request, store: store) }
        pending.cancel()
        #expect(await pending.value == nil)
        let preview = try #require(await library.prepareMix(request, store: store))
        let filtered = try await library.drawMix(excluding: [], range: 1500...1600, store: store, prepared: preview)
        #expect(filtered == nil)
        let task = Task { try await library.drawMix(excluding: [], range: 1000...1600, store: store, prepared: preview) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try await store.exampleSummary().available == [.mate: 1])
        #expect(library.practice.active == nil)
    }

    @Test func queenSacrificeNeedsTheMateAndRejectsStaleClicks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("proofs")
        let store = ReferencePuzzleStore(file: path)
        let turn = try await queenSacrifice(store)
        let puzzle = turn.example.puzzle
        let first = try #require(puzzle.solution)
        #expect(turn.example.solution == ["e6g8", "f8g8", "h6f7"])
        await #expect(throws: LabError.self) {
            try await store.answerExample(turn, move: first, result: puzzle.cached(first))
        }
        #expect(try await store.playExample(turn, at: 0, move: first) == .reply)
        #expect(try await store.exampleResults().results.isEmpty)
        #expect(try await store.difficulty().graded == 0)
        let reopened = ReferencePuzzleStore(file: path)
        await #expect(throws: LabError.self) { try await reopened.playExample(turn, at: 0, move: first) }
        let board = try #require(puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        #expect(try await !reopened.expose(board))
        let mate = try #require(board.parse("h6f7"))
        #expect(try await reopened.playExample(turn, at: 2, move: mate) == .solved)
        await #expect(throws: LabError.self) { try await reopened.playExample(turn, at: 2, move: mate) }
        let level = try await reopened.difficulty()
        #expect(level.graded == 1 && level.estimate > 1500)
        let summary = try await reopened.exampleResults()
        #expect(summary.results[.mate]?.attempted == 1 && summary.results[.mate]?.solved == 1)
    }

    @Test func missedFollowUpRetriesInPlaceAndNeverChangesScore() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let turn = try await queenSacrifice(store)
        let puzzle = turn.example.puzzle
        #expect(try await store.playExample(turn, at: 0, move: puzzle.solution) == .reply)
        let board = try #require(puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        let other = try #require(board.parse("h6f5"))
        #expect(try await store.playExample(turn, at: 2, move: other) == .missed)
        #expect(try await store.playExample(turn, at: 2, move: nil) == .missed)
        #expect(try await store.playExample(turn, at: 2, move: board.parse("h6f7")) == .solved)
        let summary = try await store.exampleResults()
        #expect(summary.results[.mate]?.attempted == 1 && summary.results[.mate]?.solved == 0)
        let level = try await store.difficulty()
        #expect(level.graded == 1 && level.estimate < 1500)
        #expect(try await store.load().ready().isEmpty)
    }

    @Test func streamResumeOrientationHistoryAndDuplicates() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let mate = "mateIn1,1000,g2g4 d8h4,\(setup),Black,https://lichess.org/abcdefgh/black#3,"
        let alt = "defensiveMove,1600,h8h4 d4h4,\(defense),White,,"
        let path = try csv([mate, alt, mate,
            "pin,1100,h8h4 d4h4,\(defense),Black,,",
            "mate,1001,g2g4 d8h4,\(setup.replacingOccurrences(of: "0 2", with: "0 9")),Again,,",
            "mate,999,g2g4 d8h4,\(setup),Low,,",
            "mate,1601,g2g4 d8h4,\(setup),High,,",
            "mate,1200,g2g4 d8h5,\(setup),Illegal,,",
            "defensiveMove,1500,h8h4 d4h4,\(defense.replacingOccurrences(of: "0 1", with: "3 12")),History,,",
            "fork,1300,a1a1,\(setup),Short,,", "mate,1200,g2g4"])
        let bytes = try Data(contentsOf: path)
        let compressed = path.appendingPathExtension("zst")
        try zstdFrame(bytes).write(to: compressed)
        for (file, cutoff) in [(compressed, 2), (path, 4)] {
            let task = Task {
                try await importer.read(file, batch: 2) { stats in
                    #expect(stats.rows == cutoff)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            let unfinished = try await importer.pending(.mate, range: 1000...1600, limit: 10)
            #expect(unfinished.isEmpty)
        }
        let result = try await importer.read(compressed, batch: 2)
        #expect(result.complete && result.rows == 11 && result.accepted == 2)
        #expect(result.duplicates == 3 && result.filtered == 2 && result.rejected == 3)
        #expect(result.missingHistory == 1 && result.missingDefenseHistory == 1)
        let resumed = try await importer.read(path)
        #expect(result == resumed)
        #expect(try await !importer.inventory().partial)
        let other = try await importer.read(csv([mate, alt], name: "b"))
        #expect(other.accepted == 0 && other.duplicates == 2)
        let black = try await importer.pending(.mate, range: 1000...1600, limit: 10)
        let white = try await importer.pending(.defense, range: 1000...1600, limit: 10)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(black.first?.digest == expected && black.first?.row == 1)
        #expect(white.first?.digest == expected && white.first?.row == 2)
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 0).isEmpty)
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 10, combinationsOnly: true).isEmpty)
        let root = try #require(black.first).root()
        #expect(root.moves.map(\.uci) == ["g2g4"] && root.board.turn == .black)
        #expect(black.first?.game == "lichess/abcdefgh")
        let second = try #require(white.first).root()
        #expect(second.board.turn == .white && second.moves.count == 1)
        try await importer.remove()
        let gone = try await importer.pending(.mate, range: 1000...1600, limit: 10)
        #expect(gone.isEmpty)
    }

    @Test func validatesReorderedCSVBeforeFilteringAndResumesAtTheNextByte() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try csv([
            "mate,999,bad,bad,Low,,", // Moves and FEN are checked only in range.
            "mate,\"1601\",bad,bad,High,,\"é, \"\"quoted\"\"\"",
            "mate,999,bad,bad,Low,,é",
            ",999,bad,bad,Empty,,",
            "mate,999,bad,bad,Bad-ID,,",
            "mate,999,bad,bad,\(String(repeating: "A", count: 65)),,",
            "mate,0,bad,bad,Zero,,",
            "mate,10000,bad,bad,Huge,,",
            "mate,999x,bad,bad,Invalid,,",
            "mate,999,bad,bad,Short,",
            "mate,999,bad,bad,Extra,,,",
            "mate,999,bad,bad,Nul,,\0",
            "mate,999,bad,bad,Broken,,\"open",
            "mate,999,bad,bad,Closed,,\"end\"x"
        ])
        var bytes = try Data(contentsOf: path)
        bytes.append(contentsOf: "\r\nmate,999,bad,bad,Encoding,,".utf8)
        bytes.append(0xff)
        bytes.append(contentsOf: "\r\n".utf8)
        let checkpoint = bytes.count
        bytes.append(contentsOf: "mateIn1,+01000,g2g4 d8h4,\(setup),Black,,\r\n".utf8)
        bytes.append(contentsOf: "\"defensiveMove\",1600,h8h4 d4h4,\"\(defense)\",White,\"a,\"\"b\"\"\",".utf8)
        try bytes.write(to: path)

        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let task = Task {
            try await importer.read(path, batch: 15) { report in
                struct Cursor: Decodable { let offset: Int }
                let cursor = try? JSONDecoder().decode(Cursor.self, from: JSONEncoder().encode(report))
                #expect(cursor?.offset == checkpoint)
                #expect(report.filtered == 3 && report.rejected == 12)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let resumed = try await importer.read(path, batch: 1)
        let fresh = PuzzleImport(file: folder.appendingPathComponent("fresh"))
        #expect(try await fresh.read(path) == resumed)
        #expect(resumed.complete && resumed.rows == 17 && resumed.accepted == 2)
        let mate = try await importer.pending(.mate, range: 1000...1600, limit: 1).first
        let white = try await importer.pending(.defense, range: 1000...1600, limit: 1).first
        #expect(mate?.row == 16 && mate?.rating == 1000)
        #expect(white?.row == 17 && white?.url == "a,\"b\"")
    }

    @Test func invalidZstdTrailerCannotStageEvenACompleteCSV() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let path = try csv(["mateIn1,1000,g2g4 d8h4,\(setup),Black,,"])
        let compressed = path.appendingPathExtension("zst")
        var frame = zstdFrame(try Data(contentsOf: path))
        frame[4] |= 4 // Require a checksum, then omit it or supply a corrupt one.
        for archive in [frame, frame + Data(repeating: 0, count: 4)] {
            try archive.write(to: compressed)
            await #expect(throws: StorageError.self) { try await importer.read(compressed, batch: 1) }
            #expect(try await !importer.inventory().hasFiles)
        }
    }

    @Test func completedImportWinsOverInterruptedCopy() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let mate = "mateIn1,1000,g2g4 d8h4,\(setup),Black,https://lichess.org/game/abcdefgh/black#3,"
        let alt = "defensiveMove,1600,h8h4 d4h4,\(defense),White,,"
        let path = try csv([mate, alt])
        let task = Task {
            try await importer.read(path, batch: 1) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let completed = try await importer.read(csv([mate], name: "b"))
        #expect(completed.accepted == 1)
        let rows = try await importer.pending(.mate, range: 1000...1600, limit: 10)
        #expect(rows.count == 1 && rows[0].game == "lichess/abcdefgh")
        try await importer.finish(rows[0])
        let resumed = try await importer.read(path)
        #expect(resumed.accepted == 1 && resumed.duplicates == 1 && resumed.eligible == [.defense: 1])
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 10).isEmpty)
        let inventory = try await importer.inventory()
        #expect(!inventory.partial && inventory.imported == 2)
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("refs"))
        try await store.removeImports(importer)
        #expect(try await !importer.inventory().hasFiles)
        let free = try Connection.transaction(path: folder.appendingPathComponent("rows").path) {
            try $0.number("PRAGMA freelist_count")
        }
        #expect(free == 0)
    }

    @Test @MainActor func personalSkillAvailableAsSoonAsProofExists() async throws {
        let raw = """
        [Event "Synthetic"]
        [EndDate "2025.01.01"]
        [EndTime "12:00:00"]
        [Timezone "UTC"]

        1.f3 e5 2.g4 Nc6 1-0
        """
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let finished = try #require(game.finishedAt)
        let item = LibraryGame(game: game, side: .black, imported: finished)
        let best = "d8h4", played = "b8c6"
        let assessment = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "Fixture",
            detail: "", stable: true, grade: .miss, material: .init([], .clear, "Fixture"),
            witness: SearchWitness(discovery: best, best: [best], played: [played]))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: finished), at: 3, in: item)
        func ready(_ skill: ExampleSkill) -> Int {
            PersonalPuzzles(games: [item], analyses: [item.id: job], practice: Practice(), now: finished, skill: skill).ready
        }
        #expect(ready(.mate) == 0)
        try job.recordPuzzle(.unique([.engine(gap: 300, runner: [played])]), at: 3, in: item)
        #expect(ready(.mate) == 1)
        #expect(ready(.defense) == 0)
        let focus = ExampleFocus(games: [item], analyses: [item.id:job], practice: Practice())
        #expect(focus.games == 1 && focus.misses[.mate] == 1)
        #expect(focus.chances[.mate] == 1 && focus.ranked.isEmpty)
        #expect(focus.select(from: [.defense, .mate], ticket: 0) == .defense)
        #expect(focus.select(from: [.defense, .mate], ticket: 1) == .mate)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        library.useTemporaryLibrary()
        library.games = [item]
        library.analyses = [item.id: job]
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let turn = try await library.drawMix(excluding: [], range: 1000...1600, store: store)
        guard case let .personal(id, exercise) = turn else { Issue.record("Missing personal puzzle"); return }
        #expect(library.practice.active?.puzzleSet == id)
        #expect(exercise == .game(item.id, 3))
        #expect(library.finishMixTurn(id))
        #expect(library.practice.attempts.isEmpty)
    }

    @Test func promotionAndMissingHistory() throws {
        let promotion = row("A", "7k/P7/8/8/8/8/P7/K7 b - - 0 1", "h8h7 a7a8q", "fork")
        try promotion.validateContinuation(from: promotion.root())
        let old = setup.replacingOccurrences(of: "0 2", with: "8 20")
        #expect(throws: ImportIssue.self) { try row("B", old, "g2g4 d8h4", "mate").root() }
        let reset = setup.replacingOccurrences(of: "0 2", with: "2 20")
        #expect(try row("C", reset, "g2g4 d8h4", "mate").root().clock == 0)
        #expect(ExampleSkill.nominations("trappedPiece hangingPiece") == [.hanging])
        #expect(ExampleSkill.nominations("defensiveMove pin fork skewer mateIn5 hangingPiece endgame") == ExampleSkill.allCases)
    }

    @MainActor @Test func cancelledRefillLeavesCandidatePending() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let importer = PuzzleImport(file: folder.appendingPathComponent("import"))
        let file = try csv(["mateIn1,1000,g2g4 d8h4,\(setup),Black,,"])
        _ = try await importer.read(file)
        let engine = LocalEngine()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.prepareExamples(skill: .mate, source: .all, range: 1000...1600,
                                                   engine: engine, importer: importer, limit: 1)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 1).count == 1)
        #expect(try await store.exampleSummary().verified.isEmpty)
        let result = try await store.prepareExamples(skill: .mate, source: .all, range: 1000...1600,
                                                     engine: engine, importer: importer, limit: 1)
        #expect(result.checked == 1 && result.verified[.mate] == 1)
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 1).isEmpty)
    }

    @MainActor @Test func publishedLineExposureHintRetryAndRemovalWithoutEngine() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = LocalEngine()
        let input = row("A", "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1", "a4a3 e6g8 f8g8 h6f7", "mate")
        let example = try #require(try input.publishedExample())
        #expect(example.skills == [.mate] && example.puzzle.proof == nil)
        #expect(example.valid && !example.puzzle.valid && !example.puzzle.eligibleForStudy)
        #expect(example.solution == ["e6g8", "f8g8", "h6f7"])
        let multiple = row("M", "6k1/8/5KQ1/8/8/8/1R4PP/8 b - - 0 1", "g8h8 g6g7", "mate")
        #expect(try multiple.publishedExample() != nil)
        #expect(try row("B", setup, "g2g4 b8c6", "mate").publishedExample() == nil)
        #expect(try row("C", setup, "g2g4 d8h4 e2e4 a7a6", "mate").publishedExample() == nil)
        var invalid = example
        invalid.solution = nil
        #expect(!invalid.valid)
        invalid.solution = ["h6f5"]
        #expect(!invalid.valid)
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("references"))
        let personal = try ReferenceExposure(games: [], practice: Practice())
        let focus = ExampleFocus(games: [], analyses: [:], practice: Practice())
        try await store.cache(example)
        let visit = try await store.invite(nil, focus: focus, excluding: personal, source: .all, range: 1000...1600)
        let invitation = try #require(visit)
        let again = try await store.invite(.mate, focus: focus, excluding: personal, source: .all, range: 1000...1600)
        #expect(again == nil)
        let best = try #require(example.puzzle.solution)
        let answer = try await engine.checkReference(example.puzzle, move: best)
        #expect(answer == nil)
        #expect(try await store.playExample(invitation, at: 0, move: nil) == .missed)
        #expect(try await store.playExample(invitation, at: 0, move: best) == .reply)
        let final = try #require(example.puzzle.board.replay(["e6g8", "f8g8"])?.last?.position.parse("h6f7"))
        #expect(try await store.playExample(invitation, at: 2, move: final) == .solved)
        let summary = try await store.exampleSummary()
        #expect(summary.results[.mate]?.attempted == 1 && summary.results[.mate]?.solved == 0)
        try await store.removeImportedExamples()
        try await store.cache(example)
        let restored = try await store.exampleSummary()
        #expect(restored.available.isEmpty && restored.results[.mate]?.attempted == 1)
        #expect(try await store.load().blindGrades.isEmpty)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1" &&
                              ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func actualDefenseBeforeSolutionAndPreviousProofRestore() async throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])).resolvingSymlinksInPath()
        let input = row("D", defense, "h8h4 d4h4", "defensiveMove")
        let line = try input.root()
        let prior = line.boards.first
        let frozen = try await EngineAnalysis.detectMaterial(executable: url, initialFEN: defense,
            prefix: line.moves.map(\.uci), probe: MaterialProbe(position: line.board, previous: prior),
            tactics: TacticalLine(root: line.board, previous: prior, previousMove: line.moves.last),
            profile: .init(.standard), worker: EngineWorker(), verify: {})
        #expect(frozen.preview?.current == true && frozen.preview?.tableProof != nil)
        #expect(frozen.preview?.example != nil)

        // CC0 Lichess puzzle 01MiZ. Validate the entire path, including
        // the independent one-solution proof and the persisted witness.
        let engine = LocalEngine()
        try await engine.connect(url)
        defer { engine.disconnect() }
        let publicPuzzle = row("01MiZ", "r1b2rk1/p1ppq3/5n1p/2p3p1/2Q1p3/2N2P2/PPP2KPP/4RB1R b - - 1 15",
                               "d7d5 c3d5 f6g4 f2g1", "defensiveMove")
        let example = try #require(try publicPuzzle.publishedExample())
        #expect(example.skills == [.defense] && example.puzzle.best == "c3d5")
        #expect(example.attack == nil && example.puzzle.proof == nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        try await store.cache(example)
        #expect(try await store.exampleSummary().available == [.defense: 1])

        // The on-disk v12 nomination from this same puzzle must remain
        // playable without relabeling the witness or losing the reservation.
        let root = try publicPuzzle.root()
        let before = root.boards.dropLast().last
        let old = try await EngineAnalysis.detectMaterial(executable: url, initialFEN: publicPuzzle.fen,
            prefix: root.moves.map(\.uci), probe: MaterialProbe(position: root.board, previous: before),
            tactics: TacticalLine(root: root.board, previous: before, previousMove: root.moves.last),
            profile: .init(.standard), worker: EngineWorker(), revision: MaterialReview.previousVersion, verify: {})
        let candidate = ReferenceCandidate(line: root, origin: try #require(example.puzzle.origins.first), priority: 0)
        let legacy = try await engine.referencePuzzle(candidate)
        let earlier = UnfamiliarExample(puzzle: try #require(legacy), skills: [.defense], attack: old.preview,
                                        rating: example.rating, game: example.game, solution: example.solution)
        let previous = ReferencePuzzleStore(file: folder.appendingPathComponent("previous"))
        try await previous.cache(earlier)
        let id = UUID()
        let history = try ReferenceExposure(games: [], practice: Practice())
        let invited = try await previous.invite(.defense, focus: nil, excluding: history, source: .all,
                                                range: 1000...1600, turnID: id)
        #expect(invited?.example.id == earlier.id)
        let saved = try await previous.dailyReference(id)
        #expect(saved?.invitation?.example.attack?.detector == MaterialReview.previousVersion)
    }
}
#endif
