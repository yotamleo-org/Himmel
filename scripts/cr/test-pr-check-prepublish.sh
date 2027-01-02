#!/usr/bin/env bash
# Promise: the check before the upload lets a clean change through and refuses a secret, private text, a red test, a red lint, a unit test or a weaker test without a reason and a missing pull request text.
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
mkdir -p "$HOME" "$t/himmel/scripts/cr" "$t/himmel/scripts/state"
ln -s "$root/.github" "$t/himmel/" || exit 2
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2

for f in "$root"/scripts/*; do case "${f##*/}" in cr | state) ;; *) ln -s "$f" "$t/himmel/scripts/" ;; esac; done
cat > "$t/himmel/scripts/cr/pinned-shellcheck.sh" <<'FAKE'
#!/usr/bin/env bash
if [ "${PWD##*/}" = alonebad ]; then echo 'no pip here' >&2; exit 1; fi
mkdir -p "$PWD.pinned" && echo "$PWD.pinned"
FAKE
for f in "$root"/scripts/cr/*; do case "${f##*/}" in pr-check-offbox.sh | pr-check-lint-away.sh | shellcheck-away.sh | pinned-shellcheck.sh) ;; *) ln -s "$f" "$t/himmel/scripts/cr/" ;; esac; done
cat > "$t/himmel/scripts/cr/pr-check-lint-away.sh" <<'FAKE'
#!/usr/bin/env bash
git rev-parse HEAD^2 > "$t/$CASE.sent" && echo "$1" >> "$t/$CASE.sent"
case "$CASE" in
    farclean) echo 'PASS one' ;;
    farred) printf 'PASS one\nFAIL two (exit 1):\n    foo.sh:9: a far finding\n'; exit 1 ;;
    fargone) echo 'mymac gives no answer for the lints: timed out' >&2; exit 75 ;;
    *) exit 3 ;;
esac
FAKE
cat > "$t/himmel/scripts/cr/shellcheck-away.sh" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >> "$t/$CASE.away"
[ "$1" = open ] || exit 0
case "$CASE" in
    lint*) echo 'the mac gives no ShellCheck' >&2; exit 1 ;;
    alone*) exit 3 ;;
