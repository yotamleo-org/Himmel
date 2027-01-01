#!/usr/bin/env bash
# test-install-version-floor.sh: himmelctl install checks the Claude Code version before it writes a file.
set -uo pipefail

W=$(cd "$(dirname "$0")/../../.." && pwd) || exit 1
. "$W/scripts/himmelctl/test/_hermetic-home.sh"
. "$W/scripts/lib/hermetic-path.sh"
. "$W/scripts/lib/canon-path.sh"
. "$W/scripts/lib/himmel-tmp.sh"
wizard="$W/scripts/himmelctl/bin.js"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
check() {
  local label="$1" detail="$2"; shift 2
  if "$@"; then pass "$label"; else fail "$label" "$detail"; fi
}

command -v node >/dev/null 2>&1 || die "node required"
command -v jq >/dev/null 2>&1 || die "jq required"
node_bin=$(command -v node)
work_raw=$(himmel_tmp_mkdir install-version-floor) || die "mktemp"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || die "canon $work_raw"

export HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH CLAUDE_USER_SETTINGS HIMMEL_CONFIG_DIR HIMMEL_PROFILE HIMMEL_RECONCILE_PLUGINS
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

core_bin="$work/core-bin"; node_dir="$work/node-bin"
extra_tools=(); command -v getent >/dev/null 2>&1 && extra_tools=(getent)
build_hermetic_bin "$core_bin" bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail \
  basename dirname mktemp dd sort cut xargs date stat uname id awk cmp cksum find env touch ls readlink realpath tee \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" ${extra_tools[@]+"${extra_tools[@]}"} || die "build_hermetic_bin"
mkdir -p "$node_dir" || die "mkdir $node_dir"
ln -s "$node_bin" "$node_dir/node" || die "link node"
cat > "$core_bin/claude" <<STUB || die "claude stub"
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "\$STUB_VERSION (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' "$W/docs/setup/settings-template.json"
fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
chmod +x "$core_bin/claude" "$core_bin/npm" || die "chmod"
rest_path=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
export PATH="$node_dir:$core_bin:$rest_path"
hermetic_path_excludes "$core_bin:$rest_path" node bun qmd || die "hermetic PATH leaks node, bun or qmd"

noclaude=(env -u CLAUDECODE)
for v in $(compgen -e); do
  case "$v" in CLAUDE_CODE_*) noclaude+=(-u "$v") ;; esac
done

fixture() {
  X="$work/$1"
  export HOME="$X/home" USERPROFILE="$X/home" CLAUDE_CONFIG_DIR="$X/home/.claude" HIMMELCTL_CACHE_DIR="$X/home/.claude/himmel" \
    HIMMEL_LUNA_CONFIG_PATH="$X/home/luna-config.json" HIMMEL_PROVENANCE_DIR="$X/home/prov" \
    HIMMEL_MCP_ONDEMAND_FILE="$X/home/mcp-on-demand.json" GIT_CONFIG_GLOBAL="$X/home/.gitconfig"
  mkdir -p "$CLAUDE_CONFIG_DIR" "$X/proj" || die "mkdir $X"
  printf '[user]\n\tname = t\n\temail = t@example.invalid\n[init]\n\tdefaultBranch = main\n' > "$GIT_CONFIG_GLOBAL" || die "git config"
  printf '{}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  git -C "$X/proj" init -q || die "repo $X/proj"
  git -C "$X/proj" commit -q --allow-empty -m init || die "commit in $X/proj"
}
snapshot() { ( cd "$X" && find home proj ! -type d -exec cksum {} + | LC_ALL=C sort -k3 && find home proj -type d | LC_ALL=C sort ); }
install() {
  local scope="$1" ver="$2"; shift 2
  ( cd "$X/proj" && STUB_VERSION="$ver" "${noclaude[@]}" node "$wizard" install --scope "$scope" --without-search "$@" </dev/null ) > "$work/install.log" 2>&1
}

