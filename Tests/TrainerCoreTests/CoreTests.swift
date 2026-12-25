import Foundation
import Testing
import TrainerCore

@Test func bothPerspectives() {
    for side in BoardPerspective.allCases {
        for cell in 0..<64 {
            let file = Array("abcdefgh")[side == .white ? cell % 8 : 7 - cell % 8]
            let rank = side == .white ? 8 - cell / 8 : cell / 8 + 1
            #expect(side.label(at: cell) == "\(file)\(rank)")
            #expect(side.cell(for: side.square(at: cell)) == cell)
            #expect(side.square(at: cell) == 63 - side.square(at: 63 - cell))
        }
    }
    #expect(BoardPerspective.white.label(at: 60) == "e1")
    #expect(BoardPerspective.black.label(at: 59) == "e8")
}

@Test func rejectsDirectory() async {
    await #expect(throws: EngineProbe.Failure.invalidFile) {
        try await EngineProbe.check(URL(fileURLWithPath: "/"))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
func realStockfish() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
    let engine = URL(fileURLWithPath: path)
    let name = try await EngineProbe.check(engine)
    #expect(name.hasPrefix("Stockfish"))
    print("Verified handshake, search, stop and quit with \(name)")
}

private func withFixture(_ script: String, run: (URL) async throws -> Void) async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(("#!/bin/sh\n" + script).utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    try await run(file)
}

@Test func rejectsWrongEngine() async throws {
    try await withFixture("read request\necho 'id name Other'\necho uciok\nread end") { file in
        await #expect(throws: EngineProbe.Failure.wrongEngine) {
            try await EngineProbe.check(file)
        }
    }
}

@Test func timesOutWhenEngineIsSilent() async throws {
    try await withFixture("read request\nread end") { file in
        await #expect(throws: EngineProbe.Failure.timedOut) {
            try await EngineProbe.check(file, timeout: .milliseconds(100))
        }
    }
}

@Test func cancelDuringHandshake() async throws {
    try await withFixture("read request\nread end") { file in
        let probe = Task { try await EngineProbe.check(file) }
        try await Task.sleep(for: .milliseconds(100))
        probe.cancel()
        await #expect(throws: CancellationError.self) { try await probe.value }
    }
}
