#!/usr/bin/env bash
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOL="$PLUGIN_DIR/tools/clip-funnel.mjs"
BUILD="$SCRIPT_DIR/fixtures/clip-funnel/build-vault.sh"
PRELOAD="$SCRIPT_DIR/fixtures/clip-funnel/count-reads.mjs"
D="2026-06-28"

pass=0
fail=0
assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

jget() {
    node -e 'let o = JSON.parse(process.argv[2]); for (const k of process.argv[1].split(".")) o = o?.[k]; process.stdout.write(JSON.stringify(o))' "$1" "$2"
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/clip-funnel.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

A="$tmp/a"; bash "$BUILD" "$A"
B="$tmp/b"; bash "$BUILD" "$B" --apply-ledger

echo "Group 1: every stage counts what the fixture holds (no apply ledger)"
out="$(node "$TOOL" --vault "$A" --as-of "$D" 2>"$tmp/err")"; rc=$?
assert "exit 0" "0" "$rc"
assert "stderr empty" "" "$(cat "$tmp/err")"
assert "as_of echoed" '"2026-06-28"' "$(jget as_of "$out")"
assert "the window defaults to 7 days" "7" "$(jget window_days "$out")"
assert "intake: clips taken in" "10" "$(jget intake.clips "$out")"
assert "intake: taken in inside the window" "6" "$(jget intake.moved_in_window "$out")"
assert "intake: last" '"2026-06-28"' "$(jget intake.last "$out")"
assert "cited: clips linked by a synthesis page (by name, a stale folder counts)" "4" "$(jget cited.clips "$out")"
assert "cited: share of the clips taken in" "0.4" "$(jget cited.share "$out")"
assert "cited: synthesis pages" "2" "$(jget cited.synthesis_pages "$out")"
assert "cited: pages dated inside the window" "0" "$(jget cited.moved_in_window "$out")"
assert "cited: last page" '"2026-06-18"' "$(jget cited.last "$out")"
assert "subjects: distinct pages created" "2" "$(jget subjects.created "$out")"
assert "subjects: distinct pages extended" "2" "$(jget subjects.extended "$out")"
assert "subjects: distinct pages touched inside the window" "2" "$(jget subjects.moved_in_window "$out")"
assert "subjects: last" '"2026-06-27"' "$(jget subjects.last "$out")"
assert "actions: open (a dismissed, a ticked and a non-report line are not)" "3" "$(jget actions.open "$out")"
assert "actions: an absent ledger is zero applied" "0" "$(jget actions.applied "$out")"
assert "actions: last applied" "null" "$(jget actions.last "$out")"
assert "media: clips waiting (an inbox ig flag and two x flags; _done, _rejected and false do not)" "3" "$(jget media.waiting "$out")"
assert "media: enriched inside the window, an inbox clip included" "2" "$(jget media.moved_in_window "$out")"
assert "media: last" '"2026-06-26"' "$(jget media.last "$out")"
assert "stalled lists the stages with no movement, in stage order" '["cited","actions"]' "$(jget stalled "$out")"

echo "Group 2: the applied-actions ledger moves actions from open to applied"
outb="$(node "$TOOL" --vault "$B" --as-of "$D" 2>&1)"
assert "applied: distinct fold/archive ids" "2" "$(jget actions.applied "$outb")"
assert "open: an applied id is no longer open" "1" "$(jget actions.open "$outb")"
assert "applied inside the window" "1" "$(jget actions.moved_in_window "$outb")"
assert "last applied" '"2026-06-27"' "$(jget actions.last "$outb")"
assert "a stage with movement is not stalled" '["cited"]' "$(jget stalled "$outb")"

echo "Group 3: the seven-day stall flag on the subject stage"
subj() {
    local v="$tmp/s"; rm -rf "$v"; bash "$BUILD" "$v"
    if [ -n "$1" ]; then printf '%s\n' "$1" > "$v/.synthesize-stubs.ledger.jsonl"; else rm -f "$v/.synthesize-stubs.ledger.jsonl"; fi
    node "$TOOL" --vault "$v" --as-of "$D" 2>&1
}
o="$(subj '{"ts":"2026-06-27T10:00:00.000Z","action":"stub-create","subject":"30-Resources/Concepts/Y.md"}')"
assert "created yesterday: not stalled" "false" "$(node -e 'process.stdout.write(String(JSON.parse(process.argv[1]).stalled.includes("subjects")))' "$o")"
o="$(subj '{"ts":"2026-06-22T10:00:00.000Z","action":"stub-create","subject":"30-Resources/Concepts/Y.md"}')"
assert "created 6 days ago, the oldest day of the window: not stalled" "false" "$(node -e 'process.stdout.write(String(JSON.parse(process.argv[1]).stalled.includes("subjects")))' "$o")"
o="$(subj '{"ts":"2026-06-21T10:00:00.000Z","action":"stub-create","subject":"30-Resources/Concepts/Y.md"}')"
assert "created 7 days ago: stalled" "true" "$(node -e 'process.stdout.write(String(JSON.parse(process.argv[1]).stalled.includes("subjects")))' "$o")"
assert "created 7 days ago: the last movement is still reported" '"2026-06-21"' "$(jget subjects.last "$o")"
o="$(subj '')"
assert "no subject ledger: zero created, extended" "0 0" "$(jget subjects.created "$o") $(jget subjects.extended "$o")"
assert "no subject ledger: stalled, last null" "true null" "$(node -e 'const j=JSON.parse(process.argv[1]);process.stdout.write(j.stalled.includes("subjects")+" "+j.subjects.last)' "$o")"
o="$(subj '{"ts":"2026-06-27T10:00:00.000Z","action":"densify","subject":"60-Maps/Z-MOC.md"}')"
assert "extended yesterday: not stalled" "false" "$(node -e 'process.stdout.write(String(JSON.parse(process.argv[1]).stalled.includes("subjects")))' "$o")"

echo "Group 4: --days sets the window"
out14="$(node "$TOOL" --vault "$A" --as-of "$D" --days 14 2>&1)"
assert "window_days follows --days" "14" "$(jget window_days "$out14")"
assert "a wider window counts more intake" "7" "$(jget intake.moved_in_window "$out14")"
assert "a wider window reaches the 06-18 synthesis page" "1" "$(jget cited.moved_in_window "$out14")"
out1="$(node "$TOOL" --vault "$A" --as-of "$D" --days 1 2>&1)"
assert "a 1-day window is the as-of day only" "4" "$(jget intake.moved_in_window "$out1")"

echo "Group 5: deterministic and read-only"
node "$TOOL" --vault "$A" --as-of "$D" > "$tmp/run1.json" 2>&1
node "$TOOL" --vault "$A" --as-of "$D" > "$tmp/run2.json" 2>&1
assert "two runs print identical bytes" "" "$(cmp "$tmp/run1.json" "$tmp/run2.json" 2>&1)"
assert "the output is one JSON document" "object" "$(node -e 'process.stdout.write(typeof JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")))' "$tmp/run1.json")"
snap() { (cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort; find . | LC_ALL=C sort) | cksum; }
before="$(snap "$A")"
node "$TOOL" --vault "$A" --as-of "$D" >/dev/null 2>&1
assert "the vault is byte for byte unchanged after a run (no file, no lock)" "$before" "$(snap "$A")"

