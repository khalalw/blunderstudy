import SwiftUI
import TrainerCore

/// The view supplies only the visible position, an already revealed edge and
/// its existing answer action. No puzzle proof or expected move is available.
struct TrainingTurn {
    enum Phase { case leadIn, answer, checking, reply, feedback }
    let id: String
    let position: Position
    let phase: Phase
    var previous: Position? = nil
    var lastMove: Move? = nil
    var showingHint = false
    var play: ((Move) -> Void)? = nil

    func reply(for changes: Set<Int>) -> String? {
        guard phase == .answer, let previous, let lastMove, previous.legalMoves.contains(lastMove),
              previous.playing(lastMove) == position,
              changes.allSatisfy({ previous.pieces[$0] != position.pieces[$0] }) else { return nil }
        return previous.san(lastMove)
    }
}

extension EnvironmentValues {
    @Entry var trainingBoard: TrainingBoard?
}

/// A single outstanding request per window. Replacement, covering the view,
/// changing input and losing the connection all revoke the pending move.
@MainActor @Observable
final class TrainingBoard {
    enum Status: Equatable {
        case idle, setup(String), copying(String), ready, handling, correction(String)
    }

    let connection = ChessnutConnection()
    private(set) var enabled: Bool
    private(set) var reduced: Bool
    private(set) var status = Status.idle
    private(set) var orientation: BoardPerspective?
    var manual: BoardPerspective? {
        didSet { if manual != oldValue { refresh() } }
    }
    private(set) var owner: UUID?
    @ObservationIgnored private var turn: TrainingTurn?
    @ObservationIgnored private var sync = ChessnutSync()
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var physicalMove = false
    @ObservationIgnored private var timingID: String?
    @ObservationIgnored private var timing = TrainingTiming()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let connect: (ChessnutConnection) -> Void

    init(defaults: UserDefaults = .standard, delay: Duration = .milliseconds(450),
         connect: @escaping (ChessnutConnection) -> Void = { $0.connect() },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.defaults = defaults
        self.connect = connect
        self.now = now
        self.delay = delay
        enabled = defaults.bool(forKey: "trainingChessnut")
        reduced = defaults.bool(forKey: "trainingPhysicalFocus")
    }

    var awaitingSync: Bool { enabled && status != .ready }
    var focused: Bool { enabled && reduced && turn?.showingHint != true && (status == .ready || status == .handling) }

    func select(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        defaults.set(on, forKey: "trainingChessnut")
        if !on { connection.immediateInput = nil; connection.disconnect() }
        refresh()
    }

    func focus(_ on: Bool) {
        reduced = on
        defaults.set(on, forKey: "trainingPhysicalFocus")
        if status == .ready { ready() }
    }

    func mount(_ next: TrainingTurn, owner: UUID) {
        leaving?.cancel()
        if timingID != next.id {
            timing = TrainingTiming()
            timingID = next.id
        }
        self.owner = owner
        turn = next
        refresh()
    }

