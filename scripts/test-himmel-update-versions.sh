#!/usr/bin/env bash
# test-himmel-update-versions.sh — hermetic tests for: the read-only
# `himmel-update.sh --versions` ecosystem report, and the `--help` / unknown-flag
# contract (before this ticket `--help` fell through to a REAL update).
#
# Same mock-clone technique as test-himmel-update-chain.sh: himmel-update.sh
# resolves its own repo root from BASH_SOURCE, so it is copied into a throwaway
# clone (with a local bare upstream) and run from there. Every external tool is
# a fixture (claude stub that LOGS every call, stub upgrade.sh, stub qmd-bin.sh,
# a NousResearch-named local hermes checkout) — the
# real update chain is never run against the station.
#
# Covers:
#   1. --help / -h print usage, exit 0, run NOTHING (claude stub never called).
#   2. an unknown flag refuses (rc 2) instead of running the update.
#   3. --versions with every component behind: one row per component with
#      installed vs available, rc 1, and the repo/HOME/stub log are untouched.
#   4. --versions with everything current: rc 0.
#   5. --versions offline (origin unreachable): himmel reads `unknown`, the
#      other rows still print, rc 3 (undetermined is not "proved current").
#
# Bash 3.2 compatible.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-himmel-update-versions.XXXXXX")" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }
assert_contains() {
    if grepq "$3" "$2"; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got: $3"; fi
}
assert_not_contains() {
    local rc=0
    grepq "$3" "$2" || rc=$?
    if [ "$rc" -eq 0 ]; then
        assert_fail "$1 — did NOT expect '$2', got: $3"
    elif [ "$rc" -eq 1 ]; then
        assert_pass "$1"
    else
        assert_fail "$1 — grep errored (status $rc) evaluating '$2' against: $3"
    fi
}
assert_eq() {
    if [ "$2" = "$3" ]; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got '$3'"; fi
}

echo "Test 0: assert_not_contains distinguishes grep no-match from grep error"
_outer_pass=$pass; _outer_fail=$fail
pass=0; fail=0
assert_not_contains "self-test: genuine no-match is a pass" "nomatch" "hello world"
if [ "$pass" -ne 1 ] || [ "$fail" -ne 0 ]; then
    echo "FAIL: assert_not_contains mishandled a genuine no-match (pass=$pass fail=$fail)" >&2
    exit 1
fi
pass=0; fail=0
assert_not_contains "self-test: an invalid regex (grep error) must FAIL" "[" "hello world"
if [ "$fail" -ne 1 ] || [ "$pass" -ne 0 ]; then
    echo "FAIL: assert_not_contains treated a grep error (invalid regex) as a pass" >&2
    exit 1
fi
pass=$_outer_pass; fail=$_outer_fail
assert_pass "assert_not_contains: grep-status split (self-test)"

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
    git -C "$clone" branch --quiet -u "origin/$defbranch" "$defbranch" 2>/dev/null || true
    mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib"
    cp "$SCRIPT" "$clone/scripts/himmel-update.sh"
    local src_scripts; src_scripts="$(dirname "$SCRIPT")"
    cp "$src_scripts/guardrails/lib.sh"        "$clone/scripts/guardrails/lib.sh"
    cp "$src_scripts/lib/cadence-format.sh"    "$clone/scripts/lib/cadence-format.sh"
    cp "$src_scripts/lib/resolve-hermes-py.sh" "$clone/scripts/lib/resolve-hermes-py.sh"
    cp "$src_scripts/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$src_scripts/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$src_scripts/lib/claude-version.sh"     "$clone/scripts/lib/claude-version.sh"
    cp "$src_scripts/lib/update-channel.sh"     "$clone/scripts/lib/update-channel.sh"
    cp "$src_scripts/lib/plugin-cache-drift.sh"     "$clone/scripts/lib/plugin-cache-drift.sh"
    CHECKOUT_DIR="$clone"
    UPSTREAM_BARE="$bare"
}

commit_scaffold() { git -C "$CHECKOUT_DIR" add -A; git -C "$CHECKOUT_DIR" commit --quiet -m "scaffold"; }

make_claude_stub() {
    printf '#!/bin/sh\necho "$@" >> "%s"\nexit 0\n' "$2" > "$1"
    chmod +x "$1"
}

