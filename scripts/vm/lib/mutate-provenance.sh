#!/usr/bin/env bash
# mutate-provenance.sh — guest-only: changes the project's installed scripts/worktree.sh, as a hand edit after install would.
set -u
export LC_ALL=C

[ "${HIMMEL_RT_GUEST:-}" = 1 ] || { echo "mutate-provenance.sh: refusing: guest-only (set HIMMEL_RT_GUEST=1 on the guest)" >&2; exit 2; }

TARGET="$HOME/proj/scripts/worktree.sh"
[ -f "$TARGET" ] || { echo "mutate-provenance.sh: refusing: $TARGET does not exist (nothing to mutate)" >&2; exit 2; }

printf '#!/bin/sh\necho "OPERATOR-EDITED-AFTER-INSTALL"\n' >"$TARGET"
echo "mutate-provenance.sh: $TARGET overwritten with an operator-edited value"
