#!/usr/bin/env bash
# Promise: one sourced file decides whether a local suite runs in bwrap or direct, and only its own readonly constants and a read-only marker file can make it direct.
# Platform guard: bash 3.2 outside the Linux-only argv code; bwrap is resolved from /usr/bin or /bin, never from PATH.

_SB_LIBDIR=$(CDPATH="" cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)

_sb_is_readonly() {
  local _l
  _l=$(declare -p "$1" 2>/dev/null) || return 1
  _l=${_l#declare -}
  _l=${_l%% *}
  case "$_l" in *r*) return 0 ;; esac
  return 1
}

if ! _sb_is_readonly SUITE_SANDBOX_MARKER; then
  readonly SUITE_SANDBOX_MARKER="himmel-suite-sandbox v1"
fi

if ! _sb_is_readonly SUITE_DIRECT; then
  SUITE_DIRECT="
*/scripts/lib/test-afk-sudo.sh  checks real root ownership and file groups, which a user namespace does not map
*/scripts/lib/test-suite-bwrap.sh  needs-nested-namespace-or-systemd-run
*/scripts/evidence/test-record.sh  needs-nested-namespace-or-systemd-run
*/scripts/evidence/test-verify.sh  needs-nested-namespace-or-systemd-run
"
  readonly SUITE_DIRECT
fi

if ! _sb_is_readonly SUITE_NET_HOST; then
  SUITE_NET_HOST=""
  readonly SUITE_NET_HOST
fi

_sb_uname() { uname -s; }
_sb_marker_path() { printf '%s' /run/.himmel-suite-sandbox; }
_sb_rented_path() { printf '%s' /etc/himmel-rented-machine; }
_sb_sysdir() { printf '/%s' "$1"; }

_sb_scratch() {
  if ! type himmel_tmp_mkdir >/dev/null 2>&1 && [ -r "$_SB_LIBDIR/himmel-tmp.sh" ]; then
    # shellcheck source=himmel-tmp.sh
    . "$_SB_LIBDIR/himmel-tmp.sh"
  fi
  himmel_tmp_mkdir suite-bwrap
}

_sb_bwrap_bin() {
  local _d
  for _d in /usr/bin /bin; do
    if [ -x "$_d/bwrap" ]; then printf '%s' "$_d/bwrap"; return 0; fi
  done
  return 1
}

_sb_probe() {
  local _b
  _b=$(_sb_bwrap_bin) || return 1
  "$_b" --die-with-parent --unshare-pid --ro-bind / / --dev /dev --proc /proc true >/dev/null 2>&1
}

_sb_net_probe() {
  local _b
  _b=$(_sb_bwrap_bin) || return 1
  "$_b" --die-with-parent --unshare-pid --unshare-net --ro-bind / / --dev /dev --proc /proc true >/dev/null 2>&1
}

_sb_overlay_ok() {
  local _b
  _b=$(_sb_bwrap_bin) || return 1
  "$_b" --die-with-parent --unshare-pid --ro-bind / / --dev /dev --proc /proc \
    --overlay-src "$1" --tmp-overlay "$1" true >/dev/null 2>&1
}

