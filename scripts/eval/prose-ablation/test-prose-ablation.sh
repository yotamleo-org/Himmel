#!/usr/bin/env bash
# scripts/eval/prose-ablation/test-prose-ablation.sh - suite for the prose-cut tools: the marks
# builder, the lister, the applier and the four gates (lane guard, cut bounds, evidence, second
# read). Each gate must refuse a planted violation and pass the clean case. Fixture repos only:
# no network, no model, no live ledger.
# shellcheck disable=SC2016  # fixture rows quote backticks that must not expand
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
TOP="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
command -v python3 >/dev/null 2>&1 || { echo "SKIP test-prose-ablation: python3 not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP test-prose-ablation: git not on PATH"; exit 0; }
# shellcheck source=../../lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh" || { echo "test-prose-ablation: cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir prose-ablation-test)" || { echo "test-prose-ablation: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home"
export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }
lacks() { case "$2" in *"$3"*) fail "$1: '$3' in '$2'";; *) pass "$1";; esac; }

py() { python3 -I "$HERE/$1" "${@:2}"; }
run() { OUT="$("$@" 2>&1)"; RC=$?; }

R="$TMP/repo"
g() { git -C "$R" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid "$@"; }
tab() { printf '\t'; }
T="$(tab)"

mkdir -p "$R/docs" "$R/scripts/docs" "$TMP/lanes" "$TMP/marks"
cat > "$R/docs/a.md" <<'EOF'
# Title

Intro line that stays.

## Env table
| VAR | meaning |
| `X_ONE` | one |
| `X_TWO` | two |

Kept judgement paragraph, why we do it.

## Steps
first step the script does
second step the script does

pinned text asserted-phrase-alpha stays

allowed line kept for dropped terms


double blank above stays

## Tail
tail restates code

end
EOF
printf '# B\n- same\n- other\n- same\nend\n' > "$R/docs/b.md"
printf '#!/usr/bin/env bash\n# env X_ONE X_TWO\necho "X_ONE"\n' > "$R/scripts/tool.sh"
cat > "$R/scripts/test-a.sh" <<'EOF'
has "the alpha phrase is taught" docs/a.md 'pinned text asserted-phrase-alpha stays'
lacks "an old term is gone" docs/a.md 'a long gone old term'
EOF
{
    printf "IFS= read -r -d '' ALLOW <<'EOF' || true\n"
    printf 'docs/a.md\tallowed line kept for dropped terms\n'
    printf 'EOF\n'
} > "$R/scripts/docs/test-docs-dropped-terms.sh"
g init -q -b main
g add -A
g commit -q -m base
BASE="$(g rev-parse HEAD)"

CLAIMS="$TMP/claims.tsv"
{
    printf 'docs/a.md\t5-8\t100\tR\t-\tscripts/tool.sh\tenv table\n'
    printf 'docs/a.md\t10-10\t50\tR\t-\tscripts/tool.sh\tjudgement paragraph\n'
    printf 'docs/a.md\t10-10\t50\tJ\t-\t-\twhy it is done\n'
    printf 'docs/a.md\t12-14\t100\tR\t-\tscripts/tool.sh\tsteps\n'
    printf 'docs/a.md\t16-16\t50\tR\t-\tscripts/tool.sh\tpinned by a suite\n'
    printf 'docs/a.md\t18-18\t50\tR\t-\tscripts/tool.sh\tpinned by an allow row\n'
    printf 'docs/a.md\t23-24\t50\tR\t-\tscripts/tool.sh\ttail\n'
    printf 'docs/b.md\t2-3\t50\tR\t-\tscripts/tool.sh\tslidable\n'
} > "$CLAIMS"
printf 'docs/a.md\t900\t0\ndocs/b.md\t30\t0\n' > "$TMP/lanes/L.txt"

run py build_marks.py --claims "$CLAIMS" --repo "$R" --lanes "$TMP/lanes" --out "$TMP/marks" --min-bytes 1
eq "build_marks: exits 0" "$RC" "0"
MARKS="$TMP/marks/L.tsv"
eq "build_marks: six passages (the J-covered line is left out)" "$(grep -c . "$MARKS")" "6"
has "build_marks: a mark carries its quotes, count and the code hint" "$(sed -n 1p "$MARKS")" "docs/a.md${T}## Env table${T}| \`X_TWO\` | two |${T}4${T}"
has "build_marks: the hint is kept" "$(sed -n 1p "$MARKS")" "scripts/tool.sh"
lacks "build_marks: no line number is stored" "$(cat "$MARKS")" "5-8"

