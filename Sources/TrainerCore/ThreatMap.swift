import CBlunderstudy

extension Position {
    /// Geometric control includes pinned pieces and empty destinations.
    /// Use legal captures for claims about taking a piece.
    func attackers(to square: Int, by side: BoardPerspective) -> [Int] {
        guard pieces.indices.contains(square) else { return [] }
        return RustBoard.squares(in: st_attackers_to(native.state, UInt8(square), side == .black ? 1 : 0))
    }

    func pinner(of square: Int) -> Int? {
        guard pieces.indices.contains(square) else { return nil }
        let from = Int(st_pinner(native.state, UInt8(square)))
        return from < 64 ? from : nil
    }

    struct CaptureFact {
        let move: Move
        /// The victim's square. Recaptures land on move.to, even for en passant.
        let target: Int
        let recapturers: [Int]
        /// Unknown if the bounded exchange search did not finish.
        let gain: Int?
    }

    func captureFact(_ move: Move) -> CaptureFact? {
        let row = st_capture_fact(native.state, move.wire)
        guard row.target < 64 else { return nil }
        return CaptureFact(move: move, target: Int(row.target), recapturers: RustBoard.squares(in: row.recapturers),
                           gain: row.gain == .min ? nil : Int(row.gain))
    }

    func captures(of square: Int, among replies: [Move]) -> [CaptureFact] {
        replies.compactMap { reply in
            guard reply.to == square || reply.to == native.state.ep,
                  let fact = captureFact(reply), fact.target == square else { return nil }
            return fact
        }
    }
}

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
        // Each side can report both a capture and a mate for the same move.
        var rows = [STThreat](repeating: STThreat(), count: 4 * 270)
        let status = rows.withUnsafeMutableBufferPointer {
            st_threats(position.native.state, previous?.native.state ?? STBoard(), $0.baseAddress, $0.count)
        }
        hypothetical = status.hypothetical == 0 ? nil : (position.turn == .white ? .black : .white)
        incomplete = status.complete == 0
        let facts = rows.prefix(Int(status.count)).map { row in
            let san = row.gain == 0 ? withUnsafeBytes(of: row.san) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            } : nil
            return Threat(move: Move(row.move), target: Int(row.target), gain: Int(row.gain),
                          isNew: row.isNew != 0, mateSAN: san)
        }
        let mates = facts.filter { $0.mateSAN != nil }
        candidates = facts.filter { $0.mateSAN == nil }.sorted {
            if $0.isNew != $1.isNew { return $0.isNew }
            if $0.gain != $1.gain { return $0.gain > $1.gain }
            return $0.target < $1.target
        }
        let matingSides = Set(mates.map { position.pieces[$0.move.from].isUppercase })
        capturesToCheck = candidates.filter { !matingSides.contains(position.pieces[$0.move.from].isUppercase) }
        threats = mates + Self.bestPerTarget(capturesToCheck)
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
