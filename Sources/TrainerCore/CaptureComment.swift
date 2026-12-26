extension MoveComment {
    /// Only condense a bare description of the same capture. A verified
    /// gain, promotion or other consequence still explains the difference.
    func alternativeCapture(_ better: Move, action: String) -> String? {
        guard move != better, before.captures(move), before.captures(better) else { return nil }
        func target(_ capture: Move) -> Int {
            // En passant removes a pawn beside the mover, not on the landing square.
            before.pieces[capture.to] == " " ? capture.from / 8 * 8 + capture.to % 8 : capture.to
        }
        let square = target(move)
        guard square == target(better) else { return nil }
        let victim = TacticalOpportunity.role(before.pieces[square])
        let notation = before.san(better)
        let suffix = better.to == square ? "" : " en passant"
        guard action == "\(notation) takes the \(victim)\(suffix)." ||
                action == "\(notation) takes back the \(victim)." else { return nil }
        return captureLead("taking with \(notation)\(suffix) was better.")
    }

    /// A tactic, positional change or saved refutation can explain a capture
    /// without naming its victim. Read that fact from the board before the move.
    func captureLead(_ text: String) -> String {
        guard before.captures(move), !text.isEmpty else { return text }
        let victim = TacticalOpportunity.role(before.pieces[move.to])
        let take = "takes the \(victim)"
        let san = self.san
        // Direct captures, trades and verified wins already name the piece.
        if text.hasPrefix("\(san) \(take)") || text.hasPrefix("Takes the \(victim)") ||
            text.hasPrefix("Takes back the \(victim)") || text.hasPrefix("Trades ") ||
            text.hasPrefix("Wins ") { return text }

        let suffix = before.pieces[move.to] == " " ? " en passant" : ""
        let lead = "\(san) \(take)\(suffix)"
        if text.hasPrefix(san + " ") {
            let action = text.dropFirst(san.count + 1)
            if action.hasPrefix("is "), san.hasSuffix("#") {
                return "\(lead) and delivers \(action.dropFirst(3))"
            }
            if action.hasPrefix("is stalemate.") {
                return "\(lead) and stalemates \(after.turn == .white ? "White" : "Black")" + action.dropFirst("is stalemate".count)
            }
            if action.hasPrefix("takes the opposition") {
                return "\(lead) and gains" + action.dropFirst("takes".count)
            }
            let contrast = action.hasPrefix("allows ") || action.hasPrefix("misses ")
            return lead + (contrast ? ", but " : " and ") + action
        }
        if text.hasPrefix("Attacks ") || text.hasPrefix("Threatens ") {
            return "\(lead) and " + text.prefix(1).lowercased() + text.dropFirst()
        }
        let afterMove = "After " + san
        if text.hasPrefix(afterMove + ", ") {
            return "After \(lead)" + text.dropFirst(afterMove.count)
        }
        if text.hasPrefix(afterMove + " ") {
            return "\(lead), and after" + text.dropFirst(afterMove.count)
        }
        // Preserve a qualification such as “In this line” or “Before taking back”.
        if let comma = text.firstIndex(of: ","), text[comma...].hasPrefix(", \(san) ") {
            return text[...comma] + " \(lead) and " + text[comma...].dropFirst(san.count + 3)
        }
        if text.hasPrefix("Playing ") {
            return "\(lead), but playing " + text.dropFirst("Playing ".count)
        }
        if text.contains(" was better") && !text.hasPrefix("After ") {
            return "\(lead), but \(text)"
        }
        return "\(lead). \(text)"
    }
}