make_luna_fixture() {
    mkdir -p "$CHECKOUT_DIR/templates/luna-second-brain/scripts" "$TMP/vault"
    cat > "$CHECKOUT_DIR/templates/luna-second-brain/scripts/upgrade.sh" <<EOF
#!/usr/bin/env bash
if [ "$1" = "$2" ]; then
    echo "luna-second-brain: vault is current (v$2)."
else
    echo "luna-second-brain: template v$1 available (vault is v$2). Run: bash scripts/upgrade.sh (or /luna-upgrade)."
fi
exit 0
EOF
}

run_update() {
    local fh="$1" cl="$2"; shift 2
    USERPROFILE='' HOME="$fh" HIMMEL_UPDATE_CLAUDE_BIN="$cl" HERMES_HOME="$TMP/no-hermes" \
        HIMMEL_UPDATE_AUTOSTASH='' CLAUDE_USER_SETTINGS="$fh/.claude/settings.json" \
        LUNA_VAULT_PATH="${LUNA_VAULT_PATH:-}" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1
}

REAL_NPM="$(command -v npm 2>/dev/null || true)"
mkdir -p "$TMP/shim" || exit 1
cat > "$TMP/shim/npm" <<EOF || exit 1
#!/bin/sh
if [ "\$1" = view ] && [ "\$2" = "@openai/codex" ]; then echo "\${STUB_CODEX_LATEST:-0.163.0}"; exit 0; fi
if [ "\$1" = view ] && [ "\$2" = "@anthropic-ai/claude-code" ]; then echo "\${STUB_CLAUDE_LATEST:-0.0.1}"; exit 0; fi
[ -n "$REAL_NPM" ] && exec $(printf '%q' "$REAL_NPM") "\$@"
exit 127
EOF
cat > "$TMP/shim/codex" <<'EOF'
#!/bin/sh
echo "codex-cli ${STUB_CODEX_INSTALLED:-0.163.0}"
EOF
chmod +x "$TMP/shim/npm" "$TMP/shim/codex" || exit 1
export PATH="$TMP/shim:$PATH" CODEX_BIN="$TMP/shim/codex" CLAUDE_BIN="$TMP/not-installed"

echo "Test 1: --help / -h print usage, exit 0, run nothing"
make_mock_clone; commit_scaffold
fh="$TMP/home-help"; mkdir -p "$fh"
log1="$TMP/claude-help.log"; : > "$log1"; make_claude_stub "$TMP/claude-help" "$log1"
head_before=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
for flag in --help -h; do
    rc=0; out=$(run_update "$fh" "$TMP/claude-help" "$flag") || rc=$?
    assert_eq "$flag: rc 0" "0" "$rc"
    assert_contains "$flag: prints usage" "[Uu]sage" "$out"
    assert_contains "$flag: documents --versions" "[-]-versions" "$out"
    assert_not_contains "$flag: never reached the chain" "\\[1/6\\]" "$out"
    assert_not_contains "$flag: no status table" "update chain status" "$out"
done
assert_eq "--help: claude stub never invoked" "" "$(cat "$log1")"
assert_eq "--help: HEAD unchanged" "$head_before" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"

echo "Test 2: an unknown flag refuses instead of running the update"
for flag in --bogus --versoins foo; do
    rc=0; out=$(run_update "$fh" "$TMP/claude-help" "$flag") || rc=$?
    assert_eq "$flag: rc 2" "2" "$rc"
    assert_contains "$flag: names the unknown flag" "unknown.*$flag" "$out"
    assert_not_contains "$flag: never reached the chain" "\\[1/6\\]" "$out"
done
assert_eq "unknown flag: claude stub never invoked" "" "$(cat "$log1")"

