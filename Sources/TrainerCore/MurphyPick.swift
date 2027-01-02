/// Internal planning data. Neither the displayed slot nor the library backup
/// contains a prediction or identifies which draw was used.
struct MurphyForecast: Codable, Equatable, Sendable {
    let key: String
    let probability: Double
}

struct MurphyPick: Codable, Equatable, Sendable {
    enum Arm: String, Codable, Sendable { case murphy, random }
    let forecast: MurphyForecast
    let arm: Arm
}

extension MurphyPick {
    /// The ordinary winner is also the control. Missing scores and lone
    /// candidates keep their place without entering either comparison arm.
    static func choose<T>(_ first: T, among peers: some Sequence<T>, seed: UInt64,
                          forecast: (T) -> MurphyForecast?) -> (T, Self)? {
        guard let original = forecast(first) else { return nil }
        var best = original, winner = first, contested = false
        for peer in peers {
            guard let score = forecast(peer), score.key != original.key else { continue }
            contested = true
            if score.probability > best.probability { best = score; winner = peer }
        }
        guard contested else { return nil }
        // Independent of the ordering draws, including across a pause.
        var random = TransferInterval.Generator(state: seed)
        if Int.random(in: 0..<3, using: &random) == 0 {
            return (first, Self(forecast: original, arm: .random))
        }
        return (winner, Self(forecast: best, arm: .murphy))
    }
}

extension Practice {
    // Do not promote a board the player has already seen over a first try.
    func previouslyShown(in games: [String: LibraryGame]) -> Set<String> {
        var boards = Set(attempts.compactMap { $0.exercise.practiceKey(in: games) })
        for row in measurements?.records ?? [] where row.has(.displayed) {
            boards.insert(row.board)
            boards.insert(row.family)
        }
        boards.formUnion((measurements?.reveals ?? []).map(\.board))
        boards.formUnion((measurements?.studyViews ?? []).map(\.board))
        boards.formUnion((mixedViews ?? []).compactMap { $0.exercise.practiceKey(in: games) })
        return boards
    }

    /// Timed and unlimited From my games sets reserve several boards at
    /// once. Only substitute inside the game that already owns each place.
    func personalDraw(games: [LibraryGame], analyses: [String: GameAnalysis], minutes: Int,
                      scores: [Exercise: MurphyForecast]) async -> (PracticeSet?, [Exercise: MurphyPick]) {
        var alternatives = [Exercise: [Exercise]]()
        let collect: ((Exercise, [Exercise]) -> Void)? = scores.isEmpty ? nil : { alternatives[$0] = $1 }
        var set: PracticeSet?
        if minutes == 0 {
            set = await reviewBatch(.personal, games: games, analyses: analyses, onPeers: collect)
        } else {
            let exact = await EndgameTables.shared.confirmedChoices(items: games, analyses: analyses)
            var rng = SystemRandomNumberGenerator()
            let items = queue(personal: true, library: games, minutes: minutes, now: .now, analyses: analyses,
                              confirmedEndings: exact, onPeers: collect, using: &rng)
            set = PracticeSet(items: items, minutes: minutes)
        }
        guard var draw = set, !draw.unscored, !alternatives.isEmpty, !Task.isCancelled else { return (set, [:]) }
        let index = games.indexed
        let shown = previouslyShown(in: index)
        var occupied = Set(draw.items.compactMap { $0.practiceKey(in: index) })
        var picks = [Exercise: MurphyPick]()
        for item in draw.items {
            guard let peers = alternatives[item], scores[item] != nil else { continue }
            let choice = MurphyPick.choose(item, among: peers, seed: .random(in: .min ... .max)) { exercise in
                guard let board = exercise.practiceKey(in: index), !shown.contains(board),
                      exercise == item || !occupied.contains(board) else { return nil }
                return scores[exercise]
            }
            if let (winner, pick) = choice, let board = winner.practiceKey(in: index) {
                draw.replaceDecision(item, with: winner)
                occupied.insert(board)
                picks[winner] = pick
            }
        }
        return (draw, picks)
    }
}
