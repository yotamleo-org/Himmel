#!/usr/bin/env bash
# shellcheck disable=SC2030,SC2031
# scripts/eval/friction/test-friction.sh - suite for friction.py.
# Fixture clock: --now 2026-10-08T00:00:00Z, 7-day window. The 2026-01-01 row is outside it.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
FRICTION="${FRICTION_PY:-$HERE/friction.py}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/friction-test.XXXXXX")" || { echo "test-friction: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
source "$HERE/../lib/testlib-kp-stage.sh"
FIX="$TMP/fixtures"
kp_stage "$HERE/fixtures" "$FIX" HIMMEL || exit 1
export HIMMEL_USER_REPORTS="$TMP/no-user-reports.jsonl"
# shellcheck source=../worker-digest/fixtures/made-up-home.sh
. "$HERE/../worker-digest/fixtures/made-up-home.sh"
export HOME="$TMP/home"
made_up_home "$HOME" || exit 1
sid() { printf '00000000-0000-4000-8000-%012d' "$1"; }
stage() { mkdir -p "$TMP/rec/$1/$MUH_DIR" && cp "$3" "$TMP/rec/$1/$MUH_DIR/$(sid "$2").jsonl" || exit 1; }
stage proj 1 "$FIX/proj/-fx-leg/s1.jsonl"
stage proj2 2 "$FIX/proj2/-fx-chain/s2.jsonl"
stage proj2 3 "$FIX/proj2/-fx-chain/s3.jsonl"
stage proj3 4 "$FIX/proj3/-fx-classes/s4.jsonl"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }

NAMES="$TMP/names"
mkdir -p "$NAMES/scripts/hooks" && : > "$NAMES/scripts/hooks/guard-pr-check-literal.sh" || exit 1
OUT="$TMP/out.json"
python3 -I "$FRICTION" --repo "$NAMES" --now 2026-10-08T00:00:00Z --days 7 \
  --projects "$TMP/rec/proj" --docs "$FIX/docs" --json "$OUT" --md "$TMP/out.md" >/dev/null 2>"$TMP/err"
eq "runs clean" "$?" "0"

field() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$OUT" "$1"; }

eq "window: tx rows (old row excluded)" "$(field 'd["meta"]["tx_rows"]')" "3"
eq "chain-prefixed hook name extracted + text-mention class" \
  "$(field '[c["class"] for c in d["by_class"] if c["source"]=="hook:guard-pr-check-literal"]')" "['text-mentions-gate-path']"
eq "text-mention class is an over-deny" \
  "$(field '[c["verdicts"] for c in d["by_class"] if c["class"]=="text-mentions-gate-path"]')" "[{'over-deny': 1}]"
eq "classifier tag becomes the class" \
  "$(field '[c["class"] for c in d["by_class"] if c["source"]=="classifier"]')" "['classifier-instruction-poisoning']"
eq "suite-slot wait is a lane rule" \
  "$(field '[c["count"] for c in d["by_class"] if c["class"]=="suite-slot-busy"]')" "[1]"
eq "plain test failure is not a refusal" \
  "$(field 'len([c for c in d["by_class"] if "quiet" in c["class"]])')" "0"
eq "recovery minutes measured to the next good call" \
  "$(field '[c["median_recovery_min"] for c in d["by_class"] if c["class"]=="text-mentions-gate-path"]')" "[2.0]"
eq "doc: continuation bullet is not a second block" \
  "$(field 'sum(r["doc_blocks"] for r in d["doc_classes"])')" "2"
eq "doc: classifier hold = BLOCKED to next RESOLVED (15 min)" \
  "$(field '[r["median_hold_min"] for r in d["doc_classes"] if r["class"]=="classifier-instruction-poisoning"]')" "[15]"
eq "doc: operator mention counted" \
  "$(field '[r["operator_interrupts"] for r in d["doc_classes"] if r["source"]=="hook:guard-pr-check-literal"]')" "[1]"
