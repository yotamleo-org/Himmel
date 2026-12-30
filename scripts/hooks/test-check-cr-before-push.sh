#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Smoke test for scripts/hooks/check-cr-before-push.sh.
#
# The operator decision: pre-push CR is NOT exempted on
# handover/* branches — only handover-STATE-only diffs (handovers/) skip the
# marker. The old docs-only skip is split: reviewable docs
# (docs/, *.md/*.txt outside handovers/) now write a `docs-audit`-lane marker
# (never zero CR), while handover state stays exempt and code still writes a
# `full`-lane marker. The marker's 3rd field carries the lane.
#
# Covers:
#   1. handover/* branch with state-only diff -> NO marker, exit 0.
#   2. handover/* branch with mixed code+state diff -> full-lane marker.
#   3. SKIP_CR=1 short-circuits regardless of branch.
#   4. main branch -> exit 0, no marker.
#   5. feature branch with docs-only diff -> docs-audit-lane marker.
#   6. mixed docs + handover-state (no code) -> docs-audit-lane marker.
#   + ancestor-pref now keyed on the marker lane.
#   + empty-stdin up-to-date push mints a bound marker from the
#     upstream tracking ref; empty-stdin fallback never downgrades an
#     existing BOUND marker to unbound when no fresh binding can be derived.
set -euo pipefail
export HIMMEL_FAST_LOCAL_CLOSURE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/check-cr-before-push.sh"
export PUSH_FOREIGN_REF_OK=1
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMP_ROOT=$(fixture_mktemp_dir) || exit 1
if command -v cygpath >/dev/null 2>&1; then
    TMP_ROOT=$(cygpath -m "$TMP_ROOT")
fi
SLUG="dpz$$"
REPO="$TMP_ROOT/repo"
mkdir -p "$REPO" || exit 1
(
    fixture_enter_git_init_dir "$REPO" || exit 1
    git init -q --initial-branch=main 2>/dev/null || {
        git init -q
        git symbolic-ref HEAD refs/heads/main || true
    }
    git -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init"
    git branch -m main 2>/dev/null || true
) || exit 1

BARE_ORIGIN="$TMP_ROOT/bare-origin.git"
git init -q --bare "$BARE_ORIGIN"
git -C "$REPO" remote add origin "$BARE_ORIGIN"
git -C "$REPO" push -q origin main

run_hook() {
    (
        cd "$REPO"
        bash "$HOOK" </dev/null 2>&1
    )
}

run_hook_refs() {
    local refs="$1"
    (
        cd "$REPO"
        # https://example.com/repo.git would always fail closed here, so this
        bash "$HOOK" origin "$BARE_ORIGIN" <<< "$refs" 2>&1
    )
}

