#!/usr/bin/env bash
# evidence: both copies of the command check use grep for three searches and name it when it ends with an error; their ordinary answers stay the same
# verify: fix
# not-shown: the four other changed searches, which the two suites cover
# not-shown: macOS, which has its own runs (https://www.gnu.org/software/bash/), and a live Claude Code session
# mutate: scripts/hooks/block-destructive-commands.sh::deny "grep ended with code $rc while searching"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v jq >/dev/null 2>&1 || fail "jq is missing"
unset DESTRUCTIVE_OK HIMMEL_CONSOLE_LEG
w="$(mktemp -d "${HOME:?}/ev-13189.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
real="$(command -v grep)" || fail "grep is missing"
{
    echo '#!/bin/sh'
    echo "[ \"\$1 \$2\" = \"-E -e\" ] && exit 2"
    echo "exec \"$real\" \"\$@\""
} > "$w/grep" || fail "fixture grep"
chmod +x "$w/grep" || fail "fixture grep"

bad=0 n=0
check() {
    local want=$1 path=$2 command=$3 rc=0
    msg="$(jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}' | PATH="$path" bash "$hook" 2>&1 >/dev/null)" || rc=$?
    n=$((n + 1))
    echo "case $n: exit $rc (want $want)"
    [ "$rc" = "$want" ] || bad=1
}

for hook in scripts/hooks/block-destructive-commands.sh marketplace/plugins/himmel-guard/hooks/block-destructive-commands.sh; do
    check 2 "$PATH" "ls | xargs rm"
    check 2 "$PATH" "find $w/x -delete"
    check 0 "$PATH" "find $w/x -exec ls {} ;"
    check 0 "$PATH" "ls -la $w/x"
    echo "with a stand-in for grep that ends with code 2:"
    for command in "ls | xargs rm" "find $w/x -exec ls rm" "find $w/x -delete"; do
        check 2 "$w:$PATH" "$command"
        case "$msg" in
            *"grep ended with code 2"*) echo "  the answer names grep" ;;
            *) echo "  the answer does not name grep"; bad=1 ;;
        esac
    done
done

[ "$bad" = 0 ] || fail "a row differs from what a check with these grep searches gives"
echo "EVIDENCE-CLAIM holds"
exit 0
