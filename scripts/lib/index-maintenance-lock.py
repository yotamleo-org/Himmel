#!/usr/bin/env python3
"""Portable family lock and durable SQLite maintenance lifecycle.

Normal launchers may wrap a command with 'lock --shared'; maintenance uses
'run' for a continuous exclusive lifetime. Manual recovery steps each lock
exclusively and retain the marker between invocations. Scheduler resume hooks
must be idempotent: recovery can repeat a hook if the owner dies before recording
completion.
"""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time

SQLITE_BUSY = 5
SQLITE_LOCKED = 6


class Refusal(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def refuse(code, message):
    raise Refusal(code, message)


def canonical(path):
    return Path(os.path.realpath(path))


def present(path):
    try:
        path.lstat()
        return True
    except FileNotFoundError:
        return False


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def atomic_json(path, data):
    fd, name = tempfile.mkstemp(prefix=".maintenance-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(data, out, sort_keys=True)
            out.write("\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(name, path)
        sync_dir(path.parent)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def read_json(path):
    if not stat.S_ISREG(path.lstat().st_mode) or path.stat().st_mode & 0o077:
        refuse(6, f"not a private regular lifecycle file: {path}")
    with path.open(encoding="utf-8") as source:
        return json.load(source)


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def sqlite_open(path, immutable=False):
    uri = path.as_uri() + ("?mode=ro&immutable=1" if immutable else "?mode=rw")
    return contextlib.closing(sqlite3.connect(uri, uri=True, timeout=0))


def integrity(path, immutable=False):
    with sqlite_open(path, immutable) as db:
        if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            refuse(6, f"integrity check failed: {path}")


def sidecars(db):
    return [Path(str(db) + suffix) for suffix in ("-wal", "-shm")]


def check_holders(db, allow_missing=False):
    """The injected inspector must exit 0 with whitespace-delimited PIDs."""
    injected = os.environ.get("INDEX_MAINTENANCE_HOLDER_CMD")
    for path in [db, *sidecars(db)]:
        try:
            if not present(path):
                if path == db and not allow_missing:
                    refuse(4, f"DB disappeared during holder inspection: {path}")
                continue
            if not stat.S_ISREG(path.lstat().st_mode):
                refuse(4, f"not a regular DB or sidecar: {path}")
            if injected:
                cmd = [*shlex.split(injected), str(path)]
            elif sys.platform == "darwin":
                cmd = ["lsof", "-t", str(path)]
            elif sys.platform.startswith("linux"):
                cmd = ["fuser", str(path)]
            else:
                refuse(4, "unsupported holder inspection platform")
            result = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            if not injected and result.returncode == 1 and not (
                    result.stdout.strip() or result.stderr.strip()):
                continue
            stderr = result.stderr.strip()
            if not injected and sys.platform.startswith("linux") and stderr == str(path) + ":":
                stderr = ""
            if result.returncode != 0 or stderr:
                refuse(4, f"holder inspection failed for {path}: {result.stderr.strip()}")
            pids = {int(pid) for pid in result.stdout.split()} - {os.getpid()}
        except (OSError, ValueError, subprocess.SubprocessError) as err:
            refuse(4, f"cannot inspect holders of {path}: {err}")
        if pids:
            refuse(3, f"foreign holders of {path}: {sorted(pids)}")


def check_disk(db, backup, temp):
    total = sum(p.stat().st_size for p in [db, *sidecars(db)] if present(p))
    budgets = {}
    for path, work, copy in ((db.parent, 25, 0), (temp, 25, 0), (backup, 0, 12)):
        try:
            info = os.statvfs(path)
            free = info.f_bavail * info.f_frsize
            if "INDEX_MAINTENANCE_FREE_BYTES" in os.environ:
                free = min(free, int(os.environ["INDEX_MAINTENANCE_FREE_BYTES"]))
            device = path.stat().st_dev
        except (OSError, ValueError) as err:
            refuse(5, f"cannot measure disk budget at {path}: {err}")
        old_free, old_work, old_copy, _ = budgets.get(device, (free, 0, 0, path))
        budgets[device] = (min(free, old_free), max(work, old_work), copy + old_copy, path)
    for free, work, copy, path in budgets.values():
        if free * 10 < total * (work + copy):
            refuse(5, f"insufficient disk at {path}: {free} free for {total} DB bytes")


@contextlib.contextmanager
def family_lock(path, shared, timeout):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
            refuse(4, f"not a private regular lock file: {path}")
        deadline = time.monotonic() + timeout
        while True:  # t13b-ok: bounded monotonic deadline lock retry
            try:
                fcntl.flock(fd, (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    refuse(3, f"maintenance lock busy: {path}")
                time.sleep(min(.1, max(0, deadline - time.monotonic())))
        yield fd
    finally:
        os.close(fd)


class Maintenance:
    def __init__(self, args):
        self.args = args
        original = Path(os.path.abspath(args.db))
        if present(original):
            mode = original.stat().st_mode if args.action in ("lock", "check-lock") else original.lstat().st_mode
            if not stat.S_ISREG(mode):
                refuse(2, "DB must be a regular file (non-symlink for maintenance)")
        elif args.action != "rollback":
            refuse(2, "DB must exist")
        self.db = canonical(original)
        self.backup_dir = canonical(args.backup_dir) if args.backup_dir else None
        manifest = Path(args.manifest) if args.manifest else None
        self.manifest = canonical(manifest.parent) / manifest.name if manifest else None
        self.temp = canonical(os.environ.get("HIMMEL_TMP_ROOT") or tempfile.gettempdir())
        local = original.parent / ".maintenance.marker"
        real = self.db.parent / ".maintenance.marker"
        if args.family == "qmd":
            cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
            family = Path(os.environ.get("QMD_MAINTENANCE_MARKER") or
                          cache / "qmd/.maintenance.lock.marker")
        else:
            family = Path(os.environ.get("HERMES_MAINTENANCE_MARKER") or real)
        family = canonical(family.parent) / family.name
        self.markers = list(dict.fromkeys([family, canonical(local.parent) / local.name, real]))
        stem = family.name[:-7] if family.name.endswith(".marker") else family.name
        self.lock = family.with_name(stem if stem.endswith(".lock") else stem + ".lock")
        databases = {self.db, *sidecars(self.db)}
        coordination = {*self.markers, self.lock}
        if (databases & coordination or self.lock in self.markers or
                self.manifest in databases | coordination):
            refuse(2, "lifecycle paths overlap DB, markers, or lock")
        self.data = None

    def clear_required(self):
        for marker in self.markers:
            if present(marker):
                refuse(3, f"maintenance active: {marker}")

    def finish_markers(self):
        self.load()
        for marker in reversed(self.markers):
            if present(marker):
                marker.unlink()
                sync_dir(marker.parent)

    def preflight(self):
        check_holders(self.db)
        if not self.backup_dir.is_dir() or not os.access(self.backup_dir, os.W_OK | os.X_OK):
            refuse(5, "backup directory must exist and be writable")
        check_disk(self.db, self.backup_dir, self.temp)

    def hook(self, cmd):
        if cmd and subprocess.run(["bash", "-c", cmd]).returncode:
            refuse(6, "scheduler hook failed")

    def enter(self):
        self.clear_required()
        if not self.args.approval:
            refuse(2, "explicit --approval is required")
        if present(self.manifest):
            refuse(2, "manifest already exists; use a new lifecycle manifest")
        self.data = {
            "family": self.args.family, "db": str(self.db), "owner_pid": os.getpid(),
            "started_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "manifest": str(self.manifest), "phase": "entered",
            "resume_cmd": self.args.resume_cmd,
        }
        atomic_json(self.manifest, self.data)
        for marker in self.markers:
            marker.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            atomic_json(marker, self.data)
        self.hook(self.args.quiesce_cmd)

    def load(self):
        self.data = read_json(self.manifest)
        if (self.data["family"], self.data["db"], self.data["manifest"]) != (
                self.args.family, str(self.db), str(self.manifest)):
            refuse(6, "manifest does not match this maintenance context")
        for marker in self.markers:
            if not present(marker) and self.args.action in ("leave", "recover") and (
                    self.args.force_after_verify or self.data["phase"] in ("leaving", "resume_pending")):
                continue
            meta = read_json(marker)
            for key in ("family", "db", "manifest", "started_at"):
                if meta[key] != self.data[key]:
                    refuse(6, f"marker does not match manifest: {marker}")

    def save(self, phase, **values):
        self.data.update(phase=phase, **values)
        atomic_json(self.manifest, self.data)

    def backup(self):
        if self.data["phase"] != "entered":
            refuse(6, "backup requires a fresh entered lifecycle")
        self.preflight()
        with sqlite_open(self.db) as source:
            busy, _, _ = source.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            if busy:
                refuse(3, "WAL checkpoint is busy")
            fd, name = tempfile.mkstemp(prefix="index-backup-", suffix=".sqlite", dir=self.backup_dir)
            os.close(fd)
            artifact = Path(name)
            with contextlib.closing(sqlite3.connect(artifact, timeout=0)) as dest:
                def progress(status, _remaining, _total):
                    if status in (SQLITE_BUSY, SQLITE_LOCKED):
                        refuse(3, "SQLite backup is busy")
                source.backup(dest, progress=progress)
            integrity(artifact, immutable=True)
        check_holders(self.db)
        original = digest(self.db)
        with artifact.open("wb") as dest, self.db.open("rb") as source:
            shutil.copyfileobj(source, dest)
            dest.flush()
            os.fsync(dest.fileno())
        sync_dir(artifact.parent)
        integrity(artifact, immutable=True)
        if digest(artifact) != original:
            refuse(6, "backup digest mismatch")
        self.save("backed_up", backup=str(artifact), sha256=original)

    def verified_backup(self):
        artifact = Path(self.data["backup"])
        if not stat.S_ISREG(artifact.lstat().st_mode) or artifact.stat().st_mode & 0o077:
            refuse(6, "backup must be a private regular file")
        if digest(artifact) != self.data["sha256"]:
            refuse(6, "backup digest mismatch")
        integrity(artifact, immutable=True)
        return artifact

    def verify(self):
        self.verified_backup()
        check_holders(self.db)
        integrity(self.db)
        self.save("verified")

    def rollback(self):
        artifact = self.verified_backup()
        check_holders(self.db, allow_missing=True)
        fd, name = tempfile.mkstemp(prefix=".restore-", dir=self.db.parent)
        try:
            with os.fdopen(fd, "wb") as dest, artifact.open("rb") as source:
                shutil.copyfileobj(source, dest)
                dest.flush()
                os.fsync(dest.fileno())
            if digest(Path(name)) != self.data["sha256"]:
                refuse(6, "restore digest mismatch")
            integrity(Path(name), immutable=True)
            check_holders(self.db, allow_missing=True)
            for path in sidecars(self.db):
                if present(path):
                    path.unlink()
            os.replace(name, self.db)
            sync_dir(self.db.parent)
            integrity(self.db, immutable=True)
            if digest(self.db) != self.data["sha256"]:
                refuse(6, "restored DB digest mismatch")
            self.save("rolled_back")
        finally:
            if os.path.exists(name):
                os.unlink(name)

    def leave(self):
        if self.data["phase"] == "resume_pending":
            self.clear_required()
            return self.data.get("resume_cmd")
        phase = self.data.get("verified_phase") if self.data["phase"] == "leaving" else self.data["phase"]
        if phase == "left":
            refuse(6, "maintenance manifest has already been closed")
        if phase not in ("verified", "rolled_back") and not self.args.force_after_verify:
            refuse(6, "verify or rollback before leave")
        if "backup" in self.data:
            self.verified_backup()
        elif phase != "entered":
            refuse(6, "no verified backup recorded")
        check_holders(self.db)
        integrity(self.db, immutable=phase == "rolled_back")
        if phase == "rolled_back" and digest(self.db) != self.data["sha256"]:
            refuse(6, "rolled-back DB no longer matches backup")
        resume = self.data.get("resume_cmd")
        self.save("leaving", verified_phase=phase)
        self.finish_markers()
        self.save("resume_pending")
        return resume

    def validate_shared(self):
        self.clear_required()
        fd = int(os.environ["INDEX_MAINTENANCE_LOCK_FD"])
        if fd < 3 or not os.path.samestat(os.fstat(fd), self.lock.lstat()):
            refuse(3, "inherited maintenance lock does not match the family")
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)

    def execute(self, fd):
        a = self.args
        if a.action == "lock":
            self.clear_required()
            env = dict(os.environ)
            env.pop("INDEX_MAINTENANCE_LOCK_FD", None)
            if a.shared:
                env["INDEX_MAINTENANCE_LOCK_FD"] = str(fd)
            rc = subprocess.run(a.child, env=env, pass_fds=(fd,)).returncode
            return (rc if rc >= 0 else 128 - rc), None
        if a.action == "preflight":
            self.clear_required()
            self.preflight()
        elif a.action in ("check-holders", "check-disk"):
            if a.action == "check-holders":
                check_holders(self.db)
            else:
                check_disk(self.db, self.backup_dir, self.temp)
        elif a.action in ("enter", "run"):
            self.enter()
            if a.action == "run":
                self.backup()
                check_holders(self.db)
                self.verified_backup()
                self.save("running")
                env = dict(os.environ, INDEX_MAINTENANCE_OWNER="1")
                env.pop("QMD_MAINTENANCE_MIGRATE_V3", None)
                if a.allow_v3_migrate:
                    env["QMD_MAINTENANCE_MIGRATE_V3"] = "1"
                rc = subprocess.run(a.child, env=env, pass_fds=(fd,)).returncode
                if rc:
                    refuse(rc if rc > 0 else 128 - rc, "maintenance child failed; marker retained")
                self.verify()
                return 0, self.leave()
        else:
            self.load()
            if a.action == "backup":
                self.backup()
            elif a.action == "verify":
                self.verify()
            elif a.action == "rollback":
                self.rollback()
            elif a.action in ("leave", "recover"):
                return 0, self.leave()
        return 0, None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("preflight", "run", "enter", "backup", "verify",
                        "rollback", "leave", "recover", "check-holders", "check-disk", "lock", "check-lock"))
    parser.add_argument("--family", choices=("qmd", "hermes"), required=True)
    parser.add_argument("--db", required=True)
    parser.add_argument("--backup-dir")
    parser.add_argument("--manifest")
    parser.add_argument("--approval")
    parser.add_argument("--timeout-secs", type=float, default=0)
    parser.add_argument("--shared", action="store_true")
    parser.add_argument("--refusal-code", type=int, default=3, choices=(3, 10))
    parser.add_argument("--allow-v3-migrate", action="store_true")
    parser.add_argument("--force-after-verify", action="store_true")
    parser.add_argument("--quiesce-cmd")
    parser.add_argument("--resume-cmd", help="idempotent command to restore saved scheduler state")
    parser.add_argument("--scheduler-hook", help="executable invoked with quiesce or idempotent resume")
    argv = sys.argv[1:]
    child = []
    if "--" in argv:
        i = argv.index("--")
        argv, child = argv[:i], argv[i + 1:]
    args = parser.parse_args(argv)
    args.child = child
    if args.scheduler_hook:
        if args.quiesce_cmd or args.resume_cmd:
            parser.error("--scheduler-hook cannot be combined with explicit hook commands")
        args.quiesce_cmd = shlex.quote(args.scheduler_hook) + " quiesce"
        args.resume_cmd = shlex.quote(args.scheduler_hook) + " resume"
    if args.action == "recover":
        args.force_after_verify = True
    if args.action in ("run", "lock") and not child:
        parser.error("run/lock requires -- <child command>")
    if args.action in ("preflight", "run", "backup", "check-disk") and not args.backup_dir:
        parser.error("--backup-dir required")
    if args.action not in ("preflight", "lock", "check-lock", "check-holders", "check-disk") and not args.manifest:
        parser.error("--manifest required")
    if not 0 <= args.timeout_secs <= 3600:
        parser.error("--timeout-secs must be between 0 and 3600")
    try:
        maintenance = Maintenance(args)
        if args.action == "check-lock":
            maintenance.validate_shared()
            return 0
        with family_lock(maintenance.lock, args.action == "lock" and args.shared, args.timeout_secs) as fd:
            rc, resume = maintenance.execute(fd)
            if maintenance.data and maintenance.data["phase"] == "resume_pending":
                if resume:
                    try:
                        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
                    except BlockingIOError:
                        refuse(3, "scheduler resume deferred: family lock reacquired by another owner")
                    maintenance.clear_required()
                    maintenance.hook(resume)
                maintenance.save("left")
        return rc
    except Refusal as err:
        print(f"index-maintenance: {err}", file=sys.stderr)
        return args.refusal_code if err.code == 3 and args.action == "lock" else err.code
    except (OSError, ValueError, KeyError, sqlite3.Error) as err:
        print(f"index-maintenance: {err}", file=sys.stderr)
        return 6


if __name__ == "__main__":
    sys.exit(main())
