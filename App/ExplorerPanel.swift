import SwiftUI
import TrainerCore

/// Local and online counts use the same legal move, orientation and outcome order.
struct ReferenceMoveRow: View {
    let board: Position
    let branch: ReferenceBranch
    let total: Int
    let follow: (Move) -> Void

    var body: some View {
        let share = Double(branch.total) / Double(max(1, total))
        Button { follow(branch.move) } label: {
            let move = Text(board.san(branch.move)).fontWeight(.semibold)
            let frequency = Text("\(branch.total.formatted()) · \(share, format: .percent.precision(.fractionLength(1)))")
                .foregroundStyle(Desk.muted)
            let results = Text("\(branch.white) / \(branch.draws) / \(branch.black)")
            let next = Image(systemName: "chevron.right").foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack {
                    move
                    Spacer()
                    frequency
                    results.frame(minWidth: 96, alignment: .trailing)
                    next
                }
                VStack(alignment: .trailing, spacing: 4) {
                    HStack {
                        move
                        Spacer()
                        frequency
                        next
                    }
                    results.font(.callout)
                }
            }.monospacedDigit().padding(7).background(Desk.surface).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("\(board.san(branch.move)), \(branch.total) games, \(branch.white) White wins, \(branch.draws) draws, \(branch.black) Black wins")
    }
}

struct ExplorerPanel: View {
    let source: ExplorerSource
    let board: Position
    let session: ExplorerSession
    let canPlay: Bool
    let follow: (Move) -> Void
    @Environment(Library.self) private var library
    @Environment(\.isEnabled) private var enabled
    @State private var player = ""
    @State private var color = BoardPerspective.white
    @State private var since: Int?
    @State private var speed: String?
    @State private var rating: Int?
    @State private var mode: String?

    private var query: ExplorerQuery? {
        try? ExplorerQuery(position: board, source: source, since: since, speed: speed, rating: rating,
                           player: player, color: color, mode: mode)
    }

    var body: some View {
        let selection = query
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                filters
                if !session.connected {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Lichess opening explorer", systemImage: "network").font(.headline)
                        Text("When you choose Look up position, Lichess receives this position and your filters. Player also sends the username you enter. Your move history and notes stay on this Mac.")
                        Text("This sign-in requests no OAuth scopes. The explorer saves a separate login in Keychain. Play and Sync stay separate.")
                            .foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                actions(selection)
                if let notice = session.notice {
                    Text(notice).foregroundStyle(Desk.accent).fixedSize(horizontal: false, vertical: true)
                }
                if let selection, session.query == selection, let result = session.result {
                    counts(result)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .onChange(of: selection) { session.cancel() }
        .onChange(of: enabled) { if !enabled { session.cancel() } }
        .onDisappear { session.cancel() }
    }

    @ViewBuilder private var filters: some View {
        if source == .player {
            HStack {
                TextField("Lichess username", text: $player)
                Picker("Player color", selection: $color) {
                    Text("White").tag(BoardPerspective.white)
                    Text("Black").tag(BoardPerspective.black)
                }.labelsHidden().deskSegments().frame(width: 128)
            }
            if !player.isEmpty && LichessSync.username(player) == nil {
                Text("Enter one Lichess username.").font(.callout).foregroundStyle(.secondary)
            }
        }
        HStack {
            Picker("Period", selection: $since) {
                Text("All years").tag(nil as Int?)
                ForEach([2025, 2020, 2015, 2010, 2000, 1990, 1980, 1970, 1960], id: \.self) { year in
                    Text("Since \(String(year))").tag(Optional(year))
                }
            }.labelsHidden()
            if source != .masters {
                Picker("Speed", selection: $speed) {
                    Text("All speeds").tag(nil as String?)
                    ForEach(ExplorerQuery.speeds, id: \.self) { value in
                        Text(value == "ultraBullet" ? "UltraBullet" : value.capitalized).tag(Optional(value))
                    }
                }.labelsHidden()
            }
        }
        if source == .lichess {
            Picker("Rating group", selection: $rating) {
                Text("All ratings").tag(nil as Int?)
                ForEach(ExplorerQuery.ratings, id: \.self) { lower in
                    let upper = ExplorerQuery.ratings.first { $0 > lower }
                    Text(upper.map { "\(lower)–\($0 - 1)" } ?? "\(lower)+").tag(Optional(lower))
                }
            }
        } else if source == .player {
            Picker("Game type", selection: $mode) {
                Text("All games").tag(nil as String?)
                Text("Rated").tag(Optional("rated"))
                Text("Casual").tag(Optional("casual"))
            }.deskSegments().labelsHidden()
        }
    }

    @ViewBuilder private func actions(_ selection: ExplorerQuery?) -> some View {
        if session.work != nil {
            HStack {
                ProgressView().controlSize(.small)
                Text(session.query == nil ? "Connecting…" : source == .player ? "Indexing games…" : "Looking up position…")
                Spacer()
                Button("Cancel") { session.cancel() }
            }
        } else if session.connected {
            HStack {
                Button("Look up position") {
                    if let selection { session.lookup(selection, in: library) }
                }.buttonStyle(DeskButton(primary: true)).disabled(selection == nil)
                Spacer()
                Button("Sign out") { session.signOut(in: library) }.help("Sign out of the opening explorer only")
            }
            Text("Sends this position and filters to Lichess" + (source == .player ? ", including the username." : "."))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Sign in to explorer") { session.signIn(in: library) }
                .buttonStyle(DeskButton(primary: true, wide: true))
        }
    }

    @ViewBuilder private func counts(_ result: ExplorerResult) -> some View {
        Divider()
        HStack {
            Text(Desk.count(result.total, "game")).font(.headline)
            Spacer()
            if session.cached { Text("Cached").foregroundStyle(.secondary) }
            if session.work != nil { Text("Partial results").foregroundStyle(.secondary) }
        }
        if let queue = result.queuePosition, queue > 0 {
            Text("Waiting for indexing · Queue position \(queue)").font(.callout)
        }
        if result.total > 0 {
            Text("White wins / Draws / Black wins").font(.caption).foregroundStyle(Desk.muted)
            Text("\(result.white) / \(result.draws) / \(result.black)").monospacedDigit()
            LazyVStack(spacing: 3) {
                ForEach(result.branches) { branch in
                    ReferenceMoveRow(board: board, branch: branch, total: result.total, follow: follow)
                }
            }.disabled(!canPlay)
        } else if session.work == nil && (result.queuePosition ?? 0) == 0 {
            Text("No matching games. Try a wider filter or an earlier position.").foregroundStyle(.secondary)
        }
    }
}
