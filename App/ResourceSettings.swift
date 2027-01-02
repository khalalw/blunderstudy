import AppKit
import SwiftUI
import TrainerCore

/// Owned by Settings so switching tabs keeps a download alive. Closing
/// Settings, including the online-play lock, cancels work it started.
@MainActor @Observable
final class ResourceSetup {
    enum Tables: String {
        case missing = "Not installed", selected = "Set found", verified = "Verified", damaged = "Needs repair"
    }

    private(set) var stockfishPath: String?
    enum MaiaStatus { case ready, unavailable, loadFailed }
    private(set) var maia: MaiaStatus?
    private(set) var maiaMessage: String?
    private(set) var tables = Tables.missing
    private(set) var tableMessage: String?
    private(set) var completed: Int?
    private(set) var packs = "Checking…"
    private(set) var puzzles = "Checking…"
    private var task: Task<Void, Never>?
    var busy: Bool { task != nil }
    private(set) var testingMaia = false

    func refresh() async {
        if !AppPaths.includesEngines {
            stockfishPath = ["/opt/homebrew/bin/stockfish", "/usr/local/bin/stockfish"]
                .first(where: FileManager.default.isExecutableFile(atPath:))
        }
        do {
            try await MaiaOpponent.checkInstallation()
            try Task.checkCancellation()
            maia = .ready
        } catch {
            guard !Task.isCancelled else { return }
            maia = error as? MaiaOpponent.Failure == .loadFailed ? .loadFailed : .unavailable
        }
        if !busy { maiaMessage = nil }
        let hasTables = await EndgameTables.shared.hasSelection
        guard !Task.isCancelled else { return }
        if !busy {
            tables = hasTables ? .selected : .missing
            tableMessage = nil
        }
        let count = try? await ReferenceShelf.availablePacks()
        guard !Task.isCancelled else { return }
        packs = count.map { "\($0) of \(ReferencePack.all.count) added" } ?? "Check collection list"
        let inventory = try? await PuzzleImport.shared.inventory()
        guard !Task.isCancelled else { return }
        if let inventory {
            puzzles = inventory.partial ? "Import paused" :
                (inventory.hasFiles ? Desk.count(inventory.imported, "candidate") : "Starter puzzles included")
        } else { puzzles = "Check imports" }
    }

    func cancel() { task?.cancel() }

    func testMaia() {
        guard !busy, maia == .ready else { return }
        testingMaia = true
        maiaMessage = nil
        task = Task {
            defer { task = nil; testingMaia = false }
            let opponent = MaiaOpponent()
            do {
                try Task.checkCancellation()
                _ = try await opponent.reply(in: LabLine(start: Position()), elo: 1500)
                try Task.checkCancellation()
                maiaMessage = "Maia played a legal test move offline."
            } catch {
                if !Task.isCancelled, let failure = error as? MaiaOpponent.Failure {
                    switch failure {
                    case .unavailable: maia = .unavailable
                    case .loadFailed: maia = .loadFailed
                    case .invalidRequest, .invalidResponse: break
                    }
                }
                maiaMessage = Task.isCancelled ? "Test canceled." : error.localizedDescription
            }
            await opponent.stop()
        }
    }

    func verify() {
        guard !busy else { return }
        tableMessage = "Verifying the installed set…"
        task = Task {
            defer { task = nil }
            let valid = await EndgameTables.shared.verified()
            guard !Task.isCancelled else { tableMessage = "Verification canceled."; return }
            tables = valid ? .verified : .damaged
            tableMessage = valid ? "All 290 files passed verification." : "Choose a fresh copy to repair this set."
        }
    }

    func install(from folder: URL?) {
        guard !busy else { return }
        completed = 0
        tableMessage = folder == nil ? "Downloading from the Lichess mirror…" : "Copying local files…"
        task = Task {
            defer { task = nil; completed = nil }
            do {
                try await EndgameTables.shared.install(from: folder) { [weak self] count in
                    await self?.update(count)
                }
                tables = .verified
                tableMessage = "All 290 files passed verification."
            } catch {
                if Task.isCancelled { tableMessage = "Canceled. The previous selection is unchanged." }
                else if let failure = error as? StorageError { tableMessage = failure.localizedDescription }
                else if error is URLError { tableMessage = "Download interrupted. Check your connection and try again." }
                else { tableMessage = "Check folder permissions and free space, then try again." }
            }
        }
    }