mkdir -p "$TMP/plain/docs"
cp "$R/docs/a.md" "$R/docs/b.md" "$TMP/plain/docs/"
eq "lister: unchanged files, no pins: output equals the stored marks" "$(py lister.py --repo "$TMP/plain" --marks "$MARKS" 2>/dev/null)" "$(cat "$MARKS")"

mkdir -p "$TMP/marks-avoid"
run py build_marks.py --claims "$CLAIMS" --repo "$R" --lanes "$TMP/lanes" --out "$TMP/marks-avoid" --min-bytes 1 --avoid 'X_TWO'
lacks "build_marks --avoid: the avoided term is not stored in the marks" "$(cat "$TMP/marks-avoid/L.tsv")" "X_TWO"
eq "build_marks --avoid: a clipped passage is still found, and listed as stored" "$(py lister.py --repo "$TMP/plain" --marks "$TMP/marks-avoid/L.tsv" 2>/dev/null)" "$(cat "$TMP/marks-avoid/L.tsv")"
want="$(sed -n '1p;2p;5p;6p' "$MARKS")"
eq "lister: pinned passages (suite literal, allow row) are left out" "$(py lister.py --repo "$R" --marks "$MARKS" 2>/dev/null)" "$want"
pinned="$(py lister.py --repo "$R" --marks "$MARKS" --pinned 2>/dev/null)"
eq "lister --pinned: two rows" "$(printf '%s\n' "$pinned" | grep -c .)" "2"
has "lister --pinned: the suite that asserts the text is named" "$pinned" "scripts/test-a.sh asserts"
has "lister --pinned: the allow row is named" "$pinned" "allow row in scripts/docs/test-docs-dropped-terms.sh"
has "lister: the summary counts the pinned" "$(py lister.py --repo "$R" --marks "$MARKS" 2>&1 >/dev/null)" "pinned 2"

mkdir -p "$TMP/moved/docs"
{ printf 'new first line\nnew second line\n'; cat "$R/docs/a.md"; } > "$TMP/moved/docs/a.md"
cp "$R/docs/b.md" "$TMP/moved/docs/"
eq "lister: lines inserted above do not lose a passage (same marks)" "$(py lister.py --repo "$TMP/moved" --marks "$MARKS" 2>/dev/null)" "$(cat "$MARKS")"
eq "lister ranges: the passage moved down by the two inserted lines" "$(py lister.py --repo "$TMP/moved" --marks "$MARKS" --format ranges 2>/dev/null | sed -n 1p | cut -f1-3)" "docs/a.md${T}7${T}10"
sed 's/^second step the script does$/second step the script does differently/' "$R/docs/a.md" > "$TMP/moved/docs/a.md"
run py lister.py --repo "$TMP/moved" --marks "$MARKS" --format ranges
has "lister: an edited passage is reported as dropped" "$OUT" "1 passages edited or removed since marked"
lacks "lister: and is not listed" "$(py lister.py --repo "$TMP/moved" --marks "$MARKS" --format ranges 2>/dev/null)" "## Steps"

CUTS="$TMP/cuts.tsv"
{
    printf 'docs/a.md\t5\t8\tCUT\t## Env table\t| `X_TWO` | two |\tscripts/tool.sh:2\t-\n'
    printf 'docs/a.md\t23\t24\tCUT\t## Tail\ttail restates code\tscripts/tool.sh:3\t-\n'
} > "$CUTS"
mkdir -p "$TMP/ap/docs"
cp "$R/docs/a.md" "$TMP/ap/docs/a.md"
run py apply_cuts.py "$TMP/ap" "$CUTS"
has "apply_cuts: a clean cuts file checks OK" "$OUT" "OK checked"
eq "apply_cuts: a check alone writes nothing" "$(cat "$TMP/ap/docs/a.md")" "$(cat "$R/docs/a.md")"
run py apply_cuts.py "$TMP/ap" "$CUTS" --apply
eq "apply_cuts: applies" "$RC" "0"
cat > "$TMP/ap-want.md" <<'EOF'
# Title

