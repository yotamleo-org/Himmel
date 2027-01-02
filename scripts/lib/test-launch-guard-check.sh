#!/usr/bin/env bash
# scripts/lib/test-launch-guard-check.sh - suite for scripts/lib/launch-guard-check.sh
# (and launch-guard-p.mjs).
# shellcheck disable=SC2015,SC2016  # `A && ok || fail` is the suite's check idiom; node -e bodies are literal
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(cd "$HERE/../.." && pwd)"
CHECK="$W/scripts/lib/launch-guard-check.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/launch-guard-test.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }

NODE="$(command -v node)"
BASH_BIN="$(command -v bash)"
export HOME="$tmp/home"; mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset CLAUDE_USER_SETTINGS GIT_DIR UNGUARDED_LAUNCH_OK HANDOVER_DIR
CFG="$tmp/cfg"; mkdir -p "$CFG"; printf '{}\n' > "$CFG/settings.json"
unset HIMMELCTL_CACHE_DIR

run() {
  local d="$1"; shift
  OUT="$(/usr/bin/env HOME="$HOME" CLAUDE_CONFIG_DIR="$CFG" HIMMEL_REPO="$W" \
    "$@" "$BASH_BIN" "$CHECK" "$d" 2>/dev/null)"
  RC=$?
}
expect() {
  [ "$RC" = "$2" ] && [ "$OUT" = "$3" ] && pass "$1" || fail "$1" "rc=$RC out=[$OUT] want rc=$2 out=[$3]"
}

mkrepo() {
  mkdir -p "$1" && git -C "$1" init -q -b main && git -C "$1" commit -q --allow-empty -m init
}
mkdir -p "$tmp/state"
list_repo() {
  "$NODE" "$W/scripts/himmelctl/lib/state.js" add-target "$1" >/dev/null 2>"$tmp/list.err" || fail "list $1" "$(cat "$tmp/list.err")"
}
mkadopted() { mkdir -p "$1" && cp -a "$tmp/adopted-src/." "$1/"; }
unlisted() { printf 'not a given scope: %s (run himmelctl migrate-scopes --adopt %s, or adopt it at project scope)' "$1" "$1"; }
mkhimmel() {
  mkdir -p "$1/scripts/hooks" "$1/.claude"
  printf '%s\n' 'process.exit(0)' > "$1/scripts/hooks/wire-hook-bash.mjs"
  cp "$2" "$1/.claude/settings.json"
  git -C "$1" init -q -b main && git -C "$1" add -A && git -C "$1" commit -q -m init
}
CHAIN_DIFF="himmel hook chain differs from main (rebase onto main, or launch with UNGUARDED_LAUNCH_OK=1)"
mkanchor() {
  mkdir -p "$1/scripts/hooks" "$1/scripts/lib" "$1/scripts/guardrails" "$1/scripts/himmel" "$1/.claude"
  cp "$2" "$1/scripts/hooks/wire-hook-bash.mjs"
  cp -R "$W/scripts/himmel/phase" "$W/scripts/himmel/phase-share.mjs" "$W/scripts/himmel/phase-entry.sh" "$1/scripts/himmel/"
  cp "$W/scripts/lib/settings-lock.mjs" "$W/scripts/lib/config-audit.cjs" "$1/scripts/lib/"
  cp "$W/scripts/guardrails/lib.sh" "$1/scripts/guardrails/"
  cp "$PARTIAL" "$1/.claude/settings.json"
  git -C "$1" init -q -b main && git -C "$1" add -A && git -C "$1" commit -q -m old-inventory
}
newinv() {
  cp "$GOOD" "$1/.claude/settings.json"
  git -C "$1" commit -q -am new-inventory
  git -C "$1" update-ref refs/remotes/origin/main "$(git -C "$1" rev-parse main)"
}

GOOD="$W/.claude/settings.json"
PARTIAL="$tmp/partial-settings.json"
"$NODE" -e '
const fs=require("fs");const s=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));
s.hooks.PreToolUse.shift();fs.writeFileSync(process.argv[2],JSON.stringify(s,null,2)+"\n");' "$GOOD" "$PARTIAL"

