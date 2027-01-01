#!/usr/bin/env bash
# evidence: the write guard no longer refuses the harmless forms below, and still refuses each form's harmful twin.
# verify: fix
# mutate: scripts/hooks/block-write-into-main-checkout.sh::for w in "${@:2}"; do
set -u
# not-shown: the full suites of the guards, the other PreToolUse guards and the live permission layer (https://code.claude.com/docs/en/permissions)

command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }
command -v shfmt >/dev/null 2>&1 || { echo "setup: shfmt is absent"; exit 2; }
root=$PWD
export HIMMEL_REPO=$root
bad=""
w=""
check() {
    local want="$1" guard="$2" dir="$3" cmd="$4" rc=0 shown
    jq -cn --arg c "$cmd" --arg d "$dir" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' |
        (cd "$dir" && env -u RIPGREP_CONFIG_PATH bash "$root/scripts/hooks/$guard.sh") >/dev/null 2>&1 || rc=$?
    shown=${cmd//$dir/<here>}
    shown=${shown//$w/<scratch>}
    echo "   exit $rc (want $want): $shown"
    [ "$rc" = "$want" ] || bad="$bad [$guard: $shown]"
}

echo "write guard: a function of a sourced file is no file"
g="block-write-into-main-checkout"
w="$(mktemp -d "${HOME:?}/ev-10568.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
p="$w/git"
{ git init -q -b main "$p" && : >"$p/h.sh" && git -C "$p" add -A && git -C "$p" commit -q -m base &&
    git -C "$p" worktree add -q -b feat/x "$w/wt"; } || { echo "setup: no fixture repository"; exit 2; }
check 0 $g "$p" "bash -c 'source $p/h.sh; fn_x /nonexistent/a'"
check 0 $g "$p" "bash -c 'x=\$(. $p/h.sh; fn_x)'"
check 0 $g "$p" "bash -c \"source $p/h.sh; fn_x\""
check 2 $g "$p" "bash -c 'source $p/h.sh; fn_x $p/a'"
check 2 $g "$p" "bash -c 'source $p/h.sh; fn_x -o$p/a'"
check 2 $g "$p" "bash -c 'source $p/h.sh; fn_x /nonexistent/a -v'"
check 2 $g "$p" "W=$w/wt; git -C \$W commit -m x"
check 2 $g "$p" "W=$w/wt; git -C \$W restore ."
check 2 $g "$w/wt" "W=$w/wt; cd \$W && echo hi > f.txt"
check 2 $g "$p" "bash -c 'x=\$(. $p/h.sh; touch $p/f)'"
check 2 $g "$p" "bash -c \"source $p/h.sh; echo hi > $p/f\""
check 2 $g "$p" "bash -c \"source $p/h.sh; echo 'touch $p/f' | bash\""

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
