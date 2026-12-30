import SwiftUI
import TrainerCore

extension ReplayFrame {
    init(game: Game, ply: Int) {
        self.init(position: game.positions[ply], ply: ply, lastMove: ply > 0 ? game.moves[ply - 1] : nil)
    }
}

/// Reference games keep their replay in place while a separate board shows variations.
struct GameReplayBoard: View {
    let reference: ReferenceGame
    let side: BoardPerspective
    let ply: Int
    var sound: MoveSound.Context? = .replay
    let advance: () -> Void
    @Environment(\.linkedAnalysis) private var destination
    @Environment(\.linkedThreatAccess) private var threatAccess
    @State private var failed = false

    var body: some View {
        ChessBoard(position: reference.positions[ply], side: side,
                   highlight: ply > 0 ? reference.moves[ply - 1] : nil, replayPly: ply,
                   sound: sound, inspectPieces: true, play: destination == nil ? nil : { play($0) })
            .alert("Couldn’t replay this position", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }

    private func play(_ move: Move) {
        if ply < reference.moves.count && move == reference.moves[ply] { advance(); return }
        do {
            try destination?.openAnalysis(AnalysisBoard(reviewing: reference, ply: ply), adding: move,
                                          from: reference.positions[ply], side: side, reference: true,
                                          threatAccess: threatAccess)
        } catch { failed = true }
    }
}
