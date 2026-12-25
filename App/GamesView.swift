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
                    Picker("Match by", selection: $fixed) {
                        Text("Username").tag(false)
                        Text("Same color in every game").tag(true)
                    }
                    .labelsHidden().deskSegments()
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
                Toggle("Queue my moves for Stockfish analysis", isOn: $analyze)
                if analyze {
                    Text("Runs while the app is open, including on battery. You can connect Stockfish later and pause in Games.")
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
    // The player's move shows its result. An opponent move shows the player's next decision.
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
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    let library: Library
    @Binding var sync: SyncRequests
    @State private var query = ""
    @State private var color: BoardPerspective?
    @State private var filter = "All games"
    @State private var selected: LibraryGame?
    @State private var deletion: LibraryGame?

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

    private func matching(showNames: Bool) -> [LibraryGame] {
        let terms = query.split(whereSeparator: \.isWhitespace)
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
                    List(matching) { item in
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
                                        let moments = showNames ? GameReport(item: item, analysis: job).turningPoints.count : 0
                                        if moments > 0 {
                                            Text(Desk.count(moments, "key moment") + job.queueStatus)
                                                .font(Desk.caption).foregroundStyle(Desk.muted)
                                        } else if !job.results.isEmpty || job.state != .idle {
                                            Text(job.progress(in: item)).font(.caption).foregroundStyle(Desk.muted)
                                        }
                                    }
                                }
                                .padding(.vertical, 9).padding(.horizontal, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Menu {
                                GameAnalysisActions(item: item, library: library)
                                Button("Delete game…", role: .destructive) { deletion = item }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(Desk.muted)
                                    .frame(width: 28, height: 28).contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .tint(Desk.muted)
                            .accessibilityLabel("Game options")
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden).background(Desk.surface)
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

struct GameReview: View {
    let item: LibraryGame
    let library: Library
    let back: () -> Void
    @State private var ply: Int
    @State private var inspecting = false
    private let backTitle: String
    private let fromEvidence: Bool

    init(item: LibraryGame, library: Library, startPly: Int = 0, backTitle: String? = nil, back: @escaping () -> Void) {
        self.item = item
        self.library = library
        self.back = back
        fromEvidence = startPly > 0 && backTitle != "Today"
        self.backTitle = backTitle ?? (fromEvidence ? "Evidence" : "Games")
        _ply = State(initialValue: startPly)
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
        (job?.results ?? [:]).compactMap { index, review in
            review.assessment.best != game.moves[index].uci ? index : nil
        }.sorted()
    }

    private var decisionIndex: Int? { item.reviewedDecision(at: ply) }

    @State private var exploring = false
    @State private var reportMode = false
    @State private var blind = [Int]()
    @State private var whyNot: WhyNotQuestion?
    @State private var detailHeight: CGFloat?

    var body: some View {
        if let index = blind.first, let decision = Decision(.game(item.id, index), library: library.gamesByID),
           let result = decision.savedReview(in: library.analyses) {
            BlindReportRetry(decision: decision, solution: result,
                             reveal: { library.revealedSolution(.game(item.id, index)) },
                             next: blind.count > 1 ? { blind.removeFirst() } : nil,
                             close: { blind.removeAll() })
                .id("\(item.id)-\(index)-\(result.best)")
                .onAppear { library.sawDecision(.game(item.id, index)) }
        } else {
            reviewWorkspace
                .whyNot($whyNot)
                .onChange(of: line) { _, value in
                    if value != nil, !reportMode, let index = decisionIndex {
                        library.revealedSolution(.game(item.id, index))
                    }
                }
                .onChange(of: decisionIndex, initial: true) { _, index in
                    if let index { library.sawDecision(.game(item.id, index)) }
                }
        }
    }

    private var boardScore: WhiteEvaluation? {
        guard ply > 0, library.showsOpeningNames, let job, !job.disputed(ply - 1) else { return nil }
        return job.reportMove(at: ply - 1)?.assessment.replayScore(mover: game.positions[ply - 1].turn)
    }

    private var reviewWorkspace: some View {
        FocusBoard(available: line == nil, clock: AnyView(ReplayClocks(game: game, ply: ply))) { focused in
            review(focused: focused)
        }
    }

    private func review(focused: Bool) -> some View {
        let start = exploring ? ply : (reportMode ? (ply > 0 ? ply - 1 : nil) : decisionIndex)
        let variation = start.flatMap { index in
            line.map { Replay(position: game.positions[index], line: $0, step: step) }
        }
        let index = variation == nil ? ply : start ?? ply
        let previous = variation?.previous ?? (index > 0 ? game.positions[index - 1] : nil)
        return VStack(alignment: .leading, spacing: 10) {
            reviewHeader
                .frame(height: focused ? 0 : nil)
                .opacity(focused ? 0 : 1)
                .allowsHitTesting(!focused)
                .accessibilityHidden(focused)
            HStack(spacing: focused ? 0 : 18) {
                if let variation {
                    LineBoard(replay: variation, side: item.side, step: $step)
                        .frame(maxWidth: .infinity)
                } else {
                    VStack {
                        ChessBoard(position: game.positions[ply], side: item.side,
                                   highlight: ply > 0 ? game.moves[ply - 1] : nil, replayPly: ply, sound: .replay,
                                   quality: game.quality(at: ply - 1, analysis: job), inspectPieces: true)
                            .evaluationBar(boardScore, side: item.side)
                        HStack(spacing: 18) {
                            Button("Start", systemImage: "backward.end.fill") { go(0) }.disabled(ply == 0)
                            Button("Back", systemImage: "chevron.left") { go(ply - 1) }
                                .keyboardShortcut(.leftArrow, modifiers: []).disabled(ply == 0)
                            Text("\(ply) / \(game.moves.count)").monospacedDigit().frame(minWidth: 74, minHeight: 30)
                            Button("Forward", systemImage: "chevron.right") { go(ply + 1) }
                                .keyboardShortcut(.rightArrow, modifiers: []).disabled(ply == game.moves.count)
                            Button("End", systemImage: "forward.end.fill") { go(game.moves.count) }
                                .disabled(ply == game.moves.count)
                            if !focused { SparringLink(item: item, ply: ply) }
                        }.labelStyle(.iconOnly).buttonStyle(.plain)
                    }.frame(maxWidth: .infinity)
                }
                inspector.collapseInspector(focused)
            }
            .threatReview(variation?.position ?? game.positions[ply], previous: previous,
                          access: focused ? .hidden : .review)
        }
        .padding(14).background(Desk.base)
        .analysisHost("Back to game", gameReview: true)
        .workspaceDestination(isPresented: $inspecting) {
            if let index = decisionIndex { AnyView(MaterialDetail(library: library, item: item, ply: index)) }
        }
        .onDisappear { cancel() }
        .onChange(of: engine.url) { _, _ in go(ply) }
    }

    private var reviewHeader: some View {
        let report = GameReport(item: item, analysis: job)
        let ready = report.measured > 0
        let reviewing = reportMode || exploring
        return VStack(spacing: 10) {
            HStack {
                WorkspaceBackButton(backTitle) { back() }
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
                if line == nil {
                    Divider().frame(height: 18)
                    StudyLink(library: library, item: item, ply: ply).labelStyle(.iconOnly)
                        .help("Open this position in Studies")
                    ReferenceLink(side: item.side, gameID: item.id) {
                        try AnalysisBoard(game: game, ply: ply)
                    }.labelStyle(.iconOnly).help("Find this position in reference games")
                }
                Divider().frame(height: 18)
                GameAnalysisActions(primary: !ready && !reviewing, item: item, library: library)
                Button(exploring ? "Moves" : "Explore", systemImage: exploring ? "list.bullet" : "cpu") {
                    go(ply)
                    reportMode = false
                    exploring.toggle()
                }.buttonStyle(DeskButton())
                let title = report.turningPoints.isEmpty ? "Game report" : "Key moments"
                Button(reportMode ? "Move list" : title, systemImage: reportMode ? "list.bullet" : "chart.xyaxis.line") {
                    go(ply)
                    exploring = false
                    reportMode.toggle()
                }.buttonStyle(DeskButton(primary: ready && !reviewing))
                .help("Open the game report to review turning points, time use and decisions")
                .accessibilityLabel(reportMode ? "Move list" : "Game report")
            }
            // A fresh game should not pay for a second row of empty controls.
            let choices = alternatives
            if job?.state == .queued || job?.state == .paused || !choices.isEmpty {
                HStack(spacing: 12) {
                    if let job, job.state != .idle {
                        Text(job.progress(in: item)).font(.callout).foregroundStyle(Desk.muted)
                        ProgressView(value: Double(item.playerPlies.count - job.pending(in: item).count),
                                     total: Double(max(1, item.playerPlies.count)))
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

    @ViewBuilder private var inspector: some View {
        if exploring {
            ExplorationPanel(item: item, library: library, ply: ply, line: $line, step: $step)
                .id(ply).deskPanel(16).frame(width: 312)
        } else if reportMode {
            GameReportView(library: library, item: item, ply: ply, go: go, line: $line, step: $step,
                           blind: $blind, whyNot: $whyNot)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !library.showsOpeningNames {
                    HiddenOpening(library: library)
                } else if let name = game.openingName {
                    Text(name).font(.headline).lineLimit(3)
                }
                if let finish = item.sparringFinish { Text(finish) }
                Text(item.date).foregroundStyle(.secondary)
                if line == nil, game.positions[ply].smallEnding {
                    EndgameLabel(item: item, ply: ply).id(ply)
                }
                Divider()
                moveList.frame(minHeight: 84)
                if line != nil { Button("Back to game") { line = nil } }
                if let index = decisionIndex {
                    moveDetails(at: index)
                } else {
                    ThreatControls()
                }
            }
            .deskPanel(14).frame(width: 312)
        }
    }

    // Keep at least two clocked moves visible. Short reviews give their unused space
    // back to the list, and a longer explanation scrolls independently of the board.
    private func moveDetails(at index: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ReviewMenu(library: library, exercise: .game(item.id, index))
                if line == nil, ply == index, game.positions[ply].labEnding {
                    LabSaveButton(library: library, item: item, ply: ply).id(ply)
                }
                if !checking, let review = job?.results[index] {
                    savedReview(review, at: index)
                } else {
                    if checking {
                        Button("Cancel analysis") { cancel() }
                    } else if engine.url != nil {
                        Button("Check \(game.san[index])", action: evaluate)
                    } else {
                        AnalysisSettingsLink { Text("Set up Stockfish to check moves") }
                    }
                    ThreatControls()
                }
                if let error { Text(error).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { detailHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: detailHeight)
        .layoutPriority(1)
        .id(index)
    }

    private func savedReview(_ review: ReviewedMove, at index: Int) -> some View {
        let result = review.assessment
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let quality = game.quality(at: index, analysis: job) {
                    QualityMark(quality: quality).accessibilityHidden(true)
                    Text(quality.rawValue).font(.headline)
                } else if job?.disputed(index) != true {
                    Text(result.verdict).font(.headline)
                }
                Spacer()
                if engine.url != nil {
                    Button("Recheck", systemImage: "arrow.clockwise", action: evaluate)
                        .labelStyle(.iconOnly).help("Recheck with the current engine")
                }
            }
            HStack(spacing: 6) {
                Text("\(index == ply ? "Next · " : "")\(game.san[index]) ·").fixedSize()
                Text(review.engine).lineLimit(1).help(review.engine)
                Spacer(minLength: 0)
                Text(review.checked, format: .dateTime.month().day().year()).fixedSize()
            }
            .font(.caption).foregroundStyle(.secondary)
            if library.showsOpeningNames, let job, let feedback = game.reviewNote(at: index, analysis: job, inReport: false) {
                if let text = feedback.text {
                    ExplanationText(text, at: game.positions[index], lines: [result.bestLine, result.playedLine],
                                    fallback: result.reviewScore(mine: game.positions[index].turn == item.side))
                        .font(.callout)
                }
                if feedback.includeNotes, let decision = Decision(.game(item.id, index), library: [item]),
                   let note = result.tacticalNotes(for: decision).first {
                    ExplanationText(note, at: game.positions[index], lines: [result.bestLine])
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            ThreatControls()
            if !fromEvidence, let review = result.material, !review.targets.isEmpty {
                Button("Review attacked piece") { inspecting = true }
            }
            HStack {
                Button("Played line") { line = result.playedLine; step = 1 }
                if result.best != game.moves[index].uci {
                    Button("Alternative") { line = result.mateOpportunity ?? result.bestLine; step = 1 }
                } else if let other = result.comparison?.otherLine, !other.isEmpty {
                    Button("Next best") { line = other; step = 1 }
                }
            }.buttonStyle(DeskButton(wide: true, inset: 6))
            if line?.first == result.best, job?.disputed(index) == false,
               let decision = Decision(.game(item.id, index), library: [item]) {
                ReportWhyNotButton(decision: decision, solution: result) { whyNot = $0 }
            }
        }
        .onChange(of: "\(item.id)-\(index)-\(review.checked.timeIntervalSinceReferenceDate)", initial: true) {
            library.revealedSolution(.game(item.id, index))
        }
    }

    private var moveList: some View {
        let clocks = game.replayClocks
        let offset = game.positions[0].turn == .black ? 1 : 0
        let rows = game.moves.isEmpty ? 0 : (game.moves.count + offset + 1) / 2
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if game.moves.isEmpty && item.isSparring {
                        Text("Time ran out before the first move.")
                            .foregroundStyle(Desk.muted).padding(.vertical, 12)
                    }
                    ForEach(0..<rows, id: \.self) { row in
                        let white = row * 2 - offset
                        HStack(spacing: 4) {
                            Text(String(game.positions[max(0, white)].fullmoveNumber) + ".")
                                .font(.caption.monospacedDigit()).foregroundStyle(Desk.muted)
                                .lineLimit(1).minimumScaleFactor(0.75).frame(width: 30, alignment: .trailing)
                                .accessibilityHidden(true)
                            ForEach([white, white + 1], id: \.self) { index in
                                if game.moves.indices.contains(index) {
                                    moveCell(index, clock: clocks[index])
                                } else {
                                    Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                                }
                            }
                        }.id(row)
                    }
                }
            }
            .onChange(of: ply, initial: true) { _, value in
                proxy.scrollTo((max(0, value - 1) + offset) / 2)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { oldHeight, height in
                if height < oldHeight { proxy.scrollTo((max(0, ply - 1) + offset) / 2) }
            }
        }
    }

    private func moveCell(_ index: Int, clock: String?) -> some View {
        let quality = game.quality(at: index, analysis: job)
        let review = job?.disputed(index) == false ? job?.reportMove(at: index) : nil
        let mover = game.positions[index].turn
        let score = review?.assessment.replayEvaluation(mover: mover)
        let selected = ply == index + 1
        let san = game.san[index]
        let number = String(game.positions[index].fullmoveNumber)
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
                        .foregroundStyle(quality?.badgeStyle.color ?? .primary)
                    Spacer(minLength: 0)
                    if let score { Text(score).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                if let clock { Text(clock).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.78)
            .padding(.horizontal, 4).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Desk.rule : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(["Move " + number, mover.rawValue, san, quality?.rawValue,
                             score.map { "White evaluation " + $0 }, clock.map { "Clock " + $0 }]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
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
    }

    private func evaluate() {
        guard let index = decisionIndex else { return }
        checking = true
        line = nil
        error = nil
        work = Task {
            do {
                try await library.checkMove(index, in: item, using: engine)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { checking = false }
        }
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
