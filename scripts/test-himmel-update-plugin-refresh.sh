#!/usr/bin/env bash
# test-himmel-update-plugin-refresh.sh — hermetic tests for the plugin-refresh step of himmel-update.sh.
# Promise: a refresh never rewrites a registry outside its fake home and never leaves an @himmel plugin silently uninstalled.

set -euo pipefail
unset CLAUDE_CONFIG_DIR
export HIMMEL_UPDATE_VERBOSE=1

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)" || exit 1
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
# shellcheck source=lib/testlib-npm-view-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/testlib-npm-view-stub.sh"
npm_view_stub "$TMP/npm-view" || exit 1
export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
mkdir -p "$HIMMELCTL_CACHE_DIR"
echo '{"targets":{"user":{"items":{"wiring-statusline":{"enabled":true,"overrides":{}},"claude-plugins-pluginSet":{"enabled":true,"overrides":{}}}}}}' > "$HIMMELCTL_CACHE_DIR/state.json"

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }
assert_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_pass "$desc"
    else
        assert_fail "$desc — expected pattern '$pattern', got: $actual"
    fi
}
assert_not_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_fail "$desc — did NOT expect pattern '$pattern', got: $actual"
    else
        assert_pass "$desc"
    fi
}

_repo_counter=0

make_mock_clone() {
    _repo_counter=$((_repo_counter + 1))
    local base="$TMP/repo_${_repo_counter}"
    local bare="$base/upstream.git"
    local clone="$base/checkout"
    mkdir -p "$bare" "$clone"

    git init --bare --quiet "$bare"
    git init --quiet "$clone"
    git -C "$clone" config user.email "test@test.test"
    git -C "$clone" config user.name "Test"
    git -C "$clone" remote add origin "$bare"
    printf 'init\n' > "$clone/file.txt"
    git -C "$clone" add file.txt
    git -C "$clone" commit --quiet -m "init"

    local defbranch
    defbranch=$(git -C "$clone" rev-parse --abbrev-ref HEAD)
    git -C "$clone" push --quiet origin "HEAD:$defbranch" 2>/dev/null
    git -C "$clone" branch --quiet --set-upstream-to="origin/$defbranch" "$defbranch" 2>/dev/null || \
        git -C "$clone" branch --quiet -u "origin/$defbranch" "$defbranch" 2>/dev/null || true

    mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib"
    cp "$SCRIPT" "$clone/scripts/himmel-update.sh"
    local src_scripts; src_scripts="$(dirname "$SCRIPT")"
    mkdir -p "$clone/scripts/himmelctl/lib"
    cp "$src_scripts/himmelctl/lib/state.js" "$src_scripts/himmelctl/lib/helpers.js" "$clone/scripts/himmelctl/lib/"
    cp "$src_scripts/guardrails/lib.sh"        "$clone/scripts/guardrails/lib.sh"
    cp "$src_scripts/lib/cadence-format.sh"    "$clone/scripts/lib/cadence-format.sh"
    cp "$src_scripts/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$src_scripts/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$src_scripts/lib/claude-version.sh"        "$clone/scripts/lib/claude-version.sh"
    cp "$src_scripts/lib/update-channel.sh"        "$clone/scripts/lib/update-channel.sh"
    cp "$src_scripts/lib/plugin-cache-drift.sh"        "$clone/scripts/lib/plugin-cache-drift.sh"
    mkdir -p "$clone/scripts/setup"
    cp "$src_scripts/setup/dedupe-plugin-installs.sh"  "$clone/scripts/setup/dedupe-plugin-installs.sh"
    cp "$src_scripts/lib/prim.sh"                      "$clone/scripts/lib/prim.sh"
    cp "$src_scripts/lib/provenance.sh" "$src_scripts/lib/provenance-identity.sh" "$src_scripts/lib/canon-path.sh" "$clone/scripts/lib/"
    git -C "$clone" add -A
    git -C "$clone" commit --quiet -m "scaffold"
    CHECKOUT_DIR="$clone"
}

make_claude_logging_stub() {
    cat > "$1" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$@" >> "$2"
exit 0
EOF
    chmod +x "$1"
}

make_claude_bump_stub() {
    cat > "$1" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$PWD|\$@" >> "$2"
[ "\$1 \$2" = "plugin update" ] || exit 0
reg="\$HOME/.claude/plugins/installed_plugins.json"
jq --arg k "\$3" --arg s "\$5" --arg v "$3" --arg p "\$PWD" \
    '.plugins[\$k] |= map(if .scope == \$s and (\$s == "user" or .projectPath == \$p) then .version = \$v else . end)' "\$reg" > "\$reg.new" && mv "\$reg.new" "\$reg"
exit 0
EOF
    chmod +x "$1"
}

echo "Test: a same-version @himmel plugin whose copy differs from the checkout is renewed in place"
drift_main_matcher='"matcher": "Bash|mcp__.*[Aa][Gg][Ee][Nn][Tt][-_][Nn][Aa][Tt][Ii][Vv][Ee].*"'
drift_cache_matcher='"matcher": "mcp__.*[Aa][Gg][Ee][Nn][Tt][-_][Nn][Aa][Tt][Ii][Vv][Ee].*"'
make_drift_scenario() {
    make_mock_clone
    mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin"
    cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "himmel",
  "plugins": [
    { "name": "p1", "source": "./plugins/p1" },
    { "name": "same", "source": "./plugins/same" },
    { "name": "remote", "source": { "source": "url", "url": "https://example.invalid/r.git" } },
    { "name": "nosrc" }
  ]
}
EOF
    DRIFT_HOME="$TMP/fake-home-drift-$1"
    mkdir -p "$DRIFT_HOME/.claude/plugins"
    local n tree cache inst=""
    for n in p1 same remote nosrc; do
        cache="$DRIFT_HOME/.claude/plugins/cache/himmel/$n/1.0.0"
        tree="$CHECKOUT_DIR/marketplace/plugins/$n"
        mkdir -p "$tree/.claude-plugin" "$tree/hooks" "$cache"
        printf '{"name":"%s","version":"1.0.0"}\n' "$n" > "$tree/.claude-plugin/plugin.json"
        printf '{ %s }\n' "$drift_main_matcher" > "$tree/hooks/hooks.json"
        cp -R "$tree/." "$cache/"
        [ "$n" = same ] || printf '{ %s }\n' "$drift_cache_matcher" > "$cache/hooks/hooks.json"
        inst="$inst\"$n@himmel\":[{\"scope\":\"user\",\"installPath\":\"$cache\",\"version\":\"1.0.0\"}],"
    done
    printf '{"version":2,"plugins":{%s}}\n' "${inst%,}" > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
    cat > "$DRIFT_HOME/.claude/settings.json" <<'EOF'
{ "enabledPlugins": { "p1@himmel": true, "same@himmel": true, "remote@himmel": true, "nosrc@himmel": true } }
EOF
}
if [ -n "${PRUNE_GUARD_CHILD:-}" ]; then
    make_drift_scenario guard
    guard_cache="$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0"
    jq -n --arg c "$guard_cache" --arg dead "$TMP/wt-gone" '{version:2,plugins:{"p1@himmel":[
        {scope:"user",installPath:$c,version:"1.0.0"},
        {scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}]}}' > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
    make_claude_logging_stub "$TMP/claude-guard-stub" "$TMP/claude-guard.log"
    HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude-guard-stub" \
        CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh >/dev/null 2>&1 || true
    echo "child-fake-home-entries=$(jq -r '[.plugins["p1@himmel"][]] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")"
    exit 0
