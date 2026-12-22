#!/usr/bin/env bash
# verify: fix
# evidence: log-append.sh now runs the no-follow python writer, so a dangling symlink swapped in before its open creates nothing outside the log and a directory swapped in during its publish keeps no stray link; on a filesystem without hard links that writer never clobbers a live log recreated under the publish, keeps the archive when both the move to .1 and the restore fail, and puts back a lock an owner claimed between the stale sweep's scan and its rename.
# mutate: scripts/lib/log_append.py::        rename_new(src, dst, dfd)
# not-shown: a real filesystem without hard links (an injected link EPERM stands in), a rename that refuses RENAME_NOREPLACE, and the node fallback writer, all covered by scripts/lib/test-log-append-parity.sh (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
SH="$PWD/scripts/lib/log-append.sh"
PY="$PWD/scripts/lib/log_append.py"
[ -f "$SH" ] && [ -f "$PY" ] || fail "no log-append writers at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13138.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

tmo() {
    local secs=$1 p i=0
    shift
    "$@" &
    p=$!
    while kill -0 "$p" 2>/dev/null; do
        i=$((i + 1))
        if [ "$i" -gt $((secs * 20)) ]; then
            kill -9 "$p" 2>/dev/null
            wait "$p" 2>/dev/null
            return 124
        fi
        sleep 0.05
    done
    wait "$p"
}

shim="$w/shim"
hooks="$w/hooks"
mkdir -p "$shim" "$hooks"
real_py=$(command -v python3) || fail "no python3"
real_stat=$(command -v stat)
real_ln=$(command -v ln)
real_mv=$(command -v mv)
cat > "$shim/python3" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do case "\$1" in -*) shift ;; *) break ;; esac; done
if [ -n "\${PY_HOOK:-}" ]; then
    s=\$1
    shift
    LOG_APPEND_PY=\$s exec "$real_py" "\$PY_HOOK" "\$@"
fi
exec "$real_py" "\$@"
EOF
cat > "$shim/stat" <<EOF
#!/bin/bash
t=\${SWAP_TARGET:-}
if [ -n "\$t" ] && [ -e "\$t" ] && [ ! -e "\$t.swapped" ]; then
    : > "\$t.swapped"
    rm -f "\$t"
    ln -s "\$SWAP_REAL" "\$t"
fi
exec "$real_stat" "\$@"
EOF
cat > "$shim/ln" <<EOF
#!/bin/bash
for a in "\$@"; do last=\$a; done
if [ "\$last" = "\${LINK_TARGET:-}" ] && [ ! -e "\$last.hit" ]; then
    : > "\$last.hit"
    mkdir "\$last"
    "$real_ln" "\$@"
    rc=\$?
    "$real_mv" "\$last" "\$last.moved"
    mkdir "\$last"
    exit \$rc
fi
exec "$real_ln" "\$@"
EOF
chmod +x "$shim/python3" "$shim/stat" "$shim/ln"
cat > "$hooks/swap_open.py" <<'EOF'
import os
import runpy
import sys

target = os.environ["SWAP_TARGET"]
real_open = os.open
done = []


def swapping_open(path, *a, **k):
    if not done and os.fsdecode(path) in (target, os.path.basename(target)):
        done.append(1)
        os.unlink(target)
        os.symlink(os.environ["SWAP_REAL"], target)
    return real_open(path, *a, **k)


os.open = swapping_open
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
cat > "$hooks/fail_link.py" <<'EOF'
import ctypes
import os
import runpy
import sys

target = os.environ["LINK_TARGET"]
kind = os.environ.get("LINK_KIND", "")
fail_to = os.environ.get("RENAME_FAIL", "")
recreate = bool(os.environ.get("RECREATE"))
claim = os.environ.get("SWEEP_CLAIM", "")
lock = os.environ.get("SWEEP_LOCK", "")
real_link = os.link
real_rename = os.rename
real_open = os.open
real_cdll = ctypes.CDLL
state = {"linked": False, "armed": False, "recreated": False, "claimed": False}


def named(p, full):
    return bool(full) and os.fsdecode(p) in (full, os.path.basename(full))


def moving_into(dst):
    if named(dst, fail_to):
        raise PermissionError(13, "injected")
    if recreate and state["armed"] and not state["recreated"] and named(dst, target):
        state["recreated"] = True
        with open(target, "w") as fh:
            fh.write("FOREIGN\n")


def hooked_rename(src, dst, *a, **k):
    if claim and not state["claimed"] and src == lock:
        state["claimed"] = True
        open(os.path.join(lock, "p." + claim), "w").close()
    moving_into(dst)
    return real_rename(src, dst, *a, **k)


def hooked_open(path, flags, *a, **k):
    if flags & os.O_CREAT and flags & os.O_EXCL:
        moving_into(path)
    return real_open(path, flags, *a, **k)


class Lib(object):
    def __init__(self, *a, **k):
        self._lib = real_cdll(*a, **k)

    def __getattr__(self, name):
        fn = getattr(self._lib, name)
        if name not in ("renameat2", "renameatx_np"):
            return fn

        def call(*a):
            moving_into(a[3])
            return fn(*a)

        return call


