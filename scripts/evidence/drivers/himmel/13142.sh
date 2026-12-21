#!/usr/bin/env bash
# evidence: the default Opus is claude-opus-5-6 in the model list, the router alias and the headed-arm default, Opus 5.5 stays selectable, the price table prices Opus 5.6 at $4 in and $20 out, and the router table lint passes.
# verify: feature
# mutate: scripts/models/supported-models.json::"opus": "claude-opus-5-6",
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/models/supported-models.json ] || fail "no model list at this ref"
[ -f scripts/lanes/routing-table.json ] || fail "no routing table at this ref"

echo "1. the model list names claude-opus-5-6 the default Opus, and keeps Opus 5.5 selectable"
default="$(jq -r '.family_defaults.opus // "none"' scripts/models/supported-models.json)"
echo "family_defaults.opus=$default"
[ "$default" = "claude-opus-5-6" ] || fail "family_defaults.opus is $default, not claude-opus-5-6"
status56="$(jq -r '.models[] | select(.id == "claude-opus-5-6") | .status' scripts/models/supported-models.json)"
status55="$(jq -r '.models[] | select(.id == "claude-opus-5-5") | .status' scripts/models/supported-models.json)"
echo "claude-opus-5-6=$status56 claude-opus-5-5=$status55"
[ "$status56" = "current" ] || fail "claude-opus-5-6 is $status56, not current"
[ "$status55" = "selectable" ] || fail "claude-opus-5-5 is $status55, not selectable"

echo "2. the router alias and the headed-arm default follow"
alias="$(jq -r '.alias.opus // "none"' scripts/lanes/routing-table.json)"
echo "alias.opus=$alias"
[ "$alias" = "claude-opus-5-6" ] || fail "alias.opus is $alias, not claude-opus-5-6"
grep -qF "\${6:-claude-opus-5-6}" scripts/handover/headed-arm.sh || fail "headed-arm.sh does not default to claude-opus-5-6"
echo "headed-arm.sh defaults to claude-opus-5-6"

echo "3. the price table prices one million input and one million output tokens at 24 USD"
price="$(node scripts/lanes/model-price.mjs call --model claude-opus-5-6 --input 1000000 --output 1000000 2>&1)"; rc=$?
echo "rc=$rc price=$price"
[ "$rc" = 0 ] || fail "model-price.mjs exited $rc"
[ "$price" = "24.00" ] || fail "claude-opus-5-6 priced $price, not 24.00"

echo "4. the router table lint passes with the new default"
lint="$(node scripts/lanes/route.mjs table --lint 2>&1)"; rc=$?
printf '%s\n' "$lint" | tail -1
[ "$rc" = 0 ] || fail "route.mjs table --lint exited $rc"

echo "EVIDENCE-CLAIM holds"
