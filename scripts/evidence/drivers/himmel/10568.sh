#!/usr/bin/env bash
# evidence: the seam guard and the gate guard no longer refuse searches over a glob of scripts, and still refuse the same tools when they can run a program; the gate guard reads a path that the command sets first.
# verify: fix
# mutate: scripts/hooks/guard-pr-check-literal.sh::elif .prog == "git" then gitread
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

echo "2. gate guard: git grep and rg over a glob of gate scripts read, and run nothing"
g="guard-pr-check-literal"
check 0 $g "$root" "git grep -n 'vm-ar-.*lock\\|/tmp/himmel' -- scripts/handover/chief-kit/*.sh"
check 0 $g "$root" "rg -n '^ok\\(|^check\\(' scripts/cr/*.sh"
check 0 $g "$root" "W=$root; git -C \$W log --oneline -3"
check 2 $g "$root" "W=$root; W=/x; git -C \$W log --oneline -3"
check 2 $g "$root" "W=$root; bash \$W/scripts/cr/review-round.sh"
check 2 $g "$root" "git grep -Oscripts/cr/review-round.sh 'a\\|b' -- scripts/cr/*.sh"
check 2 $g "$root" "rg --pre scripts/cr/review-round.sh 'a|b' scripts/cr/*.sh"
check 2 $g "$root" "git grep 'a\\|b' -- scripts/cr/*.sh; bash scripts/cr/review-roun[d].sh"
check 2 $g "$root" "git grep * 'x.*y\\|/tmp/z' -- scripts/cr/*.sh"
check 2 $g "$root" "rg * '^ok\\(|^check\\(' scripts/cr/*.sh"
check 2 $g "$root" "W=$root; ! . ./x.sh; git -C \$W log --oneline -3"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
