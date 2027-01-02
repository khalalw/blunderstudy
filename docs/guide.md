# Blunderstudy player guide

[Download](../README.md#download) · [Build from source](../README.md#build-from-source) · [Import](#import-a-game-or-paste-a-position) · [Sync](#sync-completed-games) · [Chessnut](#practice-with-chessnut) · [Resources](#resources) · [Backups](#backup-and-restore)

| Shortcut | Open | Try this |
| --- | --- | --- |
| ⌘1 | [Today](#your-daily-session) | Start or resume daily practice. |
| ⌘2 | [Play](#play-online) | [Spar offline](#sparring), play an [ending](#offline-endgames) or play on Lichess. |
| ⌘3 | [Games](#review-a-game) | Replay a game and find a turning point. |
| ⌘4 | [Library](#study-notebook) | Annotate a lesson, prepare openings or search [reference games](#local-reference-games). |
| ⌘5 | [Progress](#explore-your-games) | Review first attempts, recall and later games separately. |
| ⌘6 | [Analyze](#free-analysis) | Set up a position and try variations. |
| ⌘7 | [Puzzles](#practice-by-skill) | Solve a mix or focus on one skill. |
| ⌘8 | [Choose practice](#choose-practice) | Revisit a mistake, train a skill or open saved reviews. |

Press **⌘K** to search commands, including **Training review**, **Insights**, **Repertoire**, **Endgame Lab** and **Saved reviews**. These commands also appear in **Navigate**. Select one with ↑ or ↓ and press Return. **⌘,** opens Settings. Use **⌘F** to find a setting.

## First session

On the welcome board, take the knight on d5 with either white pawn. Click the pawn and then d5, or drag it there. See what your choice allows, then choose **Try again** or **See the other line**. **Show me** (→) walks through the example. You can skip it at any time. The example runs offline and never enters practice history.

Choose **Add my games** (Return) to [import or paste a PGN](#import-a-game-or-paste-a-position). You can also [sync completed games](#sync-completed-games) by choosing **Chess.com** or **Lichess**, entering your own username and confirming sync. **Try a puzzle first** (P) starts a normal Today session with the included puzzles.

The daily update checkbox starts on. Change it with **⌘U**. Trying the example, opening the source picker or cancelling setup leaves the choice unsaved. Continuing with an import from the picker, connecting an account or starting a puzzle saves it. If you already have games, answer the update question on **Today** instead. No update request goes out before you choose. You can change [update settings](#app-updates) later.

1. Open **Today** and press **Return**. The [included Lichess puzzles](architecture.md#included-puzzles) work offline without an account, engine or game history. To try 12 short examples, choose **Practice options → Samples only** before starting.
2. Watch the opponent’s move if there is one. Your pieces stay at the bottom in practice and replay. Play as you would in a game. The source, theme and evaluation stay hidden until you answer.
3. Hold a piece to see legal moves. Dots mark quiet moves and shaded corners mark captures. By default, click the piece and destination or drag between them. You can [choose one method](#customize-the-board). For promotion, choose a piece or press **Q**, **R**, **B** or **N**. Escape cancels a selection or promotion.
4. Watch the piece you moved. A white ✓ in a green circle stays for 300 milliseconds before the opponent replies. On the final correct move it stays until you advance, even if you pause and resume. A white × in a red circle marks a miss for 300 milliseconds while the sidebar stays in place. The piece slides back and any captured piece reappears. With Reduce Motion on or replay speed set to **Off**, the board resets in one step.
5. Choose **Next**, press **⌘P** to pause or choose **End session**. Return on Today reopens a saved session or summary after a restart. The recap separates decisions from your games, due reviews, unfamiliar puzzles and saved lines. It shows a question based on a disclosed lesson when one is available, plus the next scheduled return if there is one. Choose **Replay** to revisit a position, or expand **Why these positions?** to see how it was picked.

### Read the feedback

At checkmate, a white `#` in a red circle marks the checkmated king. A crown in a green circle marks the winning king.

- **Good alternative** earns credit. In personal exercises, saved checks work offline. [Stockfish](#stockfish) can verify a new move. A sound alternative can end a combination early.
- **Miss** can mean you missed a win while keeping an advantage. **Lichess puzzles** require the published line or immediate checkmate. Explore alternatives in **Analyze from here**.
- **Ungraded** means there wasn’t enough evidence. The board skips the ✓ and ×. A sample may still show **One example**. After connecting Stockfish, try **Progress → Practice history → Check saved move**.

On a retry, **Hint** and **Show solution** sit together under the turn heading. Use the replay controls below them to revisit moves you’ve already seen. Return to your turn to play.

Choose **Show reply** to revisit your miss without revealing the solution. An arrow and a short explanation appear when there’s a clear reply. The app checks saved analysis, short forced mates and forced replies first. Lichess puzzles offer **Show reply** only when those checks find a reply. Otherwise the red × clears and you can try the same turn again. Other puzzles can ask local Stockfish for a reply if needed. Without a verified reply, you can still retry offline. Leave physical pieces in place during the preview. Press **Escape** or choose **Back to retry** to return.

<details>
<summary>See an example where two pawns can take the same knight</summary>

| 1. The × marks cxd5 as a miss | 2. The pawn and knight return |
| --- | --- |
| ![The white pawn from c4 has a red badge with a white × on d5.](images/practice-miss.png) | ![The pawn is back on c4, the knight is on d5 and Show reply is available.](images/practice-retry.png) |
| **3. Show reply explains the danger** | **4. The ✓ marks exd5 as correct** |
| ![Moving the c-pawn lets the rook take the knight on c1 with checkmate.](images/practice-reply.png) | ![Taking with the e-pawn instead keeps the c-file blocked.](images/practice-correct.png) |

</details>

After a miss, choose **Show solution**. The first line shows your result and the move you played. The explanation calls out checkmate first if your move allowed it. Use **Solution** and **Yours** to compare moves. If you found the solution and played a different move in the original game, **Your game** replays that move and the recorded reply. If the moves match, you’ll see just the move name. Use ← and → to step through the selected line. **Done** advances to the next decision or finishes the set.

Choose **More → Position details** to see the original game move when it differs, manage reviews, or flag a position. Choose **Practice similar positions** after solving or revealing a decision from your games. When there’s a match, play up to three shuffled positions from other games on screen. You may have played well in some of them. Solve each one or choose **Show solution** to see **Compare positions**. The two boards show what changed and what you played in each game. **Escape** takes you back one step.

The app looks through up to 60 other analyzed games with the same player, source, time control and rated status. It looks for checked examples of attacks, defenses, checks and quiet rook moves to open files. It skips scheduled boards and positions already in your session. The set records what you saw and leaves your score and review dates alone. On supported themes, **Try an unfamiliar position** draws a verified puzzle after the last decision. That first attempt counts separately.

A note can explain how a pawn blocks an attack, why taking an attacker allows mate, or which side gets a passed pawn by pushing first. When a pawn attacks a knight, the note can point out where the knight avoids a losing exchange. This checks captures on the landing square. Other threats may still matter.

When you choose **Analyze from here** in practice feedback, select one of your moves to see what the app can explain from the board alone. These notes work offline with **Show threats** turned off. If your move allows immediate checkmate, the app leaves the note out.

When available, **H** highlights a piece and counts as a miss immediately. **S** skips. A skipped review stays due, but an unfamiliar puzzle counts as seen. Press **R** to retry, **V** to reveal or **N** to advance. Retries keep your first result and review date.

The next scheduled review appears at the bottom. Select the players’ names to replay the source game from the original position. A hint alone keeps the game hidden. Hover over the link for the date, source and time control when available. Use ← and → to step through the moves, **Puzzle position** to jump back to the decision and **Escape** to return to feedback.

Choose **More → Add note…** to record a reflection or press **1–4** directly. Use **Edit note…** to change or clear it. Your grade and review date stay the same.

After solving or revealing a solution, choose **More → Play this out against Maia** to start a separate local game at the original decision. You can choose a level, switch sides or change opponents. **Back to feedback** or Escape closes setup. Finishing the game returns to the same feedback. Your practice result and review date stay the same.

After revealing the solution, choose **More → Try another move…** to try an alternative with local Stockfish. In a finished game report, choose **Try another move…** directly. At the end of a solved puzzle, you start at your first choice. Select any numbered move to jump to that turn. Leave Chessnut pieces in place and play on screen. Use **Compare** and **Your line** to inspect the replies. The dot beside the line name matches the reply arrow. Your own arrows keep their selected color. Choose **Back to feedback** to return. Your result and review date stay the same. The explanation follows the turn you select. If the move also works, the comparison says so.

![Compare a move with Show threats on. The explanation and pink reply arrow show how cxd5 allows Rxc1#. The threat list labels the capture Checkmate.](images/why-not-threats.png)

For a mistake from your game, **A common choice** offers Maia’s first pick when it differs from your move and the solution. Stockfish checks it. When you reveal a solution during a retry, choose **More → Analyze from here** to open the current position or **More → Position details → Original attempt** to revisit the first answer.

## Your daily session

**Start practice** uses your usual session length, initially ten minutes. Choose **5 minutes today** for a shorter session without changing that preference. **Practice options** sets the usual length and positions. Finish each position at your own pace. **Unlimited** can continue with unscored repeats. In **Practice options → Automatic**, choose whether to include scheduled study lines. Turning this off preserves review dates. Short endgame decisions can appear in daily practice. Full endings and their scheduled reviews live in **Play → Endgame Lab**.

A pause mark beside **Today** means you can **Resume practice**. A pause mark beside **Play** means you can **Resume endgame** in Endgame Lab. You can pause and finish each independently. **End session** and **End endgame** ask before closing an unfinished position. Saved answers stay in history. If an older daily session already contains a full ending, resume that turn from Today.

While a position is still in play, Progress hides examples that could give away an answer. Use the resume action there to return to your session or Endgame Lab. Opening names and opening search also stay hidden during practice. Click **Openings hidden during practice** above the Games list or **Opening hidden** in a report or analysis to resume or end practice there. The label applies to all games.

In automatic practice, Today checks for due reviews at the start and every time you choose **Next**. Eligible reviews come first, oldest due first. If you resume tomorrow, you keep your current position as long as its answer is still available. A position you answered earlier in the same session can return when its next review is due. A graded review leaves the due count even if you miss it.

In **Practice options → New positions**, **My games** favors your own decisions and study lines. **Variety** gives unfamiliar puzzles and personal positions equal space where possible. The choice lasts through a pause. If you have more than three reviews due, choose **Review up to three** on Today for a short session. Skips count toward the limit and stay due. Other review dates stay put.

With **Balanced**, once reviews are clear, roughly seven of ten new positions come from your games and any study lines you’ve included, when available. A large repertoire gets the same chance as a small one when a study position and a game position are equally suitable. Most game positions revisit mistakes and some revisit good moves. Other puzzles target skills you miss more often than usual or add variety. Short sessions can change the mix. When local Maia is available, Today favors mistakes where it ranks the solution highly at roughly your level. Harder positions stay in the pool.

When Today or **From my games** revisits a move you played well, Murphy 2 favors positions where players at your rating often go wrong. About one in three comparable choices keeps the usual random draw. Where no forecast is ready, practice picks as usual. The forecasts and [first-answer comparison](release.md#practice-comparison) stay on your Mac. They don’t affect grades or review dates.

The Today and Dock badges count all reviews eligible for automatic practice. The estimate on Today is for this session. When no reviews are due, Today can show the next scheduled return. Today shows new study positions separately. Click the counts to choose **New study positions** for first attempts or **Study reviews** for positions that have come back due. Your choice applies to the whole session, including follow-up moves. **Start practice** mixes eligible groups and starts with due reviews.

Full endings only show up for review inside **Play → Endgame Lab**. A review may wait if you’re clearly losing even with best play or another review uses the same board.

Verified personal misses normally return the next day. If you solve a game mistake within 48 hours of playing, importing or reviewing it, a new review can follow three days later. FSRS-6 adjusts subsequent intervals. Early practice and inconclusive checks leave dates alone. Use the bookmark menu to save, reschedule or remove a review.

## Practice by skill

In **Puzzles**, **Mix everything** draws from your games, Lichess and scanned collections. Press Return for **Start mix** or select a different mode. Return starts the selected mode when it’s available.

- In **By skill → Match options**, pick a source or enable **Multi-move only**. Choose **Hanging pieces** to take an opponent’s loose piece or **Attacked pieces** to save your own. **Next puzzle** keeps the filters.
- **Match my misses** checks your last 60 eligible games against people. It compares each skill with your other moves in similar games. A skill needs at least 10 chances, 4 misses across at least 3 games and a miss in your last 20 eligible games. A skill only gets priority if you miss it more often than usual and the difference is unlikely to be due to chance. Skills that cost you more win chance get priority. If none qualify, you get a varied mix.
- **Personal puzzles** offers sets of up to 3, 5 or 10 verified mistakes, one per game. Play through the opponent’s replies. One combination gets one result. Use **⌘←** to revisit the start and **⌘→** to return to your turn.
- **Mixed decisions → Practical** includes positions with several sound moves. **Precision** and personal puzzles start with one verified solution per turn. Use **Flag this position** to set questionable feedback aside.

While you review an answer, Blunderstudy can prepare the next position. Choose **Done** or press Return when you're ready. Preparation alone never counts a puzzle as seen. Today still checks how much time you have left. The opponent’s setup move starts sooner at Normal and Fast replay speeds. Choose **Off** in **Settings → Board** to go straight to your move.

### Add Lichess puzzles

First attempts adjust difficulty within the range in **Settings → Training**. Widen it to use more of the 1,966 included puzzles. For more, download the database from **Settings → Resources → Lichess puzzles**.

In **Puzzles → By skill → Puzzle sources → Import or resume**, select the downloaded `.csv.zst` file or a plain `.csv`. Compressed imports need temporary disk space for the expanded CSV, up to 4 GiB. Resume with the same export and range in either format. Reimport after widening the range. The app checks that the published moves are legal. Import, practice and **Show reply** work offline without Stockfish. Choose **Settings → Training → Target per skill** to set how many puzzles Stockfish should prepare. Choose **Custom** to adjust each target with the arrow keys. Turning preparation off keeps saved puzzles available.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/reserve-settings-dark-after.png">
  <img src="images/reserve-settings-light-after.png" alt="Automatic puzzle preparation with a target of ten puzzles per skill." width="500">
</picture>

## Choose practice

Press **⌘8** or choose **Practice something else…** on Today between sessions. **My mistakes** offers personal decisions and **Punish my mistakes**. **Train a skill** opens Puzzles, Calculation or Coordinates. **Saved reviews** lets you practice bookmarks early. The **Endgame Lab** shortcut opens Play.

- In **Saved reviews**, expand **waiting for a confirmed answer** to see which positions still need analysis or had an inconclusive result. **Open in game** takes you to the saved position. To remove it, open its due date menu and choose **Remove from reviews**. Waiting positions keep their dates and stay out of practice and the due count until an answer is confirmed.
- **Punish my mistakes** asks you to find your opponent’s reply or prevent your mistake a turn earlier. If you play both sides together, the second board is guided and unscored. Choose **Compare both sides** afterward.
- **Calculation** lets you keep up to three candidates. Enter your move and the reply, then continue up to three or five half-moves. Play both sides on **Board** or type notation in **Visualize** with the board fixed or hidden. Press **⌘Return** to commit. Finish checks in **Progress → Practice history → Thinking history**.
- **Coordinates** offers 12 prompts or unlimited practice. **Mixed** combines three square finds with nine moves. Try **Squares**, **Moves** or **Trace** separately. In Trace, moving two squares right and one up from c3 reaches e4 with White below or a2 with Black below. The speaker repeats a prompt. Hold Option to peek at labels. Correct misses to advance. Quitting discards the round.

### Offline endgames

Choose **Play → Endgame Lab** to convert a win or hold a draw. Play opens on Sparring the first time and remembers your last tab. [Syzygy](#syzygy-endgames) gives exact results in supported endings with up to five pieces, counting both kings. Larger supported endings use local Stockfish estimates.

When the board says **White to move** or **Black to move**, Start opens the displayed position. **Example position** marks a sample diagram while your next ending is hidden or unavailable. Previewing an ending leaves your attempt and review date untouched.

Pause an ending to let puzzle preparation resume or to practice something else. The starting position and the position you paused stay reserved. You can still use **Show threats** after answering unrelated puzzles. Opening names and game review analysis stay hidden until you finish the ending.

1. Choose an opponent strength. This controls the defense. Use **Positions…** to pick a particular starting position. **Play** continues automatically. **Coach** pauses after checked moves. **Compare** shows an alternative and Return continues from your move.
2. A verified loss of the objective stops play. Press ← to see the position before the slip. **Retry decision** is unscored. **⌘P** pauses the game. Choose **Play → Endgame Lab → Resume endgame** to continue.
3. You can play while the app checks the position. **Hint** appears when a move is verified. A first verified miss or hint schedules a review in 24 hours. Choose **Review due ending** to update it. Later exercises can vary the defense. Check conversions, holds and assisted attempts in **Progress → Practice history → Endgames**.

Under **Positions… → Add study**, paste a six-field FEN diagram or open one completed PGN game. Set **Start after** to zero for FEN or the number of half-moves to replay for PGN. Add a title, then **Verify and save**. If draw history is missing, use a PGN starting earlier. You can also **Save to Endgame Lab** on your turn in Games.

For an unscored game choose **Set up…**. Set **To move** and **Play as** independently. Local Stockfish supplies the replies.

## Import a game or paste a position

Use finished standard games and independent study only. Never use analysis or practice during an active human game.

1. On **Games** or an empty **Today**, choose **Add games → Import a file** or press **⌘O** for a PGN or saved Chess.com monthly JSON archive, up to 16 MiB per file. Drop multiple PGNs on the window to review each separately. **Cancel** stops the current check without saving that file. Files you already imported stay in your library.
2. Check the new games, duplicates and issues. For one PGN game, select your name and color. For a batch, select your player name or choose **Same color in every game** for PGNs. Confirm your side before saving. Unfinished games, inconsistent results and illegal main lines are rejected.
3. Leave **Analyze imported games** checked for background Stockfish analysis of both sides. Choose **Import**. You can replay a game immediately. Today shows the remaining queue and tells you when a position from your games is ready. You can practice included puzzles in the meantime. Today and other practice modes with hints can offer a decision as soon as Stockfish confirms a best move for that position, even while it checks the rest of the game. Reviews waiting for confirmation keep their original dates.

In a Mac app that supports text services, select the PGN of a completed game and choose **Services → Review PGN in Blunderstudy**. You’ll review the selection and choose your side before importing. The service accepts up to 16 MiB of text. Links inside the selection stay offline.

Press **⌘V** outside a text field on a main page. PGN opens import. FEN opens **Set position**. Both work offline. For a Lichess link, **Fetch game** sends only the public game ID to Lichess without signing in. Confirm import separately. Chess.com links show instructions only.

### Sync completed games

Choose **Games → Add games → Manage accounts** or open **Settings → Accounts**. Choose **Add username** beside a site. **Save offline** remembers a name for file imports. **Connect and sync** sends your username to the provider’s public API without a password. On either site, confirm the account is yours and opt in to automatic sync while Blunderstudy is open.

The first sync covers 90 days. Active accounts refresh about every 12 hours while the app is open. Use **Add games → Sync now** to refresh connected, unpaused accounts. Use a username’s **…** menu to refresh, import all history, pause or disconnect. Only rated rapid and blitz games from sync enter automatic practice. File-only imports have no such restriction. You can manually schedule other formats.

Disconnecting keeps your games. **Remove account and games…** deletes games unique to that account, including analyses, linked studies, notes, attempts and reviews. Independent imports and games synced through other accounts remain.

## Review a game

In **Games**, search by player, date, result, time control or [opening name or ECO code](architecture.md#opening-names). Use ← and → to replay. **Analyze game** queues both players’ moves. For a previously analyzed game, **Analyze missing moves** fills the gaps. Older paused games finish the checks originally requested when you resume them. Pause one game or the whole queue. Removing a game from the queue keeps completed checks.

Switch on **Engine** above the move list to see live Stockfish suggestions as you step through a game. Select a suggestion to play its first move, or play a different move on the board to start a temporary variation and switch the engine on. Playing the next recorded move advances the replay. Click **Stockfish** to hide or show suggestions. The search continues and the optional evaluation bar keeps updating. Use **Engine settings** to change search settings.

Variations appear under the turn where they start. Click any move to revisit it. Use the **Back to fork** icon below the board (⌘←) or Escape to return to the position where you left the game. From there, → follows the recorded move.

If you turn **Engine** off, you can keep trying moves and stepping through lines without restarting the search. It stays off until you turn it back on or leave the review. In a new review, trying a different move starts the engine again. Your temporary lines last until you leave the review. Your PGN, report and puzzle grades stay unchanged.

On a variation, choose **Save line to Studies** to keep the whole line shown in the move list, including the moves ahead of you. The study starts where you left the recorded game and opens at the position you’re viewing. Saving another line from the same game and move adds it to that study alongside your notes and other lines. **Back to game** returns to your variation. Saving leaves review dates unchanged.

For a line you want to remember, choose **Schedule this line** under the move list. This saves the same variation and adds your moves to study reviews in one step. Include at least one move for your side. If a response changes, you can cancel or replace it and restart recall for that position. Unchanged responses keep their dates. Study reviews test recall of the moves you saved.

A study holds up to 511 moves across all branches and 128 half-moves per line. If the line won’t fit, the study stays unchanged.

Choose **Analyze all missing moves** in **Games** to fill gaps across your whole library, even with search or filters active. The confirmation counts only additional work. It can add opponent moves to running player-only requests. Paused games and active reports are skipped. No reimport is needed.

The Games analysis bar shows the current phase and remaining games and moves, including paused work. Active counts show which computers are working on game checks. For large queues, Stockfish checks both sides of the ten newest queued games first. It then checks your moves in the remaining games before returning to your opponents’ moves. Pausing and resuming keeps the same order.

Personal puzzle checks wait for the ten newest queued games, reports and manual move checks. After the newest ten, one slot on your Mac can prepare puzzles from fully checked games while the remaining slots keep analyzing. You can still play saved puzzles. If you paused puzzle checks yourself, they stay paused until you choose **Resume**.

If an unanswered practice turn still needs an older evaluation, the queue skips that move and works on the others. It picks the move up again when the answer is graded.

Open **Game report**. Its count is the number of **Key moments** for both sides. **Practice this game** counts only your eligible decisions, up to three. Each row shows the move’s label, such as **Blunder**, or **Mistake** if there’s no label. A move with no agreed score still appears in the list and leaves a gap in the graph.

**Missed win** means both checks found a winning advantage that slipped to an equal or worse position. This is an engine estimate. **Missed mate** identifies a missed checkmate. **Missed draw** needs a concrete drawing resource, such as a legal draw claim or a tablebase result. A broader **Missed opportunity** can mean you could have punished an earlier mistake. These descriptions leave your practice grades unchanged.

Select a move by either side to read what it did. In the move list or report, select **Played** to replay the game move followed by Stockfish’s suggested continuation. If the reply differed, **In the game** shows the two recorded moves. **Best** starts with the engine’s alternative. If the move was best, the two lines share a row and **Next best** may be available. Use ← and → to step through the line and **Back to game** or Escape to return to the selected move. Your pieces stay at the bottom. The evaluations beside Stockfish lines in Games and Analyze are from White’s perspective. The report graph shows your expected score.

Choose **Check** or **Recheck** in the move list for a fresh local comparison of that move. Only your own moves count toward personal practice and statistics.

A comment can name a better move even when the move you played stays out of **Key moments**. For example, “Qe2+ was better, but you’re still winning.” For an inaccuracy, the comment can name a slightly better move. Hover over the text for numbers and engine details. Even without a complete search, comments can point out a mate threat, a pin, a change in the center or a rook taking an open file. A pin alone doesn’t mean a piece is lost. Reading the commentary never starts a search.

After **7.b4**, for example, **7…Bb6** gets “Moves the bishop away from the b4 pawn.” [See the position](images/review-bb6-after.png).

Capture notes name the piece taken before explaining a follow-up. Quiet moves can guard a fork square, add a defender, free a bishop or bring the rooks together. A gain needs a line that shows what happens after the reply.

For example, **Rd2** can clear d1 for the rook on e1. If the front rook can attack the pawn on d6 both now and after doubling, the note names that pawn. When **Red1** doubles the rooks, the note names d6 only if the file is half-open and the front rook can still legally take the pawn. Otherwise it names the file.

A move can uncover a second attack on a piece that was already under pressure. For a discovered check, the note can name the piece whose line opened. For a double check, it can name both checkers and explain why the king must move.

In practice and game review, **f4** might attack a pawn on e5 and give the king room on f2. If a rook pins that pawn to its king, the note can explain why it can’t take on f4. When the displayed line shows **fxe5** next, the note can also show the capture and any immediate recapture. The escape square is a fallback when there’s no more specific idea.

In practice and game review, a note can explain what a quiet pawn move prevents. For example, **h3** can prepare **Nf3** when White could answer a pin by **…Bg4** with **hxg4**. If there’s no more specific explanation, the note can show how **h3** keeps a knight from settling on g4.

A pawn move can leave neighboring pawns isolated, open a line near the king or give the king an escape square. The note describes the change separately from the grade. When both saved lines show a check through a vacated pawn square, the note can show how the better move keeps that line closed.

In the opening, a note can explain why a piece comes out, how the queen can be chased or which pieces are still at home. The same position and move can bring up the same plan through a different move order. “This leaves the openings the app knows” describes the limits of the local collection. The move can still be good. Opening names stay hidden during practice.

On a successful move, a comment can show how a fork pays off, what a sacrifice makes possible or how the king is trapped. “In the game” describes the recorded moves. A line from analysis may have a different reply.

For a mistake, the app explains the tactic or trade when the saved lines agree. An even trade alone doesn’t explain a mistake. A net material cost requires a settled trade in both saved lines. If the cause is unclear, you may see a reply both searches found and the better move. The reply is a possibility, even when your opponent played something else. A move can have a comment even when its score is missing from the graph. Disputed moves have no commentary. In endgames, notes can show opposition, a blockade, the promotion square or whether a king can catch a pawn advancing straight ahead. The tablebase result takes precedence. When the table confirms a change of result, Game report can show which move would have kept the win or draw. The original report stays hidden during practice.

Some older mistakes have scores but lack the earlier lines. With Stockfish connected, Blunderstudy checks each affected move once, using the same worker permissions as for new games. This runs in the background and pauses during play and practice. A new result can remove a mistake from the count. Move badges still reflect the original analysis. Past answers and review dates stay saved. If the searches disagree on the best move, the app leaves the lines unpaired.

Games queued for both sides get a report automatically. The dashed graph shows a quick estimate while Stockfish checks the biggest changes first. Only completed comparisons can count as mistakes or supply practice. You can also use **Build report** or **Complete report** to check both sides. Select a turning point and compare **Played** and **Best**. **Decisions → Narrow** can show a difficult choice you got right. Select a turn to compare moves, then press Escape to return to **All decisions**. **Time use** needs recorded clocks.

The report graph uses your perspective. Scores in the move list, live analysis and Analyze use White’s perspective. Positive scores favor White. **−M3** means Black can force mate in three.

Select **Opening**, **Middlegame** or **Endgame** below the graph to jump to the first position of that phase. The move list also shows the current phase. Blunderstudy estimates when the opening ends from development, exchanges and how closely the two sides’ pieces mix. The endgame starts when six or fewer queens, rooks, bishops and knights remain across both sides, unless both players still have a queen and two rooks each. In that case, the middlegame continues until one of those pieces is captured. Only phases reached in the game appear. A move that starts the middlegame still counts as an opening decision because you chose it in the opening.

Choose **Practice this game** to try up to three decisions from the game in a shuffled set. It can include moves you got right. Blunderstudy skips neighboring decisions, disputed positions and reviews due later. Your answers count as practice. **Done** returns to the selected move. If you pause, resume on Today.

When the checks on both sides of a mistake agree that your opponent missed the reply, the move list and report flag it. Choose **Punish my mistakes** on an eligible move to find the reply from your opponent’s side. **Compare both sides** shows the reply, the move that would have prevented it and what happened in the game.

**Learn from mistakes** replays your mistakes with paired saved lines and skips positions unsuitable for study, such as games already lost before the move. Use **Retry blind** on any of your mistakes with paired lines, including those skipped positions. Both hide the report while you play and check your answer as Today does. The app records that you saw the position, leaving grades and dates unchanged. Add your own explanation under **What happened?**

Use the circular arrow to recheck a move. If a report is running for that game, finish or cancel it first. You can start a new check immediately after cancelling a check or report. It starts once the previous work stops. If Low Power Mode pauses worker analysis during a manual check, the Mac finishes that check. Reports wait for analysis to resume.

### Free analysis

**Show threats** remembers your choice across Analyze, game reports, **Try another move…** and practice feedback. In practice, open **More** for threats, analysis and sparring when your answer is accepted or you choose **Show solution**. If threats are on, you can inspect pieces with the menu closed. **Try again** hides threats and piece inspection until you solve the retry or reveal the solution. You can still open **Analyze from here** to explore a miss.

Arrows and rings appear together once the pieces settle. A rose ring with a dot marks a new threat. A plain gold ring marks an existing one. For en passant, the ring marks the pawn that can be taken and the arrow points to the empty landing square.

The list shows up to three threats. **Checkmate** comes first, even when the move takes nothing. The arrow points to the mating square and the ring marks the king. If a side can mate in one, its material gains stay hidden. A note tells you when a threat assumes it’s the other side’s turn. If the player to move is in check, only their legal replies count.

![After 1.e4 e5 2.Qh5 Nc6 3.Bc4, White threatens Qxf7#. The arrow points from h5 to f7 and a ring marks Black’s king on e8.](images/scholars-mate.png)

The app can spot mate in one offline. For material gains, new threats come first. Offline estimates count trades on the capture square only. Stockfish checks captures when you pause on a position and reuses recent checks until you change or disconnect the engine. Look under **Looks free, but isn't** for a reply that refutes a capture.

Click a piece to inspect attackers, defenders and pins. On a board where you can play moves, drag to move while threats are on. With **Click only**, use clicks to move and the **Inspect a piece** menu to inspect. Orange and mint badges also mark pieces that can join the exchange from behind a friendly attacker or defender. The sidebar names the piece in front. If a comparison, puzzle solution or your own drawing already shows an arrow, the rings and sidebar still show threats. You can draw and clear arrows with threats on.

Click the **Analyze** icon at the top right or press **⌘6** to play either side. Use **Set position…** to place pieces, right-click to erase and check the turn, castling rights, en passant and counters. **Analyze** replaces temporary lines. **Cancel** preserves them.

Use the controls below the board or press ← and → to step through moves. Step back and try another reply. **End** takes you to the last move of the recorded game or, in free analysis, your latest line. The list pairs White and Black moves by turn. Alternate lines appear below the turn where they start. Click any move to jump to it, or select a Stockfish line above the list to try its first move. Click **Stockfish** to hide suggestions while the evaluation keeps updating. Use the sliders to change the search settings.

On Today’s latest game, play the recorded move to step forward. Play a different move to open [game review](#review-a-game) with your move already on the board. **Back to Today** returns to the position you left. **Review** opens the recorded game at the current position. While practice hides opening names and analysis, you can only play the recorded next move.

In a reference game, playing a different move opens a separate analysis board with the game history. Escape closes that board and discards its temporary lines. After solving a puzzle, play a reply or choose **Analyze from here** to explore from the moves already shown. The board stays in place and the move controls appear in the side panel. Press Escape to return to feedback.

## Study notebook

Use **Library → Studies → New study** to set up a diagram, import FEN or annotated PGN, or copy a Chessnut position. Choose **Save study…** and enter a title. Use **Collection** for a book and **Reference** for a chapter or page. Search by title, concept, tag, material or FEN. End paused practice if a related study is hidden.

Choose **Study** at a move in Games to keep a link to that game. Deleting the game also deletes linked studies. Play both sides, step back with **⌘←** and try another move to branch. Notes follow that exact move order. **Lines** helps you navigate transpositions.

Under **Train**, try **Tactical puzzle** or **Practical decision**. Local Stockfish or Syzygy checks the position independently of your notes and variations. **Reveal line** is ungraded. These checks leave review dates alone.

### Share annotated games

Use **Studies → PGN → Import games as studies** to preview a UTF-8 file or pasted PGN. Select records to keep. Independent analysis can end with `*`. A file accepts up to 256 records and 16 MiB, with 1 MiB per record. Each study allows 511 moves across all branches and 128 half-moves per line.

In **Files**, edit annotations and headers or choose **Export PGN**. Preview the file and check permission before sharing. **Moves only** omits names but a game may still be recognizable. **Analysis with notes** includes comments. **Edited PGN** includes headers. **Original PGN** preserves the untouched source, including private fields. Export saves a local file.

Use **Merge PGN** in the destination study to add returned branches and annotations while preserving branch order and headers. Check the game carefully. Unrelated analyses can start on the same board.

### Repertoire

Open **Library → Repertoire → New opening** or assign a side under **Lines** in a study. Choose **Train this line**, select your side and pick a line, branches or the whole chapter. **Rehearse** is unscored. **Schedule reviews** adds selected replies to Today. Any eligible saved reply counts for recall. A different move can be good chess and still miss the recall prompt. Removing branches can restart or remove affected reviews.

When starting a new line, Today gives each eligible chapter an equal chance and starts with the first available new position on a branch. If you skip that position, you can still practice later moves in the same session.

In Today, play up to five of your moves in a row. After a correct move, Blunderstudy can play an opponent reply from your saved branches if time remains. The reply can vary each time. In **Start practice**, a new move can lead to another new move or a due review. After a review, the line continues only if the next position is also due. Otherwise the line ends and **Next** checks for waiting reviews before introducing any new moves.

If you leave the saved line or reveal the answer, feedback shows the chapter, recent moves and numbered **Saved** replies, even when the review started mid-line. A hint highlights only the piece to move. Play a move or choose **Show answer** to see the line. A move after a hint appears as a retry. Expand **Earlier moves** for notes from this run, or choose **Open study** to return to the position.

Each position counts separately. It stays new until your first graded attempt sets its review date. A miss, hint or reveal ends the line and brings that position back tomorrow. Earlier correct answers keep their credit. **Retry** (R) lets you try the last position again without changing the result. **Skip position** (S) keeps a new position new and a due review due.

To extend a chapter, open **Lines → Short branches** below the line map. It lists unfinished positions with fewer than three of your moves since the last split, shortest first. If another move order in the same chapter already continues from that position, the list skips it. Choose a line to jump to its end and play the follow-up on the board. Use **Train this line → Whole chapter → Schedule reviews** to include the new moves. Unchanged replies keep their dates.

In **Library → Repertoire**, click the trash button beside a chapter. Choose **Remove from Repertoire** to keep the study, notes and scheduled line reviews. To add the saved study back, open it in **Studies** and choose **White** or **Black** under **Lines → Repertoire**. **Delete Study** deletes the chapter from both lists along with its notes and scheduled line reviews.

For openings you actually face, use **Progress → Openings**. When you play a move from your games, the board updates immediately. You can choose the next reply once the game list refreshes. The game list shows a grade for your moves when available. For your opponent’s moves it shows the game result.

Choose a side and open **Repertoire**. You can also open it from an opening in **Insights** for the same color, game group and period. **Review my biggest gap** picks an eligible position outside your saved lines. Each game counts once per position and a verified miss adds the weight of two more games. Play a response and **Save** it. **Drill due** checks that exact move on a separate schedule. If at least two games with this position have a verified miss in your first three decisions after the opening, follow the link to review an example.

In a completed game, jump to the first departure in the first ten moves. **Different from preparation** means you played another move. The record cannot tell whether you forgot the line. **Reply outside preparation** means there is no response saved here. Both use your current repertoire, including chapter branches and other move orders. A **Verified miss** requires separate evidence. Choose **Try another response** to return to the position before that move. To practice a response, select your move or try a variation from that decision and choose **Save … to repertoire**. Existing responses stay intact. Use **Beyond preparation** to continue after a saved response.

### Beyond preparation

With local Stockfish, choose **Train → Beyond preparation** in a chapter where a branch ends with your move. You can also start from **Progress → Openings → Repertoire → Prepared**. Respond to an unfamiliar continuation from a completed game. The app checks your choice before showing the game example. **Another reply** looks for a different position. Seen boards and first answers remain recorded even after deleting a chapter or game. Recall dates stay unchanged.

## Local reference games

Choose **Library → Reference games → Add collection**. Import PGNs offline or download a collection from Lichess. Reference games stay separate from personal results. The club rapid sample covers limited ratings and dates.

- **Position** matches pieces, turn, castling rights and legal en passant captures. **Build index** or **Resume index** expands coverage. Partial counts reflect only indexed games. Large collections may need hours and several gigabytes. To switch to the smaller index, choose **Build index**. The old index stays on disk until the new one finishes.
- **Pattern** works without an index. Mark required pieces or empty squares and leave the rest unrestricted. Try **Isolated queen’s pawn → White**, then require a white pawn on d4. Open a match and choose **Save to Studies**.
- In **Puzzles**, choose **Scan game** or **Scan page** for local Stockfish checks. During game analysis, **Match my misses** searches saved puzzles only. Keep the scan open and it resumes automatically after a game check or sync finishes. Choosing **Pause** stops it until you request another scan. **Practice up to 5** uses separate reviews. Removing a collection discards its index. Reconnect the same source to restore linked exercises.

### Online opening explorer

In **Reference games → Position**, start with **Local** or choose **Masters**, **Lichess** or **Player**. **Sign in to explorer** uses a separate Lichess login without OAuth scopes. Only **Look up position** shares the position and filters with Lichess. Player also shares the username you enter. A distinctive position can identify a game. Studies and local-only games stay in local search. Popularity has no effect on grades.

## Explore your games

- **Dashboard** filters results and analysis coverage by player, source and period. **Queue** here and in **Attacked pieces** checks only your remaining moves. It skips games already checked, queued or paused. To fill in opponents’ moves, choose **Analyze missing moves** in **Games**. **Attacked pieces → Full report** compares successful defenses and pieces left exposed. An opponent may have missed the capture. Inspect the reply and **Estimate details**. Dispute a finding to exclude it from automatic practice and counts.
- **Skills** groups graded decisions by themes that can overlap. A recurring theme needs at least 10 distinct graded positions and misses in 3 or more games. You must miss more often than on your other graded decisions in the selected games, and the gap must be unlikely to occur by chance. The app accounts for how many themes it checked, including ones you never missed.
  - Choose **Endgame** to see the pieces on the board before each of your moves. If you’re viewing a suggested review, choose **Show full group** first. A queen trade can take you from a heavy-piece ending into a rook ending. The move that completes the trade counts in the first group. Each move counts once. The same game can appear in several rows.
  - **Pawn** endings have only kings and pawns. **Rook** and **Queen** endings have only that kind of piece besides kings and any pawns. **Minor-piece** endings have bishops, knights or both. **Heavy-piece** endings have both queens and rooks on the board, even a queen against a rook. **Mixed-material** endings combine a bishop or knight with a rook or queen.
  - Select a type to see your moves. The rate is the share of graded choices that were sound. It needs 10 graded choices across 3 games for that type. **Misses only** narrows the moves and practice options while keeping the totals visible.
  - Choose **Play out a win** to open a winning position from this selection in [Endgame Lab](#offline-endgames). Play from your turn and try to convert the win, even if you drew or lost the original game. Blunderstudy checks the position again with local tables or, for larger supported endings, a fresh Stockfish estimate. If it can’t verify a win, try a different selection. The Lab accepts up to 20 points of material across both sides, counting pawns and excluding kings. **Practice** lets you work on individual moves.

  ![Endgame skills in a sample library with Rook selected. The table shows 28 sound moves in 42 graded choices, with actions to practice moves or play out a win.](images/endgames-skills-light.png)

- Use **Recurring decisions** to inspect examples. Choose **Compare with saved best** to look for **Practice similar positions**. If no theme has 10 graded positions, you’ll see “Not enough analyzed games yet.” If a theme reaches 10 but none qualify, you’ll see “Nothing stands out from your usual mistakes.” In either case, you can still **Explore decisions** and filter by **Misses only**.
- **Today** checks for misses in newer games before giving a pattern priority. If nothing qualifies, Today keeps its usual mix and hides **This week’s habit**.
- **Insights → Time** shows how often you missed a move by **Time left** before the move or **Time spent** on it. Choose a game group, period, color and phase. Select a time range to see the graded choices, then select a move to open it in the original game. For games starting with more than 5 minutes per player, **Time left** separates 5 minutes or more from 2 to under 5 minutes. Each percentage needs at least 10 graded choices across 3 games. Forced moves are excluded. Time spent accounts for increments and can include server adjustments. A higher miss rate with little time left doesn’t tell you what caused the mistakes.
- **Insights → Conversion** shows how often you won from a winning position, drew or won from a losing position, or regained a winning position. Each row counts a game once. Select a game to see the position before the move. With **Endgame** selected, choose **Won from a winning position** and **Play out a win** to try one in the Lab.
  - **Regained a winning position** starts with a confirmed win. Your advantage can shrink over several moves. The phase and clock filters use the first move with a choice that gave up the last of your edge, leaving you equal or worse. Select **Regained** to see where you were winning again.
  - Both engine checks must agree on a win again, or a local endgame table must verify it. Two scores below winning count as not winning even when they differ. If a later turn could have been winning but no recovery is confirmed, the game is marked **Unknown**. The final game result alone cannot establish a recovery.
  - Rates need 10 games with known outcomes. The recovery rate excludes unknown games. If more than 20% of the games in that row are unknown, only the counts appear.
- **Insights → Tactics** compares your replies to your opponent’s mistakes with their replies to yours. Choose **Your replies** or **Their replies** and open a move pair to see the position after the mistake. Phase and time left always use your turn.
  - Both searches must find a gain of more than 10 percentage points in win chance. If either finds 10 or less, **No real chance** appears beside the moves. These cases stay out of the rates and the unclear count.
  - Choose **Unpunished only** to see replies that kept at most 3 points of the gain in both searches. These are your escapes under **Their replies**. A sound reply counts as **Fully punished** if it kept more than 10 points in both searches or came within 3 points of the best reply in both. Other graded replies that kept more than 3 points in both count as **Partly punished**. Split or missing grades stay unclear.
  - **Opportunity cost** averages the win chance you gave up on your measured replies, in percentage points (pp). It includes replies that lost nothing. Reviews from a Mac and a worker can count together when the Stockfish version, profile and search budgets match. Two older reviews can still count toward rates using their original scores. Older scores and exact table outcomes contribute no point estimate. A mix of older and current reviews is unclear.
  - Rates and averages need 10 graded or measured replies across 3 games, with at most 20% unclear. Forced and absent replies do not count. For missing analysis, use **Build report** or **Complete report** in Games.
- **Insights → Opening stats** compares opening families separately for White and Black. Select a row, even the current one, to jump to its details. **Explore line** opens a line from a matching game in your local opening explorer. Other games in the family may have taken different paths.
  - **White total** and **Black total** combine the selected games you played as each color. Choose a total to review games, inspect recurring misses or start practice across opening families. **Explore line** is available when you select a specific opening.
  - **Score** gives one point for a win and half for a draw. Games that ended in the opening or lack a confirmed evaluation still count toward your score.
  - **Better** and **Worse** show how often you or your opponent had an edge in the first position after the opening. The details also count **Equal** positions. Current reviews use a half-pawn threshold and older reviews use their saved score bands. Both searches must agree on whether you were better. The deeper search settles a split between equal and worse.
  - If your opponent ended the opening and their move lacks a usable review, Blunderstudy can use the best move’s evaluation from your next turn. That measures the same position, before you made your choice. Select a game to see where it left the opening or its final position if it ended in the opening.
  - **Misses** counts mistakes among your graded opening choices. If you made the same mistake in the same position and color in at least three games, each affected opening shows the total across those games. Select the miss to review an example from the current opening just before the mistake.
  - For games from the standard start, Blunderstudy uses the last opening name it recognizes through the move that ended the opening. Score needs 10 results. Better and Worse need 10 confirmed positions. Miss rates need at least 10 graded choices across 3 games.
- **Insights → Compare → Two samples** starts with the last 30 days in A and the prior 30 days in B. Both include all colors, openings, phases and clock ranges from the selected game group. Change either period or filter to ask a different question. Undated games appear only in All time.
  - Filter opponents by how their rating compared with yours in each game. **Similar rating** includes opponents up to 100 points above or below you. **Unknown rating** includes games where either rating is missing or invalid. Individual ratings stay hidden.
  - For move measures, choose a phase, time left and material balance before your decision. A pawn counts 1, a knight or bishop 3, a rook 5 and a queen 9. You can be ahead in material and still be losing. **Conversion** uses the first winning position and **Fully punished replies** uses the board before your reply.
  - Choose **Endgame** in either sample or in **Trends** to filter by ending type. For example, compare rook endings over the last 30 days with the previous 30 days. The type always uses the pieces present before your move, even if you can immediately recapture. Choose **Play out a win** to try converting a winning position from the selected sample or period.
  - If your opponent just captured and you can take back on the same square, **Compare** and **Trends** count material after the exchange settles, even if you played something else. After 1.e4 d5 2.exd5, Black can play 2…Qxd5, so material is even. If a pawn took your knight and you can win back only the pawn, you’re still two points behind. If there’s no recapture or the exchange can’t be resolved, the filter uses the pieces on the board.
  - **Game score** uses whole games, so phase, ending type, time left and material don’t apply. Check how many games overlap before interpreting a difference. Select A or B to inspect its examples, then choose a move to open game review.
  - **Miss rate** uses graded choices. **Win chances lost** averages the smaller loss in percentage points from two searches, including zero losses. It needs saved win chances. Both measures need 10 choices across 3 games. **Conversion** and **Fully punished replies** use the same rules as the Conversion and Tactics reports.
  - **Gap** is B minus A, in percentage points (pp). If A shows 6% misses and B shows 8%, the gap is +2 pp. With the default dates that means you missed less often in the recent period.
  - The **95% range** comes from drawing whole games 2,000 times. A shared game counts on both sides whenever it’s drawn. If the range includes zero, you’ll see **Could be chance**. Otherwise, you’ll see **Likely a real difference**. Different opponents or positions can also explain a gap. The range alone can’t tell you whether practice helped.
  - You’ll see **Too few games to tell** if either side has fewer than 20 games contributing to the measure or is at 0% or 100%. Hidden values have no gap. Compare flags identical samples, including when **Game score** ignores phase, ending type, time left and material.
- **Insights → Compare → Trends** plots the same measures for the last six calendar months or twelve weeks, including the current partial period. Choose a week or month to see its counts and review individual games or decisions. Undated games are excluded.
  - **Games** counts the games contributing to each value. A dash means the period didn’t meet the measure’s requirements. You can still select it to inspect the available examples.
  - The vertical lines show a 95% range for each value. They use 2,000 draws of whole games and need at least 20 contributing games and a value above 0 and below 100. To check a difference between two periods, use **Two samples**. A trend alone can’t tell you what caused the change.
- **Insights → Compare → Game flow** follows games by opening and color. **Left better** shows how often you had an edge when the opening ended. **Won from better** counts wins in just those games. An edge can be smaller than a winning advantage. **Middle misses** covers all graded middlegame choices in that opening.
  - Choose **White total**, **Black total** or a specific opening family. In **Games**, select a move to review the phase transition. **Endgame entry** filters the list by ending type or by whether either player had a queen on the first endgame board. Later trades and promotions don’t change that group. **Won from a better endgame** counts wins in games where you entered with a confirmed edge. The percentage appears from 10 such games. The overview above still covers the whole opening.
  - **Better, no win** shows just the draws and losses from a confirmed opening edge. For example, if you left the opening better in 40 games and won 22, this list contains the other 18. The four counts add up to that total.
    - **Middlegame** and **Endgame** show the first move with a choice that left you equal or worse. A move that starts the endgame still counts as a middlegame choice. Select the move to review the position before it.
    - With endgame tables installed, Game flow rechecks the result of your move. A winning move keeps the edge, even if the capture first brought the position within table coverage. **Win → Draw** or **Win → Loss** means the tables also confirmed a win before your move or after the best alternative. A forced move can’t count as a miss.
    - **Held** means you kept the edge through every later turn you played. **Unknown** means the report couldn’t follow the edge continuously, including when you had no later turn. Select either kind of game to revisit the opening exit.
    - Choose **Misses only** to narrow the list and **Practice** to confirmed misses in the selected group. The counts still cover all games in each group.
  - **Lost edges** searches all games for the first observed middlegame move that gave up an edge, even if you gained it later or went on to win. Choose **Misses only** to focus on graded mistakes. **Middlegame choices** includes both sound moves and misses.
  - Engine evaluations compare the best move with your move from your perspective. Older reviews show the change in words. A small shift such as +0.51 to +0.49 can lose the edge and still be sound. The clock shows your time before the move. Neither the change nor the clock explains the final result on its own.
- **Practice from Insights** starts a shuffled set of up to five positions from your selection. For example, choose **Compare → Two samples**, select B, turn on **Misses only**, then choose **Practice**. The number on the button is the size of the set. Without a misses filter, a set may include sound choices.
  - In **Time**, select a clock range. In **Conversion**, select a question. In **Tactics**, practice your reply to an opponent’s mistake or your own move before their reply. In **Opening stats**, practice your decisions in the selected opening and color. In **Trends**, choose a period and a move measure. In **Game flow**, practice the confirmed moves in **Better, no win**, **Lost edges** or **Middlegame choices**. Held and unknown games have no confirmed move to practice.
  - Each set uses a different game and board for each position. Only eligible moves with a verified answer can appear. A disputed position, a reserved board or a review due later stays out. If no positions are ready, you can still review the examples. Starting a set leaves your previous attempts and due dates intact. **Skip position** moves on without adding a position from outside the selection.
- **Practice history** separates decisions and endings. Choose **Training review** to see unfamiliar puzzles. Before you add games, this shows all-time first attempts with hints counted as misses. Once you have games, the weekly and monthly summaries count unaided first attempts. To compare confidence with outcomes, enable **Settings → Training → Move confidence → Edit rates**. Answer before feedback or skip with Escape. Check **Reports → … → Confidence**.
- Open **Reports → Training review** to look back over a calendar week or month. Choose a group of games and use the arrows to change periods. Games with just a PGN date and no confirmed finish time are available in **Dashboard · All time**. **Today** returns to the current period.
  - **First tries** counts graded, unaided answers to new positions from your games. **Due reviews** counts graded returns to scheduled positions, with hints counted as misses. Open **Practice** to revisit an answer. Early returns and retries stay out of both counts.
  - **Unfamiliar puzzles** counts first attempts without hints across all groups. Published puzzles use the published solution. A first miss stays a miss even if you solve the puzzle on a retry.
  - When a match is available, the summary shows the original feedback, any qualifying review and one later decision. An example cannot establish the effect of practice. **In later games** links the original exercise to new decisions about attacked pieces or getting out of check. Open **Original exercise**, then select a move from a later game. If you passed a scheduled review, you can see how often you missed a similar decision in games that started afterward.
  - Each skill starts with its own graded feedback. Only synced rated rapid or blitz games on the same site, account and exact clock qualify. A game must start after feedback and finish within 90 days. Forced replies to check, familiar boards and disputed decisions stay out. The same position can involve both skills.
  - **Practice next** offers up to five eligible moves. It starts with misses after a passed review, then looks for a recurring theme or other moves you missed. If a position isn’t ready for practice, choose **Review a move**.
  - **… → Transfer · Experimental** compares attacked-piece defense before and after feedback. It shows repeats separately and needs a full 90 days of follow-up for a range. These examples and counts can’t tell you whether practice caused a change.

## Play online

1. Choose **Play → Lichess → Sign in with Lichess** and approve board play. Play and the explorer store separate logins in this Mac’s Keychain. Sign out of each separately. History sync is independent.
2. Choose a rapid clock. The default casual **15+10** gives each side fifteen minutes plus ten seconds per move. Rated play needs confirmation.
3. Make your own moves and wait for Lichess to confirm them. Analysis and training are unavailable until Lichess confirms the game has ended. **Online clocks keep running** while you copy moves, reconnect Bluetooth, close the window or put the Mac to sleep.
4. If interrupted, reconnect with the same account or finish on Lichess. Clearing a pending game after restart can require internet access. The app verifies the finished game before saving it. Choose **Retry import** or Sync if export is delayed.

### Sparring

Choose **Play → Sparring** for an offline game against [Maia](#maia) or Stockfish. Select strength, color and clock. Use **Set position…** for a diagram or **Play this out** in game review. Untimed games allow takebacks and optional Stockfish feedback.

For timed games press **Start clock** when ready. Switching apps keeps the clock running. Sleep pauses both local clocks. Takebacks, coaching and analysis are unavailable during timed play. **Resign and save** keeps a result. Discarding or quitting an unfinished game leaves nothing to resume. Find completed games in **Games → Source → Sparring**.

## Customize the board

Preview pieces and squares under **Settings → Board**. The defaults are Mellow and Dusk. Adjust coordinates, replay speed and arrow color. Turn on **Evaluation bar** to show available scores in Analyze and game review. Use **Focus mode** on supported boards to hide panels.

**Replay speed** controls single steps forward and backward in game review, Analyze, puzzles, studies and opening lines. Choose **Off** or turn on macOS **Reduce Motion** to change positions instantly. Dragging a piece moves it once. Jumping several moves goes straight to the selected position.

Under **Move pieces**, choose **Click only** to click a piece and then its destination, **Drag only** to drag it there, or **Both** (the default). This setting applies to mouse and trackpad moves across the app.

Right-drag and release to draw an arrow. **Auto** uses amber. Right-click to highlight a square in red, regardless of your arrow color. Hold Shift for blue, Command for red or both for amber. Repeat a mark to remove it. An ordinary click clears marks.

### Practice with Chessnut

Enable **Settings → Board → Chessnut**. On Today choose **Screen → Chessnut**, allow Bluetooth and match the diagram. The lights show differences. Check **Board options → Sensor layout** if the orientation looks wrong.

Wait for **Your move on Chessnut**. Let your move settle. Castle king first and replace a promoted pawn with the chosen piece. Copy each reply before moving again. **Use screen** lets you continue after a disconnect. For a one-time diagram, use **Analyze → From board…** and confirm all rule settings yourself. The board supplies only piece placement.

In Play, enable **Use Chessnut** before starting. Timed Sparring waits while you copy replies and pauses on disconnect. Online clocks keep running.

For [hardware check alerts](architecture.md#chessnut-sound) in local Sparring, choose **Board sound · Off → Test buzzer**. Choose **Enable check alerts** only if you hear the board itself. Otherwise choose **No sound**. Switch **Beep on check** off to mute it. This Mac remembers the choice per board. Use **Test again** to recheck. Practice and online play never request check alerts.

## Resources

Open **Settings → Resources** to check installed tools. Expand **Stockfish** to manage the connection. Use **Settings → Analysis** for automatic and interactive analysis settings. Choose **Refresh** after installing one.

### Stockfish

The downloaded app verifies and connects the included Stockfish on launch unless you saved another copy or disconnected. **Settings → Resources** shows the engine name and **Included**. If verification fails, reinstall Blunderstudy or choose another trusted copy.

Full Stockfish chooses the saved solution for puzzles from your games. Playing that move gets immediate credit. For a new move, **Stockfish 19 SmallNet** uses a smaller neural network to compare your answer with the saved move locally. When game analysis is idle, it can start scoring the saved move while you think. A good alternative earns credit and leaves the solution unchanged. The original attempt identifies the checker when you review the result. SmallNet can disagree with full Stockfish in subtle positions. If it is unavailable, the connected Stockfish handles the check. Game analysis, puzzle creation and **Try another move…** keep using your regular engine.

Use **Settings → Analysis → Manage** to disconnect or switch engines. Blunderstudy remembers a disconnect. **Use included Stockfish** restores automatic connection and follows app updates. It replaces a saved engine choice only after verification. If you use a private worker, enable it again separately.

For a source build, install Stockfish with `brew install stockfish`. Open **Settings → Resources**, click **Refresh**, expand **Stockfish** and choose **Use Homebrew copy…**. For another trusted installation use **Settings → Analysis → Choose Stockfish…** (under **Manage** if already connected).

Check the executable path before approving it. **Run once** clears any saved choice. **Trust and reconnect** remembers this copy. Approve upgrades separately.

Keep the app open for queued work. Sleep, Low Power Mode and high temperatures can pause it. The optional [private worker](worker-setup.md) can share checks of both sides, drafts, reports and rechecks for eligible completed games. The positions and move histories it receives can identify a game. If you enabled a worker in an earlier version, review its expanded scope in Settings to reconnect. Public game collection scans require separate approval. Puzzle CSVs stay on your Mac. Select **Use this Mac** to return pending work to local analysis.

### Maia

The downloaded app includes Maia-3 5M for offline sparring. Expand **Maia-3 5M** in **Settings → Resources** to run **Test Maia**. If it shows **Needs repair**, reinstall the app. **Couldn’t load** means the files passed verification but Core ML could not open the model. Try **Refresh** or restart the app.

For a source build, run this command in Terminal from the project folder. It downloads the compiled Core ML model and checks its SHA-256 before installing it.

```sh
bash Scripts/install-maia.sh
```

Choose **Settings → Resources → Refresh**, expand **Maia-3 5M** and click **Test Maia**. Open **Play → Sparring** and choose Maia. The model works offline.

Rerunning the installer checks the files offline. To repair an installation, move `~/Library/Application Support/Blunderstudy/Maia.mlmodelc` aside and run the installer again. If you used the older Python installer, its separate `~/Library/Application Support/Blunderstudy/Maia` folder stays untouched. You can delete that old folder once you no longer use older builds.

### Syzygy endgames

Choose **Resources → Syzygy endgames → Download**. Allow 1.2 GB free for the 984 MB download. Alternatively choose **Use local folder** with all 290 original files together. Keep Settings open. Cancellation preserves the prior selection. **Verify** checks the [local tables](architecture.md#syzygy).

## App updates

In **Settings → Resources**, search for **Updates** to see your version and change **Check for new versions once a day**. Daily checks ask GitHub for the latest version. They wait during online play and fail quietly when you’re offline. Nothing from your library is sent.

On **Today**, choose **Update…** to open the update window. **Skip this version** hides only that version’s notice. **See what's new** opens the release notes in your browser.

To check now, choose **Blunderstudy → Check for Updates…** or use the button beside your version in Settings. This works even with daily checks off. In the update window, choose **Install Update** to download the new app. You can cancel while it downloads. Choose **Install and Relaunch** when you’re ready. Your games and reviews stay on this Mac.

If an online game is in progress, the library is busy or an import is awaiting review, Blunderstudy stays open. You’ll see “The update is ready. It will install when you quit Blunderstudy.” During an online game, the message waits until the game ends.

You can dismiss the message and quit normally later. To install sooner, wait for the game or library work to finish and complete or cancel any import. Choose **Check for Updates…** in the message or the **Blunderstudy** menu, then **Install and Relaunch**.

If your version only links to GitHub, quit Blunderstudy and open the new DMG. Drag **Blunderstudy** onto **Applications**, choose **Replace** and open it from Applications. Future updates can run inside the downloaded app. Source builds still use the release link and private builds only check manually.

Before an update changes how the library is stored, Blunderstudy saves a copy of the library database. For an optional backup that includes puzzle collections and reference files, see [Backup and restore](#backup-and-restore).

## Privacy and recovery

Ratings are hidden by default. Your library and backups can still contain names, ratings, original PGNs, notes and practice history. Only the password-protected `.blunderstudy` file is encrypted by Blunderstudy. Keep the working library, automatic backups, local recovery copies and PGN exports private. Deletion can leave older records in backups, caches or unused history. [History cleanup](architecture.md#history-cleanup) is manual and cannot guarantee secure erasure.

### Storage

Open **Settings → Storage** (⌘,) to see what uses space in the Blunderstudy support folder. **Endgame tables and tools** includes installed Syzygy tables and the Maia model installed for a source build. **Other** includes manual backups and remaining files. Both rows are read-only. Caches are stored separately. **Refresh** updates the totals.

- Choose **Compact history…** from the main screen when imports, sync and writes have finished. Allow three times the library size in free space. Cleanup saves a verified backup before removing obsolete history, then reloads the library. The backup can temporarily increase total disk use.
- To permanently remove old automatic backups, select them by reason and date, choose **Delete selected…** and confirm. Keep a verified copy on another drive first. Blunderstudy never deletes backups automatically.

### Backup and restore

**Moving to a new Mac**

1. On the old Mac, return to the main screen and wait for imports and sync to finish. Open **Settings → Storage → Create backup…**. Choose a new filename outside the live library. A cloud folder may upload the file.
2. **Include reference collections** is on by default. Turn it off to take a smaller backup. Your personal games, analysis, studies, reviews and puzzle history still transfer. To replay games from omitted collections, add those collections again on the new Mac.
3. Choose a unique password of at least 12 characters and save it separately. Blunderstudy can’t recover a lost password. If a collection is missing, damaged or too large, the app identifies it. Fix it and retry, or choose **Back up without collections** to leave out all reference collections.
4. Copy the finished `.blunderstudy` file to the new Mac. On some drives, including some exFAT volumes, Blunderstudy puts the file in a new **Blunderstudy Backup** folder. Use **Show in Finder** to locate it. Keep the old Mac’s library until you’ve checked the restore.
5. On the new Mac, open **Settings → Storage → Restore backup…**, select the file, enter the password and choose **Preview**. If you use a private analysis worker, first choose **Use this Mac** in **Settings → Analysis**. Update Blunderstudy if the backup uses a newer library schema. Older schemas require a supported upgrade.
6. Check the date and counts. The preview tells you if reference collections were left out. **Replace library…** asks for confirmation and replaces the destination games, analysis, studies, practice and puzzle progress. Collections already on this Mac stay available. Back up any work you want to keep on the destination first.
7. Check a few games, notes, paused sessions, review dates and reference puzzles. Account names and import history transfer. To resume game sync, reconnect in **Settings → Accounts**. Logins, device preferences, engines, downloaded tools, search indexes and unfinished CSV imports stay on the old Mac.

The same steps work to restore a backup on your current Mac. Before replacing data, Blunderstudy saves an unencrypted local copy in `~/Library/Application Support/Blunderstudy/Before-restore-…/`. These folders count toward **Other** and stay until you remove them. Their reference catalogs use the existing collection files on this Mac. Keep those files in place. See [storage and recovery](architecture.md#storage-and-recovery) for rollback instructions.

**Manual recovery**

Blunderstudy compresses the data before encrypting it. The limit is 320 MiB of encoded data before compression. The file on disk can be much smaller. If the library still exceeds the limit after leaving out reference collections, or you want a full copy of local resources, quit Blunderstudy and copy `~/Library/Application Support/Blunderstudy/` to a private location on another drive. Keep **Library.sqlite**, its companion files and **References** together. Preserve paths and modification dates. PGN alone cannot restore grades or schedules.

If the library won’t open, quit and move the entire current folder aside intact before starting with a fresh library and restoring an encrypted backup. For a manual folder backup, put a consistent copy at the original path while the app is closed. Never mix database files from different copies. Changes made in a temporary session disappear on quit.
