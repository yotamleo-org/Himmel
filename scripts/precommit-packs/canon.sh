#!/usr/bin/env bash
# Pure-bash path canonicalisation (no python3, no GNU `realpath -m`). Sourced
# by scripts/adopt.sh and by run.sh. Folds . and .. lexically, resolving every
# existing directory component through symlinks (cd -P).
_native_hooks_canon() {
  local p="$1" acc comp remaining resolved
  [[ "$p" == /* ]] || p="$PWD/$p"
  acc="/"
  remaining="$p"
  while [[ -n "$remaining" ]]; do
    remaining="${remaining#/}"
    case "$remaining" in
      */*) comp="${remaining%%/*}"; remaining="${remaining#*/}" ;;
      *) comp="$remaining"; remaining="" ;;
    esac
    case "$comp" in
      ""|.) : ;;
      ..)
        acc="${acc%/*}"
        [[ -n "$acc" ]] || acc="/"
        ;;
      *)
        if [[ "$acc" == "/" ]]; then
          acc="/$comp"
        else
          acc="$acc/$comp"
        fi
        if [[ -d "$acc" ]]; then
          if resolved="$(cd -P "$acc" 2>/dev/null && pwd -P)"; then
            acc="$resolved"
          fi
        fi
        ;;
    esac
  done
  printf '%s\n' "$acc"
}
