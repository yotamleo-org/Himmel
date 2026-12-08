#!/usr/bin/env python3
"""Emergency brake executor (MC-1). Run as: python3 -I emergency-brake.py <verb> [opts].

Build F (freeze-only): this file contains no process-signalling call. `designate --signals on`
is refused (SIGNALS_NOT_BUILT). The one writer of the brake files under ~/.himmel/state/cp.
Linux only for the brake verbs; `bridge-txn` also runs on macOS. Stdlib only.
"""
# billed-exempt: the launch seam paths below are strings the brake gates, it makes no model call
import errno
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time

BUILD = "F"
RC_OK, RC_REFUSED, RC_USAGE, RC_PARTIAL, RC_BUSY, RC_FROZEN = 0, 1, 2, 3, 4, 5

ID_RE = re.compile(r"^brk-([0-9]+)-([0-9]{8}T[0-9]{6}Z)-([0-9a-f]{4})\Z")
TS_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\Z")
ACTOR_RE = re.compile(r"^(cli:[a-z0-9_.-]{1,64}|telegram:[0-9]{1,20})\Z")
HALT_KEYS = ["actor", "escalated_from", "gen", "hold_merges", "id", "message", "pause_launches",
             "receipt", "source", "state", "tier", "ts", "v"]
MERGE_SCRIPTS = ["merge-on-green.sh", "go.sh", "auto-go.sh", "merge-fork-pr.sh", "merge-public-on-green.sh",
                 "pr-merge.sh", "go-batch.sh", "dependabot-go.sh"]
PROTECTED_COMMS = ["systemd", "dbus-broker", "sqlite3", "gnome-keyring-d", "kwalletd5",
                   "kwalletd6", "ssh-agent", "dbus-daemon"]  # t13b-ok: a process name to spare, no service is started
DB_NAMES = ["statev2.sqlite", "statev2.sqlite-wal", "statev2.sqlite-shm", "statev2.sqlite-journal"]
SEAM_KEYS = {
    "merge": ["scripts/handover/merge-on-green.sh", "scripts/handover/chief-kit/go.sh",
              "scripts/handover/chief-kit/auto-go.sh", "scripts/handover/merge-fork-pr.sh"],
    "launch": ["scripts/handover/arm-resume.sh", "scripts/handover/chief-kit/headed-arm-worker.sh",
               "scripts/lib/claude-headless.sh", "scripts/codex/dispatch-codex-exec.sh",
               "scripts/lib/usage-preflight.sh"],
}
NOT_GATED = ["T3-native launches", "a raw gh pr merge", "dependabot-go.sh", "any run already past its gate",
             "other checkouts"]
EVENTS = {
    "soft-halt": "EMERGENCY SOFT HALT", "soft-lift": "SOFT HALT LIFTED",
    "hard-kill": "EMERGENCY HARD KILL", "resume": "RESUME AUTHORIZED",
}


class Refuse(Exception):
    def __init__(self, code, rc=RC_REFUSED, detail="", extra=None):
        Exception.__init__(self, code)
        self.code, self.rc, self.detail, self.extra = code, rc, detail, extra or {}


class StepError(Exception):
    def __init__(self, step, err, visible=False, path=""):
        Exception.__init__(self, "%s: %s" % (step, err))
        self.step, self.err, self.visible, self.path = step, err, visible, path


class Exists(Exception):
    pass



def home():
    return os.environ.get("HOME") or os.path.expanduser("~")


def cp_dir():
    return os.path.join(home(), ".himmel", "state", "cp")


def cp(*parts):
    return os.path.join(cp_dir(), *parts)


def audit_path():
    return os.path.join(home(), ".himmel", "state", "mission-control", "audit.jsonl")


def bridge_root():
    return os.environ.get("BRIDGE_ROOT") or os.path.join(home(), ".claude", "handover", "bridge")


def userdata():
    return os.environ.get("T3_USERDATA") or os.path.join(home(), ".t3", "userdata")


def chief_target_dir():
    return os.environ.get("CP_STATE_DIR") or cp_dir()


def repo_root():
    return os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def now_ts():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def id_stamp():
    return time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())


def boot_id():
    try:
        with open("/proc/sys/kernel/random/boot_id") as f:
            return f.read().strip()
    except OSError:
        return ""


def uptime_ms():
    try:
        with open("/proc/uptime") as f:
            return int(float(f.read().split()[0]) * 1000)
    except (OSError, ValueError, IndexError):
        return -1



_SEAM = {}


def seams_active():
    if "v" in _SEAM:
        return _SEAM["v"]
    ok = False
    if os.environ.get("EMERGENCY_BRAKE_FIXTURE") == "1":
        tok = os.environ.get("EMERGENCY_BRAKE_FIXTURE_TOKEN", "")
        path = os.path.join(os.path.realpath(home()), ".emergency-brake-fixture")
        try:
            st = os.lstat(path)
            if stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and (st.st_mode & 0o777) == 0o600 and tok:
                with open(path) as f:
                    ok = f.read().strip() == tok.strip()
        except OSError:
            ok = False
    _SEAM["v"] = ok
    return ok


def seam_int(name, lo, hi, default, warnings):
    if not seams_active():
        return default
    raw = os.environ.get(name)
    if raw is None:
        return default
    try:
        v = int(raw)
        if lo <= v <= hi:
            return v
    except ValueError:
        pass
    warnings.append("%s=%r out of range %d..%d; using %d" % (name, raw, lo, hi, default))
    return default


def barrier_path_ok(p):
    real_home = os.path.realpath(home())
    if not os.path.isabs(p):
        return False
    cur = "/"
    for part in [x for x in p.split("/") if x]:
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            return False
    return os.path.realpath(p) == p and (p + "/").startswith(real_home + "/")


def barrier(point, events):
    if not seams_active():
        return
    pts = [x for x in os.environ.get("EMERGENCY_BRAKE_TEST_BARRIER_POINTS", "").split(",") if x]
    fifo = os.environ.get("EMERGENCY_BRAKE_TEST_BARRIER", "")
    if point not in pts or not fifo or not barrier_path_ok(fifo):
        return
    try:
        ack = os.open(fifo + ".ack", os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        ack = None
    try:
        fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
    except OSError:
        events.append("barrier-skipped:" + point)
        if ack is not None:
            os.close(ack)
        return
    try:
        os.write(fd, (point + "\n").encode())
    except OSError:
        pass
    os.close(fd)
    if ack is None:
        events.append("barrier-timeout:" + point)
        return
    deadline = time.time() + 10
    got = False
    while time.time() < deadline:
        try:
            if os.read(ack, 64):
                got = True
                break
        except BlockingIOError:
            pass
        except OSError:
            break
        time.sleep(0.01)
    os.close(ack)
    if not got:
        events.append("barrier-timeout:" + point)



def _tmpname(path):
    d, b = os.path.split(path)
    return os.path.join(d, ".tmp-%s.%s" % (b, os.urandom(4).hex()))


def fsync_dir(d):
    try:
        fd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
    except OSError as e:
        if e.errno == errno.EACCES:
            os.sync()
            return
        raise
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _write_all(fd, data):
    n = os.write(fd, data)
    if n != len(data):
        raise OSError(errno.EIO, "short write")


def _rm_quiet(p):
    try:
        os.unlink(p)
    except OSError:
        pass


def replace(path, data):
    """replace discipline: temp, write, fsync, rename, dir fsync. Returns durable|unconfirmed."""
    tmp = _tmpname(path)
    fd = None
    step = "open"
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        step = "write"
        _write_all(fd, data)
        step = "fsync"
        os.fsync(fd)
    except OSError as e:
        if fd is not None:
            os.close(fd)
        _rm_quiet(tmp)
        raise StepError(step, e, False, path)
    os.close(fd)
    try:
        os.rename(tmp, path)
    except OSError as e:
        _rm_quiet(tmp)
        raise StepError("rename", e, False, path)
    try:
        fsync_dir(os.path.dirname(path))
    except OSError:
        return "unconfirmed"
    return "durable"


def create_once(path, data):
    """create-once discipline: temp, write, fsync, link, unlink temp, dir fsync."""
    tmp = _tmpname(path)
    fd = None
    step = "open"
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        step = "write"
        _write_all(fd, data)
        step = "fsync"
        os.fsync(fd)
    except OSError as e:
        if fd is not None:
            os.close(fd)
        _rm_quiet(tmp)
        raise StepError(step, e, False, path)
    os.close(fd)
    try:
        os.link(tmp, path)
    except OSError as e:
        _rm_quiet(tmp)
        if e.errno == errno.EEXIST:
            raise Exists(path)
        raise StepError("link", e, False, path)
    status = "durable"
    try:
        os.unlink(tmp)
    except OSError:
        status = "unconfirmed"
    try:
        fsync_dir(os.path.dirname(path))
    except OSError:
        status = "unconfirmed"
    return status


def remove(path):
    try:
        os.unlink(path)
    except OSError as e:
        raise StepError("unlink", e, False, path)
    try:
        fsync_dir(os.path.dirname(path))
    except OSError:
        return "unconfirmed"
    return "durable"


def append(path, data, truncate_torn=True, newline_prefix=False):
    """append discipline. Returns the number of torn-tail bytes removed."""
    created = not os.path.lexists(path)
    removed = 0
    if not created and (truncate_torn or newline_prefix):
        try:
            with open(path, "rb") as f:
                blob = f.read()
        except OSError as e:
            raise StepError("read", e, False, path)
        if blob and not blob.endswith(b"\n"):
            if truncate_torn:
                keep = blob.rfind(b"\n") + 1
                removed = len(blob) - keep
                try:
                    fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW)
                    try:
                        os.ftruncate(fd, keep)
                        os.fsync(fd)
                    finally:
                        os.close(fd)
                except OSError as e:
                    raise StepError("truncate", e, False, path)
            else:
                data = b"\n" + data
    step = "open"
    fd = None
    try:
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        step = "write"
        _write_all(fd, data)
        step = "fsync"
        os.fsync(fd)
    except OSError as e:
        if fd is not None:
            os.close(fd)
        raise StepError(step, e, False, path)
    os.close(fd)
    if created:
        try:
            fsync_dir(os.path.dirname(path))
        except OSError as e:
            raise StepError("dir-fsync", e, True, path)
    return removed


def jbytes(obj):
    return (json.dumps(obj, sort_keys=True, separators=(",", ":")) + "\n").encode()


def ensure_dir(d, mode=0o700):
    os.makedirs(d, mode=mode, exist_ok=True)



class Lock:
    def __init__(self, path, wait_s, shared=False):
        self.path, self.wait_s, self.shared, self.fd = path, wait_s, shared, None

    def acquire(self):
        try:
            self.fd = os.open(self.path, os.O_RDONLY | os.O_NOFOLLOW)
        except FileNotFoundError:
            try:
                ensure_dir(os.path.dirname(self.path))
                self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
            except OSError as e:
                raise Refuse("LOCK_UNAVAILABLE", RC_PARTIAL, str(e))
        except OSError as e:
            raise Refuse("LOCK_UNAVAILABLE", RC_PARTIAL, str(e))
        op = (fcntl.LOCK_SH if self.shared else fcntl.LOCK_EX) | fcntl.LOCK_NB
        deadline = time.time() + self.wait_s
        while True:  # t13b-ok: bounded by the lock deadline, returns or raises
            try:
                fcntl.flock(self.fd, op)
                return self
            except (BlockingIOError, OSError) as e:
                if not isinstance(e, BlockingIOError) and e.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
                    os.close(self.fd)
                    self.fd = None
                    raise Refuse("LOCK_UNAVAILABLE", RC_PARTIAL, str(e))
                if time.time() >= deadline:
                    os.close(self.fd)
                    self.fd = None
                    raise Refuse("LOCK_BUSY", RC_BUSY)
                time.sleep(0.02)

    def release(self):
        if self.fd is not None:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_UN)
            finally:
                os.close(self.fd)
                self.fd = None

    def __enter__(self):
        return self.acquire()

    def __exit__(self, *a):
        self.release()


