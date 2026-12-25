#!/usr/bin/env bash
# evidence: block-chokepoint-env-prefix no longer refuses a loop that reads plain-named lines beside a scripts glob (it named the word read and no chokepoint), while an env-clearing detached launch and a read into an upper-case name still deny.
# not-shown: the other generic trigger words (export, eval, printf) beside a scripts glob, which still deny; the full 1862-row hook suite, run separately
# mutate: scripts/hooks/block-chokepoint-env-prefix.sh::elif .prog == "read" then $hard == "0" and ((.redirs // []) | length == 0)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

AMP='&'
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook=scripts/hooks/block-chokepoint-env-prefix.sh
[ -f "$hook" ] || fail "the hook is missing from the checkout"

run_hook() {
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)" \
        | env -u ENV_PREFIX_GUARD_OK bash "$hook" >/dev/null 2>&1
}

echo "1. a read loop beside a scripts glob is allowed"
# shellcheck disable=SC2016 # the $f is probe text, not an expansion
run_hook 'while read -r f; do wc -l "$f"; done < list.txt; ls scripts/ci/*.sh'
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "a read loop beside a scripts glob was refused (exit $rc)"

echo "2. a read into an upper-case name from a glob still denies"
run_hook 'read -r PAGER < scripts/hooks/x*.sh'
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "a read into PAGER beside a glob was not refused (exit $rc)"

echo "3. a detached env-clearing launch of a chokepoint still denies"
run_hook "nohup env -i bash scripts/lib/usage-preflight.sh $AMP"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "a detached env -i launch was not refused (exit $rc)"

echo "EVIDENCE-CLAIM holds"
