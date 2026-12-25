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
const head = /^(?:\[ -f [^;]*phase-entry\.sh" \] \|\| \{ [\s\S]*?exit 2; \}; )?command -p sh -c \x27exec bash -p "\$0" "\$@"\x27 "\$CLAUDE_PROJECT_DIR\/scripts\/himmel\/phase-entry\.sh" \w+ [\w-]+ \d+ \x27([\s\S]*)\x27(?: \|\| exit 2)?$/;
process.stdout.write(fs.readFileSync(process.argv[1], "utf8").replace(/"(?:[^"\\\n]|\\.)*"/g, (s) => {
  const m = JSON.parse(s).match(head);
  return m ? JSON.stringify(m[1].split("\x27\\\x27\x27").join("\x27")) : s;
}));' "$1"
}

unwrap "$ROOT/.claude/settings.json" > "$TABLE"

if gen "$TABLE" "$LIST"; then
  unwrap "$TMP/out/table.json" > "$TMP/back.json"
  if cmp -s "$TMP/back.json" "$TABLE"; then ok "without the wrappers the table is today's byte for byte"; else bad "unwrapped table differs from today's"; fi
  if cmp -s "$TMP/out/table.json" "$TABLE"; then bad "no entry was wrapped"; else ok "the listed entries are wrapped"; fi
  if node "$ROOT/scripts/hooks/wire-hook-bash.mjs" --check "$TMP/out/table.json" 2>&1 | grep -q 'already wired'; then ok "the wirer reads the wrapped table as today's"; else bad "the wirer does not read the wrapped table as today's"; fi
  if cmp -s "$TMP/out/hooks.json" "$STORED"; then ok "the stored table is what the generator makes"; else bad "the stored table is stale: run go-phase.mjs"; fi
  if diff -r -x list -x later -x chain -x 'shell-chain.*' "$TMP/out/idx" "$HERE/phase" > "$TMP/diff" 2>&1; then ok "the stored indexes are what the generator makes"; else bad "stored indexes differ: $(head -5 "$TMP/diff")"; fi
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
    | if (($wanted + $held) | index($key)) then
        ($idx[$s[0]] // null) as $i
        | if $i == null then "\($key): no index" else
            (if ($i.groups | length) != 1 then "\($key): not exactly one group" else empty end),
            ($i.groups[0]
              | (if .id != $w.id or .event != $w.e then "\($key): the index names another entry" else empty end),
                (if .matcher != $w.m then "\($key): matcher differs" else empty end),
                (if [.members[].script] != ["scripts/hooks/\($s[0]).sh"] then "\($key): checks differ: \([.members[].script] | join(" "))" else empty end),
                (.members[] | select(has("timeout_s") or .timeout_ms != ((if $s[0] == "record-subagent-state" then 1 else ([10, ([2, ($w.h.timeout / 3 | floor)] | max)] | min) end) * 1000 - 500)) | "\($key): time limit differs")),
            (if $on | not then (if $x != $w then "\($key): not listed but changed" else empty end)
             else
               (if $x.h.command == $w.h.command then "\($key): listed but not wrapped" else empty end),
               (if ($x.h.command | startswith("command -p sh -c \u0027exec bash -p \"$0\" \"$@\"\u0027 \"$CLAUDE_PROJECT_DIR/scripts/himmel/phase-entry.sh\" \($w.e) \($s[0]) \($w.h.timeout) \u0027") | not) then "\($key): the wrapper is called with other arguments" else empty end),
               (if ($x.h | del(.command)) != ($w.h | del(.command)) or $x.m != $w.m then "\($key): more than the command changed" else empty end)
             end)
          end
      else
        (if $x != $w then "\($w.id): an entry outside the list changed" else empty end)
      end ),
  ( ($wanted + $held)[] as $k | select(any($was[]; . as $r | ($r.h | script) as $s | ($s | length) == 1 and "\($r.e) \($s[0])" == $k) | not) | "\($k): listed but not in the table" ),
  ( $idx | keys[] as $k | select(any(($wanted + $held)[];endswith(" \($k)")) | not) | "\($k): an index for an entry that is not listed" )
'

indexes() {
  local f
  for f in "$1"/*.json; do [ "${f##*/}" = shell-chain.json ] || jq -c --arg n "$(basename "$f" .json)" '{($n): .}' "$f"; done | jq -cs 'add'
}
compare() { jq -r --slurpfile new "$2" --argjson idx "$(indexes "$3")" --rawfile list "$4" --rawfile later "$LATER" "$COMPARE" "$1" 2>&1; }

out=$(compare "$TABLE" "$STORED" "$HERE/phase" "$LIST")
if [ -z "$out" ]; then ok "each listed index holds today's entry, and nothing else changed"; else bad "$out"; fi

unmatched_checks() {
  local name
  while read -r _ name; do
    jq -r '.groups[].members[].script | split("/") | last' "$1/$name.json" | cmp -s - "$1/$name.checks" &&
      printf '%s.sh\n' "$name" | cmp -s - "$1/$name.checks" || echo "$name: the list of checks differs"
  done < <(grep -Ev '^[[:space:]]*(#|$)' "${2:-$TMP/both}")
}
out=$(unmatched_checks "$HERE/phase")
if [ -z "$out" ]; then ok "beside each index stand its check file names, in order"; else bad "$out"; fi
rm -rf "$TMP/i" && cp -r "$HERE/phase" "$TMP/i" && : > "$TMP/i/bus-deliver-hook.checks"
case "$(unmatched_checks "$TMP/i")" in
  *"bus-deliver-hook: the list of checks differs"*) ok "a check taken out of a list of checks is named" ;;
  *) bad "a check taken out of a list of checks is named" ;;
