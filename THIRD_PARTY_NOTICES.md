# Blunderstudy third-party notices

Blunderstudy’s own code is offered under [GNU GPL version 3 or later](LICENSE). The works below retain their respective notices and terms. In the Mac app, open **Show Package Contents → Contents → Resources** to find this file, `LICENSE`, `Licenses/` and `Pieces/`. In the source tree the artwork is in `App/Pieces/`.

## Code in the native app

- **Murphy 1.** [khalalw/murphy-chess v1.0](https://github.com/khalalw/murphy-chess/releases/tag/v1.0), [AGPL-3.0](Licenses/AGPL-3.0.txt). The frozen classifier `murphy-1.json` is included unchanged. On 2027-01-02, Blunderstudy adapted the [Swift reader](https://github.com/khalalw/murphy-chess/blob/e779dc59abe0146a5b84497fca30f4ea84040fcb/Swift/Murphy1.swift) to read both tree formats. Model SHA-256 `7d262056ce0ce32f21efc48e40c061da58780778293521f356c127cf7c3ccb52`. The [model card](https://github.com/khalalw/murphy-chess/blob/e779dc59abe0146a5b84497fca30f4ea84040fcb/MODEL_CARD.md) describes training on CC0 Lichess games.
- **Murphy 2 and Murphy Fast.** [khalalw/murphy-chess v2.0](https://github.com/khalalw/murphy-chess/tree/1548dd179e87cb66590ab055e04431dba9975d9e), [AGPL-3.0](Licenses/AGPL-3.0.txt). Includes the original `murphy-2.json` trees and `murphy-fast.json` calibration. In December 2026 the Murphy project replaced the output layers of the University of Toronto CSSLab’s Maia-3 5M and fine-tuned the network on CC0 Lichess games. See the [upstream credits](https://github.com/khalalw/murphy-chess/blob/1548dd179e87cb66590ab055e04431dba9975d9e/NOTICE.md) and [model card](https://github.com/khalalw/murphy-chess/blob/1548dd179e87cb66590ab055e04431dba9975d9e/MODEL_CARD.md).
  - **Modified by Blunderstudy on 2027-01-02.** We adapted the [Fast inference code](https://github.com/khalalw/murphy-chess/blob/1548dd179e87cb66590ab055e04431dba9975d9e/murphy/fast.py) to accept Maia’s unpacked history and exported the frozen weights to FP32 Core ML. Swift applies the original calibration and evaluates the trees. The converted network and adaptations retain AGPL-3.0.
  - Release assets include `Murphy-2-source.tar.gz`, the original [murphy-fast.pt](https://github.com/khalalw/murphy-chess/releases/download/v2.0/murphy-fast.pt) (SHA-256 `35cb6be1cef64d2758837576462a6e0084187127ae2b6f67455732c671174516`), the [conversion scripts](Scripts/validation/maia_coreml) in the app source and the Maia source and dependency archives listed below. See the [reproduction steps](docs/release.md#murphy-2).
- **In-app updates.** Public Mac packages include [Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2), MIT with additional component notices. The complete upstream license is included in `Resources/Licenses/Sparkle.txt` in the app. The corresponding source is in the release’s dependency archive.
- **Scheduling.** [swift-fsrs 6.0.0](https://github.com/open-spaced-repetition/swift-fsrs/tree/74cb02977ba94dd505aa2a13149238b5f5d48a1b), copyright (c) 2023 Ben Smiley, [MIT](Licenses/swift-fsrs.txt). `Package.resolved` pins this Swift package.
- **Rules, replay and exact endgames.** The Rust static library links [Shakmaty, pgn-reader and shakmaty-syzygy](https://github.com/niklasf/shakmaty/tree/fed6ba38988756de3c567a507d493404a6e1a7d7) by Niklas Fiekas and contributors, each under GPL-3.0-or-later. The probe credits Ronald de Man’s implementation for Stockfish. The full Rust inventory follows below.
- **Archive decompression.** The Rust core links Zstandard 1.6.0 from the pinned [`zstd-sys` crate](https://crates.io/crates/zstd-sys/2.2.1+zstd.1.6.0). The bundled C library uses the [BSD-3-Clause option](Licenses/Rust-crates.txt). Legacy decoders and the dictionary builder are disabled.
- **Move review.** `Sources/TrainerCore/ReviewQuality.swift` adapts the [LichessNeo v0.2.537 review judge](https://github.com/theophile-wallez/LichessNeo/tree/d9f1ca20037cb295eb2db6da43faf04a9792ec67/src/page/review/judge) to Swift. Copyright (c) 2026 Théophile Wallez. The [MIT notice](https://github.com/theophile-wallez/LichessNeo/blob/d9f1ca20037cb295eb2db6da43faf04a9792ec67/LICENSE) in `Pieces/LichessNeo-LICENSE.txt` covers this adaptation’s source and the WebP artwork below. These credits refer only to that revision.
- **System libraries.** The app uses macOS frameworks and the system SQLite library through `CSQLite`. SQLite’s authors [dedicated the deliverable code to the public domain](https://www.sqlite.org/copyright.html). The app ships no separate SQLite binary.

- **Game phases.** `Sources/TrainerCore/GamePhases.swift` adapts the [scalachess 18.1.1 divider](https://github.com/lichess-org/scalachess/blob/18.1.1/core/src/main/scala/Divider.scala) to Swift. The [MIT notice](https://github.com/lichess-org/scalachess/blob/18.1.1/LICENSE) follows.

    Copyright (c) 2012-2014 Thibault Duplessis

    The MIT license

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is furnished
    to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
    THE SOFTWARE.

## Included positions and data

- `Samples.swift` contains 12 examples and explanations authored for Blunderstudy. The book lines in `ReviewQuality.swift` come from [lichess-org/chess-openings](https://github.com/lichess-org/chess-openings#copyright), selected by LichessNeo, [CC0 1.0](Licenses/CC0-1.0.txt).
- `StarterPuzzles.txt` contains a selection from the [Lichess puzzle database](https://database.lichess.org/#puzzles), [CC0 1.0](Licenses/CC0-1.0.txt). Blunderstudy adds local skill labels and Stockfish verification of the first decision. See [source and selection](docs/architecture.md#included-puzzles).
- `OpeningNames.txt` contains 3,865 positions, ECO codes and names from [lichess-org/chess-openings contributors](https://github.com/lichess-org/chess-openings/tree/48a8c0e733facfdc9a3723fe882e51ec28014074), [CC0 1.0](Licenses/CC0-1.0.txt). The app uses these for display and search. See [regeneration instructions](docs/architecture.md#opening-names).
- `PublicSparringTimes.swift` contains aggregate reply-time counts from the first 16 MiB of the compressed January 2025 [Lichess standard rated export](https://database.lichess.org/#standard_games), CC0 1.0. `Scripts/validation/public_sparring_times.py` reproduces the counts. The archive stays separate.
- `ChessCore/tables.sha256` is reproducible using the [offline catalog generator](Scripts/validation/table_catalog.py) on the 290 three- through five-piece Syzygy files. The Rust core embeds only file names and checksums. The first version used the [syzygy-tables.info catalog](https://github.com/niklasf/syzygy-tables.info/blob/master/checksums/sha256). Independent generation from the files matches it byte for byte, preserving the identifier on saved proofs. Niklas Fiekas and contributors [identify the upstream project as AGPL-3.0-or-later](https://github.com/niklasf/syzygy-tables.info#license). Its [license text](Licenses/AGPL-3.0.txt) is included for reference. The catalog has no separate license statement. The tablebase files have their own terms below.

## Pieces, boards and icon

Keep `Pieces/Artwork-Credits.txt` and the companion notices with the artwork. The credits list the exact source revisions and changes. Paths in this table are relative to `Pieces/`.

| Artwork | Credit, license and changes | Notice |
| --- | --- | --- |
| Mellow and the Burl, Olmo, Marble, Terrazzo, Felt, Blueprint, Leather and Zellige boards | Théophile Wallez, [LichessNeo v0.2.537](https://github.com/theophile-wallez/LichessNeo/tree/d9f1ca20037cb295eb2db6da43faf04a9792ec67/public/img), MIT. Original WebP files. | `LichessNeo-LICENSE.txt` |
| Sahne | BarioIsCoding, MIT-0. Filename capitalization changed. | `sahne/LICENSE.txt` |
| Kosal | Philatype, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Normalized names and whitespace. Removed the hidden alternate black pawn layer. | `kosal/LICENSE.txt` |
| Classic Staunton | Slate Chess adaptation of Chess Mérida by Armando Hernández Marroquín via chess_merida_unicode, Unlicense. Wrapped as standalone SVGs. | `classic-staunton/LICENSE.txt` |
| Modern Staunton | Slate Chess adaptation of Colin M. L. Burnett’s pieces, BSD-3-Clause. Wrapped as standalone SVGs. | `modern-staunton/LICENSE.txt` |
| Meridian Shaded | Martin Sedlák, public domain dedication. Filename capitalization changed. | `meridian-shaded/LICENSE.txt` |
| MindTheCheck and MTC Staunton | Massimo Quagliani ([MindTheCheck](https://www.mindthecheck.com)), [CC BY-SA 4.0](Licenses/CC-BY-SA-4.0.txt). Unchanged SVGs. The name and logo are excluded except for credit. | `MindTheCheck-LICENSE.md` |
| Caliente and Caliente Wood | [Leonid Gordenin (avi)](https://github.com/avi-0/caliente/tree/1ef6f49a5106124160e32ac2da301b1c1e434dcf), [CC BY-SA 4.0](Licenses/CC-BY-SA-4.0.txt). Renamed SVGs and removed hidden elements that AppKit displayed. The adaptations retain the same license. | `Artwork-Credits.txt` |

The [chessmen piece notices](https://github.com/slate-chess/chessmen/blob/28d6d16755411319abce1387ec4fd1cfddc9e66b/THIRD-PARTY-NOTICES.md) specify the two Staunton sets’ terms. See also [Linu Alex’s upstream notice](Licenses/chessmen-NOTICE.txt) and [Apache 2.0](Licenses/Apache-2.0.txt) for the surrounding project. Only the artwork is used here. The chessmen JavaScript bundle and chess.js are absent.

The Dusk, Slate and Sage boards use colors in `App/BoardStyle.swift`. The interface draws on the [Dracula palette](https://github.com/dracula/dracula-theme), [MIT](Licenses/Dracula.txt). The Dusk rook icon was generated for the project. `Packaging/Icon.md` records the prompts and the source PNG is `App/AppIcon.png`. The sidebar uses a tinted Sahne rook. Fonts and system symbols in the app come from macOS.

## Rust packages

`ChessCore/Cargo.lock` records the exact crate archives and checksums. The table distinguishes normal dependencies of the Apple silicon release from build tools, the test dependency and packages locked but inactive in this configuration. The [package notices](Licenses/Rust-crates.txt) include the MIT and BSD texts, the Unicode terms, the Unlicense texts and the nested notices for spin and UltraChess. Other applicable texts are [Apache 2.0](Licenses/Apache-2.0.txt) and [GPLv3](LICENSE).

| Crate and version | Role | Declared license |
| --- | --- | --- |
| [pgn-reader 0.30.0](https://crates.io/crates/pgn-reader/0.30.0) | Direct | GPL-3.0-or-later |
| [sha2 0.11.3](https://crates.io/crates/sha2/0.11.3) | Direct | MIT OR Apache-2.0 |
| [shakmaty 0.31.0](https://crates.io/crates/shakmaty/0.31.0) | Direct | GPL-3.0-or-later |
| [shakmaty-syzygy 0.29.0](https://crates.io/crates/shakmaty-syzygy/0.29.0) | Direct | GPL-3.0-or-later |
| [zstd 0.14.6](https://crates.io/crates/zstd/0.14.6) | Direct | BSD-3-Clause |
| [arrayvec 0.7.9](https://crates.io/crates/arrayvec/0.7.9) | Transitive | MIT OR Apache-2.0 |
| [bitflags 2.13.2](https://crates.io/crates/bitflags/2.13.2) | Transitive | MIT OR Apache-2.0 |
| [block-buffer 0.12.3](https://crates.io/crates/block-buffer/0.12.3) | Transitive | MIT OR Apache-2.0 |
| [btoi 0.5.0](https://crates.io/crates/btoi/0.5.0) | Transitive | MIT OR Apache-2.0 |
| [byteorder 1.5.1](https://crates.io/crates/byteorder/1.5.1) | Transitive | Unlicense OR MIT |
| [cfg-if 1.0.5](https://crates.io/crates/cfg-if/1.0.5) | Transitive | MIT OR Apache-2.0 |
| [const-oid 0.10.3](https://crates.io/crates/const-oid/0.10.3) | Transitive | Apache-2.0 OR MIT |
| [cpufeatures 0.3.2](https://crates.io/crates/cpufeatures/0.3.2) | Transitive | MIT OR Apache-2.0 |
| [crypto-common 0.2.2](https://crates.io/crates/crypto-common/0.2.2) | Transitive | MIT OR Apache-2.0 |
| [digest 0.11.3](https://crates.io/crates/digest/0.11.3) | Transitive | MIT OR Apache-2.0 |
| [hybrid-array 0.4.16](https://crates.io/crates/hybrid-array/0.4.16) | Transitive | MIT OR Apache-2.0 |
| [libc 0.2.192](https://crates.io/crates/libc/0.2.192) | Transitive | MIT OR Apache-2.0 |
| [memchr 2.8.4](https://crates.io/crates/memchr/2.8.4) | Transitive | Unlicense OR MIT |
| [num-traits 0.2.19](https://crates.io/crates/num-traits/0.2.19) | Transitive | MIT OR Apache-2.0 |
| [once_cell 1.21.4](https://crates.io/crates/once_cell/1.21.4) | Transitive | MIT OR Apache-2.0 |
| [pin-project-lite 0.2.19](https://crates.io/crates/pin-project-lite/0.2.19) | Transitive | Apache-2.0 OR MIT |
| [rustc-hash 2.1.5](https://crates.io/crates/rustc-hash/2.1.5) | Transitive | Apache-2.0 OR MIT |
| [tracing 0.1.45](https://crates.io/crates/tracing/0.1.45) | Transitive | MIT |
| [tracing-core 0.1.37](https://crates.io/crates/tracing-core/0.1.37) | Transitive | MIT |
| [typenum 1.20.1](https://crates.io/crates/typenum/1.20.1) | Transitive | MIT OR Apache-2.0 |
| [zstd-safe 8.5.0](https://crates.io/crates/zstd-safe/8.5.0) | Transitive | BSD-3-Clause |
| [zstd-sys 2.2.1+zstd.1.6.0](https://crates.io/crates/zstd-sys/2.2.1+zstd.1.6.0) | Transitive | BSD-3-Clause AND BSD-2-Clause |
| [autocfg 1.5.2](https://crates.io/crates/autocfg/1.5.2) | Build | Apache-2.0 OR MIT |
| [cc 1.16.0](https://crates.io/crates/cc/1.16.0) | Build | MIT OR Apache-2.0 |
| [find-msvc-tools 0.1.18](https://crates.io/crates/find-msvc-tools/0.1.18) | Build | MIT OR Apache-2.0 |
| [jobserver 0.1.36](https://crates.io/crates/jobserver/0.1.36) | Build | MIT OR Apache-2.0 |
| [pkg-config 0.3.34](https://crates.io/crates/pkg-config/0.3.34) | Build | MIT OR Apache-2.0 |
| [shlex 2.0.1](https://crates.io/crates/shlex/2.0.1) | Build | MIT OR Apache-2.0 |
| [proc-macro2 1.0.107](https://crates.io/crates/proc-macro2/1.0.107) | Proc macro or its dependency | MIT OR Apache-2.0 |
| [quote 1.0.47](https://crates.io/crates/quote/1.0.47) | Proc macro or its dependency | MIT OR Apache-2.0 |
| [syn 3.0.10](https://crates.io/crates/syn/3.0.10) | Proc macro or its dependency | MIT OR Apache-2.0 |
| [tracing-attributes 0.1.32](https://crates.io/crates/tracing-attributes/0.1.32) | Proc macro or its dependency | MIT |
| [unicode-ident 1.0.27](https://crates.io/crates/unicode-ident/1.0.27) | Proc macro or its dependency | (MIT OR Apache-2.0) AND Unicode-3.0 |
| [gigachess 0.6.0](https://crates.io/crates/gigachess/0.6.0) | Tests | MIT |
| [bincode 2.0.1](https://crates.io/crates/bincode/2.0.1) | Inactive | MIT |
| [bincode_derive 2.0.1](https://crates.io/crates/bincode_derive/2.0.1) | Inactive | MIT |
| [getrandom 0.4.4](https://crates.io/crates/getrandom/0.4.4) | Inactive | MIT OR Apache-2.0 |
| [nohash-hasher 0.2.0](https://crates.io/crates/nohash-hasher/0.2.0) | Inactive | Apache-2.0 OR MIT |
| [r-efi 7.2.0](https://crates.io/crates/r-efi/7.2.0) | Inactive | MIT OR Apache-2.0 OR LGPL-2.1-or-later |
| [serde 1.0.230](https://crates.io/crates/serde/1.0.230) | Inactive | MIT OR Apache-2.0 |
| [serde_core 1.0.230](https://crates.io/crates/serde_core/1.0.230) | Inactive | MIT OR Apache-2.0 |
| [serde_derive 1.0.230](https://crates.io/crates/serde_derive/1.0.230) | Inactive | MIT OR Apache-2.0 |
| [unty 0.0.4](https://crates.io/crates/unty/0.0.4) | Inactive | MIT OR Apache-2.0 |
| [virtue 0.0.18](https://crates.io/crates/virtue/0.0.18) | Inactive | MIT |

The [runtime notices](Licenses/Rust-runtime.txt) cover the Rust standard library and its dependencies identified in the Apple silicon static archive for [Rust 1.100.1](https://github.com/rust-lang/rust/blob/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/library/Cargo.lock). Another target or toolchain may use different versions. Recheck these notices together with the two application lockfiles when preparing a build for distribution.

## Source and documentation only

- The replay fixture in `Tests/TrainerCoreTests/Fixtures/reference.pgn` consists of generated games. Some tests use positions from [Lichess puzzles](https://database.lichess.org/#puzzles), CC0 1.0. `ChessTests.swift` cites [Chessprogramming Wiki’s perft results](https://www.chessprogramming.org/Perft_Results) for reference counts.

## Stockfish in the packaged Mac app

The [Mac packaging script](Scripts/package-mac.sh) builds [Stockfish 19](https://github.com/official-stockfish/Stockfish/tree/sf_19) by the Stockfish developers as a separate UCI executable in `Contents/Helpers/stockfish`. The app release includes the unmodified [source archive](https://github.com/official-stockfish/Stockfish/archive/refs/tags/sf_19.tar.gz) alongside the ZIP. `AUTHORS`, `README.md` and [GPLv3 license](https://github.com/official-stockfish/Stockfish/blob/sf_19/Copying.txt) accompany it in `Contents/Resources/Stockfish/`. See the [build and source delivery instructions](docs/release.md#package-the-mac-app).

The executable embeds [nn-1a298aa575a0.nnue](https://tests.stockfishchess.org/api/nn/nn-1a298aa575a0.nnue) from [Stockfish’s evaluation networks](https://github.com/official-stockfish/networks), [CC0 1.0](Licenses/CC0-1.0.txt). Stockfish credits [Leela Chess Zero training data](https://storage.lczero.org/files/training_data) under the [Open Database License](https://opendatacommons.org/licenses/odbl/odbl-10.txt).

**Stockfish 19 SmallNet, modified by Blunderstudy on 2026-12-29.** The [native build script](Scripts/build-smallnet.sh) applies the [Lichess Stockfish Web feature patch](https://github.com/lichess-org/stockfish-web/blob/fd63ef45525e9f0af3d96a96a962127ca279439b/patches/sf_19_smallnet/0001-simple-mirrored-piece-square-features.patch) by sscg13, rebased by Niklas Fiekas, to the same Stockfish 19 source and changes the reported engine name. This separate GPLv3 UCI helper embeds [nn-61e7af4bb97d.nnue](https://tests.stockfishchess.org/api/nn/nn-61e7af4bb97d.nnue) under [CC0 1.0](Licenses/CC0-1.0.txt) per the [Fishtest network upload terms](https://github.com/official-stockfish/fishtest/blob/master/server/fishtest/templates/nn_upload.html.j2#L22-L31).

The helper’s license, authors and README accompany it in `Contents/Resources/Stockfish-SmallNet/`. The release includes the patch and network alongside the Stockfish archive and the build script in the app source. [Pinned hashes and upstream downloads](Scripts/release-inputs.txt) cover both engines.

Ordinary Apple silicon builds from source include SmallNet for personal puzzles when the inputs are available. The main engine is installed separately. The optional worker has its own installation via `Scripts/worker/install.py`.

## Maia in the packaged Mac app

[Maia-3 5M](https://github.com/CSSLab/maia3/tree/1e13597c42d4858b7cfd7cfdae01e297263364b2) by the University of Toronto CSSLab. CSSLab [identifies the code and weights](https://github.com/CSSLab/maia2#license) as [AGPLv3](https://github.com/CSSLab/maia3/blob/1e13597c42d4858b7cfd7cfdae01e297263364b2/LICENSE). The license text accompanies this distribution in `AGPL-3.0.txt`.

**Modified by Blunderstudy on 2026-12-26.** We exported the move policy of the [original checkpoint](https://huggingface.co/UofTCSSLab/Maia3-5M/tree/b6559de2398d7140b985f28fd2c19fb5e47ddabe) to a fixed-shape FP32 Core ML model, preserving its trained policy weights. Swift handles board encoding, legal moves, ranking and sampling. The converted model is distributed under AGPLv3.

The [release downloads](https://github.com/khalalw/blunderstudy/releases) include Maia3-source.tar.gz, maia3-5m.pt, MODEL.md, the conversion scripts in Blunderstudy-source.tar.gz (Scripts/validation/maia_coreml), and Maia3-conversion-sources-v1.tar.gz with dependency sources. See docs/release.md in the source archive for instructions.

Blunderstudy estimates Lichess ratings for Maia and timed sparring using linear approximations of the Chess.com blitz and rapid comparisons from [ChessGoals](https://chessgoals.com/rating-comparison/) and [Chessiro](https://chessiro.com/chess-rating-converter). The conversion runs locally.

## Optional software, data and services

The following integrations rely on separate downloads or external services. The source checkout includes setup scripts, manifests and integration code.

- **Syzygy.** Settings or `Scripts/install-tablebases.sh` can obtain the files from the [Lichess mirror](https://tablebase.lichess.ovh/tables/standard/). Ronald de Man [permits redistribution of the generated tablebase files](https://github.com/syzygy1/tb#terms-of-use). The generator and the linked Rust probe have separate licenses.
- **Lichess archives.** [Standard rated games](https://database.lichess.org/#standard_games) and [puzzles](https://database.lichess.org/#puzzles) use CC0 1.0. [Lichess broadcasts](https://database.lichess.org/#broadcasts) use [CC BY-SA 4.0](Licenses/CC-BY-SA-4.0.txt). Preserve attribution, source, license and changes when sharing adaptations and follow the share-alike terms.
- **Opening explorer.** Optional [Masters, Lichess and Player queries](https://github.com/lichess-org/api/tree/b53c42c0f8411ff3583b2b2c8a0600256ae2af6c/doc/specs/tags/openingexplorer) use Lichess’s hosted service under its [terms](https://lichess.org/terms-of-service) and [fair play rules](https://lichess.org/page/fair-play). No explorer database, server software or responses are bundled. The offline opening names above come from a separate dataset.
- **Online services.** [Lichess](https://lichess.org/terms-of-service) [single-game export](https://github.com/lichess-org/api/blob/master/doc/specs/tags/games/game-export-gameId.yaml), history sync and [Board API](https://lichess.org/page/eboards) play, and the [Chess.com Published Data API](https://www.chess.com/news/view/published-data-api), are subject to provider terms. See [Chess.com’s user agreement](https://www.chess.com/legal/user-agreement) for restrictions on automated access. This project is unaffiliated with either provider. No rights to user imports or private game history are granted here.
- **Chessnut.** Bluetooth support uses the [Chessnut eBoard protocol](https://github.com/chessnutech/Chessnut_eBoards). The [Bluetooth evidence](docs/architecture.md#chessnut-sound) cites Chessnut’s EasyLinkSDK and ChessnutNext for command details. No vendor SDK ships in the app.
