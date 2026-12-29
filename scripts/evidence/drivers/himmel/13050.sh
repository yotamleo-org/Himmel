#!/usr/bin/env bash
# evidence: a closure helper that wrote one live ticket's files is refused a second live ticket's files, while another helper writes the second ticket with both tickets' scopes live.
# verify: fix
# mutate: scripts/hooks/guard-judge-write-scope.sh::[ "$links" = 1 ] || deny "$path has a link count of '${links:-unreadable}', not 1: a hard link can alias a file outside the scope record"::+2
# not-shown: the critic and session-id helpers and the rebind after a scope ends (test-guard-judge-write-scope.sh covers them), a concurrent rebind and macOS with its own shell (https://support.apple.com/102360)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="$PWD/scripts/hooks/guard-judge-write-scope.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-bind.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
specs="$(cd "$w" && pwd -P)/specs"
mkdir -p "$specs/designs" || fail "no specs folder"

for key in ALPHA-1 BRAVO-2; do
    mkdir -p "$specs/ledgers/spec-rounds/$key" || fail "no record folder"
    printf '# %s\n' "$key" >"$specs/designs/$key-a.md"
    jq -cn --arg k "$key" --arg p "$specs/designs/$key-a.md" '{key: $k, editable: [$p], verdicts: []}' \
        >"$specs/ledgers/spec-rounds/$key/closure-scope.json" || fail "no scope record"
done

edit() {
    jq -cn --arg a "$1" --arg p "$specs/designs/$2-a.md" \
        '{agent_type: "closure-writer", agent_id: $a, tool_name: "Edit", tool_input: {file_path: $p}}' \
        | env -u JUDGE_WRITE_SCOPE_OK bash "$hook" >/dev/null 2>&1
    rc=$?
    echo "   helper $1 edits $2: exit $rc"
}

echo "1. two ticket scopes are live"
edit helper-a ALPHA-1
[ "$rc" = 0 ] || fail "helper A is refused its own ticket"
echo "2. helper A turns to the other live ticket"
edit helper-a BRAVO-2
cross=$rc
echo "3. a second helper works on that ticket"
edit helper-b BRAVO-2
[ "$rc" = 0 ] || fail "helper B is refused its ticket"
edit helper-a ALPHA-1
[ "$rc" = 0 ] || fail "helper A lost its own ticket"
[ "$cross" = 2 ] || fail "helper A wrote the other live ticket's file (exit $cross)"
echo "EVIDENCE-CLAIM holds"
