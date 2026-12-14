#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/canon-path.sh"
. "$repo_root/scripts/lib/sha256-bin.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }
sha() { "$_SHA256_CMD" "$1" | cut -d' ' -f1; }

command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"
[ -n "$_SHA256_CMD" ] || fail "sha256sum or shasum required"

work_raw=$(mktemp -d "${TMPDIR:-/tmp}/migrate-scopes.XXXXXX") || fail "mktemp failed" # prim-ok: the EXIT trap below removes it
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"

for v in $(compgen -e | grep -E '^(CLAUDECODE$|CLAUDE_CODE_)'); do unset "$v"; done
unset CLAUDE_CONFIG_DIR CLAUDE_USER_SETTINGS HIMMELCTL_CACHE_DIR HIMMELCTL_REPO_ROOT HIMMEL_REPO \
  LUNA_VAULT_PATH HANDOVER_DIR HANDOVER_REGISTRY WORKSPACE_TRUST_CONFIG GIT_DIR ARMAUTOMERGE CR_PROFILE

export HOME="$work/home"
mkdir -p "$HOME/.claude/himmel" "$work/bin" || fail "cannot create the sandbox"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
git config --global user.name t || fail "git config failed"
git config --global user.email t@example.invalid || fail "git config failed"
git config --global init.defaultBranch main || fail "git config failed"

cat > "$work/bin/claude" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "mcp remove -s user graphify" ]; then
  f="$HOME/.claude.json"
  jq 'del(.mcpServers.graphify)' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  exit
fi
echo "fake claude: unexpected: $*" >&2
exit 1
EOF
chmod 755 "$work/bin/claude"
export PATH="$work/bin:$PATH"

six='wiring-pretooluse wiring-statusline claude-plugins-pluginSet himmel-ops-plugin graphify-mcp station-env-keys'

# prim-ok: a copy of the tree under test inside the suite's own scratch folder
anchor="$work/himmel"
mkdir -p "$anchor" || fail "cannot create the anchor"
(cd "$repo_root" && tar --exclude=node_modules -cf - scripts docs/setup .claude/settings.json) \
  | (cd "$anchor" && tar -xf -) || fail "cannot copy the anchor tree"
mkdir -p "$anchor/marketplace" || fail "cannot create the anchor marketplace"
jq --arg six "$six pre-commit-hooks" '($six | split(" ")) as $keep
  | .items |= map(select(.id as $i | $keep | index($i)) | .deps = [] | if .id == "pre-commit-hooks" then del(.install) else . end)' \
  "$repo_root/scripts/install/manifest.json" > "$anchor/scripts/install/manifest.json" || fail "cannot write the anchor manifest"
printf '.claude/settings.local.json\n' > "$anchor/.gitignore"
git init -q --bare "$anchor.git" || fail "cannot create the anchor origin"
git -C "$anchor" init -q || fail "anchor git init failed"
git -C "$anchor" add -A || fail "anchor add failed"
git -C "$anchor" commit -q -m anchor || fail "anchor commit failed"
git -C "$anchor" remote add origin "$anchor.git" || fail "anchor remote failed"
git -C "$anchor" push -q origin HEAD:main || fail "anchor push failed"
git -C "$anchor" fetch -q origin || fail "anchor fetch failed"

user_file="$HOME/.claude/settings.json"
state_file="$HOME/.claude/himmel/state.json"
claude_json="$HOME/.claude.json"

ctl() { node "$anchor/scripts/himmelctl/bin.js" "$@"; }

write_profile() {
  jq '.scope = "user"' "$anchor/docs/setup/profiles/adopter-project.install-profile.json" \
    > "$HOME/.claude/himmel/install-profile.json" || fail "cannot write the install profile"
}

