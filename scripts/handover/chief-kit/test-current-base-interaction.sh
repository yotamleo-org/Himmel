#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2031,SC2034,SC2154,SC2329
# scripts/handover/chief-kit/test-current-base-interaction.sh - suite for
# current-base-interaction.sh (classify, prove, status): the one-hop interaction
# classifier, the combined-tree floor and the paired-control proof executor,
# run against throwaway git fixtures (an origin with refs/pull/<n>/head, an
# anchor clone, a fixture runner that emits the real runner's log shapes).
#
# Platform guard: POSIX bash 3.2+, git >= 2.38 (merge-tree --write-tree).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../../.." && pwd)"
HELPER="$HERE/current-base-interaction.sh"
# shellcheck source=fixtures/interaction-suite-fixture.sh
# shellcheck disable=SC1091
. "$HERE/fixtures/interaction-suite-fixture.sh"

echo "== (a) witness shape: same file, separate hunks =="
witness_pair
hx classify 1 "$H"
check "(a) class INTERACTION" "$(kv class)" INTERACTION
contains "(a) X1 edge" "$(kv edges)" "X1:"
contains "(a) F1 holds the shared suite" "$(kv floor)" scripts/hooks/test-inv.sh
check "(a) suite eligible with no duration row" "$(kv floor_provable)" yes
check "(a) classify exit 0" "$RC" 0
hx prove 1 "$H"
check "(a) result FAIL" "$(kv result)" FAIL
check "(a) prove exit 1" "$RC" 1
check "(a) status fail" "$(sv scripts/hooks/test-inv.sh status)" fail
check "(a) head control passed" "$(sv scripts/hooks/test-inv.sh ctl_head)" pass
check "(a) base control passed" "$(sv scripts/hooks/test-inv.sh ctl_base)" pass
[ -f "$(recpath 1 "$H" "$B")" ] && echo "ok - (a) record written" || { echo "FAIL - (a) no record"; fails=$((fails+1)); }
hx status 1 "$H"
check "(a) status refuses a FAIL record" "$RC" 1

echo "== (b) X3a: one tree-invariant row hit from both sides =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(b) class" "$(kv class)" INTERACTION
contains "(b) X3 edge" "$(kv edges)" "X3:1"
contains "(b) F4 suite" "$(kv floor)" scripts/lint/test-scan.sh

echo "== (b2) X3b: one side edits the invariant suite, the other a matched path =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/lint/test-scan.sh '# h'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(b2) class" "$(kv class)" INTERACTION
contains "(b2) F4 suite" "$(kv floor)" scripts/lint/test-scan.sh

echo "== (c) X2: one-hop source edge =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h edit'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
check "(c) class" "$(kv class)" INTERACTION
contains "(c) X2 edge" "$(kv edges)" "X2:1"
contains "(c) F3 holds the changed source suite" "$(kv floor)" scripts/x/test-caller.sh

echo "== (d) disjoint =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx classify 1 "$H"
check "(d) class DISJOINT" "$(kv class)" DISJOINT
check "(d) empty floor" "$(kv floor)" ""
hx status 1 "$H"
check "(d) status ok" "$RC" 0
contains "(d) status line" "$OUT" "class=DISJOINT"

echo "== (d2) disjoint under the real tree-invariant and X3 exclusion lists =="
fx_new; cp "$SRC/scripts/ci/tree-invariant-suites.txt" "$SRC/scripts/ci/interaction-x3-exclusions.txt" "$SEED/scripts/ci/"; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx classify 1 "$H"
check "(d2) two unrelated changes stay DISJOINT" "$(kv class)" DISJOINT

echo "== (e) delete on main, reference on the PR =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-user.sh 'bash scripts/lib/gone-lib.sh'; fx_pr 1
fx_main; fx_rm scripts/lib/gone-lib.sh; fx_push_main "main deletes gone-lib"
hx classify 1 "$H"
check "(e) class INTERACTION" "$(kv class)" INTERACTION
contains "(e) X2 edge" "$(kv edges)" "X2:"

echo "== (f) rename on one side, edit of the old name on the other =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/lib/old-name.sh '# h'; fx_pr 1
fx_main; fx_mv scripts/lib/old-name.sh scripts/lib/new-name.sh; fx_push_main "main renames"
hx classify 1 "$H"
check "(f) class INTERACTION" "$(kv class)" INTERACTION
contains "(f) X1 through the old name" "$(kv edges)" "X1:"

echo "== (g) conflict =="
fx_new; fx_seal
fx_co pr1; printf 'echo h\n' > "$SEED/scripts/x/other.sh"; fx_pr 1
fx_main; printf 'echo m\n' > "$SEED/scripts/x/other.sh"; fx_push_main "main edits other.sh"
hx classify 1 "$H"
check "(g) class CONFLICT" "$(kv class)" CONFLICT
check "(g) exit 5" "$RC" 5

echo "== (h) stale anchor =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/ci/run-shell-tests.sh '# wiring change'; fx_push_main_stale "main edits the runner"
hx classify 1 "$H"
check "(h) UNKNOWN" "$(kv class)" UNKNOWN
check "(h) reason" "$(kv reason)" anchor-stale
check "(h) exit 2" "$RC" 2
git -C "$ANCHOR" pull -q --ff-only
hx classify 1 "$H"
check "(h) classifies after the anchor is updated" "$(kv class)" DISJOINT

echo "== (i) classifier over the ceiling =="
fx_new
printf '#!/usr/bin/env bash\ncase "${1:-}" in --lister-id) echo stub; exit 0 ;; --direct-match) sleep 5; exit 0 ;; esac\nexit 0\n' > "$SEED/scripts/cr/impacted-suites.sh"
fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
INTERACTION_CLASSIFY_TIMEOUT=1 hx classify 1 "$H"
check "(i) UNKNOWN" "$(kv class)" UNKNOWN
check "(i) ceiling" "$(kv reason)" ceiling
check "(i) exit 2, retry" "$RC" 2

echo "== (j) fails at T and at H: env =="
fx_new; fx_suite scripts/x/test-env.sh - 1; fx_seal
fx_co pr1; fx_append scripts/x/test-env.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-env.sh; fx_push_main "main edits test-env"
hx prove 1 "$H"
check "(j) env, not fail" "$(sv scripts/x/test-env.sh status)" env
check "(j) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env
check "(j) exit 4" "$RC" 4

