import SwiftUI
import TrainerCore

/// Review supplies annotated cells with clocks, while free analysis supplies
/// plain move buttons. Both keep the same turn rows, branches and scroll anchor.
struct MoveList<Cell: View>: View {
    let root: Position
    let count: Int
    let ply: Int
    let tree: AnalysisBoard?
    let select: ([AnalysisBoard.Step]) -> Void
    @ViewBuilder let cell: (Int) -> Cell

    var body: some View {
        let moves = tree?.mainLine ?? []
        let offset = root.turn == .black ? 1 : 0
        let rows = max(1, (count + offset + 1) / 2)
        let selected = tree?.gameFork ?? max(0, ply - 1)
        let anchor = min(rows - 1, (selected + offset) / 2)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<rows, id: \.self) { row in
                        let white = row * 2 - offset
                        let number = root.fullmoveNumber + row
                        VStack(alignment: .leading, spacing: 0) {
                            if count > 0 {
                                HStack(spacing: 4) {
                                    Text("\(number).")
                                        .font(.caption.monospacedDigit()).foregroundStyle(Desk.muted)
                                        .frame(width: 30, alignment: .trailing).accessibilityHidden(true)
                                    ForEach([white, white + 1], id: \.self) { index in
                                        if (0..<count).contains(index) {
                                            cell(index)
                                        } else {
                                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                                        }
                                    }
                                }.id("turn-\(row)")
                            }
                            if let tree {
                                // Replies beyond the recorded game go below its last row.
                                let end = row == rows - 1 ? count : white + 1
                                ForEach(max(0, white)...end, id: \.self) { fork in
                                    if fork <= moves.count {
                                        let parent = fork == 0 ? 0 : moves[fork - 1].id
                                        let lines = tree.variations(after: parent)
                                        ForEach(lines, id: \.first?.id) { line in
                                            variation(line, after: moves.prefix(fork),
                                                      last: line.first?.id == lines.last?.first?.id)
                                        }
                                    }
                                }
                            }
                        }.id(row)
                    }
                }
            }
            .onChange(of: tree?.currentID ?? ply, initial: true) {
                revealSelection(in: proxy, row: anchor)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { oldHeight, height in
                if height < oldHeight { revealSelection(in: proxy, row: anchor) }
            }
        }
    }

    private func revealSelection(in proxy: ScrollViewProxy, row: Int) {
        // Materialize the lazy row, then target the move itself. A turn and
        // all its variations can be taller than the visible list.
        proxy.scrollTo(row)
        guard let tree else { return }
        proxy.scrollTo(tree.gameFork == nil ? "turn-\(row)" : "reply-\(tree.currentID)")
    }

    private func variation(_ line: [AnalysisBoard.Step], after prefix: ArraySlice<AnalysisBoard.Step>,
                           last: Bool) -> some View {
        VariationLayout {
            ForEach(line.indices, id: \.self) { index in
                HStack(spacing: 1) {
                    let ply = prefix.count + index + (root.turn == .black ? 1 : 0)
                    let number = root.fullmoveNumber + ply / 2
                    let white = ply.isMultiple(of: 2)
                    if white || index == 0 {
                        Text(white ? "\(number)." : "\(number)…").font(.caption.monospacedDigit())
                            .foregroundStyle(Desk.muted).accessibilityHidden(true)
                    }
                    let side = white ? "White" : "Black"
                    NotationButton(step: line[index], label: "Variation, move \(number), \(side)",
                                   selected: tree?.currentID == line[index].id, inline: true) {
                        select(Array(prefix + line.prefix(index + 1)))
                    }
                }
                .id("reply-\(line[index].id)")
            }
        }
        .padding(.leading, 34)
        .background(alignment: .leading) {
            VariationGuide(last: last)
                .stroke(Desk.segmentEdge.opacity(0.65), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
                .frame(width: 30).accessibilityHidden(true)
        }
    }
}

