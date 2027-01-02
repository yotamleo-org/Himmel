#!/usr/bin/env bash
# test-worktree-scratch.sh: worktree.sh scratch removes only a work folder that
# the calling session made itself and that nobody uses any more.
# Promise: no folder of somebody else and no work that exists only once is lost.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PASS=0
FAIL=0
expect() {
    local what="$1"; shift
    if "$@"; then echo "PASS  $what"; PASS=$((PASS + 1)); else echo "FAIL  $what: rc=$RC $OUT"; FAIL=$((FAIL + 1)); fi
}
die() { echo "FAIL  setup: $1"; exit 1; }
# shellcheck source=lib/himmel-tmp.sh
. "$SCRIPT_DIR/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir wt-scratch)" || die "no folder on a disk"
T="$(cd "$T" && pwd -P)"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; rm -rf "$T"' EXIT
export HOME="$T/home" TMPDIR="$T/tmp" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@test.local GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@test.local
unset T3CODE_HOME T3_USERDATA CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID T3CODE_THREAD_ID GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
mkdir -p "$HOME" "$TMPDIR" "$T/bin" "$T/real" "$T/outside"
ln -s "$T/real" "$T/scratch"
export HIMMEL_TMP_ROOT="$T/scratch"
S="$T/real"
ME=thread:test:me-0001
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$HOME/gh-writes" ] || date >> "$(cat "$HOME/gh-writes")"
if [ -e "$HOME/merged" ]; then echo true; else echo false; fi
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

OUT="" RC=0
as() { local who="$1"; shift; OUT="$(cd "$T" && T3CODE_THREAD_ID="$who" bash "$SCRIPT_DIR/worktree.sh" scratch "$@" 2>&1)"; RC=$?; }
new() { as "$ME" new "$1"; [ "$RC" = 0 ] || die "new $1: $OUT"; echo note > "$S/$1/note.txt"; }
refused() { [ "$RC" = 2 ] && [ -e "$1" ] && grep -qF -- "$2" <<<"$OUT"; }
removed() { [ "$RC" = 0 ] && [ ! -e "$1" ] && [ ! -e "$1.going" ]; }

new plain; mkdir -p "$S/plain/a/b"; ln -s "$T/outside" "$S/plain/link"; echo keep > "$T/outside/keep.txt"
chmod 500 "$S/plain/a"
as thread:test:other-02 new foreign; echo theirs > "$S/foreign/note.txt"
as "$ME" "done" --dry-run "$T/scratch/plain"
shown() { [ "$RC" = 0 ] && [ -e "$S/plain/note.txt" ] && grep -qE "WOULD REMOVE $S/plain: [0-9.]+ MB, 3 files, 2 folders" <<<"$OUT"; }
expect "the trial form shows path, size and files and removes nothing" shown
as "$ME" "done" "$T/scratch/plain"
expect "the maker removes its folder, also below a linked scratch place" removed "$S/plain"
expect "what a link in it points to stays" test -e "$T/outside/keep.txt"
as "$ME" "done" foreign
expect "a folder another session made stays" refused "$S/foreign/note.txt" "another session made it"

mkdir "$S/old"
as "$ME" "done" old; expect "a folder nobody is on record for stays" refused "$S/old" "nobody is on record"
as "$ME" new old; expect "nobody can be put on record for a folder that is there" refused "$S/old" "is there already"
cp -R "$S/foreign/." "$S/old/"
as thread:test:other-02 "done" old; expect "a copied record does not count" refused "$S/old" "written for another folder"
as "$ME" "done" "$T/outside"; expect "a path outside the scratch place" refused "$T/outside" "is no folder below"
for place in "$T/scratch" "$T/scratch/" "$T/scratch/." "$S" . ""; do
    as "$ME" "done" "$place"; expect "the scratch place itself as '$place'" refused "$S/foreign" "REFUSED"
done
new mine
for way in "$T/scratch/../outside" "foreign/../mine" "./mine" "foreign//x" "-x/../mine"; do
    as "$ME" "done" "$way"; expect "a path with dots or a gap: $way" test "$RC" = 2 -a -e "$S/mine"
done
ln -s "$S/mine" "$S/linked"; mkdir "$S/mine/sub"; ln -s "$S" "$S/around"
as "$ME" "done" linked; expect "a link" refused "$S/mine" "is a link"
as "$ME" "done" around/mine; expect "a link in the middle" refused "$S/mine" "is a link"
as "$ME" "done" mine foreign; expect "a second argument" refused "$S/mine" "usage"
as "$ME" "done" mine --dry-run; expect "an option behind the folder" refused "$S/mine" "usage"
OUT="$(cd "$T" && bash "$SCRIPT_DIR/worktree.sh" scratch new nobody 2>&1)"; RC=$?
expect "no session id: new refuses and says why" test "$RC" = 2 -a ! -e "$S/nobody" -a "${OUT#*gives its commands no session id}" != "$OUT"
as x new short; expect "an id too short to be one" test "$RC" = 2 -a ! -e "$S/short"

