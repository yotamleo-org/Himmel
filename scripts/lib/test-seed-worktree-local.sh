#!/usr/bin/env bash
# shellcheck disable=SC2015
# selector: tree-scan
set -uo pipefail

W=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
. "$W/scripts/lib/hermetic-path.sh"
SEED="$W/scripts/lib/seed-worktree-local.sh"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || die "jq required"
command -v node >/dev/null 2>&1 || die "node required"

work=$(mktemp -d "${TMPDIR:-/tmp}/seed-wt.XXXXXX") || die "mktemp"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" CLAUDE_CONFIG_DIR="$work/home/.claude" USERPROFILE="$work/home"
export HIMMEL_PROVENANCE_DIR="$work/prov" HIMMELCTL_CACHE_DIR="$work/home/.claude/himmel"
mkdir -p "$CLAUDE_CONFIG_DIR"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset HIMMEL_REPO HANDOVER_DIR LUNA_VAULT_PATH GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main

primary="$work/primary"
mkdir -p "$primary/.claude"
cat > "$primary/.claude/settings.local.json" <<JSON
{
  "env": {"CLAUDE_HUD_ALLOW_EXTRA_CMD": "1", "HANDOVER_DIR": "$work/handover-new", "OWN_PRIMARY_ONLY": "p"},
  "statusLine": {"type": "command", "command": "exec node \"$W/marketplace/plugins/claude-hud/dist/index.js\""},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "$W/marketplace"}}},
  "enabledPlugins": {"profile@x": true, "atlassian@claude-plugins-official": true, "own@x": false},
  "permissions": {"allow": ["Bash(primary:*)"]},
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "GUARDRAIL_BASH=\"/bin/bash\" \"node\" \"$W/scripts/hooks/guardrail-skip-in-himmel.js\" \"$W/scripts/hooks/block-read-secrets.sh\""}]},
      {"matcher": "Edit", "hooks": [{"type": "command", "command": "GUARDRAIL_BASH=\"/bin/bash\" \"node\" \"$W/scripts/hooks/guardrail-skip-in-himmel.js\" \"$W/scripts/hooks/block-edit-on-main.sh\""}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "GUARDRAIL_BASH=\"/bin/bash\" \"node\" \"$W/scripts/hooks/guardrail-skip-in-himmel.js\" \"$W/scripts/hooks/auto-approve-safe-bash.sh\""}]}
    ],
    "SessionStart": [{"hooks": [{"type": "command", "command": "bash \"$W/scripts/hooks/inject-initiative.sh\""}]}]
  }
}
JSON

