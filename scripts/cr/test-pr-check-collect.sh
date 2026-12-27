#!/usr/bin/env bash
# Promise: pr-check-collect.sh gathers the review packet in one call, runs every helper from the himmel_dir the anchor's context names (never the cwd's own copy), and refuses a dirty, unpushed or mismatched head.
# Layer: shell behaviour suite against a bare origin, a work clone and call-logging stubs. Nearest test: test-pr-check-run.sh runs the step scripts one by one, never the collect packet or its exit codes, so it cannot hold this promise.
# Seen failing: cr="$himmel_dir/scripts/cr" mutated to cr="$PWD/scripts/cr" turns the tamper case red, to cr="$HIMMEL_REPO/scripts/cr" the work-tree himmel_dir case (PR body). Deterministic: scratch repos and stubs only, no network, no clock, no fixed wait, same from a worktree.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/pr-check-collect.sh"

FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 -- expected '$2', got '$3'"; fi; }
assert_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- missing '$3' in: $2" ;; esac; }
assert_lacks() { case "$2" in *"$3"*) bad "$1 -- found '$3' in: $2" ;; *) ok "$1" ;; esac; }

TMP=$(mktemp -d -t pr-check-collect-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

make_anchor() {
    local a="$1" n
    mkdir -p "$a/scripts/cr" "$a/bin"
    cat > "$a/stub.sh" <<'STUB'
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
    echo "pr-check-context: himmel_dir=${STUB_HIMMEL_DIR:-$ANCHOR}"
    echo "pr-check-context: marker=$MARKER"
    echo "pr-check-context: lane=${STUB_LANE:-}"
    echo "pr-check-context: no_marker_review=no" ;;
  panel-first-pass)
    if [ -n "${STUB_OVERLAP:-}" ]; then
      seen=no
      for _ in $(seq 1 50); do [ -e "$OVERLAP_FLAG" ] && { seen=yes; break; }; sleep 0.1; done
      echo "panel saw impacted running: $seen" >> "$LOG"
    fi
    if [ -n "${STUB_PANEL_CLEAN:-}" ]; then
      printf '# Critic Panel Review (3/3 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
    else
      echo "pr-check: round 1 of 3 on feat/x"; echo "[codex-1] Important: example"
    fi
    [ -z "${STUB_PANEL_ADVICE:-}" ] || printf '## CodeRabbit (advice)\n- major f.txt:2 planted\n'
    if [ -n "${STUB_PANEL_HOLD:-}" ]; then
      (sleep 60 & echo $! > "$PANEL_GC_FILE"; wait) &
      wait
    fi ;;
  impacted-suites)
    [ -z "${STUB_OVERLAP:-}" ] || : > "$OVERLAP_FLAG"
    if [ -n "${STUB_IMP_HOLD:-}" ]; then echo $$ > "$IMP_PID_FILE"; sleep 60; fi
    [ -z "${STUB_IMP_WARN:-}" ] || echo "warning: some stderr noise" >&2
    echo "scripts/cr/test-example.sh" ;;
  pr-check-finish)
    echo "finish ran"
    vf=""
    while [ $# -gt 0 ]; do
      [ "$1" != --suites ] || cp "$2" "$TMP/suites.seen"
      [ "$1" != --verdicts ] || vf="${2:-}"
      shift
    done
    if [ -z "$vf" ] || ! grep -qx '@aggregate' "$vf" 2>/dev/null; then echo "finish stub: --verdicts missing or lacks @aggregate" >&2; exit 9; fi ;;
  check-ci) echo "check-ci: threads ok" ;;
esac
exit "$rc"
STUB
    for n in pr-check-context panel-first-pass impacted-suites pr-check-finish; do cp "$a/stub.sh" "$a/scripts/cr/$n.sh"; done
    cp "$a/stub.sh" "$a/scripts/check-ci.sh"
    cat > "$a/bin/gh" <<'GH'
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
    chmod +x "$a/bin/gh"
}