def hooked_link(src, dst, *a, **k):
    if kind == "nolink":
        if named(dst, target):
            state["armed"] = True
        raise PermissionError(1, "injected")
    if kind == "dirswap" and not state["linked"] and named(dst, target):
        state["linked"] = True
        os.mkdir(target)
        try:
            return real_link(src, dst, *a, **k)
        finally:
            real_rename(target, target + ".moved")
            os.mkdir(target)
    return real_link(src, dst, *a, **k)


os.rename = hooked_rename
os.open = hooked_open
os.link = hooked_link
ctypes.CDLL = Lib
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF

echo "1. log-append.sh with a dangling symlink swapped in just before its open"
d="$w/dangle"
mkdir -p "$d"
printf 'seed\n' > "$d/x.log"
SWAP_TARGET="$d/x.log" SWAP_REAL="$d/outside.log" PY_HOOK="$hooks/swap_open.py" PATH="$shim:$PATH" \
    tmo 20 bash "$SH" --max-bytes 1000 "$d/x.log" evil 2>/dev/null
rc=$?
echo "   exit $rc"
[ -L "$d/x.log" ] || fail "the symlink was never swapped in"
[ ! -e "$d/outside.log" ] || fail "the shell writer created a file through the dangling symlink"
[ "$rc" -eq 2 ] || fail "the swapped-in symlink exited $rc, not 2"

echo "2. log-append.sh with a directory swapped in, then moved away, during its publish"
d="$w/dirswap"
mkdir -p "$d"
printf 'live-1\nlive-2\n' > "$d/x.log"
LINK_TARGET="$d/x.log" LINK_KIND=dirswap PY_HOOK="$hooks/fail_link.py" PATH="$shim:$PATH" \
    tmo 20 bash "$SH" --max-bytes 20 "$d/x.log" "newline-newline" 2>/dev/null
rc=$?
echo "   exit $rc, entries in the moved directory: $(find "$d/x.log.moved" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')"
[ -d "$d/x.log.moved" ] || fail "the directory was never swapped in"
[ -z "$(ls -A "$d/x.log.moved")" ] || fail "the publish left a stray link inside the swapped directory"
[ "$rc" -ne 0 ] || fail "a publish into a swapped directory exited 0"
[ "$(cat "$d/x.log.1")" = "$(printf 'live-1\nlive-2')" ] || fail "the old live log did not survive in .1"

echo "3. without hard links, a live log recreated under the publish"
d="$w/recreate"
mkdir -p "$d"
printf 'live-1\nlive-2\n' > "$d/x.log"
printf 'ARCHIVE\n' > "$d/x.log.1"
LINK_TARGET="$d/x.log" LINK_KIND=nolink RECREATE=1 LOG_APPEND_PY="$PY" \
    tmo 20 python3 "$hooks/fail_link.py" --max-bytes 20 "$d/x.log" "newline-newline" 2>/dev/null
rc=$?
echo "   exit $rc, live log now: $(cat "$d/x.log" 2>/dev/null)"
[ "$(cat "$d/x.log" 2>/dev/null)" = FOREIGN ] || fail "the recreated live log did not survive the publish"
[ "$rc" -ne 0 ] || fail "a publish that could not land exited 0"
[ "$(cat "$d/x.log.1")" = "$(printf 'live-1\nlive-2')" ] || fail "the old live log did not survive in .1"

echo "4. without hard links, the move to .1 and the archive restore both fail"
d="$w/keep"
mkdir -p "$d"
printf 'live-1\nlive-2\n' > "$d/x.log"
printf 'ARCHIVE\n' > "$d/x.log.1"
LINK_TARGET="$d/x.log" LINK_KIND=nolink RENAME_FAIL="$d/x.log.1" LOG_APPEND_PY="$PY" \
    tmo 20 python3 "$hooks/fail_link.py" --max-bytes 20 "$d/x.log" "newline-newline" 2>/dev/null
rc=$?
kept=$(cat "$d/x.log.1" "$d"/x.log.bak.* 2>/dev/null)
echo "   exit $rc, archive found: ${kept:-nothing}"
[ "$rc" -ne 0 ] || fail "a rotation that could not move the live log exited 0"
[ "$kept" = ARCHIVE ] || fail "the archive was deleted after a failed restore"
[ "$(cat "$d/x.log")" = "$(printf 'live-1\nlive-2')" ] || fail "the live log changed"

echo "5. an owner claims an ownerless lock between the stale sweep's scan and its rename"
d="$w/sweep"
mkdir -p "$d/x.log.lock"
printf 'junk\n' > "$d/x.log.lock/pid"
sleep 30 &
owner=$!
LINK_TARGET="$d/x.log" SWEEP_LOCK="$d/x.log.lock" SWEEP_CLAIM="$owner" LOG_APPEND_PY="$PY" \
    tmo 7 python3 "$hooks/fail_link.py" "$d/x.log" "x" 2>/dev/null
rc=$?
kill "$owner" 2>/dev/null
wait "$owner" 2>/dev/null
echo "   exit $rc (124 = still waiting on the owner)"
[ -e "$d/x.log.lock/p.$owner" ] || fail "the sweep renamed away a lock its owner had just claimed"
[ ! -e "$d/x.log" ] || fail "the writer appended under a live owner's lock"
[ "$rc" -eq 124 ] || fail "the writer stopped waiting on a live owner (exit $rc)"

echo "EVIDENCE-CLAIM holds"
