#!/usr/bin/env bash
# test-wizard-status-multitarget.sh: `himmelctl status` against a state.json carrying two coexisting targets.

set -euo pipefail

unset CLAUDE_CONFIG_DIR

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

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

fixtureRepo="$work/repo"
mkdir -p "$fixtureRepo/scripts/install" "$fixtureRepo/scripts/lib"
cp "$manifest_path" "$fixtureRepo/scripts/install/manifest.json"
mkdir -p "$fixtureRepo/marketplace/plugins/claude-hud/dist"
printf '// fixture stub\n' > "$fixtureRepo/marketplace/plugins/claude-hud/dist/index.js"
statuslineStub_w="$(winpath "$fixtureRepo/marketplace/plugins/claude-hud/dist/index.js")"
fixtureRepo_w="$(winpath "$fixtureRepo")"

targetA="$work/targetA"; mkdir -p "$targetA/.claude"
baselineSettings='{"statusLine":{},"hooks":{"PreToolUse":[]}}'
printf '%s' "$baselineSettings" > "$targetA/.claude/settings.json"

homeDir="$work/home"; mkdir -p "$homeDir/.claude"
export CLAUDE_CONFIG_DIR="$homeDir/.claude"
printf '{"display":{"customLineCommand":"true"}}' > "$homeDir/.claude/claude-hud.json"
printf '%s' "$baselineSettings" > "$homeDir/.claude/settings.json"

cacheDir="$work/cache"; mkdir -p "$cacheDir"
cacheDir_w="$(winpath "$cacheDir")"

runA() {
  write_cache "$cacheDir/install-profile.json" adopter project none "" inline "" lean
  ( cd "$targetA" && HIMMELCTL_REPO_ROOT="$fixtureRepo_w" HIMMELCTL_CACHE_DIR="$cacheDir_w" HIMMEL_LUNA_CONFIG_PATH="$cacheDir_w-luna-config.json" HOME="$homeDir" USERPROFILE="$(winpath "$homeDir")" \
      "$node_bin" "$wizard" status --json --items "$1" )
}

runB() {
  write_cache "$cacheDir/install-profile.json" adopter user none "" inline "" lean
  ( HIMMELCTL_REPO_ROOT="$fixtureRepo_w" HIMMELCTL_CACHE_DIR="$cacheDir_w" HIMMEL_LUNA_CONFIG_PATH="$cacheDir_w-luna-config.json" HOME="$homeDir" USERPROFILE="$(winpath "$homeDir")" \
      "$node_bin" "$wizard" status --json --items "$1" )
}

state_lib="$repo_root/scripts/himmelctl/lib/state.js"
STATE_LIB_PATH="$(winpath "$state_lib")"
export STATE_LIB_PATH
MANIFEST_PATH_W="$fixtureRepo_w/scripts/install/manifest.json"
export MANIFEST_PATH_W

