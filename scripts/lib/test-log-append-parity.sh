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
for impl in sh mjs py; do
    f="$root/orphan-$impl.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/pid"
    run "$impl" "$f" "after-orphan" 2>/dev/null
    check "$impl orphan lock recovered rc" "$?" "0"
    check "$impl orphan lock line" "$(cat "$f")" "after-orphan"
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
    if not done and path == target:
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
        sh) SWAP_TARGET="$f" SWAP_KIND="$kind" SWAP_REAL="$swap_real" PATH="$shim:$PATH" tmo 20 bash "$SH" --max-bytes 1000 "$f" evil 2>/dev/null ;;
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

echo "== rotation threshold reads the size with the platform's own stat"
for l in aaaaaaaaaaaaaaaaaaaa bbbbbbbb c; do
    env PATH=/usr/bin:/bin /bin/bash "$SH" --max-bytes=30 "$root/sys-sh.log" "$l"
done
cmp -s "$root/eq-sh.log" "$root/sys-sh.log" && ok || bad "system-PATH sh: live file differs at the cap boundary"
cmp -s "$root/eq-sh.log.1" "$root/sys-sh.log.1" && ok || bad "system-PATH sh: rotated file differs at the cap boundary"
if [ "$(uname -s)" = Darwin ]; then
    /usr/bin/stat -c %s "$root" > /dev/null 2>&1 && bad "BSD stat accepted the GNU -c form" || ok # gnu-ok: asserts BSD stat rejects the GNU form
    check "BSD stat -f %z reads the byte size" "$(/usr/bin/stat -f %z "$root/eq-sh.log.1")" "30"
fi

echo "== a failed publish after a rotation restores the live log and the archive; a directory swapped in is never written into"
real_ln=$(command -v ln)
cat > "$shim/ln" <<EOF
#!/bin/bash
for a in "\$@"; do last=\$a; done
if [ "\${LINK_KIND:-}" = nolink ]; then exit 1; fi
if [ "\$last" = "\${LINK_TARGET:-}" ] && [ ! -e "\$last.hit" ]; then
    : > "\$last.hit"
    if [ "\${LINK_KIND:-err}" = dir ]; then mkdir "\$last"; else exit 1; fi
