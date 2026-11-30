#!/usr/bin/python3 -I
"""afk-sudo — run one privileged command after a Telegram TOTP approval.

Linux only: requires O_PATH and /proc/self/fd for safe opened-object validation.

Installed root-owned to /usr/local/libexec/himmel/afk-sudo by install.sh and
reached through one sudoers NOPASSWD rule that names that copy, never this repo
file (a repo file is agent-writable). Off by default: the station config ships
`"enabled": false` with an empty allowlist.

  afk-sudo request ID...      --session S --ticket T --cwd DIR -- ARGV...   (allowlisted class, root)
  afk-sudo run-request        --session S --ticket T --blocked-by B [--as USER] [--cwd DIR] [--why W] -- ARGV...
                              (stdin of this process is the command's stdin, at most 64 KiB)
  afk-sudo op-request         --session S --ticket T [--proof] NAME key=value...   (a named station op from scripts/station-ops;
                              --proof reads the operator's TOTP code from stdin: the request may take the reserved slot)
  afk-sudo approve ID --from SENDER --chat CHAT [--via telegram|ssh --approver NAME]   (`NONCE CODE` is read from stdin)
  afk-sudo deny ID --from SENDER --chat CHAT [--via telegram|ssh --approver NAME]   (`NONCE` is read from stdin; after three
                              wrong nonces on the id, `NONCE CODE`)
  afk-sudo status ID  |  run-status ID
  afk-sudo lockdown --from SENDER --chat CHAT [--with-nonce]   (operator only. Bare: root sends a lockdown nonce through
                              the notice bot. --with-nonce, that nonce on stdin: sets enabled: false and denies every
                              pending request. Takes nothing that turns anything on)
  afk-sudo run-result ID [--stream stdout|stderr]
  afk-sudo grant-request      --session S --cwd DIR [--ticket T] [--why W] [--desc D]   (the command's bytes on stdin; D is
                              the Bash call's own description, shown on the notice as the agent's claim)
  afk-sudo grant-spend        --session S --sha256 H --cwd DIR
  afk-sudo mode [-- ARGV...]   (with ARGV it adds `admits=true|false`: whether run-request's mode would take that argv)

The grant kind (`"grant": {"enabled": true}` in the station config, off by default) lets one
classifier-refused Bash command skip the classifier once. scripts/hooks/approval-grant-request.sh files the
refused command's exact bytes; root freezes them with every file they name and sends the notice, and an approved
code writes a root-only grant plus a root-owned hash-only marker. scripts/hooks/approval-grant-check.sh, the
last PreToolUse Bash member, spends it on the byte-identical retry in the same session and cwd and returns
allow only on `result=granted`; every other hook still runs, and a deny from any of them wins.

The run kind (`run-request`) is mode-switched by the station config: `"mode": "allowlist"`
(the default, also any other or absent value) runs only an argv a class names, as the class's
run_as; `"mode": "all"` runs any argv as `operator_user` (or root with `--as root`). Either way
the never-remote floor (never_remote.py) refuses a request before the operator sees it, and it is frozen into a
root-owned record whose hash the executor re-checks, with the argv0, file and cwd identities,
after the code is accepted.

A session reaches `run-request` through scripts/lib/afk-run (sudo -n, then it polls run-status and
relays the captured output and exit status); scripts/lib/afk-sudo-request does the same for `request`.

Root alone tells the operator what a request is: once a request is filed, this helper sends the facts
message through the notice bot (its token in the root-only /etc/himmel/afk-sudo/notice-bot.env, which no
session can read), with a 4-character nonce. The approval is `NONCE CODE`: a code typed in reply to a
look-alike message, sent by a session through the bridge bot, carries no valid nonce and approves nothing.
No notice bot, or a notice that cannot be sent, refuses the request. After a run root sends the result
(exit status, duration, the last stderr lines redacted, never stdout) the same way.

Prints `result=<word> …` lines. Exit 0 ok, 5 refused, 2 usage.
Test seam: AFK_SUDO_ROOT (a sandbox root), AFK_SUDO_NOW (epoch seconds) and AFK_SUDO_RUN=1 (the
run kind on) are honoured only when euid != 0; there the files must be owned by the caller
instead of root and a run keeps the caller's uid. Outside the seam a non-root run is refused.
"""
import argparse
import base64
import ctypes
import errno
import fcntl
import hashlib
import hmac
import html
import json
import os
import pwd
import re
import selectors
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import approval_broker as ab  # noqa: E402
import never_remote as nr  # noqa: E402

RUN_TIMEOUT_S = 120
# The run kind ships on (slice 1b, with the root-sent notice); run.enabled in the station config still gates it.
RUN_KIND_SHIPPED = True
SEAM = os.geteuid() != 0 and bool(os.environ.get("AFK_SUDO_ROOT"))
ROOT = os.environ["AFK_SUDO_ROOT"] if SEAM else "/"
OWNER = os.geteuid() if SEAM else 0
CONFIG = os.path.join(ROOT, "etc/himmel/afk-sudo.json")
SEED = os.path.join(ROOT, "etc/himmel/afk-sudo/totp.seed")
STATE = os.path.join(ROOT, "var/lib/himmel/afk-sudo")
LEDGER = os.path.join(ROOT, "var/log/himmel/afk-sudo.jsonl")
RECORDS = os.path.join(STATE, "records")
FILES = os.path.join(STATE, "files")
RESULTS = os.path.join(STATE, "results")
NOTICE_ENV = os.path.join(ROOT, "etc/himmel/afk-sudo/notice-bot.env")
GRANTS = os.path.join(STATE, "grants")
# World-readable, root-owned: one empty `<sha256>.<id>` per live grant, so the PreToolUse check calls sudo only
# for a command that has one. A marker is a hint, never the authority: the root-only grant in GRANTS is.
MARKS = os.path.join(ROOT, "var/lib/himmel/afk-grants")
# The op kind's root-owned scripts, schemas and manifest (install.sh); the repo copy is never executed.
OPS = os.path.join(ROOT, "usr/local/libexec/himmel/ops")
SHA_RE = re.compile(r"[0-9a-f]{64}")

FIXED_PATH = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
READ_CAP = 64 * 1024
OUT_CAP = 256 * 1024
ID_RE = re.compile(r"[a-z2-7]{8}")
BLOCKED_BY = re.compile(r"classifier|prompt|operator-step|hook:[A-Za-z0-9._-]{1,60}")
PSEUDO = ("/proc/", "/sys/", "/dev/")


def now():
    if SEAM and os.environ.get("AFK_SUDO_NOW"):
        return float(os.environ["AFK_SUDO_NOW"])
    return time.time()


def clean(s, n=200):
    return "".join(c if c.isprintable() else "?" for c in str(s))[:n]


def cfg_int(d, key, default, lo, hi):
    v = d.get(key) if isinstance(d, dict) else None
    return min(hi, max(lo, v)) if isinstance(v, int) and not isinstance(v, bool) else default


def run_block(config):
    return config["run"] if isinstance(config.get("run"), dict) else {}


def mode_of(config):
    return "all" if config.get("mode") == "all" else "allowlist"


def run_shipped():
    return RUN_KIND_SHIPPED or (SEAM and os.environ.get("AFK_SUDO_RUN") == "1")


def run_enabled(config):
    return run_shipped() and run_block(config).get("enabled") is True


def grant_block(config):
    return config["grant"] if isinstance(config.get("grant"), dict) else {}


def grant_enabled(config):
    return grant_block(config).get("enabled") is True


def grant_ttl(config):
    return cfg_int(grant_block(config), "ttl_s", 900, 30, 3600)


def match_class(config, argv):
    """(class name, argv to run) for the one class argv matches exactly, else None."""
    classes = config.get("classes")
    if not isinstance(classes, dict):
        return None
    for name, cls in classes.items():
        tpl = cls.get("argv") if isinstance(cls, dict) else None
        units = cls.get("unit", []) if isinstance(cls, dict) else []
        if not isinstance(tpl, list) or not tpl or not all(isinstance(a, str) for a in tpl) or not tpl[0].startswith("/"):
            continue
        if len(argv) != len(tpl) or argv[0] not in (tpl[0], os.path.basename(tpl[0])):
            continue
        run = [tpl[0]]
        for want, got in zip(tpl[1:], argv[1:]):
            if want == "{unit}" and isinstance(units, list) and got in units:
                run.append(got)
            elif want != "{unit}" and want == got:
                run.append(got)
            else:
                break
        else:
            return name, run
    return None


# --- the run kind: freezing a request ---
def user_pw(name):
    try:
        return pwd.getpwnam(name) if isinstance(name, str) and name else None
    except KeyError:
        return None


def find_cmd(argv0, cwd):
    """The absolute path argv[0] resolves to (a path as given, else the fixed PATH), else None.
    Not normalised: `link/../x` is what the kernel opens, and that is what is hashed and exec'd."""
    if "/" in argv0:
        cands = [argv0 if argv0.startswith("/") else os.path.join(cwd, argv0)]
    else:
        cands = [os.path.join(d, argv0) for d in FIXED_PATH.split(":")]
    for c in cands:
        if os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


def setpriv_path():
    for d in FIXED_PATH.split(":"):
        c = os.path.join(d, "setpriv")
        if os.access(c, os.X_OK):
            return c
    return None


def open_regular(path):
    """Open a regular file for reading. A link into /proc, /sys or /dev, a FIFO and any other
    non-regular file are refused: root reading one could hang or flood the helper."""
    if os.path.realpath(path).startswith(PSEUDO):
        raise OSError(errno.EINVAL, "pseudo-file", path)
    fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
    read_fd = None
    try:
        fd_path = f"/proc/self/fd/{fd}"
        if os.readlink(fd_path).startswith(PSEUDO):
            raise OSError(errno.EINVAL, "pseudo-file", path)
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError(errno.EINVAL, "not a regular file", path)
        # Linux struct statfs starts with f_type and fits in 32 machine words.
        # Check the fd: another namespace can expose procfs outside /proc.
        fs = (ctypes.c_long * 32)()
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.fstatfs(fd, ctypes.byref(fs)) != 0:
            err = ctypes.get_errno()
            raise OSError(err, os.strerror(err), path)
        if fs[0] in (0x9FA0, 0x62656572):  # PROC_SUPER_MAGIC, SYSFS_MAGIC
            raise OSError(errno.EINVAL, "pseudo-filesystem", path)
        read_fd = os.open(fd_path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOCTTY)
        return os.fdopen(read_fd, "rb")
    except OSError:
        if read_fd is not None:
            os.close(read_fd)
        raise
    finally:
        os.close(fd)


def hash_open(f):
    h = hashlib.sha256()
    for chunk in iter(lambda: f.read(1 << 16), b""):
        h.update(chunk)
    return h.hexdigest()


def dev_ino(f):
    st = os.fstat(f.fileno())
    return [st.st_dev, st.st_ino]


def path_only(f):
    """A path-only (O_PATH) descriptor of the file f has open: it names that file for exec but cannot be read."""
    return os.open(f"/proc/self/fd/{f.fileno()}", os.O_PATH | os.O_CLOEXEC)


def verify_open(path, sha256, ident):
    """Open path once and hash that open file: the file when it is the frozen one (same sha256, same
    st_dev and st_ino), else None. The caller starts the program from this descriptor, never from the
    path again, so a name swapped after this check is not what runs."""
    f = open_regular(path)
    try:
        if dev_ino(f) == ident and hash_open(f) == sha256:
            return f
    except BaseException:
        f.close()
        raise
    f.close()
    return None


INTERPRETERS = re.compile(r"(ba|da|z|k)?sh|python[0-9.]*|perl|ruby|php|lua")


def script_operand(rec):
    """Index in rec["argv"] of the file an interpreter runs as its script: the first bound file among
    the words that are no option, when argv[0] is a known interpreter and no option before it supplies
    the program (-c, -m, -e) or is a long option. Words that name no file (the `ignore` of
    `-W ignore`) are skipped. Else None."""
    argv = rec["argv"]
    if not INTERPRETERS.fullmatch(os.path.basename(argv[0])):
        return None
    for i, a in enumerate(argv[1:], 1):
        if a.startswith("--") or (a.startswith("-") and re.search(r"[cme]", a)):
            return None
        if not a.startswith("-") and rec["targets"][i].startswith("file:"):
            return i
    return None


class BadFile(Exception):
    """An argv element names something the helper will not bind: refused, never skipped."""


