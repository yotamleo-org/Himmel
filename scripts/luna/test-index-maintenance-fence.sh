#!/usr/bin/env bash
# Promise: Maintenance fence blocks concurrent readers, verifies backups, and preserves crash markers.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
root=$(mktemp -d -t index-maintenance-test.XXXXXX) || exit 1
trap 'rm -rf "$root"' EXIT
python3 -I - "$HERE" "$root" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import time
import unittest

here, root = map(Path, sys.argv[1:])
scripts = here.parent
lock = scripts / "lib/index-maintenance-lock.py"
python = sys.executable


class Fence(unittest.TestCase):
    def setUp(self):
        self.work = root / self._testMethodName
        self.work.mkdir()
        self.db = self.work / "index.sqlite"
        self.backup = self.work / "backups"
        self.backup.mkdir()
        self.manifest = self.work / "manifest.json"
        self.marker = self.work / ".maintenance.marker"
        self.family_marker = self.work / "family.marker"
        self.env = {"PATH": os.environ["PATH"], "HOME": str(self.work),
                    "XDG_CACHE_HOME": str(self.work / "cache"),
                    "XDG_CONFIG_HOME": str(self.work / "config"),
                    "QMD_MAINTENANCE_MARKER": str(self.family_marker),
                    "INDEX_PATH": str(self.db), "QMD_INDEX_PATH": str(self.db),
                    "HIMMEL_TMP_ROOT": str(self.work)}
        with sqlite3.connect(self.db) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE contents (value TEXT)")
            db.execute("INSERT INTO contents VALUES ('original')")
        db.close()
        self.original = self.digest()
        self.args = ["--family", "qmd", "--db", str(self.db),
                     "--backup-dir", str(self.backup), "--manifest", str(self.manifest)]
        self.procs = []

    def tearDown(self):
        for proc in self.procs:
            if proc.returncode is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            proc.wait()

    def digest(self):
        return hashlib.sha256(self.db.read_bytes()).hexdigest()

    def command(self, action, *args, **kwargs):
        return subprocess.run([python, "-I", str(lock), action, *self.args, *args],
                              env=kwargs.get("env", self.env), capture_output=True,
                              text=True, timeout=20)

    def expect(self, rc, result):
        self.assertEqual(rc, result.returncode, result.stdout + result.stderr)

    def wait_path(self, path):
        for _ in range(200):
            if path.exists():
                return
            time.sleep(.05)
        self.fail(f"timed out waiting for {path}")

    def spawn(self, cmd):
        proc = subprocess.Popen(cmd, env=self.env, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, start_new_session=True)
        self.procs.append(proc)
        return proc

    def test_real_holder(self):
        ready = self.work / "ready"
        self.spawn([python, "-c", "import sqlite3,sys,time,pathlib; "
                    "c=sqlite3.connect(sys.argv[1]); c.execute('BEGIN'); "
                    "c.execute('SELECT * FROM contents').fetchall(); "
                    "pathlib.Path(sys.argv[2]).touch(); time.sleep(60)",
                    str(self.db), str(ready)])
        self.wait_path(ready)
        self.expect(3, self.command("preflight"))
        self.expect(3, self.command("run", "--approval", "fixture", "--", "false"))
        self.assertEqual(self.original, self.digest())

    def test_shared_lifetime(self):
        ready = self.work / "shared-ready"
        proc = self.spawn([python, "-I", str(lock), "lock", *self.args, "--shared",
                           "--", python, "-c", "import pathlib,sys,time; "
                           "pathlib.Path(sys.argv[1]).touch(); time.sleep(60)", str(ready)])
        self.wait_path(ready)
        self.expect(0, self.command("lock", "--shared", "--", "true"))
        self.expect(3, self.command("run", "--approval", "fixture", "--", "true"))
        self.assertFalse(self.marker.exists())
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
        self.expect(0, self.command("preflight"))

    def test_busy_checkpoint(self):
        # Deliberately simulate a holder missed by inspection; SQLite's busy
        # checkpoint must independently stop the mutation child.
        reader = sqlite3.connect(self.db)
        try:
            reader.execute("BEGIN")
            reader.execute("SELECT * FROM contents").fetchall()
            with sqlite3.connect(self.db) as writer:
                writer.execute("INSERT INTO contents VALUES ('committed')")
            writer.close()
            child = self.work / "child-ran"
            self.expect(3, self.command("run", "--approval", "fixture", "--",
                        "touch", str(child), env={**self.env, "INDEX_MAINTENANCE_HOLDER_CMD": "true"}))
            self.assertFalse(child.exists())
            self.assertFalse(list(self.backup.iterdir()))
        finally:
            reader.close()

    def test_quality_shared_lifetime(self):
        ready = self.work / "sqlite-ready"
        go = self.work / "go"
        stub = self.work / "bin"
        stub.mkdir()
        sqlite = stub / "sqlite3"
        sqlite.write_text(f"#!{python}\nimport pathlib,time\n"
                          f"pathlib.Path({str(ready)!r}).touch()\n"
                          f"while not pathlib.Path({str(go)!r}).exists(): time.sleep(.05)\n")
        sqlite.chmod(0o700)
        golden = self.work / "golden.jsonl"
        golden.write_text("{}\n")
        env = {**self.env, "PATH": str(stub) + os.pathsep + self.env["PATH"],
               "QMD_QUALITY_MIN_QUERIES": "1"}
        status = self.work / "quality-status"
        proc = subprocess.Popen([python, "-c",
                                 "import pathlib,subprocess,sys,time; "
                                 "p=pathlib.Path(sys.argv[1]); tmp=p.with_suffix('.tmp'); "
                                 "tmp.write_text(str(subprocess.run(sys.argv[2:]).returncode)); tmp.rename(p); "
                                 "time.sleep(60)",
                                 str(status), "bash", str(scripts / "eval/qmd-quality/qmd-quality.sh"),
                                 "--index", str(self.db), "--out", str(self.work / "eval"),
                                 "--golden", str(golden), "--modes", "vec"],
                                env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                start_new_session=True)
        self.procs.append(proc)
        try:
            self.wait_path(ready)
            self.expect(3, self.command("preflight"))
        finally:
            go.touch()
        self.wait_path(status)
        self.assertEqual(3, int(status.read_text()))

    def test_deleted_db_rollback(self):
        self.expect(1, self.command("run", "--approval", "fixture", "--",
                    python, "-c", "import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(); sys.exit(1)",
                    str(self.db)))
        self.assertFalse(self.db.exists())
        self.assertTrue(self.marker.exists())
        self.expect(0, self.command("rollback"))
        self.assertEqual(self.original, self.digest())
        self.expect(0, self.command("leave"))
        self.assertFalse(self.marker.exists())

    def test_scheduler_resume_recovery(self):
        flag = self.work / "allow-resume"
        state = self.work / "scheduler"
        self.expect(6, self.command("run", "--approval", "fixture",
                    "--quiesce-cmd", f"printf stopped > '{state}'",
                    "--resume-cmd", f"test -f '{flag}' && printf resumed > '{state}'",
                    "--", "true"))
        self.assertEqual("stopped", state.read_text())
        flag.touch()
        self.expect(0, self.command("recover"))
        self.assertEqual("resumed", state.read_text())

    def simulate_downgrade(self, mode):
        entered = self.work / "competing-marker"
        resume = self.work / "resume-ran"
        hook = self.work / "race.py"
        hook.write_text(
            "import fcntl,importlib.util,pathlib,sys\n"
            "helper,marker,mode=sys.argv[1:4]\n"
            "spec=importlib.util.spec_from_file_location('maintenance',helper)\n"
            "module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)\n"
            "real=fcntl.flock\n"
            "def flock(fd,operation):\n"
            "    downgrade=operation == (fcntl.LOCK_SH | fcntl.LOCK_NB)\n"
            "    if downgrade and mode == 'busy': raise BlockingIOError()\n"
            "    real(fd,operation)\n"
            "    if downgrade: pathlib.Path(marker).touch()\n"
            "fcntl.flock=flock\n"
            "sys.argv=[helper]+sys.argv[4:]\n"
            "sys.exit(module.main())\n")
        env = {**self.env, "QMD_MAINTENANCE_MARKER": str(entered)}
        result = subprocess.run([python, "-I", "-B", str(hook),
                                 str(scripts / "lib/index-maintenance-lock.py"), str(entered), mode,
                                 "run", *self.args, "--approval", "fixture",
                                 "--resume-cmd", f"touch '{resume}'", "--", "true"],
                                env=env, capture_output=True, text=True, timeout=20)
        self.expect(3, result)
        self.assertFalse(resume.exists())
        return entered, resume, env

    def test_resume_rechecks_markers_after_lock_downgrade(self):
        entered, _, _ = self.simulate_downgrade("marker")
        self.assertTrue(entered.exists())

    def test_busy_downgrade_recovery(self):
        entered, resume, env = self.simulate_downgrade("busy")
        self.assertFalse(entered.exists())
        self.assertEqual("resume_pending", json.loads(self.manifest.read_text())["phase"])
        self.expect(0, self.command("recover", env=env))
        self.assertTrue(resume.exists())
        self.assertEqual("left", json.loads(self.manifest.read_text())["phase"])

    def test_shared_filesystem_budget(self):
        self.expect(5, self.command("preflight", env={**self.env,
                    "INDEX_MAINTENANCE_FREE_BYTES": str(self.db.stat().st_size * 3)}))

    def test_shared_signal_status(self):
        self.expect(143, self.command("lock", "--shared", "--", python, "-c",
                    "import os,signal; os.kill(os.getpid(), signal.SIGTERM)"))

    def test_failed_inspection(self):
        self.expect(4, self.command("preflight", env={**self.env,
                    "INDEX_MAINTENANCE_HOLDER_CMD": "false"}))
        self.assertEqual(self.original, self.digest())

    def test_disk(self):
        self.expect(5, self.command("preflight", env={**self.env,
                    "INDEX_MAINTENANCE_FREE_BYTES": "1"}))
        self.assertEqual(self.original, self.digest())

    def readers(self):
        sidecars = [Path(str(self.db) + suffix) for suffix in ("-wal", "-shm")]
        initial = [p.exists() for p in sidecars]
        cfg = self.work / "config.yml"
        cfg.write_text("collections: {}\n")
        golden = self.work / "golden.jsonl"
        golden.write_text("{}\n")
        env = {**self.env, "QMD_QUALITY_MIN_QUERIES": "1"}
        commands = [
            (10, ["bash", "-c", '. "$1"; qmd_cmd status', "_",
                  str(scripts / "lib/qmd-bin.sh")]),
            (1, [python, "-I", str(here / "keyword-lag.py"), "tick",
                 "--index", str(self.db), "--state", str(self.work / "state")]),
            (3, ["node", str(scripts / "qmd/qmd-jina-gate.mjs"), str(cfg), str(self.db)]),
            (4, ["bash", str(here / "qmd-embed-model.sh"), "check", "--index", str(self.db)]),
            (10, ["bash", str(scripts / "eval/qmd-quality/qmd-quality.sh"),
                  "--index", str(self.db), "--out", str(self.work / "eval"),
                  "--golden", str(golden), "--snapshot"]),
            (10, ["bash", str(scripts / "eval/qmd-quality/qmd-quality.sh"),
                  "--index", str(self.db), "--out", str(self.work / "eval"),
                  "--golden", str(golden), "--no-snapshot"]),
        ]
        for rc, cmd in commands:
            result = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=10)
            self.expect(rc, result)
            self.assertIn("maintenance", result.stderr)
            self.assertEqual(initial, [p.exists() for p in sidecars])

    def test_crash_and_rollback(self):
        ready = self.work / "ready"
        mutate = self.work / "mutate"
        mutated = self.work / "mutated"
        scheduler = self.work / "scheduler"
        child = self.work / "child.py"
        child.write_text("import os,sqlite3,sys,time,pathlib\n"
                         "assert os.environ['INDEX_MAINTENANCE_OWNER']=='1'\n"
                         "assert os.environ['QMD_MAINTENANCE_MIGRATE_V3']=='1'\n"
                         "pathlib.Path(sys.argv[2]).touch()\n"
                         "while not pathlib.Path(sys.argv[3]).exists(): time.sleep(.05)\n"
                         "c=sqlite3.connect(sys.argv[1]); c.execute(\"UPDATE contents SET value='changed'\"); c.commit()\n"
                         "c.execute('PRAGMA wal_checkpoint(TRUNCATE)')\n"
                         "pathlib.Path(sys.argv[4]).touch()\n"
                         "time.sleep(60)\n")
        proc = self.spawn([python, "-I", str(lock), "run", *self.args,
                           "--approval", "fixture", "--allow-v3-migrate",
                           "--quiesce-cmd", f"printf stopped > '{scheduler}'",
                           "--resume-cmd", f"printf resumed > '{scheduler}'",
                           "--", python, str(child), str(self.db), str(ready),
                           str(mutate), str(mutated)])
        self.wait_path(ready)
        self.readers()
        self.assertEqual(0o600, self.marker.stat().st_mode & 0o777)
        self.assertEqual(0o600, self.family_marker.stat().st_mode & 0o777)
        self.expect(3, self.command("preflight"))
        # First kill after an actual child mutation with live sidecars.
        mutate.touch()
        self.wait_path(mutated)
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
        self.assertTrue(self.marker.exists())
        self.assertEqual("stopped", scheduler.read_text())
        self.assertNotEqual(self.original, self.digest())
        wal, shm = [Path(str(self.db) + suffix) for suffix in ("-wal", "-shm")]
        self.assertTrue(wal.exists() and shm.exists())
        self.readers()
        # The same guard refuses during recovery even with stale sidecars.
        self.expect(0, self.command("rollback"))
        self.assertFalse(wal.exists() or shm.exists())
        self.assertEqual(self.original, self.digest())
        self.readers()
        self.assertEqual("stopped", scheduler.read_text())
        self.expect(0, self.command("leave", "--force-after-verify"))
        self.assertEqual("resumed", scheduler.read_text())
        self.assertFalse(self.marker.exists())
        self.assertFalse(self.family_marker.exists())

    def test_manual_step_markers(self):
        self.expect(0, self.command("enter", "--approval", "fixture"))
        for marker in (self.family_marker, self.marker):
            meta = json.loads(marker.read_text())
            self.assertEqual("qmd", meta["family"])
            self.assertEqual(str(self.db.resolve()), meta["db"])
            self.assertEqual(0o600, marker.stat().st_mode & 0o777)
        self.expect(0, self.command("backup"))
        self.expect(0, self.command("verify"))
        self.expect(0, self.command("leave"))
        self.assertFalse(self.family_marker.exists() or self.marker.exists())

    def test_other_family_refused(self):
        self.args[1] = "hermes"
        self.expect(2, self.command("preflight"))

    def test_success_and_scheduler(self):
        state = self.work / "scheduler"
        args = ["--quiesce-cmd", f"printf stopped > '{state}'",
                "--resume-cmd", f"printf resumed > '{state}'"]
        self.expect(0, self.command("run", "--approval", "fixture", *args, "--", "true"))
        self.assertEqual("resumed", state.read_text())
        self.assertFalse(self.marker.exists())

    def test_corrupt_backup_before_child(self):
        inspector = self.work / "inspect.py"
        inspector.write_text("import pathlib,sys\n"
                             "for p in pathlib.Path(sys.argv[1]).glob('*.sqlite'): p.write_bytes(b'corrupt')\n")
        child = self.work / "child-ran"
        env = {**self.env, "INDEX_MAINTENANCE_HOLDER_CMD": f"{python} {inspector} {self.backup}"}
        self.expect(6, self.command("run", "--approval", "fixture", "--",
                    "touch", str(child), env=env))
        self.assertFalse(child.exists())
        self.assertEqual(self.original, self.digest())
        self.assertTrue(self.marker.exists())

    def test_corrupt_backup(self):
        self.expect(0, self.command("enter", "--approval", "fixture"))
        self.expect(0, self.command("backup"))
        backup = Path(json.loads(self.manifest.read_text())["backup"])
        backup.write_bytes(b"corrupt")
        self.expect(6, self.command("verify"))
        self.assertEqual(self.original, self.digest())
        self.assertTrue(self.marker.exists())


unittest.main(argv=[sys.argv[0]], verbosity=2)
PY
