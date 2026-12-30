import Foundation

/// A pairing of original targets, established without the game continuation.
/// For pins and skewers the order is near to far. Forks are unordered.
struct TacticalShape: Equatable {
    let skill: Skill
    let attacker: Int
    let first: Int
    let second: Int

    private static let directions = [(-1,-1), (-1,0), (-1,1), (0,-1), (0,1), (1,-1), (1,0), (1,1)]
    private static let jumps = [(-2,-1), (-2,1), (-1,-2), (-1,2), (1,-2), (1,2), (2,-1), (2,1)]

    // Order only. A king is never a material gain. Pawns may screen a pin.
    private static func priority(_ piece: Character) -> Int {
        switch piece.uppercased() {
        case "K": 5
        case "Q": 4
        case "R": 3
        case "N", "B": 2
        default: 1
        }
    }

    private static func scan(_ pieces: BoardPieces, from square: Int) -> [Self] {
        let piece = pieces[square]
        let role = piece.uppercased()
        let white = piece.isUppercase
        var hits = [Int]()
        var shapes = [Self]()
        for (dx, dy) in role == "N" ? jumps : directions {
            let diagonal = dx != 0 && dy != 0
            if role == "P" && (!diagonal || dy != (white ? 1 : -1)) { continue }
            if role == "B" && !diagonal || role == "R" && diagonal { continue }
            let sliding = role == "Q" || role == "R" || role == "B"
            var file = square % 8 + dx, rank = square / 8 + dy
            var front: Int?
            while (0..<8).contains(file) && (0..<8).contains(rank) {
                let target = rank * 8 + file
                let man = pieces[target]
                if man != " " {
                    guard man.isUppercase != white else { break }
                    if let front {
                        let near = priority(pieces[front]), far = priority(man)
                        if near < far {
                            shapes.append(Self(skill: .pin, attacker: square, first: front, second: target))
                        } else if near > far && far > 1 {
                            shapes.append(Self(skill: .skewer, attacker: square, first: front, second: target))
                        }
                        break
                    }
                    if priority(man) > 1 { hits.append(target) }
                    front = target
                }
                if !sliding { break }
                file += dx
                rank += dy
            }
        }
        for (i, a) in hits.enumerated() {
            for b in hits.dropFirst(i + 1) {
                shapes.append(Self(skill: .fork, attacker: square, first: min(a, b), second: max(a, b)))
            }
        }
        return shapes
    }

    /// Identify the slider behind an existing absolute pin, including a
    /// slider that is itself pinned and cannot legally take the target.
    static func pinner(of target: Int, in pieces: BoardPieces) -> Int? {
        pieces.indices.first { from in
            "RrBbQq".contains(pieces[from]) && pieces[from].isUppercase != pieces[target].isUppercase &&
                scan(pieces, from: from).contains {
                    $0.skill == .pin && $0.first == target && "Kk".contains(pieces[$0.second])
                }
        }
    }

    /// A move can uncover another piece's ray, even on an en passant capture.
    /// Castling also moves a rook. Inspect only sliders on newly vacated lines.
    static func candidates(on root: Position, move: Move, after next: Position, includeExisting: Bool = false) -> [Self] {
        let before = root.pieces, after = next.pieces
        let white = root.turn == .white
        var origins = [(move.from, move.to)]
        var vacated = [move.from]
        if before[move.from].uppercased() == "K", abs(move.from - move.to) == 2 {
            let short = move.to > move.from
            let rook = move.from + (short ? 3 : -4)
            origins.append((rook, move.from + (short ? 1 : -1)))
            vacated.append(rook)
        } else if before[move.from].uppercased() == "P", move.from % 8 != move.to % 8, before[move.to] == " " {
            vacated.append(move.from / 8 * 8 + move.to % 8)
        }
        for gap in vacated {
            for (dx, dy) in directions {
                var file = gap % 8 + dx, rank = gap / 8 + dy
                while (0..<8).contains(file) && (0..<8).contains(rank) {
                    let square = rank * 8 + file
                    let man = after[square]
                    if man != " " {
                        let role = man.uppercased()
                        if man.isUppercase == white, role == "Q" || role == (dx == 0 || dy == 0 ? "R" : "B"),
                           !origins.contains(where: { $0.1 == square }) {
                            origins.append((square, square))
                        }
                        break
                    }
                    file += dx
                    rank += dy
                }
            }
        }
        var result = [Self]()
        for (from, to) in origins {
            let shapes = scan(after, from: to)
            guard !shapes.isEmpty else { continue }
            // Historical puzzle validation allowed a moved piece to renew an existing threat.
            if (includeExisting && from != to) || (move.promotion != nil && to == move.to) {
                result += shapes
            } else {
                let prior = scan(before, from: from)
                result += shapes.filter { shape in
                    !prior.contains(Self(skill: shape.skill, attacker: from, first: shape.first, second: shape.second))
                }
            }
        }
        return result
    }
}

