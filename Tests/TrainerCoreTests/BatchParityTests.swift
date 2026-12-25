#if os(macOS) && DEBUG
import CryptoKit
import Darwin
import Foundation
import Testing
@testable import TrainerCore

// Test runners do not have the app’s Info.plist. Only the explicit private
// diagnostics can opt into the same deployment as an existing signed build.
extension BatchEndpoint {
    static func diagnostic(file: String, environment: [String: String]) throws -> BatchEndpoint {
        guard let path = environment["BLUNDERSTUDY_WORKER_APP"] else { return try BatchEndpoint(file: file) }
        guard path.hasPrefix("/"), let app = Bundle(path: path),
              let slug = app.object(forInfoDictionaryKey: "PreviousWorker") as? String
        else { throw Failure.invalidApp }
        return try BatchEndpoint(file: file, previousDeployment: slug)
    }

    private enum Failure: Error { case invalidApp }
}

/// Explicit comparisons on only the bundled synthetic corpus. Both runs
/// require BLUNDERSTUDY_PARITY_SECONDS. The three-ply check can omit the receipt.
struct BatchParityTests {
    private enum Failure: Error {
        case settings, fixture, localEngine, interrupted, deadline, mismatch, receipt
    }

    private enum Mode: Sendable {
        case smoke, parity
        var decisions: Int { self == .smoke ? BatchParityReceipt.smokeCount : BatchParityReceipt.decisionCount }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLUNDERSTUDY_SYNTHETIC_SMOKE"] == "1" &&
                      ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil &&
                      ProcessInfo.processInfo.environment["BLUNDERSTUDY_WORKER_CONFIG"] != nil))
    func smokeFirstThreePlies() async throws {
        try await compare(.smoke)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLUNDERSTUDY_SYNTHETIC_PARITY"] == "1" &&
                      ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil &&
                      ProcessInfo.processInfo.environment["BLUNDERSTUDY_WORKER_CONFIG"] != nil))
    func compareEverySyntheticDecision() async throws {
        try await compare(.parity)
    }

    private func compare(_ mode: Mode) async throws {
        do {
            let run = try Run(mode: mode, environment: ProcessInfo.processInfo.environment)
            let receipt = try await withThrowingTaskGroup(of: BatchParityReceipt?.self) { group in
                group.addTask { try await run.compare() }
                group.addTask {
                    try await Task.sleep(until: run.deadline, clock: .continuous)
                    throw Failure.deadline
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw Failure.interrupted }
                return result
            }
            if let receipt { try run.publish(receipt) }
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            // File paths, engine output and per-position diagnostics stay private.
            throw Failure.interrupted
        }
    }

    private struct Run: Sendable {
        let mode: Mode
        let endpoint: BatchEndpoint
        let executable: URL
        let receiptPath: String?
        let limit: Int
        let deadline: ContinuousClock.Instant

        init(mode: Mode, environment: [String: String]) throws {
            guard (environment["BLUNDERSTUDY_SYNTHETIC_PARITY"] == "1") == (mode == .parity),
                  (environment["BLUNDERSTUDY_SYNTHETIC_SMOKE"] == "1") == (mode == .smoke),
                  let engine = environment["STOCKFISH_PATH"], engine.hasPrefix("/"),
                  let config = environment["BLUNDERSTUDY_WORKER_CONFIG"],
                  let seconds = environment["BLUNDERSTUDY_PARITY_SECONDS"].flatMap(Int.init),
                  BatchParityReceipt.timeLimits.contains(seconds) else { throw Failure.settings }
            self.mode = mode
            deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            limit = seconds
            receiptPath = environment["BLUNDERSTUDY_PARITY_RECEIPT"]
            if let receiptPath {
                try BatchEndpoint.validateLocation(receiptPath)
                var info = stat()
                guard lstat(receiptPath, &info) == -1, errno == ENOENT else { throw Failure.receipt }
            } else if mode == .parity { throw Failure.settings }
            executable = URL(fileURLWithPath: engine).resolvingSymlinksInPath()
            endpoint = try BatchEndpoint.diagnostic(file: config, environment: environment)
        }

        func check() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.deadline }
        }

        private func fixture() throws -> [Game] {
            guard let url = Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures")
            else { throw Failure.fixture }
            let bytes = try Data(contentsOf: url)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard digest == BatchParityReceipt.fixtureDigest else { throw Failure.fixture }
            let parsed = PGN.parse(bytes)
            guard parsed.errors.isEmpty, parsed.games.count == BatchParityReceipt.gameCount,
                  Set(parsed.games.map(\.id)).count == parsed.games.count,
                  parsed.games.reduce(0, { $0 + $1.moves.count }) == BatchParityReceipt.decisionCount
            else { throw Failure.fixture }
            return parsed.games
        }

        private func localDigest() throws -> String {
            guard FileManager.default.isExecutableFile(atPath: executable.path),
                  try executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw Failure.localEngine }
            let file = try FileHandle(forReadingFrom: executable)
            defer { try? file.close() }
            var hash = SHA256()
            while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                try check()
                hash.update(data: bytes)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }

        private func verifyLocalEngine() async throws {
            try check()
            let session = try UCISession(executable: executable, timeout: .seconds(15), quality: .utility)
            defer { session.close() }
            guard try await session.identify() == endpoint.engineName,
                  session.options.isSuperset(of: ["Threads", "Hash", "MultiPV", "UCI_ShowWDL"])
            else { throw Failure.localEngine }
            try session.verifyNetwork()
            try await session.quit()
        }

        func compare() async throws -> BatchParityReceipt? {
            try check()
            let games = try fixture()
            let digest = try localDigest()
            try await verifyLocalEngine()
            let local = EngineWorker(quality: .utility)
            let remote = EngineWorker(quality: .utility, batch: BatchWorker(endpoint))
            // Production checks each search, including deeper comparisons.
            let validate: @MainActor @Sendable () throws -> Void = { try check() }
            var localTime = Duration.zero, remoteTime = Duration.zero
            var decisions = 0, ungraded = 0, mismatches = 0, gradeDifferences = 0
            corpus: for game in games {
                for ply in game.moves.indices {
                    try check()
                    let item = LibraryGame(game: game, side: game.positions[ply].turn, imported: .distantPast)
                    guard let decision = Decision(.game(item.id, ply), library: [item]) else { throw Failure.fixture }
                    // Measure each worker serially, including startup and transport.
                    // The normal queue's automatic retry and fallback are bypassed.
                    let first = ContinuousClock.now
                    let a = try await EngineAnalysis.review(executable: executable, decision: decision,
                        profile: .init(.standard), worker: local) { try check() }
                    localTime += first.duration(to: .now)
                    try check()
                    try endpoint.validateForLaunch()
                    try check()
                    let second = ContinuousClock.now
                    let b = try await BatchWorker.$validateTicket.withValue(validate) {
                        try await EngineAnalysis.review(executable: executable, decision: decision,
                            profile: .init(.standard), worker: remote) { try check() }
                    }
                    remoteTime += second.duration(to: .now)
                    try check()
                    // Exercise the production validator without a library or persistent write.
                    for result in [a, b] {
                        var job = GameAnalysis(item)
                        try job.record(.init(assessment: result, engine: endpoint.engineName, checked: .now),
                                       at: ply, in: item, screening: true)
                    }
                    decisions += 1
                    if a.grade == nil { ungraded += 1 }
                    if a.grade != b.grade { gradeDifferences += 1 }
                    if a != b { mismatches += 1 }
                    if mode == .parity, decisions == 1 || decisions % 25 == 0 || (a != b && mismatches == 1) {
                        // Keep long runs observable without recording positions or engine output.
                        let status = "Synthetic progress · \(decisions)/\(mode.decisions) decisions · " +
                            "\(mismatches) assessment mismatches · \(gradeDifferences) grade differences\n"
                        FileHandle.standardError.write(Data(status.utf8))
                    }
                    if mode == .smoke, decisions == mode.decisions { break corpus }
                }
            }
            func seconds(_ duration: Duration) -> Double {
                let parts = duration.components
                return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            }
            let localSeconds = seconds(localTime), workerSeconds = seconds(remoteTime)
            let timings = String(format: "local %.2fs · worker %.2fs", localSeconds, workerSeconds)
            if mode == .smoke {
                print("Synthetic smoke · \(decisions) decisions · \(ungraded) ungraded · " +
                      "\(mismatches) assessment mismatches · \(gradeDifferences) grade differences · \(timings)")
            } else {
                print("Synthetic parity · \(games.count) games · \(decisions) decisions · \(ungraded) ungraded · " +
                      "\(mismatches) assessment mismatches · \(gradeDifferences) grade differences · \(timings)")
            }
            guard decisions == mode.decisions, mismatches == 0, gradeDifferences == 0 else { throw Failure.mismatch }
            guard try localDigest() == digest else { throw Failure.localEngine }
            try endpoint.validateForLaunch()
            try check()
            guard receiptPath != nil else { return nil }
            return BatchParityReceipt(configSHA256: endpoint.configSHA256, localEngineSHA256: digest,
                                      endpoint: endpoint, ungraded: ungraded, localSeconds: localSeconds,
                                      workerSeconds: workerSeconds, limitSeconds: limit, decisions: decisions)
        }

        func publish(_ receipt: BatchParityReceipt) throws {
            guard let receiptPath, receipt.decisions == mode.decisions else { throw Failure.receipt }
            let data = try JSONEncoder().encode(receipt)
            try BatchEndpoint.validateLocation(receiptPath)
            try check()
            let fd = open(receiptPath, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw Failure.receipt }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try file.write(contentsOf: data)
                try file.synchronize()
                try file.close()
                try check()
            } catch {
                _ = unlink(receiptPath)
                throw error
            }
        }
    }
}
#endif
