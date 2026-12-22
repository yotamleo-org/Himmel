#!/usr/bin/env bash
# evidence: the add-model skill carries the migration-guide and breaking-API audit, the Claude instruction-file audit, the shared AGENTS.md and GEMINI.md audit and the skills, agents and commands audit, each with the sites and checks it names.
# verify: feature
# mutate: scripts/evidence/drivers/himmel/13154.claims.sh::has() { grep -qF
# not-shown: whether an onboarding follows the skill, and the vendor guide it summarises (https://platform.claude.com/docs/en/models/opus-5-6/migration-guide)
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
helper="$repo/scripts/evidence/drivers/himmel/13154.claims.sh"
[ -f "$helper" ] || { echo "EVIDENCE-CLAIM fails: this tree has no claims check for the add-model skill"; exit 1; }
[ -f "$repo/marketplace/plugins/himmel-ops/skills/add-model/SKILL.md" ] || { echo "EVIDENCE-CLAIM fails: no add-model skill"; exit 1; }
# shellcheck source=scripts/evidence/drivers/himmel/13154.claims.sh
. "$helper" "$repo"

echo "== 1. migration guide and breaking API audit"
need migration '### Migration guide and breaking API audit' "Read the vendor's migration guide" \
    'CLAUDE_CODE_EXTRA_BODY' 'scripts/verify/openrouter-host-proxy.mjs' 'scripts/verify/llm-health-budget.mjs' \
    'scripts/graphify/semantic-batch.mjs' '{"type": "adaptive"}' 'budget_tokens' 'top_k' 'tool_choice' \
    'max_tokens' 'Raise idle timeouts' 'Account affinity' 'context_window'

echo "== 2. Claude instruction files"
need claude-md '### Claude instruction files' "git ls-files '*CLAUDE.md'" 'docs/internals/claude-md-detail.md' \
    'templates/luna-second-brain/_CLAUDE.md'

echo "== 3. shared and non-Claude instruction files"
need agents-md '### Shared and non-Claude instruction files' 'AGENTS.md' 'GEMINI.md' 'gpt-prompting' \
    'gemini-prompting'

echo "== 4. skills, agents and commands"
need skills '### Skills, agents and commands' '.agents/skills/*/SKILL.md' '.claude/agents/*.md' \
    '.claude/commands/*.md' '<HARD-GATE>' 'scripts/lanes/route.mjs' 'reasoning_extraction' 'limits/soft.tsv'

echo "== 5. operational lessons"
need ops 'scripts/cr/critics.json' 'judge_fallback.order' 'test-docs-dropped-terms.sh'

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
