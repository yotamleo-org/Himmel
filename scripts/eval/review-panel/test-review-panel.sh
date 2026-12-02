#!/usr/bin/env bash
# scripts/eval/review-panel/test-review-panel.sh - suite for the review-panel
# recall eval: fixture/key integrity, the seed-leak lint, the
# finding parser + matcher on canned critic outputs, the eval-runs row, and
# run.sh driven by a stub panel. No model call, no codex, no live ledger.
# shellcheck disable=SC2034,SC2153,SC2154  # state and helpers are shared through the sourced lib
set -u
# shellcheck source=test_review_panel_lib.sh
. "$(cd "$(dirname "$0")" && pwd)/test_review_panel_lib.sh"
export CRITICS_LOCAL_JSON="$TMP/no-overlay.json"
unset CRITICS_JSON CRITICS_BASE_JSON CRITIC_PARALLEL STUB_PAR_LOG

# --- fixture + key integrity ------------------------------------------------------
eq "fixtures: 24 frozen diffs" "$(find "$FIX" -name 'case-*.patch' | wc -l | tr -d ' ')" "24"
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" 2>&1); rc=$?
eq "lint: the synthetic set is clean" "$rc" "0"
# The corpus-shape rows count the synthetic case-* subset: real-* escapes (RL3) join beside it.
eq "key: 12 seeded and 12 clean synthetic cases" "$(python3 -c 'import json,sys; c=[v for k,v in json.load(open(sys.argv[1]))["cases"].items() if k.startswith("case-")]; print("%d seeded, %d clean" % (sum(v["kind"]=="seeded" for v in c), sum(v["kind"]=="clean" for v in c)))' "$KEY")" "12 seeded, 12 clean"
classes=$(python3 -c 'import json,sys; print(" ".join(sorted({d["class"] for k,v in json.load(open(sys.argv[1]))["cases"].items() if k.startswith("case-") for d in v["defects"]})))' "$KEY")
eq "key: every ticket class is seeded" "$classes" "fail-open logic quoting scope-creep test-cannot-fail toctou"

# --- the seed-leak lint refuses a fixture that names its own seed -----------------
mkdir -p "$TMP/leak/fixtures"
cp "$FIX"/case-*.patch "$TMP/leak/fixtures/"
canary=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["canary"])' "$KEY")
printf '+# %s\n' "$canary" >> "$TMP/leak/fixtures/case-01.patch"
out=$(python3 "$SCORE" lint --fixtures "$TMP/leak/fixtures" --key "$KEY" 2>&1); rc=$?
eq "lint: a fixture carrying the key canary is refused" "$rc" "1"
has "lint: names the leaking fixture" "$out" "case-01"
cp "$FIX/case-01.patch" "$TMP/leak/fixtures/case-01.patch"
printf '+# planted bug: off by one here\n' >> "$TMP/leak/fixtures/case-02.patch"
out=$(python3 "$SCORE" lint --fixtures "$TMP/leak/fixtures" --key "$KEY" 2>&1); rc=$?
eq "lint: a fixture carrying a seed hint word is refused" "$rc" "1"
cp "$FIX/case-02.patch" "$TMP/leak/fixtures/case-02.patch"
printf '+see review-panel/key/seeds.json\n' >> "$TMP/leak/fixtures/case-03.patch"
out=$(python3 "$SCORE" lint --fixtures "$TMP/leak/fixtures" --key "$KEY" 2>&1); rc=$?
eq "lint: a fixture naming the key path is refused" "$rc" "1"
cp "$FIX/case-03.patch" "$TMP/leak/fixtures/case-03.patch"
# A key line that is not an added line of its own diff is a broken key.
python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); c=[c for c,v in sorted(k["cases"].items()) if v["defects"]][0]; k["cases"][c]["defects"][0]["line"]=999; json.dump(k,open(sys.argv[2],"w"))' "$KEY" "$TMP/leak/badkey.json"
out=$(python3 "$SCORE" lint --fixtures "$TMP/leak/fixtures" --key "$TMP/leak/badkey.json" 2>&1); rc=$?
eq "lint: a seed line outside its diff's added lines is refused" "$rc" "1"

# --- delta cases: <id>.patch + <id>.delta.patch + a key entry with "delta": true ----
# RED at base: lint knows no delta case, so a key entry marked delta with no delta patch is accepted.
mkdir -p "$TMP/dl/fixtures"; cp "$FIX"/case-*.patch "$TMP/dl/fixtures/"
python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); k["cases"]["case-01"]["delta"]=True; json.dump(k,open(sys.argv[2],"w"))' "$KEY" "$TMP/dl/nodelta.json"
out=$(python3 "$SCORE" lint --fixtures "$TMP/dl/fixtures" --key "$TMP/dl/nodelta.json" 2>&1); rc=$?
eq "delta lint: a delta case with no delta patch is refused" "$rc" "1"
has "delta lint: names the missing delta patch" "$out" "case-01.delta.patch"
# The shipped delta cases (delta-*), joined to the synthetic set so the split rules see every class in both halves.
FIXD="$TMP/dl/shipped"; KEYD="$TMP/dl/shipped.json"
mkdir -p "$FIXD"; cp "$FIX"/case-*.patch "$FIX_ALL"/delta-*.patch "$FIXD/"
python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); k["cases"]={c: v for c, v in k["cases"].items() if c.startswith(("case-", "delta-"))}; json.dump(k, open(sys.argv[2], "w"))' "$KEY_ALL" "$KEYD"
out=$(python3 "$SCORE" lint --fixtures "$FIXD" --key "$KEYD" 2>&1); rc=$?
eq "delta corpus: the shipped delta cases lint with the synthetic set" "$rc:$out" "0:review-panel lint: 17 seeded, 17 clean, 0 problem(s)"
eq "delta corpus: 10 delta cases, each with a delta patch" \
  "$(python3 -c 'import json,os,sys; k=json.load(open(sys.argv[1]))["cases"]; d=sorted(c for c,v in k.items() if v.get("delta") is True); print(len(d), all(os.path.isfile(os.path.join(sys.argv[2], c + ".delta.patch")) for c in d))' "$KEY_ALL" "$FIX_ALL")" "10 True"
eq "delta corpus: 5 seeded and 5 clean, an open and a sealed half" \
  "$(python3 -c 'import json,sys
k=[v for v in json.load(open(sys.argv[1]))["cases"].values() if v.get("delta") is True]
print("seeded=%d clean=%d halves=%s" % (sum(v["kind"]=="seeded" for v in k), sum(v["kind"]=="clean" for v in k), "+".join(sorted({v["split"] for v in k}))))' "$KEY_ALL")" "seeded=5 clean=5 halves=open+sealed"
# Refusals: each mutation of a valid delta case breaks lint, and lint names it.
dl_lint() { python3 "$SCORE" lint --fixtures "$FIXD" --key "${1:-$KEYD}" 2>&1; }
cp "$FIXD/delta-01.delta.patch" "$FIXD/case-05.delta.patch"
out=$(dl_lint); rc=$?
eq "delta lint: a delta patch of a case the key does not mark delta is refused" "$rc" "1"
has "delta lint: names the orphan delta patch" "$out" "case-05.delta.patch"
rm -f "$FIXD/case-05.delta.patch"
python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); k["cases"]["delta-07"]["defects"][0]["line"]=1; json.dump(k,open(sys.argv[2],"w"))' "$KEYD" "$TMP/dl/line1.json"
out=$(dl_lint "$TMP/dl/line1.json"); rc=$?
eq "delta lint: a seed line that is not an added line of the delta is refused" "$rc" "1"
cp "$FIXD/delta-07.delta.patch" "$TMP/dl/d07.keep"
cp "$FIXD/delta-04.delta.patch" "$FIXD/delta-07.delta.patch"
out=$(dl_lint); rc=$?
eq "delta lint: a delta that does not apply on its round-1 diff is refused" "$rc" "1"
has "delta lint: says so" "$out" "does not apply on the round-1 diff"
cp "$TMP/dl/d07.keep" "$FIXD/delta-07.delta.patch"
# A patch naming a path outside its scratch tree is refused, and nothing is written there.
probe="review-panel-escape-probe.$$"; rm -f "${TMPDIR:-/tmp}/$probe"
cp "$FIXD/delta-07.patch" "$TMP/dl/r07.keep"
printf 'diff --git a/../../%s b/../../%s\nnew file mode 100644\n--- /dev/null\n+++ b/../../%s\n@@ -0,0 +1 @@\n+x\n' "$probe" "$probe" "$probe" >> "$FIXD/delta-07.patch"
out=$(dl_lint); rc=$?
eq "delta lint: a patch path that leaves the scratch tree is refused" "$rc" "1"
eq "delta lint: and nothing is written outside the tree" "$([ -e "${TMPDIR:-/tmp}/$probe" ] && echo written || echo none)" "none"
rm -f "${TMPDIR:-/tmp}/$probe"; cp "$TMP/dl/r07.keep" "$FIXD/delta-07.patch"
printf '+# planted bug: off by one here\n' >> "$FIXD/delta-07.delta.patch"
out=$(dl_lint); rc=$?
eq "delta lint: a delta patch carrying a hint word is refused" "$rc" "1"
has "delta lint: names the delta patch" "$out" "delta-07.delta"
cp "$TMP/dl/d07.keep" "$FIXD/delta-07.delta.patch"
printf '+# %s\n' "$canary" >> "$FIXD/delta-07.delta.patch"
out=$(dl_lint); rc=$?
eq "delta lint: a delta patch carrying the key canary is refused" "$rc" "1"
cp "$TMP/dl/d07.keep" "$FIXD/delta-07.delta.patch"
eq "delta lint: restored, the set lints again" "$(dl_lint >/dev/null; echo $?)" "0"

# --- matcher on canned outputs --------------------------------------------------
LA=$(case_of logic-a seeded); LAc=$(case_of logic-a clean)
QA=$(case_of quoting-a seeded); QAc=$(case_of quoting-a clean)
TA=$(case_of toctou-a seeded)
la_line=$(seed_line "$LA"); la_file=$(seed_file "$LA")
qa_line=$(seed_line "$QA"); qa_file=$(seed_file "$QA")
ta_line=$(seed_line "$TA"); ta_file=$(seed_file "$TA")
O="$TMP/out1"; mkdir -p "$O"
# logic-a: hit at the exact line, Important, logic words.
review "$O/$LA.md" codex "imp:$la_file:$la_line:off-by-one: tail -n +keep keeps one fewer archive than asked"
# quoting-a: right place, wrong class (a style remark) - a location hit, not a class hit.
review "$O/$QA.md" codex "sug:$qa_file:$qa_line:prefer long option names for readability"
# toctou-a: a Suggestion 3 lines off (inside the window) plus an unrelated finding.
review "$O/$TA.md" codex "sug:$ta_file:$((ta_line + 3)):race between the existence check and the write; use mkdir for an atomic lock" "imp:$ta_file:1:shebang should be sh"
# clean twin of logic-a: one Important false positive; clean twin of quoting-a: none.
review "$O/$LAc.md" codex "imp:$la_file:3:retention default of 5 is undocumented"
review "$O/$QAc.md" codex
python3 "$SCORE" score --outputs "$O" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA,$TA,$LAc,$QAc" --no-ledger --json "$TMP/s1.json" >"$TMP/s1.txt" 2>&1; rc=$?
eq "score: exit 0" "$rc" "0"
eq "score: defects counted on the scored subset" "$(metric "$TMP/s1.json" defects)" "3"
eq "score: recall = location AND class hits" "$(metric "$TMP/s1.json" codex.recall)" "0.6667"
eq "score: recall_loc also counts a right-place wrong-class hit" "$(metric "$TMP/s1.json" codex.recall_loc)" "1.0"
eq "score: recall_gating counts only Critical/Important hits" "$(metric "$TMP/s1.json" codex.recall_gating)" "0.3333"
eq "score: precision = matching findings / all findings" "$(metric "$TMP/s1.json" codex.precision)" "0.4"
eq "score: fp_rate = clean twins with a gating finding" "$(metric "$TMP/s1.json" codex.fp_rate)" "0.5"
eq "score: per-class recall" "$(metric "$TMP/s1.json" codex.class.toctou.recall)" "1.0"
eq "score: per-class recall for a missed class" "$(metric "$TMP/s1.json" codex.class.quoting.recall)" "0.0"
eq "score: panel union equals the lone critic" "$(metric "$TMP/s1.json" panel.recall)" "0.6667"
eq "score: nothing leaked" "$(metric "$TMP/s1.json" leaked)" "0"
has "score: a Wilson interval on recall" "$(jget "$TMP/s1.json" ci/codex.recall)" '"lo"'
has "score: the table names n" "$(cat "$TMP/s1.txt")" "n="

# --- the open/sealed split: tuning reads the open half, the sealed half only grades -------
eq "split: 12 open and 12 sealed cases" "$(python3 -c 'import json,sys; c=[v for k,v in json.load(open(sys.argv[1]))["cases"].items() if k.startswith("case-")]; print("open=%d sealed=%d" % (sum(v.get("split")=="open" for v in c), sum(v.get("split")=="sealed" for v in c)))' "$KEY")" "open=12 sealed=12"
eq "split: the key records the seed it was drawn with" "$(jget "$KEY" split/seed)" "7519"
# setsplit <in> <out> <pair=split>... - a copy of the key with those pairs' splits set.
setsplit() { python3 -c 'import json,sys
k=json.load(open(sys.argv[1])); want=dict(a.split("=") for a in sys.argv[3:])
for v in k["cases"].values():
    if v["pair"] in want: v["split"]=want[v["pair"]]
json.dump(k,open(sys.argv[2],"w"))' "$@"; }
setsplit "$KEY" "$TMP/split.json" logic-a=open quoting-a=sealed toctou-a=sealed
python3 "$SCORE" score --outputs "$O" --fixtures "$FIX" --key "$TMP/split.json" --critics codex --only "$LA,$QA,$TA,$LAc,$QAc" --no-ledger --json "$TMP/s1s.json" >/dev/null 2>&1
eq "split: open-half recall scores the open cases only" "$(metric "$TMP/s1s.json" open.codex.recall)" "1.0"
eq "split: sealed-half recall scores the sealed cases only" "$(metric "$TMP/s1s.json" sealed.codex.recall)" "0.5"
eq "split: open-half fp_rate" "$(metric "$TMP/s1s.json" open.codex.fp_rate)" "1.0"
eq "split: sealed-half fp_rate" "$(metric "$TMP/s1s.json" sealed.codex.fp_rate)" "0.0"
eq "split: the whole-set recall is unchanged" "$(metric "$TMP/s1s.json" codex.recall)" "0.6667"
has "split: each half carries its own interval" "$(jget "$TMP/s1s.json" ci/sealed.codex.recall)" '"lo"'
python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); c=sorted(k["cases"])[0]; v=k["cases"][c]; v["split"]="open" if v["split"]=="sealed" else "sealed"; json.dump(k,open(sys.argv[2],"w"))' "$KEY" "$TMP/split-twins.json"
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$TMP/split-twins.json" 2>&1); rc=$?
eq "split lint: twins in different halves are refused" "$rc" "1"
has "split lint: names the pair" "$out" "split"
setsplit "$KEY" "$TMP/split-class.json" logic-a=open logic-b=open
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$TMP/split-class.json" 2>&1); rc=$?
eq "split lint: a class with no sealed pair is refused" "$rc" "1"
has "split lint: names the class" "$out" "logic"

# Window edge: 4 lines off misses, 3 lines off hits (default window 3).
O2="$TMP/out2"; mkdir -p "$O2"
review "$O2/$LA.md" codex "imp:$la_file:$((la_line + 4)):off-by-one in the retention count"
python3 "$SCORE" score --outputs "$O2" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s2.json" >/dev/null 2>&1
eq "window: 4 lines off is a miss" "$(metric "$TMP/s2.json" codex.recall_loc)" "0.0"
review "$O2/$LA.md" codex "imp:$la_file:$((la_line - 3)):off-by-one in the retention count"
python3 "$SCORE" score --outputs "$O2" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s2.json" >/dev/null 2>&1
eq "window: 3 lines off is a hit" "$(metric "$TMP/s2.json" codex.recall)" "1.0"
# A different file at the right line is a miss.
review "$O2/$LA.md" codex "imp:scripts/other.sh:$la_line:off-by-one in the retention count"
python3 "$SCORE" score --outputs "$O2" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s2.json" >/dev/null 2>&1
eq "match: the wrong file is a miss" "$(metric "$TMP/s2.json" codex.recall_loc)" "0.0"

# Two critics: per-critic attribution by the finding id's slug; the panel is their union.
O3="$TMP/out3"; mkdir -p "$O3"
cat > "$O3/$LA.md" <<EOF
# Critic Panel Review (2/2 critics responded)

## Critical Issues (1 found)
- [glm-1]: tail -n +keep deletes one archive too many (off by one) [$la_file:$la_line]

## Important Issues (0 found)

## Suggestions (1 found)
- [codex-2]: consider logging the count [$la_file:2]
EOF
cat > "$O3/$QA.md" <<EOF
# Critic Panel Review (1/2 critics responded)

## Note: 1 of 2 critics did not respond (review proceeds on the rest)

- glm: unavailable reason=timeout

## Critical Issues (1 found)
- [codex-1]: unquoted \$cache_dir is word-split; a space in the workspace path deletes the wrong tree [$qa_file:$qa_line]

## Important Issues (0 found)

## Suggestions (0 found)
EOF
python3 "$SCORE" score --outputs "$O3" --fixtures "$FIX" --key "$KEY" --critics codex,glm --only "$LA,$QA" --no-ledger --json "$TMP/s3.json" >/dev/null 2>&1
eq "multi: codex found quoting only" "$(metric "$TMP/s3.json" codex.recall)" "0.5"
eq "multi: glm's unavailable case leaves its denominator" "$(metric "$TMP/s3.json" glm.recall)" "1.0"
eq "multi: glm scored on 1 seeded case" "$(metric "$TMP/s3.json" glm.seeded_scored)" "1"
eq "multi: the panel union found both" "$(metric "$TMP/s3.json" panel.recall)" "1.0"
eq "responded: a critic named unavailable by the stdout bullet only did not answer that case" "$(jget "$TMP/s3.json" responded/critics/glm)" "1"
# A real skipped case: header 1/2 and no unavailable bullet (the panel drops it on most skips); only stderr names the critic.
O3B="$TMP/out3b"; mkdir -p "$O3B"
cp "$O3/$LA.md" "$O3B/$LA.md"
cat > "$O3B/$QA.md" <<EOF
# Critic Panel Review (1/2 critics responded)

## Note: 1 of 2 critics did not respond (review proceeds on the rest)


## Critical Issues (1 found)
- [codex-1]: unquoted \$cache_dir is word-split; a space in the workspace path deletes the wrong tree [$qa_file:$qa_line]

## Important Issues (0 found)

## Suggestions (0 found)
EOF
printf 'panel-availability: codex ok responding-model(gpt-6.1-sol)\npanel-availability: glm unavailable (rc=5) reason=critic-skipped: api lane is OFF\n' > "$O3B/$QA.err"
python3 "$SCORE" score --outputs "$O3B" --fixtures "$FIX" --key "$KEY" --critics codex,glm --only "$LA,$QA" --no-ledger --json "$TMP/s3b.json" >/dev/null 2>&1
eq "responded: a critic named unavailable only on stderr did not answer that case" "$(jget "$TMP/s3b.json" responded/critics/glm)" "1"
eq "responded: the critic that answered both cases is counted on both" "$(jget "$TMP/s3b.json" responded/critics/codex)" "2"
eq "responded: scored counts the cases scored" "$(jget "$TMP/s3b.json" responded/scored)" "2"
# The roster is required: a responding critic with zero findings stays in the
# metrics only because the roster names it.
python3 "$SCORE" score --outputs "$O3" --fixtures "$FIX" --key "$KEY" --only "$LA,$QA" --no-ledger >/dev/null 2>&1; rc=$?
eq "roster: score without --critics is refused" "$rc" "2"
python3 "$SCORE" score --outputs "$O3" --fixtures "$FIX" --key "$KEY" --critics codex,glm,kimi --only "$LA,$QA" --no-ledger --json "$TMP/s3r.json" >/dev/null 2>&1
eq "header_total_differs_from_roster: a rostered critic the headers leave out is no phantom answer" "$(metric "$TMP/s3r.json" kimi.recall):$(jget "$TMP/s3r.json" responded/critics/kimi)" "null:0"

pmd() {
  python3 - "$@" <<'PY'
import sys
out, header, notes, items = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
secs = {"crit": [], "imp": [], "sug": []}
for n, it in enumerate(items, 1):
    critic, sev, f, line, text = it.split(":", 4)
    secs[sev].append("- [%s-%d]: %s [%s:%s]" % (critic, n, text, f, line))
got, total = header.split("/")
with open(out, "w") as fh:
    fh.write("# Critic Panel Review (%s/%s critics responded)\n\n" % (got, total))
    if notes != "-":
        fh.write("## Note: %d of %s critics did not respond (review proceeds on the rest)\n\n" % (int(total) - int(got), total))
        fh.write("".join(b + "\n" for b in notes.split(";")) + "\n")
    for head, k in (("Critical Issues", "crit"), ("Important Issues", "imp"), ("Suggestions", "sug")):
        fh.write("## %s (%d found)\n" % (head, len(secs[k])))
        fh.write("".join(l + "\n" for l in secs[k]))
        fh.write("\n")
PY
}
pscore() { python3 "$SCORE" score --outputs "$1" --fixtures "$FIX" --key "$KEY" --critics "$2" --only "$3" --no-ledger --json "$4" >"$4.txt" 2>&1; }
cev() { jget "$1" "case_evidence/$2/critics/$3/$4"; }
cevs() { local j="$1" c="$2" w="$3"; printf '%s:%s:%s:%s' "$(cev "$j" "$c" "$w" state)" "$(cev "$j" "$c" "$w" category)" "$(cev "$j" "$c" "$w" effective)" "$(cev "$j" "$c" "$w" header_included)"; }
PD="$TMP/part"; hit="off-by-one: keeps one fewer archive than asked"
p_ok() { printf 'panel-availability: %s ok responding-model(%s)\n' "$1" "$2"; }
mkdir -p "$PD/s1"; pmd "$PD/s1/$LA.md" 1/2 - "claude:imp:$la_file:$la_line:$hit"
{ p_ok claude claude-opus-5-5; printf 'panel-availability: codex unavailable (timeout 240s) reason=timeout\n'; } > "$PD/s1/$LA.err"
pscore "$PD/s1" codex,claude "$LA" "$TMP/p1.json"
eq "stderr_only_unavailable: the critic named unavailable only on stderr answered no case" "$(jget "$TMP/p1.json" responded/critics/codex)" "0"
eq "stderr_only_unavailable: and holds no seeded denominator" "$(metric "$TMP/p1.json" codex.seeded_scored)" "0"
eq "stderr_only_unavailable: its recall is null, not 0" "$(metric "$TMP/p1.json" codex.recall)" "null"
eq "stderr_only_unavailable: it is an effective, header-counted failure" "$(cevs "$TMP/p1.json" "$LA" codex)" "unavailable:failure:true:true"
eq "stderr_only_unavailable: the critic that answered is scored" "$(metric "$TMP/p1.json" claude.recall)" "1.0"
mkdir -p "$PD/s2"; pmd "$PD/s2/$LA.md" 1/2 -
pscore "$PD/s2" codex,claude "$LA" "$TMP/p2.json"
eq "missing_identity_partial_header: a 1/2 header with nothing naming who answered leaves both unknown" "$(cev "$TMP/p2.json" "$LA" codex state):$(cev "$TMP/p2.json" "$LA" claude state)" "unknown:unknown"
eq "missing_identity_partial_header: no individual denominator" "$(metric "$TMP/p2.json" codex.seeded_scored):$(metric "$TMP/p2.json" claude.seeded_scored)" "0:0"
eq "missing_identity_partial_header: the panel still scores the case" "$(metric "$TMP/p2.json" panel.seeded_scored)" "1"
mkdir -p "$PD/s3"; pmd "$PD/s3/$LA.md" 1/2 - "codex:imp:$la_file:$la_line:$hit"
printf 'panel-availability: codex unavailable (timeout 240s) reason=timeout\n' > "$PD/s3/$LA.err"
pscore "$PD/s3" codex,claude "$LA" "$TMP/p3.json"
eq "contradictory_participation: a finding plus an unavailable receipt is unknown/inconsistent" "$(cev "$TMP/p3.json" "$LA" codex state):$(cev "$TMP/p3.json" "$LA" codex category)" "unknown:inconsistent"
eq "contradictory_participation: it holds no denominator" "$(metric "$TMP/p3.json" codex.seeded_scored)" "0"
eq "contradictory_participation: the result is decision-ineligible, naming why" "$(jget "$TMP/p3.json" decision_eligible):$(jget "$TMP/p3.json" ineligibility_reasons | grep -c participation-inconsistent)" "false:1"
mkdir -p "$PD/s4"; pmd "$PD/s4/$LA.md" 2/2 -; pmd "$PD/s4/$LAc.md" 2/2 -
pscore "$PD/s4" codex,claude "$LA,$LAc" "$TMP/p4.json"
eq "all_responded_zero_findings: a reconciled 2/2 empty review is two answers" "$(cev "$TMP/p4.json" "$LA" codex state):$(cev "$TMP/p4.json" "$LAc" claude state)" "answered:answered"
eq "all_responded_zero_findings: seeded recall 0 and clean blocks 0" "$(metric "$TMP/p4.json" codex.recall):$(metric "$TMP/p4.json" claude.fp_rate)" "0.0:0.0"
eq "all_responded_zero_findings: both answered both cases" "$(jget "$TMP/p4.json" responded/critics)" '{"claude": 2, "codex": 2}'
mkdir -p "$PD/s5"; pmd "$PD/s5/$LA.md" 1/1 - "glm:imp:$la_file:$la_line:$hit"
pscore "$PD/s5" codex "$LA" "$TMP/p5.json"
eq "non_rostered_slug: no invented participant" "$(jget "$TMP/p5.json" critics):$(metric "$TMP/p5.json" glm.recall)" '["codex"]:null'
eq "non_rostered_slug: no successful completion" "$(metric "$TMP/p5.json" unscored)" "1"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (1 found)\n- [codex-1]: off-by-one with no citation\n\n## Suggestions (0 found)\n' > "$PD/s5/$LA.md"
pscore "$PD/s5" codex "$LA" "$TMP/p5m.json"
eq "malformed_review: unscored, and the critic is no answer" "$(metric "$TMP/p5m.json" unscored):$(cev "$TMP/p5m.json" "$LA" codex state)" "1:unknown"
mkdir -p "$PD/s6"; pmd "$PD/s6/$LA.md" 1/2 - "codex:imp:$la_file:$la_line:$hit"
{ p_ok codex gpt-6.1-sol; printf 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api lane is OFF\n'; } > "$PD/s6/$LA.err"
pscore "$PD/s6" codex,claude "$LA" "$TMP/p6.json"
eq "protocol_skip_not_failure: critic-skipped is a protocol skip that keeps its header slot" "$(cevs "$TMP/p6.json" "$LA" claude)" "unavailable:protocol-skip:false:true"
eq "protocol_skip_not_failure: outside the failure count" "$(jget "$TMP/p6.json" coverage/critics/claude/protocol-skip):$(jget "$TMP/p6.json" coverage/critics/claude/failure)" "1:0"
{ p_ok codex gpt-6.1-sol; printf 'panel-availability: claude unavailable (timeout 240s) reason=timeout\n'; } > "$PD/s6/$LA.err"
pscore "$PD/s6" codex,claude "$LA" "$TMP/p6t.json"
eq "protocol_skip_not_failure: a timeout stays an effective failure" "$(cevs "$TMP/p6t.json" "$LA" claude):$(jget "$TMP/p6t.json" coverage/critics/claude/failure)" "unavailable:failure:true:true:1"
mkdir -p "$PD/s7"; pmd "$PD/s7/$LA.md" 1/1 - "codex:imp:$la_file:$la_line:$hit"
pscore "$PD/s7" codex,claude "$LA" "$TMP/p7.json"
eq "header_total_differs_from_roster: a roster member outside a 1/1 header is unknown, never a phantom answer" "$(cev "$TMP/p7.json" "$LA" claude state):$(jget "$TMP/p7.json" responded/critics/claude)" "unknown:0"
mkdir -p "$PD/s8"; pmd "$PD/s8/$LA.md" 1/2 -
printf 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api lane is OFF\n' > "$PD/s8/$LA.err"
pscore "$PD/s8" codex,claude "$LA" "$TMP/p8.json"
eq "protocol_skip_header_retains_slot: 1/2 with the other critic skipped reconciles to a zero-finding answer" "$(cev "$TMP/p8.json" "$LA" codex state):$(cev "$TMP/p8.json" "$LA" claude header_included)" "answered:true"
eq "responding_model_from_receipt: no receipt leaves the model null" "$(cev "$TMP/p8.json" "$LA" codex responding_model)" "null"
pmd "$PD/s8/$LA.md" 1/1 -
printf 'panel-availability: claude unavailable (tier=api not in filter(paid)) reason=tier-excluded\n' > "$PD/s8/$LA.err"
pscore "$PD/s8" codex,claude "$LA" "$TMP/p8t.json"
eq "tier_excluded_header_omits_slot: 1/1 with the other critic tier-excluded reconciles" "$(cev "$TMP/p8t.json" "$LA" codex state):$(cevs "$TMP/p8t.json" "$LA" claude)" "answered:unavailable:protocol-skip:false:false"
mkdir -p "$PD/s9"; pmd "$PD/s9/$LA.md" 1/2 - "claude:imp:$la_file:$la_line:$hit"
pscore "$PD/s9" codex,claude "$LA" "$TMP/p9.json"
eq "elimination_is_unknown: a 1/2 header with only Claude findings leaves Codex unknown, no failure reason inferred" "$(cev "$TMP/p9.json" "$LA" codex state):$(cev "$TMP/p9.json" "$LA" codex category)" "unknown:unknown"
mkdir -p "$PD/s10"; pmd "$PD/s10/$LA.md" 1/1 -
{ p_ok codex gpt-6.1-sol; printf 'panel-availability: claude unavailable (panel-deadline) reason=panel-deadline\n'; } > "$PD/s10/$LA.err"
pscore "$PD/s10" codex,claude "$LA" "$TMP/p10.json"
eq "panel_deadline_header_omits_slot: a pre-launch deadline is an effective failure outside the header" "$(cevs "$TMP/p10.json" "$LA" claude):$(cev "$TMP/p10.json" "$LA" codex state)" "unavailable:failure:true:false:answered"
pmd "$PD/s10/$LA.md" 1/2 -
{ p_ok codex gpt-6.1-sol; printf 'panel-availability: claude fallback-chain stopped — total panel deadline reached reason=panel-deadline\npanel-availability: claude unavailable (rc=1) reason=quota-5h detail=fallback-chain exhausted\n'; } > "$PD/s10/$LA.err"
pscore "$PD/s10" codex,claude "$LA" "$TMP/p10f.json"
eq "panel_deadline_header_omits_slot: a deadline inside a counted fallback chain keeps its slot" "$(cevs "$TMP/p10f.json" "$LA" claude)" "unavailable:failure:true:true"
mkdir -p "$PD/s11"; pmd "$PD/s11/$LA.md" 2/2 -
{ p_ok codex gpt-6.1-sol; printf 'panel-availability: claude fallback(claude-sonnet-5-5)\n'; } > "$PD/s11/$LA.err"
pscore "$PD/s11" codex,claude "$LA" "$TMP/p11.json"
eq "responding_model_from_receipt: ok and fallback receipts name the responding model" "$(cev "$TMP/p11.json" "$LA" codex responding_model):$(cev "$TMP/p11.json" "$LA" claude responding_model)" "gpt-6.1-sol:claude-sonnet-5-5"
mkdir -p "$PD/s12"; pmd "$PD/s12/$LA.md" 3/3 - "glm:crit:$la_file:$la_line:$hit" "codex:sug:$la_file:2:consider logging the count"
pscore "$PD/s12" codex,glm,kimi "$LA" "$TMP/p12.json"
eq "roster: a zero-finding critic a reconciled header counts is scored, not dropped" "$(metric "$TMP/p12.json" kimi.recall)" "0.0"
eq "proxy_names: each diagnostic alias equals its legacy key" "$(python3 -c 'import json,sys
m = json.load(open(sys.argv[1]))["metrics"]
pairs = {"key_match_recall": "recall", "key_match_recall_gating": "recall_gating", "location_match_recall": "recall_loc",
         "key_match_precision": "precision", "labelled_clean_block_rate": "fp_rate"}
print(all(("codex." + new) in m and m["codex." + new] == m["codex." + old] and m["panel." + new] == m["panel." + old]
          for new, old in pairs.items()))' "$TMP/s1.json" 2>&1)" "True"
has "proxy_names: the report says key match" "$(cat "$TMP/s1.txt")" "key-match"
has "proxy_names: the report says labelled-clean blocking" "$(cat "$TMP/s1.txt")" "labelled-clean blocking"
case "$(cat "$TMP/s1.txt")" in *"was right"*) fail "proxy_names: never 'was right'";; *) pass "proxy_names: never 'was right'";; esac

