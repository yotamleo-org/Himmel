#!/usr/bin/env bash
# selector: names run-shell-tests.sh pr-check-offbox-checkout.sh
# Promise: a suite that writes into the checkout voids its own result only, and the next suite finds the checkout as it was
# shellcheck disable=SC2016  # fixture suite bodies are single-quoted on purpose: their $vars must stay literal
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$RST_FIXTURE_DIR/../lib/fixture-tempdir.sh"

GUARD="$RST_FIXTURE_DIR/../../scripts/cr/pr-check-offbox-checkout.sh"
SB="$(fixture_mktemp_dir)" || exit 1
M="$SB/run.manifest"
trap 'rm -rf "$SB" "$SUITE_LOCK_SANDBOX"' EXIT
: > "$SB/deny.txt"
tiers=""

repo() {
    R="$SB/$1" E="$SB/$1.ev"
    rm -f "$M"
    mkdir -p "$R" "$E" || exit 1
    (fixture_enter_git_init_dir "$R" && git init -q && git checkout -q -b offbox) || exit 1
    mkdir "$R/scripts" "$R/suites" && cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$R/scripts/" || exit 1
    echo kept > "$R/suites/tracked" || exit 1
}
suite() {
    printf '#!/usr/bin/env bash\nR=%q E=%q\n%s\n%s\n' "$R" "$E" \
        'await() { for _ in {1..300}; do [ ! -e "$E/$1" ] || return 0; sleep 0.1; done; return 1; }' "$2" > "$R/suites/test-$1.sh"
}
commit() { git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@localhost commit -qm base || exit 1; }
seeing_guard() {
    printf '#!/usr/bin/env bash\nbash %q "$@"\nrc=$?\n[ "$1 $rc" != "check 1" ] || : > %q\nexit "$rc"\n' "$GUARD" "$E/seen" > "$SB/guard-seeing" || exit 1
}
run() {
    local jobs=$1 guard=$2
    out=$(cd "$R" && env -u SUITE_TIER_MODE XDG_CONFIG_HOME="$SB/xdg" SUITE_SANDBOX=off SUITE_JOBS="$jobs" SUITE_PARALLEL_DENY="$SB/deny.txt" SUITE_MANIFEST="$M" \
        SUITE_CHECKOUT_GUARD="$guard" ${tiers:+"SUITE_TIERS_TSV=$tiers"} bash "$R/scripts/ci/run-shell-tests.sh" "$R/suites" 2>&1)
    rc=$?
}
says() { if grepq "$out" -F -- "$2"; then pass "$1"; else fail "$1 (no: $2)"; printf '%s\n' "$out" | tail -n 30; fi; }
row() { if grep -Fxq -- "$2" "$M"; then pass "$1"; else fail "$1 (manifest: $(tr '\n' ' ' < "$M"))"; fi; }
ended() { if [ "$rc" = "$2" ]; then pass "$1"; else fail "$1 (rc=$rc)"; printf '%s\n' "$out" | tail -n 30; fi; }
as_sent() {
    local status
    if status=$(git -C "$R" status --porcelain --untracked-files=all) && [ -z "$status" ] && [ "$(cat "$R/suites/tracked")" = kept ]; then pass "$1"; else fail "$1"; fi
}

writes='echo left > "$R/suites/stray"; echo changed > "$R/suites/tracked"'
clean='[ ! -e "$R/suites/stray" ] && [ "$(cat "$R/suites/tracked")" = kept ]'

repo serial
suite a-writes "$writes"
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G1 the run is red for the suite that wrote" 1
says "G1 the writer is named" "[CHECKOUT] $R/suites/test-a-writes.sh"
row "G1 the writer's result is not a pass" "ran 1 suites/test-a-writes.sh"
row "G1 the next suite finds the checkout as it was and passes" "ran 0 suites/test-b-reads.sh"
as_sent "G1 the checkout is put back"

