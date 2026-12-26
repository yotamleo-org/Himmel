#!/usr/bin/env bash
# evidence: the description check refuses a model-invoked command without a when clause and passes one that has a clause and runs past 120 characters.
# verify: feature
# mutate: scripts/lanes/skill-cost.mjs::const flat = fm.disableModelInvocation || isCodexMirror(file);
# not-shown: whether a model picks a command from its rewritten description (https://code.claude.com/docs/en/skills)
# not-shown: the pre-commit hook and the CI step that call this check (https://pre-commit.com)
set -u

cd "${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }
check="$PWD/scripts/lanes/skill-cost.mjs"
[ -f "$check" ] || { echo "EVIDENCE-CLAIM fails: no skill-cost.mjs"; exit 1; }
. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: no prim.sh"; exit 1; }
work=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; }
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/.claude/commands" || { echo "EVIDENCE-CLAIM fails: no fixture directory"; exit 1; }
cd "$work" || { echo "EVIDENCE-CLAIM fails: no fixture directory"; exit 1; }

long='Prune merged worktrees and report what was removed, what was kept and why each kept one stayed. Use when worktrees pile up after several merges.'
printf -- '---\ndescription: Prune merged worktrees.\n---\n' >.claude/commands/bare.md
printf -- '---\ndescription: %s\n---\n' "$long" >.claude/commands/tagged.md

bad=""
echo "== 1. a model-invoked command without a when clause"
out=$(node "$check" --max-desc 120 .claude/commands/bare.md 2>&1); rc=$?
echo "   exit ($rc)"
if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -qF 'no when clause'; then
    echo "   refused: no when clause"
else
    echo "   NOT refused for the missing clause"
    bad="$bad untagged"
fi

echo "== 2. a command with a clause, ${#long} characters"
node "$check" --max-desc 120 .claude/commands/tagged.md >/dev/null 2>&1; rc=$?
echo "   exit ($rc)"
if [ "$rc" -eq 0 ]; then
    echo "   passes"
else
    echo "   refused"
    bad="$bad tagged"
fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
