#!/usr/bin/env bash
# _hermetic-home.sh: sourced by every himmelctl test suite; the single shared winpath() (fails on an empty path) that suites use to hand node child paths.
_HERMETIC_UNAME="$(uname -s)"

winpath() {
  if [ -z "${1-}" ]; then
    echo "winpath: FATAL — called with an empty/missing path argument" >&2
    exit 1
  fi
  local _out
  case "$_HERMETIC_UNAME" in
    MINGW*|MSYS*|CYGWIN*)
      if ! command -v cygpath >/dev/null 2>&1; then
        echo "winpath: FATAL — cygpath not found on PATH (required on $(uname -s) to translate \"$1\" to a Windows-native path) — refusing to silently return the untranslated MSYS path, which node.exe/pwsh.exe cannot resolve" >&2
        exit 1
      fi
      if ! _out="$(cygpath -m "$1" 2>/dev/null)"; then
        echo "winpath: FATAL — cygpath -m \"$1\" failed: $(cygpath -m "$1" 2>&1 >/dev/null) — refusing to silently return the untranslated MSYS path, which node.exe/pwsh.exe cannot resolve" >&2
        exit 1
      fi
      ;;
    *) _out="$1" ;;
  esac
  if [ -z "$_out" ]; then
    echo "winpath: FATAL — resolved an EMPTY path for input \"$1\" — refusing to return \"\" (this is the exact leak shape: USERPROFILE/HIMMELCTL_CACHE_DIR/HIMMEL_LUNA_CONFIG_PATH built from an empty winpath() result silently fall through to the operator's real home)" >&2
    exit 1
  fi
  printf '%s' "$_out"
}
_HPROV_BASE="${TMPDIR:-${HOME:-.}/himmel_tmp}"
mkdir -p "$_HPROV_BASE" || { echo "hermetic-home: FATAL — no scratch root for HIMMEL_PROVENANCE_DIR" >&2; exit 1; }
# prim-ok: tmp-reap.sh FAMILIES reaps himmel-prov.*; a prim.* name would leak (nothing reaps it)
HIMMEL_PROVENANCE_DIR="$(mktemp -d "${_HPROV_BASE%/}/himmel-prov.XXXXXX")" || { echo "hermetic-home: FATAL — no scratch dir for HIMMEL_PROVENANCE_DIR" >&2; exit 1; }; export HIMMEL_PROVENANCE_DIR
_hermetic_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HIMMELCTL_OPERATOR_PROC="$_hermetic_dir/fixtures/operator-proc-clean"
export HOME="$HIMMEL_PROVENANCE_DIR/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME" || exit 1
unset HIMMEL_LUNA_CONFIG_PATH
export HIMMEL_USER_SCOPE_INSTALL="${HIMMEL_USER_SCOPE_INSTALL-1}"
export HIMMEL_CONFIG_AUDIT_ENV_FILE="$HIMMEL_PROVENANCE_DIR/no.env"