fi
make_drift_scenario apply
log_drift="$TMP/claude-invocations-drift.log"
: > "$log_drift"
claude_stub_drift="$TMP/claude-logging-stub-drift"
make_claude_logging_stub "$claude_stub_drift" "$log_drift"
rc=0
out_drift=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_drift_content="$(cat "$log_drift")"
if [ "$rc" -eq 0 ]; then assert_pass "drift run completed (rc=$rc)"; else assert_fail "drift run completed (rc=$rc) — out: $out_drift"; fi
assert_not_contains "no plugin is uninstalled for it" "plugin uninstall" "$log_drift_content"
assert_not_contains "and p1 is not installed again" "plugin install p1@himmel" "$log_drift_content"
copy_of() { printf '%s/.claude/plugins/cache/himmel/%s/1.0.0/hooks/hooks.json' "$DRIFT_HOME" "$1"; }
if cmp -s "$CHECKOUT_DIR/marketplace/plugins/p1/hooks/hooks.json" "$(copy_of p1)"; then assert_pass "the copy of p1 equals the checkout"; else assert_fail "the copy of p1 is still old — out: $out_drift"; fi
assert_not_contains "an identical copy is left alone" "renew the installed copy of same@himmel" "$out_drift"
for n in remote nosrc; do
    if grep -qF "$drift_cache_matcher" "$(copy_of "$n")"; then assert_pass "$n, which the checkout does not hold, keeps its copy"; else assert_fail "the copy of $n was changed"; fi
done

echo "Test: check mode names the drifted cache and invokes nothing"
make_drift_scenario check
: > "$log_drift"
out_drift_check=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the drifted plugin" "would renew the installed copy of p1@himmel: hooks/hooks.json" "$out_drift_check"
assert_not_contains "check mode does not list the identical plugin" "would renew the installed copy of same@himmel" "$out_drift_check"
if [ -z "$(cat "$log_drift")" ]; then assert_pass "check mode never invoked claude for the drift"; else assert_fail "check mode invoked claude: $(cat "$log_drift")"; fi
if grep -qF "$drift_cache_matcher" "$(copy_of p1)"; then assert_pass "check mode leaves the copy as it was"; else assert_fail "check mode changed the copy"; fi

echo "Test: --only plugin-refresh runs just the cache repair and returns its outcome"
make_drift_scenario only
: > "$log_drift"
rc=0
out_only=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_only="$(cat "$log_drift")"
if [ "$rc" -eq 0 ]; then assert_pass "--only plugin-refresh succeeds (rc=$rc)"; else assert_fail "--only plugin-refresh rc=$rc — out: $out_only"; fi
if cmp -s "$CHECKOUT_DIR/marketplace/plugins/p1/hooks/hooks.json" "$(copy_of p1)"; then assert_pass "--only plugin-refresh renews the drifted copy"; else assert_fail "--only plugin-refresh left the old copy — out: $out_only"; fi
if [ -z "$log_only" ]; then assert_pass "--only plugin-refresh needs no claude call for it"; else assert_fail "--only plugin-refresh called claude: $log_only"; fi

echo "Test: --only marketplace, the step that runs after a merge, renews the drifted copy too"
make_drift_scenario onlymarket
rc=0
out_market=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only marketplace 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then assert_pass "--only marketplace succeeds (rc=$rc)"; else assert_fail "--only marketplace rc=$rc — out: $out_market"; fi
if cmp -s "$CHECKOUT_DIR/marketplace/plugins/p1/hooks/hooks.json" "$(copy_of p1)"; then assert_pass "--only marketplace renews the drifted copy"; else assert_fail "--only marketplace left the old copy — out: $out_market"; fi

make_drift_scenario lag
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
log_lag_file="$TMP/claude-invocations-lag.log"
: > "$log_lag_file"
claude_stub_lag="$TMP/claude-bump-stub-lag"
make_claude_bump_stub "$claude_stub_lag" "$log_lag_file" 1.0.1
rc=0
out_lag=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_lag" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_lag="$(cat "$log_lag_file")"
if [ "$rc" -eq 0 ]; then assert_pass "version-lag run completed (rc=$rc)"; else assert_fail "version-lag run rc=$rc — out: $out_lag"; fi
assert_contains "(12519) the registry reads the checkout version after the update" "1.0.1" "$(jq -r '.plugins["p1@himmel"][0].version' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")"

make_drift_scenario lagnoop
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
: > "$log_drift"
rc=0
out_lagnoop=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "(12519) an update that leaves the version behind fails the run (rc=$rc)"; else assert_fail "(12519) a no-op update left rc=0 — out: $out_lagnoop"; fi
assert_contains "(12519) the stale marketplace clone is named" "ERROR: p1@himmel (user scope) is still at '1.0.0', not 1.0.1" "$out_lagnoop"

make_drift_scenario lagnewer
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
claude_stub_newer="$TMP/claude-bump-stub-newer"
make_claude_bump_stub "$claude_stub_newer" "$TMP/claude-invocations-newer.log" 1.0.2
rc=0
out_newer=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_newer" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then assert_pass "(12519) an update that lands a version newer than the checkout succeeds (rc=$rc)"; else assert_fail "(12519) a newer-than-checkout update failed the run (rc=$rc) — out: $out_newer"; fi
assert_contains "(12519) a version-behind plugin is updated at user scope, not skipped" "plugin update p1@himmel --scope user" "$log_lag"
assert_not_contains "(12519) a version-behind plugin is updated, never uninstalled" "plugin uninstall" "$log_lag"
assert_not_contains "(12519) an up-to-date plugin is left alone beside it" "same@himmel" "$log_lag"

echo "Test: (12519) version-behind project scopes update in their own checkout, dead worktree entries are pruned"
make_drift_scenario proj
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
wt_live="$TMP/wt-live"; wt_current="$TMP/wt-current"; wt_ahead="$TMP/wt-ahead"; wt_dead="$TMP/wt-gone"
mkdir -p "$wt_live" "$wt_current" "$wt_ahead"
p1_cache="$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0"
jq -n --arg c "$p1_cache" --arg live "$wt_live" --arg cur "$wt_current" --arg ahead "$wt_ahead" --arg dead "$wt_dead" '{version:2,plugins:{
  "p1@himmel":[
    {scope:"user",installPath:$c,version:"1.0.0"},
    {scope:"project",projectPath:$live,installPath:$c,version:"1.0.0"},
    {scope:"project",projectPath:$cur,installPath:$c,version:"1.0.1"},
    {scope:"project",projectPath:$ahead,installPath:$c,version:"1.0.2"},
    {scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}],
  "other@elsewhere":[{scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}]}}' \
    > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
