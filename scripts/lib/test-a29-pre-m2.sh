#!/usr/bin/env bash
# Promise: an update leg never writes a marked-off item or loses a user's settings file.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/canon-path.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }
command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"

work_raw=$(mktemp -d -t a29.XXXXXX) || fail "mktemp failed"
trap 'chmod -R u+rwx "$work_raw" 2>/dev/null; rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"
export HOME="$work/home"
unset CLAUDE_CONFIG_DIR CLAUDE_USER_SETTINGS HIMMELCTL_CACHE_DIR HIMMEL_RECONCILE_PLUGINS
export HIMMEL_LUNA_CONFIG_PATH="$work/luna-config.json"
mkdir -p "$HOME/.claude/himmel" "$HOME/.claude/plugins" "$work/bin" "$work/unlisted" || fail "cannot create the sandbox"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"

cat > "$work/bin/claude" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CLAUDE_LOG"
file_of() { case "$1" in user) echo "$HOME/.claude/settings.json" ;; local) echo "$PWD/.claude/settings.local.json" ;; esac; }
put() {
  local f="$1" tmp
  mkdir -p "$(dirname "$f")"; [ -f "$f" ] || echo '{}' > "$f"
  tmp=$(mktemp "$f.XXXXXX") && jq --arg k "$2" --argjson v "$3" '.enabledPlugins[$k] = $v' "$f" > "$tmp" && cat "$tmp" > "$f" && rm -f "$tmp"
}
case "${1:-} ${2:-}" in
  "plugin list") [ "${3:-}" = --json ] && jq --arg s "github@claude-plugins-official" '[{id:$s,scope:"user",enabled:(.enabledPlugins[$s] == true)}]' "$HOME/.claude/settings.json" ;;
  "plugin enable"|"plugin disable") v=true; [ "$2" = disable ] && v=false; put "$(file_of "$5")" "$3" "$v" ;;
  "plugin install") put "$HOME/.claude/settings.json" "$3" true ;;
esac
exit 0
STUB
chmod +x "$work/bin/claude"
export PATH="$work/bin:$PATH"
export CLAUDE_LOG="$work/claude.log"

user="$HOME/.claude/settings.json"
state="$HOME/.claude/himmel/state.json"
listed="$work/listed"

write_user() {
  jq -n '{
    statusLine: { type: "command", command: "node /old/clone/marketplace/plugins/claude-hud/dist/index.js" },
    enabledPlugins: { "extra@market": true, "himmel-ops@himmel": true }
  }' > "$user" || fail "cannot write the user file"
}

write_listed() {
  rm -rf "$listed"
  mkdir -p "$listed/.claude" || fail "cannot create $listed"
  git -C "$listed" init -q || fail "git init failed"
  jq -n '{ enabledPlugins: { "qmd@himmel": true } }' > "$listed/.claude/settings.json"
  jq -n '{ statusLine: { type: "command", command: "node /old/clone/marketplace/plugins/claude-hud/dist/index.js" } }' \
    > "$listed/.claude/settings.local.json"
}

write_state() {
  jq -n --slurpfile m "$repo_root/scripts/install/manifest.json" --arg l "$listed" --argjson on "$1" --argjson given "$2" '{
    schemaVersion: 1, harness: "claude",
    targets: { user: { profile: "core", scope: "user", lastEnsured: null, profileSource: "explicit",
      items: ([$m[0].items[] | { key: .id, value: (
        if .id == "claude-plugins-pluginSet" or .id == "wiring-statusline"
        then { enabled: $on, overrides: (if $on then {} else { migratedOff: true } end) }
        else { enabled: false, overrides: {} } end) }] | from_entries) } }
  } + (if $given then { given: { ($l): { items: [] } } } else {} end)' > "$state" || fail "cannot write the state"
}

fns='_user_records _listed_projects rewire_statusline _rewire_statusline_file _replace_keeping_link _journal_install_enables _strip_install_enables install_missing_himmel_plugins reconcile_plugins'
extract() {
  local n
  for n in $fns; do sed -n "/^$n() {/,/^}/p" "$repo_root/scripts/himmel-update.sh"; done
}
extract > "$work/fns.sh"
jq -n '{ name: "himmel", plugins: [ { name: "qmd", source: "./qmd" } ] }' > "$work/marketplace.json"
echo '{ "plugins": {} }' > "$HOME/.claude/plugins/installed_plugins.json"

