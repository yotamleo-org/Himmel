#!/usr/bin/env bash
# evidence: a check started through Codex's hook starter sees the language C when none is set, and a set language stays
# verify: fix
# not-shown: a Mac, where the missing language makes a difference (https://www.gnu.org/software/bash/), and a real Codex session
# mutate: .codex/codex-hook-adapter.sh::export LANG=C
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

adapter="$PWD/.codex/codex-hook-adapter.sh"
[ -f "$adapter" ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
w="$(mktemp -d "${HOME:?}/ev-14008.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/project/scripts/hooks" || fail "fixture project"
{
    echo '#!/usr/bin/env bash'
    echo "echo \"LANG=[\${LANG-}] LC_ALL=[\${LC_ALL-}]\" >&2"
    echo 'exit 2'
} > "$w/project/scripts/hooks/made-up-check.sh" || fail "fixture check"

bad=0
sees() {
    local want=$1 event out
    shift
    for event in PreToolUse SessionStart Stop; do
        out="$(printf '{"hook_event_name":"%s","tool_name":"Bash","tool_input":{"command":"ls"}}' "$event" |
            env -u LC_ALL -u LANG "$@" CLAUDE_PROJECT_DIR="$w/project" bash "$adapter" made-up-check.sh 2>&1)"
        case "$out" in
            *"$want"*) echo "$event, set: ${*:-nothing}: the check sees $want" ;;
            *) echo "$event, set: ${*:-nothing}: the check does NOT see $want"; bad=1 ;;
        esac
    done
}

sees 'LANG=[C] LC_ALL=[]'
sees 'LANG=[C] LC_ALL=[]' LANG=
sees 'LANG=[C.UTF-8] LC_ALL=[]' LANG=C.UTF-8
sees 'LANG=[] LC_ALL=[C.UTF-8]' LC_ALL=C.UTF-8

[ "$bad" = 0 ] || fail "a check saw another language"
echo "EVIDENCE-CLAIM holds"
exit 0
