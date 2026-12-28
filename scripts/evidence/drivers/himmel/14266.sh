#!/usr/bin/env bash
# evidence: the config check gives the wrapped commands below the same answer as the plain ones
# verify: fix
# mutate: scripts/hooks/block-himmel-config-writes.sh::guard_unwrap
# not-shown: a live session; the calls go straight to the check with a made-up home (https://docs.anthropic.com/en/docs/claude-code/hooks)
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
hook=scripts/hooks/block-himmel-config-writes.sh
{ [ -f "$hook" ] && command -v jq >/dev/null 2>&1; } || { echo "setup: no check or no jq"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14266.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
mkdir "$w/home" || { echo "setup: no made-up home"; exit 2; }

n=0 bad=0
ask() {
    local rc
    jq -nc --arg c "$2" --arg d "$w" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' | HOME="$w/home" bash "$hook" >/dev/null 2>&1
    rc=$?
    n=$((n + 1))
    echo "case $n: exit $rc (want $1)"
    [ "$rc" = "$1" ] || bad=$((bad + 1))
}

for lead in "bash -lc" "zsh -c" "bash -o pipefail -c"; do
    ask 2 "$lead 'himmel config set policy.x on'"
    ask 0 "$lead 'himmel config get policy.x'"
done
ask 2 "timeout 5 himmel config set policy.x on"
ask 0 "timeout 5 himmel config set reports.x 1"
prog=scripts/himmel/phase-program.sh
ask 2 "trap 'bash $prog off' EXIT"
ask 2 "coproc bash $prog off"
ask 2 "builtin source $prog off"
ask 2 "doas bash $prog off"
ask 0 "trap 'bash $prog state' EXIT"

if [ "$bad" = 0 ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: $bad of $n cases got another answer"
exit 1
