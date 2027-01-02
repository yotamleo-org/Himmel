#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2031,SC2034,SC2154,SC2329
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../../.." && pwd)"
HELPER="$HERE/current-base-interaction.sh"
# shellcheck source=fixtures/interaction-suite-fixture.sh
# shellcheck disable=SC1091
. "$HERE/fixtures/interaction-suite-fixture.sh"

# shellcheck source=fixtures/interaction-suite-ci-fixture.sh
# shellcheck disable=SC1091
. "$HERE/fixtures/interaction-suite-ci-fixture.sh"

echo "== CB21 status log and in-band evidence =="
TB=$'\t'
ILOG="$HANDOVER_DIR/.locks/interaction"
EV="$TOP/ev"
PG="$TOP/pgids"
sha_in() { { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1; }
sf() { awk -F'\t' -v n="$1" -v f="$2" 'NR == n { print $f }' "$ILOG/status.log"; }
evl() { sed -n "$1p" "$EV"; }
nlines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
ngens() { local n=0 f; for f in "$ILOG"/status.log.2*; do [ -e "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }
firstgen() { local f; for f in "$ILOG"/status.log.2*; do [ -e "$f" ] && { printf '%s' "$f"; return 0; }; done; return 0; }
slog_reset() { rm -rf "$ILOG/status.log" "$ILOG/status.log.lock" "$ILOG/status.log.next" "$ILOG"/status.log.2* "$ILOG/floors"; }
stall_run() {
  : > "$EV"; slog_reset
  HIMMEL_INTERACTION_ANCHOR="$ANCHOR" HIMMEL_TEST=1 INTERACTION_TEST_STALL="$1" INTERACTION_EVIDENCE_FD=3 bash "$HELPER" status 1 "$H" 3> "$EV" > /dev/null 2>&1 &
  SP=$!
  w=0; while [ "$w" -lt 300 ] && [ "$(nlines "$EV")" -lt "$2" ]; do sleep 0.1; w=$((w + 1)); done
  sleep 1
  kill -STOP "$SP"
  pkill -KILL -P "$SP"
  kill -KILL "$SP"
  { wait "$SP"; } 2> /dev/null
}
witness_pair
slog_reset
FSHA=$(printf 'scripts/hooks/test-inv.sh\n' | sha_in)
INTERACTION_VIA=merge-on-green INTERACTION_EVAL=1700000000.42.1 INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 status exit" "$RC" 1
check "CB21 one status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 eighteen fields" "$(awk -F'\t' 'NR == 1 { print NF }' "$ILOG/status.log")" 18
check "CB21 pr" "$(sf 1 2)" 1
check "CB21 head" "$(sf 1 3)" "$H"
check "CB21 live base" "$(sf 1 4)" "$B"
check "CB21 b0 source" "$(sf 1 6)" "merge-base:no-nwo"
check "CB21 class" "$(sf 1 8)" INTERACTION
check "CB21 disposition" "$(sf 1 9)" needs-proof
check "CB21 combined tree is a tree id" "$(sf 1 10 | grep -cE '^[0-9a-f]{40}$')" 1
check "CB21 floor hash" "$(sf 1 11)" "$FSHA"
check "CB21 floor list" "$(sf 1 12)" scripts/hooks/test-inv.sh
check "CB21 proof" "$(sf 1 13)" -
check "CB21 carried_from" "$(sf 1 14)" -
check "CB21 role chief" "$(sf 1 15)" chief
check "CB21 via echoes merge-on-green" "$(sf 1 16)" merge-on-green
check "CB21 eval echoes" "$(sf 1 17)" 1700000000.42.1
SID1=$(sf 1 18)
check "CB21 sid shape" "$(printf '%s' "$SID1" | grep -cE '^[0-9]+\.[0-9]+\.[0-9a-f]{8}$')" 1
check "CB21 floors file holds the list" "$(cat "$ILOG/floors/$FSHA")" scripts/hooks/test-inv.sh
check "CB21 four evidence lines" "$(nlines "$EV")" 4
check "CB21 evidence-start" "$(evl 1)" "evidence-start=$SID1"
check "CB21 evidence-classify" "$(evl 2)" "evidence-classify=$SID1"
check "CB21 evidence-class" "$(evl 3)" "evidence-class=${SID1}${TB}INTERACTION${TB}${FSHA}${TB}scripts/hooks/test-inv.sh"
check "CB21 evidence end" "$(evl 4)" "evidence=${SID1}${TB}INTERACTION${TB}needs-proof${TB}${FSHA}${TB}${B}${TB}-${TB}1${TB}interaction"
INTERACTION_VIA=bogus INTERACTION_EVAL=x HIMMEL_CONSOLE_LEG=1 hx status 1 "$H"
check "CB21 bogus via is direct" "$(sf 2 16)" direct
check "CB21 bad eval is a dash" "$(sf 2 17)" -
check "CB21 worker role" "$(sf 2 15)" worker
check "CB21 two calls differ in sid" "$([ "$(sf 2 18)" != "$SID1" ] && echo differ)" differ
check "CB21 no adjacent tabs in the log or the evidence" "$(cat "$ILOG/status.log" "$EV" | grep -c "$TB$TB")" 0
hx status 1 "$H" --bogus
check "CB21 a usage error exits 2" "$RC" 2
check "CB21 a usage error appends none" "$(nlines "$ILOG/status.log")" 2

: > "$EV"; slog_reset
INTERACTION_EVIDENCE_FD=7 hx status 1 "$H"
check "CB21 a closed descriptor changes nothing" "$RC" 1
check "CB21 a closed descriptor prints no error" "$ERR" ""
check "CB21 a closed descriptor still logs" "$(nlines "$ILOG/status.log")" 1
slog_reset
HIMMEL_TEST=0 INTERACTION_TEST_FAIL_WRITE=class INTERACTION_TEST_STALL=after-class INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 the seams are ignored without HIMMEL_TEST=1" "$RC:$(nlines "$EV")" "1:4"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3< /dev/null
check "CB21 a read-only descriptor exits 2" "$RC" 2
contains "CB21 a read-only descriptor names the reason" "$OUT" "blocked-retry:evidence"
check "CB21 a read-only descriptor logs nothing" "$(nlines "$ILOG/status.log")" 0
slog_reset
HIMMEL_TEST=1 INTERACTION_TEST_FAIL_WRITE=class INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 a failed class write exits 2" "$RC" 2
contains "CB21 a failed class write names the reason" "$OUT" "blocked-retry:evidence"
check "CB21 a failed class write leaves start and classify" "$(nlines "$EV")" 2
check "CB21 a failed class write logs nothing" "$(nlines "$ILOG/status.log")" 0
check "CB21 a failed class write writes no floors file" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent

stall_run before-class 1
check "CB21 before-class holds only the start line" "$(nlines "$EV")" 1
stall_run in-classify 2
check "CB21 in-classify holds start and classify" "$(nlines "$EV")" 2
stall_run after-class 3
check "CB21 after-class holds start, classify and class" "$(nlines "$EV")" 3
check "CB21 after-class has no status-log line yet" "$(nlines "$ILOG/status.log")" 0
check "CB21 after-class has no floors file yet" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent
stall_run after-log 3
check "CB21 after-log has no end line" "$(nlines "$EV")" 3
check "CB21 after-log has the status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 after-log has the floors file" "$(cat "$ILOG/floors/$FSHA")" scripts/hooks/test-inv.sh

OLDH="$H"
git -C "$ANCHOR" remote set-url origin "$FX/missing.git"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$OLDH" 3> "$EV"
git -C "$ANCHOR" remote set-url origin "$ORIGIN"
SIDF=$(evl 1); SIDF="${SIDF#evidence-start=}"
check "CB21 a failed scratch fetch exits 2" "$RC" 2
contains "CB21 a failed scratch fetch disposition" "$OUT" "INTERACTION-DISPOSITION unproven:blocked-retry:fetch"
check "CB21 a failed scratch fetch writes start and end only" "$(nlines "$EV")" 2
check "CB21 its end line is dashes" "$(evl 2)" "evidence=${SIDF}${TB}-${TB}-${TB}-${TB}-${TB}-${TB}2${TB}blocked-retry:fetch"
check "CB21 a failed scratch fetch appends no status-log line" "$(nlines "$ILOG/status.log")" 0

fx_co pr1x; fx_append scripts/x/other.sh '# moved'; fx_pr 1
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$OLDH" 3> "$EV"
SIDM=$(evl 1); SIDM="${SIDM#evidence-start=}"
check "CB21 a moved head exits 2" "$RC" 2
check "CB21 a moved head writes four lines" "$(nlines "$EV")" 4
check "CB21 a moved head class line" "$(evl 3)" "evidence-class=${SIDM}${TB}UNKNOWN${TB}-${TB}-"
check "CB21 a moved head end line" "$(evl 4)" "evidence=${SIDM}${TB}UNKNOWN${TB}unproven:blocked-retry:fetch${TB}-${TB}-${TB}-${TB}2${TB}blocked-retry:fetch"
check "CB21 a moved head writes one status-log line" "$(nlines "$ILOG/status.log")" 1
check "CB21 a moved head class" "$(sf 1 8)" UNKNOWN
check "CB21 a moved head disposition" "$(sf 1 9)" "unproven:blocked-retry:fetch"
check "CB21 a moved head names the call's head" "$(sf 1 3)" "$OLDH"
check "CB21 a moved head leaves every unknown field a dash" "$(awk -F'\t' '{ print $4 $5 $6 $7 $10 $11 $12 $13 $14 }' "$ILOG/status.log")" "---------"
G push -q -f origin "$OLDH:refs/pull/1/head"

fx_new
fx_put scripts/cfg/state.txt "$(printf 'a\nb\nc\nd\ne\nf')"
fx_seal
fx_co pr1; fx_append scripts/cfg/state.txt '# h'; fx_pr 1
fx_main; mid_m scripts/cfg/state.txt; fx_push_main "main edits state"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
check "CB21 an empty floor is still INTERACTION" "$(sf 1 8)" INTERACTION
check "CB21 an empty floor hash is a dash" "$(sf 1 11)" -
check "CB21 an empty floor list is a dash" "$(sf 1 12)" -
check "CB21 an empty floor writes no floors file" "$([ -d "$ILOG/floors" ] && echo present || echo absent)" absent
SIDE=$(sf 1 18)
check "CB21 an empty floor class line" "$(evl 3)" "evidence-class=${SIDE}${TB}INTERACTION${TB}-${TB}-"

fx_new
LD=$(printf 'd%.0s' $(seq 1 100))
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_put "scripts/x/$LD/$LD/$LD/test-long$n.sh" 'a
b
c
d
e
f
'; done
fx_seal
fx_co pr1; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do fx_append "scripts/x/$LD/$LD/$LD/test-long$n.sh" '# h'; done; fx_pr 1
fx_main; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do mid_m "scripts/x/$LD/$LD/$LD/test-long$n.sh"; done; fx_push_main "main edits twelve suites"
slog_reset
INTERACTION_EVIDENCE_FD=3 hx status 1 "$H" 3> "$EV"
BIGSHA=$(sf 1 11)
check "CB21 a long floor writes the hash reference" "$(sf 1 12)" "@$BIGSHA"
check "CB21 the floors file holds twelve suites" "$(nlines "$ILOG/floors/$BIGSHA")" 12
check "CB21 the floors file hashes to the reference" "$(sha_in < "$ILOG/floors/$BIGSHA")" "$BIGSHA"
check "CB21 the status line stays under 4 KiB" "$([ "$(wc -c < "$ILOG/status.log")" -lt 4096 ] && echo under)" under
check "CB21 the class line carries the full list" "$(evl 3 | cut -f4 | tr ',' '\n' | grep -c .)" 12
check "CB21 the full list matches the floors file" "$(evl 3 | cut -f4)" "$(paste -sd, "$ILOG/floors/$BIGSHA")"

fx_new; fx_seal
fx_co pr1; fx_append scripts/x/other.sh '# h'; fx_pr 1
fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh"
slog_reset; mkdir -p "$ILOG"
hx status 1 "$H"
check "CB21 an unrelated call exits 0" "$RC" 0
check "CB21 an unrelated call class" "$(sf 1 8)" DISJOINT
check "CB21 an unrelated call disposition" "$(sf 1 9)" unrelated
slog_reset; mkdir -p "$ILOG"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
PRE_SHA=$(sha_in < "$ILOG/status.log"); PRE_LINES=$(wc -l < "$ILOG/status.log" | tr -d ' ')
hx status 1 "$H"
GEN=$(firstgen)
check "CB21 rotation renames the log once" "$(ngens)" 1
check "CB21 the renamed generation is the old bytes" "$(sha_in < "$GEN")" "$PRE_SHA"
check "CB21 the chain header names it" "$(sed -n 1p "$ILOG/status.log")" "# prev=$(basename "$GEN") lines=$PRE_LINES sha256=$PRE_SHA"
check "CB21 the record is the second line" "$(awk -F'\t' 'NR == 2 { print NF ":" $2 }' "$ILOG/status.log")" "18:1"
check "CB21 no lock or next file remains" "$([ -e "$ILOG/status.log.lock" ] || [ -e "$ILOG/status.log.next" ] && echo left || echo none)" none
slog_reset; mkdir -p "$ILOG"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
PRE_SHA=$(sha_in < "$ILOG/status.log"); PRE_LINES=$(wc -l < "$ILOG/status.log" | tr -d ' ')
for i in $(seq 1 20); do HIMMEL_INTERACTION_ANCHOR="$ANCHOR" HIMMEL_TEST=1 INTERACTION_TEST_LOG_BUDGET=120 bash "$HELPER" status 1 "$H" > /dev/null 2> "$TOP/conc.$i" & done
wait
GEN=$(firstgen)
check "CB21 twenty concurrent calls rotate once" "$(ngens)" 1
check "CB21 every record sits in exactly one generation" "$(cat "$ILOG/status.log" "$GEN" | awk -F'\t' 'NF == 18 && $2 == 1 { print $18 }' | sort -u | wc -l | tr -d ' ')" 20
check "CB21 no record is duplicated" "$(cat "$ILOG/status.log" "$GEN" | awk -F'\t' 'NF == 18 && $2 == 1' | wc -l | tr -d ' ')" 20
check "CB21 the chain header matches under concurrency" "$(sed -n 1p "$ILOG/status.log")" "# prev=$(basename "$GEN") lines=$PRE_LINES sha256=$PRE_SHA"
check "CB21 no concurrent call warned" "$(cat "$TOP"/conc.* | grep -c warning)" 0
slog_reset; mkdir -p "$ILOG" "$TOP/mvshim"
yes 'filler line for rotation' | head -c 5242881 > "$ILOG/status.log"
printf '#!/bin/sh\n[ "${1##*/}" = status.log.next ] && exit 1\nexec %s "$@"\n' "$(command -v mv)" > "$TOP/mvshim/mv"; chmod +x "$TOP/mvshim/mv"
PATH="$TOP/mvshim:$PATH" hx status 1 "$H"
check "CB21 an incomplete rotation leaves the exit" "$RC" 0
check "CB21 an incomplete rotation warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 an incomplete rotation appends no unchained record" "$([ -e "$ILOG/status.log" ] && echo present || echo absent)" absent
check "CB21 an incomplete rotation leaves the next file for the next writer" "$([ -e "$ILOG/status.log.next" ] && echo kept)" kept
PATH="$TOP/mvshim:$PATH" hx status 1 "$H"
check "CB21 a failed recovery warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 a failed recovery creates no unchained log" "$([ -e "$ILOG/status.log" ] && echo present || echo absent)" absent
check "CB21 a failed recovery keeps the next file" "$([ -e "$ILOG/status.log.next" ] && echo kept)" kept
hx status 1 "$H"
check "CB21 the next writer completes the rotation" "$(sed -n 1p "$ILOG/status.log" | cut -c1-10)" "# prev=sta"
check "CB21 the completed rotation holds the new record second" "$(awk -F'\t' 'NR == 2 { print NF }' "$ILOG/status.log")" 18
slog_reset; mkdir -p "$ILOG/status.log.lock"
hx status 1 "$H"
check "CB21 a held lock leaves the exit" "$RC" 0
contains "CB21 a held lock leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
check "CB21 a held lock warns once" "$(grep -c warning <<< "$ERR")" 1
contains "CB21 a held lock is named in the warning" "$ERR" "(log lock busy)"
check "CB21 a held lock appends nothing" "$(nlines "$ILOG/status.log")" 0
check "CB21 a held lock is not removed while young" "$([ -d "$ILOG/status.log.lock" ] && echo held)" held
HIMMEL_TEST=1 INTERACTION_TEST_NOW=$(( $(date +%s) + 400 )) hx status 1 "$H"
check "CB21 a stale lock is removed once" "$(nlines "$ILOG/status.log"):$([ -d "$ILOG/status.log.lock" ] && echo held || echo free)" "1:free"
check "CB21 a stale lock does not warn" "$(grep -c warning <<< "$ERR")" 0
slog_reset; mkdir -p "$ILOG"; mkfifo "$ILOG/status.log"; : > "$PG"
HIMMEL_TEST=1 INTERACTION_TEST_PGID_FILE="$PG" hx status 1 "$H"
check "CB21 a blocked append leaves the exit" "$RC" 0
contains "CB21 a blocked append leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
check "CB21 a blocked append warns once" "$(grep -c warning <<< "$ERR")" 1
check "CB21 the append step ran inline" "$(awk '{ print $1 }' "$PG")" inline
check "CB21 the inline step shares the caller's process group" "$(awk '{ print $3 }' "$PG")" "$(ps -o pgid= -p $$ | tr -d ' ')"
check "CB21 no process of the step remains" "$(kill -0 "$(awk '{ print $2 }' "$PG")" 2> /dev/null && echo alive || echo gone)" gone
if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
  check "CB21 the TERM trap released the lock during the blocked open" "$([ -d "$ILOG/status.log.lock" ] && echo held || echo free)" free
fi
rm -f "$ILOG/status.log"; rm -rf "$ILOG/status.log.lock"
if [ "$(id -u)" -ne 0 ]; then
  slog_reset; mkdir -p "$ILOG"; chmod 555 "$ILOG"
  hx status 1 "$H"
  chmod 755 "$ILOG"
  check "CB21 a read-only log directory leaves the exit" "$RC" 0
  contains "CB21 a read-only log directory leaves stdout" "$OUT" "INTERACTION-DISPOSITION unrelated"
  check "CB21 a read-only log directory warns once" "$(grep -c warning <<< "$ERR")" 1
fi

echo "== CB22 replay with a CI-tested base =="
fx_new; fx_seal; A0=$MAIN0
at() { export GIT_COMMITTER_DATE="$1 +0000"; }
T0=$(( $(date +%s) + 10000 ))
fx_co pr1; inv_h; fx_pr 1; H1=$H
fx_main; at $((T0 + 100)); inv_m; fx_push_main "ci base one"; BC1=$B
at $((T0 + 150)); fx_append scripts/y/b.sh '# later one'; fx_push_main "later one"; BL1=$B
at $((T0 + 400)); fx_push_main "squash one (#1)"; P1=$B
fx_co pr2 main; fx_append scripts/x/other.sh '# h2'; fx_pr 2; H2=$H
fx_main; at $((T0 + 500)); fx_append scripts/y/b.sh '# ci base two'; fx_push_main "ci base two"; BC2=$B
at $((T0 + 550)); fx_append scripts/y/b.sh '# later two'; fx_push_main "later two"
at $((T0 + 900)); fx_push_main "squash two (#2)"
fx_co pr3 main; fx_append scripts/x/other.sh '# h3'; fx_pr 3; H3=$H
fx_main; at $((T0 + 1000)); fx_append scripts/y/b.sh '# later three'; fx_push_main "later three"
at $((T0 + 1300)); fx_push_main "squash three (#3)"
unset GIT_COMMITTER_DATE
GHD="$TOP/gh.replay"; rm -rf "$GHD"; mkdir -p "$GHD"
rm -rf "$ILOG"
H="$H1"; jruns 1 "$(jrun 5001 completed success "$(iso $((T0 + 300)))" "$(iso $((T0 + 200)))")" | gput "$(runs_path 1)"; gput_run 5001 9001 "$BC1"
H="$H2"; jruns 2 "$(jrun 6001 completed success "$(iso $((T0 + 700)))" "$(iso $((T0 + 600)))")" "$(jrun 6002 completed success "$(iso $((T0 + 1200)))" "$(iso $((T0 + 950)))")" | gput "$(runs_path 1)"; gput_run 6001 9101 "$BC2"; mklog "$CIM" "$H2" "$BC2" 2 | gput "repos/o/n/actions/jobs/9101/logs"
H="$H3"; jruns 0 | gput "$(runs_path 1)"
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
cx replay --b0 merge-base --witness none --recall off
M12=$(printf '%s' "$OUT" | sed -n 's/^replay main=\([0-9a-f]*\) .*/\1/p')
MB="$ILOG/replay-$M12.tsv"; CI="$ILOG/replay-$M12.ci.tsv"
contains "CB22 merge-base mode counts three pairs" "$OUT" "pairs N=3"
check "CB22 merge-base mode writes the plain file" "$([ -f "$MB" ] && echo yes)" yes
check "CB22 merge-base mode writes no ci file" "$([ -f "$CI" ] && echo yes || echo no)" no
check "CB22 pair 1 is INTERACTION under merge-base" "$(awk -F'\t' '$1 == 1 { print $4 }' "$MB")" INTERACTION
check "CB22 the header has fourteen columns" "$(sed -n 1p "$MB" | awk -F'\t' '{ print NF }')" 14
check "CB22 merge-base columns 11-14 are A, merge-base, 0 and a dash" "$(awk -F'\t' '$1 == 1 { print ($11 == $2) ":" $12 ":" $13 ":" $14 }' "$MB")" "1:merge-base:0:-"
contains "CB22 merge-base T2" "$OUT" "T2 no-rebase share 3/3"
contains "CB22 merge-base T3" "$OUT" "T3 false positives 0/3"
contains "CB22 merge-base reports the resolved count" "$OUT" "ci_base_resolved=0/3"
cx replay --b0 ci --witness "$H1" "$BL1" "$BC1" scripts/hooks/test-inv.sh --recall off
check "CB22 ci mode writes the ci file" "$([ -f "$CI" ] && echo yes)" yes
check "CB22 ci mode leaves the merge-base file as it was" "$([ -f "$MB" ] && echo yes)" yes
contains "CB22 ci mode counts three pairs" "$OUT" "pairs N=3"
check "CB22 pair 1 is DISJOINT under ci" "$(awk -F'\t' '$1 == 1 { print $4 }' "$CI")" DISJOINT
check "CB22 pair 1 resolved its CI base" "$(awk -F'\t' '$1 == 1 { print ($11 == "'"$BC1"'") ":" $12 ":" $14 }' "$CI")" "1:ci:5001.1"
check "CB22 pair 2 used the run completed before its merge" "$(awk -F'\t' '$1 == 2 { print ($11 == "'"$BC2"'") ":" $12 ":" $14 }' "$CI")" "1:ci:6001.1"
check "CB22 pair 3 fell back" "$(awk -F'\t' '$1 == 3 { print ($11 == $2) ":" $12 ":" $14 }' "$CI")" "1:merge-base:no-completed-run:-"
contains "CB22 resolved count" "$OUT" "ci_base_resolved=2/3"
contains "CB22 ci T2" "$OUT" "T2 no-rebase share 3/3"
contains "CB22 ci T3" "$OUT" "T3 false positives 0/3"
contains "CB22 the read cost is printed" "$OUT" "up to 7 per pair"
check "CB22 columns 1-10 keep their shape in both modes" "$(awk -F'\t' 'NR > 1 { print $1 ":" $2 ":" $3 }' "$MB" | sort)" "$(awk -F'\t' 'NR > 1 { print $1 ":" $2 ":" $3 }' "$CI" | sort)"
WIT="$ILOG/replay-$M12.ci.witness.tsv"
check "CB22 the witness file has one row" "$(nlines "$WIT")" 2
check "CB22 the witness row has b0_source witness" "$(awk -F'\t' 'NR == 2 { print $1 ":" $12 }' "$WIT")" "witness:witness"
contains "CB22 the witness row reaches stdout" "$OUT" "T1 witness row"
check "CB22 a plain ci run leaves no ci-base cache" "$([ -d "$ILOG/ci-base" ] && echo present || echo absent)" absent
check "CB22 replay leaves the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "CB22 replay leaves the anchor object store unchanged" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"
H="$H2"; jruns 3 "$(jrun 6001 completed success "$(iso $((T0 + 700)))" "$(iso $((T0 + 600)))")" "$(jrun 6002 completed success "$(iso $((T0 + 1200)))" "$(iso $((T0 + 950)))")" "$(jrun 6003 completed success "$(iso $((T0 + 1100)))" "$(iso $((T0 + 650)))")" | gput "$(runs_path 1)"
cx replay --b0 ci --witness none --recall off
check "CB22 a run created before and completed after the merge is in progress" "$(awk -F'\t' '$1 == 2 { print $12 }' "$CI")" "merge-base:run-in-progress"
contains "CB22 resolved count after the in-progress run" "$OUT" "ci_base_resolved=1/3"
printf '2\n' > "$GHD/delay"
cx replay --b0 ci --limit 1 --witness none --recall off
check "CB22 column 13 holds the resolver seconds" "$([ "$(awk -F'\t' '$1 == 3 { print $13 }' "$CI")" -ge 2 ] && echo slow)" slow
check "CB22 column 10 covers the resolver" "$([ "$(awk -F'\t' '$1 == 3 { print $10 - $13 }' "$CI")" -ge 0 ] && [ "$(awk -F'\t' '$1 == 3 { print $10 }' "$CI")" -ge 2 ] && echo covers)" covers
rm -f "$GHD/delay"
cx replay --b0 bogus --witness none --recall off
check "CB22 an unknown --b0 exits 2" "$RC" 2

echo "== CB25 the anchor is never written =="
ci_fx
refs_before=$(git -C "$ANCHOR" for-each-ref | cksum)
objs_before=$(git -C "$ANCHOR" count-objects -v | cksum)
cx classify 1 "$H"
cx status 1 "$H"
cx prove 1 "$H"
contains "CB25 the stub log shows the resolver ran" "$(cat "$GHD/calls")" "actions/runs?head_sha=$H"
check "CB25 the anchor refs are identical" "$(git -C "$ANCHOR" for-each-ref | cksum)" "$refs_before"
check "CB25 the anchor object store is identical" "$(git -C "$ANCHOR" count-objects -v | cksum)" "$objs_before"

echo "== CB16g an older B0 that adds no floor suite is still refused =="
caller_edit() { fx_append scripts/x/test-caller.sh '# h'; }
ci_unrel() { fx_append scripts/y/b.sh '# ci base'; }
ci_fx caller_edit ci_unrel b_helperlib
cx prove 1 "$H"; check "CB16g prove" "$(kv result)" PASS
fx_append scripts/y/b.sh '# unrelated after proof'; fx_push_main "unrelated after proof"
cx status 1 "$H"; check "CB16g the record carries with the CI base" "$RC" 0
mv "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')" "$TOP/p1.keep"
cx classify 1 "$H"
check "CB16g the floor is unchanged under the older B0" "$(kv floor)" scripts/x/test-caller.sh
check "CB16g B0 fell back to an ancestor of the record's b0" "$(kv b0)" "$A0"
cx status 1 "$H"
check "CB16g an older B0 is needs-proof although the floor is covered" "$RC" 1
contains "CB16g disposition" "$OUT" "INTERACTION-DISPOSITION needs-proof"
mv "$TOP/p1.keep" "$GHD/$(printf '%s' "$(runs_path 1)" | tr -c 'A-Za-z0-9' '_')"

echo "== INTERACTION_GH is a test seam =="
ci_fx
printf '[url "%s"]\n\tinsteadOf = https://github.com/o/n.git\n' "$ORIGIN" > "$TOP/gh.gitconfig"
git -C "$ANCHOR" remote set-url origin https://github.com/o/n.git
: > "$GHD/calls"
GIT_CONFIG_GLOBAL="$TOP/gh.gitconfig" GH_READ_ENV_ROOT="$TOP" GH_READ_OFF=1 INTERACTION_GH="$GHBIN/gh" GHD="$GHD" hx classify 1 "$H"
git -C "$ANCHOR" remote set-url origin "$ORIGIN"
check "CB-GH an override without HIMMEL_TEST=1 is ignored" "$(kv ci_base)" "unresolved:gh-failed"
check "CB-GH the override stub was never called" "$(nlines "$GHD/calls")" 0

echo "== caller refusal =="
witness_pair
HIMMEL_CONSOLE_LEG=1 hx prove 1 "$H"
check "(auth) a console leg is refused" "$RC" 3
HIMMEL_CONSOLE_RELAY=1 hx prove 1 "$H"
check "(auth) a relay is refused" "$RC" 3

# shellcheck source=../../lib/interaction-call.sh
. "$SRC/scripts/lib/interaction-call.sh"
SRT0=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
isoz() {
  local t=$1 z era doe yoe y doy mp m dd
  z=$(( t / 86400 + 719468 )); era=$(( z / 146097 )); doe=$(( z - era * 146097 ))
  yoe=$(( (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 )); y=$(( yoe + era * 400 ))
  doy=$(( doe - (365 * yoe + yoe / 4 - yoe / 100) )); mp=$(( (5 * doy + 2) / 153 ))
  dd=$(( doy - (153 * mp + 2) / 5 + 1 )); if [ "$mp" -lt 10 ]; then m=$(( mp + 3 )); else m=$(( mp - 9 )); fi
  [ "$m" -gt 2 ] || y=$(( y + 1 ))
  printf '%04d-%02d-%02dT%02d:%02d:%02dZ' "$y" "$m" "$dd" $(( t % 86400 / 3600 )) $(( t % 3600 / 60 )) $(( t % 60 ))
}
SRW0=$(isoz "$SRT0")
SRH="$TOP/srh"; SRL="$SRH/.locks/interaction"; SRG="$SRL/gate.log"; SRS="$SRL/status.log"; SRM="$TOP/sr-merges.tsv"; SRJ="$TOP/sr-prs.json"
SRA="$TOP/sranchor"; git init -q "$SRA"
SRGHB="$TOP/srgh.sh"
printf '#!/bin/sh\n[ ! -e "%s" ] || exit 1\ncat "%s"\n' "$TOP/sr-ghfail" "$SRJ" > "$SRGHB"; chmod +x "$SRGHB"
F1=$(printf '1%.0s' $(seq 1 64)); F2=$(printf '2%.0s' $(seq 1 64)); FS_LIST=scripts/hooks/test-inv.sh
SRN=0; SRE=0; SRCUR=0; EV=""; SRSID=""; SRGAT=0
hh() { printf '%040x' "$1"; }
glw() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tyes\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t0\n' "$(isoz "$1")" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" "$(interaction_reason_category "$9" "${10}")" "${11}" "${12}" "${13}" "${14}" "${15}" "${16}" "${17}" "${18:-0}" >> "$SRG"; }
sr_st() { printf '%s\t%s\t%s\t%s\t%s\tmerge-base\t-\t%s\t%s\t%s\t%s\t%s\t-\t-\tchief\tsweep\t%s\t%s\n' "$(isoz "$1")" "$2" "$3" "$(hh 1)" "$(hh 1)" "$6" "$7" "$(hh 2)" "$8" "$9" "$4" "$5" >> "$SRS"; }
rl() { glw "$1" "$2" "$3" - "$6" "$4" "$5" "$7" "$8" "$9" "${11:--}" - - - - "${10:--}" -; }
sr_sid() { SRN=$((SRN + 1)); SRSID=$(printf '%d.%d.%08x' "$SRT0" "$SRN" "$SRN"); }
sr_gh() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-op}" >> "$SRM"; }
fl_put() { printf '%s\n' "$FS_LIST" > "$SRL/floors/$1"; }
sr_reset() {
  rm -rf "$SRH"; mkdir -p "$SRL/floors"; : > "$SRG"; : > "$SRS"; : > "$SRM"; rm -f "$TOP/sr-ghfail"
  SRN=0; SRE=0; SRCUR=$((SRT0 + 1000))
  glw "$((SRT0 - 100))" sweep old - call 1 "$(hh 1)" - skip - - - - - - - - 0
}
sr_eval() {
  local via=$1 run=$2 pr=$3 head=$4 ck=$5 cls=${6:-DISJOINT} disp=${7:-unrelated} fs=${8:--} res=${9:-pass} rsn=${10:--} ph=${11:-shadow} fl=-
  [ "$fs" = - ] || fl="@$fs"
  sr_sid; SRE=$((SRE + 1)); EV="$run.$SRE"; SRGAT=$((SRCUR + 1))
  sr_st "$SRCUR" "$pr" "$head" "$EV" "$SRSID" "$cls" "$disp" "$fs" "$fl"
  glw "$SRGAT" "$via" "$run" "$EV" "$ck" "$pr" "$head" "$ph" "$res" "$rsn" "$head" - "$cls" "$disp" "$fs" "$SRSID/$cls/$fs" ok
  SRCUR=$((SRCUR + 3))
}
xe() {
  local pr=${XPR:-7000} run=${10:-x$((SRE + 1))}
  SRE=$((SRE + 1)); XEV="$run.$SRE"
  glw "$SRCUR" sweep "$run" "$XEV" "${9:-call}" "$pr" "$(hh "$pr")" "$3" "$1" "$2" "$(hh "$pr")" - "$6" "$7" "$8" "$4" "$5"
  SRCUR=$((SRCUR + 2))
}
sr_sweep() {
  local p=$1 h c
  h=$(hh "$p"); sr_eval sweep "s$p" "$p" "$h" call; c=$((SRGAT + 1))
  rl "$((c + 2))" sweep "s$p" "$p" "$h" outcome - merged - "uncertain@$c" "$h"
  sr_gh "$p" "$((c + 1))" "$h"
}
sr_mog() {
  local p=$1 h t
  h=$(hh "$p"); sr_eval merge-on-green "m$p" "$p" "$h" early; t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" late-tip shadow pass - -
  rl "$((t + 1))" merge-on-green "m$p" "$p" "$h" final shadow pass - -
  rl "$((t + 4))" merge-on-green "m$p" "$p" "$h" outcome - merged - "uncertain@$((t + 2))" "$h"
  sr_gh "$p" "$((t + 3))" "$h"; SRCUR=$((t + 6))
}
sr_pad() { local i; for ((i = 1; i <= $1; i++)); do sr_eval sweep "p$i" "$((9000 + i))" "$(hh $((9000 + i)))" call; done; }
base_fx_build() { local i; sr_reset; for i in $(seq 1 "$1"); do sr_sweep "$((100 + i))"; done; sr_pad "$(( $2 - $1 ))"; }
base_fx() {
  local c="$TOP/fx-$1-$2" v
  if [ -d "$c" ]; then
    rm -rf "$SRH"; cp -R "$c/srh" "$SRH"; cp "$c/merges" "$SRM"; rm -f "$TOP/sr-ghfail"
    . "$c/vars"
  else
    base_fx_build "$1" "$2"
    mkdir "$c"; cp -R "$SRH" "$c/srh"; cp "$SRM" "$c/merges"
    for v in SRN SRE SRCUR EV SRSID SRGAT; do printf '%s=%q\n' "$v" "${!v}"; done > "$c/vars"
  fi
}
sr_run() {
  jq -Rn '[inputs | split("\t") | {number: (.[0] | tonumber), mergedAt: (.[1] | tonumber | todate), headRefOid: .[2], baseRefName: "main", mergedBy: {login: .[3]}}]' < "$SRM" > "$SRJ" # read-sink-ok: a fixture file this suite wrote
  OUT=$(HANDOVER_DIR="$SRH" HIMMEL_INTERACTION_ANCHOR="$SRA" HIMMEL_TEST=1 INTERACTION_NWO=o/n INTERACTION_GH="$SRGHB" bash "$HELPER" shadow-report --since "$SRW0" 2>&1); RC=$?
  VERD=$(printf '%s\n' "$OUT" | tail -n 1)
}
V() { sr_run; check "$1" "$VERD" "$2"; [ "$VERD" = "$2" ] || printf '%s\n' "$OUT" | grep '^INCOMPLETE\|^MISS\|^criterion (c)' | head -n 4 | cut -c1-240; }
gmod() { awk -F'\t' -v OFS='\t' "$2 { $3 } { print }" "$SRG" > "$SRG.new" && mv "$SRG.new" "$SRG"; }
smod() { awk -F'\t' -v OFS='\t' "$1 { $2 } { print }" "$SRS" > "$SRS.new" && mv "$SRS.new" "$SRS"; }
gdel_() { awk -F'\t' "!($1)" "$SRG" > "$SRG.new" && mv "$SRG.new" "$SRG"; }
sdel_() { awk -F'\t' "!($1)" "$SRS" > "$SRS.new" && mv "$SRS.new" "$SRS"; }
mk_call() { SRCUR=$(($4 - 1)); sr_eval "$1" "$2" "$3" "$(hh "$3")" call; }

echo "== CB27 shadow-report cohort and criterion =="
base_fx 30 60
sr_run
check "CB27 clean cohort PASS" "$VERD" "SHADOW PASS"; check "CB27 PASS exit" "$RC" 0
contains "CB27 prints E and D" "$OUT" "E=60 D=60"
contains "CB27 prints shadow merges" "$OUT" "shadow merges: 30"
contains "CB27 prints ungated" "$OUT" "ungated merges: 0"
contains "CB27 prints static-base differences" "$OUT" "static-base differences: 0"
contains "CB27 prints category numerators over E" "$OUT" "category over E: pass 60/60"
contains "CB27 prints category numerators over D" "$OUT" "category over D: pass 60/60"
contains "CB27 prints deciding tip checks" "$OUT" "deciding tip checks: main-moved-at-merge=0"
contains "CB27 prints non-deciding" "$OUT" "non-deciding: moved=0"
contains "CB27 prints evidence counts" "$OUT" "evidence over E: ok=60 none=0 partial=0"
mog_late() {
  local p=$1 disp=$2 h t
  h=$(hh "$p"); sr_eval merge-on-green "m$p" "$p" "$h" early; t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" late-tip shadow moved - -
  SRCUR=$((t + 1)); sr_eval merge-on-green "m$p" "$p" "$h" late INTERACTION "$disp" "$F1" would-refuse needs-proof
  t=$SRCUR
  rl "$t" merge-on-green "m$p" "$p" "$h" final shadow pass - -
  rl "$((t + 4))" merge-on-green "m$p" "$p" "$h" outcome - merged - "uncertain@$((t + 2))" "$h"
  sr_gh "$p" "$((t + 3))" "$h"; SRCUR=$((t + 6))
}
base_fx 29 57; mog_late 400 needs-proof; fl_put "$F1"
V "CB27 early pass, late INTERACTION would-refuse with its own floor" "SHADOW PASS"
contains "CB27 late floor checked, merge count 30" "$OUT" "shadow merges: 30"
base_fx 29 57; mog_late 400 unrelated; fl_put "$F1"
V "CB27 late deciding disposition unrelated is a MISS" "SHADOW MISS"
contains "CB27 (a) 1/E" "$OUT" "criterion (a) merge-or-proof on unrelated: 1/"
base_fx 29 57; mog_late 400 needs-proof
V "CB27 late floor without a floors file is a MISS under (b)" "SHADOW MISS"
base_fx 30 60; h=$(hh 7000); sr_sid; A1=$SRSID; sr_sid; A2=$SRSID; EVX=x1.$((SRE + 1))
sr_st "$SRCUR" 7000 "$h" "$EVX" "$A1" INTERACTION needs-proof "$F1" "@$F1"; sr_st "$SRCUR" 7000 "$h" "$EVX" "$A2" DISJOINT unrelated - -
XPR=7000 xe pass - shadow "$A1/INTERACTION/$F1,$A2/DISJOINT/-" ok DISJOINT unrelated - call x1
V "CB27 two-sid evaluation whose intermediate INTERACTION floor is unrecoverable" "SHADOW MISS"
fl_put "$F1"; V "CB27 the same with its floors file" "SHADOW PASS"
base_fx 30 30; xe would-refuse blocked-retry:gate-timeout shadow - none - - -
V "CB27 pre-status gate-timeout, |D| = 31, MISS" "SHADOW MISS"
contains "CB27 3.2 percent" "$OUT" "1/31 (3.2 %)"
base_fx 30 60; xe would-refuse blocked-retry:gate-timeout shadow - none - - -
V "CB27 pre-status gate-timeout, |D| = 61, PASS" "SHADOW PASS"
contains "CB27 counted under re-run" "$OUT" "re-run 1/61"
partial_fx() {
  base_fx 30 60; sr_sid; PS=$SRSID; XPR=7001
  sr_st "$SRCUR" 7001 "$(hh 7001)" "x2.$((SRE + 1))" "$PS" INTERACTION needs-proof "$F1" "@$F1"
  xe would-refuse blocked-retry:gate-timeout shadow "$PS/INTERACTION/$F1" partial - - - call x2
}
partial_fx; fl_put "$F1"; V "CB27 partial evaluation with a recoverable floor" "SHADOW PASS"
partial_fx; V "CB27 partial evaluation with an unrecoverable floor" "SHADOW MISS"
partial_fx; fl_put "$F1"; sdel_ "\$18 == \"$PS\""; V "CB27 partial evaluation whose completed sid is not in the status log" "SHADOW INCOMPLETE"
base_fx 30 60; rl "$SRCUR" merge-on-green m400 7002 "$(hh 7002)" late-tip unknown refuse gate-unavailable -
V "CB27 late-tip refuse gate-unavailable is a decision under unavailable" "SHADOW PASS"
contains "CB27 unavailable 1/61" "$OUT" "unavailable 1/61"
base_fx 30 60; pm_cb27() { SRCUR=$((SRT0 + 50000)); mk_call pr-merge pm600 600 "$SRCUR"; rl "$((SRGAT + 2))" pr-merge pm600 600 "$(hh 600)" retry-late-tip shadow pass - -; rl "$((SRGAT + 5))" pr-merge pm600 600 "$(hh 600)" outcome - merged - "uncertain@$((SRGAT + 1)),uncertain@$((SRGAT + 3))" "$(hh 600)"; sr_gh 600 "$((SRGAT + 4))" "$(hh 600)"; }
pm_cb27
V "CB27 a pr-merge run's passing retry-late-tip is not in D" "SHADOW PASS"
contains "CB27 D counts only the call" "$OUT" "D=61"
contains "CB27 tip-pass counted separately" "$OUT" "tip-pass=1"
base_fx 30 60; xe would-refuse main-moved-at-merge shadow - - - - - final; xe would-refuse main-moved-at-merge shadow - - - - - final
rl "$SRCUR" merge-on-green m401 7003 "$(hh 7003)" late-tip shadow moved - -; rl "$SRCUR" merge-on-green m401 7003 "$(hh 7003)" retry-late-tip shadow moved - -
V "CB27 two final main-moved-at-merge among |D| = 62 is a MISS" "SHADOW MISS"
contains "CB27 deciding tip checks printed" "$OUT" "main-moved-at-merge=2"
contains "CB27 moved lines counted apart" "$OUT" "moved=2"
contains "CB27 3.2 percent of 62" "$OUT" "2/62 (3.2 %)"
base_fx 30 60; xe would-refuse gate-unavailable unknown - none - - -
V "CB27 unknown-phase evaluation counted under unavailable" "SHADOW PASS"
base_fx 30 60; xe would-refuse gate-unavailable unknown - ok - - -
V "CB27 the same with a forged ok" "SHADOW INCOMPLETE"
base_fx 30 60; glw "$SRCUR" sweep sk - call 7004 "$(hh 7004)" - skip - - - - - - - -
gmod 1 '$3 == "p1" && $5 == "call"' '$20 = 1'
V "CB27 skip and dry lines are in no count" "SHADOW PASS"
contains "CB27 dry excluded from D" "$OUT" "D=59"
base_fx 30 60; gmod 1 '$3 == "s101" && $5 == "call"' '$14 = "ffffffffffffffffffffffffffffffffffffffff"'
V "CB27 a static base different from live is counted, not refused" "SHADOW PASS"
contains "CB27 static-base difference" "$OUT" "static-base differences: 1"
cb27_ev() {
  base_fx 30 60; XPR=7010; local pr=7010 h; h=$(hh 7010)
  case "$1" in
    disagree) xe would-refuse blocked-retry:gate-abnormal:target-disagreement shadow - "$2" - - - ;;
    framing) xe would-refuse blocked-retry:gate-abnormal:framing shadow - "$2" - - - ;;
    phase) sr_sid; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$SRSID" "$2" - - - ;;
    fetch) sr_sid; xe would-refuse blocked-retry:fetch shadow "=$SRSID" ok - - - ;;
    queued) sr_sid; sr_st "$SRCUR" "$pr" "$h" x9.$((SRE + 1)) "$SRSID" INTERACTION needs-proof "$F1" "@$F1"; xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/$F1" "$2" - - - call x9 ;;
    helper) sr_sid; xe would-refuse blocked-retry:helper-missing shadow "$SRSID/DISJOINT/-" "$2" - - - ;;
    passq) sr_sid; xe pass - shadow "~$SRSID/DISJOINT/-,!$SRSID" ok - - - ;;
    cread) xe would-refuse blocked-retry:gate-abnormal:capture-read shadow - missing - - - ;;
    csize) xe would-refuse blocked-retry:gate-abnormal:capture-size shadow - missing - - - ;;
  esac
}
cb27_ev disagree none; V "CB27 target-disagreement, no status (none)" "SHADOW PASS"
cb27_ev framing none; V "CB27 framing, no sid (none)" "SHADOW PASS"
cb27_ev phase partial; V "CB27 phase-mismatch after a started-only status (partial)" "SHADOW PASS"
cb27_ev fetch; V "CB27 fetch refusal ended before classifying (=sid, ok)" "SHADOW PASS"
contains "CB27 fetch counted under re-run" "$OUT" "re-run 1/61"
cb27_ev queued partial; fl_put "$F1"; V "CB27 classified-only INTERACTION floor present" "SHADOW PASS"
cb27_ev queued partial; V "CB27 classified-only INTERACTION floor removed" "SHADOW MISS"
cb27_ev disagree ok; V "CB27 forged ok on target-disagreement" "SHADOW INCOMPLETE"
cb27_ev framing ok; V "CB27 forged ok on framing" "SHADOW INCOMPLETE"
cb27_ev phase ok; V "CB27 forged ok on phase-mismatch" "SHADOW INCOMPLETE"
cb27_ev queued ok; fl_put "$F1"; V "CB27 forged ok on a classified-only partial" "SHADOW INCOMPLETE"
cb27_ev helper none; V "CB27 helper-missing with a sid and none" "SHADOW INCOMPLETE"
cb27_ev passq; V "CB27 pass with ~ and ! entries and ok" "SHADOW INCOMPLETE"
cb27_ev cread; V "CB27 capture-read (missing) is never none" "SHADOW INCOMPLETE"
cb27_ev csize; V "CB27 capture-size (missing)" "SHADOW INCOMPLETE"
base_fx 30 60; sr_sid; XPR=7011; sr_st "$SRCUR" 7011 "$(hh 7011)" "x1.$((SRE + 1))" "$SRSID" INTERACTION needs-proof - -
xe would-refuse needs-proof shadow "$SRSID/INTERACTION/-" ok INTERACTION needs-proof - call x1
V "CB27 empty INTERACTION floor needs no floors file" "SHADOW PASS"
base_fx 30 60; sr_sid; XPR=7011; xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/-" partial - - - call x1
V "CB27 classified-only empty floor with no status line" "SHADOW PASS"
base_fx 30 60; sr_sid; XPR=7011; sr_st "$SRCUR" 7011 "$(hh 7011)" "x1.$((SRE + 1))" "$SRSID" INTERACTION needs-proof "$F1" "@$F1"
xe would-refuse blocked-retry:gate-timeout shadow "~$SRSID/INTERACTION/-" partial - - - call x1
V "CB27 empty floor entry whose status line has a hash" "SHADOW INCOMPLETE"

