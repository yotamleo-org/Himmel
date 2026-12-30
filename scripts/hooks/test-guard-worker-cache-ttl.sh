#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-worker-cache-ttl.sh: the Stop hook that
# refuses, once per stop, the stop of a chief-spawned worker that holds its
# queue lock while no background task or Monitor is running to wake it before
# the 1 h prompt-cache TTL.
#
# RED control first: the hook did not exist at the base this ticket cut from,
# so on main nothing refused such a stop.
#
# Isolated fixture: its own HANDOVER_DIR/XDG_RUNTIME_DIR under mktemp -d, a real
# queue-lock.sh acquire on a fabricated worker doc scoped via
# QUEUE_LOCK_SESSION_SCOPE, and transcript fixtures written as JSONL files.
# Cleanup is non-recursive rm -f plus rmdir (block-destructive-commands.sh
# refuses rm -rf). bash 3.2-safe.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
HOOK="${CACHE_TTL_HOOK:-$HOOKS/guard-worker-cache-ttl.sh}"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: no jq on PATH"; exit 0; }
if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    echo "SKIP: no sha256 tool on PATH"
    exit 0
fi

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/canon-path.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/guard-worker-cache-ttl-test.XXXXXX")" || { echo "setup: mktemp -d failed" >&2; exit 1; }
TMP="$(canon_path "$TMP")" || { echo "setup: canon_path failed" >&2; exit 1; }
HANDOVER_DIR="$TMP/handover"
XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$HANDOVER_DIR" "$XDG_RUNTIME_DIR"
export HANDOVER_DIR XDG_RUNTIME_DIR

SESSION_ID="test-session-acme-6527"
WORKER_SESSION_DOC="$HANDOVER_DIR/ACME-1-N1-fixture-worker.md"
printf 'fixture worker doc\n' > "$WORKER_SESSION_DOC"

