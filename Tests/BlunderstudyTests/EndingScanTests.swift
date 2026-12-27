import Foundation
import Observation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct EndingScanTests {
    @Test func practiceSavesKeepTheScanCurrentButAnalysisAndActivationRescan() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("test.sqlite"))
        let game = try #require(PGN.parse(Data("1.e4 e5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        let scanned = try #require(BackgroundAnalysis.pendingEndingScan(library, after: nil))
        try #require(library.edit { $0.scheduleReview(.game(item.id, 0), days: 1) })
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: scanned) == nil)
        // Activation clears the previous scan even when no analysis changed.
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: nil) == scanned)
        library.checkpoint([GameAnalysis(item)])
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: scanned)?.analysis == library.analysisChangeNumber)
    }

    private func analyzedEnding(in folder: URL) async throws -> (Library, LibraryGame) {
        let library = Library()
        await library.open(file: folder.appendingPathComponent("test.sqlite"))
        let pgn = "[SetUp \"1\"]\n[FEN \"k7/8/1K6/8/8/8/8/7R w - - 0 1\"]\n\n1.Rh8# 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        var job = GameAnalysis(item)
        let move = game.moves[0].uci
        let assessment = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
            detail: "", stable: true, material: .init([], .clear, "Fixture"))
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 0, in: item)
        library.checkpoint([job])
        return (library, item)
    }

    @Test func installAfterAnEmptyScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, item) = try await analyzedEnding(in: folder)
        let tables = EndgameTables(directory: folder)
        func pending(after scan: BackgroundAnalysis.EndingScan?) -> BackgroundAnalysis.EndingScan? {
            BackgroundAnalysis.pendingEndingScan(library, after: scan, using: tables)
        }

        let initial = try #require(pending(after: nil))
        let revision = try #require(await library.refreshEndings(using: tables))
        let scanned = initial.completed(at: revision)
        #expect(pending(after: scanned) == nil)
        #expect(library.analyses[item.id]?.ending(at: 0) == nil)

        // An empty manifest exercises both publication routes without network
        // access. Only the staged set's verifier is simulated.
        let release = TableRelease(entries: [], bytes: 0)
        try await confirmation("The idle scheduler observes publication") { changed in
            let idle = withObservationTracking {
                pending(after: scanned)
            } onChange: { changed() }
            #expect(idle == nil)
            try await tables.install(from: nil, progress: { _ in }, release: { release }, verify: { _ in true })
        }
        #expect(await tables.hasSelection)
        let installed = try #require(pending(after: scanned))
        for hold in [AnalysisHold.lowPower, .hot, .sleeping, .unknown] {
            #expect(pending(after: scanned)?.permitted(hold: hold) == nil)
        }
        #expect(pending(after: scanned)?.permitted(hold: nil) == installed)
        // A failed probe must leave the work pending for the normal retry.
        #expect(await library.refreshEndings(using: tables) == nil)
        #expect(pending(after: scanned) == installed)

        // The empty set fails real verification, so selecting a folder
        // publishes a replacement. Deliver the earlier scan's result late.
        try await tables.install(from: folder, progress: { _ in }, release: { release }, verify: { _ in true })
        let late = installed.completed(at: revision)
        let replacement = try #require(pending(after: late))
        #expect(replacement.installation == installed.installation + 1)
        #expect(library.analysisChangeNumber == revision)
        let finished = replacement.completed(at: revision)
        for _ in 0..<3 {
            #expect(pending(after: finished) == nil)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func localInstallAddsExactEvidenceToAnExistingReviewOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, item) = try await analyzedEnding(in: folder)
        let tables = EndgameTables(directory: folder.appendingPathComponent("Syzygy"))
        let source = try #require(await EndgameTables.shared.installed)
        let initial = try #require(BackgroundAnalysis.pendingEndingScan(library, after: nil, using: tables))
        let revision = try #require(await library.refreshEndings(using: tables))
        let scanned = initial.completed(at: revision)
        #expect(library.analyses[item.id]?.ending(at: 0) == nil)

        try await tables.install(from: URL(fileURLWithPath: source)) { _ in }
        let next = try #require(BackgroundAnalysis.pendingEndingScan(library, after: scanned, using: tables))
        #expect(next.analysis == revision)
        let saved = try #require(await library.refreshEndings(using: tables))
        #expect(library.analyses[item.id]?.ending(at: 0)?.before == .win)
        let finished = next.completed(at: saved)
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: finished, using: tables) == nil)

        // The existing set verifies, so a second install is a no-op.
        try await tables.install(from: URL(fileURLWithPath: source)) { _ in }
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: finished, using: tables) == nil)
    }
}
