#!/usr/bin/env bash
# scripts/ci/test-ship-loop-measure.sh — rows M1-M38 for scripts/ci/ship-loop-measure.py (slice S0 of the ship-loop gate graph).
#
# Rows M1-M23 run the script with --bundle over scripts/ci/fixtures/ship-loop-measure/bundle
# (PRs 9001-9006) with a `gh` stub first on PATH that records a call and exits 99, so
# row M18 can assert the bundle path never reached GitHub. Rows M24-M38 are live-mode
# probes beside the bundle. SLM_SCRIPT points the suite at a scratch copy of the script
# (the negative-control run).
#
#   M1   9001: two strict NO-GO-then-CI round trips            M13  9005: a merge-forward head is no round trip
#   M2   9003: 2 red and 1 superseded                          M14  cancellations 89 s / 91 s apart: superseded / red
#   M3   READY resolution inside and outside the window        M15  run-hours on NO-GO'd heads
#   M4   a `delta: no-op` record is no verdict                 M16  G1 round time and finding rate
#   M5   a go-pr-* record is no judge verdict                  M17  --tsv
#   M6   a verdict more than 6 h after its request has no J    M18  the gh stub was never called
#   M7   9004: a NO-GO with no later head is same-head         M19  NO-GO to next green, median
#   M8   adoption                                              M20  first READY to merge, median
#   M9   non-test merged lines after the newest judged head    M21  the next-push hold replay
#   M10  verdicts per PR, and the regime cut                   M22  the catch rate
#   M11  the shared-red share (24 h, not 30 h)                 M23  heavy-job runner minutes and the gate's idle minutes
#   M12  --next 2 --after <sha>
#
# Platform guard: bash 3.2-safe; needs python3 only.
# Usage: bash scripts/ci/test-ship-loop-measure.sh
# Exit codes: 0 all rows passed; 1 at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="${SLM_SCRIPT:-$ROOT/scripts/ci/ship-loop-measure.py}"
FIX="$ROOT/scripts/ci/fixtures/ship-loop-measure/bundle"
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/himmel-tmp.sh"
WORK="$(himmel_tmp_mkdir ship-loop-measure)" || { echo "FAIL setup: no himmel_tmp dir"; exit 1; }
trap 'rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
GHLOG="$WORK/gh-called"
mkdir -p "$STUB"
printf '#!/bin/sh\necho "$@" >> "%s"\nexit 99\n' "$GHLOG" > "$STUB/gh"
chmod +x "$STUB/gh"
[ -x "$STUB/gh" ] || { echo "FAIL setup: no gh stub"; exit 1; }

PASS=0
FAILN=0
ok()   { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAILN=$((FAILN + 1)); echo "FAIL $1 :: $2"; }
has() {
  if grep -Eq -- "$3" "$2" 2>/dev/null; then ok "$1"; else fail "$1" "no line matching: $3"; fi
}

measure() { PATH="$STUB:$PATH" python3 -I "$SCRIPT" "$@"; }

WIN="2026-11-26T00:00Z..2026-11-28T00:00Z"
ALL="$WORK/all.out"
measure --window "$WIN" --bundle "$FIX" > "$ALL" 2> "$WORK/all.err"
echo "all-window run rc=$? ($(wc -l < "$ALL" | tr -d ' ') lines)"

