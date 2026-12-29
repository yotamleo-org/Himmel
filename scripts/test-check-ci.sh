#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Tests for scripts/check-ci.sh.
#
# Hermetic: `gh` is a PATH stub whose behavior is driven by GH_STUB_MODE +
# counter files; CHECK_CI_POLL_INTERVAL=0 removes the grace-window sleeps,
# CHECK_CI_SETTLE=0 disables the settle round unless a case opts in, and the
# escalation wait defaults to 0 so ordinary bounded-loop cases never sleep.
# Never talks to GitHub.
#
# no case may consume real wall clock waiting on a simulated poll —
# CHECK_CI_SLEEP_CMD=: neutralizes check-ci.sh's three sleeps — and no case may
# run unbounded: each is wrapped in `timeout` (CHECK_CI_CASE_TIMEOUT, default
# 600s), so a stuck case FAILS with its number instead of hanging the suite.
#
# Cases:
#   1.  no PR for branch                     → rc 2, stderr echoes gh error
#   2.  "no checks reported" twice, then registered + watch green,
#       0 unresolved threads                 → rc 0
#   3.  checks registered, watch red         → rc 1, FAILED + fast-red hint
#   4.  checks never register, --grace 0     → rc 2, "no checks registered"
#   5.  unknown option                       → rc 64, usage, verdict line
#   5b. --help                               → rc 0, usage, no verdict line
#   5c. `--pr <n>` (the real-world mistake)  → rc 64 + verdict; a genuine
#       cannot-evaluate (case 1/4) still rc 2 — the false-positive control
#   (1/2/3/11 additionally assert exactly one exact-match
#   "check-ci: verdict exit=N" line)
#   6.  --grace non-numeric                  → rc 64
#   7.  two positional selectors             → rc 64
#   8.  selector is passed through to gh as an exact token
#   9.  settle round catches a late red (green watch 1, red watch 2) → rc 1
#   10. settle round green twice             → rc 0, exactly 2 watch calls
#   11. checks green, 2 unresolved threads   → rc 3
#   12. checks green, thread query fails     → rc 2 (fail-closed gate)
#   13. non-numeric CHECK_CI_POLL_INTERVAL   → warns, falls back, still runs
#   14. --settle non-numeric                 → rc 64
#   15. --threads-only + unresolved threads  → rc 3, and NO gh pr checks calls
#   16. unresolved thread on page TWO        → rc 3 (pagination)
#   17. probe gh error (auth/network)        → rc 2, never a fake red
#   18. PR head moves during the run         → rc 2 (verdict bound to head SHA)
#   19. CHANGES_REQUESTED review             → rc 3
#   20. gh error mid-watch (auth/network)    → rc 2, never a fake red (CR follow-up)
#   21. malformed hasNextPage (not true/false) → rc 2 (CR follow-up)
#   22. hasNextPage true with empty/null cursor → rc 2 (CR follow-up)
#   23. cursor repeats with hasNextPage=true → rc 2 on query two, no infinite loop (CR follow-up)
#   24. non-adjacent A→B→A cursor cycle      → rc 2 via the 50-page cap (codex follow-up)
#   25. watch exits non-1 with empty stderr  → rc 2, only gh rc 1 is a red check (CR follow-up)
#   26. watch rc 1 but zero checks in the fail bucket → rc 2 (structured red confirm, codex)
#   39. a posted prior-head outside-diff finding still blocks (operator
#       ruling 2026-09-21: best effort covers ABSENCE only, not a posted
#       finding) → rc 3; dispositioned at the governing prior head → rc 0
#   39e-39h. TWO prior heads carry findings: every prior head
#       governs; the newer one never masks the older → rc 3 until each is
#       dispositioned at the head that raised it, then rc 0
#   43. zero head reviews, no prior finding → rc 0 (PR #1321 benign shape)
#   89. "Review completed" + a PR-wide review present → rc 0 (no false block)
#
#   retired --escalate, review_freshness_gate's stale-anchor
#   escalation, the review-object-absent panel-carry gate (exit 4), and the
#   PR-wide-review-freshness gate — CodeRabbit's status/review state is
#   advisory-only now (thread + body-findings gates still certify the merge).
#   The former cases 44-52, 77-93 and 3152-a/b/c/d all exercised that removed
#   machinery and are gone, not renumbered; see cases 27-34f, 3360d, 3360e,
#   39, 39b, 39c below for their replacements.
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK

export CHECK_CI_CACHE=0

_NO_READ_TOKEN_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/check-ci-noread.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
: > "$_NO_READ_TOKEN_ROOT/.env"
export GH_READ_ENV_ROOT="$_NO_READ_TOKEN_ROOT" HIMMEL_SECRETS_KEYRING=off
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/check-ci.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$SCRIPT_DIR/lib/timeout-bin.sh"

PASS=0; FAIL=0; COUNT=0; STUBDIR=""

# shellcheck disable=SC2329,SC2317
cleanup() {
    rm -f "$SCRIPT_DIR/check-ci.mutant.$$.sh" 2>/dev/null || true
    if [ -n "$_NO_READ_TOKEN_ROOT" ] && [ -d "$_NO_READ_TOKEN_ROOT" ]; then rm -rf "$_NO_READ_TOKEN_ROOT" 2>/dev/null || true; fi
    if [ -n "$STUBDIR" ] && [ -d "$STUBDIR" ]; then rm -rf "$STUBDIR" 2>/dev/null || true; fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

STUBDIR=$(mktemp -d) || { echo "FATAL: mktemp -d failed"; exit 1; }
if [ -z "$STUBDIR" ] || [ ! -d "$STUBDIR" ]; then echo "FATAL: no stub dir"; exit 1; fi
export READY_CHECK_FAIL_LEDGER="$STUBDIR/ci-failures.jsonl"
cat > "$STUBDIR/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "api -i user" ] && [ "${GH_STUB_MAIN_SPENT:-}${GH_STUB_CLASSIC_ADMIN_ONLY:-}" = 11 ]; then printf '\n{"id":%s}\n' "$([ -n "${GH_TOKEN:-}" ] && echo 2 || echo 1)"; exit 0; fi
# gh stub for test-check-ci.sh — checks behavior via GH_STUB_MODE, probe/watch/
# api/review/comment counters via GH_STUB_COUNT / GH_STUB_WATCH / GH_STUB_API /
# GH_STUB_STATUSES / GH_STUB_REVIEWS / GH_STUB_FRESHNESS_READS /
# GH_STUB_COMMENTS files, escalation-claim state via GH_STUB_CLAIMS (posted
# claims, replayed by later comment lists) + GH_STUB_MARKERS (claims a previous
# invocation left behind: "seed:<id>:<attempt>" always listed,
# "race:<id>:<attempt>" listed only once this run posted a claim),
# unresolved-thread count via
# GH_STUB_THREADS ("fail" makes the graphql call
# error; "paged" puts the unresolved thread on page two). graphql pages are
# echoed in the script's parsed shape: "<count> <hasNextPage> <endCursor>".
# Args are logged to GH_STUB_ARGS.
echo "$*" >> "$GH_STUB_ARGS"
# GH_STUB_TOKLOG records which token each call carried; GH_STUB_MAIN_SPENT=1
# makes every call on any token but the fixture read token fail as a spent main token.
if [ "${GH_TOKEN:-}" = ghp_CHECKCIREADTOKEN ]; then _tok=read; else _tok=main; fi
[ -z "${GH_STUB_TOKLOG:-}" ] || printf '%s %s\n' "$_tok" "$*" >> "$GH_STUB_TOKLOG"
if [ "${GH_STUB_MAIN_SPENT:-}" = 1 ] && [ "$_tok" = main ]; then
    echo "gh: HTTP 403: API rate limit exceeded for user" >&2
    exit 1
fi
if [ "${GH_STUB_MAIN_SPENT:-}" = until-watch ] && [ "$_tok" = main ] && [ ! -f "$(dirname "$0")/watch-ran" ]; then
    echo "gh: HTTP 403: API rate limit exceeded for user" >&2
    exit 1
fi
if [ "${GH_STUB_READFAIL:-}" = auth ] && [ "$_tok" = read ]; then
    echo "gh: HTTP 401: Bad credentials" >&2
    exit 1
fi
if [ "${1:-}" = api ] && [ "${2:-}" = rate_limit ] && [ -n "${GH_STUB_RL_BUDGET:-}" ]; then echo "$GH_STUB_RL_BUDGET"; exit 0; fi
if [ "${1:-}" = api ] && [ "${2:-}" = -i ] && [ "${3:-}" = graphql ] && [ -n "${GH_STUB_GQL_REMAINING:-}" ]; then
    printf 'HTTP/2 200\nx-ratelimit-limit: 5000\nx-ratelimit-remaining: %s\nx-ratelimit-reset: %s\n' "$GH_STUB_GQL_REMAINING" "${GH_STUB_GQL_RESET:-0}"
    exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = rate_limit ]; then echo "${GH_STUB_RL_REMAINING:-5000}"; exit 0; fi
if [ "${1:-}" = api ] && [ "${2:-}" = -i ] && [ "${3:-}" = user ]; then
    case "${GH_STUB_CORE:-}" in
        out) if [ ! -s "$(dirname "$0")/sleepcount" ]; then
                printf 'X-Ratelimit-Remaining: 0\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 6))"; exit 1
            fi ;;
        main-far) if [ "$_tok" = main ]; then
                printf 'X-Ratelimit-Remaining: 0\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 3000))"; exit 1
            fi ;;
        main-out) if [ "$_tok" = main ] && [ ! -s "$(dirname "$0")/sleepcount" ]; then
                printf 'X-Ratelimit-Remaining: 0\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 6))"; exit 1
            fi ;;
        out-far) printf 'X-Ratelimit-Remaining: 0\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 3000))"; exit 1 ;;
    esac
    printf 'X-Ratelimit-Remaining: 4000\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 3600))"; exit 0
fi
# the value of the --jq flag among the args ("" if none).
_jq_arg() { while [ $# -gt 0 ]; do if [ "$1" = "--jq" ]; then printf '%s' "${2:-}"; return; fi; shift; done; }
# the check rows now: GH_STUB_CHECKS, or GH_STUB_CHECKS_AFTER once the except-ctx watch has run for a second
_checks_now() {
    local d t; d=$(dirname "$0")
    if [ -n "${GH_STUB_CHECKS_AFTER:-}" ] && [ -f "$d/watch-started" ]; then
        t=$(cat "$d/watch-started")
        if [ $(( $(date +%s) - t )) -ge 1 ]; then printf '%s' "$GH_STUB_CHECKS_AFTER"; return; fi
    fi
    printf '%s' "${GH_STUB_CHECKS:-pass:unit-tests}"
}
cmd="${1:-}"
# the GraphQL budget probe (`gh api -i graphql`, lib/gh-graphql-budget.sh)
# when GH_STUB_RL_PROBE names a counter file. Call 1 (the startup preflight) spends
# 4 real seconds and reports a healthy budget; every later call (_rl_recover)
# reports it exhausted with the reset 6 s away.
if [ -n "${GH_STUB_QUOTA:-}" ]; then
    if [ "$cmd" = "api" ] && [ "${2:-}" = "-i" ]; then
        _qn=$(grep -c '^api -i graphql' "$GH_STUB_ARGS" 2>/dev/null)
        _qr=0; _qs=$(($(date +%s) + 3000))
        case "$GH_STUB_QUOTA" in
            low-far) _qr=150 ;;
            out-far) ;;
            after1-*)
                if [ "${_qn:-0}" -le 1 ]; then _qr=4000; _qs=$(($(date +%s) + 3600))
                else
                    case "$GH_STUB_QUOTA" in
                        after1-past) _qs=$(($(date +%s) - 3600)) ;;
                        after1-absent) _qs="" ;;
                        after1-absurd) _qs=4102444800 ;;
                    esac
                fi ;;
            *) _qr=4000 ;;
        esac
        printf 'X-Ratelimit-Remaining: %s\n' "$_qr"
        [ -z "$_qs" ] || printf 'X-Ratelimit-Reset: %s\n' "$_qs"
        [ "$_qr" -ge 200 ] && exit 0
        exit 1
    fi
    case "$GH_STUB_QUOTA" in
        pr-view)
            if [ "$cmd" = "pr" ] && [ "${2:-}" = "view" ]; then
                echo "GraphQL: API rate limit already exceeded for user ID 88616986." >&2; exit 1
            fi ;;
        pr-view-stall)
            if [ "$cmd" = "pr" ] && [ "${2:-}" = "view" ]; then exec sleep 30; fi ;;
        after1-*)
            if [ "$cmd" = "pr" ] && [ "${2:-}" = "checks" ]; then
                echo "GraphQL: API rate limit exceeded for user ID 1." >&2; exit 1
            fi ;;
    esac
fi
if [ "$cmd" = "api" ] && [ -n "${GH_STUB_RL_PROBE:-}" ] && [ "${2:-}" = "-i" ]; then
    rp=$(cat "$GH_STUB_RL_PROBE" 2>/dev/null); rp=${rp:-0}
    echo $((rp+1)) > "$GH_STUB_RL_PROBE"
    if [ "$rp" -eq 0 ]; then sleep 4; printf 'X-Ratelimit-Remaining: 4000\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 3600))"; exit 0; fi
    printf 'X-Ratelimit-Remaining: 0\nX-Ratelimit-Reset: %s\n' "$(($(date +%s) + 6))"
    exit 1
fi
if [ "$cmd" = "run" ] && [ "${2:-}" = "download" ]; then
    _p=""; _d=""
    while [ $# -gt 0 ]; do case "$1" in -D) _d="${2:-}" ;; -p) _p="${2:-}" ;; esac; shift; done
    case "$_p" in
        js-suite-manifest-*)
            [ -n "${GH_STUB_JS_MANIFEST:-}" ] || { echo "no valid artifacts found to download" >&2; exit 1; }
            mkdir -p "$_d/js-suite-manifest-bun-suites" && printf '%b' "$GH_STUB_JS_MANIFEST" > "$_d/js-suite-manifest-bun-suites/manifest-js-bun-suites.txt" ;;
        *)
            [ -n "${GH_STUB_MANIFEST:-}" ] || { echo "no valid artifacts found to download" >&2; exit 1; }
            mkdir -p "$_d/shell-unit-manifest-ubuntu-latest-shard1" && printf '%b' "$GH_STUB_MANIFEST" > "$_d/shell-unit-manifest-ubuntu-latest-shard1/manifest-shard1.txt" ;;
    esac
    exit 0