seed_station() {
  local a="$anchor"
  mkdir -p "$work/vault" "$work/handovers"
  jq -n --arg a "$a" --arg v "$work/vault" --arg h "$work/handovers" '{
    theme: "dark",
    env: { HIMMEL_REPO: $a, LUNA_VAULT_PATH: $v, HANDOVER_DIR: $h, CLAUDE_HUD_ALLOW_EXTRA_CMD: "1" },
    enabledPlugins: { "himmel-ops@himmel": true, "qmd@himmel": true, "other@market": true },
    extraKnownMarketplaces: { himmel: { source: { source: "directory", path: ($a + "/marketplace") } } },
    statusLine: { type: "command", command: ("node " + $a + "/marketplace/plugins/claude-hud/dist/index.js") },
    hooks: {
      PreToolUse: [
        { matcher: "Bash", hooks: [{ type: "command", command: ("bash " + $a + "/scripts/hooks/auto-approve-safe-bash.sh") }] },
        { matcher: "Edit|Write", hooks: [{ type: "command", command: ("bash " + $a + "/scripts/hooks/block-edit-on-main.sh") }] },
        { matcher: "Bash|Read", hooks: [{ type: "command", command: ("bash " + $a + "/scripts/hooks/block-read-secrets.sh") }] } ],
      SessionStart: [ { hooks: [{ type: "command", command: ("bash " + $a + "/scripts/hooks/inject-initiative.sh") }] } ],
      SessionEnd: [ { hooks: [{ type: "command", command: ("bash " + $a + "/scripts/hooks/end-session-wiki.sh") }] } ]
    }
  }' > "$user_file" || fail "cannot seed the user file"
  jq -n '{ mcpServers: { graphify: { type: "stdio", command: "graphify-mcp" } } }' > "$claude_json" || fail "cannot seed .claude.json"
  jq -n '{ schemaVersion: 1, harness: "claude", targets: { user: { profile: "core", scope: "user", lastEnsured: null, items: {
      "wiring-pretooluse": { enabled: true, overrides: {} },
      "wiring-statusline": { enabled: true, overrides: {} },
      "claude-plugins-pluginSet": { enabled: true, overrides: {} },
      "himmel-ops-plugin": { enabled: true, overrides: {} },
      "graphify-mcp": { enabled: true, overrides: {} } } } } }' > "$state_file" || fail "cannot seed state.json"
  write_profile
}

write_conf() {
  mkdir -p "$HOME/.himmel"
  printf 'HIMMEL_REPO=%s\nLUNA_VAULT_PATH=%s\nHANDOVER_DIR=%s\n' "$anchor" "$work/vault" "$work/handovers" > "$HOME/.himmel/himmel.conf"
}

write_shared() {
  local dir="$1" f="$1/.claude/settings.json"
  mkdir -p "$dir/.claude"
  (
    . "$anchor/scripts/lib/wire-pretooluse-hooks.sh"
    _wire_pretooluse_specs "$f" "$(wire_chain_specs '$CLAUDE_PROJECT_DIR')" 0 x >/dev/null
  ) || fail "cannot wire the chain in $f"
  jq --slurpfile t "$anchor/docs/setup/settings-template.json" \
    '.enabledPlugins = ($t[0].enabledPlugins | with_entries(select(.value == true and (.key | endswith("@himmel")))))' \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f" || fail "cannot write the floor in $f"
}

write_local() {
  local dir="$1" f="$1/.claude/settings.local.json"
  mkdir -p "$dir/.claude"
  (
    . "$anchor/scripts/lib/wire-pretooluse-hooks.sh"
    wire_anchor_trio "$f" "$anchor" "$(command -v node)" "$(command -v bash)" 0 >/dev/null
  ) || fail "cannot wire the trio in $f"
  jq --arg a "$anchor" '
    .statusLine = { type: "command", command: ("node " + $a + "/marketplace/plugins/claude-hud/dist/index.js") }
    | .extraKnownMarketplaces.himmel = { source: { source: "directory", path: ($a + "/marketplace") } }' \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f" || fail "cannot write the local file $f"
  bash "$anchor/scripts/lib/station-env.sh" write "$f" 2>/dev/null || fail "station-env write failed for $f"
}