has "M1 9001 has 2 strict round trips" "$ALL" '^PR 9001 .* rt_strict=2( |$)'
has "M2 9003 counts 2 red" "$ALL" '^PR 9003 .* red=2( |$)'
has "M2 9003 counts 1 superseded" "$ALL" '^PR 9003 .* superseded=1( |$)'
has "M3 READY inside the window (9001, +2 min after green)" "$ALL" '^PR 9001 .* first_ready=2026-11-26T10:56:00\+00:00( |$)'
has "M3 READY 3 min before green is inside the 10 min lead (9002)" "$ALL" '^PR 9002 .* first_ready=2026-11-26T09:20:00\+00:00( |$)'
has "M3 READY 15 min before green resolves a day later (9003)" "$ALL" '^PR 9003 .* first_ready=2026-11-27T13:05:00\+00:00( |$)'
has "M3 READY on a PR that never went green does not resolve (9004)" "$ALL" '^PR 9004 .* first_ready=None( |$)'
has "M4 a no-op record is not a verdict (9004 verdicts=1)" "$ALL" '^PR 9004 .* verdicts=1( |$)'
has "M5 a go-pr record is not a judge verdict (9001 verdicts=3)" "$ALL" '^PR 9001 .* verdicts=3( |$)'
has "M6 a verdict 12 h after its request has no J" "$ALL" '^D10 J n=3 median=20.00 p90=22.00 mean=14.33$'
has "M7 9004 NO-GO with no later head is same-head" "$ALL" '^PR 9004 .* same_head=1 rt_strict=0 rt_loose=0( |$)'
has "M8 adoption: a row whose suites all deferred does not count" "$ALL" '^D10 adoption reaching=4 adopted=3 share_pct=75.0$'
has "M9 non-test merged lines after the newest judged head" "$ALL" '^D10 unread_nontest_lines total=532 prs=6 median=6.00 p90=480.00 mean=88.67$'
has "M10 verdicts per PR" "$ALL" '^D10 verdicts_per_pr n=6 median=1.00 p90=3.00 mean=1.00$'
has "M11 shared-red share counts the 24 h case, not the 30 h one" "$ALL" '^D10 shared_red red_runs=6 with_suites=4 shared=2 share_pct=50.0$'
has "M13 9005 merge-forward head is not a round trip" "$ALL" '^PR 9005 .* same_head=0 rt_strict=0 rt_loose=1( |$)'
has "M14 a run cancelled 89 s before the next run is superseded" "$ALL" '^RUN 1012 pr=9006 .* superseded=1 '
has "M14 a run cancelled 91 s before the next run is red, not superseded" "$ALL" '^RUN 1013 pr=9006 .* superseded=0 red=1 '
has "M15 run-hours on NO-GO'd heads" "$ALL" '^D10 nogo_run_hours runs=4 heads=4 hours=1.49 of_hours=4.71 share_pct=31.6$'
has "M16 G1 round time and finding rate" "$ALL" '^D10 g1 rounds=3 with_finding=1 finding_pct=33.3 round_min median=0.50 p90=1.00$'
has "M19 NO-GO to next green, median" "$ALL" '^D10 nogo_to_green_min n=3 median=29.00 p90=30.00 mean=27.00$'
has "M20 first READY to merge, median" "$ALL" '^FIG regime=all figure=ready_to_merge_h n=3 median=0.33 p90=0.92 mean=0.49$'
has "M22 catch rate: a locally passed suite that fails in CI is a miss" "$ALL" '^D10 catch_rate adopted=3 missed=1 caught=2 share_pct=66.7$'
has "M23 heavy-job runner minutes per PR and the gate's idle minutes" "$ALL" '^D10 heavy_minutes runs_with_job_times=2 heavy_total=24.00 per_pr=4.00 gate_idle_total=3.00 gate_idle_per_pr=0.50$'
has "M1 the PRS line" "$ALL" '^PRS: 9001-9006$'

CUT="$WORK/cut.out"
measure --window "$WIN" --bundle "$FIX" --regime-cut 2026-11-27T00:00Z > "$CUT" 2>/dev/null
has "M10 regime cut: post is empty" "$CUT" '^POP regime=post prs=0$'
has "M10 regime cut: pre has the four PRs merged before it" "$CUT" '^POP regime=pre prs=4$'
has "M10 default cut: all six PRs are post" "$ALL" '^POP regime=post prs=6$'

NXT="$WORK/next.out"
measure --next 2 --after f634000000000000000000000000000000000000 --bundle "$FIX" > "$NXT" 2>/dev/null
has "M12 --next 2 --after names the next two merged PRs" "$NXT" '^PRS: 9003, 9005$'

TSV="$WORK/out.tsv"
measure --window "$WIN" --bundle "$FIX" --tsv "$TSV" > /dev/null 2>&1
HDR="$(printf 'pr\tcreated\tmerged\tfirst_green\tfirst_ready\tready_to_merge_h\topen_to_merge_h\truns\theads_ci\tsuccess\tcancelled\tjudge_verdicts\tjudge_nogo\tnogo_ci_roundtrips\tcr_threads\tred\tsuperseded\tnogo_strict_roundtrips')"
R1="$(printf '9001\t2026-11-26T09:50:00Z\t2026-11-26T11:10:00Z\t2026-11-26T10:54:00+00:00\t2026-11-26T10:56:00+00:00\t0.23\t1.33\t3\t3\t1\t2\t3\t2\t2\t0\t0\t2\t2')"
R4="$(printf '9004\t2026-11-26T11:00:00Z\t2026-11-26T13:30:00Z\tNone\tNone\tNone\t2.5\t1\t1\t0\t0\t1\t1\t0\t0\t1\t0\t0')"
if [ "$(sed -n 1p "$TSV" 2>/dev/null)" = "$HDR" ] && [ "$(sed -n 2p "$TSV" 2>/dev/null)" = "$R1" ] \
   && [ "$(sed -n 5p "$TSV" 2>/dev/null)" = "$R4" ] && [ "$(wc -l < "$TSV" 2>/dev/null | tr -d ' ')" = "7" ]; then
  ok "M17 --tsv header and per-PR rows"
else
  fail "M17 --tsv header and per-PR rows" "tsv differs from the expected header, 9001 row, 9004 row or 7 lines"
