import Foundation

public enum CoordinateMode: String, CaseIterable, Sendable {
    case mixed = "Mixed", squares = "Squares", moves = "Moves", trace = "Trace"
}

public enum CoordinateOrientation: String, CaseIterable, Sendable {
    case white, black, random
}

public enum CoordinateAnswer: Equatable, Sendable {
    case square(Int)
    case move(Move)

    var destination: Int {
        switch self {
        case let .square(index): index
        case let .move(move): move.to
        }
    }
}

public struct CoordinatePrompt: Equatable, Sendable {
    public let position: Position?
    public let answer: CoordinateAnswer
    public let text: String

    init(square: Int) {
        position = nil
        answer = .square(square)
        text = squareName(square)
    }

    // The arrows follow the display, so rotating the board reverses both axes.
    init(trace target: Int, side: BoardPerspective) {
        let end = side.cell(for: target)
        let dx = (end % 8 < 4 ? -1 : 1) * Int.random(in: 1...3)
        let dy = (end / 8 < 4 ? -1 : 1) * Int.random(in: 1...3)
        let start = side.square(at: end - dx - 8 * dy)
        position = nil
        answer = .square(target)
        text = "\(squareName(start)) \(dx < 0 ? "←" : "→")\(abs(dx)) \(dy < 0 ? "↑" : "↓")\(abs(dy))"
    }

    init?(position: Position, move: Move) {
        guard position.legalMoves.contains(move) else { return nil }
        let san = position.san(move)
        guard position.parse(san) == move else { return nil }
        self.position = position
        answer = .move(move)
        text = san
    }

    /// Speak SAN as a move, without adding the origin of an unambiguous piece.
    public var spoken: String {
        let words: [Character: String] = [
            "K": "king", "Q": "queen", "R": "rook", "B": "bishop", "N": "knight",
            "←": "left", "→": "right", "↑": "up", "↓": "down",
            "x": "takes", "+": "check", "#": "checkmate", "a": "ay"
        ]
        return (text.contains(" ") ? "Start at " : position == nil ? "Find " : "Play ") +
            text.map { words[$0] ?? $0.uppercased() }.joined(separator: " ")
    }
}

public struct CoordinateFeedback: Equatable, Sendable {
    public let attempted: Int?
    public let target: Int?
    public let message: String
    public let correct: Bool

    static let illegal = Self(attempted: nil, target: nil, message: "That move isn’t legal. Try again.", correct: false)

    static func compare(_ answer: CoordinateAnswer, with prompt: CoordinatePrompt,
                        side: BoardPerspective) -> Self? {
        let actual = answer.destination
        let target = prompt.answer.destination
        let description: String
        switch (answer, prompt.answer) {
        case (.square, .square):
            guard (0..<64).contains(actual) else { return nil }
            description = "You chose \(squareName(actual))."
        case let (.move(move), .move(expected)):
            guard let position = prompt.position else { return nil }
            guard position.legalMoves.contains(move) else { return .illegal }
            description = "You played \(position.san(move))."
            if actual == target && move.from != expected.from {
                let file = squareName(expected.from).prefix(1)
                let reason = prompt.text.count == 4 && prompt.text.dropFirst().first == file.first
                    ? "The \(file) in \(prompt.text) means start on the \(file)-file."
                    : "Start on \(squareName(expected.from)) for \(prompt.text)."
                return Self(attempted: move.from, target: expected.from,
                            message: description + " " + reason, correct: false)
            }
        default: return nil
        }
        if answer == prompt.answer {
            return Self(attempted: nil, target: target, message: "Correct", correct: true)
        }
        let from = side.cell(for: actual), to = side.cell(for: target)
        let dx = to % 8 - from % 8, dy = to / 8 - from / 8
        let hint: String
        if dx == 0 || dy == 0 {
            let distance = abs(dx + dy)
            let direction = dx == 0 ? (dy > 0 ? "down" : "up") : (dx > 0 ? "right" : "left")
            hint = "Move \(distance) square\(distance == 1 ? "" : "s") \(direction) to \(squareName(target))."
        } else {
            hint = "Try \(squareName(target)) instead."
        }
        return Self(attempted: actual, target: target, message: description + " " + hint, correct: false)
    }
}

/// Only the first legal submission for each original prompt is scored.
public struct CoordinateRound: Sendable {
    public struct Attempt: Sendable {
        public let side: BoardPerspective
        public let prompt: CoordinatePrompt
        public let correct: Bool
        public let assisted: Bool
    }

    public let mode: CoordinateMode
    public let orientation: CoordinateOrientation
    public let unlimited: Bool
    private var sides: [BoardPerspective]
    public var side: BoardPerspective { sides[min(index, sides.count - 1)] }
    public private(set) var prompts: [CoordinatePrompt]
    // Retain one deck and the latest 12 missed prompts, even in an all-day drill.
    public private(set) var attempts: [Attempt] = []
    private var misses: [Attempt] = []
    public private(set) var missCount = 0
    private struct Group: Hashable, Sendable {
        let side: BoardPerspective
        let moves: Bool
        let assisted: Bool
    }
    private var totals = [Group: (correct: Int, total: Int)]()
    private var completed = 0
    public var answered: Int { totals.values.reduce(0) { $0 + $1.total } }
    public var number: Int { completed + index + 1 }
    public private(set) var index = 0
    public private(set) var retrying = false
    public private(set) var paused = false
    public private(set) var feedback: CoordinateFeedback?
    public private(set) var usedLabels = false
    public var current: CoordinatePrompt? { prompts.indices.contains(index) ? prompts[index] : nil }
    public var solved: Bool { feedback?.correct == true }