echo "Group 6: each vault file is read once"
FUNNEL_READ_LOG="$tmp/reads.log" node --import "$PRELOAD" "$TOOL" --vault "$A" --as-of "$D" >/dev/null 2>&1
assert "no path is read twice" "" "$(awk -F'\t' '$1 > 1' "$tmp/reads.log")"
assert "all ten evidence clips were read (the check is not vacuous)" "10" "$(grep -c '/Clippings/_evidence/e' "$tmp/reads.log")"

echo "Group 7: empty vault and bad arguments"
mkdir -p "$tmp/empty"
oute="$(node "$TOOL" --vault "$tmp/empty" --as-of "$D" 2>&1)"; rc=$?
assert "an empty vault is not an error" "0" "$rc"
assert "empty: counts are zero, share is 0 not NaN" "0 0 0" "$(jget intake.clips "$oute") $(jget cited.share "$oute") $(jget actions.open "$oute")"
assert "empty: the flow stages are stalled" '["intake","cited","subjects"]' "$(jget stalled "$oute")"
node "$TOOL" --vault "$tmp/none" --as-of "$D" >/dev/null 2>&1; assert "a missing vault exits 1" "1" "$?"
node "$TOOL" --as-of "$D" >/dev/null 2>&1; assert "no --vault exits 1" "1" "$?"
node "$TOOL" --vault "$A" --as-of 2026-13-01 >/dev/null 2>&1; assert "an impossible --as-of exits 1" "1" "$?"
node "$TOOL" --vault "$A" --as-of >/dev/null 2>&1; assert "--as-of with no value exits 1" "1" "$?"
node "$TOOL" --vault "$A" --as-of "" >/dev/null 2>&1; assert "--as-of with an empty value exits 1" "1" "$?"
node "$TOOL" --vault "$A" --days 0 >/dev/null 2>&1; assert "--days 0 exits 1" "1" "$?"
huge="$(head -c 400 /dev/zero | tr '\0' '9')"
err="$(node "$TOOL" --vault "$A" --as-of "$D" --days "$huge" 2>&1 >/dev/null)"; rc=$?
assert "--days with hundreds of digits exits 1" "1" "$rc"
case "$err" in *"from 1 to 36500"*) s=ok ;; *) s="$(printf '%s' "$err" | head -c 200)" ;; esac
assert "--days with hundreds of digits names the bound in its usage line" "ok" "$s"
case "$err" in *"cannot read the vault"*) s=reached ;; *) s=refused-early ;; esac
assert "--days with hundreds of digits never reaches the date code" "refused-early" "$s"
node "$TOOL" --vault "$A" --as-of "$D" --days 36500 >/dev/null 2>&1; assert "--days at the bound is accepted" "0" "$?"
node "$TOOL" --vault "$A" --as-of "$D" --days 36501 >/dev/null 2>&1; assert "--days past the bound exits 1" "1" "$?"
node "$TOOL" --vault "$A" --bogus >/dev/null 2>&1; assert "an unknown flag exits 1" "1" "$?"

