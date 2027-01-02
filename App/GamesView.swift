import SwiftUI
import TrainerCore

extension Library {
    // A paused session can still have unanswered positions. Hide names from
    // the search inputs too, so a match count cannot disclose one.
    var showsOpeningNames: Bool {
        practice.active == nil && practice.daily?.finished != false && lab.current == nil
    }
}

extension LibraryGame {
    var title: String { "\(name(.white))  –  \(name(.black))" }
    private static let pgnDate: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .gmt
        parser.dateFormat = "yyyy.MM.dd"
        return parser
    }()

    var date: String {
        if let played = game.playedAt { return played.formatted(date: .abbreviated, time: .omitted) }
        // Date-only PGNs represent a calendar day. Avoid a shift into the previous day
        // on Macs west of UTC, and leave partial dates such as 2026.??.?? intact.
        let raw = game.tags["Date"] ?? game.tags["UTCDate"] ?? "Undated"
        guard let day = Self.pgnDate.date(from: raw), Self.pgnDate.string(from: day) == raw else { return raw }
        return day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
    }
    // The position after an opponent move still counts as seeing the next decision,
    // independently of whose engine lines are being reviewed.
    func reviewedDecision(at ply: Int) -> Int? {
        guard (0...game.moves.count).contains(ply) else { return nil }
        if ply > 0 && game.positions[ply - 1].turn == side { return ply - 1 }
        if ply < game.moves.count && game.positions[ply].turn == side { return ply }
        return nil
    }

    var sparringFinish: String? {
        isSparring ? (game.tags["Termination"] ?? "Practice game") : nil
    }
    var result: String { game.tags["Result"] ?? "?" }
    var source: String { source(showBoardInput: true) }
    func source(showBoardInput: Bool) -> String {
        if let input = lichessBoardInput {
            guard showBoardInput else { return "Lichess" }
            switch input {
            case .chessnut: return "Lichess · Chessnut"
            case .screen: return "Lichess · Screen"
            case .mixed: return "Lichess · Mixed input"
            }
        }
        if synced {
            let provider = syncedFromLichess ? "Lichess" : "Chess.com"
            return provider + (hasFile ? " sync + file" : " sync")
        }
        if game.fromArchive { return "Chess.com archive" }
        return sourceCategory
    }
}

struct AddGameActions: View {
    @Environment(\.showSettingsPage) private var showSettings
    @Environment(GameImports.self) private var imports: GameImports?
    let library: Library
    @Binding var sync: SyncRequests

    var body: some View {
        Button("Import a file", systemImage: "square.and.arrow.down") { imports?.chooseFile(in: library) }
        if library.chessAccounts.contains(where: \.authorized) || library.lichessAccounts.contains(where: \.connected) {
            Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { sync.refresh(library) }
                .disabled(!SyncProvider.allCases.contains { $0.refreshGeneration(in: library) != nil })
        }
        Divider()
        Button("Manage accounts", systemImage: "person.crop.circle") { showSettings(.accounts) }
    }
}

struct AddGamesMenu: View {
    let library: Library
    @Binding var sync: SyncRequests
    var primary = false

    var body: some View {
        Menu("Add games", systemImage: "plus") {
            AddGameActions(library: library, sync: $sync)
        }
        .menuStyle(.button).buttonStyle(DeskButton(primary: primary)).fixedSize()
        .tint(Desk.muted)
        .accessibilityLabel("Add games")
    }
}

// Searching date-only imports can involve thousands of localized date and
// opening lookups. Keep that work off the main actor, independent of engine
// checkpoints. Opening visibility belongs in the key, even for result counts.
struct GameListSearch: Equatable, Sendable {
    let revision: Int
    let query: String
    let color: BoardPerspective?
    let filter: String
    let showNames: Bool
    let chessnutEnabled: Bool

    var all: Bool {
        color == nil && filter == "All games" && query.allSatisfy(\.isWhitespace)
    }

