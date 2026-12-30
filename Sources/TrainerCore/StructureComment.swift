extension MoveComment {
    /// A structural change is an observation, never a verdict.
    func structure(escape: inout String?) -> String? {
        guard !Task.isCancelled, !after.inCheck, move.promotion == nil, !san.hasPrefix("O-O"),
              !after.legalMoves.isEmpty else { return nil }
        if !after.pieces.contains(where: { "RrBbNnQq".contains($0) }) { return pawnStructure }
        return kingLine ?? kingSafety(escape: &escape) ?? pawnStructure
    }

    var captureStructure: String? {
        guard "Pp".contains(piece), before.pieces[move.to] != " ", before.captures(move),
              move.promotion == nil, !after.inCheck else { return nil }
        // Leave room for the capture itself and one concrete consequence.
        if "Pp".contains(before.pieces[move.to]), let file = activity, file.contains("-file") { return file }
        var escape: String?
        return structure(escape: &escape) ?? escape
    }

    /// A legal capture can uncover an immediate checkmate. This is a
    /// conditional line, independent of what the opponent actually played.
    var matingReplyToCapture: String? {
        guard !Task.isCancelled, !after.inCheck, !before.captures(move) else { return nil }
        for capture in after.captures(of: move.to, among: after.legalMoves) {
            let take = capture.move
            let next = after.playing(take)
            if let mate = next.native.firstMate {
                return "After \(san), taking the \(role) with \(after.san(take)) allows \(mate.notation)."
            }
        }
        return nil
    }
}

extension MoveExplanation {
    /// The vacated pawn square must be on the checking ray in both searches.
    /// Compare the same legal reply after the better move to isolate the change.
    var exposedKing: String? {
        guard let tried = played, let reply = tried.reply, let king = reply.position.checkedKing,
              reply.san.hasSuffix("+"), "Pp".contains(root.pieces[tried.first.move.from]),
              "RrBbQq".contains(reply.position.pieces[reply.move.to]),
              reply.position.attackers(to: king, by: tried.first.position.turn).contains(reply.move.to)
        else { return nil }
        let gap = tried.first.move.from, from = reply.move.to
        let dx = king % 8 - from % 8, dy = king / 8 - from / 8
        let other = best.first.position
        guard min(from, king) < gap, gap < max(from, king),
              dx * (gap / 8 - from / 8) == dy * (gap % 8 - from % 8),
              other.pieces[gap] == root.pieces[gap], other.pieces[king] == root.pieces[king],
              other.legalMoves.contains(reply.move), !other.playing(reply.move).inCheck else { return nil }
        let line = dx == 0 ? "\(squareName(gap).prefix(1))-file" : (dy == 0 ? "rank" : "diagonal")
        return "\(tried.first.san) opens the \(line) for \(reply.san)."
    }
}
