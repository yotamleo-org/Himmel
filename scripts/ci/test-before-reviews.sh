#!/usr/bin/env bash
# Promise: an old generated page does not come back from GitHub: one command before the reviews writes it again in a commit of its own, then runs the small checks.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1 HIMMEL_REPO="$t/main"
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
id=$(printf '[%s-%s]' HIMMEL 1) model='Co-Authored-By: Some Model <noreply@example.com>'
printf 'fix(x): %s the words are right\n' "$id" > "$t/title"
echo text > "$t/body"
mkdir -p "$t/main/scripts/cr" && printf '#!/usr/bin/env bash\necho "asked $*"\nexit 1\n' > "$t/main/scripts/cr/pr-check-prepublish.sh" || exit 2

make() {
    mkdir -p "$t/$1/scripts/ci" && cd "$t/$1" && git init -q && echo old | tee page > words && cp "$root/scripts/ci/before-reviews.sh" scripts/ci/ || exit 2
    cat > scripts/ci/renew-generated.sh <<'FAKE' || exit 2
#!/usr/bin/env bash
if grep bad words > /dev/null; then echo half | tee page > second; echo 'the words are not usable'; exit 1; fi
cp words page
if grep new words > /dev/null; then cp words second; fi
git status --porcelain
FAKE
    git add -A && git commit -qm "chore(x): $id start" && echo "$2" > words && { git diff --quiet || git commit -qam "fix(x): $id words" -m "$model"; } || exit 2
    git rev-parse HEAD > "$t/$1.before"
}
run() { cd "$t/$1" && bash scripts/ci/before-reviews.sh --title-file "$t/title" --body-file "$t/body" > "$t/$1.out" 2>&1; echo "$?" > "$t/$1.rc"; }
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/$3.out"; bad=1; fi; }
ended() { [ "$(cat "$t/$1.rc")" = "$2" ]; }
told() { grep -F -- "$2" "$t/$1.out" > /dev/null; }
same() { [ "$(git -C "$t/$1" rev-parse HEAD)" = "$(cat "$t/$1.before")" ] && [ -z "$(git -C "$t/$1" status --porcelain)" ]; }

make fresh old; make stale new; make broken bad; make dirty old
echo more > "$t/dirty/words"
for w in fresh stale broken dirty; do run "$w"; done

told fresh "asked small --title-file $t/title --body-file $t/body" && ended fresh 1 && same fresh; say $? "a fresh tree gets no commit, and the answer of the small checks counts" fresh
told stale 'NOTE generated: new commit' && told stale 'asked small' && [ "$(git -C "$t/stale" show HEAD:page HEAD:second)" = $'new\nnew' ] && [ -z "$(git -C "$t/stale" status --porcelain)" ] &&
    [ "$(git -C "$t/stale" rev-parse HEAD^)" = "$(cat "$t/stale.before")" ]; say $? "an old page and a new one are written in a commit of their own" stale
git -C "$t/stale" log -1 --format=%B | grep -F "$id" > /dev/null && git -C "$t/stale" log -1 --format=%B | grep -F "$model" > /dev/null; say $? "that commit names the ticket and the model" stale
ended broken 1 && told broken 'the words are not usable' && ! told broken 'asked small' && same broken; say $? "a page that cannot be written stops here, and no half page stays, old or new" broken
ended dirty 2 && told dirty 'commit or remove these first' && [ "$(cat "$t/dirty/words")" = more ]; say $? "work that is not committed is left alone" dirty
exit "$bad"
