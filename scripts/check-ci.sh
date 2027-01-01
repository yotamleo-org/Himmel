#!/usr/bin/env bash
# shellcheck disable=SC2031  # pre-commit lints this with gh-quota.sh and gh-graphql-budget.sh in one run, and charges their subshell assignments (repo) to the uses here; each file alone is clean
# check-ci.sh — token-free PR merge-gate watcher.
#
# Friction this prevents: merge-on-green sessions burn tokens re-running
# `gh pr checks` in an agent poll loop. This wraps the whole wait in ONE
# process — all polling happens inside `gh pr checks --watch --fail-fast` —
# so a session launches it once (background Bash) and reads a single exit
# code when it finishes. Exit 0 means BOTH gates passed: every check green
# AND zero unresolved PR review threads (a CR comment left unresolved is a
# merge blocker, same as a red check).
#
# Usage: check-ci.sh [<pr-number|branch|url>] [--grace <sec>] [--settle <sec>] [--threads-only]
#   selector        optional; defaults to the PR for the current branch
#   --threads-only  skip the checks watch entirely and run just the
#                   review-thread gate (used by /pr-check step 4.8 so both
#                   enforcement points share ONE implementation)
#   --grace <sec>   how long to wait for checks to REGISTER before giving up
#                   (default 180). Right after `git push` / `gh pr create`,
#                   `gh pr checks` errors with "no checks reported" until the
#                   CI provider picks up the commit — that window is not a
#                   failure, so we retry through it.
#   --settle <sec>  after the first green verdict, wait this long and watch
#                   once more (default 5; 0 disables). Guards a
#                   race: check runs register at different times, so the first
#                   watch can go green before a slower workflow has created
#                   its check run at all. One settle round bounds that window;
#                   a workflow that registers even later is out of scope.
#   --max-wait <sec> bound on the WHOLE run's waiting: one deadline
#                   from script start covers the watch rounds, the
#                   extension and the settle wait, so total wall time is N plus
#                   the fixed --grace-bounded probes, never a multiple of N. A
#                   round that may still be extended takes half of what is left;
#                   the extension and the post-settle round get the leftover.
#                   A deadline hit with checks still pending and nothing failed
#                   is exit 2 with a `DEADLINE-PENDING` verdict line (not an
#                   error: re-invoke; exit 7 instead under
#                   CHECK_CI_DISTINCT_DEADLINE=1). A value below
#                   --settle is a usage error (exit 64): the settle
#                   wait alone would outlast it. Before N was a per-round cap
#                   (default 900,
#                   The measured slowest shell-unit shard runs
#                   12m16s-12m45s; 0 = unbounded, today's behaviour). CodeRabbit
#                   leaves its rollup row "pending"/"Review queued" long after
#                   every other check — and, when armed, its own gate status —
#                   is decidable, so the watch keeps polling well past a 10-
#                   minute foreground tool timeout even though the verdict is
#                   already known. The watch is supervised in the background
#                   and stopped early the moment the verdict is decidable
#                   (see watch_decidable), or at this cap, whichever comes
#                   first; either way the verdict is then derived structurally
#                   instead of waited out.
#
# API cost: every checks read goes through a shared per-PR cache
# (scripts/lib/gh-ci-cache.sh) — N concurrent waiters on one PR cost ONE fetch
# per TTL — and the watch is scripts/lib/check-ci-watch.sh (adaptive interval)
# instead of gh's own --watch. REST check-runs/status reads use cached ETags;
# core/GraphQL budgets rotate with at most one fallback per snapshot. Both low
# use the existing reset wait bounded by --max-wait. Knobs (env):
#   CHECK_CI_CACHE=0            legacy path: gh's own --watch, no cache
#   CHECK_CI_CACHE_DIR          default $HOME/.himmel/state/ci-cache
#   CHECK_CI_CACHE_TTL          poll-read TTL, default 120
#   CHECK_CI_DECIDE_TTL         terminal/decide-read TTL, default 5
#   CHECK_CI_WATCH_INTERVAL     adaptive-interval floor, default 30
#   CHECK_CI_WATCH_INTERVAL_MAX adaptive-interval ceiling, default 120
#   CHECK_CI_API_FLOOR          rotate under this many calls left; both low wait,
#                               default 300 (0 = no preemptive budget read)
# Details + adopter notes: docs/configuration.md.
#
# The green verdict is bound to the PR head SHA: headRefOid is captured before
# the first watch and re-read before exit 0 — a concurrent push (another live
# session, automation) during the run means the certified commit is not the
# mergeable one, so the script fails closed with exit 2 (re-run).
#
# CodeRabbit is best effort. Its commit STATUS (cr_signal_gate)
# is read and printed, but pending/failure/error/absent/skipped/rate-limited/unrecognized
# states are advisory ONLY — never a block, never a wait. A green verdict
# requires every blocking thread resolved (CodeRabbit threads also block by
# default, independently of status availability) and zero
# undispositioned outside-diff-range CodeRabbit body findings (see cr_body_gate / _cr_outside_gate, in
# scripts/lib/coderabbit-body-findings.sh). Runs on BOTH the full path and
# --threads-only (the latter binds its own head to do so).
#
# CodeRabbit's status is read only when AVAILABILITY-GATED armed:
# it arms only on a repo that declares CodeRabbit (scripts/lib/coderabbit-available.sh).
# On a repo without it, cr_signal_gate is a silent no-op — an adopter without
# CodeRabbit must not notice a CodeRabbit gate exists.
#
# Exit codes:
#   0 — all checks green AND all review threads resolved AND no outside-diff-
#       range body finding left undispositioned (an exact-head ledger
#       deferred/disproved disposition counts; see exit 3).
#       CodeRabbit's own status, when armed, is printed as an advisory NOTE on
#       any state other than success — it never changes this exit code
#   1 — at least one check failed (--fail-fast: returns on the first red)
#   64 — usage error (sysexits EX_USAGE): an unknown flag, a flag
#       missing its value, a non-numeric --grace/--settle/--max-wait, or more
#       than one PR selector. NO gate ran, so it is deliberately not 2 — a caller
#       reading only `$?` cannot mistake a mistyped command line (e.g.
#       `--pr 1003`; the PR number is POSITIONAL) for a verdict. --help is not a
#       usage error: it exits 0.
#   2 — cannot evaluate: no PR found / no checks registered
#       within --grace / gh error on the probe or the watch / thread-state
#       query failed or returned a malformed page / PR head moved during the run
#       / the review-body-findings reader could not evaluate (infra failure
#       or an anti-drift canary — both fail closed here, see coderabbit-body-findings.sh;
#       a drifted body at a PRIOR head passes only on the chief's signed
#       cr-disposition.sh drift record at this exact head)
#       (CodeRabbit's own commit status never lands here: unreadable, paged,
#       absent and every other non-success state are advisory)
#   3 — checks green but the review state blocks the merge: unresolved review
#       threads remain, a review requests changes, or CodeRabbit's review body
#       reports an outside-diff-range finding with no exact-head ledger
#       disposition — address, resolve, or record the disposition
#       recipe the message prints (deferred needs a tracked ticket AND a reason,
#       disproved needs a reason; a disposition never carries to a new head),
#       then re-run
#   4 — retired — no longer emitted. 9 — (armed only) every thread is resolved but a resolved CodeRabbit thread has an unanswered follow-up or no non-bot reply in its last five comments: the message names path:line and thread id; answer it with plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --reason and re-run (an unreadable read is exit 2).
#   7 — only under CHECK_CI_DISTINCT_DEADLINE=1: the
#       DEADLINE-PENDING verdict that is otherwise exit 2 — nothing failed, checks
#       still pending at the --max-wait deadline. Never a red (that stays 1).
#   5 — GitHub will BLOCK this merge and waiting cannot fix it: a
#       check the base branch REQUIRES (rulesets via rules/branches, unioned
#       with classic protection contexts) never reported within --grace, or the
#       required set itself could not be read ("required-set unreadable" — read
#       failure fails CLOSED, never as an empty set; a transient one: rate limit/5xx/network, retried within --grace, no DM). A required entry carrying a
#       producer id (ruleset integration_id / classic app_id) is met
#       only by a check run from THAT app — a same-named check from another app
#       reads as never reported — and an unreadable check-runs read ("producers
#       unreadable") fails closed too; an entry with no id stays a name match. A
#       pinned check the app publishes as a commit STATUS reads as never
#       reported too (a status carries no app id to verify); the
#       refusal names that "status-only producer" cause. A
#       required check that is FAILED exits 1, as any red does. Each of these prints one MERGE-BLOCKED
#       line naming the rule and sends ONE operator DM per (repo, PR, head),
#       except a worker's own pre-GO red
#       (scripts/lib/merge-block-alert.sh); a delivery failure never changes the
#       exit code. Sits ABOVE 3 in severity: 3 is "fix the review state and
#       re-run", 5 is "a rule GitHub enforces blocks this until it changes".
#   6 — every gate above passed but GitHub's own mergeStateStatus refuses the
#       merge: BLOCKED, BEHIND, DIRTY or DRAFT at the watched head,
#       still so after polling through --grace. GitHub's answer IS the verdict —
#       check-ci does not model GitHub's merge rule from check-run data (three
#       models of it were each wrong on #1115). The message prints the state and
#       every non-passing check run on the head, as diagnosis only. CLEAN,
#       HAS_HOOKS and UNSTABLE (mergeable with a non-passing non-required
#       status, e.g. an advisory CodeRabbit one) pass; UNKNOWN (not yet
#       computed), an unreadable read, an unrecognized state, or a state for
#       another head is exit 2. Full path only: --threads-only never reads it.
#
# Env:
#   CHECK_CI_POLL_INTERVAL — seconds between grace-window probes (default 10;
#                            tests set 0; non-numeric falls back to default)
#   CHECK_CI_SETTLE        — default for --settle (flag wins)
#   CHECK_CI_SLEEP_CMD     — the command every wall-clock wait in this script
#                            goes through (default `sleep`); hermetic suites set
#                            it to `:` so a simulated poll costs no real seconds
#   CHECK_CI_MAX_WAIT      — default for --max-wait (flag wins; default 900, 0 =
#                            unbounded)
#   CHECK_CI_DISTINCT_DEADLINE=1 — a DEADLINE-PENDING verdict exits 7 instead of
#                            2, so a caller that re-runs on it
#                            (merge-on-green) never re-runs on any other exit 2
#   CHECK_CI_WATCH_INTERVAL — seconds between `gh pr checks --watch` polls
#                            (default 30; gh's own default is 10).
#   CHECK_CI_PROBE_INTERVAL — seconds between watch_decidable probes (default 60;
#                            the first probe is immediate). Each probe is 4
#                            GraphQL calls; at 10 s it was ~80% of a watcher's
#                            ~30 calls/min. Tests export 1.
#   GH_BUDGET_FLOOR / GH_BUDGET_JITTER_MAX / GH_BUDGET_PREFLIGHT — the shared
#                            GraphQL-budget preflight, see lib/gh-graphql-budget.sh
#   CR_PROFILE=none        — this repo has no CodeRabbit: skip the CodeRabbit
#                            status read entirely. Still honored, but no
#                            longer something an adopter must discover — see
#                            the availability gate below.
#   CR_APP=1|0             — force the CodeRabbit status read on/off, overriding
#                            the probe (see scripts/lib/coderabbit-available.sh)
#   CR_BOT_USER_ID         — creator.id to trust as CodeRabbit (see coderabbit-signal.sh
#                            and coderabbit-body-findings.sh; REST identity)
#
# The zombie-check-run override is GONE: it keyed off a CodeRabbit
# CHECK-RUN, which CodeRabbit never posts (it posts a commit STATUS), so it had
# never once fired. Reading the status directly makes it moot.
#
# Un-maskable verdict: every exit path additionally prints
# "check-ci: verdict exit=N" to STDOUT via an EXIT trap installed before arg
# parsing, so usage errors (exit 64) carry it too; only --help,
# which is not a gate result, stays clean. A caller that pipes the run
# (`check-ci.sh | tail`) gets the PIPE's exit code, not this script's — the
# verdict line keeps the real status readable in any captured output.
#
# A red (1), refused (5) or deadline (2, or 7) exit also prints "review threads at
# exit N: <count> unresolved" and names each open thread, read at that moment: a
# review can post while the watch runs, and those exits never reach the thread
# gate. Report only, it never changes the exit code.
set -uo pipefail


