import AppKit
import SwiftUI
import TrainerCore

@main
struct BlunderstudyApp: App {
    @State private var library = Library()
    @NSApplicationDelegateAdaptor(GameImports.self) private var imports
    @State private var connection = EngineConnection(
        arguments: CommandLine.arguments,
        missCacheDirectory: AppPaths.caches.appending(path: "PracticeMisses"))
    @AppStorage("appearance") private var appearance = "System"
    @State private var page: Page? = .today
    @AppStorage("play.destination") private var playDestination = PlayDestination.sparring
    @State private var training = false
    @AppStorage(ChessnutPreference.key) private var chessnutEnabled = ChessnutPreference.enabled()
    @State private var trainingBoard = TrainingBoard()
    @State private var online = OnlinePlay()
    @State private var updates = AppUpdates()
    @State private var ranks = IdleAnalysisQueue()
    @State private var murphy = IdleAnalysisQueue(priority: .background)
    @State private var explorer = ExplorerSession()
    @State private var workspace = WorkspaceNavigation()
    @State private var analysis = try? AnalysisSession(AnalysisBoard())
    @Environment(\.openWindow) private var openWindow
    @State private var showingSettings = false
    @State private var showingPalette = false
    @State private var pendingCommand: AppCommand?
    @State private var requestedTool: WorkspaceTool.Request?
    @State private var sync = SyncRequests()
    @State private var settingsPane = SettingsPane.board
    @State private var settingsTopic: SettingsTopic?
    @State private var resourceBoard: AnalysisBoard?

    private var canManageResources: Bool {
        !online.locked && !training && workspace.isEmpty && library.ready && library.busy == nil && library.pending == nil
    }

    private var commandAccess: CommandAccess {
        CommandAccess(locked: online.locked, fetching: imports.task != nil, inSettings: showingSettings,
                      atRoot: !training && workspace.isEmpty, canImport: canManageResources && !online.importingResult,
                      canUseLibrary: canManageResources, canShowReviews: library.showsOpeningNames)
    }

    private var canPresentPalette: Bool {
        commandAccess.canOpenPalette && library.pending == nil && imports.offer == nil && library.problem == nil
    }

