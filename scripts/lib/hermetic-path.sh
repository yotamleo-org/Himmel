# shellcheck shell=bash
# scripts/lib/hermetic-path.sh
#
# Shared hermetic-PATH helpers for test suites that invoke a target script
# under a PATH stripped of specific toolchain binaries (uv/pipx/node/npm/
# bun/qmd, ...) so the suite can observe the target's "tool absent" branches
# without depending on (or being confused by) the real dev machine's
# toolchain.
#
# On stock Ubuntu, npm (and other scrubbed tools)
# lives in /usr/bin alongside bash and coreutils. Dropping every PATH dir
# that carries a scrubbed tool therefore drops /usr/bin wholesale, which
# takes bash itself down with it -- every subsequent
# `PATH="$scrubbed" bash "$target" ...` invocation then fails to resolve
# `bash` before running a single line of the target script. The fix for
# scripts/test-adopt.sh is pre-linking bash + the essential tools
# the target script needs into a hermetic stub dir BEFORE computing the
# scrub, then prepending that stub dir to the scrubbed PATH so those tools
# stay resolvable no matter which real dirs get dropped. This helper holds
# that fix so scripts/test-preflight-adopter.sh (which had the identical
# bug) can share it instead of
# re-diverging.
#
# FUNCTIONS ONLY -- sourcing this file has no side effects. Callers:
#
#   1. link_hermetic_tool <tool> [dest_dir]
#      Symlink <tool> (resolved via the CURRENT, un-scrubbed PATH) into
#      dest_dir (default: $work/bin -- callers must set $work, or pass an
#      explicit dest_dir). dest_dir must already exist (mkdir -p it)
#      before calling -- the function never creates it. Falls back to a
#      wrapper script that execs the real binary by absolute path if
#      `ln -s` fails (e.g. no symlink support), and to a plain copy for
#      `bash` specifically (a wrapper script needs a real bash on PATH to
#      exec via its own #!/usr/bin/env bash shebang, so a wrapper can't
#      bootstrap bash itself). Calls the caller's `fail "..."` (must be
#      defined by the sourcing script, matching each suite's own
#      diagnostic style) when the tool can't be found before the scrub OR
#      when a fallback itself fails (bash copy, wrapper write, chmod).
#
#   2. path_dir_has_scrubbed_tool <dir> <tool>...
#      True (rc 0) if <dir> carries any of the named tools.
#
#   3. scrub_path <path> <tool>...
#      Returns <path> (colon-separated) with every dir carrying any named
#      tool dropped wholesale. Empty PATH segments (leading, trailing, or
#      mid-string "::") are ALWAYS dropped by design: an empty segment
#      means implicit-cwd search, which a hermetic test PATH must never do.
#
# Callers MUST link bash + whatever tools their target script needs into a
# stub dir BEFORE calling scrub_path, then prepend that stub dir ahead of the
# scrubbed PATH on every hermetic invocation.
#
# USE build_hermetic_bin FOR THAT -- it is the MUST above in one
# call. The rule was stated here and broken anyway, three times in one week
# (node, bun, uv/graphify), because a stub
# dir holding only the FAKED tool looks correct and is not. Per the
# enforcement-strength convention, that is the point where prose stops being
# the right layer:
#
#   stub="$work/bin"
#   build_hermetic_bin "$stub" sed grep mktemp     # bash is always included
#   hermetic_path="$stub:$(scrub_path "$PATH" node)"
#   hermetic_path_excludes "$hermetic_path" node || fail "node leaked in"
#
# And note the inverse mistake, which an allowlist does NOT protect you from on
# its own: never build the allowlist from a DIRECTORY. `dirname $(command -v
# sort)` is /usr/bin on Arch, which also ships bun/uv/node -- adopting it
# re-admits the very tool you are hiding. Name tools individually.

# Executable suffix for stub files: empty on every supported platform. Kept as a
# constant because callers still name their stub files through it.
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
