import SwiftUI
import TrainerCore

struct UpdateSettings: View {
    @Environment(AppUpdates.self) private var updates

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Check for new versions once a day", isOn: Binding(
                    // Swift 6.3.3 crashes if the @MainActor method is passed directly as the setter.
                    get: { updates.automatic }, set: { updates.choose($0) }
                )).toggleStyle(.switch).disabled(!updates.isPublic)
                Spacer()
                if let current = updates.current { Text("Version \(current.label)").foregroundStyle(Desk.muted) }
                if let showUpdate = updates.showUpdate {
                    Button("Check for Updates…", action: showUpdate)
                }
            }
            Text(updates.isPublic ? "Checks GitHub for new versions. Nothing from your library is sent." :
                 "Private builds can only check for updates manually.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }
}

struct VersionLine: View {
    let version: AppVersion
    var showUpdate: (@MainActor () -> Void)?
    var skip: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            Text("Version \(version.label) is available").fontWeight(.medium)
            if let showUpdate {
                Button("Update…", action: showUpdate)
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Update Blunderstudy to version \(version.label)")
            }
            Link(destination: version.page) {
                Text("See what's new").underline().foregroundStyle(Desk.cyan)
            }
            if let skip {
                Button("Skip this version", action: skip).buttonStyle(.plain).foregroundStyle(Desk.muted)
            }
            Spacer(minLength: 0)
            if showUpdate == nil {
                Text("Quit, then replace the app. Your games are kept.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }
}

struct InstallOnQuitNotice: View {
    let updates: AppUpdates
    let library: Library

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Desk.cyan).accessibilityHidden(true)
            Text("The update is ready. It will install when you quit Blunderstudy.")
            Spacer(minLength: 0)
            if let showUpdate = updates.showUpdate {
                Button("Check for Updates…", action: showUpdate)
                    .disabled(library.busy != nil || library.pending != nil)
            }
            Button("Dismiss update notice", systemImage: "xmark") { updates.dismissInstallOnQuit() }
                .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Desk.surface)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct ManualUpdateResult: View {
    let updates: AppUpdates
    let online: OnlinePlay

    var body: some View {
        HStack(spacing: 16) {
            if updates.choice == nil {
                if updates.isPublic {
                    Text("Couldn’t check for updates. Choose whether to check daily first.")
                } else {
                    Text("Ask GitHub for the latest version number? Nothing from your library is sent.")
                    Button("Check once") { updates.choose(false) }
                }
            } else {
                switch updates.manualResult {
                case nil:
                    Text("Checking for updates…")
                case .newer(let version):
                    VersionLine(version: version)
                case .upToDate:
                    Text("Blunderstudy is up to date.")
                case .failed:
                    Text("Couldn't check for updates. Check your connection and try again.")
                }
            }
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark") { updates.manualRequest = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Desk.surface)
        .task(id: updates.choice != nil) {
            guard updates.choice != nil else { return }
            let result = await updates.check(manual: true, locked: online.locked)
            if !Task.isCancelled { updates.manualResult = result }
        }
    }
}

struct TodayUpdates: View {
    let updates: AppUpdates
    let hasGames: Bool

    var body: some View {
        Group {
            if updates.isPublic && updates.choice == nil && hasGames {
                HStack(spacing: 12) {
                    Text("Check for new versions once a day?")
                    Text("Asks GitHub. Nothing from your library is sent.").foregroundStyle(Desk.muted)
                    Spacer(minLength: 0)
                    Button("Yes") { updates.choose(true) }
                        .accessibilityLabel("Yes, check for new versions daily")
                    Button("No thanks") { updates.choose(false) }
                        .accessibilityLabel("No thanks, keep daily checks off")
                }
                .font(.callout)
            } else if let version = updates.notice {
                VersionLine(version: version, showUpdate: updates.showUpdate) { updates.skip(version) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Desk.surface)
        .overlay(alignment: .top) { Divider() }
    }
}
