#!/usr/bin/env bash
# evidence: A read with a star over 200 ticket mirror files no longer runs the full secrets check once per file, while the protected secrets folder, a link into it and a secret-named file in the mirror stay refused.
# verify: fix
# mutate: scripts/hooks/block-read-secrets.sh::case "$c/" in
set -u
# not-shown: the other protected places, which the guard suite holds; the time taken, only the number of full checks is counted; no live session runs the hook (https://docs.anthropic.com/en/docs/claude-code/hooks)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-read-secrets.sh"
[ -f "$hook" ] || fail "no read guard at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-9580.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/user"
unset TICKET_STATUS_STATE_DIR CR_FLOOR_KEY_DIR
. scripts/lib/ticket-status.sh || fail "no state folder helper"

state="$(ts_state_dir)"
mirror="$state/jira-mirror/TEST"
private="${state%/state}/secrets"
mkdir -p "$mirror" "$private" "$w/cwd" || fail "fixture folders"
i=0
while [ "$i" -lt 200 ]; do
    : >"$mirror/TEST-$i.md" || fail "fixture ticket"
    i=$((i + 1))
done
: >"$private/note.txt" || fail "fixture note"
ln -s "$private" "$w/link" || fail "fixture link"

verdict() {
    local payload
    payload="$(printf '%s' "$1" | jq -Rs '{tool_name:"Bash",tool_input:{command:.}}')" || return 1
    : >"$w/trace"
    (cd "$w/cwd" && printf '%s' "$payload" | BASH_XTRACEFD=19 bash -x "$hook" >/dev/null 2>&1 19>"$w/trace")
    echo "$?"
}

calls() { grep -c "^++* $1 " "$w/trace"; }

check() {
    local want="$1" label="$2" command="$3" got
    got="$(verdict "$command")" || fail "no verdict: $label"
    echo "exit $got (want $want): $label"
    [ "$got" = "$want" ] || fail "wrong verdict: $label"
}

check 0 "read over 200 mirror files" "grep -l version $mirror/*.md"
paths="$(calls is_secret_path)"
full="$(calls is_secret_basename)"
echo "files checked: $paths, full checks: $full (at most 50)"
[ "$paths" -ge 200 ] || fail "the guard did not check each file"
[ "$full" -gt 0 ] || fail "no full check was counted"
[ "$full" -le 50 ] || fail "the full check still runs once per mirror file"

check 2 "read of the protected secrets folder" "cat $private/*"
check 2 "read through a link into that folder" "cat $w/link/*"
: >"$mirror/server.pem" || fail "fixture key file"
check 2 "secret-named file inside the mirror" "cat $mirror/*"

echo "EVIDENCE-CLAIM holds"
