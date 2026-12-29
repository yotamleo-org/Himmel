#!/usr/bin/env bash
# test-launch-record.sh - launch-record.sh writes the line worker_ledger.py reads back.
# Every cache dir and HOME is a temp dir; the real launch-logs is never touched.
# shellcheck disable=SC2016,SC2034  # check takes its condition as a single-quoted string it evals; rc and out are read there
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LR="${LAUNCH_RECORD:-$HERE/launch-record.sh}"
WL="$HERE/../eval/worker-digest"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/launch-record.XXXXXX")" || exit 1; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok() { echo "  ok   $1"; pass=$((pass+1)); }
no() { echo "  FAIL $1"; fail=$((fail+1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }

SID=9163c0de-0000-4000-8000-000000000001
SID2=9163c0de-0000-4000-8000-000000000002
C="$TMP/cache"; mkdir -p "$TMP/home"
reader() { HIMMELCTL_CACHE_DIR="$1" python3 -c 'import sys, json; sys.path.insert(0, sys.argv[1]); import worker_ledger as w; who = json.loads(sys.argv[2]); print(w.launch_profile(who), w.record_lane(who))' "$WL" "$2" 2>&1; }

echo "1. a headless run: found by its session id"
HOME="$TMP/home" HIMMELCTL_CACHE_DIR="$C" bash "$LR" rm-judge-9163c0de bare native release-manager "$SID" opus; rc=$?
check "exits 0" '[ "$rc" = 0 ]'
check "the line is the headed-arm-worker format with profile lane model role session session_id launched" 'grep -Eq "^headed-arm-worker: profile=bare lane=native model=opus role=release-manager session=rm-judge-9163c0de session_id=$SID launched=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\$" "$C/launch-logs/rm-judge-9163c0de.log"'
check "with no route id passed the line is exactly the shape it had before the route fields, with no route_id" '[ "$(sed -E "s/launched=[0-9TZ:-]+/launched=T/" "$C/launch-logs/rm-judge-9163c0de.log")" = "headed-arm-worker: profile=bare lane=native model=opus role=release-manager session=rm-judge-9163c0de session_id=$SID launched=T" ]'
check "the digest reader gets the profile and the lane back by the session id" '[ "$(reader "$C" "{\"session\": \"$SID\"}")" = "bare native" ]'

echo "2. a named run with no session id: found by launch name"
HIMMELCTL_CACHE_DIR="$C" bash "$LR" tg-named telegram native telegram
check "the line carries no session_id" '! grep -q session_id= "$C/launch-logs/tg-named.log"'
check "the reader gets the profile and the lane back by the launch name" '[ "$(reader "$C" "{\"launch_name\": \"tg-named\"}")" = "telegram native" ]'

echo "2b. the route: route_id and asked_effort after the model"
HIMMELCTL_CACHE_DIR="$C" bash "$LR" routed bare native worker "$SID" sonnet 0a1b2c3d4e5f high; rc=$?
check "exits 0" '[ "$rc" = 0 ]'
check "the line carries route_id and asked_effort after launched, session_id kept" 'grep -Eq "^headed-arm-worker: profile=bare lane=native model=sonnet role=worker session=routed session_id=$SID launched=[0-9TZ:-]+ route_id=0a1b2c3d4e5f asked_effort=high\$" "$C/launch-logs/routed.log"'
check "the digest reader still gets the profile and the lane back" '[ "$(reader "$C" "{\"session\": \"$SID\"}")" = "bare native" ]'
HIMMELCTL_CACHE_DIR="$C" bash "$LR" routed-id-only bare native worker "" sonnet 0a1b2c3d4e5f
check "a route id with no asked effort writes no asked_effort" 'grep -Eq " route_id=0a1b2c3d4e5f\$" "$C/launch-logs/routed-id-only.log"'
HIMMELCTL_CACHE_DIR="$C" bash "$LR" routed-none bare native worker "" sonnet none high
check "an explicit none route id keeps its asked effort" 'grep -Eq " route_id=none asked_effort=high\$" "$C/launch-logs/routed-none.log"'
HIMMELCTL_CACHE_DIR="$C" bash "$LR" routed-effort-only bare native worker "" sonnet "" high
check "an asked effort with no route id writes asked_effort and no route_id" 'grep -Eq " launched=[0-9TZ:-]+ asked_effort=high\$" "$C/launch-logs/routed-effort-only.log" && ! grep -q route_id= "$C/launch-logs/routed-effort-only.log"'

echo "3. refusals write nothing"
for args in "bad/name bare native x" "ok-name bare api x" "ok-name Bad native x" "ok-name bare native X" "ok-name bare native x not-a-uuid" "ok-name bare native" "ok-name bare native x $SID opus not-a-route" "ok-name bare native x $SID opus none HIGH" "ok-name bare native x $SID opus none high extra"; do
    # shellcheck disable=SC2086
    HIMMELCTL_CACHE_DIR="$C" bash "$LR" $args >/dev/null 2>&1; rc=$?
    check "refused (rc 2): $args" '[ "$rc" = 2 ]'
done
check "no log was made for a refused call" '[ ! -e "$C/launch-logs/ok-name.log" ] && [ ! -e "$C/launch-logs/bad" ]'

echo "4. best-effort: an unwritable cache warns and exits 0"
touch "$TMP/file-not-dir"
out="$(HIMMELCTL_CACHE_DIR="$TMP/file-not-dir" bash "$LR" w-name bare native x "$SID2" 2>&1)"; rc=$?
check "exit 0" '[ "$rc" = 0 ]'
check "the warning names the lost record" 'printf "%s" "$out" | grep -q "launch record for w-name NOT written"'

echo "5. no HIMMELCTL_CACHE_DIR: the record goes under HOME"
env -u HIMMELCTL_CACHE_DIR HOME="$TMP/home" bash "$LR" home-name bare native x
check "written under HOME/.claude/himmel/launch-logs" '[ -s "$TMP/home/.claude/himmel/launch-logs/home-name.log" ]'

echo "6. T3 judge launch binding with provider, head, branch, pr"
T3SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HIMMELCTL_CACHE_DIR="$C" bash "$LR" t3-judge-1 bare antigravity-t3 judge "t3:mcp:launch:abc123" gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --head "$T3SHA" --branch feat/demo --pr 42; rc=$?
check "T3 judge binding exits 0" '[ "$rc" = 0 ]'
check "T3 judge line carries lane, session_id, route_id, asked_effort, provider, head, branch, pr" \
    'grep -Eq "^headed-arm-worker: profile=bare lane=antigravity-t3 model=gemini-4-carbon role=judge session=t3-judge-1 session_id=t3:mcp:launch:abc123 launched=[0-9TZ:-]+ route_id=0a1b2c3d4e5f asked_effort=high provider=antigravity head=$T3SHA branch=feat/demo pr=42\$" "$C/launch-logs/t3-judge-1.log"'
for badargs in \
    "t3-bad bare antigravity-t3 judge t3:bad..id gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --head $T3SHA --branch feat/demo" \
    "t3-bad bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --head notasha --branch feat/demo" \
    "t3-bad bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --head $T3SHA --branch feat/demo --pr 01" \
    "t3-bad bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --unknown x" \
    "t3-missing-prov bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --head $T3SHA --branch feat/demo" \
    "t3-missing-head bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --branch feat/demo" \
    "t3-missing-branch bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f high --provider antigravity --head $T3SHA" \
    "t3-missing-route bare antigravity-t3 judge t3:ok gemini-4-carbon none high --provider antigravity --head $T3SHA --branch feat/demo" \
    "t3-default-model bare antigravity-t3 judge t3:ok default 0a1b2c3d4e5f high --provider antigravity --head $T3SHA --branch feat/demo" \
    "t3-missing-effort bare antigravity-t3 judge t3:ok gemini-4-carbon 0a1b2c3d4e5f --provider antigravity --head $T3SHA --branch feat/demo"; do
    # shellcheck disable=SC2086
    HIMMELCTL_CACHE_DIR="$C" bash "$LR" $badargs >/dev/null 2>&1; rc=$?
    check "T3 bad/incomplete judge arg refused (rc 2): $badargs" '[ "$rc" = 2 ]'
done
HIMMELCTL_CACHE_DIR="$C" bash "$LR" t3-worker-1 bare codex-t3 worker "t3:mcp:launch:w1" gpt-6.2-sol "" high --branch feat/demo; rc=$?
check "T3 worker launch stays compatible without judge-only mandatory fields" '[ "$rc" = 0 ]'

echo "7. a T3 delegated-task thread id: percent-encoded octets and up to 256 chars"
PAD="$(printf 'a%.0s' $(seq 1 110))"
LONGID="thread:delegated-task:command%3Amcp%3Ajudge%3A$PAD"
check "the fixture id is over 128 chars" '[ "${#LONGID}" -gt 128 ]'
HIMMELCTL_CACHE_DIR="$C" bash "$LR" t3-long-1 bare codex-t3 judge "t3:$LONGID" gpt-6.2-sol 0a1b2c3d4e6f high --provider codex --head "$T3SHA" --branch feat/demo; rc=$?
check "a long delegated-task id with %3A is accepted" '[ "$rc" = 0 ]'
check "the long id is recorded verbatim as session_id" 'grep -Fq " session_id=t3:$LONGID " "$C/launch-logs/t3-long-1.log"'
MAXID="$(printf 'a%.0s' $(seq 1 256))"
HIMMELCTL_CACHE_DIR="$C" bash "$LR" t3-max-1 bare codex-t3 worker "t3:$MAXID"; rc=$?
check "a 256-char thread id is accepted" '[ "$rc" = 0 ]'
for badid in "${MAXID}a" 'a%ZZb' 'a%2eb' 'a%2Eb' 'a%2fb' 'a%2Fb' 'a%5cb' 'a%5Cb' 'a%00b' 'a%' 'a%2' 'a%%41' 'a/b' 'a\b' 'a b' 'a;b' 'a$b' 'a%2e%2e' 'a..b' '%41b'; do
    HIMMELCTL_CACHE_DIR="$C" bash "$LR" t3-badenc-1 bare codex-t3 worker "t3:$badid" >/dev/null 2>&1; rc=$?
    check "a bad thread id is refused (rc 2): ${badid:0:24}" '[ "$rc" = 2 ]'
done
check "no record is written for a refused id" '[ ! -e "$C/launch-logs/t3-badenc-1.log" ]'

echo "8. a second T3 judge record for one route number is refused before anything is written"
R8=1a2b3c4d5e6f
jrec() { HIMMELCTL_CACHE_DIR="$C" bash "$LR" "$1" bare claude-t3 judge "$2" claude-opus-5-5 "$3" high --provider claudeAgent_console-judge --head "$T3SHA" --branch feat/demo "${@:4}" 2>&1; }
out="$(jrec j-first t3:judge-first "$R8")"; rc=$?
check "the first record is accepted" '[ "$rc" = 0 ] && [ -s "$C/launch-logs/j-first.log" ]'
out="$(jrec j-second t3:judge-second "$R8")"; rc=$?
check "a second judge under the number is refused (rc 2)" '[ "$rc" = 2 ]'
check "nothing is written for it" '[ ! -e "$C/launch-logs/j-second.log" ]'
check "the refusal names the first record" 'grep -Fq "j-first.log" <<< "$out" && grep -Fq "t3:judge-first" <<< "$out"'
check "the refusal names both ways on" 'grep -Fq -- "--bind --pr" <<< "$out" && grep -Fq -- "--phase re-judge" <<< "$out"'
out="$(jrec j-first t3:judge-first "$R8" --pr 42)"; rc=$?
check "the same judge again with a PR number is refused too, the log keeps one line" '[ "$rc" = 2 ] && [ "$(wc -l < "$C/launch-logs/j-first.log")" -eq 1 ]'
out="$(jrec j-again t3:judge-again 1a2b3c4d5e70)"; rc=$?
check "control: a re-judge with its own number is accepted" '[ "$rc" = 0 ] && [ -s "$C/launch-logs/j-again.log" ]'
HIMMELCTL_CACHE_DIR="$C" bash "$LR" w-samenum bare native worker "$SID" sonnet "$R8" high; rc=$?
check "control: a record that is no T3 judge may carry the number" '[ "$rc" = 0 ] && [ -s "$C/launch-logs/w-samenum.log" ]'
if [ "$(id -u)" = 0 ]; then
    echo "  SKIP the unreadable-log row (root reads anything)"
else
    chmod 000 "$C/launch-logs/j-first.log"
    out="$(jrec j-blind t3:judge-blind 1a2b3c4d5e71)"; rc=$?
    chmod 600 "$C/launch-logs/j-first.log"
    check "a record that cannot be read refuses the next T3 judge" '[ "$rc" = 2 ] && [ ! -e "$C/launch-logs/j-blind.log" ] && grep -Fq "cannot be read" <<< "$out"'
fi

echo "test-launch-record: $pass passed, $fail failed"
[ "$fail" = 0 ]
