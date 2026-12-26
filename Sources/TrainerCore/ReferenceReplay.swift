import CBlunderstudy
import Foundation

/// Only the fields needed to select and store a streamed reference game.
struct ReferenceReplay {
    let id: String
    let raw: Data
    let tags: [String: String]
    let packed: Data
    var plies: Int { packed.count / 2 }

    static func pack(_ tokens: [String], from start: Position) throws -> (moves: Data, final: Position) {
        guard (1...4096).contains(tokens.count) else { throw StorageError("Invalid reference game length.") }
        let line = tokens.joined(separator: " ")
        var data = Data(count: tokens.count * 2)
        let final = data.withUnsafeMutableBytes { bytes in
            line.withCString {
                st_pack_mainline(start.native.state, $0, line.utf8.count, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
        }
        guard final.fullmove != 0 else { throw StorageError("Invalid reference move.") }
        return (data, Position(final))
    }
}
