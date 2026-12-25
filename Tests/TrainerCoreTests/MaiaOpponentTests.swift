#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

struct MaiaOpponentTests {
    private struct Player {
        let launcher: MaiaOpponent.Launcher
        let opponent: MaiaOpponent
        var marker: URL { launcher.executable.appendingPathExtension("started") }

        init(name: String = "Maia3", timeout: Duration = .seconds(5), go: String) throws {
            let script = """
            #!/bin/sh
            set -eu
            [ "$PATH" = "/usr/bin:/bin" ] && [ "$HF_HUB_OFFLINE" = 1 ] && [ "$#" = 0 ] || exit 1
            turns=0
            while IFS= read -r cmd; do
              case "$cmd" in
                uci)
                  echo 'id name \(name)'
                  echo 'id author CSSLab'
                  echo 'option name Elo type spin default 1500 min 0 max 5000'
                  echo 'option name SelfElo type spin default 1500 min 0 max 5000'
                  echo 'option name OppoElo type spin default 1500 min 0 max 5000'
                  echo 'option name Temperature type string default 1.0'
                  echo 'option name TopP type string default 1.0'
                  echo 'option name MultiPV type spin default 1 min 1 max 20'
                  echo uciok ;;
                ucinewgame) turns=0 ;;
                'setoption name Elo value '*) elo="${cmd##* }" ;;
                'setoption name Temperature value 1.0') temperature=1 ;;
                'setoption name MultiPV value 1') multipv=1 ;;
                isready) echo readyok ;;
                'position fen '*) position="$cmd" ;;
                'go nodes 1')
                  [ "$temperature" = 1 ] && [ "$multipv" = 1 ] || exit 1
                  turns=$((turns+1))
                  \(go)
                  ;;
                quit|stop) exit ;;
                *) exit 1 ;;
              esac
            done
            """
            let bytes = Data(script.utf8)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let file = root.appendingPathComponent("maia3-uci")
            try bytes.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            launcher = .init(executable: file, sha256: Self.digest(bytes))
            opponent = MaiaOpponent(launcher: launcher, timeout: timeout)
        }

        static func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        func removeFiles() {
            try? FileManager.default.removeItem(at: launcher.executable.deletingLastPathComponent())
        }
    }

    @Test func sourceBuildUsesInstallerAndDistributionRequiresItsOwnRuntime() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Sample App.app")
        let maia = bundle.appendingPathComponent("Contents/Resources/Maia")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fallback = source.appendingPathComponent("Scripts/maia")
        let standalone = MaiaOpponent.Launcher.discover(in: bundle, fallback: fallback)
        let bytes = try Data(contentsOf: fallback.appendingPathComponent("maia3-uci"))
        #expect(!standalone.bundled)
        #expect(standalone.executable.path == fallback.appendingPathComponent("maia3-uci").path)
        #expect(Player.digest(bytes) == standalone.sha256)

