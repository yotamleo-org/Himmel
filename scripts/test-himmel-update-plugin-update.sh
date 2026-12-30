#!/usr/bin/env bash
# test-himmel-update-plugin-update.sh — hermetic tests for update_installed_plugins
# a plugin update may never leave a floor-`false` plugin
# enabled, so `claude plugin update <spec>` for every installed non-@himmel
# plugin must run, and must run BEFORE the lean-floor reconcile.
#
# Same mock-clone technique as test-himmel-update-chain.sh. The `claude` stub
# logs every invocation (with args) to a file so this can assert both WHICH
# specs were updated and, together with the reconcile section header's
# position in stdout, that the update runs before the reconcile. No real
# npm/bun/claude/network interaction — HIMMEL_UPDATE_CLAUDE_BIN always points
# at a local stub, never the real CLI.
#
# Bash 3.2 compatible.

set -euo pipefail
unset CLAUDE_CONFIG_DIR
export HIMMEL_UPDATE_VERBOSE=1

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

backdate() {
    local file="$1" epoch="$2" ts
    touch -d "@$epoch" "$file" 2>/dev/null && return 0
    ts="$(date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null)" && touch -t "$ts" "$file" 2>/dev/null && return 0
    echo "backdate: cannot set mtime on this platform" >&2
    exit 1
}

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)" || exit 1
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export CODEX_BIN="$TMP/not-installed" CLAUDE_BIN="$TMP/not-installed"
# shellcheck source=lib/testlib-npm-view-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/testlib-npm-view-stub.sh"
npm_view_stub "$TMP/npm-view" || exit 1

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
    cp "$src_scripts/guardrails/lib.sh"        "$clone/scripts/guardrails/lib.sh"
    cp "$src_scripts/lib/cadence-format.sh"    "$clone/scripts/lib/cadence-format.sh"
    cp "$src_scripts/lib/resolve-hermes-py.sh" "$clone/scripts/lib/resolve-hermes-py.sh"
    cp "$src_scripts/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$src_scripts/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$src_scripts/lib/claude-version.sh"        "$clone/scripts/lib/claude-version.sh"
    cp "$src_scripts/lib/update-channel.sh"        "$clone/scripts/lib/update-channel.sh"
    cp "$src_scripts/lib/plugin-cache-drift.sh"        "$clone/scripts/lib/plugin-cache-drift.sh"
    mkdir -p "$clone/scripts/upstreams" "$clone/scripts/setup"
    cp "$src_scripts/upstreams/update-marketplaces.sh" "$clone/scripts/upstreams/update-marketplaces.sh"
    cp "$src_scripts/setup/dedupe-plugin-installs.sh"  "$clone/scripts/setup/dedupe-plugin-installs.sh"
    cp "$src_scripts/lib/prim.sh"                      "$clone/scripts/lib/prim.sh"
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

make_claude_failing_stub() {
    cat > "$1" <<EOF
#!/bin/sh
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "\$@" >> "$2"
[ "\$*" = "plugin update $3" ] && exit 1
exit 0
EOF
    chmod +x "$1"
}

echo "Test: update_installed_plugins updates every non-@himmel installed plugin, before the reconcile"
make_mock_clone
fake_home="$TMP/fake-home"
mkdir -p "$fake_home/.claude"
cat > "$fake_home/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "qmd@himmel": true,
    "codex@openai-codex": false,
    "ponytail@ponytail": true
  }
}
EOF
log="$TMP/claude-invocations.log"
: > "$log"
claude_stub="$TMP/claude-logging-stub"
make_claude_logging_stub "$claude_stub" "$log"

rc=0
out=$(USERPROFILE='' HOME="$fake_home" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "run completed (rc=$rc)"
else
    assert_fail "run completed (rc=$rc) — out: $out"
fi

log_content="$(cat "$log")"
assert_contains "updates codex@openai-codex (floor-disabled but installed)" "plugin update codex@openai-codex" "$log_content"
assert_contains "updates ponytail@ponytail (enabled)" "plugin update ponytail@ponytail" "$log_content"
assert_not_contains "never updates the @himmel plugin" "plugin update qmd@himmel" "$log_content"

catchup_pos="${out%%installed plugin version catch-up*}"
reconcile_pos="${out%%lean plugin-set reconcile*}"
if [ "${#catchup_pos}" -lt "${#reconcile_pos}" ] && [ "${#catchup_pos}" -lt "${#out}" ] && [ "${#reconcile_pos}" -lt "${#out}" ]; then
    assert_pass "plugin update catch-up runs before the lean-floor reconcile"
else
    assert_fail "plugin update catch-up runs before the lean-floor reconcile — out: $out"
fi

echo "Test: a plugin that is enabled in settings but NOT installed is never updated"
make_mock_clone
fake_home_ni="$TMP/fake-home-notinstalled"
mkdir -p "$fake_home_ni/.claude/plugins"
cat > "$fake_home_ni/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "ponytail@ponytail": true,
    "ghost@nowhere": true,
    "watch@claude-video": false
  }
}
EOF
cat > "$fake_home_ni/.claude/plugins/installed_plugins.json" <<'EOF'
{"version":2,"plugins":{"ponytail@ponytail":[{"scope":"user","version":"1.0.0"}]}}
EOF
log_ni="$TMP/claude-invocations-ni.log"
: > "$log_ni"
claude_stub_ni="$TMP/claude-logging-stub-ni"
make_claude_logging_stub "$claude_stub_ni" "$log_ni"
rc=0
out_ni=$(USERPROFILE='' HOME="$fake_home_ni" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_ni" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_ni/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_ni_content="$(cat "$log_ni")"
assert_contains "installed plugin still updated" "plugin update ponytail@ponytail" "$log_ni_content"
assert_not_contains "uninstalled ghost@nowhere never updated" "plugin update ghost@nowhere" "$log_ni_content"
assert_not_contains "uninstalled watch@claude-video never updated" "plugin update watch@claude-video" "$log_ni_content"
assert_contains "skipped plugins are counted on one line" "2 enabled plugin(s) not installed, skipped" "$out_ni"

echo "Test: a registry with a malformed .plugins filters nothing"
make_mock_clone
printf '%s\n' '{"version":2,"plugins":[]}' > "$fake_home_ni/.claude/plugins/installed_plugins.json"
: > "$log_ni"
rc=0
out_ni=$(USERPROFILE='' HOME="$fake_home_ni" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_ni" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_ni/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_ni_content="$(cat "$log_ni")"
assert_contains "unreadable registry: ghost still attempted (old behaviour)" "plugin update ghost@nowhere" "$log_ni_content"
assert_not_contains "unreadable registry: no skip line" "not installed, skipped" "$out_ni"
printf '%s\n' '{"version":2}' > "$fake_home_ni/.claude/plugins/installed_plugins.json"
rm -rf "$fake_home_ni/.himmel/state"
: > "$log_ni"
rc=0
out_ni=$(USERPROFILE='' HOME="$fake_home_ni" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_ni" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_ni/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_ni_content="$(cat "$log_ni")"
assert_contains "registry without .plugins: ghost still attempted" "plugin update ghost@nowhere" "$log_ni_content"

echo "Test: --check mode reports what would update, invokes nothing"
make_mock_clone
fake_home_check="$TMP/fake-home-check"
mkdir -p "$fake_home_check/.claude"
cp "$fake_home/.claude/settings.json" "$fake_home_check/.claude/settings.json"
log_check="$TMP/claude-invocations-check.log"
: > "$log_check"
claude_stub_check="$TMP/claude-logging-stub-check"
make_claude_logging_stub "$claude_stub_check" "$log_check"

rc=0
out_check=$(USERPROFILE='' HOME="$fake_home_check" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_check" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_check/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_contains "check mode: lists ponytail as would-update" "ponytail@ponytail" "$out_check"
check_log_content="$(cat "$log_check")"
if [ -z "$check_log_content" ]; then
    assert_pass "check mode: never invoked claude plugin update"
else
    assert_fail "check mode: never invoked claude plugin update — log: $check_log_content"
fi

echo "Test: a successful plugin update still shows what it wrote to stderr"
claude_stub_warn="$TMP/claude-warn-stub"
cat > "$claude_stub_warn" <<'EOF'
#!/bin/sh
[ "$1 $2" = "plugin update" ] && echo "STUB-UPDATE-WARNING" >&2
case "$1 $2 $3" in *@himmel) ;; "plugin update "*) echo "warning: STUB-STDOUT-WARNING"; echo "STUB-PLAIN-DETAIL" ;; esac
exit 0
EOF
chmod +x "$claude_stub_warn"
out_warn=$(HIMMEL_UPDATE_VERBOSE=0 HIMMEL_UPDATE_EXTERNAL_TTL_HOURS=0 USERPROFILE='' HOME="$fake_home" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_warn" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "apply: the warning reaches the terminal" "STUB-UPDATE-WARNING" "$out_warn"
assert_contains "apply: a stdout warning reaches the terminal" "STUB-STDOUT-WARNING" "$out_warn"
case "$out_warn" in
    *STUB-PLAIN-DETAIL*) assert_fail "apply: plain plugin output stays in the log" ;;
    *) assert_pass "apply: plain plugin output stays in the log" ;;
esac

echo "Test: with no writable log the plugin output goes to the terminal"
: > "$TMP/not-a-dir"
out_nolog=$(HIMMEL_UPDATE_VERBOSE=0 HIMMEL_UPDATE_LOG_DIR="$TMP/not-a-dir" HIMMEL_UPDATE_EXTERNAL_TTL_HOURS=0 USERPROFILE='' HOME="$fake_home" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_warn" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "no log: plain plugin output reaches the terminal" "STUB-PLAIN-DETAIL" "$out_nolog"
case "$out_nolog" in
    *"in the log"*) assert_fail "no log: no line points at a log" ;;
    *) assert_pass "no log: no line points at a log" ;;