fi
exec "$real_ln" "\$@"
EOF
chmod +x "$shim/ln"
real_mv=$(command -v mv)
cat > "$shim/mv" <<EOF
#!/bin/bash
last=\${!#}
if [ -n "\${MV_FAIL:-}" ] && [ "\$last" = "\$MV_FAIL" ] && [ ! -e "\$MV_FAIL.mvhit" ]; then
    : > "\$MV_FAIL.mvhit"
    exit 1
fi
exec "$real_mv" "\$@"
EOF
chmod +x "$shim/mv"
cat > "$hooks/fail-link.mjs" <<'EOF'
import fs from 'node:fs';
const t = process.env.LINK_TARGET;
const link = fs.linkSync;
const rename = fs.renameSync;
let done = false;
let renamed = false;
fs.renameSync = function (a, b) {
  if (!renamed && process.env.RENAME_FAIL && b === process.env.RENAME_FAIL) {
    renamed = true;
    throw Object.assign(new Error('injected'), { code: 'EACCES' });
  }
  return rename.call(this, a, b);
};
fs.linkSync = function (a, b) {
  if (process.env.LINK_KIND === 'nolink') throw Object.assign(new Error('injected'), { code: 'EPERM' });
  if (!done && b === t) {
    done = true;
    if (process.env.LINK_KIND === 'dir') fs.mkdirSync(t);
    else throw Object.assign(new Error('injected'), { code: 'EEXIST' });
  }
  return link.call(this, a, b);
};
EOF
cat > "$hooks/fail_link.py" <<'EOF'
import os
import runpy
import sys

target = os.environ["LINK_TARGET"]
real_link = os.link
real_rename = os.rename
done = []
renamed = []


def failing_rename(src, dst, *a, **k):
    if not renamed and os.environ.get("RENAME_FAIL") and dst == os.environ["RENAME_FAIL"]:
        renamed.append(1)
        raise PermissionError(13, "injected")
    return real_rename(src, dst, *a, **k)


os.rename = failing_rename


def failing_link(src, dst, *a, **k):
    if os.environ.get("LINK_KIND") == "nolink":
        raise PermissionError(1, "injected")
    if not done and dst == target:
        done.append(1)
        if os.environ.get("LINK_KIND") == "dir":
            os.mkdir(target)
        else:
            raise FileExistsError(17, "injected")
    return real_link(src, dst, *a, **k)


os.link = failing_link
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
link_run() {
    local impl=$1 kind=$2 f=$3 fail_to=${4:-}
    printf 'live-1\nlive-2\n' > "$f"
    printf 'ARCHIVE\n' > "$f.1"
    case "$impl" in
        sh) LINK_TARGET="$f" LINK_KIND="$kind" MV_FAIL="$fail_to" PATH="$shim:$PATH" tmo 20 bash "$SH" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
        mjs) LINK_TARGET="$f" LINK_KIND="$kind" RENAME_FAIL="$fail_to" tmo 20 node --import "$hooks/fail-link.mjs" "$MJS" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
        py) LINK_TARGET="$f" LINK_KIND="$kind" RENAME_FAIL="$fail_to" LOG_APPEND_PY="$PY" tmo 20 python3 "$hooks/fail_link.py" --max-bytes 20 "$f" "newline-newline" 2>/dev/null ;;
    esac
}
for impl in sh mjs py; do
    d="$root/pub-$impl"
    mkdir -p "$d"
    if [ "$impl" != sh ]; then
        link_run "$impl" err "$d/a.log"
        rc=$?
        [ "$rc" -ne 0 ] && ok || bad "$impl exited 0 after a failed publish"
        check "$impl failed publish keeps the live log" "$(cat "$d/a.log")" "$(printf 'live-1\nlive-2')"
        check "$impl failed publish keeps the archive" "$(cat "$d/a.log.1")" "ARCHIVE"
        [ -z "$(ls "$d"/a.log.new.* "$d"/a.log.bak.* 2>/dev/null)" ] && ok || bad "$impl left a staged or backup file behind"
        [ ! -e "$d/a.log.lock" ] && ok || bad "$impl leaked its lock on a failed publish"
    fi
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
done

echo "== the shell writer bounds only the open: a FIFO at the staging path is refused, a slow write is not killed, TERM stops the append"
shim2="$root/shim2"
mkdir -p "$shim2"
real_mktemp=$(command -v mktemp)
cat > "$shim2/mktemp" <<EOF
#!/bin/bash
p=\$("$real_mktemp" "\$@") || exit 1
if [ -n "\${PLANT_FIFO:-}" ]; then rm -f "\$p"; mkfifo "\$p"; fi
printf '%s\n' "\$p"
EOF
cat > "$shim2/stat" <<EOF
#!/bin/bash
case "\$*" in *"/dev/fd/9"*) [ -z "\${SLOW_STAT:-}" ] || sleep "\$SLOW_STAT" ;; esac
exec "$real_stat" "\$@"
EOF
chmod +x "$shim2/mktemp" "$shim2/stat"
f="$root/fifo-stage.log"
printf 'live-1\nlive-2\n' > "$f"
PLANT_FIFO=1 PATH="$shim2:$PATH" tmo 20 bash "$SH" --max-bytes 20 "$f" "newline-newline" 2>/dev/null
check "sh FIFO at the staging path: refused, not hung" "$?" "2"
check "sh FIFO at the staging path: live log untouched" "$(cat "$f")" "$(printf 'live-1\nlive-2')"
[ ! -e "$f.lock" ] && ok || bad "sh left its lock after a FIFO at the staging path"
[ -z "$(ls "$f".new.* 2>/dev/null)" ] && ok || bad "sh left the planted FIFO behind"
f="$root/slow.log"
SLOW_STAT=4 PATH="$shim2:$PATH" tmo 30 bash "$SH" "$f" "slow-line"
check "sh slow write after the open is not killed" "$?" "0"
check "sh slow write after the open lands its line" "$(cat "$f")" "slow-line"
f="$root/term.log"
SLOW_STAT=4 PATH="$shim2:$PATH" bash "$SH" "$f" "term-line" 2>/dev/null &
w=$!
n=0
while [ -z "$(ls "$f.lock"/r.* 2>/dev/null)" ] && [ "$n" -lt 100 ]; do
    sleep 0.05
    n=$((n + 1))