RELEASE_TOKEN=""
release_lock() {
    [ -n "$RELEASE_TOKEN" ] || return 0
    QUEUE_LOCK_SESSION_SCOPE="$SESSION_ID" bash "$REPO/scripts/handover/queue-lock.sh" release "$WORKER_SESSION_DOC" "$RELEASE_TOKEN" >/dev/null 2>&1
    RELEASE_TOKEN=""
}
cleanup() {
    release_lock
    for f in "$HANDOVER_DIR"/.locks/queue/*.lock/*; do rm -f "$f" 2>/dev/null; done
    for d in "$HANDOVER_DIR"/.locks/queue/*.lock; do rmdir "$d" 2>/dev/null; done
    rm -f "$HANDOVER_DIR/.locks/queue/takeovers.log" 2>/dev/null
    rmdir "$HANDOVER_DIR/.locks/queue" "$HANDOVER_DIR/.locks" 2>/dev/null
    rm -f "$WORKER_SESSION_DOC" 2>/dev/null
    rmdir "$HANDOVER_DIR" 2>/dev/null
    for f in "$XDG_RUNTIME_DIR/himmel-queue-lock"/*; do rm -f "$f" 2>/dev/null; done
    rmdir "$XDG_RUNTIME_DIR/himmel-queue-lock" "$XDG_RUNTIME_DIR" 2>/dev/null
    rmdir "$TMP/dir.jsonl" "$TMP/adopter" "$TMP/fake-anchor/scripts" "$TMP/fake-anchor" 2>/dev/null
    for f in "$TMP"/*.jsonl; do rm -f "$f" 2>/dev/null; done
    rm -f "${PAYLOAD_FILE:-}" "$TMP/block-out.json" 2>/dev/null
    rmdir "$TMP" 2>/dev/null
}
trap cleanup EXIT

lock_out="$(QUEUE_LOCK_SESSION_SCOPE="$SESSION_ID" bash "$REPO/scripts/handover/queue-lock.sh" acquire "$WORKER_SESSION_DOC")" \
    || { echo "setup: could not acquire the fixture worker lock" >&2; exit 1; }
# shellcheck disable=SC2016  # backtick span pattern, not a shell expansion
RELEASE_TOKEN="$(printf '%s\n' "$lock_out" | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
[ -n "$RELEASE_TOKEN" ] || { echo "setup: acquire printed no release token" >&2; exit 1; }

ROW_TEXT='{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"READY sent, holding for GO."}]}}'
row_bg()      { printf '{"type":"user","toolUseResult":{"stdout":"","backgroundTaskId":"%s"}}' "$1"; }
row_monitor() { printf '{"type":"user","toolUseResult":{"taskId":"%s","timeoutMs":1800000,"persistent":false}}' "$1"; }
row_stopped() { printf '{"type":"user","toolUseResult":{"message":"Successfully stopped task: %s","task_id":"%s","task_type":"local_bash"}}' "$1" "$1"; }
row_done()    { printf '{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\\n<task-id>%s</task-id>\\n<status>completed</status>\\n<summary>done</summary>\\n</task-notification>"}' "$1"; }
row_event()   { printf '{"type":"user","message":{"content":"<task-notification>\\n<task-id>%s</task-id>\\n<event>line</event>\\n</task-notification>"}}' "$1"; }

T_IDLE="$TMP/idle.jsonl";        printf '%s\n' "$ROW_TEXT" > "$T_IDLE"
T_BG="$TMP/bg.jsonl";            { row_bg b1; echo; printf '%s\n' "$ROW_TEXT"; } > "$T_BG"
T_MON="$TMP/mon.jsonl";          { row_monitor b2; echo; row_event b2; echo; printf '%s\n' "$ROW_TEXT"; } > "$T_MON"
T_DONE="$TMP/done.jsonl";        { row_bg b3; echo; row_done b3; echo; printf '%s\n' "$ROW_TEXT"; } > "$T_DONE"
T_STOP="$TMP/stopped.jsonl";     { row_monitor b4; echo; row_stopped b4; echo; printf '%s\n' "$ROW_TEXT"; } > "$T_STOP"
T_JUNK="$TMP/junk.jsonl";        { printf 'not json {\n'; row_bg b5; echo; } > "$T_JUNK"
T_MIXED="$TMP/mixed.jsonl";      { row_bg b6; echo; row_done b6; echo; row_bg b7; echo; } > "$T_MIXED"

payload() {
    if [ -n "${4:-}" ]; then
        printf '{"session_id":"%s","stop_hook_active":%s,"hook_event_name":"Stop","transcript_path":"%s","cwd":"%s"}' \
            "${3:-$SESSION_ID}" "${2:-false}" "$1" "$4"
    else
        printf '{"session_id":"%s","stop_hook_active":%s,"hook_event_name":"Stop","transcript_path":"%s"}' \
            "${3:-$SESSION_ID}" "${2:-false}" "$1"
    fi
}
OUT=""; RC=0
PAYLOAD_FILE="$TMP/payload.in"
run_guard() {
    local p="$1"; shift
    printf '%s' "$p" > "$PAYLOAD_FILE" || { echo "setup: could not write the payload fixture" >&2; exit 1; }
    OUT="$(env HIMMEL_CONSOLE_LEG=1 "$@" bash "$HOOK" < "$PAYLOAD_FILE")"; RC=$?
}
expect_block() {
    case "$OUT" in
        *'"decision":"block"'*) if [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1 — blocked but exit $RC"; fi ;;
        *) bad "$1 — expected block, got: ${OUT:-<no output>} (exit $RC)" ;;
    esac
}
expect_allow() {
    if [ -z "$OUT" ] && [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1 — expected a silent exit-0 allow, got: ${OUT:-<no output>} (exit $RC)"; fi
}

BASE_SHA="4eff389fb4a74863c297bb826c9b3a5104df07b7"
if ! git -C "$REPO" cat-file -e "$BASE_SHA^{commit}" 2>/dev/null; then
    ok "RED control: SKIP — base $BASE_SHA is not in this clone (shallow checkout)"
elif git -C "$REPO" cat-file -e "$BASE_SHA:scripts/hooks/guard-worker-cache-ttl.sh" 2>/dev/null; then
    bad "RED control: guard-worker-cache-ttl.sh already existed at $BASE_SHA"
else
    ok "RED control: no worker cache guard at base $BASE_SHA — an idle lock-holding worker's stop was never refused"
fi

run_guard "$(payload "$T_IDLE")"; out="$OUT"
expect_block "lock held, no background task -> block"
case "$out" in
    *'check-ci.sh <pr> --max-wait 3000'*) ok "reason names a bounded check-ci wait at the 3000s default" ;;
    *) bad "reason lacks the bounded check-ci wait — got: $out" ;;
esac
case "$out" in
    *'worker-sections/cache-keepalive.md'*) ok "reason names the wrap rule" ;;
    *) bad "reason lacks worker-sections/cache-keepalive.md — got: $out" ;;
esac
case "$out" in
    *'ACME-1-N1-fixture-worker.md'*) ok "reason names the held doc" ;;
    *) bad "reason lacks the held doc — got: $out" ;;
esac
printf '%s' "$out" > "$TMP/block-out.json" || { echo "setup: could not write the block-output fixture" >&2; exit 1; }
if jq -e '.decision == "block" and (.reason | length > 0)' < "$TMP/block-out.json" >/dev/null 2>&1; then
    ok "block output is valid JSON"
else
    bad "block output is not valid JSON: $out"
fi

run_guard "$(payload "$T_DONE")"
expect_block "background task completed (task-notification status) -> block"
run_guard "$(payload "$T_STOP")"
expect_block "Monitor stopped by TaskStop -> block"

run_guard "$(payload "$T_IDLE")" HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS=1800; out="$OUT"
case "$out" in *'--max-wait 1800'*) ok "bound is config: HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS=1800 is named" ;; *) bad "bound 1800 not named — got: $out" ;; esac
run_guard "$(payload "$T_IDLE")" HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS=7200; out="$OUT"
case "$out" in *'--max-wait 3000'*) ok "bound past the TTL margin (7200) falls back to 3000" ;; *) bad "bound 7200 did not fall back — got: $out" ;; esac
run_guard "$(payload "$T_IDLE")" HIMMEL_WORKER_SESSION_CACHE_KEEPALIVE_SECS=junk; out="$OUT"
case "$out" in *'--max-wait 3000'*) ok "junk bound falls back to 3000" ;; *) bad "junk bound did not fall back — got: $out" ;; esac

ADOPTER="$TMP/adopter"; mkdir -p "$ADOPTER"
ANCHOR_COMMON="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
ANCHOR="$(dirname "$ANCHOR_COMMON")"
run_guard "$(payload "$T_IDLE" false "$SESSION_ID" "$ADOPTER")" HIMMEL_REPO=; out="$OUT"
case "$out" in
    *"bash $ANCHOR/scripts/check-ci.sh <pr> --max-wait 3000"*) ok "adopter cwd: reason names the anchor's absolute check-ci.sh" ;;
    *) bad "adopter cwd: reason lacks the absolute check-ci.sh ($ANCHOR) — got: $out" ;;
esac
case "$out" in
    *'bash scripts/check-ci.sh'*) bad "adopter cwd: reason still carries the relative check-ci.sh — got: $out" ;;
    *) ok "adopter cwd: reason carries no relative check-ci.sh" ;;
esac
if [ -f "$ANCHOR/scripts/check-ci.sh" ]; then ok "adopter cwd: the named check-ci.sh exists"; else bad "adopter cwd: $ANCHOR/scripts/check-ci.sh does not exist"; fi
run_guard "$(payload "$T_IDLE" false "$SESSION_ID" "$REPO")" HIMMEL_REPO=; out="$OUT"
case "$out" in
    *'bash scripts/check-ci.sh <pr> --max-wait 3000'*) ok "himmel cwd: the relative check-ci.sh form is unchanged" ;;
    *) bad "himmel cwd: relative check-ci.sh form changed — got: $out" ;;
esac
run_guard "$(payload "$T_IDLE" false "$SESSION_ID" "$REPO/scripts")" HIMMEL_REPO=; out="$OUT"
case "$out" in
    *"bash $ANCHOR/scripts/check-ci.sh <pr> --max-wait 3000"*) ok "himmel subdirectory cwd: reason names the absolute check-ci.sh" ;;
    *) bad "himmel subdirectory cwd: reason lacks the absolute check-ci.sh ($ANCHOR) — got: $out" ;;
esac
FAKE_ANCHOR="$TMP/fake-anchor"; mkdir -p "$FAKE_ANCHOR/scripts"
run_guard "$(payload "$T_IDLE" false "$SESSION_ID" "$ADOPTER")" HIMMEL_REPO="$FAKE_ANCHOR"; out="$OUT"
case "$out" in
    *"bash $FAKE_ANCHOR/scripts/check-ci.sh <pr>"*) ok "adopter cwd: HIMMEL_REPO is the anchor when set" ;;
    *) bad "adopter cwd: HIMMEL_REPO anchor not used — got: $out" ;;
esac

run_guard "$(payload "$T_BG")"
expect_allow "background Bash still running -> allow"
run_guard "$(payload "$T_MON")"
expect_allow "Monitor running (an event is not terminal) -> allow"
run_guard "$(payload "$T_MIXED")"
expect_allow "one of two background tasks still running -> allow"
run_guard "$(payload "$T_JUNK")"
expect_allow "malformed transcript line is skipped, running task still seen -> allow"
run_guard "$(payload "$T_IDLE" true)"
expect_allow "stop_hook_active=true -> allow (one refusal per stop)"
run_guard "$(payload "$T_IDLE" false other-session)"
expect_allow "another session's stop (lock not ours) -> allow"
printf '%s' "$(payload "$T_IDLE")" > "$PAYLOAD_FILE" || { echo "setup: could not write the payload fixture" >&2; exit 1; }
OUT="$(env -u HIMMEL_CONSOLE_LEG bash "$HOOK" < "$PAYLOAD_FILE")"; RC=$?
expect_allow "not a chief worker (HIMMEL_CONSOLE_LEG unset) -> allow"
run_guard "$(payload "$T_IDLE")" HIMMEL_RELEASE_MANAGER=1
expect_allow "release manager (HIMMEL_RELEASE_MANAGER=1) holding STANDBY, no background task -> allow"
run_guard "$(payload "$T_IDLE")" HIMMEL_RELEASE_MANAGER=0
expect_block "HIMMEL_RELEASE_MANAGER=0 is not a release manager -> block"
run_guard "$(payload "$TMP/absent.jsonl")"
expect_allow "missing transcript -> allow (fail open)"
mkdir -p "$TMP/dir.jsonl"
run_guard "$(payload "$TMP/dir.jsonl")"
expect_allow "transcript scan fails (path is a directory) -> allow, not a 0-task block"
run_guard 'not json'
expect_allow "junk payload -> allow (fail open)"
run_guard ''
expect_allow "empty payload -> allow (fail open)"

row_result() {
    jq -nc --arg id "$1" --arg c "$2" --argjson e "${3:-false}" --argjson r "${4:-null}" \
        '{type:"user",message:{content:[{type:"tool_result",tool_use_id:$id,content:$c,is_error:$e}]},toolUseResult:$r}'
}
row_bash_call() { jq -nc --arg id "$1" --arg c "$2" '{type:"assistant",message:{content:[{type:"tool_use",id:$id,name:"Bash",input:{command:$c}}]}}'; }
row_send_call() { jq -nc --arg id "$1" --arg m "$2" --arg to "$3" '{type:"assistant",message:{content:[{type:"tool_use",id:$id,name:"SendMessage",input:{to:$to,message:$m}}]}}'; }
row_bash() { local id; id="b$(printf '%s' "$*" | cksum | cut -d' ' -f1)"; row_bash_call "$id" "$1"; row_result "$id" "${2:-append-results: appended to /handover/doc.md}" "${3:-false}"; }
row_send() { local id; id="s$(printf '%s' "$*" | cksum | cut -d' ' -f1)"; row_send_call "$id" "$1" "${2:-roadmap-chief}"; row_result "$id" "${3:-Message sent}" "${4:-false}" "${5:-null}"; }
APPEND="bash /repo/scripts/handover/chief-kit/append-results.sh /handover/ACME-1-N1-fixture-worker.md"
mk_transcript() {
    local f="$TMP/$1.jsonl"; shift
    { for r in "$@"; do printf '%s\n' "$r"; done; printf '%s\n' "$ROW_TEXT"; } > "$f"
    printf '%s' "$f"
}
R_EDIT="$(row_bash 'git status')"

for marker in READY FINDING BLOCKED; do
    t="$(mk_transcript "bullet-$marker" "$R_EDIT" "$(row_bash "$APPEND \"$marker 4702 head GREEN\"")")"
    run_guard "$(payload "$t")"
    expect_allow "$marker bullet via append-results.sh as the last act -> allow (waiting on the chief)"
    t="$(mk_transcript "send-$marker" "$R_EDIT" "$(row_send "$marker 4702 head GREEN")")"
    run_guard "$(payload "$t")"
    expect_allow "$marker SendMessage to the chief as the last act -> allow"
done
t="$(mk_transcript marker-then-two "$(row_bash "$APPEND \"READY 4702 head GREEN\"")" "$R_EDIT" "$R_EDIT")"
run_guard "$(payload "$t")"
expect_allow "READY bullet followed by two quick reads (inside the last-4 window) -> allow"

t="$(mk_transcript no-marker "$R_EDIT" "$R_EDIT" "$(row_send 'status note for the chief')")"
run_guard "$(payload "$t")"
expect_block "real idle: tool calls but no READY/FINDING/BLOCKED marker -> block"
t="$(mk_transcript live-bullet "$R_EDIT" "$(row_bash "$APPEND \"LIVE — resumed\"")")"
run_guard "$(payload "$t")"
expect_block "real idle: a LIVE bullet is not one of the three markers -> block"
t="$(mk_transcript stale-marker "$(row_bash "$APPEND \"READY 4702 head GREEN\"")" "$R_EDIT" "$R_EDIT" "$R_EDIT" "$R_EDIT")"
run_guard "$(payload "$t")"
expect_block "real idle: the marker is older than the last 4 tool calls -> block"
t="$(mk_transcript marker-word "$R_EDIT" "$(row_bash 'echo READY')" "$(row_send 'not READY yet, still testing')")"
run_guard "$(payload "$t")"
expect_block "real idle: READY inside other text, not a bullet or message opener -> block"
t="$(mk_transcript to-peer "$R_EDIT" "$(row_send 'FINDING shared with a peer' N4741-worker)")"
run_guard "$(payload "$t")"
expect_block "real idle: a FINDING sent to a peer worker, not the chief -> block"
t="$(mk_transcript to-console "$R_EDIT" "$(row_send 'BLOCKED on a permission prompt' nextleg-console)")"
run_guard "$(payload "$t")"
expect_allow "BLOCKED sent to a console-named session -> allow"
t="$(mk_transcript to-chief-lookalike "$R_EDIT" "$(row_send 'FINDING for a helper' roadmap-chief-worker)")"
run_guard "$(payload "$t")"
expect_block "real idle: a recipient only containing chief mid-name is not a chief -> block"
for marker in READY FINDING BLOCKED; do
    t="$(mk_transcript "bullet-failed-$marker" "$R_EDIT" "$(row_bash "$APPEND \"$marker 4702 head GREEN\"" 'append-results: doc has no Results heading - refusing' true)")"
    run_guard "$(payload "$t")"
    expect_block "$marker bullet that append-results.sh refused was not sent -> block"
    t="$(mk_transcript "send-failed-$marker" "$R_EDIT" "$(row_send "$marker 4702 head GREEN" roadmap-chief 'no such agent' true)")"
    run_guard "$(payload "$t")"
    expect_block "$marker SendMessage that failed was not sent -> block"
done
t="$(mk_transcript bullet-hidden-failure "$R_EDIT" "$(row_bash "$APPEND \"READY 4702 head GREEN\" 2>&1 | tail -1" 'append-results: write failed for /handover/doc.md')")"
run_guard "$(payload "$t")"
expect_block "a bullet whose failure a pipe hides carries no success line -> block"
t="$(mk_transcript send-success-false "$R_EDIT" "$(row_send 'READY 4702 head GREEN' roadmap-chief 'not delivered' false '{"success":false}')")"
run_guard "$(payload "$t")"
expect_block "a SendMessage result with success:false was not sent -> block"
t="$(mk_transcript bullet-no-result "$R_EDIT" "$(row_bash_call lost1 "$APPEND \"READY 4702 head GREEN\"")")"
run_guard "$(payload "$t")"
expect_block "a bullet with no result in the transcript -> block"
t="$(mk_transcript failed-then-sent "$(row_bash "$APPEND \"READY 4702 head GREEN\"" 'refusing' true)" "$(row_bash "$APPEND \"READY 4702 head GREEN\"")")"
run_guard "$(payload "$t")"
expect_allow "a refused bullet that is sent again and lands -> allow"
t="$(mk_transcript marker-with-bg "$(row_bash "$APPEND \"READY 4702 head GREEN\"")" "$(row_bg b8)")"
run_guard "$(payload "$t")"
expect_allow "marker plus a running background task -> allow (unchanged)"

RECEIPT='append-results: appended to /handover/doc.md'
two_receipts="$RECEIPT"$'\n'"$RECEIPT"
for named in \
    'echo "bash /repo/scripts/handover/chief-kit/append-results.sh /handover/doc.md READY"' \
    "grep -F 'append-results.sh /handover/doc.md READY' /handover/log"; do
    t="$(mk_transcript "named-${named%% *}" "$R_EDIT" "$(row_bash "$named" "$RECEIPT")")"
    run_guard "$(payload "$t")"
    expect_block "${named%% *} that only names append-results.sh with READY is not a report -> block"
done
t="$(mk_transcript to-mischief "$R_EDIT" "$(row_send 'FINDING for a helper' mischief)")"
run_guard "$(payload "$t")"
expect_block "real idle: a recipient only ending in the letters of chief is not a chief -> block"
t="$(mk_transcript marker-mid-bullet "$R_EDIT" "$(row_bash "$APPEND \"LIVE: READY after the run\"")")"
run_guard "$(payload "$t")"
expect_block "a marker in the middle of a bullet is not a report -> block"
both="$APPEND \"LIVE: resumed\"; $APPEND \"READY 4702 head GREEN\"; true"
t="$(mk_transcript note-landed-report-lost "$R_EDIT" "$(row_bash "$both" "$RECEIPT")")"
run_guard "$(payload "$t")"
expect_block "a note and a report in one command with one receipt -> block"
t="$(mk_transcript note-and-report-landed "$R_EDIT" "$(row_bash "$both" "$two_receipts")")"
run_guard "$(payload "$t")"
expect_allow "a note and a report in one command with two receipts -> allow"
t="$(mk_transcript after-cd "$R_EDIT" "$(row_bash "cd /repo && LANG=C $APPEND \"READY 4702 head GREEN\"")")"
run_guard "$(payload "$t")"
expect_allow "a report after cd and an assignment is still a report -> allow"

CHIEF_SESSION="test-session-acme-7505"
for chief_doc in "$HANDOVER_DIR/HIMMEL-nextleg-2026-10-25A-roadmap-chief.md" "$HANDOVER_DIR/HIMMEL-nextleg-2026-10-25B-roadmap-chief.md"; do
    printf 'fixture chief doc\n' > "$chief_doc"
    chief_out="$(QUEUE_LOCK_SESSION_SCOPE="$CHIEF_SESSION" bash "$REPO/scripts/handover/queue-lock.sh" acquire "$chief_doc")" \
        || { echo "setup: could not acquire the fixture chief lock" >&2; exit 1; }
    # shellcheck disable=SC2016  # backtick span pattern, not a shell expansion
    chief_token="$(printf '%s\n' "$chief_out" | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
    run_guard "$(payload "$T_IDLE" false "$CHIEF_SESSION")"
    expect_allow "chief session holding ${chief_doc##*/} -> allow (a chief's lock is not a worker's)"
    QUEUE_LOCK_SESSION_SCOPE="$CHIEF_SESSION" bash "$REPO/scripts/handover/queue-lock.sh" release "$chief_doc" "$chief_token" >/dev/null 2>&1
    rm -f "$chief_doc"
done

release_lock
run_guard "$(payload "$T_IDLE")"
expect_allow "wrapped worker (lock released) -> allow"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
