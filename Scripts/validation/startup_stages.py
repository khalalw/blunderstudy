"""Insert timers in a disposable copy of the package. Run after Scripts/build-core.sh.

cd "$(python3 Scripts/validation/startup_stages.py)"
MEASURE_STARTUP=matrix swift test -c release --disable-automatic-resolution --no-parallel \
    -Xswiftc -DSTARTUP_PROBE --filter syntheticStartupPerformance

Timers inside a stage overlap it. SQL includes key and blob copies. PGN timers
sum thread CPU across workers. Set STARTUP_COUNTS=1 for a separate census of
parses and native calls. Those counters contend across workers, so do not use
the census run for timings.
"""
from pathlib import Path
import shutil
import tempfile

root = Path(__file__).resolve().parents[2]
out = Path(tempfile.mkdtemp(prefix="startup-", dir=root / ".build"))
for name in ("App", "Sources", "Tests", "Scripts/PackageSmoke"):
    shutil.copytree(root / name, out / name)
for name in ("Package.swift", "Package.resolved", "ChessCore/target/release/libblunderstudy.a"):
    (out / name).parent.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(root / name, out / name)
core = out / "Sources/TrainerCore"
(core / "StartupProbe.swift").write_text("""
import Darwin
import Synchronization

enum StartupProbe {
    static let counting = getenv("STARTUP_COUNTS") != nil
    static let counters = Mutex([String: Double]())
    static func take() -> [String: Double] {
        counters.withLock { values in
            defer { values.removeAll() }
            return values
        }
    }
    static func add(_ name: String, _ amount: Double) {
        counters.withLock { $0[name, default: 0] += amount }
    }
    static var ms: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e6 }
    static var thread: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
    static var heap: Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use)
    }
    struct Interval {
        var time = StartupProbe.ms
        var memory = StartupProbe.heap
        mutating func end(_ name: String) {
            let now = StartupProbe.ms, bytes = StartupProbe.heap
            StartupProbe.add(name, now - time)
            StartupProbe.add(name + "Heap", bytes - memory)
            time = now
            memory = bytes
        }
    }
}
""")


def edit(file, *pairs):
    path = core / (file + ".swift")
    source = path.read_text()
    for match, insert in pairs:
        if source.count(match) != 1:
            raise ValueError(f"Expected one match for {match!r} in {path.name}")
        source = source.replace(match, insert)
    path.write_text(source)


def before(match, line):
    return match, line + "\n        " + match


def after(match, line):
    return match, match + "\n        " + line


edit("Library",
     before("self.accounts = sync", "var ui = StartupProbe.Interval()"),
     after("self.games = games\n            self.practice = practice", 'ui.end("publish")'),
     after("await checkpoint { upgrades }", 'ui.end("upgrade")'),
     before("let store = try LocalStore(file: file)", "var restore = StartupProbe.Interval()"),
     before("var data = try store.snapshot(recover: true)", 'restore.end("schema")'),
     before("let (games, practice, analyses, sync) = try validated(&data)", 'restore.end("snapshot")'),
     before("let result = PGN.parse(entry.raw)", "let pgn = StartupProbe.thread"),
     after("let result = PGN.parse(entry.raw)", 'StartupProbe.add("pgnCPU", StartupProbe.thread - pgn)'),
     before("if let link = entry.sync {", '''if StartupProbe.counting, let link = entry.sync {
                StartupProbe.add("linked", 1)
                StartupProbe.add("samePGN", link.raw == entry.raw ? 1 : 0)
            }'''),
     before("let replayed = try validationMap", "var check = StartupProbe.Interval()"),
     before("for (entry, item) in zip(data.games, replayed)", 'check.end("replay")'),
     before("let valid = try validationMap", 'check.end("gameIndex")'),
     before("for (analysis, accepted) in zip(data.analyses, valid)", 'check.end("analysisCheck")'),
     before("var practice = data.practice ?? Practice()", 'check.end("jobIndex")'),
     before("snapshot = data", 'check.end("practiceCheck")'))
edit("PGN",
     after("public static func parse(_ data: Data) -> PGNReport {",
           '''if StartupProbe.counting { StartupProbe.add("parses", 1) }
        let parseStart = StartupProbe.thread
        defer { StartupProbe.add("allPGNCPU", StartupProbe.thread - parseStart) }'''),
     before("var position = initial\n            positions.append(initial)", "let legal = StartupProbe.thread"),
     after("san.append(step.notation)\n            }", 'StartupProbe.add("legalCPU", StartupProbe.thread - legal)'))
edit("RustChess",
     before('let line = tokens.joined(separator: " ")',
            'if StartupProbe.counting { StartupProbe.add(uci ? "nativeUCI" : "nativeSAN", 1) }'))