echo "Group 8: the default day and a clip without frontmatter"
oute="$(node "$TOOL" --vault "$tmp/empty" 2>&1)"
assert "--as-of defaults to today, local" "\"$(date +%F)\"" "$(jget as_of "$oute")"
mkdir -p "$tmp/nofm/Clippings/_evidence"
printf 'A clip with no frontmatter.\n' > "$tmp/nofm/Clippings/_evidence/x.md"
outn="$(node "$TOOL" --vault "$tmp/nofm" --as-of "$D" 2>&1)"
assert "a clip with no frontmatter is taken in but has no day" "1 0 null" "$(jget intake.clips "$outn") $(jget intake.moved_in_window "$outn") $(jget intake.last "$outn")"
assert "a clip with no frontmatter is not waiting on media" "0" "$(jget media.waiting "$outn")"

echo "Group 9: a vault folder that cannot be read is an error, not a zero"
mkdir -p "$tmp/locked/Clippings/_evidence"
chmod 000 "$tmp/locked/Clippings/_evidence"
if [ -r "$tmp/locked/Clippings/_evidence" ]; then
    echo "  SKIP  this user is not bound by the directory mode: unreadable-folder case"
else
    node "$TOOL" --vault "$tmp/locked" --as-of "$D" >/dev/null 2>"$tmp/locked.err"; assert "an unreadable evidence folder exits 1" "1" "$?"
    assert "the error says the vault could not be read" "yes" "$(grep -q 'cannot read the vault' "$tmp/locked.err" && echo yes || echo no)"
