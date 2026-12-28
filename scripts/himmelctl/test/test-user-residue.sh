#!/usr/bin/env bash
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/canon-path.sh"
. "$repo_root/scripts/lib/sha256-bin.sh"
engine="$repo_root/scripts/himmelctl/lib/install-engine.js"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }
sha() { "$_SHA256_CMD" "$1" | cut -d' ' -f1; }

command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"
[ -n "$_SHA256_CMD" ] || fail "sha256sum or shasum required"

work_raw=$(mktemp -d -t user-residue.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"
export HOME="$work/home"
mkdir -p "$HOME" || fail "cannot create $HOME"
unset CLAUDE_CONFIG_DIR
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
git config --global user.name t || fail "git config failed"
git config --global user.email t@example.invalid || fail "git config failed"
git config --global init.defaultBranch main || fail "git config failed"

list_rows() {
  node -e '
    const { runUnwire } = require(process.argv[1]);
    const spec = JSON.parse(process.argv[2]);
    process.stdout.write(JSON.stringify(runUnwire(spec, { list: true })));
  ' "$engine" "$1"
}
keys_of() { jq -r '[.[] | "\(.item):\(.kind):\(.key)"] | sort | join(" ")' <<< "$1"; }

hooks_dir=/clone/scripts/hooks
user_file="$work/user-settings.json"
jq -n --arg h "$hooks_dir" '{
  theme: "dark",
  env: { HIMMEL_REPO: "/clone", CR_PROFILE: "x" },
  enabledPlugins: { "himmel-ops@himmel": true, "other@market": true },
  statusLine: { type: "command", command: "node /clone/marketplace/plugins/claude-hud/dist/index.js" },
  hooks: {
    PreToolUse: [
      { matcher: "Bash", hooks: [
        { type: "command", command: ("bash " + $h + "/auto-approve-safe-bash.sh") },
        { type: "command", command: "/home/u/.claude/hooks/rtk-hook-guard.sh" } ] },
      { matcher: "Edit|Write", hooks: [{ type: "command", command: ("bash " + $h + "/block-edit-on-main.sh") }] },
      { matcher: "Bash|Read", hooks: [{ type: "command", command: ("bash " + $h + "/block-read-secrets.sh") }] }
    ]
  }
}' > "$user_file" || fail "cannot write the user fixture"
before=$(sha "$user_file")

rows=$(list_rows "$(jq -nc --arg r "$repo_root" --arg f "$user_file" '{repoRoot: $r, itemIds: ["wiring-pretooluse","wiring-statusline"], userFile: $f}')") \
  || fail "a: list mode failed: $rows"
want="wiring-pretooluse:hook:auto-approve-safe-bash wiring-pretooluse:hook:block-edit-on-main wiring-pretooluse:hook:block-read-secrets wiring-statusline:statusLine:statusLine"
[ "$(keys_of "$rows")" = "$want" ] || fail "a: the user file lists $(keys_of "$rows"), want $want"
jq -e 'all(.[]; .station == true and (.where | endswith("user-settings.json")))' <<< "$rows" >/dev/null || fail "a: rows are not station rows of the user file: $rows"
grep -qE 'rtk|CR_PROFILE|HIMMEL_REPO|himmel-ops' <<< "$rows" && fail "a: a row names rtk, CR_PROFILE, HIMMEL_REPO or a plugin: $rows"
[ "$(sha "$user_file")" = "$before" ] || fail "a: list mode wrote the user file"
ok "a: the user file lists the trio and the statusLine only, and is not written"

rows=$(list_rows "$(jq -nc --arg r "$repo_root" --arg f "$user_file" '{repoRoot: $r, itemIds: [], userFile: $f}')") || fail "b: list mode failed: $rows"
[ "$(jq length <<< "$rows")" = 0 ] || fail "b: an empty ledger still lists rows: $rows"
ok "b: an empty item list lists nothing"

