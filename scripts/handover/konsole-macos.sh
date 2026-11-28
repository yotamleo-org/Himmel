#!/usr/bin/env bash
# scripts/handover/konsole-macos.sh - give headed-arm.sh a TTY
# on macOS, where konsole does not exist.
#
# This is a SHIM, not a port: it accepts the exact konsole argv headed-arm.sh
# already builds and translates it into the house macOS launch pattern
# (`open -a <App> <file>.command`, the same one arm-resume.sh uses for its
# crontab arms). headed-arm.sh's two launch branches are left byte-identical
# -- every existing test asserts their exact argv shape, and a shim keeps
# that contract instead of forking it per platform.
#
# Platform guard: macOS only, by construction - it shells out
# to `open -a`, which exists nowhere else. Linux keeps using
# konsole directly, so it never reaches this file.
# headed-arm.sh only defaults to it when `uname -s` is Darwin.
#
# Accepted argv (exactly what headed-arm.sh emits, nothing more):
#   --separate                  accepted and ignored -- see BLOCKING below
#   --workdir <dir>             cwd for the launched command
#   -p tabtitle=<name>          window/tab title
#   -e <cmd> [args...]          the command to run; everything after -e
#
# BLOCKING (load-bearing): konsole --separate stays in the foreground for the
# life of its window, and headed-arm.sh leans on exactly that -- it
# backgrounds this launcher, keeps the pid, and reads a dead pid as "the
# launch failed" (its codex-1 / r8-codex-4 fixes). `open -a` returns the
# instant the app is told to open, so a naive shim would exit immediately and
# make every successful launch look like a failure. This shim therefore waits
# for the launched command's own pid and blocks until that process exits, so
# its own lifetime is a faithful proxy for the window's -- the same guarantee
# --separate buys on KDE.
#
# App resolution (ARM_TERMINAL_APP / ARM_APP_DIRS, including
# $HOME/Applications where a user-installed iTerm typically lives) is shared
# with arm-resume.sh's own macOS headed launch via
# scripts/lib/macos-app-resolve.sh -- one copy of the decision
# instead of two drifting apart. A missing app WARNs and falls back to
# Terminal.app, which is present on every Mac -- fail open, never refuse a
# launch over a bad app name.
#
# Seams (tests only): KONSOLE_MACOS_STARTUP_TICKS overrides the number of
# 0.1s ticks the pid wait below allows (default 200 = 20s, which covers a
# COLD app launch - measured ~16s for a first-ever iTerm start on the
# test station, ~1s warm), so a suite can exercise the timeout path
# without paying it. ARM_TERMINAL_APP / ARM_APP_DIRS are the shared
# macos-app-resolve.sh's own seams, reused here deliberately (see below).
#
# HEADED_ARM_TMUX_SESSION=<session> (opt-in; unset or empty = off): run the
# body in a new window of that tmux session instead of iTerm, for a Mac
# driven over SSH. The session must exist (exit 3, never an iTerm fallback).
#
# Exit codes: 0 the launched command exited 0; its own rc when it exited
# nonzero; 2 usage / bad argv; 3 nothing launched (`open` itself failed, the
# scratch dir for the launch body could not be created, or with
# HEADED_ARM_TMUX_SESSION the named tmux session does not exist or its
# `tmux new-window` failed); 5 a malformed
# KONSOLE_MACOS_STARTUP_TICKS (refused before launching);
# 4 the launched command never reported a pid within the startup budget (the
# scratch body is removed on the way out, so a window that opens AFTER the
# budget shows a missing-file error rather than running an unconfirmed
# session - deliberate, see codex-review S8), or its startup ack could not be
# written; a body runs its command only after that ack.
set -u

. "$(cd "$(dirname "$0")" && pwd)/../lib/macos-app-resolve.sh"
# shellcheck source=scripts/lib/prim.sh
. "$(cd "$(dirname "$0")" && pwd)/../lib/prim.sh"

WORKDIR=""
TABTITLE=""
CMD=()
_saw_e=0

while [ $# -gt 0 ]; do
    case "$1" in
        --separate|--nofork)
            shift
            ;;
        --workdir)
            [ $# -ge 2 ] || { echo "konsole-macos: --workdir needs a value" >&2; exit 2; }
            WORKDIR="$2"; shift 2
            ;;
        -p)
            [ $# -ge 2 ] || { echo "konsole-macos: -p needs a value" >&2; exit 2; }
            case "$2" in
                tabtitle=*) TABTITLE="${2#tabtitle=}" ;;
                *) : ;;
            esac
            shift 2
            ;;
        -e)
            shift
            _saw_e=1
            [ $# -gt 0 ] || { echo "konsole-macos: no command given (-e is required)" >&2; exit 2; }
            CMD=("$@")
            break
            ;;
        *)
            echo "konsole-macos: unsupported argument '$1' (this shim accepts only the argv headed-arm.sh builds)" >&2
            exit 2
            ;;
    esac
done

if [ "$_saw_e" -ne 1 ]; then
    echo "konsole-macos: no command given (-e is required)" >&2
    exit 2
fi
if [ -n "$WORKDIR" ] && [ ! -d "$WORKDIR" ]; then
    echo "konsole-macos: --workdir '$WORKDIR' is not a directory" >&2
    exit 2
fi

if [ "${ARM_TERMINAL_APP:-}" = "none" ]; then
    echo "konsole-macos: ARM_TERMINAL_APP=none is not supported here - headed-arm needs a real TTY, so this launcher has no headless mode (arm-resume.sh's crontab arms are the path that does)" >&2
    exit 2
