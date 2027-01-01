#!/usr/bin/env bash
# test-himmel-update-axis-b.sh — hermetic tests for the machine-local ("Axis B")
# catch-up steps added to scripts/himmel-update.sh by:
# the --only single-step mode, the installed-marketplaces catch-up, and the
# qmd daemon-restart notice.
#
# Same mock-clone technique as test-himmel-update-chain.sh (himmel-update.sh
# resolves its own repo root via BASH_SOURCE/.. and cd's there, so it is tested
# by copying it into a throwaway clone and running it from inside that clone),
# with the scaffolding COMMITTED so the working tree starts clean.
#
# Fully offline and non-mutating: no real claude CLI (HIMMEL_UPDATE_CLAUDE_BIN
# stub), no real marketplace, and a fake HOME with USERPROFILE cleared.
#
# Covers:
#   1. --only rejects a missing / unknown item with rc 2 and names the items.
#   2. --only <item> runs THAT step and NOT the chain (no "[1/5]" header),
#      still printing the status table.
#   3. --only pull honours the dirty-tree pre-check.
#   6. marketplaces catch-up: --check lists the manual-tier rows and invokes
#      the claude stub ZERO times.

set -uo pipefail
export HIMMEL_UPDATE_VERBOSE=1

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
SRC_SCRIPTS="$(dirname "$SCRIPT")"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/testlib-npm-view-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/testlib-npm-view-stub.sh"
npm_view_stub "$TMP/npm-view" || exit 1
unset HIMMEL_VM_MODE_CONFIG HIMMEL_UPDATE_VM_ACK

NO_PWSH_BIN="$TMP/no-pwsh-bin"
mkdir -p "$NO_PWSH_BIN"
REAL_UNAME="$(command -v uname)"
cat > "$NO_PWSH_BIN/uname" <<SH
#!/bin/sh
if [ "\${1:-}" = "-s" ]; then
    printf '%s\n' "\${HIMMEL_TEST_UNAME_S:-Linux}"
else
    exec "$REAL_UNAME" "\$@"
fi
SH
chmod +x "$NO_PWSH_BIN/uname"
UNAME_BIN="$TMP/uname-bin"
mkdir -p "$UNAME_BIN"
cp "$NO_PWSH_BIN/uname" "$UNAME_BIN/uname"
_old_ifs="$IFS"; IFS=:
for _bindir in $PATH; do
    [ -d "$_bindir" ] || continue
    for _exe in "$_bindir"/*; do
        [ -x "$_exe" ] || continue
        _name="${_exe##*/}"
        [ -e "$NO_PWSH_BIN/$_name" ] || ln -s "$_exe" "$NO_PWSH_BIN/$_name"
    done
done
IFS="$_old_ifs"

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
assert_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then assert_pass "$desc"
    else assert_fail "$desc — expected '$pattern', got: $actual"; fi
}
assert_not_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_fail "$desc — did NOT expect '$pattern', got: $actual"
    else assert_pass "$desc"; fi
}
assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then assert_pass "$desc"
    else assert_fail "$desc — expected '$expected', got '$actual'"; fi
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

    mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib" "$clone/scripts/upstreams"
    cp "$SCRIPT" "$clone/scripts/himmel-update.sh"
    cp "$SRC_SCRIPTS/guardrails/lib.sh"        "$clone/scripts/guardrails/lib.sh"
    cp "$SRC_SCRIPTS/lib/cadence-format.sh"    "$clone/scripts/lib/cadence-format.sh"
    cp "$SRC_SCRIPTS/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$SRC_SCRIPTS/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$SRC_SCRIPTS/lib/claude-version.sh"        "$clone/scripts/lib/claude-version.sh"
    cp "$SRC_SCRIPTS/lib/update-channel.sh"        "$clone/scripts/lib/update-channel.sh"
    cp "$SRC_SCRIPTS/lib/plugin-cache-drift.sh"        "$clone/scripts/lib/plugin-cache-drift.sh"
    cp "$SRC_SCRIPTS/lib/vm-mode.sh"           "$clone/scripts/lib/vm-mode.sh"
    cp "$SRC_SCRIPTS/lib/vm-ssh-opts.sh"       "$clone/scripts/lib/vm-ssh-opts.sh"
    cp "$SRC_SCRIPTS/upstreams/update-marketplaces.sh" "$clone/scripts/upstreams/update-marketplaces.sh"
    git -C "$clone" add -A
    git -C "$clone" commit --quiet -m "scaffold"
    CHECKOUT_DIR="$clone"
}

