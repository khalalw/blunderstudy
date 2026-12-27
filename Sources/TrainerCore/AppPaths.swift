import Foundation

/// Each installation uses one support root for the database, references and
/// tools. A sibling application's directory never changes library selection.
public enum AppPaths {
    public static let support = storage(in: .applicationSupportDirectory)
    public static let references = support.appendingPathComponent("References", isDirectory: true)
    public static let caches = storage(in: .cachesDirectory)

    // Both players ship together. A missing player in a damaged package
    // must not expose developer setup or select a separate Maia installation.
    package static let includesEngines = includesEngines(in: Bundle.main.bundleURL)

    static func includesEngines(in bundle: URL) -> Bool {
        guard bundle.pathExtension == "app" else { return false }
        let contents = bundle.appendingPathComponent("Contents")
        return ["Helpers/stockfish", "Resources/Stockfish", "Resources/Maia.mlmodelc"].contains {
            FileManager.default.fileExists(atPath: contents.appendingPathComponent($0).path)
        }
    }

    static func storage(in parent: URL) -> URL {
        parent.appendingPathComponent("Blunderstudy", isDirectory: true)
    }

    static func tool(_ name: String) -> URL {
        support.appendingPathComponent(name, isDirectory: true)
    }
}
