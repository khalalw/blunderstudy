import Accessibility
import AVFoundation
import SwiftUI
import TrainerCore

struct CoordinateOptions: View {
    let start: (CoordinateRound) -> Void
    @AppStorage("coordinateMode") private var mode = CoordinateMode.mixed
    @AppStorage("coordinateSide") private var side = CoordinateOrientation.white
    @AppStorage("coordinateUnlimited") private var unlimited = false

    @AppStorage("coordinateLabels") private var labels = false

    private var detail: String {
        switch mode {
        case .mixed: "Find 3 squares, then play 9 moves."
        case .squares: "Find the named square on an empty board."
        case .trace: "Follow the arrows to the final square."
        case .moves: "Read the notation and play the move."
        }
    }

    private var autoHelp: String {
        switch mode {
        case .squares, .trace: "Auto picks one side for the whole session."
        case .mixed: "Auto keeps empty boards on one side and varies the side for moves."
        case .moves: "Auto shuffles six moves per side in each group of 12."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Coordinates", systemImage: "square.grid.3x3").font(.trainingTitle)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(CoordinateMode.allCases, id: \.self) { drill in
                        let selected = mode == drill
                        Button {
                            mode = drill
                        } label: {
                            Text(drill.rawValue).fontWeight(.medium)
                                .foregroundStyle(selected ? Desk.actionLabel : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 27)
                                .background(selected ? Desk.actionFill : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3).background(Desk.inset, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .contain).accessibilityLabel("Drill")
                Text(detail).foregroundStyle(Desk.muted)
            }
            HStack(alignment: .top, spacing: 12) {
                option("Length") {
                    Picker("Length", selection: $unlimited) {
                        Text("12 prompts").tag(false)
                        Text("Unlimited").tag(true)
                    }
                }
                option("View from") {
                    Picker("View from", selection: $side) {
                        Text("White").tag(CoordinateOrientation.white)
                        Text("Black").tag(CoordinateOrientation.black)
                        Text("Auto").accessibilityLabel(autoHelp).tag(CoordinateOrientation.random)
                    }
                }
                .help(autoHelp)
            }
            .pickerStyle(.menu).labelsHidden()
            Toggle("Show coordinates", isOn: $labels)
            Spacer(minLength: 0)
            Button("Start coordinates") { start(CoordinateRound(mode: mode, orientation: side, unlimited: unlimited)) }
                .buttonStyle(DeskButton(wide: true))
        }
    }

    private func option(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Desk.caption).foregroundStyle(Desk.muted).accessibilityHidden(true)
            picker().fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CoordinateView: View {
    @State var round: CoordinateRound
    let close: () -> Void
    @AppStorage("coordinateLabels") private var labels = false
    @State private var optionHeld = false
    @State private var confirming = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.trainingBoard) private var trainingBoard
    @State private var speaker = AVSpeechSynthesizer()

    private var side: String { round.side.rawValue.capitalized }
    private var perspective: String { "You play as \(side)" }
    private var continuous: Bool { round.unlimited && !round.retrying }

