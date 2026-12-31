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
    cp "$src_scripts/lib/resolve-hermes-py.sh" "$clone/scripts/lib/resolve-hermes-py.sh"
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

make_claude_reinstall_stub() {
    cat > "$1" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$@" >> "$2"
case "\$*" in "plugin install "*|"plugin uninstall "*) pwd >> "$2.cwd" ;; esac
case "\$*" in
  "plugin install "*@himmel|"plugin install "*"@himmel --scope "*)
    n="\${3%@himmel}"
    cp -R "\$DRIFT_STUB_TREE/\$n/." "\$HOME/.claude/plugins/cache/himmel/\$n/1.0.0/" ;;
esac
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

echo "Test: a same-version @himmel plugin whose cache differs from the checkout is reinstalled"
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
    export DRIFT_STUB_TREE="$CHECKOUT_DIR/marketplace/plugins"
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
    USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude-guard-stub" HERMES_HOME="$TMP/no-hermes" \
        CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh >/dev/null 2>&1 || true
    echo "child-fake-home-entries=$(jq -r '[.plugins["p1@himmel"][]] | length' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")"
    exit 0
fi
make_drift_scenario apply
log_drift="$TMP/claude-invocations-drift.log"
: > "$log_drift"
claude_stub_drift="$TMP/claude-logging-stub-drift"
make_claude_reinstall_stub "$claude_stub_drift" "$log_drift"
rc=0
out_drift=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_drift_content="$(cat "$log_drift")"
if [ "$rc" -eq 0 ]; then assert_pass "drift run completed (rc=$rc)"; else assert_fail "drift run completed (rc=$rc) — out: $out_drift"; fi
assert_contains "(11344-d4) drifted p1 is uninstalled (data kept)" "plugin uninstall --keep-data p1@himmel" "$log_drift_content"
assert_contains "drifted p1 is installed again" "plugin install p1@himmel" "$log_drift_content"
un_pos="${log_drift_content%%plugin uninstall --keep-data p1@himmel*}"
in_pos="${log_drift_content%%plugin install p1@himmel*}"
if [ "${#un_pos}" -lt "${#in_pos}" ]; then assert_pass "uninstall runs before install"; else assert_fail "uninstall runs before install — log: $log_drift_content"; fi
assert_not_contains "an identical cache is left alone" "same@himmel" "$log_drift_content"
assert_not_contains "a url-sourced plugin is never uninstalled" "plugin uninstall --keep-data remote@himmel" "$log_drift_content"
assert_not_contains "a url-sourced plugin is never reinstalled" "plugin install remote@himmel" "$log_drift_content"
assert_not_contains "a plugin with no marketplace source is never reinstalled" "nosrc@himmel" "$log_drift_content"

echo "Test: check mode names the drifted cache and invokes nothing"
make_drift_scenario check
: > "$log_drift"
out_drift_check=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the drifted plugin" "would reinstall p1@himmel" "$out_drift_check"
assert_not_contains "check mode does not list the identical plugin" "would reinstall same@himmel" "$out_drift_check"
if [ -z "$(cat "$log_drift")" ]; then assert_pass "check mode never invoked claude for the drift"; else assert_fail "check mode invoked claude: $(cat "$log_drift")"; fi

echo "Test: an install that fails after the uninstall is loud and fails the run"
make_drift_scenario failinst
log_drift_fail="$TMP/claude-invocations-drift-fail.log"
: > "$log_drift_fail"
claude_stub_drift_fail="$TMP/claude-install-failing-stub"
cat > "$claude_stub_drift_fail" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$@" >> "$log_drift_fail"
[ "\$*" = "plugin install p1@himmel" ] && exit 1
exit 0
EOF
chmod +x "$claude_stub_drift_fail"
rc=0
out_drift_fail=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift_fail" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "a failed reinstall fails the run (rc=$rc)"; else assert_fail "a failed reinstall left rc=0 — out: $out_drift_fail"; fi
assert_contains "the failure names the plugin and says it is uninstalled" "ERROR: p1@himmel was uninstalled but the reinstall failed" "$out_drift_fail"
assert_contains "the failure prints the recovery command" "claude plugin install p1@himmel" "$out_drift_fail"