cp "$DRIFT_HOME/.claude/plugins/installed_plugins.json" "$TMP/proj-registry-before.json"
log_proj="$TMP/claude-invocations-proj.log"
: > "$log_proj"
claude_stub_proj="$TMP/claude-pwd-stub"
make_claude_bump_stub "$claude_stub_proj" "$log_proj" 1.0.1
rc_check=0
out_proj_check=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc_check=$?
if [ "$rc_check" -eq 0 ]; then assert_pass "(12519) check mode succeeds (rc=$rc_check)"; else assert_fail "(12519) check mode rc=$rc_check — out: $out_proj_check"; fi
if [ -z "$(cat "$log_proj")" ]; then assert_pass "(12519) check mode invoked no claude command"; else assert_fail "(12519) check mode invoked claude: $(cat "$log_proj")"; fi
if cmp -s "$TMP/proj-registry-before.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"; then assert_pass "(12519) check mode leaves the registry untouched"; else assert_fail "(12519) check mode edited the registry"; fi
rc=0
out_proj=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_proj_content="$(cat "$log_proj")"
if [ "$rc" -eq 0 ]; then assert_pass "(12519) project-scope run completed (rc=$rc)"; else assert_fail "(12519) project-scope run rc=$rc — out: $out_proj"; fi
assert_contains "(12519) the user entry is updated" "|plugin update p1@himmel --scope user" "$log_proj_content"
assert_contains "(12519) a behind project entry is updated from its own checkout" "$wt_live|plugin update p1@himmel --scope project" "$log_proj_content"
assert_not_contains "(12519) a current project entry is left alone" "$wt_current|" "$log_proj_content"
assert_not_contains "(12519) a project entry ahead of the checkout is never downgraded" "$wt_ahead|" "$log_proj_content"
assert_not_contains "(12519) a deleted worktree is never entered" "$wt_dead|" "$log_proj_content"
if [ "$(jq -r --arg d "$wt_dead" '[.plugins["p1@himmel"][] | select(.projectPath == $d)] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")" = 0 ]; then assert_pass "(12519) the deleted worktree's @himmel entry is pruned"; else assert_fail "(12519) the deleted worktree's @himmel entry is still registered"; fi
if [ "$(jq -r '[.plugins["p1@himmel"][]] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")" = 4 ]; then assert_pass "(12519) the user entry and the three live project entries survive the prune"; else assert_fail "(12519) the prune dropped a live entry"; fi
if [ "$(jq -r --arg d "$wt_dead" '[.plugins["other@elsewhere"][] | select(.projectPath == $d)] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")" = 1 ]; then assert_pass "(12519) another marketplace's entry for the same dead path is left alone"; else assert_fail "(12519) the prune touched a non-@himmel entry"; fi
assert_contains "(12519) the prune is announced" "missing path $wt_dead" "$out_proj"
assert_contains "(12519) check mode reports the user update" "would update p1@himmel (user scope: 1.0.0 -> 1.0.1)" "$out_proj_check"
assert_contains "(12519) check mode reports the project update" "would update p1@himmel (project scope at $wt_live: 1.0.0 -> 1.0.1)" "$out_proj_check"
assert_contains "(12519) check mode reports the prune" "would prune @himmel plugin entries for missing path $wt_dead" "$out_proj_check"

echo "Test: (11767) a behind entry of a linked worktree is never updated one claude call at a time"
make_drift_scenario wtcrawl
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
wt_primary="$TMP/wt-primary-adopted"; wt_root="$TMP/wt-linked"; wt_sub="$TMP/wt-submodule"
mkdir -p "$wt_primary/.git/worktrees" "$wt_root" "$wt_sub"
mkdir -p "$wt_primary/.git/modules/worktrees/sub"
printf 'gitdir: %s\n' "$wt_primary/.git/modules/worktrees/sub" > "$wt_sub/.git"
for i in $(seq 1 40); do
    mkdir -p "$wt_root/t3-$i" "$wt_primary/.git/worktrees/t3-$i"
    printf '%s\n' "$wt_root/t3-$i/.git" > "$wt_primary/.git/worktrees/t3-$i/gitdir"
    printf '../..\n' > "$wt_primary/.git/worktrees/t3-$i/commondir"
    printf 'gitdir: %s\n' "$wt_primary/.git/worktrees/t3-$i" > "$wt_root/t3-$i/.git"
done
wt_cache="$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0"
jq -n --arg c "$wt_cache" --arg prim "$wt_primary" --arg root "$wt_root" --arg sub "$wt_sub" '{version:2,plugins:{"p1@himmel":(
  [{scope:"user",installPath:$c,version:"1.0.0"},{scope:"project",projectPath:$prim,installPath:$c,version:"1.0.0"},{scope:"project",projectPath:$sub,installPath:$c,version:"1.0.0"}]
  + [range(1;41) | {scope:"project",projectPath:($root + "/t3-" + (. | tostring)),installPath:$c,version:"1.0.0"}])}}' \
    > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
log_wt="$TMP/claude-invocations-wt.log"
: > "$log_wt"
claude_stub_wt="$TMP/claude-wt-stub"
make_claude_bump_stub "$claude_stub_wt" "$log_wt" 1.0.1
out_wt_check=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
rc=0
out_wt=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_wt_content="$(cat "$log_wt")"
if [ "$rc" -eq 0 ]; then assert_pass "(11767) the run with 40 linked-worktree entries completed (rc=$rc)"; else assert_fail "(11767) rc=$rc — out: $out_wt"; fi
assert_contains "(11767) the user entry is updated" "|plugin update p1@himmel --scope user" "$log_wt_content"
assert_contains "(11767) the primary checkout's project entry is updated" "$wt_primary|plugin update p1@himmel --scope project" "$log_wt_content"
assert_not_contains "(11767) no linked worktree is entered" "$wt_root" "$log_wt_content"
assert_contains "(11767) a submodule checkout (its .git file is no linked worktree) is still updated" "$wt_sub|plugin update p1@himmel --scope project" "$log_wt_content"
if [ "$(wc -l < "$log_wt" | tr -d ' ')" = 3 ]; then assert_pass "(11767) exactly three claude calls (user, primary, submodule), not one per worktree"; else assert_fail "(11767) claude calls: $(wc -l < "$log_wt")"; fi
if [ "$(printf '%s\n' "$out_wt" | grep -c 'prune @himmel plugin entries for linked worktree')" = 40 ]; then assert_pass "(12969) apply mode prunes the 40 linked-worktree entries before the refresh loop"; else assert_fail "(12969) the 40 linked-worktree prune lines are missing — out: $out_wt"; fi
assert_not_contains "(12969) nothing is left to skip after the prune" "skipped 40 behind project entries" "$out_wt"
if [ "$(jq '[.plugins["p1@himmel"][]] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")" = 3 ]; then assert_pass "(12969) the registry keeps the user, primary and submodule entries"; else assert_fail "(12969) registry after the prune: $(cat "$DRIFT_HOME/.claude/plugins/installed_plugins.json")"; fi
assert_contains "(11767) check mode still names the prune command" "dedupe-plugin-installs.sh --prune-worktrees --apply" "$out_wt_check"
n_bak_wt="$(find "$DRIFT_HOME/.claude/plugins" -name '*.bak-*' | wc -l | tr -d ' ')"
out_wt2=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || true
assert_not_contains "(12969 n) a second run has nothing to prune" "prune @himmel plugin entries" "$out_wt2"
if [ "$(find "$DRIFT_HOME/.claude/plugins" -name '*.bak-*' | wc -l | tr -d ' ')" = "$n_bak_wt" ]; then assert_pass "(12969 n) and writes no further backup"; else assert_fail "(12969 n) a second run wrote a backup"; fi
assert_contains "(11767) check mode reaches plugin-refresh and counts the skipped worktree entries" "skipped 40 behind project entries of linked worktrees" "$out_wt_check"
assert_not_contains "(11767) skipped-only behind entries suppress the everything-is-current line" "every @himmel plugin is current" "$out_wt_check"
assert_not_contains "(11767) check mode lists no per-worktree update" "$wt_root" "$(printf '%s\n' "$out_wt_check" | grep 'would update' || true)"