echo "Test 3: --versions with components behind -> rows, rc 1, nothing mutated"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/scripts/jira/src" "$CHECKOUT_DIR/scripts/jira/dist"
printf '{"name":"jira"}\n' > "$CHECKOUT_DIR/scripts/jira/package.json"
printf 'x\n' > "$CHECKOUT_DIR/scripts/jira/src/index.ts"
printf '999\n' > "$CHECKOUT_DIR/.nvmrc"
cat > "$CHECKOUT_DIR/scripts/lib/qmd-bin.sh" <<'EOF'
qmd_fork_served() { return 1; }
qmd_cmd() { echo "qmd 1.0.0"; }
_qmd_fork_ref() { printf '%s\n' "abcdef1234567890"; }
EOF
make_luna_fixture "0.4.47" "0.4.30"
commit_scaffold
touch -d '2020-01-01 00:00:00' "$CHECKOUT_DIR/scripts/jira/dist/index.js" 2>/dev/null || { : > "$CHECKOUT_DIR/scripts/jira/dist/index.js"; touch -d '2020-01-01 00:00:00' "$CHECKOUT_DIR/scripts/jira/dist/index.js"; }
hb="$TMP/NousResearch/hermes-agent.git"; mkdir -p "$hb"; git init --bare --quiet "$hb"
hseed="$TMP/hermes-seed"; git clone --quiet "$hb" "$hseed" 2>/dev/null
git -C "$hseed" config user.email t@t.t; git -C "$hseed" config user.name T
printf 'a\n' > "$hseed/a"; git -C "$hseed" add a; git -C "$hseed" commit --quiet -m one
hdef=$(git -C "$hseed" rev-parse --abbrev-ref HEAD); git -C "$hseed" push --quiet origin "HEAD:$hdef" 2>/dev/null
mkdir -p "$TMP/hermes-home"; git clone --quiet "$hb" "$TMP/hermes-home/hermes-agent" 2>/dev/null
printf 'b\n' > "$hseed/b"; git -C "$hseed" add b; git -C "$hseed" commit --quiet -m two
git -C "$hseed" push --quiet origin "HEAD:$hdef" 2>/dev/null
seed2="$TMP/himmel-seed"; git clone --quiet "$UPSTREAM_BARE" "$seed2" 2>/dev/null
git -C "$seed2" config user.email t@t.t; git -C "$seed2" config user.name T
printf 'new\n' > "$seed2/new.txt"; git -C "$seed2" add new.txt; git -C "$seed2" commit --quiet -m "upstream advance"
git -C "$seed2" push --quiet origin "HEAD:$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)" 2>/dev/null
fh3="$TMP/home-versions"; mkdir -p "$fh3"
log3="$TMP/claude-versions.log"; : > "$log3"; make_claude_stub "$TMP/claude-versions" "$log3"
export LUNA_VAULT_PATH="$TMP/vault"

before_head=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
before_status=$(git -C "$CHECKOUT_DIR" status --porcelain --ignore-submodules)
before_home=$(find "$fh3" \( -type f -exec cksum {} \; -o -type d -print \) 2>/dev/null | sort)
before_hermes=$(git -C "$TMP/hermes-home/hermes-agent" rev-parse HEAD)
UNAME_BIN="$TMP/uname-bin"; mkdir -p "$UNAME_BIN"
REAL_UNAME="$(command -v uname)"
{
  echo "#!/bin/sh"
  echo "REAL_UNAME='$REAL_UNAME'"
  cat <<'STUB'
if [ "${1:-}" = "-s" ]; then echo Linux; else exec "$REAL_UNAME" "$@"; fi
STUB
} > "$UNAME_BIN/uname"
chmod +x "$UNAME_BIN/uname"
rc=0
out=$(USERPROFILE='' HOME="$fh3" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude-versions" PATH="$UNAME_BIN:$PATH" \
      HERMES_HOME="$TMP/hermes-home" HIMMEL_UPDATE_AUTOSTASH='' CLAUDE_USER_SETTINGS="$fh3/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --versions 2>&1) || rc=$?
# shellcheck disable=SC2001  # indent every line; a ${//} rewrite reads worse
echo "$out" | sed 's/^/    | /'
assert_eq "versions: rc 1 (something is behind)" "1" "$rc"
assert_contains "versions: header" "ecosystem versions" "$out"
assert_contains "versions: himmel row is behind" "^ *himmel  *behind" "$out"
assert_contains "versions: jira_cli row is behind" "^ *jira_cli  *behind" "$out"
assert_contains "versions: qmd_fork row is behind, names the pin" "^ *qmd_fork  *behind .*abcdef1" "$out"
assert_contains "versions: hermes row is behind" "^ *hermes  *behind" "$out"
assert_contains "versions: luna_template installed vs available" "^ *luna_template  *behind  *v0\\.4\\.30  *v0\\.4\\.47" "$out"
assert_not_contains "versions: no cli_proxy row (retired)" "cli_proxy" "$out"
assert_contains "versions: node behind the .nvmrc pin" "^ *node  *behind .*999" "$out"
assert_contains "versions: npm row present" "^ *npm " "$out"
assert_contains "versions: bun row present" "^ *bun " "$out"
assert_contains "versions: plugins row present" "^ *plugins " "$out"
assert_not_contains "versions: not the chain" "\\[1/6\\]" "$out"
assert_eq "versions: claude stub never invoked" "" "$(cat "$log3")"
assert_eq "versions: himmel HEAD unchanged (no pull)" "$before_head" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
assert_eq "versions: himmel tree unchanged" "$before_status" "$(git -C "$CHECKOUT_DIR" status --porcelain --ignore-submodules)"
assert_eq "versions: fake HOME unchanged" "$before_home" "$(find "$fh3" \( -type f -exec cksum {} \; -o -type d -print \) 2>/dev/null | sort)"
assert_eq "versions: hermes checkout unchanged (no pull)" "$before_hermes" "$(git -C "$TMP/hermes-home/hermes-agent" rev-parse HEAD)"

