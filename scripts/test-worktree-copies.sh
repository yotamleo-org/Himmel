#!/usr/bin/env bash
# test-worktree-copies.sh: worktree.sh copies removes only finished clones of
# this repository from a scratch folder and keeps what exists only in them.
# Promise: work that exists only in a clone is never lost when the clone goes.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PASS=0
FAIL=0
expect() {
    local what="$1"; shift
    if "$@"; then echo "PASS  $what"; PASS=$((PASS + 1)); else echo "FAIL  $what"; FAIL=$((FAIL + 1)); fi
}
gone() { [ ! -e "$1" ]; }
says() { grep -qF -- "$1" <<<"$OUT"; }
silent() { ! grep -qF -- "$1" <<<"$OUT"; }
die() { echo "FAIL  setup: $1"; exit 1; }

T="$(mktemp -d -t wtcopies.XXXXXX)" || die "no folder"
T="$(cd "$T" && pwd -P)"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER"; rm -rf "$T"' EXIT
export HOME="$T/home" TMPDIR="$T/tmp" GIT_CONFIG_NOSYSTEM=1 HIMMEL_WORKTREE_LOG_DIR="$T/logs"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@test.local GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@test.local
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON XDG_CONFIG_HOME
unset GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
mkdir -p "$HOME" "$TMPDIR" "$T/bin" "$T/scratch"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$HOME/gh-down" ] || exit 1
printf '[{"headRefName":"fix/number-7777-x","headRefOid":"%s"}]\n' "$(cat "$HOME/pr-head")"
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

{ git init -q --bare "$T/origin.git" && git init -q "$T/main" && cd "$T/main"; } || die "main"
git checkout -q -b main
printf 'report.md\nnode_modules/\n' > .gitignore
echo one > code.txt
echo a > credentials.json
{ git add . && git commit -qm one && echo two > code.txt && git commit -qam two; } || die "commit"
{ git remote add origin "$T/origin.git" && git push -q origin main && git --git-dir="$T/origin.git" symbolic-ref HEAD refs/heads/main; } || die "push"

