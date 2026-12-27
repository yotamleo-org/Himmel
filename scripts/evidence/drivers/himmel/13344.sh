#!/usr/bin/env bash
# evidence: every brief writer is led to the family guide (dispatch section, lane chief template, AGENTS.md, brief drafter), the page has a note per current Claude model, and the GPT guide covers every routed GPT model with the UI checks kept in their own reference; the Gemini length note has its wording-sites row.
# verify: fix
# mutate: scripts/models/wording-sites.json::"id": "gemini4-prompt-design-carbon-length"
# not-shown: that a live thread reads the guide, and whether the vendor guidance itself is right (https://developers.openai.com/api/docs/guides/prompt-guidance)
set -u

bad=""
need() { if grep -q -F -e "$2" "$1" 2>/dev/null; then echo "   $3: yes"; else echo "   $3: no"; bad="$bad $3"; fi; }

gpt="scripts/codex/profile-skills/skills/gpt-prompting"
doc="docs"
hand="$doc/handover"
page="prompting-by-family.md"
need "$hand/chief-sections/dispatching-workers.md" "$page" dispatch-pointer
need "$hand/t3-lane-chief-brief-template.md" "$page" lane-chief-pointer
need AGENTS.md "$page" agents-pointer
need .claude/agents/brief-drafter.md "$page" drafter-pointer
index="$doc/internals/$page"
need "$index" '### Claude models' claude-section
for model in 'Opus 5.6' 'Sonnet 5.6' 'Haiku 5.5' 'Fable 5.2'; do
    need "$index" "| $model |" "claude-${model%% *}"
done
linked() {
    link="$(perl -0pe 's/<!--.*?-->//gs' "$index" 2>/dev/null | grep -o -E "\]\([^)]*$1\)" | head -n 1)"
    link="${link#??}"
    if [ -n "$link" ] && [ -f "$doc/internals/${link%?}" ]; then echo "   $2: yes"; else echo "   $2: no"; bad="$bad $2"; fi
}
gem="gemini-prompting"
linked "gpt-prompting/SKILL.md" gpt-guide
linked "references/gpt-models.md" gpt-models
linked "$gem/SKILL.md" gem-guide
linked "references/gemini-4.md" gem-models
sites="scripts/models/wording-sites.json"
need "$sites" '"gemini4-prompt-design-carbon-length"' length-row
need "scripts/t3/agy-skills/skills/$gem/references/gemini-4.md" 'Carbon does not follow length targets.' length-note
need "$gpt/SKILL.md" 'references/gpt-models.md' skill-links-models
need "$gpt/SKILL.md" 'references/ui-checks.md' skill-links-ui
need "$gpt/references/ui-checks.md" 'Contrast and accessibility' ui-checks
for id in 6.3-astra 6.2-astra 6.2-sol 6.1-terra 6-luna; do
    need "$gpt/references/gpt-models.md" "-$id\`" "model-$id"
done

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