    public init(mode: CoordinateMode, side: BoardPerspective) {
        self.init(mode: mode, orientation: side == .white ? .white : .black)
    }

    public init(mode: CoordinateMode, orientation: CoordinateOrientation, unlimited: Bool = false) {
        let start: BoardPerspective
        switch orientation {
        case .white: start = .white
        case .black: start = .black
        case .random: start = Bool.random() ? .white : .black
        }
        self.init(mode: mode, orientation: orientation, unlimited: unlimited, blankSide: start)
    }

    private init(mode: CoordinateMode, orientation: CoordinateOrientation, unlimited: Bool, blankSide: BoardPerspective) {
        let squares = mode == .squares ? 12 : (mode == .mixed ? 3 : 0)
        self.mode = mode
        self.orientation = orientation
        self.unlimited = unlimited
        // Only pieces give an unlabelled board a visible orientation. In Mixed,
        // count the three fixed warm-ups toward the six prompts on each side.
        sides = Array(repeating: blankSide, count: 12)
        if orientation == .random && (mode == .mixed || mode == .moves) {
            let other: BoardPerspective = blankSide == .white ? .black : .white
            for i in 6..<12 { sides[i] = other }
            sides[squares...].shuffle()
        }
        if mode == .trace {
            prompts = zip((0..<64).shuffled(), sides).map { CoordinatePrompt(trace: $0, side: $1) }
            return
        }
        prompts = (0..<64).shuffled().prefix(squares).map(CoordinatePrompt.init(square:))
        if squares < 12 {
            let count = 12 - squares
            if orientation == .random {
                let white = CoordinateDeck.moves(count: count, side: .white)
                let black = CoordinateDeck.moves(count: count, side: .black)
                for i in 0..<count {
                    prompts.append(sides[squares + i] == .black ? black[i] : white[i])
                }
            } else {
                prompts += CoordinateDeck.moves(count: count, side: blankSide)
            }
        }
    }

    public func score(side: BoardPerspective, moves: Bool, assisted: Bool) -> (correct: Int, total: Int) {
        totals[Group(side: side, moves: moves, assisted: assisted)] ?? (0, 0)
    }

    public mutating func showLabels() {
        if !paused && !solved && current != nil { usedLabels = true }
    }

    public mutating func pause(_ value: Bool) {
        if current != nil { paused = value }
    }

    public mutating func illegalMove() {
        if !paused && !solved && current?.position != nil { feedback = .illegal }
    }

    public mutating func submit(_ answer: CoordinateAnswer) {
        guard !paused, !solved, let current,
              let result = CoordinateFeedback.compare(answer, with: current, side: side) else { return }
        feedback = result
        if !retrying && attempts.count == index && result.target != nil {
            let attempt = Attempt(side: side, prompt: current, correct: result.correct, assisted: usedLabels)
            attempts.append(attempt)
            let group = Group(side: side, moves: current.position != nil, assisted: usedLabels)
            totals[group, default: (0, 0)].total += 1
            if result.correct {
                totals[group]?.correct += 1
            } else {
                missCount += 1
                if misses.count == 12 { misses.removeFirst() }
                misses.append(attempt)
            }
        }
    }

    public mutating func advance() {
        guard !paused, solved else { return }
        index += 1
        feedback = nil
        usedLabels = false
        if unlimited && !retrying && index == prompts.count {
            let previous = prompts.last?.answer
            completed += index
            let next = CoordinateRound(mode: mode, orientation: orientation, unlimited: true, blankSide: sides[0])
            prompts = next.prompts
            sides = next.sides
            if prompts.first?.answer == previous {
                prompts.swapAt(0, 1)
                sides.swapAt(0, 1)
            }
            attempts.removeAll(keepingCapacity: true)
            index = 0
        }
    }

    public mutating func finish() {
        index = prompts.count
        paused = false
        feedback = nil
        usedLabels = false
    }

    public mutating func retryMisses() {
        guard current == nil, !misses.isEmpty else { return }
        prompts = misses.map(\.prompt)
        sides = misses.map(\.side)
        index = 0
        completed = 0
        retrying = true
    }
}

