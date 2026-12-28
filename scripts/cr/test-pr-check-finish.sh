#!/usr/bin/env bash
# Promise: pr-check-finish.sh records the model's verdict files, gates on orphans, blocking verdicts, impacted suites and threads, and clears the marker only through the chokepoint of the himmel_dir the anchor's context names, refusing a stale, dirty or unpushed head.
# Layer: shell behaviour suite against a bare origin, a work clone and call-logging stubs. Nearest test: test-pr-check-run.sh runs the step scripts one by one, never the finish gates or exits 20 and 21, so it cannot hold this promise.
# Seen failing: cr="$himmel_dir/scripts/cr" mutated to cr="$PWD/scripts/cr" turns the tamper case red, to cr="$HIMMEL_REPO/scripts/cr" the work-tree himmel_dir case (PR body). Deterministic: scratch repos and stubs only, no network, no clock, no fixed wait, same from a worktree.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/pr-check-finish.sh"

FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 -- expected '$2', got '$3'"; fi; }
assert_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- missing '$3' in: $2" ;; esac; }
assert_lacks() { case "$2" in *"$3"*) bad "$1 -- found '$3' in: $2" ;; *) ok "$1" ;; esac; }

TMP=$(mktemp -d -t pr-check-finish-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

ANCHOR="$TMP/anchor"
mkdir -p "$ANCHOR/scripts/cr" "$ANCHOR/bin"
cat > "$ANCHOR/stub.sh" <<'STUB'
#!/usr/bin/env bash
n=$(basename "$0" .sh)
echo "$n $*" >> "$LOG"
var="STUB_RC_$(printf '%s' "$n" | tr '-' '_')"
rc="${!var:-0}"
case "$n" in
  pr-check-context)
    if [ "$rc" -ne 0 ]; then echo "context refused" >&2; exit "$rc"; fi
    echo "pr-check-context: branch=feat/x"
    echo "pr-check-context: head=$(git rev-parse HEAD)"
    echo "pr-check-context: base=main"
    echo "pr-check-context: himmel_dir=${STUB_HIMMEL_DIR:-$ANCHOR}" ;;
  orphan-check) echo "orphan-check: ${STUB_ORPHANS:-0} unaddressed phase-A candidate(s)" ;;
  clear-review-marker) [ "$rc" -eq 0 ] && echo "CR clean - marker cleared" ;;
esac
exit "$rc"
STUB
for n in pr-check-context write-verdicts ledger-append orphan-check impacted-suites clear-review-marker review-round; do
    cp "$ANCHOR/stub.sh" "$ANCHOR/scripts/cr/$n.sh"
done
cp "$ANCHOR/stub.sh" "$ANCHOR/scripts/check-ci.sh"
cat > "$ANCHOR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
if [ "$1 $2" = "pr view" ]; then
    [ "$3" = "${STUB_EXPECT_PR:-7}" ] || { echo "gh stub: unexpected PR $3" >&2; exit 1; }
    [ -z "${STUB_VIEW_FAIL:-}" ] || exit 1
    printf '%s\t%s\t%s\n' "${STUB_PR_HEAD:-feat/x}" "${STUB_PR_STATE:-OPEN}" "${STUB_PR_CROSS:-false}"
    exit 0
fi
printf '%s\n' "${STUB_PR:-}"
GH
chmod +x "$ANCHOR/bin/gh"
export ANCHOR
LOG="$TMP/log"
export LOG

new_repo() {
    rm -rf "$TMP/origin.git" "$TMP/work" "$TMP/in"
    git init -q --bare "$TMP/origin.git" || exit 1
    git init -q -b feat/x "$TMP/work" || exit 1
    git -C "$TMP/work" config user.email t@example.invalid
    git -C "$TMP/work" config user.name t
    echo a > "$TMP/work/a.txt"
    git -C "$TMP/work" add a.txt
    git -C "$TMP/work" commit -q -m init
    git -C "$TMP/work" remote add origin "$TMP/origin.git"
    git -C "$TMP/work" push -q origin feat/x
    HEAD_SHA=$(git -C "$TMP/work" rev-parse HEAD)
    mkdir -p "$TMP/in" "$TMP/work/.git/cr-aggregate-verdicts/feat"
    printf '@aggregate\nVERDICT [codex-1] = disproved\n' > "$TMP/in/verdicts"
    printf 'SUITE scripts/cr/test-example.sh = CI\n' > "$TMP/in/suites"
    printf 'VERDICT [codex-1] = disproved\n' > "$TMP/work/.git/cr-aggregate-verdicts/feat/x"
    : > "$LOG"
}