echo "== (k) passes at H, fails at B and T: env =="
fx_new; fx_put scripts/x/test-k.sh $'#!/usr/bin/env bash\necho a\necho b\necho c\necho d\necho e\necho f\necho g\n'; fx_seal
fx_co pr1; fx_append scripts/x/test-k.sh '# h tail'; fx_pr 1
fx_main; { sed -n 1p "$SEED/scripts/x/test-k.sh"; echo 'exit 1'; sed -n '2,$p' "$SEED/scripts/x/test-k.sh"; } > "$SEED/scripts/x/test-k.sh.new" && cat "$SEED/scripts/x/test-k.sh.new" > "$SEED/scripts/x/test-k.sh"; rm -f "$SEED/scripts/x/test-k.sh.new"; fx_push_main "main breaks test-k"
hx prove 1 "$H"
check "(k) env" "$(sv scripts/x/test-k.sh status)" env
check "(k) head passed" "$(sv scripts/x/test-k.sh ctl_head)" pass
check "(k) base failed" "$(sv scripts/x/test-k.sh ctl_base)" fail
check "(k) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env

echo "== (l)(n) runner refusals are retry, never env =="
witness_pair
STUB_RC_TPRIME=5 hx prove 1 "$H"
check "(l) T runner-rc-5 refused" "$(sv scripts/hooks/test-inv.sh status)" refused
check "(l) BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
check "(l) exit 2" "$RC" 2
for n in 2 5; do
  STUB_RC_HEAD=$n hx prove 1 "$H"
  check "(n) head control rc $n refused" "$(sv scripts/hooks/test-inv.sh ctl_head)" refused
  check "(n) rc $n BLOCKED retry not env" "$(kv result):$(kv kind)" BLOCKED:retry
done
STUB_HANG_HEAD=1 INTERACTION_TEST_CANARY_TIMEOUT=3 hx prove 1 "$H"
check "(n) canary timeout in the control is unrun" "$(sv scripts/hooks/test-inv.sh ctl_head)" unrun
check "(n) canary timeout BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry

echo "== (m) duration eligibility =="
fx_new; fx_suite scripts/x/test-fresh.sh; fx_seal
fx_co pr1; fx_append scripts/x/test-fresh.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-fresh.sh; fx_push_main "main edits test-fresh"
hx prove 1 "$H"
check "(m) no duration row: eligible and PASS" "$(kv result)" PASS
check "(m) exit 0" "$RC" 0
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-slow.sh '# h'; fx_pr 1
fx_main; fx_ins scripts/x/test-slow.sh '^#!' '# m'; fx_push_main "main edits test-slow"
hx classify 1 "$H"
contains "(m) a 45 s row is not provable" "$(kv floor_provable)" "no:"

echo "== (o)(o2)(o3) PR edits the runner set: structural, nothing runs =="
for f in scripts/ci/run-shell-tests.sh scripts/ci/home-canary.sh scripts/lib/portable-timeout.sh; do
  fx_new; fx_seal
  fx_co pr1; printf 'echo ran >> "$STUB_STATE/sentinel"\n' >> "$SEED/$f"; inv_h; fx_pr 1
  fx_main; inv_m; fx_push_main "main edits test-inv"
  rm -f "$STUB_STATE/sentinel"
  hx prove 1 "$H"
  check "($f) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
  contains "($f) reason names the path" "$(kv reason)" "runner-set-changed:$f"
  [ ! -e "$STUB_STATE/sentinel" ] && echo "ok - ($f) the PR copy never ran" || { echo "FAIL - ($f) sentinel written"; fails=$((fails+1)); }
  check "($f) exit 4" "$RC" 4
done

echo "== (p) JS floor suite: structural =="
fx_new; fx_suite scripts/js/a.test.mjs; fx_seal
fx_co pr1; fx_append scripts/js/a.test.mjs '// h'; fx_pr 1
fx_main; mid_m scripts/js/a.test.mjs; fx_push_main "main edits a.test.mjs"
hx prove 1 "$H"
check "(p) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
contains "(p) reason" "$(kv reason)" floor-not-provable

echo "== (q) suite added by the PR only =="
fx_new; fx_put scripts/lib/shared-lib.sh $'V=v1\n'; fx_seal
fx_co pr1; fx_put scripts/x/test-new.sh $'#!/usr/bin/env bash\nbash scripts/lib/shared-lib.sh\ngrep -q "^V=v1" scripts/lib/shared-lib.sh\n'; fx_pr 1
fx_main; fx_put scripts/lib/shared-lib.sh $'V=v2\n'; fx_push_main "main bumps shared-lib"
hx prove 1 "$H"
check "(q) fail" "$(sv scripts/x/test-new.sh status)" fail
check "(q) absent on base: ctl_base=-" "$(sv scripts/x/test-new.sh ctl_base)" -
check "(q) result FAIL" "$(kv result)" FAIL

echo "== (r) exclusions silence X3 =="
fx_new; printf 'scripts/lint/test-scan.sh\tper-file scanner\n' >> "$SEED/scripts/ci/interaction-x3-exclusions.txt"; fx_seal
before=$(cat "$SEED/scripts/ci/tree-invariant-suites.txt")
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "(r) DISJOINT" "$(kv class)" DISJOINT
check "(r) registry untouched" "$(cat "$SEED/scripts/ci/tree-invariant-suites.txt")" "$before"

echo "== (s) canary-only failure: structural =="
fx_new; fx_suite scripts/x/test-leak.sh show 0 'cat "$HOME/.env"'; fx_seal
fx_co pr1; fx_append scripts/x/test-leak.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-leak.sh; fx_push_main "main edits test-leak"
hx prove 1 "$H"
check "(s) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
contains "(s) canary reason" "$(kv reason)" "canary:"

echo "== (s2) a removed bait file is named as gone =="
fx_new; fx_suite scripts/x/test-leak.sh show 0 'rm -f "$HOME/.env"'; fx_seal
fx_co pr1; fx_append scripts/x/test-leak.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-leak.sh; fx_push_main "main edits test-leak"
hx prove 1 "$H"
check "(s2) removed bait reason" "$(kv reason)" "canary:env-gone"

