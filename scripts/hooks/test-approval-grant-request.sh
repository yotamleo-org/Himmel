#!/usr/bin/env bash
# Smoke test for scripts/hooks/approval-grant-request.sh.
#
# A stub sudo on PATH records its argv and stdin. The hook must hand root the refused
# command's exact bytes on stdin (never on argv), print nothing and exit 0 on every path,
# and make no sudo call when the helper is not installed or the tool is not Bash. The
# helper's side runs end to end in scripts/lib/test-afk-sudo.sh.
#
# Usage: bash scripts/hooks/test-approval-grant-request.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/approval-grant-request.sh"
FAILED=0
TMP="$(mktemp -d "${TMPDIR:-/tmp}/approval-grant-request.XXXXXX")" || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin" "$TMP/marks" "$TMP/bridge/consoles"
# The stub picks its branch by the verb word \$3 (-n, the helper, then the verb), so a description
# holding the words mode or status cannot reach the wrong branch.
cat > "$TMP/bin/sudo" <<STUB
#!/bin/sh
case "\$3" in
    status) printf '%s\n' "\$*" >> "$TMP/status.argv"; cat "$TMP/status"; exit \$(cat "$TMP/status.rc" 2>/dev/null || echo 0) ;;
    mode) printf 'mode\n' >> "$TMP/mode.calls"; cat "$TMP/mode"; exit 0 ;;
esac
printf '%s\n' "\$*" >> "$TMP/argv"
cat > "$TMP/stdin"
cat "$TMP/reply"
exit \$(cat "$TMP/rc" 2>/dev/null || echo 0)
STUB
cat > "$TMP/bin/curl" <<STUB
#!/bin/sh
cat > /dev/null
[ -f "$TMP/slow" ] && sleep 5
printf '%s\n' "\$*" >> "$TMP/curl"
STUB
chmod 0755 "$TMP/bin/sudo" "$TMP/bin/curl"
printf 'TELEGRAM_BOT_TOKEN=BRIDGETOKEN\n' > "$TMP/bridge.env"
printf '{"operator_id": 4242}\n' > "$TMP/afk-sudo.json"
: > "$TMP/bridge/consoles/boss-chief.md"

CMD='npx --yes cowsay@1.6.0 N4198-probe'
pending() { printf 'result=pending id=abcdefgh expires=%s operator=4242\n' "$(($(date +%s) + ${1:-600}))" > "$TMP/reply"; }
pending
printf 'result=approved\n' > "$TMP/status"
# grants <enabled> <grant_enabled> [suffix]: the helper's mode line; a suffix of ' about=true' is a helper that takes --about.
grants() { printf 'result=mode mode=all enabled=%s run_enabled=true classifier_requests=true grant_enabled=%s%s\n' "$1" "$2" "${3:-}" > "$TMP/mode"; }
grants true true

CHIEF_ENV=chief-A SESSION_N_NAME='' MARGIN=130
settle_detached() { sleep 0.6; }
# run <tool> <command> [marks] [reason]: DESC (a JSON value) adds tool_input.description; HOOK_RUN runs another copy of the hook.
run() {
    local tool=$1 command=$2 marks=${3:-$TMP/marks} reason=${4:-[Code from External] fetches a package}
    jq -n --arg t "$tool" --arg c "$command" --arg r "$reason" --argjson d "${DESC:-null}" \
        '{tool_name:$t,tool_input:({command:$c} + (if $d == null then {} else {description:$d} end)),session_id:"S1",cwd:"/w",reason:$r}' > "$TMP/payload.json"
    : > "$TMP/argv"; : > "$TMP/curl"; : > "$TMP/mode.calls"; rm -f "$TMP/stdin"
    printf 'claude\0-n\0%s\0' "$SESSION_N_NAME" > "$TMP/cmdline"
    OUT=$(env -u HIMMEL_CONSOLE_NAME -u CLAUDE_PID ${CHIEF_ENV:+HIMMEL_CONSOLE_NAME=$CHIEF_ENV} \
        ${SESSION_N_NAME:+CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE=$TMP/cmdline} \
        PATH="$TMP/bin:$PATH" AFK_GRANT_DIR="$marks" BRIDGE_ROOT="$TMP/bridge" AFK_SUDO_CONFIG="$TMP/afk-sudo.json" \
        TELEGRAM_ENV="$TMP/bridge.env" AFK_SUDO_POLL_S=0.2 AFK_SUDO_WATCH_MARGIN_S="$MARGIN" \
        bash "${HOOK_RUN:-$HOOK}" < "$TMP/payload.json" 2>&1)
    RC=$?
    settle_detached
    CALLS=$(cat "$TMP/argv")
    SENT=$(cat "$TMP/curl")
}
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1"; echo "  want: $2"; echo "  got:  $3"; FAILED=1; fi; }
has() { case "$3" in *"$2"*) echo "PASS $1" ;; *) echo "FAIL $1"; echo "  want substring: $2"; echo "  got: $3"; FAILED=1 ;; esac; }
lacks() { case "$3" in *"$2"*) echo "FAIL $1"; echo "  unwanted substring: $2"; echo "  got: $3"; FAILED=1 ;; *) echo "PASS $1" ;; esac; }
lines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }
quiet() { check "$1: the hook prints nothing" "" "$OUT"; check "$1: the hook exits 0" "0" "$RC"; }
wait_sent() { local i=0; while [ $i -lt 25 ]; do grep -qF "$1" "$TMP/curl" 2>/dev/null && return 0; sleep 0.2; i=$((i + 1)); done; return 1; }