esac

if ! grep -Eq 'trigger-cr-on-|PostToolUseFailure|^PreToolUse' "$LIST"; then ok "the list holds no outward trigger and no check before a call"; else bad "the list holds an entry phase 1 leaves alone"; fi

red() {
  local name=$1 want=$2 got
  got=$(compare "$3" "$4" "$5" "$6")
  case "$got" in
    *"$want"*) ok "$name" ;;
    *) bad "$name: got '$got'" ;;
  esac
}
copy() { rm -rf "$TMP/i" && cp -r "$HERE/phase" "$TMP/i"; }
copy && jq '.groups[0].members = []' "$HERE/phase/detect-token-in-output.json" > "$TMP/i/detect-token-in-output.json"
red "a check taken out of an index is named" "detect-token-in-output: checks differ" "$TABLE" "$STORED" "$TMP/i" "$LIST"
copy && rm "$TMP/i/bus-deliver-hook.json"
red "a missing index is named" "bus-deliver-hook: no index" "$TABLE" "$STORED" "$TMP/i" "$LIST"
jq '.hooks.PostToolUse |= map(select(.matcher != "Read"))' "$TABLE" > "$TMP/t.json"
red "an entry taken out of the table is named" "record-read-clamp: listed but not in the table" "$TMP/t.json" "$STORED" "$HERE/phase" "$LIST"
jq '.hooks.PreToolUse[0].hooks[0].timeout = 1' "$STORED" > "$TMP/h.json"
red "a change outside the list is named" "claude:PreToolUse:0: an entry outside the list changed" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"
jq '(.hooks.PostToolUse[] | select(.matcher == "Read") | .hooks[0].timeout) = 1' "$STORED" > "$TMP/h.json"
red "a changed time limit is named" "more than the command changed" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"
copy && jq '.groups[0].members[0].timeout_ms = 1' "$HERE/phase/detect-dirty-primary.json" > "$TMP/i/detect-dirty-primary.json"
red "an index with another time limit is named" "detect-dirty-primary: time limit differs" "$TABLE" "$STORED" "$TMP/i" "$LIST"

printf 'PostToolUse no-such-check\n' > "$TMP/list"
if ! gen "$TABLE" "$TMP/list" 2> "$TMP/err" && grep -q 'listed but not in the table: PostToolUse no-such-check' "$TMP/err"; then ok "a name the table lacks is refused"; else bad "a name the table lacks is refused"; fi
{ cat "$LIST"; printf 'Stop bus-deliver-hook\n'; } > "$TMP/list"
if ! gen "$TABLE" "$TMP/list" 2> "$TMP/err" && grep -q 'listed but not in the table: Stop bus-deliver-hook' "$TMP/err"; then ok "a name listed under another event is refused"; else bad "a name listed under another event is refused"; fi

jq '.hooks.PostToolUse += [{"hooks": [{"type": "prompt", "prompt": "x"}]}]' "$TABLE" > "$TMP/t.json"
if gen "$TMP/t.json" "$LIST"; then ok "a hook without a command is left alone"; else bad "a hook without a command is left alone"; fi

if gen "$TABLE" "$LIST" && : > "$TMP/out/idx/other.json" && : > "$TMP/out/idx/other.checks" &&
  node "$HERE/go-phase.mjs" --settings "$TABLE" --registry "$REG" --list "$LIST" --index-dir "$TMP/out/idx" --hooks-out "$TMP/out/hooks.json" &&
  [ -e "$TMP/out/idx/other.json" ] && [ -e "$TMP/out/idx/other.checks" ]; then ok "regeneration removes no file"; else bad "regeneration removes no file"; fi

{ printf '# phase 1\n\n'; cat "$TMP/both"; } > "$TMP/list"
out=$(unmatched_checks "$HERE/phase" "$TMP/list")
if [ -z "$out" ]; then ok "a comment and a blank line in the list are not names"; else bad "a comment and a blank line in the list are not names: $out"; fi

sed 's/PostToolUse record-read-clamp \([0-9]*\) /PostToolUse record-read-clamp 1\1 /' "$STORED" > "$TMP/h.json"
red "a wrapper called with other arguments is named" "PostToolUse record-read-clamp: the wrapper is called with other arguments" "$TABLE" "$TMP/h.json" "$HERE/phase" "$LIST"

quoted="printf %s 'a b'"
# shellcheck disable=SC2016
line=$(GEN="$HERE/go-phase.mjs" QUOTED="$quoted" node --input-type=module -e 'const { wrap } = await import(process.env.GEN); process.stdout.write(wrap("PostToolUse", "n", 5, process.env.QUOTED))')
# shellcheck disable=SC2016
got=$(bash -c 'eval "set -- ${1#*phase-entry.sh\" }"; eval "$4"' _ "$line")
if [ "$got" = "a b" ]; then ok "a wrapped command with a quote runs as before"; else bad "a wrapped command with a quote runs as before: '$got'"; fi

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
