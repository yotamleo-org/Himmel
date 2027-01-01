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
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH QMD_CONFIG_DIR XDG_CONFIG_HOME BUN_INSTALL HIMMEL_USER_SCOPE_INSTALL QMD_FORK_DIR
git config --global user.name t || fail "git config failed"
git config --global user.email t@example.invalid || fail "git config failed"
git config --global init.defaultBranch main || fail "git config failed"
printf '{"statusLine":{"type":"command","command":"echo my-own-statusline"}}\n' > "$HOME/.claude/settings.json"
cp "$HOME/.claude/settings.json" "$work/user-before.json" || fail "cannot save user settings"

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
jq -e 'any(.items[]; .id == "qmd-binary") and all(.items[]; .id != "pre-commit-hooks" and .id != "wiring-pretooluse")' <<< "$out" >/dev/null \
  || fail "a: the clone was treated as a project: $out"
ok "a: no recorded project, only station tools are checked"

s1="$work/s1"
mkdir -p "$s1" || fail "cannot create $s1"
git -C "$s1" init -q || fail "git init failed"
git -C "$s1" commit -q --allow-empty -m init || fail "git commit failed"
( cd "$s1" && bash "$adopt" --profile core --scope project --target "$s1" ) > "$work/adopt.log" 2>&1 \
  || { cat "$work/adopt.log" >&2; fail "b: adopt.sh --scope project failed"; }

local_settings="$s1/.claude/settings.local.json"
jq 'del(.statusLine)' "$local_settings" > "$work/inherit.json" || fail "cannot prepare inherited status line"
cp "$work/inherit.json" "$local_settings" || fail "cannot stage inherited status line"
out=$(status_from "$repo_root") || fail "b: status failed: $out"
[ "$(rows "$out" '[.items[] | select(.project == null and (.id == "jira-cli-dist-build" or (.id | startswith("qmd")) | not))] | length')" = 0 ] \
  || fail "b: a project row of the clone itself: $out"
[ "$(rows "$out" '[.items[] | select(.project == null and (.severity == "red" or .severity == "degraded"))] | length')" = 0 ] \
  || fail "b: an unchosen tool of the station is flagged: $out"
[ "$(jq --arg p "$s1" '[.items[] | select(.project == $p)] | length' <<< "$out")" -gt 0 ] || fail "b: no row for $s1: $out"
[ "$(rows "$out" '[.items[] | select(.project != null and (.id == "jira-cli-dist-build" or .id == "pre-commit" or (.id | startswith("qmd"))))] | length')" = 0 ] \
  || fail "b: an item the install never gave is judged: $out"
jq -e --arg p "$s1" '[.items[] | select(.project == $p and .id == "wiring-statusline") | [.severity, .actual]] == [["n/a","n/a"]]' <<< "$out" >/dev/null \
  || fail "b: user status line missing or judged: $out"
out_projects=$(cd "$s1" && node "$wizard" projects) || fail "b: projects failed"
grep -qF 'wiring-statusline  n/a' <<< "$out_projects" || fail "b: projects flagged inherited command: $out_projects"
[ "$(jq -c '. + {cleanupPeriodDays: 180}' "$work/user-before.json")" = "$(jq -c . "$HOME/.claude/settings.json")" ] || fail "b: more than the history period changed in the user settings"
[ "$(rows "$out" '[.items[] | select(.id == "pre-commit-hooks") | .severity] | join(",")')" = green ] || fail "b: hooks not green: $out"
ok "b: from the clone the recorded project is judged, not the clone, and the own status line is left alone"

mkdir -p "$work/scripts/statusline" || fail "cannot create custom status folder"
touch "$work/scripts/statusline/mine.js" || fail "cannot create custom status script"
jq --arg cmd "node \"$work/scripts/statusline/mine.js\"" '.statusLine.command = $cmd' "$local_settings" > "$work/own.json" || fail "cannot set custom command"
cp "$work/own.json" "$local_settings" || fail "cannot set project status line"
out=$(status_from "$repo_root") || fail "custom status failed"
jq -e --arg p "$s1" '[.items[] | select(.project == $p and .id == "wiring-statusline") | .severity] == ["n/a"]' <<< "$out" >/dev/null \
  || fail "custom script was counted as Himmel wiring: $out"
( cd "$s1" && node "$wizard" ensure --items wiring-statusline --yes ) || fail "custom status ensure failed"
plan=$(cd "$s1" && node "$wizard" ensure --profile luna --items wiring-statusline --prune --dry-run) || fail "custom status prune preview failed: $plan"
[[ "$plan" != *"unwire wiring-statusline"* && "$plan" != *"wiring-statusline: recorded"* ]] || fail "custom command proposed for removal: $plan"
cmp "$work/own.json" "$local_settings" || fail "ensure rewrote a custom command"

rm -f "$s1/.git/hooks/pre-commit" || fail "c: cannot remove the hook"
out=$(status_from "$repo_root") || fail "c: status failed: $out"
hooks_of() { jq -r --arg p "$1" '[.items[] | select(.project == $p and .id == "pre-commit-hooks") | .severity] | join(",")' <<< "$out"; }
[ "$(hooks_of "$s1")" = degraded ] || fail "c: missing hook not reported: $out"
ok "c: a broken item of a recorded install is reported"