mk_stub_pair() {
  fx_new; fx_suite scripts/x/test-st.sh "$1"; fx_seal
  fx_co pr1; fx_append scripts/x/test-st.sh '# h'; fx_pr 1
  fx_main; mid_m scripts/x/test-st.sh; fx_push_main "main edits test-st"
}

echo "== (t) cap hit on both attempts, no FAIL row =="
mk_stub_pair cap-alert
hx prove 1 "$H"
check "(t) timeout" "$(sv scripts/x/test-st.sh status)" timeout
check "(t) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
mk_stub_pair no-retry
hx prove 1 "$H"
check "(t) NO-RETRY cap line is timeout" "$(sv scripts/x/test-st.sh status)" timeout

echo "== (u) skip-only pass in the bare scratch: env =="
mk_stub_pair skip-pass
hx prove 1 "$H"
check "(u) env" "$(sv scripts/x/test-st.sh status)" env
check "(u) BLOCKED env" "$(kv result):$(kv kind)" BLOCKED:env
STUB_NOSKIPFILE_TPRIME=1 hx prove 1 "$H"
check "(u) older runner, skipped=1 fallback" "$(sv scripts/x/test-st.sh status)" env

echo "== (v)(z) flaky then timeout; a clean re-run passes =="
mk_stub_pair flake
hx prove 1 "$H"
check "(v) flaky" "$(sv scripts/x/test-st.sh status)" flaky
check "(v) BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
hx prove 1 "$H"
check "(v) second flaky escalates to timeout" "$(sv scripts/x/test-st.sh status)" timeout
check "(v) BLOCKED structural" "$(kv result):$(kv kind)" BLOCKED:structural
mk_stub_pair flake-cap
hx prove 1 "$H"
check "(v) a first try over its cap is flaky too" "$(sv scripts/x/test-st.sh status)" flaky
mk_stub_pair flake-once
hx prove 1 "$H"
check "(z) first run flaky" "$(sv scripts/x/test-st.sh status)" flaky
hx prove 1 "$H"
check "(z) clean re-run PASS" "$(kv result)" PASS
logs=$(find "$HANDOVER_DIR/.locks/interaction/logs/1.$H.$B" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d " ")
check "(z) a fresh log directory per run" "$logs" 2

echo "== (w) manifest skip: env =="
mk_stub_pair manifest-skip
hx prove 1 "$H"
check "(w) env" "$(sv scripts/x/test-st.sh status)" env

echo "== (x) anchor refs and objects unchanged =="
witness_pair
refs_before=$(git -C "$ANCHOR" for-each-ref); objs_before=$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')
hx classify 1 "$H"; hx prove 1 "$H"
check "(x) refs identical" "$(git -C "$ANCHOR" for-each-ref)" "$refs_before"
check "(x) object counts identical" "$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')" "$objs_before"

echo "== (y) runner and canary return codes map to refused =="
witness_pair
for n in 3 4 6 75 96 125 143; do
  STUB_RC_TPRIME=$n hx prove 1 "$H"
  check "(y) rc $n refused" "$(sv scripts/hooks/test-inv.sh status)" refused
  contains "(y) rc $n reason" "$(kv reason)" "runner-rc-$n"
  check "(y) rc $n BLOCKED retry" "$(kv result):$(kv kind)" BLOCKED:retry
done

echo "== (aa) a control-confirmed fail outranks an env suite =="
fx_new; fx_suite scripts/x/test-env2.sh - 1; fx_seal
fx_co pr1; inv_h; fx_append scripts/x/test-env2.sh '# h'; fx_pr 1
fx_main; inv_m; mid_m scripts/x/test-env2.sh; fx_push_main "main"
hx prove 1 "$H"
check "(aa) inv fail" "$(sv scripts/hooks/test-inv.sh status)" fail
check "(aa) env2 env" "$(sv scripts/x/test-env2.sh status)" env
check "(aa) FAIL outranks BLOCKED" "$(kv result)" FAIL
check "(aa) exit 1" "$RC" 1

echo "== (ab-prove) fix PR while main is red on the floor suite: env =="
fx_new; fx_suite scripts/x/test-fix.sh - 0 'grep -q good scripts/cfg/state.txt'; fx_seal
fx_co pr1; fx_append scripts/x/test-fix.sh '# fix'; fx_pr 1
fx_main; printf 'bad\n' > "$SEED/scripts/cfg/state.txt"; mid_m scripts/x/test-fix.sh; fx_push_main "main goes red"
hx prove 1 "$H"
check "(ab-prove) B control fails" "$(sv scripts/x/test-fix.sh ctl_base)" fail
check "(ab-prove) status env, not fail" "$(sv scripts/x/test-fix.sh status)" env

echo "== (ac) the floor is machine-computed; a judge can only add =="
fx_new
cat >> "$SEED/scripts/lib/go-gate.sh" <<'OVR'
go_trust_verdict() { return 0; }
go_verdict_scope() { printf 'u/b'; }
OVR
fx_suite scripts/x/test-extra.sh
fx_seal
fx_co pr1; inv_h; fx_pr 1
fx_main; inv_m; fx_push_main "main adds b"
hx classify 1 "$H"
lacks "(ac) a plain classify has no F5 suite" "$(kv floor)" test-extra
mkdir -p "$HANDOVER_DIR/u/b/verdicts/q1"
printf '## Verdict\n\n**GO** for head `%s`\n\npr: 1\n\ninteraction-drop: scripts/hooks/test-inv.sh\ninteraction-add: scripts/x/test-extra.sh\n' "$H" > "$HANDOVER_DIR/u/b/verdicts/q1/v.md"
hx classify 1 "$H" --judge q1
contains "(ac) interaction-add widens" "$(kv floor)" scripts/x/test-extra.sh
contains "(ac) a drop line removes nothing" "$(kv floor)" scripts/hooks/test-inv.sh
hx prove 1 "$H"
check "(ac) plain prove records judge_qid -" "$(grep -c '^judge_qid=-$' "$(recpath 1 "$H" "$B")")" 1
hx status 1 "$H" --judge q1
check "(ac) a record for another judge_qid is ignored as missing" "$RC" 1