    // Give the running Dock tile the artwork directly, even when macOS
    // still has a placeholder for a bundle rebuilt in place.
    static let appIcon: NSImage? = {
        let packaged = Bundle.main.bundleURL.pathExtension == "app"
        let bundle = packaged ? Bundle.main : Bundle.module
        let file = packaged ? bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String : "AppIcon.png"
        guard let file, let url = bundle.url(forResource: file, withExtension: nil) else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some Scene {
        Window("Blunderstudy", id: "main") {
            Group {
                // Remove the whole training hierarchy, including background jobs
                // and its keyboard handlers, while the provider owns a game.
                if online.locked {
                    OnlineRoom(play: online)
                } else {
                    // Recreate library-specific views and queues after restore,
                    // keeping the Settings overlay and its completion message alive.
                    ZStack {
                        RootView(library: library, imports: imports, page: $page, sync: $sync, training: $training,
                                 playDestination: $playDestination, workspace: workspace, resourceBoard: $resourceBoard, analysis: analysis,
                                 navigate: commandAccess.allows(.navigate(.analyze)) ? { run(.navigate($0)) } : nil,
                                 requestedTool: requestedTool)
                            .modifier(ReviewBadges(library: library))
                            .modifier(BackgroundAnalysis(library: library, ranks: ranks, murphy: murphy,
                                                         canRunIdleAnalysis: commandAccess.allowsIdleAnalysis(on: page)))
                            .id(library.restoreGeneration)
                    }
                        .environment(connection.engine)
                        .environment(connection)
                        .environment(online)
                        .environment(explorer)
                        .environment(\.trainingBoard, trainingBoard)
                        .environment(\.showSettingsPage, showSettings)
                        .environment(\.showSettingsTopic, { topic in
                            showSettings(topic.pane)
                            settingsTopic = topic
                        })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transformEnvironment(\.scenePhase) { if showingSettings || showingPalette { $0 = .inactive } }
                        .toolbarVisibility(showingSettings ? .hidden : .automatic, for: .windowToolbar)
                        .workspaceCovered(showingSettings)
                        .overlay {
                            if showingSettings {
                                EngineSettings(connection: connection, library: library, sync: $sync, pane: $settingsPane,
                                               back: { showingSettings = false }, canOpenResources: canManageResources,
                                               openResource: openResource)
                                    .environment(\.settingsFocus, settingsTopic)
                            }
                        }
                        .disabled(showingPalette)
                        .sheet(isPresented: $showingPalette, onDismiss: finishPalette) {
                            CommandPalette(access: commandAccess) { command in
                                pendingCommand = command
                                showingPalette = false
                            }
                        }
                        .task { await connection.restore() }
                }
            }
                .environment(updates)
                .environment(imports)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !training, updates.showsInstallOnQuit(online: online) {
                        InstallOnQuitNotice(updates: updates, library: library)
                    } else if let request = updates.manualRequest, !online.locked, !training {
                        ManualUpdateResult(updates: updates, online: online).id(request)
                    }
                }
                .task(id: updates.automatic && !online.locked) { await updates.monitor(online: online) }
                .insightReportLifetime(library)
                .onChange(of: training || online.locked) { updates.manualRequest = nil }
                .dropDestination(for: URL.self) { urls, _ in imports.enqueue(urls) }
                .environment(\.chessnutEnabled, chessnutEnabled)
                .onChange(of: chessnutEnabled, initial: true) {
                    if !chessnutEnabled { trainingBoard.select(false) }
                }
                .onChange(of: canPresentPalette) {
                    if !canPresentPalette {
                        pendingCommand = nil
                        showingPalette = false
                    }
                }
                .onChange(of: online.locked, initial: true) {
                    if online.locked {
                        ranks.stop()
                        murphy.stop()
                        imports.task?.cancel()
                        explorer.cancel()
                        showingSettings = false
                        playDestination = .lichess
                        page = .play
                        trainingBoard.sleep()
                    }
                }
                .frame(minWidth: 860, minHeight: 570)
                .tint(Desk.accent)
                .onAppear {
                    imports.library = library
                    #if canImport(Sparkle)
                    if updates.installer == nil {
                        let installer = UpdateInstaller(online: online, library: library, updates: updates)
                        updates.installer = { installer.show() }
                    }
                    #endif
                    applyAppearance()
                    NSApplication.shared.setActivationPolicy(.regular)
                    if let icon = Self.appIcon { NSApplication.shared.applicationIconImage = icon }
                    NSApplication.shared.activate()
                }
                .onChange(of: appearance) { _, _ in applyAppearance() }
                .onChange(of: page) {
                    if requestedTool?.tool.page != page { requestedTool = nil }
                }
        }
        .defaultSize(width: 1140, height: 760)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    openWindow(id: "main")
                    if let showUpdate = updates.showUpdate {
                        showUpdate()
                    } else if !updates.checking || updates.manualRequest == nil {
                        updates.manualRequest = UUID()
                    }
                }
                .disabled(online.locked || training || showingPalette)
            }
            CommandGroup(replacing: .appSettings) {
                menuItem(.settings(nil))
            }
            CommandGroup(replacing: .newItem) {
                menuItem(.importGames)
            }
            CommandMenu("Navigate") {
                Button("Command palette…") {
                    guard canPresentPalette, NSApp.modalWindow == nil,
                          NSApp.mainWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
                    openWindow(id: "main")
                    showingPalette = true
                }
                .keyboardShortcut("k")
                .disabled(showingPalette || !canPresentPalette)
                Divider()
                ForEach(Page.allCases, id: \.self) { menuItem(.navigate($0)) }
                Divider()
                ForEach(WorkspaceTool.allCases, id: \.self) { menuItem(.tool($0)) }
            }
        }
    }

    private func menuItem(_ command: AppCommand) -> some View {
        Button(command.title) { run(command) }
            .keyboardShortcut(command.key.map { KeyboardShortcut($0) })
            .disabled(showingPalette || !commandAccess.allows(command))
    }

    // Let the sheet close before opening a file panel. Recheck current state
    // in case a game or another import started during dismissal.
    private func finishPalette() {
        guard let command = pendingCommand else { return }
        pendingCommand = nil
        if canPresentPalette { run(command) }
    }

    private func run(_ command: AppCommand) {
        guard !showingPalette, commandAccess.allows(command) else { return }
        switch command {
        case .navigate(let item): page = item
        case .tool(let tool):
            requestedTool = WorkspaceTool.Request(tool: tool)
            if tool == .lab { playDestination = .lab }
            page = tool.page
        case .importGames: imports.chooseFile(in: library)
        case .settings(let pane):
            openWindow(id: "main")
            showSettings(pane)
        }
    }

    private func showSettings(_ pane: SettingsPane?) {
        guard !online.locked else { return }
        settingsTopic = nil
        if let pane { settingsPane = pane }
        showingSettings = true
    }

    private func openResource(_ destination: ResourceDestination) {
        guard canManageResources else { return }
        showingSettings = false
        switch destination {
        case .puzzles: page = .puzzles
        case .referenceGames:
            page = .library
            resourceBoard = try? AnalysisBoard()
        }
    }

    private func applyAppearance() {
        switch appearance {
        case "Light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case "Dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        default: NSApplication.shared.appearance = nil
        }
    }
}

