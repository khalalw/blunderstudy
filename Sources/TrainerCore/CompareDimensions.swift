extension GameMoment {
    func matches(phase: Skill?, endgameType: EndgameType?, material: CompareInsights.Material?) -> Bool {
        if let phase, phase != item.game.phases.at(ply) { return false }
        // Type describes the actual decision board. Only the material balance settles exchanges.
        if phase == .end, let endgameType, position.endgameType != endgameType { return false }
        return material?.includes(self) != false
    }
}

extension CompareInsights {
    public enum Material: String, CaseIterable, Sendable {
        case ahead = "Ahead in material"
        case even = "Even material"
        case behind = "Behind in material"

        func includes(_ moment: GameMoment) -> Bool {
            let balance = Self.balance(at: moment)
            switch self {
            case .ahead: return balance > 0
            case .even: return balance == 0
            case .behind: return balance < 0
            }
        }

        private static func balance(at moment: GameMoment) -> Int {
            let item = moment.item
            if moment.ply > 0, moment.ours {
                let before = item.game.positions[moment.ply - 1]
                let move = item.game.moves[moment.ply - 1]
                if before.captures(move), let exchange = before.captureFact(move),
                   !exchange.recapturers.isEmpty, let gain = exchange.gain {
                    // The net gain belongs to the opponent and already includes
                    // legal recaptures on the landing square, regardless of our reply.
                    return before.balance(for: item.side) - gain
                }
            }
            return moment.position.balance(for: item.side)
        }
    }

    public enum Opponent: String, CaseIterable, Sendable {
        case higher = "Higher rated"
        case similar = "Similar rating"
        case lower = "Lower rated"
        case unknown = "Unknown rating"

        func includes(_ item: LibraryGame) -> Bool {
            // Both tags come from the same game and already share a rating scale.
            func rating(_ key: String) -> Int? {
                guard let raw = item.game.tags[key], raw.utf8.allSatisfy({ (48...57).contains($0) }),
                      let value = Int(raw), (100...4000).contains(value) else { return nil }
                return value
            }
            guard let white = rating("WhiteElo"), let black = rating("BlackElo") else { return self == .unknown }
            let difference = item.side == .white ? black - white : white - black
            if difference > 100 { return self == .higher }
            if difference < -100 { return self == .lower }
            return self == .similar
        }
    }
}