esac
mkdir -p "$2" && echo 2 > "$2/places" && echo "$3" > "$t/$CASE.worktree" && echo mac
FAKE
for f in "$root"/scripts/state/*; do [ "${f##*/}" = gates.mjs ] || ln -s "$f" "$t/himmel/scripts/state/"; done
cat > "$t/himmel/scripts/state/gates.mjs" <<'FAKE'
import fs from 'node:fs';
fs.writeFileSync(`${process.cwd()}.gates`, process.argv.slice(2).join(' ').replace(/:\d+(?=[ :]|$)/g, ''));
process.exit(1);
FAKE
cat > "$t/himmel/scripts/cr/pr-check-offbox.sh" <<'FAKE'
#!/usr/bin/env bash
state=$(cd "$(dirname "$0")/../../.." && pwd)
work=${PWD##*/}
if [ "$1" = left-out ]; then [ "$work" != clean ] || echo boat; exit; fi
echo asked > "$state/$work.asked"
while [ "$#" -gt 0 ]; do case "$1" in --out) out=$2 ;; --jobs-file) jobs=$2 ;; --main) echo "$2" > "$state/$work.main" ;; --at-github) cp "$2" "$state/$work.at-github" ;; esac; shift; done
case "$work" in
    guarded | pushed) echo 'OFFBOX none: no result from a test machine (instabox: shared guard policy or barred list denied the change or is unavailable (rule: guard); use the Mac)' >&2; exit 75 ;;
    unpushed) echo 'OFFBOX none: no result from a test machine (boat: admission refused: wallet-empty; instabox: unpublished change to guard or trust files; use the Mac, or ask again after the push)' >&2; exit 75 ;;
    staged | stagedlate)
        echo 'OFFBOX none: the himmel copy in use has changed or staged files: A  amp -> in /x run git restore --staged . (it deletes no file), then git stash if a file is still changed' >&2
        [ "$work" = staged ] || { : > "$state/$work.said"; exec /bin/sleep 300; }
        exit 75 ;;
    nomachine) echo 'OFFBOX none: no machine' >&2; exit 75 ;;
    spent | alone*) echo 'OFFBOX none: no result from a test machine (boat: admission refused: wallet-empty)' >&2; exit 75 ;;
    spentbroke) echo 'OFFBOX none: no result from a test machine (boat: admission refused: wallet-empty; instabox: start unclear)' >&2; exit 75 ;;
    brokeoff) echo 'OFFBOX none: no result from a test machine (boat: the run ended with exit 125)' >&2; exit 75 ;;
    unpublic) echo 'OFFBOX none: the commit 0123 of the himmel copy in use is not public -> in /x switch to a commit that is on GitHub' >&2; exit 75 ;;
    scanned) echo 'OFFBOX none: start refused: gitleaks hit or scan failed; instabox: unpublished change to guard or trust files; use the Mac, or ask again after the push' >&2; exit 75 ;;
    hours) echo 'OFFBOX none: no result from a test machine (boat: admission refused: included-hours)' >&2; exit 75 ;;
    noticket) echo "OFFBOX none: no result from a test machine (boat: this change may not go to Boat: its ticket can't be told)" >&2; exit 75 ;;
    internal) echo 'OFFBOX none: no result from a test machine (boat: boat refused: vm.places keeps internal changes off Boat)' >&2; exit 75 ;;
    fenced) echo 'OFFBOX none: the diff holds the fenced path a/b' >&2; exit 4 ;;
    setoff) echo 'pr-check-offbox: the order boat needs the setting PREPUBLISH_LEFT_OUT, and it is off' >&2; exit 3 ;;
    busy)
        echo again >> "$state/busy.tries"
        if [ "$(wc -l < "$state/busy.tries")" -lt 2 ]; then echo 'OFFBOX none: no result from a test machine (boat: only busy)' >&2; exit 76; fi ;;
    norun) exit 2 ;;
    stopped) kill -TERM "$PPID"; exec /bin/sleep 300 ;;
    starting) echo 'boat-pool: starting fake' >&2; /bin/sleep 3 ;;
    silent)
        trap '' TERM
        echo 'boat-pool: admission refused: wallet-empty' >&2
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
        if [ "$work" = lintcut ]; then printf '%s\tcut\t-\t-\tnot finished before the limit\n' "$name"
        elif [ "$code" = 0 ]; then printf '%s\tpass\t0\t-\t\n' "$name"
        else printf '%s\tred\t%s\t-\t\n' "$name" "$code"; fi
    elif [ "$work" = hang ]; then nocopy "$name"; printf '%s\tred\t124\t1\t\n' "$name"
    elif [ "$work" = nocopy ] || [ "$work" = nocopynorun ]; then nocopy "$name"; printf '%s\tred\t1\t1\t\n' "$name"
    elif [ "$work" = othercopy ]; then nocopy scripts/x/test-other.sh; printf '%s\tred\t1\t1\t\n' "$name"
    elif [ "$work" = partly ] && [ "$name" != scripts/x/test-foo.sh ]; then printf '%s\tred\t125\t1\tno log\n' "$name"
    elif [ "$work" = cutoff ]; then printf '%s\tcut\t-\t-\tnot finished before the limit\n' "$name"
    elif [ "$work" = dirty ]; then printf '%s\tred\t125\t1\tthe checkout there was not the head'"'"'s tree: x\n' "$name"
    elif [ "$work" = red ]; then
        printf '%s\tred\t1\t1\t\n' "$name"
        { printf '    | %s (x.log)\n    | FAIL the count: expected 2, got 3\n' "$name" && seq -f '    | ok %g' 50; } > "$out/logs/batch.log"
        seq -f 'ok %g of another test' 50 > "$out/logs/later.log"
    else printf '%s\tpass\t0\t1\t\n' "$name"; fi
done < "$jobs" > "$out/verdicts"
FAKE
export HIMMEL_REPO="$t/himmel"
check=$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh

