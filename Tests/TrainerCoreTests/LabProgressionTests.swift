import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct LabProgressionTests {
    let day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_760_000_000)
    let root = "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"

    func missedPosition() throws -> LabExercise {
        var line = try LabLine(start: Position(fen: root))
        line.append(try #require(line.board.parse("Ra7")))
        line.append(try #require(line.board.parse("Ke8")))
        return LabExercise(source: .study("Rook"), line: line, goal: .win, evidence: EndgameTables.catalog)
    }

    @Test func onlyEligibleDueResponsesChangeTheOriginalCard() throws {
        let seed = try missedPosition()
        let lib = Library()
        lib.useTemporaryLibrary()
        let hint = try #require(seed.line.board.parse("Ra8"))
        #expect(lib.startLab(seed, now: start))
        #expect(lib.revealLabHint(hint, token: try #require(lib.lab.current).token, now: start))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: start))
        let due = start.addingTimeInterval(day)
        #expect(lib.lab.cards[seed.key]?.card.due == due)
        #expect(!lib.startLab(seed, selection: .due, now: due.addingTimeInterval(-1)))
        #expect(lib.startLab(seed, selection: .chosen, now: start))
        #expect(lib.revealLabHint(hint, token: try #require(lib.lab.current).token, now: due))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: due))
        #expect(lib.lab.cards[seed.key]?.card.reps == 1)
        #expect(lib.startLab(seed, selection: .due, now: due))
        #expect(lib.playLab(hint, token: try #require(lib.lab.current).token, now: due))
        let uncertain = LabDecision(ply: 2, submitted: due, before: nil, after: .win,
                                    best: nil, reply: nil, evidence: "simulation")
        #expect(lib.applyLab(.checked(uncertain), token: try #require(lib.lab.current).token, now: due))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: due))
        #expect(lib.lab.history.last?.recall == nil)
        #expect(lib.lab.cards[seed.key]?.card.due == due)
        #expect(lib.startLab(seed, selection: .due, now: due))
        #expect(lib.revealLabHint(hint, token: try #require(lib.lab.current).token, now: due))
        #expect(lib.lab.current?.recall == false)
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: due))
        #expect(lib.lab.cards[seed.key]?.card.reps == 2)
        #expect(lib.lab.cards[seed.key]?.card.due == due.addingTimeInterval(day))
    }

    @Test func interruptedAnswerStaysInHistoryWithoutAGrade() throws {
        let lib = Library()
        lib.useTemporaryLibrary()
        let seed = try missedPosition()
        #expect(lib.startLab(seed, settings: LabSettings(mode: .coach), now: start))
        let run = try #require(lib.lab.current)
        let move = try #require(run.line.board.parse("Re7+"))
        #expect(lib.playLab(move, token: run.token, now: start))
        let waiting = try #require(lib.lab.current)
        #expect(lib.leaveLab(waiting.token, end: true, seconds: 6, now: start))
        let archived = try #require(lib.lab.history.first)
        #expect(archived.valid && archived.uncertain && archived.incomplete && !archived.estimated)
        #expect(archived.seconds == 6 && archived.line.moves.last == move && archived.firstMiss == nil)
        #expect(lib.lab.cards.isEmpty && lib.lab.baselines == nil)
    }

    @Test func reflectionAndAbandonmentPreventFreshCredit() throws {
        let seed = try missedPosition()
        let lib = Library()
        lib.useTemporaryLibrary()
        let mirror = LabExercise(source: .study("Mirror"), line: try LabLine(start:
            Position(fen: "3k4/7R/8/4K3/8/8/8/8 w - - 0 2")), goal: .win, evidence: EndgameTables.catalog)
        #expect(mirror.line.key != seed.line.key && mirror.line.board.labFamily == seed.line.board.labFamily)
        #expect(lib.unfamiliar(for: seed, from: [mirror]) == nil)
        let other = LabExercise(source: .study("Other"), line: try LabLine(start: Position(fen: root)),
                                goal: .win, evidence: EndgameTables.catalog)
        #expect(lib.unfamiliar(for: seed, from: [other]) != nil)
        #expect(lib.startLab(other))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true))
        #expect(lib.unfamiliar(for: seed, from: [other]) == nil)
        #expect(lib.lab.history.last?.incomplete == true)
        let clean = Library()
        clean.useTemporaryLibrary()
        clean.sawLabBoard(other.line.board, source: other.source, screen: .history, ply: 0)
        #expect(clean.unfamiliar(for: seed, from: [other]) == nil)
        #expect(clean.lab.baselines == nil && clean.lab.cards.isEmpty)
    }

    @Test func alternativeDefenseRequiresSameOutcome() throws {
        let legal = try missedPosition().line.board.legalMoves
        let choices = LabChoices(before: .draw, results: [legal[0]:.draw, legal[1]:.draw, legal[2]:.loss],
                                 principal: legal[0])
        #expect(choices.defense(avoiding: [legal[0].uci]) == legal[1])
        let only = LabChoices(before: .draw, results: [legal[0]:.draw, legal[1]:.loss], principal: legal[0])
        #expect(only.defense(avoiding: [legal[0].uci]) == legal[0])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func verifiedSlipEndsOnPlayedMoveBeforeOpponentCanRecover() async throws {
        let lib = Library()
        lib.useTemporaryLibrary()
        let seed = try missedPosition()
        let tables = EndgameTables.shared
        #expect(lib.startLab(seed, settings: LabSettings(difficulty: .maximum)))
        let first = try #require(lib.lab.current)
        #expect(lib.playLab(try #require(first.line.board.parse("Re7+")), token: first.token))
        let pending = try #require(lib.lab.current)
        let slip = try await tables.advance(pending)
        #expect(lib.applyLab(slip, token: pending.token))
        let after = try #require(lib.lab.current)
        #expect(after.stop == nil && after.firstMiss?.after == .draw)
        let reply = try #require(after.line.board.parse("Kf8"))
        #expect(!lib.applyLab(.reply(reply), token: after.token))
        #expect(after.stoppedOnMiss && after.countedResult && !after.incomplete)
        #expect(after.result == nil && after.reviewPly == first.start + 1)
        #expect(after.retryPly == first.start && lib.lab.cards.count == 1)
        #expect(lib.leaveLab(after.token, end: true))
        #expect(lib.lab.priorReplies(to: seed)[after.line.key] == nil)
        var varied = LabRun(seed: seed, selection: .defense, now: start)
        varied.previousReplies = [after.line.key: [reply.uci]]
        varied.push(try #require(seed.line.board.parse("Re7+")), now: start)
        let work = try await tables.advance(varied)
        guard case .reply(let alternative) = work else { Issue.record("Missing defense"); return }
        #expect(alternative.uci == "e8e7")
        varied.push(alternative, now: start)
        #expect(varied.varied && varied.result == .draw)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func progressivePracticeAcrossSessionsWithRealTables() async throws {
        let seed = try missedPosition()
        let tables = EndgameTables.shared
        let lib = Library()
        lib.useTemporaryLibrary()
        let engine = LocalEngine()
        let drop = try #require(seed.line.board.parse("Re7+"))
        #expect(lib.startLab(seed, settings: LabSettings(mode: .coach), now: start))
        #expect(lib.playLab(drop, token: try #require(lib.lab.current).token, now: start))
        let submitted = try #require(lib.lab.current)
        let grade = try await tables.advance(submitted)
        #expect(lib.applyLab(grade, token: submitted.token, now: start))
        let stopped = try #require(lib.lab.current)
        #expect(stopped.stoppedOnMiss && stopped.firstMiss?.after == .draw)
        lib.labFeedback(stopped.token, now: start)
        #expect(lib.retryLab(try #require(lib.lab.current).token, now: start))
        #expect(lib.revealLabHint(try #require(seed.line.board.parse("Ra8")), token: try #require(lib.lab.current).token, now: start))
        #expect(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: start))
        #expect(lib.lab.cards[seed.key]?.card.reps == 1)
        var nextDate = start.addingTimeInterval(day)

        func finish(_ suggestion: LabSuggestion, date: Date) async throws -> LabRun {
            try #require(lib.startLab(suggestion.exercise, selection: suggestion.selection, relatedTo: suggestion.relatedTo,
                                      settings: LabSettings(difficulty: .maximum), now: date))
            for _ in 0..<160 {
                let run = try #require(lib.lab.current)
                if run.finished != nil { break }
                if run.canMove {
                    let move = try await tables.hint(run)
                    try #require(lib.playLab(move, token: run.token, now: date))
                } else {
                    let work = try await tables.advance(run)
                    try #require(lib.applyLab(work, token: run.token, now: date))
                }
            }
            let complete = try #require(lib.lab.current)
            try #require(complete.result == .win && complete.firstMiss == nil)
            lib.labFeedback(complete.token, now: date)
            try #require(lib.leaveLab(try #require(lib.lab.current).token, end: true, now: date))
            return complete
        }

        for stage in [LabSelection.due, .leadIn, .defense, .unfamiliar] {
            var next = try #require(try await lib.suggestLab(using: engine, linked: [], at: nextDate))
            // The original card can become due again before the next related invitation.
            if stage != .due && next.selection == .due {
                let _ = try await finish(next, date: nextDate)
                nextDate = nextDate.addingTimeInterval(day)
                next = try #require(try await lib.suggestLab(using: engine, linked: [], at: nextDate))
            }
            try #require(next.selection == stage)
            if stage == .leadIn { #expect(next.exercise.line.moves.isEmpty) }
            if stage == .unfamiliar {
                #expect(next.exercise.technique == seed.technique && next.exercise.line.key != seed.line.key)
            }
            let old = try #require(lib.lab.cards[seed.key])
            let run = try await finish(next, date: nextDate)
            let new = try #require(lib.lab.cards[seed.key])
            if stage == .due {
                #expect(run.recall == true && new.card.reps == 2)
            } else {
                #expect(new.card.reps == old.card.reps && new.card.due == old.card.due)
                #expect(run.recall == nil)
            }
            nextDate = nextDate.addingTimeInterval(day)
        }
        #expect(lib.lab.cards[seed.key]?.path?.stage == nil)
        #expect(lib.lab.baselines == nil)
        #expect(lib.lab.history.filter { $0.selection == .retry && $0.countedResult }.isEmpty)
    }
}