new_wt() { local d="$work/$1"; mkdir -p "$d/.claude"; printf '%s' "$d"; }
lf() { printf '%s/.claude/settings.local.json' "$1"; }
trio_n() { jq '[.hooks.PreToolUse[]?.hooks[].command | select(test("guardrail-skip-in-himmel"))] | length' "$(lf "$1")"; }
has_all() {
  [ "$(trio_n "$1")" = 3 ] && jq -e '.statusLine.command | test("claude-hud/dist/index.js")' "$(lf "$1")" >/dev/null \
    && jq -e --arg h "$work/handover-new" '.env.HANDOVER_DIR == $h and .env.CLAUDE_HUD_ALLOW_EXTRA_CMD == "1"
      and .extraKnownMarketplaces.himmel.source.source == "directory"
      and ([.hooks.SessionStart[]?.hooks[].command | select(test("inject-initiative"))] | length == 1)
      and (.env.OWN_PRIMARY_ONLY // null) == null and (.permissions.allow // [] | index("Bash(primary:*)")) == null' "$(lf "$1")" >/dev/null
}

wt=$(new_wt wt-none)
bash "$SEED" "$primary" "$wt" >"$work/o" 2>&1; rc=$?
[ "$rc" = 0 ] && has_all "$wt" && pass "a worktree with no local file, of an adopted sandbox, ends with the trio and the statusLine" \
  || fail "a worktree with no local file, of an adopted sandbox, ends with the trio and the statusLine" "rc=$rc $(cat "$work/o")"
jq -e '.enabledPlugins == {"profile@x": true, "atlassian@claude-plugins-official": false, "own@x": false}' "$(lf "$wt")" >/dev/null 2>&1 \
  && pass "new file: atlassian off, the primary's other enabledPlugins arrive" || fail "new file: atlassian off, the primary's other enabledPlugins arrive" "$(jq -c .enabledPlugins "$(lf "$wt")" 2>&1)"
before=$(jq -S . "$(lf "$wt")")
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1
[ "$before" = "$(jq -S . "$(lf "$wt")")" ] && pass "a second seed changes nothing" || fail "a second seed changes nothing"

wt=$(new_wt wt-stub)
printf '{"enabledPlugins":{"atlassian@claude-plugins-official":false}}\n' > "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1
has_all "$wt" && jq -e '.enabledPlugins["atlassian@claude-plugins-official"] == false and .enabledPlugins["profile@x"] == true' "$(lf "$wt")" >/dev/null \
  && pass "only the atlassian stub: himmel keys merged, the stub kept" || fail "only the atlassian stub: himmel keys merged, the stub kept" "$(cat "$(lf "$wt")")"

wt=$(new_wt wt-grants)
printf '{"permissions":{"allow":["Bash(mine:*)"]}}\n' > "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1
has_all "$wt" && jq -e '.permissions.allow == ["Bash(mine:*)"] and (.enabledPlugins["atlassian@claude-plugins-official"] == true)' "$(lf "$wt")" >/dev/null \
  && pass "only permission grants: himmel keys merged, grants kept, no atlassian stub added" || fail "only permission grants: himmel keys merged, grants kept, no atlassian stub added" "$(cat "$(lf "$wt")")"

wt=$(new_wt wt-stale)
cat > "$(lf "$wt")" <<JSON
{"env":{"HANDOVER_DIR":"/stale","MINE":"1"},"enabledPlugins":{"profile@x":false},
 "hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"GUARDRAIL_BASH=\"/old\" \"node\" \"/old/scripts/hooks/guardrail-skip-in-himmel.js\" \"/old/scripts/hooks/block-read-secrets.sh\""},{"type":"command","command":"own-hook"}]}]}}
JSON
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1
has_all "$wt" && jq -e '.env.MINE == "1" and ([.hooks.PreToolUse[].hooks[].command | select(test("/old/"))] | length == 0)
    and ([.hooks.PreToolUse[].hooks[].command | select(. == "own-hook")] | length == 1)' "$(lf "$wt")" >/dev/null \
  && pass "a stale HANDOVER_DIR and a stale trio entry are replaced, own keys and hooks kept" || fail "a stale HANDOVER_DIR is replaced" "$(cat "$(lf "$wt")")"
jq -e '.enabledPlugins["profile@x"] == false' "$(lf "$wt")" >/dev/null \
  && pass "the worktree's own enabledPlugins win over the primary's" || fail "the worktree's own enabledPlugins win over the primary's"

bash "$SEED" --strip "$wt" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && jq -e '(.statusLine // null) == null and (.extraKnownMarketplaces // null) == null
    and .env == {"MINE":"1"} and (.hooks.SessionStart // null) == null
    and ([.hooks.PreToolUse[]?.hooks[].command] == ["own-hook"])
    and .enabledPlugins["profile@x"] == false' "$(lf "$wt")" >/dev/null \
  && pass "--strip removes every himmel key and keeps the rest, enabledPlugins included" || fail "--strip removes every himmel key and keeps the rest" "rc=$rc $(cat "$(lf "$wt")")"
wt=$(new_wt wt-strip-grants)
printf '{"permissions":{"allow":["Bash(mine:*)"]}}\n' > "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1; bash "$SEED" --strip "$wt" >/dev/null 2>&1
jq -e '.permissions.allow == ["Bash(mine:*)"] and (.statusLine // null) == null and (.hooks // null) == null and (.env // null) == null' "$(lf "$wt")" >/dev/null \
  && pass "--strip leaves the grants" || fail "--strip leaves the grants" "$(cat "$(lf "$wt")")"

grants="$work/grants-primary"; mkdir -p "$grants/.claude"
printf '{"permissions":{"allow":["Bash(x:*)"]},"enabledPlugins":{"a@b":true},"statusLine":{"type":"command","command":"my-bar"}}\n' > "$grants/.claude/settings.local.json"
wt=$(new_wt wt-nothing)
bash "$SEED" "$grants" "$wt" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -e "$(lf "$wt")" ] && pass "a primary with no himmel key seeds nothing" || fail "a primary with no himmel key seeds nothing" "rc=$rc"
wt=$(new_wt wt-noprimary)
bash "$SEED" "$work/does-not-adopt" "$wt" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -e "$(lf "$wt")" ] && pass "a primary with no local file seeds nothing" || fail "a primary with no local file seeds nothing" "rc=$rc"
wt=$(new_wt wt-badjson); echo '{nope' > "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ "$(cat "$(lf "$wt")")" = '{nope' ] && pass "an unreadable worktree file is refused and left as it is" || fail "an unreadable worktree file is refused" "rc=$rc"

