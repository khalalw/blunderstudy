# Private Stockfish worker

Analysis defaults to your Mac. Check rights and provider terms before approving one Linux host for **all eligible completed games**, including future files, links and sync imports. Never send live games.

Your Mac checks eligibility. FEN, reversible history and comparison moves can identify games. Searches include node and memory limits, engine name, digest and network ID. PGNs, accounts, credentials, notes, practice, schedules, grading, play and interactive analysis stay local. Operators can see memory and connection metadata. Disable payload logging, tracing and session recording. Review swap, dumps and backup retention.

**Updates and key rotation.** Install once per host. Differently named deployments remain undetected with independent slot limits. Before replacement or client IP changes, [verify revocation](#revoke-access-and-stop-costs) using the original reviewed installer and instructions. Reenroll with a fresh key.

## Updating an existing worker

Game analysis now shares drafts, both sides of a completed game, explicit report searches and move rechecks between the Mac and the worker. On the first launch after upgrading from player-only screening, the Mac keeps the saved destination but runs locally. In **Games**, choose **Review in Settings** in the analysis bar. Review the expanded permissions in **Settings → Analysis** and enable the worker again. Public scans still need separate approval. Personal puzzle verification and confirmation of proposed misses stay on the Mac.

These searches use the same v1 protocol. A compatible host needs no reinstall. Keep matching slot counts on both ends. For more than eight slots, use the app and host versions that support 24 slots. A matching parity receipt remains valid with unchanged pins, settings and search rules. Repeat the synthetic checks below after changing any of them.

## Local checks

[Build the Mac checkout](release.md#reproduce-ci). Preview paths without changes. Test locally with trusted Stockfish 19.

```sh
python3 -I -B Scripts/worker/install.py install
python3 -I -B Scripts/worker/install.py remove
python3 -B -m unittest discover -s Scripts/worker -p test_install.py
```

```sh
STOCKFISH_PATH="$(command -v stockfish)" python3 -B -m unittest discover -s Scripts/worker
STOCKFISH_PATH="$(command -v stockfish)" swift test --disable-automatic-resolution --no-parallel \
  --filter 'BatchEndpointTests|BatchWorkerTests'
```

## Prepare the host

- Use a dedicated, trusted Ubuntu 24.04 LTS x86-64 host with root access, current [OpenSSH](https://documentation.ubuntu.com/server/how-to/security/openssh-server/) and Python 3.9+ at `/usr/bin/python3`. On other systems verify account tools, paths and CPU compatibility. Keep a separate trusted admin console.
- Approve rentals, removal time and costs including storage, snapshots, networking and backups. Set an independent shutdown reminder. Blunderstudy cannot manage hosts or cap bills.
- Allow direct OpenSSH over LAN or VPN only from approved clients. Block public IPv4/IPv6 ingress. Use stable numeric addresses in `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` or `100.64.0.0/10`. Set `CLIENT_IP` to the Mac’s unique address seen by sshd. Avoid shared NAT and jump hosts.
- Substitute client details in `sudo sshd -T -C user=blunderstudy,host=CLIENT_NAME,addr=CLIENT_IP`. Check matching rules, SSH/PAM access for locked-password accounts, strict modes, host clock and support for [restrict and UTC expiry-time](https://man.openbsd.org/sshd.8#AUTHORIZED_KEYS_FILE_FORMAT). Require public-key authentication exclusively through managed `.ssh/authorized_keys`. Disable passwords, keyboard-interactive login and user environments. Exclude external key commands, certificate authorities, forwarding exceptions and startup hooks. Stop if checks fail.

## Stage Stockfish

Verify the [release](https://github.com/official-stockfish/Stockfish/releases/tag/sf_19), [archive](https://api.github.com/repos/official-stockfish/Stockfish/releases/tags/sf_19), CPU, exact UCI name `Stockfish 19` and [embedded NNUE](https://github.com/official-stockfish/networks/blob/master/nn-1a298aa575a0.nnue) on both machines. Network SHA-256 is `1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2`. Sessions check the executable digest and advertised filename. Independently verify the **Linux executable** SHA-256 elsewhere before installation and updates.

Install [GPLv3 Stockfish](https://github.com/official-stockfish/Stockfish/blob/sf_19/Copying.txt) separately as root on fresh Ubuntu x86-64. Require traversable root-controlled paths without symlinks or group/other writes.

```sh
set -eu
umask 077
mkdir -m 700 /root/blunderstudy-stage
cd /root/blunderstudy-stage
archive=stockfish-linux-x86-64-universal.tar.gz
curl --fail --location --proto '=https' --proto-redir '=https' \
  "https://github.com/official-stockfish/Stockfish/releases/download/sf_19/$archive" -o "$archive"
echo "9defc0d4e55d49c65a6d042f3e571a39fcea499ade6dbe741b53b8c65e03611f  $archive" | sha256sum -c -
tar -xOzf "$archive" stockfish/stockfish-linux-x86-64-universal > engine
PIN=0f83d24cc46d2c66c60f16001af5444873bc112b7d028594513426894c12da19
echo "$PIN  engine" | sha256sum -c -
mkdir -m 755 /opt/stockfish
install -o root -g root -m 755 engine /opt/stockfish/stockfish
```

## Enroll SSH

Read the public key at the trusted console.

```sh
cut -d ' ' -f 1-2 /etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub -E sha256
```

On your Mac, substitute the public key and host IP (`[PRIVATE_IPV4]:PORT` for nonstandard ports). Use one user-owned 0700 directory per destination outside repositories and synced storage. Exclude symlinks and others’ write access, including through ancestor ACLs. Keep separate user-owned 0600 files.

```sh
umask 077
worker_dir="$(mktemp -d "$HOME/.blunderstudy-worker.XXXXXXXX")" || exit 1
printf '%s %s\n' 'PRIVATE_IPV4' 'ssh-ed25519 BASE64_FROM_TRUSTED_CONSOLE' > "$worker_dir/known_hosts"
ssh-keygen -lf "$worker_dir/known_hosts" -E sha256
```

Compare fingerprints independently before connecting. Stop on mismatch or unexpected change. Protect this dedicated passphrase-free key, limit its lifetime and discard after use. Never reuse personal or admin keys. The app ignores aliases and disables agent access.

```sh
ssh-keygen -q -t ed25519 -N '' -C blunderstudy-pilot -f "$worker_dir/id_ed25519"
chmod 600 "$worker_dir/id_ed25519" "$worker_dir/known_hosts"
```

As root, stage only `id_ed25519.pub` as `worker.pub`, [install.py](../Scripts/worker/install.py) and [serve.py](../Scripts/worker/serve.py) in `/root/blunderstudy-stage` via the trusted console. Match script hashes to reviewed sources. Never transfer private keys, credentials or libraries.

## Install on Ubuntu

Supply approved `PIN` and `CLIENT_IP`. Installation hashes the engine without executing it and rejects existing accounts, groups or destinations. Choose 1–24 single-thread slots (default one). Each slot runs a separate Stockfish process for one position at a time. Start with the host’s physical core count or fewer and measure throughput and memory use before increasing it. More than eight slots requires an updated Mac app and worker. The Mac’s **Local workers** setting limits local work, including confirmation of proposed misses.

Key expiry blocks new sessions after 1–24 hours (default eight). Existing sessions can continue. For access until revocation, replace `--hours 8` with `--persistent`.

```sh
sudo /usr/bin/python3 -I -B /root/blunderstudy-stage/install.py install --apply \
  --engine /opt/stockfish/stockfish --sha256 "$PIN" \
  --public-key /root/blunderstudy-stage/worker.pub --client-ip "$CLIENT_IP" --workers 1 --hours 8
```

Inspect the locked-password `blunderstudy` account, SSH policy and root-controlled files.

- `/opt/blunderstudy/serve.py`
- `/etc/blunderstudy/worker.json`
- `/etc/blunderstudy/installed.json`
- `/var/lib/blunderstudy/.ssh/authorized_keys`

Require one key restricted to the Mac’s /32 and forcing `blunderstudy-worker-v1` with cleared environment. Using only that key, verify rejection of shells, other commands, PTY, port, agent and X11 forwarding.

## Configure the Mac

In the same Mac shell, supply exactly eight fields with absolute paths, matching port and slots, and Linux `PIN`.

```sh
umask 077
cfg="$worker_dir/worker.json"
cat > "$cfg" <<EOF
{
  "deployment": "blunderstudy",
  "host": "PRIVATE_IPV4",
  "port": 22,
  "identityFile": "$worker_dir/id_ed25519",
  "knownHostsFile": "$worker_dir/known_hosts",
  "engineName": "Stockfish 19",
  "engineSHA256": "APPROVED_LINUX_EXECUTABLE_SHA256",
  "workers": 1
}
EOF
chmod 600 "$cfg"
```

Seven-field profiles require a private build preserving `PreviousWorker` and `export BLUNDERSTUDY_WORKER_APP="$PWD/.build/Blunderstudy.app"` for diagnostics. Authentication never tries another account.

## Synthetic checks before personal games

These debug tests **connect**. Respect approved windows and key expiry. Verify host pin and engine handshake. Separately test limits, cancellation, disconnect and local fallback with synthetic jobs. Comparisons bypass fallback. Move old receipts aside. Never edit receipts. Repeat after configuration, host key, engine, network, detector or search changes.

```sh
env -u BLUNDERSTUDY_SYNTHETIC_PARITY BLUNDERSTUDY_PARITY_RECEIPT="$cfg.parity.json" \
  BLUNDERSTUDY_SYNTHETIC_SMOKE=1 STOCKFISH_PATH="$(command -v stockfish)" \
  BLUNDERSTUDY_WORKER_CONFIG="$cfg" BLUNDERSTUDY_PARITY_SECONDS=300 \
  swift test --disable-automatic-resolution --filter BatchParityTests/smokeFirstThreePlies
```

Require one passing test, three matching decisions including ungraded outcomes and a fresh `worker.json.parity.json`. Omit the receipt variable for diagnostics only.

The optional [audit](../Tests/TrainerCoreTests/Fixtures/reference.pgn) requires 4,200 identical decisions across 100 games. Estimate runtime (23-hour timeout, fresh 24-hour key). Compare throughput, latency, Mac energy and cost per 100 games.

```sh
env -u BLUNDERSTUDY_SYNTHETIC_SMOKE BLUNDERSTUDY_SYNTHETIC_PARITY=1 \
  STOCKFISH_PATH="$(command -v stockfish)" BLUNDERSTUDY_WORKER_CONFIG="$cfg" \
  BLUNDERSTUDY_PARITY_SECONDS=82800 BLUNDERSTUDY_PARITY_RECEIPT="$cfg.parity.json" \
  swift test --disable-automatic-resolution --filter BatchParityTests/compareEverySyntheticDecision
```

## Authorize a plan

Save `$cfg.plan.json` with actual UTC dates. For one launch use an active window ≤24 hours within key lifetime. Reserve zero only for free hosting.

```json
{
  "startedAt": "YYYY-MM-DDT12:00:00Z",
  "stopAt": "YYYY-MM-DDT20:00:00Z",
  "hourlyUSDMills": 0,
  "budgetUSDCents": 0,
  "allowCompletedGames": true
}
```

Ongoing plans require an active start time, persistent key and `"persistent": true` without `stopAt`. Round hourly USD up to thousandths and window costs including idle time up to cents. At $0.10/hour budget 80 cents for eight hours or 240 daily.

```json
{
  "startedAt": "YYYY-MM-DDT12:00:00Z",
  "persistent": true,
  "hourlyUSDMills": 100,
  "budgetUSDCents": 240,
  "allowCompletedGames": true
}
```

```sh
chmod 600 "$cfg.plan.json"
```

## Select the worker in Settings

1. In **Settings → Analysis**, connect the tested local executable. Use Standard automatic analysis with default memory. Ongoing use requires **Trust and reconnect**.
2. Switch to local before changing hosts. Under **Private worker**, click **Choose worker…** or **Change worker…**. Select `worker.json` (⇧⌘G for hidden paths), then **Review**. Review stays offline.
3. Verify destination, slots, duration and costs. Choose **Use remote worker for this launch** or **Use remote worker and reconnect automatically**. Invalid plans, pins or receipts keep work local.

Alternatively, relaunch and confirm in Settings.

```sh
open ".build/Blunderstudy.app" --args --completed-game-worker "$cfg" --allow-completed-game-upload
```

For a worker on your LAN, allow Blunderstudy to access the local network when macOS asks. If Settings keeps showing **Reconnecting** even though the Terminal comparison passed, check **System Settings → Privacy & Security → Local Network** for Blunderstudy.

Settings counts running, returned and saved moves. Saving requires validation and identical local assessments for proposed misses. If Stockfish on the Mac times out or stops responding during confirmation, the Mac retries that check once and keeps the worker connected. If confirmation still fails, the proposed result stays unsaved. Choose **Retry** for background analysis or run the report or move check again. A worker disconnection still moves work to the Mac. Sleep closes sessions. Reapprove timed plans afterward. Ongoing plans reconnect after restart or wake and retry interruptions with empty handshakes.

## Public puzzle scans

Enable **Settings → Analysis → Public puzzle scans** only for authorized public game collections. Choose **Scan on worker** for each approved game or page. Ordinary scans stay local. Lichess puzzle CSVs use the published line and never go to a worker.

Keep Blunderstudy open and your Mac awake. The idle worker checks one candidate at a time. Game checks interrupt scans. Leave the same page open and the scan will continue automatically if the worker is still authorized. After a manual pause or a change of worker, choose **Scan on worker** again to continue from saved checks. Disabling scans preserves game screening.

Release app slots before optionally comparing two synthetic candidates and one public puzzle. A synthetic game interrupts check four. No library access or receipt writes.

```sh
BLUNDERSTUDY_PUZZLE_BENCHMARK=1 STOCKFISH_PATH="$(command -v stockfish)" \
  BLUNDERSTUDY_WORKER_CONFIG="$cfg" swift test --disable-automatic-resolution \
  --no-parallel --filter PuzzleWorkerBenchmarkTests
```

## Revoke access and stop costs

First choose **Use this Mac** or the queue’s **Use local**. This disables reconnect and resumes locally. Server access persists. Approve replacement hosts separately.

Close sessions. At the host console record `id -u blunderstudy`. Confirm `pgrep -u blunderstudy` finds nothing.

```sh
sudo /usr/bin/python3 -I -B /root/blunderstudy-stage/install.py remove --apply
```

Removal checks marker, account and files before revocation. Disconnect busy sessions and retry. Unexpected changes require direct admin revocation and investigation before cleanup.

Verify `getent passwd blunderstudy` returns nothing, all four files are gone and worker login fails. Check for an empty group and `/tmp/blunderstudy-worker-UID.lock`. Remove the empty lock only after sessions close. Clear staging and retired Mac keys, pins and configuration. Stockfish remains.

Expiry and removal cannot stop charges. Separately destroy approved temporary rentals, release billable resources and verify inventory and billing.
