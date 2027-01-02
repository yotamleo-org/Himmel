#!/usr/bin/env bash
# Usage: pinned-shellcheck.sh <requirements-shellcheck.txt> : prints the folder with the ShellCheck that GitHub's lint uses, and installs it the first time.
set -uo pipefail
# shellcheck source=scripts/lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" || exit 1
pin=$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "${1:?}") && [[ "$pin" =~ ^[0-9]+([.][0-9]+){3}$ ]] || { echo "pinned-shellcheck: no version in $1" >&2; exit 1; }
at=${XDG_CACHE_HOME:-$HOME/.cache}/himmel/shellcheck-$pin
right() { [ -x "$1/bin/shellcheck" ] && "$1/bin/shellcheck" --version | grep -xF "version: ${pin%.*}" > /dev/null; }
if ! right "$at"; then
    mkdir -p "${at%/*}" && new=$(TMPDIR=${at%/*} tmpdir) || exit 1
    trap 'rm -rf "$new"' EXIT
    python3 -m pip install --quiet --disable-pip-version-check --require-hashes --only-binary=:all: --target "$new" -r "$1" >&2
    right "$new" || { echo "pinned-shellcheck: ShellCheck $pin cannot be installed; it needs python3 with pip and pypi.org" >&2; exit 1; }
    [ -e "$at" ] || mv "$new" "$at"
    right "$at" || { echo "pinned-shellcheck: $at does not hold ShellCheck $pin; remove that folder and try again" >&2; exit 1; }
fi
printf '%s\n' "$at/bin"
