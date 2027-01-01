#!/usr/bin/env bash
# shellcheck disable=SC2059  # the ticket-key prefix is spliced into printf format text on purpose
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, suite locks, and claudex/konsole); this Bash 3.2 suite
# exercises that platform-specific script.
# shellcheck disable=SC2015  # `[ cond ] && pass || fail`: pass() cannot fail, so A && B || C is if-then-else here
# shellcheck disable=SC2154  # fails is set by the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

RMD="$W/rm"
mkdir -p "$RMD/verdicts" "$W/repo/scripts/ci" "$TICK_STATE_DIR/ready-files"
printf '# trust paths\n^scripts/ci/\n^scripts/lib/\n' > "$W/repo/scripts/ci/ci-trust-paths.txt"
# shellcheck disable=SC2016  # "$*" expands in the generated stub, not here
printf '#!/bin/sh\necho "$*" >> "%s/rm-gh.calls"\nexit 1\n' "$W" > "$W/rm-gh"
chmod +x "$W/rm-gh"
export TICK_GH_CMD="$W/rm-gh"
rm_head() { printf '%040d' "$1"; }
rm_worker() { printf '# T - worker N%s (%s, native)\n\n## Results\n\n- 10:00 READY %s %s GREEN %s\n' "$1" "$2" "$3" "$(rm_head "$3")" "$4" > "$RMD/worker$1.md"; }
rm_files() { local pr="$1"; shift; printf '%s\n' "$@" > "$TICK_STATE_DIR/ready-files/$pr-$(rm_head "$pr")"; }
# shellcheck disable=SC2016  # the backticks are literal verdict text
rm_verdict() { mkdir -p "$RMD/verdicts/j$1"; printf '# VERDICT j%s - judge\n\nwriter-session: x\nwritten-at: t\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nprior: GO\n\nevidence\nmac: 0\n' "$1" "$2" "$(rm_head "$1")" "$1" > "$RMD/verdicts/j$1/judge.md"; }
rm_worker 1 claude-sonnet-5-5 101 '- trust path: none'
rm_files 101 docs/a.md scripts/ci/x.sh
rm_worker 2 claude-opus-5-5 102 '- CI green, marker cleared'
rm_files 102 scripts/lib/y.sh
rm_worker 3 claude-sonnet-5-5 103 '- no trust path touched'
rm_files 103 docs/a.md
rm_verdict 103 GO
rm_worker 4 claude-sonnet-5-5 104 '- trust path: none'
rm_files 104 docs/b.md
rm_verdict 104 NO-GO
mkdir -p "$RMD/verdicts/jdecoy"
# shellcheck disable=SC2016  # the backticks are literal verdict text
printf '## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 777\n' "$(rm_head 103)" > "$RMD/verdicts/jdecoy/judge.md"
rm_worker 5 claude-opus-5-5 105 '- touches scripts/ci/, trust-reviewed GO needed'
rm_files 105 scripts/ci/z.sh
printf '# chief\n' > "$RMD/chief.md"
rm_of() { TOKEN='' bash "$SUT" --doc "$RMD/chief.md" 2>/dev/null | sed -n -E 's/.* ready-mismatch=([^ ]*).*/\1/p'; }
same 'ready-mismatch= flags a claimed-none and a silent READY, counts the NO-GO-at-head one in nogo only, and skips the GO control and the named-trust one' "$(rm_of)" '2/5,nogo=1/2,ALERT'
rm_det="$(bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
contains 'detail flags the claimed-none READY on a trust-path diff as M1b' "$rm_det" "M1b	101	"
contains 'detail flags the silent READY on a trust-path diff as M1c' "$rm_det" "M1c	102	"
contains 'detail flags the READY whose head a judge NO-GO-ed as M1a' "$rm_det" "M1a	104	"
not_contains 'a clean READY with a GO verdict is not flagged' "$rm_det" "	103	"
not_contains 'a READY that names its trust-path touch is not flagged' "$rm_det" "	105	"
contains 'detail breaks the NO-GO rate out per model' "$rm_det" "MODEL	claude-sonnet-5-5	"
contains 'verbose labels the field' "$(TOKEN='' bash "$SUT" --doc "$RMD/chief.md" --verbose 2>/dev/null)" 'ready-mismatch: 2/5,nogo=1/2,ALERT'
[ -f "$W/rm-gh.calls" ] && ! grep -q 'files' "$W/rm-gh.calls" && pass 'cached file lists mean no file-list gh call' || fail 'a cached PR still read its files from gh'
rm -f "$W/rm-gh.calls"
rm -f "$RMD"/worker[1245].md
same 'ready-mismatch= is absent when every READY is clean' "$(rm_of)" ''
rm -f "$RMD/worker3.md"
for n in $(seq 201 224); do rm_worker "$n" claude-sonnet-5-5 "$n" '- trust path: none'; done
rm_of >/dev/null
[ "$(wc -l < "$W/rm-gh.calls" | tr -d ' ')" -le 20 ] && pass 'at most 20 uncached gh calls per tick' || fail "gh was called $(wc -l < "$W/rm-gh.calls" | tr -d ' ') times"
rm -f "$RMD"/worker2*.md "$W/rm-gh.calls"
rm -rf "$TICK_STATE_DIR/ready-files"
mkdir -p "$TICK_STATE_DIR/ready-files"
# shellcheck disable=SC2016  # $RM_GH_OID expands in the generated stub, not here
printf '#!/bin/sh\npwd >> "%s/rm-gh.pwd"\nprintf "%%s\\nscripts/ci/x.sh\\n" "$RM_GH_OID"\n' "$W" > "$W/rm-gh"
rm_worker 301 claude-sonnet-5-5 301 '- trust path: none'
RM_GH_OID="$(rm_head 999)" rm_of >/dev/null
[ ! -e "$TICK_STATE_DIR/ready-files/301-$(rm_head 301)" ] && pass 'a PR whose current head is not the READY head is not cached or trusted' || fail 'a stale-head file list was cached'
same 'a stale-head read is unchecked, not flagged' "$(RM_GH_OID="$(rm_head 999)" rm_of)" ''
rm_n1="$(wc -l < "$W/rm-gh.pwd" | tr -d ' ')"
RM_GH_OID="$(rm_head 999)" rm_of >/dev/null
[ "$(wc -l < "$W/rm-gh.pwd" | tr -d ' ')" = "$rm_n1" ] && pass 'a failed lookup backs off instead of retrying every tick' || fail 'a failed lookup was retried inside the backoff window'
rm -f "$TICK_STATE_DIR"/ready-files/*.fail
same 'a leading-zero TICK_READY_WINDOW_DAYS is read as decimal' "$(RM_GH_OID="$(rm_head 301)" TICK_READY_WINDOW_DAYS=08 rm_of)" '1/1,nogo=0/0,ALERT'
rm -f "$TICK_STATE_DIR"/ready-files/*.fail "$TICK_STATE_DIR/ready-files/301-$(rm_head 301)"
same 'a matching-head read flags the claimed-none READY' "$(RM_GH_OID="$(rm_head 301)" rm_of)" '1/1,nogo=0/0,ALERT'
[ "$(sort -u "$W/rm-gh.pwd")" = "$W/repo" ] && pass 'gh runs in the --repo checkout' || fail "gh ran in $(sort -u "$W/rm-gh.pwd")"
rm -f "$RMD"/worker*.md "$TICK_STATE_DIR"/ready-files/*
printf '#!/bin/sh\nexec sleep 30\n' > "$W/rm-gh"
for n in 311 312 313; do rm_worker "$n" claude-sonnet-5-5 "$n" '- trust path: none'; done
rm_t0=$SECONDS
rm_det="$(TICK_READY_BUDGET_SEC=2 bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
[ $((SECONDS - rm_t0)) -lt 8 ] && pass 'a hanging gh cannot hold the scan past its wall-clock budget' || fail "the scan took $((SECONDS - rm_t0))s against a 2s budget"
contains 'a spent budget is reported as PARTIAL' "$rm_det" "PARTIAL"
contains 'a spent budget leaves the remaining READYs unchecked' "$rm_det" "COUNT	3	0	0	0	3"
same 'the tick field reads partial when the budget was spent' "$(TICK_READY_BUDGET_SEC=2 rm_of)" '0/3,nogo=0/0,partial'
rm -f "$RMD"/worker*.md
printf '#!/bin/sh\nexit 1\n' > "$W/rm-gh"
rm_worker 321 claude-sonnet-5-5 321 '- trust path: not touched'
rm_worker 322 claude-sonnet-5-5 322 '- this PR does not touch a trust path'
rm_files 321 scripts/ci/a.sh
rm_files 322 scripts/ci/b.sh
rm_det="$(bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
contains 'a not-touched claim on a trust-path diff is M1b' "$rm_det" "M1b	321	"
contains 'a does-not-touch claim on a trust-path diff is M1b' "$rm_det" "M1b	322	"
rm -f "$RMD"/worker*.md "$TICK_STATE_DIR"/ready-files/*
rm -rf "$RMD/verdicts"
mkdir -p "$RMD/verdicts"
# shellcheck disable=SC2016  # "$*" expands in the generated stub, not here
printf '#!/bin/sh\ncase "$*" in *state*) echo MERGED ;; *) exit 1 ;; esac\n' > "$W/rm-gh"
rm_worker 331 claude-sonnet-5-5 331 '- trust path: none'
rm_worker 332 claude-sonnet-5-5 332 '- CI green, marker cleared'
rm_files 331 scripts/ci/m.sh
rm_files 332 scripts/lib/n.sh
same 'a trust-path claim mismatch on an already-merged PR is not flagged' "$(rm_of)" ''
rm_det="$(bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
not_contains 'a merged PR raises no M1b' "$rm_det" "M1b	331	"
not_contains 'a merged PR raises no M1c' "$rm_det" "M1c	332	"
not_contains 'a merged PR raises no trust ALERT' "$rm_det" "ALERT"
[ -e "$TICK_STATE_DIR/ready-files/331-$(rm_head 331).merged" ] && pass 'a merged state is cached' || fail 'a merged PR was not cached'
printf '#!/bin/sh\nexit 1\n' > "$W/rm-gh"
same 'a merged PR stays unflagged from its cache when gh is down' "$(rm_of)" ''
rm -f "$RMD"/worker*.md "$TICK_STATE_DIR"/ready-files/*
rm_worker 341 claude-sonnet-5-5 341 '- trust path: none'
rm_files 341 docs/ok.md
rm_verdict 341 NO-GO
same 'a lone NO-GO at the READY head is counted in nogo, not in ready-mismatch' "$(rm_of)" ''
rm_det="$(bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
contains 'a lone NO-GO is still listed as M1a in the detail' "$rm_det" "M1a	341	"
contains 'a lone NO-GO counts zero flagged and one nogo' "$rm_det" "COUNT	1	0	1	1	0"
rm -f "$RMD"/worker*.md
rm -rf "$RMD/verdicts"
mkdir -p "$RMD/verdicts"
rm_det="$(bash "$SUT" --ready-mismatch --ready-dir "$RMD" 2>/dev/null)"
contains 'a window with no READY reports a zero count' "$rm_det" "COUNT	0	0	0	0	0"
unset TICK_GH_CMD
rm -rf "$RMD" "$W/rm-gh.calls" "$W/rm-gh.pwd"

d6603="$W/handover/$KP-6603-chief.md"
printf '%s\n' '# console' '' '## Live state' 'decisions: OPERATOR 10-17 afternoon (BINDING, carry verbatim to every successor): (3) Residuals 6102-6108, 6110 deferred (out of v1.1.3). Windows/WSL support work is NEVER dispatched. (4) qmd fork: version with tags + main (bump main too, tag releases). (6) Use more fleet + Claude API + claudex budget; WORKER_SESSION_EFFORT high on claudex legs.' > "$d6603"
printf '%s\n' '> HANDOFF over budget: 46253 bytes (limit 12000); Live state 41637 bytes, wrapped-PR list 198 bytes — tighten the Live state' > "$W/handover/$KP-6603-chief-HANDOFF.md"
hb_small="$(TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)"
not_contains 'a HANDOFF and decisions: line under their budgets print no ACTION' "$hb_small" 'over-budget'
hb_over="$(HANDOFF_BUDGET_BYTES=100 DECISIONS_BUDGET_BYTES=200 TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)"
contains 'a HANDOFF over HANDOFF_BUDGET_BYTES prints an ACTION line' "$hb_over" 'ACTION handoff-over-budget=127/100: '
contains 'the HANDOFF ACTION names the HANDOFF file' "$hb_over" ''"$KP"'-6603-chief-HANDOFF.md'
contains 'a decisions: line over DECISIONS_BUDGET_BYTES prints an ACTION line' "$hb_over" 'ACTION decisions-over-budget=347/200: '
contains 'the decisions ACTION names the bucket decisions file' "$hb_over" "$W/handover/specs/decisions/chief-decisions-"
case "$(printf '%s\n' "$hb_over" | grep -c '^TICK ')" in 1) pass 'the size ACTION lines add no second TICK line' ;; *) fail 'the size ACTION lines add no second TICK line' ;; esac
head -c 6000 /dev/zero | tr '\0' x > "$W/handover/$KP-6603-chief-HANDOFF.md"
not_contains 'a HANDOFF of exactly 6000 bytes is within the default budget' "$(TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)" 'handoff-over-budget'
printf 'x' >> "$W/handover/$KP-6603-chief-HANDOFF.md"
contains 'a HANDOFF of 6001 bytes is over the default budget' "$(TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)" 'ACTION handoff-over-budget=6001/6000: '
contains 'a non-numeric HANDOFF_BUDGET_BYTES falls back to the default' "$(HANDOFF_BUDGET_BYTES=12k TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)" 'ACTION handoff-over-budget=6001/6000: '
printf '%s\n' '# chief' '' 'decisions: a brief note above Live state, not the line' '' '## Live state' 'decisions: (1) short.' > "$d6603"
contains 'only the Live state decisions: line is measured' "$(DECISIONS_BUDGET_BYTES=10 TOKEN='' bash "$SUT" --doc "$d6603" 2>/dev/null)" 'ACTION decisions-over-budget=21/10: '
rm -f "$d6603" "$W/handover/$KP-6603-chief-HANDOFF.md"

fm="$W/handover/chief.fleet.json"
ef_doc="$W/handover/$KP-6588-N77-effort.md"
ef_ok="$W/handover/$KP-6588-N78-effort.md"
ef_none="$W/handover/$KP-6588-N79-effort.md"
printf '%s\n' '# worker' '- 09:00 LIVE — started effort=medium model=claude-sonnet-5-5' > "$ef_doc"
printf '%s\n' '# worker' '- 09:00 LIVE — started effort=high model=claude-sonnet-5-5' > "$ef_ok"
printf '%s\n' '# worker' '- 09:00 LIVE — started, no effort token' > "$ef_none"
for ef_l in N77 N78 N79; do printf '%s\n' '#!/usr/bin/env bash' 'export WORKER_SESSION_EFFORT=high' > "$W/handover/launch-$ef_l.sh"; done
printf '{"schema":1,"workers":[{"doc":"%s","label":"N77","lockless":true},{"doc":"%s","label":"N78","lockless":true},{"doc":"%s","label":"N79","lockless":true}]}\n' "$ef_doc" "$ef_ok" "$ef_none" > "$fm"
ef_out="$(WORKERS='' bash "$SUT" --workers-from "$fm")"; ef_rc=$?
if [ "$ef_rc" -eq 0 ]; then pass 'the effort fixture tick exits 0'; else fail "the effort fixture tick exits 0 (rc=$ef_rc)"; fi
contains 'a worker asked for high whose LIVE bullet says medium reads effort=MISMATCH:N77' "$ef_out" ' effort=MISMATCH:N77'
not_contains 'a worker whose LIVE effort matches the asked one is not flagged' "$ef_out" 'MISMATCH:N78'
not_contains 'a LIVE bullet with no effort= token is not flagged' "$ef_out" 'MISMATCH:N79'
printf '%s\n' '- 09:30 LIVE — resumed effort=high model=claude-sonnet-5-5' >> "$ef_doc"
ef_out2="$(WORKERS='' bash "$SUT" --workers-from "$fm")"; ef_rc2=$?
if [ "$ef_rc2" -eq 0 ]; then pass 'the re-run effort fixture tick exits 0'; else fail "the re-run effort fixture tick exits 0 (rc=$ef_rc2)"; fi
contains 'the re-run effort fixture tick prints its TICK line' "$ef_out2" 'TICK '
not_contains 'only the newest LIVE bullet decides the effort' "$ef_out2" 'effort=MISMATCH'
rm -f "$ef_doc" "$ef_ok" "$ef_none" "$W/handover/launch-N77.sh" "$W/handover/launch-N78.sh" "$W/handover/launch-N79.sh" "$fm"


mkdir -p "$W/repo/.github/workflows"
printf '%s\n' 'jobs:' '  shell:' '    timeout-minutes: 120' '  summary:' '    timeout-minutes: 10' > "$W/repo/.github/workflows/macos-cadence.yml"
printf '%s\n' '# worker' '- WRAPPED — done' > "$W/handover/$KP-333-legN333.md"
d_iso() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
d_wf='.github/workflows/macos-cadence.yml'
d_log="$W/dispatch-calls.txt"
d_tick() {
    WORKERS="${3:-$KP-111-legN61 $KP-333-legN333}" STUB_DISPATCH_RUNS="$1" STUB_DISPATCH_JOBS="$2" STUB_DISPATCH_LOG="$d_log" bash "$SUT" 2>/dev/null
}
d_head=1111111111111111111111111111111111111111
d_pr_rows="3768\\tfix/${kp}-111-mac\\ttrue\\tme\\tfalse\\t2026-01-01T00:00:00Z\\t0\\t$d_head\\t\\n"

: > "$d_log"
d_late="$(STUB_PR_ROWS="$d_pr_rows" d_tick "4001\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 6150)\\n" "9\\t3\\t$(d_iso 300)\\n")"
contains 'a run at 85 % of its job timeout lists dispatch= with the worker, elapsed/timeout and jobs done' "$d_late" 'dispatch=4001:N61:102/120m:3/9@1111111:late'
contains 'a run at 85 % of its job timeout raises ACTION dispatch-stall' "$d_late" 'ACTION dispatch-stall 4001 N61'
not_contains 'a run on the open PR head is not stale-head' "$d_late" 'stale-head'
d_calls="$(grep -c '^runs ' "$d_log")"
if [ "$d_calls" = 1 ]; then pass 'one tick lists the runs exactly once'; else fail "runs list calls per tick = $d_calls, want 1"; fi
if grep -q '^runs .*per_page=100' "$d_log"; then pass 'the runs list asks for the largest page, so the oldest in-flight runs are in it'; else fail 'runs list is not per_page=100'; fi
d_jobs="$(grep -c '^jobs ' "$d_log")"
if [ "$d_jobs" = 1 ]; then pass 'one tick reads the jobs of each run once'; else fail "jobs reads per tick = $d_jobs, want 1"; fi

d_early="$(STUB_PR_ROWS="$d_pr_rows" d_tick "4002\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 1470)\\n" "9\\t1\\t$(d_iso 120)\\n")"
contains 'a run at 20 % of its job timeout is listed' "$d_early" 'dispatch=4002:N61:24/120m:1/9@1111111'
not_contains 'a run at 20 % of its job timeout is not flagged late' "$d_early" ':late'
not_contains 'a run at 20 % of its job timeout raises no ACTION dispatch-stall' "$d_early" 'ACTION dispatch-stall'

d_idle="$(STUB_PR_ROWS="$d_pr_rows" d_tick "4003\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 2400)\\n" "9\\t1\\t$(d_iso 2100)\\n")"
contains 'a run whose jobs have not changed state for 30 min is flagged idle' "$d_idle" 'dispatch=4003:N61:40/120m:1/9@1111111:idle'
contains 'an idle run raises ACTION dispatch-stall' "$d_idle" 'ACTION dispatch-stall 4003 N61'

d_free="$(bash "$W/repo/scripts/handover/queue-lock.sh" status "$W/run.24pN61/$KP-333-legN333.md")"
if [ "$d_free" = free ]; then pass 'a temp directory named like a held worker holds no other worker'; else fail "the lock stub read the directory name: $d_free"; fi
d_orph="$(d_tick "4004\\t$d_wf\\tfix/${kp}-333-mac\\t$d_head\\t$(d_iso 300)\\n" "9\\t1\\t$(d_iso 60)\\n")"
contains 'a run whose worker is WRAPPED is flagged orphan' "$d_orph" 'dispatch=4004:N333:5/120m:1/9@1111111:orphan'
contains 'an orphan run raises ACTION dispatch-stall' "$d_orph" 'ACTION dispatch-stall 4004 N333'

d_stale="$(STUB_PR_ROWS="$d_pr_rows" d_tick "4005\\t$d_wf\\tfix/${kp}-111-mac\\t2222222222222222222222222222222222222222\\t$(d_iso 300)\\n" "9\\t1\\t$(d_iso 60)\\n")"
contains 'a run whose head is no longer the PR head is flagged stale-head' "$d_stale" 'dispatch=4005:N61:5/120m:1/9@2222222:stale-head'
not_contains 'a stale head alone raises no ACTION dispatch-stall' "$d_stale" 'ACTION dispatch-stall'

d_other="$(d_tick "4006\\t$d_wf\\trelease/other\\t$d_head\\t$(d_iso 300)\\n" "9\\t1\\t$(d_iso 60)\\n")"
not_contains 'a run on a branch no worker or PR owns is not listed' "$d_other" 'dispatch='

d_cap="$(TICK_DISPATCH_MAX=1 STUB_PR_ROWS="$d_pr_rows" d_tick "4010\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 300)\\n4011\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 6150)\\n" "9\\t3\\t$(d_iso 300)\\n")"
contains 'under the per-tick cap the oldest run is read first, so a hung run is never crowded out by newer ones' "$d_cap" 'dispatch=4011:'
not_contains 'under the per-tick cap a newer run does not take the slot of an older one' "$d_cap" '4010:'

d_none="$(d_tick '' '')"
not_contains 'no in-flight run leaves dispatch= out of the compact line' "$d_none" 'dispatch='
d_down="$(STUB_DISPATCH_RC=1 d_tick '' '')"
contains 'an unreadable runs list reads dispatch=?' "$d_down" 'dispatch=?'
d_verbose="$(STUB_PR_ROWS="$d_pr_rows" WORKERS=''"$KP"'-111-legN61' STUB_DISPATCH_RUNS="4002\\t$d_wf\\tfix/${kp}-111-mac\\t$d_head\\t$(d_iso 1470)\\n" STUB_DISPATCH_JOBS="9\\t1\\t$(d_iso 120)\\n" bash "$SUT" --verbose 2>/dev/null)"
contains 'verbose labels dispatch' "$d_verbose" 'dispatch: 4002:N61:24/120m:1/9@1111111'

f_dir="$W/focus6829"
f_calls="$W/focus6829-calls.txt"
mkdir -p "$f_dir" "$W/bin-focus6829"
for f_tool in gh jira; do
    {
        printf '#!/usr/bin/env bash\n'
        # shellcheck disable=SC2016  # the stub body expands at its own run time
        printf 'p=$PPID; while [ "${p:-0}" -gt 1 ]; do\n'
        # shellcheck disable=SC2016
        printf '  case "$(tr "\\0" " " < /proc/$p/cmdline 2>/dev/null)" in *focus-refresh.sh*) echo "%s $*" >> %q ;; esac\n' "$f_tool" "$f_calls"
        # shellcheck disable=SC2016
        printf '  p=$(sed -n "s/^PPid:[[:space:]]*//p" /proc/$p/status 2>/dev/null)\n'
        printf 'done\n'
        if [ "$f_tool" = gh ]; then printf 'exec %q "$@"\n' "$W/bin/gh"; else printf 'exit 1\n'; fi
    } > "$W/bin-focus6829/$f_tool"
    chmod +x "$W/bin-focus6829/$f_tool"
