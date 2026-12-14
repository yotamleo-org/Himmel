#!/usr/bin/env bash
# evidence: guard-pr-check-literal.sh denies Zsh qualifiers, proxy execution, split paths and Zsh parameter expansions beside gate paths while allowing plain readers.
# not-shown: the full allow and deny corpus, which scripts/hooks/test-guard-pr-check-literal.sh covers
# not-shown: the permission layer and the other PreToolUse guards, which this driver does not run
set -u

hook="$PWD/scripts/hooks/guard-pr-check-literal.sh"
[ -f "$hook" ] || { echo "setup: the guard is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12779.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

repo="$w/anchor"
wt="$w/wt"
git init -q -b main "$repo" || { echo "setup: no fixture repository"; exit 2; }
mkdir -p "$repo/scripts/cr"
echo 'echo suites' >"$repo/scripts/cr/impacted-suites.sh"
echo ': handoff' >"$repo/scripts/cr/anchor-handoff.sh"
{ git -C "$repo" add -A && git -C "$repo" commit -q -m base; } || { echo "setup: no base commit"; exit 2; }
git -C "$repo" worktree add -q -b feat/x "$wt" || { echo "setup: no worktree"; exit 2; }
echo ': edited' >>"$wt/scripts/cr/impacted-suites.sh"

bad=""
check() {
    local want="$1" cmd="$2" rc=0
    jq -cn --arg c "$cmd" --arg d "$wt" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' |
        HIMMEL_REPO="$repo" bash "$hook" >/dev/null 2>&1 || rc=$?
    echo "   exit $rc (want $want): $cmd"
    [ "$rc" = "$want" ] || bad="$bad [$cmd]"
}

# shellcheck disable=SC2016 # feed literal commands to the guard without executing them
{
    echo "1. plain readers"
    check 0 'grep x scripts/cr/*.sh'
    check 0 'rtk proxy grep -n bash scripts/cr/impacted-suites.sh'
    check 0 'W=scripts/cr; grep x "$W/impacted-suites.sh"'

    echo "2. Zsh glob qualifier"
    check 2 "grep x scripts/cr/*(e:'bash scripts/cr/impacted-suites.sh':)"

    echo "3. proxy execution"
    check 2 'rtk proxy ./scripts/cr/impacted-suites.sh'
    check 2 'rtk proxy =bash scripts/cr/impacted-suites.sh'

    echo "4. directory supplied through a variable"
    check 2 'W=scripts/cr; grep x $W/impacted-suites.sh; bash $W/impacted-suites.sh'

    echo "5. Zsh parameter expansions"
    check 2 'grep x scripts/cr/*.sh; echo $=W'
    check 2 'grep x scripts/cr/*.sh; echo ${~W}'
    check 2 'grep x scripts/cr/*.sh; echo $A[(e)1]'
}

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