def lock_free_probe(path):
    """True when a non-blocking shared lock succeeds (no live holder). None when it cannot be tested."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return True
    except OSError:
        return None
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        fcntl.flock(fd, fcntl.LOCK_UN)
        return True
    except OSError:
        return False
    finally:
        os.close(fd)



def _present(p):
    return os.path.lexists(p)


def valid_halt(o):
    if not isinstance(o, dict) or sorted(o.keys()) != HALT_KEYS:
        return False

    def isint(x):
        return isinstance(x, int) and not isinstance(x, bool)

    if not (isint(o["v"]) and o["v"] == 1 and isint(o["gen"]) and o["gen"] >= 1):
        return False
    m = ID_RE.match(o["id"]) if isinstance(o["id"], str) else None
    if not m or int(m.group(1)) != o["gen"]:
        return False
    tier, state = o["tier"], o["state"]
    if tier == "soft":
        if state != "active" or o["receipt"] is not None or o["escalated_from"] is not None:
            return False
    elif tier == "hard_kill":
        if state not in ("freezing", "frozen", "releasing") or o["receipt"] != o["id"]:
            return False
    else:
        return False
    if not (isinstance(o["ts"], str) and TS_RE.match(o["ts"])):
        return False
    if not (isinstance(o["actor"], str) and ACTOR_RE.match(o["actor"])):
        return False
    if o["source"] not in ("cli", "telegram") or not o["actor"].startswith(o["source"] + ":"):
        return False
    if not isinstance(o["message"], str):
        return False
    try:
        if len(o["message"].encode()) > 1000:
            return False
    except UnicodeEncodeError:
        return False
    if not (isinstance(o["pause_launches"], bool) and isinstance(o["hold_merges"], bool)):
        return False
    ef = o["escalated_from"]
    if ef is not None:
        em = ID_RE.match(ef) if isinstance(ef, str) else None
        if not em or int(em.group(1)) >= o["gen"]:
            return False
    return True


def _no_dup_keys(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError("duplicate key %s" % k)
        d[k] = v
    return d


def _read_file_checked(path, maxlen=8192):
    """Read a regular, non-symlink, uid-owned file. Returns bytes or raises OSError/ValueError."""
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
        raise ValueError("not a regular uid-owned file")
    if st.st_size > maxlen:
        raise ValueError("too large")
    with open(path, "rb") as f:
        return f.read(maxlen + 1)


def derive_state():
    """Returns dict {token, halt, reason}. token: none | soft:h:p:pp | hard | broken."""
    h = home()
    if not (h and os.path.isdir(h) and os.access(h, os.X_OK)):
        return {"token": "broken", "halt": None, "reason": "home unsearchable"}
    p = h
    for comp in (".himmel", "state", "cp"):
        nxt = os.path.join(p, comp)
        if _present(nxt):
            p = nxt
            continue
        if os.path.isdir(p) and os.access(p, os.X_OK):
            return {"token": "none", "halt": None, "reason": ""}
        return {"token": "broken", "halt": None, "reason": "unsearchable parent"}
    if not (os.path.isdir(p) and os.access(p, os.X_OK)):
        return {"token": "broken", "halt": None, "reason": "cp unsearchable"}
    for _ in range(3):
        r = _observe_once()
        if r is not None:
            return r
    return {"token": "broken", "halt": None, "reason": "changing"}


def _observe_once():
    halt, mf, pa = cp("HALT.json"), cp("MERGE_FREEZE"), cp("PAUSE")
    if not _present(halt):
        if _present(mf) or _present(pa):
            return {"token": "broken", "halt": None, "reason": "lone sentinel"}
        return {"token": "none", "halt": None, "reason": ""}
    try:
        b1 = _read_file_checked(halt)
        o = json.loads(b1.decode(), object_pairs_hook=_no_dup_keys)
    except (OSError, ValueError, UnicodeDecodeError) as e:
        return {"token": "broken", "halt": None, "reason": "HALT.json: %s" % e}
    if not valid_halt(o):
        return {"token": "broken", "halt": None, "reason": "HALT.json invalid"}
    if o["tier"] == "hard_kill":
        try:
            b2 = _read_file_checked(halt)
        except (OSError, ValueError):
            return None
        return {"token": "hard", "halt": o, "reason": ""} if b1 == b2 else None
    if _present(mf):
        return {"token": "broken", "halt": o, "reason": "MERGE_FREEZE present under soft"}
    pause_present = 0
    if _present(pa):
        try:
            c = _read_file_checked(pa, 4096)
        except (OSError, ValueError) as e:
            return {"token": "broken", "halt": o, "reason": "PAUSE: %s" % e}
        if c != (o["id"] + "\n").encode():
            return {"token": "broken", "halt": o, "reason": "PAUSE id mismatch"}
        pause_present = 1
    try:
        b2 = _read_file_checked(halt)
    except (OSError, ValueError):
        return None
    if b1 != b2:
        return None
    return {"token": "soft:%d:%d:%d" % (int(o["hold_merges"]), int(o["pause_launches"]), pause_present),
            "halt": o, "reason": ""}


def admission(token):
    """(merge_open, launch_open) from a state token."""
    if token == "none":
        return True, True
    if token.startswith("soft:"):
        _, h, p, pp = token.split(":")
        return h == "0", (p == "0" and pp == "0")
    return False, False


def admission_suffix(token):
    m, l = admission(token)
    return "admission: merge %s, launch %s (%s)" % ("open" if m else "refused", "open" if l else "refused", token)


def read_json_file(path, maxlen=1 << 20):
    with open(path, "rb") as f:
        blob = f.read(maxlen + 1)
    if len(blob) > maxlen:
        raise ValueError("too large")
    return json.loads(blob.decode())


def read_receipt_file(path):
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
        raise ValueError("not a regular uid-owned file")
    return read_json_file(path)


def receipt_valid(r):
    if not isinstance(r, dict) or r.get("v") != 1:
        return False
    if not (isinstance(r.get("id"), str) and ID_RE.match(r["id"]) and isinstance(r.get("gen"), int)):
        return False
    return r.get("state") in ("in_progress", "freeze_incomplete", "partial", "complete", "interrupted", "released")


def commit_integrity(dstate):
    tok, o = dstate["token"], dstate["halt"]
    if tok == "none":
        return "ok"
    if o is None:
        return dstate["reason"] or "broken"
    if o["tier"] == "soft":
        if tok.startswith("soft:"):
            pp = tok.split(":")[3]
            if (o["pause_launches"] and pp != "1") or (not o["pause_launches"] and pp != "0"):
                return "PAUSE does not match pause_launches"
            return "ok"
        return dstate["reason"] or "broken"
    if o["state"] != "frozen":
        return "HALT.json state %s" % o["state"]
    for name in ("MERGE_FREEZE", "PAUSE"):
        try:
            if _read_file_checked(cp(name), 4096) != (o["id"] + "\n").encode():
                return "%s content mismatch" % name
        except (OSError, ValueError):
            return "%s unreadable or absent" % name
    try:
        r = read_receipt_file(cp("kill-receipts", o["id"] + ".json"))
    except (OSError, ValueError):
        return "receipt unreadable or absent"
    if not receipt_valid(r) or r["id"] != o["id"] or r["gen"] != o["gen"]:
        return "receipt mismatch"
    if r["state"] in ("freeze_incomplete", "released"):
        return "receipt state %s" % r["state"]
    return "ok"



def audit(rec):
    rec = dict(rec)
    rec.setdefault("ts", now_ts())
    p = audit_path()
    try:
        ensure_dir(os.path.dirname(p))
        append(p, jbytes(rec), truncate_torn=False, newline_prefix=True)
    except (StepError, OSError):
        pass



def parse_id(s):
    m = ID_RE.match(s) if isinstance(s, str) else None
    return (int(m.group(1)), m.group(2), m.group(3)) if m else None


def read_ledger(path):
    """Returns (max_gen, torn_bytes, status). status: ok|absent|unreadable|corrupt."""
    try:
        with open(path, "rb") as f:
            blob = f.read()
    except FileNotFoundError:
        return 0, 0, "absent"
    except OSError:
        return 0, 0, "unreadable"
    torn = 0
    if blob and not blob.endswith(b"\n"):
        keep = blob.rfind(b"\n") + 1
        torn = len(blob) - keep
        blob = blob[:keep]
    best, status = 0, "ok"
    for line in blob.split(b"\n"):
        if not line:
            continue
        try:
            g = json.loads(line.decode())["gen"]
            if isinstance(g, int):
                best = max(best, g)
        except (ValueError, KeyError, TypeError, UnicodeDecodeError):
            status = "corrupt"
    return best, torn, status


class GenAlloc:
    def __init__(self):
        self.gen = 0
        self.id_unverified = []
        self.gen_floor_unproven = None
        self.torn = 0
        self.halt = None


def alloc_generation():
    a = GenAlloc()
    best = 0
    lg, torn, lstat = read_ledger(cp("brake-ledger.jsonl"))
    best = max(best, lg)
    a.torn = torn
    if lstat in ("unreadable", "corrupt"):
        a.gen_floor_unproven = lstat
    elif torn:
        a.gen_floor_unproven = "torn"
    halt = cp("HALT.json")
    if _present(halt):
        try:
            hfd = os.open(halt, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            try:
                if not stat.S_ISREG(os.fstat(hfd).st_mode):
                    raise ValueError("not a regular file")
                o = json.loads(os.read(hfd, 1 << 20).decode())
            finally:
                os.close(hfd)
            g = o.get("gen") if isinstance(o, dict) else None
            if isinstance(g, int):
                best = max(best, g)
            else:
                raise ValueError("no gen")
            a.halt = o
        except (OSError, ValueError, UnicodeDecodeError):
            a.id_unverified.append("HALT.json")
    for sub in ("kill-receipts", "brake"):
        d = cp(sub)
        try:
            names = os.listdir(d)
        except FileNotFoundError:
            continue
        except OSError:
            a.id_unverified.append(sub)
            continue
        for n in names:
            m = re.match(r"^brk-(\d+)-", n)
            if m:
                best = max(best, int(m.group(1)))
    a.gen = best + 1
    return a


_SUFFIXES = None


def next_suffix():
    global _SUFFIXES
    if _SUFFIXES is None:
        _SUFFIXES = []
        if seams_active():
            for s in os.environ.get("EMERGENCY_BRAKE_TEST_SUFFIXES", "").split(","):
                if re.match(r"^[0-9a-f]{4}$", s):
                    _SUFFIXES.append(s)
    if _SUFFIXES:
        return _SUFFIXES.pop(0)
    return os.urandom(2).hex()


def make_id(gen, stamp=None, suffix=None):
    return "brk-%d-%s-%s" % (gen, stamp or id_stamp(), suffix or next_suffix())


def clean_text(s, limit=1000):
    s = "".join(ch for ch in str(s) if ch == " " or (ord(ch) >= 32 and ord(ch) != 127))
    b = s.encode()[:limit]
    return b.decode("utf-8", "ignore")


def read_stdin_json():
    if sys.stdin is None or sys.stdin.isatty():
        return {}
    raw = sys.stdin.read(65536)
    if not raw.strip():
        return {}
    try:
        o = json.loads(raw)
    except ValueError:
        raise Refuse("BAD_STDIN", RC_USAGE, "stdin is not JSON")
    if not isinstance(o, dict):
        raise Refuse("BAD_STDIN", RC_USAGE, "stdin must be a JSON object")
    return o


def make_actor(source, actor):
    if source not in ("cli", "telegram"):
        raise Refuse("BAD_ARGS", RC_USAGE, "--source must be cli or telegram")
    a = actor or ("cli:operator" if source == "cli" else "")
    if ":" not in a:
        a = source + ":" + a
    if not ACTOR_RE.match(a) or not a.startswith(source + ":"):
        raise Refuse("BAD_ARGS", RC_USAGE, "invalid --actor for source %s" % source)
    return a


_BOOT = None


def boot():
    global _BOOT
    if _BOOT is None:
        _BOOT = boot_id()
    return _BOOT


def read_stat(pid):
    """(comm, state, ppid, pgrp, session, starttime) or None."""
    try:
        with open("/proc/%d/stat" % pid, "rb") as f:
            s = f.read()
    except (OSError, ValueError):
        return None
    try:
        lp, rp = s.index(b"("), s.rindex(b")")
        rest = s[rp + 2:].decode("ascii").split()
        return (s[lp + 1:rp].decode("utf-8", "replace"), rest[0], int(rest[1]), int(rest[2]), int(rest[3]), int(rest[19]))
    except (ValueError, IndexError):
        return None


def ident(pid):
    st = read_stat(pid)
    return None if st is None else "%s:%d" % (boot(), st[5])


def list_pids():
    try:
        return sorted(int(x) for x in os.listdir("/proc") if x.isdigit())
    except OSError:
        return []


def proc_table():
    t = {}
    for pid in list_pids():
        st = read_stat(pid)
        if st is not None:
            t[pid] = {"comm": st[0], "state": st[1], "ppid": st[2], "pgrp": st[3], "session": st[4],
                      "start": "%s:%d" % (boot(), st[5]), "pid": pid}
    return t


def task_states(pid):
    """List of task states, or None when unreadable."""
    base = "/proc/%d/task" % pid
    try:
        tids = os.listdir(base)
    except OSError:
        return None
    out = []
    for tid in tids:
        try:
            with open("%s/%s/stat" % (base, tid)) as f:
                s = f.read()
            out.append(s[s.rindex(")") + 2:].split()[0])
        except (OSError, ValueError, IndexError):
            return None
    return out


def live_state(pid, start):
    """gone | stopped | running | unknown for the identity (pid, start)."""
    st = read_stat(pid)
    if st is None:
        return "gone" if not os.path.exists("/proc/%d" % pid) else "unknown"
    if "%s:%d" % (boot(), st[5]) != start:
        return "gone"
    ts = task_states(pid)
    if ts is None:
        return "unknown"
    if st[1] == "Z":
        return "gone"
    return "stopped" if ts and all(x in ("T", "t") for x in ts) else "running"


def cmdline(pid):
    try:
        with open("/proc/%d/cmdline" % pid, "rb") as f:
            return [x.decode("utf-8", "replace") for x in f.read().split(b"\0") if x != b""]
    except OSError:
        return None


def chain(table, pid, limit=64):
    out, cur = [], pid
    while cur in table and len(out) < limit:
        out.append(cur)
        nxt = table[cur]["ppid"]
        if nxt == cur or nxt <= 0:
            break
        cur = nxt
    return out



BLOCKING = ("uncertain_delivery", "stranded_stopped", "stranded_resumed", "survivor")
RECEIPT_NAME_RE = re.compile(r"^(brk-\d+-\d{8}T\d{6}Z-[0-9a-f]{4})\.json$")


def read_journal(rid):
    """Returns (lines, status). status: absent|ok|unreadable|corrupt."""
    p = cp("kill-receipts", rid + ".signals.jsonl")
    try:
        with open(p, "rb") as f:
            blob = f.read()
    except FileNotFoundError:
        return [], "absent"
    except OSError:
        return [], "unreadable"
    if blob and not blob.endswith(b"\n"):
        blob = blob[:blob.rfind(b"\n") + 1]
    lines, status = [], "ok"
    for raw in blob.split(b"\n"):
        if not raw:
            continue
        try:
            o = json.loads(raw.decode())
            if not isinstance(o, dict) or "pid" not in o:
                raise ValueError("shape")
            lines.append(o)
        except (ValueError, UnicodeDecodeError):
            status = "corrupt"
    return lines, status


def classify_journal(lines):
    """Per-identity facts from a journal: {(pid,start): facts}."""
    ids = {}
    for o in lines:
        key = (o.get("pid"), o.get("start"))
        f = ids.setdefault(key, {"pending": 0, "stop": 0, "cont": 0, "terminal": False, "results": 0})
        sig, kind, res = o.get("sig"), o.get("kind"), str(o.get("result", ""))
        if kind == "intent":
            f["pending"] += 1
        elif kind == "result":
            f["pending"] = max(0, f["pending"] - 1)
            f["results"] += 1
            if res == "sent":
                if sig == "SIGSTOP":
                    f["stop"] += 1
                elif sig == "SIGCONT":
                    f["cont"] += 1
                elif sig in ("SIGTERM", "SIGKILL"):
                    f["terminal"] = True
    return ids


def entry_class(facts, live):
    if live == "gone":
        return "resolved", None
    if facts["pending"] > 0 or live == "unknown":
        return "uncertain_delivery", ("yes" if live == "stopped" else "no")
    owned = facts["stop"] > facts["cont"]
    if owned and live == "stopped":
        return "stranded_stopped", None
    if owned:
        return "stranded_resumed", None
    if facts["terminal"]:
        return "survivor", None
    return "untouched", None


def interpret_recovery(locked):
    out = {"receipts": {}, "entries": [], "uncertain": [], "interrupted": [], "busy": False,
           "journals": {}, "held": []}
    d = cp("kill-receipts")
    try:
        names = sorted(os.listdir(d))
    except FileNotFoundError:
        return out
    except OSError as e:
        out["uncertain"].append("kill-receipts unreadable: %s" % e.strerror)
        return out
    lockfree = True if locked else lock_free_probe(cp("brake.lock"))
    halt_id = None
    ds0 = derive_state()
    if ds0.get("token") == "hard" and ds0.get("halt"):
        halt_id = ds0["halt"].get("id")
    for n in names:
        m = RECEIPT_NAME_RE.match(n)
        if not m:
            continue
        rid = m.group(1)
        try:
            r = read_receipt_file(os.path.join(d, n))
        except (OSError, ValueError) as e:
            out["uncertain"].append("receipt %s unreadable" % rid)
            continue
        if not receipt_valid(r):
            out["uncertain"].append("receipt %s invalid" % rid)
            continue
        if r["id"] != rid:
            if halt_id != rid:
                out["uncertain"].append("receipt %s id mismatch" % rid)
            continue
        state = r["state"]
        out["receipts"][rid] = {"state": state, "superseded_by": r.get("superseded_by")}
        if state == "released":
            continue
        if state == "in_progress":
            if lockfree is False:
                out["busy"] = True
            else:
                out["interrupted"].append(rid)
                out["receipts"][rid]["state"] = "interrupted"
        lines, jstat = read_journal(rid)
        out["journals"][rid] = jstat
        if jstat in ("unreadable", "corrupt"):
            out["uncertain"].append("journal %s %s" % (rid, jstat))
            continue
        for (pid, start), facts in classify_journal(lines).items():
            if not isinstance(pid, int) or not isinstance(start, str):
                continue
            live = live_state(pid, start)
            cls, stopped = entry_class(facts, live)
            out["entries"].append({"receipt": rid, "pid": pid, "start": start, "class": cls,
                                   "stopped": stopped, "live": live, "source": "journal"})
        for inh in r.get("inherited_unresolved") or []:
            if isinstance(inh, dict) and isinstance(inh.get("pid"), int):
                live = live_state(inh["pid"], str(inh.get("start")))
                cls = inh.get("class", "uncertain_delivery") if live != "gone" else "resolved"
                out["entries"].append({"receipt": rid, "pid": inh["pid"], "start": str(inh.get("start")),
                                       "class": cls, "stopped": inh.get("stopped"), "live": live,
                                       "source": "inherited"})
    seen = set()
    for e in out["entries"]:
        if e["class"] != "resolved" and (e["pid"], e["start"]) not in seen:
            seen.add((e["pid"], e["start"]))
            out["held"].append({"pid": e["pid"], "start": e["start"]})
    return out


def blocking_entries(rec):
    return [e for e in rec["entries"] if e["class"] in BLOCKING and e["live"] != "gone"]


def inherited_list(rec):
    out = []
    for e in rec["entries"]:
        if e["class"] != "resolved":
            out.append({"pid": e["pid"], "start": e["start"], "class": e["class"], "stopped": e["stopped"],
                        "from": e["receipt"]})
    return out


def write_recovery(rec):
    """Mutating callers: persist in_progress -> interrupted. Returns warnings."""
    warns = []
    for rid in rec["interrupted"]:
        p = cp("kill-receipts", rid + ".json")
        try:
            r = read_receipt_file(p)
            r["state"] = "interrupted"
            replace(p, jbytes(r))
        except (OSError, ValueError, StepError):
            warns.append("could not mark receipt %s interrupted" % rid)
    return warns


def recovery_text(rec):
    if rec["uncertain"]:
        return "uncertain: " + "; ".join(rec["uncertain"])
    return "ok"



def libs():
    d = os.path.join(repo_root(), "scripts", "lib")
    return [os.path.join(d, "chokepoint-seam-guard.sh"), os.path.join(d, "forge.sh"),
            os.path.join(d, "brake-gate.sh")]


PROBE_SOURCE = '. "$1" >/dev/null 2>&1; . "$2" >/dev/null 2>&1; . "$3" >/dev/null 2>&1; '


def probe_list():
    out = []
    for cls in ("merge", "launch"):
        for key in SEAM_KEYS[cls]:
            out.append(("_csg_brake %s" % key, PROBE_SOURCE + "( _csg_brake '%s' ) >/dev/null 2>&1; exit $?" % key))
    for forge in ("github", "bitbucket"):
        out.append(("forge_pr_merge %s" % forge,
                    PROBE_SOURCE + "FORGE=%s; ( forge_pr_merge 0 0 ) >/dev/null 2>&1; exit $?" % forge))
    out.append(("brake_gate_check merge", PROBE_SOURCE + "( brake_gate_check merge ) >/dev/null 2>&1; exit $?"))
    return out


def run_probes():
    import shutil
    pdir = tempfile.mkdtemp(prefix="brake-probe-")
    results = []
    try:
        cpd = os.path.join(pdir, ".himmel", "state", "cp")
        os.makedirs(cpd)
        for name in ("MERGE_FREEZE", "PAUSE"):
            with open(os.path.join(cpd, name), "w") as f:
                f.write("brk-1-20260101T000000Z-0000\n")
        env_base = {"HOME": pdir, "PATH": "/usr/bin:/bin", "LC_ALL": "C", "GH_CMD": "false",
                    "BITBUCKET_CMD": "false"}
        lb = libs()
        for name, script in probe_list():
            try:
                p = subprocess.run(["bash", "-c", script, "probe"] + lb, env=env_base, stdin=subprocess.DEVNULL,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10,
                                   cwd=repo_root())
                rc = p.returncode
            except (OSError, subprocess.SubprocessError):
                rc = -1
            results.append({"name": name, "rc": rc, "refused": rc == 97})
    finally:
        shutil.rmtree(pdir, ignore_errors=True)
    return results


def coverage_rows(probes):
    by = {p["name"]: p for p in probes}
    all_ok = all(p["refused"] for p in probes)

    def tag_probe(name):
        p = by.get(name)
        if p and p["refused"]:
            return "enforced: runtime-probe"
        return "not active: probe %s returned %s" % (name, p["rc"] if p else "?")

    def tag_pinned(names):
        bad = [n for n in names if not by.get(n, {}).get("refused")]
        return "implemented: test-pinned" if not bad else "not active: probe %s failed" % bad[0]

    rows = []
    seam_probe_names = []
    for cls in ("merge", "launch"):
        for key in SEAM_KEYS[cls]:
            nm = "_csg_brake %s" % key
            seam_probe_names.append(nm)
            rows.append({"op": cls, "entry": key, "site": "chokepoint_seam_guard", "boundary": "entry",
                         "evidence": "runtime-probe", "tag": tag_probe(nm), "followup": "Slice B"})
    for cls in ("merge", "launch"):
        for key in SEAM_KEYS[cls]:
            rows.append({"op": cls, "entry": key, "site": "script reaches its seam", "boundary": "entry",
                         "evidence": "test-pinned", "tag": tag_pinned(["_csg_brake %s" % key]), "followup": "Slice B"})
    rows.append({"op": "merge", "entry": "scripts/handover/chief-kit/go-batch.sh", "site": "through go.sh",
                 "boundary": "entry", "evidence": "test-pinned", "tag": tag_pinned(seam_probe_names[:4]),
                 "followup": "Slice B"})
    for forge in ("github", "bitbucket"):
        nm = "forge_pr_merge %s" % forge
        rows.append({"op": "merge", "entry": "scripts/lib/forge.sh (%s)" % forge, "site": "forge_pr_merge",
                     "boundary": "pre-dispatch", "evidence": "runtime-probe", "tag": tag_probe(nm),
                     "followup": "Slice B"})
    rows.append({"op": "merge", "entry": "scripts/handover/pr-merge.sh", "site": "through forge_pr_merge",
                 "boundary": "pre-dispatch", "evidence": "test-pinned",
                 "tag": tag_pinned(["forge_pr_merge github", "forge_pr_merge bitbucket"]), "followup": "Slice B"})
    rows.append({"op": "merge", "entry": "scripts/merge-public-on-green.sh", "site": "before gh pr merge",
                 "boundary": "pre-submit", "evidence": "test-pinned", "tag": "not active: not wired until Slice B",
                 "followup": "Slice B"})
    rows.append({"op": "merge", "entry": "scripts/lib/brake-gate.sh", "site": "brake_gate_check merge",
                 "boundary": "-", "evidence": "runtime-probe", "tag": tag_probe("brake_gate_check merge"),
                 "followup": "-"})
    rows.append({"op": "telegram", "entry": "scripts/telegram/poller.ts", "site": "lockedNow", "boundary": "-",
                 "evidence": "test-pinned", "tag": "not active: not wired until Slice C", "followup": "Slice C"})
    return rows, all_ok


def poller_marker():
    p = os.path.join(bridge_root(), "brake-aware.json")
    try:
        o = read_json_file(p, 4096)
        pid = o["pid"]
        st = read_stat(pid)
        if st is None:
            return None
        start = str(o["start"])
        if start.split(":")[-1] != str(st[5]) or (o.get("boot_id") and o["boot_id"] != boot()):
            return None
        return {"pid": pid, "start": start}
    except (OSError, ValueError, KeyError, TypeError):
        return None


def designation_read():
    p = cp("brake-designated.json")
    if not _present(p):
        return None, "missing"
    try:
        o = read_receipt_file(p)
    except (OSError, ValueError):
        return None, "unreadable"
    ok = (isinstance(o, dict) and o.get("v") == 1 and isinstance(o.get("chiefs"), list)
          and all(isinstance(c, str) for c in o["chiefs"]) and isinstance(o.get("signals"), dict))
    return (o, "ok") if ok else (None, "invalid")


def d0_lines(probes, warnings_out=None):
    lines = []
    failed = [p for p in probes if not p["refused"]]
    if not failed:
        lines.append("Tier 1 probes: all refused [enforced: runtime-probe]")
    else:
        f = failed[0]
        lines.append("Tier 1 probes: %s returned %s [not active: probe failed]" % (f["name"], f["rc"]))
        if warnings_out is not None:
            warnings_out.append("enforcement not active")
    mk = poller_marker()
    if mk:
        lines.append("Telegram lock: poller %s is brake-aware; other consumers not verified [observed: poller %s is brake-aware; other consumers not verified]" % (mk["pid"], mk["pid"]))
    else:
        lines.append("Telegram lock: not enforced [not active: no brake-aware poller]")
    des, _ = designation_read()
    sig = (des or {}).get("signals") or {}
    if BUILD == "F":
        lines.append("Signals: off [not active: freeze-only build]")
    elif not sig.get("enabled"):
        lines.append("Signals: off [not active: disabled]")
    else:
        lines.append("Signals: on [observed: switch on under %s; kill-time preconditions not evaluated]" % sig.get("ruling"))
    lines.append("Not gated: %s [not active: not gated]" % ", ".join(NOT_GATED))
    return lines



def wake_targets():
    p = os.path.join(chief_target_dir(), "chief-target.json")
    try:
        o = read_json_file(p)
        chiefs = o.get("chiefs") or {}
    except (OSError, ValueError, AttributeError):
        return None
    by_repo = {}
    for key, e in chiefs.items():
        if isinstance(e, dict) and e.get("mode") == "t3" and e.get("state") == "active" and e.get("threadId"):
            by_repo.setdefault(e.get("nwo"), []).append(e)
    seen, out = set(), []
    for nwo in sorted(by_repo, key=str):
        ents = by_repo[nwo]
        prim = [e for e in ents if e.get("primary")]
        for e in (prim[:1] if prim else ents):
            if e["threadId"] not in seen:
                seen.add(e["threadId"])
                out.append(e["threadId"])
    return out


def wake_text(event, rid, gen, ts, lines, extra):
    head = "[%s id=%s gen=%s at=%s]" % (EVENTS[event], rid, gen, ts)
    body = [head, "reflects state at %s; run status for current state" % ts]
    body += extra
    body += lines
    if event in ("soft-halt", "hard-kill"):
        body += ["do not launch or merge", "task_cancel your delegates",
                 "run protect after any restart: python3 -I scripts/mission-control/emergency-brake.py protect --thread <your threadId>"]
    else:
        body += ["launches and merges may resume once status shows no active halt"]
    return ("\n".join(body) + "\n").encode()


def send_wake(event, rid, gen, lines, extra, warnings, ts=None):
    ts = ts or now_ts()
    ensure_dir(cp("brake"))
    base = cp("brake", "%s.%s" % (rid, event))
    targets = wake_targets()
    text = wake_text(event, rid, gen, ts, lines, extra)
    recips, collision = [], False
    try:
        create_once(base + ".wake.txt", text)
    except Exists:
        collision = True
    except (StepError, OSError) as e:
        warnings.append("wake text not written: %s" % e)
        collision = None
    timeout = seam_int("EMERGENCY_BRAKE_WAKE_TIMEOUT_S", 1, 30, 30, warnings)
    if not targets:
        res = {"event": event, "id": rid, "recipients": [], "disposition": "no-target"}
    elif collision or collision is None:
        res = {"event": event, "id": rid, "recipients": [
            {"threadId": t, "disposition": "id-collision" if collision else "failed:text", "ts": now_ts()}
            for t in targets]}
    else:
        script = os.path.join(repo_root(), "scripts", "t3", "t3-send.sh")
        procs = []
        for t in targets:
            try:
                pr = subprocess.Popen(["bash", script, "--idempotency-key", "%s:%s" % (rid, event), t, base + ".wake.txt"],
                                      stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                      start_new_session=True)
                procs.append((t, pr, ident(pr.pid)))
            except OSError:
                procs.append((t, None, None))
        deadline = time.time() + timeout
        for t, pr, idn in procs:
            if pr is None:
                recips.append({"threadId": t, "disposition": "failed:127", "ts": now_ts()})
                continue
            while pr.poll() is None and time.time() < deadline:
                time.sleep(0.02)
            rc = pr.poll()
            if rc is None:
                recips.append({"threadId": t, "disposition": "timeout-unknown",
                               "left_running": "%d:%s" % (pr.pid, idn), "ts": now_ts()})
            else:
                recips.append({"threadId": t, "disposition": "sent" if rc == 0 else "failed:%d" % rc, "ts": now_ts()})
        res = {"event": event, "id": rid, "recipients": recips}
    try:
        create_once(base + ".wake-result.json", jbytes(res))
    except (Exists, StepError, OSError):
        pass
    return res



def verb_soft_halt(opts, warnings):
    actor = make_actor(opts.get("source", "cli"), opts.get("actor"))
    body = read_stdin_json()
    pause = body.get("pause_launches", True)
    hold = body.get("hold_merges", True)
    if not isinstance(pause, bool) or not isinstance(hold, bool):
        raise Refuse("BAD_STDIN", RC_USAGE, "pause_launches and hold_merges must be booleans")
    message = clean_text(body.get("message", ""))
    events, extra = [], {}
    with Lock(cp("brake.lock"), 1.0):
        ds = derive_state()
        if ds["token"] != "none" and not ds["token"].startswith("soft:"):
            raise Refuse("NOT_SOFTABLE", RC_REFUSED, "state is %s" % ds["token"])
        rec = interpret_recovery(True)
        warnings.extend(write_recovery(rec))
        a = alloc_generation()
        rid = make_id(a.gen)
        audit_extra = {}
        if a.id_unverified:
            audit_extra["id_unverified"] = ",".join(a.id_unverified)
        if a.gen_floor_unproven:
            audit_extra["gen_floor_unproven"] = a.gen_floor_unproven
        try:
            torn = append(cp("brake-ledger.jsonl"), jbytes({"gen": a.gen, "id": rid, "verb": "soft-halt", "ts": now_ts()}))
            if torn:
                audit_extra["torn_tail"] = torn
        except (StepError, OSError):
            audit_extra["ledger_append_failed"] = True
        halt = {"v": 1, "gen": a.gen, "id": rid, "tier": "soft", "state": "active", "ts": now_ts(), "actor": actor,
                "source": opts.get("source", "cli"), "message": message, "pause_launches": pause,
                "hold_merges": hold, "receipt": None, "escalated_from": None}
        try:
            replace(cp("HALT.json"), jbytes(halt))
        except StepError as e:
            audit({"verb": "soft-halt", "actor": actor, "result": "write-failed", "step": e.step})
            raise Refuse("WRITE_FAILED", RC_PARTIAL, "step=%s path=HALT.json err=%s" % (e.step, e.err))
        barrier("committed", events)
        try:
            if pause:
                replace(cp("PAUSE"), (rid + "\n").encode())
            elif _present(cp("PAUSE")):
                remove(cp("PAUSE"))
        except StepError as e:
            audit({"verb": "soft-halt", "actor": actor, "id": rid, "result": "partial", "step": e.step})
            raise Refuse("WRITE_FAILED", RC_PARTIAL, "step=%s path=PAUSE err=%s" % (e.step, e.err))
        after = derive_state()
        audit(dict({"verb": "soft-halt", "actor": actor, "id": rid, "gen": a.gen, "result": "ok",
                    "state": after["token"], "pause_launches": pause, "hold_merges": hold}, **audit_extra))
        extra = audit_extra
        wake_ts = now_ts()
    probes = run_probes()
    d0 = d0_lines(probes, warnings)
    wk = send_wake("soft-halt", rid, a.gen, d0,
                   ["trigger: %s" % actor, "paths: %s" % cp(), "message: %s" % message], warnings, wake_ts)
    res = {"ok": True, "verb": "soft-halt", "id": rid, "gen": a.gen, "state": after["token"],
           "commit_integrity": commit_integrity(after), "lines": d0, "wake": wk, "barrier_events": events}
    res.update(extra)
    if a.id_unverified:
        res["id_unverified"] = a.id_unverified[0]
    res["summary"] = "soft halt %s (%s)" % (rid, admission_suffix(after["token"]))
    return res, RC_OK


def verb_lift(opts, warnings):
    actor = make_actor(opts.get("source", "cli"), opts.get("actor"))
    events = []
    with Lock(cp("brake.lock"), 1.0):
        ds = derive_state()
        if not ds["token"].startswith("soft:"):
            raise Refuse("NOT_SOFT", RC_REFUSED, "state is %s" % ds["token"])
        o = ds["halt"]
        rid, gen = o["id"], o["gen"]
        try:
            if _present(cp("PAUSE")):
                remove(cp("PAUSE"))
            barrier("lifted:1", events)
            remove(cp("HALT.json"))
        except StepError as e:
            audit({"verb": "lift", "actor": actor, "id": rid, "result": "partial", "step": e.step})
            raise Refuse("WRITE_FAILED", RC_PARTIAL, "step=%s path=%s err=%s" % (e.step, e.path, e.err))
        audit({"verb": "lift", "actor": actor, "id": rid, "gen": gen, "result": "ok"})
        wake_ts = now_ts()
    wk = send_wake("soft-lift", rid, gen, [], ["trigger: %s" % actor], warnings, wake_ts)
    return {"ok": True, "verb": "lift", "id": rid, "gen": gen, "state": derive_state()["token"], "wake": wk,
            "barrier_events": events, "summary": "soft halt %s lifted" % rid}, RC_OK



def uri_enc(s):
    from urllib.parse import quote
    return quote(s, safe="-_.!~*'()")


def uri_dec(s):
    from urllib.parse import unquote
    return unquote(s)


def read_registry():
    out = {"procs": {}, "owners": {}, "errors": [], "mismatch": []}
    d = os.path.join(userdata(), "provider-processes")
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".json"))
    except FileNotFoundError:
        return out
    except OSError as e:
        out["errors"].append("registry dir unreadable")
        return out
    for n in names:
        try:
            o = read_json_file(os.path.join(d, n))
            owner = o["owner"]
            opid, ostart = int(owner["pid"]), str(owner["startTime"])
            plist = o.get("processes") or []
            if not isinstance(plist, list):
                raise ValueError("processes")
        except (OSError, ValueError, KeyError, TypeError):
            out["errors"].append("registry file %s unparsable" % n)
            continue
        owner_live = ident(opid) == ostart
        if owner_live:
            out["owners"][opid] = ostart
        for p in plist:
            try:
                pid, start = int(p["pid"]), str(p["startTime"])
            except (KeyError, TypeError, ValueError):
                out["errors"].append("registry file %s entry unparsable" % n)
                continue
            cur = ident(pid)
            if cur is None:
                continue
            if cur != start:
                out["mismatch"].append("registry %s pid %d start mismatch" % (n, pid))
                continue
            th = p.get("threadId")
            out["procs"][pid] = {"start": start, "thread": th if isinstance(th, str) and th else None,
                                 "owner": "live" if owner_live else "stale", "file": n}
    return out


def read_chief_target():
    p = os.path.join(chief_target_dir(), "chief-target.json")
    out = {"ok": False, "chiefs": {}, "threads": set(), "error": None}
    if not _present(p):
        out["error"] = "missing"
        return out
    try:
        o = read_json_file(p)
        chiefs = o.get("chiefs") or {}
        if not isinstance(chiefs, dict):
            raise ValueError("chiefs")
    except (OSError, ValueError, AttributeError):
        out["error"] = "unreadable"
        return out
    out["ok"] = True
    out["chiefs"] = chiefs
    for e in chiefs.values():
        if isinstance(e, dict) and isinstance(e.get("threadId"), str):
            out["threads"].add(e["threadId"])
    return out


def active_t3_chiefs(ct):
    return {k: e for k, e in ct["chiefs"].items()
            if isinstance(e, dict) and e.get("mode") == "t3" and e.get("state") == "active" and e.get("threadId")}


_LOGCACHE = {}


def session_threads(sid):
    """(threads, matching line count, read_error) from the provider event logs."""
    if sid in _LOGCACHE:
        return _LOGCACHE[sid]
    d = os.path.join(userdata(), "logs", "provider")
    threads, nlines, err = set(), 0, False
    try:
        names = sorted(n for n in os.listdir(d) if n.startswith("events.") and n.endswith(".log"))
    except FileNotFoundError:
        names = []
    except OSError:
        names, err = [], True
    needle = '"sessionId":"%s"' % sid
    for n in names:
        try:
            with open(os.path.join(d, n), "r", errors="replace") as f:
                for line in f:
                    if needle in line and ":thread:" in line:
                        nlines += 1
                        for m in re.finditer(r":thread:([^:\"\s]+):", line):
                            threads.add(uri_dec(m.group(1)))
        except OSError:
            err = True
    _LOGCACHE[sid] = (threads, nlines, err)
    return _LOGCACHE[sid]


def session_id_of(t, pid):
    for p in chain(t, pid):
        cl = cmdline(p)
        for a in cl or []:
            m = re.match(r"^--session-id=([0-9A-Za-z-]+)$", a)
            if m:
                return m.group(1)
    return None


def provider_evidence(t, reg, pid):
    sid = session_id_of(t, pid)
    ev = {"session_id": sid, "log_threads": set(), "log_lines": 0, "read_error": False, "tags": set()}
    if sid:
        th, n, err = session_threads(sid)
        ev["log_threads"], ev["log_lines"], ev["read_error"] = th, n, err
    for p in chain(t, pid):
        r = reg["procs"].get(p)
        if r and r["thread"] and r["start"] == t[p]["start"]:
            ev["tags"].add(r["thread"])
    return ev


def attribute(ev, chief_threads):
    names = set(ev["log_threads"]) | set(ev["tags"])
    if names & chief_threads:
        return "chief-attributed", None
    if len(names) > 1:
        return "ambiguous", None
    if len(names) == 1:
        return "attributed", next(iter(names))
    return "unattributed", None


def worktree_proof(pid):
    """(kind, detail): linked | main | backlink | admin | unresolved."""
    try:
        cwd = os.readlink("/proc/%d/cwd" % pid)
    except OSError:
        return "unresolved", "cwd unreadable"
    if cwd.endswith(" (deleted)"):
        return "unresolved", "cwd deleted"
    cur = cwd
    while True:  # t13b-ok: walks parents to the filesystem root, which always returns
        g = os.path.join(cur, ".git")
        if os.path.lexists(g):
            break
        nxt = os.path.dirname(cur)
        if nxt == cur:
            return "unresolved", "no .git"
        cur = nxt
    if os.path.isdir(g) and not os.path.islink(g):
        return "main", cur
    try:
        with open(g) as f:
            line = f.readline().strip()
    except OSError:
        return "unresolved", ".git unreadable"
    if not line.startswith("gitdir:"):
        return "unresolved", ".git malformed"
    admin = os.path.realpath(os.path.join(cur, line[7:].strip()))
    common = os.path.dirname(os.path.dirname(admin))
    if os.path.basename(os.path.dirname(admin)) != "worktrees" or not (
            os.path.isfile(os.path.join(common, "HEAD")) and os.path.isdir(os.path.join(common, "objects"))):
        return "admin", admin
    try:
        with open(os.path.join(admin, "gitdir")) as f:
            back = f.read().strip()
    except OSError:
        return "backlink", admin
    if os.path.realpath(back) != os.path.realpath(g):
        return "backlink", admin
    return "linked", common



def read_bindings():
    p = cp("brake-protected.json")
    if not _present(p):
        return [], None
    try:
        o = read_receipt_file(p)
        b = o.get("bindings")
        if not isinstance(b, list):
            raise ValueError("bindings")
        return b, None
    except (OSError, ValueError, AttributeError):
        return [], "unreadable"


def verify_chiefs(t, reg, ct, designation, dstatus):
    """Returns {code, designated:[{key,thread}], bound:[...], details}."""
    res = {"code": None, "designated": [], "bound": [], "detail": ""}
    if not ct["ok"]:
        res["code"], res["detail"] = "CHIEF_TARGET_UNKNOWN", "chief-target.json %s" % ct["error"]
        return res
    act = active_t3_chiefs(ct)
    des_keys = list((designation or {}).get("chiefs") or [])
    for k in des_keys:
        e = ct["chiefs"].get(k) if isinstance(ct["chiefs"].get(k), dict) else None
        res["designated"].append({"key": k, "threadId": (e or {}).get("threadId")})
    if not act:
        res["code"], res["detail"] = "CHIEF_TARGET_UNKNOWN", "no active t3 chief"
        return res
    if not des_keys:
        res["code"], res["detail"] = "CHIEF_DESIGNATION_MISSING", "designation %s" % dstatus
        return res
    for k in des_keys:
        if k not in act:
            res["code"], res["detail"] = "CHIEF_DESIGNATED_ABSENT", k
            return res
    bindings, berr = read_bindings()
    bound_set = list(dict.fromkeys(des_keys + sorted(act)))
    chief_threads = ct["threads"]
    claimant_cache = {}
    for k in bound_set:
        e = act[k]
        T, E = e["threadId"], e.get("epoch")
        mine = [b for b in bindings if isinstance(b, dict) and b.get("chief") == k]
        if berr or not mine:
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: no binding" % k
            return res
        if len(mine) > 1:
            res["code"], res["detail"] = "CHIEF_AMBIGUOUS", "%s: two bindings" % k
            return res
        b = mine[0]
        prov = b.get("provider") or {}
        try:
            ppid_, pstart = int(prov["pid"]), str(prov["start"])
        except (KeyError, TypeError, ValueError):
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: binding malformed" % k
            return res
        live = ppid_ in t and t[ppid_]["start"] == pstart
        ev = provider_evidence(t, reg, ppid_) if live else None
        if b.get("thread") != T:
            if live and ev and T in ev["log_threads"]:
                res["code"], res["detail"] = "CHIEF_CONTRADICTED", "%s: binding names another thread" % k
            else:
                res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: binding thread differs" % k
            return res
        if b.get("epoch") != E:
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: epoch changed" % k
            return res
        if not live:
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: provider not live" % k
            return res
        if ev["read_error"]:
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: event log unreadable" % k
            return res
        if ev["session_id"] != b.get("session_id") or ev["session_id"] is None or ev["log_lines"] == 0 \
                or T not in ev["log_threads"]:
            res["code"], res["detail"] = "CHIEF_UNVERIFIED", "%s: no positive session evidence" % k
            return res
        if len(ev["log_threads"]) > 1:
            res["code"], res["detail"] = "CHIEF_AMBIGUOUS", "%s: session maps to two threads" % k
            return res
        if any(x != T for x in ev["tags"]):
            res["code"], res["detail"] = "CHIEF_CONTRADICTED", "%s: registry tag names another thread" % k
            return res
        sub = set(descendants(t, ppid_)) | {ppid_}
        for rp, rr in reg["procs"].items():
            if rr["thread"] == T and rp not in sub:
                res["code"], res["detail"] = "CHIEF_CONTRADICTED", "%s: tag names the chief outside its provider" % k
                return res
        for rp in reg["procs"]:
            if rp != ppid_ and rp in t:
                if rp not in claimant_cache:
                    claimant_cache[rp] = provider_evidence(t, reg, rp)
                if T in claimant_cache[rp]["log_threads"] and rp not in sub:
                    res["code"], res["detail"] = "CHIEF_CONTRADICTED", "%s: another provider claims the thread" % k
                    return res
        res["bound"].append({"key": k, "threadId": T, "epoch": E, "provider": {"pid": ppid_, "start": pstart}})
    return res


def children_map(t):
    m = {}
    for pid, p in t.items():
        m.setdefault(p["ppid"], []).append(pid)
    return m


def descendants(t, root, stop_at=None, cmap=None):
    cmap = cmap or children_map(t)
    out, stack = [], list(cmap.get(root, []))
    seen = {root}
    while stack:
        p = stack.pop()
        if p in seen:
            continue
        seen.add(p)
        if stop_at and p in stop_at:
            continue
        out.append(p)
        stack.extend(cmap.get(p, []))
    return out



def git_out(args, cwd=None):
    try:
        p = subprocess.run(["git"] + args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=10)
        return p.returncode, p.stdout.decode("utf-8", "replace").strip()
    except (OSError, subprocess.SubprocessError):
        return 1, ""


def origin_nwo(checkout):
    rc, url = git_out(["-C", checkout, "remote", "get-url", "origin"])
    if rc != 0 or not url:
        return None
    m = re.search(r"[:/]([^/:]+/[^/:]+?)(?:\.git)?/?$", url)
    return m.group(1) if m else None


def merge_form(t, pid):
    """Recognise a merge process. Returns dict or None."""
    p = t[pid]
    argv = cmdline(pid)
    if not argv:
        return None
    base = os.path.basename(argv[0])
    cwd = None
    try:
        cwd = os.readlink("/proc/%d/cwd" % pid)
    except OSError:
        pass
    if base in ("bash", "sh") and len(argv) >= 2 and not argv[1].startswith("-"):
        script = argv[1]
        if os.path.basename(script) not in MERGE_SCRIPTS:
            return None
        deleted = cwd is None or cwd.endswith(" (deleted)")
        if not os.path.isabs(script):
            if deleted:
                return {"pid": pid, "start": p["start"], "form": "script", "checkout": "unresolved",
                        "hints": {"pr": first_digit(argv[2:]), "repo": repo_arg(argv[2:])}}
            script = os.path.join(cwd, script)
        script = os.path.realpath(script)
        cur = os.path.dirname(script)
        checkout = None
        while cur != "/":
            if os.path.isfile(os.path.join(cur, "scripts", "lib", "chokepoint-seam-guard.sh")):
                checkout = cur
                break
            cur = os.path.dirname(cur)
        if checkout is None:
            return None
        return {"pid": pid, "start": p["start"], "form": "script", "checkout": checkout,
                "hints": {"origin": origin_nwo(checkout), "repo": repo_arg(argv[2:]), "pr": first_digit(argv[2:])}}
    if base == "gh" and argv[1:3] == ["pr", "merge"]:
        hints = {"pr": first_digit(argv[3:]), "repo": repo_arg(argv[3:])}
        if cwd and not cwd.endswith(" (deleted)"):
            hints["origin"] = origin_nwo(cwd)
        return {"pid": pid, "start": p["start"], "form": "gh", "checkout": cwd if cwd and not cwd.endswith(" (deleted)") else "unresolved",
                "hints": hints}
    return None


def first_digit(args):
    for a in args:
        if a.isdigit():
            return a
    return None


def repo_arg(args):
    for i, a in enumerate(args):
        if a == "--repo" and i + 1 < len(args):
            return args[i + 1]
        if a.startswith("--repo="):
            return a[7:]
    return None


def fd_and_maps_names(pid):
    """Return (names_hit, unresolved_reason)."""
    hit = False
    try:
        for fd in os.listdir("/proc/%d/fd" % pid):
            try:
                tgt = os.readlink("/proc/%d/fd/%s" % (pid, fd))
            except OSError:
                continue
            if any(os.path.basename(tgt) == n or tgt.endswith("/" + n) for n in DB_NAMES):
                hit = True
    except OSError:
        return False, "fds"
    try:
        with open("/proc/%d/maps" % pid) as f:
            for line in f:
                if "statev2.sqlite" in line:
                    hit = True
                    break
    except OSError:
        return hit, "maps"
    return hit, None


def census(designation=None, dstatus="missing"):
    t = proc_table()
    me = os.getpid()
    reg = read_registry()
    ct = read_chief_target()
    rec = interpret_recovery(False)
    c = {"t": t, "reg": reg, "ct": ct, "rec": rec, "roots": [], "confirmed": [], "spared": [], "protected": [],
         "unresolved": [], "incomplete": [], "uncertain": [], "merge_operations": [], "attribution": {}}
    c["uncertain"] += ["registry: " + e for e in reg["errors"]]
    c["incomplete"] += reg["mismatch"]
    if ct["ok"] is False and ct["error"] == "unreadable":
        c["uncertain"].append("chief-target.json unreadable")
    chief_threads = ct["threads"]
    verified = {pid: r for pid, r in reg["procs"].items() if pid in t and t[pid]["start"] == r["start"]}
    chiefs = verify_chiefs(t, reg, ct, designation, dstatus)
    c["chiefs"] = chiefs
    bindings, _ = read_bindings()
    prot_roots = {}
    for b in bindings:
        try:
            pr = b["provider"]
            if int(pr["pid"]) in t and t[int(pr["pid"])]["start"] == str(pr["start"]):
                prot_roots[int(pr["pid"])] = "bound-chief"
        except (KeyError, TypeError, ValueError):
            pass
    prov_class = {}
    for pid in sorted(verified):
        ev = provider_evidence(t, reg, pid)
        if ev["read_error"]:
            c["uncertain"].append("event log unreadable for provider %d" % pid)
        kind, thread = attribute(ev, chief_threads)
        proof, detail = worktree_proof(pid)
        if kind == "attributed" and proof == "linked":
            cls = "worker"
        elif kind == "attributed" and proof == "main":
            cls = "chief-class"
        elif kind == "attributed" and proof == "backlink":
            cls = "unresolved:backlink"
        elif kind == "attributed" and proof == "admin":
            cls = "unresolved:admin"
        elif kind == "attributed":
            cls = "unresolved:" + detail
        else:
            cls = kind
        prov_class[pid] = {"class": cls, "thread": thread, "proof": proof, "owner": verified[pid]["owner"]}
        if kind in ("chief-attributed", "ambiguous", "unattributed"):
            prot_roots[pid] = kind
    for pid, pc in prov_class.items():
        c["attribution"][str(pid)] = {"class": pc["class"], "thread": pc["thread"], "start": t[pid]["start"]}
    for pid, p in t.items():
        cl = cmdline(pid)
        if cl and any(("scripts/telegram/" in a or "scripts/config-ui/server.ts" in a) for a in cl[1:]):
            prot_roots.setdefault(pid, "telegram-or-config-ui")
    prot_roots[me] = "executor"
    c["prot_roots"] = {pid: {"kind": k, "start": t[pid]["start"]} for pid, k in prot_roots.items() if pid in t}

    def in_prot_subtree(pid):
        for p in chain(t, pid):
            if p in prot_roots and p in t:
                return True
        sl = t[pid]["session"]
        if sl in t and sl != pid:
            for p in chain(t, sl):
                if p in prot_roots:
                    return True
        return False

    exec_chain = set(chain(t, me))
    cmap = children_map(t)
    all_prov = set(verified)
    held = {(h["pid"], h["start"]) for h in rec["held"]}

    def held_pid(pid):
        return any(p in held_pids for p in chain(t, pid)) if held_pids else False

    held_pids = {h["pid"] for h in rec["held"] if h["pid"] in t and t[h["pid"]]["start"] == h["start"]}
    roots = []
    for pid, pc in prov_class.items():
        if pc["class"] == "worker" and not in_prot_subtree(pid):
            roots.append(pid)
        elif pc["class"] != "worker" and pc["class"] not in ("chief-attributed", "ambiguous", "unattributed"):
            c["spared"].append({"pid": pid, "start": t[pid]["start"], "class": pc["class"]})
        elif pc["class"] in ("chief-attributed", "ambiguous", "unattributed"):
            c["spared"].append({"pid": pid, "start": t[pid]["start"], "class": pc["class"]})
        if pc["class"] == "worker" and in_prot_subtree(pid):
            c["spared"].append({"pid": pid, "start": t[pid]["start"], "class": "protected"})
    c["roots"] = [{"pid": r, "start": t[r]["start"], "thread": prov_class[r]["thread"],
                   "owner": prov_class[r]["owner"]} for r in sorted(roots)]
    cand = set()
    for r in roots:
        cand.add(r)
        for d in descendants(t, r, stop_at=all_prov - {r}, cmap=cmap):
            cand.add(d)
    protected_ind = {}
    for pid in sorted(cand):
        reason = None
        comm = t[pid]["comm"]
        if pid == 1:
            reason = "pid1"
        elif pid in exec_chain:
            reason = "executor-ancestor"
        elif pid in reg["owners"] and reg["owners"][pid] == t[pid]["start"]:
            reason = "registry-owner"
        elif comm in PROTECTED_COMMS:
            reason = "comm:%s" % comm
        else:
            hit, unres = fd_and_maps_names(pid)
            if hit:
                reason = "t3-db"
            elif unres:
                c["unresolved"].append({"pid": pid, "start": t[pid]["start"], "reason": "unresolved:" + unres})
                c["uncertain"].append("process %d unresolved (%s)" % (pid, unres))
                continue
        if reason:
            protected_ind[pid] = reason
    c["protected"] = [{"pid": p, "start": t[p]["start"], "reason": r} for p, r in sorted(protected_ind.items())]
    for pid in sorted(cand):
        if pid in protected_ind or in_prot_subtree(pid) or held_pid(pid):
            if held_pid(pid):
                c["incomplete"].append("recovery-held %d" % pid)
            continue
        if any(u["pid"] == pid for u in c["unresolved"]):
            continue
        kind = "worker-root" if pid in roots else "descendant"
        c["confirmed"].append({"pid": pid, "start": t[pid]["start"], "kind": kind})
    conf_pids = {x["pid"] for x in c["confirmed"]}
    sessions = {t[p]["session"] for p in conf_pids}
    for pid, p in t.items():
        if p["session"] in sessions and pid not in conf_pids and pid not in cand and pid not in all_prov:
            if pid in exec_chain or in_prot_subtree(pid) or held_pid(pid) or pid in protected_ind:
                continue
            if p["comm"] in PROTECTED_COMMS:
                continue
            c["incomplete"].append("outside_scope %d" % pid)
    if c["unresolved"]:
        c["incomplete"].append("unresolved processes")
    for pid in sorted(t):
        if pid in prov_class and prov_class[pid]["class"] != "worker":
            pass
    spared_pids = {s["pid"] for s in c["spared"] if s["class"] != "protected"}
    for pid in sorted(t):
        if in_prot_subtree(pid) and pid not in prot_roots:
            continue
        if any(p in spared_pids for p in chain(t, pid)):
            continue
        if t[pid]["comm"] not in ("bash", "sh", "gh", "dash"):
            continue
        mf = merge_form(t, pid)
        if mf:
            c["merge_operations"].append(mf)
    c["protection_uncertain"] = bool(c["uncertain"])
    c["incomplete"] = sorted(set(c["incomplete"]))
    c["completeness"] = "complete" if not c["incomplete"] and not rec["entries"] else "incomplete"
    return c


def digest_of(c, designation):
    lines = []
    for x in c["confirmed"]:
        lines.append("confirmed %d %s %s" % (x["pid"], x["start"], x["kind"]))
    des = designation or {}
    sig = des.get("signals") or {}
    lines.append("designation %s signals=%s ruling=%s" % (",".join(sorted(des.get("chiefs") or [])),
                                                         bool(sig.get("enabled")), sig.get("ruling")))
    for d in c["chiefs"]["designated"]:
        lines.append("designated %s %s" % (d["key"], d["threadId"]))
    for b in c["chiefs"]["bound"]:
        lines.append("bound %s %s %s %s:%s" % (b["key"], b["threadId"], b["epoch"], b["provider"]["pid"], b["provider"]["start"]))
    lines.append("chiefcode %s" % c["chiefs"]["code"])
    for s in c["spared"]:
        lines.append("spared %d %s %s" % (s["pid"], s["start"], s["class"]))
    for pid, a in sorted(c["attribution"].items()):
        lines.append("attr %s %s %s" % (pid, a["class"], a["thread"]))
    for e in c["rec"]["entries"]:
        lines.append("recovery %s %d %s %s" % (e["receipt"], e["pid"], e["start"], e["class"]))
    for u in c["rec"]["uncertain"]:
        lines.append("recovery-uncertain %s" % u)
    lines.append("completeness %s" % c["completeness"])
    for r in c["incomplete"]:
        lines.append("incomplete %s" % r)
    lines.append("protection_uncertain %s" % c["protection_uncertain"])
    return hashlib.sha256("\n".join(sorted(lines)).encode()).hexdigest()


def snapshot_out(c, designation):
    des = designation or {}
    return {
        "roots": c["roots"], "confirmed": c["confirmed"], "spared": c["spared"], "attribution": c["attribution"],
        "protected": c["protected"], "designation": {"chiefs": c["chiefs"]["designated"],
                                                      "signals": des.get("signals")},
        "signals": {"enabled": bool((des.get("signals") or {}).get("enabled")), "built": BUILD == "S"},
        "chiefs": c["chiefs"], "unresolved": c["unresolved"],
        "recovery": {"text": recovery_text(c["rec"]), "entries": c["rec"]["entries"],
                     "interrupted": c["rec"]["interrupted"]},
        "inherited_unresolved": inherited_list(c["rec"]), "protection_uncertain": c["protection_uncertain"],
        "completeness": c["completeness"], "incomplete_reasons": c["incomplete"],
        "merge_operations": c["merge_operations"], "digest": digest_of(c, designation),
        "protected_roots": {str(k): v for k, v in c["prot_roots"].items()},
    }


def verb_snapshot(opts, warnings):
    rec0 = interpret_recovery(False)
    if rec0["busy"]:
        raise Refuse("LOCK_BUSY", RC_BUSY)
    des, dst = designation_read()
    c = census(des, dst)
    out = snapshot_out(c, des)
    out.update({"ok": True, "verb": "snapshot"})
    lines = ["roots %d, confirmed %d, spared %d, protected %d" % (len(c["roots"]), len(c["confirmed"]),
                                                                  len(c["spared"]), len(c["protected"]))]
    for d in c["chiefs"]["designated"]:
        lines.append("designated %s thread %s" % (d["key"], d["threadId"]))
    if c["chiefs"]["code"]:
        lines.append("chiefs: %s (%s)" % (c["chiefs"]["code"], c["chiefs"]["detail"]))
    lines.append("completeness: %s" % c["completeness"])
    lines.append("digest: %s" % out["digest"])
    out["lines"] = lines
    return out, RC_OK



def station_auth():
    """Returns (ok, code, lines). The five-step station contract; never proves who typed."""
    obs = []
    if not (os.isatty(0) and os.isatty(1)):
        return False, "STATION_AUTH_NO_TTY", ["stdin and stdout must be a TTY"]

    def run(args, tty):
        try:
            return subprocess.run(["sudo"] + args, stdin=None if tty else subprocess.DEVNULL,
                                  stdout=None if tty else subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, timeout=120).returncode
        except (OSError, subprocess.SubprocessError):
            return None

    rc = run(["-k"], False)
    if rc != 0:
        return False, "STATION_AUTH_FAILED", ["sudo -k failed"]
    rc = run(["-n", "-v"], False)
    if rc is None:
        return False, "STATION_AUTH_FAILED", ["sudo unavailable"]
    if rc == 0:
        return False, "STATION_AUTH_UNPROVABLE", ["sudo -n -v succeeded: a cached or passwordless credential"]
    rc = run(["-v"], True)
    if rc != 0:
        return False, "STATION_AUTH_FAILED", ["sudo -v failed"]
    return True, None, ["station authorization contract passed"]



def verb_designate(opts, warnings):
    sig = opts.get("signals")
    chiefs = opts.get("chief") or []
    ruling = opts.get("ruling")
    if sig not in (None, "on", "off"):
        raise Refuse("BAD_ARGS", RC_USAGE, "--signals on|off")
    if sig == "on" and not ruling:
        raise Refuse("BAD_ARGS", RC_USAGE, "--signals on requires --ruling")
    if sig == "on" and BUILD != "S":
        raise Refuse("SIGNALS_NOT_BUILT", RC_REFUSED, "this build is freeze-only")
    ok, code, lines = station_auth()
    if not ok:
        raise Refuse(code, RC_REFUSED, "; ".join(lines))
    with Lock(cp("brake.lock"), 1.0):
        cur, _ = designation_read()
        keys = list(chiefs) if chiefs else list((cur or {}).get("chiefs") or [])
        if not keys:
            raise Refuse("BAD_ARGS", RC_USAGE, "--chief required")
        sg = dict((cur or {}).get("signals") or {"enabled": False, "ruling": None, "at": None})
        if sig == "on":
            sg = {"enabled": True, "ruling": clean_text(ruling, 200), "at": now_ts()}
        elif sig == "off":
            sg = {"enabled": False, "ruling": None, "at": now_ts()}
        doc = {"v": 1, "chiefs": keys, "signals": sg, "at": now_ts(), "actor": "cli:station"}
        try:
            replace(cp("brake-designated.json"), jbytes(doc))
        except StepError as e:
            raise Refuse("WRITE_FAILED", RC_PARTIAL, "step=%s" % e.step)
        audit({"verb": "designate", "actor": "cli:station", "chiefs": keys, "signals_enabled": sg.get("enabled"),
               "ruling": sg.get("ruling"), "result": "ok"})
    return {"ok": True, "verb": "designate", "designation": doc, "summary": "designated %s" % ",".join(keys)}, RC_OK


def nearest_provider(t, reg, pid):
    for p in chain(t, pid):
        r = reg["procs"].get(p)
        if r and p in t and t[p]["start"] == r["start"]:
            return p
    return None


def protect_evidence(t, reg, P, T):
    """Returns code or None for P's evidence about thread T (D5 step 1.3)."""
    ev = provider_evidence(t, reg, P)
    if not ev["session_id"]:
        return "SESSION_UNPROVEN", ev
    if ev["read_error"]:
        return "SESSION_UNREADABLE", ev
    if T not in ev["log_threads"]:
        return "SESSION_UNPROVEN", ev
    if (ev["log_threads"] - {T}) or (ev["tags"] - {T}):
        return "SESSION_CONTRADICTS", ev
    return None, ev


