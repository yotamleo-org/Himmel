# shellcheck shell=bash
# Sourced by every hook, library and child script that runs jq.
#
# jq reads $HOME/.jq and compiles it into every program it runs. A definition
# there replaces a builtin of the same name and arity, so one data file under
# HOME can turn a guard's test() or has() into a constant and open the guard.
#
# This file defines a jq function that runs the real binary with HOME set to
# /dev/null for that one command. /dev/null is not a directory, so
# /dev/null/.jq can never exist. The rest of the hook keeps its real HOME.
# With no jq on PATH nothing is defined, so a hook's own jq-missing branch
# runs as it always did. The source always returns 0.
if type -P jq >/dev/null 2>&1; then
    jq() { HOME=/dev/null command jq "$@"; }
fi