    func matching(in games: [LibraryGame]) async throws -> [LibraryGame] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let initial = Position()
        return try games.filter { item in
            try Task.checkCancellation()
            guard color == nil || item.side == color else { return false }
            if filter != "All games" && !item.source(showBoardInput: chessnutEnabled).hasPrefix(filter) { return false }
            guard !terms.isEmpty else { return true }
            let status = item.game.rated.map { $0 ? "rated" : "casual" } ?? ""
            var fields = [item.title, item.date, item.timeControl, item.result, item.source(showBoardInput: chessnutEnabled),
                          item.game.speed ?? "", status, item.sparringFinish ?? "",
                          item.game.tags["Date"] ?? "", item.game.tags["UTCDate"] ?? ""]
            if showNames {
                fields.append(item.game.openingName ?? "")
                if item.game.positions.first == initial {
                    fields.append(item.game.tags["Opening"] ?? "")
                    fields.append(item.game.tags["ECO"] ?? "")
                }
            }
            let text = fields.joined(separator: " ")
            return terms.allSatisfy { text.localizedStandardContains($0) }
        }
    }
}

struct GamesView: View {
    @Environment(\.queueSummary) private var queue
    @State private var backfill: Library.Backfill?
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    let library: Library
    @Binding var sync: SyncRequests
    @State private var query = ""
    @State private var color: BoardPerspective?
    @State private var filter = "All games"
    @State private var selected: LibraryGame?
    @State private var deletion: Library.GameDeletion?

    @State private var results: (search: GameListSearch, games: [LibraryGame])?

    private var search: GameListSearch {
        GameListSearch(revision: library.gamesChangeNumber, query: query, color: color, filter: filter,
                       showNames: library.showsOpeningNames, chessnutEnabled: chessnutEnabled)
    }

    var body: some View {
        Group {
            if let selected {
                GameReview(item: selected, library: library, back: { self.selected = nil })
            } else if library.games.isEmpty {
                EmptyPane("Your games", systemImage: "books.vertical",
                    description: Text("Import completed standard games to review every move on this Mac.")) {
                    HStack(spacing: 10) {
                        AddGamesMenu(library: library, sync: $sync, primary: true)
                        AnalysisLink(library: library)
                    }
                }
            } else {
                let request = search
                let showNames = request.showNames
                let checking = !request.all && request != results?.search
                let matching = request.all ? library.games : (checking ? [] : results?.games ?? [])
                VStack(spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Games").font(.displayTitle)
                                if !checking { Text(Desk.count(matching.count, "game")).foregroundStyle(.secondary) }
                            }.fixedSize()
                            Text("Games").font(.displayTitle)
                        }
                        Spacer()
                        if queue.backfill.count > 0 {
                            Button("Analyze all missing moves") { backfill = queue.backfill }
                                .buttonStyle(DeskButton())
                                .disabled(library.busy != nil)
                                .help("Check both sides across the entire library, regardless of filters")
                        }
                        AddGamesMenu(library: library, sync: $sync)
                    }.padding(.horizontal, 22).padding(.top, 20)
                    AnalysisBar(library: library).padding(.horizontal)
                    HStack {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(showNames ? "Player, opening, ECO, date, clock, speed or result" :
                                      "Player, date, clock, speed or result", text: $query)
                                .textFieldStyle(.plain)
                            if !query.isEmpty {
                                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                                    .buttonStyle(.plain).labelStyle(.iconOnly)
                            }
                        }.padding(9).background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Desk.rule) }
                        Picker("Source", selection: $filter) {
                            ForEach(["All games", "Chess.com", "Lichess", "PGN", "Sparring"], id: \.self) { Text($0) }
                        }.labelsHidden().frame(width: 126)
                        Picker("Side", selection: $color) {
                            Text("Both").tag(nil as BoardPerspective?)
                            Text("White").tag(BoardPerspective.white as BoardPerspective?)
                            Text("Black").tag(BoardPerspective.black as BoardPerspective?)
                        }.frame(width: 146)
                    }
                    .padding(.horizontal, 22)
                    if !showNames {
                        HiddenOpening(library: library, games: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(matching) { item in
                                GameListRow(item: item, library: library, showNames: showNames,
                                            selected: $selected, deletion: $deletion)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .background(Desk.surface)
                    .overlay {
                        if checking {
                            ProgressView("Searching games…").controlSize(.small)
                        } else if matching.isEmpty {
                            EmptyPane("No matching games", systemImage: "magnifyingglass") {
                                Button("Clear filters") {
                                    query = ""
                                    color = nil
                                    filter = "All games"
                                }
                            }
                        }
                    }
                }
                .task(id: request) {
                    guard !request.all else { results = nil; return }
                    guard results?.search != request,
                          let matches = try? await request.matching(in: library.games),
                          !Task.isCancelled, search == request else { return }
                    results = (request, matches)
                }
            }
        }
        .analysisHost("Back to games")
        .alert("Analyze all missing moves?", isPresented: Binding(
            get: { backfill != nil }, set: { if !$0 { backfill = nil } }
        ), presenting: backfill) { request in
            Button("Analyze") { Task { await library.queueMissingMoves(request) } }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text("""
            Entire library  ·  \(Desk.count(request.count, "game"))

            Your moves  ·  \(request.moves.player)
            Opponent moves  ·  \(request.moves.opponent)
            Total missing moves  ·  \(request.moves.total)

            Completed checks are kept. Paused games stay paused.
            """)
        }
        .alert("Delete game?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { request in
            Button("Delete", role: .destructive) { library.remove(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message(in: library))
        }
    }
}

