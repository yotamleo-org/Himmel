#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# billed-exempt: timeout-table entry names offline hermetic test-claude-api.sh, makes no billed call
# scripts/ci/run-shell-tests.sh — discover + run himmel's hermetic shell suites.
#
# Runs every `<scan-root>/**/test-*.sh` EXCEPT the suites listed in SKIP_LIST,
# which need the full agent stack (claude / hermes / docker), a live VM, or
# network / git-remote access — none of which exist on a bare CI runner. That
# SKIP_LIST is the ledger of "what we can't test here"; everything else is
# "what we can".
#
# Finer-grained tables refine that binary. SUITE_CONDITIONAL
# holds a suite back only under --changed-since when nothing it guards changed,
# SUITE_REQUIRE_TOOL is capability-conditional: a suite there
# RUNS on every host that has the tool and is [SKIP]ped loudly with its reason
# where the tool is absent — never dead weight in SKIP_LIST on hosts that DO
# have the capability — and SUITE_TIER is a
# declarative corpus-reduction table gated by env SUITE_TIER_MODE
# (fast|extended|all|pr|daily|flow; unset = all = byte-identical to no filter;
# pr reads scripts/ci/suite-tiers.tsv).
#
# Docs-only fast lane: an extension of the --changed-since
# trigger, not a new flag. When the filter is active and EVERY changed path
# (tracked + untracked) is a *.md file or lives under docs/, no suite here can
# exercise it — the whole corpus is [SKIP]ped, not just the leak-barrier
# suites SUITE_CONDITIONAL guards — and a zero-suites-ran run is reported as a
# genuine pass instead of the false-green refusal. A MIXED diff
# (any non-docs path) does not qualify and falls through to the ordinary
# SKIP_LIST/tier/conditional/capability filtering unchanged.
#
# Phased-CI intent: the first runs are a discovery instrument. A
# suite that fails only because of a missing runner capability gets moved into
# SKIP_LIST (with a reason) until the job is green; a suite that fails for a
# real bug stays red. Keep SKIP_LIST minimal and justified.
#
# Usage:
#   scripts/ci/run-shell-tests.sh                        # run all non-skipped suites under scripts/
#   scripts/ci/run-shell-tests.sh [scan-root]            # run under a different root
#   scripts/ci/run-shell-tests.sh --list [scan-root]     # print run/skip plan, run nothing
#   scripts/ci/run-shell-tests.sh --skip-extra <relpath> # add an ad-hoc skip (repeatable)
#   scripts/ci/run-shell-tests.sh --changed-since <ref>  # additionally skip conditional suites
#                                                        # whose scope is unchanged since <ref>
#   scripts/ci/run-shell-tests.sh --pr <N>               # ALSO post the SUMMARY block as a
#                                                        # comment on PR <N> (opt-in, or env
#                                                        # SUITE_REPORT_PR=N) —
#                                                        # never default-on, never posted
#                                                        # without one of these set
#   --scan-repo-of-script  allow a caller whose cwd is in a DIFFERENT git work tree
#                                                        # than this script's: without it that call
#                                                        # is refused rc 2, because
#                                                        # the runner scans ITS OWN repo
#   --shard <i>/<n>      run only slice <i> of <n> of the final run list
#   --impacted <base>..<head>   run ONLY the suites that reference a file the
#                                                        # range changed: the
#                                                        # one-shot runner for the list
#                                                        # scripts/cr/impacted-suites.sh
#                                                        # prints. A range that does not
#                                                        # resolve is refused (rc 2), never
#                                                        # read as "nothing impacted". Suites
#                                                        # outside <scan-root> are NOTEd, not
#                                                        # run; *.test.mjs suites are not
#                                                        # shell suites and are run by their
#                                                        # own runner.
#
#   Flags may appear before or after the scan-root.
#   scan-root defaults to "scripts" when omitted.
#
#   --changed-since <ref> (or env SUITE_CHANGED_SINCE) is OPT-IN: without it,
#   every suite runs exactly as today. With it, a suite listed in
#   SUITE_CONDITIONAL runs only if a changed path (git diff --name-only <ref>
#   plus untracked) matches its ERE; a non-matching conditional suite is SKIPped
#   with a reason. A default-on filter would silently drop a leak-barrier suite
#   from a clean CI checkout, and silently reduced coverage is worse than a slow
#   run. Not a git repo / unresolvable ref / failing diff -> fail-open: run all.
#
# Exit codes: 0 — one or more suites ran and all passed, OR zero ran because
#             --changed-since proved the diff docs-only; 1 — at
#             least one suite failed, OR zero suites ran for any OTHER reason
#             (a resolved-to-nothing scan root is a misconfiguration, not a
#             pass), OR the run budget expired with suites still
#             unrun; 6 — REFUSED, the caller sits in another git work tree
#             than the script's, or the scan root lies inside one, so the run
#             would scan a tree the caller did not mean
#             (its own code, so a lock-held 2 is not mistaken for it);
#             2 — REFUSED, either another full-suite run already holds
#             the machine lock, SUITE_TIER_MODE was set to
#             something other than fast/extended/all, or --shard
#             was given a malformed <i>/<n> value;
#             3 — ABORTED, the scan root vanished or was replaced under the
#             live run; 4 — ABORTED, an rc=127 storm means
#             almost nothing here could execute; 5 — EXPIRED,
#             a SUITE_LOCK_WAIT budget ran out with the lock still held (or
#             this run still behind an older live waiter in the FIFO queue) —
#             distinct from the instant refusal above because
#             it means "waited, then gave up," not "declined to wait." 3, 4
#             and 5 are NOT test verdicts: no tally is a result and no
#             after-report is posted, so a caller must not read any of them
#             as "some suites failed" — 1 remains the only code that means
#             that.
#
# CONCURRENCY: on 2026-07-28 five sessions had this runner going
# at once on one workstation; the oldest had been at it for 150 minutes. The
# runs were not deadlocked — they were starving each other. Every concurrent
# run multiplies the process churn (~1000 processes / 200 live bash at the
# sample), each suite then takes 5-20x longer, and the per-suite cap starts
# firing on suites that are merely slow. The runs test the SAME TREE, so all
# but one of them is pure waste. Hence a machine-wide advisory lock: the
# second concurrent run REFUSES (rc 2) and says who holds it, rather than
# piling on. Knobs, all env:
#
#   SUITE_TIMEOUT      per-suite wall-clock cap, seconds (default 600)
#   SUITE_STOP_ON_FAIL 1 = stop at the first failing suite and name every suite
#                      still on this shard's list as not run (exit 1). ci.yml
#                      sets it on pull_request only, so a red shard frees its
#                      runner; push, schedule and dispatch leave it empty and
#                      run everything, keeping a red attributable.
#   SUITE_RUN_BUDGET   whole-run wall-clock cap, seconds (default 7200); the
#                      runner stops BETWEEN suites once it is spent and names
#                      what did not run, instead of running until morning.
#                      A cap overrun is rerun only if a full cap still fits
#                      inside HOME_CANARY_TIMEOUT when set, else inside it
#   SUITE_JOBS         suites run at once (default 1; on a GitHub Actions
#                      runner the CPU count, capped at 4, except on Windows).
#                      Each suite keeps its own log, rc, cap and retry; its
#                      output prints as one block when it finishes
#   SUITE_PARALLEL_DENY the list of suites that run alone (default
#                      scripts/ci/parallel-deny.txt beside this runner)
#   SUITE_LANE_WAIT    poll forces the parallel lanes to be reaped by polling,
#                      as on bash older than 4.3 (the self-test uses it);
#                      otherwise wait -n where bash has it
#   SUITE_LOCK         0 disables the machine lock entirely
#   SUITE_LOCK_DIR     override the lock path (tests use their own sandbox);
#                      by default the path is keyed by SCAN ROOT, so a scoped
#                      subtree run does not queue behind a full-tree one
#   SUITE_LOCK_TTL     seconds after which a held lock is presumed abandoned
#                      (default 14400 = 4h) even if its pid still answers
#   SUITE_LOCK_WAIT    seconds to WAIT for a held lock instead of refusing on
#                      sight (default 0 = refuse immediately, the historical
#                      behaviour). While waiting the runner prints a repeating
#                      WAITING: line naming the current holder — see
#                      VISIBILITY below. Waiters queue FIFO: a
#                      ticket under SUITE_LOCK_DIR.q orders waiters by arrival,
#                      so an older waiter is never jumped by a newer one — see
#                      QUEUE FAIRNESS below. A budget that runs out still
#                      queued, or against a still-held lock, exits 5 (not the
#                      instant-refusal 2) with one "LOCK-WAIT EXPIRED after
#                      <N>s — run NOT executed" line on stdout. A NO-WAIT run
#                      (this knob unset or 0) also refuses (rc 2) when the
#                      queue is non-empty, even if the lock itself is free —
#                      an ad-hoc run must yield to whoever already queued
#                      rather than cut in front of them; it never
#                      takes a ticket of its own, so this never queues it

#   SUITE_LOCK_WAIT_INTERVAL
#                      seconds between those WAITING: lines (default 60)
#   SUITE_QUEUE_TTL    seconds since a queued waiter's ticket was last SEEN
#                      (polls every 1s, refreshed at most every 15s) before it
#                      is presumed abandoned — NOT since it first arrived, and
#                      NOT overridden by a confirmed-alive pid: a waiter that
#                      is alive but has stopped refreshing (stopped, wedged,
#                      hung) is reclaimed past this TTL exactly like a dead
#                      one; a HEALTHY waiter that keeps polling is never
#                      reclaimed on age alone, no matter how long the total
#                      wait. (Contrast SUITE_LOCK_TTL above, which DOES
#                      override a confirmed-alive pid on purpose — a wedged
#                      HOLDER blocks everyone and must stay reclaimable; a
#                      ticket holds no resource, so the same override there
#                      would only break fairness for whoever is queued
#                      behind it.) Effectively floored at a few multiples of
#                      SUITE_LOCK_WAIT_INTERVAL so a waiter configured with a
#                      long interval cannot go stale between its OWN polls;
#                      default SUITE_LOCK_TTL, 4h.
#   SUITE_ROTATE       1 (default): a budget-truncated run records the first
#                      suite it did not reach, so the NEXT run over the same
#                      scan root starts there and wraps to the top. The fixed
#                      sort order otherwise drops the SAME tail forever.
# 0 always starts at the top.
#   SUITE_ROTATE_STATE override the cursor path (the self-test uses its own
#                      sandbox); default
#                      $HOME/.himmel/himmel-shell-suite-<scan-slug>.cursor
#
# COVERAGE: the run budget above bounds an ORDINARY full run on
# this hardware, not just a runaway one — 397 suites are discovered, 381 run
# after SKIP_LIST, and the 2026-08-29 reference run spent its whole 7200s on
# real work while reaching only 174 of them. Because discovery is sorted, the
# other 207 were not a random sample: they were the same tail, every run,
# forever. SUITE_ROTATE makes a truncated run leave a cursor so the next run
# RESUMES from that tail and wraps, covering the whole ring across ~3 budget
# windows. It reorders, never filters — a run's suite set is untouched — and a
# truncated run still exits 1, so this makes the blind spot temporary without
# making a partial run look like a pass.
#
# bash 3.2-safe (macOS ships 3.2): no mapfile, no associative arrays.
readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=2
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "run-shell-tests.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/ci/run-shell-tests.sh || exit 96

unset CDPATH
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
_rst_list_mode=0
_rst_skip=0
for _rst_a in "$@"; do
  if [ "$_rst_skip" -eq 1 ]; then _rst_skip=0; continue; fi
  case "$_rst_a" in
    --) break ;;
    --list|--print-jobs) _rst_list_mode=1; break ;;
    --skip-extra|--changed-since|--pr|--impacted|--only-list|--shard) _rst_skip=1 ;;
  esac
done
if [ "$_rst_list_mode" -eq 0 ] && [ -z "${HIMMEL_BATCH_SCOPE:-}" ] && bash "$REPO_ROOT/scripts/lib/cgroup-run.sh" --armed 2>/dev/null; then
  exec bash "$REPO_ROOT/scripts/lib/cgroup-run.sh" --kind suite -- bash "$REPO_ROOT/scripts/ci/run-shell-tests.sh" "$@"
fi
# shellcheck source=../lib/portable-timeout.sh
. "$REPO_ROOT/scripts/lib/portable-timeout.sh"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES
caller_top=$(git rev-parse --show-toplevel 2>/dev/null) || caller_top=""
[ -n "$caller_top" ] && { caller_top=$(cd "$caller_top" 2>/dev/null && pwd -P) || caller_top=""; }
cd "$REPO_ROOT" || exit 1
# shellcheck source=suite-ledger.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/ci/suite-ledger.sh"

REPORT_HEAD=$(git rev-parse HEAD 2>/dev/null || echo unknown)

# shellcheck source=../lib/proc-tree.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/proc-tree.sh"

# shellcheck source=../lib/git-test-env.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/git-test-env.sh"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/override-env.sh"

_suite_num() {
  local _v
  case "$2" in
    ''|*[!0-9]*)
      printf 'WARN: %s="%s" is not a positive integer — using %s\n' "$1" "$2" "$3" >&2
      printf '%s' "$3"
      return 0
      ;;
  esac
  _v=$(( 10#$2 ))
  if [ "$_v" -lt 1 ]; then
    printf 'WARN: %s="%s" must be >= 1 (0 would disable the guard it configures) — using %s\n' \
      "$1" "$2" "$3" >&2
    printf '%s' "$3"
    return 0
  fi
  printf '%s' "$_v"
}

SUITE_TIMEOUT_EXPLICIT=''
case "${SUITE_TIMEOUT:-}" in
  ''|*[!0-9]*) ;;
  *) [ "$SUITE_TIMEOUT" -ge 1 ] && SUITE_TIMEOUT_EXPLICIT=x ;;
esac
SUITE_TIMEOUT=$(_suite_num SUITE_TIMEOUT "${SUITE_TIMEOUT:-600}" 600)
_suite_timeout_for() {
  if [ -n "$SUITE_TIMEOUT_EXPLICIT" ]; then
    printf '%s' "$SUITE_TIMEOUT"
    return 0
  fi

  if [ "$(uname -s)" = Darwin ] && [ "${2:-}" != linux ]; then
    darwin_cap_mult=2
    case "${1#./}" in
      scripts/ci/test-tier-replay.sh|*/scripts/ci/test-tier-replay.sh)
        printf '1800'; return 0 ;;
      scripts/cr/test-pr-check-rounds.sh|scripts/cr/test-pr-check-rounds-[bc].sh|*/scripts/cr/test-pr-check-rounds.sh|*/scripts/cr/test-pr-check-rounds-[bc].sh)
        printf '3400'; return 0 ;;
      scripts/hooks/test-block-edit-live-settings.sh|*/scripts/hooks/test-block-edit-live-settings.sh)
        printf '3600'; return 0 ;;
    esac
    printf '%s' $(( $(_suite_timeout_for "$1" linux) * darwin_cap_mult ))
    return 0
  fi

  case "${1#./}" in
    scripts/ci/test-run-shell-tests.sh|*/scripts/ci/test-run-shell-tests.sh)
      printf '1500' ;;
    scripts/handover/chief-kit/test-ready-check.sh|scripts/handover/chief-kit/test-ready-check-[b-k].sh|*/scripts/handover/chief-kit/test-ready-check.sh|*/scripts/handover/chief-kit/test-ready-check-[b-k].sh)
      printf '2700' ;;
    scripts/handover/chief-kit/test-chief-wait.sh|scripts/handover/chief-kit/test-chief-wait-[b-e].sh|*/scripts/handover/chief-kit/test-chief-wait.sh|*/scripts/handover/chief-kit/test-chief-wait-[b-e].sh)
      printf '1200' ;;
    scripts/handover/chief-kit/test-chief-wait-pool.sh|scripts/handover/chief-kit/test-chief-wait-pool-b.sh|*/scripts/handover/chief-kit/test-chief-wait-pool.sh|*/scripts/handover/chief-kit/test-chief-wait-pool-b.sh)
      printf '1250' ;;
    scripts/handover/chief-kit/test-next-dispatchable.sh|*/scripts/handover/chief-kit/test-next-dispatchable.sh)
      printf '1200' ;;
    scripts/handover/chief-kit/test-auto-go.sh|*/scripts/handover/chief-kit/test-auto-go.sh)
      printf '1200' ;;
    scripts/handover/chief-kit/test-go.sh|*/scripts/handover/chief-kit/test-go.sh)
      printf '1200' ;;
    scripts/handover/test-merge-on-green.sh|*/scripts/handover/test-merge-on-green.sh)
      printf '1200' ;;
    scripts/eval/review-panel/test-review-panel.sh|*/scripts/eval/review-panel/test-review-panel.sh)
      printf '1800' ;;
    scripts/eval/guard-corpus/test-guard-corpus.sh|*/scripts/eval/guard-corpus/test-guard-corpus.sh)
      if [ "${SUITE_TIER_MODE:-all}" = fast ] || [ "${GUARD_CORPUS_TIER:-}" = fast ]; then printf '1800'; else printf '10800'; fi ;;
    scripts/hooks/test-block-destructive-commands-[abcd].sh|*/scripts/hooks/test-block-destructive-commands-[abcd].sh)
      printf '1200' ;;
    scripts/test-uninstall.sh|scripts/test-uninstall-b.sh|*/scripts/test-uninstall.sh|*/scripts/test-uninstall-b.sh)
      printf '1200' ;;
    scripts/test-uninstall-provenance.sh|scripts/test-uninstall-provenance-qmd-ask.sh|*/scripts/test-uninstall-provenance.sh|*/scripts/test-uninstall-provenance-qmd-ask.sh)
      printf '1200' ;;
    scripts/test-himmel-doctor.sh|scripts/test-himmel-doctor-[bc].sh|*/scripts/test-himmel-doctor.sh|*/scripts/test-himmel-doctor-[bc].sh)
      printf '1200' ;;
    scripts/cr/test-pr-check-rounds.sh|scripts/cr/test-pr-check-rounds-[bc].sh|*/scripts/cr/test-pr-check-rounds.sh|*/scripts/cr/test-pr-check-rounds-[bc].sh)
      printf '1200' ;;
    scripts/test-adopt.sh|*/scripts/test-adopt.sh)
      printf '1200' ;;
    scripts/test-adopt-features.sh|*/scripts/test-adopt-features.sh)
      printf '1200' ;;
    scripts/test-check-ci.sh|*/scripts/test-check-ci.sh)
      printf '3600' ;;
    scripts/ci/test-suite-concurrency.sh|*/scripts/ci/test-suite-concurrency.sh)
      printf '1500' ;;
    scripts/cr/test-clear-cr-marker.sh|*/scripts/cr/test-clear-cr-marker.sh)
      printf '1750' ;;
    scripts/lanes/test-keep-floor.sh|*/scripts/lanes/test-keep-floor.sh)
      printf '1800' ;;
    scripts/guardrails/test-graphify-fence.sh|*/scripts/guardrails/test-graphify-fence.sh)
      printf '600' ;;
    scripts/guardrails/test-lesson-write-fence.sh|*/scripts/guardrails/test-lesson-write-fence.sh)
      printf '600' ;;
    scripts/cr/test-critic-panel.sh|*/scripts/cr/test-critic-panel.sh)
      printf '1700' ;;
    scripts/cr/test-critic-first-pass.sh|*/scripts/cr/test-critic-first-pass.sh)
      printf '3600' ;;
    scripts/handover/test-pr-merge.sh|*/scripts/handover/test-pr-merge.sh)
      printf '2150' ;;
    scripts/handover/test-auto-commit.sh|*/scripts/handover/test-auto-commit.sh)
      printf '1250' ;;
    scripts/himmelctl/test/test-wizard-probes.sh|*/scripts/himmelctl/test/test-wizard-probes.sh)
      printf '1200' ;;
    scripts/handover/chief-kit/test-gen-briefs.sh|*/scripts/handover/chief-kit/test-gen-briefs.sh)
      printf '900' ;;
    scripts/evidence/test-gate.sh|*/scripts/evidence/test-gate.sh)
      printf '900' ;;
    scripts/handover/test-merge-on-green-b.sh|*/scripts/handover/test-merge-on-green-b.sh)
      printf '900' ;;
    scripts/api-lane/test-claude-api.sh|*/scripts/api-lane/test-claude-api.sh)
      printf '900' ;;
    *)
      printf '%s' "$SUITE_TIMEOUT" ;;
  esac
}
_suite_procs() {
  ps -e -o pid=,ppid=,pgid=,stat=,time=,comm= 2>/dev/null | awk -v root="$1" '
    { pid[NR]=$1; up[NR]=$2; grp[NR]=$3; st[NR]=$4; t[NR]=$5; name[NR]=$6 }
    END {
      in_suite[root]=1
      do {
        more=0
        for (i=1; i<=NR; i++) if (!(pid[i] in in_suite) && (grp[i]==root || (up[i] in in_suite))) { in_suite[pid[i]]=1; more=1 }
      } while (more)
      for (i=1; i<=NR; i++) if (pid[i] in in_suite) {
        d=0; c=t[i]
        if (split(c, a, "-")==2) { d=a[1]; c=a[2] }
        n=split(c, a, ":"); sec=0
        for (k=1; k<=n; k++) sec=sec*60+a[k]
        sum+=sec+d*86400
        if (st[i] !~ /^Z/) printf "    %s %s %s %s\n", pid[i], st[i], t[i], name[i]
      }
      printf "%d\n", sum
    }'
}
_suite_log_stat() {
  stat -c '%s %Y' "$1" 2>/dev/null || stat -f '%z %m' "$1" 2>/dev/null
}
_suite_watch() {
  local suite=$1 pid=$2 log=$3 rcfile=$4 cap=$5 limit=$6
  local from=$SECONDS at look=$(( cap / 2 )) size cpu=0 was_size=0 was_cpu=0 silent procs seen why end=0 age
  [ "$limit" -ge "$cap" ] || limit=$cap
  [ "$look" -le 30 ] || look=30
  [ "$look" -ge 1 ] || look=1
  sleep $((cap - look))
  while [ ! -s "$rcfile" ]; do
    at=$((SECONDS - from))
    read -r size silent < <(_suite_log_stat "$log") || size=$was_size silent=''
    procs=$(_suite_procs "$pid")
    cpu=$((${procs##*$'\n'} + 0))
    if [ "$at" -ge "$cap" ]; then
      age=unknown
      if [ -n "$silent" ]; then silent=$(( $(date +%s) - silent )) age="${silent}s ago"; fi
      seen="$suite after ${at}s (cap ${cap}s): log $size bytes ($((size - was_size)) new), processor ${cpu}s ($((cpu - was_cpu)) new), last line $age"
      why=''
      if [ "$size" -eq "$was_size" ] && { [ "$cpu" -eq "$was_cpu" ] || [ "${silent:-$cap}" -ge "$cap" ]; }; then
        why='no sign of progress'
      elif [ "$at" -ge "$limit" ]; then
        why='the run has no time left'
        end=3
      fi
      if [ -n "$why" ]; then
        [ ! -s "$rcfile" ] || return 1
        printf '[LOOK] %s; %s, stopping it. Its processes:\n' "$seen" "$why"
        case "$procs" in *$'\n'*) printf '%s\n' "${procs%$'\n'*}" ;; esac
        return "$end"
      fi
      printf '[LOOK] %s; still working, not stopped\n' "$seen"
      [ $((at + look)) -le "$limit" ] || look=$((limit - at))
    fi
    was_size=$size was_cpu=$cpu
    sleep "$look"
  done
  return 1
}
SUITE_RUN_BUDGET=$(_suite_num SUITE_RUN_BUDGET "${SUITE_RUN_BUDGET:-7200}" 7200)

retry_budget=$SUITE_RUN_BUDGET
case "${HOME_CANARY_TIMEOUT:-}" in
  ''|*[!0-9]*) ;;
  *) retry_budget=$((10#$HOME_CANARY_TIMEOUT)) ;;
esac
watch_budget=$SUITE_RUN_BUDGET
[ "$retry_budget" -ge "$watch_budget" ] || watch_budget=$retry_budget

SUITE_ROTATE="${SUITE_ROTATE:-1}"

SUITE_LOCK="${SUITE_LOCK:-1}"
SUITE_LOCK_TTL=$(_suite_num SUITE_LOCK_TTL "${SUITE_LOCK_TTL:-14400}" 14400)
SUITE_LOCK_DIR="${SUITE_LOCK_DIR:-}"

SUITE_QUEUE_TTL=$(_suite_num SUITE_QUEUE_TTL "${SUITE_QUEUE_TTL:-$SUITE_LOCK_TTL}" "$SUITE_LOCK_TTL")

case "$(date +%N 2>/dev/null)" in
  ''|*[!0-9]*) _suite_lock_ts_ns_ok=0 ;;
  *) _suite_lock_ts_ns_ok=1 ;;
esac

