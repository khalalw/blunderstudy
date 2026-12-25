import SwiftUI
import TrainerCore

/// The comparison changes only the board being displayed. Continue always follows the submitted move.
struct CoachNote: View {
    let lesson: LabLesson
    @Binding var comparing: Bool
    var heading: String? = nil

    var body: some View {
        let example = comparing ? lesson.alternative ?? lesson.played : lesson.played
        VStack(alignment: .leading, spacing: 10) {
            if let other = lesson.alternative {
                Picker("Compare moves", selection: $comparing) {
                    Text("You · \(lesson.played.notation)").tag(false)
                    Text("Compare · \(other.notation)").tag(true)
                }
                .deskSegments().labelsHidden()
            }
            if example.title != heading { Text(example.title).font(.headline) }
            Text("\(example.notation) · \(example.outcome.rawValue) · \(lesson.exact ? "Tablebase" : "Stockfish estimate")")
                .foregroundStyle(Desk.accent).font(Desk.caption)
            Text(example.detail).fixedSize(horizontal: false, vertical: true)
            if let scope = lesson.scope {
                Text(scope).font(.callout).foregroundStyle(Desk.muted)
            }
        }
    }
}
