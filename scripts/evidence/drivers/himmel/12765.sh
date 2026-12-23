#!/usr/bin/env bash
# evidence: quiet-run refuses a suite reached through a dash-named link out of the worktree and keeps ./ on a leading-dash target, and friction counts the usage refusal
# not-shown: a live worker session, the worker permission allowlist, a friction run over real transcripts
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/quiet-run.sh" ] || fail "quiet-run.sh missing from the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12765.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$r/lib" "$r/ci" "$r/home" "$w/outside" || fail "fixture folders"
git init -q "$r" || fail "git init"
cp "$src/scripts/quiet-run.sh" "$r/" || fail "copy of quiet-run.sh"
cp "$src"/scripts/lib/{chokepoint-seam-guard.sh,himmel-tmp.sh,suite-semaphore.sh,proc-tree.sh} "$r/lib/" || fail "copy of the libraries"
cp "$src/scripts/ci/suite-ledger.sh" "$r/ci/" || fail "copy of the ledger library"
printf 'echo ran\n' >"$w/outside/test-x.sh"
ln -s "$w/outside" "$r/-P" || fail "link"

unset HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT
export HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_SUITE_LEDGER="$w/ledger"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
cd "$r" || fail "fixture directory"
bad=""

echo "== '-P' links out of the worktree, HOME is inside it: suite -P/test-x.sh"
out="$(HOME="$r/home" bash quiet-run.sh suite -P/test-x.sh 2>&1)"; rc=$?
printf '%s\n   exit %s\n' "$out" "$rc"
case "$out" in
    *'; run:'*) bad="$bad outside-suite-suggested" ;;
    'ERR quiet-run-usage: '*) ;;
    *) bad="$bad unexpected-refusal" ;;
esac

echo "== suite -- bash ./-foo.test.ts"
out="$(bash quiet-run.sh suite -- bash ./-foo.test.ts 2>&1)"; rc=$?
printf '%s\n   exit %s\n' "$out" "$rc"
case "$out" in
    *'; run: bash scripts/cr/impacted-suites.sh --run ./-foo.test.ts') ;;
    *) bad="$bad dot-slash-dropped" ;;
esac

echo "== friction classifies the missing-suite usage refusal"
line="$(bash quiet-run.sh suite -- bash test-absent.sh 2>&1)"
printf '%s\n' "$line"
cls="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import friction; r = friction.classify(sys.argv[2]); print(r[1] if r else None)' "$src/scripts/eval/friction" "$line" 2>/dev/null)"
if [ "$cls" = suite-label-untracked-path ]; then
    echo "   counted as a suite-label refusal: yes"
else
    echo "   counted as a suite-label refusal: no"
    bad="$bad unclassified"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"
