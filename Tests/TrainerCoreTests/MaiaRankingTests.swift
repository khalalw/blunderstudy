#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

struct MaiaRankingTests {
    struct Fixture {
        let launcher: MaiaOpponent.Launcher
        var marker: URL { launcher.executable.appendingPathExtension("started") }

        init(go: String) throws {
            let data = Data("""
            #!/bin/sh
            set -eu
            turns=0
            while IFS= read -r cmd; do
              case "$cmd" in
                uci)
                  echo 'id name Maia3'
                  echo 'id author CSSLab'
                  echo 'option name Elo type spin default 1500 min 0 max 5000'
                  echo 'option name SelfElo type spin default 1500 min 0 max 5000'
                  echo 'option name OppoElo type spin default 1500 min 0 max 5000'
                  echo 'option name Temperature type string default 1.0'
                  echo 'option name TopP type string default 1.0'
                  echo 'option name MultiPV type spin default 1 min 1 max 20'
                  echo uciok ;;
                'setoption name Elo value '*) elo="${cmd##* }" ;;
                'setoption name MultiPV value 20') ranking=yes ;;
                isready) echo readyok ;;
                'position fen '*) position="$cmd" ;;
                'go nodes 1')
                  [ "$ranking" = yes ] && [ "$HF_HUB_OFFLINE" = 1 ] || exit 1
                  turns=$((turns+1))
                  \(go)
                  ;;
                quit|stop) exit ;;
              esac
            done
            """.utf8)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            launcher = .init(executable: file, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }

        func remove() {
            try? FileManager.default.removeItem(at: launcher.executable)
            try? FileManager.default.removeItem(at: marker)
        }
    }

    private func twoMoves() throws -> LabLine {
        try LabLine(start: Position(fen: "k7/8/2K5/8/8/8/8/7R b - - 0 1"))
    }

    @Test func firstMeansPolicyRankNotSampleOrScore() async throws {
        let line = try twoMoves()
        let fixture = try Fixture(go: """
            [ "$position" = 'position fen \(line.board.fen)' ] || exit 1
            case "$turns:$elo" in
              1:600|2:2400) ;;
              *) exit 1 ;;
            esac
            echo 'info depth 1 multipv 1 score cp -50 wdl 0 950 50 pv a8b8'
            echo 'info depth 1 multipv 2 score cp 20 wdl 20 980 0 pv a8a7'
            echo 'bestmove a8a7'
            """)
        defer { fixture.remove() }
        let ranker = MaiaRanker(launcher: fixture.launcher)
        for level in [600, 2400] {
            let moves = try await ranker.moves(at: line, level: level)
            #expect(moves == ["a8b8", "a8a7"])
        }
        await ranker.stop()
    }

    @Test(arguments: ["2 a8b8", "2 a8a1", "3 a8a7", "2 a8a7 extra"])
    func refusesIncompleteOrCorruptResults(_ pair: String) async throws {
        let parts = pair.split(separator: " ", maxSplits: 1)
        let fixture = try Fixture(go: """
            echo 'info depth 1 multipv 1 score cp 0 wdl 0 1000 0 pv a8b8'
            echo 'info depth 1 multipv \(parts[0]) score cp 0 wdl 0 1000 0 pv \(parts[1])'
            echo 'bestmove a8a7'
            """)
        defer { fixture.remove() }
        let ranker = MaiaRanker(launcher: fixture.launcher)
        await #expect(throws: MaiaOpponent.Failure.invalidResponse) {
            try await ranker.moves(at: twoMoves(), level: 1500)
        }
    }

    @Test func failedAndMissingLaunchesGiveNoRanking() async throws {
        let fixture = try Fixture(go: "exit 1")
        let ranker = MaiaRanker(launcher: fixture.launcher)
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await ranker.moves(at: twoMoves(), level: 1500)
        }
        fixture.remove()
        await #expect(throws: MaiaOpponent.Failure.unavailable) {
            try await ranker.moves(at: twoMoves(), level: 1500)
        }
    }

    @Test(arguments: [true, false])
    func pauseCancelsAnOutstandingRequest(_ stop: Bool) async throws {
        let fixture = try Fixture(go: ": > \"$0.started\"")
        defer { fixture.remove() }
        let ranker = MaiaRanker(launcher: fixture.launcher)
        let job = Task { try await ranker.moves(at: twoMoves(), level: 1500) }
        defer { job.cancel() }
        for _ in 0..<300 where !FileManager.default.fileExists(atPath: fixture.marker.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: fixture.marker.path))
        await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
            try await ranker.moves(at: twoMoves(), level: 1500)
        }
        if stop { await ranker.stop() } else { job.cancel() }
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func installedModelReturnsLegalPolicyForBothSides() async throws {
        let ranker = MaiaRanker()
        var line = try LabLine(start: Position())
        for level in [600, 2400] {
            let moves = try await ranker.moves(at: line, level: level)
            #expect(Set(moves) == Set(line.board.legalMoves.map(\.uci)))
            #expect(moves.count == 20)
            line.append(try #require(line.board.parse("e2e4") ?? line.board.parse("e7e5")))
        }
        #expect(try await ranker.moves(at: twoMoves(), level: 1500).count == 2)
        await ranker.stop()
    }
}
#endif
