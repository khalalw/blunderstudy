import Foundation

/// Tags are ordered. The notebook's search tags and personal notes are never PGN fields.
public struct StudyTag: Codable, Equatable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }

    var valid: Bool {
        !name.isEmpty && name.utf8.count < 100 &&
        name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } &&
        value.utf8.count <= 16_384 && !value.unicodeScalars.contains { $0.value < 32 }
    }

    var line: String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "[\(name) \"\(escaped)\"]"
    }
}

public struct StudyExchangeInfo: Codable, Sendable, Equatable {
    public internal(set) var tags: [StudyTag]
    public internal(set) var result: String
    // The actual game and result never follow a promoted analysis branch.
    var played: [String]?
    var provider: String?
    public internal(set) var returns = [String]()

    // Apply on new input and edits. Restoring a legacy notebook only checks
    // its saved root and legal tree, never reimports the original record.
    var independentAnalysis: Bool {
        result == "*" && played == nil && provider == nil && !tags.contains { tag in
            switch tag.name.lowercased() {
            case "status", "gamestatus", "termination": return true
            case "site", "link", "url", "gameurl":
                let text = tag.value.trimmingCharacters(in: .whitespaces)
                return PGN.providerGameID(["Link": text]) != nil
            default: return false
            }
        }
    }
}

extension StudyNode {
    static let glyphNames = ["!", "?", "!!", "??", "!?", "?!"]
    public var glyphs: String {
        (nags ?? []).map { (1...6).contains($0) ? Self.glyphNames[$0 - 1] : "$\($0)" }
            .joined(separator: " ")
    }

    var comments: [String] {
        get { commentParts ?? (note.isEmpty ? [] : [note]) }
        set {
            note = newValue.joined(separator: "\n")
            commentParts = newValue.count > 1 || newValue == [""] ? newValue : nil
        }
    }

    var validComments: Bool {
        guard (commentParts?.count ?? 0) <= 128, (beforeComments?.count ?? 0) <= 128,
              (beforeComments ?? []).joined(separator: "\n").count <= 4096,
              commentParts == nil || commentParts?.joined(separator: "\n") == note,
              (nags?.count ?? 0) <= 32, (nags ?? []).allSatisfy({ (0...255).contains($0) })
        else { return false }
        return !id.isEmpty || (beforeComments == nil && nags == nil)
    }
}

private let markers = ["*", "1-0", "0-1", "1/2-1/2"]
private let invalid = StorageError("Choose one annotated PGN with a legal starting position, moves and result.")
private let overflow = StorageError("Keep each study within 511 moves, 128 plies per line and 4,096 characters per note.")

// Keep completed-game ingestion separate. This parser must visit every RAV,
// including the comments before the first move of each alternative.
struct StudyPGNInput {
    let position: Position
    let tags: [StudyTag]
    let body: Substring
    let escaped: Bool

    init(_ text: String) throws {
        var rest = text[...]
        if rest.first == "\u{FEFF}" { rest.removeFirst() }
        var list = [StudyTag](), header = [String:String]()
        while true {
            rest = rest.drop(while: \.isWhitespace)
            if rest.first == "%" {
                rest = rest.drop(while: { !$0.isNewline })
                continue
            }
            guard rest.first == "[" else { break }
            rest.removeFirst()
            rest = rest.drop(while: \.isWhitespace)
            let name = String(rest.prefix { !$0.isWhitespace && $0 != "\"" })
            guard !name.isEmpty, header[name] == nil, list.count < 512 else { throw invalid }
            rest = rest.dropFirst(name.count).drop(while: \.isWhitespace)
            guard rest.popFirst() == "\"" else { throw invalid }
            var value = ""
            while let c = rest.first, c != "\"" {
                rest.removeFirst()
                if c == "\\" {
                    guard let next = rest.popFirst(), next == "\\" || next == "\"" else { throw invalid }
                    value.append(next)
                } else { value.append(c) }
            }
            guard rest.popFirst() == "\"" else { throw invalid }
            rest = rest.drop(while: \.isWhitespace)
            guard rest.popFirst() == "]" else { throw invalid }
            let tag = StudyTag(name, value)
            guard tag.valid else { throw invalid }
            header[name] = value
            list.append(tag)
        }
        let variant = header["Variant"]?.lowercased() ?? "standard"
        guard ["standard", "chess", "normal", "from position"].contains(variant) else { throw invalid }
        if let fen = header["FEN"] {
            guard header["SetUp"] == nil || header["SetUp"] == "1" else { throw invalid }
            position = try Position(fen: fen)
        } else {
            guard variant != "from position", header["SetUp"] == nil || header["SetUp"] == "0" else { throw invalid }
            position = Position()
        }
        escaped = header[PGN.studyTag] == "1"
        tags = list
        body = rest
    }