case "${SUITE_LOCK_WAIT:-0}" in
  ''|*[!0-9]*)
    printf 'WARN: SUITE_LOCK_WAIT="%s" is not a non-negative integer — using 0 (no wait)\n' \
      "${SUITE_LOCK_WAIT:-}" >&2
    SUITE_LOCK_WAIT=0
    ;;
  *)
    _slw_raw="${SUITE_LOCK_WAIT:-0}"
    _slw_canon="${_slw_raw#"${_slw_raw%%[!0]*}"}"
    [ -z "$_slw_canon" ] && _slw_canon=0
    _slw=$(( 10#$_slw_raw ))
    if [ "$_slw" != "$_slw_canon" ] || [ "$_slw" -gt 31536000 ]; then
      printf 'WARN: SUITE_LOCK_WAIT="%s" is out of range (max 31536000 = 365d) — using 0 (no wait)\n' \
        "$_slw_raw" >&2
      SUITE_LOCK_WAIT=0
    else
      SUITE_LOCK_WAIT="$_slw"
    fi
    unset _slw _slw_canon _slw_raw
    ;;
esac
SUITE_LOCK_WAIT_INTERVAL=$(_suite_num SUITE_LOCK_WAIT_INTERVAL "${SUITE_LOCK_WAIT_INTERVAL:-60}" 60)

SUITE_QUEUE_STALE_AFTER=$(( SUITE_LOCK_WAIT_INTERVAL * 3 ))

SUITE_QUEUE_STALE_AFTER_CEILING=259200
[ "$SUITE_QUEUE_STALE_AFTER" -lt "$SUITE_QUEUE_TTL" ] && SUITE_QUEUE_STALE_AFTER="$SUITE_QUEUE_TTL"

SKIP_LIST="
scripts/test-install-symmetry-vm.sh
scripts/test-luna-upgrade-vm.sh
scripts/test-tarball-install-vm.sh
packaging/aur/test-pkgbuild.sh
scripts/statusline/test-usage-fetch-scheduled.sh
scripts/testing/test-fakekey-claude-startup.sh
scripts/testing/test-claude-mock-turn.sh
scripts/testing/test-mock-hook-smoke.sh
scripts/testing/test-mock-hook-live-turn.sh
scripts/test-plugin-test.sh
"

SKIP_LIST_NON_LINUX="
scripts/vm/test-vm-clone-lib.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/vm/test-provenance-roundtrip-dry.sh
scripts/upstreams/test-apply-drift-bump.sh
scripts/release/test-tarball-vs-clone.sh
scripts/handover/chief-kit/test-chief-wait.sh
scripts/handover/chief-kit/test-chief-wait-b.sh
scripts/handover/chief-kit/test-board.sh
scripts/handover/chief-kit/test-tick.sh
scripts/handover/chief-kit/test-tick-fields.sh
scripts/handover/chief-kit/test-tick-fields-b.sh
scripts/handover/chief-kit/test-tick-b.sh
scripts/handover/chief-kit/test-chief-wait-r0.sh
scripts/handover/chief-kit/test-vault-status.sh
scripts/handover/chief-kit/test-status-drift.sh
scripts/handover/chief-kit/test-live-subagents.sh
scripts/handover/chief-kit/test-ops-run.sh
scripts/ci/test-ci-lint-tree-gates.sh
scripts/handover/chief-kit/test-wrap-merged.sh
scripts/handover/chief-kit/test-close-wrapped-worker.sh
scripts/handover/chief-kit/test-tick-nolive.sh
scripts/handover/chief-kit/test-parked-on-prompt.sh
scripts/handover/chief-kit/test-tick-deadwin.sh
scripts/handover/chief-kit/test-chief-wait-pool.sh
scripts/handover/chief-kit/test-chief-wait-pool-b.sh
scripts/handover/chief-kit/test-chief-wait-stream.sh
scripts/hooks/test-notify-chief-on-prompt.sh
scripts/ci/test-gcp-runners.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-chain-graph.sh  # prim-ok: skip-list reason text, no file is written here
scripts/handover/chief-kit/test-station-sync.sh
scripts/handover/chief-kit/test-chief-wait-intake.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-chief-wait-lease.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-chief-wait-owed.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-chief-wait-owed-stale.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-chief-wait-quota.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-chief-wait-resume-stale.sh
scripts/handover/chief-kit/test-orphan-pr-check.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-pr-watch.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-readiness.sh
scripts/handover/chief-kit/test-tick-fields-late-holds.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-tick-fields-late-pool.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-tick-fields-late.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-tick-parked.sh
scripts/handover/chief-kit/test-tick-pool-stale.sh  # prim-ok: skip-list reason text, no lock runs here
scripts/handover/chief-kit/test-chief-wait-unclosed.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/handover/chief-kit/test-quota-no-hang.sh  # prim-ok: skip-list reason text, no path is canonicalised here
scripts/evidence/test-compose.sh
scripts/evidence/test-gate.sh
scripts/evidence/test-prove.sh
scripts/evidence/test-publish.sh
scripts/evidence/test-record.sh
scripts/evidence/test-record-on-boat.sh
scripts/evidence/test-render.sh
scripts/evidence/test-required.sh
scripts/evidence/test-secret-scan.sh
"
case "$(uname -s 2>/dev/null || echo unknown)" in
  Linux) ;;
  *) SKIP_LIST="$SKIP_LIST
$SKIP_LIST_NON_LINUX" ;;
esac
if [ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] && [ -r "$REPO_ROOT/scripts/ci/run-by-js-job.txt" ]; then
  SKIP_LIST="$SKIP_LIST
$(sed -n 's|^[^#[:space:]][^[:space:]]*$|&  # a JS job of this run starts its files|p' "$REPO_ROOT/scripts/ci/run-by-js-job.txt")"
fi

SUITE_CONDITIONAL_DEFAULT=""
SUITE_CONDITIONAL="${SUITE_CONDITIONAL:-$SUITE_CONDITIONAL_DEFAULT}"

SUITE_TIER_DEFAULT="
scripts/test-check-ci.sh  extended
"
SUITE_TIER="${SUITE_TIER:-$SUITE_TIER_DEFAULT}"
tier_repo_root=$(pwd -P)
SUITE_TIER_MODE="${SUITE_TIER_MODE:-all}"
case "$SUITE_TIER_MODE" in
  fast|extended|all|pr|impacted|daily|flow) ;;
  *)
    printf 'ERROR: SUITE_TIER_MODE="%s" is invalid — must be fast, extended, pr, impacted, daily, flow, or all.\n' \
      "$SUITE_TIER_MODE" >&2
    exit 2
    ;;
esac
tiers_local_nl=""
tiers_quarantine_nl=""
tiers_daily_nl=""
tiers_flow_nl=""
if [ "$SUITE_TIER_MODE" = "flow" ]; then
  SUITE_TIERS_TSV="${SUITE_TIERS_TSV:-$REPO_ROOT/scripts/ci/suite-tiers.tsv}"
  if [ ! -r "$SUITE_TIERS_TSV" ] \
     || ! tiers_flow_nl=$(awk -F'\t' '!/^#/ && $2 == "flow" {print $1}' "$SUITE_TIERS_TSV"); then
    printf 'ERROR: SUITE_TIER_MODE=flow could not read %s.\n' "$SUITE_TIERS_TSV" >&2
    exit 2
  fi
  tiers_flow_nl="
${tiers_flow_nl}
"
fi
if [ "$SUITE_TIER_MODE" = "pr" ]; then
  SUITE_TIERS_TSV="${SUITE_TIERS_TSV:-$REPO_ROOT/scripts/ci/suite-tiers.tsv}"
  if [ ! -r "$SUITE_TIERS_TSV" ] \
     || ! tiers_local_nl=$(awk -F'\t' '!/^#/ && $2 == "local" {print $1}' "$SUITE_TIERS_TSV") \
     || ! tiers_quarantine_nl=$(awk -F'\t' '!/^#/ && $2 == "quarantine" {print $1}' "$SUITE_TIERS_TSV") \
     || ! tiers_daily_nl=$(awk -F'\t' '!/^#/ && $2 == "daily" {print $1}' "$SUITE_TIERS_TSV"); then
    printf 'ERROR: SUITE_TIER_MODE=pr could not read %s.\n' "$SUITE_TIERS_TSV" >&2
    exit 2
  fi
  tiers_local_nl="
${tiers_local_nl}
"
  tiers_quarantine_nl="
${tiers_quarantine_nl}
"
  tiers_daily_nl="
${tiers_daily_nl}
"
elif [ -r "${SUITE_TIERS_TSV:-$REPO_ROOT/scripts/ci/suite-tiers.tsv}" ]; then
  SUITE_TIERS_TSV="${SUITE_TIERS_TSV:-$REPO_ROOT/scripts/ci/suite-tiers.tsv}"
  if ! tiers_quarantine_nl=$(awk -F'\t' '!/^#/ && $2 == "quarantine" {print $1}' "$SUITE_TIERS_TSV") \
     || ! tiers_daily_nl=$(awk -F'\t' '!/^#/ && $2 == "daily" {print $1}' "$SUITE_TIERS_TSV"); then
    printf 'ERROR: could not read %s.\n' "$SUITE_TIERS_TSV" >&2
    exit 2
  fi
  tiers_quarantine_nl="
${tiers_quarantine_nl}
"
  tiers_daily_nl="
${tiers_daily_nl}
"
fi

_sandbox_tool=bwrap
case "$(uname -s 2>/dev/null || echo unknown)" in
  Darwin) _sandbox_tool=sandbox-exec ;;
esac
SUITE_REQUIRE_TOOL_DEFAULT="
scripts/lib/test-sandbox-run.sh  $_sandbox_tool
scripts/eval/guard-corpus/test-guard-corpus.sh  $_sandbox_tool
scripts/hooks/test-block-destructive-commands-a.sh  $_sandbox_tool
scripts/hooks/test-block-destructive-commands-b.sh  $_sandbox_tool
scripts/hooks/test-block-destructive-commands-c.sh  $_sandbox_tool
scripts/hooks/test-block-destructive-commands-d.sh  $_sandbox_tool
scripts/telegram/test-phi-egress-guard-parity.sh  bun
scripts/test-template-nostash-hooks.sh  pre-commit
scripts/hooks/test-check-cr-before-push-precommit.sh  pre-commit
scripts/hooks/test-check-commit-msg-precommit.sh  pre-commit
scripts/hooks/test-fork-precommit-core.sh  pre-commit
scripts/guardrails/test-gitleaks-retired-org.sh  gitleaks
scripts/handover/chief-kit/test-worker-doc-lock.sh  flock  # prim-ok: capability-table row naming the tool, no lock runs here
scripts/hooks/test-check-hook-lib-suites.sh  node
scripts/hooks/test-check-hook-file-parse.sh  jq
scripts/hooks/test-crlf-boundary.sh  jq
scripts/lib/test-merge-block-alert.sh  jq
scripts/observability/test-tool-call-census.sh  jq
"
SUITE_REQUIRE_TOOL="${SUITE_REQUIRE_TOOL:-$SUITE_REQUIRE_TOOL_DEFAULT}"

extra_skips=""

leave_out_nl=""
if [ -n "${SUITE_LEAVE_OUT_LIST:-}" ]; then
  if ! leave_out_nl=$(grep -vE '^[[:space:]]*(#|$)' "$SUITE_LEAVE_OUT_LIST"); then
    printf 'ERROR: SUITE_LEAVE_OUT_LIST: cannot read %s, or it names no suite.\n' "$SUITE_LEAVE_OUT_LIST" >&2
    exit 2
  fi
  leave_out_nl="
${leave_out_nl}
"
fi

SUITE_REASONS_TSV="${SUITE_REASONS_TSV:-$REPO_ROOT/scripts/ci/suite-reasons.tsv}"

suite_reason() {
  [ -r "$SUITE_REASONS_TSV" ] || return 1
  awk -F'\t' -v t="$1" -v p="$2" '$1 == t && $2 == p { print $3; f = 1; exit } END { exit !f }' "$SUITE_REASONS_TSV"
}

suite_entry_matches() {
  case "$2" in
    "$1"|*"/$1") return 0 ;;
  esac
  return 1
}

is_skipped() {
  local needle="$1" relneedle="$2"
  local _line _path
  while IFS= read -r _line; do
    [ -n "$_line" ] || continue
    _path=${_line%%#*}
    _path=${_path//[[:space:]]/}
    [ -n "$_path" ] || continue
    if suite_entry_matches "$_path" "$needle"; then
      printf '%s' "$(suite_reason skip "$_path" || printf '%s' "${_line#*# }")"
      return 0
    fi
  done <<EOF
$SKIP_LIST
EOF
  if [ -n "$extra_skips" ]; then
    while IFS= read -r _path; do
      [ -n "$_path" ] || continue
      if [ "$_path" = "$relneedle" ]; then
        printf '%s' "skipped via --skip-extra"
        return 0
      fi
    done <<EOF2
$extra_skips
EOF2
  fi
  return 1
}

conditional_ere() {
  local needle="$1" _line _path _ere
  while IFS= read -r _line; do
    [ -n "$_line" ] || continue
    _line=${_line%%#*}
    read -r _path _ere <<< "$_line"
    [ -n "$_path" ] || continue
    if suite_entry_matches "$_path" "$needle"; then
      printf '%s' "$_ere"
      return 0
    fi
  done <<EOF
$SUITE_CONDITIONAL
EOF
  return 1
}

conditional_matches() {
  local ere="$1" _p
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    if grep -Eq "$ere" <<< "$_p"; then
      return 0
    fi
  done <<EOF
$changed_set
EOF
  return 1
}

tier_lookup() {
  _tier_value=''
  _tier_reason=''
  local needle="$1" relpath="$2" _line _path _alt=''
  case "$needle" in
    "$tier_repo_root"/*) relpath=${needle#"$tier_repo_root"/} ;;
    *) _alt="${scan_resolved##*/}/${relpath}" ;;
  esac
  while IFS= read -r _line; do
    [ -n "$_line" ] || continue
    read -r _path _tier_value <<< "${_line%%#*}"
    [ -n "$_path" ] || continue
    case "$_tier_value" in
      extended) ;;
      *)
        printf 'ERROR: SUITE_TIER entry for "%s" has unknown tier "%s" — must be extended.\n' \
          "$_path" "$_tier_value" >&2
        exit 2
        ;;
    esac
    [ "$_path" = "$relpath" ] || { [ -n "$_alt" ] && [ "$_path" = "$_alt" ]; } || continue
    _tier_reason=$(suite_reason tier "$_path" || printf '%s' "${_line#*# }")
    return 0
  done <<EOF
$SUITE_TIER
EOF
  return 1
}

capability_lookup() {
  _cap_tool=''
  _cap_reason=''
  local needle="$1" _line _path
  while IFS= read -r _line; do
    [ -n "$_line" ] || continue
    read -r _path _cap_tool <<< "${_line%%#*}"
    [ -n "$_path" ] || continue
    if suite_entry_matches "$_path" "$needle"; then
      _cap_reason=$(suite_reason tool "$_path" || printf '%s' "${_line#*# }")
      if [ "$_sandbox_tool" = sandbox-exec ] && [ "$_cap_tool" = sandbox-exec ] \
          && ! command -v sandbox-exec >/dev/null 2>&1; then
        printf 'ERROR: required Darwin sandbox-exec missing; refusing corpus suite skip\n' >&2
        exit 125
      fi
      return 0
    fi
  done <<EOF
$SUITE_REQUIRE_TOOL
EOF
  return 1
}

suite_lock_owned=0

suite_lock_quiet=0

suite_lock_permanent=0

_suite_lock_host() {
  printf '%s' "${HOSTNAME:-${COMPUTERNAME:-$(hostname 2>/dev/null || echo unknown)}}"
}

_suite_lock_same_host() {
  [ "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" = \
    "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" ]
}

_suite_lock_probe_pid() {
  local _err='' _rc=0
  _err=$(kill -0 "$1" 2>&1) || _rc=$?
  [ "$_rc" -eq 0 ] && return 0
  case "$_err" in
    *"No such process"*) return 1 ;;
    *) return 2 ;;
  esac
}

_suite_lock_drop() {
  local _f
  [ -L "$1" ] && return 1
  for _f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    if [ -e "$_f" ] || [ -L "$_f" ]; then
      case "$_f" in
        "$1"/owner) ;;
        *) return 1 ;;
      esac
    fi
  done
  rm -f "$1/owner" 2>/dev/null
  rmdir "$1" 2>/dev/null
}

_suite_lock_dir_empty() {
  local _f
  for _f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    if [ -e "$_f" ] || [ -L "$_f" ]; then
      return 1
    fi
  done
  return 0
}

_suite_lock_owner_raw() {
  cat "$1/owner" 2>/dev/null || printf ''
}

_suite_lock_wait_brand() {
  local _s=0
  while [ ! -f "$1/owner" ] && [ "$_s" -lt 20 ]; do
    sleep 0.05
    _s=$((_s + 1))
  done
  [ -f "$1/owner" ]
}

_suite_lock_reclaim() {
  local expected="$1" guard="${SUITE_LOCK_DIR}.reclaim" rc claim_rc
  if ! mkdir "$guard" 2>/dev/null; then
    if [ -d "$guard" ]; then
      [ -n "$(find "$guard" -maxdepth 0 -mmin +1 2>/dev/null)" ] && _suite_lock_drop "$guard" 2>/dev/null  # gnu-ok: -maxdepth/-mmin are BSD find too
      return 1
    fi
    if ! mkdir "$guard" 2>/dev/null; then
      [ -d "$guard" ] && return 1
      return 3
    fi
  fi
  if ! ( set -C; printf 'pid=%s\nstarted=%s\n' "$$" "$(date +%s)" > "$guard/owner" ) 2>/dev/null; then
    if [ -f "$guard/owner" ]; then
      return 1
    fi
    rmdir "$guard" 2>/dev/null
    return 3
  fi
  if [ -d "$SUITE_LOCK_DIR" ] && [ "$(_suite_lock_owner_raw "$SUITE_LOCK_DIR")" = "$expected" ]; then
    if ! _suite_lock_drop "$SUITE_LOCK_DIR" 2>/dev/null; then
      _suite_lock_drop "$guard" 2>/dev/null
      return 2
    fi
  fi
  _suite_lock_claim
  claim_rc=$?
  case "$claim_rc" in
    0) rc=0 ;;
    2) rc=4 ;;
    *) rc=1 ;;
  esac
  _suite_lock_drop "$guard" 2>/dev/null
  return "$rc"
}

_suite_lock_owner_field() {
  local _k _v
  while IFS='=' read -r _k _v; do
    if [ "$_k" = "$2" ]; then
      printf '%s' "$_v"
      return 0
    fi
  done < "$1" 2>/dev/null
  return 0
}

suite_lock_ticket_dir=""

suite_lock_ticket_started=""

suite_lock_queue_blocker_pid=""
suite_lock_queue_blocker_host=""

_suite_lock_now_ns() {
  if [ "$_suite_lock_ts_ns_ok" -eq 1 ]; then
    date +%s%N
  else
    printf '%s000000000' "$(date +%s)"
  fi
}

_suite_lock_ts_ns() {
  case "$1" in
    ''|*[!0-9]*) printf '0'; return 0 ;;
  esac
  if [ "${#1}" -le 12 ]; then
    printf '%s000000000' "$1"
  else
    printf '%s' "$1"
  fi
}

_suite_lock_queue_resolve_stale_after() {
  case "$1" in
    ''|*[!0-9]*) printf '%s' "$SUITE_QUEUE_STALE_AFTER"; return 0 ;;
  esac
  local _v=$(( 10#$1 ))
  if [ "$_v" -le 0 ] || [ "$_v" -gt "$SUITE_QUEUE_STALE_AFTER_CEILING" ]; then
    printf '%s' "$SUITE_QUEUE_STALE_AFTER"
  else
    printf '%s' "$_v"
  fi
}

_suite_lock_queue_brand() {
  local dir="$1" started="$2" stale_after="$3" tmp
  tmp="$(dirname "$dir")/.brand.$$.tmp"
  if ! printf 'pid=%s\nhost=%s\nstarted=%s\nstale_after=%s\nseen=%s\n' \
      "$$" "$(_suite_lock_host)" "$started" "$stale_after" "$(_suite_lock_now_ns)" \
      > "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  # prim-ok: the brand temp file must sit beside the ticket dir, never in it (see above), and atomic_write would stage inside $dir; mv is only used here on a path the runner owns.
  if ! mv -f "$tmp" "$dir/owner" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  return 0
}

suite_lock_queue_join() {
  local qdir="${SUITE_LOCK_DIR}.q"
  local tdir="$qdir/$$"
  local _stamp
  mkdir -p "$qdir" 2>/dev/null || {
    printf 'NOTE: could not create the waiter queue directory %s — proceeding without a FIFO ticket (fairness is a nicety, not a gate).\n' \
      "$qdir" >&2
    return 0
  }
  if ! mkdir "$tdir" 2>/dev/null; then
    if _suite_lock_queue_ticket_dead "$tdir" && _suite_lock_drop "$tdir" && mkdir "$tdir" 2>/dev/null; then
      :
    else
      printf 'NOTE: could not allocate a FIFO waiter ticket at %s — proceeding without one (fairness is a nicety, not a gate).\n' \
        "$tdir" >&2
      return 0
    fi
  fi
  _stamp=$(_suite_lock_now_ns)
  if ! _suite_lock_queue_brand "$tdir" "$_stamp" "$SUITE_QUEUE_STALE_AFTER"; then
    rmdir "$tdir" 2>/dev/null
    printf 'NOTE: could not brand the FIFO waiter ticket at %s — proceeding without one (fairness is a nicety, not a gate).\n' \
      "$tdir" >&2
    return 0
  fi
  suite_lock_ticket_dir="$tdir"
  suite_lock_ticket_started="$_stamp"
  return 0
}

# shellcheck disable=SC2317,SC2329
suite_lock_queue_leave() {
  [ -n "$suite_lock_ticket_dir" ] || return 0
  _suite_lock_drop "$suite_lock_ticket_dir"
  suite_lock_ticket_dir=""
  suite_lock_ticket_started=""
}

_suite_lock_queue_ticket_dead() {
  local dir="$1" o_pid o_host o_started o_seen o_ts o_stale_after now_ns age=-1 dated=0 same_host=0 probe_rc=0
  _suite_lock_wait_brand "$dir" || return 0
  o_pid=$(_suite_lock_owner_field "$dir/owner" pid)
  case "$o_pid" in *[!0-9]*) o_pid='' ;; esac
  o_host=$(_suite_lock_owner_field "$dir/owner" host)
  o_started=$(_suite_lock_owner_field "$dir/owner" started)
  o_seen=$(_suite_lock_owner_field "$dir/owner" seen)
  o_ts="$o_seen"
  case "$o_ts" in ''|*[!0-9]*) o_ts="$o_started" ;; esac
  o_stale_after=$(_suite_lock_queue_resolve_stale_after "$(_suite_lock_owner_field "$dir/owner" stale_after)")
  now_ns=$(_suite_lock_now_ns)
  case "$o_ts" in
    ''|*[!0-9]*) ;;
    *) age=$(( (10#$now_ns - 10#$(_suite_lock_ts_ns "$o_ts")) / 1000000000 )); dated=1 ;;
  esac
  if _suite_lock_same_host "$o_host" "$(_suite_lock_host)"; then same_host=1; fi
  if [ -n "$o_pid" ] && [ "$same_host" -eq 1 ]; then
    _suite_lock_probe_pid "$o_pid" || probe_rc=$?
    [ "$probe_rc" -eq 1 ] && return 0
  fi
  if [ "$dated" -eq 1 ] && [ "$age" -ge "$o_stale_after" ]; then
    return 0
  fi
  if [ "$dated" -eq 0 ] && { [ -z "$o_pid" ] || [ "$same_host" -eq 0 ]; }; then
    return 0
  fi
  return 1
}

suite_lock_queue_prune() {
  local qdir="${SUITE_LOCK_DIR}.q" _f
  [ -d "$qdir" ] || return 0
  for _f in "$qdir"/*; do
    [ -d "$_f" ] || continue
    case "${_f##*/}" in
      ''|*[!0-9]*) continue ;;
    esac
    [ "$_f" = "$suite_lock_ticket_dir" ] && continue
    _suite_lock_queue_ticket_dead "$_f" && _suite_lock_drop "$_f"
  done
}

suite_lock_queue_live_count() {
  local qdir="${SUITE_LOCK_DIR}.q" _f _n=0
  if [ -d "$qdir" ]; then
    suite_lock_queue_prune
    for _f in "$qdir"/*; do
      [ -d "$_f" ] || continue
      case "${_f##*/}" in
        ''|*[!0-9]*) continue ;;
      esac
      _n=$((_n + 1))
    done
  fi
  printf '%s' "$_n"
}