update_leg() {
  (
    set -euo pipefail
    export ROOT="$repo_root"
    export HIMMEL_MARKETPLACE_JSON="$work/marketplace.json" HIMMEL_UPDATE_CLAUDE_BIN="$work/bin/claude"
    # shellcheck disable=SC1091
    . "$work/fns.sh"
    "$@"
  )
}
profile() { ( cd "$1" && bash "$repo_root/scripts/machine-setup/plugin-profile.sh" enable github@claude-plugins-official ); }
reconcile() { bash "$repo_root/scripts/machine-setup/reconcile-enabled-plugins.sh"; }

write_listed
write_state true false
write_user
: > "$CLAUDE_LOG"
jq '.enabledPlugins["qmd@himmel"] = true' "$user" > "$user.new" && mv "$user.new" "$user"
out=$(update_leg install_missing_himmel_plugins apply) || fail "a: the plugin leg failed: $out"
grep -qx 'plugin install qmd@himmel' "$CLAUDE_LOG" || fail "a: the recorded plugin leg did not install: $out"
jq -e '.enabledPlugins["qmd@himmel"] == true' "$user" >/dev/null || fail "a: the user enablement was stripped"
out=$(update_leg rewire_statusline) || fail "a: rewire_statusline failed: $out"
jq -e --arg r "$repo_root" '.statusLine.command | contains($r)' "$user" >/dev/null || fail "a: the recorded statusLine was not rewired: $out"
out=$(profile "$work/unlisted" 2>&1) || fail "a: plugin-profile failed in an unlisted folder while recorded: $out"
grep -qx 'plugin enable github@claude-plugins-official --scope user' "$CLAUDE_LOG" || fail "a: plugin-profile did not write user scope: $out"
(
  . "$repo_root/scripts/lib/provenance.sh" || exit 1
  export HIMMEL_PROVENANCE_NOW=2000-01-01T00:00:00Z
  prov_begin --writer install-plugins.sh --target "$work" -- || exit 1
  prov_record register plugin "$user" --unit extra@market --scope user --class code --row plugins \
    --field 'cli_scope="user"' --field preexisted=false --writer install-plugins.sh || exit 1
  prov_end ok
) > /dev/null || fail "a: cannot write the install record"
jq -n '{ version: 2, plugins: { "extra@market": [ { scope: "user", installedAt: "2000-01-01T00:00:00.000Z" } ] } }' \
  > "$HOME/.claude/plugins/installed_plugins.json" || fail "a: cannot write the plugin ledger"
out=$(reconcile 2>&1) || fail "a: reconcile failed: $out"
jq -e '.enabledPlugins["extra@market"] == false' "$user" >/dev/null || fail "a: the recorded reconcile did not write the user file: $out"
ok "a: recorded items are written as before"

write_listed
write_state false true
write_user
: > "$CLAUDE_LOG"
jq -n '{ scope: "user", role: "adopter", tier: "standard", vault: { mode: "none", path: "" }, handover: { mode: "inline", path: "" }, pluginSet: "lean", lanes: [], lanesMeaningful: true, alwaysOn: false }' \
  > "$HOME/.claude/himmel/install-profile.json"
out=$(node "$repo_root/scripts/himmelctl/bin.js" ensure --yes </dev/null 2>&1) || fail "b: bare ensure failed: $out"
jq -e '.targets.user.items["claude-plugins-pluginSet"].enabled == false and .targets.user.items["wiring-statusline"].enabled == false' "$state" >/dev/null \
  || fail "b: a bare ensure turned a marked-off item back on: $out"
before=$(cksum < "$user")
out=$(update_leg install_missing_himmel_plugins apply) || fail "b: the plugin leg failed: $out"
grep -qx 'plugin install qmd@himmel' "$CLAUDE_LOG" || fail "b: the listed project's plugin was not installed: $out"
[ "$(cksum < "$user")" = "$before" ] || fail "b: the plugin leg wrote the user file"
out=$(update_leg rewire_statusline) || fail "b: rewire_statusline failed: $out"
[ "$(cksum < "$user")" = "$before" ] || fail "b: rewire_statusline wrote the user file"
jq -e --arg r "$repo_root" '.statusLine.command | contains($r)' "$listed/.claude/settings.local.json" >/dev/null \
  || fail "b: the listed statusLine was not refreshed: $out"