wt=$(new_wt wt-dropped-event)
printf '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash \\"/old/scripts/hooks/end-session-wiki.sh\\""},{"type":"command","command":"own-end"}]}]}}\n' > "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1
jq -e '[.hooks.SessionEnd[]?.hooks[].command] == ["own-end"]' "$(lf "$wt")" >/dev/null \
  && pass "a himmel hook the primary no longer has is removed, the worktree's own hook kept" || fail "a dropped himmel hook is removed" "$(cat "$(lf "$wt")")"

outside="$work/outside"; mkdir -p "$outside" "$work/wt-linked"; ln -s "$outside" "$work/wt-linked/.claude"
bash "$SEED" "$primary" "$work/wt-linked" >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ ! -e "$outside/settings.local.json" ] && pass "a symlinked .claude folder is refused, nothing written through it" || fail "a symlinked .claude folder is refused" "rc=$rc"
printf '{"statusLine":{"type":"command","command":"scripts/statusline/bin/statusline.sh"}}\n' > "$outside/settings.local.json"
before=$(cat "$outside/settings.local.json")
bash "$SEED" --strip "$work/wt-linked" >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ "$(cat "$outside/settings.local.json")" = "$before" ] && pass "--strip refuses a symlinked .claude folder" || fail "--strip refuses a symlinked .claude folder" "rc=$rc"

wt=$(new_wt wt-file-link); mkdir -p "$work/outside-dir"; ln -s "$work/outside-dir" "$(lf "$wt")"
bash "$SEED" "$primary" "$wt" >/dev/null 2>&1; rc=$?
[ "$rc" != 0 ] && [ -z "$(ls -A "$work/outside-dir")" ] && pass "a local file symlinked to a folder is refused, nothing written into it" || fail "a local file symlinked to a folder is refused" "rc=$rc $(ls -A "$work/outside-dir")"

keys=$(bash "$SEED" --print-keys 2>/dev/null)
jq -e '(.env | index("HANDOVER_DIR") != null and index("HIMMEL_REPO") != null and index("LUNA_VAULT_PATH") != null)
  and (.hooks.PreToolUse | contains("block-read-secrets"))' <<<"$keys" >/dev/null 2>&1 \
  && pass "--print-keys names the owned set" || fail "--print-keys names the owned set" "$keys"
sl=$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_UNWIRE_SL_PAT"' _ "$W/scripts/lib/unwire-statusline.sh")
[ "$(jq -r .statusLine <<<"$keys" 2>/dev/null)" = "$sl" ] && pass "the statusLine pattern equals unwire-statusline's" || fail "the statusLine pattern equals unwire-statusline's"

adopted="$work/adopted"; mkdir -p "$adopted"; git -C "$adopted" init -q; git -C "$adopted" commit -q --allow-empty -m init
core_bin="$work/bin"
build_hermetic_bin "$core_bin" bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find env touch ls readlink realpath tee \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" || die "hermetic bin"
nd="$work/nodebin"; mkdir -p "$nd"; ln -s "$(command -v node)" "$nd/node"
printf '#!/usr/bin/env bash\nexit 0\n' > "$nd/npm"; chmod +x "$nd/npm"
rest=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
git -C "$adopted" worktree add -q "$work/old-wt" -b old >/dev/null 2>&1 || die "old worktree"
git -C "$adopted" worktree add -q "$work/reused" -b reused >/dev/null 2>&1 || die "reused worktree"
rm -rf "$work/reused"; mkdir -p "$work/reused"; echo unrelated > "$work/reused/file"
( cd "$adopted" && CDPATH=. COPY_SRC="$SEED" PATH="$nd:$core_bin:$rest" env -u CLAUDECODE bash "$W/scripts/adopt.sh" --scope project --target "$adopted" --profile core --skip-hooks ) >"$work/adopt.log" 2>&1 \
  || { cat "$work/adopt.log" >&2; die "adopt failed"; }