extension Library.GameDeletion {
    @MainActor func message(in library: Library) -> String {
        var lines = ["Remove \(item.title) and its analysis from this Mac?"]
        var linked = [String]()
        if studies > 0 { linked.append(Desk.count(studies, "study", plural: "studies") + " with notes and lines") }
        if attempts > 0 { linked.append(Desk.count(attempts, "practice attempt")) }
        if reviews > 0 { linked.append(Desk.count(reviews, "scheduled review")) }
        if preparations > 0 { linked.append(Desk.count(preparations, "prepared reply", plural: "prepared replies")) }
        if endings > 0 { linked.append(Desk.count(endings, "endgame position")) }
        if endgameRuns > 0 { linked.append(Desk.count(endgameRuns, "endgame attempt")) }
        if !linked.isEmpty { lines.append("Also deletes " + linked.joined(separator: ", ") + ".") }
        // A game-specific warning would identify an unanswered position even
        // if the player cancels. Show the same possible effects for every game.
        if !library.showsOpeningNames {
            lines.append("If this game is part of your practice, deleting it can end a set or endgame, or skip the current position on Today.")
        }
        if suppressesSync { lines.append("Sync won’t download this game again.") }
        if item.hasFile && !item.isSparring { lines.append("The original file is unaffected.") }
        return lines.joined(separator: "\n\n")
    }
}

private struct GameListRow: View {
    let item: LibraryGame
    let library: Library
    let showNames: Bool
    @Binding var selected: LibraryGame?
    @Binding var deletion: Library.GameDeletion?
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    var body: some View {
        HStack {
            Button {
                selected = item
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Text(item.result).monospacedDigit()
                    }
                    if showNames, let name = item.game.openingName {
                        openingLabel(name)
                    }
                    let details: [String?] = [
                        item.date, item.source(showBoardInput: chessnutEnabled), item.timeControl,
                        item.side.rawValue.capitalized, item.sparringFinish
                    ]
                    Text(details.compactMap { $0 }.joined(separator: "  ·  "))
                        .foregroundStyle(.secondary).lineLimit(1)
                    if let job = library.analyses[item.id] {
                        let moments = showNames ? job.keyMomentCount(in: item) : 0
                        if moments > 0 {
                            Text(Desk.count(moments, "key moment") + job.queueStatus)
                                .font(Desk.caption).foregroundStyle(Desk.muted)
                        } else if job.state != .idle || item.game.moves.indices.contains(where: { job.reportMove(at: $0) != nil }) {
                            Text(job.progress(in: item)).font(.caption).foregroundStyle(Desk.muted)
                        }
                    }
                }
                .padding(.vertical, 13).padding(.horizontal, 6).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                GameAnalysisActions(item: item, library: library)
                Button("Delete game…", role: .destructive) { deletion = library.deletion(of: item) }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(Desk.muted)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .tint(Desk.muted)
            .accessibilityLabel("Game options")
        }
        .overlay(alignment: .bottom) { Divider().padding(.leading, 6) }
    }

    @ViewBuilder private func openingLabel(_ name: String) -> some View {
        // Only indexed names have a code and a name. Leave plain PGN tags intact.
        if let match = name.prefixMatch(of: #/([A-E][0-9]{2}) · /#) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(match.1).font(Desk.caption.monospaced()).fixedSize()
                    .foregroundStyle(Desk.muted)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Desk.inset, in: RoundedRectangle(cornerRadius: 4))
                Text(name[match.range.upperBound...]).lineLimit(2)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
            .help(name)
        } else {
            Text(name).lineLimit(2).help(name)
        }
    }
}