suite_lock_queue_is_our_turn() {
  suite_lock_queue_blocker_pid=""
  suite_lock_queue_blocker_host=""
  [ -n "$suite_lock_ticket_dir" ] || return 0
  suite_lock_queue_prune

  local my_started_raw my_started _bs
  my_started_raw=$(_suite_lock_owner_field "$suite_lock_ticket_dir/owner" started)
  case "$my_started_raw" in
    ''|*[!0-9]*)
      my_started_raw=""
      if [ -n "$suite_lock_ticket_started" ]; then
        mkdir -p "$suite_lock_ticket_dir" 2>/dev/null
        if _suite_lock_queue_brand "$suite_lock_ticket_dir" "$suite_lock_ticket_started" "$SUITE_QUEUE_STALE_AFTER"; then
          my_started_raw="$suite_lock_ticket_started"
        fi
      fi
      case "$my_started_raw" in
        ''|*[!0-9]*)
          printf 'NOTE: this run'"'"'s own FIFO ticket at %s vanished and could not be restored — proceeding without queue ordering for this poll (fail-open; retried next poll).\n' \
            "$suite_lock_ticket_dir" >&2
          return 0
          ;;
      esac
      ;;
    *)
      [ "$SECONDS" -lt "${suite_lock_brand_due:-0}" ] || { _bs="$(_suite_lock_queue_resolve_stale_after "$(_suite_lock_owner_field "$suite_lock_ticket_dir/owner" stale_after)")"; suite_lock_brand_due=$(( SECONDS + (_bs / 3 < 15 ? _bs / 3 : 15) ))
        _suite_lock_queue_brand "$suite_lock_ticket_dir" "$my_started_raw" "$_bs"; }
      ;;
  esac
  my_started=$(( 10#$(_suite_lock_ts_ns "$my_started_raw") ))

  local qdir="${SUITE_LOCK_DIR}.q" _f _pid _started_raw _started _host
  local blocked=0 have_best=0 best_started=0 best_pid=0
  for _f in "$qdir"/*; do
    [ -d "$_f" ] || continue
    [ "$_f" = "$suite_lock_ticket_dir" ] && continue
    _pid="${_f##*/}"
    case "$_pid" in ''|*[!0-9]*) continue ;; esac
    _started_raw=$(_suite_lock_owner_field "$_f/owner" started)
    _host=$(_suite_lock_owner_field "$_f/owner" host)
    case "$_started_raw" in
      ''|*[!0-9]*)
        blocked=1
        if [ "$have_best" -eq 0 ]; then
          suite_lock_queue_blocker_pid="$_pid"
          suite_lock_queue_blocker_host="$_host"
        fi
        continue
        ;;
    esac
    _started=$(( 10#$(_suite_lock_ts_ns "$_started_raw") ))
    if [ "$_started" -lt "$my_started" ] || \
       { [ "$_started" -eq "$my_started" ] && [ "$_pid" -lt "$$" ]; }; then
      blocked=1
      if [ "$have_best" -eq 0 ] || [ "$_started" -lt "$best_started" ] || \
         { [ "$_started" -eq "$best_started" ] && [ "$_pid" -lt "$best_pid" ]; }; then
        have_best=1
        best_started="$_started"
        best_pid="$_pid"
        suite_lock_queue_blocker_pid="$_pid"
        suite_lock_queue_blocker_host="$_host"
      fi
    fi
  done
  [ "$blocked" -eq 1 ] && return 1
  return 0
}

_suite_lock_claim() {
  local _brand
  _brand=$(printf 'pid=%s\nhost=%s\nstarted=%s\nscan=%s\nppid=%s\nidentity=%s\n' \
    "$$" "$(_suite_lock_host)" "$(date +%s)" "$scan" "$PPID" \
    "$(proc_tree_process_identity "$$" 2>/dev/null || printf '')"; printf x)
  _brand=${_brand%x}
  # prim-ok: this is the runner's own lock, a branded directory with a queue, stale-owner reclaim and rc 1/2 outcomes; with_lock blocks on a PID file and fails closed on a dead owner, so it cannot replace it.
  if ! mkdir "$SUITE_LOCK_DIR" 2>/dev/null; then
    [ -d "$SUITE_LOCK_DIR" ] && return 1
    return 2
  fi
  if ! ( set -C; printf '%s' "$_brand" > "$SUITE_LOCK_DIR/owner" ) 2>/dev/null; then
    if [ -e "$SUITE_LOCK_DIR/owner" ]; then
      return 1
    fi
    rmdir "$SUITE_LOCK_DIR" 2>/dev/null
    return 2
  fi
  suite_lock_owned=1
  export HIMMEL_SUITE_LOCK_HELD="$SUITE_LOCK_DIR"
  return 0
}

_suite_lock_orphan_reap() {
  local _pid="$1" _ident="$2" _oppid="$3" _raw="$4" _cur _n=0 _k _ki _bad=0 _pk _prc
  local -a _kids=() _kid_ids=()
  [ -n "$_pid" ] && [ -n "$_ident" ] || return 1
  case "$_oppid" in ''|*[!0-9]*) return 1 ;; esac
  proc_tree_is_windows && return 1
  proc_tree_process_identity_matches "$_pid" "$_ident" || return 1
  proc_tree_process_alive "$_oppid"
  [ "$?" -eq 1 ] || return 1
  _cur=$(ps -o ppid= -p "$_pid" 2>/dev/null) || return 1
  _cur=${_cur//[[:space:]]/}
  case "$_cur" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_cur" != "$_oppid" ] || return 1
  [ "$(_suite_lock_owner_raw "$SUITE_LOCK_DIR")" = "$_raw" ] || return 1
  printf 'NOTE: ORPHAN-REAP: suite lock owner pid=%s lost its parent (recorded ppid=%s, now %s); reaping it and its suite so %s can be taken\n' \
    "$_pid" "$_oppid" "$_cur" "$SUITE_LOCK_DIR" >&2
  kill -STOP "$_pid" 2>/dev/null || return 1
  trap 'kill -CONT "$_pid" 2>/dev/null; exit 143' INT TERM HUP
  _pk=$(pgrep -P "$_pid" 2>/dev/null); _prc=$?
  [ "$_prc" -le 1 ] || _bad=1
  for _k in $_pk; do
    _ki=$(proc_tree_process_identity "$_k") || _ki=
    if [ -z "$_ki" ]; then _bad=1; continue; fi
    _kids[${#_kids[@]}]="$_k"
    _kid_ids[${#_kid_ids[@]}]="$_ki"
  done
  while [ "$_bad" -eq 0 ] && [ "$_n" -lt "${#_kids[@]}" ]; do
    proc_tree_terminate "${_kids[$_n]}" 3 "${_kid_ids[$_n]}" >/dev/null 2>&1
    case "$?" in 0|3) ;; *) _bad=1 ;; esac
    _n=$((_n + 1))
  done
  if [ "$_bad" -ne 0 ]; then trap - INT TERM HUP; kill -CONT "$_pid" 2>/dev/null; return 1; fi
  kill -TERM "$_pid" 2>/dev/null
  kill -CONT "$_pid" 2>/dev/null
  trap - INT TERM HUP
  _n=0
  while [ "$_n" -lt 50 ]; do
    proc_tree_process_alive "$_pid"
    [ "$?" -eq 1 ] && return 0
    sleep 0.1
    _n=$((_n + 1))
  done
  return 1
}

_suite_lock_held_by_parent() {
  local _held="${HIMMEL_SUITE_LOCK_HELD:-}" _base="${suite_lock_base:-$SUITE_LOCK_DIR}"
  [ -n "$_held" ] || return 1
  [ "$_held" = "$SUITE_LOCK_DIR" ] && return 0
  case "$_held" in "$_base"|"$_base".fast) return 0 ;; esac
  case "$_held" in "$_base".*)
    case "${_held#"$_base".}" in ''|*[!0-9]*) ;; *) return 0 ;; esac ;;
  esac
  return 1
}

suite_lock_acquire() {
  [ "${suite_slots:-1}" -gt 1 ] || { _suite_lock_acquire_slot; return; }
  local _i _quiet="$suite_lock_quiet" _base="$SUITE_LOCK_DIR" _permanent=1
  suite_lock_quiet=1
  for (( _i = 1; _i <= suite_slots; _i++ )); do
    SUITE_LOCK_DIR="$_base"
    [ "$_i" -eq 1 ] || SUITE_LOCK_DIR="$_base.$_i"
    if _suite_lock_acquire_slot; then suite_lock_quiet="$_quiet"; return 0; fi
    [ "$suite_lock_permanent" -eq 1 ] || _permanent=0
  done
  SUITE_LOCK_DIR="$_base"
  suite_lock_quiet="$_quiet"
  if [ "$_quiet" -eq 0 ]; then _suite_lock_acquire_slot && return 0; fi
  suite_lock_permanent="$_permanent"
  return 1
}

_suite_lock_acquire_slot() {
  suite_lock_permanent=0
  [ "$SUITE_LOCK" = "0" ] && return 0
  _suite_lock_held_by_parent && return 0

  if [ -L "$SUITE_LOCK_DIR" ]; then
    {
      printf 'REFUSED: %s is a symlink — the suite lock must be a real directory.\n' \
        "$SUITE_LOCK_DIR"
      printf '  Refusing to touch it, because what gets checked and what gets written would differ. Check SUITE_LOCK_DIR.\n'
    } >&2
    suite_lock_permanent=1
    return 1
  fi

  mkdir -p "$(dirname "$SUITE_LOCK_DIR")" 2>/dev/null
  _suite_lock_claim && return 0

  local _spin=0
  while [ ! -f "$SUITE_LOCK_DIR/owner" ] && [ "$_spin" -lt 20 ]; do
    sleep 0.05
    _spin=$((_spin + 1))
  done
  if [ ! -f "$SUITE_LOCK_DIR/owner" ]; then
    if ! _suite_lock_dir_empty "$SUITE_LOCK_DIR"; then
      {
        printf 'REFUSED: %s exists, has no owner file, and is NOT empty — this does not look like a suite lock.\n' \
          "$SUITE_LOCK_DIR"
        printf '  Refusing to touch it. Check SUITE_LOCK_DIR; remove the directory yourself if it really is a stale lock.\n'
      } >&2
      suite_lock_permanent=1
      return 1
    fi
    if _suite_lock_reclaim ""; then
      printf 'NOTE: cleared an unbranded suite lock (no owner file) at %s\n' \
        "$SUITE_LOCK_DIR" >&2
      return 0
    fi
  fi

  local o_raw o_pid o_host o_started o_identity now age=-1 dated=0
  o_raw=$(_suite_lock_owner_raw "$SUITE_LOCK_DIR")
  o_pid=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" pid)
  case "$o_pid" in *[!0-9]*) o_pid='' ;; esac
  o_host=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" host)
  o_started=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" started)
  o_identity=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" identity)
  now=$(date +%s)
  case "$o_started" in
    ''|*[!0-9]*) ;;
    *) age=$(( now - 10#$o_started )); dated=1 ;;
  esac
  local age_disp="unknown"
  [ "$dated" -eq 1 ] && age_disp="${age}s"

  local stale=0 this_host same_host=0 pid_present=0 pid_unknown=0 lost_race=0 foreign_lock=0 claim_failed=0 guard_failed=0 probe_rc reclaim_rc
  this_host=$(_suite_lock_host)
  if _suite_lock_same_host "$o_host" "$this_host"; then same_host=1; fi
  if [ -n "$o_pid" ] && [ "$same_host" -eq 1 ]; then
    probe_rc=0
    proc_tree_liveness_matches "$o_pid" "$o_identity" || probe_rc=$?
    case "$probe_rc" in
      0) pid_present=1 ;;
      1) stale=1 ;;
      *) pid_unknown=1 ;;
    esac
    if [ "$pid_present" -eq 1 ] && \
       _suite_lock_orphan_reap "$o_pid" "$o_identity" \
         "$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" ppid)" "$o_raw"; then
      pid_present=0
      stale=1
    fi
  fi
  [ "$age" -ge "$SUITE_LOCK_TTL" ] && stale=1
  if [ "$dated" -eq 0 ]; then
    [ -z "$o_pid" ] && stale=1
    [ "$same_host" -eq 0 ] && stale=1
  fi

  if [ "$stale" -eq 1 ]; then
    _suite_lock_reclaim "$o_raw"
    reclaim_rc=$?
    if [ "$reclaim_rc" -eq 0 ]; then
      printf 'NOTE: cleared an abandoned suite lock (pid=%s host=%s age=%s) at %s\n' \
        "${o_pid:-?}" "${o_host:-?}" "$age_disp" "$SUITE_LOCK_DIR" >&2
      return 0
    fi
    if [ "$reclaim_rc" -eq 2 ]; then
      foreign_lock=1
      suite_lock_permanent=1
    elif [ "$reclaim_rc" -eq 3 ]; then
      guard_failed=1
      suite_lock_permanent=1
    elif [ "$reclaim_rc" -eq 4 ]; then
      claim_failed=1
      suite_lock_permanent=1
    else
      lost_race=1
    fi
  fi

  if [ "$suite_lock_quiet" -eq 0 ]; then
  {
    if [ "$foreign_lock" -eq 1 ]; then
      printf 'REFUSED: %s holds content besides an owner file and cannot be reclaimed automatically.\n' \
        "$SUITE_LOCK_DIR"
      printf '  This run judged the lock abandoned (last observed pid=%s host=%s age=%s), but\n' \
        "${o_pid:-unknown}" "${o_host:-unknown}" "$age_disp"
      printf '  refused to delete it once it won the right to try: the directory is not the\n'
      printf '  shape a lock this script made ever takes (owner file only), so it is left\n'
      printf '  untouched rather than risk deleting something else. Re-running will NOT\n'
      printf '  clear this on its own — inspect %s by hand.\n' "$SUITE_LOCK_DIR"
    elif [ "$claim_failed" -eq 1 ]; then
      printf 'REFUSED: cleared the abandoned lock of scan root "%s" but failed to re-claim it.\n' "$scan"
      printf '  lock: %s\n' "$SUITE_LOCK_DIR"
      printf '  This run judged the previous owner abandoned (last observed pid=%s host=%s\n' \
        "${o_pid:-unknown}" "${o_host:-unknown}"
      printf '  age=%s) and cleared it, but writing this run'"'"'s own owner file into the freed\n' "$age_disp"
      printf '  directory failed — no other run branded it either, so this is not a race\n'
      printf '  someone else won. Re-running will NOT clear this on its own — check that\n'
      printf '  %s is writable.\n' "$SUITE_LOCK_DIR"
    elif [ "$guard_failed" -eq 1 ]; then
      printf 'REFUSED: judged the lock of scan root "%s" abandoned but could not even attempt to reclaim it.\n' "$scan"
      printf '  lock: %s\n' "$SUITE_LOCK_DIR"
      printf '  This run judged the previous owner abandoned (last observed pid=%s host=%s\n' \
        "${o_pid:-unknown}" "${o_host:-unknown}"
      printf '  age=%s), but making the reclaim guard directory (%s.reclaim) failed for a\n' \
        "$age_disp" "$SUITE_LOCK_DIR"
      printf '  reason other than another reclaimer already holding it — no other run took the\n'
      printf '  right to reclaim it. Re-running will NOT clear this on its own — check that\n'
      printf '  %s is writable.\n' "$(dirname "$SUITE_LOCK_DIR")"
    elif [ "$lost_race" -eq 1 ]; then
      printf 'REFUSED: lost the race to take over the machine lock of scan root "%s".\n' "$scan"
      printf '  lock: %s\n' "$SUITE_LOCK_DIR"
      printf '  Concurrent runs test the same tree and starve each other.\n'
      printf '  TAKEOVER IN PROGRESS: this run judged the lock abandoned (last observed\n'
      printf '  pid=%s host=%s age=%s), but the takeover lost the race — another run\n' \
        "${o_pid:-unknown}" "${o_host:-unknown}" "$age_disp"
      printf '  claimed the lock, or the holder released it mid-flight. That snapshot is\n'
      printf '  what was OBSERVED, not the current holder, so no TTL is quoted from it.\n'
      printf '  Nothing is wedged — an ordinary race: re-run in a moment and it re-reads\n'
      printf '  the lock as it is then.\n'
    else
      printf 'REFUSED: another run of scan root "%s" holds the machine lock (pid=%s host=%s age=%s).\n' \
        "$scan" "${o_pid:-unknown}" "${o_host:-unknown}" "$age_disp"
      printf '  lock: %s\n' "$SUITE_LOCK_DIR"
      printf '  Concurrent runs test the same tree and starve each other.\n'
      if [ "$pid_present" -eq 1 ]; then
        printf '  Holder PID PRESENT (identity unverified): pid %s answered a liveness probe\n' \
          "$o_pid"
        printf '  on this host (this host=%s). kill -0 proves the pid exists, not that it\n' "$this_host"
        printf '  is still the original holder — pids recycle; the TTL backstop covers\n'
        printf '  that case. Wait for it to finish.\n'
      else
        printf '  Holder UNVERIFIABLE from here (this host=%s): ' "$this_host"
        if [ "$pid_unknown" -eq 1 ]; then
          printf 'the liveness probe of\n'
          printf '  pid %s was refused for a reason other than "no such process" — commonly\n' "$o_pid"
          printf '  EPERM, a live holder this account may not signal (run under another\n'
          printf '  user or a service account). A refused probe does not show the holder\n'
          printf '  is gone, so the lock is honoured, not reclaimed.\n'
        elif [ "$same_host" -eq 1 ]; then
          printf 'the owner records no pid, so there is nothing to probe.\n'
        else
          printf 'the holder is on a different host, and a pid from\n'
          printf '  another machine says nothing about liveness here — the probe is skipped\n'
          printf '  by design for a foreign host.\n'
        fi
        if [ "$dated" -eq 1 ]; then
          printf '  The TTL backstop reclaims this lock at age %ss (now %ss).\n' \
            "$SUITE_LOCK_TTL" "$age"
        else
          printf '  The owner file records no usable "started" timestamp, so the %ss TTL\n' "$SUITE_LOCK_TTL"
          printf '  backstop cannot fire for it — its age is unknown, not zero. Inspect the\n'
          printf '  owner file in the lock above.\n'
        fi
      fi
    fi
    printf '  To run now rather than behind this lock, scope this run to the subtree you\n'
    printf '  changed — the lock is keyed by scan root, so e.g. "%s/<subdir>" takes a\n' "$scan"
    printf '  different lock. SUITE_LOCK=0 opts out entirely. To QUEUE for it instead of\n'
    printf '  refusing, set SUITE_LOCK_WAIT=<seconds>: the run then waits, reporting this\n'
    printf '  holder every SUITE_LOCK_WAIT_INTERVAL seconds (default 60) so the wait is\n'
    printf '  visible in the log rather than silent.\n'
  } >&2
  fi
  return 1
}

_suite_lock_dur() {
  local _s="$1"
  if [ "$_s" -ge 3600 ]; then
    printf '%dh%02dm (%ss)' "$(( _s / 3600 ))" "$(( (_s % 3600) / 60 ))" "$_s"
  elif [ "$_s" -ge 60 ]; then
    printf '%dm%02ds (%ss)' "$(( _s / 60 ))" "$(( _s % 60 ))" "$_s"
  else
    printf '%ss' "$_s"
  fi
}

_suite_lock_report_wait() {
  if [ -n "$suite_lock_queue_blocker_pid" ]; then
    printf 'WAITING: behind an older waiter (pid=%s host=%s) for the machine lock of scan root "%s"; this run has waited %s of its %ss budget. lock: %s\n' \
      "$suite_lock_queue_blocker_pid" "${suite_lock_queue_blocker_host:-unknown}" "$scan" \
      "$(_suite_lock_dur "$1")" "$SUITE_LOCK_WAIT" "$SUITE_LOCK_DIR" >&2
    return 0
  fi

  local o_raw o_pid='' o_host='' o_started='' held='unknown' _k _v
  o_raw=$(_suite_lock_owner_raw "$SUITE_LOCK_DIR")
  while IFS='=' read -r _k _v; do
    case "$_k" in
      pid) o_pid="$_v" ;;
      host) o_host="$_v" ;;
      started) o_started="$_v" ;;
    esac
  done <<< "$o_raw"
  case "$o_started" in
    ''|*[!0-9]*) ;;
    *) held=$(_suite_lock_dur "$(( $(date +%s) - 10#$o_started ))") ;;
  esac
  printf 'WAITING: queued behind the machine lock of scan root "%s" — holder pid=%s host=%s held=%s; this run has waited %s of its %ss budget. lock: %s\n' \
    "$scan" "${o_pid:-unknown}" "${o_host:-unknown}" "$held" \
    "$(_suite_lock_dur "$1")" "$SUITE_LOCK_WAIT" "$SUITE_LOCK_DIR" >&2
}

suite_lock_acquire_waiting() {
  if [ "$SUITE_LOCK_WAIT" -le 0 ]; then
    if [ "$SUITE_LOCK" = "0" ] || _suite_lock_held_by_parent; then
      suite_lock_acquire && return 0
      return 2
    fi
    local _qcount
    _qcount=$(suite_lock_queue_live_count)
    if [ "$_qcount" -gt 0 ]; then
      {
        printf 'REFUSED: %s queued waiter(s) are already ahead of scan root "%s" for the machine lock.\n' \
          "$_qcount" "$scan"
        printf '  lock: %s\n' "$SUITE_LOCK_DIR"
        printf '  Concurrent runs test the same tree and starve each other. This is a\n'
        printf '  no-wait, ad-hoc attempt (SUITE_LOCK_WAIT unset or 0) -- it yields to the run(s)\n'
        printf '  already queued for this lock instead of cutting in front of them, even though the\n'
        printf '  lock itself may be free RIGHT NOW: taking it here would let an ad-hoc run starve the\n'
        printf '  FIFO queue forever, no matter how many runners have upgraded to it.\n'
        printf '  To run now anyway, scope this run to a different subtree, or SUITE_LOCK=0 to opt out\n'
        printf '  of the lock entirely. To queue behind them instead of refusing, set\n'
        printf '  SUITE_LOCK_WAIT=<seconds>.\n'
      } >&2
      return 2
    fi
    suite_lock_acquire && return 0
    return 2
  fi

  if [ "$SUITE_LOCK" = "0" ] || _suite_lock_held_by_parent; then
    suite_lock_acquire && return 0
    return 2
  fi

  local start now waited=0 deadline nap _slw_remaining _slw_last=''
  start=$(date +%s)
  deadline=$(( start + SUITE_LOCK_WAIT ))

  suite_lock_queue_join

  suite_lock_quiet=1
  while :; do
    if suite_lock_queue_is_our_turn && suite_lock_acquire; then
      suite_lock_quiet=0
      waited=$(( $(date +%s) - start ))
      [ "$waited" -gt 0 ] && \
        printf 'ACQUIRED: got the machine lock of scan root "%s" after waiting %s.\n' \
          "$scan" "$(_suite_lock_dur "$waited")" >&2
      suite_lock_queue_leave
      return 0
    fi
    now=$(date +%s)
    waited=$(( now - start ))
    if [ "$suite_lock_permanent" -eq 1 ]; then
      break
    fi
    [ "$now" -ge "$deadline" ] && break
    if [ -z "$_slw_last" ] || [ $(( now - _slw_last )) -ge "$SUITE_LOCK_WAIT_INTERVAL" ]; then _suite_lock_report_wait "$waited"; _slw_last="$now"; fi
    nap=1
    _slw_remaining=$(( deadline - now ))
    [ "$nap" -gt "$_slw_remaining" ] && nap="$_slw_remaining"
    sleep "$nap"
  done

  suite_lock_quiet=0
  if suite_lock_queue_is_our_turn && suite_lock_acquire; then
    waited=$(( $(date +%s) - start ))
    printf 'ACQUIRED: got the machine lock of scan root "%s" after waiting %s.\n' \
      "$scan" "$(_suite_lock_dur "$waited")" >&2
    suite_lock_queue_leave
    return 0
  fi
  if [ "$suite_lock_permanent" -eq 1 ]; then
    printf 'NOT QUEUED: the refusal above is a safety refusal, not a held lock — waiting cannot clear it, so the %ss SUITE_LOCK_WAIT budget was not spent.\n' \
      "$SUITE_LOCK_WAIT" >&2
    suite_lock_queue_leave
    return 2
  fi
  waited=$(( $(date +%s) - start ))

  if [ -n "$suite_lock_queue_blocker_pid" ]; then
    printf 'GAVE UP: waited %s for the machine lock of scan root "%s" — still behind an older waiter in the queue (pid=%s host=%s); refusing (the verdict above describes the queue as it is now).\n' \
      "$(_suite_lock_dur "$waited")" "$scan" \
      "$suite_lock_queue_blocker_pid" "${suite_lock_queue_blocker_host:-unknown}" >&2
  else
    printf 'GAVE UP: waited %s for the machine lock of scan root "%s" and it is still held; refusing (the verdict above describes the lock as it is now).\n' \
      "$(_suite_lock_dur "$waited")" "$scan" >&2
  fi
  printf 'LOCK-WAIT EXPIRED after %ss — run NOT executed\n' "$waited"
  suite_lock_queue_leave
  return 5
}

# shellcheck disable=SC2317,SC2329
suite_lock_release() {
  [ "$suite_lock_owned" -eq 1 ] || return 0
  [ -f "$SUITE_LOCK_DIR/owner" ] || return 0
  local r_pid r_host
  r_pid=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" pid)
  r_host=$(_suite_lock_owner_field "$SUITE_LOCK_DIR/owner" host)
  if [ "$r_pid" != "$$" ] || [ "$r_host" != "$(_suite_lock_host)" ]; then
    printf 'NOTE: not releasing %s — it was taken over (now pid=%s host=%s); leaving the current holder alone\n' \
      "$SUITE_LOCK_DIR" "${r_pid:-?}" "${r_host:-?}" >&2
    return 0
  fi
  _suite_lock_drop "$SUITE_LOCK_DIR"
}

list_only=0
print_jobs=0
classify=0
scan_repo_of_script=0
scan=""
shard_spec=""
shard_given=0
impacted_range=""
only_list_file=""
changed_since="${SUITE_CHANGED_SINCE:-}"
impacted_from_base="${SUITE_IMPACTED_FROM_BASE:-}"
manifest_path="${SUITE_MANIFEST:-}"
unset SUITE_IMPACTED_FROM_BASE SUITE_MANIFEST
report_pr="${SUITE_REPORT_PR:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --list)
      list_only=1
      shift
      ;;
    --classify)
      list_only=1
      classify=1
      shift
      ;;
    --print-jobs)
      print_jobs=1
      shift
      ;;
    --skip-extra)
      if [ "$#" -lt 2 ]; then
        echo "run-shell-tests.sh: --skip-extra requires an argument" >&2
        exit 1
      fi
      extra_skips="${extra_skips}${2}
