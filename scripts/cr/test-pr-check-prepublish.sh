#!/usr/bin/env bash
# Promise: the check before the upload lets a clean change through and refuses a secret, private text, a red test, a red lint and a missing pull request text.
# Usage: bash scripts/cr/test-pr-check-prepublish.sh [<himmel copy whose scripts are tried>]
# shellcheck disable=SC2015
set -uo pipefail
root=${1:-$(cd "$(dirname "$0")/../.." && pwd)}
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
id=$(printf '[%s-%s]' HIMMEL 1)
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR SKIP_CR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$t/home" GIT_TERMINAL_PROMPT=0
mkdir -p "$HOME" "$t/himmel/scripts/cr" "$t/himmel/scripts/ci" "$t/himmel/scripts/state"
ln -s "$root/.github" "$t/himmel/" || exit 2
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2

for f in "$root"/scripts/*; do case "${f##*/}" in cr | ci | state) ;; *) ln -s "$f" "$t/himmel/scripts/" ;; esac; done
for f in "$root"/scripts/ci/*; do [ "${f##*/}" = lint-changed.sh ] || ln -s "$f" "$t/himmel/scripts/ci/"; done
cat > "$t/himmel/scripts/ci/lint-changed.sh" <<'FAKE'
#!/usr/bin/env bash
echo ran > "$(cd "$(dirname "$0")/../../.." && pwd)/lint.ran"
FAKE
for f in "$root"/scripts/state/*; do [ "${f##*/}" = gates.mjs ] || ln -s "$f" "$t/himmel/scripts/state/"; done
cat > "$t/himmel/scripts/state/gates.mjs" <<'FAKE'
import fs from 'node:fs';
fs.writeFileSync(`${process.cwd()}.gates`, process.argv.slice(2).join(' ').replace(/:\d+(?= |$)/g, ''));
process.exit(1);
FAKE
for f in "$root"/scripts/cr/*; do [ "${f##*/}" = pr-check-offbox.sh ] || ln -s "$f" "$t/himmel/scripts/cr/"; done
cat > "$t/himmel/scripts/cr/pr-check-offbox.sh" <<'FAKE'
#!/usr/bin/env bash
state=$(cd "$(dirname "$0")/../../.." && pwd)
work=${PWD##*/}
echo asked > "$state/$work.asked"
while [ "$#" -gt 0 ]; do case "$1" in --out) out=$2 ;; --jobs-file) jobs=$2 ;; --main) echo "$2" > "$state/$work.main" ;; --at-github) cp "$2" "$state/$work.at-github" ;; esac; shift; done
case "$work" in
    nomachine | busynotests) echo 'OFFBOX none: no machine' >&2; exit 75 ;;
    busy) exec sleep 300 ;;
    norun) exit 2 ;;
    stopped) kill -TERM "$PPID"; exec /bin/sleep 300 ;;
    starting) echo 'boat-pool: starting fake' >&2; /bin/sleep 3 ;;
    silent)
        trap '' TERM
        echo 'boat-pool: started fake (slot s1)' >&2
        exec /bin/sleep 300 ;;
esac
echo 'boat-pool: reused fake (1 start)' >&2
mkdir -p "$out/logs"
nocopy() { printf 'suite-bwrap: /far/%s asks for a writable git copy (suite-sandbox: git-overlay), but bubblewrap cannot mount a writable git copy (installed: x)\n' "$1" > "$out/logs/batch.log"; }
while IFS=$'\t' read -r kind name; do
    if [ "$kind" = lint ]; then
        code=1
        case "$work" in
            lint) printf 'PASS one\nFAIL two (exit 1):\n    foo.sh:2: a finding\nPASS three\nFAIL four (exit 2):\n    another\n' ;;
            lintbroke) printf 'PASS one\nFAIL two (exit 2):\n    cannot evaluate\n' ;;
            lintslow) code=124 ;;
            lintother) code=125; printf 'FAIL two (exit 1):\n    foo.sh:2: a finding\n' ;;
            lintkilled) code=137; printf 'FAIL two (exit 1):\n    foo.sh:2: a finding\n' ;;
            lintlate) code=124; printf 'FAIL two (exit 1):\n    foo.sh:2: a finding\n' ;;
            lintclash) code=2; echo 'the change cannot be merged with main at 0123' ;;
            *) code=0; echo 'PASS one' ;;
        esac > "$out/logs/$name.log"
        if [ "$work" = lintcut ] || [ "$work" = redcut ]; then printf '%s\tcut\t-\t-\tnot finished before the limit\n' "$name"
        elif [ "$code" = 0 ]; then printf '%s\tpass\t0\t-\t\n' "$name"
        else printf '%s\tred\t%s\t-\t\n' "$name" "$code"; fi
    elif [ "$work" = hang ]; then nocopy "$name"; printf '%s\tred\t124\t1\t\n' "$name"
    elif [ "$work" = nocopy ] || [ "$work" = nocopynorun ]; then nocopy "$name"; printf '%s\tred\t1\t1\t\n' "$name"
    elif [ "$work" = othercopy ]; then nocopy scripts/x/test-other.sh; printf '%s\tred\t1\t1\t\n' "$name"
    elif [ "$work" = partly ] && [ "$name" != scripts/x/test-foo.sh ]; then printf '%s\tred\t125\t1\tno log\n' "$name"
    elif [ "$work" = dirty ]; then printf '%s\tred\t125\t1\tthe checkout there was not the head'"'"'s tree: x\n' "$name"
    elif [ "$work" = red ] || [ "$work" = redcut ]; then
        printf '%s\tred\t1\t1\t\n' "$name"
        printf '    | %s (x.log)\n    | expected 2, got 3\n' "$name" > "$out/logs/batch.log"
    else printf '%s\tpass\t0\t1\t\n' "$name"; fi
