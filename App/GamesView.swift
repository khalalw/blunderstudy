import SwiftUI
import TrainerCore

struct ImportView: View {
    let batch: ImportBatch
    let library: Library
    @State private var player = ""
    @State private var fixed = false
    @State private var side = BoardPerspective.white
    @State private var confirmed = false
    @State private var analyze = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let archive = batch.games.first?.fromArchive == true
        let names = batch.names
        let lichess = batch.games.allSatisfy { $0.id.hasPrefix("lichess-") }
        let chess = archive || batch.games.allSatisfy { $0.id.hasPrefix("chesscom-") }
        let mixed = !lichess && !chess && batch.games.contains { $0.id.hasPrefix("lichess-") || $0.id.hasPrefix("chesscom-") }
        let lichessNames = library.lichessAccounts.map(\.username)
        let chessNames = library.chessAccounts.compactMap(\.username)
        let saved = Set(lichess ? lichessNames : chess ? chessNames : chessNames + lichessNames)
        let matches = names.filter { saved.contains($0.lowercased()) }
        let name = player.trimmingCharacters(in: .whitespacesAndNewlines)
        let selection = !fixed && name.isEmpty ? [] : batch.matching(fixed ? "" : name, fallback: side)
        VStack(alignment: .leading, spacing: 16) {
            Text("Import completed games").font(.title2.bold())
            Text("New games  \(batch.games.count)   ·   Duplicates  \(batch.duplicates)   ·   Issues  \(batch.issues.count)")
                .foregroundStyle(.secondary)
            if !batch.games.isEmpty {
                Text("Which player are you?").font(.headline)
                if archive {
                    Text("This local Chess.com archive is unverified. Confirm your username before importing.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    SegmentedChoice(title: "Match by", selection: $fixed,
                                    options: [("Username", false), ("Same color in every game", true)])
                }
                if fixed {
                    Picker("I played", selection: $side) {
                        Text("White").tag(BoardPerspective.white)
                        Text("Black").tag(BoardPerspective.black)
                    }
                } else {
                    HStack {
                        TextField("Your PGN name or username", text: $player)
                        Menu("Players") {
                            if !matches.isEmpty {
                                Section("Your accounts") {
                                    ForEach(matches, id: \.self) { value in
                                        Button(value) { player = value }
                                    }
                                }
                            }
                            ForEach(Array(names.filter { !saved.contains($0.lowercased()) }.prefix(30)), id: \.self) { value in
                                Button(value) { player = value }
                            }
                        }.fixedSize()
                    }
                }
                Text("Only matching games are imported. Your color stays at the bottom. You can practice eligible positions right away.")
                    .foregroundStyle(.secondary)
                Toggle("Analyze imported games", isOn: $analyze)
                if analyze {
                    Text("Stockfish checks both sides while the app is open, including on battery. Pause or resume in Games.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("These are my completed games and the side is correct.", isOn: $confirmed)
            }
            if !batch.issues.isEmpty {
                ScrollView {
                    Text(batch.issues.joined(separator: "\n")).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 110)
            }
            if let error = library.problem { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Close") {
                    library.problem = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                if !batch.games.isEmpty {
                    Button("Import \(selection.count)") { library.confirmImport(selection, analyze: analyze) }
                        .disabled(!confirmed || selection.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(26).frame(width: 525)
        .onAppear {
            guard !mixed else { return }
            if !matches.isEmpty {
                if matches.count == 1 { player = matches[0] }
                return
            }
            if archive || (!saved.isEmpty && !names.isEmpty) { return }
            if let first = names.first { player = first }
            else { fixed = true }
        }
        .onChange(of: player) { _, _ in confirmed = false }
        .onChange(of: fixed) { _, _ in confirmed = false }
        .onChange(of: side) { _, _ in confirmed = false }
    }
}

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
    let library: Library
    @Binding var sync: SyncRequests

    var body: some View {
        Button("Import a file", systemImage: "square.and.arrow.down") { library.chooseFile() }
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
    @State private var deletion: LibraryGame?

    private func matching(showNames: Bool) -> [LibraryGame] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let color = color, filter = filter
        if terms.isEmpty, color == nil, filter == "All games" { return library.games }
        return library.games.filter { item in
            guard color == nil || item.side == color else { return false }
            if filter != "All games" && !item.source(showBoardInput: chessnutEnabled).hasPrefix(filter) { return false }
            guard !terms.isEmpty else { return true }
            let status = item.game.rated.map { $0 ? "rated" : "casual" } ?? ""
            var fields = [item.title, item.date, item.timeControl, item.result, item.source(showBoardInput: chessnutEnabled),
                          item.game.speed ?? "", status, item.sparringFinish ?? "",
                          item.game.tags["Date"] ?? "", item.game.tags["UTCDate"] ?? ""]
            if showNames {
                fields.append(item.game.openingName ?? "")
                if item.game.positions.first == Position() {
                    fields.append(item.game.tags["Opening"] ?? "")
                    fields.append(item.game.tags["ECO"] ?? "")
                }
            }
            let text = fields.joined(separator: " ")
            return terms.allSatisfy { text.localizedStandardContains(String($0)) }
        }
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
                let showNames = library.showsOpeningNames
                let matching = matching(showNames: showNames)
                VStack(spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Games").font(.displayTitle)
                                Text(Desk.count(matching.count, "game")).foregroundStyle(.secondary)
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
                        if matching.isEmpty {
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
        ), presenting: deletion) { item in
            Button("Delete", role: .destructive) { library.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            let affected = library.practice.attempts.filter { $0.exercise.gameID == item.id }.count
            Text("Remove \(item.title), its analysis, and \(affected) related attempts from this Mac? Any session containing the game will end. The original file is unaffected.")
        }
    }
}

private struct GameListRow: View {
    let item: LibraryGame
    let library: Library
    let showNames: Bool
    @Binding var selected: LibraryGame?
    @Binding var deletion: LibraryGame?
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
                Button("Delete game…", role: .destructive) { deletion = item }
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

// The Games page can replace its report with an unscored retry or
// Compare without opening a workspace or starting a practice session.
struct ReportPracticeKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

struct GameReview: View {
    let item: LibraryGame
    let library: Library
    let back: () -> Void
    @State private var ply: Int
    @State private var initialMove: Move?
    @State private var inspecting = false
    private let backTitle: String
    private let fromEvidence: Bool

    init(item: LibraryGame, library: Library, startPly: Int = 0, initialMove: Move? = nil,
         backTitle: String? = nil, back: @escaping () -> Void) {
        self.item = item
        self.library = library
        self.back = back
        fromEvidence = startPly > 0 && backTitle != "Today" && backTitle != "Practice"
        self.backTitle = backTitle ?? (fromEvidence ? "Evidence" : "Games")
        _ply = State(initialValue: startPly)
        _initialMove = State(initialValue: initialMove)
    }
    @State private var checking = false
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    @State private var line: [String]?
    @State private var step = 1
    @Environment(LocalEngine.self) private var engine

    private var game: Game { item.game }
    private var job: GameAnalysis? { library.analyses[item.id] }
    private var alternatives: [Int] {
        guard library.showsOpeningNames, let job else { return [] }
        return game.moves.indices.filter { index in
            guard !job.disputed(index), let result = job.reportMove(at: index)?.assessment else { return false }
            return result.hasReviewLines && result.best != game.moves[index].uci
        }
    }

    // The inspector follows the selected move. At the initial position keep
    // the player's first decision available if they are on move.
    private var selectedIndex: Int? { ply > 0 ? ply - 1 : decisionIndex }
    private var decisionIndex: Int? { branching ? nil : item.reviewedDecision(at: ply) }

    // Keep the ordinary replay cheap until the first search or deviation.
    // On a variation, ply remains the last position in the recorded game.
    @State private var tree: AnalysisBoard?
    @State private var invalidLine = false
    @State private var analyzing = false
    @State private var autoStartEngine = true
    @State private var showSettings = false
    @State private var linesHidden = false
    @State private var reading: AnalysisReading?
    private var branching: Bool { tree?.gameFork != nil }
    private var nextMove: Move? {
        if !branching && game.moves.indices.contains(ply) { return game.moves[ply] }
        guard library.showsOpeningNames, let tree, branching || tree.ply == ply else { return nil }
        return tree.continuations.first
    }
    @State private var reportMode = false
    @State private var blind = [Int]()
    @State private var whyNot: WhyNotQuestion?

    var body: some View {
        if let index = blind.first, let decision = Decision(.game(item.id, index), library: library.gamesByID),
           let result = decision.reportRetry(in: job) {
            BlindReportRetry(decision: decision, solution: result,
                             reveal: { library.revealedSolution(.game(item.id, index)) },
                             next: blind.count > 1 ? { blind.removeFirst() } : nil,
                             close: { blind.removeAll() })
                .id("\(item.id)-\(index)-\(result.best)")
                .onAppear { library.sawDecision(.game(item.id, index)) }
                .preference(key: ReportPracticeKey.self, value: true)
        } else {
            reviewWorkspace
                .onAppear {
                    guard let move = initialMove else { return }
                    initialMove = nil
                    play(move, from: game.positions[ply], preview: nil)
                }
                .whyNot($whyNot)
                .preference(key: ReportPracticeKey.self, value: whyNot != nil)
                .onChange(of: decisionIndex, initial: true) { _, index in
                    if let index { library.sawDecision(.game(item.id, index)) }
                }
        }
    }

    private func boardScore(focused: Bool) -> WhiteEvaluation? {
        guard library.showsOpeningNames, line == nil else { return nil }
        if analyzing, !reportMode, !focused, let tree {
            guard let reading, reading.search == AnalysisSearch(tree, engine: engine) else { return nil }
            return reading.score
        }
        guard !branching, ply > 0, let job, !job.disputed(ply - 1) else { return nil }
        return job.reportMove(at: ply - 1)?.assessment.replayScore(mover: game.positions[ply - 1].turn)
    }

    private var reviewWorkspace: some View {
        FocusBoard(available: line == nil, clock: branching ? nil : AnyView(ReplayClocks(game: game, ply: ply))) { focused in
            review(focused: focused)
        }
    }

    private func review(focused: Bool) -> some View {
        let preview = selectedIndex.flatMap { index in
            line.map { Replay(position: game.positions[index], line: $0, step: step, limit: $0.count) }
        }
        let frame: ReplayFrame
        let previous: Position?
        if let preview, let index = selectedIndex {
            frame = ReplayFrame(position: preview.position, ply: index + preview.current, lastMove: preview.highlight)
            previous = preview.previous ?? (index > 0 ? game.positions[index - 1] : nil)
        } else if branching, let tree {
            frame = ReplayFrame(position: tree.position, ply: tree.ply, lastMove: tree.lastMove)
            previous = tree.history.boards.dropLast().last
        } else {
            frame = ReplayFrame(game: game, ply: ply)
            previous = ply > 0 ? game.positions[ply - 1] : nil
        }
        let graded = preview == nil && !branching && library.showsOpeningNames
        return VStack(alignment: .leading, spacing: 10) {
            reviewHeader
                .frame(height: focused ? 0 : nil)
                .opacity(focused ? 0 : 1)
                .allowsHitTesting(!focused)
                .accessibilityHidden(focused)
            HStack(spacing: focused ? 0 : 18) {
                VStack {
                    ChessBoard(position: frame.position, side: item.side, highlight: frame.lastMove, replayPly: frame.ply,
                               sound: preview == nil ? .replay : nil,
                               quality: graded ? game.quality(at: ply - 1, analysis: job) : nil, inspectPieces: true,
                               play: { play($0, from: frame.position, preview: preview) })
                        .evaluationBar(boardScore(focused: focused), side: item.side)
                    Group {
                        if let preview { preview.controls($step) }
                        else { controls(focused: focused) }
                    }.frame(height: 32)
                }.frame(maxWidth: .infinity)
                inspector(preview: preview, focused: focused).collapseInspector(focused)
            }
            .threatReview(frame.position, previous: previous, access: focused ? .hidden : .review)
        }
        .padding(14).background(Desk.base)
        .workspaceDestination(isPresented: $inspecting) {
            if let index = decisionIndex { AnyView(MaterialDetail(library: library, item: item, ply: index)) }
        }
        .alert("Couldn’t replay this position", isPresented: $invalidLine) {
            Button("OK", role: .cancel) {}
        }
        .onPreferenceChange(AnalysisReading.Key.self) { reading = $0 }
        .onChange(of: branching || (analyzing && !reportMode && !focused) ? frame.position : nil) { _, position in
            if let position { library.sawAnalysisBoard(position, gameID: item.id) }
        }
        .onDisappear { cancel() }
        .onChange(of: engine.url) { cancel() }
        .onChange(of: library.showsOpeningNames) { _, visible in
            if !visible {
                analyzing = false
                showSettings = false
                go(ply)
            }
        }
    }

    private func controls(focused: Bool) -> some View {
        MoveNavigation(label: "\(ply) / \(game.moves.count)", ply: ply, count: game.moves.count,
                       tree: tree, canAdvance: nextMove != nil, go: go, back: stepBack, forward: stepForward)
        .padding(.trailing, focused ? 0 : 32)
        .frame(maxWidth: 420)
        .overlay(alignment: .trailing) {
            if !branching && !focused { SparringLink(item: item, ply: ply) }
        }
        .background {
            if branching && !showSettings {
                Button("Return to game") { go(ply) }.keyboardShortcut(.cancelAction).hidden()
            }
        }
    }

    private var reviewHeader: some View {
        let report = GameReport(item: item, analysis: job)
        let ready = report.hasReview
        return VStack(spacing: 10) {
            HStack {
                WorkspaceBackButton(backTitle, escape: !showSettings && !branching) { back() }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 15, weight: .semibold)).help(item.title)
                    let side = item.side.rawValue.capitalized
                    ViewThatFits(in: .horizontal) {
                        Text("\(side)  ·  \(item.timeControl)  ·  \(item.result)").fixedSize()
                        Text("\(side)  ·  \(item.result)")
                    }
                    .font(.callout).foregroundStyle(Desk.muted)
                    .help(item.timeControl)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if line == nil && !branching {
                    Divider().frame(height: 18)
                    StudyLink(library: library, item: item, ply: ply).labelStyle(.iconOnly)
                        .help("Open this position in Studies")
                    ReferenceLink(side: item.side, gameID: item.id) {
                        try AnalysisBoard(game: game, ply: ply)
                    }.labelStyle(.iconOnly).help("Find this position in reference games")
                } else if library.showsOpeningNames, let tree, let fork = tree.gameFork {
                    StudyLink(library: library, item: item, ply: fork, side: item.side, label: "Save line to Studies",
                              prepare: { try library.reviewStudy(item, variation: tree) })
                        .fixedSize()
                }
                Divider().frame(height: 18)
                GameAnalysisActions(primary: !ready && !reportMode, item: item, library: library)
                let title = report.turningPoints.isEmpty ? "Game report" : "Key moments"
                Button(reportMode ? "Move list" : title, systemImage: reportMode ? "list.bullet" : "chart.xyaxis.line") {
                    go(ply)
                    reportMode.toggle()
                }.buttonStyle(DeskButton(primary: ready && !reportMode))
                .help("Open the game report to review turning points, time use and decisions")
                .accessibilityLabel(reportMode ? "Move list" : "Game report")
            }
            // A fresh game should not pay for a second row of empty controls.
            let choices = alternatives
            if job?.state == .queued || job?.state == .paused || !choices.isEmpty {
                HStack(spacing: 12) {
                    if let job, job.state != .idle {
                        Text(job.progress(in: item)).font(.callout).foregroundStyle(Desk.muted)
                        ProgressView(value: Double(job.analysisTotal(in: item) - job.pendingAnalysis(in: item).count),
                                     total: Double(max(1, job.analysisTotal(in: item))))
                            .frame(maxWidth: 160).accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    if let first = choices.first {
                        Button("Next alternative (\(choices.count))") {
                            go((choices.first { $0 + 1 > ply } ?? first) + 1)
                        }.buttonStyle(.plain).foregroundStyle(Desk.muted).lineLimit(1)
                    }
                }
            }
            if library.analysisProblem != nil || job?.state == .queued {
                AnalysisBar(library: library)
            }
        }
    }

    @ViewBuilder private func inspector(preview: Replay?, focused: Bool) -> some View {
        if reportMode {
            GameReportView(library: library, item: item, ply: ply, go: go, line: $line, step: $step,
                           blind: $blind, whyNot: $whyNot)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !library.showsOpeningNames {
                    HiddenOpening(library: library)
                } else {
                    if !focused {
                        LiveAnalysis(tree: tree, showSettings: $showSettings, linesHidden: $linesHidden,
                                     toggle: Binding(get: { analyzing }, set: { toggle($0, preview: preview) }),
                                     select: chooseCandidate)
                        Divider()
                    }
                    if branching, let tree {
                        HStack {
                            Text(tree.turnStatus).font(.headline)
                            Spacer()
                            CopyFEN(position: tree.position).labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                    } else if let name = game.openingName {
                        Text(name).font(.headline).lineLimit(3)
                    }
                }
                if !branching && !analyzing {
                    if let finish = item.sparringFinish { Text(finish) }
                    Text(item.date).foregroundStyle(.secondary)
                }
                if !branching, library.showsOpeningNames, line == nil, game.positions[ply].smallEnding {
                    EndgameLabel(item: item, ply: ply).id(ply)
                }
                Divider()
                moveList.frame(minHeight: 84)
                if line != nil { Button("Back to game") { line = nil } }
                if branching, let tree {
                    VariationReplies(tree: tree) { move in self.tree?.play(move) }
                }
                if library.showsOpeningNames {
                    if !branching && !analyzing, let index = selectedIndex {
                        moveDetails(at: index)
                    } else {
                        ThreatControls()
                    }
                }
            }
            .deskPanel(14).frame(width: 312)
        }
    }

    private func moveDetails(at index: Int) -> some View {
        MoveDetails(index: index) {
            VStack(alignment: .leading, spacing: 12) {
                if game.positions[index].turn == item.side {
                    ReviewMenu(library: library, exercise: .game(item.id, index))
                }
                if line == nil, decisionIndex == ply, game.positions[ply].labEnding {
                    LabSaveButton(library: library, item: item, ply: ply).id(ply)
                }
                if !checking, let review = job?.reportMove(at: index) {
                    savedReview(review, at: index)
                } else {
                    GameCommentary(item: item, library: library, index: ply - 1)
                    if checking {
                        Button("Cancel analysis") { cancel() }
                    } else if engine.url != nil {
                        Button("Check \(game.san[index])", action: evaluate)
                    } else {
                        AnalysisSettingsLink { Text("Connect Stockfish to check moves") }
                    }
                    ThreatControls()
                }
                if let error { Text(error).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func savedReview(_ review: ReviewedMove, at index: Int) -> some View {
        let result = review.assessment
        let mover = game.positions[index].turn
        let label = index == ply ? "Next" : (mover == item.side ? "You" : "Opponent")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(label) · \(game.san[index])").font(.headline)
                Spacer()
                if engine.url != nil {
                    Button("Recheck", systemImage: "arrow.clockwise", action: evaluate)
                        .labelStyle(.iconOnly).help("Recheck with the current engine")
                }
            }
            if let quality = game.quality(at: index, analysis: job) {
                HStack {
                    QualityMark(quality: quality).accessibilityHidden(true)
                    Text(game.missedChance(at: index, analysis: job)?.rawValue ?? quality.rawValue).font(.callout.weight(.medium))
                }
            } else if job?.disputed(index) != true {
                Text(game.missedChance(at: index, analysis: job)?.rawValue ?? result.verdict).font(.callout.weight(.medium))
            }
            if ply != index || line != nil {
                GameCommentary(item: item, library: library, index: index)
            }
            ThreatControls()
            if !fromEvidence, let review = result.material, !review.targets.isEmpty {
                Button("Review attacked piece") { inspecting = true }
            }
            if job?.disputed(index) == false, result.hasReviewLines {
                ReviewLines(library: library, item: item, index: index, review: review, line: $line, step: $step)
                if line?.first == result.best, let decision = Decision(.game(item.id, index), library: [item]) {
                    ReportWhyNotButton(decision: decision, solution: result) { whyNot = $0 }
                }
            }
        }
    }

    private var moveList: some View {
        let clocks = game.replayClocks
        let showAnalysis = library.showsOpeningNames
        let version = showAnalysis ? library.analysisVersion(for: item.id) : nil
        let analysis = showAnalysis ? job : nil
        return MoveList(root: game.positions[0], count: game.moves.count, ply: ply, tree: showAnalysis ? tree : nil,
                        select: selectVariation) { index in
            GameMoveCell(item: item, index: index, clock: clocks[index], selected: !branching && ply == index + 1,
                         showAnalysis: showAnalysis, version: version, job: analysis, go: go)
                .equatable()
        }
        .overlay {
            if game.moves.isEmpty && item.isSparring && tree == nil {
                Text("Time ran out before the first move.").foregroundStyle(Desk.muted)
            }
        }
    }

    private func stepBack() {
        if branching, let tree { self.tree?.goBack(to: tree.ply - 1) }
        else { go(ply - 1) }
    }

    private func stepForward() {
        guard let move = nextMove else { return }
        if !branching && ply < game.moves.count { go(ply + 1) }
        else { tree?.play(move) }
    }

    private func selectVariation(_ path: [AnalysisBoard.Step]) {
        guard var next = tree else { return }
        next.select(path)
        show(next)
    }

    private func chooseCandidate(_ moves: [String]) {
        guard var next = tree else { return }
        do {
            try next.openVariation(moves)
            if let index = decisionIndex, index == ply { library.revealedSolution(.game(item.id, index)) }
            show(next)
        } catch { invalidLine = true }
    }

    private func toggle(_ enabled: Bool, preview: Replay?) {
        // Practice and automatic draws can stop a search without changing this choice.
        autoStartEngine = enabled
        if !enabled { analyzing = false; return }
        do {
            show(try analysisTree(preview: preview))
            analyzing = true
        } catch { invalidLine = true }
    }

    private func play(_ move: Move, from position: Position, preview: Replay?) {
        if let preview {
            if move == preview.nextMove { step = preview.current + 1; return }
        } else if move == nextMove {
            stepForward()
            return
        }
        guard library.showsOpeningNames else { return }
        do {
            var next = try analysisTree(preview: preview)
            guard next.position == position, next.play(move) else { throw LabError.invalid }
            if !branching && autoStartEngine { analyzing = true }
            show(next)
        } catch { invalidLine = true }
    }

    private func analysisTree(preview: Replay?) throws -> AnalysisBoard {
        var next = try tree ?? AnalysisBoard(reviewing: game, ply: ply)
        if let preview, let index = selectedIndex {
            try next.seekGame(to: index, continuation: preview.visibleMoves)
            guard next.position == preview.position else { throw LabError.invalid }
        } else if !branching && next.ply != ply {
            throw LabError.invalid
        }
        return next
    }

    private func show(_ next: AnalysisBoard) {
        cancel()
        error = nil
        line = nil
        reportMode = false
        tree = next
        ply = next.gameFork ?? next.ply
    }

    private func cancel() {
        work?.cancel()
        work = nil
        checking = false
    }

    private func go(_ target: Int) {
        cancel()
        line = nil
        error = nil
        ply = min(max(0, target), game.moves.count)
        // Imported scores can contain moves after an automatic draw. Keep
        // those available in replay without searching past the legal ending.
        if let last = tree?.mainLine.count {
            if ply > last { analyzing = false }
            try? tree?.seekGame(to: min(ply, last))
        }
    }

    private func evaluate() {
        guard let index = selectedIndex else { return }
        checking = true
        line = nil
        error = nil
        work = Task {
            do {
                try await library.checkMove(index, in: item, using: engine)
            } catch is CancellationError {
                // Navigation or changed analysis superseded this check.
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { checking = false }
        }
    }
}

// Measure the explanation locally. As commentary arrives it can resize the
// scroll area without rebuilding the board or the move list.
private struct MoveDetails<Content: View>: View {
    let index: Int
    @ViewBuilder let content: Content
    @State private var height: CGFloat?

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .layoutPriority(1)
        .id(index)
    }
}

private struct GameMoveCell: View, Equatable {
    let item: LibraryGame
    let index: Int
    let clock: String?
    let selected: Bool
    let showAnalysis: Bool
    let version: Int?
    let job: GameAnalysis?
    let go: (Int) -> Void

    // A step changes selection on just two cells. A new analysis publication
    // can change earlier badges even when the job generation stays the same.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.imported == rhs.item.imported &&
            lhs.index == rhs.index && lhs.clock == rhs.clock && lhs.selected == rhs.selected &&
            lhs.showAnalysis == rhs.showAnalysis && lhs.version == rhs.version
    }

    var body: some View {
        let game = item.game
        let quality = showAnalysis ? game.quality(at: index, analysis: job) : nil
        let review = job?.disputed(index) == false ? job?.reportMove(at: index) : nil
        let mover = game.positions[index].turn
        let score = review?.assessment.replayEvaluation(mover: mover)
        let san = game.san[index]
        let number = String(game.positions[index].fullmoveNumber)
        let chance = review == nil ? nil : game.missedChance(at: index, analysis: job)
        let descriptions: [String?] = ["Move " + number, mover.rawValue, san,
                                       chance?.rawValue ?? quality?.rawValue,
                                       score.map { "White evaluation " + $0 }, clock.map { "Clock " + $0 }]
        return Button { go(index + 1) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if let quality {
                        QualityMark(quality: quality, diameter: 15)
                    } else if let review {
                        Image(systemName: review.assessment.best == game.moves[index].uci ? "checkmark.circle" : "arrow.triangle.branch")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(san).font(.callout.weight(.semibold))
                        .foregroundStyle(quality?.badgeStyle.color ?? (selected ? Desk.segmentText : .primary))
                    Spacer(minLength: 0)
                    if let score { Text(score).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                if let clock { Text(clock).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.78)
            .padding(.horizontal, 4).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(DeskSelection(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(descriptions.compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Only mounted in normal completed-game review. Blind retries replace this view.
private struct EndgameLabel: View {
    let item: LibraryGame
    let ply: Int
    @State private var outcome: EndgameOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let outcome {
                Label("Syzygy · " + outcome.description(turn: item.game.positions[ply].turn, side: item.side),
                      systemImage: "checkmark.seal.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(Desk.muted)
                    .help("Offline tablebase result with best play from this position.")
            }
        }
        .task {
            while !Task.isCancelled {
                let checked = await EndgameTables.shared.probe(item.game, at: ply)
                guard !Task.isCancelled else { return }
                outcome = checked
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