make_claude_stub() {
    if [ -n "${3:-}" ]; then
        # shellcheck disable=SC2016
        printf '#!/bin/sh\n[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\necho "$4" >> "%s"\nexit %s\n' "$3" "$2" > "$1"
    else
        # shellcheck disable=SC2016
        printf '#!/bin/sh\n[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\nexit %s\n' "$2" > "$1"
    fi
    chmod +x "$1"
}

run_update() {
    local clone="$1" fh="$2" stub="$3"; shift 3
    mkdir -p "$fh"
    unset CLAUDE_CONFIG_DIR
    PATH="$UNAME_BIN:$PATH" \
    USERPROFILE='' HOME="$fh" \
    HIMMEL_UPDATE_CLAUDE_BIN="$stub" \
    HIMMEL_UPDATE_AUTOSTASH='' \
    DRIFT_KNOWN_MARKETPLACES="${FIXTURE_MKTS:-$TMP/no-such-mkts.json}" \
    CLAUDE_USER_SETTINGS="$fh/.claude/settings.json" \
        bash "$clone/scripts/himmel-update.sh" "$@" 2>&1
}

echo "Test 1: --only argument validation"
make_mock_clone
CLONE1="$CHECKOUT_DIR"
STUB1="$TMP/claude1"; make_claude_stub "$STUB1" 0
FH1="$TMP/home1"
OUT="$(run_update "$CLONE1" "$FH1" "$STUB1" --only)"; RC=$?
assert_eq "--only with no item exits 2" "2" "$RC"
assert_contains "--only with no item names the valid items" "marketplaces" "$OUT"
OUT="$(run_update "$CLONE1" "$FH1" "$STUB1" --only bogus-item)"; RC=$?
assert_eq "--only with an unknown item exits 2" "2" "$RC"
assert_contains "--only unknown item is named back" "bogus-item" "$OUT"
assert_not_contains "--only unknown item list does not offer hermes" "hermes" "$OUT"
OUT="$(run_update "$CLONE1" "$FH1" "$STUB1" --only hermes)"; RC=$?
assert_eq "--only hermes exits 0" "0" "$RC"
assert_eq "--only hermes prints nothing" "" "$OUT"

echo ""
echo "Test 2: --only <item> runs ONE step, not the chain"
OUT="$(run_update "$CLONE1" "$FH1" "$STUB1" --only marketplace)"; RC=$?
assert_eq "--only marketplace exits 0" "0" "$RC"
for _item in pull marketplace jira_cli qmd_fork luna_template marketplaces; do
    _o="$(run_update "$CLONE1" "$FH1" "$STUB1" --only "$_item")"; _r=$?
    assert_not_contains "--only $_item resolves its function" "command not found" "$_o"
    if [ "$_r" -eq 127 ]; then
        assert_fail "--only $_item exited 127 (unresolved function)"
    else
        assert_pass "--only $_item did not exit 127"
    fi
    assert_contains "--only $_item still prints the status table" "==> update chain status" "$_o"
done
assert_contains "--only marketplace ran the marketplace step" "marketplace  *updated" "$OUT"
assert_not_contains "--only did NOT run the chain" "\\[1/5\\]" "$OUT"
assert_not_contains "--only did NOT run the jira dist rebuild" "\\[3/5\\]" "$OUT"
assert_contains "--only still prints the status table" "==> update chain status" "$OUT"