usage() {
    cat >&2 <<'EOF'
usage: check-ci.sh [<pr-number|branch|url>] [--grace <sec>] [--settle <sec>] [--max-wait <sec>] [--threads-only]
                   [--except-context <name>] [--coderabbit-advisory] [--no-wait]
       check-ci.sh --run <run-id> [--job <name>] [--max-wait <sec>]
--except-context <name>: maintainer-only. Honoured only when this checkout holds
          scripts/ci/fixtures/maintainer-except-contexts.txt and it lists <name>; anywhere else the flag is ignored
          with one note line and the exit status is unchanged (no env, machine or git config adds a name). The context is dropped
          from the required set and from every verdict, the watch is not fail-fast (the gate is red from the PR's open),
          and the exit is decided once every other check has settled. A BLOCKED mergeStateStatus passes only while
          that context is not green (BLOCKED with it green, and every other refusing state, is still exit 6). GitHub reports
          one BLOCKED for every cause, so a non-check cause that sits behind the non-green gate (a required review,
          deployment or signature rule) cannot be told apart here; GitHub still enforces it at merge.
run mode: foreground workflow/job wait, no PR merge/review gates or settle.
          0 = success (whole run also skipped/neutral), 1 = failed/cancelled.
          2 = cannot evaluate (including a skipped/neutral --job target).
          DEADLINE-PENDING = 2 (7 with CHECK_CI_DISTINCT_DEADLINE=1).
          CHECK_CI_RUN_HEARTBEAT overrides the per-process cache-dir heartbeat.
exit codes: 0 = checks green + all blocking review threads resolved
                + no outside-diff-range body finding left undispositioned (an exact-head ledger
                  deferred/disproved disposition counts — see exit 3).
                CodeRabbit is best effort: if armed, its own status is read and printed
                  as an advisory NOTE on any state other than success — it never changes this exit code,
            1 = a check failed,
            64 = usage error — bad flag / missing or non-numeric value / two PR selectors; NO gate ran (the PR
                number is POSITIONAL: `check-ci.sh 1003`, not `--pr 1003`),
            2 = cannot evaluate (no PR / no checks within --grace / thread query failed / PR head moved
                / body-findings reader failed — CodeRabbit's own status never produces this code),
            3 = checks green but unresolved review threads remain, a review requests changes, or (if armed)
                CodeRabbit's review body reports an outside-diff-range finding with no exact-head ledger
                disposition (the message prints the deferred/disproved recipe, and a
                disposition never carries to a new head),
            4 = retired — no longer emitted,
            5 = GitHub will block this merge: a required check never reported within --grace, or the
                required-check set could not be read (fails closed). One MERGE-BLOCKED line + one operator DM,
                except a transient read failure (rate limit, 5xx, network) past --grace: stderr only, no DM.
            6 = every gate passed but GitHub's mergeStateStatus blocks the merge (BLOCKED/BEHIND/DIRTY/DRAFT
                through --grace). CLEAN/HAS_HOOKS/UNSTABLE pass; UNKNOWN or unreadable = 2.
            7 = only under CHECK_CI_DISTINCT_DEADLINE=1 (always under --no-wait): checks still pending at the
                --max-wait deadline (the DEADLINE-PENDING verdict that is otherwise 2), or --max-wait spent inside
                a --grace window, or --no-wait found the checks not yet terminal. Never a red.
            9 = (if armed) every thread is resolved but a resolved CodeRabbit thread has an unanswered follow-up
                or no non-bot reply in its last five comments: the message names path:line and thread id. Answer it with
                plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --reason fixed|followup|rejected, then re-run.
                An unreadable read is 2.
            --max-wait below --settle is a usage error (64).
            --no-wait: one fresh read, zero sleeps; pending is 7, never 5. With an explicit --settle above 0 and a green first read: one settle and a second fresh read.
env: CR_PROFILE=none skips reading CodeRabbit's status + body findings entirely (repos without CodeRabbit)
     CR_APP=1|0 forces that same read on/off, overriding the automatic probe (see scripts/lib/coderabbit-available.sh)
     CHECK_CI_SLEEP_CMD replaces the command every wall-clock wait runs (default sleep; hermetic suites set it to :)
     CHECK_CI_MAX_WAIT sets --max-wait's default (default 900 seconds, 0 = unbounded)
     CHECK_CI_DISTINCT_DEADLINE=1 makes a DEADLINE-PENDING verdict exit 7 instead of 2
     CHECK_CI_WATCH_INTERVAL / CHECK_CI_PROBE_INTERVAL set the watch poll (default 30 s) and the early-stop probe (default 60 s)
       cadence — the GitHub GraphQL budget is shared by every worker on the box
     GraphQL budget exhausted: check-ci sleeps until X-Ratelimit-Reset (bounded by --max-wait) instead of failing; exit
       codes keep their meaning (a reset beyond what is left of --max-wait is exit 2). GH_BUDGET_PREFLIGHT=0 skips the one preflight call.
note: "armed" above means CodeRabbit's status + body findings are read at the head — DISARMED by default. On a
      repo that has the CodeRabbit App, arm it once:  git config --local himmel.coderabbit true
      CR_APP=1|0 overrides; CR_PROFILE=none outranks both. On a disarmed repo the CodeRabbit-conditional
      clauses above simply do not apply, and exit 0 requires no CodeRabbit status at all. The
      thread gate blocks every unresolved thread by default. --coderabbit-advisory or
      CHECK_CI_CODERABBIT_ADVISORY=1 makes threads opened by the CodeRabbit bot advisory.
      A repo that never arms is SILENT about CodeRabbit — nothing was configured, so nothing is
      missing, and an adopter who does not use CodeRabbit is never told about it. The ONE exception
      is a marker set to a value git cannot parse as a boolean: that repo meant to have
      the gates, silently lost them, and would otherwise certify greens asserting a review nobody
      checked for. It gets a loud WARNING naming the fix — and still exits 0, because a config typo
      must not wedge a merge.
      MACHINE-GENERATED PRs tolerate an ABSENT App review, and only that: a dependabot-authored
      PR, or one whose every changed path is a tracked graphify-out artifact. The App never reviews that class,
      so silence is its expected state — but a FAILED or PENDING App status, any body finding the App does
      post, checks-green, CHANGES_REQUESTED and unresolved threads all still gate it, and no other PR class is
      affected.
EOF
}

THREADS_ONLY=0
NO_WAIT=0
EXCEPT_CTX=""
EXCEPT_ARG=""
GRACE=180
SETTLE="${CHECK_CI_SETTLE:-5}"
SETTLE_FLAG=0
CODERABBIT_ADVISORY="${CHECK_CI_CODERABBIT_ADVISORY:-0}"
MAX_WAIT="${CHECK_CI_MAX_WAIT:-900}"
POLL="${CHECK_CI_POLL_INTERVAL:-10}"
WATCH_INTERVAL="${CHECK_CI_WATCH_INTERVAL:-30}"
PROBE_INTERVAL="${CHECK_CI_PROBE_INTERVAL:-60}"
case "$WATCH_INTERVAL" in
    ''|*[!0-9]*|0) echo "check-ci: CHECK_CI_WATCH_INTERVAL='$WATCH_INTERVAL' is not a positive integer — using 30" >&2
        WATCH_INTERVAL=30 ;;
esac
case "$PROBE_INTERVAL" in
    ''|*[!0-9]*|0) echo "check-ci: CHECK_CI_PROBE_INTERVAL='$PROBE_INTERVAL' is not a positive integer — using 60" >&2
        PROBE_INTERVAL=60 ;;
esac
CACHE_ON=1
[ "${CHECK_CI_CACHE:-1}" = 0 ] && CACHE_ON=0
CACHE_TTL="${CHECK_CI_CACHE_TTL:-120}"
DECIDE_TTL="${CHECK_CI_DECIDE_TTL:-5}"
WATCH_INTERVAL_MAX="${CHECK_CI_WATCH_INTERVAL_MAX:-120}"
case "$CACHE_TTL" in
    ''|*[!0-9]*|0) echo "check-ci: CHECK_CI_CACHE_TTL='$CACHE_TTL' is not a positive integer — using 120" >&2
        CACHE_TTL=120 ;;
esac
case "$DECIDE_TTL" in
    ''|*[!0-9]*|0) echo "check-ci: CHECK_CI_DECIDE_TTL='$DECIDE_TTL' is not a positive integer — using 5" >&2
        DECIDE_TTL=5 ;;
esac
case "$WATCH_INTERVAL_MAX" in
    ''|*[!0-9]*|0) echo "check-ci: CHECK_CI_WATCH_INTERVAL_MAX='$WATCH_INTERVAL_MAX' is not a positive integer — using 120" >&2
        WATCH_INTERVAL_MAX=120 ;;
esac
export CHECK_CI_CACHE_TTL="$CACHE_TTL" CHECK_CI_DECIDE_TTL="$DECIDE_TTL"
CHECK_CI_SLEEP_CMD="${CHECK_CI_SLEEP_CMD:-sleep}"
case "$POLL" in
    ''|*[!0-9]*)
        echo "check-ci: CHECK_CI_POLL_INTERVAL='$POLL' is not a non-negative integer — using 10" >&2
        POLL=10 ;;
esac

CHECK_CI_REFUSED=""
CHECK_CI_REFUSED_OUTER="${GH_READ_REFUSED_FILE:-}"
_refused_note() { [ -z "${CHECK_CI_REFUSED:-}" ] || printf '%s %s rate-limit\n' main "${1:-graphql}" >> "$CHECK_CI_REFUSED" 2>/dev/null; return 0; }
_refused_clear() { [ -z "${CHECK_CI_REFUSED:-}" ] || : > "$CHECK_CI_REFUSED" 2>/dev/null; return 0; }
# shellcheck disable=SC2329  # called by _check_ci_exit, which the EXIT trap runs
_quota_report() {
    local tok="" bucket="" why="" key ref
    [ -n "${CHECK_CI_REFUSED:-}" ] && [ -s "$CHECK_CI_REFUSED" ] || return 0
    read -r tok bucket why < "$CHECK_CI_REFUSED" 2>/dev/null || true  # read-sink-ok: our own mktemp refused file, never caller text; swallow-ok: a row without a newline still fills the fields, an empty file leaves why empty and returns below
    [ -n "$why" ] || return 0
    if [ -n "${initial_url:-}" ]; then
        key="${initial_url##*/}"; ref="${initial_head:-unknown}"
    else
        key="branch-$(git symbolic-ref --short -q HEAD 2>/dev/null || echo detached)"; ref=unknown  # swallow-ok: no branch name still marks, as branch-detached
    fi
    (
        # shellcheck source=/dev/null
        . "$(cd "$(dirname "$0")" && pwd)/lib/gh-quota.sh" 2>/dev/null || exit 0
        ghq_line "$tok" "$bucket" check-ci.sh "$why" >&2
        echo "check-ci: BLOCKED — GitHub refused the read, so nothing was judged: report BLOCKED and stop; the chief resumes you at quota return" >&2
        ghq_mark_blocked "$key" "$ref" check-ci.sh "$bucket" "$why"
    ) || true
}
# shellcheck disable=SC2329  # called by _verdict_line, which the EXIT trap runs
_check_ci_exit() {
    [ "${1:-0}" -ne 2 ] || _quota_report
    [ -n "${CHECK_CI_REFUSED:-}" ] || return 0
    if [ -n "$CHECK_CI_REFUSED_OUTER" ] && [ -s "$CHECK_CI_REFUSED" ]; then cat "$CHECK_CI_REFUSED" >> "$CHECK_CI_REFUSED_OUTER" 2>/dev/null; fi  # read-sink-ok: our own mktemp refused file; swallow-ok: an unwritable outer file loses only the caller's extra row
    rm -f "$CHECK_CI_REFUSED"
    return 0
}
# shellcheck disable=SC2329  # invoked by the EXIT trap
_verdict_line() {
    local rc=$?
    _check_ci_exit "$rc"
    echo "check-ci: verdict exit=$rc"
}
trap _verdict_line EXIT

selector=""
RUN_ID=""
JOB_NAME=""
while [ $# -gt 0 ]; do
    case "$1" in
        --run)
            if [ $# -lt 2 ] || [ -n "$RUN_ID" ]; then echo "check-ci: --run needs one run id" >&2; exit 64; fi
            case "$2" in ''|*[!0-9]*|0) echo "check-ci: --run needs a positive numeric run id" >&2; exit 64 ;; esac
            RUN_ID="${2#"${2%%[!0]*}"}"
            # shellcheck disable=SC2071
            if [ -z "$RUN_ID" ] || [ "${#RUN_ID}" -gt 19 ] || { [ "${#RUN_ID}" -eq 19 ] && [[ "$RUN_ID" > 9223372036854775807 ]]; }; then
                echo "check-ci: --run needs a positive run id within the signed 64-bit range" >&2; exit 64
            fi
            shift 2 ;;
        --job)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ -n "$JOB_NAME" ]; then echo "check-ci: --job needs one job name" >&2; exit 64; fi
            JOB_NAME="$2"; shift 2 ;;
        --grace)
            if [ $# -lt 2 ]; then echo "check-ci: --grace needs a value" >&2; usage; exit 64; fi
            GRACE="$2"; shift 2 ;;
        --settle)
            if [ $# -lt 2 ]; then echo "check-ci: --settle needs a value" >&2; usage; exit 64; fi
            SETTLE="$2"; SETTLE_FLAG=1; shift 2 ;;
        --max-wait)
            if [ $# -lt 2 ]; then echo "check-ci: --max-wait needs a value" >&2; usage; exit 64; fi
            MAX_WAIT="$2"; shift 2 ;;
        --threads-only)
            THREADS_ONLY=1; shift ;;
        --no-wait)
            NO_WAIT=1; shift ;;
        --coderabbit-advisory)
            CODERABBIT_ADVISORY=1; shift ;;
        --except-context)
            if [ $# -lt 2 ] || [ -z "$2" ]; then echo "check-ci: --except-context needs a value" >&2; usage; exit 64; fi
            EXCEPT_ARG="$2"; shift 2 ;;
        -h|--help) trap - EXIT; usage; exit 0 ;;
        -*) echo "check-ci: unknown option: $1" >&2; usage; exit 64 ;;
        *)
            if [ -n "$selector" ]; then echo "check-ci: only one PR selector allowed (got '$selector' and '$1')" >&2; usage; exit 64; fi
            selector="$1"; shift ;;
    esac
done

case "$GRACE" in
    ''|*[!0-9]*) echo "check-ci: --grace must be a non-negative integer, got '$GRACE'" >&2; exit 64 ;;
esac
case "$SETTLE" in
    ''|*[!0-9]*) echo "check-ci: --settle must be a non-negative integer, got '$SETTLE'" >&2; exit 64 ;;
esac
case "$MAX_WAIT" in
    ''|*[!0-9]*) echo "check-ci: --max-wait must be a non-negative integer, got '$MAX_WAIT'" >&2; exit 64 ;;