echo "== (ae) X2 sources are code only; F2 is caller-side =="
fx_new; fx_seal
fx_co pr1; fx_put docs/note.md 'see scripts/y/b.sh for the flow
'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx classify 1 "$H"
check "(ae) a doc that names a changed script is not an X2 edge" "$(kv class):$(kv edges)" "DISJOINT:X1:0,X2:0,X3:0"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/tool.sh '. scripts/lib/helper-lib.sh'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
check "(ae) a changed script that sources a changed lib is X2" "$(kv class)" INTERACTION
contains "(ae) the floor holds the suite that exercises the source script" "$(kv floor)" scripts/x/test-tool.sh
lacks "(ae) the floor does not hold every suite that names the hub target" "$(kv floor)" scripts/x/test-caller.sh

echo "== (af) a floor over budget is not run and falls back to a merge of main =="
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1; H1=$H
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"; B1=$B
fx_push_main "squash one (#1)"
hx classify 1 "$H1"
check "(af) the class is still INTERACTION" "$(kv class)" INTERACTION
check "(af) the floor holds 11 suites" "$(kv floor | tr ',' '\n' | grep -c .)" 11
hx prove 1 "$H1"
check "(af) prove exits 4" "$RC" 4
check "(af) result BLOCKED" "$(kv result)" BLOCKED
check "(af) kind budget" "$(kv kind)" budget
check "(af) no suite ran" "$(sv scripts/x/test-hub1.sh status)" unrun
hx status 1 "$H1"
check "(af) status refuses" "$RC" 1
contains "(af) status names the fallback" "$OUT" "blocked-budget"
contains "(af) status gives advice, not a merge of main" "$OUT" "NEXT: advice only: a green PR merges as it is"
lacks "(af) status asks for no merge of main" "$OUT" "merge main into the branch"
hx replay --witness none --recall off
contains "(af) replay counts the budget fallback" "$OUT" "interaction=1 budget_fallback=1"
contains "(af) replay T2 counts it as a rebase" "$OUT" "T2 no-rebase share 0/1 = 0.0%"
TSV=$(ls "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv)
check "(af) the row is BLOCKED budget" "$(awk -F'\t' '$1 == 1 { print $8 ":" $9 }' "$TSV")" "BLOCKED:budget"
fx_new
for n in 1 2 3; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; fx_append scripts/ci/suite-durations.tsv "scripts/x/test-hub$n.sh	50"; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"
check "(af) three suites at 50s are over the 120s estimate" "$(kv kind)" budget
fx_new
for n in 1 2 3; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; fx_append scripts/ci/suite-durations.tsv "scripts/x/test-hub$n.sh	30"; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"
check "(af) three suites at 30s are within budget and run" "$(kv result)" PASS
PSHA=$( { sha256sum "$(recpath 1 "$H" "$B")" 2>/dev/null || shasum -a 256 "$(recpath 1 "$H" "$B")"; } | cut -d' ' -f1)
hx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "(af) a proof at the unchanged base is accepted" "$RC" 0
hx status 1 "$H" --b0 "$B" --proof "proof:0000"
check "(af) a proof with the wrong hash is refused" "$RC" 1

echo "== (ag) an option with no value refuses instead of looping =="
hx status 1 "$H1" --b0
check "(ag) status --b0 with no value exits 2" "$RC" 2
hx classify 1 "$H1" --since
check "(ag) classify --since with no value exits 2" "$RC" 2
hx replay --limit
check "(ag) replay --limit with no value exits 2" "$RC" 2

echo "== (ad) replay: window pairs, witness, thresholds and recall =="
fx_new; fx_seal
fx_co pr1; inv_h; fx_pr 1; H1=$H
fx_co pr3; fx_append scripts/x/other.sh '# h3'; fx_pr 3
fx_main; inv_m; fx_push_main "main adds b"; B1=$B
fx_push_main "squash one (#1)"; P1=$B
fx_append scripts/y/b.sh '# b3'; fx_push_main "main edits b.sh"; B3=$B
fx_push_main "squash three (#3)"; P3=$B
fx_co pr2 main; fx_append scripts/x/other.sh '# h2'; fx_pr 2
fx_main; fx_push_main "squash two (#2)"
mkdir -p "$TOP/ghbin"
cat > "$TOP/ghbin/gh" <<'GHSTUB'
#!/usr/bin/env bash
case " $* " in
  *" run list "*) cat "$GH_RUNS" ;;
  *" pr checks "*) printf '0\n' ;;
  *" run view "*) printf 'scripts/hooks/test-inv.sh\n' ;;
esac
GHSTUB
chmod +x "$TOP/ghbin/gh"
printf '%s\tfailure\t2\t11\n%s\tsuccess\t1\t10\n%s\tfailure\t2\t13\n%s\tsuccess\t1\t12\n' "$P1" "$B1" "$P3" "$B3" > "$TOP/runs.tsv"
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
rm -f "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv
GH_RUNS="$TOP/runs.tsv" PATH="$TOP/ghbin:$PATH" hx replay --witness "$H1" "$B3" "$B1" scripts/hooks/test-inv.sh
[ "$RC" -eq 1 ] || printf '%s\n' "$ERR"
check "(ad) a miss on a threshold exits 1" "$RC" 1
contains "(ad) two pairs replayed, the up-to-date PR skipped" "$OUT" "pairs N=2 N_def=2 interaction=1 budget_fallback=0"
contains "(ad) witness passes" "$OUT" "T1 witness PASS"
contains "(ad) threshold 2 passes with no rebase on both" "$OUT" "T2 no-rebase share 2/2 = 100.0%"
contains "(ad) threshold 6 reports the classifier" "$OUT" "T6 classifier"
contains "(ad) recall names the missed pr" "$OUT" "T7 miss pr=3 class=DISJOINT failed-jobs=scripts/hooks/test-inv.sh"
contains "(ad) recall counts the hit" "$OUT" "T7 recall MISS (1/2 interaction reds classified INTERACTION)"
contains "(ad) the verdict line" "$OUT" "REPLAY MISS"
TSV=$(ls "$HANDOVER_DIR"/.locks/interaction/replay-*.tsv)
check "(ad) the tsv has a header and two rows" "$(wc -l < "$TSV" | tr -d ' ')" 3
check "(ad) pr 1 is INTERACTION and control-confirmed FAIL" "$(awk -F'\t' '$1 == 1 { print $4 ":" $8 }' "$TSV")" "INTERACTION:FAIL"
check "(ad) pr 3 is DISJOINT with no floor result" "$(awk -F'\t' '$1 == 3 { print $4 ":" $8 }' "$TSV")" "DISJOINT:-"
check "(ad) the up-to-date pr 2 has no row" "$(awk -F'\t' '$1 == 2' "$TSV" | wc -l | tr -d ' ')" 0
check "(ad) replay leaves the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "(ad) replay leaves the anchor object store unchanged" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"
HIMMEL_CONSOLE_LEG=1 hx replay --witness none --recall off
check "(ad) a console leg cannot replay" "$RC" 3

