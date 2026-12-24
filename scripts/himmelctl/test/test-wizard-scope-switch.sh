#!/usr/bin/env bash
# test-wizard-scope-switch.sh: hermetic tests for `himmelctl scope get|status|set <project|user>`.

set -euo pipefail

unset CLAUDE_CONFIG_DIR

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi
}
snapshot_dir() {
  ( cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
      if [ -d "$p" ]; then printf 'dir %s\n' "$p"; else _sha256 "$p"; fi
    done )
}

write_cache() {
  cat > "$1" <<JSON
{"role":"$2","tier":"standard","scope":"$3","vault":{"mode":"$4","path":"$5"},"handover":{"mode":"$6","path":"$7"},"pluginSet":"$8","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
}

repo="$work/repo"; mkdir -p "$repo/scripts/install" "$repo/scripts/lib"
cat > "$repo/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "wire-item",
      "kind": "wiring",
      "scopes": ["project", "user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "settings-key", "file": ".claude/settings.json", "key": "statusLine.command" },
      "install": { "type": "wire", "target": "statusline" },
      "unwire": { "type": "wire", "target": "statusline" },
      "removable": "per-item"
    }
  ]
}
JSON
cat > "$repo/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
settings="$1"
mkdir -p "$(dirname "$settings")"
tmp="${settings}.wire.tmp"
if [ -s "$settings" ]; then
  jq '.statusLine.command = "himmel"' "$settings" > "$tmp"
else
  printf '{}' | jq '.statusLine.command = "himmel"' > "$tmp"
fi
mv "$tmp" "$settings"
SH
cat > "$repo/scripts/lib/unwire-statusline.sh" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "--with-hud-gate" ] && shift
set -euo pipefail
settings="$1"
[ -f "$settings" ] || exit 0
tmp="${settings}.unwire.tmp"
jq 'del(.statusLine)' "$settings" > "$tmp"
mv "$tmp" "$settings"
SH
chmod +x "$repo/scripts/lib/wire-statusline.sh" "$repo/scripts/lib/unwire-statusline.sh"

targetF="$work/targetF"; mkdir -p "$targetF"
cacheF="$work/cacheF"; mkdir -p "$cacheF"
homeF="$work/homeF"; mkdir -p "$homeF"
write_cache "$cacheF/install-profile.json" adopter project none "" inline "" lean
getOut=$( cd "$targetF" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheF")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheF")-luna-config.json" HOME="$homeF" USERPROFILE="$(winpath "$homeF")" \
  "$node_bin" "$wizard" scope get </dev/null )
[ "$getOut" = "project" ] || fail "case f: scope get should print 'project' (got: $getOut)"
statusOut=$( cd "$targetF" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheF")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheF")-luna-config.json" HOME="$homeF" USERPROFILE="$(winpath "$homeF")" \
  "$node_bin" "$wizard" scope status </dev/null )
[ "$statusOut" = "project" ] || fail "case f: scope status should print 'project' (got: $statusOut)"
echo "ok: case f — scope get / scope status print the current scope"

target="$work/target"; mkdir -p "$target"
cache="$work/cache"; mkdir -p "$cache"
home="$work/home"; mkdir -p "$home"
write_cache "$cache/install-profile.json" adopter project none "" inline "" lean
( cd "$target" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache")-luna-config.json" HOME="$home" USERPROFILE="$(winpath "$home")" \
  "$node_bin" "$wizard" ensure --yes </dev/null ) >/dev/null
jq -e '.statusLine.command' "$target/.claude/settings.local.json" >/dev/null \
  || fail "seed: ensure should have wired wire-item into the project settings (got: $(cat "$target/.claude/settings.local.json" 2>/dev/null))"
[ "$(jq '.targets | length' "$cache/state.json")" = "1" ] \
  || fail "seed: state.json should carry exactly one target (the project cwd) (got: $(jq -c '.targets|keys' "$cache/state.json"))"
echo "ok: seed — project-scope install wired (wire-item green, project target persisted)"