def verb_protect(opts, warnings):
    T = opts.get("thread")
    if not T:
        raise Refuse("BAD_ARGS", RC_USAGE, "--thread required")
    answer = opts.get("answer")
    events = []
    t = proc_table()
    reg = read_registry()
    ct = read_chief_target()
    with Lock(cp("brake.lock"), 1.0):
        act = active_t3_chiefs(ct) if ct["ok"] else {}
        key = next((k for k, e in act.items() if e["threadId"] == T), None)
        if key is None:
            raise Refuse("NOT_A_CHIEF", RC_REFUSED)
        epoch = act[key].get("epoch")
        P = nearest_provider(t, reg, os.getpid())
        if P is None:
            raise Refuse("NO_PROVIDER_ANCESTOR", RC_REFUSED)
        code, ev = protect_evidence(t, reg, P, T)
        if code:
            raise Refuse(code, RC_REFUSED)
        pid_id = {"pid": P, "start": t[P]["start"]}
        chal_path = cp("brake-challenges", uri_enc(T) + ".json")
        if answer is None:
            nonce = os.urandom(16).hex()
            doc = {"chief": key, "epoch": epoch, "thread": T, "provider": pid_id, "session_id": ev["session_id"],
                   "nonce_sha256": hashlib.sha256(nonce.encode()).hexdigest(), "issued_boot_id": boot(),
                   "issued_uptime_ms": uptime_ms()}
            try:
                ensure_dir(cp("brake-challenges"))
                replace(chal_path, jbytes(doc))
            except (StepError, OSError) as e:
                raise Refuse("WRITE_FAILED", RC_PARTIAL, str(e))
            audit({"verb": "protect", "phase": "challenge", "thread": T, "result": "ok"})
        else:
            try:
                doc = read_receipt_file(chal_path)
            except (OSError, ValueError):
                raise Refuse("NO_CHALLENGE", RC_REFUSED)
            el = uptime_ms() - doc.get("issued_uptime_ms", -1)
            if doc.get("issued_boot_id") != boot() or not (0 <= el <= 600000):
                raise Refuse("CHALLENGE_EXPIRED", RC_REFUSED)
            if hashlib.sha256(str(answer).encode()).hexdigest() != doc.get("nonce_sha256"):
                raise Refuse("BAD_NONCE", RC_REFUSED)
            if doc.get("provider") != pid_id or doc.get("session_id") != ev["session_id"]:
                raise Refuse("PROVIDER_CHANGED", RC_REFUSED)
            if doc.get("chief") != key or doc.get("epoch") != epoch or doc.get("thread") != T:
                raise Refuse("CHIEF_CHANGED", RC_REFUSED)
            old, _ = read_bindings()
            keep = []
            for b in old:
                try:
                    pr = b["provider"]
                    live = int(pr["pid"]) in t and t[int(pr["pid"])]["start"] == str(pr["start"])
                    cur_e = act.get(b.get("chief"), {}).get("epoch")
                    if live and b.get("epoch") == cur_e and b.get("chief") != key:
                        keep.append(b)
                except (KeyError, TypeError, ValueError):
                    pass
            try:
                cwd = os.readlink("/proc/%d/cwd" % P)
            except OSError:
                cwd = None
            keep.append({"chief": key, "epoch": epoch, "thread": T, "provider": pid_id, "cwd": cwd,
                         "bound_at": now_ts(), "session_id": ev["session_id"]})
            try:
                replace(cp("brake-protected.json"), jbytes({"v": 1, "bindings": keep}))
                remove(chal_path)
            except (StepError, OSError) as e:
                raise Refuse("WRITE_FAILED", RC_PARTIAL, str(e))
            audit({"verb": "protect", "phase": "answer", "thread": T, "chief": key, "result": "bound"})
            return {"ok": True, "verb": "protect", "bound": key, "thread": T, "provider": pid_id,
                    "summary": "bound %s to provider %d" % (key, P)}, RC_OK
    barrier("protect-challenged", events)
    msg = "BRAKE PROTECT CHALLENGE: run python3 -I scripts/mission-control/emergency-brake.py protect --thread %s --answer %s\n" % (T, nonce)
    import shutil
    tdir = tempfile.mkdtemp(prefix="brake-protect-")
    try:
        mp = os.path.join(tdir, "msg.txt")
        with open(mp, "w") as f:
            f.write(msg)
        try:
            pr = subprocess.run(["bash", os.path.join(repo_root(), "scripts", "t3", "t3-send.sh"),
                                 "--idempotency-key", "brake-protect:%s:%s" % (T, doc["nonce_sha256"][:12]), T, mp],
                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                timeout=60)
            sent = pr.returncode == 0
        except (OSError, subprocess.SubprocessError):
            sent = False
    finally:
        shutil.rmtree(tdir, ignore_errors=True)
    if not sent:
        warnings.append("challenge send failed")
    return {"ok": True, "verb": "protect", "challenge": "issued", "thread": T, "sent": sent,
            "barrier_events": events, "summary": "challenge sent to thread %s" % T}, RC_OK