enum CoordinateDeck {
    // Each line supplies two independent prompts, just before its final White and Black moves.
    static let lines = [
        "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6",
        "d4 Nf6 c4 g6 Nc3 Bg7",
        "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 a6 Be3 e5",
        "e4 e6 d4 d5 e5 c5 c3 Nc6 Nf3 Qb6",
        "c4 e5 Nc3 Nf6 g3 Nc6 Bg2 Bb4",
        "d4 d5 c4 e6 Nc3 Nf6 Bg5 Be7 e3 O-O Rc1 c6",
        "e4 c6 d4 d5 e5 Bf5 h4 h5",
        "d4 Nf6 Nf3 e6 Bf4 b6 e3 Bb7",
        "e4 e5 Nf3 Nc6 Bc4 Bc5 O-O Nf6 d3 d6 Re1 O-O c3 Re8",
        "e4 c5 Nc3 Nc6 g3 g6 Bg2 Bg7 d3 d6 f4 e6",
        "Nf3 d5 g3 c5 Bg2 Nc6 O-O e5 d3 Nf6",
        "e4 d5 exd5 Qxd5 Nc3 Qa5 d4 c6 Bc4 Bf5",
        "d4 d5 c4 c6 Nf3 Nf6 Nc3 e6 e3 Nbd7 Qc2 Bd6",
        "e4 c5 Nf3 d6 Bb5+ Bd7 Bxd7+ Qxd7 O-O Nf6 Re1 Nc6",
        "d4 d5 c4 c6 Nf3 Nf6 e3 Bf5 Qb3 Qb6",
        "e4 c5 Nf3 Nc6 Bb5 g6 O-O Bg7 Re1 e5",
        "d4 Nf6 c4 e6 Nf3 b6 g3 Ba6 b3 Bb4+ Bd2 Be7 Bg2 c6",
        "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 g6 Be3 Bg7 f3 Nc6",
        "e4 e5 Nf3 Nc6 Bc4 Bc5 O-O Nf6 d3 d6 c3 O-O Nbd2 Bb6",
        "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6 O-O Be7 Re1 b5 Bb3 d6 c3 O-O h3 Nb8 d4 Nbd7 Nbd2 Bb7",
        "e4 e5 Nf3 Nc6 Bc4 Nf6 Ng5 d5 exd5 Na5 Bb5+ c6 dxc6 bxc6 Be2 h6 Nf3 e4 Ne5 Bd6",
        "e4 e5 Nf3 Nc6 Bb5 Nf6 O-O a6 Bxc6 dxc6",
        "d4 d5 c4 e6 Nc3 Nf6 cxd5 exd5",
        "e4 e6 d4 d5 Nc3 Nf6 exd5 Nxd5",
        "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 Nc6 Nxc6 bxc6",
        "d4 Nf6 c4 g6 Nc3 d5 cxd5 Nxd5",
        "e4 c6 d4 d5 exd5 cxd5",
        "d4 d5 c4 e6 Nc3 Nf6 Bg5 Be7 e3 O-O Nf3 h6 Bxf6 Bxf6",
        "d4 Nf6 c4 e6 Nc3 Bb4 e3 O-O Bd3 d5 Nf3 c5 O-O Nc6 a3 Bxc3 bxc3 dxc4",
        "c4 Nf6 Nc3 e6 Nf3 d5 d4 Be7 Bg5 O-O e3 Nbd7 Rc1 c6 Bd3 dxc4 Bxc4 Nd5 Bxe7 Qxe7",
        "d4 d5 c4 dxc4 e3 e5 Bxc4 exd4",
        "e4 d5 exd5 Qxd5",
        "d4 d5 Nf3 Nf6 Nbd2 Nbd7",
        "e4 e5 Nf3 Nf6 d3 d6 Nfd2 Nfd7",
        "c4 c5 Nc3 Nc6 e3 e6 Nge2 Nge7",
        "d4 d5 Nf3 Nf6 e3 e6 Bd3 Bd6 O-O O-O b3 b6 Bb2 Bb7 Nbd2 Nbd7 Ne5 Ne4 Ndf3 Ndf6",
    ]

    static let catalog: [CoordinatePrompt] = lines.flatMap { line -> [CoordinatePrompt] in
        let tokens = line.split(separator: " ")
        var position = Position()
        var pair = [CoordinatePrompt]()
        for (index, token) in tokens.enumerated() {
            guard let move = position.parse(String(token)) else { return [] }
            if index >= tokens.count - 2 {
                guard let prompt = CoordinatePrompt(position: position, move: move),
                      prompt.text == token else { return [] }
                pair.append(prompt)
            }
            position = position.playing(move)
        }
        return pair
    }

    static func moves(count: Int, side: BoardPerspective) -> [CoordinatePrompt] {
        let pool = catalog.filter { $0.position?.turn == side }.shuffled()
        var destinations = Set<Int>()
        let captures = pool.filter {
            $0.text.contains("x") && destinations.insert($0.answer.destination).inserted
        }.prefix(3)
        // Shuffle the authored continuations, never substitute an arbitrary legal move.
        var seen = Set<String>()
        let quiet = pool.filter { !$0.text.contains("x") && seen.insert($0.text).inserted }
        let specific = quiet.filter { $0.text.count > 3 }.prefix(1)
        let simple = quiet.filter { $0.text.count <= 3 }.prefix(count - captures.count - specific.count)
        return Array(simple) + Array(captures) + Array(specific)
    }
}
