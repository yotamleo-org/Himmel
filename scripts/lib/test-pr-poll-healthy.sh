#!/usr/bin/env bash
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
expect 2 "three args -> 2" acme/app 1 2
expect 2 "repo without a slash -> 2" acme
expect 2 "non-numeric PR -> 2" acme/app abc
expect 2 "traversal-shaped repo -> 2" ../x/y

hb 9900 60 '["acme/app"]'
st '{"acme/app":{"7":{"head":"a"}}}'
ino1="$(stat -c '%i %Y' "$PR_POLL_STATE_DIR/enabled" 2>/dev/null || stat -f '%i %m' "$PR_POLL_STATE_DIR/enabled")"
for _ in 1 2 3 4 5; do bash "$H" acme/app 7 >/dev/null 2>&1; done
ino2="$(stat -c '%i %Y' "$PR_POLL_STATE_DIR/enabled" 2>/dev/null || stat -f '%i %m' "$PR_POLL_STATE_DIR/enabled")"
if [ "$ino1" = "$ino2" ]; then ok "repeated checks leave enabled's inode and mtime unchanged"; else bad "enabled changed"; fi

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
