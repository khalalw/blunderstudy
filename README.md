# Blunderstudy

**Turn yesterday’s mistakes into tomorrow’s training.**

Blunderstudy is a free, open-source chess trainer for Mac. Import a finished game, try a decision again before seeing the answer, and find out what your move allowed. Spaced reviews bring it back when it’s due.

<a href="https://github.com/khalalw/blunderstudy/releases/latest/download/Blunderstudy-arm64.dmg"><img src="docs/images/download-for-mac.svg" width="248" alt="Download Blunderstudy for Mac"></a><br>
Apple silicon · macOS 15 or later · Free

**You’re White. Which pawn would you use to take the knight on d5?**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/09-welcome-dark-after.png">
  <img src="docs/images/09-welcome-light-after.png" alt="White has pawns on c4 and e4, a knight on c1 and a king on g1 behind three pawns. Black has a knight on d5 and a rook on c8. Both pawn captures are available.">
</picture>

<details>
<summary>See the reply</summary>

After **1.cxd5**, the c-file opens. Black plays **1…Rxc1#**. The king’s own pawns block its escape.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/09-reply-dark-after.png">
  <img src="docs/images/09-reply-light-after.png" alt="The black rook has traveled from c8 to c1, taking the knight and giving checkmate.">
</picture>

**1.exd5** keeps the pawn on c4 in the rook’s way. Before you capture, look at the line you’re about to open.

</details>

## Why Blunderstudy?

The move you missed last night can be your first puzzle today. The opening you prepared for tomorrow can be part of the same session.

