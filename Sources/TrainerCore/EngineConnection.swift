#if os(macOS)
import CryptoKit
import Foundation
import Observation
import Security

/// Discovery never runs a helper. Connection verifies the enclosing app first.
public enum IncludedStockfish {
    public static let url = locate(in: Bundle.main.bundleURL)
    private static let smallNetName = "stockfish-19-smallnet"

    static func locateSmallNet(in bundle: URL) -> URL? {
        locate(in: bundle, helper: smallNetName)
    }

    static func locate(in bundle: URL, helper: String = "stockfish") -> URL? {
        guard bundle.isFileURL, bundle.pathExtension == "app" else { return nil }
        let executable = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/\(helper)")
        guard executable.path == executable.resolvingSymlinksInPath().path,
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return executable
    }

    // Check the app's seal, including nested helpers, before an unattended
    // launch. Checking only the helper would also accept a replacement.
    static func verify(in bundle: URL) async throws {
        try Task.checkCancellation()
        var code: SecStaticCode?
        let checks = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckNestedCode))
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, checks, nil) == errSecSuccess
        else { throw EngineProbe.Failure.invalidFile }
        try Task.checkCancellation()
    }
}

/// A saved engine choice always takes precedence over the packaged default.
@MainActor @Observable
public final class EngineConnection {
    public let engine: LocalEngine
    public private(set) var checking = false
    public private(set) var message: String?
    public private(set) var remembered: Bool
    private var selectedIncluded = false
    public var usingIncluded: Bool { selectedIncluded && engine.url != nil }
    private let preferences: UserDefaults
    private let missCacheDirectory: URL?
    private let key = "trustedStockfishV1"
    private let optOut = "stockfish.disableIncluded"
    private var attempted = false

    private struct WorkerChoice: Codable, Equatable {
        let path: String
        let configSHA256: String
        let hostKeySHA256: String
        let plan: BatchPlan
        var enabled: Bool
        // Old choices authorize only completed-game screening.
        var publicPuzzles: Bool?
        // Earlier disclosures promised local drafts, opponent checks and reports.
        var bothSides: Bool?

        init(_ endpoint: BatchEndpoint, plan: BatchPlan, enabled: Bool, publicPuzzles: Bool = false) {
            path = endpoint.configPath
            configSHA256 = endpoint.configSHA256
            hostKeySHA256 = endpoint.hostKeySHA256
            self.plan = plan
            self.enabled = enabled
            bothSides = enabled ? true : nil
            self.publicPuzzles = enabled && publicPuzzles ? true : nil
        }
    }

    private let workerKey = "trustedCompletedGameWorkerV1"
    private var batch: (endpoint: BatchEndpoint, plan: BatchPlan)?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private var retrySeconds = 30
    private var selectionID = UUID()
    public private(set) var workerRemembered = false
    package private(set) var workerNeedsPermission = false
    public private(set) var publicPuzzles = false
    public var persistentPlan: Bool { batch?.plan.persistent == true }
    public var availableWorker: String? { batch?.endpoint.engineName }
    public var workerSlots: Int { batch?.endpoint.workers ?? 0 }
    public var workerSummary: String? {
        guard let (endpoint, plan) = batch else { return nil }
        let slots = endpoint.workers == 1 ? "1 slot" : "\(endpoint.workers) slots"
        let duration = plan.stopAt.map { "This launch, until \($0.formatted())." }
            ?? "Reconnects after restart or sleep until you switch to local."
        var summary = "\(endpoint.destination) · \(slots)\nAll eligible completed games, including future imports. \(duration)"
        if plan.hourlyUSDMills > 0 {
            let cost = String(format: "$%.2f", plan.reservedCents / 100)
            summary += " Estimated \(cost) \(plan.persistent == true ? "per day" : "for this window"). Host billing continues after analysis stops."
        }
        return summary
    }
    public private(set) var workerConfigurationError: String?