marker_path() {
    local branch="$1"
    local git_dir
    git_dir=$(git -C "$REPO" rev-parse --git-common-dir)
    case "$git_dir" in
        /*|?:/*|?:\\*) ;;
        *)             git_dir="$REPO/$git_dir" ;;
    esac
    echo "${git_dir}/cr-pending/${branch}"
}

echo "TEST: handover/with state-only diff (markdown) -> no marker"
git -C "$REPO" checkout -q -b handover/ACME-142-state-only
mkdir -p "$REPO/handovers/$SLUG"
echo "state" > "$REPO/handovers/$SLUG/state.md"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add handovers/"$SLUG"/state.md
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "handover: state"

out=$(run_hook)
m=$(marker_path handover/ACME-142-state-only)
if [ -f "$m" ]; then
    fail "no marker written for state-only diff" "marker exists at $m"
else
    pass "no marker written for state-only diff"
fi
case "$out" in
    *"handover-state-only change — skipping marker write"*)
        pass "stdout/stderr explains handover-state-only skip"
        ;;
    *)
        fail "expected handover-state-only-skip message" "actual: $out"
        ;;
esac

echo "TEST: handover/* with mixed code+state diff -> marker written"
echo "function f() {}" > "$REPO/code.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add code.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "code creep"

out=$(run_hook)
if [ -f "$m" ]; then
    pass "marker written when code creeps into handover branch"
    lane_full=$(awk -F' [|] ' '{print $3; exit}' "$m" 2>/dev/null || true)
    if [ "$lane_full" = "full" ]; then
        pass "code+state diff wrote a full-lane marker"
    else
        fail "code marker lane '$lane_full' != full" "out: $out"
    fi
else
    fail "expected marker for code-mixed diff" "out: $out"
fi

echo "TEST: SKIP_CR=1 short-circuits"
rm -f "$m"
out=$(
    cd "$REPO"
    SKIP_CR=1 bash "$HOOK" 2>&1
)
if [ -f "$m" ]; then
    fail "SKIP_CR=1 should not write marker" "marker at $m"
else
    pass "SKIP_CR=1 skipped marker write"
fi
case "$out" in
    *"SKIP_CR=1"*) pass "stderr explains SKIP_CR" ;;
    *) fail "expected SKIP_CR message" "actual: $out" ;;
esac

echo "TEST: main branch -> exit 0, no marker"
git -C "$REPO" checkout -q main
m_main=$(marker_path main)
rm -f "$m_main"
rc=0
out=$(run_hook) || rc=$?
if [ "$rc" -ne 0 ]; then
    fail "main branch exit non-zero" "rc=$rc out=$out"
else
    pass "main branch exit 0"
fi
if [ -f "$m_main" ]; then
    fail "main branch should not write marker" "marker at $m_main"
else
    pass "main branch wrote no marker"
fi

echo "TEST: refspec push from main writes marker for pushed branch + local_sha"
git -C "$REPO" checkout -q -b feat/refspec-1540
printf 'function pushed() {}\n' > "$REPO/pushed.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add pushed.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "refspec code"
refspec_sha=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q main
refspec_line="refs/heads/feat/refspec-1540 $refspec_sha refs/heads/feat/refspec-1540 0000000000000000000000000000000000000000"
out=$(run_hook_refs "$refspec_line")
m_refspec=$(marker_path feat/refspec-1540)
if [ -f "$m_refspec" ]; then
    pass "refspec push from main wrote marker for the pushed branch"
    marker_sha=$(awk -F' [|] ' '{print $2; exit}' "$m_refspec" 2>/dev/null || true)
    marker_lane=$(awk -F' [|] ' '{print $3; exit}' "$m_refspec" 2>/dev/null || true)
    marker_remote=$(awk -F' [|] ' '{print $4; exit}' "$m_refspec" 2>/dev/null || true)
    marker_remote_ref=$(awk -F' [|] ' '{print $5; exit}' "$m_refspec" 2>/dev/null || true)
    if [ "$marker_sha" = "$refspec_sha" ]; then
        pass "refspec marker certifies pushed local_sha, not worktree HEAD"
    else
        fail "refspec marker SHA '$marker_sha' != pushed SHA '$refspec_sha'" "out: $out"
    fi
    if [ "$marker_lane" = "full" ] && [ "$marker_remote" = "origin" ] &&
       [ "$marker_remote_ref" = "refs/heads/feat/refspec-1540" ]; then
        pass "refspec marker classifies code full and binds origin destination ref"
    else
        fail "refspec marker lane/remote binding is wrong ('$marker_lane' '$marker_remote' '$marker_remote_ref')" "out: $out"
    fi
else
    fail "refspec push from main should write pushed-branch marker" "out: $out"
fi

zero_sha=0000000000000000000000000000000000000000

echo "TEST: renamed refspec with absent local destination fails closed"
missing_branch=feat/refspec-absent
m_missing=$(marker_path "$missing_branch")
rm -f "$m_missing"
rc=0
out=$(run_hook_refs "refs/heads/feat/refspec-1540 $refspec_sha refs/heads/$missing_branch $zero_sha") || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "absent local destination -> exit 2 (marker identity cannot be cleared safely)"
else
    fail "absent local destination -> expected exit 2 got $rc" "out: $out"
fi
if [ -f "$m_missing" ]; then
    fail "absent local destination must not write an uncleared marker" "marker at $m_missing"
else
    pass "absent local destination wrote no marker"
fi

echo "TEST: renamed refspec with divergent local destination fails closed"
divergent_branch=feat/refspec-divergent
git -C "$REPO" branch "$divergent_branch" main
divergent_sha=$(git -C "$REPO" rev-parse "refs/heads/$divergent_branch")
m_divergent=$(marker_path "$divergent_branch")
rm -f "$m_divergent"
rc=0
out=$(run_hook_refs "refs/heads/feat/refspec-1540 $refspec_sha refs/heads/$divergent_branch $divergent_sha") || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "divergent local destination -> exit 2 (unreviewed pushed SHA not certified)"
else
    fail "divergent local destination -> expected exit 2 got $rc" "out: $out"
fi
if [ -f "$m_divergent" ]; then
    fail "divergent local destination must not write a destination-keyed marker" "marker at $m_divergent"
else
    pass "divergent local destination wrote no marker, so the unsafe chain cannot clear one"
fi

echo "TEST: delete push writes no marker"
rm -f "$m_refspec"
out=$(run_hook_refs "(delete) $zero_sha refs/heads/feat/refspec-1540 $refspec_sha")
if [ -f "$m_refspec" ]; then
    fail "delete push should not write marker" "out: $out"
else
    pass "delete push wrote no marker"
fi

echo "TEST: pushed default branch writes no marker"
main_sha=$(git -C "$REPO" rev-parse main)
rm -f "$m_main"
out=$(run_hook_refs "refs/heads/main $main_sha refs/heads/main $zero_sha")
if [ -f "$m_main" ]; then
    fail "pushed default branch should not write marker" "out: $out"
else
    pass "pushed default branch wrote no marker"
fi

echo "TEST: multiple pushed refs write one marker per destination branch"
git -C "$REPO" checkout -q -b feat/ref-one main
printf 'one\n' > "$REPO/one.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add one.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "ref one"
ref_one_sha=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q -b feat/ref-two main
mkdir -p "$REPO/docs"
printf '# two\n' > "$REPO/docs/two.md"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add docs/two.md
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "ref two"
ref_two_sha=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q main
git -C "$REPO" branch feat/destination-one "$ref_one_sha"
git -C "$REPO" branch feat/destination-two "$ref_two_sha"
multi_refs="refs/heads/feat/ref-one $ref_one_sha refs/heads/feat/destination-one $zero_sha
refs/heads/feat/ref-two $ref_two_sha refs/heads/feat/destination-two $zero_sha"
out=$(run_hook_refs "$multi_refs")
m_one=$(marker_path feat/destination-one)
m_two=$(marker_path feat/destination-two)
if [ -f "$m_one" ] && [ -f "$m_two" ]; then
    pass "multiple pushed refs wrote one marker each"
else
    fail "multiple pushed refs should write both destination markers" "out: $out"
fi
if [ "$(awk -F' [|] ' '{print $2; exit}' "$m_one" 2>/dev/null || true)" = "$ref_one_sha" ] &&
   [ "$(awk -F' [|] ' '{print $2; exit}' "$m_two" 2>/dev/null || true)" = "$ref_two_sha" ]; then
    pass "multiple markers preserve each pushed local_sha"
else
    fail "multiple markers did not preserve their pushed SHAs" "out: $out"
fi

echo "TEST: non-head remote ref is ignored"
m_tag=$(marker_path refs/tags/release-1540)
rm -f "$m_tag"
out=$(run_hook_refs "refs/tags/release-1540 $refspec_sha refs/tags/release-1540 $zero_sha")
if [ -f "$m_tag" ]; then
    fail "tag push should not write a CR marker" "out: $out"
else
    pass "tag push was ignored"
fi

echo "TEST: empty stdin preserves worktree-HEAD fallback"
git -C "$REPO" checkout -q -b feat/empty-stdin main
printf 'fallback\n' > "$REPO/fallback.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add fallback.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "fallback code"
fallback_sha=$(git -C "$REPO" rev-parse HEAD)
m_fallback=$(marker_path feat/empty-stdin)
out=$(run_hook)
if [ -f "$m_fallback" ] && [ "$(awk -F' [|] ' '{print $2; exit}' "$m_fallback" 2>/dev/null || true)" = "$fallback_sha" ]; then
    pass "empty stdin used legacy worktree-HEAD marker path"
else
    fail "empty stdin should preserve worktree-HEAD marker path" "out: $out"
fi
git -C "$REPO" checkout -q main

echo "TEST: empty-stdin up-to-date push mints marker binding from upstream"
git -C "$REPO" checkout -q -b feat/uptodate-2104 main
printf 'function uptodate() {}\n' > "$REPO/uptodate.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add uptodate.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "uptodate code"
uptodate_sha=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" push -q -u origin feat/uptodate-2104
m_uptodate=$(marker_path feat/uptodate-2104)
rm -f "$m_uptodate"
out=$(run_hook)
if [ -f "$m_uptodate" ]; then
    marker_sha=$(awk -F' [|] ' '{print $2; exit}' "$m_uptodate" 2>/dev/null || true)
    marker_remote=$(awk -F' [|] ' '{print $4; exit}' "$m_uptodate" 2>/dev/null || true)
    marker_remote_ref=$(awk -F' [|] ' '{print $5; exit}' "$m_uptodate" 2>/dev/null || true)
    marker_endpoint=$(awk -F' [|] ' '{print $6; exit}' "$m_uptodate" 2>/dev/null || true)
    if [ "$marker_sha" = "$uptodate_sha" ] && [ "$marker_remote" = "origin" ] &&
       [ "$marker_remote_ref" = "refs/heads/feat/uptodate-2104" ] && [ -n "$marker_endpoint" ]; then
        pass "up-to-date empty-stdin push minted a bound marker from the upstream tracking ref"
    else
        fail "up-to-date marker binding wrong (sha=$marker_sha remote=$marker_remote ref=$marker_remote_ref endpoint=$marker_endpoint)" "out: $out"
    fi
else
    fail "up-to-date empty-stdin push should have written a bound marker" "out: $out"
fi
case "$out" in
    *"reminted the marker binding"*) pass "hook explains the up-to-date remint" ;;
    *) fail "expected up-to-date remint message" "actual: $out" ;;
esac
git -C "$REPO" checkout -q main

echo "TEST: empty-stdin fallback preserves an existing BOUND marker it cannot rebind"
git -C "$REPO" checkout -q -b feat/bound-protect-2104 main
printf 'protect\n' > "$REPO/protect.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add protect.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "protect code"
protect_sha=$(git -C "$REPO" rev-parse HEAD)
m_protect=$(marker_path feat/bound-protect-2104)
mkdir -p "$(dirname "$m_protect")"
printf '2026-08-01T00:00:00+00:00 | %s | full | origin | refs/heads/feat/bound-protect-2104 | https://example.com/repo.git | %s\n' \
    "$protect_sha" "$protect_sha" > "$m_protect"
prior_marker_content=$(cat "$m_protect")
out=$(run_hook)
new_marker_content=$(cat "$m_protect" 2>/dev/null || true)
if [ "$new_marker_content" = "$prior_marker_content" ]; then
    pass "empty-stdin fallback left the existing bound marker untouched"
else
    fail "bound marker should not be overwritten by empty-stdin fallback" \
        "before: $prior_marker_content / after: $new_marker_content / out: $out"
fi
case "$out" in
    *"keeping the existing BOUND review-owed marker"*) pass "hook explains it kept the bound marker" ;;
    *) fail "expected bound-marker-preserved message" "actual: $out" ;;
esac
git -C "$REPO" checkout -q main

echo "TEST: feat branch with docs-only diff -> docs-audit marker"
git -C "$REPO" checkout -q -b feat/docs-303
mkdir -p "$REPO/docs"
echo "# guide" > "$REPO/docs/guide.md"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add docs/guide.md
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "docs: add guide"

out=$(run_hook)
m_docs=$(marker_path feat/docs-303)
if [ -f "$m_docs" ]; then
    lane_docs=$(awk -F' [|] ' '{print $3; exit}' "$m_docs" 2>/dev/null || true)
    if [ "$lane_docs" = "docs-audit" ]; then
        pass "docs-only feature diff wrote a docs-audit marker (never zero CR)"
    else
        fail "docs marker lane '$lane_docs' != docs-audit" "out: $out"
    fi
else
    fail "expected docs-audit marker for docs-only feature diff" "out: $out"
fi
case "$out" in
    *"docs-audit marker written"*) pass "stderr explains docs-audit lane" ;;
    *) fail "expected docs-audit-marker message" "actual: $out" ;;
esac
git -C "$REPO" checkout -q main

echo "TEST: docs + handover-state diff (no code) -> docs-audit marker"
git -C "$REPO" checkout -q -b feat/mixed-docs-handover
mkdir -p "$REPO/docs" "$REPO/handovers/$SLUG"
echo "# m" > "$REPO/docs/mixed.md"
echo "state2" > "$REPO/handovers/$SLUG/state2.md"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add docs/mixed.md handovers/"$SLUG"/state2.md
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "docs+handover"

out=$(run_hook)
m_mix=$(marker_path feat/mixed-docs-handover)
if [ -f "$m_mix" ]; then
    lane_mix=$(awk -F' [|] ' '{print $3; exit}' "$m_mix" 2>/dev/null || true)
    if [ "$lane_mix" = "docs-audit" ]; then
        pass "mixed docs+handover (no code) -> docs-audit marker (reviewable doc forces audit)"
    else
        fail "mixed-diff marker lane '$lane_mix' != docs-audit" "out: $out"
    fi
else
    fail "expected docs-audit marker for mixed docs+handover diff" "out: $out"
fi
git -C "$REPO" checkout -q main

echo "TEST: master-default repo — master branch -> exit 0, no marker"
MREPO="$TMP_ROOT/mrepo"
git init -q --initial-branch=master "$MREPO" 2>/dev/null || {
    git init -q "$MREPO"
    git -C "$MREPO" symbolic-ref HEAD refs/heads/master || true
}
git -C "$MREPO" -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init"
git -C "$MREPO" branch -m master 2>/dev/null || true

run_hook_m() { ( cd "$MREPO" && bash "$HOOK" 2>&1 ); }
mmarker_path() {
    local branch="$1" git_dir
    git_dir=$(git -C "$MREPO" rev-parse --git-common-dir)
    case "$git_dir" in /*|?:/*|?:\\*) ;; *) git_dir="$MREPO/$git_dir" ;; esac
    echo "${git_dir}/cr-pending/${branch}"
}

rc=0
out=$(run_hook_m) || rc=$?
mm=$(mmarker_path master)
if [ "$rc" -eq 0 ] && [ ! -f "$mm" ]; then
    pass "master branch -> exit 0, no marker"
else
    fail "master branch -> expected exit 0 + no marker" "rc=$rc marker=$mm out=$out"
fi

echo "TEST: master-default repo — feat branch with code diff -> full marker (diff_base=master)"
git -C "$MREPO" checkout -q -b feat/on-master
echo "function f() {}" > "$MREPO/code.sh"
git -C "$MREPO" -c user.email=t@test.com -c user.name=test add code.sh
git -C "$MREPO" -c user.email=t@test.com -c user.name=test commit -q -m "code"
rc=0
out=$(HIMMEL_REPO="$(cd "$SCRIPT_DIR/../.." && pwd)" run_hook_m) || rc=$?
mfeat=$(mmarker_path feat/on-master)
if [ "$rc" -eq 0 ] && [ -f "$mfeat" ]; then
    lane_m=$(awk -F' [|] ' '{print $3; exit}' "$mfeat" 2>/dev/null || true)
    if [ "$lane_m" = "full" ]; then
        pass "master-default feat+code -> full marker (resolved master as diff base)"
    else
        fail "master-default marker lane '$lane_m' != full" "out: $out"
    fi
else
    fail "expected marker for code diff in master-default repo (proves master base resolved, not skipped)" "out: $out"
fi

echo "TEST: origin/main ahead of local main -> uses origin/main as diff_base"
REPO2="$TMP_ROOT/repo2"
ORIGIN="$TMP_ROOT/origin.git"

git clone -q --bare "$REPO" "$ORIGIN"

git clone -q "$ORIGIN" "$REPO2"
(
    cd "$REPO2"
    git -c user.email=t@test.com -c user.name=t branch -m main 2>/dev/null || true
)

WORK="$TMP_ROOT/work"
git clone -q "$ORIGIN" "$WORK"
echo "advance" > "$WORK/advance.sh"
git -C "$WORK" -c user.email=t@test.com -c user.name=t add advance.sh
git -C "$WORK" -c user.email=t@test.com -c user.name=t commit -q -m "advance main"
git -C "$WORK" push -q origin HEAD:main

git -C "$REPO2" fetch -q origin

git -C "$REPO2" checkout -q -b feat/ancestor-test origin/main
mkdir -p "$REPO2/docs"
echo "# doc" > "$REPO2/docs/note.md"
git -C "$REPO2" -c user.email=t@test.com -c user.name=t add docs/note.md
git -C "$REPO2" -c user.email=t@test.com -c user.name=t commit -q -m "docs only"

hook_out2=$(cd "$REPO2" && bash "$HOOK" 2>&1) || true
m2_dir=$(cd "$REPO2" && git rev-parse --git-common-dir)
case "$m2_dir" in /*|?:/*|?:\\*) ;; *) m2_dir="$REPO2/$m2_dir" ;; esac
m2="${m2_dir}/cr-pending/feat/ancestor-test"
if [ -f "$m2" ]; then
    lane2=$(awk -F' [|] ' '{print $3; exit}' "$m2" 2>/dev/null || true)
    if [ "$lane2" = "docs-audit" ]; then
        pass "ancestor-pref: docs branch off origin/main -> docs-audit marker (diffed origin/main, not stale local main)"
    else
        fail "ancestor-pref: marker lane '$lane2' != docs-audit — likely diffed stale local main (advance.sh leaked)" "out: $hook_out2"
    fi
else
    fail "ancestor-pref: no marker for docs change (expects a docs-audit marker)" "out: $hook_out2"
fi

echo "TEST: origin/main NOT ancestor of local main -> uses local main as diff_base"
REPO3="$TMP_ROOT/repo3"
git clone -q "$ORIGIN" "$REPO3"
echo "local-only" > "$REPO3/localonly.sh"
git -C "$REPO3" -c user.email=t@test.com -c user.name=t add localonly.sh
git -C "$REPO3" -c user.email=t@test.com -c user.name=t commit -q -m "local diverge"
git -C "$REPO3" fetch -q origin
git -C "$REPO3" checkout -q -b feat/diverged-test
echo "code" > "$REPO3/code2.sh"
git -C "$REPO3" -c user.email=t@test.com -c user.name=t add code2.sh
git -C "$REPO3" -c user.email=t@test.com -c user.name=t commit -q -m "code on diverged"

hook_out3=$(cd "$REPO3" && bash "$HOOK" 2>&1) || true
m3_dir=$(cd "$REPO3" && git rev-parse --git-common-dir)
case "$m3_dir" in /*|?:/*|?:\\*) ;; *) m3_dir="$REPO3/$m3_dir" ;; esac
m3="${m3_dir}/cr-pending/feat/diverged-test"
if [ -f "$m3" ]; then
    pass "diverged: marker written (hook ran against local main)"
else
    fail "diverged: expected marker for code diff" "out: $hook_out3"
fi

echo "TEST: unresolvable diff base -> fail CLOSED (exit 2)"
NB="$TMP_ROOT/nobase"
git init -q -b feat/x "$NB"
(
    cd "$NB"
    git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    echo 'function f(){}' > code.sh
    git -c user.email=t@t -c user.name=t add code.sh
    git -c user.email=t@t -c user.name=t commit -q -m "code"
)
rc=0; out=$(cd "$NB" && bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "unresolvable base -> exit 2 (fail closed)"; else fail "unresolvable base -> expected exit 2 got $rc" "out: $out"; fi
rc=0; out=$(cd "$NB" && SKIP_CR=1 bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass "unresolvable base + SKIP_CR=1 -> exit 0 (bypass)"; else fail "SKIP_CR bypass -> expected exit 0 got $rc" "out: $out"; fi

echo "TEST: non-git dir -> rc=2 fail-closed (cannot read branch)"
NG="$TMP_ROOT/nongit"; mkdir -p "$NG"
rc=0; out=$(cd "$NG" && bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "non-git dir -> exit 2"; else fail "non-git dir -> expected exit 2 got $rc" "out: $out"; fi

echo "TEST: linked worktree (primary on main) -> reads worktree branch, writes marker"
WB="$TMP_ROOT/wtbase"
git init -q -b main "$WB"
( cd "$WB"; git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init )
git -C "$WB" worktree add -q -b feat/wt "$TMP_ROOT/wtbase-wt" >/dev/null 2>&1
(
    cd "$TMP_ROOT/wtbase-wt"
    echo 'function f(){}' > code.sh
    git -c user.email=t@t -c user.name=t add code.sh
    git -c user.email=t@t -c user.name=t commit -q -m "code on worktree"
)
wtgd="$WB/.git/worktrees/$(basename "$TMP_ROOT/wtbase-wt")"
rc=0; out=$(cd "$TMP_ROOT/wtbase-wt" && env GIT_DIR="$wtgd" bash "$HOOK" 2>&1) || rc=$?
wm="$WB/.git/cr-pending/feat/wt"
if [ "$rc" -eq 0 ] && [ -f "$wm" ]; then
    pass "linked worktree: read worktree branch (feat/wt) + wrote marker"
else
    fail "linked worktree: expected exit 0 + marker at $wm got rc=$rc" "out: $out"
fi
git -C "$WB" worktree remove --force "$TMP_ROOT/wtbase-wt" >/dev/null 2>&1 || true

echo "TEST: orphan branch (no merge base) -> fail CLOSED (exit 2)"
OB="$TMP_ROOT/orphan"
git init -q -b main "$OB"
(
    cd "$OB"
    git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    git checkout -q --orphan feat/x
    git rm -rfq . 2>/dev/null || true
    echo 'function f(){}' > code.sh
    git -c user.email=t@t -c user.name=t add code.sh
    git -c user.email=t@t -c user.name=t commit -q -m "orphan code"
)
rc=0; out=$(cd "$OB" && bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "orphan branch -> exit 2 (fail closed)"; else fail "orphan branch -> expected exit 2 got $rc" "out: $out"; fi
rc=0; out=$(cd "$OB" && SKIP_CR=1 bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass "orphan branch + SKIP_CR=1 -> exit 0 (bypass)"; else fail "orphan SKIP_CR bypass -> expected exit 0 got $rc" "out: $out"; fi

Z40="0000000000000000000000000000000000000000"

echo "TEST: push to non-origin remote diffs against THAT remote's base (divergent histories)"
PB="$TMP_ROOT/pubbase"
git init -q -b main "$PB"
(
    cd "$PB"
    git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
    echo 'function shared(){}' > shared.sh
    git -c user.email=t@t -c user.name=t add shared.sh
    git -c user.email=t@t -c user.name=t commit -q -m "shared code"
)
pb_tip=$(git -C "$PB" rev-parse --verify refs/heads/main)
pb_init=$(git -C "$PB" rev-parse --verify "refs/heads/main^")
git -C "$PB" update-ref refs/remotes/origin/main "$pb_tip"
git -C "$PB" update-ref refs/remotes/pubremote/main "$pb_init"
git -C "$PB" checkout -q -b feat/pub
rc=0; out=$(cd "$PB" && bash "$HOOK" pubremote "file:///pubdest.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm" ]; then
    pass "pubremote push: marker written (old origin-based diff was empty and would have skipped)"
    pm_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm" 2>/dev/null || true)
    pm_base=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$7); print $7; exit}' "$pm" 2>/dev/null || true)
    if [ "$pm_base" = "$pb_init" ]; then
        pass "pubremote push: marker base B pins refs/remotes/pubremote/main's SHA, not origin's"
    else
        fail "pubremote push: marker base '$pm_base' != pubremote/main ($pb_init)" "out: $out"
    fi
    if [ "$pm_endpoint" = "file:///pubdest.git" ]; then
        pass "pubremote push: marker endpoint E carries the pushed URL"
    else
        fail "pubremote push: marker endpoint '$pm_endpoint' != file:///pubdest.git" "out: $out"
    fi
else
    fail "pubremote push: expected exit 0 + marker at $pm (got rc=$rc)" "out: $out"
fi

echo "TEST: scrub_endpoint strips userinfo from ssh:// (and any scheme://user:pass@) endpoint, not just http(s)"
git -C "$PB" update-ref refs/remotes/sshremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" sshremote "ssh://ghost:s3cr3t@example.com/repo.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_ssh="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_ssh" ]; then
    pm_ssh_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_ssh" 2>/dev/null || true)
    case "$pm_ssh_endpoint" in
        *s3cr3t*|*ghost:*@*)
            fail "ssh:// endpoint userinfo not scrubbed: '$pm_ssh_endpoint'" "out: $out" ;;
        ssh://example.com/repo.git)
            pass "ssh:// endpoint userinfo scrubbed" ;;
        *)
            fail "unexpected scrubbed ssh:// endpoint '$pm_ssh_endpoint'" "out: $out" ;;
    esac
else
    fail "sshremote push: expected exit 0 + marker at $pm_ssh (got rc=$rc)" "out: $out"
fi

echo "TEST: scrub_endpoint leaves a bare scp/ssh username (no password) untouched, since it carries no credential"
git -C "$PB" update-ref refs/remotes/sshbareuser/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" sshbareuser "ssh://git@example.com/repo.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_ssh_bare="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_ssh_bare" ]; then
    pm_ssh_bare_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_ssh_bare" 2>/dev/null || true)
    if [ "$pm_ssh_bare_endpoint" = "ssh://git@example.com/repo.git" ]; then
        pass "bare ssh:// username preserved -- later ls-remote must resolve identity as the pushed endpoint did"
    else
        fail "bare ssh:// username was altered: '$pm_ssh_bare_endpoint'" "out: $out"
    fi
else
    fail "sshbareuser push: expected exit 0 + marker at $pm_ssh_bare (got rc=$rc)" "out: $out"
fi

echo "TEST: a relative push endpoint is canonicalized to an absolute path before the marker binds to it"
git init -q --bare "$TMP_ROOT/relremote.git" >/dev/null
git -C "$PB" update-ref refs/remotes/relremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" relremote "../relremote.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_rel="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_rel" ]; then
    pm_rel_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_rel" 2>/dev/null || true)
    case "$pm_rel_endpoint" in
        /*relremote.git)
            pass "relative endpoint canonicalized to an absolute path" ;;
        *)
            fail "relative endpoint persisted verbatim (not canonicalized): '$pm_rel_endpoint'" "out: $out" ;;
    esac
else
    fail "relremote push: expected exit 0 + marker at $pm_rel (got rc=$rc)" "out: $out"
fi

echo "TEST: a relative endpoint whose path contains a colon after a slash is still canonicalized (not mistaken for scp-style)"
git init -q --bare "$PB/a:b.git" >/dev/null
git -C "$PB" update-ref refs/remotes/colonrel/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" colonrel "./a:b.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_colonrel="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_colonrel" ]; then
    pm_colonrel_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_colonrel" 2>/dev/null || true)
    case "$pm_colonrel_endpoint" in
        /*a:b.git)
            pass "relative path with a post-slash colon canonicalized, not mistaken for scp-style" ;;
        *)
            fail "relative path with a post-slash colon persisted verbatim: '$pm_colonrel_endpoint'" "out: $out" ;;
    esac
else
    fail "colonrel push: expected exit 0 + marker at $pm_colonrel (got rc=$rc)" "out: $out"
fi

echo "TEST: an uncanonicalizable relative endpoint fails CLOSED rather than persisting verbatim"
rc=0; out=$(cd "$PB" && bash "$HOOK" relremote "../does-not-exist.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "uncanonicalizable relative endpoint -> exit 2 (fail closed)"
else
    fail "uncanonicalizable relative endpoint -> expected exit 2 got $rc" "out: $out"
fi
case "$out" in
    *"cannot canonicalize push endpoint"*)
        pass "uncanonicalizable relative endpoint: refusal names the specific reason" ;;
    *)
        fail "uncanonicalizable relative endpoint: refusal must name the canonicalization failure" "out: $out" ;;
esac
case "$out" in
    *"../does-not-exist.git"*)
        pass "uncanonicalizable relative endpoint: refusal names the actual offending endpoint, not an empty value" ;;
    *)
        fail "uncanonicalizable relative endpoint: refusal must quote the original endpoint (../does-not-exist.git), not whatever the failed canonicalize_endpoint call left behind" "out: $out" ;;
esac

echo "TEST: a bare relative endpoint that only exists with git's .git suffix is canonicalized, not refused"
git init -q --bare "$TMP_ROOT/sufremote.git" >/dev/null
git -C "$PB" update-ref refs/remotes/sufremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" sufremote "../sufremote" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_suf="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_suf" ]; then
    pm_suf_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_suf" 2>/dev/null || true)
    case "$pm_suf_endpoint" in
        /*sufremote.git) pass "../sufremote resolved to the absolute sufremote.git" ;;
        *) fail "suffix endpoint not canonicalized to the .git directory: '$pm_suf_endpoint'" "out: $out" ;;
    esac
else
    fail "sufremote push: expected exit 0 + marker at $pm_suf (got rc=$rc)" "out: $out"
fi

echo "TEST: a relative gitfile endpoint is followed to the directory it names"
git init -q --bare "$TMP_ROOT/gfreal.git" >/dev/null
printf 'gitdir: %s\n' "$TMP_ROOT/gfreal.git" > "$TMP_ROOT/gfremote"
git -C "$PB" update-ref refs/remotes/gfremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" gfremote "../gfremote" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_gf="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_gf" ]; then
    pm_gf_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_gf" 2>/dev/null || true)
    case "$pm_gf_endpoint" in
        /*gfreal.git) pass "gitfile endpoint resolved to the directory it names" ;;
        *) fail "gitfile endpoint not followed: '$pm_gf_endpoint'" "out: $out" ;;
    esac
else
    fail "gitfile push: expected exit 0 + marker at $pm_gf (got rc=$rc)" "out: $out"
fi

echo "TEST: a CRLF gitfile endpoint is followed like git does (trailing CR stripped)"
printf 'gitdir: %s\r\n' "$TMP_ROOT/gfreal.git" > "$TMP_ROOT/gfremotecr"
git -C "$PB" update-ref refs/remotes/gfremotecr/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" gfremotecr "../gfremotecr" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_gfcr="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_gfcr" ]; then
    pm_gfcr_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_gfcr" 2>/dev/null || true)
    case "$pm_gfcr_endpoint" in
        /*gfreal.git) pass "CRLF gitfile endpoint resolved to the directory it names" ;;
        *) fail "CRLF gitfile endpoint not followed: '$pm_gfcr_endpoint'" "out: $out" ;;
    esac
else
    fail "CRLF gitfile push: expected exit 0 + marker at $pm_gfcr (got rc=$rc)" "out: $out"
fi

echo "TEST: a gitfile wins over a sibling .git directory, as git resolves it"
git init -q --bare "$TMP_ROOT/gfboth.git" >/dev/null
printf 'gitdir: %s\n' "$TMP_ROOT/gfreal.git" > "$TMP_ROOT/gfboth"
git -C "$PB" update-ref refs/remotes/gfboth/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" gfboth "../gfboth" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_gfb="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_gfb" ]; then
    pm_gfb_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_gfb" 2>/dev/null || true)
    case "$pm_gfb_endpoint" in
        /*gfreal.git) pass "gitfile endpoint beats the sibling .git directory" ;;
        *) fail "sibling .git directory chosen over the gitfile: '$pm_gfb_endpoint'" "out: $out" ;;
    esac
else
    fail "gitfile-vs-sibling push: expected exit 0 + marker at $pm_gfb (got rc=$rc)" "out: $out"
fi

echo "TEST: a gitfile with a RELATIVE gitdir: joins against the gitfile's directory, not the cwd"
mkdir -p "$TMP_ROOT/sub/deep"
printf 'gitdir: ../../gfreal.git\n' > "$TMP_ROOT/sub/deep/gfrel"
git -C "$PB" update-ref refs/remotes/gfrel/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" gfrel "../sub/deep/gfrel" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_gfrel="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_gfrel" ]; then
    pm_gfrel_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_gfrel" 2>/dev/null || true)
    case "${pm_gfrel_endpoint}" in
        /*gfreal.git) pass "relative gitdir joined against the gitfile directory" ;;
        *) fail "relative gitdir resolved against the wrong directory: '${pm_gfrel_endpoint}'" "out: $out" ;;
    esac
else
    fail "gfrel push: expected exit 0 + marker at $pm_gfrel (got rc=$rc)" "out: $out"
fi

echo "TEST: a symlinked parent plus .. resolves physically (cd -P), as git does"
mkdir -p "$TMP_ROOT/symreal/a/b"
git init -q --bare "$TMP_ROOT/symreal/a/symrepo.git" >/dev/null
git init -q --bare "$TMP_ROOT/symrepo.git" >/dev/null
ln -sfn symreal/a/b "$TMP_ROOT/symlink"
git -C "$PB" update-ref refs/remotes/symremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" symremote "../symlink/../symrepo.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_sym="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_sym" ]; then
    pm_sym_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_sym" 2>/dev/null || true)
    case "${pm_sym_endpoint}" in
        /*symreal/a/symrepo.git) pass "symlink + .. resolved physically" ;;
        *) fail "logical resolution diverged from git's physical resolution: '${pm_sym_endpoint}'" "out: $out" ;;
    esac
else
    fail "symremote push: expected exit 0 + marker at $pm_sym (got rc=$rc)" "out: $out"
fi

echo "TEST: a gitfile at <path>.git is followed like a gitfile at <path>"
printf 'gitdir: %s\n' "$TMP_ROOT/gfreal.git" > "$TMP_ROOT/gfsuf.git"
git -C "$PB" update-ref refs/remotes/gfsufremote/main "$pb_init"
rc=0; out=$(cd "$PB" && bash "$HOOK" gfsufremote "../gfsuf" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
pm_gfsuf="$PB/.git/cr-pending/feat/pub"
if [ "$rc" -eq 0 ] && [ -f "$pm_gfsuf" ]; then
    pm_gfsuf_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$pm_gfsuf" 2>/dev/null || true)
    case "${pm_gfsuf_endpoint}" in
        /*gfreal.git) pass "gitfile at <path>.git followed" ;;
        *) fail "gitfile at <path>.git not followed: '${pm_gfsuf_endpoint}'" "out: $out" ;;
    esac
else
    fail "gfsufremote push: expected exit 0 + marker at $pm_gfsuf (got rc=$rc)" "out: $out"
fi

echo "TEST: a relative file that is not a gitfile still fails closed"
printf 'not a gitfile\n' > "$TMP_ROOT/plainfile"
rc=0; out=$(cd "$PB" && bash "$HOOK" relremote "../plainfile" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "non-gitfile relative file -> exit 2"; else fail "non-gitfile relative file -> expected exit 2 got $rc" "out: $out"; fi

echo "TEST: push to a remote with NO local tracking ref -> fail CLOSED naming the missing ref"
rc=0; out=$(cd "$PB" && bash "$HOOK" nowhere "file:///nowhere.git" <<< "refs/heads/feat/pub $pb_tip refs/heads/feat/pub $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "unfetched pushed remote -> exit 2 (fail closed)"; else fail "unfetched pushed remote -> expected exit 2 got $rc" "out: $out"; fi
case "$out" in
    *"no tracking ref refs/remotes/nowhere/main for pushed remote 'nowhere'"*)
        pass "refusal names the missing tracking ref (reason-specific)" ;;
    *)
        fail "refusal must name refs/remotes/nowhere/main" "out: $out" ;;
esac

echo "TEST: explicit-URL push (no named remote) resolves the FORK's OWN base"
FX="$TMP_ROOT/forkbase"
git init -q -b main "$FX"
touch "$FX/.single-writer"
(
    cd "$FX"
    git -c user.email=t@t -c user.name=t commit -q --allow-empty -m "shared init"
    echo 'function forkonly(){}' > fork.sh
    git -c user.email=t@t -c user.name=t add fork.sh
    git -c user.email=t@t -c user.name=t commit -q -m "fork-only commit"
)
fx_fork_tip=$(git -C "$FX" rev-parse --verify main)
fx_origin_tip=$(git -C "$FX" rev-parse --verify main^)
git -C "$FX" update-ref refs/remotes/origin/main "$fx_origin_tip"
FORK_BARE="$TMP_ROOT/fork-explicit.git"
git clone -q --bare "$FX" "$FORK_BARE"
FORK_URL="file://$FORK_BARE"
git -C "$FX" checkout -q -b feat/urlpush main
echo 'function urlfeature(){}' > "$FX/urlfeature.sh"
git -C "$FX" add urlfeature.sh
git -C "$FX" -c user.email=t@t -c user.name=t commit -q -m "worker feature on top of fork base"
fx_feat_sha=$(git -C "$FX" rev-parse --verify feat/urlpush)

rc=0; out=$(cd "$FX" && bash "$HOOK" "$FORK_URL" "$FORK_URL" <<< "refs/heads/feat/urlpush $fx_feat_sha refs/heads/feat/urlpush $Z40" 2>&1) || rc=$?
fxm="$FX/.git/cr-pending/feat/urlpush"
if [ "$rc" -eq 0 ] && [ -f "$fxm" ]; then
    pass "explicit-URL fork push: marker written (no named remote, no refs/remotes/<url>/main required)"
    fxm_base=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$7); print $7; exit}' "$fxm" 2>/dev/null || true)
    if [ "$fxm_base" = "$fx_fork_tip" ]; then
        pass "explicit-URL fork push: marker base pins the FORK's own HEAD, not origin's"
    else
        fail "explicit-URL fork push: marker base '$fxm_base' != fork tip ($fx_fork_tip)" "out: $out"
    fi
else
    fail "explicit-URL fork push: expected exit 0 + marker at $fxm (got rc=$rc)" "out: $out"
fi

echo "TEST: explicit-URL push to an UNREACHABLE fork -> fail CLOSED naming a satisfiable remedy"
rc=0; out=$(cd "$FX" && bash "$HOOK" "file://$TMP_ROOT/no-such-fork.git" "file://$TMP_ROOT/no-such-fork.git" <<< "refs/heads/feat/urlpush $fx_feat_sha refs/heads/feat/urlpush $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "unreachable explicit-URL fork -> exit 2 (fail closed)"; else fail "unreachable explicit-URL fork -> expected exit 2 got $rc" "out: $out"; fi
case "$out" in
    *"git fetch file://"*", then retry"*)
        fail "refusal still prints the broken remedy (git fetch <url> can never create refs/remotes/<url>/*)" "out: $out" ;;
    *"could not fetch the default branch from"*)
        pass "refusal names a satisfiable remedy (retry / SKIP_CR / --no-verify), not the broken one" ;;
    *)
        fail "unexpected refusal message" "out: $out" ;;
esac

echo "TEST: explicit-URL push after the fork REWINDS its default branch -> scratch ref still refreshes"
git -C "$FORK_BARE" update-ref refs/heads/main "$fx_origin_tip"
rc=0; out=$(cd "$FX" && bash "$HOOK" "$FORK_URL" "$FORK_URL" <<< "refs/heads/feat/urlpush $fx_feat_sha refs/heads/feat/urlpush $Z40" 2>&1) || rc=$?
fxm_rewind_base=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$7); print $7; exit}' "$fxm" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$fxm_rewind_base" = "$fx_origin_tip" ]; then
    pass "rewound fork -> scratch ref force-refreshes to the fork's NEW tip, push still succeeds"
else
    fail "rewound fork -> expected exit 0 + base=$fx_origin_tip, got rc=$rc base='$fxm_rewind_base'" "out: $out"
fi

echo "TEST: explicit-URL push does not clobber the caller's own FETCH_HEAD"
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\t\tsentinel from a real manual fetch moments earlier\n' > "$FX/.git/FETCH_HEAD"
fetch_head_before=$(cat "$FX/.git/FETCH_HEAD")
rc=0; out=$(cd "$FX" && bash "$HOOK" "$FORK_URL" "$FORK_URL" <<< "refs/heads/feat/urlpush $fx_feat_sha refs/heads/feat/urlpush $Z40" 2>&1) || rc=$?
fetch_head_after=$(cat "$FX/.git/FETCH_HEAD" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$fetch_head_after" = "$fetch_head_before" ]; then
    pass "explicit-URL push preserves the caller's own FETCH_HEAD"
else
    fail "explicit-URL push clobbered FETCH_HEAD (before='$fetch_head_before' after='$fetch_head_after' rc=$rc)" "out: $out"
fi

echo "TEST: explicit-URL push to an unreachable fork with embedded credentials -> refusal does not leak them"
rc=0; out=$(cd "$FX" && bash "$HOOK" "https://x-access-token:sekrit456@127.0.0.1:1/no-such-fork.git" "https://x-access-token:sekrit456@127.0.0.1:1/no-such-fork.git" <<< "refs/heads/feat/urlpush $fx_feat_sha refs/heads/feat/urlpush $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "unreachable credentialed fork URL -> exit 2 (fail closed)"; else fail "unreachable credentialed fork URL -> expected exit 2 got $rc" "out: $out"; fi
case "$out" in
    *"sekrit456"*)
        fail "refusal message leaks the embedded credential" "out: $out" ;;
    *"could not fetch the default branch from"*)
        pass "refusal names the scrubbed endpoint, not the raw credentialed URL" ;;
    *)
        fail "unexpected refusal message" "out: $out" ;;
esac

echo "TEST: http(s) credentials are scrubbed from the marker endpoint"
git -C "$REPO" checkout -q -b feat/scrub main
echo 'function s(){}' > "$REPO/scrub.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add scrub.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "code"
scrub_sha=$(git -C "$REPO" rev-parse --verify refs/heads/feat/scrub)
rc=0; out=$(cd "$REPO" && bash "$HOOK" origin "https://x-access-token:sekrit123@example.com/repo.git" <<< "refs/heads/feat/scrub $scrub_sha refs/heads/feat/scrub $Z40" 2>&1) || rc=$?
sm=$(marker_path feat/scrub)
sm_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$sm" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$sm_endpoint" = "https://example.com/repo.git" ]; then
    pass "userinfo stripped: endpoint is https://example.com/repo.git"
else
    fail "expected scrubbed endpoint, got '$sm_endpoint' (rc=$rc)" "out: $out"
fi
if [ -f "$sm" ] && grep -q "sekrit123" "$sm"; then
    fail "marker leaks the credential into plaintext under .git"
else
    pass "marker carries no credential material"
fi
sm_remote=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$4); print $4; exit}' "$sm" 2>/dev/null || true)
if [ "$sm_remote" = "origin" ]; then
    pass "named-remote push: marker field 4 stays the remote NAME (guards the ticket's byte-for-byte-unaffected requirement against the explicit-URL scrub branch scope-creeping onto named remotes)"
else
    fail "named-remote push: field 4 changed to '$sm_remote', expected 'origin' unchanged" "out: $out"
fi

echo "TEST: an https PAT carried as a bare username (no password) is still scrubbed as a credential"
rc=0; out=$(cd "$REPO" && bash "$HOOK" origin "https://ghp_TOKEN@example.com/repo.git" <<< "refs/heads/feat/scrub $scrub_sha refs/heads/feat/scrub $Z40" 2>&1) || rc=$?
sm_tok_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$sm" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$sm_tok_endpoint" = "https://example.com/repo.git" ]; then
    pass "https bare-username PAT stripped: endpoint is https://example.com/repo.git"
else
    fail "expected the PAT stripped, got '$sm_tok_endpoint' (rc=$rc)" "out: $out"
fi
if [ -f "$sm" ] && grep -q "ghp_TOKEN" "$sm"; then
    fail "marker leaks the bare-username PAT into plaintext under .git"
else
    pass "marker carries no PAT material"
fi

echo "TEST: CodeRabbit (dd570f08) -- an '@' in the query string or fragment is not mistaken for userinfo"
rc=0; out=$(cd "$REPO" && bash "$HOOK" origin "https://example.com?contact=alice@example.org" <<< "refs/heads/feat/scrub $scrub_sha refs/heads/feat/scrub $Z40" 2>&1) || rc=$?
sm_q_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$sm" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$sm_q_endpoint" = "https://example.com?contact=alice@example.org" ]; then
    pass "query-string '@' left untouched, host is still example.com"
else
    fail "expected the query string preserved and host to stay example.com, got '$sm_q_endpoint'" "out: $out"
fi

echo "TEST: ref push without an endpoint URL -> fail CLOSED naming the missing binding"
rc=0; out=$(cd "$REPO" && bash "$HOOK" origin <<< "refs/heads/feat/scrub $scrub_sha refs/heads/feat/scrub $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then pass "missing endpoint URL -> exit 2 (fail closed)"; else fail "missing endpoint URL -> expected exit 2 got $rc" "out: $out"; fi
case "$out" in
    *"no push endpoint URL"*) pass "refusal names the missing endpoint binding (reason-specific)" ;;
    *) fail "refusal must say 'no push endpoint URL'" "out: $out" ;;
esac

run_hook_gated() {
    local refs="$1"
    (
        cd "$REPO"
        unset PUSH_FOREIGN_REF_OK
        bash "$HOOK" origin https://example.com/repo.git <<< "$refs" 2>&1
    )
}

git -C "$REPO" checkout -q -b feat/foreign-1809 main
echo 'function fr(){}' > "$REPO/foreign.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add foreign.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "code"
foreign_sha=$(git -C "$REPO" rev-parse --verify refs/heads/feat/foreign-1809)
foreign_line="refs/heads/feat/foreign-1809 $foreign_sha refs/heads/feat/foreign-1809 $Z40"

echo "TEST: pushing a branch that is not the checked-out one -> refused"
git -C "$REPO" checkout -q main
rc=0; out=$(run_hook_gated "$foreign_line") || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "foreign-ref push -> exit 2 (fail closed)"
else
    fail "foreign-ref push -> expected exit 2 got $rc" "out: $out"
fi
case "$out" in
    *"working tree of 'main'"*"you are pushing 'feat/foreign-1809'"*)
        pass "refusal names BOTH the linted branch and the pushed branch" ;;
    *)
        fail "refusal must name main and feat/foreign-1809" "out: $out" ;;
esac
case "$out" in
    *"LAUNCHING shell"*)
        fail "refusal must not say a per-call prefix cannot reach the hook" "out: $out" ;;
    *"PUSH_FOREIGN_REF_OK=1 git push"*)
        pass "refusal names the per-command prefix remedy" ;;
    *)
        fail "refusal must name the PUSH_FOREIGN_REF_OK=1 git push remedy" "out: $out" ;;
esac
if [ ! -f "$(marker_path feat/foreign-1809)" ]; then
    pass "refusal happens before any marker work"
else
    fail "a marker was written despite the foreign-ref refusal"
fi

echo "TEST: PUSH_FOREIGN_REF_OK=1 exempts the foreign-ref push"
rc=0; out=$(run_hook_refs "$foreign_line") || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$(marker_path feat/foreign-1809)" ]; then
    pass "PUSH_FOREIGN_REF_OK=1 -> push proceeds and the marker is written"
else
    fail "PUSH_FOREIGN_REF_OK=1 should exempt the refusal (rc=$rc)" "out: $out"
fi
rm -f "$(marker_path feat/foreign-1809)"

echo "TEST: pushing the checked-out branch passes the foreign-ref check"
git -C "$REPO" checkout -q feat/foreign-1809
rc=0; out=$(run_hook_gated "$foreign_line") || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$(marker_path feat/foreign-1809)" ]; then
    pass "same-branch push -> not refused (marker written as usual)"
else
    fail "same-branch push must pass the foreign-ref check (rc=$rc)" "out: $out"
fi

echo "TEST: a delete push names no working-tree content -> exempt"
rc=0; out=$(run_hook_gated "(delete) $Z40 refs/heads/feat/some-other-branch $foreign_sha") || rc=$?
if [ "$rc" -eq 0 ]; then
    pass "delete push (local ref '(delete)') -> not refused"
else
    fail "delete push must be exempt from the foreign-ref refusal (rc=$rc)" "out: $out"
fi
rc=0; out=$(run_hook_gated "refs/heads/feat/some-other-branch $Z40 refs/heads/feat/some-other-branch $foreign_sha") || rc=$?
if [ "$rc" -eq 0 ]; then
    pass "delete push (all-zero local SHA) -> not refused"
else
    fail "zero-SHA delete must be exempt from the foreign-ref refusal (rc=$rc)" "out: $out"
fi

echo "TEST: a raw commit pushed onto a branch is refused even from that branch's worktree"
older_sha=$(git -C "$REPO" rev-parse --verify "refs/heads/feat/foreign-1809^")
rc=0; out=$(run_hook_gated "$older_sha $older_sha refs/heads/feat/foreign-1809 $Z40") || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "sha:refs/heads/<b> push -> exit 2 (the linted tree is not the pushed commit)"
else
    fail "a non-HEAD commit pushed onto a branch must be refused (rc=$rc)" "out: $out"
fi

echo "TEST: a tag push carries no working-tree claim -> exempt"
rc=0; out=$(run_hook_gated "refs/tags/v1809 $foreign_sha refs/tags/v1809 $Z40") || rc=$?
if [ "$rc" -eq 0 ]; then
    pass "tag destination -> not refused"
else
    fail "tag push must be exempt from the foreign-ref refusal (rc=$rc)" "out: $out"
fi

echo "TEST: detached HEAD -> refused (no branch's working tree matches the push)"
git -C "$REPO" checkout -q --detach
rc=0; out=$(run_hook_gated "$foreign_line") || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "detached HEAD -> exit 2 (fail closed)"
else
    fail "detached HEAD -> expected exit 2 got $rc" "out: $out"
fi
case "$out" in
    *"working tree of 'detached HEAD'"*)
        pass "detached-HEAD refusal says so instead of naming an empty branch" ;;
    *)
        fail "detached-HEAD refusal must name 'detached HEAD'" "out: $out" ;;
esac
git -C "$REPO" checkout -q main

LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"

lock_root() {
    local git_dir
    git_dir=$(git -C "$REPO" rev-parse --git-common-dir)
    case "$git_dir" in
        /*|?:/*|?:\\*) ;;
        *)             git_dir="$REPO/$git_dir" ;;
    esac
    echo "${git_dir}/himmel-cr-marker"
}

git -C "$REPO" checkout -q -b feat/lock-1558 main
echo 'function locked(){}' > "$REPO/locked.sh"
git -C "$REPO" -c user.email=t@test.com -c user.name=test add locked.sh
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q -m "code"
lock_sha=$(git -C "$REPO" rev-parse --verify refs/heads/feat/lock-1558)
lock_line="refs/heads/feat/lock-1558 $lock_sha refs/heads/feat/lock-1558 $Z40"
m_lock=$(marker_path feat/lock-1558)

echo "TEST: a held marker lock refuses the push instead of overwriting the marker"
rm -f "$m_lock"
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$LOCK_LIB" \
    acquire "$REPO" feat/lock-1558 clear-cr-marker >/dev/null 2>&1
export REVIEW_MARKER_LOCK_WAIT_SECONDS=1
rc=0; out=$(run_hook_refs "$lock_line") || rc=$?
unset REVIEW_MARKER_LOCK_WAIT_SECONDS
if [ "$rc" -eq 2 ]; then
    pass "held marker lock -> exit 2 (fail closed)"
else
    fail "held marker lock -> expected exit 2 got $rc" "out: $out"
fi
case "$out" in
    *"holds the review-owed marker lock"*)
        pass "the refusal names the lock, not a generic marker-write failure" ;;
    *)
        fail "held-lock refusal must name the lock" "out: $out" ;;
esac
case "$out" in
    *'"lane":"clear-cr-marker"'*)
        pass "the refusal names the holder (owner.json), not just a timeout" ;;
    *)
        fail "held-lock refusal must name the holder" "out: $out" ;;
esac
if [ -f "$m_lock" ]; then
    fail "a push that could not take the lock must not write the marker anyway" "marker at $m_lock"
else
    pass "no marker written while another writer holds the lock"
fi

echo "TEST: a stale marker lock is reclaimed, not waited out forever"
lockdir=""
for d in "$(lock_root)"/*.lock; do
    if [ -d "$d" ]; then lockdir="$d"; break; fi
done
if [ -n "$lockdir" ]; then
    printf '{"pid":1,"lane":"clear-cr-marker","branch":"feat/lock-1558","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":%s}\n' \
        "$(( $(date +%s) - 4000 ))" > "$lockdir/owner.json"
    pass "stale-lock fixture prepared"
else
    fail "stale-lock fixture: no lock dir under $(lock_root)"
fi
rc=0; out=$(run_hook_refs "$lock_line") || rc=$?
if [ "$rc" -eq 0 ]; then
    pass "stale marker lock -> reclaimed, push proceeds"
else
    fail "stale marker lock -> expected exit 0 got $rc" "out: $out"
fi
case "$out" in
    *"RECLAIMING a stale lock"*)
        pass "the reclaim leaves a loud trail" ;;
    *)
        fail "a reclaimed stale lock must be announced, not silent" "out: $out" ;;
esac
if [ -f "$m_lock" ]; then
    pass "the marker is written after the reclaim"
else
    fail "reclaimed lock: the marker should have been written" "out: $out"
fi
if [ -d "$lockdir" ]; then
    fail "the marker lock must be released after the write" "still at $lockdir"
else
    pass "the marker lock is released after the write"
fi

echo "TEST: an EMPTY holder record after acquire refuses the push before the marker is written"
stub_tree="$TMP_ROOT/emptyowner"
stub_lock_root=$(lock_root)
mkdir -p "$stub_tree/scripts/hooks" "$stub_tree/scripts/guardrails" "$stub_tree/scripts/lib"
cp "$HOOK" "$stub_tree/scripts/hooks/check-cr-before-push.sh"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$stub_tree/scripts/guardrails/lib.sh"
cp "$SCRIPT_DIR/../lib/pr-head-reviewed.sh" "$stub_tree/scripts/lib/"
cp "$LOCK_LIB" "$stub_tree/scripts/lib/shared-branch-lock-real.sh"
cat > "$stub_tree/scripts/lib/shared-branch-lock.sh" <<STUB
#!/usr/bin/env bash
rc=0
bash "$stub_tree/scripts/lib/shared-branch-lock-real.sh" "\$@" || rc=\$?
if [ "\$rc" -eq 0 ] && { [ "\$1" = "acquire" ] || [ "\$1" = "acquire-wait" ]; }; then
    for d in "$stub_lock_root"/*.lock; do
        [ -d "\$d" ] && : > "\$d/owner.json"
    done
fi
exit \$rc
STUB
rm -f "$m_lock"
rc=0
out=$(cd "$REPO" && bash "$stub_tree/scripts/hooks/check-cr-before-push.sh" \
    origin https://example.com/repo.git <<< "$lock_line" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "empty holder record -> exit 2 (fail closed)"
else
    fail "empty holder record -> expected exit 2 got $rc" "out: $out"
fi
case "$out" in
    *"holder record is EMPTY"*)
        pass "the refusal names the unreadable holder record, not a generic lock timeout" ;;
    *)
        fail "empty-record refusal must name the holder record" "out: $out" ;;
esac
if [ -f "$m_lock" ]; then
    fail "a push whose exclusion cannot be proven must not write the marker" "marker at $m_lock"
else
    pass "no marker written when the holder record is empty"
fi
lockdir=""
for d in "$stub_lock_root"/*.lock; do
    if [ -d "$d" ]; then lockdir="$d"; break; fi
done
if [ -n "$lockdir" ]; then
    pass "the lock is LEFT ALONE rather than released without ownership evidence"
    rm -rf "$lockdir"
else
    fail "empty holder record: the lock must not be released on an unprovable ownership"
fi
git -C "$REPO" checkout -q main

echo "TEST: P1(a) — fork base already contains the tip -> refused, not skipped"
ORIGIN_P1="$TMP_ROOT/p1-origin.git"
git init -q --bare -b main "$ORIGIN_P1"
ATT="$TMP_ROOT/p1-attacker"
git init -q -b main "$ATT"
git -C "$ATT" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$ATT" push -q "$ORIGIN_P1" main
git -C "$ATT" remote add origin "$ORIGIN_P1"
git -C "$ATT" fetch -q origin
git -C "$ATT" checkout -q -b feat/sneaky main
echo 'function sneaky(){}' > "$ATT/sneaky.sh"
git -C "$ATT" add sneaky.sh
git -C "$ATT" -c user.email=a@t -c user.name=a commit -q -m "sneaky, never sent to origin"
sneaky_sha=$(git -C "$ATT" rev-parse HEAD)
P1_FORK="$TMP_ROOT/p1-fork.git"
git clone -q --bare "$ATT" "$P1_FORK"
P1_FORK_URL="file://$P1_FORK"
rc=0
out=$(cd "$ATT" && bash "$HOOK" "$P1_FORK_URL" "$P1_FORK_URL" <<< "refs/heads/feat/sneaky $sneaky_sha refs/heads/feat/sneaky $Z40" 2>&1) || rc=$?
sneaky_marker="$ATT/.git/cr-pending/feat/sneaky"
if [ "$rc" -eq 2 ] && [ ! -f "$sneaky_marker" ]; then
    pass "P1(a): fork-base-contains-tip is refused, not silently skipped"
else
    fail "P1(a): expected exit 2 + no marker" "rc=$rc marker=$([ -f "$sneaky_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"NOT reachable from"*"main"*) pass "P1(a) refusal names the real reason (unreachable from origin)" ;;
    *) fail "P1(a) refusal should name origin-unreachability" "out: $out" ;;
esac

echo "TEST: P1(b) — locally rewritten refs/remotes/origin/main -> refused, not skipped"
B2="$TMP_ROOT/p1-b2"
git clone -q "$ORIGIN_P1" "$B2"
git -C "$B2" branch -m main 2>/dev/null || true
git -C "$B2" checkout -q -b feat/sneaky2 main
echo 'function sneaky2(){}' > "$B2/sneaky2.sh"
git -C "$B2" add sneaky2.sh
git -C "$B2" -c user.email=b@t -c user.name=b commit -q -m "sneaky2, never sent to origin"
sneaky2_sha=$(git -C "$B2" rev-parse HEAD)
git -C "$B2" update-ref refs/remotes/origin/main "$sneaky2_sha"
rc=0
out=$(cd "$B2" && bash "$HOOK" origin "$ORIGIN_P1" <<< "refs/heads/feat/sneaky2 $sneaky2_sha refs/heads/feat/sneaky2 $Z40" 2>&1) || rc=$?
sneaky2_marker="$B2/.git/cr-pending/feat/sneaky2"
if [ "$rc" -eq 2 ] && [ ! -f "$sneaky2_marker" ]; then
    pass "P1(b): locally-rewritten origin/main tracking ref is refused, not silently skipped"
else
    fail "P1(b): expected exit 2 + no marker" "rc=$rc marker=$([ -f "$sneaky2_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"NOT reachable from"*"main"*"freshly fetched"*) pass "P1(b) refusal names the real reason (unreachable from origin, after a fresh re-fetch)" ;;
    *) fail "P1(b) refusal should name origin-unreachability" "out: $out" ;;
esac

echo "TEST: P1(c)/codex-1 — forged origin/main tracking ref survives a fetch whose remote.origin.fetch has been cleared -> still refused"
B2C="$TMP_ROOT/p1-b2c"
git clone -q "$ORIGIN_P1" "$B2C"
git -C "$B2C" branch -m main 2>/dev/null || true
git -C "$B2C" checkout -q -b feat/sneaky2c main
echo 'function sneaky2c(){}' > "$B2C/sneaky2c.sh"
git -C "$B2C" add sneaky2c.sh
git -C "$B2C" -c user.email=b@t -c user.name=b commit -q -m "sneaky2c, never sent to origin"
sneaky2c_sha=$(git -C "$B2C" rev-parse HEAD)
git -C "$B2C" update-ref refs/remotes/origin/main "$sneaky2c_sha"
git -C "$B2C" config --unset-all remote.origin.fetch || true
rc=0
out=$(cd "$B2C" && bash "$HOOK" origin "$ORIGIN_P1" <<< "refs/heads/feat/sneaky2c $sneaky2c_sha refs/heads/feat/sneaky2c $Z40" 2>&1) || rc=$?
sneaky2c_marker="$B2C/.git/cr-pending/feat/sneaky2c"
if [ "$rc" -eq 2 ] && [ ! -f "$sneaky2c_marker" ]; then
    pass "P1(c)/codex-1: cleared remote.origin.fetch does not resurrect the forged-tracking-ref bypass"
else
    fail "P1(c)/codex-1: expected exit 2 + no marker" "rc=$rc marker=$([ -f "$sneaky2c_marker" ] && echo present || echo absent) / out: $out"
fi

echo "TEST: round-2 codex-1 — fetchurl/pushurl divergence: refreshing origin/main via a repointed FETCH url must not launder a push whose real destination is untouched -> refused, not skipped"
R2_ORIGIN="$TMP_ROOT/r2-real-origin.git"
git init -q --bare -b main "$R2_ORIGIN"
R2_SEED="$TMP_ROOT/r2-seed"
git init -q -b main "$R2_SEED"
git -C "$R2_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R2_SEED" push -q "$R2_ORIGIN" main
PUSHER="$TMP_ROOT/r2-pusher"
git clone -q "$R2_ORIGIN" "$PUSHER"
git -C "$PUSHER" checkout -q -b feat/r2sneaky main
echo 'function r2sneaky(){}' > "$PUSHER/r2sneaky.sh"
git -C "$PUSHER" add r2sneaky.sh
git -C "$PUSHER" -c user.email=b@t -c user.name=b commit -q -m "r2sneaky, never reviewed"
r2_sha=$(git -C "$PUSHER" rev-parse HEAD)
R2_FORK="$TMP_ROOT/r2-fork.git"
git init -q --bare -b main "$R2_FORK"
git -C "$PUSHER" push -q "$R2_FORK" feat/r2sneaky:main
git -C "$PUSHER" remote set-url origin "$R2_FORK"
git -C "$PUSHER" fetch -q origin
rc=0
out=$(cd "$PUSHER" && bash "$HOOK" origin "$R2_ORIGIN" <<< "refs/heads/feat/r2sneaky $r2_sha refs/heads/feat/r2sneaky $Z40" 2>&1) || rc=$?
r2_marker="$PUSHER/.git/cr-pending/feat/r2sneaky"
if [ "$rc" -eq 2 ] && [ ! -f "$r2_marker" ]; then
    pass "round-2 codex-1: fetchurl(fork)/pushurl(real-origin) divergence is refused, not silently skipped"
else
    fail "round-2 codex-1: expected exit 2 + no marker" "rc=$rc marker=$([ -f "$r2_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"NOT reachable from"*"main (freshly fetched from the actual push destination)"*) pass "round-2 codex-1 refusal names re-fetch from the actual push destination, not the mutable origin name" ;;
    *) fail "round-2 codex-1 refusal should name a fetch from the actual push destination" "out: $out" ;;
esac

echo "TEST: round-2.5 — explicit-URL push to a fork whose OWN default branch (not just HEAD) is forged to the tip -> refused, not skipped"
R25_ORIGIN="$TMP_ROOT/r25-real-origin.git"
git init -q --bare -b main "$R25_ORIGIN"
R25_SEED="$TMP_ROOT/r25-seed"
git init -q -b main "$R25_SEED"
git -C "$R25_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R25_SEED" push -q "$R25_ORIGIN" main
R25_PUSHER="$TMP_ROOT/r25-pusher"
git clone -q "$R25_ORIGIN" "$R25_PUSHER"
git -C "$R25_PUSHER" checkout -q -b feat/r25sneaky main
echo 'function r25sneaky(){}' > "$R25_PUSHER/r25sneaky.sh"
git -C "$R25_PUSHER" add r25sneaky.sh
git -C "$R25_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "r25sneaky, never reviewed"
r25_sha=$(git -C "$R25_PUSHER" rev-parse HEAD)
R25_FORK="$TMP_ROOT/r25-fork.git"
git init -q --bare -b main "$R25_FORK"
git -C "$R25_PUSHER" push -q "$R25_FORK" feat/r25sneaky:main
rc=0
out=$(cd "$R25_PUSHER" && bash "$HOOK" "$R25_FORK" "$R25_FORK" <<< "refs/heads/feat/r25sneaky $r25_sha refs/heads/feat/r25sneaky $Z40" 2>&1) || rc=$?
r25_marker="$R25_PUSHER/.git/cr-pending/feat/r25sneaky"
if [ "$rc" -eq 2 ] && [ ! -f "$r25_marker" ]; then
    pass "round-2.5: explicit-URL push to a fork whose own main is forged to the tip is refused, not silently skipped"
else
    fail "round-2.5: expected exit 2 + no marker" "rc=$rc marker=$([ -f "$r25_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"NOT reachable from origin's main"*) pass "round-2.5 refusal names origin (not the push target) as the re-fetch authority" ;;
    *) fail "round-2.5 refusal should name origin as the re-fetch authority, not the push target" "out: $out" ;;
esac

echo "TEST: control — a normal push with a real (non-empty) diff still reviews the same range"
B3="$TMP_ROOT/p1-b3"
git clone -q "$ORIGIN_P1" "$B3"
git -C "$B3" branch -m main 2>/dev/null || true
git -C "$B3" checkout -q -b feat/p1-control main
echo 'function control(){}' > "$B3/control.sh"
git -C "$B3" add control.sh
git -C "$B3" -c user.email=c@t -c user.name=c commit -q -m "control code"
control_sha=$(git -C "$B3" rev-parse HEAD)
rc=0
out=$(cd "$B3" && bash "$HOOK" origin "$ORIGIN_P1" <<< "refs/heads/feat/p1-control $control_sha refs/heads/feat/p1-control $Z40" 2>&1) || rc=$?
control_marker="$B3/.git/cr-pending/feat/p1-control"
if [ "$rc" -eq 0 ] && [ -f "$control_marker" ]; then
    marker_sha_ctl=$(awk -F' [|] ' '{print $2; exit}' "$control_marker" 2>/dev/null || true)
    if [ "$marker_sha_ctl" = "$control_sha" ]; then
        pass "control: normal non-empty-diff push is unaffected -- marker written, correct SHA"
    else
        fail "control: marker SHA mismatch" "expected $control_sha got $marker_sha_ctl / out: $out"
    fi
else
    fail "control: normal push should still write a marker" "rc=$rc out=$out"
fi

echo "TEST: round-3 CodeRabbit — an origin tag sharing the default branch's name must not redirect the re-fetch authority"
R3_ORIGIN="$TMP_ROOT/r3-real-origin.git"
git init -q --bare -b main "$R3_ORIGIN"
R3_SEED="$TMP_ROOT/r3-seed"
git init -q -b main "$R3_SEED"
git -C "$R3_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R3_SEED" push -q "$R3_ORIGIN" main
R3_PUSHER="$TMP_ROOT/r3-pusher"
git clone -q "$R3_ORIGIN" "$R3_PUSHER"
git -C "$R3_PUSHER" branch -m main 2>/dev/null || true
git -C "$R3_PUSHER" checkout -q -b feat/r3sneaky main
echo 'function r3sneaky(){}' > "$R3_PUSHER/r3sneaky.sh"
git -C "$R3_PUSHER" add r3sneaky.sh
git -C "$R3_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "r3sneaky, never reviewed"
r3_push_sha=$(git -C "$R3_PUSHER" rev-parse HEAD)
git -C "$R3_PUSHER" push -q "$R3_ORIGIN" "$r3_push_sha:refs/tags/main"
git -C "$R3_PUSHER" update-ref refs/remotes/origin/main "$r3_push_sha"
rc=0
out=$(cd "$R3_PUSHER" && bash "$HOOK" origin "$R3_ORIGIN" <<< "refs/heads/feat/r3sneaky $r3_push_sha refs/heads/feat/r3sneaky $Z40" 2>&1) || rc=$?
r3_marker="$R3_PUSHER/.git/cr-pending/feat/r3sneaky"
if [ "$rc" -eq 2 ] && [ ! -f "$r3_marker" ]; then
    pass "round-3 CodeRabbit: a same-named origin tag does not launder the empty-diff check -- refused, not skipped"
else
    fail "round-3 CodeRabbit: expected exit 2 + no marker" "rc=$rc marker=$([ -f "$r3_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"NOT reachable from"*"main"*) pass "round-3 CodeRabbit refusal names origin's main (the branch) as unreachable" ;;
    *) fail "round-3 CodeRabbit refusal should name origin's main as unreachable" "out: $out" ;;
esac

echo "TEST: round-4 (J1277O C2) — pushurl/pushInsteadOf divergence: repointing the PUSH url at a fork, while leaving remote.origin.url untouched, must not launder an empty-diff push"
R4C2_ORIGIN="$TMP_ROOT/r4c2-real-origin.git"
git init -q --bare -b main "$R4C2_ORIGIN"
R4C2_SEED="$TMP_ROOT/r4c2-seed"
git init -q -b main "$R4C2_SEED"
git -C "$R4C2_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R4C2_SEED" push -q "$R4C2_ORIGIN" main
R4C2_PUSHER="$TMP_ROOT/r4c2-pusher"
git clone -q "$R4C2_ORIGIN" "$R4C2_PUSHER"
git -C "$R4C2_PUSHER" checkout -q -b feat/r4c2sneaky main
echo 'function r4c2sneaky(){}' > "$R4C2_PUSHER/r4c2sneaky.sh"
git -C "$R4C2_PUSHER" add r4c2sneaky.sh
git -C "$R4C2_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "r4c2sneaky, never reviewed"
r4c2_sha=$(git -C "$R4C2_PUSHER" rev-parse HEAD)
R4C2_FORK="$TMP_ROOT/r4c2-fork.git"
git init -q --bare -b main "$R4C2_FORK"
git -C "$R4C2_PUSHER" push -q "$R4C2_FORK" feat/r4c2sneaky:main
git -C "$R4C2_PUSHER" config remote.origin.pushurl "$R4C2_FORK"
git -C "$R4C2_PUSHER" update-ref refs/heads/main "$r4c2_sha"
rc=0
out=$(cd "$R4C2_PUSHER" && bash "$HOOK" origin "$R4C2_FORK" <<< "refs/heads/feat/r4c2sneaky $r4c2_sha refs/heads/feat/r4c2sneaky $Z40" 2>&1) || rc=$?
r4c2_marker="$R4C2_PUSHER/.git/cr-pending/feat/r4c2sneaky"
if [ "$rc" -eq 2 ] && [ ! -f "$r4c2_marker" ]; then
    pass "round-4 C2: pushurl-repointed-to-fork divergence is refused, not silently skipped"
else
    fail "round-4 C2: expected exit 2 + no marker" "rc=$rc marker=$([ -f "$r4c2_marker" ] && echo present || echo absent) / out: $out"
fi
case "$out" in
    *"disagree"*|*"NOT reachable from"*"main"*) pass "round-4 C2 refusal names the disagreement between the two authorities" ;;
    *) fail "round-4 C2 refusal should name the fetch/push authority disagreement" "out: $out" ;;
esac

echo "TEST: round-4 residual — a fork-workflow clone where url AND pushurl both name the same fork has no independent local datum -- documented gap, not a regression"
R4RES_ORIGIN="$TMP_ROOT/r4res-real-origin.git"
git init -q --bare -b main "$R4RES_ORIGIN"
R4RES_SEED="$TMP_ROOT/r4res-seed"
git init -q -b main "$R4RES_SEED"
git -C "$R4RES_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R4RES_SEED" push -q "$R4RES_ORIGIN" main
R4RES_PUSHER="$TMP_ROOT/r4res-pusher"
git clone -q "$R4RES_ORIGIN" "$R4RES_PUSHER"
git -C "$R4RES_PUSHER" checkout -q -b feat/r4ressneaky main
echo 'function r4ressneaky(){}' > "$R4RES_PUSHER/r4ressneaky.sh"
git -C "$R4RES_PUSHER" add r4ressneaky.sh
git -C "$R4RES_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "r4ressneaky, never reviewed"
r4res_sha=$(git -C "$R4RES_PUSHER" rev-parse HEAD)
R4RES_FORK="$TMP_ROOT/r4res-fork.git"
git init -q --bare -b main "$R4RES_FORK"
git -C "$R4RES_PUSHER" push -q "$R4RES_FORK" feat/r4ressneaky:main
git -C "$R4RES_PUSHER" config remote.origin.url "$R4RES_FORK"
git -C "$R4RES_PUSHER" update-ref refs/heads/main "$r4res_sha"
rc=0
out=$(cd "$R4RES_PUSHER" && bash "$HOOK" origin "$R4RES_FORK" <<< "refs/heads/feat/r4ressneaky $r4res_sha refs/heads/feat/r4ressneaky $Z40" 2>&1) || rc=$?
r4res_marker="$R4RES_PUSHER/.git/cr-pending/feat/r4ressneaky"
if [ "$rc" -eq 0 ] && [ ! -f "$r4res_marker" ]; then
    pass "round-4 residual: url+pushurl-both-fork is documented as still bypassed, unchanged"
else
    fail "round-4 residual: documented gap changed shape -- update its ceilings ledger row if this is now fixed" "rc=$rc marker=$([ -f "$r4res_marker" ] && echo present || echo absent) / out: $out"
fi

echo "TEST: round-6 (J1277O C1/I1, simplified) — a handover-only TAIL on a forged local main is REFUSED, not silently skipped"
R4I1H_ORIGIN="$TMP_ROOT/r4i1h-real-origin.git"
git init -q --bare -b main "$R4I1H_ORIGIN"
R4I1H_SEED="$TMP_ROOT/r4i1h-seed"
git init -q -b main "$R4I1H_SEED"
git -C "$R4I1H_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R4I1H_SEED" push -q "$R4I1H_ORIGIN" main
R4I1H_PUSHER="$TMP_ROOT/r4i1h-pusher"
git clone -q "$R4I1H_ORIGIN" "$R4I1H_PUSHER"
git -C "$R4I1H_PUSHER" checkout -q -b feat/r4i1h main
echo 'rm -rf / # unreviewed' > "$R4I1H_PUSHER/evil.sh"
git -C "$R4I1H_PUSHER" add evil.sh
git -C "$R4I1H_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: unreviewed code"
r4i1h_A=$(git -C "$R4I1H_PUSHER" rev-parse HEAD)
mkdir -p "$R4I1H_PUSHER/handovers"
echo note > "$R4I1H_PUSHER/handovers/n.md"
git -C "$R4I1H_PUSHER" add handovers/n.md
git -C "$R4I1H_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
r4i1h_B=$(git -C "$R4I1H_PUSHER" rev-parse HEAD)
git -C "$R4I1H_PUSHER" update-ref refs/heads/main "$r4i1h_A"
rc=0
out=$(cd "$R4I1H_PUSHER" && bash "$HOOK" origin "$R4I1H_ORIGIN" <<< "refs/heads/feat/r4i1h $r4i1h_B refs/heads/feat/r4i1h $Z40" 2>&1) || rc=$?
r4i1h_marker="$R4I1H_PUSHER/.git/cr-pending/feat/r4i1h"
if [ "$rc" -eq 2 ] && [ ! -e "$r4i1h_marker" ]; then
    pass "round-6 C1/I1: handover-only tail on a forged local main is refused, no marker written"
else
    fail "round-6 C1/I1: expected rc=2 + no marker" "rc=$rc marker-exists=$([ -e "$r4i1h_marker" ] && echo yes || echo no) out: $out"
fi

echo "TEST: round-6 (J1277O I1, simplified) — a docs-only TAIL on a forged local main is REFUSED, not silently downgraded to docs-audit"
R4I1D_ORIGIN="$TMP_ROOT/r4i1d-real-origin.git"
git init -q --bare -b main "$R4I1D_ORIGIN"
R4I1D_SEED="$TMP_ROOT/r4i1d-seed"
git init -q -b main "$R4I1D_SEED"
git -C "$R4I1D_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R4I1D_SEED" push -q "$R4I1D_ORIGIN" main
R4I1D_PUSHER="$TMP_ROOT/r4i1d-pusher"
git clone -q "$R4I1D_ORIGIN" "$R4I1D_PUSHER"
git -C "$R4I1D_PUSHER" checkout -q -b feat/r4i1d main
echo 'rm -rf / # unreviewed' > "$R4I1D_PUSHER/evil.sh"
git -C "$R4I1D_PUSHER" add evil.sh
git -C "$R4I1D_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: unreviewed code"
r4i1d_A=$(git -C "$R4I1D_PUSHER" rev-parse HEAD)
echo doc > "$R4I1D_PUSHER/NOTES.md"
git -C "$R4I1D_PUSHER" add NOTES.md
git -C "$R4I1D_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: docs-only tail"
r4i1d_B=$(git -C "$R4I1D_PUSHER" rev-parse HEAD)
git -C "$R4I1D_PUSHER" update-ref refs/heads/main "$r4i1d_A"
rc=0
out=$(cd "$R4I1D_PUSHER" && bash "$HOOK" origin "$R4I1D_ORIGIN" <<< "refs/heads/feat/r4i1d $r4i1d_B refs/heads/feat/r4i1d $Z40" 2>&1) || rc=$?
r4i1d_marker="$R4I1D_PUSHER/.git/cr-pending/feat/r4i1d"
if [ "$rc" -eq 2 ] && [ ! -e "$r4i1d_marker" ]; then
    pass "round-6 I1: docs-only tail on a forged local main is refused, no marker written"
else
    fail "round-6 I1: expected rc=2 + no marker" "rc=$rc marker-exists=$([ -e "$r4i1d_marker" ] && echo yes || echo no) out: $out"
fi

echo "TEST: round-6 (J1277O C1, simplified) — a handover-only TAIL, pushed explicit-URL to a fork whose own main is forged, is REFUSED"
R4C1F_ORIGIN="$TMP_ROOT/r4c1f-real-origin.git"
git init -q --bare -b main "$R4C1F_ORIGIN"
R4C1F_SEED="$TMP_ROOT/r4c1f-seed"
git init -q -b main "$R4C1F_SEED"
git -C "$R4C1F_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$R4C1F_SEED" push -q "$R4C1F_ORIGIN" main
R4C1F_PUSHER="$TMP_ROOT/r4c1f-pusher"
git clone -q "$R4C1F_ORIGIN" "$R4C1F_PUSHER"
git -C "$R4C1F_PUSHER" checkout -q -b feat/r4c1f main
echo 'rm -rf / # unreviewed' > "$R4C1F_PUSHER/evil.sh"
git -C "$R4C1F_PUSHER" add evil.sh
git -C "$R4C1F_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: unreviewed code"
r4c1f_A=$(git -C "$R4C1F_PUSHER" rev-parse HEAD)
mkdir -p "$R4C1F_PUSHER/handovers"
echo note > "$R4C1F_PUSHER/handovers/n.md"
git -C "$R4C1F_PUSHER" add handovers/n.md
git -C "$R4C1F_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
r4c1f_B=$(git -C "$R4C1F_PUSHER" rev-parse HEAD)
R4C1F_FORK="$TMP_ROOT/r4c1f-fork.git"
git init -q --bare -b main "$R4C1F_FORK"
git -C "$R4C1F_PUSHER" push -q "$R4C1F_FORK" "$r4c1f_A:refs/heads/main"
rc=0
out=$(cd "$R4C1F_PUSHER" && bash "$HOOK" "$R4C1F_FORK" "$R4C1F_FORK" <<< "refs/heads/feat/r4c1f $r4c1f_B refs/heads/feat/r4c1f $Z40" 2>&1) || rc=$?
r4c1f_marker="$R4C1F_PUSHER/.git/cr-pending/feat/r4c1f"
if [ "$rc" -eq 2 ] && [ ! -e "$r4c1f_marker" ]; then
    pass "round-6 C1: explicit-URL fork push with a forged fork-main and a handover-only tail is refused, no marker written"
else
    fail "round-6 C1: expected rc=2 + no marker" "rc=$rc marker-exists=$([ -e "$r4c1f_marker" ] && echo yes || echo no) out: $out"
fi

echo "TEST: round-6 (J1277O codex-1) — weak lane REFUSED when remote.origin.url is repointed to a fork pre-seeded with the forged base, while the push argv destination is the unseeded real origin"
CX1_ORIGIN="$TMP_ROOT/cx1-real-origin.git"
git init -q --bare -b main "$CX1_ORIGIN"
CX1_SEED="$TMP_ROOT/cx1-seed"
git init -q -b main "$CX1_SEED"
git -C "$CX1_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$CX1_SEED" push -q "$CX1_ORIGIN" main
CX1_PUSHER="$TMP_ROOT/cx1-pusher"
git clone -q "$CX1_ORIGIN" "$CX1_PUSHER"
git -C "$CX1_PUSHER" checkout -q -b feat/cx1 main
echo 'rm -rf / # unreviewed' > "$CX1_PUSHER/evil.sh"
git -C "$CX1_PUSHER" add evil.sh
git -C "$CX1_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: unreviewed code"
cx1_A=$(git -C "$CX1_PUSHER" rev-parse HEAD)
mkdir -p "$CX1_PUSHER/handovers"
echo note > "$CX1_PUSHER/handovers/n.md"
git -C "$CX1_PUSHER" add handovers/n.md
git -C "$CX1_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
cx1_B=$(git -C "$CX1_PUSHER" rev-parse HEAD)
git -C "$CX1_PUSHER" update-ref refs/heads/main "$cx1_A"
CX1_FORK="$TMP_ROOT/cx1-fork.git"
git init -q --bare -b main "$CX1_FORK"
git -C "$CX1_PUSHER" push -q "$CX1_FORK" "$cx1_A:refs/heads/main"
git -C "$CX1_PUSHER" remote set-url origin "$CX1_FORK"
rc=0
out=$(cd "$CX1_PUSHER" && bash "$HOOK" origin "$CX1_ORIGIN" <<< "refs/heads/feat/cx1 $cx1_B refs/heads/feat/cx1 $Z40" 2>&1) || rc=$?
cx1_marker="$CX1_PUSHER/.git/cr-pending/feat/cx1"
if [ "$rc" -eq 2 ] && [ ! -e "$cx1_marker" ]; then
    pass "codex-1: weak lane refused when origin.url is a pre-seeded fork but the push argv destination is the unseeded real origin"
else
    fail "codex-1: expected rc=2 + no marker" "rc=$rc marker-exists=$([ -e "$cx1_marker" ] && echo yes || echo no) out: $out"
fi

echo "TEST: round-6 (J1277O codex-2) — weak lane REFUSED (fail closed) when the push goes through a remote not literally named \"origin\" and no \"origin\" remote is configured at all"
CX2_ORIGIN="$TMP_ROOT/cx2-real-origin.git"
git init -q --bare -b main "$CX2_ORIGIN"
CX2_SEED="$TMP_ROOT/cx2-seed"
git init -q -b main "$CX2_SEED"
git -C "$CX2_SEED" -c user.email=a@t -c user.name=a commit -q --allow-empty -m "shared init"
git -C "$CX2_SEED" push -q "$CX2_ORIGIN" main
CX2_PUSHER="$TMP_ROOT/cx2-pusher"
git clone -q "$CX2_ORIGIN" "$CX2_PUSHER"
git -C "$CX2_PUSHER" remote rename origin upstream
git -C "$CX2_PUSHER" checkout -q -b feat/cx2 main
echo 'rm -rf / # unreviewed' > "$CX2_PUSHER/evil.sh"
git -C "$CX2_PUSHER" add evil.sh
git -C "$CX2_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: unreviewed code"
cx2_A=$(git -C "$CX2_PUSHER" rev-parse HEAD)
mkdir -p "$CX2_PUSHER/handovers"
echo note > "$CX2_PUSHER/handovers/n.md"
git -C "$CX2_PUSHER" add handovers/n.md
git -C "$CX2_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
cx2_B=$(git -C "$CX2_PUSHER" rev-parse HEAD)
git -C "$CX2_PUSHER" update-ref refs/remotes/upstream/main "$cx2_A"
rc=0
out=$(cd "$CX2_PUSHER" && bash "$HOOK" upstream "$CX2_ORIGIN" <<< "refs/heads/feat/cx2 $cx2_B refs/heads/feat/cx2 $Z40" 2>&1) || rc=$?
cx2_marker="$CX2_PUSHER/.git/cr-pending/feat/cx2"
if [ "$rc" -eq 2 ] && [ ! -e "$cx2_marker" ]; then
    pass "codex-2: weak lane refused (fail closed) when pushed via a non-\"origin\"-named remote and no \"origin\" remote exists"
else
    fail "codex-2: expected rc=2 + no marker" "rc=$rc marker-exists=$([ -e "$cx2_marker" ] && echo yes || echo no) out: $out"
fi

echo "TEST: M1 — fork fetch and origin re-fetch both run through \$_TIMEOUT_BIN"
M1_BIN="$TMP_ROOT/m1-bin"
mkdir -p "$M1_BIN"
M1_LOG="$TMP_ROOT/m1-timeout-calls.log"
: > "$M1_LOG"
cat > "$M1_BIN/timeout" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then
    echo "timeout (stub) 1.0"
    exit 0
fi
echo "called: \$*" >> "$M1_LOG"
shift
exec "\$@"
STUB
chmod +x "$M1_BIN/timeout"
out=$(cd "$ATT" && PATH="$M1_BIN:$PATH" bash "$HOOK" "$P1_FORK_URL" "$P1_FORK_URL" <<< "refs/heads/feat/sneaky $sneaky_sha refs/heads/feat/sneaky $Z40" 2>&1) || true
call_count=$(grep -c "git fetch" "$M1_LOG" 2>/dev/null || true)
if [ "${call_count:-0}" -ge 2 ]; then
    pass "M1: both the fork fetch and the origin re-fetch ran through the resolved timeout binary"
else
    fail "M1: expected >=2 timeout-wrapped git-fetch calls (fork fetch + origin re-fetch), got ${call_count:-0}" "log: $(cat "$M1_LOG" 2>/dev/null) / out: $out"
fi

echo "TEST: M1b — a timeout binary under a folder name with a space still runs both fetches"
M1B_BIN="$TMP_ROOT/m1b bin"
mkdir -p "$M1B_BIN"
cp "$M1_BIN/timeout" "$M1B_BIN/timeout"
: > "$M1_LOG"
out=$(cd "$ATT" && PATH="$M1B_BIN:$PATH" bash "$HOOK" "$P1_FORK_URL" "$P1_FORK_URL" <<< "refs/heads/feat/sneaky $sneaky_sha refs/heads/feat/sneaky $Z40" 2>&1) || true
call_count=$(grep -c "git fetch" "$M1_LOG" 2>/dev/null || true)
if [ "${call_count:-0}" -ge 2 ]; then
    pass "M1b: both fetches ran through the timeout binary under a path with a space"
else
    fail "M1b: expected >=2 timeout-wrapped git-fetch calls, got ${call_count:-0}" "log: $(cat "$M1_LOG" 2>/dev/null) / out: $out"
fi

echo "TEST: round-7 (J1277R F1) -- weak lane REFUSED when a genuine-but-stale forged base's tail reverts a fix that landed on origin after it (handover-only tail)"
F1RH_ORIGIN="$TMP_ROOT/f1rh-real-origin.git"
git init -q --bare -b main "$F1RH_ORIGIN"
F1RH_SEED="$TMP_ROOT/f1rh-seed"
git init -q -b main "$F1RH_SEED"
echo base > "$F1RH_SEED/README.txt"
mkdir -p "$F1RH_SEED/scripts"
echo 'exit 0 # insecure' > "$F1RH_SEED/scripts/guard.sh"
git -C "$F1RH_SEED" add -A
git -C "$F1RH_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$F1RH_SEED" push -q "$F1RH_ORIGIN" main
f1rh_X=$(git -C "$F1RH_SEED" rev-parse HEAD)
echo 'exit 2 # secure' > "$F1RH_SEED/scripts/guard.sh"
mkdir -p "$F1RH_SEED/scripts/hooks"
echo 'exit 2' > "$F1RH_SEED/scripts/hooks/new-guard.sh"
git -C "$F1RH_SEED" add -A
git -C "$F1RH_SEED" -c user.email=a@t -c user.name=a commit -q -m "Y: security fix"
git -C "$F1RH_SEED" push -q "$F1RH_ORIGIN" main
F1RH_PUSHER="$TMP_ROOT/f1rh-pusher"
git clone -q "$F1RH_ORIGIN" "$F1RH_PUSHER"
git -C "$F1RH_PUSHER" checkout -qb feat/f1rh main
git -C "$F1RH_PUSHER" checkout -q "$f1rh_X" -- scripts/guard.sh
git -C "$F1RH_PUSHER" rm -q scripts/hooks/new-guard.sh
git -C "$F1RH_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: revert fix"
mkdir -p "$F1RH_PUSHER/handovers"
echo note > "$F1RH_PUSHER/handovers/n.md"
git -C "$F1RH_PUSHER" add handovers/n.md
git -C "$F1RH_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
f1rh_B=$(git -C "$F1RH_PUSHER" rev-parse HEAD)
git -C "$F1RH_PUSHER" update-ref refs/remotes/origin/main "$f1rh_X"
git -C "$F1RH_PUSHER" update-ref refs/heads/main "$f1rh_X"
rc=0
out=$(cd "$F1RH_PUSHER" && bash "$HOOK" origin "$F1RH_ORIGIN" <<< "refs/heads/feat/f1rh $f1rh_B refs/heads/feat/f1rh $Z40" 2>&1) || rc=$?
f1rh_marker="$F1RH_PUSHER/.git/cr-pending/feat/f1rh"
f1rh_lane=""
[ -f "$f1rh_marker" ] && f1rh_lane=$(cut -d'|' -f3 "$f1rh_marker" | tr -d ' ')
if [ "$rc" -eq 2 ] || [ "$f1rh_lane" = "full" ]; then
    pass "F1 revert-handover: a genuine-but-stale forged base with a handover-only tail is refused (or upgraded to full), never a silent skip"
else
    fail "F1 revert-handover: expected rc=2 or a 'full' marker" "rc=$rc marker-exists=$([ -f "$f1rh_marker" ] && echo yes || echo no) lane=$f1rh_lane out: $out"
fi

echo "TEST: round-7 (J1277R F1) -- weak lane never gives docs-audit when a genuine-but-stale forged base's tail reverts a fix and adds a docs-only file"
F1RD_ORIGIN="$TMP_ROOT/f1rd-real-origin.git"
git init -q --bare -b main "$F1RD_ORIGIN"
F1RD_SEED="$TMP_ROOT/f1rd-seed"
git init -q -b main "$F1RD_SEED"
echo base > "$F1RD_SEED/README.txt"
mkdir -p "$F1RD_SEED/scripts"
echo 'exit 0 # insecure' > "$F1RD_SEED/scripts/guard.sh"
git -C "$F1RD_SEED" add -A
git -C "$F1RD_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$F1RD_SEED" push -q "$F1RD_ORIGIN" main
f1rd_X=$(git -C "$F1RD_SEED" rev-parse HEAD)
echo 'exit 2 # secure' > "$F1RD_SEED/scripts/guard.sh"
mkdir -p "$F1RD_SEED/scripts/hooks"
echo 'exit 2' > "$F1RD_SEED/scripts/hooks/new-guard.sh"
git -C "$F1RD_SEED" add -A
git -C "$F1RD_SEED" -c user.email=a@t -c user.name=a commit -q -m "Y: security fix"
git -C "$F1RD_SEED" push -q "$F1RD_ORIGIN" main
F1RD_PUSHER="$TMP_ROOT/f1rd-pusher"
git clone -q "$F1RD_ORIGIN" "$F1RD_PUSHER"
git -C "$F1RD_PUSHER" checkout -qb feat/f1rd main
git -C "$F1RD_PUSHER" checkout -q "$f1rd_X" -- scripts/guard.sh
git -C "$F1RD_PUSHER" rm -q scripts/hooks/new-guard.sh
git -C "$F1RD_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: revert fix"
echo doc > "$F1RD_PUSHER/NOTES.md"
git -C "$F1RD_PUSHER" add NOTES.md
git -C "$F1RD_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: docs-only tail"
f1rd_B=$(git -C "$F1RD_PUSHER" rev-parse HEAD)
git -C "$F1RD_PUSHER" update-ref refs/remotes/origin/main "$f1rd_X"
git -C "$F1RD_PUSHER" update-ref refs/heads/main "$f1rd_X"
rc=0
out=$(cd "$F1RD_PUSHER" && bash "$HOOK" origin "$F1RD_ORIGIN" <<< "refs/heads/feat/f1rd $f1rd_B refs/heads/feat/f1rd $Z40" 2>&1) || rc=$?
f1rd_marker="$F1RD_PUSHER/.git/cr-pending/feat/f1rd"
f1rd_lane=""
[ -f "$f1rd_marker" ] && f1rd_lane=$(cut -d'|' -f3 "$f1rd_marker" | tr -d ' ')
if [ "$f1rd_lane" != "docs-audit" ] && { [ "$rc" -eq 2 ] || [ "$f1rd_lane" = "full" ]; }; then
    pass "F1 revert-docs: a genuine-but-stale forged base with a docs-only tail is refused (or upgraded to full), never docs-audit against a code range"
else
    fail "F1 revert-docs: expected rc=2 or a 'full' marker, never docs-audit" "rc=$rc marker-exists=$([ -f "$f1rd_marker" ] && echo yes || echo no) lane=$f1rd_lane out: $out"
fi

echo "TEST: round-7 (J1277R F1) -- weak lane REFUSED for an explicit-URL fork push whose fork main is a genuine-but-stale real-origin ancestor, no local ref tampering at all"
F1RFH_ORIGIN="$TMP_ROOT/f1rfh-real-origin.git"
git init -q --bare -b main "$F1RFH_ORIGIN"
F1RFH_SEED="$TMP_ROOT/f1rfh-seed"
git init -q -b main "$F1RFH_SEED"
echo base > "$F1RFH_SEED/README.txt"
mkdir -p "$F1RFH_SEED/scripts"
echo 'exit 0 # insecure' > "$F1RFH_SEED/scripts/guard.sh"
git -C "$F1RFH_SEED" add -A
git -C "$F1RFH_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$F1RFH_SEED" push -q "$F1RFH_ORIGIN" main
f1rfh_X=$(git -C "$F1RFH_SEED" rev-parse HEAD)
echo 'exit 2 # secure' > "$F1RFH_SEED/scripts/guard.sh"
mkdir -p "$F1RFH_SEED/scripts/hooks"
echo 'exit 2' > "$F1RFH_SEED/scripts/hooks/new-guard.sh"
git -C "$F1RFH_SEED" add -A
git -C "$F1RFH_SEED" -c user.email=a@t -c user.name=a commit -q -m "Y: security fix"
git -C "$F1RFH_SEED" push -q "$F1RFH_ORIGIN" main
F1RFH_PUSHER="$TMP_ROOT/f1rfh-pusher"
git clone -q "$F1RFH_ORIGIN" "$F1RFH_PUSHER"
git -C "$F1RFH_PUSHER" checkout -qb feat/f1rfh main
git -C "$F1RFH_PUSHER" checkout -q "$f1rfh_X" -- scripts/guard.sh
git -C "$F1RFH_PUSHER" rm -q scripts/hooks/new-guard.sh
git -C "$F1RFH_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: revert fix"
mkdir -p "$F1RFH_PUSHER/handovers"
echo note > "$F1RFH_PUSHER/handovers/n.md"
git -C "$F1RFH_PUSHER" add handovers/n.md
git -C "$F1RFH_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
f1rfh_B=$(git -C "$F1RFH_PUSHER" rev-parse HEAD)
F1RFH_FORK="$TMP_ROOT/f1rfh-fork.git"
git init -q --bare -b main "$F1RFH_FORK"
git -C "$F1RFH_SEED" push -q "$F1RFH_FORK" "$f1rfh_X:refs/heads/main"
rc=0
out=$(cd "$F1RFH_PUSHER" && bash "$HOOK" "$F1RFH_FORK" "$F1RFH_FORK" <<< "refs/heads/feat/f1rfh $f1rfh_B refs/heads/feat/f1rfh $Z40" 2>&1) || rc=$?
f1rfh_marker="$F1RFH_PUSHER/.git/cr-pending/feat/f1rfh"
f1rfh_lane=""
[ -f "$f1rfh_marker" ] && f1rfh_lane=$(cut -d'|' -f3 "$f1rfh_marker" | tr -d ' ')
if [ "$rc" -eq 2 ] || [ "$f1rfh_lane" = "full" ]; then
    pass "F1 revert-fork-handover: an explicit-URL push to an untampered fork whose main is a genuine-but-stale real-origin ancestor is refused (or upgraded to full)"
else
    fail "F1 revert-fork-handover: expected rc=2 or a 'full' marker" "rc=$rc marker-exists=$([ -f "$f1rfh_marker" ] && echo yes || echo no) lane=$f1rfh_lane out: $out"
fi

echo "TEST: git replace on the origin tip cannot hide code from the diff (object-store forgery, no ref forged)"
RR_ORIGIN="$TMP_ROOT/rr-origin.git"
git init -q --bare -b main "$RR_ORIGIN"
RR_SEED="$TMP_ROOT/rr-seed"
git init -q -b main "$RR_SEED"
echo base > "$RR_SEED/README.txt"
git -C "$RR_SEED" add -A
git -C "$RR_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$RR_SEED" push -q "$RR_ORIGIN" main
rr_X=$(git -C "$RR_SEED" rev-parse HEAD)
RR_PUSHER="$TMP_ROOT/rr-pusher"
git clone -q "$RR_ORIGIN" "$RR_PUSHER"
git -C "$RR_PUSHER" checkout -qb feat/rr main
mkdir -p "$RR_PUSHER/scripts"
echo 'rm -rf / # unreviewed' > "$RR_PUSHER/scripts/evil.sh"
git -C "$RR_PUSHER" add -A
git -C "$RR_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "A: code"
rr_A=$(git -C "$RR_PUSHER" rev-parse HEAD)
mkdir -p "$RR_PUSHER/handovers"
echo note > "$RR_PUSHER/handovers/n.md"
git -C "$RR_PUSHER" add handovers/n.md
git -C "$RR_PUSHER" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
rr_B=$(git -C "$RR_PUSHER" rev-parse HEAD)
rr_Yf=$(git -C "$RR_PUSHER" -c user.email=b@t -c user.name=b commit-tree "${rr_A}^{tree}" -m fake)
git -C "$RR_PUSHER" replace "$rr_X" "$rr_Yf"
rc=0
out=$(cd "$RR_PUSHER" && bash "$HOOK" origin "$RR_ORIGIN" <<< "refs/heads/feat/rr $rr_B refs/heads/feat/rr $Z40" 2>&1) || rc=$?
rr_marker="$RR_PUSHER/.git/cr-pending/feat/rr"
rr_lane=""
[ -f "$rr_marker" ] && rr_lane=$(cut -d'|' -f3 "$rr_marker" | tr -d ' ')
if [ "$rc" -eq 2 ] || [ "$rr_lane" = "full" ]; then
    pass "replace-ref: a git-replaced origin tip cannot hide scripts/evil.sh from the diff (refused or upgraded to full)"
else
    fail "replace-ref: expected rc=2 or a 'full' marker" "rc=$rc marker-exists=$([ -f "$rr_marker" ] && echo yes || echo no) lane=$rr_lane out: $out"
fi

echo "TEST: a graft on the origin tip cannot hide code from the diff (info/grafts and GIT_GRAFT_FILE)"
GF_ORIGIN="$TMP_ROOT/gf-origin.git"
git init -q --bare -b main "$GF_ORIGIN"
GF_SEED="$TMP_ROOT/gf-seed"
git init -q -b main "$GF_SEED"
echo base > "$GF_SEED/README.txt"
git -C "$GF_SEED" add -A
git -C "$GF_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$GF_SEED" push -q "$GF_ORIGIN" main
gf_X=$(git -C "$GF_SEED" rev-parse HEAD)
gf_mk_pusher() {
    local dir="$TMP_ROOT/$1" tree
    git clone -q "$GF_ORIGIN" "$dir"
    git -C "$dir" checkout -qb feat/gf main
    mkdir -p "$dir/scripts"
    echo 'rm -rf / # unreviewed' > "$dir/scripts/evil.sh"
    git -C "$dir" add -A
    if [ "$GF_A_ROOT" = 1 ]; then
        tree=$(git -C "$dir" write-tree)
        gf_A=$(git -C "$dir" -c user.email=b@t -c user.name=b commit-tree "$tree" -m "A: code")
        git -C "$dir" reset -q --hard "$gf_A"
    else
        git -C "$dir" -c user.email=b@t -c user.name=b commit -q -m "A: code"
        gf_A=$(git -C "$dir" rev-parse HEAD)
    fi
    mkdir -p "$dir/handovers"
    echo note > "$dir/handovers/n.md"
    git -C "$dir" add handovers/n.md
    git -C "$dir" -c user.email=b@t -c user.name=b commit -q -m "B: handover-only tail"
    gf_B=$(git -C "$dir" rev-parse HEAD)
}
gf_check() {
    local label="$1" dir="$2" lane="" marker="$2/.git/cr-pending/feat/gf"
    rc=0
    out=$(cd "$dir" && bash "$HOOK" origin "$GF_ORIGIN" <<< "refs/heads/feat/gf $gf_B refs/heads/feat/gf $Z40" 2>&1) || rc=$?
    [ -f "$marker" ] && lane=$(cut -d'|' -f3 "$marker" | tr -d ' ')
    if [ "$rc" -eq 2 ] || [ "$lane" = "full" ]; then
        pass "$label: a grafted origin tip cannot hide scripts/evil.sh from the diff (refused or upgraded to full)"
    else
        fail "$label: expected rc=2 or a 'full' marker" "rc=$rc marker-exists=$([ -f "$marker" ] && echo yes || echo no) lane=$lane out: $out"
    fi
}
GF_A_ROOT=1
gf_mk_pusher gf-pusher-info
mkdir -p "$TMP_ROOT/gf-pusher-info/.git/info"
echo "$gf_X $gf_A" > "$TMP_ROOT/gf-pusher-info/.git/info/grafts"
gf_check "graft-info" "$TMP_ROOT/gf-pusher-info"
gf_mk_pusher gf-pusher-env
echo "$gf_X $gf_A" > "$TMP_ROOT/gf-grafts-env"
GIT_GRAFT_FILE="$TMP_ROOT/gf-grafts-env" gf_check "graft-env" "$TMP_ROOT/gf-pusher-env"
GF_A_ROOT=0
gf_mk_pusher gf-pusher-clean
rc=0
out=$(cd "$TMP_ROOT/gf-pusher-clean" && bash "$HOOK" origin "$GF_ORIGIN" <<< "refs/heads/feat/gf $gf_B refs/heads/feat/gf $Z40" 2>&1) || rc=$?
gf_clean_lane=""
[ -f "$TMP_ROOT/gf-pusher-clean/.git/cr-pending/feat/gf" ] && gf_clean_lane=$(cut -d'|' -f3 "$TMP_ROOT/gf-pusher-clean/.git/cr-pending/feat/gf" | tr -d ' ')
if [ "$rc" -eq 0 ] && [ "$gf_clean_lane" = "full" ]; then
    pass "graft-control: a clean push with no graft passes the gate and is marked for full review"
else
    fail "graft-control: expected rc=0 and a full-lane marker" "rc=$rc lane=$gf_clean_lane out: $out"
fi

echo "TEST: base skew guard (behind-main warn-only, merge-forward clears, origin-lag warn)"
SK_ORIGIN="$TMP_ROOT/sk-origin.git"
git init -q --bare -b main "$SK_ORIGIN"
SK_SEED="$TMP_ROOT/sk-seed"
git init -q -b main "$SK_SEED"
echo base > "$SK_SEED/README.txt"
git -C "$SK_SEED" add -A
git -C "$SK_SEED" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$SK_SEED" push -q "$SK_ORIGIN" main
SK_P="$TMP_ROOT/sk-pusher"
git clone -q "$SK_ORIGIN" "$SK_P"
git -C "$SK_P" checkout -qb feat/sk main
mkdir -p "$SK_P/scripts"
echo 'echo hi' > "$SK_P/scripts/x.sh"
git -C "$SK_P" add -A
git -C "$SK_P" -c user.email=b@t -c user.name=b commit -q -m "feat: x"
sk_tip=$(git -C "$SK_P" rev-parse HEAD)
sk_line="refs/heads/feat/sk $sk_tip refs/heads/feat/sk $Z40"
for i in $(seq 1 31); do
    echo "$i" > "$SK_SEED/m$i.txt"
    git -C "$SK_SEED" add -A
    git -C "$SK_SEED" -c user.email=a@t -c user.name=a commit -q -m "main $i"
done
git -C "$SK_SEED" push -q "$SK_ORIGIN" main
git -C "$SK_P" fetch -q origin
git -C "$SK_P" branch -qf main origin/main
rc=0
out=$(cd "$SK_P" && bash "$HOOK" origin "$SK_ORIGIN" <<< "$sk_line" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [[ "$out" == *"31 commits behind"* ]] && [[ "$out" == *"git merge "* ]]; then
    pass "skew: a base 31 commits behind main (past the old limit) warns, rc=0, names the git merge recovery"
else
    fail "skew: expected rc=0, '31 commits behind' and a 'git merge' command" "rc=$rc out: $out"
fi
rc=0
out=$(cd "$SK_P" && CR_STALE_BASE_MAX=3 bash "$HOOK" origin "$SK_ORIGIN" <<< "$sk_line" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [[ "$out" == *"31 commits behind"* ]]; then
    pass "skew: the retired CR_STALE_BASE_MAX knob no longer refuses (rc=0)"
else
    fail "skew: CR_STALE_BASE_MAX must not refuse any more" "rc=$rc out: $out"
fi
git -C "$SK_P" -c user.email=b@t -c user.name=b merge -q --no-edit main
sk_tip=$(git -C "$SK_P" rev-parse HEAD)
sk_line="refs/heads/feat/sk $sk_tip refs/heads/feat/sk $Z40"
rc=0
out=$(cd "$SK_P" && bash "$HOOK" origin "$SK_ORIGIN" <<< "$sk_line" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [[ "$out" != *"commits behind"* ]]; then
    pass "skew: after merging main forward there is no behind warning"
else
    fail "skew: expected rc=0 and no 'commits behind' after a merge-forward" "rc=$rc out: $out"
fi
git -C "$SK_P" checkout -q main
for i in 1 2; do
    echo "$i" > "$SK_P/l$i.txt"
    git -C "$SK_P" add -A
    git -C "$SK_P" -c user.email=b@t -c user.name=b commit -q -m "local $i"
done
git -C "$SK_P" checkout -q feat/sk
git -C "$SK_P" -c user.email=b@t -c user.name=b rebase -q main
sk_tip=$(git -C "$SK_P" rev-parse HEAD)
sk_line="refs/heads/feat/sk $sk_tip refs/heads/feat/sk $Z40"
rc=0
out=$(cd "$SK_P" && bash "$HOOK" origin "$SK_ORIGIN" <<< "$sk_line" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [[ "$out" == *"2 commits ahead of origin/main"* ]]; then
    pass "skew: local main 2 ahead of origin/main warns (rc=0)"
else
    fail "skew: expected rc=0 and '2 commits ahead of origin/main'" "rc=$rc out: $out"
fi

echo "TEST: claude/backup-<ticket>-<slug> pushes write no CR marker; other branches still do"
BK_ORIGIN="$TMP_ROOT/bk-origin.git"
git init -q --bare -b main "$BK_ORIGIN"
BK_P="$TMP_ROOT/bk-pusher"
git init -q -b main "$BK_P"
echo base > "$BK_P/README.txt"
git -C "$BK_P" add -A
git -C "$BK_P" -c user.email=a@t -c user.name=a commit -q -m base
git -C "$BK_P" remote add origin "$BK_ORIGIN"
git -C "$BK_P" push -q origin main
git -C "$BK_P" checkout -qb bk-seed
mkdir -p "$BK_P/scripts"
echo 'echo hi' > "$BK_P/scripts/x.sh"
git -C "$BK_P" add -A
git -C "$BK_P" -c user.email=b@t -c user.name=b commit -q -m "wip: x"
bk_tip=$(git -C "$BK_P" rev-parse HEAD)
bk_push() {
    local br="$1"
    git -C "$BK_P" branch -qf "$br" "$bk_tip"
    git -C "$BK_P" checkout -q "$br"
    rc=0
    out=$(cd "$BK_P" && bash "$HOOK" origin "$BK_ORIGIN" <<< "refs/heads/$br $bk_tip refs/heads/$br $Z40" 2>&1) || rc=$?
    bk_marker="$BK_P/.git/cr-pending/$br"
}
bk_push claude/backup-6584-fix+acme-1843-hook-matcher
if [ "$rc" -eq 0 ] && [ ! -f "$bk_marker" ] && [[ "$out" == *"worktree backup ref"* ]]; then
    pass "backup: claude/backup-6584-<slug> with a code diff -> rc=0, exemption message, no CR marker written"
else
    fail "backup: expected rc=0, the exemption message and no marker" "rc=$rc marker-exists=$([ -f "$bk_marker" ] && echo yes || echo no) out: $out"
fi
bk_re='^claude/backup-[0-9]+-[A-Za-z0-9._+-]+$'
if grep -qF -- "$bk_re" "$HOOK" && grep -qF -- "$bk_re" "$SCRIPT_DIR/check-cr-marker-on-pr-create.sh"; then
    pass "backup: the push hook and the pr-create hook carry the same backup pattern"
else
    fail "backup: the two hooks must carry the same backup pattern" "pattern: $bk_re"
fi
for bk_branch in claude/feature-x claude/backup-x claude/backup-6584 claude/backup-6584- claude/backup-abc-slug claude/backup-6584-a/b claude/backup2-6584-x feat/claude/backup-6584-x; do
    bk_push "$bk_branch"
    if [ "$rc" -eq 0 ] && [ -f "$bk_marker" ]; then
        pass "backup: '$bk_branch' is not a backup ref -> still gated (marker written)"
    else
        fail "backup: '$bk_branch' must still be gated" "rc=$rc marker-exists=$([ -f "$bk_marker" ] && echo yes || echo no) out: $out"
    fi
done
git -C "$BK_P" branch -qf claude/backup-6584-local "$bk_tip"
git -C "$BK_P" branch -qf feat/bk-dest "$bk_tip"
git -C "$BK_P" checkout -q feat/bk-dest
rc=0
out=$(cd "$BK_P" && bash "$HOOK" origin "$BK_ORIGIN" <<< "refs/heads/claude/backup-6584-local $bk_tip refs/heads/feat/bk-dest $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$BK_P/.git/cr-pending/feat/bk-dest" ]; then
    pass "backup: a backup-named LOCAL branch pushed to a feature destination is still gated"
else
    fail "backup: destination decides the exemption, not the local name" "rc=$rc out: $out"
fi
git -C "$BK_P" branch -qf claude/backup-6584-multi "$bk_tip"
git -C "$BK_P" branch -qf feat/bk-multi "$bk_tip"
git -C "$BK_P" checkout -q feat/bk-multi
rc=0
out=$(cd "$BK_P" && bash "$HOOK" origin "$BK_ORIGIN" <<< "refs/heads/claude/backup-6584-multi $bk_tip refs/heads/claude/backup-6584-multi $Z40
refs/heads/feat/bk-multi $bk_tip refs/heads/feat/bk-multi $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$BK_P/.git/cr-pending/feat/bk-multi" ] && [ ! -f "$BK_P/.git/cr-pending/claude/backup-6584-multi" ]; then
    pass "backup: in a multi-ref push the backup ref is exempt and the feature ref is still marked"
else
    fail "backup: exemption must be per ref" "rc=$rc out: $out"
fi
git -C "$BK_P" checkout -q main
rc=0
out=$(cd "$BK_P" && env -u PUSH_FOREIGN_REF_OK bash "$HOOK" origin "$BK_ORIGIN" <<< "refs/heads/claude/backup-6584-multi $bk_tip refs/heads/claude/backup-6584-multi $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 2 ] && [[ "$out" == *"refusing"* ]]; then
    pass "backup: the foreign-ref refusal still fires on a backup ref pushed from another checkout"
else
    fail "backup: foreign-ref refusal must still apply" "rc=$rc out: $out"
fi
gl_block=$(awk '/repo: https:\/\/github.com\/gitleaks\/gitleaks/{f=1;next} f&&/^ *- repo:/{exit} f' "$SCRIPT_DIR/../../.pre-commit-config.yaml")
if [[ "$gl_block" == *"id: gitleaks"* ]] && [[ "$gl_block" != *backup* ]]; then
    pass "backup: the gitleaks hook is still configured and carries no backup exemption"
else
    fail "backup: gitleaks must keep scanning backup pushes" "block: $gl_block"
fi

if bash "$SCRIPT_DIR/../cr/test-clear-review-marker-local.sh" --first-push; then
    pass "first push accepts the reviewed head and marks a head with an open finding"
else
    fail "first push did not honor the local review verdict"
fi

echo "TEST: fast-local pre-push gate"
FL_REPO="$TMP_ROOT/fl-repo"
FL_ANCHOR="$TMP_ROOT/fl-anchor"
FL_HOME="$TMP_ROOT/fl-home"
FL_ORIGIN="$TMP_ROOT/fl-origin.git"
FL_TELEMETRY="$FL_HOME/fast-local-gate.jsonl"
mkdir -p "$FL_REPO" "$FL_HOME" "$FL_ANCHOR/scripts/cr" "$FL_ANCHOR/scripts/lib" "$FL_ANCHOR/scripts/ci"
(
    fixture_enter_git_init_dir "$FL_REPO"
    git init -qb main
    git config user.email fixture@example.test
    git config user.name Fixture
    printf 'before\n' > app.sh
    git add app.sh
    git commit -qm 'chore: fixture no durations'
)
FL_NO_DURATION=$(git -C "$FL_REPO" rev-parse HEAD)
git init -q --bare "$FL_ORIGIN"
git -C "$FL_REPO" remote add origin "$FL_ORIGIN"
mkdir -p "$FL_REPO/scripts/cr" "$FL_REPO/scripts/lib" "$FL_REPO/scripts/ci" "$FL_REPO/scripts/handover"
cp "$SCRIPT_DIR/../cr/anchor-handoff.sh" "$FL_REPO/scripts/cr/"
cp "$SCRIPT_DIR/../lib/review-default-base.sh" "$SCRIPT_DIR/../lib/prim.sh" "$FL_REPO/scripts/lib/"
cp "$SCRIPT_DIR/../lib/timeout-bin.sh" "$FL_REPO/scripts/lib/"
cp "$SCRIPT_DIR/../ci/home-canary.sh" "$SCRIPT_DIR/../ci/live-witness.sh" "$FL_REPO/scripts/ci/"
printf '\n' > "$FL_REPO/scripts/ci/tree-invariant-suites.txt"
printf 'scripts/test-fast.sh\t3\n' > "$FL_REPO/scripts/ci/suite-durations.tsv"
: > "$FL_REPO/scripts/ci/suite-tiers.tsv"
printf 'bash app.sh\n' > "$FL_REPO/scripts/test-fast.sh"
cat > "$FL_REPO/scripts/ci/impacted-selection.sh" <<'EOS'
#!/usr/bin/env bash
printf 'mode impacted\nreason fixture\n'
[ "${FL_TEST_SKEW:-0}" = 1 ] || printf 'suite scripts/test-fast.sh\n'
EOS
cat > "$FL_REPO/scripts/handover/suite-coverage.sh" <<'EOS'
#!/usr/bin/env bash
[ "$1" != --runner ] || shift 4
for suite in "$@"; do printf '%s: runs in PR CI (cap 60s)\n' "$suite"; done
EOS
cat > "$FL_REPO/scripts/ci/run-shell-tests.sh" <<'EOS'
#!/usr/bin/env bash
[ "$#" -eq 3 ] && [ "$1" = --only-list ] && [ "$3" = . ] || exit 2
common=$(git rev-parse --git-common-dir) || exit 2
common=$(cd "$common" && pwd -P) || exit 2
phase_dir=$(cd "$(dirname "$SUITE_MANIFEST")" && pwd -P) || exit 2
case "$phase_dir" in "$common/fast-local/"*/P1) ;; *) exit 2 ;; esac
[ "$2" = "$phase_dir/list" ] && [ -f "$phase_dir/list" ] && [ ! -L "$phase_dir/list" ] || exit 2
[ "$SUITE_MANIFEST" = "$phase_dir/manifest" ] && [ "$FAIL_LOG_DIR" = "$phase_dir/fail-logs" ] || exit 2
cmp -s "$phase_dir/list" <(printf 'scripts/test-fast.sh\n') || exit 2
printf 'mode full\nreason fixture\nran 0 scripts/test-fast.sh\n' > "$SUITE_MANIFEST"
: > "$FAIL_LOG_DIR/.run-complete"
echo 'live-witness: on, 1 suites watched, 0 hard, 0 warn'
EOS
if git -C "$SCRIPT_DIR/../.." cat-file blob 87950671c597e0ac97de021268016a0ae485969f > "$FL_HOME/legacy-gate.sh"; then
    :
