import Foundation

public struct LabStudy: Sendable {
    let source: LabSource
    let line: LabLine
    let original: Data

    public static func parse(name: String, original: Data, ply: Int) async throws -> Self {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(label.count), original.count <= 1_048_576,
              let text = String(data: original, encoding: .utf8) else { throw LabError.invalid }
        let line: LabLine
        if ply == 0, let fen = try? Position(fen: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            line = try LabLine(start: fen)
        } else {
            let report = PGN.parse(original)
            try Task.checkCancellation()
            guard report.errors.isEmpty, report.games.count == 1, let game = report.games.first,
                  game.positions.indices.contains(ply) else { throw LabError.invalid }
            line = try LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply)))
        }
        guard line.board.labEnding, line.ended == nil, line.clock <= line.moves.count else { throw LabError.invalid }
        return Self(source: .study(label), line: line, original: original)
    }
}

public struct LabScan: Codable, Sendable, Equatable {
    var cursor = -1
    public internal(set) var checked = 0
    public internal(set) var rejected = 0
    public internal(set) var complete = false
}

struct LabEntry: Codable, Sendable, Equatable {
    let seed: LabExercise
    var original: Data?
    var reserved: Bool
    var added: Date?
    var metadata: LabMetadata?

    // A manual save can share a family with a held-back reference. The
    // older catalog inherited that flag even for an explicit import.
    var heldBack: Bool { reserved && seed.savedByPlayer != true }

    func matches(_ exercise: LabExercise, original: Data?) -> Bool {
        seed.source == exercise.source && seed.line.key == exercise.line.key &&
            seed.line.moves == exercise.line.moves && seed.line.boards.first == exercise.line.boards.first &&
            self.original == original
    }
}

struct LabCatalog: Codable, Sendable, Equatable {
    var entries = [LabEntry]()
    var scans = [String:LabScan]()
    var deferred: [LabSource:Date]?

    mutating func add(_ seed: LabExercise, original: Data? = nil, reserve: Bool = false,
                      metadata: LabMetadata? = nil) {
        if entries.contains(where: { $0.matches(seed, original: original) }) { return }
        let held = entries.first { $0.seed.line.board.labFamily == seed.line.board.labFamily }?.reserved ?? reserve
        entries.append(LabEntry(seed: seed, original: original, reserved: held && seed.savedByPlayer != true,
                                added: .now, metadata: metadata))
    }
}

public struct LabPositionGroup: Identifiable, Sendable {
    public let id: String
    public let choices: [LabExercise]
}

extension LabSource {
    public var collection: String? {
        if case .reference(let digest, _, _) = self { return digest }
        return nil
    }
}

extension LabBook {
    public func scan(_ digest: String) -> LabScan { catalog?.scans[digest] ?? LabScan() }

    public func positions(linked: Set<String>) -> [LabPositionGroup] {
        let available = (catalog?.entries ?? []).filter { row in
            !row.heldBack && (row.seed.source.collection.map(linked.contains) ?? true)
        }.map(\.seed)
        let groups = Dictionary(grouping: available, by: { $0.line.key })
        var seen = Set<String>()
        return available.compactMap { seed in
            guard seen.insert(seed.line.key).inserted, let choices = groups[seed.line.key] else { return nil }
            return LabPositionGroup(id: seed.line.key, choices: choices)
        }
    }

    public func hasSaved(game: String, ply: Int) -> Bool {
        catalog?.entries.contains { $0.seed.source == .personal(game, ply) } == true
    }

    var seenPositions: Set<String> {
        var keys = Set(cards.values.map { $0.exercise.line.key })
        for run in history {
            for board in run.line.boards.dropFirst(run.start) {
                keys.insert(board.referenceKey.base64EncodedString())
            }
        }
        return keys
    }

    mutating func insert(_ seed: LabExercise, original: Data? = nil, metadata: LabMetadata? = nil) {
        if catalog == nil { catalog = LabCatalog() }
        catalog?.add(seed, original: original, metadata: metadata)
    }
}

#if os(macOS)
extension ReferenceSource {
    public func originalGame(_ source: LabSource) async throws -> ReferenceGame {
        guard case .reference(let digest, let row, let ply) = source, digest == id else { throw LabError.changed }
        let location = ReferenceSummary(id: row, white: "", black: "", event: "", year: nil, result: "", ply: ply)
        let game = try await replay(location)
        try checkFile()
        return game
    }
}

extension EndgameTables {
    // Finish validating the whole record before accepting even its first move.
    func scanRows(_ rows: [ReferenceRecord], digest: String, from previous: LabScan,
                  capacity: Int) throws -> (LabScan, [LabExercise]) {
        guard verified() else { throw LabError.unavailable }
        var cursor = previous
        var results = [LabExercise]()
        for row in rows {
            try Task.checkCancellation()
            guard row.id > cursor.cursor else { throw LabError.changed }
            cursor.cursor = row.id
            cursor.checked += 1
            let game: ReferenceGame
            do {
                game = try ReferenceGame(row)
            } catch {
                try Task.checkCancellation()
                cursor.rejected += 1
                continue
            }
            let moves = game.moves, boards = game.positions
            var line = try LabLine(start: boards[0])
            for i in moves.indices where boards[i].smallEnding && boards[i].legalMoves.count > 1 {
                try Task.checkCancellation()
                guard line.advance(to: i, in: moves) else { break }
                do {
                    let seed = try exercise(line, source: .reference(digest, row.id, i)).linked(to: game)
                    results.append(seed)
                    break
                } catch LabError.noGoal { continue }
                catch LabError.invalid { continue }
            }
            if results.count >= capacity { break }
        }
        return (cursor, results)
    }
}
#endif
