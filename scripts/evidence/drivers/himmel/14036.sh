#!/usr/bin/env bash
# evidence: a start that cannot read the current directory (EINTR) counts as a failure that is worth another try, and the next try succeeds.
# not-shown: macOS, a real interrupted directory read, a live claude
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="${TMPDIR:?}/ev14036.$$"
mkdir "$tmp" || fail "the scratch folder could not be made"
trap 'rm -rf "$tmp"' EXIT

stand_in() {
    if [ ! -e "$tmp/started" ]; then
        : > "$tmp/started"
        echo "Can't read the current directory (EINTR). Start Claude Code from a different directory."
        return 1
    fi
    echo "PIPELINE-WORKER-DONE"
}

attempts=0
rc=1
while [ "$attempts" -lt 3 ]; do
    attempts=$((attempts + 1))
    stand_in > "$tmp/log" 2>&1
    rc=$?
    printf 'attempt %s: rc %s: %s\n' "$attempts" "$rc" "$(cat "$tmp/log")"
    [ "$rc" -ne 0 ] || break
    bash "$repo/scripts/lib/flow-run-ledger.sh" --is-transient "$rc" "$tmp/log" || break
done

[ "$rc" -eq 0 ] || fail "the interrupted start is not tried again"
[ "$attempts" -eq 2 ] || fail "the second try did not end the run"

printf '%s\n' "Error: the settings file is not valid" > "$tmp/log"
if bash "$repo/scripts/lib/flow-run-ledger.sh" --is-transient 1 "$tmp/log"; then
    fail "another failure is tried again too"
fi

echo "EVIDENCE-CLAIM holds"
