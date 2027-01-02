import SwiftUI
import TrainerCore

/// Only the screen that owns the current answer can grant feedback access.
/// Browsing a report or a saved answer must also respect paused practice.
enum ThreatAccess {
    case hidden, review, feedback

    // A replay or analysis link can outlive the original decision frame.
    @MainActor static func feedback(for decision: Decision, in library: Library) -> Self {
        library.labHidesFeedback(on: decision.position) ? .hidden : .feedback
    }
}

extension EnvironmentValues {
    @Entry var threatsBlocked = false
    @Entry var linkedThreatAccess = ThreatAccess.review
    @Entry var threatDisplay: ThreatDisplay?
    @Entry fileprivate var showThreats: Binding<Bool>?
}

extension View {
    func threatReview(_ position: Position, previous: Position?, access: ThreatAccess = .review,
                      settled: Bool = true, offlineOnly: Bool = false) -> some View {
        modifier(ThreatReview(position: position, previous: previous, access: access, settled: settled, offlineOnly: offlineOnly))
    }
}

private struct ThreatReview: ViewModifier {
    let position: Position
    let previous: Position?
    let access: ThreatAccess
    let settled: Bool
    let offlineOnly: Bool
    @Environment(Library.self) private var library: Library?
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(LocalEngine.self) private var engine: LocalEngine?
    @Environment(\.isEnabled) private var visible
    @Environment(\.threatsBlocked) private var blocked
    @AppStorage("showThreats") private var showThreats = false

    private struct Frame: Equatable {
        let position: Position
        let previous: Position?
        let connection: UUID?
    }

    @State private var snapshot: (frame: Frame, map: ThreatMap, status: ThreatDisplay.Status)?
    @State private var selected: Int?

    private func check(_ frame: Frame?) async {
        selected = nil
        guard let frame else { snapshot = nil; return }
        let map = ThreatMap(frame.position, previous: frame.previous)
        guard let engine, let connection = frame.connection else {
            snapshot = (frame, map, .offline)
            return
        }
        let captures = map.capturesToCheck
        guard !captures.isEmpty else {
            snapshot = (frame, map, .verified(traps: [], incomplete: false))
            return
        }
        // Keep piece inspection available without showing any unchecked gains.
        let pending = map.keeping([])
        snapshot = (frame, pending, .checking)
        do {
            let results = try await engine.checkThreats(frame.position, moves: captures.map(\.move))
            guard !Task.isCancelled, engine.interactiveSession == connection else { return }
            let wins = captures.filter { results[$0.move] == .win }
            let traps = captures.compactMap { capture -> (Move, String)? in
                guard case .trap(let line) = results[capture.move] else { return nil }
                let white = frame.position.pieces[capture.move.from].isUppercase
                if white == (frame.position.turn == .white) { return (capture.move, line) }
                return (capture.move, "\(line) · if it were \(white ? "White" : "Black")’s turn")
            }
            let incomplete = wins.count + traps.count != captures.count
            snapshot = (frame, map.keeping(wins), .verified(traps: traps, incomplete: incomplete))
        } catch {
            guard !Task.isCancelled, engine.interactiveSession == connection else { return }
            snapshot = (frame, pending, .failed)
        }
    }

    func body(content: Content) -> some View {
        // Only the practice board waits for a solution. An explicit Analyze link
        // keeps its usual access even while the player is considering a retry.
        // Recheck each visible ply, including comparisons and linked variations.
        // The Lab itself owns its post-game feedback.
        let feedback = access == .feedback && (library?.labOnScreen == true || library?.labHidesFeedback(on: position) != true)
        let allowed = settled && visible && !blocked && online?.locked != true &&
            (feedback || (access == .review && library?.showsOpeningNames == true))
        let frame = allowed && showThreats
            ? Frame(position: position, previous: previous, connection: offlineOnly ? nil : engine?.interactiveSession) : nil
        // A stale map must never render, even for the first frame of a retry.
        let display = snapshot.flatMap { saved -> ThreatDisplay? in
            guard saved.frame == frame else { return nil }
            return ThreatDisplay(position: position, map: saved.map, status: saved.status,
                                 selected: selected) { selected = $0 }
        }
        content
            .environment(\.linkedThreatAccess, access)
            .environment(\.showThreats, allowed ? $showThreats : nil)
            .environment(\.threatDisplay, display)
            .task(id: frame) { await check(frame) }
    }
}

