import AppKit
import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

enum ResourceDestination {
    case referenceGames, puzzles
}

struct AnalysisSettingsLink<Label: View>: View {
    var topic = SettingsTopic.installStockfish
    @Environment(\.showSettingsPage) private var showSettings
    @Environment(\.showSettingsTopic) private var showTopic
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            if let showTopic { showTopic(topic) }
            else { showSettings(topic.pane) }
        } label: { label() }
        .help("Open Settings → \(topic.pane.title) → \(topic.title)")
    }
}

struct EngineSettings: View {
    @Environment(GameImports.self) private var imports: GameImports?
    let connection: EngineConnection
    let library: Library
    @Binding var sync: SyncRequests
    @Binding var pane: SettingsPane
    let back: () -> Void
    let canOpenResources: Bool
    let openResource: (ResourceDestination) -> Void
    private struct Selection {
        let url: URL
        let resolved: URL
    }

    @State private var resources = ResourceSetup()
    @State private var selected: Selection?
    @State private var task: Task<Void, Never>?

    var body: some View {
        SettingsPage(pane: $pane, busy: pane == .resources && resources.busy, back: back) {
            switch pane {
            case .accounts:
                if canOpenResources && !library.temporary {
                    Button("Import a PGN file…", systemImage: "square.and.arrow.down") {
                        back()
                        imports?.chooseFile(in: library)
                    }.buttonStyle(DeskButton())
                    Divider()
                }
                SyncView(library: library, requests: $sync, canDeleteGames: canOpenResources)
            case .board:
                BoardSettings()
            case .analysis:
                engineSettings
            case .training:
                ReserveSettings().settingsTarget(.reserves)
                Divider()
                ExampleSettings().settingsTarget(.range)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    ConfidenceSettings()
                }.settingsTarget(.confidence)
            case .storage:
                StorageSettings(library: library, canManage: canOpenResources)
                    .environment(connection)
            case .resources:
                UpdateSettings().settingsTarget(.updates)
                Divider()
                ResourceSettings(setup: resources, connection: connection,
                                 canOpen: canOpenResources, open: openResource) {
                    if AppPaths.includesEngines && !connection.checking {
                        if let message = connection.message { Text(message).foregroundStyle(Desk.warning) }
                        manageEngine
                    } else {
                        connectionControls
                    }
                    AnalysisSettingsLink(topic: .automatic) {
                        Label("Configure automatic analysis", systemImage: "arrow.right")
                    }.buttonStyle(QuietButton())
                }
            }
        }
        .onDisappear {
            task?.cancel()
            resources.cancel()
        }
        .alert("Run this executable?", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { selection in
            Button("Trust and reconnect") { connect(selection, remember: true) }
            Button("Run once") { connect(selection, remember: false) }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            Text("This program runs with your permissions. Trust and reconnect checks this copy on each launch and resumes eligible queued work.\n\n\(selection.resolved.path)")
        }
    }