switchOut=$( cd "$target" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache")-luna-config.json" HOME="$home" USERPROFILE="$(winpath "$home")" \
  "$node_bin" "$wizard" scope set user --yes </dev/null )
grepq "$switchOut" -F "scope switched 'project' -> 'user'" \
  || fail "case a: expected the switch success line (got: $switchOut)"
[ "$(jq '.statusLine' "$target/.claude/settings.local.json")" = "null" ] \
  || fail "case a: project settings statusLine should be null (unwired) after the switch (got: $(jq -c '.statusLine' "$target/.claude/settings.local.json"))"
[ -f "$home/.claude/settings.json" ] || fail "case a: user settings.json should exist after the switch"
[ "$(jq -r '.statusLine.command' "$home/.claude/settings.json")" = "himmel" ] \
  || fail "case a: user settings statusLine.command should be 'himmel' (wired) after the switch (got: $(cat "$home/.claude/settings.json"))"
echo "ok: case a — project->user switch unwires the old scope and wires the new"
[ "$(jq '.targets | has("user")' "$cache/state.json")" = "true" ] \
  || fail "case b: state.json should have the 'user' target after the switch (got: $(jq -c '.targets|keys' "$cache/state.json"))"
[ "$(jq '.targets | length' "$cache/state.json")" = "1" ] \
  || fail "case b: state.json should have EXACTLY one target (user) — the project key must be deleted (got keys: $(jq -c '.targets|keys' "$cache/state.json"))"
[ "$(jq -r '.targets["user"].items["wire-item"].enabled' "$cache/state.json")" = "true" ] \
  || fail "case b: the user target should have wire-item enabled (got: $(jq -c '.targets["user"].items["wire-item"]' "$cache/state.json"))"
[ "$(jq -r '.scope' "$cache/install-profile.json")" = "user" ] \
  || fail "case b: install-profile scope should be 'user' after the switch (got: $(jq -r '.scope' "$cache/install-profile.json"))"
getAfter=$( cd "$target" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache")-luna-config.json" HOME="$home" USERPROFILE="$(winpath "$home")" \
  "$node_bin" "$wizard" scope get </dev/null )
[ "$getAfter" = "user" ] || fail "case b: scope get should return 'user' after the switch (got: $getAfter)"
echo "ok: case b — state re-keyed to the user scope (project key deleted); recorded scope flipped; scope get returns 'user'"

repoC="$work/repoC"; mkdir -p "$repoC/scripts/install" "$repoC/scripts/lib"
cat > "$repoC/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "wire-item",
      "kind": "wiring",
      "scopes": ["project", "user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "settings-key", "file": ".claude/settings.json", "key": "statusLine.command" },
      "install": { "type": "wire", "target": "statusline" },
      "unwire": { "type": "wire", "target": "statusline" },
      "removable": "per-item"
    },
    {
      "id": "stuck-item",
      "kind": "plugin",
      "scopes": ["project", "user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "settings-key", "file": ".claude/settings.json", "key": "enabledPlugins" },
      "install": { "type": "plugins" },
      "removable": "full-offboard-only"
    }
  ]
}
JSON
cp "$repo/scripts/lib/wire-statusline.sh" "$repoC/scripts/lib/"
cp "$repo/scripts/lib/unwire-statusline.sh" "$repoC/scripts/lib/"
cp "$repo/scripts/lib/settings-write.sh" "$repo/scripts/lib/prim.sh" "$repoC/scripts/lib/"

