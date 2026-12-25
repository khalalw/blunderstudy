import CBlunderstudy
import Foundation

/// Legally replayed native main line. Reference games have no
/// assigned player, library identifier, grade or automatic analysis job.
public struct ReferenceGame: Sendable {
    public let positions: [Position]
    public let moves: [Move]
    public let san: [String]
    public let lichessID: String?

    init(_ row: ReferenceRecord) throws {
        lichessID = row.lichessID
        let start = try row.initial
        let steps = try row.steps(from: start)
        positions = [start] + steps.map { Position($0.board) }
        moves = steps.map { Move($0.move) }
        san = steps.map(\.notation)
    }
}

struct ReferenceRecord: Decodable, Sendable {
    let id: Int
    let fen: String?
    let result: String
    let plies: Int
    let data: Data?
    let white: String?
    let black: String?
    let event: String?
    let year: Int?
    var lichessID: String? = nil

    var summary: ReferenceSummary {
        ReferenceSummary(id: id, white: white ?? "?", black: black ?? "?", event: event ?? "?", year: year, result: result, lichessID: lichessID)
    }

    fileprivate var initial: Position {
        get throws {
            guard (1...4096).contains(plies), ["1-0", "0-1", "1/2-1/2"].contains(result) else { throw Self.invalid }
            return try fen.map { try Position(fen: $0) } ?? Position()
        }
    }

    private static let invalid = StorageError("Unsupported or illegal reference game.")
    private var score: Int8 { result == "1-0" ? 1 : result == "0-1" ? -1 : 0 }

    fileprivate func steps(from start: Position) throws -> [STStep] {
        guard let data else { throw Self.invalid }
        var steps = [STStep](repeating: STStep(), count: plies)
        let status = data.withUnsafeBytes { bytes in
            steps.withUnsafeMutableBufferPointer { buffer in
                st_reference(start.native.state, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                             score, buffer.baseAddress, buffer.count)
            }
        }
        guard status == 1 else { throw Self.invalid }
        return steps
    }
}

public struct ReferenceSummary: Identifiable, Decodable, Sendable {
    public let id: Int
    public let white: String
    public let black: String
    public let event: String
    public let year: Int?
    public let result: String
    public var ply = 0
    var lichessID: String? = nil
    enum CodingKeys: CodingKey { case id, white, black, event, year, result }
}

public struct ReferenceFilter: Hashable, Sendable {
    public var player = ""
    public var event = ""
    public var year = ""
    public var result = ""
    public init() {}
}

extension ReferenceRecord {
    func firstMatch(allowed: [UInt16], turn: UInt8, isolated: UInt8) throws -> ReferenceSummary? {
        let start = try initial
        guard let data, data.count == 2 * plies else { throw Self.invalid }
        let status = data.withUnsafeBytes { bytes in
            allowed.withUnsafeBufferPointer { rules in
                st_pattern(start.native.state, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                           score, rules.baseAddress, rules.count, turn, isolated)
            }
        }
        if status == -1 { return nil }
        guard (1...plies + 1).contains(Int(status)) else { throw Self.invalid }
        var match = summary
        match.ply = Int(status) - 1
        return match
    }

    struct Entry: Equatable {
        let key: Data
        let ply: Int
        let next: String
    }

    /// Build a whole game before publishing any hit. A malformed suffix
    /// invalidates the entire record, including its opening position.
    func indexEntries() throws -> [Entry] {
        let start = try initial
        guard let data else { throw Self.invalid }
        var hits = [STHit](repeating: STHit(), count: plies + 1)
        let status = data.withUnsafeBytes { bytes in
            hits.withUnsafeMutableBufferPointer { buffer in
                st_index(start.native.state, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                         score, buffer.baseAddress, buffer.count)
            }
        }
        guard status == 1 else { throw Self.invalid }
        var seen = Set<Data>()
        return hits.enumerated().compactMap { ply, hit in
            let key = hit.positionKey
            guard seen.insert(key).inserted else { return nil }
            return Entry(key: key, ply: ply, next: ply == plies ? "" : Move(hit.move).uci)
        }
    }
}
