#!/usr/bin/env bash
# worker-folder.sh: a folder for one worker, with the tools it may use. The chief skill calls it before it starts a worker there.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE='Usage: worker-folder.sh <type/short-name> <claude|codex|other> [--tools "<Tool, Tool>"] [--read <commit>]

Makes a worktree with the branch <type/short-name> and prints its folder.
  --tools   what the worker may use, with the names Claude Code uses. Claude gets exactly these.
            Codex gets no agents of its own, and web search only when WebSearch is in the list.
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
case "$agent" in claude|codex|other) ;; *) echo "$USAGE" >&2; exit 2 ;; esac
case "$tools" in *[!A-Za-z0-9_,\ *:-]*) die "a tool name has only letters, digits, _, -, : and *" ;; esac
[ "$agent" != claude ] || [ -n "$tools" ] || die "name the tools of a Claude worker with --tools"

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
case "$agent" in
  claude)
    own_file .claude/agents/himmel-worker.md <<F
---
name: himmel-worker
description: The worker of this folder.
tools: $tools
---
You do the one task you are given, in this folder.
F
    settings="$folder/.claude/settings.local.json"
    now="$(if [ -s "$settings" ]; then cat "$settings"; else echo '{}'; fi)"
    jq '.agent = "himmel-worker"' <<< "$now" > "$settings"
    ;;
  codex)
    web=disabled
    case ", $tools," in *[\ ,]WebSearch,*) web=live ;; esac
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
