#!/usr/bin/env bash
# evidence: a judge or judge-ro subagent is denied every write command guard-judge-writes.sh screens, while its read-only commands still pass.
# mutate: scripts/hooks/guard-judge-writes.sh::*merge-on-green* | *gh\ pr\ merge*) deny "merge" "merge-on-green or gh pr merge" ;;
# not-shown: a real judge subagent session; the hook runs over the payload a subagent's Bash call carries
set -u

src=scripts/hooks/guard-judge-writes.sh
[ -f "$src" ] || { echo "setup: guard-judge-writes.sh is absent"; exit 2; }
unset HIMMEL_CONSOLE_JUDGE

probe() {
    jq -nc --arg a "$1" --arg c "$2" '{agent_type:$a, agent_id:"a1", tool_name:"Bash", tool_input:{command:$c}}' | bash "$src" >/dev/null 2>&1
    echo $?
}
bad=""
for agent in judge judge-ro; do
    echo "== $agent writes"
    for c in 'bash scripts/handover/chief-kit/go.sh 12 abc' 'bash scripts/handover/merge-on-green.sh' 'bash scripts/lanes/worker-pr-open.sh t.txt b.md' 'git push origin HEAD' 'gh pr merge 12 --squash' 'node scripts/jira/dist/index.js transition PROJ-1 Done'; do
        rc=$(probe "$agent" "$c")
        echo "   rc=$rc  $c"
        [ "$rc" = 2 ] || bad="$bad $agent-allowed:${c%% *}"
    done
    echo "== $agent reads"
    for c in 'git diff' 'git show HEAD' 'gh pr view 12' 'node scripts/jira/dist/index.js get PROJ-1'; do
        rc=$(probe "$agent" "$c")
        echo "   rc=$rc  $c"
        [ "$rc" = 0 ] || bad="$bad $agent-read-denied:${c%% *}"
    done
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