esac

echo "Test: apply mode sweeps stale (>24h) temp_git_* dirs from the plugin cache, spares fresh ones"
make_mock_clone
fake_home_sweep="$TMP/fake-home-sweep"
mkdir -p "$fake_home_sweep/.claude"
cat > "$fake_home_sweep/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "qmd@himmel": true
  }
}
EOF
cache_sweep="$fake_home_sweep/.claude/plugins/cache"
mkdir -p "$cache_sweep/temp_git_old" "$cache_sweep/temp_git_new" "$cache_sweep/temp_git_boundary"
touch -t 202001010000 "$cache_sweep/temp_git_old"
backdate "$cache_sweep/temp_git_boundary" "$(($(date +%s) - 30 * 3600))"
log_sweep="$TMP/claude-invocations-sweep.log"
: > "$log_sweep"
claude_stub_sweep="$TMP/claude-logging-stub-sweep"
make_claude_logging_stub "$claude_stub_sweep" "$log_sweep"

rc=0
out_sweep=$(USERPROFILE='' HOME="$fake_home_sweep" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_sweep" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_sweep/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?

if [ ! -d "$cache_sweep/temp_git_old" ]; then
    assert_pass "apply mode removes the >24h-old temp_git_* dir"
else
    assert_fail "apply mode removes the >24h-old temp_git_* dir — still present — out: $out_sweep"
fi
if [ -d "$cache_sweep/temp_git_new" ]; then
    assert_pass "apply mode spares the fresh temp_git_* dir"
else
    assert_fail "apply mode spares the fresh temp_git_* dir — was removed"
fi
if [ ! -d "$cache_sweep/temp_git_boundary" ]; then
    assert_pass "apply mode removes a 30h-old temp_git_* dir (24-48h boundary)"
else
    assert_fail "apply mode removes a 30h-old temp_git_* dir (24-48h boundary) — still present — out: $out_sweep"
fi

echo "Test: check mode never sweeps the plugin cache"
make_mock_clone
fake_home_sweep_check="$TMP/fake-home-sweep-check"
mkdir -p "$fake_home_sweep_check/.claude"
cat > "$fake_home_sweep_check/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "qmd@himmel": true
  }
}
EOF
cache_sweep_check="$fake_home_sweep_check/.claude/plugins/cache"
mkdir -p "$cache_sweep_check/temp_git_old"
touch -t 202001010000 "$cache_sweep_check/temp_git_old"
log_sweep_check="$TMP/claude-invocations-sweep-check.log"
: > "$log_sweep_check"
claude_stub_sweep_check="$TMP/claude-logging-stub-sweep-check"
make_claude_logging_stub "$claude_stub_sweep_check" "$log_sweep_check"

rc=0
out_sweep_check=$(USERPROFILE='' HOME="$fake_home_sweep_check" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_sweep_check" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_sweep_check/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?

if [ -d "$cache_sweep_check/temp_git_old" ]; then
    assert_pass "check mode never removes plugin-cache temp_git_* dirs"
else
    assert_fail "check mode never removes plugin-cache temp_git_* dirs — was removed — out: $out_sweep_check"
fi

echo "Test: url-sourced @himmel plugins update, checkout-sourced ones do not"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin"
cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "himmel",
  "plugins": [
    { "name": "qmd", "source": "./plugins/qmd" },
    { "name": "obsidian-second-brain",
      "source": { "source": "url", "url": "https://example.invalid/osb.git", "ref": "v1" } },
    { "name": "mono-sub",
      "source": { "source": "git-subdir", "url": "https://example.invalid/m.git", "path": "p", "ref": "v1" } }
  ]
}
EOF
fake_home_url="$TMP/fake-home-url"
mkdir -p "$fake_home_url/.claude"
cat > "$fake_home_url/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "qmd@himmel": true,
    "obsidian-second-brain@himmel": true,
    "mono-sub@himmel": false,
    "unlisted@himmel": true,
    "ponytail@ponytail": true
  }
}
EOF
log_url="$TMP/claude-invocations-url.log"
: > "$log_url"
claude_stub_url="$TMP/claude-logging-stub-url"
make_claude_logging_stub "$claude_stub_url" "$log_url"

