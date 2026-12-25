import Foundation

private let mismatch = StorageError("This PGN does not match the starting position and played game. Import it as a separate study.")
private let invalidFields = StorageError("Check header names, duplicate tags, glyphs ($0–$255) and comment lengths.")

public enum StudyShareMode: String, CaseIterable, Sendable {
    case privateCopy = "Moves only"
    case analysis = "Analysis with notes"
    case annotated = "Edited PGN"
    case original = "Original PGN"
}

extension Study {
    public var mainLine: [String] {
        var current = [String]()
        while let next = children(of: current).first { current = next.id }
        return current
    }

    public var hasPlayedLine: Bool { exchange?.played != nil }

    private static func fixed(_ name: String) -> Bool {
        ["setup", "fen", "result", PGN.studyTag.lowercased(),
         "variant", "termination", "status", "gamestatus"].contains(name.lowercased())
    }

    public var editableTags: [StudyTag] {
        (exchange?.tags ?? []).filter { !Self.fixed($0.name) }
    }

    func validExchange(in item: LibraryGame?) -> Bool {
        guard nodes.allSatisfy(\.validComments) else { return false }
        guard let data = exchange else { return true }
        guard data.tags.count <= 512, data.tags.allSatisfy(\.valid),
              Set(data.tags.map(\.name)).count == data.tags.count,
              data.tags.reduce(0, { $0 + $1.value.utf8.count }) <= StudyDocument.importLimit,
              data.returns.count <= 32, data.returns.allSatisfy({ $0.utf8.count <= StudyDocument.importLimit }),
              data.returns.reduce(0, { $0 + $1.utf8.count }) <= 4 * StudyDocument.importLimit,
              data.tags.first(where: { $0.name == "Result" }).map({ $0.value == data.result }) ?? true
        else { return false }
        if let played = data.played {
            guard ["1-0", "0-1", "1/2-1/2"].contains(data.result), played.count <= 128 else { return false }
            if let item { return ply == 0 && item.game.moves.map(\.uci) == played && item.game.tags["Result"] == data.result }
            return document?.original != nil && position(in: nil, at: played) != nil
        }
        return data.result == "*"
    }

    public mutating func editPGN(tags: [StudyTag], before: String, glyphs: [Int]) throws {
        guard !tags.contains(where: { Self.fixed($0.name) }),
              let i = nodes.firstIndex(where: { $0.id == path }) else { throw invalidFields }
        var next = self
        if tags != editableTags {
            var info = exchange ?? StudyExchangeInfo(tags: [], result: "*")
            // Retain source order, including fixed fields, when values change.
            var remaining = tags
            info.tags = info.tags.compactMap { tag in
                if Self.fixed(tag.name) { return tag }
                guard let n = remaining.firstIndex(where: { $0.name == tag.name }) else { return nil }
                return remaining.remove(at: n)
            } + remaining
            guard info.tags.count <= 512, info.tags.allSatisfy(\.valid),
                  Set(info.tags.map(\.name)).count == info.tags.count else { throw invalidFields }
            guard info.played != nil || info.independentAnalysis else {
                throw StorageError("An independent analysis cannot have a game link or status.")
            }
            next.exchange = info
        }
        if before != (nodes[i].beforeComments ?? []).joined(separator: "\n") {
            next.nodes[i].beforeComments = before.isEmpty ? nil : [before]
        }
        next.nodes[i].nags = glyphs.isEmpty ? nil : glyphs
        guard next.nodes[i].validComments else { throw invalidFields }
        self = next
    }

    public static func wholeGame(_ item: LibraryGame, collection: String = "") throws -> Study {
        guard var study = Study(item: item, ply: 0, title: "\(item.name(.white)) – \(item.name(.black))"),
              let text = String(data: item.game.raw, encoding: .utf8) ?? String(data: item.game.raw, encoding: .isoLatin1)
        else { throw mismatch }
        study.collection = collection
        try study.seedPGN(text, in: item)
        guard study.exchange?.played == item.game.moves.map(\.uci) else { throw mismatch }
        return study
    }

    mutating func seedPGN(_ text: String, in item: LibraryGame?) throws {
        guard text.utf8.count <= StudyDocument.importLimit else { throw StorageError("Each record must fit in 1 MB.") }
        let input = try StudyPGNInput(text)
        guard input.position.fen == position(in: item, at: [])?.fen else { throw mismatch }
        let (tree, info) = try input.tree(text)
        var next = self
        next.nodes = tree
        next.exchange = info
        guard next.valid(in: item) else { throw mismatch }
        self = next
    }

    public func canMerge(_ incoming: Study, in item: LibraryGame?) -> Bool {
        guard incoming.document?.original != nil, let other = incoming.exchange,
              position(in: item, at: [])?.fen == incoming.document?.fen else { return false }
        // Even a fragment can carry contradictory attribution. Consult the
        // source for game-linked fragments and pre-exchange notebook entries.
        let prior = exchange?.tags ?? []
        let original = prior.isEmpty ? document?.original.flatMap { try? StudyPGNInput($0).tags } : nil
        let own = original ?? prior
        if let a = exchange?.provider, let b = other.provider, a != b { return false }
        for key in ["White", "Black", "Date", "UTCDate", "UTCTime"] {
            if let a = own.first(where: { $0.name == key })?.value ?? item?.game.tags[key],
               let b = other.tags.first(where: { $0.name == key })?.value,
               a != "?", b != "?", a.caseInsensitiveCompare(b) != .orderedSame { return false }
        }
        guard let played = other.played else { return other.independentAnalysis }
        return exchange?.played == played && exchange?.result == other.result
    }

