#!/usr/bin/env bash
# Smoke test for scripts/guardrails/lib.sh.
#
# Builds throwaway git repos, exercises each predicate, asserts rc.
# Usage: bash scripts/guardrails/test-lib.sh
#
# Exit 0 if all cases pass, 1 otherwise.
#
# The linter cannot follow lib.sh when only this file is passed as input (the
# test sources it dynamically via $REPO_ROOT / inside subshells, and the
# pre-commit hook lints just the single changed file). SC1091 is info-only, so
# disable it file-wide (directive must precede the first command) to keep a
# test-only commit from being blocked.
# shellcheck disable=SC1091
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
LIB="$REPO_ROOT/scripts/guardrails/lib.sh"

# shellcheck source=scripts/lib/override-env.sh
. "$REPO_ROOT/scripts/lib/override-env.sh"
scrub_override_env

if [ ! -f "$LIB" ]; then
    echo "FAIL: $LIB not found"
    exit 1
fi

# shellcheck source=/dev/null
. "$LIB"

# shellcheck source=scripts/lib/fixture-tempdir.sh
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

setup_repo() {
    local dir
    dir="$(fixture_mktemp_dir)" || return 1
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email t@t
    git -C "$dir" config user.name t
    git -C "$dir" commit --allow-empty -q -m "init"
    if [ "$1" != "main" ]; then
        git -C "$dir" checkout -q -b "$1"
    fi
    printf '%s' "$dir"
}

echo "== is_on_main =="
d=$(setup_repo main) || exit 1
if is_on_main "$d"; then pass "main -> true"; else fail "main -> expected 0 got $?"; fi
rm -rf "$d"

d=$(setup_repo feat/x) || exit 1
if is_on_main "$d"; then fail "feat/x -> expected 1 got 0"; else pass "feat/x -> false"; fi
rm -rf "$d"

echo "== is_dirty =="
d=$(setup_repo feat/x) || exit 1
if is_dirty "$d"; then fail "clean -> expected 1 got 0"; else pass "clean -> false"; fi
echo dirty > "$d/file.txt"
if is_dirty "$d"; then pass "untracked -> true"; else fail "untracked -> expected 0 got $?"; fi
rm -rf "$d"

echo "== is_merged_into_main =="
d=$(setup_repo feat/x) || exit 1
git -C "$d" commit --allow-empty -q -m "feat: x"
git -C "$d" checkout -q main
git -C "$d" merge --no-ff -q feat/x -m "merge"
git -C "$d" checkout -q feat/x
if is_merged_into_main "$d"; then pass "merged -> true"; else fail "merged -> expected 0 got $?"; fi
rm -rf "$d"

d=$(setup_repo feat/y) || exit 1
git -C "$d" commit --allow-empty -q -m "feat: y"
if is_merged_into_main "$d"; then fail "unmerged -> expected 1 got 0"; else pass "unmerged -> false"; fi
rm -rf "$d"

echo "== is_behind_origin_main =="
origin=$(fixture_mktemp_dir) || exit 1
git -C "$origin" init -q --bare -b main
work=$(fixture_mktemp_dir) || exit 1
git clone -q "$origin" "$work"
git -C "$work" config user.email t@t
git -C "$work" config user.name t
git -C "$work" commit --allow-empty -q -m "base"
git -C "$work" push -q origin main
git -C "$work" checkout -q -b feat/z
git -C "$work" checkout -q main
git -C "$work" commit --allow-empty -q -m "advance"
git -C "$work" push -q origin main
git -C "$work" checkout -q feat/z
git -C "$work" fetch -q origin
if is_behind_origin_main "$work"; then pass "behind -> true"; else fail "behind -> expected 0 got $?"; fi
rm -rf "$work" "$origin"

echo "== rc=2 fail-closed contract =="
ngd=$(mktemp -d)
is_on_main "$ngd"; rc=$?
if [ "$rc" -eq 2 ]; then pass "is_on_main non-git -> rc=2"; else fail "is_on_main non-git -> expected 2 got $rc"; fi
is_merged_into_main "$ngd"; rc=$?
if [ "$rc" -eq 2 ]; then pass "is_merged_into_main non-git -> rc=2"; else fail "is_merged_into_main non-git -> expected 2 got $rc"; fi
rm -rf "$ngd"

echo "== is_dirty: a git-status failure fails safe =="
ngd2=$(mktemp -d "${TMPDIR:-/tmp}/is-dirty-test.XXXXXX")
warn=$(is_dirty "$ngd2" 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ]; then pass "is_dirty git-status-fails -> rc=0 (treated as dirty)"; else fail "is_dirty git-status-fails -> expected rc=0 got $rc"; fi
if grepq "$warn" "is_dirty: git status failed in $ngd2"; then
    pass "is_dirty git-status-fails -> stderr warning names the dir"
else
    fail "is_dirty git-status-fails -> expected stderr warning naming $ngd2, got: $warn"
fi
rm -rf "$ngd2"

d=$(setup_repo feat/x) || exit 1
git -C "$d" commit --allow-empty -q -m "feat"
git -C "$d" branch -D main 2>/dev/null || true
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 2 ]; then pass "is_merged_into_main no-main-ref -> rc=2"; else fail "is_merged_into_main no-main-ref -> expected 2 got $rc"; fi
rm -rf "$d"

echo "== detached HEAD =="
d=$(setup_repo feat/x) || exit 1
git -C "$d" commit --allow-empty -q -m "feat"
sha=$(git -C "$d" rev-parse HEAD)
git -C "$d" checkout -q "$sha"
b=$(_branch "$d"); rc=$?
if [ "$rc" -eq 1 ] && [ -z "$b" ]; then pass "_branch detached -> empty + rc=1"; else fail "_branch detached -> expected empty+rc=1 got [$b] rc=$rc"; fi
is_on_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "is_on_main detached -> false"; else fail "is_on_main detached -> expected 1 got $rc"; fi
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "is_merged_into_main detached -> false"; else fail "is_merged_into_main detached -> expected 1 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: regex-metachar branch names not interpreted =="
d=$(setup_repo "feat.x") || exit 1
git -C "$d" commit --allow-empty -q -m "feat"
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "regex-meta branch unmerged -> false"; else fail "regex-meta branch -> expected 1 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: FF-merged + no main advance -> false (chosen tradeoff) =="
d=$(setup_repo main) || exit 1
git -C "$d" commit --allow-empty -q -m "base"
git -C "$d" checkout -q -b feat/ff
git -C "$d" commit --allow-empty -q -m "feat: x"
git -C "$d" checkout -q main
git -C "$d" merge --ff-only -q feat/ff
git -C "$d" checkout -q feat/ff
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "FF-merged + no advance -> false (chosen tradeoff)"; else fail "FF-merged + no advance -> expected 1 (tradeoff) got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: FF-merged + main advances after -> false (widened tradeoff) =="
d=$(setup_repo main) || exit 1
git -C "$d" commit --allow-empty -q -m "base"
git -C "$d" checkout -q -b feat/ff2
git -C "$d" commit --allow-empty -q -m "feat: x2"
git -C "$d" checkout -q main
git -C "$d" merge --ff-only -q feat/ff2
git -C "$d" commit --allow-empty -q -m "advance 1"
git -C "$d" commit --allow-empty -q -m "advance 2"
git -C "$d" checkout -q feat/ff2
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "FF-merged + main advances after -> false (chosen tradeoff)"; else fail "FF-merged + main advances after -> expected 1 (tradeoff) got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: fresh branch at main SHA (no unique commits) -> false =="
d=$(setup_repo main) || exit 1
git -C "$d" commit --allow-empty -q -m "base"
git -C "$d" checkout -q -b feat/fresh
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "fresh branch at main SHA -> false"; else fail "fresh branch -> expected 1 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: fresh branch, main advances -> false (regression repro) =="
d=$(setup_repo main) || exit 1
git -C "$d" commit --allow-empty -q -m "base"
git -C "$d" checkout -q -b feat/behind
git -C "$d" checkout -q main
git -C "$d" commit --allow-empty -q -m "advance 1"
git -C "$d" commit --allow-empty -q -m "advance 2"
git -C "$d" checkout -q feat/behind
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "fresh branch, main advanced -> false (main moving on after the cut does not make the branch merged)"; else fail "fresh branch, main advanced -> expected 1 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: direct merge + main advances further -> true (gate still bites) =="
d=$(setup_repo feat/w) || exit 1
git -C "$d" commit --allow-empty -q -m "feat: w"
git -C "$d" checkout -q main
git -C "$d" merge --no-ff -q feat/w -m "merge"
git -C "$d" commit --allow-empty -q -m "advance further"
git -C "$d" checkout -q feat/w
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 0 ]; then pass "merged + main advances further -> true"; else fail "merged + main advances further -> expected 0 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: squash-merge arm =="
d=$(setup_repo feat/squashy) || exit 1
echo a > "$d/a.txt"; git -C "$d" add a.txt; git -C "$d" commit -q -m "feat: a"
git -C "$d" checkout -q main
git -C "$d" merge --squash -q feat/squashy
git -C "$d" commit -q -m "squashed feat/squashy"
git -C "$d" checkout -q feat/squashy
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 0 ]; then pass "squash-merged -> true"; else fail "squash-merged -> expected 0 got $rc"; fi
rm -rf "$d"

