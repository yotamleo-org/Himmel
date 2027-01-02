#!/usr/bin/env bash
# Promise: the light lints on an own machine give the verdict and the text of the lints here, and a machine that gives no whole answer is never read as a verdict.
# Usage: bash scripts/cr/test-pr-check-lint-away.sh [<himmel copy whose scripts are tried>]
# shellcheck disable=SC2015
set -uo pipefail
root=${1:-$(cd "$(dirname "$0")/../.." && pwd)}
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
top=$(tmpdir) && top=$(cd "$top" && pwd -P) || exit 2
trap 'rm -rf "$top"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CI
export top GIT_CONFIG_GLOBAL="$top/gitconfig" GIT_CONFIG_NOSYSTEM=1
address=https://example.com/himmel.git
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main &&
    git config --global "url.$top/origin.git.insteadOf" "$address" && mkdir -p "$top/bin" "$top/far" "$top/cr" "$top/lib" && cp "$root/scripts/lib/prim.sh" "$root/scripts/lib/git-clean.sh" "$top/lib/" &&
    cp "$root/scripts/cr/pr-check-lint-away.sh" "$root/scripts/cr/pr-check-lint-there.py" "$top/cr/" || exit 2
cat > "$top/cr/pr-check-offbox.sh" <<'FAKE'
[ "$1" = lint-at ] || exit 2
[ "$CASE" = nokey ] || echo mymac
FAKE
cat > "$top/bin/ssh" <<'FAKE'
#!/usr/bin/env bash
while [ "$1" = -o ]; do shift 2; done
echo "$1" >> "$top/$CASE.asked"
case "$CASE" in
    gone) echo 'ssh: connect to host mymac port 22: Connection timed out' >&2; exit 255 ;;
    cut) HOME=$top/far bash -c "$2" | sed '$d'; exit 255 ;;
    late) HOME=$top/far bash -c "$2"; exit 255 ;;
esac
HOME=$top/far exec bash -c "$2"
FAKE
chmod +x "$top/bin/ssh"
mkdir -p "$top/seed/scripts/ci" && cd "$top/seed" && git init -q && cat > scripts/ci/lint-changed.sh <<'FAKE'
#!/usr/bin/env bash
mkdir -p "$1" || exit 2
echo "${SHELL_LINT_SKIP_SHELLCHECK:-0} $(git rev-list --count "$2..HEAD") $(git log -1 --format=%an) ${LC_ALL:-} ${CI:-}" > "$top/there"
git diff --name-only "$2" HEAD | sed 's/^/PASS saw /'
if grep -q broken word; then printf 'FAIL one (exit 2):\n    ruff is missing\n'; exit 1; fi
if grep -q bad word; then printf 'FAIL one (exit 1):\n    %s/word:1: bad word\n' "$PWD"; exit 1; fi
FAKE
echo good > word && git add -A && git commit -qm start && git clone -q --bare . "$top/origin.git" || exit 2
make() {
    git clone -q "$top/origin.git" "$top/$1" && cd "$top/$1" && git checkout -q -b fix/x && echo first > other && git add -A && git commit -qm first &&
        echo "$2" > word && git commit -qam second && git checkout -q --detach origin/main && git merge -q --no-ff -m joined fix/x || exit 2
}
run() { cd "$top/$1" && CASE=$1 PATH="$top/bin:$PATH" bash "$top/cr/pr-check-lint-away.sh" "${2:-$address}" > "$top/$1.out" 2> "$top/$1.err"; echo "$?" > "$top/$1.rc"; }
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; for f in rc out err; do sed "s/^/    $f: /" "$top/$3.$f"; done; bad=1; fi; }
ended() { [ "$(cat "$top/$1.rc")" = "$2" ]; }
without() { ended "$1" 75 && [ ! -s "$top/$1.out" ] && grep -qF -- "$2" <<< "$(tail -n 1 "$top/$1.err")"; }

make clean 'good again' && run clean
ended clean 0 && [ "$(cat "$top/clean.out")" = "$(printf 'PASS saw other\nPASS saw word')" ]; say $? "a clean change is clean there, and all its files are seen" clean
ended clean 0 && [ "$(cat "$top/there")" = '1 1 himmel C true' ]; say $? "ShellCheck stays out, the change travels as one commit without its author, and the lints there run in a fixed language and as strictly as at GitHub" clean
make red 'bad' && run red
ended red 1 && grep -qxF '    word:1: bad word' "$top/red.out" && ! grep -q LINTED "$top/red.out"; say $? "a red change is red there, with the paths of the checkout" red
make broken broken && run broken
without broken 'mymac gives no answer for the lints: a lint could not run there'; say $? "a lint that cannot run there is no verdict" broken
make gone good2 && run gone
without gone 'Connection timed out'; say $? "a machine that does not answer is no verdict, and the reason is named" gone
make cut bad && run cut
without cut 'mymac gives no answer'; say $? "an answer that is cut off is no verdict" cut
make late good3 && run late
without late 'mymac gives no answer'; say $? "a connection that breaks is no verdict, also after the last line" late
make nokey bad && run nokey
ended nokey 3 && [ ! -e "$top/nokey.asked" ]; say $? "without the setting no connection is made" nokey
GIT_AUTHOR_EMAIL=somebody@example.com make outside bad && run outside
without outside 'the change holds commits of somebody else' && [ ! -e "$top/outside.asked" ]; say $? "a change from outside is not sent" outside
make private bad && run private 'git@example.com:me/mine.git'
without private 'no plain https address' && [ ! -e "$top/private.asked" ]; say $? "an address that is not a public one is not sent" private
make full bad
python3 - "$top/far/.cache/himmel/lint" "$top/held" <<'HOLD' &
import fcntl, os, sys, time
places = [open(os.path.join(sys.argv[1], f"place.{n}"), "w") for n in range(3)]
for place in places:
    fcntl.flock(place, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
time.sleep(60)
HOLD
holder=$!
for _ in $(seq 100); do [ ! -e "$top/held" ] || break; sleep 0.1; done
run full; kill "$holder"
without full 'all places are taken'; say $? "a machine whose places are all taken is not waited for" full
[ -z "$(find "$top/far" -maxdepth 1 -name '.himmel-lint.*')" ] && [ "$(git -C "$top/far/.cache/himmel/lint/repo.git" worktree list | wc -l)" -eq 1 ]; say $? "nothing of a change stays there as a folder" full
exit "$bad"
