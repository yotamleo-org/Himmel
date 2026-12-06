#!/usr/bin/env bash
# scripts/lib/flake-repo-id.sh — the suite-flake ledger's repo id, ONE definition
# Sourced by scripts/ci/run-shell-tests.sh (the
# writer) and scripts/observability/suite-flake-summary.sh (the reader); a copy
# in either place is how the two drifted before. Sourcing defines functions only.

# _flake_join <base> <rel> — <rel> resolved against the absolute <base>, `.` and
# `..` collapsed lexically (no filesystem access, no globbing).
_flake_join() {
  local _rest="$1/$2" _seg _out=""
  while [ -n "$_rest" ]; do
    _seg=${_rest%%/*}
    case "$_rest" in */*) _rest=${_rest#*/} ;; *) _rest="" ;; esac
    case "$_seg" in
      ''|.) ;;
      ..) _out=${_out%/*} ;;
      *) _out="$_out/$_seg" ;;
    esac
  done
  printf '%s' "${_out:-/}"
}

_flake_urldecode() {
  local _s="$1" _o="" _h _c
  while :; do
    case "$_s" in *%*) ;; *) break ;; esac
    _o="$_o${_s%%%*}"; _s=${_s#*%}
    _h=${_s%"${_s#??}"}
    case "$_h" in
      00) _o="$_o%" ;;
      [0-9A-Fa-f][0-9A-Fa-f])
        _c=$(printf '%b' "\\x$_h"; printf x); _o="$_o${_c%x}"; _s=${_s#??} ;;
      *) _o="$_o%" ;;
    esac
  done
  printf '%s' "$_o$_s"
}

_flake_norm_url() {
  local _u="$1" _b="${2:-}" _s="" _h _r _p _d="" _net=0
  case "$_u" in
    [Ff][Ii][Ll][Ee]://*)
      _u=$(_flake_urldecode "${_u#???????}"; printf x); _u=${_u%x}
      _r=$_u
      case "$_r" in
        *@\[*\]*) _r=${_r#*@\[}; _r=${_r#*\]} ;;
        *@\[*) ;;
        \[*\]*) _r=${_r#*\]} ;;
      esac
      case "$_r" in
        /*) _u=$_r ;;
        */*) _u=/${_r#*/} ;;
        *) _u=/ ;;
      esac ;;
    *://*) _s=$(printf '%s' "${_u%%://*}" | tr '[:upper:]' '[:lower:]'); _u=${_u#*://}; _net=1 ;;
    *) case "${_u%%/*}" in *:*) _u="${_u%%:*}/${_u#*:}"; _net=1 ;; esac ;;
  esac
  if [ "$_net" = 0 ]; then
    case "$_u" in
      /*) _u=$(_flake_join "$_u" ""; printf x); _u=${_u%x} ;;
      *) [ -n "$_b" ] && { _u=$(_flake_join "$_b" "$_u"; printf x); _u=${_u%x}; } ;;
    esac
    printf '%s' "${_u%/}"
    return 0
  fi
  case "${_u%%/*}" in *@*) _u=${_u#*@} ;; esac
  _u=${_u%/}; _u=${_u%.git}; _u=${_u%/}
  _h=${_u%%/*}; _r=${_u#"$_h"}
  case "$_s" in ssh) _d=22 ;; https) _d=443 ;; http) _d=80 ;; esac
  case "$_h" in
    *:*)
      _p=${_h##*:}
      case "$_p" in ''|*[!0-9]*) ;; *) [ "$_p" = "$_d" ] && _h=${_h%:*} ;; esac ;;
  esac
  printf '%s%s' "$(printf '%s' "$_h" | tr '[:upper:]' '[:lower:]')" "$_r"
}

_flake_repo_id() {
  local _url _common _base
  _url=$(git -C "$1" config --get remote.origin.url 2>/dev/null; printf x)
  _url=${_url%x}; _url=${_url%$'\n'}
  _common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  if [ -n "$_url" ]; then
    case "${_common:-}" in
      */.git) _base=${_common%/.git} ;;
      '') _base=$(cd "$1" 2>/dev/null && pwd) ;;
      *)
        if [ "$(git -C "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null)" = "$_common" ]; then
          _base=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)
        fi
        [ -n "${_base:-}" ] || _base=$_common ;;
    esac
    printf 'origin-%s' "$(_flake_norm_url "$_url" "$_base" | cksum | cut -d' ' -f1)"
  else
    printf 'dir-%s' "$(printf '%s' "${_common:-$1}" | cksum | cut -d' ' -f1)"
  fi
}
