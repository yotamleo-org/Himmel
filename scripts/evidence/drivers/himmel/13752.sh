#!/usr/bin/env bash
# evidence: A new worktree is still made when another one's record is only half written at that moment: the creator waits for the creation lock instead of being refused. Still held: after the repository's setup script has run, a new worktree gets a record of who made it, the list shows that owner, and a worktree is still made when the record script is gone.
# verify: fix
# not-shown: the same wait before the listing of --resume (its suite row covers it), --room, git fetch, a plain git worktree add beside a creator, live T3 and macOS, package installs and unrelated integrations. The made-up repository runs full setup with stand-ins, then plain git worktree add (https://git-scm.com/docs/git-worktree).
# mutate: scripts/_new-worktree.sh:198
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

echo "1. a made-up main checkout, set up by the repository's own setup script (the install of pre-commit is stood in: it needs the network);"
cp "$repo/scripts/setup.sh" "$repo/scripts/setup-hooks.sh" "$main/scripts/" || fail "the setup script cannot be copied"
cp "$repo/scripts/lib/git-clean.sh" "$main/scripts/lib/" || fail "the git helper cannot be copied"
cp "$repo/scripts/lib/shims/timeout" "$main/scripts/lib/shims/" || fail "the stand-in time limit cannot be copied"
for part in scripts/hooks/install-worktree-owner-hook.sh scripts/lib/worktree-owner.sh; do
    if [ -f "$repo/$part" ]; then cp "$repo/$part" "$main/$part" || fail "$part cannot be copied"; fi
done
mkdir -p "$w/bin" "$main/scripts/setup" "$main/scripts/jira" || fail "no folder for the stand-ins"
for tool in pre-commit npm node bun jq gh python3 shfmt timeout; do
    printf '#!/bin/sh\nexit 0\n' > "$w/bin/$tool" || fail "cannot write $tool"
    chmod +x "$w/bin/$tool" || fail "cannot run $tool"
done
printf 'has_qmd() { return 1; }\nqmd_install_hint() { :; }\n' > "$main/scripts/lib/qmd-bin.sh"
: > "$main/scripts/lib/graphify-bin.sh"
: > "$main/scripts/setup/check-jira-key.sh"
cp "$repo/scripts/setup/ensure-tools.sh" "$main/scripts/setup/" || fail "the tool helper cannot be copied"
git init -q -b main "$main" || fail "git cannot make the made-up repository"
git -C "$main" config user.email ev
git -C "$main" config user.name made-up
git -C "$main" add -A || fail "the made-up repository takes no files"
git -C "$main" commit -q -m init || fail "the made-up repository has no first commit"
(cd "$main" && PATH="$w/bin:$PATH" bash scripts/setup.sh </dev/null) > "$w/setup.out" 2>&1 || fail "the setup script stopped"
echo "   setup has run;"

echo "2. an agent makes a worktree on a new branch;"
T3CODE_THREAD_ID="made-up-thread" CLAUDE_CODE_SESSION_ID="made-up-session" \
    git -C "$main" worktree add -q -b fix/made-up-work "$w/tree-one" > "$w/add.out" 2>&1 || fail "git made no worktree"
record="$main/.git/worktrees/tree-one/himmel-owner"
[ -s "$record" ] || fail "the new worktree has no owner record after setup"
grep -Fxq 'thread made-up-thread' "$record" || fail "the record lacks the thread"
grep -Fxq 'session claude made-up-session' "$record" || fail "the record lacks the session"
grep -Fxq 'branch fix/made-up-work' "$record" || fail "the record lacks the branch"
[ ! -e "$main/.git/worktrees/tree-one/locked" ] || fail "the hook locked the worktree"
echo "   its record names the thread, the session and the branch;"
(cd "$main" && PATH="$w/bin:$PATH" bash scripts/setup-hooks.sh) > "$w/hooks.out" 2>&1 || fail "hook-only setup stopped"
grep -Fq 'worktree owner hook is in place' "$w/hooks.out" || fail "hook-only setup did not recognize the installed hook"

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
echo "5. a second made-up repository, the worktree ceiling on, one tree whose record is half written while the creation lock is held;"
command -v flock >/dev/null 2>&1 || { echo "setup: flock is required" >&2; exit 2; }
repo2="$w/repo2"
mkdir -p "$w/config" || fail "no config folder"
printf '{"policy":{"HIMMEL_WORKTREE_CEILING":100,"workflowGuards":{"worktree_ceiling":true}}}\n' > "$w/config/config.json"
git init -q --bare -b main "$w/origin.git" || fail "git cannot make the second origin"
git clone -q "$w/origin.git" "$repo2" 2>/dev/null || fail "git cannot make the second repository"
git -C "$repo2" config user.email ev
git -C "$repo2" config user.name made-up
git -C "$repo2" commit -q --allow-empty -m init || fail "the second repository has no first commit"
git -C "$repo2" push -q origin HEAD:main || fail "the first commit does not reach the origin"
git -C "$repo2" remote set-head origin main || fail "the second origin has no head"
git -C "$repo2" worktree add -q --detach "$w/half" || fail "git made no worktree to leave half written"
exec 8>"$repo2/.git/himmel-worktree-create.lock"
flock 8 || fail "the creation lock cannot be taken" # prim-ok: the driver runs alone, the descriptor was just opened and nothing else holds it
: > "$repo2/.git/worktrees/half/commondir"
( cd "$repo2" && HIMMEL_CONFIG_DIR="$w/config" bash "$repo/scripts/_new-worktree.sh" fix/second --no-install --no-fetch ) > "$w/second.out" 2>&1 8>&- &
creator=$!
tries=0
while kill -0 "$creator" 2>/dev/null && [ "$tries" -lt 150 ]; do sleep 0.1; tries=$((tries + 1)); done
printf '../..\n' > "$repo2/.git/worktrees/half/commondir"
exec 8>&-
wait "$creator" || { tail -n 3 "$w/second.out"; fail "the creator was refused while a record was half written"; }
[ -d "$repo2/.claude/worktrees/fix+second" ] || fail "the creator made no worktree"
echo "   the creator waited, then made its worktree;"
echo "EVIDENCE-CLAIM holds"
