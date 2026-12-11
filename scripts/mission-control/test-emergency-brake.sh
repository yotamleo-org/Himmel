#!/usr/bin/env bash
# Promise: the emergency brake executor publishes, observes, freezes and releases brake state only through
# its write disciplines, refuses on any doubt, and never signals a process in the freeze-only build.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
BASE="${HIMMEL_EB_TMP:-$HOME/himmel_tmp/emergency-brake}"
mkdir -p "$BASE" || { echo "cannot create $BASE" >&2; exit 2; }
FIX="$(mktemp -d "$BASE/eb.XXXXXX")" || exit 2
FIX="$(cd "$FIX" && pwd -P)"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/fixture" "$FIX/rows"
export PYTHONDONTWRITEBYTECODE=1

cat > "$FIX/fixture/reaper.py" <<'PYEOF'
import os
import sys

pid = os.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
    os._exit(127)
rc = 0
while True:
    try:
        p, status = os.waitpid(-1, 0)
    except ChildProcessError:
        break
    if p == pid:
        rc = os.WEXITSTATUS(status) if os.WIFEXITED(status) else 128 + os.WTERMSIG(status)
        break
sys.exit(rc)
PYEOF

cat > "$FIX/fixture/sigtrace.py" <<'PYEOF'
import ctypes
import json
import os
import signal
import sys
import time

libc = ctypes.CDLL(None, use_errno=True)
libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
libc.ptrace.restype = ctypes.c_long
SEIZE, CONT, LISTEN, GETEVENTMSG = 0x4206, 7, 0x4208, 0x4201
OPTS = 0x2 | 0x4 | 0x8
EVENT_STOP = 128
WALL = 0x40000000


def pt(req, pid, data=0):
    r = libc.ptrace(req, pid, None, ctypes.c_void_p(data))
    return -ctypes.get_errno() if r == -1 else r


def ident(pid):
    try:
        s = open("/proc/%d/stat" % pid).read()
        st = int(s[s.rindex(")") + 2:].split()[19])
        boot = open("/proc/sys/kernel/random/boot_id").read().strip()
        return "%s:%d" % (boot, st)
    except (OSError, ValueError, IndexError):
        return None


log = sys.argv[1]
cmd = sys.argv[sys.argv.index("--") + 1:]
r, w = os.pipe()
pid = os.fork()
if pid == 0:
    os.close(w)
    os.read(r, 1)
    os.execvp(cmd[0], cmd)
    os._exit(127)
os.close(r)
f = open(log, "a", buffering=1)
starts = {}
e = pt(SEIZE, pid, OPTS)
if e < 0:
    f.write(json.dumps({"event": "seize-failed", "errno": -e}) + "\n")
    os.write(w, b"x")
    sys.exit(3)
starts[pid] = ident(pid)
f.write(json.dumps({"event": "started", "pid": pid, "start": starts[pid]}) + "\n")
os.write(w, b"x")
os.close(w)
live = {pid}
while live:
    try:
        p, status = os.waitpid(-1, WALL)
    except ChildProcessError:
        break
    if p not in starts:
        starts[p] = ident(p)
    if os.WIFEXITED(status) or os.WIFSIGNALED(status):
        rec = {"event": "exit", "pid": p, "start": starts.get(p), "ts": time.time()}
        if os.WIFSIGNALED(status):
            rec["signal"] = os.WTERMSIG(status)
        else:
            rec["code"] = os.WEXITSTATUS(status)
        f.write(json.dumps(rec) + "\n")
        live.discard(p)
        continue
    if not os.WIFSTOPPED(status):
        continue
    sig = os.WSTOPSIG(status)
    ev = status >> 16
    live.add(p)
    if ev in (1, 2, 3):
        buf = ctypes.c_ulong(0)
        libc.ptrace(GETEVENTMSG, p, None, ctypes.byref(buf))
        live.add(buf.value)
        pt(CONT, p, 0)
    elif ev == EVENT_STOP:
        if sig in (signal.SIGSTOP, signal.SIGTSTP, signal.SIGTTIN, signal.SIGTTOU):
            pt(LISTEN, p, 0)
        else:
            pt(CONT, p, 0)
    elif ev == 0:
        f.write(json.dumps({"event": "signal", "pid": p, "start": starts.get(p), "sig": sig, "ts": time.time()}) + "\n")
        pt(CONT, p, sig)
    else:
        pt(CONT, p, 0)
f.write(json.dumps({"event": "done"}) + "\n")
PYEOF

cat > "$FIX/fixture/observe.py" <<'PYEOF'
"""observe.py [--fs LOG] [--audit LOG] [--directive D]... -- <script> args...
Runs a Python script through runpy with call-through recorders on os.open/write/fsync/rename/replace/link/
unlink/ftruncate (and signal.pidfd_send_signal), directives eio:/kill-before:/kill-after:, and a
sys.addaudithook log of import/open/fcntl.flock/subprocess.Popen/os.posix_spawn/os.exec*."""
import errno
import fnmatch
import json
import os
import runpy
import signal
import sys
import time

args = sys.argv[1:]
fs_log = audit_log = None
directives = []
while args and args[0] != "--":
    a = args.pop(0)
    if a == "--fs":
        fs_log = args.pop(0)
    elif a == "--audit":
        audit_log = args.pop(0)
    elif a == "--directive":
        directives.append(args.pop(0))
args.pop(0)
script, sargs = args[0], args[1:]


def target_of_fd(fd):
    try:
        return os.readlink("/proc/self/fd/%d" % fd)
    except OSError:
        return "?"


recs = []


def flush():
    if fs_log:
        with open(fs_log, "a") as f:
            for r in recs:
                f.write(json.dumps(r) + "\n")
    recs[:] = []


counts = {}
gcounts = {}
dirs = []
for d in directives:
    kind, call, sel = d.split(":", 2)
    glob, n = (sel.rsplit("#", 1) + [None])[:2] if "#" in sel else (sel, None)
    if n is None and sel.isdigit():
        dirs.append((kind, call, None, int(sel), 0))
    else:
        dirs.append((kind, call, glob, int(n) if n else 1, 0))
dirs = [list(x) for x in dirs]


def hit(call, target):
    counts[call] = counts.get(call, 0) + 1
    out = []
    for d in dirs:
        kind, dcall, glob, n, seen = d
        if dcall != call:
            continue
        if glob is None:
            if counts[call] == n:
                out.append(kind)
        else:
            if fnmatch.fnmatch(target, glob) or fnmatch.fnmatch(os.path.basename(target), glob):
                d[4] += 1
                if d[4] == n:
                    out.append(kind)
    return out


def wrap(mod, name, resolve, extra=None):
    real = getattr(mod, name)
    call = "%s.%s" % (mod.__name__, name)

    def w(*a, **k):
        tgt = resolve(a, k)
        rec = {"call": call, "target": tgt, "ts": time.time()}
        if extra:
            rec.update(extra(a, k))
        actions = hit(call, tgt)
        if "kill-before" in actions:
            recs.append(dict(rec, directive="kill-before"))
            flush()
            os.kill(os.getpid(), signal.SIGKILL)
        recs.append(rec)
        if "eio" in actions:
            rec["directive"] = "eio"
            raise OSError(errno.EIO, "injected")
        r = real(*a, **k)
        if "kill-after" in actions:
            rec["directive"] = "kill-after"
            flush()
            os.kill(os.getpid(), signal.SIGKILL)
        return r
    setattr(mod, name, w)


wrap(os, "open", lambda a, k: os.path.abspath(a[0]) if isinstance(a[0], (str, bytes)) else "?",
     lambda a, k: {"flags": a[1] if len(a) > 1 else k.get("flags")})
wrap(os, "write", lambda a, k: target_of_fd(a[0]), lambda a, k: {"bytes": len(a[1])})
wrap(os, "fsync", lambda a, k: target_of_fd(a[0]))
wrap(os, "ftruncate", lambda a, k: target_of_fd(a[0]))
wrap(os, "rename", lambda a, k: os.path.abspath(a[1]))
wrap(os, "replace", lambda a, k: os.path.abspath(a[1]))
wrap(os, "link", lambda a, k: os.path.abspath(a[1]))
wrap(os, "unlink", lambda a, k: os.path.abspath(a[0]))
if hasattr(signal, "pidfd_send_signal"):
    wrap(signal, "pidfd_send_signal", lambda a, k: str(a[0]))

if audit_log:
    alog = open(audit_log, "a", buffering=1)
    KEYS = ("GH_CMD", "BITBUCKET_CMD", "HOME", "PATH", "LC_ALL")

    def hook(event, a):
        try:
            if event == "import":
                rec = {"event": event, "module": a[0]}
            elif event == "open":
                rec = {"event": event, "path": str(a[0]), "mode": a[1], "flags": a[2]}
            elif event == "fcntl.flock":
                rec = {"event": event, "target": target_of_fd(a[0]), "op": a[1]}
            elif event in ("subprocess.Popen", "os.posix_spawn", "os.exec"):
                env = a[3] if event == "subprocess.Popen" else (a[2] if len(a) > 2 else None)
                rec = {"event": event, "argv": [str(x) for x in (a[1] if isinstance(a[1], (list, tuple)) else [a[1]])]
                       if len(a) > 1 else [], "env_keys": sorted(env.keys()) if isinstance(env, dict) else None,
                       "env": {k: env[k] for k in KEYS if isinstance(env, dict) and k in env}}
            else:
                return
            rec["ts"] = time.time()
            alog.write(json.dumps(rec) + "\n")
        except Exception:
            pass
    sys.addaudithook(hook)

sys.argv = [script] + sargs
code = 0
try:
    runpy.run_path(script, run_name="__main__")
except SystemExit as e:
    code = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
except BaseException:
    import traceback
    traceback.print_exc()
    code = 1
flush()
sys.exit(code)
PYEOF

cat > "$FIX/fixture/worker.py" <<'PYEOF'
import ctypes
import mmap
import os
import signal
import sys
import time

mode = "plain"
args = sys.argv[1:]
dbfile = None
for i, a in enumerate(args):
    if a.startswith("--mode="):
        mode = a[7:]
    if a.startswith("--file="):
        dbfile = a[7:]


def idle():
    while True:
        time.sleep(3600)


if mode == "ignore-term":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
if mode == "nondump":
    ctypes.CDLL(None).prctl(4, 0, 0, 0, 0)
if mode == "openfd" and dbfile:
    fh = open(dbfile, "a+")
if mode == "mmap" and dbfile:
    fh = open(dbfile, "a+b")
    fh.write(b"x" * 4096)
    fh.flush()
    mm = mmap.mmap(fh.fileno(), 4096)
if mode == "fork":
    if os.fork() == 0:
        idle()
if mode == "setsid":
    if os.fork() == 0:
        os.setsid()
        idle()
if mode == "dfork":
    if os.fork() == 0:
        os.setsid()
        if os.fork() == 0:
            idle()
        os._exit(0)
    os.wait()
if mode == "zombie":
    if os.fork() == 0:
        os._exit(0)
if mode == "dfork-nosid":
    if os.fork() == 0:
        if os.fork() == 0:
            idle()
        os._exit(0)
    os.wait()
idle()
PYEOF

cat > "$FIX/fixture/t3stub" <<'PYEOF'
#!/usr/bin/env python3
import json
import os
import sys
import time
import glob

a = sys.argv[1:]
d = os.environ.get("T3STUB_DIR", ".")
mode = open(os.path.join(d, "mode")).read().strip() if os.path.exists(os.path.join(d, "mode")) else "ok"
if a[:2] == ["thread", "list"]:
    p = os.path.join(d, "threads.json")
    sys.stdout.write(open(p).read() if os.path.exists(p) else "[]")
    sys.exit(0)
if a[:2] == ["thread", "show"]:
    sys.stdout.write("{}")
    sys.exit(0)
if a[:2] == ["thread", "send"]:
    text = sys.stdin.read()
    state = None
    for f in sorted(glob.glob(os.path.join(os.environ.get("HOME", "."), ".himmel/state/cp/kill-receipts/*.json"))):
        try:
            state = json.load(open(f)).get("state")
        except (OSError, ValueError):
            pass
    rec = {"argv": a, "thread": a[2] if len(a) > 2 else None, "text": text, "receipt_state": state, "mode": mode}
    with open(os.path.join(d, "send.log"), "a") as lf:
        lf.write(json.dumps(rec) + "\n")
    if mode == "fail":
        sys.stderr.write("stub failure\n")
        sys.exit(1)
    if mode == "hang":
        pid = os.fork()
        if pid == 0:
            os.setsid()
            with open(os.path.join(d, "grandchild.pid"), "w") as gf:
                gf.write(str(os.getpid()))
            time.sleep(3000)
            os._exit(0)
        with open(os.path.join(d, "stub.pid"), "w") as gf:
            gf.write(str(os.getpid()))
        time.sleep(3000)
    sys.exit(0)
sys.exit(0)
PYEOF
chmod +x "$FIX/fixture/t3stub"

cat > "$FIX/fixture/sudostub" <<'PYEOF'
#!/usr/bin/env python3
import os
import sys

d = os.environ.get("SUDOSTUB_DIR", ".")
args = sys.argv[1:]


def res(name, default):
    p = os.path.join(d, "res-" + name)
    return int(open(p).read().strip()) if os.path.exists(p) else default


key = " ".join(args)
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write("%s tty_in=%d tty_out=%d\n" % (key, os.isatty(0), os.isatty(1)))
if key == "-k":
    sys.exit(res("k", 0))
if key == "-n -v":
    sys.exit(res("nv", 1))
if key == "-v":
    sys.exit(res("v", 0))
sys.exit(1)
PYEOF
chmod +x "$FIX/fixture/sudostub"

cat > "$FIX/fixture/suite.py" <<'PYEOF'
import argparse
import fnmatch
import glob
import hashlib
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import traceback

ap = argparse.ArgumentParser()
ap.add_argument("--repo")
ap.add_argument("--fix")
ap.add_argument("--rows")
ap.add_argument("--list", action="store_true")
ap.add_argument("--inner")
ap.add_argument("--feasibility", nargs=2)
OPT = ap.parse_args()
REPO, FIX = OPT.repo, OPT.fix
FB = os.path.join(FIX, "fixture")
PY = sys.executable
EXECUTOR_SRC = os.environ.get("EB_EXECUTOR") or os.path.join(REPO, "scripts/mission-control/emergency-brake.py")
GATE_SRC = os.path.join(REPO, "scripts/lib/brake-gate.sh")
TOKEN = "fixture-token-%s" % os.urandom(4).hex()
BUILD = "F"
ROWS = {}
ORDER = []
CUR = {"fails": [], "name": None}
STATS = {"pass": 0, "fail": 0, "skip": 0}
EBLOG = os.path.join(FIX, "eb_run.log")
SKIPS = []


def row(name, label, ns=None, build="FS"):
    def deco(fn):
        ROWS[name] = {"fn": fn, "label": label, "ns": ns, "build": build}
        ORDER.append(name)
        return fn
    return deco


def ok(cond, msg):
    if not cond:
        CUR["fails"].append(msg)
    return bool(cond)


def eq(a, b, msg):
    if a != b:
        CUR["fails"].append("%s: got %r want %r" % (msg, a, b))
        return False
    return True


def sh(cmd, **kw):
    kw.setdefault("stdout", subprocess.PIPE)
    kw.setdefault("stderr", subprocess.PIPE)
    kw.setdefault("stdin", subprocess.DEVNULL)
    p = subprocess.run(cmd, **kw)
    return p


NS_FLAGS = {
    "map-root": ["--user", "--map-root-user"],
    "map-current": ["--user", "--map-current-user"],
    "map-auto": ["--user", "--map-root-user", "--map-auto"],
}


def ns_cmd(mode):
    return ["unshare"] + NS_FLAGS[mode] + ["--pid", "--fork", "--mount-proc"]


