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

echo "== stale lock from a dead owner is broken"
for impl in sh mjs py; do
    f="$root/stale-$impl.log"
    mkdir "$f.lock"
    sh -c 'echo $$' > "$f.lock/pid"
    run "$impl" "$f" "after-stale" 2>/dev/null
    check "$impl stale lock recovered rc" "$?" "0"
    check "$impl stale lock line" "$(cat "$f")" "after-stale"
done

echo "log-append parity: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || { echo "FAIL test-log-append-parity"; exit 1; }
echo "PASS test-log-append-parity"