echo "== is_merged_into_main: large first-parent history (>64 KiB) does not hang =="
big_history_repo() {
    local dir n i
    n="${1:-1650}"
    dir="$(fixture_mktemp_dir)" || return 1
    git -C "$dir" init -q -b main
    git -C "$dir" config user.email t@t
    git -C "$dir" config user.name t
    {
        echo "commit refs/heads/main"
        echo "committer t <t@t> 1600000000 +0000"
        echo "data <<EOMSG"
        echo "init"
        echo "EOMSG"
        for i in $(seq 2 "$n"); do
            echo "commit refs/heads/main"
            echo "committer t <t@t> 1600000000 +0000"
            echo "data <<EOMSG"
            echo "n$i"
            echo "EOMSG"
        done
    } | git -C "$dir" fast-import --quiet
    git -C "$dir" reset --hard -q
    printf '%s' "$dir"
}

d=$(big_history_repo 1650) || exit 1
git -C "$d" checkout -q -b feat/big-fresh
# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO_ROOT/scripts/lib/timeout-bin.sh"
# shellcheck disable=SC2016 # $1/$2 are for the inner `bash -c` script, not this shell.
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 10} bash -c '. "$1"; is_merged_into_main "$2"' _ "$LIB" "$d"
rc=$?
if [ "$rc" -eq 1 ]; then pass "big-history fresh branch (ahead=0) -> false, no hang"; else fail "big-history fresh branch -> expected 1 got $rc (124 = timed out)"; fi

git -C "$d" checkout -q main
git -C "$d" checkout -q -b feat/big-merged
git -C "$d" commit --allow-empty -q -m "feat: big merged"
git -C "$d" checkout -q main
git -C "$d" merge --no-ff -q feat/big-merged -m "merge"
git -C "$d" checkout -q feat/big-merged
# shellcheck disable=SC2016 # $1/$2 are for the inner `bash -c` script, not this shell.
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 10} bash -c '. "$1"; is_merged_into_main "$2"' _ "$LIB" "$d"
rc=$?
if [ "$rc" -eq 0 ]; then pass "big-history direct-merged branch -> true"; else fail "big-history direct-merged branch -> expected 0 got $rc (124 = timed out)"; fi
rm -rf "$d"

setup_master_repo() {
    local dir
    dir="$(fixture_mktemp_dir)" || return 1
    git -C "$dir" init -q -b master
    git -C "$dir" config user.email t@t
    git -C "$dir" config user.name t
    git -C "$dir" commit --allow-empty -q -m "init"
    if [ "$1" != "master" ]; then
        git -C "$dir" checkout -q -b "$1"
    fi
    printf '%s' "$dir"
}

echo "== master-default repo =="
d=$(setup_master_repo master) || exit 1
db=$(default_branch "$d")
if [ "$db" = "master" ]; then pass "default_branch -> master"; else fail "default_branch -> expected master got [$db]"; fi
if is_on_main "$d"; then pass "is_on_main on master -> true"; else fail "is_on_main master -> expected 0 got $?"; fi
if is_main_ref refs/heads/master; then pass "is_main_ref master -> true"; else fail "is_main_ref master -> expected 0"; fi
rm -rf "$d"

echo "== is_merged_into_main: master base =="
d=$(setup_master_repo feat/m) || exit 1
git -C "$d" commit --allow-empty -q -m "feat: m"
git -C "$d" checkout -q master
git -C "$d" merge --no-ff -q feat/m -m "merge"
git -C "$d" checkout -q feat/m
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 0 ]; then pass "merged into master -> true"; else fail "merged into master -> expected 0 got $rc"; fi
rm -rf "$d"

d=$(setup_master_repo feat/n) || exit 1
git -C "$d" commit --allow-empty -q -m "feat: n"
is_merged_into_main "$d"; rc=$?
if [ "$rc" -eq 1 ]; then pass "unmerged (master base) -> false"; else fail "unmerged (master base) -> expected 1 got $rc"; fi
rm -rf "$d"

echo "== is_behind_origin_main: master default =="
origin=$(fixture_mktemp_dir) || exit 1
git -C "$origin" init -q --bare -b master
work=$(fixture_mktemp_dir) || exit 1
git clone -q "$origin" "$work"
git -C "$work" config user.email t@t
git -C "$work" config user.name t
git -C "$work" commit --allow-empty -q -m "base"
git -C "$work" push -q origin master
git -C "$work" checkout -q -b feat/z
git -C "$work" checkout -q master
git -C "$work" commit --allow-empty -q -m "advance"
git -C "$work" push -q origin master
git -C "$work" checkout -q feat/z
git -C "$work" fetch -q origin
if is_behind_origin_main "$work"; then pass "behind (master default) -> true"; else fail "behind (master default) -> expected 0 got $?"; fi
rm -rf "$work" "$origin"

echo "== default_branch: both local main+master, origin/HEAD unset -> main + stderr ambiguity note =="
d=$(fixture_mktemp_dir) || exit 1
git -C "$d" init -q -b main
git -C "$d" config user.email t@t
git -C "$d" config user.name t
git -C "$d" commit --allow-empty -q -m "init"
git -C "$d" branch master
errf=$(mktemp)
db_out=$(default_branch "$d" 2>"$errf")
db_err=$(cat "$errf"); rm -f "$errf"
if [ "$db_out" = "main" ]; then pass "ambiguous main+master -> stdout 'main' (stable default)"; else fail "ambiguous main+master -> expected stdout 'main' got [$db_out]"; fi
case "$db_err" in
    *"both local 'main' and 'master' exist"*) pass "ambiguous main+master -> stderr ambiguity note emitted (no longer silent)" ;;
    *) fail "ambiguous main+master -> expected stderr ambiguity note, got [$db_err]" ;;
esac
git -C "$d" branch -D master >/dev/null 2>&1
errf=$(mktemp)
db_out=$(default_branch "$d" 2>"$errf")
db_err=$(cat "$errf"); rm -f "$errf"
if [ "$db_out" = "main" ] && [ -z "$db_err" ]; then pass "single default-candidate -> 'main', no ambiguity note"; else fail "single default-candidate -> expected 'main' + no note, got out=[$db_out] err=[$db_err]"; fi
rm -rf "$d"