elif [ "$(git -C "$SCRIPT_DIR/../.." rev-parse --is-shallow-repository)" = true ]; then
    printf '#!/usr/bin/env bash\nexit 2\n' > "$FL_HOME/legacy-gate.sh"
else
    fail 'historical gate blob unavailable in full checkout'
    exit 1
fi
cp "$FL_HOME/legacy-gate.sh" "$FL_REPO/scripts/cr/impacted-suites.sh"
git -C "$FL_REPO" add -A
git -C "$FL_REPO" commit -qm 'chore: old trusted fixture'
FL_OLD_BASE=$(git -C "$FL_REPO" rev-parse HEAD)
sed 's/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=enforce/' "$SCRIPT_DIR/../cr/impacted-suites.sh" > "$FL_REPO/scripts/cr/impacted-suites.sh"
git -C "$FL_REPO" commit -qam 'chore: trusted fixture gate'
FL_BASE=$(git -C "$FL_REPO" rev-parse HEAD)
git -C "$FL_REPO" push -q origin main
git -C "$FL_REPO" checkout -qb feat/fl-fast
printf 'after\n' >> "$FL_REPO/app.sh"
sed 's/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=shadow/' "$SCRIPT_DIR/../cr/impacted-suites.sh" > "$FL_REPO/scripts/cr/impacted-suites.sh"
git -C "$FL_REPO" commit -qam 'fix: fixture work'
FL_HEAD=$(git -C "$FL_REPO" rev-parse HEAD)
FL_MAIN_HEAD="$FL_HEAD"
FL_MARKER="$FL_REPO/.git/cr-pending/feat/fl-fast"
FL_REC="$FL_REPO/.git/fast-local/$FL_HEAD.tsv"
cp "$SCRIPT_DIR/../cr/anchor-handoff.sh" "$FL_ANCHOR/scripts/cr/"
cp "$SCRIPT_DIR/../lib/"{review-default-base,suite-semaphore,proc-tree,worktree-prune-scoped}.sh "$FL_ANCHOR/scripts/lib/"
cp "$SCRIPT_DIR/../ci/suite-ledger.sh" "$FL_ANCHOR/scripts/ci/"
cp "$FL_REPO/scripts/ci/tree-invariant-suites.txt" "$FL_ANCHOR/scripts/ci/"
FL_SCRIPT="$FL_ANCHOR/scripts/cr/impacted-suites.sh"
fl_phase() { sed "s/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=$1/" "$SCRIPT_DIR/../cr/impacted-suites.sh" > "$FL_SCRIPT"; }
fl_sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}
fl_make_record() {
    local status="$1" fate="$2" lister tree blob log manifest run_dir n=0
    lister=$(cd "$FL_REPO" && bash "$FL_SCRIPT" --lister-id)
    tree=$(git -C "$FL_REPO" rev-parse "$FL_HEAD^{tree}")
    blob=$(printf 'scripts/test-fast.sh\n' | git -C "$FL_REPO" hash-object --stdin)
    run_dir="$FL_REPO/.git/fast-local/$FL_HEAD.d/fixture/P1"
    mkdir -p "$run_dir"
    log="$run_dir/canary.log"; manifest="$run_dir/manifest"
    [ "$fate" != fail ] || n=1
    printf 'ran %s scripts/test-fast.sh\n' "$n" > "$manifest"
    printf 'fixture log\n' > "$log"
    {
        printf 'schema\t2\nstatus\t%s\nreason\t-\nhead\t%s\ntree\t%s\nmb\t%s\nsuites_blob\t%s\nlister\t%s\nrun_id\tfixture\n' "$status" "$FL_HEAD" "$tree" "$FL_BASE" "$blob" "$lister"
        printf 'P1_manifest_sha256\t%s\nP2_manifest_sha256\t-\nP3_manifest_sha256\t-\n' "$(fl_sha "$manifest")"
        printf 'scripts/test-fast.sh\t%s\tfixture\t1\t%s\t%s\n' "$fate" "$log" "$(fl_sha "$log")"
    } > "$FL_REC"
}
fl_push() {
    local source="$1" remote="$2" endpoint="$3" branch; shift 3
    branch=$(git -C "$FL_REPO" symbolic-ref --short HEAD)
    FL_MARKER="$FL_REPO/.git/cr-pending/$branch"
    rm -f "$FL_MARKER"
    fl_telemetry_before=$(fl_telemetry_count)
    rc=0
    if [ "$source" = anchor ]; then
        out=$(cd "$FL_REPO" && env HOME="$FL_HOME" HIMMEL_REPO="$FL_ANCHOR" HIMMEL_TEST_FIXTURE=1 HIMMEL_FAST_LOCAL_TELEMETRY="$FL_TELEMETRY" "$@" bash "$HOOK" "$remote" "$endpoint" <<< "refs/heads/$branch $FL_HEAD refs/heads/$branch $Z40" 2>&1) || rc=$?
    else
        out=$(cd "$FL_REPO" && env -u HIMMEL_REPO HOME="$FL_HOME" HIMMEL_TEST_FIXTURE=1 HIMMEL_FAST_LOCAL_TELEMETRY="$FL_TELEMETRY" "$@" bash "$HOOK" "$remote" "$endpoint" <<< "refs/heads/$branch $FL_HEAD refs/heads/$branch $Z40" 2>&1) || rc=$?
    fi
}
fl_telemetry_count() {
    if [ -f "$FL_TELEMETRY" ]; then wc -l < "$FL_TELEMETRY"; else echo 0; fi
}
fl_expect_push() {
    if [ "$rc" -eq "$1" ] && [[ "$out" == *"$2"* ]]; then pass "$3"; else fail "$3" "rc=$rc out=$out"; fi
}
fl_last_telemetry() {
    [ "$(fl_telemetry_count)" -eq "$((fl_telemetry_before + 1))" ] && tail -n 1 "$FL_TELEMETRY" | jq -e "$1" >/dev/null
}
for phase in shadow enforce; do
    fl_phase "$phase"
    want_rc=0; [ "$phase" != enforce ] || want_rc=2
    fl_make_record complete fail
    fl_push anchor origin "$FL_ORIGIN"
    fl_expect_push "$want_rc" 'RED scripts/test-fast.sh' "FL7a/b $phase red record"
    if [[ "$out" == *'--fast-local'* ]] && fl_last_telemetry ".phase==\"$phase\" and .verdict==\"fail\" and .gate_source==\"anchor\""; then pass "FL7a/b $phase remedy and telemetry"; else fail "FL7a/b $phase remedy/telemetry" "$out"; fi
    if { [ "$want_rc" -eq 0 ] && [ -s "$FL_MARKER" ]; } || { [ "$want_rc" -eq 2 ] && [ ! -e "$FL_MARKER" ]; }; then pass "FL7a/b $phase marker ordering"; else fail "FL7a/b $phase marker ordering"; fi
    for state in missing stale invalid; do
        fl_make_record complete pass
        case "$state" in
            missing) rm -f "$FL_REC" ;;
            stale) sed 's/^tree[[:space:]].*/tree	0000000000000000000000000000000000000000/' "$FL_REC" > "$FL_HOME/stale"; mv "$FL_HOME/stale" "$FL_REC" ;;
            invalid) sed 's/^status[[:space:]].*/status	invalid/' "$FL_REC" > "$FL_HOME/invalid"; mv "$FL_HOME/invalid" "$FL_REC" ;;
        esac
        fl_push anchor origin "$FL_ORIGIN"
        fl_expect_push "$want_rc" "$state" "FL7c $phase $state record"
        if [[ "$out" == *'--fast-local'* ]] && fl_last_telemetry ".verdict==\"$state\""; then pass "FL7c $phase $state remedy and telemetry"; else fail "FL7c $phase $state remedy/telemetry" "$out"; fi
    done
