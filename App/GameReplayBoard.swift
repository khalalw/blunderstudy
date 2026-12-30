import SwiftUI
import TrainerCore

extension ReplayFrame {
    init(game: Game, ply: Int) {
        self.init(position: game.positions[ply], ply: ply, lastMove: ply > 0 ? game.moves[ply - 1] : nil)
    }
}

/// Today and reference replays have no move list of their own. Open a
/// linked board for variations and leave the original replay in place.
struct GameReplayBoard: View {
    let frame: ReplayFrame
    let side: BoardPerspective
    let sound: MoveSound.Context?
    let quality: MoveQuality?
    let next: Move?
    let advance: () -> Void
    let begin: () throws -> AnalysisBoard
    let library: Library?
    let gameID: String?
    @Environment(\.linkedAnalysis) private var destination
    @Environment(\.linkedThreatAccess) private var threatAccess
    @State private var failed = false

    init(item: LibraryGame, library: Library, ply: Int, quality: MoveQuality? = nil, advance: @escaping () -> Void) {
        let game = item.game
        frame = ReplayFrame(game: game, ply: ply)
        next = game.moves.indices.contains(ply) ? game.moves[ply] : nil
        side = item.side
        sound = .replay
        self.quality = quality
        self.advance = advance
        self.library = library
        gameID = item.id
        begin = { try AnalysisBoard(reviewing: game, ply: ply) }
    }

    init(reference game: ReferenceGame, side: BoardPerspective, ply: Int, sound: MoveSound.Context? = .replay,
         advance: @escaping () -> Void) {
        frame = ReplayFrame(position: game.positions[ply], ply: ply, lastMove: ply > 0 ? game.moves[ply - 1] : nil)
        next = game.moves.indices.contains(ply) ? game.moves[ply] : nil
        self.side = side
        self.sound = sound
        quality = nil
        self.advance = advance
        library = nil
        gameID = nil
        begin = { try AnalysisBoard(reviewing: game, ply: ply) }
    }

    var body: some View {
        ChessBoard(position: frame.position, side: side, highlight: frame.lastMove, replayPly: frame.ply,
                   sound: sound, quality: quality, inspectPieces: true, play: destination == nil ? nil : { play($0) })
            .alert("Couldn’t replay this position", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }

    private func play(_ move: Move) {
        if move == next { advance(); return }
        do {
            try destination?.openAnalysis(begin(), adding: move, from: frame.position, side: side,
                                          library: library, gameID: gameID, reference: library == nil,
                                          threatAccess: threatAccess)
        } catch { failed = true }
    }
}
