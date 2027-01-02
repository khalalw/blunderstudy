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

### Backup compatibility

Every PR that raises `LocalStore.schemaVersion` must add an explicit upgrade path for previously supported backups, starting with schema 30. Keep `restoresVersion1Schema30Fixture` enabled and passing in the full macOS suite. If it fails after a schema change, fix the upgrade in that PR.

The [permanent synthetic backup](../Tests/TrainerCoreTests/Fixtures/backup-v1-schema-30.blunderstudy) came from the version 1 exporter at schema 30 (commit `233a1f1`). Its public test password is `Blunderstudy v1 test fixture`. Never regenerate or replace this file or change its pinned SHA-256. The test previews it, restores it to an empty library and checks games, analysis, studies, attempts and review dates both immediately and after reopening the library.

After building the core, use this command to run the compatibility test on its own.

```sh
CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --filter restoresVersion1Schema30Fixture
```

## Reproduce CI

[CI](../.github/workflows/ci.yml) and [Conventional Commits](../.github/workflows/commits.yml) run when a PR opens, reopens or receives new commits. A new push cancels older runs for that PR. Only Conventional Commits reruns on PR edits, including title changes. [Merging a PR](../.github/workflows/cancel-merged-pr.yml) cancels its remaining checks. Merge groups and pushes to main have independent runs.

PRs, merge groups and main run the Linux checks and the `macos-26` build, tests, coverage and packaging. Only pushes to main also run the Swift suites on `macos-15` with Xcode 26.3, the oldest supported macOS configuration. Both Mac jobs build ChessCore, cache the pinned Maia archive, verify it with `bash Scripts/install-maia.sh` and set `VERIFY_MAIA=1` for the Swift suite.

[Retry Mac CI](../.github/workflows/retry-mac-ci.yml) allows up to 10 total attempts for PRs and merge groups and 20 for pushes to `main`, including the initial run. Every failed or cancelled CI job must have GitHub’s hosted runner allocation error, no assigned Mac and no executed steps. The [retry script](../Scripts/retry-mac-ci.py) runs from the default branch on Linux. It checks that the PR is still open or the branch still exists and that the commit and run attempt are current. A test failure, timeout during execution or deliberate cancellation stops automatic retries.

