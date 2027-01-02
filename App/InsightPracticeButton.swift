import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var reportRevision: Int? = nil
}

/// The displayed report can remain interactive while a new revision loads.
/// Only offer practice for the exact sample and revision that supplied its moves.
struct InsightPracticeButton: View {
    let library: Library
    let moments: [GameMoment]
    var offerConversion = false
    @Environment(\.openPractice) private var openPractice
    @Environment(\.reportRevision) private var revision
    @Environment(\.isEnabled) private var enabled
    @State private var whyUnavailable = false
    @State private var prepared: (Request, [Exercise])?

    private struct Request: Hashable {
        let revision: Int
        let positions: [Exercise]
    }

    var body: some View {
        if let revision, !moments.isEmpty,
           !library.practice.hasSavedSession, !library.labBlocksOtherPractice {
            let request = Request(revision: revision, positions: moments.map(\.id))
            let current = enabled && revision == library.changeNumber
            let items = current && prepared?.0 == request ? prepared?.1 : nil
            HStack(spacing: 8) {
                Group {
                    if let items, !items.isEmpty {
                        let label = offerConversion ? Desk.count(items.count, "move") : "\(items.count)"
                        Button("Practice \(label)", systemImage: "play.fill") {
                            library.finishPendingWrite()
                            guard enabled, revision == library.changeNumber, prepared?.0 == request, !library.labBlocksOtherPractice,
                                  !library.practice.hasSavedSession,
                                  library.beginDecisions(items.shuffled(), minutes: 0, fromInsights: true) else { return }
                            openPractice()
                        }
                        .buttonStyle(DeskButton(primary: !offerConversion))
                        .accessibilityLabel("Practice \(Desk.count(items.count, offerConversion ? "move" : "position"))")
                        .help("Start a shuffled set of up to five eligible decisions from this selection.")
                    } else if items != nil {
                        Button("None ready", systemImage: "info.circle") { whyUnavailable.toggle() }
                            .buttonStyle(QuietButton())
                            .accessibilityLabel("Why no positions are ready")
                            .popover(isPresented: $whyUnavailable) {
                                Text("Practice needs a verified answer and a choice of moves. Disputed positions, reserved boards and later reviews are skipped. You can still inspect the examples.")
                                    .frame(width: 230).fixedSize(horizontal: false, vertical: true).padding(16)
                            }
                    } else {
                        Button("Checking…", systemImage: "play.fill") {}
                            .buttonStyle(DeskButton()).disabled(true).accessibilityLabel("Checking eligible positions")
                    }
                }.frame(minWidth: offerConversion ? 140 : 115)
                if offerConversion, library.lab.current == nil {
                    EndgameConversionButton(library: library, moments: moments, revision: revision)
                        .id(request)
                        .disabled(!current)
                }
            }.frame(minHeight: 32)
            .task(id: current ? request : nil) {
                guard current else { return }
                let practice = library.practice, games = library.games, analyses = library.analyses
                while !Task.isCancelled {
                    let task = Task.detached(priority: .userInitiated) { [moments] in
                        let now = Date.now
                        let items = practice.insightItems(moments, games: games, analyses: analyses, now: now)
                        return (items, practice.nextReviewChange(after: now))
                    }
                    let (queue, next) = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                    guard !Task.isCancelled else { return }
                    prepared = (request, queue)
                    // A hold can expire without a library write.
                    guard next < .distantFuture else { return }
                    do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
                    catch { return }
                }
            }
        }
    }
}

/// Checking a full ending can start Stockfish. Only start work on request, and
/// cancel it if the report, selected type, sample or misses filter changes.
private struct EndgameConversionButton: View {
    let library: Library
    let moments: [GameMoment]
    let revision: Int
    @Environment(LocalEngine.self) private var engine
    @Environment(\.openLab) private var openLab
    @Environment(\.isEnabled) private var enabled
    var options = LabOptions()
    @State private var checking = false
    @State private var notice: String?

    var body: some View {
        Button(checking ? "Cancel check" : "Play out a win", systemImage: checking ? "stop.fill" : "flag.checkered") {
            checking.toggle()
        }
        .buttonStyle(DeskButton(primary: true))
        .help("Check your selected positions for a win to convert in Endgame Lab. Uses local tables or a Stockfish estimate.")
        // Workspace navigation keeps the covered report mounted.
        .onChange(of: enabled) { if !enabled { checking = false } }
        .onDisappear { checking = false }
        .task(id: checking && enabled) {
            guard checking && enabled else { return }
            defer { if !Task.isCancelled { checking = false } }
            do {
                if try await library.startEndgameConversion(moments, revision: revision, using: engine, settings: options.settings) {
                    openLab()
                } else if !Task.isCancelled {
                    notice = "No eligible win was verified in this selection. Try a different endgame type or a wider period."
                }
            } catch LabError.changed {
                if !Task.isCancelled { notice = "The report or practice session changed. Check your selection and try again." }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
        .alert("Couldn’t start an endgame", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") { notice = nil }
        } message: { Text(notice ?? "") }
    }
}