#if os(macOS)
extension LabProgressionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_LIBRARY_COPY"] != nil &&
                   ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func localLabSmokeTestOnDisposableCopy() async throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(env["VERIFY_LIBRARY_COPY"]))
        let scratch = directory.appendingPathComponent("lab-check.sqlite")
        try FileManager.default.copyItem(at: directory.appendingPathComponent("snapshot.sqlite"), to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let lib = Library()
        await lib.open(file: scratch)
        try #require(lib.ready)
        let previous = lib.practice.attempts.count
        let count = lib.games.count
        let exact = try await EndgameTables.shared.starters(games: lib.games, practice: lib.practice, analyses: lib.analyses)
        let own = exact.filter { $0.source.gameID != nil }
        let eligible = own.allSatisfy { lib.validForLab($0) }
        #expect(eligible)
        let larger = try await LabCandidate.personal(in: lib.games, analyses: lib.analyses, practice: lib.practice, at: .now)
        print("Sampled personal endings", own.count, "exact and", larger.count, "larger candidates")
        if let enginePath = env["STOCKFISH_PATH"], let candidate = larger.first {
            let engine = LocalEngine()
            try await engine.connect(URL(fileURLWithPath: enginePath))
            defer { engine.disconnect() }
            let check = try await engine.estimateLab(candidate.line, actual: nil)
            print("Personal estimate resolved", check.before != nil)
        }
        if env["VERIFY_COLLECTIONS"] == "1" {
            var linked = Set<String>()
            let root = URL(fileURLWithPath: try #require(env["REFERENCE_DIRECTORY"]), isDirectory: true)
            let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            let collections = directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: collections, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: collections) }
            for url in urls where url.pathExtension.lowercased() == "pgn" {
                let source = try await ReferenceSource.importPGN(url, directory: collections)
                if linked.insert(source.id).inserted { try await lib.scanLab(source) }
            }
            try #require(!linked.isEmpty)
            let groups = lib.lab.positions(linked: linked)
            print("Verified local queue", groups.count, "positions across", linked.count, "linked collections")
        }
        if let seed = own.first, lib.lab.current == nil {
            // A snapshot may include a paused Today turn. Verify the interlock
            // before leaving Today on the disposable test copy only.
            if let session = lib.practice.daily {
                let blocked = !lib.startLab(seed) && lib.practice.daily?.id == session.id
                try #require(blocked)
                if !session.finished {
                    let closed = lib.advanceToday(session, seconds: 0, completed: false, finish: true)
                    try #require(closed)
                }
                let ended = lib.endToday(try #require(lib.practice.daily))
                try #require(ended)
            }
            let started = lib.startLab(seed)
            try #require(started)
            let run = try #require(lib.lab.current)
            let move = try await EndgameTables.shared.hint(run)
            let played = lib.playLab(move, token: run.token)
            try #require(played)
            if let prompt = lib.practice.labConfidencePrompt {
                try #require(lib.respondToConfidence(prompt.id, probability: nil))
            }
            let pending = try #require(lib.lab.current)
            let work = try await EndgameTables.shared.advance(pending)
            let applied = lib.applyLab(work, token: pending.token)
            try #require(applied)
            let accepted = lib.lab.current?.decisions.first?.kept(seed.goal) == true
            #expect(accepted)
        }
        let reopened = Library()
        await reopened.open(file: scratch)
        let preserved = reopened.ready && reopened.games.count == count && reopened.practice.attempts.count == previous &&
            reopened.lab.current?.id == lib.lab.current?.id && reopened.lab.current?.ply == lib.lab.current?.ply
        #expect(preserved)
    }
}
#endif