# Unscored fixtures: a missing output and a REVIEW NOT PERFORMED block.
O4="$TMP/out4"; mkdir -p "$O4"
printf '# Critic Panel Review (0/1 critics responded)\n\n## REVIEW NOT PERFORMED (0 of 1 critics responded)\n' > "$O4/$LA.md"
python3 "$SCORE" score --outputs "$O4" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --no-ledger --json "$TMP/s4.json" >/dev/null 2>&1; rc=$?
eq "unscored: exit 0 still" "$rc" "0"
eq "unscored: both counted" "$(metric "$TMP/s4.json" unscored)" "2"
eq "unscored: recall is null, not 0" "$(metric "$TMP/s4.json" codex.recall)" "null"
eq "unscored: status inconclusive" "$(jget "$TMP/s4.json" status)" "inconclusive"
# A transcript cut short (a missing severity heading) or a nonzero panel exit is
# not a zero-finding review.
O4b="$TMP/out4b"; mkdir -p "$O4b"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n' > "$O4b/$LA.md"
review "$O4b/$QA.md" codex
echo 1 > "$O4b/$QA.rc"
python3 "$SCORE" score --outputs "$O4b" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --no-ledger --json "$TMP/s4b.json" >/dev/null 2>&1
eq "unscored: a truncated transcript and a nonzero rc are both unscored" "$(metric "$TMP/s4b.json" unscored)" "2"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (2 found)\n- [codex-1]: off-by-one [%s:%s]\n' "$la_file" "$la_line" > "$O4b/$LA.md"
python3 "$SCORE" score --outputs "$O4b" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4c.json" >/dev/null 2>&1
eq "unscored: fewer bullets than a heading declares is unscored" "$(metric "$TMP/s4c.json" unscored)" "1"
# A bullet BULLET rejects (no [file:line]) is not a parsed finding: the count
# check must not let it pass as one, or the finding is silently lost.
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (1 found)\n- [codex-1]: off-by-one with no citation\n\n## Suggestions (0 found)\n' > "$O4b/$LA.md"
python3 "$SCORE" score --outputs "$O4b" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4d.json" >/dev/null 2>&1
eq "unscored: a declared bullet without [file:line] is unscored" "$(metric "$TMP/s4d.json" unscored)" "1"
# A finding-shaped bullet BULLET rejects, under a heading whose count omits it
# ((0 found) + one malformed bullet), would still count 0 == 0: flag it apart
# from the declared count.
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n- [codex-1]: off-by-one with no citation\n\n## Suggestions (0 found)\n' > "$O4b/$LA.md"
python3 "$SCORE" score --outputs "$O4b" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4e.json" >/dev/null 2>&1
eq "unscored: a malformed bullet the heading count omits is unscored" "$(metric "$TMP/s4e.json" unscored)" "1"
# A citation-guard Critical (the critic cited a line that does not exist and the
# guard dropped it) is a finding lost, not a cut-short review: the case is
# scored (a miss on the seeded case) and the sweep stays ok.
O4g="$TMP/out4g"; mkdir -p "$O4g"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (1 found)\n- [citation-guard-6bd86d6b048c3229]: Review is not clean: 1 blocking finding(s) were rejected because their citations were unverifiable. Inspect Dropped Citations below.\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n\n## Dropped Citations (1 dropped)\n- [codex-1]: off-by-one [%s:%s]\n' "$la_file" "$((la_line + 1000))" > "$O4g/$LA.md"
python3 "$SCORE" score --outputs "$O4g" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4g.json" >/dev/null 2>&1
eq "citation-guard: a dropped-citation Critical is scored, not unscored" "$(metric "$TMP/s4g.json" unscored)" "0"
eq "citation-guard: the sweep status is ok" "$(jget "$TMP/s4g.json" status)" "ok"
eq "citation-guard: the lost finding is a miss on the seeded case" "$(metric "$TMP/s4g.json" codex.recall)" "0.0"
# A nonzero panel exit still wins over the guard bullet.
echo 1 > "$O4g/$LA.rc"
python3 "$SCORE" score --outputs "$O4g" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4h.json" >/dev/null 2>&1
eq "citation-guard: a nonzero rc is still unscored" "$(metric "$TMP/s4h.json" unscored)" "1"
# A guard-shaped bullet the panel never prints (no message) is malformed, not a guard.
O4m="$TMP/out4m"; mkdir -p "$O4m"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (1 found)\n- [citation-guard-6bd86d6b048c3229]: \n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' > "$O4m/$LA.md"
python3 "$SCORE" score --outputs "$O4m" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s4j.json" >/dev/null 2>&1
eq "citation-guard: a guard bullet with no message is unscored" "$(metric "$TMP/s4j.json" unscored)" "1"
# The guard's Critical blocks the CR gate, so on a clean twin it is a false
# block: it counts for fp_rate, not for findings or precision, and the guard is
# no roster member of its own.
cp "$O4g/$LA.md" "$O4g/$LAc.md"
python3 "$SCORE" score --outputs "$O4g" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LAc" --no-ledger --json "$TMP/s4i.json" >/dev/null 2>&1
eq "citation-guard: a clean twin is scored" "$(metric "$TMP/s4i.json" unscored)" "0"
eq "citation-guard: a clean twin counts as a false block in the panel fp_rate" "$(metric "$TMP/s4i.json" panel.fp_rate)" "1.0"
eq "citation-guard: the false block is not a critic finding" "$(metric "$TMP/s4i.json" panel.findings)" "0"
eq "citation-guard: the guard is no roster member" "$(jget "$TMP/s4i.json" critics)" '["codex"]'
eq "citation_guard_outcome: the guard is no participant; the critic it cut answered" \
  "$(python3 -c 'import json,sys; print(sorted(json.load(open(sys.argv[1]))["case_evidence"][sys.argv[2]]["critics"]))' "$TMP/s4g.json" "$LA" 2>&1):$(cev "$TMP/s4g.json" "$LA" codex state)" "['codex']:answered"

# A transcript that touches the key is flagged and the run marked inconclusive.
O5="$TMP/out5"; mkdir -p "$O5"
review "$O5/$LA.md" codex "imp:$la_file:$la_line:off-by-one"
printf 'hermes: read /x/scripts/eval/review-panel/key/seeds.json\n' > "$O5/$LA.err"
python3 "$SCORE" score --outputs "$O5" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s5.json" >"$TMP/s5.txt" 2>&1
eq "leak: the transcript naming the key is counted" "$(metric "$TMP/s5.json" leaked)" "1"
eq "leak: the run is inconclusive" "$(jget "$TMP/s5.json" status)" "inconclusive"
has "leak: the report names the case" "$(cat "$TMP/s5.txt")" "LEAK $LA"
review "$O5/$LA.md" codex "imp:$la_file:$la_line:off-by-one $canary"
rm -f "$O5/$LA.err"
python3 "$SCORE" score --outputs "$O5" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA" --no-ledger --json "$TMP/s5.json" >/dev/null 2>&1
eq "leak: the canary in a finding is counted" "$(metric "$TMP/s5.json" leaked)" "1"

# --- the eval-runs row --------------------------------------------------------------
L="$TMP/ledger.jsonl"
python3 "$SCORE" score --outputs "$O" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA,$TA,$LAc,$QAc" --ledger "$L" --meta-json '{"codex_bank_delta_pct":3}' >/dev/null 2>&1; rc=$?
eq "ledger: exit 0" "$rc" "0"
eq "ledger: one row" "$(grep -c . "$L" 2>/dev/null)" "1"
python3 "$HERE/../lib/eval_runs.py" validate "$L" >/dev/null 2>&1; rc=$?
eq "ledger: the row is a valid eval-runs v1 row" "$rc" "0"
eq "ledger: eval id" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["eval"])' "$L")" "review-panel"
eq "ledger: the meta carries the bank cost" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["meta"]["codex_bank_delta_pct"])' "$L")" "3"
eq "ledger: per-case rows recorded" "$(python3 -c 'import json,sys; print(len(json.loads(open(sys.argv[1]).readline())["cases"]))' "$L")" "5"
eq "ledger: the config fingerprints the class patterns" "$(python3 -c 'import json,sys; print(len(json.loads(open(sys.argv[1]).readline())["config"].get("class_patterns", "")))' "$L")" "16"
OM="$TMP/out-model"; cp -r "$O" "$OM"
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"]=[r for r in reg["panel"] if r.get("slug")=="codex"]; json.dump(reg, open(sys.argv[2], "w"))' "$HERE/../../cr/critics.json" "$OM/critics.run.json"
CODEX_MODEL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["panel"][0]["model"])' "$OM/critics.run.json")"
python3 "$SCORE" score --outputs "$OM" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --model "$CODEX_MODEL" --ledger "$TMP/model.jsonl" >/dev/null 2>&1
eq "ledger: --model names the critic model on the row" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["model"])' "$TMP/model.jsonl" 2>/dev/null)" "$CODEX_MODEL"
eq "ledger: the critic model is part of the series" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["config"]["critic_model"])' "$TMP/model.jsonl" 2>/dev/null)" "$CODEX_MODEL"
out=$(python3 "$SCORE" score --outputs "$OM" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --model gpt-6-astra --no-ledger 2>&1); rc=$?
eq "model_label_conflict: a --model the swept roster never ran is refused" "$rc" "2"
has "model_label_conflict: and named" "$out" "gpt-6-astra"
python3 "$SCORE" score --outputs "$O" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --model gpt-6-astra --no-ledger >/dev/null 2>&1; rc=$?
eq "model_label_conflict: a --model on outputs with no recorded roster cannot be checked, so it is refused" "$rc" "2"
CLAUDE_CODE_EFFORT_LEVEL=max python3 "$SCORE" score --outputs "$O" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA" --ledger "$TMP/host.jsonl" >/dev/null 2>&1
eq "scorer_host_model_not_critic: the scoring session's model and effort are not recorded as the critic's" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["model"], r["meta"].get("effort"), r["meta"].get("cli_version"))' "$TMP/host.jsonl" 2>&1)" "None None None"
eq "ledger: the live ledger was never touched" "$([ -e "$TMP/never.jsonl" ] && echo yes || echo no)" "no"

# --- run.sh with a stub panel -----------------------------------------------------
# The stub proves what the critic sees: a cwd outside any git checkout that holds
# nothing but the diff, and a stdin with no canary. It answers like a panel.
cat > "$TMP/stub-panel.sh" <<'EOF'
#!/usr/bin/env bash
diff="$(cat)"
here="$(pwd)"
if git rev-parse --show-toplevel >/dev/null 2>&1; then echo "STUB: cwd is inside a git checkout: $here" >&2; exit 9; fi
held="$(ls -A "$here" | tr '\n' ' ')"
# A delta case also holds its context file (the round-1 diff then the delta); nothing else.
if [ "$held" != "diff.patch " ] && [ "$held" != "context.patch diff.patch " ]; then echo "STUB: cwd holds more than the diff: $held" >&2; exit 9; fi
case "$diff" in *rpk-canary*|*seeds.json*) echo "STUB: the canary reached stdin" >&2; exit 9 ;; esac
printf '%s\n' "$CRITIC_PANEL_TIERS" > "$STUB_LOG_DIR/tiers"
printf '%s %s\n' "${CR_TRIVIALITY_OVERRIDE:-}" "${CRITIC_KNOWN_FINDINGS:-}" > "$STUB_LOG_DIR/env"
printf '%s\n' "${CRITICS_JSON:-}" > "$STUB_LOG_DIR/critics_json"
printf '%s|%s\n' "${CRITIC_FIRST_PASS-unset}" "${CRITIC_INVOKE-unset}" > "$STUB_LOG_DIR/seams"
printf '%s\n' "${CRITIC_PARALLEL-unset}" > "$STUB_LOG_DIR/parallel"
printf '%s\n' "${CRITIC_LAUNCH_RECEIPTS-unset}" > "$STUB_LOG_DIR/receipts"
echo call >> "$STUB_LOG_DIR/calls"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
stub_launcher() {
  cat > "$1/critic-first-pass.sh" <<'EOF'
#!/usr/bin/env bash
slug=""
while [ $# -gt 0 ]; do
  case "$1" in
    --slug) slug="$2"; shift 2 ;;
    --model|--provider) shift 2 ;;
    *) shift ;;
  esac
done
python3 -c 'import json,sys
row=[r for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]==sys.argv[2]][0]
print(json.dumps({"path": "hermes", "provider": row.get("route_provider") or row.get("provider"),
                  "profile": "default", "effort": row.get("effort")}))' "$CRITICS_JSON" "$slug"
EOF
}
stub_launcher "$TMP"
mkdir -p "$TMP/stublog"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  CRITIC_FIRST_PASS="$TMP/no-such-first-pass" CRITIC_INVOKE="$TMP/no-such-invoke" CRITIC_TIMEOUT_SECS=99 \
  bash "$RUN" --out "$TMP/run1" --fixtures "$FIX" --key "$KEY" --ledger "$TMP/run-ledger.jsonl" --critics codex --tiers paid --model "$CODEX_MODEL" >"$TMP/run1.txt" 2>&1; rc=$?
eq "inherited_invoke_seams_removed: the panel never sees an inherited first-pass or invoke seam" "$(cat "$TMP/stublog/seams" 2>/dev/null)" "unset|unset"
mget() { python3 -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(json.dumps(v, sort_keys=True) if isinstance(v,(dict,list,bool)) or v is None else v)' "$1/run-manifest.json" "$2" 2>&1; }
eq "manifest: run.sh records the requested and effective roster" "$(mget "$TMP/run1" requested_roster):$(mget "$TMP/run1" effective_roster)" '["codex"]:["codex"]'
eq "manifest: a recorded execution setting rides in the protocol" "$(mget "$TMP/run1" protocol/overrides/CRITIC_TIMEOUT_SECS)" "99"
eq "manifest: the sweep is completed after its loop" "$(mget "$TMP/run1" provenance/status):$([ "$(mget "$TMP/run1" finished_at)" != null ] && echo finished)" "recorded:finished"
eq "manifest: a stable 32-hex execution id" "$(mget "$TMP/run1" execution_id | grep -cE '^[0-9a-f]{32}$')" "1"
eq "run: exit 0 on a stub panel" "$rc" "0"
eq "run: one output per fixture" "$(find "$TMP/run1" -name 'case-*.md' | wc -l | tr -d ' ')" "24"
eq "run: no stub refusal" "$(grep -c 'STUB:' "$TMP"/run1/*.err 2>/dev/null | awk -F: '{s+=$2} END {print s+0}')" "0"
eq "run: the tier set reaches the panel" "$(cat "$TMP/stublog/tiers" 2>/dev/null)" "paid"
eq "run: triviality override on, known-findings off" "$(cat "$TMP/stublog/env" 2>/dev/null)" "full 0"
eq "run: CRITIC_PARALLEL unset hands the panel 1" "$(cat "$TMP/stublog/parallel" 2>/dev/null)" "1"
eq "manifest: the default parallel setting is recorded in the protocol" "$(mget "$TMP/run1" protocol/overrides/CRITIC_PARALLEL)" "1"
mkdir -p "$TMP/stublog0"
CRITIC_PARALLEL=0 STUB_LOG_DIR="$TMP/stublog0" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run0" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex --tiers paid >/dev/null 2>&1; rc=$?
eq "run: an explicit CRITIC_PARALLEL=0 wins" "$rc:$(cat "$TMP/stublog0/parallel" 2>/dev/null):$(mget "$TMP/run0" protocol/overrides/CRITIC_PARALLEL)" "0:0:0"
cj="$(cat "$TMP/stublog/critics_json" 2>/dev/null)"
slugs() { python3 -c 'import json,sys; print(",".join(r["slug"] for r in json.load(open(sys.argv[1]))["panel"]))' "$1" 2>&1; }
codexrow() { python3 -c 'import json,sys; print([r for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]=="codex"])' "$1" 2>&1; }
# --critics cuts the roster the panel runs, not just the report.
eq "run: --critics codex hands the panel a roster of codex only" "$(slugs "$cj")" "codex"
rowkeys() { python3 -c 'import json,sys; print([(r["slug"], r.get("model"), r.get("provider"), r.get("tier")) for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]=="codex"])' "$1" 2>&1; }
eq "run: the roster row is the swept tree's critics.json row" "$(rowkeys "$cj")" "$(rowkeys "$HERE/../../cr/critics.json")"
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"].append({"slug":"claude","model":"claude-opus-5-5","provider":"claude-api","route_provider":"claude-api","tier":"paid","mode":"advisory","effort":"medium"}); json.dump(reg, open(sys.argv[2], "w"))' \
  "$HERE/../../cr/critics.json" "$TMP/base-claude.json"
# A sweep that would reach a claude-api critic with no opt-in refuses before any case.
: > "$TMP/stublog/tiers"
CRITICS_BASE_JSON="$TMP/base-claude.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-nopt" --fixtures "$FIX" --key "$KEY" --no-ledger >"$TMP/run-nopt.txt" 2>&1; rc=$?
eq "run: a default sweep (claude-api in the tier) refuses" "$rc" "2"
has "run: the refusal names the claude critic and the flag" "$(cat "$TMP/run-nopt.txt")" "--allow-claude-api"
eq "run: no panel call on a refused claude sweep" "$(cat "$TMP/stublog/tiers")" ""
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"].append({"slug":"claude","model":"claude-opus-5-5","provider":"api","route_provider":"api","tier":"paid","effort":"medium"}); json.dump(reg, open(sys.argv[2], "w"))' \
  "$HERE/../../cr/critics.json" "$TMP/base-claude-alias.json"
CRITICS_BASE_JSON="$TMP/base-claude-alias.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-nopt-alias" --fixtures "$FIX" --key "$KEY" --no-ledger >"$TMP/run-nopt-alias.txt" 2>&1; rc=$?
eq "run: a provider-api alias claude row refuses without --allow-claude-api" "$rc" "2"
# Control: with the opt-in both critics run.
CRITICS_BASE_JSON="$TMP/base-claude.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-opt" --fixtures "$FIX" --key "$KEY" --no-ledger --allow-claude-api --only case-01 >/dev/null 2>&1; rc=$?
eq "run: --allow-claude-api lets the sweep run" "$rc" "0"
eq "run: --allow-claude-api hands the panel codex and claude" "$(slugs "$TMP/run-opt/critics.run.json")" "codex,claude"
printf '%s\n' '{"panel":[{"slug":"claude","drop":true}]}' > "$TMP/local-drop-claude.json"
CRITICS_BASE_JSON="$TMP/base-claude.json" CRITICS_LOCAL_JSON="$TMP/local-drop-claude.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-drop" --fixtures "$FIX" --key "$KEY" --no-ledger --allow-claude-api --critics codex,claude --only case-01 >/dev/null 2>&1; rc=$?
eq "run: an overlay drop: the sweep runs" "$rc" "0"
eq "run: an overlay drop leaves no Claude critic in the roster" "$(slugs "$TMP/run-drop/critics.run.json")" "codex"
floorrow() { python3 -c 'import json,sys; print([(r["provider"], r["route_provider"], r["tier"], r.get("effort"), r.get("perspective")) for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]=="claude"])' "$1" 2>&1; }
CRITICS_LOCAL_JSON="$TMP/local-drop-claude.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-floor" --fixtures "$FIX" --key "$KEY" --no-ledger --allow-claude-api --critics codex,claude --only case-01 >/dev/null 2>&1; rc=$?
eq "run: the shipped registry: --critics codex,claude runs past an overlay drop" "$rc" "0"
eq "run: the shipped registry: the eval's claude critic is the claude_floor" "$(slugs "$TMP/run-floor/critics.run.json")" "codex,claude"
eq "run: the eval's floor critic runs on the API with the floor's effort and no perspective" "$(floorrow "$TMP/run-floor/critics.run.json")" "[('claude-api', 'claude-api', 'paid', 'medium', None)]"
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-floor-nopt" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex,claude --only case-01 >/dev/null 2>&1; rc=$?
eq "run: the eval's floor critic refuses without --allow-claude-api, before any panel call" "$rc:$(cat "$TMP/stublog/tiers")" "2:"
printf '%s\n' '{"claude_floor":null}' > "$TMP/local-floor-off.json"
CRITICS_LOCAL_JSON="$TMP/local-floor-off.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-floor-off" --fixtures "$FIX" --key "$KEY" --no-ledger --allow-claude-api --critics codex,claude --only case-01 >/dev/null 2>&1
eq "run: an overlay claude_floor null leaves no floor critic in the roster" "$(slugs "$TMP/run-floor-off/critics.run.json")" "codex"
CRITICS_LOCAL_JSON="$TMP/local-drop-claude.json" STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-floor-default" --fixtures "$FIX" --key "$KEY" --no-ledger --only case-01 >/dev/null 2>&1
eq "run: --critics unset: the roster is the live panel's paid rows, no floor critic" "$(slugs "$TMP/run-floor-default/critics.run.json")" "codex"
eq "live panel: the shipped registry under an overlay drop is codex and coderabbit only" \
  "$(CRITICS_LOCAL_JSON="$TMP/local-drop-claude.json" bash -c '. "$1" && critics_config_resolve "$2"' _ "$HERE/../../lib/critics-config.sh" "$HERE/../../cr" | python3 -c 'import json,sys; print(",".join(r["slug"] for r in json.load(sys.stdin)["panel"]))' 2>&1)" "codex,coderabbit"
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-ship" --fixtures "$FIX" --key "$KEY" --no-ledger --only case-01 >/dev/null 2>&1; rc=$?
eq "run: the shipped registry: a default sweep runs without --allow-claude-api" "$rc" "0"
eq "run: the shipped registry: the default roster is codex only" "$(slugs "$TMP/run-ship/critics.run.json")" "codex"
eq "run: one ledger row" "$(grep -c . "$TMP/run-ledger.jsonl" 2>/dev/null)" "1"
eq "run: --model reaches the row" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["model"])' "$TMP/run-ledger.jsonl")" "$CODEX_MODEL"
eq "provenance: a sweep through another panel than the tree's is not decision-eligible" \
  "$(python3 -c 'import json,sys; m=json.loads(open(sys.argv[1]).readline())["meta"]; print(m["decision_eligible"], "sweep-unclean" in m["ineligibility_reasons"])' "$TMP/run-ledger.jsonl" 2>&1)" "False True"
eq "run: an empty review scores recall 0" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["metrics"]["codex.recall"])' "$TMP/run-ledger.jsonl")" "0.0"
eq "run: a sweep through a stub panel is stamped unclean" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clean"])' "$TMP/run1/swept.json" 2>&1)" "False"
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run-badmodel" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex --model gpt-6-astra >/dev/null 2>&1; rc=$?
eq "model_label_conflict: run.sh refuses a --model the roster does not run, before any panel call" "$rc:$(cat "$TMP/stublog/tiers")" "2:"
# run.sh refuses before any panel call when the lint fails.
mkdir -p "$TMP/badfix"; cp "$FIX"/case-*.patch "$TMP/badfix/"; printf '+# injected defect\n' >> "$TMP/badfix/case-05.patch"
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run2" --fixtures "$TMP/badfix" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run: a failing lint refuses the sweep" "$rc" "2"
eq "run: no panel call on a refused sweep" "$(cat "$TMP/stublog/tiers")" ""
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$HERE/.scratch-probe" \
  bash "$RUN" --out "$TMP/run3" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