def _proc_cwd(pid):
    try:
        return os.readlink("/proc/%d/cwd" % pid)
    except OSError:
        return None


def lock_scan(dirs, recorded):
    reasons, commons, locks = [], set(), []
    for d in dirs:
        if not d or d == "unresolved" or not os.path.isdir(d):
            reasons.append("root unresolved: %s" % d)
            continue
        rc, out = git_out(["rev-parse", "--git-common-dir"], cwd=d)
        if rc != 0 or not out:
            reasons.append("git error in %s" % d)
            continue
        commons.add(os.path.normpath(os.path.join(d, out)))
    for r in recorded or []:
        if not os.path.isdir(r):
            reasons.append("recorded root gone: %s" % r)
        else:
            commons.add(r)

    def onerr(e):
        reasons.append("unreadable: %s" % e.filename)

    for cdir in sorted(commons):
        for dp, dns, fns in os.walk(cdir, followlinks=False, onerror=onerr):
            for n in dns + fns:
                full = os.path.join(dp, n)
                if os.path.islink(full):
                    reasons.append("symlink in common dir: %s" % full)
            for n in fns:
                if n.endswith(".lock"):
                    locks.append(os.path.join(dp, n))
    status = "unknown" if reasons else ("locks" if locks else "clean")
    return {"status": status, "reasons": reasons, "roots": sorted(commons), "locks": sorted(locks)}



