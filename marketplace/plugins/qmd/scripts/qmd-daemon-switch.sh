#!/usr/bin/env bash
# qmd-daemon-switch.sh - operator on/off for the shared qmd daemon.
set -u

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
qmd-daemon-switch.sh - turns the shared qmd daemon off or on.

Usage:
  qmd-daemon-switch.sh off   create the flag file and stop the daemon
  qmd-daemon-switch.sh on    remove the flag file and run ensure-qmd-daemon.sh

While the flag file exists, no session starts the daemon.
'off' waits up to about 65 seconds for a launch that is under way. If the
launch still holds the lock then, a warning on stderr says so: run 'off' again.

Exit codes:
  off: 0 the flag is set and a daemon that was found got the stop signal (also
       after the warning above, when a launch may still bring one up)
       1 the flag could not be written or the daemon not signalled
  on:  1 the flag could not be removed, else the code of ensure-qmd-daemon.sh
  2    wrong argument

Environment:
  XDG_CACHE_HOME         the daemon pid is read from qmd/mcp.pid in it (default
                         ~/.cache)
  QMD_DAEMON_OFF_FLAG    the flag file (default ~/.himmel/state/qmd-daemon.off)
  QMD_DAEMON_DISABLED=1  keeps the daemon off; 'on' then removes the flag and
                         exits 0, but starts nothing
EOF
    exit 0 ;;
esac

QMD_DAEMON_OFF_FLAG="${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}"
pidfile="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/mcp.pid"
launch_lock="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/embed-swap.lock"
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# claim_dir DIR FILE TEXT: mkdir can say yes to two callers, so the one who creates FILE in DIR, in one step with TEXT, holds it.
claim_dir() {
  local rc=0
  # prim-ok: the plugin installs without scripts/lib; the one mkdir of every lock here, whose winner is settled below it
  mkdir "$1" 2>/dev/null || return 1
  ( set -C; { printf '%s\n' "$3" || exit 3; } > "$1/$2" ) 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ] || return 0
  [ "$rc" -ne 3 ] || rm -f "$1/$2"
  rmdir "$1" 2>/dev/null
  return 1
}

case "${1:-}" in
  off)
    mkdir -p "$(dirname -- "$QMD_DAEMON_OFF_FLAG")" || exit 1
    : > "$QMD_DAEMON_OFF_FLAG" || exit 1
    mkdir -p "$(dirname -- "$launch_lock")" 2>/dev/null
    have_lock=0
    lock_i=0
    while [ "$lock_i" -lt 65 ]; do
      if claim_dir "$launch_lock" pid "$$"; then have_lock=1; break; fi
      holder="$(cat "$launch_lock/pid" 2>/dev/null)"
      case "$holder" in
        ''|*[!0-9]*) ;;
        *)
          if ! kill -0 "$holder" 2>/dev/null && claim_dir "$launch_lock.reclaim" pid "$$"; then
            [ "$(cat "$launch_lock/pid" 2>/dev/null)" != "$holder" ] || rm -rf "$launch_lock"
            rm -f "$launch_lock.reclaim/pid"
            rmdir "$launch_lock.reclaim" 2>/dev/null
          fi
          ;;
      esac
      lock_i=$((lock_i + 1))
      sleep 1
    done
    if [ "$have_lock" -eq 1 ]; then
      echo off > "$launch_lock/role"
      trap 'rm -rf "$launch_lock"' EXIT
    else
      echo "qmd-daemon-switch: could not take $launch_lock in 65s; a launch may still be in flight - run off again to be sure" >&2
    fi
    pid="$(cat "$pidfile" 2>/dev/null || true)"
    case "$pid" in
      ''|*[!0-9]*|0) echo "qmd-daemon-switch: flag set; no running daemon found (no pid in $pidfile)" ;;
      *)
        row="$("${QMD_PS:-ps}" -o args= -p "$pid" 2>/dev/null || true)"
        case "$row" in
          *qmd*mcp*)
            if kill -TERM "$pid" 2>/dev/null; then
              echo "qmd-daemon-switch: flag set; sent SIGTERM to daemon pid $pid"
            else
              echo "qmd-daemon-switch: flag set, but could not signal daemon pid $pid (permission?); it may still be running" >&2
              exit 1
            fi
            ;;
          *) echo "qmd-daemon-switch: flag set; pid $pid in $pidfile is not a qmd mcp process, left alone" ;;
        esac
        ;;
    esac
    echo "qmd stays off across sessions until: bash \"$here/qmd-daemon-switch.sh\" on"
    ;;
  on)
    rm -f "$QMD_DAEMON_OFF_FLAG" || exit 1
    if [ "${QMD_DAEMON_DISABLED:-}" = "1" ]; then
      echo "qmd-daemon-switch: flag removed, but QMD_DAEMON_DISABLED=1 is still set in this environment; the daemon will not start until it is unset"
    else
      echo "qmd-daemon-switch: flag removed; starting the daemon"
    fi
    exec bash "$here/ensure-qmd-daemon.sh"
    ;;
  *)
    echo "usage: qmd-daemon-switch.sh on|off" >&2
    exit 2
    ;;
esac