echo ""
echo "Test 2b: luna template failure reports the diagnostic, not a phantom conflict"
make_mock_clone
LUNA_CLONE="$CHECKOUT_DIR"
LUNA_VAULT="$TMP/luna-vault"; mkdir -p "$LUNA_VAULT" "$LUNA_CLONE/templates/luna-second-brain/scripts"
cat > "$LUNA_CLONE/templates/luna-second-brain/scripts/upgrade.sh" <<'UPGRADE'
#!/usr/bin/env bash
echo 'syntax error near unexpected token' >&2
echo 'second diagnostic line' >&2
exit 2
UPGRADE
git -C "$LUNA_CLONE" add -A
git -C "$LUNA_CLONE" commit --quiet -m "failing upgrade fixture"
OUT="$(LUNA_VAULT_PATH="$LUNA_VAULT" run_update "$LUNA_CLONE" "$TMP/luna-home" "$STUB1" --only luna_template)"; RC=$?
assert_eq "luna parse failure exits nonzero" "1" "$RC"
assert_contains "luna failure table carries the first diagnostic" 'luna_template  *failed  *upgrade.sh exited 2.*syntax error near unexpected token' "$OUT"
assert_not_contains "luna failure without sidecar gives no conflict hint" 'resolve any _CLAUDE.md.template-merge conflict' "$OUT"
: > "$LUNA_VAULT/_CLAUDE.md.template-merge"
OUT="$(LUNA_VAULT_PATH="$LUNA_VAULT" run_update "$LUNA_CLONE" "$TMP/luna-home" "$STUB1" --only luna_template)"; RC=$?
assert_eq "luna failure with sidecar still exits nonzero" "1" "$RC"
assert_contains "luna failure with sidecar retains the conflict hint" 'resolve any _CLAUDE.md.template-merge conflict' "$OUT"

echo ""
echo "Test 2c: luna upgrade.sh rc 3 (NEEDS-RECONCILE) is not a chain failure"
rm -f "$LUNA_VAULT/_CLAUDE.md.template-merge"
cat > "$LUNA_CLONE/templates/luna-second-brain/scripts/upgrade.sh" <<'UPGRADE'
#!/usr/bin/env bash
echo '  local edits withheld (not overwritten): .obsidian/app.json'
echo 'upgrade: NEEDS-RECONCILE — 1 local edit(s) withheld, version stamp NOT written'
exit 3
UPGRADE
git -C "$LUNA_CLONE" add -A
git -C "$LUNA_CLONE" commit --quiet -m "needs-reconcile upgrade fixture"
OUT="$(LUNA_VAULT_PATH="$LUNA_VAULT" run_update "$LUNA_CLONE" "$TMP/luna-home" "$STUB1" --only luna_template)"; RC=$?
assert_eq "luna rc 3 exits 0 (not a failed chain item)" "0" "$RC"
assert_contains "luna rc 3 row is needs-reconcile with the engine's marker line as detail" 'luna_template  *needs-reconcile  *upgrade: NEEDS-RECONCILE — 1 local edit' "$OUT"
assert_not_contains "luna rc 3 is not labelled failed" 'luna_template  *failed' "$OUT"
assert_not_contains "luna rc 3 is not labelled updated" 'luna_template  *updated' "$OUT"
assert_contains "luna rc 3 prints the keep command naming the withheld file" 'vault-dir .* --keep .obsidian/app.json --yes' "$OUT"

echo ""
echo "Test 2d: luna vault found via install profile / settings when env is unset"
cat > "$LUNA_CLONE/templates/luna-second-brain/scripts/upgrade.sh" <<'UPGRADE'
#!/usr/bin/env bash
echo 'upgrade: vault is already current'
exit 0
UPGRADE
git -C "$LUNA_CLONE" add -A
git -C "$LUNA_CLONE" commit --quiet -m "current upgrade fixture"
run_update_novault() { ( unset LUNA_VAULT_PATH; run_update "$@" ); }
FH9="$TMP/luna-home-9145";mkdir -p "$FH9/.claude/himmel"
printf '{"vault":{"mode":"existing","path":"%s"}}\n' "$LUNA_VAULT" > "$FH9/.claude/himmel/install-profile.json"
OUT="$(run_update_novault "$LUNA_CLONE" "$FH9" "$STUB1" --only luna_template)"; RC=$?
assert_not_contains "profile vault: not skipped as unset" 'LUNA_VAULT_PATH not set' "$OUT"
assert_contains "profile vault: upgraded and source named" 'luna_template  *up-to-date .*vault from install profile' "$OUT"
printf '{"vault":{"mode":"none","path":"%s"}}\n' "$LUNA_VAULT" > "$FH9/.claude/himmel/install-profile.json"
OUT="$(run_update_novault "$LUNA_CLONE" "$FH9" "$STUB1" --only luna_template)"; RC=$?
assert_contains "RED control: profile vault.mode none stays skipped" 'luna_template  *skipped  *LUNA_VAULT_PATH not set' "$OUT"
printf '{"env":{"LUNA_VAULT_PATH":"%s"}}\n' "$LUNA_VAULT" > "$FH9/.claude/settings.json"
OUT="$(run_update_novault "$LUNA_CLONE" "$FH9" "$STUB1" --only luna_template)"; RC=$?
assert_contains "profile vault.mode none beats a stale settings env vault" 'luna_template  *skipped  *LUNA_VAULT_PATH not set' "$OUT"
rm -f "$FH9/.claude/himmel/install-profile.json"
OUT="$(run_update_novault "$LUNA_CLONE" "$FH9" "$STUB1" --only luna_template)"; RC=$?
assert_contains "settings env vault: upgraded and source named" 'luna_template  *up-to-date .*vault from Claude settings' "$OUT"

