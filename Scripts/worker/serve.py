"""Private Stockfish worker. Run as a fixed SSH forced command, never a listener.

Wire v1 uses ASCII lines terminated by LF. Wait for the greeting
    blunderstudy-worker-v1 <lowercase SHA-256> nn-1a298aa575a0.nnue <exact Stockfish id name>
then send one JSON object per line with exactly these keys
    {"type":"search","fen":"<six fields>","moves":["g1f3"],"nodes":200000,
     "allowed":[],"hashMB":16,"engine":"Stockfish 19","sha256":"<digest>",
     "network":"nn-1a298aa575a0.nnue"}
The engine pins must match the greeting. Both move arrays may be empty.
Each search returns raw Stockfish info lines and a final bestmove line.
Wait for bestmove before the next request. {"type":"quit"} or EOF cancels
the session at any time. Protocol errors close the connection silently.

The Mac checks queue consent, completed-game eligibility and legal replay.
This adapter bounds the wire format and search cost. It stores no positions.
"""
import argparse
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import select
import signal
import stat
import subprocess
import time


COMMAND = "blunderstudy-worker-v1"
NETWORK = "nn-1a298aa575a0.nnue"
CONFIG = "/etc/blunderstudy/worker.json"
MOVE = re.compile(r"[a-h][1-8][a-h][1-8][qrbn]?")
OPTIONS = {"UCI_ShowWDL", "Threads", "MultiPV", "Hash"}
SEARCH_FIELDS = {"type", "fen", "moves", "nodes", "allowed", "hashMB", "engine", "sha256", "network"}


def require(condition):
    if not condition:
        raise ValueError()


def slot(path, workers):
    """Lock one byte per live SSH process. Never unlink a shared lock inode."""
    require(type(workers) is int and 1 <= workers <= 24)
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        meta = os.fstat(fd)
        require(stat.S_ISREG(meta.st_mode) and meta.st_uid == os.getuid()
                and meta.st_nlink == 1 and not meta.st_mode & 0o077)
        for i in range(workers):
            try:
                fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB, 1, i)
                return fd
            except OSError as error:
                if error.errno not in (errno.EACCES, errno.EAGAIN):
                    raise
        raise ValueError()
    except BaseException:
        os.close(fd)
        raise


def verified_engine(config):
    path = Path(config["engine"])
    require(path.is_absolute() and path.is_file() and os.access(path, os.X_OK))
    path = path.resolve(strict=True)
    name = config["name"]
    require(re.fullmatch(r"Stockfish(?: [!-~]+)*", name) and len(name) <= 100)
    require(re.fullmatch(r"[A-Fa-f0-9]{64}", config["sha256"]))
    digest = hashlib.sha256()
    with path.open("rb") as engine:
        before = os.fstat(engine.fileno())
        for chunk in iter(lambda: engine.read(1024 * 1024), b""):
            digest.update(chunk)
        after = path.stat()
        require(os.path.samestat(before, after) and before.st_mtime_ns == after.st_mtime_ns
                and before.st_size == after.st_size)
    require(digest.hexdigest() == config["sha256"].lower())
    return path, name, digest.hexdigest(), after


def unique_object(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs))
    return obj


def moves(tokens, limit):
    require(isinstance(tokens, list) and len(tokens) <= limit)
    require(all(MOVE.fullmatch(m) and m[:2] != m[2:4] for m in tokens))


def position(fen):
    require(isinstance(fen, str) and len(fen) < 160)
    pieces, turn, rights, ep, half, full = fen.split(" ")
    require(turn in ("w", "b"))
    require(rights and re.fullmatch(r"-|K?Q?k?q?", rights))
    require(ep == "-" or re.fullmatch(r"[a-h]" + ("6" if turn == "w" else "3"), ep))
    require(re.fullmatch(r"[0-9]{1,3}", half) and int(half) < 150 and re.fullmatch(r"[1-9][0-9]{0,6}", full))
    ranks = pieces.split("/")
    require(len(ranks) == 8 and pieces.count("K") == pieces.count("k") == 1)
    for rank in ranks:
        require(re.fullmatch(r"[1-8pnbrqkPNBRQK]+", rank) and not re.search(r"\d\d", rank))
        require(sum(int(ch) if ch.isdigit() else 1 for ch in rank) == 8)
    require(not re.search("[Pp]", ranks[0] + ranks[7]))
    for side in (r"[PNBRQK]", r"[pnbrqk]"):
        require(len(re.findall(side, pieces)) <= 16)


def send(fd, line):
    data = memoryview((line + "\n").encode("ascii"))
    deadline = time.monotonic() + 15
    while data:
        left = deadline - time.monotonic()
        require(left > 0 and select.select([], [fd], [], left)[1])
        data = data[os.write(fd, data):]