run Bash "$CMD" "$TMP/absent"
check "helper not installed: no sudo call" "" "$CALLS"
check "helper not installed: no bridge send" "" "$SENT"
quiet "helper not installed"

run Read "$CMD"
check "a non-Bash denial: no sudo call" "" "$CALLS"

run Bash "$CMD"
check "a Bash denial files one grant request" "-n /usr/local/libexec/himmel/afk-sudo grant-request --session=S1 --cwd=/w --why=[Code from External] fetches a package" "$CALLS"
check "root gets the exact command bytes on stdin" "$(printf '%s' "$CMD" | sha256sum)" "$(sha256sum < "$TMP/stdin")"
quiet "a pending grant"
check "a pending grant: one bridge send" "1" "$(lines "$SENT")"
has "a pending grant: the card goes to the helper's operator chat" "chat_id=4242" "$SENT"
has "a pending grant: the card names the id, session and chief" "text=AFK grant abcdefgh: read the notice-bot message, then approve · session S1 · chief chief-A" "$SENT"
has "a pending grant: the card carries the Approve button" "afk:approve:abcdefgh" "$SENT"

NO_VERDICT="The server-side auto mode classifier gave no verdict for Bash: another call in this response was changed by a hook after auto mode reviewed it, or could not be confirmed unchanged, so this call's review no longer applies. This is not a judgment that the action is unsafe."
run Bash "$CMD" "$TMP/marks" "$NO_VERDICT"
check "a no-verdict denial: no sudo call" "" "$CALLS"
check "a no-verdict denial: no bridge send" "" "$SENT"
quiet "a no-verdict denial"

run Bash "$CMD" "$TMP/marks" "Classifier unavailable"
check "Classifier unavailable: no sudo call" "" "$CALLS"

run Bash "$CMD" "$TMP/marks" "denied with no category"
check "a reason with no bracketed category: no sudo call" "" "$CALLS"

run Bash "$CMD" "$TMP/marks" "[Credential Exploration] reads a token file"
check "a credential category: no sudo call" "" "$CALLS"
check "a credential category: no bridge send" "" "$SENT"

run Bash "$CMD" "$TMP/marks" "[Unauthorized Persistence] adds a cron job"
check "a real refusal files exactly one request, argv unchanged" "-n /usr/local/libexec/himmel/afk-sudo grant-request --session=S1 --cwd=/w --why=[Unauthorized Persistence] adds a cron job" "$CALLS"

printf 'result=busy\n' > "$TMP/reply"; printf '5' > "$TMP/rc"
run Bash "$CMD"
quiet "a refused request"
check "a refused request: one bridge send" "1" "$(lines "$SENT")"
has "a refused request: the refusal goes to the operator chat from the config" "chat_id=4242" "$SENT"
has "a refused request: the line names the session and the result" "text=AFK grant from session S1 (chief chief-A) refused: busy, nothing ran" "$SENT"
lacks "a refused request: no card" "afk:approve" "$SENT"

printf 'result=notice-failed id=abcdefgh\n' > "$TMP/reply"
run Bash "$CMD"
has "a failed notice: the refusal line names the result" "refused: notice-failed, nothing ran" "$SENT"
lacks "a failed notice: no card" "afk:approve" "$SENT"
quiet "a failed notice"

printf 'result=grant-disabled\n' > "$TMP/reply"
run Bash "$CMD"
check "grants off: no bridge send (afk-denied-to-request.sh owns that refusal)" "" "$SENT"
quiet "grants off"