def last_audit_field(rid, field):
    try:
        with open(audit_path(), "rb") as f:
            for line in reversed(f.read().split(b"\n")):
                try:
                    o = json.loads(line.decode())
                except ValueError:
                    continue
                if o.get("id") == rid and field in o:
                    return o[field]
    except OSError:
        pass
    return None


def read_receipt_for(halt):
    if not halt or halt.get("tier") != "hard_kill":
        return None, "n/a"
    try:
        r = read_receipt_file(cp("kill-receipts", halt["id"] + ".json"))
    except FileNotFoundError:
        return None, "missing"
    except (OSError, ValueError):
        return None, "unreadable"
    if not receipt_valid(r) or r["id"] != halt["id"] or r["gen"] != halt["gen"]:
        return None, "mismatch"
    return r, "ok"


def is_manual(ds):
    if ds["token"] == "broken":
        return True
    if ds["token"] == "hard":
        _, st = read_receipt_for(ds["halt"])
        return st != "ok"
    return False


def verb_status(opts, warnings):
    ds = derive_state()
    ci = commit_integrity(ds)
    rec = interpret_recovery(False)
    probes = run_probes()
    rows, _ = coverage_rows(probes)
    d0 = d0_lines(probes, warnings)
    des, dst = designation_read()
    halt = ds["halt"]
    manual = is_manual(ds)
    t = proc_table()
    reg = read_registry()
    ct = read_chief_target()
    chiefs = verify_chiefs(t, reg, ct, des, dst)
    out = {"ok": True, "verb": "status", "derived_state": ds["token"], "commit_integrity": ci,
           "gen": halt["gen"] if halt else None, "id": halt["id"] if halt else None,
           "tier": halt["tier"] if halt else None, "receipt": halt["receipt"] if halt else None,
           "recovery": "manual" if manual else recovery_text(rec), "recovery_detail": rec["uncertain"],
           "interrupted": rec["interrupted"], "designation": des, "signals": (des or {}).get("signals"),
           "chiefs": chiefs, "authorization": "not evaluated", "coverage": rows, "lines": d0,
           "poller": poller_marker(), "build": BUILD,
           "test_seams": "active" if seams_active() else "inert",
           "inherited_unresolved": inherited_list(rec)}
    if halt:
        iu = last_audit_field(halt["id"], "id_unverified")
        if iu:
            out["id_unverified"] = iu
        r, _ = read_receipt_for(halt)
        if r and r.get("release", {}).get("durable") is False:
            out["release"] = r["release"]
    out["text"] = ["state: %s" % ds["token"], "commit_integrity: %s" % ci,
                   "recovery: %s" % out["recovery"], "build: %s" % BUILD,
                   "test seams: %s" % out["test_seams"], "authorization: not evaluated"] + d0
    return out, RC_OK


