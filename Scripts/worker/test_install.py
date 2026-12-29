"""Installation tests use temporary paths and simulated Linux account tools."""
import base64
from contextlib import redirect_stdout, redirect_stderr
import hashlib
from io import StringIO
import json
from pathlib import Path
import stat
import subprocess
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import call, patch

import install


def public_line():
    # A synthetic wire-format fixture. No SSH credentials are used.
    body = b"\0\0\0\x0bssh-ed25519\0\0\0\x20" + bytes(range(32))
    return b"ssh-ed25519 " + base64.b64encode(body)


class PreviewTests(unittest.TestCase):
    def test_no_side_effects_without_exact_apply_flag(self):
        with patch.object(install, "install") as create, patch.object(install, "remove") as remove, \
                patch.object(install, "account") as lookup, patch.object(install, "trusted") as access, \
                patch.object(install, "run") as run, redirect_stdout(StringIO()) as output, redirect_stderr(StringIO()):
            install.main(["install"])
            install.main(["remove"])
            self.assertEqual(output.getvalue().count("Preview only"), 2)
            install.main(["install", "--workers", "24"])
            self.assertIn("Stockfish 19 slots 24", output.getvalue())
            for argv in (["remove", "--a"], ["install", "--workers", "0"], ["install", "--workers", "25"],
                         ["remove", "--persistent"], ["install", "--pers"],
                         ["install", "--hours", "8", "--persistent"],
                         ["install", "--persistent", "--hours", "24"],
                         ["install", "--hours", "0"], ["install", "--hours", "25"]):
                with self.assertRaises(SystemExit):
                    install.main(argv)
            with patch("install.sys.platform", "linux"), patch("install.os.geteuid", return_value=501):
                with self.assertRaisesRegex(ValueError, "root"):
                    install.main(["install", "--apply"])
            for task in create, remove, lookup, access, run:
                task.assert_not_called()

    def test_persistence_requires_explicit_choice(self):
        for options, lifetime in [([], "8 hours"), (["--hours", "24"], "24 hours"),
                                  (["--persistent"], "until revoked")]:
            with redirect_stdout(StringIO()) as output, patch.object(install, "install") as create:
                install.main(["install", *options])
                self.assertIn("key lifetime " + lifetime, output.getvalue())
                create.assert_not_called()

    def test_only_none_omits_expiry(self):
        for invalid in ("", '20990101000000Z",pty', "20990101000000"):
            with self.assertRaisesRegex(ValueError, "expiry"):
                install.authorized_key(public_line(), invalid, "100.64.0.1")

    def test_only_one_ed25519_public_key_without_supplied_options(self):
        key = public_line()
        for bad in (b"", b"ssh-ed25519 ###", b"ssh-ed25519 YWJj", b"ssh-rsa " + key,
                    b"command=x " + key, key + b"\n" + key, key + b"\rcommand=test", key[:24]):
            with self.assertRaises(ValueError):
                install.authorized_key(bad, "20990101000000Z", "100.64.0.1")

    def test_bind_one_private_client_and_reject_other_sources(self):
        for address in ("10.1.2.3", "172.31.0.1", "192.168.0.1", "100.127.255.254"):
            auth = install.authorized_key(public_line(), "20990101000000Z", address)
            self.assertIn(f'from="{address}/32",'.encode(), auth)
        for bad in (None, "", "*", "10.0.0.0/8", "172.32.0.1", "100.63.0.1", "100.128.0.1",
                    "8.8.8.8", "127.0.0.1", "::1", "10.0.0.2,10.0.0.3", '10.0.0.2",pty'):
            with self.assertRaises(ValueError):
                install.authorized_key(public_line(), "20990101000000Z", bad)

    def test_reject_writable_ancestor_symlink_untrusted_owner_and_setid(self):
        directory = SimpleNamespace(st_uid=0, st_mode=stat.S_IFDIR | 0o755)
        binary = SimpleNamespace(st_uid=0, st_mode=stat.S_IFREG | 0o755)
        with patch.object(Path, "lstat", side_effect=[directory, directory, binary]):
            install.trusted(Path("/opt/stockfish"), executable=True)
        for bad, owner, index in ((stat.S_IFDIR | 0o775, 0, 1), (stat.S_IFLNK | 0o777, 0, 1),
                                  (stat.S_IFREG | 0o4755, 0, 2), (stat.S_IFREG | 0o644, 0, 2),
                                  (stat.S_IFREG | 0o755, 501, 2)):
            path = [directory, directory, binary]
            path[index] = SimpleNamespace(st_uid=owner, st_mode=bad)
            with patch.object(Path, "lstat", side_effect=path), self.assertRaises(ValueError):
                install.trusted(Path("/opt/stockfish"), executable=True)


class HostSimulatorTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.home, self.app, self.etc = root / "home", root / "opt/current", root / "etc/current"
        self.app.parent.mkdir()
        self.etc.parent.mkdir()
        self.auth = self.home / ".ssh/authorized_keys"
        engine, key, server = root / "engine", root / "worker.pub", root / "serve.py"
        engine.write_bytes(b"dummy")
        key.write_bytes(public_line() + b" unused comment\n")
        server.write_bytes(b"# synthetic server")
        self.args = SimpleNamespace(public_key=key, engine=engine, workers=1, hours=8, persistent=False,
                                    client_ip="100.64.0.1",
                                    sha256=hashlib.sha256(b"dummy").hexdigest())
        self.user = SimpleNamespace(pw_uid=150, pw_gid=151, pw_dir=str(self.home), pw_shell="/bin/sh")
        self.present = False

        def command(tool, *args, **kwargs):
            if tool == "/usr/sbin/useradd":
                self.assertFalse(self.auth.exists())
                self.present = True
            elif tool == "/usr/sbin/userdel":
                self.assertFalse(self.auth.exists())
                self.present = False
            else:
                self.fail("Unexpected host command")

        def lookup(_):
            if not self.present:
                raise KeyError()
            return self.user

        def mock(target, **kwargs):
            task = patch(target, **kwargs)
            self.addCleanup(task.stop)
            return task.start()

        for name, path in (("APP", self.app), ("ETC", self.etc), ("HOME", self.home), ("SERVER", server)):
            mock("install." + name, new=path)
        mock("install.trusted")
        mock("install.pwd.getpwnam", side_effect=lookup)
        mock("install.grp.getgrnam", side_effect=KeyError)
        self.run = mock("install.run", side_effect=command)
        mock("install.print")

    def test_installer_does_not_replace_existing_files_or_follow_directory_links(self):
        previous = self.app.parent / "previous"
        previous.mkdir()
        marker = previous / "installed.json"
        marker.touch()
        for folder in (self.app, self.etc, self.home):
            folder.symlink_to(previous)
            with self.assertRaisesRegex(ValueError, "destination already exists"):
                install.install(self.args)
            self.assertTrue(folder.is_symlink() and marker.exists())
            folder.unlink()
        self.run.assert_not_called()

    def test_restricted_install_and_revoke(self):
        install.install(self.args)
        self.assertTrue(self.present)
        self.run.assert_called_once_with("/usr/sbin/useradd", "--system", "--user-group", "--no-create-home",
                                         "--home-dir", str(self.home), "--shell", "/bin/sh", "--password", "!",
                                         "blunderstudy")
        auth = self.auth.read_text()
        self.assertRegex(auth, r'^restrict,from="100\.64\.0\.1/32",expiry-time="\d{14}Z",command="test ')
        self.assertIn(r'\"$SSH_ORIGINAL_COMMAND\" = blunderstudy-worker-v1', auth)
        self.assertIn('/usr/bin/python3 -I -B /opt/blunderstudy/serve.py --config /etc/blunderstudy/worker.json"', auth)
        self.assertTrue(auth.endswith(public_line().decode() + "\n"))
        self.assertNotIn("comment", auth)
        config = json.loads((self.etc / "worker.json").read_text())
        self.assertEqual(config, dict(engine=str(self.args.engine), sha256=self.args.sha256,
                                      name="Stockfish 19", workers=1))
        for path in (self.home, self.app, self.etc, self.auth, self.etc / "worker.json", self.app / "serve.py"):
            self.assertFalse(path.stat().st_mode & 0o022)
        install.remove()
        self.assertEqual(self.run.call_args, call("/usr/sbin/userdel", "blunderstudy"))
        self.assertFalse(self.present)
        self.assertFalse(any(folder.exists() for folder in (self.home, self.app, self.etc)))
        self.assertTrue(self.args.engine.exists() and self.args.public_key.exists())

    def test_persistent_install_only_omits_expiry_and_can_be_revoked(self):
        with patch("install.sys.platform", "linux"), patch("install.os.geteuid", return_value=0), \
                patch("install.os.umask"):
            install.main(["install", "--apply", "--persistent", "--client-ip", self.args.client_ip,
                          "--engine", str(self.args.engine), "--public-key", str(self.args.public_key),
                          "--sha256", self.args.sha256])
        auth = self.auth.read_bytes()
        timed = install.authorized_key(public_line(), "20990101000000Z", self.args.client_ip)
        self.assertEqual(auth, timed.replace(b'expiry-time="20990101000000Z",', b""))
        self.assertTrue(auth.startswith(b'restrict,from="100.64.0.1/32",command="test '))
        self.assertFalse(self.auth.stat().st_mode & 0o022)
        install.remove()
        self.assertFalse(self.auth.exists() or self.present)

    def test_refuse_wrong_digest_collisions_and_existing_account(self):
        self.args.sha256 = "0" * 64
        with self.assertRaisesRegex(ValueError, "digest"):
            install.install(self.args)
        self.args.sha256 = hashlib.sha256(b"dummy").hexdigest()
        self.present = True
        with self.assertRaisesRegex(ValueError, "existing account"):
            install.install(self.args)
        self.app.symlink_to(self.app.parent / "missing")
        with self.assertRaisesRegex(ValueError, "already exists"):
            install.install(self.args)
        self.run.assert_not_called()

    def test_cleanup_after_failed_user_creation(self):
        self.run.side_effect = subprocess.CalledProcessError(1, "simulated")
        with self.assertRaises(subprocess.CalledProcessError):
            install.install(self.args)
        self.assertFalse(any(folder.exists() for folder in (self.home, self.app, self.etc)))

    def test_unexpected_account_never_activates_the_key(self):
        self.user.pw_shell = "/bin/false"
        with self.assertRaisesRegex(ValueError, "Unexpected service account"):
            install.install(self.args)
        self.assertFalse(self.present)
        self.assertFalse(any(folder.exists() for folder in (self.home, self.app, self.etc)))

    def test_teardown_rejects_changed_account_or_foreign_files(self):
        install.install(self.args)
        self.user.pw_uid += 1
        with self.assertRaisesRegex(ValueError, "marker"):
            install.remove()
        self.user.pw_uid -= 1
        extra = self.home / "foreign"
        extra.touch()
        with self.assertRaisesRegex(ValueError, "Unexpected contents"):
            install.remove()
        self.assertTrue(extra.exists() and self.auth.exists())
        self.assertEqual(self.run.call_count, 1)

    def test_revoke_first_and_retry_busy_user_without_force(self):
        install.install(self.args)
        with patch("install.run", side_effect=subprocess.CalledProcessError(8, "busy")):
            with self.assertRaises(subprocess.CalledProcessError):
                install.remove()
        self.assertFalse(self.auth.exists())
        self.assertTrue(self.present)
        install.remove()
        self.assertFalse(self.present)