echo "Test: (12519) installed scopes still refresh without user enablement"
for setting in empty absent; do
    cp "$TMP/proj-registry-before.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
    settings="$DRIFT_HOME/.claude/settings.json"
    if [ "$setting" = empty ]; then
        printf '{}\n' > "$settings"
        args=(--only plugin-refresh)
    else
        rm -f "$settings"
        args=()
    fi
    : > "$log_proj"
    rc=0
    out_unset=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" \
        CLAUDE_USER_SETTINGS="$settings" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "${args[@]+"${args[@]}"}" 2>&1) || rc=$?
    if [ "$rc" = 0 ] && jq -e --arg live "$wt_live" --arg dead "$wt_dead" '
        .plugins["p1@himmel"] |
        any(.scope == "user" and .version == "1.0.1") and
        any(.projectPath == $live and .version == "1.0.1") and
        all(.projectPath != $dead)' "$DRIFT_HOME/.claude/plugins/installed_plugins.json" >/dev/null; then
        assert_pass "(12519) $setting settings: updated user and live project, pruned dead project"
    else
        assert_fail "(12519) $setting settings: incomplete refresh (rc=$rc) — $out_unset"
    fi
    assert_not_contains "(12519) $setting settings: no reinstall" "plugin uninstall" "$(cat "$log_proj")"
    if [ -f "$settings" ] && ! jq -e 'has("enabledPlugins") | not' "$settings" >/dev/null; then
        assert_fail "(12519) $setting settings: wrote user enablement"
    fi
done

echo "Test: (12519) a failed update is loud, fails the run and the others still run"
make_drift_scenario projfail
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
jq -n --arg c "$p1_cache" --arg live "$wt_live" '{version:2,plugins:{"p1@himmel":[
    {scope:"user",installPath:$c,version:"1.0.0"},
    {scope:"project",projectPath:$live,installPath:$c,version:"1.0.0"}]}}' > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
: > "$log_proj"
claude_stub_projfail="$TMP/claude-update-failing-stub"
cat > "$claude_stub_projfail" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$PWD|\$@" >> "$log_proj"
case "\$*" in *"--scope user"*) exit 1 ;; esac
exit 0
EOF
chmod +x "$claude_stub_projfail"
rc=0
out_projfail=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_projfail" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "(12519) a failed update fails --only plugin-refresh (rc=$rc)"; else assert_fail "(12519) a failed update left rc=0 — out: $out_projfail"; fi
assert_contains "(12519) the failure names the plugin and scope" "ERROR: update of p1@himmel (user scope) failed" "$out_projfail"
assert_contains "(12519) the project scope is still updated" "$wt_live|plugin update p1@himmel --scope project" "$(cat "$log_proj")"

echo "Test: (12519) a prune that cannot write the registry is loud and fails the run"
make_drift_scenario prunefail
jq -n --arg c "$p1_cache" --arg dead "$wt_dead" '{version:2,plugins:{"p1@himmel":[
    {scope:"user",installPath:$c,version:"1.0.0"},
    {scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}],"junk@himmel":"not-a-list"}}' > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
rc=0
out_prunefail=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "(12519) a failed prune fails --only plugin-refresh (rc=$rc)"; else assert_fail "(12519) a failed prune left rc=0 — out: $out_prunefail"; fi
assert_contains "(12519) the failed prune is named" "ERROR: could not prune dead project entries" "$out_prunefail"

echo "Test: (12519) the prune keeps other marketplaces exactly as they were and the registry file mode"
make_drift_scenario prunekeep
jq -n --arg c "$DRIFT_HOME/.claude/plugins/cache/himmel/same/1.0.0" --arg dead "$wt_dead" '{version:2,plugins:{
    "same@himmel":[{scope:"user",installPath:$c,version:"1.0.0"},{scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}],
    "lone@himmel":[{scope:"project",projectPath:$dead,installPath:$c,version:"1.0.0"}],
    "empty@himmel":[],
    "other@elsewhere":[]}}' > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
