#!/usr/bin/env bash
# Promise: a new worktree is always made, its owner is written down once, and a post-checkout hook that is already there is never changed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"

PASS=0
FAIL=0
pass() { printf 'ok - %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL - %s\n' "$1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: want [$2] got [$3]"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: [$3] is not in [$2]" ;; esac; }
holds() { local name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh"
# shellcheck source=scripts/lib/portable-timeout.sh
. "$HERE/portable-timeout.sh"
TMP="$(himmel_tmp_mkdir test-wto)" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
cleanup() {
    chmod -R u+w "$TMP" 2>/dev/null
    rm -rf "$TMP"
}
trap cleanup EXIT

export HOME="$TMP/home"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE T3CODE_THREAD_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID JIRA_PROJECT_KEY HIMMEL_CONFIG_DIR HIMMEL_WORKTREE_CEILING FORGE GH_CMD
mkdir -p "$HOME" "$TMP/trees"
NULL=0000000000000000000000000000000000000000

new_repo() {
    git init -q -b main "$1" || exit 1
    git -C "$1" config user.email t@t.invalid
    git -C "$1" config user.name t
    printf 'x\n' >"$1/tracked.txt"
    mkdir -p "$1/scripts/hooks" "$1/scripts/lib/shims"
    cp "$ROOT/scripts/hooks/install-worktree-owner-hook.sh" "$1/scripts/hooks/"
    cp "$HERE/git-clean.sh" "$1/scripts/lib/"
    if [ "${2:-}" != without-the-record-script ]; then
        cp "$HERE/worktree-owner.sh" "$1/scripts/lib/"
        cp "$HERE/shims/timeout" "$1/scripts/lib/shims/"
    fi
    git -C "$1" add -A
    git -C "$1" commit -q -m init
}
install_in() { (cd "$1" && bash "$1/scripts/hooks/install-worktree-owner-hook.sh" >"$TMP/out" 2>"$TMP/err"); }
same_file() {
    local inode sum
    inode=$(ls -i "$1")
    inode=${inode#"${inode%%[! ]*}"}
    sum=$(cksum "$1")
    printf '%s %s' "${inode%% *}" "${sum% *}"
}
plain_and_runnable() { [ -f "$1" ] && [ ! -L "$1" ] && [ -x "$1" ]; }
admin_of() { git -C "$1" rev-parse --absolute-git-dir; }
record_of() { cat "$(admin_of "$1")/himmel-owner" 2>/dev/null; }
add() { timeout 60 git -C "$FIXTURE_REPO" worktree add -q "$@" >"$TMP/out" 2>"$TMP/err"; }

SETUP_REPO="$TMP/setup-repo"
new_repo "$SETUP_REPO"
mkdir -p "$TMP/bin" "$SETUP_REPO/scripts/setup" "$SETUP_REPO/scripts/jira"
cp "$ROOT/scripts/setup.sh" "$SETUP_REPO/scripts/"
cp "$ROOT/scripts/setup/ensure-tools.sh" "$SETUP_REPO/scripts/setup/"
for tool in pre-commit npm node bun jq gh python3 shfmt; do
    printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/$tool"
    chmod +x "$TMP/bin/$tool"
done
printf 'has_qmd() { return 1; }\nqmd_install_hint() { :; }\n' >"$SETUP_REPO/scripts/lib/qmd-bin.sh"
: >"$SETUP_REPO/scripts/lib/graphify-bin.sh"
: >"$SETUP_REPO/scripts/setup/check-jira-key.sh"
run_setup() { (cd "$SETUP_REPO" && PATH="$TMP/bin:$PATH" bash scripts/setup.sh </dev/null >"$TMP/setup.log" 2>&1); }
run_setup; check "full setup finishes" 0 $?
T3CODE_THREAD_ID=setup-thread git -C "$SETUP_REPO" worktree add -q --detach "$TMP/trees/setup" main
has "full setup records the creator on checkout" "$(record_of "$TMP/trees/setup")" "thread setup-thread"
printf '#!/bin/sh\nexit 0\n' >"$SETUP_REPO/.git/hooks/post-checkout"
custom=$(same_file "$SETUP_REPO/.git/hooks/post-checkout")
run_setup; check "full setup continues with an existing hook" 0 $?
check "full setup preserves an existing hook" "$custom" "$(same_file "$SETUP_REPO/.git/hooks/post-checkout")"
has "full setup reports the missing owner hook" "$(cat "$TMP/setup.log")" "worktree owner hook not installed"

FIXTURE_REPO="$TMP/repo"
new_repo "$FIXTURE_REPO"
INSTALL="$FIXTURE_REPO/scripts/hooks/install-worktree-owner-hook.sh"
LIB="$FIXTURE_REPO/scripts/lib/worktree-owner.sh"
HOOK="$FIXTURE_REPO/.git/hooks/post-checkout"
HEAD_AT=$(git -C "$FIXTURE_REPO" rev-parse main)

install_in "$FIXTURE_REPO"; check "the installer succeeds" 0 $?
holds "the hook is a plain file that can run" plain_and_runnable "$HOOK"
holds "the hook names the primary checkout's copy of the record script" grep -Fxq "target='$LIB'" "$HOOK"
check "the installer writes nothing into git config" "" "$(git -C "$FIXTURE_REPO" config --local --get-regexp '^himmel-worktree-owner' 2>/dev/null)"
first=$(same_file "$HOOK")
install_in "$FIXTURE_REPO"; check "a second install succeeds" 0 $?
check "a second install leaves the very same file" "$first" "$(same_file "$HOOK")"
check "the installer leaves no other file in the hooks folder" "post-checkout" "$(find "$FIXTURE_REPO/.git/hooks" -type f ! -name '*.sample' | sed 's|.*/||')"

git -C "$FIXTURE_REPO" worktree add -q --detach "$TMP/trees/installer-copy" main
(cd "$TMP/trees/installer-copy" && bash "$TMP/trees/installer-copy/scripts/hooks/install-worktree-owner-hook.sh" >"$TMP/out" 2>"$TMP/err")
check "the installer run from a linked worktree's copy succeeds" 0 $?
check "and it names the primary checkout's script too: the hook is the very same file" "$first" "$(same_file "$HOOK")"

stops_and_keeps() {
    local name=$1 repo=$2 before
    before=$(same_file "$repo/.git/hooks/post-checkout")
    install_in "$repo"
    check "$name: the installer stops" 2 $?
    check "$name: the hook stays the very same file" "$before" "$(same_file "$repo/.git/hooks/post-checkout")"
}
OTHER="$TMP/other"
new_repo "$OTHER"
(cd "$OTHER" && bash "$INSTALL" >"$TMP/out" 2>"$TMP/err"); check "the installer of one repository, run in another that has no hook: it stops" 2 $?
holds "the installer of one repository writes no hook into another" test ! -e "$OTHER/.git/hooks/post-checkout"
mkdir -p "$OTHER/.git/hooks"
printf '#!/bin/sh\necho foreign\n' >"$OTHER/.git/hooks/post-checkout"
chmod +x "$OTHER/.git/hooks/post-checkout"
stops_and_keeps "another tool's hook" "$OTHER"
rm -f "$OTHER/.git/hooks/post-checkout"
install_in "$OTHER"; check "the other repository's own installer succeeds" 0 $?
printf 'echo added by its owner\n' >>"$OTHER/.git/hooks/post-checkout"
stops_and_keeps "our hook with a line somebody added" "$OTHER"
holds "the added line is still there" grep -Fxq 'echo added by its owner' "$OTHER/.git/hooks/post-checkout"
rm -f "$OTHER/.git/hooks/post-checkout"
ln -s "$TMP/nowhere" "$OTHER/.git/hooks/post-checkout"
install_in "$OTHER"; check "a link that leads nowhere: the installer stops" 2 $?
holds "a link that leads nowhere stays a link" test -L "$OTHER/.git/hooks/post-checkout"
holds "nothing was written through the link" test ! -e "$TMP/nowhere"
rm -f "$OTHER/.git/hooks/post-checkout"
for elsewhere in "$TMP/shared-hooks" hooks-in-the-tree "$OTHER/.git/hooks"; do
    git -C "$OTHER" config core.hooksPath "$elsewhere"
    install_in "$OTHER"; check "a hooks path set to $elsewhere: the installer stops" 2 $?
    holds "a hooks path set to $elsewhere: no hook is written there" test ! -e "$elsewhere/post-checkout"
    holds "a hooks path set to $elsewhere: no hook is written under that name in the tree" test ! -e "$OTHER/$elsewhere/post-checkout"
    holds "a hooks path set to $elsewhere: no hook is written in the repository's own folder" test ! -e "$OTHER/.git/hooks/post-checkout"
done
git -C "$OTHER" config --unset core.hooksPath
mkdir -p "$TMP/linked-hooks"
rm -rf "$OTHER/.git/hooks"
ln -s "$TMP/linked-hooks" "$OTHER/.git/hooks"
install_in "$OTHER"; check "a hooks folder that is a link to another folder: the installer stops" 2 $?
check "a hooks folder that is a link to another folder: nothing is written there" "" "$(ls -A "$TMP/linked-hooks")"
rm -f "$OTHER/.git/hooks"
SEPARATE="$TMP/separate"
git init -q -b main --separate-git-dir "$TMP/separate-git" "$SEPARATE" || exit 1
new_repo "$SEPARATE"
install_in "$SEPARATE"; check "git's folder kept apart from the checkout, so no main checkout is known: the installer stops" 2 $?
holds "git's folder kept apart from the checkout: no hook is written" test ! -e "$TMP/separate-git/hooks/post-checkout"
BARE="$TMP/primary-without"
new_repo "$BARE" without-the-record-script
(cd "$BARE" && bash "$BARE/scripts/hooks/install-worktree-owner-hook.sh" >"$TMP/out" 2>"$TMP/err")
check "a primary checkout without the record script: the installer stops" 2 $?
holds "a primary checkout without the record script: no hook is written" test ! -e "$BARE/.git/hooks/post-checkout"

record_is() {
    local name=$1 tree=$2 r
    r=$(record_of "$tree")
    case "$(printf '%s\n' "$r" | sed -n 1p)" in
        "made 20"[0-9][0-9]-[01][0-9]-[0-3][0-9]T[0-2][0-9]:[0-5][0-9]:[0-6][0-9]Z) pass "$name: the record has its time" ;;
        *) fail "$name: the record's time: [$r]" ;;
    esac
    check "$name: the rest of the record" "$(printf 'path %s\nbranch %s\ncommit %s\nthread %s\nsession %s\nticket %s' "$tree" "$3" "$HEAD_AT" "$4" "$5" "$6")" "$(printf '%s\n' "$r" | sed 1d)"
    check "$name: the hook says nothing" "" "$(cat "$TMP/err")"
    check "$name: the tree stays clean" "" "$(git -C "$tree" status --porcelain)"
    check "$name: the record is the only file the hook leaves" "himmel-owner" "$(cd "$(admin_of "$tree")" && printf '%s\n' himmel-owner*)"
}

T3ID='thread:delegated-task:command%3Amcp%3A7-a_b.c'
OWN_BRANCH="fix/himmel-$$-a"
OWN_TICKET="HIMMEL-$$"
T3CODE_THREAD_ID=$T3ID CLAUDE_CODE_SESSION_ID=sess-1 add -b "$OWN_BRANCH" "$TMP/trees/a"; check "a tree on a new branch is made" 0 $?
record_is "new branch, T3 thread, Claude session" "$TMP/trees/a" "$OWN_BRANCH" "$T3ID" "claude sess-1" "$OWN_TICKET"
holds "the hook sets no lock" test ! -e "$(admin_of "$TMP/trees/a")/locked"
git -C "$FIXTURE_REPO" branch chore/tidy
CODEX_THREAD_ID=cx-9 add "$TMP/trees/b" chore/tidy; check "a tree on an existing branch is made" 0 $?
record_is "existing branch, Codex session" "$TMP/trees/b" chore/tidy unknown "codex cx-9" unknown
add --detach "$TMP/trees/with space" main; check "a tree on no branch, in a folder with a space, is made" 0 $?
record_is "no branch, nobody named" "$TMP/trees/with space" detached unknown unknown unknown
T3CODE_THREAD_ID='bad id; rm' CLAUDE_CODE_SESSION_ID='two words' add --detach "$TMP/trees/odd-ids" main
record_is "ids with other characters are not written down" "$TMP/trees/odd-ids" detached unknown "claude unknown" unknown
JIRA_PROJECT_KEY=ABC add -b feat/abc-12-thing "$TMP/trees/key"
record_is "the ticket of another project" "$TMP/trees/key" feat/abc-12-thing unknown unknown ABC-12
add -b fix/trial-2 "$TMP/trees/no-ticket"
record_is "a number that is no ticket" "$TMP/trees/no-ticket" fix/trial-2 unknown unknown unknown
git -C "$FIXTURE_REPO" tag fix/tagged
add -b fix/tagged "$TMP/trees/tagged"; check "a tree on a branch that shares its name with a tag is made" 0 $?
has "a branch that shares its name with a tag is written down by its own name" "$(record_of "$TMP/trees/tagged")" "branch fix/tagged"

timeout 60 git -C "$FIXTURE_REPO" -c checkout.workers=0 worktree add -q --lock --reason t3-create-1f0e -b fix/t3-made -- "$TMP/trees/t3" >"$TMP/out" 2>"$TMP/err"
check "T3's way, under T3's own lock: the tree is made" 0 $?
record_is "T3's way" "$TMP/trees/t3" fix/t3-made unknown unknown unknown
check "T3's own lock is left word for word" "t3-create-1f0e" "$(cat "$(admin_of "$TMP/trees/t3")/locked")"
git -C "$FIXTURE_REPO" worktree unlock -- "$TMP/trees/t3"; check "T3 can take its lock off" 0 $?
git -C "$FIXTURE_REPO" worktree remove -- "$TMP/trees/t3"; check "T3 can remove its tree without force" 0 $?

add --no-checkout --detach "$TMP/trees/fast" main
holds "a tree made without a checkout has no record" test ! -e "$(admin_of "$TMP/trees/fast")/himmel-owner"
(cd "$TMP/trees/fast" && /bin/sh "$HOOK" "$NULL" "$HEAD_AT" 1 2>"$TMP/err"); check "the hook run later, as T3 does after its fast copy, succeeds" 0 $?
has "the hook run later writes the record" "$(record_of "$TMP/trees/fast")" "branch detached"

before=$(same_file "$(admin_of "$TMP/trees/a")/himmel-owner")
git -C "$TMP/trees/a" checkout -q -b later; git -C "$TMP/trees/a" checkout -q --detach main
(cd "$TMP/trees/a" && CLAUDE_CODE_SESSION_ID=somebody-else bash "$LIB" record "$NULL" "$HEAD_AT" 1); check "a second run of the record script succeeds" 0 $?
check "later checkouts and a second run leave the very same record" "$before" "$(same_file "$(admin_of "$TMP/trees/a")/himmel-owner")"
(cd "$TMP/trees/a" && env -i PATH=/nonexistent /bin/sh "$HOOK" "$HEAD_AT" "$HEAD_AT" 1); check "for an ordinary checkout the hook ends before it starts any program" 0 $?
(cd "$FIXTURE_REPO" && bash "$LIB" record "$NULL" "$HEAD_AT" 1); check "in the main checkout the record script succeeds" 0 $?
holds "the main checkout gets no record" test ! -e "$FIXTURE_REPO/.git/himmel-owner"

add_goes_through() {
    local name=$1 tree="$TMP/trees/soft-$2"
    shift 2
    "$@" git -C "$FIXTURE_REPO" worktree add -q --detach "$tree" main >"$TMP/out" 2>"$TMP/err"
    check "$name: the tree is made" 0 $?
    holds "$name: the tree is complete" test -f "$tree/tracked.txt"
    has "$name: one line says so" "$(cat "$TMP/err")" "no owner was written down"
    check "$name: one line only" 1 "$(grep -c . "$TMP/err")"
    holds "$name: the tree has no record, not an empty one either" test ! -e "$(admin_of "$tree")/himmel-owner"
}
mv "$LIB" "$LIB.aside"
add_goes_through "the record script is missing" missing timeout 60
printf '#!/usr/bin/env bash\nexit 1\n' >"$LIB"
add_goes_through "the record script fails" failing timeout 60
printf '#!/usr/bin/env bash\nif { : >&9; } 2>/dev/null; then echo open; else echo closed; fi >"%s"\nexit 1\n' "$TMP/descriptor-9" >"$LIB"
exec 9>"$TMP/creation.lock"
add_goes_through "the caller holds its lock on descriptor 9" descriptor timeout 60
exec 9>&-
check "the caller's lock on descriptor 9 is closed for the record script" closed "$(cat "$TMP/descriptor-9" 2>/dev/null)"

mkdir -p "$TMP/no-timeout"
for tool in git bash sh sleep mktemp cat rm ln date perl pkill; do
    found=$(command -v "$tool" 2>/dev/null) && case "$found" in /*) ln -s "$found" "$TMP/no-timeout/$tool" ;; esac
done
check "the stand-in machine has no time-limit tool" "" "$(PATH="$TMP/no-timeout" /bin/sh -c 'command -v timeout || command -v gtimeout')"
gone() {
    if ! kill -0 "$1" 2>/dev/null; then return 0; fi
    case "$(ps -o stat= -p "$1")" in *Z*) return 0 ;; esac
    return 1
}
hangs_and_is_ended() {
    local name=$1 key=$2 start took ended=0 pid tries
    shift 2
    rm -f "$TMP/hung.pids"
    start=$(date +%s)
    add_goes_through "$name" "$key" "$@"
    took=$(($(date +%s) - start))
    if [ "$took" -le 9 ]; then pass "$name: the tree is held up for ${took}s (limit 9)"; else fail "$name: the tree was held up for ${took}s"; fi
    check "$name: the script and its child were both started" 2 "$(grep -c . "$TMP/hung.pids" 2>/dev/null)"
    while read -r pid; do
        tries=0
        while ! gone "$pid" && [ "$tries" -lt 30 ]; do sleep 0.1; tries=$((tries + 1)); done
        if gone "$pid"; then ended=$((ended + 1)); fi
    done <"$TMP/hung.pids"
    check "$name: the script and its child, which ignores the stop signal, are both ended" 2 "$ended"
}
printf '#!/usr/bin/env bash\necho $$ >>"%s"\n(trap "" TERM; exec sleep 45) &\necho $! >>"%s"\nsleep 45\n' "$TMP/hung.pids" "$TMP/hung.pids" >"$LIB"
hangs_and_is_ended "the record script hangs" hung timeout 60
hangs_and_is_ended "the record script hangs and the repository's stand-in sets the limit" hung-stand-in env PATH="$TMP/no-timeout"
(cd "$TMP/trees/soft-hung" && bash "$HOOK" "$NULL" "$HEAD_AT" 1 >/dev/null 2>"$TMP/err"); check "the record script hangs and bash runs the hook: the hook still succeeds" 0 $?
check "the record script hangs and bash runs the hook: one line only, none from the shell" 1 "$(grep -c . "$TMP/err")"
rm -f "$LIB"; mv "$LIB.aside" "$LIB"

if [ "$(id -u)" != 0 ]; then
    dir=$(admin_of "$TMP/trees/soft-missing")
    chmod a-w "$dir"
    err=$(cd "$TMP/trees/soft-missing" && /bin/sh "$HOOK" "$NULL" "$HEAD_AT" 1 2>&1 >/dev/null); rc=$?
    chmod u+w "$dir"
    check "a record that cannot be written: the hook still succeeds" 0 "$rc"
    has "a record that cannot be written: one line says so" "$err" "no owner was written down"
    holds "a record that cannot be written: the tree has no record" test ! -e "$(admin_of "$TMP/trees/soft-missing")/himmel-owner"
else
    fail "this suite must not run as root: the unwritable record cannot be made"
fi

PATH="$TMP/no-timeout" git -C "$FIXTURE_REPO" worktree add -q --detach "$TMP/trees/stand-in" main >"$TMP/out" 2>"$TMP/err"
check "no time-limit tool on the machine: the tree is made" 0 $?
record_is "no time-limit tool on the machine: the repository's own stand-in sets the limit" "$TMP/trees/stand-in" detached unknown unknown unknown
mv "$FIXTURE_REPO/scripts/lib/shims/timeout" "$TMP/timeout.aside"
add_goes_through "no time limit can be set at all" unbounded env PATH="$TMP/no-timeout"
mv "$TMP/timeout.aside" "$FIXTURE_REPO/scripts/lib/shims/timeout"

par_tree() { printf '%s/.claude/worktrees/fix+par%s' "$FIXTURE_REPO" "$1"; }
pids=()
for i in 1 2 3 4 5 6; do
    mkdir -p "$TMP/par$i.log"
    (cd "$FIXTURE_REPO" && TMPDIR="$TMP/par$i.log" HIMMEL_WORKTREE_LOCK_TIMEOUT=30 timeout 90 bash "$ROOT/scripts/_new-worktree.sh" "fix/par$i" --no-install --no-fetch) >/dev/null 2>"$TMP/par$i.err" &
    pids[i]=$!
done
made=0
for i in "${!pids[@]}"; do
    wait "${pids[i]}"
    rc=$?
    if [ "$rc" -eq 0 ]; then made=$((made + 1)); fi
    if [ "$rc" -ne 0 ]; then
        fail "_new-worktree.sh par$i (exit $rc): $(cat "$TMP/par$i.err" "$TMP/par$i.log"/*.log 2>/dev/null)"
    fi
done
check "six trees made at the same moment are all made" 6 "$made"
with_record=0
for i in 1 2 3 4 5 6; do case "$(record_of "$(par_tree "$i")")" in "made 20"*) with_record=$((with_record + 1)) ;; esac; done
check "six trees made at the same moment all have their record" 6 "$with_record"

start=$(date +%s)
n=0; while [ "$n" -lt 50 ]; do (cd "$TMP/trees/a" && /bin/sh "$HOOK" "$HEAD_AT" "$HEAD_AT" 1); n=$((n + 1)); done
took=$(($(date +%s) - start))
if [ "$took" -le 5 ]; then pass "50 ordinary checkouts spend ${took}s in the hook (limit 5)"; else fail "50 ordinary checkouts spent ${took}s in the hook"; fi
start=$(date +%s)
made=0
for i in 1 2 3 4 5; do
    add --detach "$TMP/trees/timed$i" main && case "$(record_of "$TMP/trees/timed$i")" in "made 20"*) made=$((made + 1)) ;; esac
done
took=$(($(date +%s) - start))
check "five more trees are made, each with its record" 5 "$made"
if [ "$took" -le 10 ]; then pass "five new trees take ${took}s, hook included (limit 10)"; else fail "five new trees took ${took}s, hook included"; fi

rm -rf "$(par_tree 6)"
admin_sum() { (cd "$FIXTURE_REPO/.git/worktrees" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done); }
before=$(admin_sum)
listing=$(bash "$LIB" list "$FIXTURE_REPO" 2>"$TMP/err"); check "the list succeeds" 0 $?
check "the list changes nothing in git's records" "$before" "$(admin_sum)"
tab=$(printf '\t')
check "the list starts with its heading" "tree${tab}made${tab}branch then${tab}commit then${tab}thread${tab}session${tab}ticket" "$(printf '%s\n' "$listing" | sed -n 1p)"
row() { printf '%s\n' "$listing" | grep -F "$1$tab" | cut -f3-; }
check "the list shows a tree with its owner" "$OWN_BRANCH${tab}$HEAD_AT${tab}$T3ID${tab}claude sess-1${tab}$OWN_TICKET" "$(row "$TMP/trees/a")"
check "the list shows a tree in a folder with a space" "detached${tab}$HEAD_AT${tab}unknown${tab}unknown${tab}unknown" "$(row "$TMP/trees/with space")"
check "the list shows a tree without a record as such" "$TMP/trees/soft-missing${tab}no record${tab}unknown${tab}unknown${tab}unknown${tab}unknown${tab}unknown" "$(printf '%s\n' "$listing" | grep -F "$TMP/trees/soft-missing$tab")"
holds "the list still shows a tree whose folder is gone" test -n "$(row "$(par_tree 6)")"
check "the list has one row for each linked tree" "$(git -C "$FIXTURE_REPO" worktree list --porcelain | grep -c '^worktree ')" "$(printf '%s\n' "$listing" | grep -c .)"
has "the list says that a missing owner is no reason to remove a tree" "$(cat "$TMP/err")" "never a reason to remove a tree"
check "the list from inside a linked tree is the same" "$listing" "$(cd "$TMP/trees/a" && bash "$LIB" list 2>/dev/null)"
bash "$LIB" list "$TMP/home" >/dev/null 2>&1; check "the list outside a repository fails" 1 $?
bash "$LIB" release "$TMP/trees/a" >/dev/null 2>&1; check "there is no verb that takes anything off or away" 2 $?

echo
echo "worktree-owner: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
