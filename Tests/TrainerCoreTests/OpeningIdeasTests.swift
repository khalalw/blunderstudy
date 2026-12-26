import Foundation
import Testing
@testable import TrainerCore

struct OpeningIdeasTests {
    @Test func everyEntryHasLegalNotationAndItsOwnKey() throws {
        #expect(OpeningIdeas.entries.count == 20)
        #expect(OpeningIdeas.byPosition.values.reduce(0) { $0 + $1.count } == 20)
        #expect(Set(OpeningIdeas.entries.map(\.text)).count == 20)
        for entry in OpeningIdeas.entries {
            var board = Position()
            let tokens = entry.line.split(separator: " ")
            let last = try #require(tokens.last)
            #expect(entry.text.hasPrefix("\(last) "))
            #expect(entry.text.hasSuffix("."))
            #expect(entry.text.split(separator: ".").count <= 2)
            for (ply, token) in tokens.enumerated() {
                let move = try #require(board.parse(String(token)))
                #expect(board.san(move) == String(token))
                let after = board.playing(move)
                if ply == tokens.count - 1 {
                    #expect(MoveComment(before: board, move: move, after: after).openingIdea == entry.text)
                }
                board = after
            }
        }
    }

    private func note(_ line: String, _ san: String) throws -> String? {
        var board = Position()
        for token in line.split(separator: " ") {
            let move = try #require(board.parse(String(token)))
            board = board.playing(move)
        }
        let move = try #require(board.parse(san))
        return MoveComment(before: board, move: move, after: board.playing(move)).openingIdea
    }

    @Test func transpositionsMatchButSimilarMovesDoNot() throws {
        let direct = try #require(try note("e4 e5 Nf3 Nc6", "Bc4"))
        #expect(try note("Nf3 e5 e4 Nc6", "Bc4") == direct)
        #expect(try note("e4 e5 Nf3 Nc6", "Be2") == nil)
        #expect(try note("e4 e5 Nf3 Nf6", "Bc4") == nil)
        #expect(try note("e4 e5", "Bc4") == nil)
        #expect(try note("", "a3") == nil)
    }

    @Test func everyPlanReachesReviewAndRevealedPractice() throws {
        for entry in OpeningIdeas.entries {
            let game = try #require(PGN.parse(Data(("1." + entry.line + " 1/2-1/2").utf8)).games.first)
            let index = game.moves.count - 1
            let review = try #require(game.reviewExplanation(at: index, analysis: nil))
            #expect(review.hasPrefix(entry.text))
            let practice = PracticeLesson.line(from: game.positions[index], moves: [game.moves[index].uci])
            #expect(practice == entry.text)
            #expect(practice?.contains("openings the app knows") == false)
        }
    }

    @Test func reportMentionsCoverageOnlyAfterTheLastExactMatch() throws {
        for (pgn, exit) in [("1.c4 d5 2.d4 h6 3.h3 1-0", 3), ("1.d4 d5 2.c4 e6 3.h3 1-0", 4)] {
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            for index in game.moves.indices {
                let note = try #require(game.reviewNote(at: index, analysis: nil, inReport: true))
                #expect(note.text == game.reviewExplanation(at: index, analysis: nil))
                #expect(note.text.contains("This leaves the openings the app knows") == (index == exit))
                #expect(!note.text.contains("mistake"))
            }
        }
        let rejoined = try #require(PGN.parse(Data("1.c4 d5 2.d4 1-0".utf8)).games.first)
        for index in rejoined.moves.indices {
            #expect(rejoined.reviewExplanation(at: index, analysis: nil)?.contains("openings the app knows") == false)
        }
    }
}
