#!/usr/bin/env bash
# Promise: names the two halves of a vault's 40-Archive/ in one place; `dir` creates a half on first use, `list` only reads and never moves or creates anything.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail

USAGE="usage: vault-archive.sh dir <vault> <himmel|personal> | list <vault>"
die() { echo "vault-archive: $*" >&2; exit 2; }

cmd="${1:-}"
vault="${2:-}"
[ -n "$vault" ] && [ -d "$vault" ] || die "vault directory not found: ${vault:-<none>}; $USAGE"

case "$cmd" in
  dir)
    half="${3:-}"
    case "$half" in
      himmel|personal) ;;
      *) die "half must be himmel or personal, got: ${half:-<none>}" ;;
    esac
    mkdir -p "$vault/40-Archive/$half" || die "cannot create $vault/40-Archive/$half"
    printf '%s\n' "$vault/40-Archive/$half"
    ;;
  list)
    archive="$vault/40-Archive"
    count_half() {
      [ -d "$archive/$1" ] || { echo 0; return; }
      find "$archive/$1" -mindepth 1 -maxdepth 1 ! -name '_index.md' ! -name '.*' | wc -l | tr -d ' '
    }
    printf 'himmel: %s\n' "$(count_half himmel)"
    printf 'personal: %s\n' "$(count_half personal)"
    legacy=""
    if [ -d "$archive" ]; then
      legacy="$(find "$archive" -mindepth 1 -maxdepth 1 ! -name himmel ! -name personal ! -name '_index.md' ! -name '.*' | LC_ALL=C sort)"
    fi
    if [ -z "$legacy" ]; then
      echo "legacy-flat: 0"
    else
      printf 'legacy-flat: %s\n' "$(printf '%s\n' "$legacy" | wc -l | tr -d ' ')"
      printf '%s\n' "$legacy" | while IFS= read -r p; do printf '  %s\n' "40-Archive/${p#"$archive"/}"; done
    fi
    ;;
  *) die "$USAGE" ;;
esac