def verb_coverage(opts, warnings):
    probes = run_probes()
    rows, _ = coverage_rows(probes)
    d0 = d0_lines(probes, warnings)
    return {"ok": True, "verb": "coverage", "rows": rows, "probes": probes, "lines": d0,
            "text": d0 + ["%s | %s | %s | %s [%s]" % (r["op"], r["entry"], r["boundary"], r["evidence"], r["tag"])
                          for r in rows]}, RC_OK



def holds_off_present():
    return _present(os.path.join(home(), ".himmel", "state", "holds", "OFF"))


def server_identity():
    p = os.path.join(userdata(), "server-runtime.json")
    try:
        o = read_json_file(p, 65536)
        pid = int(o["pid"])
        return {"pid": pid, "start": ident(pid), "ownerId": o.get("ownerId")}
    except (OSError, ValueError, KeyError, TypeError):
        return {"pid": None, "start": None, "ownerId": None}


W_NAMES = {"W1": "receipt", "W2": "HALT.json", "W3": "MERGE_FREEZE", "W4": "PAUSE", "W5": "HALT.json"}


def freeze_reply(results, state_tok, receipt_failed):
    vis = [k for k, v in results.items() if v in ("durable", "unconfirmed")]
    failed = [W_NAMES[k] for k in ("W1", "W2", "W3", "W4", "W5") if results.get(k) == "failed"]
    unconf = [W_NAMES[k] for k in ("W1", "W2", "W3", "W4", "W5") if results.get(k) == "unconfirmed"]
    suffix = admission_suffix(state_tok)
    if all(results.get(k) == "durable" for k in ("W1", "W2", "W3", "W4", "W5")):
        return "freeze committed; " + suffix, "committed"
    if vis:
        s = "freeze PARTIAL: failed %s; unconfirmed %s; %s" % (", ".join(failed) or "none",
                                                              ", ".join(unconf) or "none", suffix)
        if receipt_failed:
            s += "; RECEIPT_UNWRITABLE"
        return s, "partial"
    return "freeze FAILED: no write of this run became visible; " + suffix, "failed"


def verb_hard_kill(opts, warnings):
    actor = make_actor(opts.get("source", "cli"), opts.get("actor"))
    body = read_stdin_json()
    reason = clean_text(body.get("reason", ""))
    expect = opts.get("expect-digest")
    events = []
    if opts.get("grace-ms") is not None:
        try:
            if not 100 <= int(opts["grace-ms"]) <= 3000:
                raise ValueError
        except ValueError:
            raise Refuse("BAD_ARGS", RC_USAGE, "--grace-ms 100..3000")
    lock = Lock(cp("brake.lock"), 5.0)
    try:
        lock.acquire()
    except Refuse as e:
        if e.code == "LOCK_UNAVAILABLE":
            e.extra["summary"] = "freeze NOT ATTEMPTED: lock"
        raise
    unlocked = False
    try:
        ds0 = derive_state()
        rec = interpret_recovery(True)
        warnings.extend(write_recovery(rec))
        a = alloc_generation()
        stamp = id_stamp()
        rid = make_id(a.gen, stamp)
        extra_audit = {}
        if a.id_unverified:
            extra_audit["id_unverified"] = ",".join(a.id_unverified)
        if a.gen_floor_unproven:
            extra_audit["gen_floor_unproven"] = a.gen_floor_unproven
        try:
            torn = append(cp("brake-ledger.jsonl"), jbytes({"gen": a.gen, "id": rid, "verb": "hard-kill", "ts": now_ts()}))
            if torn:
                extra_audit["torn_tail"] = torn
        except (StepError, OSError):
            extra_audit["ledger_append_failed"] = True
        prior = ds0["halt"] if ds0["token"] == "hard" and ds0["halt"] else None
        esc = prior["id"] if prior else None
        ts_start = now_ts()
        holds_before = holds_off_present()
        results = {}
        receipt = {"v": 1, "gen": a.gen, "id": rid, "state": "in_progress", "superseded_by": None,
                   "escalated_from": esc, "ts_start": ts_start, "ts_end": None, "actor": actor,
                   "source": opts.get("source", "cli"), "reason": reason, "build": BUILD,
                   "id_unverified": ",".join(a.id_unverified) or None, "server": server_identity(),
                   "sentinels": {}, "holds_off": {"present_before": holds_before, "present_after": None},
                   "designation": None, "signals": {"enabled": False, "built": BUILD == "S"}, "chiefs": [],
                   "digest": None, "completeness": None, "incomplete_reasons": [], "protection_uncertain": False,
                   "preconditions": [], "freeze": {}, "targets": [], "spared": [], "protected": [], "excluded": [],
                   "post_kill_residuals": [], "recovery": [], "inherited_unresolved": inherited_list(rec),
                   "merge_operations": [], "repos_scanned": [], "surviving_git_locks": [], "lock_scan": None,
                   "signals_journal": None, "gen_floor_unproven": a.gen_floor_unproven,
                   "ledger_append_failed": extra_audit.get("ledger_append_failed", False),
                   "release": {"phase": None, "at": None, "authorization": None, "overrides": [],
                               "durable": None, "failed_step": None, "entry": None}}
        receipt_failed = False
        draws = 0
        results["W1"] = "failed"
        try:
            ensure_dir(cp("kill-receipts"))
            while True:  # t13b-ok: at most four receipt id draws, then break
                try:
                    results["W1"] = create_once(cp("kill-receipts", rid + ".json"), jbytes(receipt))
                    break
                except Exists:
                    draws += 1
                    if not a.id_unverified or draws > 3:
                        break
                    rid = make_id(a.gen, stamp)
                    receipt["id"] = rid
        except (StepError, OSError):
            results["W1"] = "failed"
        receipt_failed = results["W1"] == "failed"
        halt = {"v": 1, "gen": a.gen, "id": rid, "tier": "hard_kill", "state": "freezing", "ts": ts_start,
                "actor": actor, "source": opts.get("source", "cli"), "message": reason, "pause_launches": True,
                "hold_merges": True, "receipt": rid, "escalated_from": esc}

        def w(key, path, data):
            try:
                results[key] = replace(path, data)
            except (StepError, OSError):
                results[key] = "failed"

        w("W2", cp("HALT.json"), jbytes(halt))
        w("W3", cp("MERGE_FREEZE"), (rid + "\n").encode())
        w("W4", cp("PAUSE"), (rid + "\n").encode())
        if all(results.get(k) == "durable" for k in ("W1", "W2", "W3", "W4")):
            halt["state"] = "frozen"
            w("W5", cp("HALT.json"), jbytes(halt))
        else:
            results["W5"] = "not-attempted"
        after = derive_state()
        reply, outcome = freeze_reply(results, after["token"], receipt_failed)
        receipt["freeze"] = dict(results)
        rpath = cp("kill-receipts", rid + ".json")
        base = {"ok": outcome == "committed", "verb": "hard-kill", "id": rid, "gen": a.gen, "freeze": results,
                "state": after["token"], "reply": reply, "barrier_events": events}
        if outcome != "committed":
            if results.get("W1") in ("durable", "unconfirmed"):
                receipt["state"] = "freeze_incomplete"
                try:
                    replace(rpath, jbytes(receipt))
                except (StepError, OSError):
                    pass
            audit(dict({"verb": "hard-kill", "actor": actor, "id": rid, "gen": a.gen, "result": outcome,
                        "freeze": results}, **extra_audit))
            base["summary"] = reply
            base["code"] = "RECEIPT_UNWRITABLE" if receipt_failed and outcome == "partial" else None
            return base, RC_PARTIAL
        barrier("frozen", events)
        if prior:
            pp = cp("kill-receipts", prior["id"] + ".json")
            try:
                pr_ = read_receipt_file(pp)
                pr_["superseded_by"] = rid
                replace(pp, jbytes(pr_))
            except (OSError, ValueError, StepError):
                warnings.append("could not mark %s superseded" % prior["id"])
        des, dst = designation_read()
        c = census(des, dst)
        snap = snapshot_out(c, des)
        probes = run_probes()
        failed_probe = [p for p in probes if not p["refused"]]
        rc = RC_FROZEN
        if failed_probe:
            code = "NOT_ACTIVATED"
            note = "probe %s returned %s" % (failed_probe[0]["name"], failed_probe[0]["rc"])
            warnings.append("enforcement not active")
        else:
            code, note = "SIGNALS_DISABLED", "digest not compared (signals disabled)"
        pre = [{"name": "probes", "result": "failed" if failed_probe else "ok", "detail": note},
               {"name": "signals", "result": "not-built" if BUILD != "S" else "disabled"}]
        scan = lock_scan([repo_root()] + [x["checkout"] for x in c["merge_operations"]] +
                         [_proc_cwd(x["pid"]) for x in c["roots"]], [])
        reasons = list(c["incomplete"]) + ["signals not sent: %s" % code]
        receipt.update({
            "state": "partial" if (c["confirmed"] or c["incomplete"]) else "complete", "ts_end": now_ts(),
            "sentinels": {"HALT.json": rid, "MERGE_FREEZE": rid, "PAUSE": rid},
            "designation": snap["designation"], "signals": {"enabled": False, "built": BUILD == "S"},
            "chiefs": c["chiefs"]["bound"], "digest": snap["digest"],
            "completeness": "complete" if (not c["confirmed"] and not c["incomplete"]) else "partial",
            "incomplete_reasons": reasons, "protection_uncertain": c["protection_uncertain"],
            "preconditions": pre, "targets": c["confirmed"], "spared": c["spared"], "protected": c["protected"],
            "excluded": [], "post_kill_residuals": [], "recovery": [e for e in c["rec"]["entries"]],
            "merge_operations": c["merge_operations"], "repos_scanned": scan["roots"],
            "surviving_git_locks": scan["locks"], "lock_scan": scan["status"], "census_processes": len(c["t"]),
            "holds_off": {"present_before": holds_before, "present_after": holds_off_present()},
            "freeze": dict(results)})
        final_ok = True
        try:
            replace(rpath, jbytes(receipt))
        except (StepError, OSError):
            final_ok = False
        audit(dict({"verb": "hard-kill", "actor": actor, "id": rid, "gen": a.gen, "result": code,
                    "digest": snap["digest"]}, **extra_audit))
        lock.release()
        unlocked = True
        d0 = d0_lines(probes, warnings)
        wk = send_wake("hard-kill", rid, a.gen, d0,
                       ["trigger: %s" % actor, "paths: %s" % cp(), "reason: %s" % reason,
                        "counts: confirmed %d, spared %d, protected %d" % (len(c["confirmed"]), len(c["spared"]), len(c["protected"])),
                        "receipt: %s" % rpath], warnings)
        base.update({"wake": wk, "code": code, "digest": snap["digest"], "lines": d0, "receipt_state": receipt["state"],
                     "note": note, "snapshot": {k: snap[k] for k in ("roots", "confirmed", "spared", "protected")}})
        base["summary"] = reply + ("; digest not compared (signals disabled)" if code == "SIGNALS_DISABLED" else "; " + note)
        if not final_ok:
            base["code"] = "RECEIPT_INCOMPLETE"
            return base, RC_PARTIAL
        return base, rc
    finally:
        if not unlocked:
            lock.release()


def validate_token(rid, gen, token_id):
    """Returns (ok, why, doc). Does not consume."""
    p = cp("brake-auth", rid + ".json")
    try:
        doc = read_receipt_file(p)
    except FileNotFoundError:
        return False, "no token", None
    except (OSError, ValueError):
        return False, "token unreadable", None
    keys = {"v", "token_id", "receipt", "gen", "update_id", "issued_boot_id", "issued_uptime_ms"}
    if not isinstance(doc, dict) or set(doc.keys()) != keys or doc.get("v") != 1:
        return False, "token malformed", None
    if doc["token_id"] != token_id or doc["receipt"] != rid or doc["gen"] != gen:
        return False, "token does not match this receipt", None
    el = uptime_ms() - doc["issued_uptime_ms"] if isinstance(doc["issued_uptime_ms"], int) else -1
    if doc["issued_boot_id"] != boot() or not (0 <= el <= 60000):
        return False, "token expired", None
    return True, "token valid", doc


def check1(rid, receipt, rec, accept_incomplete):
    if rec["busy"]:
        return "UNKNOWN", "brake lock busy"
    if rec["uncertain"]:
        return "UNKNOWN", "recovery uncertain: " + "; ".join(rec["uncertain"])
    blocks = blocking_entries(rec)
    if blocks:
        return "FAIL", "%d live entries block resume: %s" % (
            len(blocks), ", ".join("%d %s" % (e["pid"], e["class"]) for e in blocks))
    lines, jstat = read_journal(rid)
    sent = any(o.get("kind") == "result" and o.get("result") == "sent" for o in lines)
    if sent:
        if receipt.get("completeness") != "complete" and not accept_incomplete:
            return "FAIL", "signals were sent and the run is %s" % receipt.get("completeness")
        return "PASS", "no live brake-caused state"
    n = sum(1 for x in receipt.get("targets") or [] if live_state(x.get("pid", 0), str(x.get("start"))) != "gone")
    return "PASS", "no signals sent; %d census processes still running" % n