    /// Append only. Existing paths keep their order, checked assessments,
    /// personal prompts and cursor. A repeated return never revives edits.
    public mutating func mergePGN(_ text: String, in item: LibraryGame?) throws {
        let incoming = try Study.importing(text, metadata: .init(title: "PGN"))
        try merge(incoming, in: item)
    }

    public mutating func merge(_ incoming: Study, in item: LibraryGame?) throws {
        guard canMerge(incoming, in: item), let original = incoming.document?.original else { throw mismatch }
        if exchange?.returns.contains(where: { $0.utf8.elementsEqual(original.utf8) }) == true ||
            document?.original?.utf8.elementsEqual(original.utf8) == true { return }
        var next = self
        let existing = Dictionary(uniqueKeysWithValues: nodes.indices.map { (nodes[$0].id, $0) })
        for node in incoming.nodes {
            try Task.checkCancellation()
            if let i = existing[node.id] {
                var target = next.nodes[i]
                for note in node.comments where !target.comments.contains(note) { target.comments.append(note) }
                for note in node.beforeComments ?? [] where target.beforeComments?.contains(note) != true {
                    target.beforeComments = (target.beforeComments ?? []) + [note]
                }
                for glyph in node.nags ?? [] where target.nags?.contains(glyph) != true {
                    target.nags = (target.nags ?? []) + [glyph]
                }
                next.nodes[i] = target
            } else {
                var added = StudyNode(id: node.id)
                added.comments = node.comments
                added.beforeComments = node.beforeComments
                added.nags = node.nags
                next.nodes.append(added)
            }
        }
        if next.exchange == nil { next.exchange = StudyExchangeInfo(tags: [], result: "*") }
        next.exchange?.returns.append(original)
        guard next.valid(in: item) else {
            throw StorageError("Merging would exceed a study limit or continue a finished line. Keep this return separate.")
        }
        self = next
    }

    public func originalPGN(in item: LibraryGame?) -> Data? {
        if let source = document?.original { return Data(source.utf8) }
        if item?.id == gameID, hasPlayedLine { return item?.game.raw }
        return nil
    }

    public func annotatedPGN(in item: LibraryGame?, mode: StudyShareMode = .annotated) throws -> String {
        guard valid(in: item), let root = position(in: item, at: []) else { throw LabError.invalid }
        if mode == .original {
            guard let data = originalPGN(in: item),
                  let text = String(validating: data, as: UTF8.self) ?? String(data: data, encoding: .isoLatin1)
            else { throw mismatch }
            return text
        }
        let withNotes = mode != .privateCopy
        let marked = exchange?.tags.contains(StudyTag(PGN.studyTag, "1")) == true
        let full = mode == .annotated && exchange?.tags.isEmpty == false
        let played = exchange?.played
        if mode == .annotated, let played, played != mainLine {
            throw StorageError("The main line has changed. Restore the played line or export an analysis copy.")
        }
        let result = mode == .annotated ? exchange?.result ?? "*" : "*"
        let escape = withNotes && (marked || nodes.contains { node in
            node.note.contains("{") || node.note.contains("}") ||
            (node.beforeComments ?? []).contains { $0.contains("{") || $0.contains("}") }
        })
        var tags = full ? (exchange?.tags ?? []) : [StudyTag("Event", "Blunderstudy Analysis")]
        func setTag(_ key: String, _ value: String) {
            if let i = tags.firstIndex(where: { $0.name == key }) { tags[i].value = value }
            else { tags.append(StudyTag(key, value)) }
        }
        if !full || root.fen != Position().fen || tags.contains(where: { $0.name == "FEN" }) {
            setTag("SetUp", "1")
            setTag("FEN", root.fen)
        }
        setTag("Result", result)
        if escape { setTag(PGN.studyTag, "1") }
        else { tags.removeAll { $0 == StudyTag(PGN.studyTag, "1") } }

        func comments(_ values: [String]) -> String {
            guard withNotes else { return "" }
            return values.map { note in
                let value = escape ? note.replacingOccurrences(of: "%", with: "%25")
                    .replacingOccurrences(of: "{", with: "%7B").replacingOccurrences(of: "}", with: "%7D") : note
                return " {" + value + "}"
            }.joined()
        }
        func notation(_ node: StudyNode, on board: Position) throws -> (String, Position) {
            guard let uci = node.id.last, let move = board.parse(uci), let number = board.fen.split(separator: " ").last
            else { throw LabError.invalid }
            let prefix = String(number) + (board.turn == .white ? "." : "...")
            let glyphs = withNotes ? (node.nags ?? []).map { " $\($0)" }.joined() : ""
            return (prefix + comments(node.beforeComments ?? []) + " " + board.san(move) + glyphs +
                    comments(node.comments), board.playing(move))
        }
        let children = Dictionary(grouping: nodes.dropFirst(), by: { Array($0.id.dropLast()) })
        func continuation(_ parent: [String], _ board: Position) throws -> String {
            try Task.checkCancellation()
            guard let options = children[parent], let main = options.first else { return "" }
            let (text, next) = try notation(main, on: board)
            var line = " " + text
            for sibling in options.dropFirst() {
                let (other, after) = try notation(sibling, on: board)
                line += " (" + other + (try continuation(sibling.id, after)) + ")"
            }
            return line + (try continuation(main.id, next))
        }
        let body = comments(nodes[0].comments) + (try continuation([], root)) + " " + result
        return tags.map(\.line).joined(separator: "\n") + "\n\n" + body.drop(while: \.isWhitespace)
    }
}