mkdir "$t/seed" && cd "$t/seed" && git init -q && mkdir -p scripts/ci scripts/cr scripts/handover/chief-kit scripts/x &&
    cp -R "$root/scripts/guardrails" "$root/scripts/lib" scripts/ && rm -rf scripts/lib/__pycache__ scripts/lib/test-* &&
    cp "$root/scripts/handover/chief-kit/bucket-gitleaks.sh" scripts/handover/chief-kit/ &&
    printf 'check one\ncheck two\n' > scripts/x/test-sum.sh &&
    cp "$root/scripts/ci/suite-durations.tsv" scripts/ci/ && printf 'scripts/x/test-%s.sh\t%s\n' bar 61 foo 50 map 40 zip 1 >> scripts/ci/suite-durations.tsv &&
    for w in map zip; do printf '#!/usr/bin/env bash\necho 1\n' | tee "scripts/x/$w.sh" > "scripts/x/test-$w.sh"; done &&
    printf '#!/usr/bin/env bash\necho 1\n' | tee scripts/x/bar.sh > scripts/x/test-bar.sh && mkdir -p scripts/vm/boat && cp scripts/x/bar.sh scripts/vm/boat/boat-run.sh && cp scripts/x/bar.sh scripts/vm/boat/test-boat-run.sh && cp "$root/.gitleaks.toml" "$root/.leak-classes-ignore" . &&
    cat > scripts/ci/run-shell-tests.sh <<'FAKE' &&
#!/usr/bin/env bash
[ "$*" = "--list ." ] && [ "$SUITE_TIER_MODE" = impacted ] && [ -n "$SUITE_CHANGED_SINCE" ] && [ "$SUITE_IMPACTED_FROM_BASE" = "$SUITE_CHANGED_SINCE" ] || exit 2
if [ "${PWD##*/}" = nocopynorun ]; then echo '[SKIP] scripts/x/test-foo.sh -- tier: local'; else echo '[RUN ] scripts/x/test-foo.sh'; fi
FAKE
    cat > scripts/ci/lint-changed.sh <<'FAKE' &&
#!/usr/bin/env bash
echo "${SHELL_LINT_SKIP_SHELLCHECK:-0}:${4:-all}:${PATH%%:*}" >> "$t/$CASE.lints"
git rev-parse HEAD^1 HEAD^2 > "$t/$CASE.joined"
case "$CASE:${4:-all}" in
    light:all) printf 'PASS one\nFAIL two (exit 1):\n    foo.sh:2: a finding\nPASS three\n'; exit 1 ;;
    tool:all) printf 'FAIL ruff (exit 2):\n    ruff is missing\n'; exit 1 ;;
    clean:shell-lint) echo 'ShellCheck waits for a free place, 30 s so far' >> "${PATH%%:*}/waits"; /bin/sleep 3 ;;
    heavy:shell-lint | alonered:shell-lint) printf 'FAIL shell-lint (exit 1):\n    foo.sh:3: a shell finding\n'; exit 1 ;;
    alonebroke:shell-lint) printf 'FAIL shell-lint (exit 2):\n    cut off\n'; exit 1 ;;
esac
echo PASS
FAKE
    cp "$root/scripts/ci/check-before-after.mjs" scripts/ci/ && mkdir -p .github/workflows &&
    printf 'jobs:\n  x:\n    steps:\n      - with:\n          paths: |\n            shown/**/*.sh\n            !**/test-*\n' > .github/workflows/before-after.yml &&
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
export t SHELL_LINT_SKIP_SHELLCHECK=1
run() { cd "$t/$1" && CASE=$1 bash "$check" "${4:-check}" --title-file "${2:-$t/title}" --body-file "${3:-$t/body}" > "$t/$1.out" 2>&1; echo "$?" > "$t/$1.rc"; }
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
for w in lintbroke lintclash lintcut lintslow lintother light tool heavy alone alonebad alonebroke alonered farclean farred fargone; do make "$w"; done
git clone -q "$t/origin.git" "$t/notests" && cd "$t/notests" && git checkout -q -b fix/count && echo more > notes.md && git add -A && git commit -qm "docs(x): $id more notes" -m "$model" || exit 2
for w in unit unitwhy weak weakwhy; do
    why=""
    case "$w" in unitwhy) why="Unit test, because no command reaches it" ;; weakwhy) why="Weaker test, because the second sum is gone" ;; esac
    make "$w"
    case "$w" in
        unit*) echo 'export const one = 1;' > scripts/x/one.mjs && printf 'import { one } from "./one.mjs";\ntest("one", () => one);\n' > scripts/x/one.test.mjs ;;
        *) echo 'check one' > scripts/x/test-sum.sh ;;
    esac
    git add -A && git commit -qm "test(x): $id the sum" -m "$why" -m "$model" || exit 2
