import CBlunderstudy
import Foundation

/// Store a legally replayed PGN main line in the same format the reference index reads.
enum ReferenceReplay {
    static func data(_ moves: [Move]) throws -> Data {
        guard (1...4096).contains(moves.count) else { throw StorageError("Invalid reference game length.") }
        var data = Data(count: moves.count * 2)
        let status = moves.map(\.wire).withUnsafeBufferPointer { input in
            data.withUnsafeMutableBytes { bytes in
                st_pack_moves(input.baseAddress, input.count, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
        }
        guard status == 1 else { throw StorageError("Invalid reference move.") }
        return data
    }
}
