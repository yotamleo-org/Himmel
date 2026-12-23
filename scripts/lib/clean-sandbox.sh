#!/usr/bin/env bash
# clean-sandbox.sh — the ONE sanctioned way to observe a command against a
# clean environment.
#
set -uo pipefail

SANDBOX_PATH="/usr/local/bin:/usr/bin:/bin"
node_bin=$(command -v node 2>/dev/null) || node_bin=""
case "$node_bin" in
    /*)
        node_dir=${node_bin%/*}
        [ -n "$node_dir" ] || node_dir=/
        case ":$SANDBOX_PATH:" in
            *":$node_dir:"*) ;;
            *) SANDBOX_PATH="$SANDBOX_PATH:$node_dir" ;;
        esac
        ;;
esac

die() { echo "clean-sandbox: $*" >&2; exit 2; }

keep=""
allow_handover=0
scratch=""
while [ $# -gt 0 ]; do
    case "$1" in
        --keep)
            [ $# -ge 2 ] || die "--keep needs a VAR name"
            case "$2" in
                ''|[0-9]*|*[!A-Za-z0-9_]*) die "--keep: '$2' is not a valid variable name" ;;
            esac
            case "$2" in
                HOME|PATH|TMPDIR|HIMMEL_PROVENANCE_DIR|HIMMELCTL_CACHE_DIR)
                    die "--keep $2: launcher-owned (set to a scratch value), cannot be kept" ;;
            esac
            keep="$keep $2"
            shift 2
            ;;
        --allow-handover-dir) allow_handover=1; shift ;;
        --scratch)
            [ $# -ge 2 ] || die "--scratch needs a DIR"
            scratch="$2"
            shift 2
            ;;
        --) shift; break ;;
        *) die "unknown argument '$1' (usage: clean-sandbox.sh [--keep VAR]... [--allow-handover-dir] [--scratch DIR] -- cmd args...)" ;;
    esac
done
[ $# -ge 1 ] || die "no command given (expected '-- cmd args...')"

for v in $keep; do
    if [ "$v" = HANDOVER_DIR ] && [ "$allow_handover" -ne 1 ]; then
        die "--keep HANDOVER_DIR refused: it points the child at the operator's real handover state; add --allow-handover-dir if that is the intent"
    fi
done

if [ -z "$scratch" ]; then
    # prim-ok: the clean-sandbox. prefix is a scripts/tmp-reap.sh FAMILIES entry that tmpdir's prim. prefix would leave unreaped
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/clean-sandbox.XXXXXX") || die "could not create a scratch dir under ${TMPDIR:-/tmp}"
fi
mkdir -p "$scratch/home" "$scratch/prov" "$scratch/cache" "$scratch/tmp" || die "could not create scratch subdirs under $scratch"
scratch=$(cd "$scratch" && pwd) || die "could not resolve scratch dir '$scratch'"

envargs=(
    "HOME=$scratch/home"
    "PATH=$SANDBOX_PATH"
    "HIMMEL_PROVENANCE_DIR=$scratch/prov"
    "HIMMELCTL_CACHE_DIR=$scratch/cache"
    "TMPDIR=$scratch/tmp"
)
notes=""
nl=$'\n'
for v in $keep; do
    if printenv "$v" >/dev/null 2>&1; then
        val=$(printenv "$v"; printf x)
        val=${val%x}
        envargs+=("$v=${val%"$nl"}")
    else
        notes="$notes $v"
    fi
done

{
    echo "clean-sandbox: scratch=$scratch"
    echo "clean-sandbox: env passed to the child (env -i; nothing else is inherited):"
    for kv in "${envargs[@]}"; do
        name=${kv%%=*}
        value=${kv#*=}
        case $(printf '%s' "$name" | tr '[:lower:]' '[:upper:]') in
            *TOKEN*|*KEY*|*SECRET*|*PASS*) value='***' ;;
        esac
        printf '  %s=%s\n' "$name" "$value"
    done
    for v in $notes; do
        echo "clean-sandbox: --keep $v: not set in the caller, not passed"
    done
} >&2

exec env -i "${envargs[@]}" "$@"
