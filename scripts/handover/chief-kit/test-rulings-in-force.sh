#!/usr/bin/env bash
# test-rulings-in-force.sh — rulings-in-force.sh records rulings in a ledger and renders
# only the rulings in force into a Current direction block, never dropping a ruling the
# ledger does not hold. Fixtures are synthetic text in the live block's shapes, in a temp
# bucket.
#
# Platform guard: bash 3.2+ and python3; same scope as chief.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/rulings-in-force.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/rulings-in-force-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

B="$W/bucket"
D="$B/specs/decisions"
L="$D/rulings-in-force.jsonl"
mkdir -p "$D"
for n in 901 902 903 904 905 906; do printf 'OPERATOR words of ruling %s.\n' "$n" > "$D/verbatim-decision-$n-2026-11-11.txt"; done
for n in 908 909; do printf 'OPERATOR words of ruling %s.\n' "$n" > "$D/verbatim-decision-$n-operator-11-12-ZH.txt"; done
printf '%s\n\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' \
    'OPERATOR 11-11 ZA (BINDING, decision 901): alpha reading of 901, the full text.' \
    'OPERATOR 11-11 ZA (BINDING, decision 902): bravo reading of 902, the full text.' \
    'OPERATOR 11-10 YZ (BINDING, decision 904): charlie reading of 904, the full text.' \
    'OPERATOR 11-10 YZ (BINDING, decision 905): delta reading of 905, no ledger row, the full text.' \
    'OPERATOR 11-09 WG (BINDING): echo, a ruling with no number, the full text.' \
    'OPERATOR 11-09 WF (BINDING, decisions 858 to 860): foxtrot, a range, the full text.' \
    'OPERATOR 11-11 ZB (BINDING): replaces decision 901 with the golf rule, the full text.' \
    'OPERATOR 11-01 AA (BINDING, decisions 1 to 100): a range too wide to expand, the full text.' \
    'OPERATOR 11-01 AA (BINDING, decisions 100 to 1): a reversed range, the full text.' \
    'OPERATOR 11-12 ZD, decision 903 (BINDING; verbatim specs/decisions/verbatim-decision-903-x.txt): hotel, its number before the parenthesis.' \
    'OPERATOR 11-12 ZE (BINDING, decision 907): india same opening words, numbered.' \
    'OPERATOR 11-12 ZE (BINDING): india same opening words, unnumbered, citing decision 907.' \
    'OPERATOR 11-11 ZF (relayed to ZG), decision 906 (BINDING): kilo, relayed, the full text.' > "$D/chief-direction-2026-11-11-p1.md"
rec() { bash "$SUT" record --bucket "$B" "$@" >/dev/null 2>&1; echo $?; }
v() { printf 'specs/decisions/verbatim-decision-%s-2026-11-11.txt' "$1"; }

# --- record
same "record: a first row without --line is refused" "$(rec --id 901 --status in-force --date 2026-11-11 --path "$(v 901)")" "1"
same "record: a non-numeric id is refused" "$(rec --id x1 --status in-force --date 2026-11-11 --line l --path "$(v 901)")" "1"
same "record: an unknown status is refused" "$(rec --id 901 --status gone --date 2026-11-11 --line l --path "$(v 901)")" "1"
same "record: superseded by itself is refused" "$(rec --id 901 --status 'superseded-by 901' --date 2026-11-11 --line l --path "$(v 901)")" "1"
same "record: a two-line --line is refused" "$(rec --id 901 --status in-force --date 2026-11-11 --line "$(printf 'a\nb')" --path "$(v 901)")" "1"
same "record: a missing verbatim file is refused" "$(rec --id 901 --status in-force --date 2026-11-11 --line l --path specs/decisions/verbatim-decision-999-x.txt)" "1"
same "record: a path outside specs/decisions is refused" "$(rec --id 901 --status in-force --date 2026-11-11 --line l --path ../../etc/hostname)" "1"
same "record: nothing was written by a refusal" "$([ -e "$L" ] && echo written || echo none)" "none"
same "record: the in-force ruling 901" "$(rec --id 901 --status in-force --date 2026-11-11 --line 'alpha one line for 901' --path "$(v 901)")" "0"
same "record: ruling 902" "$(rec --id 902 --status in-force --date 2026-11-11 --line 'bravo one line for 902' --path "$(v 902)")" "0"
same "record: 902 superseded by 903, the other fields carried" "$(rec --id 902 --status 'superseded-by 903')" "0"
same "record: ruling 904 recorded done" "$(rec --id 904 --status "done" --date 2026-11-10 --line 'charlie one line for 904' --path "$(v 904)")" "0"
same "record: the ledger holds one JSON row per record" "$(wc -l < "$L" | tr -d ' ')" "4"
same "record: the superseding row keeps the id's line and path" \
    "$(python3 -I -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])][2]; print(r["id"], r["status"], r["line"], r["path"])' "$L")" \
    "902 superseded-by 903 bravo one line for 902 $(v 902)"

# --- render
ptr='Full original text of every ruling below, byte for byte, is in 1 file under the bucket (specs/decisions/chief-direction-2026-11-11-p1.md). READ ALL OF THEM in your first turn.'
blk="$ptr

OPERATOR 11-11 ZA, decision 901: alpha reading of 901 …
OPERATOR 11-11 ZA, decision 902: bravo reading of 902 …
OPERATOR 11-10 YZ, decision 904: charlie reading of 904 …
OPERATOR 11-10 YZ, decision 905: delta reading of 905, no ledger row …
OPERATOR 11-09 WG: echo, a ruling with no number …
OPERATOR 11-09 WF, decisions 858 to 860: foxtrot, a range …
Chain order: one context line."
render() { printf '%s\n' "$1" | bash "$SUT" render --bucket "${2:-$B}"; }
out="$(render "$blk")"; rc=$?
same "render: exits 0" "$rc" "0"
same "render: the in-force ruling 901 is indexed with its date, line and short verbatim id" \
    "$(printf '%s\n' "$out" | grep -cxF "901 2026-11-11 alpha one line for 901 (verbatim 901-2026-11-11)")" "1"
same "render: the pointer says how a short verbatim id names its file" "$(printf '%s\n' "$out" | grep '^Full original text' | grep -c 'verbatim-decision-<short id>.txt')" "1"
same "render: only 901 is indexed (superseded 902 and done 904 are not)" "$(printf '%s\n' "$out" | grep -cE '^[0-9]+ 2026-')" "1"
same "render: the ledgered lines of 901, 902 and 904 leave the block" "$(printf '%s\n' "$out" | grep -cE 'decision (901|902|904):')" "0"
same "render: a ruling with no ledger row (905) is kept as it was" "$(printf '%s\n' "$out" | grep -cxF 'OPERATOR 11-10 YZ, decision 905: delta reading of 905, no ledger row …')" "1"
same "render: a ruling with no number is kept as it was" "$(printf '%s\n' "$out" | grep -cxF 'OPERATOR 11-09 WG: echo, a ruling with no number …')" "1"
same "render: a range whose numbers the ledger lacks is kept" "$(printf '%s\n' "$out" | grep -cF 'decisions 858 to 860: foxtrot')" "1"
same "render: a context line is kept" "$(printf '%s\n' "$out" | grep -cxF 'Chain order: one context line.')" "1"
same "render: the pointer line still names the companion file" "$(printf '%s\n' "$out" | grep '^Full original text' | grep -c 'specs/decisions/chief-direction-2026-11-11-p1.md')" "1"
same "render: rulings left unindexed keep the read-all duty" "$(printf '%s\n' "$out" | grep '^Full original text' | grep -c 'READ ALL OF those files in your first turn')" "1"
same "render: the pointer keeps the read-the-verbatim-file duty" "$(printf '%s\n' "$out" | grep '^Full original text' | grep -c 'before you act on one, read its verbatim file')" "1"
same "render: a second render of its own output changes nothing" "$(render "$out")" "$out"
same "render: the companion and verbatim files stay" "$(find "$D" -name 'verbatim-decision-90[1-5]-*' -o -name 'chief-direction-*' | wc -l | tr -d ' ')" "6"

old="$ptr

IN FORCE 777, 2026-11-01: a row rendered earlier whose ledger row is gone (verbatim: specs/decisions/x.txt)
IN FORCE 904, 2026-11-10: a row rendered earlier, now done (verbatim: $(v 904))"
out="$(render "$old")"
same "render: an earlier index row the ledger lacks is kept" "$(printf '%s\n' "$out" | grep -c '^IN FORCE 777, ')" "1"
same "render: an earlier index row now done leaves" "$(printf '%s\n' "$out" | grep -c '^IN FORCE 904, ')" "0"

