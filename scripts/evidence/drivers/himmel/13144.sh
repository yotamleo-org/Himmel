#!/usr/bin/env bash
# evidence: the default Sonnet is claude-sonnet-5-6 in the model list, the router alias and the native worker launcher, Sonnet 5.5 stays selectable and ranked standard, the price table prices Sonnet 5.6 at $2 in and $10 out, and the router table lint passes.
# verify: feature
# mutate: scripts/lanes/routing-table.json::"sonnet": "claude-sonnet-5-6"
# not-shown: a live Anthropic API or T3 Claude Code turn on claude-sonnet-5-6 (https://platform.claude.com/docs/en/models/sonnet-5-6/overview; live paid calls need a key and a network, and the unit and lane suites cover routing and launcher args)
set -u
work=$(mktemp -d "${TMPDIR:?}/settings.XXXXXX") || exit 2 # prim-ok: standalone evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/supported-models.cjs ] || fail "no model reader at this ref"
[ -f scripts/lanes/routing-table.json ] || fail "no routing table at this ref"
[ -f scripts/lanes/lanes.json ] || fail "no lane list at this ref"

echo "1. the model list names claude-sonnet-5-6 the default Sonnet, and keeps Sonnet 5.5 selectable"
default="$(node scripts/lib/supported-models.cjs nearest --model sonnet 2>&1)"; rc=$?
echo "family_defaults.sonnet=$default (rc=$rc)"
[ "$rc" = 0 ] && [ "$default" = "claude-sonnet-5-6" ] || fail "family default for sonnet is $default, not claude-sonnet-5-6"
cur="$(node scripts/lib/supported-models.cjs list --current --family sonnet 2>&1)"; rc=$?
echo "current.sonnet=$cur (rc=$rc)"
[ "$rc" = 0 ] && [ "$cur" = "claude-sonnet-5-6" ] || fail "current sonnet is $cur, not claude-sonnet-5-6"
chk55="$(node scripts/lib/supported-models.cjs check --model claude-sonnet-5-5 2>&1)"; rc=$?
echo "claude-sonnet-5-5 check rc=$rc out=${chk55:-ok}"
[ "$rc" = 0 ] && [ -z "$chk55" ] || fail "claude-sonnet-5-5 is not selectable: $chk55"

echo "2. the router alias and the native worker launcher follow"
alias="$(jq -r '.alias.sonnet // "none"' scripts/lanes/routing-table.json)"
printf 'Router alias for Sonnet is "%s".\n' "$alias"
[ "$alias" = "claude-sonnet-5-6" ] || fail "alias.sonnet is $alias, not claude-sonnet-5-6"
grep -qF "MODEL=\"\${MODEL:-claude-sonnet-5-6}\"" scripts/handover/chief-kit/headed-arm-worker.sh \
    || fail "headed-arm-worker.sh does not default a native launch to claude-sonnet-5-6"
echo "headed-arm-worker.sh defaults a native launch to claude-sonnet-5-6"

echo "3. both Sonnet models are ranked standard on the sonnet lane, the new one first"
ranked="$(jq -r '.lanes[] | select(.id == "sonnet") | .models[] | "\(.id)=\(.model_class)"' scripts/lanes/lanes.json | paste -sd ' ' -)"
echo "sonnet lane: $ranked"
[ "$ranked" = "claude-sonnet-5-6=standard claude-sonnet-5-5=standard" ] || fail "sonnet lane ranks $ranked"

echo "4. the price table prices one million input and one million output tokens at 12 USD"
for rate in "1000000 1000000 12.00" "1000000 0 2.00" "0 1000000 10.00"; do
    read -r input output expected <<< "$rate"
    actual="$(node scripts/lanes/model-price.mjs call --model claude-sonnet-5-6 --input "$input" --output "$output" 2>&1)" \
        || fail "price lookup failed: $actual"
    echo "input=$input output=$output price=$actual"
    [ "$actual" = "$expected" ] || fail "expected $expected USD, got $actual"
done

echo "5. the router table lint passes with the new default"
lint="$(node scripts/lanes/route.mjs table --lint 2>&1)"; rc=$?
printf '%s\n' "$lint" | tail -1
[ "$rc" = 0 ] || fail "route.mjs table --lint exited $rc"

echo "EVIDENCE-CLAIM holds"