def bind_target(a, cwd):
    """What an argv element names, as the kernel resolves it (links first, then ..): ("file", path),
    ("dir", path), ("none", path) when nothing is there yet (path is where it would land, so a
    link moved above it or a dangling link retargeted changes it), or None for an element that
    is no path (empty, NUL, over 4096 characters, /dev/null). A pseudo-file
    (under /proc, /sys, /dev; only /dev/null is let through), a FIFO or other non-regular file, an
    entry that cannot be examined, and a path the kernel cannot walk (`nr.landing`: a walk that
    fails for any reason but a missing name or a name under a non-directory, such as a link past PATH_MAX that plain realpath would
    leave as a name, or a name past NAME_MAX, a `python -c` program with a long run among them)
    raise BadFile: a run that is not bound by hash must not go ahead."""
    if not a or "\0" in a or len(a) > 4096:
        return None
    joined = a if a.startswith("/") else os.path.join(cwd, a)
    lex = os.path.normpath(joined)
    real = nr.landing(joined)
    if real is None:
        raise BadFile(a)
    if real == "/dev/null":
        return None
    if lex.startswith(PSEUDO) or real.startswith(PSEUDO):
        raise BadFile(a)
    try:
        mode = os.stat(real).st_mode
    except OSError as e:
        if e.errno in (errno.ENOENT, errno.ENOTDIR):
            return "none", real
        raise BadFile(a) from e
    if stat.S_ISDIR(mode):
        return "dir", real
    if not stat.S_ISREG(mode):
        raise BadFile(a)
    return "file", real


def target_key(t):
    """The comparable form of a bind_target result: "file:/p", "dir:/p", "none:/p" or "" for an
    element that is no path."""
    return f"{t[0]}:{t[1]}" if t else ""


def collect_files(argv, cwd, op_uid):
    """Every argv element naming a regular file: hashed, and read when it is small and the
    operator could read it themselves (a root-only file is hashed, never read or shown).
    The recorded path is the resolved one. Returns (files, targets): targets holds one
    target_key per argv element, taken in the same pass, so the executor can require each
    element to resolve to the same thing again. Raises BadFile for an element that cannot be bound."""
    seen, out, targets = set(), [], []
    for a in argv:
        t = bind_target(a, cwd)
        targets.append(target_key(t))
        if t is None or t[0] != "file" or t[1] in seen:
            continue
        p = t[1]
        seen.add(p)
        try:
            with open_regular(p) as f:
                st = os.fstat(f.fileno())
                head = f.read(READ_CAP + 1)
                h, n = hashlib.sha256(head), len(head)
                for chunk in iter(lambda: f.read(1 << 16), b""):
                    h.update(chunk)
                    n += len(chunk)
        except OSError as e:
            raise BadFile(a) from e
        body = head if n <= READ_CAP and (st.st_mode & 0o004 or st.st_uid == op_uid) else None
        out.append(({"path": p, "sha256": h.hexdigest(), "bytes": n, "dev_ino": [st.st_dev, st.st_ino], "shown": body is not None}, body))
    return out, targets


