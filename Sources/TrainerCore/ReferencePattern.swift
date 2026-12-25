#if os(macOS)
import Foundation

/// A diagram of constraints, independent of board orientation. A blank square
/// is unrestricted unless explicitly marked empty. Kings need not be specified.
public struct ReferencePattern: Equatable, Sendable {
    public enum Rule: Hashable, Sendable {
        case any, empty, occupied, piece(Character), excluding(Character)

        fileprivate var mask: UInt16 {
            switch self {
            case .any: return 0x1fff
            case .empty: return 1
            case .occupied: return 0x1ffe
            case .piece(let piece), .excluding(let piece):
                guard let index = Array("PNBRQKpnbrqk").firstIndex(of: piece) else { return 0 }
                let bit: UInt16 = 1 << (index + 1)
                return self == .piece(piece) ? bit : 0x1fff ^ bit
            }
        }
    }

    public enum IsolatedQueenPawn: UInt8, Sendable {
        case off, white, black, either
    }

    public var isolated = IsolatedQueenPawn.off
    public var turn: BoardPerspective?
    private var squares = [Rule](repeating: .any, count: 64)
    public init() {}

    public subscript(square: Int) -> Rule {
        get { squares[square] }
        set { squares[square] = newValue }
    }

    public var isEmpty: Bool { self == Self() }

    fileprivate var masks: [UInt16] { squares.map(\.mask) }

    /// Independent replay check on a fully materialized board.
    func matches(_ position: Position) -> Bool {
        guard turn == nil || turn == position.turn else { return false }
        let pieces = position.pieces
        func isolatedPawn(_ pawn: Character) -> Bool {
            var found = false
            for rank in 0..<8 {
                if pieces[rank * 8 + 2] == pawn || pieces[rank * 8 + 4] == pawn { return false }
                if pieces[rank * 8 + 3] == pawn { found = true }
            }
            return found
        }
        switch isolated {
        case .off: break
        case .white: guard isolatedPawn("P") else { return false }
        case .black: guard isolatedPawn("p") else { return false }
        case .either: guard isolatedPawn("P") || isolatedPawn("p") else { return false }
        }
        for (square, rule) in squares.enumerated() {
            switch rule {
            case .any: continue
            case .empty: if pieces[square] != " " { return false }
            case .occupied: if pieces[square] == " " { return false }
            case .piece(let piece): if pieces[square] != piece { return false }
            case .excluding(let piece): if pieces[square] == piece { return false }
            }
        }
        return true
    }
}

public extension ReferenceSource {
    /// Read packed main lines in source order, one bounded batch at a time.
    /// This covers even unindexed games. Stop after one page plus a lookahead.
    func search(_ pattern: ReferencePattern, filter: ReferenceFilter = .init(), after: Int = -1,
                progress: @Sendable (Int) -> Void = { _ in }) async throws -> [ReferenceSummary] {
        let allowed = pattern.masks
        guard !pattern.isEmpty, !allowed.contains(0) else { throw StorageError("Choose a piece, square or pawn structure.") }
        let turn: UInt8 = pattern.turn == nil ? 0 : pattern.turn == .white ? 1 : 2
        var cursor = after
        var checked = 0
        var matches = [ReferenceSummary]()
        let limit = 512
        repeat {
            try Task.checkCancellation()
            let batch = try await chunk(after: cursor, limit: limit, filter: filter)
            for record in batch {
                try Task.checkCancellation()
                checked += 1
                if let hit = try record.firstMatch(allowed: allowed, turn: turn, isolated: pattern.isolated.rawValue) {
                    matches.append(hit)
                    if matches.count == 51 { break }
                }
                cursor = record.id
            }
            progress(checked)
            if matches.count == 51 || batch.count < limit { break }
        } while cursor < maximumID
        try Task.checkCancellation()
        try checkFile()
        return matches
    }

    func replay(_ summary: ReferenceSummary, matching pattern: ReferencePattern) async throws -> ReferenceGame {
        let game = try await replay(summary)
        guard game.positions.firstIndex(where: pattern.matches) == summary.ply else {
            throw StorageError("This game no longer matches the pattern. Search again.")
        }
        return game
    }

    /// Create a standalone study. The immutable reference and personal game
    /// history stay untouched. Only the selected prefix enters the notebook.
    func study(_ summary: ReferenceSummary, at ply: Int, diagram: Bool = false) async throws -> Study {
        guard !isArchive, let row = try await records([summary.id]).first else { throw LabError.unavailable }
        let game = try ReferenceGame(row)
        guard game.positions.indices.contains(ply), diagram || ply <= 128 else { throw LabError.invalid }
        var metadata = LabMetadata(title: String("\(row.summary.white) – \(row.summary.black)".prefix(160)))
        metadata.source = String(name.prefix(240))
        let location = "Game \(summary.id) · Ply \(ply)"
        metadata.location = "\(location) · \(id)"
        metadata.notes = String(row.summary.event.prefix(240))
        if let pack {
            metadata.notes += "\n\(pack.sourceURL.absoluteString)\n\(pack.license) · \(pack.licenseURL.absoluteString)"
        }
        try Task.checkCancellation()
        // The original document retains the full collection fingerprint.
        // Keep only the human-readable location in the editor and list.
        if diagram {
            var value = try Study(position: game.positions[ply], metadata: metadata)
            value.metadata.location = location
            return value
        }
        let root = game.positions[0]
        let moves = game.san.prefix(ply).joined(separator: " ")
        let pgn = "[SetUp \"1\"]\n[FEN \"\(root.fen)\"]\n[Result \"*\"]\n\n\(moves) *"
        var value = try Study(position: root, metadata: metadata, annotatedPGN: pgn)
        value.metadata.location = location
        value.go(game.moves.prefix(ply).map(\.uci))
        guard value.path.count == ply, value.position(in: nil) == game.positions[ply] else { throw LabError.invalid }
        return value
    }
}
#endif
