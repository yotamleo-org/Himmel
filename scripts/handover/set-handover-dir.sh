#!/usr/bin/env bash
# set-handover-dir.sh — idempotently set HANDOVER_DIR in the repo .env.
# Exit: 0 written or read succeeded, 1 usage, input, or read/write error, 2 handover dir does not exist.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/env-append.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$SCRIPT_DIR/../lib/env-append.sh"

HDIR=""
ENV_FILE=""
INLINE=0
READ_MODE=""
READ_ROOT=""

usage() {
    cat <<'EOF'
set-handover-dir.sh — idempotently set or read HANDOVER_DIR in the repo .env.

Usage:
  set-handover-dir.sh <handover-dir> [--env-file <path>]
  set-handover-dir.sh --inline [--env-file <path>]
  set-handover-dir.sh --read-env [--root <repo-root>]
  set-handover-dir.sh --read-config
  set-handover-dir.sh -h | --help

Options:
  <handover-dir>     Existing handover state root directory (Mode B). Stored
                     canonicalized with forward slashes.
  --inline           Mode A: write an empty HANDOVER_DIR= line so handover
                     state stays under <repo-root>/handovers.
  --env-file <path>  Target .env file (also --env-file=<path>). Default:
                     <primary-checkout-root>/.env (or script-relative outside
                     a git repository).
  --read-env         Read HANDOVER_DIR from .env only and print
                     HANDOVER_DIR=<path>, HANDOVER_DIR=<not-a-directory>, or
                     unset.
  --root <dir>       Repository root for --read-env (default: primary checkout
                     root from git, else script-relative root).
  --read-config      Read HANDOVER_DIR from layered config and print
                     HANDOVER_DIR=<path>, HANDOVER_DIR=<not-a-directory>, or
                     unset.
  -h, --help         Print this help and exit 0.

Behavior:
  Replaces the first active HANDOVER_DIR= line in place (following up to 20
  symlinks and preserving file mode when readable), leaving commented lines
  untouched, or appends a new line when absent.

Exit codes:
  0  Written (or already set), read succeeded, or --help.
  1  Usage or input error, conflicting flags, target .env is not a regular
     file, temp-file creation failed, or read helper failed.
  2  <handover-dir> does not exist.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --env-file)   ENV_FILE="${2:-}"; shift 2 ;;
        --env-file=*) ENV_FILE="${1#--env-file=}"; shift ;;
        --inline)     INLINE=1; shift ;;
        --read-env)    READ_MODE=dotenv; shift ;;
        --read-config) READ_MODE=config; shift ;;
        --root)        READ_ROOT="${2:-}"; shift 2 ;;
        -h|--help)    usage; exit 0 ;;
        -*)           echo "ERR set-handover-dir: unknown flag: $1" >&2; exit 1 ;;
        *)
            if [ -z "$HDIR" ]; then HDIR="$1"; shift
            else echo "ERR set-handover-dir: unexpected arg: $1" >&2; exit 1; fi
            ;;
    esac
done

if [ "$INLINE" -eq 1 ] && [ -n "$HDIR" ]; then
    echo "ERR set-handover-dir: --inline takes no handover dir" >&2
    exit 1
fi

