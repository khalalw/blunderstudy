import SwiftUI
import TrainerCore

/// One owner for the main window. Navigation doesn't stop preparation, and
/// replacing a job always drains its worker before the next writer starts.
@MainActor @Observable
final class PuzzleRefill {
    struct Configuration: Equatable {
        let reserves: PuzzleReserves
        let range: ClosedRange<Int>
        let epoch: UUID?
        let pause: String?
    }

    private struct Request {
        let id = UUID()
        let skill: ExampleSkill?
        let source: ExampleSource
        let multi: Bool
        var remaining = 15
    }

    private let store: ReferencePuzzleStore
    private let importer: PuzzleImport
    private var configuration: Configuration?
    private var library: Library?
    private var engine: LocalEngine?
    private var manual = 0
    private var demand: Request?
    private var supply = CandidateSupply()
    @ObservationIgnored private var serving: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var recovered = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var planner = ReservePlanner()
    @ObservationIgnored private var allowance = 60
    @ObservationIgnored private var resume: ContinuousClock.Instant?
    private(set) var running = false
    private(set) var revision = 0
    private(set) var status = "Waiting for local analysis."
    var requested: Bool { demand != nil }

    init(store: ReferencePuzzleStore = .shared, importer: PuzzleImport = .shared) {
        self.store = store
        self.importer = importer
    }

    func configure(_ config: Configuration, library: Library, engine: LocalEngine) {
        self.library = library
        self.engine = engine
        guard configuration != config else { return }
        let filtersChanged = configuration?.range != config.range || configuration?.reserves != config.reserves
        if filtersChanged || (configuration?.epoch == nil) != (config.epoch == nil) {
            planner = ReservePlanner()
            supply = CandidateSupply()
        }
        let adjusting = filtersChanged && configuration != nil
        configuration = config
        cancel()
        start(debounce: adjusting)
    }

    func stop() {
        configuration = nil
        cancel()
    }

    func pauseForManualWork() async {
        manual += 1
        cancel()
        await task?.value
    }

    func resumeAfterManualWork() {
        manual -= 1
        inventoryChanged()
    }

    func inventoryChanged() {
        planner = ReservePlanner()
        supply = CandidateSupply()
        revision += 1
        restart()
    }

    func consumed() {
        dirty = true
        if !running { start() }
    }

    func canRequest(_ skill: ExampleSkill?, source: ExampleSource, combinationsOnly: Bool) -> Bool {
        guard let config = configuration, config.pause == nil, library?.gameAnalysisActive == false,
              config.reserves.enabled, manual == 0 else { return false }
        return (skill.map { [$0] } ?? ExampleSkill.allCases).contains {
            config.reserves.target(for: $0) > 0 && supply.next($0, source: source, multi: combinationsOnly) != nil
        }
    }

    func request(_ skill: ExampleSkill?, source: ExampleSource, combinationsOnly: Bool) {
        guard !requested, canRequest(skill, source: source, combinationsOnly: combinationsOnly) else { return }
        demand = Request(skill: skill, source: source, multi: combinationsOnly)
        // Wake a cooling worker immediately. Otherwise let its current verification finish.
        if !running || resume != nil { start() }
    }

    func cancelRequest() {
        guard let request = demand else { return }
        demand = nil
        // Cancel only work owned by this wait, never an unrelated automatic check.
        if serving == request.id { restart() }
    }

    private func cancel() {
        task?.cancel()
        running = false
        demand = nil
    }

    private func restart() {
        cancel()
        start()
    }