done < "$jobs" > "$out/verdicts"
FAKE
export HIMMEL_REPO="$t/himmel"
check=$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh

mkdir "$t/seed" && cd "$t/seed" && git init -q && mkdir -p scripts/ci scripts/cr scripts/handover/chief-kit scripts/x &&
    cp -R "$root/scripts/guardrails" "$root/scripts/lib" scripts/ && rm -rf scripts/lib/__pycache__ scripts/lib/test-* &&
    cp "$root/scripts/handover/chief-kit/bucket-gitleaks.sh" scripts/handover/chief-kit/ &&
    cp "$root/scripts/ci/suite-durations.tsv" scripts/ci/ && printf 'scripts/x/test-bar.sh\t200\n' >> scripts/ci/suite-durations.tsv &&
    printf '#!/usr/bin/env bash\necho 1\n' | tee scripts/x/bar.sh > scripts/x/test-bar.sh && mkdir -p scripts/vm/boat && cp scripts/x/bar.sh scripts/vm/boat/boat-run.sh && cp scripts/x/bar.sh scripts/vm/boat/test-boat-run.sh && cp "$root/.gitleaks.toml" "$root/.leak-classes-ignore" . &&
    cat > scripts/ci/run-shell-tests.sh <<'FAKE' &&
#!/usr/bin/env bash
[ "$*" = "--list ." ] && [ "$SUITE_TIER_MODE" = impacted ] && [ -n "$SUITE_CHANGED_SINCE" ] && [ "$SUITE_IMPACTED_FROM_BASE" = "$SUITE_CHANGED_SINCE" ] || exit 2
if [ "${PWD##*/}" = nocopynorun ]; then echo '[SKIP] scripts/x/test-foo.sh -- tier: local'; else echo '[RUN ] scripts/x/test-foo.sh'; fi
FAKE
    echo old > scripts/cr/pr-check-prepublish.sh && git add -f -A && git commit -qm "chore(x): $id start" &&
    git clone -q --bare . "$t/origin.git" || { echo "cannot make the fixture"; exit 2; }

printf 'fix(x): %s the count is right\n' "$id" > "$t/title"
printf '## User summary\n\nThe count on the page is right again. Nothing else changes for you.\n\n## Proof\nBefore: the page showed the wrong count. After: it shows the right one.\n' > "$t/body"
printf 'the count\n' > "$t/badtitle"
printf 'I changed the count.\n' > "$t/badbody"
model='Co-Authored-By: Some Model <noreply@example.com>'
make() {
    git clone -q "$t/origin.git" "$t/$1" && cd "$t/$1" && git checkout -q -b fix/count && mkdir -p scripts/x || exit 2
    printf '#!/usr/bin/env bash\necho 2\n%s\n' "${2:-}" > scripts/x/foo.sh
    printf '#!/usr/bin/env bash\nbash "%s/foo.sh" | grep 2\n' "\$(dirname \"\$0\")" > scripts/x/test-foo.sh
    git add -A && git commit -qm "fix(x): $id the count is right" -m "${3-$model}" || exit 2
}
run() { cd "$t/$1" && bash "$check" check --title-file "${2:-$t/title}" --body-file "${3:-$t/body}" > "$t/$1.out" 2>&1; echo "$?" > "$t/$1.rc"; }
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; [ -z "${3:-}" ] || sed 's/^/    /' "$t/$3.out"; bad=1; fi; }
ended() { [ "$(cat "$t/$1.rc")" = "$2" ]; }
told() { grep -qF -- "$2" "$t/$1.out"; }