def rec_hash(rec):
    body = {k: v for k, v in rec.items() if k != "id"}
    return hashlib.sha256(json.dumps(body, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def private_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    ab.check_safe(path, OWNER, kind="dir", secret=True)


def write_private(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)


def prune(live):
    """Drop the record, result and file copies of ids that left the done window."""
    for d in (RECORDS, RESULTS):
        if os.path.isdir(d):
            for name in os.listdir(d):
                if name.split(".")[0] not in live:
                    os.unlink(os.path.join(d, name))
    if os.path.isdir(FILES):
        for name in os.listdir(FILES):
            if name not in live:
                shutil.rmtree(os.path.join(FILES, name), ignore_errors=True)


def cut_argv(argv):
    return [clean(a if len(a) <= 120 else a[:100] + "…", 130) for a in argv]


def make_builder(spec):
    """The payload builder broker.request calls once the id is known: writes the frozen
    record and the file copies, returns the broker payload (id + reference hash)."""
    def build(rid, created, expires):
        rec = {"v": 1, "id": rid, "kind": "run", "run_as": spec["run_as"], "uid": spec["uid"], "gid": spec["gid"],
               "argv": spec["argv"], "argv0_path": spec["argv0_path"], "argv0_sha256": spec["argv0_sha256"],
               "argv0_dev_ino": spec["argv0_dev_ino"],
               "files": [e for e, _ in spec["files"]], "targets": spec["targets"],
               "cwd": spec["cwd"], "cwd_dev_ino": spec["cwd_dev_ino"],
               "env": {"names": sorted(run_env(spec["pw"]))},
               "stdin": {"bytes": len(spec["stdin"]), "sha256": hashlib.sha256(spec["stdin"]).hexdigest(),
                         "copy": os.path.join(FILES, rid, "stdin") if spec["stdin"] else None},
               "session": spec["session"], "ticket": spec["ticket"], "blocked_by": spec["blocked_by"],
               "why": spec["why"], "created": created, "expires": expires}
        digest = rec_hash(rec)
        for d in (RECORDS, FILES, os.path.join(FILES, rid)):
            private_dir(d)
        for i, (_, body) in enumerate(spec["files"]):
            if body is not None:
                write_private(os.path.join(FILES, rid, f"f{i}"), body)
        if spec["stdin"]:
            write_private(os.path.join(FILES, rid, "stdin"), spec["stdin"])
        write_private(os.path.join(RECORDS, rid + ".json"), json.dumps(rec, sort_keys=True).encode())
        extra = {"run_as": spec["run_as"], "hash": digest, "blocked_by": spec["blocked_by"], "why": spec["why"],
                 "mode": spec["mode"], "argv": cut_argv(spec["argv"]), "argv0_sha256": spec["argv0_sha256"],
                 "frozen": {"files": rec["files"], "stdin": {"bytes": rec["stdin"]["bytes"], "sha256": rec["stdin"]["sha256"]},
                            "cwd": spec["cwd"]}}
        return {"kind": "run", "id": rid, "hash": digest}, extra
    return build


# --- the run kind: executing a frozen request ---
def run_env(pw):
    uid = pw.pw_uid
    return {"HOME": pw.pw_dir, "USER": pw.pw_name, "LOGNAME": pw.pw_name, "PATH": FIXED_PATH, "LANG": "C.UTF-8",
            "XDG_RUNTIME_DIR": f"/run/user/{uid}", "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus"}


def load_record(rid):
    ab.check_safe(RECORDS, OWNER, kind="dir", secret=True)
    path = os.path.join(RECORDS, rid + ".json")
    ab.check_safe(path, OWNER, secret=True)
    with open(path) as f:
        return json.load(f)


def read_copy(rid, name):
    with open(os.path.join(FILES, rid, name), "rb") as f:
        return f.read().decode("utf-8", "replace")


def capture(cmd, env, cwd, stdin_path, timeout, pass_fds=()):
    """Run cmd, keep OUT_CAP bytes of each stream (counting and hashing all of it)."""
    stdin = open(stdin_path, "rb") if stdin_path else subprocess.DEVNULL
    t0 = time.monotonic()
    try:
        proc = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                start_new_session=True, pass_fds=pass_fds)
    except OSError:
        return 127, {"stdout": (b"", 0, hashlib.sha256().hexdigest()), "stderr": (b"", 0, hashlib.sha256().hexdigest())}, 0
    finally:
        if stdin_path:
            stdin.close()
    keep = {"stdout": bytearray(), "stderr": bytearray()}
    total = {"stdout": 0, "stderr": 0}
    digest = {"stdout": hashlib.sha256(), "stderr": hashlib.sha256()}
    sel = selectors.DefaultSelector()
    sel.register(proc.stdout, selectors.EVENT_READ, "stdout")
    sel.register(proc.stderr, selectors.EVENT_READ, "stderr")
    timed_out = False
    while sel.get_map():
        left = timeout - (time.monotonic() - t0)
        if left <= 0:
            timed_out = True
            break
        for key, _ in sel.select(min(left, 1.0)):
            data = os.read(key.fd, 65536)
            if not data:
                sel.unregister(key.fileobj)
                continue
            name = key.data
            total[name] += len(data)
            digest[name].update(data)
            keep[name] += data[:max(0, OUT_CAP - len(keep[name]))]
    if timed_out:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    proc.stdout.close()
    proc.stderr.close()
    try:
        rc = proc.wait(timeout=max(0.1, timeout - (time.monotonic() - t0)))
    except subprocess.TimeoutExpired:  # closed its pipes but kept running
        timed_out = True
    if timed_out:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
        rc = 124
    streams = {k: (bytes(keep[k]), total[k], digest[k].hexdigest()) for k in keep}
    return rc, streams, int((time.monotonic() - t0) * 1000)


def execute_run(payload, config):
    """Re-check everything the operator approved, then run it. Returns the broker's result dict."""
    rid = payload["id"]
    held, frozen, sealed = {}, {}, []  # path -> the open file the check hashed, what it was frozen as, and the path-only fds the run starts from
    try:
        rec = load_record(rid)
        if rec.get("id") != rid or not hmac.compare_digest(rec_hash(rec), payload["hash"]):
            return {"result": "hash-mismatch"}
        try:  # a program, file argument or cwd that is gone or no longer a regular file has changed
            for path, sha256, ident in [(rec["argv0_path"], rec["argv0_sha256"], rec["argv0_dev_ino"])] + \
                    [(f["path"], f["sha256"], f["dev_ino"]) for f in rec["files"]]:
                if path in held:  # one open file answers both records, which must then agree
                    if frozen[path] != (sha256, ident):
                        return {"result": "changed"}
                    continue
                f = verify_open(path, sha256, ident)
                if f is None:
                    return {"result": "changed"}
                held[path], frozen[path] = f, (sha256, ident)
            st = os.stat(rec["cwd"])
            if [st.st_dev, st.st_ino] != rec["cwd_dev_ino"]:
                return {"result": "changed"}
            if len(rec["targets"]) != len(rec["argv"]):
                return {"result": "changed"}
            for a, want in zip(rec["argv"], rec["targets"]):  # each element names what it named at request
                if target_key(bind_target(a, rec["cwd"])) != want:
                    return {"result": "changed"}
        except (OSError, BadFile):
            return {"result": "changed"}
        if not run_shipped():
            return {"result": "run-not-shipped"}
        if run_block(config).get("enabled") is not True:
            return {"result": "run-disabled"}
        texts = [read_copy(rid, f"f{i}") for i, f in enumerate(rec["files"]) if f["shown"]]
        if rec["stdin"]["copy"]:
            texts.append(read_copy(rid, "stdin"))
        run_pw = user_pw(rec["run_as"])
        op_pw = user_pw(config.get("operator_user"))  # never root's home: no operator, no run
        if run_pw is None or op_pw is None or run_pw.pw_uid != rec["uid"]:
            return {"result": "bad-user"}
        extra = config.get("never_remote_extra")
        rule = nr.check(rec["argv"], texts, rec["cwd"], op_pw.pw_dir, extra if isinstance(extra, list) else [])
        if rule:
            return {"result": "never-remote", "rule": rule}
        if rec["run_as"] not in ("root", config.get("operator_user")):
            return {"result": "bad-user"}
        if mode_of(config) != "all":
            hit = match_class(config, rec["argv"])
            if not hit:
                return {"result": "not-in-class"}
            if config["classes"][hit[0]].get("run_as", "root") != rec["run_as"]:
                return {"result": "bad-user"}
        # Start the verified descriptors, never the paths: a name swapped after the check is not what runs.
        # The program (and the script an interpreter runs) is named /proc/self/fd/N, which the process that
        # execs it resolves to the same open file; the cost is that the program sees that name as argv[0].
        # What is handed over is a path-only (O_PATH) descriptor of the verified file, never the read descriptor
        # opened here as root: access is checked when a file is opened, so a program that starts first as the
        # run-as user could read a root-only script through a readable one.
        argv, fds = list(rec["argv"]), [path_only(held[rec["argv0_path"]])]
        sealed.extend(fds)
        argv[0] = f"/proc/self/fd/{fds[0]}"
        i = script_operand(rec)
        if i is not None:
            fds.append(path_only(held[rec["targets"][i][len("file:"):]]))
            sealed.append(fds[-1])
            argv[i] = f"/proc/self/fd/{fds[-1]}"
        cmd = argv
        if SEAM or rec["uid"] != 0:
            sp = setpriv_path()
            if sp:
                drop = [] if SEAM else [f"--reuid={rec['uid']}", f"--regid={rec['gid']}", "--init-groups"]
                cmd = [sp] + drop + ["--no-new-privs", "--inh-caps=-all"] + cmd
            elif not SEAM:
                return {"result": "no-setpriv"}
        timeout = cfg_int(run_block(config), "timeout_s", 300, 1, 1800)
        rc, streams, ms = capture(cmd, run_env(run_pw), rec["cwd"], rec["stdin"]["copy"], timeout, fds)
    except (OSError, KeyError, TypeError, ValueError, ab.Refused):
        return {"result": "hash-mismatch"}
    finally:
        for f in held.values():
            f.close()
        for fd in sealed:
            os.close(fd)
    out, err = streams["stdout"], streams["stderr"]
    kept = True
    try:  # the command already ran: a result file that cannot be written must not hide that
        private_dir(RESULTS)
        write_private(os.path.join(RESULTS, rid + ".json"), json.dumps({
            "id": rid, "exit": rc, "duration_ms": ms,
            "stdout_b64": base64.b64encode(out[0]).decode(), "stdout_bytes": out[1], "stdout_sha256": out[2],
            "stderr_b64": base64.b64encode(err[0]).decode(), "stderr_bytes": err[1], "stderr_sha256": err[2]}).encode())
    except (OSError, ab.Refused):
        kept = False
    return {"result": "ran", "exit": rc, "stdout_bytes": out[1], "stderr_bytes": err[1], "stdout_sha256": out[2],
            "stderr_sha256": err[2], "duration_ms": ms, "result_kept": kept}


# --- the grant kind: one classifier skip for one exact command ---
def cmd_words(cmd):
    """The command's words as a POSIX shell splits them, with the operators ; & | < > ( ) as words of their own,
    so `sh s.sh; true` names s.sh (plain whitespace on unbalanced quotes). The hash binds the exact bytes; the
    words only find the files the command names, for the binding and the floor."""
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split, lex.commenters = True, ""
        return list(lex)
    except ValueError:
        return cmd.split()


R1_FLAGS = ("--chief", "--satellite", "--kind", "--owed", "--doc")
GATE_PLAIN = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./:=@%+,-")
ASSIGN_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
OPERATOR_WORD = re.compile(r"[;&|<>()]+")
OLD_RECORD = "no plain reading (filed before this helper); read the command"
KILL_GLOSS = {"TERM": "(asks it to end) ", "KILL": "(ends it at once, no cleanup) "}


def gate(cmd):
    """None when the line is one simple command with no expansion, operator, comment, redirection or glob; else the
    first stop, named. Inside single quotes every character is literal; inside double quotes `$`, a backtick and a
    backslash stop; an unquoted `=` that starts a word stops (zsh expands `=cmd`)."""
    quote, prev = None, "\n"
    for ch in cmd:
        if quote == "'":
            quote = None if ch == "'" else quote
        elif quote == '"':
            if ch in '$`\\':
                return f'uses "{ch}" outside quotes'
            quote = None if ch == '"' else quote
        elif ch in "'\"":
            quote = ch
        elif ch in " \t":
            pass
        elif ch not in GATE_PLAIN or (ch == "=" and prev in "\n \t"):
            return f'uses "{ch}" outside quotes'
        prev = ch
    if quote:
        return "ends inside an open quote"
    if ASSIGN_RE.match(cmd.lstrip(" \t")):
        return "starts with a variable assignment"
    return None


def read_reply(words, operator_id):
    """`bun .../chief-route.ts reply [flags] <chat> <text...>` as chief-route.ts reads it, or None."""
    if len(words) < 4 or os.path.basename(words[0]) != "bun" or os.path.basename(words[1]) != "chief-route.ts" or words[2] != "reply":
        return None
    rest, flags = words[3:], {}
    while len(rest) >= 2 and rest[0] in R1_FLAGS:
        flags[rest[0][2:]] = rest[1]
        rest = rest[2:]
    if len(rest) < 2:
        return None
    chat = rest[0]
    if chat == "operator" or (chat.isdecimal() and chat.isascii() and int(chat) > 0):
        who = "you" if chat == "operator" or int(chat) == operator_id else f"Telegram chat {chat}"
    else:
        return None
    suffix = "".join(t.format(flags[k]) for k, t in (("chief", " as chief {}"), ("satellite", ", spoken on {}"),
                                                     ("owed", ", marking owed {} delivered")) if k in flags)
    text, kind = " ".join(rest[1:]), flags.get("kind")
    if kind is None or kind == "chief-reply":
        return f'asks chief-route.ts to send {who}{suffix}: "{text}"'
    return f'asks chief-route.ts to route a {kind} message (its class picks Telegram, outbox or nobody){suffix}: "{text}"'


def kill_target(operand):
    n = int(operand)
    if n == 0:
        return "every process in the calling shell's group"
    if n == -1:
        return "every process this user can signal"
    if n < -1:
        return f"process group {-n}"
    try:
        with open(f"/proc/{n}/comm") as f:
            comm = f.read().strip()
        uid = os.stat(f"/proc/{n}").st_uid
    except OSError:
        return f"process {n} (no such process now)"
    try:
        user = pwd.getpwuid(uid).pw_name
    except KeyError:
        user = f"uid {uid}"
    return f"process {n} ({comm}, user {user})"


def read_kill(words):
    """`kill [-s NAME | -n N | -N | -NAME] [--] pid...` as the shell builtin reads it, or None."""
    if os.path.basename(words[0]) != "kill":
        return None
    args, sig = words[1:], "TERM"

    def named(name):
        full = name if name.startswith("SIG") else "SIG" + name
        return full[3:] if full in signal.Signals.__members__ else None

    def numbered(n):
        return "0" if n == 0 else next((m.name[3:] for m in signal.Signals if m.value == n), None)
    if len(args) >= 2 and args[0] in ("-s", "-n"):
        sig = named(args[1]) if args[0] == "-s" else (numbered(int(args[1])) if re.fullmatch(r"[0-9]+", args[1]) else None)
        args = args[2:]
    elif args and re.fullmatch(r"-[0-9]+", args[0]):
        sig, args = numbered(int(args[0][1:])), args[1:]
    elif args and re.fullmatch(r"-[A-Za-z0-9]+", args[0]):
        sig, args = named(args[0][1:]), args[1:]
    if sig is None:
        return None
    if args[:1] == ["--"]:
        args = args[1:]
    if not args or not all(re.fullmatch(r"-?[0-9]+", a) for a in args):
        return None
    shown = [kill_target(a) for a in args[:2]]
    targets = ", ".join(shown) + (f" and {len(args) - 2} more" if len(args) > 2 else "")
    if sig == "0":
        return f"checks that {targets} exist; sends nothing"
    return f"sends {sig} {KILL_GLOSS.get(sig, '')}to {targets}"


def fallback(words):
    return f"runs {os.path.basename(words[0])} with {len(words) - 1} arguments; no plain reading for it"


def describe(cmd, words, operator_id):
    """(reading, error): one plain line for what the command bytes do, never from session text or a model. error is
    the class name of a reader that raised (the reading is then the fallback), else ''."""
    stop = gate(cmd)
    if stop:
        return f"no plain reading ({stop}); read the command", ""
    if not words or any(OPERATOR_WORD.fullmatch(w) for w in words):
        return "no plain reading (the words do not split plainly); read the command", ""
    try:
        return read_reply(words, operator_id) or read_kill(words) or fallback(words), ""
    except Exception as e:
        return fallback(words), clean(type(e).__name__, 60)


def category(why):
    """The classifier's bracketed category (`[Code from External]`), the only part of its reason a ledger row keeps."""
    m = re.match(r"\[[^\]\n]{1,60}\]", why)
    return m.group(0) if m else ""


def make_grant_builder(spec):
    """The payload builder for a grant request: writes the frozen record and the file copies."""
    def build(rid, created, expires):
        rec = {"v": 1, "id": rid, "kind": "grant", "cmd": spec["cmd"], "cmd_sha256": spec["sha"], "words": spec["words"],
               "files": [e for e, _ in spec["files"]], "targets": spec["targets"], "cwd": spec["cwd"],
               "cwd_dev_ino": spec["cwd_dev_ino"], "session": spec["session"], "ticket": spec["ticket"],
               "blocked_by": spec["why"], "desc": spec["desc"], "does": spec["does"], "created": created, "expires": expires}
        digest = rec_hash(rec)
        for d in (RECORDS, FILES, os.path.join(FILES, rid)):
            private_dir(d)
        for i, (_, body) in enumerate(spec["files"]):
            if body is not None:
                write_private(os.path.join(FILES, rid, f"f{i}"), body)
        write_private(os.path.join(RECORDS, rid + ".json"), json.dumps(rec, sort_keys=True).encode())
        extra = {"hash": digest, "cmd_sha256": spec["sha"], "cmd_bytes": len(spec["raw"]), "blocked_by": category(spec["why"])}
        return {"kind": "grant", "id": rid, "hash": digest}, extra
    return build


def execute_grant(payload, config):
    """The code was accepted: write the root-only grant and its marker. Nothing runs here; the worker runs its
    own command, as itself, under every hook."""
    rid = payload["id"]
    try:
        rec = load_record(rid)
        if rec.get("id") != rid or rec.get("kind") != "grant" or not hmac.compare_digest(rec_hash(rec), payload["hash"]):
            return {"result": "hash-mismatch"}
        if not grant_enabled(config):
            return {"result": "grant-disabled"}
        t = int(now())
        grant = {k: rec[k] for k in ("id", "cmd", "cmd_sha256", "words", "files", "targets", "cwd", "cwd_dev_ino", "session", "ticket")}
        grant.update(granted=t, expires=t + grant_ttl(config))
        private_dir(GRANTS)
        write_private(os.path.join(GRANTS, rid + ".json"), json.dumps(grant, sort_keys=True).encode())
        os.makedirs(MARKS, mode=0o755, exist_ok=True)
        ab.check_safe(MARKS, OWNER, kind="dir")
        fd = os.open(os.path.join(MARKS, f"{rec['cmd_sha256']}.{rid}"), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        os.fchmod(fd, 0o644)
        os.close(fd)
    except (OSError, KeyError, TypeError, ValueError, ab.Refused):
        return {"result": "grant-failed"}
    return {"result": "granted", "expires": grant["expires"], "cmd_sha256": rec["cmd_sha256"]}


def drop_grant(rid, g):
    os.unlink(os.path.join(GRANTS, rid + ".json"))
    sha = g.get("cmd_sha256") if isinstance(g, dict) else None
    if isinstance(sha, str) and SHA_RE.fullmatch(sha):
        try:
            os.unlink(os.path.join(MARKS, f"{sha}.{rid}"))
        except FileNotFoundError:
            pass


def verify_grant(g, config):
    """Re-check a claimed grant as the run kind re-checks a run: the cwd, every bound file and every word's
    target are what the operator approved, and the floor still passes. "granted" or the refusal."""
    op_pw = user_pw(config.get("operator_user"))
    if op_pw is None:
        return "bad-user"
    try:
        st = os.stat(g["cwd"])
        if [st.st_dev, st.st_ino] != g["cwd_dev_ino"]:
            return "changed"
        files, targets = collect_files(g["words"], g["cwd"], op_pw.pw_uid)
        if [[e["path"], e["sha256"], e["dev_ino"]] for e, _ in files] != \
                [[f["path"], f["sha256"], f["dev_ino"]] for f in g["files"]] or targets != g["targets"]:
            return "changed"
    except (OSError, BadFile, KeyError, TypeError):
        return "changed"
    texts = [b.decode("utf-8", "replace") for _, b in files if b is not None] + [g["cmd"]]
    extra = config.get("never_remote_extra")
    rule = nr.check(g["words"], texts, g["cwd"], op_pw.pw_dir, extra if isinstance(extra, list) else [])
    return f"never-remote rule={rule}" if rule else "granted"


def execute(payload, config):
    if payload.get("kind") == "run":
        return execute_run(payload, config)
    if payload.get("kind") == "grant":
        return execute_grant(payload, config)
    if payload.get("kind") == "op":
        return execute_op(payload, config)
    try:
        return subprocess.run(payload["argv"], cwd="/", env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C"},
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=RUN_TIMEOUT_S).returncode
    except subprocess.TimeoutExpired:
        return 124
    except OSError:
        return 127


# --- the notice bot: root tells the operator what a request is ---
TOKEN_RE = re.compile(r"[0-9]{1,20}:[A-Za-z0-9_-]{20,100}")
API_RE = re.compile(r"https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?")
MSG_CAP = 3500
EL_CAP, EL_KEEP = 120, 100
ARGS_SHOWN = 10
SCRIPT_LINES, LINE_KEEP = 10, 100
HEAD_DESC, HEAD_REASON, HEAD_CMD = 75, 56, 85
HEAD_DOES = 100


def notice_token():
    """The notice bot's token from the root-only notice-bot.env; "" when the file is missing or holds
    none. A file a non-root user could read is unsafe-perms."""
    if not os.path.lexists(NOTICE_ENV):
        return ""
    ab.check_safe(NOTICE_ENV, OWNER, secret=True)
    with open(NOTICE_ENV) as f:
        for line in f:
            k, _, v = line.partition("=")
            if k.strip() == "TELEGRAM_BOT_TOKEN":
                v = v.strip().strip("\"'")
                return v if TOKEN_RE.fullmatch(v) else ""
    return ""


def curl_path():
    if SEAM and os.environ.get("AFK_SUDO_CURL"):
        return os.environ["AFK_SUDO_CURL"]
    for d in FIXED_PATH.split(":"):
        c = os.path.join(d, "curl")
        if os.access(c, os.X_OK):
            return c
    return None


def api_base(config):
    v = config.get("telegram_api")
    return v.rstrip("/") if isinstance(v, str) and API_RE.fullmatch(v) else "https://api.telegram.org"


def curl_q(s):
    """A curl config-file string: quoted, with \\ " and line breaks escaped."""
    s = str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
    return f'"{s}"'


NOTICE_FAIL = ""  # why the last tg_send failed: a call name and an error kind, never a token, URL or reply text
NOTICE_RECEIPT = None


def exc_reason(e):
    """The ledger reason for a notice that raised: the exception's class name only, never its message."""
    return "exception-" + re.sub(r"[^A-Za-z0-9_]", "", type(e).__name__)[:40]


def tg_send(config, token, method, fields, document=None):
    """One Bot API call as root. Everything goes to curl on stdin (-K -): the URL holding the token and
    every field, the nonce among them, since a root process's argv is world-readable. -q skips any
    .curlrc. True when the API answers ok; otherwise NOTICE_FAIL names the call and the error kind
    (no-curl, curl-os-error, curl-timeout, curl-exit-N, bad-response, api-Nxx from the reply's error_code,
    api-not-ok)."""
    global NOTICE_FAIL, NOTICE_RECEIPT
    NOTICE_FAIL, NOTICE_RECEIPT = "", None
    curl = curl_path()
    if not curl:
        NOTICE_FAIL = f"{method}:no-curl"
        return False
    lines = [f"url = {curl_q(api_base(config) + '/bot' + token + '/' + method)}"]
    if document:
        lines += [f"form-string = {curl_q(k + '=' + str(v))}" for k, v in fields]
        lines.append(f"form = {curl_q('document=@' + document[0] + ';filename=' + document[1])}")
    else:
        lines += [f"data-urlencode = {curl_q(k + '=' + str(v))}" for k, v in fields]
    try:
        p = subprocess.run([curl, "-q", "-sS", "-m", "10", "-K", "-"], input="\n".join(lines) + "\n", capture_output=True,
                           text=True, env={"PATH": FIXED_PATH, "LANG": "C.UTF-8"}, cwd="/", timeout=30)
        reply = json.loads(p.stdout or "{}")
        if reply.get("ok") is True:
            mid = reply.get("result", {}).get("message_id") if isinstance(reply.get("result"), dict) else None
            NOTICE_RECEIPT = mid if isinstance(mid, int) and not isinstance(mid, bool) else None
            return True
        code = reply.get("error_code")
        if p.returncode != 0 and not p.stdout:
            NOTICE_FAIL = f"{method}:curl-exit-{p.returncode}"
        elif isinstance(code, int) and 100 <= code <= 599:
            NOTICE_FAIL = f"{method}:api-{code // 100}xx"
        else:
            NOTICE_FAIL = f"{method}:api-not-ok"
        return False
    except subprocess.TimeoutExpired:
        NOTICE_FAIL = f"{method}:curl-timeout"
    except OSError:
        NOTICE_FAIL = f"{method}:curl-os-error"
    except (ValueError, AttributeError):
        NOTICE_FAIL = f"{method}:bad-response"
    return False


def esc(s, keep=None):
    """Text as the operator must read it, HTML-escaped: a control character as \\xNN, anything outside
    ASCII as \\u{XXXX} (a look-alike shows as what it is). Returns (text, cut chars, non-ASCII seen)."""
    s = str(s)
    cut = len(s) - keep if keep is not None and len(s) > keep else 0
    out, wide = [], False
    for ch in (s[:keep] if cut else s):
        o = ord(ch)
        if o < 0x20 or o == 0x7F:
            out.append(f"\\x{o:02X}")
        elif o > 0x7E:
            out.append(f"\\u{{{o:04X}}}")
            wide = True
        else:
            out.append(ch)
    return html.escape("".join(out), quote=False), cut, wide


def esc_fit(s, n):
    """The escaped text of at most n characters, ending `…` when it was cut; never cuts inside an \\u{...} sequence
    or an HTML entity (each character is escaped whole before it is counted)."""
    parts = [esc(ch)[0] for ch in str(s)]
    if sum(map(len, parts)) <= n:
        return "".join(parts)
    out, used = [], 0
    for p in parts:
        if used + len(p) > n - 1:
            break
        out.append(p)
        used += len(p)
    return "".join(out) + "…"


def elem(s, cap, keep):
    """One element, wrapped in ⟦⟧ so its ends are visible; (text, was it cut)."""
    t, cut, wide = esc(s, keep if len(str(s)) > cap else None)
    return f"⟦{t}⟧" + (f"…(+{cut} chars)" if cut else "") + (" non-ASCII" if wide else ""), bool(cut)


def argv0_script(rec, bodies):
    """Whether argv[0] is a script ("#!") whose text the record shows."""
    return any(p == rec.get("argv0_path") and b.startswith("#!") for p, b in bodies)


def script_texts(rec, bodies, stdin_text):
    """(label, text) for what a shell or interpreter would run: the -c/-e program, every shown file
    body (argv[0]'s only when it is a script, never a binary), and the stdin."""
    argv, out = rec["argv"], []
    if INTERPRETERS.fullmatch(os.path.basename(argv[0])):
        for i, a in enumerate(argv[1:-1], 1):
            if a.startswith("-") and not a.startswith("--") and re.search(r"[ce]", a):
                out.append((f"{a} program", argv[i + 1]))
                break
    out += [(f"file {path}", body) for path, body in bodies if path != rec.get("argv0_path") or body.startswith("#!")]
    if stdin_text:
        out.append(("stdin", stdin_text))
    return out


def user_writable(path):
    """Whether a user other than root can change the file in place (owner or group/other write bit).
    Informational: the record binds the inode, and an in-place edit is the residual the notice flags."""
    try:
        st = os.stat(path)
    except OSError:
        return False
    return st.st_uid != 0 or bool(st.st_mode & 0o022)


def file_marks(rec, i, argv0_shown):
    """` ⚠️ NOT SHOWN, user-writable` for argv element i when it is argv[0] or a bound file argument.
    A root-owned argv[0] that is not shown (a system binary) gets no mark. A classifier request's
    unshown file argument also carries its sha256 prefix."""
    sha = ""
    if i == 0:
        path = rec.get("argv0_path")
        shown = argv0_shown or not (path and user_writable(path))
    else:
        targets = rec.get("targets") or []
        t = targets[i] if i < len(targets) else ""
        if not t.startswith("file:"):
            return ""
        path = t[len("file:"):]
        f = next((f for f in rec.get("files", []) if f["path"] == path), None)
        shown = f["shown"] if f else True
        if f and not shown and rec.get("blocked_by") == "classifier":
            sha = f" sha256 {f['sha256'][:8]}"
    marks = ([] if shown else ["NOT SHOWN"]) + (["user-writable"] if path and user_writable(path) else [])
    return sha + (f" ⚠️ <b>{', '.join(marks)}</b>" if marks else "")


def facts(rec, nonce, mode, cls, digest, bodies, stdin_text):
    """The facts message (HTML, at most MSG_CAP) and whether anything was cut (the full request is
    then attached)."""
    rid, root = rec["id"], rec["run_as"] == "root"
    left = max(1, round((rec["expires"] - now()) / 60))
    noun = "sudo" if rec["kind"] == "sudo" else ("ROOT run" if root else "run")
    cwd, cut = elem(rec["cwd"], EL_CAP, EL_KEEP)
    head = [f"{'🔐⚠️' if root else '🔐'} AFK {noun} {rid} · expires {time.strftime('%H:%MZ', time.gmtime(rec['expires']))} "
            f"({left} min) · nonce <b>{nonce}</b>",
            "Mode: ALL (any command, TOTP)" if mode == "all" else f"Mode: allowlist · class {esc(cls)[0]}",
            "Run as: <b>⚠️ ROOT</b>" if root else f"Run as: {esc(rec['run_as'])[0]}",
            f"Session: {esc(rec['session'])[0]} · {esc(rec['ticket'])[0]}",
            f"cwd: {cwd}"]
    body, script0 = [f"argv ({len(rec['argv'])}):"], argv0_script(rec, bodies)
    for i, a in enumerate(rec["argv"][:ARGS_SHOWN]):
        t, c = elem(a, EL_CAP, EL_KEEP)
        cut |= c
        body.append(f"[{i}] {t}" + (f" sha256 {rec['argv0_sha256'][:8]}" if i == 0 and rec.get("argv0_sha256") else "")
                    + file_marks(rec, i, script0))
    if len(rec["argv"]) > ARGS_SHOWN:
        body.append(f"…(+{len(rec['argv']) - ARGS_SHOWN} args)")
        cut = True
    nstdin = rec.get("stdin", {}).get("bytes", 0)
    body.append(f"stdin: {nstdin} bytes" if nstdin else "stdin: none")
    targets = rec.get("targets") or []
    if script0 or INTERPRETERS.fullmatch(os.path.basename(rec["argv"][0])) or any(t.startswith("file:") for t in targets[1:]):
        body.append("⚠️ SHELL: the effect is the script below, read it")
    room = SCRIPT_LINES
    for label, text in script_texts(rec, bodies, stdin_text):
        lines = text.splitlines() or [""]
        body.append(f"{esc(label, EL_KEEP)[0]}:")
        for line in lines[:room]:
            t, c = elem(line, LINE_KEEP, LINE_KEEP)
            cut |= c
            body.append(t)
        if len(lines) > room:
            body.append(f"…(+{len(lines) - room} lines)")
            cut = True
        room = max(0, room - len(lines))
    if rec.get("blocked_by"):
        body.append(f"Blocked by (claim): {esc(rec['blocked_by'])[0]}")
    if rec.get("why"):
        body.append(f"Why (claim): <i>{esc(rec['why'], 300)[0]}</i>")
    tail = [f"hash {digest[:8]} {digest[8:16]}…"] if digest else []
    text = "\n".join(head + body + tail)
    if len(text) > MSG_CAP - 40:
        text, cut = "\n".join(head + ["argv and script: see the attached request"] + tail), True
    if cut:
        text = "TRUNCATED, full request attached\n" + text
    return text, cut


def word_cut(s, n):
    """(s, False) when it fits n characters, else (its leading whole words, True); the caller appends the …."""
    if len(s) <= n:
        return s, False
    c = s[:n]
    if " " in c:
        c = c[:c.rindex(" ")]
    return c.rstrip(), True


def plain_reason(why):
    """The classifier's reason in plain words, one short line: `[Code from External] runs a fetched package` reads
    `Code from External — runs a fetched package`; ("" when there is none)."""
    m = re.match(r"\s*\[([^\]\n]{1,60})\]\s*(.*)", why or "", re.S)
    cat, rest = (m.group(1), " ".join(m.group(2).split())) if m else ("", " ".join((why or "").split()))
    room = HEAD_REASON - len(cat) - 3 if cat else HEAD_REASON
    out = esc(cat)[0] if cat else ""
    if rest and room >= 10:
        t, c = word_cut(rest, room)
        return out + (" — " if cat else "") + esc(t)[0] + ("…" if c else "")
    return out + ("…" if rest else "")


def grant_facts(rec, nonce, ttl, digest):
    """The grant notice (HTML, at most MSG_CAP) and whether anything was cut (the full request is then attached).
    Built from root's frozen record only, never from the classifier-denial log. The head is six lines, seven when the
    command has more than one: the exact reply, what the command does (root's reading of its bytes), what the agent says the command does (its claim), the refusal reason
    in plain words, the first line of the raw command (unverified: the agent's text), `…(+n lines)` for the rest of
    it, and the chief's view. A file the command runs shows its path and
    sha256 only, never its text."""
    rid, cmd = rec["id"], rec["cmd"]
    left = max(1, round((rec["expires"] - now()) / 60))
    cwd, cut = elem(rec["cwd"], EL_CAP, EL_KEEP)
    lines = cmd.splitlines() or [""]
    desc, dcut = word_cut(rec.get("desc") or "", HEAD_DESC)
    first, fcut = word_cut(lines[0], HEAD_CMD)
    reason = plain_reason(rec.get("blocked_by"))
    head = [f"approve {rid} <b>{nonce}</b> &lt;code&gt; → run once · deny {rid} {nonce} → refuse",
            "Does: " + esc_fit(rec.get("does") or OLD_RECORD, HEAD_DOES),
            "The agent says: " + (esc(desc)[0] + ("…" if dcut else "") if desc else "(not stated by the session)"),
            "The classifier says: " + (reason or "(no reason given)"),
            f"Command (unverified): $ {esc(first)[0]}" + ("…" if fcut else "")]
    if len(lines) > 1:
        head.append(f"…(+{len(lines) - 1} lines)")
    head.append("Chief: no view")
    facts_lines = [f"Session: {esc(rec['session'])[0]} · {esc(rec['ticket'])[0]} · expires "
                   f"{time.strftime('%H:%MZ', time.gmtime(rec['expires']))} ({left} min)",
                   f"cwd: {cwd}",
                   f"Approving lets this exact command skip the permission classifier once, in this session and cwd, within "
                   f"{max(1, ttl // 60)} min of the code. Guards still run."]
    body = [f"command ({len(cmd.encode())} bytes, sha256 {rec['cmd_sha256'][:8]}):"]
    for line in lines[:SCRIPT_LINES]:
        t, c = word_cut(line, 300)
        cut |= c
        body.append(f"⟦{esc(t)[0]}⟧" + ("…" if c else ""))
    if len(lines) > SCRIPT_LINES:
        body.append(f"…(+{len(lines) - SCRIPT_LINES} lines)")
        cut = True
    for f in rec["files"]:
        marks = ([] if f["shown"] else ["NOT SHOWN"]) + (["user-writable"] if user_writable(f["path"]) else [])
        t, c = elem(f["path"], EL_CAP, EL_KEEP)
        cut |= c
        body.append(f"file {t} sha256 {f['sha256'][:8]}" + (f" ⚠️ <b>{', '.join(marks)}</b>" if marks else ""))
    tail = [f"hash {digest[:8]} {digest[8:16]}…"]
    mark = ["TRUNCATED, full request attached"]
    text = "\n".join(head + (mark if cut else []) + facts_lines + body + tail)
    if len(text) > MSG_CAP - 40:
        cut = True
        text = "\n".join(head + mark + facts_lines + ["command and files: see the attached request"] + tail)
    return text, cut


def send_notice(broker, config, token, rec, nonce, mode, cls, digest=None, bodies=(), stdin_text="", built=None):
    """Send the facts message (and the full request when it was cut) through the notice bot. A notice
    that cannot be sent withdraws the request: the operator must never approve what they were not shown.
    The full request goes first, so the nonce (in the facts message) is never out while it may still fail.
    `built` is a (text, cut) another kind made instead of facts()."""
    rid = rec["id"]
    text, cut = built or facts(rec, nonce, mode, cls, digest, bodies, stdin_text)
    op = notice_chat(config)
    ok = True
    if cut:
        doc = os.path.join(FILES, rid, "request.json")
        for d in (FILES, os.path.dirname(doc)):
            private_dir(d)
        full = {"record": rec, "files": {p: b for p, b in bodies}, "stdin": stdin_text}
        write_private(doc, json.dumps(full, indent=1, sort_keys=True).encode())
        ok = tg_send(config, token, "sendDocument", [("chat_id", op)], (doc, f"{rid}.json"))
    ok = ok and tg_send(config, token, "sendMessage", [("chat_id", op), ("parse_mode", "HTML"), ("text", text)])
    if not ok:
        broker.withdraw(rid, "notice-failed", reason=NOTICE_FAIL or "unknown")
        return ok
    ab.append_row(LEDGER, {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now())), "event": "notice", "result": "sent",
                           "id": rid, "kind": rec.get("kind"), "message_id": NOTICE_RECEIPT}, OWNER)
    return ok


