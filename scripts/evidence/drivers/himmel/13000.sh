#!/usr/bin/env bash
# evidence: test-positioning-words.sh passes on the repo's adopter-facing text and names every planted line that calls himmel a harness, a software factory or an SDLC control plane
# not-shown: the CI run that selects the suite, the accuracy of the reworded prose, and macOS
# mutate: scripts/docs/test-positioning-words.sh::PATTERN="himmel harness|harness on top of|software factory|sdlc control plane|himmel as (a|an|the) harness|(^|$W)(himmel|it)($W.{0,40})?${W}is (a|an|the) harness($W|\$)"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
suite=scripts/docs/test-positioning-words.sh
[ -f "$src/$suite" ] || fail "$suite is absent at this commit"

# shellcheck source=../../../lib/prim.sh
. "$src/scripts/lib/prim.sh" || fail "scripts/lib/prim.sh did not load"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

for p in README.md docs site marketplace/plugins scripts/config-ui/public scripts/docs scripts/lib; do
    [ -e "$src/$p" ] || continue
    { mkdir -p "$w/repo/$(dirname "$p")" && cp -R "$src/$p" "$w/repo/$p"; } || fail "copy of $p"
done
{ git -C "$w/repo" init -q && git -C "$w/repo" add -f -A; } || fail "scratch repository"

out="$(bash "$w/repo/$suite" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^test-positioning-words: [0-9]+ passed'
[ "$rc" -eq 0 ] || fail "the suite exited $rc"

echo "EVIDENCE-CLAIM holds"
