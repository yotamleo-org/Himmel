#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-project-install-anchor.sh: a fresh project install records HIMMEL_REPO in himmel.conf, so the
# project's local settings carry env.HIMMEL_REPO = the clone and /pr-check can find its anchor.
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

command -v node >/dev/null 2>&1 || die "node required"
command -v jq >/dev/null 2>&1 || die "jq required"
node_bin=$(command -v node)

work_raw=$(himmel_tmp_mkdir project-install-anchor) || die "mktemp"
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
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH CLAUDE_USER_SETTINGS HIMMEL_CONFIG_DIR HIMMEL_PROFILE HIMMEL_RECONCILE_PLUGINS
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
cat > "$core_bin/claude" <<STUB || die "claude stub"
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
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

new_repo() {
  mkdir -p "$1" && git -C "$1" init -q && git -C "$1" commit -q --allow-empty -m init || die "repo $1"
}
install_into() {
  ( cd "$1" && "${noclaude[@]}" node "$wizard" install --scope project --without-search </dev/null ) > "$work/install.log" 2>&1 \
    || { cat "$work/install.log" >&2; die "himmelctl install --scope project in $1 failed"; }
}
conf="$HOME/.himmel/himmel.conf"
anchor=$W
[ ! -e "$W/.git" ] || anchor=$(canon_path_native "$(git -C "$W" rev-parse --path-format=absolute --git-common-dir)/..") || die "anchor"

P1="$work/fresh"; new_repo "$P1"
[ ! -e "$conf" ] || die "the sandbox starts with a himmel.conf"
install_into "$P1"
got=$(jq -r '.env.HIMMEL_REPO // empty' "$P1/.claude/settings.local.json" 2>&1)
[ "$got" = "$anchor" ] && pass "fresh: the local settings carry env.HIMMEL_REPO = the clone" || fail "fresh: the local settings carry env.HIMMEL_REPO = the clone" "got '$got', want '$anchor'"
grep -qxF "HIMMEL_REPO=$anchor" "$conf" 2>/dev/null && pass "fresh: himmel.conf records HIMMEL_REPO = the clone" || fail "fresh: himmel.conf records HIMMEL_REPO = the clone" "$(cat "$conf" 2>&1)"
got=$(jq -r '.env.HIMMEL_REPO // empty' "$P1/.claude/settings.json" 2>&1)
[ -z "$got" ] && pass "fresh: the shared settings carry no HIMMEL_REPO" || fail "fresh: the shared settings carry no HIMMEL_REPO" "$got"

other="$work/other-clone"; mkdir -p "$other"
printf 'HIMMEL_REPO=%s\n' "$other" > "$conf"
P2="$work/kept"; new_repo "$P2"
install_into "$P2"
grep -qxF "HIMMEL_REPO=$other" "$conf" && pass "kept: a recorded HIMMEL_REPO is not overwritten" || fail "kept: a recorded HIMMEL_REPO is not overwritten" "$(cat "$conf")"
got=$(jq -r '.env.HIMMEL_REPO // empty' "$P2/.claude/settings.local.json" 2>&1)
[ "$got" = "$other" ] && pass "kept: the local settings carry the recorded value" || fail "kept: the local settings carry the recorded value" "$got"

primary="$work/clone"; linked="$work/clone-linked"; new_repo "$primary"
git -C "$primary" worktree add -q -b linked "$linked" || die "worktree add"
for e in "$W"/* "$W"/.[!.]*; do
  case "${e##*/}" in .git) continue ;; esac
  [ ! -e "$e" ] || ln -s "$e" "$linked/${e##*/}" || die "link $e"
done
rm -f "$conf"
P3="$work/from-linked"; new_repo "$P3"
HIMMELCTL_REPO_ROOT="$linked" install_into "$P3"
grep -qxF "HIMMEL_REPO=$primary" "$conf" 2>/dev/null && pass "linked: himmel.conf records the primary checkout" || fail "linked: himmel.conf records the primary checkout" "$(cat "$conf" 2>&1)"

# shellcheck disable=SC2016
got=$("$node_bin" -e '
const { confPathNormalize: n, confPathOk: ok } = require(process.argv[1]);
const good = ["/srv/dev/himmel", "C:/src/dev/himmel", "C:\\src\\dev\\himmel"];
const bad = ["himmel", "./himmel", "C:himmel", "C:/src/dev\nX=1", "/srv/a\nb", "C:\\a\\..\\b", "C:/a$b", "C:/a\"b", "/a\\b"];
console.log(JSON.stringify({ rejected: good.filter((v) => !ok(n(v))), accepted: bad.filter((v) => ok(n(v))), win: n(good[2]) }));
' "$W/scripts/himmelctl/lib/behaviour-config.js" 2>&1)
[ "$got" = '{"rejected":[],"accepted":[],"win":"C:/src/dev/himmel"}' ] && pass "paths: POSIX and drive-letter roots pass, unsafe and relative ones do not" \
  || fail "paths: POSIX and drive-letter roots pass, unsafe and relative ones do not" "$got"

[ "$fails" -eq 0 ] ||{ echo "$fails check(s) failed" >&2; exit 1; }
echo "PASS test-project-install-anchor"
