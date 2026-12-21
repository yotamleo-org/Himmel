#!/usr/bin/env bash
# evidence: One shared glossary file gives every UI name, and its loader returns the plain-English name for a step, a word, or an alias such as worker, including a real name for Check 25 (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/lib/ui-names.mjs:28
# not-shown: the web pages that will read the glossary, which land in later slices (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/ui-names.mjs ] || fail "no loader at this ref"
[ -f scripts/lib/ui-names.json ] || fail "no glossary at this ref"

echo "1. the glossary validates"
node scripts/lib/ui-names.mjs validate || fail "the glossary does not validate"

echo "2. names resolve"
check25="$(node scripts/lib/ui-names.mjs word 'Check 25')"
worker="$(node scripts/lib/ui-names.mjs word worker)"
builder="$(node scripts/lib/ui-names.mjs word builder)"
step="$(node scripts/lib/ui-names.mjs step 'With the chief')"
echo "Check 25 -> $check25"
echo "worker -> $worker"
echo "builder -> $builder"
echo "With the chief -> $step"
[ "$check25" = "PR proof" ] || fail "Check 25 has no plain-English name"
[ "$worker" = "assigned agent" ] || fail "worker does not resolve"
[ "$builder" = "assigned agent" ] || fail "builder does not resolve"
[ "$step" = "Waiting for the chief’s decision" ] || fail "a step does not resolve"

echo "3. a glossary with a duplicate name is refused"
bad="$(mktemp "${TMPDIR:-.}/ui-names-bad.XXXXXX")" || fail "no scratch file"
trap 'rm -f "$bad"' EXIT
printf '%s' '{"steps":[],"words":[{"internal":"a","ui":"b"},{"internal":"a","ui":"c"}]}' > "$bad"
dup_err="$(node scripts/lib/ui-names.mjs validate --file "$bad" 2>&1 >/dev/null)"
dup_rc=$?
[ "$dup_rc" -eq 2 ] || fail "a duplicate name was accepted"
case "$dup_err" in *duplicate*) ;; *) fail "the refusal was not about the duplicate" ;; esac
echo "EVIDENCE-CLAIM holds"
