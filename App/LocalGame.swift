import Foundation
import TrainerCore

enum SparringOpponent: Equatable {
    case maia(elo: Int)
    case stockfish(skill: Int)

    var name: String {
        switch self {
        case .maia: "Maia"
        case .stockfish: "Stockfish"
        }
    }

    var level: Int {
        switch self {
        case .maia(let elo): elo
        case .stockfish(let skill): skill
        }
    }
}

/// Free play can start on either side of any unfinished board. There is no
/// graded objective, saved Lab run or scheduled review.
struct LocalGame {
    private(set) var side: BoardPerspective
    let settings: LabSettings
    /// Only the original Endgame Lab mode stops at a missed objective.
    let sparring: SparringOpponent?
    private(set) var tree: AnalysisBoard
    private(set) var claimed = false
    private var intended: Move?
    private var resigned = false
    private var discarded = false
    private var assisted = false
    var localOnly = false
    private var started = Date.now
    private var completedAt: Date?
    let sessionID = UUID()
    private var grade: LabDecision?
    private(set) var checked = false
    private(set) var revision = UUID()
    // A board matched before Start is already in position for the first turn.
    // Give a later takeback to that same position its own fresh revision.
    private let firstTurn = UUID()
    var boardRevision: UUID { preparing ? firstTurn : revision }

    enum BoardLink { case screen, waiting, linked, disconnected }
    private(set) var boardLink: BoardLink = .screen
    // Installed only by the active board view. Emit synchronously so a rapid
    // copy/reply or a later takeback can't coalesce or replay the event.
    private var usedCheckAlerts = false
    var onSparringCheck: (() -> Void)?
    private(set) var clock: SparringClock?
    private(set) var instant = false
    private(set) var preparing = false
    private(set) var sleeping = false
    private var flagDraw = false
    var timed: Bool { clock != nil }
    var canAnalyze: Bool { !preparing && !needsReply && (!timed || finished) }
    var canStart: Bool { preparing && !sleeping && (boardLink == .screen || boardLink == .linked) }
    var canSwitchSides: Bool { preparing && boardLink != .screen }
    var canSwitchSidesForRematch: Bool { boardLink != .screen && finished }
    private var otherSide: BoardPerspective { side == .white ? .black : .white }

    init(position: Position, side: BoardPerspective, settings: LabSettings) throws {
        tree = try AnalysisBoard(start: position)
        guard tree.canPlay else { throw LabError.invalid }
        self.side = side
        self.settings = settings
        sparring = nil
    }

    init(line: LabLine, side: BoardPerspective, opponent: SparringOpponent, coaching: Bool = false,
         control: SparringTimeControl? = nil, instant: Bool = false, chessnut: Bool = false,
         now: Duration = SparringClock.now) throws {
        tree = try AnalysisBoard(line: line)
        guard tree.canPlay else { throw LabError.invalid }
        self.side = side
        sparring = opponent
        preparing = chessnut || control != nil
        boardLink = chessnut ? .waiting : .screen
        if let control {
            self.instant = instant
            clock = SparringClock(control: control, turn: line.board.turn, now: now)
            clock?.pause(at: now)
        }
        let mode: LabMode = coaching && control == nil ? .coach : .play
        switch opponent {
        case .maia(let elo):
            guard (600...2400).contains(elo) else { throw LabError.invalid }
            settings = LabSettings(mode: mode)
        case .stockfish(let skill):
            guard (0...20).contains(skill) else { throw LabError.invalid }
            settings = LabSettings(mode: mode, difficulty: skill == 20 ? .maximum : .practice, skill: skill)
        }
    }

    var opponentName: String { sparring?.name ?? "Stockfish" }

