import Foundation

public extension Practice {
    func validPuzzleHistory(in library: some GameLookup) -> Bool {
        validThinking(in: library) && validSession(in: library) &&
            attempts.allSatisfy { Self.validAttempt($0, in: library) }
    }

    func validSession(in library: some GameLookup) -> Bool {
        if let set = active {
            guard (0...set.items.count).contains(set.cursor),
                  set.submitted == nil || (answer != nil && answer?.exercise == set.current),
                  set.items.allSatisfy({ Decision($0, library: library) != nil }) else { return false }
            if set.ongoingPuzzles {
                guard set.puzzleSet != nil, set.minutes == 0, set.mixed == nil, set.retryOf == nil,
                      set.thinking == nil, set.continuous == nil, set.cursor >= set.items.count - 1 else { return false }
            }
            if let review = set.continuous {
                guard set.minutes == 0, set.thinking == nil, set.puzzleSet == nil, set.mixed == nil,
                      set.observationID != nil, (0..<(Int.max - set.items.count)).contains(review.previous),
                      !review.finished || set.current == nil,
                      !set.unscored || review.answer?.id == set.submitted else { return false }
                if let replay = review.answer {
                    guard set.unscored, Self.validAttempt(replay, in: library) else { return false }
                    if replay.hint == nil {
                        guard let decision = Decision(replay.exercise, library: library), let uci = replay.uci,
                              let move = decision.position.parse(uci), move.uci == uci,
                              replay.assessment.map({ decision.validate($0, for: move) }) ?? true else { return false }
                    }
                }
            }
        }
        if let run = active?.run {
            guard let current = active?.current, active?.submitted == nil,
                  let root = Decision(current, library: library)?.position,
                  run.position(from: root) != nil else { return false }
        }
        if let retry = active?.retry {
            guard active?.run == nil, let answer, answer.exercise == active?.current,
                  let root = Decision(answer.exercise, library: library)?.position,
                  let start = answer.retryStart, retry.run.line == start.line, retry.run.ply >= start.ply,
                  let board = retry.run.position(from: root) else { return false }
            if let check = retry.turnCheck {
                guard let uci = retry.missedMove ?? retry.run.pending, let move = board.parse(uci),
                      check.stable, check.grade == .miss, Decision.validate(check, on: board, for: move) else { return false }
            }
            if let missed = retry.missedMove {
                guard retry.outcome == nil, retry.run.pending == nil, missed != retry.run.line[retry.run.ply],
                      board.parse(missed)?.uci == missed else { return false }
            }
        }
        if let set = active, set.mixed != nil {
            guard set.puzzleSet == nil, set.run == nil, set.items.allSatisfy({ $0.gameID != nil }),
                  set.submitted == nil || (answer?.mixed?.set == set.mixed && answer?.exercise == set.current)
            else { return false }
        }
        if let set = active {
            for (exercise, prompt) in set.pairs ?? [:] where !prompt.valid(exercise, in: library) { return false }
            if set.items.contains(where: { $0.isPunishment && set.pairs?[$0] == nil }) { return false }
        }
        return true
    }

    static func validAttempt(_ attempt: Attempt, in library: some GameLookup) -> Bool {
        if let task = attempt.pair {
            guard task.valid(attempt.exercise, in: library), let puzzle = attempt.puzzle,
                  let position = Decision(attempt.exercise, library: library)?.position,
                  task.line(for: attempt.exercise).plan(position)?.line == puzzle.run.line else { return false }
        } else if attempt.exercise.isPunishment { return false }
        if let mixed = attempt.mixed {
            guard attempt.puzzle == nil, attempt.puzzleSet == nil,
                  let decision = Decision(attempt.exercise, library: library), mixed.proof.valid(decision)
            else { return false }
            if let result = attempt.assessment {
                guard let uci = attempt.uci, let move = decision.position.parse(uci),
                      decision.validate(result, for: move) else { return false }
            }
        }
        if let hint = attempt.hint {
            guard attempt.uci == nil, attempt.assessment == nil,
                  let root = Decision(attempt.exercise, library: library)?.position else { return false }
            if let run = attempt.puzzle?.run {
                guard run.pending == nil, run.position(from: root) != nil, run.line[run.ply] == hint else { return false }
            } else if root.parse(hint)?.uci != hint { return false }
            return true
        }
        guard let uci = attempt.uci else { return false }
        guard let puzzle = attempt.puzzle else { return true }
        guard let decision = Decision(attempt.exercise, library: library),
              puzzle.run.position(from: decision.position) != nil,
              puzzle.run.pending != nil || puzzle.run.ply + 1 == puzzle.run.line.count,
              puzzle.moves.first == uci, let move = decision.position.parse(uci) else { return false }
        if let result = attempt.assessment {
            guard decision.validate(result, for: move), result.bestLine == puzzle.run.line,
                  result.playedLine.starts(with: puzzle.moves) else { return false }
        }
        return true
    }
}
