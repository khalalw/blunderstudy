# Reporting a security issue

If Blunderstudy exposes private games, mishandles sign-in credentials or lets an import or worker access data it shouldn't, please report it privately. Keep the details out of public issues, discussions and pull requests.

On the project’s GitHub page, open **Security → Advisories → Report a vulnerability**. If the button is missing, use an existing private channel with a maintainer. If you don’t have one, open an issue asking for a private reporting channel and leave out all details about the problem.

## What to include

- The app version or commit, macOS version and affected feature. Mention whether you used a local engine, a private worker or a physical board when relevant.
- What happened, who might be affected and the smallest steps that reproduce the issue. Use a made-up position and disposable data.
- Any workaround you found. Redact screenshots and logs before sharing them, even in a private report.

Never attach your library, backups, real games, account identifiers, tokens, private keys or worker configuration. Test only on systems you control. Keep tests out of live games.

## Supported versions

Security fixes target `main` and the latest stable release once available. Please report suspected issues even if you’re unsure which versions they affect. Keep technical details private while the maintainer investigates and coordinates disclosure with you.