out=$(reconcile 2>&1) || fail "b: reconcile failed: $out"
[ "$(cksum < "$user")" = "$before" ] || fail "b: reconcile wrote the user file: $out"
grep -q "$listed" <<< "$out" || fail "b: reconcile did not report the listed project: $out"
out=$(update_leg reconcile_plugins apply 2>&1) || fail "b: reconcile_plugins failed: $out"
[ "$(cksum < "$user")" = "$before" ] || fail "b: reconcile_plugins wrote the user file: $out"
: > "$CLAUDE_LOG"
out=$(profile "$work/unlisted" 2>&1) && fail "b: plugin-profile passed in an unlisted folder: $out"
grep -q 'not a given scope' <<< "$out" || fail "b: the refusal does not say why: $out"
grep -q 'plugin enable' "$CLAUDE_LOG" && fail "b: a refused plugin-profile still called claude"
out=$(profile "$listed" 2>&1) || fail "b: plugin-profile failed in a listed folder: $out"
grep -qx 'plugin enable github@claude-plugins-official --scope local' "$CLAUDE_LOG" || fail "b: not --scope local: $out"
[ "$(cksum < "$user")" = "$before" ] || fail "b: plugin-profile wrote the user file"
ok "b: marked-off items are not written; listed projects are served"

for on in true false; do
  write_state "$on" true
  write_user
  jq '.enabledPlugins["qmd@himmel"] = false' "$user" > "$work/dotfiles.json" || fail "d: cannot write the dotfiles target"
  ln -sfn "$work/dotfiles.json" "$user" || fail "d: cannot link the user file"
  out=$(update_leg install_missing_himmel_plugins apply) || fail "d: the plugin leg failed (recorded=$on): $out"
  [ -L "$user" ] || fail "d: the plugin leg replaced the settings symlink (recorded=$on)"
  jq -e '.enabledPlugins["qmd@himmel"] == false' "$user" >/dev/null || fail "d: the user opt-out was lost (recorded=$on): $out"
  rm -f "$user"
done
ok "d: a user opt-out and a symlinked settings file survive the plugin leg"

ro="$work/ro"
mkdir -p "$ro" || fail "e: cannot create $ro"
for branch in restore rewrite; do
  write_user
  pre="$user.before.e"
  cp "$user" "$pre"
  filter='.enabledPlugins["qmd@himmel"] = true'
  [ "$branch" = rewrite ] && filter="$filter | .other = 1"
  jq "$filter" "$pre" > "$ro/target.json" || fail "e: cannot write the link target"
  ln -sfn "$ro/target.json" "$user" || fail "e: cannot link the user file"
  chmod 555 "$ro"
  if [ -w "$ro" ]; then echo "skip: e: a chmod 555 directory is still writable here"; chmod 755 "$ro"; rm -f "$user" "$pre"; break; fi
  journal="$work/journal.$branch"
  update_leg _journal_install_enables "$journal" "$pre" '["qmd@himmel"]' || { chmod 755 "$ro"; fail "e: cannot record the cleanup"; }
  out=$(update_leg _strip_install_enables "$user" "$pre" "$journal" 2>&1); rc=$?
  chmod 755 "$ro"
  [ "$rc" -eq 0 ] || fail "e: $branch: a read-only link target aborted the strip (rc=$rc): $out"
  grep -q "link target's directory is not writable" <<< "$out" || fail "e: $branch: no warning: $out"
  left=$(find "$HOME/.claude" "$ro" -name '*.before.*' -o -name '*.strip.*' -o -name '*.new.*')
  [ -z "$left" ] || fail "e: $branch: temp files left behind: $left"
  [ -L "$user" ] || fail "e: $branch: the settings symlink was replaced"
  rm -f "$user"
done
ok "e: a link target in a read-only directory warns, exits 0 and leaves no temp file"

grep -q 'wire_user_claude_md' "$repo_root/scripts/himmel-update.sh" && fail "c: the update writes a user rule file again"
ok "c: the update never writes a user rule file (A19)"

echo "PASS: test-a29-pre-m2.sh"
