#!/usr/bin/env bash
# test-mcp-profile-providers.sh — regression guard for the tokensave
# installer-provisioning removal: no profile may list tokensave-mcp, which is no longer a manifest item.
set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
manifest_path="$repo_root/scripts/install/manifest.json"
lint="$repo_root/scripts/install/manifest-lint.mjs"
profiles_path="$repo_root/.claude/mcp-profiles/profiles.json"
build_profiles="$repo_root/scripts/mcp/build-mcp-profiles.mjs"
[ -f "$manifest_path" ] || { echo "FAIL: $manifest_path not found" >&2; exit 1; }
[ -f "$profiles_path" ] || { echo "FAIL: $profiles_path not found" >&2; exit 1; }
[ -f "$build_profiles" ] || { echo "FAIL: $build_profiles not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }

fail() { echo "FAIL: $1" >&2; exit 1; }
node_bin=$(command -v node)

work=$(mktemp -d "${TMPDIR:-/tmp}/himmel-mcp-profile-providers-test.XXXXXX") || fail "mktemp -d failed"
[ -n "$work" ] || fail "mktemp -d produced an empty path"
trap 'rm -rf "$work"' EXIT

winpath() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) cygpath -m "$1" 2>/dev/null || printf '%s' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

badManifest="$work/manifest-bad-install.json"
jq '(.items[] | select(.id == "qmd-index") | .install) |= (. + {"bogus": true})' \
  "$manifest_path" > "$badManifest"
outC=$(MANIFEST_PATH="$(winpath "$badManifest")" "$node_bin" "$(winpath "$lint")" 2>&1) && \
  fail "case c: manifest-lint should have REJECTED a qmd-index install descriptor with an unknown 'bogus' field, but it exited 0: $outC"
outC_match=$(printf '%s' "$outC" | grep -E "unexpected field" || true)
[ -n "$outC_match" ] \
  || fail "case c: manifest-lint's rejection should name the unexpected field, got: $outC"
echo "ok: case c — a malformed install descriptor (extra field) on a still-live item (qmd-index) is rejected, naming the field"

pluginServerKeys=$( (awk '/const PLUGIN_SERVERS = \{/,/^\};/' "$build_profiles" \
  | grep -oE '^  "?[A-Za-z0-9_-]+"?: *\{' | tr -d ' "{' | tr -d ':' | sort -u) || true)
[ -n "$pluginServerKeys" ] \
  || fail "extracted ZERO keys from build-mcp-profiles.mjs's PLUGIN_SERVERS ($build_profiles) — the extraction pattern is broken, this is NOT a genuinely empty map"
pluginServerKeysCsv=$(printf '%s' "$pluginServerKeys" | paste -sd, -)

checker="$work/check-providers.js"
cat > "$checker" <<'JS'
// Provider invariant: every profiles.json member must resolve to a
// PLUGIN_SERVERS key or the OPERATOR_PROVIDED allow-list (dropped
// the manifest criterion). Hermetic — never reads ~/.claude.json.
const fs = require('fs');
// Machine-local servers the operator registers by hand in ~/.claude.json;
// himmel provisions neither, so they are exempt from the provider check by
// deliberate, reviewed decision rather than by omission.
// `graphify` is DELIBERATELY NOT on this list: it is not operator-provided
// either, and it must fail loudly in a baseline profile (RED control #3);
// it is admitted only in the `graph` profile via ON_DEMAND_PROVIDED below.
const OPERATOR_PROVIDED = ['obsidian-vault', 'onepassword'];
// Opt-in servers himmel's own installer registers in the on-demand registry
// (graphify_register_mcp_on_demand), allowed ONLY in the named profiles. A
// baseline profile such as `minimal` must still never list one: a fresh
// machine has not opted in, so it would resolve to nothing.
const ON_DEMAND_PROVIDED = { graphify: ['graph'] };
// argv[3] (the manifest path) is still passed by callers but deliberately
// unread — the manifest is not a provider source.
const [, , profilesPath, , pluginServerKeysCsv] = process.argv;
const profiles = JSON.parse(fs.readFileSync(profilesPath, 'utf8')).profiles;
const pluginServers = new Set(pluginServerKeysCsv.split(',').filter(Boolean));
const failures = [];
for (const [profile, members] of Object.entries(profiles)) {
  // An empty profile passes the per-member loop below
  // trivially — but build-mcp-profiles.mjs REFUSES to write an empty
  // profile and exits non-zero (the exact failure that forced `minimal` to
  // carry a non-empty ruling in the first place). A distinct
  // failure category so it reads differently from a no-provider member.
  if (members.length === 0) {
    failures.push(`${profile}: has no members — build-mcp-profiles.mjs refuses to write an empty profile and exits non-zero`);
    continue;
  }
  for (const member of members) {
    if (OPERATOR_PROVIDED.includes(member)) continue;
    if ((ON_DEMAND_PROVIDED[member] || []).includes(profile)) continue;
    if (pluginServers.has(member)) continue;
    failures.push(`${profile}: "${member}" has no provider (not in PLUGIN_SERVERS, not OPERATOR_PROVIDED)`);
  }
}
if (failures.length) {
  console.error(failures.join('\n'));
  process.exit(1);
}
console.log('OK: every profile member is provided by PLUGIN_SERVERS or OPERATOR_PROVIDED');
JS

