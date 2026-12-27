#!/usr/bin/env bash
# evidence: With --staged, the uv-lock pre-commit gate skips a commit that stages nothing it reads, and still blocks a commit that deletes a uv.lock.
# billed-exempt: Check 25 evidence driver runs one shell gate on a local git fixture and spends no API calls
# not-shown: The other six gates that gained --staged, the pre-commit config wiring, and the speed of a real commit.
# mutate: scripts/hooks/check-uv-lock.sh:12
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
    bash "$tree/scripts/hooks/check-uv-lock.sh" --staged > out 2>&1 || rc=$?
    echo "   exit code: $rc"
}

echo "the repo has app/pyproject.toml but no app/uv.lock"
printf 'more notes\n' >> notes.txt
git add notes.txt || setup_error
echo "staging only notes.txt:"
gate
[ "$rc" -eq 0 ] || fail "an unrelated commit is still blocked"
git reset -q --hard || setup_error
printf '[project]\n' > app/uv.lock
git add app/uv.lock || setup_error
git commit -qm lock-back || setup_error
rm app/uv.lock || setup_error
git rm -q --cached app/uv.lock || setup_error
echo "staging the deletion of app/uv.lock:"
gate
[ "$rc" -ne 0 ] || fail "deleting uv.lock passes the gate"
echo 'EVIDENCE-CLAIM holds'
