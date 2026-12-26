#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct ReferencePackTests {
    private let broadcasts = ReferencePack.all.first { $0.id == "broadcast-2026-11" }!
    private let rapid = ReferencePack.all.first { $0.id == "rapid-2025-01-prefix" }!

    @Test func requiresPinnedArchiveAndExactRange() throws {
        func response(_ pack: ReferencePack, status: Int, range: String? = nil,
                      size: Int64? = nil) throws -> HTTPURLResponse {
            var headers = ["Content-Length": String(size ?? pack.bytes)]
            headers["Content-Range"] = range
            return try #require(HTTPURLResponse(url: pack.sourceURL, statusCode: status,
                                               httpVersion: "HTTP/1.1", headerFields: headers))
        }
        #expect(broadcasts.request.value(forHTTPHeaderField: "Range") == nil)
        #expect(rapid.request.value(forHTTPHeaderField: "Range") == "bytes=0-16777215")
        #expect(broadcasts.license == "CC BY-SA 4.0")
        #expect(rapid.license == "CC0 1.0")
        #expect(try broadcasts.accepts(response(broadcasts, status: 200)))
        #expect(try !broadcasts.accepts(response(broadcasts, status: 206)))
        #expect(try !broadcasts.accepts(response(broadcasts, status: 200, size: broadcasts.bytes - 1)))
        let range = "bytes 0-16777215/32870953370"
        let valid = try response(rapid, status: 206, range: range)
        #expect(rapid.accepts(valid))
        #expect(!broadcasts.accepts(valid))
        #expect(try !rapid.accepts(response(rapid, status: 200)))
        #expect(try !rapid.accepts(response(rapid, status: 206)))
        #expect(try !rapid.accepts(response(rapid, status: 206, range: range, size: rapid.bytes + 1)))
        #expect(try !rapid.accepts(response(rapid, status: 206, range: "bytes 1-16777216/32870953370")))
    }

    @Test func selectsClubRapidWithoutConstrainingBroadcasts() throws {
        func game(_ overrides: [String: String] = [:]) throws -> ReferenceReplay {
            let defaults = [
                "Site": "https://lichess.org/Ab12Cd34", "TimeControl": "600+0", "Termination": "Normal",
                "White": "PlayerA", "Black": "PlayerB", "WhiteElo": "1200", "BlackElo": "1799"
            ]
            let headers = defaults.merging(overrides) { _, new in new }
                .map { "[\($0.key) \"\($0.value)\"]" }.joined(separator: "\n")
            let pgn = "[Event \"Rated Rapid game\"]\n\(headers)\n\n1. e4 e5 2. Nf3 1-0\n"
            var chunks = [Data(pgn.utf8)].makeIterator()
            var record: ReferenceReplay?
            try PGN.stream(read: { chunks.next() }) { record = $0 }
            return try #require(record)
        }
        #expect(try rapid.includes(game()))
        #expect(try rapid.includes(game(["TimeControl": "900+10", "Termination": "Time forfeit"])))
        for mismatch in [
            ["TimeControl": "180+2"], ["TimeControl": "900+15"], ["TimeControl": "600++0"],
            ["WhiteElo": "1199"], ["BlackElo": "1800"], ["BlackElo": "?"],
            ["WhiteTitle": "BOT"], ["BlackTitle": "BOT"], ["White": "Anonymous"],
            ["Site": "https://lichess.org/Ab12Cd34/white"], ["Site": "https://lichess.org/Ab12Cd34?extra"],
            ["Site": "https://lichess.org.example/Ab12Cd34"], ["Site": "https://lichess.org/Ab12Cd3!"],
            ["Site": "Elsewhere", "Link": "https://lichess.org/Ab12Cd34"]
        ] {
            let record = try game(mismatch)
            #expect(!rapid.includes(record))
            #expect(broadcasts.includes(record))
        }
    }

    @Test func cancelledDownloadNeverStarts() async {
        let pack = rapid
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await pack.downloadPGN(in: scratch)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Explicit opt-in. Exercises both real responses, archive hashes, zstd,
    /// rejection of partial PGNs and the final complete-record hashes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_REFERENCE_PACKS"] == "1"))
    func publicArchiveDownloads() async throws {
        let files = FileManager.default
        for pack in ReferencePack.all {
            let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: scratch) }
            let pgn = try await pack.downloadPGN(in: scratch)
            let attributes = try files.attributesOfItem(atPath: pgn.path)
            let expected = pack == rapid ? 120_717_189 : 159_878_225
            #expect((attributes[.size] as? NSNumber)?.intValue == expected)
        }
    }
}
#endif
