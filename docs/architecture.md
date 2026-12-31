# How Blunderstudy works

A game, an exercise and a position answer different questions. A game records what happened. An exercise asks a particular player to make a decision with a particular history. Several exercises can reach the same board. That overlap matters for hiding familiar positions, but it must never merge their sources, grades or review dates.

## From game to practice

1. [SwiftUI and AppKit](../App) own the window, input and playback. [TrainerCore](../Sources/TrainerCore) owns legal histories, import, analysis jobs, evidence, practice and SQLite. The [Rust core](../ChessCore) links statically through the C boundary. It supplies legal moves, notation, replay, position comparisons and tablebase probes. Engines run separately.
2. Import only completed, supported games. Keep original PGN bytes, provider IDs, player side, start, move sequence and source links. [PGN](../Sources/TrainerCore/PGN.swift) validates a main line before use. Allow 16 MiB per file and 2,048 half-moves per game. Stop before starting another record after 5,000 records including errors or at least 150,000 accepted half-moves. Reference archives use a streaming reader. Variations in the source are never extra personal games.
3. Sync serializes requests by site, shares rate limits across accounts and checks for cancellation and stale generations after waits. Commit a page’s records, queue changes and cursor together. Match a file copy and provider record only with compatible identity and replay. A second account cannot flip an existing game’s player. Disconnecting retains imports. Removing synced data must respect independent file copies.
4. Replay from the real start with the legal prefix. A placement alone cannot tell us turn, rights, move counters or repetition. Transposition matching can ignore counters, while a draw claim, proof or search may depend on them. Keep player perspective fixed through practice and review. Turns can change without rotating the board.
5. Background analysis produces evidence for individual decisions. Preserve partial progress. A covering screen, cancellation, replacement game, changed engine or late callback must never commit a stale result. The library publishes a mutation only after a successful transaction.

Synced games qualify for automatic practice in rated rapid or blitz. File-only games have broader eligibility. Keep manual reviews. [Automatic selection](../Sources/TrainerCore/StudySelection.swift) screens out positions already lost with best play for the solver. With a material deficit of three points or more, require evidence of a credible save or a verified task. Exclusion preserves the source and review date. Local Sparring can supply practice, but stays separate from human results and opponent timing data. Reference games, notebook studies and repertoire lines have their own histories.

[Study recall](../Sources/TrainerCore/StudyContinuation.swift) can link up to five eligible decisions in one line. A shared position accepts replies from compatible chapters. Continue only along an enrolled move order, favoring missed or less practiced decisions. Save each grade, elapsed time and the next prompt together. A paused line resumes from its saved path. Earlier decisions retain their own grades if the player misses or skips the next one.

Before the first grade, a study card’s date controls when the player can start learning it. Today counts a shared position once per pool. If any eligible link has a grade, the earliest returning review sets its priority. Otherwise it counts as new. Future links can supply accepted moves while keeping their dates. Focused sessions save the selected group for both continuations and later draws. Older sessions without a group keep both kinds of positions available.

## Grading

### Search and comparison

[EngineAnalysis](../Sources/TrainerCore/EngineAnalysis.swift) speaks UCI over bounded process pipes. Check identity, options, readiness and search completion. Reject malformed or bounded scores, invalid win/draw/loss triples, unavailable moves and illegal continuations. Stop and drain interrupted searches or discard the process. Never interpret a timeout as a miss.

[Profiles](../Sources/TrainerCore/AnalysisProfile.swift) set base budgets of 40,000, 200,000, 800,000 or 2,000,000 nodes for Quick through Max. Hash choices span 16–512 MiB. Interactive exploration supports 1–5 lines and up to 16 threads, leaving one active processor free where possible. Automatic analysis parallelizes independent work with one thread per search. Each idle background worker releases its process after a minute. Practice and Compare keep their own engines warm to avoid a startup delay. Sleep, Low Power Mode, heat and user pauses can limit work on either power source.

Imports and explicit game requests cover both players. **Analyze all missing moves** considers the whole library. It can add opponent checks to a running player-only job without retiring its reservations. It skips paused jobs and reserved reports. Bulk requests on the Dashboard and in the material report only queue idle games with unchecked player moves. Older queues resume with their original scope.

Rank a batch by game date, falling back to import time and breaking ties by game ID. Finish the requested work on the ten newest games, then check player moves across the remaining games, then the remaining opponent replies. Count completed members of the same batch when finding the cutoff so the eleventh game stays in the second group after a restart. Apply the order before allocating local and private slots. A move in flight stays pending until saved. If replacing an outdated check would invalidate an issued turn or an ungraded answer, defer that move. Count the game toward the cutoff but advance past a phase whose only gaps are protected. Reconsider those gaps when practice changes.

Reserve both pools for game checks while the newest ten need work or a report or manual check is running. During the remaining player and opponent phases, allow one Mac slot to verify personal puzzles from games with both sides fully checked. Leave that slot available for game work when there is no eligible puzzle. During these phases, wait at least three seconds between puzzle selections and reconsider an empty search only after a finished game, changed review, puzzle check or practice update. Opening the puzzle card reads the scheduler’s status without repeating selection.

Paired and mixed preparation, solution warmup and collection scans wait until game analysis finishes or pauses. Saved practice and submitted answers remain available. An open collection scan retains its original budget and ordered checkpoints during an interruption and resumes unfinished checks when the engines are available. Cancel when the user pauses it, leaves the scan or changes the source, engine session or worker permission.

For games queued for both sides, a draft searches each needed board at 20,000 nodes, including the start and the last position. Legal terminal outcomes take precedence over a search. The graph uses the player's perspective throughout. Prioritize large swings and their neighbors, then check every remaining move independently. A missing draft point leaves the comparison pending. Draft estimates live in memory and never supply grades, explanations or exercises.

Automatic game analysis and reports share up to 4,096 validated search lines per engine pool. Match the full starting FEN, move history, engine settings, node limit and allowed moves. Concurrent callers share the first successful search. Replacing the engine or resetting the pool drops reuse. Keep the local and private caches separate. Explicit move checks, witness rechecks, independent miss confirmation and practice bypass this cache. Save the original game, attribution and assessment separately for every move.

Allocate drafts and checks for either side to the local pool or an authorized private pool. Keep the same player material detector and the same opponent report comparison on both routes. The Mac independently confirms proposed misses before saving. Keep those replies out of personal statistics, practice and scheduling. Checkpoint each verified move and resume any missing work after a pause or restart. Reports and individual checks reserve their game against background work. After a route change, discard outstanding results and continue from committed checks if the request is still current.

Full Stockfish establishes the saved line during puzzle generation. Matching a saved move never waits for a search. For new alternatives in personal game puzzles, including retries and deferred checks, use the bundled Stockfish 19 SmallNet with the [Lichess network and feature patch](../Scripts/release-inputs.txt). Check only the two specified moves with this network so their scores are comparable. Accept sound alternatives without changing the saved solution.

Verify the app signature, engine identity and network before use. Disconnecting the primary engine also disconnects SmallNet. Keep exact tables and saved answers first. If the helper fails, retry the comparison entirely with the connected primary engine. Each engine keeps its own foreground workers so a puzzle check leaves the full engine running. Keep their cached evidence separate and save the checker name with the result. Game analysis, puzzle generation and Compare continue to use the primary engine.

When game analysis is idle and the player considers a personal puzzle, an idle local worker can check the saved solution for the current turn. Cancel preparation when the prompt goes away or the player submits a move. Reuse both validated searches only for the same engine, full history, solution and budget pair. Keep up to 32 pairs in memory and bypass reuse on refresh. Each new alternative still gets both checks. With two workers available, check the moves in parallel if the solution is missing, or run the two budgets for the submitted move in parallel if the solution is ready. Each search uses one thread and starts with cleared state. If the 200,000 and 600,000 node checks disagree, keep the validated 600,000 node lines for both moves from this attempt and compare them with fresh 1,200,000 node lines. Keep the saved move’s own line even if the submitted move scored higher. A fallback starts a separate comparison using only the primary engine’s evidence.

