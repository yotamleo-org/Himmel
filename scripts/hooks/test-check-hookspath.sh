#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-hookspath.sh.
#
# Builds throwaway git repos, sets core.hooksPath to controlled values,
# runs the hook from inside, asserts rc per case.
#
# Usage: bash scripts/hooks/test-check-hookspath.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/check-hookspath.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# shellcheck source=../lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/canon-path.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

ISOLATE_DIR=$(fixture_mktemp_dir) || exit 1
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$ISOLATE_DIR/.gitconfig"
: > "$GIT_CONFIG_GLOBAL"

FAILED=0
FAILED_LABELS=""

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
        FAILED_LABELS="${FAILED_LABELS:+$FAILED_LABELS }$label"
    fi
}

make_repo() {
    local hooks_path_setting="$1"
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    dir=$(canon_path_native "$dir") || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        echo r > README.md
        git add README.md
        git -c commit.gpgsign=false commit -q -m "init"
        if [ -n "$hooks_path_setting" ]; then
            git config core.hooksPath "$hooks_path_setting"
        fi
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

run_in() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        ( cd "$dir" && env "$env_assign" bash "$HOOK" >/dev/null 2>&1 )
    else
        ( cd "$dir" && bash "$HOOK" >/dev/null 2>&1 )
    fi
    echo "$?"
}

d=$(make_repo "") || exit 1
assert_rc "T1 unset"                                   0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "") || exit 1
mkdir -p "$d/custom-hooks"
( cd "$d" && git config core.hooksPath "$d/custom-hooks" )
assert_rc "T2 set inside repo"                         0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "") || exit 1
mkdir -p "$d/custom-hooks"
( cd "$d" && git config core.hooksPath custom-hooks )
assert_rc "T2b set inside repo (relative)"             0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "/this/path/does/not/exist/anywhere") || exit 1
assert_rc "T3 nonexistent path"                        1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "") || exit 1
outside=$(fixture_mktemp_dir) || exit 1
mkdir -p "$outside/hooks"
( cd "$d" && git config core.hooksPath "$outside/hooks" )
assert_rc "T4 outside repo"                            1 "$(run_in "$d")"
rm -rf "$d" "$outside"

d=$(make_repo "/this/path/does/not/exist/anywhere") || exit 1
assert_rc "T5 bypass on bad path"                      0 "$(run_in "$d" "HOOKSPATH_OK=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
assert_rc "T6 not a git repo"                          0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "") || exit 1
mkdir -p "$d/.git/hooks"
( cd "$d" && git worktree add -q ../linked-wt -b feat/probe >/dev/null 2>&1 )
linked_wt="$(dirname "$d")/linked-wt"
( cd "$linked_wt" && git config core.hooksPath "$d/.git/hooks" )
assert_rc "T7 linked worktree -> primary git-common-dir/hooks" 0 "$(run_in "$linked_wt")"
( cd "$d" && { git worktree remove -f ../linked-wt >/dev/null 2>&1 || true; } )
rm -rf "$d" "$linked_wt"

real_git=$(command -v git) || exit 1
d=$(make_repo "") || exit 1
mkdir -p "$d/.git/hooks"
( cd "$d" && git worktree add -q ../linked-wt-sub -b feat/probe-sub >/dev/null 2>&1 )
linked_wt_sub="$(dirname "$d")/linked-wt-sub"
( cd "$linked_wt_sub" && git config core.hooksPath "$d/.git/hooks" )
mkdir -p "$linked_wt_sub/deep/sub"
stub_bin=$(fixture_mktemp_dir) || exit 1
cat > "$stub_bin/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "rev-parse" ] && [ "\$2" = "--git-common-dir" ] && [ "\$#" -eq 2 ]; then
    echo "not/really/relative/to/anything/.git"
    exit 0
fi
exec "$real_git" "\$@"
EOF
chmod +x "$stub_bin/git"
rc=0; out=$(cd "$linked_wt_sub/deep/sub" && PATH="$stub_bin:$PATH" bash "$HOOK" 2>&1) || rc=$?
assert_rc "T7b bare --git-common-dir returns relative -> primary git-common-dir/hooks still resolves" 0 "$rc"
[ "$rc" != "0" ] && echo "  out: $out"
rm -rf "$stub_bin"
( cd "$d" && { git worktree remove -f ../linked-wt-sub >/dev/null 2>&1 || true; } )
rm -rf "$d" "$linked_wt_sub"

d=$(make_repo "") || exit 1
outside=$(fixture_mktemp_dir) || exit 1
mkdir -p "$outside/hooks"
( cd "$d" && git config core.hooksPath "$outside/hooks" )
assert_rc "T8 outside both worktree-top and git-common-dir" 1 "$(run_in "$d")"
rm -rf "$d" "$outside"

d=$(make_repo "") || exit 1
mkdir -p "$d/C:custom-hooks"
( cd "$d" && git config core.hooksPath "C:custom-hooks" )
assert_rc "T9 drive-relative path treated as relative" 0 "$(run_in "$d")"
rm -rf "$d"

if [ "${OS-}" = "Windows_NT" ] || case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) true;; *) false;; esac; then
    d=$(make_repo "") || exit 1
    mkdir -p "$d/custom-hooks"
    canon_top=$(cd "$d" && pwd -P)
    lower_hooks=$(printf '%s/custom-hooks' "$canon_top" | tr '[:upper:]' '[:lower:]')
    ( cd "$d" && git config core.hooksPath "$lower_hooks" )
    assert_rc "T10 Windows mixed-case prefix"           0 "$(run_in "$d")"
    rm -rf "$d"
else
    echo "SKIP T10 (non-Windows)"
fi

rm -rf "$ISOLATE_DIR"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s): $FAILED_LABELS"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
