#!/usr/bin/env bash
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

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