edit("Decision",
     after("static func validate(_ assessment: Assessment, on position: Position, for move: Move) -> Bool {",
           '''if StartupProbe.counting {
            StartupProbe.add("assessments", 1)
            StartupProbe.add("sameLines", assessment.bestLine == assessment.playedLine ? 1 : 0)
            if let witness = assessment.witness {
                StartupProbe.add("witnesses", 1)
                StartupProbe.add("sameWitness", witness.best == witness.played ? 1 : 0)
                StartupProbe.add("sameBest", witness.best == assessment.bestLine ? 1 : 0)
                StartupProbe.add("samePlayed", witness.played == assessment.playedLine ? 1 : 0)
            }
        }'''))
edit("LocalStore",
     before('try db.records("SELECT id, record FROM games ORDER BY rowid DESC")',
            'var stage = StartupProbe.Interval()'),
     before("let workers = Library.validationWorkers", 'stage.end("games")'),
     before("let decoded = try Library.validationMap", "let startDecode = StartupProbe.ms"),
     before("for (row, job) in zip(rows, decoded.joined())",
            'StartupProbe.add("jobsDecode", StartupProbe.ms - startDecode)'),
     after("result.damagedAnalyses = damaged", 'stage.end("jobs")'),
     before("try db.query(\"SELECT record FROM sync_state", 'stage.end("practice")'),
     # Separate retrieval from the callbacks, which include batched analysis decode.
     before("let status = sqlite3_step(stmt)", "let queryStart = StartupProbe.ms"),
     ('try row(id, bytes.map { Data(bytes: $0, count: count) } ?? Data())',
      '''let blob = bytes.map { Data(bytes: $0, count: count) } ?? Data()
                StartupProbe.add("sql", StartupProbe.ms - queryStart)
                StartupProbe.add("payload", Double(count))
                try row(id, blob)'''),
     before("switch sqlite3_step(stmt)", "let queryStart = StartupProbe.ms"),
     ("try row(Data(bytes: blob, count: count))", '''let data = Data(bytes: blob, count: count)
                    StartupProbe.add("sql", StartupProbe.ms - queryStart)
                    StartupProbe.add("payload", Double(count))
                    try row(data)'''),
     before("guard let game = try? decoder.decode(StoredGame.self",
            'let start = StartupProbe.ms\n            defer { StartupProbe.add("gamesDecode", StartupProbe.ms - start) }'))
edit("PracticeHistory",
     before("let status = sqlite3_step(statement)", "let queryStart = StartupProbe.ms"),
     before("// Drain before copying an oversized record", '''StartupProbe.add("sql", StartupProbe.ms - queryStart)'''),
     before("let data = sqlite3_column_blob(statement, 1)", "let copyStart = StartupProbe.ms"),
     before("if workers > 0 && count <= byteLimit", '''StartupProbe.add("sql", StartupProbe.ms - copyStart)
                    StartupProbe.add("payload", Double(count))
                    let json = StartupProbe.ms'''),
     after("                    } else if !recover { throw failure }", '''if workers == 0 || count > byteLimit {
                        StartupProbe.add(table.rawValue + "Decode", StartupProbe.ms - json)
                    }'''),
     before("let decoded = try Library.validationMap(chunks, workers: workers)", "let json = StartupProbe.ms"),
     after("for chunk in decoded { rows.append(contentsOf: chunk) }",
           'StartupProbe.add(table.rawValue + "Decode", StartupProbe.ms - json)'),
     before("var fields = try PracticeParts.restore", "var stage = StartupProbe.Interval()"),
     before("result.historyLengths = nil", 'stage.end("parts")'),
     before("result.measurements?.records = try read", 'stage.end("attempts")'),
     before("if lengths[2] > 0", 'stage.end("observations")'),
     before("let count = lengths[3]", 'stage.end("thinking")'),
     before("if let study = try? decoder.decode", 'let start = StartupProbe.ms\n            defer { StartupProbe.add("studiesDecode", StartupProbe.ms - start) }'),
     before("guard seen == count", 'stage.end("studies")'))
edit("PracticeParts",
     before("guard let row = try? decoder.decode(T.self", '''let start = StartupProbe.ms
            defer { StartupProbe.add(String(describing: T.self) + "Decode", StartupProbe.ms - start) }'''),
     before("var lab = LabBook()", "var stage = StartupProbe.Interval()"),
     before("var replies = [OpeningID: Preparation]()", 'stage.end("lab")'),
     before("value.registrations = try rows", 'stage.end("repertoire")'),
     before("if version >= 29 {\n            var schedule", 'stage.end("exposures")'),
     before("guard PracticeParts(value) == parts", 'stage.end("reminders")'))
edit("LibraryRecovery",
     before('note("training observations"', 'var phase = StartupProbe.Interval()'),
     before('note("endgame records"', 'phase.end("observationsCheck")'),
     before("let savedAttempts = attempts.count", 'phase.end("labThoughtCheck")'),
     before('note("attempts"', 'phase.end("attemptsCheck")'))
print(out)
