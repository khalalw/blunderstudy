import Foundation

/// Observation at commitment. Legacy records have no context (unknown).
/// No board address, sensor samples, device name or game data is retained.
public struct TrainingContext: Codable, Equatable, Sendable {
    public enum Presentation: String, Codable, Sendable { case digital, physical, mixed }
    public enum Input: String, Codable, Sendable { case screen, chessnut }

    public let presentation: Presentation
    public let input: Input
    public let checkAlerts: Bool
    public let setupSeconds: Double
    public let decisionSeconds: Double
    public let handlingSeconds: Double
    public let copySeconds: Double
    public let interruptionSeconds: Double

    public init(presentation: Presentation, input: Input, checkAlerts: Bool,
                setupSeconds: Double = 0, decisionSeconds: Double = 0, handlingSeconds: Double = 0,
                copySeconds: Double = 0, interruptionSeconds: Double = 0) {
        self.presentation = presentation
        self.input = input
        self.checkAlerts = checkAlerts
        self.setupSeconds = max(0, setupSeconds)
        self.decisionSeconds = max(0, decisionSeconds)
        self.handlingSeconds = max(0, handlingSeconds)
        self.copySeconds = max(0, copySeconds)
        self.interruptionSeconds = max(0, interruptionSeconds)
    }
}