/// Continue through wrapped replies until the final sibling at this fork.
private struct VariationGuide: Shape {
    let last: Bool

    func path(in rect: CGRect) -> Path {
        let junction = CGPoint(x: 20, y: 13)
        return Path { path in
            path.move(to: CGPoint(x: junction.x, y: 0))
            path.addLine(to: last ? junction : CGPoint(x: junction.x, y: rect.maxY))
            path.move(to: junction)
            path.addLine(to: CGPoint(x: rect.maxX, y: junction.y))
        }
    }
}

struct NotationButton: View {
    let step: AnalysisBoard.Step
    let label: String
    let selected: Bool
    var inline = false
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Text(step.san)
                .font(.callout.weight(inline ? .regular : .semibold))
                .foregroundStyle(selected ? Desk.segmentText : inline ? Desk.muted : Color.primary)
                .padding(.horizontal, 6)
                .frame(maxWidth: inline ? nil : .infinity, minHeight: 26, alignment: .leading)
                .modifier(DeskSelection(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(step.san)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Wrap between replies so the move number never ends a line on its own.
private struct VariationLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(subviews, width: proposal.width ?? .infinity)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func layout(_ subviews: Subviews, width: CGFloat, origin: CGPoint? = nil) -> CGSize {
        var size = CGSize.zero
        var cursor = CGPoint.zero
        for view in subviews {
            let item = view.sizeThatFits(.unspecified)
            if cursor.x > 0, cursor.x + item.width > width {
                cursor = CGPoint(x: 0, y: size.height)
            }
            if let origin {
                view.place(at: CGPoint(x: origin.x + cursor.x, y: origin.y + cursor.y), proposal: .unspecified)
            }
            cursor.x += item.width
            size.width = max(size.width, cursor.x)
            size.height = max(size.height, cursor.y + item.height)
        }
        return size
    }
}

struct MoveNavigation: View {
    let label: String
    let ply: Int
    let count: Int
    let tree: AnalysisBoard?
    let canAdvance: Bool
    let go: (Int) -> Void
    let back: () -> Void
    let forward: () -> Void

    var body: some View {
        let atStart = tree?.gameFork == nil && ply == 0
        HStack(spacing: 2) {
            Button("Start", systemImage: "backward.end.fill") { go(0) }
                .frame(width: 32).disabled(atStart).help("Start")
            Button("Back", systemImage: "chevron.left", action: back)
                .frame(width: 32).keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(atStart).help("Back  ←")
            Group {
                if let tree, tree.gameFork != nil { Text("Variation · \(tree.position.fullmoveNumber)") }
                else { Text(label) }
            }
            .font(.callout.monospacedDigit()).frame(minWidth: 88)
            Button("Forward", systemImage: "chevron.right", action: forward)
                .frame(width: 32).keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!canAdvance).help("Forward  →")
            Button("End", systemImage: "forward.end.fill") { go(count) }
                .frame(width: 32).disabled(tree?.gameFork == nil && ply == count).help("End")
        }
        // Keep the same hit targets under the pointer when stepping out of a variation.
        .padding(.horizontal, 34)
        .overlay(alignment: .trailing) {
            if let fork = tree?.gameFork {
                Button("Back to fork", systemImage: "arrow.triangle.branch") { go(fork) }
                    .frame(width: 32).keyboardShortcut(.leftArrow, modifiers: .command)
                    .help("Back to fork  ⌘←")
            }
        }
        .labelStyle(.iconOnly).buttonStyle(BoardControlStyle(alignment: .center))
    }
}

struct VariationReplies: View {
    let tree: AnalysisBoard
    let play: (Move) -> Void

    var body: some View {
        if tree.gameFork != nil && tree.continuations.count > 1 {
            HStack {
                Text("Replies").foregroundStyle(Desk.muted)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(tree.continuations, id: \.self) { move in
                            Button(tree.position.san(move)) { play(move) }.buttonStyle(.plain)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}
