#!/usr/bin/env bash
# shellcheck disable=SC2016 # the backticks in the expected strings are literal markdown
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HOOKS/guard-agent-model.sh"
AGENTS="$HOOKS/../../.claude/agents"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

expect() {
    local label="$1"; shift
    if "$@"; then ok "$label"; else bad "$label"; fi
}

fm() {
    awk -v k="$2" 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit }
        index($0, k ":") == 1 { sub("^" k ":[ \t]*", ""); v = $0 } END { print v }' "$1"
}

fm_count() {
    awk -v k="$2" 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit }
        index($0, k ":") == 1 { n++ } END { print n + 0 }' "$1"
}

fm_is() { [ "$(fm "$1" "$2")" = "$3" ]; }

tools_pinned() { [ "$(fm_count "$1" tools)" = "1" ] && fm_is "$1" tools "$2"; }

guard_allows() {
    jq -cn --arg t "$1" --arg m "$2" \
        '{tool_name:"Agent",tool_input:{subagent_type:$t,model:$m,description:"d",prompt:"x"}}' \
        | bash "$GUARD" >/dev/null 2>&1
}

check_type() {
    local t="$1" tools="$2" f="$AGENTS/$1.md" model
    echo "== $t =="
    if [ ! -f "$f" ]; then bad "$t agent file exists"; return; fi
    ok "$t agent file exists"
    expect "$t name matches its file" fm_is "$f" name "$t"
    expect "$t has exactly one tools line: $tools" tools_pinned "$f" "$tools"
    model="$(fm "$f" model)"
    expect "$t frontmatter model is sonnet (it is '$model')" [ "$model" = "sonnet" ]
    expect "$t frontmatter model '$model' is inside the guard's allowed set" guard_allows "$t" "$model"
    expect "$t has a description" [ -n "$(fm "$f" description)" ]
}

check_type closure-writer 'Read, Edit'
check_type closure-critic 'Read, Bash, Write'

echo "== closure-critic effort =="
expect "closure-critic effort is high (decision 1606, both kinds)" fm_is "$AGENTS/closure-critic.md" effort high

echo "== closure-writer body =="
if [ -f "$AGENTS/closure-writer.md" ]; then
    body="$(awk 'NR == 1 { next } fm == 0 && /^---$/ { fm = 1; next } fm == 1 { print }' "$AGENTS/closure-writer.md" | tr '\n' ' ' | tr -s ' ')"
    has() { grep -qiE "$1" <<< "$body"; }
    expect "body: answers each finding where it points" has 'answer each finding where it points'
    expect "body: no split, merge, renumber or move" has 'split, merge, renumber or move no existing step, row, task or id'
    expect "body: the Fix-asks exception" has "unless the finding's own Fix asks"
    expect "body: checks every line naming a moved id" has 'check every line that names a moved id'
    expect "body: returns, per finding, the lines changed" has 'per finding, the lines changed'
else
    bad "closure-writer body: file missing"
fi

echo "== minerva Closure round recipe =="
skill="$(tr '\n' ' ' < "$HOOKS/../../marketplace/plugins/himmel-ops/skills/minerva/SKILL.md" | tr -s ' ')"
for t in closure-writer closure-critic; do
    pins="subagent_type: $t\`, \`model: $(fm "$AGENTS/$t.md" model)\`, $(fm "$AGENTS/$t.md" effort) effort"
    expect "skill names $t with its frontmatter model and effort" grep -qF "$pins" <<< "$skill"
done

echo "== quality checks in the helper bodies =="
body_of() { tr '\n' ' ' < "$AGENTS/$1.md" | tr -s ' '; }
critic="$(body_of closure-critic)"; writer="$(body_of closure-writer)"
says() { grep -qiF -- "$2" <<< "$1"; }
expect "critic: a Fix names every line it changes and every other line stating the fact" says "$critic" 'each Fix names every line it changes and every other line, in the spec or the plan, that states the same fact'
expect "critic: a Fix says how each failing row or case passes" says "$critic" 'how each failing row or case the finding names passes after it'
expect "critic: the Fix (incomplete) form" says "$critic" 'Fix (incomplete):'
expect "writer: reads the spec and the plan for what it changed" says "$writer" 'read the spec and the plan for each id, number or step you changed'
expect "writer: updates or names every other line" says "$writer" 'update, or name in your reply, every other line that states it'
expect "writer: the reply names each unchanged line that still states the fact" says "$writer" 'and each unchanged line that still states the changed fact'
expect "critic: at a closure round it reads the pack, the sealed spec and the plan only" says "$critic" 'read the pack, then search the sealed spec and plan for each changed fact, and read no other file'
expect "recipe: a named unchanged line goes back to the writer" says "$skill" 'send that line back to it before step 4'
expect "writer: NEEDS-DESIGN on a Fix (incomplete)" says "$writer" 'written `Fix (incomplete):` is not applied: stop and reply `NEEDS-DESIGN` with that finding'
expect "recipe: NEEDS-DESIGN goes to the restore before any pack" says "$skill" 'When it replies `NEEDS-DESIGN`, build no page and no pack: go to the restore in step 5'
expect "recipe: a refused seal has a way back" says "$skill" 'When a seal is refused over the return itself, that critic corrects it and you seal again'
expect "recipe: giving up takes the round before for every file" says "$skill" 'No seal of this round went through: give the round up. The scope record is gone by now, so copy the snapshots back by hand (the paragraph on sealed bytes below), for every file of the key the one round r-1 sealed'
expect "recipe: after a first seal the round is finished, not given up" says "$skill" 'A seal of this round went through: the ledger holds the round for that kind, so finish it for the other one'
expect "recipe: a critic never runs on a pack older than the file" says "$skill" 'do not dispatch that critic on the old pack'
expect "recipe: a restore rebuilds the pages" says "$skill" 'run step 4 again for each page already built'

echo "== recipe text =="
expect "recipe refuses next=signed" says "$skill" 'next=signed'
expect "recipe refuses Done or Won't Do" says "$skill" "reads the ticket as Done or Won't Do"
expect "recipe states the call target" says "$skill" 'at most 10 runner calls for one kind and at most 15 for both kinds with a page'
expect "recipe builds both packs in one call" says "$skill" "One call builds both kinds' packs"
expect "recipe dispatches both critics in one message" says "$skill" 'Dispatch both `closure-critic` helpers in one message'
expect "recipe seals in one call" says "$skill" 'Seal every return in one call'
expect "recipe runs after-check once, not per kind" says "$skill" '`closure-pack <KEY> <kind> --after-check` once'
expect "recipe says where the line budget is" says "$skill" 'CLOSURE_LINE_BUDGET'
expect "no closure round is dispatched as general-purpose" [ "${skill/Dispatch it like a writer round/}" = "$skill" ]
recipe="${skill#*\*\*Closure round recipe.\*\*}"; recipe="${recipe%%\*\*Critic-only fold route.\*\**}"
expect "the recipe section was found" [ "$recipe" != "$skill" ]
for step in ListAgents sha256 '`diff' 'cp ' queue-lock 'grep '; do
    expect "recipe has no by-hand step: $step" [ "${recipe/"$step"/}" = "$recipe" ]
done
expect "at the cap: an edit outside a writer round has a route" says "$skill" 'for an edit made outside one, or after `--after-check` removed the record, copy the sealed snapshot'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