fi

R9="$WORK/replay9001.out"
measure --window "$WIN" --prs 9001 --bundle "$FIX" > "$R9" 2>/dev/null
has "M21 cap 6: the fix push 4 min after the run avoids it, the one 30 min after does not" "$R9" '^REPLAY regime=post cap=6 avoided_h=0.07 of_nogo_h=0.57 share_pct=7.5 first_heads_h=0.00 loose_h=0.07$'
has "M21 cap 20: still only the 4 min case" "$R9" '^REPLAY regime=post cap=20 avoided_h=0.07 of_nogo_h=0.57 share_pct=7.5 first_heads_h=0.00 loose_h=0.07$'
has "M21 cap 60: the 30 min case is avoided too" "$R9" '^REPLAY regime=post cap=60 avoided_h=0.57 of_nogo_h=0.57 share_pct=63.1 first_heads_h=0.50 loose_h=0.57$'
has "M21 all six at cap 60 (a 35 min case on 9005)" "$ALL" '^REPLAY regime=post cap=60 avoided_h=1.16 of_nogo_h=1.49 share_pct=24.6 first_heads_h=1.09 loose_h=2.42$'
has "M21 all six at cap 12 (loose ceiling adds the 9003 and 9006 re-pushes)" "$ALL" '^REPLAY regime=post cap=12 avoided_h=0.07 of_nogo_h=1.49 share_pct=1.4 first_heads_h=0.00 loose_h=0.38$'

RSTUB="$WORK/retry-stub"
mkdir -p "$RSTUB"
printf '#!/bin/sh\nif [ -e "%s/n" ]; then echo second-call-output; exit 0; fi\n: > "%s/n"\necho "HTTP 502: Server Error" >&2\nexit 1\n' "$RSTUB" "$RSTUB" > "$RSTUB/gh"
chmod +x "$RSTUB/gh"
PATH="$RSTUB:$PATH" SLM_GH_RETRY_SLEEP=0 python3 -I "$FIX/../retry_probe.py" "$SCRIPT" > "$WORK/retry.out" 2>&1
has "M24 a transient HTTP 502 from gh is retried, not fatal" "$WORK/retry.out" '^RETRY-OK$'

mkdir -p "$WORK/hroot"
python3 -I "$FIX/../bucket_probe.py" "$SCRIPT" "$WORK/hroot" > "$WORK/bucket.out" 2>&1
has "M25 the live verdict bucket is <root>/<user>/<repo bucket>" "$WORK/bucket.out" '^BUCKET-OK$'

mkdir -p "$WORK/jobcache"
PATH="$STUB:$PATH" python3 -I "$FIX/../cache_probe.py" "$SCRIPT" "$WORK/jobcache" > "$WORK/cache.out" 2>&1
has "M26 a cancelled run's job rows come from the --cache dir, not gh" "$WORK/cache.out" '^CACHE-OK$'

mkdir -p "$WORK/live"
PATH="$STUB:$PATH" SLM_GH_RETRY_SLEEP=0 python3 -I "$FIX/../live_probe.py" "$SCRIPT" "$WORK/live" > "$WORK/live.out" 2>&1
has "M27 live heavy-job minutes read a successful run's job rows" "$WORK/live.out" '^M27-OK$'
has "M28 catch rate: a red run whose suites were not read is unknown, not caught" "$WORK/live.out" '^M28-OK$'
has "M29 a job log gh cannot read is unread, not 'no failed suites'" "$WORK/live.out" '^M29-OK$'
has "M30 unread lines skip the paths only main changed after the judged head" "$WORK/live.out" '^M30-OK$'
has "M31 a compare cut at 300 files is unknown" "$WORK/live.out" '^M31-OK$'
has "M32 an unresolvable git common dir is fatal, not an empty ledger" "$WORK/live.out" '^M32-OK$'
has "M33 a PR search past 1000 results is fatal, not truncated" "$WORK/live.out" '^M33-OK$'
has "M34 a full 1000-run slice is fatal, not truncated" "$WORK/live.out" '^M34-OK$'
has "M35 a PR past 100 commits or review threads is flagged truncated" "$WORK/live.out" '^M35-OK$'
has "M36 a rerun attempt does not reuse the first attempt's cached job rows" "$WORK/live.out" '^M36-OK$'
has "M37 a failed shard with no job id is unread" "$WORK/live.out" '^M37-OK$'
has "M38 red is read from job rows: a lone fail-fast failure is not red" "$WORK/live.out" '^M38-OK$'

if [ ! -e "$GHLOG" ]; then ok "M18 the gh stub was never called"; else fail "M18 the gh stub was never called" "gh called: $(head -c 200 "$GHLOG")"; fi

echo "ship-loop-measure: $PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
