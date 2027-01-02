#!/usr/bin/env bash
# worker-folder.sh: a folder for one worker, with the tools it may use. The chief skill calls it before it starts a worker there.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
  git -C "$main" worktree add -q --detach "$folder" "$sha"
  change="$(git -C "$folder" rev-parse --absolute-git-dir)/change.diff"
  git -C "$folder" diff "$base" "$sha" > "$change"
  bash "$SCRIPT_DIR/lib/seed-worktree-local.sh" "$main" "$folder"
else
  bash "$SCRIPT_DIR/_new-worktree.sh" "$branch" >&2
  [ -d "$folder" ] || die "the worktree is not at $folder"
fi

# Git ignores the file in this folder alone, so the worker does not commit it.
own_file() {
  local dir="$folder/${1%/*}"
  [ ! -L "$dir" ] && [ ! -e "$folder/$1" ] && [ ! -e "$dir/.gitignore" ] \
    || die "the folder is there ($folder), but without limits on tools: the project has its own $1 or ${1%/*}/.gitignore"
  mkdir -p "$dir"
  printf '%s\n' .gitignore "${1##*/}" > "$dir/.gitignore"
  cat > "$folder/$1"
}
settings="$folder/.claude/settings.local.json"
change_settings() {
  local now='{}'
  mkdir -p "$folder/.claude"
  [ ! -s "$settings" ] || now="$(cat "$settings")"
  jq "$@" <<< "$now" > "$settings"
}
has() { case ",${tools// /}," in *,"$1"*) return 0 ;; *) return 1 ;; esac; }
case "$agent" in
  claude)
    # Without this tool a worker whose test still runs ends its turn, and its real report wakes nobody.
    ! has Bash || has mcp__t3-code__t3_background_wait || tools="$tools, mcp__t3-code__t3_background_wait"
    own_file .claude/agents/himmel-worker.md <<F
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
    # Both obey the deny rules of Claude Code. A rule on Edit refuses Write and Delete too, so either name keeps all three.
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
    own_file .codex/config.toml <<F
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