/// Display-only observations. A different sound move keeps its original grade.
/// Starting the tactic does not establish what the player saw or intended.
public struct TacticResult: Sendable {
    public let targets: String
    public let started: Bool
    public let converted: Bool
    /// A searched payoff reached in play, followed by a different choice.
    public let otherFollowUp: String?
    public let line: [String]
}

/// Evidence for a concrete payoff, not a claim about every legal defense.
/// Both saved searches must exploit the same pair. Their replies may differ.
struct TacticalOpportunity {
    private let history: LabLine
    private let shape: TacticalShape
    private let line: [String]
    /// Index of the verified gain in the later search, which can follow
    /// intermediate moves or unrelated captures.
    let capture: Int
    private static let horizon = 12
    private typealias Step = (position: Position, move: Move, san: String)

    // Only the reversible prefix can affect repetition before the payoff.
    private static func history(at moment: GameMoment) -> LabLine? {
        let game = moment.item.game
        let start = max(0, moment.ply - moment.position.reversibleCount)
        return try? LabLine(start: game.positions[start], moves: Array(game.moves[start..<moment.ply]))
    }

    static func confirmed(_ skill: Skill, in moment: GameMoment, assessment: Assessment) -> Self? {
        guard let history = history(at: moment) else { return nil }
        return confirmed(skill, history: history, assessment: assessment)
    }

    static func confirmed(_ skill: Skill, history: LabLine, assessment: Assessment) -> Self? {
        guard assessment.stable, assessment.grade != nil, let witness = assessment.witness,
              witness.discovery == assessment.best, witness.best.first == assessment.best else { return nil }
        return confirmed(skill, history: history, early: witness.best, late: assessment.bestLine)
    }

    static func confirmed(_ skill: Skill, history: LabLine, early: [String], late: [String]) -> Self? {
        let root = history.board
        guard !Task.isCancelled, early.count >= 3, late.count >= 3, early.first == late.first,
              root.legalMoves.count > 1, let a = root.replay(Array(early.prefix(horizon))),
              let b = root.replay(Array(late.prefix(horizon))) else { return nil }
        let opening = a[0]
        for shape in TacticalShape.candidates(on: root, move: opening.move, after: opening.position) where shape.skill == skill {
            guard credible(shape, after: opening.position),
                  payoff(shape, history: history, steps: a) != nil,
                  let gain = payoff(shape, history: history, steps: b) else { continue }
            return Self(history: history, shape: shape, line: b.prefix(gain.end).map(\.san), capture: gain.index)
        }
        return nil
    }

    /// A pass tests legal threats, never a substitute for a searched reply.
    /// A pin can pay off by exposing the rear even if the blocker is defended.
    private static func credible(_ shape: TacticalShape, after board: Position) -> Bool {
        let targets = shape.skill == .fork ? [shape.first, shape.second] : [shape.first]
        if board.inCheck {
            return targets.contains { board.pieces[$0].uppercased() == "K" }
        }
        guard let pass = board.afterPass else { return false }
        let captures = pass.legalMoves.filter { $0.from == shape.attacker }
        return targets.allSatisfy { target in
            captures.contains { $0.to == target && (shape.skill == .pin || pass.winsExchange($0, minimum: 2)) }
        }
    }

    /// Track the original attacker and victims, not just their squares.
    /// Permit intervening moves, but never credit a replacement piece,
    /// a pre-existing material lead or a capture refunded by a recapture.
    private static func payoff(_ shape: TacticalShape, history: LabLine, steps: [Step],
                               played: Bool = false) -> (index: Int, end: Int)? {
        let root = history.board
        let baseline = root.balance(for: root.turn)
        var firstPresent = true, secondPresent = true, frontMoved = false, justReleased = false
        var line = history
        for (i, step) in steps.prefix(7).enumerated() {
            guard line.ended == nil, !line.claimable, line.intendedClaims.isEmpty else { return nil }
            let move = step.move
            line.append(move)
            if i == 0 { continue }
            let before = steps[i - 1].position
            if i.isMultiple(of: 2), move.from == shape.attacker {
                let takesFirst = firstPresent && move.to == shape.first
                let takesSecond = secondPresent && move.to == shape.second
                switch shape.skill {
                case .fork: guard takesFirst || takesSecond else { return nil }
                case .pin:
                    // Moving the king or queen breaks the pin but can leave the
                    // original blocker hanging on the very next move.
                    guard (takesFirst && (secondPresent || justReleased)) || (takesSecond && frontMoved) else { return nil }
                case .skewer:
                    // The proof must reveal the rear target. In play the opponent
                    // can also decline to move the more valuable piece and lose it.
                    guard (takesSecond && frontMoved) || (played && takesFirst) else { return nil }
                default: return nil
                }
                let prior = before.balance(for: root.turn) - baseline
                let needed = max(2, 2 - prior)
                guard line.ended != .draw, needed <= 9, before.winsExchange(move, minimum: UInt8(needed)),
                      step.position.balance(for: root.turn) >= baseline + 2 else { return nil }
                guard let end = gainEnd(after: i, in: steps, history: line, minimum: baseline + 2) else { return nil }
                return (i, end)
            }
            // Comparing the boards also catches en passant and the castling rook.
            let now = step.position.pieces
            if now[shape.attacker] != before.pieces[shape.attacker] { return nil }
            if firstPresent, now[shape.first] != before.pieces[shape.first] {
                frontMoved = move.from == shape.first
                firstPresent = false
            }
            justReleased = secondPresent && now[shape.second] == " "
            if now[shape.second] != before.pieces[shape.second] { secondPresent = false }
        }
        return nil
    }