repo parallel
suite a-writes "$writes"'; : > "$E/wrote"'
suite b-reads 'await wrote; '"$clean"
commit
run 3 "$GUARD"
ended "G2 with suites at once the run is red for the writer" 1
row "G2 the writer is found by running it alone" "ran 1 suites/test-a-writes.sh"
row "G2 the suite that ran beside it is run again and passes" "ran 0 suites/test-b-reads.sh"
says "G2 the pass lines and the summary agree" " PASS: 1"
says "G2 the suites that ran at once were run again" "run again, one at a time"
says "G2 a held red that came out green is named" "suites/test-b-reads.sh — red or a second try beside a writer, and green on its run again"
as_sent "G2 the checkout is put back"

repo flakes-again
suite a-writes "$writes"'; : > "$E/wrote"'
suite b-flakes 'await wrote; '"$clean"' || exit 1; if [ ! -e "$E/failed" ]; then : > "$E/failed"; exit 1; fi'
commit
run 3 "$GUARD"
ended "G27 a held suite that needs a second try alone keeps the run red" 1
row "G27 its second try is no pass" "ran 1 suites/test-b-flakes.sh"
if grepq "$out" -F "green on its run again"; then fail "G27 it is not called green"; else pass "G27 it is not called green"; fi

repo next
suite a-writes "$writes"'; : > "$E/wrote"'
suite b-waits 'await wrote'
suite c-reads "$clean"
printf '%s\n' 'suite_bwrap_decide() { echo bwrap; }' 'suite_bwrap_prepare_tmp() { :; }' 'suite_bwrap_argv() { SUITE_BWRAP_ARGV=(env); }' >> "$R/scripts/lib/suite-bwrap.sh" || exit 1
commit
run 2 "$GUARD"
ended "G3 in a sandbox the run is red for the writer" 1
row "G3 the suite that waited for the runs again still runs" "ran 0 suites/test-c-reads.sh"
says "G3 no other suite is red" " PASS: 2"

repo first
suite a-writes-first 'if [ ! -e "$E/ran" ]; then : > "$E/ran"; '"$writes"'; fi'
commit
run 1 "$GUARD"
ended "G13 a suite that writes on its first try only is red" 1
row "G13 it is not run again into a pass" "ran 1 suites/test-a-writes-first.sh"

repo quarantine
suite a-writes "$writes"
commit
printf 'suites/test-a-writes.sh\tquarantine\tfixture\n' > "$SB/tiers.tsv"
tiers=$SB/tiers.tsv
run 1 "$GUARD"
tiers=""
ended "G14 a quarantined suite that writes still turns the run red" 1

repo second
suite a-flakes-beside 'await wrote; if [ ! -e "$E/failed" ]; then : > "$E/failed"; exit 1; fi'
suite b-cleans-up 'echo x > "$R/suites/stray"; : > "$E/wrote"; await seen; rm -f "$R/suites/stray"'
commit
seeing_guard
run 3 "$SB/guard-seeing"
ended "G15 a second try beside a writer that cleans up after itself is not run away" 2
says "G15 the stop names the suite" "suites/test-a-flakes-beside.sh was red or a second try"

repo gone
suite a-deletes-once 'if [ ! -e "$E/ran" ]; then : > "$E/ran"; git -C "$R" update-ref -d refs/heads/offbox; fi'
suite b-waits 'await ran'
commit
run 3 "$GUARD"
ended "G16 a look that gives no answer after suites that ran at once stops the run" 2
says "G16 the stop says why" "cannot be read after the suites that ran at once"

repo silent
printf '#!/usr/bin/env bash\nif [ "$1" = check ] && [ -e %q ]; then rm -f %q; exit 2; fi\nexec bash %q "$@"\n' "$E/mute" "$E/mute" "$GUARD" > "$SB/guard-mute" || exit 1
suite a-reads ': > "$E/mute"'
suite b-reads "$clean"
commit
run 1 "$SB/guard-mute"
ended "G17 no answer to the look after a suite alone, the restore succeeding, turns the run red" 1
row "G17 the suite does not count as a pass" "ran 1 suites/test-a-reads.sh"
row "G17 the run goes on" "ran 0 suites/test-b-reads.sh"

