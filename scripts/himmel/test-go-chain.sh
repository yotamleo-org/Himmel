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
  if cmp -s "$TMP/chain/idx/read-checks.json" "$HERE/phase/read-checks.json" && cmp -s "$TMP/chain/idx/read-checks.checks" "$HERE/phase/read-checks.checks"; then ok "read-checks: the stored index and list are what the generator makes"; else bad "read-checks: the stored index or list is stale"; fi
  if said="$(node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/chain/table.json" 2>&1)" && grep -q 'already wired' <<< "$said"; then ok "the wirer reads the wrapped chain as today's"; else bad "the wirer does not read the wrapped chain as today's"; fi
  jq '(.. | .command? | strings) |= (sub("127[)] echo \"himmel: this call is refused[.].*?;; "; "") | sub(" \\(this drops your own changes to it\\): git checkout HEAD -- "; ": git checkout -- ") | sub("git checkout HEAD -- "; "git checkout -- "))' "$TMP/chain/table.json" > "$TMP/was.json"
  if ! cmp -s "$TMP/was.json" "$TMP/chain/table.json" && node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/was.json" 2>&1 | grep 'already wired' > /dev/null && gen "$TMP/upgraded" --with-chain --settings "$TMP/was.json" && cmp -s "$TMP/upgraded/table.json" "$TMP/chain/table.json"; then ok "a table with the ending text of before is read, and brought up to date"; else bad "a table with the ending text of before is not read"; fi
  jq '(.hooks.PreToolUse[] | select(.matcher | IN("Bash", "Read|Grep")) | .hooks[0].timeout) = 180' "$TMP/was.json" > "$TMP/was180.json"
  if gen "$TMP/upgraded180" --with-chain --settings "$TMP/was180.json" && cmp -s "$TMP/upgraded180/table.json" "$TMP/chain/table.json"; then ok "a table whose two chains have 180 seconds outside is brought up to date"; else bad "a table whose two chains have 180 seconds outside is not brought up to date"; fi
  one_line() { node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))))' "$1"; }
  one_line "$TMP/chain/table.json" > "$TMP/one.json"
  if gen "$TMP/oneline" --with-chain --settings "$TMP/one.json" && cmp -s "$TMP/oneline/table.json" "$TMP/one.json"; then ok "a wrapped table on one line gives the same table"; else bad "a wrapped table on one line does not give the same table"; fi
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

for matcher in Bash 'Read|Grep'; do
  timeout=".hooks.PreToolUse[] | select(.matcher == \"$matcher\") | .hooks[0].timeout"
  got="$(jq -r "$timeout" "$LIVE") $(jq -r "$timeout" "$STORED")"
  if [ "$got" = '192 192' ]; then ok "$matcher: the chain's entry has 192 seconds in both tables"; else bad "$matcher: the chain's entry has $got seconds in the two tables, not 192"; fi
  for seconds in 180 191 193; do
    jq "($timeout) = $seconds" "$STORED" > "$TMP/other.json"
    if node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/other.json" >/dev/null 2>&1; then bad "$matcher: the wirer accepts $seconds seconds around the chain"; else ok "$matcher: the wirer refuses $seconds seconds around the chain"; fi
  done
done
bare=$(node --input-type=module -e '
const { unwrap } = await import(process.argv[2]);
const { readFileSync } = await import("node:fs");
const stored = readFileSync(process.argv[1], "utf8");
for (const text of [stored, JSON.stringify(JSON.parse(stored))]) {
  const entries = JSON.parse(unwrap(text)).hooks.PreToolUse;
  console.log(...["Bash", "Read|Grep"].flatMap((matcher) => {
    const { timeout, command } = entries.find((e) => e.matcher === matcher).hooks[0];
    return [timeout, command.includes("phase-entry.sh"), command.includes("--entry-timeout-s=180 ")];
  }));
}
' "$STORED" "$HERE/go-phase.mjs")
one='180 false true 180 false true'
if [ "$bare" = "$one"$'\n'"$one" ]; then ok "without the wrapper both chains have their 180 seconds again, also in a table on one line"; else bad "without the wrapper: $bare"; fi

sed 's/; else .*//' "$TMP/new" | grep -o 'scripts/hooks/[A-Za-z0-9._-]*\.sh' | grep -v '/run-hook' > "$TMP/want"
jq -r '.groups[0].members[].script' "$INDEX" > "$TMP/got"
if [ -s "$TMP/want" ] && cmp -s "$TMP/want" "$TMP/got"; then ok "the index holds every check of the chain, in today's order"; else bad "the index and the chain differ"; fi
if sed 's|.*/||' "$TMP/got" | cmp -s - "$CHECKS"; then ok "the list beside the index names the same checks"; else bad "the list and the index differ"; fi

if ! jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command) |= sub(" \"\\$CLAUDE_PROJECT_DIR/scripts/hooks/block-read-secrets.sh\""; ""; "g")' "$STORED" > "$TMP/short.json" ||
  cmp -s "$TMP/short.json" "$STORED"; then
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
if [ "$rc" = 2 ] && [ "$(grep -c . "$TMP/err")" = 1 ] && grep -qF 'scripts/himmel/phase-entry.sh is missing' "$TMP/err" && grep -qF 'git checkout HEAD -- scripts/himmel/phase-entry.sh' "$TMP/err"; then
  ok "wrapper file missing: refused, with the file and the restoring command in one line"
