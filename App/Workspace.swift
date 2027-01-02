import SwiftUI
import TrainerCore

// Desktop surfaces share a quiet, high-contrast palette. Board colors remain
// independent, including in an imported position and on the settings preview.
enum Desk {
    static func count(_ number: Int, _ singular: String, plural: String? = nil) -> String {
        let unit = number == 1 ? singular : (plural ?? singular + "s")
        return "\(number) \(unit)"
    }

    static func color(_ day: UInt32, _ night: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let n = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                           blue: CGFloat(n & 255) / 255, alpha: 1)
        })
    }

    static let base = color(0xF1F1F8, 0x21222D)
    static let surface = color(0xFFFFFF, 0x282A36)
    static let inset = color(0xF5F4FB, 0x363849)
    static let rule = color(0xDBD9E9, 0x474A5F)
    static let muted = color(0x5C5C73, 0xB9BDD5)

    // Reserve solid lavender for the current page and the primary action.
    static let accent = color(0x424452, 0xD9DBE4)
    static let actionFill = color(0x474958, 0xD0D2DD)
    static let primaryFill = color(0x7042AF, 0xBD93F9)
    static let segmentFill = color(0x545665, 0x626574)
    static let segmentActive = color(0xE7DDFC, 0x3E3752)
    static let segmentEdge = color(0x8E70BB, 0xA48ACD)
    static let segmentText = color(0x61369F, 0xEADFFF)
    static let actionLabel = color(0xFFFFFF, 0x1B1B27)
    static let cyan = color(0x006577, 0x8BE9FD)
    static let rose = color(0x9D2F65, 0xFF95C6)
    static let mint = color(0x16634D, 0x76E4B3)
    static let warning = rose

    // The navigation rail stays dark in both appearances.
    static let coal = Color(red: 0.106, green: 0.106, blue: 0.153)
    static let lavender = Color(red: 0.741, green: 0.576, blue: 0.976)
    static let caption = Font.system(size: 11, weight: .semibold)
}

/// Center the visible stack in the space left by the navigation and filters.
struct EmptyPane<Actions: View>: View {
    let title: String
    let systemImage: String
    let description: Text?
    let actions: Actions

    init(_ title: String, systemImage: String, description: Text? = nil,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Desk.accent)
                    .frame(width: 50, height: 50)
                    .background(Desk.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text(title).font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
                    description?.font(.system(size: 14)).foregroundStyle(Desk.muted).lineSpacing(2)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            }
            actions.buttonStyle(DeskButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One keyboard stop and one accessible group for each row of choices.
struct SegmentedChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(String, Value)]
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled

    var labeled: some View {
        HStack {
            Text(title).accessibilityHidden(true)
            self
        }
    }

    var body: some View {
        let track = RoundedRectangle(cornerRadius: 7)
        HStack(spacing: 0) {
            ForEach(options, id: \.1) { label, value in
                Button { selection = value } label: {
                    Text(label).lineLimit(1).minimumScaleFactor(0.85)
                }
                .buttonStyle(SegmentButton(selected: selection == value))
                .focusable(false)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Desk.base, in: track)
        .contentShape(.focusEffect, track)
        .opacity(enabled ? 1 : 0.5)
        .focusable(enabled)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard enabled, let index = options.firstIndex(where: { $0.1 == selection }) else { return .ignored }
            let forward = (press.key == .rightArrow) == (direction == .leftToRight)
            let next = index + (forward ? 1 : -1)
            if options.indices.contains(next) { selection = options[next].1 }
            return .handled
        }
        // Expose the buttons themselves so each accessible frame matches its visible target.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isTabBar)
    }
}

struct SegmentButton: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Desk.segmentText : Desk.muted)
            .padding(.horizontal, 4)
            .frame(minWidth: 36, maxWidth: .infinity, minHeight: 24)
            .modifier(DeskSelection(selected: selected))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct DeskSelection: ViewModifier {
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        content
            .background(selected ? Desk.segmentActive : .clear, in: shape)
            .overlay {
                if selected {
                    shape.strokeBorder(Desk.segmentEdge, lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .contentShape(Rectangle())
    }
}

extension View {
    func deskPanel(_ padding: CGFloat = 18) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Desk.rule) }
    }
}

