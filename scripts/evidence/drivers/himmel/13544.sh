#!/usr/bin/env bash
# evidence: The printed advice for dropping a landed worktree first names the ignored files in it and removes it through clean.sh, never with the bare git command (https://git-scm.com).
# verify: fix
# mutate: scripts/doctor/unlanded.mjs::status --short --ignored --untracked-files=all
# not-shown: the other three texts that carry the same advice, which their own check covers, and the removal itself (https://git-scm.com)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
script="$PWD/scripts/unlanded-work.sh"
[ -f "$script" ] || fail "no scripts/unlanded-work.sh at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch folder"

export GIT_AUTHOR_NAME=evidence GIT_AUTHOR_EMAIL=evidence GIT_COMMITTER_NAME=evidence GIT_COMMITTER_EMAIL=evidence
g() { git -C "$w/repo" -c commit.gpgsign=false "$@"; }
git init -q -b main "$w/repo" || fail "cannot make the scratch repo"
printf 'notes.txt\n' > "$w/repo/.gitignore"
save() { g add -- "$1" && g commit -q -m "$2"; }
save .gitignore "chore: start" || fail "cannot commit"
g checkout -q -b feat/landed || fail "cannot make the branch"
printf 'work\n' > "$w/repo/extra.md"
save extra.md "feat: work" || fail "cannot commit on the branch"
g checkout -q main || fail "cannot go back to main"
printf 'work\n' > "$w/repo/extra.md"
save extra.md "feat: the same work, landed" || fail "cannot land it"
g worktree add -q "$w/drop" feat/landed || fail "cannot make the worktree"
printf 'kept nowhere else\n' > "$w/drop/notes.txt"

out="$(cd "$w/repo" && bash "$script" --no-forge --base main 2>&1)" || fail "unlanded-work.sh failed"
advice="$(printf '%s\n' "$out" | sed -n '/Drop commands:/,$p')"
[ -n "$advice" ] || fail "no drop commands were printed"
printf 'printed:\n%s\n' "${advice//"$w"/scratch}"

listing="$(printf '%s\n' "$advice" | sed -n '/^ *git -C .* status --short --ignored --untracked-files=all$/p')"
[ -n "$listing" ] || fail "the advice does not name a way to list the ignored files"
named="$(bash -c "$listing" 2>&1)" || fail "the printed listing failed"
printf 'the printed listing answers:\n%s\n' "$named"
grep -Fxq '!! notes.txt' <<< "$named" || fail "the ignored file in the tree is not named"
case "$advice" in *"scripts/clean.sh --only "*) ;; *) fail "the advice does not name scripts/clean.sh --only" ;; esac
printf '%s\n' "$advice" | grep -q '^ *git worktree remove ' && fail "the advice still prints the bare removal"
printf '%s\n' "$advice" | grep -q '^ *bash scripts/clean.sh ' && fail "a pasted block removes the worktree before the list is read"
echo "EVIDENCE-CLAIM holds"