        let python = maia.appendingPathComponent("venv/bin/python")
        let module = maia.appendingPathComponent("venv/lib/python3.12/site-packages/maia3/uci.py")
        let model = maia.appendingPathComponent("maia3-5m.pt")
        for url in [python, module] {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: python.path)
        try Data().write(to: model)
        let file = try FileHandle(forWritingTo: model)
        try file.truncate(atOffset: 20_968_049)
        try file.close()
        let packaged = MaiaOpponent.Launcher.discover(in: bundle, fallback: fallback)
        try #require(packaged.bundled)
        try #require(packaged.executable.deletingLastPathComponent().path == maia.resolvingSymlinksInPath().path)
        try bytes.write(to: packaged.executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: packaged.executable.path)
        #expect(!packaged.installed)
        let script = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: " -I -u ", with: " -I -B -u ")
        try Data(script.utf8).write(to: packaged.executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: packaged.executable.path)
        try #require(packaged.installed)

        // Recheck at launch even if the bundle changed after discovery.
        for url in [python, module, model, packaged.executable, maia] {
            let external = root.appendingPathComponent("external")
            try files.moveItem(at: url, to: external)
            try files.createSymbolicLink(at: url, withDestinationURL: external)
            #expect(!packaged.verified)
            try files.removeItem(at: url)
            try files.moveItem(at: external, to: url)
        }
    }

    @Test func missingRuntimeOrTruncatedModelIsNotAnInstallation() throws {
        let player = try Player(go: "exit 1")
        defer { player.removeFiles() }
        let launcher = player.launcher
        let root = launcher.executable.deletingLastPathComponent()
        let python = root.appendingPathComponent("venv/bin/python")
        let module = root.appendingPathComponent("venv/lib/python3.12/site-packages/maia3/uci.py")
        let model = root.appendingPathComponent("maia3-5m.pt")
        let files = FileManager.default
        for url in [python, module] {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try files.copyItem(at: launcher.executable, to: python)
        try Data().write(to: module)
        #expect(!launcher.installed)
        try Data([0]).write(to: model)
        #expect(!launcher.installed)
        let file = try FileHandle(forWritingTo: model)
        try file.truncate(atOffset: 20_968_049)
        try file.close()
        #expect(launcher.installed)
        try files.removeItem(at: python)
        #expect(!launcher.installed)
        try files.copyItem(at: launcher.executable, to: python)
        try files.removeItem(at: module)
        #expect(!launcher.installed)
    }

    @Test func reusesProcessAndPlaysSampledRepliesWithHistory() async throws {
        let player = try Player(go: """
            echo 'info depth 1 multipv 1 score cp 20 pv d2d4'
            if [ "$turns" = 1 ] && [ "$elo" = 600 ] && [ "$position" = 'position fen \(Position().fen)' ]; then
              echo 'bestmove e2e4'
            elif [ "$turns" = 2 ] && [ "$elo" = 2400 ] && [ "$position" = 'position fen \(Position().fen) moves e2e4' ]; then
              echo 'bestmove c7c5'
            else
              exit 1
            fi
            """)
        defer { player.removeFiles() }
        var line = try LabLine(start: Position())
        let white = try await player.opponent.reply(in: line, elo: 600)
        #expect(white.uci == "e2e4")
        line.append(white)
        let black = try await player.opponent.reply(in: line, elo: 2400)
        #expect(black.uci == "c7c5")
        await player.opponent.stop()
    }

    @Test func longerGameRetainsEightBoardsFromTheCorrectRoot() async throws {
        var line = try LabLine(start: Position())
        for san in ["e4", "e5", "Nf3", "Nc6", "Bb5", "a6", "Ba4", "Nf6", "O-O"] {
            line.append(try #require(line.board.parse(san)))
        }
        let player = try Player(go: """
            [ "$position" = 'position fen \(line.boards[2].fen) moves g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1' ] || exit 1
            echo 'bestmove f8e7'
            """)
        defer { player.removeFiles() }
        let move = try await player.opponent.reply(in: line, elo: 1500)
        #expect(move.uci == "f8e7")
        await player.opponent.stop()
    }

    @Test func acceptsLegalUnderpromotionFromCustomPosition() async throws {
        let board = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        let player = try Player(go: """
            [ "$position" = 'position fen \(board.fen)' ] || exit 1
            echo 'bestmove c7c8n'
            """)
        defer { player.removeFiles() }
        let move = try await player.opponent.reply(in: LabLine(start: board), elo: 1400)
        #expect(move.uci == "c7c8n")
        await player.opponent.stop()
    }

    @Test func failsClosedOnChangedLauncherOrWrongIdentity() async throws {
        let line = try LabLine(start: Position())
        let player = try Player(name: "Stockfish", go: "echo 'bestmove e2e4'")
        defer { player.removeFiles() }
        await #expect(throws: MaiaOpponent.Failure.wrongEngine) {
            try await player.opponent.reply(in: line, elo: 1500)
        }
        try Data("#!/bin/sh\nexit 0".utf8).write(to: player.launcher.executable)
        await #expect(throws: MaiaOpponent.Failure.unavailable) {
            try await player.opponent.reply(in: line, elo: 1500)
        }
    }

    @Test func rejectsFinishedGamesAndInvalidLevelsBeforeLaunch() async throws {
        let player = try Player(go: "exit 1")
        player.removeFiles()
        let mate = try LabLine(start: Position(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1"))
        await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
            try await player.opponent.reply(in: mate, elo: 1500)
        }
        for level in [599, 2401] {
            await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
                try await player.opponent.reply(in: LabLine(start: Position()), elo: level)
            }
        }
    }

    @Test(arguments: ["e2e5", "0000", "e2e4 extra"])
    func refusesIllegalOrMalformedResponse(_ token: String) async throws {
        let player = try Player(go: "echo 'bestmove \(token)'")
        defer { player.removeFiles() }
        await #expect(throws: MaiaOpponent.Failure.invalidResponse) {
            try await player.opponent.reply(in: LabLine(start: Position()), elo: 1500)
        }
    }

    @Test func doesNotReuseStaleOutput() async throws {
        let player = try Player(go: "echo 'bestmove e2e4'; echo 'bestmove d2d4'")
        defer { player.removeFiles() }
        let line = try LabLine(start: Position())
        _ = try await player.opponent.reply(in: line, elo: 1500)
        await #expect(throws: MaiaOpponent.Failure.invalidResponse) {
            try await player.opponent.reply(in: line, elo: 1500)
        }
    }

    @Test func reportsTimeoutAndDisconnect() async throws {
        let line = try LabLine(start: Position())
        let silent = try Player(timeout: .milliseconds(150), go: ":")
        defer { silent.removeFiles() }
        await #expect(throws: MaiaOpponent.Failure.timedOut) {
            try await silent.opponent.reply(in: line, elo: 1500)
        }
        let gone = try Player(go: "exit 1")
        defer { gone.removeFiles() }
        await #expect(throws: MaiaOpponent.Failure.disconnected) {
            try await gone.opponent.reply(in: line, elo: 1500)
        }
    }

    @Test(arguments: ["cancel", "stop", "replace"])
    func discardsInterruptedProcess(_ action: String) async throws {
        let player = try Player(go: """
            if [ ! -e "$0.started" ]; then
              : > "$0.started"
            elif [ "$turns" = 1 ]; then
              echo 'bestmove d2d4'
            else
              echo 'bestmove e2e4'
            fi
            """)
        defer { player.removeFiles() }
        let line = try LabLine(start: Position())
        let first = Task { try await player.opponent.reply(in: line, elo: 1200) }
        defer { first.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: player.marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(FileManager.default.fileExists(atPath: player.marker.path))
        if action == "cancel" { first.cancel() }
        if action == "stop" { await player.opponent.stop() }
        let next = try await player.opponent.reply(in: line, elo: 1400)
        #expect(next.uci == "d2d4")
        await #expect(throws: CancellationError.self) { try await first.value }
        await player.opponent.stop()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func realOfflinePlayer() async throws {
        try #require(MaiaOpponent.installed)
        let player = MaiaOpponent()
        var line = try LabLine(start: Position())
        for level in [600, 2400] {
            let move = try await player.reply(in: line, elo: level)
            try #require(line.board.legalMoves.contains(move))
            line.append(move)
        }
        await player.stop()
    }
}
#endif