enum Page: String, CaseIterable {
    // The Navigate menu and command palette both use this order.
    case today = "Today", play = "Play", games = "Games", library = "Library", progress = "Progress"
    case analyze = "Analyze", puzzles = "Puzzles", train = "Choose practice"

    // Menu commands can go directly to tools that live inside a destination.
    static let rail: [Page] = [.today, .play, .games, .library, .progress]
    var destination: Page? {
        switch self {
        case .train, .puzzles: .today
        case .analyze: nil
        default: self
        }
    }

    var icon: String {
        switch self {
        case .today: "sun.max"
        case .train: "square.grid.3x3"
        case .play: "play.circle"
        case .puzzles: "puzzlepiece.fill"
        case .games: "list.bullet.rectangle"
        case .library: "books.vertical"
        case .progress: "chart.bar"
        case .analyze: "arrow.triangle.branch"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .today: "1"
        case .play: "2"
        case .games: "3"
        case .library: "4"
        case .progress: "5"
        case .analyze: "6"
        case .puzzles: "7"
        case .train: "8"
        }
    }
}

struct RootView: View {
    @Bindable var library: Library
    let imports: GameImports
    @Binding var page: Page?
    @Binding var sync: SyncRequests
    @Binding var training: Bool
    @Binding var playDestination: PlayDestination
    let workspace: WorkspaceNavigation
    @Binding var resourceBoard: AnalysisBoard?
    @Environment(LocalEngine.self) private var engine

    @Environment(\.showSettingsPage) private var showSettings
    @State private var boardFocused = false
    @State private var attemptedOpen = false
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @State private var welcomeAddingGames = false
    @State private var welcomeDaily = true
    @State private var startToday = false
    @State private var practiceFocus = StartView.Focus.chooser
    @State private var coordinates: CoordinateRound?
    @State private var recall = PuzzleRecall()
    @State private var showingExamples = false
    @State private var todayMix: [Exercise]?
    @State private var showingLab = false
    @State private var customGame: LocalGame?
    let analysis: AnalysisSession?
    var navigate: ((Page) -> Void)?
    var requestedTool: WorkspaceTool.Request?
    @Environment(OnlinePlay.self) private var online

    private var progressTab: ProgressTab? {
        switch requestedTool?.tool {
        case .trainingReview: .reports
        case .insights: .insights
        default: nil
        }
    }

