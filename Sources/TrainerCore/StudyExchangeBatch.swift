import Foundation

public struct StudyExchangeRecord: Identifiable, Sendable {
    public let id: Int
    public let study: Study?
    public let problem: String?

    public static let fileLimit = 16 * StudyDocument.importLimit

    /// Slice the original UTF-8 without normalizing CRLFs, BOMs or separators.
    /// A broken game must not consume the next tagged game.
    public static func read(_ bytes: Data, collection: String = "") throws -> [Self] {
        guard bytes.count <= fileLimit, let text = String(validating: bytes, as: UTF8.self) else {
            throw StorageError("Choose a UTF-8 PGN up to 16 MB.")
        }
        var records = [Self]()
        var start = text.startIndex, cursor = start
        var inBody = false, inComment = false, ended = false
        var sawEvent = false, gap = false
        func finish(_ end: String.Index) throws {
            try Task.checkCancellation()
            let number = records.count + 1
            guard number <= 256 else { throw StorageError("Split the file into groups of up to 256 studies.") }
            do {
                let raw = String(text[start..<end])
                guard raw.utf8.count <= StudyDocument.importLimit else { throw StorageError("One record exceeds 1 MB.") }
                let input = try StudyPGNInput(raw)
                let tags = Dictionary(uniqueKeysWithValues: input.tags.map { ($0.name, $0.value) })
                let players = [tags["White"], tags["Black"]].compactMap { $0 }.joined(separator: " – ")
                let name = [players, tags["Event"] ?? ""].filter { !$0.isEmpty && $0 != "?" }.joined(separator: " · ")
                var metadata = LabMetadata(title: name.isEmpty ? "Study \(number)" : String(name.prefix(160)))
                metadata.collection = collection
                metadata.author = String((tags["Annotator"] ?? "").prefix(240))
                let value = try Study(position: input.position, metadata: metadata, annotatedPGN: raw)
                records.append(Self(id: number, study: value, problem: nil))
            } catch is CancellationError { throw CancellationError() }
            catch { records.append(Self(id: number, study: nil, problem: error.localizedDescription)) }
            start = end
            inBody = false
            inComment = false
            ended = false
            sawEvent = false
            gap = false
        }
        while cursor < text.endIndex {
            try Task.checkCancellation()
            let lineStart = cursor
            let line = text[cursor...].prefix { !$0.isNewline }
            cursor = line.endIndex == text.endIndex ? text.endIndex : text.index(after: line.endIndex)
            let content = line.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
            if content.isEmpty { gap = true; continue }
            if content.first == "[" {
                let event = content.dropFirst().drop(while: \.isWhitespace)
                    .prefix { !$0.isWhitespace && $0 != "\"" } == "Event"
                if !inComment || event {
                    // A missing body must not consume a later game. Within a
                    // single roster, duplicate tags remain a parsing error.
                    if inBody || (gap && sawEvent && event) { try finish(lineStart) }
                    sawEvent = sawEvent || event
                    gap = false
                    continue
                }
            }
            if content.first == "%" { continue }
            if ended, !inComment { try finish(lineStart) }
            inBody = true
            var last = "", separated = false
            for ch in content {
                if inComment {
                    if ch == "}" { inComment = false }
                } else if ch == ";" { break }
                else if ch == "{" { inComment = true; separated = true }
                else if ch.isWhitespace { separated = true }
                else {
                    if separated { last = ""; separated = false }
                    if last.count < 10 { last.append(ch) }
                }
            }
            if ["*", "1-0", "0-1", "1/2-1/2"].contains(last) { ended = true }
        }
        try finish(text.endIndex)
        return records
    }
}

public extension Library {
    /// A whole batch is new, independent notebook material. Merger actions
    /// use saveStudy on a single explicitly selected existing study.
    func importStudies(_ studies: [Study], collection: String) throws -> Study {
        try Task.checkCancellation()
        var seen = Set(practice.studies.map(\.id))
        let hidden = hiddenLabBoards
        let additions = try studies.map { source in
            try Task.checkCancellation()
            var value = source
            value.collection = collection
            try value.updateMetadata(value.metadata)
            guard value.gameID == nil, value.document?.original != nil,
                  seen.insert(value.id).inserted, value.valid(in: nil, hidden: hidden) else { throw LabError.changed }
            return value
        }
        guard let first = additions.first, !Task.isCancelled, edit({ state in
            state.notebook = state.studies + additions
        }) else { throw LabError.changed }
        return first
    }

    /// Recheck visibility and stale/deleted entries at preview and file write.
    func studyExport(_ ids: [UUID], mode: StudyShareMode, returned: Int? = nil) throws -> Data {
        guard !ids.isEmpty, ids.count <= 256 else { throw StorageError("Choose 1–256 studies.") }
        let byID = Dictionary(uniqueKeysWithValues: practice.studies.map { ($0.id, $0) })
        var data = Data()
        for id in ids {
            try Task.checkCancellation()
            guard let study = byID[id], canBrowse(study) else { throw LabError.changed }
            let item = study.gameID.flatMap { gamesByID[$0] }
            if !data.isEmpty { data.append(contentsOf: "\n\n".utf8) }
            if mode == .original {
                guard ids.count == 1, hiddenLabBoards.isEmpty else { throw LabError.changed }
                if let returned, let history = study.exchange?.returns, history.indices.contains(returned) {
                    data.append(contentsOf: history[returned].utf8)
                } else if returned == nil, let original = study.originalPGN(in: item) {
                    data.append(original)
                } else { throw LabError.changed }
            } else {
                let pgn = try study.annotatedPGN(in: item, mode: mode)
                guard pgn.utf8.count <= StudyDocument.importLimit else {
                    throw StorageError("This edited chapter exceeds 1 MB. Export a smaller selection.")
                }
                data.append(contentsOf: pgn.utf8)
            }
            guard data.count <= StudyExchangeRecord.fileLimit else { throw StorageError("Select up to 16 MB of studies.") }
        }
        return data
    }
}