key="AKIA$(printf 'Q3EGR7XZ2LWM5TPA')"
make clean
mkdir -p .git/cr-pending/fix && echo owed > .git/cr-pending/fix/count
make secret "key=$key"
make private "cat /home/$(printf 'somebody')/notes.md"
make lint 'cd nowhere'
make lintlate
make lintkilled
for w in lintbroke lintclash lintcut lintslow lintother; do make "$w"; done
for w in notests busynotests; do
    git clone -q "$t/origin.git" "$t/$w" && cd "$t/$w" && git checkout -q -b fix/count && echo more > notes.md && git add -A && git commit -qm "docs(x): $id more notes" -m "$model" || exit 2
done
make red
make redcut
make hang
make dirty
make nocopy
make nocopynorun
make othercopy
make text "" "no model here"
make nomachine
make nochoice
git rm -q scripts/ci/suite-durations.tsv && git commit -qm "test(x): $id no list" -m "$model" || exit 2
make norun
make stopped
make partly
cp scripts/x/test-foo.sh scripts/x/test-two.sh && git add -A && git commit -qm "test(x): $id one more" -m "$model" || exit 2
make silent
make starting
mkdir "$t/quick" && printf '#!/bin/sh\nexec /bin/sleep 0.01\n' > "$t/quick/sleep" && chmod +x "$t/quick/sleep" || exit 2
make long
echo 'echo 2' | tee -a scripts/vm/boat/boat-run.sh >> scripts/x/bar.sh && git commit -qam "fix(x): $id the other count" -m "$model" || exit 2
newer=$(git -C "$t/origin.git" commit-tree "main^{tree}" -p main -m newer) && git -C "$t/origin.git" update-ref refs/heads/main "$newer" || exit 2
runs="long clean secret private lint lintlate lintkilled lintbroke lintclash lintcut lintslow lintother notests busynotests red redcut hang dirty nocopy nocopynorun othercopy nomachine nochoice norun stopped partly"
[ "$#" != 0 ] || { make busy; runs="$runs busy"; }
for w in $runs; do run "$w" & done
run text "$t/badtitle" "$t/badbody" &
if [ "$#" = 0 ]; then PATH="$t/quick:$PATH" run silent & PATH="$t/quick:$PATH" run starting & fi
wait

grep -q owed "$t/clean/.git/cr-pending/fix/count"; say $? "a green check leaves an old mark that a review is owed"
ended clean 0 && told clean GREEN && told clean 'PASS lint' && told clean '1 green on a rented machine'; say $? "a clean change passes" clean
ended long 0 && told long '1 green on a rented machine' && told long 'scripts/x/test-bar.sh (long)' && told long 'scripts/vm/boat/test-boat-run.sh (long)' && told long 'SOME TESTS NOT RUN' && ! told long GREEN; say $? "a long test that is left out is said in the last line" long
[ -f "$t/clean.at-github" ] && [ ! -s "$t/clean.at-github" ] && printf '%s\n' scripts/vm/boat/test-boat-run.sh scripts/x/test-bar.sh | cmp -s - <(sort "$t/long.at-github"); say $? "the rented machine is told which tests GitHub runs instead" long
ended secret 1 && told secret 'FAIL secret-scan'; say $? "a change with a made-up secret is refused" secret
ended private 1 && told private 'FAIL leak-scan'; say $? "a change with a private folder name is refused" private
ended lint 1 && told lint 'FAIL lint: GitHub will refuse' && told lint 'foo.sh:2: a finding' && ! told lint 'PASS one' && ! told lint 'PASS three' && ! told lint ALLOWED; say $? "a red lint is refused and its finding shown" lint
for w in lintlate lintkilled; do
    ended "$w" 1 && told "$w" 'FAIL lint: GitHub will refuse' && told "$w" 'foo.sh:2: a finding' && ! told "$w" ALLOWED; say $? "a finding counts also when a later lint hangs ($w)" "$w"
done
for w in lintbroke lintclash lintcut lintslow lintother; do
    ended "$w" 0 && told "$w" 'NOTE lint: NOT RUN' && told "$w" 'UPLOAD ALLOWED, LINT NOT RUN:' && told "$w" '1 green on a rented machine' && ! told "$w" GREEN; say $? "a lint without an answer is named in the last line ($w)" "$w"