printf 'result=disabled\n' > "$TMP/reply"
run Bash "$CMD"
check "a station locked down: no bridge send" "" "$SENT"
quiet "a station locked down"
rm -f "$TMP/rc"; pending

CHIEF_ENV='' SESSION_N_NAME=boss-chief
run Bash "$CMD"
check "no chief, the session is a chief: the grant is filed" "-n /usr/local/libexec/himmel/afk-sudo grant-request --session=S1 --cwd=/w --why=[Code from External] fetches a package" "$CALLS"
has "no chief, the session is a chief: the card names it as session and chief" "session boss-chief · chief boss-chief" "$SENT"
quiet "a chief's own ask"

CHIEF_ENV='' SESSION_N_NAME=worker-x
run Bash "$CMD"
check "no chief, not a chief: nothing filed" "" "$CALLS"
check "no chief, not a chief: one bridge send" "1" "$(lines "$SENT")"
has "no chief, not a chief: the refusal names the session and the denied tool" "text=AFK grant from session worker-x refused: no chief to route the ask; the denied Bash call [Code from External] was not filed" "$SENT"
has "no chief, not a chief: the refusal goes to the operator chat" "chat_id=4242" "$SENT"
quiet "an unroutable ask"

CHIEF_ENV='' SESSION_N_NAME=''
run Bash "$CMD"
check "no chief, no session name: nothing filed" "" "$CALLS"
has "no chief, no session name: the refusal names the session id" "session S1 refused: no chief to route the ask" "$SENT"
quiet "an unnamed session"

grants true false
run Bash "$CMD"
check "no chief, grants off: nothing filed" "" "$CALLS"
check "no chief, grants off: no bridge send (afk-denied-to-request.sh may still file it)" "" "$SENT"
quiet "no chief, grants off"

grants false true
run Bash "$CMD"
check "no chief, station locked down: no bridge send" "" "$SENT"
quiet "no chief, station locked down"

printf '' > "$TMP/mode"
run Bash "$CMD"
check "no chief, the helper does not answer mode: no bridge send" "" "$SENT"
grants true true

CHIEF_ENV=chief-A SESSION_N_NAME=''
printf 'result=expired\n' > "$TMP/status"
run Bash "$CMD"
quiet "a grant that will expire"
if wait_sent "grant abcdefgh from session S1 (chief chief-A) expired, nothing ran"; then echo "PASS the waiter posts the expiry line"; else echo "FAIL the waiter posts the expiry line"; echo "  got: $(cat "$TMP/curl")"; FAILED=1; fi
has "the expiry line goes to the operator chat" "chat_id=4242" "$(grep -F 'expired, nothing ran' "$TMP/curl")"

: > "$TMP/status"
run Bash "$CMD"
quiet "a status query that fails first"
printf 'result=expired\n' > "$TMP/status"
if wait_sent "grant abcdefgh from session S1 (chief chief-A) expired, nothing ran"; then echo "PASS a failed status query does not end the waiter"; else echo "FAIL a failed status query does not end the waiter"; FAILED=1; fi

printf 'result=pending\n' > "$TMP/status"; : > "$TMP/status.argv"
pending 0; MARGIN=1
run Bash "$CMD"
quiet "a grant still pending at the cap"
sleep 3
c1=$(lines "$(cat "$TMP/status.argv")")
sleep 1.5
c2=$(lines "$(cat "$TMP/status.argv")")
if [ "$c1" -ge 1 ]; then echo "PASS the waiter polls the request status"; else echo "FAIL the waiter polls the request status (no status call)"; FAILED=1; fi
check "the waiter stops at expiry plus its margin" "$c1" "$c2"
lacks "a waiter that hits its cap posts nothing" "expired, nothing ran" "$(cat "$TMP/curl")"

MARGIN=130; pending
printf 'result=error OSError\n' > "$TMP/status"; printf '5' > "$TMP/status.rc"
run Bash "$CMD"
quiet "a status query the helper cannot answer"
printf 'result=expired\n' > "$TMP/status"; rm -f "$TMP/status.rc"
if wait_sent "grant abcdefgh from session S1 (chief chief-A) expired, nothing ran"; then echo "PASS a status query the helper cannot answer does not end the waiter"; else echo "FAIL a status query the helper cannot answer does not end the waiter"; FAILED=1; fi

touch "$TMP/slow"; printf 'result=approved\n' > "$TMP/status"
t0=$(date +%s)
run Bash "$CMD"
t1=$(date +%s)
quiet "a slow bridge"
if [ $((t1 - t0)) -lt 3 ]; then echo "PASS a slow bridge send does not delay the hook"; else echo "FAIL a slow bridge send delays the hook ($((t1 - t0)) s)"; FAILED=1; fi