echo "Test 4: --versions with everything current -> rc 0"
make_mock_clone
make_luna_fixture "0.4.47" "0.4.47"
commit_scaffold
fh4="$TMP/home-current"; mkdir -p "$fh4"
rc=0
out=$(LUNA_VAULT_PATH="$TMP/vault" run_update "$fh4" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "current: rc 0" "0" "$rc"
assert_contains "current: himmel current" "^ *himmel  *current" "$out"
assert_contains "current: luna_template current" "^ *luna_template  *current  *v0\\.4\\.47" "$out"
assert_not_contains "current: nothing marked behind" "  behind " "$out"

echo "Test 5: --versions offline -> himmel unknown, rows still print, rc 3"
make_mock_clone
make_luna_fixture "0.4.47" "0.4.47"
commit_scaffold
git -C "$CHECKOUT_DIR" remote set-url origin "$TMP/does-not-exist.git"
fh5="$TMP/home-offline"; mkdir -p "$fh5"
rc=0
out=$(LUNA_VAULT_PATH="$TMP/vault" run_update "$fh5" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "offline: rc 3" "3" "$rc"
assert_contains "offline: himmel unknown" "^ *himmel  *unknown" "$out"
assert_contains "offline: luna row still printed" "^ *luna_template  *current" "$out"

echo "Test 6: --versions plugins row: current, version drift, not installed"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/plugins/alpha/.claude-plugin"
printf '{"name":"alpha","version":"2.0.0"}\n' > "$CHECKOUT_DIR/marketplace/plugins/alpha/.claude-plugin/plugin.json"
printf '{"name":"himmel","plugins":[{"name":"alpha"}]}\n' > "$TMP/market.json"
commit_scaffold
fh6="$TMP/home-plugins"; mkdir -p "$fh6"
plugins_row() {
    if [ -n "$1" ]; then
        printf '{"plugins":{"alpha@himmel":[{"version":"%s"}]}}\n' "$1" > "$TMP/installed.json"
    else
        printf '{"plugins":{}}\n' > "$TMP/installed.json"
    fi
    rc=0
    HIMMEL_MARKETPLACE_JSON="$TMP/market.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed.json" \
        LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions || rc=$?
}
out=$(plugins_row "2.0.0") || true
assert_contains "plugins: installed = source -> current" "^ *plugins  *current  *1/1 installed" "$out"
out=$(plugins_row "1.0.0") || true
assert_contains "plugins: older installed copy -> behind, names the drift" "^ *plugins  *behind .*alpha(1\\.0\\.0->2\\.0\\.0)" "$out"
out=$(plugins_row "") || true
assert_contains "plugins: declared but not installed -> behind" "^ *plugins  *behind  *0/1 installed" "$out"
jq -nc '{plugins: ({"alpha@himmel": [{version: "2.0.0"}]} + ([range(9000) | {key: "other-\(.)@elsewhere", value: [{version: "1.0.0"}]}] | from_entries))}' > "$TMP/installed.json"
rc=0
out=$(HIMMEL_MARKETPLACE_JSON="$TMP/market.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed.json" \
    LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions) || rc=$?
assert_contains "plugins: an installed plugin at the head of a long list is installed" "^ *plugins  *current  *1/1 installed" "$out"

pin_row() {
    printf '%s\n' "$1" > "$TMP/installed-pin.json"
    HIMMEL_MARKETPLACE_JSON="$TMP/market.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed-pin.json" \
        LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions
}
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"project","projectPath":"/x","version":"1.0.0"},{"scope":"user","version":"2.0.0"}]}}') || true
assert_contains "plugins: user install behind a stale project pin -> current" "^ *plugins  *current  *1/1 installed" "$out"
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"project","projectPath":"/x","version":"2.0.0"},{"scope":"user","version":"1.0.0"}]}}') || true
assert_contains "plugins: older user install behind a current project pin -> behind" "^ *plugins  *behind .*alpha(1\\.0\\.0->2\\.0\\.0)" "$out"
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"project","projectPath":"/x","version":"1.0.0"}]}}') || true
assert_contains "plugins: no user install -> falls back to the first entry" "^ *plugins  *behind .*alpha(1\\.0\\.0->2\\.0\\.0)" "$out"