    public init(preferences: UserDefaults = .standard, arguments: [String] = [], missCacheDirectory: URL? = nil) {
        self.preferences = preferences
        self.missCacheDirectory = missCacheDirectory
        engine = LocalEngine(preferences: preferences)
        remembered = preferences.object(forKey: key) != nil
        do {
            let saved = preferences.data(forKey: workerKey).flatMap { try? JSONDecoder().decode(WorkerChoice.self, from: $0) }
            let selected = try BatchEndpoint.selected(arguments: arguments)
            if let endpoint = try selected ?? saved.map({ try BatchEndpoint(file: $0.path) }) {
                let plan = try BatchPlan.read(for: endpoint)
                var expected = WorkerChoice(endpoint, plan: plan, enabled: saved?.enabled == true,
                                            publicPuzzles: saved?.publicPuzzles == true)
                expected.bothSides = saved?.bothSides
                let matches = saved == expected
                guard selected != nil || matches else { throw BatchWorker.Failure.unavailable }
                batch = (endpoint, plan)
                workerRemembered = matches && saved?.enabled == true && saved?.bothSides == true &&
                    plan.persistent == true && remembered
                if matches, saved?.enabled == true, saved?.bothSides != true {
                    workerNeedsPermission = true
                    workerConfigurationError = "Review your worker to allow checks for both sides, drafts, reports and rechecks."
                }
                publicPuzzles = workerRemembered && saved?.publicPuzzles == true
            } else {
                batch = nil
            }
        } catch {
            batch = nil
            // Restoring an old file later must not silently restore consent.
            preferences.removeObject(forKey: workerKey)
            workerConfigurationError = "Using local analysis. Check the private worker configuration, dates and budget."
        }
        engine.workerStopped = { [weak self] retry in
            guard let self else { return }
            if retry {
                if self.engine.workerVerified > 0 || self.engine.workerPuzzlesReturned > 0 { self.retrySeconds = 30 }
                self.scheduleRetry()
            } else {
                self.disableWorker()
            }
        }
    }

    /// Preview a private destination without connecting or granting upload permission.
    /// Switch to local first so an active connection can never change underneath a job.
    public func selectWorker(configuration url: URL) {
        guard !checking, !engine.remoteScreening, !workerRemembered else { return }
        workerNeedsPermission = false
        do {
            guard url.isFileURL else { throw BatchWorker.Failure.unavailable }
            let endpoint = try BatchEndpoint(file: url.path)
            let plan = try BatchPlan.read(for: endpoint)
            // Only activation may persist a destination. Do not restore another
            // host's old reconnect or puzzle choice on the next launch.
            preferences.removeObject(forKey: workerKey)
            publicPuzzles = false
            batch = (endpoint, plan)
            workerConfigurationError = nil
        } catch {
            batch = nil
            workerConfigurationError = "Couldn’t load this worker. Check the private configuration, pinned key and plan."
        }
    }

    public func useWorkerForThisLaunch() async {
        guard !persistentPlan else { return }
        await activateWorker()
    }

    public func usePersistentWorker() async {
        guard persistentPlan, remembered else { return }
        await activateWorker()
    }

    /// Consent belongs to this pinned destination. Never broaden an old
    /// completed-game choice on upgrade or transfer it to a different host.
    public func setPublicPuzzles(_ enabled: Bool) {
        guard let (endpoint, plan) = batch, !checking, engine.remoteScreening || workerRemembered,
              enabled != publicPuzzles else { return }
        if workerRemembered {
            let choice = WorkerChoice(endpoint, plan: plan, enabled: true, publicPuzzles: enabled)
            guard let encoded = try? JSONEncoder().encode(choice) else { return }
            preferences.set(encoded, forKey: workerKey)
        }
        publicPuzzles = enabled
        engine.setPublicPuzzles(enabled)
    }

    private func disableWorker() {
        selectionID = UUID()
        retry?.cancel()
        retry = nil
        retrySeconds = 30
        workerRemembered = false
        if workerNeedsPermission {
            workerNeedsPermission = false
            workerConfigurationError = nil
        }
        publicPuzzles = false
        guard let (endpoint, plan) = batch, plan.persistent == true else {
            preferences.removeObject(forKey: workerKey)
            return
        }
        let choice = WorkerChoice(endpoint, plan: plan, enabled: false)
        preferences.set(try? JSONEncoder().encode(choice), forKey: workerKey)
    }