(cd "$S/mine/sub" && exec sleep 300) & HOLDER=$!
until [ "$(ps -o comm= -p "$HOLDER" | sed 's|.*/||')" = sleep ]; do sleep 0.1; done
as "$ME" "done" mine; expect "a program works in it" refused "$S/mine" "uses it"
kill "$HOLDER"; wait "$HOLDER" 2>/dev/null
sleep 300 3> "$S/mine/open.log" & HOLDER=$!
until [ -e "$S/mine/open.log" ]; do sleep 0.1; done
as "$ME" "done" mine; expect "a program holds a file in it" refused "$S/mine" "uses it"
kill "$HOLDER"; wait "$HOLDER" 2>/dev/null; HOLDER=""
OUT="$(cd "$S/mine" && T3CODE_THREAD_ID="$ME" bash "$SCRIPT_DIR/worktree.sh" scratch "done" mine 2>&1)"; RC=$?
expect "the caller's own shell stands in it" refused "$S/mine" "leave the folder first"
as thread:test:other-02 new mine/theirs
as "$ME" "done" mine; expect "a folder of another session lies in it" refused "$S/mine/theirs" "another session made"
as thread:test:other-02 "done" mine/theirs; expect "its maker removes it" removed "$S/mine/theirs"

{ git init -q --bare "$T/origin.git" && git init -q "$T/main" && cd "$T/main" && git checkout -q -b main && echo one > code.txt \
    && git add . && git commit -qm one && git remote add origin "$T/origin.git" && git push -q origin main; } || die "repository"
new job
git -C "$T/main" worktree add -q -b work "$S/job/wt" 2>/dev/null || die "worktree"
echo more > "$S/job/wt/new.txt"
as "$ME" "done" job; expect "a worktree with uncommitted work" refused "$S/job/wt/new.txt" "has uncommitted work"
git -C "$S/job/wt" add . && git -C "$S/job/wt" commit -qm more
as "$ME" "done" job; expect "a worktree with unpushed work" refused "$S/job/wt/new.txt" "neither pushed nor merged"
git -C "$S/job/wt" push -q origin work
as "$ME" "done" job; expect "a pushed worktree goes with its folder" removed "$S/job"
expect "git knows that it is gone" test "$(git -C "$T/main" worktree list | wc -l | tr -d ' ')" = 1
new job2
{ git -C "$T/main" worktree add -q --detach "$S/job2/wt" main 2>/dev/null && git -C "$S/job2/wt" commit -q --allow-empty -m squash; } || die "worktree 2"
touch "$HOME/merged"
as "$ME" "done" job2; expect "a worktree merged at its commit goes" removed "$S/job2"
rm "$HOME/merged"
new job3
{ git clone -q "$T/origin.git" "$S/job3/clone" 2>/dev/null && git -C "$S/job3/clone" checkout -q main && git -C "$S/job3/clone" commit -q --allow-empty -m own; } || die "clone"
as "$ME" "done" job3; expect "a clone with unpushed work" refused "$S/job3/clone" "neither pushed nor merged"
git init -q --bare "$S/job3/inner.git"; git -C "$S/job3/clone" remote add inner "$S/job3/inner.git"; git -C "$S/job3/clone" push -q inner main
as "$ME" "done" job3; expect "a push into the same folder does not count" refused "$S/job3/clone" "neither pushed nor merged"
touch "$HOME/merged"; echo "$S/job3/note.txt" > "$HOME/gh-writes"
as "$ME" "done" job3; expect "a file written during the check" refused "$S/job3/note.txt" "changed during the check"
rm "$HOME/gh-writes" "$HOME/merged"

cat > "$T/fault.py" <<'PY'
import importlib.util
import os
import shutil
import sys
spec = importlib.util.spec_from_file_location('own', sys.argv[1])
own = importlib.util.module_from_spec(spec)
spec.loader.exec_module(own)
fault = sys.argv[2]
unlink, move = os.unlink, own.Folder.move


def fail_unlink(name, **more):
    if name == 'z-last':
        raise own.Stopped(15) if fault == 'stop' else PermissionError(13, 'not allowed')
    unlink(name, **more)


def swap(self, fd, old, new):
    os.rename(self.path, self.path + '-mine')
    os.mkdir(self.path)
    move(self, fd, old, new)


real_git, real_tree = own.git, own.check_tree


def swap_tree(tree, top, begun):
    real_tree(tree, top, begun)
    if sys._getframe(1).f_code.co_name == 'remove_tree':
        os.rename(tree, tree + '-mine')
        os.symlink(os.environ['ELSEWHERE'], tree)


def cut_git(where, *args):
    if args[:2] != ('worktree', 'remove'):
        return real_git(where, *args)
    tree = args[-1]
    os.unlink(os.path.join(tree, 'code.txt'))
    if fault == 'git-stop':
        raise own.Stopped(15)
    with open(os.path.join(tree, '.git')) as f:
        shutil.rmtree(f.readline().strip()[8:])
    raise own.Refused('git worktree failed')


if fault.startswith('git-'):
    own.git = cut_git
elif fault in ('stop', 'fail'):
    os.unlink = fail_unlink
elif fault == 'swap-tree':
    own.check_tree = swap_tree
