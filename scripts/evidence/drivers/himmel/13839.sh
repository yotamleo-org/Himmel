#!/usr/bin/env bash
# evidence: The hint for a branch with commits and no upstream says to set the upstream and no longer names a lane that was dropped.
# verify: fix
# mutate: scripts/lanes/verify-return.mjs::return 'branch has local commits but no upstream
# not-shown: the later checks of a returned branch, which ask GitHub (https://docs.github.com/en/rest)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/lanes/verify-return.mjs"
[ -f "$tool" ] || fail "the command is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/return-13839.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t

git init -q "$tmp/repo" || fail "no repository"
cd "$tmp/repo" || fail "no repository"
git -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m base || fail "no base commit"
git update-ref refs/remotes/origin/main HEAD || fail "no main"
git checkout -q -b work || fail "no branch"
git -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m work || fail "no work commit"

out="$(node "$tool" work --no-ledger 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "exit $rc"
[ "$rc" = 1 ] || fail "a branch without an upstream does not fail the check"
printf '%s\n' "$out" | grep -qF 'set the upstream before verifying again' || fail "the hint does not say to set the upstream"
printf '%s\n' "$out" | grep -qF 'GLM' && fail "the hint still names the dropped lane"
echo "EVIDENCE-CLAIM holds"