echo "== SR1 shadow-report over a refused base check =="
sr_stopped() {
  local p=$1 h
  h=$(hh "$p"); sr_eval sweep "s$p" "$p" "$h" call
  rl "$((SRGAT + 1))" sweep "s$p" "$p" "$h" outcome - not-merged interaction-refused - -
}
sr_retry_refused() {
  local p=$1 verdicts=${2:-} h c
  h=$(hh "$p"); sr_eval pr-merge "pm$p" "$p" "$h" call; c=$((SRGAT + 1))
  rl "$((c + 2))" pr-merge "pm$p" "$p" "$h" outcome - merged - "${verdicts:-uncertain@$c}" "$h"
  sr_gh "$p" "$((c + 1))" "$h"
}
base_fx 30 60; sr_stopped 7100
V "SR1 a stopped sweep run" "SHADOW PASS"
check "SR1 a stopped sweep run gives no INCOMPLETE line" "$(grep -c INCOMPLETE <<< "$OUT")" 0
base_fx 30 60; sr_stopped 7100; sr_eval sweep t7100 7100 "$(hh 7100)" call
rl "$((SRGAT + 3))" sweep t7100 7100 "$(hh 7100)" outcome - merged - "uncertain@$((SRGAT + 1))" "$(hh 7100)"; sr_gh 7100 "$((SRGAT + 2))" "$(hh 7100)"
V "SR1 a stopped sweep run and a later run that merged" "SHADOW PASS"
check "SR1 the later merge gives no INCOMPLETE line" "$(grep -c INCOMPLETE <<< "$OUT")" 0
base_fx 30 60; sr_retry_refused 7200
V "SR1 a refused retry after attempt 1 merged despite HTTP 502" "SHADOW PASS"
check "SR1 the refused retry gives no INCOMPLETE line" "$(grep -c INCOMPLETE <<< "$OUT")" 0
base_fx 30 60; sr_retry_refused 7200 -,-
V "SR1 control: the same run with no command on record" "SHADOW INCOMPLETE"