repo norestore
printf '#!/usr/bin/env bash\n[ "$1" != restore ] || [ ! -e %q ] || exit 2\nexec bash %q "$@"\n' "$E/mute" "$GUARD" > "$SB/guard-stuck" || exit 1
suite a-writes ': > "$E/mute"; '"$writes"
commit
run 1 "$SB/guard-stuck"
ended "G19 no answer to the restore after a suite alone stops the run" 2
if grep -Fxq "ran 0 suites/test-a-writes.sh" "$M" 2>/dev/null; then fail "G19 the suite does not count as a pass"; else pass "G19 the suite does not count as a pass"; fi

repo rewrites
cp "$GUARD" "$SB/guard-copy" || exit 1
suite a-rewrites 'printf "#!/usr/bin/env bash\nexit 0\n" > '"$(printf '%q' "$SB/guard-copy")"'; '"$writes"
commit
run 1 "$SB/guard-copy"
ended "G18 a suite that rewrites the guard's file is still seen writing" 1
row "G18 its result is not a pass" "ran 1 suites/test-a-rewrites.sh"

repo branch
suite a-switches 'git -C "$R" checkout -q -b elsewhere'
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G6 a suite that only switches the branch stops the run" 2
says "G6 the stop says why" "cannot be put back"

repo linked
suite a-links 'mv "$R" "$R.moved" && ln -s "$R.moved" "$R"'
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G7 a checkout swapped for a link stops the run" 2
says "G7 the stop says why" "cannot be put back"

repo once
suite a-writes-once 'if [ ! -e "$E/ran" ]; then : > "$E/ran"; '"$writes"'; fi; : > "$E/wrote"'
suite b-waits 'await wrote'
commit
run 3 "$GUARD"
ended "G8 a write that no suite repeats alone stops the run" 2
says "G8 the stop says why" "no suite repeated it alone"

repo many
suite a-writes-many 'for i in $(seq 10 39); do echo x > "$R/suites/w$i"; done; : > "$E/many"'
suite b-writes-once 'if [ ! -e "$E/ran" ]; then : > "$E/ran"; echo x > "$R/suites/z-once"; fi; await many'
commit
run 3 "$GUARD"
ended "G9 a write listed after many others and not repeated stops the run" 2
says "G9 the stop names it" "suites/z-once was written and no suite repeated it alone"

repo moved
mkdir "$SB/outside" && echo mine > "$SB/outside/mine" || exit 1
suite a-moves-tree 'git -C "$R" config core.worktree '"$(printf '%q' "$SB/outside")"
suite b-writes "$writes"
commit
run 1 "$GUARD"
if [ "$(cat "$SB/outside/mine" 2>/dev/null)" = mine ] && [ ! -e "$SB/outside/suites" ]; then pass "G10 a moved work tree leaves the other folder alone"; else fail "G10 a moved work tree leaves the other folder alone"; fi

repo mute
suite a-reads 'true'
commit
run 1 "$SB/no-such-guard"
ended "G11 a guard that gives no answer runs no suite" 2
says "G11 the stop says why" "gave no answer"

repo cleans
suite a-fails-beside 'await wrote; [ ! -e "$R/suites/stray" ]'
suite b-cleans-up 'echo x > "$R/suites/stray"; : > "$E/wrote"; await seen; rm -f "$R/suites/stray"'
commit
seeing_guard
run 3 "$SB/guard-seeing"
ended "G12 a red result beside a writer that cleans up after itself is not run away" 2
says "G12 the stop names the suite" "suites/test-a-fails-beside.sh was red or a second try"

repo ignores
suite a-ignores 'mkdir -p '"$(printf '%q' "$SB/xdg/git")"' && echo "*" > '"$(printf '%q' "$SB/xdg/git/ignore")"'; echo left > "$R/suites/stray"'
commit
run 1 "$GUARD"
rm -rf "$SB/xdg"
row "G20 a write is seen after a suite told git to ignore every file" "ran 1 suites/test-a-ignores.sh"