case "$(cat "$TMP/out.md")" in
  *"| hook:guard-pr-check-literal | text-mentions-gate-path |"*) pass "markdown carries the ranked class row";;
  *) fail "markdown carries the ranked class row";;
esac

python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --section \
  --projects "$TMP/rec/proj" --docs "$FIX/docs" >"$TMP/section.md" 2>"$TMP/err2"
case "$(cat "$TMP/section.md")" in
  *"- hook:guard-pr-check-literal / text-mentions-gate-path: 1 refusals (over-deny, prior 0, new)"*"- classifier / classifier-instruction-poisoning: 1 blocks, 15 hold min"*) pass "section: refusal line with trend and escalation line";;
  *) fail "section: refusal line with trend and escalation line: $(cat "$TMP/section.md")";;
esac

OUT2="$TMP/out2.json"
python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 \
  --projects "$TMP/rec/proj2" --docs "$FIX/docs" --json "$OUT2" --md "$TMP/out2.md" >/dev/null 2>&1
field2() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$OUT2" "$1"; }
eq "rows after --now are excluded" "$(field2 '[c["count"] for c in d["by_class"] if c["class"]=="suite-slot-busy"]')" "[3]"
eq "a recovery after --now does not resolve an in-window refusal" \
  "$(field2 '[c["median_recovery_min"] for c in d["by_class"] if c["class"]=="suite-slot-busy"]')" "[4.5]"
eq "every refusal in a retry chain gets a recovery time" \
  "$(field2 '[c["median_recovery_min"] for c in d["by_class"] if c["class"]=="suite-slot-busy"]')" "[4.5]"
python3 -I "$FRICTION" --repo "$REPO" --now notatime --projects "$TMP/rec/proj2" --docs "$FIX/docs" >/dev/null 2>&1
eq "an invalid --now is rejected" "$?" "2"

OUT3="$TMP/out3.json"
python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 \
  --projects "$TMP/rec/proj3" --docs "$FIX/docs" --json "$OUT3" --md "$TMP/out3.md" >/dev/null 2>&1
eq "the classes run exits 0" "$?" "0"
eq "ci-wait stays out of the per-class table" "$(python3 -I -c 'import json,sys; print(sum(1 for c in json.load(open(sys.argv[1]))["by_class"] if c["source"]=="ci-wait"))' "$OUT3")" "0"
field3() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$OUT3" "$1"; }
sort "$FIX/classes.tsv" | uniq -c | sed 's/^ *\([0-9][0-9]*\) /\1	/' >"$TMP/classes.counts"
while IFS="$(printf '\t')" read -r n src cls verdict; do
  eq "named class $src / $cls x$n" \
    "$(field3 '[[c["count"], c["verdicts"]] for c in d["by_class"] if c["source"]=="'"$src"'" and c["class"]=="'"$cls"'"]')" "[[$n, {'$verdict': $n}]]"
done <"$TMP/classes.counts"
eq "read-secrets refusals carry more than one verdict" \
  "$(field3 'sorted(set(v for c in d["by_class"] if c["source"]=="hook:block-read-secrets" for v in c["verdicts"]))')" "['over-deny', 'true-positive', 'unclear']"
NROWS="$(wc -l <"$FIX/classes.tsv" | tr -d ' ')"
NUNC="$(grep -c "$(printf '\t')unclear\$" "$FIX/classes.tsv")"
eq "no other-* catch-all class from the fixtures" \
  "$(field3 'len([c for c in d["by_class"] if c["class"].startswith("other-")])')" "0"
eq "ci-wait is reported apart, not in the refusal total" \
  "$(field3 '[d["meta"]["refusals"], d["meta"]["ci_wait"]]')" "[$NROWS, 1]"
eq "hook refusal and unclear counts" \
  "$(field3 '[d["meta"]["hook_refusals"], d["meta"]["hook_unclear"]]')" "[$NROWS, $NUNC]"
eq "hook unclear share" \
  "$(field3 'd["meta"]["hook_unclear_share"]')" "$(python3 -I -c "print(round($NUNC / $NROWS, 4))")"
