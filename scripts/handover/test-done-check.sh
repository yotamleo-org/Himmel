#!/usr/bin/env bash
# Promise: the done check writes one comment with four lines, warns, never reads "passed" without a run row, and says "check not done" instead of failing.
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

W="$SUITE/repo" S="$SUITE/state"
mkdir -p "$W/scripts/handover" "$W/scripts/lib" "$W/scripts/jira/dist/commands" "$SUITE/bin" "$S"
cp "$ROOT/scripts/handover/done-check.sh" "$W/scripts/handover/" 2>/dev/null
cp "$ROOT/scripts/lib/timeout-bin.sh" "$ROOT/scripts/lib/git-clean.sh" "$W/scripts/lib/"
git -C "$W" init -q
git -C "$W" commit -q --allow-empty -m base
export S SHA="1111111111111111111111111111111111111111"

mkdir -p "$W/graphify-out"
map() {
    printf '{"nodes":[{"id":"t","source_file":"%s"},{"id":"c","source_file":"scripts/caller.sh"},{"id":"s","source_file":"scripts/test-thing.sh"}],"links":[{"source":"c","target":"t","relation":"calls"},{"source":"s","target":"t","relation":"sources"}]}' "$1" > "$W/graphify-out/graph.json"
}
cat > "$SUITE/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") [ ! -f "$S/no-pr" ] || exit 1; printf '%s\nscripts/thing.sh\n' "$SHA" ;;
  "run list") case "$*" in *--commit*) cat "$S/run-at" 2>/dev/null ;; *) cat "$S/run-newest" 2>/dev/null ;; esac ;;
  "run view") cat "$S/failed-log" ;;
esac
exit 0
EOF
cat > "$SUITE/bin/node" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  --input-type=module*) cat "$S/runs-said" ;;
  *qa-model-replay.mjs*) [ ! -f "$S/slow" ] || sleep 30; cat "$S/replay" ;;
  *" comments "*) cat "$S/comments" 2>/dev/null; [ ! -f "$S/comments-fail" ] ;;
  *" get "*) cat "$S/ticket" ;;
  *" comment "*) printf '%s\n' "${@: -1}" >> "$S/comments"; echo posted >> "$S/posts" ;;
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
run() { OUT="$(bash "$W/scripts/handover/done-check.sh" "$@" ABC-1 5 2>&1)"; RC=$?; }
posts() { if [ -f "$S/posts" ]; then grep -c . "$S/posts"; else echo 0; fi; }

reset; run
has "no run row reads not proven" "$OUT" "1. Run proof: WARN not proven: no run row yet"
lacks "no run row never reads passed" "$OUT" "passed"
has "no chart is said" "$OUT" "no chart registered"
has "callers and green main run" "$OUT" "2 callers of 1 changed files (scripts/caller.sh scripts/test-thing.sh); main CI green at 111111111111"
has "the missing row is said" "$OUT" "Row: missing"
has "no Runs line" "$OUT" 'has no "Runs:" line'
[ "$(posts)" = 1 ] && pass "one comment" || bad "one comment (got $(posts))"
run
[ "$(posts)" = 1 ] && pass "a second run adds no comment" || bad "second run (got $(posts))"

reset; run --dry-run
[ "$(posts)" = 0 ] && pass "dry run posts nothing" || bad "dry run posted"

reset
printf '{"models":[{"id":"lock","verdict":"CONFIRMED"}]}' > "$S/replay"
rm "$S/run-at"
printf '9 completed 2222222222222222222222222222222222222222 failure\n' > "$S/run-newest"
printf 'FAIL test-thing.sh\n' > "$S/failed-log"
printf 'Runs: a timer\nCalled by: x.timer\n' > "$S/ticket"
printf 'export const x = 1;\n' > "$W/scripts/jira/dist/commands/runs-gate.js"
echo missing > "$S/runs-said"
echo disabled > "$S/timer"
run
has "broken chart warns" "$OUT" "2. Chart: WARN lock CONFIRMED"
has "no run at the merge commit is said" "$OUT" "no main CI run at this commit; WARN red in last finished main run at 222222222222: test-thing.sh"
has "missing line warns" "$OUT" 'Caller: WARN the ticket says it runs'
has "timer not enabled warns" "$OUT" "WARN x.timer is not enabled"

reset; rm "$W/graphify-out/graph.json"; rm "$S/replay"; run
has "replay failure is one line" "$OUT" "2. Chart: check not done:"
has "code map failure is one line" "$OUT" "3. Blast radius: check not done:"
has "the other lines still come" "$OUT" "4. Caller:"

reset; printf '8 in_progress %s \n' "$SHA" > "$S/run-at"
printf '9 completed 2222222222222222222222222222222222222222 success\n' > "$S/run-newest"; run
has "a running main CI is said, never green" "$OUT" "main CI running at this commit; last finished main run green at 222222222222"

reset; map scripts/other.sh; run
has "a file the map does not know is said" "$OUT" "3. Blast radius: the code map does not know the 1 changed code files"

reset; : > "$S/no-pr"; run
has "unreadable PR" "$OUT" "check not done: the merge commit could not be read"
[ "$RC" = 0 ] && pass "a failure still exits 0" || bad "rc $RC"

reset; : > "$S/comments-fail"; run
[ "$(posts)" = 0 ] && pass "unreadable comments post nothing" || bad "posted blind"

reset; : > "$S/slow"
DONE_CHECK_LIMIT=2 run
has "the time limit is said" "$OUT" "check not done: it took over 2 s"

printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ]