ANCHOR="$TMP/anchor"
make_anchor "$ANCHOR"
export ANCHOR TMP
LOG="$TMP/log"
export LOG
MARKER="$TMP/marker"
export MARKER
OVERLAP_FLAG="$TMP/imp.started"
IMP_PID_FILE="$TMP/imp.pid"
PANEL_GC_FILE="$TMP/panel-gc.pid"
export OVERLAP_FLAG IMP_PID_FILE PANEL_GC_FILE

new_repo() {
    rm -rf "$TMP/origin.git" "$TMP/work"
    git init -q --bare "$TMP/origin.git" || exit 1
    git init -q -b feat/x "$TMP/work" || exit 1
    git -C "$TMP/work" config user.email t@example.invalid
    git -C "$TMP/work" config user.name t
    echo a > "$TMP/work/a.txt"
    git -C "$TMP/work" add a.txt
    git -C "$TMP/work" commit -q -m init
    git -C "$TMP/work" remote add origin "$TMP/origin.git"
    git -C "$TMP/work" push -q origin feat/x
    : > "$LOG"
    : > "$MARKER"
}

run_collect() {
    OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" "$@" 2>"$TMP/err")
    RC=$?
    ERR=$(cat "$TMP/err")
}

new_repo
run_collect
assert_eq "happy: exit 0" 0 "$RC"
assert_has "happy: packet names the branch" "$OUT" "pr-collect: branch=feat/x"
assert_has "happy: packet carries the panel round" "$OUT" "pr-check: round 1 of 3 on feat/x"
assert_has "happy: packet lists impacted suites" "$OUT" "scripts/cr/test-example.sh"
assert_has "happy: panel_rc reported" "$OUT" "pr-collect: panel_rc=0"
assert_has "happy: no PR yet is reported" "$OUT" "pr=none state=none"
assert_has "happy: panel was called with the branch" "$(cat "$LOG")" "panel-first-pass --branch feat/x"
assert_lacks "happy: threads gate skipped with no PR" "$(cat "$LOG")" "check-ci"

run_collect --prepub
assert_eq "reject unknown option" 2 "$RC"
run_collect --prepublish extra
assert_eq "reject extra argument" 2 "$RC"

new_repo
STUB_PR=7 run_collect
assert_has "pr: thread snapshot called" "$(cat "$LOG")" "check-ci --threads-only"
assert_has "pr: threads_rc reported" "$OUT" "pr-collect: threads_rc=0"

new_repo
echo dirty >> "$TMP/work/a.txt"
run_collect
assert_eq "dirty: exit 5" 5 "$RC"
assert_lacks "dirty: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
printf 'not an index' > "$TMP/work/.git/index"
run_collect
assert_eq "unreadable index: exit 2, not read as clean" 2 "$RC"
assert_lacks "unreadable index: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
echo b > "$TMP/work/b.txt"
git -C "$TMP/work" add b.txt
git -C "$TMP/work" commit -q -m local
run_collect
assert_eq "unpushed: exit 6" 6 "$RC"
assert_has "unpushed: says push first" "$ERR" "push first"
assert_lacks "unpushed: no panel call" "$(cat "$LOG")" "panel-first-pass"

rm -f "$MARKER"
run_collect --prepublish
assert_eq "prepublish unpushed" 0 "$RC"
assert_has "full lane" "$OUT" "lane=full"
assert_has "runs panel" "$(cat "$LOG")" "panel-first-pass"

new_repo
rm -f "$MARKER"
run_collect
assert_has "normal markerless exit" "$OUT" "no pending CR"

new_repo
STUB_RC_pr_check_context=4 run_collect
assert_eq "context refusal relayed" 4 "$RC"
assert_lacks "context refusal: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
OUT=$(cd "$TMP/work" && env -u HIMMEL_REPO PATH="$ANCHOR/bin:$PATH" bash "$SCRIPT" 2>&1)
RC=$?
assert_eq "missing anchor: exit 2" 2 "$RC"
assert_has "missing anchor: names HIMMEL_REPO" "$OUT" "HIMMEL_REPO"

