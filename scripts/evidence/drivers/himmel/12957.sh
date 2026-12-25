#!/usr/bin/env bash
# evidence: A YAML commit hook finds a Python with PyYAML even when the hook runs with the bare GUI PATH that hides pre-commit: the Python named by INSTALL_PYTHON in the git pre-commit hook is chosen, a pre-commit file that is not a script is never run, and no Python with PyYAML fails closed with an install hint.
# not-shown: a real macOS GUI commit with the system Python and the real pre-commit tool venv, which need the operator's Mac
# mutate: scripts/lib/precommit-python.sh::py="${line%\"}"; py="${py#\"}"; py="${py%\'}"; py="${py#\'}"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/test-precommit-python.sh ] || fail "no resolver suite at this ref"

. scripts/lib/himmel-tmp.sh || fail "no himmel-tmp.sh"
himmel_tmp_root >/dev/null || export HIMMEL_TMP_ROOT="$PWD/.evidence-tmp"

echo "1. bash scripts/lib/test-precommit-python.sh"
out="$(bash scripts/lib/test-precommit-python.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(==|  FAIL|precommit-python:)' | sed 's#[^ ]*precommit-python-test\.[A-Za-z0-9]*#<tmp>#g'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the resolver suite failed"
grep -q ' passed, 0 failed$' <<<"$out" || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
