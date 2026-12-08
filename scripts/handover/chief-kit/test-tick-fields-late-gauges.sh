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

cat > "$W/df-stub.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = -P ] && [ "$2" = "$TICK_TMP_DIR" ] || exit 1
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'tmpfs 1000 %s %s %s%% /tmp\n' "$STUB_TMP_PCT" "$((1000 - STUB_TMP_PCT))" "$STUB_TMP_PCT"
STUB
chmod +x "$W/df-stub.sh"
tmp_run() { STUB_TMP_PCT="$1" TICK_TMP_DIR="$W" TICK_DF="$W/df-stub.sh" bash "$SUT" "${@:2}"; }
contains 'tmp= shows the /tmp percentage below the warn level' "$(tmp_run 42)" ' tmp=42'
not_contains 'tmp= has no ! below 80' "$(tmp_run 79)" ' tmp=79!'
contains 'tmp= carries ! at 80' "$(tmp_run 80)" ' tmp=80!'
contains 'tmp= carries ! above 80' "$(tmp_run 97)" ' tmp=97!'
contains 'verbose labels tmp' "$(tmp_run 42 --verbose)" 'tmp: 42'
not_contains 'tmp= is absent when the dir is unreadable' "$(bash "$SUT")" ' tmp='
IFS= read -r cw_loop <<'LOOP'
for f in $(awk -F'\t' '$0 !~ /^#/ && $5 == "key" && $1 != "usage" { print $1 }' "$HERE/wake-rules.tsv"); do
LOOP
# shellcheck disable=SC2016  # the text searched for is the loop's own, not an expansion
cw_have="$(grep -F -e 'for f in $(awk' "$HERE/chief-wait.sh" | sed -E 's/^[[:space:]]+//')"
cw_keys=""
if [ "$cw_have" = "$cw_loop" ]; then
    # shellcheck disable=SC2016  # $4 is awk's field, not an expansion
    cw_prog="$(printf '%s' "$cw_loop" | awk -F"'" '{ print $4 }')"
    cw_keys=" $(awk -F'\t' "$cw_prog" "$HERE/wake-rules.tsv" | tr '\n' ' ')"
fi
contains "chief-wait's wake key list was found" "$cw_keys" ' vmrun '
not_contains "tmp= is not in chief-wait's wake key" "$cw_keys" ' tmp'
cired_tick() { STUB_CIRED_OUT="$1" bash "$SUT" 2>/dev/null; }
contains 'cired= prints the open ci-red issue count' "$(cired_tick 3)" ' cired=3 '
contains 'a failed ci-red read prints cired=unknown' "$(STUB_CIRED_RC=1 bash "$SUT" 2>/dev/null)" ' cired=unknown '
contains 'a non-count ci-red read prints cired=unknown' "$(cired_tick 'oops')" ' cired=unknown '
contains 'a ci-red count at the read cap prints cired=1000+' "$(cired_tick 1000)" ' cired=1000+ '
not_contains "cired= is not in chief-wait's wake key" "$cw_keys" ' cired'
bw_tick() { STUB_BUDGET_WATCH_OUT="$1" bash "$SUT" "${@:2}" 2>/dev/null; }
contains 'budget-watch= prints the open budget-watch issue count' "$(bw_tick 1)" ' budget-watch=1 '
bw_zero="$(bw_tick 0)"
contains 'a zero budget-watch count still prints a TICK line' "$bw_zero" 'TICK '
not_contains 'budget-watch= is absent at zero' "$bw_zero" ' budget-watch='
contains 'a failed budget-watch read prints budget-watch=unknown' "$(STUB_BUDGET_WATCH_RC=1 bash "$SUT" 2>/dev/null)" ' budget-watch=unknown '
contains 'a non-count budget-watch read prints budget-watch=unknown' "$(bw_tick 'oops')" ' budget-watch=unknown '
not_contains "budget-watch= is not in chief-wait's wake key" "$cw_keys" ' budget-watch'
contains 'verbose prints budget-watch issues: 0 at zero' "$(bw_tick 0 --verbose)" 'budget-watch issues: 0'
contains 'verbose prints budget-watch issues: unknown on a failed read' "$(STUB_BUDGET_WATCH_RC=1 bash "$SUT" --verbose 2>/dev/null)" 'budget-watch issues: unknown'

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