    var body: some View {
        ZStack {
            if !library.ready {
                if !attemptedOpen || library.busy != nil {
                    ProgressView("Opening your library…")
                } else {
                    ContentUnavailableView {
                        Label("Library unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text("Practice without saving or reopen the library.")
                    } actions: {
                        Button("Retry") { Task { await open() } }
                        Button("Use temporary library") { library.useTemporaryLibrary() }
                    }
                }
            } else if training, let customGame {
                LocalGameView(game: customGame) {
                    self.customGame = nil
                    training = false
                }
            } else if training, showingLab, let run = library.standaloneLab {
                LabSession(library: library, run: run) { showingLab = false; training = false }
                    .analysisHost("Back to endgame")
            } else if training, let daily = library.practice.daily {
                TodayPractice(library: library, session: daily) { training = false }
                    .id(daily.id)
            } else if training, let todayMix {
                ExampleHub(library: library, playing: { active in
                    if !active { self.todayMix = nil; training = false }
                }, startPersonal: { training = true }, todayExclusions: todayMix)
            } else if training, let coordinates {
                CoordinateView(round: coordinates) {
                    self.coordinates = nil
                    training = false
                }
            } else if training, !showingExamples, let session = library.practice.active, let set = session.thinking {
                ThinkingSession(library: library, session: session, set: set) { training = false }
            } else if training, !showingExamples, let session = library.practice.active {
                SessionView(library: library, session: session) { training = false }
            } else if page == .today, !training, let updates,
                      WelcomeView.shouldShow(library: library, updates: updates, locked: online.locked) {
                WelcomeView(updates: updates, imports: imports, addingGames: $welcomeAddingGames,
                            daily: $welcomeDaily) { startToday = true }
                    .disabled(library.busy != nil)
                    .onDisappear { welcomeAddingGames = false }
            } else {
                HStack(spacing: 0) {
                    if !showingExamples && !boardFocused {
                        WorkspaceRail(page: $page, paused: library.hasPausedPractice, labPaused: library.hasPausedLab)
                    }
                    VStack(spacing: 0) {
                        Group {
                            switch page ?? .today {
                            case .today, .train:
                                StartView(library: library, sync: $sync, manual: page == .train, training: $training,
                                          page: $page, focus: $practiceFocus, showLabSetup: {
                                    playDestination = .lab
                                    page = .play
                                }) { round in
                                    coordinates = round
                                    training = true
                                }.environment(\.startToday, $startToday)
                            case .play:
                                PlayView(library: library, page: $page, destination: $playDestination)
                            case .puzzles:
                                ExampleHub(library: library, playing: { active in
                                    showingExamples = active
                                    training = active
                                }, startPersonal: { training = true }, backToPractice: { page = .train })
                            case .games:
                                GamesView(library: library, sync: $sync)
                            case .library:
                                StudyLibraryPage(library: library, repertoire: requestedTool?.tool == .repertoire)
                                    .id(requestedTool?.id)
                            case .progress:
                                ProgressPage(library: library, initialTab: progressTab)
                                    .id(requestedTool?.id)
                            case .analyze:
                                if let analysis {
                                    AnalysisBoardView(session: analysis, library: library)
                                } else {
                                    ContentUnavailableView("Couldn’t open the starting position", systemImage: "exclamationmark.triangle")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if page == .today || page == .train, !training, !library.temporary, !library.hasPausedPractice, let updates {
                            TodayUpdates(updates: updates, hasGames: !library.games.isEmpty)
                        }
                        if !showingExamples && !boardFocused { WorkspaceStatus(library: library) }
                    }
                }
                // Fractional page widths can shift centered sidebar labels by a pixel.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(Desk.base)
                .navigationTitle("Blunderstudy")
                .toolbar {
                    if let navigate, page != .analyze, !boardFocused, !showingExamples {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Analyze", systemImage: Page.analyze.icon) { navigate(.analyze) }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                                .help("Analyze  \(Page.analyze.shortcut.commandLabel)")
                        }
                        .boardToolbarStyle()
                    }
                }
                .disabled(library.busy != nil)
                .overlay {
                    if let busy = library.busy, imports.task == nil {
                        ProgressView(busy).padding(24).background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .modifier(GameImportHost(imports: imports, library: library, analysis: analysis, page: $page, training: $training))
        .puzzleRecallHost(recall)
        .onChange(of: training) { if !training { recall = PuzzleRecall() } }
        .onChange(of: requestedTool?.id, initial: true) {
            if page == .train, requestedTool?.tool == .savedReviews { practiceFocus = .saved }
        }
        .onChange(of: page) {
            if page != .train && page != .puzzles { practiceFocus = .chooser }
        }
        .workspaceDestination(item: $resourceBoard) { root in
            ReferenceBrowser(side: .white, personal: nil, gameID: nil, tree: root, mode: 0)
        }
        .workspaceHost(workspace)
        .onPreferenceChange(BoardFocusKey.self) { boardFocused = $0 }
        .environment(library)
        .environment(\.savedPracticePresented, Binding(get: { training }, set: { showing in
            // A game report can sit several levels above an already active board.
            // Ending from a paused report should leave the player in that report.
            guard showing || training else { return }
            workspace.returnToRoot()
            showingLab = showing && !library.practice.hasSavedSession && library.lab.current != nil
            training = showing
        }))
        .environment(\.openPractice, { training = true })
        .environment(\.playLocalGame, { game in customGame = game; training = true })
        .environment(\.openLab, {
            guard library.standaloneLab != nil else { return }
            playDestination = .lab
            showingLab = true
            training = true
        })
        .environment(\.openTodayMix, { todayMix = $0; training = true })
        .task {
            guard !attemptedOpen else { return }
            await open()
            attemptedOpen = true
        }
        .task(id: library.chessAccounts.map(\.generation) + [sync.chessCom.id]) {
            guard !Task.isCancelled else { return }
            let request = sync.take(.chessCom)
            let active = library.chessAccounts.filter { $0.authorized && !$0.paused }
            guard !active.isEmpty else { return }
            if active.contains(where: { $0.generation == request.generation }) {
                await library.refreshSync(manual: true, allHistory: request.all, username: request.username)
            }
            while !Task.isCancelled {
                await library.refreshSync()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .task(id: library.ready && online.phase == .finished ? online.gameID : nil) {
            if library.ready, online.save == .waiting { await online.importFinished(into: library) }
        }
        .task(id: online.importingResult ? [] : library.lichessAccounts.map(\.generation) + [sync.lichess.id]) {
            guard !Task.isCancelled, !online.importingResult else { return }
            let request = sync.take(.lichess)
            let active = library.lichessAccounts.filter { $0.connected && !$0.paused }
            guard !active.isEmpty else { return }
            if active.contains(where: { $0.generation == request.generation }) {
                await library.refreshLichess(manual: true, allHistory: request.all, username: request.username)
            }
            while !Task.isCancelled {
                await library.refreshLichess()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .sheet(item: $library.pending) { batch in
            ImportView(batch: batch, library: library) {
                if welcomeAddingGames, imports.isWelcomeImport(batch) { updates?.choose(welcomeDaily) }
            }
        }
        .alert("Blunderstudy", isPresented: showingProblem) {
            Button("OK") { library.problem = nil }
        } message: { Text(library.problem ?? "") }
    }

    private var showingProblem: Binding<Bool> {
        Binding(
            get: { library.problem != nil && library.pending == nil },
            set: { if !$0 { library.problem = nil } }
        )
    }

    private func open() async {
        let folder = AppPaths.support
        if !library.ready { await library.open(file: folder.appendingPathComponent("Library.sqlite")) }
        if library.ready, !library.temporary {
            let generation = library.restoreGeneration
            do {
                let events = try await ReferencePuzzleStore.shared.pendingExampleFeedback()
                guard generation == library.restoreGeneration else { return }
                try await library.registerExampleFeedback(events, from: .shared, recovered: true)
            } catch is CancellationError {
                return
            } catch {
                library.problem = [library.problem, "Couldn’t check unfamiliar puzzle feedback. Saved games are unchanged."]
                    .compactMap { $0 }.joined(separator: "\n")
            }
        }
    }
}

extension Font {
    static var trainingTitle: Font { .system(size: 16, weight: .semibold) }
    static var displayTitle: Font { .system(size: 26, weight: .semibold) }
}