done
for w in shown unasked recorded; do make "$w"; done
for w in shown unasked recorded; do cd "$t/$w" && mkdir -p shown/.hooks && echo 'echo 1' > "shown/.hooks/$([ "$w" != unasked ] || echo test-)a.sh" && git add -A && git commit -qm "fix(x): $id shown" -m "$model" || exit 2; done
mkdir "$t/recording" && printf '{"head":"%s"}\n' "$(git -C "$t/recorded" rev-parse HEAD)" > "$t/recording/record.json"
mkdir -p "$t/recorded/.git/cr-prepublish/fix" && echo earlier > "$t/recorded/.git/cr-prepublish/fix/count" || exit 2
{ cat "$t/body" && printf '\nBefore/after: not needed, because nothing on a page changes.\n'; } > "$t/reasonbody"
make red
make hang
make dirty
make nocopy
make nocopynorun
make othercopy
make text "" "no model here"
for w in nomachine spent spentbroke brokeoff unpublic fenced setoff scanned hours noticket internal cutoff; do make "$w"; done
make staged
make stagedlate
make unpushed
make guarded
make pushed
git push -q origin HEAD:refs/heads/fix/pushed || exit 2
make nochoice
git rm -q scripts/ci/suite-durations.tsv && git commit -qm "test(x): $id no list" -m "$model" || exit 2
make norun
make stopped
make partly
cp scripts/x/test-foo.sh scripts/x/test-two.sh && git add -A && git commit -qm "test(x): $id one more" -m "$model" || exit 2
make order
echo 'echo 2' | tee -a scripts/x/map.sh >> scripts/x/zip.sh && git commit -qam "fix(x): $id two more counts" -m "$model" || exit 2
make silent
make starting
mkdir "$t/quick" && printf '#!/bin/sh\nexec /bin/sleep 0.01\n' > "$t/quick/sleep" && chmod +x "$t/quick/sleep" || exit 2
mkdir "$t/late" && cat > "$t/late/sleep" <<LATE && chmod +x "$t/late/sleep" || exit 2
#!/bin/sh
n=0
while [ ! -e "$t/stagedlate.said" ] && [ "\$n" -lt 600 ]; do /bin/sleep 0.05; n=\$((n + 1)); done
exec /bin/sleep 0.01
LATE
make locked
make held
for w in locked held; do mkdir -p "$t/$w/.git/refs/remotes/origin" && : > "$t/$w/.git/refs/remotes/origin/main.lock" || exit 2; done
sed 's|^rest() .*|rest() { sleep 1; }|' "$root/scripts/cr/pr-check-prepublish.sh" > "$t/himmel/scripts/cr/quick-prepublish.sh" || exit 2
mkdir "$t/counted" && printf '#!/bin/sh\necho "$@" >> "%s/naps"\nexec /bin/sleep "$@"\n' "$t/counted" > "$t/counted/sleep" && chmod +x "$t/counted/sleep" || exit 2
mkdir "$t/unlock" && printf '#!/bin/sh\nrm -f "%s"\nexec /bin/sleep "$@"\n' "$t/locked/.git/refs/remotes/origin/main.lock" > "$t/unlock/sleep" && chmod +x "$t/unlock/sleep" || exit 2
make long
echo 'echo 2' | tee -a scripts/vm/boat/boat-run.sh >> scripts/x/bar.sh && git commit -qam "fix(x): $id the other count" -m "$model" || exit 2
newer=$(git -C "$t/origin.git" commit-tree "main^{tree}" -p main -m newer) && git -C "$t/origin.git" update-ref refs/heads/main "$newer" || exit 2
runs="long clean secret private lint lintlate lintkilled lintbroke lintclash lintcut lintslow lintother light tool heavy alone alonebad alonebroke alonered farclean farred fargone notests red hang dirty nocopy nocopynorun othercopy nomachine spent spentbroke brokeoff unpublic fenced setoff scanned hours noticket internal cutoff staged unpushed guarded pushed nochoice norun stopped partly"
[ "$#" != 0 ] || make busy
for w in $runs; do run "$w" & done
for w in unit unitwhy weak weakwhy; do run "$w" & done
run text "$t/badtitle" "$t/badbody" &
run order &
for w in shown unasked; do run "$w" "" "" small & done
(cd "$t/recorded" && CASE=recorded bash "$check" small --title-file "$t/title" --body-file "$t/body" --recording "$t/recording" > "$t/recorded.out" 2>&1; echo "$?" > "$t/recorded.rc") &
PATH="$t/unlock:$PATH" run locked &
PATH="$t/quick:$PATH" run held &
PATH="$t/late:$PATH" check=$HIMMEL_REPO/scripts/cr/quick-prepublish.sh run stagedlate &
if [ "$#" = 0 ]; then
    PATH="$t/counted:$PATH" run busy &
    for w in silent starting; do PATH="$t/quick:$PATH" check=$HIMMEL_REPO/scripts/cr/quick-prepublish.sh run "$w" & done
