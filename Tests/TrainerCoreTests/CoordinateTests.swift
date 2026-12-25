import Testing
@testable import TrainerCore

struct CoordinateTests {
    @Test func unlimitedDrillsRotateAcrossDecksAndFinishOnDemand() throws {
        for mode in CoordinateMode.allCases {
            for orientation in CoordinateOrientation.allCases {
                var round = CoordinateRound(mode: mode, orientation: orientation, unlimited: true)
                let start = round.side
                var white = 0
                var previous: CoordinateAnswer?
                for number in 1...36 {
                    let prompt = try #require(round.current)
                    #expect(round.number == number)
                    #expect(round.prompts.count == 12)
                    #expect(round.attempts.count == (number - 1) % 12)
                    if round.index == 0 { #expect(prompt.answer != previous) }
                    if round.side == .white { white += 1 }
                    if let board = prompt.position {
                        #expect(board.turn == round.side)
                        #expect(board.parse(prompt.text).map(CoordinateAnswer.move) == prompt.answer)
                        #expect(CoordinateDeck.catalog.contains(prompt))
                    } else {
                        #expect(round.side == start)
                    }
                    previous = prompt.answer
                    round.submit(prompt.answer)
                    round.advance()
                }
                if orientation == .random && (mode == .moves || mode == .mixed) {
                    #expect(white == 18)
                } else {
                    #expect(white == (start == .white ? 36 : 0))
                }
                #expect(round.number == 37 && round.current != nil)
                round.pause(true)
                round.finish()
                #expect(round.current == nil && !round.paused)
                #expect(round.answered == 36)
                let moves = mode == .mixed ? 27 : mode == .moves ? 36 : 0
                for group in [false, true] {
                    let score = BoardPerspective.allCases.map { round.score(side: $0, moves: group, assisted: false) }
                    #expect(score.allSatisfy { $0.total == $0.correct })
                    #expect(score.reduce(0) { $0 + $1.total } == (group ? moves : 36 - moves))
                }
            }
        }
    }

    @Test func unlimitedCorrectionsAndRecentRetriesKeepFirstAttempts() throws {
        var round = CoordinateRound(mode: .trace, orientation: .random, unlimited: true)
        var missed = [(BoardPerspective, CoordinatePrompt)]()
        for _ in 0..<26 {
            let prompt = try #require(round.current)
            missed.append((round.side, prompt))
            round.showLabels()
            round.submit(.square(prompt.answer.destination ^ 1))
            round.submit(prompt.answer)
            round.advance()
        }
        round.finish()
        #expect(round.missCount == 26)
        round.retryMisses()
        for (side, prompt) in missed.suffix(12) {
            #expect(round.current == prompt && round.side == side)
            round.submit(prompt.answer)
            round.advance()
        }
        #expect(round.current == nil && round.missCount == 26 && round.answered == 26)
        for side in BoardPerspective.allCases {
            let score = round.score(side: side, moves: false, assisted: true)
            #expect(score.correct == 0 && score.total == missed.filter { $0.0 == side }.count)
            #expect(round.score(side: side, moves: false, assisted: false).total == 0)
        }
    }

    @Test func autoKeepsBlankBoardsFixedAndRestoresEveryRetrySide() {
        for mode in CoordinateMode.allCases {
            var round = CoordinateRound(mode: mode, orientation: .random)
            for prompt in round.prompts {
                if let position = prompt.position { #expect(position.turn == round.side) }
                else { round.showLabels() }
                if let board = prompt.position, let move = board.legalMoves.first(where: { .move($0) != prompt.answer }) {
                    round.submit(.move(move))
                } else if case let .square(i) = prompt.answer {
                    round.submit(.square((i + 1) % 64))
                }
                round.submit(prompt.answer)
                round.advance()
            }
            #expect(round.attempts.count == 12)
            let blank = round.attempts.filter { $0.prompt.position == nil }
            #expect(blank.allSatisfy { $0.side == blank.first?.side })
            if mode == .mixed || mode == .moves {
                #expect(round.attempts.filter { $0.side == .white }.count == 6)
            }
            round.retryMisses()
            for attempt in round.attempts where !attempt.correct {
                #expect(attempt.side == round.side)
                #expect(attempt.assisted == (attempt.prompt.position == nil))
                #expect(round.current == attempt.prompt)
                round.submit(attempt.prompt.answer)
                round.advance()
            }
            #expect(round.current == nil)
        }
    }

    @Test func catalogRoundTrips() throws {
        let prompts = CoordinateDeck.catalog
        #expect(prompts.count == 2 * CoordinateDeck.lines.count)
        #expect(Set(prompts.compactMap { $0.position?.fen }).count == prompts.count)
        for prompt in prompts {
            let position = try #require(prompt.position)
            let move = try #require(position.parse(prompt.text))
            #expect(position.san(move) == prompt.text)
            #expect(prompt.answer == .move(move))
            let input = BoardInput(position)
            #expect(input.release(from: move.from, to: move.from, selected: nil, dragged: false) == .select(move.from))
            #expect(input.release(from: move.to, to: move.to, selected: move.from, dragged: false) == .play(move))
            #expect(input.release(from: move.from, to: move.to, selected: nil, dragged: true) == .play(move))
            let target: BoardInput.Target = prompt.text.contains("x") ? .capture : .quiet
            #expect(input.targets(from: move.from)[move.to] == target)
        }
    }

    @Test func authoredMovesLeaveNoLosingImmediateExchange() throws {
        for prompt in CoordinateDeck.catalog {
            let board = try #require(prompt.position)
            let move = try #require(board.parse(prompt.text))
            let after = board.playing(move)
            // An even trade is fine. Also catch a move that abandons a different piece.
            let gain = after.balance(for: board.turn) - board.balance(for: board.turn)
            for reply in after.legalMoves where after.pieces[reply.to] != " " {
                #expect(after.exchangeResult(reply, minimum: UInt8(gain + 1)) == .disproved,
                        "\(prompt.text) allows \(after.san(reply))")
            }
        }
    }

    @Test func modesAndPerspective() throws {
        for side in BoardPerspective.allCases {
            for mode in CoordinateMode.allCases {
                var round = CoordinateRound(mode: mode, side: side)
                let count = mode == .mixed ? 3 : (mode == .squares || mode == .trace ? 12 : 0)
                #expect(round.mode == mode && round.prompts.count == 12)
                #expect(round.prompts.prefix(count).allSatisfy { $0.position == nil })
                #expect(Set(round.prompts.prefix(count).map(\.text)).count == count)
                let moves = round.prompts.dropFirst(count)
                #expect(moves.allSatisfy { $0.position?.turn == side })
                if mode != .squares && mode != .trace {
                    #expect(Set(moves.map(\.text)).count == moves.count)
                    let captures = moves.suffix(4).prefix(3)
                    #expect(captures.allSatisfy { $0.text.contains("x") })
                    #expect(Set(captures.map { $0.answer.destination }).count == 3)
                    let last = try #require(moves.last)
                    #expect(last.text.count == 4)
                    #expect(last.position?.parse("N" + last.text.suffix(2)) == nil)
                }
                for prompt in round.prompts {
                    #expect(round.current == prompt)
                    #expect(round.side == side)
                    round.submit(prompt.answer)
                    #expect(round.solved)
                    round.advance()
                    #expect(round.feedback == nil)
                }
                #expect(round.current == nil)
                #expect(round.attempts.count == 12)
                #expect(round.attempts.allSatisfy { $0.correct && !$0.assisted })
                round.retryMisses()
                #expect(round.current == nil)
            }
        }
    }

    @Test func blackKnightAndDisambiguation() throws {
        let prompt = try #require(CoordinateDeck.catalog.first { $0.text == "Nf6" })
        let position = try #require(prompt.position)
        let correct = try #require(position.parse("g8f6"))
        #expect(prompt.answer == .move(correct))
        #expect(prompt.spoken == "Play knight F 6")
        #expect(Set(BoardInput(position).targets(from: correct.from).keys) == [52, 45, 47])
        let wrong = try #require(position.parse("Nh6"))
        let feedback = try #require(CoordinateFeedback.compare(.move(wrong), with: prompt, side: .black))
        #expect(!feedback.correct)
        #expect(feedback.attempted == wrong.to && feedback.target == correct.to)
        #expect(feedback.message.contains("2 squares right"))
        let other = try #require(CoordinateDeck.catalog.first { $0.text == "Nbd2" })
        let board = try #require(other.position)
        #expect(board.parse("Nd2") == nil)
        let knight = try #require(board.parse("Nfd2"))
        let hint = try #require(CoordinateFeedback.compare(.move(knight), with: other, side: .white))
        #expect(!hint.correct)
        #expect(hint.attempted == 21 && hint.target == 1)
        #expect(hint.message.contains("b-file"))
    }

    @Test func squareHintsFollowPlayer() throws {
        for side in BoardPerspective.allCases {
            for index in 0..<64 {
                let square = side.square(at: index)
                let prompt = CoordinatePrompt(square: square)
                #expect(prompt.text == side.label(at: index))
                let horizontal = side.square(at: index ^ 1)
                let vertical = side.square(at: index ^ 8)
                let file = try #require(CoordinateFeedback.compare(.square(horizontal), with: prompt, side: side))
                let rank = try #require(CoordinateFeedback.compare(.square(vertical), with: prompt, side: side))
                #expect(file.message.contains(index % 2 == 0 ? "left" : "right"))
                #expect(rank.message.contains(index / 8 % 2 == 0 ? "up" : "down"))
            }
        }
        #expect(BoardPerspective.black.label(at: 37) == "c5")
    }

    @Test func pauseCorrectionsAndLabels() throws {
        var round = CoordinateRound(mode: .mixed, side: .black)
        let first = try #require(round.current)
        round.pause(true)
        round.showLabels()
        round.submit(first.answer)
        round.advance()
        #expect(round.attempts.isEmpty && !round.usedLabels && round.current == first)
        round.pause(false)
        round.submit(.square(-1))
        round.advance()
        #expect(round.attempts.isEmpty && round.index == 0)
        round.submit(.square(first.answer.destination ^ 1))
        round.showLabels()
        round.advance()
        #expect(round.current == first && !round.solved)
        round.submit(first.answer)
        round.submit(first.answer)
        round.pause(true)
        round.advance()
        #expect(round.index == 0)
        round.pause(false)
        round.advance()
        #expect(!round.usedLabels && round.index == 1)
        #expect(!round.attempts[0].assisted && !round.attempts[0].correct)
        round.showLabels()
        for prompt in round.prompts.dropFirst() {
            round.submit(prompt.answer)
            round.advance()
        }
        #expect(round.attempts.filter(\.assisted).count == 1)
        #expect(round.attempts[1].assisted && round.attempts[1].correct)
        round.retryMisses()
        #expect(round.retrying && round.prompts == [first])
        round.submit(first.answer)
        round.advance()
        #expect(round.current == nil && round.attempts.count == 12)
        #expect(round.attempts.filter(\.correct).count == 11)
    }

    @Test func cancellationsIllegalMovesAndScoring() throws {
        var round = CoordinateRound(mode: .moves, side: .white)
        let prompt = try #require(round.current)
        let position = try #require(prompt.position)
        let move = try #require(position.parse(prompt.text))
        let input = BoardInput(position)
        let inactive = try #require(position.pieces.indices.first { input.owns($0) && $0 != move.from })
        for end in [move.from, inactive, nil] {
            _ = input.release(from: move.from, to: end, selected: move.from, dragged: false) { round.illegalMove() }
        }
        _ = input.release(from: move.from, to: nil, selected: nil, dragged: true) { round.illegalMove() }
        round.submit(.square(move.to))
        #expect(round.feedback == nil)
        _ = input.release(from: move.from, to: inactive, selected: nil, dragged: true) { round.illegalMove() }
        #expect(round.feedback == .illegal && round.attempts.isEmpty)
        let other = try #require(position.legalMoves.first { $0 != move })
        round.submit(.move(other))
        round.submit(.move(move))
        round.submit(.move(other))
        #expect(round.solved && round.attempts.count == 1)
        #expect(!round.attempts[0].correct)
        round.advance()
        round.advance()
        #expect(round.index == 1)
    }
}