    var status: String {
        let board = tree.position
        if let flag = clock?.flagged {
            if flagDraw { return "Draw on time" }
            return flag == side ? "You lost on time" : "You won on time"
        }
        if preparing { return boardLink == .waiting || boardLink == .disconnected ? "Set up Chessnut" : "Ready to play" }
        if clock?.paused == true { return "Clock paused" }
        if teaching { return "Coach" }
        if let miss { return miss.before == .win ? "Win slipped away" : "Draw lost" }
        if resigned { return "You resigned" }
        if claimed { return "Draw claimed" }
        if board.legalMoves.isEmpty {
            return board.inCheck ? (board.turn == side ? "Checkmate · \(opponentName) wins" : "Checkmate · You win") : "Stalemate"
        }
        if finished { return tree.history.ended == nil ? "Move limit reached" : "Draw" }
        return myTurn ? "Your move" : "\(opponentName) to move"
    }

    var miss: LabDecision? {
        guard tree.canPlay, let grade, let goal = grade.before, grade.kept(goal) == false else { return nil }
        return grade
    }
    var teaching: Bool { grade != nil && !finished }
    var finished: Bool {
        discarded || clock?.flagged != nil || claimed || resigned || miss != nil || !tree.canPlay ||
            (sparring != nil && tree.ply >= 2048)
    }
    var myTurn: Bool { !preparing && !finished && clock?.paused != true && tree.position.turn == side }
    var awaitingCoach: Bool {
        sparring != nil && settings.mode == .coach && !checked && tree.ply > 0 && !finished && !myTurn
    }
    // A paused opponent keeps the same in-flight choice, but cannot commit it.
    var needsReply: Bool { !finished && !preparing && tree.position.turn != side && !teaching && !awaitingCoach }

    /// Player color is independent of the pieces' sensor coordinates.
    /// Keep the board match, position and side to move intact.
    mutating func switchSides() {
        guard canSwitchSides else { return }
        side = otherSide
    }

    mutating func startGame(at now: Duration = SparringClock.now) {
        guard canStart else { return }
        started = .now
        preparing = false
        clock?.resume(at: now)
        revision = firstTurn
    }

    mutating func setSleeping(_ asleep: Bool, at now: Duration = SparringClock.now) {
        guard timed, sleeping != asleep else { return }
        sleeping = asleep
        reconcileClock(at: now)
    }

    mutating func setBoard(_ link: BoardLink, at now: Duration = SparringClock.now) {
        guard boardLink != link else { return }
        boardLink = link
        if timed { reconcileClock(at: now) }
    }

    private mutating func reconcileClock(at now: Duration) {
        guard !finished, !expire(at: now) else { return }
        if preparing || sleeping || boardLink == .waiting || boardLink == .disconnected {
            clock?.pause(at: now)
        } else {
            clock?.resume(at: now)
        }
    }

    // Every attempted action settles the same deadline before it can mutate the tree.
    @discardableResult
    mutating func expire(at now: Duration = SparringClock.now) -> Bool {
        guard timed, !finished, let flag = clock?.check(at: now) else { return false }
        flagDraw = !tree.history.canPossiblyMate(flag == .white ? .black : .white)
        completedAt = max(started, Date.now)
        revision = UUID()
        return true
    }

    var flagExplanation: String? {
        guard flagDraw else { return nil }
        return "Time ran out, but the other side cannot checkmate."
    }

    var terminalLesson: Bool {
        sparring == nil && settings.mode == .coach && tree.history.ended != nil && tree.position.turn != side && grade == nil
    }

    var lesson: LabLesson? {
        guard settings.mode == .coach, let grade else { return nil }
        return LabLesson(grade, in: tree.history)
    }

    @discardableResult
    mutating func play(_ move: Move, replyTo request: UUID? = nil, at now: Duration = SparringClock.now) -> Bool {
        guard accepts(request), clock?.paused != true, !expire(at: now) else { return false }
        // A timed reply can put the board into the waiting state below.
        let alert = sparring != nil && boardLink == .linked ? onSparringCheck : nil
        if var next = clock {
            guard next.move(at: now), tree.play(move) else { return false }
            if !tree.canPlay || tree.ply >= 2048 {
                next.stop(at: now)
            } else if request != nil && boardLink == .linked {
                boardLink = .waiting
                next.pause(at: now)
            }
            clock = next
        } else if !tree.play(move) { return false }
        checked = false
        if tree.history.ended != nil { completedAt = .now }
        revision = UUID()
        if let alert {
            usedCheckAlerts = true
            if tree.position.inCheck { alert() }
        }
        return true
    }

