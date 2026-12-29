#!/usr/bin/env bash
# evidence: The staged uv-lock gate skips notes, still blocks a deleted uv.lock, and leaves CI to reject a file falsely named .gz.
# verify: fix
# not-shown: The other six gates that gained --staged, the pre-commit config wiring, and the speed of a real commit.
# mutate: scripts/hooks/check-uv-lock.sh::git diff --cached --quiet --no-renames
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'uv-lock fixture setup failed' >&2; exit 2; }

tree=$(pwd -P)
[ -f "$tree/scripts/hooks/check-uv-lock.sh" ] || setup_error
[ -n "${TMPDIR:-}" ] || setup_error
repo=$(mktemp -d "$TMPDIR/uv-lock-staged.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$repo"' EXIT
cd "$repo" || setup_error
export HOME="$repo"
unset XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1
git init -qb main || setup_error
git config user.email evidence || setup_error
git config user.name evidence || setup_error
mkdir app || setup_error
printf '[project]\n' > app/pyproject.toml || setup_error
printf 'lock\n' > app/uv.lock || setup_error
printf 'notes\n' > notes.txt || setup_error
git add -A || setup_error
git commit -qm base || setup_error
rm app/uv.lock || setup_error
git rm -q --cached app/uv.lock || setup_error
git commit -qm drop-lock || setup_error

gate() {
    rc=0
    if [ -f "$tree/scripts/hooks/precommit-staged-gate.sh" ]; then
        bash "$tree/scripts/hooks/precommit-staged-gate.sh" bash "$tree/scripts/hooks/check-uv-lock.sh" --staged -- "$@" > out 2>&1 || rc=$?
    else
        bash "$tree/scripts/hooks/check-uv-lock.sh" --staged > out 2>&1 || rc=$?
    fi
    echo "   exit code: $rc"
}

echo "the repo has app/pyproject.toml but no app/uv.lock"
printf 'more notes\n' >> notes.txt
git add notes.txt || setup_error
echo "staging only notes.txt:"
gate notes.txt
[ "$rc" -eq 0 ] || fail "an unrelated commit is still blocked"
cp notes.txt notes.gz || setup_error
git add notes.gz || setup_error
gate notes.txt notes.gz
[ "$rc" -eq 0 ] || fail "a packed file triggered the lock check"
rc=0
python3 -I "$tree/scripts/ci/check-packed-files.py" > out 2>&1 || rc=$?
[ "$rc" -eq 1 ] || fail "CI accepted a false gz name"
grep -Fq "REFUSED 'notes.gz': its name says gz" out || fail "CI did not identify notes.gz"
echo "CI refused notes.gz"
git reset -q --hard || setup_error
printf '[project]\n' > app/uv.lock
git add app/uv.lock || setup_error
git commit -qm lock-back || setup_error
rm app/uv.lock || setup_error
git rm -q --cached app/uv.lock || setup_error
echo "staging the deletion of app/uv.lock:"
gate
[ "$rc" -eq 1 ] || fail "expected a missing lock failure"
grep -Fq 'app/pyproject.toml has no sibling uv.lock.' out || fail "missing lock was not diagnosed"
echo 'EVIDENCE-CLAIM holds'