. "$W/scripts/lib/hermetic-path.sh"
core_bin="$tmp/core-bin"; node_dir="$tmp/node-bin"
build_hermetic_bin "$core_bin" bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail \
  basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find env touch ls readlink realpath tee \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" || fail "fixture: hermetic bin"
mkdir -p "$node_dir" && ln -s "$NODE" "$node_dir/node" || fail "fixture: link node"
cat > "$core_bin/claude" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "2.1.357 (Claude Code)"; fi
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  jq -r '.enabledPlugins | keys[]' "$W/docs/setup/settings-template.json"
fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
chmod +x "$core_bin/claude" "$core_bin/npm"
mkdir -p "$tmp/adopted-src" && git -C "$tmp/adopted-src" init -q -b main \
  && git -C "$tmp/adopted-src" commit -q --allow-empty -m init || fail "fixture: adopted-src"
( cd "$tmp/adopted-src" && /usr/bin/env -u HIMMEL_REPO -u LUNA_VAULT_PATH CLAUDE_CONFIG_DIR="$CFG" \
    HIMMEL_PROVENANCE_DIR="$tmp/prov" HIMMEL_LUNA_CONFIG_PATH="$tmp/luna-config.json" \
    PATH="$node_dir:$core_bin:$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)" \
    "$BASH_BIN" "$W/scripts/adopt.sh" --profile core --scope project --target "$tmp/adopted-src" ) >"$tmp/adopt.log" 2>&1 \
  || { cat "$tmp/adopt.log" >&2; fail "fixture: real adopt"; }

OUT="$("$BASH_BIN" "$CHECK" 2>/dev/null)"; RC=$?; expect "usage_no_arg" 2 ""
run "$tmp/does-not-exist"; expect "usage_missing_dir" 2 ""

mkdir -p "$tmp/scratch"
run "$tmp/scratch"; expect "scratch_non_git" 1 "not a git work tree"

mkrepo "$tmp/unreg"
run "$tmp/unreg"; expect "unlisted_repo_refused" 1 "$(unlisted "$tmp/unreg")"

mkrepo "$tmp/luna"; : > "$tmp/luna/.single-writer"; printf '{"template":"luna-second-brain"}\n' > "$tmp/luna/.vault-template.json"
run "$tmp/luna" HANDOVER_DIR="$tmp/state"; expect "luna_no_handover_dir" 1 "single-writer state repo"
git -C "$tmp/luna" worktree add -q "$tmp/luna-wt" -b wt >/dev/null 2>&1
run "$tmp/luna-wt" HANDOVER_DIR="$tmp/state"; expect "luna_linked_worktree" 1 "single-writer state repo"

mkadopted "$tmp/personal"; : > "$tmp/personal/.single-writer"; list_repo "$tmp/personal"
run "$tmp/personal" HANDOVER_DIR="$tmp/state"; expect "personal_single_writer_repo_passes" 0 "guarded: project $tmp/personal"
run "$tmp/personal"; expect "personal_single_writer_repo_handover_dir_unset_passes" 0 "guarded: project $tmp/personal"
mkrepo "$tmp/sw-obsidian"; : > "$tmp/sw-obsidian/.single-writer"; mkdir "$tmp/sw-obsidian/.obsidian"
run "$tmp/sw-obsidian" HANDOVER_DIR="$tmp/state"; expect "unstamped_obsidian_vault_refused" 1 "single-writer state repo"
mkrepo "$tmp/sw-holds-root"; : > "$tmp/sw-holds-root/.single-writer"; mkdir "$tmp/sw-holds-root/handovers"
run "$tmp/sw-holds-root" HANDOVER_DIR="$tmp/sw-holds-root/handovers"; expect "handover_root_inside_repo_refused" 1 "single-writer state repo"
run "$tmp/sw-holds-root" HANDOVER_DIR="$tmp/sw-holds-root"; expect "handover_root_is_repo_refused" 1 "single-writer state repo"
run "$tmp/personal" HANDOVER_DIR="$tmp/no-such-handover-dir"; expect "handover_root_unresolvable_refused" 1 "single-writer state repo"
mkadopted "$tmp/stamp-only"; printf '{}\n' > "$tmp/stamp-only/.vault-template.json"; list_repo "$tmp/stamp-only"
run "$tmp/stamp-only"; expect "vault_stamp_without_single_writer_passes" 0 "guarded: project $tmp/stamp-only"

