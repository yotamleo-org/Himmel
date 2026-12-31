#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DEFAULT_ROOT="${HIMMEL_CLEAR_RETIRED_ROOT:-$(cd "$HERE/../.." && pwd -P)}"

case "${1:-}" in
    -h|--help)
        printf 'usage: clear-retired-harness-entries.sh [--apply] [--without-codex] [--root <checkout>]\n'
        printf 'Lists the retired-tool entries in the Codex and Antigravity settings and the checkout. Changes nothing without --apply. --without-codex leaves the Codex settings as they are.\n'
        exit 0
        ;;
esac

command -v node >/dev/null 2>&1 || { printf 'clear-retired-harness-entries: node is required; nothing was changed\n' >&2; exit 1; }

exec node "$HERE/clear-retired-harness-entries.mjs" --root "$DEFAULT_ROOT" "$@"