echo ""
echo "Test 2e: a missing pre-commit prints one FIX line and the luna row names it"
cat > "$LUNA_CLONE/templates/luna-second-brain/scripts/upgrade.sh" <<'UPGRADE'
#!/usr/bin/env bash
echo 'upgrade: the hook installer failed' >&2
exit 1
UPGRADE
git -C "$LUNA_CLONE" add -A
git -C "$LUNA_CLONE" commit --quiet -m "hook-installer-failing upgrade fixture"
PC_FREE_BIN="$TMP/pc-free-bin"; mkdir -p "$PC_FREE_BIN"
for _exe in "$NO_PWSH_BIN"/*; do
    _n="${_exe##*/}"
    case "$_n" in pre-commit|uv|uvx|pipx) continue ;; esac
    ln -s "$_exe" "$PC_FREE_BIN/$_n"
done
make_tool_stub_dir() {
    local d="$1"; shift
    mkdir -p "$d"
    local t
    for t in "$@"; do printf '#!/bin/sh\nexit 0\n' > "$d/$t"; chmod +x "$d/$t"; done
}
make_tool_stub_dir "$TMP/pc-stub-bin" pre-commit
make_tool_stub_dir "$TMP/uv-stub-bin" uv
make_tool_stub_dir "$TMP/pipx-stub-bin" pipx
run_luna_path() {
    LUNA_VAULT_PATH="$LUNA_VAULT" HIMMEL_TEST_UNAME_S="${2:-Linux}" PATH="$1" \
        run_update "$LUNA_CLONE" "$TMP/luna-home" "$STUB1" --only luna_template
}
OUT="$(run_luna_path "$PC_FREE_BIN")"; RC=$?
assert_eq "no pre-commit: the luna row still fails (the secret scan stays fail-closed)" "1" "$RC"
assert_contains "no pre-commit: a FIX line says pre-commit is missing" 'FIX: pre-commit is not on PATH' "$OUT"
assert_eq "no pre-commit: exactly one FIX line" "1" "$(grep -c 'FIX: pre-commit' <<< "$OUT")"
assert_contains "no pre-commit: the luna row detail names the missing tool" 'luna_template  *failed  *upgrade.sh exited 1.*pre-commit is not on PATH' "$OUT"
assert_contains "no uv, no pipx, Linux: FIX names the pinned uv installer then the pre-commit install" 'machine-setup/ubuntu.sh.*uv tool install pre-commit' "$OUT"
OUT="$(run_luna_path "$PC_FREE_BIN" Darwin)"
assert_contains "no uv, no pipx, macOS: FIX names brew install uv" 'brew install uv.*uv tool install pre-commit' "$OUT"
OUT="$(run_luna_path "$TMP/uv-stub-bin:$PC_FREE_BIN")"
assert_contains "uv present: FIX is uv tool install pre-commit" 'Install: uv tool install pre-commit' "$OUT"
OUT="$(run_luna_path "$TMP/pipx-stub-bin:$PC_FREE_BIN")"
assert_contains "pipx only: FIX is pipx install pre-commit" 'Install: pipx install pre-commit' "$OUT"
OUT="$(run_luna_path "$TMP/pc-stub-bin:$PC_FREE_BIN")"; RC=$?
assert_eq "RED control: pre-commit present, same failing upgrade still exits 1" "1" "$RC"
assert_not_contains "RED control: pre-commit present prints no FIX line" 'FIX:' "$OUT"
assert_contains "RED control: pre-commit present keeps the plain upgrade.sh detail" 'luna_template  *failed  *upgrade.sh exited 1 — upgrade: the hook installer failed' "$OUT"

