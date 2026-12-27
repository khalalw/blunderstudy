import Foundation

/// Read-only compatibility with archived promotion attempts. Validate the
/// original legal histories and retain their exposure exclusions on save.
enum ChangedPosition: String, CaseIterable, Codable, Sendable {
    case whiteBase, blackBase, whiteEdit, blackEdit

    var white: Bool { self == .whiteBase || self == .whiteEdit }
    var queen: String { white ? "c7c8q" : "c2c1q" }
    var rook: String { white ? "c7c8r" : "c2c1r" }
    var edit: String {
        switch self {
        case .whiteBase: "d5d6 a8a7"
        case .whiteEdit: "d5c6 a8a7"
        case .blackBase: "d4d3 a1a2"
        case .blackEdit: "d4e3 a1a2"
        }
    }
    var demonstrationOptions: [String] {
        (white ? ["Ka6", "Kb6", "Kb7"] : ["Ka3", "Kb3", "Kb2"]) + ["No legal reply"]
    }
    private static let whiteHistory = "b1a3 f7f5 b2b4 g7g5 e2e4 f5e4 f1b5 g8f6 b5d7 f6d7 d1g4 c7c5 b4c5 d7c5 g4g5 d8d2 c1d2 a7a5 g5c5 c8f5 d2a5 a8a5 c5f5 a5a3 f5h7 a3a2 h7e4 a2a1 e1e2 a1g1 e4b7 g1g2 b7b8 e8f7 b8f8 h8f8 h2h4 g2f2 e2f2 f8b8 h4h5 e7e6 h1h4 b8b6 h4d4 b6c6 d4d5 e6d5 f2e2 d5d4 h5h6 c6h6 e2f1 h6h5 f1f2 h5g5 f2f3 g5b5 f3e2 b5f5 e2d3 f5d5 d3c4 d5f5 c4d4 f5e5 d4e5 f7f8 e5d5 f8e8 c2c4 e8d8 c4c5 d8c8 c5c6 c8b8 c6c7 b8a8"
    private static let blackHistory = "h2h3 f7f5 b2b4 b8a6 g2g4 a6b4 g4f5 b4c2 d1c2 b7b5 a2a4 b5a4 c2a4 g7g5 f5g6 h7g6 a4d7 d8d7 a1a7 a8a7 b1a3 d7d2 c1d2 a7a3 d2e3 c8h3 f1h3 a3e3 f2e3 h8h3 h1h3 f8h6 h3h6 g8h6 e3e4 g6g5 e4e5 h6g4 g1f3 g4e5 f3g5 e5g4 e2e4 e7e5 g5e6 g4f6 e6f4 f6e4 f4d5 e4c3 d5c3 e5e4 c3e4 e8f7 e4g5 f7g6 g5f3 g6f6 f3h4 f6g5 h4f5 g5f5 e1f2 f5e5 f2f3 e5d4 f3e2 c7c5 e2d2 c5c4 d2c2 c4c3 c2b1 c3c2 b1a1"

    func history() throws -> LabLine {
        let tokens = ((white ? Self.whiteHistory : Self.blackHistory) + " " + edit).split(separator: " ").map(String.init)
        let start = Position()
        guard let frames = start.replay(tokens) else { throw LabError.invalid }
        return try LabLine(start: start, moves: frames.map(\.move))
    }

    static let roots = allCases.compactMap { try? $0.history().board }
    static let families = Set(roots.map(\.labFamily))
}

struct ChangedProof: Codable, Sendable, Equatable {
    let position: ChangedPosition
    let line: LabLine
    let winning: [String]
    let demonstration: String
    let queenLine: [String]
    let rookLine: [String]
    let catalog: String
    let revision: Int
    var survives: Bool { winning.contains(position.queen) }
}

struct ChangedVisit: Codable, Sendable, Equatable {
    let id: UUID
    let proof: ChangedProof
    let guided: Bool
    let displayed: Date
    let priorFamily: Bool
    let verdict: Bool?
    let verdictAt: Date?
    let response: String?
    let committed: Date?
    var valid: Bool {
        let position = proof.position
        guard let expected = try? position.history(), expected.boards == proof.line.boards,
              expected.moves == proof.line.moves, proof.revision == 1,
              proof.catalog == EndgameTables.catalog, proof.survives == (position != .whiteEdit),
              proof.winning.contains(position.rook), Set(proof.winning).isSubset(of: Set(expected.board.legalMoves.map(\.uci))),
              proof.queenLine.first == position.queen, proof.rookLine.first == position.rook,
              expected.board.replay(proof.queenLine) != nil, expected.board.replay(proof.rookLine) != nil,
              (verdict == nil) == (verdictAt == nil), (committed == nil) == (response == nil) else { return false }
        if !guided { return verdict == nil && (response.map { expected.board.parse($0)?.uci == $0 } ?? true) }
        return response.map { verdict != nil && position.demonstrationOptions.contains($0) } ?? true
    }
}

extension Practice {
    var changedVisits: [ChangedVisit] { measurements?.changes ?? [] }
}
