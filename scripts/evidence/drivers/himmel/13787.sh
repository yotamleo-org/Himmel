#!/usr/bin/env bash
# evidence: CI's two secret scans and the commit check open gz files with one archive depth, and CI runs a check that passes this tree and a gz with plain text inside, and refuses a zip and a text under a gz name
# verify: fix
# mutate: scripts/ci/check-packed-files.py::refused += 1
set -u
# not-shown: the scanner opening a gz file, which needs the pinned https://github.com/gitleaks/gitleaks release and runs in scripts/ci/test-check-packed-files.sh

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo=$PWD
check="$repo/scripts/ci/check-packed-files.py"
w=$(mktemp -d "${TMPDIR:-$HOME}/evidence-13787.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "1. the depth of the two CI scans and of the commit check"
scans=$(grep -E '^ *([^ ]*/)?gitleaks dir ' .github/workflows/ci.yml | sed -n 's/.*--max-archive-depth=\([0-9]*\)$/\1/p' | tr '\n' ' ')
hook=$(sed -n '/^ *- id: gitleaks$/{n;s/^ *args: \[--max-archive-depth=\([0-9]*\)\]$/\1/p;}' .pre-commit-config.yaml)
echo "   CI scans: ${scans:-none}, commit check: ${hook:-none}"
[ -n "$hook" ] && [ "$scans" = "$hook $hook " ] || fail "the scans carry no common depth"

echo "2. the check is in CI"
grep -qE '^ *run: python3 -I scripts/ci/check-packed-files\.py$' .github/workflows/ci.yml || fail "CI does not run the check"

echo "3. this tree passes"
if [ -e .git ]; then
  python3 -I "$check" || fail "a file of this tree is refused"
else
  git init -q --bare "$w/tree.git" || fail "no scratch repository"
  git --git-dir="$w/tree.git" --work-tree="$repo" add -Af . || fail "this tree cannot be listed"
  GIT_DIR="$w/tree.git" GIT_WORK_TREE="$repo" python3 -I "$check" || fail "a file of this tree is refused"
fi

echo "4. a gz with plain text passes, a zip and a text under a gz name do not"
git init -q "$w/r" || fail "no scratch repository"
echo "plain words" | gzip -n > "$w/r/good.gz"
git -C "$w/r" add good.gz || fail "no fixture"
(cd "$w/r" && python3 -I "$check") || fail "a gz with plain text is refused"
echo "plain words" > "$w/r/notes.gz"
python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "w").writestr("a.txt", "plain words")' "$w/r/data.zip" || fail "no fixture"
git -C "$w/r" add notes.gz data.zip || fail "no fixture"
out=$(cd "$w/r" && python3 -I "$check"); rc=$?
echo "$out"
[ "$rc" = 1 ] || fail "the two files give rc $rc"
case "$out" in *"REFUSED 'notes.gz': its name says gz, its contents are not"*) ;; *) fail "a text under a gz name is not refused" ;; esac
case "$out" in *"REFUSED 'data.zip': its name says zip, only gz is accepted"*) ;; *) fail "a zip is not refused" ;; esac

echo "EVIDENCE-CLAIM holds"