struct ThreatDisplay {
    enum Status {
        case offline, checking, verified(traps: [(Move, String)], incomplete: Bool), failed
    }

    let position: Position
    let map: ThreatMap
    let status: Status
    let selected: Int?
    let inspection: ThreatMap.Inspection?
    let select: (Int?) -> Void
    let arrows: ArraySlice<ThreatMap.Threat>

    init(position: Position, map: ThreatMap, status: Status = .offline,
         selected: Int?, select: @escaping (Int?) -> Void) {
        self.position = position
        self.map = map
        self.status = status
        self.selected = selected
        inspection = selected.flatMap(map.inspect)
        self.select = select
        arrows = map.threats.prefix(3)
    }

    var visibleHypothetical: BoardPerspective? {
        guard inspection == nil, let other = map.hypothetical,
              arrows.contains(where: { position.pieces[$0.move.from].isUppercase == (other == .white) })
        else { return nil }
        return other
    }

    func outcome(_ threat: ThreatMap.Threat) -> String {
        threat.mateSAN != nil ? "Checkmate" : "+\(threat.gain)"
    }

    func inspect(_ square: Int) {
        select(square == selected || position.pieces[square] == " " ? nil : square)
    }

    private func coordinate(_ square: Int) -> String {
        BoardPerspective.white.label(at: BoardPerspective.white.cell(for: square))
    }

    func piece(_ square: Int) -> String {
        "\(pieceName(position.pieces[square])) \(coordinate(square))"
    }

    func behind(_ support: ThreatMap.Support) -> String {
        let name = pieceName(position.pieces[support.front]).lowercased()
        return "behind the \(name) on \(coordinate(support.front))"
    }

    func label(at square: Int) -> String {
        var details = [String]()
        if selected == square { details.append("inspecting") }
        if inspection?.attackers.contains(square) == true { details.append("attacker") }
        if inspection?.defenders.contains(square) == true { details.append("defender") }
        if let support = inspection?.supportingAttackers.first(where: { $0.square == square }) {
            details.append("attacker \(behind(support))")
        }
        if let support = inspection?.supportingDefenders.first(where: { $0.square == square }) {
            details.append("defender \(behind(support))")
        }
        if inspection?.pinned.contains(square) == true { details.append("pinned") }
        if let threat = map.threats.first(where: { $0.target == square }) {
            let hypothetical = position.pieces[threat.move.from].isUppercase != (position.turn == .white)
            let turn = hypothetical ? " if it were their turn" : ""
            details.append("\(threat.isNew ? "new threat" : "threat") from \(piece(threat.move.from))\(turn)")
            if let mate = threat.mateSAN { details.append("checkmate with \(mate)") }
        }
        return details.map { ", " + $0 }.joined()
    }
}

struct ThreatMenuToggle: View {
    @Environment(\.showThreats) private var toggle

    var body: some View {
        if let toggle { Toggle("Show threats", isOn: toggle) }
    }
}

struct ThreatControls: View {
    var showsToggle = true
    @Environment(\.showThreats) private var toggle
    @Environment(\.threatDisplay) private var display
    @AppStorage(PieceMovement.key) private var pieceMovement = PieceMovement.both

