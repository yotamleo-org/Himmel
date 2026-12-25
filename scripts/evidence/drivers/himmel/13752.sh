#!/usr/bin/env bash
# evidence: A new worktree gets a record of who made it, the list shows that owner, and a worktree is still made when the record script is gone.
# verify: fix
# not-shown: the trees T3 Code makes on a real station, a Mac, and a station's own repository; the hook is installed in a made-up repository only, by plain git worktree add (https://git-scm.com/docs/git-worktree)
# mutate: scripts/lib/worktree-owner.sh::ln "$tmp"
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13752.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE T3CODE_THREAD_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID JIRA_PROJECT_KEY
main="$w/main"
mkdir -p "$HOME" "$main/scripts/hooks" "$main/scripts/lib/shims" || fail "no scratch folders"

echo "1. a made-up main checkout with the installer and the record script;"
[ -f "$repo/scripts/lib/worktree-owner.sh" ] || fail "this tree has no script that writes an owner record"
[ -f "$repo/scripts/hooks/install-worktree-owner-hook.sh" ] || fail "this tree has no installer for the owner record"
cp "$repo/scripts/hooks/install-worktree-owner-hook.sh" "$main/scripts/hooks/" || fail "the installer cannot be copied"
cp "$repo/scripts/lib/worktree-owner.sh" "$repo/scripts/lib/git-clean.sh" "$main/scripts/lib/" || fail "the record script cannot be copied"
cp "$repo/scripts/lib/shims/timeout" "$main/scripts/lib/shims/" || fail "the stand-in time limit cannot be copied"
git init -q -b main "$main" || fail "git cannot make the made-up repository"
git -C "$main" config user.email made-up@example.invalid
git -C "$main" config user.name made-up
git -C "$main" add -A || fail "the made-up repository takes no files"
git -C "$main" commit -q -m init || fail "the made-up repository has no first commit"
(cd "$main" && bash scripts/hooks/install-worktree-owner-hook.sh) > "$w/install.out" 2>&1 || fail "the installer stopped"
echo "   the hook is installed;"

echo "2. an agent makes a worktree on a new branch;"
T3CODE_THREAD_ID="made-up-thread" CLAUDE_CODE_SESSION_ID="made-up-session" \
    git -C "$main" worktree add -q -b fix/made-up-work "$w/tree-one" > "$w/add.out" 2>&1 || fail "git made no worktree"
record="$main/.git/worktrees/tree-one/himmel-owner"
[ -s "$record" ] || fail "the new worktree has no owner record"
grep -Fxq 'thread made-up-thread' "$record" || fail "the record lacks the thread"
grep -Fxq 'session claude made-up-session' "$record" || fail "the record lacks the session"
grep -Fxq 'branch fix/made-up-work' "$record" || fail "the record lacks the branch"
[ ! -e "$main/.git/worktrees/tree-one/locked" ] || fail "the hook locked the worktree"
echo "   its record names the thread, the session and the branch;"

echo "3. the list;"
listing="$(bash "$main/scripts/lib/worktree-owner.sh" list "$main" 2> "$w/list.err")" || fail "the list failed"
row="$(grep -F "tree-one" <<< "$listing")"
grep -Fq 'made-up-thread' <<< "$row" || fail "the list does not show the owner"
grep -Fq 'never a reason to remove a tree' "$w/list.err" || fail "the list does not say that a missing owner is no reason to remove"
echo "   it shows the worktree with its owner;"

echo "4. the record script is gone, and a second worktree is made;"
mv "$main/scripts/lib/worktree-owner.sh" "$w/aside.sh" || fail "the record script cannot be moved"
git -C "$main" worktree add -q --detach "$w/tree-two" main > "$w/add2.out" 2>&1 || fail "git made no worktree without the record script"
[ -f "$w/tree-two/scripts/lib/git-clean.sh" ] || fail "the second worktree is not complete"
[ ! -e "$main/.git/worktrees/tree-two/himmel-owner" ] || fail "a record appeared without the script"
grep -Fq 'no owner was written down' "$w/add2.out" || fail "nothing said that no owner was written down"
mv "$w/aside.sh" "$main/scripts/lib/worktree-owner.sh" || fail "the record script cannot be moved back"
listing="$(bash "$main/scripts/lib/worktree-owner.sh" list "$main" 2> /dev/null)" || fail "the second list failed"
row="$(grep -F "tree-two" <<< "$listing")"
grep -Fq 'no record' <<< "$row" || fail "the list does not show the second worktree as without a record"
echo "   it is made, one line says so, and the list shows it without a record;"
echo "EVIDENCE-CLAIM holds"