echo "== is_himmel_dev_repo =="
td=$(fixture_mktemp_dir) || exit 1; git -C "$td" init -q; : > "$td/.himmel-dev"
if ( cd "$td" && . "$REPO_ROOT/scripts/guardrails/lib.sh" && is_himmel_dev_repo ); then
  pass "is_himmel_dev_repo true when marker present"; else fail "is_himmel_dev_repo true when marker present"; fi
rm -rf "$td"

td=$(fixture_mktemp_dir) || exit 1; git -C "$td" init -q
if ( cd "$td" && . "$REPO_ROOT/scripts/guardrails/lib.sh" && ! is_himmel_dev_repo ); then
  pass "is_himmel_dev_repo false when marker absent"; else fail "is_himmel_dev_repo false when marker absent"; fi
rm -rf "$td"

td=$(fixture_mktemp_dir) || exit 1; git -C "$td" init -q; : > "$td/.himmel-dev"
if is_himmel_dev_repo "$td"; then pass "is_himmel_dev_repo honors DIR arg (marker present)"; else fail "is_himmel_dev_repo honors DIR arg (marker present)"; fi
rm -f "$td/.himmel-dev"
if ! is_himmel_dev_repo "$td"; then pass "is_himmel_dev_repo honors DIR arg (marker absent)"; else fail "is_himmel_dev_repo honors DIR arg (marker absent)"; fi
rm -rf "$td"

sep_checkout=$(fixture_mktemp_dir) || exit 1; sep_git_parent=$(fixture_mktemp_dir) || exit 1
git init -q --separate-git-dir="$sep_git_parent/repo.git" "$sep_checkout"
: > "$sep_checkout/.himmel-dev"
if is_himmel_dev_repo "$sep_checkout"; then pass "is_himmel_dev_repo separate git dir -> marker at checkout root"; else fail "is_himmel_dev_repo separate git dir -> expected marker at checkout root"; fi
rm -rf "$sep_checkout" "$sep_git_parent"

bare_parent=$(fixture_mktemp_dir) || exit 1
bare="$bare_parent/repo.git"
git init --bare -q "$bare"; : > "$bare_parent/.himmel-dev"
is_himmel_dev_repo "$bare"; rc=$?
if [ "$rc" -eq 2 ]; then pass "is_himmel_dev_repo bare repo -> rc=2"; else fail "is_himmel_dev_repo bare repo -> expected 2 got $rc"; fi
rm -rf "$bare_parent"

td=$(fixture_mktemp_dir) || exit 1; git -C "$td" init -q -b main
git -C "$td" config user.email t@t; git -C "$td" config user.name t
git -C "$td" commit --allow-empty -q -m init
: > "$td/.himmel-dev"
wtparent=$(mktemp -d); wtd="$wtparent/wt"
git -C "$td" worktree add -q "$wtd" -b wt-branch
if ( cd "$wtd" && . "$REPO_ROOT/scripts/guardrails/lib.sh" && is_himmel_dev_repo ); then
  pass "is_himmel_dev_repo true from a worktree (marker on primary)"; else fail "is_himmel_dev_repo true from a worktree (marker on primary)"; fi
rm -f "$td/.himmel-dev"
if ( cd "$wtd" && . "$REPO_ROOT/scripts/guardrails/lib.sh" && ! is_himmel_dev_repo ); then
  pass "is_himmel_dev_repo false from a worktree when primary marker absent"; else fail "is_himmel_dev_repo false from a worktree when primary marker absent"; fi
git -C "$td" worktree remove --force "$wtd" 2>/dev/null
rm -rf "$td" "$wtparent"