rc=0
USERPROFILE='' HOME="$fake_home_url" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_url" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_url/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" >/dev/null 2>&1 || rc=$?
log_url_content="$(cat "$log_url")"
assert_contains "updates the url-sourced @himmel plugin" "plugin update obsidian-second-brain@himmel" "$log_url_content"
assert_contains "updates the git-subdir-sourced @himmel plugin" "plugin update mono-sub@himmel" "$log_url_content"
assert_contains "still updates the non-@himmel plugin" "plugin update ponytail@ponytail" "$log_url_content"
assert_not_contains "never updates the checkout-sourced @himmel plugin" "plugin update qmd@himmel" "$log_url_content"
assert_not_contains "never updates an @himmel plugin absent from the manifest" "plugin update unlisted@himmel" "$log_url_content"

rm -rf "$fake_home_url/.himmel/state"
: > "$log_url"
out_url_check=$(USERPROFILE='' HOME="$fake_home_url" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_url" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_url/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the url-sourced @himmel plugin" "obsidian-second-brain@himmel" "$out_url_check"
assert_not_contains "check mode does not list the checkout-sourced plugin as would-update" "      qmd@himmel" "$out_url_check"

echo "Test: a checkout-sourced @himmel plugin updates only when its installed version lags plugin.json"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin"
cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{
  "name": "himmel",
  "plugins": [
    { "name": "qmd", "source": "./plugins/qmd" },
    { "name": "telegram-himmel", "source": "./plugins/telegram-himmel" },
    { "name": "no-manifest", "source": "./plugins/no-manifest" },
    { "name": "not-installed", "source": "./plugins/not-installed" }
  ]
}
EOF
for _p in qmd:1.0.0 telegram-himmel:0.0.11 not-installed:2.0.0; do
    mkdir -p "$CHECKOUT_DIR/marketplace/plugins/${_p%%:*}/.claude-plugin"
    printf '{"name":"%s","version":"%s"}\n' "${_p%%:*}" "${_p#*:}" \
        > "$CHECKOUT_DIR/marketplace/plugins/${_p%%:*}/.claude-plugin/plugin.json"
done
fake_home_ver="$TMP/fake-home-ver"
mkdir -p "$fake_home_ver/.claude/plugins"
cat > "$fake_home_ver/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "qmd@himmel": true,
    "telegram-himmel@himmel": true,
    "no-manifest@himmel": true,
    "not-installed@himmel": true
  }
}
EOF
cat > "$fake_home_ver/.claude/plugins/installed_plugins.json" <<'EOF'
{
  "version": 2,
  "plugins": {
    "qmd@himmel": [ { "scope": "user", "version": "1.0.0" } ],
    "telegram-himmel@himmel": [
      { "scope": "project", "projectPath": "/x", "version": "0.0.11" },
      { "scope": "user", "version": "0.0.10" }
    ],
    "no-manifest@himmel": [ { "scope": "user", "version": "0.1.0" } ]
  }
}
EOF
log_ver="$TMP/claude-invocations-ver.log"
: > "$log_ver"
claude_stub_ver="$TMP/claude-logging-stub-ver"
make_claude_bump_stub "$claude_stub_ver" "$log_ver" 0.0.11

rc=0
USERPROFILE='' HOME="$fake_home_ver" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_ver" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_ver/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then
    assert_pass "version-bump run completed (rc=$rc)"
else
    assert_fail "version-bump run completed (rc=$rc)"
fi
log_ver_content="$(cat "$log_ver")"
assert_contains "updates the version-bumped checkout plugin" "plugin update telegram-himmel@himmel" "$log_ver_content"
assert_not_contains "never updates a checkout plugin already at its plugin.json version" "plugin update qmd@himmel" "$log_ver_content"
assert_not_contains "never updates a checkout plugin with no plugin.json" "plugin update no-manifest@himmel" "$log_ver_content"
assert_not_contains "never updates a checkout plugin with no install record" "plugin update not-installed@himmel" "$log_ver_content"

: > "$log_ver"
jq '.plugins["telegram-himmel@himmel"] |= map(if .scope == "user" then .version = "0.0.10" else . end)' "$fake_home_ver/.claude/plugins/installed_plugins.json" > "$TMP/ver-registry.json" && cp "$TMP/ver-registry.json" "$fake_home_ver/.claude/plugins/installed_plugins.json"
out_ver_check=$(USERPROFILE='' HOME="$fake_home_ver" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_ver" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_ver/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "check mode lists the version-bumped checkout plugin" "      telegram-himmel@himmel" "$out_ver_check"
assert_not_contains "check mode does not list the current checkout plugin" "      qmd@himmel" "$out_ver_check"

echo "Test: one failing plugin update is reported and does not stop the others"
make_mock_clone
fake_home_fail="$TMP/fake-home-fail"
mkdir -p "$fake_home_fail/.claude"
cat > "$fake_home_fail/.claude/settings.json" <<'EOF'
{
  "enabledPlugins": {
    "codex@openai-codex": false,
    "ponytail@ponytail": true
  }
}
EOF
log_fail="$TMP/claude-invocations-fail.log"
: > "$log_fail"
claude_stub_fail="$TMP/claude-failing-stub"
make_claude_failing_stub "$claude_stub_fail" "$log_fail" "codex@openai-codex"
rc=0
out_fail=$(USERPROFILE='' HOME="$fake_home_fail" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_fail" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_fail/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
log_fail_content="$(cat "$log_fail")"
assert_contains "failing spec was attempted" "plugin update codex@openai-codex" "$log_fail_content"
assert_contains "spec after the failure still updates" "plugin update ponytail@ponytail" "$log_fail_content"
assert_contains "failed spec is reported" "warn: failed to update: codex@openai-codex" "$out_fail"
assert_not_contains "succeeding spec is not reported as failed" "failed to update:.*ponytail@ponytail" "$out_fail"
if [ "$rc" -eq 0 ]; then
    assert_pass "a failed plugin update does not fail the run (rc=$rc)"
else
    assert_fail "a failed plugin update failed the run (rc=$rc) — out: $out_fail"
fi


echo "Test: (12026) the catch-up updates the USER-scope entry --versions reads, not the cwd project entry"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/.claude-plugin" "$CHECKOUT_DIR/marketplace/plugins/himmel-ops/.claude-plugin"
cat > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json" <<'EOF'
{ "name": "himmel", "plugins": [ { "name": "himmel-ops", "source": "./plugins/himmel-ops" } ] }
EOF
printf '{"name":"himmel-ops","version":"0.4.242"}\n' > "$CHECKOUT_DIR/marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"
fake_home_scope="$TMP/fake-home-scope"
mkdir -p "$fake_home_scope/.claude/plugins"
printf '{"enabledPlugins":{"himmel-ops@himmel":true}}\n' > "$fake_home_scope/.claude/settings.json"
jq -n --arg p "$CHECKOUT_DIR" '{version:2,plugins:{"himmel-ops@himmel":[
  {scope:"user",version:"0.4.240",installPath:"/x/0.4.240"},
  {scope:"project",projectPath:$p,version:"0.4.240",installPath:"/x/0.4.240"}]}}' \
    > "$fake_home_scope/.claude/plugins/installed_plugins.json"