echo "Test: --only plugin-refresh runs just the cache repair and returns its outcome"
make_drift_scenario only
: > "$log_drift"
rc=0
out_only=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_only="$(cat "$log_drift")"
if [ "$rc" -eq 0 ]; then assert_pass "--only plugin-refresh succeeds (rc=$rc)"; else assert_fail "--only plugin-refresh rc=$rc — out: $out_only"; fi
assert_contains "--only plugin-refresh reinstalls the drifted plugin" "plugin uninstall --keep-data p1@himmel" "$log_only"
assert_contains "--only plugin-refresh installs it again" "plugin install p1@himmel" "$log_only"
assert_not_contains "--only plugin-refresh runs no marketplace refresh" "marketplace update" "$log_only"
assert_not_contains "--only plugin-refresh runs no plugin update" "plugin update" "$log_only"

make_drift_scenario onlyfail
: > "$log_drift_fail"
rc=0
out_only_fail=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift_fail" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "--only plugin-refresh exits nonzero when the reinstall fails (rc=$rc)"; else assert_fail "--only plugin-refresh rc=0 after a failed reinstall — out: $out_only_fail"; fi
assert_contains "--only plugin-refresh failure is loud" "ERROR: p1@himmel was uninstalled but the reinstall failed" "$out_only_fail"

echo "Test: an uninstall that fails leaves the stale cache and fails the run"
make_drift_scenario failuninst
claude_stub_drift_un="$TMP/claude-uninstall-failing-stub"
log_drift_un="$TMP/claude-invocations-drift-un.log"
: > "$log_drift_un"
cat > "$claude_stub_drift_un" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$@" >> "$log_drift_un"
case "\$*" in "plugin uninstall --keep-data p1@himmel") exit 1 ;; esac
exit 0
EOF
chmod +x "$claude_stub_drift_un"
rc=0
out_drift_un=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift_un" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "a failed uninstall fails --only plugin-refresh (rc=$rc)"; else assert_fail "a failed uninstall left rc=0 — out: $out_drift_un"; fi
assert_contains "the failure names the plugin and says the stale cache stays" "ERROR: uninstall of p1@himmel failed" "$out_drift_un"
assert_contains "the uninstall was attempted" "plugin uninstall --keep-data p1@himmel" "$(cat "$log_drift_un")"
assert_not_contains "no install follows a failed uninstall" "plugin install p1@himmel" "$(cat "$log_drift_un")"

echo "Test: a skills-only drift (hooks identical) is detected and repaired"
make_drift_scenario skills
printf '{ %s }\n' "$drift_main_matcher" > "$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0/hooks/hooks.json"
mkdir -p "$CHECKOUT_DIR/marketplace/plugins/p1/skills/s" "$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0/skills/s"
printf 'new\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/skills/s/SKILL.md"
printf 'old\n' > "$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0/skills/s/SKILL.md"
log_drift_skills="$TMP/claude-invocations-drift-skills.log"
: > "$log_drift_skills"
claude_stub_drift_skills="$TMP/claude-reinstall-stub-skills"
make_claude_reinstall_stub "$claude_stub_drift_skills" "$log_drift_skills"
rc=0
out_drift_skills=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift_skills" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then assert_pass "skills-only drift refresh succeeds (rc=$rc)"; else assert_fail "skills-only drift refresh rc=$rc — out: $out_drift_skills"; fi
assert_contains "a skills-only drift triggers the reinstall" "plugin uninstall --keep-data p1@himmel" "$(cat "$log_drift_skills")"
assert_contains "the reinstall delivers the new skill" "new" "$(cat "$DRIFT_HOME/.claude/plugins/cache/himmel/p1/1.0.0/skills/s/SKILL.md")"

echo "Test: a reinstall that leaves the cache differing fails the run"
make_drift_scenario stale
log_drift_stale="$TMP/claude-invocations-drift-stale.log"
claude_stub_drift_stale="$TMP/claude-logging-stub-stale"
make_claude_logging_stub "$claude_stub_drift_stale" "$log_drift_stale"
rc=0
out_drift_stale=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift_stale" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "a reinstall that leaves drift fails --only plugin-refresh (rc=$rc)"; else assert_fail "stale cache after reinstall left rc=0 — out: $out_drift_stale"; fi
assert_contains "the failure names the plugin and the recovery command" "p1@himmel still differs from the checkout after the reinstall" "$out_drift_stale"

echo "Test: a disabled plugin with same-version drift is left alone"
make_drift_scenario disabled
printf '%s\n' '{ "enabledPlugins": { "p1@himmel": false, "same@himmel": true } }' > "$DRIFT_HOME/.claude/settings.json"
: > "$log_drift"
rc=0
out_disabled=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_disabled="$(cat "$log_drift")"
if [ "$rc" -eq 0 ]; then assert_pass "disabled-plugin run completed (rc=$rc)"; else assert_fail "disabled-plugin run rc=$rc — out: $out_disabled"; fi
assert_not_contains "a disabled plugin with a differing cache is never uninstalled" "p1@himmel" "$log_disabled"

