import SwiftUI
import TrainerCore

/// Only the screen that owns the current answer can grant feedback access.
/// Browsing a report or a saved answer must also respect paused practice.
enum ThreatAccess {
    case hidden, review, feedback
}

extension EnvironmentValues {
    @Entry var threatsBlocked = false
    @Entry var linkedThreatAccess = ThreatAccess.review
    @Entry var threatDisplay: ThreatDisplay?
    @Entry fileprivate var showThreats: Binding<Bool>?
}

extension View {
    func threatReview(_ position: Position, previous: Position?, access: ThreatAccess = .review) -> some View {
        modifier(ThreatReview(position: position, previous: previous, access: access))
    }
}

private struct ThreatReview: ViewModifier {
    let position: Position
    let previous: Position?
    let access: ThreatAccess
    @Environment(Library.self) private var library: Library?
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.threatsBlocked) private var blocked

    private struct Frame: Equatable {
        let position: Position
        let previous: Position?
    }

    @State private var snapshot: (frame: Frame, map: ThreatMap)?
    @State private var selected: Int?

    private func show(_ frame: Frame?) {
        selected = nil
        snapshot = frame.map { ($0, ThreatMap($0.position, previous: $0.previous)) }
    }

    func body(content: Content) -> some View {
        let allowed = !blocked && online?.locked != true &&
            (access == .feedback || (access == .review && library?.showsOpeningNames == true))
        let frame = allowed ? Frame(position: position, previous: previous) : nil
        let toggle = Binding(get: { snapshot != nil }, set: { show($0 ? frame : nil) })
        // A stale map must never render, even for the first frame of a retry.
        let display = snapshot.flatMap { saved -> ThreatDisplay? in
            guard saved.frame == frame else { return nil }
            return ThreatDisplay(position: position, map: saved.map, selected: selected) { selected = $0 }
        }
        content
            .environment(\.linkedThreatAccess, access)
            .environment(\.showThreats, allowed ? toggle : nil)
            .environment(\.threatDisplay, display)
            .onChange(of: frame) { if snapshot != nil { show(frame) } }
    }
}

struct ThreatDisplay {
    let position: Position
    let map: ThreatMap
    let selected: Int?
    let inspection: ThreatMap.Inspection?
    let select: (Int?) -> Void

    init(position: Position, map: ThreatMap, selected: Int?, select: @escaping (Int?) -> Void) {
        self.position = position
        self.map = map
        self.selected = selected
        inspection = selected.flatMap(map.inspect)
        self.select = select
    }

    var arrows: ArraySlice<ThreatMap.Threat> { map.threats.prefix(3) }

    func inspect(_ square: Int) {
        select(square == selected || position.pieces[square] == " " ? nil : square)
    }

    func piece(_ square: Int) -> String {
        let name = BoardPerspective.white.label(at: BoardPerspective.white.cell(for: square))
        return "\(pieceName(position.pieces[square])) \(name)"
    }

    func label(at square: Int) -> String {
        var details = [String]()
        if selected == square { details.append("inspecting") }
        if inspection?.attackers.contains(square) == true { details.append("attacker") }
        if inspection?.defenders.contains(square) == true { details.append("defender") }
        if inspection?.pinned.contains(square) == true { details.append("pinned") }
        if let threat = map.threats.first(where: { $0.target == square }) {
            let hypothetical = position.pieces[square].isUppercase == (position.turn == .white)
            let turn = hypothetical ? " if it were their turn" : ""
            details.append("\(threat.isNew ? "new threat" : "threat") from \(piece(threat.move.from))\(turn)")
        }
        return details.map { ", " + $0 }.joined()
    }
}

struct ThreatControls: View {
    @Environment(\.showThreats) private var toggle
    @Environment(\.threatDisplay) private var display