"
      shift 2
      ;;
    --changed-since)
      if [ "$#" -lt 2 ]; then
        echo "run-shell-tests.sh: --changed-since requires an argument" >&2
        exit 1
      fi
      changed_since="$2"
      shift 2
      ;;
    --pr)
      case "${2:-}" in
        ''|0|-*|*[!0-9]*)
          echo "run-shell-tests.sh: --pr requires a PR number argument, got '${2:-<missing>}'" >&2
          exit 1
          ;;
      esac
      report_pr="$2"
      shift 2
      ;;
    --scan-repo-of-script)
      scan_repo_of_script=1
      shift
      ;;
    --impacted)
      case "${2:-}" in
        ''|-*)
          echo "run-shell-tests.sh: --impacted requires a <base>..<head> argument, got '${2:-<missing>}'" >&2
          exit 2
          ;;
      esac
      impacted_range="$2"
      shift 2
      ;;
    --only-list)
      case "${2:-}" in
        ''|-*)
          echo "run-shell-tests.sh: --only-list requires a file argument, got '${2:-<missing>}'" >&2
          exit 2
          ;;
      esac
      only_list_file="$2"
      shift 2
      ;;
    --shard)
      if [ "$#" -lt 2 ]; then
        echo "run-shell-tests.sh: --shard requires an argument of the form <i>/<n>" >&2
        exit 2
      fi
      shard_spec="$2"
      shard_given=1
      shift 2
      ;;
    -*)
      echo "run-shell-tests.sh: unknown flag: $1" >&2
      exit 1
      ;;
    *)
      if [ -z "$scan" ]; then
        scan="$1"
      else
        echo "run-shell-tests.sh: unexpected argument: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done
[ "$print_jobs" -eq 0 ] || exec 6>&1 1>&2

if [ "$scan_repo_of_script" -eq 0 ] && [ -n "$caller_top" ]; then
  _script_top=$(cd "$REPO_ROOT" && pwd -P)
  if [ "$caller_top" != "$_script_top" ]; then
    printf 'run-shell-tests.sh: REFUSED - called from git work tree %s, but this script belongs to %s and would scan THAT tree, not yours.\n' "$caller_top" "$_script_top" >&2
    printf '  Run the copy in your own tree (scripts/ci/run-shell-tests.sh), or pass --scan-repo-of-script to scan the script'"'"'s repo on purpose.\n' >&2
    exit 6
  fi
fi

scan="${scan%/}"
scan="${scan:-scripts}"
_scan_dir=$(cd "$scan" 2>/dev/null && pwd -P) || _scan_dir=""
if [ -n "$_scan_dir" ]; then
  _scan_top=$(git -C "$_scan_dir" rev-parse --show-toplevel 2>/dev/null) || _scan_top=""
  [ -n "$_scan_top" ] && { _scan_top=$(cd "$_scan_top" 2>/dev/null && pwd -P) || _scan_top=""; }
  _root_top=$(git rev-parse --show-toplevel 2>/dev/null) || _root_top=""
  [ -n "$_root_top" ] && { _root_top=$(cd "$_root_top" 2>/dev/null && pwd -P) || _root_top=""; }
  if [ -n "$_scan_top" ] && [ "$_scan_top" != "$_root_top" ]; then
    printf 'run-shell-tests.sh: REFUSED - scan root %s is inside git work tree %s, but this run is rooted at %s%s; the scanning line would name the wrong tree.\n' "$_scan_dir" "$_scan_top" "$(pwd -P)" "${_root_top:+ (work tree $_root_top)}" >&2
    printf '  Run the copy of this script that lives in that tree instead.\n' >&2
    exit 6
  fi
fi

scanning_line="scanning: root=$(pwd -P) branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown) sha=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
echo "$scanning_line"

case "$report_pr" in
  ''|0|-*|*[!0-9]*)
    if [ -n "$report_pr" ]; then
      echo "run-shell-tests.sh: --pr/SUITE_REPORT_PR must be a PR number, got '$report_pr'" >&2
      exit 1
    fi
    ;;
esac