alf="$(lf "$adopted")"
[ "$(trio_n "$adopted")" = 3 ] || die "adopt left no trio in $alf"
[ "$(trio_n "$work/old-wt" 2>/dev/null)" = 3 ] && jq -e .statusLine "$(lf "$work/old-wt")" >/dev/null \
  && pass "adopt re-seeds an existing worktree" || fail "adopt re-seeds an existing worktree" "$(tail -5 "$work/adopt.log")"
[ ! -e "$work/reused/.claude" ] && pass "adopt writes nothing into a stale worktree path that another folder reuses" || fail "adopt wrote into a reused stale path"
cmp -s "$W/scripts/worktree.sh" "$adopted/scripts/worktree.sh" && pass "an inherited COPY_SRC does not change what adopt copies" || fail "an inherited COPY_SRC changed an adopted file"
copy="$adopted/scripts/lib/seed-worktree-local.sh"
[ -x "$copy" ] && pass "adopt ships the seed script" || fail "adopt ships the seed script"
wt=$(new_wt wt-adopter)
isolated=$(scrub_path "$PATH" node npm bun claude)
env -u HIMMEL_REPO PATH="$core_bin:$isolated" bash "$copy" "$adopted" "$wt" >"$work/o" 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(trio_n "$wt" 2>/dev/null)" = 3 ] && pass "the adopter's copy seeds with no himmel tree on PATH or HIMMEL_REPO" \
  || fail "the adopter's copy seeds with no himmel tree on PATH or HIMMEL_REPO" "rc=$rc $(cat "$work/o")"
[ ! -e "$adopted/scripts/lib/wire-pretooluse-hooks.sh" ] && pass "control: the adopter tree has no hook-set source to fall back to" || fail "control: the adopter tree has a hook-set source"

dry_adopt() { ( cd "$adopted" && PATH="$nd:$core_bin:$rest" env -u CLAUDECODE bash "$W/scripts/adopt.sh" --scope project --target "$adopted" --profile core --skip-hooks --dry-run ) 2>&1; }
replace_line='would replace scripts/lib/seed-worktree-local.sh '
out=$(dry_adopt); rc=$?
[ "$rc" = 0 ] && ! grep -qF "$replace_line" <<<"$out" && pass "a dry run on an adopted sandbox reports no replacement of the seed script" \
  || fail "a dry run on an adopted sandbox reports no replacement of the seed script" "rc=$rc $(grep -F "$replace_line" <<<"$out")"
cp "$copy" "$work/seed.installed" && cp "$SEED" "$copy" || die "swap the installed seed script"
out=$(dry_adopt); rc=$?
[ "$rc" = 0 ] && grep -qF "$replace_line" <<<"$out" && pass "a dry run reports a replacement when the installed copy is the raw source" \
  || fail "a dry run reports a replacement when the installed copy is the raw source" "rc=$rc"
cp "$work/seed.installed" "$copy" || die "restore the installed seed script"

( cd "$adopted" && git add -A >/dev/null 2>&1; git commit -q --no-verify -m install >/dev/null 2>&1 || true )
if ( cd "$adopted" && PATH="$nd:$core_bin:$rest" bash scripts/worktree.sh feat/seeded --no-install ) >"$work/wtsh.log" 2>&1; then
  made="$adopted/.claude/worktrees/feat+seeded"
  [ "$(trio_n "$made" 2>/dev/null)" = 3 ] && pass "the adopted sandbox's worktree.sh makes a worktree with the trio" \
    || fail "the adopted sandbox's worktree.sh makes a worktree with the trio" "$(cat "$(lf "$made")" 2>&1 | head -c 300)"
else
  fail "the adopted sandbox's worktree.sh runs" "$(tail -5 "$work/wtsh.log")"
fi

every="$work/every"; mkdir -p "$every"; git -C "$every" init -q; git -C "$every" commit -q --allow-empty -m init
git -C "$every" worktree add -q "$work/every-wt" -b old >/dev/null 2>&1 || die "all-profile worktree"
( cd "$every" && PATH="$nd:$core_bin:$rest" env -u CLAUDECODE bash "$W/scripts/adopt.sh" --scope project --target "$every" --profile all --luna-target "$work/vault" --skip-hooks ) >"$work/all.log" 2>&1 \
  || { cat "$work/all.log" >&2; die "adopt --profile all failed"; }