echo "== CB28 reason categories =="
cat28() { check "CB28 $1 / $2 -> $3" "$(interaction_reason_category "$1" "$2")" "$3"; }
cat28 pass - pass; cat28 skip - pass; cat28 merged - pass; cat28 moved - moved
cat28 not-merged policy-refused outcome; cat28 unconfirmed merge-state-query-failed outcome
cat28 refuse gate-unavailable unavailable; cat28 would-refuse gate-unavailable unavailable
for r in blocked-retry blocked-retry:gate-timeout blocked-retry:gate-abnormal:framing blocked-retry:gate-abnormal:target-disagreement blocked-retry:target-unknown blocked-retry:timeout-tool-missing blocked-retry:helper-missing blocked-retry:status-7 blocked-retry:fetch main-moving main-moved-at-merge blocked-retry:tip-unreadable no-validated-tip; do cat28 would-refuse "$r" re-run; done
for r in needs-proof interaction proof fail conflict blocked-budget blocked-env blocked-structural unproven:proof-mismatch blocked-retryx; do cat28 would-refuse "$r" merge-or-proof; done
cat28 would-refuse bogus unrecognized
base_fx 30 46
sr_sid; S1_=$SRSID; sr_sid; S2_=$SRSID; XPR=7020; sr_st "$SRCUR" 7020 "$(hh 7020)" "x1.$((SRE + 1))" "$S1_" DISJOINT unrelated - -; sr_st "$SRCUR" 7020 "$(hh 7020)" "x1.$((SRE + 1))" "$S2_" DISJOINT unrelated - -
xe would-refuse main-moving shadow "$S1_/DISJOINT/-,$S2_/DISJOINT/-" ok DISJOINT unrelated - call x1
xe would-refuse blocked-retry:gate-timeout shadow - none - - -
xe would-refuse main-moved-at-merge shadow - - - - - final
xe would-refuse gate-unavailable unknown - none - - -
V "CB28 |D| = 50 with four non-pass lines is a MISS" "SHADOW MISS"
contains "CB28 re-run 3/50" "$OUT" "re-run 3/50"
contains "CB28 unavailable 1/50" "$OUT" "unavailable 1/50"
contains "CB28 8 percent" "$OUT" "4/50 (8.0 %)"
xe would-refuse bogus shadow - none - - -
V "CB28 an unrecognized reason is INCOMPLETE, not a MISS" "SHADOW INCOMPLETE"; check "CB28 incomplete exit" "$RC" 2