# shellcheck source=fixtures/interaction-suite-ci-fixture.sh
# shellcheck disable=SC1091
. "$HERE/fixtures/interaction-suite-ci-fixture.sh"

echo "== CB1 the CI base is the diff base =="
ci_fx
cx classify 1 "$H"
check "CB1 b0 is B_ci" "$(kv b0)" "$BCI"
check "CB1 b0_source" "$(kv b0_source)" ci
check "CB1 ci_run" "$(kv ci_run)" 5001.1
check "CB1 class" "$(kv class)" DISJOINT
check "CB1 disposition" "$(kv disposition)" unrelated
check "CB1 ci_base" "$(kv ci_base)" "$BCI"
cx classify 1 "$H" --since merge-base
check "CB23 --since merge-base class" "$(kv class)" INTERACTION
check "CB23 --since merge-base b0" "$(kv b0)" "$A0"
contains "CB23 --since merge-base floor" "$(kv floor)" scripts/hooks/test-inv.sh
cx classify 1 "$H" --since "$A0"
check "CB23 --since sha source" "$(kv b0_source)" explicit
check "CB23 --since sha class" "$(kv class)" INTERACTION
contains "CB23 --since sha edges" "$(kv edges)" "X1:"

echo "== CB2-CB5 enumeration outcomes =="
ci_fx; jruns 1 "$(jrun 5001 completed failure)" | gput "$(runs_path 1)"; ckb CB2 unresolved:newest-run-not-green
check "CB2 disposition" "$(kv disposition)" needs-proof
ci_fx; gput_run 5002 9101 "$BCI"; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB3 newer green run" "$(kv ci_run)" 5002.1; check "CB3 b0" "$(kv b0)" "$BCI"
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed failure 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"; ckb CB4 unresolved:newest-run-not-green
ci_fx; jruns 1 "$(jrun 5001 completed success 2026-12-07T10:00:00Z "$CREATED" .github/workflows/other.yml)" | gput "$(runs_path 1)"; ckb "CB5 path" unresolved:no-completed-run
ci_fx; jruns 1 "$(jrun 5001 | sed 's/"event":"pull_request"/"event":"push"/')" | gput "$(runs_path 1)"; ckb "CB5 event" unresolved:no-completed-run
ci_fx; jruns 1 "$(jrun 5001 | sed 's#"full_name":"o/n"#"full_name":"x/y"#')" | gput "$(runs_path 1)"; ckb "CB5 repo" unresolved:no-completed-run

echo "== CB6 jobs =="
ci_fx; okjobs | sed 's/"name":"plan","status":"completed","conclusion":"success"/"name":"plan","status":"completed","conclusion":"failure"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 failed" unresolved:plan-not-success
ci_fx; okjobs | sed 's/"name":"plan","status":"completed","conclusion":"success"/"name":"plan","status":"completed","conclusion":"skipped"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 skipped" unresolved:plan-not-success
ci_fx; okjobs | sed 's/"plan"/"other"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 none" unresolved:no-plan-job
ci_fx; okjobs | sed 's/"lint"/"plan"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 two" unresolved:ambiguous-plan-job
ci_fx; okjobs | sed 's/"total_count":2/"total_count":3/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 count" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/9002/9001/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 repeated id" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint"/"nom":"lint"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 no name" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"id":9002/"id":"x"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 id type" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint","status":"completed","conclusion":"success"/"name":"lint","status":"completed","conclusion":"ok"/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 conclusion set" unresolved:inconsistent-jobs
ci_fx; okjobs | sed 's/"name":"lint","status":"completed","conclusion":"success"/"name":"lint","status":"completed","conclusion":null/' | gput "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"; ckb "CB6 null completed" unresolved:inconsistent-jobs

echo "== CB7 checkout record =="
LOGP="repos/o/n/actions/jobs/9001/logs"
ci_fx; sed 's/\[new ref\]/[new tag]/' "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 no record" unresolved:no-checkout-record
ci_fx
{ sed -n 1,9p "$TOP/log.5001"; sed -n '1,9p' "$TOP/log.5001" | sed 1d; sed -n '10,$p' "$TOP/log.5001"; } | gput "$LOGP"; ckb "CB7 ambiguous" unresolved:ambiguous-checkout-record
ci_fx; gdel "$LOGP"; ckb "CB7 failed read" unresolved:log-unavailable
ci_fx; : | gput "$LOGP"; ckb "CB7 empty body" unresolved:log-unavailable
ci_fx; sed "s/^[^ ]* //; s/ \{1,\}/$(printf '\t')/" "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 tab columns" unresolved:no-checkout-record
ci_fx; sed '/^[^ ]* ##\[group\]Run actions\/checkout@/s/actions\/checkout@[0-9a-f]*/git fetch/' "$TOP/log.5001" | gput "$LOGP"; ckb "CB7 later step" unresolved:no-checkout-record
ci_fx; { grep -v 'new ref\]\|HEAD is now at' "$TOP/log.5001"; grep 'new ref\]\|HEAD is now at' "$TOP/log.5001"; } | gput "$LOGP"; ckb "CB7 after cleanup" unresolved:no-checkout-record
ci_fx; sed 's/\[new ref\] /[new ref]     /; s/ Merge / Merge   /' "$TOP/log.5001" | gput "$LOGP"
cx classify 1 "$H"; check "CB7 runs of blanks resolve" "$(kv ci_base)" "$BCI"