make_drift_scenario lag
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
log_lag_file="$TMP/claude-invocations-lag.log"
: > "$log_lag_file"
claude_stub_lag="$TMP/claude-bump-stub-lag"
make_claude_bump_stub "$claude_stub_lag" "$log_lag_file" 1.0.1
rc=0
out_lag=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_lag" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
log_lag="$(cat "$log_lag_file")"
if [ "$rc" -eq 0 ]; then assert_pass "version-lag run completed (rc=$rc)"; else assert_fail "version-lag run rc=$rc — out: $out_lag"; fi
assert_contains "(12519) the registry reads the checkout version after the update" "1.0.1" "$(jq -r '.plugins["p1@himmel"][0].version' "$DRIFT_HOME/.claude/plugins/installed_plugins.json")"

make_drift_scenario lagnoop
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
: > "$log_drift"
rc=0
out_lagnoop=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then assert_pass "(12519) an update that leaves the version behind fails the run (rc=$rc)"; else assert_fail "(12519) a no-op update left rc=0 — out: $out_lagnoop"; fi
assert_contains "(12519) the stale marketplace clone is named" "ERROR: p1@himmel (user scope) is still at '1.0.0', not 1.0.1" "$out_lagnoop"

make_drift_scenario lagnewer
printf '{"name":"p1","version":"1.0.1"}\n' > "$CHECKOUT_DIR/marketplace/plugins/p1/.claude-plugin/plugin.json"
claude_stub_newer="$TMP/claude-bump-stub-newer"
make_claude_bump_stub "$claude_stub_newer" "$TMP/claude-invocations-newer.log" 1.0.2
rc=0
out_newer=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_newer" HERMES_HOME="$TMP/no-hermes" \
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
out_proj_check=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc_check=$?
if [ "$rc_check" -eq 0 ]; then assert_pass "(12519) check mode succeeds (rc=$rc_check)"; else assert_fail "(12519) check mode rc=$rc_check — out: $out_proj_check"; fi
if [ -z "$(cat "$log_proj")" ]; then assert_pass "(12519) check mode invoked no claude command"; else assert_fail "(12519) check mode invoked claude: $(cat "$log_proj")"; fi
if cmp -s "$TMP/proj-registry-before.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"; then assert_pass "(12519) check mode leaves the registry untouched"; else assert_fail "(12519) check mode edited the registry"; fi
rc=0
out_proj=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" HERMES_HOME="$TMP/no-hermes" \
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
out_wt_check=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
rc=0
out_wt=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" HERMES_HOME="$TMP/no-hermes" \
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
out_wt2=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_wt" HERMES_HOME="$TMP/no-hermes" \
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
    out_unset=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_proj" HERMES_HOME="$TMP/no-hermes" \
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
out_projfail=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_projfail" HERMES_HOME="$TMP/no-hermes" \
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
out_prunefail=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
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
out_prunekeep=$(USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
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
    out_d=$(env "$@" USERPROFILE='' HOME="$DRIFT_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_drift" HERMES_HOME="$TMP/no-hermes" \
          CLAUDE_USER_SETTINGS="$DRIFT_HOME/.claude/settings.json" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugin-refresh 2>&1) || rc_d=$?
    log_d="$(cat "$log_drift")"
}
drift_same_alone() {
    assert_contains "$1 (the refresh ran)" "plugin install p1@himmel" "$log_d"
    assert_not_contains "$1" "same@himmel" "$log_d"
}

echo "Test: (11344-d1) a same-version commands/ change reinstalls once"
drift_new d1; drift_p1_equal
drift_put "$p1t/commands/c.md" new; drift_put "$p1c/commands/c.md" old
drift_run
assert_contains "(11344-d1) p1 is uninstalled" "plugin uninstall --keep-data p1@himmel" "$log_d"
assert_contains "(11344-d1) p1 is installed again" "plugin install p1@himmel" "$log_d"
if cmp -s "$p1t/commands/c.md" "$p1c/commands/c.md"; then assert_pass "(11344-d1) the cache carries the checkout's commands/c.md"; else assert_fail "(11344-d1) cache still differs — out: $out_d"; fi
drift_run
assert_not_contains "(11344-d1) a second run reinstalls nothing for p1" "p1@himmel" "$log_d"