mkdir -p "$W/empty"
same "render: with no ledger the block is unchanged" "$(render "$blk" "$W/empty")" "$blk"
same "render: with no pointer line the block is unchanged" "$(render "${blk#"$ptr"}")" "${blk#"$ptr"}"

for n in 858 859; do rec --id "$n" --status "done" --date 2026-11-09 --line "range $n" --path "$(v 905)" >/dev/null; done
same "render: a range with one number unledgered is kept" "$(render "$blk" | grep -cF 'decisions 858 to 860')" "1"
rec --id 860 --status in-force --date 2026-11-09 --line 'range 860' --path "$(v 905)" >/dev/null
same "render: a range with every number ledgered leaves" "$(render "$blk" | grep -cF 'decisions 858 to 860')" "0"
same "render: the range's in-force number is indexed" "$(render "$blk" | grep -c '^860 2026-11-09 range 860 ')" "1"
wide="$ptr

OPERATOR 11-01 AA, decisions 1 to 100: a range too wide to expand …
OPERATOR 11-01 AA, decisions 100 to 1: a reversed range …"
for n in 1 100; do rec --id "$n" --status "done" --date 2026-11-01 --line "end $n" --path "$(v 905)" >/dev/null; done
same "render: a range over 50 numbers is kept when only its ends are ledgered" "$(render "$wide" | grep -cF 'decisions 1 to 100: a range too wide')" "1"
same "render: a reversed range is kept when only its ends are ledgered" "$(render "$wide" | grep -cF 'decisions 100 to 1: a reversed range')" "1"
BP="$W/partial"; mkdir -p "$BP/specs/decisions"
printf '{"id": 901}\n' > "$BP/specs/decisions/rulings-in-force.jsonl"
out="$(render "$blk" "$BP")"; rc=$?
same "render: a ledger row without its status, line, date or path exits 3" "$rc" "3"
same "render: that render prints nothing, so the ruling is never dropped" "$out" ""
cite="$ptr

OPERATOR 11-11 ZA, decision 901: alpha reading of 901 …
OPERATOR 11-11 ZB, decision 901: replaces decision 901 with the golf rule …
OPERATOR 11-12 ZC, decision 902: an index line with no full text in the companions …
OPERATOR 11-12 ZD, decision 903: hotel, its number before the parenthesis.
OPERATOR 11-12 ZE, decision 907: india same opening words, numbered …
OPERATOR 11-12 ZE, decision 907: india same opening words, unnumbered …
OPERATOR 11-11 ZF, decision 906: kilo, relayed …
OPERATOR 11-12 ZH, decision 908: lima, the full text in the block, verbatim specs/decisions/verbatim-decision-908-operator-11-12-ZH.txt.
CHIEF ZH 11-12, decision 908: mike, a chief rule under 908, verbatim specs/decisions/verbatim-decision-908-operator-11-12-ZH.txt.
OPERATOR 11-12 ZJ, decision 908: november, a later ruling citing verbatim specs/decisions/verbatim-decision-908-operator-11-12-ZH.txt.
OPERATOR 11-12 ZH, decision 908: oscar, the same shift citing 908 with no verbatim path.
OPERATOR 11-12 ZH, decisions 908 and 909: papa, the same shift citing two numbers, verbatim specs/decisions/verbatim-decision-908-operator-11-12-ZH.txt and specs/decisions/verbatim-decision-909-operator-11-12-ZH.txt."
rec --id 903 --status "done" --date 2026-11-12 --line 'hotel' --path "$(v 903)" >/dev/null
rec --id 907 --status "done" --date 2026-11-12 --line 'india' --path "$(v 905)" >/dev/null
rec --id 906 --status "done" --date 2026-11-11 --line 'kilo' --path "$(v 906)" >/dev/null
rec --id 908 --status "done" --date 2026-11-12 --line 'lima' --path specs/decisions/verbatim-decision-908-operator-11-12-ZH.txt >/dev/null
rec --id 909 --status "done" --date 2026-11-12 --line 'papa' --path specs/decisions/verbatim-decision-909-operator-11-12-ZH.txt >/dev/null
out="$(render "$cite")"
same "render: two full texts an index line matches, one unnumbered, keep both lines" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZE, decision 907: india same opening words')" "2"
same "render: a ruling whose own number precedes its parenthesis leaves once ledgered" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZD, decision 903:')" "0"
same "render: the ruling numbered 901 leaves once 901 is ledgered" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-11 ZA, decision 901:')" "0"
same "render: an unnumbered ruling that only cites ledgered 901 stays" "$(printf '%s\n' "$out" | grep -cxF 'OPERATOR 11-11 ZB, decision 901: replaces decision 901 with the golf rule …')" "1"
same "render: a ruling whose number follows a numberless parenthesis leaves once ledgered" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-11 ZF, decision 906:')" "0"
same "render: an OPERATOR line with no companion text that names its ledgered verbatim file leaves" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZH, decision 908: lima')" "0"
same "render: a CHIEF line naming that verbatim file stays" "$(printf '%s\n' "$out" | grep -c '^CHIEF ZH 11-12, decision 908:')" "1"
same "render: a same-shift OPERATOR line citing the number without its verbatim path stays" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZH, decision 908: oscar')" "1"
same "render: a same-shift OPERATOR line citing two ledgered numbers stays" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZH, decisions 908 and 909: papa')" "1"
same "render: an OPERATOR line of another shift naming that verbatim file stays" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZJ, decision 908:')" "1"
same "render: an index line whose full text is in no companion stays" "$(printf '%s\n' "$out" | grep -c '^OPERATOR 11-12 ZC, decision 902:')" "1"
same "render: with those rulings left, the read-all duty stays" "$(printf '%s\n' "$out" | grep '^Full original text' | grep -c 'READ ALL OF those files in your first turn')" "1"
same "record: superseding by a decision with no ledger row warns" "$(bash "$SUT" record --bucket "$B" --id 905 --status 'superseded-by 9999' --date 2026-11-10 --line 'delta' --path "$(v 905)" 2>&1 >/dev/null | grep -c 'decision 9999 has no ledger row yet')" "1"

# --- 40 rulings in force: the index stays under 12 KB and names every id
B40="$W/b40"; mkdir -p "$B40/specs/decisions"
w="$(printf 'word%.0s ' $(seq 1 40))"
printf '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next\n' > "$B40/specs/decisions/chief-direction-2026-11-11-p1.md"
for n in $(seq 1001 1040); do printf '\nOPERATOR 11-11 ZA (BINDING, decision %s): reading %s %s\n' "$n" "$n" "$w" >> "$B40/specs/decisions/chief-direction-2026-11-11-p1.md"; done
blk40="$ptr"$'\n'
for n in $(seq 1001 1040); do
    printf 'x\n' > "$B40/specs/decisions/verbatim-decision-$n-2026-11-11.txt"
    bash "$SUT" record --bucket "$B40" --id "$n" --status in-force --date 2026-11-11 --line "ruling $n $w" --path "specs/decisions/verbatim-decision-$n-2026-11-11.txt" >/dev/null
    blk40="$blk40"$'\n'"OPERATOR 11-11 ZA, decision $n: reading $n $w"
done
out40="$(render "$blk40" "$B40")"
same "render: 40 rulings in force fit under 12,000 bytes" "$([ "$(printf '%s' "$out40" | wc -c)" -lt 12000 ] && echo under || echo over)" "under"
named=0; for n in $(seq 1001 1040); do grep -q "^$n 2026-11-11 ruling $n " <<< "$out40" && named=$((named + 1)); done
same "render: every one of the 40 ids is indexed" "$named" "40"
same "render: with every ruling indexed the read-all duty is gone" "$(printf '%s\n' "$out40" | grep '^Full original text' | grep -c 'READ ALL')" "0"

G="$W/grouped"; GD="$G/specs/decisions"; mkdir -p "$GD"
zulus() { printf ' zulu%.0s' $(seq 1 "$1"); }
L950="x$(zulus 28)"; L959="yy$(zulus 28)"; L955="ab$(zulus 40)"
L953='exactly at the cap, a whole line of ninety-six bytes qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
grec() {
    printf 'OPERATOR words of ruling %s.\n' "$1" > "$GD/$5"
    bash "$SUT" record --bucket "$G" --id "$1" --status "$2" --date "$3" --line "$4" --path "specs/decisions/$5" >/dev/null 2>&1
}
grec 950 in-force 2026-11-12 "$L950" verbatim-decision-950-operator-11-12-ZK.txt
grec 951 in-force 2026-11-12 'a ruling of 21 bytes.' verbatim-decision-951-operator-11-12-ZK.txt
grec 952 in-force 2026-11-12 'copied ruling under a head marked copied' verbatim-decision-952-operator-11-12-ZM-copied.txt
grec 953 in-force 2026-11-11 "$L953" verbatim-decision-953-operator-11-11-ZA.txt
grec 959 in-force 2026-11-11 "$L959" verbatim-decision-959-operator-11-11-ZA.txt
grec 954 in-force 2025-12-30 'another year ruling' verbatim-decision-954-operator-12-30-QQ.txt
grec 955 in-force 2026-11-10 "$L955" verbatim-decision-958-operator-11-10-ZB.txt
grec 956 'superseded-by 950' 2026-11-12 'superseded ruling' verbatim-decision-956-operator-11-12-ZK.txt
grec 957 "done" 2026-11-11 'done ruling' verbatim-decision-957-operator-11-11-ZA.txt
printf '%s\n\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' \
    'OPERATOR 11-11 ZA (BINDING, decision 957): done ruling reading, the full text.' \
    'OPERATOR 11-09 WG (BINDING): echo, an unledgered ruling, the full text.' > "$GD/chief-direction-2026-11-12-p1.md"
gptr='Full original text of every ruling below, byte for byte, is in 1 file under the bucket (specs/decisions/chief-direction-2026-11-12-p1.md). READ ALL OF THEM in your first turn.'
gblk="$gptr

OPERATOR 11-11 ZA, decision 957: done ruling reading …
OPERATOR 11-09 WG: echo, an unledgered ruling …
Chain order: one context line."
para() { sed -n '/^Rulings in force (/,/^$/p' | sed '/^$/d'; }
gwant="Rulings in force (7; left out: 1 done, 1 superseded; year 2026 unless a head shows one):
11-12 ZM copied:
952 copied ruling under a head marked copied
11-12 ZK:
951 a ruling of 21 bytes.
950 x$(zulus 19)
11-11 ZA:
959 yy$(zulus 18)
953 $L953
2025-12-30 QQ:
954 another year ruling
Other verbatim paths:
955 2026-11-10 ab$(zulus 10) (verbatim 958-operator-11-10-ZB)"
gout="$(CHIEF_DIRECTION_BUDGET_BYTES=12000 render "$gblk" "$G")"; rc=$?
same "render: the grouped fixture exits 0" "$rc" "0"
same "render: the fixture's in-force rulings are these exact lines under these exact heads" "$(printf '%s\n' "$gout" | para)" "$gwant"
same "render: a -copied file sits under a head marked copied" "$(printf '%s\n' "$gout" | grep -A1 -xF '11-12 ZM copied:' | tail -n 1)" "952 copied ruling under a head marked copied"
same "render: a file of another shape is a row under Other verbatim paths with its short id" "$(printf '%s\n' "$gout" | grep -A1 -xF 'Other verbatim paths:' | tail -n 1)" "955 2026-11-10 ab$(zulus 10) (verbatim 958-operator-11-10-ZB)"
same "render: a ruling of another year has a full-date head" "$(printf '%s\n' "$gout" | grep -A1 -xF '2025-12-30 QQ:' | tail -n 1)" "954 another year ruling"
same "render: the superseded and the done ruling are no row; the head reads left out: 1 done, 1 superseded" \
    "$(printf '%s\n' "$gout" | grep -cE '^95[67] ')/$(printf '%s\n' "$gout" | grep -c '^Rulings in force (7; left out: 1 done, 1 superseded;')" "0/1"
same "render: a ledger line shorter than the cap is printed whole with no ellipsis" "$(printf '%s\n' "$gout" | grep -cxF '951 a ruling of 21 bytes.')" "1"
same "render: at budget 12000 the cap is 96 and a 96-byte ledger line is printed whole" "$(printf '%s\n' "$gout" | grep -cxF "953 $L953")" "1"
same "render: a cut whose byte at the cap is a space keeps its last whole word" "$(printf '%s\n' "$gout" | grep -cxF "950 x$(zulus 19)")" "1"
same "render: a cut inside a word backs off to the last space" "$(printf '%s\n' "$gout" | grep -cxF "959 yy$(zulus 18)")" "1"
same "render: every reading is cut at the same cap with no ellipsis" "$(printf '%s\n' "$gout" | para | grep -c '…')/$(printf '%s\n' "$gout" | para | LC_ALL=C awk '/^9[0-9][0-9] / && length($0) - 4 > 96' | wc -l | tr -d ' ')" "0/0"
same "render: no index line is over 100 bytes, an other-shape row with a 200-byte line included" "$(printf '%s\n' "$gout" | para | LC_ALL=C awk 'length($0) > 100' | wc -l | tr -d ' ')" "0"
same "render: the pointer says a reading is the start of its ledger line and names find" \
    "$(printf '%s\n' "$gout" | grep '^Full original text' | grep -c 'start of its ledger line')/$(printf '%s\n' "$gout" | grep '^Full original text' | grep -c 'rulings-in-force.sh find --bucket')" "1/1"
same "render: a second render of the grouped output changes nothing" "$(CHIEF_DIRECTION_BUDGET_BYTES=12000 render "$gout" "$G")" "$gout"
same "find: a word lists every ruling whose ledger line holds it, newest id first" "$(bash "$SUT" find --bucket "$G" zulu | cut -d ' ' -f 1 | tr '\n' ' ')" "959 955 950 "
same "find: an id prints its whole ledger line, status and verbatim path" "$(bash "$SUT" find --bucket "$G" 951)" "951 2026-11-12 in-force a ruling of 21 bytes. (verbatim specs/decisions/verbatim-decision-951-operator-11-12-ZK.txt)"

a9="$(CHIEF_DIRECTION_BUDGET_BYTES=1500 render "$gptr

Short context." "$G" 2>/dev/null | para)"
b9="$(CHIEF_DIRECTION_BUDGET_BYTES=1500 render "$gptr

Long context line one, written to move the bytes outside the index by about eighty.
Long context line two, written to move the bytes outside the index by about eighty.
Long context line three, written to move the bytes outside the index by about eighty." "$G" 2>/dev/null | para)"
same "render: two blocks with different lines after the index give the same index paragraph" "$([ -n "$a9" ] && [ "$a9" = "$b9" ] && echo same || echo differs)" "same"

ear="$gptr

Rulings in force (3; left out: 0 done, 0 superseded; year 2026 unless a head shows one):
11-12 ZK:
951 a ruling of
OPERATOR 11-09 WG: echo, an unledgered ruling typed inside the index …
950 x zulu zulu
777 a row whose id the ledger lacks
950 is the count of a context line typed in the index
11-11 ZA:
953 exactly at the cap, a…

Chain order: one context line."
rout="$(render "$ear" "$G")"
same "render: an unledgered OPERATOR line placed inside an earlier grouped index paragraph survives the re-render" \
    "$(printf '%s\n' "$rout" | para | grep -c '^OPERATOR 11-09 WG')/$(printf '%s\n' "$rout" | grep -cxF 'OPERATOR 11-09 WG: echo, an unledgered ruling typed inside the index …')" "0/1"
same "render: the earlier grouped rows after that OPERATOR line are dropped too, none left after the new index" \
    "$(printf '%s\n' "$rout" | grep -cxF '953 exactly at the cap, a…')/$(printf '%s\n' "$rout" | grep -cxF '951 a ruling of')" "0/0"
same "render: an earlier row is dropped only when its reading is a prefix of a ledger line; a context line starting with that id stays" \
    "$(printf '%s\n' "$rout" | grep '^950 ' | tr '\n' '|')" "950 x$(zulus 19)|950 is the count of a context line typed in the index|"
same "render: an earlier grouped row whose id the ledger lacks is kept with its head" "$(printf '%s\n' "$rout" | grep -cxF '11-12 ZK 777 a row whose id the ledger lacks')" "1"
same "render: a second render of the re-rendered block changes nothing" "$(render "$rout" "$G")" "$rout"

runs="$gptr

OPERATOR 11-11 ZA, decision 957: done ruling reading …



Context A.


Context B."
same "render: blank runs after the index collapse to one, and output minus index equals input minus index and dropped rulings" \
    "$(render "$runs" "$G" | sed '1,/^Rulings in force (/d' | sed '1,/^$/d')" "Context A.

Context B."

fault() { out="$(printf '%s\n' "$2" | RULINGS_IN_FORCE_FAULT="$1" bash "$SUT" render --bucket "$G" 2>"$W/fault.err")"; printf '%s/%s' "$?" "$out"; }
same "render: RULINGS_IN_FORCE_FAULT=drop-row:951 exits 4 and prints nothing" "$(fault drop-row:951 "$gblk")" "4/"
same "render: RULINGS_IN_FORCE_FAULT=lose-line:OPERATOR 11-09 WG exits 4, prints nothing and names it LOST" "$(fault 'lose-line:OPERATOR 11-09 WG' "$gblk")/$(grep -c '^LOST OPERATOR 11-09 WG' "$W/fault.err")" "4//1"
same "render: a lose-line fault on a context line exits 4, prints nothing and names it CHANGED" "$(fault 'lose-line:Chain order' "$gblk")/$(grep -c '^CHANGED [0-9]' "$W/fault.err")" "4//1"
same "render: a fault that matches no line still exits 4 and prints nothing" "$(fault 'lose-line:no line starts like this' "$gblk")" "4/"

cp -R "$G" "$W/spacepath"
printf 'OPERATOR words of ruling 960.\n' > "$W/spacepath/specs/decisions/verbatim-decision-960 (x).txt"
bash "$SUT" record --bucket "$W/spacepath" --id 960 --status in-force --date 2026-11-10 --line 'a ruling whose verbatim path holds a space' --path 'specs/decisions/verbatim-decision-960 (x).txt' >/dev/null 2>&1
same "render: with no fault set, an Other row its own grammar rejects fails the self-check: exit 4, nothing printed, GRAMMAR on stderr" \
    "$(out="$(printf '%s\n' "$gblk" | bash "$SUT" render --bucket "$W/spacepath" 2>"$W/space.err")"; printf '%s/%s' "$?" "$out")/$(grep -c '^GRAMMAR [0-9]' "$W/space.err")" "4//1"

chk() { printf '%s\n' "$1" | bash "$SUT" check --bucket "${2:-$G}" "${@:3}"; }
same "check: a fresh render prints check: ok and exits 0" "$(chk "$gout" | grep -c '^check: ok in-force=7 named=7 ')/$(chk "$gout" >/dev/null; echo $?)" "1/0"
same "check: a 21-byte whole reading and a cut reading both pass the prefix test, with the pointer present" \
    "$(chk "$gout" | grep -c '^READING ')/$(printf '%s\n' "$gout" | grep -cxF -e '951 a ruling of 21 bytes.' -e "950 x$(zulus 19)")/$(printf '%s\n' "$gout" | grep '^Full original text' | grep -c 'start of its ledger line')" "0/2/1"
same "check: a row deleted prints MISSING <id>, exit 1" "$(chk "$(printf '%s\n' "$gout" | sed '/^951 /d')" | grep -c '^MISSING 951$')/$(chk "$(printf '%s\n' "$gout" | sed '/^951 /d')" >/dev/null; echo $?)" "1/1"
same "check: a done id added prints EXTRA <id>, exit 1" "$(chk "$(printf '%s\n' "$gout" | awk '{ print } $0 == "11-11 ZA:" { print "957 done ruling" }')" | grep -c '^EXTRA 957$')" "1"
same "check: a second index paragraph further down is read too: its repeated row prints TWICE <id>, exit 1" \
    "$(chk "$gout

$(printf '%s\n' "$gout" | para | sed -n '1p;/^11-12 ZK:$/p;/^951 /p')" | grep -c '^TWICE 951$')" "1"
same "check: a row's derived path differs from the ledger: PATH <id>" "$(chk "$(printf '%s\n' "$gout" | sed 's/^11-12 ZK:$/11-12 ZJ:/')" | grep -cE '^PATH 95[01] ')" "2"
same "check: a reading that is not a ledger prefix: READING <id>" "$(chk "$(printf '%s\n' "$gout" | sed 's/^951 a ruling of 21 bytes[.]$/951 a ruling of 21 bytes!/')" | grep -c '^READING 951$')" "1"
cp -R "$G" "$W/nofile"; rm -f "$W/nofile/specs/decisions/verbatim-decision-953-operator-11-11-ZA.txt"
same "check: a ledger path removed from disk: NOFILE <id>" "$(chk "$gout" "$W/nofile" | grep -c '^NOFILE 953 specs/decisions/verbatim-decision-953-operator-11-11-ZA.txt$')" "1"
printf '%s\n' "$gblk" > "$W/before.txt"
same "check --before: an unledgered OPERATOR line removed: LOST" "$(chk "$(printf '%s\n' "$gout" | grep -v '^OPERATOR 11-09 WG')" "$G" --before "$W/before.txt" | grep -c '^LOST OPERATOR 11-09 WG: echo')" "1"
printf '%s\n' "$gptr" '' 'OPERATOR 11-09 WG: echo, an unledgered ruling …' 'continuation line under the WG ruling' > "$W/before-unit.txt"
same "check --before: a continuation line of an unledgered ruling removed: LOST" \
    "$(chk "$(render "$(cat "$W/before-unit.txt")" "$G" | grep -v '^continuation line')" "$G" --before "$W/before-unit.txt" | grep -c '^LOST continuation line under the WG ruling')" "1"
same "check: a leading ## Current direction line is accepted" "$(chk "## Current direction
$gout" | grep -c '^check: ok ')" "1"

H="$W/h400"; mkdir -p "$H/specs/decisions"
python3 -I -c '
import json, os, sys
d = os.path.join(sys.argv[1], "specs", "decisions")
with open(os.path.join(d, "rulings-in-force.jsonl"), "w") as f:
    for k in range(400):
        n, day, sh = 1001 + k, 1 + k // 25, "A" + "ABCDE"[k // 5 % 5]
        p = "specs/decisions/verbatim-decision-%d-operator-11-%02d-%s.txt" % (n, day, sh)
        open(os.path.join(sys.argv[1], p), "w").write("x\n")
        f.write(json.dumps({"id": n, "date": "2026-11-%02d" % day, "line": "ruling %d %s" % (n, "word " * 20), "status": "in-force", "path": p}) + "\n")
' "$H"
hblk="$gptr

Context."
h12="$(CHIEF_DIRECTION_BUDGET_BYTES=12000 render "$hblk" "$H" 2>/dev/null)"
same "render: 400 in-force rulings over 80 shifts stay under 12,000 bytes, every id with a reading" \
    "$([ "$(printf '%s' "$h12" | wc -c)" -lt 12000 ] && echo under || echo over)/$(printf '%s\n' "$h12" | grep -cE '^1[0-9]{3} ruling 1[0-9]{3} \S')" "under/400"
h2="$(CHIEF_DIRECTION_BUDGET_BYTES=2000 render "$hblk" "$H" 2>"$W/h2.err")"
same "render: with a 2,000-byte budget all 400 ids keep a 16-byte reading and stderr says over budget" \
    "$(printf '%s\n' "$h2" | LC_ALL=C awk '/^1[0-9][0-9][0-9] / && length($0) - 5 >= 16' | wc -l | tr -d ' ')/$(grep -c 'over its 2000-byte budget' "$W/h2.err")" "400/1"

T="$HERE/../../../docs/handover/chief-template.md"
az="$(awk '/^1\. \*\*One batch/ { f = 1 } /^   Steps 2/ { f = 0 } f' "$T" | tr '\n' ' ' | tr -s ' ')"
cz="$(awk '$0 == "## Compact instructions" { f = 1; next } f && /^## / { exit } f' "$T" | tr '\n' ' ' | tr -s ' ')"
# shellcheck disable=SC2016
same "template: the first batch reads the companions only while a line sits outside the index" "$(grep -c 'line sits outside its `Rulings in force` index' <<< "$az")" "1"
# shellcheck disable=SC2016
same "template: the first batch reads an indexed ruling's verbatim file before acting on it" "$(grep -c 'An indexed ruling: `Read` its verbatim file before acting on it' <<< "$az")" "1"
# shellcheck disable=SC2016
same "template: compaction recovery reads the companions only while a line sits outside the index" "$(grep -c 'line sits outside the `Rulings in force` index, each direction companion file' <<< "$cz")" "1"

R="$W/retire"; RD="$R/specs/decisions"; mkdir -p "$RD"
kk=HIMMEL
for n in 971 972 973 974 975 976 977 978 980 981 982 984 985 986 987 988 989 990 992 994; do printf 'OPERATOR words of ruling %s.\n' "$n" > "$RD/verbatim-decision-$n-operator-11-12-ZK.txt"; done
printf 'OPERATOR words of ruling 971 on %s-9001.\n' "$kk" > "$RD/verbatim-decision-971-operator-11-12-ZK.txt"
printf 'OPERATOR words of ruling 978 on %s-9001 and %s-9002.\n' "$kk" "$kk" > "$RD/verbatim-decision-978-operator-11-12-ZK.txt"
rr() { bash "$SUT" record --bucket "$R" --id "$1" --status "${2:-in-force}" --date 2026-11-12 --line "$3" --path "specs/decisions/verbatim-decision-$1-operator-11-12-ZK.txt" "${@:4}" >/dev/null 2>&1; }
rr 971 in-force 'only key HIMMEL-9001 is closed' --kind disposition --tickets "${kk}-9001"
rr 972 in-force 'key HIMMEL-9002 is still open'
rr 973 in-force 'keys HIMMEL-9001 and HIMMEL-9002, one still open'
rr 974 in-force 'a ruling that names no ticket'
rr 975 in-force 'the golf rule, later replaced'
rr 976 in-force 'the golf rule again, replaced by a later ruling'
rr 977 in-force 'the hotel rule replaces decision 975 and decision 976' --replaces 975
rr 978 in-force 'a placement on HIMMEL-9001 and HIMMEL-9002, one still open' --kind disposition --tickets "${kk}-9001,${kk}-9002"
rr 989 in-force 'a rule whose line names only closed HIMMEL-9001' --kind rule
rr 990 in-force 'an unclassified ruling whose line names only closed HIMMEL-9001'
rr 992 in-force 'the juliet rule never, in any case, replaces decision 972'
rr 994 in-force 'the kilo rule not only replaces decision 973 but adds a step'
rr 980 in-force 'first of three on HIMMEL-9100' --topic ninek
rr 981 in-force 'second of three on HIMMEL-9100' --topic ninek
rr 982 in-force 'third of three on HIMMEL-9100' --topic ninek
rr 984 in-force 'fnord one, no ticket key' --topic fnord
rr 985 in-force 'fnord two, no ticket key' --topic fnord
rr 986 in-force 'a lone ruling on HIMMEL-9200'
rr 987 in-force 'a second ruling on HIMMEL-9200, another scope'
rr 988 in-force 'the india rule never replaces decision 974'
printf '# closed tickets\nHIMMEL-9001\n' > "$RD/closed-keys.txt"
rptr='Full original text of every ruling below, byte for byte, is in 1 file under the bucket (specs/decisions/chief-direction-2026-11-11-p1.md). READ ALL OF THEM in your first turn.'
rblk="$rptr

Chain order: one context line."
sums() { (cd "$RD" && cat verbatim-decision-*.txt | cksum); }
sum0="$(sums)"
rout="$(render "$rblk" "$R")"; rc=$?
same "retire: render exits 0" "$rc" "0"
same "retire: a disposition whose tickets are all closed leaves the index" "$(printf '%s\n' "$rout" | grep -c '^971 ')" "0"
same "retire: a disposition with one ticket still open stays" "$(printf '%s\n' "$rout" | grep -c '^978 ')" "1"
same "retire: a rule row and an unclassified row whose lines name only a closed key stay" "$(printf '%s\n' "$rout" | grep -cE '^(989|990) ')" "2"
same "retire: a ruling on a key still open stays" "$(printf '%s\n' "$rout" | grep -c '^972 ')" "1"
same "retire: a ruling naming a closed and an open key stays" "$(printf '%s\n' "$rout" | grep -c '^973 ')" "1"
same "retire: a ruling with no ticket key stays" "$(printf '%s\n' "$rout" | grep -c '^974 ')" "1"
same "retire: a ruling a later ruling lists in its replaces field leaves the index" "$(printf '%s\n' "$rout" | grep -c '^975 ')/$(bash "$SUT" find --bucket "$R" 975 | grep '^975 ' | cut -d ' ' -f 1-4)" "0/975 2026-11-12 superseded-by 977"
same "retire: a replaces decision N line with no replaces field for N leaves N in force" "$(printf '%s\n' "$rout" | grep -c '^976 ')" "1"
same "retire: the superseding ruling stays" "$(printf '%s\n' "$rout" | grep -c '^977 ')" "1"
same "retire: the head counts the retired rulings as left out (1 done, 1 superseded)" "$(printf '%s\n' "$rout" | grep -c '^Rulings in force (18; left out: 1 done, 1 superseded;')" "1"
same "report: a replaces phrase only nominates, as a clause: never, in any case, nominates nothing; not only nominates" \
    "$(bash "$SUT" report --bucket "$R" | grep -E '^NOMINATE |^report: ')" "NOMINATE 973 by 994
NOMINATE 976 by 977
report: 2 problems"
same "retire: the never, in any case and the not only rulings retire nothing" "$(printf '%s\n' "$rout" | grep -cE '^(972|973|992|994) ')" "4"
same "retire: find shows the retired ruling as done" "$(bash "$SUT" find --bucket "$R" 971 | cut -d ' ' -f 1-3)" "971 2026-11-12 done"
same "retire: a bucket with no closed-keys file retires nothing by key" "$(mkdir -p "$W/noclosed" && cp -R "$R/specs" "$W/noclosed/" && rm "$W/noclosed/specs/decisions/closed-keys.txt" && render "$rblk" "$W/noclosed" | grep -c '^971 ')" "1"
same "retire: a negated supersede phrase retires nothing" "$(printf '%s\n' "$rout" | grep -c '^974 ')/$(printf '%s\n' "$rout" | grep -c '^988 ')" "1/1"
same "fold: three rulings on one explicit topic are one standing-rule line with all source ids, newest first" \
    "$(printf '%s\n' "$rout" | grep -cxF "ninek: third of three on ${kk}-9100 (rulings 982, 981, 980)")" "1"
same "fold: the folded ids have no row of their own" "$(printf '%s\n' "$rout" | grep -cE '^(980|981|982) ')" "0"
same "fold: an explicit topic folds rulings that name no key" "$(printf '%s\n' "$rout" | grep -cxF 'fnord: fnord two, no ticket key (rulings 985, 984)')" "1"
same "fold: two rulings of different scope on one ticket key stay apart, each with its own reading" "$(printf '%s\n' "$rout" | grep -cE '^(986 a lone ruling on|987 a second ruling on) ')" "2"
same "fold: the standing rules come under their own head, before the dated heads" \
    "$(printf '%s\n' "$rout" | para | sed -n '2p')" "Standing rules:"
same "fold: a second render of its own output changes nothing" "$(render "$rout" "$R")" "$rout"
same "fold: check passes on the render with every live ruling named" "$(chk "$rout" "$R" | tail -n 1 | cut -d ' ' -f 1-4)" "check: ok in-force=18 named=18"
same "fold: check reports a folded id missing from its line" "$(chk "$(printf '%s\n' "$rout" | sed 's/ (rulings 982, 981, 980)/ (rulings 982, 981)/')" "$R" | grep -c '^MISSING 980$')" "1"
same "fold: check reports an id folded under the wrong topic" "$(chk "$(printf '%s\n' "$rout" | sed 's/ (rulings 985, 984)/ (rulings 985, 984, 986)/')" "$R" | grep -c '^TOPIC 986 ')" "1"
same "retire and fold: no verbatim file is changed or removed" "$(sums)" "$sum0"
same "retire and fold: the ledger is not rewritten" "$(wc -l < "$RD/rulings-in-force.jsonl" | tr -d ' ')" "20"
rrc() { bash "$SUT" record --bucket "$R" --id "$1" --status in-force "${@:2}" >/dev/null 2>&1; echo $?; }
same "record: --replaces with its own id, a later id, a word or two numbers with no comma is refused" "$(rrc 977 --replaces 977)/$(rrc 977 --replaces 980)/$(rrc 977 --replaces x)/$(rrc 977 --replaces '97 5')/$(wc -l < "$RD/rulings-in-force.jsonl" | tr -d ' ')" "1/1/1/1/20"
same "record: a later row inherits replaces" "$(rrc 977; tail -n 1 "$RD/rulings-in-force.jsonl" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["replaces"])')" "0
[975]"

CK="$W/closedkeys"; CKD="$CK/specs/decisions"; CM="$W/mirror"; mkdir -p "$CKD" "$CM"
printf 'Decision 61: both tickets %s-10780 and %s-11657.\n' "$kk" "$kk" > "$CKD/verbatim-decision-61-x.txt"
printf 'Decision 62: on %s-10780 only.\n' "$kk" > "$CKD/verbatim-decision-62-x.txt"
printf 'Decision 63: a rule on %s-11698.\n' "$kk" > "$CKD/verbatim-decision-63-x.txt"
ckr() { bash "$SUT" record --bucket "$CK" --id "$1" --status in-force --date 2026-11-27 --line "$2" --path "specs/decisions/verbatim-decision-$1-x.txt" "${@:3}" >/dev/null 2>&1; }
ckr 61 'a placement on two tickets' --kind disposition --tickets "${kk}-10780,${kk}-11657"
ckr 62 'a placement on one ticket' --kind disposition --tickets "${kk}-10780"
ckr 63 "a rule on ${kk}-11698" --kind rule
cat > "$CM/${kk}-10780.md" <<EOF
---
key: "${kk}-10780"
type: "Task"
status: "Done"
statusCategory: "Done"
priority: "Medium"
labels: ["operator-directed","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-23T03:02:01.977+0100"
updated: "2026-11-28T16:43:03.243+0100"
resolution: "Done"
resolved: "2026-11-28T16:43:02.562+0100"
sector: "Knowledge & steering"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to ${kk}-11100","relates to ${kk}-11657"]
---
EOF
cat > "$CM/${kk}-11657.md" <<EOF
---
key: "${kk}-11657"
type: "Task"
status: "In Progress"
statusCategory: "In Progress"
priority: "Highest"
labels: ["core","operator-directed","phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-28T05:29:01.783+0100"
updated: "2026-11-28T17:01:37.065+0100"
resolution: null
resolved: null
sector: "Knowledge & steering"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to ${kk}-10780","relates to ${kk}-11696","relates to ${kk}-11697","relates to ${kk}-11698","relates to ${kk}-11300","relates to ${kk}-9704"]
---
EOF
cp "$CM/${kk}-10780.md" "$CM/${kk}-11698.md"
same "closed-keys: writes the Done keys of the tickets dispositions bind, from the mirror" \
    "$(bash "$SUT" closed-keys --bucket "$CK" --mirror "$CM" 2>&1; echo "rc=$?"; grep -v '^#' "$CKD/closed-keys.txt")" "closed-keys: 1 of 2 disposition keys Done, written to specs/decisions/closed-keys.txt
rc=0
${kk}-10780"
same "closed-keys: the disposition whose tickets are all Done is done; the one with an open ticket and the rule stay" \
    "$(bash "$SUT" find --bucket "$CK" placement | cut -d ' ' -f 1,3 | tr '\n' ' ')/$(bash "$SUT" find --bucket "$CK" 63 | cut -d ' ' -f 3)" "62 done 61 in-force /in-force"
ck0="$(cksum < "$CKD/closed-keys.txt")"
same "closed-keys: with no mirror the file is left as it was, with a warning, exit 0" \
    "$(bash "$SUT" closed-keys --bucket "$CK" --mirror "$W/no-mirror" >/dev/null 2>"$W/ck.err"; echo "rc=$?")/$(grep -c 'warning: no Jira mirror' "$W/ck.err")/$(cksum < "$CKD/closed-keys.txt")" "rc=0/1/$ck0"
NM="$W/nominate"; NMD="$NM/specs/decisions"; TM="$W/mirror-cut"; mkdir -p "$NMD" "$TM"
for n in 1 2 3 4; do printf 'Decision %s on %s-10780.\n' "$n" "$kk" > "$NMD/verbatim-decision-$n-x.txt"; done
for n in 1 2 3; do bash "$SUT" record --bucket "$NM" --id "$n" --status in-force --date 2026-11-27 --line "rule $n" --path "specs/decisions/verbatim-decision-$n-x.txt" >/dev/null 2>&1; done
bash "$SUT" record --bucket "$NM" --id 4 --status in-force --date 2026-11-27 --line 'this rule replaces decisions 1, 2, and 3' --path specs/decisions/verbatim-decision-4-x.txt --kind disposition --tickets "${kk}-10780" >/dev/null 2>&1
same "report: a list with a serial comma nominates every number in it" "$(bash "$SUT" report --bucket "$NM" | grep '^NOMINATE' | tr '\n' ' ')" "NOMINATE 1 by 4 NOMINATE 2 by 4 NOMINATE 3 by 4 "
sed '$d' "$CM/${kk}-10780.md" > "$TM/${kk}-10780.md"
same "closed-keys: a mirror file whose front matter never closes is not Done" "$(bash "$SUT" closed-keys --bucket "$NM" --mirror "$TM" 2>&1)" "closed-keys: 0 of 1 disposition keys Done, written to specs/decisions/closed-keys.txt"

V="$W/window"; VD="$V/specs/decisions"; mkdir -p "$VD"
for n in 991 992 993 994 995 996 997; do printf 'OPERATOR words of ruling %s.\n' "$n" > "$VD/verbatim-decision-$n-x.txt"; done
vr() { bash "$SUT" record --bucket "$V" --id "$1" --status in-force --date "$2" --line "$3" --path "specs/decisions/verbatim-decision-$1-x.txt" "${@:4}" >/dev/null 2>&1; }
vr 991 2026-11-24 'recent ruling on open HIMMEL-9300'
vr 992 2026-11-18 'ruling on the first day of the window'
vr 993 2026-11-10 'older ruling with no topic'
vr 994 2026-11-05 'older ruling one on a topic' --topic wintopic
vr 995 2026-11-05 'older ruling two on a topic' --topic wintopic
printf 'OPERATOR words of ruling 996 on %s-9001.\n' "$kk" > "$VD/verbatim-decision-996-x.txt"
vr 996 2026-11-24 'recent ruling whose only key HIMMEL-9001 is closed' --kind disposition --tickets "${kk}-9001"
vr 997 2026-11-17 'ruling one day before the window'
printf 'HIMMEL-9001\n' > "$VD/closed-keys.txt"
wrender() { printf '%s\n' "$1" | RULINGS_IN_FORCE_TODAY=2026-11-25 bash "$SUT" render --bucket "$V" "${@:2}"; }
wchk() { printf '%s\n' "$1" | RULINGS_IN_FORCE_TODAY=2026-11-25 bash "$SUT" check --bucket "$V" "${@:2}"; }
wptr='Full original text of every ruling below, byte for byte, is in 0 files under the bucket ().'
wout="$(wrender "$wptr" --recent 7)"; rc=$?
same "window: render --recent 7 exits 0" "$rc" "0"
same "window: a ruling of the last 7 days stays" "$(printf '%s\n' "$wout" | grep -c '^991 ')" "1"
same "window: a ruling on the first day of the window stays" "$(printf '%s\n' "$wout" | grep -c '^992 ')" "1"
same "window: an older unfolded ruling is cut" "$(printf '%s\n' "$wout" | grep -cE '^(993|997) ')" "0"
same "window: older rulings folded under a topic stay as one standing-rule line" "$(printf '%s\n' "$wout" | grep -cxF 'wintopic: older ruling two on a topic (rulings 995, 994)')" "1"
same "window: a ruling whose only key is Done leaves the block" "$(printf '%s\n' "$wout" | grep -c '^996 ')" "0"
same "window: the head counts the cut rulings and the window" "$(printf '%s\n' "$wout" | grep -c '^Rulings in force (6; left out: 1 done, 0 superseded, 2 older than 7 days; year 2026 unless a head shows one):$')" "1"
same "window: the pointer says where the cut rulings are" "$(printf '%s\n' "$wout" | grep '^Full original text' | grep -c 'older than 7 days that no Standing rules line folds')" "1"
same "window: without --recent every ruling in force is listed" "$(wrender "$wptr" | grep -cE '^(991|992|993|997) ')" "4"
same "window: a second render of its own output changes nothing" "$(wrender "$wout" --recent 7)" "$wout"
same "window: check passes on the render" "$(wchk "$wout" | tail -n 1 | cut -d ' ' -f 1-4)" "check: ok in-force=6 named=6"
same "window: check reports a recent ruling missing" "$(wchk "$(printf '%s\n' "$wout" | sed '/^991 /d')" | grep -c '^MISSING 991$')" "1"
same "window: one Older in force line names every cut ruling by id and first word" "$(printf '%s\n' "$wout" | grep -cxF 'Older in force: 997 ruling, 993 older')" "1"
same "window: check reports an in-force ruling that is not in the window, a fold or the Older line" "$(wchk "$(printf '%s\n' "$wout" | sed '/^Older in force: /d')" | grep -cE '^MISSING 99[37]$')" "2"
same "window: check reports one ruling dropped from the Older line" "$(wchk "$(printf '%s\n' "$wout" | sed 's/^Older in force: 997 ruling, 993 older$/Older in force: 997 ruling/')" | grep -c '^MISSING 993$')" "1"
same "window: check does not trust the window size its own head line states" "$(wchk "$(printf '%s\n' "$wout" | sed -e '/^Older in force: /d' -e 's/, 2 older than 7 days/, 2 older than 1 days/')" | grep -cE '^MISSING 99[37]$')" "2"
same "window: check --recent reports a ruling of the window sitting on the Older line" "$(wchk "$(printf '%s\n' "$wout" | sed -e '/^991 /d' -e 's/^Older in force: 997 ruling, 993 older$/Older in force: 997 ruling, 993 older, 991 recent/')" --recent 7 | grep -c '^RECENT 991$')" "1"
same "window: check reports an Older line reading that is not the ruling's first word" "$(wchk "$(printf '%s\n' "$wout" | sed 's/997 ruling/997 wrong/')" | grep -c '^READING 997$')" "1"
same "window: check reports a folded ruling moved onto the Older line" "$(wchk "$(printf '%s\n' "$wout" | sed -e '/^wintopic: /d' -e 's/^Older in force: 997 ruling, 993 older$/Older in force: 997 ruling, 995 older, 994 older, 993 older/' -e 's/, 2 older than 7 days/, 4 older than 7 days/')" | grep -cE '^FOLDED 99[45]$')" "2"
unset RULINGS_IN_FORCE_TODAY
U="$W/utc"; UD="$U/specs/decisions"; mkdir -p "$UD"
printf 'OPERATOR words of ruling 981.\n' > "$UD/verbatim-decision-981-x.txt"
printf 'OPERATOR words of ruling 982.\n' > "$UD/verbatim-decision-982-x.txt"
utc7="$(python3 -I -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).date() - datetime.timedelta(days=7))')"
utc8="$(python3 -I -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).date() - datetime.timedelta(days=8))')"
bash "$SUT" record --bucket "$U" --id 981 --status in-force --date "$utc7" --line 'edge ruling seven days back' --path specs/decisions/verbatim-decision-981-x.txt >/dev/null 2>&1
bash "$SUT" record --bucket "$U" --id 982 --status in-force --date "$utc8" --line 'edge ruling eight days back' --path specs/decisions/verbatim-decision-982-x.txt >/dev/null 2>&1
for z in Pacific/Kiritimati Pacific/Pago_Pago; do
    same "window: the cutoff is a UTC date, whatever the zone ($z): the ruling 7 days back is listed, 8 days back is cut" "$(printf '%s\n' "$wptr" | TZ="$z" bash "$SUT" render --bucket "$U" --recent 7 | grep -E '^98[12] ' | cut -d ' ' -f 1 | tr '\n' ' ')" "981 "
done
same "window: check reports a wrong older count" "$(wchk "$(printf '%s\n' "$wout" | sed 's/, 2 older than 7 days/, 3 older than 7 days/')" | grep -c '^COUNT older 3 2$')" "1"
same "window: check reports a deleted old standing-rule line missing" "$(wchk "$(printf '%s\n' "$wout" | sed '/^wintopic: /d')" | grep -cE '^MISSING 99[45]$')" "2"
same "window: --recent 0 is refused with exit 2" "$(wrender "$wptr" --recent 0 >/dev/null 2>&1; echo $?)" "2"
same "window: --recent +7 is refused with exit 2" "$(wrender "$wptr" --recent +7 >/dev/null 2>&1; echo $?)" "2"
same "window: the ledger is not rewritten" "$(wc -l < "$VD/rulings-in-force.jsonl" | tr -d ' ')" "7"

N="$W/nextid"; ND="$N/specs/decisions"; mkdir -p "$ND" "$W/race"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1240-a.txt"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1245-a.txt"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1245-b.txt"
k=1
while [ "$k" -le 12 ]; do
    ( bash "$SUT" next-id --bucket "$N" > "$W/race/$k" 2>/dev/null ) &
    k=$((k + 1))
done
wait
same "next-id: 12 racing callers get 12 different ids, the next free ones after the highest file" \
    "$(cat "$W/race"/* | sort -n | tr '\n' ' ')" "$(seq 1246 1257 | tr '\n' ' ')"
same "next-id: each id is reserved with a placeholder row" "$(wc -l < "$ND/rulings-in-force.jsonl" | tr -d ' ')" "12"
same "next-id: the next call continues after the reservations" "$(bash "$SUT" next-id --bucket "$N" 2>/dev/null)" "1258"
mkdir -p "$W/nextid-empty"
same "next-id: a bucket with no ruling starts at 1" "$(bash "$SUT" next-id --bucket "$W/nextid-empty" 2>/dev/null)" "1"
nrec() { bash "$SUT" record --bucket "$N" "$@" 2>&1; echo "rc=$?"; }
out="$(nrec --id 1245 --status in-force --date 2026-11-23 --line 'ruling a' --path specs/decisions/verbatim-decision-1245-b.txt)"
same "record: an id whose verbatim file exists under another path is refused" "$(printf '%s\n' "$out" | tail -n 1)" "rc=1"
same "record: that refusal names both paths" "$(printf '%s\n' "$out" | grep -c 'verbatim-decision-1245-a.txt.*verbatim-decision-1245-b.txt\|verbatim-decision-1245-b.txt.*verbatim-decision-1245-a.txt')" "1"
out="$(nrec --id 1240 --status in-force --date 2026-11-23 --line 'ruling 1240' --path specs/decisions/verbatim-decision-1240-a.txt)"
same "record: an id with one file at its own path is accepted" "$(printf '%s\n' "$out" | tail -n 1)" "rc=0"
out="$(nrec --id 1240 --status "done" --date 2026-11-23 --line 'ruling 1240' --path specs/decisions/verbatim-decision-1240-a.txt)"
same "record: re-recording the same id and path stays accepted" "$(printf '%s\n' "$out" | tail -n 1)" "rc=0"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1240-b.txt"
out="$(nrec --id 1240 --status in-force --path specs/decisions/verbatim-decision-1240-b.txt)"
same "record: an id another row holds with a different path is refused" "$(printf '%s\n' "$out" | tail -n 1)" "rc=1"
same "record: that refusal names both paths" "$(printf '%s\n' "$out" | grep -c 'verbatim-decision-1240-a.txt.*verbatim-decision-1240-b.txt\|verbatim-decision-1240-b.txt.*verbatim-decision-1240-a.txt')" "1"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1246-operator-11-23-ZZ.txt"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-1246-operator-11-23-ZZ-copied.txt"
out="$(nrec --id 1246 --status in-force --date 2026-11-23 --line 'ruling 1246' --path specs/decisions/verbatim-decision-1246-operator-11-23-ZZ.txt)"
same "record: a reserved id is recorded with its real path, beside its -copied twin" "$(printf '%s\n' "$out" | tail -n 1)" "rc=0"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-0099-a.txt"
printf 'OPERATOR words.\n' > "$ND/verbatim-decision-99-b.txt"
out="$(nrec --id 99 --status in-force --date 2026-11-23 --line 'ruling 99' --path specs/decisions/verbatim-decision-99-b.txt)"
same "record: a file that spells the id with leading zeros is not that id" "$(printf '%s\n' "$out" | tail -n 1)" "rc=0"
same "report: the leading-zero name is a CLASH" "$(bash "$SUT" report --bucket "$N" | grep -cxF 'CLASH 99 specs/decisions/verbatim-decision-0099-a.txt specs/decisions/verbatim-decision-99-b.txt')" "1"
RS="$W/reserved"; RSD="$RS/specs/decisions"; mkdir -p "$RSD"
printf 'OPERATOR words.\n' > "$RSD/verbatim-decision-950-x.txt"
same "next-id: the fixture's real ruling 950 is recorded" "$(bash "$SUT" record --bucket "$RS" --id 950 --status in-force --date 2026-11-26 --line 'ruling 950' --path specs/decisions/verbatim-decision-950-x.txt >/dev/null 2>&1; echo $?)" "0"
rn="$(bash "$SUT" next-id --bucket "$RS" 2>/dev/null)"
printf 'OPERATOR words.\n' > "$RSD/verbatim-decision-$rn-x.txt"
printf '%s\n\n' '# Current direction, full text (part 1 of 1), byte for byte, written by chief.sh next' "OPERATOR 11-26 ZA (BINDING, decision $rn): unrecorded reading, the full text." > "$RSD/chief-direction-2026-11-26-p1.md"
rblk="Full original text of every ruling below, byte for byte, is in 1 file under the bucket (specs/decisions/chief-direction-2026-11-26-p1.md).

OPERATOR 11-26 ZA, decision $rn: unrecorded reading …"
printf '%s\n' "$rblk" > "$W/reserved-in.txt"
rout="$(printf '%s\n' "$rblk" | bash "$SUT" render --bucket "$RS" 2>/dev/null)"
same "next-id: render keeps the line of a reserved id nobody has recorded" "$(printf '%s\n' "$rout" | grep -cF "OPERATOR 11-26 ZA, decision $rn: unrecorded")" "1"
same "next-id: render does not count a reserved id as done" "$(printf '%s\n' "$rout" | grep -c 'left out: 0 done, 0 superseded')" "1"
same "next-id: check --before reports no lost line" "$(printf '%s\n' "$rout" | bash "$SUT" check --bucket "$RS" --before "$W/reserved-in.txt" 2>/dev/null | grep -c '^LOST ')" "0"
same "next-id: check --before exits 0 on that render" "$(printf '%s\n' "$rout" | bash "$SUT" check --bucket "$RS" --before "$W/reserved-in.txt" >/dev/null 2>&1; echo $?)" "0"
same "next-id: find does not list a reserved id" "$(bash "$SUT" find --bucket "$RS" "$rn" >/dev/null 2>&1; echo $?)" "1"
same "next-id: superseding by a reserved id warns that it has no ledger row" "$(bash "$SUT" record --bucket "$RS" --id 950 --status "superseded-by $rn" 2>&1 >/dev/null | grep -c 'has no ledger row yet')" "1"
same "next-id: that superseding is recorded" "$(bash "$SUT" find --bucket "$RS" 950 2>/dev/null | grep -c "superseded-by $rn")" "1"
for rv in '"false"' 1 1.0 null; do
    RB="$W/rsvbad"; rm -rf "$RB"; mkdir -p "$RB/specs/decisions"
    printf '{"id": 1, "date": "2026-11-26", "line": "x", "status": "done", "path": "specs/decisions/v.txt", "reserved": %s}\n' "$rv" > "$RB/specs/decisions/rulings-in-force.jsonl"
    same "next-id: a reserved marker of $rv is an unreadable row, exit 3" "$(bash "$SUT" find --bucket "$RB" x >/dev/null 2>&1; echo $?)" "3"
done

K="$W/lookups"; KD="$K/specs/decisions"; mkdir -p "$KD"
kr() { RULINGS_IN_FORCE_TODAY=2026-11-28 bash "$SUT" "$@"; }
ksum() { (cd "$KD" && for f in verbatim-decision-*.txt; do [ "$f" = "$1" ] || cksum "$f"; done); }
TH=verbatim-decision-1374-operator-11-26-tool-health.txt
DE=verbatim-decision-1374-operator-11-26-DE.txt
TICKETS="${kk}-11216,${kk}-11217,${kk}-11218,${kk}-11219,${kk}-11220,${kk}-11221,${kk}-8972,${kk}-9256,${kk}-8973,${kk}-9914,${kk}-9929"
printf '%s\n' 'STATUS: CONFIRMED first-hand. 2026-11-26 ~03:05Z the operator answered in the DE chief console.' '' \
    'Decision 1374 — operator, 2026-11-26, DE shift, on HIMMEL-11053 and HIMMEL-11054 (Luna and QMD MCP stage 1, Grokbot and Dots read access), fixVersion v1.1.4.' '' \
    'Operator, verbatim:' '"yes"' > "$KD/$DE"
kr record --bucket "$K" --id 1374 --status in-force --date 2026-11-26 --line 'HIMMEL-11053 and HIMMEL-11054 (Luna MCP read access) stay v1.1.4 and run in parallel with v1.1.3; chief GOs them' --path "specs/decisions/$DE" >/dev/null 2>&1
printf '%s\n' 'STATUS: CONFIRMED first-hand. 2026-11-26 the operator wrote in a T3 session (Tool health failure review), after being shown the tool-failure classes and their tickets.' '' \
    'Decision 1374 — operator, 2026-11-26, on the Tool health failure tickets: place them in v1.1.3 at High priority.' \
    "Keys: ${kk}-11216, ${kk}-11217, ${kk}-11218, ${kk}-11219, ${kk}-11220, ${kk}-11221 (filed this session) and ${kk}-8972, ${kk}-9256, ${kk}-8973, ${kk}-9914, ${kk}-9929 (the unversioned failure-loop tickets for the same classes)." '' \
    'Operator, verbatim:' '"add tickets to 1.1.3 as high' 'including the new tickets."' > "$KD/$TH"
printf 'Decision 1420: the critic round cap is 5.\n' > "$KD/verbatim-decision-1420-x.txt"
printf 'Decision 1430: a fresh ruling dated in its name.\n' > "$KD/verbatim-decision-1430-operator-11-27-ZZ.txt"
printf 'Decision 1431: an old chief ruling dated in its name, its file touched today.\n' > "$KD/verbatim-decision-1431-chief-11-10-ZZ.txt"
printf 'Decision 1432: a fresh ruling with no date in its name.\n' > "$KD/verbatim-decision-1432-x.txt"
printf 'Decision 1433: an old ruling with no date in its name.\n' > "$KD/verbatim-decision-1433-x.txt"
printf 'Decision 1434: a ruling whose name carries a date after today.\n' > "$KD/verbatim-decision-1434-2030-01-01-x.txt"
printf 'Decision 1440: 9355 signed at r10, and HIMMEL-11506 placed, 4200days on, row_4201, 4202-row, 4203-_row.\n' > "$KD/verbatim-decision-1440-x.txt"
touch -t 202611260310 "$KD/$TH" "$KD/$DE"
touch -t 202611010000 "$KD/verbatim-decision-1420-x.txt" "$KD/verbatim-decision-1433-x.txt" "$KD/verbatim-decision-1440-x.txt"
touch -t 202611270900 "$KD/verbatim-decision-1432-x.txt" "$KD/verbatim-decision-1431-chief-11-10-ZZ.txt"
krn="$(kr next-id --bucket "$K" 2>/dev/null)"
same "find: a number with no row and no file prints not indexed, exit 1" "$(kr find --bucket "$K" 9999; echo "rc=$?")" "9999: not indexed, status unknown
rc=1"
same "find: a word with no hit prints not indexed" "$(kr find --bucket "$K" nosuchword)" "nosuchword: not indexed, status unknown"
same "find: a number with a verbatim file and no row names the file" "$(kr find --bucket "$K" 1420)" "1420: not indexed, status unknown (verbatim specs/decisions/verbatim-decision-1420-x.txt)"
kr record --bucket "$K" --id 1433 --status in-force --date 2026-11-01 --line 'the round cap is in decision 1420' --path specs/decisions/verbatim-decision-1433-x.txt >/dev/null 2>&1
same "find: a number with no row still says not indexed when another row's line holds it" "$(kr find --bucket "$K" 1420; echo "rc=$?")" "1433 2026-11-01 in-force the round cap is in decision 1420 (verbatim specs/decisions/verbatim-decision-1433-x.txt)
1420: not indexed, status unknown (verbatim specs/decisions/verbatim-decision-1420-x.txt)
rc=0"
same "find: a next-id placeholder prints reserved" "$(kr find --bucket "$K" "$krn"; echo "rc=$?")" "$krn: reserved 2026-11-28, no ruling recorded
rc=1"
same "report: two files for one number, and fresh unrecorded files, one line each and a count" "$(kr report --bucket "$K"; echo "rc=$?")" "CLASH 1374 specs/decisions/$DE specs/decisions/$TH
UNRECORDED 1430 specs/decisions/verbatim-decision-1430-operator-11-27-ZZ.txt
UNRECORDED 1432 specs/decisions/verbatim-decision-1432-x.txt
report: 3 problems
rc=0"
KC="$W/clean"; mkdir -p "$KC/specs/decisions"; printf 'Decision 7.\n' > "$KC/specs/decisions/verbatim-decision-7-x.txt"
kr record --bucket "$KC" --id 7 --status in-force --date 2026-11-27 --line 'ruling 7' --path specs/decisions/verbatim-decision-7-x.txt >/dev/null 2>&1
same "report: a clean bucket prints nothing" "$(kr report --bucket "$KC"; echo "rc=$?")" "rc=0"
krec() { kr record --bucket "$K" --id 1440 --status "${1:-in-force}" --date 2026-11-27 --line 'two signings' --path specs/decisions/verbatim-decision-1440-x.txt "${@:2}" >/dev/null 2>&1; echo $?; }
same "record: --kind disposition with no --tickets is refused" "$(krec in-force --kind disposition)" "1"
same "record: a ticket the verbatim file does not name is refused" "$(krec in-force --kind disposition --tickets "${kk}-9355,${kk}-1")" "1"
same "record: a number the file names only inside a longer word is refused" "$(krec in-force --kind disposition --tickets "${kk}-4200")/$(krec in-force --kind disposition --tickets "${kk}-4201")/$(krec in-force --kind disposition --tickets "${kk}-4202")/$(krec in-force --kind disposition --tickets "${kk}-4203")" "1/1/1/1"
same "record: a --tickets entry that is not a key is refused" "$(krec in-force --kind disposition --tickets 9355)" "1"
same "record: an unknown --kind is refused" "$(krec in-force --kind approval --tickets "${kk}-9355")" "1"
same "record: nothing was written for 1440 by those refusals" "$(grep -c '"id": 1440' "$KD/rulings-in-force.jsonl")" "0"
same "record: a disposition naming a key and a bare number its file names is accepted" "$(krec in-force --kind disposition --tickets "${kk}-9355,${kk}-11506")" "0"
same "record: a later row inherits kind and tickets" "$(krec "done"; tail -n 1 "$KD/rulings-in-force.jsonl" | python3 -I -c 'import json,sys; r=json.load(sys.stdin); print(r["status"], r["kind"], ",".join(r["tickets"]))')" "0
done disposition ${kk}-9355,${kk}-11506"
krn2() { kr renumber --bucket "$K" "$@" >/dev/null 2>&1; echo $?; }
ks0="$(ksum none)"; kn0="$(find "$KD" -type f | wc -l | tr -d ' ')"; kl0="$(cksum < "$KD/rulings-in-force.jsonl")"
same "renumber: a number with one file is refused" "$(krn2 --id 1420 --file verbatim-decision-1420-x.txt --date 2026-11-20 --line 'cap 5')" "1"
same "renumber: the file the ledger row holds is refused" "$(krn2 --id 1374 --file "$DE" --date 2026-11-26 --line 'de')" "1"
same "renumber: a missing file is refused" "$(krn2 --id 1374 --file verbatim-decision-1374-nope.txt --date 2026-11-26 --line 'x')" "1"
same "renumber: a file of another number is refused" "$(krn2 --id 1374 --file verbatim-decision-1430-operator-11-27-ZZ.txt --date 2026-11-26 --line 'x')" "1"
same "renumber: a ticket the file does not name is refused" "$(krn2 --id 1374 --file "$TH" --date 2026-11-26 --line 'x' --kind disposition --tickets "${kk}-1")" "1"
same "renumber: refusals write nothing" "$(ksum none)/$(find "$KD" -type f | wc -l | tr -d ' ')/$(cksum < "$KD/rulings-in-force.jsonl")" "$ks0/$kn0/$kl0"
thsha="$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$KD/$TH")"
mt() { python3 -I -c 'import os,sys; print(int(os.stat(sys.argv[1]).st_mtime))' "$1"; }
thmt="$(mt "$KD/$TH")"
THLINE='Tool health failure tickets HIMMEL-11216 to 11221 and HIMMEL-8972, 9256, 8973, 9914, 9929 go to v1.1.3 at High (filed as 1374)'
same "renumber: the tool-health file of 1374 takes the next free number" "$(kr renumber --bucket "$K" --id 1374 --file "$TH" --date 2026-11-26 --kind disposition --tickets "$TICKETS" --line "$THLINE")" "renumbered: 1374 specs/decisions/$TH is now decision 1442"
NEW=verbatim-decision-1442-operator-11-26-tool-health.txt
same "renumber: the new file opens with the renumber line, a blank line, then the old bytes" \
    "$(head -n 2 "$KD/$NEW" | tr '\n' '|')/$(tail -n +3 "$KD/$NEW" | cmp -s - "$KD/$TH" && echo same)" \
    "Renumbered 2026-11-28: filed as decision 1374 (specs/decisions/$TH, sha256 $thsha, unchanged); its number is now 1442.||/same"
same "renumber: the old file's bytes and modification time are unchanged, and every other verbatim file too" "$(ksum "$NEW")/$(mt "$KD/$TH")" "$ks0/$thmt"
same "renumber: the new file has the old file's modification time" "$(mt "$KD/$NEW")" "$thmt"
same "renumber: one renumber row" "$(cat "$KD/renumbered.jsonl")" "{\"from\": 1374, \"file\": \"$TH\", \"sha256\": \"$thsha\", \"to\": 1442, \"date\": \"2026-11-28\"}"
same "renumber: the new number is recorded in force with the ruling's date, kind and tickets" \
    "$(kr find --bucket "$K" 1442 | head -n 1)/$(grep '"id": 1442' "$KD/rulings-in-force.jsonl" | python3 -I -c 'import json,sys; r=json.load(sys.stdin); print(r["kind"], len(r["tickets"]))')" \
    "1442 2026-11-26 in-force $THLINE (verbatim specs/decisions/$NEW)/disposition 11"
same "renumber: a file already renumbered is refused" "$(krn2 --id 1374 --file "$TH" --date 2026-11-26 --line x)" "1"
same "report: a renumbered number prints RENUMBERED and no CLASH" "$(kr report --bucket "$K" | grep -E '^(CLASH|RENUMBERED) ')" "RENUMBERED 1374 to 1442"
same "find: a renumbered number names where its second file went" "$(kr find --bucket "$K" 1374)" "1442 2026-11-26 in-force $THLINE (verbatim specs/decisions/$NEW)
1374 2026-11-26 in-force HIMMEL-11053 and HIMMEL-11054 (Luna MCP read access) stay v1.1.4 and run in parallel with v1.1.3; chief GOs them (verbatim specs/decisions/$DE)
1374: $TH is now decision 1442"
KU="$W/unheld"; KUD="$KU/specs/decisions"; mkdir -p "$KUD"
printf 'Decision 77: ruling a.\n' > "$KUD/verbatim-decision-77-a.txt"
printf 'Decision 77: ruling b.\n' > "$KUD/verbatim-decision-77-b.txt"
touch -t 202611270900 "$KUD/verbatim-decision-77-a.txt" "$KUD/verbatim-decision-77-b.txt"
same "renumber: a number with no ledger row gives up its second file" "$(kr renumber --bucket "$KU" --id 77 --file verbatim-decision-77-b.txt --date 2026-11-27 --line 'ruling b' 2>&1)" "renumbered: 77 specs/decisions/verbatim-decision-77-b.txt is now decision 78"
same "renumber: the last file left on a number is refused" "$(kr renumber --bucket "$KU" --id 77 --file verbatim-decision-77-a.txt --date 2026-11-27 --line 'ruling a' >/dev/null 2>&1; echo $?)" "1"
same "report: a renumbered file is not UNRECORDED under its old number" "$(kr report --bucket "$KU" | grep '^UNRECORDED')" "UNRECORDED 77 specs/decisions/verbatim-decision-77-a.txt"
mv "$KUD/renumbered.jsonl" "$W/renumbered.keep"; mkdir "$KUD/renumbered.jsonl"
same "renumber: an unreadable renumber ledger stops the write" "$(kr renumber --bucket "$KU" --id 77 --file verbatim-decision-77-b.txt --date 2026-11-27 --line 'ruling b' >/dev/null 2>&1; echo $?)/$(find "$KUD" -name 'verbatim-decision-79-*' | wc -l | tr -d ' ')" "3/0"
rmdir "$KUD/renumbered.jsonl"; printf '\377\376\n' > "$KUD/renumbered.jsonl"
same "find: a renumber ledger that is not UTF-8 exits 3" "$(kr find --bucket "$KU" 77 >/dev/null 2>&1; echo $?)" "3"
printf '{"from": 77, "file": "verbatim-decision-77-b.txt", "to": 78}\n' > "$KUD/renumbered.jsonl"
same "find: a renumber row without its sha256 and date exits 3" "$(kr find --bucket "$KU" 77 >/dev/null 2>&1; echo $?)" "3"
mv "$W/renumbered.keep" "$KUD/renumbered.jsonl"
same "record: the renumbered file is refused under its old number" "$(kr record --bucket "$KU" --id 77 --status in-force --date 2026-11-27 --line 'ruling b' --path specs/decisions/verbatim-decision-77-b.txt 2>&1 >/dev/null; echo "rc=$?")" "rulings-in-force: specs/decisions/verbatim-decision-77-b.txt was renumbered to decision 78; record it there
rc=1"
same "record: the file left on a number after renumber records under it" "$(kr record --bucket "$KU" --id 77 --status in-force --date 2026-11-27 --line 'ruling a' --path specs/decisions/verbatim-decision-77-a.txt 2>&1)" "recorded: 77 in-force"
for badmove in '"to": 0' '"to": 77'; do
    printf '{"from": 77, "file": "verbatim-decision-77-b.txt", "sha256": "%064d", %s, "date": "2026-11-28"}\n' 0 "$badmove" > "$W/badmove.jsonl"
    cp "$KUD/renumbered.jsonl" "$W/renumbered.keep"; cp "$W/badmove.jsonl" "$KUD/renumbered.jsonl"
    same "record: a renumber row with $badmove is unreadable, and a row for a held id is not written" "$(kr record --bucket "$KU" --id 77 --status "done" >/dev/null 2>&1; echo $?)/$(grep -c '"status": "done"' "$KUD/rulings-in-force.jsonl")" "3/0"
    mv "$W/renumbered.keep" "$KUD/renumbered.jsonl"
done
for bad in '"kind": "approval"' '"kind": "disposition"' '"kind": "rule", "tickets": null' '"kind": null' '"kind": "rule", "tickets": "HIMMEL-1"' '"kind": "rule", "tickets": []' '"kind": "rule", "tickets": ["x-1"]' '"replaces": []' '"replaces": ["5"]' '"replaces": 5' '"replaces": [1]'; do
    KB="$W/kindbad"; rm -rf "$KB"; mkdir -p "$KB/specs/decisions"
    printf '{"id": 1, "date": "2026-11-26", "line": "x", "status": "in-force", "path": "specs/decisions/v.txt", %s}\n' "$bad" > "$KB/specs/decisions/rulings-in-force.jsonl"
    same "load: a row with $bad is unreadable, exit 3" "$(bash "$SUT" find --bucket "$KB" x >/dev/null 2>&1; echo $?)" "3"
done

P="$W/dispose"; PD="$P/specs/decisions"; SR="$W/stubrepo"; PM="$W/mirror-p"; mkdir -p "$PD" "$SR/scripts/jira/dist" "$PM" "$P/release/v1.1.3"
pr() { RULINGS_IN_FORCE_TODAY=2026-11-28 HIMMEL_REPO="$SR" STUB_LOG="$W/stub.log" bash "$SUT" "$@"; }
cat > "$SR/scripts/jira/dist/index.js" <<'EOF'
const fs = require("fs");
const args = process.argv.slice(2);
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Number(process.env.STUB_SLEEP || 0) * 1000);
const body = args[2] === "--comment-file" ? fs.readFileSync(args[3], "utf8") : "";
fs.appendFileSync(process.env.STUB_LOG, JSON.stringify({ args: args.slice(0, 3), project: process.env.JIRA_PROJECT_KEY, body }) + "\n");
process.exit(Number(process.env.STUB_RC || 0));
EOF
printf 'Decision 1300: a placement on %s-9001 and %s-9002.\n' "$kk" "$kk" > "$PD/verbatim-decision-1300-x.txt"
pr record --bucket "$P" --id 1300 --status in-force --date 2026-11-20 --line 'a two-ticket placement' --path specs/decisions/verbatim-decision-1300-x.txt --kind disposition --tickets "${kk}-9001,${kk}-9002" >/dev/null 2>&1
printf 'Question: %s-11657 decision 1\nAsked: 2026-11-28T17:23:54Z by HIMMEL-nextleg-2026-11-28FJ-recovery-chief\nAsk: Sign the row 4b placement?\nOption: yes = go ahead\nOption: no = do not\n' "$kk" > "$PD/verbatim-disposition-${kk}-11657-2026-11-28-FJ.txt"
printf 'Question: %s-11658 decision 2\nAsked: 2026-11-28T17:23:54Z\nAsk: Sign it?\nOption: yes = go ahead\nOption: no = do not\n\nyes\n' "$kk" > "$PD/verbatim-disposition-${kk}-11658-2026-11-28-FJ.txt"
psum() { (cd "$PD" && for f in verbatim-decision-1300-x.txt "verbatim-disposition-${kk}-11657-2026-11-28-FJ.txt" "verbatim-disposition-${kk}-11658-2026-11-28-FJ.txt"; do cksum "$f"; done); }
ps0="$(psum)"
printf 'yes, place it in v1.1.3\n' > "$W/words.txt"
n0="$(pr next-id --bucket "$P" 2>/dev/null)"
ref1="$(pr dispose new --bucket "$P" --key "${kk}-9001" --label FJ --words-file "$W/words.txt" 2>&1)"
same "dispose new: picks today's date and the label, and prints the ref" "$ref1" "${kk}-9001-2026-11-28-FJ"
same "dispose new: the file opens with a line naming its one ticket, then the words byte for byte under Verbatim:" \
    "$(head -n 3 "$PD/verbatim-disposition-$ref1.txt" | tr '\n' '|')/$(tail -n +4 "$PD/verbatim-disposition-$ref1.txt" | cmp -s - "$W/words.txt" && echo same)" \
    "Disposition $ref1: operator, 2026-11-28, on ${kk}-9001.||Verbatim:|/same"
same "dispose new: a second disposition the same day under the same label takes -2" "$(pr dispose new --bucket "$P" --key "${kk}-9001" --label FJ --words-file "$W/words.txt" 2>&1)" "$ref1-2"
same "dispose: records the ref and posts once" "$(pr dispose --bucket "$P" --ref "$ref1" --line 'place it in v1.1.3' 2>&1; echo "rc=$?")" "disposed: $ref1, posted on ${kk}-9001
rc=0"
same "next-id: dispose new and dispose take no number: n then n+1" "$n0/$(pr next-id --bucket "$P" 2>/dev/null)" "1301/1302"
same "dispose: the post is one comment on the ref's ticket with the line and the verbatim path" \
    "$(python3 -I -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; print(len(r), " ".join(r[0]["args"]), r[0]["project"], r[0]["body"].strip())' "$W/stub.log")" \
    "1 comment ${kk}-9001 --comment-file $kk Operator disposition 2026-11-28 FJ: place it in v1.1.3
Verbatim: specs/decisions/verbatim-disposition-$ref1.txt"
same "dispose: the store holds the row, then its posted row" \
    "$(python3 -I -c 'import json,sys; print(" ".join(sorted(k for l in open(sys.argv[1]) for k in json.loads(l))))' "$PD/dispositions.jsonl")" "line path posted ref ref"
printf 'Something else entirely.\n%s-9003 named only later.\n' "$kk" > "$PD/verbatim-disposition-${kk}-9003-2026-11-28-FJ.txt"
dsp() { pr dispose --bucket "$P" "$@" >/dev/null 2>&1; echo $?; }
same "dispose: refuses a repeated ref, a first line not naming the key, a ref with no file and a number" \
    "$(dsp --ref "$ref1" --line x)/$(dsp --ref "${kk}-9003-2026-11-28-FJ" --line x)/$(dsp --ref "${kk}-9009-2026-11-28-FJ" --line x)/$(dsp --ref 1374 --line x)" "1/1/1/1"
ref3="$(pr dispose new --bucket "$P" --key "${kk}-9004" --label FJ --words-file "$W/words.txt" 2>/dev/null)"
( pr dispose --bucket "$P" --ref "$ref3" --line 'race one' > "$W/race-a" 2>&1; echo "rc=$?" >> "$W/race-a" ) &
( pr dispose --bucket "$P" --ref "$ref3" --line 'race two' > "$W/race-b" 2>&1; echo "rc=$?" >> "$W/race-b" ) &
wait
same "dispose: two concurrent calls on one ref record it once" \
    "$(grep -c "\"ref\": \"$ref3\", \"line\"" "$PD/dispositions.jsonl")/$(cat "$W/race-a" "$W/race-b" | grep -c '^rc=0$')" "1/1"
