import Foundation

/// Each installation uses one support root for the database, references and
/// tools. A sibling application's directory never changes library selection.
public enum AppPaths {
    public static let support = storage(in: .applicationSupportDirectory)
    public static let references = support.appendingPathComponent("References", isDirectory: true)
    public static let caches = storage(in: .cachesDirectory)

    static func storage(in parent: URL) -> URL {
        parent.appendingPathComponent("Blunderstudy", isDirectory: true)
    }

    static func tool(_ name: String) -> URL {
        support.appendingPathComponent(name, isDirectory: true)
    }
}
