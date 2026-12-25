#!/usr/bin/env bash
# evidence: the main checkout check answers the same whatever options stand beside a shell's command: a write into the main checkout is refused, a harmless command passes.
# verify: fix
# mutate: scripts/hooks/block-write-into-main-checkout.sh::[-+]*) t=$t2 ;;
# not-shown: a live session that starts the hook (https://code.claude.com/docs/en/hooks)
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(TMPDIR=${HOME:?} tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
git init -q -b main "$w/primary" || exit 2
git -C "$w/primary" -c user.name=t -c user.email=t commit -q --allow-empty -m init || exit 2
git -C "$w/primary" worktree add -q -b feat/x "$w/wt" || exit 2

bad=""
run() {
    local want=$1 cmd=$2 rc=0
    jq -cn --arg c "$cmd" --arg d "$w/wt" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' |
        (cd "$w/wt" && CLAUDE_PROJECT_DIR="$w/primary" bash "$repo/scripts/hooks/block-write-into-main-checkout.sh") >/dev/null 2>&1 || rc=$?
    echo "exit $rc, want $want: ${cmd//"$w"/<repo>}"
    [ "$rc" = "$want" ] || bad="$bad [$cmd]"
}
run 2 "bash -c 'touch $w/primary/f'"
run 2 "bash -c -e 'touch $w/primary/f'"
run 2 "bash -c -- 'touch $w/primary/f'"
run 2 "bash -c -o pipefail 'touch $w/primary/f'"
run 0 "bash -c -e 'echo hi'"
run 0 "bash -c -e 'touch $w/wt/f'"
if [ -z "$bad" ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo "EVIDENCE-CLAIM fails:${bad//"$w"/<repo>}"
exit 1