echo "== CB29 shadow-report gaps =="
base_fx 31 60; V "CB29 base fixture passes" "SHADOW PASS"; check "CB29 base 31 merges" "$(printf '%s\n' "$OUT" | grep -c '^shadow merges: 31$')" 1
base_fx 31 60; sdel_ "\$18 == \"$(printf '%d.%d.%08x' "$SRT0" 1 1)\""; V "CB29 (a) an evaluation's status line removed" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$9 = "needs-proof"'; V "CB29 (c) status disposition differs from field 16" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$8 = "INTERACTION"'; V "CB29 (c) status class differs from field 15" "SHADOW INCOMPLETE"
base_fx 31 60; smod '$17 == "s101.1"' '$11 = "'"$F2"'"'; V "CB29 (c) status floor hash differs" "SHADOW INCOMPLETE"
base_fx 31 60; sr_sid; sr_st "$SRCUR" 101 "$(hh 101)" s101.1 "$SRSID" DISJOINT unrelated - -; V "CB29 (d) a status line with a sid not in field 18" "SHADOW INCOMPLETE"
base_fx 31 60; printf '%s\n' "$(sed -n 1p "$SRS")" >> "$SRS"; V "CB29 (d) a sid occurring twice" "SHADOW INCOMPLETE"
base_fx 30 60; h=$(hh 7030); sr_sid; D1=$SRSID; sr_sid; D2=$SRSID; sr_sweep 131
sr_st "$SRCUR" 7030 "$h" "x1.$((SRE + 1))" "$D1" DISJOINT unrelated - -; sr_st "$SRCUR" 7030 "$h" "x1.$((SRE + 1))" "$D2" DISJOINT unrelated - -
XPR=7030 xe pass - shadow "$D1/DISJOINT/-,$D2/DISJOINT/-" ok DISJOINT unrelated - call x1
V "CB29 (d) two sids in one second reconcile cleanly" "SHADOW PASS"
base_fx 31 60; xe would-refuse needs-proof shadow - missing - - -; V "CB29 (e) evidence missing" "SHADOW INCOMPLETE"
base_fx 31 60; xe would-refuse needs-proof shadow - mismatch - - -; V "CB29 (e) evidence mismatch" "SHADOW INCOMPLETE"
base_fx 30 60; h=$(hh 701); sr_eval merge-on-green m701 701 "$h" early; t=$SRCUR
rl "$t" merge-on-green m701 701 "$h" final shadow pass - -; rl "$((t + 3))" merge-on-green m701 701 "$h" outcome - merged - "uncertain@$((t + 1))" "$h"; sr_gh 701 "$((t + 2))" "$h"
V "CB29 (f) early final outcome has no late step" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$13 = "'"$(hh 999)"'"'; V "CB29 (g) outcome head differs from headRefOid" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$1 = "2026-12-01T00:00:01Z"'; V "CB29 (g) outcome precedes mergedAt" "SHADOW INCOMPLETE"
base_fx 31 60; awk -F'\t' '$5 == "outcome" && $6 == 101' "$SRG" > "$SRG.dup"; cat "$SRG.dup" >> "$SRG"; V "CB29 (g) two outcome merged lines" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "unconfirmed"; $11 = "open"; $12 = "outcome"; $13 = "-"'; V "CB29 (h2) outcome unconfirmed, merged later by the operator" "SHADOW INCOMPLETE"
base_fx 31 60; gdel_ '$5 == "outcome" && $6 == 101'; V "CB29 (h) no outcome line, matching merge" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "not-merged"; $11 = "refused"; $12 = "outcome"; $13 = "-"; $18 = "rejected@1"'; V "CB29 (h7) both rejected, then an operator merge, is ungated" "SHADOW PASS"
contains "CB29 (h7) one ungated merge" "$OUT" "ungated merges: 1"
base_fx 31 60; gmod 1 '$5 == "outcome" && $6 == 101' '$10 = "not-merged"; $11 = "policy-refused"; $12 = "outcome"; $13 = "-"'; V "CB29 (i) not-merged policy-refused is ungated" "SHADOW PASS"
contains "CB29 (i) listed with mergedBy and reason" "$OUT" "mergedBy op not-merged: policy-refused"
pmc() {
  base_fx 31 60; local T=$((SRT0 + 20000)) h; h=$(hh 510)
  mk_call pr-merge r510 510 "$T"
  rl "$((T + 4))" pr-merge r510 510 "$h" retry-late-tip shadow pass - -
  rl "$4" pr-merge r510 510 "$h" outcome - merged - "$1" "$h"
  sr_gh 510 "$2" "$h"
}
T=$((SRT0 + 20000))
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4a) credited to the first command, PASS kept" "SHADOW PASS"
pmc "rejected@$((T + 1)),uncertain@$((T + 7))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4b) the only command before mergedAt was rejected" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T - 5))" x "$((T + 9))"; V "CB29 (h4c) every command after mergedAt" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$((T + 7))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4d) credited to the retry-late-tip command" "SHADOW PASS"
pmc "uncertain@$((T + 1))" "$((T + 3))" x "$((T + 9))"; V "CB29 (h4e) one verdict for two permitting validations" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 7)),uncertain@$((T + 1))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4e) start times out of order" "SHADOW INCOMPLETE"
pmc "uncertain@$((T - 3)),uncertain@$((T + 7))" "$((T + 9))" x "$((T + 10))"; V "CB29 (h4e) a command before its permitting validation" "SHADOW INCOMPLETE"
M=$((T + 5))
pmc "rejected@$M,uncertain@$M" "$M" x "$((M + 2))"; V "CB29 (h9a) two tied commands" "SHADOW INCOMPLETE"
pmc "uncertain@$M,rejected@$M" "$M" x "$((M + 2))"; V "CB29 (h9b) two tied commands, reversed" "SHADOW INCOMPLETE"
pmc "uncertain@$((T + 1)),uncertain@$M" "$M" x "$((M + 2))"; V "CB29 (h9c) a tied command after an earlier one" "SHADOW INCOMPLETE"
pmc "uncertain@$M,uncertain@$((M + 3))" "$M" x "$((M + 5))"; V "CB29 (h9e) the first tied command is credited" "SHADOW PASS"
swc() {
  base_fx 31 60; local h; h=$(hh 520); mk_call sweep s520 520 "$T"
  [ "$3" = none ] || rl "$3" sweep s520 520 "$h" outcome - merged - "$1" "$h"
  sr_gh 520 "$2" "$h"
}
swc "uncertain@$((T + 1))" "$((T + 1))" "$((T + 4))"; V "CB29 (h9d) a lone tied command is a shadow merge" "SHADOW PASS"
swc "rejected@$((T + 1))" "$((T + 1))" "$((T + 4))"; V "CB29 (h9f) a lone tied rejected command" "SHADOW INCOMPLETE"
swc x "$T" none; V "CB29 (h10) a permitting call at mergedAt with no receipt" "SHADOW INCOMPLETE"
swc x "$((T - 5))" none; V "CB29 (n) permitting validation after mergedAt and no receipt is ungated" "SHADOW PASS"
base_fx 31 60; sr_gh 530 "$((T + 1))" "$(hh 530)"; V "CB29 (n) a merged PR with no station line is ungated" "SHADOW PASS"
contains "CB29 (n) listed" "$OUT" "ungated PR 530"
base_fx 31 60; mk_call pr-merge r540 540 "$T"; XPR=540 xe refuse gate-unavailable unknown - none - - - retry-late r540
rl "$((T + 6))" pr-merge r540 540 "$(hh 540)" outcome - merged - "uncertain@$((T + 1))" "$(hh 540)"; sr_gh 540 "$((T + 3))" "$(hh 540)"
V "CB29 (h8) a refused retry-late after a permitted call, credited to the call" "SHADOW PASS"
contains "CB29 (h8) 32 shadow merges" "$OUT" "shadow merges: 32"
base_fx 31 60; mk_call pr-merge r541 541 "$T"; XPR=541 xe refuse gate-unavailable unknown - none - - - retry-late r541; sr_gh 541 "$((T + 3))" "$(hh 541)"
V "CB29 (h6) a lost receipt after a permitted call and a refused second check" "SHADOW INCOMPLETE"
base_fx 31 60; mk_call pr-merge r542 542 "$T"; h=$(hh 542)
SRCUR=$((T + 5)); sr_eval pr-merge r542 542 "$h" retry-late; rl "$((T + 10))" pr-merge r542 542 "$h" outcome - merged - "uncertain@$((T + 1)),uncertain@$((T + 7))" "$h"; sr_gh 542 "$((T + 9))" "$h"
V "CB29 (j) call retry-late outcome counts once" "SHADOW PASS"
base_fx 31 60; mk_call pr-merge r543 543 "$T"; h=$(hh 543); rl "$((T + 4))" pr-merge r543 543 "$h" retry-late-tip shadow moved - -
SRCUR=$((T + 4)); sr_eval pr-merge r543 543 "$h" retry-late; rl "$((T + 10))" pr-merge r543 543 "$h" outcome - merged - "uncertain@$((T + 1)),uncertain@$((T + 7))" "$h"; sr_gh 543 "$((T + 9))" "$h"
V "CB29 (j) the pr-merge second-attempt form call retry-late-tip retry-late outcome" "SHADOW PASS"
mog_retry() {
  base_fx 31 60; local p=550 h t; h=$(hh 550); sr_eval merge-on-green m550 550 "$h" early; t=$SRCUR
  rl "$t" merge-on-green m550 550 "$h" late-tip shadow pass - -; rl "$((t + 1))" merge-on-green m550 550 "$h" final shadow pass - -
  rl "$((t + 3))" merge-on-green m550 550 "$h" retry-late-tip shadow moved - -; SRCUR=$((t + 4)); sr_eval merge-on-green m550 550 "$h" retry-late; t=$SRCUR
  rl "$t" merge-on-green m550 550 "$h" retry-final shadow pass - -
  rl "$((t + 5))" merge-on-green m550 550 "$h" outcome - merged - "uncertain@$((t - 3)),uncertain@$((t + 2))" "$h"; sr_gh 550 "$((t + 4))" "$h"
}
mog_retry; V "CB29 (k) a merge-on-green retry run counts once" "SHADOW PASS"
contains "CB29 (k) 32 shadow merges" "$OUT" "shadow merges: 32"
base_fx 31 60; gmod 1 '$3 == "s101" && $5 == "call"' '$8 = "enforce"'; V "CB29 (l) a decision with phase enforce" "SHADOW INCOMPLETE"
base_fx 31 60; gmod 1 '$3 == "s101" && $5 == "call"' '$8 = "-"'; V "CB29 (l) a call line with phase - and result pass" "SHADOW INCOMPLETE"
base_fx 31 60; printf 'junk\tline\n' >> "$SRG"; V "CB29 (o) a malformed gate line" "SHADOW INCOMPLETE"
base_fx 31 60; : > "$TOP/sr-ghfail"; V "CB29 (o) a failed GitHub read" "SHADOW INCOMPLETE"; rm -f "$TOP/sr-ghfail"
base_fx 31 60; gdel_ '$3 == "old"'; V "CB29 (m) the earliest retained line is later than W0" "SHADOW INCOMPLETE"
rot() {
  base_fx 31 60; GEN="gate.log.20261130T000000Z"; mv "$SRG" "$SRL/$GEN"
  printf '# prev=%s lines=%s sha256=%s\n' "$GEN" "$(wc -l < "$SRL/$GEN" | tr -d ' ')" "$(sha_in < "$SRL/$GEN")" > "$SRG"
}
rot; V "CB29 (m) a valid generation chain passes" "SHADOW PASS"
rot; printf 'x\n' >> "$SRL/$GEN"; V "CB29 (m) a generation whose hash differs" "SHADOW INCOMPLETE"
rot; rm -f "$SRL/$GEN"; V "CB29 (m) a missing generation" "SHADOW INCOMPLETE"
base_fx 29 60; V "CB29 (p) 29 shadow merges is a MISS on count" "SHADOW MISS"
r_fx() { base_fx 31 60; XPR=7040; RH=$(hh 7040); sr_sid; RS=$SRSID; }
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" INTERACTION needs-proof "$F1" "$FS_LIST"; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1
V "CB29 (r1) classified-only with a matching status line" "SHADOW PASS"
r_fx; fl_put "$F1"; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r2) classified-only, no status line, floors file" "SHADOW PASS"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r2) the floors file removed is a MISS" "SHADOW MISS"
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$RS" partial - - - call x1; V "CB29 (r3) a status line for a started-only sid" "SHADOW INCOMPLETE"
r_fx; fl_put "$F1"; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:gate-timeout shadow "~$RS/INTERACTION/$F1" partial - - - call x1; V "CB29 (r3) a classified-only sid whose status line has another class" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:gate-abnormal:phase-mismatch shadow "!$RS" partial - - - call x1; V "CB29 (r4) a started-only sid with no status line" "SHADOW PASS"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "?$RS" missing - - - call x1; V "CB29 (r5) a classifying sid, missing" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:gate-timeout shadow "?$RS" partial - - - call x1; V "CB29 (r5) a classifying sid forged partial" "SHADOW INCOMPLETE"
r_fx; sr_st "$SRCUR" 7040 "$RH" "nowhere.1" "$RS" DISJOINT unrelated - -; V "CB29 (r5) an orphan status-log line" "SHADOW INCOMPLETE"
r_fx; fl_put "$F1"; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe pass - shadow "$RS/INTERACTION/$F1" ok INTERACTION needs-proof "$F1" call x1; V "CB29 (r6) a completed entry whose status line has another class" "SHADOW INCOMPLETE"
r_fx; sr_st "$SRCUR" 7040 "$RH" "x1.$((SRE + 1))" "$RS" DISJOINT unrelated - -; xe would-refuse blocked-retry:fetch shadow "=$RS" ok - - - call x1; V "CB29 (r7) =sid with a status line" "SHADOW INCOMPLETE"
r_fx; xe would-refuse blocked-retry:fetch shadow "=$RS" ok - - - call x1; V "CB29 (r7) =sid with no status line" "SHADOW PASS"
base_fx 40 80; V "CB29 (q) 40 clean merges, |D| = 80" "SHADOW PASS"
base_fx 40 80; sdel_ "\$18 == \"$(printf '%d.%d.%08x' "$SRT0" 1 1)\""; V "CB29 (q) one lost status line in a large cohort" "SHADOW INCOMPLETE"
base_fx 40 80; gdel_ '$5 == "outcome" && $6 == 102'; V "CB29 (q) one lost receipt in a large cohort" "SHADOW INCOMPLETE"