fi
if [ "$cmd" = "api" ]; then
    case " $* " in
        *" --paginate repos/octo/demo/pulls/42/files "*)
            case "${GH_STUB_FILES:-README.md}" in
                fail) echo "files boom" >&2; exit 1 ;;
                malformed) echo '{not-json' ;;
                truncated) jq -nc '[{filename:"README.md",status:"modified"}]' ;;
                renamed:*)
                    rename_spec=${GH_STUB_FILES#renamed:}
                    previous=${rename_spec%%:*}
                    filename=${rename_spec#*:}
                    jq -nc --arg filename "$filename" --arg previous "$previous" \
                        '[{filename:$filename,status:"renamed",previous_filename:$previous}]' ;;
                *) jq -nc --arg filename "${GH_STUB_FILES:-README.md}" '[{filename:$filename,status:"modified"}]' ;;
            esac
            exit 0 ;;
    esac
    case "${2:-}" in
        repos/octo/demo/actions/runs/777) echo "${GH_STUB_RUN_HEAD:-sha1}"; exit 0 ;;
        # the EFFECTIVE required-check set. Rulesets (rules/branches)
        # and classic protection are two separate endpoints; the default is "no
        # rule at all" so every pre-3381 case keeps its verdict untouched.
        repos/octo/demo/rules/branches/main)
            case "${GH_STUB_RULES:-none}" in
                # Like every stub here, this emits the shape AFTER check-ci's --jq
                # (one required context per line), not the raw ruleset JSON.
                none) : ;;
                fail) echo "HTTP 500: rules boom" >&2; exit 1 ;;
                denied) echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1 ;;
                ratelimit) echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1 ;;
                ratelimit-core)
                    if [ ! -s "$(dirname "$0")/sleepcount" ]; then echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1; fi
                    echo unit-tests ;;
                ratelimit-n:*)
                    _rl=${GH_STUB_RULES#ratelimit-n:}
                    _rn=$(wc -l < "$(dirname "$0")/rules-reads" | tr -d ' ')
                    echo x >> "$(dirname "$0")/rules-reads"
                    if [ "$_rn" -lt "${_rl%%:*}" ]; then echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1; fi
                    printf '%s\n' "${_rl#*:}" | tr ',' '\n' ;;
                req:*) printf '%s\n' "${GH_STUB_RULES#req:}" | tr ',' '\n' ;;
                # a RAW ruleset payload run through the --jq expression
                # check-ci.sh actually passed, so a producer id the script's own
                # expression drops stays dropped here too.
                json:*) printf '%s' "${GH_STUB_RULES#json:}" | jq -r "$(_jq_arg "$@")" ;;
            esac
            exit 0 ;;
        repos/octo/demo/branches/main/protection/required_status_checks)
            # GitHub answers this endpoint only for an admin token: the read-only token is refused.
            if [ "${GH_STUB_CLASSIC_ADMIN_ONLY:-}" = 1 ] && [ "$_tok" = read ]; then
                echo "gh: Must have admin rights to Repository. (HTTP 403)" >&2; exit 1
            fi
            case "${GH_STUB_CLASSIC:-none}" in
                none) echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
                fail) echo "gh: Must have admin rights to Repository. (HTTP 403)" >&2; exit 1 ;;
                ctx:*) printf '%s\n' "${GH_STUB_CLASSIC#ctx:}" | tr ',' '\n' ;;
                json:*) printf '%s' "${GH_STUB_CLASSIC#json:}" | jq -r "$(_jq_arg "$@")" ;;
            esac
            exit 0 ;;
        repos/octo/demo/actions/runs)
            case " $* " in
                *" -X GET -f branch=feat/x -f event=pull_request "*) : ;;
                *) echo "runs lookup missing its method or filter fields" >&2; exit 1 ;;
            esac
            case "${GH_STUB_RUNS:-none}" in
                none) : ;;
                json:*) printf '%s' "${GH_STUB_RUNS#json:}" | jq -r "$(_jq_arg "$@")"; exit $? ;;
            esac
            exit 0 ;;
        repos/octo/demo/commits/${GH_STUB_HEAD_SHA:-sha1}/check-runs*)
            # the producer read. Raw check-runs JSON through the real
            # --jq expression; "fail" is an unreadable read; anything else keeps the
            # old empty payload every pre-3385 caller sees.
            if [ -n "${GH_STUB_PRODUCERS_SEQ:-}" ]; then
                _pn=$(cat "$(dirname "$0")/producers-seq-count" 2>/dev/null); _pn=$(( ${_pn:-0} + 1 ))
                echo "$_pn" > "$(dirname "$0")/producers-seq-count"
                while [ "$_pn" -gt 1 ] && [ ! -f "$GH_STUB_PRODUCERS_SEQ/$_pn.json" ]; do _pn=$((_pn - 1)); done
                jq -r "$(_jq_arg "$@")" < "$GH_STUB_PRODUCERS_SEQ/$_pn.json"; exit $?
            fi
            case "${GH_STUB_PRODUCERS:-none}" in
                fail) echo "HTTP 500: check-runs boom" >&2; exit 1 ;;
                ratelimit) echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1 ;;
                # real `gh api --jq` propagates a jq error() as gh's own
                # non-zero exit — the stub must too, or a null-id fixture can never
                # exercise the caller's producers-unreadable path.
                json:*) printf '%s' "${GH_STUB_PRODUCERS#json:}" | jq -r "$(_jq_arg "$@")"; exit $? ;;
                *) echo '{"check_runs":[]}' ;;
            esac
            exit 0 ;;
        repos/octo/demo/commits/${GH_STUB_HEAD_SHA:-sha1}/status\?*)
            # the combined-status read that names which contexts are
            # published as commit STATUSES. Raw combined-status JSON through the real
            # --jq expression; "fail" is an unreadable read; none = no status at all.
            case "${GH_STUB_STATUSCTX:-none}" in
                fail) echo "HTTP 500: status boom" >&2; exit 1 ;;
                json:*) printf '%s' "${GH_STUB_STATUSCTX#json:}" | jq -r "$(_jq_arg "$@")" ;;
            esac
            exit 0 ;;
        # CodeRabbit's REAL shape: a commit STATUS on the head SHA, carrying
        # creator identity. The list endpoint is newest-first.
        # 136622811 = coderabbitai[bot].
        repos/octo/demo/commits/${GH_STUB_HEAD_SHA:-sha1}/statuses*)
            case "$GH_STUB_MODE" in
                cr-absent)      echo '[]' ;;
                cr-pending)     echo '[{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:08:46Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-failure)     echo '[{"context":"CodeRabbit","state":"failure","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-spoofed)     echo '[{"context":"CodeRabbit","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":999999,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-query-error) echo "statuses boom" >&2; exit 1 ;;
                # the REAL payload a repo with automatic reviews
                # disabled gets on every untriggered PR. state=success, and the
                # refusal lives ONLY in .description — which this reader used to
                # drop, making a declined review byte-identical to a clean one.
                cr-skipped)     echo '[{"context":"CodeRabbit","state":"success","description":"Review skipped: automatic reviews are disabled","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-desc-error)
                    s=$(cat "$GH_STUB_STATUSES" 2>/dev/null)
                    s=${s:-0}
                    echo $((s+1)) > "$GH_STUB_STATUSES"
                    if [ "$s" -eq 0 ]; then
                        echo '[{"context":"CodeRabbit","state":"success","description":"Review skipped: automatic reviews are disabled","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]'
                    else
                        echo "statuses boom" >&2; exit 1
                    fi ;;
                # The positive control for the pair: the SAME state with a real
                # review. Without it the skip assertion could be satisfied by
                # breaking `success` outright, which would pass while making the
                # gate useless — the parent lesson's instance #6, in this suite.
                cr-completed)   echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # glm-1: a COMPLETED review whose wording merely CONTAINS
                # skip-ish words. The first cut of the skip regex carried a bare
                # `no review` alternative, which matches this and would have
                # blocked a clean merge — a false positive fails toward RED and
                # cannot be cleared by re-running, unlike a false negative which
                # merely restores the old behaviour. Pins the regex to
                # unambiguous phrasings.
                cr-nearmiss)    echo '[{"context":"CodeRabbit","state":"success","description":"No review changes requested","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # the REAL payload observed on PR #1456 @ 46358386
                # on 2026-07-28 when CodeRabbit declined for rate limiting.
                # state=success again, refusal again only in .description — and
                # this wording matched NONE of the deny-list
                # alternatives, so it classified as a clean success and check-ci
                # printed "all checks green" + "verdict exit=0" on a head that
                # had no review at all.
                cr-ratelimited) echo '[{"context":"CodeRabbit","state":"success","description":"Review rate limited","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # rate-limit wording on a state that is NOT success: only a skipped
                # success is named rate-limited, a failure stays a failure.
                cr-failure-ratelimited) echo '[{"context":"CodeRabbit","state":"failure","description":"Review rate limited","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # a wording NOBODY has enumerated, in either list.
                # Under the old deny-list this passed as clean by default; under
                # the allow-list it fails CLOSED. This is the structural point of
                # the inversion — it asserts behaviour on the UNKNOWN case, which
                # is the one that keeps producing incidents.
                cr-unknownword) echo '[{"context":"CodeRabbit","state":"success","description":"Review deferred for reasons we have never seen","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # jq's test() is an UNANCHORED
                # search, so an unanchored allow-list SUBSTRING-matches this
                # description ("No review completed" contains "review
                # completed") and would read as a clean success — reopening
                # the exact hole an earlier change exists to close. Pins that the
                # built-in default is anchored so only an EXACT allow-listed
                # description passes.
                cr-substrmatch) echo '[{"context":"CodeRabbit","state":"success","description":"No review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # a state=success whose description is MISSING, null
                # or EMPTY. CodeRabbit has never been observed to emit these (24
                # sampled real payloads all carried one), so the gate must not
                # certify them on the strength of an absent field — they read
                # as skipped, exactly like an unenumerated wording.
                cr-nodesc)      echo '[{"context":"CodeRabbit","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-nulldesc)    echo '[{"context":"CodeRabbit","state":"success","description":null,"created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                cr-emptydesc)   echo '[{"context":"CodeRabbit","state":"success","description":"","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
                # A full page with no CodeRabbit on it: indeterminate, not
                # absent — the verdict may be on page two (coderabbit-2).
                cr-paged)       jq -nc '[range(100) | {context: "ci/ctx\(.)", state: "success", created_at: "2026-07-16T19:10:05Z", creator: {id: 1, login: "ci", type: "Bot"}}]' ;;
                # body-* modes: CodeRabbit CONCLUDED success on this head
                # (default case below already covers it); only the reviews
                # fixture below differs per mode.
                *)              echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
            esac
            exit 0 ;;
        # CodeRabbit's review-BODY findings — a separate
        # endpoint from the commit status above; head-independent (the real
        # API lists every review on the PR, filtering by commit_id is the
        # reader's job). Default '[]' (no review posted yet) keeps every
        # UNRELATED case above reaching this point rc-0/all-zero, so their
        # assertions stay exactly as they were before this gate existed.
        repos/octo/demo/pulls/42/reviews*)
            case "$GH_STUB_MODE" in
                body-outside) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"> **⚠️ Outside diff range comments (1)**\n> \n> `stub.sh:5`\n> _x_ | _🟡 Minor_ | _y_\n> \n> **A stub outside-diff finding.**"}]' ;;
                body-nitpick) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"Nitpick comments (1)"}]' ;;
                body-drift)   echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"Outside diff range comments were noted but the count did not survive a format change"}]' ;;
                # a REAL captured review body (fixture file), one substantive
                # bot review at the head — the per-finding outside-diff reader parses it.
                body-file)    jq -n --rawfile b "$GH_STUB_BODY_FILE" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"sha1",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b}]' ;;
                # a REAL captured review body at a PRIOR head
                # (shaOLD, not the certified sha1) — the governing-prior-head
                # gate reads this via cr_body_outside_findings called with
                # head=shaOLD.
                body-a2-file) jq -n --rawfile b "$GH_STUB_BODY_FILE" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b}]' ;;
                # TWO prior heads, each carrying its own REAL captured
                # review body — shaOLD (older, GH_STUB_BODY_FILE) and shaOLD2
                # (newer, GH_STUB_BODY_FILE2); nothing at the certified sha1.
                body-a3-file) jq -n --rawfile b "$GH_STUB_BODY_FILE" --rawfile c "$GH_STUB_BODY_FILE2" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b},{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD2",submitted_at:"2026-07-16T19:20:00Z",id:2,body:$c}]' ;;
                body-error)   echo "reviews boom" >&2; exit 1 ;;
                # Incremental-silent shape: a prior review carries outside-diff
                # findings while the concluded current head has no review object.
                body-a2)
                    echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"}]' ;;
                body-a2-sha)
                    jq -nc --arg c "$GH_STUB_PRIOR_SHA" --arg b "${GH_STUB_PRIOR_BODY:-Outside diff range comments (2)}" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:$c,body:$b}]' ;;
                body-a2-timeout|body-a2-postfail)
                    a=$(cat "$GH_STUB_REVIEWS" 2>/dev/null)
                    a=${a:-0}
                    echo $((a+1)) > "$GH_STUB_REVIEWS"
                    echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"}]' ;;
                # Escalation modes expose the same stale shape on the first read,
                # then a clean review object at sha1 on the bounded re-read.
                body-a2-escalate|body-a2-marker|body-a2-escalate-outside)
                    a=$(cat "$GH_STUB_REVIEWS" 2>/dev/null)
                    a=${a:-0}
                    echo $((a+1)) > "$GH_STUB_REVIEWS"
                    if [ "$a" -eq 0 ]; then
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"}]'
                    elif [ "$GH_STUB_MODE" = "body-a2-escalate-outside" ]; then
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"},{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"> **⚠️ Outside diff range comments (1)**\n> \n> `stub.sh:5`\n> _x_ | _🟡 Minor_ | _y_\n> \n> **A stub outside-diff finding.**"}]'
                    else
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"},{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"**Actionable comments posted: 0**"}]'
                    fi ;;
                # the escalation request lands, but the ONLY
                # thing that ever appears at the head is an EMPTY incremental
                # review object. That is review evidence at the head which is
                # NOT the requested full review — head_reviews>0 while
                # substantive==0 — so the poll must not accept it.
                # The SECOND invocation: the empty
                # review object from a prior escalation has PERSISTED at the
                # head, so it is present on the very first read of this run.
                # A2 must still fire — keying its entry on head_reviews made
                # this run skip escalation entirely and exit 0 on a review
                # that never arrived.
                body-a2-empty-persisted)
                    echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"},{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":""}]' ;;
                body-a2-escalate-empty)
                    a=$(cat "$GH_STUB_REVIEWS" 2>/dev/null)
                    a=${a:-0}
                    echo $((a+1)) > "$GH_STUB_REVIEWS"
                    if [ "$a" -eq 0 ]; then
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"}]'
                    else
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"},{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":""}]'
                    fi ;;
                # B2 starts with no head review and no prior body finding, so A2
                # stays dormant. The bounded re-read then exposes the full review.
                body-b2-escalate|body-b2-escalate-outside)
                    a=$(cat "$GH_STUB_REVIEWS" 2>/dev/null)
                    a=${a:-0}
                    echo $((a+1)) > "$GH_STUB_REVIEWS"
                    if [ "$a" -eq 0 ]; then
                        echo '[]'
                    elif [ "$GH_STUB_MODE" = "body-b2-escalate-outside" ]; then
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"> **⚠️ Outside diff range comments (1)**\n> \n> `stub.sh:5`\n> _x_ | _🟡 Minor_ | _y_\n> \n> **A stub outside-diff finding.**"}]'
                    else
                        echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":"**Actionable comments posted: 0**"}]'
                    fi ;;
                body-b2-timeout) echo '[]' ;;
                body-b2-head-review) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","body":""}]' ;;
                body-empty) echo '[]' ;;
                body-actionable) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"sha1","submitted_at":"2026-11-09T05:07:51Z","id":1,"body":"**Actionable comments posted: 3**"}]' ;;
                *)          echo '[]' ;;
            esac
            exit 0 ;;
        repos/octo/demo/issues/42/comments*)
            case " $* " in
                *" -f body="*)
                    # The full-review REQUEST fails while claims still succeed:
                    # the partial-failure shape case 93 pins.
                    if [ "$GH_STUB_MODE" = "body-a2-postfail" ]; then
                        case " $* " in
                            *"body=@coderabbitai"*) echo "comment post boom" >&2; exit 1 ;;
                        esac
                    fi
                    # ids ascend with the post order (as GitHub's
                    # do — that ordering IS the single-flight tie-break), and a
                    # posted CLAIM is remembered so a later list replays it.
                    c=$(cat "$GH_STUB_COMMENTS" 2>/dev/null)
                    c=${c:-0}
                    c=$((c+1))
                    echo "$c" > "$GH_STUB_COMMENTS"
                    for a in "$@"; do
                        case "$a" in
                            body=*himmel:cr-escalate:*) printf '%s %s\n' "$((1000+c))" "${a#body=}" >> "$GH_STUB_CLAIMS" ;;
                        esac
                    done
                    # --jq '.id' shape: the caller reads a bare number.
                    echo "$((1000+c))" ;;
                *)
                    # List shape after the caller's --jq: "<comment-id> <marker>".
                    # GH_STUB_MARKERS seeds markers a PREVIOUS invocation left
                    # behind: "seed:<id>:<attempt>" is always listed;
                    # "race:<id>:<attempt>" appears only once a claim has been
                    # posted in this run — a competing caller whose claim landed
                    # concurrently with ours and got the lower id.
                    if [ "$GH_STUB_MODE" = "body-a2-marker" ]; then
                        # The earlier marker: no attempt= field.
                        echo '900 <!-- himmel:cr-escalate:sha1 -->'
                    fi
                    oldifs=$IFS; IFS=,
                    for spec in ${GH_STUB_MARKERS:-}; do
                        [ -n "$spec" ] || continue
                        kind=${spec%%:*}; rest=${spec#*:}
                        mid=${rest%%:*}; att=${rest#*:}
                        if [ "$kind" = "race" ] && [ ! -s "$GH_STUB_CLAIMS" ]; then continue; fi
                        echo "$mid <!-- himmel:cr-escalate:sha1 attempt=$att -->"
                    done
                    IFS=$oldifs
                    if [ -s "$GH_STUB_CLAIMS" ]; then cat "$GH_STUB_CLAIMS"; fi ;;
            esac
            exit 0 ;;
        repos/octo/demo/issues/comments/*)
            # Claim rollback: DELETE of a single comment by id.
            exit 0 ;;
    esac
    # CodeRabbit's review-FRESHNESS query — a separate GraphQL
    # query from the reviewThreads one below (both are `gh api graphql`, so
    # this MUST be intercepted first on query text, before the GH_STUB_THREADS
    # fallthrough — the reviews query must not consume the GH_STUB_API
    # counters the thread-pagination modes use). Default 'fresh' (anchored to
    # sha1) keeps every UNRELATED case above reaching this point unaffected —
    # same "default keeps old assertions" convention as the body-findings
    # gate's default '[]'.
    #
    # Every BOT node carries a non-empty `body` and a non-zero
    # `comments.totalCount` on purpose: an earlier change taught the reader to DROP
    # empty review shells (`chat.auto_reply` and incremental passes mint
    # COMMENTED objects with neither), so a bodyless fixture classifies as
    # `none` no matter which oid it names — silently disarming both the
    # `fresh` default and every `stale` case here.
    case "$*" in
        *"reviews(last:"*)
            case "${GH_STUB_FRESHNESS:-fresh}" in
                fresh)    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"sha1"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}' ;;
                # a bot object AT the head that is a thread REPLY —
                # body empty, one inline comment. It survives the shell filter
                # (comments > 0) but delivers no verdict at the head.
                threadsonly) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"sha1"},"state":"COMMENTED","body":"","comments":{"totalCount":1}}]}}}}}' ;;
                stale)    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"shaOLD"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}' ;;
                staleflip)
                    a=$(cat "$GH_STUB_FRESHNESS_READS" 2>/dev/null)
                    a=${a:-0}
                    echo $((a+1)) > "$GH_STUB_FRESHNESS_READS"
                    if [ "$a" -eq 0 ]; then
                        echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"shaOLD"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}'
                    else
                        echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":2,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"sha1"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}'
                    fi ;;
                none)     echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"human","__typename":"User"},"commit":{"oid":"sha1"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}' ;;
                paged)    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":150,"nodes":[]}}}}}' ;;
                mybot)    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"mybot","__typename":"Bot"},"commit":{"oid":"sha1"},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}' ;;
                nulloid)  echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":null},"state":"COMMENTED","body":"fixture review body","comments":{"totalCount":1}}]}}}}}' ;;
                fail)     echo "reviews boom" >&2; exit 1 ;;
            esac
            exit 0 ;;
    esac
    case "$*" in
        *"lastComments:comments(last:5)"*)
            _sq=""; _sp=""
            for _sa in "$@"; do [ "$_sp" = "--jq" ] && _sq="$_sa"; _sp="$_sa"; done
            if [ "${GH_STUB_SILENT:-}" = fail ]; then echo "silent boom" >&2; exit 1; fi
            if [ -n "${GH_STUB_SILENT:-}" ] && [ -f "$GH_STUB_SILENT" ]; then jq -r "$_sq" "$GH_STUB_SILENT"; else echo "0 false null"; fi
            exit 0 ;;
        *"nodes{createdAt author{"*)
            _rq=""; _rp=""
            for _ra in "$@"; do [ "$_rp" = "--jq" ] && _rq="$_ra"; _rp="$_ra"; done
            if [ -n "${GH_STUB_RTHREADS:-}" ] && [ -f "$GH_STUB_RTHREADS" ]; then jq -r "$_rq" "$GH_STUB_RTHREADS"; else echo "PAGE false null"; fi
            exit 0 ;;
    esac
    if [ "${GH_STUB_THREADS:-0}" = "fail" ]; then echo "graphql boom" >&2; exit 1; fi
    if [ "${GH_STUB_THREADS:-0}" = "badnext" ]; then echo "0 banana cursor1"; exit 0; fi
    if [ "${GH_STUB_THREADS:-0}" = "nullcursor" ]; then echo "0 true null"; exit 0; fi
    if [ "${GH_STUB_THREADS:-0}" = "repeatcursor" ]; then echo "0 true cursor1"; exit 0; fi
    if [ "${GH_STUB_THREADS:-0}" = "cyclecursor" ]; then
        a=$(cat "$GH_STUB_API" 2>/dev/null)
        a=${a:-0}
        echo $((a+1)) > "$GH_STUB_API"
        # alternate cursorA / cursorB forever: A→B→A cycle, hasNextPage always true
        if [ $((a % 2)) -eq 0 ]; then echo "0 true cursorA"; else echo "0 true cursorB"; fi
        exit 0
    fi
    if [ "${GH_STUB_THREADS:-0}" = "latethread" ]; then
        # First thread query (pre-watch gate) is clean; every later query
        # (the post-watch re-verification) reports one unresolved thread —
        # a review comment that landed DURING the watch (codex-adv 980-r2).
        a=$(cat "$GH_STUB_API" 2>/dev/null)
        a=${a:-0}
        echo $((a+1)) > "$GH_STUB_API"
        if [ "$a" -eq 0 ]; then echo "0 false null"; else echo "1 false null"; fi
        exit 0
    fi
    if [ "${GH_STUB_THREADS:-0}" = "escalatethread" ]; then
        # The first thread snapshot is clean; every query from the second onward
        # (including the post-full-review re-check) reports the inline finding
        # escalation created - so the re-check observes it regardless of how
        # many queries the flow makes, not only when it lands on query >=3.
        a=$(cat "$GH_STUB_API" 2>/dev/null)
        a=${a:-0}
        echo $((a+1)) > "$GH_STUB_API"
        if [ "$a" -eq 0 ]; then echo "0 false null"; else echo "1 false null"; fi
        exit 0
    fi
    if [ "${GH_STUB_THREADS:-0}" = "paged" ]; then
        a=$(cat "$GH_STUB_API" 2>/dev/null)
        a=${a:-0}
        echo $((a+1)) > "$GH_STUB_API"
        if [ "$a" -eq 0 ]; then
            echo "0 true cursor1"
        else
            # page two is only valid when the caller sent page one's cursor
            case " $* " in
                *"cursor1"*) echo "1 false null" ;;
                *) echo "gh stub: page-two request missing cursor1" >&2; exit 99 ;;
            esac
        fi
        exit 0
    fi
    case "$*" in
        *"comments(first:1){nodes{author{__typename"*) echo "${GH_STUB_THREADS:-0} false null ${GH_STUB_THREADS:-0}"; exit 0 ;;
    esac
    echo "${GH_STUB_THREADS:-0} false null"; exit 0
fi
if [ "$cmd" = "pr" ] && [ "${2:-}" = "view" ]; then
    # a repo with no PR fails pr view too — keep the stub's no-pr mode honest
    if [ "$GH_STUB_MODE" = "no-pr" ]; then
        echo 'no pull requests found for branch "feat/x"' >&2; exit 1
    fi
    case " $* " in
        *"--json changedFiles"*)
            case "${GH_STUB_FILES:-README.md}" in
                fail) echo '{"changedFiles":1}' ;;
                malformed) echo '{"changedFiles":1}' ;;
                truncated) echo '{"changedFiles":101}' ;;
                *) echo '{"changedFiles":1}' ;;
            esac
            exit 0 ;;
        # the machine-generated-PR classifier's ONE probe. Emits
        # check-ci.sh's parsed shape: sentinel, author login, author is_bot,
        # file count, then one line per changed path. The DEFAULT (`none`) is a
        # deliberately ordinary human code PR, so every pre-2278 case in this
        # suite now runs the classifier for real and must be unaffected by it —
        # that is the byte-unchanged negative control, applied ~120 times.
        *"author,files"*)
            case "${GH_STUB_MPR:-none}" in
                none)       printf 'MPR_OK\noctocat\nfalse\n1\nREADME.md\n' ;;
                dependabot) printf 'MPR_OK\ndependabot[bot]\ntrue\n2\npackage.json\npackage-lock.json\n' ;;
                # A human account merely NAMED like the bot: is_bot is GitHub's
                # word, not the author's, so this must stay out of the class.
                dep-impostor) printf 'MPR_OK\ndependabot[bot]\nfalse\n1\nscripts/check-ci.sh\n' ;;
                graph)      printf 'MPR_OK\nyotamleo\nfalse\n2\ngraphify-out/graph.json\ngraphify-out/GRAPH_REPORT.md\n' ;;
                # only graph.json changed this
                # publish (GRAPH_REPORT.md came out byte-identical), so the PR
                # diff is ONE artifact path. Still the class.
                graph-single) printf 'MPR_OK\nyotamleo\nfalse\n1\ngraphify-out/graph.json\n' ;;
                # THE spoof control: the artifact pair PLUS one code path. One
                # path outside the two-element set ejects the PR from the class.
                graph-plus-code) printf 'MPR_OK\nyotamleo\nfalse\n3\ngraphify-out/graph.json\ngraphify-out/GRAPH_REPORT.md\nscripts/check-ci.sh\n' ;;
                # A file literally named `*`: the artifact paths must be the
                # case PATTERNS and the changed path the subject, never the
                # reverse, or one glob-named file matches the whole class.
                globname)   printf 'MPR_OK\nyotamleo\nfalse\n1\n*\n' ;;
                # An rc=0 probe that ADVERTISES
                # 3 files but was truncated after emitting only its two artifact
                # paths. Reading a partial file list as a complete one would
                # classify a code PR into the class.
                truncated)  printf 'MPR_OK\nyotamleo\nfalse\n3\ngraphify-out/graph.json\ngraphify-out/GRAPH_REPORT.md\n' ;;
                empty)      printf 'MPR_OK\nyotamleo\nfalse\n0\n' ;;
                garbage)    printf 'not-the-sentinel\ndependabot[bot]\ntrue\n0\n' ;;
                probe-fail) echo "author/files boom" >&2; exit 1 ;;
                *)          printf 'MPR_OK\noctocat\nfalse\n1\nREADME.md\n' ;;
            esac
            exit 0 ;;
        *"--json title"*) echo "${GH_STUB_TITLE:-}"; exit 0 ;;
        *"headRefName,headRefOid"*) printf 'feat/x\t%s\n' "${GH_STUB_NOWHEAD:-${GH_STUB_HEAD_SHA:-sha1}}"; exit 0 ;;
        *"--json headRefName "*) echo "feat/x"; exit 0 ;;
        *url,reviewDecision,headRefOid,baseRefName*)
            head=${GH_STUB_HEAD_SHA:-sha1}
            if [ "${GH_STUB_HEAD:-stable}" = moving ]; then
                h=$(cat "$GH_STUB_HEADC" 2>/dev/null); h=${h:-0}
                echo $((h+1)) > "$GH_STUB_HEADC"; head="sha$((h+1))"
            fi
            printf 'https://github.com/octo/demo/pull/42\t%s\t%s\tmain\n' "${GH_STUB_DECISION:-null}" "$head"
            exit 0 ;;
        *"baseRefName"*)
            if [ "${GH_STUB_RULES:-}" = baseratelimit ]; then echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1; fi
            echo "hint: if you need to wait for this pull request, use gh event listen --timeout 30m" >&2
            echo "main"; exit 0 ;;
        # GitHub's own merge verdict, in check-ci's parsed shape
        # "<head> <state>". GH_STUB_MERGE_STATE is a comma list consumed one
        # read at a time (the last value repeats); "fail" is an unreadable read.
        *"mergeStateStatus"*)
            n=$(cat "$GH_STUB_MSC" 2>/dev/null); n=${n:-0}; echo $((n+1)) > "$GH_STUB_MSC"
            IFS=, read -r -a _ms <<<"${GH_STUB_MERGE_STATE:-CLEAN}"
            i=$(( n < ${#_ms[@]} ? n : ${#_ms[@]} - 1 ))
            [ "${_ms[$i]}" = fail ] && { echo "HTTP 502: merge state boom" >&2; exit 1; }
            [ "${_ms[$i]}" = bare ] && { echo sha1; exit 0; }   # a row with no state field
            echo "${GH_STUB_MERGE_HEAD:-sha1} ${_ms[$i]}"
            exit 0 ;;
        *"headRefOid"*)
            if [ "${GH_STUB_HEAD:-stable}" = "moving" ]; then
                h=$(cat "$GH_STUB_HEADC" 2>/dev/null)
                h=${h:-0}
                echo $((h+1)) > "$GH_STUB_HEADC"
                echo "sha$((h+1))"
            else
                echo "${GH_STUB_HEAD_SHA:-sha1}"
            fi
            exit 0 ;;
        *) echo "https://github.com/octo/demo/pull/42|${GH_STUB_DECISION:-null}"; exit 0 ;;
    esac
fi
# remaining: gh pr checks ...
is_watch=0
case " $* " in *" --watch "*) is_watch=1; : > "$(dirname "$0")/watch-ran" ;; esac
# structured red confirm (--json bucket): the script's --jq yields a bare count
case " $* " in
    *" --json "*)
        # watch_decidable's probe is a DIFFERENT --json shape
        # (bucket,name) from the fail-bucket-count probe below — branch on the
        # field list before falling into the bare-count logic, or a blocking
        # mode's decidable check would get a bare number instead of its
        # "CHECKCI_OK\n<pending names>" shape.
        case " $* " in
            *"bucket,name"*)
                # the required gate's own row read ("<bucket><TAB><name>").
                # GH_STUB_CHECKS is a newline list of "<bucket>:<name>".
                case " $* " in
                    # the failed-job link read ("<name><TAB><link>").
                    *'\(.name)\t\(.link)'*) printf '%b' "${GH_STUB_FAILLINKS:-}"; exit 0 ;;
                    *'\(.bucket)\t\(.name)'*)
                        # late:<n>     first read lacks <n>, later reads carry it green
                        # flipfail:<n> first read has <n> pending, later reads carry it failed
                        # pendlate:<n> first read: another check pending and <n> absent (a job
                        #              held by needs:), later reads: all green incl. <n>
                        # pendstuck:<n> another check pending and <n> absent on every read
                        rq=$(cat "$(dirname "$0")/reqrows-count" 2>/dev/null); rq=${rq:-0}
                        echo $((rq+1)) > "$(dirname "$0")/reqrows-count"
                        case "${GH_STUB_CHECKS:-pass:unit-tests}" in
                            late:*) printf 'pass\tunit-tests\n'; [ "$rq" -eq 0 ] || printf 'pass\t%s\n' "${GH_STUB_CHECKS#late:}" ;;
                            pendlate:*) printf 'pass\tunit-tests\n'; if [ "$rq" -eq 0 ]; then printf 'pending\tshard-1\n'; else printf 'pass\tshard-1\npass\t%s\n' "${GH_STUB_CHECKS#pendlate:}"; fi ;;
                            pendstuck:*) printf 'pass\tunit-tests\npending\tshard-1\n' ;;
                            flipfail:*) if [ "$rq" -eq 0 ]; then printf 'pending\t%s\n' "${GH_STUB_CHECKS#flipfail:}"; else printf 'fail\t%s\n' "${GH_STUB_CHECKS#flipfail:}"; fi ;;
                            # turnfail/turnpend:<n> first read <n> green, later reads red/pending
                            # appears:<n> first read lacks <n>, later reads carry it pending
                            turnfail:*) printf 'pass\tunit-tests\n'; if [ "$rq" -eq 0 ]; then printf 'pass\t%s\n' "${GH_STUB_CHECKS#turnfail:}"; else printf 'fail\t%s\n' "${GH_STUB_CHECKS#turnfail:}"; fi ;;
                            turnpend:*) printf 'pass\tunit-tests\n'; if [ "$rq" -eq 0 ]; then printf 'pass\t%s\n' "${GH_STUB_CHECKS#turnpend:}"; else printf 'pending\t%s\n' "${GH_STUB_CHECKS#turnpend:}"; fi ;;
                            appears:*) printf 'pass\tunit-tests\n'; [ "$rq" -eq 0 ] || printf 'pending\t%s\n' "${GH_STUB_CHECKS#appears:}" ;;
                            *) printf '%s\n' "$(_checks_now)" | while IFS=: read -r b n; do printf '%s\t%s\n' "$b" "$n"; done ;;
                        esac
                        exit 0 ;;
                esac
                # _pending_checks_report's --jq is a DIFFERENT
                # shape over these SAME --json bucket,name fields —
                # "<count>\n<names>", no CHECKCI_OK sentinel — distinguished
                # here by its unique "length" substring (nested inside the
                # bucket,name match so the plain fail-bucket-count probe,
                # which also says "length" but never "bucket,name", is
                # untouched) so the WAITING/cannot-evaluate naming cases get
                # real pending-check data instead of watch_decidable's shape.
                case " $* " in
                    *"length"*)
                        case "$GH_STUB_MODE" in
                            blocking-cr-decidable) printf '1\nCodeRabbit\n' ;;
                            blocking-cr-substring) printf '1\ncoderabbit-extra\n' ;;
                            *) printf '1\nunit-tests\n' ;;
                        esac
                        exit 0 ;;
                esac
                case "$GH_STUB_MODE" in
                    blocking-cr-decidable) printf 'CHECKCI_OK\nCodeRabbit\n' ;;
                    # A pending check whose
                    # name merely CONTAINS "coderabbit" (not an exact match)
                    # must NOT be read as the ignorable rollup — proves
                    # watch_decidable's case is an exact match, not a glob.
                    blocking-cr-substring) printf 'CHECKCI_OK\ncoderabbit-extra\n' ;;
                    blocking-cap-pending|blocking-cap-red|blocking-long-pending) printf 'CHECKCI_OK\nunit-tests\n' ;;
                    # Every OTHER mode reports a still-pending NON-CodeRabbit
                    # check by default, so watch_decidable() reliably reads
                    # false and never races the backgrounded --watch job:
                    # every pre-existing mode's --watch arm exits fast on its
                    # own (none of them sleep), so the supervising loop's
                    # "kill -0" naturally sees it finish and takes the
                    # unmodified rc-handling path exactly as before this
                    # ticket — a decidable/cap-report default here would win
                    # that race unpredictably and short-circuit ~90 pre-
                    # existing assertions onto the bounded-stop path instead.
                    *) printf 'CHECKCI_OK\nunit-tests\n' ;;
                esac
                exit 0 ;;
        esac
        case "$GH_STUB_MODE" in
            zombie-late)
                # First checks --json probe (zombie other_pending snapshot)
                # sees 0; the settle re-probe (and later calls) see 1 late
                # arrival. Count only `pr checks … --json` lines — pr_view's
                # `--json headRefOid` calls land in the same args log.
                njson=$(grep -c "^pr checks .*--json" "$GH_STUB_ARGS" 2>/dev/null); njson=${njson:-1}
                if [ "$njson" -le 1 ]; then echo 0; else echo 1; fi ;;
            red-liar|zombie|zombie-young|zombie-no-status|zombie-status-error) echo 0 ;;
            # blocking-cr-decidable/blocking-cap-pending are GREEN
            # shapes (0 failed) — the cap/decidable path must not misread the
            # generic default (1 failed, meant for the red-confirm caller) as
            # a red verdict. blocking-cap-red is the one case that IS red.
            blocking-cr-decidable|blocking-cap-pending|blocking-cr-substring|blocking-cap-extend|green-then-slow|blocking-long-pending) echo 0 ;;
            blocking-cap-red) echo 1 ;;
            *) echo 1 ;;
        esac
        exit 0 ;;
esac
# the first plain `pr checks` call fails as a rate limit, once.
if [ -n "${GH_STUB_RL_ONCE:-}" ] && [ ! -e "$GH_STUB_RL_ONCE" ]; then
    : > "$GH_STUB_RL_ONCE"
    echo "GraphQL: API rate limit exceeded for user ID 1." >&2
    exit 1
fi
case "$GH_STUB_MODE" in
    no-pr)
        echo 'no pull requests found for branch "feat/x"' >&2; exit 1 ;;
    register-then-green)
        n=$(cat "$GH_STUB_COUNT" 2>/dev/null)
        n=${n:-0}
        echo $((n+1)) > "$GH_STUB_COUNT"
        if [ "$n" -lt 2 ]; then
            echo "no checks reported on the 'feat/x' branch" >&2; exit 1
        fi
        if [ "$is_watch" -eq 1 ]; then echo "All checks were successful"; exit 0; fi
        exit 8 ;;
    red)
        if [ "$is_watch" -eq 1 ]; then echo "X ci fail"; exit 1; fi
        exit 8 ;;
    probe-error)
        echo "HTTP 401: Bad credentials (https://api.github.com/graphql)" >&2; exit 1 ;;
    red-probe)
        if [ "$is_watch" -eq 1 ]; then echo "X ci fail"; exit 1; fi
        exit 1 ;;
    green-then-red)
        if [ "$is_watch" -eq 1 ]; then
            w=$(cat "$GH_STUB_WATCH" 2>/dev/null)
            w=${w:-0}
            echo $((w+1)) > "$GH_STUB_WATCH"
            if [ "$w" -eq 0 ]; then echo "All checks were successful"; exit 0; fi
            echo "X late check failed"; exit 1
        fi
        exit 8 ;;
    never-register)
        echo "no checks reported on the 'feat/x' branch" >&2; exit 1 ;;
    watch-pending)
        if [ "$is_watch" -eq 1 ]; then exit 8; fi
        exit 8 ;;
    red-liar)
        # rc 1 with EMPTY stdout+stderr — gh's generic failure masquerading as red
        if [ "$is_watch" -eq 1 ]; then exit 1; fi
        exit 8 ;;
    watch-error)
        if [ "$is_watch" -eq 1 ]; then echo "HTTP 401: Bad credentials (https://api.github.com/graphql)" >&2; exit 1; fi
        exit 8 ;;
    cr-absent|cr-pending|cr-failure|cr-spoofed|cr-query-error|cr-paged|cr-skipped|cr-desc-error|cr-completed|cr-nearmiss|cr-ratelimited|cr-failure-ratelimited|cr-unknownword|cr-substrmatch|cr-nodesc|cr-nulldesc|cr-emptydesc)
        # Checks are GREEN and threads are clean in every one of these — the
        # verdict must turn entirely on CodeRabbit's status.
        if [ "$is_watch" -eq 1 ]; then echo "All checks were successful"; exit 0; fi
        exit 0 ;;
    body-outside|body-file|body-a2-file|body-a3-file|body-nitpick|body-drift|body-error|body-a2|body-a2-sha|body-empty|body-a2-escalate|body-a2-marker|body-a2-timeout|body-a2-escalate-outside|body-b2-escalate|body-b2-escalate-outside|body-b2-timeout|body-b2-head-review|body-a2-escalate-empty|body-a2-empty-persisted|body-a2-postfail|body-actionable)
        # Checks GREEN, threads clean, CodeRabbit CONCLUDED (default statuses
        # fixture) in every one of these — the verdict must turn entirely on
        # the review-BODY findings gate.
        if [ "$is_watch" -eq 1 ]; then echo "All checks were successful"; exit 0; fi
        exit 0 ;;
    # blocking modes — the --watch arm sleeps a BOUNDED few
    # seconds so a supervision bug cannot hang the suite; check-ci.sh's own
    # background+decidable/cap logic is expected to kill it well before that
    # sleep completes. The plain (non-watch, non-json) probe just says
    # "pending" (rc 8), the same convention every other mode uses to clear
    # the grace loop on its first try.
    blocking-cr-decidable)
        if [ "$is_watch" -eq 1 ]; then sleep 3; echo "All checks were successful"; exit 0; fi
        exit 8 ;;
    blocking-cap-pending)
        # case 104: record this stub's own pid (colocated with the
        # stub itself, same idiom as counting-sleep above — $STUBDIR is not in
        # this process's env) so the test can confirm it actually dies when
        # check-ci.sh stops the watch early, instead of being left orphaned.
        # kill -0 on that pid is NOT proof of death — this
        # very ticket establishes kill -0 succeeds on a killed-but-unreaped
        # zombie too, so case 104 also drops a SEPARATE marker file right
        # after the sleep (the natural-completion side effect an orphaned
        # process would still produce); the test asserts that marker never
        # appears, which a zombie's lingering process-table entry cannot fake.
        if [ "$is_watch" -eq 1 ]; then
            echo $$ > "$(dirname "$0")/watch-pid"
            sleep "${GH_STUB_CAP_SLEEP:-3}"
            touch "$(dirname "$0")/completed-naturally"
            echo "All checks were successful"; exit 0
        fi
        exit 8 ;;
    blocking-cr-substring)
        if [ "$is_watch" -eq 1 ]; then sleep 3; echo "All checks were successful"; exit 0; fi
        exit 8 ;;
    blocking-cap-red)
        if [ "$is_watch" -eq 1 ]; then sleep 3; echo "X ci fail"; exit 1; fi
        exit 8 ;;
    blocking-long-pending)
        # a check pending far past any deadline the suite asks
        # for — the watch outlives the cap AND the extension, so check-ci
        # must reach its own deadline arithmetic to stop it.
        if [ "$is_watch" -eq 1 ]; then sleep 30; echo "All checks were successful"; exit 0; fi
        exit 8 ;;
    blocking-cap-extend)
        # The first wait runs past the cap exactly like blocking-cap-
        # pending (a healthy shard still mid-run); the second — check-ci.sh's
        # one-time extension — resolves green immediately, the same shape a
        # real slow-but-healthy shard finishing during the extra --max-wait
        # window would produce.
        if [ "$is_watch" -eq 1 ]; then
            w=$(cat "$GH_STUB_WATCH" 2>/dev/null); w=${w:-0}
            echo $((w+1)) > "$GH_STUB_WATCH"
            if [ "$w" -eq 0 ]; then sleep 8; fi
            echo "All checks were successful"; exit 0
        fi
        exit 8 ;;
    except-ctx)
        # a watch that behaves like gh's: with --fail-fast it returns on the first red row; without it
        # it waits until every row has settled and exits 1 when any check failed. A pending row holds
        # it for GH_STUB_EXC_SLEEP seconds (default 3), then the rows are read again.
        if [ "$is_watch" -eq 1 ]; then
            d=$(dirname "$0")
            [ -f "$d/watch-started" ] || date +%s > "$d/watch-started"
            ff=0; case " $* " in *" --fail-fast "*) ff=1 ;; esac
            rows=$(_checks_now)
            if [ "$ff" -eq 1 ] && grep -q '^fail:' <<<"$rows"; then sed -n 's/^fail:/X /p' <<<"$rows"; exit 1; fi
            if grep -q '^pending:' <<<"$rows"; then sleep "${GH_STUB_EXC_SLEEP:-3}"; rows=$(_checks_now); fi
            if grep -q '^fail:' <<<"$rows"; then sed -n 's/^fail:/X /p' <<<"$rows"; exit 1; fi
            echo "All checks were successful"; exit 0
        fi
        exit 8 ;;
    green-then-slow)
        # the first watch is instantly green (the settle path is then
        # taken); every later watch runs past any cap the suite sets.
        if [ "$is_watch" -eq 1 ]; then
            w=$(cat "$GH_STUB_WATCH" 2>/dev/null); w=${w:-0}
            echo $((w+1)) > "$GH_STUB_WATCH"
            if [ "$w" -ge 1 ]; then
                sleep 8
                touch "$(dirname "$0")/completed-naturally"
            fi
            echo "All checks were successful"; exit 0
        fi
        exit 8 ;;
    *)
        echo "gh stub: unknown GH_STUB_MODE '$GH_STUB_MODE'" >&2; exit 99 ;;
esac
EOF
chmod +x "$STUBDIR/gh" || { echo "FATAL: chmod on gh stub failed"; exit 1; }
[ -x "$STUBDIR/gh" ] || { echo "FATAL: gh stub not executable"; exit 1; }

cat > "$STUBDIR/counting-sleep" <<'EOF'
#!/usr/bin/env bash
echo x >> "$(dirname "$0")/sleepcount"
exec sleep "$1"
EOF
cat > "$STUBDIR/arg-sleep" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$(dirname "$0")/sleepargs"
EOF
cat > "$STUBDIR/rec-sleep" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${1:-0}" >> "${REC_SLEEP_LOG:?}"
EOF
cat > "$STUBDIR/rec-real-sleep" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${1:-0}" >> "${REC_SLEEP_LOG:?}"
exec sleep "${1:-0}"
EOF
cat > "$STUBDIR/fake-clock.sh" <<'EOF'
unset BASH_ENV SECONDS
SECONDS=0
fake_nap() {
    if [ -n "${wpid:-}" ]; then wait "$wpid"; return 0; fi
    echo "$1" >> "$FAKE_NAPS"
    SECONDS=$((SECONDS + ${FAKE_NAP_STEP:-$1}))
}
recorded_nap() {
    rec-real-sleep "$1"
    SECONDS=$((SECONDS + $1))
}
shared_watch_nap() {
    if [ -n "${wpid:-}" ] && [ "$SECONDS" -eq 0 ]; then wait "$wpid"; return 0; fi
    recorded_nap "$1"
}
EOF
chmod +x "$STUBDIR/arg-sleep" "$STUBDIR/rec-sleep" "$STUBDIR/rec-real-sleep" || { echo "FATAL: chmod on sleep stub failed"; exit 1; }
chmod +x "$STUBDIR/counting-sleep" || { echo "FATAL: chmod on counting-sleep stub failed"; exit 1; }

rec_sleep_stats() {
    local line
    REC_SLEEP_SUM=0
    REC_SLEEP_MAX=0
    REC_SLEEP_BAD=0
    REC_SLEEP_LINES=""
    while IFS= read -r line; do
        REC_SLEEP_LINES="${REC_SLEEP_LINES:+$REC_SLEEP_LINES,}$line"
        case "$line" in
            ''|*[!0-9]*) REC_SLEEP_BAD=1 ;;
            *)
                line=$((10#$line))
                REC_SLEEP_SUM=$((REC_SLEEP_SUM + line))
                [ "$line" -gt "$REC_SLEEP_MAX" ] && REC_SLEEP_MAX=$line
                ;;
        esac
    done < "$STUBDIR/sleep.log"
    [ -n "$REC_SLEEP_LINES" ] || REC_SLEEP_BAD=1
}

cat > "$STUBDIR/alert-sender" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "$2" >> "$(dirname "$0")/alerts.log"
[ -z "${GH_STUB_ALERT_FAIL:-}" ]
EOF
chmod +x "$STUBDIR/alert-sender" || { echo "FATAL: chmod on alert-sender stub failed"; exit 1; }
printf '{"allowFrom":["-100777","555"],"dmPolicy":"allowlist"}\n' > "$STUBDIR/access.json"
alert_count() { wc -l < "$STUBDIR/alerts.log" | tr -d ' '; }

OUT=""; ERR=""; RC=0
SETTLE_OVERRIDE=0; THREADS_OVERRIDE=0; POLL_OVERRIDE=0; HEAD_OVERRIDE=stable; DECISION_OVERRIDE=null
ESCALATE_WAIT_OVERRIDE=0; ESCALATE_POLL_OVERRIDE=0
SLEEP_CMD_OVERRIDE=":"
MARKERS_OVERRIDE=""
FRESHNESS_OVERRIDE=fresh
FILES_OVERRIDE=README.md
CR_BOT_LOGINS_OVERRIDE=""
CR_PROFILE_OVERRIDE=""
CR_APP_OVERRIDE=1
MPR_OVERRIDE=none
BODY_FILE_OVERRIDE=""
BODY_FILE2_OVERRIDE=""
RULES_OVERRIDE=none
CLASSIC_OVERRIDE=none
PRODUCERS_OVERRIDE=none
STATUSCTX_OVERRIDE=none
RUNS_OVERRIDE=none
NOWHEAD_OVERRIDE=
CHECKS_OVERRIDE="pass:unit-tests"
CHECKS_AFTER_OVERRIDE=""
KEEP_ALERT_STATE=0
ALERT_FAIL_OVERRIDE=""
ACCESS_OVERRIDE="$STUBDIR/access.json"
MERGE_STATE_OVERRIDE=CLEAN; MERGE_HEAD_OVERRIDE=sha1
BUDGET_PREFLIGHT_OVERRIDE=0; RL_PROBE_OVERRIDE=""; RL_ONCE_OVERRIDE=""; QUOTA_OVERRIDE=""; CORE_OVERRIDE=""
HEAD_SHA_OVERRIDE=""; PRODUCERS_SEQ_OVERRIDE=""; RTHREADS_OVERRIDE=""; SILENT_OVERRIDE=""

CHECK_CI_CASE_TIMEOUT="${CHECK_CI_CASE_TIMEOUT:-600}"
case "$CHECK_CI_CASE_TIMEOUT" in
    ''|*[!0-9]*) CHECK_CI_CASE_TIMEOUT=600 ;;
    *) [ "$CHECK_CI_CASE_TIMEOUT" -ge 1 ] || CHECK_CI_CASE_TIMEOUT=600 ;;
esac
CASE_RUNNER="$_TIMEOUT_BIN"
if [ -n "$CASE_RUNNER" ]; then
    CASE_RUNNER_ARGS="-k 5 $CHECK_CI_CASE_TIMEOUT"
else
    CASE_RUNNER="env"
    CASE_RUNNER_ARGS=""
    echo "NOTE: 'timeout' not found — per-case bounds disabled; a stuck case will hang this suite" >&2
fi

run() {
    local mode="$1"; shift
    COUNT=$((COUNT+1))
    local of ef
    if ! of=$(mktemp "$STUBDIR/out.XXXXXX"); then echo "FATAL: mktemp for stdout capture failed" >&2; exit 1; fi
    if ! ef=$(mktemp "$STUBDIR/err.XXXXXX"); then rm -f "$of"; echo "FATAL: mktemp for stderr capture failed" >&2; exit 1; fi
    : > "$STUBDIR/args.log"
    : > "$STUBDIR/sleepcount"
    : > "$STUBDIR/sleepargs"
    : > "$STUBDIR/count"
    : > "$STUBDIR/watch"
    : > "$STUBDIR/api"
    : > "$STUBDIR/headc"
    : > "$STUBDIR/statuses"
    : > "$STUBDIR/reviews"
    : > "$STUBDIR/freshness-reads"
    : > "$STUBDIR/comments"
    : > "$STUBDIR/claims"
    : > "$STUBDIR/reqrows-count"
    : > "$STUBDIR/msc"
    : > "$STUBDIR/rules-reads"
    : > "$STUBDIR/producers-seq-count"
    rm -f "$STUBDIR/watch-started" "$STUBDIR/watch-ran"
    if [ "$KEEP_ALERT_STATE" -ne 1 ]; then : > "$STUBDIR/alerts.log"; rm -rf "$STUBDIR/alert-sentinels"; fi
    # shellcheck disable=SC2086
    PATH="$STUBDIR:$PATH" \
        GH_STUB_MODE="$mode" \
        GH_STUB_ARGS="$STUBDIR/args.log" \
        GH_STUB_COUNT="$STUBDIR/count" \
        GH_STUB_WATCH="$STUBDIR/watch" \
        GH_STUB_API="$STUBDIR/api" \
        GH_STUB_HEADC="$STUBDIR/headc" \
        GH_STUB_STATUSES="$STUBDIR/statuses" \
        GH_STUB_REVIEWS="$STUBDIR/reviews" \
        GH_STUB_FRESHNESS_READS="$STUBDIR/freshness-reads" \
        GH_STUB_COMMENTS="$STUBDIR/comments" \
        GH_STUB_CLAIMS="$STUBDIR/claims" \
        GH_STUB_MARKERS="$MARKERS_OVERRIDE" \
        GH_STUB_HEAD="$HEAD_OVERRIDE" \
        GH_STUB_DECISION="$DECISION_OVERRIDE" \
        GH_STUB_THREADS="$THREADS_OVERRIDE" \
        GH_STUB_RTHREADS="$RTHREADS_OVERRIDE" \
        GH_STUB_SILENT="$SILENT_OVERRIDE" \
        GH_STUB_FRESHNESS="$FRESHNESS_OVERRIDE" \
        GH_STUB_FILES="$FILES_OVERRIDE" \
        GH_STUB_MPR="$MPR_OVERRIDE" \
        GH_STUB_BODY_FILE="$BODY_FILE_OVERRIDE" \
        GH_STUB_BODY_FILE2="$BODY_FILE2_OVERRIDE" \
        GH_STUB_RULES="$RULES_OVERRIDE" \
        GH_STUB_CLASSIC="$CLASSIC_OVERRIDE" \
        GH_STUB_PRODUCERS="$PRODUCERS_OVERRIDE" \
        GH_STUB_PRODUCERS_SEQ="$PRODUCERS_SEQ_OVERRIDE" \
        GH_STUB_HEAD_SHA="$HEAD_SHA_OVERRIDE" \
        GH_STUB_STATUSCTX="$STATUSCTX_OVERRIDE" \
        GH_STUB_RUNS="$RUNS_OVERRIDE" \
        GH_STUB_NOWHEAD="$NOWHEAD_OVERRIDE" \
        GH_STUB_CHECKS="$CHECKS_OVERRIDE" \
        GH_STUB_CHECKS_AFTER="$CHECKS_AFTER_OVERRIDE" \
        HIMMEL_CONSOLE_LEG=0 \
        GH_STUB_MERGE_STATE="$MERGE_STATE_OVERRIDE" \
        GH_STUB_MERGE_HEAD="$MERGE_HEAD_OVERRIDE" \
        GH_STUB_MSC="$STUBDIR/msc" \
        MERGE_BLOCK_ALERT_DIR="$STUBDIR/alert-sentinels" \
        MERGE_BLOCK_ALERT_CMD="$STUBDIR/alert-sender" \
        TELEGRAM_ACCESS_PATH="$ACCESS_OVERRIDE" \
        HIMMEL_TEST_FIXTURE=1 \
        MERGE_WATCH_ALERT_BRIDGE_ROOT="$STUBDIR/chief-bridge" \
        GH_STUB_ALERT_FAIL="$ALERT_FAIL_OVERRIDE" \
        CHECK_CI_POLL_INTERVAL="$POLL_OVERRIDE" \
        CHECK_CI_SETTLE="$SETTLE_OVERRIDE" \
        CR_ESCALATE_WAIT="$ESCALATE_WAIT_OVERRIDE" \
        CR_ESCALATE_POLL="$ESCALATE_POLL_OVERRIDE" \
        CR_PROFILE="$CR_PROFILE_OVERRIDE" \
        CR_APP="$CR_APP_OVERRIDE" \
        CR_BOT_LOGINS="$CR_BOT_LOGINS_OVERRIDE" \
        CHECK_CI_SLEEP_CMD="$SLEEP_CMD_OVERRIDE" \
        CHECK_CI_PROBE_INTERVAL=1 \
        GH_BUDGET_PREFLIGHT="$BUDGET_PREFLIGHT_OVERRIDE" \
        GH_BUDGET_JITTER_MAX=0 \
        GH_STUB_RL_PROBE="$RL_PROBE_OVERRIDE" \
        GH_STUB_RL_ONCE="$RL_ONCE_OVERRIDE" \
        GH_STUB_QUOTA="$QUOTA_OVERRIDE" \
        GH_STUB_CORE="$CORE_OVERRIDE" \
        HIMMEL_QUOTA_DIR="$STUBDIR/quota" \
        "$CASE_RUNNER" $CASE_RUNNER_ARGS bash "$SCRIPT" "$@" >"$of" 2>"$ef"
    RC=$?
    if [ "$RC" -eq 124 ] && [ "$CASE_RUNNER" != env ]; then
        echo "  TIMEOUT: case $COUNT ($mode) exceeded ${CHECK_CI_CASE_TIMEOUT}s and was killed — its assertions FAIL below"
    fi
    OUT=$(cat "$of"); ERR=$(cat "$ef")
    rm -f "$of" "$ef"
    SETTLE_OVERRIDE=0; THREADS_OVERRIDE=0; POLL_OVERRIDE=0; HEAD_OVERRIDE=stable; DECISION_OVERRIDE=null
    ESCALATE_WAIT_OVERRIDE=0; ESCALATE_POLL_OVERRIDE=0; MARKERS_OVERRIDE=""; SLEEP_CMD_OVERRIDE=":"
    CR_PROFILE_OVERRIDE=""; CR_APP_OVERRIDE=1
    FRESHNESS_OVERRIDE=fresh; FILES_OVERRIDE=README.md; CR_BOT_LOGINS_OVERRIDE=""; MPR_OVERRIDE=none; BODY_FILE_OVERRIDE=""; BODY_FILE2_OVERRIDE=""
    RULES_OVERRIDE=none; CLASSIC_OVERRIDE=none; PRODUCERS_OVERRIDE=none; STATUSCTX_OVERRIDE=none; RUNS_OVERRIDE=none; NOWHEAD_OVERRIDE=; CHECKS_OVERRIDE="pass:unit-tests"; CHECKS_AFTER_OVERRIDE=""
    KEEP_ALERT_STATE=0; ALERT_FAIL_OVERRIDE=""; ACCESS_OVERRIDE="$STUBDIR/access.json"
    MERGE_STATE_OVERRIDE=CLEAN; MERGE_HEAD_OVERRIDE=sha1
    BUDGET_PREFLIGHT_OVERRIDE=0; RL_PROBE_OVERRIDE=""; RL_ONCE_OVERRIDE=""; QUOTA_OVERRIDE=""; CORE_OVERRIDE=""
    HEAD_SHA_OVERRIDE=""; PRODUCERS_SEQ_OVERRIDE=""; RTHREADS_OVERRIDE=""; SILENT_OVERRIDE=""
}

run_in_repo() {
    local repo="$1" previous="$PWD"; shift
    cd "$repo" || { echo "FATAL: cannot cd to ledger fixture repo" >&2; exit 1; }
    run "$@"
    cd "$previous" || { echo "FATAL: cannot cd back from ledger fixture repo" >&2; exit 1; }
}

assert_rc()      { if [ "$RC" -eq "$1" ]; then pass "$2"; else fail "$2" "rc=$RC want $1"; fi; }
assert_out_has() { if printf '%s' "$OUT" | grep -iF -- "$1" >/dev/null; then pass "$2"; else fail "$2" "stdout missing: $1"; fi; }
assert_err_has() { if printf '%s' "$ERR" | grep -iF -- "$1" >/dev/null; then pass "$2"; else fail "$2" "stderr missing: $1"; fi; }
assert_grep_lacks() {
    local name=$1 detail=$2 grc=0
    shift 2
    grep "$@" >/dev/null || grc=$?
    case $grc in
        1) pass "$name" ;;
        0) fail "$name" "$detail" ;;
        *) fail "$name" "grep errored (rc=$grc): grep $*" ;;
    esac
}
assert_err_lacks() { local name=$1 detail=$2; shift 2; assert_grep_lacks "$name" "$detail" "$@" <<<"$ERR"; }
selftest_lacks() { ( pass() { echo PASS; }; fail() { echo FAIL; }; assert_grep_lacks n d "$@" <<<"needle" ) 2>/dev/null; }
if [ "$(selftest_lacks -F -- absent)" = PASS ]; then pass "3376 assert_grep_lacks: absent pattern passes"; else fail "3376 assert_grep_lacks: absent pattern passes"; fi
if [ "$(selftest_lacks -F -- needle)" = FAIL ]; then pass "3376 assert_grep_lacks: present pattern fails"; else fail "3376 assert_grep_lacks: present pattern fails"; fi
if [ "$(selftest_lacks -E '[')" = FAIL ]; then pass "3376 assert_grep_lacks: a grep error (rc 2) fails, not passes"; else fail "3376 assert_grep_lacks: a grep error (rc 2) fails, not passes"; fi
assert_verdict() {
    local n
    n=$(printf '%s\n' "$OUT" | grep -c -x "check-ci: verdict exit=$1")
    local total
    total=$(printf '%s\n' "$OUT" | grep -c "check-ci: verdict exit=")
    if [ "$n" -eq 1 ] && [ "$total" -eq 1 ]; then
        pass "$2"
    else
        fail "$2" "want exactly 1 'verdict exit=$1' line, got $n (total verdict lines: $total)"
    fi
}
assert_no_verdict() {
    assert_grep_lacks "$1" "verdict line leaked into a pre-trap exit" -F "verdict exit=" <<<"$OUT$ERR"
}

echo "test-check-ci.sh"

run no-pr
assert_rc 2 "1 no PR rc 2"
assert_err_has "no pull requests found" "1 no PR gh error surfaced"
assert_verdict 2 "1 un-maskable verdict line"

run register-then-green
assert_rc 0 "2 register-then-green rc 0"
assert_out_has "all checks green + all review threads resolved" "2 green verdict on stdout"
assert_verdict 0 "2 un-maskable verdict line"

run red
assert_rc 1 "3 red rc 1"
assert_err_has "checks FAILED" "3 FAILED on stderr"
assert_err_has "billing" "3 fast-red hint present"
assert_verdict 1 "3 un-maskable verdict line"

run never-register --grace 0
assert_rc 2 "4 never-register rc 2"
assert_err_has "no checks registered within 0s" "4 grace-timeout message"
assert_verdict 2 "4 a genuine cannot-evaluate still exits 2 WITH its verdict (false-positive control)"

RUNS_OVERRIDE='json:{"workflow_runs":[{"id":11,"head_sha":"oldoldoldold","status":"completed","conclusion":"cancelled","created_at":"2026-12-02T16:00:00Z","path":".github/workflows/ci.yml"},{"id":10,"head_sha":"older00000000","status":"completed","conclusion":"success","created_at":"2026-12-02T15:00:00Z","path":".github/workflows/ci.yml"},{"id":12,"head_sha":"othr0000","status":"completed","conclusion":"success","created_at":"2026-12-02T17:00:00Z","path":".github/workflows/other.yml"}]}'
run never-register --grace 0
assert_rc 2 "4b older-head rc 2"
assert_err_has "older head oldoldol" "4b names the older head the newest run is on"
assert_err_has "GH_REPO=octo/demo bash scripts/cr/retrigger-ci.sh 42" "4b names the remedy with the diagnosed repository"
assert_err_lacks "4b is not also reported as a missing run" "contradictory diagnosis" -iF -- "no ci.yml run exists"

RUNS_OVERRIDE='json:{"workflow_runs":[]}'
run never-register --grace 0
assert_rc 2 "4c no-run rc 2"
assert_err_has "no ci.yml run exists for PR 42" "4c names the missing run"
assert_err_has "GH_REPO=octo/demo bash scripts/cr/retrigger-ci.sh 42" "4c names the remedy with the diagnosed repository"
assert_err_lacks "4c is not also reported as an older head" "contradictory diagnosis" -iF -- "older head"

RUNS_OVERRIDE='json:{"workflow_runs":[{"id":11,"head_sha":"oldoldoldold","status":"completed","conclusion":"cancelled","created_at":"2026-12-02T16:00:00Z","path":".github/workflows/ci.yml"}]}'
NOWHEAD_OVERRIDE=sha9moved
run never-register --grace 0
assert_rc 2 "4d moved-head rc 2"
assert_err_has "head moved from sha1 to sha9move" "4d reports the moved head instead of an older head"
assert_err_lacks "4d does not call the moved head older" "wrong diagnosis" -iF -- "older head"
RUNS_OVERRIDE=none; NOWHEAD_OVERRIDE=

run red --bogus
assert_rc 64 "5 unknown option rc 64"
assert_err_has "usage" "5 usage on stderr"
assert_verdict 64 "5 verdict line on usage errors"

run red --pr 1003
assert_rc 64 "5c --pr <n> rc 64, distinct from cannot-evaluate (2)"
assert_err_has "unknown option: --pr" "5c names the rejected flag"
assert_verdict 64 "5c --pr <n> prints its verdict line"

run red --grace
assert_rc 64 "5d --grace with no value rc 64"
assert_verdict 64 "5d verdict line on a missing --grace value"
run red --settle
assert_rc 64 "5d --settle with no value rc 64"
assert_verdict 64 "5d verdict line on a missing --settle value"

run red --help
assert_rc 0 "5b --help rc 0"
assert_err_has "usage" "5b usage on stderr"
assert_no_verdict "5b no verdict line on --help"

run red --grace soon
assert_rc 64 "6 non-numeric grace rc 64"
assert_err_has "non-negative integer" "6 grace validation message"
assert_verdict 64 "6 verdict line on a bad flag value"

run red 12 34
assert_rc 64 "7 two selectors rc 64"
assert_err_has "only one PR selector" "7 selector message"
assert_verdict 64 "7 verdict line on two selectors"

run red 123
assert_rc 1 "8 selector run rc 1"
if grep -Eq '^pr checks 123($|[[:space:]])' "$STUBDIR/args.log"; then
    pass "8 selector forwarded to gh"
else
    fail "8 selector forwarded to gh" "args.log: $(cat "$STUBDIR/args.log")"
fi

SETTLE_OVERRIDE=1
run green-then-red
assert_rc 1 "9 settle late-red rc 1"
assert_err_has "checks FAILED" "9 late red FAILED on stderr"

SETTLE_OVERRIDE=1
run register-then-green
assert_rc 0 "10 settle green rc 0"
watch_calls=$(grep -c -- '--watch' "$STUBDIR/args.log")
if [ "$watch_calls" -eq 2 ]; then
    pass "10 settle round ran a second watch"
else
    fail "10 settle round ran a second watch" "watch calls=$watch_calls want 2"
fi

THREADS_OVERRIDE=2
run register-then-green
assert_rc 3 "11 unresolved threads rc 3"
assert_err_has "2 unresolved review thread(s)" "11 unresolved-thread message"
assert_verdict 3 "11 un-maskable verdict line"

THREADS_OVERRIDE=fail
run register-then-green
assert_rc 2 "12 thread query failure rc 2"
assert_err_has "review-thread query failed" "12 query-failure message"

POLL_OVERRIDE=abc
run red
assert_rc 1 "13 non-numeric poll still runs (rc 1 red)"
assert_err_has "CHECK_CI_POLL_INTERVAL" "13 poll fallback warning"

run red --settle later
assert_rc 64 "14 non-numeric settle rc 64"
assert_err_has "--settle must be a non-negative integer" "14 settle validation message"

THREADS_OVERRIDE=2
run red --threads-only
assert_rc 3 "15 threads-only unresolved rc 3"
assert_err_has "2 unresolved review thread(s)" "15 threads-only unresolved message"
assert_grep_lacks "15 threads-only skips gh pr checks" "args.log: $(cat "$STUBDIR/args.log")" -- 'checks' "$STUBDIR/args.log"

THREADS_OVERRIDE=paged
run register-then-green
assert_rc 3 "16 page-two unresolved rc 3"
assert_err_has "1 unresolved review thread(s)" "16 page-two unresolved counted"

silent_threads() {
    local f="$STUBDIR/silent.json" nodes='[]' spec id path line logins
    for spec in "$@"; do
        IFS='|' read -r id path line logins <<<"$spec"
        nodes=$(jq -c --arg id "$id" --arg path "$path" --argjson line "$line" --arg logins "$logins" \
            '($logins | split(",") | map(if . == "-" then {author:null} elif endswith(":Bot") then {author:{__typename:"Bot",login:.[:-4]}} else {author:{login:.}} end)) as $c
             | . + [{id:$id,isResolved:true,path:$path,line:$line,originalLine:$line,comments:{nodes:[$c[0]]},lastComments:{totalCount:($c|length),nodes:$c}}]' <<<"$nodes")
    done
    jq -n --argjson n "$nodes" '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$n}}}}}' > "$f"
    SILENT_OVERRIDE="$f"
}
silent_threads "PRRT_silent|src/a.sh|10|coderabbitai"
run register-then-green
assert_rc 9 "SR1 a resolved CodeRabbit thread with no reply is rc 9"
assert_err_has "1 resolved CodeRabbit thread(s) on PR #42 have no reply" "SR1 message names the count"
assert_err_has "src/a.sh:10 thread PRRT_silent" "SR1 names path, line and thread id"
assert_verdict 9 "SR1 verdict line carries exit 9"
silent_threads "PRRT_silent|src/a.sh|10|coderabbitai"
run red --threads-only
assert_rc 9 "SR2 threads-only refuses the same thread"
silent_threads "PRRT_chatter|src/b.sh|20|coderabbitai,github-actions[bot]"
run register-then-green
assert_rc 9 "SR3 a bot-only reply is not a reply"
silent_threads "PRRT_ghost|src/g.sh|70|coderabbitai,-"
run register-then-green
assert_rc 9 "SR3b a reply from a deleted account is not a reply"
silent_threads "PRRT_app|src/h.sh|80|coderabbitai,some-app:Bot"
run register-then-green
assert_rc 9 "SR3c a typed-Bot reply whose login has no [bot] suffix is not a reply"
silent_threads "PRRT_replied|src/c.sh|30|coderabbitai,dev" "PRRT_human|src/d.sh|40|dev"
run register-then-green
assert_rc 0 "SR4 control: a replied CodeRabbit thread and a human thread pass"
silent_threads "PRRT_late|src/f.sh|40|coderabbitai[bot],dev,coderabbitai"
run register-then-green
assert_rc 9 "SR4b a correction after a human reply blocks even when resolved"
assert_err_has "src/f.sh:40 thread PRRT_late" "SR4b names the corrected thread"
assert_err_has "PRRT_late (unanswered follow-up)" "SR4b distinguishes a correction from no reply"
silent_threads "PRRT_done|src/f.sh|40|coderabbitai,dev,coderabbitai[bot],dev"
run register-then-green
assert_rc 0 "SR4c answering the correction clears the hold"
SILENT_OVERRIDE=fail
run register-then-green
assert_rc 2 "SR5 an unreadable silent-thread query is rc 2, never a pass"
assert_err_has "resolved-thread reply query failed" "SR5 query-failure message"
silent_threads "PRRT_silent|src/a.sh|10|coderabbitai"
run register-then-green --coderabbit-advisory
assert_rc 0 "SR7 --coderabbit-advisory leaves a silent CodeRabbit thread non-blocking"
THREADS_OVERRIDE=2
silent_threads "PRRT_silent|src/a.sh|10|coderabbitai"
run register-then-green
assert_rc 3 "SR6 control: an unresolved thread keeps exit 3 ahead of the silent gate"

run probe-error
assert_rc 2 "17 probe error rc 2 (not 1)"
assert_err_has "cannot evaluate the gate" "17 probe-error message"

HEAD_OVERRIDE=moving
run register-then-green
assert_rc 2 "18 head moved rc 2"
assert_err_has "PR head moved during the run" "18 head-moved message"
first_head=$(grep -n 'headRefOid' "$STUBDIR/args.log" | head -1 | cut -d: -f1)
last_head=$(grep -n 'headRefOid' "$STUBDIR/args.log" | tail -1 | cut -d: -f1)
watch_line=$(grep -n -- '--watch' "$STUBDIR/args.log" | head -1 | cut -d: -f1)
if [ -n "$first_head" ] && [ -n "$watch_line" ] && [ -n "$last_head" ] \
    && [ "$first_head" -lt "$watch_line" ] && [ "$watch_line" -lt "$last_head" ]; then
    pass "18 head reads straddle the watch"
else
    fail "18 head reads straddle the watch" "first_head=$first_head watch=$watch_line last_head=$last_head"
fi

DECISION_OVERRIDE=CHANGES_REQUESTED
run register-then-green
assert_rc 3 "19 changes-requested rc 3"
assert_err_has "requests changes" "19 changes-requested message"

run watch-error
assert_rc 2 "20 watch-error rc 2"
assert_err_has "cannot evaluate the gate" "20 watch-error message"

THREADS_OVERRIDE=badnext
run register-then-green
assert_rc 2 "21 malformed hasNextPage rc 2"
assert_err_has "malformed page" "21 malformed hasNextPage message"
api_calls=$(grep -c '^api graphql' "$STUBDIR/args.log")
if [ "$api_calls" -eq 1 ]; then pass "21 exactly one thread query"; else fail "21 exactly one thread query" "api calls=$api_calls want 1"; fi

THREADS_OVERRIDE=nullcursor
run register-then-green
assert_rc 2 "22 hasNextPage true empty cursor rc 2"
assert_err_has "malformed page" "22 hasNextPage true empty cursor message"
api_calls=$(grep -c '^api graphql' "$STUBDIR/args.log")
if [ "$api_calls" -eq 1 ]; then pass "22 exactly one thread query"; else fail "22 exactly one thread query" "api calls=$api_calls want 1"; fi

THREADS_OVERRIDE=repeatcursor
run register-then-green
assert_rc 2 "23 repeated cursor rc 2"
assert_err_has "cursor did not advance" "23 repeated-cursor message"
api_calls=$(grep -c '^api graphql' "$STUBDIR/args.log")
if [ "$api_calls" -eq 2 ]; then pass "23 exactly two thread queries"; else fail "23 exactly two thread queries" "api calls=$api_calls want 2"; fi

THREADS_OVERRIDE=cyclecursor
run register-then-green
assert_rc 2 "24 cursor cycle rc 2"
assert_err_has "did not terminate within 50 pages" "24 page-cap message"
api_calls=$(grep -c '^api graphql' "$STUBDIR/args.log")
if [ "$api_calls" -eq 50 ]; then pass "24 capped at 50 thread queries"; else fail "24 capped at 50 thread queries" "api calls=$api_calls want 50"; fi

run watch-pending
assert_rc 2 "25 watch rc!=1 empty stderr rc 2"
assert_err_has "with no error output" "25 non-red watch message"

run red-liar
assert_rc 2 "26 red-liar rc 2"
assert_err_has "no gating check reads as failed" "26 structured-confirm message"

run cr-absent
assert_rc 0 "27 absent CodeRabbit status is advisory only, not a block"
assert_err_has "check-ci: NOTE — CodeRabbit absent on head" "27 absent prints the advisory NOTE"

run cr-pending
assert_rc 0 "28 pending CodeRabbit status is advisory only, not a block"
assert_err_has "check-ci: NOTE — CodeRabbit pending on head" "28 pending prints the advisory NOTE"

run cr-failure
assert_rc 0 "29 failed CodeRabbit status is advisory only, not a block"
assert_err_has "check-ci: NOTE — CodeRabbit failure on head" "29 failure prints the advisory NOTE"

run cr-spoofed
assert_rc 0 "30 spoofed creator.id reads as absent, which is advisory only"

CR_PROFILE_OVERRIDE=none
run cr-absent
assert_rc 0 "31 CR_PROFILE=none allows an absent CodeRabbit"

run cr-query-error
assert_rc 0 "32 CodeRabbit status query error is a NOTE, rc 0"
assert_err_has "NOTE — CodeRabbit unreadable" "32 unreadable-status NOTE"

run cr-paged
assert_rc 0 "34 full status page without CodeRabbit is a NOTE, rc 0"
assert_err_has "NOTE — CodeRabbit paged" "34 paged NOTE"

run cr-skipped
assert_rc 0 "34b skipped CodeRabbit review is advisory only, not a block"
assert_err_has "check-ci: NOTE — CodeRabbit skipped on head" "34b skip prints the advisory NOTE"

run cr-completed
assert_rc 0 "34c a genuinely completed review still certifies"

run cr-nearmiss
assert_rc 0 "34d skip-ish wording on a COMPLETED review does not block"

unset CR_OK_DESC_RE CR_SKIP_DESC_RE

EMPTY_LEDGER_REPO=$(mktemp -d "$STUBDIR/empty-ledger.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
git -C "$EMPTY_LEDGER_REPO" init --quiet
git -C "$EMPTY_LEDGER_REPO" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify
: > "$EMPTY_LEDGER_REPO/.git/cr-critic-scores.jsonl"
LEDGER_REPO=$(mktemp -d "$STUBDIR/clean-ledger.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
git -C "$LEDGER_REPO" init --quiet
git -C "$LEDGER_REPO" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify
printf '%s\n' '{"kind":"avail","ts":"2026-08-03T00:00:00Z","branch":"feat/x","head":"sha1","model":"codex","status":"ok","artifact":"diff","perspective":"off","responding_model":"gpt-5.5"}' > "$LEDGER_REPO/.git/cr-critic-scores.jsonl"

BROKEN_MARKER_REPO=$(mktemp -d "$STUBDIR/broken-marker.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
git -C "$BROKEN_MARKER_REPO" init --quiet
git -C "$BROKEN_MARKER_REPO" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify
git -C "$BROKEN_MARKER_REPO" config --local himmel.coderabbit ture
: > "$BROKEN_MARKER_REPO/.git/cr-critic-scores.jsonl"
if git -C "$BROKEN_MARKER_REPO" config --bool --local --get himmel.coderabbit >/dev/null 2>&1; then
    echo "FATAL: the broken-marker fixture is not broken — this git parses 'ture' as a boolean"; exit 1
fi
CR_YAML_UNARMED_REPO=$(mktemp -d "$STUBDIR/cr-yaml-unarmed.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
git -C "$CR_YAML_UNARMED_REPO" init --quiet
printf 'reviews:\n  profile: chill\n' > "$CR_YAML_UNARMED_REPO/.coderabbit.yaml"
git -C "$CR_YAML_UNARMED_REPO" add .coderabbit.yaml
git -C "$CR_YAML_UNARMED_REPO" -c user.email=t@t -c user.name=t commit --quiet --no-verify -m seed

run_in_repo "$EMPTY_LEDGER_REPO" cr-ratelimited
assert_rc 0 "34e rate-limited CodeRabbit status is advisory only, no panel evidence needed"
assert_err_has "check-ci: NOTE — CodeRabbit rate-limited on head" "34e rate-limited status is named rate-limited"
assert_err_has "NO review at this head" "34e the rate-limited NOTE says no review was posted"
# shellcheck disable=SC2016  # the backticks are literal text in the NOTE
assert_err_has 'Re-request once when capacity returns: comment `@coderabbitai review`' "34e the rate-limited NOTE tells the user to re-request after capacity returns"
assert_err_lacks "34e rate-limited is no longer printed as skipped" "skipped NOTE present" -F -- "CodeRabbit skipped on head"
assert_err_lacks "34e rate-limited is never read as reviewed" "reviewed NOTE present" -F -- "CodeRabbit success"
run cr-desc-error
assert_rc 0 "34e2 an unreadable description keeps the skipped reading and stays advisory"
assert_err_has "check-ci: NOTE — CodeRabbit skipped on head" "34e2 unreadable description reads as skipped"
assert_err_lacks "34e2 unreadable description is not named rate-limited" "rate-limited NOTE present" -F -- "CodeRabbit rate-limited on head"
run cr-failure-ratelimited
assert_rc 0 "34e3 a failure with rate-limit wording is advisory only"
assert_err_has "check-ci: NOTE — CodeRabbit failure on head" "34e3 a failure state keeps its own name"
assert_err_lacks "34e3 only a skipped success is named rate-limited" "rate-limited NOTE present" -F -- "CodeRabbit rate-limited on head"

run cr-unknownword
assert_rc 0 "34f an UNENUMERATED success wording is advisory only, not a block"

run cr-nodesc
assert_rc 0 "34j missing-description success is advisory only"
assert_err_has "check-ci: NOTE — CodeRabbit skipped on head" "34j missing description reads as skipped"
run cr-nulldesc
assert_rc 0 "34k null-description success is advisory only"
assert_err_has "check-ci: NOTE — CodeRabbit skipped on head" "34k null description reads as skipped"
run cr-emptydesc
assert_rc 0 "34l empty-description success is advisory only"
assert_err_has "check-ci: NOTE — CodeRabbit skipped on head" "34l empty description reads as skipped"
run cr-completed
assert_rc 0 "34m 'Review completed' success is green (control)"
assert_err_lacks "34m affirmative wording prints no skipped NOTE" "skipped NOTE present" -F -- "CodeRabbit skipped on head"
CR_OK_DESC_RE='^(|review completed|no review changes requested)$' run cr-emptydesc
assert_rc 0 "34n the outage override releases an empty description"
assert_err_lacks "34n released empty description prints no skipped NOTE" "skipped NOTE present" -F -- "CodeRabbit skipped on head"

run cr-completed --escalate
assert_rc 64 "3360e --escalate is a removed flag, exit 64 usage"

THREADS_OVERRIDE=1
run cr-absent
assert_rc 3 "3360d an unresolved thread still blocks with CR status absent"
assert_err_has "unresolved review thread" "3360d thread-gate reason printed"

THREADS_OVERRIDE=latethread
run register-then-green
assert_rc 3 "33 late thread post-watch blocks"
assert_err_has "unresolved review thread" "33 late-thread reason printed"

FIXD="$SCRIPT_DIR/lib/fixtures/cr-body"
BODY_FILE_OVERRIDE="$FIXD/pr-777-outside-diff-blockquote.body.txt"
run_in_repo "$EMPTY_LEDGER_REPO" body-file
assert_rc 3 "35 outside-diff body finding blocks"
assert_err_has "outside-diff-range finding" "35 outside-diff reason printed"

run body-nitpick
assert_rc 0 "36 nitpick-only body allows"
assert_out_has "nitpick=1" "36 nitpick count surfaced on the success line"

run body-drift
assert_rc 2 "37 drift-canary body cannot certify"
assert_err_has "cannot count" "37 drift-canary reason printed"

run body-error
assert_rc 2 "38 body-findings query failure cannot certify"
assert_err_has "could not read CodeRabbit's review-body findings" "38 body-query-failure reason printed"

OD_ROW='{"kind":"finding","ts":"2026-09-19T00:00:00Z","branch":"feat/x","head":"sha1","model":"coderabbit-outside","finding_id":"cr-od-39c3193c8945","severity":"sug","file":".pre-commit-config.yaml","line":459,"verdict":"deferred","artifact":"diff","perspective":"off","deferred_to":"ACME-9001","reason":"tracked separately"}'
mk_od_repo() {
    local d
    d=$(mktemp -d "$STUBDIR/od-ledger.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
    git -C "$d" init --quiet
    git -C "$d" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify
    printf '%s\n' "$@" > "$d/.git/cr-critic-scores.jsonl"
    printf '%s' "$d"
}
od_variant() { printf '%s' "$OD_ROW" | jq -c "$1"; }
OD_BQ_BODY="$FIXD/pr-777-outside-diff-blockquote.body.txt"

BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$EMPTY_LEDGER_REPO" body-file
assert_rc 3 "R2 undispositioned outside-diff finding stays exit 3"
assert_err_has "cr-od-39c3193c8945" "R2 message lists the finding id"
assert_err_has ".pre-commit-config.yaml:459" "R2 message lists file:line"
assert_err_has "Keep \`context7-mcp\` in the description-cap gate." "R2 message lists the title"
assert_err_has "ledger-append.sh finding" "R2 message prints the recording recipe"
assert_err_has "--model coderabbit-outside" "R2 recipe names the model tag"
assert_err_has "--head sha1" "R2 recipe binds the finding to THIS head"
assert_verdict 3 "R2 verdict line exit 3"

OD_REPO=$(mk_od_repo "$OD_ROW")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 0 "R1 dispositioned outside-diff finding allows"
assert_out_has "outside-diff dispositioned=1 (crit=0 imp=0 sug=1)" "R1 success line keeps the severity counts visible"
assert_verdict 0 "R1 verdict line exit 0"
OD_REPO=$(mk_od_repo "$(od_variant '.verdict="disproved" | del(.deferred_to)')")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 0 "R1b disproved-with-reason clears the finding"

for v in \
    'R3 different-line|.line=460' \
    'R4 different-file|.file="other/file.yaml"' \
    'R5 different-head|.head="sha2"' \
    'R6 empty-reason|.reason=""' \
    'R6b whitespace-reason|.reason="   "' \
    'R7 deferred-without-ticket|del(.deferred_to)' \
    'R7b deferred-bad-ticket|.deferred_to="not-a-ticket"' \
    'R8 verdict-fixed|.verdict="fixed"' \
    'R8b verdict-agreed|.verdict="agreed"' \
    'R8c different-id|.finding_id="cr-od-000000000000"'; do
    OD_NAME=${v%%|*}; OD_FILTER=${v#*|}
    OD_REPO=$(mk_od_repo "$(od_variant "$OD_FILTER")")
    BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-file
    assert_rc 3 "$OD_NAME does not clear the finding (exit 3)"
done

OD_LEGACY_BODY="$FIXD/pr-1261-outside-diff-2.body.txt"
OD_REPO=$(mk_od_repo "$(od_variant '.finding_id="cr-od-eeba561a5fa4" | .file="scripts/codex/sanitize-plugin-hooks.ps1" | .line="7-20"')")
BODY_FILE_OVERRIDE="$OD_LEGACY_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 3 "R9 one of two findings dispositioned stays exit 3"
assert_err_has "cr-od-588006168ade" "R9 message names the undispositioned finding"
assert_err_lacks "R9 message lists only the undispositioned finding" "R9 message must not list the dispositioned finding: listed" -F "cr-od-eeba561a5fa4"
OD_REPO=$(mk_od_repo \
    "$(od_variant '.finding_id="cr-od-eeba561a5fa4" | .file="scripts/codex/sanitize-plugin-hooks.ps1" | .line="7-20"')" \
    "$(od_variant '.finding_id="cr-od-588006168ade" | .file="scripts/codex/sanitize-plugin-hooks.sh" | .line="4-20"')")
BODY_FILE_OVERRIDE="$OD_LEGACY_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 0 "R9b both findings dispositioned allows"
assert_out_has "outside-diff dispositioned=2 (crit=0 imp=0 sug=2)" "R9b success line counts both"

OD_RANGE_BODY="$FIXD/pr-777-outside-the-diff-range.body.txt"
BODY_FILE_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$EMPTY_LEDGER_REPO" body-file
assert_rc 3 "R13 Outside-the-diff header is counted and blocks (exit 3, not the drift exit 2)"
assert_err_has "marketplace/plugins/himmel-ops/README.md:80-91" "R13 message shows the range line"
OD_REPO=$(mk_od_repo "$(od_variant '.finding_id="cr-od-2b1a31ba0692" | .severity="imp" | .file="marketplace/plugins/himmel-ops/README.md" | .line="80-91"')")
BODY_FILE_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 0 "R13b range-line disposition clears (string match)"
assert_out_has "(crit=0 imp=1 sug=0)" "R13b Major finding counted as imp on the success line"
OD_REPO=$(mk_od_repo "$(od_variant '.finding_id="cr-od-2b1a31ba0692" | .file="marketplace/plugins/himmel-ops/README.md" | .line=80')")
BODY_FILE_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 3 "R13c a disposition at the range START alone does not clear the range"

BODY_FILE_OVERRIDE="$FIXD/pr-888-outside-diff-basename.body.txt"
OD_REPO=$(mk_od_repo "$(od_variant '.finding_id="cr-od-8ed0fb1cf579" | .severity="imp" | .file="templates/luna-second-brain/scripts/upgrade.sh" | .line=427')")
run_in_repo "$OD_REPO" body-file
assert_rc 0 "R14 disposition keyed on the FULL path clears (not the basename)"
BODY_FILE_OVERRIDE="$FIXD/pr-888-outside-diff-basename.body.txt"
OD_REPO=$(mk_od_repo "$(od_variant '.finding_id="cr-od-8ed0fb1cf579" | .severity="imp" | .file="upgrade.sh" | .line=427')")
run_in_repo "$OD_REPO" body-file
assert_rc 3 "R14b a basename-keyed disposition does not clear"

printf '%s' 'Outside diff range comments (2)' > "$STUBDIR/od-hdronly.txt"
BODY_FILE_OVERRIDE="$STUBDIR/od-hdronly.txt"; run body-file
assert_rc 2 "R10 header count without parseable findings cannot certify"
assert_err_has "check the PR body manually" "R10 tells the operator to check manually"
assert_err_lacks "R10 no recipe for findings that did not parse" "R10 must not print a recipe: recipe printed" -F "ledger-append.sh"
sed 's/Outside diff range comments (1)/Outside diff range comments (2)/' "$OD_BQ_BODY" > "$STUBDIR/od-count2.txt"
OD_REPO=$(mk_od_repo "$OD_ROW")
BODY_FILE_OVERRIDE="$STUBDIR/od-count2.txt"; run_in_repo "$OD_REPO" body-file
assert_rc 2 "R10b real body with header (2) but one finding cannot certify, even with a row"

sed -e "s/\.pre-commit-config\.yaml:459/x'y.yaml:459/g" -e "s/Keep \`context7-mcp\` in the description-cap gate\./Don't keep \`context7-mcp\`./" "$OD_BQ_BODY" > "$STUBDIR/od-apos.txt"
BODY_FILE_OVERRIDE="$STUBDIR/od-apos.txt"; run_in_repo "$EMPTY_LEDGER_REPO" body-file
assert_rc 3 "R17 apostrophe path+title finding is still undispositioned exit 3"
assert_err_has "--file 'x'\\''y.yaml'" "R17 recipe escapes an apostrophe in the file path"
assert_err_has "--text 'Don'\\''t keep" "R17 recipe escapes an apostrophe in the title"

FORGED_LEDGER="$STUBDIR/forged-ledger.jsonl"; printf '%s\n' "$OD_ROW" > "$FORGED_LEDGER"
export CR_LEDGER="$FORGED_LEDGER"
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$EMPTY_LEDGER_REPO" body-file
unset CR_LEDGER
assert_rc 3 "R15 an env-pointed forged ledger does not clear the finding"

OD_REPO=$(mk_od_repo \
    "$(od_variant '.head="sha0"')" \
    '{"kind":"amend","ts":"2026-09-19T00:00:01Z","target_head":"sha0","finding_id":"cr-od-39c3193c8945","artifact":"diff","perspective":"off","set":{"head":"sha1"},"reason":"re-key"}')
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-file
assert_rc 3 "R16 amend --set head= does not carry a disposition to the new head"

BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$EMPTY_LEDGER_REPO" body-a2-file
assert_rc 3 "39 a posted prior-head outside-diff finding still blocks (operator ruling)"
assert_err_has "not dispositioned" "39 message reports the finding as not dispositioned"
assert_err_has "latest review at prior head shaOLD" "39 message names the governing prior head"
assert_err_has "--head shaOLD" "39 recipe binds the finding to the governing prior head"
assert_err_has "cr-od-39c3193c8945" "39 message lists the finding id"

run_in_repo "$EMPTY_LEDGER_REPO" body-a2
assert_rc 2 "39a unparseable prior body cannot certify (format drift)"
assert_err_has "format drift" "39a message names format drift"

OD_REPO=$(mk_od_repo "$(od_variant '.head="shaOLD"')")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-a2-file
assert_rc 0 "39b a disposition at the governing prior head allows"
assert_verdict 0 "39b un-maskable exit 0 verdict line"
assert_err_has "NOTE — CodeRabbit posted no review at head sha1" "39b NOTE explains the absent current-head review"
assert_err_has "all dispositioned" "39b NOTE confirms the prior review is fully dispositioned"

OD_REPO=$(mk_od_repo "$(od_variant '.head="shaOLD" | .verdict="fixed" | .reason="fixed in deadbeef1234"')")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-a2-file
assert_rc 3 "39b2 a fixed row whose sha cannot be verified against this head stays blocked"

OD_REPO=$(mk_od_repo "$(od_variant '.head="sha1"')")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$OD_REPO" body-a2-file
assert_rc 3 "39b3 a disposition at the wrong head does not clear the finding"

BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$LEDGER_REPO" body-a2-file
assert_rc 3 "39d unrelated ledger rows do not disposition the finding"

OD_A3_ROW_OLD=$(od_variant '.head="shaOLD"')
OD_A3_ROW_NEW=$(od_variant '.finding_id="cr-od-2b1a31ba0692" | .severity="imp" | .file="marketplace/plugins/himmel-ops/README.md" | .line="80-91" | .head="shaOLD2"')
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; BODY_FILE2_OVERRIDE="$OD_RANGE_BODY"
run_in_repo "$EMPTY_LEDGER_REPO" body-a3-file
assert_rc 3 "39e two prior heads, nothing dispositioned, blocks"
assert_err_has "cr-od-39c3193c8945" "39e message lists the older head's finding"
assert_err_has "cr-od-2b1a31ba0692" "39e message lists the newer head's finding"
assert_err_has "--head shaOLD --branch" "39e recipe binds the older finding to shaOLD"
assert_err_has "--head shaOLD2 --branch" "39e recipe binds the newer finding to shaOLD2"

OD_REPO=$(mk_od_repo "$OD_A3_ROW_NEW")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; BODY_FILE2_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$OD_REPO" body-a3-file
assert_rc 3 "39f only the newer prior head dispositioned: the older head's finding still blocks"
assert_err_has "cr-od-39c3193c8945" "39f message names the older head's undispositioned finding"
assert_err_lacks "39f message lists only the undispositioned finding" "39f message must not list the dispositioned newer finding: listed" -F "cr-od-2b1a31ba0692"

OD_REPO=$(mk_od_repo "$OD_A3_ROW_OLD")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; BODY_FILE2_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$OD_REPO" body-a3-file
assert_rc 3 "39g only the older prior head dispositioned: the newer head's finding still blocks"
assert_err_has "cr-od-2b1a31ba0692" "39g message names the newer head's undispositioned finding"

OD_REPO=$(mk_od_repo "$OD_A3_ROW_OLD" "$OD_A3_ROW_NEW")
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; BODY_FILE2_OVERRIDE="$OD_RANGE_BODY"; run_in_repo "$OD_REPO" body-a3-file
assert_rc 0 "39h both prior heads dispositioned allows"
assert_verdict 0 "39h un-maskable exit 0 verdict line"
assert_err_has "all dispositioned" "39h NOTE confirms every prior head is dispositioned"
assert_err_has "shaOLD2" "39h NOTE names the newer prior head"
BODY_FILE_OVERRIDE=; BODY_FILE2_OVERRIDE=

THREADS_OVERRIDE=2
run_in_repo "$LEDGER_REPO" body-a2
assert_rc 3 "39c unresolved threads still block despite an incremental-silent body"
assert_err_has "2 unresolved review thread(s)" "39c unresolved-thread reason is unchanged"
THREADS_OVERRIDE=

DR_HOME=$(mktemp -d "$STUBDIR/dr-home.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
mkdir -p "$DR_HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$DR_HOME/.config/himmel/go-hmac.key"
printf '#!/bin/sh\necho feat/x\n' > "$STUBDIR/gh-branch"; chmod +x "$STUBDIR/gh-branch"
DR_DISP="$SCRIPT_DIR/handover/chief-kit/cr-disposition.sh"
DR_AVAIL='{"kind":"avail","ts":"2026-08-03T00:00:00Z","branch":"feat/x","head":"sha1","model":"codex","status":"ok","artifact":"diff","perspective":"off","responding_model":"gpt-5.5"}'
dr_commit() { git -C "$1" -c user.email=t@t -c user.name=t commit --allow-empty -m "$2" --quiet --no-verify && git -C "$1" rev-parse HEAD; }
dr_repo() {
    DR_REPO=$(mk_od_repo "$DR_AVAIL")
    DR_P=$(dr_commit "$DR_REPO" prior); DR_F=$(dr_commit "$DR_REPO" fix); DR_H=$(dr_commit "$DR_REPO" head)
}
DR_LEG=""
dr_record() {
    local repo="$1" h="$2" ph="$3"; shift 3
    env -u HIMMEL_CONSOLE_JUDGE_NOVERDICT -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY \
        HOME="$DR_HOME" HIMMEL_REPO="$repo" GH_CMD="$STUBDIR/gh-branch" HIMMEL_CONSOLE_LEG="${DR_LEG:-0}" \
        bash "$DR_DISP" drift 42 "$h" "$ph" --body "$DR_BODY" "$@"
}
dr_check_ci() {
    local home_save="$HOME"
    export HOME="$DR_HOME" GH_STUB_PRIOR_SHA="$DR_P"
    HEAD_SHA_OVERRIDE="$DR_H"; MERGE_HEAD_OVERRIDE="$DR_H"
    run_in_repo "$1" body-a2-sha
    export HOME="$home_save"
}

dr_repo
dr_check_ci "$DR_REPO"
assert_rc 2 "11734a a drifted prior-head body with no chief record cannot certify"
assert_err_has "format drift" "11734a message names format drift"
DR_BODY=$(printf '%s\n' "$ERR" | sed -n 's/.*--body \([0-9a-f]\{12\}\) --source.*/\1/p' | head -n 1)
assert_err_has "cr-disposition.sh drift 42 $DR_H $DR_P --body $DR_BODY --source chief --finding" "11734a message prints the chief's record recipe for this head, the drifted head and its body"
if [ "${#DR_BODY}" -eq 12 ]; then pass "11734a the recipe names a 12-hex body digest"; else fail "11734a the recipe names a 12-hex body digest" "got '$DR_BODY'"; fi

dr_repo
KP=HIMMEL
dr_out=$(dr_record "$DR_REPO" "$DR_H" "$DR_P" --source chief --finding "fixed@$DR_F" --finding follow-up:"$KP"-11734 2>&1); dr_rc=$?
if [ "$dr_rc" -eq 0 ]; then pass "11734b the chief records the drift disposition"; else fail "11734b the chief records the drift disposition" "rc=$dr_rc: $dr_out"; fi
dr_check_ci "$DR_REPO"
assert_rc 0 "11734b the chief's record at the PR head lets the drifted body pass"
assert_verdict 0 "11734b un-maskable exit 0 verdict line"
assert_err_has "chief's disposition at head $DR_H" "11734b NOTE names the chief record and the head"

dr_repo
dr_record "$DR_REPO" "$DR_F" "$DR_P" --source chief --finding "fixed@$DR_F" >/dev/null 2>&1 || fail "11734c the record at another head was written" "drift record refused"
dr_check_ci "$DR_REPO"
assert_rc 2 "11734c a chief record at another PR head still cannot certify"

dr_repo
dr_record "$DR_REPO" "$DR_H" "$DR_F" --source chief --finding disproved >/dev/null 2>&1 || fail "11734d the record for another drifted head was written" "drift record refused"
dr_check_ci "$DR_REPO"
assert_rc 2 "11734d a chief record for another drifted head still cannot certify"

dr_repo
dr_record "$DR_REPO" "$DR_H" "$DR_P" --source chief --finding disproved >/dev/null 2>&1 || fail "11734e the record to edit was written" "drift record refused"
dr_led="$DR_REPO/.git/cr-critic-scores.jsonl"
jq -c 'if .kind == "amend" and (.set.disposition // "" | startswith("drift:")) then .set.disposition = "drift:disproved,disproved" else . end' "$dr_led" > "$dr_led.new" || fail "11734e the record was edited" "jq failed"
mv "$dr_led.new" "$dr_led" || fail "11734e the edited record was put in place" "mv failed"
dr_check_ci "$DR_REPO"
assert_rc 2 "11734e an edited chief record (its mac no longer matches) cannot certify"
assert_err_has "carries no valid mac" "11734e the refusal names the mac"

dr_repo
dr_record "$DR_REPO" "$DR_H" "$DR_P" --source chief --finding disproved >/dev/null 2>&1 || fail "11734h the record for the first body was written" "drift record refused"
export GH_STUB_PRIOR_BODY="Outside diff range comments (3)"
dr_check_ci "$DR_REPO"
unset GH_STUB_PRIOR_BODY
assert_rc 2 "11734h the body at the drifted head changed after the ruling: the old record cannot certify"
assert_err_has "no chief drift record for PR #42 at head $DR_H for the body" "11734h the refusal asks for a record of the new body"
assert_err_lacks "11734h the new body has its own digest" "11734h the new body must not reuse the ruled digest" -F -- "--body $DR_BODY "

dr_repo
dr_led="$DR_REPO/.git/cr-critic-scores.jsonl"
dr_fid="cr-drift-$DR_BODY"
dr_mac=$(HOME="$DR_HOME" bash -c '. "$1/lib/go-gate.sh" && go_msg_mac himmel-disposition-v1 "$2"' _ "$SCRIPT_DIR" "42|$DR_H|feat/x|$dr_fid|$DR_P|drift:fixed@$DR_P|console:t|")
jq -nc --arg ph "$DR_P" --arg fid "$dr_fid" --arg h "$DR_H" --arg mac "$dr_mac" --arg d "drift:fixed@$DR_P" \
    '{kind:"amend",ts:"2026-11-28T00:00:00Z",branch:"feat/x",target_head:$ph,finding_id:$fid,artifact:"diff",perspective:"off",set:{disposition:$d},source:"console:t",attest:[],pr:42,head:$h,mac:$mac}' > "$dr_led.row" || fail "11734i the signed row was built" "jq failed"
cat "$dr_led" "$dr_led.row" > "$dr_led.new" || fail "11734i the signed row was added" "cat failed"
mv "$dr_led.new" "$dr_led" || fail "11734i the ledger was put in place" "mv failed"
dr_check_ci "$DR_REPO"
assert_rc 2 "11734i a signed record whose fixed sha is the drifted head itself cannot certify"
assert_err_has "is not after the drifted head" "11734i check-ci rechecks the fixed sha, not only the mac"

dr_repo
dr_out=$(dr_record "$DR_REPO" "$DR_H" "$DR_P" --source chief --finding "fixed@$DR_P" 2>&1); dr_rc=$?
if [ "$dr_rc" -eq 2 ] && grep -qF "is not after the drifted head" <<<"$dr_out"; then pass "11734f a fixed sha that is not after the drifted head is refused"; else fail "11734f a fixed sha that is not after the drifted head is refused" "rc=$dr_rc: $dr_out"; fi
dr_check_ci "$DR_REPO"
assert_rc 2 "11734f nothing was recorded, so the body still cannot certify"

dr_repo
dr_out=$(DR_LEG=1 dr_record "$DR_REPO" "$DR_H" "$DR_P" --source chief --finding disproved 2>&1); dr_rc=$?
if [ "$dr_rc" -eq 3 ]; then pass "11734g a chief-spawned worker cannot record the drift disposition"; else fail "11734g a chief-spawned worker cannot record the drift disposition" "rc=$dr_rc: $dr_out"; fi
dr_check_ci "$DR_REPO"
assert_rc 2 "11734g the refused record leaves the body uncertified"

run body-outside --threads-only
assert_rc 3 "40 threads-only outside-diff body finding blocks"
assert_err_has "outside-diff-range finding" "40 threads-only outside-diff reason printed"
assert_grep_lacks "40 threads-only still skips gh pr checks" "args.log: $(cat "$STUBDIR/args.log")" -- 'checks' "$STUBDIR/args.log"

THREADS_OVERRIDE=latethread
run register-then-green --threads-only
assert_rc 3 "41 threads-only re-verifies threads after CodeRabbit concludes"
assert_err_has "unresolved review thread" "41 threads-only late-thread reason printed"
assert_grep_lacks "41 threads-only late-thread case still skips gh pr checks" "args.log: $(cat "$STUBDIR/args.log")" -- 'checks' "$STUBDIR/args.log"

HEAD_OVERRIDE=moving
run register-then-green --threads-only
assert_rc 2 "42 threads-only head moved during the run rc 2"
assert_err_has "PR head moved during the run" "42 threads-only head-moved message"

run body-empty
assert_rc 0 "43 benign zero-head-review shape stays green"
assert_out_has "all checks green + all review threads resolved" "43 benign shape reaches normal success"

run cr-completed
assert_rc 0 "89 completed status with a PR-wide review present stays green"

CR_APP_OVERRIDE=0
run cr-absent
assert_rc 0 "53 adopter without CodeRabbit: absent status is not a blocker"

CR_APP_OVERRIDE=0
THREADS_OVERRIDE=2
run register-then-green
assert_rc 3 "54 without CodeRabbit, unresolved HUMAN threads still block"

CR_APP_OVERRIDE=0
THREADS_OVERRIDE=fail
run register-then-green
assert_rc 2 "55 without CodeRabbit, an unreadable thread state still blocks (fail-closed)"

CR_APP_OVERRIDE=0
THREADS_OVERRIDE=2
run red --threads-only
assert_rc 3 "56 without CodeRabbit, --threads-only still blocks on unresolved threads"

CR_APP_OVERRIDE=0
run cr-absent
assert_rc 0 "57 adopter clean run succeeds"
assert_grep_lacks "57 disarmed gate is silent about CodeRabbit" "output mentioned CodeRabbit: $ERR" -i "coderabbit" <<<"$OUT$ERR"

export ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1
THREADS_OVERRIDE=fail
run register-then-green
assert_rc 2 "58 armed bypass env does not open a block-case"
unset ARMAUTOMERGE CR_MERGE_GATE_OK

run red --max-wait soon
assert_rc 64 "94 non-numeric --max-wait rc 64"
assert_err_has "--max-wait must be a non-negative integer" "94 max-wait validation message"
assert_verdict 64 "94 verdict line on a bad --max-wait"

run red --max-wait
assert_rc 64 "95 --max-wait with no value rc 64"
assert_err_has "--max-wait needs a value" "95 max-wait needs-a-value message"
assert_verdict 64 "95 verdict line on a missing --max-wait value"

run blocking-cr-decidable --max-wait 0
assert_rc 0 "96 early decidable exit rc 0 (matches instant-green)"
assert_err_has "ending the watch early" "96 early-exit message printed"

run blocking-cap-pending --max-wait 4
assert_rc 2 "97 cap with non-CodeRabbit pending rc 2"
assert_err_has "watch cap reached (" "97 cap message printed"
assert_err_has "non-CodeRabbit checks still pending" "97 cap-with-pending refusal"

run blocking-cap-red --max-wait 4
assert_rc 1 "98 cap with a failed check rc 1"
assert_err_has "watch cap reached (" "98 cap message printed on the red path too"
assert_err_has "checks FAILED" "98 red_exit fires after the bounded watch"

: > "$STUBDIR/sleep.log"
POLL_OVERRIDE=50
SLEEP_CMD_OVERRIDE=recorded_nap
BASH_ENV="$STUBDIR/fake-clock.sh" REC_SLEEP_LOG="$STUBDIR/sleep.log" run_in_repo "$PWD" blocking-cap-pending --max-wait 4
assert_rc 2 "99 cap still fires with a POLL larger than --max-wait"
assert_err_has "watch cap reached (" "99 cap message printed despite the large poll"
rec_sleep_stats
if [ "$REC_SLEEP_BAD" -eq 0 ] && [ "$REC_SLEEP_MAX" -gt 0 ] && [ "$REC_SLEEP_SUM" -le 4 ]; then
    pass "99 max-wait does not overshoot by a full POLL interval"
else
    fail "99 max-wait does not overshoot by a full POLL interval" "sum=${REC_SLEEP_SUM}s waits=[${REC_SLEEP_LINES}] want 1..4s (POLL=50s)"
fi

run blocking-cr-substring --max-wait 4
assert_rc 2 "100 substring-named pending check keeps watch_decidable false"
assert_err_has "watch cap reached (" "100 cap message printed, not an early decidable exit"
assert_err_has "non-CodeRabbit checks still pending" "100 cap-with-pending refusal"

POLL_OVERRIDE=0
SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
run blocking-cap-pending --max-wait 2
assert_rc 2 "101 POLL=0 still reaches the cap-with-pending refusal"
sleeps=$(wc -l < "$STUBDIR/sleepcount" 2>/dev/null); sleeps=${sleeps:-0}
if [ "$sleeps" -ge 1 ] && [ "$sleeps" -le 6 ]; then
    pass "101 POLL=0 does not sleep-fork-storm (floored to ~1/s)"
else
    fail "101 POLL=0 does not sleep-fork-storm (floored to ~1/s)" "sleep calls=$sleeps want 1..6 for a 2s cap"
fi

run red --max-wait 5
assert_rc 1 "102 fast red still resolves via the real-verdict path"
assert_err_has "checks FAILED" "102 red_exit fires (rc/stderr not discarded)"
assert_err_lacks "102 does not fall through to the cap path" "stderr: $ERR" -iF -- "watch cap reached"

run watch-error --max-wait 5
assert_rc 2 "103 fast gh-error still resolves via the real-verdict path"
assert_err_has "cannot evaluate the gate" "103 real gh stderr reaches the caller"
assert_err_lacks "103 does not fall through to the cap path" "stderr: $ERR" -iF -- "watch cap reached"

: > "$STUBDIR/watch-pid"
rm -f "$STUBDIR/completed-naturally"
GH_STUB_CAP_SLEEP=8 run blocking-cap-pending --max-wait 6
assert_rc 2 "104 cap still fires"
watch_pid=$(cat "$STUBDIR/watch-pid" 2>/dev/null)
orphan_leaked=0
for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45; do
    [ -e "$STUBDIR/completed-naturally" ] && { orphan_leaked=1; break; }
    sleep 0.2
done
if [ -n "$watch_pid" ] && [ "$orphan_leaked" -eq 0 ]; then
    pass "104 early stop does not leave the inner gh process running"
else
    fail "104 early stop does not leave the inner gh process running" "watch_pid=${watch_pid:-<missing>}; completed-naturally marker leaked=$orphan_leaked (orphan kept running past its sleep)"
fi

# shellcheck disable=SC2016  # literal text to grep for in $SCRIPT, not a shell expansion
if grep -Eq 'while +kill -0 "\$wpid"' "$SCRIPT"; then
    fail "105 kill -0 removed as watch_round's liveness probe" "kill -0 \"\$wpid\" still gates the poll loop in $SCRIPT"
else
    pass "105 kill -0 removed as watch_round's liveness probe"
fi
# shellcheck disable=SC2016  # literal text to grep for in $SCRIPT, not a shell expansion
if grep -Fq 'while [ ! -f "$rc_file" ]' "$SCRIPT" && grep -Fq 'mv -f "$rc_file.tmp" "$rc_file"' "$SCRIPT"; then
    pass "105b watch_round polls an atomically-written rc sentinel file"
else
    fail "105b watch_round polls an atomically-written rc sentinel file" "sentinel write/poll pattern not found in $SCRIPT"
fi

# shellcheck disable=SC2016  # literal text to grep for in $SCRIPT, not a shell expansion
if grep -Fq 'trap '"'"'kill "$gh_pid" 2>/dev/null'"'"' TERM' "$SCRIPT"; then
    pass "106 watch_round arms a TERM trap on gh independent of the pid sidecar"
else
    fail "106 watch_round arms a TERM trap on gh independent of the pid sidecar" "TERM trap on \$gh_pid not found in $SCRIPT"
fi
rm -f "$STUBDIR/completed-naturally" "$STUBDIR/watch-pid" "$STUBDIR/term-trap-fired" "$STUBDIR/term-trap-ready"
(
    gh_rc=1
    trap 'printf "%s\n" "$gh_rc" >/dev/null 2>&1' EXIT
    (
        GH_STUB_MODE=blocking-cap-pending GH_STUB_ARGS="$STUBDIR/args.log" \
        PATH="$STUBDIR:$PATH" \
        exec gh pr checks --watch --fail-fast
    ) 2>/dev/null &
    gh_pid=$!
    trap 'kill "$gh_pid" 2>/dev/null; : > "$STUBDIR/term-trap-fired"' TERM
    : > "$STUBDIR/term-trap-ready"
    wait "$gh_pid"; gh_rc=$?
    exit "$gh_rc"
) &
no_sidecar_wpid=$!
for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50; do
    [ -e "$STUBDIR/term-trap-ready" ] && break
    sleep 0.1
done
[ -e "$STUBDIR/term-trap-ready" ] || fail "106 TERM trap readiness" "wrapper did not arm its trap before the timeout"
kill "$no_sidecar_wpid" 2>/dev/null
no_sidecar_leaked=0
for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
    [ -e "$STUBDIR/completed-naturally" ] && { no_sidecar_leaked=1; break; }
    sleep 0.2
done
wait "$no_sidecar_wpid" 2>/dev/null
if [ "$no_sidecar_leaked" -eq 0 ]; then
    pass "106 TERM trap kills gh even with no pid sidecar at all"
else
    fail "106 TERM trap kills gh even with no pid sidecar at all" "completed-naturally marker leaked — gh survived the wrapper with no sidecar to fall back on"
fi
if [ -e "$STUBDIR/term-trap-fired" ]; then
    pass "106b the TERM trap itself actually executes on early stop"
else
    fail "106b the TERM trap itself actually executes on early stop" "term-trap-fired marker never appeared — the trap did not run"
fi

run blocking-cap-extend --max-wait 5
assert_rc 0 "2907-a a slow-but-healthy shard resolves after the one-time extension"
assert_err_has "WAITING 1 pending (unit-tests) — extending once" "2907-a WAITING notice names the pending count and job"
assert_out_has "all checks green + all review threads resolved" "2907-a eventual green verdict"

run blocking-cap-pending --max-wait 4
assert_rc 2 "2907-b a check that never resolves still exits 2 after the one extension"
waiting_count=$(printf '%s' "$ERR" | grep -c "WAITING")
if [ "$waiting_count" -eq 1 ]; then
    pass "2907-b extends exactly once, not infinitely"
else
    fail "2907-b extends exactly once, not infinitely" "WAITING appeared $waiting_count times, want 1"
fi
assert_err_has "still pending (unit-tests)" "2907-b the exit-2 line names the pending job"
assert_err_has "DEADLINE-PENDING" "2907-b the exit-2 line names a deadline-with-pending, not an error"

rm -f "$STUBDIR/completed-naturally"
: > "$STUBDIR/sleep.log"
POLL_OVERRIDE=1
SETTLE_OVERRIDE=1
SLEEP_CMD_OVERRIDE=shared_watch_nap
BASH_ENV="$STUBDIR/fake-clock.sh" REC_SLEEP_LOG="$STUBDIR/sleep.log" run green-then-slow --max-wait 3
assert_rc 2 "4131-b settle + slow round 2 hits the deadline with pending, rc 2"
assert_err_has "DEADLINE-PENDING" "4131-b the verdict names the deadline-with-pending"
[ "$(cat "$STUBDIR/watch")" -ge 2 ] || fail "4131-b second watch" "the slow round never started"
rec_sleep_stats
if [ -e "$STUBDIR/completed-naturally" ]; then
    fail "4131-b shared deadline" "the slow second watch completed naturally"
fi
if [ "$REC_SLEEP_BAD" -eq 0 ] && [ "$REC_SLEEP_SUM" -le 3 ]; then
    pass "4131-b settle and round 2 share the --max-wait deadline"
else
    fail "4131-b settle and round 2 share the --max-wait deadline" "sum=${REC_SLEEP_SUM}s waits=[${REC_SLEEP_LINES}] want <=3s for --max-wait 3"
fi

rm -f "$STUBDIR/completed-naturally"
: > "$STUBDIR/sleep.log"
POLL_OVERRIDE=1
SLEEP_CMD_OVERRIDE=recorded_nap
BASH_ENV="$STUBDIR/fake-clock.sh" REC_SLEEP_LOG="$STUBDIR/sleep.log" run blocking-cap-pending --max-wait 2
assert_rc 2 "4131-c deadline mid-extension rc 2"
rec_sleep_stats
if [ -e "$STUBDIR/completed-naturally" ]; then
    fail "4131-c shared deadline" "a bounded watch completed naturally"
fi
if [ "$REC_SLEEP_BAD" -eq 0 ] && [ "$REC_SLEEP_SUM" -le 2 ]; then
    pass "4131-c --max-wait bounds cap + extension together"
else
    fail "4131-c --max-wait bounds cap + extension together" "sum=${REC_SLEEP_SUM}s waits=[${REC_SLEEP_LINES}] want <=2s for --max-wait 2"
fi
assert_err_has "extending once" "4131-c the extension started inside the deadline"
assert_err_has "DEADLINE-PENDING" "4131-c the verdict says pending, not broken"

SETTLE_OVERRIDE=0
POLL_OVERRIDE=1
SLEEP_CMD_OVERRIDE="sleep"
run blocking-long-pending --max-wait 08
assert_rc 2 "4131-e --max-wait 08 reads as decimal 8 and runs to the deadline"
assert_err_has "extending once" "4131-e the run reached the deadline arithmetic (cap + extension)"
assert_err_has "the 8s --max-wait deadline passed" "4131-e the deadline is decimal 8 seconds"
assert_err_lacks "4131-e no arithmetic error on a leading-zero --max-wait" "value too great for base" -iF "value too great for base"

: > "$STUBDIR/sleep.log"
POLL_OVERRIDE=1
SETTLE_OVERRIDE=5
SLEEP_CMD_OVERRIDE=recorded_nap
BASH_ENV="$STUBDIR/fake-clock.sh" REC_SLEEP_LOG="$STUBDIR/sleep.log" run green-then-slow --max-wait 5
assert_rc 2 "4131-d a deadline cutting the settle window short is rc 2, never green"
assert_err_has "settle window" "4131-d the verdict names the truncated settle window"
assert_err_has "DEADLINE-PENDING" "4131-d the verdict says pending, not broken"
rec_sleep_stats
if [ "$REC_SLEEP_BAD" -eq 0 ] && [ "$REC_SLEEP_MAX" -lt 5 ] && [ "$REC_SLEEP_SUM" -le 5 ]; then
    pass "4131-d the truncated settle stays inside --max-wait"
else
    fail "4131-d the truncated settle stays inside --max-wait" "max=${REC_SLEEP_MAX}s sum=${REC_SLEEP_SUM}s waits=[${REC_SLEEP_LINES}] want max<5s and sum<=5s for --max-wait 5"
fi

run register-then-green --settle 30 --max-wait 10
assert_rc 64 "4136-a --max-wait below --settle is a usage error (exit 64)"
assert_err_has "--max-wait (10s) is below --settle (30s)" "4136-a the refusal names both values"
assert_grep_lacks "4136-a no gh call is made for a refused command line" "gh was called" -q . "$STUBDIR/args.log"
SETTLE_OVERRIDE=30
CHECK_CI_MAX_WAIT=10 run register-then-green
assert_rc 64 "4136-a CHECK_CI_MAX_WAIT below CHECK_CI_SETTLE is refused too"
run register-then-green --settle 5 --max-wait 5
if [ "$RC" -eq 0 ] || [ "$RC" -eq 2 ]; then pass "4136-a --max-wait equal to --settle is accepted"; else fail "4136-a --max-wait equal to --settle is accepted" "rc=$RC want 0 (green) or 2 (deadline), not a usage error or a crash"; fi
assert_err_lacks "4136-a the equal boundary is not refused as below --settle" "refusal text present" -F "is below --settle"
run register-then-green --settle 30 --max-wait 0
assert_rc 0 "4136-a --max-wait 0 (unbounded) is accepted with any --settle"

CHECK_CI_DISTINCT_DEADLINE=1 run blocking-long-pending --max-wait 4
assert_rc 7 "4136-b opted in: a deadline with checks still pending exits 7"
assert_err_has "DEADLINE-PENDING" "4136-b opted in: the verdict line is unchanged"
CHECK_CI_DISTINCT_DEADLINE=1 run blocking-cap-red --max-wait 4
assert_rc 1 "4136-b opted in: a red at the cap is still exit 1, never the deadline code"
POLL_OVERRIDE=1
SETTLE_OVERRIDE=5
SLEEP_CMD_OVERRIDE="sleep"
CHECK_CI_DISTINCT_DEADLINE=1 run green-then-slow --max-wait 5
assert_rc 7 "4136-b opted in: a deadline cutting the settle window short exits 7"
CHECK_CI_DISTINCT_DEADLINE=0 run blocking-long-pending --max-wait 4
assert_rc 2 "4136-b not opted in: DEADLINE-PENDING stays exit 2 for every other caller"

BUDGET_PREFLIGHT_OVERRIDE=1
RL_PROBE_OVERRIDE="$STUBDIR/rl-probe"; rm -f "$RL_PROBE_OVERRIDE"
RL_ONCE_OVERRIDE="$STUBDIR/rl-once"; rm -f "$RL_ONCE_OVERRIDE"
run register-then-green --max-wait 10
assert_rc 2 "4136-c a rate-limit reset beyond the REMAINING budget is exit 2"
assert_err_has "longer than the" "4136-c the refusal names the budget bound"
assert_err_lacks "4136-c the recovery did not sleep past the deadline" "a sleep was taken" -F "sleeping"

run blocking-cap-red --max-wait 4
assert_rc 1 "2907-c a failed check at cap still exits 1 immediately"
assert_err_lacks "2907-c no WAITING notice on a genuinely red cap" "stderr: $ERR" -iF -- "WAITING"

if grep -Fq 'CHECK_CI_MAX_WAIT:-900' "$SCRIPT"; then
    pass "2907-d default --max-wait raised to 900s"
else
    fail "2907-d default --max-wait raised to 900s" "MAX_WAIT default is not 900 in $SCRIPT"
fi

MPR_OVERRIDE=dependabot
run cr-absent
assert_rc 0 "2278-a dependabot PR passes with no CodeRabbit review"
assert_err_has "NOTE — CodeRabbit absent" "2278-a absent status is the plain NOTE (classifier deleted)"

MPR_OVERRIDE=graph
run cr-absent
assert_rc 0 "2278-b graphify-artifact PR passes with no CodeRabbit review"
assert_err_has "NOTE — CodeRabbit absent" "2278-b absent status is the plain NOTE (classifier deleted)"

MPR_OVERRIDE=graph-plus-code
run cr-absent
assert_rc 0 "2278-c artifact paths PLUS a code path — advisory now regardless of shape"

MPR_OVERRIDE=none
run cr-absent
assert_rc 0 "2278-d ordinary code PR is advisory-only on an absent review"

MPR_OVERRIDE=dep-impostor
run cr-absent
assert_rc 0 "2278-e dependabot login without is_bot — advisory regardless"

MPR_OVERRIDE=probe-fail
run cr-absent
assert_rc 0 "2278-f an erroring author/files probe — advisory regardless"

MPR_OVERRIDE=garbage
run cr-absent
assert_rc 0 "2278-g a sentinel-less probe response — advisory regardless"

MPR_OVERRIDE=globname
run cr-absent
assert_rc 0 "2278-h a glob-named path — advisory regardless"

MPR_OVERRIDE=empty
run cr-absent
assert_rc 0 "2278-l an empty file list — advisory regardless"

MPR_OVERRIDE=truncated
run cr-absent
assert_rc 0 "2278-m a truncated file list — advisory regardless"

MPR_OVERRIDE=dependabot
run cr-ratelimited
assert_rc 0 "2278-n a rate-limited App is advisory, for every PR"

MPR_OVERRIDE=dependabot
run cr-failure
assert_rc 0 "2278-o a failed App status is advisory-only now, for every PR"

MPR_OVERRIDE=dependabot
run cr-pending
assert_rc 0 "2278-p a pending App review is advisory-only now, for every PR"

MPR_OVERRIDE=dependabot
run body-outside
assert_rc 3 "2278-q an outside-diff body finding still blocks a machine-generated PR"
assert_err_has "outside-diff-range finding" "2278-q the body-finding reason is still printed"

MPR_OVERRIDE=graph-single
run cr-absent
assert_rc 0 "2278-r a single-artifact diff is still the class"

MPR_OVERRIDE=dependabot
THREADS_OVERRIDE=2
run cr-absent
assert_rc 3 "2278-i unresolved threads still block a machine-generated PR"

MPR_OVERRIDE=dependabot
run red
assert_rc 1 "2278-j a red check still blocks a machine-generated PR"

MPR_OVERRIDE=dependabot
DECISION_OVERRIDE=CHANGES_REQUESTED
run cr-absent
assert_rc 3 "2278-k CHANGES_REQUESTED still blocks a machine-generated PR"


CR_APP_OVERRIDE=""
run_in_repo "$BROKEN_MARKER_REPO" cr-absent
assert_rc 0 "2380-a a broken himmel.coderabbit marker warns but never blocks"
assert_err_has "himmel.coderabbit marker holds a value git cannot parse" \
    "2380-a the warning names the actual cause"
assert_err_has "git config --local --unset himmel.coderabbit" \
    "2380-a the warning carries the fix for a repo that has no CodeRabbit"

CR_APP_OVERRIDE=""
run_in_repo "$EMPTY_LEDGER_REPO" cr-absent
assert_rc 0 "2380-b real adopter (no marker, no override) is still green"
assert_grep_lacks "2380-b a real adopter still hears nothing about CodeRabbit" "output mentioned CodeRabbit: $ERR" -i "coderabbit" <<<"$OUT$ERR"

CR_APP_OVERRIDE=""
CR_PROFILE_OVERRIDE=none
run_in_repo "$BROKEN_MARKER_REPO" cr-absent
assert_rc 0 "2380-c CR_PROFILE=none over a broken marker is still green"
assert_err_lacks "2380-c an explicit opt-out suppresses the broken-marker warning" "warned anyway: $ERR" -F "himmel.coderabbit marker holds a value"

CR_APP_OVERRIDE=""
run_in_repo "$CR_YAML_UNARMED_REPO" cr-absent
assert_rc 2 "2769-a a declared-CodeRabbit repo left unarmed fails loud (CR-UNARMED)"
assert_err_has "CR-UNARMED" "2769-a the summary line names CR-UNARMED"
assert_err_has "git config --local himmel.coderabbit true" "2769-a the line carries the fix"

CR_APP_OVERRIDE=0
run_in_repo "$CR_YAML_UNARMED_REPO" cr-absent
assert_rc 0 "2769-b CR_APP=0 bypasses CR-UNARMED even with .coderabbit.yaml present"

CR_APP_OVERRIDE=""
run_in_repo "$EMPTY_LEDGER_REPO" cr-absent
assert_rc 0 "2769-c an adopter with no .coderabbit.yaml stays default-disarmed (no CR-UNARMED)"
assert_err_lacks "2769-c no .coderabbit.yaml -> no CR-UNARMED line" "printed anyway: $ERR" -F "CR-UNARMED"

cat > "$STUBDIR/coderabbit" <<'CRBINEOF'
#!/usr/bin/env bash
printf 'invoked: %s\n' "$*" >> "${CR_CLI_MARKER:?}"
exit 0
CRBINEOF
chmod +x "$STUBDIR/coderabbit"
CR_CLI_MARKER="$STUBDIR/coderabbit-invoked"
export CR_CLI_MARKER
: > "$CR_CLI_MARKER"

THREADS_OVERRIDE=0
run register-then-green
assert_rc 0 "2704-a all threads resolved is green"
if [ -s "$CR_CLI_MARKER" ]; then
    fail "2704-a check-ci never shells out to a coderabbit CLI" "CLI was invoked: $(cat "$CR_CLI_MARKER")"
else
    pass "2704-a check-ci never shells out to a coderabbit CLI"
fi

: > "$CR_CLI_MARKER"
THREADS_OVERRIDE=1
run register-then-green
assert_rc 3 "2704-b one unresolved thread refuses despite green checks"
assert_err_has "1 unresolved review thread(s)" "2704-b refusal names the thread count"
if [ -s "$CR_CLI_MARKER" ]; then
    fail "2704-b the refusal comes from the thread query, not a CLI" "CLI was invoked: $(cat "$CR_CLI_MARKER")"
else
    pass "2704-b the refusal comes from the thread query, not a CLI"
fi

rm -f "$STUBDIR/coderabbit" "$CR_CLI_MARKER"
unset CR_CLI_MARKER

RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "3381-a a required check that never reports exits 5"
assert_verdict 5 "3381-a exactly one verdict line, exit=5"
assert_err_has "codeowner-review-gate" "3381-a the refusal names the missing required check"
assert_err_has "MERGE-BLOCKED" "3381-a the operator-visible MERGE-BLOCKED line is printed"
if [ "$(alert_count)" = 1 ]; then pass "3381-a exactly one alert sent"; else fail "3381-a exactly one alert sent" "count=$(alert_count)"; fi
if grep -q '^555 MERGE-BLOCKED octo/demo#42 @sha1: .*codeowner-review-gate' "$STUBDIR/alerts.log"; then
    pass "3381-a the DM goes to the first positive allowFrom id and names repo/PR/head/rule"
else
    fail "3381-a the DM goes to the first positive allowFrom id and names repo/PR/head/rule" "$(cat "$STUBDIR/alerts.log")"
fi
if grep -q 'no merge was tried' "$STUBDIR/alerts.log" && [ "$(grep -c 'will refuse' "$STUBDIR/alerts.log")" = 0 ]; then
    pass "11356-wording the never-reported DM says no merge was tried"
else
    fail "11356-wording the never-reported DM says no merge was tried" "$(cat "$STUBDIR/alerts.log")"
fi

RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests
pass:codeowner-review-gate"
run cr-completed --grace 0
assert_rc 0 "3381-b control: the required check reported green -> exit 0"
if [ "$(alert_count)" = 0 ]; then pass "3381-b control: no alert on a green PR"; else fail "3381-b control: no alert on a green PR" "count=$(alert_count)"; fi

RULES_OVERRIDE=none; CLASSIC_OVERRIDE="ctx:legacy-required"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "3381-c a classic-protection-only required check is read (union) and its absence exits 5"
assert_err_has "legacy-required" "3381-c the refusal names the classic-protection check"

RULES_OVERRIDE=denied
run cr-completed --grace 0
assert_rc 5 "3381-d an unreadable ruleset read fails closed with exit 5"
assert_err_has "required-set unreadable" "3381-d the refusal says the required set is unreadable"
if [ "$(alert_count)" = 1 ]; then pass "3381-d one alert for a permission-denied set"; else fail "3381-d one alert for a permission-denied set" "count=$(alert_count)"; fi

RULES_OVERRIDE=fail
run cr-completed --grace 0
assert_rc 5 "3381-d a 5xx ruleset read still fails closed with exit 5"
assert_err_has "transient" "3381-d a 5xx is named transient"
if [ "$(alert_count)" = 0 ]; then pass "3381-d no alert for a transient (5xx) unreadable set"; else fail "3381-d no alert for a transient (5xx) unreadable set" "count=$(alert_count)"; fi

CLASSIC_OVERRIDE=fail
run cr-completed --grace 0
assert_rc 5 "3381-e a 403 on classic protection fails closed (only 404 means none)"
assert_err_has "required-set unreadable" "3381-e names the unreadable set"
if [ "$(alert_count)" = 1 ]; then pass "3381-e a permission-denied read still sends exactly one alert"; else fail "3381-e a permission-denied read still sends exactly one alert" "count=$(alert_count)"; fi

RULES_OVERRIDE=ratelimit
run cr-completed --grace 5
assert_rc 5 "3381-g a rate-limited required-set read still refuses the merge (exit 5)"
assert_err_has "transient" "3381-g the refusal names the read failure transient"
if [ "$(alert_count)" = 0 ]; then pass "3381-g a rate-limited required-set read sends no alert"; else fail "3381-g a rate-limited required-set read sends no alert" "count=$(alert_count)"; fi
_g_reads=$(grep -c 'rules/branches/main' "$STUBDIR/args.log")
if [ "$_g_reads" -ge 3 ] && [ "$_g_reads" -le 8 ]; then pass "3381-g the read is retried within the --grace bound"; else fail "3381-g the read is retried within the --grace bound" "reads=$_g_reads"; fi

RULES_OVERRIDE=baseratelimit
run cr-completed --grace 0
assert_rc 5 "3381-j a rate-limited base-branch lookup still refuses the merge (exit 5)"
assert_err_has "transient" "3381-j the refusal names the base-branch read failure transient"
if [ "$(alert_count)" = 0 ]; then pass "3381-j a rate-limited base-branch lookup sends no alert"; else fail "3381-j a rate-limited base-branch lookup sends no alert" "count=$(alert_count)"; fi

RULES_OVERRIDE="ratelimit-n:2:unit-tests"
run cr-completed --grace 5
assert_rc 0 "3381-h a rate limit that recovers on the retry reaches the real verdict (exit 0)"
if [ "$(alert_count)" = 0 ]; then pass "3381-h a recovered read sends no alert"; else fail "3381-h a recovered read sends no alert" "count=$(alert_count)"; fi

RULES_OVERRIDE="ratelimit-n:2:codeowner-review-gate"
run cr-completed --grace 5
assert_rc 5 "3381-i after a recovered read a missing required check still exits 5"
assert_err_has "never reported" "3381-i the refusal names the missing check, not the read"
if [ "$(alert_count)" = 1 ]; then pass "3381-i the missing required check sends its one alert"; else fail "3381-i the missing required check sends its one alert" "count=$(alert_count)"; fi

RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests
fail:codeowner-review-gate"
SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
run cr-completed
assert_rc 1 "3381-f a FAILED required check exits 1"
assert_err_has "codeowner-review-gate" "3381-f the refusal names the failed required check"
if [ "$(wc -l < "$STUBDIR/sleepcount" | tr -d ' ')" = 0 ]; then pass "3381-f a failed required check is never slept on"; else fail "3381-f a failed required check is never slept on" "sleeps=$(wc -l < "$STUBDIR/sleepcount")"; fi
if [ "$(alert_count)" = 1 ]; then pass "3381-f one alert for a failed required check"; else fail "3381-f one alert for a failed required check" "count=$(alert_count)"; fi
if grep -q 'no merge was tried' "$STUBDIR/alerts.log" && [ "$(grep -c 'will refuse' "$STUBDIR/alerts.log")" = 0 ]; then
    pass "11356-wording the FAILED DM says no merge was tried"
else
    fail "11356-wording the FAILED DM says no merge was tried" "$(cat "$STUBDIR/alerts.log")"
fi

export GH_STUB_FAILLINKS='codeowner-review-gate\thttps://github.com/octo/demo/actions/runs/777/job/4242\nunit-tests\thttps://ci.example/build/9\n'
RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests
fail:codeowner-review-gate"
run cr-completed
assert_rc 1 "4071-a a FAILED required check still exits 1"
assert_err_has "gh api --allow-escape-sequences repos/octo/demo/actions/jobs/4242/logs" "4071-a the failed job's log command is printed"
if grep -qF 'jobs/9/logs' <<< "$ERR"; then fail "4071-b a non-Actions link names no job log"; else pass "4071-b a non-Actions link names no job log"; fi
unset GH_STUB_FAILLINKS

FL9183="$READY_CHECK_FAIL_LEDGER"
export GH_STUB_FAILLINKS='shell-unit (ubuntu-latest)\thttps://github.com/octo/demo/actions/runs/777/job/4242\n'
export CI_FAIL_RECORD_IMPACTED="$STUBDIR/impacted.txt"
printf '%s\n' scripts/test-x.sh scripts/test-y.sh > "$CI_FAIL_RECORD_IMPACTED"
export GH_STUB_MANIFEST='ran 1 scripts/test-x.sh\nran 0 scripts/test-y.sh\nran 2 scripts/test-z.sh\n'
rm -f "$FL9183"
RULES_OVERRIDE="req:shell-unit (ubuntu-latest)"; CHECKS_OVERRIDE="fail:shell-unit (ubuntu-latest)"
run cr-completed
assert_rc 1 "9183-a a FAILED required check still exits 1"
if [ "$(jq -c 'select(.kind == "fail") | [.repo, .pr, .head, .suite, .run, .rc]' "$FL9183" 2>/dev/null)" = '["octo/demo",42,"sha1","scripts/test-x.sh",777,1]' ]; then pass "9183-a one fail row, the impacted suite that ran nonzero"; else fail "9183-a one fail row, the impacted suite that ran nonzero" "ledger: $(cat "$FL9183" 2>/dev/null)"; fi
if jq -e 'select(.kind == "fail") | .v == 1 and .source == "check-ci" and (.host | length > 0)' "$FL9183" > /dev/null 2>&1; then pass "9183-a the row carries the registry envelope (v, host, source)"; else fail "9183-a the row carries the registry envelope (v, host, source)" "ledger: $(cat "$FL9183" 2>/dev/null)"; fi
RULES_OVERRIDE="req:shell-unit (ubuntu-latest)"; CHECKS_OVERRIDE="fail:shell-unit (ubuntu-latest)"
run cr-completed
if [ "$(jq -r '"\(.kind) \(.suite)"' "$FL9183" | sort)" = "$(printf 'fail scripts/test-x.sh\nunselected scripts/test-z.sh')" ]; then pass "9183-b the same red twice leaves one row of each kind"; else fail "9183-b the same red twice leaves one row of each kind" "ledger: $(cat "$FL9183")"; fi
rm -f "$FL9183"
printf '%s\n' '{"kind":"fail","ts":"2026-11-01T00:00:00Z","repo":"octo/demo","pr":42,"head":"shaOLD","suite":"scripts/test-x.sh","run":700,"rc":1}' > "$FL9183"
run red
assert_rc 1 "9183-c a red watch exits 1"
if [ "$(jq -c 'select(.kind == "fail" and .head == "sha1") | .suite' "$FL9183" 2>/dev/null)" = '"scripts/test-x.sh"' ]; then pass "9183-c the watch red path writes the row too"; else fail "9183-c the watch red path writes the row too" "ledger: $(cat "$FL9183")"; fi
if [ "$(jq -c 'select(.kind == "round") | [.head, .next]' "$FL9183" 2>/dev/null)" = '["shaOLD","sha1"]' ]; then pass "9183-c a round row for the earlier failed head"; else fail "9183-c a round row for the earlier failed head" "ledger: $(cat "$FL9183")"; fi
rm -f "$FL9183"
export GH_STUB_RUN_HEAD=shaELSE
run red
assert_rc 1 "9183-d a run at another head still exits 1"
if [ ! -s "$FL9183" ]; then pass "9183-d a run at another head leaves no row"; else fail "9183-d a run at another head leaves no row" "ledger: $(cat "$FL9183")"; fi
unset GH_STUB_RUN_HEAD
unset GH_STUB_MANIFEST
run red
assert_rc 1 "9183-e an unreadable manifest still exits 1"
if [ ! -s "$FL9183" ]; then pass "9183-e an unreadable manifest leaves no row"; else fail "9183-e an unreadable manifest leaves no row" "ledger: $(cat "$FL9183")"; fi
export GH_STUB_MANIFEST='ran 1 scripts/test-x.sh\n'
unset GH_STUB_FAILLINKS
run register-then-green
assert_rc 0 "9183-f a green exits 0"
if [ ! -s "$FL9183" ]; then pass "9183-f a green leaves no row"; else fail "9183-f a green leaves no row" "ledger: $(cat "$FL9183")"; fi
unset CI_FAIL_RECORD_IMPACTED GH_STUB_MANIFEST

export GH_STUB_FAILLINKS='bun-suites (ubuntu-latest)\thttps://github.com/octo/demo/actions/runs/777/job/4242\n'
export CI_FAIL_RECORD_IMPACTED="$STUBDIR/impacted.txt"
printf '%s\n' scripts/test-x.sh scripts/lib/j.test.mjs > "$CI_FAIL_RECORD_IMPACTED"
export GH_STUB_MANIFEST='ran 0 scripts/test-x.sh\n'
export GH_STUB_JS_MANIFEST='ran 1 scripts/lib/j.test.mjs\nran 1 scripts/lib/other.test.mjs\n'
rm -f "$FL9183"
run red
assert_rc 1 "9524-F1 a red watch exits 1"
if [ "$(jq -c 'select(.kind == "fail") | [.suite, .run, .rc]' "$FL9183" 2>/dev/null)" = '["scripts/lib/j.test.mjs",777,1]' ]; then pass "9524-F1 shell and JS artifacts: one fail row, the impacted JS suite"; else fail "9524-F1 shell and JS artifacts: one fail row, the impacted JS suite" "ledger: $(cat "$FL9183" 2>/dev/null)"; fi
unset GH_STUB_MANIFEST
rm -f "$FL9183"
run red
if [ "$(jq -c 'select(.kind == "fail") | [.suite, .run, .rc]' "$FL9183" 2>/dev/null)" = '["scripts/lib/j.test.mjs",777,1]' ]; then pass "9524-F2 no shell artifact, JS ran 1: still one fail row"; else fail "9524-F2 no shell artifact, JS ran 1: still one fail row" "ledger: $(cat "$FL9183" 2>/dev/null)"; fi
rm -f "$FL9183"
unset CI_FAIL_RECORD_IMPACTED GH_STUB_JS_MANIFEST GH_STUB_FAILLINKS

KEEP_ALERT_STATE=0
RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
KEEP_ALERT_STATE=1; RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "3381-g the second run is refused the same way"
assert_err_has "MERGE-BLOCKED" "3381-g the second run still prints the MERGE-BLOCKED line"
if [ "$(alert_count)" = 1 ]; then pass "3381-g one DM per (repo, PR, head) across two runs"; else fail "3381-g one DM per (repo, PR, head) across two runs" "count=$(alert_count)"; fi

ALERT_FAIL_OVERRIDE=1; RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "3381-h a failing alert sender leaves the exit code at 5"
assert_err_has "DM delivery failed" "3381-h the delivery failure is reported, not swallowed"

ACCESS_OVERRIDE="$STUBDIR/does-not-exist.json"; RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "3381-i no readable access.json leaves the exit code at 5"
if [ "$(alert_count)" = 0 ]; then pass "3381-i no DM without an operator chat id"; else fail "3381-i no DM without an operator chat id" "count=$(alert_count)"; fi

RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="late:codeowner-review-gate"
run cr-completed --grace 30
assert_rc 0 "3381-j a required check that registers within --grace is not refused"

RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; POLL_OVERRIDE=1
run cr-completed --grace 1
assert_rc 5 "3381-k a never-appearing required check is refused once --grace elapses"
if [ "$(wc -l < "$STUBDIR/sleepcount" | tr -d ' ')" -le 3 ]; then pass "3381-k the wait stayed within the grace bound"; else fail "3381-k the wait stayed within the grace bound" "sleeps=$(wc -l < "$STUBDIR/sleepcount")"; fi

core_case() {
    RULES_OVERRIDE="ratelimit-core"; CHECKS_OVERRIDE="pass:unit-tests"; CORE_OVERRIDE="$1"; QUOTA_OVERRIDE=healthy
    BUDGET_PREFLIGHT_OVERRIDE=1; SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
}
core_case out
run cr-completed --grace 30
assert_rc 0 "11102-a core out, GraphQL healthy: the run waits for the reset and ends green"
assert_err_has "REST core budget exhausted" "11102-a the wait names the REST core bucket"
assert_err_lacks "11102-a no required-set read was refused and retried" "stderr: $ERR" -iF -- "failed transiently"
if [ "$(wc -l < "$STUBDIR/sleepcount" | tr -d ' ')" = 2 ] || [ "$(wc -l < "$STUBDIR/sleepcount" | tr -d ' ')" = 1 ]; then pass "11102-a one wait to the reset (plus at most its jitter)"; else fail "11102-a one wait to the reset (plus at most its jitter)" "sleeps=$(wc -l < "$STUBDIR/sleepcount")"; fi

core_case out-far
run cr-completed --grace 30 --max-wait 60
assert_rc 2 "11102-b a core reset beyond --max-wait is exit 2"
assert_err_has "REST core budget exhausted" "11102-b the refusal names the REST core bucket"
_core_reads=$(grep -c 'rules/branches/main' "$STUBDIR/args.log")
if [ "$_core_reads" = 0 ]; then pass "11102-b nothing is read while core is out"; else fail "11102-b nothing is read while core is out" "reads=$_core_reads"; fi

core_poll_case() {
    RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
    SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"; POLL_OVERRIDE=1
    mkdir -p "$STUBDIR/quota"
    printf 'main\tcore\t%s\t5000\t%s\t%s\tok\n' "$1" "$(($(date +%s) + 600))" "$(date +%s)" > "$STUBDIR/quota/quota.tsv"
}
core_poll_case 4000
run cr-completed --grace 5
assert_rc 5 "11102-c healthy core rows: the missing required check is refused after --grace"
_args=$(sort -u "$STUBDIR/sleepargs" | paste -sd, -); if [ "$_args" = 1 ]; then pass "11102-c healthy core rows keep the poll at 1s"; else fail "11102-c healthy core rows keep the poll at 1s" "sleep args=[$_args]"; fi
core_poll_case 100
run cr-completed --grace 5
assert_rc 5 "11102-d low core rows: the missing required check is still refused after --grace"
_args=$(sort -u "$STUBDIR/sleepargs" | paste -sd, -); if [ "$_args" = 6 ]; then pass "11102-d core rows under the floor stretch the poll to 6s"; else fail "11102-d core rows under the floor stretch the poll to 6s" "sleep args=[$_args]"; fi
rm -f "$STUBDIR/quota/quota.tsv"

RULES_OVERRIDE="req:unit-tests"; CHECKS_OVERRIDE="flipfail:unit-tests"
run red
assert_rc 1 "3381-l a required check failing in the watch exits 1"
if [ "$(alert_count)" = 1 ]; then pass "3381-l one alert for a required check that failed in the watch"; else fail "3381-l one alert for a required check that failed in the watch" "count=$(alert_count)"; fi

RULES_OVERRIDE="req:agg"; CHECKS_OVERRIDE="pendlate:agg"
run cr-completed --grace 0
assert_rc 0 "3381-m a missing required check is not refused while another check is pending"
if [ "$(alert_count)" = 0 ]; then pass "3381-m no alert for a check held behind pending jobs"; else fail "3381-m no alert for a check held behind pending jobs" "count=$(alert_count)"; fi

RULES_OVERRIDE="req:agg"; CHECKS_OVERRIDE="pendstuck:agg"
run cr-completed --grace 0
assert_rc 5 "3381-n a required check still missing after the watch exits 5"
assert_err_has "agg" "3381-n the refusal names the missing required check"

_rule_id='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"codeowner-review-gate","integration_id":15368}]}}]'
_rule_noid='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"codeowner-review-gate"}]}}]'
_runs_wrong='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":99},"id":1}]}'
_runs_right='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"id":1}]}'
_runs_red='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"id":1}]}'
_both_checks="pass:unit-tests
pass:codeowner-review-gate"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_wrong"
run cr-completed --grace 0
assert_rc 5 "3385-a a same-named check from the wrong app does not satisfy a required check with an integration id"
assert_err_has "codeowner-review-gate" "3385-a the refusal names the required check"
if [ "$(alert_count)" = 1 ]; then pass "3385-a one alert for the wrong-producer refusal"; else fail "3385-a one alert for the wrong-producer refusal" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_right"
run cr-completed --grace 0
assert_rc 0 "3385-b control: the required check from the right app is satisfied"
if [ "$(alert_count)" = 0 ]; then pass "3385-b control: no alert"; else fail "3385-b control: no alert" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_noid"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_wrong"
run cr-completed --grace 0
assert_rc 0 "3385-c control: a required entry without an id still matches by name"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_red"
run cr-completed --grace 0
assert_rc 1 "3385-d a failed run from the required app exits 1"
assert_err_has "codeowner-review-gate" "3385-d the refusal names the failed required check"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE=fail
run cr-completed --grace 0
assert_rc 5 "3385-e an unreadable producer read fails closed with exit 5"
assert_err_has "producer" "3385-e the refusal says the producer read failed"
if [ "$(alert_count)" = 1 ]; then pass "3385-e one alert for an unreadable producer read"; else fail "3385-e one alert for an unreadable producer read" "count=$(alert_count)"; fi

C_MARK="$STUBDIR/alert-sentinels/octo_demo__42__sha1.transient"
c_marker_count() { find "$STUBDIR/alert-sentinels" -name '*.transient' 2>/dev/null | wc -l | tr -d ' '; }
RULES_OVERRIDE=fail; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "10925-C1 a transient required-set read exits 5"
if [ "$(alert_count)" = 0 ]; then pass "10925-C1 no alert"; else fail "10925-C1 no alert" "count=$(alert_count)"; fi
if [ -f "$C_MARK" ] && grep -Eq '^ppid=[0-9]+ at=[0-9]+$' "$C_MARK" && [ "$(wc -l < "$C_MARK" | tr -d ' ')" = 1 ]; then pass "10925-C1 the marker is one ppid/at line named for the (repo, PR, head)"; else fail "10925-C1 the marker is one ppid/at line named for the (repo, PR, head)" "$(find "$STUBDIR/alert-sentinels" -type f 2>/dev/null | tr '\n' ' ')"; fi

RULES_OVERRIDE=denied
run cr-completed --grace 0
assert_rc 5 "10925-C2 a permission-denied required-set read exits 5"
if [ "$(alert_count)" = 1 ] && [ "$(c_marker_count)" = 0 ]; then pass "10925-C2 one alert and no marker"; else fail "10925-C2 one alert and no marker" "alerts=$(alert_count) markers=$(c_marker_count)"; fi

mkdir -p "$STUBDIR/alert-sentinels"; : > "$STUBDIR/alerts.log"
rm -rf "$STUBDIR/alert-sentinels"; mkdir -p "$STUBDIR/alert-sentinels"
printf 'ppid=1 at=%s\n' "$(date +%s)" > "$C_MARK"
KEEP_ALERT_STATE=1; RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"
run cr-completed --grace 0
assert_rc 5 "10925-C3 a never-reported required check exits 5"
if [ "$(alert_count)" = 1 ] && [ "$(c_marker_count)" = 0 ]; then pass "10925-C3 the gate cleared the planted marker; one alert"; else fail "10925-C3 the gate cleared the planted marker; one alert" "alerts=$(alert_count) markers=$(c_marker_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE=ratelimit
run cr-completed --grace 0
assert_rc 5 "10925-C4 a transient producer read exits 5"
if [ "$(alert_count)" = 0 ] && [ -f "$C_MARK" ]; then pass "10925-C4 no alert, marker written"; else fail "10925-C4 no alert, marker written" "alerts=$(alert_count) markers=$(c_marker_count)"; fi

C5_WRAP="$STUBDIR/c5-parent.sh"
printf '%s\n' '#!/usr/bin/env bash' \
    "echo \$\$ > '$STUBDIR/c5.pidf'" \
    "bash '$SCRIPT' \"\$@\" & echo \$! > '$STUBDIR/c5.ccpidf'; wait \$!; exit \$?" > "$C5_WRAP"
RULES_OVERRIDE=fail; CHECKS_OVERRIDE="pass:unit-tests"
_c5_real=$SCRIPT; SCRIPT=$C5_WRAP
run cr-completed --grace 0
SCRIPT=$_c5_real
_c5_ppid=$(sed -n 's/^ppid=\([0-9]*\) .*/\1/p' "$C_MARK" 2>/dev/null)
assert_rc 5 "10925-C5 the wrapped run exits 5"
if [ -n "$_c5_ppid" ] && [ "$_c5_ppid" = "$(cat "$STUBDIR/c5.pidf")" ] && [ "$_c5_ppid" != "$(cat "$STUBDIR/c5.ccpidf")" ] && [ "$(alert_count)" = 0 ]; then pass "10925-C5 ppid is the starting process, not check-ci"; else fail "10925-C5 ppid is the starting process, not check-ci" "ppid=$_c5_ppid parent=$(cat "$STUBDIR/c5.pidf" 2>/dev/null) child=$(cat "$STUBDIR/c5.ccpidf" 2>/dev/null)"; fi
rm -f "$C5_WRAP"
RULES_OVERRIDE=none; PRODUCERS_OVERRIDE=none

RULES_OVERRIDE=none; CLASSIC_OVERRIDE='json:{"contexts":["codeowner-review-gate"],"checks":[{"context":"codeowner-review-gate","app_id":15368}]}'
CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_wrong"
run cr-completed --grace 0
assert_rc 5 "3385-f a classic-protection app_id is honoured; the id-less contexts repeat does not weaken it"

RULES_OVERRIDE=none; CLASSIC_OVERRIDE='json:{"contexts":["codeowner-review-gate"],"checks":[{"context":"codeowner-review-gate","app_id":-1}]}'
CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_wrong"
run cr-completed --grace 0
assert_rc 0 "3385-g control: classic app_id -1 (any source) stays a name-only match"

_no_runs='{"check_runs":[]}'
_status_gate='{"statuses":[{"context":"codeowner-review-gate","state":"success"}]}'
_status_other='{"statuses":[{"context":"some-other-status","state":"success"}]}'

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_no_runs"; STATUSCTX_OVERRIDE="json:$_status_gate"
run cr-completed --grace 0
assert_rc 5 "3391-a a pinned check published only as a commit status is refused (fail closed)"
assert_err_has "commit status" "3391-a the refusal names the status-only cause"
assert_err_has "codeowner-review-gate" "3391-a the refusal names the required check"
if [ "$(alert_count)" = 1 ]; then pass "3391-a one alert for the status-only refusal"; else fail "3391-a one alert for the status-only refusal" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_no_runs"; STATUSCTX_OVERRIDE="json:$_status_other"
run cr-completed --grace 0
assert_rc 5 "3391-b control: a differently-named status leaves the pinned check missing"
assert_err_lacks "3391-b control: no status-only claim for a plain miss" "message claims a commit status" -iF -- "commit status"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_no_runs"; STATUSCTX_OVERRIDE=fail
run cr-completed --grace 0
assert_rc 5 "3391-c control: an unreadable status read still fails closed"
assert_err_lacks "3391-c control: no status-only claim when the status read failed" "message claims a commit status" -iF -- "commit status"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_right"; STATUSCTX_OVERRIDE="json:$_status_gate"
run cr-completed --grace 0
assert_rc 0 "3391-d control: the right app's check run still satisfies the requirement"

_runs_fail_then_pass='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_pass_then_fail='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_fail_then_pending='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"in_progress","conclusion":null,"app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_pass_then_cancel='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"cancelled","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_tie_higher_id_pass='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_diff_app_later_pass='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":99},"started_at":"2026-09-22T01:54:00Z","id":3}]}'
_runs_fail_then_pending_null_started='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":1},{"name":"codeowner-review-gate","status":"queued","conclusion":null,"app":{"id":15368},"started_at":null,"id":3}]}'
_runs_order_dependent='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":3},{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":"2026-09-22T01:54:00Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"failure","app":{"id":15368},"started_at":null,"id":2}]}'

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_fail_then_pass"
run cr-completed --grace 0
assert_rc 0 "3434-a fail-then-success on one name reads PASS (only the latest run is judged)"
if [ "$(alert_count)" = 0 ]; then pass "3434-a no alert once the latest run is green"; else fail "3434-a no alert once the latest run is green" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_pass_then_fail"
run cr-completed --grace 0
assert_rc 1 "3434-b control: success-then-fail on one name reads FAIL"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_fail_then_pending"
run cr-completed --grace 0
assert_rc 5 "3434-c fail-then-pending on one name is not refused as FAILED, but is not a silent PASS either — it BLOCKS once grace is exhausted"
if [ "$(alert_count)" = 1 ]; then pass "3434-c one alert once the still-pending latest run exhausts its grace"; else fail "3434-c one alert once the still-pending latest run exhausts its grace" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_pass_then_cancel"
run cr-completed --grace 0
assert_rc 1 "3434-d control: a cancelled latest run still blocks"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_tie_higher_id_pass"
run cr-completed --grace 0
assert_rc 0 "3434-e a started_at tie breaks on the highest id"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_diff_app_later_pass"
run cr-completed --grace 0
assert_rc 1 "3434-f control: a later success from a different app does not clear the pinned app's failure"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_fail_then_pending_null_started"
run cr-completed --grace 0
assert_rc 5 "3434-g a queued latest run with a null started_at is not outranked by an older timestamped failure, and is not a silent PASS"
if [ "$(alert_count)" = 1 ]; then pass "3434-g one alert once the null-started_at latest run exhausts its grace"; else fail "3434-g one alert once the null-started_at latest run exhausts its grace" "count=$(alert_count)"; fi

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_order_dependent"
run cr-completed --grace 0
assert_rc 0 "3434-h the highest-id run wins regardless of API response order (non-transitive comparator control)"
if [ "$(alert_count)" = 0 ]; then pass "3434-h no alert once the true latest (highest id) run is green"; else fail "3434-h no alert once the true latest (highest id) run is green" "count=$(alert_count)"; fi