fi
wait

grep -q owed "$t/clean/.git/cr-pending/fix/count"; say $? "a green check leaves an old mark that a review is owed"
ended clean 0 && told clean GREEN && told clean 'PASS lint' && told clean '1 green on a rented machine'; say $? "a clean change passes" clean
ended unasked 0 && told unasked 'SMALL CHECKS GREEN' && [ ! -e "$t/unasked.asked" ] && [ ! -e "$t/unasked.away" ] && [ ! -e "$t/unasked.gates" ] && [ ! -e "$t/unasked/.git/cr-prepublish/fix/count" ]; say $? "the small checks rent no machine and give no permission to upload" unasked
grep -qx earlier "$t/recorded/.git/cr-prepublish/fix/count"; say $? "the small checks leave an earlier permission alone" recorded
ended shown 1 && told shown 'FAIL before-after: shown/.hooks/a.sh changes'; say $? "a missing before and after is said before the reviews" shown
ended unasked 0 && ended recorded 0 && told recorded 'PASS before-after'; say $? "it is not asked for a test, and a recording of this version is enough" recorded
run shown "" "$t/reasonbody" small; ended shown 0; say $? "a line with the reason is enough too" shown
told clean 'NOTE lint: ShellCheck waits for a free place, 30 s so far'; say $? "a ShellCheck that waits says so while it waits" clean
ended long 0 && told long '1 green on a rented machine' && told long 'scripts/x/test-bar.sh (long)' && told long 'scripts/vm/boat/test-boat-run.sh (long)' && told long 'SOME TESTS NOT RUN' && ! told long GREEN; say $? "a long test that is left out is said in the last line" long
[ -f "$t/clean.at-github" ] && [ ! -s "$t/clean.at-github" ] && printf '%s\n' scripts/vm/boat/test-boat-run.sh scripts/x/test-bar.sh | cmp -s - <(sort "$t/long.at-github"); say $? "the rented machine is told which tests GitHub runs instead" long
ended locked 0 && told locked GREEN; say $? "a fetch that another worktree blocks for a moment is tried again" locked
ended held 2 && told held 'cannot fetch main' && ! told held ALLOWED && ! told held GREEN; say $? "a main that cannot be fetched gives no permission" held
ended secret 1 && told secret 'FAIL secret-scan'; say $? "a change with a made-up secret is refused" secret
ended private 1 && told private 'FAIL leak-scan'; say $? "a change with a private folder name is refused" private
ended unit 1 && told unit 'no reason given: scripts/x/one.test.mjs:2' && grep -qxF '  Unit test, because <reason>' "$t/unit.out" && [ ! -e "$t/unit.asked" ]; say $? "a new unit test without a reason is refused, with the line to add" unit
ended weak 1 && told weak 'no reason given: scripts/x/test-sum.sh: ' && grep -qxF '  Weaker test, because <reason>' "$t/weak.out" && [ ! -e "$t/weak.asked" ]; say $? "so is a test that lost a check" weak
ended unitwhy 0 && ended weakwhy 0 && told weakwhy 'PASS test-reasons'; say $? "with the line both pass" weakwhy
ended lint 1 && told lint 'FAIL lint: GitHub will refuse' && told lint 'foo.sh:2: a finding' && ! told lint 'PASS one' && ! told lint 'PASS three' && ! told lint ALLOWED; say $? "a red lint is refused and its finding shown" lint
for w in lintlate lintkilled; do
    ended "$w" 1 && told "$w" 'FAIL lint: GitHub will refuse' && told "$w" 'foo.sh:2: a finding' && ! told "$w" ALLOWED; say $? "a finding counts also when a later lint hangs ($w)" "$w"
