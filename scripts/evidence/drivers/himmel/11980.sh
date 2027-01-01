#!/usr/bin/env bash
# evidence: a judge with no trust class routes to Opus at medium, a trust judge still routes to Opus at high (control), both judge agent files say medium, no proposed Opus-high route row is left but J0 and H7, and the docs-reviewer skill names medium.
# verify: feature
# mutate: scripts/lanes/route.mjs::judge_trust: ask.kind === 'judge' && ask.delta_class === 'trust',
set -u
work=$(mktemp -d "${TMPDIR:?}/settings.XXXXXX") || exit 2 # prim-ok: standalone evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"
# not-shown: a live dispatch reading the agent file's effort (https://code.claude.com/docs/en/sub-agents), the arm scripts (test-arm-resume-tier.sh covers the resume effort), and the next day's usage records.
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }

[ -f scripts/lanes/route.mjs ] || { echo "setup: no route.mjs"; exit 2; }
command -v node >/dev/null || { echo "setup: no node"; exit 2; }
command -v jq >/dev/null || { echo "setup: no jq"; exit 2; }

route() { node scripts/lanes/route.mjs ask --kind judge --no-lanes "$@" | jq -r '"\(.rule) \(.alias) \(.effort)"'; }
bad=0
check() {
    echo "$1: $3"
    [ "$2" = "$3" ] || { echo "  want: $2"; bad=1; }
}

check "no-PR judge" "J1 opus medium" "$(route --phase first)"
check "trust judge" "J0 opus high" "$(route --phase first --delta-class trust)"
check "judge.md effort" "effort: medium" "$(grep '^effort:' .claude/agents/judge.md)"
check "judge-ro.md effort" "effort: medium" "$(grep '^effort:' .claude/agents/judge-ro.md)"
check "live deep-class rows at high" "H7 J0" "$(jq -r '[.rows[] | select(has("today") and (if .pending.class then .today.class else .proposed.class end) == "deep" and (if .pending.effort then .today.effort else .proposed.effort end) == "high") | .id] | sort | join(" ")' scripts/lanes/routing-table.json)"
skill=marketplace/plugins/himmel-ops/skills/docs-reviewer
check "docs-reviewer" "1" "$(grep -c 'on opus at medium effort' "$skill/SKILL.md")"

if [ "$bad" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: a default still picks Opus high"
    exit 1
fi
