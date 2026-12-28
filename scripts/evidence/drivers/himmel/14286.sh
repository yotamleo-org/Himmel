#!/usr/bin/env bash
# evidence: the write guard refuses three calls that only the operator makes, and lets a harmless one through.
# verify: fix
# mutate: scripts/hooks/block-himmel-config-writes.sh::-*|+*) opt=1; continue ;;
# not-shown: a live session; the calls go straight to the guard with a made-up home (https://docs.anthropic.com/en/docs/claude-code/hooks)
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
hook=scripts/hooks/block-himmel-config-writes.sh
[ -f "$hook" ] || { echo "setup: no write guard at this ref"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is required"; exit 2; }
setup() { echo "setup: $1"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14286.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || setup "no scratch directory"
mkdir -p "$w/own" || setup "no made-up home"

bad=0
guard() {
    local want=$1 home=$2 payload=$3 rc got
    printf '%s' "$payload" | HOME="$home" bash "$hook" >/dev/null 2>&1
    rc=$?
    case "$rc" in 0) got=passes ;; 2) got=refused ;; *) got="exit $rc" ;; esac
    n=$((n + 1))
    echo "   call $n: $got, wanted: $want"
    [ "$got" = "$want" ] || bad=$((bad + 1))
}
shell_call() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }

n=0
prog=scripts/himmel/phase-program.sh
echo "== calls for the operator only"
guard refused "$w/own" "$(shell_call "bash -o pipefail $prog off")"
guard refused "$w/own" "$(shell_call "env -u X bash $prog off")"
guard refused "$w/own" "$(shell_call "timeout -s TERM 10 bash $prog off")"
echo "== a harmless call"
guard passes "$w/own" "$(shell_call "bash -c 'cat $prog'")"

if [ "$bad" = 0 ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: $bad of $n calls got another answer"
exit 1