echo "== CB8 CB9 CB10 provenance =="
ci_fx; sed 's#pull/1/merge#pull/2/merge#' "$TOP/log.5001" | gput "$LOGP"; ckb CB8-pr unresolved:pr-mismatch
ci_fx; sed "s/Merge $H/Merge $(printf '%040d' 7)/" "$TOP/log.5001" | gput "$LOGP"; ckb CB8-head unresolved:head-mismatch
ci_fx; printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$M1" "$T1" "$H" "$BCI" | gput "repos/o/n/git/commits/$M1"; ckb CB9-parents unresolved:merge-object-mismatch
ci_fx; printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$M1" "$(printf '%040d' 5)" "$BCI" "$H" | gput "repos/o/n/git/commits/$M1"; ckb CB9-tree unresolved:tree-mismatch
ci_fx; gdel "repos/o/n/git/commits/$M1"; ckb CB9-unavailable unresolved:merge-object-unavailable
ci_fx
G checkout -q -B side "$A0"; fx_append scripts/x/other.sh '# side'; fx_commit side; SIDE=$(G rev-parse HEAD); G push -q origin side; git -C "$ANCHOR" fetch -q origin
gput_run 5001 9001 "$SIDE"; ckb CB10-not-ancestor unresolved:not-ancestor
ci_fx
G checkout -q -B side2 "$A0"; fx_append scripts/x/other.sh '# side2'; fx_commit side2; SIDE2=$(G rev-parse HEAD); G push -q origin side2
G checkout -q main; G merge -q --no-ff -m "merge side2" "$SIDE2"; G push -q origin HEAD:main; B=$(G rev-parse HEAD); git -C "$ANCHOR" pull -q --ff-only
gput_run 5001 9001 "$SIDE2"; ckb CB10-not-first-parent unresolved:not-first-parent
ci_fx; jruns 1 "$(jrun 5001 completed success 2026-12-07T10:00:00Z "$(iso $(( $(date +%s) - 7200 )))")" | gput "$(runs_path 1)"; ckb CB10-claim-after-run unresolved:claim-after-run

echo "== CB11 the resolver is bounded =="
ci_fx; : > "$GHD/sleep"
cx classify 1 "$H"
check "CB11 timeout" "$(kv ci_base)" unresolved:timeout
[ "$(kv ci_base_secs)" -le 11 ] && echo "ok - CB11 ci_base_secs at most 11" || { echo "FAIL - CB11 ci_base_secs $(kv ci_base_secs)"; fails=$((fails+1)); }
check "CB11 class still printed" "$(kv class)" INTERACTION

echo "== CB12 cache =="
CACHE="$HANDOVER_DIR/.locks/interaction/ci-base"
ci_fx; cx classify 1 "$H"
[ "$(find "$CACHE" -type f | wc -l | tr -d ' ')" = 1 ] && echo "ok - CB12 cache written" || { echo "FAIL - CB12 cache not written"; fails=$((fails+1)); }
gdel "repos/o/n/git/commits/$M1"; gdel "$LOGP"; gdel "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"
cx classify 1 "$H"; check "CB12a cache serves a failing log, commit and jobs" "$(kv ci_base)" "$BCI"
gdel "$(runs_path 1)"; ckb CB12b unresolved:gh-failed
jruns 1 "$(jrun 5001 | sed 's/"head_sha":"[0-9a-f]*"/"head_sha":"abc"/')" | gput "$(runs_path 1)"; ckb CB12f unresolved:inconsistent-enumeration
ci_fx; cx classify 1 "$H"; gput_run 5002 9101 "$BCI"; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB12c newer run" "$(kv ci_run)" 5002.1
[ -f "$CACHE/1.$H.5002.1" ] && echo "ok - CB12c wrote its own entry" || { echo "FAIL - CB12c no entry"; fails=$((fails+1)); }
ci_fx; cx classify 1 "$H"; sed -i.bak 's/^ci_base=.*/ci_base=0000000000000000000000000000000000000001/' "$CACHE/1.$H.5001.1"; rm -f "$CACHE/1.$H.5001.1.bak"; : > "$GHD/calls"
cx classify 1 "$H"; check "CB12e a corrupt entry is ignored" "$(kv ci_base)" "$BCI"
contains "CB12e the API path ran" "$(cat "$GHD/calls")" "attempts/1/jobs"
ci_fx; G checkout -q -B side3 "$A0"; fx_append scripts/x/other.sh '# side3'; fx_commit side3; SIDE3=$(G rev-parse HEAD); G push -q origin side3
G checkout -q main; G merge -q --no-ff -m "merge side3" "$SIDE3"; G push -q origin HEAD:main; git -C "$ANCHOR" pull -q --ff-only
gput_run 5001 9001 "$SIDE3"; cx classify 1 "$H"
gdel "repos/o/n/git/commits/$CIM"; gdel "$LOGP"; gdel "repos/o/n/actions/runs/5001/attempts/1/jobs?per_page=100"
ckb CB12d unresolved:not-first-parent

echo "== CB26 enumeration =="
fill() { jq -n --argjson from "$1" --argjson to "$2" --arg c "$CREATED" '[range($from; $to) | {id: ., run_attempt: 1, path: ".github/workflows/other.yml", head_sha: ("a" * 40), event: "pull_request", status: "completed", conclusion: "success", created_at: $c, updated_at: "2026-12-07T09:00:00Z", repository: {full_name: "o/n"}}]'; }
big_fx() {
  ci_fx
  local real; real=$(jrun 5001 completed success 2026-12-07T10:00:00Z)
  { printf '{"total_count":150,"workflow_runs":'; fill 1 101; printf '}'; } | gput "$(runs_path 1)"
  { printf '{"total_count":150,"workflow_runs":'; { fill 101 150 | jq -c '.[]'; printf '%s\n' "$real"; } | jq -s -c '.'; printf '}'; } | gput "$(runs_path 2)"
}
big_fx; cx classify 1 "$H"
check "CB26 150 runs, newest on page 2" "$(kv b0)" "$BCI"; check "CB26 source" "$(kv b0_source)" ci; check "CB26 run" "$(kv ci_run)" 5001.1
big_fx; gmut "$(runs_path 2)" '.workflow_runs |= .[0:20]'; ckb "CB26 short page 2" unresolved:inconsistent-enumeration
big_fx; gmut "$(runs_path 2)" --slurpfile p1 "$(gfile "$(runs_path 1)")" '.workflow_runs |= ($p1[0].workflow_runs[0:10] + .[10:])'; ckb "CB26 repeated ids" unresolved:inconsistent-enumeration
big_fx; gmut "$(runs_path 2)" '.total_count = 151'; ckb "CB26 other total_count" unresolved:inconsistent-enumeration
for mut in 'del(.updated_at)' '.updated_at="2026-12-07 10:00"' '.head_sha=(.head_sha[0:39])' '.head_sha=(.head_sha|ascii_upcase)' '.run_attempt=0' '.run_attempt="1"' '.status="done"' '.conclusion="ok"' '.conclusion=null' 'del(.repository)' '.repository.full_name="himmel"' '.event=null'; do
  big_fx; gmut "$(runs_path 1)" ".workflow_runs[0] |= ($mut)"; ckb "CB26 [$mut]" unresolved:inconsistent-enumeration