echo "== CB24 real status through the real gate through interaction_call =="
REAL_GIT24=$(command -v git); SHIM24="$TOP/shim24"; mkdir -p "$SHIM24"
export REAL_GIT24 MODE24="$TOP/mode24" ADV24="$TOP/adv24.sh" RO24="$TOP/ro24"
cat > "$SHIM24/git" <<'EOS'
#!/bin/sh
mode=$(cat "$MODE24" 2> /dev/null)
for a in "$@"; do
  case "$a" in
    fetch) [ "$mode" != fetch-fail ] || exit 1 ;;
    refs/heads/main)
      case "$mode" in
        ls-fail) exit 1 ;;
        advance|advance-ro)
          if [ ! -e "$MODE24.done" ]; then
            : > "$MODE24.done"; sh "$ADV24"
            [ "$mode" != advance-ro ] || chmod a-w "$(cat "$RO24")" # read-sink-ok: a fixture file this suite wrote
          fi ;;
      esac ;;
  esac
done
exec "$REAL_GIT24" "$@"
EOS
chmod +x "$SHIM24/git"
printf '#!/bin/sh\nexit 1\n' > "$TOP/gh-fail24.sh"; chmod +x "$TOP/gh-fail24.sh"
cb24_fx() {
  local f
  fx_new
  mkdir -p "$SEED/scripts/lib" "$SEED/scripts/handover/chief-kit"
  for f in git-clean himmel-tmp timeout-bin handover-path interaction-gate interaction-call gh-read; do cp "$SRC/scripts/lib/$f.sh" "$SEED/scripts/lib/"; done
  : > "$SEED/scripts/handover/chief-kit/chief-wait.sh"
  fx_seal
  fx_co pr1
  case "$1" in
    disjoint) fx_append scripts/x/other.sh '# h'; fx_pr 1; fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh" ;;
    interaction) inv_h; fx_pr 1; fx_main; inv_m; fx_push_main "main adds b" ;;
    twostep) inv_h; fx_pr 1; fx_main; fx_append scripts/y/b.sh '# b'; fx_push_main "main edits b.sh" ;;
  esac
  git -C "$ANCHOR" remote set-url origin https://github.com/o/n.git
  printf '[url "%s"]\n\tinsteadOf = https://github.com/o/n.git\n' "$ORIGIN" > "$TOP/gh24.gitconfig"
  printf '#!/bin/sh\nsed -i.bak "s/^:; echo spacer8.*/&\\nROW b/" "%s/scripts/hooks/test-inv.sh"; rm -f "%s/scripts/hooks/test-inv.sh.bak"\n"%s" -C "%s" add -A\n"%s" -C "%s" commit -q -m adv\n"%s" -C "%s" push -q origin HEAD:main\n"%s" -C "%s" pull -q --ff-only\n' \
    "$SEED" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$SEED" "$REAL_GIT24" "$ANCHOR" > "$ADV24"
  : > "$MODE24"; rm -f "$MODE24.done"
}
cb24_env() {
  export GIT_CONFIG_GLOBAL="$TOP/gh24.gitconfig" HIMMEL_INTERACTION_ANCHOR="$ANCHOR" HIMMEL_TEST=1 INTERACTION_GH="$TOP/gh-fail24.sh" HANDOVER_DIR="$SRH"
  sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$1/" "$ANCHOR/scripts/lib/interaction-gate.sh"; rm -f "$ANCHOR/scripts/lib/interaction-gate.sh.bak"
  . "$ANCHOR/scripts/lib/interaction-call.sh"
}
cb24_end() { export GIT_CONFIG_GLOBAL=/dev/null HANDOVER_DIR="$TOP/handover"; unset HIMMEL_INTERACTION_ANCHOR HIMMEL_TEST INTERACTION_GH; chmod -R u+w "$SRH" 2> /dev/null; }
g24() { awk -F'\t' -v f="$1" 'END { print $f }' "$SRG"; }
cb24_call() {
  CB24N=$((CB24N + 1)); CB24RUN="1700000000.$CB24N"
  PATH="$SHIM24:$PATH" interaction_call sweep "$CB24RUN" call o/n 1 "$H" main 25 2> "$TOP/err24"; CB24RC=$?
}
cb24_merge() {
  local c; c=$(date +%s)
  interaction_receipt sweep "$CB24RUN" 1 "$H" "uncertain@$c" merged "" "$H"
  sr_gh 1 "$c" "$H" op
}
CB24N=0
cb24_fx disjoint; base_fx 29 59; cb24_env shadow
refs24=$(git -C "$ANCHOR" for-each-ref); objs24=$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')
cb24_call
check "CB24 unrelated rc" "$CB24RC" 0; check "CB24 unrelated result" "$IC_RESULT" pass
check "CB24 unrelated live is 40 hex" "$(printf '%s' "$IC_LIVE" | grep -cE '^[0-9a-f]{40}$')" 1
check "CB24 unrelated fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "DISJOINT unrelated -"
check "CB24 unrelated one sid" "$(g24 18 | grep -c ,)" 0
check "CB24 unrelated the sid is on exactly one status line" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
check "CB24 unrelated evidence" "$(g24 19)" ok
cb24_merge; V "CB24 unrelated, with its merge, over a clean cohort" "SHADOW PASS"
check "CB25 CB24 call and report leave the anchor refs unchanged" "$(git -C "$ANCHOR" for-each-ref)" "$refs24"
check "CB25 CB24 call and report leave the anchor objects unchanged" "$(git -C "$ANCHOR" count-objects -v | sed -n '/^count:/p;/^in-pack:/p')" "$objs24"
cb24_end