done
for w in lintbroke lintclash lintcut lintslow lintother; do
    ended "$w" 1 && told "$w" 'ShellCheck has NOT RUN, and the upload waits for it: the mac gives no ShellCheck; ' && ! told "$w" ALLOWED && ! told "$w" GREEN; say $? "without an answer of ShellCheck there is no upload ($w)" "$w"
done
ended light 1 && told light 'foo.sh:2: a finding' && ! told light 'PASS one' && [ ! -e "$t/light.asked" ] && [ ! -e "$t/light.away" ]; say $? "a light lint that is red stops the check before any machine is asked" light
ended tool 1 && told tool 'ruff is missing' && [ ! -e "$t/tool.asked" ]; say $? "a missing tool stops it too and is named" tool
ended heavy 1 && told heavy 'foo.sh:3: a shell finding' && [ ! -e "$t/heavy.asked" ]; say $? "a finding of ShellCheck on the other machine stops it before a machine is rented" heavy
[ "$(cut -d: -f1,2 "$t/clean.lints" | paste -sd ' ' -)" = '1:all 0:shell-lint' ] && grep -q '/away$' "$t/clean.lints" && [ "$(paste -sd ' ' "$t/clean.away")" = 'open close' ] && [ "$(sed 's#.*/##' "$t/clean.worktree")" = clean ]; say $? "the light lints run here, ShellCheck on the other machine, which is told the worktree, and its copy is removed"
[ "$(cat "$t/heavy.worktree")" = "" ] && told heavy FAIL; say $? "without the permission to rent the worktree is not offered" heavy
ended alone 0 && told alone 'PASS lint' && grep -q '^0:shell-lint:.*/alone\.pinned$' "$t/alone.lints"; say $? "without another machine ShellCheck runs here, in the pinned version" alone
ended alonered 1 && told alonered 'foo.sh:3: a shell finding' && [ ! -e "$t/alonered.asked" ]; say $? "a finding of it stops the check before a machine is rented" alonered
ended alonebad 1 && told alonebad 'the upload waits for it' && told alonebad 'no pip here'; say $? "and without that version there is no upload" alonebad
ended alonebroke 1 && told alonebroke 'ShellCheck broke off (here)' && told alonebroke 'cut off'; say $? "a ShellCheck that breaks off is no pass" alonebroke
ended farclean 0 && told farclean 'PASS lint' && ! grep -q :all "$t/farclean.lints" && grep -q '^0:shell-lint' "$t/farclean.lints" && [ "$(cat "$t/farclean.sent")" = "$(git -C "$t/farclean" rev-parse HEAD; echo "$t/origin.git")" ]; say $? "light lints that are clean on the own machine do not run here again" farclean
ended farred 1 && told farred 'foo.sh:9: a far finding' && ! told farred 'PASS one' && [ ! -e "$t/farred.lints" ] && [ ! -e "$t/farred.away" ]; say $? "a finding there is refused and shown like one from here" farred
ended fargone 0 && told fargone 'NOTE lint: mymac gives no answer for the lints: timed out; they run here' && grep -q '^1:all' "$t/fargone.lints"; say $? "without an answer from there the lints run here, and the check says so" fargone
ended secret 1 && ended private 1 && [ -e "$t/clean.sent" ] && ! [ -e "$t/secret.sent" ] && ! [ -e "$t/private.sent" ]; say $? "a change with a secret or private text does not go to the own machine" secret
! told clean 'they run here'; say $? "without an own machine the check says nothing about one" clean
told lintclash 'the change cannot be merged with main at 0123'; say $? "the reason is shown" lintclash
ended notests 0 && told notests 'none for a rented machine' && told notests 'PASS lint' && told notests GREEN && [ ! -e "$t/notests.asked" ]; say $? "a change without tests is linted too, and rents no machine" notests
[ "$(cat "$t/clean.main")" = "$newer" ] && [ "$(paste -sd ' ' "$t/clean.joined")" = "$newer $(git -C "$t/clean" rev-parse HEAD)" ]; say $? "the lint gets the newest main, also when the branch is older, here and on the rented machine"
ended red 1 && told red 'scripts/x/test-foo.sh is red (exit 1)' && told red 'expected 2, got 3' && ! told red 'of another test'; say $? "a red test is refused and its own output shown, not another test's" red
ended hang 1 && told hang 'is red (exit 124)'; say $? "a test that hangs is refused" hang
ended dirty 1 && told dirty 'is red (the checkout'; say $? "a test that writes into the checkout is refused" dirty
ended nocopy 0 && told nocopy 'NOT RUN, the rented machine cannot give a writable git copy: scripts/x/test-foo.sh' && told nocopy 'UPLOAD ALLOWED, TESTS NOT RUN' && ! told nocopy GREEN && ! told nocopy 'green on' && tail -n 1 "$t/nocopy.out" | grep -F 'GitHub runs these tests: 1 without a writable git copy there' > /dev/null
say $? "a test that needs a git copy the machine cannot give is named as not run and left to GitHub" nocopy
ended nocopynorun 1 && told nocopynorun 'scripts/x/test-foo.sh is red (exit 1)'; say $? "such a test stays red when GitHub does not run it either" nocopynorun
ended othercopy 1 && told othercopy 'scripts/x/test-foo.sh is red (exit 1)'; say $? "a red test stays red when only another test lacked the git copy" othercopy
ended text 1 && told text 'the title is not' && told text 'User summary' && told text 'the body shows no proof' && told text 'FAIL model-line' && [ ! -e "$t/text.asked" ]
say $? "everything missing in the text is named at once, before a machine is asked" text
last() { tail -n 1 "$t/$1.out" | grep -F -- "$2" > /dev/null; }
refused() { ended "$1" 1 && last "$1" "; tests: NOT RUN, and the upload waits for them: $2" && last "$1" 'run this check again' && ! told "$1" 'UPLOAD ALLOWED'; }
allowed() { ended "$1" 0 && last "$1" 'UPLOAD ALLOWED, TESTS NOT RUN:' && last "$1" "GitHub runs these tests: $2" && ! told "$1" GREEN; }
refused nomachine 'no machine ->'; say $? "a reason the check does not know refuses the upload and stands in the last line" nomachine
refused brokeoff 'no result from a test machine (boat: the run ended with exit 125)'; say $? "a run that broke off refuses it" brokeoff
refused spentbroke 'no result from a test machine (boat: admission refused: wallet-empty; instabox: start unclear)'; say $? "also when another machine had no start left" spentbroke
refused unpublic 'the commit 0123 of the himmel copy in use is not public -> in /x switch to a commit that is on GitHub, and run'; say $? "a copy in use on an unpublished commit refuses it and says what clears it" unpublic
allowed spent 'no result from a test machine (boat: admission refused: wallet-empty)' && last spent 'say so in the pull request in one line'; say $? "without a start or money left GitHub runs the tests, and the pull request has to say so" spent
refused scanned 'start refused: gitleaks hit or scan failed'; say $? "a secret that the machine's own scan finds refuses it, whatever else was said" scanned
refused noticket "no result from a test machine (boat: this change may not go to Boat: its ticket can't be told) -> name its ticket in the branch"; say $? "a change whose ticket nobody can tell is refused and told what to name" noticket
allowed hours 'no result from a test machine (boat: admission refused: included-hours)' && last hours 'say so in the pull request'; say $? "used-up hours count as no start left" hours
allowed internal 'no result from a test machine (boat: boat refused: vm.places keeps internal changes off Boat)'; say $? "GitHub runs the tests of a change the settings keep off the machines" internal
allowed cutoff '1 not finished before the limit'; say $? "a test that the machine's time limit cut off is left to GitHub with that reason" cutoff
allowed fenced 'the diff holds the fenced path a/b' && ! last fenced 'say so'; say $? "GitHub runs the tests of a change no rented machine may take" fenced
allowed setoff 'pr-check-offbox: the order boat needs the setting'; say $? "a user without rented machines still gets through" setoff
last long 'GitHub runs these tests: 2 too long'; say $? "the last line says that long tests are left to GitHub" long
for w in staged stagedlate; do
    ended "$w" 1 && told "$w" 'FAIL tests: NOT RUN, and the upload waits for them: the himmel copy in use has changed or staged files: A  amp -> in /x run git restore --staged .' && ! told "$w" 'UPLOAD ALLOWED'; say $? "changed or staged files in the copy in use stop the upload, with their names and what clears it ($w)" "$w"
