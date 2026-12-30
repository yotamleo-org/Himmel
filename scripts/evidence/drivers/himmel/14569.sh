#!/usr/bin/env bash
# evidence: A suite that leaves a writing process behind no longer keeps it running after the knockout gate judged it, and output above the cap is cut with a line that says so while a red suite stays red.
# verify: fix
# mutate: scripts/ci/knockout-gate.sh::wait "$suite_pid" || rc=::+1
# not-shown: the Telegram poller-gate suite, which needs the network for its dependencies
# not-shown: macOS and the GitHub job
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
tmp="$(mktemp -d "${TMPDIR:?}/gate-14569.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=none GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=none
nothing="/dev/null"
export GIT_CONFIG_GLOBAL="$nothing"
export GIT_CONFIG_SYSTEM="$nothing"

run() {
    local r="$tmp/$1"
    git init -q "$r" || fail "fixture repo"
    mkdir -p "$r/scripts/cr" "$r/.github/workflows" || fail "fixture folders"
    cp "$repo/scripts/cr/impacted-suites.sh" "$repo/scripts/cr/anchor-handoff.sh" "$r/scripts/cr/" || fail "selector copy"
    cp "$repo/.github/workflows/ci.yml" "$r/.github/workflows/ci.yml" || fail "workflow copy"
    printf 'broken\n' >"$r/value.txt"
    git -C "$r" add -A || fail "base add"
    git -C "$r" commit -qm base || fail "base commit"
    printf 'fixed\n' >"$r/value.txt"
    printf '%s\n' "$2" >"$r/test-$1.sh"
    git -C "$r" add -A || fail "change add"
    git -C "$r" commit -qm change || fail "change commit"
    rc=0
    (cd "$r" && bash "$repo/scripts/ci/knockout-gate.sh" HEAD~1..HEAD) >"$tmp/$1.log" 2>&1 || rc=$?
    echo "$1: exit $rc"
    [ "$rc" = 0 ] && grep -q '^knockout-gate: verdict can-fail$' "$tmp/$1.log"
}

bad=""
run leftover "(for i in \$(seq 600); do echo noise >&2; sleep 0.1; done) &
echo \$! >>'$tmp/pids'
[ \"\$(cat value.txt)\" = fixed ]" || bad="$bad [leftover-verdict]"
alive=0
while IFS= read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then alive=$((alive + 1)); kill "$pid" 2>/dev/null; fi
done <"$tmp/pids"
echo "writers left running: $alive"
[ "$alive" = 0 ] || bad="$bad [leftover-running]"

# shellcheck disable=SC2016
run flood 'head -c 3000000 /dev/zero | tr "\0" x
echo; echo last-line
[ "$(cat value.txt)" = fixed ]' || bad="$bad [flood-verdict]"
if grep -q 'output cut: stdout of test-flood.sh' "$tmp/flood.log" && grep -q '^last-line' "$tmp/flood.log"; then
    echo "output cut, last line kept: yes"
else
    echo "output cut, last line kept: no"
    bad="$bad [flood-cut]"
fi

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