echo "Test: (11344-d2) install artifacts never trigger a reinstall"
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
assert_contains "(11344-d3) p1 is reinstalled" "plugin install p1@himmel" "$log_d"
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

echo "Test: (11344-d6) an incomplete compare reinstalls, removes nothing and fails the run"
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP: (11344-d6) running as root"
else
    drift_new d6; drift_p1_equal
    drift_put "$p1c/bin/keep" keep
    drift_put "$p1t/scripts/x.sh" x
    chmod 000 "$p1t/scripts"
    drift_run
    chmod 755 "$p1t/scripts"
    assert_contains "(11344-d6) the failed compare is named" "compare failed for p1@himmel; reinstalling" "$out_d"
    assert_contains "(11344-d6) the install is attempted" "plugin install p1@himmel" "$log_d"
    assert_contains "(11344-d6) the post-reinstall compare is loud" "p1@himmel still differs from the checkout after the reinstall" "$out_d"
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
assert_contains "(11344-d8) p1 is reinstalled" "plugin install p1@himmel" "$log_d"
assert_not_contains "(11344-d8) it is not reported as a failed compare" "compare failed" "$out_d"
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
out_inst=$(USERPROFILE='' HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
log_inst_content="$(cat "$log_inst")"
if [ -z "$log_inst_content" ]; then
    assert_pass "check mode: never invoked claude to install"
else
    assert_fail "check mode: never invoked claude to install — log: $log_inst_content"
fi
assert_contains "check mode lists the missing enabled @himmel plugin" "would install:.*sample-plugin@himmel\|      sample-plugin@himmel" "$out_inst"
out_inst=$(USERPROFILE='' HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" HERMES_HOME="$TMP/no-hermes" \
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
out_inst=$(PATH="$TMP/no-snapshot-bin:$PATH" USERPROFILE='' HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_inst/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "a failed settings snapshot is said" "could not snapshot" "$out_inst"
assert_not_contains "a failed settings snapshot installs nothing" "plugin install sample-plugin@himmel" "$(cat "$log_inst")"

echo "Test: an empty installed_plugins.json is unreadable state, not 'nothing installed'"
: > "$fake_home_inst/.claude/plugins/installed_plugins.json"
: > "$log_inst"
out_inst=$(USERPROFILE='' HOME="$fake_home_inst" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_inst" HERMES_HOME="$TMP/no-hermes" \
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
out_prof=$(USERPROFILE='' HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_prof/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the profile-enabled plugin" "      find-docs@himmel" "$out_prof"
assert_not_contains "check mode installs nothing" "plugin install" "$(cat "$log_prof")"
: > "$log_prof"
rc_prof=0
out_prof=$(USERPROFILE='' HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" HERMES_HOME="$TMP/no-hermes" \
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
out_prof=$(USERPROFILE='' HOME="$fake_home_prof" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_prof" HERMES_HOME="$TMP/no-hermes" \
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
    USERPROFILE='' HOME="$EN_HOME" HIMMELCTL_CACHE_DIR="$TMP/unrecorded-cache" HIMMEL_UPDATE_CLAUDE_BIN="$1" HERMES_HOME="$TMP/no-hermes" \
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

echo "Test: (14495) at an equal number a one-project entry is reinstalled in its project"
project_new() {
    drift_new "$1"
    PROJ="$TMP/proj-$1"
    mkdir -p "$PROJ/.claude"
    printf '{ "enabledPlugins": { "p1@himmel": true } }\n' > "$PROJ/.claude/settings.json"
    jq -n --arg c "$p1c" --arg p "$PROJ" --arg s "${2:-project}" \
        '{version:2,plugins:{"p1@himmel":[{scope:$s,projectPath:$p,installPath:$c,version:"1.0.0"}]}}' \
        > "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
}
project_new u1
: > "$log_drift.cwd"
drift_run
assert_contains "(U1) the project copy is uninstalled" "plugin uninstall --keep-data p1@himmel --scope project" "$log_d"
assert_contains "(U1) and installed again" "plugin install p1@himmel --scope project" "$log_d"
if [ "$rc_d" -eq 0 ]; then assert_pass "(U1) the refresh ends with 0"; else assert_fail "(U1) rc=$rc_d — out: $out_d"; fi
if cmp -s "$p1t/hooks/hooks.json" "$p1c/hooks/hooks.json"; then assert_pass "(U1) the kept copy equals the checkout"; else assert_fail "(U1) the kept copy is still old"; fi
if [ "$(grep -c 'proj-u1$' "$log_drift.cwd")" -eq 2 ] && [ "$(grep -c . "$log_drift.cwd")" -eq 2 ]; then assert_pass "(U1) both calls run in the project's folder"; else assert_fail "(U1) calls ran in: $(cat "$log_drift.cwd")"; fi
project_new u1gone
mv "$p1c" "$TMP/u1gone-copy"
drift_run
assert_contains "(U1) a missing kept copy is installed again" "plugin install p1@himmel --scope project" "$log_d"
if [ "$rc_d" -eq 0 ] && cmp -s "$p1t/hooks/hooks.json" "$p1c/hooks/hooks.json"; then assert_pass "(U1) and it is back"; else assert_fail "(U1) rc=$rc_d, no copy — out: $out_d"; fi
project_new u1fail
cat > "$TMP/claude-install-fails" <<'EOF'
#!/bin/sh
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
case "$*" in "plugin install "*) exit 1 ;; esac
exit 0
EOF
chmod +x "$TMP/claude-install-fails"
stub_keep="$claude_stub_drift"; claude_stub_drift="$TMP/claude-install-fails"
drift_run
claude_stub_drift="$stub_keep"
if [ "$rc_d" -ne 0 ]; then assert_pass "(U1) a failed reinstall fails the run"; else assert_fail "(U1) failed reinstall ended with 0 — out: $out_d"; fi
assert_contains "(U1) and names the command and the folder" "run in $PROJ: claude plugin install p1@himmel --scope project" "$out_d"
project_new u1local local
drift_run
assert_contains "(U1) a local entry keeps its scope" "plugin install p1@himmel --scope local" "$log_d"
project_new u1off
printf '{ "enabledPlugins": { "p1@himmel": false } }\n' > "$PROJ/.claude/settings.local.json"
drift_run
assert_not_contains "(U1) switched off in the local settings: no call" "p1@himmel" "$log_d"

project_new u1shared
printf '{ "enabledPlugins": { "p1@himmel": false } }\n' > "$PROJ/.claude/settings.json"
printf '{ "enabledPlugins": { "p1@himmel": true } }\n' > "$PROJ/.claude/settings.local.json"
drift_run
assert_not_contains "(U1) off in the shared settings: a project entry gets no call" "p1@himmel" "$log_d"
project_new u1string
printf '{ "enabledPlugins": { "p1@himmel": "true" } }\n' > "$PROJ/.claude/settings.json"
drift_run
assert_not_contains "(U1) a string is not switched on: no call" "p1@himmel" "$log_d"

echo "Test: (14495) with an entry for the user the project gets no call"
project_new u2
cp -R "$p1c" "$TMP/u2-project-copy"
jq --arg c "$p1c" --arg o "$TMP/u2-project-copy" '.plugins["p1@himmel"][0].installPath = $o | .plugins["p1@himmel"] += [{scope:"user",installPath:$c,version:"1.0.0"}]' \
    "$DRIFT_HOME/.claude/plugins/installed_plugins.json" > "$TMP/u2.json" && cp "$TMP/u2.json" "$DRIFT_HOME/.claude/plugins/installed_plugins.json"
drift_run
assert_not_contains "(U2) no call with a project scope" "scope project" "$log_d"

echo "Test: (14495) a failed Codex installer ends the update with 1, after the later steps"
make_drift_scenario u3
mkdir -p "$CHECKOUT_DIR/scripts/t3" "$CHECKOUT_DIR/scripts/codex" "$CHECKOUT_DIR/.git/info" "$DRIFT_HOME/.codex/plugins/cache"
printf '#!/bin/sh\necho %s\n' "'{\"working\":0,\"unnamed\":0,\"instances\":{}}'" > "$CHECKOUT_DIR/scripts/t3/thread-list.sh"
printf '#!/bin/sh\nexit 1\n' > "$CHECKOUT_DIR/scripts/codex/install-himmel-codex.sh"
printf 'scripts/t3/\nscripts/codex/\n' >> "$CHECKOUT_DIR/.git/info/exclude"
printf '#!/bin/sh\nexit 0\n' > "$TMP/codex-u3"; chmod +x "$TMP/codex-u3"
: > "$log_drift"
rc=0
out_u3=$(USERPROFILE='' HOME="$DRIFT_HOME" CODEX_HOME="$DRIFT_HOME/.codex" CODEX_BIN="$TMP/codex-u3" \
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
