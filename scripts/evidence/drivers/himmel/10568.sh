#!/usr/bin/env bash
# evidence: the seam guard no longer refuses rg or a sed line range beside a scripts glob, and still refuses the same tools when they can run a program.
# verify: fix
# mutate: scripts/hooks/block-chokepoint-env-prefix.sh::elif .prog == "rg" then
set -u
# not-shown: the full suites of the guards, the other PreToolUse guards and the live permission layer (https://code.claude.com/docs/en/permissions)

command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }
command -v shfmt >/dev/null 2>&1 || { echo "setup: shfmt is absent"; exit 2; }
root=$PWD
export HIMMEL_REPO=$root
bad=""
check() {
    local want="$1" guard="$2" dir="$3" cmd="$4" rc=0
    jq -cn --arg c "$cmd" --arg d "$dir" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' |
        (cd "$dir" && env -u ENV_PREFIX_GUARD_OK -u RIPGREP_CONFIG_PATH bash "$root/scripts/hooks/$guard.sh") >/dev/null 2>&1 || rc=$?
    echo "   exit $rc (want $want): ${cmd//$dir/<here>}"
    [ "$rc" = "$want" ] || bad="$bad [$guard: ${cmd//$dir/<here>}]"
}

echo "1. seam guard: a search with rg and a line range with sed read, and run nothing"
g="block-chokepoint-env-prefix"
check 0 $g "$root" "rg -n 'read -r' scripts/handover/*.sh"
check 0 $g "$root" "grep -n 'export ' scripts/handover/*.sh | sed -n '1,20p;40,\$p'"
check 2 $g "$root" "rg --pre ./x.sh 'read -r' scripts/handover/*.sh"
check 2 $g "$root" "grep -hn 'read -r' scripts/handover/*.sh | sed e"
check 2 $g "$root" "export HIMMEL_REPO=/x; bash scripts/handover/merge-on-gree[n].sh 1"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
