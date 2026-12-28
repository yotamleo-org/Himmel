#!/usr/bin/env bash
# evidence: The chief role check allows a harmless command when an outside program or a temporary file fails, and still refuses a chief-only one.
# verify: fix
# mutate: scripts/hooks/guard-chief-ctl-role.sh::parts=($input)
# not-shown: the random refusal under load, which could not be made to happen again (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook=scripts/hooks/guard-chief-ctl-role.sh
[ -f "$hook" ] || fail "no hook at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13828.XXXXXX")" || exit 2 # prim-ok: isolated driver scratch in the evidence sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" || exit 2
printf '#!/bin/sh\nexit 1\n' > "$w/bin/tr" && chmod +x "$w/bin/tr" || exit 2
export HOME="$w/home" CP_STATE_DIR="$w/cp"
unset CHIEF_CTL_ROLE_OK HIMMEL_CP_TOKEN_FILE

bad=""
verdict() {
    local label=$1 want=$2 command=$3 rc=0
    shift 3
    printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"session_id":"made-up"}' "$command" |
        "$@" bash "$hook" >/dev/null 2>&1 || rc=$?
    echo "$label: exit $rc, expected $want"
    [ "$rc" = "$want" ] || bad="$bad $label;"
}
nofile=(env BASH_COMPAT=50 bash -c 'trap "" XFSZ; ulimit -f 0; exec "$@"' _)

verdict "ls with a failing tr" 0 'ls' env PATH="$w/bin:$PATH"
verdict "continued line, no file can be written" 0 'git log \\\n-1' "${nofile[@]}"
verdict "chief-only command" 2 'chief-ctl.sh halt' env

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