touch "$s1/.pre-commit-config.yaml" || fail "cannot stage project config"
out=$(cd "$repo_root" && node "$wizard" status --items pre-commit --json) || fail "pre-commit status failed"
jq -e --arg p "$s1" '[.items[] | select(.project == $p and .id == "pre-commit" and .desired)] | length == 1' <<< "$out" >/dev/null \
  || fail "project dependency missing: $out"
rm "$s1/.pre-commit-config.yaml" || fail "cannot clear project config"

out=$(status_from "$s1") || fail "d: status failed: $out"
bad=$(rows "$out" '[.items[] | select((.id == "jira-cli-dist-build" or (.id | startswith("qmd"))) and (.severity == "red" or .severity == "degraded")) | .id] | join(" ")')
[ -z "$bad" ] || fail "d: an optional item the install did not choose is flagged: $bad"
jq -e '[.items[] | select(.id == "wiring-statusline" or .id == "qmd-binary") | .severity] == ["n/a","n/a"]' <<< "$out" >/dev/null \
  || fail "d: custom line or optional qmd missing or judged inside the project: $out"
ok "d: inside the project, unchosen optional items and the own status line are n/a"

s2="$work/s2"
mkdir -p "$s2" || fail "cannot create $s2"
git -C "$s2" init -q || fail "git init failed"
git -C "$s2" commit -q --allow-empty -m init || fail "git commit failed"
( cd "$s2" && bash "$adopt" --profile core --scope project --target "$s2" ) > "$work/adopt2.log" 2>&1 \
  || { cat "$work/adopt2.log" >&2; fail "e: adopt.sh --scope project failed"; }
out=$(status_from "$repo_root") || fail "e: status failed: $out"
[ "$(hooks_of "$s2")" = green ] || fail "e: the healthy project is not green: $out"
[ "$(hooks_of "$s1")" = degraded ] || fail "e: the broken project is not degraded: $out"
ok "e: of two projects only the broken one is reported"

c44=$(cd "$repo_root" && HIMMEL_DOCTOR_FRESHNESS_SKIP=1 HIMMEL_DOCTOR_SKILL_INDEX_QMD="$core_bin/npm" \
  bash "$repo_root/scripts/himmel-doctor.sh" --only C44 --no-color 2>&1)
grep -q 'INFO.*C44-skill-index.*qmd-index not wanted' <<< "$c44" \
  || fail "f: C44 on a healthy starter install is not INFO: $c44"
ok "f: doctor C44 stays INFO"

mkdir -p "$HOME/.config/qmd" || fail "cannot create the qmd config dir"
printf 'collections:\n  himmel:\n    path: /nonexistent\n' > "$HOME/.config/qmd/index.yml"
out=$(status_from "$repo_root") || fail "g: status failed: $out"
[ "$(rows "$out" '[.items[] | select(.id == "qmd-binary") | .severity] | join(",")')" = red ] \
  || fail "g: a chosen qmd that is broken is not reported: $out"
ok "g: a chosen qmd that is broken stays visible from the clone"
plan=$(cd "$repo_root" && node "$wizard" ensure --items qmd-binary --dry-run) || fail "starter repair failed: $plan"
[[ "$plan" == *install_pinned_bun*qmd_install*qmd_register_collection* ]] || fail "no starter search repair: $plan"
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/bun"
chmod +x "$core_bin/bun" || fail "cannot make the bun stub"

export BUN_INSTALL="$work/relocated bun"
mkdir -p "$BUN_INSTALL/bin" "$BUN_INSTALL/install/global/node_modules/@tobilu/qmd/dist/cli" || fail "cannot stage Bun"
mv "$core_bin/bun" "$BUN_INSTALL/bin/bun" || fail "cannot relocate Bun"
touch "$BUN_INSTALL/install/global/node_modules/@tobilu/qmd/dist/cli/qmd.js" || fail "cannot stage qmd"
out=$(cd "$repo_root" && node "$wizard" status --items qmd-binary --json) || fail "fresh status failed"
[ "$(rows "$out" '[.items[].severity] | join(",")')" = green ] || fail "qmd not found outside the install shell: $out"
ok "a fresh status process finds qmd without Bun on PATH"
jq '.qmd = false' "$HIMMELCTL_CACHE_DIR/install-profile.json" > "$work/search-off.json" || fail "cannot set search choice"
cp "$work/search-off.json" "$HIMMELCTL_CACHE_DIR/install-profile.json" || fail "cannot record search choice"
out=$(cd "$repo_root" && node "$wizard" status --items qmd-binary --json) || fail "opt-out status failed"
jq -e '[.items[] | [.desired, .severity]] == [[false, "n/a"]]' <<< "$out" >/dev/null || fail "opt-out ignored: $out"

rm -rf "$s2" || fail "h: cannot remove $s2"
text=$( cd "$repo_root" && node "$wizard" status ) || fail "h: status failed: $text"
grep -qF "not checked: the recorded project $s2 is gone" <<< "$text" || fail "h: the gone project is not named: $text"
ok "h: a recorded project that is gone is named"

echo "PASS: test-status-installs.sh"
