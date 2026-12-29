import Foundation

/// Finite plans reserve the full window. Persistent plans must explicitly
/// authorize ongoing use and cover one full day at the configured rate.
struct BatchPlan: Codable, Equatable, Sendable {
    let startedAt: Date
    let stopAt: Date?
    let hourlyUSDMills: Int
    let budgetUSDCents: Int
    let allowCompletedGames: Bool
    var persistent: Bool? = nil

    var reservedCents: Double {
        let seconds = stopAt?.timeIntervalSince(startedAt) ?? 86400
        return ceil(seconds * Double(hourlyUSDMills) / 36_000)
    }

    func permitsWork(at now: Date) -> Bool {
        guard allowCompletedGames, startedAt <= now,
              (0...1_000_000).contains(hourlyUSDMills), (0...1_000_000).contains(budgetUSDCents),
              reservedCents <= Double(budgetUSDCents) else { return false }
        if persistent == true { return stopAt == nil }
        guard let stopAt else { return false }
        return now < stopAt && stopAt.timeIntervalSince(startedAt) <= 86400
    }

    static func read(for endpoint: BatchEndpoint) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try BatchEndpoint.readPrivate(endpoint.configPath + ".plan.json")
        let plan = try decoder.decode(Self.self, from: data)
        guard plan.permitsWork(at: .now) else { throw BatchWorker.Failure.unavailable }
        return plan
    }

    // A study retains its local-only boundary after a completed sparring game.
    func permits(_ item: LibraryGame) -> Bool {
        allowCompletedGames && item.game.positions.first?.reversibleCount == 0 &&
            !item.requiresLocalAnalysis && ["1-0", "0-1", "1/2-1/2"].contains(item.game.tags["Result"] ?? "")
    }
}