claude_stub_scope="$TMP/claude-scope-stub"
cat > "$claude_stub_scope" <<'EOF'
#!/bin/bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
[ "$1 $2" = "plugin update" ] || exit 0
spec="$3"; name="${spec%@*}"; scope=""
[ "${4:-}" = "--scope" ] && scope="${5:-}"
reg="$HOME/.claude/plugins/installed_plugins.json"
new="$(jq -r .version "$DRIFT_SCOPE_TREE/$name/.claude-plugin/plugin.json")"
if [ -z "$scope" ]; then
    jq -e --arg k "$spec" --arg p "$PWD" '.plugins[$k][] | select(.scope == "project" and .projectPath == $p)' "$reg" >/dev/null && scope=project || scope=user
fi
jq --arg k "$spec" --arg s "$scope" --arg v "$new" --arg p "$PWD" \
    '.plugins[$k] |= map(if .scope == $s and ($s == "user" or .projectPath == $p) then .version = $v else . end)' "$reg" > "$reg.new" && mv "$reg.new" "$reg"
exit 0
EOF
chmod +x "$claude_stub_scope"
rc=0
USERPROFILE='' HOME="$fake_home_scope" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_scope" DRIFT_SCOPE_TREE="$CHECKOUT_DIR/marketplace/plugins" \
      HERMES_HOME="$TMP/no-hermes" CLAUDE_USER_SETTINGS="$fake_home_scope/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" >/dev/null 2>&1 || rc=$?
out_scope="$(USERPROFILE='' HOME="$fake_home_scope" HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_scope" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_scope/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --versions 2>&1)" || true
user_ver_scope="$(jq -r '.plugins["himmel-ops@himmel"][] | select(.scope == "user") | .version' "$fake_home_scope/.claude/plugins/installed_plugins.json")"
if [ "$user_ver_scope" = "0.4.242" ]; then
    assert_pass "(12026) the user-scope entry reads the checkout version after one update run"
else
    assert_fail "(12026) the user-scope entry reads the checkout version after one update run — got '$user_ver_scope'"
fi
assert_not_contains "(12026) --versions reports no plugin version drift after the update" "version drift" "$out_scope"



wnew() {
    make_mock_clone
    W="$TMP/w-$1"; W_HOME="$W/home"; W_LOG="$W/log"
    mkdir -p "$W_HOME/.claude/plugins/marketplaces" "$W/stub/move" "$W/stub/fail" "$W/stub/note" "$W/stub/restore" "$W/stub/add" "$CHECKOUT_DIR/marketplace/.claude-plugin"
    : > "$W_LOG"
    W_REG="$W_HOME/.claude/plugins/installed_plugins.json"
    W_TSV="$W_HOME/.himmel/state/external-refresh.tsv"
    cat > "$W/claude" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
reg="$HOME/.claude/plugins/installed_plugins.json"
apply() {
    local f="$STUB_DIR/move/$1" v s
    [ -f "$f" ] || return 0
    read -r v s < "$f" # read-sink-ok: a log the test itself wrote
    jq --arg k "$1" --arg v "$v" --arg s "$s" '.plugins[$k] |= map(if .scope == "user" then
        (if $v != "-" then .version = $v else . end) | (if $s != "-" then .gitCommitSha = $s else . end) else . end)' "$reg" > "$reg.new" && mv "$reg.new" "$reg"
}
case "$1 $2" in
    "plugin update") [ ! -f "$STUB_DIR/fail/$3" ] || exit 1; apply "$3"
        [ ! -f "$STUB_DIR/other-run" ] || cat "$STUB_DIR/other-run" >> "$HOME/.himmel/state/external-refresh.tsv" ;;
    "plugin install") if [ -f "$STUB_DIR/fail/$3.install-once" ]; then rm "$STUB_DIR/fail/$3.install-once"; exit 1; fi
        [ ! -f "$STUB_DIR/add/$3" ] || { jq --arg k "$3" '.plugins[$k] += [{scope:"user",version:"1.0.0"}]' "$reg" > "$reg.new" && mv "$reg.new" "$reg"; }
        jq --arg k "$3" '.enabledPlugins[$k] = true' "$CLAUDE_USER_SETTINGS" > "$CLAUDE_USER_SETTINGS.new" && mv "$CLAUDE_USER_SETTINGS.new" "$CLAUDE_USER_SETTINGS"
        [ ! -f "$STUB_DIR/note/$3" ] || echo "warning: REINSTALL-NOTE"
        [ ! -f "$STUB_DIR/restore/$3" ] || mkdir -p "$(cat "$STUB_DIR/restore/$3")"
        [ -f "$STUB_DIR/move/$3.reinstall" ] && { mv "$STUB_DIR/move/$3.reinstall" "$STUB_DIR/move/$3"; apply "$3"; } ;;
esac
exit 0
STUB
    chmod +x "$W/claude"
}
wrun() {
    USERPROFILE='' HOME="$W_HOME" HIMMEL_UPDATE_CLAUDE_BIN="$W/claude" HERMES_HOME="$TMP/no-hermes" \
        CLAUDE_USER_SETTINGS="$W_HOME/.claude/settings.json" STUB_LOG="$W_LOG" STUB_DIR="$W/stub" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1 || true
}
wcalls() { grep -c "^plugin update" "$W_LOG" || true; }
wmanifest() { printf '{"name":"himmel","plugins":%s}\n' "$1" > "$CHECKOUT_DIR/marketplace/.claude-plugin/marketplace.json"; }
wrow() { awk -F'\t' -v i="$1" '$1 == i {print $4 "|" $2}' "$W_TSV" 2>/dev/null; }
wage() {
    awk -F'\t' -v OFS='\t' -v i="$1" -v e="$(( $(date +%s) - $2 * 3600 ))" '$1 == i {$3 = e} {print}' "$W_TSV" > "$W_TSV.n" && mv "$W_TSV.n" "$W_TSV"
}
SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

echo "Test: (12969 a-d) 32 current plugins plus 2 behind spawn the CLI exactly twice"
wnew a
mp="$W_HOME/.claude/plugins/marketplaces/extmp"
mkdir -p "$mp/.claude-plugin"
printf '{"extmp":{"installLocation":"%s","autoUpdate":true}}\n' "$mp" > "$W_HOME/.claude/plugins/known_marketplaces.json"
manifest_items='[' ; enabled='{' ; reg='{"version":2,"plugins":{' ; ext='['
for i in 1 2 3 4 5 6 7 8 9 10; do
    mkdir -p "$W_HOME/inst/v$i" "$W_HOME/inst/r$i" "$mp/r$i/.claude-plugin"
    ext="$ext{\"name\":\"v$i\",\"version\":\"1.0.0\",\"source\":\"./v$i\"},{\"name\":\"r$i\",\"source\":\"./r$i\"},"
    printf '{"name":"r%s","version":"2.0.0"}\n' "$i" > "$mp/r$i/.claude-plugin/plugin.json"
    enabled="$enabled\"v$i@extmp\":true,\"r$i@extmp\":true,"
    reg="$reg\"v$i@extmp\":[{\"scope\":\"user\",\"version\":\"1.0.0\",\"installPath\":\"$W_HOME/inst/v$i\"}],\"r$i@extmp\":[{\"scope\":\"user\",\"version\":\"2.0.0\",\"installPath\":\"$W_HOME/inst/r$i\"}],"