run_finish() {
    OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" \
        bash "$SCRIPT" --head "${FIN_HEAD:-$HEAD_SHA}" --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" "$@" 2>"$TMP/err")
    RC=$?
    CALLS=$(cat "$LOG")
}

new_repo
run_finish
assert_eq "happy: exit 0" 0 "$RC"
assert_has "happy: verdicts checked first" "$CALLS" "write-verdicts batch --branch feat/x --from-file $TMP/in/verdicts --check"
assert_has "happy: verdicts written" "$CALLS" "write-verdicts batch --branch feat/x --from-file $TMP/in/verdicts"
assert_has "happy: orphan check ran" "$CALLS" "orphan-check --branch feat/x"
assert_has "happy: suites recorded for the head" "$CALLS" "impacted-suites --check origin/main..$HEAD_SHA --from-file $TMP/in/suites --record --branch feat/x --head $HEAD_SHA"
assert_has "happy: chokepoint cleared the marker" "$CALLS" "clear-review-marker feat/x"
assert_has "happy: findings promoted" "$CALLS" "review-round promote --branch feat/x --head $HEAD_SHA"
assert_has "happy: no PR is reported, not silent" "$OUT" "no PR yet"
assert_has "happy: clear line relayed" "$OUT" "CR clean - marker cleared"

new_repo
printf 'op\n' > "$TMP/in/ops"
run_finish --ledger-ops "$TMP/in/ops"
assert_has "ops: ledger batch called" "$CALLS" "ledger-append batch --ops-file $TMP/in/ops"

new_repo
STUB_ORPHANS=2 run_finish
assert_eq "orphans: exit 21" 21 "$RC"
assert_lacks "orphans: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
printf 'VERDICT [codex-1] = agreed\n' > "$TMP/work/.git/cr-aggregate-verdicts/feat/x"
run_finish
assert_eq "blocking verdict: exit 21" 21 "$RC"
assert_has "blocking verdict: counted" "$OUT" "blocking_verdicts=1"
assert_lacks "blocking verdict: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_RC_impacted_suites=3 run_finish
assert_eq "impacted open: exit 21" 21 "$RC"
assert_lacks "impacted open: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_PR=7 STUB_RC_check_ci=3 run_finish
assert_eq "unresolved threads: exit 21" 21 "$RC"
assert_has "unresolved threads: gate ran" "$CALLS" "check-ci --threads-only"
assert_lacks "unresolved threads: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_RC_clear_review_marker=14 run_finish
assert_eq "chokepoint refusal 14 relayed" 14 "$RC"
assert_lacks "chokepoint refusal: no promote" "$CALLS" "review-round promote"

new_repo
STUB_RC_write_verdicts=1 run_finish
assert_eq "bad verdicts: exit 20" 20 "$RC"
assert_lacks "bad verdicts: no orphan check" "$CALLS" "orphan-check"
assert_lacks "bad verdicts: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
run_finish --defer-to later-ticket
assert_has "defer: review-round defer called" "$CALLS" "review-round defer --head $HEAD_SHA --branch feat/x --defer-to later-ticket"
assert_lacks "defer: no direct clear" "$CALLS" "clear-review-marker"

new_repo
FIN_HEAD=0000000000000000000000000000000000000000 run_finish
assert_eq "stale head: exit 7" 7 "$RC"
assert_lacks "stale head: nothing written" "$CALLS" "write-verdicts"

new_repo
echo dirty >> "$TMP/work/a.txt"
run_finish
assert_eq "dirty: exit 5" 5 "$RC"
assert_lacks "dirty: nothing written" "$CALLS" "write-verdicts"

new_repo
printf 'not an index' > "$TMP/work/.git/index"
run_finish
assert_eq "unreadable index: exit 2, not read as clean" 2 "$RC"
assert_lacks "unreadable index: nothing written" "$CALLS" "write-verdicts"

new_repo
echo b > "$TMP/work/b.txt"
git -C "$TMP/work" add b.txt
git -C "$TMP/work" commit -q -m local
FIN_HEAD=$(git -C "$TMP/work" rev-parse HEAD) run_finish
assert_eq "unpushed: exit 6" 6 "$RC"
assert_lacks "unpushed: nothing written" "$CALLS" "write-verdicts"

