import SwiftUI
import TrainerCore

/// Keep the game in two fixed columns, including moves ahead of the board.
/// Temporary replies sit beneath the turn they replace.
struct AnalysisMoves: View {
    let session: AnalysisSession

    var body: some View {
        let tree = session.tree
        let moves = tree.mainLine
        let offset = tree.root.turn == .black ? 1 : 0
        let rows = max(1, (moves.count + offset + 1) / 2)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<rows, id: \.self) { row in
                        let white = row * 2 - offset
                        let number = tree.root.fullmoveNumber + row
                        VStack(alignment: .leading, spacing: 0) {
                            if !moves.isEmpty {
                                HStack(spacing: 4) {
                                    Text("\(number).")
                                        .font(.caption.monospacedDigit()).foregroundStyle(Desk.muted)
                                        .frame(width: 30, alignment: .trailing).accessibilityHidden(true)
                                    ForEach([white, white + 1], id: \.self) { index in
                                        if moves.indices.contains(index) {
                                            let side = index == white ? "White" : "Black"
                                            move(moves[index], label: "Move \(number), \(side)", inline: false) {
                                                session.tree.select(Array(moves.prefix(index + 1)))
                                            }
                                        } else {
                                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                                        }
                                    }
                                }
                            }
                            // Include continuations played after the last recorded move.
                            let end = row == rows - 1 ? moves.count : white + 1
                            ForEach(max(0, white)...end, id: \.self) { fork in
                                let parent = fork == 0 ? 0 : moves[fork - 1].id
                                ForEach(tree.variations(after: parent), id: \.first?.id) { line in
                                    variation(line, after: moves.prefix(fork), root: tree.root)
                                }
                            }
                        }.id(row)
                    }
                }
            }
            .onChange(of: tree.currentID, initial: true) {
                let index = tree.gameFork ?? max(0, tree.ply - 1)
                proxy.scrollTo(min(rows - 1, (index + offset) / 2))
                if tree.gameFork != nil { proxy.scrollTo("reply-\(tree.currentID)") }
            }
        }
        .containerRelativeFrame(.vertical) { height, _ in max(140, height - 392) }
    }

    private func variation(_ line: [AnalysisBoard.Step], after prefix: ArraySlice<AnalysisBoard.Step>,
                           root: Position) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Image(systemName: "arrow.turn.down.right").font(.caption)
                .foregroundStyle(Desk.muted).frame(width: 30, height: 26, alignment: .trailing)
                .accessibilityHidden(true)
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
                        move(line[index], label: "Variation, move \(number), \(side)", inline: true) {
                            session.tree.select(Array(prefix + line.prefix(index + 1)))
                        }
                    }
                    .id("reply-\(line[index].id)")
                }
            }
        }
    }

    private func move(_ step: AnalysisBoard.Step, label: String, inline: Bool,
                      select: @escaping () -> Void) -> some View {
        let selected = step.id == session.tree.currentID
        return Button(action: select) {
            Text(step.san)
                .font(.callout.weight(inline ? .regular : .semibold))
                .foregroundStyle(selected ? Desk.accent : inline ? Desk.muted : Color.primary)
                .padding(.horizontal, 6)
                .frame(maxWidth: inline ? nil : .infinity, minHeight: 26, alignment: .leading)
                .background(selected ? Desk.accent.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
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
