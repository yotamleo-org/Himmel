#!/usr/bin/env bash
# evidence: an owed row closed with --merged is refused for a commit that is not on origin/main, and closes with one that is.
# verify: feature
# mutate: scripts/handover/chief-kit/owe.sh::merge-base --is-ancestor "$id"
# not-shown: a merge on GitHub; a scratch repository stands in for origin/main (https://git-scm.com/docs/git-merge-base)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=$PWD/scripts
command -v jq >/dev/null 2>&1 || fail "no jq"
sandbox=$(mktemp -d "${TMPDIR:?}/owe-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

kit=$sandbox/tree/scripts/handover/chief-kit
mkdir -p "$kit" "$sandbox/bucket"
ln -s "$src/lib" "$sandbox/tree/scripts/lib"
cp "$src/handover/chief-kit/owe.sh" "$src/handover/chief-kit/proof_wake.py" "$kit/" || fail "no owe.sh at this ref"
g() { git -C "$sandbox/tree" -c user.name=t -c user.email=t -c commit.gpgsign=false "$@"; }
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
g init -q . || fail "no scratch repository"
g commit -q --allow-empty -m merged || fail "no first commit"
g commit -q --allow-empty -m local || fail "no second commit"
on=$(g rev-parse HEAD~1)
off=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main "$on"
bash "$kit/owe.sh" add --bucket "$sandbox/bucket" --chief Z --kind step --text 'merge it' >/dev/null || fail "no owed row"

echo "1. close with --merged and a commit that is only local"
bash "$kit/owe.sh" close --bucket "$sandbox/bucket" --id o1 --key "$off" --merged
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "the local commit was not refused"

echo "2. close with --merged and a commit on origin/main"
bash "$kit/owe.sh" close --bucket "$sandbox/bucket" --id o1 --key "$on" --merged
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the commit on origin/main did not close the row"

echo "EVIDENCE-CLAIM holds"