_runs_null_id='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T00:16:00Z","id":null}]}'
RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_null_id"
run cr-completed --grace 0
assert_rc 5 "3434-i a check-run with a null id fails the producer read closed, never first-wins"
assert_err_has "producer" "3434-i the refusal names the unreadable-producer cause"
if [ "$(alert_count)" = 1 ]; then pass "3434-i one alert for the null-id refusal"; else fail "3434-i one alert for the null-id refusal" "count=$(alert_count)"; fi

_runs_id_tie_pending_then_completed='{"check_runs":[{"name":"codeowner-review-gate","status":"in_progress","conclusion":null,"app":{"id":15368},"started_at":"2026-09-22T01:00:00Z","id":5},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T01:00:00Z","id":5}]}'
_runs_id_tie_completed_then_pending='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T01:00:00Z","id":5},{"name":"codeowner-review-gate","status":"in_progress","conclusion":null,"app":{"id":15368},"started_at":"2026-09-22T01:00:00Z","id":5}]}'

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_id_tie_pending_then_completed"
run cr-completed --grace 0
assert_rc 0 "3434-j an id tie prefers the completed row over an earlier-in-array pending duplicate"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_id_tie_completed_then_pending"
run cr-completed --grace 0
assert_rc 0 "3434-k control: an id tie still prefers the completed row when it sits earlier in the array (order-independent)"

