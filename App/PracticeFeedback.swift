import SwiftUI
import TrainerCore

enum PracticeMark {
    case correct, miss

    var label: String { self == .correct ? "Correct move" : "Miss" }
    static let feedbackDelay: Duration = .milliseconds(600)

    @MainActor func badge(diameter: CGFloat) -> some View {
        // Draw the glyph so VoiceOver reads the square, not the system "Close" icon.
        Path { path in
            if self == .correct {
                path.move(to: CGPoint(x: 0.26, y: 0.51))
                path.addLine(to: CGPoint(x: 0.43, y: 0.68))
                path.addLine(to: CGPoint(x: 0.74, y: 0.32))
            } else {
                path.move(to: CGPoint(x: 0.32, y: 0.32))
                path.addLine(to: CGPoint(x: 0.68, y: 0.68))
                path.move(to: CGPoint(x: 0.32, y: 0.68))
                path.addLine(to: CGPoint(x: 0.68, y: 0.32))
            }
        }
            .applying(CGAffineTransform(scaleX: diameter, y: diameter))
            .stroke(style: StrokeStyle(lineWidth: diameter * 0.11, lineCap: .round, lineJoin: .round))
            .moveBadge(color: self == .correct ? Desk.mint : MoveQuality.blunder.badgeStyle.color,
                       diameter: diameter, onBoard: true)
    }
}

// Observe the transition to a grade above the prompt, confidence and answer
// views. Reopening a saved answer or the original attempt isn't a new move.
struct PersonalVerdict: Equatable {
    let answer: UUID
    let retry: ImmediateRetry?
    let mark: PracticeMark?

    init?(_ practice: Practice) {
        guard let attempt = practice.answer, practice.confidencePrompt == nil else { return nil }
        answer = attempt.id
        retry = practice.active?.retry
        if let retry {
            switch retry.outcome {
            case .matched, .alternative: mark = .correct
            case .missed: mark = .miss
            case .unclear, nil: mark = nil
            }
        } else if attempt.hint == nil, attempt.assessment?.stable == true, let grade = attempt.score {
            mark = grade == .sound ? .correct : .miss
        } else {
            mark = nil
        }
    }

    func newMark(after old: Self?) -> PracticeMark? {
        if old?.answer == answer, old?.retry != nil, retry == nil { return nil }
        return mark
    }
}

struct PracticeFlash: Identifiable {
    let id = UUID()
    let mark: PracticeMark
}

extension View {
    func practiceFlash(_ flash: PracticeFlash?, retry: @escaping () -> Void) -> some View {
        modifier(FlashFeedback(flash: flash, retry: retry))
    }
}

extension EnvironmentValues {
    @Entry var practiceMark: PracticeMark?
}

private struct FlashFeedback: ViewModifier {
    let flash: PracticeFlash?
    let retry: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var completed: UUID?

    func body(content: Content) -> some View {
        content
            .environment(\.practiceMark, flash?.mark)
            .task(id: enabled ? flash?.id : nil) {
                guard enabled, let flash, flash.id != completed else { return }
                AccessibilityNotification.Announcement(flash.mark.label).post()
                // The final check belongs to the submitted position. Stepping
                // away and back restores the badge without another announcement.
                if flash.mark == .correct {
                    completed = flash.id
                    return
                }
                do { try await Task.sleep(for: PracticeMark.feedbackDelay) }
                catch { return }
                guard !Task.isCancelled else { return }
                // A covered board cancels the delay. Finish it only after the
                // player has returned and the same feedback is still current.
                completed = flash.id
                retry()
            }
    }
}
