#if os(macOS)
import CryptoKit
import Foundation

/// One local opponent per sparring game. Never switch players after a failure.
public actor MaiaOpponent {
    public enum Failure: LocalizedError, Equatable {
        case unavailable, invalidRequest, wrongEngine, disconnected, timedOut, invalidResponse

        public var errorDescription: String? {
            switch self {
            case .unavailable: "Install or repair the local Maia player to start sparring."
            case .invalidRequest: "Choose an unfinished position and a Maia level from 600 to 2400."
            case .wrongEngine: "The local player did not identify itself as Maia 3. Reinstall Maia."
            case .disconnected: "Maia stopped unexpectedly. Try again."
            case .timedOut: "Maia took too long to move. Try again."
            case .invalidResponse: "Maia did not return a legal move. Try again."
            }
        }
    }

    struct Launcher: Sendable {
        let executable: URL
        let sha256: String
        var bundled = false

        static func discover(in bundle: URL, fallback: URL) -> Launcher {
            let root = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/Resources/Maia")
            let bundled = bundle.pathExtension == "app" && FileManager.default.fileExists(atPath: root.path)
            return Launcher(
                executable: (bundled ? root : fallback).appendingPathComponent("maia3-uci"),
                // The packaged launcher adds -B to keep bytecode out of the signed app.
                sha256: bundled
                    ? "d849368d710bdda3976909aeac5d06df93307bc874beaafd1007e57ab8510cfd"
                    : "9334017e4aff32de8be261f8c1a26f4fa0a99dc22aa8494465d7f1c12279f00e",
                bundled: bundled
            )
        }

        private var root: URL { executable.deletingLastPathComponent() }
        private var python: URL { root.appendingPathComponent("venv/bin/python") }
        private var module: URL { root.appendingPathComponent("venv/lib/python3.12/site-packages/maia3/uci.py") }
        private var model: URL { root.appendingPathComponent("maia3-5m.pt") }

        var verified: Bool {
            // Only standalone installations may link to uv's managed Python.
            if bundled {
                for file in [executable, python, module, model] {
                    guard file.path == file.resolvingSymlinksInPath().path,
                          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    else { return false }
                }
            }
            guard executable.isFileURL,
                  let info = try? executable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= 65_536,
                  FileManager.default.isExecutableFile(atPath: executable.path),
                  let bytes = try? Data(contentsOf: executable) else { return false }
            return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha256
        }

        // This check runs when the app becomes active. The launcher verifies
        // the full weights checksum off the UI thread before loading the model.
        var installed: Bool {
            let files = FileManager.default
            return verified && files.isExecutableFile(atPath: python.path) &&
                files.isReadableFile(atPath: module.path) && files.isReadableFile(atPath: model.path) &&
                (try? model.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 20_968_049
        }

        func open(timeout: Duration, quality: QualityOfService = .userInitiated) throws -> UCISession {
            guard verified else { throw Failure.unavailable }
            return try UCISession(executable: executable, timeout: timeout, quality: quality, environment: [
                "PATH": "/usr/bin:/bin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                "LANG": "en_US.UTF-8", "PYTHONNOUSERSITE": "1", "HF_HUB_OFFLINE": "1",
                "HF_HUB_DISABLE_TELEMETRY": "1"
            ])
        }
    }

    static let local = Launcher.discover(in: Bundle.main.bundleURL, fallback: AppPaths.tool("Maia"))

    // Phase 1 dual packages opt in at signing time. Selection never depends
    // on the presence or integrity of the model or the legacy interpreter.
    static let nativeURL: URL? = Bundle.main.object(forInfoDictionaryKey: "MaiaCoreML") as? Bool == true
        ? Bundle.main.bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/Resources/Maia.mlmodelc")
        : nil

    public static var included: Bool { nativeURL != nil || local.bundled }
    public static var installed: Bool {
        guard let nativeURL else { return local.installed }
        return FileManager.default.isReadableFile(atPath: nativeURL.appendingPathComponent("weights/weight.bin").path)
    }

    public static func verifiedInstallation(checkLoad: Bool = false) async -> Bool {
        guard let nativeURL else { return local.installed }
        if checkLoad { return (try? await MaiaModel(url: nativeURL).load()) != nil }
        return await Task.detached(priority: .utility) { MaiaModel.verified(nativeURL) }.value
    }

    typealias Prediction = @Sendable (MaiaInput) async throws -> MaiaPolicy

    enum Backend: Sendable {
        case python(Launcher)
        case coreML(Prediction)

        static func configured() -> Self {
            guard let url = MaiaOpponent.nativeURL else { return .python(MaiaOpponent.local) }
            let model = MaiaModel(url: url)
            return .coreML { try await model.predict($0) }
        }
    }

    private let backend: Backend
    private let timeout: Duration
    private var idle: UCISession?
    private var active: Task<(UCISession?, Move), Error>?

    public init() { self.init(backend: .configured()) }
    init(predict: @escaping Prediction) { self.init(backend: .coreML(predict)) }
    init(launcher: Launcher, timeout: Duration) { self.init(backend: .python(launcher), timeout: timeout) }

    private init(backend: Backend, timeout: Duration = .seconds(30)) {
        self.backend = backend
        self.timeout = timeout
    }

    public func stop() {
        active?.cancel()
        active = nil
        idle?.close()
        idle = nil
    }

    public func reply(in line: LabLine, elo: Int) async throws -> Move {
        try Task.checkCancellation()
        guard (600...2400).contains(elo), line.ended == nil else { throw Failure.invalidRequest }

        // A synchronous prediction may finish after cancellation. Only the
        // current task can return a move, even on an identical new board.
        active?.cancel()
        let task = Task.detached(priority: .userInitiated) { [idle, backend, timeout] () throws -> (UCISession?, Move) in
            try Task.checkCancellation()
            switch backend {
            case .coreML(let predict):
                let policy = try await predict(MaiaInput(line: line, mover: elo, opponent: elo))
                try Task.checkCancellation()
                return (nil, policy.sample())
            case .python(let launcher):
                return try await Self.search(line, elo: elo, reusing: idle, launcher: launcher, timeout: timeout)
            }
        }
        idle = nil
        active = task
        defer { if active == task { active = nil } }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard active == task, !Task.isCancelled else {
            if case .success(let (session, _)) = result { session?.close() }
            throw CancellationError()
        }
        let (session, move) = try result.get()
        idle = session
        return move
    }

    private static func search(_ line: LabLine, elo: Int, reusing idle: UCISession?,
                               launcher: Launcher, timeout: Duration) async throws -> (UCISession, Move) {
        do {
            let session = try idle ?? launcher.open(timeout: timeout)
            session.begin(timeout: timeout)
            if idle == nil { try await identify(session) }
            try await ask(session, line: line, elo: elo)
            while true {
                let reply = try await session.line()
                // The sampled move can differ from the most probable PV.
                if reply.hasPrefix("info ") { continue }
                guard let move = line.board.legalMoves.first(where: { reply == "bestmove \($0.uci)" })
                else { throw Failure.invalidResponse }
                return (session, move)
            }
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch EngineProbe.Failure.timedOut {
            throw Failure.timedOut
        } catch EngineProbe.Failure.disconnected {
            throw Failure.disconnected
        } catch EngineProbe.Failure.excessiveOutput {
            throw Failure.invalidResponse
        } catch {
            throw Failure.unavailable
        }
    }

    static func ask(_ session: UCISession, line: LabLine, elo: Int) async throws {
        // The readiness barrier must not swallow a late or duplicate bestmove.
        try await session.send("setoption name Elo value \(elo)\nisready")
        guard try await session.line() == "readyok" else { throw Failure.invalidResponse }

        // The pinned model uses eight boards, including the current one.
        let moves = line.moves.suffix(7)
        var position = "position fen \(line.boards[moves.startIndex].fen)"
        if !moves.isEmpty { position += " moves " + moves.map(\.uci).joined(separator: " ") }
        try await session.send(position + "\ngo nodes 1")
    }

    static func identify(_ session: UCISession, lines: Int = 1) async throws {
        try await session.send("uci")
        var required: Set<String> = [
            "id name Maia3", "id author CSSLab",
            "option name Elo type spin default 1500 min 0 max 5000",
            "option name SelfElo type spin default 1500 min 0 max 5000",
            "option name OppoElo type spin default 1500 min 0 max 5000",
            "option name Temperature type string default 1.0",
            "option name TopP type string default 1.0",
            "option name MultiPV type spin default 1 min 1 max 20"
        ]
        while true {
            let response = try await session.line()
            if response == "uciok" { break }
            guard required.remove(response) != nil else { throw Failure.wrongEngine }
        }
        guard required.isEmpty else { throw Failure.wrongEngine }
        try await session.send("ucinewgame\nsetoption name Temperature value 1.0\nsetoption name MultiPV value \(lines)")
    }
}
#endif
