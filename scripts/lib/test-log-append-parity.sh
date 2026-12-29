#!/usr/bin/env bash
# shellcheck disable=SC2015
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SH="$HERE/log-append.sh"
MJS="$HERE/log-append.mjs"
PY="$HERE/log_append.py"

command -v node >/dev/null 2>&1 || { echo "SKIP test-log-append-parity (node not on PATH)"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP test-log-append-parity (python3 not on PATH)"; exit 0; }

. "$HERE/prim.sh" || exit 1
root=$(tmpdir) || exit 1
trap 'rm -rf "$root"' EXIT
pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "$3" ]; then ok; else bad "$1 (got '$2', want '$3')"; fi; }

run() {
    local impl=$1
    shift
    case "$impl" in
        sh) bash "$SH" "$@" ;;
        mjs) node "$MJS" "$@" ;;
        py) python3 "$PY" "$@" ;;
    esac
}

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

LINES=(
    "plain"
    "with spaces and  double  spaces"
    "unicode wörld ✓ 日本語"
    "percent %s %d \\n backslash \\"
    "quote ' and \" and \$HOME and \`tick\`"
    ""
    "-leading-dash"
    "tab	inside"
    '{"v":1,"ts":"2026-12-21T00:00:00Z","kind":"x"}'
    "tail line number eleven"
    "twelve"
)

echo "== byte parity incl. rotation"
for impl in sh mjs py; do
    d="$root/seq-$impl"
    for l in "${LINES[@]}"; do
        run "$impl" --max-bytes 90 -- "$d/deep/er/x.log" "$l" || bad "$impl append rc"
    done
done
for impl in mjs py; do
    cmp -s "$root/seq-sh/deep/er/x.log" "$root/seq-$impl/deep/er/x.log" && ok || bad "$impl x.log differs from sh"
    cmp -s "$root/seq-sh/deep/er/x.log.1" "$root/seq-$impl/deep/er/x.log.1" && ok || bad "$impl x.log.1 differs from sh"
done
[ -s "$root/seq-sh/deep/er/x.log.1" ] && ok || bad "rotation produced no .1"
[ "$(wc -c < "$root/seq-sh/deep/er/x.log" | tr -d ' ')" -le 90 ] && ok || bad "live file passes the cap"
[ "$(wc -c < "$root/seq-sh/deep/er/x.log.1" | tr -d ' ')" -le 90 ] && ok || bad ".1 passes the cap"
check "last line is the newest" "$(tail -n 1 "$root/seq-sh/deep/er/x.log")" "twelve"
[ ! -e "$root/seq-sh/deep/er/x.log.lock" ] && ok || bad "lock left behind"

echo "== a log named with a leading dash, capped, appended twice"
for impl in sh mjs py; do
    mkdir -p "$root/dash-$impl"
    (cd "$root/dash-$impl" && run "$impl" --max-bytes 1000 -- -events.log one && run "$impl" --max-bytes 1000 -- -events.log two) || bad "$impl dash-named append rc"
    check "$impl dash-named log" "$(tr '\n' ,  < "$root/dash-$impl/-events.log")" "one,two,"
done

echo "== no cap, no rotation"
for impl in sh mjs py; do
    for l in "${LINES[@]}"; do run "$impl" "$root/nocap-$impl.log" "$l"; done
done
for impl in mjs py; do cmp -s "$root/nocap-sh.log" "$root/nocap-$impl.log" && ok || bad "$impl nocap differs"; done
[ ! -e "$root/nocap-sh.log.1" ] && ok || bad "rotated without a cap"
check "nocap line count" "$(wc -l < "$root/nocap-sh.log" | tr -d ' ')" "${#LINES[@]}"
for impl in sh mjs py; do
    run "$impl" --max-bytes=30 "$root/eq-$impl.log" "aaaaaaaaaaaaaaaaaaaa"
    run "$impl" --max-bytes=30 "$root/eq-$impl.log" "bbbbbbbb"
    run "$impl" --max-bytes=30 "$root/eq-$impl.log" "c"
done
for impl in mjs py; do
    cmp -s "$root/eq-sh.log" "$root/eq-$impl.log" && ok || bad "$impl at-cap boundary differs"
    cmp -s "$root/eq-sh.log.1" "$root/eq-$impl.log.1" && ok || bad "$impl at-cap .1 differs"
done
check "exactly-at-cap append stays" "$(wc -c < "$root/eq-sh.log.1" | tr -d ' ')" "30"

echo "== file and directory modes"
check "parent dir mode" "$(mode_of "$root/seq-sh/deep")" "700"
check "nested dir mode mjs" "$(mode_of "$root/seq-mjs/deep/er")" "700"
check "nested dir mode py" "$(mode_of "$root/seq-py/deep/er")" "700"
check "file mode sh" "$(mode_of "$root/seq-sh/deep/er/x.log")" "600"
check "file mode mjs" "$(mode_of "$root/seq-mjs/deep/er/x.log")" "600"
check "file mode py" "$(mode_of "$root/seq-py/deep/er/x.log")" "600"

echo "== two concurrent writers per implementation"
for impl in sh mjs py; do
    f="$root/conc-$impl.log"
    (for i in $(seq 1 40); do run "$impl" --max-bytes 1500 "$f" "A-$i-xxxxxxxxxxxxxxxxxxxx"; done) &
    (for i in $(seq 1 40); do run "$impl" --max-bytes 1500 "$f" "B-$i-yyyyyyyyyyyyyyyyyyyy"; done) &
    wait
    all=$(cat "$f.1" "$f" 2>/dev/null | sort)
    want=$( (for i in $(seq 1 40); do echo "A-$i-xxxxxxxxxxxxxxxxxxxx"; echo "B-$i-yyyyyyyyyyyyyyyyyyyy"; done) | sort)
    check "$impl concurrent: every line present exactly once" "$all" "$want"
    [ ! -e "$f.lock" ] && ok || bad "$impl leaked its lock"
