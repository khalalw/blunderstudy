import SwiftUI

extension KeyEquivalent {
    var commandLabel: String { "⌘\(String(character).uppercased())" }
}

/// Only fixed menu and pane labels are searchable. Never index the current
/// window, board, game, practice prompt or recent actions.
enum AppCommand: Hashable {
    case navigate(Page), importGames, settings(SettingsPane?)

    static let all: [AppCommand] = Page.allCases.map(AppCommand.navigate)
        + [.importGames, .settings(nil)] + SettingsPane.allCases.map { .settings($0) }

    var title: String {
        switch self {
        case .navigate(let page): page.rawValue
        case .importGames: "Import games…"
        case .settings(let pane): pane.map { "Settings · \($0.title)" } ?? "Settings…"
        }
    }

    var icon: String {
        switch self {
        case .navigate(let page): page.icon
        case .importGames: "square.and.arrow.down"
        case .settings(let pane): pane?.icon ?? "gearshape"
        }
    }

    var key: KeyEquivalent? {
        switch self {
        case .navigate(let page): page.shortcut
        case .importGames: "o"
        case .settings(let pane): pane == nil ? "," : nil
        }
    }

    static func matches(_ query: String) -> [AppCommand] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return all.filter { command in
            let label = command == .navigate(.train) ? "Choose practice Train" : command.title
            return words.allSatisfy(label.localizedStandardContains)
        }
    }
}

struct CommandAccess {
    let locked: Bool
    let fetching: Bool
    let inSettings: Bool
    let atRoot: Bool
    let canImport: Bool

    var canOpenPalette: Bool { !inSettings && allows(.settings(nil)) }

    func allows(_ command: AppCommand) -> Bool {
        guard !locked && !fetching else { return false }
        switch command {
        case .settings: return true
        case .navigate: return !inSettings && atRoot
        case .importGames: return !inSettings && atRoot && canImport
        }
    }
}

struct CommandPalette: View {
    let access: CommandAccess
    let finish: (AppCommand?) -> Void
    @State private var query = ""
    @State private var cursor: AppCommand?
    @FocusState private var searching: Bool

    private var matches: [AppCommand] { AppCommand.matches(query) }
    private var enabled: [AppCommand] { matches.filter(access.allows) }

    // A native shortcut can outlive one rendering of the button. Resolve the
    // selection at invocation using the live query and cursor.
    private var selection: AppCommand? {
        let choices = enabled
        return choices.first { $0 == cursor } ?? choices.first
    }

    var body: some View {
        let selected = selection
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Desk.muted).accessibilityHidden(true)
                TextField("Find a command", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onChange(of: query) { cursor = nil }
                    .onSubmit { if let selection { finish(selection) } }
                    .accessibilityHint("Use the arrow keys to select a command and Return to open it.")
            }
            .font(.system(size: 17)).padding(16)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(matches, id: \.self) { command in
                            row(command, selected: selected == command)
                        }
                    }.padding(8)
                }
                .overlay {
                    if matches.isEmpty {
                        Text("No matching commands").foregroundStyle(Desk.muted)
                    }
                }
                .onChange(of: selected, initial: true) {
                    if let selection { reader.scrollTo(selection) }
                }
            }
            .frame(height: 302)
            Divider()
            HStack {
                Button("Previous command", systemImage: "arrow.up") { move(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled(enabled.count < 2).labelStyle(.iconOnly)
                Button("Next command", systemImage: "arrow.down") { move(1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(enabled.count < 2).labelStyle(.iconOnly)
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Open") { if let selection { finish(selection) } }
                    .keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
            .padding(12).background(Desk.inset)
        }
        .frame(width: 480)
        .background(Desk.surface)
        .onAppear { searching = true }
    }

    private func row(_ command: AppCommand, selected: Bool) -> some View {
        Button { finish(command) } label: {
            HStack(spacing: 10) {
                Image(systemName: command.icon).frame(width: 20)
                Text(command.title)
                Spacer()
                if let key = command.key {
                    Text(key.commandLabel).monospacedDigit()
                }
            }
            .foregroundStyle(selected ? Color.white : .primary)
            .padding(.horizontal, 10).frame(height: 34)
            .background(selected ? Desk.segmentFill : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!access.allows(command))
        .accessibilityLabel(command.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ step: Int) {
        let enabled = self.enabled
        guard !enabled.isEmpty else { return }
        let index = cursor.flatMap { enabled.firstIndex(of: $0) } ?? 0
        cursor = enabled[(index + step + enabled.count) % enabled.count]
        searching = true
    }
}
