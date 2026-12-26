import CBlunderstudy

/// Mate in one and immediate material gains. Supply the predecessor for new threats.
public struct ThreatMap: Equatable, Sendable {
    public struct Threat: Equatable, Sendable {
        public let move: Move
        /// Ring the king for mate, otherwise the victim (including en passant).
        public let target: Int
        public let gain: Int
        public let isNew: Bool
        public let mateSAN: String?
    }

    public struct Support: Equatable, Sendable {
        public let square: Int
        public let front: Int
    }

    public struct Inspection: Equatable, Sendable {
        public let attackers: [Int]
        public let defenders: [Int]
        public let supportingAttackers: [Support]
        public let supportingDefenders: [Support]
        /// Independent of the lists above. A pinned piece can move on the pin line.
        public let pinned: [Int]
    }

    private let position: Position
    /// Keep every positive exchange available to move explanations.
    public let candidates: [Threat]
    /// Stockfish only needs to check captures for sides without a mate.
    public let capturesToCheck: [Threat]
    /// All mates, followed by the strongest remaining capture per victim.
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
            Threat(move: Move(row.move), target: Int(row.target), gain: Int(row.gain),
                   isNew: row.isNew != 0, mateSAN: nil)
        }.sorted {
            if $0.isNew != $1.isNew { return $0.isNew }
            if $0.gain != $1.gain { return $0.gain > $1.gain }
            return $0.target < $1.target
        }
        // Match the exchange scan's turn-swap rules, including check and stalemate.
        let other = hypothetical == nil ? nil : position.afterPass
        let mates = [position, other].compactMap { $0 }.flatMap { board in
            Self.mates(on: board, previous: previous)
        }
        let matingSides = Set(mates.map { position.pieces[$0.move.from].isUppercase })
        capturesToCheck = candidates.filter { !matingSides.contains(position.pieces[$0.move.from].isUppercase) }
        threats = mates + Self.bestPerTarget(capturesToCheck)
    }

    private static func mates(on board: Position, previous: Position?) -> [Threat] {
        board.legalMoves.compactMap { move in
            guard let mate = mateInOne(move, on: board) else { return nil }
            let prior = previous?.turn == board.turn ? previous : previous?.afterPass
            let isNew = prior.map { mateInOne(move, on: $0) == nil } ?? false
            return Threat(move: move, target: mate.king, gain: 0, isNew: isNew, mateSAN: mate.san)
        }
    }

    private static func mateInOne(_ move: Move, on board: Position) -> (king: Int, san: String)? {
        // The current move may have been illegal in the previous position.
        guard let step = board.native.playing(move) else { return nil }
        let after = Position(step.board)
        guard after.inCheck, after.legalMoves.isEmpty, let king = after.checkedKing else { return nil }
        return (king, step.notation)
    }

    private static func bestPerTarget(_ sorted: [Threat]) -> [Threat] {
        var seen = Set<Int>()
        return sorted.filter { seen.insert($0.target).inserted }
    }

    public func keeping(_ threats: [Threat]) -> ThreatMap {
        var result = self
        let mates = self.threats.prefix { $0.mateSAN != nil }
        result.threats = mates + Self.bestPerTarget(capturesToCheck.filter { threats.contains($0) })
        return result
    }

    public var checkmates: Set<Move> {
        Set(threats.compactMap { $0.mateSAN == nil ? nil : $0.move })
    }

    public func inspect(_ square: Int) -> Inspection? {
        guard position.pieces.indices.contains(square), position.pieces[square] != " " else { return nil }
        let row = st_inspect(position.native.state, UInt8(square))
        var attacking = [Support](), defending = [Support]()
        withUnsafeBytes(of: row.front) { fronts in
            for (rear, front) in fronts.enumerated() where front < 64 {
                let support = Support(square: rear, front: Int(front))
                if position.pieces[rear].isUppercase == position.pieces[square].isUppercase {
                    defending.append(support)
                } else {
                    attacking.append(support)
                }
            }
        }
        return Inspection(attackers: RustBoard.squares(in: row.attackers),
                          defenders: RustBoard.squares(in: row.defenders),
                          supportingAttackers: attacking, supportingDefenders: defending,
                          pinned: RustBoard.squares(in: row.pinned))
    }
}
