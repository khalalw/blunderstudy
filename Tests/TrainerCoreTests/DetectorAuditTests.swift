#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

/// Offline developer run only. Never load an account, a practice record, the
/// played answer, the control labels or a reviewer's votes into the detector.
struct DetectorAuditTests {
    struct Case: Decodable, Sendable {
        let id: String
        let game: Int
        let ply: Int
    }

    struct Finding: Encodable {
        let id, run, prediction: String
        let review: MaterialReview
        let board: String
        let trials: Int
        let exclusions: [String]
        let defenseChecks: Int?
        let lesson: String?
        let retriedTimeout: Bool?
    }

    struct Timing: Encodable {
        let run: String
        let workers: Int
        let elapsedSeconds: Double
    }

    // Diagnostic only. Count the first unmet condition per rejected search.
    // The production probe alone decides whether the position qualifies.
    static func exclusion(_ trial: MaterialSearch, target: Int) -> String {
        let value = trial.assessment
        guard value.stable else { return "unstable" }
        guard trial.decisiveLoss else { return "loss not decisive" }
        guard trial.earlierBest.first == value.best else { return "different defenses" }
        guard value.playedLine.prefix(2).elementsEqual(trial.earlierPlayed.prefix(2)) else { return "different replies" }
        guard value.playedLine.count >= 6 && trial.earlierPlayed.count >= 6 else { return "short loss line" }
        guard value.playedLine[1].dropFirst(2).prefix(2) == squareName(target) else { return "other target" }
        return "unproven exchange or defense"
    }