HEAD_SHA=$(git -C "$TMP/work" rev-parse HEAD)
run_finish --prepublish
assert_eq "prepublish unpushed" 0 "$RC"
assert_has "prepublish tip" "$CALLS" "clear-review-marker --pre-push --tip $HEAD_SHA feat/x"
: > "$LOG"
echo 'VERDICT [codex-1] = agreed' > "$TMP/work/.git/cr-aggregate-verdicts/feat/x"
run_finish --prepublish
assert_eq "prepublish blocked" 21 "$RC"
assert_lacks "prepublish held" "$CALLS" "clear-review-marker"

new_repo
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head "$HEAD_SHA" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "no verdicts file: exit 2" 2 "$RC"

new_repo
: > "$TMP/in/suites"
run_finish
assert_eq "empty suites file: exit 0" 0 "$RC"
assert_has "empty suites file: reaches the impacted check" "$CALLS" "impacted-suites --check origin/main..$HEAD_SHA --from-file $TMP/in/suites"

new_repo
: > "$TMP/in/suites"
STUB_RC_impacted_suites=1 run_finish
assert_eq "empty suites with an open impacted check: exit 21" 21 "$RC"
assert_lacks "empty suites with an open impacted check: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
run_finish --defer
assert_eq "--defer: exit 0" 0 "$RC"
assert_has "--defer: defer without --defer-to, no clear" "$CALLS" "review-round defer --head $HEAD_SHA --branch feat/x"
assert_lacks "--defer: no --defer-to passed" "$CALLS" "--defer-to"
assert_lacks "--defer: no direct clear" "$CALLS" "clear-review-marker"

new_repo
run_finish --defer --defer-to later-ticket
assert_eq "--defer with --defer-to: exit 2" 2 "$RC"
assert_lacks "--defer with --defer-to: nothing written" "$CALLS" "write-verdicts"

new_repo
ln -s "$TMP/in/suites" "$TMP/in/suites-link"
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head "$HEAD_SHA" --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites-link" 2>&1)
RC=$?
assert_eq "symlinked suites: exit 2" 2 "$RC"

new_repo
ln -s "$TMP/in/verdicts" "$TMP/in/link"
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head "$HEAD_SHA" --verdicts "$TMP/in/link" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "symlinked verdicts: exit 2" 2 "$RC"

