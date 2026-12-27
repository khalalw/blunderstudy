import Foundation

struct LabPath: Codable, Sendable, Equatable {
    let stage: LabSelection?
    let available: Date
}

public struct LabSuggestion: Sendable {
    public let exercise: LabExercise
    public let selection: LabSelection
    public let relatedTo: String?
}

extension LabRun {
    public var recall: Bool? {
        guard selection == .due else { return nil }
        if hints?.contains(where: { $0.ply == start }) == true { return false }
        return decisions.first { $0.ply == start }?.kept(seed.goal)
    }

    public var stage: String {
        switch selection {
        case .fresh: "Practice"
        case .chosen: "Selected"
        case .due: "Due recall"
        case .retry: "Retry"
        case .leadIn: "Earlier start"
        case .defense: varied ? "Different defense" : "Related replay"
        case .unfamiliar: "Unfamiliar"
        }
    }

    public var varied: Bool {
        guard let previousReplies else { return false }
        for i in start..<ply where line.boards[i].turn != side {
            let key = line.boards[i].referenceKey.base64EncodedString()
            if let prior = previousReplies[key], !prior.contains(line.moves[i].uci) { return true }
        }
        return false
    }

    var avoiding: Set<String> { previousReplies?[line.key] ?? [] }
    var completedStep: Bool {
        !assisted && !uncertain && firstMiss == nil && (reachedGoal || lessonCompleted)
    }
}

extension LabBook {
    func priorReplies(to exercise: LabExercise) -> [String:Set<String>] {
        var replies = [String:Set<String>]()
        for run in history where run.side == exercise.side && (run.seed.key == exercise.key ||
            run.relatedTo == exercise.key || run.seed.source == exercise.source) {
            for ply in run.start..<run.ply where run.line.boards[ply].turn != run.side {
                let key = run.line.boards[ply].referenceKey.base64EncodedString()
                replies[key, default: []].insert(run.line.moves[ply].uci)
            }
        }
        return replies
    }

    // Advance an invitation, never the parent's FSRS grade. A finished step
    // requires actual feedback. A skipped or assisted line remains practice.
    mutating func archive(_ run: LabRun, at now: Date) {
        history.append(run)
        let tomorrow = now.addingTimeInterval(86_400)
        if run.selection == .due, var card = cards[run.seed.key] {
            if run.recall == false { card.path = nil }
            if run.recall == true, card.path == nil, run.feedback != nil {
                card.path = LabPath(stage: .leadIn, available: tomorrow)
            }
            cards[run.seed.key] = card
        }
        guard let parent = run.relatedTo, var card = cards[parent], let path = card.path,
              path.available <= run.started else { return }
        let stage: LabSelection?
        if run.completedStep && run.feedback != nil {
            switch run.selection {
            case .leadIn: stage = .defense
            case .defense: stage = .unfamiliar
            case .unfamiliar: stage = nil
            default: return
            }
        } else {
            stage = run.selection
        }
        card.path = LabPath(stage: stage, available: tomorrow)
        cards[parent] = card
    }
}

extension LabExercise {
    // Restrict transfer to identifiable, narrow material tasks. More complicated
    // endings still get recall and contextual practice without a guessed theme.
    var technique: String? {
        let army = line.board.pieces.filter { !" Kk".contains($0) }
        let us = army.filter { $0.isUppercase == (side == .white) }.map { $0.uppercased() }.sorted().joined()
        let them = army.filter { $0.isUppercase != (side == .white) }.map { $0.uppercased() }.sorted().joined()
        let material = us + "/" + them
        guard ["P/", "/P", "R/", "Q/", "R/R", "P/R", "R/P", "PR/R", "R/PR"].contains(material) else { return nil }
        return goal.rawValue + material
    }

    func earlierSource(at ply: Int) -> LabSource {
        switch source {
        case .personal(let game, let original): .personal(game, min(ply, original))
        case .reference(let digest, let row, let original): .reference(digest, row, min(ply, original))
        case .study: source
        }
    }
}

extension Position {
    // Reflections and a change of colors do not make a new test. Include turn
    // relative to the army and normalize pawn direction when changing colors.
    var labFamily: String {
        var layouts = [String]()
        for flip in [0, 7, 56, 63] {
            let swap = flip >= 56
            var layout = (turn == .white) == swap ? "b" : "w"
            for index in pieces.indices where pieces[index ^ flip] != " " {
                let piece = pieces[index ^ flip]
                layout += String(index) + (piece.isUppercase == swap ? piece.lowercased() : piece.uppercased())
            }
            layouts.append(layout)
        }
        return layouts.min() ?? ""
    }
}

extension EndgameTables {
    // Original positions held outside ordinary starter selection. Verify on the
    // installed set at selection time, including side and goal.
    static let reserve = [
        ("Passer on the fifth", "8/7k/8/2P5/2K5/8/8/8 w - - 0 1"),
        ("Advance with the king", "8/8/5k2/8/5p2/8/K7/8 b - - 0 1"),
        ("King in front", "8/3k4/8/3K4/3P4/8/8/8 w - - 0 1"),
        ("Defend the file", "8/8/2k5/8/2K5/2P5/8/8 b - - 0 1"),
        ("Rook pawn blockade", "7k/8/6KP/8/8/8/8/8 b - - 0 1"),
        ("Drive the king back", "8/8/7k/8/3K4/8/R7/8 w - - 0 1"),
        ("The shorter side", "8/8/8/2k5/8/5K2/7r/8 b - - 0 1"),
        ("Queen and king", "8/7k/8/8/2K5/8/1Q6/8 w - - 0 1")
    ]

    func unseenStudies() throws -> [LabExercise] {
        guard verified() else { return [] }
        var results = [LabExercise]()
        for (name, fen) in Self.reserve {
            try Task.checkCancellation()
            let line = try LabLine(start: Position(fen: fen))
            if let seed = try? exercise(line, source: .study(name)) { results.append(seed) }
        }
        return results
    }
}

extension Library {
    func unfamiliar(for root: LabExercise, from candidates: [LabExercise]) -> LabExercise? {
        guard let technique = root.technique else { return nil }
        var options = candidates.filter { $0.technique == technique && $0.source != root.source }
        guard !options.isEmpty else { return nil }
        var excluded = Set(lab.views?.map(\.family) ?? [])
        excluded.formUnion(ChangedPosition.families)
        func mark(_ board: Position) { excluded.insert(board.labFamily) }
        mark(root.line.board)
        for run in lab.history {
            for board in run.line.boards.dropFirst(run.start) { mark(board) }
        }
        for entry in lab.catalog?.entries ?? [] where !entry.heldBack { mark(entry.seed.line.board) }
        for item in games {
            for board in item.game.positions where board.smallEnding { mark(board) }
        }
        options.removeAll { excluded.contains($0.line.board.labFamily) }
        return options.first
    }
}
