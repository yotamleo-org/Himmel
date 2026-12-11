# shellcheck shell=bash
# scripts/lib/hermetic-path.sh
#
# Shared hermetic-PATH helpers for test suites that invoke a target script

HERMETIC_EXE_SUFFIX=''

if ! command -v fail >/dev/null 2>&1; then
    fail() { printf 'hermetic-path: %s\n' "$*" >&2; exit 1; }
fi

link_hermetic_tool() {
  local _tool="$1" _dest="${2:-$work/bin}" _src _dest_name
  _dest_name="${_tool}${HERMETIC_EXE_SUFFIX}"
  if [ -e "$_dest/$_dest_name" ] || [ -L "$_dest/$_dest_name" ]; then
    return 0
  fi
  _src=$(command -v "$_tool" 2>/dev/null) || { fail "required test tool not found before PATH scrub: $_tool"; return 1; }
  case "$_src" in
    "$_dest/"*) return 0 ;;
  esac
  if ! ln -s "$_src" "$_dest/$_dest_name" 2>/dev/null; then
    if [ "$_tool" = "bash" ]; then
      cp "$_src" "$_dest/$_dest_name" || { fail "could not copy bash into hermetic stub dir"; return 1; }
      chmod +x "$_dest/$_dest_name"
      return 0
    fi
    {
      printf '%s\n' '#!/usr/bin/env bash'
      printf 'exec "%s" "$@"\n' "$_src"
    } > "$_dest/$_dest_name" || { fail "could not write hermetic wrapper for $_tool"; return 1; }
    chmod +x "$_dest/$_dest_name" || { fail "could not chmod hermetic wrapper for $_tool"; return 1; }
  fi
}

path_dir_has_scrubbed_tool() {
  local _dir="$1"; shift
  local _tool
  for _tool in "$@"; do
    [ -x "$_dir/$_tool" ] && return 0
  done
  return 1
}

build_hermetic_bin() {
  local _dest="$1"; shift
  [ -n "$_dest" ] || { fail "build_hermetic_bin: empty destination dir"; return 1; }
  mkdir -p "$_dest" || { fail "build_hermetic_bin: could not create $_dest"; return 1; }
  local _t _rc=0
  for _t in bash "$@"; do
    link_hermetic_tool "$_t" "$_dest" || _rc=1
  done
  return "$_rc"
}

hermetic_path_excludes() {
  local _path="$1"; shift
  local _t _d _save_ifs3 _norm _had_noglob
  case "$-" in *f*) _had_noglob=1 ;; *) _had_noglob=0 ;; esac
  set -f
  _norm=":$_path:"
  while case "$_norm" in *::*) true ;; *) false ;; esac; do
    _norm="${_norm/::/:.:}"
  done
  _norm="${_norm#:}"; _norm="${_norm%:}"
  for _t in "$@"; do
    _save_ifs3="$IFS"; IFS=':'
    for _d in $_norm; do
      [ -n "$_d" ] || _d="."
      if path_dir_has_scrubbed_tool "$_d" "$_t"; then
        IFS="$_save_ifs3"
        [ "$_had_noglob" = 1 ] || set +f
        return 1
      fi
    done
    IFS="$_save_ifs3"
  done
  [ "$_had_noglob" = 1 ] || set +f
  return 0
}

scrub_path() {
  local _in="$1"; shift
  local _out="" _d _save_ifs2 _had_noglob
  case "$-" in *f*) _had_noglob=1 ;; *) _had_noglob=0 ;; esac
  set -f
  _save_ifs2="$IFS"; IFS=':'
  for _d in $_in; do
    [ -n "$_d" ] || continue
    path_dir_has_scrubbed_tool "$_d" "$@" && continue
    _out="${_out:+$_out:}$_d"
  done
  IFS="$_save_ifs2"
  [ "$_had_noglob" = 1 ] || set +f
  printf '%s' "$_out"
}