_sb_marker_ok() {
  local _p _c _n _len
  _p=$(_sb_marker_path)
  [ -f "$_p" ] && [ ! -L "$_p" ] && [ ! -w "$_p" ] || return 1
  _c=$(cat -- "$_p" 2>/dev/null) || return 1
  [ "$_c" = "$SUITE_SANDBOX_MARKER" ] || return 1
  _n=$(wc -c < "$_p" 2>/dev/null) || return 1
  _n=${_n//[[:space:]]/}
  _len=${#SUITE_SANDBOX_MARKER}
  [ "$_n" = "$_len" ] || [ "$_n" = "$((_len + 1))" ]
}

_sb_rented() {
  local _p
  _p=$(_sb_rented_path)
  [ -f "$_p" ] && [ ! -L "$_p" ] && [ ! -O "$_p" ] && [ ! -w "$_p" ]
}

_sb_home_bad() {
  local _root _h _hr
  _root=$(CDPATH='' cd -P -- "${REPO_ROOT:-$PWD}" 2>/dev/null && pwd -P) || _root="${REPO_ROOT:-$PWD}"
  _hr=$(CDPATH='' cd -P -- "${HOME:-/}" 2>/dev/null && pwd -P) || _hr="${HOME:-}"
  for _h in "${HOME:-}" "$_hr"; do
    case "$_h" in ''|/) return 0 ;; esac
    case "$_h/" in "$_root"/*) return 0 ;; esac
  done
  return 1
}

_sb_glob_reason() {
  local _glob _reason
  while read -r _glob _reason; do
    [ -n "$_glob" ] || continue
    # shellcheck disable=SC2254  # the list entries are patterns
    case "/$2" in $_glob) printf '%s' "$_reason"; return 0 ;; esac
  done <<< "$1"
  return 1
}
_sb_direct_reason() { _sb_glob_reason "$SUITE_DIRECT" "$1"; }
_sb_net_host_reason() { if _sb_rented; then printf 'rented machine'; else _sb_glob_reason "$SUITE_NET_HOST" "$1"; fi; }

_sb_has_overlay_header() {
  [ -f "$1" ] || return 1
  head -n 30 -- "$1" 2>/dev/null | grep -Eq '^# suite-sandbox: git-overlay[[:space:]]*$'  # read-sink-ok: the suite file the caller runs, matched for one header line and never echoed
}

suite_bwrap_decide() {
  local _arg="" _setup="" _suite _mode _r
  while [ $# -gt 0 ]; do
    case "$1" in
      --arg) [ $# -ge 2 ] || return 2; _arg=$2; shift 2 ;;
      --setup) [ $# -ge 2 ] || return 2; _setup=$2; shift 2 ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  _suite=${1-}
  [ -n "$_suite" ] || { echo "suite_bwrap_decide: no suite given" >&2; return 2; }
  _mode=${SUITE_SANDBOX:-auto}
  case "$_mode" in
    auto|bwrap|off) ;;
    *) printf 'ERROR: SUITE_SANDBOX="%s" is invalid — must be auto, bwrap, or off.\n' "$_mode" >&2; return 2 ;;
  esac
  if [ "$_mode" = off ]; then echo "direct env SUITE_SANDBOX=off"; return 0; fi
  if _sb_marker_ok; then echo "direct nested already sandboxed"; return 0; fi
  if [ "$_mode" = auto ]; then
    if [ "$(_sb_uname)" != Linux ]; then echo "direct platform not Linux"; return 0; fi
    if [ "${GITHUB_ACTIONS:-}" = true ]; then echo "direct env CI runner"; return 0; fi
    if [ -n "$_arg" ]; then echo "direct arg $_arg"; return 0; fi
    if ! _sb_probe; then echo "direct platform bwrap missing or cannot create a namespace"; return 0; fi
  elif ! _sb_probe; then
    echo "suite_bwrap_decide: SUITE_SANDBOX=bwrap, but bwrap is missing or cannot create a namespace here — refusing" >&2
    return 2
  fi
  if _sb_home_bad; then
    if [ "$_mode" = bwrap ]; then
      echo "suite_bwrap_decide: SUITE_SANDBOX=bwrap, but HOME cannot be made private — refusing" >&2
      return 2
    fi
    echo "direct env HOME cannot be made private"
    return 0
  fi
  if [ -n "$_setup" ]; then
    if [ "$_mode" = bwrap ]; then
      echo "suite_bwrap_decide: SUITE_SANDBOX=bwrap, but $_setup — refusing" >&2
      return 2
    fi
    echo "direct setup $_setup"
    return 0
  fi
  if _r=$(_sb_direct_reason "$_suite"); then echo "direct allowlist $_r"; return 0; fi
  _sb_net_host_reason "$_suite" >/dev/null || _sb_net_probe || { echo "suite_bwrap_decide: bwrap works here but cannot unshare the network namespace — refusing, never running direct" >&2; return 2; }
  echo bwrap
}

# shellcheck disable=SC2016  # expands inside the sandbox
_SBX_REAP='"$@" 9>&-; rc=$?
IFS= read -r l </proc/$$/stat; set -- ${l##*) }; pg=$3; n=0
while :; do
  left=""
  for s in /proc/[0-9]*/stat; do
    p=${s#/proc/}; p=${p%/stat}
    [ "$p" != 1 ] && [ "$p" != "$$" ] || continue
    IFS= read -r l <"$s" 2>/dev/null || continue
    set -- ${l##*) }
    [ "$3" != "$pg" ] || [ "$1" = Z ] || left="$left $p"
  done
  [ -n "$left" ] && [ "$n" -lt 5 ] || break
  sleep 0.2; n=$((n + 1))
done
for p in $left; do
  printf "process survived the suite: pid %s (%s)\n" "$p" "$(tr "\0" " " </proc/$p/cmdline | cut -c1-120)"
done >&9
exit "$rc"'

_sbx_head=() _sbx_base=() _sbx_mask=() _sbx_envu=() _sbx_pw="" _SB_EXTRA_BINDS=()
_sbx_is_same_or_ancestor() {
  local cand="$1" a
  [ -n "$2" ] && [ -d "$2" ] || return 1
  a=$(CDPATH='' cd -P -- "$2" && pwd -P && printf x) || return 1
  a="${a%x}"; a="${a%$'\n'}"
  case "$a" in /*) ;; *) return 1 ;; esac
  while :; do
    [ "$cand" -ef "$a" ] && return 0
    [ "$a" = "/" ] && return 1
    a="${a%/*}"; [ -n "$a" ] || a="/"
  done
}
_sbx_no_submount() {
  [ -r /proc/self/mountinfo ] || return 1
  _SBX_P="$1" awk '
    BEGIN { p = ENVIRON["_SBX_P"] "/" }
    {
      mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\012/, "\n", mp); gsub(/\\134/, "\\", mp)
      if (index(mp, p) == 1) exit 1
    }
  ' /proc/self/mountinfo
}
_sbx_real_file() {
  local f="$1" l n=0 d parent
  _SBX_REAL_OUT=""
  while [ -L "$f" ] && [ "$n" -lt 40 ]; do
    l=$(readlink -- "$f" && printf x) || return 1
    l="${l%x}"; l="${l%$'\n'}"
    case "$l" in /*) f="$l" ;; *) f="${f%/*}/$l" ;; esac
    n=$((n + 1))
  done
  [ ! -L "$f" ] || return 1
  parent="${f%/*}"; parent="${parent:-/}"
  d=$(CDPATH='' cd -P -- "$parent" && pwd -P && printf x) || return 1
  d="${d%x}"; d="${d%$'\n'}"
  _SBX_REAL_OUT="${d%/}/${f##*/}"
  [ "$_SBX_REAL_OUT" -ef "$1" ] || { _SBX_REAL_OUT=""; return 1; }
}
_sbx_dir_contains_inode() {
  local dir="$1" real="$2" hit
  [ -n "$real" ] || return 1
  hit=$(find -P "$dir" -samefile "$real" -print -quit) || return 0
  [ -n "$hit" ]
}

_sb_cred_name() {
  case "$1" in
    DOCKER_AUTH_CONFIG|GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN|NPM_TOKEN|NODE_AUTH_TOKEN|HF_TOKEN|SLACK_BOT_TOKEN) return 0 ;;
    ANTHROPIC_*|OPENAI_*|OPENROUTER_*|AWS_*|GOOGLE_APPLICATION_CREDENTIALS|SSH_AUTH_SOCK|SSH_AGENT_PID) return 0 ;;
    *_TOKEN|*_API_KEY|*_APIKEY|*_SECRET|*_SECRET_KEY|*_ACCESS_KEY|*_PASSWORD|*_PASSWD|*_CREDENTIALS) return 0 ;;
  esac
  return 1
}