targetC="$work/targetC"; mkdir -p "$targetC/.claude"
cacheC="$work/cacheC"; mkdir -p "$cacheC"
homeC="$work/homeC"; mkdir -p "$homeC"
write_cache "$cacheC/install-profile.json" adopter project none "" inline "" lean
printf '{"statusLine":{"command":"himmel"},"enabledPlugins":{"foo":"true"}}' > "$targetC/.claude/settings.json"
( cd "$targetC" && HIMMELCTL_CACHE_DIR="$(winpath "$cacheC")" "$node_bin" -e '
  const fs = require("fs"), path = require("path");
  const key = path.resolve(process.cwd());
  const state = { schemaVersion: 1, harness: "claude", targets: { [key]: { profile: "core", scope: "project", items: { "wire-item": { enabled: true }, "stuck-item": { enabled: true } }, lastEnsured: null } } };
  fs.writeFileSync(path.join(process.env.HIMMELCTL_CACHE_DIR, "state.json"), JSON.stringify(state));
' )

snapCBefore=$(snapshot_dir "$work")
set +e
outC=$( cd "$targetC" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheC")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheC")-luna-config.json" HOME="$homeC" USERPROFILE="$(winpath "$homeC")" \
  "$node_bin" "$wizard" scope set user --yes 2>&1 </dev/null ); rcC=$?
set -e
[ "$rcC" -eq 3 ] || fail "case c: fail-closed refusal should exit 3 (got rc=$rcC): $outC"
grepq "$outC" -F 'stuck-item' || fail "case c: the refusal should name stuck-item (got: $outC)"
if grepq "$outC" -F 'wire-item'; then
  fail "case c: the unwireable wire-item must NOT be listed as a fail-closed blocker (got: $outC)"
fi
grepq "$outC" -F 'per-item unwire extension' || fail "case c: the refusal should name the per-item unwire extension (got: $outC)"
grepq "$outC" -i 'both scopes' || fail "case c: the refusal should explain the both-scopes risk (got: $outC)"
[ "$(jq '.targets | has("user")' "$cacheC/state.json")" = "false" ] \
  || fail "case c: state.json must NOT be re-keyed to user on a fail-closed refusal (got: $(jq -c '.targets|keys' "$cacheC/state.json"))"
[ "$(jq -r '.scope' "$cacheC/install-profile.json")" = "project" ] \
  || fail "case c: install-profile scope must stay 'project' (got: $(jq -r '.scope' "$cacheC/install-profile.json"))"
[ "$(jq -r '.statusLine.command' "$targetC/.claude/settings.json")" = "himmel" ] \
  || fail "case c: project settings must be UNCHANGED (wire-item still present)"
[ "$(jq -r '.enabledPlugins.foo' "$targetC/.claude/settings.json")" = "true" ] \
  || fail "case c: project settings must be UNCHANGED (stuck-item still present)"
[ ! -f "$homeC/.claude/settings.json" ] || fail "case c: user settings must NOT be created on a refusal"
snapCAfter=$(snapshot_dir "$work")
[ "$snapCBefore" = "$snapCAfter" ] || fail "case c: fail-closed refusal should make ZERO mutations"
echo "ok: case c — fail-closed names the unhandleable item, excludes the unwireable one, zero mutation"

targetC2="$work/targetC2"; mkdir -p "$targetC2/.claude"
cacheC2="$work/cacheC2"; mkdir -p "$cacheC2"
homeC2="$work/homeC2"; mkdir -p "$homeC2"
write_cache "$cacheC2/install-profile.json" adopter project none "" inline "" lean
printf '{"statusLine":{"command":"himmel"},"enabledPlugins":{"foo":"true"}}' > "$targetC2/.claude/settings.json"
( cd "$targetC2" && HIMMELCTL_CACHE_DIR="$(winpath "$cacheC2")" "$node_bin" -e '
  const fs = require("fs"), path = require("path");
  const key = path.resolve(process.cwd());
  const state = { schemaVersion: 1, harness: "claude", targets: { [key]: { profile: "core", scope: "project", items: { "wire-item": { enabled: true }, "stuck-item": { enabled: true } }, lastEnsured: null } } };
  fs.writeFileSync(path.join(process.env.HIMMELCTL_CACHE_DIR, "state.json"), JSON.stringify(state));
' )

snapC2Before=$(snapshot_dir "$work")
set +e
outC2=$( cd "$targetC2" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheC2")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheC2")-luna-config.json" HOME="$homeC2" USERPROFILE="$(winpath "$homeC2")" \
  "$node_bin" "$wizard" scope set user --dry-run 2>&1 </dev/null ); rcC2=$?
set -e
[ "$rcC2" -eq 3 ] || fail "case c2: --dry-run should still exit 3 on a fail-closed refusal (got rc=$rcC2): $outC2"
grepq "$outC2" -F 'stuck-item' || fail "case c2: the refusal should name stuck-item (got: $outC2)"
snapC2After=$(snapshot_dir "$work")
[ "$snapC2Before" = "$snapC2After" ] || fail "case c2: a --dry-run fail-closed refusal should make ZERO mutations"
echo "ok: case c2 — --dry-run predicting a fail-closed refusal still exits 3"

targetD="$work/targetD"; mkdir -p "$targetD"
cacheD="$work/cacheD"; mkdir -p "$cacheD"
homeD="$work/homeD"; mkdir -p "$homeD"
write_cache "$cacheD/install-profile.json" adopter project none "" inline "" lean
( cd "$targetD" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheD")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheD")-luna-config.json" HOME="$homeD" USERPROFILE="$(winpath "$homeD")" \
  "$node_bin" "$wizard" ensure --yes </dev/null ) >/dev/null
jq -e '.statusLine.command' "$targetD/.claude/settings.local.json" >/dev/null \
  || fail "case d seed: ensure should wire wire-item (got: $(cat "$targetD/.claude/settings.local.json" 2>/dev/null))"

snapDBefore=$(snapshot_dir "$work")
set +e
outD=$( cd "$targetD" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheD")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheD")-luna-config.json" HOME="$homeD" USERPROFILE="$(winpath "$homeD")" \
  "$node_bin" "$wizard" scope set user --dry-run </dev/null ); rcD=$?
set -e
[ "$rcD" -eq 0 ] || fail "case d: --dry-run should exit 0 (got rc=$rcD): $outD"
grepq "$outD" -F 'DRY: unwire wire-item (from project)' \
  || fail "case d: dry-run should preview the unwire of the old scope (got: $outD)"
grepq "$outD" 'DRY:.*wire-statusline' \
  || fail "case d: dry-run should preview the wire of the new scope (got: $outD)"
grepq "$outD" -F 'DRY: re-key state' || fail "case d: dry-run should preview the re-key (got: $outD)"
snapDAfter=$(snapshot_dir "$work")
[ "$snapDBefore" = "$snapDAfter" ] || fail "case d: --dry-run should make ZERO mutations"
[ "$(jq -r '.scope' "$cacheD/install-profile.json")" = "project" ] \
  || fail "case d: install-profile scope must stay 'project' under dry-run"
[ "$(jq '.targets | length' "$cacheD/state.json")" = "1" ] \
  || fail "case d: state.json must stay re-keyed to the project target under dry-run (got: $(jq -c '.targets|keys' "$cacheD/state.json"))"
[ ! -f "$homeD/.claude/settings.json" ] || fail "case d: user settings must NOT be created under dry-run"
[ "$(jq -r '.statusLine.command' "$targetD/.claude/settings.local.json")" = "himmel" ] \
  || fail "case d: project settings must stay wired under dry-run"
echo "ok: case d — --dry-run previews the switch (unwire old, wire new, re-key) and changes nothing"

targetE="$work/targetE"; mkdir -p "$targetE"
cacheE="$work/cacheE"; mkdir -p "$cacheE"
homeE="$work/homeE"; mkdir -p "$homeE"
write_cache "$cacheE/install-profile.json" adopter project none "" inline "" lean
( cd "$targetE" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheE")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheE")-luna-config.json" HOME="$homeE" USERPROFILE="$(winpath "$homeE")" \
  "$node_bin" "$wizard" ensure --yes </dev/null ) >/dev/null
jq -e '.statusLine.command' "$targetE/.claude/settings.local.json" >/dev/null \
  || fail "case e seed: ensure should wire wire-item (got: $(cat "$targetE/.claude/settings.local.json" 2>/dev/null))"

snapEBefore=$(snapshot_dir "$work")
set +e
outE=$( cd "$targetE" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheE")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheE")-luna-config.json" HOME="$homeE" USERPROFILE="$(winpath "$homeE")" \
  "$node_bin" "$wizard" scope set user 2>&1 </dev/null ); rcE=$?
set -e
[ "$rcE" -eq 2 ] || fail "case e: non-interactive scope switch without --yes should exit 2 (got rc=$rcE): $outE"
grepq "$outE" -F 'non-interactive scope switch requires --yes' \
  || fail "case e: expected the requires---yes message (got: $outE)"
snapEAfter=$(snapshot_dir "$work")
[ "$snapEBefore" = "$snapEAfter" ] || fail "case e: a refused non-interactive switch should make ZERO mutations"
echo "ok: case e — non-interactive scope switch without --yes refuses (exit 2), zero mutation"

targetG="$work/targetG"; mkdir -p "$targetG"
wrongG="$work/wrongG";  mkdir -p "$wrongG"
cacheG="$work/cacheG";  mkdir -p "$cacheG"
homeG="$work/homeG";    mkdir -p "$homeG"
write_cache "$cacheG/install-profile.json" adopter project none "" inline "" lean
( cd "$targetG" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheG")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheG")-luna-config.json" HOME="$homeG" USERPROFILE="$(winpath "$homeG")" \
  "$node_bin" "$wizard" ensure --yes </dev/null ) >/dev/null
jq -e '.statusLine.command' "$targetG/.claude/settings.local.json" >/dev/null \
  || fail "case g seed: ensure should wire the project (got: $(cat "$targetG/.claude/settings.local.json" 2>/dev/null))"

snapGBefore=$(snapshot_dir "$work")
set +e
outG=$( cd "$wrongG" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheG")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheG")-luna-config.json" HOME="$homeG" USERPROFILE="$(winpath "$homeG")" \
  "$node_bin" "$wizard" scope set user --yes 2>&1 </dev/null ); rcG=$?
set -e
[ "$rcG" -eq 2 ] || fail "case g: scope set from the wrong dir should exit 2 (got rc=$rcG): $outG"
grepq "$outG" -F 'not the recorded project install' \
  || fail "case g: expected the wrong-directory refusal (got: $outG)"
snapGAfter=$(snapshot_dir "$work")
[ "$snapGBefore" = "$snapGAfter" ] || fail "case g: a wrong-directory refusal should make ZERO mutations"
echo "ok: case g — scope set from the wrong directory fails closed (CWD guard), zero mutation"

repoH="$work/repoH"; mkdir -p "$repoH/scripts/install" "$repoH/scripts/machine-setup"
cat > "$repoH/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "set-item",
      "kind": "plugin",
      "scopes": ["project", "user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "settings-key", "file": ".claude/settings.json", "key": "enabledPlugins.demo@himmel", "expect": true },
      "install": { "type": "plugins" },
      "unwire": { "type": "settings-strip", "file": "~/.claude/settings.json", "keys": ["/enabledPlugins/demo@himmel"] },
      "removable": "per-item"
    }
  ]
}
JSON
cat > "$repoH/scripts/machine-setup/install-plugins.sh" <<'SH'
#!/usr/bin/env bash
[ -z "${STUB_NO_WRITE:-}" ] || exit 0
mkdir -p .claude
printf '{"enabledPlugins":{"demo@himmel":true}}\n' > .claude/settings.json
SH