done
fl_phase enforce
fl_make_record complete fail
fl_push anchor origin "$FL_ORIGIN"
fl_expect_push 2 'RED scripts/test-fast.sh' 'FL7d branch shadow cannot override anchor enforce'
fl_push archive-fallback origin "$FL_ORIGIN"
fl_expect_push 2 'RED scripts/test-fast.sh' 'FL7e archived base enforce, not branch shadow'
if fl_last_telemetry '.gate_source=="archive-fallback" and .phase=="enforce"'; then pass 'FL7e archived source telemetry'; else fail 'FL7e archive telemetry'; fi
n=$(wc -l < "$FL_TELEMETRY" 2>/dev/null || echo 0)
fl_push anchor origin "$FL_ORIGIN" SKIP_CR=1
if [ "$rc" -eq 0 ] && [ ! -e "$FL_MARKER" ] && [ "$n" = "$(wc -l < "$FL_TELEMETRY" 2>/dev/null || echo 0)" ]; then pass 'FL7f existing skip early return'; else fail 'FL7f skip early return' "$out"; fi
rc=0; out=$(cd "$FL_REPO" && env HOME="$FL_HOME" HIMMEL_REPO="$FL_ANCHOR" HIMMEL_TEST_FIXTURE=1 HIMMEL_FAST_LOCAL_TELEMETRY="$FL_TELEMETRY" bash "$HOOK" origin "$FL_ORIGIN" <<< "refs/heads/main $FL_BASE refs/heads/main $Z40" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [ "$n" = "$(wc -l < "$FL_TELEMETRY" 2>/dev/null || echo 0)" ]; then pass 'FL7h default branch unchanged'; else fail 'FL7h default branch' "$out"; fi
git -C "$FL_REPO" update-ref refs/heads/main "$FL_NO_DURATION"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_NO_DURATION"
fl_push anchor origin "$FL_ORIGIN"
if [ "$rc" -eq 0 ] && [ "$n" = "$(wc -l < "$FL_TELEMETRY" 2>/dev/null || echo 0)" ]; then pass 'FL7g base without durations inactive'; else fail 'FL7g inactive gate' "$out"; fi
git -C "$FL_REPO" update-ref -d refs/heads/main
git -C "$FL_REPO" update-ref -d refs/remotes/origin/main
fl_push anchor origin "$FL_ORIGIN"
fl_expect_push 2 "no 'main' or 'origin/main' ref" 'FL7i existing unresolvable base refusal'
git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
if grep -q '^fast_local_prepush_gate()' "$HOOK"; then
    awk '/^fast_local_gate_unknown\(\)|^fast_local_prepush_gate\(\)/{on=1} on{print} on&&/^}/{on=0}' "$HOOK" > "$FL_HOME/gate-functions.sh"
    printf '\nfast_local_prepush_gate main "" "%s"\n' "$FL_HEAD" >> "$FL_HOME/gate-functions.sh"
    rc=0; out=$(cd "$FL_REPO" && env HOME="$FL_HOME" HIMMEL_TEST_FIXTURE=1 HIMMEL_FAST_LOCAL_TELEMETRY="$FL_TELEMETRY" bash "$FL_HOME/gate-functions.sh" 2>&1) || rc=$?
    fl_expect_push 0 'WARN phase-unknown' 'FL7i missing db_sha warns'
else
    fail 'FL7i missing db_sha gate function absent'
fi
printf 'scripts/test-fast.sh\t^some-other-path$\n' >> "$FL_ANCHOR/scripts/ci/tree-invariant-suites.txt"
fl_make_record complete pass
fl_push archive-fallback origin "$FL_ORIGIN"
fl_expect_push 0 'lister-mismatch (archive-fallback)' 'FL7j same F after anchor lister change'
if fl_last_telemetry '.lister_mismatch==1 and .gate_source=="archive-fallback" and .verdict=="ok"'; then pass 'FL7j lister mismatch telemetry'; else fail 'FL7j lister telemetry'; fi
fl_push archive-fallback origin "$FL_ORIGIN" FL_TEST_SKEW=1
fl_expect_push 0 'lister-copy-skew' 'FL7k archive skew warns in enforce'
if fl_last_telemetry '.phase=="enforce" and .gate_source=="archive-fallback" and .invalid_reason=="lister-copy-skew"'; then pass 'FL7k enforce telemetry'; else fail 'FL7k enforce telemetry missing'; fi
FL_SAVED_BASE="$FL_BASE"; FL_SAVED_HEAD="$FL_HEAD"; FL_SAVED_REC="$FL_REC"
git -C "$FL_REPO" checkout -qb fixture-shadow-base "$FL_BASE"
sed 's/^FAST_LOCAL_PHASE=.*/FAST_LOCAL_PHASE=shadow/' "$SCRIPT_DIR/../cr/impacted-suites.sh" > "$FL_REPO/scripts/cr/impacted-suites.sh"
git -C "$FL_REPO" commit -qam 'fixture shadow base'
FL_BASE=$(git -C "$FL_REPO" rev-parse HEAD)
git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
printf 'shadow head\n' >> "$FL_REPO/app.sh"
git -C "$FL_REPO" commit -qam 'fixture shadow head'
FL_HEAD=$(git -C "$FL_REPO" rev-parse HEAD)
FL_REC="$FL_REPO/.git/fast-local/$FL_HEAD.tsv"
fl_phase shadow
fl_make_record complete pass
fl_push archive-fallback origin "$FL_ORIGIN" FL_TEST_SKEW=1
fl_expect_push 0 'lister-copy-skew' 'FL7k archive skew warns in shadow'
if fl_last_telemetry '.phase=="shadow" and .gate_source=="archive-fallback" and .invalid_reason=="lister-copy-skew"'; then pass 'FL7k shadow telemetry'; else fail 'FL7k shadow telemetry missing'; fi
FL_BASE="$FL_SAVED_BASE"; FL_HEAD="$FL_SAVED_HEAD"; FL_REC="$FL_SAVED_REC"
git -C "$FL_REPO" checkout -q feat/fl-fast
git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
fl_phase enforce
printf 'scripts/test-fast.sh\t^yet-another-path$\n' >> "$FL_ANCHOR/scripts/ci/tree-invariant-suites.txt"
fl_push anchor origin "$FL_ORIGIN"
fl_expect_push 2 stale 'FL7l anchor refuses older lister'
if grep -Fxq "command bash \"$FL_SCRIPT\" --fast-local $FL_BASE..$FL_HEAD" <<< "$out"; then pass 'FL7l exact recovery command'; else fail 'FL7l wrong recovery command' "$out"; fi
rc=0; out=$(cd "$FL_REPO" && env HOME="$FL_HOME" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 bash "$FL_SCRIPT" --fast-local "$FL_BASE..$FL_HEAD" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass 'FL7l printed remedy re-records'; else fail 'FL7l remedy run' "$out"; fi
fl_push anchor origin "$FL_ORIGIN"
if [ "$rc" -eq 0 ] && [ -s "$FL_MARKER" ] && fl_last_telemetry '.verdict=="ok" and .gate_source=="anchor"'; then pass 'FL7l refreshed record permits push'; else fail 'FL7l refreshed record push' "$out"; fi
cp "$FL_HOME/legacy-gate.sh" "$FL_SCRIPT"
fl_push anchor origin "$FL_ORIGIN"
fl_expect_push 0 'WARN phase-unknown' 'FL7m pre-feature anchor bootstrap'
if fl_last_telemetry '.phase=="unknown" and .invalid_reason=="phase-unknown" and .gate_source=="anchor"'; then pass 'FL7m old anchor telemetry'; else fail 'FL7m old anchor telemetry'; fi
git -C "$FL_REPO" update-ref refs/heads/main "$FL_OLD_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_OLD_BASE"
fl_push archive-fallback origin "$FL_ORIGIN"
fl_expect_push 0 'WARN phase-unknown' 'FL7m pre-feature archived bootstrap'
if fl_last_telemetry '.phase=="unknown" and .invalid_reason=="phase-unknown" and .gate_source=="archive-fallback"'; then pass 'FL7m old archive telemetry'; else fail 'FL7m old archive telemetry'; fi
git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
printf '#!/usr/bin/env bash\necho not-a-phase\nexit 1\n' > "$FL_SCRIPT"
fl_push anchor origin "$FL_ORIGIN"
fl_expect_push 0 'WARN phase-unknown' 'FL7m invalid first phase line warns'
printf '#!/usr/bin/env bash\necho phase enforce\nexit 1\n' > "$FL_SCRIPT"
fl_push anchor origin "$FL_ORIGIN"
if [ "$rc" -eq 2 ]; then pass 'FL7m valid enforce phase then error refuses'; else fail 'FL7m enforce error must refuse' "$out"; fi
fl_phase enforce
git -C "$FL_REPO" checkout -qb fixture-untrusted "$FL_BASE"
printf '#!/usr/bin/env bash\ntouch "%s"\necho phase enforce\nexit 1\n' "$FL_HOME/sentinel" > "$FL_REPO/scripts/cr/impacted-suites.sh"
git -C "$FL_REPO" commit -qam 'fixture untrusted base'
FL_UNTRUSTED=$(git -C "$FL_REPO" rev-parse HEAD)
printf 'untrusted head\n' >> "$FL_REPO/app.sh"
git -C "$FL_REPO" commit -qam 'fixture head'
FL_HEAD=$(git -C "$FL_REPO" rev-parse HEAD)
FL_FORK="$TMP_ROOT/fl-fork.git"
git init -q --bare "$FL_FORK"
git -C "$FL_REPO" push -q "$FL_FORK" "$FL_UNTRUSTED:refs/heads/main"
git -C "$FL_FORK" symbolic-ref HEAD refs/heads/main
git -C "$FL_REPO" remote add fork "$FL_FORK"
git -C "$FL_REPO" update-ref refs/remotes/fork/main "$FL_UNTRUSTED"
for source in anchor archive-fallback; do
    for kind in named url local missing-origin; do
        git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
        git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
        case "$kind" in
            named) remote=fork; endpoint="$FL_FORK" ;;
            url) remote="$FL_FORK"; endpoint="$FL_FORK" ;;
            local|missing-origin) remote=origin; endpoint="$FL_ORIGIN"; git -C "$FL_REPO" update-ref refs/heads/main "$FL_UNTRUSTED" ;;
        esac
        [ "$kind" != missing-origin ] || git -C "$FL_REPO" update-ref -d refs/remotes/origin/main
        before=$(find "$FL_HOME/himmel_tmp" -print 2>/dev/null | LC_ALL=C sort || true)
        fl_push "$source" "$remote" "$endpoint"
        fl_expect_push 0 'WARN phase-unknown (untrusted-base-ref)' "FL7n $source $kind untrusted base"
        after=$(find "$FL_HOME/himmel_tmp" -print 2>/dev/null | LC_ALL=C sort || true)
        if [ "$before" = "$after" ] && [ ! -e "$FL_HOME/sentinel" ] && [ -s "$FL_MARKER" ] && fl_last_telemetry '.phase=="unknown" and .invalid_reason=="untrusted-base-ref" and .gate_source=="none"'; then pass "FL7n $source $kind no execution/marker unchanged"; else fail "FL7n $source $kind isolation/telemetry" "$out"; fi
    done
