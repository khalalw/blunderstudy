import SwiftUI
import TrainerCore

struct ReviewMenu: View {
    let library: Library
    let exercise: Exercise

    var body: some View {
        let due = library.practice.dueDate(exercise)
        Menu {
            ForEach([1, 3, 7, 14, 30], id: \.self) { days in
                Button(days == 1 ? "Tomorrow" : "In \(days) days") {
                    library.edit { $0.scheduleReview(exercise, days: days) }
                }
            }
            if due != nil {
                Divider()
                Button("Remove from reviews", systemImage: "bookmark.slash", role: .destructive) {
                    library.edit { $0.scheduleReview(exercise, days: nil) }
                }
            }
        } label: {
            Label(due.map { "Due \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Save for review",
                  systemImage: due == nil ? "bookmark" : "bookmark.fill")
        }
        .help("Verified misses return tomorrow. FSRS adapts later reviews.")
    }
}

enum SyncProvider: String, CaseIterable, Identifiable {
    case chessCom = "Chess.com", lichess = "Lichess"
    var id: Self { self }

    func normalized(_ name: String) -> String? {
        self == .lichess ? LichessSync.username(name) : ChessSync.username(name)
    }

    @MainActor func progress(in library: Library) -> String? {
        self == .lichess ? library.lichessProgress : library.syncProgress
    }

    @MainActor func retryAfter(in library: Library) -> Date? {
        self == .lichess ? library.lichessRetryAfter : library.chessRetryAfter
    }

    @MainActor func refreshGeneration(in library: Library, username: String? = nil, now: Date = .now) -> UUID? {
        guard library.ready, !library.temporary, library.busy == nil, library.pending == nil,
              progress(in: library) == nil, (retryAfter(in: library) ?? .distantPast) <= now else { return nil }
        switch self {
        case .chessCom:
            return library.chessAccounts.first {
                $0.authorized && !$0.paused && (username == nil || $0.username == username)
            }?.generation
        case .lichess:
            return library.lichessAccounts.first {
                $0.connected && !$0.paused && (username == nil || $0.username == username)
            }?.generation
        }
    }
}

/// Each worker observes only its own request ID. Refreshing one service never
/// restarts a fetch in progress on the other.
struct SyncRequests {
    struct Request {
        let id = UUID()
        var generation: UUID?
        var all = false
        var username: String? // nil covers every active account at this provider.
    }

    private(set) var chessCom = Request()
    private(set) var lichess = Request()

    // A view can remount or restart its polling task when membership changes.
    // Consume the manual intent once without changing the task ID.
    mutating func take(_ site: SyncProvider) -> Request {
        switch site {
        case .chessCom:
            defer { chessCom.generation = nil }
            return chessCom
        case .lichess:
            defer { lichess.generation = nil }
            return lichess
        }
    }

    @MainActor mutating func refresh(_ library: Library, historyFor site: SyncProvider? = nil, now: Date = .now) {
        for provider in SyncProvider.allCases where site == nil || site == provider {
            enqueue(library, provider: provider, username: nil, allHistory: site != nil, now: now)
        }
    }

    @MainActor mutating func refresh(_ library: Library, provider: SyncProvider, username: String,
                                     allHistory: Bool = false, now: Date = .now) {
        guard let name = provider.normalized(username) else { return }
        enqueue(library, provider: provider, username: name, allHistory: allHistory, now: now)
    }

    @MainActor private mutating func enqueue(_ library: Library, provider: SyncProvider, username: String?,
                                             allHistory: Bool, now: Date) {
        guard let generation = provider.refreshGeneration(in: library, username: username, now: now) else { return }
        let request = Request(generation: generation, all: allHistory, username: username)
        switch provider {
        case .chessCom: chessCom = request
        case .lichess: lichess = request
        }
    }
}

struct SyncView: View {
    let library: Library
    @Binding var requests: SyncRequests
    let canDeleteGames: Bool
    @State private var setup: Editor?
    @State private var removing: Editor?

