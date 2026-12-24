#!/usr/bin/env bash
# scripts/t3/ready-wake.sh - guarantee a worker's READY reaches a chief, or fail loud (rc 2 when no target is reachable).
# Usage: ready-wake.sh check|send [--chief-thread <id>] [--pr <n>] [--url <url>] [--head <sha>]
# Platform: POSIX bash 3.2+.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

mode="${1:-}"
[ "$#" -gt 0 ] && shift
case "$mode" in check|send) ;; *) echo "usage: ready-wake.sh check|send [--chief-thread <id>] [--pr <n>] [--url <url>] [--head <sha>]" >&2; exit 2 ;; esac

target=""; pr=""; url=""; head=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --chief-thread|--pr|--url|--head)
            [ "$#" -ge 2 ] || { echo "READY-WAKE usage: $1 needs a value" >&2; exit 2; }
            case "$1" in
                --chief-thread) target="$2" ;;
                --pr) pr="$2" ;;
                --url) url="$2" ;;
                --head) head="$2" ;;
            esac
            shift 2 ;;
        *) echo "READY-WAKE usage: unknown arg: $1" >&2; exit 2 ;;
    esac
done

valid_target() {
    case "$target" in
        *[!A-Za-z0-9._:-]*|[!A-Za-z0-9]*)
            echo "READY-WAKE REFUSED: no chief wake target reachable (invalid chief thread id)" >&2
            exit 2 ;;
    esac
}

[ -z "$target" ] || valid_target
if [ "${T3_DELEGATED_CHILD:-}" = "1" ] || [ -n "${T3_PARENT_THREAD_ID:-}" ]; then
    echo "READY-WAKE mode=delegated-completion"
    exit 0
fi

[ -n "$target" ] || target="${HIMMEL_CHIEF_THREAD_ID:-}"
if [ -z "$target" ]; then
    echo "READY-WAKE REFUSED: no chief wake target reachable (not a delegated child; pass --chief-thread <id> or set HIMMEL_CHIEF_THREAD_ID)" >&2
    exit 2
fi
valid_target

if [ "$mode" = check ]; then
    echo "READY-WAKE mode=chief-send target=$target (checked, not sent)"
    exit 0
fi

msg="$(mktemp "${TMPDIR:?}/ready-wake-msg.XXXXXX")" || { echo "READY-WAKE FAILED: cannot make a message file" >&2; exit 1; }
trap 'rm -f "$msg"' EXIT
printf 'READY pr=%s url=%s head=%s\n' "${pr:-unknown}" "${url:-unknown}" "${head:-unknown}" > "$msg" || { echo "READY-WAKE FAILED: cannot write the message file" >&2; exit 1; }
send_cmd="${READY_WAKE_SEND_CMD:-$HERE/t3-send.sh}"
rc=0
"$send_cmd" "$target" "$msg" >/dev/null || rc=$?
if [ "$rc" -ne 0 ]; then
    echo "READY-WAKE FAILED: send to chief thread '$target' exited rc=$rc" >&2
    exit 1
fi
echo "READY-WAKE mode=chief-send target=$target"
exit 0