- **Learn from your games.** Stockfish checks your completed games and turns missed opportunities into puzzles.
- **See what’s costing you games.** [Compare your openings, time use, conversions and endgames](docs/guide.md#explore-your-games). When there isn’t enough data to tell, it says so.
- **Build your repertoire.** Save and rehearse opening lines, then [face an unfamiliar reply from a completed game](docs/guide.md#beyond-preparation).
- **Remember what you learn.** Spaced repetition brings back puzzles and opening moves for review.
- **Finish what you started.** [Play out winning endgames](docs/guide.md#offline-endgames) from your own games until you can convert them.
- **Spar with Maia.** Choose a level and [play out a position from your game](docs/guide.md#sparring).
- **Train on a real board.** [Connect a Chessnut board](docs/guide.md#practice-with-chessnut) for practice, sparring and online Lichess games.
- **Keep your games private.** Practice, analyze and spar offline.

### What’s a Blunderstudy?

> **understudy** *(noun)* An actor who learns another actor’s lines in case they need to step in.<br>
> **blunderstudy** *(noun)* A chess player who learns the right line one game too late.

## Download

[Download the DMG](https://github.com/khalalw/blunderstudy/releases/latest/download/Blunderstudy-arm64.dmg) for **Apple silicon and macOS 15 or later**. Open it, drag **Blunderstudy** onto **Applications**, then open the app from Applications. Stockfish and Maia are included.

Choose **Blunderstudy → Check for Updates…** or **Update…** on Today if you’ve enabled [daily checks](docs/guide.md#app-updates). Choose **Install Update**, then **Install and Relaunch** when you’re ready. Older versions that only link to GitHub need one last manual replacement. Your games and reviews are kept. Finish any live game and let library operations complete before relaunching.

Blunderstudy is still growing. If something goes wrong, [report a problem](https://github.com/khalalw/blunderstudy/issues/new?template=bug_report.yml).

## How it works

Choose **Add my games** to import completed games from a PGN file or [sync with Chess.com or Lichess](docs/guide.md#sync-completed-games). Only rated rapid and blitz games from sync enter automatic practice. Try either capture on the welcome board or choose **Show me**. The example works offline and stays out of your history. **Try a puzzle first** starts a normal session.

### Review yesterday’s mistakes

Press **Return** on [Today](docs/guide.md#your-daily-session) or choose **5 minutes today** for a shorter session. Your pieces stay at the bottom. The source, theme and evaluation stay hidden until you play. After seeing the solution, choose [Try another move…](docs/guide.md#read-the-feedback) to explore an alternative without changing your first result.

In this example game, White played **2.g4** and Black replied **2…Nc6**. The game report shows what Black could have done instead.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/09-review-dark-after.png">
  <img src="docs/images/09-review-light-after.png" alt="Synthetic game review showing the recorded g4 Nc6 beside Stockfish’s suggested reply Qh4 mate after g4.">
</picture>

The player missed the threat again in practice. The recap gives them a question for their next game and a review date.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/09-recap-dark-after.png">
  <img src="docs/images/09-recap-light-after.png" alt="The recap asks what check a pawn push near the king would allow. The missed position is scheduled to return on January 3.">
</picture>

### Find out what to work on

Press **⌘K** and choose **Training review**. Compare first tries, scheduled reviews and unfamiliar puzzles. When a comparable decision comes up in a later completed game, open both positions to see what happened.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/09-progress-dark-after.png">
  <img src="docs/images/09-progress-light-after.png" alt="Training review shows a missed reply to check, a sound reply on a due review and a missed reply in a different game.">
</picture>

*Here White remembered **Bd2** in practice but played **Qd2** in a different game. One example suggests a useful drill. It can’t establish whether practice helped.*

To explore a pattern like mistakes under time pressure, open [Progress → Insights → Time](docs/guide.md#explore-your-games). Pick a range, turn on **Misses only** and choose **Practice** to retry up to five positions.

### Prepare for tomorrow’s openings

Open [Library → Repertoire](docs/guide.md#repertoire) and choose **New opening**. Add moves and notes, then choose **Train this line**. Rehearse without a score or schedule your replies for Today.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme-repertoire-dark.png">
  <img src="docs/images/readme-repertoire-light.png" alt="Italian Game line map with 5.d4 selected for White and a second branch ending in 5.O-O.">
</picture>

*In this Italian Game chapter, White prepares 5.d4 with 4.c3. The other branch takes a quieter route with 4.d3 and 5.O-O.*

### Practice what happens next

In a chapter where a branch ends with your move, choose [Train → Beyond preparation](docs/guide.md#beyond-preparation). You’ll face an unfamiliar reply from a completed game. Stockfish checks your move locally before you see the game continuation. Your opening review dates stay the same.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme-beyond-dark.png">
  <img src="docs/images/readme-beyond-light.png" alt="Beyond preparation accepts 6.cxd4 after Black’s 5…exd4 and shows 6.e5 as the game example.">
</picture>

*The saved line ended at 5.d4. After 5…exd4, White played 6.e5 in the example game. Stockfish accepts our 6.cxd4.*

## Privacy

Your games, mistakes and progress stay on your Mac by default. There’s no Blunderstudy account, no ads and no tracking. Practice, analysis and sparring work offline.

These optional features send data outside your Mac. Online services also see your IP address.

- Sync sends your username and the requested dates to Chess.com or Lichess.
- Importing a Lichess link sends that game’s ID to Lichess.
- When you sign in and look up an opening, the explorer sends Lichess the position, filters and any player you search for.
- Online play uses a separate Lichess sign-in and sends game settings, moves and actions such as resigning.
- Update checks ask GitHub for release information. Choosing **Install Update** downloads the app from GitHub.
- Reference game and endgame table downloads request files from Lichess servers.
- A [private worker](docs/worker-setup.md), if you set one up, receives positions and move histories that could identify games.
- Chessnut boards receive light and sound commands over Bluetooth.

Use **Settings → Storage** to [create an encrypted backup or move to another Mac](docs/guide.md#backup-and-restore). Blunderstudy leaves the working library, automatic recovery copies and exported PGNs unencrypted. Keep them private.

## Fair play

Live Lichess play uses the [Board API](https://lichess.org/page/eboards). Moves are yours alone. Analysis and training are locked until the game ends. Sign-in tokens use macOS Keychain. Blunderstudy is unaffiliated with Chess.com and Lichess.

## Build from source

**Downloaded the app? Skip this section.**

Install [Xcode](https://developer.apple.com/xcode/system-requirements) 26 or 27 with Swift 6 and open it once. Check `xcodebuild -version` in Terminal.

If needed, install Rust 1.97 or later with [Homebrew](https://brew.sh/).

```sh
brew install rustup
"$(brew --prefix rustup)/bin/rustup" toolchain install stable --profile minimal
"$(brew --prefix rustup)/bin/rustup" default stable
```

From the repository root, run

```sh
bash run-mac.sh --release
```

The first build downloads dependencies, signs locally and opens `.build/Blunderstudy.app`. Install [Stockfish](docs/guide.md#stockfish) separately for analysis and [Maia](docs/guide.md#maia) for sparring on Apple silicon.

On Apple silicon the build also downloads and verifies the inputs for Stockfish 19 SmallNet. Once Stockfish is connected, personal puzzles automatically use SmallNet to check alternative moves when available.

## Links

[Player guide](docs/guide.md) · [Contributing](CONTRIBUTING.md) · [Architecture](docs/architecture.md) · [Build and release](docs/release.md) · [Security](SECURITY.md)

## License

Copyright © 2026 Blunderstudy contributors. The original code is [GPL version 3 or later](LICENSE), distributed without warranty. Dependencies, data and artwork retain their [own terms](THIRD_PARTY_NOTICES.md).

The included [Maia-3](THIRD_PARTY_NOTICES.md#maia-in-the-packaged-mac-app) and [Murphy 1](THIRD_PARTY_NOTICES.md#code-in-the-native-app) models are both licensed under [AGPLv3](Licenses/AGPL-3.0.txt).

## Thanks

Thanks to [Lichess](https://lichess.org) for its free [puzzles and game database](https://database.lichess.org/), [opening names](https://github.com/lichess-org/chess-openings), opening explorer, public API and official board play. Consider [supporting them](https://lichess.org/patron).

Thanks also to [Stockfish](https://stockfishchess.org), [Maia](https://github.com/CSSLab/maia3), [Shakmaty](https://github.com/niklasf/shakmaty) and the artists behind the [pieces and boards](App/Pieces/Artwork-Credits.txt).