else
  bad "wrapper file missing: rc=$rc, $(cat "$TMP/err")"
fi
wrapper="$TMP/proj/scripts/himmel/phase-entry.sh"
for body in 'exit 0' ''; do
  printf '%s\n' "$body" > "$wrapper"
  run
  rc=$?
  if [ "$rc" = 2 ] && grep -qF 'without saying the checks ran' "$TMP/err"; then
    ok "a wrapper that ends 0 without the checks-ran ending ('$body'): refused and said"
  else
    bad "a wrapper without the checks-ran ending ('$body'): rc=$rc, $(cat "$TMP/err")"
  fi
done
printf 'exit 127\n' > "$wrapper"
run
rc=$?
if [ "$rc" = 2 ] && grep -qF 'install it outside the project' "$TMP/err" && ! grep -qF 'git checkout' "$TMP/err"; then
  ok "no usable bash: refused, and the line says to install Bash and names no file"
else
  bad "no usable bash: rc=$rc, $(cat "$TMP/err")"
fi
printf 'exit 90\n' > "$wrapper"
run
rc=$?
if [ "$rc" = 0 ]; then ok "an ordinary call with the checks-ran ending: allowed"; else bad "ordinary call: rc=$rc, $(cat "$TMP/err")"; fi

mkdir -p "$TMP/proj/bin" "$TMP/nobash"
printf '#!/bin/sh\n: > "%s"\nexit 90\n' "$TMP/own-bash-ran" > "$TMP/proj/bin/bash"
chmod 755 "$TMP/proj/bin/bash"
ln -s "$TMP/proj/bin" "$TMP/linked"
for dir in "$TMP/proj/bin" "$TMP/linked"; do
  rm -f "$TMP/own-bash-ran"
  CLAUDE_PROJECT_DIR="$TMP/proj" PATH="$dir:$PATH" /bin/sh -c "$(cat "$TMP/cmd")" </dev/null 2>"$TMP/err"
  rc=$?
  if [ "$rc" = 0 ] && [ ! -e "$TMP/own-bash-ran" ]; then ok "a bash of the project does not answer (${dir#"$TMP"/})"; else bad "a bash of the project (${dir#"$TMP"/}): rc=$rc"; fi
done
CLAUDE_PROJECT_DIR="$TMP/proj" PATH="$TMP/nobash" /bin/sh -c "$(cat "$TMP/cmd")" </dev/null 2>/dev/null
rc=$?
if [ "$rc" = 0 ]; then ok "no bash on the path: the standard folders' bash answers"; else bad "no bash on the path: rc=$rc"; fi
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
jq '(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command) |= sub("; c=\\$\\?;[^\u0027]*; exit 2$"; "")' "$STORED" > "$TMP/open.json"
if [ ! -s "$TMP/open.json" ] || cmp -s "$TMP/open.json" "$STORED"; then
  bad "no table without the ending check could be made"
elif node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/open.json" >/dev/null 2>&1; then
  bad "the wirer accepts an entry before a command without its ending check"
else
  ok "the wirer refuses an entry before a command without its ending check"
fi