esac
MAX_WAIT=$((10#$MAX_WAIT))
if [ "$NO_WAIT" -eq 1 ] && [ -z "$RUN_ID" ]; then
    GRACE=0; CACHE_TTL="$DECIDE_TTL"
    [ "$SETTLE_FLAG" -eq 1 ] || SETTLE=0
    export CHECK_CI_CACHE_TTL="$CACHE_TTL" CHECK_CI_DISTINCT_DEADLINE=1
fi
if [ -n "$RUN_ID" ]; then
    if [ -n "$selector" ] || [ "$THREADS_ONLY" = 1 ] || [ -n "$EXCEPT_ARG" ]; then
        echo "check-ci: --run cannot be combined with a PR selector, --threads-only or --except-context" >&2
        exit 64
    fi
    bash "$(cd "$(dirname "$0")" && pwd)/lib/check-ci-watch.sh" --run "$RUN_ID" "$JOB_NAME" "$MAX_WAIT"
    exit $?
fi
if [ -n "$EXCEPT_ARG" ]; then
    # shellcheck source=lib/maintainer-except-contexts.sh
    . "$(cd "$(dirname "$0")" && pwd)/lib/maintainer-except-contexts.sh" 2>/dev/null || :
    if declare -F maintainer_except_listed >/dev/null && maintainer_except_listed "$(cd "$(dirname "$0")/.." && pwd)" "$EXCEPT_ARG"; then
        EXCEPT_CTX="$EXCEPT_ARG"
    else
        why="not listed in scripts/ci/fixtures/maintainer-except-contexts.txt"; declare -F maintainer_except_listed >/dev/null || [ ! -f "$(dirname "$0")/lib/maintainer-except-contexts.sh" ] || why="cannot load scripts/lib/maintainer-except-contexts.sh"; echo "check-ci: note: --except-context '$EXCEPT_ARG' ignored: $why (maintainer-only)" >&2
    fi
fi
if [ -n "$JOB_NAME" ]; then echo "check-ci: --job requires --run" >&2; exit 64; fi
if [ "$MAX_WAIT" -gt 0 ] && [ "$MAX_WAIT" -lt "$SETTLE" ]; then
    echo "check-ci: --max-wait (${MAX_WAIT}s) is below --settle (${SETTLE}s) — the settle wait alone would outlast the deadline, so no run could go green. Raise --max-wait, lower --settle, or pass --max-wait 0 (unbounded)" >&2
    exit 64
fi

CHECK_CI_REFUSED=$(mktemp "${TMPDIR:-/tmp}/check-ci-refused.XXXXXX" 2>/dev/null) || CHECK_CI_REFUSED=""  # swallow-ok: no scratch file means no quota marker, never a different verdict
[ -z "$CHECK_CI_REFUSED" ] || export GH_READ_REFUSED_FILE="$CHECK_CI_REFUSED"

RUN_START=$SECONDS
_budget_left() {
    local left=$((MAX_WAIT - (SECONDS - RUN_START)))
    [ "$left" -lt 0 ] && left=0
    echo "$left"
}

_no_wait_pending() {
    echo "check-ci: no-wait state=pending"
    echo "check-ci: PENDING (--no-wait) — $1; one-shot read, nothing waited on (not an error, re-invoke)" >&2
    _deadline_exit
}

_grace_deadline() {
    [ "$GRACE" -gt 0 ] && [ "$MAX_WAIT" -gt 0 ] && [ "$(_budget_left)" -le 0 ] || return 0
    echo "check-ci: DEADLINE-PENDING — the ${MAX_WAIT}s --max-wait deadline passed inside the ${GRACE}s --grace window ($1); not an error, re-invoke" >&2
    _deadline_exit
}

_deadline_exit() {
    if [ "${CHECK_CI_DISTINCT_DEADLINE:-0}" = 1 ]; then _threads_at_exit 7; exit 7; fi
    _threads_at_exit 2
    exit 2
}

_threads_at_exit() {
    [ -n "${num:-}" ] || return 0
    local th n act
    if th=$(open_review_threads "$owner" "$repo" "$num" gh_read); then n=${th%%$'\n'*}; else n=unreadable; th=""; fi
    if act=$(_cr_actionable) && [ "$act" -gt 0 ]; then act=" (CodeRabbit's review at head $head0 posted $act actionable comment(s))"; else act=""; fi
    if [ "$n" = 0 ]; then
        echo "check-ci: review threads at exit $1: 0 unresolved on PR #$num$act" >&2
    elif [ "$n" = unreadable ]; then
        echo "check-ci: review threads at exit $1: could not read the threads of PR #$num$act — check them by hand (check-ci.sh --threads-only) before the next push" >&2
    else
        echo "check-ci: review threads at exit $1: $n unresolved on PR #$num$act — read and answer them before the next push; judge-go and a delta-noop GO refuse while one is open" >&2
        printf '%s' "${th#*$'\n'}" >&2
    fi
}

_cr_actionable() {
    [ "$CR_ARMED" -eq 1 ] && [ -n "${head0:-}" ] || return 1
    local uid json n
    uid=$(cr_signal_bot_id)
    case "$uid" in '' | *[!0-9]*) return 1 ;; esac
    json=$(_cbf_reviews_json "$owner" "$repo" "$num") || return 1
    n=$(printf '%s' "$json" | jq -r --argjson uid "$uid" --arg h "$head0" \
        '[.[] | select(.user.id == $uid and .commit_id == $h) | (.body // "") | capture("Actionable comments posted: (?<n>[0-9]+)").n | tonumber] | add // 0' 2>/dev/null) || return 1
    case "$n" in '' | *[!0-9]*) return 1 ;; esac
    printf '%s\n' "$n"
}

_rl_bound() {
    local left
    if [ "$NO_WAIT" -eq 1 ]; then echo 1; return 0; fi
    if [ "$MAX_WAIT" -eq 0 ]; then echo 0; return 0; fi
    left=$(_budget_left)
    [ "$left" -gt 0 ] || return 1
    echo "$left"
}

if ! command -v gh >/dev/null 2>&1; then
    echo "check-ci: gh CLI not found on PATH" >&2
    exit 2
fi

# shellcheck source=scripts/lib/gh-graphql-budget.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/gh-graphql-budget.sh"
# shellcheck source=scripts/lib/gh-read.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/gh-read.sh"
gh_read_init
_load_quota() {
    # shellcheck source=/dev/null
    . "$(cd "$(dirname "$0")" && pwd)/lib/gh-quota.sh"
}
_load_quota
_poll_secs() { _every_secs "$POLL"; }
_every_secs() {
    local n="$1" f="${CHECK_CI_LOW_CORE_FACTOR:-6}"
    case "$f" in ''|*[!0-9]*|0) f=6 ;; esac
    if [ "$n" -gt 0 ] && ghq_core_low; then n=$((n * f)); fi
    printf '%s' "$n"
}
# shellcheck source=scripts/lib/open-review-threads.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/open-review-threads.sh"
RL_RECOVERIES=0
_rl_recover() {
    local bound waited
    GHQ_CORE_WAITED=0; GHQ_CORE_EXHAUSTED=0
    [ "$RL_RECOVERIES" -ge 3 ] && return 1
    bound=$(_rl_bound) || return 1
    ghb_wait_for_budget "$bound" "$CHECK_CI_SLEEP_CMD" || return 1
    waited="$GHB_WAITED"
    if [ "${1:-}" = core ]; then
        bound=$(_rl_bound) || return 1
        ghq_wait_core "$bound" "$CHECK_CI_SLEEP_CMD" main || return 1
    fi
    [ "$waited" -eq 1 ] || [ "$GHQ_CORE_WAITED" -eq 1 ] || return 1
    RL_RECOVERIES=$((RL_RECOVERIES + 1))
    _refused_clear
    return 0
}
if ! rl_bound=$(_rl_bound) || ! ghb_wait_for_budget "$rl_bound" "$CHECK_CI_SLEEP_CMD"; then
    echo "check-ci: GitHub GraphQL budget exhausted and the reset is beyond --max-wait (${MAX_WAIT}s) — cannot evaluate the gate; re-run after the reset" >&2
    _refused_note graphql
    [ "$NO_WAIT" -ne 1 ] || _no_wait_pending "GitHub GraphQL budget exhausted"
    exit 2
fi
_refused_clear
if ! rl_bound=$(_rl_bound) || ! ghq_wait_core "$rl_bound" "$CHECK_CI_SLEEP_CMD"; then
    echo "check-ci: GitHub REST core budget exhausted on every token and the reset is beyond --max-wait (${MAX_WAIT}s) — cannot evaluate the gate; re-run after the reset" >&2
    _refused_note core
    [ "$NO_WAIT" -ne 1 ] || _no_wait_pending "GitHub REST core budget exhausted"
    exit 2
fi
_refused_clear
# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/coderabbit-available.sh"
CR_ARMED=0
CR_STATE=$(cr_app_state "$PWD")
[ "$CR_STATE" = armed ] && CR_ARMED=1

# shellcheck source=scripts/lib/merge-block-alert.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/merge-block-alert.sh"

if [ "$CR_STATE" = broken ]; then
    echo "check-ci: WARNING - this repo's himmel.coderabbit marker holds a value git cannot parse as a boolean, so the CodeRabbit gates are DISARMED and any green below certifies a CodeRabbit review that was never checked for. If this repo HAS CodeRabbit: git config --local himmel.coderabbit true. If it does not: git config --local --unset himmel.coderabbit." >&2
fi

if [ "$CR_STATE" = not-configured ]; then
    cr_repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || cr_repo_root="$PWD"
    if git -C "$cr_repo_root" cat-file -e HEAD:.coderabbit.yaml 2>/dev/null || git -C "$cr_repo_root" cat-file -e HEAD:.coderabbit.yml 2>/dev/null; then
        echo "check-ci: CR-UNARMED - this repo carries .coderabbit.yaml/.yml (it expects CodeRabbit) but no clone has ever armed the gate, so no green here can certify a CodeRabbit review. Arm it: git config --local himmel.coderabbit true. If this repo genuinely has no CodeRabbit App, bypass for this run with CR_APP=0." >&2
        exit 2
    fi
fi

if [ "$CR_ARMED" -eq 1 ]; then
    if ! command -v jq >/dev/null 2>&1; then
        echo "check-ci: jq not found on PATH (required to read CodeRabbit's status)" >&2
        exit 2
    fi
    # shellcheck source=scripts/lib/coderabbit-signal.sh
    # shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
    . "$(cd "$(dirname "$0")" && pwd)/lib/coderabbit-signal.sh"
    # shellcheck source=scripts/lib/coderabbit-body-findings.sh
    # shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
    . "$(cd "$(dirname "$0")" && pwd)/lib/coderabbit-body-findings.sh"
    # shellcheck source=scripts/lib/review-ledger-evidence.sh
    # shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
    . "$(cd "$(dirname "$0")" && pwd)/lib/review-ledger-evidence.sh"
fi

pr_checks() {
    if [ -n "$selector" ]; then gh_read pr checks "$selector" "$@"; else gh_read pr checks "$@"; fi
}

pr_view() {
    if [ -n "$selector" ]; then gh_read pr view "$selector" "$@"; else gh_read pr view "$@"; fi
}

_export_read_token_if_usable() {
    local rem tok="${_GHR_TOK:-}"
    export -n tok
    [ -n "$tok" ] || return 0
    if [ -n "${_GHR_TOK2:-}" ] && [ "$(_ghr_class read "$tok")" != other ] && [ "$(_ghr_class read2 "$_GHR_TOK2")" = other ]; then tok="$_GHR_TOK2"; export -n tok; fi
    rem=$(GH_TOKEN="$tok" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 10} gh api rate_limit --jq .resources.graphql.remaining 2>/dev/null) || return 0
    case "$rem" in ''|*[!0-9]*|0) return 0 ;; esac
    export GH_TOKEN="$tok"
}

# shellcheck source=scripts/lib/gh-ci-cache.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/gh-ci-cache.sh"
# shellcheck disable=SC2034  # read by the sourced lib/gh-ci-cache.sh
CIC_MAX_WAIT="$MAX_WAIT"
CIC_SLEEP_CMD="${CIC_SLEEP_CMD:-$CHECK_CI_SLEEP_CMD}"
_cic_get_bounded() {
    CIC_MAX_WAIT=0
    if [ "$NO_WAIT" -eq 1 ]; then
        CIC_MAX_WAIT=1
    elif [ "$MAX_WAIT" -gt 0 ]; then
        CIC_MAX_WAIT=$(_budget_left)
        [ "$CIC_MAX_WAIT" -lt 1 ] && CIC_MAX_WAIT=1
    fi
    cic_get "$1"
}

_prune_cache_dir() {
    local dir="$1" mins f w
    [ -d "$dir" ] || return 0
    mins=$(( (CACHE_TTL + WATCH_INTERVAL_MAX + 59) / 60 ))
    while IFS= read -r -d '' f; do
        case "$f" in
            *.wait) ;;
            *) for w in "$f".*.wait; do
                   [ -f "$w" ] && [ ! -L "$w" ] && [ -z "$(find "$w" -maxdepth 0 -mmin +"$mins" 2>/dev/null)" ] && continue 2  # gnu-ok: -maxdepth/-mmin are in BSD find too
               done ;;
        esac
        rm -f -- "$f" 2>/dev/null
    done < <(find "$dir" -maxdepth 1 -type f \( -name 'pr-*' -o -name 'run-*' \) -mmin +"$mins" -print0 2>/dev/null)  # gnu-ok: -maxdepth/-mmin/-print0 are in BSD find too
    return 0
}
if [ "$CACHE_ON" -eq 1 ]; then _prune_cache_dir "${CHECK_CI_CACHE_DIR:-${HOME:-/tmp}/.himmel/state/ci-cache}"; fi

# shellcheck source=scripts/lib/non-gating-contexts.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/non-gating-contexts.sh"

_pr_rows_all() {
    local raw
    if [ "$CACHE_ON" -eq 1 ]; then
        _cic_get_bounded "$1" || return 1
        raw=$CIC_ROWS
    else
        raw=$(pr_checks --json bucket,name --jq '.[] | "\(.bucket)\t\(.name)"' 2>/dev/null) || return 1
    fi
    [ -z "$raw" ] || printf '%s\n' "$raw" | ngc_drop_rows
}

_probe_rows() {
    if [ "$CACHE_ON" -eq 1 ]; then
        _cic_get_bounded "$DECIDE_TTL" || return 1
        printf '%s\n' "$CIC_ROWS"
        return 0
    fi
    pr_checks --json bucket,name --jq '.[] | [.bucket, .name] | @tsv' 2>/dev/null
}

_filtered_read() {
    local raw
    if [ "$CACHE_ON" -eq 1 ] || [ -n "$EXCEPT_CTX" ]; then return 0; fi
    raw=$(_probe_rows) || return 2
    [ -n "$raw" ] && [ "$(printf '%s\n' "$raw" | ngc_drop_rows)" != "$raw" ]
}

_held_verdict() {
    local raw
    raw=$(_probe_rows) || return 2
    printf '%s\n' "$raw" | awk -F'\t' '$1 == "fail" { f = 1 } END { exit !f }' || return 2
    printf '%s\n' "$raw" | ngc_drop_rows | awk -F'\t' -v x="$EXCEPT_CTX" '
        !NF || (x != "" && $2 == x) { next }
        { seen = 1 }
        $1 == "pass" || $1 == "skipping" || $1 == "cancel" { next }
        $1 == "fail" { red = 1; next }
        tolower($2) != "coderabbit" { open = 1 }
        END { exit red ? 3 : (open || !seen) ? 1 : 0 }'
}

_not_gating_report() {
    local raw held
    raw=$(_probe_rows) || return 0
    held=$(printf '%s\n' "$raw" | ngc_workflow_rows)
    [ -n "$held" ] || return 0
    echo "check-ci: not gating (macos-cadence runs never hold a merge):" >&2
    printf '%s\n' "$held" | awk -F'\t' '{ print "check-ci:   " $2 " [" $1 "]" }' >&2
}

pr_rows() {
    local rows
    if [ -z "$EXCEPT_CTX" ]; then _pr_rows_all "$@"; return; fi
    rows=$(_pr_rows_all "$@") || return 1
    [ -z "$rows" ] || printf '%s\n' "$rows" | awk -F'\t' -v x="$EXCEPT_CTX" '$2 != x'
}

_fail_count() {
    local rows
    _filtered_read
    case $? in
        0) ;;
        1) pr_checks --json bucket --jq '[.[] | select(.bucket == "fail")] | length' 2>/dev/null
           return ;;
        *) return 0 ;;
    esac
    rows=$(pr_rows "$DECIDE_TTL") || return 0
    printf '%s\n' "$rows" | awk -F'\t' '$1 == "fail" { c++ } END { print c + 0 }'
}

_alert() { local f=(); [ "${1:-}" = --red ] && { f=(--red); shift; }; merge_watch_alert ${f[@]+"${f[@]}"} "${owner:-?}/${repo:-?}" "${num:-?}" "${head0:-}" "$@"; }
_transient() { merge_block_transient "$1" "${owner:-?}/${repo:-?}" "${num:-?}" "${head0:-}"; }

# shellcheck source=scripts/lib/required-checks.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "$0")" && pwd)/lib/required-checks.sh"

