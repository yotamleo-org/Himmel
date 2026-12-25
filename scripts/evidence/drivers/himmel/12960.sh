#!/usr/bin/env bash
# evidence: A new prose comment staged in a YAML file is refused by the new-comment gate, while a SHA-pinned action's trailing version tag still passes, and the ShellCheck step in ci.yml carries no prose comment above its env block.
# not-shown: the CI run of the gate on a real PR, and macOS
# mutate: scripts/lint/check-new-comments.sh::CODE_RE='\.(sh|bash|zsh|ps1|psm1|py|js|mjs|cjs|ts|tsx|mts|cts|yml|yaml)$'
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lint/check-new-comments.sh ] || fail "no comment gate at this ref"
repo="$(pwd)"
w="$(mktemp -d "${HOME:?}/ev-12960.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

mkdir -p "$w/scripts/lint" "$w/scripts/lib" "$w/.github" || fail "fixture folders"
cp "$repo/scripts/lib/staged-net-diff.sh" "$w/scripts/lib/" || fail "fixture lib"
cp "$repo/scripts/lint/check-new-comments.sh" "$repo/scripts/lint/comment-count.awk" "$repo/scripts/lint/ticket-refs.awk" "$repo/scripts/lint/ticket-ref-allow.tsv" "$w/scripts/lint/" || fail "fixture gate"
: >"$w/scripts/lint/comment-baseline.tsv"
printf 'name: x\non: push\n' >"$w/.github/a.yml"
{ git -C "$w" init -q -b main && git -C "$w" add -A && git -C "$w" commit -q -m base; } || fail "fixture repo"

stage_gate() {
    git -C "$w" add -A
    out="$(cd "$w" && bash scripts/lint/check-new-comments.sh --staged 2>&1)"
    rc=$?
}

printf '# restates the line below\njobs: {}\n' >>"$w/.github/a.yml"
stage_gate
echo "1. new prose comment in a .yml -> exit $rc (want 1)"
[ "$rc" -eq 1 ] || fail "a new prose comment in a YAML file was not refused: $out"
git -C "$w" restore --staged --worktree . || fail "fixture restore"

sha=0123456789abcdef0123456789abcdef01234567
printf 'jobs:\n  b:\n    steps:\n      - uses: actions/checkout@%s # v4.2.2\n' "$sha" >>"$w/.github/a.yml"
stage_gate
echo "2. SHA-pin version tag -> exit $rc (want 0)"
[ "$rc" -eq 0 ] || fail "a pinned action line was refused: $out"

prose='fast touched-only|PREPUBLISH_SHELLCHECK_SCOPE=touched\) still meets|refuses the touched scope under'
echo "3. ci.yml prose comments absent"
[ -f .github/workflows/ci.yml ] || fail "ci.yml missing"
grep -Eq "$prose" .github/workflows/ci.yml
case $? in
    0) fail "ci.yml still carries the three prose comments" ;;
    1) ;;
    *) fail "grep could not read ci.yml" ;;
esac
echo "EVIDENCE-CLAIM holds"
