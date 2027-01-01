import Foundation

/// A path is an ordered move prefix relative to one immutable source position.
/// Transpositions match in search but never alias annotations.
public struct StudyNode: Codable, Sendable, Identifiable, Equatable {
    public let id: [String]
    public internal(set) var note = ""
    // A legacy note is one comment. Only retain explicit boundaries for
    // multiple comments until the player rewrites the note.
    var commentParts: [String]?
    public internal(set) var beforeComments: [String]?
    public internal(set) var nags: [Int]?
    public internal(set) var check: Assessment?
    public internal(set) var checked: Date?
}

public struct Study: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let gameID: String?
    public let document: StudyDocument?
    public internal(set) var exchange: StudyExchangeInfo?
    public let ply: Int
    public var repertoireSide: BoardPerspective?
    public let created: Date
    public internal(set) var updated: Date
    public var metadata: LabMetadata
    public var title: String {
        get { metadata.title }
        set { metadata.title = newValue }
    }
    public var collection: String {
        get { metadata.collection }
        set { metadata.collection = newValue }
    }
    public internal(set) var nodes = [StudyNode(id: [])]
    public internal(set) var path = [String]()
    public internal(set) var returns = 0
    public internal(set) var lastResumeSeconds: Double?
    public var source: Exercise? { gameID.map { .game($0, ply) } }
    public var note: String {
        get { nodes.first { $0.id == path }?.note ?? "" }
        set {
            if let index = nodes.firstIndex(where: { $0.id == path }) {
                nodes[index].note = String(newValue.prefix(4096))
                nodes[index].commentParts = nil
            }
        }
    }

    public init?(item: LibraryGame, ply: Int, title: String, now: Date = .now) {
        guard item.game.positions.indices.contains(ply) else { return nil }
        id = UUID()
        gameID = item.id
        document = nil
        self.ply = ply
        metadata = LabMetadata(title: String(title.prefix(160)))
        created = now
        updated = now
    }

    public init(position: Position, metadata: LabMetadata, captured: Bool = false,
                annotatedPGN: String? = nil, now: Date = .now) throws {
        id = UUID()
        gameID = nil
        ply = 0
        created = now
        updated = now
        self.metadata = try metadata.checked(notebook: true)
        document = StudyDocument(fen: position.fen, captured: captured, original: annotatedPGN,
                                 title: self.metadata.title, source: self.metadata.source,
                                 author: self.metadata.author, location: self.metadata.location)
        if let annotatedPGN {
            guard !captured, annotatedPGN.utf8.count <= StudyDocument.importLimit else { throw LabError.invalid }
            try seedPGN(annotatedPGN, in: nil)
        }
    }

    public func children(of parent: [String]) -> [StudyNode] {
        nodes.filter { $0.id.count == parent.count + 1 && $0.id.starts(with: parent) }
    }

    public func position(in item: LibraryGame?, at prefix: [String]? = nil) -> Position? {
        let root: Position
        if let item, gameID == item.id, document == nil, item.game.positions.indices.contains(ply) {
            root = item.game.positions[ply]
        } else if item == nil, gameID == nil, ply == 0, let document, let board = try? Position(fen: document.fen) {
            root = board
        } else { return nil }
        let moves = prefix ?? path
        return moves.isEmpty ? root : root.replay(moves)?.last?.position
    }

    public func legalLine(in item: LibraryGame?, at prefix: [String]? = nil) throws -> LabLine {
        guard let root = position(in: item, at: []),
              let frames = root.replay(prefix ?? path) else { throw LabError.invalid }
        let prefixMoves = item.map { Array($0.game.moves.prefix(ply)) } ?? []
        return try LabLine(start: item?.game.positions.first ?? root, moves: prefixMoves + frames.map(\.move))
    }

    public mutating func go(_ target: [String]) {
        if nodes.contains(where: { $0.id == target }) { path = target }
    }

    public mutating func add(_ move: Move, in item: LibraryGame?) throws {
        try add([move], in: item)
    }

    /// Validate the history once and commit only a complete line.
    public mutating func add(_ moves: [Move], in item: LibraryGame?) throws {
        guard path.count + moves.count <= 128 else {
            throw StorageError("A study line can contain at most 128 half-moves.")
        }
        var line = try legalLine(in: item)
        var next = self
        for move in moves {
            guard line.ended == nil, line.board.legalMoves.contains(move) else { throw LabError.invalid }
            line.append(move)
            next.path.append(move.uci)
            if !next.nodes.contains(where: { $0.id == next.path }) {
                guard next.nodes.count < 512 else {
                    throw StorageError("A study can contain at most 511 moves across all lines.")
                }
                next.nodes.append(StudyNode(id: next.path))
            }
        }
        self = next
    }

    public mutating func removeBranch() {
        guard !path.isEmpty else { return }
        let branch = path
        nodes.removeAll { $0.id.starts(with: branch) }
        path.removeLast()
    }

    public mutating func reorderBranch(by step: Int) {
        guard !path.isEmpty, step == -1 || step == 1 else { return }
        let siblings = nodes.indices.filter { nodes[$0].id.count == path.count && nodes[$0].id.dropLast() == path.dropLast() }
        guard let index = siblings.firstIndex(where: { nodes[$0].id == path }),
              siblings.indices.contains(index + step) else { return }
        nodes.swapAt(siblings[index], siblings[index + step])
    }

    public mutating func promoteBranch() {
        guard !path.isEmpty, let index = nodes.firstIndex(where: { $0.id == path }),
              let first = nodes.firstIndex(where: { $0.id.dropLast() == path.dropLast() && !$0.id.isEmpty }),
              first != index else { return }
        nodes.swapAt(first, index)
    }

    public mutating func record(_ result: Assessment, at target: [String], in item: LibraryGame?, now: Date = .now) throws {
        guard let uci = target.last, let i = nodes.firstIndex(where: { $0.id == target }),
              let board = position(in: item, at: Array(target.dropLast())), let move = board.parse(uci),
              Decision.validate(result, on: board, for: move) else { throw LabError.invalid }
        nodes[i].check = result
        nodes[i].checked = now
    }

    public func matches(_ board: Position, in item: LibraryGame) -> [Int] {
        item.game.positions.indices.filter { item.game.positions[$0].practiceKey == board.practiceKey }
    }

    public func matchingDecisions(_ board: Position, in item: LibraryGame) -> [GameMoment] {
        matches(board, in: item).filter { item.game.moves.indices.contains($0) }.map { GameMoment(item: item, ply: $0) }
    }

    public func canPractice(_ item: LibraryGame) -> Bool {
        item.id == gameID && item.game.moves.indices.contains(ply) && item.game.positions[ply].turn == item.side
    }

    func valid(in item: LibraryGame?, hidden: Set<String> = []) -> Bool {
        guard (try? metadata.checked(notebook: true, allowEmptyTitle: true)) != nil,
              document?.valid != false, validExchange(in: item), nodes.count <= 512, returns >= 0,
              lastResumeSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
              nodes.first?.id == [], nodes.first?.check == nil else { return false }
        let paths = Set(nodes.map(\.id))
        guard paths.count == nodes.count, paths.contains(path) else { return false }
        var boards = [[String]: LabLine]()
        guard let root = try? legalLine(in: item, at: []), hidden.isEmpty || !hidden.contains(root.board.practiceKey) else { return false }
        boards[[]] = root
        for node in nodes.sorted(by: { $0.id.count < $1.id.count }) {
            guard node.note.count <= 4096, node.id.count <= 128, (node.check == nil) == (node.checked == nil) else { return false }
            guard let uci = node.id.last else { continue }
            guard var parent = boards[Array(node.id.dropLast())], parent.ended == nil,
                  let move = parent.board.parse(uci), move.uci == uci,
                  node.check.map({ Decision.validate($0, on: parent.board, for: move) }) ?? true else { return false }
            parent.append(move)
            if !hidden.isEmpty && hidden.contains(parent.board.practiceKey) { return false }
            boards[node.id] = parent
        }
        return true
    }
}

