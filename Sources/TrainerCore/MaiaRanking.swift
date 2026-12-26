#if os(macOS)
import Foundation

/// Serial background ranking owns its model independently of sparring.
public actor MaiaRanker {
    private let backend: MaiaOpponent.Backend
    private var session: UCISession?
    private var active: Task<[String], Error>?
    private static let limit = 20

    public init() { backend = .configured() }
    init(predict: @escaping MaiaOpponent.Prediction) { backend = .coreML(predict) }
    init(launcher: MaiaOpponent.Launcher) { backend = .python(launcher) }

    public func stop() async {
        // Inference cannot be interrupted via UCI. Let the reader relinquish
        // its pipes before closing them and discarding the whole process.
        let task = active
        task?.cancel()
        _ = await task?.result
        guard active == task else { return }
        active = nil
        session?.close()
        session = nil
    }

    public func moves(at line: LabLine, level: Int) async throws -> [String] {
        try Task.checkCancellation()
        guard active == nil, (600...2400).contains(level), line.ended == nil else {
            throw MaiaOpponent.Failure.invalidRequest
        }
        let task: Task<[String], Error>
        switch backend {
        case .coreML(let predict):
            task = Task.detached(priority: .background) {
                try Task.checkCancellation()
                return try await predict(MaiaInput(line: line, mover: level, opponent: level)).ranked
            }
        case .python(let launcher):
            let fresh = session == nil
            let pipe = try session ?? launcher.open(timeout: .seconds(30), quality: .background)
            session = pipe
            task = Task(priority: .background) {
                pipe.begin(timeout: .seconds(30))
                if fresh { try await MaiaOpponent.identify(pipe, lines: Self.limit) }
                try await MaiaOpponent.ask(pipe, line: line, elo: level)
                return try await Self.read(pipe, board: line.board)
            }
        }
        active = task
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard active == task else { throw CancellationError() }
        active = nil
        do {
            try Task.checkCancellation()
            guard !task.isCancelled else { throw CancellationError() }
            return try result.get()
        } catch {
            session?.close()
            session = nil
            throw error
        }
    }

    private static func read(_ pipe: UCISession, board: Position) async throws -> [String] {
        let legal = Set(board.legalMoves.map(\.uci))
        var moves = [String]()
        for rank in 0..<min(limit, legal.count) {
            let info = try await pipe.line()
            guard info.hasPrefix("info depth 1 multipv \(rank + 1) score cp "),
                  let pv = SearchLine(info), pv.moves.count == 1,
                  legal.contains(pv.root), !moves.contains(pv.root) else {
                throw MaiaOpponent.Failure.invalidResponse
            }
            moves.append(pv.root)
        }
        let sample = try await pipe.line()
        guard legal.contains(where: { sample == "bestmove " + $0 }) else {
            throw MaiaOpponent.Failure.invalidResponse
        }
        return moves
    }
}
#endif
