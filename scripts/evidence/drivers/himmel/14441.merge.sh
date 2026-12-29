#!/usr/bin/env bash
# evidence: the test runner holds each of the three merge test parts to the live state rule, and not an unlisted fourth name
# verify: feature
# mutate: scripts/ci/run-shell-tests.sh::*/scripts/handover/test-merge-on-green-c.sh
# not-shown: a whole runner pass with a part that writes live state, the parts themselves, run times, and macOS
set -u

R=scripts/ci/run-shell-tests.sh
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
rule="$(awk '/^live_root=""$/ { on = 1 } on { print } on && /^_live_is_hard\(\) \{$/ { fn = 1 } fn && /^}$/ { exit }' "$R")" || fail "the runner cannot be read"
case "$rule" in *'_live_is_hard()'*) ;; *) fail "the runner no longer holds the rule in this shape" ;; esac
unset SUITE_LIVE_HARD
eval "$rule"
[ -n "${live_hard:-}" ] || fail "the runner names no strict live state list"

echo "1. the three merge test parts"
for part in test-merge-on-green.sh test-merge-on-green-b.sh test-merge-on-green-c.sh; do
    _live_is_hard "work/scripts/handover/$part" || fail "$part is not held to the rule"
    echo "held: $part"
done

echo "2. a name that is not listed"
if _live_is_hard work/scripts/handover/test-merge-on-green-d.sh; then
    fail "a name that is not listed is held to the rule"
fi
echo "not held: test-merge-on-green-d.sh"
echo "EVIDENCE-CLAIM holds"