done
big_fx; gmut "$(runs_path 1)" '.total_count = 301'; ckb "CB26 301" unresolved:too-many-runs
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T10:00:00Z)" | gput "$(runs_path 1)"; ckb "CB26 tie" unresolved:ambiguous-newest-run
ci_fx; jruns 2 "$(jrun 5001)" "$(jrun 5002 in_progress null 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"; ckb "CB26 in progress" unresolved:run-in-progress

echo "== CB13 v3 proofs =="
inv_helper() { fx_append scripts/x/test-caller.sh '# h'; inv_h; }
ci_fx inv_helper inv_m b_helperlib
cx classify 1 "$H"
check "CB13 CI floor is the caller only" "$(kv floor)" scripts/x/test-caller.sh
cx prove 1 "$H"
check "CB13a prove PASS" "$(kv result)" PASS
REC="$(recpath 1 "$H" "$B")"
contains "CB13a v3 schema" "$(cat "$REC")" "schema=himmel-interaction-proof-v3"
contains "CB13a record b0" "$(cat "$REC")" "b0=$BCI"
contains "CB13a record b0_source" "$(cat "$REC")" "b0_source=ci"
cx status 1 "$H"
check "CB13a status exit" "$RC" 0
contains "CB13a compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
contains "CB13a proof sha printed" "$OUT" "proof=$PSHA"
rec_rewrite() { local f="$1" body mac; shift; body=$(sed '/^mac=/d' "$f" | sed "$@"); mac=$(go_msg_mac himmel-interaction-v1 "$body"); printf '%s\nmac=%s\n' "$body" "$mac" > "$f"; }
cp "$REC" "$TOP/rec.keep"
rec_rewrite "$REC" "s/^b0=.*/b0=$A0/"
cx status 1 "$H"; check "CB13b another b0 is needs-proof" "$RC" 1; contains "CB13b disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
cp "$TOP/rec.keep" "$REC"; rec_rewrite "$REC" 's/^schema=.*/schema=himmel-interaction-proof-v2/'
cx status 1 "$H"; check "CB13c a v2 record at live B needs a proof" "$RC" 1; contains "CB13c disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
cx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "CB13d explicit accepts a v2 record" "$RC" 0; contains "CB13d compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
cp "$TOP/rec.keep" "$REC"; PSHA=$( { sha256sum "$REC" 2>/dev/null || shasum -a 256 "$REC"; } | cut -d' ' -f1)
cx status 1 "$H" --b0 "$B" --proof "proof:$PSHA"
check "CB13d explicit accepts a v3 record proved at an older B0" "$RC" 0
cx status 1 "$H" --b0 "$B" --proof proof:0000
check "CB13d wrong hash exits 1" "$RC" 1; contains "CB13d proof-mismatch" "$OUT" "INTERACTION-DISPOSITION unproven:proof-mismatch"

echo "== CB16 carried proofs =="
cp "$TOP/rec.keep" "$REC"
fx_append scripts/y/b.sh '# unrelated'; fx_push_main "unrelated after proof"; B2=$B
cx status 1 "$H"
check "CB16a carried exit" "$RC" 0; contains "CB16a compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
contains "CB16a primary class" "$OUT" "base=$B2 class=INTERACTION"
mv "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')" "$TOP/p1.keep"
cx status 1 "$H"; check "CB16b B0 older than the record's b0" "$RC" 1; contains "CB16b needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
mv "$TOP/p1.keep" "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')"
cp "$REC" "$TOP/rec.pass"
rec_rewrite "$REC" 's/^floor=.*/floor=scripts\/x\/test-other-suite.sh/'
cx status 1 "$H"; check "CB16d a floor suite absent from the record" "$RC" 1; contains "CB16d needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
cp "$TOP/rec.pass" "$REC"
fx_append scripts/lib/helper-lib.sh 'X=1'; fx_push_main "interacting increment"
cx status 1 "$H"; check "CB16e an interacting increment" "$RC" 1; contains "CB16e needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"

echo "== CB16c a newer CI base still a descendant of the record's b0 =="
b_u1_e() { fx_append scripts/y/b.sh '# u1'; fx_commit u1; U1=$(G rev-parse HEAD); fx_append scripts/lib/helper-lib.sh 'W=1'; }
ci_fx inv_helper inv_m b_u1_e
cx prove 1 "$H"; check "CB16c prove" "$(kv result)" PASS
fx_append scripts/y/b.sh '# u2'; fx_push_main "unrelated u2"; B2=$B
gput_run 5002 9101 "$U1"
jruns 2 "$(jrun 5001)" "$(jrun 5002 completed success 2026-12-07T11:00:00Z)" | gput "$(runs_path 1)"
cx classify 1 "$H"; check "CB16c the newer run resolves U1" "$(kv b0)" "$U1"
cx status 1 "$H"
check "CB16c carried across a newer B_ci" "$RC" 0; contains "CB16c compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
contains "CB16c primary class" "$OUT" "base=$B2 class=INTERACTION"