Intro line that stays.

Kept judgement paragraph, why we do it.

## Steps
first step the script does
second step the script does

pinned text asserted-phrase-alpha stays

allowed line kept for dropped terms


double blank above stays

end
EOF
eq "apply_cuts: the double blank line outside the cuts is untouched, the seams hold one blank" "$(cat "$TMP/ap/docs/a.md")" "$(cat "$TMP/ap-want.md")"
{
    printf 'docs/a.md\t5\t8\tCUT\t## Env table\t| `X_TWO` | two |\tx\t-\n'
    printf 'docs/a.md\t9\t10\tCUT\tWRONG ANCHOR\tKept judgement paragraph, why we d\tx\t-\n'
} > "$TMP/bad-cuts.tsv"
cp "$R/docs/a.md" "$TMP/ap/docs/a.md"
run py apply_cuts.py "$TMP/ap" "$TMP/bad-cuts.tsv" --apply
eq "apply_cuts: one bad anchor refuses the whole file" "$RC" "1"
has "apply_cuts: names the anchor problem" "$OUT" "anchor mismatch"
eq "apply_cuts: and nothing is written, not even the good row" "$(cat "$TMP/ap/docs/a.md")" "$(cat "$R/docs/a.md")"
{ printf 'docs/a.md\t5\t8\tPOINTER\t## Env table\t| `X_TWO` | two |\tx\tSee `scripts/tool.sh`.\n'; } > "$TMP/ptr.tsv"
run py apply_cuts.py "$TMP/ap" "$TMP/ptr.tsv" --apply
eq "apply_cuts: a POINTER row leaves its one line" "$(sed -n 5p "$TMP/ap/docs/a.md")" 'See `scripts/tool.sh`.'

FIX="$HERE/fixtures/phase1-files.txt"
run py lane_guard.py --manifest "$FIX" --files "$FIX"
eq "lane guard: the phase 1 file list against its own manifest passes" "$RC" "0"
{ cat "$FIX"; echo "docs/internals/not-in-the-lane.md"; } > "$TMP/plus-one.txt"
run py lane_guard.py --manifest "$FIX" --files "$TMP/plus-one.txt"
eq "lane guard: one file outside the lane is refused" "$RC" "1"
has "lane guard: and named" "$OUT" "docs/internals/not-in-the-lane.md"
run py lane_guard.py --manifest "$FIX" --files "$TMP/plus-one.txt" --allow 'docs/internals/not-in-*.md'
eq "lane guard: an --allow glob admits it" "$RC" "0"
printf '%s\n' "$(cat "$FIX")" | py lane_guard.py --manifest "$FIX" --files - >/dev/null 2>&1
eq "lane guard: files from stdin" "$?" "0"
: > "$TMP/empty.txt"
run py lane_guard.py --manifest "$FIX" --files "$TMP/empty.txt"
eq "lane guard: an empty change list is unusable, not a pass" "$RC" "2"
run py lane_guard.py --lane no-such-lane --files "$FIX"
eq "lane guard: an unknown lane is unusable" "$RC" "2"
run py lane_guard.py --lane D2-internals --files "$FIX"
eq "lane guard: a shipped lane list refuses the phase 1 files" "$RC" "1"
if [ -n "$TOP" ] && git -C "$TOP" cat-file -e "1822b51a3^{commit}" 2>/dev/null; then
    run py lane_guard.py --manifest "$FIX" --repo "$TOP" --base 1822b51a3~1 --head 1822b51a3
    eq "lane guard: the real merged phase 1 diff passes with its own file list" "$RC" "0"
    sed 1d "$FIX" > "$TMP/short-manifest.txt"
    run py lane_guard.py --manifest "$TMP/short-manifest.txt" --repo "$TOP" --base 1822b51a3~1 --head 1822b51a3
    eq "lane guard: the same diff against a list missing one file is refused" "$RC" "1"
else
    echo "NOTE lane guard: commit 1822b51a3 is not in this clone, the file-list control above still ran"
