#!/usr/bin/env bash
# shellcheck disable=SC2015  # `check && ok || bad`: ok() always returns 0, so bad() never runs after a pass
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
H="$HERE/pr-poll-healthy.sh"
T="$(mktemp -d -t pr-poll-healthy-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
export PR_POLL_STATE_DIR="$T/pp" PR_POLL_NOW=10000
mkdir -p "$PR_POLL_STATE_DIR"

run() { bash "$H" "$@" >/dev/null 2>&1; echo $?; }
expect() { local want="$1" label="$2"; shift 2; local got; got="$(run "$@")"; if [ "$got" = "$want" ]; then ok "$label"; else bad "$label (want $want, got $got)"; fi; }

hb() { printf '{"ts":%s,"cadence_s":%s,"repos":%s}\n' "$1" "$2" "$3" > "$PR_POLL_STATE_DIR/heartbeat.json"; }
st() { printf '{"v":1,"open":%s}\n' "$1" > "$PR_POLL_STATE_DIR/state.json"; }

expect 1 "no enabled flag, no files -> 1" acme/app
: > "$PR_POLL_STATE_DIR/enabled"
expect 1 "enabled but no heartbeat -> 1" acme/app
hb 9900 60 '["acme/app"]'
st '{"acme/app":{"7":{"head":"a"}}}'
expect 0 "all four met, repo only -> 0" acme/app
expect 0 "all four met, with PR -> 0" acme/app 7
expect 1 "PR not in the open set -> 1" acme/app 8
st '{"acme/app":{"7":{"head":"a","truncated":true}}}'
expect 1 "a truncated PR is not covered -> 1" acme/app 7
st '{"acme/app":{"7":{"head":"a"}}}'
expect 1 "repo not in repos[] -> 1" acme/other
expect 0 "repo match is case-insensitive" Acme/App 7
hb 9821 60 '["acme/app"]'
expect 0 "heartbeat 179s old at cadence 60 is fresh" acme/app 7
hb 9820 60 '["acme/app"]'
expect 1 "heartbeat exactly 3 x cadence old -> 1" acme/app
hb 9700 120 '["acme/app"]'
expect 0 "cadence 120 widens the window to 360s" acme/app 7
hb 9000 120 '["acme/app"]'
expect 1 "heartbeat older than 3 x cadence 120 -> 1" acme/app
hb 9900 60 '["acme/app"]'
rm -f "$PR_POLL_STATE_DIR/enabled"
expect 1 "enabled removed with a fresh heartbeat -> 1" acme/app 7
: > "$PR_POLL_STATE_DIR/enabled"
printf 'not json' > "$PR_POLL_STATE_DIR/heartbeat.json"
expect 1 "unparsable heartbeat -> 1" acme/app
hb 9900 60 '["acme/app"]'
printf 'not json' > "$PR_POLL_STATE_DIR/state.json"
expect 1 "unparsable state with a PR -> 1" acme/app 7
expect 0 "unparsable state is not read without a PR -> 0" acme/app
printf '{"ts":"x","cadence_s":60,"repos":["acme/app"]}\n' > "$PR_POLL_STATE_DIR/heartbeat.json"
expect 1 "non-numeric ts -> 1" acme/app
printf '{"ts":9900,"cadence_s":0,"repos":["acme/app"]}\n' > "$PR_POLL_STATE_DIR/heartbeat.json"
expect 1 "zero cadence_s -> 1" acme/app
expect 2 "no args -> 2"
expect 2 "four args -> 2" acme/app 1 2 3
expect 2 "repo without a slash -> 2" acme
expect 2 "non-numeric PR -> 2" acme/app abc
expect 2 "traversal-shaped repo -> 2" ../x/y

hb 9900 60 '["acme/app"]'
st '{"acme/app":{"7":{"head":"a"}}}'
ino1="$(stat -c '%i %Y' "$PR_POLL_STATE_DIR/enabled" 2>/dev/null || stat -f '%i %m' "$PR_POLL_STATE_DIR/enabled")"
for _ in 1 2 3 4 5; do bash "$H" acme/app 7 >/dev/null 2>&1; done
ino2="$(stat -c '%i %Y' "$PR_POLL_STATE_DIR/enabled" 2>/dev/null || stat -f '%i %m' "$PR_POLL_STATE_DIR/enabled")"
if [ "$ino1" = "$ino2" ]; then ok "repeated checks leave enabled's inode and mtime unchanged"; else bad "enabled changed"; fi

export CP_STATE_DIR="$T/cp"
mkdir -p "$CP_STATE_DIR"
INBOX_A="$T/consoles/a.md"; INBOX_B="$T/consoles/b.md"
chiefs() { printf '{"v":1,"chiefs":{"ca":{"mode":"native-waiter","state":"%s","inbox":"%s","epoch":%s},"cb":{"mode":"native-waiter","state":"active","inbox":"%s","epoch":1},"ct":{"mode":"t3","state":"active","threadId":"thr-1","epoch":1}}}\n' "$1" "$INBOX_A" "${2:-1}" "$INBOX_B" > "$CP_STATE_DIR/chief-target.json"; }
st '{"acme/app":{"7":{"head":"abc123","routed":"ca","routed_epoch":1},"8":{"head":"def456","routed":"cb","routed_epoch":1},"9":{"head":"aaa111"},"10":{"head":"bbb222","routed":"ct","routed_epoch":1},"11":{"head":"ccc333","routed":"ca","routed_epoch":1,"truncated":true}}}'
chiefs active
expect 0 "inbox: a PR the poller routes to this inbox is covered" acme/app 7 "$INBOX_A"
expect 1 "inbox: a PR routed to another chief's inbox is not covered" acme/app 8 "$INBOX_A"
expect 0 "inbox: the other chief's own PR is covered for it" acme/app 8 "$INBOX_B"
expect 1 "inbox: a PR with no recorded route is not covered" acme/app 9 "$INBOX_A"
expect 1 "inbox: a PR routed to a t3 chief is not covered for an inbox" acme/app 10 "$INBOX_A"
expect 1 "inbox: a truncated PR is not covered" acme/app 11 "$INBOX_A"
chiefs pending
expect 1 "inbox: a routed chief that is still pending is not covered" acme/app 7 "$INBOX_A"
chiefs active 2
expect 1 "inbox: a replacement chief of the same id (new epoch) does not inherit the route" acme/app 7 "$INBOX_A"
chiefs active
rm -f "$CP_STATE_DIR/chief-target.json"
expect 1 "inbox: no registry is not covered" acme/app 7 "$INBOX_A"
chiefs active
expect 2 "inbox without a PR -> 2" acme/app "" "$INBOX_A"
[ "$(bash "$H" acme/app 7 "$INBOX_A" 2>/dev/null)" = "head=abc123" ] && ok "a covered PR prints the head the poller last saw" || bad "head line"
[ "$(bash "$H" acme/app 7 2>/dev/null)" = "head=abc123" ] && ok "the head is printed without an inbox too" || bad "head line without inbox"
[ "$(bash "$H" acme/app 9 2>/dev/null)" = "head=aaa111" ] && ok "a PR with a head and no route still prints its head, not the route" || bad "head line for an unrouted PR"
[ -z "$(bash "$H" acme/app 2>/dev/null)" ] && ok "a repo-only check prints nothing" || bad "repo-only output"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
