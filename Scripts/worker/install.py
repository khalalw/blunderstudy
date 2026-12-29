"""Preview or manage one restricted worker on the current Ubuntu host."""
import argparse
import base64
import binascii
from datetime import datetime, timedelta, timezone
import grp
import hashlib
from ipaddress import IPv4Address, IPv4Network
import json
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess
import sys


USER = "blunderstudy"
APP = Path("/opt/blunderstudy")
ETC = Path("/etc/blunderstudy")
HOME = Path("/var/lib/blunderstudy")
SERVER = Path(__file__).with_name("serve.py")
COMMAND = (
    'test "$SSH_ORIGINAL_COMMAND" = blunderstudy-worker-v1 && ulimit -c 0 && '
    'exec /usr/bin/env -i PATH=/usr/bin:/bin HOME=/var/lib/blunderstudy '
    'SSH_ORIGINAL_COMMAND=blunderstudy-worker-v1 /usr/bin/python3 -I -B '
    '/opt/blunderstudy/serve.py --config /etc/blunderstudy/worker.json'
)


def check(condition, message):
    if not condition:
        raise ValueError(message)


def trusted(path, *, directory=False, executable=False):
    """Require root-controlled ancestors as well as the file itself."""
    check(path.is_absolute() and ".." not in path.parts, "Use an absolute path.")
    for entry in [*reversed(path.parents), path]:
        info = entry.lstat()
        folder = entry != path or directory
        check(info.st_uid == 0 and not info.st_mode & 0o022 and
              (stat.S_ISDIR(info.st_mode) if folder else stat.S_ISREG(info.st_mode)),
              "Expected root-controlled paths without symlinks or group/other writes.")
        if executable:
            needed = 0o001 if folder else 0o005
            check(info.st_mode & needed == needed and (folder or not info.st_mode & 0o6000),
                  "Use a readable, executable engine without set-ID bits.")