    enum Invalid: Error { case input, changed, duplicate }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MATERIAL_AUDIT"] != nil))
    func screenCompletedGames() async throws {
        let env = ProcessInfo.processInfo.environment
        let version = try #require(Int(env["MATERIAL_VERSION"] ?? "2"))
        guard [MaterialReview.baselineVersion, MaterialReview.previousVersion, 13, 14, MaterialReview.version].contains(version)
        else { throw Invalid.input }
        let preview = version != MaterialReview.baselineVersion
        let mode: AttackCheck = preview ? (env["MATERIAL_RECHECK"] == "1" ? .recheck : .automatic) : .baseline
        let folder = URL(fileURLWithPath: try #require(env["MATERIAL_AUDIT"]), isDirectory: true)
        let executable = URL(fileURLWithPath: try #require(env["STOCKFISH_PATH"])).resolvingSymlinksInPath()
        let pgn = try Data(contentsOf: folder.appendingPathComponent("games.pgn"))
        let inputs = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        let cases = try JSONDecoder().decode([Case].self, from: inputs)
        let source = PGN.parse(pgn)
        guard source.errors.isEmpty, !cases.isEmpty, Set(cases.map(\.id)).count == cases.count,
              cases.allSatisfy({ source.games.indices.contains($0.game) && source.games[$0.game].moves.indices.contains($0.ply) })
        else { throw Invalid.input }
        let name = try await EngineProbe.check(executable)
        let limit = await LocalEngine.defaultWorkers
        let workers = max(1, min(Int(env["AUDIT_WORKERS"] ?? "") ?? 4, limit))
        let output = folder.appendingPathComponent("predictions")
        let files = FileManager.default
        guard !files.fileExists(atPath: output.path) else { throw Invalid.duplicate }
        try files.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let engine = try Data(contentsOf: executable, options: .mappedIfSafe)
        let signature = Data(SHA256.hash(data: engine)).base64EncodedString()
        let profile = AnalysisProfile(.standard)
        var manifest = [
            "engine": name, "executable": signature, "detector": String(version),
            "cases": Data(SHA256.hash(data: inputs)).base64EncodedString(),
            "games": Data(SHA256.hash(data: pgn)).base64EncodedString(),
            "nodes": String(profile.preset.nodes), "threads": String(profile.threads), "hashMB": String(profile.memory)
        ]
        if preview {
            let verified = await EndgameTables.shared.verified()
            manifest["tables"] = verified ? EndgameTables.catalog : "unavailable"
            manifest["retry"] = mode == .recheck ? "manual" : "off"
            manifest["defenseDiagnostic"] = version >= 15 ? "matchedCaptureAndAlternative" : "oneMatchedCapture"
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        let run = Data(SHA256.hash(data: data)).base64EncodedString()
        let fingerprint = try executable.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = fingerprint.fileSize, modified = fingerprint.contentModificationDate
        @Sendable func verify() throws {
            try Task.checkCancellation()
            let current = try executable.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard current.fileSize == size, current.contentModificationDate == modified else { throw Invalid.changed }
        }
        let start = ProcessInfo.processInfo.systemUptime
        try await withThrowingTaskGroup(of: Void.self) { group in
            for slot in 0..<workers {
                group.addTask(priority: .utility) {
                    let worker = EngineWorker(quality: .utility)
                    for i in stride(from: slot, to: cases.count, by: workers) {
                        try verify()
                        let entry = cases[i], ply = entry.ply
                        let game = source.games[entry.game]
                        let board = game.positions[ply], before = ply == 0 ? nil : game.positions[ply-1]
                        let probe = MaterialProbe(position: board, previous: before)
                        let tactics = TacticalLine(root: board, previous: before, previousMove: ply == 0 ? nil : game.moves[ply-1])
                        // A long offline run may be interrupted by load. Retry only a
                        // thrown timeout, once, with identical budgets and fresh state.
                        // Never retry a withheld finding or change the app's behavior.
                        var retried = false
                        let screen = try await { () async throws in
                            while true {
                                do {
                                    return try await EngineAnalysis.detectMaterial(executable: executable,
                                        initialFEN: game.positions[0].fen, prefix: game.moves.prefix(ply).map(\.uci),
                                        probe: probe, tactics: tactics, profile: profile,
                                        worker: retried ? EngineWorker(quality: .utility) : worker, attackCheck: mode,
                                        diagnoseDefense: preview, revision: version, verify: verify)
                                } catch EngineProbe.Failure.timedOut where !retried && preview {
                                    try verify()
                                    retried = true
                                }
                            }
                        }()
                        try verify()
                        let review = screen.preview ?? screen.baseline
                        guard review.detector == version else { throw Invalid.changed }
                        if version >= 13, review.example != nil {
                            let history = try LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply)))
                            guard review.validExample(history: history, previous: before,
                                                      originalTargets: probe.targets, primary: true) else {
                                throw Invalid.changed
                            }
                        }
                        let trials = screen.trials
                        let prediction = board.legalMoves.count < 2 ? "forced" : review.example != nil ? "positive" :
                            review.outcome == .uncertain ? "withheld" : "negative"
                        let exclusions = !preview && review.example == nil && probe.targets.count == 1 ?
                            trials.values.map { Self.exclusion($0, target: probe.targets[0]) }.sorted() : []
                        // Label the detector's own witness only after freezing its prediction.
                        // Never supply the played move or either ballot to the detector.
                        let lesson = preview ? (review.example ?? review.abandonedDefense).flatMap {
                            AttackLesson(position: board, previous: before, line: $0.neglect)?.kind.rawValue
                        } : nil
                        let finding = Finding(id: entry.id, run: run, prediction: prediction, review: review,
                            board: board.fen, trials: trials.count + screen.extraTrials, exclusions: exclusions,
                            defenseChecks: preview ? screen.defenseChecks : nil, lesson: lesson,
                            retriedTimeout: retried ? true : nil)
                        try JSONEncoder().encode(finding).write(to: output.appendingPathComponent("\(i).json"), options: .atomic)
                    }
                }
            }
            try await group.waitForAll()
        }
        let timing = Timing(run: run, workers: workers, elapsedSeconds: ProcessInfo.processInfo.systemUptime - start)
        let final = try Data(contentsOf: executable, options: .mappedIfSafe)
        guard Data(SHA256.hash(data: final)).base64EncodedString() == signature else { throw Invalid.changed }
        // Timing varies across repeat runs. Keep it out of the prediction evidence.
        try encoder.encode(timing).write(to: output.appendingPathComponent("timing.json"), options: .atomic)
        try data.write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
    }
}
#endif
