#!/usr/bin/env bash
# scripts/himmel/test-go-phase.sh - a phase changes only its listed entries, and their indexes hold the same checks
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

TABLE="$TMP/today.json"
REG="$ROOT/scripts/guardrails/guards.json"
LIST="$HERE/phase/list"
LATER="$HERE/phase/later"
cat "$LIST" "$LATER" > "$TMP/both"
STORED="$HERE/fixtures/go-phase/hooks.expected.json"

gen() {
  rm -rf "$TMP/out" && mkdir -p "$TMP/out" &&
    node "$HERE/go-phase.mjs" --settings "$1" --registry "$REG" --list "$2" --index-dir "$TMP/out/idx" --hooks-out "$TMP/out/hooks.json" --table-out "$TMP/out/table.json"
}

unwrap() {
  # shellcheck disable=SC2016
  node -e '
const fs = require("fs");
const head = /^(?:\[ -f [^;]*phase-entry\.sh" \] \|\| \{ [\s\S]*?exit 2; \}; )?(?:HIMMEL_ENTRY_VERDICT=1 )?command -p sh -c \x27[^\x27]*\x27 "\$CLAUDE_PROJECT_DIR\/scripts\/himmel\/phase-entry\.sh" \w+ ([\w.-]+) (\d+) \x27([\s\S]*)\x27(?:; c=\$\?;[^\x27]*; exit 2| \|\| exit 2)?$/;
process.stdout.write(fs.readFileSync(process.argv[1], "utf8").replace(/("(?:[^"\\\n]|\\.)*")(?:(,\s*"timeout": )(\d+))?/g, (all, s, key, t) => {
  const m = JSON.parse(s).match(head);
  if (!m) return all;
  return JSON.stringify(m[3].split("\x27\\\x27\x27").join("\x27")) + (key ? key + (m[1].includes(".") || ["shell-chain", "read-checks"].includes(m[1]) ? m[2] : t) : "");
}));' "$1"
}

unwrap "$ROOT/.claude/settings.json" > "$TABLE"

if gen "$TABLE" "$LIST"; then
  unwrap "$TMP/out/table.json" > "$TMP/back.json"
  if cmp -s "$TMP/back.json" "$TABLE"; then ok "without the wrappers the table is today's byte for byte"; else bad "unwrapped table differs from today's"; fi
  if cmp -s "$TMP/out/table.json" "$TABLE"; then bad "no entry was wrapped"; else ok "the listed entries are wrapped"; fi
  if said="$(node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/out/table.json" 2>&1)" && grep -q 'already wired' <<< "$said"; then ok "the wirer reads the wrapped table as today's"; else bad "the wirer does not read the wrapped table as today's"; fi
  if cmp -s "$TMP/out/hooks.json" "$STORED"; then ok "the stored table is what the generator makes"; else bad "the stored table is stale: run go-phase.mjs"; fi
  if diff -r -x list -x later -x live -x speaks-once -x chain -x plugin -x codex -x 'shell-chain.*' -x 'read-checks.*' -x 'himmel-ops-*' -x 'codex-*' "$TMP/out/idx" "$HERE/phase" > "$TMP/diff" 2>&1; then ok "the stored indexes are what the generator makes"; else bad "stored indexes differ: $(head -5 "$TMP/diff")"; fi
else
  bad "the generator failed on the project table"
fi

if gen "$TABLE" "$LIST" && cp "$TMP/out/table.json" "$TMP/switched.json" && gen "$TMP/switched.json" "$LIST" 2>"$TMP/err" && cmp -s "$TMP/out/table.json" "$TMP/switched.json"; then ok "a table already wrapped gives the same table"; else bad "a table already wrapped gives the same table: $(grep -m1 go-phase: "$TMP/err")"; fi