shard_total=0
shard_offset=0
if [ "$shard_given" -eq 1 ]; then
  _shard_bad=0
  case "$shard_spec" in
    */*/*) _shard_bad=1 ;;
    */*)   ;;
    *)     _shard_bad=1 ;;
  esac
  _shard_i="${shard_spec%%/*}"
  _shard_n="${shard_spec#*/}"
  case "$_shard_i" in ''|*[!0-9]*) _shard_bad=1 ;; esac
  case "$_shard_n" in ''|*[!0-9]*) _shard_bad=1 ;; esac
  case "$_shard_i" in ??????????*) _shard_bad=1 ;; esac
  case "$_shard_n" in ??????????*) _shard_bad=1 ;; esac
  if [ "$_shard_bad" -eq 0 ]; then
    shard_total=$((10#$_shard_n))
    shard_offset=$((10#$_shard_i - 1))
    if [ "$shard_total" -lt 1 ] || [ "$shard_offset" -lt 0 ] || \
       [ "$shard_offset" -ge "$shard_total" ]; then
      _shard_bad=1
    fi
  fi
  if [ "$_shard_bad" -eq 1 ]; then
    printf "run-shell-tests.sh: --shard must be <i>/<n> with 1 <= i <= n and n >= 1, got '%s'\n" "$shard_spec" >&2
    exit 2
  fi
fi

scan_resolved=$(cd "$scan" 2>/dev/null && pwd -P) || scan_resolved=""
[ -n "$scan_resolved" ] || scan_resolved="$scan"

witness_on=0
witness_msgs=""
witness_watched=0 witness_hard=0 witness_warn=0
witness_env=""
if [ -n "${HIMMEL_CANARY_HOME:-}" ] && [ "${HIMMEL_CANARY_HOME}" = "${HOME:-}" ]; then
  witness_on=1
else
  echo 'live-witness: off (HOME is not the home-canary sandbox)'
fi
_witness_summary() {
  [ "$witness_on" -eq 0 ] || printf 'live-witness: on, %s suites watched, %s hard, %s warn\n' "$witness_watched" "$witness_hard" "$witness_warn"
}

only_list_active=0
only_list_nl=""
only_list_repo_root=""
if [ -n "$only_list_file" ]; then
  if [ ! -f "$only_list_file" ]; then
    echo "run-shell-tests.sh: --only-list '${only_list_file}' is not a file — refusing to guess a suite list" >&2
    exit 2
  fi
  _only_list_body=$(tr -d '\r' < "$only_list_file" | sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d')
  if [ -z "$_only_list_body" ]; then
    echo "run-shell-tests.sh: --only-list '${only_list_file}' names no suites — refusing to run nothing" >&2
    exit 2
  fi
  only_list_active=1
  only_list_repo_root=$(pwd -P)
  only_list_nl="
${_only_list_body}
"
fi
impacted_active=0
impacted_nl=""
impacted_repo_root=""
if [ -n "$impacted_range" ]; then
  case "$impacted_range" in
    *..*)
      _imp_b="${impacted_range%%..*}"; _imp_h="${impacted_range#*..}"; _imp_h="${_imp_h#.}"
      _imp_main=$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null || echo refs/remotes/origin/main)
      if _imp_bs=$(git rev-parse --verify --quiet --end-of-options "${_imp_b}^{commit}") \
         && _imp_hs=$(git rev-parse --verify --quiet --end-of-options "${_imp_h}^{commit}") \
         && git rev-parse --verify --quiet --end-of-options "${_imp_main}^{commit}" >/dev/null \
         && ! git merge-base --is-ancestor "$_imp_bs" "$_imp_main" \
         && _imp_mc=$(git rev-list --merges --count "$_imp_bs..$_imp_hs" 2>/dev/null) \
         && case "$_imp_mc" in ''|*[!0-9]*) false ;; *) [ "$_imp_mc" -gt 0 ] ;; esac \
         && _imp_mb=$(git merge-base "$_imp_main" "$_imp_hs"); then
        echo "run-shell-tests.sh: --impacted ${impacted_range} holds a merge-forward; using ${_imp_mb}..${_imp_hs} (the PR's own changes)" >&2
        impacted_range="${_imp_mb}..${_imp_hs}"
      fi
      ;;
  esac
  if ! _impacted_out=$(bash "$REPO_ROOT/scripts/cr/impacted-suites.sh" "$impacted_range" --shell); then
    echo "run-shell-tests.sh: --impacted '${impacted_range}' could not be resolved — refusing to guess a suite list" >&2
    exit 2
  fi
  if [ "$only_list_active" -eq 1 ] && [ -n "$_impacted_out" ]; then
    _only_list_grep_rc=0
    _impacted_out=$(printf '%s\n' "$_impacted_out" | grep -Fxf - <(printf '%s\n' "$_only_list_body")) || _only_list_grep_rc=$?
    if [ "$_only_list_grep_rc" -gt 1 ]; then
      echo "run-shell-tests.sh: --only-list '${only_list_file}': grep failed (rc ${_only_list_grep_rc}) intersecting with --impacted — refusing to read it as 0 impacted suites" >&2
      exit 2
    fi
    if [ -z "$_impacted_out" ] && [ "$SUITE_TIER_MODE" != "pr" ]; then
      echo "run-shell-tests.sh: --impacted ${impacted_range}: 0 impacted suites in --only-list ${only_list_file} — nothing to run"
      _witness_summary
      exit 0
    fi
  fi
  if [ -z "$_impacted_out" ] && [ "$SUITE_TIER_MODE" != "pr" ]; then
    echo "run-shell-tests.sh: --impacted ${impacted_range}: 0 impacted shell suites — nothing to run"
    _witness_summary
    exit 0
  fi
  impacted_active=1
  impacted_repo_root=$(pwd -P)
  impacted_nl="
${_impacted_out}
"
  _imp_scan_rel="${scan_resolved#"$impacted_repo_root"}"
  _imp_scan_rel="${_imp_scan_rel#/}"
  while IFS= read -r _imp_p; do
    if [ -n "$_imp_scan_rel" ]; then
      case "$_imp_p" in
        "${_imp_scan_rel}"/*) ;;
        *) printf 'NOTE: impacted suite %s is outside scan root %s — not run here; run it directly.\n' \
             "$_imp_p" "$scan" >&2 ;;
      esac
    fi
  done <<EOF
$_impacted_out
EOF
fi

manifest_root=$(pwd -P)
manifest_hdr=""
_sel_list=""
mf_rel=""
_mf_seen=""
if [ -z "$impacted_range" ] && { [ -n "$impacted_from_base" ] || [ -n "$manifest_path" ]; }; then
  if ! manifest_hdr=$(bash "$REPO_ROOT/scripts/ci/impacted-selection.sh" "$impacted_from_base" HEAD); then
    echo "NOTE: impacted-selection.sh could not decide — running the FULL sweep" >&2
    manifest_hdr="mode full
reason selection-error"
  fi
  case "$manifest_hdr" in
    "mode impacted"*)
      impacted_active=1
      impacted_repo_root="$manifest_root"
      impacted_range="${impacted_from_base}...HEAD (base-sourced)"
      _sel_list=$(printf '%s\n' "$manifest_hdr" | sed -n 's/^suite //p')
      impacted_nl="
${_sel_list}
"
      ;;
  esac
  printf '%s\n' "$manifest_hdr" | sed -n '1,2s/^/selection: /p'
  case "$manifest_hdr" in
    *"
tier pr"*)
      if [ "$SUITE_TIER_MODE" = "impacted" ]; then
        SUITE_TIER_MODE="pr"
        if [ ! -r "${SUITE_TIERS_TSV:-}" ] \
           || ! tiers_local_nl=$(awk -F'\t' '!/^#/ && $2 == "local" {print $1}' "$SUITE_TIERS_TSV"); then
          echo "run-shell-tests.sh: tier pr: cannot read the tier list — running every tier" >&2; impacted_active=0; impacted_range=""; impacted_nl=""; _sel_list=""; SUITE_TIER_MODE="all"
          manifest_hdr="mode full
reason tier-list-unreadable"
        else
          printf 'selection: tier pr\n'
          tiers_local_nl="
${tiers_local_nl}
"
        fi
      fi
      ;;
  esac
fi
pr_cap_set=""
if [ -n "$impacted_from_base" ]; then
  _cap_tools=""
  if [ -r "$REPO_ROOT/scripts/lib/himmel-tmp.sh" ] && . "$REPO_ROOT/scripts/lib/himmel-tmp.sh"; then
    _cap_tools=$(himmel_tmp_mkdir capset) || _cap_tools=""
  fi
  _cap_paths=(scripts/cr/impacted-suites.sh scripts/cr/anchor-handoff.sh)
  if [ -n "$_cap_tools" ] && git cat-file -e "${impacted_from_base}:scripts/ci/tree-invariant-suites.txt" 2>/dev/null; then
    _cap_paths+=(scripts/ci/tree-invariant-suites.txt)
  fi
  if [ -z "$_cap_tools" ] \
     || ! git archive --format=tar -o "$_cap_tools/base.tar" "$impacted_from_base" -- "${_cap_paths[@]}" \
     || ! tar -x -C "$_cap_tools" -f "$_cap_tools/base.tar" \
     || ! pr_cap_set=$(bash "$_cap_tools/scripts/cr/impacted-suites.sh" "${impacted_from_base}..HEAD" --shell); then
    [ -z "$_cap_tools" ] || rm -rf "$_cap_tools"
    echo "run-shell-tests.sh: impacted-suites.sh could not list the suites impacted since ${impacted_from_base} — refusing to guess which cap overruns fail the run" >&2
    exit 2
  fi
  rm -rf "$_cap_tools"
  pr_cap_set="
${pr_cap_set}
"
fi
[ "${GITHUB_EVENT_NAME:-}" != pull_request ] || pr_cap_set="$pr_cap_set$only_list_nl"
if [ -n "$manifest_path" ]; then
  mkdir -p "$(dirname "$manifest_path")"
  if [ "$shard_total" -gt 0 ]; then _mf_shard="$((shard_offset + 1))/$shard_total"; else _mf_shard="1/1"; fi
  printf '%s\nshard %s\n' "${manifest_hdr:-mode full
reason --impacted flag}" "$_mf_shard" > "$manifest_path"
fi
manifest_add() { [ -z "$manifest_path" ] || printf '%s\n' "$1" >> "$manifest_path"; }
tiers_pr_full=0
case "$manifest_hdr" in "mode full"*) tiers_pr_full=1 ;; esac
if [ "$impacted_active" -eq 1 ] && [ -n "$manifest_hdr" ] && [ -z "$_sel_list" ] && [ "$SUITE_TIER_MODE" != "pr" ]; then
  echo "run-shell-tests.sh: ${impacted_range}: 0 impacted shell suites — nothing to run"
  _witness_summary
  exit 0
fi

scan_root_identity() {
  stat -c '%d:%i' "$1" 2>/dev/null || stat -f '%d:%i' "$1" 2>/dev/null || printf ''
}
scan_root_id=$(scan_root_identity "$scan_resolved")

scan_root_abort_if_vanished() {
  local _now
  if [ ! -d "$scan_resolved" ]; then
    printf 'ABORTED: scan root vanished (%s)\n' "$scan_resolved" >&2
    printf '  It existed when this run started and does not now — most likely the worktree was pruned underneath it.\n' >&2
    printf '  Refusing to print a FAIL tally or post an after-report: every suite path is gone, so any count would measure the deletion, not the tests.\n' >&2
    exit 3
  fi
  [ -n "$scan_root_id" ] || return 0
  _now=$(scan_root_identity "$scan_resolved")
  [ -n "$_now" ] || return 0
  [ "$_now" = "$scan_root_id" ] && return 0
  printf 'ABORTED: scan root replaced (%s)\n' "$scan_resolved" >&2
  printf '  A directory still exists at that path, but it is not the one this run started in (device:inode %s, now %s) — the tree was removed and recreated, or remounted, underneath it.\n' "$scan_root_id" "$_now" >&2
  printf '  Refusing to print a FAIL tally or post an after-report: the suites were measured across two different checkouts, so no tally describes either.\n' >&2
  exit 3
}

_scan_key="${scan#./}"
_scan_key=$(printf '%s' "$_scan_key" | sed 's#/#__#g' | tr -c 'A-Za-z0-9_-' '-')
[ "$scan" = "." ] && _scan_key="scripts"

if [ -z "$SUITE_LOCK_DIR" ] && [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${TMPDIR:-}" ]; then
  SUITE_LOCK_DIR="$TMPDIR/himmel-shell-suite-${_scan_key}.lock"
elif [ -z "$SUITE_LOCK_DIR" ]; then
  # shellcheck source=../lib/himmel-tmp.sh
  # shellcheck disable=SC1091
  if ! { . "$REPO_ROOT/scripts/lib/himmel-tmp.sh" && SUITE_LOCK_DIR="$(himmel_suite_lock_dir "$_scan_key")" \
      && (umask 077 && mkdir -p "${SUITE_LOCK_DIR%/*}"); }; then
    echo "run-shell-tests.sh: cannot resolve the machine-wide suite lock under the disk temp root — refusing" >&2
    exit 2
  fi
fi

_scan_hash=""
if command -v sha256sum >/dev/null 2>&1; then
  _scan_hash=$(printf '%s' "${scan#./}" | sha256sum | cut -c1-12)
elif command -v sha1sum >/dev/null 2>&1; then
  _scan_hash=$(printf '%s' "${scan#./}" | sha1sum | cut -c1-12)
elif command -v md5sum >/dev/null 2>&1; then
  _scan_hash=$(printf '%s' "${scan#./}" | md5sum | cut -c1-12)
elif command -v cksum >/dev/null 2>&1; then
  _scan_hash=$(printf '%s' "${scan#./}" | cksum | cut -d' ' -f1)
fi
if [ -z "$_scan_hash" ]; then
  echo "run-shell-tests.sh: no hash tool found (sha256sum/sha1sum/md5sum/cksum); rotation cursor key may collide across scan roots" >&2
  _cursor_key="$_scan_key"
else
  _cursor_key="${_scan_key}-${_scan_hash}"
fi
if [ -n "${HOME:-}" ]; then
  SUITE_ROTATE_STATE="${SUITE_ROTATE_STATE:-$HOME/.himmel/himmel-shell-suite-${_cursor_key}.cursor}"
else
  SUITE_ROTATE_STATE="${SUITE_ROTATE_STATE:-}"
fi

suites_file=$(mktemp)
suites_raw=$(mktemp)
suite_pid='' suite_ident='' watch_pid='' watch_ident=''
_suite_ours() {
  local _parent
  [ -n "$1" ] || return 1
  if [ -n "$2" ]; then proc_tree_process_identity_matches "$1" "$2" && return 0; return 1; fi
  _parent=$(ps -o ppid= -p "$1") || return 1
  [ "${_parent//[[:space:]]/}" = "$$" ]
}
_suite_root_safe() {
  local _rc=0
  ! _suite_ours "$suite_pid" "$suite_ident" || return 0
  proc_tree_process_alive "$suite_pid" || _rc=$?
  [ "$_rc" -eq 1 ]
}
_suite_tree() {
  local _table
  _table=$(ps -e -o pid=,ppid=,pgid=) || return 1
  printf '%s\n' "$_table" | awk -v roots="$1" -v self="$$" '
    { pid[NR] = $1; ppid[NR] = $2; pgid[NR] = $3 }
    END {
      n = split(roots, r, " ")
      for (i = 1; i <= n; i++) want[r[i]] = 1
      do {
        more = 0
        for (i = 1; i <= NR; i++)
          if (!(pid[i] in got) && pid[i] > 1 && pid[i] != self && ((pid[i] in want) || (ppid[i] in want) || (pgid[i] in want))) {
            got[pid[i]] = 1; want[pid[i]] = 1; more = 1; print pid[i]
          }
      } while (more)
    }'
}
_suite_stop() {
  local _pid _ident _i _n=0 _live=""
  local -a _pids=() _ids=()
  ! proc_tree_is_windows || return 0
  ! _suite_ours "$watch_pid" "$watch_ident" || kill -TERM -"$watch_pid" 2>/dev/null
  _suite_root_safe || return 0
  for _pid in $(_suite_tree "$suite_pid"); do
    _ident=$(proc_tree_process_identity "$_pid") || continue
    _pids[${#_pids[@]}]="$_pid"
    _ids[${#_ids[@]}]="$_ident"
  done
  for (( _i = 0; _i < ${#_pids[@]}; _i++ )); do
    ! proc_tree_process_identity_matches "${_pids[_i]}" "${_ids[_i]}" || kill -TERM "${_pids[_i]}" 2>/dev/null
  done
  while :; do
    _live=""
    for (( _i = 0; _i < ${#_pids[@]}; _i++ )); do
      ! proc_tree_process_identity_matches "${_pids[_i]}" "${_ids[_i]}" || _live="$_live ${_pids[_i]}"
    done
    [ -n "$_live" ] && [ "$_n" -lt 30 ] || break
    sleep 0.1
    _n=$((_n + 1))
  done
  ! _suite_root_safe || _live="$_live $suite_pid"
  for _pid in $(_suite_tree "$_live"); do
    _ident=$(proc_tree_process_identity "$_pid") || continue
    ! proc_tree_process_identity_matches "$_pid" "$_ident" || kill -KILL "$_pid" 2>/dev/null
  done
}
trap 'trap "" TERM INT HUP; [ "${suites_open:-0}" -eq 0 ] || _stopped_report; [ -z "${suite_pid:-}" ] || _suite_stop; [ "${suite_jobs:-1}" -le 1 ] || ! declare -F _lanes_stop >/dev/null || _lanes_stop; rm -f "$suites_file" "$suites_raw"; [ -z "${live_root:-}" ] || rm -rf "$live_root"; [ -z "${live_lane_roots:-}" ] || rm -rf $live_lane_roots; suite_lock_release; suite_lock_queue_leave; [ -z "${SUITE_SEM_SLOT:-}" ] || suite_sem_release' EXIT

if [ "$scan" = "." ]; then
  find -H scripts templates marketplace packaging -path '*/node_modules' -prune -o -name 'test-*.sh' -print > "$suites_raw" 2>/dev/null
else
  find -H "$scan" -path '*/node_modules' -prune -o -name 'test-*.sh' -print > "$suites_raw" 2>/dev/null
fi
find_rc=$?
if [ "$find_rc" -ne 0 ]; then
  printf 'ERROR: suite discovery failed under scan root "%s" (find rc=%s) — refusing to report green.\n' "$scan" "$find_rc" >&2
  exit 1
fi
sort "$suites_raw" > "$suites_file"
sort_rc=$?
if [ "$sort_rc" -ne 0 ]; then
  printf 'ERROR: suite discovery sort failed (rc=%s) — refusing to report green.\n' "$sort_rc" >&2
  exit 1
fi

if [ ! -s "$suites_file" ]; then
  printf 'ERROR: no test suites discovered under scan root "%s" — refusing to report green.\n' "$scan" >&2
  exit 1
fi

rotate_start=""
rotate_next=""
suites_total=$(awk 'END { print NR }' "$suites_file")
if [ "$list_only" -eq 0 ] && [ "$SUITE_ROTATE" != "0" ] && [ -n "$SUITE_ROTATE_STATE" ] && [ -L "$SUITE_ROTATE_STATE" ]; then
  printf 'WARN: %s is a symlink — the rotation cursor must be a real file.\n' "$SUITE_ROTATE_STATE" >&2
  printf '  Refusing to use it: what would be checked and what would be written are different files. Rotation is disabled for this run — fix or remove the symlink.\n' >&2
elif [ "$list_only" -eq 0 ] && [ "$SUITE_ROTATE" != "0" ] && [ -n "$SUITE_ROTATE_STATE" ] && [ -f "$SUITE_ROTATE_STATE" ]; then
  _rot_want=""
  IFS= read -r _rot_want < "$SUITE_ROTATE_STATE" || true
  _rot_want="${_rot_want%$'\r'}"
  if [ -n "$_rot_want" ]; then
    _rot_idx=$(awk -v want="$_rot_want" -v pre="$scan/" '
      { p = $0
        if (index(p, pre) == 1) { p = substr(p, length(pre) + 1) }
        if (p == want) { print NR; exit } }' "$suites_file")
    if [ -n "$_rot_idx" ]; then
      { awk -v k="$_rot_idx" 'NR >= k' "$suites_file"
        awk -v k="$_rot_idx" 'NR <  k' "$suites_file"; } > "$suites_raw"
      cat "$suites_raw" > "$suites_file"
      rotate_start="$_rot_want"
      printf 'NOTE: rotation — resuming at %s (%s of %s discovered) and wrapping to the top; a previous budget-truncated run left this cursor at %s.\n' \
        "$_rot_want" "$_rot_idx" "$suites_total" "$SUITE_ROTATE_STATE"
    else
      printf 'NOTE: rotation — the cursor at %s names "%s", which this scan root no longer discovers; starting from the top.\n' \
        "$SUITE_ROTATE_STATE" "$_rot_want" >&2
    fi
  fi
fi

if [ "$list_only" -eq 0 ]; then
  # shellcheck source=../lib/runtime-preflight.sh
  # shellcheck disable=SC1091
  . "$REPO_ROOT/scripts/lib/runtime-preflight.sh"
  runtime_preflight "run-shell-tests.sh" || exit 1
fi

pass=0 fail=0 skip=0 ran=0
stop_on_fail="${SUITE_STOP_ON_FAIL:-}"
unset SUITE_STOP_ON_FAIL
checkout_guard="${SUITE_CHECKOUT_GUARD:-}"
unset SUITE_CHECKOUT_GUARD
_guard_on=0 _guard_wrote=0 _guard_pending=0 _guard_mute=0 _guard_seen=$'\n'
_gs_suite=() _gs_rel=() _gs_key=() _gs_mf=() _gs_was=() _gs_red=""
stopped=0
stopped_suites=""
skipped_ran=0
_suite_case_result() {
  awk '
    {
      gsub(/\033\[[0-9;]*m/, "")
      sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
      if ($0 == "" || /^\[LIVE-STATE\] WARN /) next
      if (/^SKIP all($|:| +(—|-)( |$))/ || /(^|: )SKIPPED (—|-) 0 cases ran( |$)/) {
        reason = $0
        sub(/^SKIP all[ :]*(—|-)? */, "", reason)
        if (sub(/^.*SKIPPED (—|-) 0 cases ran */, "", reason) && reason ~ /^\(.*\)$/)
          reason = substr(reason, 2, length(reason) - 2)
        result = length(reason) ? "skip " reason : "none"
        next
      }
      line = tolower($0)
      gsub(/[[:space:],;:=]+/, " ", line)
      sub(/^[-#* ]+/, "", line)
      sub(/[-#*. ]+$/, "", line)
      if (previous ~ /^pass(ed|es)? [0-9]+$/) {
        if (line ~ /^skip(ped)? [0-9]+$/) next
        if (line ~ /^fail(ed|s)? [0-9]+$/) line = previous " " line
      }
      previous = line
      sub(/[ ]*\/[ ]*[0-9]+ passed/, " passed", line)
      if (line ~ /(^| )[0-9]+ (passed|pass|ok) [0-9]+ skip(ped)? /)
        sub(/ [0-9]+ skip(ped)? /, " ", line)
      else
        sub(/ skip(ped)? [0-9]+ fail/, " fail", line)
      if (match(line, /(^| )[0-9]+ (passed|pass|ok) ([0-9]+ (failed|fail)|fail [0-9]+)( |$)/) ||
          match(line, /(^| )pass(ed|es)? [0-9]+ fail(ed|s)? [0-9]+( |$)/) ||
          match(line, /^(results? )?[0-9]+ passed$/)) {
        tally = substr(line, RSTART, RLENGTH)
        result = tally ~ /[1-9]/ ? "" : "none"
      }
    }
    END { print result }
  ' "$1"
}
_log_has_skip_line() {
  awk '/^[ \t]*SKIP([ \t:\r]|$)/ && !/^[ \t]*SKIP:[ \t]*[0-9]+[ \t\r]*$/ { found = 1; exit } END { exit !found }' "$1" 2>/dev/null
}
_log_has_new_skip_line() {
  awk '
    function is_skip(l) { return (l ~ /^[ \t]*SKIP([ \t:\r]|$)/ && l !~ /^[ \t]*SKIP:[ \t]*[0-9]+[ \t\r]*$/) }
    FILENAME == ARGV[1] { if (is_skip($0)) seen[$0]++; next }
    is_skip($0) && ++used[$0] > seen[$0] { found = 1; exit }
    END { exit !found }
  ' "$1" "$2" 2>/dev/null
}
_log_fail_rows() {
  awk -v trust="${2:-0}" '
    /^\[LIVE-STATE\] / && !/^\[LIVE-STATE\] WARN / { other++; next }
    /^[ \t]*FAIL:[ \t]*0[ \t\r]*$/ { next }
    /^[ \t]*(not ok|FAIL|\[FAIL\])/ {
      if (trust != 1 && $0 ~ /got .124.\)?[ \t\r]*$/ && $0 !~ /want .124./) timing++; else other++
    }
    END { printf "%d %d\n", timing, other }
  ' "$1" 2>/dev/null || printf '0 1\n'
}
run_index=0
shard_assigned=0
rc127=0
failed_suites=""
flake=0
flaked_suites=""
quarantined=0
SUITE_FLAKE_WINDOW_DAYS="${SUITE_FLAKE_WINDOW_DAYS:-7}"
case "$SUITE_FLAKE_WINDOW_DAYS" in ''|*[!0-9]*) SUITE_FLAKE_WINDOW_DAYS=7 ;; esac
[ "${#SUITE_FLAKE_WINDOW_DAYS}" -le 7 ] || SUITE_FLAKE_WINDOW_DAYS=7
SUITE_FLAKE_WINDOW_DAYS=$((10#$SUITE_FLAKE_WINDOW_DAYS))
if [ -z "${SUITE_FLAKE_LEDGER:-}" ]; then
  if [ -n "${FAIL_LOG_DIR:-}" ]; then
    SUITE_FLAKE_LEDGER="$FAIL_LOG_DIR/flake-ledger.jsonl"
  elif [ -n "${HOME:-}" ]; then
    SUITE_FLAKE_LEDGER="$HOME/.himmel/suite-flake-ledger.jsonl"
  else
    SUITE_FLAKE_LEDGER=""
  fi
fi

if [ -z "${SUITE_FLAKE_REPO_ID:-}" ]; then
  # shellcheck source=scripts/lib/flake-repo-id.sh
  if [ -r "$REPO_ROOT/scripts/lib/flake-repo-id.sh" ] && . "$REPO_ROOT/scripts/lib/flake-repo-id.sh"; then
    SUITE_FLAKE_REPO_ID=$(_flake_repo_id "$REPO_ROOT")
  fi
fi
SUITE_FLAKE_REPO_ID=$(printf '%s' "${SUITE_FLAKE_REPO_ID:-}" | tr -c 'A-Za-z0-9._:@-' '_')

_suite_no_retry() {
  local _hdr
  _hdr=$(head -n 20 "$1" 2>/dev/null | grep -E '^#[[:space:]]*no-retry([[:space:]:]|$)')
  [ -n "$_hdr" ]
}

_trust_match() {
  local _rc=0
  grep -qE -f "$_trust_pats" <<< "$1" || _rc=$?
  [ "$_rc" -ne 1 ]
}

_suite_trust_path() {
  local _list="${SUITE_TRUST_PATHS:-$REPO_ROOT/scripts/ci/ci-trust-paths.txt}" _dir _stem _f _base _found=1
  [ -r "$_list" ] || return 0
  _trust_pats=$(mktemp "${TMPDIR:-/tmp}/himmel-trust.XXXXXX") || return 0
  grep -vE '^[[:space:]]*(#|$)' "$_list" > "$_trust_pats" || _found=$?
  if [ "$_found" -gt 1 ]; then
    rm -f "$_trust_pats"
    return 0
  fi
  _found=1
  if _trust_match "${1#"$tier_repo_root"/}"; then
    _found=0
  else
    _dir=${1%/*}
    _stem=${1##*/}
    _stem=${_stem#test-}
    _stem=${_stem%.sh}
    while [ "$_found" -ne 0 ] && [ -n "$_stem" ]; do
      for _f in "$_dir/$_stem".*; do
        [ -e "$_f" ] || continue
        _base=${_f##*/}
        [ "${_base%.*}" = "$_stem" ] || continue
        if _trust_match "${_f#"$tier_repo_root"/}"; then _found=0; break; fi
      done
      case "$_stem" in *-*) _stem=${_stem%-*} ;; *) break ;; esac
    done
  fi
  rm -f "$_trust_pats"
  return "$_found"
}

_suite_quarantined() {
  case "$tiers_quarantine_nl" in
    *"
${1#"$tier_repo_root"/}
"*) return 0 ;;
  esac
  return 1
}

_flake_json_str() {
  tr '\n\t' '  ' | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

_flake_record() {
  local _s _repo _cases _now _cut _prior _row _host
  _s=$(printf '%s' "$1" | _flake_json_str)
  _repo=$(printf '%s' "$SUITE_FLAKE_REPO_ID" | _flake_json_str)
  _cases=$(grep -E '^[[:space:]]*(not ok|FAIL|\[FAIL\])' "$3" 2>/dev/null | head -n 3 | tr '\n' '|' | cut -c1-300 | _flake_json_str)
  _now=$(date +%s 2>/dev/null || echo 0)
  if [ -z "$SUITE_FLAKE_LEDGER" ]; then
    printf '[NOTE] %s — flake not recorded: no ledger path (set SUITE_FLAKE_LEDGER)\n' "$1"
    return 0
  fi
  if [ -z "$_repo" ]; then
    printf 'WARN: %s — flake not recorded: no repo id (scripts/lib/flake-repo-id.sh unreadable, set SUITE_FLAKE_REPO_ID)\n' "$1" >&2
    return 0
  fi
  if [ -L "$SUITE_FLAKE_LEDGER" ]; then
    printf 'WARN: %s is a symlink — refusing to append the flake ledger row there.\n' "$SUITE_FLAKE_LEDGER" >&2
    return 0
  fi
  _cut=$(( _now - SUITE_FLAKE_WINDOW_DAYS * 86400 ))
  _prior=0
  if [ -f "$SUITE_FLAKE_LEDGER" ]; then
    _prior=$(awk -v s="\"suite\":\"$_s\"" -v r="\"repo\":\"$_repo\"" -v min="$_cut" \
      'index($0, s) && index($0, r) && match($0, /"ts":[0-9]+/) { if (substr($0, RSTART + 5, RLENGTH - 5) + 0 >= min) n++ } END { print n + 0 }' \
      "$SUITE_FLAKE_LEDGER" 2>/dev/null) || _prior=0
  fi
  _host=$(hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown)
  _row=$(printf '{"v":1,"ts":%s,"host":"%s","source":"run-shell-tests","kind":"flake","suite":"%s","repo":"%s","case":"%s","rc":%s,"sha":"%s","run":"%s"}' \
    "$_now" "$(printf '%s' "${_host:-unknown}" | _flake_json_str)" "$_s" "$_repo" "$_cases" "$2" "$REPORT_HEAD" \
    "$(printf '%s' "${GITHUB_RUN_ID:-}" | _flake_json_str)")
  mkdir -p "$(dirname "$SUITE_FLAKE_LEDGER")" 2>/dev/null
  if ! printf '%s\n' "$_row" >> "$SUITE_FLAKE_LEDGER" 2>/dev/null; then
    printf 'WARN: could not append the flake ledger row to %s\n' "$SUITE_FLAKE_LEDGER" >&2
  fi
  if [ "${_prior:-0}" -ge 1 ]; then
    printf '[FLAKE-TICKET] file a ticket: %s has flaked %s time(s) before inside %s days — a repeat flake is a defect, not noise (no Jira call is made from CI)\n' \
      "$1" "$_prior" "$SUITE_FLAKE_WINDOW_DAYS"
  fi
}
_flake_announce() {
  local _p="$1" _rc="$2" _esc
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    _esc=$(printf '%s' "$_p" | sed -e 's/%/%25/g' -e 's/\r/%0D/g')
    printf '::warning title=FLAKE::%s\n' "$_esc"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ] && [ ! -L "$GITHUB_STEP_SUMMARY" ]; then
    {
      [ "$flake" -le 1 ] && printf '### FLAKE: suites that failed once and passed on the single retry\n\n'
      printf -- "- \`%s\` (first run rc=%s)\n" "$_p" "$_rc"
    } >> "$GITHUB_STEP_SUMMARY" 2>/dev/null
  fi
  return 0
}
timed_out=0
cap_exceeded_clean=0
cap_alert=0
unrun_suites=""
budget_expired=0
run_start=$SECONDS

git_test_env_pin_perf

conditional_filter_active=0
changed_set=""
if [ -n "$changed_since" ]; then
  if resolved=$(git rev-parse --verify --quiet --end-of-options "${changed_since}^{commit}" 2>/dev/null) && \
     changed_tracked=$(git diff --name-only "$resolved" 2>/dev/null) && \
     changed_untracked=$(git ls-files --others --exclude-standard 2>/dev/null); then
    changed_set="${changed_tracked}
${changed_untracked}"
    conditional_filter_active=1
  else
    printf 'NOTE: --changed-since "%s" did not resolve (not a git repo, bad ref, or git failed) — running every suite.\n' \
      "$changed_since" >&2
  fi
fi

#
docs_only_skip_active=0
if [ "$SUITE_TIER_MODE" != "pr" ] && [ "$SUITE_TIER_MODE" != "impacted" ] && [ "$conditional_filter_active" -eq 1 ] && [ "$impacted_active" -eq 0 ]; then
  docs_only_skip_active=1
  _docs_saw_path=0
  while IFS= read -r _docs_p; do
    [ -n "$_docs_p" ] || continue
    _docs_saw_path=1
    if ! grep -Eq '^docs/|\.md$' <<< "$_docs_p"; then
      docs_only_skip_active=0
      break
    fi
  done <<EOF
$changed_set
EOF
  [ "$_docs_saw_path" -eq 1 ] || docs_only_skip_active=0
fi

plan_narrowed=0
plan_narrowed_why=""
if [ -n "$extra_skips" ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}--skip-extra, "
fi
if [ -n "$leave_out_nl" ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}SUITE_LEAVE_OUT_LIST, "
fi
if [ "$conditional_filter_active" -eq 1 ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}--changed-since, "
fi
if [ "$SUITE_TIER_MODE" != "all" ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}SUITE_TIER_MODE=${SUITE_TIER_MODE}, "
fi
if [ "$docs_only_skip_active" -eq 1 ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}docs-only fast lane, "
fi
if [ "$shard_total" -gt 0 ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}--shard ${shard_spec}, "
fi
if [ "$impacted_active" -eq 1 ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}--impacted ${impacted_range}, "
fi
if [ "$only_list_active" -eq 1 ]; then
  plan_narrowed=1
  plan_narrowed_why="${plan_narrowed_why}--only-list ${only_list_file}, "
fi
plan_narrowed_why="${plan_narrowed_why%, }"


suite_filter_reason() {
  local _relpath="$1" _key="$2" _reason _ere _not_impacted=0
  _filter_reason=""

  if [ "$only_list_active" -eq 1 ]; then
    case "$only_list_nl" in
      *"
${_key#"$only_list_repo_root"/}
"*) ;;
      *)
        _filter_reason="not in --only-list ${only_list_file}"
        return 0
        ;;
    esac
  fi

  if [ "$impacted_active" -eq 1 ]; then
    case "$impacted_nl" in
      *"
${_key#"$impacted_repo_root"/}
"*) ;;
      *)
        _not_impacted=1
        if [ "$SUITE_TIER_MODE" != "pr" ]; then
          _filter_reason="impacted: no reference to a file changed in ${impacted_range}"
          return 0
        fi
        ;;
    esac
  fi

  if _reason=$(is_skipped "$_key" "$_relpath"); then
    _filter_reason="$_reason"
    return 0
  fi

  if [ "$docs_only_skip_active" -eq 1 ]; then
    _filter_reason="docs-only diff (no code path changed)"
    return 0
  fi

  case "$leave_out_nl" in
    *"
${_key#"$tier_repo_root"/}
"*)
      _filter_reason="full run: left to the daily job (scripts/ci/full-run-leaves-out.txt)"
      return 0
      ;;
  esac

  case "$tiers_daily_nl" in
    *"
${_key#"$tier_repo_root"/}
"*)
      if [ "$SUITE_TIER_MODE" != "daily" ]; then
        _filter_reason="tier: daily (timing suite; runs in the timing-daily job, not in SUITE_TIER_MODE=${SUITE_TIER_MODE})"
        return 0
      fi
      ;;
    *)
      if [ "$SUITE_TIER_MODE" = "daily" ]; then
        _filter_reason="tier: not daily (SUITE_TIER_MODE=daily runs only daily-tier suites)"
        return 0
      fi
      ;;
  esac
  if [ "$SUITE_TIER_MODE" = "flow" ]; then
    case "$tiers_flow_nl" in
      *"
${_key#"$tier_repo_root"/}
"*) ;;
      *)
        _filter_reason="tier: not flow (SUITE_TIER_MODE=flow runs only flow-tier suites)"
        return 0
        ;;
    esac
  fi
  if [ "$SUITE_TIER_MODE" = "pr" ]; then
    if [ "$tiers_pr_full" -eq 0 ] && { [ "$impacted_active" -eq 0 ] || [ "$_not_impacted" -eq 1 ]; }; then
      case "$tiers_local_nl" in
        *"
${_key#"$tier_repo_root"/}
"*)
          _filter_reason="tier: local (SUITE_TIER_MODE=pr runs a local suite only when impacted)"
          return 0
          ;;
      esac
    fi
    if [ "$impacted_active" -eq 1 ] && [ "$_not_impacted" -eq 1 ]; then
      case "$tiers_quarantine_nl" in
        *"
${_key#"$tier_repo_root"/}
"*)
          _filter_reason="tier: quarantine (SUITE_TIER_MODE=pr skips a quarantine suite the impacted selection does not reach)"
          return 0
          ;;
      esac
    fi
  elif tier_lookup "$_key" "$_relpath"; then
    if [ "$SUITE_TIER_MODE" = "fast" ]; then
      _filter_reason="tier: extended (SUITE_TIER_MODE=fast) — ${_tier_reason}"
      return 0
    fi
  elif [ "$SUITE_TIER_MODE" = "extended" ]; then
    _filter_reason="tier: not extended-listed (SUITE_TIER_MODE=extended runs only extended-tier suites)"
    return 0
  fi

  if [ "$conditional_filter_active" -eq 1 ] && _ere=$(conditional_ere "$_key"); then
    if ! conditional_matches "$_ere"; then
      _filter_reason="conditional: no changed path matches ${_ere}"
      return 0
    fi
  fi

  if capability_lookup "$_key" && ! command -v "$_cap_tool" >/dev/null 2>&1; then
    _filter_reason="capability: ${_cap_tool} not on PATH — ${_cap_reason}"
    return 0
  fi

  return 1
}

[ -r "$REPO_ROOT/scripts/lib/suite-bwrap.sh" ] || { echo "run-shell-tests.sh: cannot load scripts/lib/suite-bwrap.sh — refusing" >&2; exit 2; }
unset _SUITE_BWRAP_LOADED
# shellcheck source=../lib/suite-bwrap.sh
. "$REPO_ROOT/scripts/lib/suite-bwrap.sh"
[ "${_SUITE_BWRAP_LOADED:-}" = 1 ] || { echo "run-shell-tests.sh: scripts/lib/suite-bwrap.sh did not load completely — refusing" >&2; exit 2; }

SUITE_SANDBOX="${SUITE_SANDBOX:-auto}"
sandbox_active=0 sandbox_why=""
_sb_why_arg="" _sb_why_setup=""
_s="$scan_resolved/"
if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ]; then _sb_why_arg="inside a test fixture"
elif [ "$witness_on" -eq 1 ]; then _sb_why_arg="home-canary run: its witness must see HOME writes"
elif [ "${_s#"$(pwd -P)"/}" = "$_s" ]; then _sb_why_arg="scan root outside this runner's tree"
elif [ "$list_only" -eq 1 ] && [ "$classify" -eq 0 ]; then _sb_why_arg="--list"
fi
if [ -f "$REPO_ROOT/.git" ]; then
  _wt_common=$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir) || _wt_common=""
  case "$_wt_common" in /?*) ;; *) _sb_why_setup="linked worktree's primary checkout cannot be discovered" ;; esac
fi
_sb_decide_args=()
[ -z "$_sb_why_arg" ] || _sb_decide_args+=(--arg "$_sb_why_arg")
[ -z "$_sb_why_setup" ] || _sb_decide_args+=(--setup "$_sb_why_setup")
_sb_dec=$(suite_bwrap_decide ${_sb_decide_args[@]+"${_sb_decide_args[@]}"} /dev/null/run-shell-tests-probe) || exit 2
case "$_sb_dec" in
  bwrap) sandbox_active=1 ;;
  "direct "*) _sb_dec=${_sb_dec#direct }; sandbox_why=${_sb_dec#* } ;;
  *) echo "run-shell-tests.sh: unreadable sandbox decision [$_sb_dec]" >&2; exit 2 ;;
esac
_home_bad=0
_home_real=$(cd -P "${HOME:-/}" 2>/dev/null && pwd -P) || _home_real="${HOME:-}"  # swallow-ok: an unresolvable HOME is judged by its raw text
_root_real=$(cd -P "$REPO_ROOT" && pwd -P) || _root_real="$REPO_ROOT"
_prim=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || _prim=""  # swallow-ok: a scan tree that is not a repo has no primary checkout
_prim="${_prim%/.git}"
[ -n "$_prim" ] || _prim="$_root_real"
for _h in "${HOME:-}" "$_home_real"; do
  case "$_h" in ''|/) _home_bad=1 ;; esac
  case "$_h/" in "$_root_real"/*|"$REPO_ROOT"/*|"$_prim"/*|"$scan_resolved"/*) _home_bad=1 ;; esac
done
if [ "$sandbox_active" -eq 1 ] && [ "$_home_bad" -eq 1 ]; then
  if [ "$SUITE_SANDBOX" = bwrap ]; then
    echo "run-shell-tests.sh: SUITE_SANDBOX=bwrap, but HOME cannot be made private (empty, /, or inside the checkout or scan root) — refusing" >&2
    exit 2
  fi
  sandbox_active=0 sandbox_why="HOME cannot be made private"
fi
_ncpu=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || _ncpu=1  # swallow-ok: an unknown CPU count runs serial
case "$_ncpu" in ''|*[!0-9]*) _ncpu=1 ;; esac
_suite_slot_default() {
  if [ "$1" -ge 20 ] && [ "$2" -ge 25165824 ]; then echo 4
  elif [ "$1" -ge 20 ] && [ "$2" -ge 16777216 ]; then echo 3
  elif [ "$1" -ge 12 ] && [ "$2" -ge 12582912 ]; then echo 2
  else echo 1
  fi
}
_flock_bin=""
for _fb in /usr/bin/flock /bin/flock; do
  if [ -x "$_fb" ]; then _flock_bin=$_fb; break; fi
done
if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${SUITE_HOST_LOCK_FLOCK:-}" ]; then
  _flock_bin=""
  [ ! -x "$SUITE_HOST_LOCK_FLOCK" ] || _flock_bin=$SUITE_HOST_LOCK_FLOCK
fi
_host_lock_ok=0
if [ -n "$_flock_bin" ] && "$_flock_bin" -E 75 -n -s 9 9</dev/null 2>/dev/null; then _host_lock_ok=1; fi  # prim-ok: shared/exclusive lock, which with_lock cannot express; the kernel drops it when the holder dies
suite_slots=1
if [ "$sandbox_active" -eq 1 ] && [ "$_host_lock_ok" -eq 1 ]; then
  _mem_kib=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null) || _mem_kib=0  # swallow-ok: unknown RAM never earns a second slot
  case "$_mem_kib" in ''|*[!0-9]*) _mem_kib=0 ;; esac
  suite_slots=$(_suite_slot_default "$_ncpu" "$_mem_kib")
fi
[ -z "${SUITE_SLOTS:-}" ] || suite_slots=$(_suite_num SUITE_SLOTS "$SUITE_SLOTS" 1)
_host_lock="" host_lock_waited=0 _host_lock_nested=0 _host_lock_parent_mode=""
if [ "${SUITE_LOCK:-1}" != 0 ]; then
  _hl_marker_path=""
  if [ "${list_only:-0}" -eq 0 ] && [ -n "${HIMMEL_SUITE_HOST_LOCK_HELD:-}" ]; then
    case "$HIMMEL_SUITE_HOST_LOCK_HELD" in
      "$HIMMEL_SUITE_HOST_LOCK_PROTOCOL":[sx]:?*)
        _hl_marker_path=${HIMMEL_SUITE_HOST_LOCK_HELD#*:*:}
        _host_lock_parent_mode=${HIMMEL_SUITE_HOST_LOCK_HELD#*:}
        _host_lock_parent_mode=${_host_lock_parent_mode%%:*} ;;
      *) echo "run-shell-tests.sh: the parent runner holds a host suite lock of another protocol (HIMMEL_SUITE_HOST_LOCK_HELD is not version $HIMMEL_SUITE_HOST_LOCK_PROTOCOL) — refusing every suite" >&2
         exit 2 ;;
    esac
  fi
  if [ -z "$_flock_bin" ]; then
    if [ "$suite_slots" -gt 1 ]; then
      printf 'WARN: SUITE_SLOTS=%s needs the host suite lock for run-alone exclusion — using 1 slot\n' "$suite_slots" >&2
      suite_slots=1
    fi
  elif [ "${list_only:-0}" -eq 0 ]; then
    if [ -n "${SUITE_HOST_LOCK:-}" ]; then
      _host_lock=$SUITE_HOST_LOCK
    elif [ -n "$_hl_marker_path" ]; then
      _host_lock=$_hl_marker_path
    elif [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${TMPDIR:-}" ]; then
      _host_lock="$TMPDIR/himmel-shell-suite-host"
    else
      # shellcheck source=../lib/himmel-tmp.sh
      # shellcheck disable=SC1091
      if { [ -r "$REPO_ROOT/scripts/lib/himmel-tmp.sh" ] && . "$REPO_ROOT/scripts/lib/himmel-tmp.sh"; }; then
        _host_lock=$(himmel_suite_host_lock) || _host_lock=""
      fi
    fi
    case "$_host_lock" in ''|/*) ;; *) _host_lock="$PWD/$_host_lock" ;; esac
    if [ "$_host_lock_ok" -ne 1 ] || [ -z "$_host_lock" ]; then
      echo "run-shell-tests.sh: host suite lock indeterminate — refusing" >&2
      exit 2
    fi
    if [ "$_host_lock" = "$_hl_marker_path" ]; then
      _host_lock_nested=1
    elif ! (umask 077 && mkdir -p "${_host_lock%/*}"); then
      echo "run-shell-tests.sh: cannot create the directory of the host suite lock $_host_lock — refusing" >&2
      exit 2
    fi
  fi
fi
_host_lock_take() {
  host_lock_waited=0
  [ -n "$_host_lock" ] && [ "$_host_lock_nested" -eq 0 ] || return 0
  exec 7>>"$_host_lock.gate" 8>>"$_host_lock.rw" || { echo "run-shell-tests.sh: cannot open the host suite lock $_host_lock — refusing" >&2; exit 2; }
  _host_lock_flock -x 7
  _host_lock_flock "$1" 8
  exec 7>&-
}
_host_lock_flock() {
  local _rc
  while :; do
    _rc=0
    "$_flock_bin" -E 75 -w 1 "$1" "$2" || _rc=$?  # prim-ok: shared/exclusive lock, which with_lock cannot express; the kernel drops it when the holder dies
    case "$_rc" in
      0) return 0 ;;
      75) host_lock_waited=$((host_lock_waited + 1))
          [ $((host_lock_waited % 60)) -ne 1 ] || printf 'WAITING: host suite lock %s (run-alone exclusion across slots)\n' "$_host_lock" >&2 ;;
      *) echo "run-shell-tests.sh: flock failed (rc=$_rc) on the host suite lock $_host_lock — refusing" >&2; exit 2 ;;  # prim-ok: error message naming the tool
    esac
  done
}
_host_lock_drop() {
  [ -z "$_host_lock" ] || [ "$_host_lock_nested" -eq 1 ] || exec 8>&-
}

parallel_deny_file="${SUITE_PARALLEL_DENY:-$REPO_ROOT/scripts/ci/parallel-deny.txt}"
parallel_deny=""
_parallel_deny_load() {
  local _pd_glob _pd_reason
  local _pd_text
  [ -f "$parallel_deny_file" ] || return 1
  _pd_text=$(cat -- "$parallel_deny_file" 2>/dev/null) || return 1  # swallow-ok: an unreadable deny list returns 1 and the caller refuses the run
  parallel_deny=""
  while read -r _pd_glob _pd_reason || [ -n "$_pd_glob" ]; do
    case "$_pd_glob" in ''|'#'*) continue ;; esac
    parallel_deny="${parallel_deny}${_pd_glob}
"
  done <<< "$_pd_text"
}
_suite_parallel_denied() {
  local _p
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    # shellcheck disable=SC2254  # the list entries are patterns
    case "/$1" in $_p) return 0 ;; esac
  done <<< "$parallel_deny"
  return 1
}
_suite_jobs_decide() {
  if [ -n "${SUITE_JOBS:-}" ]; then
    suite_jobs=$(_suite_num SUITE_JOBS "$SUITE_JOBS" 1)
  elif [ "${GITHUB_ACTIONS:-}" = true ] && [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ] && ! proc_tree_is_windows; then
    suite_jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || suite_jobs=1  # swallow-ok: an unknown CPU count runs serial
    suite_jobs=$(_suite_num "the CPU count" "$suite_jobs" 1)
    [ "$suite_jobs" -le 4 ] || suite_jobs=4
  elif [ "$sandbox_active" -eq 1 ] && [ "$_ncpu" -ge 8 ]; then
    suite_jobs=2
    [ "$_ncpu" -lt 16 ] || suite_jobs=4
  else
    suite_jobs=1
  fi
  _deny_unknown=0
  if [ "$list_only" -eq 0 ] && ! _parallel_deny_load; then
    _deny_unknown=1
    if [ "$suite_jobs" -gt 1 ]; then
      printf 'WARN: parallel deny-list %s is unreadable — running suites one at a time\n' "$parallel_deny_file" >&2
      suite_jobs=1
    fi
  fi
}
if [ "$print_jobs" -eq 1 ]; then
  _suite_jobs_decide
  printf '%s\n' "$suite_jobs" >&6
  exit
fi
shard_assignment=""
shard_binpack=0
_shard_nl=$'\n'
if [ "$shard_total" -gt 0 ]; then
  _shard_ledger="${SUITE_DURATIONS:-$REPO_ROOT/scripts/ci/suite-durations.tsv}"
  _shard_tab=$(printf '\t')
  if [ -f "$_shard_ledger" ] && [ -r "$_shard_ledger" ]; then
    _shard_eligible=""
    _shard_eligible_n=0
    _shard_alone=""
    if ! _parallel_deny_load; then
      echo "ERROR: --shard: the parallel deny-list $parallel_deny_file is unreadable — refusing to report green. Weighting run-alone suites on some shards and not others would put two partitions in force." >&2
      exit 1
    fi
    while IFS= read -r _shard_suite <&4; do
      [ -n "$_shard_suite" ] || continue
      _shard_rel="${_shard_suite#"${scan}"/}"
      if suite_filter_reason "$_shard_rel" "${scan_resolved}/${_shard_rel}"; then
        continue
      fi
      _shard_eligible="${_shard_eligible}${_shard_suite}${_shard_nl}"
      if _suite_parallel_denied "${scan_resolved}/${_shard_rel}"; then
        _shard_alone="${_shard_alone}${_shard_suite}${_shard_nl}"
      fi
      _shard_eligible_n=$((_shard_eligible_n + 1))
    done 4< "$suites_file"

    _shard_lanes=4
    _shard_ledger_final_nl=1
    if [ -s "$_shard_ledger" ] && [ -n "$(tail -c 1 "$_shard_ledger" 2>/dev/null)" ]; then
      _shard_ledger_final_nl=0
    fi
    _shard_bytes_file=$(mktemp "${TMPDIR:-/tmp}/rst-shard-bytes.XXXXXX")
    _shard_durations_file=$(mktemp "${TMPDIR:-/tmp}/rst-shard-durations.XXXXXX") || { echo "ERROR: --shard: cannot create the duration scratch file — refusing to report green." >&2; exit 1; }
    _shard_plan=$(_SHARD_ELIGIBLE="$_shard_eligible" _SHARD_ALONE="$_shard_alone" _SHARD_LANES="$_shard_lanes" _SHARD_LEDGER="$_shard_ledger" \
      _SHARD_BYTES_FILE="$_shard_bytes_file" _SHARD_FINAL_NL="$_shard_ledger_final_nl" \
      LC_ALL=C awk '
          { _bytes += length($0) + 1 }
          /^[[:space:]]*#/ { next }
          {
            split($0, f, "\t")
            if (f[1] != "" && f[2] ~ /^[0-9]+$/) { dur[f[1]] = f[2] + 0; vals[++nv] = f[2] + 0 }
          }
          END {
            for (i = 2; i <= nv; i++) {
              v = vals[i]; j = i - 1
              while (j >= 1 && vals[j] > v) { vals[j + 1] = vals[j]; j-- }
              vals[j + 1] = v
            }
            med = (nv > 0) ? vals[int((nv + 1) / 2)] : 1
            if (med < 1) med = 1
            if (nv == 0) {
              printf "run-shell-tests.sh: --shard: duration ledger %s parsed 0 rows — partition degenerates to round-robin; refresh scripts/ci/suite-durations.tsv\n", \
                ENVIRON["_SHARD_LEDGER"] > "/dev/stderr"
            }
            na = split(ENVIRON["_SHARD_ALONE"], alone_rows, "\n")
            for (i = 1; i <= na; i++) if (alone_rows[i] != "") alone[alone_rows[i]] = 1
            n = split(ENVIRON["_SHARD_ELIGIBLE"], rows, "\n")
            for (i = 1; i <= n; i++) {
              if (rows[i] == "") continue
              d = (rows[i] in dur) ? dur[rows[i]] : med
              if (d < 1) d = 1
              if (rows[i] in alone) d *= ENVIRON["_SHARD_LANES"]
              printf "%012d\t%s\n", d, rows[i]
            }
            if (ENVIRON["_SHARD_FINAL_NL"] == "0") _bytes -= 1
            print _bytes > ENVIRON["_SHARD_BYTES_FILE"]
            close(ENVIRON["_SHARD_BYTES_FILE"])
          }
        ' "$_shard_ledger" \
      | tee "$_shard_durations_file" \
      | LC_ALL=C sort -t "$_shard_tab" -k1,1r -k2,2 \
      | awk -F'\t' -v n="$shard_total" '
          BEGIN { for (i = 0; i < n; i++) load[i] = 0 }
          {
            best = 0
            for (i = 1; i < n; i++) if (load[i] < load[best]) best = i
            load[best] += $1 + 0
            print best "\t" $2
          }
        ')
    _shard_plan_rc=$?
    _shard_ledger_bytes=$(wc -c < "$_shard_ledger")
    _shard_ledger_bytes=$(( _shard_ledger_bytes ))
    _shard_read_bytes=$(cat "$_shard_bytes_file" 2>/dev/null)
    _shard_read_bytes="${_shard_read_bytes:-0}"
    _shard_read_bytes=$(( _shard_read_bytes ))
    rm -f "$_shard_bytes_file"

    _shard_mine_list=""
    _shard_mine_n=0
    while IFS="$_shard_tab" read -r _shard_bin _shard_path; do
      [ -n "$_shard_path" ] || continue
      [ "$_shard_bin" = "$shard_offset" ] || continue
      _shard_mine_list="${_shard_mine_list}${_shard_path}${_shard_nl}"
      _shard_mine_n=$((_shard_mine_n + 1))
    done <<< "$_shard_plan"

    _shard_verdict=$(printf '%s' "$_shard_eligible" \
      | _SHARD_PLAN="$_shard_plan" awk -v me="$shard_offset" '
          { want[$0] = 1; want_n++ }
          END {
            n = split(ENVIRON["_SHARD_PLAN"], rows, "\n")
            for (i = 1; i <= n; i++) {
              if (rows[i] == "") continue
              t = index(rows[i], "\t")
              if (t == 0) exit 1
              bin = substr(rows[i], 1, t - 1)
              suite = substr(rows[i], t + 1)
              if (!(suite in want) || (suite in seen)) exit 1
              seen[suite] = 1
              placed++
              if (bin == me) mine++
            }
            if (placed + 0 != want_n + 0) exit 1
            print "OK " (want_n + 0) " " (mine + 0)
          }
        ')
    _shard_fail_clause=""
    if [ "$_shard_plan_rc" -ne 0 ]; then
      _shard_fail_clause=" (the join|sort|pack pipeline exited $_shard_plan_rc)"
    elif [ "$_shard_read_bytes" -ne "$_shard_ledger_bytes" ]; then
      _shard_fail_clause=" (the join read $_shard_read_bytes of $_shard_ledger_bytes ledger bytes)"
    fi
    if [ -n "$_shard_fail_clause" ] || [ "$_shard_verdict" != "OK $_shard_eligible_n $_shard_mine_n" ]; then
      printf 'ERROR: --shard: the duration bin-pack did not place every eligible suite exactly once, or this shard'"'"'s slice of the plan does not match it%s — refusing to report green. Recovering locally would leave this shard on a different partition from its siblings, so the run goes red rather than quietly thin.\n' \
        "$_shard_fail_clause" >&2
      exit 1
    fi
    shard_assignment="${_shard_nl}${_shard_mine_list}${_shard_nl}"
    shard_binpack=1
  else
    printf "run-shell-tests.sh: --shard: duration ledger '%s' is missing or unreadable — falling back to round-robin assignment (balance only; the partition stays exact)\n" \
      "$_shard_ledger" >&2
  fi
fi

live_root=""
live_hard_standalone=""
live_hard_standalone=" */scripts/himmelctl/test/test-standalone-bundle.sh"
live_hard="${SUITE_LIVE_HARD-*/scripts/handover/test-merge-on-green.sh */scripts/handover/test-merge-on-green-b.sh$live_hard_standalone */scripts/ci/test-run-shell-tests*.sh}"
_live_is_hard() {
  local _p _pats
  [ -n "$live_hard" ] || return 1
  read -ra _pats <<< "$live_hard"
  for _p in "${_pats[@]}"; do
    # shellcheck disable=SC2254  # the list entries are patterns
    case "/$1" in $_p) return 0 ;; esac
  done
  return 1
}
live_seed='# sentinel chief doc

## Results
'
live_files="HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_JUDGE_DOC"
live_dirs="HIMMEL_CONSOLE_WORKDIR HIMMEL_CONSOLE_RUNDIR HANDOVER_DIR CLAUDE_CONFIG_DIR CODEX_HOME"
live_sched="crontab at atq atrm"
_live_reset() {
  local _v
  rm -rf "${live_root:?}/state" "${live_root:?}/bin" "${live_root:?}/scheduler-calls.log" 2>/dev/null
  mkdir -p "$live_root/state" "$live_root/bin" || return 1
  for _v in $live_files; do printf '%s' "$live_seed" > "$live_root/state/$_v" || return 1; done
  for _v in $live_dirs; do mkdir "$live_root/state/$_v" || return 1; done
  if [ "$witness_on" -eq 1 ]; then
    live_witness_reset "$live_root" "$live_root/home" "$live_root/handover-root" "$witness_env" || return 1
  fi
  for _v in $live_sched; do
    # shellcheck disable=SC2016  # the shim body expands when the shim runs
    printf '#!/usr/bin/env bash
printf '"'"'%%s %%s\\n'"'"' %s "$*" >> %q
_d=%q
if [ -n "${HIMMEL_SUITE_SCHED_REAL:-}" ] && [ "${HIMMEL_SUITE_SHIM_DIR:-}" = "$_d" ]; then
  _p=":$PATH:"; _p=${_p//":$_d:"/:}; _p=${_p#:}; _p=${_p%%:}
  _r=$(PATH=$_p; type -P %s) && exec "$_r" "$@"
  echo "%s: command not found" >&2; exit 127
fi
echo "%s: refused by run-shell-tests.sh: a suite reached the real scheduler" >&2
exit 1
' \
      "$_v" "$live_root/scheduler-calls.log" "$live_root/bin" "$_v" "$_v" "$_v" > "$live_root/bin/$_v" || return 1
    chmod +x "$live_root/bin/$_v" || return 1
  done
}
_live_env() {
  local _v _set=""
  [ -n "$live_root" ] || return 0
  for _v in $live_dirs; do [ -z "${!_v:-}" ] || _set="$_set $_v"; done
  for _v in $(compgen -v HIMMEL_CONSOLE_) $(compgen -v HIMMEL_INBOX); do unset "$_v"; done
  for _v in $live_dirs; do unset "$_v"; done
  for _v in $live_files $_set; do export "$_v=$live_root/state/$_v"; done
  if _live_is_hard "$1"; then unset HIMMEL_SUITE_SCHED_REAL; else export HIMMEL_SUITE_SCHED_REAL=1; fi
  export HIMMEL_SUITE_CRONTAB_LOG="$live_root/scheduler-calls.log"
  export HIMMEL_SUITE_SHIM_DIR="$live_root/bin"
  export PATH="$live_root/bin:$PATH"
  [ "$witness_on" -eq 0 ] || live_witness_env "$live_root/home"
}
_live_check() {
  local _v _e _c _dirty=0 _grace _members=""
  live_msgs=""
  witness_msgs=""
  [ -n "$live_root" ] || return 0
  if [ -n "${1:-}" ] && ! proc_tree_is_windows && kill -0 -- "-$1" 2>/dev/null; then
    _grace=0
    while _members=$(proc_tree_group_members "$1") && [ -n "$_members" ] && [ "$_grace" -lt 5 ]; do
      sleep 0.2
      _grace=$((_grace + 1))
    done
    if [ -n "$_members" ]; then
      for _e in $_members; do
        # swallow-ok: the args are a label; a pid that exited meanwhile prints none
        live_msgs="${live_msgs}process survived the suite: pid $_e ($(ps -o args= -p "$_e" 2>/dev/null | cut -c1-120))
"
      done
      proc_tree_group_terminate "$1" 1 >/dev/null 2>&1
      _dirty=1
    fi
  fi
  for _v in $live_files; do
    _c=""
    [ -f "$live_root/state/$_v" ] && IFS= read -r -d '' _c < "$live_root/state/$_v"
    [ "$_c" = "$live_seed" ] && continue
    live_msgs="${live_msgs}wrote the $_v sentinel (a suite inheriting the live value writes the live file)
"
    _dirty=1
  done
  for _v in $live_dirs; do
    if [ ! -d "$live_root/state/$_v" ]; then
      live_msgs="${live_msgs}removed the $_v sentinel dir
"
      _dirty=1
      continue
    fi
    for _e in "$live_root/state/$_v"/* "$live_root/state/$_v"/.[!.]* "$live_root/state/$_v"/..?*; do
      [ -e "$_e" ] || [ -L "$_e" ] || continue
      live_msgs="${live_msgs}wrote into the $_v sentinel dir: ${_e##*/}
"
      _dirty=1
      break
    done
  done
  for _v in $live_sched; do
    [ -x "$live_root/bin/$_v" ] && continue
    live_msgs="${live_msgs}removed the $_v scheduler shim (later suites would reach the real one)
"
    _dirty=1
  done
  if [ -s "$live_root/scheduler-calls.log" ]; then
    while IFS= read -r _c; do
      live_msgs="${live_msgs}scheduler call: $_c (the real scheduler is live operator state)
"
    done < "$live_root/scheduler-calls.log"
    _dirty=1
  fi
  if [ "$witness_on" -eq 1 ]; then
    witness_watched=$((witness_watched + 1))
    live_witness_check "$live_root" "$live_root/home" "$live_root/handover-root" || _dirty=1
  fi
  [ "$_dirty" -eq 0 ] && return 0
  _live_reset || return 2
  return 1
}
if [ "$witness_on" -eq 1 ] && [ "$list_only" -eq 0 ]; then
  # shellcheck source=scripts/ci/live-witness.sh
  # shellcheck disable=SC1091
  if ! { [ -r "$REPO_ROOT/scripts/ci/live-witness.sh" ] && . "$REPO_ROOT/scripts/ci/live-witness.sh"; }; then
    echo "run-shell-tests.sh: cannot load $REPO_ROOT/scripts/ci/live-witness.sh — refusing to run suites unwitnessed under the home-canary" >&2
    exit 2
  fi
  if ! live_witness_exempt_load "${SUITE_LIVE_EXEMPT-$REPO_ROOT/scripts/ci/live-write-exempt.txt}"; then
    echo "run-shell-tests.sh: $LW_EXEMPT_ERR" >&2
    exit 2
  fi
  [ ! -e "$HIMMEL_CANARY_HOME/.env" ] || witness_env="$HIMMEL_CANARY_HOME/.env"
fi
if [ "$list_only" -eq 0 ]; then
  # shellcheck source=../lib/himmel-tmp.sh
  # shellcheck disable=SC1091
  if ! { [ -r "$REPO_ROOT/scripts/lib/himmel-tmp.sh" ] && . "$REPO_ROOT/scripts/lib/himmel-tmp.sh"; }; then
    echo "run-shell-tests.sh: cannot load $REPO_ROOT/scripts/lib/himmel-tmp.sh — refusing to run suites without a disk temp root" >&2
    exit 2
  fi
  live_root=""
  if ! live_root=$(himmel_tmp_mkdir run) || ! _live_reset; then
    [ -z "$live_root" ] || rm -rf "$live_root"
    live_root=""
    echo "run-shell-tests.sh: could not create the live-state sentinels — refusing to run suites against the caller's live state" >&2
    exit 2
  fi
fi

_suite_jobs_decide
_suites_longest_first() {
  [ -n "$1" ] || return 0
  local _sorted
  _sorted=$(printf '%s' "$1" \
    | LC_ALL=C awk -F'\t' 'FILENAME == ARGV[1] { d[$2] = $1; next }
        { printf "%s\t%s\n", ($0 in d) ? d[$0] : "000000000000", $0 }' "$_shard_durations_file" - \
    | LC_ALL=C sort -t "$_shard_tab" -k1,1r -k2,2 \
    | cut -f2-) && [ -n "$_sorted" ] && printf '%s\n' "$_sorted" || printf '%s' "$1"
}
_suites_run_alone_first() {
  local _s _alone="" _rest=""
  while IFS= read -r _s; do
    [ -n "$_s" ] || continue
    if _suite_parallel_denied "${scan_resolved}/${_s#"${scan}"/}"; then
      _alone+="$_s"$'\n'
    else
      _rest+="$_s"$'\n'
    fi
  done < "$suites_file"
  { _suites_longest_first "$_alone"; _suites_longest_first "$_rest"; } > "$suites_file"
}
if [ "$suite_jobs" -gt 1 ] && [ "$list_only" -eq 0 ] && [ "$shard_total" -gt 0 ] && [ "$shard_binpack" -eq 1 ]; then
  _suites_run_alone_first
fi
rm -f "${_shard_durations_file:-}"
lane_root=() lane_pid=() lane_out=()
live_lane_roots=""
if [ "$suite_jobs" -gt 1 ] && [ "$list_only" -eq 0 ]; then
  lane_root[0]="$live_root"
  _lane_main_root="$live_root"
  for (( _li = 1; _li < suite_jobs; _li++ )); do
    live_root=""
    if live_root=$(himmel_tmp_mkdir run); then live_lane_roots="$live_lane_roots $live_root"; fi
    if [ -z "$live_root" ] || ! _live_reset; then
      live_root="$_lane_main_root"
      echo "run-shell-tests.sh: could not create the live-state sentinels for a parallel lane — refusing to run suites against the caller's live state" >&2
      exit 2
    fi
    lane_root[_li]="$live_root"
  done
  live_root="$_lane_main_root"
  printf 'parallel: up to %s suites at once (SUITE_JOBS), deny-list %s\n' "$suite_jobs" "$parallel_deny_file"
fi
sentinel_owner=0
if [ -n "${FAIL_LOG_DIR:-}" ] && [ "${RST_SENTINEL_DIR:-}" != "$FAIL_LOG_DIR" ]; then
  sentinel_owner=1
  export RST_SENTINEL_DIR="$FAIL_LOG_DIR"
  rm -f "$FAIL_LOG_DIR/.run-complete"
fi
_lane_retire_live() {
  [ -n "${_lane_live:-}" ] || return 0
  [ "${_lane_retired_attempt:-}" != "$_attempt" ] || return 0
  if : > "$_lane_live.$_attempt.3"; then
    _lane_retired_attempt="$_attempt"
    return 0
  fi
  _r1_gone=0
  if rm -f "$_lane_live.$_attempt.1" 2>/dev/null || : > "$_lane_live.$_attempt.1" 2>/dev/null; then
    _r1_gone=1
  fi
  if [ "$_r1_gone" -eq 1 ]; then
    : > "$_lane_live.$_attempt.2" 2>/dev/null || true
    rm -f "$_lane_live.$_attempt.2" 2>/dev/null || true
  fi
  rm -f "$_lane_live.$_attempt.3" 2>/dev/null || true
  exit 2
}
_guard() { bash -c "$_guard_text" checkout-guard "$1" "$_guard_root" "$_guard_head"; }
_guard_put_back() {
  _guard restore >/dev/null && return 0
  echo "run-shell-tests.sh: the checkout cannot be put back after $1 — refusing to run more suites" >&2
  exit 2
}
_guard_suite() {
  local found
  found=$(_guard check) && return 0
  _guard_put_back "$suite"
  _guard_wrote=1
  _guard_seen+="$found"$'\n'
  printf '[CHECKOUT] %s — wrote into the checkout (%s); its result is void, and the checkout is put back\n' "$suite" "$(head -n 20 <<<"$found" | paste -sd ' ' -)" | tee -a "$log"
  [ "$rc" -ne 0 ] || rc=1
}
_guard_hold() {
  _gs_suite+=("$suite") _gs_rel+=("$relpath") _gs_key+=("$suite_key") _gs_mf+=("${mf_rel:-}")
  if [ "$rc" -eq 0 ] && [ "$_attempt" -eq 1 ]; then _gs_was+=(""); else
    _gs_was+=(red)
    _gs_red="$suite"
  fi
}
_guard_settle() {
  [ "$_guard_pending" -eq 1 ] || return 0
  _lanes_drain
  local _next=("$suite" "$relpath" "$suite_key" "${mf_rel:-}" "${suite_alone:-0}") _gs_i _wave _wrote
  _wave=$(_guard check) || [ $? -eq 1 ] || _guard_mute=1
  [ "$_guard_mute" -eq 0 ] || {
    echo "run-shell-tests.sh: the checkout cannot be read after the suites that ran at once — refusing to run more suites" >&2
    exit 2
  }
  [ -n "$_wave" ] || [ -z "$_gs_red" ] || {
    echo "run-shell-tests.sh: no write is left to name a writer, and the first result of $_gs_red was red or a second try — refusing to run more suites" >&2
    exit 2
  }
  _guard_put_back "the suites that ran at once"
  _guard_pending=0 _guard_seen=$'\n'
  echo "[CHECKOUT] a suite wrote into the checkout; the ${#_gs_suite[@]} whose results were not yet in run again, one at a time"
  for (( _gs_i = 0; _gs_i < ${#_gs_suite[@]}; _gs_i++ )); do
    suite="${_gs_suite[_gs_i]}" relpath="${_gs_rel[_gs_i]}" suite_key="${_gs_key[_gs_i]}" mf_rel="${_gs_mf[_gs_i]}" suite_alone=0
    if [ "$stopped" -eq 1 ]; then
      stopped_suites="${stopped_suites}  ${suite}
"
      manifest_add "unrun ${mf_rel:-}"
    elif [ "$budget_expired" -eq 1 ] || [ $(( SECONDS - run_start )) -ge "$SUITE_RUN_BUDGET" ]; then
      [ "$budget_expired" -eq 1 ] || rotate_next="$relpath"
      budget_expired=1
      unrun_suites="${unrun_suites}  ${suite}
"
      manifest_add "unrun ${mf_rel:-}"
    else
      lane_suite[0]="$suite" lane_start[0]=$SECONDS
      _suite_attempts
      lane_suite[0]=""
      _suite_account
      [ -z "${_gs_was[_gs_i]}" ] || [ "$rc" -ne 0 ] || [ "$_attempt" -eq 2 ] || printf '[CHECKOUT] %s — red or a second try beside a writer, and green on its run again\n' "$suite"
    fi
  done
  while IFS= read -r _wrote; do
    [ -z "$_wrote" ] || [[ $_guard_seen == *$'\n'"$_wrote"$'\n'* ]] || {
      echo "run-shell-tests.sh: $_wrote was written and no suite repeated it alone — refusing to run more suites" >&2
      exit 2
    }
  done <<< "$_wave"
  _gs_suite=() _gs_rel=() _gs_key=() _gs_mf=() _gs_was=() _gs_red=""
  suite="${_next[0]}" relpath="${_next[1]}" suite_key="${_next[2]}" mf_rel="${_next[3]}" suite_alone="${_next[4]}"
}
_suite_attempts() {
  _attempt=1
  _lane_retired_attempt=""
  first_rc=""
  first_log=""
  _prior_secs=0
  if [ "${suite_alone:-0}" -eq 1 ]; then _host_lock_take -x; else _host_lock_take -s; fi
  run_start=$((run_start + host_lock_waited))
  while :; do
  suite_tmp='' log='' survfile=''
  if [ -n "${_lane_live:-}" ]; then
    log="${_lane_live%/*}/attempt.$_attempt.log"
    : > "$log" || { echo "run-shell-tests.sh: cannot allocate attempt log" >&2; exit 2; }
  elif ! log=$(mktemp) || [ -z "$log" ]; then
    echo "run-shell-tests.sh: cannot allocate attempt log" >&2
    exit 2
  fi
  rcfile="$log.rc"
  survfile="$log.survivors"
  [ -z "${_lane_live:-}" ] || survfile="${_lane_live%/*}/survivors.$_attempt"
  start=$((SECONDS - _prior_secs))

  : > "$rcfile"
  if ! exec 9>"$survfile"; then
    echo "run-shell-tests.sh: cannot open survivor file: $survfile" >&2
    rm -f "$log" "$log.rc" "$survfile"
    exit 2
  fi
  _sbx=()
  suite_timeout=$(_suite_timeout_for "$suite")
  if [ -n "${_lane_live:-}" ]; then
    suite_tmp=$(mktemp -d "${_lane_live%/*}/stmp.XXXXXX") || suite_tmp='' # prim-ok: the lane's temp root sits inside its own lane_out, which sits on the validated disk temp root
  else
    suite_tmp=$(himmel_tmp_mkdir run) || suite_tmp=''
  fi
  [ -n "$suite_tmp" ] || printf '[NOTE] %s — could not create a per-suite temp root under the disk temp root; failing it rather than running it in /tmp\n' "$suite"
  if [ "$sandbox_active" -eq 1 ] && [ -n "$suite_tmp" ] && ! _sb_direct_reason "$suite_key" >/dev/null; then
    _sb_binds=(--bind "$live_root")
    _s="$scan_resolved/"
    [ "${_s#"$REPO_ROOT"/}" != "$_s" ] || _sb_binds+=(--bind "$scan_resolved")
    if suite_bwrap_prepare_tmp "$suite_tmp" && suite_bwrap_argv "${_sb_binds[@]}" --tmp "$suite_tmp" "$suite_key"; then
      _sbx=("${SUITE_BWRAP_ARGV[@]}")
    else
      suite_tmp=''
    fi
  fi
  [ -n "$suite_tmp" ] || printf '[NOT-STARTED] %s\n' "$suite"
  _lane_term_pending=0
  if [ -n "${_lane_live:-}" ]; then
    trap '_lane_term_pending=1' TERM
  fi
  set -m
  { if [ -z "$suite_tmp" ]; then printf '1\n' > "$rcfile"; exit 0; fi
    export TMPDIR="$suite_tmp" TMP="$suite_tmp" TEMP="$suite_tmp"
    export HIMMEL_TEST_FIXTURE=1
    unset SUITE_JOBS SUITE_SLOTS SUITE_SANDBOX
    [ "$SUITE_TIER_MODE" != fast ] || export GUARD_CORPUS_TIER=fast
    unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_REPORT_PR SUITE_TIER SUITE_CONDITIONAL SUITE_REQUIRE_TOOL SUITE_TIERS_TSV SUITE_LEAVE_OUT_LIST
    scrub_override_env
    scrub_session_env
    export HIMMEL_SECRETS_KEYRING=off
    export HEADED_ARM_CPUSLICE=off
    _live_env "$suite"
    if [ -n "$_host_lock" ]; then
      _hl_mode=$_host_lock_parent_mode
      if [ "$_host_lock_nested" -eq 0 ]; then
        _hl_mode=s
        [ "${suite_alone:-0}" -eq 0 ] || _hl_mode=x
      fi
      # shellcheck disable=SC2030
      export HIMMEL_SUITE_HOST_LOCK_HELD="$HIMMEL_SUITE_HOST_LOCK_PROTOCOL:$_hl_mode:$_host_lock"
    fi
    _dfl=()
    ! command -v perl >/dev/null 2>&1 || _dfl=(perl -e "\$SIG{INT} = \$SIG{QUIT} = 'DEFAULT'; exec @ARGV; exit 127")
    if [ "${#_sbx[@]}" -gt 0 ]; then
      "${_sbx[@]}" ${_dfl[@]+"${_dfl[@]}"} bash "$suite" 3<<<"$SUITE_SANDBOX_MARKER" >"$log" 2>&1 </dev/null
    else
      ${_dfl[@]+"${_dfl[@]}"} bash "$suite" >"$log" 2>&1 </dev/null
    fi; printf '%s\n' "$?" > "$rcfile"; } 8>&- &
  suite_pid=$! suite_ident='' watch_ident='' suite_began=$SECONDS
  ( _suite_watch "$suite" "$suite_pid" "$log" "$rcfile" "$suite_timeout" "$((watch_budget - (SECONDS - run_start)))"
    watch_end=$?
    { [ "$watch_end" -eq 1 ] || [ -s "$rcfile" ]; } && exit 0
    if proc_tree_terminate "$suite_pid"; then
      printf '[TIME] %s — exceeded %ss; suite and its descendants terminated\n' \
        "$suite" "$suite_timeout"
    else
      printf '[TIME] %s — exceeded %ss; WARNING: descendants survived termination\n' \
        "$suite" "$suite_timeout"
    fi
    exit "$watch_end" ) 8>&- 9>&- &
  watch_pid=$!
  set +m
  exec 9>&-
  if [ -z "${_lane_live:-}" ]; then
    suite_ident=$(proc_tree_process_identity "$suite_pid") || suite_ident=''
    watch_ident=$(proc_tree_process_identity "$watch_pid") || watch_ident=''
  fi
  if [ -n "${_lane_live:-}" ]; then
    if ! printf 'suite_pid=%s watch_pid=%s suite_tmp=%q log=%q\n_live_complete=1\n' \
      "$suite_pid" "$watch_pid" "$suite_tmp" "$log" > "$_lane_live.$_attempt.1"; then
      : > "$_lane_live.$_attempt.1" 2>/dev/null
      rm -f "$_lane_live.$_attempt.1"
      _lane_worker_stop
      exit 2
    fi
    trap '_lane_worker_stop; exit 143' TERM
    if [ "$_lane_term_pending" -ne 0 ]; then
      _lane_worker_stop
      exit 143
    fi
  fi

  wait "$suite_pid" 2>/dev/null
  past_cap=0
  [ $((SECONDS - suite_began)) -lt "$suite_timeout" ] || past_cap=1

  capped=0
  if [ -s "$rcfile" ]; then
    read -r rc < "$rcfile"
    kill -TERM -"$watch_pid" 2>/dev/null || kill -TERM "$watch_pid" 2>/dev/null
  else
    rc=124
    capped=1
    timed_out=$((timed_out + 1))
  fi
  run_spent=0
  wait "$watch_pid" 2>/dev/null
  [ "$?" -ne 3 ] || run_spent=$capped
  watch_pid=''
  rm -f "$rcfile"
  _survivors=""
  [ "$capped" -eq 1 ] || [ ! -s "$survfile" ] || _survivors=$(cat "$survfile")
  rm -f "$survfile"
  [ -n "$suite_tmp" ] && rm -rf "$suite_tmp" 2>/dev/null
  suite_tmp=''
  if [ -n "${_lane_live:-}" ]; then
    if [ "$capped" -eq 0 ]; then
      if ! printf 'suite_pid=%s watch_pid= suite_tmp= log=\n_live_complete=1\n' "$suite_pid" > "$_lane_live.$_attempt.2"; then
        _lane_worker_stop
        _lane_retire_live
        exit 2
      fi
    else
      _lane_retire_live
    fi
  fi

  live_fail=0
  _live_pgid="$suite_pid"
  [ "$capped" -eq 0 ] || _live_pgid=""
  _live_check "$_live_pgid"
  _live_rc=$?
  [ "$capped" -ne 0 ] || _lane_retire_live
  suite_pid='' watch_pid=''
  if [ -n "$_survivors" ]; then
    live_msgs="${live_msgs}${_survivors}
"
    [ "$_live_rc" -ne 0 ] || _live_rc=1
  fi
  if [ "$_live_rc" -ne 0 ]; then
    if [ -n "$live_msgs" ]; then
      _live_tag="WARN "
      if _live_is_hard "$suite"; then live_fail=1; _live_tag=""; fi
      while IFS= read -r _lm; do
        [ -n "$_lm" ] || continue
        printf '[LIVE-STATE] %s%s — %s\n' "$_live_tag" "$suite" "$_lm"
        printf '[LIVE-STATE] %s%s\n' "$_live_tag" "$_lm" >> "$log"
      done <<LIVEMSGS
$live_msgs
LIVEMSGS
    fi
    if [ -n "$witness_msgs" ]; then
      _live_tag="WARN "
      if live_witness_is_exempt "/$suite"; then
        witness_warn=$((witness_warn + 1))
      else
        live_fail=1; _live_tag=""; witness_hard=$((witness_hard + 1))
      fi
      while IFS= read -r _lm; do
        [ -n "$_lm" ] || continue
        printf '[LIVE-STATE] %s%s — %s\n' "$_live_tag" "$suite" "$_lm"
        printf '[LIVE-STATE] %s%s\n' "$_live_tag" "$_lm" >> "$log"
      done <<WITNESSMSGS
$witness_msgs
WITNESSMSGS
    fi
    [ "$live_fail" -eq 0 ] || [ "$rc" -ne 0 ] || rc=1
  fi
  if [ "$_live_rc" -eq 2 ]; then
    echo "run-shell-tests.sh: could not reset the live-state sentinels after $suite — refusing to run more suites against the caller's live state" >&2
    exit 2
  fi

  _guard_wrote=0
  if [ "$_guard_on" -eq 1 ] && [ -z "${_lane_live:-}" ]; then _guard_suite; fi
  [ "$_guard_wrote" -eq 0 ] || break

  if [ "$rc" -ne 0 ] && [ "$live_fail" -eq 0 ] && [ "$_attempt" -eq 1 ] && _suite_quarantined "$suite_key"; then
    if [ "$capped" -eq 1 ]; then
      printf '[NO-RETRY] %s is tier quarantine and exceeded its %ss cap; a rerun cannot change the run'\''s result\n' "$suite" "$suite_timeout"
    else
      printf '[NO-RETRY] %s is tier quarantine and failed (rc=%s); a rerun cannot change the run'\''s result\n' "$suite" "$rc"
    fi
    break
  fi
  if [ "$rc" -ne 0 ] && [ "$live_fail" -eq 0 ] && [ "$_attempt" -eq 1 ] && ! _suite_no_retry "$suite"; then
    if [ "$capped" -eq 1 ] && [ "$run_spent" -eq 1 ]; then
      printf '[NO-RETRY] %s was still working when the run'\''s %ss budget was used up; it is not run again\n' "$suite" "$watch_budget"
      break
    fi
    if { [ "$capped" -eq 1 ] || [ "$past_cap" -eq 1 ]; } && [ $(( SECONDS - run_start + suite_timeout )) -ge "$retry_budget" ]; then
      printf '[NO-RETRY] %s exceeded its %ss cap; a rerun cannot finish inside the run'\''s %ss budget (%ss left)\n' \
        "$suite" "$suite_timeout" "$retry_budget" "$(( retry_budget - (SECONDS - run_start) ))"
      break
    fi
    if [ "$capped" -eq 1 ]; then
      timed_out=$((timed_out - 1))
      printf '[RETRY] %s exceeded its %ss cap; re-running it once\n' "$suite" "$suite_timeout"
    else
      printf '[RETRY] %s failed (rc=%s); re-running it once\n' "$suite" "$rc"
    fi
    echo '----- first attempt, last 40 lines -----'
    tail -n 40 "$log" | sed 's/^/    /'
    echo '--------------------------'
    first_rc=$rc
    _prior_secs=$((SECONDS - start))
    first_capped=$capped
    first_log="$log"
    _attempt=2
    continue
  fi
  break
  done
  _host_lock_drop
  suite_end=$SECONDS
}

_suite_account() {
  local cases=""
  dur=$(( suite_end - start ))
  _final_capped=$capped
  if [ "$rc" -eq 0 ]; then
    cases=$(_suite_case_result "$log") || { echo "run-shell-tests.sh: cannot read the case counts for $suite" >&2; exit 2; }
  fi
  if [ "$rc" -eq 0 ] && [ "$_attempt" -eq 2 ] && { [ -n "$cases" ] || _log_has_new_skip_line "$first_log" "$log"; }; then
    printf '[RETRY-SKIP] %s retry skipped cases or ran none; keeping the first failure (rc=%s)\n' "$suite" "$first_rc"
    rc=$first_rc
    if [ "$first_capped" -eq 1 ]; then
      capped=1
      timed_out=$((timed_out + 1))
    fi
  fi
  if [ "$rc" -eq 0 ] && [[ "$cases" == "skip "* ]]; then
    skip=$((skip + 1))
    printf '[SKIP] %s — ran no case: %s\n' "$suite" "${cases#skip }"
    manifest_add "none ${mf_rel:-}"
    rm -f "$log"
    return
  fi
  if [ "$cases" = none ]; then
    [ "$rc" -ne 0 ] || rc=1
    printf '\nran no case\n' >> "$log"
  fi
  ran=$((ran + 1))
  _told_rc=$rc
  if [ "$rc" -eq 0 ] && [ "$_attempt" -eq 2 ]; then _told_rc=$first_rc; fi
  suite_ledger_append "${suite_key#"$tier_repo_root"/}" "$_told_rc" "$dur"
  _quar=0
  if [ "$rc" -ne 0 ] && [ "$cases" != none ] && _suite_quarantined "$suite_key"; then
    _quar=1
  fi
  _cap_alert=0
  if [ "$rc" -ne 0 ] && [ "$cases" != none ] && [ "$_quar" -eq 0 ] && [ "$_attempt" -eq 2 ] && [ "${run_spent:-0}" -eq 0 ]; then
    _trust=0
    ! _suite_trust_path "$suite_key" || _trust=1
    read -r _t2 _o2 <<< "$(_log_fail_rows "$log" "$_trust")"
    read -r _t1 _o1 <<< "$(_log_fail_rows "$first_log" "$_trust")"
    if [ "$_o2" -eq 0 ] && [ "$_o1" -eq 0 ] \
       && { [ "$_final_capped" -eq 1 ] || [ "$_t2" -gt 0 ]; } \
       && { [ "${first_capped:-0}" -eq 1 ] || [ "$_t1" -gt 0 ]; }; then
      _cap_alert=1
      case "$pr_cap_set" in
        *"
${suite_key#"$manifest_root"/}
"*)
          _cap_alert=0
          printf 'CAP-FAIL %s (ran %ss, cap %ss, rc=%s) — a pull-request run fails on a suite that its list names or its diff changes or impacts, when it hits its cap twice\n' \
            "$suite" "$dur" "$suite_timeout" "$rc"
          ;;
      esac
    fi
  fi
  [ "$_guard_wrote" -eq 0 ] || _quar=0 _cap_alert=0
  _mf_rc=$_told_rc
  [ "$_cap_alert" -eq 0 ] || _mf_rc=0
  manifest_add "ran $_mf_rc ${mf_rel:-}"

  { [ "$rc" -eq 0 ] || [ "$_quar" -eq 1 ] || [ "$_cap_alert" -eq 1 ]; } && [ -n "${FAIL_LOG_DIR:-}" ] && [ -n "$relpath" ] && rm -f "$FAIL_LOG_DIR/$(printf '%s' "$relpath" | sed 's/_/_u/g; s#/#_s#g').log"

  if [ "$_quar" -eq 1 ]; then
    quarantined=$((quarantined + 1))
    printf '[QUARANTINE] %s (rc=%s, %ss) — tier quarantine, not failing the run\n' "$suite" "$rc" "$dur"
    echo '----- last 40 lines -----'
    tail -n 40 "$log" | sed 's/^/    /'
    echo '--------------------------'
  elif [ "$_cap_alert" -eq 1 ]; then
    cap_alert=$((cap_alert + 1))
    if [ "$_final_capped" -eq 1 ]; then
      timed_out=$((timed_out - 1))
      _alert_kind="watchdog cap hit again on the retry"
    else
      _alert_kind="timed-out row (got rc 124) on the retry"
    fi
    _alert_line=$(printf 'CAP-ALERT %s (ran %ss, cap %ss, rc=%s) — %s, no FAIL row of its own; not failing the run' \
      "$suite" "$dur" "$suite_timeout" "$rc" "$_alert_kind")
    printf '%s\n' "$_alert_line"
    echo '----- last 40 lines -----'
    tail -n 40 "$log" | sed 's/^/    /'
    echo '--------------------------'
    if [ -n "${FAIL_LOG_DIR:-}" ]; then
      mkdir -p "$FAIL_LOG_DIR"
      printf '%s\n' "$_alert_line" >> "$FAIL_LOG_DIR/cap-alerts.txt"
      cp "$log" "$FAIL_LOG_DIR/$(printf '%s' "$relpath" | sed 's/_/_u/g; s#/#_s#g').cap-alert.log" 2>/dev/null
    fi
  elif [ "$rc" -eq 0 ] && [ "$_attempt" -eq 2 ]; then
    flake=$((flake + 1))
    flaked_suites="${flaked_suites}  ${suite} (first run rc=${first_rc}, passed on retry)
"
    failed_suites="${failed_suites}  ${suite} (FLAKE: first run rc=${first_rc}, passed on retry)
"
    printf '[FLAKE] %s (first run rc=%s, passed on retry, %ss)\n' "$suite" "$first_rc" "$dur"
    grep -E '^[[:space:]]*(not ok|FAIL|\[FAIL\])' "$first_log" 2>/dev/null | head -n 10 | sed 's/^[[:space:]]*/    first attempt: /'
    _flake_record "$relpath" "$first_rc" "$first_log"
    _flake_announce "$relpath" "$first_rc"
    if [ -n "${FAIL_LOG_DIR:-}" ]; then
      mkdir -p "$FAIL_LOG_DIR"
      cp "$first_log" "$FAIL_LOG_DIR/$(printf '%s' "$relpath" | sed 's/_/_u/g; s#/#_s#g').flake.log" 2>/dev/null
    fi
  elif [ "$rc" -eq 0 ]; then
    pass=$((pass + 1))
    printf '[PASS] %s (%ss)\n' "$suite" "$dur"
    if _log_has_skip_line "$log"; then
      skipped_ran=$((skipped_ran + 1))
      [ -z "${FAIL_LOG_DIR:-}" ] || { mkdir -p "$FAIL_LOG_DIR" && printf '%s\n' "$relpath" >> "$FAIL_LOG_DIR/skip-passes.txt"; }
    fi
  else
    fail=$((fail + 1))
    if [ "$capped" -eq 1 ]; then
      if grep -qE '^[[:space:]]*not ok([[:space:]]|$)' "$log" 2>/dev/null; then
        assertions_passing=0
      elif grep -qE '^[[:space:]]*ok([[:space:]]|$)' "$log" 2>/dev/null; then
        assertions_passing=1
      else
        assertions_passing=0
      fi
      if [ "$assertions_passing" -eq 1 ]; then
        read -r _ _fo <<< "$(_log_fail_rows "$log" 1)"
        [ "${_fo:-0}" -eq 0 ] || assertions_passing=0
      fi
      cap_note=""
      [ "$_attempt" -ne 2 ] || cap_note=" (ran is the sum of 2 attempts; the cap applies per attempt)"
      if [ "$assertions_passing" -eq 1 ]; then
        cap_exceeded_clean=$((cap_exceeded_clean + 1))
        failed_suites="${failed_suites}  ${suite} (CAP EXCEEDED after ${dur}s, cap ${suite_timeout}s — no exit status observed, assertions passing)
"
        printf '[CAP EXCEEDED] %s (ran %ss, cap %ss) — killed by the runner'"'"'s watchdog at the cap, no exit status observed, assertions passing%s\n' \
          "$suite" "$dur" "$suite_timeout" "$cap_note"
      else
        failed_suites="${failed_suites}  ${suite} (CAP EXCEEDED after ${dur}s, cap ${suite_timeout}s — no exit status observed)
"
        printf '[CAP EXCEEDED] %s (ran %ss, cap %ss) — killed by the runner'"'"'s watchdog at the cap, no exit status observed%s\n' \
          "$suite" "$dur" "$suite_timeout" "$cap_note"
      fi
      echo '----- last 100 lines (output at termination) -----'
    else
      [ "$rc" -eq 127 ] && rc127=$((rc127 + 1))
      failed_suites="${failed_suites}  ${suite} (rc=${rc})
"
      printf '[FAIL] %s (rc=%s, %ss)\n' "$suite" "$rc" "$dur"
      if _log_has_skip_line "$log" || { [ -n "$first_log" ] && _log_has_skip_line "$first_log"; }; then
        printf '[RED-SKIP] %s\n' "$suite"
      fi
      echo '----- last 100 lines -----'
    fi
    tail -n 100 "$log" | sed 's/^/    /'
    echo '--------------------------'
    if [ -n "${FAIL_LOG_DIR:-}" ]; then
      mkdir -p "$FAIL_LOG_DIR"
      safe_relpath=$(printf '%s' "$relpath" | sed 's/_/_u/g; s#/#_s#g')
      cp "$log" "$FAIL_LOG_DIR/$safe_relpath.log"
      [ "$_attempt" -eq 2 ] && [ -n "$first_log" ] && \
        cp "$first_log" "$FAIL_LOG_DIR/$safe_relpath.first.log" 2>/dev/null
    fi
  fi
  rm -f "$log"
  [ -z "$first_log" ] || rm -f "$first_log" "$first_log.rc" "$first_log.survivors"
  [ "$_told_rc" -eq 0 ] || [ "$_quar" -eq 1 ] || [ "$_cap_alert" -eq 1 ] || [ "$stop_on_fail" != 1 ] || stopped=1
}

# shellcheck disable=SC2317,SC2329  # invoked from the lane's TERM trap
_lane_worker_stop() {
  local _g _n=0 _alive
  for _g in ${watch_pid:-} ${suite_pid:-}; do kill -TERM -"$_g" 2>/dev/null; done
  while [ "$_n" -lt 30 ]; do
    _alive=0
    for _g in ${watch_pid:-} ${suite_pid:-}; do proc_tree_group_alive "$_g" && _alive=1; done
    [ "$_alive" -eq 1 ] || break
    sleep 0.1
    _n=$((_n + 1))
  done
  for _g in ${watch_pid:-} ${suite_pid:-}; do kill -KILL -"$_g" 2>/dev/null; done
  [ -z "${suite_tmp:-}" ] || rm -rf "$suite_tmp" 2>/dev/null
  [ -z "${log:-}" ] || rm -f "$log" "$log.rc"
  exec 9>&-
  [ -z "${survfile:-}" ] || rm -f "$survfile"
}
_lane_launch() {
  local _i="$1"
  lane_out[_i]=$(himmel_tmp_mkdir run) || { echo "run-shell-tests.sh: no run dir under the disk temp root for a parallel lane" >&2; _lanes_stop; exit 2; }
  ( suite_pid='' watch_pid='' suite_tmp='' log='' survfile=''
    trap '_lane_worker_stop; exit 143' TERM
    live_root="${lane_root[_i]}"
    _lane_live="${lane_out[_i]}/live"
    _w_t0=$timed_out
    _w_wt0=$witness_watched _w_wh0=$witness_hard _w_ww0=$witness_warn
    _suite_attempts
    { for _v in rc capped _attempt first_rc first_capped first_log log start suite_end suite_timeout \
                suite relpath suite_key mf_rel run_spent; do
        printf '%s=%q\n' "$_v" "${!_v:-}"
      done
      printf '_w_timed_out=%s\n' "$((timed_out - _w_t0))"
      printf '_w_witness_watched=%s\n_w_witness_hard=%s\n_w_witness_warn=%s\n' \
        "$((witness_watched - _w_wt0))" "$((witness_hard - _w_wh0))" "$((witness_warn - _w_ww0))"
      printf '_res_complete=1\n'
    } > "${lane_out[_i]}/res" ) > "${lane_out[_i]}/out" 2> "${lane_out[_i]}/err" &
  lane_pid[_i]=$!
}
_lane_recover_live() {
  local _f="" _k _grc _entries _nl=$'\n'
  _entries=$(env -u CLICOLOR -u CLICOLOR_FORCE -u LS_COLORS QUOTING_STYLE=literal LC_ALL=C ls -1A -- "$1" 2>/dev/null) || return 0 # swallow-ok: an unreadable lane directory fails closed, nothing is recovered
  for _k in 2.3 2.2 2.1 1.3 1.2 1.1; do
    case "$_nl$_entries$_nl" in
      *"${_nl}live.${_k}${_nl}"*) ;;
      *) continue ;;
    esac
    case "$_k" in *.3) return 0 ;; esac
    _grc=0
    grep -qxF '_live_complete=1' "$1/live.$_k" 2>/dev/null || _grc=$?
    [ "$_grc" -ne 0 ] || { _f="$1/live.$_k"; break; }
    [ "$_grc" -eq 1 ] || return 0
  done
  [ -n "$_f" ] || return 0
  # shellcheck disable=SC1090  # written by _suite_attempts above
  ( suite_pid='' watch_pid='' suite_tmp='' log='' survfile=''; . "$_f"; _lane_worker_stop )
}
_lane_reap() {
  local _i="$1" _res="${lane_out[$1]}/res"
  local _s="$suite" _r="$relpath" _k="$suite_key" _m="${mf_rel:-}"
  wait "${lane_pid[_i]}" 2>/dev/null
  lane_pid[_i]=""
  cat "${lane_out[_i]}/out"
  cat "${lane_out[_i]}/err" >&2
  if ! grep -qxF '_res_complete=1' "$_res" 2>/dev/null; then
    _lane_recover_live "${lane_out[_i]}"
    rm -rf "${lane_out[_i]}"
    lane_out[_i]=""
    echo "run-shell-tests.sh: a parallel suite worker ended without a result — refusing to run more suites" >&2
    _lanes_stop
    exit 2
  fi
  _w_timed_out=0 _w_witness_watched=0 _w_witness_hard=0 _w_witness_warn=0
  # shellcheck disable=SC1090  # written by _lane_launch above
  . "$_res"
  lane_suite[_i]=""
  witness_watched=$((witness_watched + _w_witness_watched))
  witness_hard=$((witness_hard + _w_witness_hard))
  witness_warn=$((witness_warn + _w_witness_warn))
  if [ "$_guard_on" -eq 1 ] && [ "$_guard_pending" -eq 0 ]; then
    _guard check >/dev/null
    case $? in 0) ;; 1) _guard_pending=1 ;; *) _guard_pending=1 _guard_mute=1 ;; esac
  fi
  if [ "$_guard_pending" -eq 1 ]; then
    _guard_hold
  else
    timed_out=$((timed_out + _w_timed_out))
    _guard_wrote=0
    _suite_account
  fi
  rm -rf "${lane_out[_i]}"
  lane_out[_i]=""
  suite="$_s" relpath="$_r" suite_key="$_k" mf_rel="$_m"
}
_lane_wait_n=0
if [ "${BASH_VERSINFO[0]}" -gt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -ge 3 ]; }; then
  _lane_wait_n=1
fi
[ "${SUITE_LANE_WAIT:-}" != poll ] || _lane_wait_n=0
_lane_running() {
  if [ "$_lane_wait_n" -eq 1 ]; then
    case " $(jobs -rp | tr '\n' ' ')" in *" $1 "*) return 0 ;; esac
    return 1
  fi
  kill -0 "$1" 2>/dev/null
}
_lane_wait_any() {
  if [ "$_lane_wait_n" -eq 1 ]; then
    wait -n 2>/dev/null
    [ "$?" -ne 127 ] || sleep 0.2
  else
    sleep 0.2
  fi
}
_lane_free() {
  local _i
  while :; do
    for (( _i = 0; _i < suite_jobs; _i++ )); do
      [ -n "${lane_pid[_i]:-}" ] || continue
      _lane_running "${lane_pid[_i]}" || _lane_reap "$_i"
    done
    for (( _i = 0; _i < suite_jobs; _i++ )); do
      if [ -z "${lane_pid[_i]:-}" ]; then lane_free=$_i; return 0; fi
    done
    _lane_wait_any
  done
}
_lanes_drain() {
  local _i _open=1
  while [ "$_open" -eq 1 ]; do
    _open=0
    for (( _i = 0; _i < suite_jobs; _i++ )); do
      [ -n "${lane_pid[_i]:-}" ] || continue
      if _lane_running "${lane_pid[_i]}"; then _open=1; else _lane_reap "$_i"; fi
    done
    [ "$_open" -eq 0 ] || _lane_wait_any
  done
}
_failed_report() {
  printf 'Failed suites:\n%s' "$failed_suites"
  [ "${GITHUB_ACTIONS:-}" != true ] || printf '::error title=Failed suites::%s\n' "$(printf '%s' "$failed_suites" | sed -e 's/^  //' -e 's/%/%25/g' | paste -sd';' -)"
}
_stopped_report() {
  local _i _s _none=1
  suites_open=0
  echo '== Stopped before every suite ended =='
  for _i in "${!lane_suite[@]}"; do
    [ -z "${lane_suite[_i]}" ] || printf '[STILL-RUNNING] %s (%ss)\n' "${lane_suite[_i]}" "$((SECONDS - lane_start[_i]))"
  done
  while IFS= read -r _s; do
    [ -n "$_s" ] || continue
    case "$started_nl" in *"${_shard_nl}${_s}${_shard_nl}"*) continue ;; esac
    _none=0
    printf '[NEVER-RAN] %s\n' "$_s"
  done <<< "$picked_nl"
  [ "$_none" -eq 0 ] || echo 'every suite had started'
  [ -z "$failed_suites" ] || _failed_report
}
_lanes_stop() {
  local _i
  for (( _i = 0; _i < suite_jobs; _i++ )); do
    [ -z "${lane_pid[_i]:-}" ] || kill -TERM "${lane_pid[_i]}" 2>/dev/null
  done
  for (( _i = 0; _i < suite_jobs; _i++ )); do
    if [ -n "${lane_pid[_i]:-}" ]; then
      wait "${lane_pid[_i]}" 2>/dev/null
      lane_pid[_i]=""
    fi
    if [ -n "${lane_out[_i]:-}" ]; then
      grep -qxF '_res_complete=1' "${lane_out[_i]}/res" 2>/dev/null || _lane_recover_live "${lane_out[_i]}"
      rm -rf "${lane_out[_i]}"
      lane_out[_i]=""
    fi
  done
}