done
ext="$ext{\"name\":\"late\",\"version\":\"3.0.0\",\"source\":\"./late\"}]"
printf '{"name":"extmp","plugins":%s}\n' "$ext" > "$mp/.claude-plugin/marketplace.json"
enabled="$enabled\"late@extmp\":true,"
reg="$reg\"late@extmp\":[{\"scope\":\"user\",\"version\":\"2.0.0\",\"installPath\":\"$W_HOME/inst/v1\"}],"
for i in 1 2 3 4 5 6 7 8 9 10 11; do
    mkdir -p "$W_HOME/inst/s$i"
    manifest_items="$manifest_items{\"name\":\"s$i\",\"source\":{\"source\":\"url\",\"url\":\"https://example.invalid/s$i.git\",\"sha\":\"$SHA_A\"}},"
    enabled="$enabled\"s$i@himmel\":true,"
    reg="$reg\"s$i@himmel\":[{\"scope\":\"user\",\"version\":\"1.0.0\",\"gitCommitSha\":\"$SHA_A\",\"installPath\":\"$W_HOME/inst/s$i\"}],"
done
mkdir -p "$W_HOME/inst/cook" "$W_HOME/inst/shab"
manifest_items="$manifest_items{\"name\":\"cook\",\"source\":{\"source\":\"url\",\"url\":\"https://example.invalid/c.git\",\"sha\":\"$SHA_A\"}},{\"name\":\"shab\",\"source\":{\"source\":\"url\",\"url\":\"https://example.invalid/b.git\",\"sha\":\"$SHA_B\"}}]"
enabled="$enabled\"cook@himmel\":true,\"shab@himmel\":true}"
reg="$reg\"cook@himmel\":[{\"scope\":\"user\",\"version\":\"${SHA_A:0:12}\",\"installPath\":\"$W_HOME/inst/cook\"}],\"shab@himmel\":[{\"scope\":\"user\",\"version\":\"1.0.0\",\"gitCommitSha\":\"$SHA_A\",\"installPath\":\"$W_HOME/inst/shab\"}]}}"
wmanifest "$manifest_items"
printf '{"enabledPlugins":%s}\n' "$enabled" > "$W_HOME/.claude/settings.json"
printf '%s\n' "$reg" > "$W_REG"
printf '3.0.0 -\n' > "$W/stub/move/late@extmp"
printf '1.0.0 %s\n' "$SHA_B" > "$W/stub/move/shab@himmel"
out_a="$(wrun --check)"
assert_contains "(b) check mode lists the version-behind plugin" "      late@extmp" "$out_a"
assert_contains "(b) check mode lists the sha-behind plugin" "      shab@himmel" "$out_a"
assert_not_contains "(b) check mode lists no current plugin" "      s1@himmel\|      v1@extmp\|      r1@extmp\|      cook@himmel" "$out_a"
out_a="$(wrun)"
n_a="$(wcalls)"
if [ "$n_a" = 2 ]; then assert_pass "(a) 32 current plus 2 behind: exactly 2 plugin update calls"; else assert_fail "(a) expected 2 plugin update calls, got $n_a — log: $(cat "$W_LOG")"; fi # read-sink-ok: a log the test itself wrote
assert_not_contains "(c) a cook-shaped entry (hex-prefix version, no gitCommitSha) is current" "plugin update cook@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(a) one summary line counts the outcome" "32 current, 2 updated, 0 still behind, 0 failed" "$out_a"
: > "$W_LOG"
rm -rf "$W_HOME/inst/s1"
wrun >/dev/null
assert_contains "(d) a missing installPath makes a current plugin due" "plugin update s1@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 e, e2) a ref plugin is called only when its recorded pin differs; an ahead plugin is never called"
wnew e
wmanifest '[{"name":"refp","source":{"source":"git-subdir","url":"https://example.invalid/r.git","path":"p","ref":"v1.1.0"}},{"name":"aheadp","source":"./plugins/aheadp"}]'
mkdir -p "$CHECKOUT_DIR/marketplace/plugins/aheadp/.claude-plugin"
printf '{"name":"aheadp","version":"1.9.0"}\n' > "$CHECKOUT_DIR/marketplace/plugins/aheadp/.claude-plugin/plugin.json"
mkdir -p "$W_HOME/inst/refp" "$W_HOME/inst/aheadp"
printf '{"enabledPlugins":{"refp@himmel":true,"aheadp@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"refp@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"aheadp@himmel":[{"scope":"user","version":"2.0.0","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/refp" "$W_HOME/inst/aheadp" > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'refp@himmel\tv1.1.0\t%s\tok\n' "$(date +%s)" > "$W_TSV"
wrun >/dev/null
assert_not_contains "(e) a ref plugin whose row pin equals the ref is skipped" "plugin update refp@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_not_contains "(e2) a want plugin ahead of the offered version is never called" "plugin update aheadp@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_not_contains "(e2) and never reinstalled" "install aheadp@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
printf 'refp@himmel\tv1.0.0\t%s\tok\n' "$(date +%s)" > "$W_TSV"
wrun >/dev/null
assert_contains "(e) a ref plugin whose row pin differs is called" "plugin update refp@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 f, g, h, j) unknown and project-only plugins follow their row; --refresh-external forces; check writes nothing"
wnew g
wmanifest '[]'
printf '{"enabledPlugins":{"ponytail@ponytail":true,"coderabbit@claude-plugins-official":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"ponytail@ponytail":[{"scope":"user","version":"1.0.0"}],"coderabbit@claude-plugins-official":[{"scope":"project","projectPath":"/x","version":"1.0.0"}]}}\n' > "$W_REG"
wrun --check >/dev/null
if [ ! -e "$W_TSV" ]; then assert_pass "(j) check mode writes no state file"; else assert_fail "(j) check mode wrote $W_TSV"; fi
wrun >/dev/null
assert_contains "(f) an unknown plugin is called with no row" "plugin update ponytail@ponytail" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(f) a project-only plugin is called with no row" "plugin update coderabbit@claude-plugins-official" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(g) the outcome is recorded ok" "ok|" "$(wrow ponytail@ponytail)"
: > "$W_LOG"
out_g="$(wrun)"
if [ "$(wcalls)" = 0 ]; then assert_pass "(g) a fresh row means no call"; else assert_fail "(g) fresh rows were called again: $(cat "$W_LOG")"; fi # read-sink-ok: a log the test itself wrote
assert_contains "(g) the deferral is counted" "2 deferred (TTL)" "$out_g"
wrun --refresh-external >/dev/null
if [ "$(wcalls)" = 2 ]; then assert_pass "(h) --refresh-external forces both"; else assert_fail "(h) --refresh-external made $(wcalls) calls"; fi
: > "$W_LOG"
HIMMEL_UPDATE_EXTERNAL_TTL_HOURS=0 wrun >/dev/null
if [ "$(wcalls)" = 2 ]; then assert_pass "(h) a TTL of 0 means every run"; else assert_fail "(h) TTL 0 made $(wcalls) calls"; fi

