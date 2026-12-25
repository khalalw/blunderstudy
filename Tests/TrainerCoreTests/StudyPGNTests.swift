import Foundation
import Testing
@testable import TrainerCore

struct StudyPGNTests {
    @Test(arguments: ["Blunderstudy", "Other"])
    func onlyMarkedStudiesDecodeEscapedNotes(tag: String) throws {
        let input = """
        [Event "Blunderstudy Analysis"]
        [SetUp "1"]
        [FEN "\(Position().fen)"]
        [Result "*"]
        [\(tag) "1"]

        1. e4 {Try %7Bc5%7D 50%25} *
        """
        let metadata = LabMetadata(title: "Candidate moves")
        let study = try Study.importing(input, metadata: metadata)
        let exported = try study.annotatedPGN(in: nil)
        #expect(study.originalPGN(in: nil) == Data(input.utf8))
        #expect(exported == input)
        let copy = try Study.importing(exported, metadata: metadata)
        let expected = tag == "Blunderstudy" ? "Try {c5} 50%" : "Try %7Bc5%7D 50%25"
        #expect(copy.children(of: []).map(\.note) == [expected])
    }
}
