#!/usr/bin/env bash
# evidence: the rights comparison passes the profile folds of the shipped registry and refuses one extra allow rule or one extra tool server on a replacing entry
# verify: feature
# mutate: scripts/lanes/rights-compare.mjs::    ...[...t.has].filter((x) => !r.has.has(x)),
# not-shown: what the installed plugins bring; every plugin here is an empty folder (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14525.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
reg="$repo/scripts/lanes/plugin-profiles.json"

mkdir -p "$w/plugins/empty" || fail "no scratch plugins"
jq --arg dir "$w/plugins/empty" '{plugins: ([.catalog[] | {key: ., value: [{scope: "user", installPath: $dir}]}] | from_entries)}' \
    "$reg" >"$w/plugins/installed_plugins.json" || fail "cannot list the catalog plugins"

compare() { node "$repo/scripts/lanes/rights-compare.mjs" --registry "$1" --plugins "$w/plugins" >"$w/out" 2>&1; }

echo "1. the shipped registry"
compare "$reg" || { cat "$w/out"; fail "the shipped folds do not pass"; }
grep -qx 'OK worker-gcp -> worker-impl' "$w/out" || fail "worker-gcp was not compared with worker-impl"
echo "  every fold: not wider;"

echo "2. one extra allow rule on the replacing entry"
jq '.profiles["worker-impl"].vmLaunch = true' "$reg" >"$w/allow.json" || fail "cannot plant the rule"
compare "$w/allow.json"
[ $? -eq 1 ] || fail "an extra allow rule is not refused"
grep -q '^  + allow ' "$w/out" || fail "the refusal names no allow rule"
echo "  refused, naming the rule;"

echo "3. one extra tool server on the replacing entry"
jq '.profiles["worker-impl"].mcpServers += ["playwright"]' "$reg" >"$w/server.json" || fail "cannot plant the server"
compare "$w/server.json"
[ $? -eq 1 ] || fail "an extra tool server is not refused"
grep -q '^  + server list playwright ' "$w/out" || fail "the refusal names no tool server"
echo "  refused, naming the server;"

echo "EVIDENCE-CLAIM holds"
