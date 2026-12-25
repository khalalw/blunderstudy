import Foundation

extension ReferencePuzzleStore {
    /// Validate the immutable set once. A cancelled preview must never leave
    /// a partial catalog behind, including a cancelled exchange calculation.
    func starterPuzzles() throws -> [String: UnfamiliarExample] {
        guard includeStarters else { return [:] }
        if let starters { return starters }
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: "StarterPuzzles", withExtension: "txt"),
              let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        var rows = [String: UnfamiliarExample]()
        for record in data.split(separator: 10) {
            try Task.checkCancellation()
            guard let row = try? decoder.decode(UnfamiliarExample.self, from: record),
                  row.fromCSV, row.solution != nil, row.game != nil, row.valid,
                  row.puzzle.eligibleForStudy else { continue }
            rows[row.id] = row
        }
        try Task.checkCancellation()
        starters = rows
        return rows
    }
}
