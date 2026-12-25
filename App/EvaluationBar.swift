import SwiftUI
import TrainerCore

extension View {
    func evaluationBar(_ score: WhiteEvaluation?, side: BoardPerspective) -> some View {
        modifier(BoardScore(score: score, side: side))
    }
}

private struct BoardScore: ViewModifier {
    let score: WhiteEvaluation?
    let side: BoardPerspective
    @AppStorage("evaluationBar") private var show = false
    @Environment(OnlinePlay.self) private var online: OnlinePlay?

    func body(content: Content) -> some View {
        // Reserve the gutter even between searches so the board doesn't shift.
        // The board's own inset holds its outside rank labels.
        let enabled = show && online?.locked == false
        content
            .padding(.leading, enabled ? 16 : 0)
            .overlay(alignment: .leading) {
                if enabled, let score {
                    EvaluationBar(score: score, side: side)
                        .frame(width: 11)
                        .padding(.leading, 3).padding(.vertical, 20)
                }
            }
    }
}

struct EvaluationBar: View {
    let score: WhiteEvaluation
    let side: BoardPerspective
    var whiteEdge: Alignment { side == .white ? .bottom : .top }

    var body: some View {
        GeometryReader { bounds in
            Color(white: 0.14)
                .overlay(alignment: whiteEdge) {
                    Color(white: 0.98).frame(height: bounds.size.height * score.fraction)
                }
                .clipShape(Capsule())
                .overlay { Capsule().strokeBorder(.secondary.opacity(0.5)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("White evaluation " + score.label)
        .help("White evaluation " + score.label)
    }
}