chmod 600 "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
rc=0
out_prunekeep=$(HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
reg_keep="$DRIFT_HOME/.claude/plugins/installed_plugins.json"
if [ "$rc" -eq 0 ]; then assert_pass "(12519) the keep-others prune run completed (rc=$rc)"; else assert_fail "(12519) the keep-others prune run rc=$rc — out: $out_prunekeep"; fi
assert_contains "(12519) another marketplace's empty list is kept as it was" '^\[\]$' "$(jq -c '.plugins["other@elsewhere"]' "$reg_keep")"
assert_contains "(12519) an @himmel key that was already empty is kept as it was" '^\[\]$' "$(jq -c '.plugins["empty@himmel"]' "$reg_keep")"
assert_contains "(12519) an @himmel key the prune emptied is dropped" "false" "$(jq -r 'has("plugins") and (.plugins | has("lone@himmel"))' "$reg_keep")"
assert_contains "(12519) the live user entry survives" "1" "$(jq -r '[.plugins["same@himmel"][]] | length' "$reg_keep")"
reg_mode="$(stat -c %a "$reg_keep" 2>/dev/null || stat -f %Lp "$reg_keep")"
if [ "$reg_mode" = 600 ]; then assert_pass "(12519) the registry keeps its file mode across the rewrite"; else assert_fail "(12519) the registry mode changed to $reg_mode"; fi

drift_new() {
    make_drift_scenario "$1"
    p1t="$CHECKOUT_DIR/marketplace/plugins/p1"; p1c="$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0"
    samet="$CHECKOUT_DIR/marketplace/plugins/same"; samec="$DRIFT_HOME/.claude/plugins/cache/himmel/same/1.0.0"
}
drift_p1_equal() { cp "$p1t/hooks/hooks.json" "$p1c/hooks/hooks.json"; }
drift_put() {
    mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1"
}
drift_run() {
    : > "$log_drift"
    rc_d=0
    out_d=$(env "$@" HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" \
          CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc_d=$?
    log_d="$(cat "$log_drift")"
}
drift_same_alone() {
    assert_contains "$1 (the refresh ran)" "renew the installed copy of p1@himmel" "$out_d"
    assert_not_contains "$1" "same@himmel" "$out_d"
}

echo "Test: (11344-d1) a same-version commands/ change is brought over once"
drift_new d1; drift_p1_equal
drift_put "$p1t/commands/c.md" new; drift_put "$p1c/commands/c.md" old
drift_run
if cmp -s "$p1t/commands/c.md" "$p1c/commands/c.md"; then assert_pass "(11344-d1) the cache carries the checkout's commands/c.md"; else assert_fail "(11344-d1) cache still differs — out: $out_d"; fi
drift_run
assert_contains "(11344-d1) a second run has nothing to do" "every @himmel plugin is current" "$out_d"

echo "Test: (11344-d2) install artifacts are no difference"
drift_new d2
drift_put "$samec/node_modules/x/index.js" x
drift_run
drift_same_alone "(11344-d2) a cache-only node_modules/ is ignored"
drift_new d2b
drift_put "$samec/skills/s/__pycache__/y.pyc" y
drift_run
drift_same_alone "(11344-d2b) a cache-only __pycache__/ under skills/ is ignored"

echo "Test: (11344-d3) a file the checkout deleted leaves the cache"
drift_new d3; drift_p1_equal
drift_put "$p1c/bin/old" gone
drift_run
if [ ! -e "$p1c/bin/old" ] && [ "$rc_d" -eq 0 ]; then assert_pass "(11344-d3) the cache no longer has bin/old"; else assert_fail "(11344-d3) bin/old stays (rc=$rc_d) — out: $out_d"; fi

echo "Test: (11344-d10) removing a space-prefixed extra never takes its ignored namesake"
drift_new d10; drift_p1_equal
drift_put "$p1t/.gitignore" kp.txt; drift_put "$p1c/.gitignore" kp.txt
drift_put "$p1c/kp.txt" runtime; drift_put "$p1c/ kp.txt" extra
drift_run
if [ -f "$p1c/kp.txt" ] && [ ! -e "$p1c/ kp.txt" ]; then assert_pass "(11344-d10) only the space-prefixed extra is removed"; else assert_fail "(11344-d10) wrong file removed (rc=$rc_d) — out: $out_d"; fi

echo "Test: (11344-d5) a gitignored runtime file is left alone"
drift_new d5
drift_put "$samet/.gitignore" cache/; drift_put "$samec/.gitignore" cache/
drift_put "$samet/cache/kp.json" one; drift_put "$samec/cache/kp.json" two
drift_run
drift_same_alone "(11344-d5) an ignored file differing is no drift"

echo "Test: (11344-d6) an incomplete compare changes nothing and fails the run"
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP: (11344-d6) running as root"
else
    drift_new d6; drift_p1_equal
    drift_put "$p1c/bin/keep" keep
    drift_put "$p1t/scripts/x.sh" x
    chmod 000 "$p1t/scripts"
    drift_run
    chmod 755 "$p1t/scripts"
    assert_contains "(11344-d6) the failed compare is named" "ERROR: p1@himmel: .* cannot be compared with the checkout" "$out_d"
    if [ "$rc_d" -ne 0 ]; then assert_pass "(11344-d6) the run fails (rc=$rc_d)"; else assert_fail "(11344-d6) rc=0 — out: $out_d"; fi
    if [ -f "$p1c/bin/keep" ]; then assert_pass "(11344-d6) nothing is removed from the cache"; else assert_fail "(11344-d6) a cache file was removed"; fi
fi

echo "Test: (11344-d7) Claude Code's own cache files are left alone"
drift_new d7
drift_put "$samec/.orphaned_at" 1; drift_put "$samec/.in_use/4242" 1
drift_run
drift_same_alone "(11344-d7) .orphaned_at and .in_use/ are no drift"

echo "Test: (11344-d8) a file the checkout added is delivered"
drift_new d8; drift_p1_equal
drift_put "$p1t/commands/new.md" new
drift_run
assert_not_contains "(11344-d8) it is not reported as a failed compare" "cannot be compared" "$out_d"
if [ -f "$p1c/commands/new.md" ]; then assert_pass "(11344-d8) the cache has the new file"; else assert_fail "(11344-d8) new file missing — out: $out_d"; fi

echo "Test: (11344-d9) a UTF-8 locale does not disturb the set compare"
d9_locales="$(locale -a 2>/dev/null)" || d9_locales=""
if grep -qix -E 'en_US\.utf-?8' <<<"$d9_locales"; then
    drift_new d9
    for d9_d in "$samet" "$samec"; do
        drift_put "$d9_d/skills/s/SKILL.md" s; drift_put "$d9_d/skills/s/references/r.md" r
    done
    drift_run LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
    drift_same_alone "(11344-d9) mixed-case siblings are no drift under en_US.UTF-8"
else
    echo "  SKIP: (11344-d9) no en_US.UTF-8 locale"
fi

echo "Test: (11344-d11) a missing compare lib is loud, fails the run and touches no plugin"
drift_new d11
rm -f "$CHECKOUT_DIR/scripts/lib/plugin-cache-drift.sh"
drift_run
assert_contains "(11344-d11) the missing lib is named" "ERROR: scripts/lib/plugin-cache-drift.sh is missing" "$out_d"
if [ "$rc_d" -ne 0 ]; then assert_pass "(11344-d11) the run fails (rc=$rc_d)"; else assert_fail "(11344-d11) rc=0 — out: $out_d"; fi
if [ -z "$log_d" ]; then assert_pass "(11344-d11) no plugin is uninstalled or installed"; else assert_fail "(11344-d11) claude was invoked: $log_d"; fi
echo "Test: an enabled @himmel plugin the marketplace declares but that is NOT installed gets installed"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin"
cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "himmel",
  "plugins": [
    {"name": "sample-plugin", "source": "./plugins/sample-plugin"},
    {"name": "off-by-choice", "source": "./plugins/off-by-choice"}
  ]
}
EOF
fake_home_inst="$TMP/fake-home-install"
mkdir -p "$fake_home_inst/.claude/plugins"
cat > "$fake_home_inst/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "sample-plugin@himmel": true,
    "off-by-choice@himmel": false,
    "ghost@nowhere": true
  }
}
EOF
printf '%s\n' '{"version":2,"plugins":{}}' > "$fake_home_inst/.claude/plugins/installed_plugins.json"
log_inst="$TMP/claude-invocations-inst.log"
: > "$log_inst"
claude_stub_inst="$TMP/claude-logging-stub-inst"
make_claude_logging_stub "$claude_stub_inst" "$log_inst"
out_inst=$(HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
log_inst_content="$(cat "$log_inst")"
if [ -z "$log_inst_content" ]; then
    assert_pass "check mode: never invoked claude to install"
else
    assert_fail "check mode: never invoked claude to install — log: $log_inst_content"
fi
assert_contains "check mode lists the missing enabled @himmel plugin" "would install:.*sample-plugin@himmel\|      sample-plugin@himmel" "$out_inst"
out_inst=$(HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
log_inst_content="$(cat "$log_inst")"
assert_contains "installs the enabled @himmel plugin that is not installed" "plugin install sample-plugin@himmel" "$log_inst_content"
assert_not_contains "never installs a plugin the user left disabled" "plugin install off-by-choice@himmel" "$log_inst_content"
assert_not_contains "never installs a non-@himmel plugin" "plugin install ghost@nowhere" "$log_inst_content"

mkdir -p "$TMP/no-snapshot-bin"
cat > "$TMP/no-snapshot-bin/mktemp" <<EOF
#!/usr/bin/env bash
case "\$*" in *.before.*) exit 1 ;; esac
exec "$(command -v mktemp)" "\$@"
EOF
chmod +x "$TMP/no-snapshot-bin/mktemp"
: > "$log_inst"
out_inst=$(PATH="$TMP/no-snapshot-bin:$PATH" HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "a failed settings snapshot is said" "could not snapshot" "$out_inst"
assert_not_contains "a failed settings snapshot installs nothing" "plugin install sample-plugin@himmel" "$(cat "$log_inst")"

echo "Test: an empty installed_plugins.json is unreadable state, not 'nothing installed'"
: > "$fake_home_inst/.claude/plugins/installed_plugins.json"
: > "$log_inst"
out_inst=$(HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
log_inst_content="$(cat "$log_inst")"
assert_not_contains "empty installed state installs nothing" "plugin install sample-plugin@himmel" "$log_inst_content"

echo "Test: a plugin only a shipped profile enables is installed too"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin" "$CHECKOUT_DIR/scripts/lanes"
cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "himmel",
  "plugins": [
    {"name": "find-docs", "source": "./plugins/find-docs"},
    {"name": "from-base", "source": "./plugins/from-base"},
    {"name": "from-floor", "source": "./plugins/from-floor"},
    {"name": "in-no-profile", "source": "./plugins/in-no-profile"},
    {"name": "user-disabled", "source": "./plugins/user-disabled"}
  ]
}
EOF
cat > "$CHECKOUT_DIR/scripts/lanes/plugin-profiles.json" <<'EOF'
{
  "floor": ["from-floor@himmel"],
  "base": ["from-base@himmel"],
  "profiles": {
    "operator": null,
    "user": {"enable": ["find-docs@himmel", "ghost@nowhere", "user-disabled@himmel"]}
  }
}
EOF
fake_home_prof="$TMP/fake-home-profile"
mkdir -p "$fake_home_prof/.claude/plugins"
printf '%s\n' '{"enabledPlugins":{"user-disabled@himmel":false}}' > "$fake_home_prof/.claude/settings.json"
printf '%s\n' '{"version":2,"plugins":{}}' > "$fake_home_prof/.claude/plugins/installed_plugins.json"
log_prof="$TMP/claude-invocations-profile.log"
: > "$log_prof"
claude_stub_prof="$TMP/claude-logging-stub-profile"
make_claude_logging_stub "$claude_stub_prof" "$log_prof"
out_prof=$(HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" \
      CLAUDE_USER_SETTINGS="$fake_home_prof/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the profile-enabled plugin" "      find-docs@himmel" "$out_prof"
assert_not_contains "check mode installs nothing" "plugin install" "$(cat "$log_prof")"
: > "$log_prof"
rc_prof=0
out_prof=$(HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" \
      CLAUDE_USER_SETTINGS="$fake_home_prof/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc_prof=$?
if [ "$rc_prof" -eq 0 ]; then
    assert_pass "profile apply run exits 0"
else
    assert_fail "profile apply run exited $rc_prof: $out_prof"
fi
log_prof_content="$(cat "$log_prof")"
assert_contains "installs the plugin only a profile enables" "plugin install find-docs@himmel" "$log_prof_content"
assert_contains "installs a base-enabled plugin" "plugin install from-base@himmel" "$log_prof_content"
assert_contains "installs a floor plugin" "plugin install from-floor@himmel" "$log_prof_content"
assert_not_contains "never installs a plugin no profile or setting enables" "plugin install in-no-profile@himmel" "$log_prof_content"
assert_not_contains "never installs a non-@himmel profile entry" "plugin install ghost@nowhere" "$log_prof_content"
assert_not_contains "a profile never overrides an explicit false in settings" "plugin install user-disabled@himmel" "$log_prof_content"

printf '%s\n' '{not json' > "$CHECKOUT_DIR/scripts/lanes/plugin-profiles.json"
printf '%s\n' '{"enabledPlugins":{"in-no-profile@himmel":true}}' > "$fake_home_prof/.claude/settings.json"
: > "$log_prof"
rc_prof=0
out_prof=$(HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" \
      CLAUDE_USER_SETTINGS="$fake_home_prof/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc_prof=$?
if [ "$rc_prof" -eq 0 ]; then
    assert_pass "corrupt-registry run exits 0"
else
    assert_fail "corrupt-registry run exited $rc_prof: $out_prof"
fi
log_prof_content="$(cat "$log_prof")"
assert_contains "a corrupt profile registry still installs the settings-enabled plugin" "plugin install in-no-profile@himmel" "$log_prof_content"
assert_not_contains "a corrupt profile registry adds no profile plugin" "plugin install find-docs@himmel" "$log_prof_content"

echo "Test: (12777) enablement cleanup survives an interrupted install and keeps concurrent edits"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin" "$CHECKOUT_DIR/scripts/lanes"
printf '%s\n' '{"name":"himmel","plugins":[{"name":"p-one","source":"./plugins/p-one"},{"name":"p-two","source":"./plugins/p-two"}]}' \
    > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json"
printf '%s\n' '{"floor":[],"base":["p-one@himmel","p-two@himmel"],"profiles":{}}' > "$CHECKOUT_DIR/scripts/lanes/plugin-profiles.json"
mkdir -p "$TMP/unrecorded-cache"
make_enabling_stub() {
    cat > "$1" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
case "\$*" in "plugin install "*) ;; *) exit 0 ;; esac
s="\$HOME/.claude/settings.json"
r="\$HOME/.claude/plugins/installed_plugins.json"
jq --arg k "\$3" '.plugins[\$k] = [{scope:"user",installPath:"/x/1.0.0",version:"1.0.0"}]' "\$r" > "\$r.new" && mv "\$r.new" "\$r"
jq --arg k "\$3" '.enabledPlugins[\$k] = true' "\$s" > "\$s.new" && mv "\$s.new" "\$s"
$2
EOF
    chmod +x "$1"
}
enable_home() {
    EN_HOME="$TMP/fake-home-enable-$1"
    mkdir -p "$EN_HOME/.claude/plugins"
    printf '%s\n' '{"theme":"dark"}' > "$EN_HOME/.claude/settings.json"
    printf '%s\n' '{"version":2,"plugins":{}}' > "$EN_HOME/.claude/plugins/installed_plugins.json"
}
enable_run() {
    HOME="$EN_HOME" HIMMELCTL_CACHE_DIR="$TMP/unrecorded-cache" HIMMEL_UPDATE_CLAUDE_BIN="$1" \
        CLAUDE_USER_SETTINGS="$EN_HOME/.claude/settings.json" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1 || true
}
# shellcheck disable=SC2016
make_enabling_stub "$TMP/stub-kill" 'kill -KILL "$PPID"'
make_enabling_stub "$TMP/stub-ok" 'exit 0'
enable_home interrupted
enable_run "$TMP/stub-kill" >/dev/null
assert_contains "(12777) the interrupted run left the side effect behind" "p-one@himmel" "$(jq -c '.enabledPlugins // {}' "$EN_HOME/.claude/settings.json")"
out_en=$(enable_run "$TMP/stub-ok")
assert_contains "(12777) the healed key is named" "will revert p-one@himmel" "$out_en"
if jq -e '(has("enabledPlugins") | not) and .theme == "dark"' "$EN_HOME/.claude/settings.json" >/dev/null; then
    assert_pass "(12777) the next run heals the installed plugin's enablement"
else
    assert_fail "(12777) enablement left behind: $(cat "$EN_HOME/.claude/settings.json") — out: $out_en"
fi
if [ ! -e "$EN_HOME/.claude/settings.json.himmel-pending-strip" ]; then assert_pass "(12777) the finished cleanup is not queued again"; else assert_fail "(12777) the cleanup record is still there"; fi
# shellcheck disable=SC2016
make_enabling_stub "$TMP/stub-edit" 'jq --arg k "$3" '\''.userEdit = "kept" | if $k == "p-one@himmel" then .enabledPlugins[$k] = false else . end'\'' "$s" > "$s.new" && mv "$s.new" "$s"'
enable_home concurrent
out_en=$(enable_run "$TMP/stub-edit")
if jq -e '.enabledPlugins == {"p-one@himmel": false} and .userEdit == "kept" and .theme == "dark"' "$EN_HOME/.claude/settings.json" >/dev/null; then
    assert_pass "(12777) a choice made during the install survives the cleanup"
else
    assert_fail "(12777) concurrent edit lost: $(cat "$EN_HOME/.claude/settings.json") — out: $out_en"
fi

echo "Test: (14389) a plugin the update installs is one the uninstall removes"
record_lib="$(dirname "$SCRIPT")/lib"
record_home() {
    enable_home "$1"
    printf '%s\n' '{"himmel":{"source":{"source":"directory","path":"/x/marketplace"}}}' > "$EN_HOME/.claude/plugins/known_marketplaces.json"
}
record_verdicts() {
    # shellcheck disable=SC2016
    HOME="$EN_HOME" bash -c '. "$1/provenance.sh" && . "$1/provenance-identity.sh" && . "$1/provenance-read.sh" || exit 1
        prov_read_load >/dev/null
        prov_read_units --kind plugin | while IFS= read -r u; do printf "%s=%s\n" "$(printf "%s" "$u" | jq -r .unit)" "$(prov_read_verdict "$u")"; done
        prov_read_cleanup' _ "$record_lib"
}
record_home recorded
# shellcheck disable=SC2016
HOME="$EN_HOME" bash -c '. "$1/provenance.sh" && prov_record register marketplace "$HOME/.claude/settings.json" --unit himmel --scope user --class code --row marketplaces --field preexisted=false --writer test' _ "$record_lib"
IFS= read -r declare_p_two <<'EOF'
[ "$3" != p-one@himmel ] || { jq '.enabledPlugins["p-two@himmel"] = true' "$s" > "$s.new" && mv "$s.new" "$s"; }
EOF
make_enabling_stub "$TMP/stub-user-declares-p-two" "$declare_p_two"
out_rec=$(enable_run "$TMP/stub-user-declares-p-two")
verdicts=$(record_verdicts)
assert_contains "(14389) an installed plugin is recorded as himmel's" "p-one@himmel=remove ours" "$verdicts"
assert_contains "(14389) a plugin the user had declared stays theirs" "p-two@himmel=keep preexisted" "$verdicts"
printf '%s\n' '{"himmel":{"source":{"source":"directory","path":"/elsewhere/marketplace"}}}' > "$EN_HOME/.claude/plugins/known_marketplaces.json"
assert_contains "(14389) a marketplace the user repointed is left alone" "p-one@himmel=keep user-modified" "$(record_verdicts)"
record_home unread
# shellcheck disable=SC2016
HOME="$EN_HOME" bash -c '. "$1/provenance.sh" && prov_record register marketplace "$HOME/.claude/settings.json" --unit himmel --scope user --class code --row marketplaces --field preexisted=false --writer test' _ "$record_lib"
: > "$EN_HOME/.claude/settings.json"
out_rec=$(enable_run "$TMP/stub-ok")
assert_contains "(14389) with an empty settings file no plugin is claimed" "p-one@himmel=keep preexisted" "$(record_verdicts)"
assert_contains "(14389) and the run says so" "not claiming it as himmel's" "$out_rec"
record_home unrecorded
out_rec=$(enable_run "$TMP/stub-ok")
assert_contains "(14389) a machine with no install record still installs" "p-one@himmel" "$(jq -c '.plugins | keys' "$EN_HOME/.claude/plugins/installed_plugins.json")"
if [ ! -e "$EN_HOME/.himmel/provenance.jsonl" ]; then assert_pass "(14389) and no record is started there"; else assert_fail "(14389) a record appeared: $(cat "$EN_HOME/.himmel/provenance.jsonl")"; fi

echo "Test: (8030) the copy is renewed wherever the plugin is switched on, and no switch is touched"
p1_is_new() { if cmp -s "$p1t/hooks/hooks.json" "$p1c/hooks/hooks.json" && [ "$rc_d" -eq 0 ] && [ -z "$log_d" ]; then assert_pass "$1"; else assert_fail "$1 (rc=$rc_d, calls: $log_d) — out: $out_d"; fi; }
drift_new off
printf '%s\n' '{ "enabledPlugins": { "p1@himmel": false, "same@himmel": true } }' > "$DRIFT_HOME/.claude/settings.json"
cp "$DRIFT_HOME/.claude/settings.json" "$TMP/off-before.json"
drift_run
p1_is_new "(8030) off for the user (a job's own settings may have it on): renewed"
if cmp -s "$TMP/off-before.json" "$DRIFT_HOME/.claude/settings.json"; then assert_pass "(8030) and it stays off"; else assert_fail "(8030) the settings changed: $(cat "$DRIFT_HOME/.claude/settings.json")"; fi
drift_new nosettings
rm -f "$DRIFT_HOME/.claude/settings.json"
drift_run
p1_is_new "(8030) no user settings at all (a profile has it on): renewed"
if [ ! -e "$DRIFT_HOME/.claude/settings.json" ]; then assert_pass "(8030) and no settings file is made"; else assert_fail "(8030) a settings file appeared"; fi
project_new() {
    drift_new "$1"
    PROJ="$TMP/proj-$1"
    mkdir -p "$PROJ/.claude"
    printf '{ "enabledPlugins": { "p1@himmel": true } }\n' > "$PROJ/.claude/settings.json"
    jq -n --arg c "$p1c" --arg p "$PROJ" --arg s "$2" \
        '{version:2,plugins:{"p1@himmel":[{scope:$s,projectPath:$p,installPath:$c,version:"1.0.0"}]}}' \
        > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
}
for scope in project local; do
    project_new "u1$scope" "$scope"
    cp "$DRIFT_HOME/.claude/plugins/installed_plugins.json" "$TMP/u1-registry.json"
    drift_run
    p1_is_new "(8030) installed at $scope scope only: renewed"
    if cmp -s "$TMP/u1-registry.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"; then assert_pass "(8030) and the install record is as it was"; else assert_fail "(8030) the install record changed"; fi
done
project_new u1both project
mkdir -p "${p1c%/*}/other"
cp -R "$p1c/." "${p1c%/*}/other/"
jq --arg c "${p1c%/*}/other" '.plugins["p1@himmel"] += [{scope:"user",installPath:$c,version:"1.0.0"}]' \
    "$DRIFT_HOME/.claude/plugins/installed_plugins.json" > "$TMP/u1both.json" && cp "$TMP/u1both.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
printf '%s\n' '{ "enabledPlugins": { "p1@himmel": false } }' > "$DRIFT_HOME/.claude/settings.json"
drift_run
p1_is_new "(8030) off for the user and on in a project: the project's copy is renewed"
if cmp -s "$p1t/hooks/hooks.json" "${p1c%/*}/other/hooks/hooks.json"; then assert_pass "(8030) and so is the user's"; else assert_fail "(8030) the user's copy is old — out: $out_d"; fi
drift_new gone
mv "$p1c" "$TMP/gone-copy"
drift_run
p1_is_new "(8030) a copy that is gone is there again"
drift_new outside
cp -R "$p1c" "$TMP/outside-copy"
jq --arg c "$TMP/outside-copy" '.plugins["p1@himmel"][0].installPath = $c' "$DRIFT_HOME/.claude/plugins/installed_plugins.json" > "$TMP/outside.json" && cp "$TMP/outside.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
drift_run
assert_contains "(8030) a copy outside the plugin folder is named" "its copy is not in Claude Code's plugin folder" "$out_d"
if grep -qF "$drift_cache_matcher" "$TMP/outside-copy/hooks/hooks.json"; then assert_pass "(8030) and left as it is"; else assert_fail "(8030) a folder outside was written"; fi

drift_new worktree
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "the plugins"
git -C "$CHECKOUT_DIR" worktree add --quiet -b unmerged "$CHECKOUT_DIR-wt"
main_checkout="$CHECKOUT_DIR"; CHECKOUT_DIR="$CHECKOUT_DIR-wt"
drift_run
CHECKOUT_DIR="$main_checkout"
assert_contains "(8030) started in a linked worktree: the step says so" "p1@himmel differs from this checkout, but this is a linked worktree" "$out_d"
if grep -qF "$drift_cache_matcher" "$p1c/hooks/hooks.json"; then assert_pass "(8030) and no branch's files reach the installed copy"; else assert_fail "(8030) a branch's files were written — out: $out_d"; fi
drift_run
p1_is_new "(8030) the main folder renews it"

echo "Test: (8030) a hook script never goes missing while its copy is renewed"
drift_new swap
drift_put "$p1t/hooks/run.sh" new; drift_put "$p1c/hooks/run.sh" old
mkdir -p "$TMP/swap-bin"
for tool in cp mv rm mkdir; do
    cat > "$TMP/swap-bin/$tool" <<EOF
#!/bin/sh
there() { [ -f "$p1c/hooks/run.sh" ] || echo gone >> "$TMP/swap-gone"; echo seen >> "$TMP/swap-seen"; }
there
"$(command -v "$tool")" "\$@"; rc=\$?
there
exit \$rc
EOF
    chmod +x "$TMP/swap-bin/$tool"
done
drift_run PATH="$TMP/swap-bin:$PATH"
if [ -s "$TMP/swap-seen" ] && [ ! -e "$TMP/swap-gone" ] && [ "$(cat "$p1c/hooks/run.sh")" = new ]; then assert_pass "(8030) the script is there before and after every step, and new at the end"; else assert_fail "(8030) the script was missing in between — out: $out_d"; fi

echo "Test: (8030) packages go with a changed package list only"
drift_new packages
drift_put "$p1t/tools/package.json" '{"v":2}'; drift_put "$p1c/tools/package.json" '{"v":1}'
drift_put "$p1c/tools/node_modules/x/index.js" x; drift_put "$p1c/other/node_modules/x/index.js" x
drift_run
p1_is_new "(8030) the copy with packages is renewed"
if [ ! -e "$p1c/tools/node_modules" ]; then assert_pass "(8030) the packages of the old list are gone"; else assert_fail "(8030) the packages of the old list are still there"; fi
if [ -e "$p1c/other/node_modules/x/index.js" ]; then assert_pass "(8030) other packages stay"; else assert_fail "(8030) other packages are gone"; fi

echo "Test: (8030) old packages that cannot be removed are tried again in the next run"
drift_new stuck
drift_put "$p1t/tools/package.json" '{"v":2}'; drift_put "$p1c/tools/package.json" '{"v":1}'
drift_put "$p1c/tools/node_modules/x/index.js" x
mkdir -p "$TMP/stuck-bin"
cat > "$TMP/stuck-bin/rm" <<EOF
#!/bin/sh
case "\$*" in *node_modules*) exit 1 ;; esac
exec "$(command -v rm)" "\$@"
EOF
chmod +x "$TMP/stuck-bin/rm"
drift_run PATH="$TMP/stuck-bin:$PATH"
if [ "$rc_d" -ne 0 ] && [ "$(cat "$p1c/tools/package.json")" = '{"v":1}' ]; then assert_pass "(8030) the run fails and the old package list stays"; else assert_fail "(8030) rc=$rc_d, or the list is new beside old packages — out: $out_d"; fi
drift_run
p1_is_new "(8030) the next run renews the copy"
if [ ! -e "$p1c/tools/node_modules" ]; then assert_pass "(8030) and removes the old packages"; else assert_fail "(8030) the old packages are still there"; fi

echo "Test: (8030) a file that became a folder, and a folder that became a file"
drift_new shape
drift_put "$p1t/a/b" new; drift_put "$p1c/a" old
drift_put "$p1t/c" new; drift_put "$p1c/c/d" old; drift_put "$p1c/c/sub/deep/e" old
drift_run
p1_is_new "(8030) the copy with both is renewed"
if [ -f "$p1c/a/b" ] && [ -f "$p1c/c" ]; then assert_pass "(8030) both have the new shape"; else assert_fail "(8030) old shape left — out: $out_d"; fi

echo "Test: (8030) a copy that cannot be written is loud and fails the run"
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP: (8030) running as root"
else
    drift_new readonly
    chmod 555 "$p1c/hooks"
    drift_run
    chmod 755 "$p1c/hooks"
    if [ "$rc_d" -ne 0 ]; then assert_pass "(8030) the run fails (rc=$rc_d)"; else assert_fail "(8030) rc=0 — out: $out_d"; fi
    assert_contains "(8030) the plugin is named" "ERROR: p1@himmel still differs from the checkout" "$out_d"
    if grep -qF "$drift_cache_matcher" "$p1c/hooks/hooks.json"; then assert_pass "(8030) the old file is whole"; else assert_fail "(8030) the old file is damaged"; fi
fi

echo "Test: (14495) a failed Codex installer ends the update with 1, after the later steps"
make_drift_scenario u3
mkdir -p "$CHECKOUT_DIR/scripts/t3" "$CHECKOUT_DIR/scripts/codex" "$CHECKOUT_DIR/.git/info" "$DRIFT_HOME/.codex/plugins/cache"
printf '#!/bin/sh\necho %s\n' "'{\"working\":0,\"unnamed\":0,\"instances\":{}}'" > "$CHECKOUT_DIR/scripts/t3/thread-list.sh"
printf '#!/bin/sh\nexit 1\n' > "$CHECKOUT_DIR/scripts/codex/install-himmel-codex.sh"
printf 'scripts/t3/\nscripts/codex/\n' >> "$CHECKOUT_DIR/.git/info/exclude"
printf '#!/bin/sh\nexit 0\n' > "$TMP/codex-u3"; chmod +x "$TMP/codex-u3"
: > "$log_drift"
rc=0
out_u3=$(HOME="$DRIFT_HOME" CODEX_HOME="$DRIFT_HOME/.codex" CODEX_BIN="$TMP/codex-u3" \
      HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
if [ "$rc" -eq 1 ]; then assert_pass "(U3) the update ends with 1"; else assert_fail "(U3) rc=$rc — out: $out_u3"; fi
assert_contains "(U3) the warning says to update Codex" "Update Codex if the lines above say it is too old" "$out_u3"
assert_contains "(U3) and to run the installer again" "then run bash scripts/codex/install-himmel-codex.sh once more" "$out_u3"
assert_contains "(U3) a later step still ran" "@himmel plugin version + cache refresh" "$out_u3"

echo "Test: (12519) a CLAUDE_CONFIG_DIR in the launching environment never reaches the suite's runs"
sentinel="$TMP/outside-config"
mkdir -p "$sentinel/plugins"
jq -n --arg dead "$TMP/wt-gone" '{version:2,plugins:{"p1@himmel":[
    {scope:"user",installPath:"/x/1.0.0",version:"1.0.0"},
    {scope:"project",projectPath:$dead,installPath:"/x/1.0.0",version:"1.0.0"}]}}' > "$sentinel/plugins/installed_plugins.json"
cp "$sentinel/plugins/installed_plugins.json" "$TMP/sentinel-before.json"
suite_self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
rc=0
out_guard=$(CLAUDE_CONFIG_DIR="$sentinel" PRUNE_GUARD_CHILD=1 bash "$suite_self" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then assert_pass "(12519) the guarded child run completed (rc=$rc)"; else assert_fail "(12519) the guarded child run rc=$rc — out: $out_guard"; fi
assert_contains "(12519) the child pruned its own fake-home registry" "child-fake-home-entries=1" "$out_guard"
if cmp -s "$TMP/sentinel-before.json" "$sentinel/plugins/installed_plugins.json"; then assert_pass "(12519) the registry under the outside CLAUDE_CONFIG_DIR is byte-identical"; else assert_fail "(12519) the run rewrote the registry under the outside CLAUDE_CONFIG_DIR"; fi

echo ""
echo "=== $pass passed, $fail failed ==="
[ "$fail" -eq 0 ]
