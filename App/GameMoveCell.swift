import SwiftUI
import TrainerCore

struct GameMoveCell: View, Equatable {
    let item: LibraryGame
    let index: Int
    let clock: String?
    let selected: Bool
    let showAnalysis: Bool
    let version: Int?
    let job: GameAnalysis?
    let go: (Int) -> Void

    // A step changes selection on just two cells. A new analysis publication
    // can change earlier badges even when the job generation stays the same.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.imported == rhs.item.imported &&
            lhs.index == rhs.index && lhs.clock == rhs.clock && lhs.selected == rhs.selected &&
            lhs.showAnalysis == rhs.showAnalysis && lhs.version == rhs.version
    }

    var body: some View {
        let game = item.game
        let quality = showAnalysis ? game.quality(at: index, analysis: job) : nil
        let review = job?.disputed(index) == false ? job?.reportMove(at: index) : nil
        let mover = game.positions[index].turn
        let score = review?.assessment.replayEvaluation(mover: mover)
        let san = game.san[index]
        let number = String(game.positions[index].fullmoveNumber)
        let chance = review == nil ? nil : game.missedChance(at: index, analysis: job)
        let descriptions: [String?] = ["Move " + number, mover.rawValue, san,
                                       chance?.rawValue ?? quality?.rawValue,
                                       score.map { "White evaluation " + $0 }, clock.map { "Clock " + $0 }]
        return Button { go(index + 1) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if let quality {
                        QualityMark(quality: quality, diameter: 15)
                    } else if let review {
                        // An ungraded line can match the engine without earning a green check.
                        Image(systemName: review.assessment.best == game.moves[index].uci ? "arrow.right" : "arrow.triangle.branch")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(san).font(.callout.weight(.semibold))
                        .foregroundStyle(quality?.badgeStyle.color ?? (selected ? Desk.segmentText : .primary))
                    Spacer(minLength: 0)
                    if let score { Text(score).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                if let clock { Text(clock).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.78)
            .padding(.horizontal, 4).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(DeskSelection(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(descriptions.compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