sessionend_n() { jq '[.hooks.SessionEnd[]?.hooks[].command | select(test("end-session-wiki"))] | length' "$(lf "$1")" 2>/dev/null; }
[ "$(sessionend_n "$every")" = 1 ] || die "control: a --profile all adopt left no SessionEnd hook in the primary"
[ "$(sessionend_n "$work/every-wt")" = 1 ] && pass "a first --profile all adopt gives an existing worktree the SessionEnd hook" \
  || fail "a first --profile all adopt gives an existing worktree the SessionEnd hook" "$(jq -c .hooks "$(lf "$work/every-wt")" 2>&1 | head -c 300)"

main="$work/main-co"; mkdir -p "$main/.claude"; git -C "$main" init -q; git -C "$main" commit -q --allow-empty -m init
printf '{"env":{"HANDOVER_DIR":"/mains-own"}}\n' > "$(lf "$main")"
git -C "$main" worktree add -q "$work/linked-target" -b linked >/dev/null 2>&1 || die "linked target"
( cd "$work/linked-target" && PATH="$nd:$core_bin:$rest" env -u CLAUDECODE bash "$W/scripts/adopt.sh" --scope project --target "$work/linked-target" --profile core --skip-hooks ) >"$work/linked.log" 2>&1 \
  || { cat "$work/linked.log" >&2; die "adopt of a linked worktree failed"; }
[ "$(jq -cS . "$(lf "$main")")" = '{"env":{"HANDOVER_DIR":"/mains-own"}}' ] \
  && pass "adopting a linked worktree leaves the main checkout's local file as it was" || fail "adopting a linked worktree rewrote the main checkout" "$(jq -c . "$(lf "$main")" | head -c 300)"

tree="$work/himtree"; mkdir -p "$tree"
git -C "$W" ls-files -z --cached | while IFS= read -r -d '' f; do [ -L "$W/$f" ] || printf '%s\0' "$f"; done \
  | tar -C "$W" --null -cf - -T - | tar -C "$tree" -xf - || die "copy the himmel tree"
cp "$W/scripts/adopt.sh" "$tree/scripts/adopt.sh"; cp "$SEED" "$tree/scripts/lib/seed-worktree-local.sh"
git -C "$tree" init -q; git -C "$tree" add -A; git -C "$tree" commit -q --no-verify -m tree
git -C "$tree" worktree add -q "$work/himtree-wt" -b old >/dev/null 2>&1 || die "himmel tree worktree"
( cd "$tree" && PATH="$nd:$core_bin:$rest" env -u CLAUDECODE bash "$tree/scripts/adopt.sh" --scope project --target "$tree" --profile core --skip-hooks ) >"$work/tree.log" 2>&1 \
  || { cat "$work/tree.log" >&2; die "adopt of the himmel tree failed"; }
jq -e '.statusLine.command | test("claude-hud")' "$(lf "$work/himtree-wt")" >/dev/null 2>&1 \
  && pass "adopting the himmel tree re-seeds its existing worktrees" || fail "adopting the himmel tree re-seeds its existing worktrees" "$(tail -5 "$work/tree.log")"

wt=$(new_wt wt-race)
printf '{"env":{"MINE":"1"}}\n' > "$(lf "$wt")"
shim="$work/shim"; mkdir -p "$shim"
real_mktemp=$(command -v mktemp)
# shellcheck disable=SC2016  # the shim's body, written literally
printf '#!/usr/bin/env bash\ncase "$1" in *.seed.XXXXXX) printf %s > "${1%%.seed.XXXXXX}" ;; esac\nexec %s "$@"\n' \
  "'{\"env\":{\"MINE\":\"2\"}}'" "$real_mktemp" > "$shim/mktemp"; chmod +x "$shim/mktemp"
PATH="$shim:$PATH" bash "$SEED" "$primary" "$wt" >"$work/o" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -qF 'changed while seeding' "$work/o" && [ "$(jq -c . "$(lf "$wt")")" = '{"env":{"MINE":"2"}}' ] \
  && [ -z "$(find "$wt/.claude" -name '*.seed.*')" ] \
  && pass "a file changed between the read and the write is refused and keeps the change" \
  || fail "a file changed between the read and the write is refused" "rc=$rc $(cat "$work/o") $(cat "$(lf "$wt")")"

echo "fails=$fails"
[ "$fails" = 0 ]