echo ""
echo "Test 3: --only pull honours the dirty-tree pre-check"
printf 'dirty\n' >> "$CLONE1/file.txt"
OUT="$(run_update "$CLONE1" "$FH1" "$STUB1" --only pull)"; RC=$?
assert_eq "--only pull on a dirty tree exits 1" "1" "$RC"
assert_contains "--only pull names the dirty tree" "refusing to pull into a dirty tree" "$OUT"
assert_contains "--only pull hints at the autostash opt-in" "HIMMEL_UPDATE_AUTOSTASH=1 to autostash" "$OUT"
git -C "$CLONE1" checkout --quiet -- file.txt

echo ""
echo "Test 3b: --only pull + HIMMEL_UPDATE_AUTOSTASH=1 autostashes and proceeds"
printf 'dirty\n' >> "$CLONE1/file.txt"
OUT="$(USERPROFILE='' HOME="$FH1" HIMMEL_UPDATE_CLAUDE_BIN="$STUB1" \
      HIMMEL_UPDATE_AUTOSTASH=1 CLAUDE_USER_SETTINGS="$FH1/.claude/settings.json" \
      bash "$CLONE1/scripts/himmel-update.sh" --only pull 2>&1)"; RC=$?
assert_eq "--only pull + autostash exits 0" "0" "$RC"
assert_contains "--only pull + autostash prints the autostashing notice" "autostashing local changes" "$OUT"
assert_not_contains "--only pull + autostash does not refuse" "refusing to pull into a dirty tree" "$OUT"
assert_contains "--only pull + autostash preserves the dirty edit's content" "dirty" "$(cat "$CLONE1/file.txt")"
assert_eq "--only pull + autostash leaves no stash behind" "" "$(git -C "$CLONE1" stash list)"
assert_contains "--only pull + autostash leaves the tree dirty with the restored edit" "file.txt" "$(git -C "$CLONE1" status --porcelain -- file.txt)"
git -C "$CLONE1" checkout --quiet -- file.txt

echo ""
echo "Test 8: marketplaces catch-up — --check lists rows and calls claude zero times"
make_mock_clone
CLONE5="$CHECKOUT_DIR"
FIXTURE_MKTS="$TMP/mkts.json"
cat > "$FIXTURE_MKTS" <<'JSON'
{
  "himmel":          { "source": { "source": "directory" }, "autoUpdate": true },
  "obsidian-skills": { "source": { "source": "github", "repo": "k/o" }, "autoUpdate": true },
  "openai-codex":    { "source": { "source": "github", "repo": "openai/codex-plugin-cc" } }
}
JSON
export FIXTURE_MKTS
CALLLOG="$TMP/claude-calls"; : > "$CALLLOG"
STUB8="$TMP/claude8"; make_claude_stub "$STUB8" 0 "$CALLLOG"
FH8="$TMP/home8"
OUT="$(run_update "$CLONE5" "$FH8" "$STUB8" --check)"; RC=$?
assert_eq "--check exits 0" "0" "$RC"
assert_contains "--check lists the manual-tier marketplace" "openai-codex" "$OUT"
assert_not_contains "--check does not list an autoUpdate row" "^ *obsidian-skills$" "$OUT"
assert_eq "--check invoked the claude stub ZERO times" "" "$(cat "$CALLLOG")"