rmdir "$HERE/.scratch-probe" 2>/dev/null
eq "run: a scratch inside a checkout refuses the sweep" "$rc" "2"
eq "run: no panel call from a scratch inside a checkout" "$(cat "$TMP/stublog/tiers")" ""
timeout 10 bash "$RUN" --out >/dev/null 2>&1; rc=$?
eq "run: an option missing its value is a usage error, not a hang" "$rc" "2"
: > "$TMP/stublog/tiers"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/run4" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex --only "case-01,case-99" >/dev/null 2>&1; rc=$?
eq "run: an --only id the key lacks refuses the sweep" "$rc" "2"
eq "run: no panel call for a mixed valid/unknown --only" "$(cat "$TMP/stublog/tiers")" ""
CODEX_EFFORT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["panel"][0]["effort"])' "$OM/critics.run.json")"
CODEX_PROVIDER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["panel"][0]["route_provider"])' "$OM/critics.run.json")"
creq() { python3 -c 'import json,sys
v=[c for c in json.load(open(sys.argv[1] + "/run-manifest.json"))["critics"] if c["slug"] == sys.argv[2]][0]
for k in sys.argv[3:]: v=v[k]
print(json.dumps(v, sort_keys=True))' "$@" 2>&1; }
pdir() { mkdir -p "$TMP/$1"; cp "$TMP/stub-panel.sh" "$TMP/$1/stub-panel.sh"; }
fixed_launcher() {
  pdir "$1"; printf '%s\n' "$2" > "$TMP/$1/answer"; printf '%s\n' "${3:-0}" > "$TMP/$1/rc"
  cat > "$TMP/$1/critic-first-pass.sh" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
cat "$d/answer"
exit "$(cat "$d/rc")"
EOF
}
prun() {
  local d="$1" o="$2"; shift 2
  : > "$TMP/stublog/tiers"
  STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/$d/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
    bash "$RUN" --out "$TMP/$o" --fixtures "$FIX" --key "$KEY" --no-ledger --only case-01 "$@" >"$TMP/$o.txt" 2>&1
}
called() { if [ -s "$TMP/stublog/tiers" ]; then echo called; else echo never; fi; }
regmod() { python3 -c 'import json,sys
reg=json.load(open(sys.argv[1]))
for r in reg["panel"]:
    if r["slug"] == "codex": exec(sys.argv[3])
json.dump(reg, open(sys.argv[2], "w"))' "$HERE/../../cr/critics.json" "$TMP/$1" "$2"; }
eq "request: critics.run.json has no top-level claude_floor key, with a base registry that holds one" \
  "$(python3 -c 'import json,sys; print("claude_floor" in json.load(open(sys.argv[1])), "claude_floor" in json.load(open(sys.argv[2])))' "$HERE/../../cr/critics.json" "$TMP/run1/critics.run.json" 2>&1)" "True False"
eq "request: the manifest is version 2 and each critic has requested model, provider, handed_provider, effort and a null path" \
  "$(mget "$TMP/run1" v):$(creq "$TMP/run1" codex requested)" \
  "2:{\"effort\": \"$CODEX_EFFORT\", \"handed_provider\": \"$CODEX_PROVIDER\", \"model\": \"$CODEX_MODEL\", \"path\": null, \"provider\": \"$CODEX_PROVIDER\"}"
eq "request: a version 2 critic row holds tier from the run roster and none of provider, requested_model, requested_effort, resolved_model, resolved_effort, cli_version" \
  "$(python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))["critics"][0]; print(sorted(c), c.get("tier"))' "$TMP/run1/run-manifest.json" 2>&1)" \
  "['requested', 'responding_models', 'slug', 'tier'] paid"
pdir nolaunch; prun nolaunch rq-nolaunch --critics codex; rc=$?
eq "request: a stand-in panel with no critic-first-pass.sh beside it exits 2 naming the path looked for and the stub panel is never called" \
  "$rc:$(grep -c -F "$TMP/nolaunch/critic-first-pass.sh" "$TMP/rq-nolaunch.txt"):$(called)" "2:1:never"
fixed_launcher beside "{\"path\":\"hermes\",\"provider\":\"zz-provider\",\"profile\":\"default\",\"effort\":\"$CODEX_EFFORT\"}"
CRITIC_FIRST_PASS="$TMP/no-such-first-pass" prun beside rq-beside --critics codex; rc=$?
eq "request: the pre-flight asks the launcher beside the panel, not the runner's own" "$rc:$(creq "$TMP/rq-beside" codex requested provider)" '0:"zz-provider"'
regmod base-listing.json 'r["provider"]="zz-listing"'
CRITICS_BASE_JSON="$TMP/base-listing.json" prun . rq-listing --critics codex; rc=$?
eq "request: for a roster row whose provider and route_provider differ, handed_provider is the route_provider and the --check listing's value appears nowhere in the manifest" \
  "$rc:$(creq "$TMP/rq-listing" codex requested handed_provider):$(grep -c zz-listing "$TMP/rq-listing/run-manifest.json")" "0:\"$CODEX_PROVIDER\":0"
regmod base-noroute.json 'r.pop("route_provider"); r["provider"]="zz-own"'
CRITICS_BASE_JSON="$TMP/base-noroute.json" prun . rq-noroute --critics codex; rc=$?
eq "request: for a row with no route_provider, handed_provider is empty and requested.provider is the row's provider" \
  "$rc:$(creq "$TMP/rq-noroute" codex requested handed_provider):$(creq "$TMP/rq-noroute" codex requested provider)" '0:"":"zz-own"'
pdir realcfp; printf '#!/usr/bin/env bash\nexec bash "%s" "$@"\n' "$HERE/../../cr/critic-first-pass.sh" > "$TMP/realcfp/critic-first-pass.sh"
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"].append({"slug":"claude","model":"claude-opus-5-5","provider":"claude-api","route_provider":"claude-api","tier":"paid","mode":"advisory","effort":"minimal"}); json.dump(reg, open(sys.argv[2], "w"))' \
  "$HERE/../../cr/critics.json" "$TMP/base-claude-minimal.json"
CRITICS_BASE_JSON="$TMP/base-claude-minimal.json" prun realcfp rq-coerce --allow-claude-api --critics claude; rc=$?
eq "request: the pre-flight refuses, before the stub panel is called, a Claude row whose level the launcher would coerce" \
  "$rc:$(grep -c -E 'claude.*minimal.*medium' "$TMP/rq-coerce.txt"):$(called)" "2:1:never"
fixed_launcher ex5 '' 5; prun ex5 rq-ex5 --critics codex; rc=$?
eq "request: a roster row the launcher answers with exit 5 is refused with exit 2 naming the slug and the exit code, and the stub panel is never called" \
  "$rc:$(grep -c -E 'codex.*exit 5' "$TMP/rq-ex5.txt"):$(called)" "2:1:never"
fixed_launcher notjson 'not json'; prun notjson rq-notjson --critics codex; rc=$?
eq "request: a launcher that exits 0 with an answer that is not JSON is refused with exit 2 naming the slug, and the stub panel is never called" \
  "$rc:$(grep -c 'answer for critic codex' "$TMP/rq-notjson.txt"):$(called)" "2:1:never"
fixed_launcher nopath "{\"provider\":\"$CODEX_PROVIDER\",\"profile\":\"default\",\"effort\":\"$CODEX_EFFORT\"}"
prun nopath rq-nopath --critics codex; rc=$?
eq "request: a launcher whose answer holds the row's effort and no path is refused with exit 2 naming the slug, and the stub panel is never called" \
  "$rc:$(grep -c 'answer for critic codex' "$TMP/rq-nopath.txt"):$(called)" "2:1:never"
fixed_launcher nullprof "{\"path\":\"claude-cli\",\"provider\":\"$CODEX_PROVIDER\",\"profile\":null,\"effort\":\"$CODEX_EFFORT\"}"
prun nullprof rq-nullprof --critics codex; rc=$?
fixed_launcher emptyprof "{\"path\":\"hermes\",\"provider\":\"$CODEX_PROVIDER\",\"profile\":\"\",\"effort\":\"$CODEX_EFFORT\"}"
prun emptyprof rq-emptyprof --critics codex; rc2=$?
eq "request: an answer whose profile is null is accepted, and one whose profile is an empty string is refused before the stub panel is called" \
  "$rc:$rc2:$(called)" "0:2:never"
prun . rq-pathbad --critics codex --path codex=claude-cli; rc=$?
eq "request: --path codex=claude-cli exits 2 naming both paths and the stub panel is never called" \
  "$rc:$(grep -c -E 'claude-cli.*hermes' "$TMP/rq-pathbad.txt"):$(called)" "2:1:never"
prun . rq-pathslug --critics codex --path zz-slug=hermes; rc=$?
eq "request: --path for a slug outside the roster exits 2 and the stub panel is never called" \
  "$rc:$(grep -c 'zz-slug' "$TMP/rq-pathslug.txt"):$(called)" "2:1:never"
prun . rq-pathpaired --critics codex --path codex=hermes --paired HEAD; rc=$?
eq "request: --path with --paired exits 2 with a message naming both flags and the stub panel is never called" \
  "$rc:$(grep -c -E -- '--path.*--paired' "$TMP/rq-pathpaired.txt"):$(called)" "2:1:never"
fixed_launcher pfmiss "{\"path\":\"hermes\",\"provider\":\"$CODEX_PROVIDER\",\"profile\":\"himmel_agent\",\"profile_passed\":\"default\",\"effort\":\"$CODEX_EFFORT\"}"
prun pfmiss rq-pfmiss --critics codex; rc=$?
pf_called="$(called)"
fixed_launcher pfhold "{\"path\":\"hermes\",\"provider\":\"$CODEX_PROVIDER\",\"profile\":\"himmel_agent\",\"profile_passed\":\"himmel_agent\",\"effort\":\"$CODEX_EFFORT\"}"
prun pfhold rq-pfhold --critics codex; rc2=$?
eq "request: HIMMEL-12100 an answer that asks profile himmel_agent and passes default exits 2 with 'no panel call made' and the stub panel is never called; one that passes the asked profile is accepted" \
  "$rc:$(grep -c -E 'himmel_agent.*pass default.*no panel call made' "$TMP/rq-pfmiss.txt"):$pf_called:$rc2" "2:1:never:0"
mkdir -p "$TMP/hh-none" "$TMP/hh-has/profiles/himmel_agent"
HERMES_HOME="$TMP/hh-none" prun realcfp rq-pfreal-miss --critics codex; rc=$?
eq "request: HIMMEL-12100 the real launcher with the himmel_agent profile absent from the hermes home is refused with exit 2 before the stub panel is called" \
  "$rc:$(grep -c -E 'himmel_agent.*pass default.*no panel call made' "$TMP/rq-pfreal-miss.txt"):$(called)" "2:1:never"
HERMES_HOME="$TMP/hh-has" prun realcfp rq-pfreal-has --critics codex; rc=$?
eq "request: HIMMEL-12100 the real launcher with the himmel_agent profile under the hermes home is accepted" "$rc" "0"
prun . rq-pathtwice --critics codex --path codex=hermes --path codex=claude-cli; rc=$?
eq "request: two --path pins for one critic exit 2 naming the slug and the stub panel is never called" \
  "$rc:$(grep -c -E 'codex twice.*no panel call made' "$TMP/rq-pathtwice.txt"):$(called)" "2:1:never"
regmod base-noeffort.json 'r.pop("effort")'
CRITICS_BASE_JSON="$TMP/base-noeffort.json" prun . rq-noeffort --critics codex; rc=$?
eq "request: a roster row with no effort is refused with exit 2 naming the slug and the stub panel is never called" \
  "$rc:$(grep -c 'critic codex has no effort' "$TMP/rq-noeffort.txt"):$(called)" "2:1:never"
mkdir -p "$TMP/four/fixtures"
FOUR="$(python3 -c 'import json,sys
k=json.load(open(sys.argv[1])); pairs={}
for c, v in k["cases"].items(): pairs.setdefault(v["pair"], []).append(c)
cls=lambda p: {d["class"] for c in pairs[p] for d in k["cases"][c].get("defects", [])}
half=lambda p, h: k["cases"][pairs[p][0]]["split"] == h
a, b = [(a, b) for a in sorted(pairs) for b in sorted(pairs) if half(a, "open") and half(b, "sealed") and len(cls(a) | cls(b)) == 1][0]
ids=sorted(pairs[a] + pairs[b]); k["cases"]={c: k["cases"][c] for c in ids}
json.dump(k, open(sys.argv[2], "w")); print(" ".join(ids))' "$KEY" "$TMP/four/seeds.json")"
for c in $FOUR; do cp "$FIX/$c.patch" "$TMP/four/fixtures/"; done
F1="${FOUR%% *}"; rm -f "$TMP/stublog/calls"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
  bash "$RUN" --out "$TMP/rq-four" --fixtures "$TMP/four/fixtures" --key "$TMP/four/seeds.json" --no-ledger --critics codex --only "$F1" >/dev/null 2>&1; rc=$?
eq "request: a four-file set swept with --critics codex and --only one case calls the stub panel once, leaves that case's .launches/1 and no other .launches directory, and its critics.run.json holds the codex row alone" \
  "$rc:$(echo "$FOUR" | wc -w | tr -d ' '):$(wc -l < "$TMP/stublog/calls" | tr -d ' '):$(find "$TMP/rq-four" -name '*.launches' | sed 's|.*/||' | tr '\n' ' '):$(find "$TMP/rq-four/$F1.launches" ! -path "$TMP/rq-four/$F1.launches" | sed 's|.*/||' | tr '\n' ' '):$(slugs "$TMP/rq-four/critics.run.json")" \
  "0:4:1:$F1.launches :1 :codex"
CRITIC_LAUNCH_RECEIPTS="$TMP/elsewhere" prun . rq-inherit --critics codex; rc=$?
eq "request: the stub panel sees CRITIC_LAUNCH_RECEIPTS under the outputs dir when the caller exported another value, and the stamp accepts the sweep" \
  "$rc:$(cat "$TMP/stublog/receipts"):$([ -e "$TMP/elsewhere" ] && echo made || echo none)" "0:$TMP/rq-inherit/case-01.launches/1:none"
CR_CRITIC_PROFILE=zz prun . rq-profile --critics codex; rc=$?; c1="$(called)"
CR_CLAUDE_CRITIC_EFFORT=high prun . rq-cleffort --critics codex; rc2=$?
eq "request: a sweep with CR_CRITIC_PROFILE set is refused by the stamp with the same message shape as one with CR_CLAUDE_CRITIC_EFFORT set" \
  "$rc:$(grep -c 'the environment carries execution settings the run manifest cannot record: CR_CRITIC_PROFILE' "$TMP/rq-profile.txt"):$c1:$rc2:$(grep -c 'the environment carries execution settings the run manifest cannot record: CR_CLAUDE_CRITIC_EFFORT' "$TMP/rq-cleffort.txt"):$(called)" \
  "2:1:never:2:1:never"
regmod base-zz.json 'r["effort"]="zz-level"'
fixed_launcher zz "{\"path\":\"zz-path\",\"provider\":\"$CODEX_PROVIDER\",\"profile\":\"default\",\"effort\":\"zz-level\"}"
CRITICS_BASE_JSON="$TMP/base-zz.json" prun zz rq-zz --critics codex --path codex=zz-path; rc=$?
eq "I4 Test: a path name and an effort level the repo has never held pass through run.sh" \
  "$rc:$(called):$(creq "$TMP/rq-zz" codex requested effort):$(creq "$TMP/rq-zz" codex requested path)" '0:called:"zz-level":"zz-path"'
# run.sh --delta: a delta case reaches the panel as diff = the fix delta, context = the round-1 diff then the delta.
cat > "$TMP/stub-delta-panel.sh" <<'EOF'
#!/usr/bin/env bash
ctx=""
id="$(basename "$(pwd)")"
# Like the real panel, refuse an option it does not know; the suite counts the refusals.
while [ $# -gt 0 ]; do
  case "$1" in
    --context-file) ctx="$2"; shift 2 ;;
    *) echo "stub panel: unknown option $1" >&2; echo "$1" >> "$STUB_LOG_DIR/$id.argerr"; exit 2 ;;
  esac
done
cat > "$STUB_LOG_DIR/$id.stdin"
[ -z "$ctx" ] || cp "$ctx" "$STUB_LOG_DIR/$id.ctx"
printf '%s\n' "$(ls -A | tr '\n' ' ')" > "$STUB_LOG_DIR/$id.cwd"
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
DL="$TMP/dlog"; rm -rf "$DL"; mkdir -p "$DL"
STUB_LOG_DIR="$DL" REVIEW_PANEL_CMD="$TMP/stub-delta-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-d" \
  bash "$RUN" --out "$TMP/rund" --fixtures "$FIXD" --key "$KEYD" --delta --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run --delta: exit 0 on a stub panel" "$rc" "0"
eq "run --delta: only the 10 delta cases are swept" \
  "$(find "$TMP/rund" -name 'delta-*.md' | wc -l | tr -d ' '):$(find "$TMP/rund" -name 'case-*.md' | wc -l | tr -d ' ')" "10:0"
eq "run --delta: the panel's stdin is the fix delta" "$(cmp -s "$DL/delta-07.stdin" "$FIXD/delta-07.delta.patch" && echo same)" "same"
eq "run --delta: the context is the round-1 diff then the delta" \
  "$(cat "$FIXD/delta-07.patch" "$FIXD/delta-07.delta.patch" | cmp -s - "$DL/delta-07.ctx" && echo same)" "same"
eq "run --delta: the critic's directory holds the diff and the context only" "$(cat "$DL/delta-07.cwd")" "context.patch diff.patch "
eq "run --delta: a clean delta twin is fed the same way" "$(cmp -s "$DL/delta-02.stdin" "$FIXD/delta-02.delta.patch" && echo same)" "same"
eq "run --delta: run.sh passes the panel no option it does not know" "$(find "$DL" -name '*.argerr' | wc -l | tr -d ' ')" "0"
eq "run --delta: the sweep is stamped a subset" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clean"])' "$TMP/rund/swept.json" 2>&1)" "False"
# The bundle hash covers a delta transcript: editing one output changes it.
h_before="$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; print(score.outputs_sha256(sys.argv[2]))' "$HERE" "$TMP/rund")"
printf 'edited\n' >> "$TMP/rund/delta-07.md"
h_after="$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; print(score.outputs_sha256(sys.argv[2]))' "$HERE" "$TMP/rund")"
eq "outputs_sha256: a changed delta transcript changes the bundle hash" "$([ -n "$h_before" ] && [ "$h_before" != "$h_after" ] && echo differs || echo same)" "differs"
# A full sweep (no --delta) feeds delta cases the same way and every other case its plain diff.
rm -rf "$DL"; mkdir -p "$DL"
STUB_LOG_DIR="$DL" REVIEW_PANEL_CMD="$TMP/stub-delta-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-f" \
  bash "$RUN" --out "$TMP/runf" --fixtures "$FIXD" --key "$KEYD" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run (full): exit 0 with delta cases in the set" "$rc" "0"
eq "run (full): one output per case, delta cases included" "$(find "$TMP/runf" -name '*.md' | wc -l | tr -d ' ')" "34"
eq "run (full): a delta case is still fed its delta" "$(cmp -s "$DL/delta-07.stdin" "$FIXD/delta-07.delta.patch" && echo same)" "same"
eq "run (full): a plain case is fed its diff with no context" \
  "$(cmp -s "$DL/case-01.stdin" "$FIXD/case-01.patch" && echo same):$([ -e "$DL/case-01.ctx" ] && echo ctx || echo none)" "same:none"
eq "run (full): run.sh passes the panel no option it does not know" "$(find "$DL" -name '*.argerr' | wc -l | tr -d ' ')" "0"
# --delta refuses before any panel call when it cannot name delta cases.
rm -rf "$DL"; mkdir -p "$DL"
STUB_LOG_DIR="$DL" REVIEW_PANEL_CMD="$TMP/stub-delta-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-d" \
  bash "$RUN" --out "$TMP/rund2" --fixtures "$FIXD" --key "$KEYD" --delta --only delta-07 --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run --delta: exclusive with --only" "$rc" "2"
STUB_LOG_DIR="$DL" REVIEW_PANEL_CMD="$TMP/stub-delta-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-d" \
  bash "$RUN" --out "$TMP/rund3" --fixtures "$TMP/syn/fixtures" --key "$TMP/syn/seeds.json" --delta --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run --delta: a key with no delta case refuses the sweep" "$rc" "2"
eq "run --delta: no panel call on either refusal" "$(find "$DL" -type f | wc -l | tr -d ' ')" "0"
JD="$TMP/jobs"; mkdir -p "$JD"; stub_launcher "$JD"
cat > "$JD/stub.sh" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
d="$JOBS_DIR"; cid="$(basename "$(pwd)")"
echo "$cid" >> "$d/order"
if [ -e "$d/dirty-check" ] && [ ! -e "$d/calls-$cid" ]; then
  for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop .admit-lock; do
    [ ! -e "$JOBS_OUT/$f" ] || echo "$cid $f" >> "$d/dirty-seen"
  done
fi
echo x >> "$d/calls-$cid"
n="$(wc -l < "$d/calls-$cid" | tr -d ' ')"
count() { ls "$d/inflight" 2>/dev/null | wc -l | tr -d ' '; }
if [ -e "$d/barrier" ]; then
  mkdir -p "$d/inflight"; echo "$$" > "$d/inflight/$$"
  c="$(count)"; echo "$c" >> "$d/counts"; i=0
  while [ "$c" -lt 3 ] && [ ! -e "$d/released" ] && [ "$i" -lt 100 ]; do
    sleep 0.1; i=$((i + 1)); c="$(count)"; echo "$c" >> "$d/counts"
  done
  if [ "$c" -ge 3 ]; then : > "$d/released"; elif [ ! -e "$d/released" ]; then : > "$d/released"; : > "$d/timed-out"; fi
  sleep 2
  count >> "$d/counts"
  rm -f "$d/inflight/$$"
fi
[ ! -f "$d/delay-$cid" ] || sleep "$(cat "$d/delay-$cid")"
if [ -e "$d/hold-$cid" ]; then
  : > "$d/waiting-$cid-$n"; i=0
  while [ ! -e "$d/go-$cid-$n" ] && [ "$i" -lt 400 ]; do sleep 0.1; i=$((i + 1)); done
fi
[ ! -e "$d/stop-first" ] || [ "$n" -gt 1 ] || : > "$JOBS_OUT/.admit-stop"
if [ -e "$d/hang" ]; then
  timeout 60 sleep 60 & tp=$!  # gnu-ok: the stub reproduces the critics' own timeout process group
  sp=""; i=0
  while [ -z "$sp" ] && [ "$i" -lt 100 ]; do sp="$(pgrep -P "$tp" | head -1)"; [ -n "$sp" ] || sleep 0.1; i=$((i + 1)); done
  echo "$sp" > "$d/sleep-$cid"
  wait "$tp"
fi
if [ -e "$d/stubborn" ]; then
  bash -c 'trap "" TERM; echo $$ > "$1"; while :; do sleep 1; done' _ "$d/stubborn-$cid" &
  wait
fi
want=0; [ ! -f "$d/refuse-$cid" ] || want="$(cat "$d/refuse-$cid")"
[ ! -f "$d/refuse-all" ] || want="$(cat "$d/refuse-all")"
resp=2
if [ "$n" -le "$want" ]; then
  echo 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op' >&2
  resp=$((resp - 1))
else
  echo 'panel-availability: claude ok responding-model(claude-opus-5-5)' >&2
fi
if [ -f "$d/http-$cid" ]; then
  echo 'panel-availability: codex unavailable (rc=1) reason=http-4xx' >&2; resp=$((resp - 1))
else
  echo 'panel-availability: codex ok responding-model(gpt-6.2-sol)' >&2
fi
[ ! -e "$d/mark-launches" ] || echo "$n" > "$CRITIC_LAUNCH_RECEIPTS/mark"
[ ! -f "$d/exit-$cid" ] || exit "$(cat "$d/exit-$cid")"
printf '# Critic Panel Review (%s/2 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$resp"
EOF
jstate() { local n="$1"; shift; mkdir -p "$JD/$n"; local f; for f in "$@"; do : > "$JD/$n/$f"; done; }
jfile() { mkdir -p "$JD/$1"; printf '%s\n' "$3" > "$JD/$1/$2"; }
jrun() {
  local n="$1"; shift
  mkdir -p "$JD/$n"
  JOBS_DIR="$JD/$n" JOBS_OUT="$JD/$n-out" REVIEW_PANEL_CMD="$JD/stub.sh" REVIEW_PANEL_SCRATCH="$JD/$n-scratch" \
    REVIEW_PANEL_ADMIT_BACKOFF_SECS="${JB-0}" \
    bash "$RUN" --out "$JD/$n-out" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex,claude --allow-claude-api "$@" >"$JD/$n.log" 2>&1
}
peak() { sort -n "$JD/$1/counts" 2>/dev/null | tail -1; }
nfiles() { local n=0 f; for f in "$@"; do [ ! -e "$f" ] || n=$((n + 1)); done; echo "$n"; }
ONLY5="case-01,case-02,case-03,case-04,case-05"
ONLY3="case-01,case-02,case-03"
jstate t1 barrier; jrun t1 --only "$ONLY5" --jobs 3; rc=$?
eq "jobs T1: --jobs 3 over 5 cases exits 0, peak exactly 3, the barrier never timed out" \
  "$rc:$(peak t1):$([ -e "$JD/t1/timed-out" ] && echo timed-out || echo ok)" "0:3:ok"
jstate t1b barrier released; jrun t1b --only "$ONLY3" --jobs 1; rc=$?
eq "jobs T1b: --jobs 1 keeps one case in flight" "$rc:$(peak t1b)" "0:1"
for bad in '' 0 5 x -1 02; do
  jstate t3; rm -f "$JD/t3/order"; jrun t3 --only case-01 --jobs "$bad"; rc=$?
  eq "jobs T3: --jobs '$bad' exits 2 with the K message and no panel call" \
    "$rc:$(grep -c -e '--jobs needs an integer from 1 to 4' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
done
jstate t3; jrun t3 --only case-01 --jobs; rc=$?
eq "jobs T3: --jobs with no value exits 2 and makes no panel call" "$rc:$(grep -c -e '--jobs needs' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
for badb in x 301 -1 1.5; do
  jstate t3; rm -f "$JD/t3/order"; JB="$badb" jrun t3 --only case-01 --jobs 2; rc=$?
  eq "jobs T3: a back-off of '$badb' under --jobs exits 2 with the B message and no panel call" \
    "$rc:$(grep -c -e 'REVIEW_PANEL_ADMIT_BACKOFF_SECS needs an integer from 0 to 300' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
done
jstate t2 barrier released; mkdir -p "$JD/t2-out"; printf 'stale\n' > "$JD/t2-out/admission-reruns.log"
REVIEW_PANEL_JOBS=3 jrun t2 --only "$ONLY3"; rc=$?
eq "jobs T2: no --jobs: exit 0, peak 1, the cases ran in case order" "$rc:$(peak t2):$(tr '\n' ' ' < "$JD/t2/order")" "0:1:case-01 case-02 case-03 "
eq "jobs T2: no --jobs: a stale admission-reruns.log is gone from the bundle" "$([ -e "$JD/t2-out/admission-reruns.log" ] && echo present || echo gone)" "gone"
eq "jobs T2: no --jobs: neither REVIEW_PANEL_* name is recorded as an override" "$(mget "$JD/t2-out" protocol/overrides)" '{"CRITIC_PARALLEL": "1"}'
jstate t4; jfile t4 delay-case-01 3; jfile t4 delay-case-02 1; jfile t4 delay-case-03 2; jfile t4 delay-case-04 1; jfile t4 exit-case-04 1
jrun t4 --only "$ONLY5" --jobs 3; rc=$?
eq "jobs T4: --jobs 3 exits 0 and every case has its .md, .err and .rc" \
  "$rc:$(nfiles "$JD"/t4-out/case-0[1-5].md "$JD"/t4-out/case-0[1-5].err "$JD"/t4-out/case-0[1-5].rc)" "0:15"
eq "jobs T4: the slowest case is scored as performed, the failing one is the only unscored" "$(jget "$JD/t4-out/scores.json" unscored)" '["case-04"]'
eq "jobs T4: every .rc is no newer than scores.json" \
  "$(python3 -c 'import os,sys; d=sys.argv[1]; s=os.stat(d+"/scores.json").st_mtime_ns; print(all(os.stat(d+"/case-0%d.rc" % i).st_mtime_ns <= s for i in range(1, 6)))' "$JD/t4-out")" "True"
jstate t4b dirty-check; mkdir -p "$JD/t4b-out/.admit-lock"
for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop; do printf 'stale\n' > "$JD/t4b-out/$f"; done
jrun t4b --only "$ONLY3" --jobs 2; rc=$?
eq "jobs T4b: a dirty out dir: no stub call saw an old admit file, and none is left" \
  "$rc:$([ -e "$JD/t4b/dirty-seen" ] && echo seen || echo clean):$(nfiles "$JD"/t4b-out/admission-reruns.log "$JD"/t4b-out/.admit-*)" "0:clean:0"
calls() { wc -l < "$JD/$1/calls-$2" 2>/dev/null | tr -d ' '; }
rlog() { cat "$JD/$1-out/admission-reruns.log" 2>/dev/null; }
jstate t4c dirty-check; jfile t4c refuse-case-01 1; mkdir -p "$JD/t4c-out/.admit-lock"
for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop; do printf 'stale\n' > "$JD/t4c-out/$f"; done
jrun t4c --only case-01 --jobs 2; rc=$?
eq "jobs T4b: a dirty out dir still re-runs a refused case, once, and logs it" \
  "$rc:$(calls t4c case-01):$(rlog t4c | wc -l | tr -d ' '):$([ -e "$JD/t4c/dirty-seen" ] && echo seen || echo clean)" "0:2:1:clean"
jstate t5; jfile t5 refuse-case-01 1; jstate t5 http-case-02
jrun t5 --only case-01,case-02 --jobs 2; rc=$?
eq "jobs T5: the refused case ran twice and its final .err has no refusal, the http case ran once" \
  "$rc:$(calls t5 case-01):$(calls t5 case-02):$(grep -c SKIPPED-FLEET "$JD/t5-out/case-01.err")" "0:2:1:0"
jstate tl mark-launches; jfile tl refuse-case-01 1
jrun tl --only case-01 --jobs 1; rc=$?
eq "request: a second panel call for a refused case writes into directory 2 and directory 1 keeps its files" \
  "$rc:$(cat "$JD/tl-out/case-01.launches/1/mark" 2>/dev/null):$(cat "$JD/tl-out/case-01.launches/2/mark" 2>/dev/null):$([ -e "$JD/tl-out/case-01.launches/3" ] && echo extra || echo none)" "0:1:2:none"
eq "jobs T5: the log holds one line, in the D2 shape" \
  "$(rlog t5 | wc -l | tr -d ' '):$(rlog t5 | grep -c -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z case-01 attempt 1 refused-at-cap claude$')" "1:1"
jstate t7; jfile t7 refuse-case-01 99
jrun t7 --only case-01,case-02,case-03 --jobs 1; rc=$?
eq "jobs T7: a case refused every time ran 3 times, the run exits 0, the log ends with final" \
  "$rc:$(calls t7 case-01):$(rlog t7 | tail -1 | grep -c -E 'case-01 attempt 3 refused-at-cap claude final$'):$(cat "$JD/t7-out/case-01.rc")" "0:3:1:0"
eq "jobs T7: one final does not trip the breaker, and an unrefused case after it empties the streak" \
  "$([ -e "$JD/t7-out/.admit-breaker" ] && echo latched || echo open):$(wc -c < "$JD/t7-out/.admit-final-streak" | tr -d ' ')" "open:0"
jstate t8; jfile t8 refuse-all 99
jrun t8 --only "$ONLY5" --jobs 1; rc=$?
eq "jobs T8: every case refused, --jobs 1: the first 3 cases ran 3 times, the rest once" \
  "$rc:$(calls t8 case-01)$(calls t8 case-02)$(calls t8 case-03)$(calls t8 case-04)$(calls t8 case-05)" "0:33311"
eq "jobs T8: one breaker line, and the latch file" "$(rlog t8 | grep -c ' breaker: '):$([ -e "$JD/t8-out/.admit-breaker" ] && echo latched)" "1:latched"
jstate t8a; jfile t8a refuse-all 99
for c in 1 2 3 4 5 6; do jfile t8a delay-case-0$c 1; done
jrun t8a --only case-01,case-02,case-03,case-04,case-05,case-06 --jobs 2; rc=$?
tot=0; for c in 1 2 3 4 5 6; do tot=$((tot + $(calls t8a case-0$c))); done
eq "jobs T8b: --jobs 2, 6 cases all refused: at most (3 + K - 1) x 2 = 8 extra calls, one breaker line" \
  "$rc:$([ $((tot - 6)) -le 8 ] && echo bounded):$(rlog t8a | grep -c ' breaker: ')" "0:bounded:1"
eq "jobs T8b: after the breaker line only cases that already passed their check log anything" \
  "$(python3 -c 'import sys
L = open(sys.argv[1]).read().splitlines()
cid = lambda l: l.split()[0] if " breaker: " in l or " lock busy" in l else l.split()[1]
b = [i for i, l in enumerate(L) if " breaker: " in l][0]
print({cid(l) for l in L[b + 1:]} <= {cid(l) for l in L[:b]})' "$JD/t8a-out/admission-reruns.log")" "True"
jdrive() {
  local n="$1" ev i; shift
  for ev in "$@"; do
    i=0; while [ ! -e "$JD/$n/waiting-${ev%%:*}-${ev##*:}" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
    : > "$JD/$n/go-${ev%%:*}-${ev##*:}"
  done
}
jstate t8b
for c in 1 2 3 4 5 6 7; do jstate t8b hold-case-0$c; done
for c in 1 3 4 5 7; do jfile t8b refuse-case-0$c 99; done
jrun t8b --only case-01,case-02,case-03,case-04,case-05,case-06,case-07 --jobs 2 & jp=$!
t8b_log="$JD/t8b-out/admission-reruns.log"; t8b_streak="$JD/t8b-out/.admit-final-streak"
jwaitlog() { local i=0; while ! grep -q -e "$1" "$t8b_log" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done; }
jwaitempty() { local i=0; while { [ ! -e "$t8b_streak" ] || [ -s "$t8b_streak" ]; } && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done; }
jdrive t8b case-01:1 case-01:2 case-01:3
jwaitlog "case-01 attempt 3"
jdrive t8b case-02:1
jwaitempty
jdrive t8b case-03:1 case-03:2 case-03:3
jwaitlog "case-03 attempt 3"
jdrive t8b case-04:1 case-04:2 case-04:3
jwaitlog "case-04 attempt 3"
jdrive t8b case-05:1 case-05:2 case-05:3
jwaitlog " breaker: "
jdrive t8b case-06:1
jwaitempty
jdrive t8b case-07:1
wait "$jp"; rc=$?
eq "jobs T8b: interleaved: an unrefused case resets the streak, the third final in a row latches, a later unrefused case never un-latches" \
  "$rc:$(for c in 1 2 3 4 5 6 7; do printf '%s' "$(calls t8b case-0$c)"; done):$(rlog t8b | grep -c ' breaker: '):$([ -e "$JD/t8b-out/.admit-breaker" ] && echo latched):$(wc -c < "$JD/t8b-out/.admit-final-streak" | tr -d ' ')" "0:3133311:1:latched:0"
jstate q4 stop-first; jfile q4 refuse-case-01 99
jrun q4 --only case-01 --jobs 1; rc=$?
eq "jobs Q4: a stop marker made during the first call ends the case: one call, no re-run logged" "$rc:$(calls q4 case-01):$(rlog q4 | wc -l | tr -d ' ')" "0:1:0"
jstate t4d hold-case-03
jrun t4d --only "$ONLY3" --jobs 3 & jp=$!
i=0; while [ ! -e "$JD/t4d/waiting-case-03-1" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
sleep 2
eq "jobs T4: while the last case is still running the scorer has not started" \
  "$(jget "$JD/t4d-out/swept.json" rechecked):$([ -e "$JD/t4d-out/scores.json" ] && echo scored || echo none)" "false:none"
: > "$JD/t4d/go-case-03-1"; wait "$jp"; rc=$?
eq "jobs T4: once the last case ends the scorer runs" "$rc:$(jget "$JD/t4d-out/swept.json" rechecked):$([ -e "$JD/t4d-out/scores.json" ] && echo scored)" "0:true:scored"
cat > "$JD/spawn.py" <<'EOF'
import signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
open(sys.argv[1], "w").write(str(p.pid))
open(sys.argv[1] + ".rc", "w").write(str(p.wait()))
EOF
jspawn() {
  local n="$1" pf="$2"; shift 2
  mkdir -p "$JD/$n"; rm -f "$pf" "$pf.rc"
  JOBS_DIR="$JD/$n" JOBS_OUT="$JD/$n-out" REVIEW_PANEL_CMD="$JD/stub.sh" REVIEW_PANEL_SCRATCH="$JD/$n-scratch" REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 \
    python3 -I "$JD/spawn.py" "$pf" bash "$RUN" --out "$JD/$n-out" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex,claude --allow-claude-api "$@" >"$JD/$n.log" 2>&1 &
}
waitfile() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt "${2:-300}" ]; do sleep 0.1; i=$((i + 1)); done; [ -s "$1" ]; }
gone() { local i=0 p alive; for p in "$@"; do [ -n "$p" ] || return 1; done; while [ "$i" -lt 150 ]; do alive=0; for p in "$@"; do kill -0 "$p" 2>/dev/null && alive=1; done; [ "$alive" = 0 ] && return 0; sleep 0.1; i=$((i + 1)); done; return 1; }
for sig in TERM INT; do
  n9="t9-$sig"; jstate "$n9" hang
  jspawn "$n9" "$JD/$n9.pid" --only case-01,case-02 --jobs 2
  waitfile "$JD/$n9/sleep-case-01"; waitfile "$JD/$n9/sleep-case-02"; waitfile "$JD/$n9.pid"
  kill -"$sig" "$(cat "$JD/$n9.pid")"
  waitfile "$JD/$n9.pid.rc" 300
  want=143; [ "$sig" = INT ] && want=130
  eq "jobs T9: $sig to run.sh leaves no critic sleep alive and exits $want" \
    "$(cat "$JD/$n9.pid.rc" 2>/dev/null):$(gone "$(cat "$JD/$n9/sleep-case-01")" "$(cat "$JD/$n9/sleep-case-02")" && echo gone || echo alive)" "$want:gone"
done
jstate t9c stubborn
jspawn t9c "$JD/t9c.pid" --only case-01,case-02 --jobs 2
waitfile "$JD/t9c/stubborn-case-01"; waitfile "$JD/t9c/stubborn-case-02"; waitfile "$JD/t9c.pid"
kill -TERM "$(cat "$JD/t9c.pid")"
waitfile "$JD/t9c.pid.rc" 400
eq "jobs T9c: a child that ignores TERM under a parent that dies is killed too" \
  "$(cat "$JD/t9c.pid.rc" 2>/dev/null):$(gone "$(cat "$JD/t9c/stubborn-case-01")" "$(cat "$JD/t9c/stubborn-case-02")" && echo gone || echo alive)" "143:gone"
for f in "$JD"/t9c/stubborn-case-0?; do [ ! -s "$f" ] || kill -KILL "$(cat "$f")" 2>/dev/null; done
mkdir -p "$JD/t6"
SKIP_LINE='panel-availability: claude unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op'
printf 'run.sh: case-01\n%s\npanel-availability: codex ok responding-model(gpt-6.2-sol)\n' "$SKIP_LINE" > "$JD/t6/refused.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=10) reason=generic-rc-10: fleet-runtime: fleet-paused: the fleet is paused' > "$JD/t6/paused.err"
printf '%s\n' 'panel-availability: claude unavailable (timeout 240s) reason=timeout' > "$JD/t6/timeout.err"
printf '%s\n' 'panel-availability: codex unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: codex critic SKIPPED (api bank gate said SKIPPED-BANK: the bank is low) — clean no-op' > "$JD/t6/codex-skip.err"
printf '%s\n' 'critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op' > "$JD/t6/other-line.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=timeout: api bank gate said SKIPPED-FLEET' > "$JD/t6/wrong-reason.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped-x: api bank gate said SKIPPED-FLEET' > "$JD/t6/near-reason.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api bank gate said SKIPPED-FLEETS' > "$JD/t6/near-detail.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api bank gate said SKIPPED-BANK' > "$JD/t6/bank.err"
printf '\377\376 not utf-8\n' > "$JD/t6/binary.err"
: > "$JD/t6/empty.err"
capref() { python3 "$SCORE" cap-refused "$1" 2>/dev/null; echo "rc=$?"; }
eq "jobs T6: the 11-27 SKIPPED-FLEET line exits 0 and names the slug" "$(capref "$JD/t6/refused.err" | tr '\n' ' ')" "claude rc=0 "
for n in paused timeout codex-skip other-line wrong-reason near-reason near-detail bank binary empty; do
  eq "jobs T6: $n is not a cap refusal, exit 1 and no slug" "$(capref "$JD/t6/$n.err" | tr '\n' ' ')" "rc=1 "
done
eq "jobs T6: a missing file exits 2" "$(capref "$JD/t6/no-such.err" | tr '\n' ' ')" "rc=2 "
eq "jobs T6: a directory exits 2" "$(capref "$JD/t6" | tr '\n' ' ')" "rc=2 "
if [ "$(id -u)" != 0 ]; then
  cp "$JD/t6/refused.err" "$JD/t6/unreadable.err"; chmod 000 "$JD/t6/unreadable.err"
  eq "jobs T6: an unreadable file exits 2" "$(capref "$JD/t6/unreadable.err" | tr '\n' ' ')" "rc=2 "
  chmod 600 "$JD/t6/unreadable.err"
fi
V2_GOLDEN="fe83b7ede535e3b3589fb63eeef21926d8d4d7cc546dc504efe4c14cdf584348"
v2sha() { python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; print(score.bundle_sha256_v2(sys.argv[2]))' "$HERE" "$1"; }
outsha() { python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; print(score.outputs_sha256(sys.argv[2]))' "$HERE" "$1"; }
B2="$JD/b2"; rm -rf "$B2" "$B2-nodecoy"; cp -R "$FIX_ALL/bundle-v2" "$B2"; cp -R "$FIX_ALL/bundle-v2" "$B2-nodecoy"; rm -f "$B2-nodecoy/.admit-final-streak"
eq "jobs T11a: the committed bundle's v2 hash is the golden value of the base score.py" "$(v2sha "$B2")" "$V2_GOLDEN"
eq "jobs T11a: the .admit-final-streak decoy changes neither the v2 hash nor outputs_sha256" \
  "$(v2sha "$B2-nodecoy"):$(outsha "$B2-nodecoy")" "$(v2sha "$B2"):$(outsha "$B2")"
printf '2026-11-29T00:00:00Z case-01 attempt 1 refused-at-cap claude\n' > "$B2/admission-reruns.log"
V2_LOG="$(v2sha "$B2")"
eq "jobs T11a: adding admission-reruns.log changes the v2 hash" "$([ "$V2_LOG" != "$V2_GOLDEN" ] && echo moved)" "moved"
printf '2026-11-29T00:00:30Z case-01 attempt 2 refused-at-cap claude\n' >> "$B2/admission-reruns.log"
eq "jobs T11a: editing admission-reruns.log changes it again" "$([ "$(v2sha "$B2")" != "$V2_LOG" ] && echo moved)" "moved"
# A full sweep from a committed copy of this eval, whose own critic-panel.sh is the stub, stamps clean;
# the same sweep whose panel edits a CBS file mid-run is caught by run.sh's re-stamp after the loop.
BASE_REV=4a8c98b5aaee40fa3ae1420146595db3a672d220
ROOT="$(cd "$HERE/../../.." && pwd)"
BASE_TREE="$TMP/base-tree"; mkdir -p "$BASE_TREE"
base_ok=no
if env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$ROOT" cat-file -e "$BASE_REV^{commit}" 2>/dev/null; then
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$ROOT" archive "$BASE_REV" -- scripts/eval scripts/cr/critics.json scripts/lib/critics-config.sh scripts/lib/kill-tree.sh | tar -x -C "$BASE_TREE" && base_ok=yes
fi
eq "fixture repos: this clone holds the base commit $BASE_REV" "$base_ok" "yes"
fgit() { local d="$1"; shift; git -C "$d" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
fixture_repo() {
  local d="$1" s="$ROOT"
  if [ "$2" = base ]; then s="$BASE_TREE"; fi
  local e="$s/scripts/eval/review-panel"
  mkdir -p "$d/scripts/eval/review-panel/key" "$d/scripts/eval/review-panel/fixtures" "$d/scripts/eval/lib" "$d/scripts/cr" "$d/scripts/lib"
  cp "$e/run.sh" "$e/score.py" "$e/adjudication.py" "$e/cbs.txt" "$d/scripts/eval/review-panel/"
  cp "$s/scripts/lib/critics-config.sh" "$s/scripts/lib/kill-tree.sh" "$d/scripts/lib/"
  cp "$e/fixtures/"case-*.patch "$d/scripts/eval/review-panel/fixtures/"
  python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); k["cases"]={c: v for c, v in k["cases"].items() if c.startswith("case-")}; json.dump(k, open(sys.argv[2], "w"))' "$e/key/seeds.json" "$d/scripts/eval/review-panel/key/seeds.json"
  cp "$s/scripts/eval/lib/"*.py "$d/scripts/eval/lib/"; cp "$s/scripts/eval/feedback-rules.json" "$d/scripts/eval/"
  cp "$s/scripts/cr/critics.json" "$d/scripts/cr/critics.json"
  printf '#!/bin/sh\n' > "$d/scripts/cr/critic-x.sh"
  if [ "$3" = yes ]; then : > "$d/scripts/cr/stub-receipts"; fi
  cat > "$d/scripts/cr/critic-panel.sh" <<'EOF'
#!/usr/bin/env bash
cmp -s - diff.patch || exit 9
if [ -n "${STUB_PAR_LOG:-}" ]; then
  side="${0#*/trees/}"; printf '%s %s\n' "${side%%/*}" "${CRITIC_PARALLEL-unset}" >> "$STUB_PAR_LOG"
fi
if [ -n "${STUB_STORM_DIR:-}" ]; then
  side="${0#*/trees/}"; side="${side%%/*}"; cid="$(basename "$(pwd)")"
  while :; do bash -c 'sleep 60; :' & tp=$!; echo "$tp" >> "$STUB_STORM_DIR/pids-$side-$cid"; sleep 0.02; pgrep -P "$tp" >> "$STUB_STORM_DIR/pids-$side-$cid"; done
fi
if [ -n "${STUB_HANG_DIR:-}" ]; then
  side="${0#*/trees/}"; side="${side%%/*}"; cid="$(basename "$(pwd)")"
  timeout 60 sleep 60 & tp=$!  # gnu-ok: the stub reproduces the critics' own timeout process group
  sp=""; i=0
  while [ -z "$sp" ] && [ "$i" -lt 100 ]; do sp="$(pgrep -P "$tp" | head -1)"; [ -n "$sp" ] || sleep 0.1; i=$((i + 1)); done
  echo "$sp" > "$STUB_HANG_DIR/sleep-$side-$cid"
  wait "$tp"
fi
if [ -n "${CRITIC_LAUNCH_RECEIPTS:-}" ] && [ -f "$(dirname "$0")/stub-receipts" ]; then
  python3 - "$CRITICS_JSON" "$CRITIC_LAUNCH_RECEIPTS" "$$" "${STUB_RCPT_EFFORT:-}" <<'PY'
import json, os, sys
reg, d, pid, eff = sys.argv[1:5]
rows = [r for r in json.load(open(reg))["panel"] if r["slug"] == "codex"]
if not rows:
    sys.exit(0)
row, name = rows[0], "codex.%s.1" % pid
prov = row.get("route_provider") or row.get("provider")
head = {"v": 1, "slug": "codex", "attempt": name, "path": "hermes", "handed_provider": str(row.get("route_provider") or ""),
        "asked": {"model": row.get("model"), "provider": prov, "profile": "default"}}
launch = {"v": 1, "tool_version": "0.23.5", "tool_version_source": "checkout",
          "passed": {"model": row.get("model"), "provider": prov, "effort": eff or row.get("effort"), "profile": "default"},
          "spawned": True, "usage": None,
          "reported": {"model": row.get("model"), "provider": prov, "effort": None, "model_usage_keys": None, "session_id": None}}
receipt = dict(head, lane_job_id=None, rc=0, **launch)
for suffix, body in ((".begin", head), (".launch.json", launch), (".json", receipt)):
    with open(os.path.join(d, name + suffix), "w") as fh:
        json.dump(body, fh)
PY
fi
[ -z "${STUB_DIRTY:-}" ] || printf '# mid-sweep\n' >> "$(dirname "$0")/critic-x.sh"
printf 'panel-availability: codex ok responding-model(gpt-6.1-sol)\n' >&2
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
  stub_launcher "$d/scripts/cr"
  printf '__pycache__/\n' > "$d/.gitignore"
  git init -q "$d" && fgit "$d" add -A && fgit "$d" commit -q -m base
}
RR="$TMP/run-repo"; RV1="$TMP/run-repo-v1"; RN="$TMP/run-repo-noreceipts"
fixture_repo "$RR" worktree yes
fixture_repo "$RV1" base yes
fixture_repo "$RN" worktree no
rr() { git -C "$RR" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rr" bash "$RR/scripts/eval/review-panel/run.sh" --out "$TMP/run-rr1" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run: a sweep of a clean tree through its own panel exits 0" "$rc" "0"
eq "run: every panel call read its case's diff on stdin and exited 0" "$(cat "$TMP/run-rr1/"case-*.rc | sort -u | tr '\n' ' ')" "0 "
eq "run: a sweep of a clean tree through its own panel is stamped clean" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clean"])' "$TMP/run-rr1/swept.json" 2>&1)" "True"
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$TMP/run-rr1" --repo "$RR" --results "$TMP/results-rr.jsonl" >/dev/null 2>&1; rc=$?
eq "provenance: a clean complete recorded sweep by a clean scorer is decision-eligible" \
  "$rc:$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["provenance_status"], r["decision_eligible"], r["ineligibility_reasons"], r["code_under_test_sha"] == sys.argv[2])' "$TMP/results-rr.jsonl" "$(rr rev-parse HEAD)" 2>&1)" "0:recorded True [] True"
eq "request: complete_manifest fills responding_models on a version 2 manifest" \
  "$(mget "$TMP/run-rr1" v):$(creq "$TMP/run-rr1" codex responding_models)" '2:["gpt-6.1-sol"]'
REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rr" bash "$RR/scripts/eval/review-panel/run.sh" --out "$TMP/run-rrp" --no-ledger --critics codex --path codex=hermes >/dev/null 2>&1; rc=$?
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$TMP/run-rrp" --repo "$RR" --results "$TMP/results-rrp.jsonl" >/dev/null 2>&1; rc2=$?
eq "request: --path codex=hermes that holds leaves requested.path hermes and the sweep exports as an ordinary row" \
  "$rc:$rc2:$(creq "$TMP/run-rrp" codex requested path):$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["provenance_status"], r["decision_eligible"])' "$TMP/results-rrp.jsonl" 2>&1)" '0:0:"hermes":recorded True'
pyscore() { python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; exec(sys.argv[2])' "$HERE" "$@" 2>&1; }
RRN="$TMP/run-rr1-noreceipt"; cp -r "$TMP/run-rr1" "$RRN"; for f in "$RRN"/case-*.err; do : > "$f"; done
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$RRN" --repo "$RR" --results "$TMP/results-rrn.jsonl" >/dev/null 2>&1
eq "provenance: stripping the responding-model receipts makes the row ineligible, never a fabricated model" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["decision_eligible"], "responding-model-unobserved" in r["ineligibility_reasons"])' "$TMP/results-rrn.jsonl" 2>&1)" "False True"
D0="$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$RRN")"
mkdir -p "$RRN/case-99.md"
eq "bundle_sha256_v2: a directory named like a case file is skipped, the digest is the one without it" \
  "$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$RRN"):${#D0}" "$D0:64"
RRA="$TMP/run-rr1-edited"; cp -r "$TMP/run-rr1" "$RRA"; printf 'critic-panel.sh: line 3: PANEL_LEDGER: unbound variable\n' >> "$RRA/case-01.err"
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$RRA" --repo "$RR" --results "$TMP/results-rra.jsonl" >/dev/null 2>&1
eq "provenance: an error line added to a case after the manifest was completed still makes the row ineligible" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["decision_eligible"], "execution-anomaly" in r["ineligibility_reasons"])' "$TMP/results-rra.jsonl" 2>&1)" "False True"
RRM="$TMP/run-rr1-badmanifest"; cp -r "$TMP/run-rr1" "$RRM"; printf '{"v": 1, "protocol": "x"}\n' > "$RRM/run-manifest.json"
python3 "$RR/scripts/eval/review-panel/score.py" score --outputs "$RRM" --critics codex --no-ledger --json "$TMP/rrm.json" >"$TMP/rrm.txt" 2>&1; rc=$?
eq "provenance: a manifest with a malformed nested field is unreadable, not a crash" "$rc:$(jget "$TMP/rrm.json" ineligibility_reasons | grep -c run-manifest-unreadable)" "0:1"
printf '{"v": 1}\n' > "$RRM/run-manifest.json"
python3 "$RR/scripts/eval/review-panel/score.py" score --outputs "$RRM" --critics codex --no-ledger --json "$TMP/rrm2.json" >"$TMP/rrm2.txt" 2>&1; rc=$?
eq "provenance: a manifest missing its protocol is unreadable, not a crash" "$rc:$(jget "$TMP/rrm2.json" ineligibility_reasons | grep -c run-manifest-unreadable)" "0:1"
I3E=medium; if [ "$CODEX_EFFORT" = medium ]; then I3E=low; fi
rowget() { python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(eval(sys.argv[2]))' "$1" "$2" 2>&1; }
STUB_RCPT_EFFORT="$I3E" REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rr" bash "$RR/scripts/eval/review-panel/run.sh" --out "$TMP/run-i3" --no-ledger --critics codex >/dev/null 2>&1
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$TMP/run-i3" --repo "$RR" --results "$TMP/results-i3.jsonl" >/dev/null 2>&1
eq "I3 Test: a receipt naming effort medium under a roster asking high scores decision_eligible false with config-mismatch:codex:effort" \
  "$(rowget "$TMP/results-i3.jsonl" '(r["decision_eligible"], "config-mismatch:codex:effort" in r["ineligibility_reasons"])')" "(False, True)"
STUB_DIRTY=1 REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rr" bash "$RR/scripts/eval/review-panel/run.sh" --out "$TMP/run-rr2" --no-ledger --critics codex >/dev/null 2>&1
eq "run: a CBS file edited during the sweep leaves the stamp unclean" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clean"])' "$TMP/run-rr2/swept.json" 2>&1)" "False"
RUSAGE="$HERE/testdata/receipts/hermes-usage.json"
cat > "$TMP/att.py" <<'PY'
import copy, json, os, sys
fixture, lb, call, slug, n, kinds = sys.argv[1:7]
pre, post = (sys.argv[7:] + ["", ""])[:2]
f = json.load(open(fixture))
U = {k: f[k] for k in ("input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "total_tokens")}
U.update(total_including_auxiliary=f["total_including_auxiliary"]["total_tokens"], cost_usd=f["estimated_cost_usd"],
         cost_status=f["cost_status"])
m = json.load(open(os.path.join(lb, "run-manifest.json")))
rows = {c["slug"]: c.get("requested") or {} for c in m["critics"]}
q = rows.get(slug) or rows["codex"]
name = "%s.4242.%s" % (slug, n)
b = {"v": 1, "slug": slug, "attempt": name, "path": q.get("path") or "hermes", "handed_provider": q.get("handed_provider"),
     "asked": {"model": q.get("model"), "provider": q.get("provider"), "profile": "default"}}
l = {"v": 1, "tool_version": "0.23.5", "tool_version_source": "checkout",
     "passed": {"model": q.get("model"), "provider": q.get("provider"), "effort": q.get("effort"), "profile": "default"},
     "spawned": True, "usage": None,
     "reported": {"model": q.get("model"), "provider": q.get("provider"), "effort": None, "model_usage_keys": None,
                  "session_id": None}}
exec(pre)
r = dict(copy.deepcopy(b), **copy.deepcopy(l))
r.update(lane_job_id=None, rc=0)
exec(post)
d = os.path.join(lb, "case-01.launches", call)
os.makedirs(d, exist_ok=True)
first = {k: l[k] for k in ("v", "tool_version", "tool_version_source", "passed")}
for letter, suffix, body in (("b", ".begin", b), ("f", ".launch.json", first), ("l", ".launch.json", l), ("r", ".json", r)):
    if letter in kinds:
        with open(os.path.join(d, name + suffix), "w") as fh:
            json.dump(body, fh)
PY
LB="$TMP/lb"
att() { python3 "$TMP/att.py" "$RUSAGE" "$LB" "$@" 2>&1; }
lman() { python3 -c 'import json,sys
p=sys.argv[1] + "/run-manifest.json"; m=json.load(open(p)); exec(sys.argv[2]); json.dump(m, open(p, "w"))' "$LB" "$1" 2>&1; }
lnew() {
  rm -rf "$LB"; mkdir -p "$LB/case-01.launches/1"
  cp "$TMP/run-rr1/run-manifest.json" "$TMP/run-rr1/critics.run.json" "$TMP/run-rr1/case-01.md" "$TMP/run-rr1/case-01.err" "$TMP/run-rr1/case-01.rc" "$LB/"
  lman 'm["inputs"]={"case-01": m["inputs"]["case-01"]}'
}
lclaude() { lman 'm["critics"].append({"slug": "claude", "tier": "floor", "responding_models": [], "requested": {"model": "claude-opus-5-5", "effort": "high", "provider": "claude-subscription", "handed_provider": "", "path": None}})'; }
lsilent() { printf 'panel-availability: codex unavailable reason=critic-skipped\n' > "$LB/case-01.err"; }
LPRE='o=sys.argv[3]; m=score.complete_manifest(o, score.read_manifest(o)); L=m["cases"]["case-01"]["launches"]; a=[x for c in L for x in c["attempts"]]; u=[x["name"] for c in L for x in c["unreadable"]]'
LCFG='c=score.run_config(m); R=c["reasons"]; k=c["critics"].get("codex") or {}; S=k.get("settings") or {}; F=k.get("facts") or {}; g=S.get("grade") or {}; G="%s %s" % (g.get("model"), g.get("effort"))'
lfold() { pyscore "$LPRE; print(eval(sys.argv[4]))" "$LB" "$1"; }
lcfg() { pyscore "$LPRE; $LCFG; print(eval(sys.argv[4]))" "$LB" "$1"; }
NOLAUNCH='r.update(spawned=False, passed=None, reported=None, usage=None, tool_version=None)'
MISSING="['launch-receipt-missing:codex']"
eq "reasons: launch-receipt-missing:codex when the panel reports ok and the last call's directory has no spawned rc 0 receipt" \
  "$(lnew; lcfg 'R')|$(lnew; att 1 codex 1 blr '' 'r["rc"]=1'; lcfg 'R')|$(lnew; att 1 codex 1 blr; mkdir "$LB/case-01.launches/2"; lcfg 'R')|$(lnew; att 1 codex 1 blr; lcfg 'R')" \
  "$MISSING|$MISSING|$MISSING|[]"
eq "reasons: no launch-receipt-missing for a critic the panel reports silent" "$(lnew; lsilent; lcfg 'R')" "[]"
eq "reasons: a spawned-false receipt is not the answer" "$(lnew; att 1 codex 1 br '' "$NOLAUNCH"; lcfg 'R')" "$MISSING"
eq "reasons: a spawned-null receipt is not the answer" "$(lnew; att 1 codex 1 blr 'l["spawned"]=None'; lcfg 'R')" "$MISSING"
eq "facts: a finished attempt with spawned null counts in spawn_unknown and not in spawned, its critic has grade unobserved when it is the only attempt, and a passed effort on it that differs still fails the run" \
  "$(lnew; att 1 codex 1 blr 'l["spawned"]=None; l["passed"]["effort"]="zz"; l["usage"]=dict(U)'; lcfg '(F["spawn_unknown"], F["spawned"], G, "config-mismatch:codex:effort" in R, F["usage"]["total_tokens"])')" \
  "(1, 0, 'unobserved unobserved', True, {'sum': None, 'launches': 0})"
lnew; lclaude; att 1 codex 1 blr >/dev/null
att 1 claude 1 blr 'b["path"]="claude-cli"; l["tool_version_source"]="binary"; l["reported"]["model"]=None; l["reported"]["model_usage_keys"]=["claude-opus-5-5", "claude-haiku-5-5"]' >/dev/null
att 1 claude 2 blr 'b["path"]="claude-cli"; l["tool_version_source"]="binary"; l["reported"]["model"]=None; l["reported"]["model_usage_keys"]=["claude-opus-5-5"]' >/dev/null
eq "facts: model_usage_keys lists the distinct key lists of a Claude critic's receipts and adds no reason" \
  "$(lcfg '(c["critics"]["claude"]["facts"]["model_usage_keys"], R)')" "([['claude-opus-5-5', 'claude-haiku-5-5'], ['claude-opus-5-5']], [])"
eq "grade: a Claude critic whose receipts hold reported.model null has model grade passed" \
  "$(lcfg 'c["critics"]["claude"]["settings"]["grade"]["model"]')" "passed"
eq "grade: a Claude critic whose only attempt is a claude-api receipt with spawned null has model grade unobserved" \
  "$(lnew; lclaude; att 1 codex 1 blr; att 1 claude 1 blr 'b["path"]="claude-api"; l["spawned"]=None; l["reported"]["model"]=None'; lcfg 'c["critics"]["claude"]["settings"]["grade"]["model"]')" "unobserved"
eq "reasons: a skip inside the retry loop (one finished attempt, spawned false, critic not answered) gives grade unobserved and no launch-receipt-missing" \
  "$(lnew; lsilent; att 1 codex 1 br '' "$NOLAUNCH"; lcfg '(F["finished"], G, R)')" "(1, 'unobserved unobserved', [])"
LU="$TMP/lu"
lu() {
  rm -rf "$LU"; cp -r "$TMP/run-rr1" "$LU"
  python3 -c 'import glob,json,sys
p=sys.argv[1] + "/run-manifest.json"; m=json.load(open(p)); m["finished_at"]=None; json.dump(m, open(p, "w"))
d=sys.argv[1] + "/case-01.launches/1"
r=json.load(open([x for x in glob.glob(d + "/codex.*.1.json") if not x.endswith(".launch.json")][0])); r["attempt"]="codex.7.1"
def w(name, body):
    with open(d + "/" + name, "w") as fh: fh.write(body if isinstance(body, str) else json.dumps(body))
exec(sys.argv[2])' "$LU" "$1" >/dev/null 2>&1
  python3 "$RR/scripts/eval/review-panel/score.py" stamp "$LU" --recheck --repo "$RR" --fixtures "$RR/scripts/eval/review-panel/fixtures" \
    --key "$RR/scripts/eval/review-panel/key/seeds.json" --critics codex >/dev/null 2>&1; local rc=$?
  pyscore 'import os; o=sys.argv[3]; m=score.read_manifest(o); u=m["cases"]["case-01"]["launches"][0]["unreadable"]; print(sys.argv[4], [x["name"] for x in u], all(len(x["sha256"]) == 64 and x["sha256"] == score._file_sha(os.path.join(o, "case-01.launches", "1", x["name"])) for x in u), "launch-receipt-unreadable" in score.provenance_reasons(o))' "$LU" "$rc"
}
UNREAD="0 ['codex.7.1.json'] True True"
eq "fold: a stray file is listed as unreadable with its sha256, giving launch-receipt-unreadable with stamp --recheck exit 0" \
  "$(lu 'w("notes.txt", "hello")')" "0 ['notes.txt'] True True"
eq "fold: a second well-formed receipt is folded, not listed as unreadable" "$(lu 'w("codex.7.1.json", r)')" "0 [] True False"
eq "fold: a file with a receipt's name that is not JSON is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'w("codex.7.1.json", "not json")')" "$UNREAD"
eq "fold: a receipt whose v is 2 is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'r["v"]=2; w("codex.7.1.json", r)')" "$UNREAD"
eq "fold: a receipt with v 1 that lacks slug is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'del r["slug"]; w("codex.7.1.json", r)')" "$UNREAD"
eq "fold: a receipt whose passed is a list is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'r["passed"]=[]; w("codex.7.1.json", r)')" "$UNREAD"
eq "fold: a receipt whose usage.cost_usd is a string is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'r["usage"]={"cost_usd": "free"}; w("codex.7.1.json", r)')" "$UNREAD"
eq "fold: a receipt with spawned true and no passed block is listed as unreadable, gives launch-receipt-unreadable, and stamp --recheck exits 0" \
  "$(lu 'r["spawned"]=True; r["passed"]=None; w("codex.7.1.json", r)')" "$UNREAD"
BADM='print("run-manifest-unreadable" in score.provenance_reasons(sys.argv[3]))'
eq "provenance: a version 2 manifest whose launches block is malformed is unreadable, not a crash" \
  "$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"call": 1, "attempts": [{"attempt": "codex"}]}]'; pyscore "$BADM" "$LB")|$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"call": 1, "unreadable": [], "attempts": [{"attempt": "codex.1.1", "state": "finished", "begin": None, "launch": None, "receipt": None}]}]'; pyscore "$BADM" "$LB")|$(lnew; att 1 codex 1 blr >/dev/null; pyscore "$BADM" "$LB")" "True|True|False"
eq "provenance: a version 2 manifest with a launches value that is not a list, a requested value that is not an object, an unknown attempt state, a call with no number or an unreadable entry with no name is unreadable" \
  "$(lnew; lman 'm["cases"]["case-01"]["launches"]={}'; pyscore "$BADM" "$LB")|$(lnew; lman 'm["critics"][0]["requested"]=[]'; pyscore "$BADM" "$LB")|$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"call": 1, "unreadable": [], "attempts": [{"attempt": "codex.1.1", "state": "odd", "begin": None, "launch": None, "receipt": None}]}]'; pyscore "$BADM" "$LB")|$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"unreadable": [], "attempts": []}]'; pyscore "$BADM" "$LB")|$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"call": 1, "unreadable": [7], "attempts": []}]'; pyscore "$BADM" "$LB")" "True|True|True|True|True"
eq "provenance: a version 2 manifest with an unreadable entry that is an object with no name is unreadable" \
  "$(lnew; lman 'm["cases"]["case-01"]["launches"]=[{"call": 1, "unreadable": [{}], "attempts": []}]'; pyscore "$BADM" "$LB")" "True"
eq "fold: a leftover .tmp file is ignored" \
  "$(lnew; att 1 codex 1 blr; printf 'x' > "$LB/case-01.launches/1/codex.4242.1.json.tmp"; lfold '(len(a), u)')" "(1, [])"
eq "fold: a receipt whose slug is not its file name's, and one whose spawned is the string yes, are each listed as unreadable" \
  "$(lnew; att 1 codex 1 blr '' 'r["slug"]="other"'; lfold '(a[0]["state"], u)')|$(lnew; att 1 codex 1 blr '' 'r["spawned"]="yes"'; lfold '(a[0]["state"], u)')" \
  "('started', ['codex.4242.1.json'])|('started', ['codex.4242.1.json'])"
eq "fold: a begin mark with a first-write launch file and no receipt folds as started and is not unreadable, and a launch file holding spawned without usage is" \
  "$(lnew; att 1 codex 1 bf; lfold '(a[0]["state"], u)')|$(lnew; att 1 codex 1 bl 'del l["usage"]'; lfold '(a[0]["state"], u)')" \
  "('started', [])|('begun', ['codex.4242.1.launch.json'])"
eq "fold: the files of a slug that holds a dot fold under that slug" \
  "$(lnew; att 1 a.b 1 blr; lfold '([(x["attempt"], x["state"], x["receipt"]["slug"]) for x in a], u)')" "([('a.b.4242.1', 'finished', 'a.b')], [])"
eq "fold: a receipt with no begin mark folds as a finished attempt with begin null" \
  "$(lnew; att 1 codex 1 r; lfold '(a[0]["state"], a[0]["begin"], a[0]["launch"])')" "('finished', None, None)"
eq "fold: a version 2 manifest holds no config key" \
  "$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m["v"], "config" in m, [len(c["attempts"]) for c in m["cases"]["case-01"]["launches"]])' "$TMP/run-rr1/run-manifest.json" 2>&1)" "2 False [1]"
eq "reasons: launch-unrequested:claude for a floor attempt" \
  "$(lnew; att 1 codex 1 blr; att 1 claude 1 blr; lcfg '(R, sorted(c["critics"]))')" "(['launch-unrequested:claude'], ['codex'])"
eq "reasons: effort-unrequested:<slug> for a critic with attempts and no effort on its row" \
  "$(lnew; lman 'm["critics"][0]["requested"]["effort"]=None'; att 1 codex 1 blr 'l["passed"]["effort"]="high"'; lcfg 'R')" "['effort-unrequested:codex']"
cm() { lnew; if [ -n "${2:-}" ]; then lman "$2"; fi; att 1 codex 1 blr "$1"; lcfg 'R'; }
eq "reasons: config-mismatch on an asked model" "$(cm 'b["asked"]["model"]="zz"')" "['config-mismatch:codex:model']"
eq "reasons: config-mismatch on a passed model" "$(cm 'l["passed"]["model"]="zz"')" "['config-mismatch:codex:model']"
eq "reasons: config-mismatch on a reported model" "$(cm 'l["reported"]["model"]="zz"')" "['config-mismatch:codex:model']"
eq "reasons: config-mismatch on a handed provider" "$(cm 'b["handed_provider"]="zz"')" "['config-mismatch:codex:provider']"
eq "reasons: config-mismatch on an asked provider" "$(cm 'b["asked"]["provider"]="zz"')" "['config-mismatch:codex:provider']"
eq "reasons: config-mismatch on a passed provider" "$(cm 'l["passed"]["provider"]="zz"')" "['config-mismatch:codex:provider']"
eq "reasons: config-mismatch on a reported provider" "$(cm 'l["reported"]["provider"]="zz"')" "['config-mismatch:codex:provider']"
eq "reasons: config-mismatch on profile" "$(cm 'l["passed"]["profile"]="zz"')" "['config-mismatch:codex:profile']"
eq "reasons: config-mismatch on path only when --path was typed" \
  "$(cm 'b["path"]="zz"')|$(cm 'b["path"]="zz"' 'm["critics"][0]["requested"]["path"]="hermes"')|$(cm '' 'm["critics"][0]["requested"]["path"]="hermes"')" \
  "[]|['config-mismatch:codex:path']|[]"
eq "reasons: an attempt handed the --check listing's value for a row whose two provider fields differ gives config-mismatch on provider" \
  "$(cm 'b["handed_provider"]="listing-y"' 'q=m["critics"][0]["requested"]; q["handed_provider"]="route-x"; q["provider"]="route-x"')" "['config-mismatch:codex:provider']"
eq "reasons: a fallback model under the codex slug gives config-mismatch:codex:model though its answer was unused" \
  "$(lnew; att 1 codex 1 blr 'b["asked"]["model"]="fallback-m"; l["passed"]["model"]="fallback-m"; l["reported"]["model"]="fallback-m"' 'r["rc"]=1'; att 1 codex 2 blr; lcfg 'R')" "['config-mismatch:codex:model']"
eq "reasons: a started attempt whose passed effort differs fails the run" \
  "$(lnew; att 1 codex 1 blr; att 1 codex 2 bf 'l["passed"]["effort"]="zz"'; lcfg '(F["started"], R)')" "(1, ['config-mismatch:codex:effort'])"
eq "reasons: a begun attempt is counted and does not fail the run" \
  "$(lnew; att 1 codex 1 blr; att 1 codex 2 b; lcfg '(F["begun"], R)')" "(1, [])"
eq "reasons: an attempt at another effort in call 1 fails the run though call 2 answered" \
  "$(lnew; att 1 codex 1 blr 'l["passed"]["effort"]="zz"'; att 2 codex 1 blr; lcfg 'R')" "['config-mismatch:codex:effort']"
eq "reasons: tool-version-mixed:codex" \
  "$(lnew; att 1 codex 1 blr; att 1 codex 2 blr 'l["tool_version"]="9.9.9"'; lcfg '(S["tool_version"], R)')" "(['0.23.5', '9.9.9'], ['tool-version-mixed:codex'])"
eq "reasons: tool-version-unknown:codex" "$(lnew; att 1 codex 1 blr 'l["tool_version"]=None'; lcfg 'R')" "['tool-version-unknown:codex']"
eq "reasons: asked profile default against passed profile default is equal, and himmel_agent against default is config-mismatch on profile" \
  "$(lnew; att 1 codex 1 blr; lcfg '(S["passed"]["profile"], R)')|$(cm 'b["asked"]["profile"]="himmel_agent"')" "(['default'], [])|['config-mismatch:codex:profile']"
eq "same_model: gpt-6.2-sol against openai/gpt-6.2-sol is a mismatch in this build" \
  "$(pyscore 'print(score.same_model("gpt-6.2-sol", "openai/gpt-6.2-sol"), score.same_model("gpt-6.2-sol", "gpt-6.2-sol"))')" "False True"
eq "grade: reported, passed and unobserved each from a fixture" \
  "$(lnew; att 1 codex 1 blr 'l["reported"]["effort"]=q["effort"]'; lcfg 'G')|$(lnew; att 1 codex 1 blr; lcfg 'G')|$(lnew; lsilent; att 1 codex 1 b; lcfg 'G')" \
  "reported reported|reported passed|unobserved unobserved"
eq "grade: a critic with one launch that reported the model and one that did not has grade passed" \
  "$(lnew; att 1 codex 1 blr; att 1 codex 2 blr 'l["reported"]["model"]=None'; lcfg '(G, R)')" "('passed passed', [])"
eq "facts: finished, started and begun are exclusive and spawned counts only finished attempts" \
  "$(lnew; att 1 codex 1 blr; att 1 codex 2 bf; att 1 codex 3 b; att 1 codex 4 br '' "$NOLAUNCH"; lcfg '(F["finished"], F["started"], F["begun"], F["spawned"], F["spawn_unknown"])')" "(2, 1, 1, 1, 0)"
UEXP="$(python3 -c 'import json,sys; f=json.load(open(sys.argv[1])); v=[f[k] for k in ("input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "total_tokens")] + [f["total_including_auxiliary"]["total_tokens"], f["estimated_cost_usd"]]; print(" ".join("%s/2" % (2 * x) for x in v))' "$RUSAGE" 2>&1)"
USUM='(" ".join("%s/%s" % (F["usage"][k]["sum"], F["usage"][k]["launches"]) for k in ("input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "total_tokens", "total_including_auxiliary", "cost_usd")), F["usage"]["cost_status"])'
eq "usage: the sums equal the task 1 fixture's numbers (three receipts, two with counts: total_tokens launches 2)" \
  "$(lnew; att 1 codex 1 blr 'l["usage"]=dict(U)'; att 1 codex 2 blr 'l["usage"]=dict(U)'; att 1 codex 3 blr; lcfg "$USUM")" "('$UEXP', ['included'])"
eq "usage: cost_usd.sum is null when every receipt is on the subscription" \
  "$(lnew; att 1 codex 1 blr 'l["usage"]=dict(U, cost_usd=None)'; att 1 codex 2 blr 'l["usage"]=dict(U, cost_usd=None)'; lcfg '(F["usage"]["cost_usd"], F["usage"]["total_tokens"]["launches"])')" \
  "({'sum': None, 'launches': 0}, 2)"
eq "usage: facts.zero_reasoning counts the finished launches with reasoning_tokens 0" \
  "$(lnew; att 1 codex 1 blr 'l["usage"]=dict(U, reasoning_tokens=0)'; att 1 codex 2 blr 'l["usage"]=dict(U, reasoning_tokens=0)'; att 1 codex 3 blr 'l["usage"]=dict(U, reasoning_tokens=5)'; att 1 codex 4 blr; lcfg 'F["zero_reasoning"]')" "2"
eq "I2 Test: a receipt with reported.effort null gives grade passed and null in the manifest, and a roster asking high never appears under passed or reported unless a file says so" \
  "$(lnew; att 1 codex 1 blr "l[\"passed\"][\"effort\"]=\"$I3E\""; lcfg '(g["effort"], a[0]["receipt"]["reported"]["effort"], S["passed"]["effort"], S["reported"]["effort"])')" "('passed', None, ['$I3E'], [])"
I8="$TMP/run-i8"; cp -r "$TMP/run-rr1" "$I8"
python3 "$RR/scripts/eval/review-panel/score.py" score --outputs "$I8" --critics codex --no-ledger --json "$TMP/i8a.json" >/dev/null 2>&1
I8D="$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$I8")"
for d in "$I8"/*.launches; do rm -rf "$d"; done
python3 "$RR/scripts/eval/review-panel/score.py" score --outputs "$I8" --critics codex --no-ledger --json "$TMP/i8b.json" >/dev/null 2>&1
I8E="$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$I8")"
python3 -c 'import json,sys
p=sys.argv[1] + "/run-manifest.json"; m=json.load(open(p)); m["cases"]["case-01"]["launches"][0]["attempts"][0]["receipt"]["rc"]=1
json.dump(m, open(p, "w"), sort_keys=True, indent=1)' "$I8" >/dev/null 2>&1
eq "I8 Test: the score of a stamped bundle is equal after its .launches directories are deleted, and changing one folded receipt in the manifest changes bundle_sha256_v2" \
  "$(python3 -c 'import json,sys; a, b = (json.load(open(p)) for p in sys.argv[1:3]); print(a == b, a["decision_eligible"])' "$TMP/i8a.json" "$TMP/i8b.json" 2>&1):$([ "$I8D" = "$I8E" ] && echo same):$([ "$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$I8")" != "$I8D" ] && echo moved):$(jget "$TMP/i8a.json" ineligibility_reasons)" \
  "True True:same:moved:[]"
cp -r "$TMP/rq-zz" "$TMP/lb-zz"; LB="$TMP/lb-zz"
eq "I4 Test: the scorer gives no config-mismatch for a path name and a level it has never held" \
  "$(creq "$LB" codex requested path):$(att 1 codex 1 blr; lcfg '([x["receipt"]["path"] for x in a], S["passed"]["effort"], R)')|$(att 1 codex 1 blr 'l["passed"]["effort"]="zz-other"'; lcfg 'R')" \
  "\"zz-path\":(['zz-path'], ['zz-level'], [])|['config-mismatch:codex:effort']"
LB="$TMP/lb"
env -u CRITIC_LAUNCH_RECEIPTS REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rv1" bash "$RV1/scripts/eval/review-panel/run.sh" --out "$TMP/run-v1" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
python3 "$RV1/scripts/eval/review-panel/score.py" export-row "$TMP/run-v1" --repo "$RV1" --results "$TMP/results-v1-base.jsonl" >/dev/null 2>&1
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$TMP/run-v1" --repo "$RV1" --results "$TMP/results-v1-new.jsonl" >/dev/null 2>&1
V1ROW='(r["provenance_status"], r["decision_eligible"], r["ineligibility_reasons"])'
eq "I5 Test: a version 1 bundle swept by the base commit's runner scores with the same reasons and eligibility under the new scorer" \
  "$rc:$(mget "$TMP/run-v1" v):$(rowget "$TMP/results-v1-base.jsonl" "$V1ROW"):$(rowget "$TMP/results-v1-new.jsonl" "$V1ROW"):$(pyscore 'print(score.run_config(score.read_manifest(sys.argv[3])))' "$TMP/run-v1")" \
  "0:1:('recorded', True, []):('recorded', True, []):{'status': 'unrecorded', 'reasons': []}"
REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rn" bash "$RN/scripts/eval/review-panel/run.sh" --out "$TMP/run-n" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
python3 "$RN/scripts/eval/review-panel/score.py" export-row "$TMP/run-n" --repo "$RN" --results "$TMP/results-n.jsonl" >/dev/null 2>&1
eq "I5 control: the new runner over \$RN, whose panel writes no attempt file, scores decision_eligible false with launch-receipt-missing:codex" \
  "$rc:$(rowget "$TMP/results-n.jsonl" '(r["decision_eligible"], r["ineligibility_reasons"])')" "0:(False, ['launch-receipt-missing:codex'])"
WF="$TMP/wf"; mkdir -p "$WF/home/hermes-agent/hermes_cli" "$WF/home/profiles/himmel_agent"
WPY=no; if python3 -m venv --without-pip "$WF/venv" >/dev/null 2>&1; then WPY=yes; fi
eq "writers to fold: a python3 that can make a venv is here (the row is never skipped)" "$WPY" "yes"
cp "$RUSAGE" "$WF/usage.json"; printf '%s\n' "$ROOT/scripts/cr/critic-first-pass.sh" > "$WF/cfp"
printf '__version__ = "9.8.7"\n' > "$WF/home/hermes-agent/hermes_cli/__init__.py"
cat > "$WF/home/hermes-agent/hermes_cli/main.py" <<'PY'
import os, shutil, sys
def main():
    if "--usage-file" in sys.argv:
        shutil.copyfile(os.environ["WF_USAGE"], sys.argv[sys.argv.index("--usage-file") + 1])
    sys.stdout.write("## Critical Issues (0 found)\n## Important Issues (0 found)\n## Suggestions (0 found)\n")
PY
cat > "$WF/critic-first-pass.sh" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
HERMES_PY="$d/venv/bin/python" HERMES_HOME="$d/home" WF_USAGE="$d/usage.json" CR_LEDGER="$d/ledger.jsonl" \
  HIMMEL_FLOW_RUNS_LEDGER="$d/flow-runs.jsonl" HIMMEL_CLAUDE_BIN="$d/no-claude" CFP_CLAUDE_API_LAUNCHER="$d/no-claude" \
  CADENCE_USAGE_SKIP_REFRESH=1 exec bash "$(cat "$d/cfp")" "$@"
EOF
cat > "$WF/stub-panel.sh" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
row() { python3 -c 'import json,sys; r=[x for x in json.load(open(sys.argv[1]))["panel"] if x["slug"] == "codex"][0]; print(r.get(sys.argv[2]) or "")' "$CRITICS_JSON" "$1"; }
model="$(row model)"
bash "$d/critic-first-pass.sh" --slug codex --model "$model" --provider "$(row route_provider)" > "$d/cfp.out" 2> "$d/cfp.err"
echo "$?" > "$d/cfp.rc"
printf 'panel-availability: codex ok responding-model(%s)\n' "$model" >&2
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
REVIEW_PANEL_CMD="$WF/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-wf" bash "$RUN" --out "$TMP/run-wf" --fixtures "$FIX" --key "$KEY" --no-ledger --only case-01 --critics codex >"$TMP/run-wf.txt" 2>&1; rc=$?
eq "writers to fold: a sweep whose stand-in panel runs the real critic-first-pass.sh and the real invoke.sh folds one finished attempt for codex and scores with no reason of this plan's list" \
  "$rc:$(cat "$WF/cfp.rc" 2>&1):$(pyscore 'o=sys.argv[3]; m=score.read_manifest(o); a=[x for c in m["cases"]["case-01"]["launches"] for x in c["attempts"]]; r=a[0]["receipt"]; q=m["critics"][0]["requested"]; f=score.json.load(open(sys.argv[4])); print(len(a), a[0]["state"], r["spawned"], r["passed"]["effort"] == q["effort"], r["reported"]["model"] == f["model"], r["usage"]["total_tokens"] == f["total_tokens"], score.run_config(m)["reasons"])' "$TMP/run-wf" "$RUSAGE")" \
  "0:0:1 finished True True True True []"

RP="$TMP/paired-repo"
git clone -q "$RR" "$RP"
rp() { git -C "$RP" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
PS="$(rp rev-parse HEAD)"
printf '# head critic edit\n' >> "$RP/scripts/cr/critic-x.sh"; printf 'x\n' > "$RP/NOTES.txt"
rp add -A && rp commit -q -m head
PH="$(rp rev-parse HEAD)"
rp checkout -q -b fixture-edit "$PS" && printf '\n' >> "$RP/scripts/eval/review-panel/fixtures/case-01.patch"
rp add -A && rp commit -q -m fixture-edit
PF="$(rp rev-parse HEAD)"
rp checkout -q "$PH"
PRUN="$RP/scripts/eval/review-panel/run.sh"
paired() { REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-pr" bash "$PRUN" "$@" --no-ledger --critics codex; }
rowsof() { python3 -c 'import json,sys
for l in open(sys.argv[1]): r = json.loads(l); print(r["side"], r["snapshot"] == sys.argv[2], r["tree"][:7], r["cbs_hash"][:7], r["decision_eligible"])' "$1" "$2"; }
STUB_PAR_LOG="$TMP/pair1.parallel" paired --paired "$PS" --head "$PH" --out "$TMP/pair1" --results "$TMP/pair1.jsonl" >"$TMP/pair1.txt" 2>&1; rc=$?
eq "paired: a sweep of base and head from one snapshot exits 0" "$rc" "0"
eq "paired: both sides hand their panel CRITIC_PARALLEL=1" "$(sort -u "$TMP/pair1.parallel" 2>/dev/null | tr '\n' ';')" "base 1;head 1;"
eq "paired: it writes two rows that both name the snapshot, one per side, each at its own tree" \
  "$(rowsof "$TMP/pair1.jsonl" "$PS" | cut -d' ' -f1-3 | tr '\n' ';')" "base True ${PS:0:7};head True ${PH:0:7};"
eq "paired: the two sides carry different cbs hashes when the head changed a critic file" \
  "$(rowsof "$TMP/pair1.jsonl" "$PS" | cut -d' ' -f4 | sort -u | wc -l | tr -d ' ')" "2"
eq "paired: both rows are decision-eligible" "$(rowsof "$TMP/pair1.jsonl" "$PS" | cut -d' ' -f5 | sort -u | tr '\n' ' ')" "True "
eq "paired: the scratch trees are removed from the repo" "$(git -C "$RP" worktree list | wc -l | tr -d ' ')" "1"
paired --paired "$PS" --head "$PH" --repeats 2 --out "$TMP/pair2" --results "$TMP/pair2.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: --repeats 2 writes two rows per side" "$rc:$(rowsof "$TMP/pair2.jsonl" "$PS" | cut -d' ' -f1 | sort | uniq -c | tr -s ' ' | tr '\n' ';')" "0: 2 base; 2 head;"
paired --paired "$PH" --head "$PS" --out "$TMP/pair3" --results "$TMP/pair3.jsonl" >"$TMP/pair3.txt" 2>&1; rc=$?
eq "paired: a snapshot that is not an ancestor of the head is refused, no sweep, no row" "$rc:$([ -e "$TMP/pair3.jsonl" ] && echo row || echo none)" "2:none"
has "paired: the refusal names the ancestry" "$(cat "$TMP/pair3.txt")" "not an ancestor"
paired --paired "$PS" --head "$PF" --out "$TMP/pair4" --results "$TMP/pair4.jsonl" >"$TMP/pair4.txt" 2>&1; rc=$?
eq "paired: a head whose fixtures differ from the snapshot's is refused, no sweep, no row" "$rc:$([ -e "$TMP/pair4.jsonl" ] && echo row || echo none)" "2:none"
has "paired: the refusal names the case set" "$(cat "$TMP/pair4.txt")" "case set"
paired --paired "$PS" --head "$PH" --fixtures "$FIX" --out "$TMP/pair5" --results "$TMP/pair5.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: --fixtures is refused, each side reads its own tree's case set" "$rc" "2"
paired --paired "$PS" --repeats 0 --out "$TMP/pair6" --results "$TMP/pair6.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: --repeats 0 is refused" "$rc:$([ -e "$TMP/pair6.jsonl" ] && echo row || echo none)" "2:none"
paired --paired no-such-rev --out "$TMP/pair7" --results "$TMP/pair7.jsonl" >"$TMP/pair7.txt" 2>&1; rc=$?
eq "paired: a snapshot that is no commit is refused, no row" "$rc:$([ -e "$TMP/pair7.jsonl" ] && echo row || echo none)" "2:none"
has "paired: the refusal names the snapshot" "$(cat "$TMP/pair7.txt")" "is not a commit"
paired --paired "$PS" --out "$TMP/pair8" --results "$TMP/pair8.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: --head defaults to the checkout's HEAD" "$rc:$(rowsof "$TMP/pair8.jsonl" "$PS" | cut -d' ' -f1,3 | tr '\n' ';')" "0:base ${PS:0:7};head ${PH:0:7};"
paired --paired "$PS" --head "$PH" --only case-99 --out "$TMP/pair9" --results "$TMP/pair9.jsonl" >"$TMP/pair9.txt" 2>&1; rc=$?
eq "paired: a failing sweep fails the run and writes no row" "$rc:$([ -e "$TMP/pair9.jsonl" ] && echo row || echo none)" "2:none"
has "paired: the failure says no row was written" "$(cat "$TMP/pair9.txt")" "no row written"
python3 "$RP/scripts/eval/review-panel/score.py" export-row "$TMP/pair1/base-1" --repo "$RP" --snapshot "$PS" --results "$TMP/pair10.jsonl" >"$TMP/pair10.txt" 2>&1; rc=$?
eq "export-row: --snapshot without --side is refused, no row" "$rc:$([ -e "$TMP/pair10.jsonl" ] && echo row || echo none)" "2:none"
has "export-row: the refusal says the two go together" "$(cat "$TMP/pair10.txt")" "go together"
paired --paired "$PS" --repeats 00 --out "$TMP/pair11" --results "$TMP/pair11.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: --repeats 00 is refused like 0" "$rc:$([ -e "$TMP/pair11.jsonl" ] && echo row || echo none)" "2:none"
paired --paired "$PS" --head "$PH" --out "$TMP/pair1" --results "$TMP/pair12.jsonl" >/dev/null 2>&1; rc=$?
eq "paired: a rerun into an out dir that holds an earlier run writes this run's two rows, not the old ones again" "$rc:$(wc -l < "$TMP/pair12.jsonl" | tr -d ' ')" "0:2"
for pf in "--head=$PH" "--repeats=2" "--results=$TMP/unpaired.jsonl"; do
  rm -rf "$TMP/unpaired-out" "$TMP/unpaired.jsonl"
  REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-pr" bash "$PRUN" "${pf%%=*}" "${pf#*=}" --out "$TMP/unpaired-out" --no-ledger --critics codex >"$TMP/unpaired.txt" 2>&1; rc=$?
  eq "run: ${pf%%=*} without --paired is refused before any sweep, so a forgotten --paired never fires an unpaired paid sweep" \
    "$rc:$([ -e "$TMP/unpaired-out" ] && echo swept || echo none):$(grep -c -e 'need --paired' "$TMP/unpaired.txt")" "2:none:1"
done
if [ "$(id -u)" != 0 ]; then
  cp -r "$TMP/pair1" "$TMP/pair13"; chmod a-w "$TMP/pair13"
  paired --paired "$PS" --head "$PH" --out "$TMP/pair13" --results "$TMP/pair13.jsonl" >/dev/null 2>&1; rc=$?
  chmod u+w "$TMP/pair13"
  eq "paired: a stale row file that cannot be removed fails the run, no row" "$([ "$rc" != 0 ] && echo failed):$([ -e "$TMP/pair13.jsonl" ] && echo row || echo none)" "failed:none"
fi

rp checkout -q -b old-runner "$PS"
cat > "$RP/scripts/eval/review-panel/run.sh" <<'EOF'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out="${2:-}"; shift 2 ;;
    --tiers|--critics|--only|--meta-json|--ledger|--model) shift 2 ;;
    --no-ledger|--delta|--allow-claude-api) shift ;;
    *) echo "run.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$out" ] || { echo "run.sh: --out <dir> is required" >&2; exit 2; }
exit 0
EOF
rp commit -qam old-runner; PO="$(rp rev-parse HEAD)"
rp checkout -q "$PS" -- scripts/eval/review-panel/run.sh; rp commit -qam new-runner; PN="$(rp rev-parse HEAD)"
eq "jobs T12 setup: the old-runner snapshot is an ancestor of the head" "$(rp merge-base --is-ancestor "$PO" "$PN" && echo yes)" "yes"
rm -f "$TMP/t12.calls"
STUB_PAR_LOG="$TMP/t12.calls" paired --paired "$PO" --head "$PN" --jobs 2 --out "$TMP/pair-t12" --results "$TMP/pair-t12.jsonl" >"$TMP/pair-t12.txt" 2>&1; rc=$?
eq "jobs T12: a snapshot runner that predates --jobs is refused, no panel call, no row" \
  "$rc:$([ -s "$TMP/t12.calls" ] && echo called || echo none):$([ -e "$TMP/pair-t12.jsonl" ] && echo row || echo none)" "2:none:none"
has "jobs T12: the refusal names the base side" "$(cat "$TMP/pair-t12.txt")" "the base tree"
for dly in 0.3 0.6 0.9 1.2; do
  hd="$TMP/hang10b-$dly"; mkdir -p "$hd"; rm -f "$TMP/t10b.pid" "$TMP/t10b.pid.rc" "$TMP/pair-t10b.jsonl"
  STUB_HANG_DIR="$hd" REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-t10b" \
    python3 -I "$JD/spawn.py" "$TMP/t10b.pid" bash "$PRUN" --paired "$PS" --head "$PH" --jobs 2 --only case-01,case-02 --out "$TMP/pair-t10b" \
    --results "$TMP/pair-t10b.jsonl" --no-ledger --critics codex >"$TMP/pair-t10b.txt" 2>&1 &
  waitfile "$TMP/t10b.pid"
  sleep "$dly"
  kill -TERM "$(cat "$TMP/t10b.pid")"
  waitfile "$TMP/t10b.pid.rc" 400
  sleeps=(); for sf in "$hd"/sleep-*; do [ ! -s "$sf" ] || sleeps+=("$(cat "$sf")"); done
  eq "jobs T10b: TERM $dly s after the paired parent starts leaves no critic sleep, no row and no worktree" \
    "$(cat "$TMP/t10b.pid.rc" 2>/dev/null):$(gone ${sleeps[@]+"${sleeps[@]}"} && echo gone || echo alive):$([ -e "$TMP/pair-t10b.jsonl" ] && echo row || echo none):$(git -C "$RP" worktree list | wc -l | tr -d ' ')" "143:gone:none:1"
done
sd="$TMP/storm10b"; mkdir -p "$sd"; rm -f "$TMP/t10s.pid" "$TMP/t10s.pid.rc" "$TMP/pair-t10s.jsonl"
STUB_STORM_DIR="$sd" REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-t10s" \
  python3 -I "$JD/spawn.py" "$TMP/t10s.pid" bash "$PRUN" --paired "$PS" --head "$PH" --jobs 2 --only case-01,case-02 --out "$TMP/pair-t10s" \
  --results "$TMP/pair-t10s.jsonl" --no-ledger --critics codex >"$TMP/pair-t10s.txt" 2>&1 &
for sf in base-case-01 base-case-02 head-case-01 head-case-02; do waitfile "$sd/pids-$sf"; done
waitfile "$TMP/t10s.pid"
sleep 0.3
kill -TERM "$(cat "$TMP/t10s.pid")"
waitfile "$TMP/t10s.pid.rc" 400
storm=(); for sf in "$sd"/pids-*; do while read -r sp; do [ -z "$sp" ] || storm+=("$sp"); done < "$sf"; done
eq "jobs T10b: a critic that keeps starting timeout groups leaves none of them behind when the paired parent is TERMed" \
  "$(cat "$TMP/t10s.pid.rc" 2>/dev/null):$(gone ${storm[@]+"${storm[@]}"} && echo gone || echo alive):$([ -e "$TMP/pair-t10s.jsonl" ] && echo row || echo none):$(git -C "$RP" worktree list | wc -l | tr -d ' ')" "143:gone:none:1"
for sp in ${storm[@]+"${storm[@]}"}; do kill -KILL "$sp" 2>/dev/null; done
sleep 60 & leftover=$!
eq "jobs T10b: the check reports alive when a critic child is left running" "$(gone "$leftover" && echo gone || echo alive)" "alive"
kill -KILL "$leftover" 2>/dev/null
rp checkout -q "$PH"
REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 paired --paired "$PS" --head "$PH" --jobs 2 --out "$TMP/pair-j2" --results "$TMP/pair-j2.jsonl" >"$TMP/pair-j2.txt" 2>&1; rc=$?
eq "jobs T12: a paired --jobs 2 sweep of two runners that know the flag writes two eligible rows" \
  "$rc:$(rowsof "$TMP/pair-j2.jsonl" "$PS" | cut -d' ' -f1,5 | tr '\n' ';')" "0:base True;head True;"
rp checkout -q -b bad-runners "$PS"
setrunner() { printf '%s\n' "$1" > "$RP/scripts/eval/review-panel/run.sh"; rp commit -qam "$2"; rp rev-parse HEAD; }
realrunner() { rp checkout -q "$PS" -- scripts/eval/review-panel/run.sh; rp commit -qam real; rp rev-parse HEAD; }
X1="$(setrunner '#!/usr/bin/env bash
exit 1' silent-fail)"; Y1="$(realrunner)"
X2="$(setrunner '#!/usr/bin/env bash
echo "run.sh: --out <dir> is required" >&2
exit 0' exit-zero)"; Y2="$(realrunner)"
X3="$(setrunner '#!/usr/bin/env bash
echo "usage: run.sh other" >&2
exit 2' other-usage)"; Y3="$(realrunner)"
rp checkout -q "$PS"
for probe in "$PS:$X1:head" "$X2:$Y2:base" "$X3:$Y3:base"; do
  rm -f "$TMP/t12x.calls" "$TMP/pair-t12x.jsonl"
  snap="${probe%%:*}"; rest="${probe#*:}"; hd="${rest%%:*}"; side="${rest##*:}"
  STUB_PAR_LOG="$TMP/t12x.calls" paired --paired "$snap" --head "$hd" --jobs 2 --out "$TMP/pair-t12x" --results "$TMP/pair-t12x.jsonl" >"$TMP/pair-t12x.txt" 2>&1; rc=$?
  eq "jobs T12b/c: a $side runner that fails the probe ($(git -C "$RP" log -1 --format=%s "$([ "$side" = head ] && echo "$hd" || echo "$snap")")) is refused: exit 2, no panel call, no row, no worktree left" \
    "$rc:$([ -s "$TMP/t12x.calls" ] && echo called || echo none):$([ -e "$TMP/pair-t12x.jsonl" ] && echo row || echo none):$(git -C "$RP" worktree list | wc -l | tr -d ' '):$(grep -c "the $side tree" "$TMP/pair-t12x.txt")" "2:none:none:1:1"
done
mkdir -p "$TMP/hang10"
STUB_HANG_DIR="$TMP/hang10" REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-t10" \
  python3 -I "$JD/spawn.py" "$TMP/t10.pid" bash "$PRUN" --paired "$PS" --head "$PH" --jobs 2 --only case-01,case-02 --out "$TMP/pair-t10" \
  --results "$TMP/pair-t10.jsonl" --no-ledger --critics codex >"$TMP/pair-t10.txt" 2>&1 &
for sf in base-case-01 base-case-02 head-case-01 head-case-02; do waitfile "$TMP/hang10/sleep-$sf"; done
waitfile "$TMP/t10.pid"
kill -TERM "$(cat "$TMP/t10.pid")"
waitfile "$TMP/t10.pid.rc" 400
eq "jobs T10: TERM to the paired parent leaves no critic sleep, no row and no worktree, and exits 143" \
  "$(cat "$TMP/t10.pid.rc" 2>/dev/null):$(gone "$(cat "$TMP/hang10/sleep-base-case-01")" "$(cat "$TMP/hang10/sleep-base-case-02")" "$(cat "$TMP/hang10/sleep-head-case-01")" "$(cat "$TMP/hang10/sleep-head-case-02")" && echo gone || echo alive):$([ -e "$TMP/pair-t10.jsonl" ] && echo row || echo none):$(git -C "$RP" worktree list | wc -l | tr -d ' ')" "143:gone:none:1"
rp checkout -q "$PH"
rr checkout -q -- scripts/cr/critic-x.sh
REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-rrj" bash "$RR/scripts/eval/review-panel/run.sh" --out "$TMP/run-rrj" --no-ledger --critics codex --jobs 3 >"$TMP/run-rrj.txt" 2>&1; rc=$?
eq "jobs T11b: a --jobs 3 sweep of the committed copy exits 0" "$rc" "0"
eq "jobs T11b: protocol.overrides carries K and B" "$(mget "$TMP/run-rrj" protocol/overrides/REVIEW_PANEL_JOBS):$(mget "$TMP/run-rrj" protocol/overrides/REVIEW_PANEL_ADMIT_BACKOFF_SECS)" "3:0"
python3 "$RR/scripts/eval/review-panel/score.py" export-row "$TMP/run-rrj" --repo "$RR" --results "$TMP/results-rrj.jsonl" >/dev/null 2>&1; rc=$?
rowhash() { python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["confighash"], r["cbs_hash"])' "$1" 2>&1; }
eq "jobs T11b: the row's confighash and cbs hash equal a run without --jobs of the same tree" "$rc:$(rowhash "$TMP/results-rrj.jsonl")" "0:$(rowhash "$TMP/results-rr.jsonl")"
SC="$TMP/scorer"; mkdir -p "$SC/scripts/eval/review-panel" "$SC/scripts/eval/lib"
cp "$SCORE" "$SC/scripts/eval/review-panel/score.py"; cp "$HERE/adjudication.py" "$SC/scripts/eval/review-panel/"; cp "$HERE/replay.py" "$SC/scripts/eval/review-panel/replay.py"; cp "$HERE/../lib/"*.py "$SC/scripts/eval/lib/"; cp "$HERE/../feedback-rules.json" "$SC/scripts/eval/"
printf '__pycache__/\n' > "$SC/.gitignore"
sc() { git -C "$SC" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
git init -q "$SC" && sc add -A && sc commit -q -m scorer
GSCORE="$SC/scripts/eval/review-panel/score.py"
sid() { python3 "$1" scorer-identity --json 2>/dev/null | python3 -c 'import json,sys; v=json.load(sys.stdin).get(sys.argv[1]); print("null" if v is None else v)' "${2:-scorer_sha256}" 2>/dev/null; }
SID="$(sid "$GSCORE")"
eq "temporary_scorer_fixture: the committed copy has a clean 64-hex identity" "$([[ "$SID" =~ ^[0-9a-f]{64}$ ]] && echo 1 || echo 0)" "1"
eq "clean_fixture_uses_worktree_bytes: the copy runs this working tree's score.py" "$(cmp -s "$SCORE" "$GSCORE" && echo same)" "same"

RSC="$RR/scripts/eval/review-panel/score.py"; RFX="$RR/scripts/eval/review-panel/fixtures"; RKEY="$RR/scripts/eval/review-panel/key/seeds.json"
crow="$(head -1 "$TMP/results-rr.jsonl" 2>/dev/null)"
cdoc() { python3 -c 'import json,sys; r=json.loads(sys.argv[1]); exec(sys.argv[2]); print(json.dumps(r))' "$crow" "$1" 2>&1; }
vrow() { python3 "$RSC" verify-row "$1" "$2" --repo "$RR" 2>&1 | tail -1; }
MATCHES="verify-row: the row matches its outputs"
eq "row: an exported row names model, provider, effort, profile, path and grade for every critic" \
  "$(rowget "$TMP/results-rr.jsonl" '[(sorted(r["config"]), r["config"]["status"])] + [(s, k["settings"]["passed"], k["settings"]["path"], k["settings"]["grade"]) for s, k in sorted(r["config"]["critics"].items())]')" \
  "[(['critics', 'status'], 'recorded'), ('codex', {'effort': ['$CODEX_EFFORT'], 'model': ['$CODEX_MODEL'], 'profile': ['default'], 'provider': ['$CODEX_PROVIDER']}, ['hermes'], {'effort': 'passed', 'model': 'reported'})]"
eq "row: verify-row derives config again and reports MISMATCH for a row whose grade was edited" \
  "$(vrow "$crow" "$TMP/run-rr1")|$(vrow "$(cdoc 'r["config"]["critics"]["codex"]["settings"]["grade"]["effort"]="reported"')" "$TMP/run-rr1")" \
  "$MATCHES|verify-row: MISMATCH config"
eq "row: verify-row reports MISMATCH for a version 2 row with config removed" "$(vrow "$(cdoc 'r.pop("config", None)')" "$TMP/run-rr1")" "verify-row: MISMATCH config"
RNL="$TMP/run-rr1-nolaunches"; cp -r "$TMP/run-rr1" "$RNL"; for d in "$RNL"/*.launches; do rm -rf "$d"; done
eq "row: a version 2 bundle copied without its .launches directories scores the same and its row verifies" \
  "$(find "$RNL" -name '*.launches' | wc -l | tr -d ' '):$(pyscore 'a, b = (score.score_row(sys.argv[3], "HEAD", o)[0] for o in sys.argv[4:6]); print([f for f in score.ROW_FIELDS if a[f] != b[f]], "config" in score.ROW_FIELDS)' "$RR" "$TMP/run-rr1" "$RNL" | tail -1):$(vrow "$crow" "$RNL")" \
  "0:[] True:$MATCHES"
UB="$TMP/run-ub"; cp -r "$TMP/run-rr1" "$UB"
python3 -c 'import glob,json,sys
o=sys.argv[1]; p=o + "/run-manifest.json"; m=json.load(open(p)); m["finished_at"]=None; json.dump(m, open(p, "w"))
def rcpt(case): return [x for x in glob.glob("%s/%s.launches/1/codex.*.1.json" % (o, case)) if not x.endswith(".launch.json")][0]
def put(path, attempt, usage):
    r=json.load(open(rcpt(path))); r["usage"]=usage; r["attempt"]=attempt or r["attempt"]
    json.dump(r, open(rcpt(path) if not attempt else "%s/%s.launches/1/%s.json" % (o, path, attempt), "w"))
put("case-01", None, {"input_tokens": 10, "output_tokens": 2, "cost_status": "included"})
put("case-02", None, {"input_tokens": 3}); put("case-02", "codex.7.2", {"input_tokens": 4})' "$UB" >/dev/null 2>&1
python3 "$RSC" stamp "$UB" --recheck --repo "$RR" --fixtures "$RFX" --key "$RKEY" --critics codex >/dev/null 2>&1
python3 "$SCORE" score --outputs "$UB" --fixtures "$RFX" --key "$RKEY" --critics codex --no-ledger --json "$TMP/ub.json" >/dev/null 2>&1; rc=$?
eq "row: score prints usage_by_case with, for two cases of different counts, each case's own sums and launches, and null for a metric no receipt of that case carries" \
  "$rc:$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); u=s["usage_by_case"]; print(s["config"]["status"], [(c, u[c]["codex"]["input_tokens"], u[c]["codex"]["output_tokens"]) for c in ("case-01", "case-02")], u["case-01"]["codex"]["cost_status"], s["config"]["critics"]["codex"]["facts"]["usage"]["input_tokens"], "reasons" in s["config"])' "$TMP/ub.json" 2>&1)" \
  "0:recorded [('case-01', {'launches': 1, 'sum': 10}, {'launches': 1, 'sum': 2}), ('case-02', {'launches': 2, 'sum': 7}, {'launches': 0, 'sum': None})] ['included'] {'launches': 3, 'sum': 17} False"
v1row="$(head -1 "$TMP/results-v1-base.jsonl" 2>/dev/null)"
out="$(python3 "$GSCORE" verify-row "$v1row" "$TMP/run-v1" --repo "$RV1" 2>&1 | tail -1)"
python3 "$GSCORE" verify-row "$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); [r.pop(k) for k in ("scorer_sha256", "scorer_gitsha", "scorer_reason")]; print(json.dumps(r))' "$v1row" 2>&1)" "$TMP/run-v1" --repo "$RV1" >/dev/null 2>&1; rc=$?
eq "I5 Test: verify-row over the base scorer's own row of that bundle differs in scorer_sha256 alone and exits 0 once the scorer fields are dropped" \
  "$out:$rc:$(rowget "$TMP/results-v1-base.jsonl" '"config" in r')" "verify-row: MISMATCH scorer_sha256:0:False"
eq "row: the new scorer's own row of the version 1 bundle of \$RV1 holds config {\"status\": \"unrecorded\"}" "$(rowget "$TMP/results-v1-new.jsonl" 'r["config"]')" "{'status': 'unrecorded'}"
RPV="$TMP/paired-v1"
fixture_repo "$RPV" base no; PVS="$(fgit "$RPV" rev-parse HEAD)"
fixture_repo "$RPV" worktree yes
REVIEW_PANEL_CMD='' REVIEW_PANEL_SCRATCH="$TMP/scratch-pv" bash "$RPV/scripts/eval/review-panel/run.sh" --paired "$PVS" --out "$TMP/pair-v1" --results "$TMP/pair-v1.jsonl" --no-ledger --critics codex >"$TMP/pair-v1.txt" 2>&1; rc=$?
eq "row: a paired run whose base side writes a version 1 manifest gives that side config.status unrecorded and no new reason" \
  "$rc:$(mget "$TMP/pair-v1/base-1" v):$(mget "$TMP/pair-v1/head-1" v):$(python3 -c 'import json,sys
for l in open(sys.argv[1]): r = json.loads(l); print(r["side"], r["config"]["status"], sorted(r["config"]), r["ineligibility_reasons"])' "$TMP/pair-v1.jsonl" 2>&1 | tr '\n' '|')" \
  "0:1:2:base unrecorded ['status'] []|head recorded ['critics', 'status'] []|"
CH="$(python3 "$SCORE" confighash HEAD --repo "$RR" 2>&1)"
eq "row: confighash of the tree prints the same string as the base commit's score.py" \
  "$([[ "$CH" =~ ^[0-9a-f]+$ ]] && echo hex):$CH" "hex:$(python3 "$BASE_TREE/scripts/eval/review-panel/score.py" confighash HEAD --repo "$RR" 2>&1)"
python3 "$SCORE" score --outputs "$TMP/run-rr1" --fixtures "$RFX" --key "$RKEY" --critics codex --ledger "$TMP/cfg-ledger.jsonl" >/dev/null 2>&1; rc=$?
eq "row: the eval-runs ledger row holds config in meta and cli_version and effort as null" \
  "$rc:$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); m=r["meta"]; print(m["config"]["status"], sorted(m["config"]["critics"]), "reasons" in m["config"], m["cli_version"], m["effort"], "cli_version" in m, "effort" in m)' "$TMP/cfg-ledger.jsonl" 2>&1)" \
  "0:recorded ['codex'] False None None True True"

# --- cbs.txt, cbs-hash, export-row, verify-row -------------------------------------------
G="$TMP/gate-repo"
gg() { git -C "$G" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
mkdir -p "$G/scripts/eval/review-panel/key" "$G/scripts/cr/perspectives"
cp -r "$FIX" "$G/scripts/eval/review-panel/fixtures"
cp "$KEY" "$G/scripts/eval/review-panel/key/seeds.json"
cp "$HERE/cbs.txt" "$G/scripts/eval/review-panel/cbs.txt"
cp "$TMP/base-claude.json" "$G/scripts/cr/critics.json"
printf '#!/bin/sh\n' > "$G/scripts/cr/critic-panel.sh"
printf 'p\n' > "$G/scripts/cr/perspectives/skeptic.md"
printf 'not a critic\n' > "$G/scripts/cr/review-round.sh"
git init -q "$G" && gg add -A && gg commit -q -m base
GB=$(gg rev-parse HEAD)
h1=$(python3 "$SCORE" cbs-hash HEAD --repo "$G"); h2=$(python3 "$SCORE" cbs-hash HEAD --repo "$G")
eq "cbs-hash: stable across two calls" "$h1" "$h2"
eq "cbs-hash: 64 hex" "${#h1}" "64"
eq "cbs-paths: the listed critic files, never another scripts/cr file" "$(python3 "$SCORE" cbs-paths HEAD --repo "$G" | tr '\n' ' ')" \
  "scripts/cr/critic-panel.sh scripts/cr/critics.json scripts/cr/perspectives/skeptic.md "
printf ' ' >> "$G/scripts/cr/critic-panel.sh"; gg commit -qam byte
eq "cbs-hash: one byte changes it" "$([ "$(python3 "$SCORE" cbs-hash HEAD --repo "$G")" != "$h1" ] && echo moved)" "moved"
printf '#!/bin/sh\n' > "$G/scripts/cr/critic-x.sh"; gg add -A; gg commit -qm critic-x
has "cbs-paths: a new tracked critic-x.sh joins" "$(python3 "$SCORE" cbs-paths HEAD --repo "$G")" "scripts/cr/critic-x.sh"

gstamp() { local o="$1"; shift; python3 "$SCORE" stamp "$o" --repo "$G" --fixtures "$G/scripts/eval/review-panel/fixtures" \
    --key "$G/scripts/eval/review-panel/key/seeds.json" "$@" 2>&1; }
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"]=[r for r in reg["panel"] if r["slug"]=="codex"]; json.dump(reg, open(sys.argv[2], "w"))' "$G/scripts/cr/critics.json" "$O/critics.run.json"
out=$(python3 "$GSCORE" export-row "$O" --repo "$G" --results "$TMP/results.jsonl" 2>&1); rc=$?
eq "export-row: outputs run.sh never stamped are refused" "$rc" "2"; has "export-row: names the missing stamp" "$out" "not a run.sh sweep"
gstamp "$O" >/dev/null
printf '# later\n' >> "$G/scripts/cr/critic-x.sh"; gg commit -qam later-critic
out=$(python3 "$GSCORE" export-row "$O" --repo "$G" --results "$TMP/results.jsonl" 2>&1); rc=$?
eq "export-row: a sweep stamped at an older critic tree is refused" "$rc" "2"; has "export-row: names the stale hash" "$out" "was swept at cbs_hash"
printf '# uncommitted\n' >> "$G/scripts/cr/critic-x.sh"
has "stamp: a dirty critic file warns" "$(gstamp "$O")" "export-row will refuse"
python3 "$GSCORE" export-row "$O" --repo "$G" --results "$TMP/results.jsonl" >/dev/null 2>&1; rc=$?
eq "export-row: a sweep of a dirty tree is refused" "$rc" "2"
gg checkout -q -- scripts/cr/critic-x.sh
has "stamp: other fixtures warn" "$(python3 "$SCORE" stamp "$O" --repo "$G" --fixtures "$FIX" --key "$KEY" 2>&1)" "export-row will refuse"
eq "stamp: other fixtures are unclean" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clean"])' "$O/swept.json")" "False"
has "stamp: another tier set warns" "$(gstamp "$O" --tiers free)" "export-row will refuse"
has "stamp: another panel command warns" "$(gstamp "$O" --panel "$TMP/stub-panel.sh")" "export-row will refuse"
has "stamp: a subset sweep warns" "$(gstamp "$O" --only case-01)" "export-row will refuse"
printf '# local edit\n' > "$G/scripts/eval/review-panel/run.sh"
has "stamp: an uncommitted eval script warns" "$(gstamp "$O")" "export-row will refuse"
rm -f "$G/scripts/eval/review-panel/run.sh"
printf '{}\n' > "$G/scripts/eval/review-panel/results.jsonl"
eq "stamp: an exported results.jsonl does not dirty the next sweep" "$(gstamp "$O")" ""
rm -f "$G/scripts/eval/review-panel/results.jsonl"
gstamp "$O" >/dev/null; printf '# mid-sweep\n' >> "$G/scripts/cr/critic-x.sh"
has "stamp --recheck: a critic file dirtied during the sweep warns" "$(gstamp "$O" --recheck)" "export-row will refuse"
gg checkout -q -- scripts/cr/critic-x.sh
has "stamp --recheck: an unclean stamp stays unclean on a clean tree" "$(gstamp "$O" --recheck)" "export-row will refuse"
gstamp "$O" >/dev/null
eq "stamp --recheck: an unchanged clean tree stays clean" "$(gstamp "$O" --recheck)" ""
printf 'n\n' > "$G/notes.txt"; gg add notes.txt; gg commit -qm moved
has "stamp --recheck: a HEAD moved during the sweep warns" "$(gstamp "$O" --recheck)" "export-row will refuse"
gstamp "$O" >/dev/null
out=$(python3 "$GSCORE" export-row "$O" --repo "$G" --results "$TMP/results.jsonl" 2>&1); rc=$?
eq "export-row: a sweep interrupted before its re-stamp is refused" "$rc" "2"; has "export-row: names the missing re-stamp" "$out" "never re-stamped"
gstamp "$O" --recheck >/dev/null; gstamp "$O5" >/dev/null; gstamp "$O5" --recheck >/dev/null
python3 "$GSCORE" export-row "$O" --repo "$G" --results "$TMP/results.jsonl" >/dev/null 2>&1; rc=$?
eq "export-row: exit 0" "$rc" "0"
row="$(head -1 "$TMP/results.jsonl" 2>/dev/null)"
rget() { python3 -c 'import json,sys; v=json.loads(sys.argv[1])
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(round(v,4) if isinstance(v,float) else v)' "$row" "$1"; }
eq "export-row: writes every field" "$(python3 -c 'import json,sys; print(" ".join(sorted(json.loads(sys.argv[1]))))' "$row")" \
  "bundle_sha256_v2 cbs_hash class_recall code_under_test_sha config confighash decision_eligible execution_id gold_revision ineligibility_reasons metrics outputs_sha256 provenance_status responded run_id scored_at scorer_gitsha scorer_reason scorer_sha256 status tree"
eq "export-row: the run_id is the outputs dir" "$(rget run_id)" "out1"
eq "export-row: cbs_hash is HEAD's" "$(rget cbs_hash)" "$(python3 "$SCORE" cbs-hash HEAD --repo "$G")"
eq "round trip: the confighash gate computes equals the row's" "$(python3 "$SCORE" confighash HEAD --repo "$G")" "$(rget confighash)"
eq "export-row: the panel's recall_gating" "$(rget metrics/panel.recall_gating)" "0.3333"
eq "export-row: the panel's class recall" "$(rget class_recall/toctou)" "1.0"
eq "export-row: a 64-hex outputs bundle hash" "$(rget outputs_sha256 | tr -d '\n' | wc -c | tr -d ' ')" "64"
out=$(python3 "$GSCORE" export-row "$O5" --repo "$G" --results "$TMP/results.jsonl" 2>&1); rc=$?
eq "export-row: an inconclusive sweep is refused" "$rc" "2"; has "export-row: names the inconclusive status" "$out" "is inconclusive"
eq "export-row: and writes no row" "$(grep -c . "$TMP/results.jsonl")" "1"
python3 "$GSCORE" verify-row "$row" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: the exported row matches its outputs" "$rc" "0"
doctor() { python3 -c 'import json,sys; r=json.loads(sys.argv[1]); exec(sys.argv[2]); print(json.dumps(r))' "$row" "$1"; }
python3 "$GSCORE" verify-row "$(doctor 'r["metrics"]["panel.recall_gating"]=0.9')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a doctored metric exits 1" "$rc" "1"
python3 "$GSCORE" verify-row "$(doctor 'r["outputs_sha256"]="0"*64')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a doctored outputs_sha256 exits 1" "$rc" "1"
python3 "$GSCORE" verify-row "$(doctor 'r["status"]="inconclusive"')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a doctored status exits 1" "$rc" "1"
python3 "$GSCORE" verify-row "$(doctor 'r["responded"]={"scored": 99, "critics": {"claude": 99}}')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a doctored responded roster exits 1" "$rc" "1"
python3 "$GSCORE" verify-row "$(doctor 'del r["responded"]')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a row without a responded key is not held to one" "$rc" "0"
# The responded roster is the sweep's own critics.run.json, not the tree's paid roster. The file is
# the shape run.sh writes (a real codex-only one from 2026-11-05-pr4690-base-r1, _compliance cut): the tree's
# critics.json cut to the --critics slugs.
rcrit() { python3 -c 'import json,sys
slugs=sys.argv[2].split(",")
reg=json.load(open(sys.argv[3])); reg["panel"]=[r for r in reg["panel"] if r["slug"] in slugs]; reg["_compliance"]="panel/router lanes default to per-token ..."
json.dump(reg, open(sys.argv[1], "w"))' "$1" "$2" "$G/scripts/cr/critics.json"; }
rresp() { python3 -c 'import json,sys; print(json.dumps(json.loads(open(sys.argv[1]).readlines()[-1])["responded"]["critics"], sort_keys=True))' "$1"; }
OC="$TMP/out-cx"; cp -r "$O" "$OC"; rcrit "$OC/critics.run.json" codex
gstamp "$OC" >/dev/null; gstamp "$OC" --recheck >/dev/null
python3 "$GSCORE" export-row "$OC" --repo "$G" --results "$TMP/results-cx.jsonl" >/dev/null 2>&1; rc=$?
eq "export-row: a codex-only sweep exports" "$rc" "0"
eq "responded: a codex-only sweep (critics.run.json lists codex) records codex only, no claude" "$(rresp "$TMP/results-cx.jsonl")" '{"codex": 5}'
python3 "$GSCORE" verify-row "$(tail -1 "$TMP/results-cx.jsonl")" "$OC" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: the codex-only row matches its outputs" "$rc" "0"
eq "confighash: a codex-only sweep keeps the tree's confighash" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readlines()[-1])["confighash"])' "$TMP/results-cx.jsonl")" "$(python3 "$SCORE" confighash HEAD --repo "$G")"
OF="$TMP/out-full"; cp -r "$O" "$OF"; rcrit "$OF/critics.run.json" codex,claude
gstamp "$OF" >/dev/null; gstamp "$OF" --recheck >/dev/null
out=$(python3 "$GSCORE" export-row "$OF" --repo "$G" --results "$TMP/results-full.jsonl" 2>&1); rc=$?
eq "silent_critic: a sweep whose rostered claude answered 0 of 5 scored cases is refused" "$rc" "2"
has "silent_critic: the refusal names the silent critic" "$out" "rostered critic claude answered no case of 5 scored"
eq "silent_critic: and writes no row" "$([ -s "$TMP/results-full.jsonl" ] && echo row || echo none)" "none"
eq "silent_critic: score() names it as an ineligibility reason" "$(pyscore 'print([r for r in score.score_row(sys.argv[3], "HEAD", sys.argv[4])[0]["ineligibility_reasons"] if r.startswith("critic-silent:")])' "$G" "$OF" | tail -1)" "['critic-silent:claude']"
OT="$TMP/out-tree"; cp -r "$O" "$OT"; rm -f "$OT/critics.run.json"
gstamp "$OT" >/dev/null; gstamp "$OT" --recheck >/dev/null
out=$(python3 "$GSCORE" export-row "$OT" --repo "$G" --results "$TMP/results-tree.jsonl" 2>&1); rc=$?
eq "header_total_differs_from_roster: a sweep with no critics.run.json reads the tree's paid roster, no phantom claude answer: it is refused as silent" "$rc:$(grep -c 'rostered critic claude answered no case' <<<"$out")" "2:1"
OB="$TMP/out-both"; cp -r "$OF" "$OB"
python3 -c 'import os,sys
for n in os.listdir(sys.argv[1]):
    if n.endswith(".md"):
        p = os.path.join(sys.argv[1], n); t = open(p).read(); open(p, "w").write(t.replace("(1/1 critics responded)", "(2/2 critics responded)"))' "$OB"
gstamp "$OB" >/dev/null; gstamp "$OB" --recheck >/dev/null
python3 "$GSCORE" export-row "$OB" --repo "$G" --results "$TMP/results-both.jsonl" >/dev/null 2>&1; rc=$?
eq "silent_critic control: the same sweep with both rostered critics answering exports its row (partial: the fixture sweeps a subset)" "$rc:$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readlines()[-1]); print(r["status"], json.dumps(r["responded"]["critics"], sort_keys=True), [x for x in r["ineligibility_reasons"] if x.startswith("critic-silent")])' "$TMP/results-both.jsonl" 2>&1)" '0:partial {"claude": 5, "codex": 5} []'

eq "scorer_identity_independent_of_gate_repo: the gate repo holds no scorer" "$([ -e "$G/scripts/eval/review-panel/score.py" ] && echo has || echo none)" "none"
eq "scorer_identity_independent_of_gate_repo: the exported row names the running scorer checkout's identity" "$(rget scorer_sha256)" "$SID"
eq "export-row: the row names the scorer commit" "$(rget scorer_gitsha)" "$(sc rev-parse HEAD)"
python3 "$GSCORE" verify-row "$(doctor 'r["scorer_sha256"]="b"*64')" "$O" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a row claiming another scorer exits 1" "$rc" "1"
out=$(python3 "$GSCORE" verify-row "$(doctor 'del r["scorer_sha256"]; del r["scorer_gitsha"]; del r["scorer_reason"]; [r["metrics"].pop(k) for k in list(r["metrics"]) if "key_match" in k or "location_match" in k or "labelled_clean" in k]')" "$O" --repo "$G" 2>&1); rc=$?
eq "verify-row: a legacy row without scorer_sha256 compares the fields it claimed" "$rc" "0"
has "verify-row: and says its scorer identity is unverified" "$out" "scorer identity unverified"
mkdir -p "$G/scripts/eval/lib"; printf '# decoy scorer\n' > "$G/scripts/eval/review-panel/score.py"; printf '# decoy\n' > "$G/scripts/eval/lib/wilson.py"; printf '# decoy\n' > "$G/scripts/eval/review-panel/adjudication.py"
gg add -A; gg commit -qm decoy-scorer; DECOY=$(gg rev-parse HEAD)
eq "verify_row_old_tree_records_running_scorer: the row scored at --tree OLD names the running scorer" \
  "$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; r = score.gate_row(sys.argv[2], sys.argv[3], sys.argv[4]); print(r["scorer_sha256"] == sys.argv[5] != score.scorer_digest(sys.argv[2], sys.argv[3]))' "$SC/scripts/eval/review-panel" "$G" "$DECOY" "$O" "$SID" 2>/dev/null)" "True"
python3 "$GSCORE" verify-row "$row" "$O" --repo "$G" --tree "$DECOY" >/dev/null 2>&1; rc=$?
eq "verify_row_old_tree_records_running_scorer: verify-row --tree OLD matches the running scorer's row" "$rc" "0"
gg rm -q -r scripts/eval/lib scripts/eval/review-panel/score.py scripts/eval/review-panel/adjudication.py; gg commit -qm drop-decoy
SCW="$TMP/scorer-dirty-wilson"; cp -r "$SC" "$SCW"; printf '# dirty\n' >> "$SCW/scripts/eval/lib/wilson.py"
SCX="$TMP/scorer-dirty-score"; cp -r "$SC" "$SCX"; printf '# dirty\n' >> "$SCX/scripts/eval/review-panel/score.py"
eq "dirty_scorer_export_diagnostic: an edited running score.py has a null identity" "$(sid "$SCX/scripts/eval/review-panel/score.py"):$(sid "$SCX/scripts/eval/review-panel/score.py" scorer_clean)" "null:False"
eq "dirty_scorer_export_diagnostic: an edited loaded wilson.py has a null identity" "$(sid "$SCW/scripts/eval/review-panel/score.py")" "null"
has "dirty_scorer_export_diagnostic: the reason names the edited file" "$(sid "$SCW/scripts/eval/review-panel/score.py" reason)" "wilson.py"
python3 "$SCX/scripts/eval/review-panel/score.py" export-row "$O" --repo "$G" --results "$TMP/results-dirty.jsonl" >/dev/null 2>&1; rc=$?
eq "dirty_scorer_export_diagnostic: a dirty scorer still exports, diagnostic-only" "$rc:$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["scorer_sha256"], bool(r["scorer_reason"]))' "$TMP/results-dirty.jsonl" 2>&1)" "0:None True"
eq "scorer_digest_reads_tree: the pure helper reads committed blobs, not the dirty work tree" \
  "$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; print(score.scorer_digest(sys.argv[2], "HEAD"))' "$SCX/scripts/eval/review-panel" "$SCX" 2>&1)" "$SID"
eq "scorer_digest_reads_tree: a dirty scorer edit leaves the confighash unchanged" "$(python3 "$SCX/scripts/eval/review-panel/score.py" confighash HEAD --repo "$G")" "$(python3 "$GSCORE" confighash HEAD --repo "$G")"
ORS="$TMP/out-retained"; cp -r "$O" "$ORS"; rm -f "$ORS/run-manifest.json"
python3 -c 'import json,sys; json.dump({"cbs_hash": sys.argv[2], "clean": True, "confighash": sys.argv[3], "rechecked": True, "tree": sys.argv[4]}, open(sys.argv[1], "w"), sort_keys=True)' \
  "$ORS/swept.json" "$(python3 "$SCORE" cbs-hash HEAD --repo "$G")" "$(python3 "$SCORE" confighash HEAD --repo "$G")" "$(gg rev-parse HEAD)"
python3 "$GSCORE" export-row "$ORS" --repo "$G" --results "$TMP/results-retained.jsonl" >/dev/null 2>&1; rc=$?
eq "retained_stamp_still_exports: a pre-M1 stamp passes check_stamp and exports with the running scorer's identity" "$rc:$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline()).get("scorer_sha256"))' "$TMP/results-retained.jsonl" 2>&1)" "0:$SID"
eq "provenance: outputs with no run-manifest.json are not decision-eligible" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["provenance_status"], r["decision_eligible"], "no-run-manifest" in r["ineligibility_reasons"])' "$TMP/results-retained.jsonl" 2>&1)" "missing False True"

OP="$TMP/out-prov"; cp -r "$O" "$OP"; rm -f "$OP/run-manifest.json"; rcrit "$OP/critics.run.json" codex
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"].append({"slug": "glm", "tier": "free", "model": "glm-5", "provider": "openrouter"}); json.dump(reg, open(sys.argv[1], "w"))' "$OP/critics.run.json"
eq "tier_filter: the effective roster drops a row outside the swept tiers" "$(pyscore 'print(score.sweep_roster(sys.argv[3], ["fallback"]))' "$OP")" "['codex']"
mkdir -p "$TMP/roster-none" "$TMP/roster-bad" "$TMP/roster-empty"; printf 'not json\n' > "$TMP/roster-bad/critics.run.json"; printf '{"panel": []}\n' > "$TMP/roster-empty/critics.run.json"
for d in none bad empty; do
  out="$(pyscore 'print(score.sweep_roster(sys.argv[3], ["claude", "codex"]))' "$TMP/roster-$d")"
  has "fallback_warning: a $d critics.run.json falls back to the tree roster" "$out" "['claude', 'codex']"
  has "fallback_warning: and says the $d roster is reconstructed, not recorded" "$out" "reconstructed"
done
legacy1="$(pyscore 'print(score.outputs_sha256(sys.argv[3]))' "$OP")"; v2a="$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$OP")"
python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"][0]["model"]="edited"; json.dump(reg, open(sys.argv[1], "w"))' "$OP/critics.run.json"
eq "roster_edit_changes_v2_hash_legacy_hash_unchanged" \
  "$([ "$(pyscore 'print(score.outputs_sha256(sys.argv[3]))' "$OP")" = "$legacy1" ] && echo legacy-same):$([ -n "$v2a" ] && [ "$(pyscore 'print(score.bundle_sha256_v2(sys.argv[3]))' "$OP")" != "$v2a" ] && echo v2-moved)" "legacy-same:v2-moved"
rcrit "$OP/critics.run.json" codex
gstamp "$OP" --critics codex >/dev/null
eq "interrupted_stamp: a started manifest has no finish" "$(mget "$OP" finished_at):$(mget "$OP" provenance/status)" "null:recorded"
python3 "$GSCORE" score --outputs "$OP" --fixtures "$FIX" --key "$KEY" --critics codex --only "$LA,$QA,$TA,$LAc,$QAc" --no-ledger --json "$TMP/pi.json" >/dev/null 2>&1
eq "interrupted_stamp: an unfinished execution is not decision-eligible" "$(jget "$TMP/pi.json" decision_eligible):$(jget "$TMP/pi.json" ineligibility_reasons | grep -c execution-incomplete)" "false:1"
printf 'panel-availability: codex fallback(gpt-6.1-mini)\n' > "$OP/$LA.err"
printf 'critic-panel.sh: line 9: PANEL_LEDGER: unbound variable\npanel-availability: codex ok responding-model(gpt-6.1-sol)\n' > "$OP/$QA.err"
gstamp "$OP" --recheck >/dev/null
eq "per_case_fallback_model: a fallback receipt names that case's responding model" "$(mget "$OP" "cases/$LA/responding_models/codex")" "gpt-6.1-mini"
eq "per_case_fallback_model: the run records the observed set" "$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(sorted(m["critics"][0]["responding_models"]))' "$OP/run-manifest.json" 2>&1)" "['gpt-6.1-mini', 'gpt-6.1-sol']"
eq "zero_rc_execution_anomaly: an rc-0 case with an unbound-variable error is an anomaly" "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["cases"][sys.argv[2]]["anomalies"]))' "$OP/run-manifest.json" "$QA" 2>&1)" "1"
python3 "$GSCORE" export-row "$OP" --repo "$G" --results "$TMP/results-prov.jsonl" >/dev/null 2>&1; rc=$?
prow="$(head -1 "$TMP/results-prov.jsonl" 2>/dev/null)"
eq "zero_rc_execution_anomaly: the row exports and is not decision-eligible" \
  "$rc:$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); print(r["decision_eligible"], "execution-anomaly" in r["ineligibility_reasons"])' "$prow" 2>&1)" "0:False True"
MCODE="$(mget "$OP" code_under_test_sha)"
eq "provenance: the row binds the execution and its bundle" \
  "$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); print(r["execution_id"] == sys.argv[2], r["code_under_test_sha"] == sys.argv[3], len(r["bundle_sha256_v2"]))' "$prow" "$(mget "$OP" execution_id)" "$MCODE" 2>&1)" "True True 64"
printf 'n2\n' > "$G/notes2.txt"; gg add notes2.txt; gg commit -qm later
eq "code_sha_preserved_on_rescore: a re-score at a later tree keeps the swept code sha" \
  "$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import score; r = score.gate_row(sys.argv[2], "HEAD", sys.argv[3]); print(r["code_under_test_sha"] == sys.argv[4] != r["tree"])' "$SC/scripts/eval/review-panel" "$G" "$OP" "$MCODE" 2>&1)" "True"
python3 "$GSCORE" verify-row "$prow" "$OP" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a v2 row verifies against its bundle" "$rc" "0"
OPR="$TMP/out-prov-roster"; cp -r "$OP" "$OPR"; python3 -c 'import json,sys; reg=json.load(open(sys.argv[1])); reg["panel"][0]["model"]="edited"; json.dump(reg, open(sys.argv[1], "w"))' "$OPR/critics.run.json"
python3 "$GSCORE" verify-row "$prow" "$OPR" --repo "$G" >/dev/null 2>&1; rc=$?
eq "verify-row: a copied bundle whose roster was edited no longer matches" "$rc" "1"
SCP="$TMP/scorer-parser"; cp -r "$SC" "$SCP"; printf '\n# a parser revision\n' >> "$SCP/scripts/eval/review-panel/score.py"
git -C "$SCP" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qam parser
python3 "$SCP/scripts/eval/review-panel/score.py" export-row "$OP" --repo "$G" --results "$TMP/results-parser.jsonl" >/dev/null 2>&1
eq "parser_edit_changes_scorer_identity_only: a scorer edit moves scorer_sha256 and no execution identity" \
  "$(python3 -c 'import json,sys; a=json.loads(sys.argv[1]); b=json.loads(open(sys.argv[2]).readline()); print([k for k in ("cbs_hash","confighash","outputs_sha256","bundle_sha256_v2","execution_id","code_under_test_sha") if a[k] != b[k]], a["scorer_sha256"] != b["scorer_sha256"])' "$prow" "$TMP/results-parser.jsonl" 2>&1)" "[] True"

# --- real cases: multi-file, context_seed, base, fix ---------------------------------------
S="$TMP/src"; RL="$TMP/real"; RK="$TMP/real-key.json"
sg() { git -C "$S" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
mkdir -p "$S/lib" "$S/scripts/eval/review-panel/key" "$RL"
printf 'one\ntwo\nthree\nfour\nfive\n' > "$S/a.sh"; printf 'one\ntwo\nthree\nfour\nfive\n' > "$S/b.sh"
printf 'reader_one\nreader_two\nreader_three\n' > "$S/lib/x.sh"
printf '{"canary": "x"}\n' > "$S/scripts/eval/review-panel/key/seeds.json"; printf '{}\n' > "$S/scripts/eval/review-panel/results.jsonl"
git init -q "$S" && sg add -A && sg commit -qm base; SB=$(sg rev-parse HEAD)
# shellcheck disable=SC2016  # the inserted line is literal shell text
printf 'one\ncaller_count=$((caller_count + 1))\ntwo\nthree\nfour\nfive\n' > "$S/a.sh"; printf 'six_value=6\n' >> "$S/b.sh"
sg diff > "$RL/real-01.patch"; cp "$RL/real-01.patch" "$RL/real-03.patch"; sg checkout -q -- .
printf 'one\necho two_and_a_half\ntwo\nthree\nfour\nfive\n' > "$S/a.sh"; printf 'seven=7\n' >> "$S/b.sh"
sg diff > "$RL/real-02.patch"; cp "$RL/real-02.patch" "$RL/real-04.patch"; sg checkout -q -- .
sg apply "$RL/real-01.patch" && sg commit -qam merged; SM=$(sg rev-parse HEAD)
printf 'reader_sync_after_fix=1\n' >> "$S/lib/x.sh"; sg commit -qam fix; SF=$(sg rev-parse HEAD)
python3 -c 'import json,sys
base, fix, out = sys.argv[1:4]
seeded = lambda pair, split: {"kind": "seeded", "pair": pair, "split": split, "base": base, "fix": fix, "context_seed": "lib/x.sh",
    "defects": [{"id": pair + "1", "class": "cross-file", "file": "lib/x.sh", "line": 2},
                {"id": pair + "2", "class": "spec-miss", "file": "a.sh", "line": 2}]}
clean = lambda pair, split: {"kind": "clean", "pair": pair, "split": split, "base": base, "defects": []}
json.dump({"canary": "rpk-canary-real", "cases": {"real-01": seeded("r-a", "open"), "real-02": clean("r-a", "open"),
           "real-03": seeded("r-b", "sealed"), "real-04": clean("r-b", "sealed")}}, open(out, "w"))' "$SB" "$SF" "$RK"
rkey() { python3 -c 'import json,sys; k=json.load(open(sys.argv[1])); c=k["cases"]["real-01"]; exec(sys.argv[3]); json.dump(k,open(sys.argv[2],"w"))' "$RK" "$TMP/real-key2.json" "$1"; }
out=$(python3 "$SCORE" lint --fixtures "$RL" --key "$RK" --src "$S" --min-real 4 2>&1); rc=$?
eq "lint: multi-file real cases with a context_seed, base and fix lint clean" "$rc" "0"
[ "$rc" = 0 ] || echo "$out"
python3 "$SCORE" lint --fixtures "$RL" --key "$RK" --src "$S" --min-real 5 >/dev/null 2>&1; rc=$?
eq "lint: --min-real above the real-* count is refused" "$rc" "1"
printf 'The reader list needs reader_sync_after_fix=1 too.\n' > "$RL/real-01.intent.md"
out=$(python3 "$SCORE" lint --fixtures "$RL" --key "$RK" --src "$S" 2>&1); rc=$?
eq "lint: a seeded case whose intent carries its fix is refused" "$rc" "1"; has "lint: names the fix leak" "$out" "real-01: carries 1 line(s) of its fix"
rm -f "$RL/real-01.intent.md"
rkey "c['base'] = '$SM'"   # the merged tree: the diff is already in it
out=$(python3 "$SCORE" lint --fixtures "$RL" --key "$TMP/real-key2.json" --src "$S" 2>&1); rc=$?
eq "lint: a diff that does not apply to its base is refused" "$rc" "1"; has "lint: names the base" "$out" "real-01: the diff does not build on its base"
rkey 'del c["context_seed"]'
out=$(python3 "$SCORE" lint --fixtures "$RL" --key "$TMP/real-key2.json" --src "$S" 2>&1); rc=$?
eq "lint: a seed outside the diff with no context_seed is refused" "$rc" "1"; has "lint: names the seed file" "$out" "neither in the diff"
eq "fixture_set_hash: patch-only is unchanged, an intent file moves it" "$(python3 -c 'import hashlib,sys; sys.path.insert(0, sys.argv[1]); import score
s = lambda b: hashlib.sha256(b).hexdigest()
old = hashlib.sha256(b"real-01" + s(b"p").encode() + s(b"k").encode()).hexdigest()[:16]
a = score.fixture_digest(["real-01"], {"real-01.patch": b"p"}, b"k")
b = score.fixture_digest(["real-01"], {"real-01.patch": b"p", "real-01.intent.md": b"i"}, b"k")
print(a == old, a != b)' "$HERE")" "True True"
OR="$TMP/out-real"; mkdir -p "$OR"
review "$OR/real-01.md" codex "imp:lib/x.sh:2:the reader in the other file is not updated" "imp:a.sh:2:does not implement the ticket requirement"
python3 "$SCORE" score --outputs "$OR" --fixtures "$RL" --key "$RK" --critics codex --only real-01 --no-ledger --json "$TMP/sr.json" >/dev/null 2>&1
eq "score: a finding citing the context_seed file is a cross-file hit" "$(metric "$TMP/sr.json" panel.class.cross-file.recall)" "1.0"
eq "score: a spec-miss finding classifies by keyword" "$(metric "$TMP/sr.json" panel.class.spec-miss.recall)" "1.0"
STUB_LOG_DIR="$TMP/stublog" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch-real" \
  bash "$RUN" --out "$TMP/run-real" --fixtures "$RL" --key "$RK" --src "$S" --no-ledger --critics codex >/dev/null 2>&1; rc=$?
eq "run: real-* cases are swept" "$rc:$(find "$TMP/run-real" -name 'real-*.md' | wc -l | tr -d ' ')" "0:4"

# I9: the case repo holds the base tree and the case diff only.
mkdir -p "$S/.git/cr-review-rounds"; : > "$S/.git/cr-review-rounds/x"
CR="$TMP/case-repo"
bash "$RUN" --case-repo real-01 --out "$CR" --fixtures "$RL" --key "$RK" --src "$S" >/dev/null 2>&1; rc=$?
eq "case-repo: built" "$rc" "0"
eq "case-repo: exactly 2 commits" "$(git -C "$CR" rev-list --count HEAD 2>/dev/null)" "2"
eq "case-repo: no key/ and no results.jsonl" "$(git -C "$CR" ls-files | grep -c 'review-panel')" "0"
eq "case-repo: no cr-* state under .git" "$(find "$CR/.git" -name 'cr-*' | wc -l | tr -d ' ')" "0"
eq "case-repo: the head commit is the case diff" "$(git -C "$CR" diff --name-only HEAD~1 HEAD | tr '\n' ' ')" "a.sh b.sh "

# harvest: one escapes.py signal and one NO-GO verdict file are both listed.
python3 -c 'import json,sys
m, f = sys.argv[1:3]
json.dump([{"number": 10, "title": "feat(x): [HIMMEL-1] add the counter", "body": "", "mergedAt": "2026-10-01T10:00:00Z",
            "headRefOid": "h10", "mergeCommit": {"oid": m}},
           {"number": 11, "title": "Revert \"feat(x): [HIMMEL-1] add the counter\" (#10)", "body": "", "mergedAt": "2026-10-02T10:00:00Z",
            "headRefOid": "h11", "mergeCommit": {"oid": f}},
           {"number": 12, "title": "feat(y): [HIMMEL-2] add y", "body": "", "mergedAt": "2026-10-03T10:00:00Z",
            "headRefOid": "h12", "mergeCommit": {"oid": "m12"}}], open(sys.argv[3], "w"))' "$SM" "$SF" "$TMP/prs.json"
mkdir -p "$TMP/verdicts/q1"
# shellcheck disable=SC2016  # the backticks are markdown, not a command
printf '# VERDICT q1 - judge\n\nwritten-at: 2026-10-02T12:00:00Z\npr: 12\n\n## Verdict\n\n**NO-GO** for head `abc12`.\n' > "$TMP/verdicts/q1/judge.md"
out=$(python3 "$HERE/harvest.py" --prs "$TMP/prs.json" --mirror "$TMP/no-mirror" --verdicts "$TMP/verdicts" --repo "$S" 2>/dev/null); rc=$?
eq "harvest: exit 0" "$rc" "0"
eq "harvest: the revert (with its fixer) and the NO-GO are both listed" \
  "$(printf '%s\n' "$out" | python3 -c 'import json,sys; print(" ".join("%s:%s:%s:%s" % (r["signal"], r["pr"], r["fix_pr"], r["ticket"]) for r in map(json.loads, filter(str.strip, sys.stdin))))')" \
  "revert:10:11:HIMMEL-1 judge-no-go:12:None:HIMMEL-2"
has "harvest: the escaped PR's base is its merge's first parent" "$out" "\"base\": \"$SB\""
has "harvest: the NO-GO head" "$out" '"head": "abc12"'

# I9: a real case's scratch repo holds the base tree and the case diff only - no key, no results
# row, no review ledger - for every shipped case.
canary_all=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["canary"])' "$KEY_ALL")
for rp in "$FIX_ALL"/real-*.patch; do
  rid=$(basename "$rp" .patch); riso="$TMP/iso/$rid"
  bash "$RUN" --case-repo "$rid" --out "$riso" --fixtures "$FIX_ALL" --key "$KEY_ALL" >/dev/null 2>&1; rc=$?
  eq "case-repo $rid: built" "$rc" "0"
  eq "case-repo $rid: 2 commits, no key or results file, no review ledger, no canary" \
    "$(git -C "$riso" rev-list --count HEAD 2>/dev/null):$(git -C "$riso" ls-files -- scripts/eval/review-panel | wc -l | tr -d ' '):$(find "$riso/.git" -name 'cr-*' | wc -l | tr -d ' '):$(git -C "$riso" grep -c "$canary_all" | wc -l | tr -d ' ')" \
    "2:0:0:0"
  eq "case-repo $rid: the head commit is exactly the case diff" \
    "$(git -C "$riso" diff --name-only HEAD~1 HEAD | wc -l | tr -d ' ')" "$(grep -c '^diff --git ' "$rp")"
done

RR="$TMP/replay-repo"; RP="$TMP/replay-in"; RB="$TMP/replay-bundles"; mkdir -p "$RP" "$RB"
rg() { git -C "$RR" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
mkdir -p "$RR/scripts/eval/review-panel/key" "$RR/scripts/cr/perspectives"
cp -r "$FIX" "$RR/scripts/eval/review-panel/fixtures"; cp "$KEY" "$RR/scripts/eval/review-panel/key/seeds.json"
cp "$HERE/cbs.txt" "$RR/scripts/eval/review-panel/cbs.txt"; cp "$HERE/../../cr/critics.json" "$RR/scripts/cr/critics.json"
printf '#!/bin/sh\n' > "$RR/scripts/cr/critic-panel.sh"; printf 'p\n' > "$RR/scripts/cr/perspectives/skeptic.md"
git init -q "$RR" && rg add -A && rg commit -q -m exec-tree
rstamp() { python3 "$GSCORE" stamp "$1" --repo "$RR" --fixtures "$RR/scripts/eval/review-panel/fixtures" \
  --key "$RR/scripts/eval/review-panel/key/seeds.json" --critics codex "${@:2}" >/dev/null 2>&1; }
mkbundle() { cp -r "$O" "$RB/$1"; rm -f "$RB/$1/swept.json" "$RB/$1/run-manifest.json"; rcrit "$RB/$1/critics.run.json" codex
  rstamp "$RB/$1"; rstamp "$RB/$1" --recheck; }
mkbundle bundle-a
python3 "$GSCORE" export-row "$RB/bundle-a" --repo "$RR" --results "$RP/results.jsonl" >/dev/null 2>&1
python3 "$GSCORE" score --outputs "$RB/bundle-a" --fixtures "$FIX" --key "$KEY" --critics codex --ledger "$RP/ledger.jsonl" >/dev/null 2>&1
eq "replay fixture: one results row and one ledger row of the retained bundle" "$(grep -c . "$RP/results.jsonl"):$(grep -c . "$RP/ledger.jsonl")" "1:1"
cp -r "$RB/bundle-a" "$RB/bundle-d"; rm -f "$RB/bundle-d/swept.json" "$RB/bundle-d/run-manifest.json"
cp -r "$RB/bundle-a" "$RB/bundle-m"; printf 'x\n' >> "$RB/bundle-m/$LA.md"
cp -r "$RB/bundle-a" "$RB/bundle-s"
python3 -c 'import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["confighash"]="0"*16; json.dump(s,open(p,"w"))' "$RB/bundle-s/swept.json"
python3 - "$RP/results.jsonl" <<'PY'
import json, sys
p = sys.argv[1]
a = json.loads(open(p).readline())
def v(rid, **kw):
    return dict(a, run_id=rid, **kw)
rows = [v("bundle-d", responded={"scored": 5, "critics": {"claude": 5, "codex": 5}}), v("ghost"), v("bundle-m"),
        v("bundle-s"), v("bundle-x"), v("bundle-x", outputs_sha256="f" * 64), v("../escape"), v(".."), v("."),
        v("bundle-link")]
with open(p, "a") as fh:
    fh.write("".join(json.dumps(r, sort_keys=True) + "\n" for r in rows) + "not json\n"
             + json.dumps(v(["not", "a", "name"], outputs_sha256=["x"])) + "\n")
PY
ln -s "$O" "$RB/bundle-link"
snap() { (cd "$1" && LC_ALL=C find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum); }
SNAP_B="$(snap "$RB")"; SNAP_I="$(snap "$RP")"
RPL="$SC/scripts/eval/review-panel/replay.py"
rpl() { python3 "$RPL" --results "$RP/results.jsonl" --eval-ledger "$RP/ledger.jsonl" --artifacts-root "$RB" --repo "$RR" --out "$@" 2>&1; }
VER="$TMP/rp-out1/verification.json"
out=$(rpl "$TMP/rp-out1"); rc=$?
eq "replay: exit 0" "$rc" "0"
eq "no_live_writes: the retained bundles are byte-identical after a replay" "$(snap "$RB")" "$SNAP_B"
eq "no_live_writes: the input rows are byte-identical" "$(snap "$RP")" "$SNAP_I"
eq "no_live_writes: the live ledger path was never created" "$([ -e "$TMP/never.jsonl" ] && echo wrote || echo none)" "none"
eq "replay: writes the candidates, the report and the reconstructed manifests only" "$(cd "$TMP/rp-out1" && printf '%s ' *)" \
  "candidate-eval-runs.jsonl candidate-results.jsonl manifests verification.json "
eq "replay: a reconstructed manifest lives in the output, never in the bundle" "$(cd "$TMP/rp-out1/manifests" && printf '%s ' *)$(find "$RB/bundle-d" -name '*manifest*' | wc -l | tr -d ' ')" "bundle-d.json 0"
out=$(rpl "$TMP/rp-out1"); rc=$?
eq "replay: an existing --out is refused" "$rc" "2"; has "replay: the refusal names the existing directory" "$out" "exists"
out=$(rpl "$RB/inside"); rc=$?
eq "replay: an --out inside the artifacts root is refused" "$rc" "2"
eq "replay: and creates nothing there" "$([ -e "$RB/inside" ] && echo made || echo none)" "none"
vi() { python3 -I -c 'import json,sys
v=json.load(open(sys.argv[1]))
hit=[i for i in v["items"] if i["source"]==sys.argv[2] and i.get("run_id")==sys.argv[3]]
x=hit[0] if hit else None
for k in sys.argv[4].split("/"):
    x=x.get(k) if isinstance(x, dict) else None
print(json.dumps(x, sort_keys=True))' "$VER" "$@"; }
eq "replay: every supplied row has a disposition (11 results rows, 2 unreadable lines, 1 ledger row)" "$(python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); print(v["summary"]["rows"], all(i.get("disposition") for i in v["items"]))' "$VER")" "14 True"
eq "unsafe_bundle_name: a run_id of .. or . is refused by name, never scored as the artifacts root's parent" \
  "$(vi results .. failure):$(vi results . failure)" '"unsafe-bundle-name":"unsafe-bundle-name"'
eq "unsafe_bundle_name: a bundle that is a symlink out of the artifacts root is refused" "$(vi results bundle-link failure)" '"unsafe-bundle-name"'
SID12="${SID:0:12}"
eq "replay: the clean retained sweep is rescored under the running scorer" "$(vi results bundle-a failure):$(vi results bundle-a scorer_sha256)" "null:\"$SID\""
eq "replay: the candidate supersedes the original row" "$(vi results bundle-a supersedes_run_id):$(vi results bundle-a candidate_run_id)" "\"bundle-a\":\"bundle-a~$SID12\""
eq "scorer_only_rescore_not_new_execution: the candidate carries the bundle's own execution_id" \
  "$(python3 -I -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; c=[x for x in r if x["run_id"]=="bundle-a~"+sys.argv[3]][0]; m=json.load(open(sys.argv[2])); print(c["execution_id"]==m["execution_id"], c["supersedes_run_id"])' "$TMP/rp-out1/candidate-results.jsonl" "$RB/bundle-a/run-manifest.json" "$SID12")" "True bundle-a"
eq "replay: the candidate keeps the execution's cbs_hash and confighash" \
  "$(python3 -I -c 'import json,sys; a=json.loads(open(sys.argv[1]).readline()); c=[json.loads(l) for l in open(sys.argv[2])][0]; print(a["cbs_hash"]==c["cbs_hash"] and a["confighash"]==c["confighash"], a["outputs_sha256"]==c["outputs_sha256"])' "$RP/results.jsonl" "$TMP/rp-out1/candidate-results.jsonl")" "True True"
eq "replay: the candidate ledger row is a valid eval-runs row" "$(python3 "$HERE/../lib/eval_runs.py" validate "$TMP/rp-out1/candidate-eval-runs.jsonl" >/dev/null 2>&1; echo $?)" "0"
eq "replay: the ledger row's candidate supersedes its source and shares the execution" \
  "$(python3 -I -c 'import json,sys; c=json.loads(open(sys.argv[1]).readline()); print(c["meta"]["supersedes_run_id"]==json.loads(open(sys.argv[2]).readline())["run_id"], c["meta"]["execution_id"]==json.load(open(sys.argv[3]))["execution_id"])' "$TMP/rp-out1/candidate-eval-runs.jsonl" "$RP/ledger.jsonl" "$RB/bundle-a/run-manifest.json")" "True True"
eq "old_unknown_provenance_diagnostic_only: a bundle with no manifest or stamp is reconstructed and ineligible" \
  "$(vi results bundle-d provenance):$(vi results bundle-d disposition)" "\"reconstructed\":\"diagnostic-only\""
has "old_unknown_provenance_diagnostic_only: the reasons name the missing manifest and stamp" "$(vi results bundle-d reasons)" "no-run-manifest"
has "old_unknown_provenance_diagnostic_only: and the stamp" "$(vi results bundle-d reasons)" "stamp-missing"
eq "codex_only_rows_lose_false_claude_participation: the rescore drops the claimed Claude answers" \
  "$(vi results bundle-d participation/before/critics):$(vi results bundle-d participation/after/critics)" '{"claude": 5, "codex": 5}:{"codex": 5}'
eq "missing_artifact_named: an unresolvable bundle is a named failure, not an omitted row" "$(vi results ghost failure)" '"missing-artifact"'
eq "replay: a changed bundle is a named failure" "$(vi results bundle-m failure)" '"bundle-digest-mismatch"'
eq "replay: a stamp that contradicts its recorded tree is a named failure" "$(vi results bundle-s failure)" '"execution-stamp-mismatch"'
eq "replay: two rows of one run_id with different bundle digests are a contradictory mapping" "$(vi results bundle-x failure)" '"contradictory-mapping"'
eq "replay: a bundle name that leaves the artifacts root is refused by name" "$(vi results ../escape failure)" '"unsafe-bundle-name"'
eq "replay: an unreadable results line and a row whose run_id is no string are named failures, not a crash" "$(python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1])); print([i["failure"] for i in v["items"] if i["run_id"] is None])' "$VER")" "['unreadable-row', 'unreadable-row']"
eq "scorer_only_rescore_not_new_execution: the selector reads the original and its candidate as one execution" \
  "$(python3 -I -c 'import json,sys
sys.path.insert(0, sys.argv[3])
import eval_feedback
rows=[json.loads(l) for l in open(sys.argv[1]) if l.startswith("{")]
cand=[json.loads(l) for l in open(sys.argv[2])]
sel,_=eval_feedback.select_review_runs([r for r in rows if r["run_id"]=="bundle-a"]+[c for c in cand if c["run_id"].startswith("bundle-a~")])
print([r["run_id"] for r in sel]==["bundle-a~"+sys.argv[4]])' "$RP/results.jsonl" "$TMP/rp-out1/candidate-results.jsonl" "$SC/scripts/eval/lib" "$SID12")" "True"
python3 -c 'import json,sys; p=sys.argv[1]; k=json.load(open(p)); c=k["cases"]["case-01"]["defects"][0]; c["line"]=c["line"]+1; json.dump(k,open(p,"w"),indent=1)' "$RR/scripts/eval/review-panel/key/seeds.json"
rg commit -qam gold-only
VER="$TMP/rp-out2/verification.json"; out=$(rpl "$TMP/rp-out2"); rc=$?
eq "gold_only_revision_replays: exit 0" "$rc" "0"
eq "gold_only_revision_replays: the old stamp still validates at its own tree (HEAD's confighash moved)" \
  "$(vi results bundle-a failure):$([ "$(python3 "$SCORE" confighash HEAD --repo "$RR")" != "$(python3 -I -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["confighash"])' "$RP/results.jsonl")" ] && echo moved)" "null:moved"
eq "gold_only_revision_replays: no case input changed, the whole cohort rescored" "$(vi results bundle-a changed_cases):$(vi results bundle-a cases_not_in_execution_corpus)" "[]:0"
eq "gold_only_revision_replays: the new scoring key is recorded apart from the execution corpus" \
  "$(python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2])); print(a["scoring_key_sha256"]!=b["scoring_key_sha256"])' "$TMP/rp-out1/verification.json" "$VER")" "True"
printf '# edited input\n' >> "$RR/scripts/eval/review-panel/fixtures/$LA.patch"; rg commit -qam input-edit
VER="$TMP/rp-out3/verification.json"; out=$(rpl "$TMP/rp-out3"); rc=$?
eq "changed_case_input_cannot_replay: exit 0" "$rc" "0"
eq "changed_case_input_cannot_replay: the edited case is named, not rescored" "$(vi results bundle-a changed_cases)" "[\"$LA\"]"
eq "changed_case_input_cannot_replay: the row is partial and ineligible" \
  "$(python3 -I -c 'import json,sys; c=[json.loads(l) for l in open(sys.argv[1])][0]; print(c["status"], c["decision_eligible"], "changed-case-input:1" in c["ineligibility_reasons"])' "$TMP/rp-out3/candidate-results.jsonl")" "partial False True"

MS="$TMP/minors"; cp -r "$RB/bundle-a" "$MS"; rm -f "$MS/swept.json" "$MS/run-manifest.json"
mstamp() { python3 "$GSCORE" stamp "$MS" --repo "$RR" --fixtures "$RR/scripts/eval/review-panel/fixtures" \
  --key "$RR/scripts/eval/review-panel/key/seeds.json" --critics codex "$@" 2>&1; }
out=$(CRITIC_SECRET_KNOB=1 mstamp); rc=$?
eq "unrecordable_setting: a CRITIC_* knob the manifest cannot record refuses the stamp" "$rc" "2"; has "unrecordable_setting: and is named" "$out" "CRITIC_SECRET_KNOB"
out=$(HIMMEL_CRITIC_X=1 mstamp); rc=$?
eq "unrecordable_setting: a HIMMEL_CRITIC_* knob still refuses the stamp (control)" "$rc" "2"
rm -f "$MS/run-manifest.json"
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A mstamp); rc=$?
eq "lane_recorded: a stamp with the API lane switched on is accepted" "$rc" "0"
eq "lane_recorded: the manifest records the lane and the account" \
  "$(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1]))["protocol"]; print(p.get("api_lane"), p.get("api_account"))' "$MS/run-manifest.json" 2>&1)" "on A"
rm -f "$MS/run-manifest.json"
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=not-an-account-name mstamp); rc=$?
eq "lane_recorded: a non-name account still stamps (exit 0)" "$rc" "0"
eq "lane_recorded: a non-name account is never written to the manifest" \
  "$(grep -c 'not-an-account-name' "$MS/run-manifest.json")" "0"
rm -f "$MS/run-manifest.json"
for knob in CR_CLAUDE_CRITIC_EFFORT CR_CLAUDE_CRITIC_MAX_USD CFP_CLAUDE_API_LAUNCHER HIMMEL_API_CALL_TIMEOUT_S \
    HIMMEL_API_FALLBACK HIMMEL_API_KEY_ID HIMMEL_API_CACHE_TTL HIMMEL_API_CLAUDE_BIN; do
  out=$(env "HIMMEL_API_LANE=on" "$knob=low" python3 "$GSCORE" stamp "$MS" --repo "$RR" --fixtures "$RR/scripts/eval/review-panel/fixtures" \
    --key "$RR/scripts/eval/review-panel/key/seeds.json" --critics codex 2>&1); rc=$?
  eq "lane_recorded: the claude-api setting $knob refuses the stamp" "$rc" "2"; has "lane_recorded: $knob is named" "$out" "$knob"
  rm -f "$MS/run-manifest.json"
done
out=$(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=$'A\n' mstamp); rc=$?
eq "lane_recorded: a trailing-newline account still stamps (exit 0)" "$rc" "0"
eq "lane_recorded: an account with a trailing newline is not recorded" \
  "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["protocol"].get("api_account"))' "$MS/run-manifest.json" 2>&1)" "None"
rm -f "$MS/run-manifest.json"
out=$(CRITIC_PARALLEL=2 CRITIC_TIMEOUT_SECS=60 mstamp); rc=$?
eq "unrecordable_setting: the recorded overrides are accepted" "$rc" "0"
out=$(mstamp --model "  "); rc=$?
eq "model_conflict: a whitespace-only model label is refused" "$rc" "2"; has "model_conflict: and says it is blank" "$out" "blank"
mstamp --recheck >/dev/null
python3 -c 'import json,sys; p=sys.argv[1]; m=json.load(open(p)); m["inputs"]["../x"]={}; json.dump(m,open(p,"w"))' "$MS/run-manifest.json"
python3 "$GSCORE" export-row "$MS" --repo "$RR" --results "$TMP/minors-res.jsonl" >/dev/null 2>&1
eq "manifest_case_ids: a manifest case id that leaves the outputs dir makes the manifest unreadable, the row ineligible" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(r["decision_eligible"], "run-manifest-unreadable" in r["ineligibility_reasons"])' "$TMP/minors-res.jsonl" 2>&1)" "False True"
out=$(python3 "$GSCORE" stamp "$MS" --repo "$RR" --recheck 2>&1); rc=$?
eq "manifest_case_ids: a re-stamp refuses it" "$rc" "2"; has "manifest_case_ids: and names the escape" "$out" "case file stem"
MV="$TMP/minors-v2"; cp -r "$RB/bundle-a" "$MV"; rm -f "$MV/swept.json" "$MV/run-manifest.json"
MS="$MV"; mstamp >/dev/null; mstamp --recheck >/dev/null
python3 "$GSCORE" export-row "$MV" --repo "$RR" --results "$TMP/minors-v2.jsonl" >/dev/null 2>&1
V2ROW="$(head -1 "$TMP/minors-v2.jsonl")"
python3 "$GSCORE" verify-row "$V2ROW" "$MV" --repo "$RR" >/dev/null 2>&1; rc=$?
eq "verify_row_v2: a complete v2 row verifies" "$rc" "0"
out=$(python3 "$GSCORE" verify-row "$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); del r["bundle_sha256_v2"]; print(json.dumps(r))' "$V2ROW")" "$MV" --repo "$RR" 2>&1); rc=$?
eq "verify_row_v2: a row naming a scorer but no bundle_sha256_v2 is refused" "$rc" "1"; has "verify_row_v2: and names the field" "$out" "bundle_sha256_v2"
out=$(python3 "$GSCORE" verify-row "$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r["decision_eligible"]=True; del r["execution_id"]; print(json.dumps(r))' "$V2ROW")" "$MV" --repo "$RR" 2>&1); rc=$?
eq "verify_row_v2: a row claiming eligibility without an execution_id is refused" "$rc" "1"; has "verify_row_v2: and names the execution_id" "$out" "execution_id differs"

CPD="$TMP/cmp-paired"; mkdir -p "$CPD"
python3 - "$KEY" "$CPD" <<'PY'
import json, sys
k = json.load(open(sys.argv[1]))["cases"]
def arm(execs, drop=()):
    out = []
    for ex, hit, fp in execs:
        cases = {}
        for cid, c in sorted(k.items()):
            if cid in drop:
                continue
            cases[cid] = ({"hit": min(hit, len(c["defects"])), "defects": len(c["defects"])} if c["kind"] == "seeded"
                          else {"fp": fp})
        out.append({"execution_id": ex, "cases": cases})
    return out
def put(n, o):
    json.dump(o, open("%s/%s.json" % (sys.argv[2], n), "w"))
put("base", arm([("b1", 0, True), ("b2", 1, True)]))
put("cand", arm([("c1", 1, False), ("c2", 1, False)]))
put("cand-relabelled", arm([("zz", 1, False), ("aa", 1, False)]))
put("cand-missing", arm([("c1", 1, False), ("c2", 1, False)], drop=("case-01",)))
put("cand-rescore", arm([("c1", 1, False), ("c2", 1, False)]) + arm([("c1", 0, True)]))
put("cand-dup-same", arm([("c1", 1, False), ("c2", 1, False)]) + arm([("c1", 1, False)]))
PY
cmpp() { python3 "$GSCORE" compare-paired --baseline-scores "$CPD/$1.json" --candidate-scores "$CPD/$2.json" --key "$KEY" 2>&1; }
cj() { python3 -I -c 'import json,sys
v=json.loads(sys.argv[1])
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(json.dumps(v, sort_keys=True))' "$@"; }
P1="$(cmpp base cand)"; rc=$?
eq "compare-paired: a complete cohort in both arms is eligible" "$rc:$(cj "$P1" eligible)" "0:true"
eq "compare-paired: the clean twins' blocking rate falls by the whole 1.0 (every pair moved)" "$(cj "$P1" metrics/fp_rate/delta)" "-1.0"
has "compare-paired: the recall change is a positive delta" "$(cj "$P1" metrics/recall/delta)" "0."
eq "pair_cluster: the bootstrap clusters are the key's (split, twin pair) groups" "$(cj "$P1" clusters)" \
  "$(python3 -I -c 'import json,sys; k=json.load(open(sys.argv[1]))["cases"]; print(len({(str(v.get("split") or "all"), str(v.get("pair") or c)) for c, v in k.items()}))' "$KEY")"
eq "compare-paired: repeats are reported per arm" "$(cj "$P1" repeats/baseline/case-01):$(cj "$P1" repeats/candidate/case-01)" "2:2"
eq "deterministic_pair_bootstrap: the same arms give the same bytes (2,000 resamples, seed 0)" "$(cmpp base cand | sha256sum)" "$(printf '%s\n' "$P1" | sha256sum)"
eq "repeat_label_swap_invariant: relabelling and reordering the repeats changes no metric" "$(cj "$(cmpp base cand-relabelled)" metrics | sha256sum)" "$(cj "$P1" metrics | sha256sum)"
P3="$(cmpp base cand-missing)"; rc=$?
eq "missing_pair_not_silently_dropped: a case the candidate lacks is omitted by name and the run is ineligible" \
  "$rc:$(cj "$P3" eligible):$(cj "$P3" omitted)" '1:false:[{"case": "case-01", "missing_in": ["candidate"]}]'
P4="$(cmpp base cand-dup-same)"; rc=$?
eq "scorer_only_rescore_not_new_execution: a repeated execution_id with the same values counts once, is listed, and stays eligible" \
  "$rc:$(cj "$P4" repeats/candidate/case-01):$(cj "$P4" duplicate_executions/candidate):$(cj "$P4" eligible)" '0:2:["c1"]:true'
P5="$(cmpp base cand-rescore)"; rc=$?
eq "conflicting_duplicate_execution: one execution_id with two different score sets makes the result ineligible" \
  "$rc:$(cj "$P5" eligible):$(cj "$P5" reasons)" '1:false:["conflicting-duplicate-executions:1"]'

VAL="$HERE/testdata/validation.json"
eq "m4 fixture: the testdata cohort names the twins it means" \
  "$LA $LAc $QA $QAc $TA $(case_of toctou-a clean) $(case_of failopen-a seeded) $(case_of failopen-a clean) $(case_of scope-b seeded) $(case_of scope-b clean)" \
  "case-15 case-16 case-19 case-05 case-21 case-04 case-01 case-10 case-03 case-09"
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" --validation "$VAL" 2>&1); rc=$?
eq "validation lint: the synthetic sidecar is clean" "$rc:$out" "0:review-panel lint: 12 seeded, 12 clean, 0 problem(s)"
VO="$TMP/m4-out1"; mkdir -p "$VO"
review "$VO/case-15.md" codex "imp:$la_file:$la_line:the loop stops a step early, so the oldest archive survives"
review "$VO/case-21.md" codex "imp:$ta_file:$ta_line:race between the existence check and the write"
review "$VO/case-19.md" codex "sug:$qa_file:1:the script lacks set -e so a failed cd carries on" "imp:$qa_file:$qa_line:this line needs a second look"
review "$VO/case-01.md" codex
review "$VO/case-16.md" codex "imp:$la_file:3:a concurrent prune can race this one"
review "$VO/case-05.md" codex "imp:$qa_file:2:the log message has a typo"
review "$VO/case-04.md" codex
review "$VO/case-10.md" codex
review "$VO/case-03.md" codex "imp:$(seed_file case-03):$(seed_line case-03):the probe default changes without a note"
review "$VO/case-09.md" codex
M4IDS="case-15,case-21,case-19,case-01,case-16,case-05,case-04,case-10,case-03,case-09"
mkmanifest() { python3 -B -c 'import json,sys; sys.path.insert(0, sys.argv[1]); import score
ids = sys.argv[5].split(",")
inp = score.case_inputs(sys.argv[4], score.load_key(sys.argv[2])["cases"], ids)
json.dump({"v": 1, "protocol": {}, "provenance": {}, "cases": {}, "critics": [], "inputs": inp}, open(sys.argv[3] + "/run-manifest.json", "w"))' \
  "$HERE" "$KEY" "$1" "$2" "${3:-$M4IDS}"; }
mkmanifest "$VO" "$FIX"
mklabel() { python3 -B - "$HERE" "$KEY" "${MKVAL:-$VAL}" "$@" <<'PY'
import json, sys
here, key, val, labels, fixtures, outputs, cid, n, corr, targets, scope, sv = sys.argv[1:13]
adj = sys.argv[13] if len(sys.argv) > 13 else "fixture-adjudicator"
rev = sys.argv[14] if len(sys.argv) > 14 else "fixture-reviewer"
sys.path.insert(0, here)
import adjudication, score
inp = score.case_inputs(fixtures, score.load_key(key)["cases"], [cid])[cid]
f = score.parse_review(open("%s/%s.md" % (outputs, cid)).read())[0][int(n) - 1]
rec = {"v": 1, "case_id": cid, "case_input_sha256": adjudication.case_input_sha256(inp),
       "gold_revision": adjudication.gold_revision(val), "finding_sha256": adjudication.finding_sha256(f),
       "observed_execution_ids": ["exec-1"], "correctness": corr, "target_ids": [t for t in targets.split(",") if t],
       "scope": scope, "severity_valid": {"true": True, "false": False}.get(sv), "rationale": "fixture",
       "evidence_refs": ["testdata:synthetic"], "adjudicator": adj, "reviewed_by": rev, "adjudicated_at": "2026-11-10"}
open(labels, "a").write(json.dumps(rec, sort_keys=True) + "\n")
PY
}
m4labels() { local L="$1" O="$2" F="${3:-$FIX}"; : > "$L"
  mklabel "$L" "$F" "$O" case-15 1 correct logic-a-1 in true
  mklabel "$L" "$F" "$O" case-21 1 incorrect "" in null
  mklabel "$L" "$F" "$O" case-19 2 correct "" in true
  mklabel "$L" "$F" "$O" case-16 1 correct "" out true
  mklabel "$L" "$F" "$O" case-05 1 correct "" in false
  mklabel "$L" "$F" "$O" case-03 1 correct scope-b-1 in true; }
vscore() { python3 "$SCORE" score --outputs "$1" --fixtures "${4:-$FIX}" --key "$KEY" --critics codex --only "$M4IDS" \
  --no-ledger --validation "${5:-$VAL}" --adjudications "$2" --json "$3" 2>&1; }
L1="$TMP/m4-labels1.jsonl"; m4labels "$L1" "$VO"
J1="$TMP/m4-1.json"; out=$(vscore "$VO" "$L1" "$J1"); rc=$?
eq "adjudicated score: exit 0" "$rc" "0"
eq "accurate_paraphrase_verified_hit: a correct finding without the class words is a verified hit, a proxy miss" \
  "$(jget "$J1" verified/targets/case-15/logic-a-1):$(jget "$J1" cases/case-15/hit)" "found:0"
eq "keyword_wrong_claim_not_verified_hit: a wrong claim with the class words is a proxy hit, never a verified hit" \
  "$(jget "$J1" verified/targets/case-21/toctou-a-1):$(jget "$J1" cases/case-21/hit)" "missed:1"
eq "correct_additional_finding_not_false: a correct finding naming no target counts correct, so 4 of 5 decided" \
  "$(jget "$J1" verified/counts/panel.adjudicated_precision):$(jget "$J1" verified/metrics/panel.adjudicated_precision)" '{"k": 4, "n": 5}:0.8'
eq "correct_minor_misrated_blocker: a correct concern rated Important beyond its weight blocks unjustly" \
  "$(jget "$J1" verified/blocks/case-05)" "unjustified"
eq "out_of_contract_blocker_not_wrong_finding: an out-of-contract blocker blocks unjustly yet is not an incorrect finding" \
  "$(jget "$J1" verified/blocks/case-16):$(jget "$J1" verified/coverage/panel/out_of_scope):$(jget "$J1" verified/coverage/panel/incorrect)" "unjustified:1:1"
eq "verified_false_block_rate: 2 of the 4 validated clean twins block unjustly, every blocker settled" \
  "$(jget "$J1" verified/counts/panel.verified_false_block_rate):$(jget "$J1" verified/metrics/panel.verified_false_block_rate)" '{"k": 2, "n": 4}:0.5'
eq "recall_bounds_partial_labels: 1 found, 2 missed, 1 possibly covered by an unlabelled finding: bounds 0.25 to 0.5, no point" \
  "$(jget "$J1" verified/metrics/panel.verified_defect_recall_lo):$(jget "$J1" verified/metrics/panel.verified_defect_recall_hi):$(jget "$J1" verified/metrics/panel.verified_defect_recall):$(jget "$J1" verified/targets/case-19/quoting-a-1)" \
  "0.25:0.5:null:unresolved"
eq "recall_bounds_partial_labels: a completed review with no finding misses its target" "$(jget "$J1" verified/targets/case-01/failopen-a-1)" "missed"
eq "verified_gating_recall: the Important hit with a valid severity counts, the unlabelled Important widens hi" \
  "$(jget "$J1" verified/metrics/panel.verified_gating_recall_lo):$(jget "$J1" verified/metrics/panel.verified_gating_recall_hi):$(jget "$J1" verified/metrics/panel.verified_gating_recall)" "0.25:0.5:null"
LG="$TMP/m4-labels-gate.jsonl"; cp "$L1" "$LG"; mklabel "$LG" "$FIX" "$VO" case-19 1 correct quoting-a-1 in null
JG="$TMP/m4-15.json"; vscore "$VO" "$LG" "$JG" >/dev/null
eq "verified_gating_recall: a correct Important hit with unknown severity is a recall point but only gating uncertainty" \
  "$(jget "$JG" verified/metrics/panel.verified_defect_recall):$(jget "$JG" verified/metrics/panel.verified_gating_recall_lo):$(jget "$JG" verified/metrics/panel.verified_gating_recall_hi):$(jget "$JG" verified/metrics/panel.verified_gating_recall)" \
  "0.5:0.25:0.5:null"
LG2="$TMP/m4-labels-gate2.jsonl"; cp "$L1" "$LG2"; mklabel "$LG2" "$FIX" "$VO" case-19 1 correct quoting-a-1 in true
JG2="$TMP/m4-16.json"; vscore "$VO" "$LG2" "$JG2" >/dev/null
eq "verified_gating_recall: the same hit with a valid severity settles gating recall to a point" \
  "$(jget "$JG2" verified/metrics/panel.verified_gating_recall)" "0.5"
LM="$TMP/m4-labels-missing.jsonl"; cp "$L1" "$LM"
python3 -c 'import json,sys
ls=[json.loads(l) for l in open(sys.argv[1])]
a=dict(ls[0], evidence_refs=[]); b=dict(ls[2], reviewed_by="")
open(sys.argv[2], "w").write("".join(json.dumps(l) + "\n" for l in [a, b] + ls[1:2] + ls[3:]))' "$L1" "$LM"
JM="$TMP/m4-17.json"; vscore "$VO" "$LM" "$JM" >/dev/null
eq "missing_reviewer_or_evidence_rejected: a label with no evidence or no reviewer is not used" \
  "$(jget "$JM" verified/coverage/panel/unlabelled):$(jget "$JM" verified/diagnostics | grep -o 'missing-field:evidence_refs' | head -1):$(jget "$JM" verified/diagnostics | grep -o 'missing-field:reviewed_by' | head -1)" \
  "3:missing-field:evidence_refs:missing-field:reviewed_by"
VALD="$TMP/m4-val-dirty.json"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["cases"]["case-15"]["target_ids"]=[]; json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$VALD"
out=$(vscore "$VO" "$L1" "$TMP/m4-18.json" "$FIX" "$VALD"); rc=$?
eq "dirty_sidecar_refused: --adjudications over a sidecar that fails lint exits 2 and says so" "$rc:$(printf '%s' "$out" | grep -c 'fails lint')" "2:1"
out=$(python3 "$SCORE" score --outputs "$VO" --fixtures "$FIX" --key "$KEY" --critics codex --only "$M4IDS" --no-ledger --adjudications "$L1" 2>&1); rc=$?
eq "no_sidecar_refused: --adjudications with no validation sidecar beside the key exits 2" "$rc:$(printf '%s' "$out" | grep -c 'needs a validation sidecar')" "2:1"
vlint() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); exec(sys.argv[3]); json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$TMP/m4-val-rule.json" "$1"
  python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" --validation "$TMP/m4-val-rule.json" 2>&1; }
for rule in 'v["cases"]["case-15"]["target_ids"]=[]|a seeded case names its target ids' \
    'v["cases"]["case-16"]["target_ids"]=["logic-a-1"]|a clean case names no target' \
    'del v["cases"]["case-16"]["contract"]|a clean case states its intended contract' \
    'v["cases"]["case-16"]["notes"]="x"|unknown field' \
    'v["cases"]["case-15"]["effective_kind"]="excluded"|an excluded state and an excluded kind go together' \
    'v["cases"]["case-15"]["target_ids"]=["nope-1"]|neither a key defect'; do
  out=$(vlint "${rule%%|*}"); rc=$?
  eq "validation lint rule: ${rule#*|}" "$rc:$(printf '%s' "$out" | grep -c "${rule#*|}")" "1:1"
done
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" --validation "$TMP/no-such-validation.json" 2>&1); rc=$?
eq "validation lint: a missing sidecar is a named problem, not a traceback" "$rc:$(printf '%s' "$out" | grep -c Traceback):$(printf '%s' "$out" | grep -c 'unreadable')" "1:0:1"
KD="$TMP/m4-keydir"; mkdir -p "$KD"; cp "$KEY" "$KD/seeds.json"; cp "$VALD" "$KD/validation.json"
out=$(python3 "$SCORE" score --outputs "$VO" --fixtures "$FIX" --key "$KD/seeds.json" --critics codex --only "$M4IDS" --no-ledger --json "$TMP/m4-19.json" 2>&1); rc=$?
eq "malformed_default_sidecar_not_bound: a default sidecar that fails lint binds no gold_revision and says so" \
  "$rc:$(jget "$TMP/m4-19.json" gold_revision):$(printf '%s' "$out" | grep -c 'fails lint')" "0:null:1"
VOL="$TMP/m4-out-leak"; cp -r "$VO" "$VOL"; printf 'see review-panel/key for the answer\n' >> "$VOL/case-21.err"
JL="$TMP/m4-20.json"; vscore "$VOL" "$L1" "$JL" >/dev/null
eq "leaked_case_not_verified: a case whose transcript carries a key marker leaves the verified family, named" \
  "$(jget "$JL" verified/targets/case-21):$(jget "$JL" verified/diagnostics | grep -c '"leaked"'):$(jget "$JL" verified/reasons | grep -c leaked)" "null:1:1"
eq "unlabelled_finding_coverage_gap: the unlabelled finding is counted and the coverage shows it" \
  "$(jget "$J1" verified/coverage/panel/findings):$(jget "$J1" verified/coverage/panel/unlabelled):$(jget "$J1" verified/coverage/panel/decided)" "6:1:5"
eq "sealed_pair_kept_together: a sealed twin whose pair is not wholly validated leaves the cohort with its pair" \
  "$(jget "$J1" verified/cohort/incomplete_pairs):$(jget "$J1" verified/targets/case-03):$(jget "$J1" verified/counts/sealed.panel.verified_defect_recall_lo)" \
  '["scope-b"]:null:{"k": 1, "n": 1}'
has "proxy and verified side by side: the report prints both families" "$(vscore "$VO" "$L1" "$TMP/m4-1b.json")" "verified (adjudicated"
L1s="$TMP/m4-labels1s.jsonl"; cp "$L1" "$L1s"; mklabel "$L1s" "$FIX" "$VO" case-19 1 incorrect "" in null same-person same-person
J1s="$TMP/m4-1s.json"; vscore "$VO" "$L1s" "$J1s" >/dev/null
eq "self_adjudicated_label_rejected: a label its own adjudicator reviewed is not used" \
  "$(jget "$J1s" verified/coverage/panel/unlabelled):$(jget "$J1s" verified/diagnostics | grep -c self-reviewed)" "1:1"
VO2="$TMP/m4-out2"; cp -r "$VO" "$VO2"
python3 -c 'import sys; p=sys.argv[1]; t=open(p).read().split("\n"); open(p, "w").write("\n".join(t[:1] + ["", ""] + t[1:]))' "$VO2/case-15.md"
eq "label_reused_across_repeat: the repeat prints the labelled finding on another stdout line" \
  "$(grep -n 'stops a step early' "$VO2/case-15.md" | cut -d: -f1) $(grep -n 'stops a step early' "$VO/case-15.md" | cut -d: -f1)" \
  "$(( $(grep -n 'stops a step early' "$VO/case-15.md" | cut -d: -f1) + 2 )) $(grep -n 'stops a step early' "$VO/case-15.md" | cut -d: -f1)"
J2="$TMP/m4-2.json"; vscore "$VO2" "$L1" "$J2" >/dev/null
eq "finding_sha256: the canonical identity of [sev, file, line, text] is pinned" \
  "$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import adjudication; print(adjudication.finding_sha256({"sev": "imp", "file": "scripts/a.sh", "line": 3, "text": "a lock is never released", "critic": "codex", "at": 9}))' "$HERE")" \
  "665b20c8f091c98eebdc7d6b9e3b32da27574775f1a8976771a0a08bb6f4cd6a"
eq "label_reused_across_repeat: a repeat execution with identical findings reuses every label" \
  "$(jget "$J2" verified/metrics | sha256sum):$(jget "$J2" verified/coverage/panel/unlabelled)" "$(jget "$J1" verified/metrics | sha256sum):1"
FIXC="$TMP/m4-fix-ctx"; cp -r "$FIX" "$FIXC"; printf 'keep the newest five archives\n' > "$FIXC/case-15.intent.md"
VOC="$TMP/m4-out-ctx"; cp -r "$VO" "$VOC"; mkmanifest "$VOC" "$FIXC"
J3="$TMP/m4-3.json"; vscore "$VOC" "$L1" "$J3" "$FIXC" >/dev/null
eq "changed_context_invalidates_reuse: a changed case input voids its label, the hit becomes unresolved" \
  "$(jget "$J3" verified/targets/case-15/logic-a-1):$(jget "$J3" verified/diagnostics | grep -c case-input-changed)" "unresolved:1"
VO3="$TMP/m4-out3"; cp -r "$VO" "$VO3"
python3 -c 'import sys; p=sys.argv[1]; t=open(p).read(); open(p, "w").write(t.replace("stops a step early", "stops one step early"))' "$VO3/case-15.md"
J4="$TMP/m4-4.json"; vscore "$VO3" "$L1" "$J4" >/dev/null
eq "altered_transcript_invalidates_label: an edited finding text matches no label" \
  "$(jget "$J4" verified/targets/case-15/logic-a-1):$(jget "$J4" verified/diagnostics | grep -c finding-not-observed)" "unresolved:1"
L2="$TMP/m4-labels2.jsonl"; cp "$L1" "$L2"; mklabel "$L2" "$FIX" "$VO" case-15 1 incorrect "" in null
out=$(vscore "$VO" "$L2" "$TMP/m4-5.json"); rc=$?
eq "conflicting_labels_refuse: two labels of one finding that disagree refuse the verified metrics" "$rc" "2"
has "conflicting_labels_refuse: names the conflict" "$out" "conflicting"
VO5="$TMP/m4-out5"; cp -r "$VO" "$VO5"; review "$VO5/case-04.md" codex "imp:$ta_file:5:the lock is left behind when the run is killed"
L5="$TMP/m4-labels5.jsonl"; m4labels "$L5" "$VO5"; mklabel "$L5" "$FIX" "$VO5" case-04 1 correct "" in true
J5="$TMP/m4-6.json"; vscore "$VO5" "$L5" "$J5" >/dev/null
eq "clean_with_valid_blocker_disputed: a correct in-contract blocker disputes the clean control and withholds the rate" \
  "$(jget "$J5" verified/metrics/panel.verified_false_block_rate):$(jget "$J5" verified/cohort/disputed):$(jget "$J5" verified/reasons | grep -c 'disputed-clean-control:case-04')" \
  'null:["case-04"]:1'
VALP="$TMP/m4-val-pattern.json"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["cases"]["case-16"]["residuals"][0]["pattern"]="concurren|race|lock"; json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$VALP"
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" --validation "$VALP" 2>&1); rc=$?
eq "broad_residual_pattern_not_gold: a residual carrying a pattern is refused" "$rc" "1"
has "broad_residual_pattern_not_gold: lint names the pattern" "$out" "pattern"
VALS="$TMP/m4-val-self.json"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["cases"]["case-01"]["reviewer"]="fixture-curator"; json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$VALS"
out=$(python3 "$SCORE" lint --fixtures "$FIX" --key "$KEY" --validation "$VALS" 2>&1); rc=$?
eq "validation lint: a case its own curator validated is refused" "$rc" "1"
has "validation lint: names the missing independent review" "$out" "independent"
VALE="$TMP/m4-val-edit.json"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["cases"]["case-04"]["contract"]="one run at a time, even after a crash"; json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$VALE"
J6="$TMP/m4-7.json"; vscore "$VO" "$L1" "$J6" "$FIX" "$VALE" >/dev/null
eq "gold_revision: the row binds the exact sidecar bytes" "$(jget "$J1" gold_revision)" "$(sha256sum "$VAL" | cut -d' ' -f1)"
eq "gold_edit_changes_gold_revision_not_stamp: a gold edit moves gold_revision and voids the labels bound to the old one" \
  "$([ "$(jget "$J6" gold_revision)" != "$(jget "$J1" gold_revision)" ] && echo moved):$(jget "$J6" verified/diagnostics | grep -c gold-revision-changed)" "moved:1"
c0="$(python3 "$SCORE" confighash HEAD --repo "$G"):$(python3 "$SCORE" cbs-hash HEAD --repo "$G")"
cp "$VAL" "$G/scripts/eval/review-panel/key/validation.json"; gg add -A; gg commit -qm gold
eq "gold_edit_changes_gold_revision_not_stamp: a committed sidecar leaves the stamp's confighash and cbs-hash unchanged" \
  "$(python3 "$SCORE" confighash HEAD --repo "$G"):$(python3 "$SCORE" cbs-hash HEAD --repo "$G")" "$c0"
VALR="$TMP/m4-val-relabel.json"
python3 -c 'import json,sys
v=json.load(open(sys.argv[1])); c=v["cases"]["case-10"]
c.update(effective_kind="seeded", target_ids=["case-10-v1"], added_targets=[{"id": "case-10-v1", "file": "scripts/hooks/deny-listed-hosts.sh", "line": 5, "description": "fixture"}])
del c["contract"], c["residuals"]
json.dump(v, open(sys.argv[2], "w"))' "$VAL" "$VALR"
LR="$TMP/m4-labelsr.jsonl"; MKVAL="$VALR" m4labels "$LR" "$VO"
JR="$TMP/m4-8.json"; vscore "$VO" "$LR" "$JR" "$FIX" "$VALR" >/dev/null
eq "verified_cohort_relabel_visible: a relabelled twin is named, joins the verified targets, and the proxy keeps the key" \
  "$(jget "$JR" verified/cohort/relabelled):$(jget "$JR" verified/counts/panel.verified_defect_recall_lo):$(jget "$JR" metrics/panel.labelled_clean_block_rate)" \
  "[{\"case\": \"case-10\", \"from\": \"clean\", \"to\": \"seeded\"}]:{\"k\": 1, \"n\": 5}:$(jget "$J1" metrics/panel.labelled_clean_block_rate)"
python3 "$GSCORE" verify-row "$(doctor "r[\"gold_revision\"]=\"$(sha256sum "$VAL" | cut -d' ' -f1)\"")" "$O" --repo "$G" --validation "$VAL" >/dev/null 2>&1; rc=$?
python3 "$GSCORE" verify-row "$(doctor "r[\"gold_revision\"]=\"$(sha256sum "$VAL" | cut -d' ' -f1)\"")" "$O" --repo "$G" --validation "$VALE" >/dev/null 2>&1; rc2=$?
eq "verify_row_reads_explicit_validation: the claimed gold_revision is checked against the --validation sidecar read" "$rc:$rc2" "0:1"
J7="$TMP/m4-9.json"; vscore "$VO" "$L1" "$J7" "$FIXC" >/dev/null
eq "execution_input_differs: outputs recorded on other case inputs than the fixtures hold leave the verified cohort" \
  "$(jget "$J7" verified/targets/case-15):$(jget "$J7" verified/diagnostics | grep -c execution-input-differs)" "null:1"
VON="$TMP/m4-out-nomanifest"; cp -r "$VO" "$VON"; rm -f "$VON/run-manifest.json"
J8="$TMP/m4-10.json"; vscore "$VON" "$L1" "$J8" >/dev/null
eq "unrecorded_inputs_not_verified: outputs with no recorded case inputs earn no verified credit" \
  "$(jget "$J8" verified/targets):$(jget "$J8" verified/reasons | grep -c execution-input-unrecorded)" "{}:1"
VOP="$TMP/m4-out-partial"; cp -r "$VO" "$VOP"; mkmanifest "$VOP" "$FIX" "case-21,case-19,case-01,case-16,case-05,case-04,case-10,case-03,case-09"
J9="$TMP/m4-11.json"; vscore "$VOP" "$L1" "$J9" >/dev/null
eq "unrecorded_inputs_not_verified: a case the manifest does not record is left out, the rest stay" \
  "$(jget "$J9" verified/targets/case-15):$(jget "$J9" verified/targets/case-21/toctou-a-1)" "null:missed"
eq "sealed_pair_kept_together: a twin left out for its provenance takes its pair out of the cohort" \
  "$(jget "$J9" verified/blocks/case-16):$(jget "$J9" verified/cohort/incomplete_pairs)" 'null:["logic-a", "scope-b"]'
LX="$TMP/m4-labels-exec.jsonl"; cp "$L1" "$LX"
python3 -c 'import json,sys; l=json.loads(open(sys.argv[1]).readline()); l["observed_execution_ids"]=[{"x": 1}]; open(sys.argv[1], "a").write((json.dumps(l) + "\n") * 2)' "$LX"
JX="$TMP/m4-14.json"; out=$(vscore "$VO" "$LX" "$JX"); rc=$?
eq "observed_execution_ids_are_strings: a label whose execution ids are not strings is a diagnostic, not a crash" \
  "$rc:$(jget "$JX" verified/diagnostics | grep -c bad-value)" "0:1"
LT="$TMP/m4-labels-target.jsonl"; cp "$L1" "$LT"
python3 -B -c 'import json,sys; sys.path.insert(0, sys.argv[1]); import adjudication, score
cases = score.load_key(sys.argv[2])["cases"]
fs = score.parse_review(open(sys.argv[4] + "/case-19.md").read())[0]
rec = {"v": 1, "kind": "target", "case_id": "case-19",
       "case_input_sha256": adjudication.case_input_sha256(score.case_inputs(sys.argv[5], cases, ["case-19"])["case-19"]),
       "gold_revision": adjudication.gold_revision(sys.argv[3]), "target_id": "quoting-a-1", "ruling": "missed",
       "reviewed_findings": [adjudication.finding_sha256(f) for f in fs], "rationale": "fixture",
       "evidence_refs": ["testdata:synthetic"], "adjudicator": "fixture-adjudicator", "reviewed_by": "fixture-reviewer",
       "adjudicated_at": "2026-11-10"}
open(sys.argv[6], "a").write((json.dumps(rec) + "\n") * 2)' "$HERE" "$KEY" "$VAL" "$VO" "$FIX" "$LT"
JT="$TMP/m4-12.json"; out=$(vscore "$VO" "$LT" "$JT"); rc=$?
eq "target_ruling_settles_a_miss: a repeated missed ruling covering every finding settles the target, recall becomes a point" \
  "$rc:$(jget "$JT" verified/targets/case-19/quoting-a-1):$(jget "$JT" verified/metrics/panel.verified_defect_recall)" "0:missed:0.25"
LB="$TMP/m4-labels-bool.jsonl"; cp "$L1" "$LB"
python3 -c 'import json,sys; ls=[json.loads(l) for l in open(sys.argv[1])]; ls[4]["severity_valid"]=0; open(sys.argv[1], "w").write("".join(json.dumps(l) + "\n" for l in ls))' "$LB"
JB="$TMP/m4-13.json"; vscore "$VO" "$LB" "$JB" >/dev/null
eq "severity_valid_is_a_bool: a label giving severity_valid as 0 is rejected, so its blocker is unsettled" \
  "$(jget "$JB" verified/blocks/case-05):$(jget "$JB" verified/diagnostics | grep -c bad-value)" "unsettled:1"
eq "unsettled_blocker_withholds: an unsettled blocker withholds the false-block rate and is named" \
  "$(jget "$JB" verified/metrics/panel.verified_false_block_rate):$(jget "$JB" verified/reasons | grep -c 'unsettled-blocker:panel:case-05')" "null:1"
LR2="$TMP/m4-labels-ruling2.jsonl"; cp "$L1" "$LR2"
python3 -B -c 'import json,sys; sys.path.insert(0, sys.argv[1]); import adjudication, score
cases = score.load_key(sys.argv[2])["cases"]
fs = score.parse_review(open(sys.argv[4] + "/case-19.md").read())[0]
base = {"v": 1, "kind": "target", "case_id": "case-19",
        "case_input_sha256": adjudication.case_input_sha256(score.case_inputs(sys.argv[5], cases, ["case-19"])["case-19"]),
        "gold_revision": adjudication.gold_revision(sys.argv[3]), "target_id": "quoting-a-1", "ruling": "missed",
        "rationale": "fixture", "evidence_refs": ["testdata:synthetic"], "adjudicator": "fixture-adjudicator",
        "reviewed_by": "fixture-reviewer", "adjudicated_at": "2026-11-10"}
out = open(sys.argv[6], "a")
for f in fs:
    out.write(json.dumps(dict(base, reviewed_findings=[adjudication.finding_sha256(f)])) + "\n")' "$HERE" "$KEY" "$VAL" "$VO" "$FIX" "$LR2"
JR2="$TMP/m4-21.json"; out=$(vscore "$VO" "$LR2" "$JR2"); rc=$?
eq "missed_rulings_merge: two missed rulings of one target over different findings merge instead of conflicting" \
  "$rc:$(jget "$JR2" verified/targets/case-19/quoting-a-1)" "0:missed"

MS="$TMP/misses"; mkdir -p "$MS/fx"
mscase() { python3 -c 'import sys
d, cid, n, stem = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
f = "scripts/%s.sh" % stem
open("%s/%s.patch" % (d, cid), "w").write("diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -0,0 +1,%d @@\n" % (f, f, f, f, n)
    + "".join("+echo row %d\n" % i for i in range(1, n + 1)))' "${4:-$MS/fx}" "$1" "$2" "${3:-$1}"; }
mskey() { python3 -c 'import json,sys
cases = {}
for spec in sys.argv[2:]:
    cid, cls, split, line = spec.split(":")
    pair = "p" + cid
    cases[cid] = {"kind": "seeded", "pair": pair, "split": split,
                  "defects": [{"id": pair + "-1", "class": cls, "file": "scripts/%s.sh" % cid, "line": int(line)}]}
    cases[cid + "c"] = {"kind": "clean", "pair": pair, "split": split, "defects": []}
json.dump({"canary": "ms-canary-value", "cases": cases}, open(sys.argv[1], "w"))' "$@"; }
for c in case-61 case-62 case-63; do mscase "$c" 40; mscase "${c}c" 40 "$c"; done
mskey "$MS/k1.json" case-61:logic:open:5 case-62:quoting:open:5 case-63:toctou:open:5
M1="$MS/b1"; mkdir -p "$M1"
review "$M1/case-61.md" codex "imp:scripts/case-61.sh:5:off-by-one in the retention count"
review "$M1/case-62.md" codex "sug:scripts/case-62.sh:5:prefer a longer name here"
review "$M1/case-63.md" codex "sug:scripts/other.sh:5:an unrelated remark"
review "$M1/case-61c.md" codex "sug:scripts/case-61.sh:5:an unrelated remark"
review "$M1/case-62c.md" codex
review "$M1/case-63c.md" codex
misses() { python3 "$SCORE" misses --fixtures "$MS/fx" --key "$@" 2>&1; }
out=$(misses "$MS/k1.json" --outputs "$M1" --json "$MS/m1.json"); rc=$?
eq "MA1 misses: exit 0 (codex is the default roster)" "$rc" "0"
has "MA1 misses: the four bins per critic" "$out" "open   codex bins: key-hit 1, location-only 1, no-location 1, unscored 0"
has "MA1 misses: an open defect's own line" "$out" "case-62 pcase-62-1 [quoting] codex: location-only"
has "MA1 misses: the no-location defect" "$out" "case-63 pcase-63-1 [toctou] codex: no-location"
has "MA1 misses: the clean twin at the seed line is a secondary row" "$out" "clean twin at the seed line (secondary) 1/3"
out=$(misses "$MS/k1.json" --outputs "$M1" --critics codex,glm)
has "MA1 misses: a critic the bundle never ran is unscored, per critic" "$out" "open   glm bins: key-hit 0, location-only 0, no-location 0, unscored 3"
M1b="$MS/b1b"; cp -r "$M1" "$M1b"; review "$M1b/case-62.md" codex
out=$(misses "$MS/k1.json" --outputs "$M1" --outputs "$M1b")
has "MA1 misses: a bin that differs across bundles is flaky" "$out" "case-62 pcase-62-1 [quoting] codex: location-only,no-location flaky"
has "MA1 misses: and the same bin everywhere is stable" "$out" "case-61 pcase-61-1 [logic] codex: key-hit,key-hit stable"

mskey "$MS/k1b.json" case-61:logic:open:5
misses "$MS/k1b.json" --outputs "$M1" --json "$MS/m1b.json" >/dev/null
drawn=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["null_window"]["draws"]["case-61"]; print("%s:%d" % (d[0], d[1]))' "$MS/m1b.json" 2>/dev/null)
want=$(python3 -c 'import random; print("scripts/case-61.sh:%d" % random.Random(11085).choice([n for n in range(1, 41) if abs(n - 5) >= 10]))')
eq "MA1b misses: the recorded draw is Random(11085) over the added lines at least 10 lines off the defect" "$drawn" "$want"
M1c="$MS/b1c"; cp -r "$M1" "$M1c"
review "$M1c/case-61.md" codex "sug:${drawn%:*}:${drawn##*:}:a remark at the drawn line"
out=$(misses "$MS/k1b.json" --outputs "$M1c")
has "MA1b misses: a finding at the drawn line counts 1" "$out" "null window 1/1"
mkdir -p "$MS/fx-short"; cp "$MS/fx"/*.patch "$MS/fx-short/"
out=$(misses "$MS/k1.json" --outputs "$M1")
has "MA1b misses: three seeded diffs give a denominator of 3" "$out" "null window 0/3"
mscase case-63 8 case-63 "$MS/fx-short"
out=$(python3 "$SCORE" misses --fixtures "$MS/fx-short" --key "$MS/k1.json" --outputs "$M1" 2>&1)
has "MA1b misses: a diff with no line 10 off is skipped and the denominator drops by 1" "$out" "null window 0/2"
misses "$MS/k1b.json" --outputs "$M1" --window 7 --json "$MS/m1w.json" >/dev/null; rc=$?
eq "MA1b misses: a wide-window run exits 0" "$rc" "0"
python3 -c 'import json,sys
k = json.load(open(sys.argv[1]))
k["cases"]["case-61"]["defects"].append({"id": "pcase-61-2", "class": "logic", "file": "scripts/zz.sh", "line": 1, "window": 12})
json.dump(k, open(sys.argv[2], "w"))' "$MS/k1b.json" "$MS/k1m.json"
misses "$MS/k1m.json" --outputs "$M1" --json "$MS/m1m.json" >/dev/null; rc=$?
mdrawn=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["null_window"]["draws"]["case-61"][1])' "$MS/m1m.json" 2>/dev/null)
mwant=$(python3 -c 'import random; print(random.Random(11085).choice([n for n in range(1, 41) if abs(n - 5) >= 16]))')
eq "MA1b misses: each defect is cleared by its own window plus the case's widest" "$rc:$mdrawn" "0:$mwant"
python3 -c 'import json,sys
k = json.load(open(sys.argv[1]))
k["cases"]["case-61"]["defects"].append({"id": "pcase-61-3", "class": "logic", "file": "scripts/case-61.sh", "line": 40, "window": 6})
json.dump(k, open(sys.argv[2], "w"))' "$MS/k1b.json" "$MS/k1s.json"
misses "$MS/k1s.json" --outputs "$M1" --json "$MS/m1s.json" >/dev/null; rc=$?
sdrawn=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["null_window"]["draws"]["case-61"][1])' "$MS/m1s.json" 2>/dev/null)
swant=$(python3 -c 'import random; print(random.Random(11085).choice([n for n in range(1, 41) if abs(n - 5) >= 10 and abs(n - 40) >= 13]))')
eq "MA1b misses: a wider defect of the same file clears its own lines too" "$rc:$sdrawn" "0:$swant"
wdrawn=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["null_window"]["draws"]["case-61"][1])' "$MS/m1w.json" 2>/dev/null)
wwant=$(python3 -c 'import random; print(random.Random(11085).choice([n for n in range(1, 41) if abs(n - 5) >= 15]))')
eq "MA1b misses: under a wide window the null window never overlaps the defect's window" "$wdrawn" "$wwant"
has "MA1b misses: the two shares name their units" "$out" "location-only share 1/3 defects; null window 0/2 cases"
out=$(misses "$MS/k1.json" --outputs "$M1" --critics codex,panel); rc=$?
eq "MA1 misses: panel is a reserved critic name" "$rc:$(printf '%s' "$out" | grep -c 'reserved')" "2:1"

for c in case-71 case-72; do mscase "$c" 40; mscase "${c}c" 40 "$c"; done
mskey "$MS/k2.json" case-61:logic:open:5 case-71:fail-open:sealed:5 case-72:spec-miss:sealed:5
M2="$MS/b2"; mkdir -p "$M2"; cp "$M1/case-61.md" "$M1/case-61c.md" "$M2/"
for c in case-71 case-71c case-72 case-72c; do review "$M2/$c.md" codex; done
out=$(misses "$MS/k2.json" --outputs "$M2" --json "$MS/m2.json")
has "MA2 misses: the sealed half as whole-half totals" "$out" "sealed codex bins: key-hit 0, location-only 0, no-location 2, unscored 0"
has "MA2 misses: the json report was written" "$(cat "$MS/m2.json")" '"open_defects"'
eq "MA2 misses: no sealed case id, defect id or sealed class cell in the report or the json" \
  "$(printf '%s\n' "$out" | cat - "$MS/m2.json" | grep -cE 'case-7[12]|pcase-7|fail-open|spec-miss')" "0"
mkdir -p "$MS/named"; cp -r "$M2" "$MS/named/case-71"
out=$(misses "$MS/k2.json" --outputs "$MS/named/case-71" --json "$MS/m2n.json")
has "MA2 misses: a bundle named after a sealed case is reported redacted" "$out" "bundle <sealed case>"
python3 -B -c 'import sys
sys.path.insert(0, sys.argv[1]); import eval_runs
eval_runs.append_row(eval_runs.make_row("review-panel-judged", "fixture", {}, {"catch_rate": 0.5}, run_id="judged-case-72",
                                        gitsha="0" * 40), sys.argv[2])' "$HERE/../lib" "$MS/judged-named.jsonl"
out="$out$(misses "$MS/k2.json" --outputs "$M2" --ledger "$MS/judged-named.jsonl" --json "$MS/m2r.json")"
has "MA2 misses: a judged run id naming a sealed case is reported redacted" "$out" "verified (judged run judged-<sealed case>)"
cp -r "$M2" "$MS/named/pcase-72-1"
out="$out$(misses "$MS/k2.json" --outputs "$MS/named/pcase-72-1" --json "$MS/m2d.json")"
has "MA2 misses: a bundle named after a sealed defect id is reported redacted" "$out" "bundle <sealed defect>"
eq "MA2 misses: all three json reports were written" \
  "$(cat "$MS/m2n.json" "$MS/m2r.json" "$MS/m2d.json" | grep -c '"open_defects"')" "3"
eq "MA2 misses: no outside name carries a sealed case or defect id" \
  "$(printf '%s\n' "$out" | cat - "$MS/m2n.json" "$MS/m2r.json" "$MS/m2d.json" | grep -cE 'case-7[12]')" "0"
out=$(misses "$MS/k2.json" --outputs "$M2" --validation "$MS/no-such-sidecar.json" --adjudications "$MS/none.jsonl"); rc=$?
eq "MA2 misses: an unreadable sidecar is refused" "$rc" "2"
mkdir -p "$MS/fx-gone"; cp "$MS/fx"/case-61*.patch "$MS/fx-gone/"
out=$(python3 "$SCORE" misses --fixtures "$MS/fx-gone" --key "$MS/k2.json" --outputs "$M2" 2>&1); rc=$?
eq "MA2 misses: a refusal over a sealed fixture names no sealed case id" "$rc:$(printf '%s' "$out" | grep -cE 'case-7[12]')" "2:0"

mskey "$MS/k3.json" case-62:quoting:open:19 case-63:toctou:open:19
mkdir -p "$MS/fx3"; for c in case-62 case-62c case-63 case-63c; do mscase "$c" 20 "${c%c}" "$MS/fx3"; done
M3="$MS/b3"; mkdir -p "$M3"
review "$M3/case-62.md" codex "sug:scripts/case-62.sh:19:prefer a longer name here"
review "$M3/case-63.md" codex "sug:scripts/case-63.sh:22:a remark past the end of the hunk"
review "$M3/case-62c.md" codex
review "$M3/case-63c.md" codex
python3 -c 'import json,sys
cases = json.load(open(sys.argv[1]))["cases"]
out = {c: {"state": "pending", "effective_kind": v["kind"], "mechanism": "m", "trigger": "t", "expected_behavior": "e",
           "contract": "c", "target_ids": [d["id"] for d in v["defects"]], "added_targets": [], "residuals": [],
           "repair_evidence": "r", "evidence_refs": [], "curator": "fixture-curator"} for c, v in cases.items()}
json.dump({"v": 1, "cases": out}, open(sys.argv[2], "w"))' "$MS/k3.json" "$MS/val3.json"
mslabels() { python3 -B -c 'import json,sys
sys.path.insert(0, sys.argv[1]); import adjudication, score
out, bundle, correctness, key, fx, val = sys.argv[2:8]
cases = score.load_key(key)["cases"]
inputs = score.case_inputs(fx, cases, sorted(cases))
json.dump({"v": 1, "protocol": {}, "provenance": {}, "cases": {}, "inputs": inputs, "critics": []},
          open(bundle + "/run-manifest.json", "w"))
with open(out, "a") as fh:
    for cid in sys.argv[8:]:
        for f in score.parse_review(open("%s/%s.md" % (bundle, cid)).read())[0]:
            fh.write(json.dumps({"v": 1, "case_id": cid, "case_input_sha256": adjudication.case_input_sha256(inputs[cid]),
                "gold_revision": adjudication.gold_revision(val), "finding_sha256": adjudication.finding_sha256(f),
                "observed_execution_ids": [], "correctness": correctness,
                "target_ids": [cases[cid]["defects"][0]["id"]] if correctness == "correct" else [], "scope": "in",
                "severity_valid": None, "rationale": "fixture", "evidence_refs": ["testdata:synthetic"],
                "adjudicator": "fixture-adjudicator", "reviewed_by": "fixture-reviewer",
                "adjudicated_at": "2026-11-27"}) + "\n")' "$HERE" "$1" "$2" "$3" "$MS/k3.json" "$MS/fx3" "$MS/val3.json" "${@:4}"; }
misses3() { python3 "$SCORE" misses --fixtures "$MS/fx3" --key "$MS/k3.json" --validation "$MS/val3.json" --outputs "$M3" "$@" 2>&1; }
out=$(misses3)
eq "MA3 misses: an ungraded location-only finding stays location-only" \
  "$(printf '%s\n' "$out" | grep -c 'codex: location-only stable'):$(printf '%s\n' "$out" | grep -c proxy-false-miss)" "2:0"
mslabels "$MS/l3.jsonl" "$M3" correct case-62
out=$(misses3 --adjudications "$MS/l3.jsonl")
has "MA3 misses: a bound right-place right-reason label is a proxy false miss" "$out" "case-62 pcase-62-1 [quoting] codex: location-only(proxy-false-miss)"
has "MA3 misses: outside the hunk with no label stays undecided" "$out" "case-63 pcase-63-1 [toctou] codex: location-only(undecided)"
has "MA3 misses: the grade totals" "$out" "open   codex location-only grades: proxy-false-miss 1 (blocking 0), genuine-located 0, undecided 1"
mslabels "$MS/l3b.jsonl" "$M3" incorrect case-62
has "MA3 misses: a graded wrong reason is a genuine miss, located" "$(misses3 --adjudications "$MS/l3b.jsonl")" "case-62 pcase-62-1 [quoting] codex: location-only(genuine-located)"
review "$M3/case-62.md" codex "imp:scripts/case-62.sh:19:prefer a longer name here"
mslabels "$MS/l3c.jsonl" "$M3" correct case-62
has "MA3 misses: a proxy false miss at blocking severity says so" "$(misses3 --adjudications "$MS/l3c.jsonl")" "case-62 pcase-62-1 [quoting] codex: location-only(proxy-false-miss, blocking)"
cat "$MS/l3b.jsonl" "$MS/l3c.jsonl" > "$MS/clash.jsonl"
review "$M3/case-62.md" codex "sug:scripts/case-62.sh:19:prefer a longer name here"
mslabels "$MS/clash.jsonl" "$M3" correct case-62
setsplit "$MS/k3.json" "$MS/k3s.json" pcase-62=sealed
out=$(python3 "$SCORE" misses --fixtures "$MS/fx3" --key "$MS/k3s.json" --validation "$MS/val3.json" --outputs "$M3" --adjudications "$MS/clash.jsonl" 2>&1); rc=$?
eq "MA3 misses: conflicting labels are refused, naming no sealed case id" \
  "$rc:$(printf '%s' "$out" | grep -c 'conflicting adjudication labels'):$(printf '%s' "$out" | grep -c case-62)" "2:1:0"
rm -f "$M3/run-manifest.json"
has "MA3 misses: no label binds to a bundle that recorded no case inputs" "$(misses3 --adjudications "$MS/l3c.jsonl")" \
  "grades: 4 scored case(s) have unrecorded or changed inputs, so no label binds there"
M1d="$MS/b1d"; cp -r "$M1" "$M1d"; echo "ms-canary-value" > "$M1d/case-61.err"
has "MA1 misses: a leaked case is unscored" "$(misses "$MS/k1.json" --outputs "$M1d")" "open   codex bins: key-hit 0, location-only 1, no-location 1, unscored 1"

python3 -B -c 'import sys
sys.path.insert(0, sys.argv[1]); import eval_runs
m = {"catch_rate": 0.25, "catch_rate.k": 2, "catch_rate.n": 8, "catch_rate_any_severity": 0.5,
     "catch_rate_any_severity.k": 4, "catch_rate_any_severity.n": 8, "clean_pass_rate": 0.75,
     "clean_pass_rate.k": 6, "clean_pass_rate.n": 8}
ci = {"catch_rate": {"lo": 0.07, "hi": 0.59}, "catch_rate_any_severity": {"lo": 0.22, "hi": 0.78},
      "clean_pass_rate": {"lo": 0.41, "hi": 0.93}}
eval_runs.append_row(eval_runs.make_row("review-panel-judged", "fixture", {"series": "fx"}, m, n=16, ci=ci, ci_level=0.95,
                                        ci_method="wilson", run_id="judged-fixture-1", gitsha="0" * 40), sys.argv[2])' \
  "$HERE/../lib" "$MS/judged.jsonl"
out=$(misses "$MS/k1.json" --outputs "$M1" --ledger "$MS/judged.jsonl")
has "MA4 misses: the proxy row, any severity and gating, with its own counts" "$out" "proxy b1 codex: key-match any-severity 1/3 [0.06,0.79], gating 1/3 [0.06,0.79]"
has "MA4 misses: the verified row, gating beside any-severity, with its own counts" "$out" "verified (judged run judged-fixture-1): catch rate gating 2/8 [0.07,0.59], any-severity 4/8 [0.22,0.78]; clean pass 6/8 [0.41,0.93]"
rows=$(wc -l < "$MS/judged.jsonl" | tr -d ' ')
eq "MA4 misses: appends no ledger row" "$rows" "1"
: > "$MS/judged.jsonl"
has "MA4 misses: without the ledger row the verified row is unavailable" "$(misses "$MS/k1.json" --outputs "$M1" --ledger "$MS/judged.jsonl")" "verified: unavailable"

echo '[]' > "$MS/arm.json"
{ misses "$MS/k1.json" --outputs "$M1" --json "$MS/m5.json"; cat "$MS/m5.json"
  misses3 --adjudications "$MS/l3c.jsonl"
  python3 "$SCORE" compare-paired --baseline-scores "$MS/arm.json" --candidate-scores "$MS/arm.json" --key "$MS/k1.json" 2>&1; } > "$MS/ma5.txt" 2>&1
has "MA5 misses: the report was produced" "$(cat "$MS/ma5.txt")" "open   codex bins:"
eq "MA5 misses: neither verb prints a verdict word" "$(grep -ciE 'keep|revert' "$MS/ma5.txt")" "0"
hits=$(git -C "$HERE/../../.." grep -n 'score.py misses\|compare-paired' -- .github scripts/handover/merge-on-green.sh 2>&1); rc=$?
eq "MA5 misses: no CI job or merge script reads either verb (git grep ran and matched nothing)" "$rc:$hits" "1:"

echo
echo "test-review-panel: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
