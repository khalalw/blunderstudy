import Foundation
import CSQLite
import Darwin
@testable import TrainerCore

// Run locally with a quiescent snapshot. Open only an independent APFS clone.
// Output is an aggregate report for the terminal. Do not commit or log it.
private func games() throws -> [LibraryGame] {
    guard CommandLine.arguments.count == 2 else { throw Check.invalid }
    let source = CommandLine.arguments[1]
    func metadata() throws -> stat {
        var info = stat()
        guard lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              !["-wal", "-shm", "-journal"].contains(where: { FileManager.default.fileExists(atPath: source + $0) })
        else { throw Check.invalid }
        return info
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("Disposable.sqlite").path
    let before = try metadata()
    guard clonefile(source, path, 0) == 0 else { throw Check.invalid }
    let after = try metadata()
    guard before.st_ino == after.st_ino, before.st_dev == after.st_dev, before.st_size == after.st_size,
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
          before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Check.invalid }
    var db: OpaquePointer?, stmt: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw Check.invalid }
    defer { sqlite3_close(db) }
    guard sqlite3_prepare_v2(db, "SELECT record FROM games ORDER BY rowid", -1, &stmt, nil) == SQLITE_OK else { throw Check.invalid }
    defer { sqlite3_finalize(stmt) }
    var items = [LibraryGame]()
    while true {
        let result = sqlite3_step(stmt)
        if result == SQLITE_DONE { return items }
        guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw Check.invalid }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        let row = try JSONDecoder().decode(StoredGame.self, from: data)
        let report = PGN.parse(row.raw)
        guard report.games.count == 1, var game = report.games.first, report.errors.isEmpty else { throw Check.invalid }
        guard game.id == row.id || game.legacyFingerprint == row.id else { throw Check.invalid }
        try row.archive?.validate(game, now: row.imported)
        game.archive = row.archive
        try row.sync?.validate(game, primary: report)
        game.sync = row.sync
        items.append(LibraryGame(game: game, side: row.side, imported: row.imported))
    }
}

private struct Sample {
    let item: LibraryGame
    let control: SparringTimeControl
    let rows: [ClockReading]
    init?(_ item: LibraryGame) {
        guard let (control, rows, _) = SparringTiming.opponent(item) else { return nil }
        self.item = item
        self.control = control
        self.rows = rows
    }
}

private func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    if sorted.isEmpty { return .nan }
    let index = Double(sorted.count - 1) * fraction
    let lo = Int(index), hi = Int(index.rounded(.up))
    return sorted[lo] + (sorted[hi] - sorted[lo]) * (index - Double(lo))
}

private struct Summary {
    var seconds = [Double]()
    var balances = [[Double]](repeating: [], count: 3)
    var metrics: [Double] {
        let times = seconds.sorted()
        var result = [percentile(times, 0.5)]
        result.append(percentile(times, 0.75) - percentile(times, 0.25))
        result.append(Double(times.filter { $0 < 3 }.count) / Double(times.count))
        result.append(Double(times.filter { $0 > 30 }.count) / Double(times.count))
        return result + balances.map { percentile($0.sorted(), 0.5) }
    }

    // Use the recorded balances directly. At the provider's clock precision a
    // completed move can have a charge equal to the entire previous balance.
    mutating func observe(_ sample: Sample) {
        for row in sample.rows {
            guard let prior = row.before, let charged = row.charged else { continue }
            seconds.append(Double(charged) / 100)
            let move = sample.item.game.positions[row.id].fullmoveNumber
            if [10, 20, 30].contains(move) {
                balances[move / 10 - 1].append(Double(prior - charged) / 100 + Double(sample.control.increment))
            }
        }
    }

    // First moves can be free. Begin each uninterrupted segment at its first known
    // balance, then evolve the simulated clock without access to later charges.
    mutating func add(_ sample: Sample, draw: (TimingContext, Double) -> Double) {
        var balance = 0.0
        var last = -10
        for row in sample.rows {
            guard let prior = row.before else { continue }
            if last + 2 != row.id { balance = Double(prior) / 100 }
            let context = TimingContext(sample.item.game, ply: row.id)
            if balance > 0 {
                let spent = draw(context, balance)
                if spent >= balance { balance = 0 }
                else {
                    seconds.append(spent)
                    balance += Double(sample.control.increment) - spent
                }
            }
            if [10, 20, 30].contains(context.move) { balances[context.move / 10 - 1].append(balance) }
            last = row.id
        }
    }
}

@main private enum Check: Error {
    case invalid
    static func main() {
        do { try compare() }
        catch { print("Could not verify the local snapshot or sample."); exit(1) }
    }

    static func compare() throws {
        var samples = try games().compactMap(Sample.init)
        guard samples.count >= 5 else { throw Check.invalid }
        let groups = Dictionary(grouping: samples, by: { "\($0.control.base)+\($0.control.increment)" })
        for key in groups.keys.sorted() {
            let group = groups[key]!
            print(key, "games", group.count, "moves", group.reduce(0) { $0 + $1.rows.count })
        }
        var rng = DailyRandom(state: 20261223)
        samples.shuffle(using: &rng)
        let count = Int((Double(samples.count) * 0.2).rounded())
        let test = samples.prefix(count), train = samples.dropFirst(count)
        let model = SparringTiming(games: train.map(\.item))
        var rates = [Int: [Double]]()
        for sample in train {
            rates[sample.control.speed, default: []] += sample.rows.compactMap(\.charged).map {
                Double($0) / 100 / sample.control.budget
            }
        }
        let medians = rates.mapValues { percentile($0.sorted(), 0.5) }
        let pooled = percentile(rates.values.flatMap { $0 }.sorted(), 0.5)
        var actual = Summary(), fixed = Summary()
        for sample in test {
            actual.observe(sample)
            let constant = (medians[sample.control.speed] ?? pooled) * sample.control.budget
            fixed.add(sample) { _, _ in constant }
        }
        print("Total", samples.count, samples.reduce(0) { $0 + $1.rows.count },
              "held out", test.count, actual.seconds.count, "checkpoints", actual.balances.map(\.count))
        let target = actual.metrics, baseline = fixed.metrics
        func report(_ title: String, _ metrics: [Double]) {
            print(title, metrics.map { String(format: "%.5f", $0) }.joined(separator: " "))
        }
        report("Real", target)
        report("Fixed", baseline)
        var totals = Array(repeating: 0.0, count: target.count), errors = totals
        var wins = 0
        let trials = 128
        for _ in 0..<trials {
            var replay = Summary()
            for sample in test {
                replay.add(sample) { context, remaining in
                    model.sample(context, control: sample.control, remaining: remaining, rating: 1500, using: &rng)
                }
            }
            let simulated = replay.metrics
            var closer = 0
            for i in target.indices {
                totals[i] += simulated[i]
                let error = abs(simulated[i] - target[i])
                errors[i] += error
                if error < abs(baseline[i] - target[i]) { closer += 1 }
            }
            if closer >= 5 { wins += 1 }
        }
        report("Sampled", totals.map { $0 / Double(trials) })
        report("Sampled MAE", errors.map { $0 / Double(trials) })
        print("Closer on at least five metrics", wins, "of", trials)
    }
}
