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
    private(set) var caches: Int64 = 0
    private(set) var backups = [Backup]()
    var backupBytes: Int64 { backups.reduce(0) { $0 + $1.bytes } }

    static func scan(support: URL = AppPaths.support, caches: URL = AppPaths.caches) async throws -> Self {
        let fs = FileManager.default
        var usage = Self()
        func files(in directory: URL, recursive: Bool, visit: (String, [FileAttributeKey: Any]) -> Void) throws {
            guard fs.fileExists(atPath: directory.path),
                  try fs.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { return }
            for name in try fs.contentsOfDirectory(atPath: directory.path) {
                try Task.checkCancellation()
                let file = directory.appendingPathComponent(name)
                let attrs = try fs.attributesOfItem(atPath: file.path)
                switch attrs[.type] as? FileAttributeType {
                case .typeDirectory where recursive: try files(in: file, recursive: true, visit: visit)
                case .typeRegular: visit(name, attrs)
                default: break
                }
            }
        }
        try files(in: support, recursive: false) { name, attributes in
            if ["Library.sqlite", "Library.sqlite-wal", "Library.sqlite-shm", "Library.sqlite-journal"].contains(name) {
                usage.library += (attributes[.size] as? NSNumber)?.int64Value ?? 0
            } else if let backup = Backup(name: name, attributes: attributes) {
                usage.backups.append(backup)
            }
        }
        try files(in: support.appendingPathComponent("References"), recursive: true) { name, attributes in
            let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            if name.hasPrefix("positions-v1-") || name.hasPrefix("positions-v2-") {
                usage.indexes += bytes
            } else {
                usage.references += bytes
            }
        }
        try files(in: caches, recursive: true) { _, attributes in
            usage.caches += (attributes[.size] as? NSNumber)?.int64Value ?? 0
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
