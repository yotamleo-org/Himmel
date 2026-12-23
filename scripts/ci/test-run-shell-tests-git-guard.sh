#!/usr/bin/env bash
# Promise: a sandboxed suite cannot change the host git dir, so a `git worktree
# prune` inside it never deletes a sibling worktree's admin entry.
set -uo pipefail

CI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="${RUNNER:-$CI_DIR/run-shell-tests.sh}"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$CI_DIR/../lib/fixture-tempdir.sh"

if ! command -v bwrap >/dev/null 2>&1 || ! bwrap --die-with-parent --unshare-pid --ro-bind / / --dev /dev --proc /proc true >/dev/null 2>&1; then
    echo "SKIP git-guard: bwrap cannot create a namespace here"
    exit 0
fi

FAIL=0
check() {
    local label="$1"
    shift
    if "$@"; then echo "ok   $label"; else echo "FAIL $label"; FAIL=1; printf '%s\n' "$out"; fi
}
# shellcheck disable=SC2329
ran_green() { [ "$rc" -eq 0 ] && grep -Fq '[PASS]' <<< "$out"; }

tmp=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$tmp"' EXIT
while IFS= read -r v; do unset "$v"; done <<< "$(git rev-parse --local-env-vars)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

( . "$CI_DIR/../lib/himmel-tmp.sh" && himmel_tmp_root >/dev/null ) || export HIMMEL_TMP_ROOT="$tmp/himmel_tmp"

home="$tmp/home"
repo="$tmp/repo"
sibling="$home/.t3/sibling-wt"
runner_wt="$tmp/runner-wt"
mkdir -p "$home/.t3" || exit 1
git init -q "$repo" || exit 1
mkdir -p "$repo/scripts" "$repo/suites" || exit 1
cp -R "$CI_DIR" "$CI_DIR/../lib" "$repo/scripts/" || exit 1
cp "$RUNNER" "$repo/scripts/ci/run-shell-tests.sh" || exit 1
[ -z "${SUITE_BWRAP_LIB:-}" ] || cp "$SUITE_BWRAP_LIB" "$repo/scripts/lib/suite-bwrap.sh" || exit 1
cat > "$repo/suites/test-prune.sh" <<'SHEOF'
#!/usr/bin/env bash
# suite-sandbox: git-overlay
root="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${GUARD_WANT_ADD:-}" ]; then
    git -C "$root" worktree add -q --detach "$TMPDIR/added" || exit 1
fi
git -C "$root" worktree prune >/dev/null 2>&1
exit 0
SHEOF
chmod +x "$repo/suites/test-prune.sh"
git -C "$repo" add -A || exit 1
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q -m init || exit 1
git -C "$repo" worktree add -q --detach "$sibling" || exit 1
git -C "$repo" worktree add -q --detach "$runner_wt" || exit 1
admin="$repo/.git/worktrees"

run_suite() {
    local tree="$1"
    shift
    out=$(cd "$tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME "$@" \
        HOME="$home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
        bash "$tree/scripts/ci/run-shell-tests.sh" "$tree/suites" 2>&1)
    rc=$?
}

run_suite "$runner_wt"
check "linked worktree: the pruning suite runs" ran_green
check "linked worktree: the sibling entry survives" test -d "$admin/sibling-wt"

run_suite "$repo"
check "primary checkout: the pruning suite runs" ran_green
check "primary checkout: the sibling entry survives" test -d "$admin/sibling-wt"

if [ ! -e /run/.himmel-suite-sandbox ] && bwrap --unshare-pid --ro-bind / / --overlay-src "$repo" --tmp-overlay "$repo" true >/dev/null 2>&1; then
    run_suite "$runner_wt" GUARD_WANT_ADD=1
    check "overlay: a suite can still add a worktree" ran_green
    check "overlay: the added worktree leaves no host entry" test ! -e "$admin/added"
else
    echo "SKIP overlay cases: bwrap has no --tmp-overlay here"
fi

sblib="$runner_wt/scripts/lib/suite-bwrap.sh"
cp "$sblib" "$tmp/suite-bwrap.orig" || exit 1
sed 's/^_sb_overlay_ok() {$/_sb_overlay_ok() { return 1/' "$tmp/suite-bwrap.orig" > "$tmp/suite-bwrap.noov" || exit 1
check "no overlay support: the probe is really replaced" test -n "$(diff "$tmp/suite-bwrap.orig" "$tmp/suite-bwrap.noov")"
cp "$tmp/suite-bwrap.noov" "$sblib" || exit 1
run_suite "$runner_wt"
cp "$tmp/suite-bwrap.orig" "$sblib" || exit 1
check "no overlay support: the pruning suite runs" ran_green
check "no overlay support: the sibling entry survives" test -d "$admin/sibling-wt"

exit "$FAIL"
