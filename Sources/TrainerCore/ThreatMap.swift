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
    public let threats: [Threat]
    /// The second side tested after a legal turn swap, if available.
    public let hypothetical: BoardPerspective?
    public let incomplete: Bool

    public init(_ position: Position, previous: Position? = nil) {
        self.position = position
        var rows = [STThreat](repeating: STThreat(), count: 64)
        let status = st_threats(position.native.state, previous?.native.state ?? STBoard(), &rows, 64)
        hypothetical = status.hypothetical == 0 ? nil : (position.turn == .white ? .black : .white)
        incomplete = status.complete == 0
        threats = rows.indices.compactMap { target -> Threat? in
            let row = rows[target]
            guard row.gain > 0 else { return nil }
            return Threat(move: Move(row.move), target: target, gain: Int(row.gain), isNew: row.isNew != 0)
        }.sorted {
            if $0.gain != $1.gain { return $0.gain > $1.gain }
            if $0.isNew != $1.isNew { return $0.isNew }
            return $0.target < $1.target
        }
    }

    public func inspect(_ square: Int) -> Inspection? {
        guard position.pieces.indices.contains(square), position.pieces[square] != " " else { return nil }
        let row = st_inspect(position.native.state, UInt8(square))
        return Inspection(attackers: RustBoard.squares(in: row.attackers),
                          defenders: RustBoard.squares(in: row.defenders),
                          pinned: RustBoard.squares(in: row.pinned))
    }
}
