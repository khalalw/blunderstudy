import Foundation
#if os(macOS)
import CryptoKit
#endif
import Testing
@testable import TrainerCore

struct BatchEndpointTests {
    private let option = "--completed-game-worker"
    private let consent = "--allow-completed-game-upload"
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("Worker test \(UUID().uuidString)")
    private var file: URL { folder.appendingPathComponent("worker.json") }
    private var key: URL { folder.appendingPathComponent("private identity") }
    private var pins: URL { folder.appendingPathComponent("pinned keys") }
    private var args: [String] { ["Trainer", option, file.path, consent] }
    private let digest = String(repeating: "Ab", count: 32)

    private func write(_ bytes: Data, to url: URL, mode: Int = 0o600) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func fixture(host: String = "100.64.0.5", port: Int = 2222, pin: UInt8 = 0x42,
                         fields: [String: Any] = [:], legacy: Bool = false) throws {
        var data: [String: Any] = ["host": host, "port": port, "identityFile": key.path,
            "knownHostsFile": pins.path, "engineName": "Stockfish 19", "engineSHA256": digest, "workers": 2]
        if !legacy { data["deployment"] = "blunderstudy" }
        data.merge(fields) { _, new in new }
        try write(JSONSerialization.data(withJSONObject: data), to: file)
        try write(Data("test-only placeholder".utf8), to: key, mode: 0o400)
        let name = port == 22 ? host : "[\(host)]:\(port)"
        var wire = Data([0, 0, 0, 11])
        wire.append(contentsOf: "ssh-ed25519".utf8)
        wire.append(contentsOf: [0, 0, 0, 32])
        wire.append(Data(repeating: pin, count: 32))
        try write(Data("\(name) ssh-ed25519 \(wire.base64EncodedString()) fixture\n".utf8), to: pins)
    }