fixture="$work/clone"
mkdir -p "$fixture/scripts/install" || fail "cannot create $fixture"
ln -s "$repo_root/scripts/lib" "$fixture/scripts/lib" || fail "cannot link scripts/lib"
jq '(.items[] | select(.id == "wiring-pretooluse" or .id == "wiring-statusline") | .scopes) = ["project"]' \
  "$repo_root/scripts/install/manifest.json" > "$fixture/scripts/install/manifest.json" || fail "cannot write the manifest fixture"
rows=$(list_rows "$(jq -nc --arg r "$fixture" --arg f "$user_file" '{repoRoot: $r, itemIds: ["wiring-pretooluse","wiring-statusline"], userFile: $f}')") \
  || fail "c: list mode failed: $rows"
[ "$(keys_of "$rows")" = "$want" ] || fail "c: a manifest whose scopes lack user lists $(keys_of "$rows"), want $want"
ok "c: an item whose manifest scopes no longer hold user is still listed"

origin="$work/origin.git"
proj="$work/proj"
mkdir -p "$proj/.claude" || fail "cannot create $proj"
git -C "$proj" init -q || fail "git init failed"
jq -n '{
  env: { HIMMEL_REPO: "/old/clone" },
  hooks: { PreToolUse: [
    { matcher: "Bash", hooks: [{ type: "command", command: "bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/auto-approve-safe-bash.sh" }] },
    { matcher: "Bash", hooks: [{ type: "command", command: "bash /old/clone/scripts/hooks/block-read-secrets.sh" }] } ] }
}' > "$proj/.claude/settings.json" || fail "cannot write the project fixture"
git -C "$proj" add . || fail "git add failed"
git -C "$proj" commit -q -m old || fail "commit failed"
git clone -q --bare "$proj" "$origin" || fail "bare clone failed"
git -C "$proj" remote add origin "$origin" || fail "remote add failed"
git -C "$proj" fetch -q origin || fail "fetch failed"
git -C "$proj" worktree add -q -b wt "$work/proj-wt" || fail "worktree add failed"
printf '{}\n' > "$proj/.claude/settings.json"
git -C "$proj" commit -q -am cleaned || fail "commit failed"

rows=$(list_rows "$(jq -nc --arg r "$repo_root" --arg p "$proj" '{repoRoot: $r, projectPath: $p}')") || fail "d: list mode failed: $rows"
jq -e --arg w "$work/proj-wt/.claude/settings.json" 'any(.[]; .where == $w and .key == "block-read-secrets" and .station == true)' <<< "$rows" >/dev/null \
  || fail "d: the worktree's file is not read through its path: $rows"
jq -e 'any(.[]; .where == "origin/main:.claude/settings.json" and .key == "auto-approve-safe-bash" and .station == false)' <<< "$rows" >/dev/null \
  || fail "d: the default-branch ref is not read through git show, portable chain apart: $rows"
jq -e 'any(.[]; .where == "origin/main:.claude/settings.json" and .kind == "env" and .key == "HIMMEL_REPO")' <<< "$rows" >/dev/null \
  || fail "d: the old env.HIMMEL_REPO on the default branch is not listed: $rows"
jq -e --arg w "$proj/.claude/settings.json" 'all(.[]; .where != $w)' <<< "$rows" >/dev/null \
  || fail "d: the cleaned working tree still lists rows: $rows"
ok "d: a default-branch ref and a worktree are read through git show and the worktree path"

mkdir -p "$work/unreadable/.claude/settings.json" || fail "cannot create the unreadable fixture"
out=$(list_rows "$(jq -nc --arg r "$repo_root" --arg f "$work/unreadable/.claude/settings.json" '{repoRoot: $r, userFile: $f}')" 2>&1) \
  && fail "e: an unreadable settings file lists as nothing wired: $out"
grep -q 'EISDIR' <<< "$out" || fail "e: the read error is not reported: $out"
ok "e: a settings file that cannot be read is an error, not an empty list"

