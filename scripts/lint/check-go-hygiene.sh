#!/usr/bin/env bash
# check-go-hygiene.sh <file.go|dir>... — refuse a Go comment that is not a doc comment, directive, nolint with a reason or rationale header.
# Exit: 0 clean · 1 findings (file:line: reason) · 2 cannot evaluate (no path, missing path, invalid Go, no toolchain).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
[ "$#" -ge 1 ] || { echo "usage: check-go-hygiene.sh <file.go|dir>..." >&2; exit 2; }
command -v go >/dev/null 2>&1 || { echo "check-go-hygiene: no go toolchain, cannot evaluate" >&2; exit 2; }

. "$SELF_DIR/../lib/prim.sh" || exit 2
W="$(tmpdir)" || exit 2
trap 'rm -rf "$W"' EXIT
(cd "$SELF_DIR/gohygiene" && go build -o "$W/gohygiene" .) || { echo "check-go-hygiene: build failed, cannot evaluate" >&2; exit 2; }

"$W/gohygiene" "$@"
rc=$?
exit "$rc"
