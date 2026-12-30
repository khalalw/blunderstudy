import SwiftUI
import TrainerCore

/// The graph selects a path in the existing editor. It owns no chess position,
/// history or answers, and can be folded without modifying the chapter.
struct RepertoireGraph: View {
    let library: Library
    let study: Study
    let item: LibraryGame?
    let go: ([String]) -> Void

    private struct Request: Equatable {
        let id: UUID
        let side: BoardPerspective?
        let paths: [[String]]
        let hidden: Set<String>
    }

    @State private var snapshot: (Request, StudyLineGraph?)?

    var body: some View {
        let request = Request(id: study.id, side: study.repertoireSide, paths: study.nodes.map(\.id),
                              hidden: library.hiddenLabBoards)
        Group {
            if let snapshot, snapshot.0 == request {
                if let graph = snapshot.1 {
                    LineMap(graph: graph, path: study.path, notes: Set(study.nodes.compactMap {
                        $0.note.isEmpty && $0.beforeComments == nil && $0.nags == nil ? nil : $0.id
                    }), go: go)
                } else {
                    Text("Line map unavailable.").foregroundStyle(Desk.muted)
                }
            } else {
                ProgressView("Mapping lines…").controlSize(.small)
            }
        }
        .task(id: request) {
            let worker = Task.detached(priority: .userInitiated) { [study, item] in
                try? StudyLineGraph(study: study, item: item, hidden: request.hidden)
            }
            let graph = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            snapshot = (request, graph)
        }
    }
}

private struct LineMap: View {
    let graph: StudyLineGraph
    let path: [String]
    let notes: Set<[String]>
    let go: ([String]) -> Void

    @State private var folded = Set<[String]>()
    @State private var scroll = ScrollPosition(edge: .top)
    @FocusState private var focused: Bool

    private let column: CGFloat = 116
    private let row: CGFloat = 48
    private let gap: CGFloat = 26