refA="$(pr dispose new --bucket "$P" --key "${kk}-9005" --label FJ --words-file "$W/words.txt" 2>/dev/null)"
refB="$(pr dispose new --bucket "$P" --key "${kk}-9006" --label FJ --words-file "$W/words.txt" 2>/dev/null)"
( STUB_SLEEP=4 pr dispose --bucket "$P" --ref "$refA" --line 'slow post' >/dev/null 2>&1 ) &
slow=$!
sleep 1
pr next-id --bucket "$P" >/dev/null 2>&1
pr dispose --bucket "$P" --ref "$refB" --line 'quick post' >/dev/null 2>&1
same "dispose: posts after releasing the lock: next-id and another dispose finish while a slow post is in flight" \
    "$(kill -0 "$slow" 2>/dev/null && echo in-flight)/$(grep -c "\"ref\": \"$refB\", \"posted\"" "$PD/dispositions.jsonl")" "in-flight/1"
wait "$slow"
refC="$(pr dispose new --bucket "$P" --key "${kk}-9007" --label FJ --words-file "$W/words.txt" 2>/dev/null)"
same "dispose: a failed post keeps the row, exits 6 and names dispose --repost" \
    "$(STUB_RC=1 pr dispose --bucket "$P" --ref "$refC" --line 'post fails' 2>"$W/fail.err" >/dev/null; echo "rc=$?")/$(grep -c "dispose --repost $refC" "$W/fail.err")/$(grep -c "\"ref\": \"$refC\", \"line\"" "$PD/dispositions.jsonl")" "rc=6/1/1"
