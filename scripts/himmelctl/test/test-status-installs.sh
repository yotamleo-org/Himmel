#!/usr/bin/env bash
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/hermetic-path.sh"
. "$repo_root/scripts/lib/canon-path.sh"
. "$repo_root/scripts/lib/sha256-bin.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
adopt="$repo_root/scripts/adopt.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }

command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"
node_bin=$(command -v node)

work_raw=$(mktemp -d -t himmelctl-installs.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"

export HOME="$work/home"
mkdir -p "$HOME/.claude" || fail "cannot create $HOME"
export USERPROFILE="$HOME"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
export HIMMELCTL_CACHE_DIR="$work/cache"
export HIMMEL_LUNA_CONFIG_PATH="$work/cache/luna-config.json"
export HIMMEL_PROVENANCE_DIR="$work/prov"
export HIMMELCTL_INTERACTIVE=0
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH QMD_CONFIG_DIR XDG_CONFIG_HOME
git config --global user.name t || fail "git config failed"
git config --global user.email t@example.invalid || fail "git config failed"
git config --global init.defaultBranch main || fail "git config failed"
printf '{"statusLine":{"type":"command","command":"echo my-own-statusline"}}\n' > "$HOME/.claude/settings.json"

core_bin="$work/core-bin"; node_dir="$work/node-bin"
build_hermetic_bin "$core_bin" git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail \
  basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find env touch ls readlink realpath tee \
  "$(basename "$_SHA256_CMD")" || fail "build_hermetic_bin failed"
mkdir -p "$node_dir" || fail "cannot create $node_dir"
ln -s "$node_bin" "$node_dir/node" || fail "cannot link node"
cat > "$core_bin/claude" <<STUB || fail "cannot write the claude stub"
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' "$repo_root/docs/setup/settings-template.json"
fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
chmod +x "$core_bin/claude" "$core_bin/npm" || fail "chmod failed"
rest_path=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
export PATH="$node_dir:$core_bin:$rest_path"

status_from() { ( cd "$1" && node "$wizard" status --json ); }
rows() { jq -r "$2" <<< "$1"; }

mkdir -p "$HIMMELCTL_CACHE_DIR" || fail "cannot create the cache dir"
printf '%s\n' '{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","pluginSet":"lean","lanes":[],"lanesMeaningful":true,"vault":{"mode":"none"},"handover":{"mode":"inline"}}' \
  > "$HIMMELCTL_CACHE_DIR/install-profile.json"

out=$(status_from "$repo_root") || fail "a: status failed: $out"
[ "$(rows "$out" '.items | length')" = 0 ] || fail "a: with no recorded install the clone was judged: $(rows "$out" '.items[].id')"
ok "a: no recorded install, nothing of the project scope is judged"

s1="$work/s1"
mkdir -p "$s1" || fail "cannot create $s1"
git -C "$s1" init -q || fail "git init failed"
git -C "$s1" commit -q --allow-empty -m init || fail "git commit failed"
( cd "$s1" && bash "$adopt" --profile core --scope project --target "$s1" ) > "$work/adopt.log" 2>&1 \
  || { cat "$work/adopt.log" >&2; fail "b: adopt.sh --scope project failed"; }

out=$(status_from "$repo_root") || fail "b: status failed: $out"
[ "$(rows "$out" '[.items[] | select(.project == null)] | length')" = 0 ] || fail "b: a row of the clone itself: $out"
[ "$(jq --arg p "$s1" '[.items[] | select(.project == $p)] | length' <<< "$out")" -gt 0 ] || fail "b: no row for $s1: $out"
[ "$(rows "$out" '[.items[] | select(.id == "jira-cli-dist-build" or .id == "pre-commit" or (.id | startswith("qmd")))] | length')" = 0 ] \
  || fail "b: an item the install never gave is judged: $out"
[ "$(rows "$out" '[.items[] | select(.id == "wiring-statusline" and (.severity == "red" or .severity == "degraded"))] | length')" = 0 ] \
  || fail "b: the user's own status line is judged: $out"
[ "$(rows "$out" '[.items[] | select(.id == "pre-commit-hooks") | .severity] | join(",")')" = green ] || fail "b: hooks not green: $out"
ok "b: from the clone the recorded project is judged, not the clone, and the own status line is left alone"

rm -f "$s1/.git/hooks/pre-commit" || fail "c: cannot remove the hook"
out=$(status_from "$repo_root") || fail "c: status failed: $out"
[ "$(rows "$out" '[.items[] | select(.id == "pre-commit-hooks") | .severity] | join(",")')" != green ] || fail "c: a removed hook still reads green: $out"
ok "c: a broken item of a recorded install is reported"

out=$(status_from "$s1") || fail "d: status failed: $out"
bad=$(rows "$out" '[.items[] | select((.id == "jira-cli-dist-build" or (.id | startswith("qmd"))) and (.severity == "red" or .severity == "degraded")) | .id] | join(" ")')
[ -z "$bad" ] || fail "d: an optional item the install did not choose is flagged: $bad"
[ "$(rows "$out" '[.items[] | select(.id == "wiring-statusline" and (.severity == "red" or .severity == "degraded"))] | length')" = 0 ] \
  || fail "d: the user's own status line is judged inside the project: $out"
ok "d: inside the project, unchosen optional items and the own status line are n/a"

echo "PASS: test-status-installs.sh"