fi
chmod 755 "$tmp/locked/Clippings/_evidence"
mkdir -p "$tmp/odd/Clippings"; printf 'not a folder\n' > "$tmp/odd/Clippings/_evidence"
node "$TOOL" --vault "$tmp/odd" --as-of "$D" >/dev/null 2>&1; assert "a file where the evidence folder belongs reads as no evidence" "0" "$?"

echo "Group 10: the funnel reads the ledger the real apply tool writes"
R="$tmp/real"
mkdir -p "$R/.obsidian" "$R/Clippings/_evidence" "$R/60-Maps" "$R/50-Journal/Daily"
printf -- '---\ntype: moc\ntitle: "Alpha MOC"\ntags:\n  - alpha\n  - moc\n---\n\n# Alpha\n\n## Evidence\n' > "$R/60-Maps/Alpha-MOC.md"
for n in a1 a2; do
    printf -- '---\ntitle: "Clip %s"\ntype: article\nstatus: reviewed\nprocessed: true\ntriaged_at: %s\nevidence_kind:\n  - concepts\ntags:\n  - alpha\n---\nBody.\n' "$n" "$D" > "$R/Clippings/_evidence/$n.md"
done
printf -- '---\ntitle: "Clip z1"\ntype: article\nstatus: reviewed\nprocessed: true\ntriaged_at: %s\nevidence_kind:\n  - concepts\n---\nBody.\n' "$D" > "$R/Clippings/_evidence/z1.md"
node "$PLUGIN_DIR/tools/daily-timeline.mjs" --vault "$R" --date "$D" >/dev/null 2>&1
outr="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "before the apply: a fold and an archive are open, none applied" "2 0" "$(jget actions.open "$outr") $(jget actions.applied "$outr")"
node "$PLUGIN_DIR/tools/apply-clip-actions.mjs" --vault "$R" --date "$D" --apply --limit 50 >/dev/null 2>&1
outr="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "after the apply: both are applied and none is open" "0 2" "$(jget actions.open "$outr") $(jget actions.applied "$outr")"

echo "Group 11: archived clips are counted on their own line and left out of the rest"
R="$tmp/arch"; bash "$BUILD" "$R"
arch_clip() { printf -- '---\ntype: tweet\ntriaged_at: %s\n%s\n---\n\nSynthetic clip body.\n' "$2" "$3" > "$R/Clippings/_evidence/$1.md"; }
arch_clip e11 2026-06-28 $'archived: true\narchived_at: 2026-06-28'
arch_clip e12 2026-06-27 $'archived: true\narchived_at: 2026-06-28'
arch_clip e13 2026-06-26 'archived: false'
printf -- '---\ndate: 2026-06-20\ntype: synthesis\n---\n\n- [[Clippings/_evidence/e12]]\n- [[Clippings/_evidence/e13]]\n' > "$R/Clippings/_synthesis/s3.md"
outr="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "archived: the two archived clips are counted" "2" "$(jget intake.archived "$outr")"
assert "archived: on a line of its own" "1" "$(grep -c '^    "archived": 2,$' <<<"$outr")"
assert "archived: a vault with none archived reports zero" "0" "$(jget intake.archived "$out")"
assert "intake: the archived clips are left out (the eleven live clips; archived: false is live)" "11" "$(jget intake.clips "$outr")"
assert "intake: an archived clip is not a clip taken in" "7" "$(jget intake.moved_in_window "$outr")"
assert "cited: a live clip cited by the new page counts, an archived one does not" "5" "$(jget cited.clips "$outr")"
assert "cited: the share is of the live clips" "0.455" "$(jget cited.share "$outr")"
assert "not yet cited: the archived clips are not in it" "6" "$(( $(jget intake.clips "$outr") - $(jget cited.clips "$outr") ))"
FUNNEL_READ_LOG="$tmp/reads-arch.log" node --import "$PRELOAD" "$TOOL" --vault "$R" --as-of "$D" >/dev/null 2>&1
assert "archived: no path is read twice" "" "$(awk -F'\t' '$1 > 1' "$tmp/reads-arch.log")"
assert "archived: the archived clips were read (the check is not vacuous)" "2" "$(grep -c '/Clippings/_evidence/e1[12]\.md' "$tmp/reads-arch.log")"
before_r="$(snap "$R")"
node "$TOOL" --vault "$R" --as-of "$D" >/dev/null 2>&1
assert "archived: the vault is byte for byte unchanged after a run" "$before_r" "$(snap "$R")"