_runs_1115='{"check_runs":[{"name":"codeowner-review-gate","status":"completed","conclusion":"cancelled","app":{"id":15368},"started_at":"2026-09-22T13:31:05Z","id":1},{"name":"codeowner-review-gate","status":"completed","conclusion":"cancelled","app":{"id":15368},"started_at":"2026-09-22T13:34:03Z","id":2},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T13:40:18Z","id":3},{"name":"codeowner-review-gate","status":"completed","conclusion":"cancelled","app":{"id":15368},"started_at":"2026-09-22T13:55:15Z","id":4},{"name":"codeowner-review-gate","status":"completed","conclusion":"success","app":{"id":15368},"started_at":"2026-09-22T13:55:57Z","id":5}]}'

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_1115"; MERGE_STATE_OVERRIDE=BLOCKED
run cr-completed --grace 0
assert_rc 6 "3473-a every latest run green but GitHub BLOCKED -> exit 6, never green"
assert_verdict 6 "3473-a exactly one verdict line, exit=6"
assert_err_has "mergeStateStatus=BLOCKED" "3473-a the refusal quotes GitHub's own state"
assert_err_has "codeowner-review-gate cancelled" "3473-a the refusal names the non-passing runs it found (diagnosis)"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_1115"; MERGE_STATE_OVERRIDE=BLOCKED; DECISION_OVERRIDE=REVIEW_REQUIRED
run cr-completed --grace 0
assert_rc 6 "11356-exit6-review a BLOCKED head with a review owed -> exit 6"
assert_err_has "a review was owed: reviewDecision=REVIEW_REQUIRED" "11356-exit6-review the refusal names the owed review"
assert_err_has "no merge was tried" "11356-exit6-review the refusal says no merge was tried"

RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE="json:$_runs_1115"; MERGE_STATE_OVERRIDE=CLEAN
run cr-completed --grace 0
assert_rc 0 "3473-b the same cancelled-run history with GitHub CLEAN -> exit 0"

for _st in HAS_HOOKS UNSTABLE; do
    MERGE_STATE_OVERRIDE=$_st
    run cr-completed --grace 0
    assert_rc 0 "3473-c GitHub $_st (mergeable) -> exit 0"
done
for _st in DIRTY BEHIND DRAFT; do
    MERGE_STATE_OVERRIDE=$_st
    run cr-completed --grace 0
    assert_rc 6 "3473-c GitHub $_st (merge refused) -> exit 6"
    assert_err_has "mergeStateStatus=$_st" "3473-c the $_st refusal quotes the state"
done

MERGE_STATE_OVERRIDE=UNKNOWN
run cr-completed --grace 0
assert_rc 2 "3473-d UNKNOWN past --grace -> exit 2 (cannot evaluate), not 0 and not 6"
MERGE_STATE_OVERRIDE="UNKNOWN,UNKNOWN,CLEAN"
run cr-completed --grace 30
assert_rc 0 "3473-d UNKNOWN that settles to CLEAN within --grace -> exit 0"
if [ "$(cat "$STUBDIR/msc")" = 3 ]; then pass "3473-d UNKNOWN is polled (3 reads), not read once"; else fail "3473-d UNKNOWN is polled (3 reads), not read once" "reads=$(cat "$STUBDIR/msc")"; fi

