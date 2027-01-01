#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-starter-plugin-set.sh: a starter project install enables only himmel-ops (himmel-guard stays off), status reads it
# green, ensure re-runs the same set, and a luna/operator project install keeps the template's whole floor.
set -uo pipefail

W=$(cd "$(dirname "$0")/../../.." && pwd) || exit 1
. "$W/scripts/himmelctl/test/_hermetic-home.sh"
. "$W/scripts/lib/hermetic-path.sh"
. "$W/scripts/lib/canon-path.sh"
. "$W/scripts/lib/himmel-tmp.sh"
adopt="$W/scripts/adopt.sh"
wizard="$W/scripts/himmelctl/bin.js"
template="$W/docs/setup/settings-template.json"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }

command -v node >/dev/null 2>&1 || die "node required"
command -v jq >/dev/null 2>&1 || die "jq required"
node_bin=$(command -v node)

work_raw=$(himmel_tmp_mkdir starter-plugin-set) || die "mktemp"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || die "canon $work_raw"

export HOME="$work/home"
mkdir -p "$HOME/.claude" || die "mkdir $HOME"
export USERPROFILE="$HOME"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
export HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel"
export HIMMEL_LUNA_CONFIG_PATH="$work/luna-config.json"
export HIMMEL_PROVENANCE_DIR="$work/prov"
export HIMMEL_MCP_ONDEMAND_FILE="$work/mcp-on-demand.json"
export HIMMELCTL_INTERACTIVE=0
export HIMMELCTL_UI_HANDOFF=0
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export HIMMEL_RECONCILE_PLUGINS=1
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH CLAUDE_USER_SETTINGS HIMMEL_CONFIG_DIR HIMMEL_PROFILE
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main
printf '{}\n' > "$CLAUDE_CONFIG_DIR/settings.json"

core_bin="$work/core-bin"; node_dir="$work/node-bin"
extra_tools=(); command -v getent >/dev/null 2>&1 && extra_tools=(getent)
build_hermetic_bin "$core_bin" bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail \
  basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find env touch ls readlink realpath tee \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" ${extra_tools[@]+"${extra_tools[@]}"} || die "build_hermetic_bin"