    var body: some View {
        Group {
            if round.paused {
                paused
            } else if let prompt = round.current {
                exercise(prompt)
            } else {
                ScrollView { summary.padding() }.defaultScrollAnchor(.center, for: .alignment)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(round.retrying ? "Coordinates   ·   Retry misses" : "Coordinates")
        .toolbar {
            if round.current != nil {
                TrainingToolbar(
                    canFinish: continuous && !round.paused, paused: round.paused,
                    finish: { confirming = true },
                    togglePause: { round.pause(!round.paused) }
                )
            }
        }
        .confirmSessionEnd(isPresented: $confirming, message: continuous
                           ? "You can review your answers before closing this round."
                           : "The current round and its answers will close.") {
            if continuous { round.finish() } else { close() }
        }
        .onModifierKeysChanged(mask: .option) { _, keys in
            optionHeld = enabled && keys.contains(.option)
            if optionHeld { round.showLabels() }
        }
    }

    private func exercise(_ prompt: CoordinatePrompt) -> some View {
        let physical = prompt.position.map { position in
            TrainingTurn(id: "coordinates-\(round.index)-\(round.number)", position: position,
                         phase: round.solved ? .feedback : .answer, play: { submit(.move($0)) })
        }
        return TrainingLayout(inspectorWidth: 272, physical: physical, allowsFocus: false) {
            ChessBoard(prompt: prompt, side: round.side, labels: labels || optionHeld,
                       feedback: round.feedback, illegal: {
                round.illegalMove()
                announceResult()
            }, submit: submit)
        } inspector: {
            VStack(alignment: .leading, spacing: 16) {
                progress
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(round.mode == .trace ? "Trace" : prompt.position == nil ? "Find" : "Play")
                            .font(.system(size: 30, design: .serif))
                        Spacer()
                        Button("Speak prompt", systemImage: "speaker.wave.2.fill") { speak(prompt) }
                            .labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.large)
                    }
                    Text(prompt.text)
                        .font(.system(size: round.mode == .trace ? 46 : 116, design: .serif))
                        .foregroundStyle(Desk.accent)
                        .lineLimit(1).minimumScaleFactor(0.48)
                        .accessibilityLabel(prompt.spoken)
                }
                Divider()
                guidance(prompt).frame(minHeight: 90, alignment: .topLeading)
                Toggle("Show coordinates", isOn: $labels)
                    .onChange(of: labels) { _, shown in if shown { round.showLabels() } }
                if !labels { Text("Hold Option to peek").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .onChange(of: enabled ? round.index : nil, initial: true) {
            if !enabled {
                optionHeld = false
                speaker.stopSpeaking(at: .immediate)
            } else if !round.solved { announce(prompt) }
        }
        .onDisappear { speaker.stopSpeaking(at: .immediate) }
        .task(id: enabled && !confirming && round.solved) {
            guard enabled, !confirming, round.solved else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if !Task.isCancelled { round.advance() }
        }
    }

    private func submit(_ answer: CoordinateAnswer) {
        if labels || optionHeld { round.showLabels() }
        round.submit(answer)
        announceResult()
    }

    private var progress: some View {
        VStack(spacing: 10) {
            HStack {
                HStack(spacing: 7) {
                    Circle().fill(round.side == .white ? Color.white : Color.black)
                        .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                    Text(perspective).font(.headline)
                }
                Spacer()
                Group {
                    if continuous {
                        Text("Prompt \(round.number)")
                    } else {
                        Text("\(round.number) / \(round.prompts.count)")
                    }
                }
                .font(.caption.bold().monospacedDigit()).foregroundStyle(.secondary)
            }
            if !continuous {
                HStack(spacing: 4) {
                    ForEach(round.prompts.indices, id: \.self) { i in
                        Capsule()
                            .fill(i < round.index ? Desk.accent : Color.secondary.opacity(0.18))
                            .overlay { if i == round.index { Capsule().stroke(Desk.accent, lineWidth: 1) } }
                            .frame(height: 4)
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func guidance(_ prompt: CoordinatePrompt) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let result = round.feedback {
                if result.correct {
                    Label("Correct", systemImage: "checkmark.circle.fill").foregroundStyle(Desk.mint).font(.headline)
                } else {
                    Text(result.message).fixedSize(horizontal: false, vertical: true)
                    if result.target != nil {
                        Text("Try \(prompt.text) again.").font(.headline).foregroundStyle(Desk.accent)
                    }
                }
            } else if prompt.position == nil {
                Text(round.mode == .trace ? "Follow the arrows on screen. Click the final square." : "Click the named square.").font(.headline)
                Text(round.side == .black ? "Rank 1 is at the top." : "Rank 1 is at the bottom.")
                    .foregroundStyle(.secondary)
            } else if trainingBoard?.enabled == true {
                Text("Play the named move on your board.").font(.headline)
            } else {
                Text("Click both squares or drag.").font(.headline)
                Text("Hold a piece to see legal moves.").foregroundStyle(.secondary)
            }
        }
    }

    private func announce(_ prompt: CoordinatePrompt) {
        if labels || optionHeld { round.showLabels() }
        AccessibilityNotification.Announcement("\(perspective). \(prompt.spoken)").post()
    }

    private func announceResult() {
        guard let result = round.feedback else { return }
        speaker.stopSpeaking(at: .immediate)
        AccessibilityNotification.Announcement(result.message).post()
    }

    private func speak(_ prompt: CoordinatePrompt) {
        speaker.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: "\(perspective). \(prompt.spoken)")
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.42
        speaker.speak(utterance)
    }

    private var paused: some View {
        VStack(spacing: 18) {
            Text("Coordinates paused").font(.displayTitle)
            Text(continuous ? "\(side) at bottom  ·  Prompt \(round.number)" :
                 "\(side) at bottom  ·  \(round.number) of \(round.prompts.count)").foregroundStyle(.secondary)
            HStack {
                FinishSessionButton { confirming = true }
                Button("Resume") { round.pause(false) }
                    .buttonStyle(DeskButton(primary: true)).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(round.retrying ? "Retries complete" : continuous ? "Practice complete" : "Round complete").font(.displayTitle)
            if round.answered == 0 {
                Text("No prompts answered.").foregroundStyle(.secondary)
            } else {
                let varying = round.orientation == .random && (round.mode == .moves || round.mode == .mixed)
                Text(varying ? "First try" : "\(side) at bottom  ·  First try").foregroundStyle(.secondary)
            }
            ForEach(BoardPerspective.allCases, id: \.self) { color in
                results(color, moves: false)
                results(color, moves: true)
            }
            HStack {
                if round.missCount > 0 {
                    Button(round.missCount > 12 ? "Retry last 12 misses" : "Retry misses") {
                        round.retryMisses()
                    }
                }
                Button("New round") {
                    round = CoordinateRound(mode: round.mode, orientation: round.orientation, unlimited: round.unlimited)
                }
                .buttonStyle(DeskButton(primary: true)).keyboardShortcut(.defaultAction)
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
        }
        .frame(width: 390, alignment: .leading)
    }

    @ViewBuilder private func results(_ color: BoardPerspective, moves: Bool) -> some View {
        let plain = round.score(side: color, moves: moves, assisted: false)
        let assisted = round.score(side: color, moves: moves, assisted: true)
        if plain.total + assisted.total > 0 {
            Divider()
            let drill = moves ? "Moves" : round.mode == .trace ? "Trace" : "Squares"
            Text("\(color.rawValue.capitalized) · \(drill)").font(.headline)
            ForEach([false, true], id: \.self) { labels in
                let group = labels ? assisted : plain
                if group.total > 0 {
                    HStack {
                        Text(labels ? "With labels" : "Without labels")
                        Spacer()
                        Text("\(group.correct) / \(group.total)").monospacedDigit().bold()
                    }
                }
            }
        }
    }
}