PIN="$ROOT/scripts/hooks/lib/phase-pin.sh"
prog=$(printf '1%.0s' {1..64})
printf 'exit 0\n' > "$TMP/wrapper.sh"
sum() { node -e 'process.stdout.write(require("node:crypto").createHash("sha256").update(require("node:fs").readFileSync(process.argv[1])).digest("hex"))' "$1"; }
pin() {
  local out=$1 program=$2 wrapper=$3
  shift 3
  gen "$TMP/pin" --with-chain --pin-out "$out" --program-sha256 "$program" --wrapper "$wrapper" "$@"
}
check_pin() {
  local program_line_form_only line late more=()
  program_line_form_only=$(sed -n 's/^export PHASE_PIN_PROGRAM=\([0-9a-f]\{64\}\)$/\1/p' "$1")
  while IFS= read -r line; do more+=(--program-line "${line#export PHASE_PIN_PROGRAM_}"); done < <(grep '^export PHASE_PIN_PROGRAM_' "$1")
  if grep -q "^export PHASE_PIN_ENTRY='[A-Za-z]*\." "$1"; then more+=(--single-from "$(printf '0%.0s' {1..40})"); fi
  if pin "$TMP/pin.want" "$program_line_form_only" "$2" ${more[@]+"${more[@]}"} >/dev/null 2>&1 && for late in himmel-ops agy; do grep -q "ENTRY='$late-" "$1" || { grep -v "ENTRY='$late-" "$TMP/pin.want" > "$TMP/pin.less" && mv "$TMP/pin.less" "$TMP/pin.want"; }; done && cmp -s "$TMP/pin.want" "$1"; then return 0; fi
  echo "the pin file differs from the files; generate it again (needed whenever scripts/himmel/phase-entry.sh, an index or a list changes): node scripts/himmel/go-phase.mjs --with-chain --pin-out scripts/hooks/lib/phase-pin.sh --program-sha256 <the program's sha256>"
  return 1
}
{
  printf '# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%s\nexport PHASE_PIN_WRAPPER=%s\n' "$prog" "$(sum "$TMP/wrapper.sh")"
  {
    awk '{ print $2 }' "$HERE/phase/plugin" "$HERE/phase/antigravity"
    for f in "$HERE"/phase/*.json; do
      jq -e '.groups[0].event != "PostToolUse"' "$f" >/dev/null && basename "$f" .json
    done
  } | LC_ALL=C sort -u | while read -r n; do
    printf "export PHASE_PIN_ENTRY='%s %s %s'\n" "$n" "$(sum "$HERE/phase/$n.json")" "$(sum "$HERE/phase/$n.checks")"
  done
} > "$TMP/pin.expected"
if pin "$TMP/pin.sh" "$prog" "$TMP/wrapper.sh" && [ "$(sed -n "s/^export PHASE_PIN_ENTRY='\([^ ]*\) .*/\1/p" "$TMP/pin.sh")" = "$({ echo shell-chain; awk '{ print $2 }' "$HERE/phase/plugin" "$HERE/phase/antigravity"; } | LC_ALL=C sort)" ]; then ok "by default the pin file holds the lines of the chain, of the plugin and of Antigravity alone"; else bad "by default the pin file holds other lines than those of the chain, of the plugin and of Antigravity"; fi
if pin "$TMP/pin.sh" "$prog" "$TMP/wrapper.sh" --single-from "$(printf 'a%.0s' {1..40})" && cmp -s "$TMP/pin.sh" "$TMP/pin.expected" && [ "$(grep -c '^export PHASE_PIN_ENTRY=' "$TMP/pin.sh")" = 12 ]; then ok "the pin file holds program, wrapper, the lines of the plugin and of Antigravity and one line per entry before a command"; else bad "the pin file differs from the form"; fi
eval "$(sed -n '/^pin_program() {/,/^}/p' "$HERE/phase-entry.sh")"
reads() {
  local got
  read -r got _ <<<"$(name=$1 pin_program "$TMP/pin.sh")"
  [ "$got" = "$prog" ]
}
if reads shell-chain && reads PermissionRequest.afk-prompt-to-request; then ok "the wrapper reads the written pin file"; else bad "the wrapper does not read the written pin file"; fi
if check_pin "$TMP/pin.sh" "$TMP/wrapper.sh" >/dev/null; then ok "a pin file with single checks' lines, freshly written, passes the exact compare"; else bad "a freshly written pin file with single checks' lines is refused"; fi
wraps_before_call() {
  local n
  n=$(jq '[(.hooks.PreToolUse, .hooks.PermissionRequest) | .[]?.hooks[]?.command // "" | select(contains("phase-entry.sh"))] | length' "$1") || return 0
  [ "$n" != 0 ]
}
pin_form() {
  local h='[0-9a-f]{64}' rest
  rest=$(awk -v per="^export PHASE_PIN_PROGRAM_[a-z0-9]+_[a-z0-9_]+=[0-9a-f]+$" \
    'NR > 2 && !past && $0 ~ per && length($0) - index($0, "=") == 64 { next } NR > 2 { past = 1 } { print }' "$1")
  grep -qx '# shellcheck shell=bash' < <(sed -n 1p <<<"$rest") &&
    grep -qE "^export PHASE_PIN_PROGRAM=$h\$" < <(sed -n 2p <<<"$rest") &&
    grep -qE "^export PHASE_PIN_WRAPPER=$h\$" < <(sed -n 3p <<<"$rest") &&
    [ "$(sed 1,3d <<<"$rest" | grep -cvE "^export PHASE_PIN_ENTRY='[A-Za-z0-9._-]+ $h $h'\$")" = 0 ]
}
pin_row() {
  if wraps_before_call "$2"; then check_pin "$1" "$HERE/phase-entry.sh"; return; fi
  pin_form "$1" && return 0
  echo "the pin file is not in the written form; generate it again with go-phase.mjs --pin-out"
  return 1
}
if [ ! -e "$PIN" ]; then
  ok "no pin file yet: nothing to compare"
elif said=$(pin_row "$PIN" "$LIVE"); then
  ok "the pin file passes against the project's table"
else
  bad "$said"
fi
jq '(.hooks[][].hooks[] | select(has("command")) | .command) = "true"' "$STORED" > "$TMP/unwrapped.json"
jq '.hooks.PostToolUse[0].hooks[0].command = "sh scripts/himmel/phase-entry.sh"' "$TMP/unwrapped.json" > "$TMP/after.json"
printf '# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%s\nexport PHASE_PIN_WRAPPER=short\n' "$prog" > "$TMP/pin.broken"
if pin_row "$TMP/pin.expected" "$STORED" >/dev/null; then bad "a stale pin file passes a table that wraps an entry before a call"; else ok "a stale pin file is refused when the table wraps an entry before a call"; fi
if pin_row "$TMP/pin.expected" "$TMP/unwrapped.json" >/dev/null; then ok "a stale pin file passes while the table wraps nothing"; else bad "a stale pin file is refused while the table wraps nothing"; fi
if pin_row "$TMP/pin.expected" "$TMP/after.json" >/dev/null; then ok "a stale pin file passes while only an entry after a call is wrapped"; else bad "a stale pin file is refused while only an entry after a call is wrapped"; fi
if pin_row "$TMP/pin.broken" "$TMP/unwrapped.json" >/dev/null; then bad "a malformed pin file passes"; else ok "a malformed pin file is refused"; fi
{
  sed -n 1,3p "$TMP/pin.expected"
  echo bad
  for _ in {1..2000}; do printf "export PHASE_PIN_ENTRY='x %s %s'\n" "$prog" "$prog"; done
} > "$TMP/pin.long"
if pin_form "$TMP/pin.long"; then bad "a bad line with much text behind it reads as the written form"; else ok "a bad line with much text behind it is refused"; fi

told() {
  local name=$1 check=$2 p=$TMP/left h=$TMP/left-home
  rm -rf "$p" "$h"
  mkdir -p "$p" "$h/.himmel/phase" "$h/integrity"
  cp -R "$ROOT/scripts" "$p/scripts"
  mkdir -p "$p/scripts/hooks/lib"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$HOME/args"\ncat >/dev/null\nexit 44\n' > "$h/.himmel/phase/himmel"
  chmod 755 "$h/.himmel/phase/himmel"
  cp "$INDEX" "$p/scripts/himmel/phase/$name.json.new" && mv "$p/scripts/himmel/phase/$name.json.new" "$p/scripts/himmel/phase/$name.json"
  [ -z "$check" ] || printf '%s\n' "$check" > "$p/scripts/himmel/phase/$name.checks"
  local json=$p/scripts/himmel/phase/$name.json checks=$p/scripts/himmel/phase/$name.checks program
  program=$(sum "$h/.himmel/phase/himmel")
  printf "# shellcheck shell=bash\nexport PHASE_PIN_PROGRAM=%s\nexport PHASE_PIN_WRAPPER=%s\nexport PHASE_PIN_ENTRY='%s %s %s'\n" \
    "$program" "$(sum "$p/scripts/himmel/phase-entry.sh")" "$name" "$(sum "$json")" "$(sum "$checks")" > "$p/scripts/hooks/lib/phase-pin.sh"
  printf '{"pins":{"scripts/hooks/lib/phase-pin.sh":"%s"}}\n' "$(git hash-object --no-filters "$p/scripts/hooks/lib/phase-pin.sh")" > "$h/integrity/s1.json"
  if [ -n "$check" ]; then
    printf 'PreToolUse %s %s %s %s\n' "${name#*.}" "$program" "$(sum "$json")" "$(git hash-object --no-filters "$p/scripts/hooks/$check")" > "$h/.himmel/phase/live"
    chmod 600 "$h/.himmel/phase/live"
  fi
  printf '{"session_id":"s1"}' | env HOME="$h" HIMMEL_HOOK_INTEGRITY_DIR="$h/integrity" CLAUDE_PROJECT_DIR="$p" \
    bash -p "$p/scripts/himmel/phase-entry.sh" PreToolUse "$name" 180 true > /dev/null 2>&1
  if grep -qE -- '--left-ms [0-9]+' "$h/args" 2>/dev/null; then ok "$name: the wrapper tells the program the time left"
  elif [ -s "$h/args" ]; then bad "$name: the wrapper starts the program without --left-ms"
  else bad "$name: the program was not started, so nothing shows --left-ms: $(tail -n 1 "$h/.himmel/log/fallback.log" 2>/dev/null)"
  fi
}
told shell-chain ''
told PreToolUse.block-subagent-park block-subagent-park.sh

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-chain.sh"
else
  echo "FAIL - test-go-chain.sh ($fails failure(s))"
  exit 1
fi