done
ended unpushed 0 && told unpushed 'UPLOAD ALLOWED FOR THE BRANCH ALONE, TESTS NOT RUN: push it, open no pull request, and run this check again' && ! told spent 'BRANCH ALONE' && last unpushed 'ask again after the push'; say $? "a change the machine takes only after the push is told to push the branch and ask again" unpushed
told guarded 'BRANCH ALONE' && ended pushed 0 && ! told pushed 'BRANCH ALONE' && told pushed 'UPLOAD ALLOWED, TESTS NOT RUN:'; say $? "so is one the guard policy refuses, but not when it is pushed already" pushed
told unpushed 'NOTE tests: this change starts scripts/x/test-foo.sh'; say $? "the tests of the change are named before a machine is asked" unpushed
told order 'this change starts scripts/x/test-foo.sh scripts/x/test-zip.sh scripts/x/test-map.sh'; say $? "a test that the change touches starts first, then the shortest, so that the end of the time takes the fewest" order
[ "$#" != 0 ] || { refused silent 'the rented machine gave no answer within ten minutes'; say $? "a request that never ends refuses the upload" silent; }
[ "$#" != 0 ] || { ended busy 0 && told busy 'every rented machine is busy' && last busy GREEN && [ "$(wc -l < "$t/busy.tries")" -eq 2 ]; say $? "a check that finds every machine busy waits and asks again" busy; }
[ "$#" != 0 ] || { ended busy 0 && [ ! -e "$t/counted/naps" ]; say $? "the check starts nothing while it waits for a machine"; }
[ "$#" != 0 ] || { ended starting 0 && told starting '1 green on a rented machine'; say $? "a machine that is being started may take longer than that" starting; }