case "$(cat "$TMP/out3.md")" in
  *"ci-wait: 1 CI re-polls"*) pass "markdown reports ci-wait on its own line";;
  *) fail "markdown reports ci-wait on its own line";;
esac
OUT4="$TMP/out4.json"; L4="$TMP/runs4.jsonl"
python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --projects "$TMP/rec/proj3" --docs "$FIX/docs" \
  --record --eval-ledger "$L4" --json "$OUT4" --md "$TMP/out4.md" >/dev/null 2>&1
eq "the record run exits 0" "$?" "0"
eq "ledger row: refusals exclude ci-wait" \
  "$(python3 -I -c 'import json,sys; m=json.loads(open(sys.argv[1]).readline())["metrics"]; print([m["refusals"], m["ci_wait"], m["hook_unclear"], m["hook_refusals"]])' "$L4")" \
  "[$NROWS, 1, $NUNC, $NROWS]"

L5="$TMP/runs5.jsonl"
python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --projects "$TMP/rec/proj" --docs "$FIX/docs" \
  --record --eval-ledger "$L5" --md "$TMP/out5.md" >/dev/null 2>&1
eq "tool calls: record run exits 0" "$?" "0"
eq "ledger row: tool calls include success, failure and refusals, not the old result" \
  "$(python3 -I -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["metrics"].get("tool_calls"))' "$L5")" "5"
L6="$TMP/runs6.jsonl"
python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --projects "$TMP/rec/proj2" --docs "$FIX/docs" \
  --record --eval-ledger "$L6" --md "$TMP/out6.md" >/dev/null 2>&1
eq "future-window tool calls: record run exits 0" "$?" "0"
eq "ledger row: tool calls exclude results after --now across transcripts" \
  "$(python3 -I -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["metrics"].get("tool_calls"))' "$L6")" "4"