mkdir -p "$node_dir" && ln -s "$node_bin" "$node_dir/node" || die "link node"
cat > "$core_bin/claude" <<'STUB' || die "claude stub"
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
tpl="$STUB_TEMPLATE"
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
file_for() { case "$1" in user) echo "$cfg/settings.json" ;; project) echo "$PWD/.claude/settings.json" ;; local) echo "$PWD/.claude/settings.local.json" ;; esac; }
upd() { local f="$1"; shift; mkdir -p "$(dirname "$f")"; [ -s "$f" ] || echo '{}' > "$f"; jq "$@" "$f" > "$f.stub.tmp" && mv "$f.stub.tmp" "$f"; }
scope=user
for ((i = 1; i <= $#; i++)); do [ "${!i}" = "--scope" ] && { j=$((i + 1)); scope="${!j}"; }; done
if [ "$1" = plugin ] && [ "$2" = list ]; then jq -r '.enabledPlugins | keys[]' "$tpl"; exit 0; fi
if [ "$1" = plugin ] && [ "$2" = install ]; then echo "$3" >> "$STUB_INSTALLS"; upd "$(file_for "$scope")" --arg s "$3" '.enabledPlugins[$s] = true'; exit 0; fi
if [ "$1" = plugin ] && [ "$2" = marketplace ] && [ "$3" = add ]; then
  entry=$(sed "s|<himmel-path>|$STUB_HIMMEL|g" "$tpl" | jq -c --arg src "$4" '.extraKnownMarketplaces | to_entries[] | select((.value.source.repo // .value.source.path // .value.source.url) == $src) | {(.key): {source: .value.source}}')
  [ -n "$entry" ] && upd "$(file_for "$scope")" --argjson e "$entry" '.extraKnownMarketplaces = ((.extraKnownMarketplaces // {}) + $e)'
  exit 0
fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
chmod +x "$core_bin/claude" "$core_bin/npm" || die "chmod"
rest_path=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
export PATH="$node_dir:$core_bin:$rest_path"
export STUB_TEMPLATE="$template" STUB_HIMMEL="$W" STUB_INSTALLS="$work/installs.log"
hermetic_path_excludes "$core_bin:$rest_path" node bun qmd || die "hermetic PATH leaks node, bun or qmd"

noclaude=(env -u CLAUDECODE)
for v in $(compgen -e); do
  case "$v" in CLAUDE_CODE_*) noclaude+=(-u "$v") ;; esac
done

new_repo() {
  mkdir -p "$1" && git -C "$1" init -q && git -C "$1" commit -q --allow-empty -m init || die "repo $1"
}
sha() { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; }
enabled() { jq -c '[(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key] | sort' "$1" 2>&1; }
starter='["himmel-ops@himmel"]'
floor=$(jq -c '[.enabledPlugins | to_entries[] | select(.value == true) | .key] | sort' "$template")
user_file="$CLAUDE_CONFIG_DIR/settings.json"

P1="$work/starter"; new_repo "$P1"
user_before=$(sha "$user_file")
( cd "$P1" && "${noclaude[@]}" node "$wizard" install --scope project --without-search </dev/null ) > "$work/install.log" 2>&1 \
  || { cat "$work/install.log" >&2; die "himmelctl install --scope project in $P1 failed"; }
grep -q 'does not change a project settings file' "$work/install.log" && pass "starter: the installer says a project file is not changed" || fail "starter: the installer says a project file is not changed"
got=$(enabled "$P1/.claude/settings.json")
[ "$got" = "$starter" ] && pass "starter: the shared settings enable himmel-ops only" || fail "starter: the shared settings enable himmel-ops only" "$got"
got=$(jq -c '[.enabledPlugins // {} | keys[]]' "$P1/.claude/settings.local.json" 2>&1)
[ "$got" = "[]" ] && pass "starter: the local settings enable nothing" || fail "starter: the local settings enable nothing" "$got"
for f in "$P1/.claude/settings.json" "$P1/.claude/settings.local.json" "$user_file"; do
  jq -e '(.enabledPlugins["himmel-guard@himmel"] // false) != true' "$f" >/dev/null 2>&1 \
    && pass "starter: himmel-guard is not enabled in ${f#"$work"/}" || fail "starter: himmel-guard is not enabled in ${f#"$work"/}"
done
[ "$(sha "$user_file")" = "$user_before" ] && pass "starter: the user settings are byte-identical" || fail "starter: the user settings are byte-identical"
for spec in lean-skills@himmel pstack@himmel qmd@himmel handover@himmel find-docs@himmel graphify@himmel; do
  grep -qxF "$spec" "$STUB_INSTALLS" && fail "starter: $spec is not installed" || pass "starter: $spec is not installed"
done

grep -q 'Installed but disabled' "$work/install.log" && fail "starter: a plugin it left out is called installed" || pass "starter: no left-out plugin is called installed"
grep -q 'More plugins exist and are not installed' "$work/install.log" && pass "starter: the summary says more plugins exist" || fail "starter: the summary says more plugins exist"

mkdir -p "$HOME/.claude/plugins/cache/himmel-ops" || die "mkdir plugin cache"
jq -n --arg p "$HOME/.claude/plugins/cache/himmel-ops" '{version: 2, plugins: {"himmel-ops@himmel": [{scope: "user", installPath: $p}]}}' \
  > "$HOME/.claude/plugins/installed_plugins.json" || die "write the plugin ledger"
status=$(cd "$P1" && "${noclaude[@]}" node "$wizard" status --json --items claude-plugins-pluginSet,himmel-ops-plugin 2>&1)
got=$(jq -r '[.items[] | select(.id == "claude-plugins-pluginSet") | .severity] | first // empty' <<< "$status" 2>&1)
[ "$got" = green ] && pass "starter: status reads the plugin set green" || fail "starter: status reads the plugin set green" "$(printf '%s' "$status" | head -c 600)"
got=$(jq -r '[.items[] | select(.id == "himmel-ops-plugin") | .severity] | first // empty' <<< "$status" 2>&1)
[ "$got" = green ] && pass "starter: status reads himmel-ops green" || fail "starter: status reads himmel-ops green" "$got"

got=$(cd "$P1" && "$node_bin" -e '
const fs = require("fs");
const path = require("path");
const [lib, manifestPath, project] = process.argv.slice(1);
const stateLib = require(path.join(lib, "state.js"));
const { projectRows } = require(path.join(lib, "status-report.js"));
const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
const full = (profile) => String(projectRows({ manifest, projectPath: project, itemIds: ["claude-plugins-pluginSet"], answers: { profile } })[0].detail).includes("missing:");
const out = { starter: full("starter"), luna: full("luna"), operator: full("operator") };
const key = path.resolve(project);
const record = (entry) => { const s = stateLib.load(); if (entry) s.targets[key] = entry; else delete s.targets[key]; stateLib.save(s); };
const saved = stateLib.load().targets[key];
record({ profile: "all", scope: "project", items: {}, lastEnsured: null });
out.recordedAll = full("starter");
record({ profile: "core", scope: "project", items: {}, lastEnsured: null, profileSource: "explicit" });
out.explicitCore = full("luna");
record(saved);
console.log(JSON.stringify(out));
' "$W/scripts/himmelctl/lib" "$W/scripts/install/manifest.json" "$P1" 2>&1)
jq -e '(.starter | not) and .luna and .operator and .recordedAll and (.explicitCore | not)' <<< "$got" >/dev/null 2>&1 \
  && pass "projects: the rows check the recorded or chosen profile's plugin set" || fail "projects: the rows check the recorded or chosen profile's plugin set" "$got"

got=$("$node_bin" -e '
const ie = require(process.argv[1]);
const item = { id: "claude-plugins-pluginSet", deps: [], install: { type: "plugins" } };
const out = {};
for (const profile of ["core", "all"]) out[profile] = ie.planInstall([item], { repoRoot: process.argv[2], scope: "project", profile, targetPath: process.argv[3], env: {} })[0].args.join(" ");
console.log(JSON.stringify(out));
' "$W/scripts/himmelctl/lib/install-engine.js" "$W" "$P1" 2>&1)
jq -e '.core | test("--plugin-set starter")' <<< "$got" >/dev/null 2>&1 && pass "ensure: a core project re-installs the starter set" || fail "ensure: a core project re-installs the starter set" "$got"
jq -e '.all | test("--plugin-set") | not' <<< "$got" >/dev/null 2>&1 && pass "ensure: an operator project re-installs the whole floor" || fail "ensure: an operator project re-installs the whole floor" "$got"

ln -s "$W" "$work/clone-link" || die "link the clone"
got=$("$node_bin" -e '
const ie = require(process.argv[1]);
const probes = require(process.argv[2]);
const [repo, external, link] = process.argv.slice(3);
const item = { id: "claude-plugins-pluginSet", deps: [], install: { type: "plugins" } };
const out = {};
for (const [name, targetPath] of [["self", repo], ["selfSlash", repo + "/"], ["selfLink", link], ["external", external]]) {
  const ctx = { repoRoot: repo, scope: "project", profile: "core", targetPath, env: { HOME: process.env.HOME } };
  const args = ie.planInstall([item], ctx)[0].args.join(" ");
  const problem = String((probes.verifyPluginSet({ "himmel-ops@himmel": true }, ctx, {}) || {}).problem || "");
  out[name] = { starterEnsure: args.includes("--plugin-set starter"), fullStatus: problem.includes("missing:") };
}
console.log(JSON.stringify(out));
' "$W/scripts/himmelctl/lib/install-engine.js" "$W/scripts/himmelctl/lib/probes.js" "$W" "$P1" "$work/clone-link" 2>&1)
for name in self selfSlash selfLink; do
  jq -e --arg n "$name" '.[$n] | (.starterEnsure | not) and .fullStatus' <<< "$got" >/dev/null 2>&1 \
    && pass "$name: ensure and status expect the whole floor in the himmel clone" || fail "$name: ensure and status expect the whole floor in the himmel clone" "$got"
done
jq -e '.external | .starterEnsure and (.fullStatus | not)' <<< "$got" >/dev/null 2>&1 \
  && pass "external: ensure and status expect the starter set" || fail "external: ensure and status expect the starter set" "$got"

P2="$work/operator"; new_repo "$P2"
( cd "$P2" && "${noclaude[@]}" bash "$adopt" --scope project --target "$P2" --profile all --luna-target "$work/vault" ) > "$work/adopt-all.log" 2>&1 \
  || { cat "$work/adopt-all.log" >&2; die "adopt.sh --profile all into $P2 failed"; }
got=$(enabled "$P2/.claude/settings.json")
[ "$got" = "$floor" ] && pass "operator: the shared settings keep the template's floor" || fail "operator: the shared settings keep the template's floor" "got $got, want $floor"

P3="$work/existing"; new_repo "$P3"
mkdir -p "$P3/.claude" || die "mkdir $P3/.claude"
printf '{"enabledPlugins":{"lean-skills@himmel":true,"qmd@himmel":true,"himmel-guard@himmel":true}}\n' > "$P3/.claude/settings.json"
( cd "$P3" && "${noclaude[@]}" bash "$W/scripts/machine-setup/install-plugins.sh" --scope project --strip-user-enable --plugin-set starter ) > "$work/existing.log" 2>&1 \
  || { cat "$work/existing.log" >&2; die "starter install into $P3 failed"; }
grep -q 'does not change a project settings file' "$work/existing.log" && pass "existing: the installer says a project file is not changed" || fail "existing: the installer says a project file is not changed"
kept='["himmel-guard@himmel","himmel-ops@himmel","lean-skills@himmel","qmd@himmel"]'
got=$(enabled "$P3/.claude/settings.json")
[ "$got" = "$kept" ] && pass "existing: what the project file enabled stays enabled" || fail "existing: what the project file enabled stays enabled" "got $got, want $kept"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed" >&2; exit 1; }
echo "PASS test-starter-plugin-set"
