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

if gen "$TMP/chain" --with-chain; then
  if cmp -s "$TMP/chain/hooks.json" "$STORED"; then ok "the stored table is what the generator makes"; else bad "the stored table is stale: run go-phase.mjs --with-chain"; fi
  if cmp -s "$TMP/chain/idx/shell-chain.json" "$INDEX" && cmp -s "$TMP/chain/idx/shell-chain.checks" "$CHECKS"; then ok "the stored index and list are what the generator makes"; else bad "the stored index or list is stale"; fi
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
printf 'exit 0\n' > "$TMP/proj/scripts/himmel/phase-entry.sh"
mkdir -p "$TMP/nobash"
if [ "$(uname -s)" = Linux ]; then
  CLAUDE_PROJECT_DIR="$TMP/proj" PATH="$TMP/nobash" /bin/sh -c "$(cat "$TMP/cmd")" </dev/null 2>/dev/null
  rc=$?
  if [ "$rc" = 2 ]; then ok "no bash on the path: refused"; else bad "no bash on the path: rc=$rc"; fi
else
  echo "skip no bash on the path: this row runs on Linux only, elsewhere command -p finds the system bash"
fi
if [ "$(id -u)" = 0 ]; then
  echo "skip wrapper not readable: root reads any file"
else
  chmod 000 "$TMP/proj/scripts/himmel/phase-entry.sh"
  run
  rc=$?
  chmod 600 "$TMP/proj/scripts/himmel/phase-entry.sh"
  if [ "$rc" = 2 ]; then ok "wrapper not readable: refused"; else bad "wrapper not readable: rc=$rc"; fi
fi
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

PIN="$ROOT/scripts/hooks/lib/phase-pin.sh"
prog=$(printf '1%.0s' {1..64})
printf 'exit 0\n' > "$TMP/wrapper.sh"
sum() { node -e 'process.stdout.write(require("node:crypto").createHash("sha256").update(require("node:fs").readFileSync(process.argv[1])).digest("hex"))' "$1"; }
pin() { gen "$TMP/pin" --with-chain --pin-out "$1" --program-sha256 "$2" --wrapper "$3" "${@:4}"; }
check_pin() {
  local program_line_form_only
  program_line_form_only=$(sed -n 's/^PHASE_PIN_PROGRAM=\([0-9a-f]\{64\}\)$/\1/p' "$1")
  if pin "$TMP/pin.want" "$program_line_form_only" "$2" >/dev/null 2>&1 && cmp -s "$TMP/pin.want" "$1"; then return 0; fi
  echo "the pin file differs from the files; generate it again (needed whenever scripts/himmel/phase-entry.sh, an index or a list changes): node scripts/himmel/go-phase.mjs --with-chain --pin-out scripts/hooks/lib/phase-pin.sh --program-sha256 <the program's sha256>"
  return 1
}
{
  printf 'PHASE_PIN_PROGRAM=%s\nPHASE_PIN_WRAPPER=%s\n' "$prog" "$(sum "$TMP/wrapper.sh")"
  for f in "$HERE"/phase/*.json; do
    jq -e '.groups[0].event != "PostToolUse"' "$f" >/dev/null && basename "$f" .json
  done | LC_ALL=C sort | while read -r n; do
    printf "PHASE_PIN_ENTRY='%s %s %s'\n" "$n" "$(sum "$HERE/phase/$n.json")" "$(sum "$HERE/phase/$n.checks")"
  done
} > "$TMP/pin.expected"
if pin "$TMP/pin.sh" "$prog" "$TMP/wrapper.sh" && [ "$(sed -n "s/^PHASE_PIN_ENTRY='\([^ ]*\) .*/\1/p" "$TMP/pin.sh")" = shell-chain ]; then ok "by default the pin file holds the chain's line alone"; else bad "by default the pin file holds more than the chain's line"; fi
if pin "$TMP/pin.sh" "$prog" "$TMP/wrapper.sh" --single-from "$(printf 'a%.0s' {1..40})" && cmp -s "$TMP/pin.sh" "$TMP/pin.expected" && [ "$(grep -c '^PHASE_PIN_ENTRY=' "$TMP/pin.sh")" = 18 ]; then ok "the pin file holds program, wrapper and one line per entry before a command"; else bad "the pin file differs from the form"; fi
eval "$(sed -n '/^pin_program() {/,/^}/p' "$HERE/phase-entry.sh")"
reads() {
  local got
  read -r got _ <<<"$(name=$1 pin_program "$TMP/pin.sh")"
  [ "$got" = "$prog" ]
}
if reads shell-chain && reads PermissionRequest.afk-prompt-to-request; then ok "the wrapper reads the written pin file"; else bad "the wrapper does not read the written pin file"; fi
if [ ! -e "$PIN" ]; then
  ok "no pin file yet: nothing to compare"
elif said=$(check_pin "$PIN" "$HERE/phase-entry.sh"); then
  ok "the pin file is what the generator makes"
else
  bad "$said"
fi

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-chain.sh"
else
  echo "FAIL - test-go-chain.sh ($fails failure(s))"
  exit 1
fi
