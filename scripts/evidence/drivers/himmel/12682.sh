#!/usr/bin/env bash
# evidence: after the narrowing the plan keeps untouched CI-eligible suites on CI while the base routes them to LOCAL-FAST; the changed suite still runs locally.
# not-shown: a real push, and the station-wide slot cap (covered by the FLS cases in test-impacted-suites.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${HOME:?}/ev-12682.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
unset HIMMEL_FAST_LOCAL_CLOSURE HIMMEL_SUITES_LOCAL
repo="$w/repo"
mkdir -p "$repo/scripts/ci" "$repo/scripts/cr" "$repo/scripts/handover" "$repo/scripts/lib" || fail "fixture folders"
head_is="$PWD/scripts/cr/impacted-suites.sh"
base_is="$w/base-impacted-suites.sh"
git show origin/main:scripts/cr/impacted-suites.sh >"$base_is" 2>/dev/null || fail "no origin/main copy of impacted-suites.sh to act as the base"
grep -q HIMMEL_FAST_LOCAL_CLOSURE "$head_is" || fail "the head impacted-suites.sh lacks the narrowing"
cp scripts/ci/impacted-selection.sh "$repo/scripts/ci/" || fail "fixture selector"
cp -R scripts/lib/. "$repo/scripts/lib/" || fail "fixture libraries"
cp scripts/cr/anchor-handoff.sh "$repo/scripts/cr/" || fail "fixture anchor"
cp "$head_is" "$repo/scripts/cr/impacted-suites.sh" || fail "fixture head copy"
mkdir -p "$w/b" || fail "fixture base folder"
cp scripts/cr/anchor-handoff.sh "$w/b/" || fail "fixture base anchor"
mv "$base_is" "$w/b/impacted-suites.sh" || fail "fixture base copy"
base_is="$w/b/impacted-suites.sh"
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail "fixture coverage"
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail "fixture runner"
printf '^fixture-trust/' >"$repo/scripts/ci/ci-trust-paths.txt"
: >"$repo/scripts/ci/tree-invariant-suites.txt"
: >"$repo/scripts/ci/suite-tiers.tsv"
printf 'before\n' >"$repo/scripts/lib/fx-lib.sh"
for s in other1 other2 other3 changed; do printf 'bash scripts/lib/fx-lib.sh\n' >"$repo/scripts/test-fx-$s.sh"; done
for s in other1 other2 other3 changed; do printf 'scripts/test-fx-%s.sh\t3\n' "$s"; done >"$repo/scripts/ci/suite-durations.tsv"
{ git init -q -b main "$repo" && git -C "$repo" add -A && git -C "$repo" commit -q -m base; } || fail "fixture repo"
base="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" update-ref refs/remotes/origin/main "$base"
printf 'after\n' >>"$repo/scripts/lib/fx-lib.sh"
printf 'exit 0\n' >>"$repo/scripts/test-fx-changed.sh"
{ git -C "$repo" commit -q -am change; } || fail "fixture change"

plan() { (cd "$repo" && bash "$1" --plan "$base..HEAD" 2>&1); }
echo "base plan"
plan "$base_is" | sed 's/^/> /' >"$w/base.txt"; cat "$w/base.txt"
echo "head plan"
plan "$head_is" | sed 's/^/> /' >"$w/head.txt"; cat "$w/head.txt"

bad=""
[ "$(grep -c '^> LOCAL-FAST scripts/test-fx-other' "$w/base.txt")" -eq 3 ] || bad="$bad [base does not route the untouched suites LOCAL-FAST]"
[ "$(grep -c '^> CI scripts/test-fx-other' "$w/head.txt")" -eq 3 ] || bad="$bad [head does not route the untouched suites to CI]"
grep -q '^> LOCAL-FAST' "$w/head.txt" && bad="$bad [head still has a LOCAL-FAST row]"
grep -q '^> LOCAL scripts/test-fx-changed.sh (changed' "$w/head.txt" || bad="$bad [head dropped the changed suite from LOCAL]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