MERGE_STATE_OVERRIDE="BLOCKED,BLOCKED,CLEAN"
run cr-completed --grace 30
assert_rc 0 "3473-e BLOCKED that settles to CLEAN within --grace -> exit 0, not an immediate 6"
MERGE_STATE_OVERRIDE="UNKNOWN,BLOCKED"
run cr-completed --grace 30
assert_rc 6 "3473-e BLOCKED that persists through --grace -> exit 6"

MERGE_STATE_OVERRIDE=fail
run cr-completed --grace 0
assert_rc 2 "3473-f an unreadable mergeStateStatus -> exit 2, never green"
MERGE_STATE_OVERRIDE=SOMETHING_NEW
run cr-completed --grace 0
assert_rc 2 "3473-f an unrecognized mergeStateStatus -> exit 2, never green"
MERGE_STATE_OVERRIDE=bare
run cr-completed --grace 0
assert_rc 2 "3473-f a malformed state row (no state field) -> exit 2, never read as a state"
assert_err_has "could not read GitHub's mergeStateStatus" "3473-f the malformed row reads as unreadable, not as a state named after the head"
MERGE_HEAD_OVERRIDE=sha9
run cr-completed --grace 0
assert_rc 2 "3473-f GitHub's state is for another head -> exit 2 (the verdict is bound to the watched head)"

MERGE_STATE_OVERRIDE=BLOCKED
run cr-completed --threads-only
assert_rc 0 "3473-g --threads-only is unaffected by a BLOCKED merge state"
_ms_args=$(cat "$STUBDIR/args.log")
assert_grep_lacks "3473-g --threads-only makes no mergeStateStatus read" "found a mergeStateStatus read" -F mergeStateStatus <<<"$_ms_args"

check_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$3] want [$2]"; fi; }
funnel_eq() { if [ -n "$_TIMEOUT_BIN" ]; then check_eq "$@"; else echo "  SKIP: $1 (no timeout binary)"; fi; }
cat > "$STUBDIR/funnel" <<'EOF2'
#!/usr/bin/env bash
echo "$*" >> "$STUBDIR_JIRA_LOG"
exit 0
EOF2
export TICKET_STATUS_FUNNEL="$STUBDIR/funnel" STUBDIR_JIRA_LOG="$STUBDIR/jira.log"
export GH_STUB_TITLE="fix(x): [ACME-9430] follows [ACME-9431]"
: > "$STUBDIR/jira.log"
export WORKER_SESSION_JIRA_STATUS=1
run cr-completed --grace 30
assert_rc 0 "6430-a checks green with a ticket-tagged PR -> exit 0"
funnel_eq "6430-a the wait starts with a ci-start event for the first key" \
    "ACME-9430 --event ci-start --pr 42 --head sha1 --repo octo/demo" "$(head -n 1 "$STUBDIR/jira.log")"
funnel_eq "6430-c the wait ends with a ci-exit event" \
    "ACME-9430 --event ci-exit --pr 42 --head sha1 --repo octo/demo" "$(tail -n 1 "$STUBDIR/jira.log")"
assert_out_has "check-ci: verdict exit=0" "6430-c the verdict line still prints"
: > "$STUBDIR/jira.log"
RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests
fail:codeowner-review-gate"
run cr-completed
assert_rc 1 "6430-d a red exit keeps exit 1"
funnel_eq "6430-d a red exit fires ci-exit" \
    "ACME-9430 --event ci-exit --pr 42 --head sha1 --repo octo/demo" "$(tail -n 1 "$STUBDIR/jira.log")"
RULES_OVERRIDE=none; CHECKS_OVERRIDE="pass:unit-tests"
: > "$STUBDIR/jira.log"
run cr-completed --threads-only
check_eq "6430-b --threads-only never calls the funnel" "0" "$(wc -c < "$STUBDIR/jira.log" | tr -d ' ')"
unset TICKET_STATUS_FUNNEL STUBDIR_JIRA_LOG GH_STUB_TITLE WORKER_SESSION_JIRA_STATUS