Only the packaging job builds SmallNet. Its cache contains the Stockfish source archive, Lichess patch and SmallNet network. The [builder](../Scripts/build-smallnet.sh) checks the [pinned SHA-256 hashes](../Scripts/release-inputs.txt) on both downloads and cache restores before extracting the source and compiling the helper.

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
grep '^chess==1\.11\.2 ' Scripts/validation/maia_coreml/requirements.txt > "$qa/validation.txt"
"$qa/validation/bin/python" -m pip install --require-hashes -r "$qa/validation.txt"
"$qa/validation/bin/python" -B -m unittest discover -s Scripts/validation
```

With minimal Rustup, run `rustup component add rustfmt clippy` first. Rebuild the static library after Rust changes.

```sh
export MACOSX_DEPLOYMENT_TARGET=15.0
(cd ChessCore && cargo fmt --check && cargo test --release --locked)
bash Scripts/build-core.sh
CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --enable-code-coverage
BLUNDERSTUDY_SIGNING_IDENTITY=- bash run-mac.sh --release --build-only
codesign --verify --strict --deep .build/Blunderstudy.app
helper="$PWD/.build/Blunderstudy.app/Contents/Helpers/stockfish-19-smallnet"
codesign --verify --strict "$helper"
(cd "$qa" && "$helper" go depth 1)
git diff --exit-code -- Package.resolved ChessCore/Cargo.lock
```

On Apple silicon the [local build](../run-mac.sh) builds and signs Stockfish 19 SmallNet. Expect `Stockfish 19 SmallNet by` and a `bestmove` line. CI requires the helper. If a first local download fails, the development app can still build without it. For an offline build set `BLUNDERSTUDY_SMALLNET_INPUTS` to a directory containing the verified Stockfish archive, patch and SmallNet network listed below.

Read the final Swift Testing result after XCTest output. Use the workflow for Rust LLVM instrumentation, coverage export and bundled resource comparisons. The [coverage checker](../Scripts/ci-coverage.py) requires **35% App, 84% TrainerCore and 93% ChessCore** independently before rounding. Only HistoryCleanup and Samples may lack counts. CI retains per-file counts for 14 days. Build and test jobs have read-only access. Only the separate retry workflow has Actions write access. No workflow signs for distribution or publishes.

## Repeatable checks

After building the core, check the scheme and release build on Apple silicon. Launch the signed development app.

```sh
xcodebuild -list
xcodebuild -scheme Blunderstudy -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PWD/.build/Derived" build
(cd ChessCore && cargo clippy --locked --all-targets -- -D warnings)
bash run-mac.sh --release
```

Quit the app before testing. These checks use synthetic data. The 100 cancellation cycles use a simulated engine. Sensor reports exercise board logic without sending Bluetooth commands.

```sh
ENGINE_STRESS=1 swift test -c release --no-parallel --filter cancelAndRestart
MEASURE_HISTORY=1 swift test -c release --no-parallel --filter 'syntheticNotebookCheckpoints|syntheticYearPerformance|syntheticReplayPerformance|syntheticTimeInsightsPerformance'
MEASURE_REMINDERS=1 swift test -c release --disable-automatic-resolution --no-parallel --filter syntheticReminderPerformance
swift test --no-parallel --filter 'PhysicalPracticeTests|TrainingBoardTests|Chessnut'
```

The reminder benchmark uses disposable libraries with 50,000 attempts, 50,000 observations, 3,000 completed games and 3,000 analyses. Use the same Mac for both builds. Each workload discards one warm-up and reports 21 samples. Set `MEASURE_REMINDERS=reveal` to time only solution reveals. Main-thread CPU excludes waits. The separate transaction probe includes encoding and comparisons, so the phase times overlap. Memory figures are changes in live heap bytes with the starting snapshot held. The 2 ms sampler can miss brief peaks.

Run the backup benchmark in a fresh process to measure cumulative peak resident memory after opening, exporting, previewing and replacing a full library. It uses 3,000 synthetic completed games with simulated analysis of both sides. For the separate volume test, set `VERIFY_BACKUP_VOLUME` to an existing writable test directory on the mounted drive. The test creates its own temporary subdirectory, checks the saved file and overwrite refusal, then removes that subdirectory. Report disk images separately from physical USB devices.

```sh
MEASURE_LIBRARY_BACKUP=1 CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --filter LibraryBackupScaleTests
VERIFY_BACKUP_VOLUME="/Volumes/TestDrive" CFFIXED_USER_HOME="$(mktemp -d)" swift test --disable-automatic-resolution --no-parallel --filter roundTripOnSelectedVolume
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

### Compare two-sided game analysis

Use the same [benchmark](../Scripts/validation/AnalysisBenchmark.swift), Stockfish executable and idle Apple silicon Mac for both revisions. Copy this revision’s probe into a fresh scratch directory and keep that directory for both builds. With Xcode 27 and Swift Build, link the release objects directly. Testing access lets the probe inspect saved moves and search counters without adding a production API.

```sh
qa="$(mktemp -d)"
cp Scripts/validation/AnalysisBenchmark.swift "$qa/"
export STOCKFISH_PATH="$(command -v stockfish)"
export ANALYSIS_SEED="$qa/seed.json"
```

Run this block from the root of each revision, first main at PR #70 with `name=main`, then the new build with `name=candidate`. Use the same shell.

