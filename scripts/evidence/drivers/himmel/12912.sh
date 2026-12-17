#!/usr/bin/env bash
# evidence: the Codex README and the pr-check skill no longer carry the retired platform text, and standing rule 18 in AGENTS.md and CLAUDE.md points at the file that holds it.
# not-shown: the rest of each file, the Hermes script line in the pr-check skill (the scripts still exist on main, so it stays), and the file-hold wording in AGENTS.md
# mutate: scripts/evidence/drivers/himmel/12912.sh:12
set -u
self=scripts/evidence/drivers/himmel/12912.sh
if [ -z "${EV_INNER:-}" ] && [ -f "$self" ]; then EV_INNER=1 exec bash "$self"; fi

retired='Win''dows|Git Ba''sh'
bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }
hits() { grep -c -E -e "$retired" "$1" 2>/dev/null || true; }

echo "== 1. retired platform text is gone"
skill=.agents/skills/pr-check
check codex-readme 0 "$(hits .codex/README.md)"
check pr-check-skill 0 "$(hits "$skill/SKILL.md")"

echo "== 2. rule 18 points at the file that holds it"
new='docs/handover/chief-sections/dispatching-workers.md'
tick="$(printf '\140')"
for f in AGENTS.md CLAUDE.md; do
    line="$(grep -F 'standing rule 18' "$f" | head -n 1)"
    case "$line" in *"$tick$new$tick"*) got=yes ;; *) got=no ;; esac
    check "$f-pointer" yes "$got"
done
grep -q 'Standing rule 18, whole' "$new" 2>/dev/null && got=yes || got=no
check rule-18-in-target yes "$got"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