    func leave(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        turn = nil
        reset()
        connection.immediateInput = nil
        // Consecutive views (including daily reviews) share the BLE link.
        leaving = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.owner == nil else { return }
            self.connection.disconnect()
            self.manual = nil
        }
    }

    func sleep() {
        guard enabled else { return }
        reset()
        connection.disconnect()
    }

    private func refresh() {
        reset()
        guard let turn else { return }
        guard enabled else {
            if turn.phase == .answer { timing.begin(.digital, at: now()) }
            return
        }
        connection.immediateInput = { [weak self] placement, _ in self?.receive(placement) }
        if connection.state == .idle { connect(connection) }
        if turn.phase == .answer {
            timing.begin(.setup, at: now())
            if let placement = connection.placement { receive(placement) }
        }
    }

    private func reset() {
        settle?.cancel()
        settle = nil
        revision = UUID()
        sync = ChessnutSync()
        orientation = nil
        status = .idle
        timing.begin(.inactive, at: now())
        connection.lights([])
    }

    func waitForSettlement() async { await settle?.value }

    /// Immediate matches handle a copied reply and the next move received in
    /// one Bluetooth notification. Only a settled successor can be submitted.
    func receive(_ raw: ChessnutPlacement?) {
        guard enabled, let turn, turn.phase == .answer, let play = turn.play else { return }
        guard let raw else {
            reset()
            timing.begin(.interrupted, at: now())
            return
        }
        settle?.cancel()
        let token = revision
        let action = sync.read(raw, position: turn.position, sessionID: token, revision: token,
                               accepting: true, override: manual)
        orientation = sync.orientation
        if action == .ready {
            connection.lights([])
            ready()
            return
        }
        if sync.armed, case .adjust(let lights, _) = action,
           !raw.oriented(sync.facing).canCompleteMove(changed: sync.logical(lights), from: turn.position) {
            sync.disarm()
        }
        if sync.armed {
            status = .handling
            timing.begin(.handling, at: now())
        } else if case .adjust(let lights, _) = action {
            let squares = sync.logical(lights)
            if let move = turn.reply(for: squares) {
                status = .copying(move)
                timing.begin(.copy, at: now())
            } else {
                status = .setup(setup(raw, squares, turn.position))
                timing.begin(.setup, at: now())
            }
        }
        settle = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.revision == token else { return }
            switch action {
            case .ready: break
            case .play(let move):
                // Disarm before entering potentially reentrant grading code.
                self.sync.disarm()
                self.connection.lights([])
                self.physicalMove = true
                play(move)
                self.physicalMove = false
                guard self.revision == token else { return }
                self.status = .idle
                self.timing.begin(.inactive, at: self.now())
                // A failed save or unscored drill can leave the same turn
                // mounted. In that case require another exact match.
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard self.revision == token, !Task.isCancelled else { return }
                self.status = .correction("Restore the position to try again.")
                self.timing.begin(.setup, at: self.now())
            case .adjust(let lights, _):
                if self.sync.armed {
                    self.status = .correction("Finish your move or restore the lit squares.")
                }
                self.connection.lights(lights)
            case .rookFirst:
                self.status = .correction("Move the king to castle. For a rook move alone, choose Use screen.")
                self.connection.lights([])
            }
        }
    }

    private func setup(_ raw: ChessnutPlacement, _ squares: Set<Int>, _ position: Position) -> String {
        if let locked = sync.orientation, let detected = raw.matchingOrientation(for: position), locked != detected {
            return "Board reversed. Change the sensor layout or use Auto."
        }
        let pieces = raw.oriented(sync.facing).pieces
        let missing = squares.filter { pieces[$0] == " " }.count
        let extra = squares.filter { position.pieces[$0] == " " }.count
        let wrong = squares.count - missing - extra
        let counts = [(missing, "missing"), (extra, "extra"), (wrong, "misplaced")]
        return counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }

    private func ready() {
        status = .ready
        timing.begin(focused ? .physical : .both, at: now())
    }

    var interaction: TrainingContext? {
        guard turn != nil else { return nil }
        return timing.snapshot(physical: physicalMove, at: now())
    }

    func decisionSeconds(fallback: Double) -> Double {
        guard timing.usedBoard, let interaction else { return fallback }
        return min(fallback, interaction.decisionSeconds)
    }
}

extension ChessnutPlacement {
    /// Once the user starts rearranging unrelated pieces, even a subsequent
    /// legal-looking placement is setup until the entire root is restored.
    func canCompleteMove(changed: Set<Int>, from root: Position) -> Bool {
        guard changed.count <= 4 else { return false }
        return root.legalMoves.contains { move in
            let final = root.playing(move).pieces
            return changed.allSatisfy { index in
                guard root.pieces[index] != final[index] else { return false }
                // Allow either piece to be lifted first and a pawn to rest
                // briefly on the last rank before the promoted piece arrives.
                return pieces[index] == " " || pieces[index] == final[index] ||
                    (move.promotion != nil && index == move.to && pieces[index] == root.pieces[move.from])
            }
        }
    }
}