left() { [ "$(cat "$t/$1.gates")" = "fix/count $(git -C "$t/$1" rev-parse HEAD) $t/origin.git $2" ]; }
left clean 'small:yes proof:yes' && left secret 'small:no:secret' && left text 'small:no:text' && left lint 'small:no:lint proof:yes' && left red 'small:yes proof:no' && left lintslow 'small:none proof:yes' && left light 'small:no:lint' && left tool 'small:none' && left nomachine 'small:yes proof:none' && left notests 'small:yes'
say $? "the small checks and the proof each leave their answer, and a failed write does not stop the check"
ended nochoice 1 && left alonebad 'small:none proof:none' && left nochoice 'small:yes proof:none' && ended norun 1 && left norun 'small:yes proof:none' && ended stopped 143 && left stopped 'small:yes proof:none' && refused partly 'the run broke off for scripts/x/test-two.sh' && left partly 'small:yes proof:none'
say $? "a check that could not run, was stopped or got only a part of its answers counts neither as yes nor as no"

push() { cd "$t/$1" && printf 'refs/heads/fix/count %s refs/heads/fix/count %s\n' "$(git rev-parse HEAD)" 0000000000000000000000000000000000000000 |
    bash "$root/scripts/hooks/check-cr-before-push.sh" origin "$t/origin.git" > "$t/$1.out" 2>&1; }
push clean; say $? "the push hook lets the checked version through" clean
! push red; say $? "the push hook refuses a version whose check was red" red
cd "$t/clean" || exit 2
tip=$(git rev-parse HEAD)
bash "$check" verify --branch fix/count --tip "$tip" --title-file "$t/title" --body-file "$t/body" > /dev/null; say $? "the record holds for the checked text"
branch_alone() { cd "$t/unpushed" && bash "$check" verify --branch fix/count --tip "$(git rev-parse HEAD)" "$@" > "$t/unpushed.out" 2>&1; }
branch_alone && ! branch_alone --record-only && told unpushed 'its tests have not run'; say $? "a record for the branch alone lets the push through and no pull request" unpushed
cd "$t/clean" && bash "$check" verify --branch fix/count --tip "$tip" --record-only > /dev/null; say $? "a record with tested tests lets the pull request open"
! bash "$check" verify --branch fix/count --tip "$tip" --title-file "$t/title" --body-file "$t/badbody" > /dev/null; say $? "a text changed after the check is refused"
sed '1s/3/2/' .git/cr-prepublish/fix/count > "$t/old" && cp "$t/old" .git/cr-prepublish/fix/count
! bash "$check" verify --branch fix/count --tip "$tip" > /dev/null; say $? "a record from before the lint was needed does not hold"
echo more >> scripts/x/more.txt && git add -A && git commit -qm "fix(x): $id more" -m "$model"
! push clean; say $? "the push hook refuses a newer version" clean
exit "$bad"