_req_transient() {
    ghb_is_rate_limited "${1:-}" && return 0
    printf '%s' "${1:-}" | grep -i -E 'QUOTA-PAUSE github|HTTP 5[0-9][0-9]|timed? ?out|connection (reset|refused)|no such host|could not resolve|unexpected EOF|TLS handshake|network is unreachable' >/dev/null 2>&1
}

_read_paused() {
    ghb_is_rate_limited "${1:-}" && return 0
    case "${1:-}" in *"QUOTA-PAUSE github"*) return 0 ;; esac
    return 1
}

required_set() {
    local base rules classic
    local base_err
    base_err=$(mktemp "${TMPDIR:-/tmp}/check-ci-base.XXXXXX") || return 1
    if ! base=$(pr_view --json baseRefName --jq .baseRefName 2>"$base_err"); then
        rules=$(cat "$base_err"); rm -f "$base_err"
        _req_transient "$rules" && return 3
        return 1
    fi
    rm -f "$base_err"
    [ -n "$base" ] || return 1
    if ! rules=$(GH_READ_QUIET=1 gh_read api "repos/$owner/$repo/rules/branches/$base" \
        --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]? | "\(.context)\t\(.integration_id // "")"' 2>&1); then
        _req_transient "$rules" && return 3
        return 1
    fi
    if ! classic=$(GH_READ_QUIET=1 gh_read api "repos/$owner/$repo/branches/$base/protection/required_status_checks" \
        --jq '((.contexts // [])[] | "\(.)\t"), ((.checks // [])[]? | "\(.context)\t\(.app_id // "")")' 2>&1); then
        case "$classic" in *"(HTTP 404)"*) classic="" ;; *) _req_transient "$classic" && return 3; return 1 ;; esac
    fi
    printf '%s\n%s\n' "$rules" "$classic" | sed '/^$/d' | sort -u | _required_normalize | awk -F'\t' -v x="$EXCEPT_CTX" 'x == "" || $1 != x'
}

_required_rows() {
    pr_rows "$DECIDE_TTL"
}

_ci_ran_jobs() {
    awk -F'\t' 'NR == FNR { if ($1 != "") req[$1] = 1; next } $1 == "pass" && ($2 in req) { f = 1 } END { exit !f }' \
        <(printf '%s\n' "$1") <(printf '%s\n' "$2")
}

_producer_rows() {
    local errf out rc
    errf=$(mktemp "${TMPDIR:-/tmp}/check-ci-prod.XXXXXX") || return 1
    out=$(gh_read api "repos/$owner/$repo/commits/$head0/check-runs?per_page=100" --paginate \
        --jq '.check_runs[] | if .id == null then error("check-run with no id") else "\(if .status != "completed" then "pending" elif (.conclusion == "success" or .conclusion == "neutral" or .conclusion == "skipped") then "pass" elif .conclusion == "cancelled" then "cancel" else "fail" end)\t\(.name)\t\(.app.id // "")\t\(.started_at // "")\t\(.id)" end' 2>"$errf") && rc=0 || rc=$?
    if [ "$rc" -ne 0 ]; then
        if _read_paused "$(cat "$errf")"; then rc=3; else rc=1; fi  # read-sink-ok: our own mktemp buffer
        rm -f "$errf"
        return "$rc"
    fi
    rm -f "$errf"
    [ -z "$out" ] || printf '%s\n' "$out"
}

_status_only() {
    local ctx label name hit=""
    ctx=$(gh_read api "repos/$owner/$repo/commits/$head0/status?per_page=100" --paginate \
        --jq '.statuses[].context' 2>/dev/null) || return 0
    while IFS= read -r label; do
        name=${label% (app *)}
        [ "$name" != "$label" ] || continue
        if printf '%s\n' "$ctx" | n=$name awk '$0 == ENVIRON["n"] { f = 1 } END { exit !f }'; then hit="${hit:+$hit, }$label"; fi
    done < <(printf '%s\n' "$1" | awk -F'\t' '$1 == "missing" { print $2 }')
    printf '%s' "$hit"
}

_job_log_hint() {
    local links name link id run runs=""
    links=$(pr_checks --json bucket,name,link --jq '.[] | select(.bucket == "fail") | "\(.name)\t\(.link)"' 2>/dev/null) || return 0
    while IFS=$'\t' read -r name link; do
        case "$link" in */actions/runs/*/job/*) id=${link##*/job/} ;; *) continue ;; esac
        case "$id" in ''|*[!0-9]*) continue ;; esac
        echo "check-ci: failed job '$name' — pull its log now: gh api --allow-escape-sequences repos/$owner/$repo/actions/jobs/$id/logs > <scratch file>" >&2
        run=${link#*/actions/runs/}; run=${run%%/*}
        case "$run" in ''|*[!0-9]*) ;; *) case " $runs " in *" $run "*) ;; *) runs="$runs $run" ;; esac ;; esac
    done <<< "$links"
    [ -n "$runs" ] && [ -n "${num:-}" ] && [ -n "${head0:-${initial_head:-}}" ] || return 0
    # shellcheck disable=SC2086
    bash "$(cd "$(dirname "$0")" && pwd)/cr/ci-fail-record.sh" "$owner/$repo" "$num" "${head0:-$initial_head}" $runs >&2 \
        || echo "check-ci: the CI failure ledger write failed (advisory; the verdict stands)" >&2
}

_cr_first_event() {
    local lib out rc=0 h
    lib="$(cd "$(dirname "$0")" && pwd)/lib/cr-first-release.sh"
    h="${head0:-${initial_head:-}}"
    [ -r "$lib" ] && [ -n "${num:-}" ] && [ -n "$h" ] || return 0
    out=$(bash "$lib" --pr "$num" --head "$h" 2>/dev/null </dev/null) || rc=$?
    [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/check-ci: /' >&2
    case "$out" in *"CR-FIRST RELEASE "*) return 2 ;; esac
    case "$rc" in 1) return 1 ;; esac
    return 0
}

required_gate() {
    local wait_ok="$1" reqs rows prows="" st missing pending status_only failed req_start tries=0 max_tries
    local cf_at=-100000 cf_held=0 cf_rc=0 pr_rc
    max_tries=$(( GRACE / (POLL > 0 ? POLL : 1) + 1 ))
    local rs_rc=0 rt_start rt_tries=0 rt_nap rt_poll
    _transient clear
    reqs=$(required_set) || rs_rc=$?
    if [ "$rs_rc" -eq 3 ] && [ "$wait_ok" -eq 1 ]; then
        echo "check-ci: the required-check list read failed transiently (rate limit, 5xx or network); deferring the required-check gate until after the watch (it retries then and refuses if still unreadable)" >&2
        return 0
    fi
    rt_start=$SECONDS
    while [ "$rs_rc" -eq 3 ] && [ $((SECONDS - rt_start)) -lt "$GRACE" ] && [ "$rt_tries" -lt "$max_tries" ] \
        && { [ "$MAX_WAIT" -eq 0 ] || [ "$(_budget_left)" -gt 0 ]; }; do
        rt_tries=$((rt_tries + 1))
        rt_nap=$((GRACE - (SECONDS - rt_start)))
        rt_poll=$(_poll_secs); [ "$rt_nap" -le "$rt_poll" ] || rt_nap=$rt_poll
        _rl_recover core || { [ "$GHQ_CORE_EXHAUSTED" -eq 1 ] && break; "$CHECK_CI_SLEEP_CMD" "$rt_nap"; }
        rs_rc=0
        reqs=$(required_set) || rs_rc=$?
    done
    if [ "$rs_rc" -eq 3 ]; then _grace_deadline "required-set read still failing transiently"; fi
    if [ "$rs_rc" -eq 3 ] && [ "$NO_WAIT" -eq 1 ]; then _no_wait_pending "required-check list read failed transiently"; fi
    if [ "$rs_rc" -eq 3 ]; then
        echo "check-ci: BLOCKED — required-set unreadable (transient): the read of the checks GitHub requires on this PR's base branch kept failing with a rate limit, 5xx or network error for ${GRACE}s. Refusing rather than treating it as an empty set; no operator alert, re-run once GitHub answers (exit 5)" >&2
        _transient set
        _threads_at_exit 5
        exit 5
    fi
    if [ "$rs_rc" -ne 0 ]; then
        echo "check-ci: BLOCKED — required-set unreadable: could not list the checks GitHub requires on this PR's base branch (rules/branches or branch-protection read failed). Refusing rather than treating it as an empty set; re-run once gh/API access recovers (exit 5)" >&2
        _alert "required-set unreadable — the required-check list for the base branch could not be read; nothing was assumed"
        _threads_at_exit 5
        exit 5
    fi
    [ -n "$reqs" ] || return 0
    req_start=$SECONDS
    while :; do
        if ! rows=$(_required_rows); then
            echo "check-ci: cannot read the PR's check rows for the required-check gate — cannot evaluate; re-run" >&2
            exit 2
        fi
        if _has_producer_ids "$reqs"; then
            pr_rc=0
            prows=$(_producer_rows) || pr_rc=$?
            if [ "$pr_rc" -eq 3 ] && _rl_recover core; then
                pr_rc=0
                prows=$(_producer_rows) || pr_rc=$?
            fi
            if [ "$pr_rc" -eq 3 ] && [ "$NO_WAIT" -eq 1 ]; then _no_wait_pending "required-check producers read failed transiently"; fi
            if [ "$pr_rc" -eq 3 ]; then
                echo "check-ci: BLOCKED — required-check producers unreadable (transient): the read of which app reported each check kept failing with a rate limit or a quota pause. Refusing rather than matching by name alone; no operator alert, re-run once GitHub answers (exit 5)" >&2
                _transient set
                _threads_at_exit 5
                exit 5
            fi
            if [ "$pr_rc" -ne 0 ]; then
                echo "check-ci: BLOCKED — required-check producers unreadable: could not read which app reported each check on this PR's head, so a required check pinned to an app cannot be verified. Refusing rather than matching by name alone; re-run once gh/API access recovers (exit 5)" >&2
                _alert "required-check producers unreadable — a required check pinned to an app could not be verified; nothing was assumed"
                _threads_at_exit 5
                exit 5
            fi
        fi
        st=$(_required_status "$reqs" "$rows" "$prows")
        failed=$(_join_by_status fail "$st")
        if [ -n "$failed" ]; then
            [ "$NO_WAIT" -eq 1 ] && echo "check-ci: no-wait state=red"
            echo "check-ci: checks FAILED — required check(s) failed: $failed" >&2
            _job_log_hint
            local red=()
            _ci_ran_jobs "$reqs" "$rows" && red=(--red)
            _alert ${red[@]+"${red[@]}"} "required check(s) FAILED: $failed — the base branch requires them, so this PR cannot merge until they pass (no merge was tried)"
            _threads_at_exit 1
            exit 1
        fi
        missing=$(_join_by_status missing "$st")
        pending=$(_join_by_status pending "$st")
        if [ -z "$missing" ] && [ -z "$pending" ]; then return 0; fi
        if [ "$NO_WAIT" -eq 1 ]; then _no_wait_pending "required check(s) not yet terminal: ${missing:+$missing }${pending}"; fi
        if [ "$wait_ok" -eq 1 ]; then
            if [ $((SECONDS - cf_at)) -ge "$(_every_secs "${CR_FIRST_EVERY:-60}")" ]; then
                cf_at=$SECONDS; cf_held=0; cf_rc=0
                _cr_first_event || cf_rc=$?
                case "$cf_rc" in
                    1) cf_held=1 ;;
                    2) req_start=$SECONDS; tries=0 ;;
                esac
            fi
            if [ "$cf_held" -eq 1 ]; then
                if [ "$MAX_WAIT" -gt 0 ] && [ "$(_budget_left)" -le 0 ]; then
                    echo "check-ci: DEADLINE-PENDING — the ${MAX_WAIT}s --max-wait deadline passed while the reviewer gate still holds ci:go (CR-FIRST HOLD above); not an error, re-invoke" >&2
                    _deadline_exit
                fi
                "$CHECK_CI_SLEEP_CMD" "$(_poll_secs)"
                continue
            fi
        fi
        if [ "$wait_ok" -eq 1 ] && { [ -n "$pending" ] || printf '%s\n' "$rows" | awk -F'\t' '$1 == "pending" { f = 1 } END { exit !f }'; }; then
            return 0
        fi
        tries=$((tries + 1))
        if [ "$wait_ok" -eq 1 ]; then _grace_deadline "required check(s) still missing: ${missing:+$missing }$pending"; fi
        if [ "$wait_ok" -ne 1 ] || [ $((SECONDS - req_start)) -ge "$GRACE" ] || [ "$tries" -ge "$max_tries" ]; then
            missing="${missing:+$missing, }$pending"
            echo "check-ci: BLOCKED — required check(s) never reported within ${GRACE}s: $missing. The base branch requires them, so this PR cannot merge (no merge was tried); is the workflow configured for this branch, or did it not trigger? (exit 5)" >&2
            status_only=$(_status_only "$st")
            if [ -n "$status_only" ]; then
                echo "check-ci: BLOCKED — status-only producer: $status_only appear as a commit status but not as a check run from the pinned app. A commit status carries no app id, so the app this requirement pins cannot be verified; refusing rather than matching by name alone (exit 5)" >&2
                missing="$missing (status-only, producer unverifiable: $status_only)"
            fi
            _alert "required check(s) never reported within ${GRACE}s: $missing — the base branch requires them, so this PR cannot merge (no merge was tried)"
            _threads_at_exit 5
            exit 5
        fi
        "$CHECK_CI_SLEEP_CMD" "$(_poll_secs)"
    done
}

_red_alert() {
    local reqs rows prows="" failed
    reqs=$(required_set 2>/dev/null) || return 0
    [ -n "$reqs" ] || return 0
    rows=$(_required_rows) || return 0
    if _has_producer_ids "$reqs"; then prows=$(_producer_rows) || return 0; fi
    failed=$(_join_by_status fail "$(_required_status "$reqs" "$rows" "$prows")")
    [ -n "$failed" ] || return 0
    local red=()
    _ci_ran_jobs "$reqs" "$rows" && red=(--red)
    _alert ${red[@]+"${red[@]}"} "required check(s) FAILED: $failed — the base branch requires them, so this PR cannot merge until they pass (no merge was tried)"
}

red_exit() {
    echo "check-ci: checks FAILED (gh rc=$1 after ${2}s)" >&2
    if [ "$2" -le 20 ] && [ "$NO_WAIT" -ne 1 ]; then
        echo "check-ci: hint — all-red within seconds is usually a GitHub Actions billing/permissions block, not a code failure; check the run annotations before debugging the diff" >&2
    fi
    _job_log_hint
    _red_alert
    _threads_at_exit 1
    exit 1
}