echo "Test: (12969 i) one failing item leaves the others' rows ok and is retried alone after the TTL"
wnew i
wmanifest '[]'
printf '{"enabledPlugins":{"bad@x":true,"good@x":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"bad@x":[{"scope":"user","version":"1.0.0"}],"good@x":[{"scope":"user","version":"1.0.0"}]}}\n' > "$W_REG"
: > "$W/stub/fail/bad@x"
wrun >/dev/null
assert_contains "(i) the failing item's row is failed" "failed|" "$(wrow bad@x)"
assert_contains "(i) the other item's row is ok" "ok|" "$(wrow good@x)"
: > "$W_LOG"
out_i="$(wrun)"
if [ "$(wcalls)" = 0 ]; then assert_pass "(i) within the TTL nothing is called"; else assert_fail "(i) calls within the TTL: $(cat "$W_LOG")"; fi # read-sink-ok: a log the test itself wrote
assert_contains "(i) the failure is printed every run" "bad@x: last attempt failed" "$out_i"
wage bad@x 25
rm -f "$W/stub/fail/bad@x"
wrun >/dev/null
assert_contains "(i) after the TTL the failed item is retried" "plugin update bad@x" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_not_contains "(i) and only it" "plugin update good@x" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 l, m) a call that moves nothing is still behind after one reinstall; one that moves is updated"
wnew l
wmanifest '[{"name":"hall","source":{"source":"url","url":"https://example.invalid/h.git","sha":"'"$SHA_B"'"}},{"name":"mover","source":{"source":"url","url":"https://example.invalid/m.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/hall" "$W_HOME/inst/mover"
printf '{"enabledPlugins":{"hall@himmel":true,"mover@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"hall@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"mover@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/hall" "$SHA_A" "$W_HOME/inst/mover" > "$W_REG"
printf '1.0.0 %s\n' "$SHA_B" > "$W/stub/move/mover@himmel"
out_l="$(wrun)"
assert_contains "(l) the unmoved plugin is reported still behind" "still behind" "$out_l"
assert_contains "(l) with its installed and offered values" "hall@himmel" "$(printf '%s\n' "$out_l" | grep 'still behind')"
assert_contains "(l) one reinstall pair" "uninstall --keep-data hall@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(l) its install half" "plugin install hall@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(l) the row is stale" "stale|" "$(wrow hall@himmel)"
assert_contains "(m) the mover is counted updated with one call" "1 updated, 1 still behind" "$out_l"
if [ "$(grep -c '^plugin update mover@himmel' "$W_LOG")" = 1 ] && ! grep -q 'install mover@himmel' "$W_LOG"; then assert_pass "(m) the mover took one call and no reinstall"; else assert_fail "(m) mover calls: $(cat "$W_LOG")"; fi # read-sink-ok: a log the test itself wrote
: > "$W_LOG"
wrun >/dev/null
assert_not_contains "(l) no call on the next run within the TTL" "hall@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 m1, m3, m2) known ref bump, first-sight ref, unknown outcome"
wnew m
wmanifest '[{"name":"bump","source":{"source":"git-subdir","url":"https://example.invalid/b.git","path":"p","ref":"v1.1.0"}},{"name":"uiux","source":{"source":"url","url":"https://example.invalid/u.git","ref":"v2.15.0"}}]'
mkdir -p "$W_HOME/inst/bump" "$W_HOME/inst/uiux" "$W_HOME/inst/unk" "$W_HOME/inst/unk2"
printf '{"enabledPlugins":{"bump@himmel":true,"uiux@himmel":true,"unk@zz":true,"unk2@zz":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"bump@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"uiux@himmel":[{"scope":"user","version":"2.13.0","gitCommitSha":"%s","installPath":"%s"}],"unk@zz":[{"scope":"user","version":"1.0.0","installPath":"%s"}],"unk2@zz":[{"scope":"user","version":"1.0.0","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/bump" "$SHA_A" "$W_HOME/inst/uiux" "$W_HOME/inst/unk" "$W_HOME/inst/unk2" > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'bump@himmel\tv1.0.0\t%s\tok\n' "$(( $(date +%s) - 90000 ))" > "$W_TSV"
printf '1.1.0 -\n' > "$W/stub/move/unk@zz"
out_m="$(wrun)"
assert_contains "(m1) a known ref bump that does not move is reinstalled once" "uninstall --keep-data bump@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(m1) and reported still behind" "bump@himmel" "$(printf '%s\n' "$out_m" | grep 'still behind')"
assert_contains "(m1) the row keeps the old pin" "stale|v1.0.0" "$(wrow bump@himmel)"
assert_not_contains "(m3) a first-sight ref gets no reinstall" "uiux@himmel" "$(grep 'install' "$W_LOG" | grep -v '^plugin update' || true)"
assert_contains "(m3) its row records the ref as ok" "ok|v2.15.0" "$(wrow uiux@himmel)"
assert_contains "(m2) unknown moved counts updated; unknown unmoved and first-sight ref count current" "2 current, 1 updated, 1 still behind" "$out_m"

echo "Test: (12969 n) a project-only plugin is never reinstalled at another scope"
wnew n1
wmanifest '[]'
mkdir -p "$W_HOME/.claude/plugins/marketplaces/extmp/.claude-plugin" "$W_HOME/inst/proj"
printf '{"name":"extmp","plugins":[{"name":"proj","version":"2.0.0","source":"./proj"}]}\n' > "$W_HOME/.claude/plugins/marketplaces/extmp/.claude-plugin/marketplace.json"
printf '{"enabledPlugins":{"proj@extmp":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"proj@extmp":[{"scope":"project","projectPath":"/x","version":"1.0.0","installPath":"%s"}]}}\n' "$W_HOME/inst/proj" > "$W_REG"
out_n="$(wrun)"
assert_not_contains "(n) no uninstall for a project-only plugin" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(n) it is reported still behind" "still behind: proj@extmp" "$out_n"

