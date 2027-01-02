#!/usr/bin/env bash
# worker-folder.sh: a folder for one worker, with the tools it may use. The chief skill calls it before it starts a worker there.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
USAGE='Usage: worker-folder.sh <type/short-name> <claude|codex|cursor|grok|other> [--tools "<Tool, Tool>"] [--read <commit>]

Makes a worktree with the branch <type/short-name> and prints its folder.
  --tools   what the worker may use, with the names Claude Code uses. Claude gets exactly these,
            and with Bash also the tool of T3 Code to wait for a command in the background.
            Codex gets no agents of its own, and web search only when WebSearch is in the list.
            Cursor and Grok are refused the shell, writing and the web when they are not in the list,
            and tool servers when there is no Bash in it.
            For other agents it changes nothing.
  --read    for a worker that only reads: no branch, the folder shows <commit>, and a second line
            names a file with its whole difference to the main branch'
die() { echo "worker-folder: $1" >&2; exit 1; }

[ "$#" -ge 2 ] || { echo "$USAGE" >&2; exit 2; }
branch="$1" agent="$2" tools="" commit=""
shift 2
while [ "$#" -gt 0 ]; do
  case "$1" in
    --tools) [ "$#" -ge 2 ] || die "--tools needs a list"; tools="$2"; shift 2 ;;
    --read) [ "$#" -ge 2 ] || die "--read needs a commit"; commit="$2"; shift 2 ;;
    *) echo "$USAGE" >&2; exit 2 ;;
  esac
done
case "$agent" in claude|codex|cursor|grok|other) ;; *) echo "$USAGE" >&2; exit 2 ;; esac
case "$tools" in *[!A-Za-z0-9_,\ *:-]*) die "a tool name has only letters, digits, _, -, : and *" ;; esac
case "$agent" in claude|cursor|grok) [ -n "$tools" ] || die "name the tools of this worker with --tools" ;; esac

main="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
[ -n "$main" ] || die "this is not a Git project"
folder="$main/.claude/worktrees/${branch//\//+}"

if [ -n "$commit" ]; then
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "$branch is no name for a folder"
  sha="$(git -C "$main" rev-parse --verify -q "$commit^{commit}")" || die "no commit $commit"
  base=""
  for ref in origin/HEAD origin/main origin/master main master; do
    if base="$(git -C "$main" merge-base "$ref" "$sha" 2>/dev/null)"; then break; fi
  done
  [ -n "$base" ] || die "no main branch found to compare with"
  git -C "$main" worktree add -q --detach "$folder" "$sha" || die "no folder made at $folder"
  change="$(git -C "$folder" rev-parse --absolute-git-dir)/change.diff" || die "$folder is no worktree"
  git -C "$folder" diff "$base" "$sha" > "$change" || die "the difference could not be written to $change"
  bash "$SCRIPT_DIR/lib/seed-worktree-local.sh" "$main" "$folder" || die "the local settings did not reach $folder"
else
  bash "$SCRIPT_DIR/_new-worktree.sh" "$branch" >&2 || die "no folder made for $branch"
  [ -d "$folder" ] || die "the worktree is not at $folder"
fi

no_limits() { die "the folder is there ($folder), but without limits on tools: $1"; }
file_git_ignores_here() {
  local dir="$folder/${1%/*}"
  [ ! -L "$dir" ] && [ ! -e "$folder/$1" ] && [ ! -e "$dir/.gitignore" ] \
    || no_limits "the project has its own $1 or ${1%/*}/.gitignore"
  if ! { mkdir -p "$dir" && printf '%s\n' .gitignore "${1##*/}" > "$dir/.gitignore" && cat > "$folder/$1"; }; then
    no_limits "$1 could not be written"
  fi
}
settings="$folder/.claude/settings.local.json"
change_settings() {
  local now='{}'
  if [ -L "$folder/.claude" ] || [ -L "$settings" ] || [ -n "$(git -C "$folder" ls-files -- .claude/settings.local.json)" ]; then
    no_limits "the project keeps .claude/settings.local.json in Git or behind a link"
  fi
  [ ! -s "$settings" ] || now="$(cat "$settings")"
  if ! now="$(jq "$@" <<< "$now")" || ! mkdir -p "$folder/.claude" || ! printf '%s\n' "$now" > "$settings"; then
    no_limits "$settings could not be changed"
  fi
}
has() { case ",${tools// /}," in *,"$1"*) return 0 ;; *) return 1 ;; esac; }
case "$agent" in
  claude)
    wait_for_a_running_test=mcp__t3-code__t3_background_wait
    ! has Bash || has "$wait_for_a_running_test" || tools="$tools, $wait_for_a_running_test"
    file_git_ignores_here .claude/agents/himmel-worker.md <<F
---
name: himmel-worker
description: The worker of this folder.
tools: $tools
---
You do the one task you are given, in this folder.
F
    change_settings '.agent = "himmel-worker"'
    ;;
  cursor|grok)
    deny=()
    has Bash || deny+=(Bash)
    has Edit || has Write || deny+=(Edit Write)
    has WebSearch || deny+=(WebSearch)
    has WebFetch || deny+=(WebFetch)
    has Bash || has mcp__ || deny+=('mcp__*')
    # shellcheck disable=SC2016
    [ "${#deny[@]}" -eq 0 ] || change_settings '.permissions.deny = ((.permissions.deny // []) + $ARGS.positional | unique)' --args "${deny[@]}"
    ;;
  codex)
    web=disabled
    ! has WebSearch || web=live
    file_git_ignores_here .codex/config.toml <<F
web_search = "$web"
[agents]
enabled = false
[features]
apps = false
plugins = false
goals = false
image_generation = false
F
    ;;
esac
echo "$folder"
[ -z "$commit" ] || echo "$change"
