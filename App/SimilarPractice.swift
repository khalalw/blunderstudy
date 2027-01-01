import SwiftUI
import TrainerCore

/// Keep the current attempt and its clock mounted behind the same workspace
/// cover as game replay. No personal review card belongs to this short set.
struct SimilarPracticeLink: View {
    let library: Library
    let exercise: Exercise
    @Binding var playback: UUID?
    @Environment(\.isEnabled) private var enabled

    private struct Search: Equatable {
        let exercise: Exercise
        let snapshot: PracticeSnapshot
    }
    @State private var running: Search?
    @State private var prepared: SimilarDecisions?
    @State private var selected: SimilarDecisions?

    var body: some View {
        let request = Search(exercise: exercise, snapshot: library.practiceSnapshot)
        // Finish one search during a burst of checkpoints, then pick up the
        // latest revision. Switching exercises cancels immediately.
        let active = running.flatMap { $0.exercise == exercise ? $0 : nil } ?? request
        VStack(alignment: .leading, spacing: 8) {
            if let set = prepared, set.id == exercise {
                Divider()
                Text("\(set.title) · \(set.others.count + 1) games")
                    .font(.callout.weight(.semibold))
                Button("Practice similar positions", systemImage: "square.stack") {
                    library.finishPendingWrite()
                    guard set.current(in: library) else { return }
                    playback = nil
                    selected = set
                }
                .buttonStyle(DeskButton(wide: true))
                .help("Try a shuffled set from your games without changing your score or review dates.")
            }
        }
        .workspaceDestination(item: $selected) { SimilarPractice(library: library, set: $0) }
        .task(id: enabled ? active : nil) {
            guard enabled, !Task.isCancelled else { return }
            running = request
            defer { if running == request { running = nil } }
            let task = Task.detached(priority: .utility) {
                [practice = library.practice, games = library.games, analyses = library.analyses, exercise] in
                practice.similarDecisions(to: exercise, games: games, analyses: analyses)
            }
            let set = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { prepared = set }
        }
    }
}

struct SimilarPractice: View {
    let library: Library
    let set: SimilarDecisions
    @Environment(\.closeWorkspace) private var close
    @State private var index = 0

    var body: some View {
        let example = set.others[index]
        if set.current(in: library),
           let decision = Decision(example.id, library: library.gamesByID) {
            let next = index + 1
            let last = next == set.others.count
            BlindReportRetry(decision: decision, solution: example.solution,
                             reveal: { library.revealedSolution(example.id) },
                             next: last ? nil : { index = next }, close: close,
                             contrast: PatternContrast(set: set, example: example, last: last))
                .id(example.id)
                .onAppear { library.sawDecision(example.id) }
                .navigationTitle("Practice   ·   \(index + 1) of \(set.others.count)")
        } else {
            VStack(spacing: 16) {
                Text("This position changed. Return to choose another set.")
                WorkspaceBackButton("Back to feedback", action: close)
            }
        }
    }
}

private extension SimilarDecisions {
    @MainActor func current(in library: Library) -> Bool {
        func valid(_ example: Example) -> Bool {
            current(example, games: library.gamesByID, analyses: library.analyses, practice: library.practice)
        }
        return valid(first) && others.allSatisfy { valid($0) }
    }
}

/// Only mounted after a sound answer or an explicit solution reveal.
struct PatternContrast: View {
    let set: SimilarDecisions
    let example: SimilarDecisions.Example
    let last: Bool
    @State private var comparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(set.title).font(.headline)
            Text(example.idea)
            if last {
                Text("You played a sound move in \(set.sound) of these \(set.others.count + 1) games.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            Button("Compare positions", systemImage: "rectangle.split.2x1") { comparing = true }
                .buttonStyle(DeskButton(wide: true))
                .workspaceDestination(isPresented: $comparing) {
                    PositionContrast(first: set.first, current: example)
                }
            if last, let skill = set.referenceSkill { UnfamiliarFollowUp(skill: skill) }
        }
    }
}

private struct PositionContrast: View {
    let first: SimilarDecisions.Example
    let current: SimilarDecisions.Example
    @Environment(\.closeWorkspace) private var close

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkspaceBackButton("Back to practice", action: close)
            Text("What changed?").font(.title2.bold())
            HStack(alignment: .top, spacing: 24) {
                column("First position", first)
                column("This position", current)
            }
        }.padding(24)
    }

    private func column(_ title: String, _ example: SimilarDecisions.Example) -> some View {
        let board = example.moment.position
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ChessBoard(position: board, side: example.moment.item.side,
                       lessonMoves: [board.parse(example.solution.best)].compactMap { $0 }, inspectPieces: true)
                .aspectRatio(1, contentMode: .fit)
            Text(example.idea).fixedSize(horizontal: false, vertical: true)
            Text("In your game · \(example.moment.san) · \(example.grade == .miss ? "Miss" : "Sound")")
                .font(.callout).foregroundStyle(Desk.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UnfamiliarFollowUp: View {
    let skill: ExampleSkill
    var store = ReferencePuzzleStore.shared
    @Environment(Library.self) private var library
    @Environment(\.isEnabled) private var enabled
    @State private var choosing = false
    @State private var invitation: ExampleInvitation?
    @State private var notice: String?
    private var resources = TodayResources()

    var body: some View {
        Button(choosing ? "Cancel" : "Try an unfamiliar position") { choosing.toggle() }
            .buttonStyle(DeskButton(wide: true))
            .help("Try a verified puzzle on this theme. Your first answer counts separately.")
            .workspaceDestination(item: $invitation) { turn in
                ReferenceTurn(seed: turn.example.puzzle, sources: resources.shelf.sources, remaining: 1, directed: false,
                              reason: turn.skill.rawValue, leave: { invitation = nil }, next: { _ in invitation = nil },
                              invitation: turn, singleInvitation: true, store: store)
                    .analysisHost("Back to practice")
            }
            .task(id: choosing && enabled) {
                guard choosing && enabled else { return }
                defer { choosing = false }
                do {
                    notice = nil
                    resources.shelf.load()
                    let inputs = (library.practiceChangeNumber, library.gamesChangeNumber)
                    let history = try await store.exposure(games: library.games, practice: library.practice)
                    guard choosing, !Task.isCancelled else { return }
                    guard inputs == (library.practiceChangeNumber, library.gamesChangeNumber) else { throw LabError.changed }
                    let turn = try await store.invite(skill, focus: nil, excluding: history, source: .all,
                                                      range: resources.range, linked: resources.linked, requiringProof: true)
                    // invite already marked the puzzle as seen. Later saves must not discard it.
                    guard choosing, !Task.isCancelled else { return }
                    invitation = turn
                    if turn == nil { notice = "No unfamiliar puzzles are ready for this theme." }
                } catch {
                    if !Task.isCancelled { notice = error.localizedDescription }
                }
            }
        if let notice { Text(notice).font(.callout).foregroundStyle(Desk.muted) }
    }
}