mkdir -p "$STUBDIR/ghr-root"
printf 'himmel_github_token_vm2=%s\n' ghp_CHECKCIREADTOKEN > "$STUBDIR/ghr-root/.env"
: > "$STUBDIR/toklog"
export GH_STUB_MAIN_SPENT=1 GH_STUB_CLASSIC_ADMIN_ONLY=1 GH_STUB_TOKLOG="$STUBDIR/toklog" GH_READ_ENV_ROOT="$STUBDIR/ghr-root"
CLASSIC_OVERRIDE="ctx:unit-tests"
run cr-completed --grace 30
assert_rc 5 "8644 main token spent: the post-settle required-check gate stays fail-closed (exit 5, never green)"
unset GH_STUB_MAIN_SPENT GH_STUB_CLASSIC_ADMIN_ONLY GH_STUB_TOKLOG
check_eq "8644 main token spent: no check-ci read but the admin-only protection read ran on the main token" "" "$(grep '^main ' "$STUBDIR/toklog" | grep -v -e 'statuses?per_page=100' -e 'variable get CI_GO_GATE' -e '/reviews --paginate' -e 'protection/required_status_checks' | cut -c1-120 | head -5 | tr '\n' ';')"
check_eq "8644 main token spent: the --watch ran on the read token" "yes" "$(if grep -q '^read pr checks .*--watch' "$STUBDIR/toklog"; then echo yes; else echo no; fi)"
: > "$STUBDIR/toklog"
export GH_STUB_TOKLOG="$STUBDIR/toklog"
CLASSIC_OVERRIDE=fail
run cr-completed --grace 30
unset GH_STUB_TOKLOG
export GH_READ_ENV_ROOT="$_NO_READ_TOKEN_ROOT"
assert_rc 5 "8644 both tokens refused the protection read: exit 5, never green"
assert_err_has "required-set unreadable" "8644 both tokens refused the protection read: names the unreadable required set"
check_eq "8644 both tokens refused the protection read: a refusal that is not a rate limit never defers to the watch" "no" "$(if grep -q '^read pr checks .*--watch' "$STUBDIR/toklog"; then echo yes; else echo no; fi)"
CLASSIC_OVERRIDE=none

_s9_on() { : > "$STUBDIR/toklog"; export GH_STUB_TOKLOG="$STUBDIR/toklog" GH_READ_ENV_ROOT="$STUBDIR/ghr-root"; }
_s9_off() { unset GH_STUB_RL_REMAINING GH_STUB_TOKLOG GH_STUB_READFAIL GH_STUB_MAIN_SPENT GH_STUB_CLASSIC_ADMIN_ONLY; export GH_READ_ENV_ROOT="$_NO_READ_TOKEN_ROOT"; }
tok_count() { grep -c -- "$1" "$STUBDIR/toklog" | tr -d ' '; }
tok_before() { local a b; a=$(grep -n -- "$1" "$STUBDIR/toklog" | head -1 | cut -d: -f1); b=$(grep -n -- "$2" "$STUBDIR/toklog" | head -1 | cut -d: -f1); if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then echo yes; else echo no; fi; }
core_parked_case() {
    _s9_on; export GH_STUB_CLASSIC_ADMIN_ONLY=1
    mkdir -p "$STUBDIR/quota"
    printf 'main\tcore\t100\t5000\t%s\t%s\tok\n' "$(($(date +%s) + 600))" "$(date +%s)" > "$STUBDIR/quota/quota.tsv"
    RULES_OVERRIDE="req:unit-tests"; CLASSIC_OVERRIDE="ctx:unit-tests"; CHECKS_OVERRIDE="pass:unit-tests"
}
_s9_on
rm -rf "$STUBDIR/quota"
BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE="after1-past"; CORE_OVERRIDE=main-far
run cr-completed
_s9_off
check_eq "11102-g a GraphQL recovery never waits on main's REST core: all three recoveries still run (4 budget probes)" "4" "$(grep -c '^api -i graphql' "$STUBDIR/args.log" | tr -d ' ')"
core_parked_case
run cr-completed --grace 2
_s9_off
assert_rc 5 "11102-e main parked, the classic read ends on main: exit 5"
assert_err_has "required-set unreadable (transient)" "11102-e the refusal is the transient one, not a permanent unreadable set"
assert_err_lacks "11102-e never the permanent required-set refusal" "stderr: $ERR" -iF -- "could not list the checks GitHub requires"
if [ "$(alert_count)" = 0 ]; then pass "11102-e a paused read sends no operator alert"; else fail "11102-e a paused read sends no operator alert" "count=$(alert_count)"; fi
core_parked_case
CORE_OVERRIDE=main-out; QUOTA_OVERRIDE=healthy; BUDGET_PREFLIGHT_OVERRIDE=1; SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
run cr-completed --grace 30
_s9_off
assert_rc 0 "11102-f main parked and the read token healthy: check-ci waits for main's reset and ends green"
_core_probes=$(grep -c '^api -i user' "$STUBDIR/args.log")
if [ "$_core_probes" -ge 2 ]; then pass "11102-f the pause sent check-ci to probe main's core bucket again"; else fail "11102-f the pause sent check-ci to probe main's core bucket again" "probes=$_core_probes"; fi
assert_err_lacks "11102-f never the permanent required-set refusal" "stderr: $ERR" -iF -- "could not list the checks GitHub requires"
rm -f "$STUBDIR/quota/quota.tsv"

_s9_on; export GH_STUB_READFAIL=auth
run red-probe --grace 30
_s9_off
assert_rc 1 "S9-1a legacy path, refused read token, red check: exit 1"
assert_err_has "checks FAILED" "S9-1a legacy path, refused read token, red check: the red-check message"
assert_err_lacks "S9-1a legacy path, refused read token, red check: never the cannot-evaluate refusal" "stderr: $ERR" -iF -- "gh pr checks failed"
_s9_on; export GH_STUB_READFAIL=auth
run cr-completed --grace 30
_s9_off
assert_rc 0 "S9-1b refused read token: the run ends green"
check_eq "S9-1b refused read token: the --watch logs tok=main" "yes" "$([ "$(tok_count '^main pr checks .*--watch')" -ge 1 ] && echo yes || echo no)"
check_eq "S9-1b refused read token: the --watch never logs tok=read" "0" "$(tok_count '^read pr checks .*--watch')"
check_eq "S9-1b refused read token: the rate_limit probe is logged before the --watch" "yes" "$(tok_before '^read api rate_limit' '^main pr checks .*--watch')"
_s9_on
run cr-completed --grace 30
_s9_off
assert_rc 0 "S9-1b working read token: the run ends green"
check_eq "S9-1b working read token: the --watch logs tok=read" "yes" "$([ "$(tok_count '^read pr checks .*--watch')" -ge 1 ] && echo yes || echo no)"
_s9_main_watch_ok() { if [ "$(tok_count '^main pr checks .*--watch')" -ge 1 ] && [ "$(tok_count '^read pr checks .*--watch')" -eq 0 ]; then echo yes; else echo no; fi; }
for _s9_rl in 0 not-a-number; do
    _s9_on; export GH_STUB_RL_REMAINING="$_s9_rl"
    run cr-completed --grace 30
    _s9_off
    assert_rc 0 "S9-1b read token with remaining=$_s9_rl: the run reaches its real verdict (exit 0)"
    check_eq "S9-1b read token with remaining=$_s9_rl: the --watch logs tok=main, never tok=read" "yes" "$(_s9_main_watch_ok)"
done
_s9_mutant="$SCRIPT_DIR/check-ci.mutant.$$.sh"
sed 's/\*\[!0-9\]\*|0) return 0/*[!0-9]*) return 0/' "$SCRIPT" > "$_s9_mutant"
if cmp -s "$SCRIPT" "$_s9_mutant"; then fail "S9-1b control: the mutation changed nothing"; fi
_real_script="$SCRIPT"; SCRIPT="$_s9_mutant"
_s9_on; export GH_STUB_RL_REMAINING=0
run cr-completed --grace 30
_s9_off
SCRIPT="$_real_script"; rm -f "$_s9_mutant"
check_eq "S9-1b control: with the zero case removed, the --watch rides the spent read token" "yes" "$([ "$(tok_count '^read pr checks .*--watch')" -ge 1 ] && echo yes || echo no)"
check_eq "S9-1b control: with the zero case removed, the main-token watch row fails" "no" "$(_s9_main_watch_ok)"
_s9_on; export GH_STUB_MAIN_SPENT=until-watch GH_STUB_CLASSIC_ADMIN_ONLY=1
CLASSIC_OVERRIDE="ctx:unit-tests"
run cr-completed --grace 30
_s9_off
assert_rc 0 "S9-1c main spent at the start, reset mid-watch: the run ends green (exit 0)"
_s9_threads_ok() { if [ "$(tok_count '^read api graphql')" -ge 2 ] && [ "$(tok_count '^main api graphql')" -eq 0 ]; then echo yes; else echo no; fi; }
_s9_mstate_ok() { if [ "$(tok_count '^read pr view .*mergeStateStatus')" -ge 1 ] && [ "$(tok_count '^main pr view .*mergeStateStatus')" -eq 0 ]; then echo yes; else echo no; fi; }
_s9_head_ok() { if [ "$(tok_count '^read pr view --json headRefOid --jq .headRefOid')" -ge 1 ] && [ "$(tok_count '^main pr view --json headRefOid --jq .headRefOid')" -eq 0 ]; then echo yes; else echo no; fi; }
_s9_on; export GH_STUB_MAIN_SPENT=1
CLASSIC_OVERRIDE="ctx:unit-tests"; CR_APP_OVERRIDE=0
run cr-completed --grace 30
_s9_off
check_eq "S9-1d spent main: the review-thread reads log tok=read, never tok=main" "yes" "$(_s9_threads_ok)"
check_eq "S9-1d spent main: the merge-state gate read logs tok=read, never tok=main" "yes" "$(_s9_mstate_ok)"
check_eq "S9-1d spent main: the head re-read logs tok=read, never tok=main" "yes" "$(_s9_head_ok)"
_s9_mutant="$SCRIPT_DIR/check-ci.mutant.$$.sh"
# shellcheck disable=SC2016  # the sed expressions carry literal $( on purpose
for _s9_m in 'threads|s/page=\$(gh_read api graphql/page=$(gh api graphql/' \
             'mstate|s/row=\$(pr_view --json headRefOid,mergeStateStatus/row=$(gh pr view --json headRefOid,mergeStateStatus/' \
             'head|s/^head1=\$(pr_view --json headRefOid/head1=$(gh pr view --json headRefOid/'; do
    sed "${_s9_m#*|}" "$SCRIPT" > "$_s9_mutant"
    if cmp -s "$SCRIPT" "$_s9_mutant"; then fail "S9-1d control ${_s9_m%%|*}: the mutation changed nothing"; fi
    _real_script="$SCRIPT"; SCRIPT="$_s9_mutant"
    _s9_on; export GH_STUB_MAIN_SPENT=1
    CLASSIC_OVERRIDE="ctx:unit-tests"; CR_APP_OVERRIDE=0
    run cr-completed --grace 30
    _s9_off
    SCRIPT="$_real_script"; rm -f "$_s9_mutant"
    case "${_s9_m%%|*}" in
        threads) _s9_bare='^main api graphql' ;;
        mstate) _s9_bare='^main pr view .*mergeStateStatus' ;;
        *) _s9_bare='^main pr view --json headRefOid --jq .headRefOid' ;;
    esac
    check_eq "S9-1d control ${_s9_m%%|*}: the bare-gh read ran on the main token" "yes" "$([ "$(tok_count "$_s9_bare")" -ge 1 ] && echo yes || echo no)"
    check_eq "S9-1d control ${_s9_m%%|*}: that read on bare gh fails its row" "no" "$("_s9_${_s9_m%%|*}_ok")"
done

THREADS_OVERRIDE=latethread
run red
assert_rc 1 "9712-a a red run still exits 1"
assert_err_has "review threads at exit 1: 1 unresolved on PR #42" "9712-a a red exit names the thread posted mid-watch"
THREADS_OVERRIDE=latethread
run blocking-cap-pending --max-wait 4
assert_rc 2 "9712-b a deadline run still exits 2"
assert_err_has "review threads at exit 2: 1 unresolved on PR #42" "9712-b a deadline exit names the thread posted mid-watch"
RULES_OVERRIDE="req:codeowner-review-gate"; CHECKS_OVERRIDE="pass:unit-tests"; THREADS_OVERRIDE=1
run cr-completed --grace 0
assert_rc 5 "9712-c a never-reported required check still exits 5"
assert_err_has "review threads at exit 5: 1 unresolved on PR #42" "9712-c an exit-5 refusal, which comes before the pre-watch thread gate, names the open thread"
run body-actionable
assert_rc 0 "9712-d threads resolved, the actionable review does not block on its own"
assert_err_has "posted 3 actionable comment(s)" "9712-d a CodeRabbit pass that posted actionable comments is reported as findings"

blocked_names() { local f; for f in "$STUBDIR/quota/blocked"/*; do [ -e "$f" ] && printf '%s ' "${f##*/}"; done; return 0; }
SLASH_REPO=$(mktemp -d "$STUBDIR/slash-branch.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
git -C "$SLASH_REPO" init --quiet -b docs/x
git -C "$SLASH_REPO" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify

rm -rf "$STUBDIR/quota"
QUOTA_OVERRIDE=pr-view run cr-completed
assert_rc 2 "T4-a a refused startup pr view is exit 2"
assert_err_has "QUOTA-PAUSE github graphql" "T4-a the refusal prints the QUOTA-PAUSE line"
assert_err_has "report BLOCKED" "T4-a the line tells the worker to report BLOCKED"
assert_err_lacks "T4-a no false cannot-resolve phrase on a quota stop" "said cannot resolve the PR" -F -- "cannot resolve the PR"
case "$(blocked_names)" in branch-*.unknown\ ) pass "T4-a the PR is unread: marker is branch-<name>.unknown" ;; *) fail "T4-a marker name" "got [$(blocked_names)]" ;; esac

rm -rf "$STUBDIR/quota"; : > "$STUBDIR/sleep.log"
BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE=out-far; SLEEP_CMD_OVERRIDE="$STUBDIR/rec-sleep"
ln -s "$STUBDIR/rec-sleep" "$STUBDIR/sleep" || { echo "FATAL: could not install the preflight sleep recorder"; exit 1; }
REC_SLEEP_LOG="$STUBDIR/sleep.log" run_in_repo "$SLASH_REPO" cr-completed --max-wait 30
rm -f "$STUBDIR/sleep"
assert_rc 2 "T4-b a preflight refusal with the reset past --max-wait is exit 2"
check_eq "T4-b preflight refusal with reset past --max-wait records no sleep" "0" "$(wc -l < "$STUBDIR/sleep.log" | tr -d ' ')"
assert_err_has "QUOTA-PAUSE github graphql" "T4-b the preflight stop prints the QUOTA-PAUSE line"
check_eq "T4-b a slashed branch is escaped in the marker name" "branch-docs%2Fx.unknown " "$(blocked_names)"

rm -rf "$STUBDIR/quota"
BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE=low-far
run_in_repo "$SLASH_REPO" cr-completed --max-wait 30
assert_rc 2 "T4-c a preflight reading of 150 with the reset past --max-wait is exit 2"
check_eq "T4-c the marker is branch-docs%2Fx.unknown" "branch-docs%2Fx.unknown " "$(blocked_names)"

for t4mode in past absent; do
    rm -rf "$STUBDIR/quota"
    BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE="after1-$t4mode"
    run cr-completed
    assert_rc 2 "T4-d reset-$t4mode: the run ends in exit 2 after its recoveries"
    check_eq "T4-d reset-$t4mode: at most 3 recoveries (4 budget probes in the stub log)" "4" "$(grep -c '^api -i graphql' "$STUBDIR/args.log" | tr -d ' ')"
    assert_err_has "QUOTA-PAUSE github graphql" "T4-d reset-$t4mode: names the limit"
    case "$(blocked_names)" in 42.*\ ) pass "T4-d reset-$t4mode: a later refusal marks <pr>.<head>" ;; *) fail "T4-d reset-$t4mode: marker name" "got [$(blocked_names)]" ;; esac
done

rm -rf "$STUBDIR/quota"; : > "$STUBDIR/sleep.log"
BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE=after1-absurd; SLEEP_CMD_OVERRIDE="$STUBDIR/rec-sleep"
REC_SLEEP_LOG="$STUBDIR/sleep.log" run cr-completed --max-wait 0
assert_rc 2 "T4-e reset-absurd with --max-wait 0 still ends in exit 2"
check_eq "T4-e no recorded sleep is past 60 s" "yes" "$(sort -n "$STUBDIR/sleep.log" | tail -n 1 | awk '{ print ($1 <= 60) ? "yes" : "no" }')"

rm -rf "$STUBDIR/quota"
QUOTA_OVERRIDE=pr-view-stall GH_READ_TIMEOUT=2 run cr-completed
assert_rc 2 "T4-f a stalled startup read is exit 2"
assert_err_has "GH-STALL" "T4-f the stall is named"
check_eq "T4-f the stall leaves a marker with reason=stall" "yes" "$(grep -qx 'reason=stall' "$STUBDIR/quota/blocked/"branch-* 2>/dev/null && echo yes || echo no)"

rm -rf "$STUBDIR/quota"
run no-pr
assert_rc 2 "T4-g a non-quota exit 2 stays exit 2"
check_eq "T4-g a non-quota exit 2 leaves no marker" "" "$(blocked_names)"
assert_err_lacks "T4-g a non-quota exit 2 does not claim a quota stop" "said QUOTA-PAUSE" -F -- "QUOTA-PAUSE"
rm -rf "$STUBDIR/quota"

rm -rf "$STUBDIR/quota"; mkdir -p "$STUBDIR/quota"
T4_NOW=$(date +%s)
for t4tok in main read; do for t4bucket in graphql core; do
    printf '%s\t%s\t0\t5000\t%s\t%s\tok\n' "$t4tok" "$t4bucket" "$((T4_NOW + 1800))" "$T4_NOW"
done; done > "$STUBDIR/quota/quota.tsv"
run cr-completed
assert_rc 0 "T4-h quota.tsv reading 0 and a healthy stub: check-ci exits 0, it never pauses on a number"
assert_err_lacks "T4-h no QUOTA-PAUSE from a number alone" "said QUOTA-PAUSE" -F -- "QUOTA-PAUSE"
rm -rf "$STUBDIR/quota"

rm -rf "$STUBDIR/quota"
BUDGET_PREFLIGHT_OVERRIDE=1
RL_PROBE_OVERRIDE="$STUBDIR/rl-probe"; rm -f "$RL_PROBE_OVERRIDE"
RL_ONCE_OVERRIDE="$STUBDIR/rl-once"; rm -f "$RL_ONCE_OVERRIDE"
run probe-error
assert_rc 2 "T4-i a recovered refusal then a bad credential is exit 2"
assert_err_has "cannot evaluate the gate" "T4-i the bad credential is worded as itself"
assert_err_lacks "T4-i a recovered refusal is not named as a quota stop" "said QUOTA-PAUSE" -F -- "QUOTA-PAUSE"
check_eq "T4-i a recovered refusal leaves no marker" "" "$(blocked_names)"
rm -rf "$STUBDIR/quota"

_gate=codeowner-review-gate
_exc_rules="req:$_gate,unit-tests"
_gate_red=$'fail:codeowner-review-gate\npass:unit-tests'

RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE="$_gate_red"; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 0 "T3.18-a gate red and every other required context green: exit 0 with --except-context"
assert_out_has "all checks green" "T3.18-a the green verdict is printed"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE="$_gate_red"; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0
assert_rc 1 "T3.18-b the same PR without the flag exits 1"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'fail:codeowner-review-gate\nfail:unit-tests'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 1 "T3.18-c gate red and another required context red: exit 1 with the flag"
assert_err_has "unit-tests" "T3.18-c the refusal names the other context"
check_eq "T3.18-a the maintainer fixture lists the excepted name" 0 "$(. "$SCRIPT_DIR/lib/maintainer-except-contexts.sh" && maintainer_except_listed "$SCRIPT_DIR/.." "$_gate"; echo $?)"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'pass:codeowner-review-gate\nfail:unit-tests'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --except-context unit-tests
assert_rc 1 "T3.18-d a name the fixture does not list is not excepted: its red still exits 1 (it cannot hide a CI job)"
assert_err_has "--except-context 'unit-tests' ignored" "T3.18-d the unlisted name is ignored with a note"
_adopter="$STUBDIR/adopter-anchor"; mkdir -p "$_adopter/scripts"
for _e in "$SCRIPT_DIR"/*; do
    case "${_e##*/}" in ci|lib|check-ci.sh) ;; *) ln -s "$_e" "$_adopter/scripts/${_e##*/}" ;; esac
done
mkdir -p "$_adopter/scripts/lib"
for _e in "$SCRIPT_DIR"/lib/*; do
    case "${_e##*/}" in maintainer-except-contexts.sh) ;; *) ln -s "$_e" "$_adopter/scripts/lib/${_e##*/}" ;; esac
done
cp "$SCRIPT" "$_adopter/scripts/check-ci.sh"
_real_script="$SCRIPT"; SCRIPT="$_adopter/scripts/check-ci.sh"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE="$_gate_red"; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 1 "T3.18-i the maintainer fixture absent: the flag is ignored and the red gate exits 1, as with no flag"
check_eq "T3.18-i the maintainer fixture absent: one note line names the ignored flag" 1 "$(printf '%s\n' "$ERR" | grep -cF -- "--except-context '$_gate' ignored")"
assert_err_has "not listed in" "T3.18-i a checkout without the maintainer library says the name is not listed, not that a load failed"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'pass:codeowner-review-gate\npass:unit-tests'
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 0 "T3.18-i the maintainer fixture absent: every check green still exits 0 under the ignored flag"
SCRIPT="$_real_script"
run except-ctx --grace 0 --except-context
assert_rc 64 "T3.18-e --except-context with no value exits 64"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'pass:codeowner-review-gate\npass:unit-tests'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 6 "T3.18-f BLOCKED with the gate green is still exit 6 under the flag"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'pass:codeowner-review-gate\npass:unit-tests'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0
assert_rc 6 "T3.18-g BLOCKED with every check green and no flag is exit 6"
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE="$_gate_red"; MERGE_STATE_OVERRIDE=DIRTY
run except-ctx --grace 0 --except-context "$_gate"
assert_rc 6 "T3.18-h DIRTY with the gate red is still exit 6 under the flag"

export GH_STUB_EXC_SLEEP=30
RULES_OVERRIDE="req:$_gate,unit-tests,shard-1"; CHECKS_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\npending:shard-1'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --max-wait 4 --except-context "$_gate"
assert_rc 2 "T3.23-a gate red and another context pending: no exit 0, it waits and exits 2 at the deadline"
assert_err_has "DEADLINE-PENDING" "T3.23-a the deadline refusal is the pending one"
assert_err_has "shard-1" "T3.23-a the pending context is named"
export GH_STUB_EXC_SLEEP=3
RULES_OVERRIDE="req:$_gate,unit-tests,shard-1"; CHECKS_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\npending:shard-1'
CHECKS_AFTER_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\nfail:shard-1'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --max-wait 30 --except-context "$_gate"
assert_rc 1 "T3.23-b gate red, another context pending then red on the next poll: exit 1"
RULES_OVERRIDE="req:$_gate,unit-tests,shard-1"; CHECKS_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\npending:shard-1'
CHECKS_AFTER_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\npass:shard-1'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --max-wait 30 --except-context "$_gate"
assert_rc 0 "T3.23-c gate red, another context pending then green: exit 0"
export GH_STUB_EXC_SLEEP=30
RULES_OVERRIDE="$_exc_rules"; CHECKS_OVERRIDE=$'pending:codeowner-review-gate\npass:unit-tests'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --max-wait 30 --except-context "$_gate"
assert_rc 0 "T3.23-e the excepted gate pending and every other check green: exit 0, not held on the gate"
unset GH_STUB_EXC_SLEEP
_mutant="$SCRIPT_DIR/check-ci.mutant.$$.sh"
sed 's/watch_ff=""/watch_ff=--fail-fast/' "$SCRIPT" > "$_mutant"
if cmp -s "$SCRIPT" "$_mutant"; then fail "T3.23-d the mutation changed nothing (the watch no longer carries watch_ff)"; else pass "T3.23-d the mutant keeps --fail-fast in the watch"; fi
export GH_STUB_EXC_SLEEP=30
_real_script="$SCRIPT"; SCRIPT="$_mutant"
RULES_OVERRIDE="req:$_gate,unit-tests,shard-1"; CHECKS_OVERRIDE=$'fail:codeowner-review-gate\npass:unit-tests\npending:shard-1'; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --grace 0 --max-wait 4 --except-context "$_gate"
SCRIPT="$_real_script"; rm -f "$_mutant"
unset GH_STUB_EXC_SLEEP
if [ "$RC" -ne 2 ] || ! grep -qF "DEADLINE-PENDING" <<<"$ERR"; then pass "T3.23-d mutation check: with --fail-fast kept, the T3.23-a pending row goes RED (rc=$RC, no DEADLINE-PENDING wait)"; else fail "T3.23-d mutation check: with --fail-fast kept, the T3.23-a pending row still passed"; fi
if [ "$RC" -ne 0 ]; then pass "T3.23-d even with --fail-fast kept, a pending context is never certified green (rc=$RC)"; else fail "T3.23-d with --fail-fast kept, a pending context was certified green (rc 0)"; fi

_11274_repo() {
    local d
    d=$(mktemp -d "$STUBDIR/repo11274.XXXXXX") || return 1
    git -C "$d" init --quiet && git -C "$d" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify || return 1
    printf '%s' "$d"
}
_11274_author() { [ -f "$STUBDIR/alert-sentinels/octo_demo__42__$1.author" ] && echo present || echo absent; }
_11274_set='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"lint","integration_id":15368},{"context":"shell-unit (ubuntu-latest)","integration_id":15368}]}}]'
_11274_set_su='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"shell-unit (ubuntu-latest)","integration_id":15368}]}}]'
_11274_lint_ok_su_red='{"check_runs":[{"name":"lint","status":"completed","conclusion":"success","app":{"id":15368},"id":1},{"name":"shell-unit (ubuntu-latest)","status":"completed","conclusion":"failure","app":{"id":15368},"id":2}]}'
_11274_both_red='{"check_runs":[{"name":"lint","status":"completed","conclusion":"failure","app":{"id":15368},"id":1},{"name":"shell-unit (ubuntu-latest)","status":"completed","conclusion":"failure","app":{"id":15368},"id":2}]}'
_11274_rows=$'pass:lint\nfail:shell-unit (ubuntu-latest)'
_11274_rows_red=$'fail:lint\nfail:shell-unit (ubuntu-latest)'
_11274_seq() {
    { mkdir -p "$1" && printf '%s' "$2" > "$1/1.json" && printf '%s' "$3" > "$1/2.json"; } || { echo "FATAL: 11274 seq $1"; exit 1; }
}

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="$_11274_rows"; PRODUCERS_OVERRIDE="json:$_11274_lint_ok_su_red"
run_in_repo "$_r" cr-completed --grace 0
assert_rc 1 "11274-author-watch-ci exit 1"
if [ "$(alert_count)" = 0 ]; then pass "11274-author-watch-ci no DM"; else fail "11274-author-watch-ci no DM" "count=$(alert_count)"; fi
assert_err_has "your own PR's watch: not sent" "11274-author-watch-ci stderr says not sent"
assert_err_lacks "11274-author-watch-ci stderr has no --red" "stderr carries --red" -F -- "--red"
if [ "$(_11274_author "$_h")" = present ]; then pass "11274-author-watch-ci .author record"; else fail "11274-author-watch-ci .author record" "absent"; fi

RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="$_11274_rows"; PRODUCERS_OVERRIDE="json:$_11274_lint_ok_su_red"
run cr-completed --grace 0
assert_rc 1 "11274-author-red-other-checkout exit 1"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-red-other-checkout one DM"; else fail "11274-author-red-other-checkout one DM" "count=$(alert_count)"; fi
if grep -qF "octo/demo#42" "$STUBDIR/alerts.log"; then pass "11274-author-red-other-checkout DM names octo/demo#42"; else fail "11274-author-red-other-checkout DM names octo/demo#42" "$(cat "$STUBDIR/alerts.log")"; fi
if grep -qF -- "--red" "$STUBDIR/alerts.log"; then fail "11274-author-red-other-checkout DM has no --red" "$(cat "$STUBDIR/alerts.log")"; else pass "11274-author-red-other-checkout DM has no --red"; fi
if [ "$(_11274_author sha1)" = absent ]; then pass "11274-author-red-other-checkout no .author"; else fail "11274-author-red-other-checkout no .author" "present"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set_su"; CHECKS_OVERRIDE="$_11274_rows"; PRODUCERS_OVERRIDE="json:$_11274_lint_ok_su_red"
run_in_repo "$_r" cr-completed --grace 0
assert_rc 1 "11274-author-lint-not-required exit 1"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-lint-not-required one DM"; else fail "11274-author-lint-not-required one DM" "count=$(alert_count)"; fi
if [ "$(_11274_author "$_h")" = absent ]; then pass "11274-author-lint-not-required no .author"; else fail "11274-author-lint-not-required no .author" "present"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
_11274_seq "$STUBDIR/seq-t12" \
    '{"check_runs":[{"name":"lint","status":"completed","conclusion":"success","app":{"id":15368},"id":1},{"name":"shell-unit (ubuntu-latest)","status":"in_progress","conclusion":null,"app":{"id":15368},"id":2}]}' \
    "$_11274_lint_ok_su_red"
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="$_11274_rows"; PRODUCERS_SEQ_OVERRIDE="$STUBDIR/seq-t12"
run_in_repo "$_r" red-probe
assert_rc 1 "11274-author-watch-ci-watch exit 1"
if [ "$(alert_count)" = 0 ]; then pass "11274-author-watch-ci-watch no DM"; else fail "11274-author-watch-ci-watch no DM" "count=$(alert_count)"; fi
if [ "$(_11274_author "$_h")" = present ]; then pass "11274-author-watch-ci-watch .author record"; else fail "11274-author-watch-ci-watch .author record" "absent"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="pass:lint"
PRODUCERS_OVERRIDE='json:{"check_runs":[{"name":"lint","status":"completed","conclusion":"success","app":{"id":15368},"id":1}]}'
run_in_repo "$_r" cr-completed --grace 0
assert_rc 5 "11274-author-never-reported-ci exit 5"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-never-reported-ci one DM"; else fail "11274-author-never-reported-ci one DM" "count=$(alert_count)"; fi
if grep -qF "never reported" "$STUBDIR/alerts.log"; then pass "11274-author-never-reported-ci DM names never reported"; else fail "11274-author-never-reported-ci DM names never reported" "$(cat "$STUBDIR/alerts.log")"; fi
if [ "$(_11274_author "$_h")" = absent ]; then pass "11274-author-never-reported-ci no .author"; else fail "11274-author-never-reported-ci no .author" "present"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="$_11274_rows_red"; PRODUCERS_OVERRIDE="json:$_11274_both_red"
run_in_repo "$_r" cr-completed --grace 0
assert_rc 1 "11274-author-billing-shaped exit 1"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-billing-shaped one DM"; else fail "11274-author-billing-shaped one DM" "count=$(alert_count)"; fi
if [ "$(_11274_author "$_h")" = absent ]; then pass "11274-author-billing-shaped no .author"; else fail "11274-author-billing-shaped no .author" "present"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; PRODUCERS_OVERRIDE="json:$_11274_both_red"
CHECKS_OVERRIDE="$_11274_rows_red"$'\npass:Socket Security: Project Report\npass:CodeRabbit'
run_in_repo "$_r" cr-completed --grace 0
assert_rc 1 "11274-author-billing-cr-pass exit 1"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-billing-cr-pass one DM"; else fail "11274-author-billing-cr-pass one DM" "count=$(alert_count)"; fi
if [ "$(_11274_author "$_h")" = absent ]; then pass "11274-author-billing-cr-pass no .author"; else fail "11274-author-billing-cr-pass no .author" "present"; fi

_r=$(_11274_repo) || { echo "FATAL: 11274 repo"; exit 1; }; _h=$(git -C "$_r" rev-parse HEAD)
_11274_seq "$STUBDIR/seq-t13c" \
    '{"check_runs":[{"name":"lint","status":"in_progress","conclusion":null,"app":{"id":15368},"id":1},{"name":"shell-unit (ubuntu-latest)","status":"in_progress","conclusion":null,"app":{"id":15368},"id":2}]}' \
    "$_11274_both_red"
HEAD_SHA_OVERRIDE="$_h"; RULES_OVERRIDE="json:$_11274_set"; CHECKS_OVERRIDE="$_11274_rows_red"; PRODUCERS_SEQ_OVERRIDE="$STUBDIR/seq-t13c"
run_in_repo "$_r" red-probe
assert_rc 1 "11274-author-billing-watch exit 1"
if [ "$(alert_count)" = 1 ]; then pass "11274-author-billing-watch one DM"; else fail "11274-author-billing-watch one DM" "count=$(alert_count)"; fi
if [ "$(_11274_author "$_h")" = absent ]; then pass "11274-author-billing-watch no .author"; else fail "11274-author-billing-watch no .author" "present"; fi

_11274_seq "$STUBDIR/seq-t8" \
    '{"check_runs":[{"name":"shell-unit (ubuntu-latest)","status":"completed","conclusion":"failure","app":{"id":15368},"id":10},{"name":"shell-unit (ubuntu-latest)","status":"in_progress","conclusion":null,"app":{"id":15368},"id":20}]}' \
    '{"check_runs":[{"name":"shell-unit (ubuntu-latest)","status":"completed","conclusion":"failure","app":{"id":15368},"id":10},{"name":"shell-unit (ubuntu-latest)","status":"completed","conclusion":"success","app":{"id":15368},"id":20}]}'
RULES_OVERRIDE="json:$_11274_set_su"; CHECKS_OVERRIDE="pass:shell-unit (ubuntu-latest)"; PRODUCERS_SEQ_OVERRIDE="$STUBDIR/seq-t8"
run cr-completed
assert_rc 0 "11274-newer-run-pending exit 0"
if [ "$(alert_count)" = 0 ]; then pass "11274-newer-run-pending no alert"; else fail "11274-newer-run-pending no alert" "count=$(alert_count)"; fi
if [ "$(cat "$STUBDIR/producers-seq-count" 2>/dev/null)" = 2 ]; then pass "11274-newer-run-pending two producer reads"; else fail "11274-newer-run-pending two producer reads" "reads=$(cat "$STUBDIR/producers-seq-count" 2>/dev/null)"; fi

CRP_HOME=$(mktemp -d "$STUBDIR/crp-home.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
CRP_NOKEY_HOME=$(mktemp -d "$STUBDIR/crp-nokey.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
CRP_BADKEY_HOME=$(mktemp -d "$STUBDIR/crp-badkey.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
mkdir -p "$CRP_HOME/.config/himmel" "$CRP_BADKEY_HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$CRP_HOME/.config/himmel/go-hmac.key"
printf 'not-a-key\n' > "$CRP_BADKEY_HOME/.config/himmel/go-hmac.key"
CRP_USE_HOME="$CRP_HOME"
CRP_POST=2099-06-01T10:00:00Z; CRP_PRE=2020-06-01T10:00:00Z

crp_threads() {
    local f="$STUBDIR/rthreads.json" nodes='[]' spec id res at
    for spec in "$@"; do
        IFS='|' read -r id res at <<<"$spec"
        nodes=$(jq -c --arg id "$id" --argjson res "$res" --arg at "$at" \
            '. + [{id:$id,isResolved:$res,comments:{nodes:[{createdAt:$at,author:{__typename:"Bot",databaseId:136622811}}]}}]' <<<"$nodes")
    done
    jq -n --argjson n "$nodes" '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$n}}}}}' > "$f"
    RTHREADS_OVERRIDE="$f"
}
crp_repo() {
    CRP_REPO=$(mk_od_repo) || { echo "FATAL: crp_repo" >&2; exit 1; }
    CRP_LED="$CRP_REPO/.git/cr-critic-scores.jsonl"; : > "$CRP_LED"
    CRP_H=$(git -C "$CRP_REPO" rev-parse HEAD)
}
crp_row() {
    jq -nc --arg t "$1" --arg f "$2" --arg s "$3" --arg h "$CRP_H" --arg v "${4:-}" \
        '{kind:"finding",ts:"2099-06-01T10:01:00Z",branch:"feat/x",head:$h,model:"coderabbit",finding_id:$f,severity:$s,file:"a.sh",line:10,verdict:$v,artifact:"diff",perspective:"off",text:"x",pr:42,thread_id:$t,source:"cr-thread-recorder"}' >> "$CRP_LED"
}
la_in() {
    local repo="$1" home="$2"; shift 2
    ( cd "$repo" && CR_LEDGER="$repo/.git/cr-critic-scores.jsonl" HOME="$home" bash "$SCRIPT_DIR/cr/ledger-append.sh" "$@" >/dev/null 2>&1 )
}
crp_amend() { la_in "$CRP_REPO" "$CRP_USE_HOME" amend --head "$CRP_H" --branch feat/x --id "$1" --set "verdict=$2" --reason "recorded in the test"; }
crp_check() {
    local home_save="$HOME"
    export HOME="$CRP_USE_HOME"
    run_in_repo "$CRP_REPO" "$@"
    export HOME="$home_save"
}

crp_repo; crp_row THR1 cr-thread-aaa imp; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 3 "CRT1 a resolved post-rollout thread whose row has no verdict blocks"
assert_err_has "undispositioned CodeRabbit thread THR1" "CRT1 the refusal names the thread"
assert_err_has "ledger-append.sh amend --head $CRP_H --branch feat/x --id cr-thread-aaa" "CRT1 the exact amend is printed"
assert_verdict 3 "CRT1 verdict line exit 3"

crp_amend cr-thread-aaa fixed; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 0 "CRT2 the same thread with a signed fixed amend passes"

THREADS_OVERRIDE=1
crp_check register-then-green
assert_rc 3 "CRT3 an unresolved thread still blocks"
assert_err_has "unresolved review thread" "CRT3 the unresolved-thread reason is unchanged"
BODY_FILE_OVERRIDE="$OD_BQ_BODY"; run_in_repo "$EMPTY_LEDGER_REPO" body-file
assert_rc 3 "CRT3 an outside-diff finding still needs an exact-head row"

crp_repo; crp_threads "OLD|true|$CRP_PRE"
crp_check register-then-green
assert_rc 0 "CRT4 a resolved pre-rollout thread with no row passes"

crp_repo; crp_row THR1 cr-thread-aaa imp; crp_threads "THR1|true|$CRP_POST" "THR2|true|$CRP_POST"
THREADS_OVERRIDE=1
crp_check register-then-green --coderabbit-advisory
assert_rc 0 "CRT5 advisory mode: an open, an undispositioned and an unrecorded thread do not block"
assert_err_has "advisory CodeRabbit thread(s) open" "CRT5 the open thread prints a NOTE"
assert_err_has "NOTE — undispositioned CodeRabbit thread THR1" "CRT5 the undispositioned thread prints a NOTE"
assert_err_has "NOTE — unrecorded CodeRabbit thread THR2" "CRT5 the unrecorded thread prints a NOTE"

CRP_REPO=$(mktemp -d "$STUBDIR/crp-noled.XXXXXX") || exit 1
git -C "$CRP_REPO" init --quiet
git -C "$CRP_REPO" -c user.email=t@t -c user.name=t commit --allow-empty -m seed --quiet --no-verify
crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 0 "CRT6 no ledger file prints a NOTE and passes"
assert_err_has "has no CR ledger" "CRT6 the NOTE says why"

crp_repo; crp_row THR1 cr-thread-aaa imp; crp_threads "THR1|true|$CRP_POST"
chmod 000 "$CRP_LED"
crp_check register-then-green
chmod 600 "$CRP_LED"
if [ "$(id -u)" -eq 0 ]; then echo "  SKIP: CRT6 a ledger with mode 000 exits 2 (running as root)"; else assert_rc 2 "CRT6 a ledger with mode 000 exits 2"; fi

crp_repo; printf '{"kind":"finding","thread_id":"THR1","head":\n' >> "$CRP_LED"; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 2 "CRT6 an unparseable row for that thread exits 2"

crp_repo; crp_row THR1 cr-thread-aaa imp; crp_threads "THR1|true|$CRP_POST"
_crp_mutant="$SCRIPT_DIR/check-ci.mutant.$$.sh"
sed 's/--parity-since/--parity-bogus/' "$SCRIPT" > "$_crp_mutant"
if cmp -s "$SCRIPT" "$_crp_mutant"; then fail "CRT6 control: the mutation changed nothing"; fi
_crp_real="$SCRIPT"; SCRIPT="$_crp_mutant"
crp_check register-then-green
SCRIPT="$_crp_real"; rm -f "$_crp_mutant"
assert_rc 2 "CRT6 a failing --parity-since call exits 2"

crp_repo; crp_row THR1 cr-thread-aaa imp; crp_row THR0 cr-thread-zzz imp
crp_amend cr-thread-zzz fixed
jq -nc --arg h "$CRP_H" '{kind:"amend",ts:"2099-06-01T11:00:00Z",branch:"feat/x",target_head:$h,finding_id:"cr-thread-aaa",artifact:"diff",perspective:"off",set:{verdict:"fixed"},reason:"raw"}' >> "$CRP_LED"
crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 3 "CRT7 past the cutover a raw-appended unsigned fixed amend does not count"

crp_repo; crp_row THR1 cr-thread-aaa imp fixed; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 3 "CRT8 a verdict carried on the finding row is ignored"

crp_repo; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 3 "CRT9 a resolved post-rollout thread with no row blocks"
assert_err_has "unrecorded CodeRabbit thread THR1 - run cr-thread-recorder.sh --open --pr 42" "CRT9 the recorder command is printed"

CRP_USE_HOME="$CRP_NOKEY_HOME"
crp_repo; crp_row THR1 cr-thread-aaa imp; crp_amend cr-thread-aaa fixed; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 0 "CRT10 no GO key: an unsigned fixed amend written by ledger-append.sh clears the thread"
crp_repo; crp_row THR1 cr-thread-aaa imp fixed; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 3 "CRT10 no GO key: a verdict on the finding row alone still blocks"
assert_err_has "--id cr-thread-aaa" "CRT10 and the amend command is printed"
CRP_USE_HOME="$CRP_BADKEY_HOME"
crp_repo; crp_row THR1 cr-thread-aaa imp; crp_threads "THR1|true|$CRP_POST"
crp_check register-then-green
assert_rc 2 "CRT10 a GO key that is not 64 hex exits 2"
CRP_USE_HOME="$CRP_HOME"

OD_SUG_ID=cr-od-39c3193c8945; OD_SUG_FILE=.pre-commit-config.yaml; OD_SUG_LINE=459
OD_IMP_ID=cr-od-2b1a31ba0692; OD_IMP_FILE=marketplace/plugins/himmel-ops/README.md; OD_IMP_LINE=80-91
crp_prior() {
    case "$2" in "$FIXD"/*) ;; *) return 1 ;; esac
    export GH_STUB_PRIOR_BODY; GH_STUB_PRIOR_BODY=$(cat "$2")
    dr_check_ci "$1"
    unset GH_STUB_PRIOR_BODY
}
crp_printed() { printf '%s\n' "$ERR" | sed -n 's/^ *\(bash scripts\/cr\/ledger-append\.sh amend .*\)$/\1/p'; }
crp_run_printed() {
    local repo="$1" which="$2" line cmd n=0 rc=0
    while IFS= read -r line; do
        n=$((n + 1))
        [ "$which" = all ] || [ "$n" -le "$which" ] || continue
        cmd=${line//scripts\/cr\/ledger-append.sh/$SCRIPT_DIR/cr/ledger-append.sh}
        cmd=${cmd//<TICKET>/ACME-9001}; cmd=${cmd//<why>/tracked-separately}
        ( cd "$repo" && CR_LEDGER="$repo/.git/cr-critic-scores.jsonl" HOME="$DR_HOME" bash -c "$cmd" >/dev/null 2>&1 ) || rc=1
    done <<<"$(crp_printed)"
    return "$rc"
}
crp_finding() {
    local repo="$1" sev="$2" persp="$3" verdict="$4" reason="$5"
    la_in "$repo" "$DR_HOME" finding --head "$DR_P" --branch feat/x --model coderabbit-outside --id "$OD_SUG_ID" \
        --severity "$sev" --file "$OD_SUG_FILE" --line "$OD_SUG_LINE" --text t --perspective "$persp" \
        ${verdict:+--verdict "$verdict"} ${reason:+--reason "$reason"}
}
crp_count() { grep -c "$1" "$DR_REPO/.git/cr-critic-scores.jsonl" | tr -d ' '; }

dr_repo
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT11 a prior-head Minor outside-diff finding blocks with no row"
assert_err_lacks "CRT11 a Suggestion row prints no --verdict fixed option" "the fixed option was printed" -F -- "--verdict fixed"
assert_err_has "--verdict deferred --deferred-to <TICKET> --fu-class polish --reason-code polish" "CRT11 the deferral with its reason code is shown first"
if la_in "$DR_REPO" "$DR_HOME" finding --head "$DR_P" --branch feat/x --model coderabbit-outside --id "$OD_SUG_ID" --severity sug --file "$OD_SUG_FILE" --line "$OD_SUG_LINE" --text t --verdict deferred --deferred-to ACME-9001 --fu-class polish --reason-code polish --reason tracked; then pass "CRT11 the printed command (with a ticket) is accepted"; else fail "CRT11 the printed command (with a ticket) is accepted"; fi
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT11 writing the printed command makes check-ci exit 0"
dr_repo
crp_prior "$DR_REPO" "$OD_RANGE_BODY"
assert_rc 3 "CRT11 a prior-head Major outside-diff finding blocks with no row"
assert_err_has '--verdict fixed --reason "fixed in <sha>"' "CRT11 a Major row still prints the fixed option"
assert_err_has "--reason-code <code>" "CRT11 every deferred/disproved command names a reason code"

dr_repo
crp_finding "$DR_REPO" imp off fixed "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12 a Minor finding recorded imp and fixed is a severity mismatch"
assert_err_has "severity mismatch: $OD_SUG_ID is recorded imp, CodeRabbit's body says sug" "CRT12 the mismatch names both severities"
assert_err_has "--set severity=sug" "CRT12 the severity correction is printed"
assert_err_has "--set class=unattributed" "CRT12 the deferral amend carries class=unattributed"
assert_err_has "--artifact diff --perspective off" "CRT12 both commands carry the row's artifact and perspective"

dr_repo
crp_finding "$DR_REPO" crit off fixed "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12a a Minor finding recorded crit and fixed is a severity mismatch"
if crp_run_printed "$DR_REPO" all; then pass "CRT12a both printed commands are accepted by ledger-append.sh"; else fail "CRT12a both printed commands are accepted by ledger-append.sh"; fi
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT12a the printed recovery clears it"
check_eq "CRT12a the original finding row is still there, once" "1" "$(crp_count '"kind":"finding"')"
check_eq "CRT12a both amends are in the ledger, signed" "2" "$(crp_count '"amend_mac"')"

dr_repo
crp_finding "$DR_REPO" crit off fixed "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
crp_run_printed "$DR_REPO" 1 || fail "CRT12b the severity amend is accepted"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12b correcting the severity alone does not allow fixed"
assert_err_has "SUGGESTION-DEFER $OD_SUG_ID" "CRT12b the refusal is SUGGESTION-DEFER"

dr_repo
la_in "$DR_REPO" "$DR_HOME" finding --head "$DR_P" --branch feat/x --model coderabbit-outside --id "$OD_IMP_ID" --severity crit \
    --file "$OD_IMP_FILE" --line "$OD_IMP_LINE" --text t --verdict fixed --reason "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_RANGE_BODY"
assert_rc 3 "CRT12c a Major finding recorded crit and fixed is a severity mismatch"
check_eq "CRT12c only the severity amend is printed" "1" "$(crp_printed | grep -c .)"
crp_run_printed "$DR_REPO" all || fail "CRT12c the severity amend is accepted"
crp_prior "$DR_REPO" "$OD_RANGE_BODY"
assert_rc 0 "CRT12c after the severity amend alone, check-ci exits 0 (the corrected severity is imp)"

dr_repo
crt12d_dest="$DR_REPO/.git/cr-critic-scores.jsonl"
jq -nc --arg h "${DR_P:0:7}" --arg r "fixed in $DR_F" --arg id "$OD_SUG_ID" --arg f "$OD_SUG_FILE" \
    '{kind:"finding",ts:"2026-12-09T00:00:00Z",branch:"feat/x",head:$h,model:"coderabbit-outside",finding_id:$id,severity:"imp",file:$f,line:459,verdict:"fixed",artifact:"diff",perspective:"off",reason:$r,text:"t"}' >> "$crt12d_dest"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12d a legacy short-head row is read as the reader reads it and reports the mismatch"
assert_err_has "--head ${DR_P:0:7} " "CRT12d the printed commands carry the 7-hex head"
if crp_run_printed "$DR_REPO" all; then pass "CRT12d the printed commands are accepted"; else fail "CRT12d the printed commands are accepted"; fi
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT12d the printed recovery clears the short-head row"

dr_repo
crp_finding "$DR_REPO" imp on fixed "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12d2 a mismatched row on a non-default perspective blocks"
assert_err_has "--perspective on" "CRT12d2 the printed commands carry the row's perspective"
if crp_run_printed "$DR_REPO" all; then pass "CRT12d2 each amend finds the row (not 'amend found NO finding')"; else fail "CRT12d2 each amend finds the row"; fi
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT12d2 the printed recovery clears it"

dr_repo
CRT12F_BR="feat/it's;x"
la_in "$DR_REPO" "$DR_HOME" finding --head "$DR_P" --branch "$CRT12F_BR" --model coderabbit-outside --id "$OD_SUG_ID" \
    --severity imp --file "$OD_SUG_FILE" --line "$OD_SUG_LINE" --text t --perspective on --verdict fixed --reason "fixed in $DR_F"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 3 "CRT12f a mismatched row on a branch with a quote and a semicolon blocks"
assert_err_has "--branch 'feat/it'\\''s;x'" "CRT12f the printed commands quote the row's branch"
if crp_run_printed "$DR_REPO" all; then pass "CRT12f each printed amend runs with the quoted branch"; else fail "CRT12f each printed amend runs with the quoted branch"; fi
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT12f the printed recovery clears it"

dr_repo
crp_finding "$DR_REPO" sug off "" ""
la_in "$DR_REPO" "$DR_HOME" amend --head "$DR_P" --branch feat/x --id "$OD_SUG_ID" --set severity=imp --reason "real fault" || fail "CRT12e the escalation amend is accepted"
la_in "$DR_REPO" "$DR_HOME" amend --head "$DR_P" --branch feat/x --id "$OD_SUG_ID" --set verdict=fixed --set "reason=fixed in $DR_F" --reason r || fail "CRT12e the fixed amend is accepted"
crp_prior "$DR_REPO" "$OD_BQ_BODY"
assert_rc 0 "CRT12e an honest escalation (raised sug, signed amend to imp, then fixed) is a disposition"

cat > "$STUBDIR/sleep" <<'EOF'
#!/usr/bin/env bash
echo "PATH-sleep $*" >> "$(dirname "$0")/sleepcount"
exit 0
EOF
chmod +x "$STUBDIR/sleep" || { echo "FATAL: chmod on sleep trap failed"; exit 1; }
nw_sleeps() { wc -l < "$STUBDIR/sleepcount" | tr -d ' '; }

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE=$'pass:unit-tests\npending:shard-1'
run except-ctx --no-wait
assert_rc 7 "NW-a pending checks under --no-wait return exit 7 at once"
assert_out_has "no-wait state=pending" "NW-a the structured pending state is printed"
assert_err_has "PENDING (--no-wait)" "NW-a the pending line names the one-shot read and shard-1"
check_eq "NW-a zero sleeps on pending CI (CHECK_CI_SLEEP_CMD and PATH sleep both trapped)" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; RULES_OVERRIDE="req:unit-tests,shard-1"; CHECKS_OVERRIDE="pass:unit-tests"
run except-ctx --no-wait
assert_rc 7 "NW-b a required check not yet reported is pending (7), never MERGE-BLOCKED (5)"
check_eq "NW-b zero sleeps while a required check is missing" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE="pass:unit-tests"
run except-ctx --no-wait
assert_rc 0 "NW-c green CI under --no-wait exits 0"
assert_out_has "no-wait state=green" "NW-c the structured green state is printed"
check_eq "NW-c zero sleeps on green CI" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE=$'fail:unit-tests\npending:shard-1'
run except-ctx --no-wait
assert_rc 1 "NW-d a red check under --no-wait is exit 1 even while another check is pending"
assert_out_has "no-wait state=red" "NW-d the structured red state is printed"
check_eq "NW-d zero sleeps on red CI" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; HEAD_OVERRIDE=moving; CHECKS_OVERRIDE="pass:unit-tests"
run except-ctx --no-wait
assert_rc 2 "NW-e a PR head that moves during the one-shot run still refuses (exit 2)"
check_eq "NW-e zero sleeps on the moved-head refusal" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE="pass:unit-tests"; MERGE_STATE_OVERRIDE=BLOCKED
run except-ctx --no-wait
assert_rc 6 "NW-f a blocked merge state is still exit 6 under --no-wait"
check_eq "NW-f zero sleeps on the blocked merge state" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
run no-pr --no-wait
assert_rc 2 "NW-g an unresolvable PR is still exit 2 under --no-wait"
check_eq "NW-g zero sleeps on the unresolvable PR" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"
run never-register --no-wait
assert_rc 7 "NW-h checks not yet registered under --no-wait are pending (7), not a grace wait"
check_eq "NW-h zero sleeps while no check is registered" 0 "$(nw_sleeps)"

rm -f "$STUBDIR/sleep"
run_fake_clock() {
    : > "$STUBDIR/naps"
    SLEEP_CMD_OVERRIDE=fake_nap; POLL_OVERRIDE=1
    BASH_ENV="$STUBDIR/fake-clock.sh" FAKE_NAPS="$STUBDIR/naps" run cr-completed "$@"
}
naps() { wc -l < "$STUBDIR/naps" | tr -d ' '; }

RULES_OVERRIDE="req:codeowner-review-gate,unit-tests"
CHECK_CI_DISTINCT_DEADLINE=1 run_fake_clock --grace 8 --max-wait 2
assert_rc 7 "GB-a --max-wait spent inside the required-check --grace window is DEADLINE-PENDING (7), not 5"
assert_err_has "DEADLINE-PENDING" "GB-a the verdict names the deadline"
assert_err_lacks "GB-a no BLOCKED verdict, no operator DM" "BLOCKED present" -F "BLOCKED"
check_eq "GB-a the deadline sends no operator DM" 0 "$(alert_count)"

RULES_OVERRIDE="req:codeowner-review-gate,unit-tests"
run_fake_clock --grace 8 --max-wait 2
assert_rc 2 "GB-b without CHECK_CI_DISTINCT_DEADLINE the same deadline stays exit 2, never 5"

MERGE_STATE_OVERRIDE=BLOCKED
CHECK_CI_DISTINCT_DEADLINE=1 run_fake_clock --grace 8 --max-wait 2
assert_rc 7 "GB-c --max-wait spent inside the merge-state --grace window is DEADLINE-PENDING (7), not 6"
check_eq "GB-c two one-second polls spend the two-second deadline" 2 "$(naps)"

MERGE_STATE_OVERRIDE=BLOCKED
CHECK_CI_DISTINCT_DEADLINE=1 FAKE_NAP_STEP=4 run_fake_clock --grace 3 --max-wait 3
assert_rc 7 "GB-d a poll that crosses both the --grace and --max-wait cutoffs is DEADLINE-PENDING (7), not 6"
assert_err_has "merge state" "GB-d the deadline came from the merge-state window"
check_eq "GB-d one slow poll crosses both cutoffs" 1 "$(naps)"

NW_RESET=$(( $(date +%s) + 300 ))
SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE=$'pass:unit-tests\npending:shard-1'; RULES_OVERRIDE="none"
CHECK_CI_CACHE=1 CHECK_CI_CACHE_DIR="$STUBDIR/nw-cache" GH_STUB_RL_BUDGET="100 $NW_RESET 250 $NW_RESET" GH_STUB_GQL_REMAINING=250 GH_STUB_GQL_RESET="$NW_RESET" \
    run except-ctx --no-wait
assert_rc 7 "NW-i --no-wait with the cache on and the API budget low is pending (7)"
check_eq "NW-i zero sleeps while the API budget is low (the reset wait is never taken)" 0 "$(nw_sleeps)"

SLEEP_CMD_OVERRIDE="$STUBDIR/counting-sleep"; CHECKS_OVERRIDE="fail:unit-tests"; RULES_OVERRIDE="req:unit-tests"
run except-ctx --no-wait
assert_rc 1 "NW-j a failed required check under --no-wait is exit 1"
assert_out_has "no-wait state=red" "NW-j the structured red state is printed for a failed required check"
check_eq "NW-j zero sleeps on a failed required check" 0 "$(nw_sleeps)"

settles() { paste -sd, - < "$STUBDIR/sleepargs"; }
SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"
run except-ctx --no-wait --settle 5
assert_rc 0 "NW-k --no-wait with an explicit --settle 5 on green CI exits 0"
check_eq "NW-k the only wait is the 5 s settle" 5 "$(settles)"
for _nw in turnfail:1 turnpend:7 appears:7; do
    SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"; CHECKS_OVERRIDE="${_nw%:*}:shard-1"
    run except-ctx --no-wait --settle 5
    assert_rc "${_nw#*:}" "NW-l a check that ${_nw%:*}s during the settle decides the verdict"
    check_eq "NW-l ${_nw%:*}: nothing but the settle was waited" 5 "$(settles)"
done
SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"; CHECKS_OVERRIDE="turnfail:shard-1"
SETTLE_OVERRIDE=5
run except-ctx --no-wait
assert_rc 0 "NW-m --no-wait without --settle never settles, CHECK_CI_SETTLE included"
check_eq "NW-m no sleep at all" "" "$(settles)"
SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"; HEAD_OVERRIDE=moving
run except-ctx --no-wait --settle 5
assert_rc 2 "NW-q a head that moves between the two looks refuses"
SLEEP_CMD_OVERRIDE="$STUBDIR/arg-sleep"; THREADS_OVERRIDE=latethread
run except-ctx --no-wait --settle 5
assert_rc 3 "NW-r a thread that lands during the settle refuses"
check_eq "NW-r the one wait was the settle" 5 "$(settles)"
RULES_OVERRIDE="json:$_rule_id"; CHECKS_OVERRIDE="$_both_checks"; PRODUCERS_OVERRIDE=ratelimit
run cr-completed --no-wait
assert_rc 7 "NW-s transiently unreadable required-check producers are pending (7) under --no-wait, never 5"
MERGE_STATE_OVERRIDE=UNKNOWN
run except-ctx --no-wait
assert_rc 7 "NW-n a merge state GitHub has not computed yet is pending (7) under --no-wait"
RULES_OVERRIDE="ratelimit-core"
run except-ctx --no-wait
assert_rc 7 "NW-o a transiently unreadable required set is pending (7) under --no-wait, never 5"
BUDGET_PREFLIGHT_OVERRIDE=1; QUOTA_OVERRIDE=out-far
run except-ctx --no-wait
assert_rc 7 "NW-p an exhausted API budget is pending (7) under --no-wait"
rm -rf "$STUBDIR/quota"

echo
echo "ran $COUNT cases; PASS=$PASS FAIL=$FAIL"
if [ "$COUNT" -ne 371 ]; then echo "CASE-COUNT MISMATCH: ran $COUNT want 371"; exit 1; fi
[ "$FAIL" -eq 0 ] || exit 1
