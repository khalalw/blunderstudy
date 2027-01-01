import Foundation
import Observation
import CBlunderstudy
#if os(macOS)
import Darwin
#endif

/// Optimal play from this position, expressed for the side to move.
/// Never substitute an engine evaluation for an unavailable table.
public enum EndgameOutcome: Int32, Codable, Sendable {
    case win = 1, draw, loss, fiftyMoveDraw, automaticDraw, claimableDraw

    public func description(turn: BoardPerspective, side: BoardPerspective) -> String {
        switch self {
        case .win: turn == side ? "Win for you" : "Win for opponent"
        case .loss: turn == side ? "Win for opponent" : "Win for you"
        case .draw: "Draw"
        case .fiftyMoveDraw: "Draw by 50-move rule"
        case .automaticDraw: "Automatic draw"
        case .claimableDraw: "Draw available by claim"
        }
    }
}

extension Position {
    public var smallEnding: Bool {
        guard native.state.rights == 0 else { return false }
        return withUnsafeBytes(of: native.state.pieces) { pieces in
            var count = 0
            for piece in pieces where piece != UInt8(ascii: " ") {
                count += 1
                if count > 5 { return false }
            }
            return true
        }
    }
}

/// All disk access and probing run off the main actor. Only completed game
/// replay supplies history. No inferred repetition state for partial studies.
public actor EndgameTables {
    public static let shared = EndgameTables()

    /// The selection outlives Settings. Only a verified switch of CURRENT
    /// invalidates scans, even if Settings closes immediately afterwards.
    @MainActor @Observable fileprivate final class Installation {
        nonisolated init() {}
        var generation = 0
        func published() { generation += 1 }
    }
    private nonisolated let installation = Installation()
    @MainActor public var installationGeneration: Int { installation.generation }

    static let catalog = "c2cef5fb96fa674312773a2ff575a5df20f327be33bc3969f162c423bfaa5a18"
    let directory: URL
    private var installing = false

    init(directory: URL = AppPaths.tool("Syzygy")) {
        self.directory = directory
    }

    var installed: String? {
        guard let raw = try? String(contentsOf: directory.appendingPathComponent("CURRENT"), encoding: .utf8) else { return nil }
        let name = raw.trimmingCharacters(in: .newlines)
        guard name.hasPrefix("set-"), name.count <= 64, name.dropFirst(4).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return directory.appendingPathComponent(name).path
    }

    public var hasSelection: Bool { installed != nil }

    public func verified() -> Bool {
        guard !Task.isCancelled, let path = installed else { return false }
        return Self.check(path) && path == installed && !Task.isCancelled
    }

    private static func check(_ path: String) -> Bool {
        path.withCString { st_probe($0, path.utf8.count, nil, 0) == 1 }
    }

    #if os(macOS)
    /// A report can outlive its file watcher. Compare metadata in manifest
    /// order, including missing files. Only the chess core verifies a set.
    package struct InsightState: Equatable, Sendable {
        fileprivate let selection: String?
        fileprivate let stamps: [FileStamp?]
    }

    fileprivate struct FileStamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds, nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private static let tableNames = (try? TableRelease.standard().entries.map(\.name)) ?? []

    package func insightState() -> InsightState {
        let marker = FileStamp(directory.appendingPathComponent("CURRENT").path)
        let selection = marker == nil ? nil : installed
        var stamps = [FileStamp(directory.path), marker]
        if let selection, let folder = FileStamp(selection) {
            stamps.append(folder)
            stamps.reserveCapacity(3 + Self.tableNames.count)
            for name in Self.tableNames { stamps.append(FileStamp(selection + "/" + name)) }
        }
        return InsightState(selection: selection, stamps: stamps)
    }

    /// A set or its CURRENT marker can be removed outside the app. Watch
    /// only while the report is visible, without polling.
    package func waitForFileChange() async -> Bool {
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let paths = [directory.path, directory.appendingPathComponent("CURRENT").path, installed]
        let sources = paths.compactMap { path -> DispatchSourceFileSystemObject? in
            guard let path else { return nil }
            let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename, .revoke], queue: .global(qos: .utility))
            source.setEventHandler { @Sendable in signal.yield(()) }
            source.setCancelHandler { @Sendable in close(descriptor) }
            source.activate()
            return source
        }
        guard !sources.isEmpty else { return false }
        defer { sources.forEach { $0.cancel() } }
        for await _ in events { return !Task.isCancelled }
        return false
    }

    /// Only an explicit download or folder selection can start installation.
    /// Probes continue using the previous release until the pointer changes.
    public func install(from folder: URL?, progress: @Sendable (Int) async -> Void) async throws {
        try await install(from: folder, progress: progress, release: TableRelease.standard, verify: Self.check)
    }

    func install(from folder: URL?, progress: @Sendable (Int) async -> Void,
                 release: @Sendable () throws -> TableRelease, verify: @Sendable (String) -> Bool) async throws {
        guard !installing else { throw StorageError("A tablebase installation is already running.") }
        installing = true
        defer { installing = false }
        if verified() { return }
        try Task.checkCancellation()
        try await release().install(in: directory, from: folder, progress: progress, verify: verify)
        await installation.published()
    }
    #endif

    public func probe(_ game: Game, at ply: Int) -> EndgameOutcome? {
        probe(game.positions, at: ply)
    }

    func probe(_ positions: [Position], at ply: Int) -> EndgameOutcome? {
        try? read(positions, at: ply)
    }

    enum Failure: Error { case unavailable }

    func read(_ positions: [Position], at ply: Int) throws -> EndgameOutcome? {
        try Task.checkCancellation()
        guard positions.indices.contains(ply), positions[ply].smallEnding else { return nil }
        guard let path = installed else { throw Failure.unavailable }
        let frames = positions[...ply].map { $0.native.state }
        let code = frames.withUnsafeBufferPointer { buffer in
            path.withCString { st_probe($0, path.utf8.count, buffer.baseAddress, buffer.count) }
        }
        try Task.checkCancellation()
        guard code >= 0, installed == path else { throw Failure.unavailable }
        return EndgameOutcome(rawValue: code)
    }
}