    private func update(_ count: Int) {
        completed = count
        if count == 290 { tableMessage = "Checking the complete set…" }
    }
}

struct ResourceSettings<Controls: View>: View {
    let setup: ResourceSetup
    let connection: EngineConnection
    let canOpen: Bool
    let open: (ResourceDestination) -> Void
    @ViewBuilder let stockfishControls: () -> Controls
    @Environment(\.settingsFocus) private var settingsFocus
    @State private var expanded = Set<SettingsTopic>()
    @State private var confirming = false
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Endgame tables, reference games and extra puzzles are optional.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }.disabled(setup.busy)
            }
            row(.installStockfish, connection.engine.name ?? "Stockfish", "cpu", status: stockfishStatus) { stockfish }
            Divider()
            row(.maia, "Maia-3 5M", "person.crop.circle", status: maiaStatus) { maia }
            Divider()
            row(.syzygy, "Syzygy endgames", "square.grid.3x3", status: setup.tables.rawValue) { tables }
            Divider()
            row(.referenceGames, "Lichess reference games", "books.vertical", status: setup.packs) { games }
            Divider()
            row(.puzzles, "Lichess puzzles", "puzzlepiece.fill", status: setup.puzzles) { puzzles }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: refresh) { await setup.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !setup.busy { refresh += 1 }
        }
        .alert("Download Syzygy tables?", isPresented: $confirming) {
            Button("Download") { setup.install(from: nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Download 984 MB from tablebase.lichess.ovh. Allow 1.2 GB of free space. The app keeps your current set and switches only after verifying every file.")
        }
    }

    private func row(_ topic: SettingsTopic, _ title: String, _ icon: String, status: String,
                     @ViewBuilder content: @escaping () -> some View) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(topic) },
            set: { if $0 { expanded.insert(topic) } else { expanded.remove(topic) } }
        )) {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: {
            HStack {
                Image(systemName: icon).frame(width: 22).foregroundStyle(Desk.accent).accessibilityHidden(true)
                Text(title).font(.headline)
                Spacer()
                Text(status).foregroundStyle(Desk.muted).monospacedDigit()
            }.accessibilityElement(children: .combine)
        }
        .onChange(of: settingsFocus, initial: true) {
            if settingsFocus == topic { expanded.insert(topic) }
        }
        .settingsTarget(topic)
    }

    private var stockfishStatus: String {
        if connection.checking { return "Checking…" }
        if connection.usingIncluded { return "Included" }
        if connection.engine.url != nil { return "Connected" }
        if connection.message != nil { return "Check connection" }
        if AppPaths.includesEngines { return "Disconnected" }
        return setup.stockfishPath == nil ? "Not connected" : "Found on this Mac"
    }

    @ViewBuilder private var stockfish: some View {
        Text("Analyze completed games, check new answers and play a practice game.")
        if connection.engine.url == nil && !AppPaths.includesEngines {
            if let path = setup.stockfishPath {
                Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            } else {
                Text("Install with Homebrew in Terminal or choose your own trusted copy.").foregroundStyle(Desk.muted)
                ResourceCommand(command: "brew install stockfish")
            }
        }
        stockfishControls()
        Link("Stockfish source and GPLv3 license", destination: URL(string: "https://github.com/official-stockfish/Stockfish")!)
    }

    private var maiaStatus: String {
        #if arch(arm64)
        switch setup.maia {
        case nil: "Checking…"
        case .ready: MaiaOpponent.included ? "Included" : "Installed"
        case .loadFailed: "Couldn’t load"
        case .unavailable: MaiaOpponent.included ? "Needs repair" : "Not installed"
        }
        #else
        "Requires Apple silicon"
        #endif
    }

    @ViewBuilder private var maia: some View {
        Text("Practice against a local opponent that models human moves.")
        #if arch(arm64)
        if setup.maia == .ready {
            HStack {
                if setup.testingMaia { cancel }
                else { Button("Test Maia") { setup.testMaia() }.disabled(setup.busy) }
                if let message = setup.maiaMessage { Text(message).foregroundStyle(Desk.muted) }
            }
        }
        if setup.maia == .loadFailed {
            Text(MaiaOpponent.Failure.loadFailed.localizedDescription).foregroundStyle(Desk.warning)
        } else if setup.maia == .unavailable && !MaiaOpponent.included {
            Text("Run this command in Terminal from the project folder to install the verified Core ML model. Run it again to check your installation offline.")
                .foregroundStyle(Desk.muted)
            ResourceCommand(command: "bash Scripts/install-maia.sh")
        } else if setup.maia == .unavailable {
            Text(MaiaOpponent.Failure.unavailable.localizedDescription).foregroundStyle(Desk.warning)
        }
        #else
        Text("Local Maia needs an Apple silicon Mac. Stockfish also supports Sparring.")
        #endif
        Link("Maia source and AGPLv3 license", destination: URL(string: "https://github.com/CSSLab/maia3")!)
    }

    @ViewBuilder private var tables: some View {
        Text("Get exact results for supported endings with three to five pieces, including both kings. The complete set takes 984 MB.")
        if setup.busy && !setup.testingMaia {
            if let count = setup.completed {
                ProgressView(value: Double(count), total: 290) {
                    Text("\(count) of 290 files checked")
                }
            }
            cancel
        } else {
            HStack {
                if setup.tables != .missing { Button("Verify") { setup.verify() } }
                if setup.tables != .verified {
                    Button("Download…") { confirming = true }
                    Button("Use local folder…") {
                        let panel = NSOpenPanel()
                        panel.message = "Select a folder with all 290 Syzygy files. The originals stay in place."
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.prompt = "Copy and verify"
                        if panel.runModal() == .OK, let url = panel.url { setup.install(from: url) }
                    }
                }
            }.disabled(setup.busy)
        }
        if let message = setup.tableMessage { Text(message).foregroundStyle(Desk.muted) }
        Link("Syzygy files on the Lichess mirror", destination: URL(string: "https://tablebase.lichess.ovh/tables/standard/")!)
    }

    private var cancel: some View {
        HStack {
            ProgressView().controlSize(.small)
            Button("Cancel") { setup.cancel() }.keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var games: some View {
        Text("Browse completed games separately from your results. Import a local PGN or download a collection from Lichess.")
        ForEach(ReferencePack.all) { pack in
            HStack {
                Text(pack.name)
                Spacer()
                Link(pack.license, destination: pack.licenseURL)
            }.font(.callout)
        }
        route("Open Reference games", .referenceGames)
    }

    @ViewBuilder private var puzzles: some View {
        Text("A verified set is included for offline practice. For more puzzles, download the CC0 database.")
        Link("Get the Lichess puzzle database", destination: URL(string: "https://database.lichess.org/#puzzles")!)
        Text("In Puzzles, choose By skill, then Puzzle sources → Import or resume. Select the downloaded .csv.zst file or a plain CSV. Resume with the same export and Training range. Puzzles use the published Lichess solution and work offline.").foregroundStyle(Desk.muted)
        route("Open Puzzles", .puzzles)
    }

    @ViewBuilder private func route(_ title: String, _ destination: ResourceDestination) -> some View {
        Button(title) {
            open(destination)
        }.disabled(!canOpen || setup.busy || connection.checking)
        if !canOpen { Text("Return to the main workspace to open this section.").foregroundStyle(Desk.muted) }
    }
}

private struct ResourceCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack {
            Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(command, forType: .string)
            }.accessibilityLabel(copied ? "Copied \(command)" : "Copy \(command)")
        }
        .padding(8).background(Desk.inset, in: RoundedRectangle(cornerRadius: 7))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