def check2(receipt, accept_restart, warnings, with_list=True):
    srv = receipt.get("server") or {}
    cur = server_identity()
    same = srv.get("pid") is not None and srv.get("pid") == cur["pid"] and srv.get("start") == cur["start"] \
        and cur["start"] is not None
    a = "server unchanged" if same else ("server replaced (accepted)" if accept_restart else "server not the recorded process")
    if not same and not accept_restart:
        return "FAIL", a
    if not with_list:
        return "PASS", a
    tmo = seam_int("EMERGENCY_BRAKE_LIST_TIMEOUT_S", 1, 20, 20, warnings)
    script = os.path.join(repo_root(), "scripts", "t3", "thread-list.sh")
    try:
        p = subprocess.run(["bash", script, "--no-procs"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=tmo, start_new_session=True)
    except subprocess.TimeoutExpired:
        return "UNKNOWN", "%s; thread list timed out" % a
    except OSError:
        return "UNKNOWN", "%s; thread list not runnable" % a
    if p.returncode != 0:
        return "FAIL", "%s; thread list exit %d" % (a, p.returncode)
    return "PASS", "%s; thread list ok" % a


def check3(receipt, extra_dirs):
    dirs = [repo_root()] + [d for d in extra_dirs]
    sc = lock_scan(dirs, list(receipt.get("repos_scanned") or []))
    if sc["status"] == "unknown":
        return "UNKNOWN", "lock scan unknown: " + "; ".join(sc["reasons"][:3])
    if sc["locks"]:
        return "FAIL", "git locks remain: " + ", ".join(sc["locks"][:3])
    return "PASS", "no git locks"


DISCLOSE = "remote merges by processes not observed are unknown"


def check4(receipt, merge_ops, accept_unknown):
    if merge_ops:
        return "FAIL", "live merge process %s; %s" % (", ".join(str(m["pid"]) for m in merge_ops), DISCLOSE)
    recorded = receipt.get("merge_operations") or []
    if recorded and not accept_unknown:
        hints = "; ".join("%s %s" % (m.get("form"), json.dumps(m.get("hints"), sort_keys=True)) for m in recorded)
        return "UNKNOWN", "recorded merge operations %s; %s" % (hints, DISCLOSE)
    return "PASS", "no local merge activity observed; " + DISCLOSE


def build_entry(ds, receipt, opts, rec, rid):
    """Returns (entry_name, error_code). Applies the D6 entry table."""
    halt = ds["halt"]
    if ds["token"] != "hard" or halt is None or halt["id"] != rid:
        return None, "NOT_RESUMABLE"
    if receipt.get("superseded_by"):
        return None, "NOT_RESUMABLE"
    state, hstate = receipt["state"], halt["state"]
    cont = bool(opts.get("continue"))
    if hstate == "releasing":
        if not cont or not (receipt.get("release") or {}).get("entry"):
            return None, "NOT_RESUMABLE"
        ent = receipt["release"]["entry"]
        if ent == "from-incomplete-freeze":
            lines, _ = read_journal(rid)
            if lines:
                return None, "NOT_RESUMABLE"
        return ent, None
    if cont:
        return None, "NOT_RESUMABLE"
    if hstate == "frozen" and state in ("complete", "partial"):
        return "normal", None
    if hstate == "frozen" and state == "interrupted":
        if not opts.get("accept-incomplete"):
            return None, "NOT_RESUMABLE"
        if any(e["class"] == "uncertain_delivery" and e["live"] != "gone" for e in rec["entries"]):
            return None, "NOT_RESUMABLE"
        return "accept-incomplete", None
    if (hstate == "freezing" and state in ("freeze_incomplete", "interrupted")) or \
            (hstate == "frozen" and state == "freeze_incomplete"):
        if not opts.get("from-incomplete-freeze"):
            return None, "NOT_RESUMABLE"
        lines, jstat = read_journal(rid)
        if lines or jstat in ("unreadable", "corrupt"):
            return None, "NOT_RESUMABLE"
        return "from-incomplete-freeze", None
    return None, "NOT_RESUMABLE"


def run_checks(rid, receipt, opts, rec, auth_kind, token_id, c, with_list, warnings, with_sudo):
    lines = []
    s1 = check1(rid, receipt, rec, bool(opts.get("accept-incomplete")))
    reg_bad = [u for u in c["uncertain"] if u.startswith("registry:")]
    if s1[0] == "PASS" and reg_bad:
        s1 = ("UNKNOWN", "provider registry unreadable: " + "; ".join(reg_bad[:2]))
    s2 = check2(receipt, bool(opts.get("accept-server-restart")), warnings, with_list)
    extra = [m["checkout"] for m in c["merge_operations"] if m.get("checkout") and m["checkout"] != "unresolved"]
    unresolved = any(m.get("checkout") == "unresolved" for m in c["merge_operations"])
    s3 = check3(receipt, extra + [x for x in [None] if unresolved])
    s4 = check4(receipt, c["merge_operations"], bool(opts.get("accept-unknown-merges")))
    if auth_kind == "token":
        ok, why, _ = validate_token(rid, receipt["gen"], token_id)
        s5 = ("PASS" if ok else "FAIL", why)
    elif with_sudo:
        ok, code, ls = station_auth()
        s5 = ("PASS" if ok else "FAIL", ls[0] if ls else code)
        if not ok:
            s5 = ("FAIL", "%s: %s" % (code, ls[0] if ls else ""))
    else:
        s5 = ("PASS", "station authorization checked in R1")
    res = [s1, s2, s3, s4, s5]
    return ["check %d %s %s" % (i + 1, r[0], r[1]) for i, r in enumerate(res)], all(r[0] == "PASS" for r in res)


def write_release(rid, receipt, patch):
    p = cp("kill-receipts", rid + ".json")
    receipt = dict(receipt)
    rel = dict(receipt.get("release") or {})
    rel.update(patch)
    receipt["release"] = rel
    if patch.get("_state"):
        receipt["state"] = patch["_state"]
        rel.pop("_state", None)
    replace(p, jbytes(receipt))
    return receipt


def release_steps(rid, halt, receipt, events, entry, auth, overrides):
    """D6 step 4. Returns (status_line, rc, receipt)."""
    rpath_ok = True
    try:
        receipt = write_release(rid, receipt, {"entry": entry, "authorization": auth, "overrides": overrides,
                                               "failed_step": None, "phase": "releasing", "at": now_ts()})
    except (StepError, OSError):
        return "release: incomplete 4.1", RC_PARTIAL, receipt

    def fail(step):
        try:
            return write_release(rid, receipt, {"failed_step": step})
        except (StepError, OSError):
            return receipt

    cur = derive_state()["halt"]
    try:
        if cur is None or cur["state"] != "releasing":
            h = dict(cur or halt)
            h["state"] = "releasing"
            st = replace(cp("HALT.json"), jbytes(h))
            if st != "durable":
                return "release: incomplete 4.1", RC_PARTIAL, fail("4.1")
    except (StepError, OSError):
        return "release: incomplete 4.1", RC_PARTIAL, fail("4.1")
    barrier("release:1", events)
    for step, name in (("4.2", "MERGE_FREEZE"), ("4.3", "PAUSE")):
        try:
            if _present(cp(name)):
                st = remove(cp(name))
                if st != "durable":
                    return "release: incomplete %s" % step, RC_PARTIAL, fail(step)
        except (StepError, OSError):
            return "release: incomplete %s" % step, RC_PARTIAL, fail(step)
        barrier("release:2" if name == "MERGE_FREEZE" else "release:3", events)
    try:
        receipt = write_release(rid, receipt, {"phase": "pending-unlink", "_state": "released"})
    except (StepError, OSError):
        return "release: incomplete 4.4", RC_PARTIAL, fail("4.4")
    barrier("release:4", events)
    try:
        st = remove(cp("HALT.json"))
    except (StepError, OSError):
        return "release: incomplete 4.5", RC_PARTIAL, fail("4.5")
    if st != "durable":
        try:
            receipt = write_release(rid, receipt, {"durable": False, "phase": "done", "failed_step": None})
        except (StepError, OSError):
            pass
        return "release: visible, durability unconfirmed", RC_PARTIAL, receipt
    try:
        receipt = write_release(rid, receipt, {"durable": True, "phase": "done", "failed_step": None})
    except (StepError, OSError):
        pass
    return "RESUMED %s" % rid, RC_OK, receipt


def verb_resume(opts, warnings):
    rid = opts.get("receipt")
    token_id = opts.get("telegram-token")
    station = bool(opts.get("station"))
    station_only = ["from-incomplete-freeze", "accept-incomplete", "accept-server-restart", "accept-unknown-merges"]
    if not rid or station == bool(token_id) or not ID_RE.match(rid):
        raise Refuse("BAD_ARGS", RC_USAGE, "need --receipt and exactly one of --station or --telegram-token")
    if token_id and any(opts.get(k) for k in station_only):
        raise Refuse("BAD_ARGS", RC_USAGE, "station-only flags cannot be used with --telegram-token")
    auth_kind = "station" if station else "token"
    events = []

    def refuse(code, rc, lines=None, extra=None):
        lines = lines or ["check %d UNKNOWN not evaluated" % i for i in range(1, 6)]
        text = lines + ["REFUSED %s" % code]
        out = {"ok": False, "verb": "resume", "checks": lines, "release_status": "REFUSED %s" % code,
               "code": code, "text": text}
        out.update(extra or {})
        return out, rc

    with Lock(cp("brake.lock"), 1.0):
        rec = interpret_recovery(True)
        warnings.extend(write_recovery(rec))
        ds = derive_state()
    if ds["halt"] is None or ds["token"] != "hard" or ds["halt"]["id"] != rid:
        return refuse("NOT_RESUMABLE", RC_REFUSED)
    receipt, rstat = read_receipt_for(ds["halt"])
    if receipt is None:
        return refuse("NOT_RESUMABLE", RC_REFUSED)
    if receipt.get("id_unverified") and token_id:
        return refuse("ID_UNVERIFIED", RC_REFUSED)
    rec = interpret_recovery(False)
    receipt, _ = read_receipt_for(ds["halt"])
    if receipt is None:
        return refuse("NOT_RESUMABLE", RC_REFUSED)
    entry, err = build_entry(ds, receipt, opts, rec, rid)
    if err:
        return refuse(err, RC_REFUSED)
    c = census(*designation_read())
    lines, ok = run_checks(rid, receipt, opts, rec, auth_kind, token_id, c, True, warnings, True)
    barrier("r1-done", events)
    if not ok:
        return refuse("CHECKS_FAILED", RC_REFUSED, lines)
    overrides = [{"flag": k, "why": opts[k]} for k in ("from-incomplete-freeze", "accept-incomplete",
                                                         "accept-unknown-merges") if opts.get(k)]
    if opts.get("accept-server-restart"):
        overrides.append({"flag": "accept-server-restart", "why": True})
    bound = seam_int("EMERGENCY_BRAKE_R2_BOUND_MS", 100, 3000, 3000, warnings)
    with Lock(cp("brake.lock"), 1.0):
        t0 = time.time()
        ds2 = derive_state()
        receipt2, _ = read_receipt_for(ds2["halt"])
        if ds2["halt"] is None or ds2["halt"]["id"] != rid or receipt2 is None or ds2["halt"]["state"] != ds["halt"]["state"]:
            return refuse("STATE_CHANGED", RC_REFUSED, lines)
        if jbytes(receipt2) != jbytes(receipt):
            return refuse("STATE_CHANGED", RC_REFUSED, lines)
        rec2 = interpret_recovery(True)
        c2 = census(*designation_read())
        lines2, ok2 = run_checks(rid, receipt2, opts, rec2, auth_kind, token_id, c2, False, warnings, False)
        barrier("r2-rechecks", events)
        if (time.time() - t0) * 1000 > bound:
            return refuse("R2_BOUND_EXCEEDED", RC_REFUSED, lines2)
        if not ok2:
            return refuse("CHECKS_FAILED", RC_REFUSED, lines2)
        if token_id:
            src = cp("brake-auth", rid + ".json")
            used = cp("brake-auth", "%s.used-%s" % (rid, token_id))
            with Lock(_txn_paths(opts.get("root") or bridge_root())["lock"], 2.0):
                try:
                    if read_receipt_file(src).get("token_id") != token_id:
                        return refuse("TOKEN_CONSUME_FAILED", RC_REFUSED, lines2)
                    os.rename(src, used)
                except (OSError, ValueError):
                    return refuse("TOKEN_CONSUME_FAILED", RC_REFUSED, lines2)
                try:
                    fsync_dir(cp("brake-auth"))
                except OSError:
                    return refuse("TOKEN_CONSUME_UNCONFIRMED", RC_REFUSED, lines2)
        status, rc, final = release_steps(rid, ds2["halt"], receipt2, events, entry,
                                          "token" if token_id else "station", overrides)
        audit({"verb": "resume", "id": rid, "entry": entry, "authorization": auth_kind, "result": status,
               "overrides": overrides})
    wk = None
    if rc in (RC_OK,) or status.startswith("release: visible"):
        wk = send_wake("resume", rid, receipt["gen"], [], ["trigger: resume (%s)" % auth_kind], warnings)
    return {"ok": rc == RC_OK, "verb": "resume", "checks": lines2, "release_status": status, "text": lines2 + [status],
            "wake": wk, "barrier_events": events, "entry": entry}, rc



def verb_clear(opts, warnings):
    why = opts.get("why")
    if not opts.get("station") or not why:
        raise Refuse("BAD_ARGS", RC_USAGE, "clear needs --station --why <text>")
    unk = ["check %d UNKNOWN not evaluated" % i for i in range(1, 6)]
    with Lock(cp("brake.lock"), 1.0):
        ds = derive_state()
        if not is_manual(ds):
            return {"ok": False, "verb": "clear", "code": "NOT_MANUAL", "text": unk + ["REFUSED NOT_MANUAL"],
                    "checks": unk}, RC_REFUSED
        rec = interpret_recovery(True)
        warnings.extend(write_recovery(rec))
        ok1, code1, ls1 = station_auth()
        c1 = ("PASS", ls1[0]) if ok1 else ("FAIL", "%s: %s" % (code1, ls1[0] if ls1 else ""))
        halt = ds["halt"]
        manual_rid = halt["id"] if halt and halt.get("tier") == "hard_kill" else None
        unreadable = []
        d = cp("kill-receipts")
        try:
            for n in os.listdir(d):
                if RECEIPT_NAME_RE.match(n) or n.endswith(".signals.jsonl"):
                    try:
                        with open(os.path.join(d, n), "rb") as f:
                            f.read(1)
                    except OSError:
                        unreadable.append(n)
        except FileNotFoundError:
            pass
        except OSError:
            unreadable.append("kill-receipts")
        if manual_rid and read_receipt_for(halt)[1] == "unreadable" and manual_rid + ".json" not in unreadable:
            unreadable.append(manual_rid + ".json")
        if unreadable:
            c2 = ("FAIL", "unreadable: %s" % ", ".join(unreadable))
        elif rec["uncertain"]:
            c2 = ("UNKNOWN", "recovery uncertain: " + "; ".join(rec["uncertain"]))
        else:
            c2 = ("PASS", "every receipt and journal readable; recovery ok")
        blocks = blocking_entries(rec)
        c3 = ("FAIL", "%d live blocking entries" % len(blocks)) if blocks else ("PASS", "no live blocking identity")
        c = census(*designation_read())
        extra = [m["checkout"] for m in c["merge_operations"] if m.get("checkout")]
        recorded = []
        for n in (os.listdir(d) if os.path.isdir(d) else []):
            m = RECEIPT_NAME_RE.match(n)
            if m:
                try:
                    recorded += read_receipt_file(os.path.join(d, n)).get("repos_scanned") or []
                except (OSError, ValueError):
                    pass
        sc = lock_scan([repo_root()] + extra, recorded)
        if sc["status"] == "unknown":
            c4 = ("UNKNOWN", "lock scan unknown: " + "; ".join(sc["reasons"][:3]))
        elif sc["locks"]:
            c4 = ("FAIL", "git locks remain: " + ", ".join(sc["locks"][:3]))
        else:
            c4 = ("PASS", "no git locks")
        c5 = ("FAIL", "live merge process %s" % ", ".join(str(m["pid"]) for m in c["merge_operations"])) \
            if c["merge_operations"] else ("PASS", "no live merge process")
        res = [c1, c2, c3, c4, c5]
        lines = ["check %d %s %s" % (i + 1, r[0], r[1]) for i, r in enumerate(res)]
        if not all(r[0] == "PASS" for r in res):
            return {"ok": False, "verb": "clear", "code": "CHECKS_FAILED", "checks": lines,
                    "text": lines + ["REFUSED CHECKS_FAILED"]}, RC_REFUSED
        try:
            for name in ("MERGE_FREEZE", "PAUSE", "HALT.json"):
                if _present(cp(name)):
                    remove(cp(name))
        except (StepError, OSError) as e:
            return {"ok": False, "verb": "clear", "code": "CLEAR_INCOMPLETE", "checks": lines,
                    "text": lines + ["REFUSED CLEAR_INCOMPLETE"]}, RC_PARTIAL
        audit({"verb": "clear", "actor": "cli:station", "why": clean_text(why, 200), "observations": lines,
               "result": "cleared"})
    rid = manual_rid or "clear-%s" % id_stamp()
    wk = send_wake("resume", rid, halt["gen"] if halt else 0, [], ["trigger: clear (station)"], warnings)
    return {"ok": True, "verb": "clear", "checks": lines, "text": lines + ["CLEARED"], "wake": wk,
            "state": derive_state()["token"]}, RC_OK



class TxnUncertain(Exception):
    pass


def _txn_paths(root):
    return {"lock": os.path.join(root, "brake-route.lock"), "log": os.path.join(root, "brake-txn.jsonl"),
            "claims": os.path.join(root, "brake-claims"), "pending": os.path.join(root, "brake-pending"),
            "floor": os.path.join(root, "brake-claims", ".floor")}


def txn_read_log(path):
    try:
        with open(path, "rb") as f:
            blob = f.read()
    except FileNotFoundError:
        return [], 0
    except OSError:
        raise TxnUncertain("log unreadable")
    torn = 0
    if blob and not blob.endswith(b"\n"):
        keep = blob.rfind(b"\n") + 1
        torn = len(blob) - keep
        blob = blob[:keep]
    recs = []
    for raw in blob.split(b"\n"):
        if not raw:
            continue
        try:
            o = json.loads(raw.decode())
            if not isinstance(o, dict):
                raise ValueError
            recs.append(o)
        except (ValueError, UnicodeDecodeError):
            raise TxnUncertain("corrupt log line")
    return recs, torn


def move_file(src, dst_dir):
    ensure_dir(dst_dir)
    dst = os.path.join(dst_dir, os.path.basename(src))
    os.rename(src, dst)
    fsync_dir(dst_dir)
    fsync_dir(os.path.dirname(src))


def read_floor(P):
    try:
        with open(P["floor"]) as f:
            return int(f.read().strip())
    except FileNotFoundError:
        return 0
    except PermissionError:
        try:
            os.lstat(P["floor"])
        except OSError:
            return 0
        raise Refuse("BRIDGE_STATE_UNCERTAIN", RC_PARTIAL, "claim floor unreadable")
    except (OSError, ValueError):
        raise Refuse("BRIDGE_STATE_UNCERTAIN", RC_PARTIAL, "claim floor unreadable")


def apply_effect(P, e):
    k = e["kind"]
    if k == "claim":
        ensure_dir(P["claims"])
        try:
            create_once(os.path.join(P["claims"], str(e["update_id"])), jbytes({"update_id": e["update_id"]}))
        except Exists:
            pass
    elif k == "floor":
        ensure_dir(P["claims"])
        v = max(read_floor(P), int(e["value"]))
        if replace(P["floor"], ("%d\n" % v).encode()) != "durable":
            raise StepError("fsync-dir", OSError("claim floor directory sync unconfirmed"), True, P["floor"])
    elif k == "prune":
        floor = read_floor(P)
        for n in e["ids"]:
            if int(n) <= floor:
                try:
                    remove(os.path.join(P["claims"], str(n)))
                except StepError as se:
                    if not isinstance(se.err, FileNotFoundError):
                        raise
    elif k == "pending-create":
        ensure_dir(P["pending"])
        create_once(os.path.join(P["pending"], "%s.json" % e["update_id"]), jbytes(e["doc"]))
    elif k == "move":
        if os.path.lexists(e["from"]):
            move_file(e["from"], e["to_dir"])
    elif k == "mint":
        ensure_dir(cp("brake-auth"))
        create_once(e["path"], jbytes(e["doc"]))
    elif k == "rename":
        if os.path.lexists(e["from"]):
            os.rename(e["from"], e["to"])
            fsync_dir(os.path.dirname(e["to"]))


def rollback_effect(P, e):
    k = e["kind"]
    if k == "pending-create":
        pth = os.path.join(P["pending"], "%s.json" % e["update_id"])
        if os.path.lexists(pth):
            move_file(pth, os.path.join(P["pending"], "consumed"))
    elif k == "mint":
        if os.path.lexists(e["path"]):
            try:
                tid = read_receipt_file(e["path"]).get("token_id")
            except (OSError, ValueError):
                tid = None
            if tid == e.get("token_id") or tid is None:
                os.rename(e["path"], os.path.join(os.path.dirname(e["path"]), "%s.stale-%s" % (
                    os.path.basename(e["path"])[:-5], e.get("token_id"))))
                fsync_dir(os.path.dirname(e["path"]))
    else:
        apply_effect(P, e)


def sweep_tmp(*dirs):
    for d in dirs:
        try:
            for n in os.listdir(d):
                if n.startswith(".tmp-"):
                    _rm_quiet(os.path.join(d, n))
        except OSError:
            pass


def code_hash(code):
    return hashlib.sha256(str(code).encode()).hexdigest()


def txn_plan(P, op, warnings):
    """Returns (effects, outcome, result). Reads only."""
    k = op.get("op")
    uid = op.get("update_id")
    if k in ("claim", "issue", "confirm") and not isinstance(uid, int):
        raise Refuse("BAD_ARGS", RC_USAGE, "update_id must be an integer")
    if k == "claim":
        if os.path.lexists(os.path.join(P["claims"], str(uid))) or uid <= read_floor(P):
            return [], "replay", {"ok": False, "outcome": "replay"}
        eff = [{"kind": "claim", "update_id": uid}]
        try:
            ids = sorted(int(n) for n in os.listdir(P["claims"]) if n.isdigit())
        except OSError:
            ids = []
        ids = sorted(set(ids + [uid]))
        if len(ids) > 1000:
            pr = ids[:len(ids) - 500]
            eff.append({"kind": "floor", "value": max(pr)})
            eff.append({"kind": "prune", "ids": [n for n in pr if n != uid]})
        return eff, "claimed", {"ok": True, "outcome": "claimed"}
    if k == "issue":
        if os.path.lexists(os.path.join(P["pending"], "%s.json" % uid)):
            return [], "replay", {"ok": False, "outcome": "replay"}
        code = os.urandom(4).hex()
        doc = {"v": 1, "update_id": uid, "kind": op.get("kind"), "chat": op.get("chat"), "user": op.get("user"),
               "code_sha256": code_hash(code), "digest": op.get("digest"), "receipt": op.get("receipt"),
               "reason": clean_text(op.get("reason", ""), 200), "issued_boot_id": boot(),
               "issued_uptime_ms": uptime_ms()}
        return [{"kind": "pending-create", "update_id": uid, "doc": doc}], "issued", {"ok": True, "outcome": "issued", "code": code}
    if k == "confirm":
        try:
            ids = sorted(int(n[:-5]) for n in os.listdir(P["pending"]) if n.endswith(".json") and n[:-5].isdigit())
        except FileNotFoundError:
            ids = []
        below = [i for i in ids if i < uid]
        if not below:
            return [], "no-pending", {"ok": False, "outcome": "no pending code"}
        sel = below[-1]
        eff, superseded = [], below[:-1]
        for i in superseded:
            eff.append({"kind": "move", "from": os.path.join(P["pending"], "%d.json" % i),
                        "to_dir": os.path.join(P["pending"], "superseded")})
        spath = os.path.join(P["pending"], "%d.json" % sel)
        try:
            doc = read_json_file(spath, 65536)
        except (OSError, ValueError):
            doc = None
        valid = False
        if isinstance(doc, dict) and not op.get("malformed"):
            el = uptime_ms() - doc.get("issued_uptime_ms", -1)
            valid = (doc.get("chat") == op.get("chat") and doc.get("user") == op.get("user")
                     and doc.get("kind") == op.get("kind") and doc.get("issued_boot_id") == boot()
                     and 0 <= el <= 60000 and isinstance(op.get("code"), str)
                     and hmac_eq(code_hash(op["code"]), str(doc.get("code_sha256"))))
        eff.append({"kind": "move", "from": spath, "to_dir": os.path.join(P["pending"], "consumed")})
        res = {"ok": False, "selected": sel, "superseded": superseded, "outcome": "invalid"}
        if not valid:
            return eff, "invalid", res
        res.update({"ok": True, "outcome": "ok", "digest": doc.get("digest"), "receipt": doc.get("receipt")})
        if op.get("kind") == "resume":
            rid = doc.get("receipt")
            if not isinstance(rid, str) or not ID_RE.match(rid):
                res.update({"ok": False, "outcome": "invalid"})
                return eff, "invalid", res
            tpath = cp("brake-auth", rid + ".json")
            if os.path.lexists(tpath):
                try:
                    old = read_receipt_file(tpath)
                    oel = uptime_ms() - old["issued_uptime_ms"]
                    fresh = old["issued_boot_id"] == boot() and 0 <= oel <= 60000
                    otid = old["token_id"]
                except (OSError, ValueError, KeyError, TypeError):
                    res.update({"ok": False, "outcome": "authorization ambiguous"})
                    return eff, "ambiguous", res
                if fresh:
                    res.update({"ok": False, "outcome": "resume in progress; retry after 60 s"})
                    return eff, "in-progress", res
                eff.append({"kind": "rename", "from": tpath, "to": cp("brake-auth", "%s.stale-%s" % (rid, otid))})
            tid = os.urandom(16).hex()
            tdoc = {"v": 1, "token_id": tid, "receipt": rid, "gen": (ID_RE.match(rid) and int(ID_RE.match(rid).group(1))),
                    "update_id": uid, "issued_boot_id": boot(), "issued_uptime_ms": uptime_ms()}
            eff.append({"kind": "mint", "path": tpath, "token_id": tid, "doc": tdoc})
            res["token_id"] = tid
        return eff, "ok", res
    if k == "retire":
        rid, tid = op.get("receipt"), op.get("token_id")
        if not (isinstance(rid, str) and ID_RE.match(rid) and isinstance(tid, str)):
            raise Refuse("BAD_ARGS", RC_USAGE, "retire needs receipt and token_id")
        tpath = cp("brake-auth", rid + ".json")
        if not os.path.lexists(tpath):
            return [], "retire-noop", {"ok": True, "outcome": "retire-noop"}
        try:
            cur = read_receipt_file(tpath).get("token_id")
        except (OSError, ValueError):
            cur = None
        if cur != tid:
            return [], "retire-mismatch", {"ok": True, "outcome": "retire-mismatch"}
        return ([{"kind": "rename", "from": tpath, "to": cp("brake-auth", "%s.stale-%s" % (rid, tid))}],
                "retired", {"ok": True, "outcome": "retired"})
    raise Refuse("BAD_ARGS", RC_USAGE, "unknown op")


def hmac_eq(a, b):
    import hmac
    return hmac.compare_digest(a.encode(), b.encode())


def verb_bridge_txn(opts, warnings):
    root = opts.get("root")
    if not root:
        raise Refuse("BAD_ARGS", RC_USAGE, "--root required")
    op = read_stdin_json()
    if isinstance(op, dict) and op.get("op") in ("issue", "confirm", "retire") and (not boot() or uptime_ms() < 0):
        raise Refuse("BRIDGE_STATE_UNCERTAIN", RC_PARTIAL, "boot clock unavailable")
    P = _txn_paths(root)
    events = []
    with Lock(P["lock"], 2.0):
        barrier("txn-locked", events)
        try:
            recs, torn = txn_read_log(P["log"])
        except TxnUncertain as e:
            raise Refuse("BRIDGE_STATE_UNCERTAIN", RC_PARTIAL, str(e))
        extra_intent = {}
        if torn:
            try:
                fd = os.open(P["log"], os.O_RDWR | os.O_NOFOLLOW)
                size = os.fstat(fd).st_size
                os.ftruncate(fd, size - torn)
                os.fsync(fd)
                os.close(fd)
            except OSError:
                raise Refuse("BRIDGE_STATE_UNCERTAIN", RC_PARTIAL, "cannot repair torn tail")
            extra_intent["torn_tail"] = torn
        try:
            if recs and recs[-1].get("t") == "intent":
                last = recs[-1]
                for e in last.get("effects") or []:
                    rollback_effect(P, e)
                sweep_tmp(P["pending"], cp("brake-auth"), P["claims"])
                append(P["log"], jbytes({"t": "commit", "txn": last.get("txn"), "recovered": True}))
        except (StepError, OSError) as e:
            raise Refuse("COULD_NOT_COMPLETE", RC_PARTIAL, "recovery: %s" % e)
        sweep_tmp(P["pending"], cp("brake-auth"), P["claims"])
        eff, outcome, result = txn_plan(P, op, warnings)
        txn = os.urandom(6).hex()
        intent = {"t": "intent", "txn": txn, "op": op.get("op"), "update_id": op.get("update_id"),
                  "effects": [{k: v for k, v in e.items() if k != "doc"} for e in eff]}
        intent.update(extra_intent)
        try:
            ensure_dir(root)
            append(P["log"], jbytes(intent))
        except (StepError, OSError) as e:
            raise Refuse("COULD_NOT_COMPLETE", RC_PARTIAL, "intent: %s" % e)
        try:
            for e in eff:
                apply_effect(P, e)
        except (StepError, OSError, Exists) as e:
            raise Refuse("COULD_NOT_COMPLETE", RC_PARTIAL, "effect: %s" % e)
        commit = {"t": "commit", "txn": txn, "outcome": outcome}
        if "selected" in result:
            commit["selected"], commit["superseded"] = result["selected"], result["superseded"]
        try:
            append(P["log"], jbytes(commit))
        except (StepError, OSError) as e:
            raise Refuse("COULD_NOT_COMPLETE", RC_PARTIAL, "commit: %s" % e)
    result["barrier_events"] = events
    result["verb"] = "bridge-txn"
    return result, RC_OK



VALUE_FLAGS = {"source", "actor", "expect-digest", "grace-ms", "receipt", "telegram-token", "from-incomplete-freeze",
               "accept-incomplete", "accept-unknown-merges", "why", "thread", "answer", "chief", "signals",
               "ruling", "root"}
BOOL_FLAGS = {"json", "station", "continue", "accept-server-restart"}
VERBS = {
    "soft-halt": verb_soft_halt, "lift": verb_lift, "status": verb_status, "coverage": verb_coverage,
    "snapshot": verb_snapshot, "hard-kill": verb_hard_kill, "resume": verb_resume, "clear": verb_clear,
    "protect": verb_protect, "designate": verb_designate, "bridge-txn": verb_bridge_txn,
}


def parse_args(argv):
    opts, verb = {}, None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a.startswith("--"):
            name = a[2:]
            if "=" in name:
                name, val = name.split("=", 1)
                argv = argv[:i + 1] + argv[i + 1:]
                if name in VALUE_FLAGS:
                    if name == "chief":
                        opts.setdefault("chief", []).append(val)
                    else:
                        opts[name] = val
                    i += 1
                    continue
            if name in BOOL_FLAGS:
                opts[name] = True
            elif name in VALUE_FLAGS:
                if i + 1 >= len(argv):
                    raise Refuse("BAD_ARGS", RC_USAGE, "--%s needs a value" % name)
                i += 1
                if name == "chief":
                    opts.setdefault("chief", []).append(argv[i])
                else:
                    opts[name] = argv[i]
            else:
                raise Refuse("BAD_ARGS", RC_USAGE, "unknown flag --%s" % name)
        elif verb is None:
            verb = a
        else:
            raise Refuse("BAD_ARGS", RC_USAGE, "unexpected argument %s" % a)
        i += 1
    return verb, opts


def emit(res, rc, warnings, as_json):
    if as_json:
        out = dict(res)
        out["warnings"] = warnings
        sys.stdout.write(json.dumps(out, sort_keys=True) + "\n")
        return
    for w in warnings:
        sys.stdout.write("⚠️ %s\n" % w)
    if "text" in res:
        for ln in res["text"]:
            sys.stdout.write(ln + "\n")
        return
    if res.get("summary"):
        sys.stdout.write(res["summary"] + "\n")
    for ln in res.get("lines") or []:
        sys.stdout.write(ln + "\n")
    if res.get("verb") == "bridge-txn" or res.get("verb") == "snapshot":
        pass


def main(argv):
    warnings = []
    as_json = "--json" in argv
    try:
        verb, opts = parse_args(argv)
        if verb not in VERBS:
            raise Refuse("BAD_ARGS", RC_USAGE, "unknown verb %r" % verb)
        if verb == "bridge-txn":
            as_json = True
        res, rc = VERBS[verb](opts, warnings)
        emit(res, rc, warnings, as_json)
        if res.get("code") and rc not in (RC_OK,):
            sys.stderr.write("BRAKE-ERR %s %s\n" % (res["code"], res.get("note", "")))
        return rc
    except Refuse as e:
        sys.stderr.write("BRAKE-ERR %s %s\n" % (e.code, e.detail))
        out = {"ok": False, "code": e.code, "detail": e.detail}
        out.update(e.extra)
        if e.extra.get("summary") and not as_json:
            sys.stdout.write(e.extra["summary"] + "\n")
        elif as_json:
            sys.stdout.write(json.dumps(dict(out, warnings=warnings), sort_keys=True) + "\n")
        return e.rc
    except BrokenPipeError:
        return RC_OK
    except Exception as e:  # noqa: BLE001
        sys.stderr.write("BRAKE-ERR INTERNAL %s: %s\n" % (type(e).__name__, e))
        return RC_PARTIAL


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