picked_nl="" started_nl="$_shard_nl" lane_suite=("") lane_start=(0)
if [ "$list_only" -eq 0 ]; then
  slot_suite_count=0
  slot_run_index=0
  while IFS= read -r slot_suite <&4; do
    [ -n "$slot_suite" ] || continue
    slot_rel="${slot_suite#"${scan}"/}"
    if suite_filter_reason "$slot_rel" "${scan_resolved}/${slot_rel}"; then
      continue
    fi
    if [ "$shard_total" -gt 0 ]; then
      if [ "$shard_binpack" -eq 1 ]; then
        case "$shard_assignment" in
          *"${_shard_nl}${slot_suite}${_shard_nl}"*) slot_mine=1 ;;
          *)                                         slot_mine=0 ;;
        esac
      else
        slot_mine=$((slot_run_index % shard_total == shard_offset))
      fi
    else
      slot_mine=1
    fi
    slot_run_index=$((slot_run_index + 1))
    [ "$slot_mine" -eq 1 ] || continue
    slot_suite_count=$((slot_suite_count + 1))
    picked_nl="${picked_nl}${slot_suite}${_shard_nl}"
  done 4< "$suites_file"
  suite_lock_base="$SUITE_LOCK_DIR"
  if [ "$suite_slots" -gt 1 ] && [ "$slot_suite_count" -le 5 ]; then
    SUITE_LOCK_DIR="$SUITE_LOCK_DIR.fast"
    suite_slots=1
  fi
  _lock_from=$SECONDS
  suite_lock_acquire_waiting
  lock_rc=$?
  [ "$lock_rc" -eq 0 ] || exit "$lock_rc"
  run_start=$((run_start + SECONDS - _lock_from))
  scan_root_abort_if_vanished
  if [ "$sandbox_active" -eq 1 ]; then
    printf 'sandbox: bwrap (per suite; --classify lists the direct-host ones)\n'
  fi
  # shellcheck source=../lib/suite-semaphore.sh
  # shellcheck disable=SC1091
  . "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
  sem_rc=0
  sem_rank=5
  [ "${SUITE_FINAL_CHECK:-}" != 1 ] || sem_rank=4
  unset SUITE_FINAL_CHECK
  export HIMMEL_SUITE_SLOT_DETAIL="worker=${HIMMEL_BUS_NAME:-${REPO_ROOT##*/}} range=${impacted_range:-all} suites=$slot_suite_count"
  sem_hint="bash scripts/ci/run-shell-tests.sh <same arguments>"
  if [ "$SUITE_LOCK_WAIT" -gt 0 ]; then
    suite_sem_acquire_ranked run-shell-tests "$sem_hint" "$sem_rank" || sem_rc=$?
  else
    suite_sem_acquire run-shell-tests "$sem_hint" || sem_rc=$?
  fi
  unset HIMMEL_SUITE_SLOT_DETAIL
  [ "$sem_rc" -eq 0 ] || exit "$sem_rc"
  scan_root_abort_if_vanished