/// Secondary text actions stay distinct from the primary action on any desk surface.
struct QuietButton: ButtonStyle {
    var minHeight: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        // A style can be applied to a whole row. Keep hover local to each button.
        Content(configuration: configuration, minHeight: minHeight)
    }

    enum Tone: Double, CaseIterable {
        case disabled = 0.02, idle = 0.08, hover = 0.14, pressed = 0.21

        var text: Color { self == .disabled ? Desk.muted : Desk.accent }
        var fill: Color { Desk.accent.opacity(rawValue) }
        var border: Color {
            switch self {
            case .disabled: Desk.rule
            case .idle: Desk.accent.opacity(0.18)
            case .hover, .pressed: Desk.accent.opacity(0.45)
            }
        }
    }

    private struct Content: View {
        let configuration: Configuration
        let minHeight: CGFloat
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        private var tone: Tone {
            if !enabled { return .disabled }
            if configuration.isPressed { return .pressed }
            return hovered ? .hover : .idle
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            let ring = focused && enabled
            configuration.label
                .foregroundStyle(tone.text)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(minHeight: minHeight)
                .background(tone.fill, in: shape)
                .overlay { shape.strokeBorder(ring ? Desk.accent : tone.border, lineWidth: ring ? 2 : 1) }
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

struct DeskButton: ButtonStyle {
    var primary = false
    var wide = false
    var inset: CGFloat = 12
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? Desk.actionLabel : Color.primary)
            .padding(.horizontal, inset).frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 40 : 32)
            .background(primary ? Desk.primaryFill : Desk.inset, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(primary ? .clear : Desk.rule) }
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.68 : 1)
    }
}

/// Leave one workspace level. Move history, undo and session actions keep
/// their own controls. A nested editor can reserve Escape for cancellation.
struct WorkspaceBackButton: View {
    let title: String
    let wide: Bool
    let escape: Bool
    let action: @MainActor () -> Void

    init(_ title: String = "Back", wide: Bool = false, escape: Bool = true,
         action: @escaping @MainActor () -> Void) {
        self.title = title
        self.wide = wide
        self.escape = escape
        self.action = action
    }

    var body: some View {
        let description = title.hasPrefix("Back") ? title : "Back to \(title)"
        Button(title, systemImage: "chevron.backward", action: action)
            .labelStyle(.titleAndIcon)
            .buttonStyle(DeskButton(wide: wide))
            .keyboardShortcut(escape ? .cancelAction : nil)
            .accessibilityLabel(description)
            .help(escape ? "\(description)  ⎋" : description)
    }
}

extension ToolbarContent {
    // The compact title bar already separates board controls from the playing area.
    @ToolbarContentBuilder func boardToolbarStyle() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

extension View {
    // Present on the board host so Chessnut and keyboard input pause with the screen controls.
    func confirmSessionEnd(isPresented: Binding<Bool>, endgame: Bool = false, pendingCheck: Bool = false,
                           message: String = "Your answers are saved. The current position will close.",
                           finish: @escaping () -> Void) -> some View {
        disabled(isPresented.wrappedValue)
            .alert("End this session?", isPresented: isPresented) {
                Button("Cancel", role: .cancel) {}
                Button(endgame ? "End endgame" : "End session", action: finish)
            } message: {
                Text(pendingCheck ? message + " This stops the current check. Pause to continue checking later." : message)
            }
    }
}

struct FinishSessionButton: View {
    var complete = false
    var endgame = false
    let finish: () -> Void