def run_bodies(rec):
    """(path, text) of every file the record shows, and the stdin text."""
    bodies = [(f["path"], read_copy(rec["id"], f"f{i}")) for i, f in enumerate(rec["files"]) if f["shown"]]
    return bodies, (read_copy(rec["id"], "stdin") if rec["stdin"]["copy"] else "")


# The same shapes as scripts/lib/redact.sh redact(), line by line as sed reads them;
# test-afk-sudo.sh holds the two to the same output.
_KEY = r"([Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|" \
       r"[Pp][Aa][Ss][Ss][Ww][Dd]|[Pp][Aa][Ss][Ss]|[Pp][Ww][Dd])"
_SP = r"[ \t\r\f\v]"
_SEP = r"([\\\"']?" + _SP + r"*[:=]" + _SP + r"*"
REDACT = [(re.compile(a), b) for a, b in (
    (r"gh[pousr]_[A-Za-z0-9]{20,}", "[REDACTED]"),
    (r"github_pat_[A-Za-z0-9_]{20,}", "[REDACTED]"),
    (r"sk-ant-[A-Za-z0-9_-]{20,}", "[REDACTED]"),
    (r"AKIA[0-9A-Z]{16}", "[REDACTED]"),
    (r"xox[baprs]-[A-Za-z0-9-]{10,}", "[REDACTED]"),
    (r"[0-9]{8,10}:[A-Za-z0-9_-]{35}", "[REDACTED]"),
    (r"([Bb]earer) [A-Za-z0-9._-]{20,}", r"\1 [REDACTED]"),
    (_KEY + _SEP + r")\"[^\\\"]*\"", r'\1\2"[REDACTED]"'),
    (_KEY + _SEP + r")'[^']*'", r"\1\2'[REDACTED]'"),
    (_KEY + _SEP + r"[\\\"']?)[^ \t\r\f\v\\\"']+", r"\1\2[REDACTED]"),
    (r"(--[a-z-]*(password|passwd|token|secret|api-?key)[a-z-]*)" + _SP + r"+[^ \t\r\f\v-][^ \t\r\f\v]*", r"\1 [REDACTED]"),
    (r"(^|" + _SP + r")-p[^ \t\r\f\v-][^ \t\r\f\v]*", r"\1-p[REDACTED]"))]
