import Foundation

/// A chapter is a finite tree of occurrences. Equal positions provide jump
/// links only. Following a link selects the target's own notes and legal prefix.
public struct StudyLineGraph: Sendable {
    public struct Node: Identifiable, Sendable {
        public let id: [String]
        public let label: String
        public let main: Bool
        public let children: [[String]]
        fileprivate let key: String
    }

    public struct Placement: Identifiable, Sendable {
        public var id: [String] { node.id }
        public let node: Node
        public let row: Int
        public let parentRow: Int
    }

    public struct ShortBranch: Identifiable, Sendable {
        public let id: [String]
        public let moves: Int
    }

    // Count only the player's moves since the last split. The common
    // opening can otherwise hide a sideline that has no reply at all.
    public private(set) var shortBranches = [ShortBranch]()

    private var nodes = [[String]: Node]()
    private var occurrences = [String: [[String]]]()
    public var positionCount: Int { occurrences.count }

    public init(study: Study, item: LibraryGame?, hidden: Set<String> = []) throws {
        try self.init(study: study, item: item, hidden: hidden) { _, _, _ in }
    }

    // Inspect each legal occurrence during replay without keeping a history per node.
    init(study: Study, item: LibraryGame?, hidden: Set<String>,
         inspect: (_ line: LabLine, _ key: String, _ leaf: Bool) -> Void) throws {
        try Task.checkCancellation()
        let root = try study.legalLine(in: item, at: [])
        var branches = [[String]: [[String]]]()
        for node in study.nodes where !node.id.isEmpty {
            branches[Array(node.id.dropLast()), default: []].append(node.id)
        }
        func visit(_ path: [String], _ line: LabLine, label: String, main: Bool, moves: Int) throws {
            try Task.checkCancellation()
            let key = line.board.practiceKey
            guard nodes[path] == nil, !hidden.contains(key) else { throw LabError.invalid }
            let children = branches[path] ?? []
            inspect(line, key, children.isEmpty)
            nodes[path] = Node(id: path, label: label, main: main, children: children, key: key)
            occurrences[key, default: []].append(path)
            if children.isEmpty, study.repertoireSide != nil, !path.isEmpty, moves < 3, line.ended == nil {
                shortBranches.append(ShortBranch(id: path, moves: moves))
            }
            let nextCount = (children.count > 1 ? 0 : moves) + (line.board.turn == study.repertoireSide ? 1 : 0)
            for (i, child) in children.enumerated() {
                guard line.ended == nil, let token = child.last,
                      let move = line.board.parse(token), move.uci == token else { throw LabError.invalid }
                let number = String(line.board.fullmoveNumber) + (line.board.turn == .white ? "." : "…")
                var next = line
                next.append(move)
                try visit(child, next, label: number + line.board.san(move), main: main && i == 0, moves: nextCount)
            }
        }
        try visit([], root, label: "Start", main: true, moves: 0)
        guard nodes.count == study.nodes.count else { throw LabError.invalid }
        // A later move order may already cover an earlier leaf.
        shortBranches = shortBranches.filter { branch in
            otherPaths(to: branch.id).allSatisfy { branches[$0] == nil }
        }
        shortBranches.sort { $0.moves < $1.moves }
    }

    public func otherPaths(to path: [String]) -> [[String]] {
        guard let node = nodes[path] else { return [] }
        return occurrences[node.key, default: []].filter { $0 != path }
    }

    public func notation(_ path: [String]) -> String {
        guard !path.isEmpty else { return "Start" }
        return path.indices.compactMap { nodes[Array(path.prefix($0 + 1))]?.label }.joined(separator: " ")
    }

    /// A main continuation stays on its parent's row. A sibling starts just
    /// below the preceding subtree, including all of that subtree's sidelines.
    public func layout(folded: Set<[String]> = []) -> [Placement] {
        var result = [Placement]()
        var row = 0
        func place(_ path: [String], parent: Int) {
            guard let node = nodes[path] else { return }
            let here = row
            result.append(Placement(node: node, row: here, parentRow: parent))
            guard !folded.contains(path) else { return }
            for (i, child) in node.children.enumerated() {
                if i > 0 { row += 1 }
                place(child, parent: here)
            }
        }
        place([], parent: 0)
        return result
    }
}

/// Look up chapter continuations without converting them into game-based
/// preparations. The same board may have distinct replies by move order.
public struct OpeningChapters: Sendable {
    public struct Match: Hashable, Sendable {
        public let studyID: UUID
        public let path: [String]
        public let notation: String
        public let replies: [Move]
    }