# shellcheck disable=SC2016
COMPARE='
def rows($t): [ $t.hooks | to_entries[] | .key as $e | [ .value[] | .matcher as $m | .hooks[] | {m: $m, h: .} ] | to_entries[] | .value + {id: "claude:\($e):\(.key)", e: $e} ];
def script: (.command | split("; else ")[0] | [scan("\"\\$CLAUDE_PROJECT_DIR/scripts/hooks/([^\"]+)\\.sh\"") | .[0]] | map(select(. != "run-hook-with-bash")));
$idx as $idx | rows(.) as $was | rows($new[0]) as $now | ($list | split("\n") | map(select(length > 0 and (startswith("#") | not)))) as $wanted
| ($later | split("\n") | map(select(length > 0 and (startswith("#") | not)))) as $held
| (if ($was | length) != ($now | length) then "the number of entries differs" else empty end),
  ( range($was | length) as $n | $was[$n] as $w | $now[$n] as $x
    | ($w.h | script) as $s
    | (if ($s | length) == 1 then "\($w.e) \($s[0])" else "" end) as $key
    | ($wanted | index($key) != null) as $on
    | ($w.e == "PreToolUse" or $w.e == "PermissionRequest") as $before
    | (if $before then "\($w.e).\($s[0])" else $s[0] end) as $file
    | ((($w.h.timeout // 0) / 3) | floor) as $third
    | (if $s[0] == "record-subagent-state" then 1 elif $before then ([1, ([5, $third] | min)] | max) else ([10, ([2, $third] | max)] | min) end) as $share
    | if (($wanted + $held) | index($key)) then
        ($idx[$file] // null) as $i
        | if $i == null then "\($key): no index" else
            (if ($i.groups | length) != 1 then "\($key): not exactly one group" else empty end),
            ($i.groups[0]
              | (if .id != $w.id or .event != $w.e then "\($key): the index names another entry" else empty end),
                (if .matcher != $w.m then "\($key): matcher differs" else empty end),
                (if [.members[].script] != ["scripts/hooks/\($s[0]).sh"] then "\($key): checks differ: \([.members[].script] | join(" "))" else empty end),
                (.members[] | select(has("timeout_s") or .timeout_ms != ($share * 1000 - 500)) | "\($key): time limit differs")),
            (if $on | not then (if $x != $w then "\($key): not listed but changed" else empty end)
             else
               (if $x.h.command == $w.h.command then "\($key): listed but not wrapped" else empty end),
               (($x.h.command | if $before then (split("exit 2; }; ") | last) else . end) as $call
                | if ($call | startswith(if $before then "HIMMEL_ENTRY_VERDICT=1 command -p sh -c \u0027b=$(" else "command -p sh -c \u0027exec bash -p " end) | not) or ($call | contains((if $before then "; exec \"$b\"" else "\u0027exec bash" end) + " -p \"$0\" \"$@\"\u0027 \"$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh\" \($w.e) \($file) \($w.h.timeout) \u0027") | not) or ($before and (($x.h.command | endswith("esac; exit 2") and contains("; c=$?; case $c in 90) exit 0 ;; 2) ;; ")) | not)) then "\($key): the wrapper is called with other arguments" else empty end),
               (if $before and $x.h.timeout != $w.h.timeout + $share + 2 then "\($key): the declared time differs" else empty end),
               (if ($x.h | del(.command) | if $before then del(.timeout) else . end) != ($w.h | del(.command) | if $before then del(.timeout) else . end) or $x.m != $w.m then "\($key): more than the command changed" else empty end)
             end)
          end
      else
        (if $x != $w then "\($w.id): an entry outside the list changed" else empty end)
      end ),
  ( ($wanted + $held)[] as $k | select(any($was[]; . as $r | ($r.h | script) as $s | ($s | length) == 1 and "\($r.e) \($s[0])" == $k) | not) | "\($k): listed but not in the table" ),
  ( $idx | keys[] as $k | select(any(($wanted + $held)[]; split(" ") as [$e, $n] | (if $e == "PreToolUse" or $e == "PermissionRequest" then "\($e).\($n)" else $n end) == $k) | not) | "\($k): an index for an entry that is not listed" )
'

indexes() {
  local f
  for f in "$1"/*.json; do case "${f##*/}" in shell-chain.json|read-checks.json|himmel-ops-*|codex-*) continue ;; esac; jq -c --arg n "$(basename "$f" .json)" '{($n): .}' "$f"; done | jq -cs 'add'
}
compare() { jq -r --slurpfile new "$2" --argjson idx "$(indexes "$3")" --rawfile list "$4" --rawfile later "$LATER" "$COMPARE" "$1" 2>&1; }
red() {
  local name=$1 want=$2 got
  got=$(compare "$3" "$4" "$5" "$6")
  case "$got" in
    *"$want"*) ok "$name" ;;
    *) bad "$name: got '$got'" ;;
  esac
}

out=$(compare "$TABLE" "$STORED" "$HERE/phase" "$LIST")
if [ -z "$out" ]; then ok "each listed index holds today's entry, and nothing else changed"; else bad "$out"; fi

unmatched_checks() {
  local event name file
  while read -r event name; do
    case "$event" in PreToolUse | PermissionRequest) file="$event.$name" ;; *) file=$name ;; esac
    jq -r '.groups[].members[].script | split("/") | last' "$1/$file.json" | cmp -s - "$1/$file.checks" &&
      printf '%s.sh\n' "$name" | cmp -s - "$1/$file.checks" || echo "$name: the list of checks differs"
  done < <(grep -Ev '^[[:space:]]*(#|$)' "${2:-$TMP/both}")
}
out=$(unmatched_checks "$HERE/phase")
if [ -z "$out" ]; then ok "beside each index stand its check file names, in order"; else bad "$out"; fi
rm -rf "$TMP/i" && cp -R "$HERE/phase" "$TMP/i" && : > "$TMP/i/detect-token-in-output.checks"
case "$(unmatched_checks "$TMP/i")" in
  *"detect-token-in-output: the list of checks differs"*) ok "a check taken out of a list of checks is named" ;;
  *) bad "a check taken out of a list of checks is named" ;;