PEM_BEGIN = re.compile(r"-----BEGIN[A-Z ]*PRIVATE KEY-----")
PEM_END = re.compile(r"-----END[A-Z ]*PRIVATE KEY-----")


def redact(s):
    out, inkey = [], False
    for line in s.split("\n"):
        for rx, rep in REDACT:
            line = rx.sub(rep, line)
        if not inkey and PEM_BEGIN.search(line):
            if PEM_END.search(line):
                out.append(re.sub(r"-----BEGIN[A-Z ]*PRIVATE KEY-----.*-----END[A-Z ]*PRIVATE KEY-----", "[REDACTED-PEM]", line, count=1))
                continue
            out.append(re.sub(r"-----BEGIN[A-Z ]*PRIVATE KEY-----.*", "[REDACTED-PEM]", line, count=1))
            inkey = True
            continue
        if inkey:
            inkey = not PEM_END.search(line)
            continue
        out.append(line)
    return "\n".join(out)


def send_result(config, rid, res, secs):
    """Root's result message: the exit status and duration, on a failure the last 3 stderr lines
    (redacted), never stdout; a refusal after the code says so. Best effort: the run already happened."""
    token = notice_token()
    if not token:
        return
    if res["result"] == "granted":
        text = (f"✅ grant {rid} live until {time.strftime('%H:%MZ', time.gmtime(res['expires']))}: the worker's next "
                "byte-identical call in that session and cwd skips the classifier once")
    elif res["result"] != "ran":
        text = f"⛔ {rid} not run: {esc(res['result'])[0]}"
    elif res.get("op"):  # the op's own status line (its detail never holds stdout beyond the one line), not stderr
        text = (f"{'✅' if res['exit'] == 0 else '⚠️'} op {esc(res['op'])[0]} v{int(res['version'])} {rid}: "
                f"{esc(res['op_result'])[0]} (exit {res['exit']}) {elem(res['detail'], LINE_KEEP, LINE_KEEP)[0]}")
    else:
        rc = res["exit"]
        secs = res["duration_ms"] / 1000 if "duration_ms" in res else secs
        text = f"{'✅' if rc == 0 else '⚠️'} ran {rid} exit {rc} ({secs:.1f} s)"
        if rc != 0:
            try:
                with open(os.path.join(RESULTS, rid + ".json")) as f:
                    err = base64.b64decode(json.load(f)["stderr_b64"]).decode("utf-8", "replace")
            except (OSError, ValueError, KeyError):
                err = ""
            text += "".join("\n" + elem(line, LINE_KEEP, LINE_KEEP)[0]
                            for line in [x for x in redact(err).split("\n") if x.strip()][-3:])
    tg_send(config, token, "sendMessage", [("chat_id", notice_chat(config)), ("parse_mode", "HTML"), ("text", text)])


def notice_chat(config):
    v = ab.valid_notice_chat(config.get("notice_chat_id"))
    return v if v is not None else int(config["operator_id"])


def notice_chat_members(config):
    """`notice-chat-members`: how many members the sudo chat has, read by the notice bot as root, so the doctor
    can tell that nobody but the operator and the sudo bot can read a nonce there. Prints the count only."""
    chat = notice_chat(config)
    if chat > 0:
        print("result=unset")
        return 0
    token = notice_token()
    if not token:
        print("result=no-notice-bot")
        return 5
    curl = curl_path()
    if not curl:
        print("result=count-failed reason=no-curl")
        return 5
    cfg = f"url = {curl_q(api_base(config) + '/bot' + token + '/getChatMemberCount')}\ndata-urlencode = {curl_q('chat_id=' + str(chat))}\n"
    try:
        p = subprocess.run([curl, "-q", "-sS", "-m", "10", "-K", "-"], input=cfg, capture_output=True, text=True,
                           env={"PATH": FIXED_PATH, "LANG": "C.UTF-8"}, cwd="/", timeout=30)
        reply = json.loads(p.stdout or "{}")
    except (OSError, ValueError, subprocess.SubprocessError):
        print("result=count-failed reason=bad-response")
        return 5
    n = reply.get("result") if isinstance(reply, dict) and reply.get("ok") is True else None
    if not isinstance(n, int) or isinstance(n, bool):
        print("result=count-failed reason=api-not-ok")
        return 5
    print(f"result=members chat={chat} count={n}")
    return 0


def blocked_by(v):
    if not BLOCKED_BY.fullmatch(v):
        raise argparse.ArgumentTypeError("classifier, hook:<guard>, prompt or operator-step")
    return v


def meta_ts():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now()))


def refuse_row(meta, result, **extra):
    ab.append_row(LEDGER, dict(meta, ts=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now())), event="request",
                               result=result, **extra), OWNER)


