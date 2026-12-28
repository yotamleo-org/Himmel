#!/usr/bin/env bash
# Promise: the done check writes one comment with four lines, warns, never reads "passed" without a run row, and says "check not done" with a fixed word instead of failing.
# Layer: shell CLI in a throwaway checkout with stub gh, node and systemctl on PATH; no network, no ticket is touched.
# Nearest test: none covers what a merged ticket was shown to run.
# shellcheck disable=SC2015,SC2016
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0 FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) bad "$1 (missing: $3 | in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found: $3 | in: $2)" ;; *) pass "$1" ;; esac; }

. "$ROOT/scripts/lib/git-clean.sh"
git_env_scrub
. "$ROOT/scripts/lib/himmel-tmp.sh"
SUITE="$(himmel_tmp_mkdir test-done-check)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
SUITE="$(cd "$SUITE" && pwd -P)"
trap 'rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
scratch="$SUITE/scratch"
export HIMMEL_TMP_ROOT="$scratch"

W="$SUITE/repo" S="$SUITE/state"
mkdir -p "$W/scripts/handover" "$W/scripts/lib" "$W/scripts/jira/dist/commands" "$W/graphify-out" "$SUITE/bin" "$S"
cp "$ROOT/scripts/handover/done-check.sh" "$W/scripts/handover/" 2>/dev/null
cp "$ROOT/scripts/lib/timeout-bin.sh" "$ROOT/scripts/lib/git-clean.sh" "$ROOT/scripts/lib/himmel-tmp.sh" "$W/scripts/lib/"
git -C "$W" init -q
git -C "$W" commit -q --allow-empty -m base
export S SHA="1111111111111111111111111111111111111111"

map() {
    printf '{"built_at_commit":"abc","nodes":[{"id":"t","source_file":"%s"},{"id":"c","source_file":"scripts/caller.sh"},{"id":"s","source_file":"scripts/test-thing.sh"}],"links":[{"source":"c","target":"t","relation":"calls"},{"source":"s","target":"t","relation":"sources"}]}' "$1" > "$W/graphify-out/graph.json"
}
cat > "$SUITE/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") [ ! -f "$S/no-pr" ] || exit 1; printf '%s\nscripts/thing.sh\n' "$SHA" ;;
  "run list") [ ! -f "$S/no-list" ] || exit 1; case "$*" in *--commit*) cat "$S/run-at" 2>/dev/null ;; *) cat "$S/run-newest" 2>/dev/null ;; esac ;;
  "run view") cat "$S/failed-log" ;;
esac
exit 0
EOF
cat > "$SUITE/bin/node" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  --input-type=module*) cat "$S/runs-said" ;;
  *qa-model-replay.mjs*) if [ -f "$S/slow-chart" ]; then sleep 30 & echo "$$ $!" > "$S/pids"; wait; fi; cat "$S/replay" ;;
  *" comments "*) cat "$S/comments" 2>/dev/null; [ ! -f "$S/comments-fail" ] ;;
  *" get "*) [ ! -f "$S/slow-get" ] || sleep 30; cat "$S/ticket" ;;
  *" comment "*) printf '%s\n' "${@: -1}" >> "$S/comments"; echo posted >> "$S/posts"; [ ! -f "$S/slow-post" ] || sleep 30 ;;
esac
EOF
printf '#!/bin/sh\ncat "$S/timer"\n' > "$SUITE/bin/systemctl"
chmod +x "$SUITE/bin/"*
export PATH="$SUITE/bin:$PATH"