elif fault == 'swap':
    own.Folder.move = swap
elif fault == 'blind':
    own.held_linux = own.held_mac = lambda pids: {}
sys.exit(own.main(sys.argv[3:]))
PY
fault() { OUT="$(cd "$T" && T3CODE_THREAD_ID="$ME" python3 -I "$T/fault.py" "$SCRIPT_DIR/lib/scratch-own.py" "$1" "$T/scratch" "done" "$2" 2>&1)"; RC=$?; }
new cut; echo x > "$S/cut/z-last"
for how in stop fail; do
    fault "$how" cut
    expect "a delete that ends early ($how) keeps the record and says what is left" test "$RC" = 1 -a -e "$S/cut.going/.himmel-owner" -a "${OUT#*cut.going}" != "$OUT"
done
as "$ME" new cut; expect "no new folder while a removal is unfinished" test "$RC" = 2 -a ! -e "$S/cut"
as thread:test:other-02 "done" cut; expect "another session cannot finish it" refused "$S/cut.going/z-last" "another session made it"
as thread:test:other-02 new cut.going/theirs; expect "nobody makes a folder in the rest of a removal" test "$RC" = 2 -a ! -e "$S/cut.going/theirs"
as thread:test:other-02 new theirs; mv "$S/theirs" "$S/cut.going/theirs"
as "$ME" "done" cut; expect "a folder of another session in the rest keeps it" refused "$S/cut.going/theirs" "another session made"
mv "$S/cut.going/theirs" "$S/theirs"
as "$ME" "done" cut; expect "the same command finishes it" removed "$S/cut"
mkdir "$S/empty.going"
as "$ME" "done" empty; expect "an empty rest without a record stays" refused "$S/empty.going" "nobody is on record"
for how in git-stop git-fail; do
    new "$how"
    git -C "$T/main" worktree add -q --detach "$S/$how/wt" main 2>/dev/null || die "worktree $how"
    fault "$how" "$how"
    expect "a worktree half removed ($how) is said to be left" test "$RC" = 1 -a -e "$S/$how/.himmel-owner" -a ! -e "$S/$how/wt/code.txt" -a "${OUT#*un the same command again}" != "$OUT"
    if [ "$how" = git-stop ]; then
        echo new > "$S/$how/wt/late.txt"
        as "$ME" "done" "$how"; expect "a file written into it afterwards keeps it" refused "$S/$how/wt/late.txt" "has uncommitted work"
        rm "$S/$how/wt/late.txt"
        mkdir -p "$T/main/.git/info"; echo own.env >> "$T/main/.git/info/exclude"; echo new > "$S/$how/wt/own.env"
        as "$ME" "done" "$how"; expect "an ignored file written into it afterwards keeps it" refused "$S/$how/wt/own.env" "first: own.env"
        rm "$S/$how/wt/own.env"
    fi
    as "$ME" "done" "$how"; expect "the same command finishes it ($how)" removed "$S/$how"
done

new pair
{ git -C "$T/main" worktree add -q --detach "$S/pair/wt" main 2>/dev/null && git -C "$T/main" worktree add -q --detach "$T/elsewhere" main 2>/dev/null; } || die "worktree pair"
ADMIN="$(git -C "$S/pair/wt" rev-parse --absolute-git-dir)"
for row in "thread thread:test:other-02" "session claude 00000000-other"; do
    echo "$row" > "$ADMIN/himmel-owner"
    as "$ME" "done" pair; expect "a worktree of another session: $row" refused "$S/pair/wt" "another session made the worktree"
done
rm "$ADMIN/himmel-owner"
ELSEWHERE="$T/elsewhere" fault swap-tree pair
expect "a worktree exchanged for a link after its check" test "$RC" = 2 -a -e "$T/elsewhere/code.txt" -a -e "$S/pair/wt-mine/code.txt"

new thread
threads() {
    mkdir -p "$HOME/.t3/userdata"
    python3 -I - "$HOME/.t3/userdata/statev2.sqlite" "$S/thread" "$1" <<'PY'
import json
import sqlite3
import sys
con = sqlite3.connect(sys.argv[1])
con.execute('CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id, payload_json, deleted_at, archived_at)')
con.execute('DELETE FROM orchestration_v2_projection_threads')
con.execute('INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, NULL, NULL)', ('t-idle', json.dumps({'worktreePath': sys.argv[2], 'settledOverride': sys.argv[3]})))
con.commit()
PY
}
threads active
as "$ME" "done" thread; expect "an open T3 thread without a program works in it" refused "$S/thread" "owned by T3 thread t-idle"
threads settled
as "$ME" "done" thread; expect "the thread has finished" removed "$S/thread"
new swapped
fault swap swapped; expect "a folder exchanged after the check" test "$RC" = 2 -a -e "$S/swapped" -a -e "$S/swapped-mine/note.txt"
new blind
fault blind blind; expect "programs that cannot be looked into" refused "$S/blind/note.txt" "cannot be looked into"
expect "the foreign folder is still whole" test -e "$S/foreign/note.txt" -a -e "$S/foreign/.himmel-owner"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
