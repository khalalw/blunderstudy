#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import TrainerCore

/// Run alone in a fresh process. macOS reports process peak RSS in bytes.
/// Restore over the full library so verification also has to read the rollback copy.
@MainActor
struct LibraryBackupScaleTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_LIBRARY_BACKUP"] == "1"))
    func threeThousandGamesAnalyzedOnBothSides() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("Source/Library.sqlite")
        let backup = folder.appendingPathComponent("Export.blunderstudy")
        let password = UUID().uuidString
        var started = ProcessInfo.processInfo.systemUptime
        func measure(_ step: String) throws {
            var info = rusage()
            try #require(getrusage(RUSAGE_SELF, &info) == 0)
            let now = ProcessInfo.processInfo.systemUptime
            print("Synthetic backup · \(step) · \(now - started) seconds · peak RSS \(info.ru_maxrss) bytes")
            started = now
        }

        try seed(LocalStore(file: source))
        try measure("fixture")
        let library = Library()
        await library.open(file: source)
        try #require(library.ready && !library.temporary && library.games.count == 3_000)
        try measure("open")
        try await library.exportBackup(to: backup, password: password)
        try measure("export")
        let preview = try await library.previewBackup(from: backup, password: password)
        try #require(preview.games == 3_000)
        try measure("preview")
        try await library.restoreBackup(preview)
        try measure("restore")
        try #require(library.games.count == 3_000)
        #expect(library.games.allSatisfy { library.analyses[$0.id]?.fullyChecked(in: $0) == true })
        let stored = try #require(try backup.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let expanded = try PortableFile.read(from: backup, password: password).count
        print("Synthetic backup · expanded \(expanded) bytes · encrypted file \(stored) bytes")
    }

    private func seed(_ store: LocalStore) throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let fixture = try String(contentsOf: url, encoding: .utf8)
        // The 20 longest synthetic games cover 64...83 plies. Reuse their legal
        // lines with distinct events, timestamps, scores and alternating sides.
        for batch in 0..<150 {
            let pgn = fixture.replacingOccurrences(of: "Synthetic ", with: "Synthetic \(batch)-")
            let games = PGN.parse(Data(pgn.utf8)).games.filter { $0.moves.count >= 64 }
            try #require(games.count == 20)
            var records = [StoredGame](), jobs = [GameAnalysis]()
            for (index, game) in games.enumerated() {
                let date = Date(timeIntervalSinceReferenceDate: Double(700_000_000 + batch * 600_000 + index * 6_000))
                let item = LibraryGame(game: game, side: batch.isMultiple(of: 2) ? .white : .black, imported: date)
                let job = try analyzed(item, seed: batch * 89 + index * 17)
                try #require(job.fullyChecked(in: item))
                records.append(item.record)
                jobs.append(job)
            }
            try store.save(adding: records, practice: JSONEncoder().encode(Practice()), revision: batch, analyses: jobs)
        }
    }

    /// Simulate matched searches using up to 16 legal plies of the played
    /// continuation. Save normal comparison, witness and player material data.
    private func analyzed(_ item: LibraryGame, seed: Int) throws -> GameAnalysis {
        let game = item.game
        let moves = game.moves.map(\.uci)
        var job = GameAnalysis(item)
        job.set(.queued)
        for ply in moves.indices {
            let line = moves[ply...].prefix(16)
            let early = Array(line.prefix(12))
            let wins = 50 + (seed + ply * 29) % 600
            let message = "info depth 20 score cp \(wins - 350) wdl \(wins) 300 \(700 - wins) pv "
            let search = try #require(SearchLine(message + line.joined(separator: " ")))
            let comparison = Comparison(best: search, played: search, practiceTolerance: false)
            var assessment = comparison.assessment(earlier: comparison)
            assessment.searchProfile = AnalysisProfile(.standard)
            assessment.comparisonBudgets = [200_000, 600_000]
            assessment.witness = SearchWitness(discovery: moves[ply], best: early, played: early)
            let score = search.expected
            assessment.scores = MatchedScores(earlyBest: score, earlyPlayed: score, best: score, played: score, agreed: true)
            let evidence = ReviewStanding(comparison)
            assessment.reviewEvidence = ReviewEvidence(early: evidence, late: evidence, playedWasBest: true)
            let mine = game.positions[ply].turn == item.side
            if mine {
                let targets = ply > 0 ? game.positions[ply].newTargets(after: game.positions[ply - 1]) : []
                assessment.material = MaterialReview(targets, targets.isEmpty ? .clear : .uncertain, "Synthetic material check")
            }
            let review = ReviewedMove(assessment: assessment, engine: "Synthetic", checked: item.imported.addingTimeInterval(Double(ply)))
            if mine { try job.record(review, at: ply, in: item, screening: true) }
            else { try job.recordReply(review, at: ply, in: item, screening: true) }
        }
        return job
    }
}
#endif