watch_decidable() {
    if [ "$CACHE_ON" -eq 1 ]; then
        _watch_decidable_at "$CACHE_TTL" && _watch_decidable_at "$DECIDE_TTL"
    else
        _watch_decidable_at 0
    fi
}

_watch_decidable_at() {
    local rows first n low
    if _filtered_read; then
        rows=$(pr_rows "$1") || return 1
        [ -n "$rows" ] || return 1
        rows=$(printf '%s\n' "$rows" | awk -F'\t' '$1 != "pass" && $1 != "skipping" && $1 != "fail" && $1 != "cancel" { print $2 }')
        rows="CHECKCI_OK${rows:+$'\n'$rows}"
    else
        rows=$(pr_checks --json bucket,name --jq '"CHECKCI_OK", (.[] | select(.bucket == "pending") | .name)' 2>/dev/null) || return 1
    fi
    first=${rows%%$'\n'*}
    [ "$first" = "CHECKCI_OK" ] || return 1
    while IFS= read -r n; do
        [ "$n" = "CHECKCI_OK" ] && continue
        [ -n "$n" ] || continue
        low=$(printf '%s' "$n" | tr '[:upper:]' '[:lower:]')
        case "$low" in
            coderabbit) ;;
            *) return 1 ;;
        esac
    done <<<"$rows"

    return 0
}

_pending_checks_report() {
    if _filtered_read; then
        local rows
        rows=$(pr_rows "$CACHE_TTL") || return 0
        printf '%s\n' "$rows" | awk -F'\t' '
            $1 != "pass" && $1 != "skipping" && $1 != "fail" && $1 != "cancel" && NF { n++; names = names (n > 1 ? ", " : "") $2 }
            END { print n + 0; print names }'
        return 0
    fi
    # shellcheck disable=SC2016  # jq expression, not a shell expansion
    pr_checks --json bucket,name --jq \
        '[.[] | select(.bucket == "pending")] as $p | "\($p | length)", ($p | map(.name) | join(", "))' \
        2>/dev/null
}

_except_ctx_not_green() {
    local rows
    rows=$(_pr_rows_all "$DECIDE_TTL") || return 1
    printf '%s\n' "$rows" | awk -F'\t' -v x="$EXCEPT_CTX" '$2 == x && $1 != "pass" && $1 != "skipping" { f = 1 } END { exit !f }'
}

_except_ctx_stands_alone() {
    watch_decidable && _except_ctx_not_green
}

HELD_RED=""
watch_round() {
    local extend_ok="${1:-1}"
    local err_file err wpid stopped failed rc_file gh_pid_file gh_pid_recorded _gh_pid_wait
    local WATCH_CAP=0 LIB_CAP left_now
    local watch_ff=--fail-fast
    [ -z "$EXCEPT_CTX$HELD_RED" ] || watch_ff=""
    if [ "$MAX_WAIT" -gt 0 ]; then
        left_now=$(_budget_left)
        if [ "$extend_ok" -eq 1 ]; then WATCH_CAP=$(((left_now + 1) / 2)); else WATCH_CAP=$left_now; fi
    fi
    LIB_CAP=$WATCH_CAP
    [ "$MAX_WAIT" -gt 0 ] && [ "$LIB_CAP" -lt 1 ] && LIB_CAP=1
    err_file=$(mktemp) || { echo "check-ci: mktemp failed — cannot evaluate the gate" >&2; exit 2; }
    rc_file="$err_file.rc"
    gh_pid_file="$err_file.ghpid"
    watch_start=$SECONDS
    (
        gh_rc=1
        trap 'printf "%s\n" "$gh_rc" >"$rc_file.tmp" 2>/dev/null && mv -f "$rc_file.tmp" "$rc_file" 2>/dev/null' EXIT
        (
            if [ "$CACHE_ON" -eq 1 ]; then
                exec env CHECK_CI_WATCH_INTERVAL="$WATCH_INTERVAL" CHECK_CI_WATCH_INTERVAL_MAX="$WATCH_INTERVAL_MAX" \
                    CHECK_CI_CACHE_HEAD="$cache_head" CHECK_CI_MAX_WAIT="$LIB_CAP" CIC_NOTICE_FD=1 CHECK_CI_EXCEPT_CONTEXT="$EXCEPT_CTX" \
                    bash "$(cd "$(dirname "$0")" && pwd)/lib/check-ci-watch.sh" ${selector:+"$selector"}
            elif [ -n "$selector" ]; then
                _export_read_token_if_usable
                exec gh pr checks "$selector" --watch ${watch_ff:+"$watch_ff"} --interval "$WATCH_INTERVAL"
            else
                _export_read_token_if_usable
                exec gh pr checks --watch ${watch_ff:+"$watch_ff"} --interval "$WATCH_INTERVAL"
            fi
        ) 2>"$err_file" &
        gh_pid=$!
        trap 'kill "$gh_pid" 2>/dev/null' TERM
        printf '%s\n' "$gh_pid" >"$gh_pid_file.tmp" && mv -f "$gh_pid_file.tmp" "$gh_pid_file"
        wait "$gh_pid"; gh_rc=$?
        exit "$gh_rc"
    ) &
    wpid=$!
    stopped=""
    local last_probe=-1 elapsed remaining sleep_for
    while [ ! -f "$rc_file" ]; do
        sleep_for=$(_poll_secs)
        if [ "$MAX_WAIT" -gt 0 ]; then
            elapsed=$((SECONDS - watch_start))
            if [ "$elapsed" -ge "$WATCH_CAP" ]; then stopped=cap; break; fi
            remaining=$((WATCH_CAP - elapsed))
            [ "$remaining" -lt "$sleep_for" ] && sleep_for=$remaining
        fi
        [ "$sleep_for" -lt 1 ] && sleep_for=1
        "$CHECK_CI_SLEEP_CMD" "$sleep_for"
        [ -f "$rc_file" ] && break
        if [ "$MAX_WAIT" -gt 0 ] && [ $((SECONDS - watch_start)) -ge "$WATCH_CAP" ]; then stopped=cap; break; fi
        if [ "$last_probe" -lt 0 ] || [ $((SECONDS - last_probe)) -ge "$PROBE_INTERVAL" ]; then
            last_probe=$SECONDS
            if watch_decidable; then stopped=decidable; break; fi
        fi
    done

    if [ -z "$stopped" ]; then
        wait "$wpid" 2>/dev/null
        rc=$(cat "$rc_file" 2>/dev/null)
        err=$(cat "$err_file" 2>/dev/null)
        rm -f "$err_file" "$rc_file" "$gh_pid_file"
        case "$rc" in
            ''|*[!0-9]*)
                echo "check-ci: gh pr checks --watch rc sentinel unreadable — cannot evaluate the gate; re-run" >&2
                exit 2 ;;
        esac
        if [ "$rc" -ne 0 ]; then
            if [ -n "$err" ]; then
                if ghb_is_rate_limited "$err"; then
                    if _rl_recover; then
                        watch_round "$extend_ok"
                        return $?
                    fi
                    _refused_note graphql
                fi
                echo "check-ci: gh pr checks --watch failed — cannot evaluate the gate: $err" >&2
                exit 2
            fi
            if [ "$rc" -ne 1 ]; then
                echo "check-ci: gh pr checks --watch exited rc=$rc with no error output — cannot evaluate the gate; re-run" >&2
                exit 2
            fi
            failed=$(_fail_count)
            case "$failed" in
                ''|*[!0-9]*)
                    echo "check-ci: watch reported failure but the structured confirm failed — cannot evaluate the gate; re-run" >&2
                    exit 2 ;;
            esac
            if [ "$failed" -eq 0 ]; then
                if [ -n "$EXCEPT_CTX" ] && _except_ctx_stands_alone; then return 0; fi
                if [ "$CACHE_ON" -eq 0 ]; then
                    _held_verdict
                    case $? in
                        0) return 0 ;;
                        1) if [ -n "$watch_ff" ]; then HELD_RED=1; watch_round "$extend_ok"; return $?; fi ;;
                        3) red_exit "$rc" $((SECONDS - watch_start)) ;;
                    esac
                fi
                echo "check-ci: watch exited rc=1 but no gating check reads as failed (one may still be open, none may have reported, or a read failed) — cannot evaluate the gate; re-run" >&2
                exit 2
            fi
            red_exit "$rc" $((SECONDS - watch_start))
        fi
        return 0
    fi

    _gh_pid_wait=0
    while [ ! -s "$gh_pid_file" ] && [ ! -f "$rc_file" ] && [ "$_gh_pid_wait" -lt 10 ]; do
        sleep 1 2>/dev/null || :
        _gh_pid_wait=$((_gh_pid_wait + 1))
    done
    if [ ! -f "$rc_file" ]; then
        if ! kill "$wpid" 2>/dev/null; then
            if [ -s "$gh_pid_file" ]; then
                gh_pid_recorded=$(cat "$gh_pid_file" 2>/dev/null)
                case "$gh_pid_recorded" in
                    ''|*[!0-9]*) ;;
                    *) kill "$gh_pid_recorded" 2>/dev/null ;;
                esac
            fi
        fi
    fi
    wait "$wpid" 2>/dev/null || :
    rm -f "$err_file" "$rc_file" "$gh_pid_file" "$rc_file.tmp" "$gh_pid_file.tmp"
    if [ "$stopped" = cap ]; then
        echo "check-ci: watch cap reached (${WATCH_CAP}s) — evaluating now; if this repeats, verify state directly: gh pr view <PR> --json state" >&2
    else
        echo "check-ci: every non-CodeRabbit check is terminal — ending the watch early" >&2
    fi

    failed=$(_fail_count)
    case "$failed" in
        ''|*[!0-9]*)
            echo "check-ci: the structured check probe failed after the bounded watch — cannot evaluate the gate; re-run" >&2
            exit 2 ;;
    esac
    if [ "$failed" -gt 0 ]; then
        red_exit 1 $((SECONDS - watch_start))
    fi

    if [ "$stopped" = cap ] && ! watch_decidable; then
        local report pending_n pending_names
        report=$(_pending_checks_report)
        pending_n=${report%%$'\n'*}
        case "$pending_n" in
            ''|*[!0-9]*) pending_n=0; pending_names="" ;;
            *) pending_names=${report#*$'\n'} ;;
        esac
        if [ "$extend_ok" -eq 1 ]; then
            echo "check-ci: WAITING ${pending_n} pending (${pending_names:-unnamed}) — extending once" >&2
            watch_round 0
            return $?
        fi
        echo "check-ci: DEADLINE-PENDING — the ${MAX_WAIT}s --max-wait deadline passed with nothing failed (not an error): watch cap reached with non-CodeRabbit checks still pending (${pending_names:-unnamed}) — cannot evaluate the gate; re-run (raise --max-wait). Do NOT infer state from log absence — verify directly: gh pr view <PR> --json state" >&2
        _deadline_exit
    fi

    return 0
}

_no_run_diagnosis() {
    local pr branch nowhead now row rid rhead rstatus rconc fix
    pr=${initial_url##*/pull/}
    fix="GH_REPO=$CHECK_CI_CACHE_REPO bash scripts/cr/retrigger-ci.sh $pr"
    now=$(pr_view --json headRefName,headRefOid --jq '[.headRefName, .headRefOid] | @tsv' 2>/dev/null) || return 0
    IFS=$'\t' read -r branch nowhead <<EOF
$now
EOF
    [ -n "$branch" ] || return 0
    if [ -n "$nowhead" ] && [ "$nowhead" != "$initial_head" ]; then
        echo "check-ci: PR $pr head moved from ${initial_head:0:8} to ${nowhead:0:8} while waiting — re-run check-ci on the new head before re-triggering" >&2
        return 0
    fi
    row=$(gh_read api "repos/$CHECK_CI_CACHE_REPO/actions/runs" -X GET -f branch="$branch" -f event=pull_request -F per_page=100 \
        --jq '[.workflow_runs[] | select((.path | test("/(ci|pr)[.]yml$")))] | sort_by(.created_at) | last // empty | [.id, .head_sha, .status, (.conclusion // "")] | @tsv' 2>/dev/null) || return 0
    if [ -z "$row" ]; then
        echo "check-ci: no run of the checks exists for PR $pr on branch $branch — the pull_request event fired none. Re-trigger it: $fix (closes and reopens the PR)" >&2
        return 0
    fi
    IFS=$'\t' read -r rid rhead rstatus rconc <<EOF
$row
EOF
    if [ "$rhead" != "$initial_head" ]; then
        echo "check-ci: the newest run of the checks (id $rid) is on an older head ${rhead:0:8}, not the pushed head ${initial_head:0:8} — the push fired no run. Re-trigger it: $fix (closes and reopens the PR)" >&2
    else
        echo "check-ci: the newest run of the checks (id $rid) is on this head but is ${rconc:-$rstatus} and registered no checks. If it was cancelled, re-trigger it: $fix (closes and reopens the PR)" >&2
    fi
}

initial_pr=$(GH_READ_QUIET=1 pr_view --json url,reviewDecision,headRefOid,baseRefName --jq '[.url, (if (.reviewDecision // "") == "" then "null" else .reviewDecision end), .headRefOid, .baseRefName] | @tsv' 2>&1) || {
    if [ -n "$CHECK_CI_REFUSED" ] && [ -s "$CHECK_CI_REFUSED" ]; then
        echo "check-ci: the PR was not read, GitHub refused it — cannot evaluate: $initial_pr" >&2
    else
        echo "check-ci: cannot resolve the PR — cannot evaluate: $initial_pr" >&2
    fi
    exit 2
}
IFS=$'\t' read -r initial_url initial_decision initial_head initial_base <<EOF
$initial_pr
EOF
case "$initial_url" in
    https://github.com/*/pull/*) ;;
    *) echo "check-ci: cannot resolve the PR — cannot evaluate; re-run" >&2; exit 2 ;;
esac
if [ -z "$initial_head" ] || [ -z "$initial_base" ] || [ -z "$initial_decision" ]; then
    echo "check-ci: incomplete PR startup snapshot — cannot evaluate; re-run" >&2; exit 2
fi
initial_review=1
export CHECK_CI_CACHE_REPO="${initial_url#https://github.com/}"
CHECK_CI_CACHE_REPO="${CHECK_CI_CACHE_REPO%/pull/*}"

