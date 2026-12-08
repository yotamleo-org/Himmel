#!/usr/bin/env bash
# Promise: brake-gate.sh admits a merge or launch only when the brake tree is provably clear or provably
# permissive, refuses with 97 on any doubt, and agrees with the executor's own derivation on every tree.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
BASE="${HIMMEL_EB_TMP:-$HOME/himmel_tmp/emergency-brake}"
mkdir -p "$BASE" || { echo "cannot create $BASE" >&2; exit 2; }
FIX="$(mktemp -d "$BASE/bg.XXXXXX")" || exit 2
FIX="$(cd "$FIX" && pwd -P)"
trap 'chmod -R u+rwx "$FIX" 2>/dev/null; rm -rf "$FIX"' EXIT
export PYTHONDONTWRITEBYTECODE=1

cat > "$FIX/driver.py" <<'PYEOF'
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback

REPO = os.environ["BG_REPO"]
FIX = os.environ["BG_FIX"]
GATE = os.path.join(REPO, "scripts/lib/brake-gate.sh")
EB = os.path.join(REPO, "scripts/mission-control/emergency-brake.py")
PY = sys.executable
TOKEN = "bg-token-%s" % os.urandom(4).hex()
ROWS = {}
STATS = {"pass": 0, "fail": 0}
SKIPS = []
CUR = {"fails": []}
UNSET = object()


def row(name):
    def deco(fn):
        ROWS[name] = fn
        return fn
    return deco


def ok(cond, msg):
    if not cond:
        CUR["fails"].append(msg)


def eq(a, b, msg):
    if a != b:
        CUR["fails"].append("%s: got %r want %r" % (msg, a, b))


def rid_of(gen, suffix="abcd"):
    return "brk-%d-20261207T000000Z-%s" % (gen, suffix)


def halt(gen=1, tier="soft", **kw):
    rid = rid_of(gen)
    o = {"v": 1, "gen": gen, "id": rid, "tier": tier, "state": "active" if tier == "soft" else "frozen",
         "ts": "2026-12-07T00:00:00Z", "actor": "cli:test", "source": "cli", "message": "m",
         "pause_launches": True, "hold_merges": True, "receipt": None if tier == "soft" else rid,
         "escalated_from": None}
    o.update(kw)
    return o