done
git -C "$FL_REPO" update-ref refs/heads/main "$FL_BASE"
git -C "$FL_REPO" update-ref refs/remotes/origin/main "$FL_BASE"
git -C "$FL_REPO" checkout -q feat/fl-fast
FL_HEAD="$FL_MAIN_HEAD"
FL_REC="$FL_REPO/.git/fast-local/$FL_HEAD.tsv"
fl_phase shadow
fl_make_record complete fail
printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n{"kind":"comments","branch":"feat/fl-fast","head":"%s","status":"ok","count":0}\n{"kind":"blast","branch":"feat/fl-fast","head":"%s","status":"ran"}\n' "$FL_HEAD" "$FL_HEAD" "$FL_HEAD" > "$FL_REPO/.git/cr-critic-scores.jsonl"
mkdir -p "$FL_HOME/bin"
cat > "$FL_HOME/bin/gh" <<'EOS'
#!/bin/sh
test "$1 $2" = "pr list"
EOS
chmod +x "$FL_HOME/bin/gh"
mkdir -p "$FL_REPO/scripts/hooks" "$FL_REPO/scripts/guardrails"
cp "$SCRIPT_DIR/../cr/"{clear-review-marker.sh,review-round.sh,ledger-amend-auth.js,blast-scope.cjs} "$FL_REPO/scripts/cr/"
cp "$SCRIPT_DIR/../lib/"{pr-head-reviewed.sh,chokepoint-seam-guard.sh,shared-branch-lock.sh,timeout-bin.sh,attest-trailers.sh,check-pr-title.sh,ticket-id-internal.sh,project-mode.sh} "$FL_REPO/scripts/lib/"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$FL_REPO/scripts/guardrails/"
cp "$SCRIPT_DIR/"{check-cr-before-push.sh,check-commit-msg.sh} "$FL_REPO/scripts/hooks/"
cp "$SCRIPT_DIR/../ci/check-pr-body-local.sh" "$FL_REPO/scripts/ci/"
HOOK="$FL_REPO/scripts/hooks/check-cr-before-push.sh"
fl_push anchor origin "$FL_ORIGIN" PATH="$FL_HOME/bin:$PATH"
if [ "$rc" -eq 0 ] && [[ "$out" == *'first push of ledger-certified'* ]] && [[ "$out" == *'RED scripts/test-fast.sh'* ]] && [ ! -e "$FL_MARKER" ] && fl_last_telemetry '.phase=="shadow" and .verdict=="fail"'; then pass 'FL7o gate precedes certified first-push return'; else fail 'FL7o certified first push' "$out"; fi
if jq -es 'length > 0 and any(.[]; .phase == "unknown") and all(.[]; .v == 1 and (.ts | type == "string" and length > 0) and (.host | type == "string" and length > 0) and .kind == "fast-local-gate" and .source == (if .phase == "unknown" then "check-cr-before-push" else "impacted-suites" end))' "$FL_TELEMETRY" >/dev/null; then pass 'FL7p telemetry envelope'; else fail 'FL7p missing telemetry envelope'; fi