    private var engineSettings: some View {
        @Bindable var engine = connection.engine
        return VStack(alignment: .leading, spacing: 18) {
            if let notice = engine.workerNotice { Text(notice).foregroundStyle(.secondary) }
            if let issue = connection.workerConfigurationError {
                Text(issue).foregroundStyle(.secondary)
            }
            if let worker = connection.availableWorker {
                workerPanel(worker).settingsTarget(.worker)
            }
            connectionControls.settingsTarget(.stockfish)
            if connection.availableWorker == nil {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Private worker", systemImage: "server.rack").font(.headline)
                        Text("Optional background analysis on a computer you control over a private network.")
                            .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    chooseWorker("Choose worker…")
                }.settingsTarget(.worker)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                ProfileEditor(title: "Automatic analysis", profile: $engine.automatic, interactive: false)
                Text("This preset checks your moves. Opponent moves and reports use Standard. Private workers require Standard with default memory.")
                    .font(.callout).foregroundStyle(Desk.muted)
                Stepper("Local workers  \(engine.workerCount)", value: $engine.workerCount,
                        in: 1...LocalEngine.workerLimit)
                Text("One thread per local worker · up to \(engine.workerCount * engine.automatic.memory) MB of hash memory. Explore and practice have a separate process.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }.settingsTarget(.automatic)
            Divider()
            ProfileEditor(title: "Interactive analysis", profile: $engine.interactive, interactive: true)
                .settingsTarget(.interactive)
            Text("Presets adjust search work at full strength. Puzzle grading uses fixed verification settings.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    private func workerPanel(_ worker: String) -> some View {
        let engine = connection.engine
        let active = engine.remoteScreening || connection.workerRemembered
        let state = engine.remoteScreening ? (engine.workerHold != nil ? "Paused" : "Enabled")
            : "Reconnecting"
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Image(systemName: "server.rack").font(.title2).foregroundStyle(Desk.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Private worker").font(.headline)
                    Text("\(worker) · \(Desk.count(connection.workerSlots, "slot"))" +
                         (connection.workerRemembered ? " · Auto-reconnect" : ""))
                        .font(.callout).foregroundStyle(Desk.muted)
                }
                Spacer()
                if active {
                    Label(state, systemImage: engine.remoteScreening && engine.workerHold == nil ? "checkmark.circle.fill" : "circle")
                        .font(Desk.caption).foregroundStyle(engine.remoteScreening ? Desk.accent : Desk.muted)
                } else {
                    chooseWorker("Change worker…")
                }
            }
            if active {
                if engine.remoteScreening, let hold = engine.workerHold {
                    Text(hold.rawValue).font(.callout).foregroundStyle(Desk.muted)
                }
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Game analysis").fontWeight(.medium)
                            Text("\(engine.workerRunning) running · \(engine.workerReturned) returned · \(engine.workerVerified) saved")
                                .font(.callout).monospacedDigit().foregroundStyle(Desk.muted)
                        }
                        Spacer()
                        Text("First priority").font(Desk.caption).foregroundStyle(Desk.muted)
                    }.accessibilityElement(children: .combine)
                    Divider()
                    Toggle(isOn: Binding(get: { connection.publicPuzzles }, set: { connection.setPublicPuzzles($0) })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Public puzzle scans").fontWeight(.medium)
                            Text(puzzleStatus).font(.callout).monospacedDigit().foregroundStyle(Desk.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch).disabled(connection.checking)
                    .accessibilityLabel("Public puzzle scans")
                    .accessibilityHint("\(puzzleStatus). Allow the private worker to scan public game collections when the game queue is empty.")
                }.padding(14).background(Desk.inset, in: RoundedRectangle(cornerRadius: 9))
                if !connection.publicPuzzles {
                    Text(puzzleConsent).font(.callout).foregroundStyle(Desk.muted)
                }
                HStack(alignment: .firstTextBaseline) {
                    DisclosureGroup("Connection & privacy") {
                        workerDetails.padding(.top, 6)
                    }
                    Spacer()
                    Button("Use this Mac") { engine.useLocalAnalysis() }
                        .help("Switch to local analysis and turn off automatic reconnect")
                        .accessibilityHint("Stops remote checks and turns off automatic reconnect.")
                }
            } else {
                Text("Off · Review before connecting").font(Desk.caption).foregroundStyle(Desk.muted)
                workerDetails
                if connection.persistentPlan {
                    Button("Use remote worker and reconnect automatically") {
                        task = Task { await connection.usePersistentWorker() }
                    }
                    .disabled(!connection.remembered || engine.url == nil || connection.checking)
                    if !connection.remembered {
                        Text("Choose Trust and reconnect for the local Stockfish copy first.").font(.callout)
                    }
                } else {
                    Button("Use remote worker for this launch") {
                        task = Task { await connection.useWorkerForThisLaunch() }
                    }.disabled(engine.url == nil || connection.checking)
                }
            }
        }
    }

    private var puzzleStatus: String {
        let engine = connection.engine
        guard connection.publicPuzzles, engine.remoteScreening else { return "On this Mac" }
        let activity = engine.workerPuzzleRunning ? "Checking" : (engine.workerRunning > 0 ? "Waiting for games" : "Uses idle time")
        return "\(activity) · \(engine.workerPuzzlesReturned) returned"
    }

    private var puzzleConsent: String {
        "Choose Scan on worker separately for each public collection batch. Lichess puzzle CSVs stay on this Mac."
    }

    private var workerDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(connection.workerSummary ?? "")
            Text("The worker can check both sides of completed games, including drafts, reports and rechecks. Positions and recent moves can identify a game. Practice, grading and storage stay on this Mac.")
            if connection.publicPuzzles { Text(puzzleConsent) }
        }.font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(Desk.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(connection.engine.name ?? "Stockfish").font(.headline)
                    if !connection.checking { Text(status).font(.callout).foregroundStyle(Desk.muted) }
                }
                Spacer()
                if !connection.checking {
                    if pane == .analysis {
                        AnalysisSettingsLink {
                            Label("Check Stockfish in Resources", systemImage: "arrow.right")
                        }.buttonStyle(QuietButton())
                    } else if AppPaths.includesEngines || connection.engine.url != nil || connection.remembered {
                        manageEngine
                    }
                }
            }
            if connection.checking {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking Stockfish…")
                    if let task { Button("Cancel") { task.cancel() } }
                }
            } else if pane == .resources && connection.engine.url == nil && !connection.remembered {
                HStack {
                    if let path = resources.stockfishPath {
                        Button("Use Homebrew copy…") {
                            let url = URL(fileURLWithPath: path)
                            selected = Selection(url: url, resolved: url.resolvingSymlinksInPath())
                        }
                    }
                    chooseEngine
                }
            }
        }
    }

    private func chooseWorker(_ title: String) -> some View {
        Button(title) {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.message = "Choose your worker configuration (worker.json). You’ll confirm before any positions are sent."
            panel.prompt = "Review"
            if panel.runModal() == .OK, let url = panel.url {
                connection.selectWorker(configuration: url)
            }
        }
        .disabled(connection.checking)
        .accessibilityHint("Review an SSH worker configuration without connecting.")
    }

    private var manageEngine: some View {
        Menu("Manage") {
            if let url = IncludedStockfish.url {
                if !connection.usingIncluded {
                    Button("Use included Stockfish") {
                        task = Task {
                            defer { task = nil }
                            await connection.useIncluded()
                        }
                    }
                } else if connection.persistentPlan {
                    Button("Trust included Stockfish…") { selected = Selection(url: url, resolved: url) }
                }
            }
            chooseEngine
            if connection.engine.url != nil || connection.remembered {
                Divider()
                Button(connection.remembered ? "Disconnect and forget" : "Disconnect") {
                    connection.disconnect()
                }
            }
        }.fixedSize()
    }

    private var chooseEngine: some View {
        Button("Choose Stockfish…") {
            let panel = NSOpenPanel()
            panel.prompt = "Choose"
            if panel.runModal() == .OK, let url = panel.url {
                selected = Selection(url: url, resolved: url.resolvingSymlinksInPath())
            }
        }
    }

    private var status: String {
        if let message = connection.message { return message }
        if connection.usingIncluded { return "Included" }
        if connection.engine.url == nil {
            return AppPaths.includesEngines ? "Disconnected" : "Choose a trusted local copy to analyze completed games."
        }
        return connection.remembered ? "Reconnects on launch while this copy is unchanged." : "Connected for this launch only."
    }

    private func connect(_ selection: Selection, remember: Bool) {
        task = Task {
            defer { task = nil }
            await connection.approve(selection.url, resolved: selection.resolved, remember: remember)
        }
    }
}