if [ "$THREADS_ONLY" -eq 0 ]; then
    if [ "${WORKER_SESSION_JIRA_STATUS:-1}" != "0" ]; then
        # shellcheck source=scripts/lib/ticket-status.sh
        # shellcheck disable=SC1091
        . "$(dirname "$0")/lib/ticket-status.sh"
        pr_title=$(pr_view --json title --jq .title 2>/dev/null) || pr_title=""
        jira_tb=$(. "$(dirname "$0")/lib/timeout-bin.sh" >/dev/null 2>&1; printf '%s' "${_TIMEOUT_BIN:-}")
        if [ -n "$jira_tb" ] && jira_key=$(ticket_key_from_title "$pr_title"); then
            _ticket_event() {
                "$jira_tb" -k 5 30 bash "${TICKET_STATUS_FUNNEL:-$(dirname "$0")/handover/chief-kit/worker-jira-status.sh}" \
                    "$jira_key" --event "$1" --pr "${initial_url##*/pull/}" --head "$initial_head" \
                    ${CHECK_CI_CACHE_REPO:+--repo "$CHECK_CI_CACHE_REPO"} >/dev/null 2>&1 || true
            }
            # shellcheck disable=SC2329  # invoked by the EXIT trap
            _verdict_then_event() {
                local rc=$?
                _check_ci_exit "$rc"
                echo "check-ci: verdict exit=$rc"
                _ticket_event ci-exit
                exit "$rc"
            }
            _ticket_event ci-start
            trap _verdict_then_event EXIT
        fi
    fi
    start=$SECONDS
    cache_head=""
    if [ "$CACHE_ON" -eq 1 ]; then
        cache_head="$initial_head"
        if [ -z "$cache_head" ] || ! cic_init "$selector" "$cache_head"; then CACHE_ON=0; fi
    fi
    while :; do
        if [ "$CACHE_ON" -eq 1 ]; then
            if _cic_get_bounded "$CACHE_TTL"; then
                err=""; rc=0
                [ -n "$CIC_ROWS" ] || { err="no checks reported"; rc=1; }
            else
                err="$CIC_ERR"; rc=1
                [ -n "$err" ] || err="cannot read the PR's checks"
            fi
        else
            err=$(GH_READ_QUIET=1 pr_checks 2>&1 >/dev/null)
            rc=$?
        fi
        if [ "$rc" -eq 0 ] || [ "$rc" -eq 8 ]; then break; fi
        if [ -z "$err" ]; then break; fi
        if printf '%s' "$err" | grep -i 'no pull requests found' >/dev/null; then
            echo "check-ci: $err" >&2
            exit 2
        fi
        if [ "$NO_WAIT" -eq 1 ] && printf '%s' "$err" | grep -F 'API budget low' >/dev/null; then _no_wait_pending "GitHub API budget low, so the one-shot read did not wait for the reset"; fi
        if ! printf '%s' "$err" | grep -i 'no checks reported' >/dev/null; then
            if ghb_is_rate_limited "$err"; then
                _rl_recover && continue
                _refused_note graphql
            fi
            echo "check-ci: gh pr checks failed — cannot evaluate the gate: $err" >&2
            exit 2
        fi
        if [ "$NO_WAIT" -eq 1 ]; then _no_wait_pending "no checks registered yet"; fi
        _grace_deadline "no checks registered yet"
        if [ $((SECONDS - start)) -ge "$GRACE" ]; then
            echo "check-ci: no checks registered within ${GRACE}s — is CI configured for this branch, or did the push land?" >&2
            _no_run_diagnosis
            exit 2
        fi
        "$CHECK_CI_SLEEP_CMD" "$(_poll_secs)"
    done

    head0="$initial_head"
    if [ -z "$head0" ]; then
        echo "check-ci: cannot read the PR head SHA — cannot bind the verdict; re-run" >&2
        exit 2
    fi
    if [ "$CACHE_ON" -eq 1 ] && [ "$head0" != "$cache_head" ]; then CACHE_ON=0; fi

fi

ctx="checks green but "
[ "$THREADS_ONLY" -eq 1 ] && ctx=""
pr_url="$initial_url"
case "$pr_url" in
    https://github.com/*/pull/*) ;;
    *)
        echo "check-ci: ${ctx}cannot resolve the PR (gh pr view gave '${pr_url:-nothing}') — re-run, or verify with gh pr view" >&2
        exit 2 ;;