    public private(set) var matches = [OpeningID: [Match]]()

    public init(entries: [OpeningEntry], studies: [Study], games: [String: LibraryGame],
                side: BoardPerspective, pool: MaterialPool, hidden: Set<String>) throws {
        let targets = Dictionary(entries.filter { $0.id.pool == pool && $0.position.turn == side }.map { ($0.id.key, $0) },
                                 uniquingKeysWith: { first, _ in first })
        guard !targets.isEmpty else { return }
        for study in studies where study.repertoireSide == side {
            try Task.checkCancellation()
            let source = study.gameID.flatMap { games[$0] }
            if let source, MaterialPool(source) != pool { continue }
            guard let graph = try? StudyLineGraph(study: study, item: source, hidden: hidden) else {
                try Task.checkCancellation()
                continue
            }
            for point in graph.layout() {
                guard let entry = targets[point.node.key] else { continue }
                let replies = point.node.children.compactMap { $0.last.flatMap(entry.position.parse) }
                let match = Match(studyID: study.id, path: point.id, notation: graph.notation(point.id), replies: replies)
                matches[entry.id, default: []].append(match)
            }
        }
    }
}

public extension OpeningEntry {
    func overlaps(_ hidden: Set<String>) -> Bool {
        guard !hidden.isEmpty else { return false }
        return example.item.game.positions.prefix(example.ply + 1).contains { hidden.contains($0.practiceKey) }
    }

    /// Retain the completed game link and every move leading to this decision.
    /// A prepared reply is a proposed branch, never an assertion it was played.
    func makeChapter(adding response: Move? = nil) throws -> Study {
        let source = example.item
        guard var study = Study(item: source, ply: 0, title: String(notation.prefix(160))) else { throw LabError.invalid }
        study.repertoireSide = source.side
        study.metadata.phase = .opening
        for move in path { try study.add(move, in: source) }
        if let reply = response ?? prepared {
            let decision = study.path
            try study.add(reply, in: source)
            study.go(decision)
        }
        return study
    }
}

/// Follow the recorded game against today's saved responses and chapter
/// branches. Being outside the line says nothing about memory or move quality.
public struct PreparationDeparture: Sendable {
    public let moment: GameMoment
    public let expected: [Move]
    public let grade: Assessment.Grade?
    public var outsideReply: Bool { expected.isEmpty }

    public static func first(in item: LibraryGame, sources: [String: LibraryGame], practice: Practice,
                             analyses: [String: GameAnalysis], hidden: Set<String>) throws -> Self? {
        guard item.game.positions.first == Position(), sources[item.id]?.side == item.side,
              sources[item.id]?.game.moves == item.game.moves else { return nil }
        let pool = MaterialPool(item)
        var replies = [String: Set<String>]()
        for study in practice.studies where study.repertoireSide == item.side {
            try Task.checkCancellation()
            let source = study.gameID.flatMap { sources[$0] }
            if study.gameID != nil {
                guard let source, MaterialPool(source) == pool, analyses[source.id]?.disputed(study.ply) != true else { continue }
            }
            guard let graph = try? StudyLineGraph(study: study, item: source, hidden: hidden) else {
                try Task.checkCancellation()
                continue
            }
            for point in graph.layout() where !point.node.children.isEmpty {
                replies[point.node.key, default: []].formUnion(point.node.children.compactMap(\.last))
            }
        }

        var followed = false
        for ply in item.game.moves.indices.prefix(20) {
            try Task.checkCancellation()
            let board = item.game.positions[ply]
            guard !hidden.contains(board.practiceKey), analyses[item.id]?.disputed(ply) != true else { return nil }
            guard board.turn == item.side else { continue }
            guard !practice.insightDisputed(.game(item.id, ply)) else { return nil }
            var known = replies[board.practiceKey] ?? []
            if let saved = practice.repertoire?[OpeningID(pool: pool, key: board.practiceKey)] {
                known.insert(saved.move)
            }
            let moves = known.sorted().compactMap(board.parse)
            let moment = GameMoment(item: item, ply: ply)
            if moves.contains(item.game.moves[ply]) { followed = true; continue }
            if moves.isEmpty {
                guard ply > 0, board.legalMoves.count > 1 else { continue }
                let prior = item.game.positions[ply - 1]
                guard followed || replies[prior.practiceKey] != nil else { continue }
            }
            return Self(moment: moment, expected: moves, grade: moment.grade(in: analyses))
        }
        return nil
    }
}