same "report: an unposted row is UNPOSTED" "$(pr report --bucket "$P" | grep '^UNPOSTED')" "UNPOSTED $refC"
nlog="$(wc -l < "$W/stub.log" | tr -d ' ')"
same "dispose --repost: posts once, then refuses a ref already posted" \
    "$(dsp --repost "$refC")/$(( $(wc -l < "$W/stub.log" | tr -d ' ') - nlog ))/$(dsp --repost "$refC")/$(pr report --bucket "$P" | grep -c '^UNPOSTED')" "0/1/1/0"
same "report: UNDISPOSED for a disposition file with no store row; none for an unanswered Question file" \
    "$(pr report --bucket "$P" | grep '^UNDISPOSED' | LC_ALL=C sort)" "UNDISPOSED ${kk}-11658-2026-11-28-FJ
UNDISPOSED $ref1-2
UNDISPOSED ${kk}-9003-2026-11-28-FJ"
same "dispose new and dispose: every existing decision and disposition file is byte-identical" "$(psum)" "$ps0"
printf '%s\n' "{\"kind\":\"decision\",\"decision\":\"tg-555\",\"keys\":[\"${kk}-9001\"],\"op\":\"remove\",\"from_v\":\"v1.1.3\",\"to_v\":null,\"verbatim\":\"go\",\"go\":{\"answer\":\"move-out\",\"update\":555,\"message_id\":77,\"ts\":\"2026-11-25T10:00:00.000Z\",\"asked\":\"2026-11-25T09:58:00.000Z\",\"code\":\"k4\",\"request_sha256\":\"$(printf '%064d' 0)\"},\"id\":\"O-v1.1.3-0300\",\"ts\":\"2026-11-25T10:00:01.000Z\",\"prev\":\"$(printf '%064d' 1)\",\"mac\":\"$(printf '%064d' 2)\"}" > "$P/release/v1.1.3/operator.jsonl"
same "find --ticket: both stores' dispositions and a tg- GO answer, newest first" "$(pr find --bucket "$P" --ticket "${kk}-9001")" \
    "$ref1 2026-11-28 in-force place it in v1.1.3 (verbatim specs/decisions/verbatim-disposition-$ref1.txt)