fi
lanes_dup="$(cd "$HERE/lanes" && cut -f1 -- *.txt | sort | uniq -d)"
eq "lanes: no file sits in two lanes" "$lanes_dup" ""

scenario() { g checkout -q -b "$1" "$BASE"; }
commit_all() { g add -A; g commit -q -m "$1"; }
delete_lines() { local f="$1"; shift; local expr="" n; for n in "$@"; do expr="$expr || NR==$n"; done; awk "!(0 $expr)" "$f" > "$f.new" && mv "$f.new" "$f"; }

scenario clean
py apply_cuts.py "$R" "$CUTS" --apply >/dev/null
commit_all clean
run py cut_bounds.py --repo "$R" --base "$BASE" --head clean --marks "$MARKS"
eq "cut bounds: cutting two marked passages passes" "$RC" "0"
has "cut bounds: reports what it checked" "$OUT" "all inside marked passages"

scenario judgement
delete_lines "$R/docs/a.md" 10
commit_all judgement
run py cut_bounds.py --repo "$R" --base "$BASE" --head judgement --marks "$MARKS"
eq "cut bounds: removing the unmarked judgement paragraph is refused" "$RC" "1"
has "cut bounds: names the file and line" "$OUT" "docs/a.md:10: removed line outside a marked passage"

scenario partial
py apply_cuts.py "$R" "$CUTS" --apply >/dev/null
delete_lines "$R/docs/a.md" 3
commit_all partial
run py cut_bounds.py --repo "$R" --base "$BASE" --head partial --marks "$MARKS"
eq "cut bounds: a clean cut plus one stray removed line is refused" "$RC" "1"
has "cut bounds: names the stray line" "$OUT" "Intro line that stays"

scenario blank-only
delete_lines "$R/docs/a.md" 2
commit_all blank-only
run py cut_bounds.py --repo "$R" --base "$BASE" --head blank-only --marks "$MARKS"
eq "cut bounds: a blank line removed away from any cut is refused" "$RC" "1"

scenario unmarked-file
printf '# C\nline to drop\nend\n' > "$R/docs/c.md"
g add -A; g commit -q -m c
C_BASE="$(g rev-parse HEAD)"
delete_lines "$R/docs/c.md" 2
commit_all c-cut
run py cut_bounds.py --repo "$R" --base "$C_BASE" --head HEAD --marks "$MARKS"
eq "cut bounds: a removal in a file with no marks is refused" "$RC" "1"

scenario added
printf 'a new line\n' >> "$R/docs/a.md"
commit_all added
run py cut_bounds.py --repo "$R" --base "$BASE" --head added --marks "$MARKS"
eq "cut bounds: an added line with nothing removed is refused" "$RC" "1"

scenario pointer
py apply_cuts.py "$R" "$TMP/ptr.tsv" --apply >/dev/null
commit_all pointer
run py cut_bounds.py --repo "$R" --base "$BASE" --head pointer --marks "$MARKS"
eq "cut bounds: a one-line pointer in place of a marked passage passes" "$RC" "0"

scenario two-lines
awk 'NR==5{print "one"; print "two"; next} NR>=6 && NR<=8{next} {print}' "$R/docs/a.md" > "$R/docs/a.new" && mv "$R/docs/a.new" "$R/docs/a.md"
commit_all two-lines
run py cut_bounds.py --repo "$R" --base "$BASE" --head two-lines --marks "$MARKS"
eq "cut bounds: two lines added where a passage went is refused" "$RC" "1"

scenario slide
delete_lines "$R/docs/b.md" 2 3
commit_all slide
run py cut_bounds.py --repo "$R" --base "$BASE" --head slide --marks "$MARKS"
eq "cut bounds: a cut that git draws one line off (equal neighbours) still passes" "$RC" "0"

scenario binary
delete_lines "$R/docs/a.md" 5
printf '\000\001' > "$R/docs/blob.bin"
commit_all binary
run py cut_bounds.py --repo "$R" --base "$BASE" --head binary --marks "$MARKS"
eq "cut bounds: a binary change beside a text hunk is refused" "$RC" "1"
has "cut bounds: names the binary file" "$OUT" "docs/blob.bin: binary change"

