import Foundation

/// Internal names are hypotheses for calibration. Only the concrete board
/// events are surfaced. These do not change a grade, a radar axis or a deck.
enum Motif: String, CaseIterable, Sendable {
    case discovery, deflection, decoy, overload, intermediate, trap, sacrifice, removal, offer
}

struct TacticalFact: Equatable, Sendable {
    let motif: Motif
    let text: String
    let plies: Int
}

/// Input deliberately excludes the move played, its grade and game outcome.
struct TacticalLine {
    let root: Position
    let lastCapture: Int?

    init(root: Position, previous: Position? = nil, previousMove: Move? = nil) {
        self.root = root
        if let previous, let move = previousMove, previous.pieces[move.to] != " ",
           previous.legalMoves.contains(move), previous.playing(move) == root {
            lastCapture = move.to
        } else { lastCapture = nil }
    }

    /// Freeze the agreed part of two unrestricted searches before scoring.
    static func agreed(_ a: [String], _ b: [String]) -> [String] {
        Array(zip(a,b).prefix { $0 == $1 }.prefix(7).map(\.0))
    }

    func facts(_ moves: [String]) -> [TacticalFact] {
        guard !Task.isCancelled, (3...7).contains(moves.count), root.legalMoves.count > 1,
              let steps = root.replay(moves) else { return [] }
        let (_, first, firstSAN) = steps[0]
        let (_, reply, replySAN) = steps[1]
        let (_, follow, followSAN) = steps[2]
        let origin = squareName(first.from)
        let target = squareName(follow.to)
        let mate = steps[steps.count - 1]
        let defender = squareName(reply.from)
        let original = reply.to == follow.to ? reply.from : follow.to
        let mask = root.native.motifs(steps.map(\.move), lastCapture: lastCapture)
        guard !Task.isCancelled else { return [] }
        var result = [TacticalFact]()
        func add(_ motif: Motif, _ text: String, plies: Int = 3) {
            result.append(TacticalFact(motif: motif, text: text, plies: plies))
        }

        if mask & 1 != 0 {
            let acceptance = reply.to == first.to ? replySAN : steps[3].san
            add(.sacrifice, "\(acceptance) takes the piece offered by \(firstSAN). The line ends with \(mate.san).",
                plies: steps.count)
        }
        if mask & 2 != 0, steps.count == 7 {
            add(.sacrifice, "After \(replySAN) takes the offered piece, \(steps[6].san) leaves a material gain.",
                plies: 7)
        }
        if mask & 4 != 0 {
            let length = steps[2].position.legalMoves.isEmpty ? 3 : 5
            let finish = steps.prefix(length).dropFirst(2).map(\.san).joined(separator: " ")
            add(.decoy, "\(firstSAN) forces the king to capture on \(squareName(reply.to)). Mate follows with \(finish).", plies: length)
        }
        if mask & 256 != 0 {
            add(.removal, "\(firstSAN) removes the only piece that could recapture on \(target). After \(replySAN), \(followSAN) wins material.")
        }
        if mask & 512 != 0 {
            add(.intermediate, "\(firstSAN) gives check before the recapture. Every reply still allows a profitable capture on \(target).")
        }
        if mask & 1024 != 0 && mask & 1 == 0 {
            add(.offer, "\(firstSAN) allows a capture on \(squareName(first.to)). In this line the defender plays \(replySAN) instead.")
        }
        if mask & 8 != 0 {
            add(.discovery, "\(firstSAN) clears \(origin). After \(replySAN), the piece on \(squareName(follow.from)) can play \(followSAN).")
        }
        if mask & 16 != 0 {
            add(.overload, "Only the piece on \(defender) could capture on either \(squareName(first.to)) or \(target). After \(replySAN), \(followSAN) works.")
        }
        if mask & 32 != 0 {
            add(.deflection, "\(replySAN) pulls the defender off \(defender). It can no longer recapture after \(followSAN).")
        }
        if mask & 64 != 0 {
            add(.intermediate, "Before taking back on \(target), \(firstSAN) forces \(replySAN). Then comes \(followSAN).")
        }
        if mask & 128 != 0 {
            add(.trap, "\(firstSAN) attacks the piece on \(squareName(original)). It has no safe move of its own. The line continues \(replySAN) \(followSAN).")
        }
        return result
    }
}

public extension Assessment {
    /// Both matched searches must reproduce the same mechanism and defense
    /// as the independent searches. No inference from the original mistake.
    func tacticalNotes(for decision: Decision) -> [String] {
        guard stable, grade != nil, let witness, let trace = tacticalTrace, trace.count >= 3,
              trace.first == best, witness.discovery == best else { return [] }
        let screen = TacticalLine(root: decision.position, previous: decision.previous, previousMove: decision.previousMove)
        let early = screen.facts(Array(witness.best.prefix(7)))
        let late = screen.facts(Array(bestLine.prefix(7)))
        return screen.facts(trace).filter { fact in
            let prefix = trace.prefix(fact.plies)
            return witness.best.starts(with: prefix) && bestLine.starts(with: prefix)
                && early.contains(fact) && late.contains(fact)
        }.map(\.text)
    }
}