    var body: some View {
        // A jump from the board or another move order always reveals its path.
        let closed = folded.filter { path.count <= $0.count || !path.starts(with: $0) }
        let points = graph.layout(folded: closed)
        let lane = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0.row) })
        let rows = (points.last?.row ?? 0) + 1
        let height = CGFloat(min(5, rows)) * row + 8
        let current = points.first { $0.id == path }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Line map").font(.headline)
                Text(Desk.count(graph.positionCount, "position")).font(.callout).foregroundStyle(Desk.muted)
                Spacer()
                if !closed.isEmpty {
                    Button("Expand all") { folded.removeAll() }.buttonStyle(.link)
                }
                Button("Center on current position", systemImage: "scope") {
                    center(current, height: height)
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Center on current position")
            }
            ScrollView(rows > 5 ? [.horizontal, .vertical] : .horizontal) {
                ZStack(alignment: .topLeading) {
                    ForEach(points) { point in
                        let x = (CGFloat(point.id.count) + 0.5) * column
                        let y = (CGFloat(point.row) + 0.5) * row
                        let others = graph.otherPaths(to: point.id)
                        if !point.id.isEmpty {
                            let rise = CGFloat(point.row - point.parentRow) * row
                            connector(point, rise: rise)
                                .position(x: x - column / 2, y: y - rise / 2)
                        }
                        if others.contains(where: { $0.count == point.id.count && lane[$0] == point.row - 1 }) {
                            Path { line in
                                line.move(to: CGPoint(x: 2, y: 0))
                                line.addLine(to: CGPoint(x: 2, y: row - 30))
                            }
                            .stroke(Desk.cyan, style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                            .frame(width: 4, height: row - 30)
                            .position(x: x, y: y - row / 2)
                            .accessibilityHidden(true)
                        }
                        cell(point.node, closed: closed.contains(point.id), linked: !others.isEmpty)
                            .position(x: x, y: y)
                    }
                }
                .frame(width: CGFloat(1 + (points.map { $0.id.count }.max() ?? 0)) * column,
                       height: CGFloat(rows) * row)
                .padding(.vertical, 4)
            }
            .scrollPosition($scroll)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
            .background(Desk.inset, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .focusable()
            .focused($focused)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) {
                navigate($0, points: points)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Line map")
            .accessibilityHint("Left and right follow a line. Up and down change variations.")
            .onChange(of: path, initial: true) {
                if closed != folded { folded = closed }
                center(current, height: height)
            }
            .onChange(of: folded) { center(current, height: height) }
            links
            if !graph.shortBranches.isEmpty {
                Menu {
                    ForEach(graph.shortBranches) { branch in
                        let count = Desk.count(branch.moves, "move")
                        Button("\(count) · \(graph.notation(branch.id))") { go(branch.id) }
                    }
                } label: {
                    Label("Short branches (\(graph.shortBranches.count))", systemImage: "arrow.triangle.branch")
                }
                .help("Jump to a line with fewer than three of your moves since the last split.")
            }
        }
    }

    private func center(_ point: StudyLineGraph.Placement?, height: CGFloat) {
        guard let point else { return }
        scroll.scrollTo(x: max(0, CGFloat(point.id.count - 1) * column),
                        y: max(0, (CGFloat(point.row) + 0.5) * row - height / 2))
    }

    private func connector(_ point: StudyLineGraph.Placement, rise: CGFloat) -> some View {
        let active = path.starts(with: point.id)
        let color = active || point.node.main ? Desk.accent : Desk.muted
        return Path { line in
            line.move(to: CGPoint(x: 0, y: rise > 0 ? 0 : 2))
            if rise > 0 {
                line.addQuadCurve(to: CGPoint(x: gap / 2, y: 10), control: CGPoint(x: gap / 2, y: 0))
                line.addLine(to: CGPoint(x: gap / 2, y: rise - 10))
                line.addQuadCurve(to: CGPoint(x: gap, y: rise), control: CGPoint(x: gap / 2, y: rise))
            } else {
                line.addLine(to: CGPoint(x: gap, y: 2))
            }
        }
        .stroke(color.opacity(active ? 1 : 0.55), lineWidth: active ? 2.5 : 1.5)
        .frame(width: gap, height: max(4, rise))
        .accessibilityHidden(true)
    }

    private func cell(_ node: StudyLineGraph.Node, closed: Bool, linked: Bool) -> some View {
        let selected = node.id == path
        let annotated = notes.contains(node.id)
        let shape = RoundedRectangle(cornerRadius: 8)
        let role = node.main ? "Main line" : "Sideline"
        return HStack(spacing: 0) {
            Button {
                focused = true
                if !selected { go(node.id) }
            } label: {
                Text(node.label).font(.system(size: 13, weight: node.main ? .bold : .medium))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .accessibilityLabel("\(role), \(node.label)\(annotated ? ", annotated" : "")\(linked ? ", also reached elsewhere" : "")")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("\(role) · \(node.label)\(linked ? " · Select to switch move orders" : "")")
            if !node.children.isEmpty {
                let action = closed ? "Expand" : "Collapse"
                Button {
                    if closed {
                        folded.remove(node.id)
                    } else {
                        if path.starts(with: node.id) && !selected { go(node.id) }
                        folded.insert(node.id)
                    }
                } label: {
                    Image(systemName: closed ? "plus" : "minus").font(.system(size: 10, weight: .bold))
                        .frame(width: 20, height: 30).contentShape(Rectangle())
                }
                .accessibilityLabel("\(action) after \(node.label)")
                .help("\(action) after \(node.label)")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
        .frame(width: column - gap, height: 30)
        .foregroundStyle(selected ? Desk.actionLabel : node.main ? Desk.accent : Color.primary)
        .background(selected ? Desk.actionFill : Desk.surface, in: shape)
        .overlay { shape.strokeBorder(node.main ? Desk.accent : Desk.rule, lineWidth: node.main ? 1.25 : 1) }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                if annotated { Image(systemName: "text.bubble.fill").foregroundStyle(Desk.accent) }
                if linked { Image(systemName: "arrow.triangle.merge").foregroundStyle(Desk.cyan) }
            }
            .font(.system(size: 10, weight: .bold))
            .background(Desk.inset, in: Capsule())
            .offset(x: 2, y: -6).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var links: some View {
        let alternatives = graph.otherPaths(to: path)
        if !alternatives.isEmpty {
            Menu {
                ForEach(alternatives, id: \.self) { other in
                    let repeated = path.starts(with: other) || other.starts(with: path)
                    Button((repeated ? "Repetition · " : "Transposition · ") + graph.notation(other)) {
                        go(other)
                    }
                }
            } label: {
                Label("Same position · \(Desk.count(alternatives.count, "other path"))", systemImage: "arrow.triangle.merge")
            }
        } else {
            Text("Main line in bold · Select a move to jump").font(.caption).foregroundStyle(Desk.muted)
        }
    }

    private func navigate(_ key: KeyPress, points: [StudyLineGraph.Placement]) -> KeyPress.Result {
        guard key.modifiers.intersection([.command, .shift, .control, .option]).isEmpty else { return .ignored }
        if key.key == .leftArrow {
            if !path.isEmpty { go(Array(path.dropLast())) }
        } else if key.key == .rightArrow {
            if let next = points.first(where: { $0.id == path })?.node.children.first { go(next) }
        } else {
            let peers = points.filter { $0.id.count == path.count }
            guard let i = peers.firstIndex(where: { $0.id == path }) else { return .ignored }
            let next = i + (key.key == .upArrow ? -1 : 1)
            if peers.indices.contains(next) { go(peers[next].id) }
        }
        return .handled
    }
}