    private struct Editor: Equatable {
        let site: SyncProvider
        var username: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if library.temporary {
                Text("Reopen your saved library to add accounts.")
            } else if !library.ready {
                Text("Open your library to add accounts.")
            } else {
                if library.chessAccounts.contains(where: \.authorized) ||
                    library.lichessAccounts.contains(where: \.connected) {
                    HStack(spacing: 18) {
                        Text("Active accounts sync about every 12 hours while the app is open.")
                            .foregroundStyle(Desk.muted)
                        Spacer(minLength: 0)
                        Button("Refresh all", systemImage: "arrow.clockwise") { requests.refresh(library) }
                            .buttonStyle(DeskButton()).fixedSize()
                            .keyboardShortcut("r", modifiers: .command)
                            .help("Refresh all available accounts  ⌘R")
                            .disabled(!SyncProvider.allCases.contains { $0.refreshGeneration(in: library) != nil })
                    }
                    Divider()
                }
                provider(.chessCom).settingsTarget(.chessCom)
                Divider()
                provider(.lichess).settingsTarget(.lichess)
                Divider()
                Text("Blunderstudy is independent of Chess.com and Lichess.")
                    .font(.caption).foregroundStyle(Desk.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .alert("Remove \(removing?.username ?? "") and delete synced games?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { account in
            Button("Remove account and games", role: .destructive) {
                if let name = account.username { remove(name, from: account.site, deleteGames: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("This deletes games saved only through this \(account.site.rawValue) account, including their analysis, linked studies, notes, attempts and reviews. Games also imported from files or synced through another account are kept.")
        }
    }

    private func provider(_ site: SyncProvider) -> some View {
        let add = Editor(site: site)
        let empty = site == .lichess ? library.lichessAccounts.isEmpty : library.chessAccounts.isEmpty
        let counts = empty ? [:] : gameCounts(for: site)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(site.rawValue).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    if empty && setup != add {
                        Text("Sync public games or save a username for PGN imports.")
                            .font(.callout).foregroundStyle(Desk.muted)
                    }
                }
                Spacer()
                if setup != add {
                    Button("Add username", systemImage: "plus") { setup = add }
                        .buttonStyle(DeskButton()).fixedSize()
                        .accessibilityLabel("Add \(site.rawValue) username")
                }
            }
            if let progress = site.progress(in: library) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).foregroundStyle(Desk.muted)
                }
            } else if let retry = site.retryAfter(in: library), retry > .now {
                Text("\(site.rawValue) requested a delay until \(time(retry)).")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            if setup == add {
                SyncSetup(library: library, site: site, saved: nil, cancel: { setup = nil })
            }
            if site == .lichess {
                ForEach(library.lichessAccounts, id: \.username) { state in
                    account(site, name: state.username, count: counts[state.username, default: 0],
                            connected: state.connected, offline: state.offlineOnly, paused: state.paused,
                            all: state.allHistory, last: state.lastSuccess, next: state.nextCheck, failure: state.failure)
                }
            } else {
                ForEach(library.chessAccounts, id: \.username) { state in
                    if let name = state.username {
                        account(site, name: name, count: counts[name, default: 0],
                                connected: state.authorized, offline: state.offlineOnly, paused: state.paused,
                                all: state.allHistory, last: state.lastSuccess, next: state.nextCheck, failure: state.failure)
                    }
                }
            }
        }
    }

    private func gameCounts(for site: SyncProvider) -> [String: Int] {
        var counts = [String: Int]()
        for game in library.games where game.synced && game.syncedFromLichess == (site == .lichess) {
            for name in game.syncUsernames { counts[name, default: 0] += 1 }
        }
        return counts
    }

