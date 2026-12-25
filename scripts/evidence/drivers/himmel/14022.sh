#!/usr/bin/env bash
# evidence: four suites are on neither copy of the skip list, the long one is four parts on one shared body, and no part has a longer limit than 600s
# not-shown: the suites running green, the number of cases per part, and a hosted CI run
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

runner=scripts/ci/run-shell-tests.sh
reasons=scripts/ci/suite-reasons.tsv
stem=scripts/hooks/test-block-write-into-main-checkout-forms
list="$(awk '$0 == "SKIP_LIST=\"" { on = 1; next } on && $0 == "\"" { exit } on { print $1 }' "$runner")" || fail "could not read the runner"
[ -n "$list" ] || fail "the runner's skip list is empty or unreadable"
[ -r "$reasons" ] || fail "no reasons table"

bad=()
for s in scripts/luna/test-pipeline-cadence.sh scripts/handover/test-hop.sh scripts/test-himmel-update-hermes.sh "$stem.sh" "$stem"{1,2,3,4}.sh; do
    listed=no
    grep -qxF -- "$s" <<< "$list" && listed=yes
    named="$(awk -F'\t' -v s="$s" '$1 == "skip" && $2 == s' "$reasons")" || fail "could not read the reasons table"
    [ -z "$named" ] || listed=yes
    echo "$s: on the skip list: $listed"
    [ "$listed" = no ] || bad+=("$s is still skipped")
done

[ ! -e "$stem.sh" ] || bad+=("the unsplit suite is still there")
[ -f scripts/hooks/fixtures/block-write-into-main-checkout-forms.sh ] || bad+=("the shared body is missing")

limit_fn="$(awk '/^_suite_timeout_for\(\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$runner")" || fail "could not read the limit table"
[ -n "$limit_fn" ] || fail "no limit table in the runner"
for n in 1 2 3 4; do
    part="$stem$n.sh"
    if [ ! -f "$part" ]; then
        bad+=("$part is missing")
        continue
    fi
    grep -qF 'fixtures/block-write-into-main-checkout-forms.sh"' "$part" || bad+=("$part does not call the shared body")
    limit="$(eval "$limit_fn"; SUITE_TIMEOUT=600 SUITE_TIMEOUT_EXPLICIT='' _suite_timeout_for "$part" linux)" || fail "the limit table did not answer"
    echo "$part: limit ${limit}s"
    [ "$limit" = 600 ] || bad+=("the limit of $part is ${limit}s")
done

[ "${#bad[@]}" -eq 0 ] || fail "$(printf '%s; ' "${bad[@]}")"
echo "EVIDENCE-CLAIM holds"
exit 0
