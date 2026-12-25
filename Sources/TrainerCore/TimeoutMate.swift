import CBlunderstudy

public extension Position {
    /// Ask whether the non-flagging side has mating potential even if the
    /// opponent cooperates. Only a proved impossibility gives a timeout draw.
    func canPossiblyMate(_ side: BoardPerspective) -> Bool {
        st_possible_mate(native.state, side == .black ? 1 : 0) != 0
    }
}

extension LabLine {
    /// Carry repetition history through forced moves. After a pawn move or
    /// capture no earlier position can recur, so the board alone suffices.
    var forcedContinuation: Self {
        var line = self
        while line.ended == nil {
            let moves = line.board.legalMoves
            guard moves.count == 1 else { break }
            line.append(moves[0])
            if line.clock == 0 { break }
        }
        return line
    }

    public func canPossiblyMate(_ side: BoardPerspective) -> Bool {
        let line = forcedContinuation
        return line.ended != .draw && line.board.canPossiblyMate(side)
    }
}
