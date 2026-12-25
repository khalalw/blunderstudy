import Foundation
import Testing
@testable import TrainerCore

struct StudyExchangeTests {
    let details = LabMetadata(title: "Local chapter")
    let game = #"""
    [Event "Round \"A\""]
    [Site "https://lichess.org/1Ab23Cd4"]
    [White "Example A"]
    [Black "Example B"]
    [WhiteElo "1456"]
    [Result "1-0"]
    [Extra "back\\slash"]

    {Position} 1. {First idea} e4!? $14 {My first comment} {[%clk 0:05:00] [%eval 0.3]} ( {An alternative} 1. d4 d5 (1... Nf6 $132)) 1... e5 ;A reply
    2. Nf3 1-0
    """#

    @Test func tagsAndAnnotationsSurviveEditsAndReimport() throws {
        var value = try Study.importing(game, metadata: details)
        #expect(value.document?.original == game)
        #expect(value.exchange?.tags.first?.value == "Round \"A\"")
        #expect(value.exchange?.tags.last?.value == "back\\slash")
        #expect(value.exchange?.result == "1-0")
        #expect(value.nodes.first?.note == "Position")
        #expect(value.nodes[1].nags == [5, 14])
        #expect(value.nodes[1].glyphs == "!? $14")
        #expect(value.nodes[1].beforeComments == ["First idea"])
        #expect(value.nodes[1].comments.count == 2)
        #expect(value.nodes[1].check == nil)
        #expect(value.children(of: [])[1].beforeComments == ["An alternative"])
        #expect(value.children(of: ["e2e4"]).first?.note == "A reply")
        #expect(value.children(of: ["d2d4"]).last?.nags == [132])
        value.go(["d2d4"])
        try value.editPGN(tags: value.editableTags + [.init("Annotator", "Synthetic")],
                          before: "A {second} idea 50% %7B", glyphs: [1, 255])
        let export = try value.annotatedPGN(in: nil)
        let copy = try Study.importing(export, metadata: details)
        #expect(copy.mainLine == value.mainLine)
        #expect(copy.children(of: [])[1].beforeComments == ["A {second} idea 50% %7B"])
        #expect(copy.children(of: [])[1].nags == [1, 255])
        #expect(try copy.annotatedPGN(in: nil) == export)
        #expect(value.document?.original == game)
        #expect(PGN.parse(Data(export.utf8)).games.first?.tags["Annotator"] == "Synthetic")
    }

    @Test func blackSetupAndResultIntegrity() throws {
        let fen = "8/8/8/3k4/4p3/4P3/5K2/8 b - - 0 37"
        let text = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n37... Kc5! (37... Kc6) *"
        let value = try Study.importing(text, metadata: details)
        let result = try value.annotatedPGN(in: nil)
        #expect(result.contains("37... Kc5 $1"))
        #expect(try Study.importing(result, metadata: details).nodes.count == 3)
        for bad in [game.replacingOccurrences(of: "Nf3 1-0", with: "Nf3 0-1"),
                    "1. e4 $256 *", "1. e4 (1. e4 {other}) *", "1. e4 (1. Qa9) *",
                    "1. e4 (1. d4 *", "1. e4 {broken *", "1. e4 () *",
                    "[Status \"playing\"]\n1. e4 *", "[Variant \"Atomic\"]\n1. e4 *"] {
            #expect(throws: (any Error).self) { try Study.importing(bad, metadata: details) }
        }
    }

    @Test func returnedAnnotationsAreAppendOnlyAndIdempotent() throws {
        let item = LibraryGame(game: try #require(PGN.parse(Data(game.utf8)).games.first), side: .black, imported: .now)
        var value = try Study.wholeGame(item)
        value.go(["e2e4"])
        value.note = "Local replacement"
        let returned = game.replacingOccurrences(of: "My first comment", with: "Returned comment")
            .replacingOccurrences(of: "Nf3 1-0", with: "Nf3 (2. Bc4) 1-0")
        try value.mergePGN(returned, in: item)
        #expect(value.path == ["e2e4"])
        #expect(value.note.contains("Local replacement\nReturned comment"))
        #expect(value.exchange?.returns == [returned])
        #expect(value.children(of: ["e2e4", "e7e5"]).count == 2)
        #expect(value.originalPGN(in: item) == item.game.raw)
        value.note = "Intentional edit"
        let exported = try value.annotatedPGN(in: item)
        try value.mergePGN(returned, in: item)
        #expect(value.note == "Intentional edit")
        for bad in [returned.replacingOccurrences(of: "1Ab23Cd4", with: "1Ab23Cd5"),
                    returned.replacingOccurrences(of: "Example A", with: "Example C"),
                    returned.replacingOccurrences(of: "Nf3 (2. Bc4)", with: "Nc3"),
                    returned.replacingOccurrences(of: "Bc4", with: "Bh8")] {
            #expect(throws: (any Error).self) { try value.mergePGN(bad, in: item) }
            #expect(try value.annotatedPGN(in: item) == exported)
        }
        value.go(["d2d4"])
        value.promoteBranch()
        #expect(throws: (any Error).self) { try value.annotatedPGN(in: item) }
        #expect(try value.annotatedPGN(in: item, mode: .analysis).hasSuffix("*"))
        #expect(value.originalPGN(in: item) == Data(game.utf8))
    }

    @Test @MainActor func collectionKeepsRecordBytesAndSavesAtomically() async throws {
        let a = "\u{feff}" + game.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n\r\n"
        let b = "[Event \"Bad\"]\n\n1. Qa9 *\n\n"
        let c = "[Event \"Third\"]\n\n1. d4 {Independent} *\n"
        let batch = try StudyExchangeRecord.read(Data((a + b + c).utf8))
        #expect(batch.map(\.id) == [1, 2, 3])
        #expect(batch[1].study == nil && batch[1].problem != nil)
        let studies = batch.compactMap(\.study)
        try #require(studies.count == 2)
        #expect(studies[0].document?.original == a && studies[1].document?.original == c)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Study.sqlite")
        let library = Library()
        await library.open(file: file)
        #expect(throws: (any Error).self) { try library.importStudies(studies + studies, collection: "Lessons") }
        #expect(library.practice.studies.isEmpty)
        _ = try library.importStudies(studies, collection: "Lessons")
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.practice.studies.map(\.collection) == ["Lessons", "Lessons"])
        #expect(reopened.practice.attempts.isEmpty && reopened.practice.schedule.isEmpty && reopened.games.isEmpty)
        #expect(try reopened.studyExport([studies[0].id], mode: .original) == Data(a.utf8))
        let edited = try reopened.studyExport(studies.map(\.id), mode: .annotated)
        #expect(try StudyExchangeRecord.read(edited).compactMap(\.study).count == 2)
        let stripped = String(decoding: try reopened.studyExport(studies.map(\.id), mode: .privateCopy), as: UTF8.self)
        for term in ["Example", "1456", "lichess", "%eval", "Independent", "$14", "Local chapter", "Lessons"] {
            #expect(!stripped.contains(term))
        }
        let analysis = try studies[0].annotatedPGN(in: nil, mode: .analysis)
        #expect(analysis.contains("[%clk") && !analysis.contains("lichess.org"))
    }

    @Test func cancellationRejectsBatch() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try StudyExchangeRecord.read(Data(game.utf8))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func unfinishedProviderGamesStayOutOfIndependentStudies() throws {
        let urls = [
            "https://lichess.org/1Ab23Cd4", "https://lichess.org/game/1Ab23Cd4/black",
            "https://www.chess.com/game/live/12345", "https://chess.com/game/daily/12345?example=1"
        ]
        for url in urls {
            for key in ["Site", "Link"] {
                let raw = "[\(key) \"\(url)\"]\n[Result \"*\"]\n\n1. e4 *"
                #expect(throws: StorageError.self) { try Study.importing(raw, metadata: details) }
                let preview = try StudyExchangeRecord.read(Data(raw.utf8))
                #expect(preview.first?.problem != nil && preview.first?.study == nil)
            }
        }
        for site in ["https://lichess.org/study/1Ab23Cd4", "https://lichess.org/analysis",
                     "https://lichess.org/training", "https://www.chess.com/analysis"] {
            let text = "[Site \"\(site)\"]\n\n1. d4 *"
            var independent = try Study.importing(text, metadata: details)
            #expect(independent.document?.original == text)
            #expect(throws: StorageError.self) {
                try independent.editPGN(tags: [.init("Link", urls[0])], before: "", glyphs: [])
            }
        }
    }

    @Test func oldNotebookRestoresOriginalEvenWhenNewImportsWouldRejectIt() throws {
        var old = try Study.importing("1.e4 *", metadata: details)
        old.go(["e2e4"])
        old.note = "Edited later"
        old.exchange = nil
        let source = "[Site \"https://lichess.org/1Ab23Cd4\"]\n\n1.e4 *"
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        var document = try #require(json["document"] as? [String: Any])
        document["original"] = source
        json["document"] = document
        let value = try JSONDecoder().decode(Study.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(value.valid(in: nil) && value.id == old.id && value.path == old.path)
        #expect(value.note == old.note && value.originalPGN(in: nil) == Data(source.utf8))
    }

    @Test func fragmentMergesCheckAttributionWhenPresent() throws {
        let first = "[White \"A\"]\n[Black \"B\"]\n[Date \"2020.01.01\"]\n\n1. e4 *"
        var target = try Study.importing(first, metadata: details)
        for tag in ["White \"C\"", "Black \"C\"", "Date \"2020.02.01\""] {
            let incoming = "[\(tag)]\n\n1. d4 *"
            #expect(throws: StorageError.self) { try target.mergePGN(incoming, in: nil) }
            #expect(target.children(of: []).count == 1 && target.exchange?.returns.isEmpty == true)
        }
        try target.mergePGN("[White \"a\"]\n\n1. d4 *", in: nil)
        #expect(target.children(of: []).count == 2)
    }

    @Test func recoversAfterMissingBodyAndTrailingWhitespaceInHeaderlessInput() throws {
        let first = "[Event \"Broken\"]\n\n"
        let second = "[Event \"Valid\"]\n1. d4 *"
        let records = try StudyExchangeRecord.read(Data((first + second).utf8))
        try #require(records.count == 2)
        #expect(records[0].problem != nil && records[1].study?.document?.original == second)
        for end in ["*", "1-0", "0-1", "1/2-1/2"] {
            let a = "1. e4 \(end) \t  \r\n\r\n"
            let b = "1. d4 *\n"
            let rows = try StudyExchangeRecord.read(Data((a + b).utf8))
            #expect(rows.compactMap { $0.study?.document?.original } == [a,b])
        }
    }
}
