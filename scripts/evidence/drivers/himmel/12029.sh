#!/usr/bin/env bash
# evidence: the check that reads the two proof lines refuses a branch without them, refuses them on a merge commit alone, and accepts them in a later commit.
# mutate: scripts/lib/attest-trailers.sh::msgs=$(git log --no-merges
# not-shown: the workflow step around that check (https://github.com/yotamleo-org/Himmel)
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-proof-lines.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "a branch whose second commit carries the lines"
git init -q "$w/repo" || fail "no scratch repository"
cd "$w/repo" || fail "no scratch folder"
git config user.name fixture || fail "no name"
git config user.email fixture || fail "no address"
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

echo "EVIDENCE-CLAIM holds"
