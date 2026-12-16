#!/usr/bin/env bash
# evidence: a suite running under the bwrap sandbox cannot delete a sibling worktree's admin entry with `git worktree prune`, and can again once the git-dir guard is taken out of the runner
# not-shown: the live station, where the siblings are T3 worktrees under the real HOME; a fixture HOME stands in
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
suite="$src/scripts/ci/test-run-shell-tests-git-guard.sh"
runner="$src/scripts/ci/run-shell-tests.sh"
[ -f "$suite" ] || fail "setup: no git-guard suite"
mut=$(mktemp "${TMPDIR:-$src}/ev-12823.XXXXXX") || fail "setup: mktemp"
trap 'rm -f "$mut"' EXIT

echo "== 1. runner as shipped"
out=$(RUNNER="$runner" bash "$suite" 2>&1); rc=$?
grep -E '^(ok|FAIL|SKIP) ' <<< "$out"
if [ "$rc" -ne 0 ] || grep -q '^SKIP git-guard' <<< "$out"; then fail "the guard suite does not pass"; fi

echo
echo "== 2. same suite, git-dir guard removed and the old writable bind back"
# shellcheck disable=SC2016  # literal runner source
sed -e 's|_sbx_base+=(--overlay-src "$_d" --tmp-overlay "$_d")|_sbx_base+=(--bind "$_d" "$_d")|' \
    -e 's|_sbx_base+=(--ro-bind "$_d" "$_d")$|_sbx_base+=(--bind "$_d" "$_d")|' "$runner" > "$mut" || fail "setup: mutate"
! cmp -s "$runner" "$mut" || fail "setup: the mutation changed nothing"
out=$(RUNNER="$mut" bash "$suite" 2>&1); rc=$?
grep -E '^(ok|FAIL|SKIP) ' <<< "$out"
[ "$rc" -ne 0 ] || fail "the guard suite passes with the git dir writable"
grep -q '^FAIL linked worktree: the sibling entry survives$' <<< "$out" \
    || fail "the guard suite does not see the sibling entry deleted"
echo
echo "EVIDENCE-CLAIM holds"