    var body: some View {
        if let toggle {
            VStack(alignment: .leading, spacing: 9) {
                Toggle("Show threats", isOn: toggle)
                    .toggleStyle(.checkbox).tint(.teal)
                    .font(.headline)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Show threats")
                    .accessibilityValue(toggle.wrappedValue ? "On" : "Off")
                    .accessibilityAddTraits(.isToggle)
                    .accessibilityAction { toggle.wrappedValue.toggle() }
                    .help("Show immediate material gains. Click a piece to inspect it. Drag to move.")
                if let display {
                    details(display)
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
                sources("Attackers", icon: "scope", squares: inspection.attackers, display: display)
            }
            if target.lowercased() != "k" {
                sources("Defenders", icon: "shield.fill", squares: inspection.defenders, display: display)
            }
            if !inspection.pinned.isEmpty {
                sources("Pinned", icon: "pin.fill", squares: inspection.pinned, display: display)
            }
        } else {
            if map.threats.isEmpty && !map.incomplete {
                Text("No immediate captures win material.")
            }
            ForEach(display.arrows, id: \.target) { threat in
                let from = threat.move.from
                let side = display.position.pieces[from].isUppercase ? "White" : "Black"
                let suffix = threat.move.promotion.map { " = \($0.uppercased())" } ??
                    (threat.target != threat.move.to ? " e.p." : "")
                HStack(spacing: 6) {
                    Image(systemName: threat.isNew ? "square" : "circle")
                        .foregroundStyle(threat.isNew ? Desk.warning : Desk.muted)
                        .accessibilityHidden(true)
                    Text("\(side)  \(display.piece(from)) → \(display.piece(threat.target))\(suffix)")
                    Spacer(minLength: 0)
                    if threat.isNew { Text("New").bold().foregroundStyle(Desk.warning) }
                    Text("+\(threat.gain)").monospacedDigit().bold()
                }
                .font(.callout).accessibilityElement(children: .combine)
            }
            if map.threats.count > 3 {
                Text("Showing the 3 largest of \(map.threats.count) threats.").font(.callout)
            }
        }
        if map.incomplete { Text("Some exchanges couldn’t be verified.").font(.callout) }
        if let other = map.hypothetical, !map.threats.isEmpty || display.selected != nil {
            Text("\(other.rawValue.capitalized)’s threats show what they could win if it were their turn.")
                .font(.callout).foregroundStyle(Desk.muted)
        } else if map.hypothetical == nil {
            Text("Showing only legal captures for \(display.position.turn.rawValue.capitalized).")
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
        .help("Click a piece on the board or choose it here. Drag to move.")
    }

    private func sources(_ title: String, icon: String, squares: [Int], display: ThreatDisplay) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: icon).foregroundStyle(Desk.muted)
            Text(squares.isEmpty ? "None" : squares.map(display.piece).joined(separator: ", "))
        }.font(.callout).accessibilityElement(children: .combine)
    }
}

/// The arrows follow legal destinations. The ring follows the victim, including
/// the pawn removed beside an en passant landing square.
struct ThreatOverlay: View {
    let display: ThreatDisplay
    let side: BoardPerspective
    let size: CGFloat

    private func center(_ square: Int) -> CGPoint {
        let cell = side.cell(for: square)
        return CGPoint(x: (CGFloat(cell % 8) + 0.5) * size, y: (CGFloat(cell / 8) + 0.5) * size)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let selected = display.selected, let inspection = display.inspection {
                RoundedRectangle(cornerRadius: size * 0.10)
                    .strokeBorder(.white, lineWidth: size * 0.045)
                    .shadow(color: .black, radius: 1)
                    .frame(width: size * 0.95, height: size * 0.95).position(center(selected))
                badges(inspection.attackers, "scope", .orange)
                badges(inspection.defenders, "shield.fill", .mint)
                badges(inspection.pinned, "pin.fill", .yellow, left: true)
            } else {
                Canvas { context, _ in
                    for threat in display.map.threats {
                        let point = center(threat.target)
                        let rect = CGRect(x: point.x - size * 0.45, y: point.y - size * 0.45,
                                          width: size * 0.90, height: size * 0.90)
                        let path = threat.isNew ? Path(roundedRect: rect, cornerRadius: size * 0.12) : Path(ellipseIn: rect)
                        let color = threat.isNew ? BoardAnnotations.Ink.red : .honey
                        let width = size * (threat.isNew ? 0.056 : 0.033)
                        context.stroke(path, with: .color(.black.opacity(0.65)), lineWidth: width + 2)
                        context.stroke(path, with: .color(Color(nsColor: color.color)), lineWidth: width)
                    }
                    context.withCGContext { graphics in
                        for threat in display.arrows.reversed() {
                            var arrow = BoardAnnotations()
                            arrow.begin(at: threat.move.from, ink: threat.isNew ? .red : .honey)
                            arrow.drag(to: threat.move.to)
                            arrow.preview?.draw(in: graphics, side: side, unit: size, opacity: 0.85)
                        }
                    }
                }
            }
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
