#!/usr/bin/env bash
# evidence: One shared glossary file gives every UI name, its loader returns the plain-English name for a step, a word, or an alias such as worker including a real name for Check 25, a glossary with an empty or repeated alias is refused, and the agent report label helper prints PR proof for Check 25 (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/lib/ui-names.mjs::if (names.some((a) => a === '')) throw new Error(`glossary ${at}.internal "${row.internal}" has an empty alias`);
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
echo "4. an empty alias and a repeated alias are refused"
for row in 'b,' ', b' 'a, a'; do
  printf '{"steps":[],"words":[{"internal":"%s","ui":"x"}]}' "$row" > "$bad"
  alias_err="$(node scripts/lib/ui-names.mjs validate --file "$bad" 2>&1 >/dev/null)"
  alias_rc=$?
  [ "$alias_rc" -eq 2 ] || fail "the alias row [$row] was accepted"
  case "$alias_err" in *alias*) ;; *) fail "the refusal for [$row] was not about the alias" ;; esac
done

echo "5. the agent report label helper renders the ruled names"
label25="$(node scripts/lib/ui-names.mjs label 'Check 25')" || fail "the label helper is missing"
labelw="$(node scripts/lib/ui-names.mjs label worker)" || fail "the label helper is missing"
echo "Check 25 -> $label25"
echo "worker -> $labelw"
[ "$label25" = "PR proof" ] || fail "the report label for Check 25 is not PR proof"
[ "$labelw" = "assigned agent" ] || fail "the report label for worker is not the ruled name"
printf '%s' '{"steps":[],"words":[{"internal":"b,","ui":"x"}]}' > "$bad"
node scripts/lib/ui-names.mjs label worker --file "$bad" >/dev/null 2>&1 && fail "the label helper accepted a malformed glossary"
echo "EVIDENCE-CLAIM holds"
