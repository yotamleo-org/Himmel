# shellcheck shell=bash
if type -P jq >/dev/null 2>&1; then
    jq() { HOME=/dev/null command jq "$@"; }
fi