def run_request(broker, config, args):
    """File one run request; prints the result lines and returns the exit code."""
    cmd = args.cmd[1:] if args.cmd[:1] == ["--"] else args.cmd
    if not cmd:
        print("result=usage")
        return 2
    if not run_shipped():
        print("result=run-not-shipped")
        return 5
    if run_block(config).get("enabled") is not True:
        print("result=run-disabled")
        return 5
    if getattr(os.path, "ALLOW_MISSING", None) is None:  # older than the CVE-2025-4517 posixpath fixes; untested there
        print("result=no-allow-missing")
        return 5
    op_pw = user_pw(config.get("operator_user"))
    if op_pw is None:  # a partial config must not point the floor at root's home
        print("result=bad-user")
        return 5
    mode = mode_of(config)
    meta = {"session": clean(args.session), "ticket": clean(args.ticket), "kind": "run", "mode": mode,
            "blocked_by": args.blocked_by, "why": clean(args.why), "argv": cut_argv(cmd)}
    if mode == "all":
        want = args.run_as or config.get("operator_user")
        run_pw = user_pw(want) if want in ("root", config.get("operator_user")) else None
        argv, cls = cmd, None
    else:
        hit = match_class(config, cmd)
        if not hit:
            refuse_row(dict(meta, cwd=clean(args.cwd, 500)), "not-in-class")
            print("result=not-in-class")
            return 5
        argv, cls = hit[1], hit[0]
        want = config["classes"][cls].get("run_as", "root")
        run_pw = user_pw(want) if want in ("root", config.get("operator_user")) else None
    if run_pw is None:
        print("result=bad-user")
        return 5
    cwd = "/" if run_pw.pw_uid == 0 else args.cwd
    meta["cwd"] = clean(cwd, 500)
    if not cwd.startswith("/") or not os.path.isdir(cwd):
        print("result=bad-cwd")
        return 5
    stdin = sys.stdin.buffer.read(READ_CAP + 1)
    if len(stdin) > READ_CAP:
        print("result=stdin-too-large")
        return 5
    argv0_path = find_cmd(argv[0], cwd)
    if argv0_path is None:
        print("result=no-such-command")
        return 5
    try:
        (files, targets), unbound = collect_files(argv, cwd, op_pw.pw_uid), False
    except BadFile:
        files, targets, unbound = [], [], True  # the floor still reads the argv, so a wipe of /dev/x stays never-remote
    texts = [b.decode("utf-8", "replace") for _, b in files if b is not None] + [stdin.decode("utf-8", "replace")]
    extra = config.get("never_remote_extra")
    rule = nr.check(argv, texts, cwd, op_pw.pw_dir, extra if isinstance(extra, list) else [])
    if rule:
        refuse_row(meta, "never-remote", rule=rule)
        print(f"result=never-remote rule={rule}")
        return 5
    if unbound:
        print("result=bad-file")
        return 5
    classifier_key = None
    if args.blocked_by == "classifier":
        # The floor above read every body. The notice shows a data file's path and sha256 only: a
        # refused command may name a file it should not read, and the operator has not approved yet.
        # A script argv[0] and an interpreter's script operand keep their text (it is the program).
        si = script_operand({"argv": argv, "targets": targets})
        keep = {targets[si][len("file:"):]} if si is not None else set()
        files = [(e, b if e["path"] in keep or (e["path"] == argv0_path and b is not None and b.startswith(b"#!")) else None)
                 for e, b in files]
        files = [(dict(e, shown=b is not None), b) for e, b in files]
        classifier_key = hashlib.sha256(json.dumps([meta["session"], cwd, argv]).encode()).hexdigest()
    if not SEAM and run_pw.pw_uid != 0 and not setpriv_path():
        print("result=no-setpriv")
        return 5
    token = notice_token()
    if not token:
        print("result=no-notice-bot")
        return 5
    st = os.stat(cwd)
    with open_regular(argv0_path) as f0:
        argv0_sha256, argv0_dev_ino = hash_open(f0), dev_ino(f0)
    spec = {"argv": argv, "argv0_path": argv0_path, "argv0_sha256": argv0_sha256, "argv0_dev_ino": argv0_dev_ino,
            "files": files, "targets": targets, "stdin": stdin, "cwd": cwd, "cwd_dev_ino": [st.st_dev, st.st_ino], "run_as": run_pw.pw_name,
            "uid": run_pw.pw_uid, "gid": run_pw.pw_gid, "pw": run_pw, "session": meta["session"],
            "ticket": meta["ticket"], "blocked_by": args.blocked_by, "why": meta["why"], "mode": mode}
    window = cfg_int(run_block(config), "ttl_s", 900, 30, 3600)
    shown = clean(" ".join(argv), 300)
    broker.retain = prune
    rid, expires, nonce = broker.request("run", shown, make_builder(spec), {k: meta[k] for k in ("session", "ticket", "cwd")}, window,
                                         classifier_key=classifier_key)
    try:
        rec = load_record(rid)
        ok = send_notice(broker, config, token, rec, nonce, mode, cls, rec_hash(rec), *run_bodies(rec))
    except BaseException as e:
        broker.withdraw(rid, "notice-failed", reason=exc_reason(e))
        raise
    if not ok:
        print(f"result=notice-failed id={rid}")
        return 5
    # The facts and the nonce went to the operator from root; the requester learns the id only.
    print(f"result=pending id={rid} expires={expires} operator={int(config['operator_id'])}")
    return 0


def grant_request(broker, config, args):
    """File one grant request for the command bytes on stdin; prints the result lines and returns the exit code."""
    if not grant_enabled(config):
        print("result=grant-disabled")
        return 5
    if getattr(os.path, "ALLOW_MISSING", None) is None:
        print("result=no-allow-missing")
        return 5
    op_pw = user_pw(config.get("operator_user"))
    if op_pw is None:
        print("result=bad-user")
        return 5
    raw = sys.stdin.buffer.read(READ_CAP + 1)
    if len(raw) > READ_CAP:
        print("result=command-too-large")
        return 5
    try:
        cmd = raw.decode("utf-8")
    except UnicodeDecodeError:
        print("result=bad-command")
        return 5
    words = cmd_words(cmd)
    if not words:
        print("result=usage")
        return 2
    cwd, sha = args.cwd, hashlib.sha256(raw).hexdigest()
    meta = {"session": clean(args.session), "ticket": clean(args.ticket), "kind": "grant", "cwd": clean(cwd, 500), "cmd_sha256": sha}
    if not cwd.startswith("/") or not os.path.isdir(cwd):
        print("result=bad-cwd")
        return 5
    try:
        (files, targets), unbound = collect_files(words, cwd, op_pw.pw_uid), False
    except BadFile:
        files, targets, unbound = [], [], True  # the floor still reads the words
    texts = [b.decode("utf-8", "replace") for _, b in files if b is not None] + [cmd]
    extra = config.get("never_remote_extra")
    rule = nr.check(words, texts, cwd, op_pw.pw_dir, extra if isinstance(extra, list) else [])
    if rule:
        refuse_row(meta, "never-remote", rule=rule)
        print(f"result=never-remote rule={rule}")
        return 5
    if unbound:
        print("result=bad-file")
        return 5
    token = notice_token()
    if not token:
        print("result=no-notice-bot")
        return 5
    does, derr = describe(cmd, words, int(config["operator_id"]))
    if derr:
        ab.append_row(LEDGER, {"ts": meta_ts(), "event": "describe-error", "session": meta["session"], "cmd_sha256": sha,
                               "error": derr}, OWNER)
    st = os.stat(cwd)
    spec = {"cmd": cmd, "raw": raw, "sha": sha, "words": words, "files": files, "targets": targets, "cwd": cwd,
            "cwd_dev_ino": [st.st_dev, st.st_ino], "session": meta["session"], "ticket": meta["ticket"], "why": clean(args.why, 300),
            "does": does, "desc": clean(redact((args.desc.strip().splitlines() or [""])[0]), 200)}
    ttl = grant_ttl(config)
    broker.retain = prune
    rid, expires, nonce = broker.request("grant", f"grant {sha[:12]}", make_grant_builder(spec),
                                         {k: meta[k] for k in ("session", "ticket", "cwd")}, ttl)
    try:
        rec = load_record(rid)
        bodies = [(f["path"], read_copy(rid, f"f{i}")) for i, f in enumerate(rec["files"]) if f["shown"]]
        ok = send_notice(broker, config, token, rec, nonce, None, None, bodies=bodies,
                         built=grant_facts(rec, nonce, ttl, rec_hash(rec)))
    except BaseException as e:
        broker.withdraw(rid, "notice-failed", reason=exc_reason(e))
        raise
    if not ok:
        print(f"result=notice-failed id={rid}")
        return 5
    print(f"result=pending id={rid} expires={expires} operator={int(config['operator_id'])}")
    return 0


def grant_spend(config, args):
    """Spend the one live grant for these command bytes, session and cwd. Prints `result=granted id=…` only when
    the grant is root's, unexpired, and the cwd, every bound file and the floor still agree. A matching grant is
    spent before it is checked, so a refused one is gone too."""
    if not SHA_RE.fullmatch(args.sha256):
        print("result=bad-hash")
        return 5
    if not grant_enabled(config):
        print("result=grant-disabled")
        return 5
    hit, rid = None, None
    if os.path.lexists(GRANTS):
        ab.check_safe(GRANTS, OWNER, kind="dir", secret=True)
        fd = os.open(os.path.join(GRANTS, ".lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            t = now()
            for name in sorted(os.listdir(GRANTS)):
                gid = name[:-len(".json")]
                if not name.endswith(".json") or not ID_RE.fullmatch(gid):
                    continue
                path = os.path.join(GRANTS, name)
                ab.check_safe(path, OWNER, secret=True)
                with open(path) as f:
                    g = json.load(f)
                if not isinstance(g, dict) or g.get("id") != gid or not isinstance(g.get("expires"), int) or g["expires"] <= t:
                    drop_grant(gid, g)
                    continue
                if g.get("cmd_sha256") == args.sha256 and g.get("session") == args.session and g.get("cwd") == args.cwd:
                    drop_grant(gid, g)  # one use: spent before the checks below
                    hit, rid = g, gid
                    break
        finally:
            os.close(fd)
    res = verify_grant(hit, config) if hit else "no-grant"
    ab.append_row(LEDGER, {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now())), "event": "grant-spend",
                           "result": res.split(" ")[0], "id": rid, "session": clean(args.session), "cwd": clean(args.cwd, 500),
                           "cmd_sha256": args.sha256}, OWNER)
    print(f"result={res}" + (f" id={rid}" if rid else ""))
    return 0 if res == "granted" else 5


# --- the op kind: a named, versioned, reviewed script approved by name and parameters ---
OP_NAME = re.compile(r"[a-z][a-z0-9-]{0,30}")
OP_KEY = re.compile(r"[a-z_]{1,20}")
OP_STATUS = re.compile(r"op=([a-z][a-z0-9-]*) id=(\S+) result=(changed|unchanged|would-change|bad-param|failed)(?: name=([a-z_]+))? detail=(.*)")
OP_PARAM_CAP = 400
OP_RUN_AS = ("root", "operator-user")
OP_CHECK_S = 30


class OpUnknown(Exception):
    """The op is not in the installed manifest, or is one this helper does not run."""


class OpChanged(Exception):
    """An installed op file no longer hashes to the manifest (or the manifest and schema disagree)."""


def ops_enabled(config):
    return isinstance(config.get("ops"), dict) and config["ops"].get("enabled") is True


def op_env():
    env = {"PATH": FIXED_PATH, "LANG": "C.UTF-8", "HOME": "/"}
    if SEAM:  # the test seam of the op scripts (HIMMEL_OPS_ROOT, HIMMEL_OPS_BIN), honoured by them only when euid != 0
        env.update({k: v for k, v in os.environ.items() if k.startswith("HIMMEL_OPS_") or k == "TMPDIR"})
    return env


def hash_path(path):
    with open_regular(path) as f:
        return hash_open(f)


def load_op(name):
    """(manifest entry, schema, script path) of an installed op whose files still hash to the manifest.
    OpUnknown when the manifest does not list it, OpChanged when a file differs from the manifest. The files and
    their directory are root-owned and not group- or world-writable (ab.Refused unsafe-perms otherwise), so no
    session can swap one between this check and the start of the script."""
    ab.check_safe(OPS, OWNER, kind="dir")
    manifest = os.path.join(OPS, "manifest.json")
    ab.check_safe(manifest, OWNER)
    with open(manifest) as f:
        entry = (json.load(f).get("ops") or {}).get(name)
    if not isinstance(entry, dict):
        raise OpUnknown(name)
    script, schema_path = os.path.join(OPS, name + ".sh"), os.path.join(OPS, name + ".json")
    try:
        for p in (script, schema_path):
            ab.check_safe(p, OWNER)
        if not os.access(script, os.X_OK) or hash_path(script) != entry.get("sha256") or hash_path(schema_path) != entry.get("schema_sha256"):
            raise OpChanged(name)
        with open(schema_path) as f:
            schema = json.load(f)
    except (OSError, ValueError, ab.Refused) as e:
        raise OpChanged(name) from e
    if schema.get("name") != name or schema.get("version") != entry.get("version") or not isinstance(schema.get("params"), dict):
        raise OpChanged(name)
    if schema.get("run_as") not in OP_RUN_AS:
        raise OpUnknown(name)
    return entry, schema, script


