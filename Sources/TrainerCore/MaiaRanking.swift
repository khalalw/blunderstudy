#if os(macOS)
import Foundation

/// Serial background ranking owns its model independently of sparring.
public actor MaiaRanker {
    private let predict: MaiaModel.Prediction
    private var active: Task<[String], Error>?

    public init() { predict = MaiaModel.makePrediction() }
    init(predict: @escaping MaiaModel.Prediction) { self.predict = predict }

    public func stop() async {
        // Let an uninterruptible prediction drain before the next ranking pass.
        guard let task = active else { return }
        task.cancel()
        _ = await task.result
        if active == task { active = nil }
    }

    public func moves(at line: LabLine, level: Int) async throws -> [String] {
        try Task.checkCancellation()
        guard active == nil, (600...2400).contains(level), line.ended == nil else {
            throw MaiaOpponent.Failure.invalidRequest
        }
        let task = Task.detached(priority: .background) { [predict] in
            try Task.checkCancellation()
            return try await predict(MaiaInput(line: line, mover: level, opponent: level)).ranked
        }
        active = task
        defer { if active == task { active = nil } }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard active == task, !task.isCancelled, !Task.isCancelled else { throw CancellationError() }
        return try result.get()
    }
}
#endif
