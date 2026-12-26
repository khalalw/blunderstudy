# Build, test and release Blunderstudy

For a first launch, see [Download](../README.md#download). Run commands from the repository root. Use a clean checkout and a disposable macOS account for app and integration tests. A temporary home still shares the login Keychain. Use synthetic completed games. Keep personal games, usernames, identifiers, credentials and private paths out of fixtures, logs and screenshots.

## Before committing

Use [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) for every commit and PR title, for example `fix(practice): preserve the first answer`. The [checker](../Scripts/check-commits.py) accepts `build`, `chore`, `ci`, `docs`, `feat`, `fix`, `perf`, `refactor`, `revert`, `style` and `test`. Scope is optional. Put `!` before the colon for a breaking change.

In a trusted checkout, enable the [hook](../.githooks/commit-msg) once with `git config --local core.hooksPath .githooks`. If you already use hooks, integrate its command into yours. Review the staged changes and run the source check.

```sh
git diff --cached --check
git diff --cached
python3 Scripts/check-public-source.py --staged
```

## Reproduce CI

[CI](../.github/workflows/ci.yml) and [Conventional Commits](../.github/workflows/commits.yml) run when a PR opens, reopens or receives new commits. A new push cancels older runs for that PR. Only Conventional Commits reruns on PR edits, including title changes. Both workflows also run independently for each merge group and each push to main.

On the `macos-15` runner, CI selects Xcode 26.3, builds ChessCore and runs the Swift suites on the oldest supported macOS. The job on `macos-26` also checks coverage and packaging.

Conventional Commits checks all incoming commits, including merges, using the PR head to exclude the synthetic test merge. The local `--all` check needs full history.

Use full Xcode 26 or 27 with Swift 6, Rust 1.97 or newer and Python 3.9 or newer. The app targets macOS 15 or later. The first build downloads dependencies. Record the toolchain versions and verify the [Swift pin](../Package.resolved) and [Rust lockfile](../ChessCore/Cargo.lock). Start with optional integration variables unset.

```sh
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:$PATH"
sw_vers
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
swift --version
rustc --version
cargo --version
python3 Scripts/check-commits.py --all
python3 Scripts/check-public-source.py
python3 -B -m unittest discover -s Scripts/tests
python3 -B -m unittest discover -s Scripts/worker
qa="$(mktemp -d)"
python3 -m venv "$qa/validation"
grep '^chess==1\.11\.2 ' Scripts/maia/requirements.txt > "$qa/validation.txt"
"$qa/validation/bin/python" -m pip install --require-hashes -r "$qa/validation.txt"
"$qa/validation/bin/python" -B -m unittest discover -s Scripts/validation
```

With minimal Rustup, run `rustup component add rustfmt clippy` first. Rebuild the static library after Rust changes.

```sh
export MACOSX_DEPLOYMENT_TARGET=15.0
(cd ChessCore && cargo fmt --check && cargo test --release --locked)
bash Scripts/build-core.sh
CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --enable-code-coverage
BLUNDERSTUDY_SIGNING_IDENTITY=- bash run-mac.sh --build-only
codesign --verify --strict .build/Blunderstudy.app
git diff --exit-code -- Package.resolved ChessCore/Cargo.lock
```

Read the final Swift Testing result after XCTest output. Use the workflow for Rust LLVM instrumentation, coverage export and bundled resource comparisons. The [coverage checker](../Scripts/ci-coverage.py) requires **35% App, 84% TrainerCore and 93% ChessCore** independently before rounding. Only HistoryCleanup and Samples may lack counts. CI retains per-file counts for 14 days. It has read-only access and never signs for distribution or publishes.

## Repeatable checks

After building the core, check the scheme and release build on Apple silicon. Launch the signed development app.

```sh
xcodebuild -list
xcodebuild -scheme Blunderstudy -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PWD/.build/Derived" build
(cd ChessCore && cargo clippy --locked --all-targets -- -D warnings)
bash run-mac.sh
```

Quit the app before testing. These checks use synthetic data. The 100 cancellation cycles use a simulated engine. Sensor reports exercise board logic without sending Bluetooth commands.

```sh
ENGINE_STRESS=1 swift test -c release --no-parallel --filter cancelAndRestart
MEASURE_HISTORY=1 swift test -c release --no-parallel --filter 'syntheticNotebookCheckpoints|syntheticYearPerformance'
swift test --no-parallel --filter 'PhysicalPracticeTests|TrainingBoardTests|Chessnut|MoveSoundTests'
```

To compare explanations on 100 fixed public positions, run the audit below. It uses the bundled solutions and challenger lines, synthetic completed games and a simulated miss verdict for Compare. No engine or personal library is required. The output separates concrete reasons, descriptions of the better move, alternatives named without a description and blank reviews. A blank explanation for a counted mistake fails the audit. Detector counts can overlap.

```sh
CHECK_EXPLANATIONS=1 CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --filter ExplanationAuditTests
```

For real local searches, install trusted Stockfish 19, [Maia](../Scripts/install-maia.sh) and [Syzygy](architecture.md#syzygy) in the test account. Run these together in a fresh shell. The worker suite uses local processes. See [worker setup](worker-setup.md) for host checks. The lesson audit counts specific explanations for simulated misses. It cannot measure how helpful they are.

```sh
engine="$(command -v stockfish)" || exit 1
"$engine" go depth 1
export STOCKFISH_PATH="$engine" VERIFY_MAIA=1 VERIFY_SYZYGY=1
REFERENCE_DIRECTORY="$PWD/Tests/TrainerCoreTests/Fixtures" VERIFY_COLLECTIONS=1 \
    swift test -c release --disable-automatic-resolution --no-parallel
python3 -B -m unittest discover -s Scripts/worker
CHECK_PRACTICE_LESSONS=1 swift test --no-parallel --filter PracticeLessonAuditTests
```

For replay and migration checks, set `QA_COPY` to a disposable directory containing a standalone, closed `snapshot.sqlite` with completed games, including pawn and larger endings. Never point tests at a live library. Keep the engine variables above. Check that the input digest stays unchanged and record any empty samples.

```sh
copy="$(mktemp -d)"
cp "${QA_COPY:?Set QA_COPY}/snapshot.sqlite" "$copy/snapshot.sqlite"
shasum -a 256 "$copy/snapshot.sqlite" > "$copy/input.sha256"
VERIFY_LIBRARY_COPY="$copy" VERIFY_MIXED_LIMIT=5 swift test --no-parallel \
    --filter 'prepareOnDisposableCopy|localLabSmokeTestOnDisposableCopy|savedHistoryOnPrivateSnapshot'
shasum -a 256 -c "$copy/input.sha256"
```

Run integrations separately. The archive test contacts Lichess and uses the bundled decoder. The Keychain test creates, reopens and removes a synthetic grant.

```sh
VERIFY_REFERENCE_PACKS=1 swift test --filter ReferencePackTests
VERIFY_LICHESS_KEYCHAIN=1 swift test --filter LichessKeychainTests
```

## Prepare a source snapshot

Keep development history private. Review the intended commit, workflows, fixtures, image and PDF metadata, attribution, [license](../LICENSE), [notices](../THIRD_PARTY_NOTICES.md) and [artwork credits](../App/Pieces/Artwork-Credits.txt). Keep downloads and private files outside the checkout.

For intentional media or fixture changes, confirm redistribution rights and stage the reviewed files. With those files matching the working tree, regenerate and inspect the manifest. Stage it and repeat the source check.

```sh
git ls-files -z '*.png' '*.pdf' '*.pgn' '*.webp' '*.svg' '*.wav' | xargs -0 shasum -a 256 > Scripts/public-assets.sha256
git diff -- Scripts/public-assets.sha256
```

After checks pass on a clean commit, export HEAD. The [exporter](../Scripts/check-public-source.py) rejects links, unapproved types, common secrets and changed assets without matching hashes. It omits Git history and refuses to overwrite an archive. Inspect the contents before extracting.

```sh
mkdir -p .build
python3 Scripts/check-public-source.py --output .build/Blunderstudy-source.tar.gz
tar -tzf .build/Blunderstudy-source.tar.gz
release="$(mktemp -d)"
tar -xzf .build/Blunderstudy-source.tar.gz -C "$release"
cd "$release/Blunderstudy"
```

## Package the Mac app

Run [the release script](../Scripts/release.sh) from the **Git checkout root** on Apple silicon with the toolchain above and [uv](https://docs.astral.sh/uv/). The script checks and exports the committed tree, extracts it into a fresh directory and builds that exact source. Keep local changes out of the checkout.

Ordinary `bash run-mac.sh` builds still honor the ignored `.local-bundle-id` and private service aliases. Keep your existing override and signing identity when rebuilding a private installation. If the old build used the previous default and you have no override, put `local.blunderstudy.mac` on one line in that file **before** rebuilding. Public builds always use `io.github.khalalw.blunderstudy` and omit private aliases. Both builds use the same [library folder](architecture.md#storage-and-recovery). Quit one before opening the other.

### Rehearse offline

Prepare once with network access from a clean branch. Repeat after a pin changes or a cache is cleared. The preparation step downloads [engine and runtime inputs](../Scripts/release-inputs.txt), [Maia](../Scripts/maia/downloads.txt), the Swift revision and [dependency sources](../Scripts/dependency-sources.txt) into `~/Library/Caches/Blunderstudy-release/`. It also warms Cargo and uv with the lockfile and [hashed requirements](../Scripts/maia/requirements.txt).

```sh
bash Scripts/release.sh --prepare
bash Scripts/release.sh --dry-run
```

The dry run uses cached inputs, checks the hashes and builds without a certificate, Apple submission or GitHub access. It skips the main and remote checks so you can rehearse on a clean PR branch. The [packager](../Scripts/package-mac.sh) builds Stockfish 19 for arm64 with its pinned network. [Maia packaging](../Scripts/package-maia.sh) verifies CPython, source, weights and dependencies, then signs nested code first. Only ad hoc Python omits the hardened runtime to load PyTorch. Both players must give legal replies to 1.e4 from the extracted ZIP.

Find the files under the printed `.build/distribution.XXXXXXXX/` and run `shasum -a 256 -c SHA256SUMS` there. **Keep Blunderstudy-arm64-local.zip for testing only.** Unzip and launch offline in a disposable account. Repeat the clean Mac checks below on the notarized download.

### Sign and release

After merging, update local main. Use [GitHub CLI](https://cli.github.com/) with release access, a valid Developer ID Application certificate with its private key and an [Apple Keychain profile](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). Keep credentials out of shell history, logs, CI and the checkout. This command **submits the signed app to Apple and creates a GitHub draft**. It prepares all inputs automatically.

```sh
git switch main
git pull --ff-only origin main
bash Scripts/release.sh --auto-identity blunderstudy
```

The first argument selects the only valid Developer ID Application identity. If you have more than one, replace `--auto-identity` with the full quoted certificate name. The second argument is the Keychain profile name. The script requires clean main at both `origin/main` and GitHub’s current main commit. All current checks and commit statuses must succeed, including the four required Actions jobs. An existing release tag blocks the run.

On rejection the script prints Apple’s log when a submission ID is available. After acceptance it staples the ticket and rechecks the extracted signature, ticket, Gatekeeper assessment and players. It requests [generated notes](https://cli.github.com/manual/gh_release_create) for the checked commit and leaves the release as a **draft**. It never pushes a tag or publishes. If upload fails, inspect any incomplete draft before retrying.

Review the notes, checksums, [licenses and notices](../THIRD_PARTY_NOTICES.md), [Stockfish guidance](https://stockfishchess.org/about/) and these assets before publication.

- `Blunderstudy-arm64.zip` keeps the README download link stable. `SHA256SUMS` covers every other attached file.
- `Blunderstudy-source.tar.gz` contains the exact source, build scripts, lockfiles and notices. `LICENSE` and `THIRD_PARTY_NOTICES.md` are also attached separately.
- `Blunderstudy-dependencies.tar.gz` contains the pinned Swift package, vendored Rust crates, CPython and its build tooling, and Maia’s Python dependency sources.
- `Stockfish-sf_19.tar.gz`, `nn-1a298aa575a0.nnue`, `Maia3-source.tar.gz`, `maia3-5m.pt` and `MODEL.md` provide the engine sources, network, weights and model card.

## Open Mac and Chessnut checks

Record the revision, OS, hardware and firmware. Separate real and simulated results. Mark each check passed, failed or unrun. Retain failures alongside reruns.

- [ ] **Clean Mac.** Test a quarantined download on macOS 15 and the current macOS. Launch offline, analyze with included Stockfish, disconnect and verify it stays disconnected on relaunch. Cancel an external engine trust prompt. Without a separate Maia installation, run **Test Maia** and play both colors. Repeat `codesign --verify --strict --deep` on the extracted app.
- [ ] **Practice.** Start Today, import a completed PGN and practice a decision from it. Try a verified alternative, pause, retry and reopen the first grade and due date after relaunch. Inspect light and dark screenshots. Check keyboard, drag, promotion and spoken VoiceOver. Keep the player’s pieces at the bottom and clues hidden until commitment.
- [ ] **Recovery.** Upgrade and [restore](architecture.md#storage-and-recovery) a synthetic library. Compare PGNs, replay, attempts and dates. Cancel and restart scans under load, across sleep and power changes. Check responsiveness and rule out duplicate writes.
- [ ] **Online.** Verify provider terms, authorization, Keychain and sign-out. Play a casual Lichess 10+5 game with a consenting opponent. Check reconnect, server clocks during copying and one human move per turn. Confirm engines, coaching, analysis, training, studies and check alerts stay unavailable until Lichess confirms completion. Verify one completed import.
- [ ] **Chessnut Pro.** Check Bluetooth denial, screen fallback, both orientations, setup LEDs, diagram capture, staged captures, castling, en passant and promotion. Disconnect mid-move and after commitment. Match the position again. Only a committed answer should count, exactly once. In 15+10 Sparring check one increment per move and paused clocks during copying and disconnection.
- [ ] **Sound.** Check Mac replay effects separately. Mute Mac speakers and [test the Pro buzzer](architecture.md#chessnut-sound). In Sparring try both sides of `k6R/b1K5/8/8/8/8/8/8 b - - 0 1`. With alerts on, expect one beep for **Bb8+** and silence on setup, copying and reconnect. Check mute, retest and persistence per board.

## Protect main

For approved first publication, start fresh public history from the reviewed export with a public-safe identity and conventional root commit. Never mirror private branches or tags. After CI passes on public `main`, sign in to GitHub CLI as administrator and substitute the repository name below.

In **Settings → General → Pull Requests**, enable squash merging and disable merge commits and rebase merging. This keeps each merged PR to one commit. The script checks these settings before making changes. Missing protection returns nonzero. Run `--apply` separately to add missing safeguards.

```sh
python3 Scripts/configure-public-repo.py OWNER/REPO
python3 Scripts/configure-public-repo.py OWNER/REPO --apply
```

Verify private [vulnerability reporting](../SECURITY.md) and all four required checks on an up-to-date PR. Use the PR title that passed CI as the squash commit title. The [ruleset](../Scripts/configure-public-repo.py) blocks direct pushes, force pushes and deletion.

For the first public launch, check that Issues and the `good first issue` label are available. Preview the three starter tasks with `python3 Scripts/configure-public-repo.py OWNER/REPO --community`. Review the titles and examples before adding `--apply`. This enables Discussions and posts missing tasks publicly. It skips matching titles or bodies, including closed issues. Check that both issue forms and the pull request template appear on GitHub.

## Later releases

The first public version is **0.1.0**, build **1**. Fixes raise the last number. New features raise the middle number and reset the last to zero. Reserve **1.0.0** until the app and its saved data are stable.

Keep `CFBundleShortVersionString` in the [app](../Packaging/Info.plist) and the Blunderstudy version in [Cargo.toml](../ChessCore/Cargo.toml) and [Cargo.lock](../ChessCore/Cargo.lock) in sync. Increment `CFBundleVersion` for every later release, including fixes. Keep schema, grading and worker revisions independent.
