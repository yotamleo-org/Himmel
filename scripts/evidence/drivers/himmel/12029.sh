#!/usr/bin/env bash
# evidence: CLAUDE.md lets the two proof lines stand in a commit of the branch, the check that reads them accepts a later commit and refuses a merge commit alone, and CLAUDE.md stays within its size limit.
# mutate: limits/soft.tsv::rule texts the operator approved that day
# not-shown: the push hooks around that check, and whether an agent follows the sentence (https://github.com/yotamleo-org/Himmel)
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-proof-lines.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "1. the rule in CLAUDE.md"
rule="$(tr -d '\140' < "$src/CLAUDE.md" | tr '\n' ' ')"
case "$rule" in
    *"Platforms tested: and Security reviewed: trailers in a commit of the branch, best the first."*) echo "   says: in a commit of the branch, best the first" ;;
    *) fail "CLAUDE.md does not say that any commit of the branch may carry the two lines" ;;
esac

echo "2. a branch whose second commit carries the lines"
git init -q "$w/repo" || fail "no scratch repository"
cd "$w/repo" || fail "no scratch folder"
git config user.name driver || fail "no name"
git config user.email driver@example.invalid || fail "no address"
git config commit.gpgSign false || fail "signing is not off in the scratch repository"
git config core.hooksPath "$w/no-hooks" || fail "hooks are not off in the scratch repository"
git commit -q --allow-empty -m base || fail "no base commit"
base="$(git rev-parse HEAD)" || fail "no base"
echo 'echo one' > a.sh
git add a.sh || fail "the script was not added"
git commit -q -m first || fail "no first commit"
bash "$src/scripts/lib/attest-trailers.sh" range "$base" HEAD > "$w/out"
rc=$?
sed 's/^/   /' "$w/out"
[ "$rc" -eq 1 ] || fail "a branch without the lines is not refused"
lines='Platforms tested: linux
Security reviewed: manual - read the diff'
tree="$(git rev-parse 'HEAD^{tree}')" || fail "no tree"
merge="$(git commit-tree "$tree" -p HEAD -p "$base" -m merge -m "$lines")" || fail "no merge commit"
bash "$src/scripts/lib/attest-trailers.sh" range "$base" "$merge" > "$w/out"
rc=$?
sed 's/^/   /' "$w/out"
[ "$rc" -eq 1 ] || fail "the lines on a merge commit alone are not refused"
echo 'echo two' > a.sh
git commit -q -a -m second -m "$lines" || fail "no second commit"
bash "$src/scripts/lib/attest-trailers.sh" range "$base" HEAD > "$w/out"
rc=$?
sed 's/^/   /' "$w/out"
[ "$rc" -eq 0 ] || fail "the lines in a later commit are not accepted"

echo "3. the size of CLAUDE.md"
bash "$src/scripts/ci/check-claude-md-budget.sh" "$src/CLAUDE.md" > "$w/out" 2>&1
rc=$?
sed 's/^/   /' "$w/out"
[ "$rc" -eq 0 ] || fail "CLAUDE.md is over its size limit, or the limit has no row"
echo "   within the limit"

echo "EVIDENCE-CLAIM holds"