scenario dashline
{ printf -- '-- dashed line\n'; cat "$R/docs/a.md"; } > "$R/docs/a.new" && mv "$R/docs/a.new" "$R/docs/a.md"
commit_all dashline-add
DBASE="$(g rev-parse HEAD)"
delete_lines "$R/docs/a.md" 1 11
commit_all dashline-del
run py cut_bounds.py --repo "$R" --base "$DBASE" --head dashline --marks "$MARKS"
eq "cut bounds: a removed line that starts with two dashes does not hide the next hunk" "$RC" "1"
has "cut bounds: it is named as outside the marks" "$OUT" "removed line outside a marked passage"

run py cut_bounds.py --repo "$R" --base "$BASE" --head "$BASE" --marks "$MARKS"
eq "cut bounds: an empty diff is unusable, not a pass" "$RC" "2"
g checkout -q main

ev() { printf 'docs/a.md\t5\t8\tCUT\t## Env table\t| `X_TWO` | two |\t%s\t-\n' "$1" > "$TMP/ev.tsv"; run py evidence_gate.py --repo "$R" --cuts "$TMP/ev.tsv"; }
ev 'scripts/tool.sh:2-3 env names, "X_ONE" echoed'
eq "evidence: an existing path, in-range lines and quoted text present passes" "$RC" "0"
ev 'tool.sh:3'
eq "evidence: a bare file name that matches a tracked file passes" "$RC" "0"
ev 'scripts/to*.sh:1'
eq "evidence: a glob that matches passes" "$RC" "0"
ev 'scripts/gone.sh:2'
eq "evidence: a missing code path is refused" "$RC" "1"
has "evidence: names the missing path" "$OUT" "cited path not found: scripts/gone.sh"
ev 'scripts/tool.sh:99'
eq "evidence: a line number past the file is refused" "$RC" "1"
ev 'scripts/tool.sh:3 "no such text anywhere"'
eq "evidence: quoted text the cited file lacks is refused" "$RC" "1"
has "evidence: names the quote" "$OUT" "quoted text not in any cited file"
ev 'docs/a.md:5'
eq "evidence: the page being cut is no evidence for itself" "$RC" "1"
ev 'it is obvious from the code'
eq "evidence: prose with no code path is refused" "$RC" "1"
ev 'nowhere.sh:1'
eq "evidence: a bare name no tracked file has is refused" "$RC" "1"
printf 'docs/a.md\t5\t8\tCUT\n' > "$TMP/ev.tsv"
run py evidence_gate.py --repo "$R" --cuts "$TMP/ev.tsv"
eq "evidence: a malformed row is refused" "$RC" "1"

REC="$TMP/rec.tsv"
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "model-x" "note"; }
mkrec() { { echo "# second-read record v1"; [ -n "${REVIEWED:-}" ] && printf '#reviewed-bytes\t%s\n' "$REVIEWED"; cat; } > "$REC"; }
{ row docs/a.md '## Env table' 400 ok; row docs/a.md '## Tail' 40 ok; } | mkrec
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: every applied cut answered ok passes" "$RC" "0"
has "second read: prints the counts" "$OUT" "proposed=2 ok=2 lost=0 applied=2"
{ row docs/a.md '## Env table' 400 ok; row docs/a.md '## Tail' 40 lost; } | mkrec
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: an applied cut marked lost is refused" "$RC" "1"
has "second read: names the cut" "$OUT" "is marked lost"
{ row docs/a.md '## Env table' 400 ok; } | mkrec
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: an applied cut with no row is refused" "$RC" "1"
has "second read: names it" "$OUT" "has no row in the record"
run py second_read.py --record "$TMP/no-such-record.tsv" --cuts "$CUTS"
eq "second read: no record is refused" "$RC" "1"
printf 'docs/a.md\tx\t1\tok\tm\tn\n' > "$REC"
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: a record without its header line is refused" "$RC" "1"
{ printf 'docs/a.md\t## Env table\t400\tmaybe\tmodel-x\tn\n'; } | mkrec
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: a verdict other than ok or lost is refused" "$RC" "1"
{ printf 'docs/a.md\t## Env table\t400\tok\t\tn\n'; } | mkrec
run py second_read.py --record "$REC" --cuts "$CUTS"
eq "second read: a row with no reviewer is refused" "$RC" "1"