fi
TERM_APP="$(macos_resolve_term_app konsole-macos)"

_ticks="${KONSOLE_MACOS_STARTUP_TICKS:-200}"
case "$_ticks" in
    ''|*[!0-9]*)
        echo "konsole-macos: KONSOLE_MACOS_STARTUP_TICKS must be a plain decimal integer, got '$_ticks'" >&2
        exit 5
        ;;
esac
_ticks=$(( 10#$_ticks ))

RUNDIR="$(tmpdir)" || {
    echo "konsole-macos: could not create a scratch dir for the launch body" >&2
    exit 3
}
trap 'rm -rf "$RUNDIR"' EXIT
PIDFILE="$RUNDIR/pid"
RCFILE="$RUNDIR/rc"
GOFILE="$RUNDIR/go"
CMDFILE="$RUNDIR/session.command"

_q_cmd=$(printf '%q ' "${CMD[@]}")
_q_path=$(printf '%q' "$PATH")
_q_workdir=$(printf '%q' "${WORKDIR:-$PWD}")
_q_pidfile=$(printf '%q' "$PIDFILE")
_q_rcfile=$(printf '%q' "$RCFILE")
_q_gofile=$(printf '%q' "$GOFILE")
_q_rundir=$(printf '%q' "$RUNDIR")

{
    printf '#!/bin/sh\n'
    printf '# generated by konsole-macos.sh -- headed session body\n'
    printf 'PATH=%s; export PATH\n' "$_q_path"
    for _v in $(compgen -e); do
        case "$_v" in
            CLAUDE_CODE_MAX_*|FLEET_CAP)
                printf '%s=%s; export %s\n' "$_v" "$(printf '%q' "${!_v}")" "$_v"
                ;;
        esac
    done
    printf 'cd %s || exit 1\n' "$_q_workdir"
    printf 'echo $$ > %s || exit 1\n' "$_q_pidfile"
    printf 'while [ ! -e %s ]; do\n' "$_q_gofile"
    printf '    [ -d %s ] || exit 1\n' "$_q_rundir"
    printf '    kill -0 %s 2>/dev/null || exit 1\n' "$$"
    printf '    sleep 0.1\n'
    printf 'done\n'
    printf '%s\n' "$_q_cmd"
    printf 'echo $? > %s\n' "$_q_rcfile"
} > "$CMDFILE"
chmod +x "$CMDFILE"

if [ -n "$TABTITLE" ]; then
    {
        printf '#!/bin/sh\n'
        printf 'printf "\\033]0;%%s\\007" %s\n' "$(printf '%q' "$TABTITLE")"
        tail -n +2 "$CMDFILE"
    } | atomic_write "$CMDFILE"
    chmod +x "$CMDFILE"
fi

unset CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDECODE CLAUDE_CODE_SESSION_ID \
    CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_JOB_DIR NO_COLOR
_launched=0
if [ -n "${HEADED_ARM_TMUX_SESSION:-}" ]; then
    if ! tmux has-session -t "=$HEADED_ARM_TMUX_SESSION" 2>/dev/null; then
        echo "konsole-macos: tmux session '$HEADED_ARM_TMUX_SESSION' does not exist (HEADED_ARM_TMUX_SESSION) - no session was launched" >&2
        exit 3
    fi
    if ! tmux new-window -t "=$HEADED_ARM_TMUX_SESSION:" -n "${TABTITLE:-leg}" "/bin/sh $(printf '%q' "$CMDFILE")"; then
        echo "konsole-macos: tmux new-window in session '$HEADED_ARM_TMUX_SESSION' failed - no session was launched" >&2
        exit 3
    fi
    _launched=1
elif [ "$TERM_APP" = "iTerm" ] && [ -n "${ITERM_SESSION_ID:-}" ]; then
    if osascript - "${ITERM_SESSION_ID#*:}" "$CMDFILE" >/dev/null <<'APPLESCRIPT'
on run argv
	set sid to item 1 of argv
	set cmdfile to item 2 of argv
	tell application "iTerm"
		repeat with w in windows
			repeat with t in tabs of w
				repeat with s in sessions of t
					if (unique id of s) is sid then
						tell w to create tab with default profile command "/bin/sh " & quoted form of cmdfile
						return "ok"
					end if
				end repeat
			end repeat
		end repeat
	end tell
	error "iTerm session " & sid & " not found"
end run
APPLESCRIPT
    then
        _launched=1
    else
        echo "WARN konsole-macos: could not open a tab in the arming iTerm window; falling back to open -a" >&2
    fi
fi
if [ "$_launched" -ne 1 ] && ! open -a "$TERM_APP" "$CMDFILE"; then
    echo "konsole-macos: open -a $TERM_APP failed - no session was launched" >&2
    exit 3
fi

_waited=0
while [ ! -s "$PIDFILE" ]; do
    if [ "$_waited" -ge "$_ticks" ]; then
        echo "konsole-macos: launched $TERM_APP but the session never reported a pid within the startup budget" >&2
        exit 4
    fi
    sleep 0.1
    _waited=$((_waited + 1))
done
CHILD="$(cat "$PIDFILE")"
: > "$GOFILE" || {
    echo "konsole-macos: could not write the startup ack for the session" >&2
    exit 4
}

while kill -0 "$CHILD" 2>/dev/null; do
    sleep 1
done
if [ -s "$RCFILE" ]; then
    exit "$(cat "$RCFILE")"
fi
exit 0
