#!/usr/bin/env bash
# Promise: the doctor reports every given scope and user entry that disagrees with disk.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/canon-path.sh"
doctor="$repo_root/scripts/himmel-doctor.sh"
statejs="$repo_root/scripts/himmelctl/lib/state.js"
adopt="$repo_root/scripts/adopt.sh"
station_env="$repo_root/scripts/lib/station-env.sh"
old="$repo_root/scripts/himmelctl/test/fixtures/adopt-shared-file-clean/main-adopt-all.settings.json"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }
has() { grep -qF -- "$3" <<< "$2" || fail "$1 (missing '$3' in: $2)"; ok "$1"; }
has_not() { grep -qF -- "$3" <<< "$2" && fail "$1 (unexpected '$3' in: $2)"; ok "$1"; }

command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"

work_raw=$(mktemp -d -t doctor-given.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"

export HOME="$work/home"
mkdir -p "$HOME/.claude" "$HOME/.himmel" || fail "cannot create $HOME"
export CLAUDE_CONFIG_DIR="$HOME/.claude" CLAUDE_DIR="$HOME/.claude"
export HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel" HIMMEL_CONFIG_DIR="$HOME/.himmel"
export HANDOVER_REGISTRY="$HOME/registry.json" WORKSPACE_TRUST_CONFIG="$HOME/.claude.json"
export HIMMEL_PROVENANCE_DIR="$work/prov" GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset HIMMEL_REPO HANDOVER_DIR LUNA_VAULT_PATH HIMMELCTL_REPO_ROOT
git config --global user.name t || fail "git config failed"
git config --global user.email t@example.invalid || fail "git config failed"
git config --global init.defaultBranch main || fail "git config failed"
printf '{"theme":"dark"}\n' > "$HOME/.claude/settings.json"

new_repo() {
  mkdir -p "$1/.claude" || fail "cannot create $1"
  git -C "$1" init -q || fail "git init $1 failed"
  git -C "$1" commit -q --allow-empty -m init || fail "git commit in $1 failed"
}
commit_all() {
  git -C "$1" add -A || fail "git add in $1 failed"
  git -C "$1" -c core.hooksPath=/dev/null commit -q -m "$2" || fail "commit in $1 failed"
}
chain_only() {
  jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/auto-approve-safe-bash.sh"}]}]}}' > "$1"
}
known() { jq -n '{projects: ([$ARGS.positional[] | {(.): {}}] | add)}' --args "$@" > "$WORKSPACE_TRUST_CONFIG" || fail "cannot write the claude json"; }
doc() { ( cd "$1" && bash "$doctor" --root "$repo_root" --only "${2:-C132}" --no-color 2>&1 ); }

plain="$work/plain"; mkdir -p "$plain"
chain="$work/chain"; new_repo "$chain"; chain_only "$chain/.claude/settings.json"; commit_all "$chain" chain
tree="$work/tree"; new_repo "$tree"; chain_only "$tree/.claude/settings.json"; commit_all "$tree" chain
git -C "$tree" worktree add -q -b tree-wt "$work/tree-wt" || fail "worktree add failed"
sed "s|/opt/himmel|$repo_root|g" "$old" > "$work/tree-wt/.claude/settings.json"

dropped="$work/dropped"; new_repo "$dropped"
sed "s|/opt/himmel|$repo_root|g" "$old" > "$dropped/.claude/settings.json"
commit_all "$dropped" old
git clone -q --bare "$dropped" "$work/dropped.git" || fail "bare clone failed"
git -C "$dropped" remote add origin "$work/dropped.git" || fail "remote add failed"
git -C "$dropped" fetch -q origin || fail "fetch failed"
chain_only "$dropped/.claude/settings.json"
commit_all "$dropped" cleaned

known "$chain" "$tree" "$dropped" "$work/tree-wt" "$plain" "$work/gone-from-claude-json"
out=$(doc "$plain") || fail "a: the doctor exited non-zero: $out"
has "a: an unlisted sandbox with only the committed chain is INFO" "$out" "INFO C132-given-scopes: unlisted project $chain carries only himmel's committed hook chain"
has "a: an unlisted sandbox whose worktree keeps old station items is WARN" "$out" "WARN C132-given-scopes: unlisted project $tree carries old station items ($work/tree-wt/.claude/settings.json)"
has "a: a dropped sandbox whose default branch carries them is WARN" "$out" "WARN C132-given-scopes: unlisted project $dropped: its default branch still carries old station items"
has "a: the unlisted folder gets the not-a-given-scope row" "$out" "INFO C132-given-scopes: not a given scope: $plain"
has_not "a: a worktree is folded into its primary" "$out" "unlisted project $work/tree-wt"

known
listed="$work/listed"; new_repo "$listed"
mkdir -p "$work/bin" || fail "b: cannot create the stub bin"
cat > "$work/bin/claude" <<STUB || fail "b: cannot write the claude stub"
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' $(printf '%q' "$repo_root/docs/setup/settings-template.json") || exit 1
fi
exit 0
STUB
chmod +x "$work/bin/claude" || fail "b: cannot mark the claude stub"
( cd "$listed" && PATH="$work/bin:$PATH" bash "$adopt" --profile core --scope project --target "$listed" ) > "$work/adopt.log" 2>&1 \
  || { cat "$work/adopt.log" >&2; fail "b: adopt failed"; }
chain_only "$listed/.claude/settings.json"
printf 'HANDOVER_DIR=%s\n' "$work/handover-a" > "$HOME/.himmel/himmel.conf"
mkdir -p "$work/handover-a" "$work/handover-b"
bash "$station_env" write "$listed/.claude/settings.local.json" 2>/dev/null || fail "b: station-env write failed"
out=$(doc "$listed")
has "b: the listed project is listed as INFO" "$out" "INFO C132-given-scopes: given project(s): $listed"
has_not "b: a listed folder gets no not-a-given-scope row" "$out" "not a given scope"
has_not "b: a fresh station copy is not reported" "$out" "differs from himmel.conf"
has "b: a given project launch-guard refuses is FAIL" "$out" "FAIL C132-given-scopes: launch-guard refuses given project $listed"
printf 'HANDOVER_DIR=%s\n' "$work/handover-b" > "$HOME/.himmel/himmel.conf"
out=$( HANDOVER_DIR="$work/handover-a" doc "$listed" )
has "b: himmel.conf changed under the old copy in the env is WARN" "$out" "HANDOVER_DIR differs from himmel.conf"

node "$statejs" add-target "$work/plain" >/dev/null || fail "c: add-target failed"
rm -rf "$plain"
out=$(doc "$listed") && fail "c: a gone given project exited 0"
has "c: a gone given project is FAIL" "$out" "FAIL C132-given-scopes: given project folder is gone: $plain"

jq -n --arg h /clone/scripts/hooks '{
  env: { ARMAUTOMERGE: "1", CR_PROFILE: "x", HIMMEL_REPO: "/clone" },
  statusLine: { type: "command", command: "node /clone/marketplace/plugins/claude-hud/dist/index.js" },
  hooks: { PreToolUse: [ { matcher: "Bash|Read", hooks: [ { type: "command", command: ("bash " + $h + "/block-read-secrets.sh") } ] } ] }
}' > "$HOME/.claude/settings.json" || fail "d: cannot write the user fixture"
out=$(doc "$listed" C133) || fail "d: C133 exited non-zero: $out"
has "d: a user hook is WARN" "$out" "WARN C133-user-residue: himmel entry at user scope: wiring-pretooluse: hook block-read-secrets"
has "d: the user statusLine is WARN" "$out" "himmel entry at user scope: wiring-statusline"
has "d: the operator keys are INFO, ARMAUTOMERGE marked live" "$out" "ARMAUTOMERGE (live: merge-on-green reads it), CR_PROFILE"
has "d: a station env key is listed as an item" "$out" "himmel entry at user scope: station-env-keys"
shipped=$(jq -r '.plugins[0].name' "$repo_root/marketplace/.claude-plugin/marketplace.json") || fail "d: cannot read the plugin list"
user_wide() {
  jq --arg p "$1@himmel" '.enabledPlugins = {($p): true}' "$HOME/.claude/settings.json" > "$work/user.json" || fail "d: cannot write the user fixture"
  mv "$work/user.json" "$HOME/.claude/settings.json" || fail "d: cannot write the user fixture"
  mkdir -p "$work/answers"
  printf '{"scope":"%s"}\n' "$2" > "$work/answers/install-profile.json"
  out=$(HIMMELCTL_CACHE_DIR="$work/answers" doc "$listed" C133) || fail "d: C133 exited non-zero: $out"
}
user_wide "$shipped" user
has "d: a user-wide install owns its entries" "$out" "OK   C133-user-residue: himmel is installed for the whole user here"
has_not "d: a user-wide install gets no warning for them" "$out" "WARN C133"
user_wide gone-plugin user
has "d: a plugin himmel no longer ships is WARN, with the command" "$out" "claude plugin uninstall gone-plugin@himmel --scope user"
has_not "d: the entries of the install stay quiet beside it" "$out" "himmel entry at user scope"
has_not "d: a warning about a plugin comes without an OK" "$out" "OK   C133"
user_wide "$shipped" project
has "d: a project install still reports user entries" "$out" "WARN C133-user-residue: himmel entry at user scope"
printf '{"enabledPlugins":"gone-plugin@himmel"}\n' > "$HOME/.claude/settings.json"
printf '{"scope":"user"}\n' > "$work/answers/install-profile.json"
out=$(HIMMELCTL_CACHE_DIR="$work/answers" doc "$listed" C133) || fail "d: C133 exited non-zero: $out"
has "d: a plugin list that cannot be read is WARN" "$out" "WARN C133-user-residue: could not compare the plugins"
printf '{}\n' > "$HOME/.claude/settings.json"
user_wide gone-plugin user
has "d: the plugin himmel no longer ships is found as the only entry too" "$out" "claude plugin uninstall gone-plugin@himmel --scope user"
printf '{"theme":"dark"}\n' > "$HOME/.claude/settings.json"
out=$(doc "$listed" C133)
has "d: a clean user file is OK" "$out" "OK   C133-user-residue"

echo "PASS: test-himmel-doctor-given-scopes.sh"
