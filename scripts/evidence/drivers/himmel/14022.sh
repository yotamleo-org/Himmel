#!/usr/bin/env bash
# evidence: three suites are on neither copy of the skip list
# not-shown: the suites running green, and a hosted CI run
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

runner=scripts/ci/run-shell-tests.sh
reasons=scripts/ci/suite-reasons.tsv
list="$(awk '$0 == "SKIP_LIST=\"" { on = 1; next } on && $0 == "\"" { exit } on { print $1 }' "$runner")" || fail "could not read the runner"
[ -n "$list" ] || fail "the runner's skip list is empty or unreadable"
[ -r "$reasons" ] || fail "no reasons table"

bad=()
for s in scripts/luna/test-pipeline-cadence.sh scripts/handover/test-hop.sh scripts/test-himmel-update-hermes.sh; do
    listed=no
    grep -qxF -- "$s" <<< "$list" && listed=yes
    named="$(awk -F'\t' -v s="$s" '$1 == "skip" && $2 == s' "$reasons")" || fail "could not read the reasons table"
    [ -z "$named" ] || listed=yes
    echo "$s: on the skip list: $listed"
    [ "$listed" = no ] || bad+=("$s is still skipped")
done

[ "${#bad[@]}" -eq 0 ] || fail "$(printf '%s; ' "${bad[@]}")"
echo "EVIDENCE-CLAIM holds"
exit 0
