#!/usr/bin/env bash
# maintainer-except-contexts.sh -- the contexts check-ci.sh --except-context may drop, read only from the anchor's fixture.
MAINTAINER_EXCEPT_FIXTURE=scripts/ci/fixtures/maintainer-except-contexts.txt

maintainer_except_contexts() {
    local f="$1/$MAINTAINER_EXCEPT_FIXTURE"
    [ -f "$f" ] || return 0
    sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$f"
}

maintainer_except_listed() {
    [ -n "${2:-}" ] && maintainer_except_contexts "$1" | grep -qxF -- "$2"
}
