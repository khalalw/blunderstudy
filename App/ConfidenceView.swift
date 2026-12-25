import SwiftUI
import TrainerCore

/// Sibling of the interactive board. No grading tasks, move entry or reply
/// animations are mounted while the player is making a forecast.
struct ConfidenceView: View {
    let library: Library
    let prompt: ConfidencePrompt
    let root: Position
    let inspectorWidth: CGFloat
    var draft: ThinkingDraft?
    let close: () -> Void
    @State private var failed = false
    @State private var confirming = false
    @AppStorage("confidence.reply") private var askReply = false
    @State private var reply: Int?
    @FocusState private var skipFocused: Bool

    private var endgame: Bool { library.practice.labConfidencePrompt?.id == prompt.id }

    var body: some View {
        let line = draft?.line ?? [prompt.move]
        TrainingLayout(inspectorWidth: inspectorWidth, practice: draft == nil) {
            if draft?.display == .blind {
                ContentUnavailableView("Blindfold", systemImage: "eye.slash")
            } else if let board = prompt.preview(from: root, draft: draft) {
                ChessBoard(position: board.position, side: board.side, highlight: board.highlight, showsCheck: false)
            } else {
                ContentUnavailableView("Position unavailable", systemImage: "exclamationmark.triangle")
            }
        } inspector: {
            VStack(alignment: .leading, spacing: 15) {
                if draft?.display != .blind {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(line.count > 1 ? "YOUR LINE" : "YOUR MOVE").tracking(1)
                        Text(line.joined(separator: "  ")).monospaced().fixedSize(horizontal: false, vertical: true)
                    }.font(Desk.caption).foregroundStyle(Desk.accent)
                }
                if prompt.exposed {
                    Text("Position already reviewed").font(.title2.bold())
                    Text("Continue without a confidence rating.").foregroundStyle(Desk.muted)
                } else {
                    Text("What’s the chance your move is sound?").font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(line.count > 1 ? "Rate your first move. A different good move counts." : "A different good move counts.")
                        .foregroundStyle(Desk.muted)
                    if askReply, line.count > 1 {
                        Picker("Chance their reply is sound", selection: $reply) {
                            Text("Skip").tag(Int?.none)
                            ForEach(ConfidencePrompt.probabilities, id: \.self) { Text("\($0)%").tag(Optional($0)) }
                        }
                    }
                    HStack(spacing: 5) {
                        ForEach(ConfidencePrompt.probabilities.indices, id: \.self) { i in
                            let value = ConfidencePrompt.probabilities[i]
                            Button("\(value)%") { respond(value) }
                                .monospacedDigit()
                                .buttonStyle(DeskButton(wide: true, inset: 4))
                                .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [])
                                .accessibilityLabel("\(value) percent")
                                .accessibilityHint("Press \(i + 1) to choose")
                        }
                    }
                }
                HStack {
                    if !prompt.exposed {
                        Text("Keys 1–5").font(.callout).foregroundStyle(Desk.muted)
                        Spacer()
                    }
                    Button(prompt.exposed ? "Continue" : "Skip") { respond(nil) }
                        .buttonStyle(DeskButton(wide: prompt.exposed)).focused($skipFocused)
                        .keyboardShortcut(.escape, modifiers: [])
                }
                if failed {
                    Text("Unable to save. Try again or end practice if the position changed.")
                    FinishSessionButton(endgame: endgame) { confirming = true }
                }
            }
        }
        .confirmSessionEnd(isPresented: $confirming, endgame: endgame,
                           message: "Earlier answers are saved. The current position will close without saving this answer.") {
            if library.endFailedConfidence(prompt.id), library.practice.daily == nil { close() }
        }
        .onAppear { library.displayedConfidence(prompt.id); skipFocused = true }
    }

    private func respond(_ probability: Int?) {
        failed = !library.respondToConfidence(prompt.id, probability: probability, reply: probability == nil ? nil : reply)
    }
}

struct ConfidenceSettings: View {
    @AppStorage("confidence.reply") private var askReply = false
    @State private var showRates = false
    var body: some View {
        HStack {
            Text("Move confidence").font(.title3.bold())
            Spacer()
            Button(showRates ? "Done" : "Edit rates") { showRates.toggle() }
                .buttonStyle(.plain).foregroundStyle(Desk.accent)
        }
        Text("Rate your move before feedback. You can skip any prompt. Reviews use the session’s rate.")
            .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        Toggle(isOn: $askReply) {
            Text("Also rate the predicted reply in Calculation")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
        if showRates {
            VStack(spacing: 10) {
                ForEach(TrainingMode.allCases, id: \.self) { mode in
                    RatePicker(mode: mode)
                }
            }
        }
    }
}

private struct RatePicker: View {
    let mode: TrainingMode
    @AppStorage private var rate: Int

    init(mode: TrainingMode) {
        self.mode = mode
        _rate = AppStorage(wrappedValue: mode.defaultRate, mode.confidenceKey)
    }

    var body: some View {
        HStack(spacing: 16) {
            Text(mode.rawValue).fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Picker(mode.rawValue, selection: $rate) {
                ForEach([0, 10, 25, 50, 75, 100], id: \.self) { n in
                    Text(n == 0 ? "Off" : "\(n)%").tag(n)
                }
            }.labelsHidden().deskSegments().fixedSize()
                .accessibilityLabel(mode.rawValue)
        }
    }
}
