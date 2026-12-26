#!/usr/bin/env bash
# evidence: The removed-features check starts few searches for eight helpers and four wiring files, and still names a wired helper.
# verify: fix
# mutate: scripts/ci/check-removal-ratchets.sh::hits="$(grep -lF
# not-shown: the check started by the pre-commit framework on a real commit (https://pre-commit.com/)
set -uo pipefail
umask 077
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
check="$root/scripts/ci/check-removal-ratchets.sh"
[ -f "$check" ] || fail "no repo root"

if [ ! -e "$root/.git" ]; then
    git -C "$root" init -q || fail "cannot make the tree a repository"
    git -C "$root" add -A || fail "cannot index the tree"
fi

tmp=$(mktemp -d "${TMPDIR:?}/h13809.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the recorder sandbox
trap 'rm -rf "$tmp"' EXIT
r="$tmp/repo"
mkdir -p "$tmp/shim" "$r/.github/workflows" "$r/scripts/ci" "$r/scripts/one-shot"
printf '#!/bin/sh\necho x >> "%s"\nexec "%s" "$@"\n' "$tmp/greps" "$(command -v grep)" > "$tmp/shim/grep"
chmod +x "$tmp/shim/grep"

git -C "$r" init -q || fail "git init"
: > "$r/scripts/ci/suite-tiers.tsv"
for f in .pre-commit-config.yaml .github/workflows/a.yml .github/workflows/b.yml .github/workflows/c.yml; do
    echo "steps: none" > "$r/$f"
done
for i in 1 2 3 4 5 6 7 8; do echo "# helper $i" > "$r/scripts/one-shot/helper-$i.sh"; done
echo "run: bash scripts/one-shot/helper-3.sh" >> "$r/.github/workflows/b.yml"
git -C "$r" add -f . || fail "git add"

: > "$tmp/greps"
out=$(PATH="$tmp/shim:$PATH" bash "$check" --root "$r" 2>&1); rc=$?
runs=$(wc -l < "$tmp/greps" | tr -d ' ')
echo "helpers=8 wiring-files=4 grep-runs=$runs exit=$rc"
[ "$rc" -eq 1 ] || fail "wired helper not reported (exit $rc)"
[ "$out" = "FAIL one-shot helper wired in .github/workflows/b.yml: scripts/one-shot/helper-3.sh" ] || fail "wrong report: $out"
[ "$runs" -ge 1 ] && [ "$runs" -le 16 ] || fail "$runs grep runs"

for suite in scripts/lint/test-check-skillspector-source.sh scripts/ci/test-check-removal-ratchets.sh; do
    bash "$root/$suite" >/dev/null 2>&1; rc=$?
    printf '== %s rc=%s\n' "$suite" "$rc"
    [ "$rc" -eq 0 ] || fail "a suite failed: $suite"
done

echo "EVIDENCE-CLAIM holds"
