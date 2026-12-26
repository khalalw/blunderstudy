import SwiftUI
import TrainerCore

struct WelcomeView: View {
    let updates: AppUpdates
    let tryPuzzle: () -> Void
    @Environment(\.showSettingsPage) private var showSettings
    @State private var daily = true

    static func shouldShow(library: Library, updates: AppUpdates, locked: Bool) -> Bool {
        updates.isPublic && updates.choice == nil && !locked && library.ready && !library.temporary &&
            library.games.isEmpty && library.practice.daily == nil && library.practice.active == nil && library.lab.current == nil
    }

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                if let icon = BlunderstudyApp.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 104, height: 104).accessibilityHidden(true)
                }
                Text("Welcome to Blunderstudy").font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Practice the positions you get wrong in your own games.")
                    .font(.system(size: 16)).foregroundStyle(Desk.muted)
            }
            VStack(spacing: 10) {
                Button("Add my games") {
                    updates.choose(daily)
                    showSettings(.accounts)
                }
                .buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
                Text("Use your Chess.com or Lichess username, or a PGN file. No password needed.")
                    .foregroundStyle(Desk.muted).lineSpacing(2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try a puzzle first") {
                    updates.choose(daily)
                    tryPuzzle()
                }
                .buttonStyle(DeskButton(wide: true))
                .keyboardShortcut("p", modifiers: [])
                .help("Start Today practice  P")
                .padding(.top, 8)
            }
            .frame(width: 350)
            VStack(spacing: 8) {
                Toggle("Check for new versions once a day", isOn: $daily)
                    .toggleStyle(.checkbox).keyboardShortcut("u")
                    .help("Toggle daily checks  ⌘U")
                Text("Asks GitHub for the latest version number. Nothing from your library is sent.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
    }
}