cb24_fx interaction; base_fx 29 59; cb24_end; cb24_env shadow; hx prove 1 "$H"
cb24_call
check "CB24 material shadow rc" "$CB24RC" 0; check "CB24 material shadow result" "$IC_RESULT" would-refuse; check "CB24 material reason" "$IC_REASON" fail
check "CB24 material fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "INTERACTION material $FSHA"; check "CB24 material evidence" "$(g24 19)" ok
sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=enforce/" "$ANCHOR/scripts/lib/interaction-gate.sh"; rm -f "$ANCHOR/scripts/lib/interaction-gate.sh.bak"
cb24_call
check "CB24 material enforce rc" "$CB24RC" 30; check "CB24 material enforce result" "$IC_RESULT" refuse
cb24_end

cb24_two() {
  cb24_fx twostep; base_fx "$1" 59; cb24_env shadow
  printf '%s\n' "$SRS" > "$RO24"
  printf '%s\n' "$2" > "$MODE24"
  cb24_call
}
cb24_two 29 advance
check "CB24 two-status result" "$IC_RESULT" would-refuse; check "CB24 two-status reason" "$IC_REASON" interaction
check "CB24 two-status lists two sids" "$(g24 18 | tr ',' '\n' | grep -c .)" 2
check "CB24 two-status deciding fields" "$(g24 15) $(g24 16)" "INTERACTION needs-proof"
check "CB24 two-status evidence" "$(g24 19)" ok
SID_A=$(g24 18 | cut -d, -f1 | cut -d/ -f1); SID_B=$(g24 18 | cut -d, -f2 | cut -d/ -f1)
check "CB24 two-status first record differs" "$(awk -F'\t' -v s="$SID_A" '$18 == s { print $8 " " $9 }' "$SRS")" "DISJOINT unrelated"
check "CB24 two-status second record" "$(awk -F'\t' -v s="$SID_B" '$18 == s { print $8 " " $9 " " $11 }' "$SRS")" "INTERACTION needs-proof $(g24 17)"
CTRL24="$IC_RESULT $CB24RC $(g24 15) $(g24 16) $(g24 17) $(g24 19)"
cb24_merge; V "CB24 two-status evaluation over a clean cohort" "SHADOW PASS"
cb24_end
cb24_two 30 advance-ro
check "CB24 read-only second append: same outcome and deciding fields" "$IC_RESULT $CB24RC $(g24 15) $(g24 16) $(g24 17) $(g24 19)" "$CTRL24"
check "CB24 read-only second append: both sids listed" "$(g24 18 | tr ',' '\n' | grep -c .)" 2
check "CB24 read-only second append: only the first record" "$(grep -c . "$SRS")" 60
cb24_merge; V "CB24 read-only second append makes the report INCOMPLETE" "SHADOW INCOMPLETE"
cb24_end

