#!/usr/bin/env bash
# evidence: the launch brief requests a first-run wake and a separate report, and the reminder allows that report while still rejecting an invalid background id
# verify: feature
# mutate: docs/handover/chief-sections/t3-threads.md::Later runs of the same thread
# not-shown: live notification timing and recovery across a restart (https://github.com/pingdotgg/t3code/discussions/15148)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook=marketplace/plugins/himmel-ops/hooks/steer-t3-tool-calls.sh
unset T3_STEER_BYPASS
bash "$hook" <<<'{"tool_name":"mcp__t3-code__t3_thread_send","tool_input":{"threadId":"fixture","mode":"steer","message":"READY"}}' || fail "report refused"
rc=0
bash "$hook" <<<'{"tool_name":"mcp__t3-code__t3_background_wait","tool_input":{"taskIds":["placeholder"]}}' || rc=$?
[ "$rc" = 2 ] || fail "invalid wait accepted"
echo "Report allowed, invalid wait refused"
handbook=docs/handover/chief-sections/t3-threads.md
for rule in 'Always read the report' "On each wake, use \`t3_thread_list\` once" \
    'Later runs of the same thread' "Coordinators leave \`notifyOnCompletion\` off"; do
    grep -Fq "$rule" "$handbook" || fail "missing guidance: $rule"
done
lane='docs/handover/t3-lane-chief-brief-template.md'
grep -Fq 'notifyOnCompletion: true' "$lane" || fail "missing wake"
grep -Fq 't3_thread_wait' "$handbook" || fail "missing follow-up recovery"
grep -F 't3_thread_send' "$lane" | grep -F 'mode: "steer"' || fail "missing worker report"
grep -Fq 'mode: "steer"' docs/handover/t3-judge-brief-template.md || fail "missing judge report"
sed -n '/^## 3\./,/^## 4\./p' docs/internals/t3-tool-call-rules.md | grep -F 'mode: "queue"' | grep -F 'freshContext: true' || fail "missing coordinator exception"
echo "EVIDENCE-CLAIM holds"
