#!/usr/bin/env bash
# evidence: The read guard refuses an environment dump that another program runs (ssh, su -c, watch, a piped shell, python code that shells out) and one behind a substitution or a replaced expansion, while the same shapes without a dump stay allowed.
# verify: fix
# mutate: scripts/hooks/block-read-secrets.sh::ssh) rs_body_ssh ;;
set -u
# not-shown: the file-read and pattern-slot shapes, which the guard suite holds; no live session runs the hook (https://docs.anthropic.com/en/docs/claude-code/hooks)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-read-secrets.sh"
[ -f "$hook" ] || fail "no read guard at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-9387.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user" "$w/cwd" || fail "fixture folders"

verdict() {
    local payload
    payload="$(printf '%s' "$1" | jq -Rs '{tool_name:"Bash",tool_input:{command:.}}')" || return 1
    (cd "$w/cwd" && printf '%s' "$payload" | HOME="$w/user" bash "$hook" >/dev/null 2>&1)
    echo "$?"
}

check() {
    local want="$1" command="$2" got
    got="$(verdict "$command")" || fail "no verdict for: $command"
    echo "exit $got (want $want): $command"
    [ "$got" = "$want" ] || fail "wrong verdict for: $command"
}

# shellcheck disable=SC2016 # literal $( in the commands under test
{
    check 2 'ssh h printenv'
    check 2 'su -c "id; printenv"'
    check 2 "watch 'date; printenv'"
    check 2 "echo 'id; printenv' | bash"
    check 2 'python3 -c "import os; os.system(\"printenv\")"'
    check 2 'echo $(true)#; printenv'
    check 2 'echo ${V:-$(printenv)}'
    check 2 'gh auth $(true) token'
    check 0 "ssh h 'uptime; df -h'"
    check 0 "echo 'id; date' | bash"
    check 0 'python3 -c "import os; os.system(\"date\")"'
    check 0 'echo $(true)#; date'
    check 0 'echo hi # printenv; env'
}

echo "EVIDENCE-CLAIM holds"
