import Foundation
import TrainerCore

let usage = """
Usage: swift run HistoryCleanup [--compact] /path/to/Library.sqlite

Quit Blunderstudy first. Without --compact this checks the library read-only.
--compact keeps a private rollback copy beside the file, removes obsolete
practice rows and compacts the database. Existing backups are untouched.
"""
let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] { print(usage); exit(0) }
let compact = args.first == "--compact"
guard args.count == (compact ? 2 : 1), let path = args.last, !path.isEmpty, !path.hasPrefix("-") else {
    print(usage)
    exit(2)
}
let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
func display(_ report: HistoryCleanup.Report) {
    for j in report.journals {
        print("\(j.name): \(j.live) live, \(j.superseded) superseded, \(j.inactiveRows) rows in \(j.inactiveSlots) inactive slots")
    }
    print("\(report.removable) removable rows, \(report.freePages) free pages, \(report.bytes) database bytes")
}
do {
    if compact {
        let result = try HistoryCleanup.compact(file)
        display(result.before)
        if let backup = result.backup {
            print("Rollback copy: \(backup.lastPathComponent)")
            print("Reopened and verified. Database size: \(result.after.bytes) bytes.")
        } else { print("Nothing to compact.") }
    } else {
        display(try HistoryCleanup.inspect(file))
        print("Read-only check complete. Nothing changed.")
    }
} catch {
    FileHandle.standardError.write(Data("History cleanup: \(error.localizedDescription)\n".utf8))
    exit(1)
}
