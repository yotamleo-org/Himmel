#!/usr/bin/env bash
# evidence: the test runner plans to run both hermes test suites and the reasons table names neither, so GitHub runs them
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::sort "$suites_raw" > "$suites_file"
# not-shown: the two suites running green, and a hosted CI run
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

runner=scripts/ci/run-shell-tests.sh
reasons=scripts/ci/suite-reasons.tsv
[ -r "$runner" ] && [ -r "$reasons" ] || fail "the runner or the reasons table is missing"

bad=()
for s in scripts/hermes/test-invoke.sh scripts/cr/test-hermes-critic.sh; do
    [ -f "$s" ] || fail "$s is missing"
    plan="$(bash "$runner" --list "${s%/*}" 2>&1)" || fail "the runner could not list ${s%/*}"
    if grep -qxF -- "[RUN ] $s" <<< "$plan"; then
        echo "$s: planned to run"
    else
        echo "$s: not planned to run"
        bad+=("$s is not run")
    fi
    named="$(awk -F'\t' -v s="$s" '$1 == "skip" && $2 == s' "$reasons")" || fail "could not read the reasons table"
    [ -z "$named" ] || bad+=("the reasons table still skips $s")
done

[ "${#bad[@]}" -eq 0 ] || fail "$(printf '%s; ' "${bad[@]}")"
echo "EVIDENCE-CLAIM holds"
exit 0