```sh
bash Scripts/build-core.sh
swift build -c release --target TrainerCore --disable-automatic-resolution -Xswiftc -enable-testing
p="$(swift build -c release --show-bin-path)"
cp -R "$p/Blunderstudy_TrainerCore.bundle" "$qa/"
flags=()
if [ "$name" = candidate ]; then flags=(-D BULK_ANALYSIS); fi
swiftc -parse-as-library -swift-version 6 -O -package-name blunderstudy \
    -I "$p" -I Sources/CSQLite -I Sources/CBlunderstudy \
    -L ChessCore/target/release "$p/FSRS.o" "$p/TrainerCore.o" \
    "$qa/AnalysisBenchmark.swift" -o "$qa/$name-bench" "${flags[@]}"
for mode in B A C D; do
    if [ "$name" = main ] && [ "$mode" = B ]; then export SAVE_ANALYSIS_SEED="$ANALYSIS_SEED"; fi
    MEASURE_ANALYSIS="$mode" CFFIXED_USER_HOME="$(mktemp -d)" "$qa/$name-bench" > "$qa/$name-$mode.log" || break
    unset SAVE_ANALYSIS_SEED
    grep '^BENCH ' "$qa/$name-$mode.log"
done
```

Each process opens a disposable library with up to seven local workers and the Standard preset. B imports 50 completed synthetic games, alternating sides. A restores only the player checks from main’s B run. C restores the first two moves for 13 games, leaves 13 untouched, restores 12 player-only and 12 complete games. A and C use the new bulk action or main’s existing two-sided queue API. D imports three longer games from different openings. Use a fresh seed path for each repeat.

Time starts at import or enqueue after engine connection and seeding. The probe enables personal puzzle preparation and disables unrelated preparation and historical checks. It polls every 5 ms until the queue and puzzle work drain. Zero means already satisfied and `-1` means unobserved. Throughput counts newly checked moves per elapsed second. Compare sorted `PLY` records for early and final scores, agreement, grades, best moves and classifications. The probe also verifies that reused assessments, sources and timestamps survive. Search counters cover the game caches. Slot occupancy includes waits and saves. CPU time and peak combined RSS sample the Mac process and direct children about every 100 ms, so brief peaks can be missed and shared pages counted twice.

For a fresh-import comparison against current main, build both revisions with the same probe and run mode B in a new process for each. Use `firstPuzzle` for the first newly playable personal puzzle. Since the library starts empty, the later of `players` and `opponents` is the first sample with all 198 moves checked. Report `seconds` separately if follow-up puzzle work extends beyond that point. The driver polls the core scheduler directly, so its timings exclude SwiftUI rendering and refill notifications. Record any concurrent analysis on the host.

Only for an authorized [private worker](worker-setup.md), repeat the candidate loop with a distinct log prefix, `BLUNDERSTUDY_SYNTHETIC_WORKER=1` and `BLUNDERSTUDY_WORKER_CONFIG` set to its approved configuration path. Keep the same seed. Check for `PRIVATE` output and a completed `BENCH` line. Missing configuration prints `SKIP`. The host’s CPU and memory require separate measurement. Never report simulations as remote timings.

For the smaller probes, run the same binary with `MEASURE_ANALYSIS=report`, `queue` or `import50` and a fresh `CFFIXED_USER_HOME`, without worker flags. They use up to four local workers and start timing after import and connection. Report mode builds each game in turn. Queue mode runs background analysis without puzzle or lesson preparation. Compare the 34 report decisions and the 16 player decisions by game, ply, grade and recommended move. A severity label can change when the preceding reply becomes available.

The `import50` mode measures time from a confirmed import to the last saved player comparison. The batch has 50 distinct six-ply games, five continuations for each of ten opening pairs, alternating White and Black. It stops as soon as all 150 player decisions are checked. Compare the `PLAYER` lines for agreement and the `BENCH` line for elapsed seconds and the number of opponent moves saved by then. As in queue mode, puzzle preparation and other background work are off. This measures when the source moves are available for puzzle verification. It excludes the remaining opponent checks and the time to verify puzzles.

For the four-game batch the probe prints seconds to the first game's verification phase in report mode, the first saved miss for either side, the first personal miss and completion. A value of `-1` means no observation. Compare like workloads and repeat before drawing conclusions. These four short synthetic games share openings and cannot establish accuracy or predict the timing of a full library.

## Prepare a source snapshot

Keep development history private. Review the intended commit, workflows, fixtures, image and PDF metadata, attribution, [license](../LICENSE), [notices](../THIRD_PARTY_NOTICES.md) and [artwork credits](../App/Pieces/Artwork-Credits.txt). Keep downloads and private files outside the checkout.

