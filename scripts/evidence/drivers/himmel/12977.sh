#!/usr/bin/env bash
# evidence: the new-comment gate refuses narration that only carries a link and a comment in a SQL file, and still passes a bare link.
# verify: fix
# mutate: scripts/lint/check-new-comments.sh::CODE_RE='
# not-shown: the pre-commit and CI wiring that runs the gate (https://git-scm.com/docs/githooks), and the other file types, which the gate's suite covers
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -n "${TMPDIR:-}" ] || exit 2
work=$(mktemp -d "$TMPDIR/driver.XXXXXX") || exit 2  # prim-ok: a driver runs against the base tree too, without scripts/lib
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/scripts/lint" || exit 2
for f in check-new-comments.sh comment-count.awk ticket-refs.awk ticket-ref-allow.tsv; do
    cp "$repo/scripts/lint/$f" "$work/scripts/lint/" || exit 2
done
: > "$work/scripts/lint/comment-baseline.tsv"
cd "$work" || exit 2
git init -q . && git config user.email t@example.invalid && git config user.name t || exit 2
git add -A && git commit -q -m base || exit 2

judge() {
    printf '%s\n' "$3" "$4" > "$2"
    git add "$2" || exit 2
    out=$(bash scripts/lint/check-new-comments.sh --staged 2>&1)
    rc=$?
    echo "$1: rc=$rc"
    printf '%s\n' "$out" | head -n 3
    git rm -q -f "$2" || exit 2
}

judge "narration that carries a link" n.sh 'echo n' 'echo m  # loop over the rows (https://example.invalid/x)'
[ "$rc" -eq 1 ] || fail "narration with a link passed"
judge "a comment in a SQL file" q.sql 'SELECT 1;' '-- restates the query'
[ "$rc" -eq 1 ] || fail "a SQL comment passed"
judge "a bare link" l.sh 'echo n' '# https://example.invalid/x'
[ "$rc" -eq 0 ] || fail "a bare link was refused"

echo "EVIDENCE-CLAIM holds"
