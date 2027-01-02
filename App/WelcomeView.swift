import SwiftUI
import TrainerCore

struct WelcomeView: View {
    let updates: AppUpdates
    let imports: GameImports
    @Binding var addingGames: Bool
    @Binding var daily: Bool
    let tryPuzzle: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("replaySpeed") private var replaySpeed = ReplaySpeed.normal
    @State private var example = WelcomeExample.choice
    @State private var redirect = false
    @State private var provider: SyncProvider?

    static func shouldShow(library: Library, updates: AppUpdates, locked: Bool) -> Bool {
        updates.isPublic && updates.choice == nil && !locked && library.ready && !library.temporary &&
            library.games.isEmpty && !library.practice.hasSavedSession && library.lab.current == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            lesson
                .padding(22)
                .frame(maxWidth: 650, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                if addingGames {
                    sources
                } else {
                    introduction
                }
                Button("Try a puzzle first") {
                    updates.choose(daily)
                    tryPuzzle()
                }
                .buttonStyle(DeskButton(wide: true))
                .keyboardShortcut("p", modifiers: [])
                .help("Start offline practice  P")
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    Toggle("Check for new versions once a day", isOn: $daily)
                        .toggleStyle(.checkbox).keyboardShortcut("u")
                        .help("Toggle daily checks  ⌘U")
                    Text("Asks GitHub for the latest version number. Nothing from your library is sent.")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(28)
            .frame(width: 360)
            .frame(maxHeight: .infinity)
            .background(Desk.surface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .sheet(item: $provider) { site in
            VStack(alignment: .leading, spacing: 16) {
                Text("Sync with \(site.rawValue)").font(.title2.bold())
                Text("Blunderstudy sends your username to \(site.rawValue). Rated rapid and blitz games can enter automatic practice. Sync doesn’t send your analysis to \(site.rawValue).")
                SyncSetup(library: library, site: site, saved: nil, cancel: { provider = nil },
                          onConnect: { updates.choose(daily) })
            }
            .padding(26).frame(width: 480)
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let icon = BlunderstudyApp.appIcon {
                Image(nsImage: icon).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
            }
            Text("Turn yesterday’s mistakes into tomorrow’s training.")
                .font(.displayTitle).accessibilityAddTraits(.isHeader)
            Text("Replay decisions from your own games. See what your opponent could do and try a different move.")
                .foregroundStyle(Desk.muted)
            Button("Add my games") { addingGames = true }
                .buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
            Text("Import a PGN or sync completed games from Chess.com or Lichess.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("Back", systemImage: "chevron.left") { addingGames = false }
                .buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            Text("Add my games").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text("Review completed games before saving them on this Mac.").foregroundStyle(Desk.muted)
            HStack {
                Button("Import PGN…") { imports.chooseFile(in: library, fromWelcome: true) }
                    .buttonStyle(DeskButton(primary: true, wide: true))
                    .keyboardShortcut(.defaultAction)
                Button("Paste PGN") {
                    imports.paste(NSPasteboard.general.string(forType: .string) ?? "", in: library, fromWelcome: true)
                }
                .buttonStyle(DeskButton(wide: true))
            }
            Text("Or sync public games with your username.").foregroundStyle(Desk.muted)
            HStack {
                ForEach(SyncProvider.allCases) { site in
                    Button(site.rawValue) { provider = site }
                        .buttonStyle(DeskButton(wide: true))
                }
            }
        }
    }

    private var board: some View {
        let input: ((Move) -> Void)? = example == .choice ? { play($0) } : nil
        let blocker = example == .prevention ? WelcomeExample.mistake.move?.from : nil
        return ChessBoard(position: example.board, side: .white, highlight: example.move,
                          replayPly: example.ply, hintSquare: blocker, lessonMoves: example.arrows,
                          play: input)
            .onIllegalMove(redirectMove)
            .aspectRatio(1, contentMode: .fit)
    }

    private var lesson: some View {
        VStack(spacing: 10) {
            board
            VStack(spacing: 6) {
                Text(example.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(redirect ? WelcomeExample.prompt : example.description)
                    .foregroundStyle(Desk.muted)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 20) {
                if example != .choice {
                    Button("Try again") { example = .choice }
                }
                Button(example.action) { example = example.next }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .help("Step through the example  →")
            }
            .buttonStyle(QuietButton())
        }
        .task(id: enabled ? example : nil) { await showReply() }
        .onChange(of: example) { _, step in
            redirect = false
            if step == .reply || step == .prevention {
                AccessibilityNotification.Announcement(step.description).post()
            }
        }
    }

    private func showReply() async {
        guard enabled, example == .mistake else { return }
        if !reduceMotion && replaySpeed != .off {
            try? await Task.sleep(for: .seconds(replaySpeed.duration + 0.35))
        }
        guard !Task.isCancelled, example == .mistake else { return }
        example = .reply
    }

    private func play(_ move: Move) {
        guard example == .choice else { return }
        if move == WelcomeExample.mistake.move { example = .mistake }
        else if move == WelcomeExample.prevention.move { example = .prevention }
        else { redirectMove() }
    }

    private func redirectMove() {
        redirect = true
        AccessibilityNotification.Announcement(WelcomeExample.prompt).post()
    }
}

/// An illustrated example, separate from graded turns and the player's history.
enum WelcomeExample: CaseIterable, Equatable {
    case choice, mistake, reply, prevention

    private static let start = try! Position(fen: "2r3k1/5ppp/p7/3n4/2P1P3/1P6/5PPP/2N3K1 w - - 0 1")
    private var before: Position { self == .reply ? Self.mistake.board : Self.start }

    var move: Move? {
        switch self {
        case .choice: nil
        case .mistake: before.parse("cxd5")
        case .reply: before.parse("Rxc1#")
        case .prevention: before.parse("exd5")
        }
    }

    var ply: Int { self == .choice ? 0 : self == .reply ? 2 : 1 }
    var board: Position { move.map(before.playing) ?? Self.start }
    var arrows: [Move] {
        self == .choice ? ["cxd5", "exd5"].compactMap(Self.start.parse) : [move].compactMap { $0 }
    }

    var title: String {
        switch self {
        case .choice: "Which pawn would you use to take the knight?"
        case .mistake: "cxd5 opens the c-file"
        case .reply: "1. cxd5 Rxc1# · Checkmate"
        case .prevention: "1. exd5 · The rook is blocked"
        }
    }

    static let prompt = "Take the knight on d5 with the pawn on c4 or e4."

    var description: String {
        switch self {
        case .choice: "You’re White. Click or drag either pawn to d5."
        case .mistake: "Moving the c-pawn clears the way for Black’s rook on c8."
        case .reply: "Moving the c-pawn lets the rook take your knight on c1. Your own pawns block the king’s escape. Checkmate."
        case .prevention: "The pawn on c4 still blocks the rook. Before capturing, check what you leave open."
        }
    }

    var action: String {
        switch self {
        case .choice: "Show me"
        case .mistake: "Show the reply"
        case .reply, .prevention: "See the other line"
        }
    }

    var next: Self {
        switch self {
        case .choice: .mistake
        case .mistake: .reply
        case .reply: .prevention
        case .prevention: .mistake
        }
    }
}
