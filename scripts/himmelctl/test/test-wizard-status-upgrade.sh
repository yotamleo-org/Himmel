#!/usr/bin/env bash
# test-wizard-status-upgrade.sh: `himmelctl status` reconciles new manifest items in memory only (state.json is never written) and stops false-redding opt-in tools.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
manifest_path="$repo_root/scripts/install/manifest.json"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
[ -f "$manifest_path" ] || { echo "FAIL: $manifest_path not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
. "$repo_root/scripts/lib/sha256-bin.sh"
[ -n "$_SHA256_CMD" ] || { echo "FAIL: sha256sum or shasum required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

write_cache() {
  cat > "$1" <<JSON
{"role":"$2","tier":"standard","scope":"$3","vault":{"mode":"$4","path":"$5"},"handover":{"mode":"$6","path":"$7"},"pluginSet":"$8","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
}

fixtureRepoA="$work/repoA"
mkdir -p "$fixtureRepoA/scripts/install"
fixtureRepoA_w="$(winpath "$fixtureRepoA")"

targetA="$work/targetA"; mkdir -p "$targetA/.claude"

homeA="$work/homeA"; mkdir -p "$homeA"
cacheA="$work/cacheA"; mkdir -p "$cacheA"
cacheA_w="$(winpath "$cacheA")"

write_cache "$cacheA/install-profile.json" adopter project none "" inline "" lean

"$node_bin" -e "
const fs = require('fs');
const m = JSON.parse(fs.readFileSync('$(winpath "$manifest_path")', 'utf8'));
m.items = m.items.filter((i) => i.id !== 'pre-commit-hooks');
fs.writeFileSync('$fixtureRepoA_w/scripts/install/manifest.json', JSON.stringify(m, null, 2) + '\n');
" || fail "case a setup: failed to write the OLD (item-short) fixture manifest"

state_lib="$repo_root/scripts/himmelctl/lib/state.js"
STATE_LIB_PATH="$(winpath "$state_lib")"
export STATE_LIB_PATH
MANIFEST_A_OLD_W="$fixtureRepoA_w/scripts/install/manifest.json"
export MANIFEST_A_OLD_W
( cd "$targetA" && HOME="$homeA" USERPROFILE="$(winpath "$homeA")" HIMMELCTL_CACHE_DIR="$cacheA_w" \
    "$node_bin" -e "
const stateLib = require(process.env.STATE_LIB_PATH);
const manifest = JSON.parse(require('fs').readFileSync(process.env.MANIFEST_A_OLD_W, 'utf8'));
const answers = {
  role: 'adopter', tier: 'standard', scope: 'project',
  vault: { mode: 'none', path: '' },
  handover: { mode: 'inline', path: '' },
  pluginSet: 'lean', lanes: [], lanesMeaningful: true, alwaysOn: false,
};
const state = stateLib.load();
stateLib.ensureTarget(state, manifest, answers);
stateLib.save(state);
" ) || fail "case a setup: seed state.json derive (old manifest) failed"

targetKeyA=$(jq -r '.targets | keys[0]' "$cacheA/state.json")
if [ -z "$targetKeyA" ] || [ "$targetKeyA" = "null" ]; then
  fail "case a setup: state.json has no derived target key"
fi
jq -e --arg k "$targetKeyA" '.targets[$k].items | has("pre-commit-hooks") | not' "$cacheA/state.json" >/dev/null \
  || fail "case a setup: fixture drift — pre-change state.json should NOT carry pre-commit-hooks yet (got: $(cat "$cacheA/state.json"))"
echo "ok: case a (setup) — seed state.json derived against the OLD manifest never carries pre-commit-hooks"

wiringBefore=$(jq -e --arg k "$targetKeyA" '.targets[$k].items["wiring-pretooluse"].enabled' "$cacheA/state.json")
cp "$cacheA/state.json" "$work/state.json.before-migration" || fail "case a setup: could not snapshot state.json before the migration-surfacing run"

cp "$manifest_path" "$fixtureRepoA/scripts/install/manifest.json"

outA=$( cd "$targetA" && HIMMELCTL_REPO_ROOT="$fixtureRepoA_w" HIMMELCTL_CACHE_DIR="$cacheA_w" HIMMEL_LUNA_CONFIG_PATH="$cacheA_w-luna-config.json" HOME="$homeA" USERPROFILE="$(winpath "$homeA")" \
    "$node_bin" "$wizard" status --json ) \
  || fail "case a: post-upgrade status run failed"

echo "$outA" | jq -e '.items[] | select(.id=="pre-commit-hooks")' >/dev/null \
  || fail "case a: pre-commit-hooks must now appear in the status report (got: $outA)"
echo "$outA" | jq -e '.items[] | select(.id=="pre-commit-hooks") | .desired == true' >/dev/null \
  || fail "case a: pre-commit-hooks should read desired:true under profile core/scope project (got: $outA)"
echo "$outA" | jq -e '.items[] | select(.id=="pre-commit-hooks") | .severity == "red"' >/dev/null \
  || fail "case a: pre-commit-hooks should be ACTIVELY PROBED (severity red — no .pre-commit-config.yaml here), not silently n/a (got: $outA)"
echo "ok: case a — a manifest item gained after the target's last derive is surfaced (probed, not silently n/a) on the very next status run"

jq -e --arg k "$targetKeyA" '.targets[$k].items | has("pre-commit-hooks") | not' "$cacheA/state.json" >/dev/null \
  || fail "case a: status must NOT persist the migration into state.json (got: $(cat "$cacheA/state.json"))"
cmp -s "$work/state.json.before-migration" "$cacheA/state.json" \
  || fail "case a: state.json must be byte-untouched by the migration-surfacing run (before: $(cat "$work/state.json.before-migration") after: $(cat "$cacheA/state.json"))"
echo "ok: case a — the migration is reported in-memory only; state.json is left byte-untouched"

wiringAfter=$(jq -e --arg k "$targetKeyA" '.targets[$k].items["wiring-pretooluse"].enabled' "$cacheA/state.json")
[ "$wiringBefore" = "$wiringAfter" ] \
  || fail "case a: an already-tracked item's enabled flag must survive the (unpersisted) migration unchanged (before=$wiringBefore after=$wiringAfter)"
echo "ok: case a — an already-tracked item's state survives the migration unchanged"

before2=$($_SHA256_CMD -- "$cacheA/state.json")
( cd "$targetA" && HIMMELCTL_REPO_ROOT="$fixtureRepoA_w" HIMMELCTL_CACHE_DIR="$cacheA_w" HIMMEL_LUNA_CONFIG_PATH="$cacheA_w-luna-config.json" HOME="$homeA" USERPROFILE="$(winpath "$homeA")" \
    "$node_bin" "$wizard" status --json >/dev/null ) || fail "case a: second post-upgrade run failed"
after2=$($_SHA256_CMD -- "$cacheA/state.json")
[ "$before2" = "$after2" ] || fail "case a: a second run against an already-migrated target should write nothing further to state.json"
echo "ok: case a — a second run against an already-migrated target is a zero-write no-op"

echo "PASS"
