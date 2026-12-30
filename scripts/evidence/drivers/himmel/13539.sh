#!/usr/bin/env bash
# evidence: an agent's file write onto the approved T3 launch record is refused, and a write beside its folder is allowed
# verify: fix
# mutate: scripts/hooks/block-edit-live-settings.sh::echo "deny profiles T3 launch profile record: $real"
# not-shown: a running T3 Code server (https://github.com/pingdotgg/t3code); the profile folder and the record are made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
hook="$PWD/scripts/hooks/block-edit-live-settings.sh"
[ -f "$hook" ] || fail "run this driver from the repository root"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
unset EDIT_LIVE_SETTINGS_OK HIMMEL_PROFILE_SETTINGS_DIR
d="$HOME/.himmel/launch-profiles"
mkdir -p "$d/t3" || fail "fixture folders"
printf '{}\n' > "$d/t3/approved.json"
ask() { jq -cn --arg f "$1" '{tool_name: "Write", tool_input: {file_path: $f}}' | bash "$hook" >/dev/null 2>&1; }

ask "$d/t3/approved.json"; rc=$?
echo "write onto the record: exit $rc"
[ "$rc" = 2 ] || fail "the record can be written"
ask "$d/other.json"; rc=$?
echo "write beside the record folder: exit $rc"
[ "$rc" = 0 ] || fail "a write beside the folder is refused"
echo "EVIDENCE-CLAIM holds"