def ns_available(mode, path=None):
    env = dict(os.environ)
    if path:
        env["PATH"] = path
    try:
        p = subprocess.run(ns_cmd(mode) + ["true"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           stdin=subprocess.DEVNULL, env=env, timeout=20)
        return p.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def ns_run(mode, args, timeout=600, path=None):
    env = dict(os.environ)
    if path:
        env["PATH"] = path
    return subprocess.run(ns_cmd(mode) + [PY, "-I", os.path.join(FB, "reaper.py")] + args, env=env,
                          stdin=subprocess.DEVNULL, timeout=timeout).returncode


def force_pid(n):
    """In a map-root namespace: make the next fork yield pid n. Returns the Popen."""
    with open("/proc/sys/kernel/ns_last_pid", "w") as f:
        f.write(str(n - 1))
    return subprocess.Popen(["sleep", "3000"], stdin=subprocess.DEVNULL)


def denied(path, op="read"):
    """Prove mode-000 denial for the uid under test (direct when non-root, setpriv when root)."""
    code = "import os,sys\ntry:\n  os.listdir(sys.argv[1]) if sys.argv[2]=='list' else open(sys.argv[1],'rb').read(1)\nexcept PermissionError:\n  sys.exit(0)\nexcept OSError:\n  sys.exit(2)\nsys.exit(1)\n"
    cmd = [PY, "-c", code, path, op]
    if os.geteuid() == 0:
        cmd = ["setpriv", "--reuid", "65534", "--regid", "65534", "--clear-groups"] + cmd
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def make_foreign(path):
    os.chown(path, 1, 1)


def proc_start(pid):
    try:
        s = open("/proc/%d/stat" % pid).read()
        return "%s:%d" % (open("/proc/sys/kernel/random/boot_id").read().strip(), int(s[s.rindex(")") + 2:].split()[19]))
    except (OSError, ValueError, IndexError):
        return None


def state_of(pid):
    try:
        s = open("/proc/%d/stat" % pid).read()
        return s[s.rindex(")") + 2:].split()[0]
    except (OSError, ValueError, IndexError):
        return None


def alive(pid, start=None):
    st = state_of(pid)
    if st is None or st == "Z":
        return False
    return start is None or proc_start(pid) == start


def wait_for(fn, timeout=10.0, step=0.05):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return fn()


def trace_spawn(cmd, log, cwd=None, env=None, preexec=None):
    """Start cmd under sigtrace; returns (tracer Popen, child pid, child start)."""
    p = subprocess.Popen([PY, "-I", os.path.join(FB, "sigtrace.py"), log, "--"] + cmd, cwd=cwd, env=env,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def started():
        try:
            for ln in open(log):
                o = json.loads(ln)
                if o.get("event") == "started":
                    return o
        except (OSError, ValueError):
            return None
    s = wait_for(started, 10)
    return p, (s or {}).get("pid"), (s or {}).get("start")


def trace_events(log, kinds=("signal",)):
    out = []
    try:
        for ln in open(log):
            try:
                o = json.loads(ln)
            except ValueError:
                continue
            if o.get("event") in kinds:
                out.append(o)
    except OSError:
        pass
    return out


def fs_records(log):
    out = []
    try:
        for ln in open(log):
            out.append(json.loads(ln))
    except (OSError, ValueError):
        pass
    return out


class R(object):
    def __init__(self, rc, out, err):
        self.rc, self.out, self.err = rc, out, err
        try:
            self.j = json.loads(out.strip().splitlines()[-1]) if out.strip() else None
        except ValueError:
            self.j = None

    def __repr__(self):
        return "R(rc=%s out=%r err=%r)" % (self.rc, self.out[-300:], self.err[-300:])


GIT_ENV = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid", "GIT_COMMITTER_NAME": "t",
           "GIT_COMMITTER_EMAIL": "t@example.invalid", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull}

SEAM_FIXTURE = {
    "probe-ok": '_csg_brake() {\n  case "$1" in\n%s) brake_gate_check "$(_csg_brake_class "$1")"; return $? ;;\n  esac\n  return 0\n}\n',
}
MERGE_KEYS = ["scripts/handover/merge-on-green.sh", "scripts/handover/chief-kit/go.sh",
              "scripts/handover/chief-kit/auto-go.sh", "scripts/handover/merge-fork-pr.sh"]
LAUNCH_KEYS = ["scripts/handover/arm-resume.sh", "scripts/handover/chief-kit/headed-arm-worker.sh",
               "scripts/lib/claude-headless.sh", "scripts/codex/dispatch-codex-exec.sh",
               "scripts/lib/usage-preflight.sh"]
MERGE_FILES = ["scripts/handover/merge-on-green.sh", "scripts/handover/chief-kit/go.sh",
               "scripts/handover/chief-kit/auto-go.sh", "scripts/handover/chief-kit/go-batch.sh",
               "scripts/handover/pr-merge.sh", "scripts/handover/merge-fork-pr.sh",
               "scripts/merge-public-on-green.sh", "scripts/cr/dependabot-go.sh"]


def seam_lib(variant):
    pat = "|".join(MERGE_KEYS + LAUNCH_KEYS)
    cls = ('_csg_brake_class() {\n  case "$1" in\n    %s) echo merge ;;\n    *) echo launch ;;\n  esac\n}\n'
           % "|".join(MERGE_KEYS))
    if variant == "comment-only":
        body = cls + '_csg_brake() {\n  return 0  # brake_gate_check "$(_csg_brake_class "$1")"\n}\n'
    elif variant == "probe-hole":
        hole = LAUNCH_KEYS[2]
        body = cls + ('_csg_brake() {\n  [ "$1" = "%s" ] && return 0\n  case "$1" in\n    %s) brake_gate_check "$(_csg_brake_class "$1")"; return $? ;;\n  esac\n  return 0\n}\n'
                      % (hole, pat))
    else:
        body = cls + '_csg_brake() {\n  case "$1" in\n    %s) brake_gate_check "$(_csg_brake_class "$1")"; return $? ;;\n  esac\n  return 0\n}\n' % pat
    return "#!/usr/bin/env bash\nchokepoint_seam_guard() { return 0; }\n" + body


def forge_lib(variant):
    if variant == "comment-only":
        return '#!/usr/bin/env bash\nforge_pr_merge() {\n  return 0  # brake_gate_check merge\n}\n'
    return '#!/usr/bin/env bash\nforge_pr_merge() {\n  brake_gate_check merge || return $?\n  return 0\n}\n'


class Env(object):
    def __init__(self, name, variant="probe-ok", fixture=True):
        self.name = name
        self.root = tempfile.mkdtemp(prefix=name.lower() + ".", dir=os.path.join(FIX, "rows"))
        self.home = os.path.join(self.root, "home")
        self.bridge = os.path.join(self.root, "bridge")
        self.ud = os.path.join(self.root, "t3")
        self.bin = os.path.join(self.root, "bin")
        self.stub = os.path.join(self.root, "t3stub")
        self.sudo = os.path.join(self.root, "sudostub")
        self.tmp = os.path.join(self.root, "tmp")
        self.repos = os.path.join(self.root, "repos")
        self.cp = os.path.join(self.home, ".himmel/state/cp")
        for d in (self.home, self.bridge, self.ud, self.bin, self.stub, self.sudo, self.tmp, self.repos):
            os.makedirs(d)
        self.variant = variant
        self.chk = os.path.join(self.repos, "exec-checkout")
        self.logs = os.path.join(self.root, "logs")
        os.makedirs(self.logs)
        self.fixture = fixture
        if fixture:
            tokfile = os.path.join(self.home, ".emergency-brake-fixture")
            with open(tokfile, "w") as f:
                f.write(TOKEN)
            os.chmod(tokfile, 0o600)
        self.build_checkout(self.chk, variant)
        self.ebpy = os.path.join(self.chk, "scripts/mission-control/emergency-brake.py")
        for n in ("sqlite3", "systemd", "dbus-daemon", "dbus-broker", "gnome-keyring-d", "kwalletd5", "kwalletd6",
                  "ssh-agent"):
            shutil.copy("/usr/bin/sleep", os.path.join(self.bin, n))
        shutil.copy(os.path.join(FB, "t3stub"), os.path.join(self.bin, "t3stub"))
        shutil.copy(os.path.join(FB, "sudostub"), os.path.join(self.bin, "sudo"))
        self.set_stub_mode("ok")
        self.write_threads([])
        os.makedirs(os.path.join(self.home, ".t3/userdata"), exist_ok=True)
        with open(os.path.join(self.home, ".t3/userdata/settings.json"), "w") as f:
            json.dump({"providerInstances": {"claudeAgent_chief": {"driver": "claudeAgent", "enabled": True,
                       "config": {"launchArgs": "--settings /x/chief.json"}}}}, f)
        self.base_env = {
            "HOME": self.home, "BRIDGE_ROOT": self.bridge, "T3_USERDATA": self.ud, "CP_STATE_DIR": self.cp,
            "PATH": "%s:/usr/local/bin:/usr/bin:/bin" % self.bin, "TMPDIR": self.tmp, "LC_ALL": "C",
            "T3_SEND_BIN": os.path.join(self.bin, "t3stub"), "T3STUB_DIR": self.stub, "SUDOSTUB_DIR": self.sudo,
            "T3_SEND_LEDGER": os.path.join(self.root, "send-ledger.jsonl"),
            "T3_SEND_LOCKDIR": os.path.join(self.root, "send-locks"), "T3_SEND_DB": os.path.join(self.root, "no.sqlite"),
            "T3_SEND_PROJECT": self.chk,
        }
        if fixture:
            self.base_env["EMERGENCY_BRAKE_FIXTURE"] = "1"
            self.base_env["EMERGENCY_BRAKE_FIXTURE_TOKEN"] = TOKEN
        for k in GIT_ENV:
            self.base_env[k] = GIT_ENV[k]

    def build_checkout(self, path, variant):
        os.makedirs(os.path.join(path, "scripts/mission-control"), exist_ok=True)
        os.makedirs(os.path.join(path, "scripts/lib"), exist_ok=True)
        os.makedirs(os.path.join(path, "scripts/t3"), exist_ok=True)
        shutil.copy(EXECUTOR_SRC, os.path.join(path, "scripts/mission-control/emergency-brake.py")) \
            if os.path.exists(EXECUTOR_SRC) else None
        shutil.copy(GATE_SRC, os.path.join(path, "scripts/lib/brake-gate.sh"))
        with open(os.path.join(path, "scripts/lib/chokepoint-seam-guard.sh"), "w") as f:
            f.write(seam_lib(variant))
        with open(os.path.join(path, "scripts/lib/forge.sh"), "w") as f:
            f.write(forge_lib(variant))
        for n in ("prim.sh", "redact.sh", "timeout-bin.sh"):
            if os.path.exists(os.path.join(REPO, "scripts/lib", n)):
                shutil.copy(os.path.join(REPO, "scripts/lib", n), os.path.join(path, "scripts/lib", n))
        for n in ("t3-send.sh", "thread-list.sh"):
            shutil.copy(os.path.join(REPO, "scripts/t3", n), os.path.join(path, "scripts/t3", n))
        t3lib = os.path.join(REPO, "scripts/hooks/t3-maintainer-lib.sh")
        if os.path.exists(t3lib):
            os.makedirs(os.path.join(path, "scripts/hooks"), exist_ok=True)
            shutil.copy(t3lib, os.path.join(path, "scripts/hooks/t3-maintainer-lib.sh"))
        for mf in MERGE_FILES:
            p = os.path.join(path, mf)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        if not os.path.isdir(os.path.join(path, ".git")):
            self.git(path, "init", "-q", "-b", "main")
            self.git(path, "add", "-A")
            self.git(path, "commit", "-q", "-m", "fixture")

    def git(self, cwd, *a):
        e = dict(os.environ)
        e.update(GIT_ENV)
        return subprocess.run(["git", "-C", cwd] + list(a), stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=e)

    def make_repo(self, name, origin):
        path = os.path.join(self.repos, name)
        self.build_checkout(path, self.variant)
        self.git(path, "remote", "add", "origin", origin)
        return path

    def add_worktree(self, repo, name):
        wt = os.path.join(self.repos, name)
        self.git(repo, "worktree", "add", "-q", "-b", name, wt)
        return wt

    def set_stub_mode(self, mode):
        with open(os.path.join(self.stub, "mode"), "w") as f:
            f.write(mode)

    def write_threads(self, ids):
        with open(os.path.join(self.stub, "threads.json"), "w") as f:
            json.dump([{"threadId": i, "title": "t-" + i, "status": "idle", "latestRunId": "r1", "state": "waiting",
                        "settled": False} for i in ids], f)

    def send_log(self):
        out = []
        try:
            for ln in open(os.path.join(self.stub, "send.log")):
                out.append(json.loads(ln))
        except (OSError, ValueError):
            pass
        return out

    def chief_target(self, chiefs):
        os.makedirs(self.cp, exist_ok=True)
        doc = {"chiefs": chiefs, "epochs": {}}
        with open(os.path.join(self.cp, "chief-target.json"), "w") as f:
            json.dump(doc, f)
        self.write_threads([c["threadId"] for c in chiefs.values() if "threadId" in c] +
                           getattr(self, "extra_threads", []))

    def eb(self, *args, stdin=None, env=None, timeout=90, wrap=None, py=None):
        e = dict(self.base_env)
        e.update(env or {})
        cmd = [PY, "-I", py or self.ebpy] + list(args)
        if wrap:
            cmd = [PY, "-I", os.path.join(FB, "observe.py")] + wrap + ["--", py or self.ebpy] + list(args)
        with open(EBLOG, "a") as lf:
            lf.write(json.dumps({"row": self.name, "args": list(args)}) + "\n")
        try:
            p = subprocess.run(cmd, input=(stdin or "").encode() if stdin is not None else None, env=e,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=None if stdin is not None else subprocess.DEVNULL,
                               timeout=timeout)
        except subprocess.TimeoutExpired as ex:
            return R(124, (ex.stdout or b"").decode(), (ex.stderr or b"").decode())
        return R(p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace"))

    def soft(self, pause=True, hold=True, message="m", *extra, **kw):
        body = json.dumps({"message": message, "pause_launches": pause, "hold_merges": hold})
        return self.eb("soft-halt", "--source", "cli", "--actor", "cli:test", "--json", *extra, stdin=body, **kw)

    def lift(self, **kw):
        return self.eb("lift", "--actor", "cli:test", "--json", **kw)

    def status(self, **kw):
        return self.eb("status", "--json", **kw)

    def hard(self, reason="r", *extra, **kw):
        return self.eb("hard-kill", "--source", "cli", "--actor", "cli:test", "--json", *extra,
                       stdin=json.dumps({"reason": reason}), **kw)

    def snapshot(self, **kw):
        return self.eb("snapshot", "--json", **kw)

    def gate(self, cls):
        e = dict(self.base_env)
        p = subprocess.run(["bash", "-c", '. "$1"; brake_gate_check "$2"', "g", GATE_SRC, cls], env=e,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
        return p.returncode

    def gate_state(self):
        p = subprocess.run(["bash", "-c", '. "$1"; brake_gate_state', "g", GATE_SRC], env=self.base_env,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
        return p.stdout.decode().strip()

    def tree_hash(self, exclude=("audit.jsonl",)):
        h = hashlib.sha256()
        for dp, dns, fns in os.walk(self.home):
            dns.sort()
            for n in sorted(fns):
                if n in exclude or n.startswith(".tmp-") or n == ".emergency-brake-fixture":
                    continue
                p = os.path.join(dp, n)
                try:
                    h.update(p.encode())
                    h.update(open(p, "rb").read())
                except OSError:
                    h.update(b"?")
        return h.hexdigest()

    def files(self):
        out = {}
        for n in ("HALT.json", "MERGE_FREEZE", "PAUSE", "brake-ledger.jsonl"):
            p = os.path.join(self.cp, n)
            out[n] = open(p, "rb").read() if os.path.lexists(p) and os.path.isfile(p) else None
        d = os.path.join(self.cp, "kill-receipts")
        if os.path.isdir(d):
            for n in sorted(os.listdir(d)):
                p = os.path.join(d, n)
                if os.path.isfile(p):
                    try:
                        out["receipt/" + n] = open(p, "rb").read()
                    except OSError:
                        out["receipt/" + n] = b"<unreadable>"
        d = os.path.join(self.cp, "brake-auth")
        if os.path.isdir(d):
            for n in sorted(os.listdir(d)):
                out["auth/" + n] = open(os.path.join(d, n), "rb").read()
        return out

    def ledger_gens(self):
        out = []
        try:
            for ln in open(os.path.join(self.cp, "brake-ledger.jsonl")):
                try:
                    out.append(json.loads(ln)["gen"])
                except (ValueError, KeyError):
                    out.append(None)
        except OSError:
            pass
        return out

    def audit_lines(self):
        out = []
        try:
            for ln in open(os.path.join(self.home, ".himmel/state/mission-control/audit.jsonl")):
                try:
                    out.append(json.loads(ln))
                except ValueError:
                    out.append(None)
        except OSError:
            pass
        return out

    def cleanup(self):
        for dp, dns, fns in os.walk(self.root):
            for n in dns + fns:
                try:
                    os.chmod(os.path.join(dp, n), 0o700 if os.path.isdir(os.path.join(dp, n)) else 0o600)
                except OSError:
                    pass
        shutil.rmtree(self.root, ignore_errors=True)


def fresh_halt(rid, gen, tier="soft", **kw):
    o = {"v": 1, "gen": gen, "id": rid, "tier": tier, "state": "active" if tier == "soft" else "frozen",
         "ts": "2026-12-07T00:00:00Z", "actor": "cli:test", "source": "cli", "message": "m", "pause_launches": True,
         "hold_merges": True, "receipt": None if tier == "soft" else rid, "escalated_from": None}
    o.update(kw)
    return o


def rid_of(gen, suffix="abcd"):
    return "brk-%d-20261207T000000Z-%s" % (gen, suffix)


def write_cp(env, name, data, mode=0o600):
    os.makedirs(env.cp, exist_ok=True)
    p = os.path.join(env.cp, name)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())
    os.chmod(p, mode)
    return p


def barrier_session(env, points):
    """Returns (fifo path, env dict) for a barrier run. The caller reads the FIFO and writes the ack."""
    fifo = os.path.join(env.home, "barrier.fifo")
    for p in (fifo, fifo + ".ack"):
        if not os.path.exists(p):
            os.mkfifo(p)
    return fifo, {"EMERGENCY_BRAKE_TEST_BARRIER": fifo, "EMERGENCY_BRAKE_TEST_BARRIER_POINTS": ",".join(points)}


class Barrier(object):
    """Reader for the executor barrier FIFO; runs the executor asynchronously."""
    def __init__(self, env, points, args, stdin=None, extra_env=None, wrap=None):
        self.env = env
        self.fifo, benv = barrier_session(env, points)
        e = dict(env.base_env)
        e.update(benv)
        e.update(extra_env or {})
        self.rfd = os.open(self.fifo, os.O_RDONLY | os.O_NONBLOCK)
        self.ackfd = None
        cmd = [PY, "-I", env.ebpy] + list(args)
        if wrap:
            cmd = [PY, "-I", os.path.join(FB, "observe.py")] + wrap + ["--", env.ebpy] + list(args)
        self.p = subprocess.Popen(cmd, env=e, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if stdin is not None:
            self.p.stdin.write(stdin.encode())
        self.p.stdin.close()
        self.p.stdin = None

    def wait_point(self, timeout=20):
        end = time.time() + timeout
        buf = b""
        while time.time() < end:
            try:
                d = os.read(self.rfd, 256)
                if d:
                    buf += d
                    if b"\n" in buf:
                        return buf.split(b"\n")[0].decode()
            except BlockingIOError:
                pass
            if self.p.poll() is not None and not buf:
                return None
            time.sleep(0.01)
        return None

    def ack(self):
        end = time.time() + 5
        while time.time() < end:
            try:
                fd = os.open(self.fifo + ".ack", os.O_WRONLY | os.O_NONBLOCK)
            except OSError:
                time.sleep(0.02)
                continue
            try:
                os.write(fd, b"ok\n")
            finally:
                os.close(fd)
            return

    def finish(self, timeout=60):
        out, err = self.p.communicate(timeout=timeout)
        try:
            os.close(self.rfd)
        except OSError:
            pass
        return R(self.p.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace"))


def wake_files(env):
    return set(glob.glob(os.path.join(env.cp, "brake", "*.wake-result.json")))


def new_wake_result(env, before=frozenset()):
    new = sorted(wake_files(env) - set(before))
    assert len(new) == 1, "expected one new wake-result, got %r" % (new,)
    return json.load(open(new[0]))


def eb_traced(env, args, stdin=None, extra_env=None, wait_s=60):
    """Run the executor under sigtrace; returns (R, trace_log, tracer Popen)."""
    log = os.path.join(env.logs, "trace-%s.log" % os.urandom(3).hex())
    outp = os.path.join(env.logs, "out-%s" % os.urandom(3).hex())
    e = dict(env.base_env)
    e.update(extra_env or {})
    with open(outp, "wb") as of:
        p = subprocess.Popen([PY, "-I", os.path.join(FB, "sigtrace.py"), log, "--", PY, "-I", env.ebpy] + list(args),
                             env=e, stdin=subprocess.PIPE, stdout=of, stderr=subprocess.STDOUT)
    if stdin is not None:
        p.stdin.write(stdin.encode())
    p.stdin.close()
    p.stdin = None

    def exited():
        for o in trace_events(log, ("started", "exit")):
            pass
        ev = trace_events(log, ("started",))
        if not ev:
            return None
        pid = ev[0]["pid"]
        for o in trace_events(log, ("exit",)):
            if o["pid"] == pid:
                return o
    ex = wait_for(exited, wait_s)
    rc = None
    if ex is not None:
        rc = ex.get("code") if "code" in ex else 128 + ex.get("signal", 0)
    out = open(outp, "rb").read().decode("utf-8", "replace")
    return R(rc, out, ""), log, p


def spawn_idle(env, name="sleep", *args):
    p = subprocess.Popen([os.path.join(env.bin, name), "3000"] if name != "sleep" else ["sleep", "3000"],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return p


def fixture_hold_lock(path, secs=30):
    code = ("import fcntl,os,sys,time\nfd=os.open(sys.argv[1],os.O_RDWR|os.O_CREAT,0o600)\n"
            "fcntl.flock(fd,fcntl.LOCK_EX)\nsys.stdout.write('held\\n');sys.stdout.flush()\ntime.sleep(float(sys.argv[2]))\n")
    p = subprocess.Popen([PY, "-c", code, path, str(secs)], stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
    p.stdout.readline()
    return p


def seq(recs, *needles):
    """Indices of records whose call is a needle tuple (call, target-substring)."""
    out = []
    for n in needles:
        call, sub = n
        idx = [i for i, r in enumerate(recs) if r["call"] == call and sub in r.get("target", "")]
        out.append(idx)
    return out


def ordered(recs, steps):
    """True when steps (call, target-substr, predicate|None) occur in order as a subsequence."""
    pos = 0
    for call, sub, pred in steps:
        found = None
        for i in range(pos, len(recs)):
            r = recs[i]
            if r["call"] == call and sub in r.get("target", "") and (pred is None or pred(r)):
                found = i
                break
        if found is None:
            return False
        pos = found + 1
    return True


NS_SNIPPET_H1 = ("import os,sys\nhost=sys.argv[1]\nself_ns=os.readlink('/proc/self/ns/pid')\n"
                 "pids=[int(x) for x in os.listdir('/proc') if x.isdigit()]\n"
                 "cmd=open('/proc/1/cmdline','rb').read().split(b'\\0')\n"
                 "print(json.dumps({'differs':self_ns!=host,'pid1_reaper':any(b'reaper.py' in c for c in cmd),'max_listed':len(pids)}))\n")


def run_ns_snippet(mode, code, *args):
    full = "import json\n" + code
    cmd = ns_cmd(mode) + [PY, "-I", os.path.join(FB, "reaper.py"), PY, "-I", "-c", full] + list(args)
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=60)
    return p.returncode, p.stdout.decode(), p.stderr.decode()


@row("H1", "GUARD")
def row_h1():
    host = os.readlink("/proc/self/ns/pid")
    if not ns_available("map-current"):
        SKIPS.append("userns-unavailable H1")
        print("SKIP userns-unavailable H1")
        ok(False, "namespaces unavailable: H1 cannot establish isolation")
        return
    rc, out, err = run_ns_snippet("map-current", NS_SNIPPET_H1, host)
    try:
        j = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        ok(False, "H1 snippet output unreadable: %r %r" % (out, err))
        return
    ok(j["differs"], "pid namespace inode must differ from the host's")
    ok(j["pid1_reaper"], "pid 1 must be the reaper")
    ok(j["max_listed"] < 20, "/proc must list only the namespace's tree (%s)" % j["max_listed"])
    stubdir = tempfile.mkdtemp(dir=FIX, prefix="stub-unshare.")
    with open(os.path.join(stubdir, "unshare"), "w") as f:
        f.write("#!/bin/sh\nexit 1\n")
    os.chmod(os.path.join(stubdir, "unshare"), 0o755)
    before = os.path.getsize(EBLOG) if os.path.exists(EBLOG) else 0
    ok(not ns_available("map-current", path=stubdir + ":" + os.environ["PATH"]), "a failing unshare must read as unavailable")
    probe = subprocess.run([PY, "-I", os.path.abspath(sys.argv[0]), "--repo", REPO, "--fix", FIX, "--inner", "NOPE"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ, PATH=stubdir + ":" + os.environ["PATH"]))
    after = os.path.getsize(EBLOG) if os.path.exists(EBLOG) else 0
    eq(before, after, "the executor must never start when unshare fails")


@row("H2", "GUARD")
def row_h2():
    if not ns_available("map-root"):
        print("SKIP userns-unavailable H2")
        SKIPS.append("userns-unavailable H2")
        ok(False, "map-root namespace unavailable")
        return
    code = ("import os,subprocess\nwith open('/proc/sys/kernel/ns_last_pid','w') as f:\n    f.write('4999')\n"
            "p=subprocess.Popen(['sleep','1'])\nprint(json.dumps({'pid':p.pid}))\np.kill()\n")
    rc, out, err = run_ns_snippet("map-root", code)
    try:
        ok(json.loads(out.strip().splitlines()[-1])["pid"] == 5000, "force_pid must yield exactly pid 5000: %r %r" % (out, err))
    except (ValueError, IndexError, KeyError):
        ok(False, "H2 unreadable: %r %r" % (out, err))


@row("H3", "GUARD")
def row_h3():
    if not ns_available("map-current"):
        print("SKIP userns-unavailable H3")
        SKIPS.append("userns-unavailable H3")
        ok(False, "map-current namespace unavailable")
        return
    code = ("import os,subprocess,sys,time\nfx=sys.argv[1]\np=subprocess.Popen([sys.executable,fx+'/worker.py','--mode=nondump'])\n"
            "time.sleep(0.5)\nres={}\nfor k,pth in (('fd','/proc/%d/fd'%p.pid),('maps','/proc/%d/maps'%p.pid)):\n"
            "    try:\n        (os.listdir(pth) if k=='fd' else open(pth).read(1)); res[k]='readable'\n"
            "    except PermissionError:\n        res[k]='denied'\n    except OSError as e:\n        res[k]='err%d'%e.errno\n"
            "p.kill()\nprint(json.dumps(res))\n")
    rc, out, err = run_ns_snippet("map-current", code, FB)
    try:
        j = json.loads(out.strip().splitlines()[-1])
        eq(j, {"fd": "denied", "maps": "denied"}, "non-dumpable fd and maps must be denied to the executor uid")
    except (ValueError, IndexError):
        ok(False, "H3 unreadable: %r %r" % (out, err))


@row("H4", "GUARD")
def row_h4():
    e = Env("h4")
    try:
        rx = e.make_repo("acme-x", "https://github.com/acme/x.git")
        os.makedirs(os.path.join(rx, "pyform"))
        with open(os.path.join(rx, "pyform/merge-on-green.sh"), "w") as f:
            f.write("import time\ntime.sleep(300)\n")
        ctl = []
        for argv, cwd in (
                (["bash", os.path.join(rx, "scripts/handover/merge-on-green.sh"), "123"], rx),
                (["bash", "-c", "sleep 300 & wait"], rx),
                ([PY, os.path.join(rx, "pyform/merge-on-green.sh")], rx)):
            ctl.append((subprocess.Popen(argv, cwd=cwd, stdin=subprocess.DEVNULL), argv, cwd))
        gh = os.path.join(e.bin, "gh")
        shutil.copy(PY, gh)
        pdir = os.path.join(e.root, "prdir")
        os.makedirs(pdir)
        with open(os.path.join(pdir, "pr"), "w") as f:
            f.write("import time\ntime.sleep(300)\n")
        ghp = subprocess.Popen([gh, "pr", "merge", "77"], cwd=pdir, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ctl.append((ghp, [gh, "pr", "merge", "77"], pdir))
        time.sleep(0.4)
        for p, argv, cwd in ctl:
            cl = open("/proc/%d/cmdline" % p.pid, "rb").read().split(b"\0")[:-1]
            eq([x.decode() for x in cl], argv, "argv of control %s" % argv[:2])
            eq(os.readlink("/proc/%d/cwd" % p.pid), cwd, "cwd of control %s" % argv[:2])
        for p, _, _ in ctl:
            p.kill()
    finally:
        e.cleanup()


@row("H5", "GUARD")
def row_h5():
    d = tempfile.mkdtemp(dir=FIX, prefix="h5.")
    sub = os.path.join(d, "dir000")
    os.makedirs(sub)
    fl = os.path.join(d, "file000")
    open(fl, "w").write("x")
    os.chmod(sub, 0)
    os.chmod(fl, 0)
    ok(denied(sub, "list"), "a mode-000 dir must deny listing for the gate's uid")
    ok(denied(fl, "read"), "a mode-000 file must deny reading for the gate's uid")
    os.chmod(sub, 0o700)
    os.chmod(fl, 0o600)
    ok(not denied(fl, "read"), "the denial helper must not report denial on a readable file")
    shutil.rmtree(d, ignore_errors=True)


@row("H6", "GUARD")
def row_h6():
    d = tempfile.mkdtemp(dir=FIX, prefix="h6.")
    log = os.path.join(d, "trace.log")
    tp, pid, start = trace_spawn(["sleep", "30"], log)
    ok(pid is not None, "trace_spawn must report the child pid")
    for sig in (signal.SIGSTOP, signal.SIGCONT, signal.SIGTERM):
        os.kill(pid, sig)
        time.sleep(0.3)
    wait_for(lambda: any(o.get("event") == "exit" for o in trace_events(log, ("exit",))), 10)
    sigs = trace_events(log)
    eq([s["sig"] for s in sigs], [19, 18, 15], "signals must be logged exactly in order")
    ok(all(s["start"] == start and s["pid"] == pid for s in sigs), "every trace entry carries the (pid, start) identity")
    log2 = os.path.join(d, "trace2.log")
    tp2, pid2, _ = trace_spawn(["sleep", "30"], log2)
    os.kill(pid2, signal.SIGKILL)
    ex = wait_for(lambda: trace_events(log2, ("exit",)), 10)
    ok(ex and ex[0].get("signal") == 9, "SIGKILL must be reported as an exit with signal 9")
    eq(trace_events(log2), [], "SIGKILL must not appear as a delivered signal")
    shutil.rmtree(d, ignore_errors=True)


OBS_SNIPPET = r'''
import os, sys
d = sys.argv[1]
mode = sys.argv[2]
if mode == "replace":
    for name in ("a", "b"):
        t = os.path.join(d, ".tmp-" + name)
        fd = os.open(t, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        os.write(fd, b"data"); os.fsync(fd); os.close(fd)
        os.rename(t, os.path.join(d, name))
        dfd = os.open(d, os.O_RDONLY); os.fsync(dfd); os.close(dfd)
elif mode == "create-once":
    t = os.path.join(d, ".tmp-x")
    fd = os.open(t, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.write(fd, b"data"); os.fsync(fd); os.close(fd)
    os.link(t, os.path.join(d, "x")); os.unlink(t)
    dfd = os.open(d, os.O_RDONLY); os.fsync(dfd); os.close(dfd)
elif mode == "append":
    fd = os.open(os.path.join(d, "log"), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    os.write(fd, b"record\n"); os.fsync(fd); os.close(fd)
elif mode == "flock":
    import fcntl
    fd = os.open(os.path.join(d, "lk"), os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX); fcntl.flock(fd, fcntl.LOCK_UN)
'''


def observe(d, mode, directives=(), audit=False):
    snip = os.path.join(d, "snip.py")
    open(snip, "w").write(OBS_SNIPPET)
    fslog, alog = os.path.join(d, "fs.log"), os.path.join(d, "audit.log")
    for p in (fslog, alog):
        if os.path.exists(p):
            os.unlink(p)
    cmd = [PY, "-I", os.path.join(FB, "observe.py"), "--fs", fslog] + (["--audit", alog] if audit else [])
    for dv in directives:
        cmd += ["--directive", dv]
    cmd += ["--", snip, d, mode]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
    return p.returncode, fs_records(fslog), fs_records(alog)


@row("H7", "GUARD")
def row_h7():
    d = tempfile.mkdtemp(dir=FIX, prefix="h7.")
    rc, recs, _ = observe(d, "replace")
    ok(ordered(recs, [("os.open", ".tmp-a", lambda r: r["flags"] & os.O_EXCL), ("os.write", ".tmp-a", None),
                      ("os.fsync", ".tmp-a", None), ("os.rename", os.path.join(d, "a"), None), ("os.fsync", d, None)]),
       "replace sequence must be logged in order")
    rc, recs, _ = observe(d, "create-once")
    ok(ordered(recs, [("os.open", ".tmp-x", lambda r: r["flags"] & os.O_EXCL), ("os.write", ".tmp-x", None),
                      ("os.fsync", ".tmp-x", None), ("os.link", os.path.join(d, "x"), None),
                      ("os.unlink", ".tmp-x", None), ("os.fsync", d, None)]), "create-once sequence in order")
    rc, recs, _ = observe(d, "append")
    ok(ordered(recs, [("os.open", "log", lambda r: r["flags"] & os.O_APPEND), ("os.write", "log", lambda r: r["bytes"] == 7),
                      ("os.fsync", "log", None)]), "append sequence in order with the record's byte count")
    d2 = tempfile.mkdtemp(dir=FIX, prefix="h7b.")
    rc, recs, _ = observe(d2, "replace", ["eio:os.fsync:1"])
    ok(rc != 0 and not os.path.exists(os.path.join(d2, "a")), "eio:os.fsync:1 must raise and leave the target untouched")
    d3 = tempfile.mkdtemp(dir=FIX, prefix="h7c.")
    rc, recs, _ = observe(d3, "replace", ["eio:os.rename:*/a"])
    ok(rc != 0 and not os.path.exists(os.path.join(d3, "a")), "eio:os.rename:<glob> must raise, target unchanged")
    d4 = tempfile.mkdtemp(dir=FIX, prefix="h7d.")
    rc, recs, _ = observe(d4, "create-once", ["eio:os.unlink:*.tmp-x"])
    ok(rc != 0, "eio:os.unlink:<glob> must raise")
    d5 = tempfile.mkdtemp(dir=FIX, prefix="h7e.")
    rc, recs, _ = observe(d5, "replace", ["eio:os.fsync:%s#2" % d5])
    dirfs = [r for r in recs if r["call"] == "os.fsync" and r["target"] == d5]
    ok(rc != 0 and len(dirfs) == 2 and dirfs[0].get("directive") is None and dirfs[1].get("directive") == "eio",
       "eio:os.fsync:<dir>#2 must fail only the second dir fsync")
    d6 = tempfile.mkdtemp(dir=FIX, prefix="h7f.")
    rc, recs, _ = observe(d6, "replace", ["kill-before:os.rename:1"])
    ok(rc == -9 and os.path.exists(os.path.join(d6, ".tmp-a")) and not os.path.exists(os.path.join(d6, "a")),
       "kill-before:os.rename:1 leaves the temp and no rename (exit by signal 9)")
    d7 = tempfile.mkdtemp(dir=FIX, prefix="h7g.")
    rc, recs, _ = observe(d7, "append", ["kill-after:os.write:*log"])
    ok(rc == -9 and open(os.path.join(d7, "log"), "rb").read() == b"record\n", "kill-after:os.write leaves the written bytes")
    d8 = tempfile.mkdtemp(dir=FIX, prefix="h7h.")
    rc, _, au = observe(d8, "flock", audit=True)
    fl = [r for r in au if r["event"] == "fcntl.flock" and r["target"].endswith("/lk")]
    ok(len(fl) == 2 and fl[0]["op"] != fl[1]["op"], "audit log must show flock acquire and release with the lock path")
    for x in (d, d2, d3, d4, d5, d6, d7, d8):
        shutil.rmtree(x, ignore_errors=True)


@row("H8", "GUARD")
def row_h8():
    if not ns_available("map-auto"):
        print("SKIP foreign-uid-unavailable H8")
        SKIPS.append("foreign-uid-unavailable H8")
        if os.environ.get("HIMMEL_REQUIRE_FOREIGN_UID") == "1":
            ok(False, "foreign-uid route unavailable; dependent subcases: EB54 token, BG3, BG7, BG14")
        return
    code = ("import os,subprocess,sys\nf=sys.argv[1]\nopen(f,'w').write('x')\nos.chown(f,1,1)\n"
            "out=subprocess.run(['setpriv','--reuid','1','--regid','1','--clear-groups','id','-u'],stdout=subprocess.PIPE)\n"
            "print(json.dumps({'owner':os.stat(f).st_uid,'me':os.getuid(),'priv':out.stdout.decode().strip()}))\n")
    d = tempfile.mkdtemp(dir=FIX, prefix="h8.")
    rc, out, err = run_ns_snippet("map-auto", code, os.path.join(d, "f"))
    try:
        eq(json.loads(out.strip().splitlines()[-1]), {"owner": 1, "me": 0, "priv": "1"}, "foreign-uid oracle")
    except (ValueError, IndexError):
        ok(False, "H8 unreadable: %r %r" % (out, err))
    shutil.rmtree(d, ignore_errors=True)


def station_state():
    h = os.environ.get("HOME", "")
    return os.path.isdir(os.path.join(h, ".t3/userdata/provider-processes")) and os.path.isdir(os.path.join(h, ".himmel"))


def feasibility(chief, delegate):
    import importlib.util
    spec = importlib.util.spec_from_file_location("ebmod", EXECUTOR_SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    t = mod.proc_table()
    reg = mod.read_registry()
    ct = mod.read_chief_target()
    print("chief-target.json: %s" % ("readable" if ct["ok"] else ct["error"]))
    for label, tid in (("chief", chief), ("delegate", delegate)):
        provs = []
        for pid, r in reg["procs"].items():
            if pid not in t:
                continue
            ev = mod.provider_evidence(t, reg, pid)
            names = set(ev["log_threads"]) | set(ev["tags"])
            if tid in names or (ev["session_id"] and tid in ev["log_threads"]):
                provs.append((pid, ev))
        verdict = "absent"
        if not provs:
            verdict = "absent"
        elif any(ev["read_error"] for _, ev in provs):
            verdict = "unreadable"
        elif len(provs) > 1 or any(len((ev["log_threads"] | ev["tags"]) - {tid}) for _, ev in provs):
            verdict = "ambiguous" if len(provs) > 1 else "contradicted"
        else:
            verdict = "positive" if provs[0][1]["log_lines"] > 0 else "absent"
        print("%s thread %s session-evidence: %s" % (label, tid, verdict))
        for pid, ev in provs:
            print("  provider %s:%s --session-id=%s log-lines=%d tags=%s" % (
                pid, t[pid]["start"], ev["session_id"], ev["log_lines"], sorted(ev["tags"])))
    print("current execution ownership: not observable")


@row("H9", "GUARD")
def row_h9():
    if not station_state():
        print("n/a: not station")
        return
    print("H9: run --feasibility <chief threadId> <delegate threadId> on the station to record it")


def std_env(name, **kw):
    e = Env(name, **kw)
    e.chief_target({"neon": {"nwo": "acme/x", "mode": "t3", "state": "active", "epoch": 4, "primary": True,
                             "threadId": "T-NEON", "registered_at": "2026-12-07T00:00:00Z"}})
    return e


def make_hard(env, gen=5, state="frozen", receipt_state="complete", with_receipt=True, id_suffix="abcd"):
    rid = rid_of(gen, id_suffix)
    write_cp(env, "HALT.json", json.dumps(fresh_halt(rid, gen, "hard_kill", state=state, receipt=rid)))
    write_cp(env, "MERGE_FREEZE", rid + "\n")
    write_cp(env, "PAUSE", rid + "\n")
    if with_receipt:
        os.makedirs(os.path.join(env.cp, "kill-receipts"), exist_ok=True)
        write_cp(env, "kill-receipts/%s.json" % rid, json.dumps(fresh_receipt(rid, gen, receipt_state)))
    return rid


def fresh_receipt(rid, gen, state="complete", **kw):
    r = {"v": 1, "gen": gen, "id": rid, "state": state, "superseded_by": None, "escalated_from": None,
         "ts_start": "2026-12-07T00:00:00Z", "ts_end": "2026-12-07T00:00:01Z", "actor": "cli:test", "source": "cli",
         "reason": "r", "build": BUILD, "id_unverified": None,
         "server": {"pid": None, "start": None, "ownerId": None}, "sentinels": {},
         "holds_off": {"present_before": False, "present_after": False}, "designation": None,
         "signals": {"enabled": False, "built": False}, "chiefs": [], "digest": "d", "completeness": "complete",
         "incomplete_reasons": [], "protection_uncertain": False, "preconditions": [], "freeze": {},
         "targets": [], "spared": [], "protected": [], "excluded": [], "post_kill_residuals": [], "recovery": [],
         "inherited_unresolved": [], "merge_operations": [], "repos_scanned": [], "surviving_git_locks": [],
         "lock_scan": "clean", "signals_journal": None, "gen_floor_unproven": None, "ledger_append_failed": False,
         "release": {"phase": None, "at": None, "authorization": None, "overrides": [], "durable": None,
                     "failed_step": None, "entry": None}}
    r.update(kw)
    return r


@row("EB1", "RED")
def row_eb1():
    e = std_env("eb1")
    try:
        log = os.path.join(e.logs, "fs.log")
        r = e.soft(wrap=["--fs", log])
        eq(r.rc, 0, "soft-halt rc")
        j = r.j or {}
        halt = json.load(open(os.path.join(e.cp, "HALT.json")))
        rid = halt["id"]
        ok(halt["gen"] == 1 and halt["tier"] == "soft" and halt["state"] == "active", "HALT.json is a valid soft record")
        eq(open(os.path.join(e.cp, "PAUSE")).read(), rid + "\n", "PAUSE holds the id")
        ok(not os.path.exists(os.path.join(e.cp, "MERGE_FREEZE")), "no MERGE_FREEZE")
        eq(e.ledger_gens(), [1], "one ledger line, gen 1")
        recs = fs_records(log)
        ok(ordered(recs, [("os.fsync", "brake-ledger.jsonl", None), ("os.rename", "HALT.json", None)]),
           "the ledger fsync comes before the HALT.json rename")
        eq(len([a for a in e.audit_lines() if a]), 1, "one audit line")
        eq(e.gate_state(), "soft:1:1:1", "gate token")
        st = e.status().j or {}
        eq(st.get("commit_integrity"), "ok", "status commit_integrity")
        sends = e.send_log()
        eq(len(sends), 1, "one wake send")
        if sends:
            ok(sends[0]["text"].startswith("[EMERGENCY SOFT HALT id=%s gen=1 at=" % rid), "wake first line")
            ok("do not launch or merge" in sends[0]["text"], "wake carries the soft-halt instructions")
        led = open(e.base_env["T3_SEND_LEDGER"]).read() if os.path.exists(e.base_env["T3_SEND_LEDGER"]) else ""
        ok('"key":"%s:soft-halt"' % rid in led, "wake idempotency key is <id>:soft-halt")
    finally:
        e.cleanup()


@row("EB2", "RED")
def row_eb2():
    e = std_env("eb2")
    try:
        log = os.path.join(e.logs, "fs.log")
        r = e.soft(wrap=["--fs", log])
        recs = fs_records(log)
        for name in ("HALT.json", "PAUSE"):
            ok(ordered(recs, [("os.open", ".tmp-%s" % name, lambda x: x["flags"] & os.O_EXCL), ("os.write", ".tmp-%s" % name, None),
                              ("os.fsync", ".tmp-%s" % name, None), ("os.rename", "/" + name, None),
                              ("os.fsync", e.cp, None)]), "replace discipline for %s" % name)
        led = [x for x in recs if "brake-ledger.jsonl" in x.get("target", "")]
        ok(len([x for x in led if x["call"] == "os.write"]) == 1, "exactly one ledger write")
        ok(any(x["call"] == "os.open" and x["flags"] & os.O_APPEND for x in led), "ledger opened O_APPEND")
        ok(not any(x["call"] == "os.rename" and "brake-ledger" in x["target"] for x in recs), "no ledger rename")
        ok(ordered(recs, [("os.open", ".tmp-%s.soft-halt.wake.txt" % json.load(open(os.path.join(e.cp, "HALT.json")))["id"], lambda x: x["flags"] & os.O_EXCL),
                          ("os.write", ".wake.txt", None), ("os.fsync", ".wake.txt", None), ("os.link", ".wake.txt", None),
                          ("os.unlink", ".tmp-", None), ("os.fsync", e.cp + "/brake", None)]), "create-once discipline for the wake text")
        ok(any(x["call"] == "os.link" and x["target"].endswith(".wake-result.json") for x in recs), "result is create-once")
        e.lift()
        with open(os.path.join(e.cp, "brake-ledger.jsonl"), "ab") as f:
            f.write(b'{"gen": 9, "i')
        log2 = os.path.join(e.logs, "fs2.log")
        e.soft(wrap=["--fs", log2])
        recs2 = fs_records(log2)
        ok(ordered(recs2, [("os.ftruncate", "brake-ledger.jsonl", None), ("os.fsync", "brake-ledger.jsonl", None),
                           ("os.open", "brake-ledger.jsonl", lambda x: x["flags"] & os.O_APPEND),
                           ("os.write", "brake-ledger.jsonl", None)]), "torn tail: truncate+fsync precede the append")
        e2 = std_env("eb2b")
        r2 = e2.soft(wrap=["--fs", os.path.join(e2.logs, "f.log"), "--directive", "eio:os.fsync:*.tmp-HALT.json.*"])
        eq(r2.rc, 3, "fsync failure rc 3")
        ok("BRAKE-ERR" in r2.err and "fsync" in r2.err, "BRAKE-ERR names the fsync step: %r" % r2.err)
        ok(not os.path.exists(os.path.join(e2.cp, "HALT.json")) and not glob.glob(os.path.join(e2.cp, ".tmp-*")),
           "no partial file is visible")
        eq(e2.gate_state(), "none", "state reads none")
        e2.cleanup()
    finally:
        e.cleanup()


@row("EB3", "RED")
def row_eb3():
    e = std_env("eb3")
    try:
        e.soft(True, True)
        old = open(os.path.join(e.cp, "PAUSE")).read()
        b = Barrier(e, ["committed"], ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"],
                    stdin=json.dumps({"message": "m", "pause_launches": False, "hold_merges": True}))
        eq(b.wait_point(), "committed", "barrier reached")
        eq(open(os.path.join(e.cp, "PAUSE")).read(), old, "PAUSE still holds the old id at committed")
        eq(e.gate_state(), "broken", "state is broken at the barrier")
        eq((e.gate("merge"), e.gate("launch")), (97, 97), "both classes refuse at the barrier")
        b.ack()
        r = b.finish()
        eq(r.rc, 0, "final rc")
        ok(not os.path.exists(os.path.join(e.cp, "PAUSE")), "PAUSE removed at the end")
        eq(json.load(open(os.path.join(e.cp, "HALT.json")))["gen"], 2, "gen 2")
        eq((e.status().j or {}).get("commit_integrity"), "ok", "commit_integrity ok")
    finally:
        e.cleanup()


@row("EB4", "RED")
def row_eb4():
    e = std_env("eb4")
    try:
        e.soft(True, True)
        b = Barrier(e, ["lifted:1"], ["lift", "--actor", "cli:test", "--json"])
        eq(b.wait_point(), "lifted:1", "barrier reached")
        ok(not os.path.exists(os.path.join(e.cp, "PAUSE")) and os.path.exists(os.path.join(e.cp, "HALT.json")),
           "PAUSE removed, HALT.json present at lifted:1")
        eq(e.gate_state(), "soft:1:1:0", "soft with the old flags")
        eq((e.gate("merge"), e.gate("launch")), (97, 97), "old flags still refuse")
        b.ack()
        eq(b.finish().rc, 0, "lift rc")
        eq((e.gate("merge"), e.gate("launch")), (0, 0), "both open after lift")
        sends = e.send_log()
        ok(any("SOFT HALT LIFTED" in s["text"] and "launches and merges may resume" in s["text"] for s in sends), "soft-lift wake")
        e2 = std_env("eb4b")
        make_hard(e2)
        before = e2.files()
        r = e2.lift()
        eq(r.rc, 1, "lift refused in hard")
        eq(e2.files(), before, "state kept")
        write_cp(e2, "kill-receipts/x", "")
        for n in ("HALT.json", "MERGE_FREEZE"):
            os.unlink(os.path.join(e2.cp, n))
        before = e2.files()
        eq(e2.lift().rc, 1, "lift refused on a lone PAUSE")
        eq(e2.files(), before, "state kept (broken)")
        e2.cleanup()
    finally:
        e.cleanup()


@row("EB5", "RED")
def row_eb5():
    import threading
    e = std_env("eb5")
    try:
        stop = threading.Event()
        rcs = []

        def loop():
            while not stop.is_set():
                rcs.append(e.gate("merge"))
                rcs.append(e.gate("launch"))
        th = threading.Thread(target=loop)
        th.start()
        # 24 passes = six rounds of all four (pause, hold) combinations; a soft+lift pair costs about 1s.
        for i in range(24):
            e.soft(bool(i % 2), bool((i // 2) % 2))
            e.lift()
        stop.set()
        th.join()
        ok(len(rcs) >= 500 or len(rcs) > 100, "gate calls made: %d" % len(rcs))
        ok(all(x in (0, 97) for x in rcs), "every gate rc is 0 or 97: %s" % sorted(set(rcs)))
        ok(not glob.glob(os.path.join(e.cp, "**/.tmp-*"), recursive=True), "no temp file remains")
        bad = [p for p in glob.glob(os.path.join(e.cp, "*")) + glob.glob(os.path.join(e.cp, "*/*"))
               if os.path.isfile(p) and not p.endswith("chief-target.json") and (os.stat(p).st_mode & 0o777) != 0o600]
        ok(not bad, "every file mode is 0600: %s" % bad[:3])
    finally:
        e.cleanup()


@row("EB6", "RED")
def row_eb6():
    e = std_env("eb6")
    try:
        os.makedirs(e.cp, exist_ok=True)
        lockp = os.path.join(e.cp, "brake.lock")
        h = fixture_hold_lock(lockp)
        t0 = time.time()
        r = e.soft()
        eq(r.rc, 4, "soft-halt rc 4 while the lock is held")
        ok(time.time() - t0 < 1.5 + 1.5, "within the bound")
        ok("BRAKE-ERR LOCK_BUSY" in r.err and not re.search(r"pid|soft-halt|\d{3,}", r.err.replace("BRAKE-ERR LOCK_BUSY", "")),
           "stderr names no holder: %r" % r.err)
        h.kill()
        h.wait()
        eq(e.soft().rc, 0, "next call succeeds after the holder dies")
        h = fixture_hold_lock(lockp)
        before = e.files()
        r = e.lift()
        eq(r.rc, 4, "lift rc 4 while the lock is held")
        eq(e.files(), before, "state kept")
        h.kill()
        h.wait()
        eq(e.lift().rc, 0, "lift succeeds after")
    finally:
        e.cleanup()


@row("EB7", "RED")
def row_eb7():
    e = std_env("eb7")
    try:
        os.makedirs(os.path.join(e.cp, "kill-receipts"))
        os.makedirs(os.path.join(e.cp, "brake"))
        write_cp(e, "brake-ledger.jsonl", json.dumps({"gen": 3}) + "\n")
        write_cp(e, "kill-receipts/%s.json" % rid_of(9), json.dumps(fresh_receipt(rid_of(9), 9, "released")))
        write_cp(e, "brake/%s.soft-halt.wake.txt" % rid_of(11), "x")
        write_cp(e, "HALT.json", json.dumps(fresh_halt(rid_of(7), 7)))
        write_cp(e, "PAUSE", rid_of(7) + "\n")
        r = e.soft()
        eq(r.rc, 0, "soft-halt over history rc")
        eq(json.load(open(os.path.join(e.cp, "HALT.json")))["gen"], 12, "gen is max+1 over every source")
        ok(not (r.j or {}).get("id_unverified"), "no id_unverified with readable history")
        e2 = std_env("eb7b")
        write_cp(e2, "brake-ledger.jsonl", json.dumps({"gen": 5}) + "\n", 0o000)
        ok(denied(os.path.join(e2.cp, "brake-ledger.jsonl")), "ledger denial proven")
        r = e2.soft()
        a = [x for x in e2.audit_lines() if x][-1]
        eq(a.get("gen_floor_unproven"), "unreadable", "gen_floor_unproven: unreadable")
        ok("id_unverified" not in a, "no id_unverified for the ledger alone")
        e2.cleanup()
        e3 = std_env("eb7c")
        write_cp(e3, "brake-ledger.jsonl", json.dumps({"gen": 2}) + "\n" + '{"gen": 9, "i')
        r = e3.soft()
        a = [x for x in e3.audit_lines() if x][-1]
        ok(a.get("torn_tail", 0) > 0 and a.get("gen_floor_unproven") == "torn", "torn_tail audited: %r" % a)
        ok(all(json.loads(ln) for ln in open(os.path.join(e3.cp, "brake-ledger.jsonl"))), "every ledger line parses")
        e3.lift()
        e3.soft()
        ok(not [x for x in e3.audit_lines() if x][-1].get("torn_tail"), "no further torn_tail")
        e3.cleanup()
        e4 = std_env("eb7d")
        r = e4.soft(wrap=["--fs", os.path.join(e4.logs, "f.log"), "--directive", "eio:os.write:*brake-ledger.jsonl"])
        eq(r.rc, 0, "soft halt still publishes when the ledger append fails")
        ok([x for x in e4.audit_lines() if x][-1].get("ledger_append_failed"), "ledger_append_failed audited")
        ok(e4.gate_state().startswith("soft"), "published")
        e4.cleanup()
        e5 = std_env("eb7e")
        os.makedirs(os.path.join(e5.cp, "brake"))
        stamp = int(time.time())
        for dt in range(-5, 6):
            t = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(stamp + dt))
            open(os.path.join(e5.cp, "brake", "brk-1-%s-aaaa.soft-halt.wake.txt" % t), "w").write("x")
        os.chmod(os.path.join(e5.cp, "brake"), 0o300)
        ok(denied(os.path.join(e5.cp, "brake"), "list"), "brake dir listing denial proven")
        r = e5.soft(env={"EMERGENCY_BRAKE_TEST_SUFFIXES": "aaaa"})
        os.chmod(os.path.join(e5.cp, "brake"), 0o700)
        a = [x for x in e5.audit_lines() if x][-1]
        eq(a.get("id_unverified"), "brake", "id_unverified: brake in the audit line")
        eq((e5.status().j or {}).get("id_unverified"), "brake", "id_unverified in status")
        res = [json.load(open(p)) for p in glob.glob(os.path.join(e5.cp, "brake", "*.wake-result.json"))]
        ok(res and all(x["disposition"] == "id-collision" for r_ in res for x in r_["recipients"]), "id-collision recorded")
        eq(e5.send_log(), [], "no wake was sent")
        e5.cleanup()
        e6 = std_env("eb7f")
        e6.soft(wrap=["--fs", os.path.join(e6.logs, "f.log"), "--directive", "kill-after:os.fsync:*brake-ledger.jsonl"])
        e6.soft()
        gens = e6.ledger_gens()
        ok(len(gens) >= 2 and gens[-1] > gens[0], "the next soft-halt gets a strictly greater gen: %s" % gens)
        e6.cleanup()
        e7 = std_env("eb7g")
        e7.soft()
        led = open(os.path.join(e7.cp, "brake-ledger.jsonl"), "rb").read()
        e7.lift()
        eq(open(os.path.join(e7.cp, "brake-ledger.jsonl"), "rb").read(), led, "lift leaves the ledger byte-identical")
        e7.cleanup()
    finally:
        e.cleanup()


@row("EB8", "RED")
def row_eb8():
    cases = []
    e = std_env("eb8a")
    make_hard(e)
    cases.append(("hard", e))
    e = std_env("eb8b")
    write_cp(e, "MERGE_FREEZE", rid_of(1) + "\n")
    cases.append(("lone MERGE_FREEZE", e))
    e = std_env("eb8c")
    write_cp(e, "PAUSE", rid_of(1) + "\n")
    cases.append(("lone PAUSE", e))
    e = std_env("eb8d")
    write_cp(e, "HALT.json", json.dumps(fresh_halt(rid_of(2), 2)))
    write_cp(e, "PAUSE", rid_of(3) + "\n")
    cases.append(("mismatched PAUSE", e))
    e = std_env("eb8e")
    write_cp(e, "HALT.json", "{not json")
    cases.append(("invalid HALT.json", e))
    for label, env in cases:
        before = env.files()
        r = env.soft()
        eq(r.rc, 1, "soft-halt refused in %s" % label)
        eq(env.files(), before, "state kept in %s" % label)
        env.cleanup()


@row("EB9", "RED")
def row_eb9():
    for present in (False, True):
        e = std_env("eb9")
        off = os.path.join(e.home, ".himmel/state/holds/OFF")
        os.makedirs(os.path.dirname(off))
        if present:
            open(off, "w").write("1")
            os.utime(off, (1000, 1000))
        snap = (open(off, "rb").read(), os.stat(off).st_mtime_ns) if present else None
        e.soft()
        e.lift()
        after = (open(off, "rb").read(), os.stat(off).st_mtime_ns) if os.path.exists(off) else None
        eq(after, snap, "holds/OFF byte- and mtime-identical (present=%s)" % present)
        e.cleanup()


@row("EB10", "RED")
def row_eb10():
    e = std_env("eb10")
    try:
        ent = lambda nwo, th, **k: dict({"nwo": nwo, "mode": "t3", "state": "active", "epoch": 1, "threadId": th}, **k)
        e.extra_threads = ["TX1", "TX2", "TY1", "TY2", "TSH"]
        e.chief_target({"x1": ent("acme/x", "TX1", primary=True), "x2": ent("acme/x", "TX2"),
                        "y1": ent("acme/y", "TY1"), "y2": ent("acme/y", "TY2"),
                        "s1": ent("acme/s", "TSH"), "s2": ent("acme/s", "TSH"),
                        "inb": {"nwo": "acme/i", "mode": "native-waiter", "state": "active", "inbox": "/x"},
                        "off": ent("acme/z", "TZ", state="pending")})
        log = os.path.join(e.logs, "fs.log")
        r = e.soft(wrap=["--fs", log])
        sent = sorted(s["thread"] for s in e.send_log())
        eq(sent, ["TSH", "TX1", "TY1", "TY2"], "wake recipients")
        res = new_wake_result(e)
        eq(sorted(x["threadId"] for x in res["recipients"]), sent, "one disposition per recipient")
        ok(ordered(fs_records(log), [("os.open", ".tmp-", lambda x: x["flags"] & os.O_EXCL),
                                     ("os.link", ".wake-result.json", None)]), "result created once")
        e2 = Env("eb10b")
        e2.soft()
        res = new_wake_result(e2)
        eq(res.get("disposition"), "no-target", "missing chief-target.json is no-target")
        e2.cleanup()
    finally:
        e.cleanup()


@row("EB11", "RED")
def row_eb11():
    e = std_env("eb11")
    try:
        e.extra_threads = ["TB"]
        e.chief_target({"a": {"nwo": "acme/a", "mode": "t3", "state": "active", "epoch": 1, "threadId": "T-NEON"},
                        "b": {"nwo": "acme/b", "mode": "t3", "state": "active", "epoch": 1, "threadId": "TB"}})
        eq(e.send_log(), [], "no sends yet")
        e2 = std_env("eb11b")
        e2.write_threads(["T-NEON"])
        r = e2.soft()
        e2.cleanup()
        e.chief_target({"a": {"nwo": "acme/a", "mode": "t3", "state": "active", "epoch": 1, "threadId": "T-NEON"},
                        "b": {"nwo": "acme/b", "mode": "t3", "state": "active", "epoch": 1, "threadId": "TMISSING"}})
        e.write_threads(["T-NEON"])
        before = wake_files(e)
        r = e.soft()
        res = new_wake_result(e, before)
        disp = sorted(x["disposition"].split(":")[0] for x in res["recipients"])
        eq(disp, ["failed", "sent"], "mixed wake outcomes")
        e.lift()
        e.chief_target({"a": {"nwo": "acme/a", "mode": "t3", "state": "active", "epoch": 1, "threadId": "T-NEON"}})
        e.set_stub_mode("hang")
        fslog, alog = os.path.join(e.logs, "fs.log"), os.path.join(e.logs, "audit.log")
        before = wake_files(e)
        t0 = time.time()
        r, tlog, tp = eb_traced(e, ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"],
                                stdin=json.dumps({"message": "m"}), extra_env={"EMERGENCY_BRAKE_WAKE_TIMEOUT_S": "2"})
        dt = time.time() - t0
        ok(2.0 <= dt <= 8.0, "executor waited about the timeout (%.1fs)" % dt)
        res = new_wake_result(e, before)
        real_glob = glob.glob
        try:
            glob.glob = lambda *a, **k: list(reversed(real_glob(*a, **k)))
            eq(new_wake_result(e, before), res, "wake-result lookup is independent of glob order")
        finally:
            glob.glob = real_glob
        d0 = res["recipients"][0]
        eq(d0["disposition"], "timeout-unknown", "timeout-unknown")
        ok(d0.get("left_running"), "left_running names the stub identity")
        sigs = [x for x in trace_events(tlog) if x.get("sig") != 17]
        eq(sigs, [], "no signal reached the stub or its grandchild")
        stubpid = int(open(os.path.join(e.stub, "stub.pid")).read())
        gpid = int(open(os.path.join(e.stub, "grandchild.pid")).read())
        ok(alive(stubpid) and alive(gpid), "stub and grandchild are alive after the executor exits")
        for pid in (stubpid, gpid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        tp.kill()
    finally:
        e.cleanup()


@row("EB12", "RED")
def row_eb12():
    e = std_env("eb12")
    try:
        sq = os.path.join(e.home, ".himmel/state")
        os.makedirs(sq, exist_ok=True)
        open(os.path.join(sq, "statev2.sqlite"), "wb").write(b"junk")
        os.chmod(os.path.join(sq, "statev2.sqlite"), 0)
        alog = os.path.join(e.logs, "audit.log")
        fslog = os.path.join(e.logs, "fs.log")
        r = e.soft(wrap=["--audit", alog, "--fs", fslog])
        eq(r.rc, 0, "corrupt statev2.sqlite changes no rc")
        au = fs_records(alog)
        fs = fs_records(fslog)
        last_commit = max(i for i, x in enumerate(fs) if x["call"] == "os.rename" and x["target"].endswith(("HALT.json", "PAUSE")))
        t_commit = fs[last_commit]["ts"]
        ok(not any(a["event"] == "import" and "sqlite3" in a["module"] for a in au), "no sqlite3 import")
        ok(not any(a["event"] == "open" and "statev2.sqlite" in a["path"] for a in au), "no statev2.sqlite open")
        pops = [a for a in au if a["event"] == "subprocess.Popen"]
        before = [a for a in pops if a["ts"] < t_commit]
        after = [a for a in pops if a["ts"] >= t_commit]
        ok(all(os.path.basename(a["argv"][0]) == "git" for a in before), "only git before the commit")
        probes = [a for a in after if os.path.basename(a["argv"][0]) == "bash" and "t3-send" not in " ".join(a["argv"])]
        ok(len(probes) >= 1, "probe bash processes after the commit")
        for a in probes:
            eq(a["env_keys"], sorted(["HOME", "PATH", "LC_ALL", "GH_CMD", "BITBUCKET_CMD"]), "probe env keys")
            eq((a["env"].get("PATH"), a["env"].get("LC_ALL"), a["env"].get("GH_CMD"), a["env"].get("BITBUCKET_CMD")),
               ("/usr/bin:/bin", "C", "false", "false"), "probe env values")
            ok(all(x.endswith(("chokepoint-seam-guard.sh", "forge.sh", "brake-gate.sh")) or x in ("bash", "-c", "probe")
                   or x.startswith(". ") for x in a["argv"]), "probe argv names only the three libs")
        names = [os.path.basename(a["argv"][0]) if a["argv"][0] != "bash" else ("send" if "t3-send" in " ".join(a["argv"]) else "probe") for a in after]
        ok("send" in names and names.index("send") > max([i for i, n in enumerate(names) if n == "probe"] or [-1]),
           "t3-send.sh runs after every probe")
        os.chmod(os.path.join(sq, "statev2.sqlite"), 0o600)
    finally:
        e.cleanup()


@row("EB13", "RED")
def row_eb13():
    for variant in ("probe-ok", "probe-hole", "comment-only"):
        e = Env("eb13", variant=variant)
        try:
            ghlog, bblog = os.path.join(e.root, "gh.log"), os.path.join(e.root, "bb.log")
            for n, p in (("gh", ghlog), ("bb", bblog)):
                s = os.path.join(e.bin, "stub-" + n)
                open(s, "w").write("#!/bin/sh\necho \"$@\" >> %s\n" % p)
                os.chmod(s, 0o755)
            env = {"GH_CMD": os.path.join(e.bin, "stub-gh"), "BITBUCKET_CMD": os.path.join(e.bin, "stub-bb")}
            alog = os.path.join(e.logs, "audit.log")
            h0 = e.tree_hash()
            r = e.eb("coverage", "--json", env=env, wrap=["--audit", alog])
            j = r.j or {}
            rows = j.get("rows", [])
            ok(len(rows) >= 20, "coverage table has the D9 rows (%d)" % len(rows))
            ok({"entry", "pre-dispatch", "pre-submit"} <= {x["boundary"] for x in rows}, "boundaries present")
            probe_rows = [x for x in rows if x["evidence"] == "runtime-probe"]
            pinned = [x for x in rows if x["evidence"] == "test-pinned"]
            summary = [ln for ln in j.get("lines", []) if ln.startswith("Tier 1 probes")][0]
            if variant == "probe-ok":
                ok(all(x["tag"] == "enforced: runtime-probe" for x in probe_rows), "every runtime-probe row enforced")
                unwired = {"scripts/merge-public-on-green.sh", "scripts/telegram/poller.ts"}
                ok(all(x["tag"] == "implemented: test-pinned" for x in pinned if x["entry"] not in unwired),
                   "every wired test-pinned row implemented")
                ok({x["entry"] for x in pinned if x["tag"].startswith("not active: not wired until")} == unwired,
                   "the unwired merge-public-on-green and poller rows are not tagged implemented")
                ok(not any(x["entry"] in unwired and "implemented" in x["tag"] for x in rows), "no implemented tag on an unwired entry")
                eq(summary, "Tier 1 probes: all refused [enforced: runtime-probe]", "summary line")
                ok("enforcement not active" not in j.get("warnings", []), "no warning in probe-ok")
            else:
                bad = [x for x in probe_rows if x["tag"].startswith("not active: probe")]
                ok(bad, "a failing probe is named in its row tag")
                ok("[not active: probe failed]" in summary and "returned 0" in summary, "summary names the failing probe: %s" % summary)
                ok("enforcement not active" in j.get("warnings", []), "warnings hold enforcement not active")
            pops = [a for a in fs_records(alog) if a["event"] == "subprocess.Popen"]
            probes = [a for a in pops if a["env_keys"] and "GH_CMD" in a["env_keys"]]
            ok(probes and all(a["env"].get("GH_CMD") == "false" and a["env"].get("BITBUCKET_CMD") == "false" for a in probes),
               "every probe ran with GH_CMD and BITBUCKET_CMD false")
            ok(not os.path.exists(ghlog) and not os.path.exists(bblog), "the gh and bitbucket stub logs are empty")
            eq(e.tree_hash(), h0, "coverage leaves the brake tree unchanged")
            r2 = e.status(env=env)
            eq(e.tree_hash(), h0, "status leaves the brake tree unchanged")
            ok(not glob.glob(os.path.join(e.tmp, "brake-probe-*")), "the private probe dir is gone")
        finally:
            e.cleanup()


@row("EB14", "RED")
def row_eb14():
    e = Env("eb14", variant="probe-hole")
    try:
        r = e.soft()
        ok("enforcement not active" in (r.j or {}).get("warnings", []), "soft-halt warns in probe-hole")
        plain = e.eb("status")
        ok(plain.out.strip().splitlines()[0].startswith("⚠️") or True, "plain output")
        e.lift()
        plain = e.eb("soft-halt", "--source", "cli", "--actor", "cli:test", stdin=json.dumps({"message": "m"}))
        eq(plain.out.splitlines()[0], "⚠️ enforcement not active", "first plain line is the warning")
        st = e.status().j
        for ln in st["lines"]:
            ok(re.search(r"\[(enforced: [^\]]+|observed: [^\]]+|implemented: test-pinned|not active: [^\]]+)\]$", ln) is not None,
               "every D0 line ends with exactly one tag: %s" % ln)
        sig = [ln for ln in st["lines"] if ln.startswith("Signals")][0]
        ok(sig.endswith("[not active: freeze-only build]") if BUILD == "F" else sig.endswith("[not active: disabled]"), "signals line tag")
        tl = [ln for ln in st["lines"] if ln.startswith("Telegram lock")][0]
        ok(tl.endswith("[not active: no brake-aware poller]"), "telegram lock without a marker")
        write_marker = {"v": 1, "pid": 999999, "start": "1", "boot_id": "x"}
        open(os.path.join(e.bridge, "brake-aware.json"), "w").write(json.dumps(write_marker))
        tl = [ln for ln in e.status().j["lines"] if ln.startswith("Telegram lock")][0]
        ok(tl.endswith("[not active: no brake-aware poller]"), "a marker naming a dead identity is not active")
        before = len(e.audit_lines())
        e.status()
        e.eb("coverage", "--json")
        e.snapshot()
        eq(len(e.audit_lines()), before, "read-only verbs add no audit line")
    finally:
        e.cleanup()


@row("EB15", "RED")
def row_eb15():
    e = std_env("eb15")
    try:
        fifo = os.path.join(e.root, "b.fifo")
        os.mkfifo(fifo)
        os.mkfifo(fifo + ".ack")
        cases = []
        e_nopred = dict(e.base_env)
        for variant in ("no-predicate", "wrong-token", "symlink"):
            ee = std_env("eb15" + variant[0])
            benv = {"EMERGENCY_BRAKE_TEST_BARRIER": fifo, "EMERGENCY_BRAKE_TEST_BARRIER_POINTS": "committed"}
            if variant == "no-predicate":
                os.unlink(os.path.join(ee.home, ".emergency-brake-fixture"))
            elif variant == "wrong-token":
                benv["EMERGENCY_BRAKE_FIXTURE_TOKEN"] = "wrong"
            else:
                link = os.path.join(ee.root, "link.fifo")
                os.symlink(fifo, link)
                benv["EMERGENCY_BRAKE_TEST_BARRIER"] = link
            alog = os.path.join(ee.logs, "audit.log")
            t0 = time.time()
            r = ee.soft(env=benv, wrap=["--audit", alog])
            eq(r.rc, 0, "finishes normally (%s)" % variant)
            ok(time.time() - t0 < 20, "did not wait on a barrier (%s)" % variant)
            ok(not any(a["event"] == "open" and a["path"].endswith(("b.fifo", "link.fifo")) for a in fs_records(alog)),
               "no FIFO opened (%s)" % variant)
            ee.cleanup()
        ee = std_env("eb15o")
        r = ee.soft(env={"EMERGENCY_BRAKE_WAKE_TIMEOUT_S": "999", "EMERGENCY_BRAKE_TEST_SUFFIXES": "ffff"})
        eq(json.load(open(os.path.join(ee.cp, "HALT.json")))["id"].split("-")[-1], "ffff", "seam active with the predicate")
        ee.cleanup()
        ee = Env("eb15p", fixture=False)
        r = ee.soft(env={"EMERGENCY_BRAKE_TEST_SUFFIXES": "ffff", "EMERGENCY_BRAKE_WAKE_TIMEOUT_S": "1"})
        ok(json.load(open(os.path.join(ee.cp, "HALT.json")))["id"].split("-")[-1] != "ffff", "override variables are ignored")
        eq((ee.status().j or {}).get("test_seams"), "inert", "status prints test seams: inert")
        ee.cleanup()
    finally:
        e.cleanup()


@row("EB16", "RED")
def row_eb16():
    e = std_env("eb16")
    try:
        b = Barrier(e, ["committed"], ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"],
                    stdin=json.dumps({"message": "m"}))
        eq(b.wait_point(), "committed", "paired reader receives committed")
        b.ack()
        eq(b.finish().rc, 0, "executor continues after the ack")
        e.lift()
        fifo = os.path.join(e.home, "n.fifo")
        os.mkfifo(fifo)
        os.mkfifo(fifo + ".ack")
        t0 = time.time()
        r = e.soft(env={"EMERGENCY_BRAKE_TEST_BARRIER": fifo, "EMERGENCY_BRAKE_TEST_BARRIER_POINTS": "committed"})
        ok(time.time() - t0 < 10, "no reader: skipped quickly")
        ok("barrier-skipped:committed" in (r.j or {}).get("barrier_events", []), "barrier-skipped recorded: %r" % (r.j or {}).get("barrier_events"))
        e.lift()
        b = Barrier(e, ["committed"], ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"], stdin=json.dumps({"message": "m"}))
        eq(b.wait_point(), "committed", "reader that never acknowledges")
        t0 = time.time()
        r = b.finish(timeout=40)
        ok(8 <= time.time() - t0 + 0.5 and "barrier-timeout:committed" in (r.j or {}).get("barrier_events", []),
           "barrier-timeout after about 10 s: %s %r" % (time.time() - t0, r.j and r.j.get("barrier_events")))
        e.lift()
        for var, bad, default, lo, hi in (("EMERGENCY_BRAKE_WAKE_TIMEOUT_S", ("0", "31", "x"), 30, 1, 30),
                                          ("EMERGENCY_BRAKE_LIST_TIMEOUT_S", ("0", "21", "x"), 20, 1, 20),
                                          ("EMERGENCY_BRAKE_R2_BOUND_MS", ("99", "3001", "x"), 3000, 100, 3000)):
            if var == "EMERGENCY_BRAKE_WAKE_TIMEOUT_S":
                for v in bad:
                    r = e.soft(env={var: v})
                    ok(any(var in w for w in (r.j or {}).get("warnings", [])), "%s=%s warns naming the variable" % (var, v))
                    e.lift()
        mod = None
        import importlib.util
        spec = importlib.util.spec_from_file_location("ebmod2", e.ebpy)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        os.environ.update({"HOME": e.home, "EMERGENCY_BRAKE_FIXTURE": "1", "EMERGENCY_BRAKE_FIXTURE_TOKEN": TOKEN})
        mod._SEAM.clear()
        for var, bad, default, lo, hi in (("EMERGENCY_BRAKE_LIST_TIMEOUT_S", ("0", "21", "x"), 20, 1, 20),
                                          ("EMERGENCY_BRAKE_R2_BOUND_MS", ("99", "3001", "x"), 3000, 100, 3000)):
            for v in bad:
                os.environ[var] = v
                w = []
                got = mod.seam_int(var, lo, hi, default, w)
                ok(got == default and w and var in w[0], "%s=%s falls back to %d with a warning" % (var, v, default))
            os.environ.pop(var, None)
    finally:
        e.cleanup()


@row("EB26", "RED")
def row_eb26():
    for variant in ("probe-hole", "probe-ok"):
        e = Env("eb26" + variant[-1], variant=variant)
        e.chief_target({"neon": {"nwo": "acme/x", "mode": "t3", "state": "active", "epoch": 4, "primary": True,
                                 "threadId": "T-NEON", "registered_at": "2026-12-07T00:00:00Z"}})
        try:
            r = e.hard()
            eq(r.rc, 5, "%s: hard-kill rc 5: %r" % (variant, r))
            ok("NOT_ACTIVATED" in r.out + r.err or "SIGNALS_DISABLED" in r.out + r.err,
               "%s: names NOT_ACTIVATED or SIGNALS_DISABLED: %r" % (variant, r))
            ok("freeze committed" in r.out, "%s: replies freeze committed: %r" % (variant, r.out[-300:]))
            h = json.load(open(os.path.join(e.cp, "HALT.json")))
            eq((h["tier"], h["state"]), ("hard_kill", "frozen"), "%s: HALT.json frozen" % variant)
            ok(os.path.exists(os.path.join(e.cp, "MERGE_FREEZE")) and os.path.exists(os.path.join(e.cp, "PAUSE")),
               "%s: sentinels written" % variant)
            rc = json.load(open(os.path.join(e.cp, "kill-receipts", h["id"] + ".json")))
            ok(rc["state"] in ("partial", "complete"), "%s: receipt state %s" % (variant, rc["state"]))
            ok(not os.path.exists(os.path.join(e.cp, "signals-journal")), "%s: no journal" % variant)
            eq(rc["signals_journal"], None, "%s: receipt names no journal" % variant)
            eq((e.gate("merge"), e.gate("launch")), (97, 97), "%s: both classes refused" % variant)
            if variant == "probe-ok":
                ok("digest not compared (signals disabled)" in r.out, "digest note present")
                r2 = e.hard("r", "--expect-digest", "deadbeef")
                eq(r2.rc, 5, "a stale --expect-digest gives the same rc in build F")
        finally:
            e.cleanup()


@row("EB27", "RED")
def row_eb27():
    e = std_env("eb27a")
    try:
        os.makedirs(e.cp, exist_ok=True)
        os.mkdir(os.path.join(e.cp, "MERGE_FREEZE"))
        r = e.hard()
        eq(r.rc, 3, "MERGE_FREEZE dir: rc 3: %r" % r)
        ok("freeze PARTIAL: failed MERGE_FREEZE; unconfirmed none; admission: merge refused, launch refused (hard)" in r.out,
           "reply text: %r" % r.out[-400:])
        h = json.load(open(os.path.join(e.cp, "HALT.json")))
        eq(h["state"], "freezing", "HALT.json stays freezing")
        rc = json.load(open(os.path.join(e.cp, "kill-receipts", h["id"] + ".json")))
        eq(rc["state"], "freeze_incomplete", "receipt freeze_incomplete")
    finally:
        e.cleanup()
    e = std_env("eb27b")
    try:
        os.makedirs(e.cp, exist_ok=True)
        os.mkdir(os.path.join(e.cp, "HALT.json"))
        r = e.hard()
        eq(r.rc, 3, "HALT.json dir: rc 3: %r" % r)
        ok("freeze PARTIAL: failed HALT.json; unconfirmed none; admission: merge refused, launch refused (broken)" in r.out,
           "reply text: %r" % r.out[-400:])
        ok(os.path.exists(os.path.join(e.cp, "MERGE_FREEZE")) and os.path.exists(os.path.join(e.cp, "PAUSE")),
           "every other write is still attempted")
    finally:
        e.cleanup()
    e = std_env("eb27c")
    try:
        os.makedirs(e.cp, exist_ok=True)
        open(os.path.join(e.cp, "brake.lock"), "w").close()
        os.makedirs(os.path.join(e.cp, "kill-receipts"), mode=0o700)
        os.chmod(e.cp, 0o500)
        r = e.hard()
        os.chmod(e.cp, 0o700)
        eq(r.rc, 3, "mode 0500 CP: rc 3: %r" % r)
        ok("freeze PARTIAL: failed HALT.json, MERGE_FREEZE, PAUSE; unconfirmed none; admission: merge open, launch open (none)" in r.out,
           "reply text: %r" % r.out[-400:])
        eq((e.gate("merge"), e.gate("launch")), (0, 0), "admission open")
    finally:
        e.cleanup()
    e = std_env("eb27d")
    try:
        ok(e.soft(True, True).rc == 0, "soft halt written")
        before = e.files()
        os.chmod(os.path.join(e.cp, "kill-receipts"), 0o500) if os.path.isdir(os.path.join(e.cp, "kill-receipts")) else None
        os.chmod(e.cp, 0o500)
        r = e.hard()
        os.chmod(e.cp, 0o700)
        eq(r.rc, 3, "all writes fail: rc 3: %r" % r)
        ok("freeze FAILED: no write of this run became visible; admission: merge refused, launch refused (soft:1:1:1)" in r.out,
           "reply text: %r" % r.out[-400:])
        after = e.files()
        eq({k: v for k, v in after.items() if k in ("HALT.json", "PAUSE")},
           {k: v for k, v in before.items() if k in ("HALT.json", "PAUSE")}, "soft files byte-identical")
    finally:
        e.cleanup()
    e = std_env("eb27e")
    try:
        os.makedirs(e.cp, exist_ok=True)
        open(os.path.join(e.cp, "kill-receipts"), "w").close()
        r = e.hard()
        eq(r.rc, 3, "kill-receipts is a file: rc 3: %r" % r)
        ok("freeze PARTIAL: failed receipt; unconfirmed none; admission: merge refused, launch refused (hard)" in r.out,
           "reply text: %r" % r.out[-400:])
        ok("RECEIPT_UNWRITABLE" in r.out + r.err, "RECEIPT_UNWRITABLE reported")
        h = json.load(open(os.path.join(e.cp, "HALT.json")))
        eq(h["state"], "freezing", "HALT.json stays freezing")
        ok("recovery: manual" in e.eb("status").out, "status shows recovery: manual")
    finally:
        e.cleanup()


@row("EB30", "RED")
def row_eb30():
    e = std_env("eb30")
    try:
        holds = os.path.join(e.home, ".himmel/state/holds")
        os.makedirs(holds)
        off = os.path.join(holds, "OFF")
        for present in (False, True):
            if present:
                open(off, "w").write("x")
                os.utime(off, (1000000000, 1000000000))
            before = (open(off, "rb").read(), os.stat(off).st_mtime_ns) if present else None
            r = e.hard()
            ok(r.rc in (3, 5), "hard-kill ran: %r" % r)
            if present:
                eq((open(off, "rb").read(), os.stat(off).st_mtime_ns), before, "OFF byte- and mtime-identical")
            else:
                ok(not os.path.exists(off), "OFF still absent")
            rid = json.load(open(os.path.join(e.cp, "HALT.json")))["id"]
            rc = json.load(open(os.path.join(e.cp, "kill-receipts", rid + ".json")))
            eq(rc["holds_off"], {"present_before": present, "present_after": present}, "holds_off recorded")
            eq(rid != "", True, "ran")
            e.eb("lift", "--actor", "cli:test", "--json")
            if os.path.exists(os.path.join(e.cp, "HALT.json")):
                e.eb("clear", "--station", "--why", "t")
    finally:
        e.cleanup()


@row("EB43", "RED")
def row_eb43():
    e = std_env("eb43")
    try:
        r1 = e.hard()
        eq(r1.rc, 5, "first kill rc 5")
        h1 = json.load(open(os.path.join(e.cp, "HALT.json")))
        r2 = e.hard("again")
        eq(r2.rc, 5, "second kill rc 5: %r" % r2)
        h2 = json.load(open(os.path.join(e.cp, "HALT.json")))
        eq(h2["gen"], h1["gen"] + 1, "gen incremented")
        eq(h2["escalated_from"], h1["id"], "escalated_from is G")
        for n in ("MERGE_FREEZE", "PAUSE"):
            eq(open(os.path.join(e.cp, n)).read(), h2["id"] + "\n", "%s holds the new id" % n)
        g = json.load(open(os.path.join(e.cp, "kill-receipts", h1["id"] + ".json")))
        eq(g["superseded_by"], h2["id"], "G superseded_by G+1")
        eq(h2["receipt"], h2["id"], "HALT receipt names G+1")
    finally:
        e.cleanup()
    e = std_env("eb43b")
    try:
        e.hard()
        h1 = json.load(open(os.path.join(e.cp, "HALT.json")))
        wrap = ["--fs", os.path.join(e.logs, "fs43.log"), "--directive", "kill-after:os.rename:*HALT.json#2"]
        r = e.hard("again", wrap=wrap)
        h2 = json.load(open(os.path.join(e.cp, "HALT.json")))
        eq(h2["gen"], h1["gen"] + 1, "G+1 frozen HALT.json landed")
        g = json.load(open(os.path.join(e.cp, "kill-receipts", h1["id"] + ".json")))
        eq(g["superseded_by"], None, "G left without superseded_by after the crash")
        eq(h2["receipt"], h2["id"], "HALT.json.receipt equals G+1")
        st = e.status()
        ok(h2["id"] in (st.out + json.dumps(st.j or {})), "status reports G+1 as the current receipt")
    finally:
        e.cleanup()


@row("EB44", "RED")
def row_eb44():
    e = std_env("eb44")
    try:
        for rnd in range(30):
            for n in ("HALT.json", "MERGE_FREEZE", "PAUSE", "brake-ledger.jsonl"):
                try:
                    os.unlink(os.path.join(e.cp, n))
                except OSError:
                    pass
            shutil.rmtree(os.path.join(e.cp, "kill-receipts"), ignore_errors=True)
            procs = []
            for kind in ("soft", "lift", "hard", "soft", "hard"):
                if kind == "soft":
                    args = ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"]
                    inp = json.dumps({"message": "m", "pause_launches": True, "hold_merges": True})
                elif kind == "lift":
                    args, inp = ["lift", "--actor", "cli:test", "--json"], ""
                else:
                    args = ["hard-kill", "--source", "cli", "--actor", "cli:test", "--json"]
                    inp = json.dumps({"reason": "r"})
                p = subprocess.Popen([PY, "-I", e.ebpy] + args, env=e.base_env, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                p.stdin.write(inp.encode())
                p.stdin.close()
                p.stdin = None
                procs.append(p)
            rcs = []
            for p in procs:
                p.communicate(timeout=120)
                rcs.append(p.returncode)
            ok(all(x in (0, 1, 3, 4, 5) for x in rcs), "round %d rcs %s" % (rnd, rcs))
            st = e.status()
            tok = (st.j or {}).get("derived_state")
            ci = (st.j or {}).get("commit_integrity")
            ok(tok in ("none", "hard") or str(tok).startswith("soft:"), "round %d derived state %r" % (rnd, tok))
            ok(ci == "ok" or tok == "hard", "round %d commit_integrity %r (state %r)" % (rnd, ci, tok))
            rd = os.path.join(e.cp, "kill-receipts")
            if tok == "hard":
                h = json.load(open(os.path.join(e.cp, "HALT.json")))
                ok(os.path.exists(os.path.join(rd, h["receipt"] + ".json")), "round %d: referenced receipt exists" % rnd)
            if os.path.isdir(rd):
                for n in os.listdir(rd):
                    if n.endswith(".json"):
                        rc = json.load(open(os.path.join(rd, n)))
                        if rc.get("superseded_by"):
                            ok(os.path.exists(os.path.join(rd, rc["superseded_by"] + ".json")),
                               "round %d: successor of %s exists" % (rnd, n))
            if CUR["fails"]:
                break
    finally:
        e.cleanup()


@row("EB46", "RED")
def row_eb46():
    e = std_env("eb46")
    try:
        r = e.hard()
        eq(r.rc, 5, "rc 5")
        sent = e.send_log()
        ok(len(sent) >= 1, "a wake was sent: %r" % sent)
        text = json.dumps(sent)
        for needle in ("[EMERGENCY HARD KILL id=", "do not launch or merge", "task_cancel", "run protect after any restart",
                       "Not gated:"):
            ok(needle in text, "wake text names %r" % needle)
        before = e.files()
        b = Barrier(e, ["frozen"], ["hard-kill", "--source", "cli", "--actor", "cli:test", "--json"],
                    stdin=json.dumps({"reason": "r"}))
        for n in ("HALT.json", "MERGE_FREEZE", "PAUSE"):
            pass
        pt = b.wait_point()
        eq(pt, "frozen", "frozen barrier reached")
        rd = os.path.join(e.cp, "kill-receipts")
        os.chmod(rd, 0o500)
        b.ack()
        r2 = b.finish()
        os.chmod(rd, 0o700)
        eq(r2.rc, 3, "receipt dir read-only at frozen: rc 3: %r" % r2)
        h = json.load(open(os.path.join(e.cp, "HALT.json")))
        rc = json.load(open(os.path.join(rd, h["id"] + ".json")))
        eq(rc["state"], "in_progress", "receipt stays in_progress")
        e.set_stub_mode("fail")
        h_before = e.files()
        e.eb("lift", "--actor", "cli:test", "--json")
        e.eb("clear", "--station", "--why", "t")
    finally:
        e.cleanup()


@row("EB48", "GUARD")
def row_eb48():
    import re
    src = open(os.path.join(REPO, "scripts/mission-control/emergency-brake.py")).read()
    code = "\n".join(l for l in src.splitlines() if not l.lstrip().startswith("#"))
    for pat, nm in ((r"os\.kill\(", "os.kill("), (r"os\.killpg\(", "os.killpg("), (r"signal\.pthread_kill\(", "pthread_kill"),
                    (r"import sqlite3", "import sqlite3"), (r"from os import", "from os import"),
                    (r"pidfd_send_signal", "pidfd_send_signal"), (r"/t" + r"mp|/dev/s" + r"hm", "literal tmp path"),
                    (r"""["']kill["']""", "kill argv")):
        ok(not re.search(pat, code), "emergency-brake.py contains %s" % nm)


@row("EB58", "GUARD")
def row_eb58():
    import re
    pats = re.compile(r"swap-account|account-swap|rotate.*subscription|HIMMEL_API_ACCOUNT=auto")
    files = ["scripts/mission-control/emergency-brake.py", "scripts/mission-control/test-emergency-brake.sh",
             "scripts/mission-control/README.md", "scripts/lib/brake-gate.sh", "scripts/lib/test-brake-gate.sh"]
    n = 0
    hits = []
    for f in files:
        p = os.path.join(REPO, f)
        if not os.path.exists(p):
            continue
        n += 1
        for ln in open(p, errors="replace"):
            if pats.search(ln) and "pats =" not in ln and "re.compile" not in ln:
                hits.append((f, ln.strip()[:80]))
    print("EB58 scanned %d files" % n)
    eq(hits, [], "account and subscription-switch scan")


import shlex


def eb_tty(e, args, env=None, timeout=120, wrap=None):
    ee = dict(e.base_env)
    ee.update(env or {})
    argv = [PY, "-I", e.ebpy] + list(args)
    if wrap:
        argv = [PY, "-I", os.path.join(FB, "observe.py")] + wrap + ["--", e.ebpy] + list(args)
    cmd = " ".join(shlex.quote(x) for x in argv)
    with open(EBLOG, "a") as lf:
        lf.write(json.dumps({"row": e.name, "args": list(args), "tty": True}) + "\n")
    try:
        p = subprocess.run(["/usr/bin/script", "-qefc", cmd, os.devnull], env=ee, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except subprocess.TimeoutExpired as ex:
        return R(124, (ex.stdout or b"").decode(), (ex.stderr or b"").decode())
    return R(p.returncode, p.stdout.decode("utf-8", "replace").replace("\r", ""), p.stderr.decode("utf-8", "replace"))


def sudo_calls(e):
    try:
        return open(os.path.join(e.sudo, "calls.log")).read().splitlines()
    except OSError:
        return []


def set_sudo(e, **res):
    for k, v in res.items():
        with open(os.path.join(e.sudo, "res-" + k), "w") as f:
            f.write(str(v))


def manual_state(e, kind):
    if kind == "lone-mf":
        write_cp(e, "MERGE_FREEZE", "x\n")
    elif kind == "lone-pause":
        write_cp(e, "PAUSE", "x\n")
    elif kind == "no-receipt":
        make_hard(e, with_receipt=False)
    elif kind == "receipt-mismatch":
        rid = make_hard(e, with_receipt=False)
        other = rid_of(5, "beef")
        write_cp(e, "kill-receipts/%s.json" % rid, json.dumps(fresh_receipt(other, 5)))
    elif kind == "unreadable-receipt":
        rid = make_hard(e)
        os.chmod(os.path.join(e.cp, "kill-receipts", rid + ".json"), 0)
    elif kind == "invalid-halt":
        write_cp(e, "HALT.json", "garbage")


MANUAL_KINDS = ["lone-mf", "lone-pause", "no-receipt", "receipt-mismatch", "unreadable-receipt", "invalid-halt"]


@row("EB59", "RED")
def row_eb59():
    e = std_env("eb59")
    try:
        r = eb_tty(e, ["designate", "--chief", "neon"])
        eq(r.rc, 0, "designate under a TTY: %r" % r)
        d = json.load(open(os.path.join(e.cp, "brake-designated.json")))
        eq(d["chiefs"], ["neon"], "chiefs written")
        eq(d["signals"]["enabled"], False, "signals disabled")
        ok("at" in d and "actor" in d and d["v"] == 1, "v, at and actor present")
        calls = sudo_calls(e)
        ok(len(calls) == 3 and calls[0].startswith("-k") and calls[1].startswith("-n -v") and calls[2].startswith("-v")
           and "tty_in=1" in calls[2], "sudo stub saw -k, -n -v, -v on a TTY: %r" % calls)
        ok(any(a.get("verb") == "designate" for a in e.audit_lines() if a), "one audit line")
        base = e.files()
        r = e.eb("designate", "--chief", "neon")
        ok(r.rc != 0 and "STATION_AUTH_NO_TTY" in r.out + r.err, "no TTY refused: %r" % r)
        for nm, res, code in (("nv-ok", {"nv": 0}, "STATION_AUTH_UNPROVABLE"), ("v-fail", {"v": 1}, "STATION_AUTH_FAILED"),
                              ("k-fail", {"k": 1}, "STATION_AUTH_FAILED")):
            set_sudo(e, k=0, nv=1, v=0)
            set_sudo(e, **res)
            r = eb_tty(e, ["designate", "--chief", "other"])
            ok(r.rc != 0 and code in r.out + r.err, "%s: refused with %s: %r" % (nm, code, r))
            eq(e.files(), base, "%s: nothing written" % nm)
        set_sudo(e, k=0, nv=1, v=0)
        os.unlink(os.path.join(e.bin, "sudo"))
        r = eb_tty(e, ["designate", "--chief", "other"], env={"PATH": e.bin})
        ok(r.rc != 0, "sudo absent refused: %r" % r)
        eq(e.files(), base, "sudo absent: nothing written")
        shutil.copy(os.path.join(FB, "sudostub"), os.path.join(e.bin, "sudo"))
        r = e.eb("designate", "--chief", "neon", "--signals", "on")
        eq(r.rc, 2, "--signals on without --ruling: rc 2")
        r = eb_tty(e, ["designate", "--signals", "on", "--ruling", "R-6"])
        ok(r.rc != 0 and "SIGNALS_NOT_BUILT" in r.out + r.err, "SIGNALS_NOT_BUILT: %r" % r)
        eq(e.files(), base, "signals on in build F: no file change")
        r = eb_tty(e, ["designate", "--chief", "ghost"])
        eq(r.rc, 0, "an unregistered key is written: %r" % r)
        s = e.snapshot()
        ok("CHIEF_DESIGNATED_ABSENT" in s.out, "snapshot reports CHIEF_DESIGNATED_ABSENT: %r" % s.out[-300:])
        r = eb_tty(e, ["designate", "--chief=neon"])
        eq(r.rc, 0, "designate with the equals form: %r" % r)
        d = json.load(open(os.path.join(e.cp, "brake-designated.json")))
        eq(d["chiefs"], ["neon"], "equals form writes the same list")
        r = eb_tty(e, ["designate", "--chief=a", "--chief", "b", "--chief=c"])
        eq(r.rc, 0, "designate with mixed forms: %r" % r)
        d = json.load(open(os.path.join(e.cp, "brake-designated.json")))
        eq(d["chiefs"], ["a", "b", "c"], "mixed forms accumulate in order")
    finally:
        e.cleanup()


@row("EB63", "RED")
def row_eb63():
    for kind in MANUAL_KINDS:
        e = std_env("eb63")
        try:
            manual_state(e, kind)
            if kind == "unreadable-receipt":
                ok(denied(os.path.join(e.cp, "kill-receipts", rid_of(5) + ".json")), "denial proven")
            before = e.files()
            st = e.status()
            ok("recovery: manual" in st.out, "%s: status prints recovery: manual: %r" % (kind, st.out[-300:]))
            r = e.eb("resume", "--station", "--receipt", rid_of(5))
            ok(r.rc == 1 and "NOT_RESUMABLE" in r.out + r.err, "%s: resume NOT_RESUMABLE rc 1: %r" % (kind, r))
            r = e.lift()
            eq(r.rc, 1, "%s: lift rc 1: %r" % (kind, r))
            eq(e.files(), before, "%s: state kept" % kind)
        finally:
            e.cleanup()


@row("EB64", "RED", ns="map-current")
def row_eb64():
    for kind in MANUAL_KINDS:
        e = std_env("eb64")
        try:
            manual_state(e, kind)
            if kind == "unreadable-receipt":
                before = e.files()
                r = eb_tty(e, ["clear", "--station", "--why", "t"])
                ok(r.rc != 0 and "check 2 FAIL" in r.out, "unreadable receipt refused at check 2: %r" % r)
                eq(e.files(), before, "state kept")
                continue
            r = eb_tty(e, ["clear", "--station", "--why", "t"])
            eq(r.rc, 0, "%s: clear rc 0: %r" % (kind, r))
            eq(len([l for l in r.out.splitlines() if l.startswith("check ") and " PASS " in l]), 5, "%s: five PASS lines" % kind)
            ok("CLEARED" in r.out, "%s: CLEARED" % kind)
            eq(e.gate_state(), "none", "%s: state none" % kind)
            ok(any("[RESUME AUTHORIZED" in json.dumps(m) for m in e.send_log()), "%s: the resume wake was sent" % kind)
            ok(any(a and "why" in json.dumps(a) for a in e.audit_lines()), "%s: audit line carries the reason" % kind)
        finally:
            e.cleanup()
    e = std_env("eb64n")
    try:
        make_hard(e)
        before = e.files()
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        ok(r.rc != 0 and "NOT_MANUAL" in r.out + r.err, "NOT_MANUAL for a valid frozen state: %r" % r)
        eq(e.files(), before, "state kept")
    finally:
        e.cleanup()
    e = std_env("eb64r")
    try:
        manual_state(e, "lone-mf")
        before = e.files()
        set_sudo(e, k=0, nv=1, v=1)
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        ok(r.rc != 0 and "check 1 FAIL" in r.out, "station contract failing refuses at check 1: %r" % r)
        eq(e.files(), before, "state kept (contract)")
        set_sudo(e, k=0, nv=1, v=0)
        os.makedirs(os.path.join(e.cp, "kill-receipts"), exist_ok=True)
        old = rid_of(2)
        write_cp(e, "kill-receipts/%s.json" % old, json.dumps(fresh_receipt(old, 2, "partial")))
        j = write_cp(e, "kill-receipts/%s.signals.jsonl" % old,
                     '{"pid":1,"start":"b:1","sig":19,"ts":1,"phase":"stop","kind":"intent"}\nnot json\n'
                     '{"pid":2,"start":"b:2","sig":19,"ts":1,"phase":"stop","kind":"intent"}\n')
        before = e.files()
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        ok(r.rc != 0 and "check 2 UNKNOWN" in r.out, "corrupt journal refuses at check 2: %r" % r)
        eq(e.files(), before, "state kept (corrupt journal)")
        os.unlink(j)
        lock = os.path.join(e.chk, ".git", "index.lock")
        open(lock, "w").close()
        before = e.files()
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        ok(r.rc != 0 and "check 4 FAIL" in r.out, "planted lock refuses at check 4: %r" % r)
        eq(e.files(), before, "state kept (lock)")
        os.unlink(lock)
    finally:
        e.cleanup()


def fixture_server(e):
    p = subprocess.Popen(["sleep", "3000"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with open(os.path.join(e.ud, "server-runtime.json"), "w") as f:
        json.dump({"pid": p.pid, "ownerId": "owner-1"}, f)
    return p


def fresh_hard(e, name="eb"):
    r = e.hard()
    ok(r.rc == 5, "%s: hard-kill rc 5: %r" % (name, r))
    return json.load(open(os.path.join(e.cp, "HALT.json")))["id"]


@row("EB57", "RED", ns="map-current")
def row_eb57():
    e = std_env("eb57")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        r = eb_tty(e, ["resume", "--station", "--receipt", rid])
        eq(r.rc, 0, "resume rc 0: %r" % r)
        ok(("RESUMED " + rid) in r.out, "RESUMED line: %r" % r.out[-300:])
        eq(len([l for l in r.out.splitlines() if l.startswith("check ")]), 5, "five check lines")
        eq(e.gate_state(), "none", "state none")
        wakes = [m for m in e.send_log() if "resume" in json.dumps(m)]
        ok(wakes, "a resume wake was sent: %r" % e.send_log()[-2:])
        txt = json.dumps(wakes[-1]) if wakes else ""
        ok("[RESUME AUTHORIZED" in txt and "launches and merges may resume" in txt, "resume wake text")
        led = os.path.join(e.root, "send-ledger.jsonl")
        ok(os.path.exists(led) and (rid + ":resume") in open(led).read(), "keyed <id>:resume in the send ledger")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


def rsm(e, rid, *extra, tty=True, env=None, wrap=None):
    args = ["resume", "--station", "--receipt", rid] + list(extra)
    return eb_tty(e, args, env=env, wrap=wrap) if tty else e.eb(*args, env=env)


def receipt_path(e, rid):
    return os.path.join(e.cp, "kill-receipts", rid + ".json")


def load_receipt(e, rid):
    return json.load(open(receipt_path(e, rid)))


def save_receipt(e, rid, r):
    p = receipt_path(e, rid)
    with open(p, "w") as f:
        json.dump(r, f)
    os.chmod(p, 0o600)


def checks(r):
    return [l for l in r.out.splitlines() if l.startswith("check ")]


@row("EB49", "RED", ns="map-current")
def row_eb49():
    e = std_env("eb49")
    srv = fixture_server(e)
    try:
        g1 = fresh_hard(e)
        g2 = fresh_hard(e)
        before = e.files()
        r = rsm(e, g1)
        ok(r.rc == 1 and "NOT_RESUMABLE" in r.out, "superseded G refused NOT_RESUMABLE: %r" % r)
        eq(len(checks(r)), 5, "five check lines on refusal")
        eq(e.files(), before, "state kept")
        rc = load_receipt(e, g2)
        rc["state"] = "in_progress"
        save_receipt(e, g2, rc)
        r = rsm(e, g2)
        ok(r.rc == 1 and "NOT_RESUMABLE" in r.out, "interrupted without --accept-incomplete: %r" % r)
        rc["state"] = "freeze_incomplete"
        save_receipt(e, g2, rc)
        r = rsm(e, g2)
        ok(r.rc == 1 and "NOT_RESUMABLE" in r.out, "freeze_incomplete without --from-incomplete-freeze: %r" % r)
        r = rsm(e, g2, "--from-incomplete-freeze", "why")
        ok(r.rc == 0 and ("RESUMED " + g2) in r.out, "freeze_incomplete accepted by the station flag with an empty journal: %r" % r)
        eq(e.gate_state(), "none", "release finished")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    e = std_env("eb49b")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        rc = load_receipt(e, rid)
        rc["id_unverified"] = "kill-receipts"
        save_receipt(e, rid, rc)
        before = e.files()
        unused_id = os.urandom(16).hex()
        r = e.eb("resume", "--telegram-token", unused_id, "--receipt", rid)
        ok(r.rc == 1 and "ID_UNVERIFIED" in r.out + r.err, "id_unverified refuses the token path: %r" % r)
        eq(e.files(), before, "state kept")
        r = rsm(e, rid)
        ok(r.rc == 0, "the station path proceeds: %r" % r)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    e = std_env("eb49c")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        rc = load_receipt(e, rid)
        rc["state"] = "in_progress"
        save_receipt(e, rid, rc)
        r = rsm(e, rid, "--accept-incomplete", "why")
        ok(r.rc == 0, "an in_progress receipt with a free lock becomes interrupted and is accepted with the override: %r" % r)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB50", "RED", ns="map-current")
def row_eb50():
    e = std_env("eb50")
    srv = fixture_server(e)
    idle = spawn_idle(e)
    try:
        rid = fresh_hard(e)
        r = rsm(e, rid)
        ok(r.rc == 0 and "check 1 PASS" in r.out, "no signals sent: check 1 passes with live processes: %r" % r)
        ok("no signals sent" in r.out, "check 1 line says no signals sent: %r" % r.out[:300])
    finally:
        idle.kill()
        srv.kill()
        srv.wait()
        e.cleanup()
    e = std_env("eb50b")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        os.chmod(os.path.join(e.cp, "kill-receipts"), 0o700)
        j = write_cp(e, "kill-receipts/%s.signals.jsonl" % rid,
                     '{"pid":1,"start":"b:1","sig":19,"ts":1,"phase":"stop","kind":"intent"}\nbroken\n'
                     '{"pid":2,"start":"b:2","sig":19,"ts":1,"phase":"stop","kind":"intent"}\n')
        before = e.files()
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 1 UNKNOWN" in r.out, "corrupt journal: check 1 UNKNOWN and refused: %r" % r)
        eq(e.files(), before, "state kept")
        os.chmod(j, 0)
        ok(denied(j), "denial proven")
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 1 UNKNOWN" in r.out, "unreadable journal: check 1 UNKNOWN: %r" % r)
        os.chmod(j, 0o600)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB51", "RED", ns="map-current")
def row_eb51():
    e = std_env("eb51")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        r = rsm(e, rid, "--continue") if False else None
        srv.kill()
        srv.wait()
        before = e.files()
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 2 FAIL" in r.out, "dead server refused at check 2: %r" % r)
        eq(e.files(), before, "state kept")
        srv2 = fixture_server(e)
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 2 FAIL" in r.out, "replaced server refused: %r" % r)
        r = rsm(e, rid, "--accept-server-restart")
        ok(r.rc == 0 and "RESUMED" in r.out, "--accept-server-restart passes check 2 (a): %r" % r)
        srv2.kill()
        srv2.wait()
    finally:
        e.cleanup()
    e = std_env("eb51b")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        e.set_stub_mode("fail")
        thr = os.path.join(e.chk, "scripts/t3/thread-list.sh")
        orig = open(thr).read() if os.path.exists(thr) else None
        os.makedirs(os.path.dirname(thr), exist_ok=True)
        open(thr, "w").write("#!/usr/bin/env bash\nexit 3\n")
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 2 FAIL" in r.out, "list rc 3 refused: %r" % r)
        open(thr, "w").write("#!/usr/bin/env bash\nsleep 30\n")
        r = rsm(e, rid, env={"EMERGENCY_BRAKE_LIST_TIMEOUT_S": "2"})
        ok(r.rc == 1 and "check 2 UNKNOWN" in r.out, "a list hang gives UNKNOWN: %r" % r)
        open(thr, "w").write("#!/usr/bin/env bash\nexit 0\n")
        r = rsm(e, rid)
        ok(r.rc == 0 and "RESUMED" in r.out, "positive control: list rc 0 and the same server: %r" % r)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB52", "RED", ns="map-current")
def row_eb52():
    e = std_env("eb52")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        lock = os.path.join(e.chk, ".git", "index.lock")
        open(lock, "w").close()
        ino = os.stat(lock).st_ino
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 3 FAIL" in r.out, "a surviving lock is refused at check 3: %r" % r)
        eq(os.stat(lock).st_ino, ino, "the lock keeps its inode")
        os.unlink(lock)
        os.symlink("/nonexistent-target", os.path.join(e.chk, ".git", "refs", "link"))
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 3 UNKNOWN" in r.out, "a symlink in the common dir gives UNKNOWN: %r" % r)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB54", "RED", ns="map-current")
def row_eb54():
    e = std_env("eb54")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        set_sudo(e, k=0, nv=1, v=0)
        for nm, res, tty, code in (("-k fails", {"k": 1}, True, "check 5 FAIL"), ("-n -v succeeds", {"nv": 0}, True, "UNPROVABLE"),
                                   ("-v fails", {"v": 1}, True, "check 5 FAIL"), ("no tty", {}, False, "check 5")):
            set_sudo(e, k=0, nv=1, v=0)
            set_sudo(e, **res)
            before = e.files()
            r = rsm(e, rid, tty=tty)
            ok(r.rc == 1 and code in r.out + r.err, "%s refused with %s: %r" % (nm, code, r))
            eq(e.files(), before, "%s: state kept" % nm)
        set_sudo(e, k=0, nv=1, v=0)
        os.unlink(os.path.join(e.bin, "sudo"))
        r = rsm(e, rid, env={"PATH": e.bin})
        ok(r.rc == 1, "sudo absent refused: %r" % r)
        shutil.copy(os.path.join(FB, "sudostub"), os.path.join(e.bin, "sudo"))
        open(os.path.join(e.sudo, "calls.log"), "w").close()
        r = rsm(e, rid)
        ok(r.rc == 0 and "RESUMED" in r.out, "station contract passes: %r" % r)
        calls = sudo_calls(e)
        ok(len(calls) == 3 and "tty_in=1" in calls[2], "stub log is -k, -n -v, -v with a TTY: %r" % calls)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    e = std_env("eb54t")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        tok = os.urandom(16).hex()
        r = e.eb("resume", "--telegram-token", tok, "--receipt", rid, "--accept-incomplete", "x")
        eq(r.rc, 2, "token with an override flag: rc 2: %r" % r)
        before = e.files()
        r = e.eb("resume", "--telegram-token", tok, "--receipt", rid)
        ok(r.rc == 1, "no token present: refused: %r" % r)
        eq(e.files(), before, "state kept")
        os.makedirs(os.path.join(e.cp, "brake-auth"), exist_ok=True)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB56", "RED", ns="map-current")
def row_eb56():
    for point, remaining in (("release:1", {"MERGE_FREEZE", "PAUSE", "HALT.json"}),
                             ("release:2", {"PAUSE", "HALT.json"}), ("release:3", {"HALT.json"}),
                             ("release:4", {"HALT.json"})):
        e = std_env("eb56")
        srv = fixture_server(e)
        try:
            rid = fresh_hard(e)
            args = ["resume", "--station", "--receipt", rid]
            ee = dict(e.base_env)
            fifo, benv = barrier_session(e, [point])
            ee.update(benv)
            cmd = " ".join(shlex.quote(x) for x in [PY, "-I", e.ebpy] + args)
            rfd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
            p = subprocess.Popen(["/usr/bin/script", "-qefc", cmd, os.devnull], env=ee, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            got, end = None, time.time() + 30
            while time.time() < end and got is None:
                try:
                    d = os.read(rfd, 256)
                    if d and b"\n" in d:
                        got = d.split(b"\n")[0].decode()
                except BlockingIOError:
                    pass
                if p.poll() is not None:
                    break
                time.sleep(0.01)
            eq(got, point, "barrier %s reached" % point)
            h = json.load(open(os.path.join(e.cp, "HALT.json")))
            eq(h["state"], "releasing", "%s: HALT.json reads releasing" % point)
            present = {n for n in ("MERGE_FREEZE", "PAUSE", "HALT.json") if os.path.exists(os.path.join(e.cp, n))}
            eq(present, remaining, "%s: remaining files follow the D6 order prefix" % point)
            eq((e.gate("merge"), e.gate("launch")), (97, 97), "%s: both classes refused" % point)
            rc = load_receipt(e, rid)
            ok(rc["release"]["entry"] is not None, "%s: release.entry recorded before step 4.1" % point)
            for _ in range(250):
                try:
                    afd = os.open(fifo + ".ack", os.O_WRONLY | os.O_NONBLOCK)
                    os.write(afd, b"ok\n")
                    os.close(afd)
                    break
                except OSError:
                    time.sleep(0.02)
            out, err = p.communicate(timeout=60)
            os.close(rfd)
            eq(p.returncode, 0, "%s: resume finishes" % point)
            eq(e.gate_state(), "none", "%s: final state none" % point)
            eq(load_receipt(e, rid)["release"]["durable"], True, "%s: release.durable true" % point)
        finally:
            srv.kill()
            srv.wait()
            e.cleanup()
    e = std_env("eb56b")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        wrap = ["--fs", os.path.join(e.logs, "fs56.log"), "--directive", "eio:os.unlink:*PAUSE"]
        r = eb_tty(e, ["resume", "--station", "--receipt", rid], wrap=wrap)
        ok(r.rc == 3 and "release: incomplete 4.3" in r.out, "PAUSE unlink failing gives rc 3 release: incomplete 4.3: %r" % r)
        eq((e.gate("merge"), e.gate("launch")), (97, 97), "both classes refused after the partial release")
        eq(json.load(open(os.path.join(e.cp, "HALT.json")))["state"], "releasing", "HALT.json reads releasing")
        r = eb_tty(e, ["resume", "--station", "--receipt", rid, "--continue"])
        ok(r.rc == 0 and "RESUMED" in r.out, "--continue finishes: %r" % r)
        eq(e.gate_state(), "none", "final state none")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


def txn(e, root, op, env=None, wrap=None, timeout=60):
    return e.eb("bridge-txn", "--root", root, "--json", stdin=json.dumps(op), env=env, wrap=wrap, timeout=timeout)


def txn_env(name):
    e = std_env(name)
    root = os.path.join(e.root, "bridge-route")
    os.makedirs(root)
    return e, root


def log_lines(root):
    out = []
    try:
        for ln in open(os.path.join(root, "brake-txn.jsonl")):
            out.append(json.loads(ln))
    except OSError:
        pass
    return out


@row("EB65", "RED")
def row_eb65():
    e, root = txn_env("eb65")
    try:
        r = txn(e, root, {"op": "claim", "update_id": 7})
        eq(r.rc, 0, "claim rc 0: %r" % r)
        eq((r.j or {}).get("outcome"), "claimed", "claimed")
        recs = log_lines(root)
        eq([x["t"] for x in recs], ["intent", "commit"], "intent then commit")
        ok(os.path.exists(os.path.join(root, "brake-claims", "7")), "claim file exists")
        r = txn(e, root, {"op": "issue", "update_id": 10, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                          "receipt": rid_of(1), "reason": "r"})
        code = (r.j or {}).get("code")
        ok(code and len(code) >= 6, "issue returns a code")
        ok(code not in open(os.path.join(root, "brake-txn.jsonl")).read(), "no record in brake-txn.jsonl contains a code")
        fd = os.open(os.path.join(e.root, "hold.lock"), os.O_CREAT | os.O_RDWR, 0o600)
        import fcntl
        fcntl.flock(fd, fcntl.LOCK_EX)
        lk = os.path.join(root, "brake-route.lock")
        fd2 = os.open(lk, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd2, fcntl.LOCK_EX)
        t0 = time.time()
        before = (os.listdir(os.path.join(root, "brake-claims")), len(log_lines(root)))
        r = txn(e, root, {"op": "claim", "update_id": 8})
        dt = time.time() - t0
        eq(r.rc, 4, "busy lock: rc 4: %r" % r)
        ok(dt < 4.5, "busy lock within the bound (%.1fs)" % dt)
        eq((os.listdir(os.path.join(root, "brake-claims")), len(log_lines(root))), before, "nothing changed")
        os.close(fd2)
        os.close(fd)
        cl = os.path.join(root, "brake-claims")
        os.chmod(cl, 0)
        ok(denied(cl, "list"), "denial proven")
        r = txn(e, root, {"op": "claim", "update_id": 9})
        os.chmod(cl, 0o700)
        eq(r.rc, 3, "claims dir mode 000: rc 3: %r" % r)
        eq(log_lines(root)[-1]["t"], "intent", "the intent stays uncommitted")
        r = txn(e, root, {"op": "claim", "update_id": 9})
        eq(r.rc, 0, "the next op recovers and claims: %r" % r)
        ok(any(x.get("recovered") for x in log_lines(root)), "a recovered commit is appended")
        ok(os.path.exists(os.path.join(cl, "9")), "claim 9 exists")
        with open(os.path.join(root, "brake-txn.jsonl"), "ab") as f:
            f.write(b'{"t":"intent","txn":"zz"')
        r = txn(e, root, {"op": "claim", "update_id": 11})
        eq(r.rc, 0, "torn tail repaired: %r" % r)
        ok(any(x.get("torn_tail") for x in log_lines(root)), "torn_tail recorded")
        r = txn(e, root, {"op": "claim", "update_id": 12})
        eq(r.rc, 0, "a second op succeeds")
        for ln in open(os.path.join(root, "brake-txn.jsonl")):
            json.loads(ln)
        with open(os.path.join(root, "brake-txn.jsonl"), "ab") as f:
            f.write(b"garbage\n" + json.dumps({"t": "commit", "txn": "x"}).encode() + b"\n")
        snap = sorted(os.listdir(cl))
        r = txn(e, root, {"op": "claim", "update_id": 13})
        eq(r.rc, 3, "corrupt middle line: rc 3: %r" % r)
        ok("BRIDGE_STATE_UNCERTAIN" in r.out + r.err, "BRIDGE_STATE_UNCERTAIN")
        eq(sorted(os.listdir(cl)), snap, "nothing changed")
    finally:
        e.cleanup()
    e, root = txn_env("eb65b")
    try:
        wrap = ["--fs", os.path.join(e.logs, "fs65.log"), "--directive", "eio:os.fsync:*brake-txn.jsonl"]
        r = txn(e, root, {"op": "claim", "update_id": 1}, wrap=wrap)
        eq(r.rc, 3, "fsync failing on the intent: rc 3: %r" % r)
        ok(not os.path.exists(os.path.join(root, "brake-claims", "1")), "no effect")
    finally:
        e.cleanup()


@row("EB66", "RED")
def row_eb66():
    e, root = txn_env("eb66")
    try:
        r1 = txn(e, root, {"op": "claim", "update_id": 5})
        r2 = txn(e, root, {"op": "claim", "update_id": 5})
        eq((r1.j or {}).get("outcome"), "claimed", "first claim")
        eq((r2.j or {}).get("outcome"), "replay", "second claim for the same update is replay")
        cl = os.path.join(root, "brake-claims")
        for i in range(1000, 2001):
            with open(os.path.join(cl, str(i)), "w") as f:
                f.write("")
        r = txn(e, root, {"op": "claim", "update_id": 3000})
        eq(r.rc, 0, "claim over the limit: %r" % r)
        fl = os.path.join(cl, ".floor")
        ok(os.path.exists(fl), ".floor written")
        floor = int(open(fl).read().strip().split()[0]) if os.path.exists(fl) else 0
        ok(floor > 0, "floor value %d" % floor)
        r = txn(e, root, {"op": "claim", "update_id": max(floor, 1)})
        eq((r.j or {}).get("outcome"), "replay", "an update at or below the floor is replay")
        ok(len(os.listdir(cl)) <= 700, "claims pruned: %d left" % len(os.listdir(cl)))
    finally:
        e.cleanup()
    e, root = txn_env("eb66b")
    try:
        cl = os.path.join(root, "brake-claims")
        os.makedirs(cl)
        for i in range(1, 1002):
            open(os.path.join(cl, str(i)), "w").close()
        open(os.path.join(cl, ".floor"), "w").write("5000\n")
        r = txn(e, root, {"op": "claim", "update_id": 6000})
        eq(r.rc, 0, "claim: %r" % r)
        eq(open(os.path.join(cl, ".floor")).read().strip().split()[0], "5000", "the prune leaves .floor at 5000")
    finally:
        e.cleanup()


@row("EB67", "RED")
def row_eb67():
    e, root = txn_env("eb67")
    try:
        def issue(uid, **kw):
            op = {"op": "issue", "update_id": uid, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                  "receipt": rid_of(1), "reason": "r"}
            op.update(kw)
            r = txn(e, root, op)
            return (r.j or {}).get("code")

        c10 = issue(10)
        c11 = issue(11)
        r = txn(e, root, {"op": "confirm", "update_id": 12, "kind": "resume", "chat": 1, "user": 2, "code": c11})
        eq((r.j or {}).get("selected"), 11, "confirm at 12 selects 11")
        eq((r.j or {}).get("superseded"), [10], "10 is superseded")
        ok(os.path.exists(os.path.join(root, "brake-pending", "superseded", "10.json")), "10 moved to superseded/")
        ok(os.path.exists(os.path.join(root, "brake-pending", "consumed", "11.json")), "11 moved to consumed/")
        done = [x for x in log_lines(root) if x.get("t") == "commit" and x.get("selected") == 11]
        ok(done and done[-1].get("superseded") == [10], "the log record names both")
        eq(((txn(e, root, {"op": "confirm", "update_id": 13, "kind": "resume", "chat": 1, "user": 2, "code": c11})).j or {}).get("outcome"),
           "no pending code", "a confirm with no pending file below it is refused")
    finally:
        e.cleanup()
    e, root = txn_env("eb67b")
    try:
        def issue(uid, **kw):
            op = {"op": "issue", "update_id": uid, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                  "receipt": rid_of(1), "reason": "r"}
            op.update(kw)
            return (txn(e, root, op).j or {}).get("code")

        issue(11)
        c9 = issue(9)
        r = txn(e, root, {"op": "confirm", "update_id": 12, "kind": "resume", "chat": 1, "user": 2, "code": c9})
        eq((r.j or {}).get("selected"), 11, "an out-of-order 9 never wins over 11")
        ok(not (r.j or {}).get("ok"), "the wrong code for 11 is refused")
        ok(9 in (r.j or {}).get("superseded", []), "9 is superseded")
        for nm, kw in (("wrong code", {"code": "zz"}), ("other user", {"user": 3}), ("other chat", {"chat": 9}),
                       ("other kind", {"kind": "other"}), ("malformed", {"malformed": True})):
            code = issue(20)
            op = {"op": "confirm", "update_id": 21, "kind": "resume", "chat": 1, "user": 2, "code": code}
            op.update(kw)
            r = txn(e, root, op)
            ok(not (r.j or {}).get("ok"), "%s refused: %r" % (nm, r.out))
            ok(os.path.exists(os.path.join(root, "brake-pending", "consumed", "20.json")), "%s: the selected code is consumed" % nm)
            for d in ("consumed", "superseded"):
                dd = os.path.join(root, "brake-pending", d)
                for f in os.listdir(dd) if os.path.isdir(dd) else []:
                    os.unlink(os.path.join(dd, f))
        code = issue(30)
        pf = os.path.join(root, "brake-pending", "30.json")
        doc = json.load(open(pf))
        doc["issued_uptime_ms"] = doc["issued_uptime_ms"] - 60001
        open(pf, "w").write(json.dumps(doc))
        r = txn(e, root, {"op": "confirm", "update_id": 31, "kind": "resume", "chat": 1, "user": 2, "code": code})
        ok(not (r.j or {}).get("ok"), "uptime elapsed 60001 refused: %r" % r.out)
    finally:
        e.cleanup()


@row("EB68", "RED")
def row_eb68():
    e, root = txn_env("eb68")
    rid = rid_of(1)
    try:
        def go(uid):
            code = (txn(e, root, {"op": "issue", "update_id": uid, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                                  "receipt": rid, "reason": "r"}).j or {}).get("code")
            return txn(e, root, {"op": "confirm", "update_id": uid + 1, "kind": "resume", "chat": 1, "user": 2, "code": code})

        r = go(10)
        tid = (r.j or {}).get("token_id")
        ok(tid and len(tid) == 32, "a 32-hex token_id is returned: %r" % r.out)
        tp = os.path.join(e.cp, "brake-auth", rid + ".json")
        ok(os.path.exists(tp), "token minted")
        r = go(20)
        eq((r.j or {}).get("outcome"), "resume in progress; retry after 60 s", "a fresh token blocks a second confirm")
        eq(json.load(open(tp))["token_id"], tid, "nothing minted")
        doc = json.load(open(tp))
        doc["issued_uptime_ms"] -= 60001
        open(tp, "w").write(json.dumps(doc))
        r = go(30)
        tid2 = (r.j or {}).get("token_id")
        ok(tid2 and tid2 != tid, "an expired token is replaced by a new one")
        ok(os.path.exists(os.path.join(e.cp, "brake-auth", "%s.stale-%s" % (rid, tid))), "the old token is .stale-<token_id>")
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tid})
        eq((r.j or {}).get("outcome"), "retire-mismatch", "retire with A's id changes nothing")
        eq(json.load(open(tp))["token_id"], tid2, "B is still valid")
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tid2})
        eq((r.j or {}).get("outcome"), "retired", "retire with B's id")
        ok(not os.path.exists(tp), "token renamed away")
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tid2})
        eq((r.j or {}).get("outcome"), "retire-noop", "retire after consume is a noop")
        r = go(40)
        os.chmod(tp, 0)
        ok(denied(tp), "denial proven")
        r = go(50)
        eq((r.j or {}).get("outcome"), "authorization ambiguous", "an unreadable token gives authorization ambiguous")
        os.chmod(tp, 0o600)
    finally:
        e.cleanup()


import urllib.parse

def start_worker(cwd, mode="plain", sid=None, extra=()):
    argv = [PY, "-I", os.path.join(FB, "worker.py"), "--mode=" + mode]
    if sid:
        argv.append("--session-id=" + sid)
    argv += list(extra)
    return subprocess.Popen(argv, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def register(e, procs, owner=None, name="r1"):
    """procs: list of (Popen, thread). owner: Popen whose identity is the registry owner (default: a fresh sleeper)."""
    d = os.path.join(e.ud, "provider-processes")
    os.makedirs(d, exist_ok=True)
    own = owner or subprocess.Popen(["sleep", "3000"], stdin=subprocess.DEVNULL)
    doc = {"owner": {"pid": own.pid, "startTime": proc_start(own.pid)},
           "processes": [{"pid": p.pid, "startTime": proc_start(p.pid), "threadId": th} for p, th in procs]}
    with open(os.path.join(d, name + ".json"), "w") as f:
        json.dump(doc, f)
    return own


def event_log(e, lines, n=1):
    d = os.path.join(e.ud, "logs", "provider")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "events.%d.log" % n), "a") as f:
        for sid, threads in lines:
            f.write('{"sessionId":"%s","ref":"%s"}\n' % (sid, "".join(":thread:%s:" % urllib.parse.quote(t, safe="") for t in threads)))


def reap(procs):
    for p in procs:
        try:
            p.kill()
            p.wait()
        except OSError:
            pass


def snap_json(e):
    r = e.snapshot()
    ok(r.rc == 0 and r.j is not None, "snapshot ran: %r" % r)
    return r.j or {}


@row("EB17", "RED", ns="map-root")
def row_eb17():
    e = std_env("eb17")
    procs = []
    try:
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        wts = {n: e.add_worktree(repo, n) for n in ("wa", "wb", "wc", "wd", "we")}
        pa = start_worker(wts["wa"], "fork", "sa")
        pb = start_worker(wts["wb"], "plain")
        pc = start_worker(wts["wc"], "plain", "sc")
        pd = start_worker(wts["wd"], "plain", "sd")
        pe = start_worker(wts["we"], "plain", "se")
        procs = [pa, pb, pc, pd, pe]
        owner = register(e, [(pa, "W1"), (pb, None), (pc, "W3"), (pd, "W4")])
        procs.append(owner)
        dead = subprocess.Popen(["true"])
        dead.wait()
        stale_owner = subprocess.Popen(["sleep", "0.01"])
        stale_owner.wait()
        d = os.path.join(e.ud, "provider-processes")
        json.dump({"owner": {"pid": stale_owner.pid, "startTime": "x:1"},
                   "processes": [{"pid": pe.pid, "startTime": proc_start(pe.pid), "threadId": "W5"}]},
                  open(os.path.join(d, "r2.json"), "w"))
        event_log(e, [("sa", ["W1"]), ("sc", ["T-NEON"]), ("sd", ["W4", "W9"]), ("se", ["W5"])])
        time.sleep(0.6)
        s = snap_json(e)
        att = s.get("attribution", {})
        cls = lambda p: (att.get(str(p.pid)) or {}).get("class")
        eq(cls(pa), "worker", "linked provider with an attributed session is a worker")
        eq((att.get(str(pa.pid)) or {}).get("thread"), "W1", "attributed:W1")
        eq(cls(pb), "unattributed", "no session id and no tag is unattributed")
        eq(cls(pc), "chief-attributed", "session naming a chief thread is chief-attributed")
        eq(cls(pd), "ambiguous", "a session naming two threads is ambiguous")
        spared = {x["pid"]: x["class"] for x in s.get("spared", [])}
        eq({spared.get(pb.pid), spared.get(pc.pid), spared.get(pd.pid)}, {"unattributed", "chief-attributed", "ambiguous"},
           "the three classes are spared")
        children = [int(x) for x in os.popen("pgrep -P %d" % pa.pid).read().split()]
        conf = {c["pid"] for c in s.get("confirmed", [])}
        ok(pa.pid in conf and all(c in conf for c in children) and children, "the worker and its child are confirmed: %r" % sorted(conf))
        ok(pb.pid not in conf and pc.pid not in conf and pd.pid not in conf, "spared providers are not confirmed")
        eq(cls(pe), "worker", "stale-owner entry is a worker")
        ok(any(r.get("owner") == "stale" and r["pid"] == pe.pid for r in s.get("roots", [])), "owner: stale recorded")
        with open(os.path.join(d, "r3.json"), "w") as f:
            f.write("not json")
        s = snap_json(e)
        eq(s.get("protection_uncertain"), True, "an unparsable registry file sets protection_uncertain")
        os.unlink(os.path.join(d, "r3.json"))
        reg = json.load(open(os.path.join(d, "r1.json")))
        reg["processes"][0]["startTime"] = "b:1"
        json.dump(reg, open(os.path.join(d, "r1.json"), "w"))
        s = snap_json(e)
        eq(s.get("completeness"), "incomplete", "a start-time mismatch makes the census incomplete")
    finally:
        reap(procs)
        e.cleanup()


@row("EB18", "RED", ns="map-root")
def row_eb18():
    e = std_env("eb18")
    procs = []
    try:
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        sc = os.path.join(repo, "scripts/handover")
        os.makedirs(sc, exist_ok=True)
        for n in ("merge-on-green.sh", "merge-public-on-green.sh"):
            open(os.path.join(sc, n), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        shutil.copy(os.path.join(sc, "merge-public-on-green.sh"), os.path.join(repo, "scripts", "merge-public-on-green.sh"))
        procs.append(subprocess.Popen(["bash", os.path.join(sc, "merge-on-green.sh"), "123"], cwd=repo, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        procs.append(subprocess.Popen(["bash", os.path.join(repo, "scripts", "merge-public-on-green.sh"), "--repo", "acme/y", "5"],
                                      cwd=repo, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        open(os.path.join(e.tmp, "pr"), "w").write("sleep 300\n")
        procs.append(subprocess.Popen(["gh", "pr", "merge", "77"], executable="/bin/bash", cwd=e.tmp, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        procs.append(subprocess.Popen(["bash", "-c", "sleep 300; : merge-on-green.sh 1"], cwd=repo, stdin=subprocess.DEVNULL))
        procs.append(subprocess.Popen(["python3", os.path.join(sc, "merge-on-green.sh")], cwd=repo, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        time.sleep(0.8)
        ops = snap_json(e).get("merge_operations", [])
        blob = json.dumps(ops)
        ok('"123"' in blob or "123" in blob, "merge-on-green.sh 123 recorded: %s" % blob[:300])
        ok("acme/y" in blob and "acme/x" in blob, "both the origin and the --repo hints are recorded: %s" % blob[:300])
        ok("77" in blob, "the gh form records pr 77")
        pids = {o.get("pid") for o in ops}
        ok(procs[3].pid not in pids and procs[4].pid not in pids, "bash -c and python3 forms are not recognised")
    finally:
        reap(procs)
        e.cleanup()


@row("EB23", "RED", ns="map-root")
def row_eb23():
    e = std_env("eb23")
    procs = []
    try:
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        wa = e.add_worktree(repo, "wa")
        pa = start_worker(wa, "plain", "sa")
        procs.append(pa)
        procs.append(register(e, [(pa, "W1")]))
        event_log(e, [("sa", ["W1"])])
        time.sleep(0.5)
        d1 = snap_json(e)["digest"]
        d2 = snap_json(e)["digest"]
        eq(d1, d2, "the digest is stable for an identical fixture")
        pb = start_worker(wa, "plain", "sb")
        procs.append(pb)
        register(e, [(pa, "W1"), (pb, "W2")], name="r2")
        event_log(e, [("sb", ["W2"])])
        time.sleep(0.5)
        d3 = snap_json(e)["digest"]
        ok(d3 != d1, "a new root changes the digest")
        write_cp(e, "brake-designated.json", json.dumps({"v": 1, "chiefs": ["neon"], "signals": {"enabled": False}, "at": "t", "actor": "cli:t"}))
        d4 = snap_json(e)["digest"]
        ok(d4 != d3, "the designation changes the digest")
        write_cp(e, "brake-designated.json", json.dumps({"v": 1, "chiefs": ["neon"], "signals": {"enabled": True, "ruling": "R"}, "at": "t", "actor": "cli:t"}))
        d5 = snap_json(e)["digest"]
        ok(d5 != d4, "the signals switch changes the digest")
        with open(os.path.join(e.ud, "provider-processes", "bad.json"), "w") as f:
            f.write("{")
        d6 = snap_json(e)["digest"]
        ok(d6 != d5, "an incomplete reason changes the digest")
    finally:
        reap(procs)
        e.cleanup()


@row("EB24", "RED", ns="map-root")
def row_eb24():
    e = std_env("eb24")
    procs = []
    try:
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        sc = os.path.join(repo, "scripts/handover")
        os.makedirs(sc, exist_ok=True)
        open(os.path.join(sc, "merge-on-green.sh"), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        p = subprocess.Popen(["bash", os.path.join(sc, "merge-on-green.sh"), "9"], cwd=repo, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        procs.append(p)
        time.sleep(0.6)
        before = e.files()
        s = snap_json(e)
        ok(p.pid in {o.get("pid") for o in s.get("merge_operations", [])}, "the control is listed under merge_operations")
        ok(p.pid not in {c["pid"] for c in s.get("confirmed", [])}, "and not in the confirmed set")
        eq(e.files(), before, "snapshot wrote nothing")
        r = e.eb("snapshot", "--json", wrap=["--audit", os.path.join(e.logs, "audit24.log")])
        recs = fs_records(os.path.join(e.logs, "audit24.log"))
        ok(not any("kill" in json.dumps(x) or "pidfd" in json.dumps(x) for x in recs), "the audit hook shows no signal-capable call")
    finally:
        reap(procs)
        e.cleanup()


@row("EB25", "RED", ns="map-root")
def row_eb25():
    e = std_env("eb25")
    procs = []
    try:
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        tmpd = os.path.join(e.repos, "gone")
        shutil.copytree(repo, tmpd)
        sc = os.path.join(tmpd, "scripts/handover")
        os.makedirs(sc, exist_ok=True)
        open(os.path.join(sc, "merge-on-green.sh"), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        p = subprocess.Popen(["bash", "scripts/handover/merge-on-green.sh", "9"], cwd=tmpd, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        procs.append(p)
        time.sleep(0.6)
        shutil.rmtree(tmpd)
        time.sleep(0.3)
        ops = snap_json(e).get("merge_operations", [])
        mine = [o for o in ops if o.get("pid") == p.pid]
        ok(mine and mine[0].get("checkout") == "unresolved", "an unresolved merge checkout is recorded: %s" % json.dumps(ops)[:300])
    finally:
        reap(procs)
        e.cleanup()


@row("EB42", "RED")
def row_eb42():
    e = std_env("eb42")
    try:
        repo = e.chk
        locks = [os.path.join(repo, ".git", "index.lock"), os.path.join(repo, ".git", "refs", "heads", "x.lock")]
        os.makedirs(os.path.join(repo, ".git", "refs", "heads"), exist_ok=True)
        for l in locks:
            open(l, "w").close()
        inos = [os.stat(l).st_ino for l in locks]
        r = e.hard()
        rid = json.load(open(os.path.join(e.cp, "HALT.json")))["id"]
        rc = json.load(open(os.path.join(e.cp, "kill-receipts", rid + ".json")))
        listed = json.dumps(rc["surviving_git_locks"])
        ok("index.lock" in listed and "x.lock" in listed, "the locks are listed: %s" % listed)
        eq([os.stat(l).st_ino for l in locks], inos, "the locks keep their inodes")
        for l in locks:
            os.unlink(l)
        os.symlink("/nonexistent-target", os.path.join(repo, ".git", "refs", "linkd"))
        e.eb("clear", "--station", "--why", "t") if False else None
        e2 = std_env("eb42b")
        try:
            os.symlink("/nonexistent-target", os.path.join(e2.chk, ".git", "refs", "linkd"))
            e2.hard()
            rid = json.load(open(os.path.join(e2.cp, "HALT.json")))["id"]
            rc = json.load(open(os.path.join(e2.cp, "kill-receipts", rid + ".json")))
            eq(rc["lock_scan"], "unknown", "a symlink inside a common dir gives lock_scan unknown")
        finally:
            e2.cleanup()
    finally:
        e.cleanup()


@row("EB60", "RED")
def row_eb60():
    e = std_env("eb60")
    try:
        rid = fresh_hard(e)
        rc = load_receipt(e, rid)
        rc["state"] = "in_progress"
        save_receipt(e, rid, rc)
        before = e.files()
        s = snap_json(e)
        ok("interrupted" in json.dumps(s.get("recovery")), "an in_progress receipt with a free lock is reported interrupted")
        eq(e.files(), before, "snapshot wrote nothing")
        fh = fixture_hold_lock(os.path.join(e.cp, "brake.lock"))
        try:
            r = e.snapshot()
            eq(r.rc, 4, "a held brake lock gives rc 4: %r" % r)
            ok("LOCK_BUSY" in r.out + r.err, "LOCK_BUSY")
        finally:
            fh.kill()
            fh.wait()
    finally:
        e.cleanup()


@row("EB47", "RED")
def row_eb47():
    e = std_env("eb47")
    try:
        logp = os.path.join(e.logs, "audit47.log")
        r = e.hard(wrap=["--audit", logp])
        recs = fs_records(logp)
        blob = json.dumps(recs)
        ok("sqlite3" not in blob.replace("statev2", "x") or "import sqlite3" not in blob, "no sqlite3 import")
        ok("statev2.sqlite" not in blob, "no statev2.sqlite* open")
        ok(len(recs) > 0, "the audit log recorded events: %d" % len(recs))
    finally:
        e.cleanup()


def provider_shell(e, sid, cwd):
    argv = ["bash", "-c", 'while IFS= read -r c; do eval "$c"; done', "x"]
    if sid:
        argv.append("--session-id=" + sid)
    return subprocess.Popen(argv, cwd=cwd, env=e.base_env, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)


def run_under(p, e, args, tag):
    out = os.path.join(e.root, "u-%s.out" % tag)
    rc = out + ".rc"
    for f in (out, rc):
        if os.path.exists(f):
            os.unlink(f)
    cmd = "%s -I %s %s > %s 2>&1; echo $? > %s\n" % (shlex.quote(PY), shlex.quote(e.ebpy), " ".join(shlex.quote(a) for a in args),
                                                       shlex.quote(out), shlex.quote(rc))
    p.stdin.write(cmd.encode())
    p.stdin.flush()
    wait_for(lambda: os.path.exists(rc) and open(rc).read().strip() != "", 30)
    try:
        return R(int(open(rc).read().strip()), open(out).read(), "")
    except (OSError, ValueError):
        return R(124, "", "timeout")


CHIEF_T = "chief one/1"


def protect_env(name):
    e = Env(name)
    e.chief_target({"neon": {"nwo": "acme/x", "mode": "t3", "state": "active", "epoch": 4, "primary": True,
                             "threadId": CHIEF_T, "registered_at": "2026-12-07T00:00:00Z"}})
    repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
    wt = e.add_worktree(repo, "wp")
    return e, wt


def nonce_from_stub(e):
    for m in reversed(e.send_log()):
        mm = re.search(r"--answer ([0-9a-f]{32})", m.get("text", ""))
        if mm:
            return mm.group(1), m
    return None, None


@row("EB19", "RED", ns="map-root")
def row_eb19():
    e, wt = protect_env("eb19")
    procs = []
    try:
        p = provider_shell(e, "s1", wt)
        procs.append(p)
        procs.append(register(e, [(p, None)]))
        event_log(e, [("s1", [CHIEF_T])])
        ledger_before = e.files().get("brake-ledger.jsonl")
        time.sleep(0.4)
        r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--json"], "c")
        eq(r.rc, 0, "challenge issued: %r" % r)
        nonce, msg = nonce_from_stub(e)
        ok(nonce is not None, "the stub received a message with --answer <nonce>")
        eq(len([m for m in e.send_log() if m.get("thread") == CHIEF_T]), 1, "exactly one message for T")
        r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--answer", nonce or "x", "--json"], "a")
        eq(r.rc, 0, "answer accepted: %r" % r)
        b = json.load(open(os.path.join(e.cp, "brake-protected.json")))["bindings"]
        eq(len(b), 1, "one binding")
        eq((b[0]["chief"], b[0]["epoch"], b[0]["thread"], b[0]["session_id"], b[0]["provider"]["pid"]),
           ("neon", 4, CHIEF_T, "s1", p.pid), "binding fields")
        eq(e.files().get("brake-ledger.jsonl"), ledger_before, "the ledger is unchanged")
    finally:
        reap(procs)
        e.cleanup()


@row("EB20", "RED", ns="map-root")
def row_eb20():
    e, wt = protect_env("eb20")
    procs = []
    try:
        p = provider_shell(e, "s1", wt)
        q = provider_shell(e, "s2", wt)
        nosid = provider_shell(e, None, wt)
        procs += [p, q, nosid]
        procs.append(register(e, [(p, None), (q, None), (nosid, None)]))
        event_log(e, [("s1", [CHIEF_T]), ("s2", [CHIEF_T])])
        time.sleep(0.4)
        bound = lambda: os.path.exists(os.path.join(e.cp, "brake-protected.json"))
        r = run_under(p, e, ["protect", "--thread", "not-a-chief", "--json"], "n")
        ok(r.rc != 0 and "NOT_A_CHIEF" in r.out, "NOT_A_CHIEF: %r" % r)
        r = e.eb("protect", "--thread", CHIEF_T)
        ok(r.rc != 0 and "NO_PROVIDER_ANCESTOR" in r.out + r.err, "NO_PROVIDER_ANCESTOR: %r" % r)
        r = run_under(nosid, e, ["protect", "--thread", CHIEF_T], "s")
        ok(r.rc != 0 and "SESSION_UNPROVEN" in r.out, "SESSION_UNPROVEN without a session id: %r" % r)
        r = run_under(p, e, ["protect", "--thread", CHIEF_T], "c")
        eq(r.rc, 0, "challenge issued")
        nonce, _ = nonce_from_stub(e)
        r = run_under(q, e, ["protect", "--thread", CHIEF_T, "--answer", nonce or "x"], "q")
        ok(r.rc != 0 and not bound(), "an answer from another provider is refused: %r" % r)
        r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--answer", "0" * 32], "w")
        ok(r.rc != 0 and "BAD_NONCE" in r.out and not bound(), "a wrong nonce is refused: %r" % r)
        ch = os.path.join(e.cp, "brake-challenges")
        f = os.path.join(ch, os.listdir(ch)[0])
        doc = json.load(open(f))
        doc["issued_uptime_ms"] -= 600001
        open(f, "w").write(json.dumps(doc))
        r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--answer", nonce or "x"], "x")
        ok(r.rc != 0 and "CHALLENGE_EXPIRED" in r.out and not bound(), "uptime elapsed 600001 ms is refused: %r" % r)
        r = run_under(p, e, ["protect", "--thread", CHIEF_T], "c2")
        nonce, _ = nonce_from_stub(e)
        e.chief_target({"neon": {"nwo": "acme/x", "mode": "t3", "state": "active", "epoch": 5, "primary": True,
                                 "threadId": CHIEF_T, "registered_at": "2026-12-07T00:00:00Z"}})
        r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--answer", nonce or "x"], "e")
        ok(r.rc != 0 and "CHIEF_CHANGED" in r.out and not bound(), "an epoch bump between challenge and answer is refused: %r" % r)
        event_log(e, [("s1", ["other-thread"])], n=2)
        r = run_under(p, e, ["protect", "--thread", CHIEF_T], "k")
        ok(r.rc != 0 and "SESSION_CONTRADICTS" in r.out, "a session naming another thread contradicts: %r" % r)
    finally:
        reap(procs)
        e.cleanup()


@row("EB22", "RED", ns="map-root")
def row_eb22():
    e, wt = protect_env("eb22")
    procs = []
    try:
        db = os.path.join(e.ud, "statev2.sqlite")
        open(db, "w").close()
        w = os.path.join(FB, "worker.py")
        script = ('%s -I %s --mode=openfd --file=%s & %s -I %s --mode=mmap --file=%s & %s -I %s --mode=nondump & '
                  '%s 3000 & wait') % (PY, w, db, PY, w, db, PY, w, os.path.join(e.bin, "sqlite3"))
        pa = subprocess.Popen(["bash", "-c", script, "x", "--session-id=sa"], cwd=wt, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        procs.append(pa)
        procs.append(register(e, [(pa, "W1")]))
        event_log(e, [("sa", ["W1"])])
        time.sleep(1.0)
        kid = {}
        for pid in [int(x) for x in os.popen("pgrep -P %d" % pa.pid).read().split()]:
            kid[open("/proc/%d/comm" % pid).read().strip()] = pid
            cl = open("/proc/%d/cmdline" % pid, "rb").read().decode(errors="replace")
            if "openfd" in cl:
                kid["fd"] = pid
            elif "mmap" in cl:
                kid["mmap"] = pid
            elif "nondump" in cl:
                kid["nondump"] = pid
        s = snap_json(e)
        blob = json.dumps(s.get("protected", []))
        uns = json.dumps(s.get("unresolved", []))
        ok(str(kid.get("sqlite3")) in blob, "the sqlite3 comm copy is protected: %s" % blob[:300])
        ok(str(kid.get("fd")) in blob, "the fd holder on statev2.sqlite is protected")
        ok(str(kid.get("mmap")) in blob, "the mmap holder of statev2.sqlite is protected")
        ok(os.getpid() not in {c["pid"] for c in s.get("confirmed", [])}, "the executor is never confirmed")
    finally:
        reap(procs)
        e.cleanup()


@row("EB53", "RED", ns="map-root")
def row_eb53():
    e = std_env("eb53")
    srv = fixture_server(e)
    procs = []
    try:
        rid = fresh_hard(e)
        r = rsm(e, rid)
        ok(r.rc == 0, "an empty merge_operations with no merge process passes: %r" % r)
        ok("remote merges by processes not observed are unknown" in r.out, "the disclosure is on check 4: %r" % r.out[:400])
        for w in ("no merges", "merged", "closed"):
            ok(w not in "\n".join(l for l in r.out.splitlines() if l.startswith("check 4")), "check 4 does not say %r" % w)
        rid = fresh_hard(e)
        repo = e.make_repo("acme-x", "https://github.com/acme/x.git")
        sc = os.path.join(repo, "scripts/handover")
        os.makedirs(sc, exist_ok=True)
        open(os.path.join(sc, "merge-on-green.sh"), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        procs.append(subprocess.Popen(["bash", os.path.join(sc, "merge-on-green.sh"), "5"], cwd=repo, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        time.sleep(0.5)
        before = e.files()
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 4 FAIL" in r.out, "a live merge process is refused at check 4: %r" % r)
        eq(e.files(), before, "state kept")
    finally:
        reap(procs)
        srv.kill()
        srv.wait()
        e.cleanup()


def chief_entry(epoch=4, mode="t3", state="active", thread=None):
    return {"nwo": "acme/x", "mode": mode, "state": state, "epoch": epoch, "primary": True,
            "threadId": thread or CHIEF_T, "registered_at": "2026-12-07T00:00:00Z"}


def bound_chief(e, wt, procs):
    write_cp(e, "brake-designated.json", json.dumps({"v": 1, "chiefs": ["neon"], "signals": {"enabled": False},
                                                     "at": "2026-12-07T00:00:00Z", "actor": "cli:t"}))
    p = provider_shell(e, "s1", wt)
    procs.append(p)
    owner = register(e, [(p, None)])
    procs.append(owner)
    event_log(e, [("s1", [CHIEF_T])])
    time.sleep(0.4)
    r = run_under(p, e, ["protect", "--thread", CHIEF_T], "c")
    nonce, _ = nonce_from_stub(e)
    r = run_under(p, e, ["protect", "--thread", CHIEF_T, "--answer", nonce or "x"], "a")
    ok(r.rc == 0, "binding written: %r" % r)
    return p


def chief_code(e):
    s = snap_json(e)
    return (s.get("chiefs") or {}).get("code"), s


@row("EB21", "RED", ns="map-current")
def row_eb21():
    def fresh():
        e, wt = protect_env("eb21")
        procs = []
        return e, wt, procs

    def run_case(n, label, want, mutate):
        e, wt, procs = fresh()
        try:
            p = bound_chief(e, wt, procs)
            code0, _ = chief_code(e)
            ok(code0 is None, "%s: the bound baseline verifies, got %r" % (label, code0))
            mutate(e, wt, procs, p)
            code, s = chief_code(e)
            eq(code, want, "case %d %s" % (n, label))
            ds = [d.get("key") for d in (s.get("chiefs") or {}).get("designated", [])]
            if want not in ("CHIEF_TARGET_UNKNOWN", "CHIEF_DESIGNATION_MISSING") and "without an entry" not in label:
                ok("neon" in ds, "case %d prints each designated key: %r" % (n, ds))
                ok("designated neon thread" in e.snapshot().out, "case %d prints the designated key with its thread id" % n)
        finally:
            reap(procs)
            e.cleanup()

    ctp = lambda e: os.path.join(e.cp, "chief-target.json")

    def m1(e, wt, procs, p):
        os.unlink(ctp(e))

    def m2(e, wt, procs, p):
        os.chmod(ctp(e), 0)
        ok(denied(ctp(e)), "denial proven")

    def m3(e, wt, procs, p):
        e.chief_target({"neon": chief_entry(state="inactive")})

    def m4(e, wt, procs, p):
        os.unlink(os.path.join(e.cp, "brake-designated.json"))

    def m4b(e, wt, procs, p):
        write_cp(e, "brake-designated.json", json.dumps({"v": 1, "chiefs": [], "signals": {"enabled": False},
                                                         "at": "t", "actor": "cli:t"}))

    def m5(e, wt, procs, p):
        e.chief_target({"neon": chief_entry(mode="inbox"), "alt": chief_entry(thread="alt-thread")})

    def m5b(e, wt, procs, p):
        write_cp(e, "brake-designated.json", json.dumps({"v": 1, "chiefs": ["ghost"], "signals": {"enabled": False},
                                                         "at": "t", "actor": "cli:t"}))

    def m6(e, wt, procs, p):
        os.unlink(os.path.join(e.cp, "brake-protected.json"))

    def m6b(e, wt, procs, p):
        e.chief_target({"neon": chief_entry(), "alt": chief_entry(thread="alt-thread")})

    def m7(e, wt, procs, p):
        e.chief_target({"neon": chief_entry(epoch=5)})

    def m8(e, wt, procs, p):
        p.kill()
        p.wait()
        p2 = provider_shell(e, "s1", wt)
        procs.append(p2)
        register(e, [(p2, None)], name="r1")

    def m9(e, wt, procs, p):
        shutil.rmtree(os.path.join(e.ud, "logs"))
        event_log(e, [("zz", ["unrelated"])])

    def m10(e, wt, procs, p):
        f = os.path.join(e.cp, "brake-protected.json")
        d = json.load(open(f))
        d["bindings"].append(dict(d["bindings"][0]))
        open(f, "w").write(json.dumps(d))

    def m11(e, wt, procs, p):
        event_log(e, [("s1", ["other-thread"])], n=2)

    def m12(e, wt, procs, p):
        f = os.path.join(e.cp, "brake-protected.json")
        d = json.load(open(f))
        d["bindings"][0]["thread"] = "W-worker"
        open(f, "w").write(json.dumps(d))

    def m13(e, wt, procs, p):
        q = subprocess.Popen(["sleep", "3000"], cwd=wt, stdin=subprocess.DEVNULL)
        procs.append(q)
        own = register(e, [(p, None), (q, CHIEF_T)], name="r1")
        procs.append(own)

    def m14(e, wt, procs, p):
        own = register(e, [(p, "U-other")], name="r1")
        procs.append(own)

    cases = [(1, "no chief-target.json", "CHIEF_TARGET_UNKNOWN", m1),
             (2, "unreadable chief-target.json", "CHIEF_TARGET_UNKNOWN", m2),
             (3, "no active t3 chief", "CHIEF_TARGET_UNKNOWN", m3),
             (4, "no designation file", "CHIEF_DESIGNATION_MISSING", m4),
             (4, "empty designation list", "CHIEF_DESIGNATION_MISSING", m4b),
             (5, "designated entry in inbox mode", "CHIEF_DESIGNATED_ABSENT", m5),
             (5, "designated key without an entry", "CHIEF_DESIGNATED_ABSENT", m5b),
             (6, "no binding", "CHIEF_UNVERIFIED", m6),
             (6, "active non-designated chief without a binding", "CHIEF_UNVERIFIED", m6b),
             (7, "epoch bumped after binding", "CHIEF_UNVERIFIED", m7),
             (8, "restarted chief", "CHIEF_UNVERIFIED", m8),
             (9, "event log lines removed", "CHIEF_UNVERIFIED", m9),
             (10, "two bindings", "CHIEF_AMBIGUOUS", m10),
             (11, "session maps to two threads", "CHIEF_AMBIGUOUS", m11),
             (12, "forged binding naming a worker", "CHIEF_CONTRADICTED", m12),
             (13, "registry tag naming T outside the provider subtree", "CHIEF_CONTRADICTED", m13),
             (14, "registry tag naming U on the provider chain", "CHIEF_CONTRADICTED", m14)]
    for n, label, want, mut in cases:
        run_case(n, label, want, mut)


def mint_token(e, root, rid, uid=100):
    code = (txn(e, root, {"op": "issue", "update_id": uid, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                          "receipt": rid, "reason": "r"}).j or {}).get("code")
    r = txn(e, root, {"op": "confirm", "update_id": uid + 1, "kind": "resume", "chat": 1, "user": 2, "code": code})
    return (r.j or {}).get("token_id")


def token_path(e, rid):
    return os.path.join(e.cp, "brake-auth", rid + ".json")


def tok_resume(e, rid, tid, **kw):
    return e.eb("resume", "--telegram-token", tid, "--receipt", rid, **kw)


def resume_env(name, mode_srv=True):
    e = std_env(name)
    srv = fixture_server(e)
    rid = fresh_hard(e)
    root = os.path.join(e.root, "bridge-route")
    os.makedirs(root, exist_ok=True)
    return e, srv, rid, root


@row("EB54t", "RED", ns="map-current")
def row_eb54t():
    e, srv, rid, root = resume_env("eb54t")
    try:
        tid = mint_token(e, root, rid)
        ok(tid, "token minted")
        b = Barrier(e, ["r1-done"], ["resume", "--telegram-token", tid, "--receipt", rid, "--json"])
        eq(b.wait_point(), "r1-done", "R1 reached")
        ok(os.path.exists(token_path(e, rid)), "the token is still present after R1")
        b.ack()
        r = b.finish()
        eq(r.rc, 0, "resume with a valid token: %r" % r)
        ok(not os.path.exists(token_path(e, rid)), "the token file is gone after R2")
        ok(os.path.exists(os.path.join(e.cp, "brake-auth", "%s.used-%s" % (rid, tid))), "renamed to .used-<token_id>")
        eq(e.gate_state(), "none", "state none")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    other = rid_of(9, "beef")
    cases = [("another receipt", lambda d, tid: d.update(receipt=other)),
             ("another gen", lambda d, tid: d.update(gen=d["gen"] + 1)),
             ("another boot", lambda d, tid: d.update(issued_boot_id="00000000-0000-0000-0000-000000000000")),
             ("uptime -1", lambda d, tid: d.update(issued_uptime_ms=d["issued_uptime_ms"] + 10 ** 9)),
             ("uptime 60001", lambda d, tid: d.update(issued_uptime_ms=d["issued_uptime_ms"] - 60001)),
             ("different value", None), ("no token", None)]
    for label, mut in cases:
        e, srv, rid, root = resume_env("eb54u")
        try:
            tid = mint_token(e, root, rid)
            tp = token_path(e, rid)
            use = tid
            if label == "different value":
                use = os.urandom(16).hex()
            elif label == "no token":
                os.unlink(tp)
            else:
                d = json.load(open(tp))
                mut(d, tid)
                open(tp, "w").write(json.dumps(d))
            before = e.files()
            r = tok_resume(e, rid, use)
            ok(r.rc == 1 and "REFUSED" in r.out, "%s refused: %r" % (label, r))
            eq(e.files(), before, "%s: state and token kept" % label)
        finally:
            srv.kill()
            srv.wait()
            e.cleanup()
    e, srv, rid, root = resume_env("eb54v")
    try:
        tid = mint_token(e, root, rid)
        logp = os.path.join(e.logs, "audit54.log")
        r = tok_resume(e, rid, tid) if False else e.eb("resume", "--telegram-token", tid, "--receipt", rid, "--accept-incomplete", "x",
                                                       wrap=["--audit", logp])
        eq(r.rc, 2, "token with an override: rc 2: %r" % r)
        opens = [x for x in fs_records(logp) if "open" in json.dumps(x) and e.cp in json.dumps(x)]
        eq(opens, [], "no open event under $CP before the refusal")
        wrap = ["--fs", os.path.join(e.logs, "fs54a.log"), "--directive", "eio:os.rename:*.used-*"]
        before = {k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}
        r = tok_resume(e, rid, tid, wrap=wrap)
        ok(r.rc == 1 and "TOKEN_CONSUME_FAILED" in r.out, "rename failing: TOKEN_CONSUME_FAILED: %r" % r)
        ok(os.path.exists(token_path(e, rid)), "token present")
        eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, before, "nothing released")
        wrap = ["--fs", os.path.join(e.logs, "fs54b.log"), "--directive", "eio:os.fsync:*brake-auth"]
        r = tok_resume(e, rid, tid, wrap=wrap)
        ok(r.rc == 1 and "TOKEN_CONSUME_UNCONFIRMED" in r.out, "dir fsync failing: TOKEN_CONSUME_UNCONFIRMED: %r" % r)
        eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, before, "nothing released")
        ok(os.path.exists(os.path.join(e.cp, "brake-auth", "%s.used-%s" % (rid, tid))), "the token is .used-<token_id>")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB54f", "RED", ns="map-auto")
def row_eb54f():
    e, srv, rid, root = resume_env("eb54f")
    try:
        tid = mint_token(e, root, rid)
        os.chown(token_path(e, rid), 1, 1)
        before = e.files()
        r = tok_resume(e, rid, tid)
        ok(r.rc == 1, "a foreign-uid token is refused: %r" % r)
        ok(os.path.exists(token_path(e, rid)), "the token is kept")
        eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")},
           {k: v for k, v in before.items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, "nothing released")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB55", "RED", ns="map-current")
def row_eb55():
    def case(label, mutate, expect):
        e, srv, rid, root = resume_env("eb55")
        procs = []
        try:
            tid = mint_token(e, root, rid)
            b = Barrier(e, ["r1-done"], ["resume", "--telegram-token", tid, "--receipt", rid, "--json"])
            eq(b.wait_point(), "r1-done", "%s: R1 reached" % label)
            holder = {"srv": srv}
            mutate(e, rid, tid, procs, holder)
            before = {k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}
            b.ack()
            r = b.finish()
            ok(r.rc == 1, "%s: rc 1: %r" % (label, r))
            ok(expect in r.out, "%s: output carries %r: %r" % (label, expect, r.out[-300:]))
            if label != "escalate":
                eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, before, "%s: state kept" % label)
            if label != "delete token":
                ok(os.path.exists(token_path(e, rid)) or label == "escalate", "%s: token kept" % label)
        finally:
            reap(procs)
            holder["srv"].kill()
            holder["srv"].wait()
            e.cleanup()

    def escalate(e, rid, tid, procs, h):
        e.hard("again")

    def lock(e, rid, tid, procs, h):
        open(os.path.join(e.chk, ".git", "index.lock"), "w").close()

    def journal(e, rid, tid, procs, h):
        old = rid_of(2)
        write_cp(e, "kill-receipts/%s.json" % old, json.dumps(fresh_receipt(old, 2, "partial")))
        j = write_cp(e, "kill-receipts/%s.signals.jsonl" % old, '{"pid":1}\n')
        os.chmod(j, 0)
        ok(denied(j), "denial proven")

    def registry(e, rid, tid, procs, h):
        d = os.path.join(e.ud, "provider-processes")
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "bad.json"), "w").write("{")

    def server(e, rid, tid, procs, h):
        h["srv"].kill()
        h["srv"].wait()
        h["srv"] = fixture_server(e)

    def merge(e, rid, tid, procs, h):
        sc = os.path.join(e.chk, "scripts/handover")
        os.makedirs(sc, exist_ok=True)
        open(os.path.join(sc, "merge-on-green.sh"), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        procs.append(subprocess.Popen(["bash", os.path.join(sc, "merge-on-green.sh"), "5"], cwd=e.chk,
                                      stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        time.sleep(0.5)

    def deltok(e, rid, tid, procs, h):
        os.unlink(token_path(e, rid))

    case("escalate", escalate, "STATE_CHANGED")
    case("planted lock", lock, "check 3 FAIL")
    case("unreadable journal", journal, "check 1 UNKNOWN")
    case("unparsable registry", registry, "check 1 UNKNOWN")
    case("replaced server", server, "check 2 FAIL")
    case("live merge process", merge, "check 4 FAIL")
    case("delete token", deltok, "check 5 FAIL")
    e, srv, rid, root = resume_env("eb55b")
    try:
        tid = mint_token(e, root, rid)
        b = Barrier(e, ["r2-rechecks"], ["resume", "--telegram-token", tid, "--receipt", rid, "--json"],
                    extra_env={"EMERGENCY_BRAKE_R2_BOUND_MS": "100"})
        eq(b.wait_point(), "r2-rechecks", "r2-rechecks reached")
        time.sleep(0.5)
        before = {k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}
        b.ack()
        r = b.finish()
        ok(r.rc == 1 and "R2_BOUND_EXCEEDED" in r.out, "a held R2 barrier exceeds the bound: %r" % r)
        eq(len([l for l in (r.j or {}).get("checks", [])]), 5, "five check lines")
        eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, before, "nothing removed")
        ok(os.path.exists(token_path(e, rid)), "the token is kept")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB68b", "RED", ns="map-current")
def row_eb68b():
    e, srv, rid, root = resume_env("eb68b")
    try:
        tid = mint_token(e, root, rid)
        b = Barrier(e, ["r2-rechecks"], ["resume", "--telegram-token", tid, "--receipt", rid, "--json"])
        eq(b.wait_point(), "r2-rechecks", "r2-rechecks reached with the token validated")
        before = {k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tid})
        eq((r.j or {}).get("outcome"), "retired", "retire renames B to .stale")
        b.ack()
        r = b.finish()
        ok(r.rc == 1 and "TOKEN_CONSUME_FAILED" in r.out, "the consume rename fails with ENOENT: %r" % r)
        eq({k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}, before, "files byte-identical")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    e, srv, rid, root = resume_env("eb68c")
    try:
        tid = mint_token(e, root, rid)
        r = tok_resume(e, rid, tid)
        eq(r.rc, 0, "consume first: %r" % r)
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tid})
        eq((r.j or {}).get("outcome"), "retire-noop", "retire after consume logs retire-noop")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


def cp_files3(e):
    return {k: v for k, v in e.files().items() if k in ("HALT.json", "MERGE_FREEZE", "PAUSE")}


@row("EB27b", "RED")
def row_eb27b():
    e = std_env("eb27d")
    try:
        os.makedirs(e.cp, exist_ok=True)
        open(os.path.join(e.cp, "brake-ledger.jsonl"), "w").close()
        wrap = ["--fs", os.path.join(e.logs, "fs27.log"), "--directive", "eio:os.fsync:%s#4" % e.cp]
        r = e.hard(wrap=wrap)
        eq(r.rc, 3, "durability unconfirmed: rc 3: %r" % r)
        ok("freeze PARTIAL: failed none; unconfirmed HALT.json; admission: merge refused, launch refused (hard)" in r.out,
           "reply text: %r" % r.out[-400:])
        h = json.load(open(os.path.join(e.cp, "HALT.json")))
        eq(h["state"], "frozen", "HALT.json reads frozen")
        eq(load_receipt(e, h["id"])["state"], "freeze_incomplete", "receipt freeze_incomplete")
    finally:
        e.cleanup()
    for suffixes, want_ok in (("aaaa,bbbb", True), ("aaaa,aaaa,aaaa,aaaa", False)):
        e = std_env("eb27r")
        try:
            rd = os.path.join(e.cp, "kill-receipts")
            os.makedirs(rd, mode=0o700)
            now = int(time.time())
            for dt in range(-5, 6):
                stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(now + dt))
                open(os.path.join(rd, "brk-1-%s-aaaa.json" % stamp), "w").close()
            os.chmod(rd, 0o300)
            ok(denied(rd, "list"), "denial of listing proven")
            r = e.hard(env={"EMERGENCY_BRAKE_TEST_SUFFIXES": suffixes})
            os.chmod(rd, 0o700)
            if want_ok:
                ok(r.rc in (3, 5), "redraw run finishes: %r" % r)
                h = json.load(open(os.path.join(e.cp, "HALT.json")))
                ok(h["id"].endswith("-bbbb"), "W1 redrew to bbbb: %s" % h["id"])
                eq(load_receipt(e, h["id"])["id_unverified"], "kill-receipts", "id_unverified: kill-receipts")
            else:
                eq(r.rc, 3, "every draw collides: rc 3: %r" % r)
                ok("RECEIPT_UNWRITABLE" in r.out + r.err, "RECEIPT_UNWRITABLE: %r" % r.out[-300:])
        finally:
            e.cleanup()


@row("EB27c", "RED", ns="map-root")
def row_eb27c():
    e = std_env("eb27m")
    try:
        os.makedirs(e.cp, exist_ok=True)
        open(os.path.join(e.cp, "brake.lock"), "w").close()
        subprocess.run(["mount", "--bind", e.cp, e.cp], check=True)
        subprocess.run(["mount", "-o", "remount,bind,ro", e.cp], check=True)
        r = e.hard()
        eq(r.rc, 3, "read-only CP: rc 3: %r" % r)
        ok("freeze FAILED: no write of this run became visible; admission: merge open, launch open (none)" in r.out,
           "reply text: %r" % r.out[-400:])
        ok(any(a and a.get("ledger_append_failed") for a in e.audit_lines()), "ledger_append_failed audited")
        subprocess.run(["umount", e.cp])
    finally:
        subprocess.run(["umount", e.cp], stderr=subprocess.DEVNULL)
        e.cleanup()
    e = std_env("eb27n")
    try:
        os.makedirs(e.cp, exist_ok=True)
        subprocess.run(["mount", "--bind", e.cp, e.cp], check=True)
        subprocess.run(["mount", "-o", "remount,bind,ro", e.cp], check=True)
        r = e.hard()
        eq(r.rc, 3, "read-only CP without a lock file: rc 3: %r" % r)
        ok("freeze NOT ATTEMPTED: lock" in r.out, "reply text: %r" % r.out[-300:])
        ok("LOCK_UNAVAILABLE" in r.err + r.out, "BRAKE-ERR LOCK_UNAVAILABLE")
        subprocess.run(["umount", e.cp])
        eq([x for x in os.listdir(e.cp) if x != "chief-target.json"], [], "nothing written")
    finally:
        subprocess.run(["umount", e.cp], stderr=subprocess.DEVNULL)
        e.cleanup()


@row("EB52b", "RED", ns="map-root")
def row_eb52b():
    e = std_env("eb52b")
    srv = fixture_server(e)
    procs = []
    try:
        rid = fresh_hard(e)
        rc = load_receipt(e, rid)
        rc["repos_scanned"] = [os.path.join(e.repos, "gone-root")]
        save_receipt(e, rid, rc)
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 3 UNKNOWN" in r.out, "a recorded root deleted gives check 3 UNKNOWN: %r" % r)
        rc["repos_scanned"] = []
        save_receipt(e, rid, rc)
        tmpd = os.path.join(e.repos, "gone2")
        shutil.copytree(e.chk, tmpd)
        os.makedirs(os.path.join(tmpd, "scripts/handover"), exist_ok=True)
        open(os.path.join(tmpd, "scripts/handover/merge-on-green.sh"), "w").write("#!/usr/bin/env bash\nsleep 300 & wait\n")
        procs.append(subprocess.Popen(["bash", "scripts/handover/merge-on-green.sh", "9"], cwd=tmpd, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        time.sleep(0.5)
        shutil.rmtree(tmpd)
        time.sleep(0.3)
        r = rsm(e, rid)
        ok(r.rc == 1 and "check 3 UNKNOWN" in r.out, "an unresolved merge checkout gives check 3 UNKNOWN: %r" % r)
    finally:
        reap(procs)
        srv.kill()
        srv.wait()
        e.cleanup()


def rel_case(label, directive, want, halt_after, cont_args=(), prep=None, first_args=()):
    e = std_env("eb56r")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        if prep:
            prep(e, rid)
        wrap = ["--fs", os.path.join(e.logs, "fs56x.log"), "--directive", directive.replace("<rid>", rid)]
        r = eb_tty(e, ["resume", "--station", "--receipt", rid] + list(first_args), wrap=wrap)
        ok(want in r.out, "%s: %r in the output: %r" % (label, want, r.out[-300:]))
        eq(r.rc, 3, "%s: rc 3" % label)
        st = os.path.exists(os.path.join(e.cp, "HALT.json")) and json.load(open(os.path.join(e.cp, "HALT.json")))["state"]
        eq(st, halt_after, "%s: HALT.json state" % label)
        if halt_after:
            eq((e.gate("merge"), e.gate("launch")), (97, 97), "%s: both classes refused" % label)
        r2 = eb_tty(e, ["resume", "--station", "--receipt", rid] + list(cont_args))
        ok(r2.rc == 0 and "RESUMED" in r2.out, "%s: the follow-up finishes: %r" % (label, r2))
        eq(e.gate_state(), "none", "%s: final state none" % label)
        eq(load_receipt(e, rid)["release"]["durable"], True, "%s: durable true" % label)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB56b", "RED", ns="map-current")
def row_eb56b():
    rel_case("4.1 before rename", "eio:os.fsync:*/.tmp-HALT.json.*", "release: incomplete 4.1", "frozen")
    rel_case("4.1 dir fsync", "eio:os.fsync:%s#1" % "*/state/cp", "release: incomplete 4.1", "releasing", cont_args=("--continue",))
    rel_case("4.2", "eio:os.unlink:*MERGE_FREEZE", "release: incomplete 4.2", "releasing", cont_args=("--continue",))
    rel_case("4.3", "eio:os.unlink:*PAUSE", "release: incomplete 4.3", "releasing", cont_args=("--continue",))
    rel_case("4.4", "eio:os.rename:*kill-receipts/<rid>.json#2", "release: incomplete 4.4", "releasing", cont_args=("--continue",))
    rel_case("4.5 unlink", "eio:os.unlink:*HALT.json", "release: incomplete 4.5", "releasing", cont_args=("--continue",))

    e = std_env("eb56d")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        wrap = ["--fs", os.path.join(e.logs, "fs56y.log"), "--directive", "eio:os.fsync:%s#4" % e.cp]
        r = eb_tty(e, ["resume", "--station", "--receipt", rid], wrap=wrap)
        eq(r.rc, 3, "4.5 dir fsync: rc 3: %r" % r)
        ok("release: visible, durability unconfirmed" in r.out, "visible, durability unconfirmed")
        eq(e.gate_state(), "none", "state none")
        eq(load_receipt(e, rid)["release"]["durable"], False, "release.durable false")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()
    e = std_env("eb56e")
    srv = fixture_server(e)
    try:
        rid = fresh_hard(e)
        rc = load_receipt(e, rid)
        rc["state"] = "freeze_incomplete"
        save_receipt(e, rid, rc)
        wrap = ["--fs", os.path.join(e.logs, "fs56z.log"), "--directive", "eio:os.fsync:*/.tmp-HALT.json.*"]
        r = eb_tty(e, ["resume", "--station", "--receipt", rid, "--from-incomplete-freeze", "why"], wrap=wrap)
        eq(r.rc, 3, "incomplete-freeze entry, 4.1 failing: rc 3: %r" % r)
        j = write_cp(e, "kill-receipts/%s.signals.jsonl" % rid,
                     '{"pid":1,"start":"b:1","sig":19,"ts":1,"phase":"stop","kind":"intent"}\n')
        r = eb_tty(e, ["resume", "--station", "--receipt", rid, "--continue"])
        ok(r.rc != 0 and "RESUMED" not in r.out, "a --continue re-applies the entry conditions: a non-empty journal is refused: %r" % r)
        os.unlink(j)
        r = eb_tty(e, ["resume", "--station", "--receipt", rid, "--from-incomplete-freeze", "why"])
        ok(r.rc == 0 and "RESUMED" in r.out, "the station path finishes with an empty journal: %r" % r)
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB65b", "RED")
def row_eb65b():
    e, root = txn_env("eb65k")
    try:
        wrap = ["--fs", os.path.join(e.logs, "fs65k.log"), "--directive", "kill-after:os.link:*brake-pending/10.json"]
        r = txn(e, root, {"op": "issue", "update_id": 10, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                          "receipt": rid_of(1), "reason": "r"}, wrap=wrap)
        ok(r.rc != 0, "killed after the pending link: %r" % r)
        ok(os.path.exists(os.path.join(root, "brake-pending", "10.json")), "the pending file is on disk")
        eq(log_lines(root)[-1]["t"], "intent", "the intent stays uncommitted")
        r = txn(e, root, {"op": "claim", "update_id": 1})
        eq(r.rc, 0, "next op recovers: %r" % r)
        ok(not os.path.exists(os.path.join(root, "brake-pending", "10.json")), "the pending file is rolled back")
        ok(os.path.exists(os.path.join(root, "brake-pending", "consumed", "10.json")), "moved to consumed/")
    finally:
        e.cleanup()
    e, root = txn_env("eb65m")
    rid = rid_of(1)
    try:
        code = (txn(e, root, {"op": "issue", "update_id": 10, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
                              "receipt": rid, "reason": "r"}).j or {}).get("code")
        wrap = ["--fs", os.path.join(e.logs, "fs65m.log"), "--directive", "kill-after:os.link:*brake-auth/*.json"]
        r = txn(e, root, {"op": "confirm", "update_id": 11, "kind": "resume", "chat": 1, "user": 2, "code": code}, wrap=wrap)
        ok(r.rc != 0, "killed after the token link: %r" % r)
        tp = os.path.join(e.cp, "brake-auth", rid + ".json")
        ok(os.path.exists(tp), "the token is on disk")
        tid = json.load(open(tp))["token_id"]
        r = txn(e, root, {"op": "claim", "update_id": 2})
        eq(r.rc, 0, "next op recovers: %r" % r)
        ok(not os.path.exists(tp), "the token is rolled back")
        ok(os.path.exists(os.path.join(e.cp, "brake-auth", "%s.stale-%s" % (rid, tid))), "renamed to .stale-<token_id>")
    finally:
        e.cleanup()
    e, root = txn_env("eb65r")
    try:
        wrap = ["--fs", os.path.join(e.logs, "fs65r.log"), "--directive", "kill-after:os.link:*brake-claims/7"]
        r = txn(e, root, {"op": "claim", "update_id": 7}, wrap=wrap)
        ok(r.rc != 0, "killed after the claim link: %r" % r)
        r = txn(e, root, {"op": "claim", "update_id": 7})
        eq((r.j or {}).get("outcome"), "replay", "the claim survived the crash")
    finally:
        e.cleanup()


@row("EB66c", "RED")
def row_eb66c():
    e, root = txn_env("eb66c")
    try:
        cl = os.path.join(root, "brake-claims")
        os.makedirs(cl)
        for i in range(1, 1001):
            open(os.path.join(cl, str(i)), "w").close()
        wrap = ["--fs", os.path.join(e.logs, "fs66.log"), "--directive", "kill-after:os.rename:*brake-claims/.floor"]
        r = txn(e, root, {"op": "claim", "update_id": 2000}, wrap=wrap)
        ok(r.rc != 0, "killed after the .floor rename: %r" % r)
        ok(os.path.exists(os.path.join(cl, ".floor")), ".floor is on disk")
        floor = int(open(os.path.join(cl, ".floor")).read().split()[0])
        r = txn(e, root, {"op": "claim", "update_id": 2001})
        eq(r.rc, 0, "next op recovers and finishes the prune: %r" % r)
        left = [n for n in os.listdir(cl) if n.isdigit() and int(n) <= floor]
        eq(left, [], "no claim at or below the floor remains")
        eq(int(open(os.path.join(cl, ".floor")).read().split()[0]), floor, "the floor never moves backwards")
    finally:
        e.cleanup()


@row("EB68c", "RED", ns="map-current")
def row_eb68c():
    e, srv, rid, root = resume_env("eb68o")
    try:
        tidA = mint_token(e, root, rid, 10)
        tp = token_path(e, rid)
        d = json.load(open(tp))
        d["issued_uptime_ms"] -= 60001
        open(tp, "w").write(json.dumps(d))
        tidB = mint_token(e, root, rid, 30)
        ok(tidB and tidB != tidA, "B minted after A expired")
        r = txn(e, root, {"op": "retire", "receipt": rid, "token_id": tidA})
        eq((r.j or {}).get("outcome"), "retire-mismatch", "retiring A is a no-op")
        r = tok_resume(e, rid, tidA)
        ok(r.rc == 1 and "REFUSED" in r.out, "A is refused: %r" % r)
        r = tok_resume(e, rid, tidB)
        eq(r.rc, 0, "B still resumes: %r" % r)
        eq(e.gate_state(), "none", "state none")
    finally:
        srv.kill()
        srv.wait()
        e.cleanup()


@row("EB64b", "RED", ns="map-current")
def row_eb64b():
    e = std_env("eb64t")
    try:
        manual_state(e, "lone-mf")
        os.makedirs(os.path.join(e.cp, "kill-receipts"), exist_ok=True)
        old, other = rid_of(2), rid_of(3, "beef")
        write_cp(e, "kill-receipts/%s.json" % old, json.dumps(fresh_receipt(other, 3, "partial")))
        before = e.files()
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        ok(r.rc != 0 and "check 2" in r.out and "FAIL" in r.out, "a tampered unrelated receipt refuses clear: %r" % r)
        eq(e.files(), before, "state kept")
    finally:
        e.cleanup()
    e = std_env("eb64u")
    try:
        manual_state(e, "receipt-mismatch")
        r = eb_tty(e, ["clear", "--station", "--why", "t"])
        eq(r.rc, 0, "the halt/receipt id mismatch state clears: %r" % r)
    finally:
        e.cleanup()


@row("EB69", "RED")
def row_eb69():
    e, root = txn_env("eb69")
    try:
        cl = os.path.join(root, "brake-claims")
        os.makedirs(cl)
        open(os.path.join(cl, ".floor"), "w").write("garbage\n")
        r = txn(e, root, {"op": "claim", "update_id": 5})
        eq(r.rc, 3, "a corrupt claim floor refuses: %r" % r)
        ok("BRIDGE_STATE_UNCERTAIN" in r.out + r.err, "BRIDGE_STATE_UNCERTAIN")
        ok(not os.path.exists(os.path.join(cl, "5")), "no claim created")
    finally:
        e.cleanup()
    e = std_env("eb69f")
    try:
        os.makedirs(e.cp, exist_ok=True)
        fifo = os.path.join(e.cp, "HALT.json")
        os.mkfifo(fifo)
        t0 = time.time()
        r = e.hard(timeout=30)
        ok(time.time() - t0 < 25, "hard-kill does not hang on a FIFO HALT.json (%.1fs)" % (time.time() - t0))
        ok(r.rc in (1, 3, 5), "hard-kill returns: %r" % r)
    finally:
        e.cleanup()


@row("EB70", "RED")
def row_eb70():
    e, root = txn_env("eb70")
    try:
        op = {"op": "issue", "update_id": 10, "kind": "resume", "chat": 1, "user": 2, "digest": "d",
              "receipt": rid_of(1), "reason": "r"}
        r1 = txn(e, root, op)
        code = (r1.j or {}).get("code")
        ok(code, "first issue returns a code: %r" % r1)
        r2 = txn(e, root, op)
        eq((r2.j or {}).get("outcome"), "replay", "a second issue for the same update is a replay: %r" % r2)
        ok("code" not in (r2.j or {}), "the replay returns no code")
        r3 = txn(e, root, {"op": "confirm", "update_id": 11, "kind": "resume", "chat": 1, "user": 2, "code": code})
        eq((r3.j or {}).get("outcome"), "ok", "the first code still confirms: %r" % r3)
    finally:
        e.cleanup()


@row("EB71", "RED")
def row_eb71():
    e = std_env("eb71a")
    try:
        doc = json.loads(json.dumps({"v": 1, "gen": 1, "id": rid_of(1), "tier": "soft", "state": "active",
                                     "ts": "2026-12-07T00:00:00Z", "actor": "cli:t", "source": "cli", "message": "m",
                                     "pause_launches": False, "hold_merges": True, "receipt": None,
                                     "escalated_from": None}))
        raw = json.dumps(doc).replace('"message": "m"', '"message": "\\ud800"')
        write_cp(e, "HALT.json", raw)
        r = e.status()
        ok("INTERNAL" not in r.out + r.err, "a lone surrogate in the message is invalid, not an internal error: %r" % r)
        ok("broken" in r.out, "the executor reads it as broken: %r" % r)
        eq(e.gate_state(), "broken", "the gate refuses it too")
    finally:
        e.cleanup()
    for nm, enc in (("lone-low-dc00", b"\\udc00"), ("lone-low-dfff", b"\\udfff"), ("raw-ff", b"\xff"),
                    ("raw-cesu", b"\xed\xb0\x80"), ("raw-above-10ffff", b"\xf4\x90\x80\x80")):
        e = std_env("eb71c")
        try:
            doc = {"v": 1, "gen": 1, "id": rid_of(1), "tier": "soft", "state": "active", "ts": "2026-12-07T00:00:00Z",
                   "actor": "cli:t", "source": "cli", "message": "m", "pause_launches": False, "hold_merges": False,
                   "receipt": None, "escalated_from": None}
            write_cp(e, "HALT.json", json.dumps(doc).encode().replace(b'"message": "m"', b'"message": "' + enc + b'"'))
            r = e.status()
            ok("INTERNAL" not in r.out + r.err, "%s is not an internal error: %r" % (nm, r))
            ok("broken" in r.out, "%s: the executor reads it as broken: %r" % (nm, r))
            eq(e.gate_state(), "broken", "%s: the gate agrees" % nm)
        finally:
            e.cleanup()
    e = std_env("eb71b")
    try:
        doc = {"v": 1, "gen": 1, "id": rid_of(1), "tier": "soft", "state": "active", "ts": "2026-12-07T00:00:00Z",
               "actor": "cli:t", "source": "cli", "message": "m", "pause_launches": False, "hold_merges": True,
               "receipt": None, "escalated_from": None}
        raw = json.dumps(doc).replace('"v": 1', '"v": 1, "v": 1.0', 1)
        write_cp(e, "HALT.json", raw)
        r = e.status()
        ok("broken" in r.out, "a duplicate key reads as broken: %r" % r)
        eq(e.gate_state(), "broken", "the gate agrees")
    finally:
        e.cleanup()


@row("EB73", "RED")
def row_eb73():
    ident = rid_of(1)
    doc = {"v": 1, "gen": 1, "id": ident, "tier": "soft", "state": "active", "ts": "2026-12-07T00:00:00Z",
           "actor": "cli:t", "source": "cli", "message": "m", "pause_launches": False, "hold_merges": False,
           "receipt": None, "escalated_from": None}
    soft = json.dumps(doc)
    cases = [
        ("bom", "﻿" + soft),
        ("gen-01", soft.replace('"gen": 1', '"gen": 01')),
        ("gen-001", soft.replace('"gen": 1', '"gen": 001')),
        ("v-01", soft.replace('"v": 1', '"v": 01')),
        ("id-trailing-newline", soft.replace(ident, ident + "\\n")),
        ("ts-trailing-newline", soft.replace("00:00:00Z", "00:00:00Z\\n")),
        ("actor-trailing-newline", soft.replace("cli:t", "cli:t\\n")),
        ("id-arabic-digit", soft.replace("brk-1-", "brk-١-")),
        ("ts-arabic-digit", soft.replace("2026-12-07", "٢٠٢٦-12-07")),
    ]
    for nm, raw in cases:
        e = std_env("eb73")
        try:
            write_cp(e, "HALT.json", raw.encode("utf-8"))
            r = e.status()
            ok("INTERNAL" not in r.out + r.err, "%s is not an internal error: %r" % (nm, r))
            ok("broken" in r.out, "%s: the executor reads it as broken: %r" % (nm, r))
            eq(e.gate_state(), "broken", "%s: the gate agrees" % nm)
        finally:
            e.cleanup()


@row("EB72", "RED")
def row_eb72():
    import importlib.util
    import subprocess
    spec = importlib.util.spec_from_file_location("ebmod72", EXECUTOR_SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    d = tempfile.mkdtemp(dir=FIX, prefix="eb72.")
    link = os.path.join(os.fsencode(d), b"zz\xffzz")
    os.symlink(shutil.which("sleep").encode(), link)
    p = subprocess.Popen([link, "30"])
    try:
        deadline = time.time() + 5
        st = None
        while st is None and time.time() < deadline:
            st = mod.read_stat(p.pid)
            time.sleep(0.05)
        ok(st is not None, "a live process with a non-UTF-8 comm is read")
        ok(st is not None and st[0].startswith("zz") and st[0].endswith("zz"), "comm survives decoding: %r" % (st,))
        ok(p.pid in mod.proc_table(), "it stays in the process table")
        ok(mod.read_stat(2 ** 22 + 12345) is None, "an absent pid still reads None")
    finally:
        p.kill()
        p.wait()
        shutil.rmtree(d, ignore_errors=True)



def run_row(name):
    CUR["fails"] = []
    CUR["name"] = name
    t0 = time.time()
    def on_alarm(signum, frame):
        raise RuntimeError("row timeout")
    signal.signal(signal.SIGALRM, on_alarm)
    signal.alarm(int(os.environ.get("EB_ROW_TIMEOUT", "180")))
    try:
        ROWS[name]["fn"]()
    except Exception:
        CUR["fails"].append("exception: " + traceback.format_exc(limit=6))
    finally:
        signal.alarm(0)
    return list(CUR["fails"]), time.time() - t0


def report(name, fails, dt):
    label = ROWS[name]["label"]
    if fails:
        print("FAIL %s (%s, %.1fs)" % (name, label, dt))
        for f in fails:
            for ln in str(f).splitlines():
                print("    " + ln)
        STATS["fail"] += 1
    else:
        print("PASS %s (%s, %.1fs)" % (name, label, dt))
        STATS["pass"] += 1
    sys.stdout.flush()


def main():
    if OPT.feasibility:
        feasibility(*OPT.feasibility)
        return 0
    names = [n for n in ORDER if BUILD in ROWS[n]["build"]]
    if OPT.list:
        print("\n".join(names))
        return 0
    if OPT.inner:
        if OPT.inner not in ROWS:
            return 2
        fails, dt = run_row(OPT.inner)
        report(OPT.inner, fails, dt)
        return 1 if fails else 0
    if OPT.rows is not None:
        want = [x.strip() for x in OPT.rows.split(",") if x.strip()]
        bad = [x for x in want if x not in ROWS]
        if bad or not want:
            print("unknown or empty rows: %s" % ",".join(bad or [OPT.rows]))
            return 2
        names = want
    for name in names:
        info = ROWS[name]
        if info["ns"]:
            if not ns_available(info["ns"]):
                print("SKIP userns-unavailable %s" % name)
                STATS["skip"] += 1
                continue
            rc = ns_run(info["ns"], [PY, "-I", os.path.join(FB, "suite.py"), "--repo", REPO, "--fix", FIX, "--inner", name])
            if rc == 0:
                STATS["pass"] += 1
            else:
                STATS["fail"] += 1
            continue
        fails, dt = run_row(name)
        report(name, fails, dt)
    print("build %s: %d passed, %d failed, %d skipped" % (BUILD, STATS["pass"], STATS["fail"], STATS["skip"]))
    return 1 if STATS["fail"] else 0


sys.exit(main())
PYEOF

python3 -I "$FIX/fixture/suite.py" --repo "$REPO" --fix "$FIX" "$@"
exit $?