tg-555 2026-11-25 GO move-out v1.1.3 (release/v1.1.3/operator.jsonl O-v1.1.3-0300)
1300 2026-11-20 in-force a two-ticket placement (verbatim specs/decisions/verbatim-decision-1300-x.txt)"
printf '%s\n' "{\"kind\":\"decision\",\"decision\":\"tg-556\",\"keys\":\"${kk}-90010\",\"op\":\"remove\",\"from_v\":\"v1.1.3\",\"go\":{\"answer\":\"move-out\"},\"id\":\"O-v1.1.3-0301\",\"ts\":\"2026-11-26T10:00:01.000Z\"}" >> "$P/release/v1.1.3/operator.jsonl"
python3 -I -c '
import json, sys
p = sys.argv[1]
good = json.loads(open(p).readline())
def v(n, f):
    r = json.loads(json.dumps(good)); r["decision"] = "tg-%d" % n; r["go"]["update"] = n; r["id"] = "O-v1.1.3-%04d" % n; f(r); return r
rows = [v(557, lambda r: r.pop("mac")),
        v(558, lambda r: r["go"].pop("request_sha256")),
        v(559, lambda r: r["go"].__setitem__("answer", "ship it to main now")),
        v(560, lambda r: r.__setitem__("op", "add")),
        v(561, lambda r: r["go"].__setitem__("update", 561.0)),
        v(562, lambda r: r["go"].__setitem__("request_sha256", int("1" * 64))),
        v(563, lambda r: r.__setitem__("mac", int("2" * 64)))]
