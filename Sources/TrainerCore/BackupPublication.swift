#if os(macOS)
import Darwin
import Foundation

/// The return value of each operation is zero or the captured errno.
struct BackupPublication {
    typealias Operation = (_ stage: Int32, _ directory: Int32, _ name: String) -> Int32

    var rename: Operation = { stage, directory, name in
        renameatx_np(stage, name, directory, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }
    var link: Operation = { stage, directory, name in
        linkat(stage, name, directory, name, 0) == 0 ? 0 : errno
    }

    private static let failed = StorageError("Couldn’t save the encrypted backup. Choose a new filename in a writable folder.")

    private func unsupported(_ status: Int32) -> Bool {
        status == ENOTSUP || status == EOPNOTSUPP || status == EINVAL
    }

    /// Keep the finished file on the same volume. Never reserve the visible
    /// name with an empty file or rename a regular file over a checked path.
    func write(to destination: URL, contents: (FileHandle) throws -> Void) throws -> URL {
        let name = destination.lastPathComponent
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.path.contains("\0"),
              !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw Self.failed }
        let parent = destination.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw Self.failed }
        defer { close(directory) }
        let temporary = ".\(UUID().uuidString).tmp"
        guard mkdirat(directory, temporary, 0o700) == 0 else { throw Self.failed }
        var publishedFolder = false
        defer { if !publishedFolder { unlinkat(directory, temporary, AT_REMOVEDIR) } }
        let stage = openat(directory, temporary, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stage >= 0 else { throw Self.failed }
        defer { close(stage) }
        let fd = openat(stage, name, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Self.failed }
        defer { if !publishedFolder { unlinkat(stage, name, 0) } }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try contents(file)
            try file.synchronize()
            try file.close()
            try Task.checkCancellation()
        } catch {
            try Task.checkCancellation()
            throw Self.failed
        }

        let moved = rename(stage, directory, name)
        if moved == 0 { return destination }
        guard unsupported(moved) else { throw Self.failed }
        let linked = link(stage, directory, name)
        if linked == 0 { return destination }
        guard unsupported(linked) else { throw Self.failed }

        // exFAT can lack both operations. Publish the entire populated
        // directory under a fresh name. A directory rename cannot replace
        // a regular file or a directory containing someone else's backup.
        let folder = "Blunderstudy Backup \(UUID().uuidString)"
        var info = stat()
        try Task.checkCancellation()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
              fstatat(directory, folder, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
              renameat(directory, temporary, directory, folder) == 0 else { throw Self.failed }
        publishedFolder = true
        return parent.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }
}
#endif
