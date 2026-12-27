# Contributing to Blunderstudy

Bug reports, tests, documentation and code are all welcome. Please follow the [code of conduct](CODE_OF_CONDUCT.md).

- Ask questions and share early ideas in **Discussions**. For a specific change, use the feature request form.
- To report a bug, share an original FEN, the moves you played, what you expected and what happened. Include your macOS version and whether you used the screen or a physical board.
- For a small first patch, look for the **good first issue** label. Leave a comment before starting so others know you're working on it.

Keep personal games, usernames, databases, credentials and worker details out of issues, logs, screenshots and fixtures. For a suspected vulnerability, follow [SECURITY.md](SECURITY.md).

Update an existing doc only when behavior changes. Explain the reason for a decision in the commit message. Ask the maintainer before adding any new documentation file. Check changed links and headings before submitting.

## Try a change offline

The app targets macOS 15 and later. For builds, use Xcode 26 with Swift 6 and Rust 1.97 or later. Xcode 16 is unverified. Follow [Build from source](README.md#build-from-source) for toolchain setup. The first build fetches dependencies. The minimal Rustup profile needs the extra `rustfmt` component for the formatting check. From the repository root, build without launching and run the tests in a fresh shell with no optional integration checks enabled.

```sh
(
  set -eu
  export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:$PATH"
  cargo fmt --version >/dev/null 2>&1 || rustup component add rustfmt
  BLUNDERSTUDY_SIGNING_IDENTITY=- bash run-mac.sh --build-only
  scratch="$(mktemp -d)"
  CFFIXED_USER_HOME="$scratch" swift test --disable-automatic-resolution --no-parallel
  (cd ChessCore && cargo fmt --check && cargo test --release --locked)
)
```

The launcher builds Swift in debug mode by default for faster incremental builds. Use `bash run-mac.sh --release` for everyday use, performance measurements or release checks. Add `--build-only` to either build to skip launching the app. Both configurations use the release build of the Rust core. Rerun the launcher after changing Rust.

For a focused Swift run, append `--filter PracticeTests` to the Swift command and substitute the suite you need.

For a manual check, use a disposable macOS account with a clean checkout to keep the app away from your library, preferences and Keychain. Run `bash run-mac.sh` there. Open **Today** and press Return to try the included positions without an engine or sign-in. A temporary test home alone does not isolate the Keychain.

## What to preserve

- Read the [architecture](docs/architecture.md) and the relevant part of the [guide](docs/guide.md). Keep the player's pieces at the bottom during practice and review. Hide answers and evaluation until commitment, including in accessibility labels.
- Use completed games for import, analysis and training. Live play accepts only human moves through authorized official board APIs. Keep engines, coaching, studies and training unavailable until the provider confirms the game has ended.
- Preserve source PGNs, attempts and review dates. Test cancellation and recovery with disposable data. Check redistribution rights and update [third-party notices](THIRD_PARTY_NOTICES.md) when adding dependencies or assets.
- Dependency PRs must also update the corresponding versions in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Test Maia on a Mac before merging any change to its packages.

## Send a pull request

1. Keep the change focused. Add a regression test for a fix.
2. Use [Conventional Commits](docs/release.md#before-committing) for **every commit and the PR title**, for example `fix(practice): preserve the first attempt on retry`. The linked instructions explain how to enable the local hook.
3. Review the staged diff and run `python3 Scripts/check-public-source.py --staged`. See [Reproduce CI](docs/release.md#reproduce-ci) for Python tests, coverage and build checks.
4. Describe how to reproduce and verify the change. For UI work, check light and dark appearances, keyboard controls and accessibility. Report real and simulated checks separately, including what passed, failed or went unrun. The [release guide](docs/release.md#repeatable-checks) lists optional checks.