dir_row() {
    mkdir -p "$TMP/mp/.claude-plugin" "$TMP/mp/plugins/alpha/.claude-plugin"
    printf '{"name":"himmel","plugins":[{"name":"alpha","source":"./plugins/alpha"}]}\n' > "$TMP/mp/.claude-plugin/marketplace.json"
    printf '{"name":"alpha","version":"%s"}\n' "$1" > "$TMP/mp/plugins/alpha/.claude-plugin/plugin.json"
    jq -n --arg dir "$TMP/mp" '{himmel:{source:{source:"directory",path:$dir}}}' > "$TMP/known_marketplaces.json"
    pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"1.0.0"}]}}'
}
out=$(dir_row "2.0.0") || true
assert_contains "plugins: folder-loaded plugin, stale install record, current folder -> current" "^ *plugins  *current  *1/1 installed" "$out"
out=$(dir_row "1.5.0") || true
assert_contains "plugins: folder-loaded plugin, older folder -> behind" "^ *plugins  *behind .*alpha(1\\.5\\.0->2\\.0\\.0)" "$out"
printf '{"name":"alpha"}\n' > "$TMP/mp/plugins/alpha/.claude-plugin/plugin.json"
rc=0
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"2.0.0"}]}}') || rc=$?
assert_eq "plugins: folder without a version -> rc 3" "3" "$rc"
assert_contains "plugins: stale record cannot stand in for a missing folder version" "^ *plugins  *unknown .*alpha" "$out"
printf '{"name":"himmel","plugins":[{"name":"alpha","source":"./plugins/alpha","version":"2.0.0"}]}\n' > "$TMP/mp/.claude-plugin/marketplace.json"
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"1.0.0"}]}}') || true
assert_contains "plugins: folder-loaded plugin, version only in the folder's marketplace entry -> current" "^ *plugins  *current  *1/1 installed" "$out"
printf '{"name":"alpha","version":2}\n' > "$TMP/mp/plugins/alpha/.claude-plugin/plugin.json"
printf '{"plugins":[{"name":"alpha","source":"./plugins/alpha","version":2}]}\n' > "$TMP/mp/.claude-plugin/marketplace.json"
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"2.0.0"}]}}') || true
assert_contains "plugins: non-string folder versions -> unknown" "^ *plugins  *unknown .*alpha" "$out"
printf '{"plugins":[{"name":"alpha","source":{"source":"github","repo":"example/alpha"}}]}\n' > "$TMP/mp/.claude-plugin/marketplace.json"
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"2.0.0"}]}}') || true
assert_contains "plugins: external source in a directory uses installed version" "^ *plugins  *current  *1/1 installed" "$out"
printf '{ not json\n' > "$TMP/mp/.claude-plugin/marketplace.json"
rc=0
out=$(pin_row '{"plugins":{"alpha@himmel":[{"scope":"user","version":"2.0.0"}]}}') || rc=$?
assert_eq "plugins: unreadable directory marketplace -> rc 3" "3" "$rc"
assert_contains "plugins: unreadable directory marketplace -> unknown" "^ *plugins  *unknown .*alpha" "$out"
rm -rf "$TMP/mp" "$TMP/known_marketplaces.json"