def bad_param(schema, params):
    """The name of the first parameter outside the schema (unknown, missing when required, present when its `when`
    does not hold, outside its enum or regex, over-long or unprintable), else None."""
    spec = schema["params"]
    for k, v in params.items():
        if k not in spec or len(v) > OP_PARAM_CAP or not v.isprintable():
            return k
    for k, rule in spec.items():
        when = rule.get("when") if isinstance(rule, dict) else None
        wk, _, wv = (when or "").partition("=")
        active = not when or params.get(wk) == wv
        v = params.get(k)
        if v is None:
            if active:
                return k
            continue
        if not active:
            return k
        if "enum" in rule and v not in rule["enum"]:
            return k
        if "re" in rule and not re.fullmatch(rule["re"], v):
            return k
        if "enum" not in rule and "re" not in rule:
            return k
    return None


def op_argv(script, rid, op_user, schema, params, session=None):
    """The op's argv. An op whose schema says `"wants_session": true` also gets `--session <the requesting session>`,
    after its parameters (so the never-remote floor, which drops the first five elements, never reads it)."""
    argv = [script, "--id", rid, "--operator-user", op_user]
    for k in schema["params"]:
        if k in params:
            argv += [f"--{k}", params[k]]
    if schema.get("wants_session") is True and session:
        argv += ["--session", session]
    return argv


def own_session(schema, params, session):
    """True when the op's schema names a parameter (`not_session`) that must differ from the requesting session and
    does not: a chief asking to restart itself."""
    key = schema.get("not_session")
    value = params.get(key, "") if isinstance(key, str) else ""
    return bool(value) and bool(session) and session in (value, clean(value))


def op_floor_argv(name, schema, params):
    """What the never-remote floor reads for an op: the name and the parameters, never the installed script's own path
    (under /usr/local/libexec/himmel, which the floor keeps free-form requests out of)."""
    return [name] + op_argv("", "", "", schema, params)[5:]


def run_op(argv, schema, as_pw=None):
    """Run the installed script and parse its last status line: (exit code, status match or None, streams, ms).
    A schema with `run_as: operator-user` runs as the operator (setpriv drops uid, gid and groups, no new privileges,
    no capabilities; a fixed environment with that user's HOME); any other runs as the helper's own user, root."""
    timeout = cfg_int(schema, "timeout_s", 60, 1, 1800)
    env = op_env()
    not_run = (127, None, {k: (b"", 0, hashlib.sha256().hexdigest()) for k in ("stdout", "stderr")}, 0)
    if schema.get("run_as") == "operator-user":
        if as_pw is None:
            return not_run
        env.update({"HOME": as_pw.pw_dir, "USER": as_pw.pw_name, "LOGNAME": as_pw.pw_name,
                    "XDG_RUNTIME_DIR": f"/run/user/{as_pw.pw_uid}"})
        if not SEAM:
            sp = setpriv_path()
            if not sp:
                return not_run
            argv = [sp, f"--reuid={as_pw.pw_uid}", f"--regid={as_pw.pw_gid}", "--init-groups", "--no-new-privs", "--inh-caps=-all"] + argv
    rc, streams, ms = capture(argv, env, "/", None, timeout)
    lines = streams["stdout"][0].decode("utf-8", "replace").splitlines()
    st = next((m for m in map(OP_STATUS.fullmatch, reversed(lines)) if m), None)
    return rc, st, streams, ms


def make_op_builder(spec):
    """The payload builder broker.request calls once the id is known: writes the frozen record."""
    def build(rid, created, expires):
        rec = {"v": 1, "id": rid, "kind": "op", "name": spec["name"], "version": spec["version"],
               "script_sha256": spec["script_sha256"], "schema_sha256": spec["schema_sha256"], "params": spec["params"],
               "run_as": spec["run_as"], "effect": spec["effect"], "check": spec["check"], "session": spec["session"], "ticket": spec["ticket"],
               "created": created, "expires": expires}
        digest = rec_hash(rec)
        private_dir(RECORDS)
        write_private(os.path.join(RECORDS, rid + ".json"), json.dumps(rec, sort_keys=True).encode())
        extra = {"hash": digest, "op": spec["name"], "version": spec["version"], "params": spec["params"],
                 "script_sha256": spec["script_sha256"]}
        return {"kind": "op", "id": rid, "hash": digest}, extra
    return build


def op_facts(rec, nonce, digest):
    """The op notice (HTML, at most MSG_CAP) and whether anything was cut: name, version, params and effect, from
    root's frozen record only."""
    left = max(1, round((rec["expires"] - now()) / 60))
    cut = False
    head = [f"🔧⚠️ AFK op <b>{esc(rec['name'])[0]}</b> v{int(rec['version'])} {rec['id']} · expires "
            f"{time.strftime('%H:%MZ', time.gmtime(rec['expires']))} ({left} min) · nonce <b>{nonce}</b>",
            "Run as: <b>⚠️ ROOT</b>" if rec.get("run_as", "root") == "root" else "Run as: <b>the operator user</b> (not root)",
            f"Session: {esc(rec['session'])[0]} · {esc(rec['ticket'])[0]}"]
    body = ["params:" if rec["params"] else "params: none"]
    for k, v in rec["params"].items():
        t, c = elem(v, EL_CAP, EL_KEEP)
        cut |= c
        body.append(f"{esc(k)[0]} = {t}")
    t, c = elem(rec["effect"], 600, 500)
    cut |= c
    body += [f"Effect: {t}"]
    t, c = elem(rec["check"], 400, 300)
    cut |= c
    body += [f"Now (--check): {t}", f"script sha256 {rec['script_sha256'][:8]}", f"hash {digest[:8]} {digest[8:16]}…"]
    text = "\n".join(head + body)
    if len(text) > MSG_CAP - 40:
        text, cut = "\n".join(head + ["params and effect: see the attached request"] + body[-2:]), True
    return ("TRUNCATED, full request attached\n" + text if cut else text), cut


def execute_op(payload, config):
    """Re-check the installed op and its parameters against what the operator approved, then run it (as root, or as
    the operator user when its schema says so)."""
    rid = payload["id"]
    try:
        rec = load_record(rid)
        if rec.get("id") != rid or rec.get("kind") != "op" or not hmac.compare_digest(rec_hash(rec), payload["hash"]):
            return {"result": "hash-mismatch"}
        if not ops_enabled(config):
            return {"result": "ops-disabled"}
        try:
            entry, schema, script = load_op(rec["name"])
        except (OpUnknown, OpChanged):
            return {"result": "changed"}
        if (entry["version"], entry["sha256"], entry["schema_sha256"]) != (rec["version"], rec["script_sha256"], rec["schema_sha256"]):
            return {"result": "changed"}
        if bad_param(schema, rec["params"]) is not None:
            return {"result": "bad-param"}
        if rec.get("run_as", "root") != schema["run_as"]:
            return {"result": "changed"}
        if own_session(schema, rec["params"], rec.get("session")):
            return {"result": "self-restart"}
        op_pw = user_pw(config.get("operator_user"))
        if op_pw is None:
            return {"result": "bad-user"}
        argv = op_argv(script, rid, op_pw.pw_name, schema, rec["params"], rec.get("session"))
        extra = config.get("never_remote_extra")
        rule = nr.check(op_floor_argv(rec["name"], schema, rec["params"]), [], "/", op_pw.pw_dir, extra if isinstance(extra, list) else [])
        if rule:
            return {"result": "never-remote", "rule": rule}
        rc, st, streams, ms = run_op(argv, schema, op_pw)
    except (OSError, KeyError, TypeError, ValueError, ab.Refused):
        return {"result": "hash-mismatch"}
    out, err = streams["stdout"], streams["stderr"]
    return {"result": "ran", "exit": rc, "op": rec["name"], "version": rec["version"],
            "op_result": st.group(3) if st else "no-status", "detail": clean(st.group(5), 300) if st else "",
            "stdout_bytes": out[1], "stderr_bytes": err[1], "stdout_sha256": out[2], "duration_ms": ms}


def op_request(broker, config, args):
    """File one op request: `op-request NAME key=value...`; prints the result lines and returns the exit code."""
    if not ops_enabled(config):
        print("result=ops-disabled")
        return 5
    op_pw = user_pw(config.get("operator_user"))
    if op_pw is None:
        print("result=bad-user")
        return 5
    words = args.words[1:] if args.words[:1] == ["--"] else args.words
    if not words:
        print("result=usage")
        return 2
    name, kv = words[0], words[1:]
    meta = {"session": clean(args.session), "ticket": clean(args.ticket), "cwd": "/", "op": clean(name, 40)}
    if not OP_NAME.fullmatch(name):
        refuse_row(dict(meta, kind="op"), "unknown-op")
        print("result=unknown-op")
        return 5
    try:
        entry, schema, script = load_op(name)
    except OpUnknown:
        refuse_row(dict(meta, kind="op"), "unknown-op")
        print("result=unknown-op")
        return 5
    except OpChanged:
        refuse_row(dict(meta, kind="op"), "changed")
        print(f"result=changed name={name}")
        return 5
    meta["version"] = entry["version"]
    params, repeated = {}, None
    for w in kv:
        k, sep, v = w.partition("=")
        if not sep or not OP_KEY.fullmatch(k):
            repeated = repeated or clean(k, 20)
        elif k in params:
            repeated = repeated or k
        else:
            params[k] = v
    bad = repeated or bad_param(schema, params)
    if bad:
        refuse_row(dict(meta, kind="op", params={k: clean(v, 120) for k, v in params.items()}), "bad-param", param=bad)
        print(f"result=bad-param name={bad}")
        return 5
    if own_session(schema, params, meta["session"]):  # a chief cannot restart itself; the op script refuses it too
        refuse_row(dict(meta, kind="op", params=params), "self-restart", param=schema["not_session"])
        print(f"result=self-restart name={schema['not_session']}")
        return 5
    argv = op_argv(script, "check", op_pw.pw_name, schema, params, meta["session"])
    extra = config.get("never_remote_extra")
    rule = nr.check(op_floor_argv(name, schema, params), [], "/", op_pw.pw_dir, extra if isinstance(extra, list) else [])
    if rule:
        refuse_row(dict(meta, kind="op"), "never-remote", rule=rule)
        print(f"result=never-remote rule={rule}")
        return 5
    token = notice_token()
    if not token:
        print("result=no-notice-bot")
        return 5
    rc, st, _, _ = run_op(argv + ["--check"], dict(schema, timeout_s=OP_CHECK_S), op_pw)
    if st and st.group(3) == "bad-param":  # a rule only the script can judge (an opener's owner, mode and place)
        refuse_row(dict(meta, kind="op", params=params), "bad-param", param=st.group(4) or "?")
        print(f"result=bad-param name={st.group(4) or '?'}")
        return 5
    if not st or st.group(3) == "failed" or rc not in (0,):
        refuse_row(dict(meta, kind="op", params=params), "check-failed")
        print(f"result=check-failed detail={clean(st.group(5), 200) if st else 'no status line'}")
        return 5
    spec = {"name": name, "version": entry["version"], "script_sha256": entry["sha256"], "schema_sha256": entry["schema_sha256"],
            "params": params, "run_as": schema["run_as"], "effect": clean(schema.get("effect", ""), 600), "check": clean(st.group(5), 400),
            "session": meta["session"], "ticket": meta["ticket"]}
    window = cfg_int(config.get("ops"), "ttl_s", 900, 30, 3600)
    broker.retain = prune
    shown = clean(f"op {name} v{entry['version']} " + " ".join(f"{k}={v}" for k, v in params.items()), 300)
    proof = sys.stdin.readline().strip() if args.proof else None
    rid, expires, nonce = broker.request("op", shown, make_op_builder(spec), {k: meta[k] for k in ("session", "ticket", "cwd")}, window,
                                         proof=proof)
    try:
        rec = load_record(rid)
        ok = send_notice(broker, config, token, rec, nonce, None, None, built=op_facts(rec, nonce, rec_hash(rec)))
    except BaseException as e:
        broker.withdraw(rid, "notice-failed", reason=exc_reason(e))
        raise
    if not ok:
        print(f"result=notice-failed id={rid}")
        return 5
    print(f"result=pending id={rid} expires={expires} operator={int(config['operator_id'])}")
    return 0


