# shellcheck shell=bash
# jq reads $HOME/.jq and compiles it into every program it runs, so a definition
# there replaces a builtin of the same name. /dev/null is not a directory, so
# /dev/null/.jq can never exist.
if type -P jq >/dev/null 2>&1; then
    jq() { HOME=/dev/null command jq "$@"; }
fi