HOOK="$SCRIPT_DIR/check-cr-before-push.sh"
REPO="$TMP_ROOT/certified"
BARE_ORIGIN="$TMP_ROOT/cert-origin"
git init -q --bare -b main "$BARE_ORIGIN"
git clone -q "$BARE_ORIGIN" "$REPO"
git -C "$REPO" config user.name fixture
git -C "$REPO" config user.email fixture
export HIMMEL_REPO="$REPO"
mkdir -p "$REPO/scripts/"{cr,lib,ci,testing,handover/chief-kit}
cp "$SCRIPT_DIR/../cr/pr-check-prepublish.sh" "$REPO/scripts/cr/"
cp "$SCRIPT_DIR/../lib/"{review-default-base,git-clean,prim,tests-github}.sh "$REPO/scripts/lib/"
for dep in cr/critic-panel.sh ci/run-shell-tests.sh handover/chief-kit/ready-check.sh lib/ticket-status.sh cr/impacted-suites.sh; do
    echo 'touch .git/forbidden; exit 1' > "$REPO/scripts/$dep"
done
echo 'exit 0' > "$REPO/scripts/cr/clear-review-marker.sh"
printf '%s\n' 'shift 3' 'exec "$@"' > "$REPO/scripts/lib/cgroup-run.sh"
while IFS= read -r dep; do
    [ ! -e "$REPO/scripts/$dep" ] || continue
    mkdir -p "$REPO/scripts/${dep%/*}"
    echo 'exit 0' > "$REPO/scripts/$dep"
