#!/usr/bin/env bash
# scripts/lib/launch-guard-check.sh - does a folder a claude session would launch in
# load himmel's guard hooks? Read-only: writes nothing, runs no code from <dir>.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=git-clean.sh
. "$HERE/git-clean.sh"
git_env_scrub
# shellcheck source=claude-config-dir.sh
. "$HERE/claude-config-dir.sh"

usage="usage: launch-guard-check.sh [--state-repo] <dir> | --himmel-tree-verdict <dir> [--ref <ref>]"
mode=check
ref=""
if [ "${1:-}" = "--state-repo" ]; then mode=state-repo; shift; fi
if [ "${1:-}" = "--himmel-tree-verdict" ]; then
  [ "$mode" = check ] || { echo "$usage" >&2; exit 2; }
  mode=himmel-tree; shift
  if [ "$#" -eq 3 ] && [ "$2" = "--ref" ] && [ -n "$3" ]; then ref="$3"; set -- "$1"; fi
fi
[ "$#" -eq 1 ] && [ -n "$1" ] || { echo "$usage" >&2; exit 2; }
case "$1" in *$'\n'*) echo "launch-guard-check: newline in path" >&2; exit 2 ;; esac
dir="$(cd -P -- "$1" 2>/dev/null && { pwd; printf x; })" || { echo "launch-guard-check: cannot resolve: $1" >&2; exit 2; }
dir="${dir%x}"; dir="${dir%$'\n'}"
case "$dir" in *$'\n'*) echo "launch-guard-check: newline in path" >&2; exit 2 ;; esac

refuse() { printf '%s\n' "$1"; exit 1; }