echo "== HIMMEL-9945: the refused call's description reaches root as --about, redacted, only for a helper that takes it =="
rm -f "$TMP/slow"; pending; printf 'result=approved\n' > "$TMP/status"
CHIEF_ENV=chief-A SESSION_N_NAME=''
BASE_ARGV="-n /usr/local/libexec/himmel/afk-sudo grant-request --session=S1 --cwd=/w --why=[Code from External] fetches a package"
ABOUT='Tell the operator the stale waiter was killed'
grants true true ' about=true'
DESC="\"$ABOUT\"" run Bash "$CMD"
check "RED HIMMEL-9945 H1: the description goes to root as --about" "$BASE_ARGV --about=$ABOUT" "$CALLS"
quiet "H1"

run Bash "$CMD"
check "H2: no description, no --about" "$BASE_ARGV" "$CALLS"
DESC='42' run Bash "$CMD"
check "H2: a non-string description, no --about" "$BASE_ARGV" "$CALLS"
DESC='""' run Bash "$CMD"
check "H2: an empty description, no --about" "$BASE_ARGV" "$CALLS"
DESC='"   "' run Bash "$CMD"
check "H2: a whitespace-only description, no --about" "$BASE_ARGV" "$CALLS"

grants true true
DESC="\"$ABOUT\"" run Bash "$CMD"
check "H3: a helper whose mode has no about= gets today's argv, byte for byte" "$BASE_ARGV" "$CALLS"

grants true true ' about=true'
TOK="ghp_$(printf 'b%.0s' $(seq 1 36))"
DESC="$(jq -n --arg s "deploy with $TOK now" '$s')" run Bash "$CMD"
has "RED HIMMEL-9945 H4: a token in the description reaches the argv redacted" "--about=deploy with [REDACTED] now" "$CALLS"
lacks "H4: the token itself never reaches the argv" "$TOK" "$CALLS"
LONG="$(printf 'a%.0s' $(seq 1 980)) ghp_$(printf 'Zq%.0s' $(seq 1 18))"
DESC="$(jq -n --arg s "$LONG" '$s')" run Bash "$CMD"
has "RED HIMMEL-9945 H4: a token across code point 1000 is redacted before the cut" "[REDACTED]" "$CALLS"
lacks "H4: no 8-character run of that token's body reaches the argv" "ZqZqZqZq" "$CALLS"

DESC='"one\ntwo\tthree"' run Bash "$CMD"
check "RED HIMMEL-9945 H5: a newline and a tab become spaces" "$BASE_ARGV --about=one two three" "$CALLS"

grants false true
DESC="\"$ABOUT\"" run Bash "$CMD"
check "H6: a chief-path mode answer of enabled=false still files, with no --about" "$BASE_ARGV" "$CALLS"
printf '' > "$TMP/mode"
DESC="\"$ABOUT\"" run Bash "$CMD"
check "H6: an empty chief-path mode answer still files, with no --about" "$BASE_ARGV" "$CALLS"

grants true true ' about=true'
DESC='"check the mode and status words"' run Bash "$CMD"
check "RED HIMMEL-9945 H7: a description holding mode and status reaches the grant-request branch" "$BASE_ARGV --about=check the mode and status words" "$CALLS"

mkdir -p "$TMP/scratch/hooks" "$TMP/scratch/lib"
cp "$HOOK" "$TMP/scratch/hooks/"
for f in detach.sh session-name.sh afk-sudo-request; do cp "$(dirname "$HOOK")/../lib/$f" "$TMP/scratch/lib/"; done
HOOK_RUN="$TMP/scratch/hooks/approval-grant-request.sh" DESC="\"$ABOUT\"" run Bash "$CMD"
check "H8: with no readable redact.sh the request is filed with no --about" "$BASE_ARGV" "$CALLS"
quiet "H8"

run Bash "$CMD"
check "RED HIMMEL-9945 H9: one mode call per denial on the chief path" "1" "$(lines "$(cat "$TMP/mode.calls")")"
CHIEF_ENV='' SESSION_N_NAME=worker-x
run Bash "$CMD"
check "RED HIMMEL-9945 H9: one mode call per denial on the no-chief path" "1" "$(lines "$(cat "$TMP/mode.calls")")"
CHIEF_ENV=chief-A SESSION_N_NAME=''

[ "$FAILED" -eq 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit "$FAILED"
