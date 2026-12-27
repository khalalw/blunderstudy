import Foundation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct EndingScanTests {
    @Test func onlyAnalysisAndActivationRescheduleAnIdleScan() async throws {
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
        #expect(BackgroundAnalysis.pendingEndingScan(library, after: scanned) == library.analysisChangeNumber)
    }
}