done
kill -TERM "$w"
wait "$w" 2>/dev/null
check "sh TERM during the append exits 143" "$?" "143"
sleep 5
[ ! -s "$f" ] && ok || bad "sh append child kept writing after TERM"
[ ! -e "$f.lock" ] && ok || bad "sh left its lock after TERM"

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
if [ -n "\${SWEEP_LOCK:-}" ] && [ "\$last" = "\$SWEEP_LOCK" ] && [ ! -e "\$SWEEP_LOCK.hit" ]; then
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
fs.rmdirSync = function (p, ...rest) {
  if (!done && p === t) {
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
    if not done and path == target:
        done.append(1)
        if os.environ.get("SWEEP_PUBLISH"):
            open(os.path.join(target, "p." + os.environ["SWEEP_PUBLISH"]), "w").close()
        else:
            shutil.rmtree(target)
            os.symlink(os.environ["SWEEP_VICTIM"], target)
    return real_rmdir(path, *a, **k)


os.rmdir = swapping_rmdir
script = os.environ["LOG_APPEND_PY"]
sys.argv = [script] + sys.argv[1:]
runpy.run_path(script, run_name="__main__")
EOF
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
        sh) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" PATH="$shim2:$PATH" tmo 30 bash "$SH" "$f" "after-sweep" 2>/dev/null ;;
        mjs) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" tmo 30 node --import "$hooks/swap-rmdir.mjs" "$MJS" "$f" "after-sweep" 2>/dev/null ;;
        py) SWEEP_LOCK="$f.lock" SWEEP_VICTIM="$d/victim" LOG_APPEND_PY="$PY" tmo 30 python3 "$hooks/swap_rmdir.py" "$f" "after-sweep" 2>/dev/null ;;
    esac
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
    d="$root/rescan-$impl"
    mkdir -p "$d"
    f="$d/r.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/pid"
    case "$impl" in
        sh) ( SWEEP_LOCK="$f.lock" SWEEP_PUBLISH="$live_owner" PATH="$shim2:$PATH" tmo 7 bash "$SH" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
        mjs) ( SWEEP_LOCK="$f.lock" SWEEP_PUBLISH="$live_owner" tmo 7 node --import "$hooks/swap-rmdir.mjs" "$MJS" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
        py) ( SWEEP_LOCK="$f.lock" SWEEP_PUBLISH="$live_owner" LOG_APPEND_PY="$PY" tmo 7 python3 "$hooks/swap_rmdir.py" "$f" "x" 2>/dev/null; echo $? > "$d/rc" ) & ;;
    esac
    pids+=($!)
done
wait "${pids[@]}"
kill "$live_owner" 2>/dev/null
wait "$live_owner" 2>/dev/null
for impl in sh mjs py; do
    d="$root/rescan-$impl"
    f="$d/r.log"
    check "$impl kept waiting on an owner that appeared during the sweep" "$(cat "$d/rc")" "124"
    [ -e "$f.lock/p.$live_owner" ] && ok || bad "$impl removed the lock of an owner that appeared during the sweep"
    [ -z "$(ls -d "$f".lock.stale.* 2>/dev/null)" ] && ok || bad "$impl renamed away a lock with a live owner marker"
done
for impl in sh mjs py; do
    d="$root/junk-$impl"
    mkdir -p "$d"
    f="$d/j.log"
    mkdir "$f.lock"
    printf 'junk\n' > "$f.lock/p.12junk"
    printf 'marker\n' > "$f.lock/r.4242"
    run "$impl" "$f" "after-junk" 2>/dev/null
    check "$impl malformed owner marker: the append lands" "$?" "0"
    check "$impl malformed owner marker: the line is there" "$(cat "$f")" "after-junk"
    check "$impl sweep keeps the unrecognised entries instead of deleting them" "$(cat "$f".lock.stale.*/r.4242 2>/dev/null)" "marker"
done

echo "log-append parity: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || { echo "FAIL test-log-append-parity"; exit 1; }
echo "PASS test-log-append-parity"