    private func start(debounce: Bool = false) {
        guard manual == 0, let config = configuration, let library, let engine else { return }
        guard config.reserves.enabled, ExampleSkill.allCases.contains(where: { config.reserves.target(for: $0) > 0 }) else {
            status = "Automatic preparation is off in Settings → Training."
            return
        }
        if let pause = config.pause { status = pause; return }
        if library.gameAnalysisActive { status = "Waiting for game analysis."; return }
        let previous = task
        previous?.cancel()
        running = true
        status = "Checking puzzle supply…"
        task = Task(priority: .utility) {
            await previous?.value
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.running = false
                    self.demand = nil
                    self.task = nil
                }
            }
            do {
                // Coalesce slider changes before allocating a worker.
                if debounce { try await Task.sleep(for: .milliseconds(350)) }
                try await self.fill(config, library: library, engine: engine)
            } catch {
                if !Task.isCancelled {
                    self.status = library.gameAnalysisActive ? "Waiting for game analysis." :
                        "Automatic preparation stopped. Try a manual check."
                }
            }
        }
    }

    private func fill(_ config: Configuration, library: Library, engine: LocalEngine) async throws {
        let inventory = try await importer.inventory()
        let unclassified = try await store.hasUnclassified()
        try Task.checkCancellation()
        supply.csv = inventory.imported > 0
        supply.collections = unclassified && config.epoch != nil
        guard supply.csv || supply.collections else {
            status = unclassified ? "Connect Stockfish to prepare collection puzzles." :
                "Import a puzzle CSV or scan games to prepare more."
            return
        }
        if supply.csv && !recovered {
            try await store.recoverSolutions(from: importer)
            try Task.checkCancellation()
            recovered = true
        }
        let games = library.games, analyses = library.analyses, practice = library.practice
        async let priority = Self.recentLosses(games, analyses, practice)
        let history = try await store.exposure(games: games, practice: practice)
        let losses = await priority
        try Task.checkCancellation()
        dirty = false
        var counts = try await store.reserveCounts(excluding: history, range: config.range)
        while !Task.isCancelled {
            if dirty {
                dirty = false
                counts = try await store.reserveCounts(excluding: history, range: config.range)
                try Task.checkCancellation()
            }
            // Explicit Start/Next has a separate, short budget. No exposure is
            // recorded here. Only the picker can reserve a puzzle.
            if let request = demand {
                let eligible = ExampleSkill.allCases.filter {
                    config.reserves.target(for: $0) > 0 && supply.next($0, source: request.source, multi: request.multi) != nil
                        && (request.skill == nil || request.skill == $0)
                }.sorted { losses[$0, default: -1] > losses[$1, default: -1] }
                guard request.remaining > 0, !eligible.isEmpty else {
                    demand = nil
                    continue
                }
                let skill = eligible[(15 - request.remaining) % eligible.count]
                status = "Preparing your next puzzle…"
                serving = request.id
                defer { serving = nil }
                let checked = try await check(skill, request.source, request.multi, config.range, engine)
                guard demand?.id == request.id else { continue }
                if checked { demand?.remaining -= 1 }
                continue
            }
            if let resume {
                status = "Taking a break between batches. Start puzzles anytime."
                try await ContinuousClock().sleep(until: resume)
                try Task.checkCancellation()
                self.resume = nil
                allowance = 60
                continue
            }
            guard let choice = planner.next(reserves: config.reserves, ready: counts.ready,
                                            combinations: counts.combinations, losses: losses) else {
                status = ExampleSkill.allCases.contains { counts.ready[$0, default: 0] < config.reserves.target(for: $0) }
                    ? "No more matching candidates. Import a CSV or scan more games."
                    : "Puzzle targets reached."
                return
            }
            status = "Preparing puzzles in the background…"
            let checked = try await check(choice.skill, .all, choice.multi, config.range, engine)
            if checked {
                allowance -= 1
                if allowance == 0 { resume = .now.advanced(by: .seconds(600)) }
            } else {
                planner.exhausted(choice.skill, multi: choice.multi)
            }
        }
    }

    private func check(_ skill: ExampleSkill, _ source: ExampleSource, _ multi: Bool,
                       _ range: ClosedRange<Int>, _ engine: LocalEngine) async throws -> Bool {
        while let next = supply.next(skill, source: source, multi: multi) {
            // A new queue can arrive between candidates, before SwiftUI updates the host.
            guard !Task.isCancelled, library?.gameAnalysisActive == false else { throw CancellationError() }
            let result = try await store.prepareExamples(skill: skill, source: next, range: range,
                engine: engine, importer: importer, limit: 1, combinationsOnly: multi)
            try Task.checkCancellation()
            supply.record(skill, from: next, multi: multi, combined: source == .all, checked: result.checked > 0)
            if !result.verified.isEmpty {
                dirty = true
                revision += 1
            }
            if result.checked > 0 { return true }
        }
        return false
    }

    nonisolated private static func recentLosses(_ games: [LibraryGame], _ analyses: [String: GameAnalysis],
                                                 _ practice: Practice) async -> [ExampleSkill: Double] {
        ExampleFocus(games: games, analyses: analyses, practice: practice).losses
    }
}

struct PuzzleRefillHost: ViewModifier {
    let library: Library
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @AppStorage("examples.reserves") private var data = Data()
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @State private var refill = PuzzleRefill()

    private var pause: String? {
        if !library.ready || library.busy != nil { return "Waiting for your library." }
        if library.temporary { return "Automatic preparation needs a saved library." }
        if let hold { return hold.rawValue }
        if library.gameAnalysisActive || library.practice.active != nil || library.labBlocksBackgroundWork {
            return "Personal games and training take priority."
        }
        return nil
    }

    func body(content: Content) -> some View {
        let config = PuzzleRefill.Configuration(reserves: PuzzleReserves(data: data),
            range: min(low, high)...max(low, high), epoch: engine.backgroundSession, pause: pause)
        content
            .environment(refill)
            .onChange(of: config, initial: true) {
                refill.configure(config, library: library, engine: engine)
            }
            .onDisappear { refill.stop() }
    }
}