public extension Practice {
    var studies: [Study] { notebook ?? [] }

    func preparedMove(in item: LibraryGame, board: Position) -> String? {
        repertoire?[OpeningID(pool: MaterialPool(item), key: board.practiceKey)]?.move
    }

    mutating func removeStudy(_ id: UUID) {
        notebook?.removeAll { $0.id == id }
        studyCards?.removeAll { $0.studyID == id }
    }

    mutating func removeCollection(_ name: String) {
        guard !name.isEmpty, var all = notebook else { return }
        for i in all.indices where all[i].collection == name { all[i].collection = "" }
        notebook = all
    }
}

public extension Library {
    @discardableResult
    func saveStudy(_ value: Study, resumeSeconds: Double? = nil, now: Date = .now,
                   replacing expected: Date? = nil, restoring snapshot: StudyEditSnapshot? = nil,
                   scheduling drill: StudyDrill? = nil) -> Bool {
        if let drill {
            guard drill.studyID == value.id,
                  drill.decisions.allSatisfy({ $0.exists(in: value) }) else { return false }
        }
        let item = value.gameID.flatMap { gamesByID[$0] }
        guard value.valid(in: item, hidden: hiddenLabBoards), let board = value.position(in: item) else { return false }
        var copy = value
        let previous = practice.studies.first { $0.id == value.id }
        if let expected, previous?.updated != expected { return false }
        if let previous {
            guard previous.source == value.source, previous.document == value.document,
                  previous.created == value.created else { return false }
            copy.returns = previous.returns
            copy.lastResumeSeconds = previous.lastResumeSeconds
            if let resumeSeconds, resumeSeconds.isFinite && resumeSeconds >= 0 {
                copy.returns += 1
                copy.lastResumeSeconds = resumeSeconds
            }
        }
        copy.updated = now
        return edit { state in
            if state.notebook == nil { state.notebook = [] }
            if let index = state.studies.firstIndex(where: { $0.id == copy.id }) {
                state.notebook?[index] = copy
            } else { state.notebook?.append(copy) }
            if let previous, previous.nodes.count > copy.nodes.count || snapshot != nil {
                state.updateStudyCards(for: copy, previous: previous, restoring: snapshot)
            }
            if let drill { state.enroll(drill, at: now) }
            if previous?.path != copy.path || resumeSeconds != nil {
                state.exposeStudy(copy, board: board, ply: copy.path.count, at: now)
            }
        }
    }
}

