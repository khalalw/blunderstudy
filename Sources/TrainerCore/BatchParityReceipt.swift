#if os(macOS)
/// A completed connection check or full synthetic audit. Both bind the
/// configuration, server pin, search settings and two engine binaries.
struct BatchParityReceipt: Codable, Sendable, Equatable {
    static let fixtureDigest = "23effe017b47910e82641231c02180dd3436e9d4ae569b502d8a0401a8abf0ed"
    static let smokeCount = 3
    static let gameCount = 100
    static let decisionCount = 4200
    static let timeLimits = 1...604800

    let schemaVersion: Int
    let fixtureSHA256: String
    let games: Int
    let decisions: Int
    let ungraded: Int
    let mismatches: Int
    let detectorVersion: Int
    let configSHA256: String
    let hostKeySHA256: String
    let localEngineSHA256: String
    let engineName: String
    let engineSHA256: String
    let network: String
    let profile: AnalysisProfile
    let showWDL: Bool
    let clearState: Bool
    let discoveryNodes: [Int]
    let comparisonBudgets: [Int]
    let deeperDiscoveryNodes: [Int]
    let deeperComparisonBudgets: [Int]
    let localSeconds: Double
    let workerSeconds: Double
    let limitSeconds: Int

    init(configSHA256: String, localEngineSHA256: String, endpoint: BatchEndpoint,
         ungraded: Int, localSeconds: Double, workerSeconds: Double, limitSeconds: Int,
         decisions: Int = BatchParityReceipt.decisionCount) {
        schemaVersion = 1
        fixtureSHA256 = Self.fixtureDigest
        games = decisions == Self.smokeCount ? 1 : Self.gameCount
        self.decisions = decisions
        self.ungraded = ungraded
        mismatches = 0
        detectorVersion = MaterialReview.version
        self.configSHA256 = configSHA256
        hostKeySHA256 = endpoint.hostKeySHA256
        self.localEngineSHA256 = localEngineSHA256
        engineName = endpoint.engineName
        engineSHA256 = endpoint.engineSHA256
        network = BatchWorker.network
        profile = AnalysisProfile(.standard)
        showWDL = true
        clearState = true
        let nodes = profile.preset.nodes
        discoveryNodes = [nodes / 10, nodes]
        comparisonBudgets = [nodes, 3 * nodes]
        deeperDiscoveryNodes = [nodes, 3 * nodes]
        deeperComparisonBudgets = [3 * nodes, 6 * nodes]
        self.localSeconds = localSeconds
        self.workerSeconds = workerSeconds
        self.limitSeconds = limitSeconds
    }

    func matches(configSHA256: String, localEngineSHA256: String, endpoint: BatchEndpoint) -> Bool {
        guard configSHA256 == endpoint.configSHA256,
              localEngineSHA256.utf8.count == 64,
              localEngineSHA256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              decisions == Self.smokeCount || decisions == Self.decisionCount,
              (0...decisions).contains(ungraded), Self.timeLimits.contains(limitSeconds),
              localSeconds > 0, workerSeconds > 0, localSeconds + workerSeconds <= Double(limitSeconds)
        else { return false }
        return self == Self(configSHA256: configSHA256, localEngineSHA256: localEngineSHA256,
                            endpoint: endpoint, ungraded: ungraded, localSeconds: localSeconds,
                            workerSeconds: workerSeconds, limitSeconds: limitSeconds, decisions: decisions)
    }
}
#endif