mkadopted "$tmp/adopter"; list_repo "$tmp/adopter"
before="$(git -C "$tmp/adopter" status --porcelain)"
run "$tmp/adopter"; expect "listed non-himmel project with a real adopt's chain passes" 0 "guarded: project $tmp/adopter"
mkadopted "$tmp/notlisted"
run "$tmp/notlisted"; expect "unlisted_project_with_the_same_chain_refused" 1 "$(unlisted "$tmp/notlisted")"
mkrepo "$tmp/nochain"; list_repo "$tmp/nochain"
run "$tmp/nochain"; expect "listed_without_chain_refused" 1 "adopted chain differs: re-run adopt"

broken() { rm -rf "$tmp/adopter"; mkadopted "$tmp/adopter"; }
jset() { jq "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
SH="$tmp/adopter/.claude/settings.json"; LO="$tmp/adopter/.claude/settings.local.json"
broken; jset "$SH" '(.hooks.PreToolUse[].hooks[].command) |= . + " "'
run "$tmp/adopter"; expect "changed_command_refused" 1 "adopted chain differs: re-run adopt"
broken; jset "$SH" '(.hooks.PreToolUse[].matcher) |= "Bash"'
run "$tmp/adopter"
case "$RC:$OUT" in "1:matcher for "*": re-run adopt --repair-matchers") pass "short_matcher_refused" ;; *) fail "short_matcher_refused" "rc=$RC out=[$OUT]" ;; esac
broken; jset "$SH" 'del(.hooks.PreToolUse[].hooks[].type)'
run "$tmp/adopter"; expect "hook_without_command_type_refused" 1 "adopted chain differs: re-run adopt"
broken; mkdir -p "$HOME/cfg-tilde" && printf '{}\n' > "$HOME/cfg-tilde/settings.json"
run "$tmp/adopter" CLAUDE_CONFIG_DIR='~/cfg-tilde'; expect "tilde_config_dir_passes" 0 "guarded: project $tmp/adopter"
broken; : > "$tmp/adopter/scripts/hooks/block-read-secrets.sh"
run "$tmp/adopter"; expect "empty_script_refused" 1 "guard script missing: re-run adopt"
broken; rm "$tmp/adopter/scripts/hooks/block-read-secrets.sh"
run "$tmp/adopter"; expect "missing_script_refused" 1 "guard script missing: re-run adopt"
for gone in scripts/hooks/lib/project-check.sh scripts/hooks/lib/project-check.js scripts/lib/resolve-node.sh; do
  broken; rm "$tmp/adopter/$gone"
  run "$tmp/adopter"; expect "missing_${gone##*/}_refused" 1 "guard script missing: re-run adopt"
done
broken; mkdir -p "$tmp/clone" && cp -R "$W/scripts" "$tmp/clone/" && jset "$LO" "(.. | strings) |= gsub(\"$W/\"; \"$tmp/clone/\")"
run "$tmp/adopter" HIMMEL_REPO="$tmp/clone"; expect "whole_second_clone_passes" 0 "guarded: project $tmp/adopter"
for gone in guardrail-skip-in-himmel.js block-read-secrets.sh; do
  mv "$tmp/clone/scripts/hooks/$gone" "$tmp/held"
  run "$tmp/adopter" HIMMEL_REPO="$tmp/clone"; expect "clone_without_${gone%.*}_refused" 1 "guard script missing: re-run adopt"
  mv "$tmp/held" "$tmp/clone/scripts/hooks/$gone"
done
broken; printf '{}\n' > "$LO"
run "$tmp/adopter"; expect "missing_trio_refused" 1 "anchor guard trio missing from the local file: re-run adopt"
broken; jset "$LO" '.disableAllHooks = true'
run "$tmp/adopter"; expect "disable_all_hooks_refused" 1 "hooks disabled in $LO"
broken; printf '{not json' > "$LO"
run "$tmp/adopter"; expect "malformed_layer_refused" 1 "settings layer unreadable: $LO"
broken