done

echo "== mixed implementations share one lock"
f="$root/mixed.log"
(for i in $(seq 1 25); do run sh --max-bytes 1500 "$f" "S-$i-ssssssssssssssssssss"; done) &
(for i in $(seq 1 25); do run mjs --max-bytes 1500 "$f" "N-$i-nnnnnnnnnnnnnnnnnnnn"; done) &
(for i in $(seq 1 25); do run py --max-bytes 1500 "$f" "P-$i-pppppppppppppppppppp"; done) &
wait
all=$(cat "$f.1" "$f" 2>/dev/null | sort)
want=$( (for i in $(seq 1 25); do echo "S-$i-ssssssssssssssssssss"; echo "N-$i-nnnnnnnnnnnnnnnnnnnn"; echo "P-$i-pppppppppppppppppppp"; done) | sort)
check "mixed: every line present exactly once" "$all" "$want"

echo "== symlink and non-regular refusal"
for impl in sh mjs py; do
    d="$root/ref-$impl"
    mkdir -p "$d"
    printf 'keep\n' > "$d/real"
    ln -s real "$d/link.log"
    run "$impl" "$d/link.log" "evil" 2>/dev/null
    check "$impl symlink target refused" "$?" "2"
    check "$impl symlink target untouched" "$(cat "$d/real")" "keep"

    mkdir "$d/dir.log"
    run "$impl" "$d/dir.log" "evil" 2>/dev/null
    check "$impl directory target refused" "$?" "2"

    printf 'x\n' > "$d/rot.log"
    ln -s real "$d/rot.log.1"
    run "$impl" --max-bytes 3 "$d/rot.log" "evil" 2>/dev/null
    check "$impl symlinked .1 refused" "$?" "2"
    check "$impl symlinked .1 target untouched" "$(cat "$d/real")" "keep"
    check "$impl live file untouched on refusal" "$(cat "$d/rot.log")" "x"

    ln -s real "$d/lk.log.lock"
    run "$impl" "$d/lk.log" "evil" 2>/dev/null
    check "$impl symlinked lock refused" "$?" "2"
    [ ! -e "$d/lk.log" ] && ok || bad "$impl wrote despite a symlinked lock"

    mkfifo "$d/fifo.log"
    run "$impl" "$d/fifo.log" "evil" 2>/dev/null
    check "$impl fifo target refused" "$?" "2"
done

echo "== usage errors"
for impl in sh mjs py; do
    run "$impl" 2>/dev/null; check "$impl no args" "$?" "64"
    run "$impl" "$root/u.log" 2>/dev/null; check "$impl missing line" "$?" "64"
    run "$impl" "$root/u.log" $'two\nlines' 2>/dev/null; check "$impl newline in line" "$?" "64"
    run "$impl" --max-bytes abc "$root/u.log" x 2>/dev/null; check "$impl bad cap" "$?" "64"
    run "$impl" --bogus "$root/u.log" x 2>/dev/null; check "$impl unknown flag" "$?" "64"
    [ ! -e "$root/u.log" ] && ok || bad "$impl wrote on a usage error"
done

tmo() {
    local secs=$1 p i=0 n
    shift
    "$@" &
    p=$!
    n=$((secs * 20))
    while kill -0 "$p" 2>/dev/null; do
        i=$((i + 1))
        if [ "$i" -gt "$n" ]; then
            kill -9 "$p" 2>/dev/null
            wait "$p" 2>/dev/null
            return 124
        fi
        sleep 0.05
    done
    wait "$p"
}
dead_pid() { sh -c 'echo $$'; }

echo "== stale lock from a dead owner is broken"
for impl in sh mjs py; do
    f="$root/stale-$impl.log"
    mkdir "$f.lock"
    : > "$f.lock/p.$(dead_pid)"
    run "$impl" "$f" "after-stale" 2>/dev/null
    check "$impl stale lock recovered rc" "$?" "0"
    check "$impl stale lock line" "$(cat "$f")" "after-stale"
    [ ! -e "$f.lock" ] && ok || bad "$impl left the reaped lock behind"
done

echo "== a lock directory with no owner file is broken after the grace"
pids=()
for impl in sh mjs py; do
    f="$root/orphan-$impl.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/pid"
    run "$impl" "$f" "after-orphan" 2>/dev/null &
    pids+=($!)
done
i=0
for impl in sh mjs py; do
    f="$root/orphan-$impl.log"
    wait "${pids[i]}"
    check "$impl orphan lock recovered rc" "$?" "0"
    check "$impl orphan lock line" "$(cat "$f")" "after-orphan"
    i=$((i + 1))
done

echo "== writers racing to reap one stale lock all land their line"
for impl in sh mjs py; do
    f="$root/race-$impl.log"
    for round in 1 2 3; do
        mkdir "$f.lock"
        : > "$f.lock/p.$(dead_pid)"
        for w in 1 2 3 4 5 6; do run "$impl" --max-bytes 400 "$f" "R$round-W$w-xxxxxxxxxxxxxxxxxxxx" & done
        wait
    done
    check "$impl reap race: every line once" "$(cat "$f.1" "$f" 2>/dev/null | sort | uniq | wc -l | tr -d ' ')" "18"
    check "$impl reap race: no line twice" "$(cat "$f.1" "$f" 2>/dev/null | wc -l | tr -d ' ')" "18"
    [ -s "$f.1" ] && ok || bad "$impl reap race never rotated"
    [ ! -e "$f.lock" ] && ok || bad "$impl reap race leaked its lock"
