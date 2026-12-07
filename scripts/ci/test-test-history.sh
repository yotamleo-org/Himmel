#!/usr/bin/env bash
# Promise: the standing test-history table keeps every red event past the 14-day log window, resolves a pending one once the next push lands, and lists later fixes near a cut and local reds for the regret count.
# Layer: fixture suite over a recorded CI bundle, so the real classification code runs and only the network is replaced. Nearest test: test-ship-loop-measure.sh reads the same bundle shape but has no event store, regret reading or local-red log.
# Seen failing: every row exits 1 before test-history.py exists (RED run in the PR body). Deterministic: bundle fixtures, scratch git repos with fixed dates, an injected --today, a gh stub that fails the suite if called, no fixed wait.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="${TH_SCRIPT:-$ROOT/scripts/ci/test-history.py}"
BUNDLE="$ROOT/scripts/ci/fixtures/test-history/bundle"
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/himmel-tmp.sh"
WORK="$(himmel_tmp_mkdir test-history)" || { echo "FAIL setup: no himmel_tmp dir"; exit 1; }
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAILN=0
ok()   { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAILN=$((FAILN + 1)); echo "FAIL $1 :: $2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "want '$3' got '$2'"; fi; }
has() { if grep -Eq -- "$3" "$2" 2>/dev/null; then ok "$1"; else fail "$1" "no line matching: $3"; fi; }
isfile() { if [ -f "$2" ]; then ok "$1"; else fail "$1" "missing $2"; fi; }
nofile() { if [ ! -e "$2" ]; then ok "$1"; else fail "$1" "unexpected $2"; fi; }
hasnt() { if grep -Eq -- "$3" "$2" 2>/dev/null; then fail "$1" "unexpected line matching: $3"; else ok "$1"; fi; }

STUB="$WORK/stub"
GHLOG="$WORK/gh-called"
mkdir -p "$STUB"
printf '#!/bin/sh\necho "$@" >> "%s"\nexit 99\n' "$GHLOG" > "$STUB/gh"
chmod +x "$STUB/gh"
th() { PATH="$STUB:$PATH" python3 -I "$SCRIPT" "$@"; }

if [ ! -f "$SCRIPT" ]; then
  fail "S0 script exists" "$SCRIPT is missing"
  echo "$FAILN failed"
  exit 1
fi

CODE="$WORK/code"
mkdir -p "$CODE/scripts/x" "$CODE/scripts/lib" "$CODE/scripts/ci"
for s in alpha beta gamma delta epsilon zeta; do
  printf '#!/usr/bin/env bash\necho %s\n' "$s" > "$CODE/scripts/x/test-$s.sh"
  printf '#!/usr/bin/env bash\necho %s\n' "$s" > "$CODE/scripts/x/$s.sh"
done
printf '// foo\n' > "$CODE/scripts/lib/foo.test.mjs"
printf 'export {};\n' > "$CODE/scripts/lib/foo.mjs"
printf '# suite\tseconds\nscripts/x/test-alpha.sh\t12\nscripts/x/test-beta.sh\t3\n' > "$CODE/scripts/ci/suite-durations.tsv"
printf '# suite\ttier\treason\nscripts/x/test-alpha.sh\tguard\tguards alpha\nscripts/x/test-beta.sh\tlocal\tplain\n' > "$CODE/scripts/ci/suite-tiers.tsv"
printf '# trust\n^scripts/x/alpha\\.sh$\n' > "$CODE/scripts/ci/ci-trust-paths.txt"
git -C "$CODE" init -q . && git -C "$CODE" config user.email t@t && git -C "$CODE" config user.name t && git -C "$CODE" config commit.gpgsign false &&
  git -C "$CODE" add -A && git -C "$CODE" commit -q -m init
[ "$(git -C "$CODE" rev-list --count HEAD)" = 1 ] || { echo "FAIL setup: code repo"; exit 1; }

tsv() { awk -F'\t' -v s="$2" -v c="$3" 'NR==1{for(i=1;i<=NF;i++)h[$i]=i;next} $1==s{print $h[c]}' "$1"; }
outcome() { python3 -I -c '
import json, sys
for l in open(sys.argv[1] + "/events.jsonl"):
    e = json.loads(l)
    if e["suite"] == sys.argv[2]:
        print(e["outcome"])' "$1" "$2"; }
nlines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

th > "$WORK/u.out" 2> "$WORK/u.err"; eq "U1 no command exits 2" "$?" 2
th update --bundle "$BUNDLE" > "$WORK/u.out" 2> "$WORK/u.err"; eq "U2 update without --store exits 2" "$?" 2
th update --store "$WORK/ustore" --bundle "$BUNDLE" --until not-a-date > "$WORK/u.out" 2> "$WORK/u.err"; eq "U3 a bad date exits 2" "$?" 2
th bogus --store "$WORK/ustore" > "$WORK/u.out" 2> "$WORK/u.err"; eq "U4 unknown command exits 2" "$?" 2

S="$WORK/store"
th update --store "$S" --bundle "$BUNDLE" --code "$CODE" --since 2026-12-01 --until 2026-12-01 --today 2026-12-03 > "$WORK/up1.out" 2> "$WORK/up1.err"
eq "E0 first update exits 0" "$?" 0
eq "E1 PR red then a code push is a catch candidate" "$(outcome "$S" scripts/x/test-alpha.sh)" catch-candidate
eq "E2 PR red then a test-only push is test-only" "$(outcome "$S" scripts/x/test-beta.sh)" test-only
eq "E3 red then a later success on the same head is a rerun" "$(outcome "$S" scripts/x/test-gamma.sh)" rerun
eq "E4 a flake block alone is a flake" "$(outcome "$S" scripts/x/test-delta.sh)" flake
eq "E5 a red main sweep is main-red-sweep" "$(outcome "$S" scripts/x/test-epsilon.sh)" main-red-sweep
eq "E6 a red with no later push yet is pending" "$(outcome "$S" scripts/lib/foo.test.mjs)" no-next-push
isfile "E7 the day is recorded as done" "$S/runs/2026-12-01.json"
nofile "E8 a day not asked for is not recorded" "$S/runs/2026-12-02.json"
nofile "E9 bundle mode never calls gh" "$GHLOG"
N1="$(nlines "$S/events.jsonl")"

th update --store "$S" --bundle "$BUNDLE" --code "$CODE" --since 2026-12-01 --until 2026-12-02 --today 2026-12-03 > "$WORK/up2.out" 2> "$WORK/up2.err"
eq "E10 second update exits 0" "$?" 0
eq "E11 the pending red resolves once the next push lands" "$(outcome "$S" scripts/lib/foo.test.mjs)" catch-candidate
eq "E12 a settled event does not change" "$(outcome "$S" scripts/x/test-beta.sh)" test-only
eq "E13 a re-run adds no duplicate event" "$(nlines "$S/events.jsonl")" "$N1"
isfile "E14 the new day is recorded" "$S/runs/2026-12-02.json"

th update --store "$S" --bundle "$BUNDLE" --code "$CODE" --since 2026-12-01 --until 2026-12-03 --today 2026-12-03 > "$WORK/up3.out" 2> "$WORK/up3.err"
nofile "E15 today is never recorded as done" "$S/runs/2026-12-03.json"
eq "E16 the red of the unfinished day is not stored" "$(outcome "$S" scripts/x/test-zeta.sh)" ""

th update --store "$S" --bundle "$BUNDLE" --code "$CODE" --since 2026-12-01 --until 2026-12-02 --today 2026-12-03 --plan-only > "$WORK/plan.out" 2> "$WORK/plan.err"
eq "E17 plan-only exits 0" "$?" 0
has "E18 plan-only reports nothing left to fetch" "$WORK/plan.out" 'days_to_fetch=0'

OUT="$WORK/out"
LR="$WORK/lr"
mkdir -p "$LR"
HEAD1="1111111111111111111111111111111111111111"
printf 'scripts/x/test-alpha.sh\tfail\tbase-differs\ta\tb\tc\nscripts/x/test-beta.sh\tpass\t\ta\tb\tc\nscripts/x/test-gamma.sh\tflaky\tretry\ta\tb\tc\nscripts/x/test-delta.sh\tskip\tno tool\ta\tb\tc\nscripts/x/test-epsilon.sh\tunrun\tdeadline\ta\tb\tc\nscripts/x/test-zeta.sh\ttimeout\tcap\ta\tb\tc\nscripts/x/test-broken.sh\nschema\t2\nstatus\tcomplete\n' > "$LR/$HEAD1.tsv"
th local-red record --store "$S" --head "$HEAD1" --branch b101 --from "$LR/$HEAD1.tsv" > "$WORK/lr1.out" 2> "$WORK/lr1.err"
eq "L1 local-red record exits 0" "$?" 0
eq "L2 three red rows are logged (fail, flaky, timeout)" "$(nlines "$S/local-red.jsonl")" 3
has "L3 the malformed row is counted, not fatal" "$WORK/lr1.out" 'malformed=1'
has "L4 a failing suite is logged with its head" "$S/local-red.jsonl" '"head":"1{40}".*"suite":"scripts/x/test-alpha.sh"|"suite":"scripts/x/test-alpha.sh".*"head":"1{40}"'
hasnt "L5 a passing suite is not logged" "$S/local-red.jsonl" 'test-beta'
hasnt "L6 a skipped suite is not logged" "$S/local-red.jsonl" 'test-delta'
hasnt "L7 an unrun suite is not logged" "$S/local-red.jsonl" 'test-epsilon'
th local-red record --store "$S" --head "$HEAD1" --from "$LR/$HEAD1.tsv" > "$WORK/lr2.out" 2> "$WORK/lr2.err"
eq "L8 recording the same head again adds nothing" "$(nlines "$S/local-red.jsonl")" 3
HEAD2="2222222222222222222222222222222222222222"
printf 'scripts/x/test-alpha.sh\tfail\tagain\ta\tb\tc\nscripts/x/test-beta.sh\tpre-existing-base-fail\tbase\ta\tb\tc\n' > "$LR/$HEAD2.tsv"
ln -s "$LR/$HEAD2.tsv" "$LR/3333333333333333333333333333333333333333.tsv"
printf 'not a head\n' > "$LR/notes.txt"
th local-red sweep --store "$S" --dir "$LR" > "$WORK/lr3.out" 2> "$WORK/lr3.err"
eq "L9 sweep exits 0" "$?" 0
eq "L10 sweep logs the new head once and skips the symlink and the stray file" "$(nlines "$S/local-red.jsonl")" 5
th local-red sweep --store "$S" --dir "$LR" > "$WORK/lr4.out" 2> "$WORK/lr4.err"
eq "L11 a second sweep adds nothing" "$(nlines "$S/local-red.jsonl")" 5
th local-red sweep --store "$S" --dir "$WORK/no-such-dir" > "$WORK/lr5.out" 2> "$WORK/lr5.err"
eq "L12 a missing fast-local dir is not an error" "$?" 0
th local-red record --store "$S" --head "not-a-sha" --from "$LR/$HEAD1.tsv" > "$WORK/lr6.out" 2> "$WORK/lr6.err"
eq "L13 a non-hex head exits 2" "$?" 2

th table --store "$S" --code "$CODE" --out "$OUT" > "$WORK/tb.out" 2> "$WORK/tb.err"
eq "T1 table exits 0" "$?" 0
ST="$OUT/suites.tsv"
eq "T2 alpha has one catch candidate" "$(tsv "$ST" scripts/x/test-alpha.sh catch_candidates)" 1
eq "T3 beta has one test-only event" "$(tsv "$ST" scripts/x/test-beta.sh test_only)" 1
eq "T4 gamma has one rerun" "$(tsv "$ST" scripts/x/test-gamma.sh rerun)" 1
eq "T5 the tier and seconds come from the code checkout" "$(tsv "$ST" scripts/x/test-alpha.sh tier)/$(tsv "$ST" scripts/x/test-alpha.sh seconds)" "guard/12"
eq "T6 a suite on the trust list sibling is marked" "$(tsv "$ST" scripts/x/test-alpha.sh trust_path)" "sibling:scripts/x/alpha.sh"
eq "T7 alpha has two local reds on two heads" "$(tsv "$ST" scripts/x/test-alpha.sh local_red)/$(tsv "$ST" scripts/x/test-alpha.sh local_red_heads)" "2/2"
eq "T8 a pre-existing base fail is not a local red" "$(tsv "$ST" scripts/x/test-beta.sh local_red)" 0
eq "T9 a suite never seen red has zero events" "$(tsv "$ST" scripts/x/test-zeta.sh fail_events)" 0
eq "T10 the table says how many days it covers" "$(tsv "$ST" scripts/x/test-alpha.sh days_covered)" 2
AG="$OUT/always-green.tsv"
has "T11 beta (test-only red) is always green" "$AG" '^scripts/x/test-beta\.sh	'
has "T12 an untouched suite is always green" "$AG" '^scripts/x/test-zeta\.sh	'
hasnt "T13 alpha (catch candidate) is not always green" "$AG" '^scripts/x/test-alpha\.sh	'
hasnt "T14 foo (resolved catch candidate) is not always green" "$AG" 'foo\.test\.mjs	'
isfile "T15 window.json is written" "$OUT/window.json"
has "T16 window.json names the days covered" "$OUT/window.json" '"days_covered": 2'
has "T17 window.json names the first and last day" "$OUT/window.json" '"first_day": "2026-12-01"'
nofile "T18 the table never calls gh" "$GHLOG"

RG="$WORK/rg"
mkdir -p "$RG/scripts/x"
gitc() { git -C "$RG" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
dated() { GIT_AUTHOR_DATE="$1T12:00:00Z" GIT_COMMITTER_DATE="$1T12:00:00Z" gitc commit -q -m "$2"; }
git -C "$RG" init -q . || { echo "FAIL setup: regret repo"; exit 1; }
printf '#!/usr/bin/env bash\necho tool\n' > "$RG/scripts/x/tool.sh"
printf '#!/usr/bin/env bash\necho other\n' > "$RG/scripts/x/other.sh"
printf '#!/usr/bin/env bash\ncheck "tool basic" scripts/x/tool.sh\ncheck "other thing" scripts/x/other.sh\n' > "$RG/scripts/x/test-tool.sh"
gitc add -A && dated 2026-11-01 "chore: init"
printf 'echo pre-cut fix\n' >> "$RG/scripts/x/tool.sh"
gitc add -A && dated 2026-11-05 "fix(tool): [PRJ-9] before any cut (#9)"
printf '#!/usr/bin/env bash\ncheck "other thing" scripts/x/other.sh\n' > "$RG/scripts/x/test-tool.sh"
gitc add -A && dated 2026-11-10 "test(cut): [PRJ-100] cut batch 1 (#10)"
C1="$(gitc rev-parse HEAD)"
printf 'echo fixed\n' >> "$RG/scripts/x/tool.sh"
gitc add -A && dated 2026-11-12 "fix(tool): [PRJ-1] tool crash (#11)"
C2="$(gitc rev-parse HEAD)"
printf 'echo feature\n' >> "$RG/scripts/x/tool.sh"
gitc add -A && dated 2026-11-13 "feat(tool): [PRJ-2] a feature (#12)"
printf 'echo other fixed\n' >> "$RG/scripts/x/other.sh"
gitc add -A && dated 2026-11-14 "fix(other): [PRJ-3] other crash (#13)"
C4="$(gitc rev-parse HEAD)"
printf 'echo ticket fix\n' >> "$RG/scripts/x/tool.sh"
gitc add -A && dated 2026-11-15 "chore(tool): [PRJ-4] reworked path (#14)"
C5="$(gitc rev-parse HEAD)"
printf 'PRJ-4\n' > "$WORK/bugs.txt"

TAB="$(printf '\t')"
{
  printf 'batch\tcut_date\tsuite\tkind\tlabel\tproducts\tcut_commit\n'
  printf 'b1\t2026-11-10\tscripts/x/test-tool.sh\trow\ttool basic\t\t%s\n' "$C1"
  printf 'b1\t2026-11-10\tscripts/x/test-gone.sh\tfile\t\tscripts/x/other.sh\t\n'
  printf 'b2\t2026-11-10\tscripts/x/test-tool.sh\tfile\t\t\t%s\n' "$C1"
  printf 'b2\t2026-11-10\tscripts/x/test-none.sh\tfile\t\t\t\n'
} > "$WORK/cuts.tsv"
RGOUT="$WORK/rgout"
th regret --cuts "$WORK/cuts.tsv" --code "$RG" --ref HEAD --bug-tickets "$WORK/bugs.txt" --out "$RGOUT" > "$WORK/rg.out" 2> "$WORK/rg.err"
eq "R1 regret listing exits 0" "$?" 0
CAND="$RGOUT/regret-candidates.tsv"
has "R2 a row cut watches the product file its own line names" "$CAND" "^b1${TAB}scripts/x/test-tool.sh${TAB}row${TAB}tool basic${TAB}scripts/x/tool.sh${TAB}$C2"
hasnt "R3 a row cut does not watch the other file the suite names" "$CAND" "^b1${TAB}scripts/x/test-tool.sh${TAB}row.*${C4}"
hasnt "R4 a fix before the cut is not listed" "$CAND" 'before any cut'
hasnt "R5 a feature commit is not a fix" "$CAND" 'a feature'
has "R6 a commit naming a bug ticket counts as a fix" "$CAND" "^b1${TAB}scripts/x/test-tool.sh${TAB}row.*${C5}.*bug-ticket"
has "R7 explicit products are watched for a file cut" "$CAND" "^b1${TAB}scripts/x/test-gone.sh${TAB}file.*scripts/x/other.sh.*${C4}"
has "R8 a file cut with no products reads them from the suite before the cut" "$CAND" "^b2${TAB}scripts/x/test-tool.sh${TAB}file.*scripts/x/other.sh.*${C4}"
has "R9 the fix PR number is read from the title" "$CAND" "${C2}${TAB}11${TAB}"
has "R10 a cut with no product files is flagged, not dropped" "$RGOUT/no-products.tsv" "^b2${TAB}scripts/x/test-none.sh"
printf 'b1\t%s\tyes\nb1\t%s\tyes\nb1\t%s\tno\nb2\t%s\tyes\n' "$C2" "$C5" "$C4" "$C4" > "$WORK/verdicts2.tsv"
th regret --cuts "$WORK/cuts.tsv" --code "$RG" --ref HEAD --bug-tickets "$WORK/bugs.txt" --verdicts "$WORK/verdicts2.tsv" --out "$RGOUT" > "$WORK/rg2.out" 2> "$WORK/rg2.err"
eq "R11 two regrets in a batch do not stop the next batch" "$?" 0
eq "R12 b1 counts two regrets" "$(tsv "$RGOUT/regret-counts.tsv" b1 regrets)" 2
printf 'b1\t%s\tyes\nb1\t%s\tyes\nb1\t%s\tyes\n' "$C2" "$C5" "$C4" > "$WORK/verdicts3.tsv"
th regret --cuts "$WORK/cuts.tsv" --code "$RG" --ref HEAD --bug-tickets "$WORK/bugs.txt" --verdicts "$WORK/verdicts3.tsv" --out "$RGOUT" > "$WORK/rg3.out" 2> "$WORK/rg3.err"
eq "R13 three regrets in a batch stop the next batch (exit 3)" "$?" 3
eq "R14 the stop flag is in the counts file" "$(tsv "$RGOUT/regret-counts.tsv" b1 stop)" yes
has "R15 the stop is said on stderr" "$WORK/rg3.err" 'STOP.*b1'
printf 'b1\tdeadbeefdeadbeef\tyes\n' > "$WORK/verdicts4.tsv"
th regret --cuts "$WORK/cuts.tsv" --code "$RG" --ref HEAD --verdicts "$WORK/verdicts4.tsv" --out "$RGOUT" > "$WORK/rg4.out" 2> "$WORK/rg4.err"
eq "R16 a verdict for a fix that is not a candidate exits 2" "$?" 2
th regret --cuts "$WORK/no-such-cuts.tsv" --code "$RG" --out "$RGOUT" > "$WORK/rg5.out" 2> "$WORK/rg5.err"
eq "R17 a missing cuts file exits 2" "$?" 2

echo "test-history: $PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
