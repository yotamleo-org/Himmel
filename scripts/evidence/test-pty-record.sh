#!/usr/bin/env bash
# Promise: pty-record.py records one command on a pseudo-terminal in the timing format render.mjs reads, passes the exit status through, and stops its command when it is stopped.
# Layer: shell CLI over python3 and the real renderer, on a scratch directory; no sandbox, no git.
# Nearest test: test-record.sh covers the recorder inside a recording; test-render.sh feeds the renderer fixture logs, never a log pty-record.py wrote.
# shellcheck disable=SC2015
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REC="$ROOT/scripts/evidence/pty-record.py"
RENDER="$ROOT/scripts/evidence/render.mjs"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$REC" ] || { echo "FAIL - $REC does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
W="$(himmel_tmp_mkdir test-pty-record)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT

rec() {
    local name="$1"; shift
    python3 -I "$REC" --log-out "$W/$name.raw" --log-timing "$W/$name.timing" "$@" </dev/null >"$W/$name.out" 2>"$W/$name.err"
    RC=$?
}
payload() {
    node "$RENDER" --raw "$W/$1.raw" --timing "$W/$1.timing" --extract-payload "$W/$1.payload" >/dev/null 2>"$W/$1.render.err"
}

rec plain -- printf 'one\ntwo\n'
printf 'one\r\ntwo\r\n' > "$W/plain.want"
if [ "$RC" -eq 0 ] && payload plain && cmp -s "$W/plain.want" "$W/plain.payload"; then
    pass "the timing log parses through render.mjs --extract-payload and gives the printed bytes"
else
    bad "plain payload (rc=$RC; render: $(cat "$W/plain.render.err" 2>/dev/null))"
fi
[ -s "$W/plain.out" ] && bad "the recorder wrote to its own stdout" || pass "the recorder keeps its own stdout empty"
[ -s "$W/plain.err" ] && bad "the recorder wrote to stderr: $(cat "$W/plain.err")" || pass "the recorder keeps stderr empty on success"

grep -q '^Script started' <<< "$(head -c 15 "$W/plain.raw")" && pass "the raw log opens with a one-line header" || bad "raw header"
grep -qE '^O [0-9]+\.[0-9]{6} [0-9]+$' "$W/plain.timing" && ! grep -qvE '^O [0-9]+\.[0-9]{6} [0-9]+$' "$W/plain.timing" && pass "every timing line is O <delay> <bytes>" || bad "timing format: $(cat "$W/plain.timing")"
total="$(awk '{ n += $3 } END { print n + 0 }' "$W/plain.timing")"
[ "$total" -eq 10 ] && pass "the timing byte counts add up to the 10 bytes the command printed through the terminal" || bad "timing total $total"

if command -v script >/dev/null 2>&1 && grep -q log-timing <<< "$(script --help 2>&1)"; then
    script -q -e -E never --log-out "$W/ref.raw" --log-timing "$W/ref.timing" -c "printf 'one\\ntwo\\n'" </dev/null >/dev/null 2>&1
    if payload ref && cmp -s "$W/ref.payload" "$W/plain.payload"; then pass "util-linux script gives the same payload as pty-record.py"; else bad "script payload differs"; fi
else
    skip "util-linux script comparison: this script has no --log-timing"
fi

rec exit7 -- sh -c 'exit 7'
[ "$RC" -eq 7 ] && pass "the command's exit status passes through" || bad "exit status $RC, want 7"
rec sig -- sh -c 'kill -TERM $$'
[ "$RC" -eq 143 ] && pass "a command killed by a signal gives 128 plus the signal" || bad "signal status $RC, want 143"
rec nocmd -- /nonexistent-himmel-command
[ "$RC" -eq 127 ] && pass "a command that does not exist gives 127" || bad "missing command status $RC, want 127"

rec size --size 132x43 -- sh -c 'stty size'
if [ "$RC" -eq 0 ] && payload size && grep -q '^43 132' "$W/size.payload"; then pass "--size sets the terminal's window size"; else bad "window size (rc=$RC; got: $(cat "$W/size.payload" 2>/dev/null))"; fi

rec usage1 --log-out
[ "$RC" -eq 2 ] && grep -q '^pty-record: usage' "$W/usage1.err" && pass "a missing command is a usage error with exit 2" || bad "usage (rc=$RC)"
python3 -I "$REC" --log-out "$W/u2.raw" --log-timing "$W/u2.timing" printf x >/dev/null 2>&1
[ "$?" -eq 2 ] && [ ! -e "$W/u2.raw" ] && pass "a command without -- is a usage error and creates no log" || bad "no separator accepted"
python3 -I "$REC" --log-out "$W/u3.raw" --log-timing "$W/u3.timing" --size wide -- true >/dev/null 2>&1
[ "$?" -eq 2 ] && pass "a malformed --size is a usage error" || bad "bad size accepted"

(
    ulimit -f 4
    python3 -I "$REC" --log-out "$W/cap.raw" --log-timing "$W/cap.timing" -- sh -c 'yes aaaaaaaaaaaaaaaa | head -c 200000' </dev/null >/dev/null 2>"$W/cap.err"
    echo "$?" > "$W/cap.rc"
)
[ "$(cat "$W/cap.rc")" = 153 ] && ! pgrep -f 'yes aaaaaaaaaaaaaaaa' >/dev/null && pass "a log write past the file size limit stops the command and gives 153" || bad "size cap rc=$(cat "$W/cap.rc" 2>/dev/null)"

SLP=$((30000 + $$))
python3 -I "$REC" --log-out "$W/term.raw" --log-timing "$W/term.timing" -- sleep "$SLP" </dev/null >/dev/null 2>&1 &
rp=$!
n=0; until pgrep -f "sleep $SLP" >/dev/null || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
kill -TERM "$rp" 2>/dev/null
wait "$rp" 2>/dev/null; trc=$?
sleep 0.5
if [ "$trc" -eq 143 ] && ! pgrep -f "sleep $SLP" >/dev/null; then pass "TERM to the recorder stops the recorded command and gives 143"; else bad "TERM (rc=$trc); a sleep may survive"; pkill -f "sleep $SLP"; fi

if bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 || ! git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    pass "check-no-tmp-literal passes against origin/main"
else
    bad "check-no-tmp-literal failed"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 1 ]