done
f="$root/race-inject.log"
(
    n=0
    while [ "$n" -lt 60 ]; do
        n=$((n + 1))
        if mkdir "$f.lock" 2>/dev/null; then : > "$f.lock/p.$(dead_pid)"; fi
        sleep 0.03
    done
) &
injector=$!
for impl in sh mjs py; do
    (for i in $(seq 1 12); do run "$impl" --max-bytes 800 "$f" "I-$impl-$i-zzzzzzzzzzzzzzzzzzzz" || echo "inject $impl $i rc" >> "$root/inject.err"; done) &
done
wait
kill "$injector" 2>/dev/null
wait "$injector" 2>/dev/null
rm -rf "$f.lock"
check "reaped-while-writing: every line once" "$(cat "$f.1" "$f" 2>/dev/null | sort | uniq | wc -l | tr -d ' ')" "36"
check "reaped-while-writing: no line twice" "$(cat "$f.1" "$f" 2>/dev/null | wc -l | tr -d ' ')" "36"
[ ! -e "$root/inject.err" ] && ok || bad "a writer failed while stale locks were injected: $(cat "$root/inject.err")"

echo "== a live owner's lock is never reaped, even one owned by another user"
sleep 30 &
sleeper=$!
pids=()
for impl in sh mjs py; do
    case "$impl" in
        sh) cmd=(bash "$SH") ;;
        mjs) cmd=(node "$MJS") ;;
        py) cmd=(python3 "$PY") ;;
    esac
    for who in "$sleeper" 1; do
        f="$root/live-$impl-$who.log"
        mkdir "$f.lock"
        printf '%s\n' "$who" > "$f.lock/p.$who"
        ( tmo 4 "${cmd[@]}" "$f" "intruder" 2>/dev/null; echo $? > "$root/live-$impl-$who.rc" ) &
        pids+=($!)
    done
done
wait "${pids[@]}"
kill "$sleeper" 2>/dev/null
wait "$sleeper" 2>/dev/null
for impl in sh mjs py; do
    for who in "$sleeper" 1; do
        f="$root/live-$impl-$who.log"
        check "$impl kept waiting on owner $who" "$(cat "$root/live-$impl-$who.rc" 2>/dev/null)" "124"
        [ ! -e "$f" ] && ok || bad "$impl wrote under a live owner's lock ($who)"
        [ -e "$f.lock/p.$who" ] && ok || bad "$impl reaped a live owner's lock ($who)"
    done
done

echo "== a target swapped for a symlink or a FIFO after the checks is refused, never followed or waited on"
hooks="$root/hooks"
shim="$root/shim"
mkdir -p "$hooks" "$shim"
real_stat=$(command -v stat)
cat > "$shim/stat" <<EOF
#!/bin/bash
t=\${SWAP_TARGET:-}
if [ -n "\$t" ] && [ -e "\$t" ] && [ ! -e "\$t.swapped" ]; then
    : > "\$t.swapped"
    rm -f "\$t"
    if [ "\${SWAP_KIND:-link}" = fifo ]; then mkfifo "\$t"; else ln -s "\$SWAP_REAL" "\$t"; fi
fi
exec "$real_stat" "\$@"
EOF
chmod +x "$shim/stat"
pyshim="$root/pyshim"
mkdir -p "$pyshim"
real_py=$(command -v python3)
cat > "$pyshim/python3" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do case "\$1" in -*) shift ;; *) break ;; esac; done
if [ -n "\${PY_HOOK:-}" ]; then
    s=\$1
    shift
    LOG_APPEND_PY=\$s exec "$real_py" "\$PY_HOOK" "\$@"
fi
exec "$real_py" "\$@"
EOF
chmod +x "$pyshim/python3"
cat > "$hooks/swap-open.mjs" <<'EOF'
import fs from 'node:fs';
import { execFileSync } from 'node:child_process';
const t = process.env.SWAP_TARGET;
const open = fs.openSync;
let done = false;
fs.openSync = function (p, ...rest) {
  if (!done && p === t) {
    done = true;
    fs.rmSync(t, { force: true });
    if (process.env.SWAP_KIND === 'fifo') execFileSync('mkfifo', [t]);
    else fs.symlinkSync(process.env.SWAP_REAL, t);
  }
  return open.call(this, p, ...rest);
};
EOF
cat > "$hooks/swap_open.py" <<'EOF'
import os
import runpy
import subprocess
import sys

target = os.environ["SWAP_TARGET"]
real_open = os.open
done = []


def swapping_open(path, *a, **k):
    if not done and os.fsdecode(path) in (target, os.path.basename(target)):
        done.append(1)
        os.unlink(target)
        if os.environ.get("SWAP_KIND") == "fifo":
            subprocess.check_call(["mkfifo", target])
        else:
            os.symlink(os.environ["SWAP_REAL"], target)
    return real_open(path, *a, **k)


