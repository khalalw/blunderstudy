import Foundation
import TrainerCore

struct StorageUsage: Sendable {
    struct Backup: Hashable, Identifiable, Sendable {
        let id: String
        let title: String
        let date: Date
        let bytes: Int64
        fileprivate let inode: UInt64

        fileprivate init?(name: String, attributes: [FileAttributeKey: Any]) {
            // Match only the app's generated names, never manual copies or sidecars.
            guard name.hasPrefix("Before-"), name.hasSuffix(".sqlite"),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let date = attributes[.modificationDate] as? Date,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber else { return nil }
            let stem = name.dropLast(7)
            guard let uuid = UUID(uuidString: String(stem.suffix(36))),
                  stem.hasSuffix("-" + uuid.uuidString) else { return nil }
            let kind = stem.dropFirst(7).dropLast(37)
            switch kind {
            case "cleanup": title = "Before history cleanup"
            case "recovery": title = "Before recovery"
            default:
                guard kind.first == "v", let version = Int(kind.dropFirst()), version >= 3,
                      kind == "v\(version)" else { return nil }
                title = "Before upgrade to v\(version)"
            }
            self.id = name
            self.date = date
            self.inode = inode.uint64Value
            self.bytes = size.int64Value
        }
    }

    private(set) var library: Int64 = 0
    private(set) var references: Int64 = 0
    private(set) var indexes: Int64 = 0
    private(set) var tools: Int64 = 0
    private(set) var other: Int64 = 0
    private(set) var caches: Int64 = 0
    private(set) var backups = [Backup]()
    var backupBytes: Int64 { backups.reduce(0) { $0 + $1.bytes } }

    static func scan(support: URL = AppPaths.support, caches: URL = AppPaths.caches) async throws -> Self {
        let fs = FileManager.default
        var usage = Self()
        var linkedFiles = [UInt64: Set<UInt64>]()
        // The first directory under Support determines the category. Only
        // direct children can be the live library or a removable backup.
        func files(in directory: URL, top: String? = nil,
                   visit: (String?, String, [FileAttributeKey: Any], Int64) -> Void) throws {
            for name in try fs.contentsOfDirectory(atPath: directory.path).sorted() {
                try Task.checkCancellation()
                let file = directory.appendingPathComponent(name, isDirectory: false)
                // SQLite can remove its journal while we count a just-restored store.
                let attrs: [FileAttributeKey: Any]
                do { attrs = try fs.attributesOfItem(atPath: file.path) }
                catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { continue }
                switch attrs[.type] as? FileAttributeType {
                case .typeDirectory:
                    try files(in: file, top: top ?? name, visit: visit)
                case .typeRegular:
                    // A hard link is another name for the same file.
                    if let links = attrs[.referenceCount] as? NSNumber, links.intValue > 1,
                       let device = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber,
                       !linkedFiles[device.uint64Value, default: []].insert(inode.uint64Value).inserted { continue }
                    visit(top, name, attrs, (attrs[.size] as? NSNumber)?.int64Value ?? 0)
                default: break // Never follow symbolic links.
                }
            }
        }
        func isDirectory(_ root: URL) throws -> Bool {
            do { return try fs.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory }
            catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return false }
        }
        if try isDirectory(support) {
            try files(in: support) { top, name, attributes, bytes in
                switch top {
                case "References":
                    if name.hasPrefix("positions-v1-") || name.hasPrefix("positions-v2-") {
                        usage.indexes += bytes
                    } else {
                        usage.references += bytes
                    }
                case "Syzygy", "Maia.mlmodelc":
                    usage.tools += bytes
                case nil:
                    if ["Library.sqlite", "Library.sqlite-wal", "Library.sqlite-shm", "Library.sqlite-journal"].contains(name) {
                        usage.library += bytes
                    } else if let backup = Backup(name: name, attributes: attributes) {
                        usage.backups.append(backup)
                    } else {
                        usage.other += bytes
                    }
                default:
                    usage.other += bytes
                }
            }
        }
        if try isDirectory(caches) {
            try files(in: caches) { _, _, _, bytes in usage.caches += bytes }
        }
        usage.backups.sort { $0.date > $1.date }
        return usage
    }

    static func delete(_ selected: [Backup], in support: URL = AppPaths.support) throws {
        let fs = FileManager.default
        for backup in selected {
            let url = support.appendingPathComponent(backup.id)
            let attributes = try fs.attributesOfItem(atPath: url.path)
            guard Backup(name: backup.id, attributes: attributes) == backup,
                  !["-wal", "-shm", "-journal"].contains(where: { fs.fileExists(atPath: url.path + $0) }),
                  unlink(url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