is_state_repo() {
  local p="$1" hroot
  [ -e "$p/.single-writer" ] || return 1
  { [ -e "$p/.vault-template.json" ] || [ -d "$p/.obsidian" ]; } && return 0
  [ -n "${HANDOVER_DIR:-}" ] || return 1
  hroot="$(cd -P -- "$HANDOVER_DIR" 2>/dev/null && pwd)" || return 0
  case "$hroot/" in "$p"/*) return 0 ;; esac
  return 1
}

anchor="${HIMMEL_REPO:-}"
if [ -z "$anchor" ]; then
  common="$(git -C "$HERE" rev-parse --git-common-dir 2>/dev/null)" || common=""
  [ -n "$common" ] && anchor="$(cd "$HERE" && cd "$common" 2>/dev/null && cd .. && pwd)"
  [ -n "$anchor" ] || anchor="$(cd "$HERE/../.." && pwd)"
fi
export HIMMEL_REPO="$anchor"

[ "$mode" = state-repo ] || command -v node >/dev/null 2>&1 || refuse "node not on PATH"

lib="$anchor/scripts/guardrails/lib.sh"
if [ ! -r "$lib" ]; then
  [ "$mode" = state-repo ] && { echo "launch-guard-check: anchor lib unreadable: $lib" >&2; exit 2; }
  refuse "anchor lib unreadable: $lib"
fi
# shellcheck disable=SC1090
. "$lib"

if [ "$mode" = state-repo ]; then
  primary="$(primary_checkout_root "$dir" 2>/dev/null)" || primary=""
  is_state_repo "${primary:-$dir}"
  exit $?
fi

top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top=""

settings_on_main_history() {
  local f="$1" rev="${2:-HEAD}" ref="" r mb head want
  for r in refs/remotes/origin/main refs/heads/main; do
    if git -C "$anchor" rev-parse --verify -q "$r^{commit}" >/dev/null 2>&1; then ref="$r"; break; fi
  done
  grep -q 'chain-pre-' "$f" && return 1
  [ -n "$ref" ] || return 1
  head="$(git -C "$top" rev-parse --verify -q --end-of-options "$rev^{commit}" 2>/dev/null)" || return 1
  mb="$(git -C "$anchor" merge-base "$ref" "$head" 2>/dev/null)" || return 1
  [ -n "$mb" ] || return 1
  want="$(git -C "$anchor" hash-object --no-filters -- "$f" 2>/dev/null)" || return 1
  [ -n "$want" ] || return 1
  {
    git -C "$anchor" rev-parse --verify -q "$mb:.claude/settings.json" 2>/dev/null
    git -C "$anchor" log --format= --raw --no-abbrev "$mb..$ref" -- .claude/settings.json 2>/dev/null \
      | awk '/^:/ { print $4 }'
  } | grep -xF "$want" >/dev/null
}

hooks_added_by_branch() {
  local rev="${1:-HEAD}" tree="${2:-}" ref="" r head mb p name f
  for r in refs/remotes/origin/main refs/heads/main; do
    if git -C "$anchor" rev-parse --verify -q "$r^{commit}" >/dev/null 2>&1; then ref="$r"; break; fi
  done
  [ -n "$ref" ] || return 0
  head="$(git -C "$top" rev-parse --verify -q --end-of-options "$rev^{commit}" 2>/dev/null)" || return 0
  mb="$(git -C "$anchor" merge-base "$ref" "$head" 2>/dev/null)" || return 0
  [ -n "$mb" ] || return 0
  git -C "$anchor" diff-tree -r --no-renames --name-only --diff-filter=A "$mb" "$head" -- scripts/hooks/ 2>/dev/null \
    | while IFS= read -r p; do
        name="${p#scripts/hooks/}"
        printf '%s\n' "$name" | grep -xE '[A-Za-z0-9._-]+\.sh' >/dev/null || continue
        if [ -z "$tree" ]; then
          f="$dir/scripts/hooks/$name"
          [ -f "$f" ] && [ ! -L "$f" ] && [ -x "$f" ] && printf '%s\n' "$name"
        else
          case "$(git -C "$top" ls-tree "$head" -- "scripts/hooks/$name" 2>/dev/null)" in
            100755*) printf '%s\n' "$name" ;;
          esac
        fi
      done
}

himmel_tree_verdict() {
  local settings="$dir/.claude/settings.json" name added
  if [ "$dir" != "$top" ] && [ ! -f "$settings" ]; then
    refuse "not a git work tree root (launch from $top)"
  fi
  added=()
  while IFS= read -r name; do added+=("$name"); done < <(hooks_added_by_branch)
  if [ -f "$settings" ] \
     && { node "$HERE/launch-guard-p.mjs" "$anchor" "$settings" ${added[@]+"${added[@]}"} >/dev/null 2>&1 \
          || settings_on_main_history "$settings"; }; then
    echo "guarded: project $dir"
    exit 0
  fi
  refuse "himmel hook chain differs from main (rebase onto main, or launch with UNGUARDED_LAUNCH_OK=1)"
}

himmel_ref_verdict() {
  local name added work ok=1 sha
  sha="$(git -C "$top" rev-parse --verify -q --end-of-options "$ref^{commit}" 2>/dev/null)" || refuse "cannot resolve ref to a commit: $ref"
  case "$sha" in *[!0-9a-f]*) refuse "cannot resolve ref to a commit: $ref" ;; esac
  [ "${#sha}" = 40 ] || refuse "cannot resolve ref to a commit: $ref"
  [ "$(git -C "$top" cat-file -t "$sha" 2>/dev/null)" = commit ] || refuse "cannot resolve ref to a commit: $ref"
  [ "$(git -C "$top" cat-file -t "$sha:scripts/hooks/wire-hook-bash.mjs" 2>/dev/null)" = blob ] || refuse "not a himmel tree: $dir at $ref"
  added=()
  while IFS= read -r name; do added+=("$name"); done < <(hooks_added_by_branch "$sha" tree)
  work="$(mktemp -d -t launch-guard-ref.XXXXXX)" || refuse "mktemp failed" # prim-ok: removed below on every path
  mkdir -p "$work/.claude" "$work/scripts/hooks"
  if git -C "$top" show "$sha:.claude/settings.json" >"$work/.claude/settings.json" 2>/dev/null; then
    while IFS= read -r name; do
      git -C "$top" cat-file blob "$sha:scripts/hooks/$name" >"$work/scripts/hooks/$name" || break
    done < <(git -C "$top" ls-tree "$sha" -- scripts/hooks/ |
      awk '/^100(644|755) blob / && $4 ~ /^scripts\/hooks\/chain-pre-[a-z]+\.sh$/ {sub(/^scripts\/hooks\//, "", $4); print $4}')
    if node "$HERE/launch-guard-p.mjs" "$anchor" "$work/.claude/settings.json" ${added[@]+"${added[@]}"} >/dev/null 2>&1 \
       || settings_on_main_history "$work/.claude/settings.json" "$sha"; then
      ok=0
    fi
  fi
  rm -rf -- "$work"
  [ "$ok" = 0 ] || refuse "himmel hook chain at $ref differs from main"
  echo "guarded: project $dir at $ref"
  exit 0
}

if [ "$mode" = himmel-tree ]; then
  [ -n "$top" ] || refuse "not a himmel tree: $dir"
  [ -z "$ref" ] || himmel_ref_verdict
  [ -f "$top/scripts/hooks/wire-hook-bash.mjs" ] || refuse "not a himmel tree: $dir"
  himmel_tree_verdict
fi

if [ -n "$top" ] && [ -f "$top/scripts/hooks/wire-hook-bash.mjs" ]; then
  himmel_tree_verdict
fi

[ -n "$top" ] || refuse "not a git work tree"
primary="$(primary_checkout_root "$dir" 2>/dev/null)" || primary=""
[ -n "$primary" ] || refuse "not a git work tree"
_reg_rc=0
bash "$anchor/scripts/handover/register-state.sh" --check --repo-path "$primary" >/dev/null 2>&1 || _reg_rc=$?
case "$_reg_rc" in
  0) ;;
  2) refuse "handover registry unreadable" ;;
  *) refuse "repo not registered" ;;
esac
is_state_repo "$primary" && refuse "single-writer state repo"

status="$(HIMMEL_REPO="$anchor" CLAUDE_USER_SETTINGS="$(claude_config_dir)/settings.json" \
  node "$anchor/scripts/hooks/guardrail-block.mjs" status --json 2>/dev/null)" || status=""
complete="$(printf '%s' "$status" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(String(JSON.parse(s).complete===true))}catch(e){process.stdout.write("false")}})' 2>/dev/null)"
[ "$complete" = "true" ] || refuse "user guard layer incomplete (run himmelctl ensure)"
echo "guarded: user-layer $dir"
exit 0