if [ -n "$READ_MODE" ]; then
    if [ "$INLINE" -eq 1 ] || [ -n "$HDIR" ]; then
        echo "ERR set-handover-dir: --read-env/--read-config take no handover dir and no --inline" >&2
        exit 1
    fi
    if [ -z "$READ_ROOT" ]; then
        if common=$(git rev-parse --git-common-dir 2>/dev/null); then # swallow-ok: not in a git repo takes the else branch, a script-relative root
            READ_ROOT="$(cd "$common/.." && pwd)"
        else
            READ_ROOT="$SCRIPT_DIR/../.."
        fi
    fi
    (
        unset HANDOVER_DIR
        if [ "$READ_MODE" = dotenv ]; then export HIMMEL_CONFIG_DIR=/nonexistent; fi
        # shellcheck source=scripts/lib/load-dotenv.sh
        # shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
        . "$SCRIPT_DIR/../lib/load-dotenv.sh" || exit 1
        if [ "$READ_MODE" = dotenv ]; then
            load_dotenv --root "$READ_ROOT" HANDOVER_DIR 2>/dev/null || exit 1
            if [ "${HANDOVER_DIR+set}" = set ]; then
                if [ -z "$HANDOVER_DIR" ] || [ -d "$HANDOVER_DIR" ]; then
                    printf 'HANDOVER_DIR=%s\n' "$HANDOVER_DIR"
                else
                    printf 'HANDOVER_DIR=<not-a-directory>\n'
                fi
            else
                echo unset
            fi
        else
            out=$(_himmel_config_layers HANDOVER_DIR) || exit 1
            if [ -n "$out" ]; then
                val="${out#*=}"
                if [ -n "$val" ] && [ ! -d "$val" ]; then
                    printf 'HANDOVER_DIR=<not-a-directory>\n'
                else
                    printf '%s\n' "$out"
                fi
            else
                echo unset
            fi
        fi
    )
    exit $?
fi

if [ "$INLINE" -eq 0 ] && [ -z "$HDIR" ]; then
    echo "Usage: set-handover-dir.sh <handover-dir> [--env-file <path>]" >&2
    echo "       set-handover-dir.sh --inline [--env-file <path>]" >&2
    exit 1
fi

if [ "$INLINE" -eq 0 ] && [ ! -d "$HDIR" ]; then
    echo "ERR set-handover-dir: handover dir does not exist: $HDIR" >&2
    echo "    Create it first (e.g. a 'handovers' dir in your state repo), then re-run." >&2
    exit 2
fi

# shellcheck disable=SC1003  # '\\' is a literal backslash for tr, not a quote escape
if [ "$INLINE" -eq 0 ]; then
    HDIR="$(cd "$HDIR" && pwd | tr '\\' '/')"
fi

if [ -z "$ENV_FILE" ]; then
    if common=$(git rev-parse --git-common-dir 2>/dev/null); then # swallow-ok: not in a git repo takes the else branch, a script-relative .env
        ENV_FILE="$(cd "$common/.." && pwd)/.env"
    else
        ENV_FILE="$SCRIPT_DIR/../../.env"
    fi
fi

if [ ! -e "$ENV_FILE" ]; then
    mkdir -p "$(dirname "$ENV_FILE")"
    : > "$ENV_FILE"
elif [ ! -f "$ENV_FILE" ]; then
    echo "ERR set-handover-dir: target is not a regular file: $ENV_FILE" >&2
    exit 1
fi

new_line="HANDOVER_DIR=$HDIR"

if grep -qE '^[[:space:]]*HANDOVER_DIR=' "$ENV_FILE"; then
    target="$ENV_FILE"
    hops=0
    while [ -L "$target" ] && [ "$hops" -lt 20 ]; do
        link=$(readlink "$target")
        case "$link" in
            /*) target="$link" ;;
            *)  target="$(dirname "$target")/$link" ;;
        esac
        hops=$((hops + 1))
    done
    tmp=$(mktemp "$target.XXXXXX") || { echo "ERR set-handover-dir: mktemp failed for $target" >&2; exit 1; }
    trap 'rm -f "$tmp"' EXIT
    perm=$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target" 2>/dev/null || echo '') # swallow-ok: an unreadable mode skips the chmod, the temp keeps its 0600
    if [ -n "$perm" ]; then chmod "$perm" "$tmp" 2>/dev/null || true; fi
    awk -v repl="$new_line" '
        !done && /^[[:space:]]*HANDOVER_DIR=/ { print repl; done=1; next }
        { print }
    ' "$ENV_FILE" > "$tmp"
    # prim-ok: the original .env mode is copied onto $tmp above; atomic_write would reset it to 0600 and drop the EXIT-trap cleanup shape.
    mv "$tmp" "$target"
    trap - EXIT
    echo "OK set-handover-dir: updated HANDOVER_DIR=$HDIR in $ENV_FILE"
else
    env_append_line "$ENV_FILE" "$new_line"
    echo "OK set-handover-dir: appended HANDOVER_DIR=$HDIR to $ENV_FILE"
fi