lacks() { grep -q "$1" "$work/install.log"; [ $? -eq 1 ] && [ -s "$work/install.log" ]; }
warned() { [ "$1" -eq 0 ] && grep -q 'WARN .*2\.1\.294 is too old.*dry run: continuing' "$work/install.log"; }
installed() { [ "$1" -eq 0 ] && [ -e "$HIMMELCTL_CACHE_DIR" ]; }

refused() {
  local scope="$1" ver="$2" says="$3" rc=0 label="$1 scope, version '$2'"
  snapshot > "$work/before" || die "snapshot"
  install "$scope" "$ver" || rc=$?
  snapshot > "$work/after" || die "snapshot"
  check "$label: refused" "rc 0" [ "$rc" -ne 0 ]
  if [ -s "$work/before" ] && cmp -s "$work/before" "$work/after"; then pass "$label: no file changed"
  else fail "$label: no file changed" "$(diff "$work/before" "$work/after" | awk '{print $NF}' | head -8 | tr '\n' ' ')"; fi
  tail -n 1 "$work/install.log" > "$work/last"
  check "$label: the last line names the version and the same command" "$(cat "$work/last")" \
    grep -q "himmelctl install changed nothing.*$says.*2\.1\.295.*run the same install command again" "$work/last"
  check "$label: himmelctl ensure is not named" "$(tail -n 3 "$work/install.log")" lacks 'himmelctl ensure'
}

for scope in user project; do
  fixture "$scope"
  refused "$scope" 2.1.294 '2\.1\.294'
  refused "$scope" "" "cannot be read"
  rc=0; install "$scope" 2.1.294 --dry-run || rc=$?
  check "$scope scope: a dry run warns and goes on" "rc=$rc $(tail -n 3 "$work/install.log")" warned "$rc"
  rc=0; install "$scope" 2.1.295 || rc=$?
  check "$scope scope: exactly 2.1.295 installs after the refusals" "rc=$rc $(tail -n 5 "$work/install.log")" installed "$rc"
done

fixture early
jq '.cadences = {"codex-sweep": "armed"}' "$W/docs/setup/profiles/adopter-user.install-profile.json" > "$X/home/old-profile.json" || die "old profile"
snapshot > "$work/before" || die "snapshot"
rc=0; ( cd "$X/proj" && STUB_VERSION=2.1.294 "${noclaude[@]}" node "$wizard" install --from-profile "$X/home/old-profile.json" </dev/null ) > "$work/install.log" 2>&1 || rc=$?
snapshot > "$work/after" || die "snapshot"
check "a saved profile with a retired cadence: refused" "rc 0" [ "$rc" -ne 0 ]
check "a saved profile with a retired cadence: refused by the version check" "$(tail -n 3 "$work/install.log")" \
  grep -q 'is too old for himmel-ops' "$work/install.log"
check "a saved profile with a retired cadence: no file changed" "$(diff "$work/before" "$work/after" | head -4 | tr '\n' ' ')" cmp -s "$work/before" "$work/after"
rc=0; ( cd "$X/proj" && HIMMELCTL_INTERACTIVE=1 STUB_VERSION=2.1.294 "${noclaude[@]}" node "$wizard" install </dev/null ) > "$work/install.log" 2>&1 || rc=$?
check "with questions: refused" "rc 0" [ "$rc" -ne 0 ]
check "with questions: refused by the version check" "$(tail -n 3 "$work/install.log")" \
  grep -q 'is too old for himmel-ops' "$work/install.log"
check "with questions: refused before the first one" "$(head -n 3 "$work/install.log")" lacks 'preflight OK'

fixture no-claude
rm -f "$core_bin/claude"
PATH="$(scrub_path "$PATH" codex)"
rc=0; HIMMEL_USER_SCOPE_INSTALL=0 install project "" || rc=$?
check "without Claude Code the install does not succeed" "rc=$rc" [ "$rc" -ne 0 ]
check "without Claude Code the version check refuses nothing" "rc=$rc $(tail -n 3 "$work/install.log")" lacks 'changed nothing'
check "without Claude Code the install stops at its own missing-tool message" "rc=$rc $(tail -n 3 "$work/install.log")" \
  grep -q 'is not on your PATH: install it' "$work/install.log"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed" >&2; exit 1; }
echo "PASS test-install-version-floor"
