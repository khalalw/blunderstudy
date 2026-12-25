import CSQLite
import Foundation
import Testing
import TrainerCore

@Test func storeReopensAndRollsBackConflicts() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("test.sqlite")
    let store = try LocalStore(file: url)
    let game = StoredGame(id: "abc", raw: Data([0, 255, 42]), imported: .distantPast, side: .black)
    let second = StoredGame(id: "other", raw: Data([1]), imported: .distantFuture, side: .white)
    try store.save(adding: [game], practice: Data([1]), revision: 0)
    #expect(throws: StorageError.self) {
        try store.save(adding: [second, game], practice: Data([2]), revision: 1)
    }
    let reopened = try LocalStore(file: url)
    let state = try reopened.read()
    #expect(state.games == [game])
    #expect(state.practice == Data([1]))
    try reopened.save(removing: [game.id], practice: Data([3]), revision: state.revision)
    #expect(throws: StorageError.self) {
        try store.save(adding: [game], practice: Data([9]), revision: state.revision)
    }
    let cleared = try store.read()
    #expect(cleared.games.isEmpty)
    #expect(cleared.practice == Data([3]))
}

@Test(arguments: [0, 1, 23, 24, 25], [
    "CREATE TABLE other_app (notes TEXT)",
    """
    CREATE TABLE games (id TEXT PRIMARY KEY NOT NULL, pgn TEXT NOT NULL);
    CREATE TABLE practice (id INTEGER PRIMARY KEY CHECK (id = 1), record BLOB NOT NULL)
    """,
    """
    CREATE TABLE games (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL);
    CREATE TABLE practice (id INTEGER PRIMARY KEY, notes TEXT NOT NULL)
    """
])
func unrelatedDatabaseIsRejectedBeforeMigration(version: Int, schema: String) throws {
    let files = FileManager.default
    let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: dir) }
    try files.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("Library.sqlite")
    do {
        var handle: OpaquePointer?
        try #require(sqlite3_open(url.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let sql = "\(schema); PRAGMA user_version = \(version);"
        try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }
    let original = try Data(contentsOf: url)
    #expect(throws: StorageError.self) { _ = try LocalStore(file: url) }
    #expect(try Data(contentsOf: url) == original)
    #expect(try files.contentsOfDirectory(atPath: dir.path) == ["Library.sqlite"])
}

@Test func migratingPracticePreservesBytesAndRefusesFutureVersion() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("migration.sqlite")
    var handle: OpaquePointer?
    try #require(sqlite3_open(url.path, &handle) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    let original = """
        CREATE TABLE games (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL);
        CREATE TABLE practice (id INTEGER PRIMARY KEY CHECK (id = 1), record BLOB NOT NULL);
        INSERT INTO practice VALUES (1, X'0001FF');
        PRAGMA user_version = 1;
        """
    try #require(sqlite3_exec(handle, original, nil, nil, nil) == SQLITE_OK)
    let store = try LocalStore(file: url)
    let migrated = try store.read()
    #expect(migrated.revision == 0)
    #expect(migrated.practice == Data([0, 1, 255]))
    try #require(sqlite3_exec(handle, "PRAGMA user_version = 99", nil, nil, nil) == SQLITE_OK)
    #expect(throws: StorageError.self) { _ = try LocalStore(file: url) }
    #expect(throws: StorageError.self) { try store.save(practice: Data([1]), revision: migrated.revision) }
}

@MainActor @Test func corruptPracticeCannotBeReplacedByEmptySession() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("corrupt.sqlite")
    let store = try LocalStore(file: url)
    try store.save(practice: Data([0xff]), revision: 0)
    let library = Library()
    await library.open(file: url)
    #expect(!library.ready)
    #expect(library.problem != nil)
    library.useTemporaryLibrary()
    _ = await library.begin(personal: false, minutes: 10)
    #expect(library.practice.active != nil)
    let saved = try store.read()
    #expect(saved.practice == Data([0xff]))
}

@Test(arguments: [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]) func migrationCreatesRestorableBackupExactlyOnce(version: Int) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("Library.sqlite")
    var source: OpaquePointer?
    try #require(sqlite3_open(url.path, &source) == SQLITE_OK)
    defer { sqlite3_close(source) }
    let original = """
        CREATE TABLE games (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL);
        CREATE TABLE practice (id INTEGER PRIMARY KEY CHECK (id = 1), record BLOB NOT NULL);
        CREATE TABLE changes (revision INTEGER NOT NULL);
        INSERT INTO changes VALUES (73);
        INSERT INTO practice VALUES (1, X'0001FF');
        \(version >= 3 ? "CREATE TABLE game_analysis (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL);" : "")
        \(version >= 4 ? "CREATE TABLE sync_state (id INTEGER PRIMARY KEY NOT NULL, record BLOB NOT NULL);" : "")
        PRAGMA user_version = \(version);
        """
    try #require(sqlite3_exec(source, original, nil, nil, nil) == SQLITE_OK)
    let store = try LocalStore(file: url)
    let migrated = try store.read()
    #expect(migrated.revision == 74)
    #expect(migrated.practice == Data([0, 1, 255]))
    #expect(migrated.analyses.isEmpty)
    try store.save(practice: Data([4]), revision: migrated.revision)
    _ = try LocalStore(file: url)
    let backups = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix("Before-v\(version + 1)-") }
    try #require(backups.count == 1)
    var backup: OpaquePointer?
    try #require(sqlite3_open_v2(backups[0].path, &backup, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(backup) }
    var statement: OpaquePointer?
    let query = """
        SELECT COUNT(*) FROM practice, changes, pragma_user_version
        WHERE user_version = \(version) AND record = X'0001FF' AND revision = 73
        """
    try #require(sqlite3_prepare_v2(backup, query, -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    try #require(sqlite3_step(statement) == SQLITE_ROW)
    #expect(sqlite3_column_int(statement, 0) == 1)
}