fi

if [ -n "$checkout_guard" ] && [ "$list_only" -eq 0 ]; then
  _guard_rc=2
  if _guard_text=$(cat -- "$checkout_guard") && [ -n "$_guard_text" ] &&
    _guard_root=$(git -C "$scan_resolved" rev-parse --show-toplevel) && _guard_head=$(git -C "$scan_resolved" rev-parse HEAD); then
    _guard_rc=0
    _guard check >/dev/null || _guard_rc=$?
  fi
  case "$_guard_rc" in
    0) _guard_on=1 ;;
    1) echo "[CHECKOUT] the checkout was not clean at the start, so no suite's write is put back" ;;
    *) echo "run-shell-tests.sh: the checkout guard gave no answer — refusing to run suites" >&2; exit 2 ;;
  esac
fi

n_bwrap=0 n_direct=0
[ "$list_only" -eq 1 ] || suites_open=1
while IFS= read -r suite <&3; do
  [ -n "$suite" ] || continue

  relpath="${suite#"${scan}"/}"
  suite_key="${scan_resolved}/${relpath}"
  if [ -n "$manifest_path" ]; then
    mf_rel="${suite_key#"$manifest_root"/}"
    _mf_seen="${_mf_seen}${mf_rel}
"
  fi

  if suite_filter_reason "$relpath" "$suite_key"; then
    skip=$((skip + 1))
    printf '[SKIP] %s — %s\n' "$suite" "$_filter_reason"
    manifest_add "skip ${mf_rel:-}"
    continue
  fi

  if [ "$shard_total" -gt 0 ]; then
    if [ "$shard_binpack" -eq 1 ]; then
      case "$shard_assignment" in
        *"${_shard_nl}${suite}${_shard_nl}"*) _shard_mine=1 ;;
        *)                                    _shard_mine=0 ;;
      esac
    else
      _shard_mine=$(( run_index % shard_total == shard_offset ))
    fi
    run_index=$((run_index + 1))
    [ "$_shard_mine" -eq 1 ] || continue
    shard_assigned=$((shard_assigned + 1))
  fi

  if [ "$list_only" -eq 1 ]; then
    if [ "$classify" -eq 0 ]; then
      printf '[RUN ] %s\n' "$suite"
    elif [ "$sandbox_active" -eq 0 ]; then
      n_direct=$((n_direct + 1))
      printf '[DIRECT] %s — sandbox off: %s\n' "$suite" "$sandbox_why"
    elif _direct_why=$(_sb_direct_reason "$suite_key"); then
      n_direct=$((n_direct + 1))
      printf '[DIRECT] %s — %s\n' "$suite" "$_direct_why"
    else
      n_bwrap=$((n_bwrap + 1))
      printf '[BWRAP ] %s\n' "$suite"
    fi
    continue
  fi

  suite_alone=0
  if [ "$_deny_unknown" -eq 1 ] || _suite_parallel_denied "$suite_key"; then
    suite_alone=1
  fi
  if [ "$suite_jobs" -gt 1 ]; then
    if [ "$suite_alone" -eq 1 ]; then _lanes_drain; else _lane_free; fi
    _guard_settle
  fi

  if [ "$stopped" -eq 1 ]; then
    stopped_suites="${stopped_suites}  ${suite}