    // Only a transport interruption can schedule a retry. A changed engine,
    // rejected result or manual opt-out leaves pending work on the Mac.
    private func scheduleRetry() {
        guard workerRemembered else { return }
        retry?.cancel()
        let delay = retrySeconds
        retrySeconds = min(300, retrySeconds * 2)
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.workerRemembered, !Task.isCancelled else { return }
            await self.retryWorker()
        }
    }

    private func retryWorker() async {
        guard let (endpoint, plan) = batch, workerRemembered, !engine.remoteScreening,
              engine.url != nil, engine.automatic == AnalysisProfile(.standard) else { return }
        guard !engine.workerAsleep, !checking else { scheduleRetry(); return }
        let selection = selectionID
        do {
            // Probe without a position. Do not invalidate local reservations
            // until a verified worker can accept work again.
            guard try BatchPlan.read(for: endpoint) == plan else { throw BatchWorker.Failure.unavailable }
            let worker = BatchWorker(endpoint)
            try await worker.checkConnection()
            try Task.checkCancellation()
            guard selection == selectionID, workerRemembered, !engine.remoteScreening else { return }
            guard !engine.workerAsleep, !checking else { scheduleRetry(); return }
            await usePersistentWorker()
        } catch {
            guard selection == selectionID, !Task.isCancelled, !engine.remoteScreening else { return }
            if let failure = error as? EngineProbe.Failure, failure == .disconnected || failure == .timedOut {
                scheduleRetry()
            } else {
                disableWorker()
                workerConfigurationError = "Using local analysis. Check the worker and its settings."
            }
        }
    }

    private func activateWorker() async {
        guard let (endpoint, plan) = batch, !checking, !engine.remoteScreening,
              let file = engine.url, let epoch = engine.backgroundSession else { return }
        let selection = selectionID
        checking = true
        defer { checking = false }
        do {
            let digest = try await Receipt.fingerprint(file).map { String(format: "%02x", $0) }.joined()
            try Task.checkCancellation()
            guard selection == selectionID else { return }
            let data = try BatchEndpoint.readPrivate(endpoint.configPath + ".parity.json")
            let receipt = try JSONDecoder().decode(BatchParityReceipt.self, from: data)
            try endpoint.validateForLaunch()
            guard receipt.matches(configSHA256: endpoint.configSHA256, localEngineSHA256: digest, endpoint: endpoint),
                  engine.backgroundSession == epoch, engine.name == endpoint.engineName,
                  engine.automatic == receipt.profile, try BatchPlan.read(for: endpoint) == plan else {
                throw BatchWorker.Failure.unavailable
            }
            if plan.persistent == true {
                let choice = WorkerChoice(endpoint, plan: plan, enabled: true, publicPuzzles: publicPuzzles)
                preferences.set(try JSONEncoder().encode(choice), forKey: workerKey)
                workerRemembered = true
            }
            retry = nil
            workerNeedsPermission = false
            workerConfigurationError = nil
            engine.useBatchWorker(BatchWorker(endpoint), plan: plan, publicPuzzles: publicPuzzles)
        } catch is CancellationError {
            return
        } catch {
            if workerRemembered { disableWorker() }
            workerConfigurationError = "Using local analysis. Check the engine comparison, Standard settings and worker plan."
        }
    }

    private struct Receipt: Codable {
        let selection: String
        let resolved: String
        let digest: Data

        nonisolated static func fingerprint(_ file: URL) async throws -> Data {
            guard file.isFileURL, FileManager.default.isExecutableFile(atPath: file.path),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw EngineProbe.Failure.invalidFile }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            return Data(hash.finalize())
        }
    }

    public func restore() async {
        await restore(in: Bundle.main.bundleURL)
    }

    package func restore(in bundle: URL) async {
        await restore(included: IncludedStockfish.locate(in: bundle), packaged: AppPaths.includesEngines(in: bundle),
                      smallNet: IncludedStockfish.locateSmallNet(in: bundle)) {
            try await IncludedStockfish.verify(in: bundle)
        }
    }

    func restore(included: URL?, packaged: Bool = false, smallNet: URL? = nil,
                 verifyBundle: () async throws -> Void) async {
        guard !attempted, !Task.isCancelled else { return }
        attempted = true
        checking = true
        do {
            if remembered {
                guard let data = preferences.data(forKey: key) else { throw EngineProbe.Failure.invalidFile }
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                let file = URL(fileURLWithPath: receipt.selection).resolvingSymlinksInPath()
                guard file.path == receipt.resolved else { throw EngineProbe.Failure.invalidFile }
                try await engine.connectResolved(file) {
                    guard try await Receipt.fingerprint(file) == receipt.digest else {
                        throw EngineProbe.Failure.invalidFile
                    }
                }
                engine.misses = PracticeMissCache(directory: missCacheDirectory, digest: receipt.digest)
            } else if (packaged || included != nil), !preferences.bool(forKey: optOut) {
                try await connectIncluded(included, verifyBundle: verifyBundle)
            }
            await connectSmallNet(smallNet, verifyBundle: verifyBundle)
        } catch {
            if !Task.isCancelled {
                message = remembered
                    ? "Couldn’t verify the saved copy of Stockfish. Choose it again to reconnect."
                    : Self.includedFailure
            }
        }
        checking = false
        if workerRemembered, engine.url != nil, !Task.isCancelled { await usePersistentWorker() }
        if Task.isCancelled { attempted = false }
    }

    private static let includedFailure = "Couldn’t verify the included Stockfish. Reinstall Blunderstudy or choose another copy."

    // Switching back to the packaged default follows app updates. Only an
    // explicitly trusted executable should pin a path and enable worker consent.
    package func useIncluded() async {
        await useIncluded(IncludedStockfish.url, smallNet: IncludedStockfish.locateSmallNet(in: Bundle.main.bundleURL)) {
            try await IncludedStockfish.verify(in: Bundle.main.bundleURL)
        }
    }

    func useIncluded(_ file: URL?, smallNet: URL? = nil, verifyBundle: () async throws -> Void) async {
        guard !checking else { return }
        attempted = true
        checking = true
        defer { checking = false }
        do {
            try await connectIncluded(file, verifyBundle: verifyBundle)
            if workerRemembered { disableWorker() }
            preferences.removeObject(forKey: key)
            preferences.removeObject(forKey: optOut)
            remembered = false
            message = nil
            await connectSmallNet(smallNet, verifyBundle: verifyBundle)
        } catch {
            if !Task.isCancelled { message = Self.includedFailure }
        }
    }

    private func connectIncluded(_ file: URL?, verifyBundle: () async throws -> Void) async throws {
        guard let file else { throw EngineProbe.Failure.invalidFile }
        var digest: Data?
        try await engine.connectResolved(file) {
            try await verifyBundle()
            digest = try await Receipt.fingerprint(file)
        }
        engine.misses = PracticeMissCache(directory: missCacheDirectory, digest: digest)
        selectedIncluded = true
    }

    // A missing or incompatible accelerator leaves the trusted primary engine in place.
    private func connectSmallNet(_ file: URL?, verifyBundle: () async throws -> Void) async {
        guard let file, engine.url != nil, !Task.isCancelled else { return }
        try? await engine.connectSmallNet(file) {
            try await verifyBundle()
            let digest = try await Receipt.fingerprint(file)
            return PracticeMissCache(directory: missCacheDirectory, digest: digest)
        }
    }

    public func approve(_ selection: URL, resolved file: URL, remember: Bool) async {
        guard !checking else { return }
        attempted = true
        checking = true
        message = nil
        defer { checking = false }
        do {
            var receipt: Receipt?
            try await engine.connectResolved(file) {
                guard selection.resolvingSymlinksInPath() == file else { throw EngineProbe.Failure.invalidFile }
                if remember {
                    let digest = try await Receipt.fingerprint(file)
                    receipt = Receipt(selection: selection.path, resolved: file.path, digest: digest)
                }
            }
            if workerRemembered { disableWorker() }
            if let receipt {
                engine.misses = PracticeMissCache(directory: missCacheDirectory, digest: receipt.digest)
            }
            preferences.set(try receipt.map { try JSONEncoder().encode($0) }, forKey: key)
            remembered = remember
            selectedIncluded = false
            if remember { preferences.removeObject(forKey: optOut) }
            await connectSmallNet(IncludedStockfish.locateSmallNet(in: Bundle.main.bundleURL)) {
                try await IncludedStockfish.verify(in: Bundle.main.bundleURL)
            }
        } catch {
            message = Task.isCancelled ? "Check canceled." : error.localizedDescription
        }
    }

    public func disconnect() {
        attempted = true
        engine.disconnect()
        disableWorker()
        preferences.removeObject(forKey: workerKey)
        preferences.set(true, forKey: optOut)
        preferences.removeObject(forKey: key)
        selectedIncluded = false
        remembered = false
        message = nil
    }
}
#endif