esac

PLUGIN="$ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json"
from_plugin() { rm -rf "$TMP/p" && node "$HERE/go-phase.mjs" --registry "$REG" --plugin "$1" --index-dir "$TMP/p" --with-chain --hooks-out "$TMP/p.json" 2> "$TMP/p.err"; }
mkdir "$TMP/stored" && cp "$HERE"/phase/himmel-ops-* "$TMP/stored/"
if from_plugin "$PLUGIN" && diff -r -x '[!h]*' "$TMP/stored" "$TMP/p" > "$TMP/diff" 2>&1; then ok "the stored indexes of the plugin are what the generator makes"; else bad "the stored indexes of the plugin are stale: $(head -3 "$TMP/p.err" "$TMP/diff")"; fi
if diff -r "$TMP/stored" "$ROOT/marketplace/plugins/himmel-ops/hooks/phase" > "$TMP/diff" 2>&1; then ok "the plugin carries the same indexes"; else bad "the plugin's own indexes differ; run go-phase.mjs --with-chain --plugin-dir marketplace/plugins/himmel-ops/hooks/phase: $(head -3 "$TMP/diff")"; fi
if [ "$(jq -r '.groups[].members[] | select(.go_only) | .script' "$TMP"/stored/*.json | xargs -n 1 basename | xargs)" = "phi-read-mark.sh block-agent-native-egress.sh peer-taint-gate.sh" ]; then ok "a check that today's command takes from the plugin never starts the project's file"; else bad "a check of the plugin may start the project's file"; fi
plugin_refused() {
  sed "$2" "$PLUGIN" > "$TMP/plugin.json"
  if cmp -s "$TMP/plugin.json" "$PLUGIN"; then bad "$1: the case changed nothing"
  elif from_plugin "$TMP/plugin.json"; then bad "$1: accepted"
  else ok "$1: refused"; fi
}
plugin_refused "a plugin entry that names another event" 's/ask-program.sh\\" PreToolUse /ask-program.sh\\" PostToolUse /'
plugin_refused "a plugin entry that is not on the list" 's/ himmel-ops-before 400 / himmel-ops-other 400 /'
plugin_refused "a check taken out of today's command in the plugin" 's/block-infra-destroy/block-nothing/g'

CODEX="$ROOT/.codex/hook-chains.conf"
from_codex() { rm -rf "$TMP/p" && node "$HERE/go-phase.mjs" --registry "$REG" --codex "$1" --index-dir "$TMP/p" --with-chain --hooks-out "$TMP/p.json" 2> "$TMP/p.err"; }
stale=""
from_codex "$CODEX" || stale=" $(head -3 "$TMP/p.err")"
for f in codex-before.json codex-before.checks codex-after.json codex-after.checks; do cmp -s "$HERE/phase/$f" "$TMP/p/$f" || stale="$stale $f"; done
if [ -z "$stale" ]; then ok "the stored indexes of Codex are what the generator makes"; else bad "stored indexes of Codex are stale:$stale"; fi
{ cat "$CODEX"; echo 'after 15 Bash: mcp-policy.sh'; } > "$TMP/codex.conf"
if from_codex "$TMP/codex.conf"; then bad "a line of Codex for some tools only: accepted"; else ok "a line of Codex for some tools only: refused"; fi

if ! grep -Eq 'trigger-cr-on-|PostToolUseFailure' "$LIST"; then ok "the list holds no outward trigger"; else bad "the list holds an entry that sends outward"; fi

