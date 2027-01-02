#if os(macOS)
import Foundation

/// Python-chess returns the last reported PV and score, including a bound
/// at the node cutoff. Keep it separate from SearchLine and all grading.
struct MurphySearch: Sendable, Equatable {
    enum Score: Sendable, Equatable {
        case cp(Int), mate(Int)
    }

    let root: String
    let score: Score
    let bounded: Bool

    var centipawns: Int? { if case let .cp(cp) = score { cp } else { nil } }
    var mate: Int? { if case let .mate(mate) = score { mate } else { nil } }

    var winPercent: Double {
        switch score {
        case .cp(let cp): ReviewEvaluation.winPercent(min(1000, max(-1000, cp)))
        case .mate(let mate): mate > 0 ? 100 : 0
        }
    }

    static func read(_ message: String, best: String, on board: Position) throws -> Self {
        let invalid = EngineProbe.Failure.invalidResponse
        let parts = message.split(separator: " ")
        guard parts.starts(with: ["info", "depth"]), parts.count > 2, let depth = Int(parts[2]), depth > 0,
              let pv = parts.firstIndex(of: "pv"), (1...256).contains(parts.count - pv - 1),
              parts[pv + 1] == best, board.hasLegalLine(parts[(pv + 1)...].map(String.init)) else { throw invalid }

        // Only the single-PV, default (no WDL) Stockfish 19 output is expected.
        var score: Score?
        var bounded = false
        var seen = Set<Substring>()
        var index = 3
        while index < pv {
            let field = parts[index]
            guard seen.insert(field).inserted, index + 1 < pv else { throw invalid }
            switch field {
            case "score":
                guard index + 2 < pv, let value = Int(parts[index + 2]),
                      (-100_000...100_000).contains(value) else { throw invalid }
                switch parts[index + 1] {
                case "cp": score = .cp(value)
                case "mate" where value != 0: score = .mate(value)
                default: throw invalid
                }
                index += 3
                bounded = parts[index] == "upperbound" || parts[index] == "lowerbound"
                if bounded { index += 1 }
            case "seldepth", "multipv", "nodes", "nps", "hashfull", "tbhits", "time":
                guard let value = UInt64(parts[index + 1]), field != "multipv" || value == 1 else { throw invalid }
                index += 2
            default: throw invalid
            }
        }
        guard let score else { throw invalid }
        return Self(root: best, score: score, bounded: bounded)
    }
}

/// A serial, local-only process for the lifetime of one scoring pass. Never
/// reconfigure a grading worker or borrow the user's remote worker.
actor MurphyEngine {
    enum Budget: Int {
        case forecast = 5_000
        case answer = 200_000
    }

    private var session: UCISession?
    private let file: URL
    private let signature: LocalEngine.Signature
    private var busy = false
    private var cancelled = false
    nonisolated let digest: String

    init(executable: URL, trusted: LocalEngine.Signature? = nil) async throws {
        let file = executable.resolvingSymlinksInPath()
        let signature = try LocalEngine.Signature(file)
        guard file.isFileURL, try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              trusted == nil || (trusted == signature && file == executable)
        else { throw EngineProbe.Failure.invalidFile }
        self.file = file
        self.signature = signature
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        digest = try handle.importSHA256()
        self.session = try await Self.connect(file, signature: signature)
    }

    private static func connect(_ file: URL, signature: LocalEngine.Signature) async throws -> UCISession {
        guard try LocalEngine.Signature(file) == signature else { throw EngineProbe.Failure.invalidFile }
        let session = try UCISession(executable: file, timeout: .seconds(10), quality: .utility)
        guard try await session.identify() == "Stockfish 19",
              session.options.isSuperset(of: ["Threads", "Hash"]) else { throw EngineProbe.Failure.wrongEngine }
        try await session.send("setoption name Threads value 1\nsetoption name Hash value 1")
        try await session.ready()
        guard try LocalEngine.Signature(file) == signature else { throw EngineProbe.Failure.invalidFile }
        return session
    }

    func search(_ line: LabLine, only move: String? = nil, budget: Budget = .forecast) async throws -> MurphySearch {
        try Task.checkCancellation()
        guard !cancelled else { throw EngineProbe.Failure.disconnected }
        guard !busy, line.ended == nil, move.map({ root in line.board.legalMoves.contains { $0.uci == root } }) ?? true
        else { throw EngineProbe.Failure.invalidRequest }
        guard try LocalEngine.Signature(file) == signature else { throw EngineProbe.Failure.invalidFile }
        busy = true
        defer { busy = false }
        do {
            // Discard a failed process. Only a subsequent position can
            // launch another copy, with the original trust and UCI checks.
            if session == nil { session = try await Self.connect(file, signature: signature) }
            guard let session else { throw EngineProbe.Failure.disconnected }
            session.begin(timeout: .seconds(10))
            try await session.send("ucinewgame")
            try await session.ready()
            // murphy.search.score builds chess.Board(fen) from the replayed
            // position. Maia receives the full history.
            let restriction = move.map { " searchmoves \($0)" } ?? ""
            try await session.startSearch("position fen \(line.board.fen)\ngo nodes \(budget.rawValue)\(restriction)")
            var latest: String?
            while true {
                let message = try await session.line()
                if message.hasPrefix("info depth ") { latest = message }
                if message.hasPrefix("bestmove ") {
                    session.finishSearch()
                    guard let latest, let best = message.split(separator: " ").dropFirst().first,
                          move == nil || String(best) == move else { throw EngineProbe.Failure.invalidResponse }
                    let result = try MurphySearch.read(latest, best: String(best), on: line.board)
                    try Task.checkCancellation()
                    return result
                }
            }
        } catch {
            session?.close()
            session = nil
            cancelled = error is CancellationError || Task.isCancelled
            throw error
        }
    }
}
#endif
