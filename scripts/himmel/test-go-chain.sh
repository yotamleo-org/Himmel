#!/usr/bin/env bash
# scripts/himmel/test-go-chain.sh - the chain before a shell command: one wrapped entry, its index and list hold every check of it
#
# Platform guard: POSIX bash 3.2+, node, jq.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

LIVE="$ROOT/.claude/settings.json"
STORED="$HERE/fixtures/go-phase/hooks.chain.expected.json"
INDEX="$HERE/phase/shell-chain.json"
CHECKS="$HERE/phase/shell-chain.checks"

gen() {
  local out=$1
  shift
  mkdir -p "$out" &&
    node "$HERE/go-phase.mjs" --index-dir "$out/idx" --hooks-out "$out/hooks.json" --table-out "$out/table.json" "$@"
}

if gen "$TMP/chain" --with-chain && gen "$TMP/one"; then
  if cmp -s "$TMP/chain/hooks.json" "$STORED"; then ok "the stored table is what the generator makes"; else bad "the stored table is stale: run go-phase.mjs --with-chain"; fi
  if cmp -s "$TMP/chain/idx/shell-chain.json" "$INDEX" && cmp -s "$TMP/chain/idx/shell-chain.checks" "$CHECKS"; then ok "the stored index and list are what the generator makes"; else bad "the stored index or list is stale"; fi
  if [ ! -e "$TMP/one/idx/shell-chain.json" ]; then ok "without --with-chain the chain is left alone"; else bad "phase 1 made a chain index"; fi
  changed=$(jq -rn --slurpfile a "$TMP/one/table.json" --slurpfile b "$TMP/chain/table.json" \
    '[$a[0], $b[0] | [.hooks | to_entries[] | .key as $e | .value[] | .matcher as $m | .hooks[] | [$e, $m, .]]] as [$x, $y]
     | if ($x | length) != ($y | length) then "count" else [range($x | length) | select($x[.] != $y[.]) | $x[.] | "\(.[0]) \(.[1])"] | join(",") end')
  if [ "$changed" = "PreToolUse Bash" ]; then ok "on top of phase 1 only the chain's entry changes"; else bad "changed entries: $changed"; fi
  if node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/chain/table.json" 2>&1 | grep -q 'already wired'; then ok "the wirer reads the wrapped chain as today's"; else bad "the wirer does not read the wrapped chain as today's"; fi
  if gen "$TMP/again" --with-chain --settings "$TMP/chain/table.json" && cmp -s "$TMP/again/table.json" "$TMP/chain/table.json"; then ok "a table already wrapped gives the same table"; else bad "a table already wrapped gives the same table"; fi
else
  bad "the generator failed on the project table"
fi

entry='.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0]'
jq -r "$entry | .command" "$LIVE" > "$TMP/live"
jq -r "$entry | .command" "$STORED" > "$TMP/new"
# shellcheck disable=SC2016
if node --input-type=module -e '
const [live, next, gen] = process.argv.slice(1);
const { wrap, unwrap } = await import(gen);
const { readFileSync } = await import("node:fs");
const today = JSON.parse(unwrap(JSON.stringify(readFileSync(live, "utf8").replace(/\n$/, ""))));
process.exit(wrap("PreToolUse", "shell-chain", 180, today) === readFileSync(next, "utf8").replace(/\n$/, "") ? 0 : 1);
' "$TMP/live" "$TMP/new" "$HERE/go-phase.mjs"; then ok "the new command carries today's chain word for word, with its time limit"; else bad "the new command does not carry today's chain"; fi

sed 's/; else .*//' "$TMP/new" | grep -o 'scripts/hooks/[A-Za-z0-9._-]*\.sh' | grep -v '/run-hook' > "$TMP/want"
jq -r '.groups[0].members[].script' "$INDEX" > "$TMP/got"
if [ -s "$TMP/want" ] && cmp -s "$TMP/want" "$TMP/got"; then ok "the index holds every check of the chain, in today's order"; else bad "the index and the chain differ"; fi
if sed 's|.*/||' "$TMP/got" | cmp -s - "$CHECKS"; then ok "the list beside the index names the same checks"; else bad "the list and the index differ"; fi
if jq -e '.groups | length == 1 and .[0].id == "claude:PreToolUse:0" and .[0].matcher == "Bash" and all(.[0].members[]; .timeout_ms == 9500 and (has("timeout_s") | not))' "$INDEX" >/dev/null; then ok "each check's time is below the 10 second share"; else bad "a check's time or the group differs"; fi

jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command) |= sub(" \"\\$CLAUDE_PROJECT_DIR/scripts/hooks/block-git-stash.sh\""; ""; "g")' "$STORED" > "$TMP/short.json"
if cmp -s "$TMP/short.json" "$STORED"; then
  bad "the short chain was not made"