gen "$TABLE" "$LIST" && node "$HERE/go-phase.mjs" --settings "$TMP/out/table.json" --registry "$REG" --list "$LIST" --index-dir "$TMP/all/idx" --hooks-out "$TMP/all/hooks.json" --with-chain
# shellcheck disable=SC2016
foreign() {
  jq -r '.hooks | to_entries[] | .key as $e | .value[].hooks[] | (.command // "") | select(contains("phase-entry.sh\" ")) | capture("phase-entry\\.sh\" [A-Za-z]+ (?<n>[A-Za-z0-9._-]+) ").n as $n
    | select(($e == "PostToolUse" or ($e == "PreToolUse" and ($n | IN("shell-chain", "read-checks"))) or (($e == "PreToolUse" or $e == "PermissionRequest") and ($n | startswith($e + ".")))) | not) | "\($e) \($n)"' "$1"
}
if [ -s "$TMP/all/hooks.json" ] && [ -z "$(foreign "$TMP/all/hooks.json")" ]; then ok "every wrapped entry is the chain, a single check before a call or an entry after a call"; else bad "a wrapped entry on another event: $(foreign "$TMP/all/hooks.json")"; fi
jq '.hooks.Stop = [{"hooks": [(.hooks.PostToolUse[] | select(.matcher == "Bash|Read") | .hooks[0])]}]' "$STORED" > "$TMP/h.json"
if [ "$(foreign "$TMP/h.json")" = "Stop detect-token-in-output" ]; then ok "a wrapped entry on another event is named"; else bad "a wrapped entry on another event is not named"; fi

single='.hooks.PermissionRequest[] | select(.hooks[0].command | contains("phase-entry.sh")) | .hooks[0]'
jq "($single | .timeout) |= . + 1" "$STORED" > "$TMP/h.json"
red "a single check with another declared time is named" "the declared time differs" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"
if ! cmp -s "$TMP/h.json" "$STORED" && ! node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/h.json" >/dev/null 2>&1; then ok "the wirer refuses a single check with another declared time"; else bad "the wirer accepts a single check with another declared time"; fi

LIVE_LIST="$HERE/phase/live"
if [ -f "$LIVE_LIST" ] && [ -z "$(comm -23 <(sort "$LIVE_LIST") <(grep -Ev '^[[:space:]]*(#|$)' "$LIST" | sort))" ] && LC_ALL=C sort -c "$LIVE_LIST"; then ok "every line of the live list names a wrapped entry, sorted"; else bad "the live list names an entry that is not wrapped, or is not sorted"; fi
prog=$(printf '1%.0s' {1..64})
sum() { node -e 'process.stdout.write(require("node:crypto").createHash("sha256").update(require("node:fs").readFileSync(process.argv[1])).digest("hex"))' "$1"; }
printf 'PermissionRequest permission-allow-gate-shapes\nPreToolUse mcp-policy\n' > "$TMP/live"
for pair in "PermissionRequest permission-allow-gate-shapes PermissionRequest.permission-allow-gate-shapes" "PreToolUse mcp-policy PreToolUse.mcp-policy"; do
  read -r event name file <<<"$pair"
  printf '%s %s %s %s %s\n' "$event" "$name" "$prog" "$(sum "$HERE/phase/$file.json")" "$(git hash-object --no-filters "$ROOT/scripts/hooks/$name.sh")"
done > "$TMP/live.want"
if node "$HERE/go-phase.mjs" --settings "$TABLE" --registry "$REG" --list "$LIST" --index-dir "$TMP/all/idx2" --hooks-out "$TMP/all/hooks2.json" --live "$TMP/live" --live-out "$TMP/live.out" --program-sha256 "$prog" && cmp -s "$TMP/live.out" "$TMP/live.want"; then ok "the placed live list carries the program, the index and the check's blob"; else bad "the placed live list differs"; fi

copy() { rm -rf "$TMP/i" && cp -R "$HERE/phase" "$TMP/i"; }
copy && jq '.groups[0].members = []' "$HERE/phase/detect-token-in-output.json" > "$TMP/i/detect-token-in-output.json"
red "a check taken out of an index is named" "detect-token-in-output: checks differ" "$TABLE" "$STORED" "$TMP/i" "$LIST"
copy && rm "$TMP/i/detect-token-in-output.json"
red "a missing index is named" "detect-token-in-output: no index" "$TABLE" "$STORED" "$TMP/i" "$LIST"
jq '.hooks.PostToolUse |= map(select(.matcher != "Bash|Read"))' "$TABLE" > "$TMP/t.json"
red "an entry taken out of the table is named" "detect-token-in-output: listed but not in the table" "$TMP/t.json" "$STORED" "$HERE/phase" "$LIST"
jq '.hooks.PreToolUse[0].hooks[0].timeout = 1' "$STORED" > "$TMP/h.json"
red "a change outside the list is named" "claude:PreToolUse:0: an entry outside the list changed" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"
jq '(.hooks.PostToolUse[] | select(.matcher == "Bash|Read") | .hooks[0].timeout) = 1' "$STORED" > "$TMP/h.json"
red "a changed time limit is named" "more than the command changed" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"
copy && jq '.groups[0].members[0].timeout_ms = 1' "$HERE/phase/detect-token-in-output.json" > "$TMP/i/detect-token-in-output.json"
red "an index with another time limit is named" "detect-token-in-output: time limit differs" "$TABLE" "$STORED" "$TMP/i" "$LIST"