new_repo
rm -f "$MARKER"
run_collect
assert_eq "no marker: exit 0" 0 "$RC"
assert_has "no marker: nothing to do" "$OUT" "nothing to do"
assert_lacks "no marker: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
STUB_LANE=docs-audit run_collect
assert_eq "docs-audit lane: exit 10" 10 "$RC"

new_repo
STUB_RC_panel_first_pass=3 run_collect
assert_eq "panel exit 3 relayed" 3 "$RC"
assert_has "panel refusal: panel_rc in packet" "$OUT" "pr-collect: panel_rc=3"

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/tampered"\n' "$TMP" > "$TMP/work/scripts/cr/panel-first-pass.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m tamper
git -C "$TMP/work" push -q origin feat/x
run_collect
assert_eq "tamper: exit 0 from the anchored helper" 0 "$RC"
if [ -e "$TMP/tampered" ]; then bad "tamper: the branch's own helper ran"; else ok "tamper: the branch's own helper never ran"; fi

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/worktree-helper-ran"\n' "$TMP" > "$TMP/work/scripts/cr/panel-first-pass.sh"
cp "$ANCHOR/stub.sh" "$TMP/work/scripts/cr/impacted-suites.sh"
cp "$ANCHOR/stub.sh" "$TMP/work/scripts/check-ci.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m worktree-helpers
git -C "$TMP/work" push -q origin feat/x
STUB_HIMMEL_DIR="$TMP/work" run_collect
assert_eq "work-tree himmel_dir: exit 0" 0 "$RC"
if [ -e "$TMP/worktree-helper-ran" ]; then ok "work-tree himmel_dir: the work tree's helper ran"; else bad "work-tree himmel_dir: the work tree's helper ran"; fi

new_repo
rm -f "$MARKER" "$OVERLAP_FLAG"
STUB_OVERLAP=1 STUB_PANEL_CLEAN=1 run_collect --prepublish --auto-finish-clean
assert_eq "auto-finish: exit 0" 0 "$RC"
assert_has "overlap: impacted ran while the panel waited" "$(cat "$LOG")" "panel saw impacted running: yes"
assert_has "auto-finish: finish called prepublish on the head" "$(cat "$LOG")" "pr-check-finish --prepublish --head $(git -C "$TMP/work" rev-parse HEAD) --verdicts"
assert_has "auto-finish: rc reported" "$OUT" "pr-collect: auto_finish_rc=0"
assert_lacks "auto-finish: zero gh pr list calls" "$(cat "$LOG")" "gh pr list"
assert_lacks "auto-finish: no thread lookup" "$(cat "$LOG")" "check-ci"

new_repo
rm -f "$MARKER"
run_collect --prepublish --auto-finish-clean
assert_has "auto-finish: open findings skip the finish" "$OUT" "auto_finish=skipped"
assert_lacks "auto-finish: open findings never call finish" "$(cat "$LOG")" "pr-check-finish"

new_repo
rm -f "$MARKER"
STUB_PANEL_CLEAN=1 STUB_RC_panel_first_pass=3 run_collect --prepublish --auto-finish-clean
assert_eq "auto-finish: panel refusal relayed" 3 "$RC"
assert_lacks "auto-finish: panel refusal never calls finish" "$(cat "$LOG")" "pr-check-finish"

new_repo
STUB_PANEL_CLEAN=1 run_collect --auto-finish-clean
assert_eq "auto-finish: needs --prepublish" 2 "$RC"

new_repo
rm -f "$MARKER"
run_collect --prepublish
assert_lacks "prepublish: zero gh calls without --pr" "$(cat "$LOG")" "gh "
assert_has "prepublish: state reported" "$OUT" "state=prepublish"

new_repo
rm -f "$MARKER"
run_collect --prepublish --pr 7
assert_lacks "prepublish --pr: no gh pr list" "$(cat "$LOG")" "gh pr list"
assert_has "prepublish --pr: thread snapshot bound to the PR" "$(cat "$LOG")" "check-ci 7 --threads-only"

