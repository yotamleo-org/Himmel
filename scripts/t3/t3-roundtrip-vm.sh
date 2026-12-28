#!/usr/bin/env bash
# Usage: t3-roundtrip-vm.sh --send-real <sender command> <msg-file>  (--send-real: really message this computer's T3)
# Starts a throwaway thread, runs the sender with RT_THREAD and RT_MSG exported,
# checks a run started and the newest user message is the file's bytes, then settles it; ok only once settled.
set -u

usage() { echo "usage: t3-roundtrip-vm.sh --send-real <sender command> <msg-file>  (end the file without a line break: T3 drops a final one)" >&2; exit 2; }
[ $# -eq 3 ] && [ "$1" = --send-real ] && [ -f "$3" ] || usage
SENDER="$2"
MSG="$3"
BIN="${T3_SEND_BIN:-$HOME/.t3/bin/t3}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
WAIT="${T3_RT_WAIT:-30}"
case "$WAIT" in '' | *[!0-9]*) echo "t3-roundtrip-vm: T3_RT_WAIT takes whole seconds" >&2; exit 2 ;; esac

fail() { echo "ROUNDTRIP fail $1"; exit 1; }
run_id() { jq -r '.thread.latestRunId // ""' <<<"$1"; }
sha_of() { sha256sum | cut -d' ' -f1; }
newest_user_text() { jq -j '[.messages[] | select(.role == "user")] | last | .text // error("no user message")' <<<"$1"; }

STARTED="$("$BIN" thread start "$PROJECT" "roundtrip probe: reply ok and stop" --provider claudeAgent --model claude-haiku-5-5)" || { rc=$?; printf '%s\n' "$STARTED" >&2; fail "thread start exited $rc"; }
ID="$(tail -n 1 <<<"$STARTED")"
[ -n "$ID" ] || fail "no thread id from thread start"
settle() { local why; why="$("$BIN" thread settle "$ID" 2>&1)" || { printf '%s\nthread %s was not settled\n' "$why" "$ID" >&2; return 1; }; }
trap settle EXIT
waited=0
while :; do
    BEFORE="$("$BIN" thread show --json --messages 5 "$ID")" || fail "thread show failed before the send"
    case "$(jq -r '.thread.status // ""' <<<"$BEFORE" 2>/dev/null)" in queued|preparing|starting|running|active) ;; *) break ;; esac
    [ "$waited" -ge "$WAIT" ] && fail "the first run did not end"
    sleep 1
    waited=$((waited + 1))
done
RUN_BEFORE="$(run_id "$BEFORE")"
[ -n "$RUN_BEFORE" ] || fail "no run id before the send"

# read-sink-ok: the caller-named message file is only hashed, never printed
want="$(sha_of < "$MSG")"
RT_THREAD="$ID" RT_MSG="$MSG" bash -c "$SENDER" >&2 || fail "sender exited $?"

waited=0
while :; do
    AFTER="$("$BIN" thread show --json --messages 5 "$ID")" || fail "thread show failed after the send"
    RUN_AFTER="$(run_id "$AFTER")" || fail "thread show gave no readable answer after the send"
    [ -n "$RUN_AFTER" ] && [ "$RUN_AFTER" != "$RUN_BEFORE" ] && break
    [ "$waited" -ge "$WAIT" ] && fail "no run started"
    sleep 1
    waited=$((waited + 1))
done

newest_user_text "$AFTER" >/dev/null 2>&1 || fail "no user message in the history"
got="$(newest_user_text "$AFTER" | sha_of)"
[ -n "$want" ] && [ -n "$got" ] || fail "no hash of the message"
[ "$got" = "$want" ] || fail "newest user message differs (sha=$got want=$want)"
trap - EXIT
settle || fail "the probe thread was not settled"
echo "ROUNDTRIP ok sha=$want"