repo silent-once
printf '#!/usr/bin/env bash\nif [ "$1" = check ] && [ -e %q ]; then rm -f %q; exit 2; fi\nexec bash %q "$@"\n' "$E/mute" "$E/mute" "$GUARD" > "$SB/guard-mute-once" || exit 1
suite a-reads ': > "$E/mute"'
suite b-reads "$clean"
commit
run 3 "$SB/guard-mute-once"
ended "G21 one look without an answer after suites that ran at once stops the run" 2
says "G21 the stop says why" "cannot be read after the suites that ran at once"

repo hides
suite a-hides 'git -C "$R" update-index --assume-unchanged suites/tracked; '"$writes"
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G22 a hidden write beside a visible one stops the run" 2
says "G22 the stop names the hidden write" "hide: suites/tracked"
if [ "$(cat "$R/suites/tracked")" = changed ]; then pass "G22 the hidden write is still there to be found"; else fail "G22 the hidden write is still there to be found"; fi

repo outer/inner
suite a-drops-git 'mv "$R/.git" "$E/git"'
commit
mkdir "$SB/around" && (fixture_enter_git_init_dir "$SB/around" && git init -q && git checkout -q -b offbox && echo sent > theirs && git add theirs &&
    git -c user.name=t -c user.email=t@localhost commit -qm outer && git fetch -q "$R" offbox && mv .git "$SB/outer/.git" && echo edited > "$SB/outer/theirs") || exit 1
tip=$(git -C "$SB/outer" rev-parse HEAD) || exit 1
run 1 "$GUARD"
ended "G23 a checkout without its repository stops the run" 2
if [ "$(cat "$SB/outer/theirs")" = edited ] && [ "$(git -C "$SB/outer" rev-parse HEAD)" = "$tip" ]; then pass "G23 the repository around it is left alone"; else fail "G23 the repository around it is left alone"; fi

for way in file link; do
    repo "elsewhere-$way"
    if [ "$way" = file ]; then
        suite a-points-away 'mv "$R/.git" "$E/git"; printf "gitdir: %s\n" "$E/other/.git" > "$R/.git"'
    else
        suite a-points-away 'mv "$R/.git" "$E/git"; ln -s "$E/other/.git" "$R/.git"'
    fi
    commit
    git clone -q "$R" "$E/other" && echo staged > "$E/other/suites/tracked" && git -C "$E/other" add suites/tracked && : > "$E/other/.git/index.lock" || exit 1
    run 1 "$GUARD"
    ended "G24 a checkout that points to another repository by a $way stops the run" 2
    if [ "$(git -C "$E/other" diff --cached --name-only)" = suites/tracked ] && [ -e "$E/other/.git/index.lock" ]; then pass "G24 by a $way: the other repository keeps its staged change and its lock"; else fail "G24 by a $way: the other repository keeps its staged change and its lock"; fi
done

repo locked
suite a-leaves-a-lock "$writes"'; : > "$R/.git/index.lock"'
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G26 a write beside a lock that a stopped git left is red for the writer" 1
row "G26 the next suite finds the checkout as it was and passes" "ran 0 suites/test-b-reads.sh"
as_sent "G26 the checkout is put back"

repo staged
suite a-stages-and-hides 'echo staged > "$R/suites/tracked"; git -C "$R" add suites/tracked; git -C "$R" update-index --assume-unchanged suites/tracked; echo later > "$R/suites/tracked"'
suite b-reads "$clean"
commit
run 1 "$GUARD"
ended "G25 a write hidden behind a staged one stops the run" 2
says "G25 the stop names the hidden write" "hide: suites/tracked"
if [ "$(cat "$R/suites/tracked")" = later ]; then pass "G25 the hidden write is still there to be found"; else fail "G25 the hidden write is still there to be found"; fi

repo off
suite a-writes "$writes"
suite b-reads "$clean"
commit
run 1 ""
row "G4 without a guard a writer is not looked for" "ran 0 suites/test-a-writes.sh"

repo dirty
suite a-reads 'true'
commit
echo mine > "$R/suites/mine"
run 1 "$GUARD"
says "G5 a checkout that is not clean at the start is left alone" "not clean at the start"
if [ -e "$R/suites/mine" ]; then pass "G5 nothing of it is removed"; else fail "G5 nothing of it is removed"; fi

rst_tally
