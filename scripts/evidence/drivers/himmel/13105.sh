#!/usr/bin/env bash
# evidence: balance-machines.mjs rejects a malformed machine registry, picks the idle secondary machine over a busier primary, refuses when every machine is full, and route.mjs machine turns a T3 thread listing into occupancy and refuses a malformed one with exit 2 and empty stdout; machine-advice.mjs names the free machine when this one is busy, and none when the other one is full, stuck, busy, silent or not reachable for T3.
# verify: feature
# mutate: scripts/lanes/machine-advice.mjs::return { ...seen, state: 'free' };
# not-shown: a real second machine over ssh (https://github.com/yotamleo-org/Himmel); a stand-in ssh prints its load and thread listing, a stand-in t3 the machine list
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/balance-machines.mjs ] || fail no-balancer

d="$(mktemp -d "${TMPDIR:?}/ev-13105.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
export HOME="$d" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$d/no-lane-policy.json"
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

unset T3_SEND_BIN T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT
here=11111111-1111-4111-8111-111111111111 there=22222222-2222-4222-8222-222222222222
mkdir -p "$d/home" "$d/t3/userdata" "$d/bin"
echo "$here" >"$d/t3/userdata/environment-id"
printf '#!/bin/sh\ncat "%s/load" "%s/there.json"\n' "$d" "$d" >"$d/bin/ssh"
printf '#!/bin/sh\ncat "%s/t3.json"\n' "$d" >"$d/bin/t3"
chmod +x "$d/bin/ssh" "$d/bin/t3"
cat >"$d/registry.json" <<JSON
[{"id":"here","environmentId":"$here","busyAt":0,"os":"linux","arch":"x86_64","maxSlots":1,"capabilities":["node","shell"],"quotaPool":"q","enabled":true},
{"id":"there","environmentId":"$there","sshAlias":"there","repoPath":"/srv/himmel","os":"macos","arch":"arm64","maxSlots":1,"capabilities":["node","shell"],"quotaPool":"q","enabled":true}]
JSON
advice() {
    echo "$1" >"$d/there.json"
    printf '%s %s\nup 1 day, load average: %s, 0.00, 0.00\n4\n' "${4:-$there}" "$(date +%s)" "${2:-0.50}" >"$d/load"
    echo '[{"environmentId":"'"$there"'","status":"'"${3:-reachable}"'"}]' >"$d/t3.json"
    HOME="$d/home" T3CODE_HOME="$d/t3" HIMMEL_MACHINES_CONFIG="$d/registry.json" PATH="$d/bin:$PATH" node scripts/lanes/machine-advice.mjs advise 2>/dev/null | jq -r '.move.id'
}
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
[ "$(advice '{"threads":[]}')" = there ] || fail free-machine-not-named
[ "$(advice "{\"threads\":[{\"status\":\"running\",\"updatedAt\":\"$now\"}]}")" = null ] || fail full-machine-named
[ "$(advice '{"threads":[{"status":"preparing","updatedAt":"2026-01-01T00:00:00Z"}]}')" = null ] || fail stuck-machine-named
[ "$(advice 'silent')" = null ] || fail silent-machine-named
[ "$(advice '{"threads":[]}' 4.00)" = null ] || fail busy-machine-named
[ "$(advice '{"threads":[]}' 0.50 unreachable)" = null ] || fail unreachable-machine-named
[ "$(advice '{"threads":[]}' 0.50 reachable "$here")" = null ] || fail other-machine-behind-the-ssh-name
echo "EVIDENCE-CLAIM holds"