    /// The caller replays the complete tree with any earlier game history
    /// before committing. Keep this parse linear in the number of moves.
    func tree(_ text: String) throws -> ([StudyNode], StudyExchangeInfo) {
        var nodes = [StudyNode(id: [])], boards = [position], index = 0
        var paths = Set<[String]>()
        var stack = [(resume: Int, parent: Int)]()
        var before = [String](), numbered = false, alternative = false
        var parents = [0]
        var rest = body, result: String?
        func glyph(_ number: Int) throws {
            guard index > 0, !numbered, !alternative, (0...255).contains(number),
                  (nodes[index].nags?.count ?? 0) < 32 else { throw invalid }
            nodes[index].nags = (nodes[index].nags ?? []) + [number]
        }
        while !rest.isEmpty {
            try Task.checkCancellation()
            rest = rest.drop(while: \.isWhitespace)
            guard let c = rest.first else { break }
            if c == "%" {
                rest = rest.drop(while: { !$0.isNewline })
                continue
            }
            guard result == nil else { throw invalid }
            if c == "{" || c == ";" {
                rest.removeFirst()
                let comment = rest.prefix { c == "{" ? $0 != "}" : !$0.isNewline }
                var value = String(comment)
                rest = rest[comment.endIndex...]
                if c == "{", rest.popFirst() != "}" { throw invalid }
                if escaped {
                    value = value.replacingOccurrences(of: "%7B", with: "{")
                        .replacingOccurrences(of: "%7D", with: "}").replacingOccurrences(of: "%25", with: "%")
                }
                if numbered || alternative {
                    guard before.count < 128 else { throw overflow }
                    before.append(value)
                } else {
                    guard nodes[index].comments.count < 128 else { throw overflow }
                    nodes[index].comments.append(value)
                    guard nodes[index].note.count <= 4096 else { throw overflow }
                }
                continue
            }
            if c == "(" || c == ")" {
                rest.removeFirst()
                guard !numbered, !alternative else { throw invalid }
                if c == "(" {
                    guard index > 0, stack.count < 128 else { throw invalid }
                    stack.append((index, parents[index]))
                    index = parents[index]
                    alternative = true
                } else {
                    guard let prior = stack.popLast(), index != prior.parent else { throw invalid }
                    index = prior.resume
                }
                continue
            }
            if c == "$" {
                rest.removeFirst()
                let digits = rest.prefix(while: \.isNumber)
                guard let number = Int(digits) else { throw invalid }
                rest = rest[digits.endIndex...]
                try glyph(number)
                continue
            }
            let token = rest.prefix { !$0.isWhitespace && !"{}();$[".contains($0) }
            guard !token.isEmpty, token.utf8.count < 128 else { throw invalid }
            rest = rest[token.endIndex...]
            if markers.contains(String(token)) {
                guard stack.isEmpty, !numbered else { throw invalid }
                result = String(token)
                continue
            }
            if token == "e.p." { continue }
            let digits = token.prefix(while: \.isNumber)
            var san = token
            if !digits.isEmpty {
                let dots = token[digits.endIndex...].prefix { $0 == "." }
                if dots.count == 1 || dots.count == 3 {
                    numbered = true
                    san = token[dots.endIndex...]
                    if san.isEmpty { continue }
                }
            }
            let marks = san.reversed().prefix { $0 == "!" || $0 == "?" }
            let suffix = String(marks.reversed())
            san = san.dropLast(suffix.count)
            if !san.isEmpty {
                let board = boards[index]
                guard nodes.count < 512, nodes[index].id.count < 128 else { throw overflow }
                guard let move = board.parse(String(san).replacingOccurrences(of: "0", with: "O")) else {
                    throw StorageError("Illegal or ambiguous move at ply \(nodes[index].id.count + 1).")
                }
                var node = StudyNode(id: nodes[index].id + [move.uci])
                guard paths.insert(node.id).inserted else {
                    throw StorageError("A variation repeats a sibling move. Combine those comments and lines before importing.")
                }
                node.beforeComments = before.isEmpty ? nil : before
                guard node.validComments else { throw overflow }
                nodes.append(node)
                boards.append(board.playing(move))
                parents.append(index)
                index = nodes.count - 1
                before = []
                numbered = false
                alternative = false
            }
            if !suffix.isEmpty {
                guard let n = StudyNode.glyphNames.firstIndex(of: suffix) else { throw invalid }
                try glyph(n + 1)
            }
        }
        guard let result, stack.isEmpty, before.isEmpty,
              tags.first(where: { $0.name == "Result" }).map({ $0.value == result }) ?? true else { throw invalid }
        var info = StudyExchangeInfo(tags: tags, result: result)
        if result != "*" {
            // Strict completed-game checks include provider status, terminal
            // result and independent replay of the exact played line.
            let report = PGN.parse(Data(text.utf8))
            guard report.errors.isEmpty, report.games.count == 1, let game = report.games.first,
                  game.moves.map(\.uci) == nodes[index].id else {
                throw StorageError("Check the completed game’s status, main line and result.")
            }
            info.played = nodes[index].id
            info.provider = PGN.providerGameID(game.tags)
        } else if !info.independentAnalysis {
            throw StorageError("Only independent analysis can end in *. Import a linked game after it finishes.")
        }
        return (nodes, info)
    }
}

public extension Study {
    static func importing(_ text: String, metadata: LabMetadata, now: Date = .now) throws -> Study {
        guard text.utf8.count <= StudyDocument.importLimit else { throw StorageError("Choose a file up to 1 MB.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let board = try? Position(fen: trimmed) {
            return try Study(position: board, metadata: metadata, now: now)
        }
        let input = try StudyPGNInput(text)
        return try Study(position: input.position, metadata: metadata, annotatedPGN: text, now: now)
    }
}