_sb_cred_unsetenv() {
  local _v
  for _v in $(compgen -e); do
    case "$_v" in ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) continue ;; esac
    ! _sb_cred_name "$_v" || printf '%s\n' "$_v"
  done
}

_sb_node_modules() {
  find "$1" -maxdepth 4 -name .git -prune -o -name node_modules -type d -prune -print 2>/dev/null | LC_ALL=C sort
}

_sb_user_owned_root_args() {
  local _e _h
  _h=$(_sb_sysdir home)
  _SB_ROOT_ARGS=(--ro-bind / /)
  for _e in "$_h" "$_h"/* "$_h"/.[!.]* "$_h"/..?*; do [ ! -L "$_e" ] || return 0; done
  _SB_ROOT_ARGS=()
  for _e in /* /.[!.]* /..?*; do
    if [ -L "$_e" ]; then _SB_ROOT_ARGS+=(--symlink "$(readlink "$_e")" "$_e"); continue; fi
    case "$_e" in "$_h"|/dev|/proc|/run|"$(_sb_sysdir tmp)") continue ;; esac
    [ ! -e "$_e" ] || _SB_ROOT_ARGS+=(--ro-bind-try "$_e" "$_e")
  done
  _SB_ROOT_ARGS+=(--dir "$_h")
  for _e in "$_h"/* "$_h"/.[!.]* "$_h"/..?*; do
    [ ! -e "$_e" ] || _SB_ROOT_ARGS+=(--ro-bind-try "$_e" "$_e")
  done
}

_sandbox_setup() {
  local _root="$1" _suite="$2" _tmp="$3" _home_rw="$4"
  local _d _r _common _primary _path _repo_env="" _prim_env="" _nm _sub _hit _hv
  if ! type himmel_tmp_home_root >/dev/null 2>&1 && [ -r "$_SB_LIBDIR/himmel-tmp.sh" ]; then
    # shellcheck source=himmel-tmp.sh
    . "$_SB_LIBDIR/himmel-tmp.sh"
  fi
  _sbx_pw=$(himmel_tmp_home_root 2>/dev/null) && _sbx_pw="${_sbx_pw%/himmel_tmp}" || _sbx_pw="$HOME"
  _sbx_head=("$_sb_bin" --die-with-parent --unshare-pid)
  if _sb_net_host_reason "$_suite" >/dev/null; then _hit=1; else _hit=0; fi
  [ "$_hit" -eq 1 ] || _sbx_head+=(--unshare-net)
  _sb_user_owned_root_args
  _sbx_head+=("${_SB_ROOT_ARGS[@]}" --dev /dev --proc /proc
    --new-session
    --tmpfs "$(_sb_sysdir tmp)" --tmpfs /run --ro-bind-data 3 "$(_sb_marker_path)")
  _sbx_base=() _sbx_mask=()
  IFS=: read -ra _path <<< "$PATH"
  _common=$(git -C "$_root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || _common=""  # swallow-ok: a root that is not a repo has no common dir
  case "$_common" in /?*) ;; *) _common="" ;; esac
  _primary=""
  case "$_common/" in "$_root"/*|/) ;; *) _primary="${_common%/.git}" ;; esac
  if [ -f "$_root/.env" ]; then
    _sbx_real_file "$_root/.env" || { echo "suite-bwrap: cannot resolve $_root/.env to mask it — refusing" >&2; return 1; }
    _repo_env="$_SBX_REAL_OUT"
  fi
  if [ -n "$_primary" ] && [ -f "$_primary/.env" ]; then
    _sbx_real_file "$_primary/.env" || { echo "suite-bwrap: cannot resolve $_primary/.env to mask it — refusing" >&2; return 1; }
    _prim_env="$_SBX_REAL_OUT"
  fi
  for _d in "$HOME/.local/bin" "$HOME/.local/lib" "$HOME/.local/opt" \
    "$HOME/.local/share/claude" "$HOME/.local/share/uv" "$HOME/.bun/bin" \
    "$HOME/.bun/install/global" ${_path[@]+"${_path[@]}"}; do
    while [ "${_d%/}" != "$_d" ]; do _d="${_d%/}"; done
    case "$_d" in "$HOME"/*|"$_sbx_pw"/*) ;; *) continue ;; esac
    case "/$_d/" in */./*|*/../*) continue ;; esac
    [ -d "$_d" ] || continue
    _r=$(CDPATH='' cd -P -- "$_d" && pwd -P && printf x) || continue
    _r="${_r%x}"; _r="${_r%$'\n'}"
    [ "$_r" -ef "$_d" ] || continue
    [ "$_r" != "/" ] || continue
    [ ! "$_r" -ef / ] || continue
    case "$HOME/" in "$_r"/*) continue ;; esac
    case "$_sbx_pw/" in "$_r"/*) continue ;; esac
    case "$_root/" in "$_r"/*) continue ;; esac
    [ -z "$_primary" ] || case "$_primary/" in "$_r"/*) continue ;; esac
    ! _sbx_is_same_or_ancestor "$_r" "$HOME" || continue
    ! _sbx_is_same_or_ancestor "$_r" "$_sbx_pw" || continue
    ! _sbx_is_same_or_ancestor "$_r" "$_root" || continue
    [ -z "$_primary" ] || ! _sbx_is_same_or_ancestor "$_r" "$_primary" || continue
    [ -z "$_repo_env" ] || ! _sbx_is_same_or_ancestor "$_r" "${_repo_env%/*}" || continue
    [ -z "$_prim_env" ] || ! _sbx_is_same_or_ancestor "$_r" "${_prim_env%/*}" || continue
    [ ! -f "$_r/.env" ] || [ ! "$_r/.env" -ef "$_root/.env" ] || continue
    [ -z "$_primary" ] || [ ! -f "$_r/.env" ] || [ ! "$_r/.env" -ef "$_primary/.env" ] || continue
    ! _sbx_dir_contains_inode "$_r" "$_repo_env" || continue
    ! _sbx_dir_contains_inode "$_r" "$_prim_env" || continue
    _sbx_no_submount "$_r" || continue
    _sbx_base+=(--ro-bind "$_r" "$_d")
  done
  case "$_common/" in
    "$_root"/*|/) ;;
    *)
      _sbx_base+=(--ro-bind "$_primary" "$_primary")
      [ -z "$_prim_env" ] || _sbx_mask+=(--ro-bind-data 4 "$_prim_env")
      ;;
  esac
  for _d in ${_GIT_TEST_ENV_TEMPLATE_DIRS[@]+"${_GIT_TEST_ENV_TEMPLATE_DIRS[@]}"}; do
    [ -z "$_d" ] || _sbx_base+=(--ro-bind-try "$_d" "$_d")
  done
  if [ "$_hit" -eq 1 ]; then
    for _d in /run/systemd/resolve /run/NetworkManager /run/resolvconf; do
      _sbx_base+=(--ro-bind-try "$_d" "$_d")
    done
  fi
  for _d in ${_SB_EXTRA_BINDS[@]+"${_SB_EXTRA_BINDS[@]}"}; do
    _sbx_base+=(--bind "$_d" "$_d")
  done
  _sbx_base+=(--bind "$_root" "$_root")
  [ ! -f "$_root/.git" ] || _sbx_base+=(--ro-bind "$_root/.git" "$_root/.git")
  _d="$_common"
  [ -n "$_d" ] || [ ! -d "$_root/.git" ] || _d="$_root/.git"
  if [ -n "$_d" ]; then
    if _sb_has_overlay_header "$_suite" && _sb_overlay_ok "$_d"; then
      _sbx_base+=(--overlay-src "$_d" --tmp-overlay "$_d")
    else
      ! _sb_has_overlay_header "$_suite" || echo "suite-bwrap: $_suite asks for a writable git copy (suite-sandbox: git-overlay), but bubblewrap cannot mount a writable git copy (installed: $("$_sb_bin" --version 2>/dev/null)), so the git folder stays read-only" >&2
      _sbx_base+=(--ro-bind "$_d" "$_d")
    fi
  fi
  while IFS= read -r _nm; do
    [ -n "$_nm" ] || continue
    _sbx_base+=(--ro-bind "$_nm" "$_nm")
    for _sub in .vite .vitest; do
      [ ! -d "$_nm/$_sub" ] || _sbx_base+=(--tmpfs "$_nm/$_sub")
    done
  done <<< "$(_sb_node_modules "$_root")"
  _sbx_base+=(--ro-bind-try "$HOME/.bun/install/cache" "$HOME/.bun/install/cache")
  [ -z "$_repo_env" ] || _sbx_mask+=(--ro-bind-data 5 "$_repo_env")
  _sbx_envu=()
  while IFS= read -r _nm; do
    [ -z "$_nm" ] || { _sbx_base+=(--unsetenv "$_nm"); _sbx_envu+=(-u "$_nm"); }
  done <<< "$(_sb_cred_unsetenv)"
  for _nm in TMPDIR TMP TEMP; do
    eval "_hv=\${$_nm-}"
    [ -n "$_hv" ] || continue
    case "$_hv/" in "$_tmp"/*) ;; *) _sbx_base+=(--setenv "$_nm" "$_tmp") ;; esac
  done
  _sbx_base+=(--unsetenv XDG_CONFIG_HOME --unsetenv XDG_STATE_HOME
    --unsetenv XDG_CACHE_HOME --unsetenv XDG_DATA_HOME
    --unsetenv XDG_RUNTIME_DIR --unsetenv DBUS_SESSION_BUS_ADDRESS --chdir "$PWD")
  _sbx=()
  if [ "${#_sbx_envu[@]}" -gt 0 ]; then
    for _nm in /usr/bin/env /bin/env; do [ ! -x "$_nm" ] || { _sbx=("$_nm" "${_sbx_envu[@]}"); break; }; done
    [ "${#_sbx[@]}" -gt 0 ] || { echo "suite-bwrap: no env in /usr/bin or /bin to clear the bwrap process environment" >&2; return 1; }
  fi
  [ "${#_sbx_mask[@]}" -eq 0 ] || _sbx+=(/bin/sh -c 'exec "$@" 4</dev/null 5</dev/null' sh)
  _sbx+=("${_sbx_head[@]}" --bind "$_tmp/.vartmp" "$(_sb_sysdir var/tmp)")
  [ "$_sbx_pw" = "$HOME" ] || [ ! -d "$_sbx_pw" ] || _sbx+=(--bind "$_tmp/.pwhome" "$_sbx_pw")
  if [ -n "$_home_rw" ]; then _sbx+=(--bind "$_home_rw" "$HOME"); else _sbx+=(--bind "$_tmp/.home" "$HOME"); fi
  _sbx+=("${_sbx_base[@]}" --bind "$_tmp" "$_tmp"
    ${_sbx_mask[@]+"${_sbx_mask[@]}"})
  _sbx+=(--remount-ro /)
  _sbx+=(bash -c "$_SBX_REAP" sbx)
}

_suite_bwrap_build() {
  local _home_rw="" _tmp="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}/suite-bwrap-argv" _suite _sb_bin
  _SB_EXTRA_BINDS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --home-rw) [ $# -ge 2 ] || return 2; _home_rw=$2; shift 2 ;;
      --tmp) [ $# -ge 2 ] || return 2; _tmp=$2; shift 2 ;;
      --bind) [ $# -ge 2 ] || return 2; _SB_EXTRA_BINDS+=("$2"); shift 2 ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  _suite=${1-}
  [ -n "$_suite" ] || return 2
  _sb_bin=$(_sb_bwrap_bin) || { echo "suite-bwrap: no bwrap in /usr/bin or /bin" >&2; return 1; }
  _sandbox_setup "${REPO_ROOT:-$PWD}" "$_suite" "$_tmp" "$_home_rw" || return 1
  SUITE_BWRAP_ARGV=("${_sbx[@]}")
}

suite_bwrap_argv() {
  _suite_bwrap_build "$@"
}

suite_bwrap_prepare_tmp() {
  local _t=$1 _nm _sub
  for _sub in .home .pwhome .vartmp; do
    [ ! -L "$_t/$_sub" ] && mkdir -p "$_t/$_sub" && chmod go-w "$_t/$_sub" || return 1
  done
  while IFS= read -r _nm; do
    [ -n "$_nm" ] || continue
    for _sub in .vite .vitest; do mkdir -p "$_nm/$_sub" 2>/dev/null || true; done  # swallow-ok: an unwritable node_modules just gets no cache mount
  done <<< "$(_sb_node_modules "${REPO_ROOT:-$PWD}")"
}

suite_bwrap_exec() {
  local _dec_opts=() _build_opts=() _suite _dec _tag _reason _tmp _rc _root
  while [ $# -gt 0 ]; do
    case "$1" in
      --arg|--setup) [ $# -ge 2 ] || return 2; _dec_opts+=("$1" "$2"); shift 2 ;;
      --home-rw|--bind) [ $# -ge 2 ] || return 2; _build_opts+=("$1" "$2"); shift 2 ;;
      *) break ;;
    esac
  done
  _suite=${1-}
  [ -n "$_suite" ] && [ "${2-}" = -- ] || { echo "usage: suite_bwrap_exec [opts] <suite> -- <cmd...>" >&2; return 2; }
  shift 2
  [ $# -gt 0 ] || return 2
  _dec=$(suite_bwrap_decide ${_dec_opts[@]+"${_dec_opts[@]}"} "$_suite") || return $?
  case "$_dec" in
    bwrap) ;;
    "direct "*)
      _tag=${_dec#direct }; _reason=${_tag#* }; _tag=${_tag%% *}
      printf 'suite-sandbox: direct %s (%s)\n' "$_tag" "$_reason" >&2
      "$@"
      return $?
      ;;
    *) echo "suite-bwrap: unreadable decision [$_dec]" >&2; return 2 ;;
  esac
  _root="${REPO_ROOT:-$PWD}"
  _tmp=$(_sb_scratch "$_root") || return 2
  suite_bwrap_prepare_tmp "$_tmp" || { rm -rf "$_tmp"; return 2; }
  if ! _suite_bwrap_build ${_build_opts[@]+"${_build_opts[@]}"} --tmp "$_tmp" "$_suite"; then
    rm -rf "$_tmp"
    return 2
  fi
  echo "suite-sandbox: bwrap" >&2
  _rc=0
  "${SUITE_BWRAP_ARGV[@]}" "$@" 3<<<"$SUITE_SANDBOX_MARKER" 9>&2 || _rc=$?
  rm -rf "$_tmp"
  return "$_rc"
}

# shellcheck disable=SC2034
_SUITE_BWRAP_LOADED=1