new_repo
rm -f "$MARKER"
STUB_PR_HEAD=feat/other run_collect --prepublish --pr 7
assert_eq "--pr of another branch: exit 2" 2 "$RC"
assert_lacks "--pr of another branch: no panel call" "$(cat "$LOG")" "panel-first-pass"
assert_lacks "--pr of another branch: no thread gate" "$(cat "$LOG")" "check-ci"

new_repo
rm -f "$MARKER"
STUB_PR_STATE=CLOSED run_collect --prepublish --pr 7
assert_eq "--pr closed on the same branch: exit 2" 2 "$RC"
assert_lacks "--pr closed: no panel call" "$(cat "$LOG")" "panel-first-pass"
assert_lacks "--pr closed: no thread gate" "$(cat "$LOG")" "check-ci"

new_repo
rm -f "$MARKER"
STUB_PR_STATE=MERGED run_collect --prepublish --pr 7
assert_eq "--pr merged on the same branch: exit 2" 2 "$RC"
assert_lacks "--pr merged: no thread gate" "$(cat "$LOG")" "check-ci"

new_repo
rm -f "$MARKER"
STUB_PR_CROSS=true run_collect --prepublish --pr 7
assert_eq "--pr fork PR on the same branch: exit 2" 2 "$RC"
assert_lacks "--pr fork PR: no panel call" "$(cat "$LOG")" "panel-first-pass"
assert_lacks "--pr fork PR: no thread gate" "$(cat "$LOG")" "check-ci"

new_repo
rm -f "$MARKER"
STUB_VIEW_FAIL=1 run_collect --prepublish --pr 7
assert_eq "--pr unreadable: exit 2" 2 "$RC"
assert_lacks "--pr unreadable: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
run_collect --pr ""
assert_eq "--pr empty: exit 2" 2 "$RC"

new_repo
rm -f "$MARKER"
STUB_IMP_WARN=1 STUB_PANEL_CLEAN=1 run_collect --prepublish --auto-finish-clean
assert_has "auto-finish: stderr noise still shown in the packet" "$OUT" "warning: some stderr noise"
assert_lacks "auto-finish: stderr is not glued to the last suite name" "$OUT" "test-example.shwarning"
assert_has "auto-finish: the real suite is listed" "$(cat "$TMP/suites.seen")" "SUITE scripts/cr/test-example.sh = CI"
assert_lacks "auto-finish: stderr noise never lands in the suites list" "$(cat "$TMP/suites.seen")" "warning"

