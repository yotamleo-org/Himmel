#!/usr/bin/env bash
# Promise: the Antigravity adapter asks the Go program once for its checks, an allow prints nothing, and every fault of the program starts today's chain.
set -uo pipefail
HOOKS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HOOKS/../.." && pwd)"
# shellcheck source=lib-fixture-root.sh
. "$HOOKS/lib-fixture-root.sh"
base="$(fixture_root)" || exit 1
T="$(mktemp -d "$base/agy-program.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

FX="$T/fx"
mkdir -p "$FX/scripts/hooks" "$FX/scripts/himmel/phase" "$T/home/.himmel/phase" "$T/home/.himmel/peer-bridge" "$T/home/.config/himmel/peer-bridge"
cp -R "$ROOT/scripts/lib" "$FX/scripts/"
cp -R "$HOOKS/lib" "$HOOKS/antigravity-hook-adapter.sh" "$FX/scripts/hooks/"
cp "$ROOT"/scripts/himmel/phase/agy-*.checks "$FX/scripts/himmel/phase/"
pin="$FX/scripts/hooks/lib/phase-pin.sh"
echo "export PHASE_PIN_ENTRY='shell-chain a b'" > "$pin"
printf 'k' > "$T/home/.config/himmel/peer-bridge/hmac.key"
git init -q "$FX"
cat > "$FX/scripts/hooks/run-hook-with-bash.js" <<'EOF'
const path = require('node:path');
const fs = require('node:fs');
fs.readFileSync(0);
const names = process.argv.slice(2).filter((a) => !a.startsWith('--')).map((a) => path.basename(a, '.sh'));
fs.appendFileSync(process.env.RAN, `chain ${names.join(' ')}\n`);
if (process.env.CHAIN_REFUSES) { process.stderr.write('the chain says no\n'); process.exit(92); }
process.exit(90);
EOF
cat "$FX"/scripts/himmel/phase/agy-*.checks | sort -u | while IFS= read -r check; do : > "$FX/scripts/hooks/$check"; done
program="$T/home/.himmel/phase/himmel"
# shellcheck disable=SC2016
says() { printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "asked %%s %%s\\n" "$1" "$2" >> "$RAN"\n%s\n' "$1" > "$FX/scripts/himmel/phase-entry.sh"; }

step=0
rows="$T/rows.jsonl"
ask() {
  step=$((step + 1))
  printf '{"step_index":%s,"type":"RUN_COMMAND","status":"DONE","content":"text"}\n' "$step" >> "$rows"
  : > "$T/ran"
  jq -cn --arg e "$1" --arg t "$2" --arg cwd "$FX" --arg tr "$rows" --argjson s "$step" \
    '{conversationId:"s-1",hookEventName:$e,cwd:$cwd,modelName:"m",stepIdx:$s,toolCall:{id:"c\($s)",name:$t,args:{CommandLine:"ls",Path:"README.md"}},transcriptPath:$tr,workspacePaths:[$cwd]}' > "$T/in"
  env -u GIT_DIR -u HIMMEL_CONSOLE -u HIMMEL_SESSION_CLASS HOME="$T/home" T3CODE_HOME="$T/t3" HIMMEL_ANTIGRAVITY_PROJECT_DIR="$FX" RAN="$T/ran" \
    bash "$FX/scripts/hooks/antigravity-hook-adapter.sh" --event "$1" < "$T/in" > "$T/out" 2> "$T/err"
  RC=$?
  BYTES="$(wc -c < "$T/out" | tr -d ' ')"
  OUT="$(cat "$T/out")"
  RAN="$(tr '\n' ';' < "$T/ran")"
}
expect() {
  if [ "$RC" = 0 ] && [ "$OUT" = "$2" ] && { [ -n "$2" ] || [ "$BYTES" = 0 ]; } && [ "$RAN" = "$3" ]; then ok "$1"
  else bad "$1 (rc=$RC out=[$OUT] bytes=$BYTES ran=[$RAN] err=$(head -c 300 "$T/err"))"; fi
}
chain() { printf 'chain %s;' "$(sed 's/\.sh$//' "$FX/scripts/himmel/phase/$1.checks" | tr '\n' ' ' | sed 's/ $//')"; }
rows_today="chain peer-taint-mark;chain detect-token-in-output;"
after_today="chain phi-read-mark;$rows_today"

says 'exit 90'
ask PreToolUse run_command
expect "no program is placed: today's chains run" "" "$rows_today$(chain agy-shell)"
: > "$program"
ask PreToolUse run_command
expect "the placed program does not know the lists of Antigravity yet: today's chains run" "" "$rows_today$(chain agy-shell)"
for f in "$FX"/scripts/himmel/phase/agy-*.checks; do f="${f##*/}"; echo "export PHASE_PIN_ENTRY='${f%.checks} a b'" >> "$pin"; done
if [ "$(id -u)" = 0 ]; then echo "skip a pin file that cannot be read: root reads every file"; else
  chmod 000 "$pin"
  ask PreToolUse run_command
  expect "a pin file that cannot be read: today's chains run" "" "$rows_today$(chain agy-shell)"
  chmod 644 "$pin"
fi
ask PreToolUse run_command
expect "a command: one question for the new rows, one for the checks, and not one byte is printed" "" "asked PostToolUse agy-rows;asked PreToolUse agy-shell;"
ask PreToolUse read_file
expect "a file read: the program answers" "" "asked PostToolUse agy-rows;asked PreToolUse agy-read;"
ask PostToolUse run_command
expect "after a command: one question for all three checks" "{}" "asked PostToolUse agy-after;"
ask PostToolUse edit_file
expect "after an edit: the one check of today runs" "{}" "chain phi-read-mark;"
# shellcheck disable=SC2016
says 'case "$1" in PreToolUse) echo "why not" >&2; exit 2 ;; esac; exit 90'
ask PreToolUse run_command
expect "a refusal of the program reaches Antigravity with its reason" '{"decision":"deny","reason":"why not"}' "asked PostToolUse agy-rows;asked PreToolUse agy-shell;"
for answer in 'exit 0' 'exit 1' 'exit 127'; do
  says "$answer"
  ask PreToolUse read_file
  expect "the starter ends with '$answer' before a call: today's checks run" "" "asked PostToolUse agy-rows;${rows_today}asked PreToolUse agy-read;$(chain agy-read)"
done
export CHAIN_REFUSES=1
ask PreToolUse read_file
unset CHAIN_REFUSES
case "$OUT" in
  '{"decision":"deny","reason":"the chain says no'*) ok "after a fault of the program the refusal of today's chain counts" ;;
  *) bad "after a fault of the program the refusal of today's chain counts (out=[$OUT])" ;;
esac
says 'echo word; exit 90'
ask PostToolUse run_command
expect "after a call the program has something to say: today's checks run" "{}" "asked PostToolUse agy-after;$after_today"
for answer in 'exit 75' 'exit 0'; do
  says "$answer"
  ask PostToolUse run_command
  expect "after a call the starter ends with '$answer': today's checks run" "{}" "asked PostToolUse agy-after;$after_today"
done
says 'exit 90'
echo one.sh >> "$FX/scripts/himmel/phase/agy-read.checks"
ask PreToolUse read_file
case "$RAN" in
  *"asked PreToolUse"*) bad "a list that differs from the adapter's: the program is asked ($RAN)" ;;
  *"chain block-antigravity-read-fence block-read-secrets peer-taint-gate;") ok "a list that differs from the adapter's: today's chain runs" ;;
  *) bad "a list that differs from the adapter's ($RAN)" ;;
esac

[ "$fails" = 0 ] || { echo "FAIL - $fails failure(s)"; exit 1; }
echo "PASS - test-antigravity-asks-program.sh"
