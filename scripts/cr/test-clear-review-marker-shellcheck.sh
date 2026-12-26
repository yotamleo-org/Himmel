#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# shellcheck source=../lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh"
git_env_scrub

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
CLOSURE=(scripts/cr/anchor-handoff.sh scripts/lib/chokepoint-seam-guard.sh scripts/lib/timeout-bin.sh "$LIBRARY" scripts/lib/review-default-base.sh scripts/lib/gh-graphql-budget.sh scripts/lib/gh-quota.sh scripts/lib/prim.sh scripts/lib/load-dotenv.sh)

must() {
    "$@" || { echo "FAIL: setup step failed: $*" >&2; exit 1; }
}

new_repo() {
    mkdir -p "$1/scripts/cr" "$1/scripts/lib" &&
        printf '%s\n' 'repos:' '  - repo: local' '    hooks:' '      - id: shellcheck' '        name: shellcheck' \
            '        language: system' '        entry: shellcheck' '        types: [shell]' > "$1/.pre-commit-config.yaml"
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
    ( cd "$dir" && git init -q . && git add -A && pre-commit run shellcheck --color never --files "$@" ) >"$out" 2>&1
    grep -Eq '^shellcheck\.+Passed' "$out" ||
        { grep -Eq '^shellcheck\.+Failed' "$out" && grep -qx -- '- exit code: 1' "$out" && grep -Eq '^In .* line [0-9]+:' "$out"; }
}

copy_into() {
    local dest="$1"; shift
    local f
    for f in "$@"; do
        cp "$REPO_ROOT/$f" "$dest/$f" || { echo "FAIL: cannot copy $f into the fixture" >&2; exit 1; }
    done
}

R1="$FIX/row1"
must new_repo "$R1"
copy_into "$R1" "$SUBJECT"
must stand_in_library "$R1/$LIBRARY"
if ! lint_batch "$R1" "$FIX/row1.out" "$SUBJECT" "$LIBRARY"; then
    fail "row 1: the hook did not run over the batch" "$FIX/row1.out"
elif grep -q 'SC2031' "$FIX/row1.out"; then
    fail "row 1: the script plus a library assigning a local branch reports SC2031" "$FIX/row1.out"
else
    pass
fi

R2="$FIX/row2"
must new_repo "$R2"
copy_into "$R2" "$SUBJECT" "${CLOSURE[@]}"
if ! lint_batch "$R2" "$FIX/row2.out" "$SUBJECT" "${CLOSURE[@]}"; then
    fail "row 2: the hook did not run over the batch" "$FIX/row2.out"
elif grep -q 'SC2031' "$FIX/row2.out"; then
    fail "row 2: the script and its real sourced closure report SC2031" "$FIX/row2.out"
else
    pass
fi

R3="$FIX/row3"
must new_repo "$R3"
awk '!done && /^if \[ -z "\$branch" \]; then$/ { print "( branch=from-subshell )"; done=1 } { print }' \
    "$REPO_ROOT/$SUBJECT" > "$R3/$SUBJECT" || { echo "FAIL: setup step failed: control insertion" >&2; exit 1; }
must stand_in_library "$R3/$LIBRARY"
if ! grep -q 'branch=from-subshell' "$R3/$SUBJECT"; then
    fail "row 3: the control insertion did not apply" /dev/null
elif ! lint_batch "$R3" "$FIX/row3.out" "$SUBJECT" "$LIBRARY"; then
    fail "row 3: the hook did not run over the batch" "$FIX/row3.out"
elif awk -v RS= 'index($0, "if [ -z \"$branch\" ]") && /SC2031/ { found = 1 } END { exit !found }' "$FIX/row3.out"; then
    pass
else
    fail "row 3: a real subshell assignment then a read must still report SC2031 at the read" "$FIX/row3.out"
fi

echo "test-clear-review-marker-shellcheck: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