for mode in writes no-write; do
  targetH="$work/targetH-$mode"; mkdir -p "$targetH"
  cacheH="$work/cacheH-$mode"; mkdir -p "$cacheH"
  homeH="$work/homeH-$mode"; mkdir -p "$homeH/.claude"
  write_cache "$cacheH/install-profile.json" adopter user none "" inline "" lean
  printf '{"enabledPlugins":{"demo@himmel":true}}\n' > "$homeH/.claude/settings.json"
  noWrite=""; [ "$mode" = no-write ] && noWrite=1
  set +e
  outH=$( cd "$targetH" && STUB_NO_WRITE="$noWrite" HIMMELCTL_REPO_ROOT="$(winpath "$repoH")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheH")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheH")-luna-config.json" HOME="$homeH" USERPROFILE="$(winpath "$homeH")" \
    "$node_bin" "$wizard" scope set project --yes 2>&1 </dev/null ); rcH=$?
  set -e
  [ "$rcH" -eq 0 ] || fail "case h ($mode): user->project switch should exit 0 (got rc=$rcH): $outH"
  inProject=$(jq -r '.enabledPlugins["demo@himmel"] // false' "$targetH/.claude/settings.json" 2>/dev/null || echo false)
  inUser=$(jq -r '.enabledPlugins["demo@himmel"] // false' "$homeH/.claude/settings.json" 2>/dev/null || echo false)
  if [ "$mode" = writes ]; then
    [ "$inProject" = true ] || fail "case h: the project must hold the set after the switch: $outH"
    [ "$inUser" = false ] || fail "case h: the user entry is stripped once the project holds the set: $outH"
  else
    [ "$inUser" = true ] || fail "case h2: the user entry must stay while the project lacks the set: $outH"
  fi
