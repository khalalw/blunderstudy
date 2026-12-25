import CBlunderstudy

/// A read-only material comparison. Supply the immediate predecessor for new threats.
public struct ThreatMap: Equatable, Sendable {
    public struct Threat: Equatable, Sendable {
        public let move: Move
        /// For en passant, this is the captured pawn's square, distinct from move.to.
        public let target: Int
        public let gain: Int
        public let isNew: Bool
    }

    public struct Inspection: Equatable, Sendable {
        public let attackers: [Int]
        public let defenders: [Int]
        /// Independent of the lists above. A pinned piece can move on the pin line.
        public let pinned: [Int]
    }

    private let position: Position
    /// Include every positive capture so a refuted move cannot hide an alternative.
    public let candidates: [Threat]
    /// The strongest remaining capture per victim, prioritizing newly exposed pieces.
    public private(set) var threats: [Threat]
    /// The second side tested after a legal turn swap, if available.
    public let hypothetical: BoardPerspective?
    public let incomplete: Bool

    public init(_ position: Position, previous: Position? = nil) {
        self.position = position
        // Two standard-chess move lists, one per side.
        var rows = [STThreat](repeating: STThreat(), count: 2 * 270)
        let status = rows.withUnsafeMutableBufferPointer {
            st_threats(position.native.state, previous?.native.state ?? STBoard(), $0.baseAddress, $0.count)
        }
        hypothetical = status.hypothetical == 0 ? nil : (position.turn == .white ? .black : .white)
        incomplete = status.complete == 0
        candidates = rows.prefix(Int(status.count)).map { row in
            Threat(move: Move(row.move), target: Int(row.target), gain: Int(row.gain), isNew: row.isNew != 0)
        }.sorted {
            if $0.isNew != $1.isNew { return $0.isNew }
            if $0.gain != $1.gain { return $0.gain > $1.gain }
            return $0.target < $1.target
        }
        threats = Self.bestPerTarget(candidates)
    }

    private static func bestPerTarget(_ sorted: [Threat]) -> [Threat] {
        var seen = Set<Int>()
        return sorted.filter { seen.insert($0.target).inserted }
    }

    public func keeping(_ threats: [Threat]) -> ThreatMap {
        var result = self
        result.threats = Self.bestPerTarget(candidates.filter { threats.contains($0) })
        return result
    }

    /// Only inspect the surviving capture for each victim. A hypothetical
    /// capture must be played on the same turn-swapped board used by the scan.
    public var checkmates: Set<Move> {
        let other = hypothetical == nil ? nil : position.afterPass
        var result = Set<Move>()
        for threat in threats {
            let move = threat.move
            let onTurn = position.pieces[move.from].isUppercase == (position.turn == .white)
            guard let after = (onTurn ? position : other)?.playing(move) else { continue }
            if after.inCheck && after.legalMoves.isEmpty { result.insert(move) }
        }
        return result
    }

    public func inspect(_ square: Int) -> Inspection? {
        guard position.pieces.indices.contains(square), position.pieces[square] != " " else { return nil }
        let row = st_inspect(position.native.state, UInt8(square))
        return Inspection(attackers: RustBoard.squares(in: row.attackers),
                          defenders: RustBoard.squares(in: row.defenders),
                          pinned: RustBoard.squares(in: row.pinned))
    }
}
