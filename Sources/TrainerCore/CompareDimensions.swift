extension CompareInsights {
    public enum Material: String, CaseIterable, Sendable {
        case ahead = "Ahead in material"
        case even = "Even material"
        case behind = "Behind in material"

        func includes(_ moment: GameMoment) -> Bool {
            let balance = moment.position.balance(for: moment.item.side)
            switch self {
            case .ahead: return balance > 0
            case .even: return balance == 0
            case .behind: return balance < 0
            }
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
