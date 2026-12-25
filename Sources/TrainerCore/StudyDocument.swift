import Foundation

public enum StudyPhase: String, CaseIterable, Codable, Sendable {
    case opening = "Opening", middlegame = "Middlegame", endgame = "Endgame"
}

public enum StudyObjective: String, CaseIterable, Codable, Sendable {
    case plan = "Explore plans", calculate = "Calculate", tactics = "Find a tactic"
    case convert = "Convert a win", defend = "Defend a draw"
}

/// A diagram describes a root, never a claim about any earlier move.
/// The original attribution and annotated input survive edits to the notebook.
public struct StudyDocument: Codable, Equatable, Sendable {
    public static let importLimit = 1_048_576
    public let fen: String
    public let captured: Bool
    public let original: String?
    public let title: String
    public let source: String
    public let author: String
    public let location: String

    public static func readFile(_ url: URL, collection: Bool = false) throws -> Data {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw CocoaError(.fileReadUnknown) }
        let limit = collection ? StudyExchangeRecord.fileLimit : importLimit
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try input.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else {
            throw StorageError(collection ? "Choose a UTF-8 PGN up to 16 MB." : "Choose a UTF-8 file up to 1 MB.")
        }
        return bytes
    }

    public var provenance: String { provenance(showBoardInput: true) }

    public func provenance(showBoardInput: Bool) -> String {
        let kind = original != nil ? "Annotated PGN" : captured && showBoardInput ? "Chessnut diagram" : "Diagram"
        return [kind, title, source, author, location].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var valid: Bool {
        guard title.count <= 160, [source, author, location].allSatisfy({ $0.count <= 240 }) else { return false }
        guard let original else { return true }
        guard !captured, original.utf8.count <= Self.importLimit else { return false }
        if let input = try? StudyPGNInput(original) { return input.position.fen == fen }
        // Earlier notebooks accepted arbitrary header names and unescaped
        // text. Preserve their exact source if its original root still agrees.
        // Never use this recovery path to parse new moves or populate headers.
        let lines = original.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)
        var tags = [String: String]()
        for line in lines.prefix(while: { $0.first == "[" }) {
            let tag = line.trimmingCharacters(in: .whitespaces)
            guard let quote = tag.firstIndex(of: "\""), tag.hasSuffix("\"]"),
                  tag.distance(from: quote, to: tag.endIndex) >= 3 else { return false }
            let key = tag[..<quote].dropFirst().trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, tags[key] == nil else { return false }
            tags[key] = String(tag[quote...].dropFirst().dropLast(2))
        }
        guard let root = tags["FEN"] else { return (tags["SetUp"] ?? "0") == "0" && Position().fen == fen }
        return (tags["SetUp"] ?? "1") == "1" && (try? Position(fen: root).fen) == fen
    }
}