NOBIN="$tmp/nobin"; mkdir -p "$NOBIN"
for c in git bash dirname; do ln -s "$(command -v "$c")" "$NOBIN/$c"; done
run "$tmp/adopter" PATH="$NOBIN"; expect "node_absent" 1 "node not on PATH"

mkhimmel "$tmp/himmel-partial" "$PARTIAL"
run "$tmp/himmel-partial"; expect "himmel_partial_chain_refused" 1 "himmel hook chain differs from main (rebase onto main, or launch with UNGUARDED_LAUNCH_OK=1)"

mkhimmel "$tmp/stubbed" "$PARTIAL"
run "$tmp/stubbed"
[ "$RC" = 1 ] && [ "$OUT" = "himmel hook chain differs from main (rebase onto main, or launch with UNGUARDED_LAUNCH_OK=1)" ] && [ ! -e "$tmp/stubbed/.claude/settings.json.lock" ] \
  && pass "candidate_checker_stubbed" \
  ||fail "candidate_checker_stubbed" "rc=$RC out=[$OUT] lock=$(ls "$tmp/stubbed/.claude" 2>&1)"

run "$W"; expect "himmel_checkout_passes" 0 "guarded: project $W"
OUT="$(/usr/bin/env -u HIMMEL_REPO HOME="$HOME" CLAUDE_CONFIG_DIR="$CFG" \
  "$BASH_BIN" "$CHECK" "$W" 2>/dev/null)"; RC=$?
expect "default_anchor_without_himmel_repo" 0 "guarded: project $W"
mkdir -p "$tmp/emptyanchor"
run "$tmp/adopter" HIMMEL_REPO="$tmp/emptyanchor"
expect "anchor_lib_unreadable" 1 "anchor lib unreadable: $tmp/emptyanchor/scripts/guardrails/lib.sh"

mkhimmel "$tmp/pmain" "$GOOD"
git -C "$tmp/pmain" worktree add -q "$tmp/pmain-wt" -b wt >/dev/null 2>&1
cp "$PARTIAL" "$tmp/pmain/.claude/settings.json"
run "$tmp/pmain-wt"; expect "worktree_of_main_passes" 0 "guarded: project $tmp/pmain-wt"
mkhimmel "$tmp/rmain" "$PARTIAL"
git -C "$tmp/rmain" worktree add -q "$tmp/rmain-wt" -b wt >/dev/null 2>&1
cp "$GOOD" "$tmp/rmain/.claude/settings.json"
run "$tmp/rmain-wt"; expect "primary_complete_worktree_partial" 1 "himmel hook chain differs from main (rebase onto main, or launch with UNGUARDED_LAUNCH_OK=1)"

REAL_CHECKER="$W/scripts/hooks/wire-hook-bash.mjs"
mkanchor "$tmp/hm" "$REAL_CHECKER"
git -C "$tmp/hm" worktree add -q "$tmp/hm-wt" -b wt >/dev/null 2>&1
newinv "$tmp/hm"
git -C "$tmp/hm" worktree add -q "$tmp/hm-wt-new" -b wt-new >/dev/null 2>&1
run "$tmp/hm-wt" HIMMEL_REPO="$tmp/hm"
expect "worktree_before_inventory_change_passes" 0 "guarded: project $tmp/hm-wt"
run "$tmp/hm-wt-new" HIMMEL_REPO="$tmp/hm"
expect "worktree_after_inventory_change_passes" 0 "guarded: project $tmp/hm-wt-new"
git -C "$tmp/hm-wt-new" show HEAD:.claude/settings.json \
  | "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);j.hooks.PreToolUse.pop();process.stdout.write(JSON.stringify(j,null,2)+"\n")})' \
  > "$tmp/hm-wt-new/.claude/settings.json"