esac
num=${pr_url##*/}
nwo=${pr_url#https://github.com/}
owner=${nwo%%/*}
repo_rest=${nwo#*/}
repo=${repo_rest%%/*}

review_state_gate() {
    local decision unresolved cursor pages sent_cursor page page_count has_next page_advisory advisory_total=0
    local fields=isResolved filter='.data.repository.pullRequest.reviewThreads | "\([.nodes[] | select(.isResolved | not)] | length) \(.pageInfo.hasNextPage) \(.pageInfo.endCursor)"'
    if [ "$CODERABBIT_ADVISORY" = 1 ]; then
        fields='isResolved comments(first:1){nodes{author{__typename ... on Bot{databaseId}}}}'
        # shellcheck disable=SC2016
        filter='.data.repository.pullRequest.reviewThreads | [.nodes[] | select(.isResolved | not)] as $open
            | "\($open | length) \(.pageInfo.hasNextPage) \(.pageInfo.endCursor) \([$open[] | .comments.nodes[0].author | select(.__typename == "Bot" and .databaseId == 136622811)] | length)"'
    fi
    if [ "$initial_review" = 1 ]; then
        decision="$initial_url|$initial_decision"
        initial_review=0
    else
        decision=$(pr_view --json url,reviewDecision --jq '"\(.url)|\(.reviewDecision)"' 2>/dev/null)
    fi
    case "$decision" in
        https://github.com/*/pull/*"|"*) decision=${decision##*|} ;;
        *)
            echo "check-ci: ${ctx}could not refresh the PR review decision (gh pr view gave '${decision:-nothing}') — re-run" >&2
            exit 2 ;;
    esac
    if [ "$decision" = "CHANGES_REQUESTED" ]; then
        echo "check-ci: ${ctx}a review requests changes on this PR — address it (and resolve its threads), then re-run" >&2
        exit 3
    fi

    unresolved=0
    cursor=""
    pages=0
    while :; do
        pages=$((pages + 1))
        if [ "$pages" -gt 50 ]; then
            echo "check-ci: ${ctx}the review-thread query did not terminate within 50 pages (cursor cycle?) — check threads manually on PR #$num" >&2
            exit 2
        fi
        sent_cursor="$cursor"
        set -- -f o="$owner" -f r="$repo" -F n="$num"
        [ -n "$cursor" ] && set -- "$@" -f c="$cursor"
        # shellcheck disable=SC2016  # $o/$r/$n/$c are GraphQL variables — literal on purpose
        page=$(gh_read api graphql \
            -f query='query($o:String!,$r:String!,$n:Int!,$c:String){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100,after:$c){pageInfo{hasNextPage endCursor} nodes{'"$fields"'}}}}}' \
            "$@" \
            --jq "$filter" 2>/dev/null) || page=""
        read -r page_count has_next cursor page_advisory <<< "$page"
        case "$page_count" in
            ''|*[!0-9]*)
                if _rl_recover; then pages=$((pages - 1)); cursor="$sent_cursor"; continue; fi
                echo "check-ci: ${ctx}the review-thread query failed — re-run, or check threads manually on PR #$num" >&2
                exit 2 ;;
        esac
        case "$has_next" in
            true|false) ;;
            *)
                echo "check-ci: ${ctx}the review-thread query returned a malformed page (hasNextPage='$has_next') — re-run, or check threads manually on PR #$num" >&2
                exit 2 ;;
        esac
        if [ "$has_next" = "true" ] && { [ -z "$cursor" ] || [ "$cursor" = "null" ]; }; then
            echo "check-ci: ${ctx}the review-thread query returned a malformed page (hasNextPage=true with no cursor) — re-run, or check threads manually on PR #$num" >&2
            exit 2
        fi
        if [ "$has_next" = "true" ] && [ "$cursor" = "$sent_cursor" ]; then
            echo "check-ci: ${ctx}the review-thread query returned a malformed page (cursor did not advance) — re-run, or check threads manually on PR #$num" >&2
            exit 2
        fi
        if [ "$CODERABBIT_ADVISORY" = 1 ]; then
            case "$page_advisory" in ''|*[!0-9]*) echo "check-ci: malformed advisory thread count" >&2; exit 2 ;; esac
            if [ "$page_advisory" -gt "$page_count" ]; then echo "check-ci: inconsistent advisory thread count" >&2; exit 2; fi
            advisory_total=$((advisory_total + page_advisory))
        fi
        unresolved=$((unresolved + page_count))
        [ "$has_next" = "true" ] || break
    done
    if [ "$advisory_total" -gt 0 ]; then
        echo "check-ci: $advisory_total advisory CodeRabbit thread(s) open on PR #$num" >&2
        unresolved=$((unresolved - advisory_total))
    fi
    thread_summary="all review threads resolved"
    [ "$advisory_total" -eq 0 ] || thread_summary="all blocking review threads resolved"
    if [ "$unresolved" -gt 0 ]; then
        echo "check-ci: ${ctx}$unresolved unresolved review thread(s) on PR #$num — address each comment, resolve its thread, re-run" >&2
        exit 3
    fi
}

silent_resolved_gate() {
    [ "$CR_ARMED" -eq 1 ] && [ "$CODERABBIT_ADVISORY" != 1 ] || return 0
    local silent n
    if ! silent=$(silent_resolved_threads "$owner" "$repo" "$num" gh_read); then
        echo "check-ci: ${ctx}the resolved-thread reply query failed — re-run, or check threads manually on PR #$num" >&2
        exit 2
    fi
    n=${silent%%$'\n'*}
    [ "$n" != 0 ] || return 0
    echo "check-ci: ${ctx}$n resolved CodeRabbit thread(s) on PR #$num have no reply or an unanswered follow-up — answer each with plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --reason \"fixed <sha>|followup <KEY-n>|rejected <why>\", then re-run:" >&2
    printf '%s\n' "${silent#*$'\n'}" >&2
    exit 9
}

[ "$THREADS_ONLY" -eq 1 ] || required_gate 1
review_state_gate
silent_resolved_gate

cr_signal_gate() {
    [ "$CR_ARMED" -eq 1 ] || return 0

    local state
    state=$(cr_signal_state "$owner" "$repo" "$head0") || state=unreadable
    if [ "$state" = skipped ]; then
        local rl_desc
        rl_desc=$(cr_signal_description "$owner" "$repo" "$head0") || rl_desc=""
        if grep -qiE 'rate.?limit' <<< "$rl_desc"; then state=rate-limited; fi
    fi
    case "$state" in
        success) : ;;
        rate-limited)
            echo "check-ci: NOTE — CodeRabbit rate-limited on head $head0 of PR #$num: NO review at this head (not a review); best effort, not gating; thread + body-findings gates still apply. Re-request once when capacity returns: comment \`@coderabbitai review\` (costs 1 review; \`@coderabbitai rate limit\` is free and reports when)." >&2 ;;
        *)
            echo "check-ci: NOTE — CodeRabbit $state on head $head0 of PR #$num: best effort, not gating; thread + body-findings gates still apply." >&2 ;;
    esac
    local act
    if act=$(_cr_actionable) && [ "$act" -gt 0 ]; then
        echo "check-ci: CodeRabbit $state on head $head0 of PR #$num posted $act actionable comment(s): $act finding(s), not a clean pass; the thread gate below decides" >&2
    fi
    _cr_first_event || true
}

_cr_body_read() {
    local line rc tok _v
    line=$(cr_body_findings "$owner" "$repo" "$num" "$head0")
    rc=$?
    case "$rc" in
        0) ;;
        1)
            echo "check-ci: ${ctx}could not read CodeRabbit's review-body findings on head $head0 of PR #$num (query/parse failure) — cannot evaluate the gate; re-run" >&2
            exit 2 ;;
        2)
            echo "check-ci: ${ctx}CodeRabbit's review body on head $head0 of PR #$num shows a finding the parser cannot count (format drift) — cannot evaluate the gate; check the PR body manually" >&2
            exit 2 ;;
        *)
            echo "check-ci: ${ctx}cr-body-findings returned an unrecognized rc=$rc on PR #$num — cannot evaluate the gate; re-run" >&2
            exit 2 ;;
    esac

    _cbg_outside=""; _cbg_nitpick=""; _cbg_additional=""; _cbg_prior_outside=""; _cbg_head_reviews=""; _cbg_substantive=""
    for tok in $line; do
        case "$tok" in
            outside=*) _cbg_outside=${tok#outside=} ;;
            nitpick=*) _cbg_nitpick=${tok#nitpick=} ;;
            additional=*) _cbg_additional=${tok#additional=} ;;
            prior_outside=*) _cbg_prior_outside=${tok#prior_outside=} ;;
            head_reviews=*) _cbg_head_reviews=${tok#head_reviews=} ;;
            substantive=*) _cbg_substantive=${tok#substantive=} ;;
        esac
    done
    for _v in "$_cbg_outside" "$_cbg_nitpick" "$_cbg_additional" "$_cbg_prior_outside" "$_cbg_head_reviews" "$_cbg_substantive"; do
        case "$_v" in
            ''|*[!0-9]*)
                echo "check-ci: ${ctx}cr-body-findings returned an unparseable line ('$line') on PR #$num — cannot evaluate the gate; re-run" >&2
                exit 2 ;;
        esac
    done
}

cr_body_gate() {
    [ "$CR_ARMED" -eq 1 ] || return 0

    _cr_body_read

    if [ "$_cbg_prior_outside" -gt 0 ] && [ "$_cbg_substantive" -eq 0 ] && [ "$_cbg_outside" -eq 0 ]; then
        _cr_prior_outside_gate
    fi

    body_outside_note=""
    if [ "$_cbg_outside" -gt 0 ]; then
        _cr_outside_gate "$head0" "$_cbg_outside"
    fi

    body_nitpick="$_cbg_nitpick"
    body_additional="$_cbg_additional"
}

_cr_prior_outside_gate() {
    local heads ph gated=""
    heads=$(cr_body_prior_outside_heads "$owner" "$repo" "$num" "$head0") || {
        echo "check-ci: ${ctx}could not resolve which prior heads carry CodeRabbit's outside-diff findings on PR #$num (query/parse failure) — cannot evaluate the gate; re-run" >&2
        exit 2
    }
    _cog_blocked=0
    while IFS= read -r ph; do
        [ -n "$ph" ] || continue
        _cr_outside_gate "$ph" "" defer
        gated="$gated $ph"
    done <<<"$heads"
    [ "$_cog_blocked" -eq 0 ] || exit 3
    if [ -n "$gated" ]; then
        echo "check-ci: NOTE — CodeRabbit posted no review at head $head0 of PR #$num; its outside-diff findings at prior head(s)$gated are all dispositioned (best effort: no wait, no re-trigger)" >&2
    fi
}

_cr_outside_gate() {
    local gate_head="$1" expected="$2" defer="${3:-}"
    local rows rc id sev file line title n_ok=0 n_all=0 c=0 i=0 s=0 msg="" q qf extra use_head0=0 dispositioned recipe_printed=0
    rows=$(cr_body_outside_findings "$owner" "$repo" "$num" "$gate_head")
    rc=$?
    case "$rc" in
        0) ;;
        1)
            echo "check-ci: ${ctx}could not read the outside-diff findings of CodeRabbit's review body on head $gate_head of PR #$num (query/parse failure) — cannot evaluate the gate; re-run" >&2
            exit 2 ;;
        2)
            if [ "$gate_head" != "$head0" ] && _cr_drift_body "$gate_head"; then
                if _cr_drift_ruled "$gate_head"; then
                    echo "check-ci: NOTE — CodeRabbit's review body $_cdr_body on prior head $gate_head of PR #$num shows format drift; the chief's disposition at head $head0 covers its outside-diff findings: $_cdr_out" >&2
                    return 0
                fi
                echo "check-ci: ${ctx}CodeRabbit's review body $_cdr_body on head $gate_head of PR #$num lists outside-diff findings the parser cannot fully read (format drift) — cannot evaluate the gate; check the PR body manually. The chief may record a disposition of each finding at this head ($_cdr_out):
      scripts/handover/chief-kit/cr-disposition.sh drift $num $head0 $gate_head --body $_cdr_body --source chief --finding <fixed@<sha>|disproved|follow-up:<KEY>> [--finding ...]" >&2
                exit 2
            fi
            echo "check-ci: ${ctx}CodeRabbit's review body on head $gate_head of PR #$num lists outside-diff findings the parser cannot fully read (format drift) — cannot evaluate the gate; check the PR body manually" >&2
            exit 2 ;;
        *)
            echo "check-ci: ${ctx}cr-body-findings returned an unrecognized rc=$rc on PR #$num — cannot evaluate the gate; re-run" >&2
            exit 2 ;;
    esac
    extra=""
    if [ "$gate_head" != "$head0" ]; then
        extra='   (or: --verdict fixed --reason "fixed in <sha>")'
        use_head0=1
    fi
    while IFS=$'\t' read -r id sev file line title; do
        [ -n "$id" ] || continue
        n_all=$((n_all + 1))
        if _cr_od_severity_blocks "$gate_head" "$id" "$sev" "$file" "$line"; then
            msg="$msg
  - $id [$sev] $file:$line — $title
$_cos_text"
            continue
        fi
        dispositioned=1
        if [ "$use_head0" -eq 1 ]; then
            cr_ledger_outside_dispositioned "$gate_head" "$id" "$file" "$line" "$head0" && dispositioned=0
        else
            cr_ledger_outside_dispositioned "$gate_head" "$id" "$file" "$line" && dispositioned=0
        fi
        if [ "$dispositioned" -eq 0 ]; then
            n_ok=$((n_ok + 1))
            case "$sev" in crit) c=$((c + 1)) ;; imp) i=$((i + 1)) ;; *) s=$((s + 1)) ;; esac
        else
            q=${title//\'/\'\\\'\'}
            qf=${file//\'/\'\\\'\'}
            recipe_printed=1
            if [ "$sev" = sug ]; then
                msg="$msg
  - $id [$sev] $file:$line — $title
      bash scripts/cr/ledger-append.sh finding --head $gate_head --branch <pr-branch> --model coderabbit-outside --id $id --severity $sev --file '$qf' --line '$line' --text '$q' --verdict deferred --deferred-to <TICKET> --fu-class polish --reason-code polish --reason \"<why>\"   (or: --verdict disproved --reason-code <code> --reason \"<why>\")"
            else
                msg="$msg
  - $id [$sev] $file:$line — $title
      bash scripts/cr/ledger-append.sh finding --head $gate_head --branch <pr-branch> --model coderabbit-outside --id $id --severity $sev --file '$qf' --line '$line' --text '$q' --verdict deferred --deferred-to <TICKET> --fu-class <escape|hardening|polish> [--fu-why <unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> when hardening] --reason-code <code> --reason \"<why>\"   (or: --verdict disproved --reason-code <code> --reason \"<why>\")$extra"
            fi
        fi
    done <<<"$rows"
    [ "$recipe_printed" -eq 0 ] || msg="$msg
  --reason-code <code>: a deferral takes scope-creep|pre-existing|duplicate|polish|post-cap, a disproof takes scope-creep|by-design|pre-existing|wrong|duplicate. A Suggestion is never recorded fixed alone: defer it, or escalate it with a signed amend --set severity=imp --reason <why> when it is a real fault."
    if [ -n "$expected" ] && [ "$n_all" -ne "$expected" ]; then
        echo "check-ci: ${ctx}CodeRabbit's review body on head $gate_head of PR #$num counts $expected outside-diff finding(s) but $n_all parsed out (format drift) — cannot evaluate the gate; check the PR body manually" >&2
        exit 2
    fi
    if [ "$n_ok" -lt "$n_all" ]; then
        local prefix=""
        if [ "$gate_head" != "$head0" ]; then
            prefix="this head $head0 carries no CodeRabbit review (best effort: nothing waits or re-triggers), so the gate reads the latest review at prior head $gate_head: "
        fi
        echo "check-ci: ${ctx}${prefix}CodeRabbit's review body reports $n_all outside-diff-range finding(s) on head $gate_head of PR #$num, $((n_all - n_ok)) not dispositioned — these carry no thread to resolve; address them, or record an explicit disposition at head $gate_head (deferred needs a tracked ticket AND a reason; a disposition never carries to a new head), then re-run:$msg" >&2
        if [ -n "$defer" ]; then _cog_blocked=1; return 0; fi
        exit 3
    fi
    body_outside_note=" (outside-diff dispositioned=$n_ok (crit=$c imp=$i sug=$s))"
}

_cr_shq() {
    case "$1" in
        *[!A-Za-z0-9._/@:+-]*) printf "'%s'" "${1//\'/\'\\\'\'}" ;;
        *) printf '%s' "$1" ;;
    esac
}

_cr_od_severity_blocks() {
    local gate_head="$1" id="$2" body_sev="$3" file="$4" line="$5" git_dir ledger out rc
    local kind rsev rhead rart rper rbr rverdict br cmd1 cmd2
    _cos_text=""
    git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || return 1
    ledger="$git_dir/cr-critic-scores.jsonl"
    [ -f "$ledger" ] || return 1
    out=$(LEDGER="$ledger" FULL_SHA="$gate_head" OD_ID="$id" OD_FILE="$file" OD_LINE="$line" BODY_SEV="$body_sev" AMEND_AUTH="$_CR_LEDGER_AMEND_AUTH" node -e '
const fs = require("fs"), cp = require("child_process"), e = process.env;
const auth = require(e.AMEND_AUTH);
const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
const HEX = "0123456789abcdef";
const isHex = (s) => s.length >= 7 && s.length <= 40 && s.split("").every((c) => HEX.indexOf(c) >= 0);
const resolve = (h) => {
  try {
    return cp.execFileSync("git", ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
      { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim() || null;
  } catch (_) { return null; }
};
const atHead = (h) => {
  h = String(h || "");
  if (e.FULL_SHA === h) return true;
  if (!isHex(h) || !e.FULL_SHA.startsWith(h)) return false;
  return resolve(h) === e.FULL_SHA;
};
const SEP = String.fromCharCode(31);
const norm = (s) => { s = String(s == null ? "" : s).trim().toLowerCase();
  return s === "critical" ? "crit" : s === "important" ? "imp" : s === "suggestion" ? "sug" : s; };
const amends = new Map();
for (const l of auth.filterLines(lines)) {
  let a; try { a = JSON.parse(l); } catch (_) { continue; }
  if (a.kind !== "amend" || !a.set || typeof a.set !== "object") continue;
  const k = [a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
  const set = Object.assign({}, a.set);
  const isRekey = set.rekey === true;
  delete set.head;
  if (!isRekey) { delete set.file; delete set.line; }
  amends.set(k, Object.assign({}, amends.get(k) || {}, set));
}
const rank = { mismatch: 3, defer: 2, agree: 1 };
let best = null;
for (const l of lines) {
  let o; try { o = JSON.parse(l); } catch (_) { continue; }
  if (o.kind !== "finding" || o.finding_id !== e.OD_ID) continue;
  const k = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
  const tokenMatches = (r) => String(r.file) === e.OD_FILE && String(r.line) === e.OD_LINE;
  const originalMatches = tokenMatches(o);
  const eff = amends.has(k) ? Object.assign({}, o, amends.get(k)) : o;
  if (!atHead(eff.head)) continue;
  if (!originalMatches && !tokenMatches(eff)) continue;
  const raised = norm(o.severity), effSev = norm(eff.severity), verdict = String(eff.verdict || "");
  let kind;
  if (raised === e.BODY_SEV) kind = "agree";
  else if (effSev === e.BODY_SEV) kind = e.BODY_SEV === "sug" && verdict === "fixed" ? "defer" : "agree";
  else kind = "mismatch";
  if (!best || rank[kind] > rank[best.kind]) {
    best = { kind, effSev, head: o.head, art: o.artifact || "diff", per: o.perspective || "off", br: o.branch || "", verdict };
  }
}
process.stdout.write(best ? [best.kind, best.effSev, best.head, best.art, best.per, best.br, best.verdict].join("\u001f") : "none");
' 2>&1)
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "check-ci: ${ctx}cannot read the CR ledger or its amend key to check the severity of outside-diff finding $id on PR #$num — cannot evaluate the gate: $out" >&2
        exit 2
    fi
    IFS=$'\037' read -r kind rsev rhead rart rper rbr rverdict <<<"$out"
    case "$kind" in mismatch | defer) ;; *) return 1 ;; esac
    br="$rbr"
    [ -n "$br" ] || br=$(pr_view --json headRefName --jq .headRefName 2>/dev/null) || br=""
    if [ -n "$br" ]; then br=$(_cr_shq "$br"); else br="<pr-branch>"; fi
    cmd1="bash scripts/cr/ledger-append.sh amend --head $rhead --branch $br --id $id --artifact $rart --perspective $rper --set severity=$body_sev --reason \"misrecorded: CodeRabbit's body says $body_sev\""
    cmd2="bash scripts/cr/ledger-append.sh amend --head $rhead --branch $br --id $id --artifact $rart --perspective $rper --set verdict=deferred --set deferred_to=<TICKET> --set fu_class=polish --set reason_code=polish --set class=unattributed --set 'reason=<why>' --reason \"Suggestion: deferred, not fixed\""
    if [ "$kind" = defer ]; then
        _cos_text="      SUGGESTION-DEFER $id: CodeRabbit's body says sug and the row is recorded fixed. A Suggestion is not recorded fixed alone - defer it:
      $cmd2"
    else
        _cos_text="      severity mismatch: $id is recorded $rsev, CodeRabbit's body says $body_sev. Correct it in place:
      $cmd1"
        if [ "$body_sev" = sug ] && [ "$rverdict" = fixed ]; then
            _cos_text="$_cos_text
      $cmd2"
        fi
    fi
    return 0
}

cr_parity_gate() {
    [ "$CR_ARMED" -eq 1 ] || return 0
    local since pages=0 cursor="" sent page first has_next rest line threads="" n_threads=0 filter
    local git_dir ledger out rc blocked=0 kind tid fid head br art per sev_t
    since=$(bash "$(cd "$(dirname "$0")" && pwd)/cr/cr-thread-recorder.sh" --parity-since 2>/dev/null) || since=""
    case "$since" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
        *)
            echo "check-ci: ${ctx}cannot read CR_PARITY_SINCE (cr-thread-recorder.sh --parity-since failed) — cannot evaluate the gate" >&2
            exit 2 ;;
    esac
    # shellcheck disable=SC2016  # $c is a jq variable — literal on purpose
    filter='.data.repository.pullRequest.reviewThreads | "PAGE \(.pageInfo.hasNextPage) \(.pageInfo.endCursor)", (.nodes[] | select(.isResolved) | select(.comments.nodes[0] != null) | .comments.nodes[0] as $c | select($c.author.__typename == "Bot" and $c.author.databaseId == 136622811 and $c.createdAt >= "'"$since"'") | "T \(.id)")'
    while :; do
        pages=$((pages + 1))
        if [ "$pages" -gt 50 ]; then
            echo "check-ci: ${ctx}the resolved-thread query did not terminate within 50 pages (cursor cycle?) — check threads manually on PR #$num" >&2
            exit 2
        fi
        sent="$cursor"
        set -- -f o="$owner" -f r="$repo" -F n="$num"
        [ -n "$cursor" ] && set -- "$@" -f c="$cursor"
        # shellcheck disable=SC2016  # $o/$r/$n/$c are GraphQL variables — literal on purpose
        page=$(gh_read api graphql \
            -f query='query($o:String!,$r:String!,$n:Int!,$c:String){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100,after:$c){pageInfo{hasNextPage endCursor} nodes{id isResolved comments(first:1){nodes{createdAt author{__typename ... on Bot{databaseId}}}}}}}}}' \
            "$@" --jq "$filter" 2>/dev/null) || page=""
        first=${page%%$'\n'*}
        case "$first" in
            "PAGE true "* | "PAGE false "*) ;;
            *)
                if _rl_recover; then pages=$((pages - 1)); cursor="$sent"; continue; fi
                echo "check-ci: ${ctx}the resolved-thread query failed — re-run, or check threads manually on PR #$num" >&2
                exit 2 ;;
        esac
        rest=${first#PAGE }
        has_next=${rest%% *}
        cursor=${rest#* }
        while IFS= read -r line; do
            case "$line" in "T "?*) threads="$threads${line#T }"$'\n'; n_threads=$((n_threads + 1)) ;; esac
        done <<<"$page"
        [ "$has_next" = true ] || break
        if [ -z "$cursor" ] || [ "$cursor" = null ] || [ "$cursor" = "$sent" ]; then
            echo "check-ci: ${ctx}the resolved-thread query returned a malformed page (cursor did not advance) — check threads manually on PR #$num" >&2
            exit 2
        fi
    done
    [ "$n_threads" -gt 0 ] || return 0
    git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || git_dir=""
    ledger="$git_dir/cr-critic-scores.jsonl"
    if [ -z "$git_dir" ] || [ ! -e "$ledger" ]; then
        echo "check-ci: NOTE — $n_threads resolved CodeRabbit thread(s) on PR #$num are newer than the parity date $since, but this checkout has no CR ledger ($ledger) to hold their dispositions; not gating" >&2
        return 0
    fi
    out=$(LEDGER="$ledger" THREADS="$threads" AMEND_AUTH="$_CR_LEDGER_AMEND_AUTH" node -e '
const fs = require("fs"), e = process.env;
const auth = require(e.AMEND_AUTH);
const want = e.THREADS.split("\n").filter(Boolean);
const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
const parsed = lines.map((l) => { try { return JSON.parse(l); } catch (_) { return null; } });
parsed.forEach((o, i) => {
  if (o !== null) return;
  for (const t of want) if (lines[i].includes(t)) { process.stderr.write("an unparseable ledger row names thread " + t + "\n"); process.exit(2); }
});
const kept = [];
for (const l of auth.filterLines(lines)) { try { kept.push(JSON.parse(l)); } catch (_) {} }
const SEP = String.fromCharCode(31);
const HANDLED = ["fixed", "disproved", "deferred"];
const out = [];
for (const t of want) {
  const rows = parsed.filter((o) => o && o.kind === "finding" && o.thread_id === t);
  if (!rows.length) { out.push(["UNREC", t].join(SEP)); continue; }
  let bad = null;
  for (const r of rows) {
    let v = "";
    for (const a of kept) {
      if (a.kind !== "amend" || !a.set || typeof a.set !== "object" || typeof a.set.verdict !== "string") continue;
      if (a.target_head !== r.head || a.finding_id !== r.finding_id) continue;
      if ((a.artifact || "diff") !== (r.artifact || "diff") || (a.perspective || "off") !== (r.perspective || "off")) continue;
      if (a.branch && a.branch !== r.branch) continue;
      v = a.set.verdict;
    }
    if (!HANDLED.includes(v)) { bad = r; break; }
  }
  if (bad) out.push(["UNDISP", t, bad.finding_id, bad.head, bad.branch || "", bad.artifact || "diff", bad.perspective || "off", String(bad.severity || "")].join(SEP));
}
process.stdout.write(out.join("\n"));
' 2>&1)
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "check-ci: ${ctx}cannot read the CR ledger or its amend key to check CodeRabbit thread dispositions on PR #$num — cannot evaluate the gate: $out" >&2
        exit 2
    fi
    while IFS=$'\037' read -r kind tid fid head br art per sev_t; do
        [ -n "$kind" ] || continue
        case "$kind" in
            UNREC)
                if [ "$CODERABBIT_ADVISORY" = 1 ]; then
                    echo "check-ci: NOTE — unrecorded CodeRabbit thread $tid on PR #$num (advisory mode: not blocking)" >&2
                else
                    echo "check-ci: ${ctx}unrecorded CodeRabbit thread $tid - run cr-thread-recorder.sh --open --pr $num" >&2
                    blocked=1
                fi ;;
            UNDISP)
                if [ "$CODERABBIT_ADVISORY" = 1 ]; then
                    echo "check-ci: NOTE — undispositioned CodeRabbit thread $tid on PR #$num (advisory mode: not blocking)" >&2
                    continue
                fi
                [ -n "$br" ] || br=$(pr_view --json headRefName --jq .headRefName 2>/dev/null) || br=""
                if [ -n "$br" ]; then br=$(_cr_shq "$br"); else br="<pr-branch>"; fi
                echo "check-ci: ${ctx}undispositioned CodeRabbit thread $tid on PR #$num - a resolved thread counts only once a signed amend on its ledger row sets the verdict. Record it, then re-run:" >&2
                if [ "$sev_t" != sug ]; then
                    echo "  bash scripts/cr/ledger-append.sh amend --head $head --branch $br --id $fid --artifact $art --perspective $per --set verdict=fixed --reason \"<why>\"" >&2
                fi
                echo "  bash scripts/cr/ledger-append.sh amend --head $head --branch $br --id $fid --artifact $art --perspective $per --set verdict=disproved --set reason_code=<by-design|wrong|pre-existing|duplicate|scope-creep> --reason \"<why>\"" >&2
                echo "  bash scripts/cr/ledger-append.sh amend --head $head --branch $br --id $fid --artifact $art --perspective $per --set verdict=deferred --set deferred_to=<TICKET> --set fu_class=<escape|hardening|polish> --set reason_code=<polish|scope-creep|pre-existing|duplicate|post-cap> --set class=unattributed --reason \"<why>\"" >&2
                blocked=1 ;;
        esac
    done <<<"$out"
    [ "$blocked" -eq 0 ] || exit 3
    return 0
}

_cr_drift_body() {
    local json uid
    _cdr_body=""
    uid=$(cr_signal_bot_id)
    json=$(_cbf_reviews_json "$owner" "$repo" "$num") || return 1
    _cdr_body=$(printf '%s' "$json" | jq -r --argjson uid "$uid" --arg head "$1" "$_CBF_JQ_DEFS$_CBF_JQ_SELECT | \$chosen" 2>/dev/null) || return 1
    [ -n "$_cdr_body" ] || return 1
    _cdr_body=$(printf '%s' "$_cdr_body" | _cbf_sha256_12) || { _cdr_body=""; return 1; }
    [ "${#_cdr_body}" -eq 12 ]
}

_cr_drift_ruled() {
    local common ledger branch row disp src attest mac want fid="cr-drift-$_cdr_body"
    _cdr_out=""
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { _cdr_out="no git dir, so no CR ledger"; return 1; }
    ledger="$common/cr-critic-scores.jsonl"
    [ -f "$ledger" ] || { _cdr_out="no CR ledger at $ledger"; return 1; }
    branch=$(pr_view --json headRefName -q .headRefName 2>/dev/null) || { _cdr_out="cannot read PR #$num's head branch"; return 1; }
    [ -n "$branch" ] || { _cdr_out="cannot read PR #$num's head branch"; return 1; }
    row=$(LEDGER="$ledger" BRANCH="$branch" PR="$num" SHA="$head0" PH="$1" ID="$fid" AMEND_AUTH="$_CR_LEDGER_AMEND_AUTH" node -e '
const fs=require("fs"),e=process.env;
const rows=[];
for(const l of fs.readFileSync(e.LEDGER,"utf8").split("\n")){ try{rows.push(JSON.parse(l))}catch{} }
let d=null;
for(const a of require(e.AMEND_AUTH).filterRows(rows)){
  if(!a||a.kind!=="amend"||!a.set||typeof a.set!=="object"||typeof a.set.disposition!=="string") continue;
  if(a.branch===e.BRANCH&&a.target_head===e.PH&&a.finding_id===e.ID&&a.pr===Number(e.PR)&&a.head===e.SHA) d=a;
}
if(d) console.log([d.set.disposition,d.source,(d.attest||[]).join(","),d.mac].map(x=>String(x||"-").replace(/[\t\n]/g," ")).join("\t"));
' 2>/dev/null) || { _cdr_out="cannot read the CR ledger at $ledger"; return 1; }
    [ -n "$row" ] || { _cdr_out="no chief drift record for PR #$num at head $head0 for the body $_cdr_body at $1"; return 1; }
    IFS=$'\t' read -r disp src attest mac <<<"$row"
    [ "$attest" != "-" ] || attest=""
    case "$src" in console:*) ;; *) _cdr_out="the drift record at head $head0 is not the chief's (source '$src')"; return 1 ;; esac
    case "$disp" in drift:?*) ;; *) _cdr_out="the drift record at head $head0 is not a drift disposition"; return 1 ;; esac
    want=$(. "$(cd "$(dirname "$0")" && pwd)/lib/go-gate.sh" && go_msg_mac himmel-disposition-v1 "$num|$head0|$branch|$fid|$1|$disp|$src|$attest") || want=""
    if [ -z "$want" ] || [ "$want" != "$mac" ]; then
        _cdr_out="the chief drift record at head $head0 carries no valid mac"; return 1
    fi
    local f fix ph anc
    while IFS= read -r f; do
        case "$f" in fixed@*) ;; *) continue ;; esac
        fix=${f#fixed@}
        case "$fix" in ''|*[!0-9a-f]*) _cdr_out="the chief drift record names a bad fixed sha '$f'"; return 1 ;; esac
        fix=$(git rev-parse --verify --quiet "$fix^{commit}") || { _cdr_out="fixed sha in '$f' does not resolve here"; return 1; }
        anc=1
        [ "$fix" = "$1" ] && anc=0
        if [ "$anc" -ne 0 ] && ph=$(git rev-parse --verify --quiet "$1^{commit}"); then
            git merge-base --is-ancestor "$fix" "$ph" 2>/dev/null; anc=$?
        fi
        case "$anc" in
            0) _cdr_out="fixed sha in '$f' is not after the drifted head $1"; return 1 ;;
            1) ;;
            *) _cdr_out="cannot tell whether the fixed sha in '$f' is after $1 (git merge-base exit $anc)"; return 1 ;;
        esac
        git merge-base --is-ancestor "$fix" "$head0" 2>/dev/null || { _cdr_out="fixed sha in '$f' is not on head $head0"; return 1; }
    done <<<"$(printf '%s\n' "${disp#drift:}" | tr ',' '\n')"
    _cdr_out="${disp#drift:} ($src)"
}

_cbg_note() {
    printf '%s' "${body_outside_note:-}"
    if [ "${body_nitpick:-0}" -gt 0 ] || [ "${body_additional:-0}" -gt 0 ]; then
        printf ' (CodeRabbit body: nitpick=%s additional=%s, non-blocking)' "${body_nitpick:-0}" "${body_additional:-0}"
    fi
}

merge_state_gate() {
    local row state mhead="" start=$SECONDS tries=0 max_tries runs rev
    max_tries=$(( GRACE / (POLL > 0 ? POLL : 1) + 1 ))
    while :; do
        state=""
        if row=$(pr_view --json headRefOid,mergeStateStatus --jq '"\(.headRefOid) \(.mergeStateStatus)"' 2>/dev/null); then
            case "$row" in *" "*) mhead=${row%% *}; state=${row#* } ;; esac
        fi
        if [ -n "$state" ] && [ "$mhead" != "$head0" ]; then
            echo "check-ci: GitHub's merge state is for head ${mhead}, not the watched ${head0} — the PR moved; re-run" >&2
            exit 2
        fi
        case "$state" in CLEAN|HAS_HOOKS|UNSTABLE) return 0 ;; esac
        if [ "$state" = BLOCKED ] && [ -n "$EXCEPT_CTX" ] && _except_ctx_not_green; then return 0; fi
        tries=$((tries + 1))
        _grace_deadline "GitHub's merge state is '${state:-unreadable}'"
        if [ $((SECONDS - start)) -ge "$GRACE" ] || [ "$tries" -ge "$max_tries" ]; then break; fi
        "$CHECK_CI_SLEEP_CMD" "$(_poll_secs)"
    done
    case "$state" in
        BLOCKED|BEHIND|DIRTY|DRAFT)
            runs=$(gh_read api "repos/$owner/$repo/commits/$head0/check-runs?per_page=100" --paginate \
                --jq '.check_runs[] | select(.conclusion != "success" and .conclusion != "neutral" and .conclusion != "skipped") | "\(.name) \(.conclusion // .status)"' 2>/dev/null | sort -u | paste -sd, - | sed 's/,/, /g')
            rev=""
            case "${initial_decision:-}" in REVIEW_REQUIRED|CHANGES_REQUESTED) rev=" When the watch started, a review was owed: reviewDecision=$initial_decision." ;; esac
            echo "check-ci: every gate passed but GitHub's mergeStateStatus=$state at ${head0} blocks merging this PR (no merge was tried). Non-passing check runs on this head: ${runs:-none found}.${rev} GitHub's state is the verdict (exit 6)" >&2
            exit 6 ;;
        "")
            echo "check-ci: could not read GitHub's mergeStateStatus within ${GRACE}s — cannot evaluate; re-run" >&2
            exit 2 ;;
        *)
            if [ "$NO_WAIT" -eq 1 ] && [ "$state" = UNKNOWN ]; then _no_wait_pending "GitHub has not computed the merge state yet"; fi
            echo "check-ci: GitHub's mergeStateStatus is still '$state' after ${GRACE}s — not computed or not recognized; cannot evaluate, re-run" >&2
            exit 2 ;;
    esac
}

if [ "$THREADS_ONLY" -eq 1 ]; then
    if [ "$CR_ARMED" -eq 1 ]; then
        head0="$initial_head"
        if [ -z "$head0" ]; then
            echo "check-ci: cannot read the PR head SHA — cannot bind the verdict; re-run" >&2
            exit 2
        fi
        cr_signal_gate

        review_state_gate
        silent_resolved_gate

        cr_parity_gate

        cr_body_gate

        head1=$(pr_view --json headRefOid --jq .headRefOid 2>/dev/null)
        if [ "$head1" != "$head0" ]; then
            echo "check-ci: PR head moved during the run (${head0} → ${head1:-unreadable}) — checks certified a different commit; re-run" >&2
            exit 2
        fi
    fi
    _not_gating_report
    echo "check-ci: $thread_summary (PR #$num)$(_cbg_note)"
    exit 0
fi

no_wait_round() {
    local rows failed pend t=$SECONDS ttl=$DECIDE_TTL
    [ "$SETTLE_FLAG" -eq 0 ] || ttl=0
    rows=$(pr_rows "$ttl") || { echo "check-ci: --no-wait: the structured check read failed — cannot evaluate the gate; re-run" >&2; exit 2; }
    echo "check-ci: no-wait look took $((SECONDS - t))s" >&2
    [ -n "$rows" ] || _no_wait_pending "no checks reported"
    failed=$(printf '%s\n' "$rows" | awk -F'\t' '$1 == "fail" { c++ } END { print c + 0 }')
    if [ "$failed" -gt 0 ]; then
        echo "check-ci: no-wait state=red"
        red_exit 1 0
    fi
    pend=$(printf '%s\n' "$rows" | awk -F'\t' 'tolower($2) != "coderabbit" && $1 != "pass" && $1 != "skipping" && $1 != "fail" && $1 != "cancel" && NF { n++; names = names (n > 1 ? ", " : "") $2 } END { if (n) print n " pending (" names ")" }')
    [ -z "$pend" ] || _no_wait_pending "$pend"
}

if [ "$NO_WAIT" -eq 1 ]; then no_wait_round; else watch_round; fi

if [ "$SETTLE" -gt 0 ]; then
    settle_for=$SETTLE
    if [ "$MAX_WAIT" -gt 0 ]; then
        settle_left=$(_budget_left)
        [ "$settle_for" -gt "$settle_left" ] && settle_for=$settle_left
    fi
    [ "$settle_for" -gt 0 ] && "$CHECK_CI_SLEEP_CMD" "$settle_for"
    if [ "$settle_for" -lt "$SETTLE" ]; then
        echo "check-ci: DEADLINE-PENDING — the ${MAX_WAIT}s --max-wait deadline left only ${settle_for}s of the ${SETTLE}s settle window; not certifying an incomplete check set (not an error, re-invoke)" >&2
        _deadline_exit
    fi
    if [ "$NO_WAIT" -eq 1 ]; then no_wait_round; else watch_round; fi
fi

required_gate 0

cr_signal_gate

review_state_gate

silent_resolved_gate

cr_parity_gate

cr_body_gate

merge_state_gate

head1=$(pr_view --json headRefOid --jq .headRefOid 2>/dev/null)
if [ "$head1" != "$head0" ]; then
    echo "check-ci: PR head moved during the run (${head0} → ${head1:-unreadable}) — checks certified a different commit; re-run" >&2
    exit 2
fi

_not_gating_report
[ "$NO_WAIT" -ne 1 ] || echo "check-ci: no-wait state=green"
echo "check-ci: all checks green + $thread_summary (PR #$num @ $head0)$(_cbg_note)"
exit 0