# shellcheck disable=SC2016
list_warn() {
  node -e '
    const { runUnwire } = require(process.argv[1]);
    const spec = JSON.parse(process.argv[2]);
    spec.warn = (m) => console.log(`WARN ${m}`);
    console.log(JSON.stringify(runUnwire(spec, { list: true })));
  ' "$engine" "$1"
}
before=$(git -C "$proj" rev-parse origin/main) || fail "f: no origin/main"
tree=$(git -C "$origin" rev-parse 'main^{tree}') || fail "f: no tree"
next=$(git -C "$origin" commit-tree "$tree" -p main -m next) || fail "f: commit-tree failed"
git -C "$origin" update-ref refs/heads/main "$next" || fail "f: update-ref failed"
list_warn "$(jq -nc --arg r "$repo_root" --arg p "$proj" '{repoRoot: $r, projectPath: $p}')" >/dev/null || fail "f: list mode failed"
[ "$(git -C "$proj" rev-parse origin/main)" = "$before" ] || fail "f: list mode fetched: origin/main moved"
git -C "$proj" update-ref -d refs/remotes/origin/main || fail "f: cannot drop the ref"
out=$(list_warn "$(jq -nc --arg r "$repo_root" --arg p "$proj" '{repoRoot: $r, projectPath: $p}')") || fail "f: list mode failed: $out"
grep -q '^WARN no local origin/main ref' <<< "$out" || fail "f: a missing local ref is not said: $out"
ok "f: list mode does not fetch, and says when the local default-branch ref is missing"

jq -n '{ hooks: { SessionEnd: [ { hooks: [ { type: "command", command: "bash /old/clone/scripts/hooks/end-session-wiki.sh" } ] } ] } }' \
  > "$user_file" || fail "g: cannot write the fixture"
rows=$(list_rows "$(jq -nc --arg r "$repo_root" --arg f "$user_file" '{repoRoot: $r, itemIds: ["wiring-pretooluse"], userFile: $f}')") || fail "g: list mode failed: $rows"
[ "$(keys_of "$rows")" = "wiring-pretooluse:hook:end-session-wiki" ] || fail "g: the SessionEnd hook is not listed: $rows"
ok "g: himmel's SessionEnd hook is listed"

jq -n --arg h "$hooks_dir" '{
  env: { HIMMEL_REPO: "/clone", CLAUDE_HUD_ALLOW_EXTRA_CMD: "1" },
  enabledPlugins: { "himmel-ops@himmel": true, "other@market": true },
  extraKnownMarketplaces: { himmel: { source: { source: "directory", path: "/clone/marketplace" } } },
  hooks: { SessionEnd: [ { hooks: [ { type: "command", command: ("bash " + $h + "/end-session-wiki.sh") } ] } ] }
}' > "$user_file" || fail "h: cannot write the fixture"
jq -n '{ mcpServers: { graphify: { command: "graphify-mcp" } } }' > "$HOME/.claude.json" || fail "h: cannot write .claude.json"
rows=$(list_rows "$(jq -nc --arg r "$repo_root" --arg f "$user_file" '{repoRoot: $r, userFile: $f}')") || fail "h: list mode failed: $rows"
for want_row in claude-plugins-pluginSet:plugin:himmel-ops@himmel claude-plugins-pluginSet:marketplace:himmel \
  graphify-mcp:mcp:graphify wiring-pretooluse:hook:end-session-wiki wiring-statusline:env:CLAUDE_HUD_ALLOW_EXTRA_CMD \
  station-env-keys:env:HIMMEL_REPO; do
  case " $(keys_of "$rows") " in *" $want_row "*) ;; *) fail "h: list mode does not report $want_row: $(keys_of "$rows")" ;; esac
done
for want_row in "claude-plugins-pluginSet:plugin:himmel-ops@himmel=$user_file" "claude-plugins-pluginSet:marketplace:himmel=$user_file" \
  "graphify-mcp:mcp:graphify=$HOME/.claude.json" "wiring-pretooluse:hook:end-session-wiki=$user_file" \
  "wiring-statusline:env:CLAUDE_HUD_ALLOW_EXTRA_CMD=$user_file" "station-env-keys:env:HIMMEL_REPO=$user_file"; do
  jq -e --arg w "$want_row" 'any(.[]; "\(.item):\(.kind):\(.key)=\(.where)" == $w)' <<< "$rows" >/dev/null \
    || fail "h: wrong source file, want $want_row: $rows"