def authorized_key(data, expires, client_ip):
    # The key must only work from the enrolled Mac on the private route.
    check(isinstance(client_ip, str), "Supply the Mac's private IPv4 address with --client-ip.")
    address = IPv4Address(client_ip)
    check(str(address) == client_ip and any(address in IPv4Network(block) for block in
          ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")),
          "Expected one private IPv4 address for the Mac.")
    check(0 < len(data) <= 4096, "Expected one Ed25519 public key.")
    parts = data.decode("ascii").splitlines()
    check(len(parts) == 1, "Supply a single public key.")
    fields = parts[0].split()
    check(len(fields) >= 2 and fields[0] == "ssh-ed25519", "Use a plain Ed25519 public key.")
    try:
        blob = base64.b64decode(fields[1], validate=True)
    except binascii.Error:
        raise ValueError("Invalid public key encoding.") from None
    check(len(blob) == 51 and blob.startswith(b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20")
          and base64.b64encode(blob).decode() == fields[1], "Invalid Ed25519 public key.")
    lifetime = ""
    if expires is not None:
        check(re.fullmatch(r"[0-9]{14}Z", expires), "Expected a UTC expiry time.")
        lifetime = f'expiry-time="{expires}",'
    command = COMMAND.replace('"', '\\"')
    # Discard the comment. No client-supplied key options are accepted.
    return (f'restrict,from="{address}/32",{lifetime}'
            f'command="{command}" ssh-ed25519 {fields[1]}\n').encode()


def account():
    try:
        return pwd.getpwnam(USER)
    except KeyError:
        return None


def run(*args):
    subprocess.run(args, check=True, stdin=subprocess.DEVNULL,
                   env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin"})


def install(args):
    for path in (APP, ETC, HOME):
        trusted(path.parent, directory=True)
        check(not os.path.lexists(path), "A destination already exists. Refusing to replace it.")
    check(args.engine and args.public_key and args.sha256, "Supply --engine, --sha256 and --public-key.")
    check(re.fullmatch("[0-9a-fA-F]{64}", args.sha256), "Expected a pinned SHA-256 in hex.")
    check(args.public_key.suffix == ".pub", "Supply the public .pub file only.")
    trusted(args.engine, executable=True)
    trusted(SERVER)
    trusted(args.public_key)
    with args.engine.open("rb") as engine:
        digest = hashlib.sha256()
        for chunk in iter(lambda: engine.read(1024 * 1024), b""):
            digest.update(chunk)
    check(digest.hexdigest() == args.sha256.lower(), "Engine digest did not match.")
    expires = None
    if not args.persistent:
        expires = (datetime.now(timezone.utc) + timedelta(hours=args.hours)).strftime("%Y%m%d%H%M%SZ")
    auth = authorized_key(args.public_key.read_bytes(), expires, args.client_ip)
    config = dict(engine=str(args.engine), sha256=digest.hexdigest(), name="Stockfish 19", workers=args.workers)
    check(not account(), "Refusing to reuse an existing account.")
    try:
        grp.getgrnam(USER)
    except KeyError:
        pass
    else:
        raise ValueError("Refusing to reuse an existing group.")

    # Activate the key last. Track only objects this invocation created.
    created = []

    def put(path, data, mode=0o644):
        with path.open("xb") as stream:
            created.append(path)
            stream.write(data)
        path.chmod(mode)

    added = False
    try:
        for directory in (APP, ETC, HOME, HOME / ".ssh"):
            directory.mkdir()
            created.append(directory)
            directory.chmod(0o755)
        put(APP / "serve.py", SERVER.read_bytes())
        put(ETC / "worker.json", json.dumps(config).encode())
        run("/usr/sbin/useradd", "--system", "--user-group", "--no-create-home",
            "--home-dir", str(HOME), "--shell", "/bin/sh", "--password", "!", USER)
        added = True
        user = account()
        check(user and user.pw_uid > 0 and user.pw_gid > 0 and user.pw_dir == str(HOME)
              and user.pw_shell == "/bin/sh", "Unexpected service account.")
        put(ETC / "installed.json", json.dumps([1, user.pw_uid, user.pw_gid]).encode(), 0o600)
        put(HOME / ".ssh/authorized_keys", auth)
    except BaseException:
        for path in reversed(created):
            if path.is_dir():
                path.rmdir()
            else:
                path.unlink()
        if added:
            run("/usr/sbin/userdel", USER)
        raise
    if expires is None:
        print("Installed. The restricted worker key remains valid until revoked.")
    else:
        print("Installed. New SSH authorizations expire at", expires, "UTC.")


def remove():
    marker = ETC / "installed.json"
    key = HOME / ".ssh/authorized_keys"
    trusted(marker)
    user = account()
    check(user and user.pw_uid > 0 and user.pw_dir == str(HOME) and user.pw_shell == "/bin/sh"
          and json.loads(marker.read_bytes()) == [1, user.pw_uid, user.pw_gid],
          "Installation marker and dedicated account do not match.")
    for folder, expected in ((APP, {"serve.py"}), (ETC, {"installed.json", "worker.json"}),
                             (HOME, {".ssh"}), (HOME / ".ssh", {"authorized_keys"})):
        trusted(folder, directory=True)
        check({entry.name for entry in folder.iterdir()} <= expected,
              "Unexpected contents in a worker directory. Inspect before removing.")
    files = (APP / "serve.py", ETC / "worker.json", marker)
    for path in files:
        trusted(path)
    if os.path.lexists(key):
        trusted(key)
        key.unlink()
    # Do not force removal of an active user. Retry after disconnect.
    run("/usr/sbin/userdel", USER)
    for path in files:
        path.unlink()
    for folder in (HOME / ".ssh", HOME, ETC, APP):
        folder.rmdir()
    print("Removed worker and account. Engine, staging files and host remain.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("action", choices=("install", "remove"))
    parser.add_argument("--apply", action="store_true", help="make changes on this host")
    parser.add_argument("--engine", type=Path)
    parser.add_argument("--sha256")
    parser.add_argument("--public-key", type=Path)
    parser.add_argument("--client-ip", help="one private IPv4 address of the connecting Mac")
    parser.add_argument("--workers", type=int, choices=range(1, 25), default=1)
    lifetime = parser.add_mutually_exclusive_group()
    lifetime.add_argument("--hours", type=int, choices=range(1, 25), help="worker key lifetime (default 8 hours)")
    lifetime.add_argument("--persistent", action="store_true", help="keep the restricted worker key until revoked")
    args = parser.parse_args(argv)
    if args.persistent and args.action != "install":
        parser.error("--persistent is only valid for install")
    if not args.persistent and args.hours is None:
        args.hours = 8
    if not args.apply:
        print("Preview only. No validation or changes. Add --apply on the approved Ubuntu host.")
        print(args.action, USER, APP, ETC, HOME)
        if args.action == "install":
            duration = "until revoked" if args.persistent else f"{args.hours} hours"
            print("Stockfish 19 slots", args.workers, "key lifetime", duration)
        return
    check(sys.platform == "linux" and os.geteuid() == 0, "Apply only as root on the approved Ubuntu host.")
    os.umask(0o077)
    if args.action == "install":
        install(args)
    else:
        remove()


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Worker setup failed. {error}")