seedTarget() {
  ( cd "$1" && HOME="$homeDir" USERPROFILE="$(winpath "$homeDir")" HIMMELCTL_CACHE_DIR="$cacheDir_w" \
    "$node_bin" -e "
const stateLib = require(process.env.STATE_LIB_PATH);
const manifest = JSON.parse(require('fs').readFileSync(process.env.MANIFEST_PATH_W, 'utf8'));
const answers = {
  role: 'adopter', tier: 'standard', scope: '$2',
  vault: { mode: 'none', path: '' },
  handover: { mode: 'inline', path: '' },
  pluginSet: 'lean', lanes: [], lanesMeaningful: true, alwaysOn: false,
};
const state = stateLib.load();
stateLib.ensureTarget(state, manifest, answers);
stateLib.save(state);
" )
}
seedTarget "$targetA" project || fail "setup: seed run against A failed"
seedTarget "$targetA" user || fail "setup: seed run against B failed"

targetKeys=$(jq -r '.targets | keys[]' "$cacheDir/state.json")
[ "$(echo "$targetKeys" | wc -l)" -eq 2 ] || fail "setup: expected exactly 2 target entries in state.json (got: $targetKeys)"
grepq "$targetKeys" -x 'user' || fail "setup: expected a 'user' target entry (got: $targetKeys)"
targetKeyA=$(echo "$targetKeys" | grep -vx 'user')
[ -n "$targetKeyA" ] || fail "setup: could not identify target A's key"

jq --arg ka "$targetKeyA" '
  .targets[$ka].items["wiring-statusline"].enabled = true |
  .targets["user"].items["wiring-statusline"].enabled = true
' "$cacheDir/state.json" > "$cacheDir/state.json.tmp" && mv "$cacheDir/state.json.tmp" "$cacheDir/state.json"
echo "ok: setup — state.json carries two target entries (A + user), wiring-statusline desired-enabled on both"

sevOf() {
  echo "$1" | jq -r '.items[0].severity'
}

sevA0=$(sevOf "$(runA wiring-statusline)")
sevB0=$(sevOf "$(runB wiring-statusline)")
[ "$sevA0" = "red" ] || fail "case a: expected target A baseline severity=red (got: $sevA0)"
[ "$sevB0" = "red" ] || fail "case a: expected target B baseline severity=red (got: $sevB0)"
echo "ok: case a (baseline) — both A and B read red before either is flipped"

printf '{"statusLine":{"command":"node \\"%s\\""},"hooks":{"PreToolUse":[]}}' "$statuslineStub_w" > "$homeDir/.claude/settings.json"
sevA1=$(sevOf "$(runA wiring-statusline)")
sevB1=$(sevOf "$(runB wiring-statusline)")
[ "$sevA1" = "green" ] || fail "case a: a key in the user settings is in effect for project target A (got A severity: $sevA1)"
[ "$sevB1" = "green" ] || fail "case a: B's own report should read green after its wiring was flipped (got: $sevB1)"
printf '%s' "$baselineSettings" > "$homeDir/.claude/settings.json"
echo "ok: case a — a key in B's (user) settings reads green for A as well, and B's own report updated correctly"

printf '{"statusLine":{"command":"node \\"%s\\""},"hooks":{"PreToolUse":[]}}' "$statuslineStub_w" > "$targetA/.claude/settings.json"
sevB2=$(sevOf "$(runB wiring-statusline)")
sevA2=$(sevOf "$(runA wiring-statusline)")
[ "$sevB2" = "red" ] || fail "case a: flipping A's wiring must NOT change B's report (got B severity: $sevB2)"
[ "$sevA2" = "green" ] || fail "case a: A's own report should read green after its wiring was flipped (got: $sevA2)"
printf '%s' "$baselineSettings" > "$targetA/.claude/settings.json"
echo "ok: case a — toggling A's wiring does not bleed into B's report (B stayed red); A's own report updated correctly (vice versa proven)"

stateBefore=$($_SHA256_CMD -- "$cacheDir/state.json")
userEntryBefore=$(jq -S '.targets["user"]' "$cacheDir/state.json")

outSubA=$(runA "wiring-statusline,jira-cli-dist-build")
countSubA=$(echo "$outSubA" | jq '.items | length')
[ "$countSubA" -eq 2 ] || fail "case b: --items should scope target A's run to exactly 2 items (got $countSubA): $outSubA"
echo "$outSubA" | jq -e '[.items[].id] == ["jira-cli-dist-build","wiring-statusline"]' >/dev/null \
  || fail "case b: --items should scope target A's run to exactly the listed ids (got: $outSubA)"

outSubB=$(runB "wiring-statusline,jira-cli-dist-build")
countSubB=$(echo "$outSubB" | jq '.items | length')
[ "$countSubB" -eq 2 ] || fail "case b: --items should scope target B's run to exactly 2 items (got $countSubB): $outSubB"
echo "$outSubB" | jq -e '[.items[].id] == ["jira-cli-dist-build","wiring-statusline"]' >/dev/null \
  || fail "case b: --items should scope target B's run to exactly the listed ids (got: $outSubB)"
echo "ok: case b — --items subset scoping works independently per target"

runA wiring-statusline >/dev/null
runA "wiring-statusline,jira-cli-dist-build" >/dev/null
stateAfter=$($_SHA256_CMD -- "$cacheDir/state.json")
userEntryAfter=$(jq -S '.targets["user"]' "$cacheDir/state.json")
[ "$stateBefore" = "$stateAfter" ] || fail "case c: state.json changed after a batch of runs against A only (expected zero writes — both targets already had entries)"
[ "$userEntryBefore" = "$userEntryAfter" ] || fail "case c: target B's entry changed after runs against A only"
echo "ok: case c — the other target's state entry (and the whole state.json) is byte-untouched after runs against one target"

echo "PASS"