S="$T/scratch"
clone() { git clone -q "$T/origin.git" "$S/$1" 2>/dev/null || die "clone $1"; }
for n in plain a/b/c/build/e/f/g/deep big job/own number-7777/wt pr-head secret lender used linked staged nested module submodule env env-committed env-backup env-fetched list-link/tmp/clone owned; do clone "$n"; done
echo notes > "$S/job/recording.txt"
O="$S/job/own"
{ echo only-here > "$O/new.txt" && git -C "$O" add new.txt && git -C "$O" commit -qm own; } || die "own"
OWN=$(git -C "$O" rev-parse HEAD)
{ echo later > "$O/code.txt" && git -C "$O" stash -q; } || die "stash"
STASH=$(git -C "$O" rev-parse 'stash@{0}')
echo changed > "$O/code.txt"
echo untracked > "$O/idea.txt"
mkdir "$O/node_modules" && echo built > "$O/node_modules/x.js"
{ echo p > "$S/pr-head/p.txt" && git -C "$S/pr-head" add p.txt && git -C "$S/pr-head" commit -qm p; } || die "pr-head"
git -C "$S/pr-head" rev-parse HEAD > "$HOME/pr-head"
git -C "$S/pr-head" commit -q --allow-empty -m after || die "pr-head"
echo x > "$S/secret/my-token.txt"
{ git -C "$S/submodule" -c protocol.file.allow=always submodule --quiet add "$T/origin.git" part && git -C "$S/submodule" commit -qm part; } || die "submodule"
echo b > "$S/env/credentials.json"
{ echo a > "$S/env-committed/.env" && git -C "$S/env-committed" add -f .env && git -C "$S/env-committed" commit -qm env; } || die "env-committed"
{ echo a > "$S/env-backup/credentials.json.bak" && git -C "$S/env-backup" add -f credentials.json.bak && git -C "$S/env-backup" commit -qm backup; } || die "env-backup"
F="$S/env-fetched"
{ git -C "$F" checkout -q --detach && echo a > "$F/.env" && git -C "$F" add -f .env && git -C "$F" commit -qm env && git -C "$F" rm -q .env && git -C "$F" commit -qm "no env"; } || die "env-fetched"
{ git -C "$F" update-ref refs/remotes/fork/x HEAD && git -C "$F" checkout -q main; } || die "env-fetched ref"
mkdir "$S/list-link/tmp/himmel-kept"
echo mine > "$T/mine.txt"
ln -s "$T/mine.txt" "$S/list-link/tmp/himmel-kept/list.tsv"
dd if=/dev/zero of="$S/big/film.bin" bs=1 count=1 seek=100000000 2>/dev/null || die "big"
echo gone > "$O/gone.txt"
{ git -C "$O" add gone.txt && git -C "$O" commit -qm dropped; } || die "dropped"
DROPPED=$(git -C "$O" rev-parse HEAD)
git -C "$O" reset -q --keep HEAD^ || die "reset"
{ git -C "$O" rm -q --cached .gitignore && mv "$O/.gitignore" "$T/ignore"; } || die "rm"
mkdir -p "$O/.git/info" && cp "$T/ignore" "$O/.git/info/exclude"
echo report > "$O/report.md"
git clone -q --shared "$S/lender" "$S/borrower" 2>/dev/null || die "borrower"
git -C "$S/linked" worktree add -q --detach "$S/linked-tree" || die "linked"
echo a > "$S/staged/code.txt" && git -C "$S/staged" add code.txt && echo b > "$S/staged/code.txt"
git init -q "$S/nested/inner" || die "nested"
{ mkdir "$S/module/node_modules" && git init -q "$S/module/node_modules/inner" && touch "$S/module/node_modules/inner/x"; } || die "module"
git clone -q --depth 1 "file://$T/origin.git" "$S/shallow" 2>/dev/null || die "shallow"
{ echo s > "$S/shallow/s.txt" && git -C "$S/shallow" add s.txt && git -C "$S/shallow" commit -qm s; } || die "shallow commit"
{ git init -q "$S/foreign" && git -C "$S/foreign" commit -q --allow-empty -m other; } || die "foreign"
(cd / && exec sleep 600 9<"$S/used/code.txt") & HOLDER=$!
mkdir -p "$HOME/.t3/userdata"

run() { OUT=$(cd "$T/main" && bash "$SCRIPT_DIR/worktree.sh" copies "$@" 2>&1); RC=$?; }

run --apply --min-days 0 "$S"
expect "unreadable T3 threads: it stops" test "$RC" -eq 2
expect "unreadable T3 threads: nothing goes" test -d "$S/plain"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" "$S/owned" <<'PY' || die "threads"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, payload_json TEXT, deleted_at TEXT, archived_at TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t1', ?, NULL, NULL)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
touch "$HOME/gh-down"
run --apply --min-days 0 "$S"
expect "unreadable pull requests: it stops" test "$RC" -eq 2
expect "unreadable pull requests: nothing goes" test -d "$S/plain"
rm -f "$HOME/gh-down"
run --apply --min-days 0 "$HOME"
expect "the home folder is refused" test "$RC" -eq 2
mkdir -p "$HOME/projects" "$HOME/scratchpad-app/projects"
run --apply --min-days 0 "$HOME/projects"
expect "a folder that is not named as scratch is refused" test "$RC" -eq 2
run --apply --min-days 0 "$HOME/scratchpad-app/projects"
expect "a project whose name only begins like scratch is refused" test "$RC" -eq 2
run --apply "$S"
expect "a clone that changed lately stays" says "KEEP $S/plain: changed in the last 2 days"
run --min-days 0 "$S/number-7777"
expect "the number of an open pull request counts when its folder is named too" says "KEEP $S/number-7777/wt: an open pull request has its ticket number"
run --min-days 0 "$S"
expect "without --apply it names the finished clone" says "WOULD REMOVE $S/plain"
expect "without --apply nothing goes" test -d "$S/plain"
expect "without --apply nothing is kept" gone "$S/himmel-kept"

