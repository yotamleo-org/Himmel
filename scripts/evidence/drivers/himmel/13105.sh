#!/usr/bin/env bash
# evidence: balance-machines.mjs rejects a malformed machine registry, picks the idle secondary machine over a busier primary, refuses when every machine is full, and route.mjs machine turns a T3 thread listing into occupancy and refuses a malformed one with exit 2 and empty stdout.
# verify: feature
# mutate: scripts/lanes/balance-machines.mjs::if (id && ACTIVE_STATUSES.includes(t.status) && t.settled !== true) occupancy[id].activeSlots += 1;
# not-shown: a live T3 thread listing from a running fleet (https://github.com/yotamleo-org/Himmel), which a caller pipes into --threads-file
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

echo '[{"environmentId":"e1","status":"running"},{"environmentId":"e1","status":"starting"},{"environmentId":"e1","status":"idle"}]' >"$d/t.json"
echo '[{"environmentId":"e1"}]' >"$d/badt.json"
rm_() { node scripts/lanes/route.mjs machine "$@"; }
got="$(rm_ pick --config "$d/m.json" --capability node --threads-file "$d/t.json" 2>/dev/null)"
[ "$got" = mac ] || fail "live-picked-$got"
out="$(rm_ pick --config "$d/m.json" --capability node --threads-file "$d/badt.json" 2>/dev/null)"
rc=$?
[ "$rc" = 2 ] || fail "malformed-snapshot-exit-$rc"
[ -z "$out" ] || fail malformed-snapshot-stdout
echo "EVIDENCE-CLAIM holds"