echo "== CB14 CB15 CB17 dispositions =="
witness_pair
hx prove 1 "$H"
hx status 1 "$H"
check "CB14 exit 1" "$RC" 1; contains "CB14 material" "$OUT" "INTERACTION-DISPOSITION material"
witness_pair
hx status 1 "$H"
check "CB17 no record exit" "$RC" 1; contains "CB17 needs-proof" "$OUT" "INTERACTION-DISPOSITION needs-proof"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
hx status 1 "$H"
check "CB15 exit 0" "$RC" 0; contains "CB15 unrelated" "$OUT" "INTERACTION-DISPOSITION unrelated"
CB15N=0; for f in "$HANDOVER_DIR/.locks/interaction/1.$H"*; do [ -e "$f" ] && CB15N=$((CB15N+1)); done
check "CB15 no record written" "$CB15N" 0
fx_new; fx_seal
fx_co pr1; printf 'echo h\n' > "$SEED/scripts/x/other.sh"; fx_pr 1
fx_main; printf 'echo m\n' > "$SEED/scripts/x/other.sh"; fx_push_main "main edits other.sh"
hx status 1 "$H"
check "CB17 conflict exit" "$RC" 5; contains "CB17 conflict" "$OUT" "INTERACTION-DISPOSITION conflict"
fx_new; fx_suite scripts/x/test-env.sh - 1; fx_seal
fx_co pr1; fx_append scripts/x/test-env.sh '# h'; fx_pr 1
fx_main; mid_m scripts/x/test-env.sh; fx_push_main "main edits test-env"
hx prove 1 "$H"; hx status 1 "$H"
check "CB17 blocked env exit" "$RC" 1; contains "CB17 blocked-env" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-env"
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"; B1=$B
hx prove 1 "$H"; check "CB17 explicit fixture proves" "$(kv result)" PASS
PSHA=$( { sha256sum "$(recpath 1 "$H" "$B1")" 2>/dev/null || shasum -a 256 "$(recpath 1 "$H" "$B1")"; } | cut -d' ' -f1)
fx_append scripts/y/b.sh '# later'; fx_push_main "unrelated"
hx status 1 "$H" --b0 "$B1" --proof "proof:$PSHA"
check "CB17 matching explicit proof" "$RC" 0; contains "CB17 compatible" "$OUT" "INTERACTION-DISPOSITION compatible"
hx status 1 "$H" --b0 "$B1" --proof "proof:$(printf '%064d' 3)"
check "CB17 wrong explicit proof" "$RC" 1; contains "CB17 proof-mismatch" "$OUT" "INTERACTION-DISPOSITION unproven:proof-mismatch"

echo "== CB18 refusal dispositions =="
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/ci/run-shell-tests.sh '# wiring change'; fx_push_main_stale "main edits the runner"
hx status 1 "$H"
check "CB18 anchor-stale exit 2" "$RC" 2; contains "CB18 anchor-stale disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:anchor-stale"
fx_new
printf '#!/usr/bin/env bash\ncase "${1:-}" in --lister-id) echo stub; exit 0 ;; --direct-match) sleep 5; exit 0 ;; esac\nexit 0\n' > "$SEED/scripts/cr/impacted-suites.sh"
fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
INTERACTION_CLASSIFY_TIMEOUT=1 hx status 1 "$H"
check "CB18 ceiling exit 2" "$RC" 2; contains "CB18 ceiling disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:ceiling"
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11; do fx_put "scripts/x/test-hub$n.sh" '#!/usr/bin/env bash
bash scripts/lib/hub.sh
exit 0
'; done
fx_put scripts/lib/hub.sh 'a
b
c
d
e
f
'
fx_seal
fx_co pr1; fx_append scripts/lib/hub.sh '# h'; fx_pr 1
fx_main; mid_m scripts/lib/hub.sh; fx_push_main "main edits hub"
hx prove 1 "$H"; hx status 1 "$H"
check "CB18 budget exit 1" "$RC" 1; contains "CB18 budget disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-budget"

echo "== CB19 edge detail =="
witness_pair
hx classify 1 "$H"
contains "CB19 x1_paths" "$(kv x1_paths)" scripts/hooks/test-inv.sh
fx_new; fx_seal
fx_co pr1; fx_append scripts/x/test-caller.sh '# h edit'; fx_pr 1
fx_main; fx_append scripts/lib/helper-lib.sh 'W=1'; fx_push_main "main edits helper-lib"
hx classify 1 "$H"
contains "CB19 x2_pairs" "$(kv x2_pairs)" ">"
contains "CB19 x2_pairs names the caller" "$(kv x2_pairs)" scripts/x/test-caller.sh
fx_new; fx_seal
fx_co pr1; fx_append scripts/cfg/a.json '{"h":1}'; fx_pr 1
fx_main; fx_append scripts/cfg/b.json '{"b":1}'; fx_push_main "main edits b.json"
hx classify 1 "$H"
check "CB19 x3_suites" "$(kv x3_suites)" scripts/lint/test-scan.sh
fx_new
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_put "scripts/cfg/f$n.txt" 'a
b
c
d
e
f
'; done
fx_seal
fx_co pr1; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_append "scripts/cfg/f$n.txt" '# h'; done; fx_pr 1
fx_main; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do mid_m "scripts/cfg/f$n.txt"; done; fx_push_main "main edits twelve"
hx classify 1 "$H"
check "CB19 ten paths printed" "$(kv x1_paths | tr ',' '\n' | grep -c 'cfg/f')" 10
contains "CB19 the rest is counted" "$(kv x1_paths)" "+2"

echo "== CB20 a verdict never sets the disposition =="
fx_new
cat >> "$SEED/scripts/lib/go-gate.sh" <<'OVR'
go_trust_verdict() { return 0; }
go_verdict_scope() { printf 'u/b'; }
OVR
fx_suite scripts/x/test-extra.sh
fx_seal
fx_co pr1; inv_h; fx_pr 1
fx_main; inv_m; fx_push_main "main adds b"
mkdir -p "$HANDOVER_DIR/u/b/verdicts/q1"
printf '## Verdict\n\n**GO** for head `%s`\n\npr: 1\n\ndisposition: compatible\ninteraction-drop: scripts/hooks/test-inv.sh\ninteraction-add: scripts/x/test-extra.sh\n' "$H" > "$HANDOVER_DIR/u/b/verdicts/q1/v.md"
hx classify 1 "$H" --judge q1
check "CB20 disposition stays needs-proof" "$(kv disposition)" needs-proof
contains "CB20 machine suite kept" "$(kv floor)" scripts/hooks/test-inv.sh
contains "CB20 added suite" "$(kv floor)" scripts/x/test-extra.sh
hx status 1 "$H" --judge q1
check "CB20 status needs-proof" "$RC" 1; contains "CB20 status disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"

echo
[ "$fails" -eq 0 ] && { echo "OK: all cases passed"; exit 0; }
echo "FAIL: $fails case(s) failed"; exit 1
