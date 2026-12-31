#!/usr/bin/env bash
# evidence: the default Opus is claude-opus-5-6 in the model list, the router alias and the headed-arm default, Opus 5.5 stays selectable, the price table prices Opus 5.6 at $4 in and $20 out, and the router table lint passes.
# verify: feature
# mutate: scripts/handover/headed-arm.sh::MODEL="${6:-claude-opus-5-6}"
# not-shown: a live Anthropic API or T3 Claude Code turn on claude-opus-5-6 (https://platform.claude.com/docs/en/about-claude/models/overview; live paid calls need a key and a network, and the unit and lane suites cover routing and launcher args)
set -u
work=$(mktemp -d "${TMPDIR:?}/settings.XXXXXX") || exit 2 # prim-ok: standalone evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/supported-models.cjs ] || fail "no model reader at this ref"
[ -f scripts/lanes/routing-table.json ] || fail "no routing table at this ref"

echo "1. the model list names claude-opus-5-6 the default Opus, and keeps Opus 5.5 selectable"
default="$(node scripts/lib/supported-models.cjs nearest --model opus 2>&1)"; rc=$?
echo "family_defaults.opus=$default (rc=$rc)"
[ "$rc" = 0 ] && [ "$default" = "claude-opus-5-6" ] || fail "family default for opus is $default, not claude-opus-5-6"
cur="$(node scripts/lib/supported-models.cjs list --current --family opus 2>&1)"; rc=$?
echo "current.opus=$cur (rc=$rc)"
[ "$rc" = 0 ] && [ "$cur" = "claude-opus-5-6" ] || fail "current opus is $cur, not claude-opus-5-6"
chk55="$(node scripts/lib/supported-models.cjs check --model claude-opus-5-5 2>&1)"; rc=$?
echo "claude-opus-5-5 check rc=$rc out=${chk55:-ok}"
[ "$rc" = 0 ] && [ -z "$chk55" ] || fail "claude-opus-5-5 is not selectable: $chk55"

echo "2. the router alias and the headed-arm default follow"
alias="$(jq -r '.alias.opus // "none"' scripts/lanes/routing-table.json)"
printf 'Router alias for Opus is "%s".\n' "$alias"
[ "$alias" = "claude-opus-5-6" ] || fail "alias.opus is $alias, not claude-opus-5-6"
grep -qF "\${6:-claude-opus-5-6}" scripts/handover/headed-arm.sh || fail "headed-arm.sh does not default to claude-opus-5-6"
echo "headed-arm.sh defaults to claude-opus-5-6"

echo "3. the price table prices one million input and one million output tokens at 24 USD"
price="$(node scripts/lanes/model-price.mjs call --model claude-opus-5-6 --input 1000000 --output 1000000 2>&1)"; rc=$?
echo "rc=$rc price=$price"
[ "$rc" = 0 ] || fail "model-price.mjs exited $rc"
[ "$price" = "24.00" ] || fail "claude-opus-5-6 priced $price, not 24.00"

for rate in "1000000 0 4.00" "0 1000000 20.00"; do
    read -r input output expected <<< "$rate"
    actual="$(node scripts/lanes/model-price.mjs call --model claude-opus-5-6 --input "$input" --output "$output")" || fail "price lookup failed"
    echo "input=$input output=$output price=$actual"
    [ "$actual" = "$expected" ] || fail "expected $expected USD, got $actual"
done

echo "4. the router table lint passes with the new default"
lint="$(node scripts/lanes/route.mjs table --lint 2>&1)"; rc=$?
printf '%s\n' "$lint" | tail -1
[ "$rc" = 0 ] || fail "route.mjs table --lint exited $rc"

echo "EVIDENCE-CLAIM holds"
