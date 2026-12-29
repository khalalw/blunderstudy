import Foundation

/// Only the approved background pool can have a transport. The app
/// launches the system SSH client with separate arguments, never a shell.
struct BatchWorker: Sendable {
    // Scope the reservation to this comparison, never to a reusable process.
    @TaskLocal static var validateTicket: (@MainActor @Sendable () throws -> Void)?

    static let network = "nn-1a298aa575a0.nnue"
    let endpoint: BatchEndpoint?
    let executable: URL
    let arguments: [String]
    let name: String
    let digest: String
    let limit: Int
    private let handshakes = BatchHandshakes()

    init(_ endpoint: BatchEndpoint) {
        self.endpoint = endpoint
        executable = URL(fileURLWithPath: "/usr/bin/ssh")
        arguments = endpoint.sshArguments
        name = endpoint.engineName
        digest = endpoint.engineSHA256
        limit = endpoint.workers
    }

    #if DEBUG
    // Local subprocesses let the integration tests exercise the real wire
    // protocol without a host, private key, or network connection.
    init(testExecutable: URL, arguments: [String], name: String, digest: String, limit: Int = 1) {
        endpoint = nil
        executable = testExecutable
        self.arguments = arguments
        self.name = name
        self.digest = digest
        self.limit = limit
    }
    #endif

    var provenance: String { "\(name) · remote · \(Self.network) · SHA-256 \(digest)" }

    private func verify(_ session: UCISession) async throws {
        do {
            let command = endpoint?.workerCommand ?? BatchEndpoint.command
            guard try await session.line() == "\(command) \(digest) \(Self.network) \(name)" else {
                throw EngineProbe.Failure.wrongEngine
            }
        } catch is CancellationError {
            // This handshake precedes EngineWorker's search cleanup.
            _ = await session.recoverCancellation()
            throw CancellationError()
        }
    }

    func connect(timeout: Duration, quality: QualityOfService) async throws -> UCISession {
        try await handshakes.run {
            let session = try UCISession(executable: executable, timeout: timeout, quality: quality, batch: self)
            try await verify(session)
            return session
        }
    }

    func checkConnection() async throws {
        let session = try await connect(timeout: .seconds(15), quality: .utility)
        defer { session.close() }
        // Wait for the server to release its slot before routing a game.
        try await session.quit()
    }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? {
            "Remote analysis stopped. Check the worker and its settings, then retry or switch to local analysis."
        }
    }
}

/// A cold pool can exceed OpenSSH's default MaxStartups. Bound only the
/// unauthenticated burst, then let every verified session search in parallel.
actor BatchHandshakes {
    private(set) var opening = 0
    private var waiting = [(UUID, CheckedContinuation<Void, Error>)]()
    var waitingCount: Int { waiting.count }

    func run<T: Sendable>(_ start: @Sendable () async throws -> T) async throws -> T {
        if opening < 8 {
            opening += 1
        } else {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }
        defer {
            if waiting.isEmpty { opening -= 1 } else { waiting.removeFirst().1.resume() }
        }
        try Task.checkCancellation()
        return try await start()
    }

    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0 == id }) else { return }
        waiting.remove(at: index).1.resume(throwing: CancellationError())
    }
}

/// Rebuild the legal board locally. An irreversible pawn move or capture
/// makes every earlier position irrelevant for repetition. Never forward
/// the original command, PGN, tags, game ID or the rest of the game.
struct BatchPosition {
    let fen: String
    let moves: [String]
    private let history: LabLine
    var board: Position { history.board }

    init(_ position: String) throws {
        let tokens = position.split(separator: " ")
        guard tokens.count >= 8, tokens[0] == "position", tokens[1] == "fen",
              tokens.count == 8 || (tokens.count > 9 && tokens[8] == "moves"),
              let line = try? LabLine(initialFEN: tokens[2..<8].joined(separator: " "),
                                      prefix: tokens.dropFirst(9).map(String.init)),
              line.ended == nil, line.clock <= line.moves.count else { throw EngineProbe.Failure.invalidRequest }
        let first = line.moves.count - line.clock
        moves = line.moves.dropFirst(first).map(\.uci)
        fen = line.boards[first].fen
        history = line
    }

    func request(for worker: BatchWorker, nodes: Int, hashMB: Int, allowed: [String]) throws -> String {
        struct Search: Encodable {
            let type = "search"
            let engine, sha256: String
            let network = BatchWorker.network
            let fen: String
            let moves, allowed: [String]
            let nodes, hashMB: Int
        }
        let legal = Set(board.legalMoves.map(\.uci))
        guard (1...12_000_000).contains(nodes), AnalysisProfile.memoryChoices.contains(hashMB),
              Set(allowed).isSubset(of: legal), allowed.count == Set(allowed).count else {
            throw EngineProbe.Failure.invalidRequest
        }
        let job = Search(engine: worker.name, sha256: worker.digest, fen: fen, moves: moves,
                         allowed: allowed, nodes: nodes, hashMB: hashMB)
        return String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
    }

    func validate(_ line: SearchLine, bestMove: String, allowed: [String]) throws {
        // A final bound can select a different legal bestmove than the last
        // complete discovery line. Both must belong to the requested set.
        guard line.moves.count <= 512,
              allowed.isEmpty || (allowed.contains(bestMove) && allowed.contains(line.root)),
              board.legalMoves.contains(where: { $0.uci == bestMove }),
              let frames = board.replay(line.moves) else { throw EngineProbe.Failure.invalidResponse }
        var replay = history
        for frame in frames {
            guard replay.ended == nil else { throw EngineProbe.Failure.invalidResponse }
            replay.append(frame.move)
        }
        let end = replay.board
        if end.legalMoves.isEmpty && end.inCheck {
            let distance = (line.moves.count + 1) / 2
            guard line.mate == (end.turn == board.turn ? -distance : distance) else {
                throw EngineProbe.Failure.invalidResponse
            }
        } else if let mate = line.mate {
            // Stockfish may truncate a PV before mate, but a PV that
            // reaches the claimed distance must actually deliver it.
            let plies = abs(mate) * 2 - (mate > 0 ? 1 : 0)
            guard replay.ended == nil, line.moves.count < plies else {
                throw EngineProbe.Failure.invalidResponse
            }
        }
    }
}
