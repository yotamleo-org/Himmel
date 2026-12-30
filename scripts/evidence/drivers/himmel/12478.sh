#!/usr/bin/env bash
# evidence: an Antigravity workspace session is offered the pr-check skill: the manifest gives it to Antigravity, the exclude list does not name it, and the skill says it is for Antigravity too
# verify: fix
# mutate: scripts/agents-md/skills-manifest.json::"name": "pr-check"
set -u
# not-shown: a live Antigravity session loading the skill and running it (https://antigravity.google/docs/skills)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
bad=""

echo "the manifest row for pr-check"
jq -e '.rows | map(select(.name == "pr-check" and .antigravity == true)) | length == 1' scripts/agents-md/skills-manifest.json >/dev/null 2>&1 || bad="$bad [manifest-keeps-it-from-antigravity]"
echo "the list of skills Antigravity leaves out"
jq -e '.exclude | index("pr-check") == null' .agents/skills.json >/dev/null 2>&1 || bad="$bad [still-excluded]"
echo "the description line of the skill"
dir=.agents/skills/pr-check
grep -q '^description: .*Antigravity' "$dir/SKILL.md" ||bad="$bad [skill-not-for-antigravity]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