def disable_config(config):
    """Rewrite the station config with `enabled: false`, atomically, keeping its owner and mode. Narrowing only."""
    st = os.lstat(CONFIG)
    config["enabled"] = False
    # A name of its own per call (mkstemp is O_EXCL, mode 0600): two lockdowns at once never share a file.
    fd, tmp = tempfile.mkstemp(prefix=".afk-sudo.", suffix=".tmp", dir=os.path.dirname(CONFIG))
    try:
        os.fchmod(fd, st.st_mode & 0o777)
        if os.geteuid() == 0:
            os.fchown(fd, st.st_uid, st.st_gid)
        with os.fdopen(fd, "w") as f:
            json.dump(config, f, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
    except BaseException:
        os.unlink(tmp)
        raise
    os.replace(tmp, CONFIG)
    dfd = os.open(os.path.dirname(CONFIG), os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def lockdown(config, args):
    """Switch the station off and deny every pending request. Works on an already-off station;
    takes no argument that could turn anything on, and the only thing it writes is `enabled: false`.

    Two steps, since every session can call this as the operator's uid. A bare call only makes root
    send a lockdown nonce through the notice bot (one live at a time, for ab.LOCKDOWN_S); `--with-nonce` with that
    nonce on stdin locks down."""
    ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now()))
    op = config.get("operator_id")
    if not isinstance(op, int) or isinstance(op, bool) or args.sender != op or args.chat != op:
        ab.append_row(LEDGER, {"ts": ts, "event": "lockdown", "result": "not-operator", "sender": args.sender, "chat": args.chat}, OWNER)
        print("result=not-operator")
        return 5
    broker = ab.Broker(STATE, LEDGER, SEED, op, config.get("window_s", 120), OWNER, now)
    if not args.with_nonce:
        token = notice_token()
        if not token:
            print("result=no-notice-bot")
            return 5
        nonce, expires = broker.lockdown_challenge()
        if nonce:
            text = (f"🔒 afk-sudo lockdown asked for. To switch the station off, send <code>/afk-lockdown {nonce}</code> "
                    f"to the bridge bot before {time.strftime('%H:%MZ', time.gmtime(expires))}. If you did not ask, "
                    "ignore this: nothing changes without the nonce.")
            if not tg_send(config, token, "sendMessage", [("chat_id", op), ("parse_mode", "HTML"), ("text", text)]):
                broker.lockdown_drop()
                ab.append_row(LEDGER, {"ts": ts, "event": "lockdown", "result": "notice-failed", "sender": args.sender,
                                       "reason": NOTICE_FAIL or "unknown"}, OWNER)
                print("result=notice-failed")
                return 5
        ab.append_row(LEDGER, {"ts": ts, "event": "lockdown", "result": "nonce-sent" if nonce else "nonce-live",
                               "sender": args.sender}, OWNER)
        print(f"result=lockdown-nonce-sent expires={expires}")
        return 0
    if not broker.lockdown_take(sys.stdin.readline().strip()):
        ab.append_row(LEDGER, {"ts": ts, "event": "lockdown", "result": "bad-nonce", "sender": args.sender}, OWNER)
        print("result=bad-nonce")
        return 5
    disable_config(config)
    denied, failed = [], False
    try:
        # Read and deny under one lock, so no approve can take a request in between.
        denied = broker.deny_all(op)
    except (ab.Refused, OSError, ValueError, KeyError, TypeError):
        failed = True
    ab.append_row(LEDGER, {"ts": ts, "event": "lockdown", "result": "locked", "sender": args.sender, "denied": denied,
                           "deny_failed": failed}, OWNER)
    print("result=locked" + (f" denied={','.join(denied)}" if denied else "") + (" deny=failed" if failed else ""))
    return 5 if failed else 0


def main(argv):
    p = argparse.ArgumentParser(prog="afk-sudo")
    sub = p.add_subparsers(dest="verb", required=True)
    r = sub.add_parser("request")
    r.add_argument("--session", required=True)
    r.add_argument("--ticket", required=True)
    r.add_argument("--cwd", required=True)
    r.add_argument("cmd", nargs=argparse.REMAINDER)
    q = sub.add_parser("run-request")
    q.add_argument("--session", required=True)
    q.add_argument("--ticket", required=True)
    q.add_argument("--blocked-by", dest="blocked_by", type=blocked_by, required=True)
    q.add_argument("--as", dest="run_as")
    q.add_argument("--cwd", default="/")
    q.add_argument("--why", default="")
    q.add_argument("cmd", nargs=argparse.REMAINDER)
    gr = sub.add_parser("grant-request")
    gr.add_argument("--session", required=True)
    gr.add_argument("--ticket", default="")
    gr.add_argument("--cwd", required=True)
    gr.add_argument("--why", default="")
    gr.add_argument("--desc", default="")
    o = sub.add_parser("op-request")
    o.add_argument("--session", required=True)
    o.add_argument("--ticket", required=True)
    o.add_argument("--proof", action="store_true")
    o.add_argument("words", nargs=argparse.REMAINDER)
    gs = sub.add_parser("grant-spend")
    gs.add_argument("--session", required=True)
    gs.add_argument("--sha256", required=True)
    gs.add_argument("--cwd", required=True)
    for verb in ("approve", "deny", "lockdown"):
        a = sub.add_parser(verb)
        if verb != "lockdown":
            a.add_argument("id")
        a.add_argument("--from", dest="sender", type=int, required=True)
        a.add_argument("--chat", type=int, required=True)
        if verb != "lockdown":
            # How the approval arrived and who gave it, for the ledger. The Telegram route
            # passes neither; himmelctl approve|deny passes `--via ssh --approver <operator_user>`.
            a.add_argument("--via", default="telegram")
            a.add_argument("--approver", default=None)
        else:
            a.add_argument("--with-nonce", dest="with_nonce", action="store_true")
    for verb in ("status", "run-status"):
        sub.add_parser(verb).add_argument("id")
    g = sub.add_parser("run-result")
    g.add_argument("id")
    g.add_argument("--stream", choices=("stdout", "stderr"))
    sub.add_parser("mode").add_argument("cmd", nargs=argparse.REMAINDER)
    sub.add_parser("notice-chat-members")
    args = p.parse_args(argv)

    # These kinds execute by descriptor (O_PATH, /proc/self/fd, setpriv), which macOS lacks; refuse them
    # plainly instead of failing with an AttributeError as root. The sudo `request` kind is portable.
    if sys.platform == "darwin" and args.verb in ("run-request", "grant-request", "op-request", "grant-spend"):
        print("result=unsupported-platform")
        return 5
    if os.geteuid() != 0 and not SEAM:
        print("result=not-root")
        return 5
    try:
        ab.check_safe(CONFIG, OWNER)
        with open(CONFIG) as f:
            config = json.load(f)
        if not isinstance(config, dict):
            raise TypeError("config is not an object")
        if args.verb == "mode":
            cmd = args.cmd[1:] if args.cmd[:1] == ["--"] else args.cmd
            print(f"result=mode mode={mode_of(config)} enabled={str(config.get('enabled') is True).lower()} "
                  f"run_enabled={str(run_enabled(config)).lower()} "
                  f"classifier_requests={str(config.get('classifier_requests') is True).lower()} "
                  f"grant_enabled={str(grant_enabled(config)).lower()}"
                  + (f" admits={str(mode_of(config) == 'all' or bool(match_class(config, cmd))).lower()}" if cmd else ""))
            return 0
        if args.verb == "notice-chat-members":
            return notice_chat_members(config)
        if args.verb == "lockdown":
            return lockdown(config, args)
        # status and run-status only read an outcome, so they still answer on a station that was locked down.
        if config.get("enabled") is not True and args.verb not in ("status", "run-status"):
            print("result=disabled")
            return 5
        if args.verb == "run-result":
            if not ID_RE.fullmatch(args.id):
                print("result=bad-id")
                return 5
            path = os.path.join(RESULTS, args.id + ".json")
            if not os.path.lexists(path):
                print(f"result=no-result id={args.id}")
                return 5
            ab.check_safe(path, OWNER, secret=True)
            with open(path) as f:
                res = json.load(f)
            if args.stream:
                sys.stdout.flush()
                sys.stdout.buffer.write(base64.b64decode(res[args.stream + "_b64"]))
                sys.stdout.buffer.flush()
            else:
                print(f"result=ran id={args.id} exit={res['exit']} stdout_bytes={res['stdout_bytes']} "
                      f"stderr_bytes={res['stderr_bytes']} duration_ms={res['duration_ms']}")
            return 0
        broker = ab.Broker(STATE, LEDGER, SEED, config["operator_id"], config.get("window_s", 120), OWNER, now,
                           max_per_hour=cfg_int(config, "max_per_hour", ab.MAX_PER_HOUR, 1, 30),
                           notice_chat=config.get("notice_chat_id"))
        if args.verb == "request":
            cmd = args.cmd[1:] if args.cmd[:1] == ["--"] else args.cmd
            meta = {"session": clean(args.session), "ticket": clean(args.ticket), "cwd": clean(args.cwd, 500)}
            hit = match_class(config, cmd)
            if not hit:
                ab.append_row(LEDGER, dict(meta, ts=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now())),
                                           event="request", result="off-allowlist", argv=[clean(a) for a in cmd]), OWNER)
                print("result=off-allowlist")
                return 5
            name, run = hit
            meta.update({"class": name, "argv": run})
            token = notice_token()
            if not token:
                print("result=no-notice-bot")
                return 5
            rid, expires, nonce = broker.request("sudo", " ".join(run), {"argv": run}, meta)
            rec = {"id": rid, "kind": "sudo", "run_as": "root", "argv": run, "cwd": meta["cwd"],
                   "session": meta["session"], "ticket": meta["ticket"], "expires": expires}
            try:
                ok = send_notice(broker, config, token, rec, nonce, "allowlist", name)
            except BaseException as e:
                broker.withdraw(rid, "notice-failed", reason=exc_reason(e))
                raise
            if not ok:
                print(f"result=notice-failed id={rid}")
                return 5
            print(f"result=pending id={rid} expires={expires} operator={int(config['operator_id'])}")
        elif args.verb == "run-request":
            return run_request(broker, config, args)
        elif args.verb == "op-request":
            return op_request(broker, config, args)
        elif args.verb == "grant-request":
            return grant_request(broker, config, args)
        elif args.verb == "grant-spend":
            return grant_spend(config, args)
        elif args.verb == "approve":
            # `NONCE CODE` (the code may hold a space: `K7QF 123 456`), or the two run together.
            toks = sys.stdin.readline().split()
            if len(toks) >= 2:
                nonce, code = toks[0], "".join(toks[1:])
            elif toks and len(toks[0]) > ab.DIGITS:
                nonce, code = toks[0][:-ab.DIGITS], toks[0][-ab.DIGITS:]
            elif toks and not toks[0].isdigit():
                nonce, code = toks[0], ""
            else:
                nonce, code = "", toks[0] if toks else ""
            t0 = time.monotonic()
            pending, res = broker.approve(args.id, code, args.sender, args.chat, lambda payload: execute(payload, config), nonce,
                                          args.via, clean(args.approver, 64) if args.approver else None)
            try:
                send_result(config, args.id, res, time.monotonic() - t0)
            except (ab.Refused, OSError, ValueError, KeyError, TypeError):
                pass  # the command already ran (or was refused after the code); the reply below still says so
            if res["result"] == "granted":
                print(f"result=granted id={args.id} expires={res['expires']}")
                return 0
            if res["result"] != "ran":
                print(f"result={res['result']} id={args.id}" + (f" rule={res['rule']}" if "rule" in res else ""))
                return 5
            print(f"result=ran id={args.id} exit={res['exit']}" + (f" op_result={res['op_result']}" if res.get("op") else "")
                  + f" argv={pending['display']}")
        elif args.verb == "deny":
            toks = sys.stdin.readline().split()
            broker.deny(args.id, args.sender, args.chat, toks[0] if toks else "", args.via,
                        clean(args.approver, 64) if args.approver else None, "".join(toks[1:]))
            print(f"result=denied id={args.id}")
        else:
            print(f"result={broker.status(args.id)} id={args.id}")
        return 0
    except ab.Refused as e:
        print(f"result={e.result}" + (f" id={args.id}" if getattr(args, "id", None) else "") + (f" path={e.detail}" if e.result == "unsafe-perms" else ""))
        return 5
    except (OSError, ValueError, KeyError, TypeError) as e:
        print(f"result=error {type(e).__name__}")
        return 5


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