    var body: some View {
        Button(action: finish) {
            Text(complete ? "Done" : endgame ? "End endgame" : "End session")
                .padding(.horizontal, 6).frame(minHeight: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
    }
}

struct TrainingToolbar: ToolbarContent {
    let canFinish: Bool
    var paused = false
    var complete = false
    let finish: () -> Void
    let togglePause: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill", action: togglePause)
                .labelStyle(.titleAndIcon)
                .keyboardShortcut("p", modifiers: .command)
                .help(paused ? "Resume  ⌘P" : "Pause  ⌘P")
            if canFinish {
                FinishSessionButton(complete: complete, finish: finish)
            }
        }
        .boardToolbarStyle()
    }
}

struct DeskTabs<Selection: Hashable>: View {
    let title: String
    let options: [Selection]
    @Binding var selection: Selection
    let label: (Selection) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let chosen = selection == option
                Button { selection = option } label: {
                    Text(label(option)).font(.system(size: 13, weight: chosen ? .semibold : .medium))
                        .foregroundStyle(chosen ? Color.primary : .secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 10).frame(height: 43)
                        .overlay(alignment: .bottom) {
                            if chosen { Rectangle().fill(Desk.accent).frame(height: 3) }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

extension DeskTabs where Selection == Int {
    init(title: String, options: [String], selection: Binding<Int>) {
        self.init(title: title, options: Array(options.indices), selection: selection) { options[$0] }
    }
}

struct WorkspaceRail: View {
    @Environment(\.showSettingsPage) private var showSettings
    @Environment(\.reviewBadge) private var badge
    @Binding var page: Page?
    let paused: Bool
    var labPaused = false

    var body: some View {
        VStack(spacing: 3) {
            if let logo = PieceSet.sahne.image("R") {
                Image(nsImage: logo).renderingMode(.template).resizable().foregroundStyle(.white.opacity(0.8))
                    .frame(width: 41, height: 41).padding(.vertical, 12).accessibilityHidden(true)
            }
            ForEach(Page.rail, id: \.self) { item in
                let selected = item == page?.destination
                let reviews = item == .today && badge.count > 0
                let pauseLabel = item == .today && paused ? "Practice paused" :
                    item == .play && labPaused ? "Endgame paused" : nil
                let name = [item.rawValue, pauseLabel, reviews ? badge.description : nil]
                    .compactMap { $0 }.joined(separator: ", ")
                Button { page = item } label: {
                    symbol(item.rawValue, item.icon, selected: selected, shortcut: item.shortcut)
                        .overlay {
                            if pauseLabel != nil {
                                Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .offset(x: -23, y: -14)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                            if reviews, let label = badge.label {
                                Text(label)
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Desk.coal)
                                    .padding(.horizontal, 3)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .background(.white.opacity(0.8), in: Capsule())
                                    .offset(x: 23, y: -14)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("\(name)  \(item.shortcut.commandLabel)")
            }
            Spacer(minLength: 6)
            Button { showSettings(nil) } label: { symbol("Settings", "gearshape") }.help("Settings  ⌘,")
        }
        .buttonStyle(.plain).padding(.bottom, 8)
        .frame(width: 80).background(Desk.coal)
    }

    private func symbol(_ text: String, _ icon: String, selected: Bool = false, shortcut: KeyEquivalent? = nil) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 21)
            VStack(spacing: 2) {
                Text(text).font(.system(size: 11, weight: .medium))
                if let shortcut {
                    Text(shortcut.commandLabel)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .opacity(0.85).accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(selected ? Desk.lavender : Color.white.opacity(0.76))
        .frame(width: 80, height: shortcut == nil ? 57 : 66)
        .background(selected ? Desk.lavender.opacity(0.085) : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Desk.lavender).frame(width: 3) }
        }.contentShape(Rectangle())
    }
}

struct WorkspaceStatus: View {
    let library: Library
    @Environment(LocalEngine.self) private var engine
    @Environment(EngineConnection.self) private var connection: EngineConnection?
    @Environment(\.queueSummary) private var summary
    @Environment(\.analysisHold) private var hold

    var body: some View {
        HStack(spacing: 14) {
            AnalysisSettingsLink(topic: engine.url == nil ? .installStockfish : .stockfish) {
                HStack(spacing: 6) {
                    Circle().fill(engine.name == nil ? Color.secondary : Color.green).frame(width: 7, height: 7)
                    Text(engine.name ?? (connection?.checking == true ? "Checking Stockfish…" : "Stockfish disconnected"))
                }
            }.buttonStyle(.plain)
            if let status = summary.status(library: library, engineAvailable: engine.url != nil, hold: hold) {
                Text(status)
            }
            Spacer()
            if library.temporary { Text("Temporary library") }
            let chess = library.chessAccounts.filter(\.authorized)
            let lichess = library.lichessAccounts.filter(\.connected)
            if !chess.isEmpty {
                Text(chess.contains { $0.failure != nil } ? "Check Chess.com" :
                     chess.allSatisfy(\.paused) ? "Chess.com paused" : "Chess.com connected")
            }
            if !lichess.isEmpty {
                Text(lichess.contains { $0.failure != nil } ? "Check Lichess" :
                     lichess.allSatisfy(\.paused) ? "Lichess paused" : "Lichess connected")
            }
            Label(library.games.count == 1 ? "1 game" : "\(library.games.count) games", systemImage: "internaldrive")
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .lineLimit(1).padding(.horizontal, 16).frame(height: 28).background(Desk.surface)
        .overlay(alignment: .top) { Divider() }
    }
}

/// An independent replay of the most recent completed game. Selection never
/// depends on an exercise, its theme, the engine grade or upcoming problems.
struct RecentBoard: View {
    let item: LibraryGame?
    let library: Library
    var tryMove: (LibraryGame, Int, Move?) -> Void = { _, _, _ in }
    @State private var ply = 0

    var body: some View {
        let count = item?.game.moves.count ?? 0
        let index = min(ply, count)
        let quality = library.showsOpeningNames ? item.flatMap {
            $0.game.quality(at: index - 1, analysis: library.analyses[$0.id])
        } : nil
        VStack(spacing: 6) {
            if let item {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("LATEST GAME").font(Desk.caption).tracking(1.2)
                            Text(item.timeControl).monospacedDigit()
                        }.foregroundStyle(.secondary).lineLimit(1)
                        HStack {
                            Text(item.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                            Text(item.result).monospacedDigit().fixedSize()
                            if let quality { Text(quality.rawValue).font(.callout.bold()).lineLimit(1) }
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(item.date)
                        if library.showsOpeningNames, let job = library.analyses[item.id] {
                            let count = job.keyMomentCount(in: item)
                            if count > 0 { Text(Desk.count(count, "key moment")) }
                        }
                    }.font(.callout).foregroundStyle(Desk.muted).fixedSize()
                    Button("Review") { tryMove(item, min(ply, count), nil) }
                        .buttonStyle(DeskButton()).accessibilityLabel("Review game")
                }.padding(.horizontal, 12)
            } else {
                Text("BLUNDERSTUDY").font(Desk.caption).tracking(1.2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
            if let item {
                let frame = ReplayFrame(game: item.game, ply: index)
                ChessBoard(position: frame.position, side: item.side, highlight: frame.lastMove, replayPly: index,
                           quality: quality, inspectPieces: true, play: { move in
                    if index < count && move == item.game.moves[index] {
                        go(to: index + 1)
                    } else if library.showsOpeningNames {
                        tryMove(item, index, move)
                    }
                })
                HStack(spacing: 3) {
                    Button("Start", systemImage: "backward.end.fill") { go(to: 0) }.disabled(index == 0)
                    // SwiftUI can keep the shortcut action across renders. Read the live ply in each action.
                    MoveStepButton(direction: .back) { go(to: ply - 1) }.disabled(index == 0)
                    Text(index > 0 ? "\(index) / \(count)   \(item.game.san[index - 1])" : "Start position")
                        .font(.body.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75).frame(width: 120)
                    MoveStepButton(direction: .forward) { go(to: ply + 1) }.disabled(index == count)
                    Button("End", systemImage: "forward.end.fill") { go(to: count) }.disabled(index == count)
                }.buttonStyle(.plain).labelStyle(ReplayIcon()).frame(height: 34).padding(.horizontal, 20)
            } else {
                ChessBoard(position: Position(), side: .white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A sync or completed spar can replace the latest game. Reset only
        // the preview, keeping its open review and sparring session mounted.
        .id(item?.id)
        .onChange(of: item?.id) { ply = 0 }
    }

    // Record only deliberate replay. A sync can replace the game and reset
    // the cursor without the player ever looking at that decision.
    private func go(to index: Int) {
        guard let item, (0...item.game.moves.count).contains(index), index != ply else { return }
        ply = index
        if let decision = item.reviewedDecision(at: index) {
            library.sawDecision(.game(item.id, decision))
        }
    }

    private struct ReplayIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label(configuration).labelStyle(.iconOnly)
                .frame(width: 24, height: 32).contentShape(Rectangle())
        }
    }
}

struct TurnHeading: View {
    let turn: BoardPerspective
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(turn == .white ? Color.white : Color.black)
                .overlay { Circle().strokeBorder(Color.gray, lineWidth: 1) }
                .frame(width: 16, height: 16).accessibilityHidden(true)
            Text("\(turn.rawValue.capitalized) to move").font(.displayTitle)
        }
    }
}

/// Each control keeps its own hit area and focus inside the shared strip or list.
struct BoardControlStyle: ButtonStyle {
    var alignment: Alignment = .leading

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, alignment: alignment)
    }

    private struct Control: View {
        let configuration: Configuration
        let alignment: Alignment
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Desk.accent)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: alignment)
                .contentShape(Rectangle())
                .background(Desk.accent.opacity(configuration.isPressed ? 0.16 : hovered && enabled ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 5))
                .opacity(enabled ? 1 : 0.38)
                .onHover { hovered = $0 }
        }
    }
}