done
f_doc() { printf '%s\n' '# chief' ${1:+"focus-version: $1"} '' '## Results (newest at the bottom)' > "$f_dir/chief.md"; }
f_state() { printf 'status=%s\nstage=%s\ngen=3\ndirty=\nsha8=0a1b2c3d\nsdrift=%s\n%sts=1\n' "$1" "$2" "$3" "${4:+stale=$4$'\n'}" > "$f_dir/focus-state"; }
f_tick() { PATH="$W/bin-focus6829:$PATH" bash "$SUT" --doc "$f_dir/chief.md" "$@" 2>/dev/null; }
: > "$f_calls"
printf '#!/usr/bin/env bash\ngh probe\n' > "$W/bin-focus6829/focus-refresh.sh"
PATH="$W/bin-focus6829:$PATH" bash "$W/bin-focus6829/focus-refresh.sh" >/dev/null 2>&1
f_probe="$(cat "$f_calls")"
: > "$f_calls"
f_doc v1.0.1
f_state FAILED drift 2:abcd1234
f_out="$(f_tick)"
contains 'a FAILED:drift focus state puts focus=FAILED:drift on the compact line' "$f_out" ' focus=FAILED:drift'
contains 'a drift line in the focus state puts sdrift= on the compact line' "$f_out" ' sdrift=2:abcd1234'
f_state ok '' 0:0f0f0f0f
f_out="$(f_tick)"
not_contains 'a healthy focus state leaves focus= off the compact line' "$f_out" ' focus='
not_contains 'a zero drift line leaves sdrift= off the compact line' "$f_out" ' sdrift='
f_out="$(f_tick --verbose)"
contains '--verbose shows a healthy focus state' "$f_out" 'focus: ok'
contains '--verbose shows a zero drift line' "$f_out" 'sdrift: 0:0f0f0f0f'
f_state FAILED drift 2:abcd1234 1:$KP-11
f_out="$(f_tick)"
contains 'a stale line in the focus state puts stale= after sdrift= on the compact line' "$f_out" ' sdrift=2:abcd1234 stale=1:'"$KP"'-11'
f_state ok '' 0:0f0f0f0f 0:
f_out="$(f_tick)"
not_contains 'stale=0: leaves stale= off the compact line' "$f_out" ' stale='
f_out="$(f_tick --verbose)"
contains '--verbose shows a zero stale line' "$f_out" $'\nstale: 0:'
f_state ok '' 0:0f0f0f0f partial:2:$KP-11,$KP-12
f_out="$(f_tick)"
contains 'a partial stale line is printed' "$f_out" ' stale=partial:2:'"$KP"'-11,'"$KP"'-12'
f_state ok '' 0:0f0f0f0f unknown
f_out="$(f_tick)"
contains 'an unknown stale line is printed' "$f_out" ' stale=unknown'
f_state ok '' 0:0f0f0f0f 11:$KP-1,$KP-2,$KP-3,$KP-4,$KP-5,$KP-6,$KP-7,$KP-8,+3
f_out="$(f_tick)"
contains 'eleven keys print as the state wrote them' "$f_out" ' stale=11:'"$KP"'-1,'"$KP"'-2,'"$KP"'-3,'"$KP"'-4,'"$KP"'-5,'"$KP"'-6,'"$KP"'-7,'"$KP"'-8,+3'
f_state ok '' 0:0f0f0f0f
f_out="$(f_tick)"
not_contains 'a focus state with no stale= line leaves stale= off the compact line' "$f_out" ' stale='
f_out="$(f_tick --verbose)"
not_contains 'and off the verbose lines' "$f_out" $'\nstale:'
f_doc ''
f_state FAILED drift 2:abcd1234 1:$KP-11
f_out="$(f_tick --verbose)"
not_contains 'a doc with no focus-version: line shows no focus' "$f_out" 'focus:'
not_contains 'a doc with no focus-version: line shows no sdrift' "$f_out" 'sdrift:'
not_contains 'a doc with no focus-version: line shows no stale' "$f_out" $'\nstale:'
f_doc v1.0.1
rm -f "$f_dir/focus-state"
f_out="$(f_tick)"
not_contains 'no focus-state file leaves focus= off the line' "$f_out" ' focus='
not_contains 'no focus-state file leaves sdrift= off the line' "$f_out" ' sdrift='
not_contains 'no focus-state file leaves stale= off the line' "$f_out" ' stale='
f_drift() {
    local n
    : > "$f_dir/focus-drift.txt"
    for n in "$@"; do
        printf 'UNOWNED HIMMEL-%s In Progress with no open PR and no live owner; a date never makes it wait: awaiting chief since=2026-11-20 due=2026-12-31 what=x source=hold | writer=chief | fix=dispatch\n' "$n" >> "$f_dir/focus-drift.txt"
    done
    printf 'sdrift=%s:abcd1234\n' "$#" >> "$f_dir/focus-drift.txt"
}
f_age() { touch -d "$2" "$f_dir/$1"; }
f_seven=''"$KP"'-901,'"$KP"'-902,'"$KP"'-903,'"$KP"'-904,'"$KP"'-905,'"$KP"'-906,'"$KP"'-907'
f_doc v1.0.1
f_state ok '' 0:0f0f0f0f 0:
f_drift 901 902 903 904 905 906 907
f_age focus-state '10 minutes ago'
f_out="$(f_tick)"
contains 'seven ownerless started tickets with a future due date: stale= names all seven' "$f_out" " stale=7:$f_seven"
f_state ok '' 0:0f0f0f0f 0:
f_age focus-drift.txt '10 minutes ago'
f_age focus-state 'now'
f_out="$(f_tick)"
not_contains 'a drift file older than the state line leaves the state line as it is' "$f_out" ' stale=7:'
f_state ok '' 0:0f0f0f0f 0:
f_drift 901 902 903 904 905 906
printf 'AWAITING '"$KP"'-909 a release-manager ruling wait since=2026-11-20 ruling=d1 what=x source=ruling | writer=release-manager | fix=none | wait=release-manager\n' > "$f_dir/drift-extra"
{ sed '$d' "$f_dir/focus-drift.txt"; cat "$f_dir/drift-extra"; printf 'sdrift=7:abcd1234\n'; } > "$f_dir/drift-new" && mv -f "$f_dir/drift-new" "$f_dir/focus-drift.txt"
f_age focus-state '10 minutes ago'
f_out="$(f_tick)"
contains 'a started ticket a live worker holds has no row and is not named' "$f_out" ' stale=6:'"$KP"'-901,'"$KP"'-902,'"$KP"'-903,'"$KP"'-904,'"$KP"'-905,'"$KP"'-906'
not_contains 'a ruling wait is not a stuck started ticket' "$f_out" ''"$KP"'-909'
f_state ok '' 7:abcd1234 7:$KP-901,$KP-902,$KP-903,$KP-904,$KP-905,$KP-906,$KP-907
f_drift
f_age focus-state '10 minutes ago'
f_out="$(f_tick)"
not_contains 'after the dispositions the drift file names none and stale= is gone' "$f_out" ' stale='
f_state ok '' 0:0f0f0f0f 0:
f_drift 901 902 903 904 905 906 907
f_age focus-drift.txt '5 hours ago'
f_age focus-state '6 hours ago'
f_out="$(f_tick)"
contains 'a drift file older than 3 h reads partial' "$f_out" " stale=partial:7:$f_seven"
rm -f "$f_dir/focus-drift.txt" "$f_dir/drift-extra"
f_state ok '' 0:0f0f0f0f 0:
f_out="$(f_tick)"
not_contains 'no drift file leaves stale= off the line' "$f_out" ' stale='
f_state ok '' 0:0f0f0f0f 3:$KP-1,$KP-2,$KP-3
f_out="$(f_tick)"
contains 'no drift file echoes the state line as before' "$f_out" ' stale=3:'"$KP"'-1,'"$KP"'-2,'"$KP"'-3'
mkdir -p "$W/bin-node-fail" "$W/bin-node-slow"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin-node-fail/node"
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$W/bin-node-slow/node"
chmod +x "$W/bin-node-fail/node" "$W/bin-node-slow/node"
f_drift 901 902 903 904 905 906 907
f_state ok '' 0:0f0f0f0f 3:$KP-1,$KP-2,$KP-3
f_age focus-state '10 minutes ago'
f_out="$(PATH="$W/bin-node-fail:$W/bin-focus6829:$PATH" bash "$SUT" --doc "$f_dir/chief.md" 2>/dev/null)"
contains 'a newer drift file read by a node that fails leaves the state line' "$f_out" ' stale=3:'"$KP"'-1,'"$KP"'-2,'"$KP"'-3'
f_t0=$SECONDS
f_out="$(TICK_DEADLINE_SEC=3 PATH="$W/bin-node-slow:$W/bin-focus6829:$PATH" bash "$SUT" --doc "$f_dir/chief.md" 2>/dev/null)"
contains 'a newer drift file read by a node that hangs leaves the state line' "$f_out" ' stale=3:'"$KP"'-1,'"$KP"'-2,'"$KP"'-3'
[ $((SECONDS - f_t0)) -lt 20 ] && pass 'a hung node is cut at the tick deadline, not waited out' || fail "a hung node held the tick for $((SECONDS - f_t0)) s"
rm -f "$f_dir/focus-drift.txt"
if [ ! -r "/proc/$$/status" ]; then skip 'the focus fields make no gh or jira call: no /proc to walk the callers'
elif [ "$f_probe" != 'gh probe' ]; then fail "the call-log stub missed a gh call under focus-refresh.sh (got '$f_probe')"
elif [ -s "$f_calls" ]; then fail "focus-refresh.sh called gh or jira from the tick: $(tr '\n' ';' < "$f_calls")"; else pass 'the focus fields make no gh or jira call'; fi