"
    manifest_add "unrun ${mf_rel:-}"
    continue
  fi

  if [ "$budget_expired" -eq 1 ] || \
     [ $(( SECONDS - run_start )) -ge "$SUITE_RUN_BUDGET" ]; then
    if [ "$budget_expired" -eq 0 ]; then
      budget_expired=1
      rotate_next="$relpath"
    fi
    unrun_suites="${unrun_suites}  ${suite}
"
    manifest_add "unrun ${mf_rel:-}"
    continue
  fi

  if [ "$suite_alone" -eq 1 ] && [ "$_host_lock_nested" -eq 1 ]; then
    printf '[FAIL] %s — run-alone suite nested under a shared host lock\n' "$suite"
    exit 2
  fi

  started_nl="${started_nl}${suite}${_shard_nl}"
  if [ "$suite_jobs" -le 1 ] || [ "$suite_alone" -eq 1 ]; then
    lane_suite[0]="$suite" lane_start[0]=$SECONDS
    _suite_attempts
    lane_suite[0]=""
    _suite_account
  else
    lane_suite[lane_free]="$suite" lane_start[lane_free]=$SECONDS
    _lane_launch "$lane_free"
  fi
done 3< "$suites_file"
if [ "$suite_jobs" -gt 1 ]; then
  _lanes_drain
  _guard_settle
fi
suites_open=0

if [ "$list_only" -eq 0 ] && [ "$sentinel_owner" -eq 1 ] && [ "$budget_expired" -eq 0 ] && [ -z "$stopped_suites" ]; then
  mkdir -p "$FAIL_LOG_DIR" && : > "$FAIL_LOG_DIR/.run-complete"
fi

if [ -n "$manifest_path" ] && [ -n "$_sel_list" ]; then
  while IFS= read -r _mf_p; do
    case "$_mf_seen" in
      "${_mf_p}${_shard_nl}"*|*"${_shard_nl}${_mf_p}${_shard_nl}"*) ;;
      *) manifest_add "notfound $_mf_p" ;;
    esac
  done <<EOF
$_sel_list
EOF
fi

[ "$list_only" -eq 1 ] || scan_root_abort_if_vanished

echo
echo '== Summary =='
_witness_summary
if [ "$list_only" -eq 1 ]; then
  [ "$classify" -eq 0 ] || printf ' bwrap: %s\n direct: %s\n' "$n_bwrap" "$n_direct"
  echo "(--list: nothing executed)"
  exit 0
fi
printf ' PASS: %s\n SKIP: %s\n FAIL: %s\n' "$pass" "$skip" "$fail"
printf ' skipped=%s (suites counted in PASS that printed a SKIP line)\n' "$skipped_ran"
if [ "$flake" -gt 0 ]; then
  printf ' FLAKE: %s (failed once, passed on the single retry; red unless quarantined)\n' "$flake"
  printf 'Flaked suites (ledger: %s):\n%s' "${SUITE_FLAKE_LEDGER:-none}" "$flaked_suites"
fi
if [ "$quarantined" -gt 0 ]; then
  printf ' QUARANTINE: %s (failed, tier quarantine; not counted in FAIL)\n' "$quarantined"
fi
if [ "$cap_alert" -gt 0 ]; then
  printf ' CAP-ALERT: %s (time cap hit on both attempts, no FAIL row of its own; not counted in FAIL)\n' "$cap_alert"
fi
if [ "$timed_out" -gt 0 ]; then
  printf ' TIMED OUT: %s (counted in FAIL)\n' "$timed_out"
fi
if [ "$cap_exceeded_clean" -gt 0 ]; then
  printf ' CAP EXCEEDED (assertions passing): %s\n' "$cap_exceeded_clean"
fi
if [ -n "$stopped_suites" ]; then
  printf 'STOPPED: SUITE_STOP_ON_FAIL=1 — a suite failed, so these suites never ran:\n%s' "$stopped_suites" >&2
fi
if [ "$budget_expired" -eq 1 ]; then
  printf 'ERROR: run budget of %ss expired — these suites never ran:\n%s' \
    "$SUITE_RUN_BUDGET" "$unrun_suites" >&2
  if [ "$fail" -eq 0 ]; then
    ran_out='ran out of time: no suite failed; the suites named above did not run'
  else
    ran_out="ran out of time, and $fail suite(s) failed"
  fi
  printf '%s\n' "$ran_out" >&2
  [ "${GITHUB_ACTIONS:-}" != true ] || printf '::error title=Shard ran out of time::%s\n' "$ran_out"
fi

SUITE_RC127_FLOOR=10
if [ "$rc127" -ge "$SUITE_RC127_FLOOR" ] && [ $((rc127 * 100)) -ge $((ran * 90)) ]; then
  printf 'CONTAMINATED: %s of the %s suites that ran exited rc=127 (command or path not found).\n' "$rc127" "$ran" >&2
  printf '  A run this uniformly rc=127 measured its own environment, not the tests — nearly nothing here could be executed at all.\n' >&2
  printf '  Refusing to report this as a result or post an after-report. Re-run from a checkout you have verified is intact.\n' >&2
  exit 4
fi

if [ -n "$report_pr" ]; then
  summary_block=$(printf '== Summary ==\n head: %s\n %s\n scope: %s\n PASS: %s\n SKIP: %s\n FAIL: %s\n skipped=%s (suites counted in PASS that printed a SKIP line)' "$REPORT_HEAD" "$scanning_line" "$scan" "$pass" "$skip" "$fail" "$skipped_ran")
  if [ "$flake" -gt 0 ]; then
    summary_block="${summary_block}
$(printf ' FLAKE: %s (failed once, passed on the single retry; red unless quarantined)' "$flake")"
  fi
  if [ "$timed_out" -gt 0 ]; then
    summary_block="${summary_block}
$(printf ' TIMED OUT: %s (counted in FAIL)' "$timed_out")"
  fi
  if [ "$cap_exceeded_clean" -gt 0 ]; then
    summary_block="${summary_block}
$(printf ' CAP EXCEEDED (assertions passing): %s' "$cap_exceeded_clean")"
  fi
  if [ "$budget_expired" -eq 1 ]; then
    summary_block="${summary_block}
$(printf ' TRUNCATED: yes (run budget expired — not every suite ran)')"
  fi
  if [ -n "$changed_since" ]; then
    summary_block="${summary_block}
$(printf ' CHANGED-SINCE: %s (suites were conditionally filtered — not full scope coverage)' "$changed_since")"
  fi
  if command -v "${GH_CMD:-gh}" >/dev/null 2>&1; then
    _gh_report_cmd=("${GH_CMD:-gh}" pr comment "$report_pr" --body "$summary_block")
    if command -v timeout >/dev/null 2>&1; then
      _gh_report_cmd=(timeout "${GH_TIMEOUT_SECS:-30}" "${_gh_report_cmd[@]}")
    fi
    if _gh_report_out=$("${_gh_report_cmd[@]}" 2>/dev/null); then
      if [ -n "$_gh_report_out" ] && [ -r "$REPO_ROOT/scripts/lib/pr-poll-own-comment.sh" ]; then
        bash "$REPO_ROOT/scripts/lib/pr-poll-own-comment.sh" record "$_gh_report_out" run-shell-tests "$report_pr" >/dev/null || true
      fi
      echo "NOTE: after-report posted to PR #$report_pr"
    else
      echo "WARN: could not post the after-report to PR #$report_pr (gh pr comment failed) — the SUMMARY above is still the record." >&2
    fi
  else
    echo "WARN: --pr/SUITE_REPORT_PR given but 'gh' is not on PATH — could not post the after-report to PR #$report_pr." >&2
  fi
fi

if [ "$SUITE_ROTATE" != "0" ]; then
  if [ "$plan_narrowed" -eq 1 ]; then
    printf 'NOTE: rotation — left untouched: this run'"'"'s plan was narrowed (%s), so it has no authority over the full-plan cursor.\n' \
      "$plan_narrowed_why" >&2
  elif [ "$budget_expired" -eq 1 ] && [ -n "$rotate_next" ]; then
    if [ -z "$SUITE_ROTATE_STATE" ]; then
      printf 'NOTE: rotation — disabled (no HOME is set and no SUITE_ROTATE_STATE override was given); this truncated run leaves no resume point, so the next run starts from the top again.\n' >&2
    elif [ -L "$SUITE_ROTATE_STATE" ]; then
      printf 'WARN: %s is a symlink — refusing to write the rotation cursor there.\n' "$SUITE_ROTATE_STATE" >&2
      printf '  What would be checked and what would be written are different files; this truncated run leaves no resume point. Fix or remove the symlink.\n' >&2
    else
      mkdir -p "$(dirname "$SUITE_ROTATE_STATE")" 2>/dev/null
      if printf '%s\n' "$rotate_next" > "$SUITE_ROTATE_STATE" 2>/dev/null; then
        printf 'NOTE: rotation — the next run over "%s" resumes at %s (cursor: %s).\n' \
          "$scan" "$rotate_next" "$SUITE_ROTATE_STATE" >&2
      else
        printf 'WARN: rotation — could not write the cursor to %s, so the next run starts from the top and re-runs this same front section.\n' \
          "$SUITE_ROTATE_STATE" >&2
      fi
    fi
  elif [ "$budget_expired" -eq 0 ] && [ -z "$stopped_suites" ] && [ "$ran" -gt 0 ] && [ -n "$SUITE_ROTATE_STATE" ]; then
    if [ -L "$SUITE_ROTATE_STATE" ]; then
      printf 'WARN: %s is a symlink — refusing to touch it while clearing the rotation cursor.\n' "$SUITE_ROTATE_STATE" >&2
      printf '  What would be checked and what would be deleted are different files; leaving it in place. Fix or remove the symlink.\n' >&2
    else
      if [ -n "$rotate_start" ]; then
        printf 'NOTE: rotation — this run started at %s and reached the end, closing the ring; clearing the cursor.\n' \
          "$rotate_start" >&2
      fi
      rm -f "$SUITE_ROTATE_STATE" 2>/dev/null
    fi
  fi
fi

if [ "$fail" -gt 0 ] || [ "$flake" -gt 0 ]; then
  _failed_report
  printf 'Disposition order for a red suite:\n'
  printf '  1. CAP EXCEEDED  -> the runner'"'"'s watchdog killed it; re-run that suite alone\n'
  printf '                      (or raise its entry in _suite_timeout_for) before reading it as a bug.\n'
  printf '  2. fails on main too -> pre-existing; not your diff.\n'
  printf '  3. passes on main    -> re-run it ALONE before blaming your diff.\n'
  printf '  4. FLAKE -> it passes only sometimes: repair the test or what it tests; starting the run again repairs nothing.\n'
  exit 1
fi
if [ "$budget_expired" -eq 1 ]; then
  exit 1
fi
if [ "$ran" -eq 0 ]; then
  if [ "$docs_only_skip_active" -eq 1 ]; then
    echo "OK: docs-only diff — 0 shell suites needed ($skip skipped)"
    exit 0
  fi
  if [ "$impacted_active" -eq 1 ] && [ -n "$manifest_hdr" ] && [ "$shard_assigned" -eq 0 ]; then
    echo "OK: ${impacted_range}: 0 selected suites eligible on this shard ($skip skipped)"
    exit 0
  fi
  if [ "$shard_total" -gt 0 ] && [ "$shard_assigned" -eq 0 ] && [ "$run_index" -gt 0 ]; then
    echo "OK: shard $shard_spec: 0 suites in this shard (run list held $run_index suite(s) across $shard_total shard(s))"
    exit 0
  fi
  if [ "$shard_total" -gt 0 ]; then
    printf 'ERROR: shard %s ran 0 suites under scan root "%s" — refusing to report green. The run list held %s suite(s) across %s shard(s), so every suite it was assigned was skipped — a misconfiguration, not a pass.\n' \
      "$shard_spec" "$scan" "$run_index" "$shard_total" >&2
    exit 1
  fi
  printf 'ERROR: no suites ran under scan root "%s" (all discovered suites were skipped) — refusing to report green.\n' "$scan" >&2
  exit 1
fi
echo "OK: all $ran run suites passed ($skip skipped) skipped=$skipped_ran"
exit 0