cb24_one() {
  cb24_fx disjoint; base_fx 29 59
  [ "$1" != head-moved ] || { OLDH=$H; fx_co pr1b; fx_append scripts/x/other.sh '# again'; fx_pr 1; H=$OLDH; }
  cb24_env shadow; printf '%s\n' "$1" > "$MODE24"
  cb24_call
}
cb24_one fetch-fail
check "CB24 f1 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f1 sid is =<sid>" "$(g24 18 | cut -c1)" "="
check "CB24 f1 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "- - -"; check "CB24 f1 evidence" "$(g24 19)" ok
check "CB24 f1 no status line for the sid" "$(grep -c "$(g24 18 | cut -c2-)" "$SRS")" 0
check "CB24 f1 no floors file" "$(find "$SRL/floors" -type f | wc -l | tr -d ' ')" 0
cb24_merge; V "CB24 f1 over a clean cohort" "SHADOW PASS"; contains "CB24 f1 counted under re-run" "$OUT" "re-run 1/60"
sr_st "$SRCUR" 1 "$H" "$CB24RUN.1" "$(g24 18 | cut -c2-)" DISJOINT unrelated - -; V "CB24 f1 with a forged status line" "SHADOW INCOMPLETE"
cb24_end
cb24_one ls-fail
check "CB24 f2 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f2 sid" "$(g24 18 | cut -d/ -f2-)" "DISJOINT/-"
check "CB24 f2 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "DISJOINT unrelated -"; check "CB24 f2 evidence" "$(g24 19)" ok
check "CB24 f2 one status line for the sid" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
cb24_merge; V "CB24 f2 over a clean cohort" "SHADOW PASS"; contains "CB24 f2 counted under re-run" "$OUT" "re-run 1/60"
cb24_end
cb24_one head-moved
check "CB24 f3 reason" "$IC_REASON" blocked-retry:fetch; check "CB24 f3 sid" "$(g24 18 | cut -d/ -f2-)" "UNKNOWN/-"
check "CB24 f3 fields 15-17" "$(g24 15) $(g24 16) $(g24 17)" "UNKNOWN unproven:blocked-retry:fetch -"; check "CB24 f3 evidence" "$(g24 19)" ok
check "CB24 f3 one status line, class UNKNOWN" "$(grep -c "$(g24 18 | cut -d/ -f1)" "$SRS")" 1
check "CB24 f3 status line disposition" "$(awk -F'\t' 'END { print $8 " " $9 }' "$SRS")" "UNKNOWN unproven:blocked-retry:fetch"
cb24_merge; V "CB24 f3 over a clean cohort" "SHADOW PASS"; contains "CB24 f3 counted under re-run" "$OUT" "re-run 1/60"
cb24_end

echo
[ "$fails" -eq 0 ] && { echo "OK: all cases passed"; exit 0; }
echo "FAIL: $fails case(s) failed"; exit 1
