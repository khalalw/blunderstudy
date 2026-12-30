#if os(macOS)
import CSQLite
import Foundation

/// Only these failures offer a retry that omits the optional collections.
package enum CollectionBackupError: LocalizedError, Equatable {
    case catalog
    case unavailable(String)
    case tooLarge(String)

    package var errorDescription: String? {
        switch self {
        case .catalog: "The reference collection list changed or couldn’t be read."
        case .unavailable(let name): "The collection “\(name)” is missing, damaged or unreadable."
        case .tooLarge(let name): "Adding “\(name)” would make the backup too large. \(PortableFile.sizeLimitMessage)"
        }
    }
}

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
    private var rows = [Row]()

    private static let invalid = StorageError("A reference collection could not be verified. Check the linked files in Reference games.")
    static let catalog = "collections-v2.json"

    static func catalogBytes(in directory: URL) throws -> Data? {
        do { return try Data(contentsOf: directory.appendingPathComponent(catalog)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func capture(in directory: URL, using encoder: JSONEncoder,
                        available: () throws -> Int) throws -> [Self] {
        let bytes: Data?
        let sources: [ReferenceSource]
        do {
            bytes = try catalogBytes(in: directory)
            sources = try ReferenceSource.catalog(bytes)
        } catch { throw CollectionBackupError.catalog }
        guard !sources.isEmpty else { return [] }
        var remaining = try available()
        guard remaining >= 0 else { throw StorageError(PortableFile.sizeLimitMessage) }
        var output = [Self]()
        for source in sources {
            try Task.checkCancellation()
            if !output.isEmpty { remaining -= 1 } // Array separator.
            do {
                guard source.file.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/")
                else { throw invalid }
                let collection = try Self(source, encoder: encoder, remaining: &remaining)
                try collection.replay { _, _ in }
                output.append(collection)
            } catch let error as CollectionBackupError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw CollectionBackupError.unavailable(source.name)
            }
        }
        guard (try? catalogBytes(in: directory)) == bytes else { throw CollectionBackupError.catalog }
        return output
    }

    /// The personal snapshot already includes the empty array brackets. Charge
    /// each element's actual JSON size, including metadata, base64 and commas.
    private init(_ source: ReferenceSource, encoder: JSONEncoder, remaining: inout Int) throws {
        id = source.id
        title = source.title
        excluded = source.excluded
        packID = source.packID
        retained = source.retained
        remaining -= try encoder.encode(self).count
        guard remaining >= 0 else { throw CollectionBackupError.tooLarge(source.name) }
        rows = try source.read { db, version in
            sqlite3_limit(db.handle, SQLITE_LIMIT_LENGTH, 40 << 20)
            return try db.statement("SELECT raw,id FROM games ORDER BY id") { statement in
                var result = [Row]()
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(statement)
                    guard status != SQLITE_DONE else { return result }
                    guard status == SQLITE_ROW else { throw Self.invalid }
                    let raw = try ReferenceSource.original(statement, version: version)
                    let row = try Row(number: Int(sqlite3_column_int64(statement, 1)),
                                      compressed: ReferenceSource.convertPGN(raw, decompress: false))
                    remaining -= try encoder.encode(row).count + (result.isEmpty ? 0 : 1)
                    guard remaining >= 0 else { throw CollectionBackupError.tooLarge(source.name) }
                    result.append(row)
                }
            }
        }
        guard rows.count == source.count, rows.last?.number == source.maximumID else { throw Self.invalid }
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
