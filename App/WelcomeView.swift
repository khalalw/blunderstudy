import SwiftUI
import TrainerCore

struct WelcomeView: View {
    let updates: AppUpdates
    let tryPuzzle: () -> Void
    @Environment(\.showSettingsPage) private var showSettings
    @State private var daily = true

    static func shouldShow(library: Library, updates: AppUpdates, locked: Bool) -> Bool {
        updates.isPublic && updates.choice == nil && !locked && library.ready && !library.temporary &&
            library.games.isEmpty && !library.practice.hasSavedSession && library.lab.current == nil
    }

    @State private var example = WelcomeExample.choice

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                ChessBoard(position: example.board, side: .white, highlight: example.move,
                           lessonMoves: example.arrows)
                    .aspectRatio(1, contentMode: .fit)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(example.description)
                VStack(spacing: 6) {
                    Text(example.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(example.description).foregroundStyle(Desk.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                Button(example.action) { example = example.next }
                    .buttonStyle(QuietButton())
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .help("Step through the example  →")
            }
            .padding(22)
            .frame(maxWidth: 650, maxHeight: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    if let icon = BlunderstudyApp.appIcon {
                        Image(nsImage: icon).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                    }
                    Text("Turn your games into practice").font(.displayTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text("Play a decision from your game again. See what your opponent could do and try a different move.")
                        .foregroundStyle(Desk.muted)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Button("Add my games") {
                        updates.choose(daily)
                        showSettings(.accounts)
                    }
                    .buttonStyle(DeskButton(primary: true, wide: true))
                    .keyboardShortcut(.defaultAction)
                    Text("Import a PGN file or sync completed games from Chess.com or Lichess. Press Return on Today to practice as Stockfish checks your moves.")
                        .font(.callout).foregroundStyle(Desk.muted)
                    Button("Try a puzzle first") {
                        updates.choose(daily)
                        tryPuzzle()
                    }
                    .buttonStyle(DeskButton(wide: true))
                    .keyboardShortcut("p", modifiers: [])
                    .help("Start offline practice  P")
                }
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
    }
}

/// An illustrated example, separate from graded turns and the player's history.
enum WelcomeExample: CaseIterable {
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

    var board: Position { move.map(before.playing) ?? Self.start }
    var arrows: [Move] {
        self == .choice ? ["cxd5", "exd5"].compactMap(Self.start.parse) : [move].compactMap { $0 }
    }

    var title: String {
        switch self {
        case .choice: "Example · Two ways to take a knight"
        case .mistake: "The mistake · cxd5"
        case .reply: "The reply · Rxc1#"
        case .prevention: "A safer capture · exd5"
        }
    }

    var description: String {
        switch self {
        case .choice: "White can take the knight on d5 with either pawn. One capture opens a path to the king."
        case .mistake: "Moving the c-pawn clears the way for Black’s rook on c8."
        case .reply: "The rook takes the knight on c1. White’s own pawns block the king’s escape. Checkmate."
        case .prevention: "Take with the e-pawn instead. The pawn on c4 still blocks the rook. Before capturing, check what you leave open."
        }
    }

    var action: String {
        switch self {
        case .choice: "See the mistake"
        case .mistake: "Show the reply"
        case .reply: "Try the other capture"
        case .prevention: "Replay example"
        }
    }

    var next: Self {
        switch self {
        case .choice: .mistake
        case .mistake: .reply
        case .reply: .prevention
        case .prevention: .choice
        }
    }
}
