#!/usr/bin/env bash
# evidence: himmel-ops ships, under a new plugin version, an add-model skill that carries the migration-guide and breaking-API audit, the Claude instruction-file audit, the shared AGENTS.md and GEMINI.md audit and the skills, agents and commands audit, each with the sites and checks it names.
# verify: feature
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version": "
# not-shown: whether an onboarding follows the skill, and the vendor guides it summarises (https://platform.claude.com/docs)
set -u

cd "${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }
plugin=marketplace/plugins/himmel-ops
skill="$plugin/skills/add-model/SKILL.md"
[ -f "$skill" ] || { echo "EVIDENCE-CLAIM fails: no add-model skill"; exit 1; }

bad=""
need() {
    local label="$1" n
    shift
    for n in "$@"; do
        if grep -qF -e "$n" "$skill"; then echo "   $label: ($n)"; else echo "   $label: MISSING ($n)"; case " $bad " in *" $label "*) ;; *) bad="$bad $label" ;; esac; fi
    done
}

echo "== 0. plugin version, 0.4.292 or later"
version=$(sed -n 's/^  "version": "\([0-9.]*\)",$/\1/p' "$plugin/.claude-plugin/plugin.json")
echo "   himmel-ops (${version:-none})"
if [ -z "$version" ] || [ "$(printf '%s\n' 0.4.292 "$version" | sort -V | head -n 1)" != 0.4.292 ]; then bad=" version"; fi

echo "== 1. migration guide and breaking API audit"
need migration '### Migration guide and breaking API audit' "Read the vendor's migration guide" \
    'scripts/claude-openrouter' 'CLAUDE_CODE_EXTRA_BODY' 'scripts/verify/openrouter-host-proxy.mjs' 'scripts/verify/llm-health.mjs' \
    'scripts/verify/llm-health-budget.mjs' 'scripts/graphify/semantic-batch.mjs' '{"type": "adaptive"}' \
    'budget_tokens' 'top_k' 'tool_choice' 'max_tokens' 'Raise idle timeouts' 'Account affinity' 'provider_slugs.openrouter' 'context_window'

echo "== 2. Claude instruction files"
need claude-md '### Claude instruction files' "git ls-files '*CLAUDE.md'" 'docs/internals/claude-md-detail.md' \
    'second-brain/_CLAUDE.md'

echo "== 3. shared and non-Claude instruction files"
need agents-md '### Shared and non-Claude instruction files' 'AGENTS.md' 'GEMINI.md' 'gpt-prompting' \
    'gemini-prompting'

echo "== 4. skills, agents and commands"
need skills '### Skills, agents and commands' '.agents/skills/*/SKILL.md' '.claude/agents/*.md' \
    '.claude/commands/*.md' '<HARD-GATE>' 'scripts/lanes/route.mjs' 'reasoning_extraction' 'limits/soft.tsv'

echo "== 5. operational lessons"
need ops 'scripts/cr/critics.json' 'judge_fallback.order' 'wording-sites.json' 'scripts/models/prompt-targets' 'test-docs-dropped-terms.sh'

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
