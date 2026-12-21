#!/usr/bin/env bash
# evidence: balance-machines.mjs rejects a malformed machine registry, picks the idle secondary machine over a busier primary, and refuses when every machine is full.
# verify: feature
# mutate: scripts/lanes/balance-machines.mjs:93
# not-shown: a live T3 fleet and real station occupancy (https://nodejs.org/api/child_process.html), which S2 wires into fleet-fill
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/balance-machines.mjs ] || fail no-balancer

d="$(mktemp -d "${TMPDIR:?}/ev-13105.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
cat >"$d/m.json" <<'JSON'
[
{"id":"linux","environmentId":"e1","os":"linux","arch":"x86_64","maxSlots":4,"capabilities":["node"],"quotaPool":"pa","enabled":true},
{"id":"mac","environmentId":"e2","os":"macos","arch":"arm64","maxSlots":4,"capabilities":["node"],"quotaPool":"pb","enabled":true}
]
JSON
echo '{"linux":{"activeSlots":3},"mac":{"activeSlots":0}}' >"$d/o.json"
echo '{"linux":{"activeSlots":4},"mac":{"activeSlots":4}}' >"$d/full.json"
echo '[{"id":1}]' >"$d/bad.json"

bm() { node scripts/lanes/balance-machines.mjs "$@"; }
bm validate --config "$d/m.json" >/dev/null 2>&1 || fail valid-config-rejected
bm validate --config "$d/bad.json" >/dev/null 2>&1 && fail bad-config-accepted
got="$(bm pick --config "$d/m.json" --capability node --occupancy-json "$d/o.json" 2>/dev/null)"
[ "$got" = mac ] || fail "picked-$got"
bm pick --config "$d/m.json" --capability node --occupancy-json "$d/full.json" >/dev/null 2>&1
[ $? = 3 ] || fail full-fleet-not-refused
echo "EVIDENCE-CLAIM holds"