done
echo "ok: case h — user->project switch strips user plugin entries only once the project holds them"

targetI="$work/targetI"; mkdir -p "$targetI"
cacheI="$work/cacheI"; mkdir -p "$cacheI"
homeI="$work/homeI"; mkdir -p "$homeI"
write_cache "$cacheI/install-profile.json" adopter project none "" inline "" lean
printf '{"schemaVersion":1,"harness":"claude","targets":{"user":{"items":{"wire-item":{"enabled":true,"overrides":{}}}}}}\n' > "$cacheI/state.json"
runScopeI() {
  ( cd "$targetI" && HIMMELCTL_REPO_ROOT="$(winpath "$repo")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheI")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheI")-luna-config.json" HOME="$homeI" USERPROFILE="$(winpath "$homeI")" \
    "$node_bin" "$wizard" scope set project "$@" 2>&1 </dev/null )
}
mkdir -p "$homeI/.claude"
printf '{"statusLine":{"command":"himmel"}}\n' > "$homeI/.claude/settings.json"
if outJ=$(runScopeI --yes); then rcJ=0; else rcJ=$?; fi
[ "$rcJ" -eq 1 ] || fail "case j: a still-wired user install should exit 1 (got rc=$rcJ): $outJ"
grepq "$outJ" -F 'still wired at user scope: wire-item' || fail "case j: the wired item should be named (got: $outJ)"
jq -e '.targets | has("user")' "$cacheI/state.json" >/dev/null || fail "case j: a still-wired user record must be kept: $outJ"
rm "$homeI/.claude/settings.json"
echo "ok: case j — a user-scope record with wiring still in place is not retired"
if outI=$(runScopeI); then rcI=0; else rcI=$?; fi
[ "$rcI" -eq 2 ] || fail "case i: retiring the surviving record without --yes should exit 2 (got rc=$rcI): $outI"
jq -e '.targets | has("user")' "$cacheI/state.json" >/dev/null || fail "case i: a refused retire must keep the record: $outI"
if outI2=$(runScopeI --yes); then rcI2=0; else rcI2=$?; fi
[ "$rcI2" -eq 0 ] || fail "case i: repeating scope set should exit 0 (got rc=$rcI2): $outI2"
jq -e '.targets | has("user") | not' "$cacheI/state.json" >/dev/null || fail "case i: the surviving user record must be retired: $outI2"
outI3=$(runScopeI --yes)
grepq "$outI3" -F 'nothing to switch' || fail "case i: with no surviving record there is nothing to switch (got: $outI3)"
echo "ok: case i — repeating an interrupted user->project switch retires the surviving user record"

echo "PASS"
