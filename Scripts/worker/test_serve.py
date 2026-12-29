"""Local subprocess simulations only. Set STOCKFISH_PATH to include a real search."""
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import unittest


COMMAND = "blunderstudy-worker-v1"
FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
NETWORK = "nn-1a298aa575a0.nnue"
QUIT = b'{"type":"quit"}\n'
FAKE = """
import os, sys
from pathlib import Path
Path(__file__).with_suffix('.pid').write_text(str(os.getpid()))
print("Stockfish fake banner", flush=True)
hung = reset = ready = positioned = waiting_for_clear = False
options = {}
for cmd in sys.stdin:
    cmd = cmd.rstrip()
    if hung:
        continue
    if cmd == "uci":
        print("id name Stockfish fixture")
        for key in ("Threads", "Hash", "MultiPV", "UCI_ShowWDL"):
            print("option name", key, "type spin")
        print("option name EvalFile type string default nn-1a298aa575a0.nnue")
        print("uciok", flush=True)
    elif cmd.startswith("setoption name "):
        _, _, name, _, value = cmd.split()
        options[name] = value
    elif cmd == "ucinewgame":
        assert not waiting_for_clear
        reset = True
    elif cmd == "isready":
        assert reset
        reset, ready = False, True
        print("info string configuring", flush=True)
        if options["Hash"] == "512":
            hung = True
            continue
        print("readyok", flush=True)
    elif cmd == "position startpos":
        assert waiting_for_clear
        waiting_for_clear = False
    elif cmd.startswith("position fen "):
        assert ready
        ready, positioned = False, True
    elif cmd.startswith("go nodes"):
        assert positioned
        positioned = False
        assert options == dict(Threads="1", UCI_ShowWDL="true", MultiPV="1", Hash=options["Hash"])
        hung = cmd == "go nodes 12000000"
        print("info depth 1 score cp 0 wdl 0 1000 0 pv e2e4", flush=True)
        if not hung:
            waiting_for_clear = True
            print("bestmove e2e4", flush=True)
            if cmd == "go nodes 43":
                print("bestmove g1f3", flush=True)
    elif cmd == "quit":
        break
"""


class WorkerTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.config = Path(folder.name) / "worker.json"
        self.binary = self.config.with_name("fake")
        self.pid = self.binary.with_suffix(".pid")
        self.binary.write_text(f"#!{sys.executable}\n" + FAKE)
        self.binary.chmod(0o700)
        self.configure(self.binary, "Stockfish fixture")

    def configure(self, binary, name, workers=1):
        digest = hashlib.sha256()
        with binary.open("rb") as file:
            for data in iter(lambda: file.read(1024 * 1024), b""):
                digest.update(data)
        self.digest = digest.hexdigest()
        self.name = name
        self.config.write_text(json.dumps(dict(engine=str(binary), name=name, workers=workers, sha256=self.digest)))

    @contextmanager
    def worker(self, original=None, local=True):
        args = [sys.executable, "-I", str(Path(__file__).with_name("serve.py")), "--config", str(self.config)]
        if local:
            args.append("--local-test")
        environment = {} if original is None else {"SSH_ORIGINAL_COMMAND": original}
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              bufsize=0, env=environment) as proc:
            try:
                yield proc
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    raise
                self.assertEqual(proc.stderr.read(), b"")

    def line(self, worker):
        self.assertTrue(select.select([worker.stdout], [], [], 5)[0])
        line = worker.stdout.readline()
        self.assertTrue(line)
        return line.decode("ascii").rstrip()

    def until(self, worker, prefix):
        for _ in range(200):
            line = self.line(worker)
            if line.startswith(prefix):
                return line
        self.fail("missing response")

    def identify(self, worker):
        self.assertEqual(self.line(worker), f"{COMMAND} {self.digest} {NETWORK} {self.name}")

    def job(self, **changes):
        data = dict(type="search", fen=FEN, moves=[], nodes=4000, allowed=[], hashMB=16,
                    engine=self.name, sha256=self.digest, network=NETWORK)
        data.update(changes)
        return (json.dumps(data) + "\n").encode()

    def refused(self, worker):
        self.assertNotEqual(worker.wait(5), 0)
        self.assertEqual(worker.stdout.read(), b"")

    def test_only_exact_forced_command(self):
        for command in (None, "", COMMAND + " extra", COMMAND + "\n"):
            with self.worker(command, local=False) as worker:
                self.refused(worker)
        with self.worker(COMMAND, local=True) as worker:
            self.refused(worker)
        self.assertFalse(self.pid.exists())
        with self.worker(COMMAND, local=False) as worker:
            self.identify(worker)
            worker.stdin.write(QUIT)
            self.assertEqual(worker.wait(5), 0)

    def test_identity_mismatch_before_any_output(self):
        self.binary.write_text(self.binary.read_text() + "\n")
        with self.worker() as worker:
            self.refused(worker)
        self.assertFalse(self.pid.exists())
        self.configure(self.binary, "Stockfish wrong")
        with self.worker() as worker:
            self.refused(worker)
        self.assertTrue(self.pid.exists())
        self.configure(self.binary, "Stockfish fixture", workers=25)
        with self.worker() as worker:
            self.refused(worker)

    def test_wrong_missing_or_extra_network_rejected(self):
        for replacement in ('print("option name EvalFile type string default wrong.nnue")', "pass",
                            'print("option name EvalFile type string default nn-1a298aa575a0.nnue"); '
                            'print("option name EvalFileSmall type string default small.nnue")'):
            script = FAKE.replace('print("option name EvalFile type string default nn-1a298aa575a0.nnue")', replacement)
            self.binary.write_text(f"#!{sys.executable}\n" + script)
            self.configure(self.binary, "Stockfish fixture")
            with self.worker() as worker:
                self.refused(worker)

    def test_commands_are_narrow_and_bounded(self):
        for command in (b"setoption name Debug Log File value secret", b"go infinite", b"uci", b"quit",
                        b'{"type":"search","type":"quit"}', b'{"type":"quit","ignored":true}', b"x" * 196_609):
            with self.subTest(command=command[:24]), self.worker() as worker:
                self.identify(worker)
                worker.stdin.write(command + b"\n")
                self.refused(worker)
        for value in (dict(fen=FEN.replace("pppppppp", "9")), dict(fen=FEN.replace("KQkq", "test")),
                      dict(moves=["e2e9"]), dict(moves=["e2e4\nquit"]), dict(moves=["g1f3"] * 20001),
                      dict(nodes=0), dict(nodes=True), dict(nodes=12000001), dict(hashMB=1024),
                      dict(allowed=["e2e4", "e2e4"]), dict(allowed=["x"]), dict(allowed="e2e4"),
                      dict(engine="Stockfish other"), dict(sha256="0" * 64), dict(network="other.nnue"),
                      dict(notes="private"), dict(type="other")):
            with self.subTest(field=list(value)), self.worker() as worker:
                self.identify(worker)
                worker.stdin.write(self.job(**value))
                self.refused(worker)

    def test_concurrent_cap_and_reuse_after_disconnect(self):
        with self.worker() as first:
            self.identify(first)
            with self.worker() as second:
                self.refused(second)
        self.assertEqual(self.config.with_suffix(".lock").stat().st_size, 0)
        with self.worker() as replacement:
            self.identify(replacement)

    def test_larger_pool_accepts_the_maximum(self):
        self.configure(self.binary, "Stockfish fixture", workers=24)
        with self.worker() as worker:
            self.identify(worker)

    def test_reuse_configures_and_resets_before_each_position(self):
        with self.worker() as worker:
            self.identify(worker)
            for memory in (16, 16, 32):
                worker.stdin.write(self.job(hashMB=memory, allowed=["e2e4", "g1f3"]))
                self.assertTrue(self.line(worker).startswith("info depth "))
                self.assertEqual(self.line(worker), "bestmove e2e4")

    def test_concurrent_job_and_unexpected_or_duplicate_bestmove_rejected(self):
        with self.worker() as worker:
            self.identify(worker)
            worker.stdin.write(self.job(nodes=12000000))
            self.until(worker, "info depth")
            worker.stdin.write(self.job())
            self.refused(worker)
        for job in (self.job(allowed=["g1f3"]), self.job(nodes=43)):
            with self.worker() as worker:
                self.identify(worker)
                worker.stdin.write(job)
                self.until(worker, "info depth")
                self.refused(worker)

    def test_silent_engine_cannot_survive_disconnect_or_quit(self):
        for action in ("disconnect", "quit", "terminate", "setup"):
            with self.subTest(action=action), self.worker() as worker:
                self.identify(worker)
                worker.stdin.write(self.job(nodes=12000000, hashMB=512 if action == "setup" else 16))
                if action != "setup":
                    self.until(worker, "info depth")
                pid = int(self.pid.read_text())
                if action == "disconnect":
                    worker.stdin.close()
                elif action in ("quit", "setup"):
                    worker.stdin.write(QUIT)
                else:
                    worker.terminate()
                worker.wait(5)
                with self.assertRaises(ProcessLookupError):
                    os.kill(pid, 0)

    @unittest.skipUnless(os.environ.get("STOCKFISH_PATH"), "set STOCKFISH_PATH for local engine check")
    def test_real_engine(self):
        engine = Path(os.environ["STOCKFISH_PATH"]).resolve()
        probe = subprocess.run([str(engine)], input="uci\nquit\n", text=True, capture_output=True,
                               check=True, timeout=10)
        name = next(x[8:] for x in probe.stdout.splitlines() if x.startswith("id name "))
        self.configure(engine, name)
        with self.worker() as worker:
            self.identify(worker)
            for first, reply, memory in (("e2e4", "e7e5", 16), ("d2d4", "d7d5", 32), ("c2c4", "c7c5", 32)):
                worker.stdin.write(self.job(moves=[first], allowed=[reply], hashMB=memory))
                self.assertIn(" wdl ", self.until(worker, "info depth "))
                self.assertEqual(self.until(worker, "bestmove ").split()[1], reply)
            worker.stdin.write(QUIT)
            self.assertEqual(worker.wait(5), 0)


if __name__ == "__main__":
    unittest.main()
