#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fam=""
if [ "${1:-}" = "--family" ] && { [ "$#" -lt 2 ] || [ -z "$2" ]; }; then
    echo "usage: floor-review.sh [--family claude|gemini|codex] [args...] (--family needs a value)" >&2
    exit 2
fi
if [ "${1:-}" = "--family" ]; then
    fam="$2"
    shift 2
else
    line=$(bash "$here/../handover/single-family.sh") || line="mode=none family=none"
    mode="${line#mode=}"; mode="${mode%% *}"
    fam="${line##*family=}"
    if [ "$mode" != declared ] && [ "$mode" != fallback ]; then
        echo "floor-review: no review family is declared (mode=$mode); set CR_SINGLE_FAMILY in ~/.himmel/config.json .policy, or pass --family. Nothing spent." >&2
        exit 3
    fi
fi

case "$fam" in
    claude)
        exec bash "$here/claude-floor-review.sh" "$@"
        ;;
    gemini|codex)
        echo "floor-review: the $fam floor review needs an isolated headless $fam dispatcher (a fresh, context-free, tool-restricted $fam session that signs its artifact), and that dispatcher is not installed yet. Nothing spent; the gate refuses a $fam-floor artifact that was not signed by it." >&2
        exit 3
        ;;
    *)
        echo "floor-review: unknown review family '$fam' (expected claude, gemini or codex)" >&2
        exit 2
        ;;
esac
