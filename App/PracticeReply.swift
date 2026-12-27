import SwiftUI
import TrainerCore

/// A reply belongs to the attempted branch at one decision. In particular,
/// a cached check from the first turn can't explain a later deviation.
struct PracticeMiss {
    let line: LabLine
    let move: Move
    let expected: Move
    let after: Position
    let saved: Response?
    let localResponse: Response?

    struct Response: Equatable {
        let message: String
        var arrow: Move?
    }

    init?(root: LabLine, prefix: [String], move: String, expected: String,
          assessment: Assessment?, turnCheck: Assessment? = nil, alternative: Assessment? = nil, published: Bool = false) {
        guard prefix.count.isMultiple(of: 2), let line = try? root.continuing(prefix),
              let played = line.board.parse(move), let best = line.board.parse(expected), played != best,
              let submitted = try? line.continuing([move]) else { return nil }
        self.line = line
        self.move = played
        self.expected = best
        self.after = submitted.board
        if submitted.ended != nil {
            saved = Response(message: submitted.ended == .draw ? "Your move ends the game in a draw." : "The game ends here.")
        } else {
            let evidence = turnCheck?.practiceReply(at: line, prefix: [], move: played)
                ?? assessment?.practiceReply(at: line, prefix: prefix, move: played)
                ?? alternative?.practiceReply(at: line, prefix: prefix, move: played)
            saved = Self.response(evidence, after: submitted.board)
        }
        if let local = saved ?? Self.response(submitted.matingReply(), after: submitted.board) {
            localResponse = local
        } else {
            let replies = submitted.board.legalMoves
            if replies.count == 1, let only = replies.first {
                localResponse = Response(message: "The only legal reply is \(submitted.board.san(only)).", arrow: only)
            } else {
                localResponse = nil
            }
        }
        // Published lines never fall through to an engine comparison. Offer
        // the preview only when there is a concrete reply to put on the board.
        if published && localResponse?.arrow == nil { return nil }
    }

    func response(to comparison: WhyNotComparison) -> Response? {
        Self.response(comparison.practiceReply, after: after)
    }

    private static func response(_ evidence: PracticeReplyEvidence?, after: Position) -> Response? {
        let side = after.turn.rawValue.capitalized
        switch evidence {
        case .alsoWorks:
            return Response(message: "Stockfish also accepts your move.")
        case .checkmate(let reply):
            return Response(message: "\(side) can checkmate with \(after.san(reply)).", arrow: reply)
        case .capture(let reply):
            let target = after.pieces[reply.to]
            let name = target == " " ? "pawn" : pieceName(target).lowercased()
            return Response(message: "\(side) can take your \(name) with \(after.san(reply)).", arrow: reply)
        case .consequence(let reply, let feedback):
            guard let explanation = feedback.explanation(graded: true) else { return nil }
            return Response(message: "\(side) can play \(after.san(reply)). \(explanation)", arrow: reply)
        case nil:
            return nil
        }
    }
}

extension View {
    func practiceReply(_ selection: Binding<PracticeMiss?>, physical: TrainingTurn?) -> some View {
        workspaceCovered(selection.wrappedValue != nil)
            .overlay {
                if let miss = selection.wrappedValue {
                    PracticeReplyView(miss: miss, physical: physical) { selection.wrappedValue = nil }
                }
            }
    }
}

private struct PracticeReplyView: View {
    let miss: PracticeMiss
    let physical: TrainingTurn?
    let close: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.isEnabled) private var enabled
    @Environment(\.trainingBoard) private var board
    @AppStorage("boardArrowColor") private var arrowColor = ""
    @State private var response: PracticeMiss.Response?

    var body: some View {
        let ink = BoardAnnotations.Ink(rawValue: arrowColor) ?? .defaultArrow
        let idle = physical.map { TrainingTurn(id: $0.id, position: $0.position, phase: .feedback) }
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: idle) {
            ChessBoard(position: miss.after, side: miss.line.board.turn, highlight: miss.move,
                       lessonMoves: [response?.arrow].compactMap { $0 }, lessonInk: ink.comparisonReply(bestLine: false))
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                Text("You played \(miss.line.board.san(miss.move))").font(.title2.bold())
                if let response {
                    Text(response.message).font(.headline).fixedSize(horizontal: false, vertical: true)
                } else {
                    MoveCheckProgress()
                }
                if board?.enabled == true {
                    Text("Leave the pieces in place.").foregroundStyle(Desk.muted)
                }
                Button("Back to retry", action: close)
                    .buttonStyle(DeskButton(primary: true, wide: true))
                    .keyboardShortcut(.cancelAction)
                    .practiceKey("r", action: close)
            }
        }
        .environment(\.chessnutEnabled, false)
        .task(id: enabled ? engine.interactiveSession : nil) {
            guard enabled else { return }
            response = miss.localResponse
            guard response == nil else { return }
            do {
                let result = try await engine.whyNot(miss.line, move: miss.move, best: miss.expected)
                guard !Task.isCancelled else { return }
                response = miss.response(to: result) ?? .init(message: "No clear reply was verified.")
            } catch {
                guard !Task.isCancelled else { return }
                response = .init(message: engine.url == nil ? "Stockfish isn’t connected." : "Couldn’t check the reply.")
            }
        }
        .onChange(of: response) { _, result in
            if let result { AccessibilityNotification.Announcement(result.message).post() }
        }
    }
}