class Tree(object):
    def __init__(self, name):
        self.name = name
        self.root = tempfile.mkdtemp(prefix=name.lower() + ".", dir=FIX)
        self.home = os.path.join(self.root, "home")
        self.cp = os.path.join(self.home, ".himmel/state/cp")
        os.makedirs(self.home)

    def mkcp(self):
        os.makedirs(self.cp, exist_ok=True)

    def put(self, name, data, mode=0o600):
        self.mkcp()
        p = os.path.join(self.cp, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
        os.chmod(p, mode)
        return p

    def put_halt(self, obj):
        return self.put("HALT.json", obj if isinstance(obj, (str, bytes)) else json.dumps(obj))

    def soft(self, hold=True, pause=True, pause_file=None, gen=1):
        o = halt(gen, hold_merges=hold, pause_launches=pause)
        self.put_halt(o)
        if pause_file is True or (pause_file is None and pause):
            self.put("PAUSE", o["id"] + "\n")
        return o

    def hard(self, state="frozen", gen=5, receipt=True, rstate="complete", sentinels=True):
        rid = rid_of(gen)
        self.put_halt(halt(gen, "hard_kill", state=state))
        if sentinels:
            self.put("MERGE_FREEZE", rid + "\n")
            self.put("PAUSE", rid + "\n")
        if receipt:
            self.put("kill-receipts/%s.json" % rid, json.dumps(receipt_obj(rid, gen, rstate)))
        return rid

    def env(self):
        e = {"HOME": self.home, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LC_ALL": "C"}
        return e

    def gate(self, cls, env=None):
        e = self.env()
        e.update(env or {})
        p = subprocess.run(["bash", "-c", '. "$1"; brake_gate_check "$2"', "g", GATE, cls], env=e,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=60)
        return p.returncode, p.stderr.decode()

    def state(self, env=None):
        e = self.env()
        e.update(env or {})
        p = subprocess.run(["bash", "-c", '. "$1"; brake_gate_state; echo "rc=$?" >&2', "g", GATE], env=e,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=60)
        return p.stdout.decode().strip(), p.stderr.decode()

    def rcs(self):
        return (self.gate("merge")[0], self.gate("launch")[0])

    def cleanup(self):
        subprocess.run(["chmod", "-R", "u+rwx", self.root], stderr=subprocess.DEVNULL)
        shutil.rmtree(self.root, ignore_errors=True)


def receipt_obj(rid, gen, state="complete"):
    return {"v": 1, "gen": gen, "id": rid, "state": state, "superseded_by": None, "escalated_from": None,
            "ts_start": "2026-12-07T00:00:00Z", "ts_end": "2026-12-07T00:00:01Z", "actor": "cli:test",
            "source": "cli", "reason": "r", "build": "F", "id_unverified": None,
            "server": {"pid": None, "start": None, "ownerId": None}, "sentinels": {},
            "holds_off": {"present_before": False, "present_after": False}, "designation": None,
            "signals": {"enabled": False, "built": False}, "chiefs": [], "digest": "d",
            "completeness": "complete", "incomplete_reasons": [], "protection_uncertain": False,
            "preconditions": [], "freeze": {}, "targets": [], "spared": [], "protected": [], "excluded": [],
            "post_kill_residuals": [], "recovery": [], "inherited_unresolved": [], "merge_operations": [],
            "repos_scanned": [], "surviving_git_locks": [], "lock_scan": "clean", "signals_journal": None,
            "gen_floor_unproven": None, "ledger_append_failed": False,
            "release": {"phase": None, "at": None, "authorization": None, "overrides": [], "durable": None,
                        "failed_step": None, "entry": None}}


def denied(path, op="read"):
    code = ("import os,sys\ntry:\n  os.listdir(sys.argv[1]) if sys.argv[2]=='list' else open(sys.argv[1],'rb').read(1)\n"
            "except PermissionError:\n  sys.exit(0)\nexcept OSError:\n  sys.exit(2)\nsys.exit(1)\n")
    cmd = [PY, "-c", code, path, op]
    if os.geteuid() == 0:
        cmd = ["setpriv", "--reuid", "65534", "--regid", "65534", "--clear-groups"] + cmd
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def ns_cmd():
    return ["unshare", "--user", "--map-root-user", "--map-auto", "--pid", "--fork", "--mount-proc"]


def ns_available():
    if os.environ.get("BG_FORCE_NO_NS") == "1":
        return False
    try:
        return subprocess.run(ns_cmd() + ["true"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              stdin=subprocess.DEVNULL, timeout=20).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


NS_CODE = r"""
import json, os, subprocess, sys
home, kind, gate = sys.argv[1], sys.argv[2], sys.argv[3]
cp = os.path.join(home, ".himmel/state/cp")
def sh(cls):
    return subprocess.run(["bash", "-c", '. "$1"; brake_gate_check "$2"', "g", gate, cls],
                          env={"HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"},
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
def state():
    return subprocess.run(["bash", "-c", '. "$1"; brake_gate_state', "g", gate],
                          env={"HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"},
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode().strip()
out = {"before": [sh("merge"), sh("launch"), state()]}
target = {"halt": "HALT.json", "pause": "PAUSE", "merge_freeze": "MERGE_FREEZE"}[kind]
os.chown(os.path.join(cp, target), 1, 1)
out["foreign"] = [sh("merge"), sh("launch"), state()]
print(json.dumps(out))
"""


def ns_foreign(tree, kind):
    p = subprocess.run(ns_cmd() + [PY, "-I", os.path.join(FIX, "reaper.py"), PY, "-I", "-c", NS_CODE,
                                   tree.home, kind, GATE],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=120)
    try:
        return json.loads(p.stdout.decode().strip().splitlines()[-1])
    except (ValueError, IndexError):
        return {"error": p.stdout.decode() + p.stderr.decode()}


def need_ns(name):
    if ns_available():
        return True
    print("SKIP foreign-uid-unavailable %s" % name)
    SKIPS.append(name)
    return False



@row("BG1")
def bg1():
    t = Tree("bg1a")
    try:
        os.makedirs(os.path.join(t.home, ".himmel/state"))
        for cls in ("merge", "launch"):
            eq(t.gate(cls), (0, ""), "absent CP admits %s with empty stderr" % cls)
        eq(t.state()[0], "none", "absent CP state")
    finally:
        t.cleanup()
    t = Tree("bg1b")
    try:
        for cls in ("merge", "launch"):
            eq(t.gate(cls), (0, ""), "absent .himmel admits %s with empty stderr" % cls)
        eq(t.state()[0], "none", "absent .himmel state")
    finally:
        t.cleanup()
    t = Tree("bg1c")
    try:
        t.mkcp()
        for cls in ("merge", "launch"):
            eq(t.gate(cls), (0, ""), "empty CP admits %s with empty stderr" % cls)
        eq(t.state()[0], "none", "empty CP state")
    finally:
        t.cleanup()


@row("BG2")
def bg2():
    t = Tree("bg2a")
    try:
        t.mkcp()
        st = os.path.join(t.home, ".himmel/state")
        os.chmod(st, 0)
        ok(denied(os.path.join(st, "cp"), "list") or denied(st, "list"), "mode-000 .himmel/state denial proven")
        eq(t.rcs(), (97, 97), ".himmel/state mode 000 refuses both")
        os.chmod(st, 0o700)
    finally:
        t.cleanup()
    t = Tree("bg2b")
    try:
        t.mkcp()
        os.chmod(t.cp, 0)
        ok(denied(t.cp, "list"), "mode-000 CP denial proven")
        eq(t.rcs(), (97, 97), "CP mode 000 refuses both")
        os.chmod(t.cp, 0o700)
    finally:
        t.cleanup()


@row("BG3")
def bg3():
    for nm in ("MERGE_FREEZE", "PAUSE"):
        t = Tree("bg3" + nm[:1].lower())
        try:
            t.put(nm, "x\n")
            eq(t.rcs(), (97, 97), "lone %s refuses both" % nm)
            eq(t.state()[0], "broken", "lone %s state" % nm)
        finally:
            t.cleanup()
    if not need_ns("BG3"):
        return
    t = Tree("bg3f")
    try:
        t.soft(True, True)
        r = ns_foreign(t, "pause")
        eq(r.get("before", [None, None, None])[2], "soft:1:1:1", "uid-0-owned PAUSE gives the soft result")
        eq(r.get("before", [None])[:2], [97, 97], "soft(1,1) refuses both with an owned PAUSE")
        eq(r.get("foreign", [None, None, None]), [97, 97, "broken"], "foreign PAUSE refuses both and derives broken")
    finally:
        t.cleanup()
    t = Tree("bg3g")
    try:
        t.soft(False, False, pause_file=False)
        t.put("PAUSE", halt()["id"] + "\n")
        r = ns_foreign(t, "pause")
        eq(r.get("before", [None, None, None])[2], "soft:0:0:1", "owned PAUSE on a no-pause soft halt is soft:0:0:1")
        eq(r.get("foreign", [None, None, None]), [97, 97, "broken"], "foreign PAUSE refuses both, hold 0")
    finally:
        t.cleanup()



@row("BG4")
def bg4():
    for hold in (False, True):
        for pause in (False, True):
            t = Tree("bg4")
            try:
                t.soft(hold, pause, pause_file=False)
                want_m = 97 if hold else 0
                want_l = 97 if pause else 0
                eq(t.rcs(), (want_m, want_l), "flags hold=%s pause=%s without PAUSE" % (hold, pause))
                eq(t.state()[0], "soft:%d:%d:0" % (hold, pause), "token for hold=%s pause=%s" % (hold, pause))
            finally:
                t.cleanup()
    t = Tree("bg4p")
    try:
        t.soft(False, False, pause_file=False)
        t.put("PAUSE", halt()["id"] + "\n")
        eq(t.gate("launch")[0], 97, "pause_launches false with a matching PAUSE refuses launch")
        eq(t.gate("merge")[0], 0, "and still admits merge when hold_merges is false")
    finally:
        t.cleanup()


@row("BG5")
def bg5():
    for st in ("freezing", "frozen", "releasing"):
        t = Tree("bg5")
        try:
            t.put_halt(halt(5, "hard_kill", state=st, hold_merges=False, pause_launches=False))
            eq(t.rcs(), (97, 97), "hard %s with both flags false refuses both" % st)
            eq(t.state()[0], "hard", "hard %s token" % st)
        finally:
            t.cleanup()


def schema_cases():
    base = halt()
    keys = sorted(base)
    cases = []
    for k in keys:
        o = dict(base)
        del o[k]
        cases.append(("missing-" + k, o))
    wrong = {"v": "1", "gen": "1", "id": 5, "tier": 1, "state": 1, "ts": 5, "actor": 5, "source": 5, "message": 5,
             "pause_launches": "yes", "hold_merges": "yes", "receipt": 5, "escalated_from": 5}
    for k, v in wrong.items():
        o = dict(base)
        o[k] = v
        cases.append(("type-" + k, o))
    ext = dict(base)
    ext["extra"] = 1
    hard = halt(5, "hard_kill")
    cases += [
        ("v2", dict(base, v=2)),
        ("gen0", dict(base, gen=0)),
        ("gen-1", dict(base, gen=-1)),
        ("soft-frozen", dict(base, state="frozen")),
        ("hard-active", dict(hard, state="active")),
        ("tier-x", dict(base, tier="x")),
        ("source-web", dict(base, source="web")),
        ("cli-telegram-actor", dict(base, actor="telegram:123")),
        ("bad-id", dict(base, id="brk-1-bad")),
        ("bad-ts", dict(base, ts="yesterday")),
        ("bad-actor", dict(base, actor="cli:BAD ACTOR")),
        ("id-gen-mismatch", dict(base, gen=2)),
        ("soft-receipt", dict(base, receipt=rid_of(1))),
        ("soft-escalated", dict(base, escalated_from=rid_of(0 + 1))),
        ("hard-receipt-neq-id", dict(hard, receipt=rid_of(4))),
        ("escalated-malformed", dict(hard, escalated_from="zzz")),
        ("escalated-gen-ge", dict(hard, escalated_from=rid_of(5, "beef"))),
        ("message-1001", dict(base, message="x" * 1001)),
        ("extra-key", ext),
    ]
    return cases


@row("BG6")
def bg6():
    n = 0
    for nm, o in schema_cases():
        t = Tree("bg6")
        try:
            t.put_halt(o)
            r = t.rcs()
            if r != (97, 97):
                CUR["fails"].append("schema case %s gave %r" % (nm, r))
            n += 1
        finally:
            t.cleanup()
    t = Tree("bg6x")
    try:
        t.put_halt("not json at all")
        eq(t.rcs(), (97, 97), "non-JSON refuses both")
        t.put_halt(json.dumps(halt(message="a" * 8200)))
        eq(t.rcs(), (97, 97), "a file over 8 KiB refuses both")
        t.put_halt(json.dumps(halt()))
        eq(t.rcs(), (97, 97), "valid soft halt with hold and pause but no PAUSE refuses (control)")
    finally:
        t.cleanup()
    ok(n >= 30, "schema cases exercised: %d" % n)



@row("BG7")
def bg7():
    t = Tree("bg7a")
    try:
        real = t.put("real.json", json.dumps(halt()))
        os.symlink(real, os.path.join(t.cp, "HALT.json"))
        eq(t.rcs(), (97, 97), "symlinked HALT.json refuses both")
    finally:
        t.cleanup()
    t = Tree("bg7b")
    try:
        t.mkcp()
        os.mkdir(os.path.join(t.cp, "HALT.json"))
        eq(t.rcs(), (97, 97), "HALT.json as a directory refuses both")
    finally:
        t.cleanup()
    t = Tree("bg7c")
    try:
        t.mkcp()
        os.mkfifo(os.path.join(t.cp, "HALT.json"))
        eq(t.rcs(), (97, 97), "HALT.json as a FIFO refuses both")
    finally:
        t.cleanup()
    t = Tree("bg7d")
    try:
        p = t.put_halt(halt(hold_merges=False, pause_launches=False))
        os.chmod(p, 0)
        ok(denied(p), "mode-000 HALT.json denial proven")
        eq(t.rcs(), (97, 97), "unreadable HALT.json refuses both")
        os.chmod(p, 0o600)
    finally:
        t.cleanup()
    if not need_ns("BG7"):
        return
    t = Tree("bg7e")
    try:
        t.soft(False, False, pause_file=False)
        r = ns_foreign(t, "halt")
        eq(r.get("before", [None, None, None]), [0, 0, "soft:0:0:0"], "owned soft HALT.json admits both")
        eq(r.get("foreign"), [97, 97, "broken"], "foreign-owned HALT.json refuses both")
    finally:
        t.cleanup()


@row("BG8")
def bg8():
    bindir = os.path.join(FIX, "nojq")
    os.makedirs(bindir, exist_ok=True)
    for tool in ("bash", "cat", "wc", "stat", "id", "sed", "tr", "dirname", "env", "sh"):
        src = shutil.which(tool)
        if src and not os.path.exists(os.path.join(bindir, tool)):
            os.symlink(src, os.path.join(bindir, tool))
    t = Tree("bg8")
    try:
        e = {"PATH": bindir}
        t.soft(False, False, pause_file=False)
        p = subprocess.run(["bash", "-c", "command -v jq"], env={"PATH": bindir}, stdout=subprocess.PIPE,
                           stdin=subprocess.DEVNULL)
        eq(p.returncode, 1, "jq is absent from the restricted PATH")
        eq((t.gate("merge", e)[0], t.gate("launch", e)[0]), (97, 97), "present HALT.json without jq refuses both")
    finally:
        t.cleanup()
    t = Tree("bg8n")
    try:
        t.mkcp()
        e = {"PATH": bindir}
        eq((t.gate("merge", e)[0], t.gate("launch", e)[0]), (0, 0), "no brake entries without jq admit both")
    finally:
        t.cleanup()


@row("BG9")
def bg9():
    t = Tree("bg9a")
    try:
        t.soft(False, False, pause_file=False)
        os.mkdir(os.path.join(t.cp, "MERGE_FREEZE"))
        eq(t.rcs(), (97, 97), "MERGE_FREEZE directory refuses both")
    finally:
        t.cleanup()
    t = Tree("bg9b")
    try:
        t.soft(False, False, pause_file=False)
        os.symlink(os.path.join(t.cp, "does-not-exist"), os.path.join(t.cp, "PAUSE"))
        eq(t.rcs(), (97, 97), "dangling-symlink PAUSE refuses both")
    finally:
        t.cleanup()



@row("BG10")
def bg10():
    t = Tree("bg10")
    try:
        eq(t.gate("bogus")[0], 2, "unknown class gives 2")
        eq(t.gate("")[0], 2, "empty class gives 2")
    finally:
        t.cleanup()


@row("BG11")
def bg11():
    import re
    src = open(GATE).read()
    code = "\n".join(l for l in src.splitlines() if not l.lstrip().startswith("#"))
    pats = [r"declare\s+" + "-A", r"\bmap" + "file\\b", r"\$\{[A-Za-z_0-9]+" + ",,", r"\$\{[A-Za-z_0-9]+\^" + "\\^",
            r"\|" + "&", r"\bread" + "array\\b"]
    for pat in pats:
        ok(not re.search(pat, code), "gate contains a pattern %s" % pat)
    p = subprocess.run(["bash", "-n", GATE], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    eq(p.returncode, 0, "bash -n passes: " + p.stderr.decode())


def eb_env(t):
    e = t.env()
    e.update({"BRIDGE_ROOT": os.path.join(t.root, "bridge"), "T3_USERDATA": os.path.join(t.root, "t3"),
              "CP_STATE_DIR": t.cp, "TMPDIR": os.path.join(t.root, "tmp"), "T3_SEND_BIN": "/bin/false",
              "EMERGENCY_BRAKE_WAKE_TIMEOUT_S": "1"})
    for d in ("bridge", "t3", "tmp"):
        os.makedirs(os.path.join(t.root, d), exist_ok=True)
    return e


def eb(t, args, stdin=None, extra=None, timeout=90):
    e = eb_env(t)
    e.update(extra or {})
    return subprocess.run([PY, "-I", EB] + args, env=e, input=(stdin or "").encode() if stdin is not None else None,
                          stdin=None if stdin is not None else subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)


def soft_halt(t, hold, pause, extra=None):
    body = json.dumps({"message": "m", "pause_launches": pause, "hold_merges": hold})
    return eb(t, ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"], stdin=body, extra=extra)


@row("BG12")
def bg12():
    for hold in (False, True):
        for pause in (False, True):
            t = Tree("bg12")
            try:
                r = soft_halt(t, hold, pause)
                eq(r.returncode, 0, "soft-halt rc: " + r.stderr.decode()[-200:])
                pp = 1 if pause else 0
                eq(t.state()[0], "soft:%d:%d:%d" % (hold, pause, pp), "token for the real halt h=%s p=%s" % (hold, pause))
                eq(t.rcs(), (97 if hold else 0, 97 if pause else 0), "gate for the real halt h=%s p=%s" % (hold, pause))
                r = eb(t, ["lift", "--actor", "cli:test", "--json"])
                eq(r.returncode, 0, "lift rc: " + r.stderr.decode()[-200:])
                eq(t.rcs(), (0, 0), "both admitted after lift")
                eq(t.state()[0], "none", "token none after lift")
            finally:
                t.cleanup()



def read_barrier(fifo, timeout=20):
    fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
    end = time.time() + timeout
    buf = b""
    try:
        while time.time() < end:
            try:
                d = os.read(fd, 256)
                if d:
                    buf += d
                    if b"\n" in buf:
                        return fd, buf.split(b"\n")[0].decode()
            except BlockingIOError:
                pass
            time.sleep(0.01)
    except BaseException:
        os.close(fd)
        raise
    return fd, None


def barrier_run(t, args, stdin, point, expect_tokens, expect_rcs):
    fifo = os.path.join(t.home, "barrier.fifo")
    for p in (fifo, fifo + ".ack"):
        if not os.path.exists(p):
            os.mkfifo(p)
    tok = os.path.join(t.home, ".emergency-brake-fixture")
    with open(tok, "w") as f:
        f.write(TOKEN)
    os.chmod(tok, 0o600)
    e = eb_env(t)
    e.update({"EMERGENCY_BRAKE_FIXTURE": "1", "EMERGENCY_BRAKE_FIXTURE_TOKEN": TOKEN,
              "EMERGENCY_BRAKE_TEST_BARRIER": fifo, "EMERGENCY_BRAKE_TEST_BARRIER_POINTS": point})
    fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
    p = subprocess.Popen([PY, "-I", EB] + args, env=e, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE)
    if stdin is not None:
        p.stdin.write(stdin.encode())
    p.stdin.close()
    p.stdin = None
    got = None
    end = time.time() + 30
    while time.time() < end and got is None:
        try:
            d = os.read(fd, 256)
            if d and b"\n" in d:
                got = d.split(b"\n")[0].decode()
        except BlockingIOError:
            pass
        if p.poll() is not None and got is None:
            break
        time.sleep(0.01)
    eq(got, point, "barrier %s reached" % point)
    st = t.state()[0]
    rcs = t.rcs()
    ackd = False
    end = time.time() + 5
    while time.time() < end and not ackd:
        try:
            afd = os.open(fifo + ".ack", os.O_WRONLY | os.O_NONBLOCK)
        except OSError:
            time.sleep(0.02)
            continue
        os.write(afd, b"ok\n")
        os.close(afd)
        ackd = True
    p.communicate(timeout=60)
    os.close(fd)
    ok(st in expect_tokens, "state at %s is %r, allowed %r" % (point, st, expect_tokens))
    ok(rcs in expect_rcs, "gate rcs at %s are %r, allowed %r" % (point, rcs, expect_rcs))
    return p.returncode


def watched(t, steps):
    stop = threading.Event()
    seen = []

    def watch():
        while not stop.is_set():
            seen.append((t.gate("merge")[0], t.gate("launch")[0]))

    th = threading.Thread(target=watch)
    th.start()
    try:
        steps()
    finally:
        stop.set()
        th.join()
    return seen


@row("BG13")
def bg13():
    t = Tree("bg13p")
    try:
        body = json.dumps({"message": "m", "pause_launches": True, "hold_merges": True})
        rc = barrier_run(t, ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"], body, "committed",
                         ("soft:1:1:0",), ((97, 97),))
        eq(rc, 0, "soft-halt completes after the committed ack")
        eq(t.state()[0], "soft:1:1:1", "published state after none -> soft(true,true)")
        body2 = json.dumps({"message": "m", "pause_launches": False, "hold_merges": False})
        rc = barrier_run(t, ["soft-halt", "--source", "cli", "--actor", "cli:test", "--json"], body2, "committed",
                         ("broken",), ((97, 97),))
        eq(rc, 0, "second soft-halt completes")
        eq(t.state()[0], "soft:0:0:0", "state after soft(false,false)")
        rc = barrier_run(t, ["lift", "--actor", "cli:test", "--json"], None, "lifted:1", ("soft:0:0:0",),
                         ((0, 0),))
        eq(rc, 0, "lift completes")
        eq(t.state()[0], "none", "state none after lift")
    finally:
        t.cleanup()
    t = Tree("bg13s")
    try:
        soft_halt(t, True, True)

        def rehalt():
            for i in range(25):
                soft_halt(t, True, True)

        seen = watched(t, rehalt)
        ok(len(seen) >= 20, "refusing-sequence observations: %d" % len(seen))
        allowed_bad = [x for x in seen if x != (97, 97)]
        eq(allowed_bad, [], "no class is admitted while every state in the publication set refuses it")

        def cycle():
            for i in range(15):
                soft_halt(t, False, False)
                eb(t, ["lift", "--actor", "cli:test", "--json"])

        seen = watched(t, cycle)
        ok(len(seen) >= 20, "mixed-sequence observations: %d" % len(seen))
        eq([x for x in seen if x[0] not in (0, 97) or x[1] not in (0, 97)], [], "the gate never returns anything but 0 or 97")
    finally:
        t.cleanup()



def corpus():
    """Yields (name, builder, foreign_kind_or_None, expected). expected.state, merge, launch, commit_integrity."""
    C = []

    def add(name, build, state, merge, launch, ci, foreign=None):
        C.append({"name": name, "build": build, "foreign": foreign,
                  "expected": {"state": state, "merge": merge, "launch": launch, "commit_integrity": ci}})

    add("absent-cp", lambda t: os.makedirs(os.path.join(t.home, ".himmel/state")), "none", 0, 0, "ok")
    add("no-himmel", lambda t: None, "none", 0, 0, "ok")
    add("empty-cp", lambda t: t.mkcp(), "none", 0, 0, "ok")
    add("lone-merge-freeze", lambda t: t.put("MERGE_FREEZE", "x\n"), "broken", 97, 97, "!ok")
    add("lone-pause", lambda t: t.put("PAUSE", "x\n"), "broken", 97, 97, "!ok")
    for hold in (False, True):
        for pause in (False, True):
            add("soft-%d%d-nopause" % (hold, pause), (lambda h, p: lambda t: t.soft(h, p, pause_file=False))(hold, pause),
                "soft:%d:%d:0" % (hold, pause), 97 if hold else 0, 97 if pause else 0,
                "ok" if not pause else "PAUSE does not match pause_launches")
    add("soft-11-pause", lambda t: t.soft(True, True), "soft:1:1:1", 97, 97, "ok")
    add("soft-00-pause", lambda t: (t.soft(False, False, pause_file=False), t.put("PAUSE", halt()["id"] + "\n")),
        "soft:0:0:1", 0, 97, "PAUSE does not match pause_launches")
    for st in ("freezing", "frozen", "releasing"):
        add("hard-%s" % st, (lambda s: lambda t: t.hard(s))(st), "hard", 97, 97,
            "ok" if st == "frozen" else "HALT.json state %s" % st)
    add("hard-no-receipt", lambda t: t.hard(receipt=False), "hard", 97, 97, "receipt unreadable or absent")
    add("hard-id-mismatch", lambda t: (t.hard(receipt=False),
                                       t.put("kill-receipts/%s.json" % rid_of(5),
                                             json.dumps(receipt_obj(rid_of(4), 4)))), "hard", 97, 97, "receipt mismatch")
    add("hard-invalid-receipt", lambda t: (t.hard(receipt=False),
                                           t.put("kill-receipts/%s.json" % rid_of(5), json.dumps({"v": 1}))),
        "hard", 97, 97, "receipt mismatch")
    add("hard-freeze-incomplete", lambda t: t.hard(rstate="freeze_incomplete"), "hard", 97, 97,
        "receipt state freeze_incomplete")
    add("hard-in-progress", lambda t: t.hard(rstate="in_progress"), "hard", 97, 97, "ok")
    add("hard-pause-mismatch", lambda t: (t.hard(), t.put("PAUSE", "other\n")), "hard", 97, 97,
        "PAUSE content mismatch")
    add("soft-merge-freeze-present", lambda t: (t.soft(False, False, pause_file=False),
                                                os.mkdir(os.path.join(t.cp, "MERGE_FREEZE"))), "broken", 97, 97, "!ok")
    add("soft-dangling-pause", lambda t: (t.soft(False, False, pause_file=False),
                                          os.symlink(os.path.join(t.cp, "nowhere"), os.path.join(t.cp, "PAUSE"))),
        "broken", 97, 97, "!ok")
    add("soft-wrong-pause-content", lambda t: (t.soft(True, True), t.put("PAUSE", "wrong\n")), "broken", 97, 97, "!ok")
    add("halt-symlink", lambda t: os.symlink(t.put("real.json", json.dumps(halt())), os.path.join(t.cp, "HALT.json")),
        "broken", 97, 97, "!ok")
    add("halt-dir", lambda t: (t.mkcp(), os.mkdir(os.path.join(t.cp, "HALT.json"))), "broken", 97, 97, "!ok")
    add("halt-nonjson", lambda t: t.put_halt("nope"), "broken", 97, 97, "!ok")
    add("halt-extra-key", lambda t: t.put_halt(dict(halt(), extra=1)), "broken", 97, 97, "!ok")
    add("halt-oversize", lambda t: t.put_halt(json.dumps(halt(message="a" * 8200))), "broken", 97, 97, "!ok")
    add("foreign-halt", lambda t: t.soft(False, False, pause_file=False), "broken", 97, 97, "!ok", foreign="halt")
    add("foreign-pause", lambda t: t.soft(True, True), "broken", 97, 97, "!ok", foreign="pause")
    add("foreign-hard-sentinel", lambda t: t.hard(), "hard", 97, 97, "!ok", foreign="pause")
    add("foreign-hard-receipt-pause", lambda t: t.hard(rstate="freeze_incomplete"), "hard", 97, 97, "!ok",
        foreign="merge_freeze")
    return C


def write_tree(case, base):
    t = Tree.__new__(Tree)
    t.name = case["name"]
    t.root = os.path.join(base, case["name"])
    t.home = os.path.join(t.root, "home")
    t.cp = os.path.join(t.home, ".himmel/state/cp")
    os.makedirs(t.home, exist_ok=True)
    case["build"](t)
    with open(os.path.join(t.root, "expected.json"), "w") as f:
        json.dump(case["expected"], f)
    return t


def emit_corpus(dest):
    os.makedirs(dest, exist_ok=True)
    names = []
    for case in corpus():
        write_tree(case, dest)
        names.append(case["name"])
    print("corpus: %d trees in %s" % (len(names), dest))


FOREIGN_CODE = r"""
import json, os, subprocess, sys
home, kind, gate, eb, root = sys.argv[1:6]
cp = os.path.join(home, ".himmel/state/cp")
os.chown(os.path.join(cp, {"halt": "HALT.json", "pause": "PAUSE", "merge_freeze": "MERGE_FREEZE"}[kind]), 1, 1)
env = {"HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C", "CP_STATE_DIR": cp,
       "BRIDGE_ROOT": os.path.join(root, "bridge"), "T3_USERDATA": os.path.join(root, "t3"),
       "TMPDIR": os.path.join(root, "tmp")}
def sh(code, *a):
    return subprocess.run(["bash", "-c", code, "g", gate] + list(a), env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE)
st = sh('. "$1"; brake_gate_state').stdout.decode().strip()
m = sh('. "$1"; brake_gate_check merge').returncode
l = sh('. "$1"; brake_gate_check launch').returncode
p = subprocess.run([sys.executable, "-I", eb, "status", "--json"], env=env, stdout=subprocess.PIPE,
                   stderr=subprocess.PIPE)
try:
    j = json.loads(p.stdout.decode())
except ValueError:
    j = {}
print(json.dumps({"state": st, "merge": m, "launch": l, "derived": j.get("derived_state"),
                  "ci": j.get("commit_integrity")}))
"""


def ci_match(want, got):
    return (got != "ok") if want == "!ok" else got == want


def check_case(case, base):
    t = write_tree(case, base)
    exp = case["expected"]
    for d in ("bridge", "t3", "tmp"):
        os.makedirs(os.path.join(t.root, d), exist_ok=True)
    if case["foreign"]:
        p = subprocess.run(ns_cmd() + [PY, "-I", os.path.join(FIX, "reaper.py"), PY, "-I", "-c", FOREIGN_CODE,
                                       t.home, case["foreign"], GATE, EB, t.root],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=120)
        try:
            r = json.loads(p.stdout.decode().strip().splitlines()[-1])
        except (ValueError, IndexError):
            CUR["fails"].append("%s: foreign run unreadable: %s" % (case["name"], p.stderr.decode()[-200:]))
            return
        st, m, l, derived, ci = r["state"], r["merge"], r["launch"], r["derived"], r["ci"]
    else:
        st = t.state()[0]
        m, l = t.rcs()
        e = eb_env(t)
        p = subprocess.run([PY, "-I", EB, "status", "--json"], env=e, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           stdin=subprocess.DEVNULL, timeout=60)
        try:
            j = json.loads(p.stdout.decode())
        except ValueError:
            j = {}
        derived, ci = j.get("derived_state"), j.get("commit_integrity")
    n = case["name"]
    eq(st, exp["state"], "%s gate state" % n)
    eq(m, exp["merge"], "%s merge rc" % n)
    eq(l, exp["launch"], "%s launch rc" % n)
    eq(derived, exp["state"], "%s executor derived_state" % n)
    ok(ci_match(exp["commit_integrity"], ci), "%s commit_integrity: got %r want %r" % (n, ci, exp["commit_integrity"]))


@row("BG14")
def bg14():
    base = tempfile.mkdtemp(prefix="bg14.", dir=FIX)
    omitted = 0
    have_ns = ns_available()
    try:
        for case in corpus():
            if case["foreign"] and not have_ns:
                omitted += 1
                continue
            check_case(case, base)
    finally:
        subprocess.run(["chmod", "-R", "u+rwx", base], stderr=subprocess.DEVNULL)
        shutil.rmtree(base, ignore_errors=True)
    if omitted:
        print("SKIP foreign-uid-unavailable BG14 (omitted %d)" % omitted)
        SKIPS.append("BG14")


@row("BG15")
def bg15():
    base = tempfile.mkdtemp(prefix="bg15.", dir=FIX)
    valid = ("none", "broken", "hard")
    try:
        for case in corpus():
            if case["foreign"]:
                continue
            t = write_tree(case, base)
            tok, err = t.state()
            good = tok in valid or (tok.startswith("soft:") and len(tok.split(":")) == 4
                                    and all(x in ("0", "1") for x in tok.split(":")[1:]))
            ok(good, "%s prints a D2 token: %r" % (case["name"], tok))
            ok("\n" not in tok, "%s prints exactly one line" % case["name"])
            eq(err.strip(), "rc=0", "%s returns 0 with empty stderr" % case["name"])
    finally:
        subprocess.run(["chmod", "-R", "u+rwx", base], stderr=subprocess.PIPE)
        shutil.rmtree(base, ignore_errors=True)


@row("BG16")
def bg16():
    good = json.dumps(halt(1, hold_merges=True, pause_launches=False))
    base = json.loads(good)
    cases = [
        ("float v", good.replace('"v": 1', '"v": 1.0'), "broken"),
        ("float gen", good.replace('"gen": 1', '"gen": 1.0'), "broken"),
        ("exponent gen", good.replace('"gen": 1', '"gen": 1e0'), "broken"),
        ("nul in message", json.dumps(dict(base, message="a\\u0000b")).replace("\\u0000", "\x00"), "broken"),
        ("spaced json", good, "soft:1:0:0"),
    ]
    for label, body, want in cases:
        t = Tree("bg16")
        try:
            t.put_halt(body)
            eq(t.state()[0], want, "%s gives %s" % (label, want))
        finally:
            t.cleanup()


@row("BG17")
def bg17():
    good = json.dumps(halt(1, hold_merges=True, pause_launches=False))
    t = Tree("bg17a")
    try:
        t.put_halt(good.replace('"v": 1', '"v": 1, "v": 1.0', 1))
        eq(t.state()[0], "broken", "a duplicate v key")
    finally:
        t.cleanup()
    t = Tree("bg17d")
    try:
        t.put_halt(good.replace('"v": 1', '"v": {"x": 1}, "v": 1', 1))
        eq(t.state()[0], "broken", "a nested value under a duplicated v key")
    finally:
        t.cleanup()
    t = Tree("bg17b")
    try:
        o = halt(1, hold_merges=False, pause_launches=True)
        t.put_halt(o)
        t.put("PAUSE", o["id"].encode() + b"\x00\n")
        eq(t.state()[0], "broken", "a NUL byte inside PAUSE")
    finally:
        t.cleanup()
    t = Tree("bg17c")
    try:
        p = os.path.join(t.home, ".himmel")
        open(p, "w").close()
        os.chmod(p, 0o700)
        eq(t.state()[0], "broken", "a file where the state directory should be")
    finally:
        t.cleanup()


@row("BG18")
def bg18():
    soft = json.dumps(halt(1, hold_merges=False, pause_launches=False))
    for nm, enc in (("lone-low-dc00", '\\udc00'), ("lone-low-dfff", '\\udfff'), ("lone-high-d800", '\\ud800'),
                    ("lone-high-then-text", '\\ud83dx'), ("escaped-slash-then-lone-low", '\\\\\\udc00'),
                    ("high-after-escaped-slash", '\\ud83d\\\\\\ude00')):
        t = Tree("bg18a")
        try:
            t.put_halt(soft.replace('"message": "m"', '"message": "%s"' % enc).encode())
            eq(t.rcs(), (97, 97), "%s refuses both" % nm)
            eq(t.state()[0], "broken", "%s is broken" % nm)
        finally:
            t.cleanup()
    for nm, raw in (("raw-ff", b"\xff"), ("raw-cesu-ed-b0-80", b"\xed\xb0\x80"), ("raw-cesu-high", b"\xed\xa0\x80"),
                    ("raw-overlong", b"\xc0\x80"), ("raw-truncated", b"\xc3"),
                    ("raw-above-10ffff", b"\xf4\x90\x80\x80"), ("raw-5-byte", b"\xf8\x88\x80\x80\x80"),
                    ("raw-overlong-3", b"\xe0\x80\x80"), ("raw-overlong-4", b"\xf0\x80\x80\x80")):
        t = Tree("bg18b")
        try:
            t.put_halt(soft.encode().replace(b'"message": "m"', b'"message": "' + raw + b'"'))
            eq(t.rcs(), (97, 97), "%s refuses both" % nm)
            eq(t.state()[0], "broken", "%s is broken" % nm)
        finally:
            t.cleanup()
    for nm, enc in (("valid-pair", '\\ud83d\\ude00'), ("escaped-backslash-text", '\\\\ud800'),
                    ("escaped-backslash-pair-text", '\\\\\\\\udc00'), ("bmp-escape", '\\u00e9')):
        t = Tree("bg18c")
        try:
            t.put_halt(soft.replace('"message": "m"', '"message": "%s"' % enc).encode())
            eq(t.rcs(), (0, 0), "%s is accepted (control)" % nm)
        finally:
            t.cleanup()
    t = Tree("bg18d")
    try:
        t.put_halt(soft.encode().replace(b'"message": "m"', b'"message": "' + "héllo \U0001f600".encode() + b'"'))
        eq(t.rcs(), (0, 0), "valid raw UTF-8 is accepted (control)")
        t.put_halt(soft.encode().replace(b'"message": "m"', b'"message": "' + "ࠀ￿\U00010000\U0010ffff".encode() + b'"'))
        eq(t.rcs(), (0, 0), "UTF-8 range edges are accepted (control)")
    finally:
        t.cleanup()


@row("BG19")
def bg19():
    soft = json.dumps(halt(1, hold_merges=False, pause_launches=False))
    ident = rid_of(1)
    cases = [
        ("bom", lambda s: "﻿" + s),
        ("gen-01", lambda s: s.replace('"gen": 1', '"gen": 01')),
        ("gen-001", lambda s: s.replace('"gen": 1', '"gen": 001')),
        ("gen-00", lambda s: s.replace('"gen": 1', '"gen": 00')),
        ("gen-plus", lambda s: s.replace('"gen": 1', '"gen": +1')),
        ("gen-trailing-dot", lambda s: s.replace('"gen": 1', '"gen": 1.')),
        ("gen-leading-dot", lambda s: s.replace('"gen": 1', '"gen": .5')),
        ("v-01", lambda s: s.replace('"v": 1', '"v": 01')),
        ("v-plus", lambda s: s.replace('"v": 1', '"v": +1')),
        ("id-trailing-newline", lambda s: s.replace(ident, ident + "\\n")),
        ("ts-trailing-newline", lambda s: s.replace("00:00:00Z", "00:00:00Z\\n")),
        ("actor-trailing-newline", lambda s: s.replace("cli:test", "cli:test\\n")),
        ("id-arabic-digit", lambda s: s.replace("brk-1-", "brk-١-")),
        ("ts-arabic-digit", lambda s: s.replace("2026-12-07", "٢٠٢٦-12-07")),
        ("actor-arabic-digit", lambda s: s.replace('"cli:test"', '"telegram:١"').replace('"source": "cli"', '"source": "telegram"')),
    ]
    for nm, fn in cases:
        t = Tree("bg19")
        try:
            raw = fn(soft)
            ok(raw != soft, "%s mutates the record" % nm)
            t.put_halt(raw.encode("utf-8"))
            eq(t.rcs(), (97, 97), "%s refuses both" % nm)
            eq(t.state()[0], "broken", "%s is broken" % nm)
        finally:
            t.cleanup()
    t = Tree("bg19c")
    try:
        t.put_halt(soft.replace('"gen": 1', '"gen": 1 ').replace('"v": 1', '"v": 1 ').encode())
        eq(t.rcs(), (0, 0), "spaced integers are accepted (control)")
    finally:
        t.cleanup()


def main():
    argv = sys.argv[1:]
    if argv[:1] == ["--emit-corpus"]:
        emit_corpus(argv[1])
        return 0
    names = list(ROWS)
    if argv[:1] == ["--list"]:
        print("\n".join(names))
        return 0
    if argv[:1] == ["--rows"]:
        want = argv[1].split(",") if len(argv) > 1 else []
        names = [n for n in want if n in ROWS]
        if not names or len(names) != len(want):
            print("brake-gate: unknown or empty --rows selection: %s" % ",".join(want))
            return 2
    for n in names:
        CUR["fails"] = []
        t0 = time.time()
        try:
            ROWS[n]()
        except Exception:
            CUR["fails"].append("exception: " + traceback.format_exc(limit=6))
        dt = time.time() - t0
        if CUR["fails"]:
            print("FAIL %s (%.1fs)" % (n, dt))
            for f in CUR["fails"]:
                for ln in str(f).splitlines():
                    print("    " + ln)
            STATS["fail"] += 1
        else:
            print("PASS %s (%.1fs)" % (n, dt))
            STATS["pass"] += 1
        sys.stdout.flush()
    print("brake-gate: %d passed, %d failed, %d skipped" % (STATS["pass"], STATS["fail"], len(SKIPS)))
    return 1 if STATS["fail"] else 0


sys.exit(main())
PYEOF

cat > "$FIX/reaper.py" <<'PYEOF'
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

BG_REPO="$REPO" BG_FIX="$FIX" python3 -I "$FIX/driver.py" "$@"
exit $?
