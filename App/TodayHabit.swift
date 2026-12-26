import SwiftUI
import TrainerCore

struct TodayHabit: View {
    let library: Library
    @State private var habit: PracticeHabit?
    @State private var expanded = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let habit, let advice = advice(for: habit.context) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("THIS WEEK’S HABIT").font(Desk.caption).foregroundStyle(Desk.muted)
                    Text(advice.title).font(.trainingTitle).accessibilityAddTraits(.isHeader)
                    Text(action(advice.action, habit.reflection?.reason))
                        .foregroundStyle(Desk.muted)
                    DisclosureGroup("Why this habit?", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(habit.context.title) · \(habit.pool.label)")
                            Text("Based on \(habit.misses) misses in \(habit.decisions) decisions across \(habit.games) games at \(habit.clock).")
                            Text("You missed more often here than on your other graded moves in this group. A gap this large is unlikely to occur by chance.")
                            if let reflection = habit.reflection {
                                Text("You chose “\(reflection.reason.rawValue)” on \(reflection.count) of \(reflection.total) practice reflections in the last 30 days. That shaped the advice.")
                            }
                            Text(habit.approximateDates
                                 ? "Some games have only a start time or PGN date. This came up in at least 11 distinct decisions, with misses in four or more games. Each graded board counts once."
                                 : "In up to 20 recent games, this came up in at least 10 distinct earlier decisions, with misses in three or more games and another miss in the newest fifth. Each graded board counts once.")
                        }
                        .font(.callout).foregroundStyle(Desk.muted).padding(.top, 6)
                    }
                    .foregroundStyle(Desk.accent).padding(.top, 4)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Desk.inset, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .task(id: enabled, priority: .utility) {
            guard enabled else { return }
            var revision: Int?
            var day: Date?
            // Take one snapshot on arrival, then coalesce background analysis
            // checkpoints. Changing the position on Today never drives a hint.
            while !Task.isCancelled {
                let today = Calendar.current.startOfDay(for: .now)
                if revision != library.changeNumber || day != today {
                    revision = library.changeNumber
                    day = today
                    let result = await library.practice.suggestedHabit(games: library.games, analyses: library.analyses)
                    guard !Task.isCancelled else { return }
                    if habit != result { expanded = false }
                    habit = result
                }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func action(_ prompt: String, _ reason: PracticeReason?) -> String {
        switch reason {
        case .unseen: "Scan every piece your opponent’s last move attacked. " + prompt
        case .misjudged: "Test your idea against their strongest reply. " + prompt
        case .rushed: "Pause for one breath before moving. " + prompt
        case .plan: "Name one goal for this move. " + prompt
        case nil: prompt
        }
    }

    private func advice(for context: DecisionContext) -> (title: String, action: String)? {
        switch context {
        case .skill(.opening): ("Check their threat first", "Before developing a piece, ask what their last move attacked.")
        case .skill(.middle): ("Checks and captures first", "Before a quiet move, look for forcing moves for both sides.")
        case .skill(.end): ("Picture the pawn race", "Before trading, count how many moves each king needs to reach the pawns.")
        case .skill(.check): ("Find every escape", "Before moving the king, check whether you can capture the attacker or block the check.")
        case .conversion: ("Look one move past the trade", "Picture the position after the recapture and check that it still wins.")
        case .holding: ("Find a way to hold", "Before trading, look for a way to stop the next pawn advance.")
        default: nil
        }
    }
}