struct StudyViewRecord: Codable, Sendable, Equatable {
    let gameID: String?
    let board: String
    let at: Date
}

extension ObservationLog {
    mutating func studyView(_ gameID: String?, board: Position, at now: Date) {
        if studyViews == nil { studyViews = [] }
        let key = board.practiceKey
        if studyViews?.contains(where: { $0.gameID == gameID && $0.board == key }) == false {
            studyViews?.append(StudyViewRecord(gameID: gameID, board: key, at: now))
        }
        disclose(key, at: now)
    }
}

extension Study {
    // Schema 21 stored title and collection directly. Preserve every existing
    // UUID, node, timestamp and game reference while expanding their metadata.
    private enum LegacyKeys: CodingKey { case title, collection }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        gameID = try values.decodeIfPresent(String.self, forKey: .gameID)
        document = try values.decodeIfPresent(StudyDocument.self, forKey: .document)
        exchange = try values.decodeIfPresent(StudyExchangeInfo.self, forKey: .exchange)
        ply = try values.decode(Int.self, forKey: .ply)
        repertoireSide = try values.decodeIfPresent(BoardPerspective.self, forKey: .repertoireSide)
        created = try values.decode(Date.self, forKey: .created)
        updated = try values.decode(Date.self, forKey: .updated)
        if let details = try values.decodeIfPresent(LabMetadata.self, forKey: .metadata) {
            metadata = details
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            metadata = LabMetadata(title: try legacy.decode(String.self, forKey: .title))
            metadata.collection = try legacy.decode(String.self, forKey: .collection)
        }
        nodes = try values.decode([StudyNode].self, forKey: .nodes)
        path = try values.decode([String].self, forKey: .path)
        returns = try values.decode(Int.self, forKey: .returns)
        lastResumeSeconds = try values.decodeIfPresent(Double.self, forKey: .lastResumeSeconds)
    }
}