    @Test func consentAndConfigAreBothRequiredOnce() throws {
        #expect(try BatchEndpoint.selected(arguments: []) == nil)
        #expect(try BatchEndpoint.selected(arguments: ["Trainer", "-AppleLanguages", "(fr)"]) == nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture()
        for invalid in [[consent], [option, file.path], [option, consent], [consent, option],
                        [option, "worker.json", consent], args + [consent], args + [option, file.path],
                        [option + "=" + file.path, consent], args + [consent + "=no"]] {
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: invalid) }
        }
    }

    @Test func fixedCommandWithPrivateFilesAndNoInteractiveFallback() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(fields: ["deployment": "blunderstudy"])
        let selected = try BatchEndpoint.selected(arguments: args)
        let endpoint = try #require(selected)
        try endpoint.validateForLaunch()
        #expect(endpoint.engineName == "Stockfish 19" && endpoint.workers == 2)
        #expect(endpoint.engineSHA256 == digest.lowercased())
        let ssh = endpoint.sshArguments
        #expect(Array(ssh.prefix(2)) == ["-F", "/dev/null"])
        #expect(Array(ssh.suffix(4)) == ["-p", "2222", "blunderstudy@100.64.0.5", "blunderstudy-worker-v1"])
        for value in ["-4", "-T", "-a", "-x", "BatchMode=yes", "ClearAllForwardings=yes",
                      "IdentityAgent=none", "IdentitiesOnly=yes", "PreferredAuthentications=publickey",
                      "StrictHostKeyChecking=yes", "HostKeyAlgorithms=ssh-ed25519", "UpdateHostKeys=no",
                      "GlobalKnownHostsFile=/dev/null", "UserKnownHostsFile=\"\(pins.path)\"",
                      "IdentityFile=\"\(key.path)\""] {
            #expect(ssh.contains(value))
        }
        #expect(try BatchEndpoint.selected(arguments: [consent, option, file.path]) == endpoint)
        #expect(try BatchEndpoint.selected(arguments: []) == nil)
    }

    @Test func existingSevenFieldConfigurationPinsItsOriginalDeployment() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(legacy: true)
        #expect(throws: (any Error).self) { try BatchEndpoint(file: file.path, previousDeployment: nil) }
        for invalid in ["", "-option", "args here", "a;cmd", "a\n", "Ü", String(repeating: "a", count: 32)] {
            #expect(throws: (any Error).self) { try BatchEndpoint(file: file.path, previousDeployment: invalid) }
        }
        let original = try BatchEndpoint(file: file.path, previousDeployment: "pilot-lab")
        #expect(Array(original.sshArguments.suffix(2)) == ["pilotlab@100.64.0.5", "pilot-lab-worker-v1"])
        #expect(original.workerCommand == original.sshArguments.last)
        try original.validateForLaunch()

        try fixture(fields: ["deployment": "blunderstudy"])
        let current = try BatchEndpoint(file: file.path, previousDeployment: "pilot-lab")
        #expect(try current == BatchEndpoint(file: file.path))
        #expect(current.workerCommand == current.sshArguments.last)
        #expect(current.workerCommand != original.workerCommand)
        #expect(throws: (any Error).self) { try original.validateForLaunch() }
        #if os(macOS)
        #expect(current.configSHA256 != original.configSHA256)
        #endif
    }

    #if os(macOS) && DEBUG
    @Test func privateDiagnosticsUseTheSelectedAppWithoutChangingNormalBuilds() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(legacy: true)
        let app = folder.appendingPathComponent("Example.app")
        let info = ["CFBundleIdentifier": "local.example.mac", "PreviousWorker": "pilot-lab"]
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try write(PropertyListEncoder().encode(info), to: app.appendingPathComponent("Contents/Info.plist"))
        let env = ["BLUNDERSTUDY_WORKER_APP": app.path]
        let old = try BatchEndpoint.diagnostic(file: file.path, environment: env)
        #expect(old.workerCommand == "pilot-lab-worker-v1")
        #expect(throws: (any Error).self) { try BatchEndpoint.diagnostic(file: file.path, environment: [:]) }
        try fixture()
        #expect(try BatchEndpoint.diagnostic(file: file.path, environment: env) == BatchEndpoint(file: file.path))
    }
    #endif

    @Test func exactPrivateIPv4AndPortOnly() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for host in ["10.0.0.8", "172.16.1.4", "172.31.2.9", "192.168.5.9", "100.127.255.254"] {
            try fixture(host: host, port: 22, fields: ["workers": 24])
            #expect(try BatchEndpoint.selected(arguments: args)?.workers == 24)
        }
        for host in ["127.0.0.1", "::1", "localhost", "0.0.0.0", "8.8.8.8", "169.254.1.1",
                     "100.63.1.1", "100.128.1.1", "172.15.1.1", "172.32.1.1", "192.169.1.1",
                     "010.0.0.1", "10.0.0.256", "10.1", "10.0.0.1 -oProxyCommand=bad"] {
            try fixture(host: host)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        }
    }

    @Test func malformedOrUnexpectedConfigurationIsRejected() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let invalid: [[String: Any]] = [
            ["deployment": NSNull()], ["deployment": "other"], ["deployment": true],
            ["deployment": "blunderstudy", "command": "unexpected"],
            ["port": 0], ["port": 65536], ["workers": 0], ["workers": 25], ["workers": true],
            ["engineSHA256": "1234"], ["engineSHA256": String(repeating: "z", count: 64)],
            ["engineName": ""], ["engineName": "Stockfish\nquit"], ["command": "unexpected"],
            ["engineName": "StockfishX"], ["engineName": "Stockfish " + String(repeating: "x", count: 91)],
            ["identityFile": pins.path], ["knownHostsFile": "relative"]
        ]
        for fields in invalid {
            try fixture(fields: fields)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        }
        try fixture()
        var duplicate = try Data(contentsOf: file)
        duplicate.insert(contentsOf: #""workers":4,"#.utf8, at: 1)
        try write(duplicate, to: file)
        #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
    }

    @Test func recheckPinsConfigurationAndFileIdentityBeforeEachLaunch() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(pin: 0x41)
        let otherPin = try Data(contentsOf: pins)
        try fixture()
        let config = try Data(contentsOf: file)
        let original = try Data(contentsOf: pins)
        let selected = try BatchEndpoint.selected(arguments: args)
        let endpoint = try #require(selected)
        try endpoint.validateForLaunch()
        try write(otherPin, to: pins)
        #expect(try BatchEndpoint.selected(arguments: args) != nil)
        #expect(throws: (any Error).self) { try endpoint.validateForLaunch() }
        try write(original, to: pins)
        try endpoint.validateForLaunch()
        try write(config + Data("\n".utf8), to: file)
        #expect(throws: (any Error).self) { try endpoint.validateForLaunch() }
        try write(config, to: file)
        try endpoint.validateForLaunch()
        try write(Data("test-only placeholder".utf8), to: key)
        #expect(throws: (any Error).self) { try endpoint.validateForLaunch() }
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
    }

    @Test func rejectIncorrectPinsAndMultipleTrustedKeys() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture()
        let line = try String(contentsOf: pins, encoding: .utf8)
        let host = "[100.64.0.5]:2222"
        for bad in ["*", "100.64.0.5", "[100.64.0.5]:22", "[100.64.0.6]:2222", host + ",*"] {
            try write(Data(line.replacingOccurrences(of: host, with: bad).utf8), to: pins)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        }
        for bad in [line + line, line.replacingOccurrences(of: "ssh-ed25519", with: "ssh-rsa"),
                    "\(host) ssh-ed25519 AAAA", "\(host) ssh-ed25519 ??", ""] {
            try write(Data(bad.utf8), to: pins)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        }
    }

    @Test func privateRegularFilesAndLiteralPathsOnly() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let fs = FileManager.default
        try fixture()
        for url in [file, key, pins] {
            try fs.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
            try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let original = url.appendingPathExtension("original")
            try fs.moveItem(at: url, to: original)
            try fs.createSymbolicLink(at: url, withDestinationURL: original)
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
            try fs.removeItem(at: url)
            try fs.moveItem(at: original, to: url)
        }
        for name in ["%h", "\u{24}{HOME}", "quoted\"name", "config\nHost", "escape\\path"] {
            let alternate = folder.appendingPathComponent(name)
            try write(Data("placeholder".utf8), to: alternate)
            try fixture(fields: ["identityFile": alternate.path])
            #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        }
    }

    @Test func ancestorsMustRemainTrustedWhenSSHReopensFiles() throws {
        let fs = FileManager.default
        defer { try? fs.removeItem(at: folder) }
        let parent = folder.appendingPathComponent("keys")
        let child = parent.appendingPathComponent("private")
        let identity = child.appendingPathComponent("worker")
        try fs.createDirectory(at: child, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try write(Data("placeholder".utf8), to: identity)
        try fixture(fields: ["identityFile": identity.path])
        let selected = try BatchEndpoint.selected(arguments: args)
        let endpoint = try #require(selected)
        try endpoint.validateForLaunch()
        try fs.setAttributes([.posixPermissions: 0o770], ofItemAtPath: parent.path)
        #expect(throws: (any Error).self) { try endpoint.validateForLaunch() }
        #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
        try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        let original = folder.appendingPathComponent("original")
        try fs.moveItem(at: parent, to: original)
        try fs.createSymbolicLink(at: parent, withDestinationURL: original)
        #expect(throws: (any Error).self) { try endpoint.validateForLaunch() }
        #expect(throws: (any Error).self) { try BatchEndpoint.selected(arguments: args) }
    }

    @Test func privateTemporarySubdirectoryIsSupported() throws {
        let fs = FileManager.default
        let child = URL(fileURLWithPath: "/tmp").appendingPathComponent("worker-\(UUID().uuidString)")
        try fs.createDirectory(at: child, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: child) }
        try BatchEndpoint.validateLocation(child.appendingPathComponent("worker.json").path)
        try BatchEndpoint.validateLocation(child.resolvingSymlinksInPath().appendingPathComponent("worker.json").path)
        #expect(throws: (any Error).self) { try BatchEndpoint.validateLocation("/tmp/worker.json") }
    }

    #if os(macOS)
    private let localDigest = String(repeating: "8d", count: 32)

    private func selected() throws -> BatchEndpoint {
        let endpoint = try BatchEndpoint.selected(arguments: args)
        return try #require(endpoint)
    }

    private func receipt(for endpoint: BatchEndpoint) -> BatchParityReceipt {
        BatchParityReceipt(configSHA256: endpoint.configSHA256, localEngineSHA256: localDigest,
                           endpoint: endpoint, ungraded: 183, localSeconds: 400, workerSeconds: 220,
                           limitSeconds: 900)
    }

    @Test func privateReceiptBindsHostAndBothEnginesWithoutIdentityData() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(pin: 0x41)
        let otherPin = try Data(contentsOf: pins)
        try fixture()
        let endpoint = try selected()
        let proof = receipt(for: endpoint)
        let sidecar = file.appendingPathExtension("parity.json")
        try write(JSONEncoder().encode(proof), to: sidecar)
        let bytes = try BatchEndpoint.readPrivate(endpoint.configPath + ".parity.json")
        let saved = try JSONDecoder().decode(BatchParityReceipt.self, from: bytes)
        #expect(saved == proof && saved.games == 100 && saved.decisions == 4200 && saved.ungraded == 183)
        let object = try JSONSerialization.jsonObject(with: bytes)
        let fields = try #require(object as? [String: Any])
        let strings = fields.values.compactMap { $0 as? String }
        #expect(strings.allSatisfy { !$0.contains(folder.path) && !$0.contains("100.64.0.5") })
        let config = endpoint.configSHA256
        #expect(saved.matches(configSHA256: config, localEngineSHA256: localDigest, endpoint: endpoint))
        #expect(!saved.matches(configSHA256: config, localEngineSHA256: endpoint.engineSHA256, endpoint: endpoint))
        #expect(!saved.matches(configSHA256: localDigest, localEngineSHA256: localDigest, endpoint: endpoint))

        // A new launch may have a new client credential. The server key and
        // configuration must still match the successful comparison.
        try write(Data("replacement placeholder".utf8), to: key)
        let renewed = try selected()
        #expect(saved.matches(configSHA256: config, localEngineSHA256: localDigest, endpoint: renewed))
        try write(otherPin, to: pins)
        let replaced = try selected()
        #expect(config == replaced.configSHA256 && endpoint.hostKeySHA256 != replaced.hostKeySHA256)
        #expect(!saved.matches(configSHA256: config, localEngineSHA256: localDigest, endpoint: replaced))
    }

    @Test func shortCheckRequiresAllThreeAndTheSameSetup() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture()
        let endpoint = try selected()
        let config = endpoint.configSHA256
        let proof = BatchParityReceipt(configSHA256: config, localEngineSHA256: localDigest,
            endpoint: endpoint, ungraded: 1, localSeconds: 10, workerSeconds: 5, limitSeconds: 300, decisions: 3)
        #expect(proof.games == 1 && proof.decisions == 3 && proof.mismatches == 0)
        #expect(proof.matches(configSHA256: config, localEngineSHA256: localDigest, endpoint: endpoint))
        #expect(!proof.matches(configSHA256: config, localEngineSHA256: digest, endpoint: endpoint))
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(proof))
        let fields = try #require(object as? [String: Any])
        for (field, value) in [("decisions", -1), ("decisions", 2), ("decisions", 4),
                               ("decisions", 4200), ("games", 100), ("ungraded", 4), ("mismatches", 1)] {
            var altered = fields
            altered[field] = value
            let data = try JSONSerialization.data(withJSONObject: altered)
            let saved = try JSONDecoder().decode(BatchParityReceipt.self, from: data)
            #expect(!saved.matches(configSHA256: config, localEngineSHA256: localDigest, endpoint: endpoint))
        }
    }

    @Test func receiptRejectsPartialRunsAndChangedPolicy() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture()
        let endpoint = try selected()
        let proof = receipt(for: endpoint)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(proof))
        let fields = try #require(object as? [String: Any])
        var profile = try #require(fields["profile"] as? [String: Any])
        profile["threads"] = 2
        let changes: [String: Any] = [
            "schemaVersion": 0, "fixtureSHA256": localDigest, "games": 99, "decisions": 4199,
            "ungraded": 4201, "mismatches": 1, "detectorVersion": MaterialReview.version + 1,
            "configSHA256": localDigest, "hostKeySHA256": localDigest, "localEngineSHA256": digest,
            "engineName": "Stockfish 18", "engineSHA256": localDigest, "network": "different.nnue",
            "profile": profile, "showWDL": false, "clearState": false, "discoveryNodes": [100],
            "comparisonBudgets": [200_000], "deeperDiscoveryNodes": [], "deeperComparisonBudgets": [],
            "localSeconds": 0, "workerSeconds": -1, "limitSeconds": 619
        ]
        #expect(Set(changes.keys) == Set(fields.keys))
        for (field, value) in changes {
            var altered = fields
            altered[field] = value
            let bytes = try JSONSerialization.data(withJSONObject: altered)
            let saved = try JSONDecoder().decode(BatchParityReceipt.self, from: bytes)
            #expect(!saved.matches(configSHA256: endpoint.configSHA256, localEngineSHA256: localDigest,
                                   endpoint: endpoint), "Should reject changed \(field)")
        }
    }

    private func writePlan(_ plan: BatchPlan) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try write(encoder.encode(plan), to: file.appendingPathExtension("plan.json"))
    }

    @MainActor @Test func choosePrivateWorkerPreviewsWithoutEnablingUploads() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let connection = EngineConnection(preferences: defaults)
        try fixture(host: "192.168.5.9", port: 22)
        connection.selectWorker(configuration: file)
        #expect(connection.availableWorker == nil && connection.workerConfigurationError != nil)
        try writePlan(BatchPlan(startedAt: .now, stopAt: nil, hourlyUSDMills: 0,
                                budgetUSDCents: 0, allowCompletedGames: true, persistent: true))
        connection.selectWorker(configuration: file)
        #expect(connection.workerConfigurationError == nil && connection.persistentPlan)
        #expect(connection.workerSlots == 2)
        let summary = try #require(connection.workerSummary)
        #expect(summary.contains("192.168.5.9:22") && !summary.contains("$"))
        #expect(EngineConnection(preferences: defaults, arguments: args).workerSummary == summary)
        connection.setPublicPuzzles(true)
        #expect(!connection.publicPuzzles && !connection.engine.remoteScreening && !connection.workerRemembered)
        #expect(EngineConnection(preferences: defaults).availableWorker == nil)

        try fixture(host: "172.16.1.4")
        try writePlan(BatchPlan(startedAt: .now, stopAt: Date.now.addingTimeInterval(3600),
                                hourlyUSDMills: 52, budgetUSDCents: 6, allowCompletedGames: true))
        connection.selectWorker(configuration: file)
        #expect(connection.workerSummary?.contains("172.16.1.4:2222") == true)
        #expect(connection.workerSummary?.contains("$0.06") == true)
        #expect(!connection.persistentPlan && !connection.engine.remoteScreening)
        try fixture(host: "203.0.113.10")
        connection.selectWorker(configuration: file)
        let error = try #require(connection.workerConfigurationError)
        #expect(!error.contains(folder.path) && !error.contains("203.0.113.10"))
        #expect(connection.availableWorker == nil)
    }

    // The endpoint tests only need the UCI setup handshake. CI can exercise
    // consent without an installed engine. No game or search is sent.
    private func localProbe() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["STOCKFISH_PATH"] { return URL(fileURLWithPath: path) }
        let executable = folder.appendingPathComponent("probe")
        let script = """
        #!/bin/sh
        while IFS= read -r command; do
            case "$command" in
                uci) echo 'id name Stockfish 19'; echo uciok ;;
                isready) echo readyok ;;
                'go infinite') echo 'info depth 1' ;;
                stop) echo 'bestmove e2e4' ;;
                quit) exit 0 ;;
            esac
        done
        """
        try write(Data(script.utf8), to: executable, mode: 0o700)
        return executable
    }

    @MainActor @Test func sleepingEndsTemporaryPuzzleConsentBeforeHostChange() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let connection = try await configured(defaults, remember: false)
        defer { connection.disconnect() }
        try writePlan(BatchPlan(startedAt: .now, stopAt: Date.now.addingTimeInterval(600),
                                hourlyUSDMills: 0, budgetUSDCents: 0, allowCompletedGames: true))
        connection.selectWorker(configuration: file)
        await connection.useWorkerForThisLaunch()
        connection.setPublicPuzzles(true)
        try #require(connection.engine.remotePuzzles)
        connection.engine.updatePool(hold: .sleeping, reduced: false)
        connection.engine.updatePool(hold: nil, reduced: false)
        #expect(!connection.publicPuzzles && !connection.engine.remoteScreening)
        try fixture(host: "192.168.5.9", port: 22)
        try writeTestReceipt(binary: #require(connection.engine.url))
        connection.selectWorker(configuration: file)
        await connection.useWorkerForThisLaunch()
        #expect(connection.engine.remoteScreening && !connection.engine.remotePuzzles)
    }

    @MainActor @Test
    func settingsCannotRetargetAnActiveWorkerOrTransferConsent() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let connection = try await configured(defaults, remember: true)
        defer { connection.disconnect() }
        connection.selectWorker(configuration: file)
        await connection.usePersistentWorker()
        try #require(connection.engine.remoteScreening)
        connection.setPublicPuzzles(true)
        let original = connection.workerSummary
        try fixture(host: "10.0.0.8")
        connection.selectWorker(configuration: file)
        #expect(connection.workerSummary == original && connection.publicPuzzles)
        connection.engine.useLocalAnalysis()
        connection.selectWorker(configuration: file)
        #expect(connection.workerSummary?.contains("10.0.0.8") == true)
        #expect(!connection.publicPuzzles && !connection.workerRemembered && !connection.engine.remoteScreening)
        // The original parity receipt must not authorize the new host.
        await connection.usePersistentWorker()
        #expect(connection.workerConfigurationError != nil && !connection.engine.remoteScreening)
        #expect(EngineConnection(preferences: defaults).availableWorker == nil)
    }

    // Only activate a route. No library, job, SSH command or real identity is used.
    private func writeTestReceipt(binary: URL, decisions: Int = 3) throws {
        let endpoint = try selected()
        let sha = SHA256.hash(data: try Data(contentsOf: binary, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        let receipt = BatchParityReceipt(configSHA256: endpoint.configSHA256, localEngineSHA256: sha,
                                         endpoint: endpoint, ungraded: 3, localSeconds: 100,
                                         workerSeconds: 100, limitSeconds: 300, decisions: decisions)
        try write(JSONEncoder().encode(receipt), to: file.appendingPathExtension("parity.json"))
    }

    @MainActor @Test(arguments: [3, 4200])
    func optedInLaunchStillNeedsPlanReceiptAndSettingsAction(decisions: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture()
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let missing = EngineConnection(preferences: defaults, arguments: args)
        #expect(missing.workerConfigurationError != nil)
        #expect(missing.availableWorker == nil)
        let plan = BatchPlan(startedAt: .now, stopAt: Date.now.addingTimeInterval(3600),
                             hourlyUSDMills: 52, budgetUSDCents: 10, allowCompletedGames: true)
        try writePlan(plan)
        let connection = EngineConnection(preferences: defaults, arguments: args)
        let engine = connection.engine
        defer { engine.disconnect() }
        try await engine.connect(localProbe())
        #expect(connection.availableWorker == "Stockfish 19")
        await connection.useWorkerForThisLaunch()
        #expect(connection.workerConfigurationError != nil && !engine.remoteScreening)

        let binary = try #require(engine.url)
        try writeTestReceipt(binary: binary, decisions: decisions)
        #expect(!engine.remoteScreening)
        await connection.useWorkerForThisLaunch()
        #expect(connection.workerConfigurationError == nil && engine.remoteScreening)
        #expect(!connection.workerRemembered)
        engine.automatic = AnalysisProfile(.quick)
        #expect(!engine.remoteScreening)
        #expect(EngineConnection(preferences: defaults).availableWorker == nil)
    }

    @MainActor private func configured(_ defaults: UserDefaults, remember: Bool) async throws -> EngineConnection {
        try fixture()
        try writePlan(BatchPlan(startedAt: .now, stopAt: nil, hourlyUSDMills: 52,
                                budgetUSDCents: 125, allowCompletedGames: true, persistent: true))
        let selected = try localProbe()
        let binary = selected.resolvingSymlinksInPath()
        try writeTestReceipt(binary: binary)
        let connection = EngineConnection(preferences: defaults, arguments: args)
        await connection.approve(selected, resolved: binary, remember: remember)
        try #require(connection.engine.url != nil && connection.remembered == remember)
        try #require(!connection.workerRemembered && !connection.engine.remoteScreening)
        return connection
    }

    @MainActor private func enroll(_ defaults: UserDefaults) async throws -> URL {
        let connection = try await configured(defaults, remember: true)
        await connection.usePersistentWorker()
        try #require(connection.workerRemembered && connection.engine.remoteScreening)
        return try #require(connection.engine.url)
    }

    @MainActor @Test
    func temporaryLocalEngineCannotAuthorizeAutomaticReconnect() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let connection = try await configured(defaults, remember: false)
        await connection.usePersistentWorker()
        #expect(!connection.workerRemembered && !connection.engine.remoteScreening)
    }

    @MainActor @Test
    func previousScreeningConsentKeepsTheDestinationButRequiresRenewal() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try await enroll(defaults)
        let key = "trustedCompletedGameWorkerV1"
        let bytes = try #require(defaults.data(forKey: key))
        var choice = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        choice.removeValue(forKey: "bothSides")
        defaults.set(try JSONSerialization.data(withJSONObject: choice), forKey: key)
        let reopened = EngineConnection(preferences: defaults)
        await reopened.restore()
        #expect(reopened.availableWorker != nil && reopened.workerConfigurationError != nil)
        #expect(reopened.workerNeedsPermission)
        #expect(!reopened.workerRemembered && !reopened.engine.remoteScreening)
        await reopened.usePersistentWorker()
        #expect(reopened.engine.remoteScreening && reopened.workerConfigurationError == nil)
        #expect(!reopened.workerNeedsPermission)
        #expect(EngineConnection(preferences: defaults).workerRemembered)
    }

    @MainActor @Test
    func persistentWorkerResumesAfterRestartAndSleepUntilLocalIsChosen() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try await enroll(defaults)
        let reopened = EngineConnection(preferences: defaults)
        await reopened.restore()
        let engine = reopened.engine
        try #require(reopened.workerRemembered && engine.remoteScreening)
        #expect(!engine.remotePuzzles && !reopened.publicPuzzles)
        reopened.setPublicPuzzles(true)
        let restored = EngineConnection(preferences: defaults)
        await restored.restore()
        #expect(restored.publicPuzzles && restored.engine.remotePuzzles)
        let epoch = try #require(engine.backgroundSession)
        engine.updatePool(hold: .sleeping, reduced: false)
        engine.updatePool(hold: nil, reduced: false)
        #expect(engine.backgroundSession != epoch)
        #expect(reopened.workerRemembered && engine.remoteScreening)
        #expect(engine.remotePuzzles)
        reopened.setPublicPuzzles(false)
        #expect(engine.remoteScreening && !engine.remotePuzzles)
        #expect(!EngineConnection(preferences: defaults).publicPuzzles)
        reopened.setPublicPuzzles(true)

        engine.useLocalAnalysis()
        #expect(!reopened.workerRemembered && !engine.remoteScreening)
        #expect(!reopened.publicPuzzles && !engine.remotePuzzles)
        engine.updatePool(hold: .sleeping, reduced: false)
        engine.updatePool(hold: nil, reduced: false)
        #expect(!engine.remoteScreening)
        let local = EngineConnection(preferences: defaults)
        await local.restore()
        #expect(local.engine.url != nil)
        #expect(!local.workerRemembered && !local.engine.remoteScreening)
    }

    @MainActor @Test(arguments: [EngineProbe.Failure.disconnected, .timedOut, .invalidResponse, .wrongEngine])
    func onlyTransportFailuresKeepReconnectPermission(failure: EngineProbe.Failure) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let connection = try await configured(defaults, remember: true)
        await connection.usePersistentWorker()
        try #require(connection.engine.remoteScreening)
        connection.setPublicPuzzles(true)
        let epoch = connection.engine.backgroundSession
        let confirmation = LocalEngine.LocalConfirmationFailure(cause: failure)
        #expect(!connection.engine.workerFailed(confirmation))
        #expect(connection.engine.backgroundSession == epoch && connection.engine.remoteScreening)
        #expect(connection.workerRemembered && connection.engine.remotePuzzles)
        #expect(connection.engine.workerFailed(failure))
        let reconnect = failure == .disconnected || failure == .timedOut
        #expect(!connection.engine.remoteScreening)
        #expect(connection.workerRemembered == reconnect)
        #expect(EngineConnection(preferences: defaults).workerRemembered == reconnect)
        #expect(EngineConnection(preferences: defaults).publicPuzzles == reconnect)
        #expect(!connection.engine.remotePuzzles)
        connection.engine.useLocalAnalysis()
        #expect(!EngineConnection(preferences: defaults).workerRemembered)
    }

    @MainActor @Test
    func localOptOutOnFinitePlanClearsOldAutomaticConnection() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try await enroll(defaults)
        let plan = file.appendingPathExtension("plan.json")
        let original = try Data(contentsOf: plan)
        try writePlan(BatchPlan(startedAt: .now, stopAt: Date.now.addingTimeInterval(600),
                                hourlyUSDMills: 52, budgetUSDCents: 5, allowCompletedGames: true))
        let once = EngineConnection(preferences: defaults, arguments: args)
        await once.restore()
        await once.useWorkerForThisLaunch()
        try #require(once.engine.remoteScreening)
        once.engine.useLocalAnalysis()
        try write(original, to: plan)
        let restored = EngineConnection(preferences: defaults)
        await restored.restore()
        #expect(!restored.workerRemembered && !restored.engine.remoteScreening)
    }

    @MainActor @Test(arguments: ["plan", "host key", "configuration", "missing receipt"])
    func changedWorkerDoesNotInheritConsent(change: String) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let binary = try await enroll(defaults)
        switch change {
        case "plan":
            try writePlan(BatchPlan(startedAt: .now, stopAt: nil, hourlyUSDMills: 52,
                                    budgetUSDCents: 150, allowCompletedGames: true, persistent: true))
        case "host key":
            let original = try Data(contentsOf: file)
            try fixture(pin: 0x41)
            try write(original, to: file)
            try writeTestReceipt(binary: binary)
        case "configuration":
            try fixture(fields: ["workers": 1])
            try writeTestReceipt(binary: binary)
        default:
            try FileManager.default.removeItem(at: file.appendingPathExtension("parity.json"))
        }
        let reopened = EngineConnection(preferences: defaults)
        await reopened.restore()
        #expect(reopened.engine.url != nil)
        #expect(!reopened.engine.remoteScreening)
    }
    #endif
}
