#!/bin/sh
# himmel-scope.sh: the one owner of "is this directory himmel scope" (strict POSIX sh; sourceable, dispatches only when run under its own name).
# Usage: sh himmel-scope.sh scope <dir> [<primary>] | skip [NAME=VALUE] | primary-hooked [<primary>] | guard-skip <kind> <script>
# N7: guard-chief-kill's foreign-repo fallback needs HIMMEL_REPO (unset, it fails closed); jq runs as HOME=/dev/null jq (no user library).

_hs_canon() {
  (CDPATH='' cd -P "$1" 2>/dev/null && pwd -P)
}

_hs_under() {
  case $2 in /) return 1 ;; esac
  case $1/ in "$2"/*) return 0 ;; esac
  return 1
}

_hs_git() {
  (
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
      GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE \
      GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
    command git "$@" 2>/dev/null
  )
}

_hs_marked() {
  [ -f "$1" ] || return 1
  if [ "$2" = run ]; then
    _hs_ma='run-hook-with-bash.js'
    _hs_mb=$_hs_ma
    _hs_mc=$_hs_ma
    _hs_re='run-hook-with-bash\.js'
  else
    _hs_ma='run-hook-with-bash.js'
    _hs_mb='scripts/hooks/guardrail-skip-in-himmel.js'
    _hs_mc='himmel: hook script missing'
    _hs_re='run-hook-with-bash\.js|scripts/hooks/guardrail-skip-in-himmel\.js|himmel: hook script missing'
  fi
  HOME=/dev/null jq -e --arg a "$_hs_ma" --arg b "$_hs_mb" --arg c "$_hs_mc" \
    '[.hooks // empty | .. | strings | select(contains($a) or contains($b) or contains($c))] | length > 0' \
    "$1" >/dev/null 2>&1
  case $? in
    0) return 0 ;;
    1) return 1 ;;
  esac
  grep -Eq "\"command\".*($_hs_re)|($_hs_re).*\"command\"" "$1" 2>/dev/null
}

himmel_scope() (
  d=${1-}
  p=${2-${HIMMEL_REPO-}}
  case $d in
    /*) ;;
    *) echo unknown; exit 0 ;;
  esac
  case $d in
    *[[:cntrl:]]*) echo unknown; exit 0 ;;
  esac
  real=$(_hs_canon "$d") || real=
  if [ -z "$real" ]; then echo unknown; exit 0; fi
  prim=
  case $p in
    /*)
      if [ -d "$p" ]; then prim=$(_hs_canon "$p") || prim=; fi
      ;;
  esac
  if [ -n "$prim" ] && _hs_under "$real" "$prim"; then echo himmel; exit 0; fi
  if [ -n "${HANDOVER_DIR-}" ]; then
    h=$(_hs_canon "$HANDOVER_DIR") || h=
    case $h in
      */handovers) h=${h%/handovers} ;;
    esac
    if [ -n "$h" ] && _hs_under "$real" "$h"; then echo himmel; exit 0; fi
  fi
  if [ -n "${HOME-}" ] && [ -d "$HOME/Documents/luna/handovers" ]; then
    l=$(_hs_canon "$HOME/Documents/luna") || l=
    if [ -n "$l" ] && _hs_under "$real" "$l"; then echo himmel; exit 0; fi
  fi

  w=$real
  while :; do
    if [ -f "$w/HEAD" ] && [ -d "$w/objects" ] && [ -d "$w/refs" ]; then echo unknown; exit 0; fi
    if [ -e "$w/.git" ] || [ -L "$w/.git" ]; then break; fi
    if [ "$w" = / ]; then echo out; exit 0; fi
    w=${w%/*}
    if [ -z "$w" ]; then w=/; fi
  done

  top=
  g=$w/.git
  pgit=
  if [ -n "$prim" ] && [ -d "$prim/.git" ]; then pgit=$(_hs_canon "$prim/.git") || pgit=; fi
  if [ -d "$g" ]; then
    gc=$(_hs_canon "$g") || gc=
    if [ -z "$gc" ]; then echo unknown; exit 0; fi
    if [ -n "$pgit" ] && [ "$gc" = "$pgit" ]; then echo himmel; exit 0; fi
    if [ -z "$prim" ] || [ -n "$pgit" ]; then top=$w; fi
  elif [ -f "$g" ]; then
    line=
    { IFS= read -r line < "$g"; } 2>/dev/null || line=
    case $line in
      'gitdir: '*)
        gd=${line#gitdir: }
        case $gd in
          /*) ;;
          *) gd=$w/$gd ;;
        esac
        gdc=$(_hs_canon "$gd") || gdc=
        if [ -n "$pgit" ] && [ -n "$gdc" ]; then
          case $gdc/ in
            "$pgit"/worktrees/*) echo himmel; exit 0 ;;
          esac
        fi
        ;;
    esac
  fi

  if [ -z "$top" ]; then
    common=$(_hs_git -C "$real" rev-parse --path-format=absolute --git-common-dir) || common=
    if [ -z "$common" ]; then echo unknown; exit 0; fi
    if [ -n "$prim" ]; then
      if [ -n "$pgit" ]; then
        pcommon=$pgit
      else
        pcommon=$(_hs_git -C "$prim" rev-parse --path-format=absolute --git-common-dir) || pcommon=
        if [ -z "$pcommon" ]; then echo unknown; exit 0; fi
        pcommon=$(_hs_canon "$pcommon") || pcommon=
        if [ -z "$pcommon" ]; then echo unknown; exit 0; fi
      fi
      ccommon=$(_hs_canon "$common") || ccommon=
      if [ -z "$ccommon" ]; then echo unknown; exit 0; fi
      if [ "$ccommon" = "$pcommon" ]; then echo himmel; exit 0; fi
    fi
    top=$(_hs_git -C "$real" rev-parse --show-toplevel) || top=
    if [ -z "$top" ]; then echo unknown; exit 0; fi
  fi

  for f in "$top/.claude/settings.json" "$top/.claude/settings.local.json"; do
    if _hs_marked "$f" all; then echo adopted; exit 0; fi
  done
  if [ -n "$prim" ]; then echo out; else echo unknown; fi
  exit 0
)

himmel_scope_skip() {
  if [ $# -ge 1 ]; then
    case $1 in
      [A-Za-z_]*=*) ;;
      *) return 1 ;;
    esac
    _hs_n=${1%%=*}
    _hs_v=${1#*=}
    case $_hs_n in
      *[!A-Za-z0-9_]*) return 1 ;;
    esac
    _hs_cur=
    eval "_hs_cur=\${$_hs_n-}"
    if [ "$_hs_cur" = "$_hs_v" ]; then return 1; fi
  fi
  if [ -z "${CLAUDE_PROJECT_DIR-}" ]; then return 1; fi
  if [ "$(himmel_scope "$CLAUDE_PROJECT_DIR")" != out ]; then return 1; fi
  if [ "${PWD-}" != "$CLAUDE_PROJECT_DIR" ]; then
    if [ "$(himmel_scope "${PWD-}")" != out ]; then return 1; fi
  fi
  return 0
}

himmel_scope_primary_hooked() {
  _hs_pp=${1-${HIMMEL_REPO-}}
  case $_hs_pp in
    /*) ;;
    *) return 1 ;;
  esac
  [ -d "$_hs_pp" ] || return 1
  _hs_marked "$_hs_pp/.claude/settings.json" run
}

himmel_scope_guard_skip() {
  return 1
}

if [ "${0##*/}" = himmel-scope.sh ]; then
  case ${1-} in
    scope)
      shift
      himmel_scope "$@"
      exit 0
      ;;
    skip)
      shift
      himmel_scope_skip "$@"
      exit $?
      ;;
    primary-hooked)
      shift
      himmel_scope_primary_hooked "$@"
      exit $?
      ;;
    guard-skip)
      himmel_scope_guard_skip
      exit $?
      ;;
    *)
      echo "usage: himmel-scope.sh scope <dir> | skip [NAME=VALUE] | primary-hooked [<primary>] | guard-skip <kind> <script>" >&2
      exit 2
      ;;
  esac
fi