    @ViewBuilder private func account(_ site: SyncProvider, name: String, count: Int, connected: Bool,
                                      offline: Bool, paused: Bool, all: Bool, last: Date?, next: Date?,
                                      failure: SyncFailure?) -> some View {
        let editor = Editor(site: site, username: name)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline).foregroundStyle(Color.primary).lineLimit(1).help(name)
                if !connected {
                    Text(offline ? "Saved for offline imports" : "Disconnected")
                } else if paused {
                    Text("Paused")
                } else {
                    if let failure, failure != .limited { Text(failure.localizedDescription).foregroundStyle(Desk.warning) }
                    let times = [last.map { "Last sync \(time($0))" }, next.map { "Next \(time($0))" }].compactMap { $0 }
                    if !times.isEmpty {
                        Text(times.joined(separator: "  ·  "))
                    } else if failure == nil {
                        Text("Waiting for first sync")
                    }
                }
            }
            .font(.callout).foregroundStyle(Desk.muted)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if connected || count > 0 {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Desk.count(count, "game")).monospacedDigit()
                    if connected {
                        Text(all ? "All history" : "Started with 90 days").font(.caption).foregroundStyle(Desk.muted)
                    }
                }.fixedSize()
            }
            if !connected && setup != editor {
                Button(offline ? "Connect" : "Reconnect") { setup = editor }
                    .buttonStyle(DeskButton())
                    .accessibilityLabel("\(offline ? "Connect" : "Reconnect") \(site.rawValue) account \(name)")
            }
            Menu {
                if connected {
                    let canRefresh = site.refreshGeneration(in: library, username: name) != nil
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        requests.refresh(library, provider: site, username: name)
                    }.disabled(!canRefresh)
                    if !all {
                        Button("Import all history", systemImage: "clock.arrow.circlepath") {
                            requests.refresh(library, provider: site, username: name, allHistory: true)
                        }.disabled(!canRefresh)
                    }
                    Divider()
                    Button(paused ? "Resume" : "Pause", systemImage: paused ? "play" : "pause") {
                        pause(!paused, name: name, site: site)
                    }
                    Button("Disconnect", systemImage: "xmark.circle") {
                        pause(true, name: name, site: site, disconnect: true)
                    }
                    Divider()
                }
                Button(count > 0 ? "Remove account and keep games" : "Remove account", systemImage: "person.badge.minus") {
                    remove(name, from: site)
                }
                if count > 0 {
                    Button("Remove account and games…", systemImage: "trash", role: .destructive) { removing = editor }
                        .disabled(!canDeleteGames)
                    if !canDeleteGames { Text("Return to the main screen before deleting games.") }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Manage \(site.rawValue) account \(name)").help("Manage \(name)")
        }
        if setup == editor {
            SyncSetup(library: library, site: site, saved: name, reconnecting: !offline, cancel: { setup = nil })
        }
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }

    private func pause(_ paused: Bool, name: String, site: SyncProvider, disconnect: Bool = false) {
        if !library.setAccountPaused(paused, username: name, lichess: site == .lichess, disconnect: disconnect),
           library.problem == nil { library.problem = "Couldn’t update this account. Please try again." }
    }

    private func remove(_ name: String, from site: SyncProvider, deleteGames: Bool = false) {
        guard !deleteGames || canDeleteGames else { return }
        if library.removeAccount(username: name, lichess: site == .lichess, deleteGames: deleteGames) {
            if setup == Editor(site: site, username: name) { setup = nil }
        } else if library.problem == nil {
            library.problem = "Couldn’t remove this account. Please try again."
        }
    }
}

struct SyncSetup: View {
    let library: Library
    let site: SyncProvider
    let saved: String?
    var reconnecting = false
    let cancel: () -> Void
    var onConnect: (() -> Void)?
    @State private var username = ""
    @State private var confirmed = false
    @State private var failed = false
    @FocusState private var editing: Bool

    private var lichess: Bool { site == .lichess }
    private var name: String? { site.normalized(saved ?? username) }

    private var validation: String? {
        guard saved == nil, !username.isEmpty else { return nil }
        guard let name else {
            return lichess ? "Use 2–30 letters, numbers, hyphens or underscores, including at least one letter." :
                "Use up to 64 letters, numbers, hyphens or underscores."
        }
        let duplicate = lichess ? library.lichessAccounts.contains { $0.username == name } :
            library.chessAccounts.contains { $0.username == name }
        return duplicate ? "This username is already listed under \(site.rawValue)." : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if saved == nil {
                TextField("\(site.rawValue) username", text: $username)
                    .textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
                    .focused($editing)
                    .task {
                        await Task.yield()
                        if !Task.isCancelled { editing = true }
                    }
                    .onChange(of: username) { confirmed = false; failed = false }
                if let validation { Text(validation).font(.callout).foregroundStyle(Desk.warning) }
            }
            Text(reconnecting ? "Resume syncing completed games. Your saved history stays on this Mac." :
                    "Sync starts with 90 days of completed standard games. No password needed.")
                .font(.callout).foregroundStyle(Desk.muted)
            Toggle("This is my \(site.rawValue) account. Sync my public games automatically while Blunderstudy is open.",
                   isOn: $confirmed)
                .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
            if failed { Text("Couldn’t save this account. Please try again.").foregroundStyle(Desk.warning) }
            HStack {
                if saved == nil && onConnect == nil {
                    Button("Save offline") { save(offline: true) }
                        .buttonStyle(DeskButton()).disabled(name == nil || validation != nil)
                        .help("Save the username on this Mac for file imports without contacting \(site.rawValue).")
                }
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(DeskButton())
                    .keyboardShortcut(onConnect == nil ? nil : .cancelAction)
                Button("Connect and sync") { save(offline: false) }
                    .buttonStyle(DeskButton(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(!confirmed || name == nil || validation != nil)
            }
        }
    }

    private func save(offline: Bool) {
        guard let name, validation == nil, offline || confirmed else { return }
        let success: Bool
        if offline {
            success = library.addOfflineAccount(name, lichess: lichess)
        } else if lichess {
            success = library.addLichessAccount(name, confirmed: confirmed)
        } else {
            success = library.addChessAccount(name, authorizationConfirmed: confirmed)
        }
        if success {
            cancel()
            onConnect?()
        } else { failed = true }
    }
}
