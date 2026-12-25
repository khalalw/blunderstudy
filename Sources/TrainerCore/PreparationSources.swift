#if os(macOS)
import Foundation

/// Only the prefix through the opponent's reply is eligible for verification.
/// The following move and source are for feedback after commitment.
struct PreparationSample: Sendable {
    enum Origin: Sendable {
        case personal(LibraryGame)
        case reference(ReferenceSource, ReferenceSummary)
    }

    let line: LabLine
    let example: Move
    let origin: Origin

    var label: String {
        let move = "Move \(line.board.fullmoveNumber)"
        switch origin {
        case .personal(let item):
            return "\(item.name(.white)) – \(item.name(.black)) · \(move)"
        case .reference(let source, let row):
            let credit = source.pack.map { " · " + $0.license } ?? ""
            return "\(source.name) · Game \(row.id) · \(row.white) – \(row.black) · \(move)\(credit)"
        }
    }

    func available(in games: [String: LibraryGame], analyses: [String: GameAnalysis],
                   practice: Practice? = nil) -> Bool {
        switch origin {
        case .personal(let original):
            let ply = line.moves.count
            guard let item = games[original.id], item.side == original.side,
                  item.imported == original.imported, item.game.raw == original.game.raw,
                  MaterialPool(item) == MaterialPool(original),
                  item.game.moves.indices.contains(ply), item.game.moves[ply] == example,
                  item.game.positions.first == line.boards.first,
                  item.game.moves.prefix(ply).elementsEqual(line.moves) else { return false }
            return Self.eligible(item, ply: ply, analyses: analyses, manual: practice?.schedule)
        case .reference(let source, let row):
            if let id = row.lichessID, games.values.contains(where: { $0.game.id == "lichess-" + id }) { return false }
            return !source.isArchive && (try? source.checkFile()) != nil
        }
    }

    fileprivate static func eligible(_ item: LibraryGame, ply: Int, analyses: [String: GameAnalysis],
                                     manual: [Exercise: Practice.Reminder]?) -> Bool {
        let exercise = Exercise.game(item.id, ply)
        return (item.automaticPractice || manual?[exercise]?.manual == true)
            && analyses[item.id]?.disputed(ply) != true
            && exercise.eligibleForStudy(in: [item], analyses: analyses)
    }
}

struct PreparationSearch: Sendable {
    let samples: [PreparationSample]
    let partial: Bool

    static func find(ends: [Position], side: BoardPerspective, pool: MaterialPool?, games: [LibraryGame],
                     analyses: [String: GameAnalysis], practice: Practice, sources: [ReferenceSource],
                     directory: URL, excluding: Set<String>) async throws -> Self {
        try Task.checkCancellation()
        var partial = false
        var roots = [Position]()
        var keys = Set<Data>()
        for end in ends.count > 64 ? ends.shuffled() : ends {
            try Task.checkCancellation()
            let key = end.referenceKey
            guard end.turn != side, !keys.contains(key) else { continue }
            guard roots.count < 64 else { partial = true; break }
            keys.insert(key)
            roots.append(end)
        }
        guard !roots.isEmpty else { return Self(samples: [], partial: false) }

        var samples = [PreparationSample]()
        var seen = excluding
        func consider(_ positions: [Position], _ moves: [Move], at ply: Int, origin: PreparationSample.Origin) {
            guard moves.indices.contains(ply), positions[ply].turn == side else { return }
            let key = positions[ply].practiceKey
            guard !seen.contains(key),
                  let line = try? LabLine(start: positions[0], moves: Array(moves.prefix(ply))),
                  (try? StudyProof.checkHistory(line)) != nil else { return }
            seen.insert(key)
            samples.append(PreparationSample(line: line, example: moves[ply], origin: origin))
        }

        if let pool {
            let manual = practice.schedule
            var remaining = 100_000
            personal: for item in games {
                try Task.checkCancellation()
                guard item.side == side, MaterialPool(item) == pool else { continue }
                let game = item.game
                for ply in game.moves.indices.dropFirst() {
                    try Task.checkCancellation()
                    guard remaining > 0, samples.count < 64 else { partial = true; break personal }
                    remaining -= 1
                    guard game.positions[ply].turn == side, keys.contains(game.positions[ply - 1].referenceKey),
                          PreparationSample.eligible(item, ply: ply, analyses: analyses, manual: manual) else { continue }
                    consider(game.positions, game.moves, at: ply, origin: .personal(item))
                }
            }
        }

        // A missing index must never trigger a new import, index build or download.
        var indexes = [ReferenceIndex]()
        var digests = Set<String>()
        for source in sources.count > 8 ? sources.shuffled() : sources {
            try Task.checkCancellation()
            guard !source.isArchive, digests.insert(source.id).inserted else { continue }
            guard digests.count <= 8 else { partial = true; break }
            let index = ReferenceIndex(source: source, directory: directory)
            guard let status = try? await index.status(), status.indexed > 0 else { partial = true; continue }
            if !status.complete || status.skipped > 0 { partial = true }
            indexes.append(index)
        }
        try Task.checkCancellation()
        guard !indexes.isEmpty else { return Self(samples: samples, partial: partial) }
        var personalIDs = Set<String>()
        for item in games {
            try Task.checkCancellation()
            if item.game.id.hasPrefix("lichess-") { personalIDs.insert(item.game.id) }
        }

        // Round-robin collections with staggered starting positions. A common
        // early line in one collection cannot consume the entire replay budget.
        let pairs = min(64, roots.count * indexes.count)
        if pairs < roots.count * indexes.count { partial = true }
        let pageSize = min(50, 256 / pairs)
        for pair in 0..<pairs {
            try Task.checkCancellation()
            let (pass, slot) = pair.quotientAndRemainder(dividingBy: indexes.count)
            let index = indexes[slot]
            let root = roots[(slot * roots.count / indexes.count + pass) % roots.count]
            guard let hits = try? await index.lookup(root) else { partial = true; continue }
            if hits.games.count > pageSize { partial = true }
            for var row in hits.games.prefix(pageSize) {
                try Task.checkCancellation()
                guard let game = try? await index.source.replay(row, matching: root) else { partial = true; continue }
                // A reference copy cannot bypass personal eligibility.
                if let id = game.lichessID, personalIDs.contains("lichess-" + id) { continue }
                row.lichessID = game.lichessID
                consider(game.positions, game.moves, at: row.ply + 1, origin: .reference(index.source, row))
            }
        }
        try Task.checkCancellation()
        return Self(samples: samples, partial: partial)
    }
}
#endif