    // A countercheck can postpone the recapture. Follow replies until a
    // quiet break. Avoid extending the example with unrelated play.
    private static func gainEnd(after index: Int, in steps: [Step], history: LabLine, minimum: Int) -> Int? {
        let target = steps[index].move.to
        let side = steps[index - 1].position.turn
        var line = history
        var end = index + 1
        var countercheckPending = false
        for j in steps.indices.dropFirst(end) {
            let reply = steps[j].move
            let capture = line.board.captures(reply)
            let recapture = capture && reply.to == target
            let forced = line.board.inCheck || recapture
            // If the player has a fresh free choice, stop judging the prior tactic.
            if !forced && line.board.turn == side { break }
            let checking = steps[j].position.inCheck
            if line.board.turn != side { countercheckPending = checking }
            if !forced && !capture && !checking { break }
            line.append(reply)
            if let outcome = line.ended, outcome != .loss || line.board.turn == side { return nil }
            guard line.board.balance(for: side) >= minimum else { return nil }
            end = j + 1
            if !forced && !checking { break }
        }
        // A truncated variation cannot settle a countercheck or its follow-up.
        return countercheckPending && line.ended == nil ? nil : end
    }

    static func role(_ piece: Character) -> String {
        switch piece.uppercased() {
        case "K": "king"
        case "Q": "queen"
        case "R": "rook"
        case "B": "bishop"
        case "N": "knight"
        default: "pawn"
        }
    }

    /// Only available after both saved searches establish a payoff. The
    /// exercise answer may differ from this line, even when it is sound.
    var attacker: Int { shape.attacker }
    var pinnedSquare: Int? { shape.skill == .pin ? shape.first : nil }

    var practiceIdea: String { "\(line[0]) \(action)" }

    var action: String {
        let first = "the \(Self.role(history.board.pieces[shape.first])) on \(squareName(shape.first))"
        let second = "the \(Self.role(history.board.pieces[shape.second])) on \(squareName(shape.second))"
        switch shape.skill {
        case .fork: return "forks \(first) and \(second)."
        case .pin: return "pins \(first) to \(second)."
        default: return "skewers \(first) with \(second) behind it."
        }
    }

    func result(in moment: GameMoment, assessment: Assessment) -> TacticResult {
        let root = moment.position, game = moment.item.game
        func name(_ square: Int) -> String {
            "\(Self.role(root.pieces[square])) \(squareName(square))"
        }
        let targets = name(shape.first) + (shape.skill == .fork ? " and " : " → ") + name(shape.second)
        let actual = game.moves.dropFirst(moment.ply).prefix(Self.horizon).map(\.uci)
        let played: Self?
        if actual.first == assessment.best {
            played = self
        } else if assessment.grade == .sound, let witness = assessment.witness, witness.played.first == actual.first {
            played = Self.confirmed(shape.skill, history: history, early: witness.played, late: assessment.playedLine)
        } else { played = nil }
        var converted = false
        var otherFollowUp: String?
        if let played, let steps = root.replay(actual) {
            converted = Self.payoff(played.shape, history: history, steps: steps, played: true) != nil
            let index = played.capture
            if !converted, steps.indices.contains(index),
               steps.prefix(index).map(\.san).elementsEqual(played.line.prefix(index)),
               steps[index].san != played.line[index] {
                otherFollowUp = played.line[index]
            }
        }
        return TacticResult(targets: targets, started: played != nil, converted: converted,
                            otherFollowUp: otherFollowUp, line: line)
    }
}
