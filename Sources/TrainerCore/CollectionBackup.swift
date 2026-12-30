#if os(macOS)
import CSQLite
import Foundation

/// Keep the original record numbers (including gaps from skipped games).
/// Paths, SQLite schemas and derived indexes never come from the backup.
struct CollectionBackup: Codable, Sendable {
    private struct Row: Codable, Sendable {
        let number: Int
        let compressed: Data
    }

    let id: String
    private let title: String?
    private let excluded: Int?
    private let packID: String?
    private let retained: Bool?
    private let rows: [Row]

    private static let invalid = StorageError("A reference collection could not be verified. Check the linked files in Reference games.")
    static let catalog = "collections-v2.json"

    static func catalogBytes(in directory: URL) throws -> Data? {
        do { return try Data(contentsOf: directory.appendingPathComponent(catalog)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func capture(in directory: URL) throws -> [Self] {
        let bytes = try catalogBytes(in: directory)
        var remaining = PortableFile.maximumBytes
        let output = try ReferenceSource.catalog(bytes).map { source in
            try Task.checkCancellation()
            guard source.file.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/")
            else { throw invalid }
            let rows = try source.read { db, version in
                sqlite3_limit(db.handle, SQLITE_LIMIT_LENGTH, 40 << 20)
                return try db.statement("SELECT raw,id FROM games ORDER BY id") { statement in
                    var result = [Row]()
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(statement)
                        guard status != SQLITE_DONE else { return result }
                        guard status == SQLITE_ROW else { throw invalid }
                        let raw = try ReferenceSource.original(statement, version: version)
                        let data = try ReferenceSource.convertPGN(raw, decompress: false)
                        remaining -= data.count
                        guard remaining >= 0 else { throw StorageError("Reference files exceed the 512 MiB backup limit.") }
                        result.append(Row(number: Int(sqlite3_column_int64(statement, 1)), compressed: data))
                    }
                }
            }
            guard rows.count == source.count, rows.last?.number == source.maximumID else { throw invalid }
            return Self(id: source.id, title: source.title, excluded: source.excluded,
                        packID: source.packID, retained: source.retained, rows: rows)
        }
        guard try catalogBytes(in: directory) == bytes else { throw invalid }
        return output
    }

    func replay(_ visit: (ReferenceReplay, Int) throws -> Void) throws {
        guard ReferenceSource.isDigest(id), !rows.isEmpty, (excluded ?? 0) >= 0 else { throw Self.invalid }
        var previous = 0
        for row in rows {
            try Task.checkCancellation()
            guard row.number > previous, row.number <= Int(Int32.max) else { throw Self.invalid }
            let raw = try ReferenceSource.convertPGN(row.compressed, decompress: true)
            var it = [raw].makeIterator()
            var found = false
            try PGN.stream(read: { it.next() }) { game in
                guard !found, let game, game.raw == raw, game.plies > 0 else { throw Self.invalid }
                found = true
                try visit(game, row.number)
            }
            guard found else { throw Self.invalid }
            previous = row.number
        }
    }

    /// Keep the private staging link through commit. A failed transaction
    /// can then identify exactly which files it created, even on collisions.
    struct Installation {
        let stage: URL
        let target: URL

        func undo() {
            let fs = FileManager.default
            guard let a = try? fs.attributesOfItem(atPath: stage.path),
                  let b = try? fs.attributesOfItem(atPath: target.path),
                  let inode = a[.systemFileNumber] as? NSNumber, inode == b[.systemFileNumber] as? NSNumber,
                  let device = a[.systemNumber] as? NSNumber, device == b[.systemNumber] as? NSNumber else { return }
            try? fs.removeItem(at: target)
        }
    }

    func install(in directory: URL, tracking files: inout [Installation]) throws -> ReferenceSource {
        let folder = directory.appendingPathComponent("Collections", isDirectory: true)
        let fs = FileManager.default
        try fs.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fs.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory,
              let last = rows.last else { throw Self.invalid }
        let stage = folder.appendingPathComponent(".\(UUID().uuidString).stgames")
        files.append(Installation(stage: stage, target: folder.appendingPathComponent("\(id).stgames")))
        try ReferenceSource.buildCollection(at: stage) { db, statement in
            try replay { game, ordinal in
                try ReferenceSource.insertGame(game, id: ordinal, using: statement, in: db)
            }
        }
        return try ReferenceSource.publish(stage, in: folder, id: id, accepted: rows.count,
                                           maximumID: last.number, title: title, excluded: excluded,
                                           packID: packID, retained: retained)
    }
}

extension ReferenceSource {
    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    package static func catalog(_ data: Data?) throws -> [ReferenceSource] {
        guard let data else { return [] }
        let decoded = try JSONDecoder().decode([ReferenceSource].self, from: data)
        guard Set(decoded.map(\.id)).count == decoded.count, decoded.allSatisfy({ source in
            source.file.isFileURL && source.file.pathExtension == "stgames" &&
            (1...Int(Int32.max) + 1).contains(source.count) && isDigest(source.id)
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return decoded
    }
}
#endif