For an ordinary comparison at budget B, discover candidates at B/10 and B. Freeze opportunities before inspecting the played answer. Search candidate roots and the actual move separately with matched budgets B and 3B, clearing search state. A deeper comparison uses discovery at B and 3B, then checks at 3B and 6B. Recheck proposed misses from non-Standard automatic profiles with Standard. Preserve the profile, engine and evidence behind the result. The best move here means best among moves checked.

Historical screening uses Stockfish expected score for the mover, `2W + D` with W + D + L = 1,000. Twenty units equal one percentage point of expected score.

- Require the same verdict at both budgets. Each of the best and played scores must agree on mate direction or absence and differ by at most 300 units across budgets.
- A played forced win by mate earns credit. Allowing mate when the alternative avoids it is a miss. Mate against the player on both lines is inconclusive.
- Preserve historical grades, including the original miss threshold of more than 200 units. Today, weaknesses and new practice answers compare the best and played moves at the same root using [Lichess Win%](https://lichess.org/page/accuracy), `100 / (1 + exp(-0.00368208 × cp))` with centipawns clamped to ±1,000. This is a population estimate.
- Credit a move retaining at least 75% in **both** searches. Otherwise require a drop of **more than 10 percentage points in both** for a miss. Split verdicts stay ungraded. Reuse saved scores without rescanning games. Keep legacy verdicts where scores are missing, the consensus-loss safeguard for review answers and exact table results.
- Keep [first-move soundness](../Sources/TrainerCore/Soundness.swift) separate from exercise completion and scheduling. Exclude forced, already lost and uncertain decisions from this measure. Never promote a visual badge into a stored grade.

### What an explanation can say

Finished games, revealed puzzles and **Compare a move** share [move explanations](../Sources/TrainerCore/MoveExplanation.swift). The [Rust replay](../ChessCore/src/explanation.rs) returns board facts for a complete legal variation in one call. It inspects the initial twelve half-moves, the first exchange through six half-moves after it settles, and the final position. Puzzle explanations retain their full-line material check. TrainerCore matches both search budgets, checks for refunds and separates a missed opportunity from a reply allowed. The line is an example, and the actual opponent may have chosen differently. Explanations never run searches or write to the library.

For a counted mistake, lead with the supported reason even when the two searches disagree on the severity label. If no reason is clear, [describe the better move](../Sources/TrainerCore/ReviewAction.swift) from the position before the mistake. Use the game history up to that point and the saved continuations for the better move. A reply alone cannot explain the mistake. Name a quiet alternative without adding a plan. The [review bands](../Sources/TrainerCore/ReviewChange.swift) describe a change only when the two searches agree at both ends. From the mover’s perspective, ±49 centipawns counts as equal. The positive bands start at 50, 125 and 300. Older expected scores use a separate scale. Exact endgame reports take precedence. [Practice lessons](../Sources/TrainerCore/PracticeLesson.swift) follow the displayed turn and the chosen branch. A published line by itself supports only observable events. A refuted capture in the visible threat panel suppresses a conflicting explanation. Finished-game review can still show the score change.

Keep the score-based severity badge and stored grade separate from the description in the inspector and Key moments. For a verified miss, both searches must show at least +300 centipawns for the mover and agree on equal or worse after the move to call it a missed win. Attribute the opportunity to the previous move only when that comparison also shows the change. A missed mate requires mate evidence. A missed draw requires a claim, immediate draw or rechecked table result. A near-zero score alone cannot prove a draw.

After reveal, **Compare a move** reconstructs the legal history up to the chosen turn. A puzzle solution offers each player turn with a choice. Engine variations only illustrate the original decision. Switching turns cancels the previous search. The comparison stays in memory, bypasses grading writes, tablebases and remote workers, and accepts only screen input while Chessnut holds the feedback position.

Local Stockfish uses both practice search budgets and review tolerances. After sound alternatives and allowed mates, show a missed checkmate within nine half-moves. In review and Compare, count material from the decision to the first settled position after a capture or promotion. Check the next six half-moves for a reversal. The played line may worsen and the solution may improve. Allow one point in the other direction and require the two searches to agree within one point. Quote the smaller absolute change. Compare favors verified tactics and trades over totals. If both moves gain material it can name both gains, even when a one-point gap alone cannot explain a mistake.

A mistake can name a fork when both saved searches give the same reply only after the mistake. The moved piece must check the king or win material on each of two non-pawn targets, and every legal capture of the attacker must lose material. Each line must show the attacker taking one of those targets on its next turn. The defenses can differ. These checks affect commentary only.

For explanations, ChessCore identifies geometric attackers and the piece pinning a target to its king. A legal capture has its own victim square, recapturers and bounded exchange result. En passant removes the pawn beside the mover, and any recapture lands on the mover’s destination. The board inspector combines defenders across captures, so a note about a specific line checks that capture directly. Historical grading keeps its occupied-square exchange rules.

Count opportunities before scoring the response. A fork, pin or skewer needs a new threat and material support in both saved comparisons. Include newly opened lines and the rook in castling. Keep separate whether the opportunity existed, whether the player initiated it and whether a later capture realized the gain. Another defense, a truncated game or an unresolved exchange may leave that last question open.

[Attacked-piece evidence](../Sources/TrainerCore/Material.swift) compares a plausible neglect with a defense. A geometric attack alone is insufficient. Preserve the detector revision, target, proof type, exclusions and dispute state. Recheck old examples under their recorded rules. Hold stale or disputed examples out where current evidence is required without deleting their reviews.

Revision 15 identified the agreed target in 183 of 224 opportunities over 30 consecutive games and 121 of 138 on an enriched holdout. Two automated reviewers supplied labels without human adjudication. Shared engine errors remain possible. The consecutive-game recall interval extends below 80%. There were 45 unscored positive calls across both sets. Zero scored false alarms cannot settle those cases. A material line can overlook mate. These checks concern opportunity detection only. They establish neither response accuracy nor transfer to play.

### Exercise boundaries

- Offer Hint only when the current position has a verified answer. For ordinary decisions from completed games, selection, saved reviews, and Hint share the same saved best move and checked lines used for instant grading. A score for the played move alone is insufficient. Paired turns, practical positions and personal puzzles use their own verified lines. Preserve the review date while waiting for confirmation. Recheck unanswered decisions on resume and keep committed answers and retries.
- Personal exercises accept verified alternatives and can finish a line early for a sound alternative. Separate the first decision from completion of a combination. Keep a submitted move when the engine is unavailable. A later check must still belong to that answer.
- Lichess puzzles use the published continuation or an immediate legal mate. A different move misses that solution. This alone says nothing about its objective strength. Offer Show reply only when saved evidence for that turn or a local board proof identifies a reply. Otherwise mark the miss and return to the same turn. Preparing and playing a Lichess puzzle never starts Stockfish. Compare and Analyze remain available on request. Scanned reference games use their own verified decisions.
- In Calculation, check each submitted move against its position. Omit ungraded moves from soundness counts. Keep display, line length and recorded peeks separate. Missing historical peek data means unknown.
- A notebook’s authored line supports playback or recall. Require independent verification for a scored objective. Preserve the original tree, comments, source and UUID through metadata edits. Repertoire recall measures a remembered line. Coordinates measure square identification. Neither establishes move quality.
- In Endgame Lab distinguish exact table objectives from engine estimates. Prepare the hint for the current turn before exposing the control. Only an explicit request reveals the piece or records assistance. Stop a scored run at a verified loss of its objective. Preserve earlier decisions and retries. A free exploration or an unsupported position supplies no exact result.

### Preparing the next puzzle

Fixed sets and reference rounds already have their next exercise. For open-ended sessions, prepare one draw in memory during feedback. My Games can advance and append the draw in a single save. Start mix preserves the shuffled source order and passes each result to its own practice system. Today can prepare personal decks and the record of prior exposure, then applies the live clock, pace, reviews and other pools when the turn closes.

Selection cannot display a position, grade a move, change a schedule or spend an invitation. Discard stale draws after changes to practice, analyses, filters or review deadlines. Imported and bundled puzzles can prepare eligible rows while solving. At Next, check the exposure links and source records inside the reservation transaction, then use the current difficulty band. Fall back to live selection when records change, the read fails or the source data exceeds the 16 MiB preview limit.

## How Today chooses positions

[DailyPlanner](../Sources/TrainerCore/DailyPlanner.swift) builds a preview, then checks eligibility again between positions. A due card does not interrupt an active answer. In timed and Unlimited sessions, take eligible reviews oldest first before drawing new positions. A long session can span multiple review dates. For a due review, check for conflicting turns selected since that due date. For fresh positions, keep the entire session history. Resolve collisions with related positions, unavailable proofs and disputes. Omit automatic reviews created solely by a game miss that no longer qualifies. Keep dates, history, manual reviews and cards with independent practice misses. The estimates are planning aids.

Full Endgame Lab runs and their review dates belong to Play. A paused run reserves its starting and current positions so Today can continue without giving away the solution. A saved daily turn of type `.ending` still owns its Lab run until that turn ends. Only that turn may account for its time, finish a pending check or include its result in the daily recap.

The Lab lobby can show a due review or an explicitly saved position when its priority is known without searching. Recheck the source and full legal history when starting. For blind draws and unavailable resources, show a labeled example outside the training catalog. Opening Play must never start a search, reserve an exercise, expose a held-back position or change a review date.

For **new** work, shuffle seven personal, two targeted and one variety draw per ten. When study lines are enabled, one study candidate competes with the best game candidate for a personal draw. After excluding prior uses, choose uniformly among eligible chapters, then among the first available new decisions on their branches. A shared board participates in each linked chapter and still counts once in the preview. Focused study sessions use the same rule for new positions.

Independently shuffle four original mistakes and one sound move per five game draws. Among eligible mistakes prefer the Stockfish solution ranked 1–3 by local Maia, then 4–8 or unscored, then lower or outside its top 20. Prefer weaker themes within each group. Decisions, practical positions and personal puzzles can fill game draws. If they run out, prefer targeted puzzles, then other available skills. Short sessions and sparse data change the realized shares. Keep the seed and usage history across pauses. **Start mix** in Puzzles has its own source shuffle.

Maia runs in process on Apple silicon with an FP32 Core ML policy and `cpuOnly`. Before loading, verify the full compiled directory against its SHA-256 pin. Reuse the verification during this launch only while the directory layout and every file’s size, modification date and inode still match. Packaged apps use the included model and report damage in Resources. Source builds use the verified model in Application Support. The [inference contract](../Scripts/validation/maia_coreml/convert.py) specifies eight history frames, each oriented to its own mover, two Elo inputs and 4,352 logits. Swift filters to legal moves before softmax. Opening a Maia game starts loading its own model in the background without delaying the clock. Sparring samples at temperature 1 and TopP 1. A canceled synchronous prediction can finish, but its result must be discarded even if a new game returns to the same board.

A separate actor and model rank the top 20 legal moves deterministically. Ranking starts on library open or when a mistake, solution or player level changes. During analysis it waits for three quiet seconds or at most fifteen seconds. Keep decoded scores in memory between passes. Ranking runs serially outside play and training, under the existing power, thermal and sleep holds. It drains canceled predictions before starting another pass. Sparring never queues behind it.

Maia ranking and the public sparring clock table use the same Lichess rating scale. For Chess.com blitz and rapid games, convert the PGN Elo for the player being modeled to an estimated Lichess rating. Use the recorded speed when available. Otherwise apply [Chess.com’s clock rules](https://support.chess.com/en/articles/8705367-why-are-there-different-ratings-in-live-chess) to the base time plus 40 increments. Blitz starts at 180 seconds and rapid at 600. Keep the original rating for all other games and for display. For Maia, clamp the player’s rounded rating to 600–2400, using 1500 for a missing or invalid rating. Cache ranks and first moves separately from the library, keyed by the model hash, encoder version, history, level and solution. Without Maia, selection uses no ranks. Skip a failed position for the current pass. A success resets the failure count. Stop after three consecutive failures and keep all completed ranks. Only the matching revealed decision can offer Maia’s first choice, and only Stockfish compares it.

[ExampleFocus](../Sources/TrainerCore/Unfamiliar.swift) considers the last 60 distinct eligible games with analysis, excluding sparring. Order by finish, then start, then a complete PGN day. Skip undated games, disputes, forced moves, ungraded decisions and positions already lost under the study rule. Within each player, source, time control and rated status, keep the newest graded occurrence of a board. Compare each of the seven themes with all other graded decisions in that group. Multiply the other decisions’ mistake rate by the theme’s opportunities, then sum those expected misses across groups. Groups without a comparison can only supply descriptive counts.

Require 10 comparable opportunities, 4 misses across at least 3 games, a miss in the latest 20 games and more misses than expected. The [one-sided test](../Sources/TrainerCore/Weakness.swift) conditions on each group’s total misses and sums the hypergeometric counts across groups. Apply Holm’s correction at 5% across all themes with enough opportunities. This assumes misses are exchangeable within a group. Related positions or mistakes in a single game can limit that assumption.

Rank qualifying themes by total win chance lost on misses using the smaller loss from the two saved searches. Older decisions without that evidence still count but add no weight. Today targets the leader and a runner-up above half its weight. If all weights are zero, give qualifying themes equal weight. Without a qualifying theme, mix available skills evenly. Reveal the selection reason only after the answer. Puzzle performance can adjust difficulty and dates, never the weakness ranking.

### Watch-only Murphy forecasts

Watch mode is [opt-in](release.md#murphy-verification) and only for development. By default it scores no positions, starts no engine and leaves `Library.murphy.sqlite` untouched.

When enabled, [Murphy 1](https://github.com/khalalw/murphy-chess/releases/tag/v1.0) runs locally in a separate idle queue with the Maia power, heat and sleep holds. Play, training and in-report drills cancel it. The planner, grader, library database and UI never read its results. A missing resource, an untrusted executable or any UCI name other than `Stockfish 19` leaves scoring off.

Use the player's turns in completed personal blitz and rapid games with both ratings, excluding sparring and identified programs. Prefer the recorded speed. Only if absent, use the [v1.0 clock range](https://github.com/khalalw/murphy-chess/blob/e779dc59abe0146a5b84497fca30f4ea84040fcb/config.toml) of 180 to under 1,500 seconds for base time plus 40 increments. Skip daily games and unknown speeds.

Require at least ten preceding half-moves, more than one legal move and an unrestricted win chance of 10–90% inclusive. Replay from the real start. Maia sees the final eight boards and both independently converted Lichess ratings. As in the [v1.0 search](https://github.com/khalalw/murphy-chess/blob/e779dc59abe0146a5b84497fca30f4ea84040fcb/murphy/search.py), start each forecast search at the resulting FEN with one thread, 1 MiB hash, `ucinewgame` and 5,000 nodes. Use the final legal PV score, including bounds at cutoff, only for Murphy. Search up to eight moves covering 95% of Maia probability, reusing the unrestricted best. Divide mistake mass by covered mass. The original Swift reader evaluates the seven inputs against the bundled JSON.

`Library.murphy.sqlite` beside the library holds a separate cache keyed by the model hashes, encoder, engine binary and settings, starting FEN, full prefix and both ratings. Keep no PGNs in it. A resolved immediate retry can temporarily queue its move here until the next idle pass. With the app closed, deleting this file discards forecasts and watch records without affecting practice.

At the next permitted pass, join saved answers only to forecasts made before commitment. Record the exercise grade, first-move grade when known, prior game grade and whether the answer lost at least ten points of win chance. For this last label, search both positions independently at 200,000 nodes each from the original mover's perspective. Limit centipawns to ±1,000 and use 0 or 100 for mate. A terminal result after the move supplies the exact outcome, including 50 for a draw. The [developer check](release.md#murphy-verification) groups unaided first tries without a prior board or related exercise exposure. Keep original sound moves and mistakes separate. Unknown and disputed game grades and older shallow labels stay out of the comparison.

Skip a failed position for the rest of the pass, preserving completed work and pending answers. A fresh success resets the failure count. Stop after three consecutive failures. Cancellation and loss of engine trust stop work immediately.

### First attempts and scheduling

Regular practice pauses for 300 ms before an opponent’s reply or an automatic takeback. The final check stays on the accepted move until the player advances. During replay it appears only at that step on the played line. On a miss, keep the current prompt in place until the board restores the position at that decision, including earlier accepted moves. If Settings interrupts the pause, restart the takeback timer when the same miss is visible again. The automatic takeback alone does not count as another attempt. The retry retains the last missed move separately from the scored answer so **Show reply** can reconstruct that branch after a pause.

After commitment, check saved answers and exact endings first. Rust can prove mate in one or two by trying every legal defense. Swift checks reversible history and the draw clock before grading. Credit a forced mating alternative. Only grade an allowed mate as a miss when the expected move forces mate or has a verified solution check and avoids the short mate. A material loss alone can be a sacrifice. Keep inconclusive submissions for the usual comparison.

**Show reply** uses saved evidence for the exact branch first. Retain the earlier continuation alongside a graded miss when both searches agree on the best move and the reply. Revalidate the two lines at the submitted turn, including after pause and takeback. This evidence can explain a consequence without certifying a new puzzle solution. For a different first move on a retry, it checks the saved alternatives used for grading. These alternatives apply only at the original decision. Only an explicit request can start a local comparison. The preview exposes the opponent’s reply alone and cancels when closed. The board can prove a short mate or identify the only legal reply. Other arrows require both search budgets to agree on the reply and support a consequence. The comparison never writes a grade or a review date.

Conceal source, theme, prior result, evaluation, solution and selection reason before commitment and on a blind retry. Apply this to titles, accessibility, shortcuts, highlights, lights and sounds. Replaying an observed move reveals only history. Hint use can count as a miss without a fabricated chess move. Skipping can expose a position without answering it. Retry, replay and analysis cannot overwrite the first result. The recap distinguishes ungraded turns and withholds a missed solution the player has not seen.

[PracticeScheduling](../Sources/TrainerCore/PracticeScheduling.swift) uses FSRS-6 default weights, 0.9 requested retention, no fuzz and no short-term steps. Exercise IDs own dates. Preserve manual overrides and future dates. Only the latest applicable attempt can update a card. A miss uses Again with a one-day interval. A sound due answer uses Good. An inconclusive answer leaves the schedule alone.

A first sound answer normally creates no card. For an undisputed original game miss, schedule one three days later if the answer falls within 48 hours after game completion, import, a comparison or a qualifying earlier disclosure or feedback on that board. A background search or simple display does not qualify. This is a review rule. There is no import waiting period.

Keep schedules with their original activities. A physical board, a second label or another collection must not create a second first attempt. Use source game links, legal position keys, family holds and prior exposure to protect unfamiliar tests. Reserve a new example before showing it. Keep unaided first tries, assisted answers, delayed recall and generalization separate.

### Interpreting reports

[Game phases](../Sources/TrainerCore/GamePhases.swift) come from the legal replay. Start at the supplied initial position and keep the first board of each phase reached. Count both sides’ queens, rooks, bishops and knights together. Six or fewer enter the endgame immediately. Otherwise the middlegame begins at ten or fewer, when either side has fewer than four of its own pieces on its back rank, or when the rank-weighted contact score across all 49 overlapping 2×2 squares exceeds 150. The contact score includes kings and pawns. Retreats and promotions cannot reverse a transition.

Review shows the phase of the displayed board. Insights, practice and skill reports classify a decision on the board before the move. Linked studies inherit that phase unless explicitly labeled. Opening book matches, table eligibility and Endgame Lab limits have separate purposes. Preserve disputes across phase changes. Use method 3 for new phase baselines and collection endgame feedback. Validate old collection proofs and finish previously issued turns under their original rules.

[Conversion and resilience](../Sources/TrainerCore/ConversionInsights.swift) counts the first confirmed position on the player’s turn per game and question, before filtering on phase or remaining clock. Use the agreed review bands for both searches, mirrored for a losing position. Recheck saved endgame results against local tables before using them. The recorded game result settles conversion and saves. Show percentages from ten resolved games per row. These observations do not affect practice selection.

For recovery, remember the first confirmed win even if it shrinks to a smaller edge. Anchor the phase, clock and example to the first non-forced move from an advantage to confirmed equality or worse. Only a later confirmed win on the player’s turn proves recovery. Two valid searches below the winning threshold rule out a win on that turn even across different review bands. The threshold is +300 centipawns, a positive mate score or 1,900 on the older expected-score scale. Missing or invalid analysis, disputes, unverified table results and a possible but unconfirmed win leave the game unknown unless a later win is confirmed. Divide recoveries by resolved games. Withhold the percentage when unknowns exceed one fifth of all games in the filtered recovery row, keeping both counts visible.

[Tactical awareness](../Sources/TrainerCore/TacticalInsights.swift) identifies each non-forced mistake using the mover’s current game grade before examining the next ply. Use both sides of ordinary game reviews. Paired practice selects a narrower sample and contributes no extra observations. Filter on the player’s own turn. Count replies per mistake and show unclear, forced and absent replies separately. A partial punishment counts in the denominator and never as an escape.

Match the engine, search profile and budgets. A worker and a Mac running the same Stockfish version are comparable. Ignore the worker’s remote provenance and local verification suffix only for this report. Preserve the stored reviews and paired practice grades.

At each budget use the saved review’s win chances, including mate endpoints. The roots have opposite perspectives. The mistake’s played chance plus the reply’s best must be within 15 points of 100 at both budgets. Subtract 100 from the sum of the mistake’s best and the reply’s best to get the available gain. Substitute the played reply to get the gain kept. If either available gain is at most 10 points, mark **No real chance** before grading the reply. Exclude it from rates, cost and unclear counts.

Once a chance qualifies, require a reply grade. First count replies that kept at most 3 points at both budgets as unpunished. Next count a sound reply as full punishment if it kept more than 10 points at both budgets or lost at most 3 at both. Of the remaining replies, count those that kept more than 3 at both budgets as partial punishment. Leave the rest unclear.

Opportunity cost averages the smaller nonnegative loss in win chance per classified reply. Two reviews without win chances retain the previous 2W + D classification. Mixed evidence stays unclear. Recheck exact endgame decisions locally. Neither legacy nor table outcomes supply a cost. Rates and means need ten observations in three games and at most one unclear reply per four observations.

[Opening performance](../Sources/TrainerCore/OpeningInsights.swift) groups completed standard-start games by player color and opening family within one pool and period. Use the last exact match in the bundled opening index through the first board outside the opening, or the final board if the game ended in the opening. Remove the ECO prefix and variation after the colon. Never use a full-game name or a PGN tag that might reveal a later continuation. Send a matching game’s move prefix to the local explorer, which can also find transpositions.

Score a win as one point and a draw as half. For the first board outside the opening, use the two played scores of the move that reached it. Flip them if the opponent moved. If that opponent review is absent or unusable, use the two best-move scores from the player’s next turn. They describe the same board from the player’s side. Check disputes, move identity and stability on the review used. This report needs no endgame tables.

Use [ReviewBalance](../Sources/TrainerCore/ReviewChange.swift) from the player’s perspective. At least +50 centipawns is better and −50 or below is worse. Count mate for the winning side. Older expected scores use 1,150 and 850. Both searches must agree on whether the player is better. If they split between equal and worse, take the deeper search. Better and Worse share a denominator of at least ten confirmed positions. Games without a transition or a confirmed position still count toward Score, which needs ten results.

Count graded, non-forced choices made in the opening, including the move that ends it, with the usual ten choices in three games. Count a recurring miss once per game for the same player color, position and played move across all families in scope. At three distinct games, show the total in every affected row and open an example from that row.

Pin one **All openings** row per represented color in Opening stats and Game flow. After deduplication and filtering, add each game to its family and color total. Share each evaluated example and its decisions between those rows. Recompute rates and minimums from the pooled counts. Preserve game order and one link per recurring miss in each row. Only families have an explorer path.

[Compare](../Sources/TrainerCore/CompareInsights.swift) samples one completed game group at one library revision and instant. Each side filters the same deduplicated games by period, color and opening family. An age of exactly N days belongs to the last N days. The prior window includes ages greater than N through 2N days. Show shared games before applying turn filters. Score uses whole games. Conversion and tactical comparisons delegate to the original reports so the first qualifying position, unclear limits and opportunity rules stay consistent. Link a tactical opportunity to the player’s reply. Miss and loss rates exclude forced and disputed choices and require ten qualifying decisions across three games. Average the smaller nonnegative win-chance loss from the two stable searches per graded choice. Legacy and exact outcomes supply no point estimate.

Compare starts with the last and prior 30 days and no other restrictions within the group. Report B minus A in percentage points. Skip the gap for hidden values or identical effective filters. Require 20 distinct contributing games on each side and exclude 0 and 100 endpoints before estimating a range. Retain the existing point estimates. For each side store a sum and count per contributing game, including draws at half credit and every measured decision.

Run the paired bootstrap in the cancellable report task. Sort the union of selected game IDs, including games with no qualifying moves. Draw the same number of games with replacement from this union in each of 2,000 rounds using the fixed seed from [TransferInterval](../Sources/TrainerCore/Verification.swift). Each draw adds the entire game’s contributions to both sides where present. Divide each sum by its count and record the gap. Repeat a round if either count is zero. The 50th and 1,950th ordered gaps bound the 95% range. A range touching zero includes it. This describes sampling uncertainty for one comparison and cannot establish cause.

[Game flow](../Sources/TrainerCore/GameFlowInsights.swift) reuses the opening report and its evidence rules at the first endgame board. Count wins from a confirmed opening edge separately from all game results. Keep at least ten evaluated games per game rate. Middlegame choices use the phase before the move, including a move that starts the endgame. The first observed loss of an edge requires a move with a choice, a better position before it and a confirmed equal or worse position after it from the same review. This can happen on a sound move. Missing evaluations cannot establish a change. The pre-move clock describes the situation without establishing why it happened.

**Better, no win** partitions the draws and losses in the denominator of **Won from better**. Follow the player’s turns from the opening boundary. For an engine review require a confirmed advantage before the move and a confirmed band after it. A non-forced choice ending equal or worse fixes the first loss, even if a later turn is missing or the advantage returns. Use the pre-move phase and clock. A gap, a disputed turn, an unconfirmed change, a forced transition out of better or no subsequent player turn leaves the outcome unknown. A hold requires an uninterrupted edge through all later player turns. The wider middlegame list can still show an observed loss after a gap.

Recheck saved table observations once per traced game with `confirmedChoices(includeContinuations: true)`. The root is from the mover’s perspective. Reverse both child results. A played win holds, including a capture into five pieces. A played draw or loss is a miss only when the player had a choice and the tables confirm a win at the root or after the best move. Display **Win → Draw** or **Win → Loss**. Other table evidence, including a failed recheck, ends the trace as unknown. Never supply a missing table result from an engine score. Refresh Game flow on installation and on changes to the local table selection or directory while the report is open.

For engine reviews show the deeper best and played evaluations from the mover’s perspective when saved, otherwise use bands. Display the existing grade independently. **Misses only** filters both the examples and practice candidates in **Better, no win** and **Lost edges**. Preserve group counts and the usual practice eligibility checks. In the games list, filter queen presence on the first endgame board. Neither that filter nor the outcome groups change the overview rates or phase detection.

[Practice from Insights](../App/InsightPracticeButton.swift) uses the selected row and its active filters. Resolve each finding to a player choice. For tactics use the player’s reply or original mistake, for openings use graded decisions in the selected family, and for game flow use the selected edge losses or graded middlegame choices. Whole-game results and phase transitions alone supply no practice target. Prepare candidates off the main thread and invalidate them on a selection or library change. [Report practice](../Sources/TrainerCore/DecisionPatterns.swift) shares answer, eligibility and reservation checks with decision patterns. Select at most five verified choices in one group, alternating misses and sound decisions where possible, without repeating a game or board. Keep scheduled and held boards protected across transpositions. Refresh eligibility at the next review or hold boundary. Shuffle before starting the normal blind decision session with the original exercise IDs. An optional flag on the saved set keeps skips within the selection after a restart. Older sets keep their previous behavior.

Progress, period reports, Today, the weekly habit and reference puzzles use [decision patterns](../Sources/TrainerCore/DecisionPatterns.swift) to identify recurring mistakes. Compare a theme with the player's other graded decisions in the same sample, keeping player, provider, clock and rated status separate. Count each comparison position once, even when themes overlap. Exclude the entire position being tested even if its theme has a different grade. The skills chart still uses all observations.

For the same games, test the same themes, including tactical motifs and independently verified endgame choices. Every theme with at least ten distinct graded positions and at least one graded comparison position enters the [one-sided test and Holm correction](../Sources/TrainerCore/Weakness.swift) shared with ExampleFocus. Include themes with zero misses and those ineligible for automatic practice. Apply Holm’s 5% limit separately in each group of games. A theme is recurring only if the gap is unlikely to be due to chance after correction, its miss rate is strictly higher and the player missed in at least three games. Without a comparison it cannot qualify. Distinguish too little analysis (no theme has ten graded positions) from enough observations with no qualifying theme.

Daily focus also requires ten earlier graded decisions, misses in three earlier games and a further miss in the newest fifth of dated games, keeping date ties together. The [habit card](../Sources/TrainerCore/PracticeHabit.swift) uses the largest eligible human group over 90 days. Require five games and use at most 20. The descriptive fallback needs a recurring, nonprovisional pattern with at least 11 graded decisions, misses in four games and an undisputed miss lacking a finish time. Never use an approximate date for a before-and-after result.

Optional reflections can affect advice if one response accounts for at least half of five or more answers in 30 days. Confidence and reflections never grade moves or set dates. Separate facts, engine estimates, player corrections and hypotheses. Preserve coverage, abstentions, group boundaries and sample sizes.

[Experimental Transfer](../Sources/TrainerCore/Transfer.swift) covers attacked-piece defense in synced rated rapid or blitz. Freeze the prior 90 days when the player first sees graded defense feedback. Compare games started after feedback and finished within 90 days. Match provider, player, exact clock, detector, engine, profile and budgets. Separate repeats from new positions. Keep [other skill baselines](../Sources/TrainerCore/SkillBaseline.swift) separate.

To show an interval, require the complete window and, in **each** period, at least 30 resolved decisions across 20 games, both saves and misses, at least 90% coverage and at most 10% uncertain cases. Small or overlapping samples, selection and changing opponents limit interpretation. These reports cannot establish improvement or causation.

## Trust and privacy

Local practice, saved analysis and the bundled puzzles work offline. Keep personal data out of diagnostics, fixtures and commits, including names, PGNs, ratings, tokens, paths, custom puzzles and private timings. Ratings hidden in the interface still exist in source files. Keep optional services independent.

| Boundary | What may cross it |
| --- | --- |
| App updates | The welcome checkbox is provisional until either button is pressed. Existing libraries get the choice on Today. After a choice, an unauthenticated GET to `https://api.github.com/repos/khalalw/blunderstudy/releases/latest` uses the existing app user agent. No library content, username, client ID, usage data, cookies, credentials or redirects. Keep the choice, last attempt, stable tag and skipped version local. Only the public bundle can check automatically. Suspend checks during online play. Build browser links from validated numeric tags under this repository’s release pages. |
| Completed games | For Chess.com and Lichess, send the username only after the player confirms ownership and opts in to automatic sync. A confirmed Lichess link fetch uses the public game ID. Never scrape or import an ongoing game. |
| Opening explorer | Explicit lookups send normalized position, filters and any requested player. Stay local by default. Exclude studies and local-only games. Cancel stale requests. Validate legal replies and totals. Cache completed responses in memory only and clear on sign-out. |
| Human play | Use the official Lichess Board API and system browser OAuth with state, PKCE and `board:play`. Keep credentials in Keychain. Isolate the room from engines, coaching, analysis, practice and studies. Only the player chooses moves. Trust server state and clocks. Persist pending ownership through interruption until the server confirms completion or a complete account check clears the ticket. |
| [Private worker](worker-setup.md) | Only with explicit approval. Positions, reversible histories and comparison moves can identify completed games. Approve public collection scans separately. Use restricted SSH, host and engine pins, limits and a matching parity receipt. Completed games preempt public scans. Keep decisions, persistence, interactive work and personal puzzle preparation local. Validate replies and confirm proposed misses locally. Fall back to the Mac on interruption. |
| Executables | A user-selected engine runs with the user’s privileges. Require trust and check the saved executable on reconnect. Stockfish and worker commands get a minimal environment (`PATH=/usr/bin:/bin`, `LC_ALL=C`). Packaged builds may connect included Stockfish automatically when there is no existing choice. Respect a disconnect. Keep worker consent separate. |

## Play and physical input

Stockfish and Maia choose local Sparring moves. Timed replies sample observed opponent clock charges from completed non-sparring games or the [public fallback](#public-timing-table). For the fallback, accept opponent PGN ratings from 100 to 4000, convert each to the Lichess scale and take the median to select the timing group. With no valid ratings, use the selected Maia level or 1500 for Stockfish. Use pre-move context only. Inference counts toward the delay. Instant replies skip extra waiting. Timing never selects a move or models time-pressure mistakes.

[Sparring clocks](../App/SparringClock.swift) use a monotonic suspending clock. Switching apps keeps time running. Sleep and physical-board holds can overlap. Require all holds to clear. A flag wins a tie with an action. Add increment only for an accepted legal move. Store post-increment clocks and time forfeits in PGN. Resigning, restarting or flagging invalidates pending replies. Quitting discards unfinished Sparring. Disable takebacks, coaching and live analysis during timed play.

Timeout draws require no possible opposing mate. [Rust](../ChessCore/src/tactics.rs) checks side-specific material and cooperative reachability. The search assumes mating potential after 2,048 improvements to reachable states and can miss rare dead positions. Repetition history beyond a branch is incomplete. A diagram cannot reconstruct earlier visits.

[Chessnut](../Sources/TrainerCore/Chessnut.swift) supplies sensor observations. Keep the app’s legal position authoritative. Map physical orientation, allow manual correction and require a matching setup. Separate lead-in replay, waiting for an answer, verification, copying replies, feedback and mismatch recovery. Only a settled legal move during the answer phase reaches ordinary grading. Ignore lifts, duplicates and incomplete special moves. Require the actual promotion piece. On mismatch, guide restoration or switch safely to screen input. Keep setup, handling, Bluetooth interruption, reply and checking time apart from decision time.

Neutral setup lights and known replies may guide copying. Never light the expected answer. Timed Sparring waits for the copied opponent move and pauses on disconnect. Online clocks continue. Explicit diagram capture supplies placement only. Confirm the turn, castling rights, en passant and counters. A home king and rook cannot prove they never moved.

### Chessnut sound

[Chessnut_eBoards](https://github.com/chessnutech/Chessnut_eBoards#1-bluetooth-connection) identifies the BLE service and characteristic. [EasyLinkSDK](https://github.com/chessnutech/EasyLinkSDK/blob/4554d17be976f746b8b1139a3b9a025e2b54c8ba/sdk/EasyLink.cpp#L140-L147) uses HID for writes. Bluetooth evidence comes from Chessnut's [Pro and Air model mapping](https://github.com/chessnutech/ChessnutNext/blob/6954f72e220dc61e52becc60a3fa4255a938e487/lib/services/physical_board_gateway.dart#L30-L43), [one-shot command](https://github.com/chessnutech/ChessnutNext/blob/6954f72e220dc61e52becc60a3fa4255a938e487/lib/services/physical_board_gateway.dart#L220-L236), [BLE write](https://github.com/chessnutech/ChessnutNext/blob/6954f72e220dc61e52becc60a3fa4255a938e487/lib/services/universal_ble_board_transport.dart#L685-L696) and [packet test](https://github.com/chessnutech/ChessnutNext/blob/6954f72e220dc61e52becc60a3fa4255a938e487/test/physical_board_protocol_test.dart#L105-L108).

The Swift encoder sends only `0B 04 03 E8 00 C8`, a write without response on the operations characteristic. It never changes board-wide sound settings or bundles an SDK. Require a supported board and explicit audible test. Remember confirmation and mute locally by hashed Core Bluetooth identifier. A new identifier starts silent.

Only an accepted local Sparring check by either side can trigger one alert, including mate. No gameplay alerts on setup, duplicate readings, copying, reconnect, undo, practice or online play. Decide the move and clock first. A busy connection may drop a tone. Never queue or retry it. Mac move effects are independent. Firmware may make its own sounds. Packet tests cannot verify [physical audibility](release.md#open-mac-and-chessnut-checks).

## Storage and recovery

[LocalStore](../Sources/TrainerCore/LocalStore.swift) opens `~/Library/Application Support/Blunderstudy/Library.sqlite`. SQLite transactions check the expected revision to reject stale writers. Keep original games, linked accounts, legal replay, analyses, drafts, attempts, schedules, observations and study identity consistent. Decode historical values even for retired modes. Keep schema, evidence and scheduling revisions independent.

Current schema **30** rejects unrelated or newer libraries. Version 29 could mistake a paused or queued game with only opponent moves left for a damaged record. The upgrade protects those jobs without rewriting game or practice rows. Before upgrading an existing older library, make one backup. Its `Before-vN` number is the starting version plus one, at least 3. A new library needs none. Before committing the upgrade, read the split rows back and compare the reconstructed practice head with the original values. If migration is skipped because a version 15–29 practice row is unreadable or the stored tables are inconsistent, leave the database unchanged and open verified games in a temporary session. Test migration with a closed disposable copy, including old answers, due dates and paused sessions. An older build needs a compatible pre-upgrade snapshot.

The `practice` row keeps sessions, study cards, observation metadata, corrections and the lengths of the three journals and the notebook. [PracticeHistory](../Sources/TrainerCore/PracticeHistory.swift) compares the remaining fields independently of the journals, studies and [separate records](../Sources/TrainerCore/PracticeParts.swift). All changes share the same transaction and revision check.

The `reminders` table stores one ordinary review per exercise, including its due date, manual override and FSRS state. Saving an answer writes only changed reminders. A solution reveal can update `practice` without serializing the schedule. The optional count in `practice_parts` distinguishes a legacy schedule derived from attempts from a schedule the player explicitly cleared. Migration from schema 28 leaves the ordered game review rows in place. Opening and export check each reminder against its key and verify the count. Export restores the original exercise dictionary.

Game review stores decision views and solution reveals in ordered `mixed_views` and `reveals` rows. Stepping through a game can append a view and a reveal without encoding the entire history again. Keep repeated reveals with their timestamps and order. A later reveal can affect the 48-hour review window. Export restores the original structure, including reveals inside `measurements`.

Endgame Lab has one current run and ordered rows for archived runs, views, catalog entries and baselines. Sequence numbers preserve repeated run UUIDs. Views append during review. Removing a source can leave gaps. Lab cards use the exercise key and repertoire replies use the complete pool and position. Transfer registrations and skill baselines each have one row per entry. The required `practice_parts` row records collection presence and counts, the current run ID, catalog scans and deferrals. Missing rows, count mismatches and undecodable parts block persistent recovery. Decodable invalid Lab records count toward the isolation limit. Recovery preserves repertoire replies, including illegal moves that opening coverage ignores. Explicit game deletion still prunes orphaned replies. Export reconstructs the logical practice record, and history cleanup validates the separate rows without pruning them.

Up to five damaged records and their dependencies can be isolated after a full `Before-recovery` backup. Stop persistent recovery on wider damage, loss of all games, unsafe history or unreadable sync state. Verify notebook count, order, IDs and replay. Bad structure or a wholly unreadable notebook blocks edits. Temporary changes do not persist. Preserve originals and backups when uncertain.

**Settings → Storage** exports a versioned, logical snapshot of the current games, analysis, practice, studies, provider cursors and deletion history, puzzle store and, by default, linked reference collections. The export budgets each collection’s metadata and encoded rows against the remaining space. A failed collection requires an explicit choice to omit all collections. Record that choice separately from an empty catalog. Keep original PGN bytes and reference ordinals, including gaps. Rebuild collections under the destination support directory. Omit SQLite schemas, obsolete journal rows, external paths, credentials, engine choices, optional tools, search indexes and partially staged CSV downloads. Imported accounts start disconnected. Respect any later provider retry deadline on the destination.

Version 1 stores the library schema alongside the format version in the encrypted document. Check the schema before decoding records. Reject newer schemas with an update instruction. Only schema 30 is supported initially. Older schemas require an explicit migration, even if their fields still decode.

Compress the snapshot as one Apple Compression LZ4 stream before encrypting it. The file header holds the versioned prefix, big-endian 32-bit compressed and original byte counts, and a fresh 16-byte salt. Derive the key from the NFC password using PBKDF2-HMAC-SHA256 with 600,000 iterations. Each 1 MiB block of compressed data uses AES-256-GCM with its own random nonce. Authenticate the entire header and the block’s byte offset. Check both lengths against limits before allocating, verify the ciphertext length and authenticate all blocks before decompressing. Enforce the advertised expansion bound during decoding and require the stream to end exactly.

The 320 MiB expanded limit leaves about 27% headroom over the 251 MiB synthetic benchmark with 3,000 games and 220,500 analyzed plies. On a 16 GiB Apple silicon Mac with macOS 27.2.1, the debug benchmark produced a 33.2 MiB encrypted file. Peak resident memory reached 3.41 GiB across export, preview and restore over a library of the same size. Allow 321 MiB compressed for frame overhead on incompressible inputs. See [repeatable checks](release.md#repeatable-checks) for the memory test.

Stage only encrypted data in a private temporary directory on the destination volume. Sync and close the file before publishing by exclusive rename. If unsupported, try an exclusive hard link. On filesystems without either operation, publish the populated directory under a fresh name and report the actual file location. Never put an empty placeholder or a partially written file at the selected path.

The preview validates the records and holds the exact snapshot for confirmation. Restore checks the destination revision, puzzle rows and reference catalog again, saves and verifies both local SQLite copies, then replaces the personal and attached puzzle stores in one rollback-journal transaction. Reopen the records through the strict audit before commit. Reference publication only adds immutable files and updates the catalog. On a normal failure restore the previous catalog and remove only newly linked files. A process or power interruption can leave additional collection files or catalog entries. Existing collection files are kept.

For local rollback, quit and preserve the entire support folder first. From the same `Before-restore-…` directory use `Library.sqlite`, `References/puzzles-v1.sqlite` and the previous `References/collections-v2.json` if present. Move the replaced databases and all matching sidecars and the current catalog aside before copying these files into their corresponding locations. Leave the catalog absent if the rollback copy had none. Keep the existing `References/Collections` files. These private, unencrypted rollback folders stay on the destination Mac until removed.

For a manual database snapshot, quit first. From the checkout root run the following command.

```sh
(
folder="$(bash Scripts/support-path.sh library)" || exit 1
cd "$folder" || exit 1
umask 077
sqlite3 -readonly Library.sqlite ".backup 'Manual-$(date +%Y%m%d-%H%M%S).sqlite'"
)
```

Move a copy off the drive. Keep the unencrypted backup private. PGN alone omits practice and review data. Also preserve source files and the entire `References` folder, including both catalog versions if present, Collections, CSV and puzzle stores and replay-only archives. Search indexes can be rebuilt. Settings, trusted executable choices and installed resources live separately.

To restore, quit and preserve the original database together with matching `-wal`, `-shm` and `-journal` files. Never mix sidecars. Copy a verified snapshot back as `Library.sqlite`. Changes after that snapshot will be absent. Restore reference files at their original absolute paths with timestamps intact. The app reads `collections-v2.json`. Its previous version needs the matching files. Verify games, studies, paused work, a reference review and dates before resuming sync.

### History cleanup

Old versions and inactive slots can survive deletion. **Settings → Storage** counts regular files once without following symbolic links. It separates the library and its sidecars, reference files, position indexes, installed tools (`Syzygy` and `Maia.mlmodelc`), automatic backups and other support files. Caches live outside the support folder and have a separate row. Only regular files with generated migration, recovery or cleanup names are eligible for confirmed deletion. Recheck identity and reject changed files or backups with sidecars.

In-app cleanup requires an idle persistent library with no pending write, import, sync or report. Detach the store before yielding and check the expected revision inside the cleanup transaction. After success or failure, reload through the read-only audit. Leave saving disabled if validation fails.

For command-line cleanup, close the app, build the core and inspect a disposable snapshot first.

```sh
bash Scripts/build-core.sh
library="/path/to/snapshot.sqlite"
swift run HistoryCleanup "$library"
```

`swift run HistoryCleanup --compact "$library"` modifies the selected file in place. Require the current schema, successful integrity and relationship checks and three times the database size free. Keep the verified `Before-cleanup` backup. Cleanup retains the newest live records, rechecks, commits, vacuums and reopens. An interruption can leave free pages. Preserve both files and inspect again. Stop on verification failure.

First answers beyond preparation stay keyed to the position after deleting a game or chapter. Deleting an individual synced game retains its provider ID to prevent reimport. Deletion and compaction cannot guarantee secure erasure. Backups and caches can outlive a game. In `~/Library/Caches/Blunderstudy/`, `PracticeMisses` can contain moves and continuations, and `MaiaRanks.json` stores move choices and ranks under hashed keys. With the app closed you can discard either cache without affecting reviews.

## Data and reproducibility

[Third-party notices](../THIRD_PARTY_NOTICES.md) cover licenses, artwork, sound, dependencies and resource rights. Use the [release environment](release.md#reproduce-ci) and run commands from the checkout root. Keep external archives outside the tree. Check source pins before replacing generated data.

### Opening names

[OpeningNames](../Sources/TrainerCore/OpeningNames.swift) walks backward through completed positions to find the last matching placement, turn, castling and legal en passant key. Ignore counters. A matching position takes precedence over tags. Only a standard start without a match falls back to Opening and then ECO. Cache labels in memory on import or reload without rewriting PGN. In the explorer only the selected path can name a branch. Popularity gives no grade.

The [Lichess CC0 index](https://github.com/lichess-org/chess-openings/tree/48a8c0e733facfdc9a3723fe882e51ec28014074) yields 3,865 EPD, ECO and English name records. Use the [validation environment](release.md#reproduce-ci) with `chess==1.11.2` and its absolute `$qa` path. The bundled text has SHA-256 `d905e2f32017df6e6bbdccefaee7d75b8fb0e3c048480abce4cdf61fa2b872cb`.

```sh
set -eu
scratch="$(mktemp -d)"
git clone https://github.com/lichess-org/chess-openings.git "$scratch/data"
git -C "$scratch/data" checkout --detach 48a8c0e733facfdc9a3723fe882e51ec28014074
cmp Licenses/CC0-1.0.txt "$scratch/data/COPYING.txt"
(cd "$scratch/data" && "$qa/validation/bin/python" bin/gen.py a.tsv b.tsv c.tsv d.tsv e.tsv) > "$scratch/all.tsv"
LC_ALL=C awk -F '\t' 'NR>1 { print $5 "|" $1 " · " $2 }' "$scratch/all.tsv" > "$scratch/OpeningNames.txt"
cmp "$scratch/OpeningNames.txt" Sources/TrainerCore/OpeningNames.txt
```

### Included puzzles

[StarterPuzzles.txt](../Sources/TrainerCore/StarterPuzzles.txt) contains 1,966 positions from the [Lichess puzzle export](https://database.lichess.org/#puzzles) under [CC0 1.0](../Licenses/CC0-1.0.txt). Selection from the December 24, 2026 snapshot covered six rating bands between 550 and 2,500. There are 300 each for forks, pins, skewers, checkmates, hanging pieces and endgames, plus 166 attacked-piece defenses. The default 1,000–1,600 rating window includes 1,268 before exposure and other filters.

| Artifact | SHA-256 |
| --- | --- |
| `lichess_db_puzzle.csv.zst`, 311,006,374 bytes | `5ca83388981ff2f480ebc2e18f532bef820ec89312ec0583cd5c19a9d52ef12a` |
| CSV, 1,182,147,689 bytes | `aed98374d5c2d043b5044cd4b165a13c67bd95597fafcea59449537235a9e533` |
| Bundled text | `0b03a0476d807accca97da2b96498a52dff32bef3773cf82b2380cba866c5ddc` |

These local fingerprints identify a changing export. The [download](https://database.lichess.org/lichess_db_puzzle.csv.zst) had no independent publisher checksum. To rebuild a selection, nominate by theme and band, replay the setup and require an unrestricted Stockfish 19 choice matching the published first move, a consistent challenger and a clear advantage at both 200,000 and 600,000 nodes per move. Validate the skill, replay the remaining published line and require mate for checkmate puzzles. Retain one entry per board and game with snapshot, row, ID, source game and rating. Later moves were checked for legality only, apart from the mate requirement.

```sh
zstd -d /path/to/lichess_db_puzzle.csv.zst
python3 Scripts/check-starter-puzzles.py /path/to/lichess_db_puzzle.csv
swift test --filter StarterPuzzleTests
```

The [offline checker](../Scripts/check-starter-puzzles.py) compares bundled records against the exact uncompressed CSV. Swift checks legal replay. Neither command resamples or repeats engine screening. There is no single command to regenerate the identical selection.

For optional `.csv.zst` imports, ChessCore expands complete frames into a temporary file with a 4 GiB output limit. Both formats checkpoint batches of 2,000 by uncompressed CSV digest and rating bounds. Resume at the saved byte offset in the uncompressed CSV. Verify the digest again before publication. Incomplete imports supply nothing. Deduplicate IDs and positions without merging conflicting answers. Replay the setup and full published line locally, checking history, terminal positions and mate tags. Imported tags filter puzzles and first attempts adjust difficulty. A published line without an independent proof cannot qualify as verified skill evidence or enter the scanned collection pool. Keep older verified records and their recovery path intact.

### Reference collections

No game archive ships in the app. [ReferencePack](../Sources/TrainerCore/ReferencePack.swift) pins source URLs, byte limits and SHA-256 for both compressed data and complete PGN bytes. ChessCore streams the verified archive through bundled Zstandard with a 128 MiB window limit. Only the pinned January range can end mid-frame. Preserve original accepted bytes, record numbers, source digest, attribution and edits.

New `.stgames` collections use SQLite user version 2. Each `games.raw` holds one checksummed Zstandard frame with a declared size of at most 17 MiB (the streaming carry plus one read). Version 1 stores the same PGN bytes directly. Reimport verifies and reuses a matching collection at its source digest without rewriting it.

- November 2026 Lichess broadcasts use CC BY-SA 4.0. Check the [published hashes](https://database.lichess.org/broadcast/sha256sums.txt). Broadcasts can include online events.
- The CC0 January 2025 rated sample uses the first 16 MiB through the last complete record. Require the exact HTTP 206 range. Never substitute the entire month. Select eligible rapid games with public IDs, normal or time-forfeit endings and named players without BOT titles, both rated 1200–1799. Timing and rating filters bias the sample.
- For local PGNs require permission, completed standard games and legal replay. Preserve the distinction between personal perspective and reference results counted for White.

The disposable `positions-v2-<digest>.sqlite` index stores the first 64 bits of SHA-256 over the exact position key in hits and frequent totals. Each hit packs a move (15 bits, zero for an ending), result (2 bits) and ply into one integer. Each batch commits its hits, totals and cursor together. Keep the v1 file until the final v2 commit. A hash collision can mix counts, so show only moves legal on the queried board and check the full position again on replay.

### Public timing table

The same CC0 January prefix supplies fallback clock counts under separate clock filters. Its SHA-256 is `6420cf36861ef9b067e3e1af92126f3b9fef87931ef7425ec3aa91b723d6352d`. Use Python 3 and zstd. Omit `--write` to verify the existing table.

```sh
scratch="$(mktemp -d)" || exit 1
curl --fail --location --range 0-16777215 --max-filesize 16777216 \
    https://database.lichess.org/standard/lichess_db_standard_rated_2025-01.pgn.zst \
    -o "$scratch/lichess-prefix.zst"
python3 Scripts/validation/public_sparring_times.py "$scratch/lichess-prefix.zst" --write
```

Only aggregate counts ship. Observed charges can include server adjustments. The [held-out simulation](../Scripts/validation/sparring_timing.swift) splits by game and compares clock distributions with a fixed delay. It cannot validate playing strength.

### Syzygy

`bash Scripts/install-tablebases.sh` installs 290 WDL and DTZ files for 145 three- through five-piece material configurations from the [Lichess mirror](https://tablebase.lichess.ovh/tables/standard/). It can also take a local source folder. Ronald de Man permits redistribution of the generated files. The generator, upstream checksum catalog and linked probe have separate [terms](../THIRD_PARTY_NOTICES.md). Blunderstudy embeds names and digests. Verify the entire installation before switching `CURRENT` atomically. A failed probe cannot establish a win or draw.

```sh
base="$(bash Scripts/support-path.sh Syzygy)" || exit 1
python3 -B Scripts/validation/table_catalog.py "$base/$(cat "$base/CURRENT")" | cmp - ChessCore/tables.sha256
```

The [generator](../Scripts/validation/table_catalog.py) recreates the ordered manifest. Its SHA-256 `c2cef5fb96fa674312773a2ff575a5df20f327be33bc3969f162c423bfaa5a18` identifies saved evidence. Investigate any mismatch before changing pins. Allow 983,957,920 bytes plus overhead and up to 290 open table files. Exact grades depend on supported positions, legal history and draw rules. Larger endings use bounded engine estimates.