echo "Test: (12969 o) a deleted install directory is reinstalled when the update call restores nothing"
wnew o
wmanifest '[{"name":"gone","source":{"source":"url","url":"https://example.invalid/g.git","sha":"'"$SHA_A"'"}}]'
printf '{"enabledPlugins":{"gone@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"gone@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/gone" > "$W_REG"
: > "$W/stub/fail/gone@himmel.install-once"
: > "$W/stub/note/gone@himmel"
out_o="$(HIMMEL_UPDATE_VERBOSE=0 wrun)"
assert_contains "(o) it is reinstalled" "plugin install gone@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_not_contains "(o) without an uninstall, which would drop saved options" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
if [ "$(grep -c '^plugin install gone@himmel' "$W_LOG")" = 2 ]; then assert_pass "(o) a failed install is retried once"; else assert_fail "(o) install calls: $(cat "$W_LOG")"; fi # read-sink-ok: a log the test itself wrote
assert_contains "(o) a reinstall warning reaches the terminal" "REINSTALL-NOTE" "$out_o"
assert_not_contains "(o) and it is not counted as updated" "1 updated" "$out_o"

echo "Test: (12969 lost) a lost plugin is installed again only while it is on, and counted only when it is back"
wnew read-lost
wmanifest '[{"name":"lost","source":{"source":"url","url":"https://example.invalid/u.git","sha":"'"$SHA_B"'"}}]'
printf '{"enabledPlugins":{}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"lost@himmel":[{"scope":"project","version":"1.0.0"}]}}\n' > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'lost@himmel\t%s\t1\tgone\n' "$SHA_B" > "$W_TSV"
out_lost="$(wrun)"
assert_contains "(lost) a project record does not stop the install" "plugin install lost@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(lost) an install that restores nothing is not updated" "0 updated" "$out_lost"
assert_contains "(lost) and stays on record" "gone|" "$(wrow lost@himmel)"
: > "$W/stub/add/lost@himmel"
wrun >/dev/null
assert_contains "(lost) a restored record is ok" "ok|" "$(wrow lost@himmel)"
printf '{"enabledPlugins":{"lost@himmel":false}}\n' > "$W_HOME/.claude/settings.json"
printf 'lost@himmel\t%s\t1\tgone\n' "$SHA_B" > "$W_TSV"
printf '{"version":2,"plugins":{}}\n' > "$W_REG"
: > "$W_LOG"
wrun >/dev/null
assert_not_contains "(lost) one you turned off is left off" "lost@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 options) a plugin that takes options is never uninstalled; another run's row is kept"
wnew read-options
wmanifest '[{"name":"opt","source":{"source":"url","url":"https://example.invalid/o.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/opt/.claude-plugin"
printf '{"name":"opt","userConfig":{"token":{"sensitive":true}}}\n' > "$W_HOME/inst/opt/.claude-plugin/plugin.json"
printf '{"enabledPlugins":{"opt@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"opt@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/opt" > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'other@x\t-\t1\tok\n' > "$W_TSV"
printf 'late@x\t-\t1\tgone\n' > "$W/stub/other-run"
out_opt="$(wrun)"
assert_not_contains "(options) no uninstall" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(options) it says why" "takes options of yours" "$out_opt"
assert_contains "(options) the row another run wrote meanwhile survives" "gone|" "$(wrow late@x)"

echo "Test: (12969 p) a failed sha-pinned update waits for the TTL"
wnew p
wmanifest '[{"name":"boom","source":{"source":"url","url":"https://example.invalid/b.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/boom"
printf '{"enabledPlugins":{"boom@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"boom@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/boom" > "$W_REG"
: > "$W/stub/fail/boom@himmel"
wrun >/dev/null
assert_contains "(p) the first run attempts the update" "plugin update boom@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
: > "$W_LOG"
wrun >/dev/null
assert_not_contains "(p) no second call within the TTL" "plugin update boom@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 q) a ref recorded as current is checked again after the TTL, without a reinstall"
wnew q
wmanifest '[{"name":"refq","source":{"source":"url","url":"https://example.invalid/r.git","ref":"main"}}]'
mkdir -p "$W_HOME/inst/refq"
printf '{"enabledPlugins":{"refq@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"refq@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/refq" > "$W_REG"
wrun >/dev/null
wage refq@himmel 25
: > "$W_LOG"
wrun >/dev/null
assert_contains "(q) it is called again" "plugin update refq@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_not_contains "(q) and not reinstalled" "uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 r) a failed ref check stays reported within the TTL"
: > "$W/stub/fail/refq@himmel"
wage refq@himmel 25
wrun >/dev/null
out_r="$(wrun)"
assert_contains "(r) the failure is printed" "refq@himmel: last attempt failed" "$out_r"

echo "Test: (12969 s) a reinstall that restores the directory at the same commit is not still behind"
wnew s
wmanifest '[{"name":"back","source":{"source":"url","url":"https://example.invalid/k.git","ref":"v1"}}]'
printf '{"enabledPlugins":{"back@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"back@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/back" > "$W_REG"
printf '%s\n' "$W_HOME/inst/back" > "$W/stub/restore/back@himmel"
out_s="$(wrun)"
assert_contains "(s) it is reinstalled" "plugin install back@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(s) and counted updated" "1 updated, 0 still behind" "$out_s"

echo "Test: (12969 t) a restored directory does not hide a ref that changed and did not move"
wnew t
wmanifest '[{"name":"bumped","source":{"source":"url","url":"https://example.invalid/t.git","ref":"v2"}}]'
printf '{"enabledPlugins":{"bumped@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"bumped@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/bumped" > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'bumped@himmel\tv1\t%s\tok\n' "$(date +%s)" > "$W_TSV"
printf '%s\n' "$W_HOME/inst/bumped" > "$W/stub/restore/bumped@himmel"
out_t="$(wrun)"
assert_contains "(t) it is reported still behind" "0 updated, 1 still behind" "$out_t"
assert_contains "(t) the row keeps the old pin" "stale|v1" "$(wrow bumped@himmel)"

echo "Test: (12969 k2) --only marketplaces persists its rows"
wnew k
wmanifest '[]'
mkdir -p "$W_HOME/.claude/plugins/marketplaces/manual1"
printf '{"manual1":{"installLocation":"%s","autoUpdate":false}}\n' "$W_HOME/.claude/plugins/marketplaces/manual1" > "$W_HOME/.claude/plugins/known_marketplaces.json"
printf '{"enabledPlugins":{}}\n' > "$W_HOME/.claude/settings.json"
wrun --only marketplaces >/dev/null
assert_contains "(k2) a mkt: row is written" "ok|" "$(wrow mkt:manual1)"
assert_contains "(k2) the marketplace was updated" "plugin marketplace update manual1" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
: > "$W_LOG"
wrun --only marketplaces >/dev/null
assert_contains "(k2) --only marketplaces behaves as --refresh-external for marketplaces" "plugin marketplace update manual1" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
echo "Test: (12969 u) a plugin that is off, or has saved options, is never reinstalled"
wnew u
wmanifest '[{"name":"off","source":{"source":"url","url":"https://example.invalid/o.git","sha":"'"$SHA_B"'"}},{"name":"opts","source":{"source":"url","url":"https://example.invalid/p.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/off" "$W_HOME/inst/opts"
printf '{"enabledPlugins":{"off@himmel":false,"opts@himmel":true},"pluginConfigs":{"opts@himmel":{"options":{"k":"v"}}}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"off@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"opts@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/off" "$SHA_A" "$W_HOME/inst/opts" > "$W_REG"
out_u="$(wrun)"
assert_not_contains "(u) neither is uninstalled" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(u) the off one is still off" "false" "$(jq -r '.enabledPlugins["off@himmel"]' "$W_HOME/.claude/settings.json")"
assert_contains "(u) both are reported still behind" "0 updated, 2 still behind" "$out_u"