struct ProfileEditor: View {
    let title: String
    @Binding var profile: AnalysisProfile
    let interactive: Bool
    @State private var advanced = false
    @Environment(\.settingsFocus) private var settingsFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Picker(title, selection: Binding(get: { profile.preset }, set: {
                    profile = AnalysisProfile($0, interactive: interactive)
                })) {
                    ForEach(AnalysisProfile.Preset.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().fixedSize()
            }
            let nodes = profile.preset.nodes
            Text(interactive ? "\(nodes.formatted()) nodes · \(profile.lines) candidate \(profile.lines == 1 ? "line" : "lines")" :
                    "\(nodes.formatted()) discovery nodes · up to \((6 * nodes).formatted()) per comparison search")
                .foregroundStyle(Desk.muted).font(.callout).monospacedDigit()
            DisclosureGroup("Advanced · \(profile.threads) CPU \(profile.threads == 1 ? "thread" : "threads") · \(profile.memory) MB", isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 10) {
                    if interactive {
                        Stepper("CPU threads  \(profile.threads)", value: $profile.threads, in: 1...AnalysisProfile.threadLimit)
                    }
                    Picker("Hash memory", selection: $profile.memory) {
                        ForEach(AnalysisProfile.memoryChoices, id: \.self) { Text("\($0) MB") }
                    }
                    if interactive {
                        Stepper("Candidate lines  \(profile.lines)", value: $profile.lines, in: 1...5)
                    }
                    Button("Reset preset") { profile = AnalysisProfile(profile.preset, interactive: interactive) }
                }.padding(.top, 8)
            }
        }
        .onChange(of: settingsFocus, initial: true) {
            if settingsFocus == (interactive ? .interactive : .automatic) { advanced = true }
        }
    }
}
