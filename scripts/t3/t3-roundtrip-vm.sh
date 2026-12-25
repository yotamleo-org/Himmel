#!/usr/bin/env bash
# Usage: t3-roundtrip-vm.sh --send-real <sender command> <msg-file>  (--send-real: really message this computer's T3)
# Starts a throwaway thread, runs the sender with RT_THREAD and RT_MSG exported,
# checks the newest user message is the file's bytes and a run started, then settles it.
set -u

usage() { echo "usage: t3-roundtrip-vm.sh --send-real <sender command> <msg-file>" >&2; exit 2; }
[ $# -eq 3 ] && [ "$1" = --send-real ] && [ -f "$3" ] || usage
SENDER="$2"
MSG="$3"
BIN="${T3_SEND_BIN:-$HOME/.t3/bin/t3}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
WAIT="${T3_RT_WAIT:-30}"

fail() { echo "ROUNDTRIP fail $1"; exit 1; }
run_id() { jq -r '.thread.latestRunId // "none"' <<<"$1"; }
sha_of() { printf %s "$1" | sha256sum | cut -d' ' -f1; }

ID="$("$BIN" thread start "$PROJECT" "roundtrip probe: reply ok and stop" 2>&1 | tail -n 1)"
[ -n "$ID" ] || fail "no thread id from thread start"
settle() { "$BIN" thread settle "$ID" >/dev/null 2>&1 || echo "thread $ID was not settled" >&2; }
trap settle EXIT
BEFORE="$("$BIN" thread show --json --messages 5 "$ID" 2>&1)" || fail "thread show failed before the send"
RUN_BEFORE="$(run_id "$BEFORE")"

RT_THREAD="$ID" RT_MSG="$MSG" bash -c "$SENDER" >&2 || fail "sender exited $?"

waited=0
while :; do
    AFTER="$("$BIN" thread show --json --messages 5 "$ID" 2>&1)" || fail "thread show failed after the send"
    [ "$(run_id "$AFTER")" != "$RUN_BEFORE" ] && break
    [ "$waited" -ge "$WAIT" ] && fail "no run started"
    sleep 1
    waited=$((waited + 1))
done

# read-sink-ok: the caller-named message file is only hashed, never printed
want="$(sha_of "$(cat "$MSG")")"
got="$(sha_of "$(jq -r '[.messages[] | select(.role == "user")] | last | .text // ""' <<<"$AFTER")")"
[ "$got" = "$want" ] || fail "newest user message differs (sha=$got want=$want)"
echo "ROUNDTRIP ok sha=$want"