done
told lintclash 'the change cannot be merged with main at 0123'; say $? "the reason is shown" lintclash
ended notests 0 && told notests 'none for a rented machine' && told notests 'PASS lint' && told notests GREEN; say $? "a change without tests is linted too" notests
ended busynotests 0 && told busynotests 'UPLOAD ALLOWED, LINT NOT RUN:' && ! told busynotests 'TESTS NOT RUN'; say $? "without a machine only the missing lint is named for it" busynotests
[ "$(cat "$t/clean.main")" = "$newer" ]; say $? "the lint gets the newest main, also when the branch is older"
[ ! -e "$t/lint.ran" ]; say $? "the lint never starts on this computer"
ended red 1 && told red 'scripts/x/test-foo.sh is red (exit 1)' && told red 'expected 2, got 3'; say $? "a red test is refused and its output shown" red
ended redcut 1 && told redcut 'RED, LINT NOT RUN:' && ! told red 'LINT NOT RUN'; say $? "a red last line names the missing lint too" redcut
ended hang 1 && told hang 'is red (exit 124)'; say $? "a test that hangs is refused" hang
ended dirty 1 && told dirty 'is red (the checkout'; say $? "a test that writes into the checkout is refused" dirty
ended nocopy 0 && told nocopy 'NOT RUN, the rented machine cannot give a writable git copy: scripts/x/test-foo.sh' && told nocopy 'UPLOAD ALLOWED, TESTS NOT RUN' && ! told nocopy GREEN && ! told nocopy 'green on'
say $? "a test that needs a git copy the machine cannot give is named as not run and left to GitHub" nocopy
ended nocopynorun 1 && told nocopynorun 'scripts/x/test-foo.sh is red (exit 1)'; say $? "such a test stays red when GitHub does not run it either" nocopynorun
ended othercopy 1 && told othercopy 'scripts/x/test-foo.sh is red (exit 1)'; say $? "a red test stays red when only another test lacked the git copy" othercopy
ended text 1 && told text 'the title is not' && told text 'User summary' && told text 'the body shows no proof' && told text 'FAIL model-line' && [ ! -e "$t/text.asked" ]
say $? "everything missing in the text is named at once, before a machine is asked" text
ended nomachine 0 && told nomachine 'GitHub runs them on the pull request' && told nomachine 'UPLOAD ALLOWED, TESTS NOT RUN, LINT NOT RUN:' && ! told nomachine GREEN; say $? "without a machine the tests go to GitHub" nomachine
[ "$#" != 0 ] || { ended silent 0 && told silent 'the rented machine gave no answer within ten minutes' && told silent 'TESTS NOT RUN'; say $? "a machine that never answers does not hold the upload" silent; }
[ "$#" != 0 ] || { ended busy 0 && told busy 'no machine was free within a minute' && told busy 'TESTS NOT RUN'; say $? "the check waits a minute at most for a machine" busy; }
[ "$#" != 0 ] || { ended starting 0 && told starting '1 green on a rented machine'; say $? "a machine that is being started may take longer than that" starting; }

left() { [ "$(cat "$t/$1.gates")" = "fix/count $(git -C "$t/$1" rev-parse HEAD) $t/origin.git $2" ]; }
left clean 'small:yes proof:yes' && left secret 'small:no' && left text 'small:no' && left lint 'small:no proof:yes' && left red 'small:yes proof:no' && left lintslow 'small:none proof:yes' && left nomachine 'small:none proof:none' && left notests 'small:yes'
say $? "the small checks and the proof each leave their answer, and a failed write does not stop the check"
ended nochoice 1 && left nochoice 'small:none proof:none' && ended norun 1 && left norun 'small:none proof:none' && ended stopped 143 && left stopped 'small:none proof:none' && ended partly 0 && told partly 'no result there for scripts/x/test-two.sh' && left partly 'small:yes proof:none'
say $? "a check that could not run, was stopped or got only a part of its answers counts neither as yes nor as no"

push() { cd "$t/$1" && printf 'refs/heads/fix/count %s refs/heads/fix/count %s\n' "$(git rev-parse HEAD)" 0000000000000000000000000000000000000000 |
    bash "$root/scripts/hooks/check-cr-before-push.sh" origin "$t/origin.git" > "$t/$1.out" 2>&1; }
push clean; say $? "the push hook lets the checked version through" clean
! push red; say $? "the push hook refuses a version whose check was red" red
cd "$t/clean" || exit 2
tip=$(git rev-parse HEAD)
bash "$check" verify --branch fix/count --tip "$tip" --title-file "$t/title" --body-file "$t/body" > /dev/null; say $? "the record holds for the checked text"
! bash "$check" verify --branch fix/count --tip "$tip" --title-file "$t/title" --body-file "$t/badbody" > /dev/null; say $? "a text changed after the check is refused"
echo more >> scripts/x/more.txt && git add -A && git commit -qm "fix(x): $id more" -m "$model"
! push clean; say $? "the push hook refuses a newer version" clean
exit "$bad"
