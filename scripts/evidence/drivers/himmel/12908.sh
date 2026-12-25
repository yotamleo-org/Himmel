#!/usr/bin/env bash
# evidence: a PR whose file another worker holds is warned with the file name instead of refused and can be written from a separate worktree, while a write to it in the same tree is still refused.
# verify: fix
# mutate: scripts/handover/chief-kit/holds.py::return 'WARN holds: %s is also held by %s (%s, %s)' % (rel, fields[0], fields[1], fields[3])
set -u
# not-shown: no real pull request or worker register; the commit and push hooks (https://git-scm.com/docs/githooks) are not driven.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=$PWD
mkdir -p "${HOME:?}/himmel_tmp" || fail "no scratch root"
T=$(mktemp -d "$HOME/himmel_tmp/ev12908.XXXXXX") || fail "no scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$T"' EXIT
T=$(cd -P "$T" && pwd) || fail "no scratch"

export HOME="$T/home" HOLDS_GH=false GIT_CONFIG_NOSYSTEM=1
unset WRITE_HOLD_OK HIMMEL_HOLD_LABEL
mkdir -p "$HOME" "$T/repo/scripts" "$T/docs" || fail "no fixture"
cd "$T/repo" || fail "no fixture repo"
g() { git -c user.email=evidence -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
g init || fail "no fixture repo"
echo base > scripts/a.sh
g add -A || fail "no base add"
g commit -m base || fail "no base commit"
g update-ref refs/remotes/origin/main HEAD || fail "no base ref"
echo change >> scripts/a.sh
g commit -am change || fail "no change commit"

printf '> **Writes:** scripts/a.sh\n' > "$T/docs/mine.md"
printf '> **Writes:** scripts/a.sh\n' > "$T/docs/other.md"
python3 -I "$src/scripts/handover/chief-kit/holds.py" claim --key ACME-2 --label other --doc "$T/docs/other.md" \
    --repo "$T/repo" --source brief -- scripts/a.sh || fail "the other worker could not take the hold"

echo "1. PR check, the file is held by another worker ."
rc=0
out=$(python3 -I "$src/scripts/handover/chief-kit/holds.py" narrow --check --key ACME-1 --repo "$T/repo" \
    --doc "$T/docs/mine.md" --base main 2> "$T/err") || rc=$?
[ "$rc" -eq 0 ] || fail "the PR check refused (exit $rc): $(head -n 1 "$T/err")"
grep -q '^WARN holds: scripts/a.sh is also held by ACME-2' "$T/err" || fail "no warning naming the file"
echo "$out"
head -n 1 "$T/err"
rc=0
grep -q 'holds_narrow_check gate' "$src/scripts/lanes/worker-pr-open.sh" || rc=$?
[ "$rc" -eq 1 ] || fail "the PR open still gates on the hold, or its script is unreadable (grep exit $rc)"

echo "2. the same held file, written in the same tree ."
rc=0
k=ACME-1
printf '{"tool_input":{"file_path":"%s"},"cwd":"%s"}' "$T/repo/scripts/a.sh" "$T/repo" \
    | HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_DOC="$T/docs/mine.md" HIMMEL_HOLD_KEY="$k" \
        bash "$src/scripts/hooks/check-write-hold.sh" >/dev/null 2> "$T/werr" || rc=$?
[ "$rc" -eq 2 ] || fail "the write was not refused (exit $rc)"
echo "write refused: yes ."

echo "3. the same held file, written from a separate worktree ."
g worktree add -b other-tree "$T/wt" || fail "no worktree"
rc=0
printf '{"tool_input":{"file_path":"%s"},"cwd":"%s"}' "$T/wt/scripts/a.sh" "$T/wt" \
    | HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_DOC="$T/docs/mine.md" HIMMEL_HOLD_KEY="$k" \
        bash "$src/scripts/hooks/check-write-hold.sh" >/dev/null 2> "$T/werr" || rc=$?
[ "$rc" -eq 0 ] || fail "a separate worktree was refused (exit $rc)"
echo "write allowed: yes ."

echo "EVIDENCE-CLAIM holds"