add_scripts() {
  local dir="$1" s
  for s in $(bash "$anchor/scripts/lib/wire-pretooluse-hooks.sh" --print-hook-set | jq -r '.[].script'); do
    mkdir -p "$(dirname "$dir/$s")"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/$s"
    chmod 755 "$dir/$s"
  done
}

publish() {
  local dir="$1" msg="$2"
  git -C "$dir" add -A || fail "git add failed in $dir"
  git -C "$dir" commit -q --allow-empty -m "$msg" || fail "commit failed in $dir"
  git -C "$dir" push -q origin HEAD:main || fail "push failed in $dir"
  git -C "$dir" fetch -q origin || fail "fetch failed in $dir"
}

make_repo() {
  local dir="$1"
  git init -q --bare "$dir.git" || fail "cannot create the origin of $dir"
  git init -q "$dir" || fail "git init failed for $dir"
  git -C "$dir" remote add origin "$dir.git" || fail "remote add failed"
  printf '.claude/settings.local.json\n' > "$dir/.gitignore"
  publish "$dir" init
}

make_adopted() {
  local dir="$1"
  make_repo "$dir"
  write_shared "$dir"
  add_scripts "$dir"
  publish "$dir" adopt
  write_local "$dir"
}

list_project() {
  node "$anchor/scripts/himmelctl/lib/state.js" add-target "$1" --state-repo-ok >/dev/null || fail "cannot list $1"
}

make_project() {
  make_adopted "$1"
  list_project "$1"
}

add_worktree() {
  local primary="$1" wt="$2"
  git -C "$primary" worktree add -q -b "$(basename "$wt")" "$wt" || fail "worktree add failed: $wt"
  bash "$anchor/scripts/lib/seed-worktree-local.sh" "$primary" "$wt" 2>/dev/null || fail "seed failed: $wt"
}

register_repo() {
  mkdir -p "$HOME/.claude/handover"
  local reg="$HOME/.claude/handover/registry.json"
  [ -f "$reg" ] || printf '{"repos":{}}\n' > "$reg"
  jq --arg k "$(basename "$1")" --arg p "$1" '.repos[$k] = {path: $p}' "$reg" > "$reg.tmp" && mv "$reg.tmp" "$reg" || fail "cannot register $1"
}

rows() {
  node -e '
    const { runUnwire } = require(process.argv[1]);
    process.stdout.write(JSON.stringify(runUnwire({ repoRoot: process.argv[2], userFile: process.argv[3] }, { list: true })));
  ' "$anchor/scripts/himmelctl/lib/install-engine.js" "$anchor" "$user_file"
}

six_off() {
  local id
  for id in $six; do
    jq -e --arg id "$id" '.targets.user.items[$id] | .enabled == false and (.overrides.migratedOff | type) == "string"' "$state_file" >/dev/null \
      || fail "$1: $id is not marked off: $(jq -c --arg id "$id" '.targets.user.items[$id]' "$state_file")"
  done
}

run_ctl() {
  out=$(ctl "$@" 2>&1)
  rc=$?
}

refused() {
  local label="$1" want="$2" u s
  u=$(sha "$user_file")
  s=$(sha "$state_file")
  run_ctl migrate-scopes --remove --yes
  [ "$rc" -ne 0 ] || fail "$label: --remove passed: $out"
  grep -qF -- "$want" <<< "$out" || fail "$label: the refusal does not say '$want': $out"
  [ "$(sha "$user_file")" = "$u" ] && [ "$(sha "$state_file")" = "$s" ] || fail "$label: something was changed"
  ok "$label"
}

passes() {
  local label="$1"
  run_ctl migrate-scopes --remove --yes
  [ "$rc" -eq 0 ] || fail "$label: --remove refused: $out"
  six_off "$label"
  run_ctl migrate-scopes --undo
  [ "$rc" -eq 0 ] || fail "$label: --undo failed: $out"
  ok "$label"
}

reset_station() {
  rm -rf "$HOME/.claude" "$HOME/.claude.json"
  mkdir -p "$HOME/.claude/himmel"
  seed_station
}