sa_dir="$W/sem5788"
sa_now="$(date +%s)"
mkdir -p "$sa_dir/slot-1" "$sa_dir/slot-2" "$sa_dir/slot-3" "$sa_dir/slot-4" "$sa_dir/slot-5"
sa_dead="$(sh -c 'echo $$')"
# shellcheck source=../../lib/proc-tree.sh
. "$HERE/../../lib/proc-tree.sh"
sa_id="$(proc_tree_process_identity "$$")"
sa_owner() {
    printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\n%s' "$2" "${5-$sa_id}" "$((sa_now - $3))" "${4:+detail=$4$'\n'}" > "$sa_dir/slot-$1/owner"
}
sa_owner 1 $$ 1500 'worker=N3912 range=aaa1111..bbb2222 suites=3'
sa_owner 2 $$ 60 'worker=N3913 range=ccc..ddd suites=9'
sa_owner 3 "$sa_dead" 9000 'worker=N3914 range=eee..fff suites=5'
sa_owner 4 $$ 1300
sa_owner 5 $$ 9000 'worker=N3915 range=ggg..hhh suites=7' 'reused-pid-other-process'
sa_tick() { HIMMEL_SUITE_SEMAPHORE_DIR="$sa_dir" bash "$SUT" "$@" 2>/dev/null; }
sa_out="$(sa_tick)"
contains 'a live slot held past the cap prints its worker, range, suite count and age' "$sa_out" ' slotage=N3912:aaa1111..bbb2222:3suites:25m'
not_contains 'a slot younger than the cap is not listed' "$sa_out" 'N3913'
not_contains 'a slot whose owner is dead is not listed' "$sa_out" 'N3914'
not_contains 'a slot whose pid now names another process is not listed' "$sa_out" 'N3915'
contains 'a slot past the cap with no detail reads ? for each part' "$sa_out" ',?:?:?suites:21m'
contains 'verbose labels slotage' "$(sa_tick --verbose)" 'slot age: N3912:aaa1111..bbb2222:3suites:25m'
contains 'HIMMEL_SUITE_SLOT_CAP lowers the cap' "$(HIMMEL_SUITE_SLOT_CAP=30 sa_tick)" 'N3913:ccc..ddd:9suites:1m'
not_contains 'a raised cap lists nothing' "$(HIMMEL_SUITE_SLOT_CAP=99999 sa_tick)" 'slotage='
not_contains 'no semaphore dir leaves slotage= off the line' "$(HIMMEL_SUITE_SEMAPHORE_DIR="$W/no-sem5788" bash "$SUT" 2>/dev/null)" 'slotage='
not_contains "slotage= is not in chief-wait's wake key" "$cw_keys" 'slotage'
sd_uid=''
sd_default=''
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sd_uid=$((900000 + RANDOM))
    if mkdir "/tmp/himmel-suite-semaphore-$sd_uid.d" 2>/dev/null; then sd_default="/tmp/himmel-suite-semaphore-$sd_uid.d"; break; fi