echo ""
echo "Test 15: an update over an install with graphify keeps the program and all data"
make_mock_clone
CLONE15="$CHECKOUT_DIR"
mkdir -p "$CLONE15/scripts/cleanup" "$CLONE15/scripts/himmelctl/lib" "$CLONE15/scripts/lib"
cp "$SRC_SCRIPTS/cleanup/retire-map-program.mjs" "$CLONE15/scripts/cleanup/"
cp "$SRC_SCRIPTS/lib/settings-lock.mjs" "$CLONE15/scripts/lib/"
FH15="$TMP/home15"; PROJ15="$TMP/proj15"
printf 'if (process.argv[2] === "list-targets") console.log(JSON.stringify([{ path: "%s" }])); else process.exit(1);\n' "$PROJ15" > "$CLONE15/scripts/himmelctl/lib/state.js"
git -C "$CLONE15" add -A
git -C "$CLONE15" commit --quiet -m "map program fixture"
STUB15="$TMP/claude15"; make_claude_stub "$STUB15" 0
UV_LOG15="$TMP/uv15.log"; : > "$UV_LOG15"
BIN15="$TMP/bin15"; mkdir -p "$BIN15" "$FH15/.config/himmel" "$FH15/graphify-out" "$PROJ15/.claude" "$PROJ15/graphify-out"
printf '#!/bin/sh\nexit 0\n' > "$BIN15/graphify"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$UV_LOG15" > "$BIN15/uv"
chmod +x "$BIN15/graphify" "$BIN15/uv"
echo map > "$FH15/graphify-out/graph.json"
echo map > "$PROJ15/graphify-out/graph.json"
echo '{"mcpServers":{"graphify":{"type":"stdio","command":"graphify-mcp"}}}' > "$FH15/.claude.json"
echo "{\"mcpServers\":{\"graphify\":{\"type\":\"stdio\",\"command\":\"$FH15/.local/bin/graphify-mcp\",\"args\":[],\"env\":{}},\"mine\":{\"command\":\"mine\"}}}" > "$FH15/.config/himmel/mcp-on-demand.json"
cat > "$PROJ15/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[
 {"matcher":"Grep|Glob","hooks":[{"type":"command","command":"command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0","timeout":3}]},
 {"matcher":"Grep","hooks":[{"type":"command","command":"graphify hook-guard search"}]}]}}
JSON
cp "$FH15/.claude.json" "$TMP/claude15.json.before"
export UV_TOOL_BIN_DIR="$FH15/.local/bin"
map_lines() { printf '%s\n' "$1" | grep -c 'Himmel no longer uses graphify' || true; }
OUT="$(PATH="$BIN15:$PATH" run_update "$CLONE15" "$FH15" "$STUB15" --check)"
assert_eq "--check prints the line once" "1" "$(map_lines "$OUT")"
OUT="$(PATH="$BIN15:$PATH" run_update "$CLONE15" "$FH15" "$STUB15" --check --skip graphify)"; RC=$?
assert_eq "--check --skip graphify exits 0" "0" "$RC"
assert_eq "--skip graphify leaves the step out" "0" "$(map_lines "$OUT")"
assert_eq "--check changes no entry" "graphify,mine" "$(jq -r '.mcpServers | keys | join(",")' "$FH15/.config/himmel/mcp-on-demand.json")"
OUT="$(PATH="$BIN15:$PATH" run_update "$CLONE15" "$FH15" "$STUB15")"; RC=$?
assert_eq "update exits 0" "0" "$RC"
assert_eq "update prints the line once" "1" "$(map_lines "$OUT")"
assert_contains "the line says how to remove the program" "uv tool uninstall graphifyy" "$OUT"
assert_contains "the line names the files it changed" "is gone from $FH15/.config/himmel/mcp-on-demand.json, $PROJ15/.claude/settings.json;" "$OUT"
assert_not_contains "the line leaves the user's own file out" "$FH15/.claude.json" "$(printf '%s\n' "$OUT" | grep 'no longer uses graphify')"
assert_eq "the program stays" "yes" "$([ -x "$BIN15/graphify" ] && echo yes)"
assert_not_contains "uv is not asked for graphify" "graphify" "$(cat "$UV_LOG15")"
assert_eq "both map folders stay" "map map" "$(cat "$FH15/graphify-out/graph.json" "$PROJ15/graphify-out/graph.json" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "the user's MCP entry stays" "$(cat "$TMP/claude15.json.before")" "$(cat "$FH15/.claude.json")"
assert_eq "only himmel's on-demand entry goes" "mine" "$(jq -r '.mcpServers | keys | join(",")' "$FH15/.config/himmel/mcp-on-demand.json")"
assert_eq "only himmel's hook goes from a listed project" "graphify hook-guard search" "$(jq -r '.hooks.PreToolUse[].hooks[].command' "$PROJ15/.claude/settings.json")"
OUT="$(PATH="$BIN15:$PATH" run_update "$CLONE15" "$FH15" "$STUB15")"
assert_eq "a second update has no entry left to remove" "0" "$(map_lines "$OUT")"

echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
