#if os(macOS)
import Foundation

/// One local opponent per sparring game.
public actor MaiaOpponent {
    public enum Failure: LocalizedError, Equatable {
        case unavailable, loadFailed, invalidRequest, invalidResponse

        public var errorDescription: String? {
            switch self {
            case .unavailable:
                MaiaOpponent.included ? "Reinstall Blunderstudy to restore the included Maia player." :
                    "Install or repair the local Maia player to start sparring."
            case .loadFailed: "Core ML couldn’t load the verified Maia model. Try again or restart Blunderstudy."
            case .invalidRequest: "Choose an unfinished position and a Maia level from 600 to 2400."
            case .invalidResponse: "Maia did not return a legal move. Try again."
            }
        }
    }

    public static var included: Bool { MaiaModel.bundledURL != nil }

    // A cheap check for synchronous UI decisions. All loads verify the entire model.
    public static var installed: Bool {
        FileManager.default.isReadableFile(atPath: MaiaModel.location.appendingPathComponent("weights/weight.bin").path)
    }

    public static func checkInstallation() async throws {
        try await MaiaModel(url: MaiaModel.location).load()
    }

    public static func verifiedInstallation() async -> Bool {
        return await Task.detached(priority: .utility) { MaiaModel.verified(MaiaModel.location) }.value
    }

    private let model: MaiaModel?
    private let predict: MaiaModel.Prediction
    private var active: Task<Move, Error>?

    public init() {
        let model = MaiaModel(url: MaiaModel.location)
        self.model = model
        predict = { try await model.predict($0) }
    }

    init(predict: @escaping MaiaModel.Prediction) {
        model = nil
        self.predict = predict
    }

    /// Load only this game's model. A first reply arriving during setup
    /// queues on the same actor and retries any failed load normally.
    public func prepare() async {
        try? await model?.load()
    }

    public func stop() {
        active?.cancel()
        active = nil
    }

    public func reply(in line: LabLine, elo: Int) async throws -> Move {
        try Task.checkCancellation()
        guard (600...2400).contains(elo), line.ended == nil else { throw Failure.invalidRequest }

        // A synchronous prediction may finish after cancellation. Only the
        // current task can return a move, even on an identical new board.
        active?.cancel()
        let task = Task.detached(priority: .userInitiated) { [predict] in
            try Task.checkCancellation()
            let policy = try await predict(MaiaInput(line: line, mover: elo, opponent: elo))
            try Task.checkCancellation()
            return policy.sample()
        }
        active = task
        defer { if active == task { active = nil } }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard active == task, !Task.isCancelled else { throw CancellationError() }
        return try result.get()
    }
}
#endif