    var body: some View {
        if let toggle, showsToggle || toggle.wrappedValue {
            VStack(alignment: .leading, spacing: 9) {
                if showsToggle {
                    Toggle("Show threats", isOn: toggle)
                        .toggleStyle(.checkbox).tint(.teal)
                        .font(.headline)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Show threats")
                        .accessibilityValue(toggle.wrappedValue ? "On" : "Off")
                        .accessibilityAddTraits(.isToggle)
                        .accessibilityAction { toggle.wrappedValue.toggle() }
                        .help(pieceMovement == .clickOnly
                              ? "Show mate in one and immediate material gains. Choose Inspect a piece for details."
                              : "Show mate in one and immediate material gains. Click a piece to inspect it. Drag to move.")
                }
                if let display {
                    details(display)
                } else if toggle.wrappedValue {
                    Text("Checking…")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func details(_ display: ThreatDisplay) -> some View {
        let map = display.map
        if let selected = display.selected, let inspection = display.inspection {
            HStack {
                Text(display.piece(selected)).font(.headline)
                Spacer()
                Button("Done inspecting") { display.select(nil) }.buttonStyle(.plain)
                    .font(.callout).foregroundStyle(Desk.cyan)
            }
            let target = display.position.pieces[selected]
            if map.hypothetical == nil && target.isUppercase == (display.position.turn == .white) &&
                target.lowercased() != "k" {
                Text("Attackers unavailable for this turn.").font(.callout)
            } else {
                sources("Attackers", icon: "scope", squares: inspection.attackers,
                        support: inspection.supportingAttackers, display: display)
            }
            if target.lowercased() != "k" {
                sources("Defenders", icon: "shield.fill", squares: inspection.defenders,
                        support: inspection.supportingDefenders, display: display)
            }
            if !inspection.pinned.isEmpty {
                sources("Pinned", icon: "pin.fill", squares: inspection.pinned, display: display)
            }
        } else {
            ForEach(display.arrows, id: \.move) { threat in
                let from = threat.move.from
                let side = display.position.pieces[from].isUppercase ? "White" : "Black"
                HStack(spacing: 6) {
                    Circle().strokeBorder(lineWidth: threat.isNew ? 1.5 : 1)
                        .frame(width: 11, height: 11)
                        .overlay(alignment: .topTrailing) {
                            if threat.isNew { Circle().frame(width: 4, height: 4) }
                        }
                        .foregroundStyle(threat.isNew ? Desk.warning : Desk.muted)
                        .accessibilityHidden(true)
                    if let mate = threat.mateSAN {
                        Text("\(side)  \(mate)")
                    } else {
                        let suffix = threat.move.promotion.map { " = \($0.uppercased())" } ??
                            (threat.target != threat.move.to ? " e.p." : "")
                        Text("\(side)  \(display.piece(from)) → \(display.piece(threat.target))\(suffix)")
                    }
                    Spacer(minLength: 0)
                    if threat.isNew { Text("New").bold().foregroundStyle(Desk.warning) }
                    Text(display.outcome(threat)).monospacedDigit().bold().fixedSize()
                }
                .font(.callout).accessibilityElement(children: .combine)
            }
            if map.threats.count > 3 {
                Text("Showing 3 of \(map.threats.count) threats.").font(.callout)
            }
        }
        let empty = display.selected == nil && map.threats.isEmpty && !map.incomplete
        switch display.status {
        case .checking:
            Text(map.threats.isEmpty ? "Checking…" : "Checking material gains…")
        case .failed:
            Text("Stockfish couldn’t check these captures.").font(.callout)
        case .offline:
            if empty { Text("No immediate captures win material.") }
            if map.threats.isEmpty || !map.capturesToCheck.isEmpty {
                Text("Counts trades on that square only. Not checked by Stockfish.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        case .verified(let traps, let incomplete):
            if display.selected == nil && !traps.isEmpty {
                Label("Looks free, but isn't", systemImage: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(Desk.warning)
                ForEach(traps.indices, id: \.self) { index in
                    Text(traps[index].1).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if incomplete {
                Text("Stockfish couldn’t verify every capture.").font(.callout)
            } else if empty {
                Text("No immediate captures win material.")
            }
        }
        if map.incomplete { Text("Some exchanges couldn’t be verified.").font(.callout) }
        if let other = display.visibleHypothetical {
            let canMate = display.arrows.contains {
                $0.mateSAN != nil && display.position.pieces[$0.move.from].isUppercase == (other == .white)
            }
            let side = other.rawValue.capitalized
            Text(canMate ? "\(side) could checkmate if it were their turn." :
                    "\(side)’s threats show what they could win if it were their turn.")
                .font(.callout).foregroundStyle(Desk.muted)
        } else if map.hypothetical == nil {
            Text("Showing only threats for \(display.position.turn.rawValue.capitalized).")
                .font(.callout).foregroundStyle(Desk.muted)
        }
        Menu {
            ForEach(display.position.pieces.indices.filter { display.position.pieces[$0] != " " }, id: \.self) { square in
                Button(display.piece(square)) { display.select(square) }
            }
        } label: {
            Label("Inspect a piece", systemImage: "magnifyingglass")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help(pieceMovement == .clickOnly
              ? "Choose a piece to see its attackers, defenders and pins."
              : "Click a piece on the board or choose it here. Drag to move.")
    }

    private func sources(_ title: String, icon: String, squares: [Int],
                         support: [ThreatMap.Support] = [], display: ThreatDisplay) -> some View {
        let names = squares.map(display.piece) + support.map {
            "\(display.piece($0.square).lowercased()) (\(display.behind($0)))"
        }
        return HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: icon).foregroundStyle(Desk.muted)
            Text(names.isEmpty ? "None" : names.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true)
        }.font(.callout).accessibilityElement(children: .combine)
    }
}

struct ThreatInspectionOverlay: View {
    let selected: Int
    let inspection: ThreatMap.Inspection
    let side: BoardPerspective
    let size: CGFloat

    private func center(_ square: Int) -> CGPoint {
        let cell = side.cell(for: square)
        return CGPoint(x: (CGFloat(cell % 8) + 0.5) * size, y: (CGFloat(cell / 8) + 0.5) * size)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: size * 0.10)
                .strokeBorder(.white, lineWidth: size * 0.045)
                .shadow(color: .black, radius: 1)
                .frame(width: size * 0.95, height: size * 0.95).position(center(selected))
            badges(inspection.attackers + inspection.supportingAttackers.map(\.square), "scope", .orange)
            badges(inspection.defenders + inspection.supportingDefenders.map(\.square), "shield.fill", .mint)
            badges(inspection.pinned, "pin.fill", .yellow, left: true)
        }
        .frame(width: size * 8, height: size * 8)
        .accessibilityHidden(true).allowsHitTesting(false)
    }

    private func badges(_ squares: [Int], _ symbol: String, _ color: Color, left: Bool = false) -> some View {
        ForEach(squares, id: \.self) { square in
            Image(systemName: symbol).font(.system(size: size * 0.19, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: size * 0.32, height: size * 0.32)
                .background(color, in: Circle())
                .overlay { Circle().strokeBorder(.black.opacity(0.8), lineWidth: 1) }
                .position(center(square))
                .offset(x: size * (left ? -0.31 : 0.31), y: -size * 0.31)
        }
    }
}

/// In analysis opened from practice, describe just the selected move.
/// A missing toggle binding means feedback on this frame is blocked.
struct AnalysisMoveIdea: View {
    let before: Position
    let move: Move
    @Environment(\.showThreats) private var permission

    var body: some View {
        if permission != nil, !before.playing(move).hasMateInOne,
           let text = PracticeLesson.line(from: before, moves: [move.uci]) {
            ExplanationText(text, at: before, lines: [[move.uci]])
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Use only the visible frame's verdicts, including while inspecting a piece.
struct ExplanationText: View {
    private let text: String
    private let root: Position
    private let lines: [[String]]
    private let fallback: () -> String?
    @Environment(\.threatDisplay) private var display

    init(_ text: String, at root: Position, lines: [[String]], fallback: @escaping @autoclosure () -> String? = nil) {
        self.fallback = fallback
        self.text = text
        self.root = root
        self.lines = lines
    }

    var body: some View {
        if let display, case .verified(let traps, _) = display.status,
           !traps.isEmpty, display.position.conflicts(with: Set(traps.map(\.0)), from: root, lines: lines) {
            if let text = fallback() { Text(text) }
        } else {
            Text(text)
        }
    }
}
