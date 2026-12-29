import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum EngineProbe {
    public enum Failure: Error, LocalizedError, Equatable {
        case invalidFile, wrongEngine, disconnected, timedOut, excessiveOutput, invalidRequest, invalidResponse

        public var errorDescription: String? {
            switch self {
            case .invalidFile: "Choose a local executable file."
            case .wrongEngine: "The executable did not identify itself as Stockfish."
            case .disconnected: "Stockfish stopped responding. Check the executable and its network files."
            case .timedOut: "The engine check timed out. Try again or select another copy."
            case .excessiveOutput: "The engine returned too much data."
            case .invalidRequest: "This position could not be sent to the engine."
            case .invalidResponse: "Stockfish did not return a usable result. Try a current version with WDL support."
            }
        }
    }

    /// A setup check never receives any user game data.
    public static func check(_ url: URL, timeout: Duration = .seconds(10)) async throws -> String {
        try await check(url, timeout: timeout, smallNet: false)
    }

    static let smallNetName = "Stockfish 19 SmallNet"

    static func check(_ url: URL, timeout: Duration = .seconds(10), smallNet: Bool) async throws -> String {
        let session = try UCISession(executable: url.resolvingSymlinksInPath(), timeout: timeout)
        defer { session.close() }
        let name = try await session.identify()
        if smallNet {
            guard name == smallNetName, session.options.contains("UCI_ShowWDL") else { throw Failure.wrongEngine }
            try session.verifyNetwork("nn-61e7af4bb97d.nnue")
        }
        try await session.ready()
        try await session.send("position startpos\ngo infinite")
        while !(try await session.line()).hasPrefix("info depth ") {}
        try await session.send("stop")
        while !(try await session.line()).hasPrefix("bestmove ") {}
        try await session.quit()
        return name
    }
}

/// The worker leases a session to exactly one search at a time. During cancellation
/// only the cleanup task can access the pipes, and the worker awaits it before reuse.
final class UCISession: @unchecked Sendable {
    typealias Failure = EngineProbe.Failure
    private let process = Process()
    private let input: FileHandle
    private let output = Pipe()
    // Time asleep must not consume the engine’s response budget.
    private var deadline: SuspendingClock.Instant
    private var pending = Data()
    private var received = 0
    private var buffer = [UInt8](repeating: 0, count: 8192)
    private(set) var options: Set<String> = []

    let batch: BatchWorker?
    var batchMemory = 16
    private var networks = [String]()

    func verifyNetwork(_ expected: String = BatchWorker.network) throws {
        guard networks == [expected] else { throw Failure.wrongEngine }
    }

    init(executable: URL, timeout: Duration, quality: QualityOfService = .userInitiated,
         batch: BatchWorker? = nil) throws {
        self.batch = batch
        try batch?.endpoint?.validateForLaunch()
        try Task.checkCancellation()
        guard executable.isFileURL, FileManager.default.isExecutableFile(atPath: executable.path),
              try executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw Failure.invalidFile }

        // A local socket pair allows nonblocking writes without SIGPIPE if the engine crashes.
        var sockets: [Int32] = [-1, -1]
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        guard socketpair(AF_UNIX, stream, 0, &sockets) == 0 else { throw Failure.disconnected }
        input = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        defer { try? child.close() }
        let reader = output.fileHandleForReading.fileDescriptor
        guard fcntl(sockets[0], F_SETFD, FD_CLOEXEC) != -1,
              fcntl(sockets[0], F_SETFL, O_NONBLOCK) != -1,
              fcntl(reader, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.disconnected }
        #if canImport(Darwin)
        var enabled: Int32 = 1
        guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw Failure.disconnected }
        #endif
        deadline = .now + timeout
        process.qualityOfService = quality
        process.executableURL = executable
        // Never forward shell credentials to an engine.
        if let batch { process.arguments = batch.arguments }
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.standardInput = child
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private var searching = false

    var running: Bool { process.isRunning }

    func begin(timeout: Duration) {
        deadline = .now + timeout
        received = 0
    }

    func startSearch(_ commands: String) async throws {
        try await send(commands)
        searching = true
    }

    func finishSearch() { searching = false }

    func recoverCancellation() async -> Bool {
        if batch != nil {
            // SSH owns a server slot until the adapter exits. Give it time
            // to release the lock before admitting the next game, even if
            // cancellation arrived during the handshake. Never reuse it.
            await Task.detached { [self] in
                begin(timeout: .seconds(2))
                try? await quit()
            }.value
            return false
        }
        guard searching else { return false }
        // The original task is cancelled. Give stop a separate, bounded budget.
        return await Task.detached { [self] in
            begin(timeout: .milliseconds(750))
            do {
                try await send("stop")
                while !(try await line()).hasPrefix("bestmove ") {}
                finishSearch()
                try await send("ucinewgame")
                try await ready()
                return true
            } catch { return false }
        }.value
    }

    private func checkDeadline() throws {
        try Task.checkCancellation()
        guard SuspendingClock.now < deadline else { throw Failure.timedOut }
    }

    private func writeBytes(_ bytes: UnsafeRawBufferPointer) -> Int {
        #if canImport(Darwin)
        Darwin.send(input.fileDescriptor, bytes.baseAddress, bytes.count, 0)
        #else
        Glibc.send(input.fileDescriptor, bytes.baseAddress, bytes.count, Int32(MSG_NOSIGNAL))
        #endif
    }

    func send(_ commands: String) async throws {
        var bytes = Data((commands + "\n").utf8)
        while !bytes.isEmpty {
            try checkDeadline()
            let n = bytes.withUnsafeBytes(writeBytes)
            if n > 0 {
                bytes.removeFirst(n)
            } else if n < 0, errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(5))
            } else {
                throw Failure.disconnected
            }
        }
    }

    func line() async throws -> String {
        while true {
            try checkDeadline()
            if let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                return line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let n = read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if n > 0 {
                received += n
                guard received <= 2_097_152, pending.count < 65_536 else { throw Failure.excessiveOutput }
                pending.append(contentsOf: buffer.prefix(n))
            } else if n < 0, errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(5))
            } else {
                throw Failure.disconnected
            }
        }
    }

    func identify() async throws -> String {
        try await send("uci")
        var name: String?
        while true {
            let response = try await line()
            if response == "uciok" {
                guard let name, name.split(separator: " ").first == "Stockfish" else { throw Failure.wrongEngine }
                return name
            }
            if response.hasPrefix("id name ") {
                name = String(response.dropFirst(8).prefix(100))
            } else if response.hasPrefix("option name "), let end = response.range(of: " type ") {
                let option = String(response[..<end.lowerBound].dropFirst(12))
                options.insert(option)
                if option.hasPrefix("EvalFile") {
                    networks.append(String(response.split(separator: " ").last ?? ""))
                }
            }
        }
    }

    func ready() async throws {
        try await send("isready")
        while try await line() != "readyok" {}
    }

    func quit() async throws {
        try await send(batch == nil ? "quit" : "{\"type\":\"quit\"}")
        while process.isRunning {
            try checkDeadline()
            try await Task.sleep(for: .milliseconds(5))
        }
        guard process.terminationStatus == 0 else { throw Failure.disconnected }
    }

    deinit { close() }

    private var closed = false
    func close() {
        guard !closed else { return }
        closed = true
        if process.isRunning {
            let stop = batch == nil ? "stop\nquit\n" : "{\"type\":\"quit\"}\n"
            _ = Data(stop.utf8).withUnsafeBytes(writeBytes)
            process.terminate()
        }
        try? input.close()
        try? output.fileHandleForReading.close()
    }
}