run --apply --min-days 0 "$S/list-link/tmp"
expect "a list that is a link is not written through" grep -qx mine "$T/mine.txt"
expect "and the clone stays" says "KEEP $S/list-link/tmp/clone: a link lies in himmel-kept"
rm -f "$S/list-link/tmp/himmel-kept/list.tsv"
mkdir "$T/elsewhere"
ln -s "$T/elsewhere" "$S/list-link/tmp/himmel-kept/$(date +%Y-%m-%d)"
echo own > "$S/list-link/tmp/clone/own.txt"
run --apply --min-days 0 "$S/list-link/tmp"
expect "a day folder that is a link is not written through" gone "$T/elsewhere/clone"
expect "and the clone stays too" says "KEEP $S/list-link/tmp/clone: a link lies in himmel-kept"

L="$T/last/tmp"
mkdir -p "$L"
for n in fails lends stopped; do git clone -q "$T/origin.git" "$L/$n" 2>/dev/null || die "last $n"; done
cat > "$T/last.py" <<'PY'
import importlib.util, os, signal, subprocess, sys
program, main, root = sys.argv[1:]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('copies', program)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
files, doubt, looks = m.open_files, m.doubt, []
def open_files():
    if os.path.exists(root + '/fails.going'):
        raise m.Keep('cannot tell which programs use it')
    if os.path.exists(root + '/stopped.going'):
        os.kill(os.getpid(), signal.SIGTERM)
    return files()
def late(a, top, clone, *rest):
    size = doubt(a, top, clone, *rest)
    looks.append(clone)
    if looks.count(root + '/lends') == 2:
        subprocess.run(['git', 'clone', '-q', '--shared', clone, root + '/borrows'], check=True)
    return size
m.open_files, m.doubt = open_files, late
sys.argv = [program, '--main', main, '--apply', '--min-days', '0', root]
sys.exit(m.main())
PY
OUT=$(python3 -I "$T/last.py" "$SCRIPT_DIR/lib/scratch-copies.py" "$T/main" "$L" 2>&1)
expect "when the last look fails the clone is back in its place" test -d "$L/fails/.git"
expect "and nothing is left aside" gone "$L/fails.going"
expect "when the clean-up is stopped after the move the clone is back too" test -d "$L/stopped/.git"
expect "and nothing of it is left aside" gone "$L/stopped.going"
expect "a clone that lends its history at the last moment stays" says "KEEP $L/lends: another clone borrows its history"
expect "and its borrower still works" git -C "$L/borrows" cat-file -e HEAD:code.txt
mv "$L/stopped" "$L/stopped.going"
run --apply --min-days 0 "$L"
expect "a clone an older clean-up left aside stays" says "KEEP $L/stopped.going: a clean-up was stopped"
clone ../last/tmp/beside
mkdir -p "$L/locked/inner" "$L/empty" "$L/broken/.git"
chmod 000 "$L/locked" "$L/empty"
run --apply --min-days 0 "$L"
expect "a clone stays while a locked folder beside it could borrow its history" test -d "$L/beside/.git"
expect "and the reason names the locked folder" says "$L/locked/.git"
expect "a folder with a broken .git stays" says "KEEP $L/broken: "
expect "and is no failed removal" test "$RC" -eq 0
chmod 700 "$L/locked"
mkdir "$T/shut" "$L/viewer"
ln -s "$T/shut" "$L/viewer/.git"
chmod 000 "$T/shut"
run --apply --min-days 0 "$L"
expect "a clone stays while the .git of a folder beside it is a link to a locked place" test -d "$L/beside/.git"
chmod 700 "$T/shut"
rm -r "$L/viewer"
run --apply --min-days 0 "$L"
expect "an empty locked folder holds no clone back" gone "$L/beside"
expect "and stays itself" test -d "$L/empty"
chmod 700 "$L/empty"