with open(p, "a") as f:
    for r in rows:
        f.write(json.dumps(r) + "\n")
' "$P/release/v1.1.3/operator.jsonl"
same "find --ticket: a tg- row with no mac, a partial go object, another answer, another op or a go field of the wrong type is not a GO" \
    "$(pr find --bucket "$P" --ticket "${kk}-9001" | grep -oE '^tg-[0-9]+' | tr '\n' ' ')" "tg-555 "
same "find --ticket: a tg- row whose keys is not a list is not read as holding the key" "$(pr find --bucket "$P" --ticket "${kk}-9001" | grep -c '^tg-556 ')" "0"
same "find --ticket: a two-ticket numbered disposition shows under its other key too" "$(pr find --bucket "$P" --ticket "${kk}-9002" | cut -d ' ' -f 1)" "1300"
same "find --ticket: a key with none prints no disposition recorded, exit 1" "$(pr find --bucket "$P" --ticket "${kk}-9999"; echo "rc=$?")" "${kk}-9999: no disposition recorded
rc=1"
sed "s/${kk}-10780/${kk}-9001/g" "$CM/${kk}-10780.md" > "$PM/${kk}-9001.md"
same "closed-keys: a store row's key reaches the file" "$(pr closed-keys --bucket "$P" --mirror "$PM" 2>&1)/$(grep -cx "${kk}-9001" "$PD/closed-keys.txt")" "closed-keys: 1 of 6 disposition keys Done, written to specs/decisions/closed-keys.txt/1"
same "find --ticket: a store row whose ticket is closed reads as done; the two-ticket row stays" \
    "$(pr find --bucket "$P" --ticket "${kk}-9001" | cut -d ' ' -f 1,3 | tr '\n' ' ')" "$ref1 done tg-555 GO 1300 in-force "