echo "== warn_doc_guard_off =="
R=$(fixture_mktemp_dir) || exit 1; git -C "$R" init -q; mkdir -p "$R/docs"; : > "$R/docs/commands-catalog.md"; : > "$R/.pre-commit-config.yaml"
out=$( . "$REPO_ROOT/scripts/guardrails/lib.sh"; warn_doc_guard_off "$R" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -i "\.himmel-dev"; then pass "warns when source checkout lacks marker"; else fail "warns when source checkout lacks marker (rc=$rc)"; fi

: > "$R/.himmel-dev"
out=$( . "$REPO_ROOT/scripts/guardrails/lib.sh"; warn_doc_guard_off "$R" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "silent when marker present"; else fail "silent when marker present (rc=$rc)"; fi
rm -rf "$R"

td=$(fixture_mktemp_dir) || exit 1; git -C "$td" init -q -b main
git -C "$td" config user.email t@t; git -C "$td" config user.name t
mkdir -p "$td/docs"; : > "$td/docs/commands-catalog.md"; : > "$td/.pre-commit-config.yaml"
git -C "$td" add docs/commands-catalog.md .pre-commit-config.yaml
git -C "$td" commit -q -m init
: > "$td/.himmel-dev"
wtparent=$(mktemp -d); wtd="$wtparent/wt"
git -C "$td" worktree add -q "$wtd" -b warn-wt-branch
out=$( . "$REPO_ROOT/scripts/guardrails/lib.sh"; warn_doc_guard_off "$wtd" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "silent from a worktree when marker is on primary"; else fail "silent from a worktree when marker is on primary (rc=$rc)"; fi
rm -f "$td/.himmel-dev"
out=$( . "$REPO_ROOT/scripts/guardrails/lib.sh"; warn_doc_guard_off "$wtd" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -i "\.himmel-dev"; then pass "warns from a worktree when primary marker absent"; else fail "warns from a worktree when primary marker absent (rc=$rc)"; fi
git -C "$td" worktree remove --force "$wtd" 2>/dev/null
rm -rf "$td" "$wtparent"

echo "== guard_canon_path / repo_root_for_path / primary_checkout_root / main_checkout_verdict =="
_REAL_HOME="$HOME"
# shellcheck source=../hooks/lib-fixture-root.sh
. "$REPO_ROOT/scripts/hooks/lib-fixture-root.sh"
_FROOT=$(fixture_root) || exit 1
FIX=$(mktemp -d "$_FROOT/.acme-2526-libfix-XXXXXX") || exit 1
trap 'rm -rf "$FIX"' EXIT
export HOME="$FIX/home"
mkdir -p "$HOME"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$FIX/gitconfig"
GITID() { git -c user.email=t@example.invalid -c user.name=t "$@"; }

echo "-- guard_canon_path --"
GC_BASE="$FIX/gc"
mkdir -p "$GC_BASE/a"
GC_BASE_REAL=$(cd "$GC_BASE" && pwd -P)

out=$(guard_canon_path "$GC_BASE/a/../b")
if [ "$out" = "$GC_BASE_REAL/b" ]; then pass "guard_canon_path: <existing>/a/../b collapses -> $GC_BASE_REAL/b"; else fail "guard_canon_path: <existing>/a/../b -> expected $GC_BASE_REAL/b got [$out]"; fi

out=$(guard_canon_path "$GC_BASE/a/no/such/deep")
if [ "$out" = "$GC_BASE_REAL/a/no/such/deep" ]; then pass "guard_canon_path: non-existent tail canonicalises"; else fail "guard_canon_path: non-existent tail -> expected $GC_BASE_REAL/a/no/such/deep got [$out]"; fi

out=$(cd "$GC_BASE" && guard_canon_path "a")
if [ "$out" = "$GC_BASE_REAL/a" ]; then pass "guard_canon_path: relative path resolves against \$PWD"; else fail "guard_canon_path: relative path -> expected $GC_BASE_REAL/a got [$out]"; fi

out=$(guard_canon_path ""); rc=$?
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "guard_canon_path: empty input -> rc=1, no output"; else fail "guard_canon_path: empty input -> expected rc=1+empty got rc=$rc out=[$out]"; fi

touch "$GC_BASE/a/existing-file.txt"
out=$(guard_canon_path "$GC_BASE/a/existing-file.txt" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/existing-file.txt" ]; then pass "guard_canon_path: EXISTING regular file canonicalises (codex-1)"; else fail "guard_canon_path: EXISTING regular file -> expected rc=0+$GC_BASE_REAL/a/existing-file.txt got rc=$rc out=[$out]"; fi

ln -sf "$GC_BASE_REAL/a/existing-file.txt" "$GC_BASE/a/link-to-file"
out=$(guard_canon_path "$GC_BASE/a/link-to-file" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/existing-file.txt" ]; then pass "guard_canon_path: final-component symlink resolves to its referent (codex-3, CR round 3)"; else fail "guard_canon_path: final-component symlink -> expected rc=0+$GC_BASE_REAL/a/existing-file.txt got rc=$rc out=[$out]"; fi

ln -sf "$GC_BASE/a/does-not-exist.txt" "$GC_BASE/a/dangling-link"
out=$(guard_canon_path "$GC_BASE/a/dangling-link" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ -n "$out" ]; then pass "guard_canon_path: dangling symlink does NOT return 1 (codex-3, CR round 3)"; else fail "guard_canon_path: dangling symlink -> expected rc=0+non-empty got rc=$rc out=[$out]"; fi

touch "$GC_BASE/a/long-chain-target.txt"
ln -sf "$GC_BASE_REAL/a/long-chain-target.txt" "$GC_BASE/a/long-chain-41"
i=41
while [ "$i" -gt 0 ]; do
    ln -sf "$GC_BASE_REAL/a/long-chain-$i" "$GC_BASE/a/long-chain-$((i-1))"
    i=$((i-1))
done
out=$(guard_canon_path "$GC_BASE/a/long-chain-0" 2>/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "guard_canon_path: >40-hop chain -> rc=1, no output (cap=40, depth-cap exhaustion is not success)"; else fail "guard_canon_path: >40-hop chain -> expected rc=1+empty got rc=$rc out=[$out] (cap=40)"; fi

touch "$GC_BASE/a/mid-chain-target.txt"
ln -sf "$GC_BASE_REAL/a/mid-chain-target.txt" "$GC_BASE/a/mid-chain-9"
i=9
while [ "$i" -gt 0 ]; do
    ln -sf "$GC_BASE_REAL/a/mid-chain-$i" "$GC_BASE/a/mid-chain-$((i-1))"
    i=$((i-1))
done
out=$(guard_canon_path "$GC_BASE/a/mid-chain-0" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/mid-chain-target.txt" ]; then pass "guard_canon_path: a ~10-hop chain now resolves at rc=0 under cap=40 (cap-raise control; was rc=1 under cap=8)"; else fail "guard_canon_path: ~10-hop chain -> expected rc=0+$GC_BASE_REAL/a/mid-chain-target.txt got rc=$rc out=[$out] (cap-raise control)"; fi

touch "$GC_BASE/a/short-chain-target.txt"
ln -sf "$GC_BASE_REAL/a/short-chain-target.txt" "$GC_BASE/a/short-chain-1"
ln -sf "$GC_BASE_REAL/a/short-chain-1" "$GC_BASE/a/short-chain-0"
out=$(guard_canon_path "$GC_BASE/a/short-chain-0" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/short-chain-target.txt" ]; then pass "guard_canon_path: a short (2-hop) chain still resolves to its referent at rc=0 (control)"; else fail "guard_canon_path: short chain -> expected rc=0+$GC_BASE_REAL/a/short-chain-target.txt got rc=$rc out=[$out] (control)"; fi

if [ -z "$_TIMEOUT_BIN" ]; then
    echo "  SKIP guard_canon_path symlink-loop row: no 'timeout'/'gtimeout' on PATH (hang-guard: never run unbounded)"
else
    ln -sf "$GC_BASE/a/loop-b" "$GC_BASE/a/loop-a"
    ln -sf "$GC_BASE/a/loop-a" "$GC_BASE/a/loop-b"
    out=$("$_TIMEOUT_BIN" 5 bash -c ". \"$LIB\"; guard_canon_path \"$GC_BASE/a/loop-a\"" 2>/dev/null); rc=$?
    if [ "$rc" -eq 124 ]; then
        fail "guard_canon_path: symlink loop -> timed out (rc=124), depth cap did not fire"
    elif [ "$rc" -eq 1 ] && [ -z "$out" ]; then
        pass "guard_canon_path: a symlink loop terminates via the depth cap and fails CLOSED, rc=1+no output (was rc=0+non-empty before the depth cap)"
    else
        fail "guard_canon_path: symlink loop -> expected rc=1+empty got rc=$rc out=[$out] (symlink loop)"
    fi
fi

mkdir -p "$GC_BASE/a/symdir-real"
touch "$GC_BASE/a/symdir-real/target.txt"
ln -sf "$GC_BASE_REAL/a/symdir-real" "$GC_BASE/a/symdir-alias"
ln -sf "$GC_BASE_REAL/a/symdir-alias/target.txt" "$GC_BASE/a/link-through-symdir"
out=$(guard_canon_path "$GC_BASE/a/link-through-symdir" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/symdir-real/target.txt" ]; then pass "guard_canon_path: a hop through a symlinked ANCESTOR directory is physically resolved (symlinked ancestor)"; else fail "guard_canon_path: hop through symlinked ancestor -> expected rc=0+$GC_BASE_REAL/a/symdir-real/target.txt (real dir, not the alias) got rc=$rc out=[$out] (symlinked ancestor)"; fi

mkdir -p "$GC_BASE/a/deep-primary"
ln -sf "$GC_BASE_REAL/a/deep-primary" "$GC_BASE/a/alias-to-deep-primary"
ln -sf "$GC_BASE_REAL/a/alias-to-deep-primary/missing-dir/f.txt" "$GC_BASE/a/deep-missing"
out=$(guard_canon_path "$GC_BASE/a/deep-missing" 2>/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$GC_BASE_REAL/a/deep-primary/missing-dir/f.txt" ]; then pass "guard_canon_path: a hop with a non-existent tail still resolves its symlinked ANCESTOR, not just the immediate parent (per-hop ancestor fix)"; else fail "guard_canon_path: hop with non-existent tail -> expected rc=0+$GC_BASE_REAL/a/deep-primary/missing-dir/f.txt (real dir, not the alias) got rc=$rc out=[$out] (per-hop ancestor fix)"; fi

out_follow=$(guard_canon_path "$GC_BASE/a/link-to-file" 2>/dev/null); rc_follow=$?
out_nofollow=$(guard_canon_path_nofollow "$GC_BASE/a/link-to-file" 2>/dev/null); rc_nofollow=$?
if [ "$rc_follow" -eq 0 ] && [ "$out_follow" = "$GC_BASE_REAL/a/existing-file.txt" ] \
   && [ "$rc_nofollow" -eq 0 ] && [ "$out_nofollow" = "$GC_BASE_REAL/a/link-to-file" ]; then
    pass "guard_canon_path follows / guard_canon_path_nofollow does not, on a FILE symlink (file symlink pair)"
else
    fail "guard_canon_path/guard_canon_path_nofollow pair (file symlink) -> expected follow=rc0:$GC_BASE_REAL/a/existing-file.txt nofollow=rc0:$GC_BASE_REAL/a/link-to-file, got follow=rc$rc_follow:[$out_follow] nofollow=rc$rc_nofollow:[$out_nofollow] (file symlink pair)"
fi

mkdir -p "$GC_BASE/a/nf-realdir"
ln -sf "$GC_BASE_REAL/a/nf-realdir" "$GC_BASE/a/nf-dirlink"
out_follow=$(guard_canon_path "$GC_BASE/a/nf-dirlink" 2>/dev/null); rc_follow=$?
out_nofollow=$(guard_canon_path_nofollow "$GC_BASE/a/nf-dirlink" 2>/dev/null); rc_nofollow=$?
if [ "$rc_follow" -eq 0 ] && [ "$out_follow" = "$GC_BASE_REAL/a/nf-realdir" ] \
   && [ "$rc_nofollow" -eq 0 ] && [ "$out_nofollow" = "$GC_BASE_REAL/a/nf-dirlink" ]; then
    pass "guard_canon_path follows / guard_canon_path_nofollow does not, on a DIRECTORY symlink (directory symlink pair)"
else
    fail "guard_canon_path/guard_canon_path_nofollow pair (DIRECTORY symlink) -> expected follow=rc0:$GC_BASE_REAL/a/nf-realdir nofollow=rc0:$GC_BASE_REAL/a/nf-dirlink, got follow=rc$rc_follow:[$out_follow] nofollow=rc$rc_nofollow:[$out_nofollow] (directory symlink pair)"
fi

out_nofollow=$(guard_canon_path_nofollow "$GC_BASE/a/nf-dirlink/" 2>/dev/null); rc_nofollow=$?
if [ "$rc_nofollow" -eq 0 ] && [ "$out_nofollow" = "$GC_BASE_REAL/a/nf-realdir" ]; then
    pass "guard_canon_path_nofollow: a trailing-slash directory-symlink path still FOLLOWs (trailing-slash form)"
else
    fail "guard_canon_path_nofollow: trailing-slash form -> expected rc=0+$GC_BASE_REAL/a/nf-realdir got rc=$rc_nofollow out=[$out_nofollow] (trailing-slash form)"
fi

ln -sf "$GC_BASE_REAL/a/symdir-real/target.txt" "$GC_BASE/a/symdir-real/entry-link"
out_nofollow=$(guard_canon_path_nofollow "$GC_BASE/a/symdir-alias/entry-link" 2>/dev/null); rc_nofollow=$?
if [ "$rc_nofollow" -eq 0 ] && [ "$out_nofollow" = "$GC_BASE_REAL/a/symdir-real/entry-link" ]; then
    pass "guard_canon_path_nofollow: entry name preserved, ANCESTOR physically resolved through a symlinked directory (entry name kept, ancestor resolved)"
else
    fail "guard_canon_path_nofollow: entry through symlinked ancestor -> expected rc=0+$GC_BASE_REAL/a/symdir-real/entry-link (real ancestor, entry name kept) got rc=$rc_nofollow out=[$out_nofollow] (entry name kept, ancestor resolved)"
fi

if [ "$(id -u)" != 0 ]; then
    mkdir -p "$GC_BASE/a/shut/in"
    chmod 000 "$GC_BASE/a/shut"
    out=$(guard_canon_path "$GC_BASE/a/shut/in/x" 2>&1); rc=$?
    chmod 700 "$GC_BASE/a/shut"
    if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "guard_canon_path: a folder that cannot be entered fails without a word"; else fail "guard_canon_path: a folder that cannot be entered -> expected rc=1 and no output, got rc=$rc out=[$out]"; fi
fi

out=$(guard_canon_path "C:/win-repo/file.txt" 2>/dev/null); rc=$?
case "$out" in
    "$PWD"|"$PWD"/*) fail "guard_canon_path: Windows drive path -> got \$PWD-prefixed [$out] (codex-7)" ;;
    *) if [ "$rc" -eq 0 ] && [ -n "$out" ]; then pass "guard_canon_path: Windows drive path C:/... is not \$PWD-prefixed (codex-7/codex-5; real Git-Bash cd semantics — e.g. resolving through pwd -P to /c/win-repo — remain unverified on this Linux station, but are NOT flagged as a false failure here)"; else fail "guard_canon_path: Windows drive path -> expected non-empty output at rc=0, got rc=$rc out=[$out] (codex-7)"; fi ;;
esac

echo "-- repo_root_for_path --"
RR_REPO="$FIX/rr-repo"
mkdir -p "$RR_REPO/sub"
git -C "$RR_REPO" init -q -b main
GITID -C "$RR_REPO" commit -q --allow-empty -m init
: > "$RR_REPO/sub/file.txt"

out=$(repo_root_for_path "$RR_REPO/sub/file.txt")
if [ "$out" = "$RR_REPO" ]; then pass "repo_root_for_path: from a file inside a repo"; else fail "repo_root_for_path: file inside repo -> expected $RR_REPO got [$out]"; fi

out=$(repo_root_for_path "$RR_REPO/newdir/deep/notyet.txt")
if [ "$out" = "$RR_REPO" ]; then pass "repo_root_for_path: not-yet-created file, missing parent dirs"; else fail "repo_root_for_path: not-yet-created file -> expected $RR_REPO got [$out]"; fi

out=$(repo_root_for_path "$RR_REPO")
if [ "$out" = "$RR_REPO" ]; then pass "repo_root_for_path: the repo DIRECTORY itself (cp x <primary> shape)"; else fail "repo_root_for_path: repo directory itself -> expected $RR_REPO got [$out]"; fi

repo_root_for_path "$HOME/nowhere/file.txt"; rc=$?
if [ "$rc" -eq 1 ]; then pass "repo_root_for_path: path in no repo -> rc=1"; else fail "repo_root_for_path: no repo -> expected rc=1 got $rc"; fi

echo "-- primary_checkout_root --"
PC_PRIMARY="$FIX/pc-primary"
mkdir -p "$PC_PRIMARY"
git -C "$PC_PRIMARY" init -q -b main
GITID -C "$PC_PRIMARY" commit -q --allow-empty -m init
git -C "$PC_PRIMARY" branch -q feat/x
PC_PRIMARY_REAL=$(cd "$PC_PRIMARY" && pwd -P)
PC_WT="$FIX/pc-wt"
git -C "$PC_PRIMARY" worktree add -q "$PC_WT" feat/x

out=$(primary_checkout_root "$PC_PRIMARY")
if [ "$out" = "$PC_PRIMARY_REAL" ]; then pass "primary_checkout_root: from the primary"; else fail "primary_checkout_root: primary -> expected $PC_PRIMARY_REAL got [$out]"; fi

out=$(primary_checkout_root "$PC_WT")
if [ "$out" = "$PC_PRIMARY_REAL" ]; then pass "primary_checkout_root: from a LINKED WORKTREE -> echoes the primary"; else fail "primary_checkout_root: linked worktree -> expected primary $PC_PRIMARY_REAL got [$out]"; fi

SEP_CHECKOUT="$FIX/pc-sep-checkout"
SEP_GITDIR_PARENT="$FIX/pc-sep-gitdir-parent"
mkdir -p "$SEP_GITDIR_PARENT"
git init -q --separate-git-dir="$SEP_GITDIR_PARENT/repo.git" "$SEP_CHECKOUT"
GITID -C "$SEP_CHECKOUT" commit -q --allow-empty -m init
SEP_CHECKOUT_REAL=$(cd "$SEP_CHECKOUT" && pwd -P)

out=$(primary_checkout_root "$SEP_CHECKOUT")
if [ "$out" = "$SEP_CHECKOUT_REAL" ]; then pass "primary_checkout_root: --separate-git-dir -> echoes the checkout, not dirname(common_dir)"; else fail "primary_checkout_root: --separate-git-dir -> expected checkout $SEP_CHECKOUT_REAL got [$out]"; fi

mkdir -p "$FIX/pc-none"
primary_checkout_root "$FIX/pc-none"; rc=$?
if [ "$rc" -eq 1 ]; then pass "primary_checkout_root: non-repo -> rc=1"; else fail "primary_checkout_root: non-repo -> expected rc=1 got $rc"; fi

echo "-- main_checkout_verdict --"
MV_MAIN="$FIX/mv-main"
mkdir -p "$MV_MAIN"
git -C "$MV_MAIN" init -q -b main
printf 'A\n' > "$MV_MAIN/a.txt"
git -C "$MV_MAIN" add a.txt
GITID -C "$MV_MAIN" commit -q -m init
MV_MAIN_C=$(cd "$MV_MAIN" && pwd -P)
mkdir -p "$MV_MAIN/.git/info"
printf 'ignored.local\n.env\n.single-writer\n' >> "$MV_MAIN/.git/info/exclude"
if git -C "$MV_MAIN" check-ignore -q -- .single-writer; then
    pass "main_checkout_verdict fixture: .single-writer is ignored in mv-main"
else
    fail "main_checkout_verdict fixture: .single-writer NOT ignored in mv-main — row would be vacuous"
fi

out=$(main_checkout_verdict "$MV_MAIN_C/a.txt"); rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: on-main tracked target -> rc=1"; else fail "main_checkout_verdict: on-main -> expected rc=1+$MV_MAIN_C got rc=$rc out=[$out]"; fi

MV_PRIMFEAT="$FIX/mv-primfeat"
mkdir -p "$MV_PRIMFEAT"
git -C "$MV_PRIMFEAT" init -q -b main
GITID -C "$MV_PRIMFEAT" commit -q --allow-empty -m init
git -C "$MV_PRIMFEAT" checkout -q -b feat/y
MV_PRIMFEAT_C=$(cd "$MV_PRIMFEAT" && pwd -P)

out=$(main_checkout_verdict "$MV_PRIMFEAT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ] && [ "$out" = "$MV_PRIMFEAT_C" ]; then pass "main_checkout_verdict: primary-checkout-on-feature-branch target -> rc=2"; else fail "main_checkout_verdict: primary-feature -> expected rc=2+$MV_PRIMFEAT_C got rc=$rc out=[$out]"; fi

git -C "$MV_MAIN" branch -q feat/wt
MV_WT="$FIX/mv-wt"
git -C "$MV_MAIN" worktree add -q "$MV_WT" feat/wt
MV_WT_C=$(cd "$MV_WT" && pwd -P)

out=$(main_checkout_verdict "$MV_WT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$MV_WT_C" ]; then pass "main_checkout_verdict: linked-worktree target -> rc=0"; else fail "main_checkout_verdict: linked worktree -> expected rc=0+$MV_WT_C got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_MAIN_C/handovers/x.md"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: <repo>/handovers/x.md on main -> rc=0"; else fail "main_checkout_verdict: handovers carve-out -> expected rc=0+$MV_MAIN_C got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_MAIN_C/ignored.local"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: untracked+gitignored file on main -> rc=0"; else fail "main_checkout_verdict: untracked+gitignored -> expected rc=0+$MV_MAIN_C got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_MAIN_C/.env"); rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: secret-class basename (.env) untracked+gitignored on main -> rc=1 (stays denied)"; else fail "main_checkout_verdict: secret .env -> expected rc=1+$MV_MAIN_C got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_MAIN_C/.single-writer"); rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: .single-writer untracked+gitignored on main -> rc=1 (carve-out for the untracked, gitignored marker)"; else fail "main_checkout_verdict: .single-writer target -> expected rc=1+$MV_MAIN_C got rc=$rc out=[$out]"; fi

out=$(EDIT_ON_MAIN_OK=1 main_checkout_verdict "$MV_MAIN_C/a.txt"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$MV_MAIN_C" ]; then pass "main_checkout_verdict: EDIT_ON_MAIN_OK=1 -> rc=0"; else fail "main_checkout_verdict: EDIT_ON_MAIN_OK=1 -> expected rc=0+$MV_MAIN_C got rc=$rc out=[$out]"; fi

MV_SW="$FIX/mv-singlewriter"
mkdir -p "$MV_SW"
git -C "$MV_SW" init -q -b main
GITID -C "$MV_SW" commit -q --allow-empty -m init
: > "$MV_SW/.single-writer"
MV_SW_C=$(cd "$MV_SW" && pwd -P)

out=$(main_checkout_verdict "$MV_SW_C/other.txt"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$MV_SW_C" ]; then pass "main_checkout_verdict: repo carrying a .single-writer marker -> rc=0"; else fail "main_checkout_verdict: .single-writer marker repo -> expected rc=0+$MV_SW_C got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$HOME/nowhere/file.txt"); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "main_checkout_verdict: path in no repo -> rc=0, no output"; else fail "main_checkout_verdict: no repo -> expected rc=0+empty got rc=$rc out=[$out]"; fi

MV_SCR="$FIX/claude-$(id -u)/proj/sess/scratchpad"
mkdir -p "$MV_SCR"
MV_SCR_FEAT="$MV_SCR/gfork/feat"
mkdir -p "$MV_SCR_FEAT"
git -C "$MV_SCR_FEAT" init -q -b main
GITID -C "$MV_SCR_FEAT" commit -q --allow-empty -m init
git -C "$MV_SCR_FEAT" checkout -q -b feat/z
MV_SCR_FEAT_C=$(cd "$MV_SCR_FEAT" && pwd -P)
MV_SCR_MAIN="$MV_SCR/gfork/onmain"
mkdir -p "$MV_SCR_MAIN"
git -C "$MV_SCR_MAIN" init -q -b main
GITID -C "$MV_SCR_MAIN" commit -q --allow-empty -m init
MV_SCR_MAIN_C=$(cd "$MV_SCR_MAIN" && pwd -P)

out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_FEAT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: scratchpad clone on a feature branch -> rc=0 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch clone on feature -> expected rc=0 got rc=$rc out=[$out]"; fi

out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_FEAT_C/.single-writer"); rc=$?
if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: .single-writer in a scratchpad clone -> rc=0 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch clone .single-writer -> expected rc=0 got rc=$rc out=[$out]"; fi

out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_MAIN_C/newfile.txt"); rc=$?
if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: scratchpad clone on main -> rc=0 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch clone on main -> expected rc=0 got rc=$rc out=[$out]"; fi

out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_PRIMFEAT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: clone outside the scratch roots, TMPDIR set -> rc=2 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: non-scratch primary-feature with TMPDIR -> expected rc=2 got rc=$rc out=[$out]"; fi

out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_MAIN_C/a.txt"); rc=$?
if [ "$rc" -eq 1 ]; then pass "main_checkout_verdict: on-main clone outside the scratch roots, TMPDIR set -> rc=1 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: non-scratch main with TMPDIR -> expected rc=1 got rc=$rc out=[$out]"; fi

MV_SCR_HD="$MV_SCR/gfork/himmelish"
mkdir -p "$MV_SCR_HD"
git -C "$MV_SCR_HD" init -q -b main
GITID -C "$MV_SCR_HD" commit -q --allow-empty -m init
git -C "$MV_SCR_HD" checkout -q -b feat/h
: > "$MV_SCR_HD/.himmel-dev"
MV_SCR_HD_C=$(cd "$MV_SCR_HD" && pwd -P)
out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_HD_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad clone carrying the .himmel-dev marker stays denied -> rc=2 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch himmel-dev clone -> expected rc=2 got rc=$rc out=[$out]"; fi

out=$(TMPDIR="$FIX" CLAUDE_PROJECT_DIR="$MV_SCR_FEAT_C" main_checkout_verdict "$MV_SCR_FEAT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: the session's own project checkout stays denied even under the scratchpad -> rc=2 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch clone == CLAUDE_PROJECT_DIR -> expected rc=2 got rc=$rc out=[$out]"; fi

ln -sfn "$MV_PRIMFEAT_C" "$MV_SCR/linkprim"
canon=$(guard_canon_path "$MV_SCR/linkprim/newfile.txt")
out=$(TMPDIR="$FIX" main_checkout_verdict "$canon"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad symlink into a primary checkout -> rc=2 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch symlink into primary -> expected rc=2 got rc=$rc canon=[$canon] out=[$out]"; fi

canon=$(guard_canon_path "$MV_SCR/gfork/../../../../../mv-primfeat/newfile.txt")
out=$(TMPDIR="$FIX" main_checkout_verdict "$canon"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad .. path into a primary checkout -> rc=2 (scratchpad-root carve-out)"; else fail "main_checkout_verdict: scratch .. into primary -> expected rc=2 got rc=$rc canon=[$canon] out=[$out]"; fi

MV_SCR_LN="$MV_SCR/gfork/lnk"
mkdir -p "$MV_SCR_LN"
ln -s "$MV_PRIMFEAT_C/.git" "$MV_SCR_LN/.git"
MV_SCR_LN_C=$(cd "$MV_SCR_LN" && pwd -P)
out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_LN_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad dir with a symlinked .git into a primary -> rc=2 (refuse)"; else fail "main_checkout_verdict: scratch symlinked .git -> expected rc=2 got rc=$rc out=[$out]"; fi

MV_SCR_CD="$MV_SCR/gfork/commondir"
mkdir -p "$MV_SCR_CD/.git"
printf 'ref: refs/heads/feat/y\n' > "$MV_SCR_CD/.git/HEAD"
printf '%s\n' "$MV_PRIMFEAT_C/.git" > "$MV_SCR_CD/.git/commondir"
MV_SCR_CD_C=$(cd "$MV_SCR_CD" && pwd -P)
out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_CD_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad .git dir with a commondir file into a primary -> rc=2 (refuse)"; else fail "main_checkout_verdict: scratch commondir -> expected rc=2 got rc=$rc out=[$out]"; fi

MV_SCR_CW="$MV_SCR/gfork/coreworktree"
mkdir -p "$MV_SCR_CW"
git -C "$MV_SCR_CW" init -q -b main
GITID -C "$MV_SCR_CW" commit -q --allow-empty -m init
git -C "$MV_SCR_CW" checkout -q -b feat/w
git -C "$MV_SCR_CW" config core.worktree "$MV_PRIMFEAT_C"
MV_SCR_CW_C=$(cd "$MV_SCR_CW" && pwd -P)
out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_CW_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad clone with core.worktree set -> rc=2 (refuse)"; else fail "main_checkout_verdict: scratch core.worktree -> expected rc=2 got rc=$rc out=[$out]"; fi

for MV_KIND in config index refs hooks objects config-hardlink objects-info-hardlink objects-fanout-symlink; do
    MV_D="$MV_SCR/gfork/dotgit-$MV_KIND"
    mkdir -p "$MV_D"
    git -C "$MV_D" init -q -b main
    printf 'x\n' > "$MV_D/f.txt"
    git -C "$MV_D" add f.txt
    GITID -C "$MV_D" commit -q -m init
    git -C "$MV_D" checkout -q -b feat/q
    case "$MV_KIND" in
        config)          rm "$MV_D/.git/config";        ln -s "$MV_PRIMFEAT_C/.git/config" "$MV_D/.git/config" ;;
        index)           rm -f "$MV_D/.git/index";      ln -s "$MV_PRIMFEAT_C/.git/index" "$MV_D/.git/index" ;;
        refs)            rm -rf "$MV_D/.git/refs";      ln -s "$MV_PRIMFEAT_C/.git/refs" "$MV_D/.git/refs" ;;
        hooks)           rm -rf "$MV_D/.git/hooks";     ln -s "$MV_PRIMFEAT_C/.git/hooks" "$MV_D/.git/hooks" ;;
        objects)         rm -rf "$MV_D/.git/objects";   ln -s "$MV_PRIMFEAT_C/.git/objects" "$MV_D/.git/objects" ;;
        config-hardlink) rm "$MV_D/.git/config";        ln "$MV_PRIMFEAT_C/.git/config" "$MV_D/.git/config" ;;
        objects-info-hardlink)   mkdir -p "$MV_D/.git/objects/info"; ln "$MV_PRIMFEAT_C/.git/config" "$MV_D/.git/objects/info/shared" ;;
        objects-fanout-symlink)  mkdir -p "$MV_D/.git/objects/ab";   ln -s "$MV_PRIMFEAT_C/.git/config" "$MV_D/.git/objects/ab/evil" ;;
    esac
    MV_D_C=$(cd "$MV_D" && pwd -P)
    out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_D_C/newfile.txt"); rc=$?
    if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad clone with .git/$MV_KIND leading into a primary -> rc=2 (refuse)"; else fail "main_checkout_verdict: scratch .git/$MV_KIND into primary -> expected rc=2 got rc=$rc out=[$out]"; fi
done

MV_HL="$MV_SCR/gfork/localclone"
if git clone -q "$MV_PRIMFEAT_C" "$MV_HL" >/dev/null 2>&1 && MV_HL_C=$(cd "$MV_HL" && pwd -P); then
    out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_HL_C/newfile.txt"); rc=$?
    if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad clone of a local path with hard-linked objects -> rc=2 (refuse)"; else fail "main_checkout_verdict: hard-linked local clone -> expected rc=2 got rc=$rc out=[$out]"; fi
else
    fail "main_checkout_verdict fixture: the local clone for the hard-link row failed - the row would test a missing clone"
fi

MV_NH="$MV_SCR/gfork/nohardlinks"
if git clone -q --no-hardlinks "$MV_PRIMFEAT_C" "$MV_NH" >/dev/null 2>&1 && MV_NH_C=$(cd "$MV_NH" && pwd -P); then
    out=$(TMPDIR="$FIX" main_checkout_verdict "$MV_NH_C/newfile.txt"); rc=$?
    if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: scratchpad clone made with --no-hardlinks -> rc=0"; else fail "main_checkout_verdict: --no-hardlinks clone -> expected rc=0 got rc=$rc out=[$out]"; fi
else
    fail "main_checkout_verdict fixture: the --no-hardlinks clone failed - the row would test a missing clone"
fi

MV_PER="$HOME/.himmel/scratch"
mkdir -p "$MV_PER/gfork"
git -C "$MV_PER/graphify" init -q -b main 2>/dev/null || { mkdir -p "$MV_PER/graphify"; git -C "$MV_PER/graphify" init -q -b main; }
GITID -C "$MV_PER/graphify" commit -q --allow-empty -m init
git -C "$MV_PER/graphify" checkout -q -b feat/p
MV_PER_C=$(cd "$MV_PER/graphify" && pwd -P)
mkdir -p "$MV_PER/gfork/nested"
git -C "$MV_PER/gfork/nested" init -q -b main || { fail "main_checkout_verdict fixture: the nested persistent-root git init failed - the row would test a missing repo"; }
GITID -C "$MV_PER/gfork/nested" commit -q --allow-empty -m init
MV_PERN_C=$(cd "$MV_PER/gfork/nested" && pwd -P)

out=$(main_checkout_verdict "$MV_PER_C/newfile.txt"); rc=$?
if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: clone under ~/.himmel/scratch -> rc=0 (persistent-root carve-out)"; else fail "main_checkout_verdict: persistent-root clone -> expected rc=0 got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_PERN_C/newfile.txt"); rc=$?
if [ "$rc" -eq 0 ]; then pass "main_checkout_verdict: clone nested under ~/.himmel/scratch/<dir>/ on main -> rc=0 (persistent-root carve-out)"; else fail "main_checkout_verdict: nested persistent-root clone -> expected rc=0 got rc=$rc out=[$out]"; fi

: > "$MV_PER_C/.himmel-dev"
out=$(main_checkout_verdict "$MV_PER_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: persistent-root clone carrying .himmel-dev stays denied -> rc=2 (persistent-root carve-out)"; else fail "main_checkout_verdict: persistent himmel-dev clone -> expected rc=2 got rc=$rc out=[$out]"; fi
rm -f "$MV_PER_C/.himmel-dev"

out=$(CLAUDE_PROJECT_DIR="$MV_PER_C" main_checkout_verdict "$MV_PER_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: the project checkout stays denied under the persistent root -> rc=2 (persistent-root carve-out)"; else fail "main_checkout_verdict: persistent clone == CLAUDE_PROJECT_DIR -> expected rc=2 got rc=$rc out=[$out]"; fi

out=$(main_checkout_verdict "$MV_PRIMFEAT_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: a primary outside the persistent root stays denied -> rc=2 (persistent-root carve-out)"; else fail "main_checkout_verdict: primary with a persistent root present -> expected rc=2 got rc=$rc out=[$out]"; fi

MV_PER_LN="$MV_PER/lnk"
mkdir -p "$MV_PER_LN"
ln -s "$MV_PRIMFEAT_C/.git" "$MV_PER_LN/.git"
MV_PER_LN_C=$(cd "$MV_PER_LN" && pwd -P)
out=$(main_checkout_verdict "$MV_PER_LN_C/newfile.txt"); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: persistent-root dir with a symlinked .git into a primary -> rc=2 (persistent-root carve-out)"; else fail "main_checkout_verdict: persistent symlinked .git -> expected rc=2 got rc=$rc out=[$out]"; fi

MV_NOAP2="$FIX/noap2/scripts/guardrails"
mkdir -p "$MV_NOAP2"
cp "$LIB" "$MV_NOAP2/lib.sh"
out=$( ( . "$MV_NOAP2/lib.sh"; main_checkout_verdict "$MV_PER_C/newfile.txt" ) ); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: persistent-root clone refused when adopted-primary.sh is missing -> rc=2 (persistent-root carve-out)"; else fail "main_checkout_verdict: persistent root, missing adopted-primary.sh -> expected rc=2 got rc=$rc out=[$out]"; fi

MV_NOAP="$FIX/noap/scripts/guardrails"
mkdir -p "$MV_NOAP"
cp "$LIB" "$MV_NOAP/lib.sh"
out=$( ( . "$MV_NOAP/lib.sh"; TMPDIR="$FIX" main_checkout_verdict "$MV_SCR_FEAT_C/newfile.txt" ) ); rc=$?
if [ "$rc" -eq 2 ]; then pass "main_checkout_verdict: scratchpad clone refused when adopted-primary.sh is missing -> rc=2"; else fail "main_checkout_verdict: missing adopted-primary.sh -> expected rc=2 got rc=$rc out=[$out]"; fi

SPU=$(id -u)
SP1="$FIX/sp1"; mkdir -p "$SP1/.git" "$SP1/claude-$SPU/p/s/scratchpad" "$SP1/other"
SP1_C=$(cd "$SP1" && pwd -P)
out=$(TMPDIR="$SP1" main_checkout_verdict "$SP1_C/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$SP1_C" ]; then pass "main_checkout_verdict: an empty temp-root .git lets a scratchpad Write through and names the root -> rc=0"; else fail "main_checkout_verdict: empty temp-root .git -> expected rc=0+$SP1_C got rc=$rc out=[$out]"; fi
out=$(TMPDIR="$SP1" main_checkout_verdict "$SP1_C/other/x.py"); rc=$?
if [ "$rc" -eq 3 ]; then pass "main_checkout_verdict: an empty temp-root .git still refuses a Write outside the scratchpad -> rc=3"; else fail "main_checkout_verdict: empty temp-root .git outside the scratchpad -> expected rc=3 got rc=$rc out=[$out]"; fi
SP2="$FIX/sp2"; mkdir -p "$SP2/.git" "$SP2/claude-$SPU/p/s/scratchpad"
printf '%s\n' "$MV_MAIN_C/.git" > "$SP2/.git/commondir"
ln -s refs/heads/main "$SP2/.git/HEAD"
SP2_C=$(cd "$SP2" && pwd -P)
out=$(TMPDIR="$SP2" main_checkout_verdict "$SP2_C/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -ne 0 ]; then pass "main_checkout_verdict: a temp-root .git with a commondir and a symlinked HEAD is not exempt -> rc=$rc"; else fail "main_checkout_verdict: commondir + symlinked HEAD temp-root .git -> expected a refusal got rc=0 out=[$out]"; fi
SP3="$MV_MAIN_C/.sp3"; mkdir -p "$SP3/claude-$SPU/p/s/scratchpad"
printf 'garbage\n' > "$SP3/.git"
out=$(TMPDIR="$SP3" main_checkout_verdict "$SP3/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -ne 0 ]; then pass "main_checkout_verdict: a garbage gitfile at a temp root inside a checkout is not exempt -> rc=$rc"; else fail "main_checkout_verdict: garbage gitfile temp root in a checkout -> expected a refusal got rc=0 out=[$out]"; fi
rm -rf "$SP3"
SP6="$FIX/sp6"; mkdir -p "$SP6/.git" "$SP6/claude-$SPU/p/s/scratchpad"
printf '%s\n' "$MV_MAIN_C/.git" > "$SP6/commondir"
ln -s refs/heads/main "$SP6/HEAD"
SP6_C=$(cd "$SP6" && pwd -P)
out=$(TMPDIR="$SP6" main_checkout_verdict "$SP6_C/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -eq 3 ]; then pass "main_checkout_verdict: a temp root that is a git dir with a commondir and a symlinked HEAD is not exempt -> rc=3"; else fail "main_checkout_verdict: bare-style temp root -> expected rc=3 got rc=$rc out=[$out]"; fi
SP7="$MV_MAIN_C/.sp7"; mkdir -p "$SP7/.git" "$SP7/claude-$SPU/p/s/scratchpad"
out=$(GIT_CEILING_DIRECTORIES="$MV_MAIN_C" TMPDIR="$SP7" main_checkout_verdict "$SP7/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -eq 3 ]; then pass "main_checkout_verdict: an empty temp-root .git in a checkout is not exempt when git stops at a ceiling directory -> rc=3"; else fail "main_checkout_verdict: ceiling fixture -> expected rc=3 got rc=$rc out=[$out]"; fi
rm -rf "$SP7"
SP5="$FIX/sp5"; mkdir -p "$SP5/claude-$SPU/p/s/scratchpad/.git"
SP5_C=$(cd "$SP5" && pwd -P)
out=$(TMPDIR="$SP5" main_checkout_verdict "$SP5_C/claude-$SPU/p/s/scratchpad/x.py"); rc=$?
if [ "$rc" -eq 3 ]; then pass "main_checkout_verdict: an empty .git directly in the scratchpad is not exempt -> rc=3"; else fail "main_checkout_verdict: .git in the scratchpad -> expected rc=3 got rc=$rc out=[$out]"; fi

git -C "$MV_MAIN" worktree remove --force "$MV_WT" 2>/dev/null || true
git -C "$PC_PRIMARY" worktree remove --force "$PC_WT" 2>/dev/null || true
rm -rf "$FIX"
trap - EXIT
export HOME="$_REAL_HOME"
unset GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL

if [ "$failures" -eq 0 ]; then
    echo "OK: all cases passed"
    exit 0
else
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
