# Development instructions

- Use Conventional Commits for every commit.

- Read README and the relevant decisions in docs first. The initial plan was approved. Keep the player’s own pieces at the bottom throughout practice and review, independent of turn. Preserve existing user work. Use the provided checkout without creating worktrees unless requested.
- Keep each milestone buildable, review the diff, simplify and repair material issues before presenting it. Avoid speculative abstractions.
- Update an existing doc only when behavior changes. Explain the reason for a decision in the commit message. Ask the maintainer before adding any new documentation file.
- Target Swift and native macOS. Verify the scheme, OS, SDK, engine and pinned libraries on a Mac. Document exact build and test commands once the project exists. Never claim a macOS run from Linux.
- While iterating, use debug builds and `swift test --filter` for focused tests. Run the full debug suite once before opening a PR. Use Swift’s `-c release` only for performance measurements and release checks.
- Every PR that raises `LocalStore.schemaVersion` must include an explicit upgrade path for older backups and keep `restoresVersion1Schema30Fixture` passing. Never regenerate or replace `Tests/TrainerCoreTests/Fixtures/backup-v1-schema-30.blunderstudy` or change its pinned checksum. See [release checks](docs/release.md#backup-compatibility).
- Use completed games only for import, analysis and training. Live play is limited to human-chosen moves through officially supported board APIs with provider authorization. Isolate play from engines, coaching, analysis, studies and training until the provider confirms the game has ended. Never scrape, automate a website, suggest moves or use undocumented endpoints. Verify provider terms at integration time. Keep raw history local, ratings hidden by default, and private data out of logs, test fixtures and commits.
- Preserve original PGN, provenance, legal replay, pool boundaries and migration recovery. Validate engine output. Detect opportunities before scoring the actual move. Separate observations, consequences, hypotheses and player corrections. Never turn insufficient evidence into an improvement claim.
- Keep the board central. Before commitment conceal source, theme, expected result and evaluation, including from accessibility labels. Accept verified alternatives. Preserve offline operation and test cancellation.
- Use small independent reviews for chess correctness, architecture, design and code when helpful. Check dependency licenses, signatures, checksums and resource rights. No paid or remote coaching without explicit approval.
- Run relevant tests and the actual app. Inspect light and dark screenshots, keyboard behavior and accessibility. Report real, simulated, passed, failed and unrun checks separately.