printf '{"ref": "%s-9008-2026-11-28-FJ", "line": "a row with no file", "path": "specs/decisions/verbatim-disposition-%s-9008-2026-11-28-FJ.txt"}\n' "$kk" "$kk" >> "$PD/dispositions.jsonl"
printf '{"ref": "%s", "line": "a second record of one ref", "path": "specs/decisions/verbatim-disposition-%s.txt"}\n' "$ref1" "$ref1" >> "$PD/dispositions.jsonl"
same "find --ticket: a store row whose verbatim file is gone is not printed, and stderr names it" \
    "$(pr find --bucket "$P" --ticket "${kk}-9008" 2>"$W/nofile.err"; echo "rc=$?")/$(cat "$W/nofile.err")" \
    "${kk}-9008: no disposition recorded
rc=1/NOFILE ${kk}-9008-2026-11-28-FJ specs/decisions/verbatim-disposition-${kk}-9008-2026-11-28-FJ.txt"
same "report: a store row with no verbatim file is NOFILE, and a ref recorded twice is DUPLICATE" \
    "$(pr report --bucket "$P" | grep -E '^(NOFILE|DUPLICATE) ')" "NOFILE ${kk}-9008-2026-11-28-FJ specs/decisions/verbatim-disposition-${kk}-9008-2026-11-28-FJ.txt