    private func accepts(_ request: UUID?) -> Bool {
        if let request { return needsReply && revision == request }
        return myTurn
    }

    mutating func discuss(_ decision: LabDecision, revision request: UUID) {
        guard sparring == nil, revision == request, decision.ply == tree.ply - 1,
              let before = decision.before, let kept = decision.kept(before) else { return }
        guard terminalLesson || needsReply, !kept || settings.mode == .coach else { return }
        grade = decision
        revision = UUID()
    }

    mutating func resume() {
        guard teaching || awaitingCoach else { return }
        grade = nil
        checked = true
        revision = UUID()
    }

    mutating func claimDraw(by move: Move? = nil, at now: Duration = SparringClock.now) {
        guard myTurn, !expire(at: now) else { return }
        if let move {
            guard tree.history.intendedClaims.contains(move) else { return }
        } else {
            guard tree.history.claimable else { return }
        }
        clock?.stop(at: now)
        claimed = true
        intended = move
        completedAt = .now
        revision = UUID()
    }

    var canResign: Bool { sparring != nil && !finished && previousDecision != nil }

    // Invalidate a pending move and deadline synchronously, before SwiftUI
    // cancels the panel tasks. Quitting an unfinished game creates no record.
    mutating func discard() {
        guard sparring != nil, !finished else { return }
        discarded = true
        revision = UUID()
    }

    mutating func resign(at now: Duration = SparringClock.now) {
        guard canResign, !expire(at: now) else { return }
        clock?.stop(at: now)
        resigned = true
        completedAt = .now
        revision = UUID()
    }

    /// Live analysis is a practice aid. Only the played line enters the library.
    mutating func analyze() -> AnalysisBoard {
        if !preparing && !timed && !finished { assisted = true }
        return tree
    }

    var hasRecord: Bool { sparring != nil && completedAt != nil && (tree.ply > 0 || clock?.flagged != nil) }

    func completedGame() throws -> LibraryGame {
        guard let sparring, let completedAt, hasRecord else { throw LabError.invalid }
        let ending: SparringEnding = clock?.flagged.map { .flagged($0) } ??
            (resigned ? .resigned : (claimed ? .claimed(intended) : .board))
        return try .sparring(line: tree.history, plies: tree.ply, side: side, opponent: sparring.name,
                             level: sparring.level, coached: settings.mode == .coach, assisted: assisted,
                             ending: ending, id: sessionID, started: started, finished: timed ? max(started, completedAt) : completedAt,
                             control: clock?.control, clocks: clock?.readings ?? [], checkAlerts: usedCheckAlerts,
                             localOnly: localOnly)
    }

    var previousDecision: Int? {
        // History also includes the game prefix before "Play this out".
        let start = tree.history.moves.count - tree.ply
        return (0..<tree.ply).last { tree.history.boards[start + $0].turn == side }
    }

    mutating func restart(at ply: Int = 0) {
        guard !preparing, !timed, (0...tree.ply).contains(ply), sparring == nil || !finished else { return }
        tree.goBack(to: ply)
        assisted = true
        claimed = false
        intended = nil
        completedAt = nil
        grade = nil
        checked = false
        revision = UUID()
    }

    /// Replace the whole variation tree, including the previous game's branches.
    mutating func newGame(switchSides: Bool = false, at now: Duration = SparringClock.now) {
        guard let sparring, !switchSides || canSwitchSidesForRematch, !expire(at: now) else { return }
        var start = tree
        start.goBack(to: 0)
        if var next = try? Self(line: start.history, side: switchSides ? otherSide : side, opponent: sparring,
                                coaching: settings.mode == .coach, control: clock?.control, instant: instant,
                                chessnut: boardLink != .screen, now: now) {
            if boardLink == .disconnected { next.boardLink = .disconnected }
            next.sleeping = sleeping
            next.localOnly = localOnly
            self = next
        }
    }
}