run --apply --min-days 0 "$S"
expect "it ends well" test "$RC" -eq 0
expect "a finished clone goes" gone "$S/plain"
expect "a clone eight folders deep goes" gone "$S/a/b/c/build/e/f/g/deep"
expect "a clone with work of its own goes" gone "$O"
expect "the file beside it stays" test -f "$S/job/recording.txt"
git -C "$T/main" gc -q --prune=now || die "gc"
expect "its commit is kept" git -C "$T/main" cat-file -e "$OWN:new.txt"
expect "a commit it had dropped is kept" git -C "$T/main" cat-file -e "$DROPPED:gone.txt"
expect "its stash is kept" git -C "$T/main" cat-file -e "$STASH:code.txt"
K=$(echo "$S"/himmel-kept/*/job/own)
expect "its changed file is kept" grep -qx changed "$K/code.txt"
expect "its new file is kept" grep -qx untracked "$K/idea.txt"
expect "its ignored report is kept" grep -qx report "$K/report.md"
expect "build output is not kept" gone "$K/node_modules"
expect "the list names the clone" grep -q "job/own.*removed" "$S/himmel-kept/list.tsv"
expect "the list names the kept file" grep -q "job/own.*kept file idea.txt" "$S/himmel-kept/list.tsv"
expect "the list names the file deleted there" grep -q "job/own.*deleted there .gitignore" "$S/himmel-kept/list.tsv"
expect "a clone with the number of an open pull request stays" says "KEEP $S/number-7777/wt: an open pull request has its ticket number"
expect "a clone at the commit of an open pull request stays" says "KEEP $S/pr-head: an open pull request has its commit"
expect "a clone with a secret-looking file stays" says "KEEP $S/secret: a file with a secret-looking name"
expect "a clone with a changed key file that git knows stays" says "KEEP $S/env: a file with a secret-looking name lies in it"
expect "a clone with a key file in its own commit stays" says "KEEP $S/env-committed: a file with a secret-looking name lies in its commits"
expect "a clone with a backup of a key file in its own commit stays" says "KEEP $S/env-backup: a file with a secret-looking name lies in its commits"
expect "a clone that fetched a key file from a fork stays" says "KEEP $S/env-fetched: a file with a secret-looking name lies in its commits"
expect "a clone with a submodule stays" says "KEEP $S/submodule: another repository lies in it"
expect "a clone with more than 100 MB of its own stays" says "KEEP $S/big: it has 100 MB of its own files"
expect "a clone whose history another one borrows stays" says "KEEP $S/lender: another clone borrows its history"
expect "a clone with a living work folder stays" says "KEEP $S/linked: other work folders belong to it"
expect "its work folder stays" test -d "$S/linked-tree"
expect "a clone with staged changes of its own stays" says "KEEP $S/staged: it has staged changes"
expect "a clone with another repository in it stays" says "KEEP $S/nested: another repository lies in it"
expect "a clone with another repository in its packages stays" says "KEEP $S/module: another repository lies in it"
expect "a clone with a cut history and its own commit stays" says "KEEP $S/shallow: its history is cut off"
expect "a clone an open T3 thread owns stays" says "KEEP $S/owned: an open T3 thread owns it"
expect "a clone with an open file stays" says "KEEP $S/used: a program uses it"
expect "another repository stays" test -d "$S/foreign"
expect "and is not mentioned" silent "$S/foreign"
kill "$HOLDER"; wait "$HOLDER" 2>/dev/null; HOLDER=""
run --apply --min-days 0 "$S"
expect "once the file is closed the clone goes" gone "$S/used"
expect "once the borrower is gone the lender goes" gone "$S/lender"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || { echo "last output:"; echo "$OUT"; exit 1; }