done < <(awk '/^(tree|base) / {print $2;for(i=4;i<=NF;i++)print $i}' "$REPO/scripts/cr/pr-check-prepublish.sh")
git -C "$REPO" add .
git -C "$REPO" commit -qm base
git -C "$REPO" push -q origin main
base=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -qb topic
echo work > "$REPO/work.sh"
git -C "$REPO" add .
git -C "$REPO" commit -qm work
tip=$(git -C "$REPO" rev-parse HEAD)
mkdir -p "$REPO/.git/cr-prepublish"
certificate=$REPO/.git/cr-prepublish/topic
active_push() {
    local rc=0 out start=$SECONDS
    out=$(run_hook_refs "refs/heads/topic $tip refs/heads/topic $2") || rc=$?
    if [ "$rc" = "$1" ] && [[ "$out" == *"$3"* ]] && [ ! -e "$REPO/.git/cr-pending/topic" ] &&
        [ ! -e "$REPO/.git/forbidden" ] && [ $((SECONDS-start)) -lt 10 ]; then pass "active push ${4:-$3}"; else fail "active push ${4:-$3} rc=$rc" "$out"; fi
}
stamp() {
    printf '%s\n' 'v 1' 'branch topic' "head $tip" "base $base" "inputs $tip${tip:0:24} $tip${tip:0:24} -" \
        'step range-gates 0' 'step documented-commands skip' 'step suites 0 0' 'step coderabbit skip' 'step evidence skip' 'step body 0' 'step review 0' > "$certificate"
    printf '{"kind":"impacted","branch":"topic","head":"%s","status":"ok"}\n' "$tip" > "$REPO/.git/cr-critic-scores.jsonl"
}
stamp
active_push 0 "$Z40" "certified topic"
active_push 0 "$tip" "certified topic"
git -C "$REPO" checkout -qb grown "$base"
printf 'scripts/test-new.sh\t.\n' >> "$REPO/scripts/ci/tree-invariant-suites.txt"
echo 'exit 0' > "$REPO/scripts/test-new.sh"
git -C "$REPO" add scripts/ci/tree-invariant-suites.txt scripts/test-new.sh
git -C "$REPO" commit -qm grown
git -C "$REPO" push -q origin grown:main
git -C "$REPO" checkout -q topic
active_push 0 "$tip" "certified topic" "certified topic after main's list of tests grew"
old=$tip
echo more >> "$REPO/work.sh"
git -C "$REPO" commit -qam more
tip=$(git -C "$REPO" rev-parse HEAD)
active_push 2 "$old" stale-head
stamp
sed "s/^base .*/base $old/" "$certificate" > "$TMP_ROOT/stale"
cp "$TMP_ROOT/stale" "$certificate"
active_push 2 "$old" stale-base
stamp
: > "$REPO/.git/cr-critic-scores.jsonl"
active_push 2 "$old" impacted
rm "$certificate"
active_push 2 "$old" missing-certificate
SKIP_CR=1 active_push 0 "$old" WARNING
git -C "$REPO" checkout -q main
active_push 2 "$old" prepublish
git -C "$REPO" checkout -q topic
echo broken > "$REPO/.git/refs/remotes/origin/main"
active_push 2 "$old" ""

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
