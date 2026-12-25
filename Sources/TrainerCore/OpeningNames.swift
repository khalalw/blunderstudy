import Foundation

/// Display metadata only. The review judge has its own, much smaller set of book lines.
enum OpeningNames {
    // [Pinned CC0 data and regeneration instructions](../../docs/architecture.md#opening-names).
    // Convert portable EPD to the same exact key as reference search once per process.
    static let byPosition: [Data: String] = {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: "OpeningNames", withExtension: "txt"),
              let rows = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var names = [Data: String]()
        for row in rows.split(separator: "\n") {
            let fields = row.split(separator: "|", maxSplits: 1)
            guard fields.count == 2, let board = try? Position(fen: fields[0] + " 0 1") else { continue }
            names[board.referenceKey] = String(fields[1])
        }
        return names
    }()

    static func last(in positions: [Position], tags: [String: String]) -> String? {
        for board in positions.reversed() {
            if let name = byPosition[board.referenceKey] { return name }
        }
        guard positions.first == Position() else { return nil }
        for key in ["Opening", "ECO"] {
            if let tag = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tag.isEmpty, tag != "?", tag != "-" { return tag }
        }
        return nil
    }
}
