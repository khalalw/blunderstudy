# Blunderstudy

Blunderstudy is a native macOS chess app that turns decisions from your completed games into daily practice. Play a move before you see the theme, the source or the evaluation.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/practice-dark.png">
  <img src="docs/images/practice-light.png" alt="Practice feedback after Nb4. Arrows show the knight fork from d5 to e7 and the capture on c8.">
</picture>

*In this sample, Nb4 saves the knight. Ne7+ saves it with check and wins the queen after Kh8 and Nxc8.*

## How it works

1. On first launch, choose **Add my games** to import a completed game or confirm a Chess.com or Lichess username. **Try a puzzle first** starts Today offline without an account. Later, press **⌘O** to import or open **Settings → Accounts**.
2. Open **Today** and press **Return**. Reviews come first. Most new positions come from your games when available. Mistakes get priority, with some moves you played well mixed in. Puzzles fill the gaps, especially on themes you often miss.
3. Compare your line with the suggested move. Retry without changing your first result. The recap explains why positions appeared and when reviews are due. **Progress** separates recall from first tries and later game results.

Use **Library** for studies and repertoire, **Analyze** to explore a position, or **Play** to spar offline against Maia or Stockfish. You can practice with a Chessnut board.

## Download

[Download Blunderstudy for Mac](https://github.com/khalalw/blunderstudy/releases/latest/download/Blunderstudy-arm64.zip) for **Apple silicon and macOS 15 or later**. Unzip the file and move **Blunderstudy** to **Applications**. Stockfish and Maia are included and run offline.

Use **Blunderstudy → Check for Updates…** or enable daily checks in **Settings → Resources**. [Update notices](docs/guide.md#app-updates) appear on Today. You download and install updates yourself. Before updating, quit Blunderstudy and [back up your library](docs/guide.md#backup-and-restore) by copying the entire `~/Library/Application Support/Blunderstudy/` folder to a private location on another drive. Then download the new version and replace the app in Applications.

## Install

To build from source, install [Xcode compatible with your Mac](https://developer.apple.com/xcode/system-requirements) and open it once. We test with Xcode 26 and 27 using Swift 6. Check `xcodebuild -version` in Terminal. If needed, select Xcode in **Xcode → Settings → Locations → Command Line Tools**.

If you don't already have Rust 1.97 or later, install it with [Homebrew](https://brew.sh/).

```sh
brew install rustup
"$(brew --prefix rustup)/bin/rustup" toolchain install stable --profile minimal
"$(brew --prefix rustup)/bin/rustup" default stable
```

In Terminal, change to the folder containing this README and run

```sh
bash run-mac.sh
```

The first build downloads dependencies, signs locally and opens `.build/Blunderstudy.app`. Choose **Try a puzzle first** on the welcome screen or press **Return** on **Today** to practice without an engine or account.

- **Analyze your games.** Run `brew install stockfish`, open **Settings → Resources**, expand **Stockfish** and choose **Use Homebrew copy…**. [Check the executable before trusting it](docs/guide.md#optional-stockfish).
- **Spar against Maia** on Apple silicon. [Install Maia once](docs/guide.md#install-maia-once), then use **Play → Sparring**. Both engines run locally.

[Player guide](docs/guide.md) · [Contributing](CONTRIBUTING.md) · [Architecture](docs/architecture.md) · [Build and release](docs/release.md) · [Security](SECURITY.md)

## License

Copyright © 2026 Blunderstudy contributors. The original code is [GPL version 3 or later](LICENSE), distributed without warranty. Dependencies, data and artwork retain their [own terms](THIRD_PARTY_NOTICES.md).

## Thanks

Thanks to [Lichess](https://lichess.org) for its free [puzzles and game database](https://database.lichess.org/), [opening names](https://github.com/lichess-org/chess-openings), opening explorer, public API and official board play. Consider [supporting them](https://lichess.org/patron).

Thanks also to [Stockfish](https://stockfishchess.org), [Maia](https://github.com/CSSLab/maia3), [Shakmaty](https://github.com/niklasf/shakmaty) and the artists behind the [pieces and boards](App/Pieces/Artwork-Credits.txt).

## Privacy and fair play

Games and training records stay local by default. Keep [unencrypted libraries and backups](docs/architecture.md#storage-and-recovery) private. Optional version checks ask GitHub for the latest release without sending anything from your library. Optional sync sends your username to the provider after you confirm the account is yours and enable automatic sync. Lichess link imports send a game ID after confirmation. Explorer lookups share the position, filters and any queried player. The optional [private worker](docs/worker-setup.md) receives positions and moves that could identify games.

Live Lichess play uses the [Board API](https://lichess.org/page/eboards). Moves are yours alone. Analysis and training are locked until the game ends. Sign-in tokens use macOS Keychain. Blunderstudy is unaffiliated with Chess.com and Lichess.