DUPLICATE $ref1"
PN="$W/dispose-noledger"; mkdir -p "$PN"
rn="$(pr dispose new --bucket "$PN" --key "${kk}-9001" --label FJ --words-file "$W/words.txt" 2>/dev/null)"
pr dispose --bucket "$PN" --ref "$rn" --line 'on a bucket with no ledger' >/dev/null 2>&1
same "find --ticket and closed-keys: a bucket with dispositions and no numbered ledger" \
    "$(pr find --bucket "$PN" --ticket "${kk}-9001" | cut -d ' ' -f 1,3)/$(pr closed-keys --bucket "$PN" --mirror "$PM" 2>&1)" \
    "$rn in-force/closed-keys: 1 of 1 disposition keys Done, written to specs/decisions/closed-keys.txt"
rk=0; rbad=""
while IFS=$'\t' read -r tref tkind tkey; do
    got="$(bash "$SUT" ref-key "$tref" 2>/dev/null)"; grc=$?
    if [ "$tkind" = ref ]; then [ "$got/$grc" = "$tkey/0" ] || rbad="$rbad $tref"; else [ "$got/$grc" = "/1" ] || rbad="$rbad $tref"; fi
    rk=$((rk + 1))
done < "$HERE/fixtures/ruling-refs.tsv"
same "ref-key: every line of the shared fixture list gives its key, and no key for a non-ref" "$rk/${rbad:-none}" "21/none"

printf 'not json\n' >> "$L"
out="$(render "$blk")"; rc=$?
same "render: an unreadable ledger row exits 3" "$rc" "3"
same "render: an unreadable ledger row prints nothing" "$out" ""

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
