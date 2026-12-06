#!/usr/bin/env bash
# test-wizard-status-upgrade.sh: hermetic tests for: himmelctl `status` must reconcile new
# manifest items into an EXISTING state.json, and stop false-redding
# opt-in tools. Mirrors sibling test-wizard-status-*.sh conventions: a fake
# HOME + HIMMELCTL_CACHE_DIR + HIMMELCTL_REPO_ROOT fixture, node launched by
# absolute path, winpath for node.exe's MSYS-path blindness.
#
# Covers:
#   a. UPGRADE: a target's state.json was derived against an OLDER manifest
#      missing an item ('pre-commit-hooks') that a later himmel-update's
#      manifest.json gained. Re-running `status` against the CURRENT
#      (full) manifest (simulating that update) must surface the
#      previously-invisible item in the report instead of silently omitting
#      it, with its genuinely-derived desired/severity (not a stale
#      n/a-forever), computed in memory only (`status` never
#      writes state.json, so the migration is NOT persisted; every
#      already-tracked item's on-disk state stays byte-for-byte untouched).
#   b. OPT-IN: graphify-mcp carries profiles:["luna","all"] like any other
#      luna-profile item, so a luna/all target reads it desired:true even
#      though registering it is a genuinely opt-in, manual step (adopt.sh's
#      --with-graphify). Absent -> severity n/a (informational), not red.
#      Present (registered in ~/.claude.json) -> severity green, same as
#      any other item: the fix only silences the "never opted in" alarm,
#      it does not stop tracking the item.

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

fixtureRepoB="$work/repoB"
mkdir -p "$fixtureRepoB/scripts/install"
cp "$manifest_path" "$fixtureRepoB/scripts/install/manifest.json"
fixtureRepoB_w="$(winpath "$fixtureRepoB")"

targetB="$work/targetB"; mkdir -p "$targetB/.claude"
homeB="$work/homeB"; mkdir -p "$homeB"
cacheB="$work/cacheB"; mkdir -p "$cacheB"
cacheB_w="$(winpath "$cacheB")"

vaultB="$work/vault"
write_cache "$cacheB/install-profile.json" adopter project default-template "$(winpath "$vaultB")" inline "" lean

runStatusB() {
  ( cd "$targetB" && HIMMELCTL_REPO_ROOT="$fixtureRepoB_w" HIMMELCTL_CACHE_DIR="$cacheB_w" HIMMEL_LUNA_CONFIG_PATH="$cacheB_w-luna-config.json" HOME="$homeB" USERPROFILE="$(winpath "$homeB")" \
      "$node_bin" "$wizard" status --items graphify-mcp --json )
}

outB1=$(runStatusB) || fail "case b: status run (graphify-mcp absent) failed"
echo "$outB1" | jq -e '.items[0].desired == true' >/dev/null \
  || fail "case b: graphify-mcp should read desired:true under profile 'all' (got: $outB1)"
echo "$outB1" | jq -e '.items[0].severity == "n/a"' >/dev/null \
  || fail "case b: graphify-mcp absent should read severity n/a (informational, opt-in), not red (got: $outB1)"
echo "$outB1" | jq -e '.items[0].detail | test("opt-in"; "i")' >/dev/null \
  || fail "case b: graphify-mcp's n/a detail should name it as opt-in (got: $outB1)"
echo "$outB1" | jq -e '.items[0].detail | test("does not exist")' >/dev/null \
  || fail "case b: graphify-mcp's n/a detail should still name the underlying probe diagnostic (got: $outB1)"
echo "$outB1" | jq -e '.summary.red == 0' >/dev/null \
  || fail "case b: graphify-mcp absent must not count toward summary.red (got: $outB1)"
echo "ok: case b — graphify-mcp cleanly absent (never opted in) reads n/a, not a false red, and keeps its diagnostic detail"

printf '{not valid json' > "$targetB/.mcp.json"
outB2=$(runStatusB) || fail "case b: status run (graphify-mcp malformed config) failed"
echo "$outB2" | jq -e '.items[0].severity == "red"' >/dev/null \
  || fail "case b: graphify-mcp with an unparseable .mcp.json must stay red, not be swallowed into n/a (got: $outB2)"
echo "$outB2" | jq -e '.items[0].detail | test("cannot read/parse")' >/dev/null \
  || fail "case b: graphify-mcp's red detail (malformed config) should carry the RAW probe diagnostic (got: $outB2)"
echo "$outB2" | jq -e '.items[0].detail | test("opt-in"; "i") | not' >/dev/null \
  || fail "case b: a broken config must NOT read the friendly opt-in message (got: $outB2)"
echo "$outB2" | jq -e '.summary.red == 1' >/dev/null \
  || fail "case b: a broken graphify-mcp config must count toward summary.red (got: $outB2)"
echo "ok: case b — a malformed graphify-mcp config stays red with its raw diagnostic, never silently downgraded"

printf '{"mcpServers":{"graphify":{"command":"graphify-mcp"}}}' > "$targetB/.mcp.json"
graphifyBinDir="$work/graphify-bin"; mkdir -p "$graphifyBinDir"
: > "$graphifyBinDir/graphify-mcp"
chmod +x "$graphifyBinDir/graphify-mcp"
outB3=$(PATH="$graphifyBinDir:$PATH" runStatusB) || fail "case b: status run (graphify-mcp present) failed"
echo "$outB3" | jq -e '.items[0].severity == "green"' >/dev/null \
  || fail "case b: graphify-mcp registered in <targetB>/.mcp.json (project scope) with its registered command 'graphify-mcp' resolvable on PATH should read green (got: $outB3)"
echo "ok: case b — graphify-mcp registered (project-scope .mcp.json) + its registered command resolvable reads green, same as any other present desired item"

echo "PASS"