new_repo
rm -f "$MARKER" "$IMP_PID_FILE" "$PANEL_GC_FILE"
(cd "$TMP/work" && STUB_IMP_HOLD=1 STUB_PANEL_HOLD=1 PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" exec bash "$SCRIPT" --prepublish >/dev/null 2>&1) &
collect_pid=$!
for _ in $(seq 1 100); do [ -s "$IMP_PID_FILE" ] && [ -s "$PANEL_GC_FILE" ] && break; sleep 0.1; done
t0=$SECONDS
kill -TERM "$collect_pid" 2>/dev/null
wait "$collect_pid" 2>/dev/null
elapsed=$((SECONDS - t0))
if [ "$elapsed" -lt 5 ]; then ok "interrupt: collect exits promptly (${elapsed}s)"; else bad "interrupt: collect took ${elapsed}s"; fi
imp_pid=$(cat "$IMP_PID_FILE" 2>/dev/null)
if [ -n "$imp_pid" ] && ! kill -0 "$imp_pid" 2>/dev/null; then ok "interrupt: no orphan background child"; else bad "interrupt: background child $imp_pid survived"; kill "$imp_pid" 2>/dev/null; fi
gc_pid=$(cat "$PANEL_GC_FILE" 2>/dev/null)
if [ -n "$gc_pid" ] && ! kill -0 "$gc_pid" 2>/dev/null; then ok "interrupt: no orphan panel grandchild"; else bad "interrupt: panel grandchild $gc_pid survived"; kill "$gc_pid" 2>/dev/null; fi

new_repo
rm -f "$MARKER"
STUB_RC_impacted_suites=4 run_collect --prepublish
assert_eq "impacted failure with a clean panel: first nonzero rc relayed" 4 "$RC"
new_repo
rm -f "$MARKER"
STUB_PANEL_CLEAN=1 STUB_RC_impacted_suites=4 run_collect --prepublish --auto-finish-clean
assert_eq "auto-finish skip: first nonzero rc relayed" 4 "$RC"

new_repo
rm -f "$MARKER"
STUB_PANEL_CLEAN=1 STUB_PANEL_ADVICE=1 run_collect --prepublish --auto-finish-clean
assert_has "advice: an advice point skips the finish" "$OUT" "auto_finish=skipped (coderabbit-advice)"
assert_lacks "advice: finish not called" "$(cat "$LOG")" "pr-check-finish"

new_repo
rm -f "$MARKER" "$PANEL_GC_FILE"
(cd "$TMP/work" && STUB_PANEL_HOLD=1 PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" exec bash "$SCRIPT" --prepublish >"$TMP/live.out" 2>&1) &
collect_pid=$!
for _ in $(seq 1 100); do [ -s "$PANEL_GC_FILE" ] && grep -q "round 1 of 3" "$TMP/live.out" && break; sleep 0.1; done
assert_has "live: the report is out while the runner still runs" "$(cat "$TMP/live.out")" "pr-check: round 1 of 3 on feat/x"
kill -TERM "$collect_pid" 2>/dev/null
wait "$collect_pid" 2>/dev/null
assert_has "live: the report stays when collect is ended" "$(cat "$TMP/live.out")" "pr-check: round 1 of 3 on feat/x"
kill "$(cat "$PANEL_GC_FILE")" 2>/dev/null

mkdir -p "$ANCHOR/scripts/lib"
echo a > "$ANCHOR/scripts/lib/review-default-base.sh"
for case_id in scripts/cr/orphan-check.sh scripts/ci/tree-invariant-suites.txt scripts/cr/impacted-suites.sh scripts/lib/review-default-base.sh behind; do
    edited=$case_id
    [ "$case_id" != behind ] || edited=scripts/cr/orphan-check.sh
    new_repo
    mkdir -p "$TMP/work/scripts/cr" "$TMP/work/scripts/lib" "$TMP/work/scripts/ci"
    echo a > "$TMP/work/scripts/lib/review-default-base.sh"
    echo a > "$TMP/work/scripts/ci/tree-invariant-suites.txt"
    cp "$ANCHOR/stub.sh" "$TMP/work/scripts/cr/panel-first-pass.sh"
    cp "$ANCHOR/stub.sh" "$TMP/work/scripts/check-ci.sh"
    echo a > "$TMP/work/scripts/cr/orphan-check.sh"
    cat > "$TMP/work/scripts/cr/impacted-suites.sh" <<'LIST'
#!/usr/bin/env bash
echo "branch-list $*" >> "$LOG"
LIST
    git -C "$TMP/work" add scripts
    git -C "$TMP/work" commit -q -m old-main
    git -C "$TMP/work" update-ref refs/remotes/origin/main HEAD
    if [ "$case_id" != behind ]; then
        git -C "$TMP/work" checkout -q -b newer-main
        cp "$ANCHOR/scripts/cr/impacted-suites.sh" "$TMP/work/scripts/cr/impacted-suites.sh"
        cp "$ANCHOR/scripts/lib/review-default-base.sh" "$TMP/work/scripts/lib/review-default-base.sh"
        git -C "$TMP/work" commit -q -am checkout-list
        git -C "$TMP/work" update-ref refs/remotes/origin/main HEAD
        git -C "$TMP/work" checkout -q feat/x
    fi
    echo "# edit" >> "$TMP/work/$edited"
    git -C "$TMP/work" commit -q -am edit
    git -C "$TMP/work" push -q origin feat/x
    for mode in "" --prepublish; do
        : > "$LOG"
        STUB_HIMMEL_DIR="$TMP/work" run_collect $mode
        calls=$(cat "$LOG")
        case "$case_id" in behind)
            assert_has "C5 the checkout's list is behind${mode:+ ($mode)}: the branch's copy lists" "$calls" "branch-list origin/main.."
            assert_lacks "C5 the checkout's list is behind${mode:+ ($mode)}: the checkout's copy stays out" "$calls" "impacted-suites origin/main.." ;;
        scripts/cr/orphan-check.sh | scripts/ci/*)
            assert_has "C1 the branch changes $edited${mode:+ ($mode)}: main's copy lists" "$calls" "impacted-suites origin/main.."
            assert_lacks "C1 the branch changes $edited${mode:+ ($mode)}: the branch's copy stays out" "$calls" "branch-list" ;;
        *)
            assert_has "C2 the branch changes $edited${mode:+ ($mode)}: its own copy lists, as before" "$calls" "branch-list origin/main.." ;;
        esac
    done
done

stub_id=scripts/cr/test-example.sh
auto_suites() {
    local h
    new_repo
    h=$(git -C "$TMP/work" rev-parse HEAD)
    git -C "$TMP/work" update-ref refs/remotes/origin/main "$h"
    mkdir -p "$TMP/work/.git/fast-local"
    {
        printf 'schema\t2\nstatus\tcomplete\nhead\t%s\nmb\t%s\nsuites_blob\t%s\nlister\t%s\n' "$h" "$h" "$(printf '%s\n' "$stub_id" | git hash-object --stdin)" "$stub_id" \
            | awk -F '\t' -v k="${2:-}" -v v="${3:-}" '$1 !~ ("^(" k ")$") {print; next} v!="" {print $1 "\t" v}'
        printf '%s\t%s\t-\t1\t-\t-\n' "$stub_id" "$1"
    } > "$TMP/work/.git/fast-local/$h.tsv"
    if [ -n "${RACE:-}" ]; then
        awk -F '\t' -v OFS='\t' -v id="$stub_id" '$1=="lister" {$2=id} $2=="pass" {$2="fail"} {print}' "$TMP/work/.git/fast-local/$h.tsv" > "$TMP/newer"
        printf '#!/usr/bin/env bash\n[ "$*" != "hash-object --stdin" ] || [ ! -f %q ] || mv %q %q\nexec %q "$@"\n' \
            "$TMP/newer" "$TMP/newer" "$TMP/work/.git/fast-local/$h.tsv" "$(command -v git)" > "$ANCHOR/bin/git"
        chmod +x "$ANCHOR/bin/git"
    fi
    STUB_PANEL_CLEAN=1 run_collect --prepublish --auto-finish-clean
    rm -f "$ANCHOR/bin/git"
    cat "$TMP/suites.seen"
}
assert_eq "C3 the record says pass: auto-finish writes PASS" "SUITE $stub_id = PASS" "$(auto_suites pass)"
assert_eq "C3 a pass in a partial record: auto-finish writes PASS" "SUITE $stub_id = PASS" "$(auto_suites pass status partial)"
assert_eq "C4 the record says fail: auto-finish writes CI" "SUITE $stub_id = CI" "$(auto_suites fail)"
for k in lister mb head schema status suites_blob; do
    assert_eq "C4 a pass in a record with another $k: auto-finish writes CI" "SUITE $stub_id = CI" "$(auto_suites pass "$k" other)"
done
assert_eq "C4 a record of only mb, lister and a pass row: auto-finish writes CI" "SUITE $stub_id = CI" "$(auto_suites pass 'schema|status|head|suites_blob')"
assert_eq "C6 a record replaced while collect reads it: head lines and rows come from one copy" "SUITE $stub_id = CI" "$(RACE=1 auto_suites pass lister other)"

exit $((FAILED > 0 ? 1 : 0))