reset() {
    rm -f "${S:?}"/*
    printf '{"models":[]}' > "$S/replay"
    printf 'ABC-1: a ticket\n' > "$S/ticket"
    printf '7 completed %s success\n' "$SHA" > "$S/run-at"
    map scripts/thing.sh
}
run() { OUT="$(bash "$W/scripts/handover/done-check.sh" "$@" ABC-1 5 2>"$SUITE/err")"; RC=$?; }
posts() { if [ -f "$S/posts" ]; then grep -c . "$S/posts"; else echo 0; fi; }
left() { find "$scratch" -mindepth 1 2>/dev/null | head -n 1; }

reset; run
has "no run row is said, without a warning" "$OUT" "1. Run proof: no run row yet"
lacks "no run row never reads passed" "$OUT" "passed"
has "no chart is said" "$OUT" "no chart registered"
has "callers and green main run" "$OUT" "2 callers of 1 changed files, map at abc (scripts/caller.sh scripts/test-thing.sh); main CI green at 111111111111"
has "the missing row is said" "$OUT" "Row: not written"
has "no Runs line" "$OUT" 'has no "Runs:" line'
[ "$(posts)" = 1 ] && pass "one comment" || bad "one comment (got $(posts))"
[ -z "$(left)" ] && pass "no scratch is left" || bad "scratch left: $(left)"
run
[ "$(posts)" = 1 ] && pass "a second run adds no comment" || bad "second run (got $(posts))"

reset; printf 'Runs: no\n' > "$S/ticket"; run
has "a Runs value of no claims no caller" "$OUT" 'has no "Runs:" line'

reset; run --dry-run
[ "$(posts)" = 0 ] && pass "dry run posts nothing" || bad "dry run posted"
has "dry run shows the report" "$OUT" "1. Run proof:"
RC=0; bash "$W/scripts/handover/done-check.sh" ABC-1 5 --dry-run >/dev/null 2>&1 || RC=$?
[ "$RC" = 2 ] && [ "$(posts)" = 0 ] && pass "a trailing flag is refused and posts nothing" || bad "trailing flag: rc $RC, posts $(posts)"

reset
printf '{"models":[{"id":"lock","verdict":"CONFIRMED","reason":"/home/x breaks"}]}' > "$S/replay"
rm "$S/run-at"
printf '9 completed 2222222222222222222222222222222222222222 failure\n' > "$S/run-newest"
printf '[FAIL] scripts/test-thing.sh (rc=1, 2s)\n' > "$S/failed-log"
printf 'Runs: a timer\nCalled by: x.timer\n' > "$S/ticket"
printf 'export const x = 1;\n' > "$W/scripts/jira/dist/commands/runs-gate.js"
echo missing > "$S/runs-said"
echo disabled > "$S/timer"
run
has "a confirmed break warns" "$OUT" "2. Chart: WARN a registered chart no longer matches, see the log"
lacks "the chart line carries no detail" "$OUT" "/home/x"
has "a red run without this merge does not warn" "$OUT" "no main CI run at this commit; red in last finished main run at 222222222222, whether it holds this merge is not known: test-thing.sh"
has "missing line warns" "$OUT" 'Caller: WARN the ticket says it runs'
has "timer not enabled warns" "$OUT" "WARN x.timer is not enabled"
: > "$S/timer"; rm "$S/comments" "$S/posts"; run
has "an unread timer state is not a warning" "$OUT" "x.timer check not done: unreadable"

reset; printf '7 completed %s failure\n' "$SHA" > "$S/run-at"
printf '[FAIL] scripts/test-thing.sh (rc=1, 2s)\n' > "$S/failed-log"; run
has "a red run of this merge warns" "$OUT" "; WARN red in main CI at 111111111111: test-thing.sh"

reset; printf '7 completed %s failure\n' "$SHA" > "$S/run-at"
printf '[PASS] scripts/test-thing.sh (2s)\n[FAIL] scripts/test-other.sh (rc=1, 2s)\n' > "$S/failed-log"; run
lacks "a passing suite named in the failed log is not red" "$OUT" "red in main CI"

reset; : > "$S/no-list"; run
has "an unread CI list is said" "$OUT" "check not done: unreadable"
lacks "an unread CI list is not an absent run" "$OUT" "no main CI run"

reset; : > "$S/slow-chart"
DONE_CHECK_LIMIT=3 run
has "a limit during the replay says time" "$OUT" "2. Chart: check not done: time"
read -r stub child < "$S/pids"
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$stub" 2>/dev/null || kill -0 "$child" 2>/dev/null || break; sleep 0.3; done
if [ -n "${child:-}" ] && ! kill -0 "$stub" 2>/dev/null && ! kill -0 "$child" 2>/dev/null; then pass "no process is left after the limit"; else bad "left running: ${stub:-?} ${child:-?}"; fi
[ -z "$(left)" ] && pass "no scratch is left after a stopped replay" || bad "scratch left: $(left)"

reset; printf '{"models":[{"id":"lock","verdict":"MODEL-ONLY","reason":"known witness"}]}' > "$S/replay"; run
has "model only never warns" "$OUT" "2. Chart: check not done: model only"

reset; printf '8 in_progress %s \n' "$SHA" > "$S/run-at"
printf '9 completed 2222222222222222222222222222222222222222 success\n' > "$S/run-newest"; run
has "a running main CI is said, never green" "$OUT" "main CI running at this commit; last finished main run green at 222222222222"

reset; rm "$W/graphify-out/graph.json" "$S/replay"; run
has "replay failure is one line" "$OUT" "2. Chart: check not done: failed"
has "code map failure is one line" "$OUT" "3. Blast radius: check not done: unreadable"
has "the other lines still come" "$OUT" "4. Caller:"

reset; map scripts/other.sh; run
has "a file the map does not know is said" "$OUT" "3. Blast radius: 1 changed code files not in the map at abc"

reset; : > "$S/no-pr"; run
has "unreadable PR" "$OUT" "check not done: unreadable"
[ "$RC" = 0 ] && pass "a failure still exits 0" || bad "rc $RC"

reset; : > "$S/comments-fail"; run
[ "$(posts)" = 0 ] && pass "unreadable comments post nothing" || bad "posted blind"

reset; : > "$S/slow-get"
DONE_CHECK_LIMIT=4 run
has "the finished lines survive the limit" "$OUT" "2. Chart: no chart registered"
has "the unfinished line says time" "$OUT" "4. Caller: check not done: time"
[ "$(posts)" = 1 ] && pass "one comment at the limit" || bad "posts at limit: $(posts)"
[ -z "$(left)" ] && pass "no scratch is left after the limit" || bad "scratch left: $(left)"

reset; : > "$S/slow-post"; run
[ "$(posts)" = 1 ] && pass "a send that times out is not sent again" || bad "posts: $(posts)"
has "the failed send is said" "$OUT" "the comment was not posted"

reset; : > "$S/no-pr"; run
rm "$S/no-pr"; run
has "a later run reports after an unreadable PR" "$OUT" "1. Run proof:"
[ "$(posts)" = 2 ] && pass "the unreadable note does not block the report" || bad "posts after a retry: $(posts)"

printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ]
