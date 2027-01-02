#!/usr/bin/env bash
# Promise: a worker gets only the tools its task needs, and none of the files that limit it gets into its commits.
set -u
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/prim.sh
. "$R/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export HOME="$T/home" TMPDIR="$T" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
BAD=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: [$2] is not [$3]"; BAD=1; fi; }
fail() { echo "FAIL $1"; cat "$T/err" 2>/dev/null; exit 1; }

P="$T/proj"
mkdir -p "$P/.codex" || fail fixture
if ! { git -C "$P" init -q -b main && git -C "$P" config user.email t@t && git -C "$P" config user.name t; }; then fail fixture; fi
printf '/.claude/settings.local.json\n/.claude/worktrees\n' > "$P/.gitignore"
echo '{}' > "$P/.codex/hooks.json"
echo one > "$P/a.txt"
if ! { git -C "$P" add -A && git -C "$P" commit -q -m one; }; then fail fixture; fi
make() { ( cd "$P" && bash "$R/scripts/worker-folder.sh" "$@" ) 2> "$T/err"; }

d="$(make feat/build claude --tools "Read, Edit, Write, Bash")" || fail "no folder for a builder"
check "the folder of a builder is printed, alone" "$d" "$P/.claude/worktrees/feat+build"
check "it is on its own branch" "$(git -C "$d" branch --show-current)" feat/build
check "Claude gets the named tools, and with a shell the one to wait" "$(grep '^tools:' "$d/.claude/agents/himmel-worker.md")" "tools: Read, Edit, Write, Bash, mcp__t3-code__t3_background_wait"
check "a plain Claude thread in the folder takes them" "$(jq -r .agent "$d/.claude/settings.local.json")" himmel-worker
echo two > "$d/a.txt"
git -C "$d" add -A
check "the worker's commit holds only its work" "$(git -C "$d" diff --cached --name-only)" a.txt
git -C "$d" commit -q -m two || fail "the worker's commit"
head="$(git -C "$d" rev-parse HEAD)"

out="$(make read/build claude --tools "Read, Grep, Glob" --read feat/build)" || fail "no folder for a reader"
d="$(sed -n 1p <<< "$out")"
change="$(sed -n 2p <<< "$out")"
check "the folder of a reader shows the commit, without a branch" "$(git -C "$d" rev-parse HEAD) $(git -C "$d" branch --show-current)" "$head "
check "a Claude reader gets exactly the named tools" "$(grep '^tools:' "$d/.claude/agents/himmel-worker.md")" "tools: Read, Grep, Glob"
check "the second line names the whole difference" "$(grep '^[-+][a-z]' "$change" | tr '\n' ' ')" "-one +two "
check "the reader's folder is clean" "$(git -C "$d" status --porcelain)" ""
git -C "$P" worktree remove "$d" 2> "$T/err"
check "it goes without force" "$?" 0

d="$(make feat/codex codex --tools "Read, Edit")" || fail "no folder for Codex"
check "Codex has no web search and no agents of its own" "$(grep -c -e '^web_search = "disabled"$' -e '^enabled = false$' "$d/.codex/config.toml")" 2
check "Codex's file stays out of the commits" "$(git -C "$d" status --porcelain)" ""
d="$(make feat/codex-web codex --tools "Read, WebSearch")" || fail "no folder for Codex with the web"
check "Codex keeps the web search when it is named" "$(grep '^web_search' "$d/.codex/config.toml")" 'web_search = "live"'
d="$(make feat/grok grok --tools "Read, Edit, Bash")" || fail "no folder for Grok"
check "Grok is refused what is not named" "$(jq -c .permissions.deny "$d/.claude/settings.local.json")" '["WebFetch","WebSearch"]'
d="$(make read/cursor cursor --tools "Read, Grep, Glob" --read main)" || fail "no folder for Cursor"
d="$(sed -n 1p <<< "$d")"
check "a Cursor reader has no shell and cannot write" "$(jq -c .permissions.deny "$d/.claude/settings.local.json")" '["Bash","Edit","WebFetch","WebSearch","Write","mcp__*"]'
check "its folder is clean" "$(git -C "$d" status --porcelain)" ""
d="$(make feat/other other)" || fail "no folder for another agent"
check "another agent gets a plain folder" "$([ -e "$d/.claude/agents" ] || grep -q deny "$d/.claude/settings.local.json" 2>/dev/null || [ -e "$d/.codex/config.toml" ] || echo plain)" plain

for broken in ' ' '[]' '{"a":'; do
  printf '%s\n' "$broken" > "$P/.claude/settings.local.json"
  if ! { git -C "$P" add -f .claude/settings.local.json && git -C "$P" commit -q -m broken; }; then fail "fixture settings"; fi
  name="feat/broken${#broken}"
  if d="$(make "$name" claude --tools "Read, Bash")"; then limits="$(jq -r .agent "$d/.claude/settings.local.json" 2>&1)"; else limits="error said"; fi
  case "$limits" in himmel-worker|"error said") limits=ok ;; esac
  check "broken settings of the project [$broken] never give a folder that only looks limited" "$limits" ok
done
if ! { git -C "$P" rm -q -f .claude/settings.local.json && git -C "$P" commit -q -m mended; }; then fail "fixture settings"; fi
make feat/none claude
check "a Claude worker without a list of tools is refused" "$? $([ -e "$P/.claude/worktrees/feat+none" ] && echo there)" "1 "
echo 'model = "x"' > "$P/.codex/config.toml"
if ! { git -C "$P" add .codex/config.toml && git -C "$P" commit -q -m config; }; then fail "fixture config"; fi
make feat/own codex
rc=$?
check "a project's own Codex settings stay, and the program says so" "$rc $(cat "$P/.claude/worktrees/feat+own/.codex/config.toml") $(grep -c 'without limits on tools' "$T/err")" '1 model = "x" 1'
exit "$BAD"