echo "Group 12: a .transcript.md artifact in _evidence is not a clip"
R="$tmp/transcript"; bash "$BUILD" "$R"
printf -- '---\ntype: transcript\nprocessed: true\n---\n\n# Transcript\n\nhello\n' > "$R/Clippings/_evidence/e1.transcript.md"
outr="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "intake: the artifact is not counted" "$(jget intake.clips "$out")" "$(jget intake.clips "$outr")"
assert "the funnel is the same with and without it" "$out" "$outr"

echo "Group 13: a synthesis page counts as cited movement only when it cites a processed clip"
R="$tmp/uncited-synth"
mkdir -p "$R/Clippings/_evidence" "$R/Clippings/_synthesis" "$R/50-Journal/Daily"
printf -- '---\ntype: tweet\nprocessed: true\ntriaged_at: 2026-06-27\n---\n\nClip body.\n' > "$R/Clippings/_evidence/c1.md"
printf -- '---\ndate: 2026-06-27\ntype: synthesis\n---\n\nLinks only [[Unrelated Note]] and unfinished [[c1\n' > "$R/Clippings/_synthesis/s-uncited.md"
outr="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "uncited page: synthesis_pages still counts it" "1" "$(jget cited.synthesis_pages "$outr")"
assert "uncited page: cited movement stays zero" "0" "$(jget cited.moved_in_window "$outr")"
assert "uncited page: cited last stays null" "null" "$(jget cited.last "$outr")"
assert "uncited page: cited stage is flagged stalled" "yes" "$(stalled="$(jget stalled "$outr")" && grep -q '"cited"' <<< "$stalled" && echo yes || echo no)"
printf -- '---\ndate: 2026-06-27\ntype: synthesis\n---\n\nMentions [[unfinished and [[c1]] on one line.\n' > "$R/Clippings/_synthesis/s-uncited.md"
outr_after_unclosed="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "closed link after unfinished opener still counts as cited movement" "1" "$(jget cited.moved_in_window "$outr_after_unclosed")"
assert "closed link after unfinished opener clears stalled" "no" "$(stalled="$(jget stalled "$outr_after_unclosed")" && grep -q '"cited"' <<< "$stalled" && echo yes || echo no)"
printf -- '---\ndate: 2026-06-27\ntype: synthesis\n---\n\nLinks [[Unrelated Note]] and [[Clippings/_evidence/c1]].\n' > "$R/Clippings/_synthesis/s-uncited.md"
outr2="$(node "$TOOL" --vault "$R" --as-of "$D" 2>&1)"
assert "citing page: synthesis_pages is unchanged" "1" "$(jget cited.synthesis_pages "$outr2")"
assert "citing page: cited movement is one" "1" "$(jget cited.moved_in_window "$outr2")"
assert "citing page: cited last records the page date" '"2026-06-27"' "$(jget cited.last "$outr2")"
assert "citing page: cited stage is no longer stalled" "no" "$(stalled="$(jget stalled "$outr2")" && grep -q '"cited"' <<< "$stalled" && echo yes || echo no)"

echo
echo "test-clip-funnel: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