git -C "$tmp/hm-wt-new" commit -q -am "branch edits settings"
run "$tmp/hm-wt-new" HIMMEL_REPO="$tmp/hm"; expect "branch_edits_settings_refused" 1 "$CHAIN_DIFF"
git -C "$tmp/hm" worktree add -q "$tmp/hm-wt-late" -b wt-late >/dev/null 2>&1
cp "$PARTIAL" "$tmp/hm-wt-late/.claude/settings.json"
run "$tmp/hm-wt-late" HIMMEL_REPO="$tmp/hm"; expect "old_blob_before_merge_base_refused" 1 "$CHAIN_DIFF"

wire_hooks() {
  local f="$1"; shift
  "$NODE" -e '
const fs=require("fs");const [f,...names]=process.argv.slice(1);const s=JSON.parse(fs.readFileSync(f,"utf8"));
const P="$CLAUDE_PROJECT_DIR/scripts/hooks/";
const R="\"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\"";
const wired=(n)=>`if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then command -p sh "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ${R} "${P}${n}"; else node ${R} "${P}${n}"; fi`;
const CH=/--chain (--entry-timeout-s=[1-9][0-9]* )?"/g;
const chain=s.hooks.PreToolUse.flatMap((g)=>g.hooks).find((h)=>/--chain (--entry-timeout-s=[1-9][0-9]* )?"/.test(String(h.command)));
for (const n of names) {
  chain.command=chain.command.replace(CH,(m,o)=>`--chain ${o||""}"${P}${n}" "`);
  s.hooks.PreToolUse.push({matcher:"Bash",hooks:[{type:"command",command:wired(n)}]});
}
fs.writeFileSync(f,JSON.stringify(s,null,2)+"\n");' "$f" "$@"
}
addhook_wt() {
  git -C "${2:-$tmp/hm}" worktree add -q "$tmp/$1" -b "$1" >/dev/null 2>&1 \
    && printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/$1/scripts/hooks/new-guard.sh" \
    && chmod 755 "$tmp/$1/scripts/hooks/new-guard.sh" \
    && wire_hooks "$tmp/$1/.claude/settings.json" new-guard.sh \
    && git -C "$tmp/$1" add -A && git -C "$tmp/$1" commit -q -m "add new-guard hook" \
    || fail "fixture: $1"
}
addhook_wt add-hook
run "$tmp/add-hook" HIMMEL_REPO="$tmp/hm"; expect "branch_adds_hook_passes" 0 "guarded: project $tmp/add-hook"
addhook_wt add-hook-gone; rm "$tmp/add-hook-gone/scripts/hooks/new-guard.sh" || fail "fixture: add-hook-gone"
run "$tmp/add-hook-gone" HIMMEL_REPO="$tmp/hm"; expect "added_hook_file_absent_refused" 1 "$CHAIN_DIFF"
addhook_wt add-hook-noexec; chmod 644 "$tmp/add-hook-noexec/scripts/hooks/new-guard.sh" || fail "fixture: add-hook-noexec"
run "$tmp/add-hook-noexec" HIMMEL_REPO="$tmp/hm"; expect "added_hook_not_executable_refused" 1 "$CHAIN_DIFF"
addhook_wt add-hook-drop
"$NODE" -e '
const fs=require("fs");const f=process.argv[1];const s=JSON.parse(fs.readFileSync(f,"utf8"));
s.hooks.PreToolUse.shift();fs.writeFileSync(f,JSON.stringify(s,null,2)+"\n");' "$tmp/add-hook-drop/.claude/settings.json" \
  && git -C "$tmp/add-hook-drop" commit -q -am "drop an owned hook" \
  || fail "fixture: add-hook-drop"
run "$tmp/add-hook-drop" HIMMEL_REPO="$tmp/hm"; expect "added_hook_with_owned_hook_dropped_refused" 1 "$CHAIN_DIFF"
addhook_wt add-hook-ghost
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/add-hook-ghost/scripts/hooks/ghost-guard.sh" \
  && chmod 755 "$tmp/add-hook-ghost/scripts/hooks/ghost-guard.sh" \
  && wire_hooks "$tmp/add-hook-ghost/.claude/settings.json" ghost-guard.sh \
  || fail "fixture: add-hook-ghost"
run "$tmp/add-hook-ghost" HIMMEL_REPO="$tmp/hm"; expect "hook_outside_diff_and_chain_refused" 1 "$CHAIN_DIFF"
scaffold_token() {
  local worktree="$1" after_words="$2"
  "$NODE" -e '
const fs=require("fs");const [f,at]=process.argv.slice(1);const s=JSON.parse(fs.readFileSync(f,"utf8"));
const chain=s.hooks.PreToolUse.flatMap((g)=>g.hooks).find((h)=>/--chain (--entry-timeout-s=[1-9][0-9]* )?"/.test(String(h.command)));
chain.command=chain.command.replace(`${at} `,`${at} "$CLAUDE_PROJECT_DIR/scripts/hooks/new-guard.sh" `);
fs.writeFileSync(f,JSON.stringify(s,null,2)+"\n");' "$worktree/.claude/settings.json" "$after_words" \
    && git -C "$worktree" commit -q -am "added hook in the chain scaffold" \
    || fail "fixture: scaffold $worktree"
}
for row in "then:then" "else:else" "sh:-p sh"; do
  wt="add-hook-scaffold-${row%%:*}"
  addhook_wt "$wt"; scaffold_token "$tmp/$wt" "${row#*:}"
  run "$tmp/$wt" HIMMEL_REPO="$tmp/hm"; expect "added_hook_after_${row%%:*}_in_chain_scaffold_refused" 1 "$CHAIN_DIFF"
done
addhook_wt add-owned-hook
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/add-owned-hook/scripts/hooks/block-edit-on-main.sh" \
  && chmod 755 "$tmp/add-owned-hook/scripts/hooks/block-edit-on-main.sh" \
  && git -C "$tmp/add-owned-hook" add -A && git -C "$tmp/add-owned-hook" commit -q -m "add a hook main also owns" \
  || fail "fixture: add-owned-hook"
run "$tmp/add-owned-hook" HIMMEL_REPO="$tmp/hm"; expect "branch_adds_anchor_owned_hook_passes" 0 "guarded: project $tmp/add-owned-hook"
set_ceiling() {
  "$NODE" -e '
const fs=require("fs");const [f,sec,t]=process.argv.slice(1);const s=JSON.parse(fs.readFileSync(f,"utf8"));
const h=s.hooks.PreToolUse.flatMap((g)=>g.hooks).find((x)=>/--chain (--entry-timeout-s=[1-9][0-9]* )?"/.test(String(x.command)));
h.command=h.command.replace(/--chain (--entry-timeout-s=[1-9][0-9]* )?"/g,`--chain --entry-timeout-s=${sec} "`);h.timeout=Number(t);
fs.writeFileSync(f,JSON.stringify(s,null,2)+"\n");' "$@"
}
mkanchor "$tmp/hmo" "$REAL_CHECKER"
cp "$GOOD" "$tmp/hmo/.claude/settings.json" && set_ceiling "$tmp/hmo/.claude/settings.json" 180 192 \
  && git -C "$tmp/hmo" commit -q -am declared-ceiling \
  && git -C "$tmp/hmo" update-ref refs/remotes/origin/main "$(git -C "$tmp/hmo" rev-parse main)" \
  || fail "fixture: declared-ceiling anchor"
addhook_wt add-hook-ceiling "$tmp/hmo"
run "$tmp/add-hook-ceiling" HIMMEL_REPO="$tmp/hmo"; expect "declared_ceiling_chain_adds_hook_passes" 0 "guarded: project $tmp/add-hook-ceiling"
addhook_wt add-hook-ceiling-60 "$tmp/hmo"
set_ceiling "$tmp/add-hook-ceiling-60/.claude/settings.json" 180 60 \
  && git -C "$tmp/add-hook-ceiling-60" commit -q -am "ceiling above its timeout" || fail "fixture: add-hook-ceiling-60"
run "$tmp/add-hook-ceiling-60" HIMMEL_REPO="$tmp/hmo"; expect "declared_ceiling_above_timeout_refused" 1 "$CHAIN_DIFF"
addhook_wt add-hook-ceiling-180 "$tmp/hmo"
set_ceiling "$tmp/add-hook-ceiling-180/.claude/settings.json" 180 180 \
  && git -C "$tmp/add-hook-ceiling-180" commit -q -am "no time left for the starter" || fail "fixture: add-hook-ceiling-180"
run "$tmp/add-hook-ceiling-180" HIMMEL_REPO="$tmp/hmo"; expect "chain_without_time_for_the_starter_refused" 1 "$CHAIN_DIFF"
mkanchor "$tmp/hm-norefs" "$REAL_CHECKER"; git -C "$tmp/hm-norefs" branch -m trunk
run "$tmp/hm-norefs" HIMMEL_REPO="$tmp/hm-norefs"; expect "no_main_ref_refused" 1 "$CHAIN_DIFF"
printf '%s\n' 'export function rewriteSettingsText(){ throw new Error("unknown hook entry"); }' > "$tmp/throwing-checker.mjs"
mkanchor "$tmp/oa" "$tmp/throwing-checker.mjs"
git -C "$tmp/oa" worktree add -q "$tmp/oa-wt" -b wt >/dev/null 2>&1
newinv "$tmp/oa"
cp "$GOOD" "$tmp/oa-wt/.claude/settings.json"
run "$tmp/oa-wt" HIMMEL_REPO="$tmp/oa"; expect "newer_settings_older_anchor" 0 "guarded: project $tmp/oa-wt"
cp "$PARTIAL" "$tmp/oa-wt/.claude/settings.json"; printf ' ' >> "$tmp/oa-wt/.claude/settings.json"
run "$tmp/oa-wt" HIMMEL_REPO="$tmp/oa"; expect "unlisted_settings_older_anchor_refused" 1 "$CHAIN_DIFF"
git -C "$tmp/hm" update-ref -d refs/remotes/origin/main
run "$tmp/hm-wt" HIMMEL_REPO="$tmp/hm"; expect "main_fallback_when_no_origin_main" 0 "guarded: project $tmp/hm-wt"

run "$W/scripts"; expect "subdir_launch_refused" 1 "not a git work tree root (launch from $W)"
mkhimmel "$tmp/subrepo" "$GOOD"; mkdir -p "$tmp/subrepo/pkg/.claude"; cp "$GOOD" "$tmp/subrepo/pkg/.claude/settings.json"
run "$tmp/subrepo/pkg"; expect "subdir_with_own_settings_passes" 0 "guarded: project $tmp/subrepo/pkg"
cp "$PARTIAL" "$tmp/subrepo/pkg/.claude/settings.json"
run "$tmp/subrepo/pkg"; expect "subdir_own_partial_settings_refused" 1 "$CHAIN_DIFF"

mkadopted "$tmp/a b/repo"; list_repo "$tmp/a b/repo"
ln -s "$tmp/a b/repo" "$tmp/link"
run "$tmp/link"; expect "spaces_and_symlink" 0 "guarded: project $tmp/a b/repo"

verdict() {
  OUT="$(/usr/bin/env HOME="$HOME" CLAUDE_CONFIG_DIR="$CFG" HIMMEL_REPO="$1" \
    "$BASH_BIN" "$CHECK" --himmel-tree-verdict "${@:2}" 2>/dev/null)"
  RC=$?
}
verdict "$W" "$W"; expect "verdict_anchor_tree_passes" 0 "guarded: project $W"
verdict "$W" "$tmp/adopter"; expect "verdict_refuses_non_himmel" 1 "not a himmel tree: $tmp/adopter"
verdict "$W" "$tmp/pmain" --ref main; expect "verdict_ref_passes" 0 "guarded: project $tmp/pmain at main"
verdict "$W" "$tmp/rmain" --ref main; expect "verdict_ref_partial_chain_refused" 1 "himmel hook chain at main differs from main"
verdict "$W" "$tmp/adopter" --ref main; expect "verdict_ref_refuses_non_himmel" 1 "not a himmel tree: $tmp/adopter at main"
verdict "$tmp/hmo" "$tmp/add-hook-ceiling" --ref add-hook-ceiling
expect "verdict_ref_branch_adds_hook_passes" 0 "guarded: project $tmp/add-hook-ceiling at add-hook-ceiling"
verdict "$W" "$tmp/adopter" --bogus x; expect "verdict_usage" 2 ""
verdict "$W" "$tmp/pmain" --ref :0; expect "verdict_ref_index_spelling_refused" 1 "cannot resolve ref to a commit: :0"
verdict "$W" "$tmp/pmain" --ref --output=x; expect "verdict_ref_option_like_refused" 1 "cannot resolve ref to a commit: --output=x"
verdict "$W" "$tmp/pmain" --ref HEAD:.claude/settings.json; expect "verdict_ref_blob_spelling_refused" 1 "cannot resolve ref to a commit: HEAD:.claude/settings.json"
mkdir -p "$tmp/stree/sub^{commit}/scripts/hooks" "$tmp/stree/sub^{commit}/.claude"
printf '%s\n' 'process.exit(0)' > "$tmp/stree/sub^{commit}/scripts/hooks/wire-hook-bash.mjs"
cp "$GOOD" "$tmp/stree/sub^{commit}/.claude/settings.json"
git -C "$tmp/stree" init -q -b main && git -C "$tmp/stree" add -A && git -C "$tmp/stree" commit -q -m init || fail "fixture: stree"
verdict "$W" "$tmp/stree" --ref HEAD:sub; expect "verdict_ref_subtree_named_like_peel_refused" 1 "cannot resolve ref to a commit: HEAD:sub"
verdict "$tmp/hm" "$tmp/add-hook-noexec" --ref HEAD
expect "verdict_ref_head_reads_commit_tree_not_disk_exec_bit" 0 "guarded: project $tmp/add-hook-noexec at HEAD"
addhook_wt add-hook-mode644
git -C "$tmp/add-hook-mode644" update-index --chmod=-x scripts/hooks/new-guard.sh \
  && git -C "$tmp/add-hook-mode644" commit -q -m "commit the hook non-executable" \
  && chmod 755 "$tmp/add-hook-mode644/scripts/hooks/new-guard.sh" || fail "fixture: add-hook-mode644"
verdict "$tmp/hm" "$tmp/add-hook-mode644" --ref HEAD
expect "verdict_ref_head_commit_tree_not_executable_refused" 1 "himmel hook chain at HEAD differs from main"
mkhimmel "$tmp/nlsib" "$GOOD"
mkdir "$tmp/nlsib"$'\n' && ln -s "$tmp/nlsib"$'\n' "$tmp/nllink" || fail "fixture: nlsib"
mkdir -p "$tmp/dtree/scripts/hooks/wire-hook-bash.mjs" "$tmp/dtree/.claude"
: > "$tmp/dtree/scripts/hooks/wire-hook-bash.mjs/inside"
cp "$GOOD" "$tmp/dtree/.claude/settings.json"
git -C "$tmp/dtree" init -q -b main && git -C "$tmp/dtree" add -A && git -C "$tmp/dtree" commit -q -m init || fail "fixture: dtree"
verdict "$W" "$tmp/dtree" --ref HEAD; expect "verdict_ref_directory_at_wiring_path_refused" 1 "not a himmel tree: $tmp/dtree at HEAD"
run "$tmp/nlsib"; expect "newline_sibling_itself_passes" 0 "guarded: project $tmp/nlsib"
run "$tmp/nlsib"$'\n'; expect "newline_trailing_path_does_not_alias_sibling" 2 ""
run "$tmp/nllink"; expect "symlink_to_newline_dir_does_not_alias_sibling" 2 ""
verdict "$W" "$tmp/nlsib"$'\n' --ref main; expect "verdict_newline_path_refused" 2 ""

callers_ok=1
f=scripts/handover/chief/chief.sh
if grep -q -e 'guardrail-block' -e 'rewriteSettingsText' -e 'register-state.sh --check' "$W/$f"; then
  callers_ok=0; echo "  $f carries layer logic"
fi
grep -q 'launch-guard-check.sh' "$W/$f" || { callers_ok=0; echo "  $f does not name launch-guard-check.sh"; }
[ "$callers_ok" = 1 ] && pass "callers_carry_no_layer_logic" || fail "callers_carry_no_layer_logic"

[ "$(git -C "$tmp/adopter" status --porcelain)" = "$before" ] && pass "writes_nothing_in_folder" || fail "writes_nothing_in_folder"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$fails FAILED"; exit 1