done
sd_old="$W/sd-tmp/himmel-suite-semaphore.d"
if [ -z "$sd_default" ]; then fail 'no unclaimed fake-uid semaphore dir under the temp dir after 10 tries'; exit 1; fi
trap 'rm -rf "$W" "$sd_default"' EXIT
mkdir -p "$W/sd-bin" "$sd_default/slot-1" "$sd_old/slot-1"
# shellcheck disable=SC2016  # the stub's own $1 and $@ expand when it runs, not here
printf '#!/bin/sh\nif [ "${1-}" = "-u" ]; then echo %s; else exec /usr/bin/id "$@"; fi\n' "$sd_uid" > "$W/sd-bin/id"
chmod +x "$W/sd-bin/id"
printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\ndetail=%s\n' "$$" "$sa_id" "$((sa_now - 1500))" 'worker=N10209 range=ddd..eee suites=4' > "$sd_default/slot-1/owner"
printf 'pid=%s\nidentity=%s\nlabel=run-shell-tests\nstarted=%s\ndetail=%s\n' "$$" "$sa_id" "$((sa_now - 1500))" 'worker=NOLDDIR range=old..old suites=1' > "$sd_old/slot-1/owner"
sd_out="$(env -u HIMMEL_SUITE_SEMAPHORE_DIR PATH="$W/sd-bin:$PATH" TICK_TMPDIR="$W/sd-tmp" bash "$SUT" 2>/dev/null)"
contains 'a slot past the cap in the default dir shows in slotage= whatever TMPDIR the tick runs under' "$sd_out" ' slotage=N10209:ddd..eee:4suites:25m'
not_contains 'the old TMPDIR-keyed dir is no longer read by default' "$sd_out" 'NOLDDIR'
sd_seam="$(HIMMEL_SUITE_SEMAPHORE_DIR="$sa_dir" PATH="$W/sd-bin:$PATH" TICK_TMPDIR="$W/sd-tmp" bash "$SUT" 2>/dev/null)"
contains 'HIMMEL_SUITE_SEMAPHORE_DIR set still picks that dir' "$sd_seam" ' slotage=N3912:aaa1111..bbb2222:3suites:25m'
not_contains 'HIMMEL_SUITE_SEMAPHORE_DIR set ignores the default dir' "$sd_seam" 'N10209'
not_contains 'HIMMEL_SUITE_SEMAPHORE_DIR set ignores the old TMPDIR-keyed dir' "$sd_seam" 'NOLDDIR'
rm -rf "$sd_default"
rm -rf "$sa_dir"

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
cg_seed() {
    rm -f "$cg9247"/*.row "$cg9247/calls" "$cg9247/cache"
    cg_row ci.yml completed success '3 hours' 101
    cg_row ledger-drift.yml completed success '20 hours' 102
    cg_row fork-drift.yml completed success '5 hours' 103
    cg_row pages.yml completed success '9 hours' 104
    cg_row ci-image.yml completed success '3 days' 105
    cg_row macos-cadence.yml completed failure '2 days' 106
    cg_row snyk-weekly.yml completed failure '3 days' 107
}
cg_tick() { CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" "$@" 2>/dev/null; }
cadence_of() { sed -nE 's/.* cadence=([^ ]*).*/\1/p'; }
cg_seed
cg_line="$(cg_tick | cadence_of)"
for cg_name in ci ledger-drift fork-drift pages ci-image macos-cadence snyk-weekly; do
    contains "cadence= carries $cg_name" "$cg_line" "$cg_name:"
done
contains 'a failure run reads RED with its run id' "$cg_line" 'macos-cadence:failure:2d:106:RED'
contains 'a green run carries no flag' "$cg_line" 'ci:success:3h:101,'
contains 'verbose labels the field' "$(cg_tick --verbose)" 'ci cadence: ci:success'
cg_n="$(wc -l < "$cg9247/calls" | tr -d ' ')"
cg_tick >/dev/null
same 'a second tick inside the interval makes no gh call' "$(wc -l < "$cg9247/calls" | tr -d ' ')" "$cg_n"
same 'the first read made one call per workflow' "$cg_n" '7'
CI_CADENCE_INTERVAL_SEC=0 CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" >/dev/null 2>&1
same 'interval 0 reads again' "$(wc -l < "$cg9247/calls" | tr -d ' ')" '14'
cg_seed; cg_row pages.yml completed skipped '4 hours' 204
contains 'a skipped scheduled run reads SKIP' "$(cg_tick | cadence_of)" 'pages:skipped:4h:204:SKIP'
cg_seed; cg_row snyk-weekly.yml completed success '3 days' 205
not_contains 'a gated run that concluded success is not flagged' "$(cg_tick | cadence_of)" 'snyk-weekly:success:3d:205:'
cg_seed; cg_row fork-drift.yml completed success '40 hours' 206
contains 'a scheduled run older than 1.5 periods reads MISSED' "$(cg_tick | cadence_of)" 'fork-drift:success:40h:206:MISSED'
cg_seed; cg_row ci.yml in_progress - '50 hours' 207
not_contains 'a run still in progress is not flagged' "$(cg_tick | cadence_of)" '207:MISSED'
cg_seed
cg_bad="$(CG_FAIL=1 cg_tick)"
same 'an unreadable gh reads cadence=?' "$(printf '%s\n' "$cg_bad" | cadence_of)" '?'
contains 'a tick with gh unreadable still prints its line' "$cg_bad" 'TICK '
printf '%s\n' '#!/bin/sh' 'echo "not a run row"' > "$cg9247/gh-junk"
chmod +x "$cg9247/gh-junk"
rm -f "$cg9247/cache"
not_contains 'a gh answer that is no run row leaves cadence= off the line' "$(CG_DIR="$cg9247" CI_CADENCE_GH="$cg9247/gh-junk" CI_CADENCE_STATE="$cg9247/cache" bash "$SUT" 2>/dev/null)" 'cadence='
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

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-fields-late-gauges.sh'
    exit 0
fi
printf 'FAIL - test-tick-fields-late-gauges.sh (%s failure(s))\n' "$fails"
exit 1
