#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

/// Opt in with a disposable snapshot. Output stays in the same private
/// directory. Never emit a game identifier, rating, PGN or position to CI logs.
@MainActor struct MaiaDistributionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIA_AUDIT_COPY"] != nil))
    func rankConfirmedMissesOnCopy() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MAIA_AUDIT_COPY"])
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let source = directory.appendingPathComponent("snapshot.sqlite")
        let scratch = directory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let files = FileManager.default
        try #require(source.resolvingSymlinksInPath() == source)
        try files.copyItem(at: source, to: scratch)
        defer { try? files.removeItem(at: scratch) }
        let library = Library()
        await library.open(file: scratch)
        try #require(library.ready)
        let rows = MaiaMistake.confirmed(in: library.games, analyses: library.analyses)
        try #require(!rows.isEmpty)
        let ranker = MaiaRanker()
        var counts = [0, 0, 0]
        var examples = [String]()
        do {
            for row in rows {
                let score = try await row.score(using: ranker)
                let group = (score.rank ?? 21) <= 3 ? 0 : (score.rank ?? 21) <= 8 ? 1 : 2
                counts[group] += 1
                if counts[group] <= 5 {
                    let board = row.moment.position
                    guard let best = board.parse(score.best), let first = board.parse(score.first) else {
                        throw MaiaOpponent.Failure.invalidResponse
                    }
                    examples.append([String(group), board.fen, row.moment.san, board.san(best),
                                     score.rank.map(String.init) ?? ">20", board.san(first)].joined(separator: "\t"))
                }
            }
        } catch {
            await ranker.stop()
            throw error
        }
        await ranker.stop()
        #expect(counts.reduce(0, +) == rows.count)
        let report = [counts.map(String.init).joined(separator: "\t")] + examples.sorted()
        try Data(report.joined(separator: "\n").utf8).write(to: directory.appendingPathComponent("maia.tsv"),
                                                         options: .withoutOverwriting)
    }
}
#endif