printf '{"plugins":{"alpha@himmel":[{}]}}\n' > "$TMP/installed-noiv.json"
rc=0
out=$(HIMMEL_MARKETPLACE_JSON="$TMP/market.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed-noiv.json" \
    LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "plugins: unreadable installed version -> rc 3" "3" "$rc"
assert_contains "plugins: unreadable installed version -> unknown, not current" "^ *plugins  *unknown" "$out"
assert_not_contains "plugins: unreadable installed version -> never current" "^ *plugins  *current" "$out"

mkdir -p "$CHECKOUT_DIR/marketplace/plugins/beta/.claude-plugin"
printf '{"name":"beta"}\n' > "$CHECKOUT_DIR/marketplace/plugins/beta/.claude-plugin/plugin.json"
printf '{"name":"himmel","plugins":[{"name":"beta"}]}\n' > "$TMP/market-beta.json"
printf '{"plugins":{"beta@himmel":[{"version":"1.0.0"}]}}\n' > "$TMP/installed-nosv.json"
rc=0
out=$(HIMMEL_MARKETPLACE_JSON="$TMP/market-beta.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed-nosv.json" \
    LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "plugins: unreadable source version -> rc 0 (installed is current)" "0" "$rc"
assert_contains "plugins: unreadable source version -> installed reported current" "^ *plugins  *current" "$out"
assert_not_contains "plugins: unreadable source version -> not unknown" "^ *plugins  *unknown" "$out"

mkdir -p "$CHECKOUT_DIR/marketplace/plugins/gamma/.claude-plugin"
printf '{ not json\n' > "$CHECKOUT_DIR/marketplace/plugins/gamma/.claude-plugin/plugin.json"
printf '{"name":"himmel","plugins":[{"name":"gamma","version":"1.0.0"}]}\n' > "$TMP/market-gamma.json"
printf '{"plugins":{"gamma@himmel":[{"version":"1.0.0"}]}}\n' > "$TMP/installed-gamma.json"
rc=0
out=$(HIMMEL_MARKETPLACE_JSON="$TMP/market-gamma.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed-gamma.json" \
    LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "plugins: malformed local manifest + marketplace version -> rc 3" "3" "$rc"
assert_contains "plugins: malformed local manifest -> unknown, not current" "^ *plugins  *unknown" "$out"

ext_row() {
    printf '%s\n' "$1" > "$TMP/market-ext.json"
    printf '%s\n' "$2" > "$TMP/installed-ext.json"
    HIMMEL_MARKETPLACE_JSON="$TMP/market-ext.json" HIMMEL_INSTALLED_PLUGINS_JSON="$TMP/installed-ext.json" \
        LUNA_VAULT_PATH="$TMP/vault" run_update "$fh6" "$TMP/claude-versions" --versions
}
mk_ext='{"name":"himmel","plugins":[{"name":"ext","source":{"source":"url","url":"https://example.invalid/ext.git"},"version":"3.1.0"}]}'
rc=0; out=$(ext_row "$mk_ext" '{"plugins":{"ext@himmel":[{"version":"3.1.0"}]}}') || rc=$?
assert_eq "ext: marketplace entry version = installed -> rc 0" "0" "$rc"
assert_contains "ext: marketplace entry version = installed -> current" "^ *plugins  *current  *1/1 installed" "$out"
rc=0; out=$(ext_row "$mk_ext" '{"plugins":{"ext@himmel":[{"version":"3.0.0"}]}}') || rc=$?
assert_eq "ext: marketplace entry version differs -> rc 1" "1" "$rc"
assert_contains "ext: marketplace entry version differs -> behind, names drift" "^ *plugins  *behind .*ext(3\\.0\\.0->3\\.1\\.0)" "$out"
mk_sha='{"name":"himmel","plugins":[{"name":"ext","source":{"source":"url","url":"https://example.invalid/ext.git"}}]}'
rc=0; out=$(ext_row "$mk_sha" '{"plugins":{"ext@himmel":[{"version":"13ac0ec","gitCommitSha":"13ac0ec1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f6a7"}]}}') || rc=$?
assert_eq "ext: sha-only installed version -> rc 0" "0" "$rc"
assert_contains "ext: sha-only installed version -> current" "^ *plugins  *current  *1/1 installed" "$out"
rc=0; out=$(ext_row "$mk_sha" '{"plugins":{"ext@himmel":[{"gitCommitSha":"13ac0ec1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f6a7"}]}}') || rc=$?
assert_eq "ext: empty installed version + commit sha -> rc 0" "0" "$rc"
assert_contains "ext: empty installed version + commit sha -> current via sha" "^ *plugins  *current  *1/1 installed" "$out"
rc=0; out=$(ext_row "$mk_sha" '{"plugins":{"ext@himmel":[{"version":"1.2.3"}]}}') || rc=$?
assert_eq "ext: no declared source version -> rc 0" "0" "$rc"
assert_contains "ext: no declared source version -> installed reported current" "^ *plugins  *current  *1/1 installed" "$out"
rc=0; out=$(ext_row "$mk_sha" '{"plugins":{"ext@himmel":[{}]}}') || rc=$?
assert_eq "ext: neither version nor sha -> rc 3" "3" "$rc"
assert_contains "ext: neither version nor sha -> unknown" "^ *plugins  *unknown" "$out"

echo "Test 7: --versions with HIMMEL_UPDATE_CHANNEL follows release tags"
make_mock_clone
make_luna_fixture "0.4.47" "0.4.47"
commit_scaffold
git -C "$CHECKOUT_DIR" push --quiet origin "HEAD:$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)" 2>/dev/null
git -C "$CHECKOUT_DIR" tag v9.9.9
git -C "$CHECKOUT_DIR" push --quiet origin v9.9.9 2>/dev/null
fh7="$TMP/home-channel"; mkdir -p "$fh7"
rc=0; out=$(HIMMEL_UPDATE_CHANNEL=stable LUNA_VAULT_PATH="$TMP/vault" run_update "$fh7" "$TMP/claude-versions" --versions) || rc=$?
assert_contains "channel: at the latest tag -> current, names the tag" "^ *himmel  *current .*v9\\.9\\.9" "$out"
seed7="$TMP/himmel-seed7"; git clone --quiet "$UPSTREAM_BARE" "$seed7" 2>/dev/null
git -C "$seed7" config user.email t@t.t; git -C "$seed7" config user.name T
printf 'next\n' > "$seed7/next.txt"; git -C "$seed7" add next.txt; git -C "$seed7" commit --quiet -m "next release"
git -C "$seed7" tag v9.9.10; git -C "$seed7" push --quiet origin v9.9.10 2>/dev/null
rc=0; out=$(HIMMEL_UPDATE_CHANNEL=stable LUNA_VAULT_PATH="$TMP/vault" run_update "$fh7" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "channel: a newer tag -> rc 1" "1" "$rc"
assert_contains "channel: behind the newer tag" "^ *himmel  *behind .*v9\\.9\\.10" "$out"

echo "Test 8: codex row follows the stubs, never the host's codex"
make_mock_clone
make_luna_fixture "0.4.47" "0.4.47"
commit_scaffold
fh8="$TMP/home-codex"; mkdir -p "$fh8"
rc=0; out=$(STUB_CODEX_INSTALLED=0.162.1 STUB_CODEX_LATEST=0.163.0 LUNA_VAULT_PATH="$TMP/vault" run_update "$fh8" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "codex stale: rc 1" "1" "$rc"
assert_contains "codex stale: row behind installed vs latest" "^ *codex  *behind  *0\\.162\\.1  *0\\.163\\.0" "$out"
rc=0; out=$(LUNA_VAULT_PATH="$TMP/vault" run_update "$fh8" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "codex current: rc 0" "0" "$rc"
assert_contains "codex current: row current" "^ *codex  *current  *0\\.163\\.0" "$out"
rc=0; out=$(CODEX_BIN="$TMP/no-such-codex" LUNA_VAULT_PATH="$TMP/vault" run_update "$fh8" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "codex absent: rc 0" "0" "$rc"
assert_contains "codex absent: row reports not on PATH" "^ *codex  *n/a .*not on PATH" "$out"
assert_not_contains "codex absent: nothing behind" "  behind " "$out"

echo "Test 9: the claude row follows the reported latest version"
printf '#!/bin/sh\necho "999.0.0 (Claude Code)"\n' > "$TMP/shim/claude-999"
chmod +x "$TMP/shim/claude-999"
rc=0; out=$(CLAUDE_BIN="$TMP/shim/claude-999" STUB_CLAUDE_LATEST=999.0.1 LUNA_VAULT_PATH="$TMP/vault" run_update "$fh8" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "claude stale: rc 1" "1" "$rc"
assert_contains "claude stale: row behind installed vs latest" "^ *claude  *behind  *999\\.0\\.0  *999\\.0\\.1" "$out"
rc=0; out=$(CLAUDE_BIN="$TMP/shim/claude-999" STUB_CLAUDE_LATEST=999.0.0 LUNA_VAULT_PATH="$TMP/vault" run_update "$fh8" "$TMP/claude-versions" --versions) || rc=$?
assert_eq "claude current: rc 0" "0" "$rc"
assert_contains "claude current: row current" "^ *claude  *current  *999\\.0\\.0" "$out"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