printf 'PostToolUse no-such-check\n' > "$TMP/list"
if ! gen "$TABLE" "$TMP/list" 2> "$TMP/err" && grep -q 'listed but not in the table: PostToolUse no-such-check' "$TMP/err"; then ok "a name the table lacks is refused"; else bad "a name the table lacks is refused"; fi
{ cat "$LIST"; printf 'Stop detect-token-in-output\n'; } > "$TMP/list"
if ! gen "$TABLE" "$TMP/list" 2> "$TMP/err" && grep -q 'listed but not in the table: Stop detect-token-in-output' "$TMP/err"; then ok "a name listed under another event is refused"; else bad "a name listed under another event is refused"; fi

jq '.hooks.PostToolUse += [{"hooks": [{"type": "prompt", "prompt": "x"}]}]' "$TABLE" > "$TMP/t.json"
if gen "$TMP/t.json" "$LIST"; then ok "a hook without a command is left alone"; else bad "a hook without a command is left alone"; fi

if gen "$TABLE" "$LIST" && : > "$TMP/out/idx/other.json" && : > "$TMP/out/idx/other.checks" &&
  node "$HERE/go-phase.mjs" --settings "$TABLE" --registry "$REG" --list "$LIST" --index-dir "$TMP/out/idx" --hooks-out "$TMP/out/hooks.json" &&
  [ -e "$TMP/out/idx/other.json" ] && [ -e "$TMP/out/idx/other.checks" ]; then ok "regeneration removes no file"; else bad "regeneration removes no file"; fi

{ printf '# phase 1\n\n'; cat "$TMP/both"; } > "$TMP/list"
out=$(unmatched_checks "$HERE/phase" "$TMP/list")
if [ -z "$out" ]; then ok "a comment and a blank line in the list are not names"; else bad "a comment and a blank line in the list are not names: $out"; fi

sed 's/PostToolUse detect-token-in-output \([0-9]*\) /PostToolUse detect-token-in-output 1\1 /' "$STORED" > "$TMP/h.json"
red "a wrapper called with other arguments is named" "PostToolUse detect-token-in-output: the wrapper is called with other arguments" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"

quoted="printf %s 'a b'"
# shellcheck disable=SC2016
line=$(GEN="$HERE/go-phase.mjs" QUOTED="$quoted" node --input-type=module -e 'const { wrap } = await import(process.env.GEN); process.stdout.write(wrap("PostToolUse", "n", 5, process.env.QUOTED))')
# shellcheck disable=SC2016
got=$(bash -c 'eval "set -- ${1#*phase-entry.sh\" }"; eval "$4"' _ "$line")
if [ "$got" = "a b" ]; then ok "a wrapped command with a quote runs as before"; else bad "a wrapped command with a quote runs as before: '$got'"; fi

# shellcheck disable=SC2016
added=$(GEN="$HERE/go-phase.mjs" node --input-type=module -e 'const { wrap } = await import(process.env.GEN); const { readFileSync } = await import("node:fs"); const lines = readFileSync(process.argv[1], "utf8").trim().split("\n"); process.stdout.write(String(Math.max(...lines.map((l) => wrap(...l.split(" "), 30, "").length))))' "$LIVE_LIST" 2>/dev/null)
if [ ! -s "$LIVE_LIST" ] || [ "${added:-999}" -le 134 ]; then ok "a live entry's line is at most 134 characters longer than today's"; else bad "a live entry's line is ${added:-?} characters longer than today's, more than 134: a way out near the cut of a very long message gets lost"; fi

mkdir -p "$TMP/proj/scripts/himmel"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'case :$SHELLOPTS: in *:posix:*) exit 9 ;; esac' 'read -r x < <(echo bash)' 'echo "$x"' > "$TMP/proj/scripts/himmel/phase-entry.sh"
outer=$(command -v dash || command -v sh)
got=$(CLAUDE_PROJECT_DIR="$TMP/proj" "$outer" -c "$line" 2>&1)
if [ "$got" = "bash" ]; then ok "the wrapper runs under bash from any shell that reads the entry"; else bad "the wrapper does not run under bash: '$got'"; fi

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-go-phase.sh"
else
  echo "FAIL - test-go-phase.sh ($fails failure(s))"
  exit 1
fi