FCF="$TMP/fconf"; mkdir -p "$FCF/root-only" "$FCF/both" "$FCF/empty" "$FCF/home" "$FCF/owned-empty"
printf 'HANDOVER_DIR=/srv/froot   # note\n' >"$FCF/root-only/himmel.conf"
printf 'HANDOVER_DIR=/srv/froot   # note\nUSER_SLUG=fslug   # note\n' >"$FCF/both/himmel.conf"
FPY="$(command -v python3)"
fdocs() {
  ( cd "$FCF" && unset HANDOVER_DIR USER_SLUG; [ -z "${F_ENV_ROOT:-}" ] || export HANDOVER_DIR="$F_ENV_ROOT"
    export HOME="$FCF/home" HIMMEL_CONFIG_DIR="$1"
    "$FPY" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import friction; print(friction.default_docs())' "$HERE" 2>/dev/null )
}
eq "default_docs: conf root and conf slug" "$(fdocs "$FCF/both")" "/srv/froot/fslug/himmel"
eq "default_docs: a conf root with no slug keeps the yotamleo default" "$(fdocs "$FCF/root-only")" "/srv/froot/yotamleo/himmel"
eq "default_docs: an env root wins over the conf" "$(F_ENV_ROOT=/srv/fenv fdocs "$FCF/both")" "/srv/fenv/fslug/himmel"
eq "default_docs: neither set gives the old default" "$(fdocs "$FCF/empty")" "$FCF/home/Documents/luna/handovers/yotamleo/himmel"
OUT7="$TMP/out7.json"
( cd "$FCF" && unset HANDOVER_DIR USER_SLUG; export HIMMEL_CONFIG_DIR="$FCF/both"
  python3 -I "$FRICTION" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --projects "$TMP/rec/proj" --docs "$FIX/docs" --json "$OUT7" --md "$TMP/out7.md" >/dev/null 2>&1 )
eq "an explicit --docs wins over the conf" "$(python3 -I -c 'import json,sys; print(sum(r["doc_blocks"] for r in json.load(open(sys.argv[1]))["doc_classes"]))' "$OUT7")" "2"
( cd "$FCF" && unset HANDOVER_DIR USER_SLUG; env PATH="$FCF/owned-empty" HOME="$FCF/home" HIMMEL_CONFIG_DIR="$FCF/both" "$FPY" -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import friction
sys.stderr.write("--\n")
friction.default_docs()' "$HERE" 2>"$TMP/imp.err" )
eq "import: friction.py written under a PATH without bash writes nothing to stderr" "$(sed -n '/^--$/q;p' "$TMP/imp.err")" ""
eq "import: only the default_docs() call writes the station_conf line" "$(sed -n '/^--$/,$p' "$TMP/imp.err" | grep -c '^station_conf: could not read')" "2"

cls() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import friction; r = friction.classify(sys.argv[2]); print(r[1] if r else None)' "$HERE" "$1" 2>/dev/null; }
for prefix in quiet-run-usage quiet-run; do
  eq "missing-suite refusal under 'ERR $prefix:' is classified" \
    "$(cls "ERR $prefix: label 'suite' requires a tracked test-*.sh (or an untracked regular one inside the worktree)")" "suite-label-untracked-path"
done

echo "which sessions"
W8="$TMP/which"; L8="$W8/records"; P8="$L8/$(made_up_dir "$MUH_PRIVATE")"; mkdir -p "$L8/$MUH_DIR" "$P8"
cp "$FIX/proj/-fx-leg/s1.jsonl" "$L8/$MUH_DIR/$(sid 1).jsonl"
cp "$FIX/proj/-fx-leg/s1.jsonl" "$L8/$MUH_DIR/$(sid 5).jsonl"; : >"$MUH_MARKS/$(sid 5)"
cp "$FIX/proj/-fx-leg/s1.jsonl" "$P8/$(sid 6).jsonl"
cat >"$W8/opened.py" <<'EOF'
import os, runpy, sys
script, root, opened = sys.argv[1], sys.argv[2], set()
sys.addaudithook(lambda e, a: opened.add(os.path.basename(a[0])[:-6]) if e == "open" and str(a[0]).startswith(root) else None)
sys.argv = [script] + sys.argv[3:]
try:
    runpy.run_path(script, run_name="__main__")
except SystemExit as err:
    print("rc=%s opened=%s" % (err.code or 0, ",".join(sorted(opened)) or "none"), file=sys.stderr)
EOF
run8() { python3 -I "$W8/opened.py" "$FRICTION" "$L8" --repo "$REPO" --now 2026-10-08T00:00:00Z --days 7 --projects "$L8" --docs "$W8/no-docs" "$@"; }
run8 --json "$W8/out.json" --md "$W8/out.md" >/dev/null 2>"$W8/err"
eq "a marked session and a private folder's session are never opened" "$(tail -n 1 "$W8/err")" "rc=0 opened=$(sid 1)"
eq "they add no row, and both are counted as left out" \
  "$(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1]))["meta"]; print([m["tx_rows"], m["sessions_in"], m["sessions_left_out"], m["folders_left_out"]])' "$W8/out.json")" \
  "[3, 1, 1, 1]"
BROKEN="$L8/$MUH_DIR/$(sid 7).jsonl"; cp "$FIX/proj/-fx-leg/s1.jsonl" "$BROKEN"; chmod 000 "$BROKEN"
if [ -r "$BROKEN" ]; then echo "  skip unreadable session: chmod 000 takes nothing away here"; else
eq "the section counts only sessions that were read, not one that could not be opened" \
  "$(run8 --section 2>/dev/null | grep -c '^- sessions: 1 read, 2 left out; folders of sessions left out: 1\.$')" "1"
fi
rm -f "$BROKEN"
mv "$MUH_MARKS" "$MUH_MARKS.away"
run8 --section --record --eval-ledger "$W8/runs.jsonl" >"$W8/none.out" 2>"$W8/none.err"
eq "without the marks no session is opened and the run ends 2" "$(tail -n 1 "$W8/none.err")" "rc=2 opened=none"
eq "without the marks it prints and records nothing" "$(cat "$W8/none.out" "$W8/runs.jsonl" 2>/dev/null)" ""

echo "friction: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