os.open = swapping_open
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
swap_run() {
    local impl=$1 kind=$2 f=$3
    printf 'seed\n' > "$f"
    case "$impl" in
        sh) SWAP_TARGET="$f" SWAP_KIND="$kind" SWAP_REAL="$swap_real" PY_HOOK="$hooks/swap_open.py" PATH="$shim:$pyshim:$PATH" tmo 20 bash "$SH" --max-bytes 1000 "$f" evil 2>/dev/null ;;
        mjs) SWAP_TARGET="$f" SWAP_KIND="$kind" SWAP_REAL="$swap_real" tmo 20 node --import "$hooks/swap-open.mjs" "$MJS" "$f" evil 2>/dev/null ;;
        py) SWAP_TARGET="$f" SWAP_KIND="$kind" SWAP_REAL="$swap_real" LOG_APPEND_PY="$PY" tmo 20 python3 "$hooks/swap_open.py" "$f" evil 2>/dev/null ;;
    esac
}
for impl in sh mjs py; do
    d="$root/swap-$impl"
    mkdir -p "$d"
    swap_real="$d/real"
    printf 'keep\n' > "$swap_real"
    swap_run "$impl" link "$d/link.log"
    check "$impl symlink swapped in after the check: refused" "$?" "2"
    check "$impl symlink swapped in after the check: target untouched" "$(cat "$swap_real")" "keep"
    [ ! -e "$d/link.log.lock" ] && ok || bad "$impl left its lock after a symlink swap"
    swap_run "$impl" fifo "$d/fifo.log"
    check "$impl FIFO swapped in under the lock: refused, not hung" "$?" "2"
    [ ! -e "$d/fifo.log.lock" ] && ok || bad "$impl left its lock after a FIFO swap"
    swap_real="$d/outside.log"
    swap_run "$impl" link "$d/dangle.log"
    check "$impl dangling symlink swapped in before the open: refused" "$?" "2"
    [ ! -e "$d/outside.log" ] && ok || bad "$impl created a file through a dangling symlink swapped in before the open"
    [ -L "$d/dangle.log" ] && ok || bad "$impl dangling-symlink fixture never installed the symlink"
done

echo "== a failed append past a rotation keeps the old log and its archive"
big=$(head -c 3000 /dev/zero | tr '\0' x)
for impl in sh mjs py; do
    f="$root/rotfail-$impl.log"
    printf 'live-1\nlive-2\n' > "$f"
    printf 'ARCHIVE\n' > "$f.1"
    (ulimit -f 1; run "$impl" --max-bytes 100 "$f" "$big") 2>/dev/null
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 for an append the file-size limit refused"
    check "$impl failed rotation keeps the archive" "$(cat "$f.1")" "ARCHIVE"
    check "$impl failed rotation keeps the live log" "$(cat "$f")" "$(printf 'live-1\nlive-2')"
    [ ! -e "$f.lock" ] && ok || bad "$impl leaked its lock on a failed append"
    [ -z "$(ls "$f".new.* 2>/dev/null)" ] && ok || bad "$impl left a staged file behind"
done

echo "== the shell writer runs python3, else node, and refuses with neither"
bare="$root/bare"
mkdir -p "$bare/none" "$bare/node"
ln -s "$(command -v dirname)" "$bare/none/dirname"
ln -s "$(command -v dirname)" "$bare/node/dirname"
ln -s "$(command -v node)" "$bare/node/node"
for l in aaaaaaaaaaaaaaaaaaaa bbbbbbbb c; do
    env PATH=/usr/bin:/bin /bin/bash "$SH" --max-bytes=30 "$root/sys-sh.log" "$l"
    env PATH="$bare/node" /bin/bash "$SH" --max-bytes=30 "$root/node-sh.log" "$l"
done
for v in sys node; do
    cmp -s "$root/eq-sh.log" "$root/$v-sh.log" && ok || bad "$v sh: live file differs at the cap boundary"
    cmp -s "$root/eq-sh.log.1" "$root/$v-sh.log.1" && ok || bad "$v sh: rotated file differs at the cap boundary"
done
env PATH="$bare/none" /bin/bash "$SH" "$root/none-sh.log" x 2>/dev/null
check "sh with neither python3 nor node refuses" "$?" "1"
[ ! -e "$root/none-sh.log" ] && [ ! -e "$root/none-sh.log.lock" ] && ok || bad "sh wrote without python3 or node"
(cd "$HERE/.." && CDPATH=. bash lib/log-append.sh "$root/cdpath-sh.log" x)
check "sh invoked by a relative path under CDPATH=. appends" "$(cat "$root/cdpath-sh.log" 2>/dev/null)" "x"

echo "== a failed publish after a rotation restores the live log and the archive; a directory swapped in is never written into"
real_ln=$(command -v ln)
real_mv=$(command -v mv)
cat > "$shim/ln" <<EOF
#!/bin/bash
for a in "\$@"; do last=\$a; done
if [ "\${LINK_KIND:-}" = nolink ]; then exit 1; fi
if [ "\$last" = "\${LINK_TARGET:-}" ] && [ ! -e "\$last.hit" ]; then
    : > "\$last.hit"
    case "\${LINK_KIND:-err}" in
        dir) mkdir "\$last" ;;
        dirswap)
            mkdir "\$last"
            "$real_ln" "\$@"
            rc=\$?
            "$real_mv" "\$last" "\$last.moved"
            mkdir "\$last"
            exit \$rc
            ;;
        *) exit 1 ;;
    esac
