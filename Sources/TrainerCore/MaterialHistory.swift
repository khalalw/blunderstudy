import Foundation

public extension LibraryGame {
    /// Keep practice games separate from imported games in both the library and progress filters.
    var sourceCategory: String {
        if isSparring { return "Sparring" }
        if game.id.hasPrefix("chesscom-") { return "Chess.com" }
        if game.id.hasPrefix("lichess-") { return "Lichess" }
        return "PGN"
    }
}

/// Review filters only. PGN metadata is unverified and cannot establish rated transfer.
public struct MaterialPool: Hashable, Sendable, Codable {
    public let source: String
    public let player: String
    public let control: String
    public let rated: String

    public init(_ item: LibraryGame) {
        source = item.sourceCategory
        let name = item.game.tags[item.side == .white ? "White" : "Black"]
        player = name?.lowercased() ?? "unknown"
        let raw = item.game.tags["TimeControl"] ?? "?"
        control = raw.hasSuffix("+0") ? String(raw.dropLast(2)) : raw
        if let flag = item.game.rated {
            rated = flag ? "Rated tag" : "Casual tag"
            return
        }
        switch item.game.tags["Rated"]?.lowercased() {
        case "yes", "true", "1": rated = "Rated tag"
        case "no", "false", "0": rated = "Casual tag"
        default: rated = "Rating status unknown"
        }
    }

    public var label: String {
        let clock = LibraryGame.clockLabel(control, source: source)
        return "\(source) · \(player) · \(clock) · \(rated)"
    }
}

public struct MaterialRow: Identifiable, Sendable {
    public let item: LibraryGame
    public let ply: Int
    public let review: MaterialReview
    public let disputed: Bool
    public var id: Exercise { .game(item.id, ply) }
    public var moment: GameMoment { GameMoment(item: item, ply: ply) }
    public var title: String { review.targetDescription(in: item.game.positions[ply]) }
    var key: String { item.game.positions[ply].practiceKey }
}

extension Position {
    var practiceKey: String {
        var fields = Array(fen.split(separator: " ").prefix(4))
        // An en passant field only distinguishes positions if the capture is legal.
        if fields[3] != "-", !legalMoves.contains(where: {
            pieces[$0.from].lowercased() == "p" && pieces[$0.to] == " " && $0.from % 8 != $0.to % 8
        }) { fields[3] = "-" }
        return fields.joined(separator: " ")
    }
}

public struct MaterialHistory: Sendable {
    public private(set) var rows = [MaterialRow]()
    public private(set) var previewOnly = [MaterialRow]()
    public private(set) var screened = 0
    public private(set) var neutral = 0
    public private(set) var total = 0
    public private(set) var games = 0
    public private(set) var complete = 0

    public init(items: [LibraryGame], analyses: [String: GameAnalysis]) {
        for item in items {
            games += 1
            let plies = item.playerPlies
            total += plies.count
            guard let job = analyses[item.id] else { continue }
            var checks = 0
            for ply in plies {
                guard let review = job.results[ply]?.assessment.material else { continue }
                guard review.current else {
                    // A dispute blocks reanalysis. Keep the correction reachable
                    // without counting the old result as a current observation.
                    if job.disputed(ply), !review.targets.isEmpty {
                        rows.append(MaterialRow(item: item, ply: ply, review: review, disputed: true))
                    }
                    continue
                }
                checks += 1
                if review.outcome == .neutral && !job.disputed(ply) {
                    neutral += 1
                    // A hypothetical defender departure is a separate lesson.
                    if let preview = job.results[ply]?.assessment.attackPreview,
                       preview.abandonedDefense != nil || preview.example != nil {
                        previewOnly.append(MaterialRow(item: item, ply: ply, review: review, disputed: false))
                    }
                    continue
                }
                if !review.targets.isEmpty {
                    rows.append(MaterialRow(item: item, ply: ply, review: review, disputed: job.disputed(ply)))
                }
            }
            screened += checks
            if checks == plies.count && checks > 0 { complete += 1 }
        }
    }

    var repeatedExposure: Bool { repeatedExposure(in: Practice()) }

    /// Used only for ordering exercises. Match the decision profile's first
    /// encounter order even when games arrive in different sync batches.
    func repeatedExposure(in practice: Practice) -> Bool {
        let eligible = rows.filter { !$0.disputed && $0.review.resolved && !practice.contested(.material, at: $0.id) }
        guard eligible.count >= 10 else { return false }
        let ordered = eligible.sorted {
            ($0.item.game.playedAt ?? .distantFuture, $0.item.id, $0.ply) <
                ($1.item.game.playedAt ?? .distantFuture, $1.item.id, $1.ply)
        }
        var seen = Set<String>()
        var games = Set<String>()
        for row in ordered {
            let item = row.item
            guard let name = item.game.tags[item.side == .white ? "White" : "Black"],
                  !name.isEmpty, name != "?", item.game.tags["TimeControl"] != nil else { continue }
            if seen.insert(row.key).inserted && row.review.outcome == .exposed { games.insert(row.item.id) }
        }
        return seen.count >= 10 && games.count >= 3
    }
}