class Session:
    def __init__(self, engine, name, digest):
        self.child = engine.stdin.fileno()
        self.output = engine.stdout.fileno()
        self.name = name
        self.digest = digest
        self.hello = []
        self.memory = None
        self.command = None
        self.allowed = []
        self.bestmove = None
        self.received = 0
        self.phase("hello", 15)

    def phase(self, state, seconds=15):
        self.state = state
        self.deadline = time.monotonic() + seconds

    def request(self, line):
        job = json.loads(line, object_pairs_hook=unique_object)
        if job == {"type": "quit"}:
            return False
        require(self.state == "idle" and isinstance(job, dict) and set(job) == SEARCH_FIELDS)
        require(job["type"] == "search" and job["network"] == NETWORK
                and job["engine"] == self.name and job["sha256"] == self.digest)
        nodes, memory = job["nodes"], job["hashMB"]
        require(type(nodes) is int and 1 <= nodes <= 12_000_000)
        require(type(memory) is int and memory in (16, 32, 64, 128, 256, 512))
        position(job["fen"])
        moves(job["moves"], 20_000)
        moves(job["allowed"], 256)
        require(len(set(job["allowed"])) == len(job["allowed"]))
        self.allowed = job["allowed"]
        prefix = " moves " + " ".join(job["moves"]) if job["moves"] else ""
        roots = " searchmoves " + " ".join(self.allowed) if self.allowed else ""
        self.command = f"position fen {job['fen']}{prefix}\ngo nodes {nodes}{roots}"
        self.phase("sync")
        self.received = 0
        if self.memory != memory:
            send(self.child, "setoption name UCI_ShowWDL value true\nsetoption name Threads value 1\n"
                 f"setoption name Hash value {memory}\nsetoption name MultiPV value 1")
            self.memory = memory
        send(self.child, "ucinewgame\nisready")
        return True

    def response(self, line):
        self.received += len(line) + 1
        require(self.received <= 2_097_152)
        if self.state == "hello":
            require(self.received <= 65_536)
            if line == "uciok":
                names = [x[8:] for x in self.hello if x.startswith("id name ")]
                require(names == [self.name])
                networks = [x for x in self.hello if re.match("option +name +EvalFile", x, re.IGNORECASE)]
                require(networks == [f"option name EvalFile type string default {NETWORK}"])
                for option in OPTIONS:
                    require(any(x.startswith(f"option name {option} type ") for x in self.hello))
                send(1, f"{COMMAND} {self.digest} {NETWORK} {self.name}")
                self.phase("idle", 300)
            elif line.startswith(("id name ", "id author ", "option name ")):
                self.hello.append(line)
            else:
                require(not line or line.startswith("Stockfish "))
            return
        if self.state in ("sync", "clearing"):
            if line.startswith("info string "):
                return
            require(line == "readyok")
            if self.state == "clearing":
                send(1, self.bestmove)
                self.bestmove = None
                self.phase("idle", 300)
            else:
                send(self.child, self.command)
                self.command = None
                self.phase("search", 180)
            return
        require(self.state == "search")
        if line.startswith("bestmove "):
            require(re.fullmatch(f"bestmove {MOVE.pattern}(?: ponder {MOVE.pattern})?", line))
            require(not self.allowed or line.split()[1] in self.allowed)
            self.allowed = []
            # Remove the last board and clear search state while idle. Only
            # release bestmove once the child acknowledges this boundary.
            self.bestmove = line
            self.phase("clearing")
            send(self.child, "position startpos\nucinewgame\nisready")
        else:
            require(line.startswith("info "))
            send(1, line)

    def run(self):
        # Keep reading the client during setup and search so EOF and quit take effect.
        for fd in (1, self.child):
            os.set_blocking(fd, False)
        pending = {0: bytearray(), self.output: bytearray()}
        send(self.child, "uci")
        while True:
            left = self.deadline - time.monotonic()
            require(left > 0)
            for fd in select.select(list(pending), [], [], left)[0]:
                data = os.read(fd, 8192)
                if not data:
                    require(fd == 0 and not pending[fd])
                    return
                buffer = pending[fd]
                buffer.extend(data)
                limit = 196_608 if fd == 0 else 65_535
                while b"\n" in buffer:
                    end = buffer.index(10)
                    require(end <= limit and time.monotonic() < self.deadline)
                    line = buffer[:end].decode("ascii")
                    del buffer[:end + 1]
                    require(line.isprintable())
                    if fd == 0:
                        if not self.request(line):
                            return
                    else:
                        self.response(line)
                require(len(buffer) <= limit)


def run():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--config", type=Path, default=Path(CONFIG))
    parser.add_argument("--local-test", action="store_true")
    args = parser.parse_args()
    original = os.environ.get("SSH_ORIGINAL_COMMAND")
    require(original == (None if args.local_test else COMMAND))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    require(args.config.is_file() and args.config.stat().st_size <= 4096)
    config = json.loads(args.config.read_bytes(), object_pairs_hook=unique_object)
    require(set(config) == {"engine", "name", "sha256", "workers"})
    lock = (args.config.with_suffix(".lock") if args.local_test else
            Path(f"/tmp/blunderstudy-worker-{os.getuid()}.lock"))
    fd = slot(lock, config["workers"])
    try:
        engine, name, digest, identity = verified_engine(config)
        with subprocess.Popen([str(engine)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, bufsize=0, cwd="/",
                              env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"}) as child:
            try:
                launched = engine.stat()
                require(os.path.samestat(identity, launched) and identity.st_ctime_ns == launched.st_ctime_ns)
                Session(child, name, digest).run()
            finally:
                try:
                    os.write(child.stdin.fileno(), b"stop\nquit\n")
                except OSError:
                    pass
                try:
                    child.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    child.kill()
    finally:
        os.close(fd)


def interrupted(*_):
    raise InterruptedError()


if __name__ == "__main__":
    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, interrupted)
    try:
        run()
    except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
        # SSH callers see a closed stream. Never report request data or paths.
        raise SystemExit(1)