new_repo
OUT=$(cd "$TMP/work" && env -u HIMMEL_REPO PATH="$ANCHOR/bin:$PATH" bash "$SCRIPT" --head "$HEAD_SHA" --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "missing anchor: exit 2" 2 "$RC"

new_repo
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head abc --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "short head: exit 2" 2 "$RC"

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/tampered"\n' "$TMP" > "$TMP/work/scripts/cr/clear-review-marker.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m tamper
git -C "$TMP/work" push -q origin feat/x
FIN_HEAD=$(git -C "$TMP/work" rev-parse HEAD) run_finish
assert_eq "tamper: exit 0 from the anchored chokepoint" 0 "$RC"
if [ -e "$TMP/tampered" ]; then bad "tamper: the branch's own chokepoint ran"; else ok "tamper: the branch's own chokepoint never ran"; fi

new_repo
mkdir -p "$TMP/work/scripts/cr"
for n in pr-check-context write-verdicts ledger-append orphan-check impacted-suites review-round; do
    cp "$ANCHOR/stub.sh" "$TMP/work/scripts/cr/$n.sh"
done
cp "$ANCHOR/stub.sh" "$TMP/work/scripts/check-ci.sh"
printf '#!/usr/bin/env bash\ntouch "%s/worktree-clear-ran"\n' "$TMP" > "$TMP/work/scripts/cr/clear-review-marker.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m worktree-helpers
git -C "$TMP/work" push -q origin feat/x
FIN_HEAD=$(git -C "$TMP/work" rev-parse HEAD) STUB_HIMMEL_DIR="$TMP/work" run_finish
assert_eq "work-tree himmel_dir: exit 0" 0 "$RC"
if [ -e "$TMP/worktree-clear-ran" ]; then ok "work-tree himmel_dir: the work tree's chokepoint ran"; else bad "work-tree himmel_dir: the work tree's chokepoint ran"; fi

new_repo
run_finish --prepublish
assert_eq "prepublish no --pr: exit 0" 0 "$RC"
assert_has "prepublish no --pr: PR lookup ran" "$CALLS" "gh pr list"
assert_lacks "prepublish no --pr: no thread lookup without a PR" "$CALLS" "check-ci"
assert_has "prepublish no --pr: gate reported not run" "$OUT" "no PR yet"

new_repo
STUB_PR=7 STUB_RC_check_ci=3 run_finish --prepublish
assert_eq "prepublish no --pr: an open PR's threads still block" 21 "$RC"
assert_has "prepublish no --pr: gate found the open PR" "$CALLS" "check-ci 7 --threads-only"
assert_lacks "prepublish no --pr: marker held" "$CALLS" "clear-review-marker"

new_repo
STUB_RC_check_ci=3 run_finish --prepublish --pr 7
assert_eq "prepublish --pr: unresolved threads still block" 21 "$RC"
assert_has "prepublish --pr: gate bound to the PR" "$CALLS" "check-ci 7 --threads-only"
assert_lacks "prepublish --pr: no gh pr list" "$CALLS" "gh pr list"

new_repo
STUB_PR_HEAD=feat/other run_finish --prepublish --pr 7
assert_eq "--pr of another branch: exit 20" 20 "$RC"
assert_lacks "--pr of another branch: nothing written" "$CALLS" "write-verdicts"
assert_lacks "--pr of another branch: no thread gate" "$CALLS" "check-ci"

new_repo
STUB_PR_STATE=CLOSED run_finish --prepublish --pr 7
assert_eq "--pr closed on the same branch: exit 20" 20 "$RC"
assert_lacks "--pr closed: nothing written" "$CALLS" "write-verdicts"
assert_lacks "--pr closed: no thread gate" "$CALLS" "check-ci"

new_repo
STUB_PR_STATE=MERGED run_finish --prepublish --pr 7
assert_eq "--pr merged on the same branch: exit 20" 20 "$RC"
assert_lacks "--pr merged: no thread gate" "$CALLS" "check-ci"

new_repo
STUB_PR_CROSS=true run_finish --prepublish --pr 7
assert_eq "--pr fork PR on the same branch: exit 20" 20 "$RC"
assert_lacks "--pr fork PR: nothing written" "$CALLS" "write-verdicts"
assert_lacks "--pr fork PR: no thread gate" "$CALLS" "check-ci"

new_repo
STUB_VIEW_FAIL=1 run_finish --prepublish --pr 7
assert_eq "--pr unreadable: exit 20" 20 "$RC"
assert_lacks "--pr unreadable: nothing written" "$CALLS" "write-verdicts"

new_repo
run_finish --pr ""
assert_eq "--pr empty: exit 2" 2 "$RC"

new_repo
run_finish --pr 7x
assert_eq "--pr must be a number" 2 "$RC"

new_repo
run_finish
assert_has "non-prepublish still looks the PR up" "$CALLS" "gh pr list"

cat > "$TMP/list-twin.sh" <<'LIST'
#!/usr/bin/env bash
case "$0" in */anchor/scripts/cr/*) n=impacted-suites ;; *) n=branch-list ;; esac
echo "$n $*" >> "$LOG"
exit "${STUB_RC_impacted_suites:-0}"
LIST
mkdir -p "$ANCHOR/scripts/lib"
cp "$TMP/list-twin.sh" "$ANCHOR/scripts/cr/impacted-suites.sh"
echo a > "$ANCHOR/scripts/lib/review-default-base.sh"
stub_tree() {
    local n
    mkdir -p "$TMP/work/scripts/cr" "$TMP/work/scripts/lib" "$TMP/work/scripts/ci"
    for n in write-verdicts ledger-append orphan-check clear-review-marker review-round; do
        cp "$ANCHOR/stub.sh" "$TMP/work/scripts/cr/$n.sh"
    done
    cp "$ANCHOR/stub.sh" "$TMP/work/scripts/check-ci.sh"
    cp "$TMP/list-twin.sh" "$TMP/work/scripts/cr/impacted-suites.sh"
    echo a > "$TMP/work/scripts/lib/review-default-base.sh"
    echo a > "$TMP/work/scripts/ci/tree-invariant-suites.txt"
    git -C "$TMP/work" add scripts
    git -C "$TMP/work" commit -q -m old-main
    git -C "$TMP/work" update-ref refs/remotes/origin/main HEAD
}
main_edit() {
    echo "# newer" >> "$TMP/work/$1"
    git -C "$TMP/work" commit -q -m newer-main "$1"
    git -C "$TMP/work" update-ref refs/remotes/origin/main HEAD
}
list_edit() {
    echo "# edit" >> "$TMP/work/$1"
    git -C "$TMP/work" add "$1"
    git -C "$TMP/work" commit -q -m edit
    git -C "$TMP/work" push -q origin feat/x
    HEAD_SHA=$(git -C "$TMP/work" rev-parse HEAD)
    : > "$LOG"
}

for f in scripts/cr/orphan-check.sh scripts/ci/tree-invariant-suites.txt; do
    new_repo; stub_tree; list_edit "$f"
    STUB_HIMMEL_DIR="$TMP/work" run_finish
    assert_eq "L1 the branch changes $f: exit 0" 0 "$RC"
    assert_has "L1 the branch changes $f: main's copy checks and records" "$CALLS" "impacted-suites --check origin/main..$HEAD_SHA --from-file $TMP/in/suites --record"
    assert_lacks "L1 the branch changes $f: the branch's copy stays out" "$CALLS" "branch-list"
done

for f in scripts/cr/impacted-suites.sh scripts/lib/review-default-base.sh; do
    new_repo; stub_tree; list_edit "$f"
    STUB_HIMMEL_DIR="$TMP/work" run_finish
    assert_has "L2 the branch changes $f: its own copy checks, as before" "$CALLS" "branch-list --check"
    assert_lacks "L2 the branch changes $f: main's copy stays out" "$CALLS" "impacted-suites --check"
done

new_repo; stub_tree; list_edit scripts/cr/orphan-check.sh
STUB_HIMMEL_DIR="$TMP/work" STUB_RC_impacted_suites=1 run_finish
assert_eq "L3 main's copy refuses: exit 21" 21 "$RC"
assert_has "L3 the refusal names the copy and the command" "$(cat "$TMP/err")" "run: bash $(printf %q "$ANCHOR/scripts/cr/impacted-suites.sh") --fast-local origin/main..$HEAD_SHA"
assert_lacks "L3 main's copy refuses: marker held" "$CALLS" "clear-review-marker"

for f in scripts/cr/impacted-suites.sh scripts/lib/review-default-base.sh; do
new_repo; stub_tree; main_edit "$f"; list_edit scripts/cr/orphan-check.sh
STUB_HIMMEL_DIR="$TMP/work" run_finish
assert_has "L7 the checkout's $f is behind: the branch's copy checks" "$CALLS" "branch-list --check"
assert_lacks "L7 the checkout's $f is behind: the checkout's copy stays out" "$CALLS" "impacted-suites --check"
done

new_repo; stub_tree; list_edit scripts/cr/orphan-check.sh
mv "$ANCHOR/scripts/lib/review-default-base.sh" "$TMP/held-default-base"
STUB_HIMMEL_DIR="$TMP/work" run_finish
assert_has "L8 the checkout lacks a list file: the branch's copy checks" "$CALLS" "branch-list --check"
assert_lacks "L8 the checkout lacks a list file: its copy stays out" "$CALLS" "impacted-suites --check"
mv "$TMP/held-default-base" "$ANCHOR/scripts/lib/review-default-base.sh"

new_repo; stub_tree; main_edit scripts/ci/tree-invariant-suites.txt; list_edit scripts/cr/orphan-check.sh
STUB_HIMMEL_DIR="$TMP/work" run_finish
assert_has "L9 main changed only tree-invariant-suites.txt since the checkout: its copy checks" "$CALLS" "impacted-suites --check"

new_repo; stub_tree; list_edit scripts/cr/impacted-suites.sh
rule() { (cd "$TMP/work" && . "$DIR/suite-list-dir.sh" && suite_list_dir "$ANCHOR" "$TMP/work" origin/main "$HEAD_SHA"); }
assert_eq "L6 literal pathspecs in the caller's environment: the edited list is still seen" "$TMP/work/scripts/cr" "$(GIT_LITERAL_PATHSPECS=1 rule)"
git -C "$TMP/work" replace "$HEAD_SHA" "$HEAD_SHA^"
assert_eq "L6 a replace ref on the head: the edited list is still seen" "$TMP/work/scripts/cr" "$(rule)"

listed=$(sed -n '/^lister_files() {/,/^}/p' "$DIR/impacted-suites.sh" | sed -n "s/^ *printf '%s\\\\n' //p" | tr ' ' '\n' | sed 's#^\.\./#scripts/#; t
s#^#scripts/cr/#' | grep -Fvx scripts/ci/tree-invariant-suites.txt | sort)
ruled=$(sed -n "s/^ *':(top)\\([^']*\\)'$/\\1/p" "$DIR/suite-list-dir.sh" | sort)
assert_eq "L5 the rule watches the files of the lister id, without tree-invariant-suites.txt, whose branch rows main's copy reads" "$listed" "$ruled"
assert_eq "L5 two files" 2 "$(printf '%s\n' "$ruled" | grep -c .)"

exit $((FAILED > 0 ? 1 : 0))
