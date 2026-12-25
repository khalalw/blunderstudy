import Foundation
import TrainerCore

/// Durations within one prompt. The session budget and clocked Sparring
/// retain their own clocks. An interrupted partial move is never a decision.
struct TrainingTiming {
    enum Stage { case inactive, setup, digital, physical, both, handling, copy, interrupted }
    private var stage = Stage.inactive
    private var since: TimeInterval = 0
    private var totals = [Stage: Double]()
    private var presentation: TrainingContext.Presentation?
    private(set) var usedBoard = false

    mutating func begin(_ next: Stage, at now: TimeInterval) {
        totals[stage, default: 0] += max(0, now - since)
        since = now
        stage = next
        if next != .inactive && next != .digital { usedBoard = true }
        let current: TrainingContext.Presentation
        switch next {
        case .digital: current = .digital
        case .physical: current = .physical
        case .both: current = .mixed
        default: return
        }
        presentation = presentation == nil || presentation == current ? current : .mixed
    }

    func snapshot(physical: Bool, at now: TimeInterval) -> TrainingContext {
        var copy = self
        copy.begin(.inactive, at: now)
        func seconds(_ stage: Stage) -> Double { copy.totals[stage, default: 0] }
        // Blind practice is always silent. Sparring has its own opt-in control.
        return TrainingContext(presentation: presentation ?? (usedBoard ? .mixed : .digital),
            input: physical ? .chessnut : .screen, checkAlerts: false,
            setupSeconds: seconds(.setup),
            decisionSeconds: seconds(.digital) + seconds(.physical) + seconds(.both),
            handlingSeconds: seconds(.handling), copySeconds: seconds(.copy),
            interruptionSeconds: seconds(.interrupted))
    }
}
