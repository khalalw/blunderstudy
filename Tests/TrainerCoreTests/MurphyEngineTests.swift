#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MurphyEngineTests {
    func fixture(name: String = "Stockfish 19", onLaunch: String = "", go: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let script = """
        #!/bin/sh
        \(onLaunch)
        while IFS= read -r line; do
            case "$line" in
                uci)
                    echo "id name \(name)"
                    echo "option name Threads type spin default 1 min 1 max 1024"
                    echo "option name Hash type spin default 16 min 1 max 1024"
                    echo uciok ;;
                "setoption name Threads value 1") threads=1 ;;
                "setoption name Hash value 1") hash=1 ;;
                ucinewgame) clear=1 ;;
                isready) echo readyok ;;
                "position fen "*) position="$line" ;;
                "go infinite") echo "info depth 1"; read -r stop; echo "bestmove e2e4" ;;
                go*)
                    [ "$threads$hash$clear" = 111 ] || exit 1
                    clear=0
                    \(go) ;;
                quit) exit 0 ;;
            esac
        done
        """
        try Data(script.utf8).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test func mirrorsPythonSearchWithoutChangingOrdinaryGrading() async throws {
        let line = try LabLine(initialFEN: Position().fen, prefix: ["g1f3", "g8f6", "f3g1", "f6g8"])
        let bound = "info depth 9 score cp 28 upperbound nodes 5003 pv e2e4 e7e5"
        let file = try fixture(go: """
            [ "$position" = "position fen \(line.board.fen)" ] || exit 1
            case "$line" in
                "go nodes 5000")
                    echo "info depth 8 score cp 29 pv e2e4"
                    echo "\(bound)"
                    echo "bestmove e2e4 ponder e7e5" ;;
                "go nodes 5000 searchmoves d2d4")
                    echo "info depth 8 score mate -4 pv d2d4 d7d5"
                    echo "bestmove d2d4" ;;
                *) exit 1 ;;
            esac
            """)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try await MurphyEngine(executable: file)
        #expect(engine.digest.count == 64)
        #expect(try await engine.search(line) == MurphySearch(root: "e2e4", score: .cp(28), bounded: true))
        #expect(try await engine.search(line, only: "d2d4") == MurphySearch(root: "d2d4", score: .mate(-4), bounded: false))
        #expect(SearchLine(bound.replacingOccurrences(of: "nodes", with: "wdl 50 945 5 nodes")) == nil)
    }

    @Test func requiresExactVersionAndLegalSearch() async throws {
        let old = try fixture(name: "Stockfish 19.1", go: "exit 1")
        defer { try? FileManager.default.removeItem(at: old) }
        await #expect(throws: EngineProbe.Failure.wrongEngine) { try await MurphyEngine(executable: old) }
        let line = try LabLine(start: Position())
        let file = try fixture(go: """
            echo "info depth 8 score cp 5 pv e2e4"
            echo "bestmove e2e4"
            """)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = try await MurphyEngine(executable: file)
        await #expect(throws: EngineProbe.Failure.invalidRequest) { try await engine.search(line, only: "d2d6") }
        await #expect(throws: EngineProbe.Failure.invalidResponse) { try await engine.search(line, only: "d2d4") }
        #expect(throws: EngineProbe.Failure.invalidResponse) {
            try MurphySearch.read("info depth 8 score cp 5 pv e2e4 d2d4", best: "e2e4", on: line.board)
        }
    }

    @Test func rejectsMalformedEngineInfo() {
        for fields in ["score cp 4 score cp 5", "score mate 0", "score cp 2 upperbound lowerbound",
                       "score cp 2 upperbound upperbound", "score cp 5 multipv 2", "score cp bad"] {
            #expect(throws: EngineProbe.Failure.invalidResponse) {
                try MurphySearch.read("info depth 7 \(fields) pv e2e4", best: "e2e4", on: Position())
            }
        }
    }

    @MainActor @Test func changedExecutableDoesNotDisconnectLocalEngine() async throws {
        let file = try fixture(go: "exit 1")
        defer { try? FileManager.default.removeItem(at: file) }
        let local = LocalEngine()
        try await local.connect(file)
        let id = local.interactiveSession
        try Data("changed".utf8).write(to: file, options: .atomic)
        await #expect(throws: EngineProbe.Failure.invalidFile) { try await local.murphyEngine() }
        #expect(local.interactiveSession == id)
    }

    @Test func cancellingAStalledWatchSearchDiscardsTheProcess() async throws {
        let file = try fixture(go: "touch \"$0.started\"")
        let marker = file.appendingPathExtension("started")
        defer { for url in [file, marker] { try? FileManager.default.removeItem(at: url) } }
        let engine = try await MurphyEngine(executable: file)
        let search = Task { try await engine.search(LabLine(start: Position())) }
        defer { search.cancel() }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        search.cancel()
        await #expect(throws: CancellationError.self) { try await search.value }
        await #expect(throws: EngineProbe.Failure.disconnected) { try await engine.search(LabLine(start: Position())) }
    }
}
#endif