fi
exec "$real_ln" "\$@"
EOF
chmod +x "$shim/ln"
cat > "$shim/mv" <<EOF
#!/bin/bash
last=\${!#}
if [ -n "\${SWEEP_CLAIM:-}" ] && [ ! -e "\$SWEEP_LOCK.claimhit" ]; then
    for a in "\$@"; do
        if [ "\$a" = "\$SWEEP_LOCK" ]; then
            : > "\$SWEEP_LOCK.claimhit"
            : > "\$SWEEP_LOCK/p.\$SWEEP_CLAIM"
        fi
    done
fi
if [ -n "\${MV_FAIL:-}" ] && [ "\$last" = "\$MV_FAIL" ] && { [ -n "\${FAIL_ALL:-}" ] || [ ! -e "\$MV_FAIL.mvhit" ]; }; then
    : > "\$MV_FAIL.mvhit"
    exit 1
fi
if [ -n "\${RECREATE:-}" ] && [ "\$last" = "\${LINK_TARGET:-}" ] && [ ! -e "\$last.rchit" ]; then
    : > "\$last.rchit"
    printf 'FOREIGN\\n' > "\$last"
fi
exec "$real_mv" "\$@"
EOF
chmod +x "$shim/mv"
cat > "$hooks/fail-link.mjs" <<'EOF'
import fs from 'node:fs';
const t = process.env.LINK_TARGET;
const kind = process.env.LINK_KIND;
const failTo = process.env.RENAME_FAIL;
const failAll = Boolean(process.env.FAIL_ALL);
const recreate = Boolean(process.env.RECREATE);
const writeSwap = Boolean(process.env.WRITE_SWAP);
const { linkSync: link, renameSync: rename, openSync: open, writeSync: write } = fs;
const copies = new Set();
let swapped = false;
let linked = false;
let failed = false;
let armed = false;
let recreated = false;
const movingInto = (dst, src = 'copy') => {
  if (failTo && dst === failTo && (failAll || !failed)) {
    failed = true;
    fs.appendFileSync(`${failTo}.hits`, `${src.split('/').pop()}\n`);
    throw Object.assign(new Error('injected'), { code: 'EACCES' });
  }
  if (recreate && armed && !recreated && dst === t) {
    recreated = true;
    fs.writeFileSync(t, 'FOREIGN\n');
  }
};
fs.renameSync = function (a, b) {
  movingInto(b, a);
  return rename.call(this, a, b);
};
fs.openSync = function (p, flags, ...rest) {
  if (typeof flags === 'number' && (flags & fs.constants.O_EXCL)) {
    movingInto(p);
    const fd = open.call(this, p, flags, ...rest);
    if (p === t) copies.add(fd);
    return fd;
  }
  return open.call(this, p, flags, ...rest);
};
fs.writeSync = function (fd, ...rest) {
  if (writeSwap && copies.has(fd) && !swapped) {
    swapped = true;
    fs.unlinkSync(t);
    fs.writeFileSync(t, 'FOREIGN\n');
    throw Object.assign(new Error('injected'), { code: 'EIO' });
  }
  return write.call(this, fd, ...rest);
};
fs.linkSync = function (a, b) {
  if (kind === 'nolink') {
    if (b === t) armed = true;
    throw Object.assign(new Error('injected'), { code: 'EPERM' });
  }
  if (!linked && b === t) {
    linked = true;
    if (kind === 'dir') fs.mkdirSync(t);
    else if (kind === 'dirswap') {
      fs.mkdirSync(t);
      try {
        return link.call(this, a, b);
      } finally {
        rename.call(fs, t, `${t}.moved`);
        fs.mkdirSync(t);
      }
    } else throw Object.assign(new Error('injected'), { code: 'EEXIST' });
  }
  return link.call(this, a, b);
};
EOF
cat > "$hooks/fail_link.py" <<'EOF'
import ctypes
import os
import runpy
import sys

target = os.environ["LINK_TARGET"]
kind = os.environ.get("LINK_KIND", "")
fail_to = os.environ.get("RENAME_FAIL", "")
fail_all = bool(os.environ.get("FAIL_ALL"))
recreate = bool(os.environ.get("RECREATE"))
write_swap = bool(os.environ.get("WRITE_SWAP"))
real_link = os.link
real_write = os.write
real_rename = os.rename
real_open = os.open
real_cdll = ctypes.CDLL
state = {"linked": False, "failed": False, "armed": False, "recreated": False, "swapped": False}
copies = set()


def named(p, full):
    return bool(full) and os.fsdecode(p) in (full, os.path.basename(full))


def moving_into(dst, src=b"copy"):
    if named(dst, fail_to) and (fail_all or not state["failed"]):
        state["failed"] = True
        with open(fail_to + ".hits", "a") as fh:
            fh.write(os.path.basename(os.fsdecode(src)) + "\n")
        raise PermissionError(13, "injected")
    if recreate and state["armed"] and not state["recreated"] and named(dst, target):
        state["recreated"] = True
        with open(target, "w") as fh:
            fh.write("FOREIGN\n")


def failing_rename(src, dst, *a, **k):
    moving_into(dst, src)
    return real_rename(src, dst, *a, **k)


def failing_open(path, flags, *a, **k):
    if flags & os.O_CREAT and flags & os.O_EXCL:
        moving_into(path)
        fd = real_open(path, flags, *a, **k)
        if named(path, target):
            copies.add(fd)
        return fd
    return real_open(path, flags, *a, **k)


def failing_write(fd, data):
    if write_swap and fd in copies and not state["swapped"]:
        state["swapped"] = True
        os.unlink(target)
        with open(target, "w") as fh:
            fh.write("FOREIGN\n")
        raise OSError(5, "injected")
    return real_write(fd, data)


class Lib(object):
    def __init__(self, *a, **k):
        self._lib = real_cdll(*a, **k)

    def __getattr__(self, name):
        fn = getattr(self._lib, name)
        if name not in ("renameat2", "renameatx_np", "renamex_np"):
            return fn

        def call(*a):
            if os.environ.get("NOEXCL"):
                ctypes.set_errno(22)
                return -1
            moving_into(*((a[1], a[0]) if name == "renamex_np" else (a[3], a[1])))
            return fn(*a)

        return call


def failing_link(src, dst, *a, **k):
    if kind == "nolink":
        if named(dst, target):
            state["armed"] = True
        raise PermissionError(1, "injected")
    if not state["linked"] and named(dst, target):
        state["linked"] = True
        if kind == "dir":
            os.mkdir(target)
        elif kind == "dirswap":
            os.mkdir(target)
            try:
                return real_link(src, dst, *a, **k)
            finally:
                real_rename(target, target + ".moved")
                os.mkdir(target)
        else:
            raise FileExistsError(17, "injected")
    return real_link(src, dst, *a, **k)


os.rename = failing_rename
os.open = failing_open
os.write = failing_write
os.link = failing_link
ctypes.CDLL = Lib
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
link_run() {
    local impl=$1 kind=$2 f=$3 fail_to=${4:-}
    shift 3
    [ $# -eq 0 ] || shift
    printf 'live-1\nlive-2\n' > "$f"
    printf 'ARCHIVE\n' > "$f.1"
    case "$impl" in
        sh) LINK_TARGET="$f" LINK_KIND="$kind" MV_FAIL="$fail_to" RENAME_FAIL="$fail_to" PY_HOOK="$hooks/fail_link.py" PATH="$shim:$pyshim:$PATH" tmo 20 env RECREATE= FAIL_ALL= NOEXCL= WRITE_SWAP= "$@" bash "$SH" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
        mjs) LINK_TARGET="$f" LINK_KIND="$kind" RENAME_FAIL="$fail_to" tmo 20 env RECREATE= FAIL_ALL= NOEXCL= WRITE_SWAP= "$@" node --import "$hooks/fail-link.mjs" "$MJS" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
        py) LINK_TARGET="$f" LINK_KIND="$kind" RENAME_FAIL="$fail_to" LOG_APPEND_PY="$PY" tmo 20 env RECREATE= FAIL_ALL= NOEXCL= WRITE_SWAP= "$@" python3 "$hooks/fail_link.py" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
    esac
}
for impl in sh mjs py; do
    d="$root/pub-$impl"
    mkdir -p "$d"
    link_run "$impl" err "$d/a.log"
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 after a failed publish"
    check "$impl failed publish keeps the live log" "$(cat "$d/a.log")" "$(printf 'live-1\nlive-2')"
    check "$impl failed publish keeps the archive" "$(cat "$d/a.log.1")" "ARCHIVE"
    [ -z "$(ls "$d"/a.log.new.* "$d"/a.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file behind"
    [ ! -e "$d/a.log.lock" ] && ok || bad "$impl leaked its lock on a failed publish"
    link_run "$impl" nolink "$d/c.log"
    check "$impl on a filesystem without hard links: rotation succeeds" "$?" "0"
    check "$impl on a filesystem without hard links: the line lands" "$(cat "$d/c.log")" "newline-newline"
    check "$impl on a filesystem without hard links: the old log is the archive" "$(cat "$d/c.log.1")" "$(printf 'live-1\nlive-2')"
    [ -z "$(ls "$d"/c.log.new.* "$d"/c.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file without hard links"
    link_run "$impl" nolink "$d/e.log" "$d/e.log.1"
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 when the live log could not move to .1 without hard links"
    check "$impl without hard links, failed move to .1: the live log stays" "$(cat "$d/e.log")" "$(printf 'live-1\nlive-2')"
    check "$impl without hard links, failed move to .1: the archive survives as .1" "$(cat "$d/e.log.1")" "ARCHIVE"
    [ -z "$(ls "$d"/e.log.new.* "$d"/e.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file after a failed move to .1"
    link_run "$impl" nolink "$d/g.log" "$d/g.log"
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 when neither link nor move could publish"
    check "$impl without hard links, failed publish: the live log is restored" "$(cat "$d/g.log")" "$(printf 'live-1\nlive-2')"
    check "$impl without hard links, failed publish: the archive is restored" "$(cat "$d/g.log.1")" "ARCHIVE"
    [ -z "$(ls "$d"/g.log.new.* "$d"/g.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file after a failed publish"
    link_run "$impl" dir "$d/b.log"
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 with a directory at the log path"
    [ -d "$d/b.log" ] && [ -z "$(ls -A "$d/b.log")" ] && ok || bad "$impl wrote into a directory swapped in at the log path"
    check "$impl directory swap: the old live log survives in .1" "$(cat "$d/b.log.1")" "$(printf 'live-1\nlive-2')"
    check "$impl directory swap: the previous archive survives" "$(cat "$d"/b.log.bak.* 2>/dev/null)" "ARCHIVE"
    link_run "$impl" dirswap "$d/m.log"
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 with a directory swapped in during the publish"
    [ -d "$d/m.log.moved" ] && ok || bad "$impl directory-swap fixture never moved the directory"
    [ -z "$(ls -A "$d/m.log.moved" 2>/dev/null)" ] && ok || bad "$impl left a stray link inside a directory swapped away during the publish"
    [ -z "$(ls -A "$d/m.log" 2>/dev/null)" ] && ok || bad "$impl wrote into the directory swapped in during the publish"
    check "$impl directory swapped during the publish: the old live log survives in .1" "$(cat "$d/m.log.1")" "$(printf 'live-1\nlive-2')"
    link_run "$impl" nolink "$d/k.log" "$d/k.log.1" FAIL_ALL=1
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 when neither the move to .1 nor the archive restore worked"
    check "$impl without hard links, failed move and failed restore: the live log stays" "$(cat "$d/k.log")" "$(printf 'live-1\nlive-2')"
    check "$impl without hard links, failed move and failed restore: the archive survives" "$(cat "$d/k.log.1" "$d"/k.log.bak.* 2>/dev/null)" "ARCHIVE"
    check "$impl without hard links, failed move and failed restore: the move and the restore were each tried once" "$(sed 's/\.[0-9]*$//' "$d/k.log.1.hits" 2>/dev/null | sort | tr '\n' ' ')" "k.log k.log.bak "
    link_run "$impl" nolink "$d/n.log" "" RECREATE=1
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 after a live log reappeared under the publish"
    check "$impl without hard links, a live log recreated under the publish is never clobbered" "$(cat "$d/n.log" 2>/dev/null)" "FOREIGN"
    check "$impl without hard links, recreated live log: the old live log survives in .1" "$(cat "$d/n.log.1" 2>/dev/null)" "$(printf 'live-1\nlive-2')"
    [ -z "$(ls "$d"/n.log.new.* 2>/dev/null)" ] && ok || bad "$impl left a staged file after a recreated live log"
    link_run "$impl" nolink "$d/x.log" "" NOEXCL=1
    check "$impl without hard links or a no-replace rename: rotation succeeds" "$?" "0"
    check "$impl without hard links or a no-replace rename: the line lands" "$(cat "$d/x.log")" "newline-newline"
    check "$impl without hard links or a no-replace rename: the old log is the archive" "$(cat "$d/x.log.1")" "$(printf 'live-1\nlive-2')"
    [ -z "$(ls "$d"/x.log.new.* "$d"/x.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file without a no-replace rename"
    link_run "$impl" nolink "$d/y.log" "" RECREATE=1 NOEXCL=1
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 after a live log reappeared under a copy publish"
    check "$impl without a no-replace rename, a live log recreated under the publish is never clobbered" "$(cat "$d/y.log" 2>/dev/null)" "FOREIGN"
    link_run "$impl" nolink "$d/w.log" "" NOEXCL=1 WRITE_SWAP=1
    rc=$?
    [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 after a failed write to its publish copy"
    check "$impl a file swapped in under a failed publish copy is never deleted" "$(cat "$d/w.log" 2>/dev/null)" "FOREIGN"
    check "$impl a failed publish copy: the old live log survives in .1" "$(cat "$d/w.log.1" 2>/dev/null)" "$(printf 'live-1\nlive-2')"
done

shim2="$root/shim2"
mkdir -p "$shim2"

echo "== a writer that cannot write its owner marker leaves no marker behind"
pids=()
for impl in sh mjs py; do
    case "$impl" in
        sh) cmd=(bash "$SH") ;;
        mjs) cmd=(node "$MJS") ;;
        py) cmd=(python3 "$PY") ;;
    esac
    f="$root/claim-$impl.log"
    ( ( ulimit -f 0; tmo 40 "${cmd[@]}" "$f" "x" 2>/dev/null ); echo $? > "$root/claim-$impl.rc" ) &
    pids+=($!)
done
wait "${pids[@]}"
for impl in sh mjs py; do
    f="$root/claim-$impl.log"
    [ "$(cat "$root/claim-$impl.rc")" -ne 0 ] && ok || bad "$impl exited 0 without owning the lock"
    [ ! -e "$f.lock" ] && ok || bad "$impl left a lock behind after a failed owner write"
done

echo "== an ownerless lock swapped for a symlink during the sweep never deletes outside the lock"
real_rmdir=$(command -v rmdir)
cat > "$shim2/rmdir" <<EOF
#!/bin/bash
last=\${!#}
if [ -n "\${SWEEP_LOCK:-}" ] && [ -n "\${SWEEP_PUBLISH:-}\${SWEEP_VICTIM:-}" ] && [ "\$last" = "\$SWEEP_LOCK" ] && [ ! -e "\$SWEEP_LOCK.hit" ]; then
    : > "\$SWEEP_LOCK.hit"
    if [ -n "\${SWEEP_PUBLISH:-}" ]; then
        : > "\$SWEEP_LOCK/p.\$SWEEP_PUBLISH"
    else
        rm -rf "\$SWEEP_LOCK"
        ln -s "\$SWEEP_VICTIM" "\$SWEEP_LOCK"
    fi
fi
exec "$real_rmdir" "\$@"
EOF
chmod +x "$shim2/rmdir"
cat > "$hooks/swap-rmdir.mjs" <<'EOF'
import fs from 'node:fs';
const t = process.env.SWEEP_LOCK;
const rmdir = fs.rmdirSync;
let done = false;
const rename = fs.renameSync;
let claimed = false;
fs.renameSync = function (a, b) {
  if (!claimed && process.env.SWEEP_CLAIM && a === t) {
    claimed = true;
    fs.writeFileSync(`${t}/p.${process.env.SWEEP_CLAIM}`, '');
  }
  return rename.call(this, a, b);
};
fs.rmdirSync = function (p, ...rest) {
  if (!done && p === t && (process.env.SWEEP_PUBLISH || process.env.SWEEP_VICTIM)) {
    done = true;
    if (process.env.SWEEP_PUBLISH) {
      fs.writeFileSync(`${t}/p.${process.env.SWEEP_PUBLISH}`, '');
    } else {
      fs.rmSync(t, { recursive: true, force: true });
      fs.symlinkSync(process.env.SWEEP_VICTIM, t);
    }
  }
  return rmdir.call(this, p, ...rest);
};
EOF
cat > "$hooks/swap_rmdir.py" <<'EOF'
import os
import runpy
import shutil
import sys

target = os.environ["SWEEP_LOCK"]
real_rmdir = os.rmdir
done = []


def swapping_rmdir(path, *a, **k):
    if not done and path == target and (os.environ.get("SWEEP_PUBLISH") or os.environ.get("SWEEP_VICTIM")):
        done.append(1)
        if os.environ.get("SWEEP_PUBLISH"):
            open(os.path.join(target, "p." + os.environ["SWEEP_PUBLISH"]), "w").close()
        else:
            shutil.rmtree(target)
            os.symlink(os.environ["SWEEP_VICTIM"], target)
    return real_rmdir(path, *a, **k)


os.rmdir = swapping_rmdir
real_rename = os.rename
claimed = []


def claiming_rename(src, dst, *a, **k):
    if not claimed and os.environ.get("SWEEP_CLAIM") and src == target:
        claimed.append(1)
        open(os.path.join(target, "p." + os.environ["SWEEP_CLAIM"]), "w").close()
    return real_rename(src, dst, *a, **k)


os.rename = claiming_rename
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
pids=()
for impl in sh mjs py; do
    d="$root/sweep-$impl"
    mkdir -p "$d/victim"
    printf 'keep\n' > "$d/victim/victim.txt"
    printf 'keep\n' > "$d/victim/pid"
    f="$d/s.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/pid"
    printf 'marker\n' > "$f.lock/r.4242"
    case "$impl" in
        sh) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" PY_HOOK="$hooks/swap_rmdir.py" PATH="$shim2:$pyshim:$PATH" tmo 30 bash "$SH" "$f" "after-sweep" 2>/dev/null ;;
        mjs) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" tmo 30 node --import "$hooks/swap-rmdir.mjs" "$MJS" "$f" "after-sweep" 2>/dev/null ;;
        py) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" LOG_APPEND_PY="$PY" tmo 30 python3 "$hooks/swap_rmdir.py" "$f" "after-sweep" 2>/dev/null ;;
    esac &
    pids+=($!)
done
wait "${pids[@]}"
for impl in sh mjs py; do
    d="$root/sweep-$impl"
    f="$d/s.log"
    check "$impl symlink swapped in at the lock path during the sweep: the append still lands" "$(cat "$f" 2>/dev/null)" "after-sweep"
    check "$impl sweep never deleted a file outside the lock" "$(cat "$d/victim/victim.txt" "$d/victim/pid")" "$(printf 'keep\nkeep')"
    [ ! -e "$f.lock" ] && ok || bad "$impl left a lock behind after the sweep"
    links=0
    for st in "$f".lock.stale.*; do
        [ -L "$st" ] && links=$((links + 1))
    done
    check "$impl sweep fixture really installed the symlink" "$links" "1"
done
sleep 30 &
live_owner=$!
pids=()
for impl in sh mjs py; do
    for when in rmdir rename; do
        d="$root/rescan-$impl-$when"
        mkdir -p "$d"
        f="$d/r.log"
        mkdir "$f.lock"
        printf 'junk\n' > "$f.lock/pid"
        if [ "$when" = rmdir ]; then
            set -- SWEEP_PUBLISH="$live_owner"
        else
            set -- SWEEP_CLAIM="$live_owner"
        fi
        case "$impl" in
            sh) ( SWEEP_LOCK="$f.lock" PY_HOOK="$hooks/swap_rmdir.py" PATH="$shim2:$shim:$pyshim:$PATH" tmo 7 env "$@" bash "$SH" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
            mjs) ( SWEEP_LOCK="$f.lock" tmo 7 env "$@" node --import "$hooks/swap-rmdir.mjs" "$MJS" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
            py) ( SWEEP_LOCK="$f.lock" LOG_APPEND_PY="$PY" tmo 7 env "$@" python3 "$hooks/swap_rmdir.py" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
        esac
        pids+=($!)
    done
done
wait "${pids[@]}"
kill "$live_owner" 2>/dev/null
wait "$live_owner" 2>/dev/null
for impl in sh mjs py; do
    for when in rmdir rename; do
        d="$root/rescan-$impl-$when"
        f="$d/r.log"
        check "$impl kept waiting on an owner that claimed the lock before the sweep's $when" "$(cat "$d/rc")" "124"
        [ -e "$f.lock/p.$live_owner" ] && ok || bad "$impl removed the lock of an owner that claimed it before the sweep's $when"
        [ -z "$(ls -d "$f".lock.stale.* 2>/dev/null)" ] && ok || bad "$impl left a lock with a live owner marker renamed away ($when)"
        [ ! -e "$f" ] && ok || bad "$impl wrote under a live owner's lock after the sweep's $when"
    done
done
pids=()
for impl in sh mjs py; do
    d="$root/junk-$impl"
    mkdir -p "$d"
    f="$d/j.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/p.12junk"
    printf 'marker\n' > "$f.lock/r.4242"
    run "$impl" "$f" "after-junk" 2>/dev/null &
    pids+=($!)
done
i=0
for impl in sh mjs py; do
    f="$root/junk-$impl/j.log"
    wait "${pids[i]}"
    check "$impl malformed owner marker: the append lands" "$?" "0"
    check "$impl malformed owner marker: the line is there" "$(cat "$f")" "after-junk"
    check "$impl sweep keeps the unrecognised entries instead of deleting them" "$(cat "$f".lock.stale.*/r.4242 2>/dev/null)" "marker"
    i=$((i + 1))
done

echo "log-append parity: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || { echo "FAIL test-log-append-parity"; exit 1; }
echo "PASS test-log-append-parity"