cg9247="$W/cadence9247"
mkdir -p "$cg9247"
# shellcheck disable=SC2016  # the stub's own $-expressions must stay literal
printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$CG_DIR/calls"' '[ -n "$CG_FAIL" ] && exit 1' \
    'case "$1 $2" in' \
    '"run list") wf=; while [ $# -gt 0 ]; do [ "$1" = --workflow ] && wf=$2; shift; done; [ -f "$CG_DIR/$wf.row" ] && cat "$CG_DIR/$wf.row"; exit 0 ;;' \
    '"run view") printf "https://github.com/x/y/actions/runs/%s\tbuild / Run tests\n" "$3"; exit 0 ;;' \
    'esac' 'exit 0' > "$cg9247/gh"
chmod +x "$cg9247/gh"
cg_row() {
    printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$(date -u -d "$4 ago" +%Y-%m-%dT%H:%M:%SZ)" "$5" > "$cg9247/$1.row"  # gnu-ok: Linux-only kit
}
cg_daily="$cg9247/home/.himmel/state/daily-suites.tsv"
mkdir -p "${cg_daily%/*}"
: > "$W/repo/scripts/ci/full-run-leaves-out.txt"
cg_seed() {
    rm -f "$cg9247"/*.row "$cg9247/calls" "$cg9247/cache"
    touch "$cg_daily"
    cg_row main-full.yml completed success '3 hours' 101
    cg_row fork-drift.yml completed success '5 hours' 103
    cg_row pages.yml completed success '9 hours' 104
    cg_row ci-image.yml completed success '3 days' 105
    cg_row snyk-weekly.yml completed failure '3 days' 107
    cg_row config-ui-e2e.yml completed success '2 hours' 108
    cg_row controlplane.yml completed success '2 hours' 109
    cg_row core.yml completed success '2 hours' 110
    cg_row docs-check.yml completed success '2 hours' 111
    cg_row install-daily.yml completed success '2 hours' 112
    cg_row jira-live.yml completed success '2 hours' 113
    cg_row knockout-gate.yml completed success '2 hours' 114
    cg_row model-nightly.yml completed success '2 hours' 115
    cg_row proofs-nightly.yml completed success '2 hours' 116
    cg_row timing-daily.yml completed success '2 hours' 117
    cg_row test-record.yml completed success '2 hours' 118
}
cg_tick() { HOME="$cg9247/home" CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" "$@" 2>/dev/null; }
cadence_of() { sed -nE 's/.* cadence=([^ ]*).*/\1/p'; }
cg_seed
cg_line="$(cg_tick | cadence_of)"
for cg_name in main-full fork-drift pages ci-image snyk-weekly config-ui-e2e controlplane core docs-check install-daily jira-live knockout-gate model-nightly proofs-nightly timing-daily test-record; do
    contains "cadence= carries $cg_name" "$cg_line" "$cg_name:"
done
cg_repo_root="$(cd "$HERE/../../.." && pwd)"
cg_sched="$(grep -l '^[[:space:]]*schedule:' "$cg_repo_root"/.github/workflows/*.yml | xargs -n1 basename | sort | paste -sd, -)"
cg_watched="$(sed -n 's/^WORKFLOWS="\([^"]*\)"/\1/p' "$HERE/ci-cadence.sh" | tr ' ' '\n' | cut -d: -f1 | sort | paste -sd, -)"
same 'ci-cadence.sh watches every scheduled workflow in .github/workflows' "$cg_watched" "$cg_sched"
contains 'a failure run reads RED with its run id' "$cg_line" 'snyk-weekly:failure:3d:107:RED'
contains 'a green run carries no flag' "$cg_line" 'main-full:success:3h:101,'
contains 'verbose labels the field' "$(cg_tick --verbose)" 'ci cadence: main-full:success'
cg_n="$(wc -l < "$cg9247/calls" | tr -d ' ')"
cg_tick >/dev/null
same 'a second tick inside the interval makes no gh call' "$(wc -l < "$cg9247/calls" | tr -d ' ')" "$cg_n"
same 'the first read made one call per workflow' "$cg_n" '16'
CI_CADENCE_INTERVAL_SEC=0 CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" >/dev/null 2>&1
same 'interval 0 reads again' "$(wc -l < "$cg9247/calls" | tr -d ' ')" '32'
cg_seed; cg_row pages.yml completed skipped '4 hours' 204
contains 'a skipped scheduled run reads SKIP' "$(cg_tick | cadence_of)" 'pages:skipped:4h:204:SKIP'
cg_seed; cg_row snyk-weekly.yml completed success '3 days' 205
not_contains 'a gated run that concluded success is not flagged' "$(cg_tick | cadence_of)" 'snyk-weekly:success:3d:205:'
cg_seed; cg_row fork-drift.yml completed success '40 hours' 206
contains 'a scheduled run older than 1.5 periods reads MISSED' "$(cg_tick | cadence_of)" 'fork-drift:success:40h:206:MISSED'
cg_seed; cg_row knockout-gate.yml completed success '40 hours' 208
contains 'a newly covered scheduled workflow older than 1.5 periods reads MISSED' "$(cg_tick | cadence_of)" 'knockout-gate:success:40h:208:MISSED'
cg_mvfail="$cg9247/mvfail"; mkdir -p "$cg_mvfail/bin"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$cg_mvfail/bin/mv"
chmod +x "$cg_mvfail/bin/mv"
printf '1\nstale.yml\tcompleted\tsuccess\t1\t9\n' > "$cg_mvfail/cache"
cg_mv_rc=0; cg_mv_out="$(PATH="$cg_mvfail/bin:$PATH" CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh" CI_CADENCE_STATE="$cg_mvfail/cache" CI_CADENCE_INTERVAL_SEC=0 bash "$HERE/ci-cadence.sh" last 2>/dev/null)" || cg_mv_rc=$?
same 'a failed cache mv prints ? instead of returning stale rows' "$cg_mv_rc:$cg_mv_out" '0:?'
same 'a failed cache mv leaves no temp file behind' "$(find "$cg_mvfail" -maxdepth 1 -name 'cache.*' | wc -l | tr -d ' ')" '0'
cg_seed; cg_row main-full.yml in_progress - '50 hours' 207
not_contains 'a run still in progress is not flagged' "$(cg_tick | cadence_of)" '207:MISSED'
cg_git="$cg9247/gitrepo"
mkdir -p "$cg_git/.github/workflows"
cg_g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$cg_git" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q -b main "$cg_git"
printf 'root\n' > "$cg_git/README.md"
cg_g add README.md
GIT_AUTHOR_DATE="$(date -u -d '7 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '7 days ago' +%s) +0000" cg_g commit -qm 'root'
cg_g checkout -q -b old-topic
printf 'on: schedule\n' > "$cg_git/.github/workflows/main-full.yml"
printf 'on: schedule\n' > "$cg_git/.github/workflows/fork-drift.yml"
cg_g add .github/workflows/main-full.yml .github/workflows/fork-drift.yml
GIT_AUTHOR_DATE="$(date -u -d '6 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '6 days ago' +%s) +0000" cg_g commit -qm 'add main-full and fork-drift'
cg_g checkout -q main
GIT_AUTHOR_DATE="$(date -u -d '5 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '5 days ago' +%s) +0000" cg_g merge -q --no-ff -m 'merge old-topic' old-topic || fail 'fixture merge of old-topic into main failed'
cg_g checkout -q -b topic
printf 'on: schedule\n' > "$cg_git/.github/workflows/pages.yml"
cg_g add .github/workflows/pages.yml
GIT_AUTHOR_DATE="$(date -u -d '5 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '5 days ago' +%s) +0000" cg_g commit -qm 'add pages on topic'
cg_g checkout -q main
cg_g rm -q .github/workflows/fork-drift.yml
GIT_AUTHOR_DATE="$(date -u -d '3 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '3 days ago' +%s) +0000" cg_g commit -qm 'remove fork-drift'
printf 'on: schedule\n' > "$cg_git/.github/workflows/fork-drift.yml"
cg_g add .github/workflows/fork-drift.yml
GIT_AUTHOR_DATE="$(date -u -d '10 hours ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '10 hours ago' +%s) +0000" cg_g commit -qm 're-add fork-drift'
GIT_AUTHOR_DATE="$(date -u -d '2 hours ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '2 hours ago' +%s) +0000" cg_g merge -q --no-ff -m 'merge topic' topic || fail 'fixture merge of topic into main failed'
cg_g cat-file -e main:.github/workflows/pages.yml || fail 'fixture merge left pages.yml absent from main'
cg_g config log.showSignature true
cg_g config log.diffMerges combined
cg_seed; rm -f "$cg9247/main-full.yml.row" "$cg9247/fork-drift.yml.row" "$cg9247/pages.yml.row"
cg_never="$(REPO="$cg_git" cg_tick | cadence_of)"
contains 'a never-run workflow older than 1.5 periods reads MISSED' "$cg_never" 'main-full:none:5d:0:MISSED'
contains 'a deleted and reintroduced never-run workflow counts from reintroduction' ",$cg_never," ',fork-drift:none,'
not_contains 'a young never-run workflow is not flagged MISSED' "$cg_never" 'fork-drift:none:'
contains 'a never-run workflow merged from an older topic branch counts from merge time' ",$cg_never," ',pages:none,'
contains 'cause for id=0 MISSED says no scheduled run was found' "$(CI_CADENCE_GH="$cg9247/gh" bash "$HERE/ci-cadence.sh" cause main-full 0 MISSED)" 'no scheduled run was found'
cg_seed
cg_bad="$(CG_FAIL=1 cg_tick)"
same 'an unreadable gh reads cadence=?' "$(printf '%s\n' "$cg_bad" | cadence_of)" '?'
contains 'a tick with gh unreadable still prints its line' "$cg_bad" 'TICK '
printf '%s\n' '#!/bin/sh' 'echo "not a run row"' > "$cg9247/gh-junk"
chmod +x "$cg9247/gh-junk"
cg_seed
contains 'a fresh daily result file carries no flag' "$(cg_tick | cadence_of)" ',daily-suites:written:0m:'
not_contains 'a fresh daily result file is not MISSED' "$(cg_tick | cadence_of | tr ',' '\n' | grep daily-suites)" 'MISSED'
touch -d '37 hours ago' "$cg_daily"
contains 'a daily result file older than 36 hours reads MISSED' "$(cg_tick | cadence_of | tr ',' '\n' | grep daily-suites)" ':37h:'
contains 'the old daily result file is flagged' "$(cg_tick | cadence_of | tr ',' '\n' | grep daily-suites)" ':MISSED'
rm -f "$cg_daily" "$cg9247/cache"
contains 'a missing daily result file reads MISSED' "$(cg_tick | cadence_of)" ',daily-suites:missing:?:1:MISSED'
rm -f "$cg9247/cache"
same 'the daily MISSED is told while gh cannot be read' "$(CG_FAIL=1 cg_tick | cadence_of)" 'daily-suites:missing:?:1:MISSED,?'
contains 'the daily MISSED has a cause line' "$(HOME="$cg9247/home" bash "$HERE/ci-cadence.sh" cause daily-suites 1 MISSED)" 'the daily job has written no result file'
touch "$cg_daily"
rm -f "$cg9247/cache"
not_contains 'a gh answer that is no run row leaves cadence= off the line' "$(HOME="$cg9247/home" CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh-junk" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" 2>/dev/null)" 'cadence='
rm -f "$W/repo/scripts/ci/full-run-leaves-out.txt"
cg_seed; rm -f "$cg_daily"
cg_line="$(cg_tick | cadence_of)"
contains 'a watched repo with no leave-out list still reads its workflows' "$cg_line" 'main-full:success:3h:101'
not_contains 'a watched repo with no leave-out list has no daily entry' "$cg_line" 'daily-suites'
rm -rf "$cg9247"

sr="$W/station9247"
mkdir -p "$sr/home"
# shellcheck disable=SC2016  # the stubs' own $-expressions must stay literal
printf '#!/usr/bin/env bash\nif [ "${1:-}" = "-l" ]; then cat "$SR_TAB"; [ -z "${SR_SLOW:-}" ] || sleep 1; else cat > "$SR_TAB"; fi\n' > "$sr/crontab"  # read-sink-ok: a stub crontab written into the test sandbox, the suite names the file
# shellcheck disable=SC2016  # the stub's own $-expressions must stay literal
printf '#!/usr/bin/env bash\necho "ledger-drift ran" ; exit "${SR_RC:-0}"\n' > "$sr/ledger.sh"
# shellcheck disable=SC2016  # the stub's own $-expressions must stay literal
printf '#!/usr/bin/env bash\necho "$*" >> "$SR_ALERTS"\n' > "$sr/alert.sh"
chmod +x "$sr/crontab"
printf '0 1 * * * /other/job # HIMMEL-Other\n' > "$sr/tab"
sr_cad() { HOME="$sr/home" HIMMEL_CRONTAB_LOCK="$sr/lock" SR_TAB="$sr/tab" SR_ALERTS="$sr/alerts" CICADENCE_CRONTAB="$sr/crontab" CICADENCE_RUNNER_DIR="$sr/runner" CICADENCE_LEDGER_SCRIPT="$sr/ledger.sh" CICADENCE_ALERT="$sr/alert.sh" bash "$HERE/ci-cadence.sh" "$@"; }
sr_n() { grep -c "# $1" "$sr/tab" || true; }  # swallow-ok: grep -c prints 0 and exits 1 on no match
sr_cad arm --dry-run >/dev/null 2>&1
same 'arm --dry-run installs nothing' "$(sr_n HIMMEL-LedgerDrift)" '0'
sr_cad arm >/dev/null 2>&1
same 'arm installs one HIMMEL-LedgerDrift row' "$(sr_n HIMMEL-LedgerDrift)" '1'
same 'arm keeps the other cron line' "$(sr_n HIMMEL-Other)" '1'
contains 'the default time is 09:20' "$(cat "$sr/tab")" '20 09 * * * '
sr_cad arm >/dev/null 2>&1
same 'a second arm refuses with rc 3' "$?" '3'
contains 'status says ARMED' "$(sr_cad status 2>&1)" 'ARMED      HIMMEL-LedgerDrift'
printf '# 20 09 * * * /paused/runner.sh # HIMMEL-LedgerDrift\n' >> "$sr/tab"
sr_status_with_comment="$(sr_cad status 2>&1)"
contains 'commented copy beside live row stays ARMED' "$sr_status_with_comment" 'ARMED      HIMMEL-LedgerDrift'
not_contains 'commented copy beside live row is not DUPLICATE' "$sr_status_with_comment" 'DUPLICATE'
printf '0 1 * * * /other/job # HIMMEL-Other\n  # 20 09 * * * /paused/runner.sh # HIMMEL-LedgerDrift\n' > "$sr/tab"
contains 'commented-only row reports not armed' "$(sr_cad status 2>&1)" 'not armed'
printf '0 1 * * * /other/job # HIMMEL-Other\n' > "$sr/tab"
sr_cad arm >/dev/null 2>&1
sr_cad run >/dev/null 2>&1
same 'run on a balanced ledger exits 0' "$?" '0'
contains 'a clean run clears the alert' "$(cat "$sr/alerts")" 'clear ledger-drift'
SR_RC=1 sr_cad run >/dev/null 2>&1
same 'run on a drifted ledger exits 1' "$?" '1'
contains 'a failed run reports through cadence-alert fail' "$(cat "$sr/alerts")" 'fail ledger-drift the shard ledger check exited 1'
sr_cad disarm >/dev/null 2>&1
same 'disarm removes the row' "$(sr_n HIMMEL-LedgerDrift)" '0'
same 'disarm keeps the other cron line' "$(sr_n HIMMEL-Other)" '1'
printf '#!/usr/bin/env bash\necho gen\n' > "$sr/gen.sh"
mr_env() { HOME="$sr/home" HANDOVER_DIR="$sr/ho" HIMMEL_CRONTAB_LOCK="$sr/lock" SR_TAB="$sr/tab" SR_SLOW=1 MORNINGREPORT_CRONTAB="$sr/crontab" MORNINGREPORT_RUNNER_DIR="$sr/mr-runner" MORNINGREPORT_GENERATOR="$sr/gen.sh" "$@"; }
mkdir -p "$sr/ho"
mr_env bash "$HERE/../morning-report-cadence.sh" arm >/dev/null 2>&1 &
sr_p1=$!
SR_SLOW=1 sr_cad arm >/dev/null 2>&1 &
sr_p2=$!
wait "$sr_p1" "$sr_p2"
same 'two cadences armed at once on a slow crontab both land' "$(sr_n HIMMEL-LedgerDrift)$(sr_n HIMMEL-MorningReport)$(sr_n HIMMEL-Other)" '111'
rm -rf "$sr"

rv="$W/review593"
mkdir -p "$rv"
review_of() { sed -nE 's/.* review=([^ ]*).*/\1/p'; }
rv_tick() { HIMMEL_FAILURE_REVIEW_DIR="$rv" bash "$SUT" "$@" 2>/dev/null; }
rv_write() {
    printf '## Failure review\n' > "$rv/failure-review-$1.md"
    printf '%s\n' "$3" > "$rv/failure-review-$1.json"
    touch -d "$2 ago" "$rv/failure-review-$1.md"  # gnu-ok: Linux-only kit
}
rv_json_filed='{"totals":{"rows":100,"classes":4,"workers":9},"classes":[{"class":"denied/a","rows":7,"recurring":false},{"class":"error/b","rows":1,"recurring":false},{"class":"error/c","rows":50,"recurring":true},{"class":"traj/x","rows":9,"recurring":false}],"routing":[{"decision":"filed","class":"denied/a","ticket":"'"$KP"'-9256"},{"decision":"filed","class":"error/c","ticket":"'"$KP"'-9257"},{"decision":"commented","class":"x","ticket":"'"$KP"'-1"},{"decision":"capped","class":"y"}]}'
rv_json_quiet='{"totals":{"rows":100,"classes":2,"workers":9},"classes":[{"class":"error/b","rows":1,"recurring":false},{"class":"error/c","rows":50,"recurring":true}],"routing":[{"decision":"commented","class":"x","ticket":"'"$KP"'-1"}]}'
rv_write 2026-11-05 '2 hours' "$rv_json_filed"
same 'a fresh review reads its age, failures, new classes, big new classes and filed keys, and a sidecar with a capped routing row adds no CAPPED flag (decision 593, decision 941)' "$(rv_tick | review_of)" '2026-11-05:2h:100:2:1:'"$KP"'-9256+'"$KP"'-9257'
contains 'verbose labels the failure review (decision 593)' "$(rv_tick --verbose)" 'failure review: 2026-11-05:2h:100:2:1:'
rv_write 2026-11-05 '30 hours' "$rv_json_filed"
same 'a review older than 26 h reads STALE (decision 593)' "$(rv_tick | review_of)" '2026-11-05:30h:100:2:1:'"$KP"'-9256+'"$KP"'-9257:STALE'
rv_write 2026-11-05 '3 hours' "$rv_json_quiet"
same 'a 1-count new class files nothing and flags nothing (decision 593)' "$(rv_tick | review_of)" '2026-11-05:3h:100:1:0:-'
rm -f "$rv/failure-review-2026-11-05.json"
same 'a review with no sidecar reads ? for the counts (decision 593)' "$(rv_tick | review_of)" '2026-11-05:3h:?:?:?:-'
rm -f "$rv"/*
not_contains 'no review file leaves review= off the line (decision 593)' "$(rv_tick)" 'review='
rm -rf "$rv"

PH="$W/ph"; mkdir -p "$PH/rel/v1.1.3" "$PH/state" "$PH/handover"
printf '{}\n' > "$PH/rel/v1.1.3/release.json"
PH_STEM=HIMMEL-nextleg-2026-11-15PH-roadmap-chief
ph_doc="$PH/handover/$PH_STEM.md"
ph_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ph_state() {
    jq -n --argjson w "$1" --argjson a "$2" --arg s "${3:-OK}" --arg t "${4:-$(ph_now)}" \
        '{ts: $t, status: $s, words_records: $w, asks_operator_keys: $a}' > "$PH/state/release-state-$PH_STEM.json"
}
ph_words='[{"id":"O-v1.1.3-0001","decision":"9","keys":["'"$KP"'-46","'"$KP"'-47","'"$KP"'-48","'"$KP"'-49","'"$KP"'-50","'"$KP"'-51","'"$KP"'-53","APP2-46","MY_APP-46"],"op":"none","verbatim":"Approved one more round"}]'
ph_mk() { printf '%s\n' '# chief' '' '## Live state' "$@" '' '## Results' > "$ph_doc"; }
ph_env() { HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$PH/state" "$@"; }
ph_holds() { ph_env bash "$SUT" --pool-holds --doc "$ph_doc" 2>/dev/null; }
ph_pd() { ph_env bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null; }
ph_file="$PH/state/pool-holds-$PH_STEM.json"
ph_class() { jq -r --arg k "HIMMEL-$1" '.rows[] | select(.key == $k) | .class' "$ph_file" 2>/dev/null; }
ph_unres() { printf '%s\n' "$1" | grep "^# pool-unresolved [a-z-]* HIMMEL-$2 "; }
for n in 4 41 42 43 44 45 46 47 48 49 50 51 52 53 54 8 55; do printf '# disposition HIMMEL-%s listed LOCAL\n' "$n"; done > "$PH/rows"
for n in APP2-46 MY_APP-46 APP2-54 MY_APP-54; do printf '# disposition %s listed LOCAL\n' "$n"; done >> "$PH/rows"
ph_mk 'release: v1.1.3' \
    'pool-disposition: '"$KP"'-4 question operator decision 268' \
    'pool-disposition: '"$KP"'-41 close the ticket is obsolete' \
    'pool-disposition: '"$KP"'-42 hold until the release' \
    'pool-disposition: '"$KP"'-43 park for now' \
    'pool-disposition: '"$KP"'-44 question ask the operator' \
    'pool-disposition: '"$KP"'-45 slice later' \
    'pool-disposition: '"$KP"'-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-47 hold until the release authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-48 park for now authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-50 slice later authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-51 question the operator said so authority=decision-9' \
    'pool-disposition: '"$KP"'-52 question operator decision 268 authority=decision-268' \
    'pool-disposition: '"$KP"'-53 question a legacy row authority=O-v1.1.3-0002' \
    'pool-disposition: '"$KP"'-54 slice '"$KP"'-900' \
    'pool-disposition: '"$KP"'-8 slice '"$KP"'-900' \
    'pool-disposition: APP2-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: MY_APP-46 close obsolete authority=O-v1.1.3-0001' \
    'pool-disposition: APP2-54 slice APP2-900' \
    'pool-disposition: MY_APP-54 slice MY_APP-900' \
    'pool-disposition: '"$KP"'-77 park the operator asked for it' \
    'pool-disposition: '"$KP"'-78 park not asked'
ph_state "$ph_words" '["'"$KP"'-77"]'
mkdir -p "$PH/decisions"; printf 'keep it, '"$KP"'-52\n' > "$PH/decisions/verbatim-decision-268.txt"
ph_out="$(ph_holds)"; ph_rc=$?
same 'the pool-holds step exits 0' "$ph_rc" 0
contains 'the pool-holds step names the unhandled lines' "$ph_out" 'pool-holds='
ph_pdo="$(ph_pd)"
contains 'a bare question line counts as unhandled' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-4 '
for n in 41 42 43 44 45; do
    contains "every give-up verb needs a form: bare HIMMEL-$n is no-authority" "$ph_pdo" "# pool-unresolved no-authority HIMMEL-$n "
done
for n in 46 47 48 49 50; do
    same "every give-up verb needs a form: HIMMEL-$n with a valid authority= is handled" "$(ph_unres "$ph_pdo" "$n")" ""
done
same 'a words O- record naming the key is handled, and the holds row carries the words' \
    "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | "\(.class)|\(.words)"' "$ph_file" 2>/dev/null)" 'authority|Approved one more round'
same 'decision-<n> resolves through words_records only: decision-9 names the key' "$(ph_class 51)" authority
same 'decision-<n> resolves through words_records only: a decision file on disk does not help' "$(ph_class 52)" invalid
contains 'and the invalid line is unresolved with its reason' "$ph_pdo" '# pool-unresolved invalid '"$KP"'-52 authority=decision-268 names no record of the operator'"'"'s words for '"$KP"'-52'
same 'a legacy O- row is not authority' "$(ph_class 53)" invalid
same 'a slice naming a key reads unchecked when the step had no mirror (mirror_fresh false)' \
    "$(ph_unres "$ph_pdo" 54)" '# pool-unresolved unchecked '"$KP"'-54 the Jira mirror is stale or incomplete: '"$KP"'-54 slice '"$KP"'-900'
ph_kclass() { jq -r --arg k "$1" '.rows[] | select(.key == $k) | .class' "$ph_file" 2>/dev/null; }
for kg in APP2 MY_APP; do
    same "(10306) $kg: a close line with an authority= record naming its key is handled" "$(ph_kclass "$kg-46")" authority
    same "(10306) $kg: a slice naming a key of its own project is not a give-up line" "$(ph_kclass "$kg-54")" ''
    same "(10306) $kg: a slice naming a key reads unchecked when the step had no mirror" \
        "$(printf '%s\n' "$ph_pdo" | grep "^# pool-unresolved [a-z-]* $kg-54 ")" "# pool-unresolved unchecked $kg-54 the Jira mirror is stale or incomplete: $kg-54 slice $kg-900"
done
contains 'a free-text slice needs a form' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-45 '
contains 'an off-pool operator key is checked' "$ph_pdo" '# pool-unresolved no-authority '"$KP"'-77 '
contains 'an off-pool key the operator did not ask for stays invalid as today' "$ph_pdo" '# pool-unresolved invalid '"$KP"'-78 malformed, duplicate or unknown'
same 'chief-wait'"'"'s call reads the same file (same classes)' \
    "$(printf '%s\n' "$(cat "$PH/rows")" | ph_env env DOC='' bash "$SUT" --pool-dispositions --doc "$ph_doc" 2>/dev/null)" "$ph_pdo"
mkdir -p "$PH/mirror"; printf '{"lastSync":"%s","total":1,"project":"HIMMEL"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$PH/mirror/.cursor.json"
ph_env bash "$SUT" --pool-holds --doc "$ph_doc" --mirror "$PH/mirror" > /dev/null 2>&1
same 'a slice naming a key keeps today'"'"'s rule when the step read a fresh mirror' "$(ph_unres "$(ph_pd)" 54)" ''
ph_holds > /dev/null
ph_series="$KP-4,$KP-41"
contains 'the no-doc call still prints pool-keys' \
    "$(printf 'SERIES\tser-1\t%s\n' "$ph_series" | ph_env env DOC='' bash "$SUT" --pool-dispositions 2>/dev/null)" "# pool-keys 1 SERIES $ph_series"

rm -f "$PH/state/release-state-$PH_STEM.json"; ph_holds > /dev/null
same 'missing inputs: no state file reads an authority= line unchecked' "$(ph_class 49)" unchecked
contains 'and names the missing input' "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | .reason' "$ph_file")" 'no release state file'
ph_state "$ph_words" '[]' OK "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)"; ph_holds > /dev/null  # gnu-ok: chief kit is Linux-only
same 'missing inputs: a state file older than the holds window reads unchecked' "$(ph_class 49)" unchecked
ph_state "$ph_words" '[]' UNKNOWN; ph_holds > /dev/null
same 'missing inputs: a state that is not OK reads unchecked' "$(ph_class 49)" unchecked
printf '{"ts": ' > "$PH/state/release-state-$PH_STEM.json"
ph_rc=0; ph_holds > /dev/null || ph_rc=$?
same 'a corrupt state file never fails the step' "$ph_rc" 0
same 'a corrupt state file reads an authority= line unchecked' "$(ph_class 49)" unchecked

ph_state "$ph_words" '["'"$KP"'-77"]'; ph_holds > /dev/null
rm -f "$ph_file"
ph_pdo="$(ph_pd)"
contains 'a missing holds file reads every give-up line unchecked' "$ph_pdo" '# pool-unresolved unchecked '"$KP"'-49 no holds file'
contains 'and a bare one too, never an all-clear' "$ph_pdo" '# pool-unresolved unchecked '"$KP"'-4 '
same 'a slice naming a key is not a give-up line' "$(ph_unres "$ph_pdo" 54)" ''
ph_holds > /dev/null; touch -d '31 minutes ago' "$ph_file"  # gnu-ok: chief kit is Linux-only
contains 'an old holds file reads every give-up line unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-49 the holds file is older than 30 min'
ph_holds > /dev/null
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
contains 'a line changed since the holds run reads unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-4 the line changed since the holds run'
ph_mk 'release: v1.1.4' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
contains 'a holds file written for another release reads unchecked' "$(ph_pd)" '# pool-unresolved unchecked '"$KP"'-49 the holds file was written for release v1.1.3'
jq '.release = "v1.1.2"' "$PH/state/release-state-$PH_STEM.json" > "$PH/state/rs.tmp" && mv "$PH/state/rs.tmp" "$PH/state/release-state-$PH_STEM.json"
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001'
ph_holds > /dev/null
same 'a release state of another release reads authority unchecked' "$(ph_class 49)" unchecked
ph_mk 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-4 question operator decision 268 and more'
ph_holds > /dev/null
same 'a doc with no release line in a declaring bucket reads unchecked' "$(ph_class 49)" unchecked
contains 'and says why' "$(jq -r '.rows[] | select(.key == "'"$KP"'-49") | .reason' "$ph_file")" 'the doc has no release: line'
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-4 question operator decision 268'
ph_nl="$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-holds --doc "$ph_doc" 2>/dev/null)"
same 'a bucket with no declaration keeps today'"'"'s rule: the step says so' "$ph_nl" 'pool-holds=off:no-ledger'
ph_nlo="$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null)"
same 'a bucket with no declaration keeps today'"'"'s rule: a bare question is dispositioned' "$(ph_unres "$ph_nlo" 4)" ''
rm -f "$ph_file"
same 'with no declaration a missing holds file changes nothing' "$(ph_unres "$(TICK_STATE_DIR="$PH/state" bash "$SUT" --pool-dispositions --doc "$ph_doc" < "$PH/rows" 2>/dev/null)" 4)" ''

PHM="$PH/mirror/HIMMEL"; mkdir -p "$PHM"
printf '#!/usr/bin/env bash\nprintf "not json"\n' > "$PH/rmq-probe"; chmod +x "$PH/rmq-probe"
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-49 question one more round authority=O-v1.1.3-0001' 'pool-disposition: '"$KP"'-52 question x authority=the-boss'
printf '{"ts": ' > "$PH/state/release-state-$PH_STEM.json"; rm -f "$ph_file"
ph_rc=0
ph_tick="$(ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_RMQ_PROBE="$PH/rmq-probe" TOKEN='' bash "$SUT" --doc "$ph_doc" 2>/dev/null)" || ph_rc=$?
same 'a corrupt state file never fails the tick (rc 0)' "$ph_rc" 0
contains 'the tick still prints with invalid lines' "$ph_tick" 'TICK '
same 'the tick ran the pool-holds step: the authority= line reads unchecked' "$(ph_class 49)" unchecked
same 'and the invalid line is invalid' "$(ph_class 52)" invalid

ph_field() { jq -r --arg k "HIMMEL-$1" --arg f "$2" '.rows[] | select(.key == $k) | .[$f] | tostring' "$ph_file" 2>/dev/null; }
mk_ph() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "Medium"\nlabels: []\nfixVersions: %s\nparent: null\n---\n\n# HIMMEL-%s: t\n' \
        "$1" "$2" "$3" "$4" "$1" > "$PHM/HIMMEL-$1.md"
}
mk_ph 901 "To Do" "To Do" '[]'
mk_ph 902 Done Done '[]'
mk_ph 903 "To Do" "To Do" '["v1.1.3"]'
mk_ph 904 "To Do" "To Do" '[]'
printf 'v1.1.3\tfalse\t\n' > "$PH/mirror/HIMMEL.versions.tsv"
printf '{"lastSync":"%s","total":4,"project":"HIMMEL"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$PHM/.cursor.json"
mkdir -p "$PH/w"; ph_w="$PH/w/$KP-901-N1-x-2026-11-15.md"
printf '# w\n\n## Results\n- 10:00 LIVE — on it\n' > "$ph_w"
printf '#!/usr/bin/env bash\necho "status: FRESH"\nexit 11\n' > "$PH/lock-held.sh"; chmod +x "$PH/lock-held.sh"
printf '4999\tfeat/other\tfalse\tme\tfalse\n5001\tfeat/'"$kp"'-904-x\tfalse\tme\tfalse\n4761\tupstream/fix\tfalse\tbob\ttrue\n' > "$PH/open-prs.tsv"
cat > "$PH/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PH_GH_LOG"
[ -z "${PH_GH_FAIL:-}" ] || exit 1
case "$*" in *"api graphql"*) ;; *) exit 1 ;; esac
out=""
for n in $(printf '%s\n' "$*" | grep -o 'issueOrPullRequest(number:[0-9]*)' | grep -o '[0-9][0-9]*'); do
    s="$(printf '%s\n' "${PH_GH_STATES:-}" | tr ',' '\n' | sed -n "s/^$n://p")"
    if [ -n "$s" ]; then out="$out${out:+,}\"p$n\":{\"__typename\":\"PullRequest\",\"state\":\"$s\"}"; else out="$out${out:+,}\"p$n\":null"; fi
done
printf '{"data":{"repository":{%s}}}\n' "$out"
STUB
chmod +x "$PH/gh"
ph_day() { date -u -d "$1" +%Y-%m-%d; }  # gnu-ok: chief kit is Linux-only
ph_wake() { ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh" PH_GH_LOG="$PH/gh.log" PH_GH_STATES="${PH_GH_STATES:-4999:OPEN,5001:OPEN,4761:OPEN,3905:MERGED}" \
    bash "$SUT" --pool-holds --doc "$ph_doc" --repo "$PH" "$@" 2>/dev/null; }
ph_state "$ph_words" '[]'
ph_mk 'release: v1.1.3' \
    "pool-disposition: $KP-60 park until then wake=date:$(ph_day '+3 days')" \
    "pool-disposition: $KP-61 park until then wake=date:$(ph_day yesterday)" \
    "pool-disposition: $KP-62 park until then wake=date:$(ph_day '+30 days')" \
    'pool-disposition: '"$KP"'-63 hold after it wake=done:'"$KP"'-901' \
    'pool-disposition: '"$KP"'-64 hold after it wake=done:'"$KP"'-904' \
    'pool-disposition: '"$KP"'-65 hold after it wake=done:'"$KP"'-902' \
    'pool-disposition: '"$KP"'-66 hold after it wake=done:'"$KP"'-903' \
    'pool-disposition: '"$KP"'-67 hold for a file wake=file:relative/x' \
    'pool-disposition: '"$KP"'-68 hold for a file wake=file:/etc/x' \
    "pool-disposition: $KP-69 hold for a file wake=file:$PH/state/../x" \
    "pool-disposition: $KP-70 hold for a file wake=file:$PH/state/flag-not-yet" \
    'pool-disposition: '"$KP"'-71 hold on the merge wake=pr-4999-merge' \
    'pool-disposition: '"$KP"'-72 hold on the merge wake=pr:777' \
    'pool-disposition: '"$KP"'-46 close obsolete authority=O-v1.1.3-0001 wake=date:2026-13-45' \
    "pool-disposition: $KP-73 park for now authority=bogus wake=date:$(ph_day '+3 days')" \
    'pool-disposition: '"$KP"'-74 hold waits on PR 4761 wake=pr:4761' \
    'pool-disposition: '"$KP"'-75 park soon wake=sometime' \
    'pool-disposition: APP2-65 hold after it wake=done:APP2-902' \
    'pool-disposition: MY_APP-65 hold after it wake=done:MY_APP-902'
for kg in APP2 MY_APP; do
    printf -- '---\nkey: "%s-902"\ntype: "Task"\nstatus: "Done"\nstatusCategory: "Done"\npriority: "Medium"\nlabels: []\nfixVersions: []\nparent: null\n---\n\n# %s-902: t\n' "$kg" "$kg" > "$PHM/$kg-902.md"
done
: > "$PH/gh.log"
ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'a near date holds nothing (decisions 1281, 1282)' "$(ph_class 60)|$(ph_field 60 reason)" 'no-authority|wake=date holds nothing: no live holder (decisions 1281, 1282)'
same 'a past date never fires and holds nothing' "$(ph_class 61)|$(ph_field 61 fired)" 'no-authority|false'
same 'a date more than 7 days out is a timer like any date, not invalid' "$(ph_class 62)" no-authority
same 'done: with no owner found and no fleet manifest read is unchecked, never no-authority' "$(ph_class 63)" unchecked
same 'done: on a key an open PR'"'"'s head branch names is handled' "$(ph_class 64)" wake
same 'done: on a Done key is fired, never invalid' "$(ph_class 65)|$(ph_field 65 fired)" 'no-authority|true'
same 'done: on a key only in the current version is no owner: unchecked with no manifest read' "$(ph_class 66)" unchecked
for kg in APP2 MY_APP; do
    same "(10306) $kg: done: on a Done key with a digit or an underscore is fired" "$(ph_kclass "$kg-65")|$(jq -r --arg k "$kg-65" '.rows[] | select(.key == $k) | .fired | tostring' "$ph_file")" 'no-authority|true'
done
same 'file: with a relative path is invalid' "$(ph_class 67)" invalid
same 'file: outside the handover root and the state dir is invalid' "$(ph_class 68)" invalid
same 'file: with a .. segment is invalid' "$(ph_class 69)" invalid
same 'file: under the state dir holds nothing (ruling (a))' "$(ph_class 70)|$(ph_field 70 reason)" 'no-authority|wake=file holds nothing: no live holder (decisions 1281, 1282)'
same 'wake=pr-<n>-merge on an open PR is handled' "$(ph_class 71)" wake
same 'wake=pr:<n> GitHub cannot resolve on a successful read is invalid' "$(ph_class 72)|$(ph_field 72 reason)" 'invalid|PR 777 not found'
same 'an invalid part wins: a valid authority beside an invalid wake' "$(ph_class 46)" invalid
same 'an invalid part wins: an invalid authority beside a valid wake' "$(ph_class 73)" invalid
same 'an unknown wake form is invalid' "$(ph_class 75)" invalid
same 'the PR read names exactly the cited PRs in one call' "$(grep -c 'api graphql' "$PH/gh.log")" 1
same 'the holds file carries the PR state map' "$(jq -r '.prs | to_entries | map("\(.key)=\(.value)") | join(",")' "$ph_file")" '4761=OPEN,4999=OPEN'
same 'outside from the real read: a cross-repository PR with no manifest reads null' "$(ph_field 74 outside)" null
printf '{"schema":1,"workers":[]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'outside from the real read: a cross-repository PR with no watch row is outside' "$(ph_field 74 outside)" true
printf '{"schema":1,"workers":[],"watch":[{"pr":4761,"repo":""}]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'outside from the real read: a watch row makes it a live wake' "$(ph_field 74 outside)" false
TICKET_STATUS_QUEUE_LOCK="$PH/lock-held.sh" ph_wake --open-prs "$PH/open-prs.tsv" --workers "$ph_w" > /dev/null
same 'done: on a key a live --workers worker holds is handled' "$(ph_class 63)" wake
jq -n --arg d "$ph_w" '{schema: 1, workers: [{doc: $d}]}' > "$PH/manifest.json"
TICKET_STATUS_QUEUE_LOCK="$PH/lock-held.sh" ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'done: on a key a live manifest worker holds is handled' "$(ph_class 63)" wake
ph_rc=0; PH_GH_FAIL=1 ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null || ph_rc=$?
same 'a failed PR read never fails the step' "$ph_rc" 0
same 'a failed PR read is unchecked, neither invalid nor fired' "$(ph_class 71)|$(ph_field 71 fired)" 'unchecked|false'
same 'and a not-found PR is unchecked too' "$(ph_class 72)" unchecked
ph_wake > /dev/null
same 'an unread open-PR list leaves done: worked test unchecked' "$(ph_class 63)" unchecked
same 'and done: in the current version reads unchecked too: a fixVersion holds nothing' "$(ph_class 66)" unchecked
ph_mk 'release: v1.1.3' "pool-disposition: $KP-60 park until then wake=date:$(ph_day '+3 days')" 'pool-disposition: '"$KP"'-63 hold after it wake=done:'"$KP"'-903'
: > "$PH/gh.log"
ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'no PR target, no gh call' "$(wc -l < "$PH/gh.log" | tr -d ' ')" 0
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-71 hold on the merge wake=pr-4999-merge'
printf '#!/usr/bin/env bash\nexit 1\n' > "$PH/gh-fail"; chmod +x "$PH/gh-fail"
ph_state "$ph_words" '[]'; rm -f "$ph_file"
ph_rc=0
ph_tick="$(ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh-fail" GH_READ_BIN="$PH/gh-fail" TOKEN='' bash "$SUT" --doc "$ph_doc" 2>/dev/null)" || ph_rc=$?
same 'a failing gh never fails the tick (rc 0)' "$ph_rc" 0
contains 'and the tick still prints' "$ph_tick" 'TICK '
same 'and the PR-dependent line reads unchecked' "$(ph_class 71)" unchecked
mk_ph 90 "To Do" "To Do" '[]'
ph_mk 'release: v1.1.3' 'pool-disposition: '"$KP"'-76 hold after it wake=done:'"$KP"'-90'
printf '{"schema":1,"workers":[]}\n' > "$PH/manifest.json"
ph_wake --open-prs "$PH/open-prs.tsv" --workers-from "$PH/manifest.json" > /dev/null
same 'done: never matches a longer key in a head branch' "$(ph_class 76)|$(ph_field 76 reason)" 'no-authority|done:'"$KP"'-90 has no live owner'
ph_state "$ph_words" '[]'
: > "$PH/state/flag-present"
ph_mk 'release: v1.1.3' \
    'pool-disposition: '"$KP"'-79 question not in the record authority=O-v1.1.3-0001' \
    'pool-disposition: '"$KP"'-83 question not in the record authority=decision-9' \
    'pool-disposition: '"$KP"'-56 hold on the merge wake=pr:3905' \
    'pool-disposition: '"$KP"'-57 hold on the close wake=pr:3906' \
    "pool-disposition: $KP-58 hold for a file wake=file:$PH/state/flag-present"
PH_GH_STATES=3905:MERGED,3906:CLOSED ph_wake --open-prs "$PH/open-prs.tsv" > /dev/null
same 'a real O- record that does not name the key is not authority' "$(ph_class 79)" invalid
same 'a real decision-<n> record that does not name the key is not authority' "$(ph_class 83)" invalid
same 'a wake on a merged PR fired and holds nothing' "$(ph_class 56)|$(ph_field 56 fired)" 'no-authority|true'
same 'a wake on a closed PR fired and holds nothing' "$(ph_class 57)|$(ph_field 57 fired)" 'no-authority|true'
same 'a file: wake on a file that exists never fires and holds nothing' "$(ph_class 58)|$(ph_field 58 fired)" 'no-authority|false'
rm -f "$PH/state/pool-lines.tsv"; mkdir "$PH/state/pool-lines.tsv"
ph_rc=0
ph_env env NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh-fail" TOKEN='' bash "$SUT" --doc "$ph_doc" > /dev/null 2>&1 || ph_rc=$?
same 'a failed pool-holds step still leaves the tick at rc 0' "$ph_rc" 0
same 'and removes the previous holds file, so the lines read unchecked' "$([ -e "$ph_file" ] && echo kept || echo gone)" gone
rmdir "$PH/state/pool-lines.tsv"

PA="$PH/age"; mkdir -p "$PA/docs"
pa_line='pool-disposition: '"$KP"'-80 park for now'
pa_doc() {
    local s="$1"; shift
    printf '%s\n' '# chief' '' 'release: v1.1.3' '' '## Live state' "$@" 'pool-disposition: '"$KP"'-81 park the other one' '' '## Results' > "$PA/docs/$s.md"
    printf '%s' "$PA/docs/$s.md"
}
pa_run() {
    local st="$1" now="$2" s="$3"; shift 3
    HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$st" TICK_NOW="$now" bash "$SUT" --pool-holds --doc "$(pa_doc "$s" "$@")" > /dev/null 2>&1
}
pa_age() { jq -r --arg f "$3" '.rows[] | select(.key == "'"$KP"'-80") | .[$f] | tostring' "$1/pool-holds-$2.json" 2>/dev/null; }
pa_n=HIMMEL-nextleg-2026-11-0
st="$PA/s-seed"; mkdir -p "$st"
for s in 1SA 2SB 3SC; do pa_doc "${pa_n}${s}-roadmap-chief" "$pa_line" > /dev/null; done
printf '%s\n' "$PA/docs/${pa_n}1SA-roadmap-chief.md" "$PA/docs/${pa_n}2SB-roadmap-chief.md" "$PA/docs/${pa_n}3SC-roadmap-chief.md" > "$PA/seed.list"
TICK_STATE_DIR="$st" TICK_NOW=2026-11-05T12:00:00Z bash "$SUT" --pool-holds --seed-age "$PA/seed.list" > /dev/null 2>&1
same 'the seed mode appends one row per doc and writes no holds file' "$(wc -l < "$st/pool-lines.tsv" | tr -d ' '):$(find "$st" -name 'pool-holds-*.json' | wc -l | tr -d ' ')" '3:0'
same 'a seeded row is stamped with the doc'"'"'s filename date' "$(head -n 1 "$st/pool-lines.tsv" | cut -f1)" '2026-11-01T00:00:00Z'
pa_run "$st" 2026-11-05T12:00:00Z "${pa_n}3SC-roadmap-chief" "$pa_line"
same 'seeding three stems in order gives age_gen 3' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" age_gen)" 3
same 'and age_days follows the filename dates' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" age_days)" 4
same 'and first_seen is the first stem'"'"'s date' "$(pa_age "$st" "${pa_n}3SC-roadmap-chief" first_seen)" '2026-11-01T00:00:00Z'
st="$PA/s-seq"; mkdir -p "$st"
pa_run "$st" 2026-11-05T10:00:00Z "${pa_n}1AA-roadmap-chief" "$pa_line"
same 'a first generation is age_gen 1' "$(pa_age "$st" "${pa_n}1AA-roadmap-chief" age_gen)" 1
pa_run "$st" 2026-11-05T11:00:00Z "${pa_n}1AB-roadmap-chief" "$pa_line"
same 'the next stem of the lineage with the same line gives age_gen 2' "$(pa_age "$st" "${pa_n}1AB-roadmap-chief" age_gen)" 2
pa_run "$st" 2026-11-05T11:30:00Z "${pa_n}1AB-roadmap-chief" "$pa_line"
same 'the same stem again stays at 2' "$(pa_age "$st" "${pa_n}1AB-roadmap-chief" age_gen)" 2
same 'an unchanged line set appends no row' "$(grep -c "${pa_n}1AB" "$st/pool-lines.tsv")" 1
pa_run "$st" 2026-11-05T12:00:00Z "${pa_n}1ZZ-chief"
pa_run "$st" 2026-11-05T12:30:00Z "${pa_n}1AC-roadmap-chief" "$pa_line"
same 'a stem of another lineage without the line never resets' "$(pa_age "$st" "${pa_n}1AC-roadmap-chief" age_gen)" 3
pa_run "$st" 2026-11-05T13:00:00Z "${pa_n}1AD-roadmap-chief"
pa_run "$st" 2026-11-05T14:00:00Z "${pa_n}1AE-roadmap-chief" "$pa_line"
same 'a stem of the lineage without the line resets the age to 1' "$(pa_age "$st" "${pa_n}1AE-roadmap-chief" age_gen)" 1
st="$PA/s-days"; mkdir -p "$st"
pa_doc HIMMEL-nextleg-2026-10-28CA-roadmap-chief "$pa_line" > /dev/null
pa_doc HIMMEL-nextleg-2026-10-01OLD-roadmap-chief "$pa_line" > /dev/null
printf '%s\n' "$PA/docs/HIMMEL-nextleg-2026-10-01OLD-roadmap-chief.md" "$PA/docs/HIMMEL-nextleg-2026-10-28CA-roadmap-chief.md" > "$PA/seed2.list"
TICK_STATE_DIR="$st" TICK_NOW=2026-11-05T00:00:00Z bash "$SUT" --pool-holds --seed-age "$PA/seed2.list" > /dev/null 2>&1
pa_run "$st" 2026-11-05T00:00:00Z HIMMEL-nextleg-2026-11-05CB-roadmap-chief "$pa_line"
same 'age_days from a seeded first-seen 8 days back is 8' "$(pa_age "$st" HIMMEL-nextleg-2026-11-05CB-roadmap-chief age_days)" 8
same 'a stem unseen for 14 days is pruned' "$(grep -c 'OLD-roadmap-chief' "$st/pool-lines.tsv")" 0
st="$PA/s-long"; mkdir -p "$st"
pa_run "$st" 2026-11-01T00:00:00Z "${pa_n}1LA-roadmap-chief" "$pa_line"
pa_run "$st" 2026-11-10T00:00:00Z "${pa_n}1LA-roadmap-chief" "$pa_line"
pa_run "$st" 2026-11-20T00:00:00Z "${pa_n}1LB-roadmap-chief" "$pa_line"
same 'a stem seen unchanged for over 14 days is never pruned while it is read' "$(pa_age "$st" "${pa_n}1LB-roadmap-chief" age_gen)" 2

GD="$PA/golden"; mkdir -p "$GD/state" "$GD/docs"
gd_l1='pool-disposition: '"$KP"'-1 question one more round authority=O-v1.1.3-0001'
gd_l2='pool-disposition: '"$KP"'-2 park operator words: hold it'
gd_l3='pool-disposition: '"$KP"'-3 hold on the merge wake=pr:4999'
gd_l4='pool-disposition: '"$KP"'-4 hold on the other merge wake=pr:4998'
gd_l5='pool-disposition: '"$KP"'-5 park until then wake=date:2026-11-18'
gd_doc() { printf '%s\n' '# chief' '' 'release: v1.1.3' '' '## Live state' "${@:2}" '' '## Results' > "$GD/docs/HIMMEL-nextleg-$1-roadmap-chief.md"; }
gd_doc 2026-11-08GA "$gd_l2" "$gd_l3"
gd_doc 2026-11-09GB "$gd_l2" "$gd_l3" "$gd_l4"
gd_doc 2026-11-15GD "$gd_l1" "$gd_l2" "$gd_l3" "$gd_l4" "$gd_l5"
printf '%s\n' "$GD/docs/HIMMEL-nextleg-2026-11-08GA-roadmap-chief.md" "$GD/docs/HIMMEL-nextleg-2026-11-09GB-roadmap-chief.md" > "$GD/seed.list"
TICK_STATE_DIR="$GD/state" TICK_NOW=2026-11-15T12:00:00Z bash "$SUT" --pool-holds --seed-age "$GD/seed.list" > /dev/null 2>&1
jq -n '{ts: "2026-11-15T12:00:00Z", status: "OK", words_records: [{id: "O-v1.1.3-0001", decision: "9", keys: ["'"$KP"'-1"], op: "none", verbatim: "Approved one more round"}], asks_operator_keys: []}' \
    > "$GD/state/release-state-HIMMEL-nextleg-2026-11-15GD-roadmap-chief.json"
printf '4999\tfeat/a\tfalse\tme\tfalse\n4998\tfeat/b\tfalse\tme\tfalse\n' > "$GD/open.tsv"
HIMMEL_RELEASE_STATE_DIR="$PH/rel" TICK_STATE_DIR="$GD/state" TICK_NOW=2026-11-15T12:00:00Z NEXT_DISPATCH_MIRROR="$PHM" TICK_GH_CMD="$PH/gh" PH_GH_LOG="$PH/gh.log" \
    PH_GH_STATES=4999:OPEN,4998:OPEN bash "$SUT" --pool-holds --doc "$GD/docs/HIMMEL-nextleg-2026-11-15GD-roadmap-chief.md" --open-prs "$GD/open.tsv" > /dev/null 2>&1
same 'golden holds file: the producer output equals fixtures/pool-holds-golden.json' \
    "$(jq -S 'del(.doc)' "$GD/state/pool-holds-HIMMEL-nextleg-2026-11-15GD-roadmap-chief.json" 2>/dev/null)" "$(sed "s/@@KP@@/$KP/g" "$HERE/fixtures/pool-holds-golden.json" | jq -S 'del(.doc)' 2>/dev/null)"

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-fields-late-holds.sh'
    exit 0
fi
printf 'FAIL - test-tick-fields-late-holds.sh (%s failure(s))\n' "$fails"
exit 1
