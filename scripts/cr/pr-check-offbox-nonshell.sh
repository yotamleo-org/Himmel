#!/usr/bin/env bash
# pr-check-offbox-nonshell.sh — runs one suite that is not a shell suite, the same way before publish here and on a test machine.
# Usage: pr-check-offbox-nonshell.sh [--uncut] <suite>, in the root of the checkout. Exit: the suite's own code, 2 when nothing can run it.
set -uo pipefail
impact="${BASH_SOURCE[0]%/*}/impacted-suites.sh"
uncut=()
if [ "${1:-}" = --uncut ]; then uncut=(--uncut); shift; fi
[ "$#" = 1 ] || { echo "usage: pr-check-offbox-nonshell.sh [--uncut] <suite>" >&2; exit 2; }
unset GIT_NO_REPLACE_OBJECTS
case "$1" in *.sh) exec bash "$1" ;; esac

rc=0
bash "$impact" --run "$1" ${uncut[@]+"${uncut[@]}"} || rc=$?
if [ "$rc" != 2 ] || bash "$impact" --runner "$1" >/dev/null 2>&1; then exit "$rc"; fi
case "$1" in
    marketplace/plugins/claude-hud/tests/*)
        cd marketplace/plugins/claude-hud && node --import ./tests/clean-env.js --test "${1#marketplace/plugins/claude-hud/}" ;;
    marketplace/plugins/pstack/skills/statechart/scripts/test/*)
        cd marketplace/plugins/pstack/skills/statechart/scripts &&
            node --disable-warning=ExperimentalWarning --test "${1#marketplace/plugins/pstack/skills/statechart/scripts/}" ;;
    *)
        if grep -q "[\"']bun:test[\"']" "$1"; then bun test "./$1"
        elif grep -q "[\"']node:test[\"']" "$1"; then node --test "$1"
        else exit 2
        fi ;;
esac
