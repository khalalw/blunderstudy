import Foundation

/// Limits apply to individual searches. Grading continues to use the original
/// matched budgets and a single full-strength thread, independent of both profiles.
public struct AnalysisProfile: Codable, Hashable, Sendable {
    public enum Preset: String, Codable, CaseIterable, Sendable {
        case quick = "Quick", standard = "Standard", deep = "Deep", max = "Max"

        public var nodes: Int {
            switch self {
            case .quick: 40_000
            case .standard: 200_000
            case .deep: 800_000
            case .max: 2_000_000
            }
        }
    }

    public static var threadLimit: Int { min(16, max(1, ProcessInfo.processInfo.activeProcessorCount - 1)) }
    public static let memoryChoices = [16, 32, 64, 128, 256, 512]
    public var preset: Preset
    public var threads: Int
    public var memory: Int
    public var lines: Int

    public init(_ preset: Preset, interactive: Bool = false) {
        self.preset = preset
        let settings: (Int, Int) = switch preset {
        case .quick: (1, 16)
        case .standard: (1, 16)
        case .deep: (3, 128)
        case .max: (5, 256)
        }
        threads = min(Self.threadLimit, settings.0)
        memory = settings.1
        lines = interactive && preset != .quick ? 3 : 1
    }

    var valid: Bool {
        (1...Self.threadLimit).contains(threads) && Self.memoryChoices.contains(memory) && (1...5).contains(lines)
    }

    static func load(_ defaults: UserDefaults, key: String, interactive: Bool) -> Self {
        if let data = defaults.data(forKey: key), let profile = try? JSONDecoder().decode(Self.self, from: data),
           profile.valid, interactive || profile.lines == 1 { return profile }
        return Self(.standard, interactive: interactive)
    }

    func save(_ defaults: UserDefaults, key: String) {
        if valid { defaults.set(try? JSONEncoder().encode(self), forKey: key) }
    }
}

public struct CandidateLine: Sendable {
    public let depth: Int
    public let moves: [String]
    public let san: [String]
    /// Display score from White's perspective, including mate distances.
    public var score: String { evaluation.label }
    public let evaluation: WhiteEvaluation
}
