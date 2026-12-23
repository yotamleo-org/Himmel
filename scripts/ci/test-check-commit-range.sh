#!/usr/bin/env bash
# Hermetic test for scripts/ci/check-commit-range.sh. Builds throw-
# away git repos with known-good/bad commits and asserts the gate's verdict.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
CR="$REPO_ROOT/scripts/ci/check-commit-range.sh"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"
[ -f "$CR" ] || { echo "FAIL: $CR not found"; exit 1; }
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

mkrepo() {
    local d="$1"; shift
    (
        fixture_enter_git_init_dir "$d" || exit 1
        git init -q
        git config user.email t@e
        git config user.name t
        git commit -q --allow-empty -m "chore: base"
        git rev-parse HEAD > .base
        local m
        for m in "$@"; do git commit -q --allow-empty -m "$m"; done
    )
}

run_cr() {
    local d="$1" base
    base="$(cat "$d/.base")"
    ( cd "$d" && TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME \
        TICKET_ID_TRUSTED_AUTHOR="${TICKET_ID_TRUSTED_AUTHOR:-}" bash "$CR" "$base" 2>&1 )
}

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "feat(x): ACME-1 good commit" "broken commit no type"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "non-conventional -> rc1"; else fail "expected rc1, got $rc: $out"; fi
if grepq "$out" 'broken commit no type'; then pass "surfaces offending subject"; else fail "no offending subject: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(api): ACME-2 ok" "chore: ACME-3 tidy"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "clean range -> rc0"; else fail "expected rc0, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(api): ACME-2 ok"
git -C "$t" checkout -q -b side
git -C "$t" commit -q --allow-empty -m "feat(y): ACME-4 side work"
git -C "$t" checkout -q -
git -C "$t" merge -q --no-ff --no-edit side
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "range containing a real merge commit -> rc0"; else fail "expected rc0, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "Merge branch 'fake' into main"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "merge-shaped single-parent commit still fails"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "feat(x): ACME-abc malformed ticket"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "malformed ticket -> rc1"; else fail "expected rc1, got $rc: $out"; fi
if grepq "$out" -i 'malformed'; then pass "names malformed ticket"; else fail "no malformed msg: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "chore: ticket omitted"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "ticketless strict commit -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t"
git -C "$t" -c user.name='dependabot[bot]' -c user.email='bot@example.invalid' \
  commit -q --allow-empty -m "chore: bump dependency"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "bot metadata without trusted author -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "chore: bump dependency"
out="$(TICKET_ID_TRUSTED_AUTHOR='dependabot[bot]' run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "trusted bot with human commit author -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t"
git -C "$t" -c user.name='dependabot[bot]' -c user.email='bot@example.invalid' \
  commit -q --allow-empty -m "chore: bump dependency"
out="$(TICKET_ID_TRUSTED_AUTHOR='dependabot[bot]' run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "trusted bot and bot commit author -> rc0"; else fail "expected rc0, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "chore: x"
out="$( cd "$t" && bash "$CR" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" 2>&1 )"; rc=$?
if [ "$rc" -eq 2 ]; then pass "unresolvable base -> rc2"; else fail "expected rc2, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t"
out="$( cd "$t" && bash "$CR" HEAD 2>&1 )"; rc=$?
if [ "$rc" -eq 0 ]; then pass "empty range -> rc0"; else fail "expected rc0, got $rc: $out"; fi
if grepq "$out" -i 'nothing to lint'; then pass "empty range reports nothing to lint"; else fail "no nothing-to-lint msg: $out"; fi
rm -rf "$t"