outInv=$("$node_bin" "$(winpath "$checker")" "$(winpath "$profiles_path")" "$(winpath "$manifest_path")" "$pluginServerKeysCsv" 2>&1) \
  || fail "provider invariant: the real profiles.json should satisfy it, got: $outInv"
echo "ok: case invariant — every real profiles.json member resolves to PLUGIN_SERVERS or OPERATOR_PROVIDED"

redProfiles="$work/profiles-red.json"
jq '.profiles.minimal += ["definitely-unprovided-server-xyz"]' "$profiles_path" > "$redProfiles"
outRed=$("$node_bin" "$(winpath "$checker")" "$(winpath "$redProfiles")" "$(winpath "$manifest_path")" "$pluginServerKeysCsv" 2>&1) && \
  fail "RED control: an unprovided, non-allow-listed profile member should have FAILED the checker, but it exited 0: $outRed"
redMatch=$(printf '%s' "$outRed" | grep -F "definitely-unprovided-server-xyz" || true)
[ -n "$redMatch" ] \
  || fail "RED control: the failure should name the unprovided member, got: $outRed"
echo "ok: RED control — an unprovided, non-allow-listed profile member fails the checker, naming it: $outRed"

redEmptyProfiles="$work/profiles-red-empty.json"
jq '.profiles.minimal = []' "$profiles_path" > "$redEmptyProfiles"
outRedEmpty=$("$node_bin" "$(winpath "$checker")" "$(winpath "$redEmptyProfiles")" "$(winpath "$manifest_path")" "$pluginServerKeysCsv" 2>&1) && \
  fail "RED control #2: an empty profile should have FAILED the checker, but it exited 0: $outRedEmpty"
redEmptyMatch=$(printf '%s' "$outRedEmpty" | grep -F "minimal: has no members" || true)
[ -n "$redEmptyMatch" ] \
  || fail "RED control #2: the failure should name the empty profile, got: $outRedEmpty"
echo "ok: RED control #2 — an empty profile fails the checker, naming it: $outRedEmpty"

redGraphifyProfiles="$work/profiles-red-graphify.json"
jq '.profiles.minimal = ["graphify"]' "$profiles_path" > "$redGraphifyProfiles"
outRedGraphify=$("$node_bin" "$(winpath "$checker")" "$(winpath "$redGraphifyProfiles")" "$(winpath "$manifest_path")" "$pluginServerKeysCsv" 2>&1) && \
  fail "RED control #3: minimal:[\"graphify\"] (the reverted ruling) should have FAILED the checker, but it exited 0: $outRedGraphify"
redGraphifyMatch=$(printf '%s' "$outRedGraphify" | grep -F '"graphify" has no provider' || true)
[ -n "$redGraphifyMatch" ] \
  || fail "RED control #3: the failure should name graphify, got: $outRedGraphify"
echo "ok: RED control #3 — minimal:[\"graphify\"] (the reverted ruling) fails the checker, naming it: $outRedGraphify"

redInstallManifest="$work/manifest-red-config-install.json"
jq '.items += [{"id":"fake-config-mcp","probe":{"type":"mcp-registered","server":"fake-config-mcp"},"install":{"type":"config"}}]' \
  "$manifest_path" > "$redInstallManifest"
redInstallProfiles="$work/profiles-red-config-install.json"
jq '.profiles.minimal += ["fake-config-mcp"]' "$profiles_path" > "$redInstallProfiles"
outRedInstall=$("$node_bin" "$(winpath "$checker")" "$(winpath "$redInstallProfiles")" "$(winpath "$redInstallManifest")" "$pluginServerKeysCsv" 2>&1) && \
  fail "RED control #4: an mcp-registered item with a non-provisioning install descriptor should have FAILED the checker, but it exited 0: $outRedInstall"
redInstallMatch=$(printf '%s' "$outRedInstall" | grep -F '"fake-config-mcp" has no provider' || true)
[ -n "$redInstallMatch" ] \
  || fail "RED control #4: the failure should name fake-config-mcp, got: $outRedInstall"
echo "ok: RED control #4 — an mcp-registered item with a config-type install descriptor is not a provider: $outRedInstall"

echo "PASS"
