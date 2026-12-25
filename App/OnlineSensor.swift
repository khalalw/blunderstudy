import Foundation
import Observation
import TrainerCore

/// Recognizes the player's move against the last position confirmed by the
/// server. The board cannot advance the game or preload a future response.
@MainActor @Observable
final class OnlineSensor {
    let connection = ChessnutConnection()
    private(set) var ready = false
    private(set) var orientation: BoardPerspective?
    private(set) var instruction = ""

    @ObservationIgnored private var sync = ChessnutSync()
    @ObservationIgnored private var link = UUID()
    @ObservationIgnored private var turn = UUID()
    @ObservationIgnored private var position: Position?
    @ObservationIgnored private var last: Move?
    @ObservationIgnored private var submit: ((Move) -> Void)?
    @ObservationIgnored private var sent = false
    @ObservationIgnored private var reading: ChessnutPlacement?
    @ObservationIgnored private var settlement: Task<Void, Never>?
    @ObservationIgnored private let delay: Duration

    init(delay: Duration = .milliseconds(350)) {
        self.delay = delay
        connection.immediateInput = { [weak self] placement, _ in self?.receive(placement) }
    }

    func match(_ position: Position, last: Move?, submit: ((Move) -> Void)?) {
        if self.position == position && self.last == last {
            if sent { return }
            if (self.submit == nil) == (submit == nil) {
                self.submit = submit
                return
            }
        }
        suspend()
        self.position = position
        self.last = last
        self.submit = submit
        if let reading { inspect(reading, position) }
    }

    func suspend() {
        resetTurn()
        position = nil
        last = nil
        submit = nil
        sent = false
    }

    func disconnect() {
        suspend()
        connection.disconnect()
        receive(nil)
    }

    private func resetTurn() {
        turn = UUID()
        settlement?.cancel()
        settlement = nil
        sync.disarm()
        ready = false
        instruction = ""
        connection.lights([])
    }

    private func receive(_ raw: ChessnutPlacement?) {
        guard raw != reading else { return }
        reading = raw
        guard let raw else {
            resetTurn()
            link = UUID()
            orientation = nil
            return
        }
        guard let position, !sent else { return }
        inspect(raw, position)
    }

    private func inspect(_ raw: ChessnutPlacement, _ position: Position) {
        settlement?.cancel()
        let action = sync.read(raw, position: position, sessionID: link, revision: turn, accepting: submit != nil)
        orientation = sync.orientation
        ready = action == .ready
        switch action {
        case .ready:
            connection.lights([])
            instruction = submit == nil ? "Board in sync." : "Your move on Chessnut."
        case .adjust(let squares, _):
            let changes = sync.logical(squares)
            if sync.armed {
                let placement = raw.oriented(sync.facing)
                // A lift alone must not reveal which pieces can move or
                // which opposing pieces are available to capture.
                let lifting = changes.count == 1 && changes.allSatisfy { placement.pieces[$0] == " " }
                let possible = placement.canCompleteMove(changed: changes, from: position)
                if !possible { sync.disarm() }
                if lifting || possible {
                    instruction = "Finish your move or restore the position."
                    return
                }
            }
            sync.disarm()
            connection.lights(squares)
            if let last, submit != nil, changes.isSubset(of: [last.from, last.to]) {
                instruction = "Copy the opponent’s move on the lit squares."
            } else {
                instruction = "Match the lit squares to the game."
            }
        case .rookFirst:
            instruction = "Ambiguous move. Finish moving the pieces or use the screen."
        case .play(let move):
            instruction = "Confirming placement…"
            settlement = Task { [weak self, turn, delay] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled, self.turn == turn, self.reading == raw,
                      self.sync.armed, !self.sent, let submit = self.submit else { return }
                // A repeated packet, reconnect or server clock update must
                // never resend the move while the client waits for its echo.
                self.sync.disarm()
                self.sent = true
                self.submit = nil
                self.instruction = "Waiting for Lichess…"
                submit(move)
            }
        }
    }

    func waitForSettlement() async { await settlement?.value }
}