mk10() { local lost="$1" i; for i in 1 2 3 4 5 6 7 8 9 10; do if [ "$i" -le "$lost" ]; then row docs/a.md "passage $i" 100 lost; else row docs/a.md "passage $i" 100 ok; fi; done; }
{ printf 'docs/a.md\t1\t1\tCUT\tpassage 10\tx\tx\t-\n'; } > "$TMP/applied.tsv"
mk10 2 | mkrec
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv"
eq "second read: 2 lost of 10 is exactly one in five, rule 2 holds" "$RC" "0"
has "second read: says rule 2 is ok" "$OUT" "stop-rule-2: ok, 2 of 10"
mk10 3 | mkrec
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv"
eq "second read: 3 lost of 10 trips rule 2 (exit 3)" "$RC" "3"
has "second read: says rule 2 tripped" "$OUT" "stop-rule-2: TRIPPED, 3 of 10"
{ row docs/a.md 'passage 1' 100 lost; row docs/a.md 'passage 10' 100 ok; } | mkrec
printf 'docs/a.md\t1\t1\tCUT\tpassage 10\tx\tx\t-\n' > "$TMP/applied.tsv"
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv"
has "second read: under 10 proposed cuts rule 2 does not apply" "$OUT" "stop-rule-2: n/a, 2 proposed"

BIG="$TMP/big-marks.tsv"
printf 'docs/a.md\tq\tq\t1\t150000\tabc123abc123\t-\n' > "$BIG"
{ row docs/a.md 'passage 10' 1000 ok; } | { REVIEWED=120000; mkrec; }
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv" --marks "$BIG"
eq "second read: 1000 of 120000 bytes read is under 2%, rule 1 trips (exit 3)" "$RC" "3"
has "second read: says rule 1 tripped" "$OUT" "stop-rule-1: TRIPPED"
{ row docs/a.md 'passage 10' 5000 ok; } | { REVIEWED=120000; mkrec; }
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv" --marks "$BIG"
eq "second read: 5000 of 120000 is over 2%, rule 1 holds" "$RC" "0"
{ row docs/a.md 'passage 10' 1000 ok; } | { REVIEWED=50000; mkrec; }
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv" --marks "$BIG"
has "second read: under 100 KB read so far, rule 1 is not yet" "$OUT" "stop-rule-1: not yet"
run py second_read.py --record "$REC" --cuts "$TMP/applied.tsv" --marks "$MARKS"
has "second read: a lane under 100 KB is not subject to rule 1" "$OUT" "stop-rule-1: n/a"

shipped="$(python3 -I -c '
import os, sys
sys.path.insert(0, sys.argv[1])
import pa_lib
bad = []
for name in sorted(os.listdir(os.path.join(sys.argv[1], "marks"))):
    listed = set(pa_lib.read_manifest(os.path.join(sys.argv[1], "lanes", name[:-4] + ".txt")))
    for f in pa_lib.load_marks(os.path.join(sys.argv[1], "marks", name)):
        if f not in listed:
            bad.append(name + ": " + f)
print("\n".join(bad))' "$HERE" 2>&1)"
eq "marks: every shipped marks file loads and names only files of its own lane" "$shipped" ""
eq "marks: one marks file per lane" "$(cd "$HERE/marks" && printf '%s\n' *.tsv | sed 's/\.tsv$//')" "$(cd "$HERE/lanes" && printf '%s\n' *.txt | sed 's/\.txt$//')"
parse_bad=""
for f in "$HERE"/*.py "$HERE"/measure/*.py; do
    python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$f" 2>/dev/null || parse_bad="$parse_bad $f"
done
eq "every python file parses" "$parse_bad" ""
sh_bad=""
for f in "$HERE"/*.sh "$HERE"/measure/*.sh; do bash -n "$f" 2>/dev/null || sh_bad="$sh_bad $f"; done
eq "every shell file parses" "$sh_bad" ""
eq "the label prefix the grader reads is data, not code" "$(python3 -I -c 'import json, sys; print(sorted(json.load(open(sys.argv[1])))[0])' "$HERE/measure/tasks.json")" "t1"

echo "prose-ablation: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
