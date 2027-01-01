import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var openPractice: @MainActor () -> Void = {}
}

struct GameAccountButton: View {
    let library: Library
    let exercise: Exercise
    @State private var showing = false

    var body: some View {
        let last = library.practice.accounts(for: exercise).last
        Button(last?.reason?.rawValue ?? (last?.note.isEmpty == false ? "Edit game note" : "What happened?"),
               systemImage: "pencil") { showing = true }
            .sheet(isPresented: $showing) {
                AccountEditor(library: library, exercise: exercise)
            }
    }
}

private struct AccountEditor: View {
    let library: Library
    let exercise: Exercise
    @Environment(\.dismiss) private var dismiss
    @State private var reason: GameReason?
    @State private var note = ""

    var body: some View {
        let history = library.practice.accounts(for: exercise)
        VStack(alignment: .leading, spacing: 15) {
            Text("What happened in the game?").font(.title2.bold())
            Text("Optional. This records what you remember about the original move. It won’t change any scores.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Your explanation", selection: $reason) {
                Text("No reason selected").tag(GameReason?.none)
                ForEach(GameReason.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            TextField("What did you expect?", text: $note, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
                .onChange(of: note) { note = String(note.prefix(500)) }
            if !history.isEmpty {
                DisclosureGroup("Saved versions · \(history.count)") {
                    ScrollView {
                        ForEach(history.indices.reversed(), id: \.self) { i in
                            let revision = history[i]
                            VStack(alignment: .leading, spacing: 3) {
                                Text(revision.date.formatted()).font(.caption).foregroundStyle(.secondary)
                                Text(revision.reason?.rawValue ?? (revision.note.isEmpty ? "Cleared" : "Note"))
                                if !revision.note.isEmpty { Text(revision.note).textSelection(.enabled) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }.frame(height: 130)
                }
            }
            HStack {
                if !history.isEmpty {
                    Button("Clear") { reason = nil; note = "" }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if library.edit({ $0.explain(exercise, reason: reason, note: note) }) { dismiss() }
                }.keyboardShortcut(.defaultAction)
                    .disabled(reason == history.last?.reason && note == (history.last?.note ?? ""))
            }
        }.padding(24).frame(width: 420)
            .onAppear { reason = history.last?.reason; note = history.last?.note ?? "" }
    }
}

extension DecisionPattern {
    static let recurrenceRule = "A recurring theme needs 10 distinct graded positions and misses in at least 3 games. Your miss rate must be higher than on your other graded moves in this group, with a gap unlikely to occur by chance."
}

struct PatternBrowser: View {
    let library: Library
    let report: SkillReport
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.openPractice) private var openPractice
    @State private var focus: DecisionContext?
    @State private var example: PatternExample?
    @State private var filter = Filter.all
    private enum Filter: String, CaseIterable {
        case all = "All", misses = "Misses", sound = "Sound", held = "Later games", flagged = "Disputed"
        func includes(_ row: PatternExample) -> Bool {
            switch self {
            case .all: true
            case .misses: !row.disputed && row.grade == .miss
            case .sound: !row.disputed && row.grade == .sound
            case .held: row.heldOut
            case .flagged: row.disputed
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text("Decision patterns").font(.title2.bold())
                if !report.patterns.contains(where: \.recurring) {
                    Text(report.emptyMessage).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 20) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("MISSES / GRADED").font(Desk.caption).foregroundStyle(.secondary)
                        ForEach(report.patterns) { group in
                            Button {
                                focus = group.id
                                filter = .all
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(group.id.title).fontWeight(.medium)
                                    Text("\(group.misses) / \(group.resolved)   ·   \(group.recurring ? "Recurring" : "Exploring")")
                                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                    .background(selected?.id == group.id ? Desk.accent.opacity(0.13) : Desk.inset,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(selected?.id == group.id ? .isSelected : [])
                        }
                    }
                }.frame(width: 198)
                if let group = selected { detail(group).id(group.id) }
            }
        }.padding(22).background(Desk.base)
            .workspaceDestination(item: $example) { row in
                PatternReview(library: library, row: row)
            }
    }

    private var selected: DecisionPattern? {
        report.patterns.first { $0.id == focus } ?? report.patterns.first
    }

    private func detail(_ group: DecisionPattern) -> some View {
        let rows = group.examples.filter(filter.includes)
        let queue = group.reviewItems(practice: library.practice, games: library.games, analyses: library.analyses)
        let missed = group.examples.filter { $0.grade == .miss && !$0.disputed }
        let replies = missed.compactMap(\.reply).filter { [.missed, .partial, .full].contains($0) }
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(group.id.title).font(.title3.bold())
                Spacer()
                if !queue.isEmpty && !library.practice.hasSavedSession && !library.labBlocksOtherPractice {
                    Button("Practice \(queue.count)", systemImage: "play.fill") {
                        if library.beginDecisions(queue.shuffled(), minutes: 0) {
                            dismiss()
                            openPractice()
                        }
                    }.buttonStyle(DeskButton(primary: true))
                }
            }
            Text(group.id.test).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 7) {
                Text("\(Desk.count(group.misses, "miss", plural: "misses")) across \(Desk.count(group.missGames, "game"))  ·  \(group.resolved - group.misses) sound  ·  \(Desk.count(group.games, "game")) graded")
                    .fontWeight(.medium)
                Text("\(group.unclear) unclear  ·  \(group.disputed) disputed  ·  \(group.repeats) repeat boards excluded")
                let replyCount = replies.isEmpty ? "No classified replies" :
                    "\(replies.filter { $0 == .missed }.count) of \(replies.count) classified replies unpunished"
                Text("\(missed.filter(\.won).count) misses in wins  ·  \(replyCount)")
                if group.later > 0 {
                    Text("Earlier \(group.earlierMisses)/\(group.earlier) missed  ·  Newest fifth \(group.laterMisses)/\(group.later) missed")
                } else { Text("No independent decisions in later dated games.") }
                Text(group.id == .material ? "Attacks are selected separately for practice." :
                        group.id.provisional ? "Experimental · excluded from automatic targeting" :
                        group.eligibleForFocus ? "Repeated in later games · eligible for daily focus" :
                        group.recurring ? "Recurring · needs more evidence for daily focus" :
                        DecisionPattern.recurrenceRule)
                    .foregroundStyle(.secondary)
            }.font(.callout).monospacedDigit().deskPanel(12)
            SegmentedChoice(title: "Examples", selection: $filter,
                            options: Filter.allCases.map { ($0.rawValue, $0) })
            if rows.isEmpty {
                Text("No decisions match this filter.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            Button {
                                focus = row.context
                                example = row
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("vs. \(row.moment.item.opponent) · \(row.moment.item.date)").lineLimit(1)
                                        let reason = library.practice.accounts(for: row.id).last?.reason
                                        Text("Move \(row.moment.ply / 2 + 1) · \(row.moment.san)" +
                                             (reason.map { " · You said “\($0.rawValue)”" } ?? ""))
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(row.disputed ? "Disputed" : row.grade?.rawValue.capitalized ?? "Unclear")
                                        .foregroundStyle(row.grade == .miss && !row.disputed ? Desk.accent : Color.secondary)
                                    Image(systemName: "chevron.right").font(.caption)
                                }.padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PatternReview: View {
    let library: Library
    let row: PatternExample
    private var context: DecisionContext { row.context }
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(LocalEngine.self) private var engine
    @State private var step = 1
    @State private var alternative = false
    @State private var request: UUID?
    @State private var status: String?
    @State private var game = false

    var body: some View {
        let moment = row.moment, item = moment.item
        let job = library.analyses[item.id]
        let review = job?.results[moment.ply]
        let contested = library.practice.contested(context, at: row.id)
        let line = alternative ? review?.assessment.bestLine ?? [] : [item.game.moves[moment.ply].uci]
        TrainingLayout(inspectorWidth: 285) {
            LineBoard(position: moment.position, side: item.side, line: line, step: $step)
        } inspector: {
            VStack(alignment: .leading, spacing: 13) {
                WorkspaceBackButton(wide: true) { dismiss() }
                Text(context.title).font(.title3.bold())
                Text("Played \(moment.san) · Game result \(item.result)")
                if let review {
                    Text("\(review.engine) · \(review.checked.formatted())").font(.caption).foregroundStyle(.secondary)
                    if let job, context.exact {
                        EndingComparison(item: item, job: job, index: moment.ply)
                    } else if context == .material {
                        Text(review.assessment.material?.reason ?? "Awaiting evidence")
                    } else { Text(review.assessment.detail) }
                    Button(alternative ? "Show played move" : "Compare with saved best") {
                        if !alternative { library.revealedSolution(row.id) }
                        alternative.toggle()
                        step = 1
                    }
                    if alternative, !contested {
                        SimilarPracticeLink(library: library, exercise: row.id, playback: .constant(nil))
                    }
                }
                if let episode = job?.episode(at: moment.ply) {
                    EpisodeButton(library: library, episode: episode)
                }
                GameAccountButton(library: library, exercise: row.id)
                Divider()
                Button(contested ? "Restore finding" : "Dispute finding") {
                    library.edit { $0.toggleFinding(context, at: row.id) }
                }
                if request != nil {
                    Button("Cancel recheck") { request = nil }
                } else {
                    Button("Recheck move") { request = UUID() }
                        .disabled(engine.url == nil || library.busy != nil)
                }
                if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
                Button("Open game") { game = true }
            }
        }
        .onAppear { library.sawDecision(row.id) }
        .workspaceDestination(isPresented: $game) { MomentReview(library: library, moment: moment, title: "Decision patterns") }
        .task(id: request) {
            guard let id = request else { return }
            status = nil
            do {
                try await library.checkMove(moment.ply, in: item, using: engine)
                guard !Task.isCancelled, id == request else { return }
                status = "Move rechecked. Disputes and notes are preserved."
                alternative = false
                step = 1
            } catch is CancellationError {
                // A superseded check has no result to show.
            } catch {
                guard !Task.isCancelled, id == request else { return }
                status = error.localizedDescription
            }
            if id == request { request = nil }
        }
    }
}
