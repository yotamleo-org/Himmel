#!/usr/bin/env bash
# Promise: each of the four texts that say how to drop a worktree lists ignored files and names scripts/clean.sh --only, and none of them recommends a bare "git worktree remove <path>".
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO="$(cd "$SELF_DIR/../.." && pwd)"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "cannot load himmel-tmp.sh" >&2; exit 1; }
T="$(himmel_tmp_mkdir worktree-remove-advice)" || { echo "cannot make a scratch dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

BARE='git[[:space:]]+worktree[[:space:]]+remove([^[:alnum:]_]|$)'
SKILL="marketplace/plugins/lean-skills/skills/finishing-a-development-branch/SKILL.md"

check() {
    local rc=0 hits
    [ -r "$1" ] || { echo "cannot read $1"; return 2; }
    if hits="$(grep -n -E -- "$BARE" "$1")"; then
        echo "bare removal: $hits"; rc=1
    elif [ "$?" -ne 1 ]; then
        echo "bare removal scan failed"; return 2
    fi
    grep -q -F -- 'scripts/clean.sh --only' "$1" || { echo "does not name scripts/clean.sh --only"; rc=1; }
    grep -q -E -- 'status --short --ignored' "$1" || { echo "does not list ignored files"; rc=1; }
    return "$rc"
}

# shellcheck disable=SC2016
while IFS='|' read -r file bare; do
    if out="$(check "$REPO/$file")"; then pass "$file"; else fail "$file: $out"; fi

    cp "$REPO/$file" "$T/copy" || exit 1
    printf '%s\n' "$bare" >> "$T/copy"
    out="$(check "$T/copy")"; rc=$?
    case "$rc:$out" in
        1:*"bare removal:"*) pass "$file with the bare command put back is refused" ;;
        *) fail "$file with the bare command put back: exit $rc: $out" ;;
    esac
done <<EOF
scripts/worktree.sh|                [ -n "\$wt" ] && printf 'git worktree remove %q\n' "\$wt"
scripts/unlanded-work.sh|            [ -n "\$wt" ] && printf '    git worktree remove %q\n' "\$wt"
docs/operator-conventions.md|After merge, \`git worktree remove <path>\` + delete the branch.
$SKILL|git worktree remove "\$WORKTREE_PATH"
EOF

# shellcheck disable=SC2016
real="$(grep -E 'git -C "\$PRIMARY_WORKTREE".* worktree remove ' "$REPO/scripts/worktree.sh")"
if [ -n "$real" ] && ! grep -q -E -- "$BARE" <<< "$real"; then
    pass "control: the gated removals inside worktree.sh are not flagged"
else
    fail "control: gated removals -> '$real'"
fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