elif node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/short.json" >/dev/null 2>&1; then
  bad "the wirer accepts a wrapped chain without one of its checks"
else
  ok "the wirer refuses a wrapped chain without one of its checks"
fi

mkdir -p "$TMP/proj/scripts/himmel"
jq -r "$entry | .command" "$STORED" > "$TMP/cmd"
run() { CLAUDE_PROJECT_DIR="$TMP/proj" sh -c "$(cat "$TMP/cmd")" </dev/null 2>"$TMP/err"; }
run
rc=$?
if [ "$rc" = 2 ] && [ "$(grep -c . "$TMP/err")" = 1 ] && grep -qF 'scripts/himmel/phase-entry.sh is missing' "$TMP/err" && grep -qF 'git checkout -- scripts/himmel/phase-entry.sh' "$TMP/err"; then
  ok "wrapper file missing: refused, with the file and the restoring command in one line"
else
  bad "wrapper file missing: rc=$rc, $(cat "$TMP/err")"
fi
changed=""
for pair in 0:0 2:2 1:2 127:2; do
  printf 'exit %s\n' "${pair%:*}" > "$TMP/proj/scripts/himmel/phase-entry.sh"
  run
  rc=$?
  [ "$rc" = "${pair#*:}" ] || changed="$changed ${pair%:*}->$rc"
done
if [ -z "$changed" ]; then ok "wrapper file there: 0 and 2 pass, any other end of the wrapper is 2"; else bad "exit codes:$changed"; fi

printf 'exit 0\n' > "$TMP/proj/scripts/himmel/phase-entry.sh"
mkdir -p "$TMP/nobash"
CLAUDE_PROJECT_DIR="$TMP/proj" PATH="$TMP/nobash" /bin/sh -c "$(cat "$TMP/cmd")" </dev/null 2>/dev/null
rc=$?
if [ "$rc" = 2 ]; then ok "no bash on the path: refused"; else bad "no bash on the path: rc=$rc"; fi
chmod 000 "$TMP/proj/scripts/himmel/phase-entry.sh"
run
rc=$?
chmod 600 "$TMP/proj/scripts/himmel/phase-entry.sh"
if [ "$rc" = 2 ]; then ok "wrapper not readable: refused"; else bad "wrapper not readable: rc=$rc"; fi
# shellcheck disable=SC2016
printf 'kill -9 $$\n' > "$TMP/proj/scripts/himmel/phase-entry.sh"
run
rc=$?
if [ "$rc" = 2 ]; then ok "wrapper killed by a signal: refused"; else bad "wrapper killed: rc=$rc"; fi
jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command) |= sub(" \\|\\| exit 2$"; "")' "$STORED" > "$TMP/open.json"
if cmp -s "$TMP/open.json" "$STORED"; then
  bad "the entry does not end with || exit 2"
elif node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/open.json" >/dev/null 2>&1; then
  bad "the wirer accepts an entry before a command without || exit 2"
else
  ok "the wirer refuses an entry before a command without || exit 2"
fi
if ! jq -r '.hooks.PostToolUse[].hooks[].command' "$STORED" | grep -q 'is missing'; then ok "an entry after a command carries no refusal"; else bad "an entry after a command carries the refusal"; fi

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-chain.sh"
else
  echo "FAIL - test-go-chain.sh ($fails failure(s))"
  exit 1
fi
