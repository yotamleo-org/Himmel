#!/usr/bin/env bash
# evidence: the Codex README and the pr-check skill no longer carry the retired platform text.
# not-shown: the rest of each file, the Hermes script line in the pr-check skill (the scripts still exist on main, so it stays)
# mutate: scripts/evidence/drivers/himmel/12912.sh:12
set -u
self=scripts/evidence/drivers/himmel/12912.sh
if [ -z "${EV_INNER:-}" ] && [ -f "$self" ]; then EV_INNER=1 exec bash "$self"; fi

retired='Win''dows|Git Ba''sh'
bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }
hits() { grep -c -E -e "$retired" "$1" 2>/dev/null || true; }

echo "== retired platform text is gone"
skill=.agents/skills/pr-check
check codex-readme 0 "$(hits .codex/README.md)"
check pr-check-skill 0 "$(hits "$skill/SKILL.md")"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