done
grep -q 'other@market' <<< "$rows" && fail "h: a hand-enabled third-party plugin is listed: $rows"
ok "h: the plugin, marketplace, graphify MCP, SessionEnd hook, U4 and HIMMEL_REPO are listed"

gate_file="$work/gate-settings.json"
unwire_gate() {
  printf '%s\n' "$1" > "$gate_file" || fail "i: cannot write the fixture"
  bash "$repo_root/scripts/lib/unwire-statusline.sh" --with-hud-gate "$gate_file" >/dev/null || fail "i: unwire failed"
  jq -cS . "$gate_file"
}
got=$(unwire_gate '{"statusLine":{"command":"mine.sh"},"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1","KEEP":"y"}}')
[ "$got" = '{"env":{"KEEP":"y"},"statusLine":{"command":"mine.sh"}}' ] || fail "i: a replaced statusLine must not keep himmel's HUD gate: $got"
got=$(unwire_gate '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"},"theme":"dark"}')
[ "$got" = '{"theme":"dark"}' ] || fail "i: a removed statusLine must not keep himmel's HUD gate: $got"
got=$(unwire_gate '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"0"}}')
[ "$got" = '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"0"}}' ] || fail "i: a value himmel never wires is the user's: $got"
ok "i: the HUD gate is torn down without a himmel statusLine"

mk="$work/mk"
mk_shared="$mk/.claude/settings.json"
mk_local="$mk/.claude/settings.local.json"
mk_wt_shared="$work/mk-wt/.claude/settings.json"
mkdir -p "$mk/.claude" || fail "j: cannot create $mk"
git -C "$mk" init -q || fail "j: git init failed"
mk_entry='{"extraKnownMarketplaces":{"himmel":{"source":{"source":"github","repo":"example/himmel"}}}}'
printf '%s\n' "$mk_entry" > "$mk_shared"
git -C "$mk" add . || fail "j: git add failed"
git -C "$mk" commit -q -m entry || fail "j: commit failed"
git clone -q --bare "$mk" "$work/mk.git" || fail "j: bare clone failed"
git -C "$mk" remote add origin "$work/mk.git" || fail "j: remote add failed"
git -C "$mk" fetch -q origin || fail "j: fetch failed"
git -C "$mk" worktree add -q -b mk-wt "$work/mk-wt" || fail "j: worktree add failed"
printf '%s\n' "$mk_entry" > "$mk_local"
mk_rows() { list_rows "$(jq -nc --arg r "$repo_root" --arg p "$mk" '{repoRoot: $r, itemIds: [], projectPath: $p}')"; }
rows=$(mk_rows) || fail "j: list mode failed: $rows"
got=$(jq -r '.[] | "\(.kind):\(.key):\(.station)=\(.where)"' <<< "$rows" | sort)
want=$(printf 'marketplace:himmel:true=%s\n' "$mk_shared" "$mk_local" "origin/main:.claude/settings.json" "$mk_wt_shared" | sort)
[ "$got" = "$want" ] || fail "j: want one marketplace row per file carrying the entry, got: $got"
ok "j: a project's himmel marketplace entry is listed once per location"

for body in '{"extraKnownMarketplaces":{"other":{"source":{"source":"github","repo":"example/other"}}}}' '{}'; do
  for f in "$mk_shared" "$mk_local" "$mk_wt_shared"; do printf '%s\n' "$body" > "$f"; done
  git -C "$mk" commit -q -am changed || fail "k: commit failed"
  git -C "$mk" push -q origin main || fail "k: push to the fixture remote failed"
  rows=$(mk_rows) || fail "k: list mode failed: $rows"
  [ "$(jq length <<< "$rows")" = 0 ] || fail "k: rows for $body: $rows"
done
ok "k: another marketplace key, or none, lists nothing"

echo "PASS: test-user-residue.sh"
