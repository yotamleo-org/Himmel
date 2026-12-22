#!/usr/bin/env bash
# evidence: AGENTS.md states the ROUTE and REASON launch rule without Claude slash syntax, gpt-prompting asks for a result-first report with its proof and a stop condition, and gemini-prompting drops the stale Hydrogen guard note, the dead line number and the retired Flash link while every Gemini claim it adds has a wording-sites row.
# verify: fix
# mutate: scripts/models/wording-sites.json::"id": "gemini4-prompt-design-malformed-call"
# not-shown: a live Codex or Antigravity thread reading these files, the subtree AGENTS.md pointers (unchanged), GEMINI.md (unchanged), and whether the vendor guidance itself is right (https://aistudio.google.com/docs/prompting-strategies)
set -u

bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }
has() { grep -q -F -e "$2" "$1" 2>/dev/null && echo yes || echo no; }

command -v jq >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: jq is missing"; exit 1; }

agents=AGENTS.md
cdir="scripts/codex/profile-skills"
gpt="$cdir/skills/gpt-prompting/SKILL.md"
gdir="scripts/t3/agy-skills/skills"
gdir="$gdir/gemini-prompting"
gskill="$gdir/SKILL.md"
g4="$gdir/references/gemini-4.md"
img="$gdir/references/antigravity-image-generator.md"
sites="scripts/models/wording-sites.json"
models=scripts/models/supported-models.json
tick='`'

echo "== 1. shared AGENTS.md"
check route-line yes "$(has "$agents" "${tick}ROUTE: <kind>${tick}")"
check reason-line yes "$(has "$agents" "${tick}REASON: <why>${tick}")"
check no-slash-pr-check no "$(has "$agents" "${tick}/pr-check${tick}")"
check local-tests-preapproved yes "$(has "$agents" "tests and read-only checks needs no approval")"

echo "== 2. gpt-prompting"
check no-short-output no "$(has "$gpt" "short structured output")"
check stop-condition yes "$(has "$gpt" "${tick}Done when: ...${tick}")"
check standalone-answer yes "$(has "$gpt" "stands on")"

echo "== 3. gemini-prompting"
check no-hydrogen-leaf-note no "$(has "$img" "Hydrogen at ${tick}low${tick}")"
check branch-guard-note yes "$(has "$img" "${tick}Workspace: branch${tick}")"
check no-dead-line-number no "$(has "$g4" "antigravity-profiles.sh:780")"
check no-retired-flash-link no "$(has "$g4" "gemini-3-8-flash-prompting-guide")"
check output-budget yes "$(has "$g4" "share one output budget")"
check malformed-call yes "$(has "$g4" "MALFORMED_FUNCTION_CALL")"
check no-cot-ask yes "$(has "$gskill" "Do not ask for step-by-step reasoning")"

echo "== 4. wording-sites rows for the Gemini claims"
for id in gemini4-prompt-design-output-budget gemini4-prompt-design-malformed-call \
    gemini4-prompt-design-helium-vendor gemini4-prompt-design-helium-minimal gemini-skill-already-thinks; do
    n="$(jq --arg id "$id" '[.sites[] | select(.id == $id) | select([.file, .anchor] | all(type == "string" and length > 0))] | length' "$sites" 2>/dev/null)"
    check "row-$id" 1 "${n:-0}"
done
miss=0
while IFS="$(printf '\t')" read -r file anchor; do
    [ -n "$file" ] || continue
    [ -n "$anchor" ] || { miss=$((miss + 1)); continue; }
    grep -q -F -e "$anchor" "$file" 2>/dev/null || miss=$((miss + 1))
done <<EOF
$(jq -r '.sites[] | select((.file // "") | test("gemini-prompting/")) | [.file, .anchor // ""] | @tsv' "$sites" 2>/dev/null)
EOF
check gemini-anchors-missing 0 "$miss"

echo "== 5. model ids the Gemini guide names are current"
stale=""
seen=0
for id in $(grep -o -E "${tick}gemini-[a-z0-9.-]+${tick}" "$g4" | tr -d "$tick" | sort -u); do
    seen=$((seen + 1))
    st="$(jq -r --arg id "$id" '[.models[] | select(.id == $id) | .status][0] // "absent"' "$models")"
    [ "$st" = current ] || stale="$stale $id=$st"
done
[ "$seen" -gt 0 ] || stale=" none-found"
check gemini-ids-current "" "$stale"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