For intentional media, model or fixture changes, confirm redistribution rights and stage the reviewed files. With those files matching the working tree, regenerate and inspect the manifest. The [permanent backup checksum](#backup-compatibility) must stay unchanged. Stage the manifest and repeat the source check.

```sh
git ls-files -z '*.png' '*.pdf' '*.pgn' '*.webp' '*.svg' \
  Sources/TrainerCore/murphy-{1,2,fast}.json Tests/TrainerCoreTests/Fixtures/backup-v1-schema-30.blunderstudy |
  xargs -0 shasum -a 256 > Scripts/public-assets.sha256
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

Run [the release script](../Scripts/release.sh) from the **Git checkout root** on Apple silicon with the toolchain above. The script checks and exports the committed tree, extracts it into a fresh directory and builds that exact source. Keep local changes out of the checkout.

Ordinary `bash run-mac.sh` builds still honor the ignored `.local-bundle-id` and private service aliases. Keep your existing override and signing identity when rebuilding a private installation. If the old build used the previous default and you have no override, put `local.blunderstudy.mac` on one line in that file **before** rebuilding. Public builds always use `io.github.khalalw.blunderstudy` and omit private aliases. Both builds use the same [library folder](architecture.md#storage-and-recovery). Quit one before opening the other.

### Rehearse offline

Prepare once with network access from a clean branch. Repeat after a pin changes or a cache is cleared. The preparation step caches [Stockfish, Sparkle and Murphy 2](../Scripts/release-inputs.txt), the [original Maia inputs](../Scripts/maia/downloads.txt), [compiled model](../Scripts/maia/model.txt), [conversion dependency sources](../Scripts/maia/conversion-sources.txt) and the pinned Swift revision in `~/Library/Caches/Blunderstudy-release/`. It fetches the locked Rust crates. On the first run use Xcode 27.3 and [uv](https://docs.astral.sh/uv/) to convert the pinned Murphy Fast checkpoint in an isolated environment. Preparation caches the verified `MurphyFast.mlmodelc` for offline packaging. Local builds include it when available. The app itself needs no Python tools.

```sh
bash Scripts/release.sh --prepare
bash Scripts/release.sh --dry-run
```

The dry run uses cached inputs, checks the hashes and builds without a certificate, Apple submission or GitHub access. It skips the main and remote checks so you can rehearse on a clean PR branch. The [packager](../Scripts/package-mac.sh) builds and signs Stockfish 19 and [Stockfish 19 SmallNet](../Scripts/build-smallnet.sh) for arm64, each with its own embedded network. Both are required. [Maia packaging](../Scripts/package-maia.sh) verifies the archive before extraction and both compiled models before installation.

After ZIP extraction the [Swift verifier](../Scripts/PackageSmoke/main.swift) runs outside the app in a fresh home. Look for `Verified automatic connection to packaged Stockfish 19 and Stockfish 19 SmallNet.` This requires the app to restore the full engine as its included default with SmallNet available. Stockfish 19 and Maia must then each give a legal reply to 1.e4. The verifier also checks all three [Elephant Trap forecasts](#murphy-2) with the extracted Stockfish, Maia, Murphy Fast and both Murphy 2 JSON files.

Find the files under the printed `.build/distribution.XXXXXXXX/` and run `shasum -a 256 -c SHA256SUMS` there. **Keep the local DMG, ZIP and appcast for testing only.** Open `Blunderstudy-arm64-local.dmg` in a disposable account. Check the arrow and Applications link, drag the app to Applications, eject the disk and launch offline. Repeat on the notarized download.

The [Sparkle packager](../Scripts/package-sparkle.sh) verifies the pinned framework and tools. It signs the nested helpers before signing the outer app. Rehearsals use an ephemeral update key and omit hardened runtime on the ad hoc outer app so it can load the framework without a Team ID. A local app cannot verify production updates. Ordinary development builds omit Sparkle.

### Sign and release

Include the DMG installation and in-app update instructions in the README with the first DMG version bump. Merge that release PR only when ready to publish. Keep the ZIP download button working while the merged commit goes through CI, signing and notarization.

Before the **first** release with in-app updates, create the dedicated [Sparkle signing key](https://sparkle-project.org/documentation/#3-segue-for-security-concerns) on the release Mac. Run from a clean checkout. Skip this step for subsequent releases.

```sh
bash Scripts/release.sh --prepare
tools="$(mktemp -d)"
bash Scripts/package-sparkle.sh prepare "$tools/sparkle" "$HOME/Library/Caches/Blunderstudy-release"
"$tools/sparkle/bin/generate_keys" --account io.github.khalalw.blunderstudy
```

Keep the private key in Keychain and back it up securely. Reuse the same key across releases. If changing Macs, restore the original key before building. A new key cannot sign updates for existing installations. The packager looks up the public key and stops if the key is missing. For releases after the first DMG, the script also verifies the previous signed feed with this key and requires a higher build number before notarization.

After merging, update local main. Use [GitHub CLI](https://cli.github.com/) with release access, a valid Developer ID Application certificate with its private key and an [Apple Keychain profile](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). Keep credentials out of shell history, logs, CI and the checkout. This command **submits the signed app and DMG to Apple and creates a GitHub draft**. It prepares all inputs automatically.

```sh
git switch main
git pull --ff-only origin main
bash Scripts/release.sh --auto-identity blunderstudy
```

The first argument selects the only valid Developer ID Application identity. If you have more than one, replace `--auto-identity` with the full quoted certificate name. The second argument is the Keychain profile name. The script requires clean main at both `origin/main` and GitHub’s current main commit. All current checks and commit statuses must succeed, including the four required Actions jobs. An existing release tag blocks the run.

On rejection the script prints Apple’s log when a submission ID is available. After app acceptance it staples the ticket and rechecks the extracted signature, ticket, Gatekeeper assessment and players. The [installer](../Scripts/create-dmg.sh) contains the same stapled app. The packager signs, notarizes, staples and checks the DMG separately. It generates and verifies a signed single-release feed for the ZIP. It requests [generated notes](https://cli.github.com/manual/gh_release_create) for the checked commit and leaves the release as a **draft**. It never pushes a tag or publishes. If upload fails, inspect any incomplete draft before retrying.

Lead the release notes with what players can do in their next session. Then list changed shortcuts, compatibility and update instructions. Point new users to the DMG. Explain that a live game or a busy library can delay relaunch.

Review the notes, checksums, [licenses and notices](../THIRD_PARTY_NOTICES.md), [Stockfish guidance](https://stockfishchess.org/about/) and these assets before publication.

- `Blunderstudy-arm64.dmg` is the drag-to-Applications installer. Keep `Blunderstudy-arm64.zip` for Sparkle and existing download links. `SHA256SUMS` covers every other attached file.
- `appcast.xml` must have the correct build number and the tag-specific GitHub ZIP URL. Do not edit the signed file. Publish all three assets together as the latest stable release. Check `https://github.com/khalalw/blunderstudy/releases/latest/download/appcast.xml` against its checksum and verify **Check for Updates…** in a previous updater-enabled build. After the first DMG is live, switch the README download button from the ZIP to `Blunderstudy-arm64.dmg`.
- `Blunderstudy-source.tar.gz` contains the exact source, build scripts, lockfiles and notices. `LICENSE` and `THIRD_PARTY_NOTICES.md` are also attached separately.
- `Blunderstudy-dependencies.tar.gz` contains the pinned Swift package, Sparkle source archive and vendored Rust crates.
- Both Stockfish builds use `Stockfish-sf_19.tar.gz`. The full engine embeds `nn-1a298aa575a0.nnue`. To rebuild the SmallNet helper from the app source tree, put the Stockfish archive, `lichess-smallnet.patch` and `nn-61e7af4bb97d.nnue` together and run `bash Scripts/build-smallnet.sh /path/to/inputs /path/to/output/Contents`. The script verifies the inputs, applies the patch, updates the engine name and builds the native executable.
- `Maia3-source.tar.gz`, `maia3-5m.pt` and `MODEL.md` provide the Maia source, weights and model card.
- `Murphy-2-source.tar.gz` and `murphy-fast.pt` provide the original v2.0 code, model files and trained network. The app source includes the two frozen JSON files and [conversion script](../Scripts/validation/maia_coreml/murphy-fast.sh).
- `AGPL-3.0.txt` accompanies Maia and Murphy. `Maia3-conversion-sources-v1.tar.gz` contains the [pinned dependency sources](../Scripts/validation/maia_coreml/sources.txt) for conversion and parity checks. Keep all source assets available beside both downloads.

### Murphy verification

#### Murphy 2

The [public v2.0 predictor](https://github.com/khalalw/murphy-chess/tree/1548dd179e87cb66590ab055e04431dba9975d9e) supplies the reference. Use Apple silicon, Xcode 27.3, uv, Stockfish 19 on PATH and the prepared release cache. Put the [pinned 16 MiB January 2025 Lichess prefix](architecture.md#public-timing-table) in `.build/murphy2/lichess-prefix.zst`. From the repo root, follow the v2.0 commands in [murphy_reference.py](../Scripts/validation/murphy_reference.py) to produce `reference.jsonl` in that directory. Keep games, generated rows, checkpoints and compiled models outside Git.

```sh
cache="$HOME/Library/Caches/Blunderstudy-release"
export VERIFY_MURPHY2="$PWD/.build/murphy2" VERIFY_STOCKFISH="$(command -v stockfish)"
work="$(mktemp -d)"
bash Scripts/validation/maia_coreml/murphy-fast.sh "$cache/murphy-fast.pt" "$work" "$VERIFY_MURPHY2/reference.jsonl"
bash Scripts/package-maia.sh --murphy-fast "$work" "$VERIFY_MURPHY2/MurphyFast.mlmodelc"
bash Scripts/package-maia.sh "$cache" "$VERIFY_MURPHY2/Maia.mlmodelc"
bash Scripts/build-core.sh
swift test --disable-automatic-resolution --no-parallel --filter MurphyParityTests
swift test -c release --disable-automatic-resolution --no-parallel --filter murphy2FullHistoryParity
```

The first three cases replay the Elephant Trap at 1000, 1500 and 2000. Expect 65.24%, 55.81% and 23.83%. The other 1,000 boards come from 500 completed games, one turn per color. The timing uses those 1,000 calls after warm-up, from the unrestricted Stockfish search through the final tree probability. It excludes loading the engine, replaying the history and comparing results.

Require identical raw PyTorch logits for the eager export and trace. Check the native history tensor digest, every legal policy entry, Stockfish roots and scores, all eight inputs and each final prediction. Apply [Maia’s gates](../Scripts/validation/maia_coreml/convert.py) before sampling. Require finite probabilities, sum error at most 0.000001, maximum absolute error 0.0001, total variation at most 0.0002 and at least 99.9% top-class agreement. Keep the stricter Murphy policy limit of 0.00002 per legal move. For Fast and the final forecast, the two classes are mistake and no mistake. Total variation equals the absolute probability error.

#### Murphy 1 trial

Murphy watch mode is off by default and only for development. The app reads the local `murphy.watch` preference at launch. Quit Blunderstudy, run the command below and reopen the app. If you use `.local-bundle-id`, substitute that identifier in both commands.

```sh
defaults write io.github.khalalw.blunderstudy murphy.watch -bool true
```

To turn watch mode off, quit the app and remove the preference before reopening it. Existing scores stay in `Library.murphy.sqlite` for the next time you enable it.

```sh
defaults delete io.github.khalalw.blunderstudy murphy.watch
```

On Apple silicon with Stockfish 19 on PATH, prepare the [pinned January 2025 Lichess prefix](architecture.md#public-timing-table). Copy it as `.build/murphy/lichess-prefix.zst` and follow the v1.0 commands in [murphy_reference.py](../Scripts/validation/murphy_reference.py) to generate local inputs. Keep all generated data out of Git. With the [release cache](#rehearse-offline) available, run these commands from the repository root.

```sh
export VERIFY_MURPHY="$PWD/.build/murphy" VERIFY_STOCKFISH="$(command -v stockfish)"
bash Scripts/package-maia.sh "$HOME/Library/Caches/Blunderstudy-release" "$VERIFY_MURPHY/Maia.mlmodelc"
bash Scripts/build-core.sh
swift test --disable-automatic-resolution --no-parallel --filter 'Murphy|MaiaPauseTests'
MEASURE_MURPHY=1 swift test --disable-automatic-resolution --no-parallel --filter MurphyTimingTests
```

Check all three Elephant Trap forecasts and 200 full-history positions from 100 games against v1.0. Require exact Stockfish roots and scores, maximum legal probability error of 0.00002 and at least 198 of 200 forecasts within one percentage point. The timing test uses the original blitz and rapid clocks and measures both cold and warm passes for one player in each game. It includes engine startup, inference and cache writes and excludes PGN import and answer checks.

To compare local forecasts with actual misses by forecast band, run the read-only report below. It prints aggregate first-try counts only. The Murphy column uses win-chance loss at 200,000 nodes before and after the answer. The app columns count exercise grades and first-move grades separately.

```sh
python3 Scripts/validation/murphy_report.py "$(bash Scripts/support-path.sh library)/Library.murphy.sqlite"
```

### Reproduce the Maia model

The compiled archive lets every source build use the tested graph without requiring a conversion toolchain. For a new model release use an Apple silicon Mac, Xcode 27.3 and [uv](https://docs.astral.sh/uv/). The [developer script](../Scripts/validation/maia_coreml/run.sh) checks all upstream hashes before conversion. It isolates CPython 3.12.16 and PyTorch 2.11.0 with NumPy 2.5.5 for the original reference and NumPy 2.3.5 for coremltools 9.0. Validation uses [python-chess 1.11.2](https://pypi.org/project/chess/1.11.2/) by Niklas Fiekas and contributors, GPL-3.0-or-later.

```sh
lab=Scripts/validation/maia_coreml
bash "$lab/run.sh" /path/to/reference-1100.jsonl
# Set work to the experiment directory printed by run.sh.
py="$work/conversion/bin/python"
"$py" "$lab/compare.py" "$work" native --requests > "$work/requests.jsonl"
```

Reuse the frozen reference for release testing. On a fresh checkout without it, omitting the argument reconstructs the reference under the same SHA-256 check. Never replace the reference or relax the [thresholds](../Scripts/validation/maia_coreml/convert.py) to accommodate a result. The script checks 20 positions first, then exact exported logits and 1,100 Swift predictions.

Repeat with the actual ZIP on the current macOS and macOS 15 arm64. Copy the host-built `policy`, requests and ZIP. Verify transfer hashes, extract the ZIP with `ditto -x -k` and run the following in the extracted directory. Return the output file to the host for comparison.

```sh
./policy Blunderstudy.app/Contents/Resources/Maia.mlmodelc < requests.jsonl > saved.jsonl
# On the original host
"$py" "$lab/compare.py" "$work" native --saved-output saved.jsonl
```

Check Test Maia, both colors, restart during a reply, offline relaunch and the repair state with a damaged duplicate. Keep all models, requests and results outside Git.

```sh
bash Scripts/maia/archive.sh "$work/Maia.mlmodelc" .build/maia-release
bash Scripts/install-maia.sh .build/maia-release/Maia3-5M-CoreML-v1.tar.gz
```

For the local rehearsal, copy the two generated tarballs into the release cache before running the dry run. Verify both archives against the pins above. For a new version update the archive names, URLs, checksums and compiled directory pins together. Keep the model release separate from the latest app download. On the `maia3-5m-coreml-v1` prerelease provide `Maia3-5M-CoreML-v1.tar.gz`, `Maia3-conversion-sources-v1.tar.gz`, both checksum files, the app and dependency source archives, Maia source, checkpoint, card, licenses and notices. Check that the source and modification notices cover the distributed model with the maintainer before publishing.

## Open Mac and Chessnut checks

Record the revision, OS, hardware and firmware. Separate real and simulated results. Mark each check passed, failed or unrun. Retain failures alongside reruns.

- [ ] **Clean Mac.** Test a quarantined download on macOS 15 and the current macOS. Launch offline, analyze with included Stockfish, disconnect and verify it stays disconnected on relaunch. Cancel an external engine trust prompt. Without a separate Maia installation, run **Test Maia** and play both colors. Repeat `codesign --verify --strict --deep` on the extracted app.
- [ ] **Practice.** Try both welcome captures, retry, and cancel import. Check that the example leaves history and update preferences unchanged. Start Today, import a completed PGN and practice a decision from it. Try a verified alternative, pause, retry and reopen the first grade and due date after relaunch. Inspect light and dark screenshots. Check keyboard, drag, promotion and spoken VoiceOver. Keep the player’s pieces at the bottom and clues hidden until commitment.
- [ ] **Recovery.** Upgrade and [restore](architecture.md#storage-and-recovery) a synthetic library. Compare PGNs, replay, attempts and dates. Cancel and restart scans under load, across sleep and power changes. Check responsiveness and rule out duplicate writes.
- [ ] **Online.** Verify provider terms, authorization, Keychain and sign-out. Play a casual Lichess 10+5 game with a consenting opponent. Check reconnect, server clocks during copying and one human move per turn. Confirm engines, coaching, analysis, training, studies and check alerts stay unavailable until Lichess confirms completion. Verify one completed import.
- [ ] **Chessnut Pro.** Check Bluetooth denial, screen fallback, both orientations, setup LEDs, diagram capture, staged captures, castling, en passant and promotion. Disconnect mid-move and after commitment. Match the position again. Only a committed answer should count, exactly once. In 15+10 Sparring check one increment per move and paused clocks during copying and disconnection.
- [ ] **Chessnut buzzer.** [Test the Pro buzzer](architecture.md#chessnut-sound). In Sparring try both sides of `k6R/b1K5/8/8/8/8/8/8 b - - 0 1`. With alerts on, expect one beep for **Bb8+** and silence on setup, copying and reconnect. Check mute, retest and persistence per board.

## Protect main

For approved first publication, start fresh public history from the reviewed export with a public-safe identity and conventional root commit. Never mirror private branches or tags. After CI passes on public `main`, sign in to GitHub CLI as administrator and substitute the repository name below.

In **Settings → General → Pull Requests**, enable squash merging and disable merge commits and rebase merging. This keeps each merged PR to one commit. The script checks these settings before making changes. Missing protection returns nonzero. Run `--apply` separately to add missing safeguards.

```sh
python3 Scripts/configure-public-repo.py OWNER/REPO
python3 Scripts/configure-public-repo.py OWNER/REPO --apply
```

Verify private [vulnerability reporting](../SECURITY.md) and the three required PR checks for commits, source and Python tests, and the macOS 26 build. Use the PR title that passed CI as the squash commit title. The [ruleset](../Scripts/configure-public-repo.py) blocks direct pushes, force pushes and deletion. [Release verification](../Scripts/release-checks.py) also requires the macOS 15 tests to pass on the exact main commit.

For the first public launch, check that Issues and the `good first issue` label are available. Preview the three starter tasks with `python3 Scripts/configure-public-repo.py OWNER/REPO --community`. Review the titles and examples before adding `--apply`. This enables Discussions and posts missing tasks publicly. It skips matching titles or bodies, including closed issues. Check that both issue forms and the pull request template appear on GitHub.

## Later releases

The first public version is **0.1.0**, build **1**. Fixes raise the last number. New features raise the middle number and reset the last to zero. Reserve **1.0.0** until the app and its saved data are stable.

Keep `CFBundleShortVersionString` in the [app](../Packaging/Info.plist) and the Blunderstudy version in [Cargo.toml](../ChessCore/Cargo.toml) and [Cargo.lock](../ChessCore/Cargo.lock) in sync. Increment `CFBundleVersion` for every later release, including fixes. Keep schema, grading and worker revisions independent.
