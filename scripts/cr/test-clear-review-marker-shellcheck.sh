#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; sed 's/^/    /' "$2" >&2; }

if ! command -v pre-commit >/dev/null 2>&1; then
    echo "SKIP: pre-commit is not installed"
    exit 0
fi

FIX=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the fixture failed" >&2; exit 1; }
trap 'rm -rf "$FIX"' EXIT

SUBJECT=scripts/cr/clear-review-marker.sh
LIBRARY=scripts/lib/merge-block-alert.sh
CLOSURE=(scripts/cr/anchor-handoff.sh scripts/lib/chokepoint-seam-guard.sh scripts/lib/timeout-bin.sh "$LIBRARY" scripts/lib/review-default-base.sh scripts/lib/gh-graphql-budget.sh scripts/lib/load-dotenv.sh)

new_repo() {
    mkdir -p "$1/scripts/cr" "$1/scripts/lib"
    cp "$REPO_ROOT/.pre-commit-config.yaml" "$1/"
}

stand_in_library() {
    cat > "$1" <<'EOF'
#!/usr/bin/env bash
_mba_pr_branch() { echo x; }
_mba_owner() {
    local repo="$1" pr="$2" branch="" owner=""
    if branch=$(_mba_pr_branch "$repo" "$pr"); then owner=$branch; fi
    echo "$owner"
}
EOF
}

lint_batch() {
    local dir="$1" out="$2"; shift 2
    ( cd "$dir" && git init -q . && git add -A && pre-commit run shellcheck --files "$@" ) >"$out" 2>&1
}

R1="$FIX/row1"
new_repo "$R1"
cp "$REPO_ROOT/$SUBJECT" "$R1/$SUBJECT"
stand_in_library "$R1/$LIBRARY"
lint_batch "$R1" "$FIX/row1.out" "$SUBJECT" "$LIBRARY"
if grep -q 'SC2031' "$FIX/row1.out"; then
    fail "row 1: the script plus a library assigning a local branch reports SC2031" "$FIX/row1.out"
else
    pass
fi

R2="$FIX/row2"
new_repo "$R2"
for f in "$SUBJECT" "${CLOSURE[@]}"; do cp "$REPO_ROOT/$f" "$R2/$f"; done
lint_batch "$R2" "$FIX/row2.out" "$SUBJECT" "${CLOSURE[@]}"
if grep -q 'SC2031' "$FIX/row2.out"; then
    fail "row 2: the script and its real sourced closure report SC2031" "$FIX/row2.out"
else
    pass
fi

R3="$FIX/row3"
new_repo "$R3"
awk '!done && /^if \[ -z "\$branch" \]; then$/ { print "( branch=from-subshell )"; done=1 } { print }' \
    "$REPO_ROOT/$SUBJECT" > "$R3/$SUBJECT"
stand_in_library "$R3/$LIBRARY"
lint_batch "$R3" "$FIX/row3.out" "$SUBJECT" "$LIBRARY"
if grep -q 'SC2031' "$FIX/row3.out"; then
    pass
else
    fail "row 3: a real subshell assignment then a read must still report SC2031" "$FIX/row3.out"
fi

echo "test-clear-review-marker-shellcheck: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