mkmergeref() {
    local d="$1" main_msg="$2"; shift 2
    (
        fixture_enter_git_init_dir "$d" || exit 1
        git init -q -b main
        git config user.email t@e
        git config user.name t
        git commit -q --allow-empty -m "chore: base"
        git rev-parse HEAD > .base
        git checkout -q -b pr
        local m
        for m in "$@"; do git commit -q --allow-empty -m "$m"; done
        git checkout -q main
        git commit -q --allow-empty -m "$main_msg"
        git checkout -q --detach main
        git merge -q --no-ff -m "Merge pr into main" pr
    )
}
run_cr_mr() {
    local d="$1" base
    base="$(cat "$d/.base")"
    ( cd "$d" && TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=ACME \
        TICKET_ID_TRUSTED_AUTHOR="${TICKET_ID_TRUSTED_AUTHOR:-}" bash "$CR" --merge-ref "$base" 2>&1 )
}

t="$(fixture_mktemp_dir)" || exit 1
mkmergeref "$t" "build(deps): bump the group across 6 directories" "fix(api): ACME-5 pr commit"
out="$(run_cr_mr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "merge-ref: main's post-open commit is not linted -> rc0"; else fail "expected rc0, got $rc: $out"; fi
if grepq "$out" 'build(deps)' -F; then fail "merge-ref: main's commit was named: $out"; else pass "merge-ref: main's commit not named"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkmergeref "$t" "build(deps): bump the group across 6 directories" "fix(api): ACME-5 pr commit"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "control: stale base without --merge-ref -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkmergeref "$t" "fix(x): ACME-6 main commit" "fix(api): ACME-5 good" "broken pr commit no type"
out="$(run_cr_mr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "merge-ref: bad PR commit -> rc1"; else fail "expected rc1, got $rc: $out"; fi
if grepq "$out" 'broken pr commit no type' -F; then pass "merge-ref: names the PR's bad commit"; else fail "no PR subject: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkmergeref "$t" "fix(x): ACME-6 main commit" "broken first pr commit" "fix(api): ACME-5 good"
out="$(run_cr_mr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "merge-ref: first PR commit still linted -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(api): ACME-2 ok" "broken commit no type"
out="$(run_cr_mr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "merge-ref on a non-merge HEAD falls back to the given base -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): external fix without a ticket"
out="$(TICKET_ID_TRUSTED_AUTHOR='Goomal' run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "external login, ticketless conventional commit -> rc0"; else fail "expected rc0, got $rc: $out"; fi
if grepq "$out" 'NOTE.*Goomal'; then pass "external exemption prints a NOTE naming the login"; else fail "no NOTE naming Goomal: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "broken external commit no type"
out="$(TICKET_ID_TRUSTED_AUTHOR='Goomal' run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "external login, non-conventional commit still -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): internal fix without a ticket"
out="$(TICKET_ID_TRUSTED_AUTHOR='yotamleo' run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "yotamleo, ticketless commit -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): unknown author without a ticket"
out="$(TICKET_ID_TRUSTED_AUTHOR='' run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "empty login, ticketless commit -> rc1 (fail-safe)"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): case-variant internal login"
out="$(TICKET_ID_TRUSTED_AUTHOR='YotamLeo' run_cr "$t")"; rc=$?
if [ "$rc" -eq 1 ]; then pass "allowlist match is case-insensitive -> rc1"; else fail "expected rc1, got $rc: $out"; fi
rm -rf "$t"

BADT='Security reviewed: outbound write is one PR comment'
GOODT='Security reviewed: ad-hoc — reason'
t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): ACME-1 first

Platforms tested: linux
$BADT" "fix(x): ACME-1 second

$GOODT"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "trailer replay: a bad line then a good one -> rc0"; else fail "trailer replay: expected rc0, got $rc: $out"; fi
rm -rf "$t"
t="$(fixture_mktemp_dir)" || exit 1
mkrepo "$t" "fix(x): ACME-1 only

$BADT"
out="$(run_cr "$t")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "trailer replay: a range whose only trailer line is bad -> rc0 (never refused here)"; else fail "trailer replay: expected rc0, got $rc: $out"; fi
rm -rf "$t"

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILED"; exit 1; fi