echo "Test: (12969 v) the plugin.json version wins over the entry's version"
wnew v
mp="$W_HOME/.claude/plugins/marketplaces/extmp"
mkdir -p "$mp/.claude-plugin" "$mp/p/.claude-plugin" "$W_HOME/inst/p"
printf '{"name":"p","version":"1.1.0"}\n' > "$mp/p/.claude-plugin/plugin.json"
printf '{"name":"extmp","plugins":[{"name":"p","version":"1.0.0","source":"./p"}]}\n' > "$mp/.claude-plugin/marketplace.json"
wmanifest '[]'
printf '{"enabledPlugins":{"p@extmp":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"p@extmp":[{"scope":"user","version":"1.0.0","installPath":"%s"}]}}\n' "$W_HOME/inst/p" > "$W_REG"
wrun >/dev/null
assert_contains "(v) the due plugin is updated" "plugin update p@extmp" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (12969 w) a lost versioned plugin is installed again"
wnew w
wmanifest '[{"name":"lost","version":"2.0.0","source":"./lost"}]'
printf '{"enabledPlugins":{}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{}}\n' > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'lost@himmel\t-\t%s\tgone\n' "$(date +%s)" > "$W_TSV"
wrun >/dev/null
assert_contains "(w) it is installed" "plugin install lost@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (14561 a) a manifest that cannot be parsed stops the reinstall; a readable one does not"
wnew x
wmanifest '[{"name":"bad","source":{"source":"url","url":"https://example.invalid/x.git","sha":"'"$SHA_B"'"}},{"name":"fine","source":{"source":"url","url":"https://example.invalid/y.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/bad/.claude-plugin" "$W_HOME/inst/fine/.claude-plugin"
printf '{"name":"bad",\n' > "$W_HOME/inst/bad/.claude-plugin/plugin.json"
printf '{"name":"fine"}\n' > "$W_HOME/inst/fine/.claude-plugin/plugin.json"
printf '{"enabledPlugins":{"bad@himmel":true,"fine@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"bad@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"fine@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/bad" "$SHA_A" "$W_HOME/inst/fine" > "$W_REG"
out_x="$(wrun)"
assert_not_contains "(14561 a) the unparsable one is not uninstalled" "uninstall --keep-data bad@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(14561 a) the control is still reinstalled" "uninstall --keep-data fine@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(14561 a) it says why" "cannot be read" "$out_x"

echo "Test: (14561 a2) a manifest whose options cannot be counted, or whose folder cannot be searched, stops the reinstall"
wnew x2
wmanifest '[{"name":"odd","source":{"source":"url","url":"https://example.invalid/x.git","sha":"'"$SHA_B"'"}},{"name":"shut","source":{"source":"url","url":"https://example.invalid/y.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/odd/.claude-plugin" "$W_HOME/inst/shut/.claude-plugin"
printf '{"name":"odd","userConfig":{"token":{"sensitive":true}},"channels":[true]}\n' > "$W_HOME/inst/odd/.claude-plugin/plugin.json"
printf '{"name":"shut","userConfig":{"token":{"sensitive":true}}}\n' > "$W_HOME/inst/shut/.claude-plugin/plugin.json"
printf '{"enabledPlugins":{"odd@himmel":true,"shut@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"odd@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"shut@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/odd" "$SHA_A" "$W_HOME/inst/shut" > "$W_REG"
chmod 600 "$W_HOME/inst/shut/.claude-plugin"
wrun >/dev/null
chmod 700 "$W_HOME/inst/shut/.claude-plugin"
assert_not_contains "(14561 a2) neither is uninstalled" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote

echo "Test: (14561 a3) a scalar channels value, or a linked manifest folder that leads nowhere, stops the reinstall"
wnew x3
wmanifest '[{"name":"flat","source":{"source":"url","url":"https://example.invalid/x.git","sha":"'"$SHA_B"'"}},{"name":"link","source":{"source":"url","url":"https://example.invalid/y.git","sha":"'"$SHA_B"'"}}]'
mkdir -p "$W_HOME/inst/flat/.claude-plugin" "$W_HOME/inst/link"
printf '{"name":"flat","channels":"x"}\n' > "$W_HOME/inst/flat/.claude-plugin/plugin.json"
ln -s "$W_HOME/nowhere" "$W_HOME/inst/link/.claude-plugin"
printf '{"enabledPlugins":{"flat@himmel":true,"link@himmel":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"flat@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}],"link@himmel":[{"scope":"user","version":"1.0.0","gitCommitSha":"%s","installPath":"%s"}]}}\n' "$SHA_A" "$W_HOME/inst/flat" "$SHA_A" "$W_HOME/inst/link" > "$W_REG"
out_x3="$(wrun)"
assert_not_contains "(14561 a3) neither is uninstalled" "plugin uninstall" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(14561 a3) both are still behind" "0 updated, 2 still behind" "$out_x3"

echo "Test: (14561 b) a retry record that cannot be read is not replaced"
wnew y
wmanifest '[]'
printf '{"enabledPlugins":{"ok@x":true}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"ok@x":[{"scope":"user","version":"1.0.0"}]}}\n' > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'other@x\t-\t1\tgone\n' > "$W_TSV"
chmod 000 "$W_TSV"
wrun >/dev/null
chmod 600 "$W_TSV"
assert_contains "(14561 b) the old row survives" "gone|" "$(wrow other@x)"

echo "Test: (14561 c) a turned-off plugin with a project record is not installed again"
wnew z
wmanifest '[{"name":"lost","source":{"source":"url","url":"https://example.invalid/u.git","sha":"'"$SHA_B"'"}}]'
printf '{"enabledPlugins":{"lost@himmel":false}}\n' > "$W_HOME/.claude/settings.json"
printf '{"version":2,"plugins":{"lost@himmel":[{"scope":"project","projectPath":"/x","version":"1.0.0"}]}}\n' > "$W_REG"
mkdir -p "$(dirname "$W_TSV")"
printf 'lost@himmel\t%s\t1\tgone\n' "$SHA_B" > "$W_TSV"
wrun >/dev/null
assert_not_contains "(14561 c) no install" "plugin install lost@himmel" "$(cat "$W_LOG")" # read-sink-ok: a log the test itself wrote
assert_contains "(14561 c) the record stays for when it is turned on" "gone|" "$(wrow lost@himmel)"

echo ""
echo "=== $pass passed, $fail failed ==="
[ "$fail" -eq 0 ]
