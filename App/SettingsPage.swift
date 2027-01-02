import SwiftUI

enum SettingsPane: Int, CaseIterable {
    case accounts, board, analysis, training, resources, storage

    var title: String {
        switch self {
        case .accounts: "Accounts"
        case .board: "Board"
        case .analysis: "Analysis"
        case .training: "Training"
        case .resources: "Resources"
        case .storage: "Storage"
        }
    }

    var icon: String {
        switch self {
        case .accounts: "person.crop.circle"
        case .board: "checkerboard.rectangle"
        case .analysis: "cpu"
        case .training: "target"
        case .resources: "arrow.down.circle"
        case .storage: "internaldrive"
        }
    }

    var subtitle: String {
        switch self {
        case .accounts: "Add your usernames to bring completed games into your library."
        case .board: "Choose how the board looks and how you move pieces."
        case .analysis: "Configure Stockfish analysis on this Mac and optional background analysis."
        case .training: "Customize puzzle preparation, difficulty and feedback."
        case .resources: "Check local engines and manage optional downloads."
        case .storage: "Back up your library, move to another Mac or free up disk space."
        }
    }
}

enum ChessnutPreference {
    static let key = "chessnutEnabled"

    // Keep the controls available on upgrades where the player previously
    // configured the board. An explicit choice always wins, including off.
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: key) != nil { return defaults.bool(forKey: key) }
        return ["trainingChessnut", "trainingPhysicalFocus", "chessnutReversed"].contains {
            defaults.object(forKey: $0) != nil
        }
    }
}

extension EnvironmentValues {
    @Entry var chessnutEnabled = false
    @Entry var showSettingsPage: @MainActor (SettingsPane?) -> Void = { _ in }
    @Entry var settingsFocus: SettingsTopic?
    @Entry var showSettingsTopic: (@MainActor (SettingsTopic) -> Void)?
}

private struct SettingsTarget: ViewModifier {
    let topic: SettingsTopic
    @Environment(\.settingsFocus) private var focus

    func body(content: Content) -> some View {
        content
            .background {
                if focus == topic {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Desk.accent.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Desk.accent.opacity(0.6)))
                        .padding(-8)
                        .allowsHitTesting(false)
                }
            }
            .id(topic)
    }
}

extension View {
    func settingsTarget(_ topic: SettingsTopic) -> some View {
        modifier(SettingsTarget(topic: topic))
    }
}

struct SettingsPage<Content: View>: View {
    @Binding var pane: SettingsPane
    let busy: Bool
    let back: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var query = ""
    @State private var selected: SettingsTopic?
    @State private var selectionID = 0
    @FocusState private var searching: Bool
    @State private var scroll = ScrollPosition(edge: .top)
    @Environment(\.settingsFocus) private var initialFocus

    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 232)
                .background(Desk.surface)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pane.title).font(.system(size: 24, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            Text(pane.subtitle).font(.body).foregroundStyle(Desk.muted)
                        }
                        VStack(alignment: .leading, spacing: 18, content: content)
                            .environment(\.settingsFocus, selected)
                            .environment(\.showSettingsTopic, { topic in choose(topic.pane, topic: topic) })
                    }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(.horizontal, 32).padding(.vertical, 36)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition($scroll)
                .background(Desk.base)
                .onChange(of: pane) { if selected == nil { scroll.scrollTo(edge: .top) } }
                .task(id: selectionID) {
                    guard let selected else { return }
                    // Let the destination tab and any expanded controls join the view tree.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    reader.scrollTo(selected, anchor: .center)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .navigationTitle("Settings")
        .onAppear {
            if let initialFocus, initialFocus.pane == pane { choose(pane, topic: initialFocus) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button("Back to app", systemImage: "arrow.left", action: back)
                .buttonStyle(.plain).font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 10).frame(height: 32)
            searchField
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if filtering {
                        let matches = SettingsTopic.matches(query)
                        heading("Search results")
                        if matches.isEmpty {
                            Text("No matching settings").foregroundStyle(Desk.muted).padding(10)
                        }
                        ForEach(matches) { topic in
                            row(topic.pane, topic: topic)
                        }
                    } else {
                        heading("Settings")
                        ForEach(SettingsPane.allCases, id: \.self) { item in
                            row(item)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 22)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(Desk.muted)
            .padding(.horizontal, 10).padding(.vertical, 7)
    }

    private func row(_ item: SettingsPane, topic: SettingsTopic? = nil) -> some View {
        let active = topic.map { selected == $0 } ?? (item == pane)
        return Button {
            choose(item, topic: topic)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon).frame(width: 19).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(topic?.title ?? item.title).font(.system(size: 14, weight: active ? .medium : .regular))
                    if topic != nil { Text(item.title).font(.caption).foregroundStyle(Desk.muted) }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10).background(active ? Desk.inset : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain).keyboardShortcut("f").help("Find a setting  ⌘F")
                .accessibilityLabel("Find a setting")
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain).focused($searching)
                .onSubmit {
                    if let first = SettingsTopic.matches(query).first { choose(first.pane, topic: first) }
                }
            // Keep one Escape handler mounted. Swapping shortcuts between buttons
            // can leave the window without a handler after clearing a search.
            Button {
                if query.isEmpty { back() } else { clearSearch() }
            } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .disabled(query.isEmpty && busy)
                .opacity(query.isEmpty ? 0 : 1)
                .allowsHitTesting(!query.isEmpty)
                .focusable(!query.isEmpty)
                .accessibilityLabel("Clear search")
                .accessibilityHidden(query.isEmpty)
        }
        .padding(.horizontal, 11).frame(height: 34)
        .overlay(Capsule().strokeBorder(searching ? Desk.accent : Desk.rule))
    }

    private func clearSearch() {
        query = ""
        selected = nil
        searching = false
    }

    private func choose(_ item: SettingsPane, topic: SettingsTopic?) {
        pane = item
        selected = topic
        selectionID += 1
        searching = false
        if topic == nil { scroll.scrollTo(edge: .top) }
    }
}
