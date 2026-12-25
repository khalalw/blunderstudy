import Foundation
import TrainerCore

struct PuzzleReserves: Equatable, Sendable, Codable {
    static let defaults = PuzzleReserves()
    static let limits = 0...50
    var enabled = true
    private var targets = [String: Int]()

    init() {}

    init(data: Data) {
        if data.isEmpty {
            self = .defaults
        } else if let saved = try? JSONDecoder().decode(Self.self, from: data) {
            self = saved
            // An older all-off or uniform preset covers the two added themes.
            let original: [ExampleSkill] = [.defense, .fork, .pin, .skewer, .mate]
            if let count = targets[ExampleSkill.defense.rawValue],
               original.allSatisfy({ targets[$0.rawValue] == count }) {
                for skill in [ExampleSkill.hanging, .endgame] where targets[skill.rawValue] == nil {
                    setTarget(count, for: skill)
                }
            }
        } else {
            // A damaged preference must not turn background work back on.
            self = .defaults
            enabled = false
        }
    }

    var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)) ?? Data()
    }

    func target(for skill: ExampleSkill) -> Int {
        let value = targets[skill.rawValue] ?? 10
        return min(Self.limits.upperBound, max(Self.limits.lowerBound, value))
    }

    mutating func setTarget(_ count: Int, for skill: ExampleSkill) {
        targets[skill.rawValue] = count
    }
}

/// One planner per candidate inventory. Choosing a skill never marks a position seen.
struct ReservePlanner: Sendable {
    private var credit = [ExampleSkill: Int]()
    private var lastMulti = Set<ExampleSkill>()
    private var noCombinations = Set<ExampleSkill>()
    private var noCandidates = Set<ExampleSkill>()

    mutating func exhausted(_ skill: ExampleSkill, multi: Bool) {
        // The unrestricted query includes combinations.
        noCombinations.insert(skill)
        if !multi { noCandidates.insert(skill) }
    }

    mutating func next(reserves: PuzzleReserves, ready: [ExampleSkill: Int],
                       combinations: [ExampleSkill: Int], losses: [ExampleSkill: Double])
        -> (skill: ExampleSkill, multi: Bool)? {
        guard reserves.enabled else { return nil }
        var choice: (skill: ExampleSkill, multi: Bool)?
        var total = 0
        let peak = losses.values.max() ?? 0
        for skill in ExampleSkill.allCases {
            let target = reserves.target(for: skill)
            let count = ready[skill, default: 0]
            let needsMulti = !noCombinations.contains(skill) && combinations[skill, default: 0] < (target + 1) / 2
            guard target > 0, !noCandidates.contains(skill), count < target || needsMulti else {
                credit[skill] = nil
                lastMulti.remove(skill)
                continue
            }

            // Smooth weighted round robin. Charge for attempts, even rejected ones,
            // so a scarce skill can neither monopolize the worker nor be starved.
            // Keep the existing one-to-three point boost even when summed losses exceed one.
            let boost = losses[skill].map { peak > 0 ? max(1, Int(ceil(3 * ($0 / peak)))) : 3 } ?? 0
            let weight = 1 + (count == 0 ? 2 : 0) + (count < (target + 1) / 2 ? 1 : 0) + boost
            total += weight
            credit[skill, default: 0] += weight
            if credit[skill, default: 0] > (choice.flatMap { credit[$0.skill] } ?? Int.min) {
                let multi = needsMulti && (count >= target || !lastMulti.contains(skill))
                choice = (skill, multi)
            }
        }
        guard let choice else { return nil }
        credit[choice.skill, default: 0] -= total
        if choice.multi { lastMulti.insert(choice.skill) } else { lastMulti.remove(choice.skill) }
        return choice
    }
}

/// CSV rows carry skill tags. Database positions don't, so let both sources
/// contribute to mixed practice without letting a large scan block the CSV.
struct CandidateSupply {
    var csv = false
    var collections = false
    private var empty = Set<ExampleSkill>()
    private var noLines = Set<ExampleSkill>()
    private var combinedTurn = 0

    func next(_ skill: ExampleSkill, source: ExampleSource, multi: Bool) -> ExampleSource? {
        let tagged = csv && source != .collection && !empty.contains(skill) && !(multi && noLines.contains(skill))
        let scanned = collections && source != .lichess && !multi
        if tagged && scanned { return combinedTurn % 3 == 2 ? .collection : .lichess }
        if tagged { return .lichess }
        return scanned ? .collection : nil
    }

    mutating func record(_ skill: ExampleSkill, from source: ExampleSource, multi: Bool, combined: Bool, checked: Bool) {
        if checked {
            if combined && !multi { combinedTurn += 1 }
        } else if source == .collection {
            collections = false
        } else if multi {
            noLines.insert(skill)
        } else {
            empty.insert(skill)
        }
    }
}
