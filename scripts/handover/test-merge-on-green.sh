#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Tests for handover/merge-on-green.sh — the armed-chain auto-merge
# chokepoint. The wrapper has NO env seams for `gh`/`check-ci` (gate integrity):
# so each case runs a COPY of the script in a temp tree
# ($tmp/scripts/handover/merge-on-green.sh) with a stub check-ci at the fixed
# sibling path ($tmp/scripts/check-ci.sh) and a stub `gh` FIRST on PATH. Asserts
# the fail-closed gate sequence + that a real merge only ever fires with
# --squash + --match-head-commit <certified-sha>.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib-stand-in-program.sh"
KP=ACME

unset ARMAUTOMERGE CR_MERGE_GATE_OK
unset STUB_LAND_FROM STUB_LAND_TO STUB_LAND_ON_CHECKS STUB_ON_CHECKS_CMD STUB_LAND_ON_VIEW STUB_RESTART_TITLE_AFTER_FILES STUB_RESTART_TITLE_LATE MOG_NOGO MOG_NOGO_LATE nogo_scope
unset HIMMEL_CONSOLE_LEG HIMMEL_WORKER_SESSION_DOC
unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_NAME
unset HIMMEL_REPO
unset T3_USERDATA T3CODE_HOME
export JIRA_PROJECT_KEY=ACME
export MERGE_STATIC_RECHECK=0
export MOG_STATION=true
export MERGE_ON_GREEN_FULL_OUTPUT=1

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOG="$SCRIPT_DIR/merge-on-green.sh"

MOG_SUITE_TMP=$(mktemp -d "${TMPDIR:-/tmp}/mog-suite.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
if [ -z "$MOG_SUITE_TMP" ] || [ ! -d "$MOG_SUITE_TMP" ]; then echo "FAIL: mktemp -d produced no suite TMPDIR" >&2; exit 1; fi
trap 'chmod -R u+rwX "$MOG_SUITE_TMP"; rm -rf "$MOG_SUITE_TMP"' EXIT
export TMPDIR="$MOG_SUITE_TMP"
export MOG_STATION_LOG="$MOG_SUITE_TMP/station.log"
export MOG_DONE_CHECK=true

MOG_VICTIM_SH="$MOG_SUITE_TMP/mog-victim.sh"
cat >"$MOG_VICTIM_SH" <<'EOF'
[ -n "${MOG_SUITE_PID-}" ] || exit 0
victim="" pid=${MOG_VICTIM_START:-$$}
while [ -n "$pid" ] && [ "$pid" -gt 1 ] && [ "$pid" != "$MOG_SUITE_PID" ]; do
    case "$(ps -o args= -p "$pid" 2>/dev/null)" in *scripts/handover/merge-on-green.sh*) victim=$pid ;; esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
done
printf '%s\n' "$victim"
EOF
MOG_SUITE_PID=$$
export MOG_VICTIM_SH MOG_SUITE_PID

MOG_HOLD_JIRA="$MOG_SUITE_TMP/hold-jira.sh"
cat >"$MOG_HOLD_JIRA" <<'EOF'
#!/usr/bin/env bash
[ -z "${STUB_HOLD_JIRA_FAIL:-}" ] || exit 1
printf '%s\tTask\n' "$2"
labels=${STUB_HOLD_LABELS:-}
[ ! -f "$HOME/.himmel/state/hold-labels" ] || labels=$(cat "$HOME/.himmel/state/hold-labels")
[ -z "$labels" ] || printf 'Labels: %s\n' "$labels"
EOF
chmod +x "$MOG_HOLD_JIRA"

MOG_HOME=$(mktemp -d "${TMPDIR:-/tmp}/mog-home.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
if [ -z "$MOG_HOME" ] || [ ! -d "$MOG_HOME" ]; then echo "FAIL: mktemp -d produced no HOME sandbox" >&2; exit 1; fi
export HOME="$MOG_HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_INSTALLED_PLUGINS_JSON="$MOG_HOME/installed_plugins.json"

. "$SCRIPT_DIR/../lib/red-control.sh"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

MOG_RUN_GREEN='[{"conclusion":"cancelled","createdAt":"2026-10-10T01:41:58Z","databaseId":38014176513,"event":"push","headSha":"34d7d3d317ee8ba21db397fa0d7abd8c10a8027c","status":"completed"},{"conclusion":"cancelled","createdAt":"2026-10-10T00:58:28Z","databaseId":38011295134,"event":"push","headSha":"5286ec495369d71a198a334d02647ba31fc78d0e","status":"completed"},{"conclusion":"success","createdAt":"2026-10-09T23:02:19Z","databaseId":38002387566,"event":"push","headSha":"3b31ceaa568b628ebb3edad04630307adfc1602f","status":"completed"},{"conclusion":"success","createdAt":"2026-10-09T21:21:08Z","databaseId":37992919316,"event":"push","headSha":"f3395dbb5a6ac2fa4f1a0c54da6dfcbd0e0c1b0c","status":"completed"}]'
export STUB_RUN_LIST_JSON_DEFAULT="$MOG_RUN_GREEN"

LAST_GH_LOG=""; LAST_AUDIT=""; LAST_CLEAR_LOG=""; LAST_ERR=""; LAST_JIRA_LOG=""

mog_build_fixture() {
    local tmp="$1"

    mkdir -p "$tmp/scripts/handover" "$tmp/scripts/lib" "$tmp/scripts/cr" "$tmp/scripts/hooks" "$tmp/bin"
    cp "${MOG_SRC:-$MOG}" "$tmp/scripts/handover/merge-on-green.sh" || return 1
    cp "${ANCHOR_HANDOFF_SRC:-$SCRIPT_DIR/../cr/anchor-handoff.sh}" "$tmp/scripts/cr/anchor-handoff.sh" || return 1
    cp "${WT_INUSE_SRC:-$SCRIPT_DIR/../lib/worktree-inuse.sh}" "$tmp/scripts/lib/worktree-inuse.sh" || return 1
    mkdir -p "$tmp/scripts/handover/chief-kit" "$tmp/scripts/setup"
    cp "$SCRIPT_DIR/../setup/dedupe-plugin-installs.sh" "$tmp/scripts/setup/dedupe-plugin-installs.sh" || return 1
    cp "$SCRIPT_DIR/chief-kit/append-results.sh" "$tmp/scripts/handover/chief-kit/append-results.sh" || return 1
    cp "$SCRIPT_DIR/chief-kit/owe.sh" "$tmp/scripts/handover/chief-kit/owe.sh" || return 1
    cp "$SCRIPT_DIR/chief-kit/owed-events.py" "$tmp/scripts/handover/chief-kit/owed-events.py" || return 1
    cp "$SCRIPT_DIR/../lib/pr_remainder.py" "$tmp/scripts/lib/pr_remainder.py" || return 1
    case "${MOG_BO_REPORT:-real}" in
        none) ;;
        hang) mkdir -p "$tmp/scripts/eval/bug-origin"
              printf 'import time\ntime.sleep(40)\n' > "$tmp/scripts/eval/bug-origin/bug-origin-report.py" ;;
        *) if [ -n "${MOG_CONFLICTS_REPORT:-}" ]; then
               mkdir -p "$tmp/scripts/eval/conflicts"
               ln -s "$SCRIPT_DIR/../eval/bug-origin" "$tmp/scripts/eval/bug-origin"
               ln -s "$SCRIPT_DIR/../eval/judge-accuracy" "$tmp/scripts/eval/judge-accuracy"
               [ "$MOG_CONFLICTS_REPORT" != fail ] || printf 'import sys\nsys.exit(1)\n' > "$tmp/scripts/eval/conflicts/conflicts.py"
               [ "$MOG_CONFLICTS_REPORT" != hang ] || printf 'import time\ntime.sleep(40)\n' > "$tmp/scripts/eval/conflicts/conflicts.py"
           else
               ln -s "$SCRIPT_DIR/../eval" "$tmp/scripts/eval"
           fi ;;
    esac
    if [ "${MOG_TIMEOUT_SHIM:-0}" = "1" ]; then
        printf '#!/usr/bin/env bash\ncase "$*" in\n  *cr-thread-recorder*) printf "%%s\\n" "$*" >> "%s/cr-timeout.log"; exit 0 ;;\n  *mergeCommit,headRefOid,isCrossRepository*|*conflicts.py*) printf "%%s\\n" "$*" >> "%s/cf-timeout.log"; exit 0 ;;\n  *mergedAt*|*bug-origin-report*) printf "%%s\\n" "$*" >> "%s/timeout.log"; exit 0 ;;\nesac\nexec %s "$@"\n' \
            "$tmp" "$tmp" "$tmp" "$(command -v timeout || command -v gtimeout)" > "$tmp/bin/timeout"
        chmod +x "$tmp/bin/timeout"
    fi
    if [ "${MOG_GIT_FETCH_LOG:-0}" = "1" ]; then
        # shellcheck disable=SC2016 # $@ and $* must reach the shim FILE unexpanded
        printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != fetch ] || { printf "%%s\\n" "$*" >> "%s/git-fetch.log"; break; }; done\nexec %s "$@"\n' \
            "$tmp" "$(command -v git)" > "$tmp/bin/git"
        chmod +x "$tmp/bin/git"
    fi
    cp "${TS_LIB_SRC:-$SCRIPT_DIR/../lib/ticket-status.sh}" "$tmp/scripts/lib/ticket-status.sh" || return 1
    cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh" || return 1
    cp "$SCRIPT_DIR/../lib/required-checks.sh" "$SCRIPT_DIR/../lib/prim.sh" "$SCRIPT_DIR/../lib/flock.sh" "$SCRIPT_DIR/../lib/status-marker.sh" "$SCRIPT_DIR/../lib/merge-rows-effective.py" "$tmp/scripts/lib/" || return 1
    cp -r "$SCRIPT_DIR/../lib/flock-fallback" "$tmp/scripts/lib/" || return 1
    # shellcheck disable=SC2016 # $* must reach the stub FILE unexpanded
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/funnel.log"\n' "$tmp" > "$tmp/scripts/handover/chief-kit/worker-jira-status.sh"
    cat > "$tmp/scripts/cr/cr-thread-recorder.sh" <<'STUB'
#!/usr/bin/env bash
d=$(cd "$(dirname "$0")/../.." && pwd)
printf '%s\n' "$*" >> "$d/recorder.log"
printf 'GH_CMD=%s LEDGER=%s WAIT=%s SLEEP=%s TOKENS=%s FLOOR=%s CAP=%s REPO=%s\n' "${GH_CMD-unset}" "${CR_LEDGER-unset}" "${CR_RECORDER_MAX_WAIT-unset}" "${CR_RECORDER_SLEEP_CMD-unset}" "${CR_RECORDER_GH_TOKENS-unset}" "${CR_RECORDER_FLOOR-unset}" "${CR_RECORDER_LIST_CAP-unset}" "${CR_RECORDER_REPO-unset}" >> "$d/recorder.env"
[ -z "${STUB_RECORDER_SLEEP:-}" ] || sleep "$STUB_RECORDER_SLEEP"
exit "${STUB_RECORDER_RC:-0}"
STUB
    cp "$SCRIPT_DIR/../lib/coderabbit-available.sh" "$tmp/scripts/lib/coderabbit-available.sh" || return 1
    cp "$SCRIPT_DIR/../lib/coderabbit-trigger-ledger.sh" "$SCRIPT_DIR/../lib/nwo.sh" "$SCRIPT_DIR/../lib/coderabbit-signal.sh" "$tmp/scripts/lib/" || return 1
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$tmp/scripts/lib/handover-path.sh" || return 1
    cat > "$tmp/scripts/lib/interaction-call.sh" <<'STUBIC'
interaction_phase() { printf 'shadow'; }
interaction_target_state() { IC_TARGET=no; }
interaction_reason_category() { printf 'pass'; }
interaction_call() { IC_RESULT=skip IC_TARGET=no IC_PHASE=- IC_REASON="" IC_AUDIT="" IC_NEXT="" IC_LIVE="" IC_EVAL=""; return 0; }
interaction_tip_check() { IC_RESULT=skip IC_TARGET=no IC_PHASE=- IC_REASON="" IC_AUDIT="" IC_NEXT="" IC_LIVE="" IC_EVAL=""; return 0; }
interaction_receipt() { return 0; }
interaction_confirm() { return 0; }
interaction_cmd_verdict() {
    if [ "${1:-1}" != 0 ]; then
        case "${2:-}" in
            *"base branch policy prohibits the merge"*|*"equired status check"*|*"Repository rule violations"*|*"approving review is required"*|*"Head branch was modified"*|*"Pull request is not mergeable"*) printf 'rejected'; return 0 ;;
        esac
    fi
    printf 'uncertain'
 }
STUBIC
    cp "${GO_GATE_SRC:-$SCRIPT_DIR/../lib/go-gate.sh}" "$tmp/scripts/lib/go-gate.sh" || return 1
    for _mog_lib in go-head-nogo.sh git-clean.sh load-dotenv.sh user-slug.sh forge.sh forge-github.sh forge-bitbucket.sh project-mode.sh coderabbit-trigger-ledger.sh coderabbit-available.sh; do
        cp "$SCRIPT_DIR/../lib/$_mog_lib" "$tmp/scripts/lib/$_mog_lib" || return 1
    done
    cp "${MBA_LIB_SRC:-$SCRIPT_DIR/../lib/merge-block-alert.sh}" "$tmp/scripts/lib/merge-block-alert.sh" || return 1
    cp "$SCRIPT_DIR/../lib/resolve-node.sh" "$tmp/scripts/lib/resolve-node.sh" || return 1
    cp "$SCRIPT_DIR/../lib/chokepoint-seam-guard.sh" "$tmp/scripts/lib/chokepoint-seam-guard.sh" || return 1
    cp "$SCRIPT_DIR/../chokepoints.json" "$tmp/scripts/chokepoints.json" || return 1
    cp "$SCRIPT_DIR/../lib/check-pr-title.sh" "$tmp/scripts/lib/check-pr-title.sh" || return 1
    cp "$SCRIPT_DIR/../hooks/check-commit-msg.sh" "$tmp/scripts/hooks/check-commit-msg.sh" || return 1
    cp "$SCRIPT_DIR/../lib/project-mode.sh" "$tmp/scripts/lib/project-mode.sh" || return 1
    chmod +x "$tmp/scripts/lib/check-pr-title.sh" "$tmp/scripts/hooks/check-commit-msg.sh"
    cp "$SCRIPT_DIR/../ci/ci-trust-paths.txt" "$tmp/trust-paths.base" || return 1
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/alerts.log"\n[ -z "${STUB_ALERT_FAIL:-}" ]\n' "$tmp" > "$tmp/bin/alert-sender"
    chmod +x "$tmp/bin/alert-sender"
    printf '{"allowFrom":["555"]}\n' > "$tmp/access.json"
    : > "$tmp/alerts.log"
    if [ "${STUB_ALERT_PRESEED:-0}" = "1" ]; then
        mkdir -p "$tmp/alerts"
        : > "$tmp/alerts/owner_repo__77__${STUB_SHA-abc123def456}"
    fi
    if [ "${NO_CHECK_CI:-0}" != "1" ]; then
        # shellcheck disable=SC2086 # word-split on purpose: one code per line
        printf '%s\n' ${STUB_CI_RCS:-${STUB_CI_RC:-0}} > "$tmp/scripts/check-ci.rcs"
        cat > "$tmp/scripts/check-ci.sh" <<'STUBCI'
#!/usr/bin/env bash
d=$(dirname "$0")
: > "$d/check-ci.ran"
[ -z "${STUB_CI_COMMIT:-}" ] || git commit -q --allow-empty -m "made during the CI watch"
printf "%s" "${MERGE_WATCH_POST_GO:-}" > "$d/check-ci.postgo"
[ -z "${STUB_CI_OUT:-}" ] || printf '%s\n' "$STUB_CI_OUT" >&2
printf "%s\n" "${CHECK_CI_DISTINCT_DEADLINE:-}" >> "$d/check-ci.distinct"
printf "%s\n" "$*" >> "$d/check-ci.args"
n=$(( $(cat "$d/check-ci.count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$d/check-ci.count"
rc=$(sed -n "${n}p" "$d/check-ci.rcs")
[ -n "$rc" ] || rc=$(tail -n 1 "$d/check-ci.rcs")
[ -z "${STUB_CI_RED_AT:-}" ] || case " $* " in *" --no-wait "*) [ "${!#}" -lt "$STUB_CI_RED_AT" ] || rc=1 ;; esac
date -u +%s > "$d/check-ci.at"
exit "$rc"
STUBCI
        chmod +x "$tmp/scripts/check-ci.sh"
    fi

    if [ "${STUB_NO_CLEARER:-0}" != "1" ]; then
        mkdir -p "$tmp/scripts/cr"
        # shellcheck disable=SC2016
        printf '#!/usr/bin/env bash\necho "clear-cr-marker $*" >> "$GH_LOG"\necho "$*" >> "$CLEAR_LOG"\npwd -P >> "$CLEAR_LOG.cwd"\nexit %s\n' \
            "${STUB_CLEAR_RC:-0}" > "$tmp/scripts/cr/clear-review-marker.sh"
        chmod +x "$tmp/scripts/cr/clear-review-marker.sh"
    fi

    cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
all_args="$*"
verb="$1 $2"
repo_arg="${3:-}"
api_path="${2:-}"
json=""
jqexpr=""
run_branch="" run_workflow="" run_attempt="" run_event=""
while [ $# -gt 0 ]; do case "$1" in --json) json="${2:-}";; --jq) jqexpr="${2:-}";; --branch) run_branch="${2:-}";; --workflow) run_workflow="${2:-}";; --attempt) run_attempt="${2:-}";; --event) run_event="${2:-}";; esac; shift; done
nwo="${STUB_NWO:-owner/repo}"
def_files='[{"filename":"README.md"}]'
gh_hint() { [ "${STUB_GH_HINT:-0}" = "1" ] || return 0; printf 'hint: if you need to wait for this pull request to be merged or its checks to complete, do not poll it in a loop: one blocking call returns the moment its state changes, costs a single API request instead of one per interval, and leaves the rate limit free for other work\nhint: use this instead of polling: gh event listen --repo %s\n' "$nwo" >&2; }
case "$verb" in
    "pr list")
        [ "${STUB_OPEN_PRS_FAIL:-0}" = "1" ] && { echo "gh: list failed" >&2; exit 1; }
        printf '%s' "${STUB_OPEN_PRS-}"; exit 0 ;;
    "pr view")
        [ "${STUB_NO_PR:-0}" = "1" ] && { echo 'no pull requests found for branch "x"' >&2; gh_hint; exit 1; }
        [ "${STUB_NO_CWD_PR:-0}" = "1" ] && [ "${repo_arg#-}" != "$repo_arg" ] && { echo 'no pull requests found for branch "main"' >&2; exit 1; }
        [ "${STUB_STATE_FAIL:-0}" = "hint-only" ] && { gh_hint; exit 1; }
        [ "${STUB_STATE_FAIL:-0}" = "1" ] && { echo "gh: api error" >&2; exit 1; }
        case "$json" in
            title)
                printf '%s' "${STUB_PR_TITLE-fix(x): ACME-1 stub title}" ;;
            title,author)
                # Guard 3c's
                # own query, distinct from the "title"-only case above (jira's
                # caller never asks for author) — tab-separated title\tauthor,
                # matching the wrapper's --jq expression.
                printf '%s\t%s' "${STUB_PR_TITLE-fix(x): ACME-1 stub title}" "${STUB_PR_AUTHOR-someone}" ;;
            "state,url,number,headRefOid,baseRefName,headRefName")
                # Consolidated meta query (baseRefName; then headRefName, LAST, for the
                # post-merge worktree prune):
                # state|url|number|headRefOid|baseRefName|headRefName.
                if [ "${STUB_META_5FIELD:-0}" = "1" ]; then
                    # Shape without headRefName. The wrapper
                    # must refuse, not let head_branch collapse onto pr_base.
                    printf '%s|https://github.com/%s/pull/%s|%s|%s|%s' \
                        "${STUB_STATE-OPEN}" "$nwo" "${STUB_NUM:-77}" "${STUB_NUM:-77}" "${STUB_SHA-abc123def456}" "${STUB_BASE-main}"
                    exit 0
                fi
                printf '%s|https://github.com/%s/pull/%s|%s|%s|%s|%s' \
                    "${STUB_STATE-OPEN}" "$nwo" "${STUB_NUM:-77}" "${STUB_NUM:-77}" "${STUB_SHA-abc123def456}" "${STUB_BASE-main}" "${STUB_HEAD_BRANCH-feat/stub-head}"
                gh_hint ;;
            "state,url,number,headRefOid,baseRefName,isCrossRepository,headRefName")
                if [ -n "${STUB_STATE_SECOND:-}" ] && [ "$(grep -c 'isCrossRepository,headRefName' "$GH_LOG")" -gt 1 ]; then STUB_STATE="$STUB_STATE_SECOND"; fi
                if [ "${STUB_META_5FIELD:-0}" = "1" ]; then
                    printf '%s|https://github.com/%s/pull/%s|%s|%s|%s' \
                        "${STUB_STATE-OPEN}" "$nwo" "${STUB_NUM:-77}" "${STUB_NUM:-77}" "${STUB_SHA-abc123def456}" "${STUB_BASE-main}"
                    exit 0
                fi
                if [ "${STUB_META_OLD6:-0}" = "1" ]; then
                    printf '%s|https://github.com/%s/pull/%s|%s|%s|%s|%s' \
                        "${STUB_STATE-OPEN}" "$nwo" "${STUB_NUM:-77}" "${STUB_NUM:-77}" "${STUB_SHA-abc123def456}" "${STUB_BASE-main}" "${STUB_HEAD_BRANCH-feat/stub-head}"
                    exit 0
                fi
                printf '%s|https://github.com/%s/pull/%s|%s|%s|%s|%s|%s' \
                    "${STUB_STATE-OPEN}" "$nwo" "${STUB_NUM:-77}" "${STUB_NUM:-77}" "${STUB_SHA-abc123def456}" "${STUB_BASE-main}" "${STUB_CROSS_REPO-false}" "${STUB_HEAD_BRANCH-feat/stub-head}"
                gh_hint ;;
            title,state,headRefOid,baseRefName)
                case " $all_args " in *" pr view ${STUB_NUM:-77} --repo $nwo "*) ;; *) echo "gh stub: restart 'pr view' for the wrong PR or repo: $all_args" >&2; exit 94 ;; esac
                echo "GH_READ_TIMEOUT=${GH_READ_TIMEOUT:-unset} pr-view-restart" >> "$GH_LOG"
                [ "${STUB_RESTART_FAIL:-0}" = "1" ] && { echo "gh: restart query failed" >&2; exit 1; }
                restart_title="${STUB_RESTART_TITLE-${STUB_PR_TITLE-fix(x): ACME-1 stub title}}"
                restart_reads=$(grep -c ' pr-view-restart$' "$GH_LOG" 2>/dev/null || true)
                restart_files=$(grep -c 'pulls/[0-9]*/files' "$GH_LOG" 2>/dev/null || true)
                if [ -n "${STUB_RESTART_TITLE_AFTER_FILES:-}" ] && [ "${restart_files:-0}" -ge "$STUB_RESTART_TITLE_AFTER_FILES" ]; then restart_title="${STUB_RESTART_TITLE_LATE:-late title}"; fi
                if [ -n "${STUB_LAND_FROM:-}" ] && [ "${STUB_LAND_ON_VIEW:-0}" = "${restart_reads:-0}" ]; then { mkdir -p "$STUB_LAND_TO" && cp -R "$STUB_LAND_FROM"/. "$STUB_LAND_TO"/; } || exit 1; fi
                printf '%s\t%s\t%s\t%s' "${STUB_RESTART_STATE:-OPEN}" "${STUB_RESTART_HEAD:-${STUB_SHA-abc123def456}}" \
                    "${STUB_RESTART_BASE:-${STUB_BASE-main}}" "$restart_title" ;;
            body)
                if [ -n "${STUB_RESTART_BODY+x}" ] && grep -q '^pr checks ' "$GH_LOG" 2>/dev/null; then
                    printf '%s' "$STUB_RESTART_BODY"
                    exit "${STUB_BODY_RC:-0}"
                fi
                # Defaults to a body that records a remainder: a partial (bare) merge of a ticket-tagged PR
                # whose body records none is refused (exit 26), and most cases are bare merges.
                printf '%s' "${STUB_PR_BODY-Remaining: the next slice}"
                exit "${STUB_BODY_RC:-0}" ;;
            autoMergeRequest)
                [ "${STUB_AUTOMERGE_FAIL:-0}" = "1" ] && { echo "gh: auto-merge query failed" >&2; exit 1; }
                printf '{"autoMergeRequest":%s}' "${STUB_AUTOMERGE_JSON:-null}" | jq -r "$jqexpr" ;;
            "mergeStateStatus,reviewDecision")
                [ "${STUB_POLICY_FAIL:-0}" = "1" ] && { echo "gh: policy query failed" >&2; exit 1; }
                printf '%s|%s' "${STUB_MERGE_STATE-CLEAN}" "${STUB_REVIEW_DECISION-}" ;;
            "baseRefName")
                # FIX-1 pre-merge re-query:
                # a fresh baseRefName read right before merging, independent of
                # the consolidated meta query above. Defaults to STUB_BASE so
                # existing tests (no premerge override) see an unchanged base.
                # `-` (not `:-`) so an explicitly-empty STUB_BASE_PREMERGE is
                # preserved, letting a test simulate an empty pre-merge base
                # (fail-closed path) rather than silently defaulting.
                printf '%s' "${STUB_BASE_PREMERGE-${STUB_BASE-main}}" ;;
            baseRefOid)
                [ "${STUB_BASE_OID_FAIL:-0}" = "1" ] && { echo "gh: base query failed" >&2; exit 1; }
                printf '%s' "${STUB_BASE_OID-}" ;;
            "state,headRefOid")
                # merge-on-green's between-rounds re-read, before
                # it watches a DEADLINE-PENDING check-ci again — the PR must
                # still be OPEN at the certified head.
                [ "${STUB_ROUND_FAIL:-0}" = "1" ] && { echo "gh: round query failed" >&2; exit 1; }
                printf '%s %s' "${STUB_ROUND_STATE:-OPEN}" "${STUB_ROUND_HEAD:-${STUB_SHA-abc123def456}}" ;;
            "state,headRefOid,baseRefName")
                # Post-merge re-query — shared by BOTH the failure-recovery
                # path AND the success-path confirmation poll:
                # state PLUS the merged head and base, so either
                # path can tell "this run's sha merged onto the authorized
                # base" apart from both "a different commit merged
                # concurrently" and "the same sha merged onto a different
                # (retargeted) base". The plain "state"-only query this used
                # to be has no caller left
                # in merge-on-green.sh; removed rather than left dead.
                [ "${STUB_POST_STATE_FAIL:-0}" = "1" ] && { echo "gh: state query failed" >&2; exit 1; }
                # STUB_POST_OPEN_TIMES=N: the first N re-queries
                # report OPEN, the rest report STUB_POST_STATE — a merge that
                # was accepted server-side and only reflects a moment later.
                # Routed by call ORDER via the gh argv log (this call is already
                # appended at the top of the stub), same trick as `repo view`.
                if [ "${STUB_POST_OPEN_TIMES:-0}" != "0" ]; then
                    n=$(grep -c 'json state,headRefOid,baseRefName' "$GH_LOG" 2>/dev/null || echo 1)
                    if [ "${n:-1}" -le "${STUB_POST_OPEN_TIMES}" ]; then
                        printf 'OPEN %s %s' "${STUB_POST_HEAD:-${STUB_SHA-abc123def456}}" "${STUB_POST_BASE:-${STUB_BASE-main}}"
                        exit 0
                    fi
                fi
                printf '%s %s %s' "${STUB_POST_STATE:-MERGED}" "${STUB_POST_HEAD:-${STUB_SHA-abc123def456}}" "${STUB_POST_BASE:-${STUB_BASE-main}}" ;;
            commits)
                # The PR's commit messages, read only when main is
                # red, to find a `Fixes-main-red:` declaration. Real jq through
                # the script's own --jq.
                [ "${STUB_COMMITS_FAIL:-0}" = "1" ] && { echo "gh: commits failed" >&2; exit 1; }
                dflt_commits='{"commits":[]}'
                printf '%s' "${STUB_PR_COMMITS_JSON:-$dflt_commits}" | jq -r "$jqexpr" ;;
            comments)
                # After-report pending marker: the wrapper pipes
                # this raw JSON through a REAL jq --arg pass (gh's own --jq
                # has no --arg support), so this must be realistic
                # {"comments":[...]} shape, not a pre-filtered count. A
                # matching comment embeds 'head: <STUB_SHA>' — the wrapper's
                # jq filter requires that exact head-SHA binding.
                # Default: no
                # comments at all (no after-report posted yet).
                if [ "${STUB_AFTER_REPORT_SUMMARIES:-0}" != "0" ]; then
                    printf '{"comments":[{"body":"== Summary ==\\n head: %s\\n PASS: 5\\n FAIL: 0\\n"}]}' \
                        "${STUB_SHA-abc123def456}"
                else
                    printf '{"comments":[]}'
                fi ;;
            number,title,body,mergedAt,headRefName,headRefOid,mergeCommit)
                # The bug-origin snapshot of the merged PR (one object, as `gh pr view` prints it): the body is the
                # body STUB_PR_BODY serves, the merge time is fixed.
                [ "${STUB_SNAPSHOT_FAIL:-0}" = "1" ] && { echo "gh: snapshot failed" >&2; exit 1; }
                # A hung read: the process itself sleeps (exec), so the bound's kill ends it and no child holds the pipe.
                [ "${STUB_SNAPSHOT_HANG:-0}" = "1" ] && exec sleep 40
                jq -n --argjson n "${STUB_NUM:-77}" --arg t "${STUB_PR_TITLE-fix(x): ACME-1 stub title}" \
                    --arg b "${STUB_PR_BODY-Remaining: the next slice}" --arg h "${STUB_SHA-abc123def456}" \
                    '{number: $n, title: $t, body: $b, mergedAt: "2026-11-03T09:00:00Z", headRefName: "feat/stub-head", headRefOid: $h, mergeCommit: {oid: $h}}' ;;
            number,title,body,mergedAt,mergeCommit,headRefOid,isCrossRepository)
                [ "${STUB_SNAPSHOT_FAIL:-0}" = "1" ] && { echo "gh: snapshot failed" >&2; exit 1; }
                [ "${STUB_CF_SNAPSHOT_HANG:-0}" = "1" ] && exec sleep 40
                jq -n --argjson n "${STUB_NUM:-77}" --arg t "${STUB_PR_TITLE-fix(x): ACME-1 stub title}" \
                    --arg b "${STUB_PR_BODY-Remaining: the next slice}" --arg h "${STUB_SHA-abc123def456}" \
                    '{number: $n, title: $t, body: $b, mergedAt: "2026-11-03T09:00:00Z", headRefOid: $h, mergeCommit: {oid: $h}, isCrossRepository: false}' ;;
            *) echo "gh stub: unhandled 'pr view' query: --json '$json'" >&2; exit 90 ;;
        esac
        ;;
    "repo view")
        # isPrivate + defaultBranchRef are queried TOGETHER (the
        # base-branch guard shares the SAME query, no extra round-trip) and
        # keyed off the repo POSITIONAL ($3) — the PR's own repo, not cwd
        # nameWithOwner (no positional) = the CURRENT checkout for
        # the same-repo binding.
        case "$json" in
            isPrivate,defaultBranchRef)
                if [ -z "$jqexpr" ]; then
                    echo "gh stub: 'repo view' isPrivate,defaultBranchRef missing required --jq expression" >&2
                    exit 93
                fi
                # Assert the positional repo arg — a regression
                # back to a cwd-scoped query would otherwise pass silently.
                if [ "$repo_arg" != "$nwo" ]; then
                    echo "gh stub: 'repo view' isPrivate,defaultBranchRef queried '$repo_arg', expected the PR repo '$nwo'" >&2
                    exit 92
                fi
                # This shape is queried TWICE per run — guard 2b (query time)
                # and the FIX-1 pre-merge re-verify (isPrivate is folded
                # into the pre-merge repo view). Route by call ORDER via
                # the gh argv log: 1st occurrence = guard 2b, 2nd = pre-merge.
                # This call is already appended to GH_LOG (top of stub), so the
                # match count is 1 on the first call, 2 on the second.
                n=$(grep -c 'isPrivate,defaultBranchRef' "$GH_LOG" 2>/dev/null || echo 1)
                if [ "${n:-1}" -le 1 ]; then
                    # guard 2b (query time). defaultBranchRef is NULLABLE:
                    # feed synthetic null JSON through the SCRIPT'S
                    # OWN --jq filter (captured above) via real jq, proving the
                    # coalesce fix in merge-on-green.sh rather than a stub string.
                    if [ "${STUB_DEFAULT_BRANCH_NULL:-0}" = "1" ]; then
                        printf '{"isPrivate":%s,"defaultBranchRef":null}' "${STUB_PRIVATE-true}" | jq -r "$jqexpr"
                    else
                        printf '%s|%s' "${STUB_PRIVATE-true}" "${STUB_DEFAULT_BRANCH-main}"
                    fi
                elif [ "${n:-1}" -ge 3 ] && [ "${STUB_REPO_RESTART_FAIL:-0}" = "2" ]; then
                    printf '%s|%s' "${STUB_PRIVATE-true}" "${STUB_DEFAULT_BRANCH-main}"
                    exit 1
                elif [ "${n:-1}" -ge 3 ] && [ "${STUB_REPO_RESTART_FAIL:-0}" = "1" ]; then
                    echo "gh: restart repo query failed" >&2; exit 1
                elif [ "${n:-1}" -ge 3 ] && [ -n "${STUB_PRIVATE_RESTART+x}" ]; then
                    printf '%s|%s' "$STUB_PRIVATE_RESTART" "${STUB_DEFAULT_BRANCH_PREMERGE:-${STUB_DEFAULT_BRANCH-main}}"
                else
                    # FIX-1 pre-merge re-verify (privacy + default branch both
                    # re-read). STUB_PRIVATE_PREMERGE / STUB_DEFAULT_BRANCH_PREMERGE
                    # default to their guard-2b values so tests that don't
                    # override see an unchanged repo.
                    if [ "${STUB_DEFAULT_BRANCH_PREMERGE_NULL:-0}" = "1" ]; then
                        printf '{"isPrivate":%s,"defaultBranchRef":null}' "${STUB_PRIVATE_PREMERGE:-${STUB_PRIVATE-true}}" | jq -r "$jqexpr"
                    else
                        printf '%s|%s' "${STUB_PRIVATE_PREMERGE:-${STUB_PRIVATE-true}}" "${STUB_DEFAULT_BRANCH_PREMERGE:-${STUB_DEFAULT_BRANCH-main}}"
                    fi
                fi ;;
            nameWithOwner)
                # No positional — this is the CURRENT checkout query
                # not the PR's repo. Do NOT add a repo_arg check.
                [ "${STUB_CWD_FAIL:-0}" = "1" ] && { echo "gh: api error" >&2; exit 1; }
                printf '%s' "${STUB_CWD_NWO:-${STUB_NWO:-owner/repo}}" ;;
            *) echo "gh stub: unhandled 'repo view' query: --json '$json'" >&2; exit 90 ;;
        esac
        ;;
    "pr merge")
        if [ "${STUB_MERGE_POLICY_REFUSED_TIMES:-0}" != "0" ]; then
            n=$(grep -c '^pr merge ' "$GH_LOG" 2>/dev/null || echo 1)
            if [ "${n:-1}" -le "${STUB_MERGE_POLICY_REFUSED_TIMES}" ]; then
                echo "Pull request $nwo#77 is not mergeable: the base branch policy prohibits the merge." >&2; exit 1
            fi
        fi
        [ "${STUB_MERGE_POLICY_REFUSED:-0}" = "1" ] && { echo "Pull request $nwo#77 is not mergeable: the base branch policy prohibits the merge." >&2; exit 1; }
        [ "${STUB_MERGE_REQUIRED_CHECK:-0}" = "1" ] && { echo "Pull request $nwo#77 is not mergeable: Required status check \"codeowner-review-gate\" is expected." >&2; exit 1; }
        [ "${STUB_MERGE_BASE_MODIFIED:-0}" = "1" ] && { echo "GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)" >&2; exit 1; }
        [ "${STUB_MERGE_FAIL:-0}" = "1" ] && { echo "merge conflict / head moved" >&2; exit 1; }
        # STUB_MERGE_SNAPSHOT=1: copy the status-events rows as they stand when the merge call runs.
        [ -z "${STUB_MERGE_HOOK:-}" ] || STUB_MERGE_HOOK='' bash "$STUB_MERGE_HOOK" "$(dirname "$0")/.." >/dev/null 2>&1
        if [ -n "${STUB_LOCK_PROBE:-}" ]; then
            ( . "$(dirname "$0")/../scripts/lib/flock.sh"; exec 9>>"$(git rev-parse --path-format=absolute --git-common-dir)/merge-on-green.owner-repo.77.lock"
              if himmel_flock -n 9; then echo free; else echo held; fi ) > "$GH_LOG.lock"
        fi
        [ "${STUB_MERGE_SNAPSHOT:-0}" != "1" ] || cp "$TICKET_STATUS_STATE_DIR/status-events.jsonl" "$GH_LOG.rows-at-merge" 2>/dev/null || : > "$GH_LOG.rows-at-merge"
        # STUB_MERGE_KILL=before|after: SIGKILL the outermost merge-on-green.sh below the suite before the merge lands / right after it did.
        if [ "${STUB_MERGE_KILL:-}" = "before" ] || [ "${STUB_MERGE_KILL:-}" = "after" ]; then
            [ "$STUB_MERGE_KILL" != "after" ] || echo "merged"
            victim=$(bash "$MOG_VICTIM_SH")
            [ -z "$victim" ] || kill -9 "$victim"
            sleep 1
        fi
        echo "merged"
        ;;
    "pr comment")
        [ "${STUB_PR_COMMENT_FAIL:-0}" = "1" ] && { echo "gh: comment failed" >&2; exit 1; }
        exit 0 ;;
    "run list")
        # The red-main gate's read of main's CI runs. The JSON goes
        # through the SCRIPT'S OWN --jq via real jq. Unset STUB_RUN_LIST_JSON
        # serves STUB_RUN_LIST_JSON_DEFAULT, a real green window (exported once,
        # below the fixture builder), so every pre-existing case sees a green main.
        [ "${STUB_RUN_LIST_FAIL:-0}" = "1" ] && { echo "gh: run list failed" >&2; exit 1; }
        [ -z "${STUB_LAND_FROM:-}" ] || [ "${STUB_LAND_ON_CHECKS:-0}" = "1" ] || [ -n "${STUB_LAND_ON_VIEW:-}" ] || { mkdir -p "$STUB_LAND_TO" && cp -R "$STUB_LAND_FROM"/. "$STUB_LAND_TO"/; } || exit 1
        [ -n "$jqexpr" ] || { echo "gh stub: 'run list' missing --jq" >&2; exit 93; }
        # A real `gh run list` without these flags returns every branch's and
        # workflow's runs, so a call that drops one must not see main's window.
        [ "$run_branch" = "${STUB_DEFAULT_BRANCH-main}" ] || { echo "gh stub: 'run list' --branch '$run_branch' is not the default branch" >&2; exit 94; }
        [ "$run_workflow" = "CI" ] || { echo "gh stub: 'run list' --workflow '$run_workflow' is not CI" >&2; exit 95; }
        # --event workflow_dispatch is the post-merge recheck's look at the run it
        # dispatched: STUB_DISPATCH_BEFORE_JSON until a `workflow run` has been
        # logged, STUB_DISPATCH_AFTER_JSON from then on.
        if [ -n "$run_event" ]; then
            [ "$run_event" = workflow_dispatch ] || { echo "gh stub: 'run list' --event '$run_event' is not workflow_dispatch" >&2; exit 97; }
            if grep -q '^workflow run ' "$GH_LOG"; then
                printf '%s' "${STUB_DISPATCH_AFTER_JSON:-[]}" | jq -r "$jqexpr"
            else
                printf '%s' "${STUB_DISPATCH_BEFORE_JSON:-[]}" | jq -r "$jqexpr"
            fi
            exit 0
        fi
        printf '%s' "${STUB_RUN_LIST_JSON-${STUB_RUN_LIST_JSON_DEFAULT:-[]}}" | jq -r "$jqexpr" ;;
    "workflow run")
        # The post-merge recheck of main: `workflow run ci.yml --repo R --ref main`.
        [ "${STUB_WORKFLOW_RUN_FAIL:-0}" = "1" ] && { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
        exit 0 ;;
    "run view")
        [ "${STUB_RUN_VIEW_FAIL:-0}" = "1" ] && { echo "gh: run view failed" >&2; exit 1; }
        # `run view <id> --attempt N --json conclusion --jq ...`: the conclusion
        # of an earlier attempt of a run that is being re-run (a re-run keeps
        # the run id). STUB_RUN_ATTEMPT_CONCLUSION answers it, through the
        # script's own --jq and real jq.
        if [ "$json" = conclusion ]; then
            [ "${STUB_RUN_ATTEMPT_FAIL:-0}" = "1" ] && { echo "gh: run view --attempt failed" >&2; exit 1; }
            [ -n "$jqexpr" ] || { echo "gh stub: 'run view --json conclusion' missing --jq" >&2; exit 93; }
            [ -n "$run_attempt" ] || { echo "gh stub: 'run view --json conclusion' missing --attempt" >&2; exit 96; }
            printf '{"conclusion":"%s"}' "${STUB_RUN_ATTEMPT_CONCLUSION-failure}" | jq -r "$jqexpr"
            exit 0
        fi
        # `run view <id> --json jobs --jq ...`: the run's job list, which the cap-only
        # classifier cross-checks against the jobs the failed log shows. Unset
        # STUB_RUN_JOBS_JSON is a run whose every job passed.
        if [ "$json" = jobs ]; then
            [ "${STUB_RUN_JOBS_FAIL:-0}" = "1" ] && { echo "gh: run view --json jobs failed" >&2; exit 1; }
            [ -n "$jqexpr" ] || { echo "gh stub: 'run view --json jobs' missing --jq" >&2; exit 93; }
            stub_jobs_json="${STUB_RUN_JOBS_JSON:-}"
            [ -n "$stub_jobs_json" ] || stub_jobs_json='{"jobs":[]}'
            printf '%s' "$stub_jobs_json" | jq -r "$jqexpr"
            exit 0
        fi
        cat "${STUB_RUN_LOG_FILE:-/dev/null}" ;;
    "api repos/"*)
        # public_origin_merge_allowed's branch-protection read.
        # Match ONLY the classic protection endpoint; anything else this stub
        # does not recognize fails closed like every other unhandled shape.
        case "$api_path" in
            */branches/*/protection)
                if [ -z "$jqexpr" ]; then
                    echo "gh stub: 'api repos/.../protection' missing required --jq expression" >&2
                    exit 93
                fi
                # Queried TWICE per run when the widened path is reached: guard
                # 2b (query time) and the pre-merge re-check (mirrors
                # the isPrivate/defaultBranchRef routing above). Routed by call
                # ORDER via the gh argv log — this call is already appended at
                # the top of the stub, so the match count is 1 on the first call,
                # 2 on the second.
                n=$(grep -c '/protection' "$GH_LOG" 2>/dev/null || echo 1)
                if [ "${n:-1}" -le 1 ]; then
                    [ "${STUB_PROTECTION_FAIL:-0}" = "1" ] && { echo "gh: protection unreadable" >&2; exit 1; }
                    if [ -n "${STUB_PROTECTION_JSON:-}" ]; then
                        # Real protection JSON through the SCRIPT'S OWN --jq
                        # filter via real jq, same technique STUB_DEFAULT_BRANCH_NULL
                        # uses — proves the script's own `// []` coalesce.
                        printf '%s' "$STUB_PROTECTION_JSON" | jq -r "$jqexpr"
                    else
                        # `-` not `:-`: an explicitly-empty STUB_PROTECTION must
                        # be preserved so a fail-closed empty-body case is reachable.
                        printf '%s' "${STUB_PROTECTION-true|10|0}"
                    fi
                else
                    [ "${STUB_PROTECTION_PREMERGE_FAIL:-0}" = "1" ] && { echo "gh: protection unreadable" >&2; exit 1; }
                    # STUB_PROTECTION_JSON_PREMERGE overrides the JSON replayed
                    # on THIS (second) read only — `-` (not `:-`) so an
                    # explicitly-empty override is preserved, mirroring
                    # STUB_PROTECTION_PREMERGE's own relation to STUB_PROTECTION
                    # just below. Falls back to STUB_PROTECTION_JSON when unset,
                    # so existing single-JSON cases are unaffected.
                    json_val_premerge="${STUB_PROTECTION_JSON_PREMERGE-${STUB_PROTECTION_JSON:-}}"
                    if [ -n "$json_val_premerge" ]; then
                        printf '%s' "$json_val_premerge" | jq -r "$jqexpr"
                    else
                        printf '%s' "${STUB_PROTECTION_PREMERGE-${STUB_PROTECTION-true|10|0}}"
                    fi
                fi ;;
            */rules/branches/*|*/rulesets/*)
                # The ruleset probe: effective rules for the base
                # branch (rules/branches/<b>) then each contributing ruleset
                # (rulesets/<id>). Real JSON through the SCRIPT'S OWN --jq via
                # real jq. Routed first-read / pre-merge-read by the per-endpoint
                # count in the gh argv log (this call is already logged, so the
                # count is 1 on a site's first read). Unset JSON = 404, so every
                # pre-existing case (which never sets these) sees "no ruleset".
                if [ -z "$jqexpr" ]; then
                    echo "gh stub: ruleset read missing required --jq expression" >&2
                    exit 93
                fi
                case "$api_path" in
                    */rules/branches/*) rk=RULES; rpat='/rules/branches/' ;;
                    *) rk=RULESET; rpat='/rulesets/' ;;
                esac
                # STUB_RULESET_JSON_<id> (numeric id) overrides the
                # shared STUB_RULESET_JSON for that one ruleset, so a case can make
                # only ONE contributing ruleset weak. Unset = the shared body.
                json_var="STUB_${rk}_JSON"
                rid="${api_path##*/}"
                case "$rk|$rid" in
                    RULESET\|*[!0-9]*|RULESET\|) ;;
                    RULESET\|*) id_var="STUB_RULESET_JSON_$rid"; [ -n "${!id_var+x}" ] && json_var="$id_var" ;;
                esac
                n=$(grep -c "$rpat" "$GH_LOG" 2>/dev/null || echo 1)
                if [ "${n:-1}" -le 1 ]; then
                    fail_var="STUB_${rk}_FAIL"
                    [ "${!fail_var:-0}" = "1" ] && { echo "gh: $rk unreadable" >&2; exit 1; }
                    json_val="${!json_var:-}"
                else
                    fail_var="STUB_${rk}_PREMERGE_FAIL"; pm_var="STUB_${rk}_JSON_PREMERGE"
                    [ "${!fail_var:-0}" = "1" ] && { echo "gh: $rk unreadable" >&2; exit 1; }
                    json_val="${!pm_var-${!json_var:-}}"
                fi
                [ -n "$json_val" ] || { echo "gh: HTTP 404 (no ruleset)" >&2; exit 1; }
                printf '%s' "$json_val" | jq -r "$jqexpr"
                ;;
            */contents/scripts/ci/ci-trust-paths.txt\?ref=*)
                # The trust-path list, read from the DEFAULT
                # branch. Defaults to the real list (copied into the fixture as
                # trust-paths.base), so every case runs against what ships.
                [ "${STUB_TRUST_LIST_404:-0}" = "1" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
                [ "${STUB_TRUST_LIST_FAIL:-0}" = "1" ] && { echo "gh: HTTP 502" >&2; exit 1; }
                if [ -n "${STUB_TRUST_LIST+x}" ]; then
                    printf '%s' "$STUB_TRUST_LIST"
                else
                    cat "$(dirname "$0")/../trust-paths.base"
                fi ;;
            */pulls/[0-9]*/files)
                # The PR's changed files. Real JSON through the
                # SCRIPT'S OWN --jq via real jq. Default: one non-trust file.
                [ -n "$jqexpr" ] || { echo "gh stub: pulls/N/files missing --jq" >&2; exit 93; }
                [ "${STUB_PR_FILES_FAIL:-0}" = "1" ] && { echo "gh: HTTP 502" >&2; exit 1; }
                printf '%s' "${STUB_PR_FILES_JSON:-$def_files}" | jq -r "$jqexpr" ;;
            */pulls/[0-9]*)
                # Head sha + changed_files, read before AND after
                # the file listing (routed by call order, as for protection).
                [ -n "$jqexpr" ] || { echo "gh stub: pulls/N missing --jq" >&2; exit 93; }
                [ "${STUB_PR_HEAD_FAIL:-0}" = "1" ] && { echo "gh: HTTP 502" >&2; exit 1; }
                n=$(grep -cE 'pulls/[0-9]+( |$)' "$GH_LOG" 2>/dev/null || echo 1)
                ph="${STUB_PR_HEAD:-${STUB_SHA-abc123def456}}"
                [ "${n:-1}" -gt 1 ] && ph="${STUB_PR_HEAD_SECOND:-$ph}"
                cf="${STUB_PR_CHANGED_FILES:-$(printf '%s' "${STUB_PR_FILES_JSON:-$def_files}" | jq length)}"
                printf '{"head":{"sha":"%s"},"changed_files":%s}' "$ph" "$cf" | jq -r "$jqexpr" ;;
            repos/old-owner/old-name)
                [ -n "${STUB_REPO_FULL:-}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
                printf '%s' "$STUB_REPO_FULL" ;;
            */contents/.claude/settings.json\?ref=*)
                # The repo's settings, read when its trust list is missing:
                # none here, so the repo has not adopted himmel.
                echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
            *) echo "gh stub: unhandled 'api' path: $api_path" >&2; exit 90 ;;
        esac
        ;;
    "pr checks")
        case " $all_args " in *" --required "*) ;; *) echo "gh stub: 'pr checks' without --required" >&2; exit 93 ;; esac
        if [ "$json" != "name,bucket,completedAt" ] || [ -z "$jqexpr" ]; then
            echo "gh stub: 'pr checks' needs --json name,bucket,completedAt and --jq (got '$json')" >&2; exit 93
        fi
        case " $all_args " in *" --repo "*" --repo "*) echo "gh stub: 'pr checks' with a repeated --repo: $all_args" >&2; exit 94 ;; esac
        case " $all_args " in *" pr checks ${STUB_NUM:-77} --repo $nwo "*) ;; *) echo "gh stub: 'pr checks' for the wrong PR or repo: $all_args" >&2; exit 94 ;; esac
        echo "GH_READ_TIMEOUT=${GH_READ_TIMEOUT:-unset} pr-checks" >> "$GH_LOG"
        [ -z "${STUB_LAND_FROM:-}" ] || [ "${STUB_LAND_ON_CHECKS:-0}" != "1" ] || { mkdir -p "$STUB_LAND_TO" && cp -R "$STUB_LAND_FROM"/. "$STUB_LAND_TO"/; } || exit 1
        if [ -n "${STUB_ON_CHECKS_CMD:-}" ] && [ ! -e "$(dirname "$0")/on-checks.ran" ]; then
            : > "$(dirname "$0")/on-checks.ran"
            bash "$STUB_ON_CHECKS_CMD" "$(dirname "$0")/.." >/dev/null 2>&1 || exit 1
        fi
        n=$(grep -c '^pr checks ' "$GH_LOG" 2>/dev/null || echo 1)
        if [ -n "${STUB_REQ_CHECKS_FAIL_AFTER:-}" ] && [ "${n:-1}" -gt "$STUB_REQ_CHECKS_FAIL_AFTER" ]; then
            echo "gh: checks query failed" >&2; exit 1
        fi
        [ "${STUB_REQ_CHECKS_MALFORMED:-0}" != "1" ] || { printf 'pass\tcodeowner-review-gate\n'; exit 0; }
        now_iso=$(jq -nr 'now | todate')
        zero_iso="0001-01-01T00:00:00Z"
        if [ "${STUB_REQ_CHECKS_MIXED:-0}" = "1" ]; then
            checks=$(jq -nc --arg z "$zero_iso" --arg t "$now_iso" '[{name:"codeowner-review-gate",bucket:"pending",completedAt:$z},{name:"pr-title-lint",bucket:"fail",completedAt:$t}]')
        elif [ "${STUB_REQ_CHECKS_PENDING_TIMES:-0}" != "0" ] && [ "${n:-1}" -le "${STUB_REQ_CHECKS_PENDING_TIMES}" ]; then
            checks=$(jq -nc --arg z "$zero_iso" '[{name:"codeowner-review-gate",bucket:"pending",completedAt:$z}]')
        elif [ "${STUB_REQ_CHECKS_RED:-0}" = "1" ]; then
            checks=$(jq -nc --arg t "$now_iso" '[{name:"codeowner-review-gate",bucket:"fail",completedAt:$t}]')
        elif [ "${STUB_REQ_CHECKS_ZERO_TIME:-0}" = "1" ]; then
            checks=$(jq -nc --arg z "${STUB_REQ_CHECKS_ZERO_VALUE:-$zero_iso}" '[{name:"codeowner-review-gate",bucket:"pass",completedAt:$z}]')
        elif [ -n "${STUB_REQ_CHECKS_BEFORE_GATE:-}" ]; then
            gate_at=$(cat "$(dirname "$0")/../scripts/check-ci.at" 2>/dev/null || date -u +%s)
            before_iso=$(jq -nr --argjson t "$((gate_at - STUB_REQ_CHECKS_BEFORE_GATE))" '$t | todate')
            checks=$(jq -nc --arg t "$before_iso" '[{name:"codeowner-review-gate",bucket:"pass",completedAt:$t}]')
        elif [ "${STUB_REQ_CHECKS_NEW:-0}" = "1" ] || [ "${STUB_REQ_CHECKS_PENDING_TIMES:-0}" != "0" ]; then
            checks=$(jq -nc --arg t "$now_iso" '[{name:"codeowner-review-gate",bucket:"skipping",completedAt:$t}]')
        else
            checks='[{"name":"codeowner-review-gate","bucket":"pass","completedAt":"2026-01-01T00:00:00Z"}]'
        fi
        printf '%s' "$checks" | jq -r "$jqexpr" ;;
    *) echo "gh stub: unsupported command: $*" >&2; exit 90 ;;
esac
exit 0
STUB
    chmod +x "$tmp/bin/gh"

    if [ "${STUB_JIRA_BUILD:-0}" = "1" ]; then
        git init -q "$tmp" >/dev/null 2>&1
        mkdir -p "$tmp/scripts/jira/dist"
        : > "$tmp/scripts/jira/dist/index.js"
        printf '{"ACME":{"targetStatus":"Done"}}\n' > "$tmp/scripts/jira/reconcile-config.json"
        local real_node; real_node=$(command -v node)
        cat > "$tmp/bin/node" <<STUBNODE
#!/usr/bin/env bash
if [ "\$1" = "-e" ]; then
    exec "$real_node" "\$@"
fi
case "\$1" in
    */dist/index.js)
        echo "\$*" >> "\$JIRA_LOG"
        # The name each edit carries into the Fix Version journal.
        if [ "\$2" = "edit" ]; then echo "edit-writer: \${HIMMEL_VERSION_WRITER:-unset}" >> "\$JIRA_LOG"; fi
        if [ "\$2" = "comment" ] && [ "\$4" = "--comment-file" ] && [ -f "\$5" ]; then
            sed 's/^/comment-body: /' "\$5" >> "\$JIRA_LOG"
        fi
        # STUB_JIRA_KILL_RUN=1: the run is killed in the Jira step (SIGKILL to the outermost merge-on-green.sh process below the suite).
        if [ "\$2" = "get" ] && [ "\${STUB_JIRA_KILL_RUN:-0}" = "1" ]; then
            victim=\$(bash "\$MOG_VICTIM_SH")
            [ -z "\$victim" ] || kill -9 "\$victim"
            sleep 1
        fi
        # STUB_JIRA_TRANSITION_STAMPS=<v>: the transition stamps <v>, and every later get reads it back.
        if [ "\$2" = "get" ] && [ -n "\${STUB_JIRA_TRANSITION_STAMPS:-}" ] && [ -e "\$JIRA_LOG.stamped" ]; then
            printf '{"fields":{"issuetype":{"name":"Task"},"status":{"name":"Done"},"fixVersions":[{"name":"%s"}]}}\n' "\$STUB_JIRA_TRANSITION_STAMPS"
            exit 0
        fi
        if [ "\$2" = "transition" ] && [ -n "\${STUB_JIRA_TRANSITION_STAMPS:-}" ]; then
            : > "\$JIRA_LOG.stamped"
            echo "\$3 fixVersion +\$STUB_JIRA_TRANSITION_STAMPS (earliest unreleased; --no-version opts out)"
            exit 0
        fi
        if [ "\$2" = "get" ] && [ "\${STUB_JIRA_NO_FIXVERSIONS:-0}" = "1" ]; then
            printf '{"fields":{"issuetype":{"name":"%s"},"status":{"name":"%s"}}}\n' "\${STUB_JIRA_ISSUE_TYPE:-Task}" "\${STUB_JIRA_STATUS-In Review}"
            exit 0
        fi
        if [ "\$2" = "get" ]; then
            printf '{"fields":{"issuetype":{"name":"%s"},"status":{"name":"%s"},"fixVersions":[%s]}}\n' "\${STUB_JIRA_ISSUE_TYPE:-Task}" "\${STUB_JIRA_STATUS-In Review}" "\${STUB_JIRA_FIXVERSIONS:-}"
            exit 0
        fi
        if [ "\$2" = "versions" ]; then
            printf '%b' "\${STUB_JIRA_VERSIONS:-v1.1.2\\ttrue\\t2026-10-11\\nv1.1.4\\tfalse\\t\\nv1.1.3\\tfalse\\t2026-10-22\\n}"
            exit 0
        fi
        if [ "\${STUB_JIRA_TRANSITION_FAIL:-0}" = "1" ] && [ "\$2" = "transition" ]; then
            echo "jira transition failed" >&2
            exit 1
        fi
        if [ "\${STUB_JIRA_TRANSITION_RC3:-0}" = "1" ] && [ "\$2" = "transition" ]; then
            echo "FAIL $KP-374 closed with no fixVersion: deferred out of frozen v1.1.3" >&2
            exit 3
        fi
        if [ "\$2" = "release" ] && [ "\$3" = "bucket-check" ]; then
            [ -z "\${STUB_BUCKET_SLEEP:-}" ] || sleep "\$STUB_BUCKET_SLEEP"
            [ -z "\${STUB_BUCKET_VERDICT:-}" ] || printf '%s\n' "\$STUB_BUCKET_VERDICT"
            [ -z "\${STUB_BUCKET_SLEEP_AFTER:-}" ] || sleep "\$STUB_BUCKET_SLEEP_AFTER"
            exit "\${STUB_BUCKET_RC:-0}"
        fi
        if [ "\$2" = "release" ] && [ "\$3" = "for-project" ]; then
            [ "\${STUB_JIRA_FOR_PROJECT_FAIL:-0}" = "1" ] && { echo "release for-project: cannot be read" >&2; exit 1; }
            fp_default='[{"release":"v1.1.3","current":"v1.1.3","versions":["v1.1.3","v1.1.4"]}]'
            printf '%s\n' "\${STUB_JIRA_FOR_PROJECT:-\$fp_default}"
            exit 0
        fi
        if [ "\$2" = "release" ] && [ "\$3" = "request" ]; then
            [ "\${STUB_JIRA_REQUEST_FAIL:-0}" = "1" ] && { echo "release request: refused" >&2; exit 1; }
            req_verb="" req_key="" req_why=""
            while [ \$# -gt 0 ]; do
                case "\$1" in
                    --verb|--key|--why)
                        case "\${2:-}" in ""|--*) echo "release request: \$1 needs a value" >&2; exit 1 ;; esac ;;
                esac
                case "\$1" in
                    --verb) req_verb="\$2" ;;
                    --key) req_key="\$2" ;;
                    --why) req_why="\$2" ;;
                esac
                shift
            done
            [ -n "\$req_verb" ] && [ -n "\$req_key" ] && [ -n "\$req_why" ] || { echo "release request: --verb, --key and --why are required" >&2; exit 1; }
            echo "REQ Q-v1.1.3-0099"
            exit 0
        fi
        if [ "\${STUB_JIRA_FIX_FAIL:-0}" = "1" ] && [ "\$4" = "--fix-version" ]; then
            echo "jira fix-version failed" >&2
            exit 1
        fi
        if [ "\${STUB_JIRA_ADD_FIX_FAIL:-0}" = "1" ] && [ "\$4" = "--add-fix-version" ]; then
            echo "jira add-fix-version failed" >&2
            exit 1
        fi
        if [ "\${STUB_JIRA_ADD_FIX_FAIL_ONCE:-0}" = "1" ] && [ "\$4" = "--add-fix-version" ] && [ ! -e "\$JIRA_LOG.addfailed" ]; then
            : > "\$JIRA_LOG.addfailed"
            echo "jira add-fix-version failed once" >&2
            exit 1
        fi
        if [ "\${STUB_JIRA_COMMENT_FAIL:-0}" = "1" ] && [ "\$2" = "comment" ]; then
            echo "jira comment failed" >&2
            exit 1
        fi
        exit 0
        ;;
    *)
        exec "$real_node" "\$@"
        ;;
esac
STUBNODE
        chmod +x "$tmp/bin/node"
    fi
}

run_mog() {
    local expected="$1" name="$2"; shift 2
    [ "${1:-}" = "--" ] && shift
    local tmp; tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-run.XXXXXX")
    if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
        fail "$name — mktemp -d produced no run sandbox; refusing to build fixture paths on an empty root"
        return
    fi
    local ghlog="$tmp/gh.log"; : > "$ghlog"
    local audit="$tmp/audit.log"
    [ "${STUB_AUDIT_UNWRITABLE:-0}" = "1" ] && audit="$tmp/nodir/audit.log"
    local clearlog="$tmp/clear.log"; : > "$clearlog"
    local jiralog="$tmp/jira.log"; : > "$jiralog"

    mog_build_fixture "$tmp" || { LAST_TMP="$tmp"; fail "$name (setup: fixture copy)"; return; }
    [ "${MOG_NO_RECORDER:-0}" != "1" ] || rm -f "$tmp/scripts/cr/cr-thread-recorder.sh"
    if [ -n "${MOG_POISON:-}" ]; then
        if ! printf '#!/usr/bin/env bash\n: > "%s/poison.ran"\nexit 42\n' "$tmp" > "$tmp/scripts/$MOG_POISON" \
            || ! chmod +x "$tmp/scripts/$MOG_POISON"; then
            LAST_TMP="$tmp"; fail "$name (setup: could not plant the MOG_POISON mutant $MOG_POISON)"; return
        fi
    fi

    # origin (https://github.com/owner/repo.git, the stub's own nwo) is rewritten
    if [ "${MOG_ANCHOR_GIT:-0}" = "1" ]; then
        local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
        { $g init -q "$tmp" && $g -C "$tmp" add -A && $g -C "$tmp" commit -qm fixture \
            && $g clone -q --bare "$tmp" "$tmp/origin.git" \
            && $g -C "$tmp" config url."$tmp/origin.git".insteadOf "${MOG_ANCHOR_URL:-https://github.com/owner/repo.git}" \
            && $g -C "$tmp" remote add origin "${MOG_ANCHOR_URL:-https://github.com/owner/repo.git}"; } >/dev/null 2>&1 \
            || { LAST_TMP="$tmp"; fail "$name (setup: MOG_ANCHOR_GIT)"; return; }
        if [ "${MOG_ANCHOR_BEHIND:-0}" = "1" ]; then
            { $g -C "$tmp" commit -q --allow-empty -m ahead && $g -C "$tmp" push -q origin HEAD \
                && $g -C "$tmp" reset -q --hard HEAD~1; } >/dev/null 2>&1 \
                || { LAST_TMP="$tmp"; fail "$name (setup: MOG_ANCHOR_BEHIND)"; return; }
            if [ "${MOG_ANCHOR_DIVERGED:-0}" = "1" ]; then
                $g -C "$tmp" commit -q --allow-empty -m local >/dev/null 2>&1 \
                    || { LAST_TMP="$tmp"; fail "$name (setup: MOG_ANCHOR_DIVERGED)"; return; }
            fi
        fi
    fi

    MOG_SETUP_SHA=""
    if [ -n "${MOG_ANCHOR_SETUP:-}" ]; then
        "$MOG_ANCHOR_SETUP" "$tmp" >/dev/null 2>"$tmp/setup.err" \
            || { LAST_TMP="$tmp"; fail "$name (setup: $MOG_ANCHOR_SETUP: $(head -c 400 "$tmp/setup.err"))"; return; }
    fi

    local err rc
    local himmel_repo_dir="${MOG_HIMMEL_REPO:-$tmp}"
    if [ -n "${MOG_ANCHOR_READER:-}" ]; then
        himmel_repo_dir="$tmp/anchor"
        mkdir -p "$himmel_repo_dir"
        mog_build_fixture "$himmel_repo_dir" || { LAST_TMP="$tmp"; fail "$name (setup: anchor fixture copy)"; return; }
        if [ "$MOG_ANCHOR_READER" = ABSENT ]; then rm -f "$himmel_repo_dir/scripts/lib/pr_remainder.py"; else cp "$MOG_ANCHOR_READER" "$himmel_repo_dir/scripts/lib/pr_remainder.py" || { LAST_TMP="$tmp"; fail "$name (setup: anchor reader copy)"; return; }; fi
    fi
    [ "${MOG_NO_HIMMEL_REPO:-0}" = "1" ] && himmel_repo_dir=""
    # shellcheck disable=SC2086,SC2016 # the unset flag pair splits into two words, or none; the bash -c body expands in the child
    GH_LOG="$ghlog" CLEAR_LOG="$clearlog" MERGE_ON_GREEN_LOG="$audit" JIRA_LOG="$jiralog" PATH="$tmp/bin:${MOG_PATH_BASE:-$PATH}" \
          MERGE_ON_GREEN_SLEEP_CMD="${MOG_SLEEP_CMD:-:}" \
          MERGE_BLOCK_ALERT_DIR="$tmp/alerts" MERGE_BLOCK_ALERT_CMD="$tmp/bin/alert-sender" \
          TELEGRAM_ACCESS_PATH="$tmp/access.json" STUB_ALERT_FAIL="${STUB_ALERT_FAIL:-}" \
          CR_APP="${MOG_CR_APP:-}" TICKET_STATUS_STATE_DIR="${MOG_TS_DIR:-$tmp/ts}" \
          HIMMEL_REPO="$himmel_repo_dir" JIRA_CMD="$MOG_HOLD_JIRA" \
          ${MOG_WRAP-} env ${MOG_UNSET_HIMMEL_REPO:+-u HIMMEL_REPO} ${MOG_SETUP_SHA:+STUB_SHA=$MOG_SETUP_SHA} \
          bash -c 'cd "$1" || exit 1; shift; exec bash "$@"' _ "${MOG_CWD:-$tmp}" \
          "$tmp/scripts/handover/merge-on-green.sh" "$@" >"${MOG_STDOUT:-/dev/null}" 2>"$tmp/err"
    rc=$?
    err=$(cat "$tmp/err" 2>/dev/null)

    # shellcheck disable=SC2034  # LAST_ALERT_LOG is read by the second part's alert rows
    LAST_ALERT_LOG="$tmp/alerts.log"; LAST_GH_LOG="$ghlog"; LAST_AUDIT="$audit"; LAST_CLEAR_LOG="$clearlog"; LAST_ERR="$err"; LAST_JIRA_LOG="$jiralog"; LAST_TMP="$tmp"
    if [ "$rc" -eq "$expected" ]; then
        pass
    else
        fail "$name — expected exit $expected, got $rc (err: ${err:-<none>})"
    fi
}

assert_gh_has() {
    if grep -qF -- "$2" "$LAST_GH_LOG"; then pass; else fail "$1 (gh log lacks '$2')"; fi
}
assert_gh_lacks() {
    if grep -qF -- "$2" "$LAST_GH_LOG"; then fail "$1 (gh log unexpectedly has '$2')"; else pass; fi
}
assert_audit_has() {
    if grep -qF -- "$2" "$LAST_AUDIT" 2>/dev/null; then pass; else fail "$1 (audit log lacks '$2')"; fi
}
assert_audit_lacks() {
    if grep -qF -- "$2" "$LAST_AUDIT" 2>/dev/null; then fail "$1 (audit log unexpectedly has '$2')"; else pass; fi
}
assert_jira_log_has() {
    if grep -qF -- "$2" "$LAST_JIRA_LOG" 2>/dev/null; then pass; else fail "$1 (jira log: $(cat "$LAST_JIRA_LOG" 2>/dev/null))"; fi
}
assert_jira_log_lacks() {
    if grep -qF -- "$2" "$LAST_JIRA_LOG" 2>/dev/null; then fail "$1 (jira log unexpectedly has '$2')"; else pass; fi
}
assert_err_has() {
    if grepq "$LAST_ERR" -F -- "$2"; then pass; else fail "$1 (stderr lacks '$2')"; fi
}
assert_funnel_has() {
    if grep -qF -- "$2" "$LAST_TMP/funnel.log" 2>/dev/null; then pass; else fail "$1 (funnel log: $(cat "$LAST_TMP/funnel.log" 2>/dev/null))"; fi
}
assert_recorder_has() {
    if grep -qF -- "$2" "$LAST_TMP/recorder.log" 2>/dev/null; then pass; else fail "$1 (recorder log: $(cat "$LAST_TMP/recorder.log" 2>/dev/null))"; fi
}
assert_recorder_not_called() {
    if [ -s "$LAST_TMP/recorder.log" ]; then fail "$1 (recorder was called: $(cat "$LAST_TMP/recorder.log"))"; else pass; fi
}
assert_funnel_not_called() {
    if [ -s "$LAST_TMP/funnel.log" ]; then fail "$1 (funnel was called: $(cat "$LAST_TMP/funnel.log"))"; else pass; fi
}
assert_status_row() {
    if jq -e -s "map(select($2)) | length > 0" "${MOG_TS_DIR:-$LAST_TMP/ts}/status-events.jsonl" >/dev/null 2>&1; then pass
    else fail "$1 (status rows: $(cat "${MOG_TS_DIR:-$LAST_TMP/ts}/status-events.jsonl" 2>/dev/null))"; fi
}
assert_err_lacks() {
    if grepq "$LAST_ERR" -F -- "$2"; then fail "$1 (stderr unexpectedly has '$2')"; else pass; fi
}
assert_clear_has() {
    if grep -qF -- "$2" "$LAST_CLEAR_LOG" 2>/dev/null; then pass; else fail "$1 (clear-cr-marker log lacks '$2'; got: $(cat "$LAST_CLEAR_LOG" 2>/dev/null))"; fi
}
assert_clear_not_invoked() {
    if [ -s "$LAST_CLEAR_LOG" ]; then fail "$1 (clear-cr-marker was invoked: $(cat "$LAST_CLEAR_LOG"))"; else pass; fi
}
merge_line() { grep -E '^pr merge( |$)' "$LAST_GH_LOG" 2>/dev/null; }
assert_merge_has() {
    if merge_line | grep -qF -- "$2"; then pass
    else fail "$1 (pr merge invocation lacks '$2'; got: $(merge_line 2>/dev/null || echo '<no pr merge call>'))"; fi
}
assert_merge_lacks() {
    if merge_line | grep -qF -- "$2"; then fail "$1 (pr merge invocation unexpectedly has '$2'; got: $(merge_line))"
    else pass; fi
}
STATE_REQUERY_REGEX='^pr view [0-9]+ --repo [^ ]+ --json state(,headRefOid,baseRefName)?( |$)'
state_requery_matches() { grep -Eq "$STATE_REQUERY_REGEX" "$1"; }
assert_state_requery() {
    if state_requery_matches "$LAST_GH_LOG"; then pass
    else fail "$1 (no PINNED post-merge 'pr view <num> --repo <nwo> --json state[,headRefOid,baseRefName]' re-query found)"; fi
}
assert_pinned_pr_view() {
    if grep -qF -- "pr view 77 --repo acme/private-repo --json $2" "$LAST_GH_LOG"; then pass
    else fail "$1 (no pinned 'pr view 77 --repo acme/private-repo --json $2' call found)"; fi
}

mk_prune_fixture() {
    local root branch="feat/mog-prune" repo wt
    root=$(mktemp -d "${TMPDIR:-/tmp}/mog-prune.XXXXXX") || { echo "FAIL: mk_prune_fixture: mktemp -d produced no run sandbox" >&2; return 1; }
    root=$(cd "$root" && pwd -P) || return 1
    repo="$root/repo"
    git init -q --initial-branch=main "$repo" 2>/dev/null || {
        git init -q "$repo"; git -C "$repo" symbolic-ref HEAD refs/heads/main || true
    }
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name t
    printf 'base\n' > "$repo/README"
    git -C "$repo" add README
    git -C "$repo" commit -q -m base
    git -C "$repo" branch -m main 2>/dev/null || true
    wt="$root/wt"
    git -C "$repo" worktree add -q "$wt" -b "$branch" >/dev/null 2>&1
    printf '%s\n' "$branch" > "$wt/work.txt"
    git -C "$wt" add work.txt
    git -C "$wt" commit -q -m work
    printf '%s %s %s\n' "$repo" "$wt" "$(git -C "$repo" rev-parse "$branch")"
}
mk_marker() {
    mkdir -p "$1/.git/cr-pending/$(dirname "$2")"
    printf '2026-08-20T00:00:00Z | deadbeef | full | origin | refs/heads/%s | https://example.invalid/r.git | cafebabe\n' \
        "$2" > "$1/.git/cr-pending/$2"
}
# shellcheck disable=SC2317,SC2329  # _as_claude is invoked indirectly, through MOG_WRAP
_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }
MOG_AGY_DIR="$MOG_SUITE_TMP/agy-chain"; mkdir -p "$MOG_AGY_DIR"
stand_in_program "$(command -v bash)" "$MOG_AGY_DIR/agy"
# shellcheck disable=SC2317,SC2329  # _as_agy is invoked indirectly, through MOG_WRAP
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
_as_agy() { "$MOG_AGY_DIR/agy" -c '"$@"; rc=$?; exit $rc' agy "$@"; }
# shellcheck disable=SC2317,SC2329  # the setup hooks are invoked indirectly, through MOG_ANCHOR_SETUP
mog_nogate_setup() { rm -f "$1/scripts/lib/go-gate.sh"; }
# shellcheck disable=SC2317,SC2329
mog_stale_export() { agy_lane_role() { printf none; }; export -f agy_lane_role; }
# shellcheck disable=SC2317,SC2329
mog_judge_setup() {
    local scope qid name vf
    scope="u/$(basename "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    qid=$(basename "$(dirname "$MOG_JUDGE_RECORD")") name=$(basename "$MOG_JUDGE_RECORD" .md)
    vf="$HANDOVER_DIR/$scope/verdicts/$qid/$name.md"
    mkdir -p "$(dirname "$vf")" && sed '$d' "$MOG_JUDGE_RECORD" > "$vf" || return 1
    printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$scope" "$qid" "$name" < "$vf")" >> "$vf"
}
go_write() {
    local root="$1" head
    shift
    for head in "$@"; do :; done
    (cd "$GO_READY_REPO" && HIMMEL_REPO="$GO_READY_REPO" READY_STUB_HEAD="$head" READY_STUB_NWO=owner/repo HANDOVER_DIR="$root" \
        PATH="$GO_READY_REPO/.bin:$GO_WRITER_BIN:$PATH" bash "$GO_WRITER" --contract yes "$@" >/dev/null 2>&1)
}
no_merge_call() {
    if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 0 ]; then pass; else fail "$1 (expected zero merge calls)"; fi
}
mog_go_fixture() {
    GO_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-go.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
    GO_ROOT=$(cd "$GO_ROOT" && pwd)
    export USER_SLUG=u
    GO_WRITER="$SCRIPT_DIR/chief-kit/go.sh"
    GO_WRITER_BIN=$(mktemp -d "${TMPDIR:-/tmp}/mog-go-bin.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
    cat > "$GO_WRITER_BIN/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view") printf 'owner/repo' ;;
    *) exit 91 ;;
esac
STUB
    chmod +x "$GO_WRITER_BIN/gh"
    # shellcheck source=chief-kit/testlib-ready-pass.sh
    . "$SCRIPT_DIR/chief-kit/testlib-ready-pass.sh"
    GO_READY_REPO=$(mktemp -d "${TMPDIR:-/tmp}/mog-go-repo.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
    git -C "$GO_READY_REPO" init -q
    for _mog_c in x z; do git -C "$GO_READY_REPO" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m "$_mog_c" || { echo "FAIL: ready repo history" >&2; exit 1; }; done
    GO_SHA=$(ready_pass_repo "$GO_READY_REPO") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
    GO_OLD=$(ready_pass_repo "$GO_READY_REPO" old) || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
    ready_pass_bin "$GO_READY_REPO/.bin"
    export READY_STUB_PRED_KEYLESS=1
    ready_pass_ledger "$GO_READY_REPO" "$GO_SHA" "$GO_OLD"
    if [ "$(PATH="$GO_READY_REPO/.bin:$PATH" READY_STUB_HEAD="$GO_SHA" ready_pass_owner_review)" = "$READY_PASS_OWNER_LINE" ]; then pass; else fail "ready-check's owner-review line over the ready-pass fixture"; fi
}

[ -z "${MOG_LIB_ONLY:-}" ] || return 0

echo "== merge-on-green.sh tests =="

if [ "${HIMMEL_1495_SELF:-0}" = "1" ]; then
    _probe_fail_before=$FAIL
    STUB_NO_PR=1 run_mog 10 "armed-env scrubbed: no-opt-in still refuses"
    [ "$FAIL" = "$_probe_fail_before" ] && exit 0 || exit 1
fi

if [ "${HIMMEL_6079_SELF:-0}" = "1" ]; then
    export ARMAUTOMERGE=1
    _probe_fail_before=$FAIL
    STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        run_mog 0 "chief-doc probe: bare merge"
    if [ -n "${HIMMEL_CONSOLE_DOC:-}" ]; then
        echo "chief-doc-partial=$(grep -c "PARTIAL $KP-374" "$HIMMEL_CONSOLE_DOC")"
    else
        echo "chief-doc-partial=unset"
    fi
    [ "$FAIL" = "$_probe_fail_before" ] && exit 0 || exit 1
fi

unset ARMAUTOMERGE
run_mog 10 "no ARMAUTOMERGE → exit 10"
export ARMAUTOMERGE=1

STUB_STATE="" run_mog 0 "empty PR state → exit 0 nothing-to-merge"

STUB_STATE_FAIL=1 run_mog 13 "gh pr view auth/network failure → exit 13 (not no-op)"

STUB_NO_PR=1 run_mog 0 "gh 'no pull requests found' → exit 0 nothing-to-merge"
assert_gh_lacks "no-PR: no merge attempted" "pr merge"

STUB_NO_PR=1 run_mog 27 "8918-a: --go and no PR resolved → exit 27" -- --go /nonexistent/go/77.abc123def456
assert_err_has "8918-a: stderr says nothing merged" "nothing merged"
assert_gh_lacks "8918-a: no merge attempted" "pr merge"
STUB_NO_PR=1 run_mog 0 "8918-a2: no --go and no PR resolved → exit 0"
STUB_STATE=CLOSED run_mog 27 "8918-a3: --go and a closed PR → exit 27" -- 77 --go /nonexistent/go/77.abc123def456
assert_err_has "8918-a3: stderr says nothing merged" "nothing merged"
STUB_STATE="" run_mog 27 "8918-a3b: --go and an empty PR state → exit 27" -- --go /nonexistent/go/77.abc123def456
STUB_NO_PR=1 run_mog 0 "8918-a5: --go --dry-run and no PR resolved → exit 0" -- --go /nonexistent/go/77.abc123def456 --dry-run
STUB_STATE=MERGED run_mog 0 "8918-a6: --go and the PR already MERGED at the GO head → exit 0" -- --go /nonexistent/go/77.abc123def456
assert_err_has "8918-a6: stderr says already merged" "already merged"
STUB_STATE=MERGED run_mog 27 "8918-a6b: --go and the PR MERGED at another head → exit 27" -- --go /nonexistent/go/77.deadbeef

STUB_PRIVATE=false run_mog 12 "public repo → exit 12"
assert_gh_lacks "public repo: no merge attempted" "pr merge"
assert_err_has "adapter hint: not-private refusal says stop at READY, chief merges with merge-fork-pr.sh" "a worker stops at READY and the chief merges with merge-fork-pr.sh."

if [ "${1:-}" = "--fixture-cleanup-only" ]; then
    echo "merge-on-green (fixture-cleanup-only): $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]
    exit
fi

rc3_ghlog="$LAST_GH_LOG"
if ! grep -q '^pr view' "$rc3_ghlog"; then
    fail "RC-3 setup: case 4's gh log has no 'pr view' line at all — cannot derive the fixture from it"
elif state_requery_matches "$rc3_ghlog"; then
    fail "RC-3 setup: case 4's gh log already matches the shipped anchored regex — it is not the initial-metadata-only fixture this case needs"
else
    rc3_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-2544-rc3-mutant.XXXXXX")
    if [ -z "$rc3_mutant" ] || [ ! -f "$rc3_mutant" ]; then
        fail "RC-3 setup: mktemp produced no mutant-script file — refusing to build the fixture on an empty root"
    else
        cat > "$rc3_mutant" <<'EOF'
#!/usr/bin/env bash
grep -q -- 'pr view .*--json state' "$1" && echo 'requery=matched' || echo 'requery=no-match'
EOF
        red_control_run -- bash "$rc3_mutant" "$rc3_ghlog"
        if red_control_assert --label "RC-3" --expect-rc 0 \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "requery=matched" \
            --correct      "requery=no-match" \
            --note "the unanchored 'pr view --json state' substring matches the INITIAL six-field metadata query, so assert_state_requery would pass with the post-merge confirmation removed entirely; the word-boundary anchor is what makes it load-bearing"
        then
            pass
        else
            fail "RC-3 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        if state_requery_matches "$rc3_ghlog"; then
            fail "RC-3 positive: the shipped anchored regex unexpectedly matched the initial-metadata-only fixture — the anchor is not doing its job"
        else
            pass
        fi
        rm -f "$rc3_mutant"
    fi
fi

STUB_PRIVATE="" run_mog 12 "undeterminable privacy → exit 12 fail-closed"

STUB_NWO="acme/other-private" STUB_CWD_NWO="acme/this-repo" run_mog 12 "cross-repo PR → exit 12"
assert_gh_lacks "cross-repo: no merge attempted" "pr merge"

STUB_CWD_FAIL=1 run_mog 12 "unresolvable cwd repo → exit 12 fail-closed"

have_jq_2869=0; command -v jq >/dev/null 2>&1 && have_jq_2869=1

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="pubok01" \
    run_mog 0 "configured public origin under branch protection → merged"
assert_merge_has "2869-1: merge pins the certified sha" "--match-head-commit pubok01"
assert_merge_has "2869-1: merge uses --squash" "--squash"
assert_gh_has "2869-1: reads branch protection on the configured origin" "api repos/yotamleo-org/Himmel/branches/main/protection"
assert_audit_has "2869-1: audit records the merge" "MERGED"

if [ "$have_jq_2869" = "1" ]; then
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="jqok01" \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"strict":true,"contexts":["lint","shell-unit (ubuntu-latest)","shellcheck"]}}' \
        run_mog 0 "realistic protected-branch JSON through the real filter → merged"
    assert_merge_has "2869-1b: merge pins the certified sha" "--match-head-commit jqok01"
    assert_gh_has "2869-1b: reads branch protection on the configured origin" "api repos/yotamleo-org/Himmel/branches/main/protection"
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="jqok02" \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"strict":false,"contexts":["lint","shell-unit (ubuntu-latest)"],"checks":[{"context":"lint","app_id":15368},{"context":"shell-unit (ubuntu-latest)","app_id":15368},{"context":"pr-title-lint","app_id":15368}]}}' \
        run_mog 0 "11356: contexts and checks[] naming the same checks → merged"
    assert_audit_has "11356-unique-count: PROTECTION-OK counts each required name once" "required_checks=3 "
else
    echo "  SKIP: jq not installed — realistic protected-branch-JSON allow case ([codex-1])"
fi

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 \
    run_mog 12 "public origin, protection unreadable → exit 12"
assert_gh_lacks "2869-2: no merge attempted" "pr merge"
assert_audit_has "2869-2: audits not-protected" "reason=not-protected"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION="" \
    run_mog 12 "public origin, empty protection body → exit 12"
assert_gh_lacks "2869-2b: no merge attempted" "pr merge"
assert_audit_has "2869-2b: audits not-protected" "reason=not-protected"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION="true|0|0" \
    run_mog 12 "public origin, no required checks → exit 12"
assert_gh_lacks "2869-3: no merge attempted" "pr merge"
assert_audit_has "2869-3: audits not-protected" "reason=not-protected"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION="false|10|0" \
    run_mog 12 "public origin, enforce_admins off → exit 12"
assert_gh_lacks "2869-3b: no merge attempted" "pr merge"
assert_audit_has "2869-3b: audits not-protected" "reason=not-protected"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION="true|0|10" STUB_SHA="checksok01" \
    run_mog 0 "public origin, protection via 'checks' list → merged"
assert_merge_has "2869-3c: merge pins the certified sha" "--match-head-commit checksok01"

STUB_NWO="someone/Himmel" STUB_CWD_NWO="someone/Himmel" STUB_PRIVATE=false \
    run_mog 12 "other public repo → exit 12"
assert_gh_lacks "2869-4: no merge attempted" "pr merge"
assert_audit_has "2869-4: audits not-private" "reason=not-private"
assert_gh_lacks "2869-4: refuses on identity before reading protection" "/protection"

STUB_NWO="someone/Himmel" STUB_CWD_NWO="someone/Himmel" STUB_PRIVATE=false HIMMEL_PUBLIC_ORIGIN_NWO="someone/Himmel" \
    run_mog 12 "ambient HIMMEL_PUBLIC_ORIGIN_NWO does not widen the gate → exit 12"
assert_gh_lacks "2869-4b: no merge attempted" "pr merge"
assert_audit_has "2869-4b: audits not-private" "reason=not-private"

STUB_NWO="yotamleo/Himmel" STUB_CWD_NWO="yotamleo/Himmel" STUB_PRIVATE=false \
    run_mog 12 "old public origin slug → exit 12"
assert_gh_lacks "6502: no merge attempted" "pr merge"
assert_audit_has "6502: audits not-private" "reason=not-private"

STUB_PRIVATE=true STUB_NWO="acme/private-repo" STUB_CWD_NWO="acme/private-repo" STUB_SHA="privok01" \
    run_mog 0 "private repo unaffected → merged"
assert_gh_lacks "2869-5: private repo never reads protection" "/protection"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="protrace01" \
    STUB_PROTECTION="true|10|0" STUB_PROTECTION_PREMERGE_FAIL=1 \
    run_mog 12 "protection removed during the CI wait → exit 12"
assert_gh_lacks "2869-6: no merge attempted" "pr merge"
assert_audit_has "2869-6: audits not-protected-premerge" "reason=not-protected-premerge"

STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="protrace02" \
    STUB_PROTECTION="true|10|0" STUB_PROTECTION_PREMERGE="true|0|0" \
    run_mog 12 "required checks removed during the CI wait → exit 12"
assert_gh_lacks "2869-6a: no merge attempted" "pr merge"
assert_audit_has "2869-6a: audits not-protected-premerge" "reason=not-protected-premerge"

if [ "$have_jq_2869" = "1" ]; then
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":null}' \
        run_mog 12 "null required_status_checks → exit 12 not-protected"
    assert_gh_lacks "2869-7: no merge attempted" "pr merge"
    assert_audit_has "2869-7: audits not-protected" "reason=not-protected"
else
    echo "  SKIP: jq not installed — null required_status_checks case"
fi

if [ "$have_jq_2869" = "1" ]; then
    STUB_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"contexts":"lint"}}' \
        run_mog 12 "string contexts must not count as required checks"
    assert_audit_has "2876 contexts: not protected" "reason=not-protected"
    assert_gh_lacks "2876 contexts: no merge attempted" "pr merge"

    STUB_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"checks":{"context":"lint"}}}' \
        run_mog 12 "object checks must not count as required checks"
    assert_audit_has "2876 checks: not protected" "reason=not-protected"
    assert_gh_lacks "2876 checks: no merge attempted" "pr merge"

    STUB_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"checks":[{"context":"lint","app_id":123}]}}' \
        run_mog 0 "real checks array still permits protected-origin merge"
    assert_merge_has "2876 checks array: merge attempted" "pr merge 77 --repo yotamleo-org/Himmel"

    STUB_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        STUB_PROTECTION_JSON='{"enforce_admins":{"enabled":true},"required_status_checks":{"contexts":["lint"]}}' \
        STUB_PROTECTION_JSON_PREMERGE='{"enforce_admins":{"enabled":true},"required_status_checks":{"contexts":"lint"}}' \
        run_mog 12 "pre-merge protection re-read also rejects string contexts"
    assert_audit_has "2876 premerge: not protected" "reason=not-protected-premerge"
    assert_gh_lacks "2876 premerge: no merge attempted" "pr merge"
else
    echo "  SKIP: jq not installed — protection array type-check cases"
fi

if [ "$have_jq_2869" = "1" ]; then
    R_RULES='[{"type":"pull_request","ruleset_id":17745842},{"type":"required_status_checks","ruleset_id":17745842,"parameters":{"required_status_checks":[{"context":"lint"},{"context":"shellcheck"}]}}]'
    R_SET='{"id":17745842,"enforcement":"active","bypass_actors":[]}'

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="rs01" \
        STUB_PROTECTION_FAIL=1 STUB_PROTECTION_PREMERGE_FAIL=1 \
        STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET" \
        run_mog 0 "3808-1: strong ruleset alone (classic 404) → merged"
    assert_merge_has "3808-1: merge pins the certified sha" "--match-head-commit rs01"
    assert_gh_has "3808-1: reads the effective rules" "api repos/yotamleo-org/Himmel/rules/branches/main"
    assert_gh_has "3808-1: reads the contributing ruleset" "api repos/yotamleo-org/Himmel/rulesets/17745842"
    assert_audit_has "3808-1: audit names the ruleset source" "source=ruleset"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="cl01" \
        run_mog 0 "3808-2: classic alone → merged (no regression)"
    assert_audit_has "3808-2: audit names the classic source" "source=classic"
    assert_gh_lacks "3808-2: classic satisfied, ruleset never read" "/rules/branches/"

    r3() {
        local label="$1" rules="$2" set="$3"; shift 3
        STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
            STUB_PROTECTION_FAIL=1 STUB_RULES_JSON="$rules" STUB_RULESET_JSON="$set" \
            run_mog 12 "3808-3: $label → exit 12"
        assert_gh_lacks "3808-3 ($label): no merge attempted" "pr merge"
        assert_audit_has "3808-3 ($label): audits not-protected" "reason=not-protected"
    }
    r3 "ruleset in evaluate mode" "$R_RULES" '{"id":17745842,"enforcement":"evaluate","bypass_actors":[]}'
    r3 "ruleset disabled" "$R_RULES" '{"id":17745842,"enforcement":"disabled","bypass_actors":[]}'
    r3 "admin bypass actor (pull_request mode)" "$R_RULES" \
        '{"id":17745842,"enforcement":"active","bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"pull_request"}]}'
    r3 "admin bypass actor (always mode)" "$R_RULES" \
        '{"id":17745842,"enforcement":"active","bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]}'
    r3 "null bypass_actors is unreadable" "$R_RULES" '{"id":17745842,"enforcement":"active"}'
    r3 "no required_status_checks rule" '[{"type":"pull_request","ruleset_id":17745842}]' "$R_SET"
    r3 "empty required_status_checks list" \
        '[{"type":"required_status_checks","ruleset_id":17745842,"parameters":{"required_status_checks":[]}}]' "$R_SET"
    r3 "string required_status_checks" \
        '[{"type":"required_status_checks","ruleset_id":17745842,"parameters":{"required_status_checks":"lint"}}]' "$R_SET"
    r3 "no rules at all" '[]' "$R_SET"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 \
        STUB_RULES_JSON='[{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[{"context":"a"}]}},{"type":"required_status_checks","ruleset_id":2,"parameters":{"required_status_checks":[{"context":"b"}]}}]' \
        STUB_RULESET_JSON_1='{"id":1,"enforcement":"active","bypass_actors":[]}' \
        STUB_RULESET_JSON_2='{"id":2,"enforcement":"active","bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]}' \
        run_mog 12 "3808-3b: a bypass actor on the second contributing ruleset only → exit 12"
    assert_gh_lacks "3808-3b: no merge attempted" "pr merge"
    assert_audit_has "3808-3b: ruleset 1 read clean" "ruleset=1:enforcement=active,bypass_actors=0"
    assert_audit_has "3808-3b: ruleset 2 refused on its bypass actor" "ruleset=2:enforcement=active,bypass_actors=1"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_SHA="rs3c" \
        STUB_PROTECTION_FAIL=1 STUB_PROTECTION_PREMERGE_FAIL=1 \
        STUB_RULES_JSON='[{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[{"context":"a"}]}},{"type":"pull_request","ruleset_id":2}]' \
        STUB_RULESET_JSON_1='{"id":1,"enforcement":"active","bypass_actors":[]}' \
        STUB_RULESET_JSON_2='{"id":2,"enforcement":"active","bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]}' \
        run_mog 0 "3808-3c: bypass actor on a ruleset without required checks → merged"
    assert_merge_has "3808-3c: merge pins the certified sha" "--match-head-commit rs3c"
    assert_gh_has "3808-3c: reads the strong ruleset" "api repos/yotamleo-org/Himmel/rulesets/1"
    assert_gh_lacks "3808-3c: never reads the non-contributing ruleset" "api repos/yotamleo-org/Himmel/rulesets/2"
    assert_audit_has "3808-3c: audit names the ruleset source" "source=ruleset"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 \
        STUB_RULES_FAIL=1 STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET" \
        run_mog 12 "3808-4: rules endpoint error → exit 12"
    assert_gh_lacks "3808-4: no merge attempted" "pr merge"
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 \
        STUB_RULESET_FAIL=1 STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET" \
        run_mog 12 "3808-4: ruleset endpoint error → exit 12"
    assert_gh_lacks "3808-4b: no merge attempted" "pr merge"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 STUB_PROTECTION_PREMERGE_FAIL=1 \
        STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET" \
        STUB_RULESET_JSON_PREMERGE='{"id":17745842,"enforcement":"active","bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"pull_request"}]}' \
        run_mog 12 "3808-5: bypass actor added during the CI wait → exit 12"
    assert_gh_lacks "3808-5: no merge attempted" "pr merge"
    assert_audit_has "3808-5: audits not-protected-premerge" "reason=not-protected-premerge"
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 STUB_PROTECTION_PREMERGE_FAIL=1 \
        STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET" STUB_RULES_JSON_PREMERGE='[]' \
        run_mog 12 "3808-5b: required checks dropped during the CI wait → exit 12"
    assert_audit_has "3808-5b: audits not-protected-premerge" "reason=not-protected-premerge"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false STUB_PROTECTION_FAIL=1 \
        STUB_RULES_JSON='{"x":{"type":"required_status_checks","ruleset_id":17745842,"parameters":{"required_status_checks":[{"context":"a"}]}}}' \
        STUB_RULESET_JSON='{"id":17745842,"enforcement":"active","bypass_actors":[]}' \
        run_mog 12 "3808-5c: object-rooted rules response → exit 12"
    assert_gh_lacks "3808-5c: no merge attempted" "pr merge"

    mode_dir=$(mktemp -d "${TMPDIR:-/tmp}/mog-mode.XXXXXX")
    mode_src() {
        local out="$mode_dir/mog-$1.sh"
        sed "s/^HIMMEL_PROTECTION_SOURCE=.*/HIMMEL_PROTECTION_SOURCE=\"$1\"/" "$MOG" > "$out"
        if ! grep -Fxq "HIMMEL_PROTECTION_SOURCE=\"$1\"" "$out"; then
            echo "  NOTE: mode copy '$1' did not take the literal" >&2
        fi
        printf '%s' "$out"
    }
    mode_case() {
        local mode="$1" c="$2" r="$3" want="$4" label="$5" src
        src=$(mode_src "$mode")
        local -a v=(STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false)
        [ "$c" = "bad" ] && v+=(STUB_PROTECTION_FAIL=1 STUB_PROTECTION_PREMERGE_FAIL=1)
        [ "$r" = "ok" ] && v+=(STUB_RULES_JSON="$R_RULES" STUB_RULESET_JSON="$R_SET")
        # shellcheck disable=SC2163
        for kv in "${v[@]}"; do export "$kv"; done
        MOG_SRC="$src" run_mog "$want" "3808-6: mode=$mode classic=$c ruleset=$r → $want ($label)"
        for kv in "${v[@]}"; do unset "${kv%%=*}"; done
    }
    mode_case classic ok bad 0  "classic mode accepts classic"
    mode_case classic bad ok 12 "classic mode ignores a strong ruleset"
    assert_gh_lacks "3808-6: classic mode never reads rulesets" "/rules/branches/"
    mode_case ruleset bad ok 0  "ruleset mode accepts a strong ruleset"
    mode_case ruleset ok bad 12 "ruleset mode ignores strong classic"
    assert_gh_lacks "3808-6: ruleset mode never reads classic" "/protection"
    mode_case either ok bad 0   "either: classic"
    mode_case either bad ok 0   "either: ruleset"
    mode_case either bad bad 12 "either: neither"
    mode_case both ok ok 0      "both: both pass"
    assert_audit_has "3808-6: both names both sources" "source=classic+ruleset"
    mode_case both ok bad 12    "both: classic only"
    mode_case both bad ok 12    "both: ruleset only"
    mode_case bogus ok ok 12    "unknown mode fails closed even with strong protection"
    assert_gh_lacks "3808-6: unknown mode reads nothing" "/protection"
    assert_audit_has "3808-6: unknown mode is named in the audit" "unknown-protection-source=bogus"

    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
        HIMMEL_PROTECTION_SOURCE=ruleset STUB_SHA="env01" \
        run_mog 0 "3808-7: ambient HIMMEL_PROTECTION_SOURCE does not steer the gate"
    assert_audit_has "3808-7: still the classic source" "source=classic"

    STUB_PRIVATE=true STUB_NWO="acme/private-repo" STUB_CWD_NWO="acme/private-repo" STUB_SHA="priv3808" \
        run_mog 0 "3808-8: private repo unaffected"
    assert_gh_lacks "3808-8: private repo reads no rulesets" "/rules/branches/"
    rm -rf "$mode_dir"
else
    echo "  SKIP: jq not installed — ruleset protection cases"
fi

STUB_SHA="" run_mog 13 "empty head SHA → exit 13"

NO_CHECK_CI=1 run_mog 19 "missing check-ci at the anchor → exit 19"

STUB_CI_RC=3 run_mog 14 "check-ci exit 3 → exit 14"
assert_gh_lacks "non-green: no merge attempted" "pr merge"

STUB_SHA="feedface99" STUB_NWO="acme/private-repo" run_mog 0 "all gates pass → merged"
assert_merge_has "merge uses --squash"              "--squash"
assert_merge_has "merge pins the certified head SHA" "--match-head-commit feedface99"
assert_merge_lacks "merge does not ask gh to delete the branch" "--delete-branch"
assert_merge_has "merge pinned to the resolved PR number + repo" "pr merge 77 --repo acme/private-repo"
assert_pinned_pr_view "pre-merge base re-query is pinned to THIS PR's number + repo" "baseRefName"
assert_pinned_pr_view "success-path confirmation poll is pinned to THIS PR's number + repo" "state,headRefOid,baseRefName"
assert_gh_has  "privacy check scoped to the PR repo" "repo view acme/private-repo"
assert_audit_has "audit records MERGING intent"   "MERGING"
assert_audit_has "audit records MERGED + sha"     "MERGED"
assert_audit_has "audit records the certified sha" "sha=feedface99"

STUB_MERGE_STATE=BLOCKED STUB_REVIEW_DECISION=REVIEW_REQUIRED run_mog 18 "green checks but required review → exit 18 pre-merge"
assert_audit_has "pre-merge policy: deterministic refusal" "REFUSED reason=policy-refused phase=premerge"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 0 ]; then pass; else fail "pre-merge policy: expected zero merge calls"; fi
assert_audit_lacks "pre-merge policy: no merge intent" "MERGING"
assert_gh_has "pre-merge policy: query pins resolved PR identity" "pr view 77 --repo owner/repo --json mergeStateStatus,reviewDecision"

STUB_MERGE_STATE=BLOCKED STUB_REVIEW_DECISION=REVIEW_REQUIRED run_mog 18 "dry-run reports required review" -- --dry-run
assert_gh_lacks "dry-run policy: no merge attempted" "pr merge"

STUB_MERGE_STATE=CLEAN STUB_REVIEW_DECISION=REVIEW_REQUIRED run_mog 0 "CLEAN policy → merge call"
assert_merge_has "CLEAN policy: merge attempted" "pr merge 77 --repo owner/repo"
STUB_MERGE_STATE=BLOCKED STUB_REVIEW_DECISION=APPROVED run_mog 0 "BLOCKED but approved → merge call"
assert_merge_has "approved policy: merge attempted" "pr merge 77 --repo owner/repo"

STUB_POLICY_FAIL=1 run_mog 13 "unreadable pre-merge policy → exit 13"
assert_gh_lacks "unreadable policy: no merge attempted" "pr merge"
STUB_MERGE_STATE="" run_mog 13 "missing pre-merge state → exit 13"
assert_gh_lacks "missing policy: no merge attempted" "pr merge"
STUB_CI_RC=3 STUB_MERGE_STATE=BLOCKED STUB_REVIEW_DECISION=REVIEW_REQUIRED run_mog 14 "red checks take precedence over policy refusal"
assert_gh_lacks "red checks: policy query not reached" "--json mergeStateStatus,reviewDecision"

STUB_SHA="basecheck01" STUB_BASE="main" STUB_DEFAULT_BRANCH="main" \
    run_mog 0 "PR on default branch → merged"
assert_merge_has "base-branch-ok merge pins the certified sha" "--match-head-commit basecheck01"

STUB_BASE="some/other-branch" STUB_DEFAULT_BRANCH="main" \
    run_mog 12 "PR on non-default base branch → exit 12"
assert_gh_lacks "wrong-base: no merge attempted" "pr merge"
assert_audit_has "wrong-base audits the refusal reason" "reason=wrong-base-branch"
assert_audit_has "wrong-base audit records the pr base" "pr_base=some/other-branch"
assert_audit_has "wrong-base audit records the authorized branch" "authorized_branch=main"

STUB_DEFAULT_BRANCH="" run_mog 12 "undeterminable default branch → exit 12 fail-closed"
assert_gh_lacks "undeterminable-default: no merge attempted" "pr merge"
assert_audit_has "undeterminable-default audits the reason" "reason=base-branch-undeterminable"

STUB_SHA="retarget01" STUB_BASE="main" STUB_DEFAULT_BRANCH="main" \
    STUB_BASE_PREMERGE="some/other-branch" \
    run_mog 12 "base retargeted after the gate → exit 12"
assert_gh_lacks "retargeted-base: no merge attempted" "pr merge"
assert_audit_has "retargeted-base audits the reason" "reason=base-branch-changed"
assert_audit_has "retargeted-base audit records the base certified at the gate" "pr_base_at_gate=main"
assert_audit_has "retargeted-base audit records the new base" "pr_base_now=some/other-branch"

STUB_SHA="pubrace01" STUB_PRIVATE=true STUB_PRIVATE_PREMERGE=false \
    run_mog 12 "repo made public during the CI wait → exit 12"
assert_gh_lacks "public-race: no merge attempted" "pr merge"
assert_audit_has "public-race audits the pre-merge privacy reason" "reason=not-private-premerge"

STUB_SHA="emptybase01" STUB_BASE_PREMERGE="" \
    run_mog 12 "empty pre-merge base → exit 12 fail-closed"
assert_gh_lacks "empty-premerge-base: no merge attempted" "pr merge"
assert_audit_has "empty-premerge-base audits undeterminable" "reason=base-branch-undeterminable"

have_jq=0; command -v jq >/dev/null 2>&1 && have_jq=1

if [ "$have_jq" = "1" ]; then
    STUB_DEFAULT_BRANCH_NULL=1 run_mog 12 "null defaultBranchRef at the gate → exit 12 undeterminable"
    assert_gh_lacks "null-default-branch: no merge attempted" "pr merge"
    assert_audit_has "null-default-branch audits undeterminable, not wrong-base" "reason=base-branch-undeterminable"
else
    echo "  SKIP: jq not installed — null-defaultBranchRef-at-gate case (CodeRabbit)"
fi

if [ "$have_jq" = "1" ]; then
    STUB_DEFAULT_BRANCH_PREMERGE_NULL=1 run_mog 12 "null defaultBranchRef at the pre-merge re-query → exit 12 undeterminable"
    assert_gh_lacks "null-default-branch-premerge: no merge attempted" "pr merge"
    assert_audit_has "null-default-branch-premerge audits undeterminable" "reason=base-branch-undeterminable"
else
    echo "  SKIP: jq not installed — null-defaultBranchRef-pre-merge case (CodeRabbit)"
fi

STUB_PR_TITLE="[ACME-1] fix the thing" \
    run_mog 20 "type-less title at pre-merge → exit 20"
assert_gh_lacks "title-gate: no merge attempted" "pr merge"
assert_audit_has "title-gate audits the refusal reason" "reason=title-gate-failed"
assert_audit_has "title-gate audit records the bad title" "title=[ACME-1] fix the thing"
assert_err_has "title-gate stderr names the conventional-commit rule" "conventional-commit"

STUB_PR_TITLE="" run_mog 20 "undeterminable title at pre-merge → exit 20 fail-closed"
assert_gh_lacks "undeterminable-title: no merge attempted" "pr merge"
assert_audit_has "undeterminable-title audits the reason" "reason=title-undeterminable"

STUB_SHA="titleok01" STUB_PR_TITLE="fix(x): [ACME-42] thing" \
    run_mog 0 "conventional ticketed title → merged"
assert_merge_has "title-gate-ok merge pins the certified sha" "--match-head-commit titleok01"

STUB_SHA="titleok02" STUB_PR_TITLE="build(deps): bump foo from 1 to 2" STUB_PR_AUTHOR="dependabot[bot]" \
    run_mog 0 "ticketless dependabot title at pre-merge → merged"
assert_merge_has "title-gate-dependabot merge pins the certified sha" "--match-head-commit titleok02"

# shellcheck disable=SC2016  # literal match/replacement against
rc_notitleauthor_widened_line='if ! title_err=$(TICKET_ID_AUTHOR="$fresh_title_author" TICKET_ID_TRUSTED_AUTHOR="$fresh_title_author" "$himmel_repo/scripts/lib/check-pr-title.sh" "$fresh_title" 2>&1); then'
# shellcheck disable=SC2016  # same reason as above -- literal source text.
rc_notitleauthor_reverted_line='if ! title_err=$("$himmel_repo/scripts/lib/check-pr-title.sh" "$fresh_title" 2>&1); then'
rc_notitleauthor_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-3616-notitleauthor-mutant.XXXXXX")
if [ -z "$rc_notitleauthor_mutant" ] || [ ! -f "$rc_notitleauthor_mutant" ]; then
    fail "RED (no-author-threading) setup: mktemp produced no mutant-script file — refusing to build the fixture on an empty root"
else
    awk -v line="$rc_notitleauthor_widened_line" -v repl="$rc_notitleauthor_reverted_line" \
        '$0==line{print repl; next}{print}' "$MOG" > "$rc_notitleauthor_mutant"
    rc_notitleauthor_pre=$(grep -Fxc -- "$rc_notitleauthor_widened_line" "$MOG")
    rc_notitleauthor_post=$(grep -Fxc -- "$rc_notitleauthor_widened_line" "$rc_notitleauthor_mutant")
    rc_notitleauthor_diff=$(diff "$MOG" "$rc_notitleauthor_mutant" | grep -c '^[<>]')
    if [ "$rc_notitleauthor_pre" -eq 1 ] && [ "$rc_notitleauthor_post" -eq 0 ] && [ "$rc_notitleauthor_diff" -eq 2 ]; then
        STUB_SHA="titleok02" STUB_PR_TITLE="build(deps): bump foo from 1 to 2" STUB_PR_AUTHOR="dependabot[bot]" \
            MOG_SRC="$rc_notitleauthor_mutant" \
            run_mog 20 "RED: without author threading, the dependabot title is refused (exit 20)"
    else
        fail "RED (no-author-threading) setup: mutant did not cleanly substitute exactly one line (pre=$rc_notitleauthor_pre post=$rc_notitleauthor_post diff=$rc_notitleauthor_diff)"
    fi
fi

run_mog 0 "dry-run passes gates, no merge" -- --dry-run
assert_gh_lacks  "dry-run does not merge"   "pr merge"
assert_audit_has "dry-run audits DRYRUN"    "DRYRUN"

STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN run_mog 15 "merge failure + PR OPEN → exit 15 indeterminate"
assert_state_requery "failed merge re-queries PR state"
assert_audit_has "unproven merge outcome is INDETERMINATE" "INDETERMINATE reason=merge-pending-unconfirmed"
assert_audit_lacks "unproven merge outcome is not claimed as a refusal" "REFUSED"

STUB_MERGE_POLICY_REFUSED=1 STUB_POST_STATE=OPEN run_mog 18 "base branch policy prohibits the merge → exit 18"
assert_merge_has "policy rejection: merge was attempted" "pr merge 77 --repo owner/repo"
assert_audit_has "policy rejection: deterministic refusal" "REFUSED reason=policy-refused"
assert_audit_lacks "policy rejection: never pending-unconfirmed" "INDETERMINATE"
assert_err_has "policy rejection: surfaces GitHub's refusal" "base branch policy prohibits the merge"

STUB_MERGE_BASE_MODIFIED=1 STUB_POST_STATE=OPEN run_mog 15 "'Base branch was modified' + PR OPEN → exit 15, not a policy block"
assert_audit_has "base-modified: recorded as INDETERMINATE" "INDETERMINATE reason=merge-pending-unconfirmed"
assert_audit_lacks "base-modified: never a policy refusal" "REFUSED"
assert_err_lacks "base-modified: no MERGE-BLOCKED alert" "MERGE-BLOCKED"

dc_said="$MOG_SUITE_TMP/dc-said" dc_stub="$MOG_SUITE_TMP/dc-stub" dc_pid="$MOG_SUITE_TMP/dc-pid"
mkdir -p "$MOG_SUITE_TMP/dc-home"
dc_write() { printf '#!/usr/bin/env bash\necho "$*" >> "%s"\necho dc-noise\n%s\n' "$dc_said" "$1" > "$dc_stub"; chmod +x "$dc_stub"; : > "$dc_said"; }
dc_wait() { for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$dc_said" ] && return 0; sleep 0.2; done; return 1; }
dc_run() {
    local code="$1" name="$2"; shift 2
    STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
    HOME="$MOG_SUITE_TMP/dc-home" MOG_DONE_CHECK="$dc_stub" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
        run_mog "$code" "$name" -- "$@"
}
dc_once() { if dc_wait && [ "$(grep -cx 'ACME-374 [0-9]*' "$dc_said")" = 1 ]; then pass; else fail "dc: not exactly one start with ticket and PR ($1: $(cat "$dc_said"))"; fi; }
dc_write 'exit 1'
dc_run 0 "dc: a check that fails leaves the merge as it was" --jira-transition
dc_once "gh exit 0"
if grepq "$LAST_ERR" -F dc-noise; then fail "dc: the check's output reached the merge output"; else pass; fi
dc_write 'exit 1'
STUB_SHA="cafe01" STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED dc_run 0 "dc: the path where gh failed but the PR merged starts the check" --jira-transition
dc_once "gh exit non-zero, merged"
dc_write "echo \$\$ > '$dc_pid'; exec sleep 20"
mkfifo "$MOG_SUITE_TMP/dc-pipe"
cat "$MOG_SUITE_TMP/dc-pipe" > "$MOG_SUITE_TMP/dc-out" &
dc_reader=$!
MOG_STDOUT="$MOG_SUITE_TMP/dc-pipe" dc_run 0 "dc: a check that hangs does not hold the merge" --jira-transition
dc_once "hanging"
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$dc_reader" 2>/dev/null || break; sleep 0.2; done
if kill -0 "$dc_reader" 2>/dev/null; then fail "dc: a reader of the merge output does not get its end"; else pass; fi
if kill -0 "$(cat "$dc_pid")" 2>/dev/null; then pass; else fail "dc: the hanging stub is not running, so the row proves nothing"; fi
kill "$(cat "$dc_pid")" 2>/dev/null
dc_write 'exit 0'
dc_run 0 "dc: a bare merge closes no ticket"
if dc_wait; then fail "dc: the check ran for a ticket the merge did not close"; else pass; fi
STUB_NWO="yotamleo-org/Himmel" STUB_CWD_NWO="yotamleo-org/Himmel" STUB_PRIVATE=false \
HOME="$MOG_SUITE_TMP/dc-home" MOG_DONE_CHECK="" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "dc: a missing check script does not change the merge" -- --jira-transition
assert_err_has "dc: a missing check script is said" "check not done: the done check of ACME-374"
dc_write 'exit 0'
HOME="$MOG_SUITE_TMP/dc-home" MOG_DONE_CHECK="$dc_stub" STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "dc: a merge in another repository still merges" -- --jira-transition
if dc_wait; then fail "dc: the check ran for a merge in another repository"; else pass; fi
STUB_SHA="cafe01" STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED run_mog 0 "gh rc!=0 + PR MERGED → exit 0"
assert_state_requery "gh-rc!=0 path re-queries PR state (pinned)"
assert_audit_has "gh-rc!=0 path records MERGED" "MERGED"
assert_audit_has "gh-rc!=0 audit names the gh exit" "gh-exit=1"
assert_audit_lacks "gh-rc!=0 audit carries no cleanup-failed record" "cleanup-failed"
assert_audit_has "gh-rc!=0 path records a prune outcome" "prune="
assert_audit_lacks "gh-rc!=0 merge is not recorded as refused" "REFUSED"

STUB_SHA="pollmerge01" STUB_MERGE_FAIL=1 STUB_POST_OPEN_TIMES=1 STUB_POST_STATE=MERGED \
    run_mog 0 "gh rc!=0 + OPEN then MERGED on a later poll → exit 0"
assert_audit_has "late-landing merge is credited" "MERGED repo="
assert_audit_has "late-landing merge names the gh exit" "gh-exit=1"
assert_audit_lacks "late-landing merge is not reported as indeterminate" "INDETERMINATE"

STUB_MERGE_FAIL=1 STUB_POST_STATE_FAIL=1 run_mog 15 "merge failure + state query failure → indeterminate exit 15"
assert_audit_has "state-query failure records indeterminate outcome" "INDETERMINATE reason=merge-state-query-failed"
assert_audit_lacks "indeterminate outcome is not recorded as refused" "REFUSED"

STUB_SHA="cafe01" STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED STUB_POST_HEAD="deadbeef" \
    run_mog 15 "merge failure + PR MERGED at a different head → exit 15, not credited"
assert_audit_has "head-mismatch records the mismatch reason" "REFUSED reason=merge-state-head-mismatch"
assert_audit_has "head-mismatch audit names the certified sha" "sha=cafe01"
assert_audit_has "head-mismatch audit names the merged head" "merged_head=deadbeef"
assert_audit_lacks "head-mismatch is not recorded as MERGED" "MERGED repo="

STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED STUB_POST_BASE="side-branch" \
    run_mog 15 "merge failure + PR MERGED at the certified sha but a different base → exit 15, not credited"
assert_audit_has "base-mismatch records the mismatch reason" "REFUSED reason=merge-state-base-mismatch"
assert_audit_has "base-mismatch audit names the authorized base" "authorized_base=main"
assert_audit_has "base-mismatch audit names the merged base" "merged_base=side-branch"
assert_audit_lacks "base-mismatch is not recorded as MERGED" "MERGED repo="

STUB_AUDIT_UNWRITABLE=1 run_mog 16 "unwritable audit sink → exit 16"
assert_gh_lacks "unwritable-audit: no merge attempted" "pr merge"

STUB_POST_STATE=CLOSED run_mog 15 "merge accepted but PR not MERGED → exit 15"
assert_audit_has "unconfirmed merge audits the refusal" "reason=merge-unconfirmed"
assert_state_requery "success path confirms PR state"

STUB_SHA="cafe01" STUB_POST_STATE=MERGED STUB_POST_HEAD="deadbeef" \
    run_mog 15 "merge accepted + PR MERGED at a different head → exit 15, not credited"
assert_audit_has "success-path head-mismatch records the mismatch reason" "REFUSED reason=merge-state-head-mismatch"
assert_audit_has "success-path head-mismatch audit names the certified sha" "sha=cafe01"
assert_audit_has "success-path head-mismatch audit names the merged head" "merged_head=deadbeef"
assert_audit_lacks "success-path head-mismatch is not recorded as MERGED" "MERGED repo="

STUB_POST_STATE=MERGED STUB_POST_BASE="side-branch" \
    run_mog 15 "merge accepted + PR MERGED at the certified sha but a different base → exit 15, not credited"
assert_audit_has "success-path base-mismatch records the mismatch reason" "REFUSED reason=merge-state-base-mismatch"
assert_audit_has "success-path base-mismatch audit names the authorized base" "authorized_base=main"
assert_audit_has "success-path base-mismatch audit names the merged base" "merged_base=side-branch"
assert_audit_lacks "success-path base-mismatch is not recorded as MERGED" "MERGED repo="

prune_branch_gone() { ! git -C "$1" rev-parse --quiet --verify refs/heads/feat/mog-prune >/dev/null 2>&1; }
mk_prune_fixture_quoted() {
    local root branch="feat/mog-prune-q" repo wt
    root=$(mktemp -d) || { echo "FAIL: mk_prune_fixture_quoted: mktemp -d produced no run sandbox" >&2; return 1; }
    repo="$root/repo"
    git init -q --initial-branch=main "$repo" 2>/dev/null || {
        git init -q "$repo"; git -C "$repo" symbolic-ref HEAD refs/heads/main || true
    }
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name t
    printf 'base\n' > "$repo/README"
    git -C "$repo" add README
    git -C "$repo" commit -q -m base
    git -C "$repo" branch -m main 2>/dev/null || true
    wt="$root/w"$'\n'"t"
    git -C "$repo" worktree add -q "$wt" -b "$branch" >/dev/null 2>&1
    printf '%s\n' "$branch" > "$wt/work.txt"
    git -C "$wt" add work.txt
    git -C "$wt" commit -q -m work
    QP_REPO="$repo"
    QP_WT="$wt"
    QP_SHA="$(git -C "$repo" rev-parse "$branch")"
}
wt_list_has() {
    local repo="$1" path="$2" path_pwd line wt wt_pwd
    path_pwd=$(cd "$path" 2>/dev/null && pwd -P) || path_pwd="$path"
    while IFS= read -r line; do
        case "$line" in
            "worktree "*)
                wt="${line#worktree }"
                wt_pwd=$(cd "$wt" 2>/dev/null && pwd -P) || wt_pwd="$wt"
                [ "$wt_pwd" = "$path_pwd" ] && return 0
                ;;
        esac
    done < <(git -C "$repo" worktree list --porcelain 2>/dev/null)
    return 1
}

STUB_META_5FIELD=1 run_mog 13 "5-field meta (no headRefName) → exit 13"
assert_gh_lacks "malformed meta: no merge attempted" "pr merge"
assert_audit_has "malformed meta is audited" "REFUSED reason=malformed-meta"

STUB_META_OLD6=1 run_mog 13 "12571-m: the old six-field meta line → exit 13"
assert_gh_lacks "12571-m: no merge attempted" "pr merge"
assert_audit_has "12571-m: audited malformed-meta" "REFUSED reason=malformed-meta"
assert_err_has "12571-m: the message says seven fields" "seven"
STUB_BASE='main|false' STUB_CROSS_REPO=true run_mog 13 "12571-m2: a | in the base branch shifts the fields (cross-repo read as same-repo) → exit 13"
assert_gh_lacks "12571-m2: no merge attempted" "pr merge"
assert_audit_has "12571-m2: audited malformed-meta" "REFUSED reason=malformed-meta"
STUB_CROSS_REPO=null run_mog 13 "12571-m3: isCrossRepository null → exit 13"
assert_audit_has "12571-m3: audited malformed-meta" "REFUSED reason=malformed-meta"
STUB_CROSS_REPO=False run_mog 13 "12571-m4: isCrossRepository False → exit 13"
assert_audit_has "12571-m4: audited malformed-meta" "REFUSED reason=malformed-meta"
STUB_CROSS_REPO='' run_mog 13 "12571-m5: isCrossRepository empty → exit 13"
assert_audit_has "12571-m5: audited malformed-meta" "REFUSED reason=malformed-meta"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "merged + clean worktree → pruned, exit 0"
if [ -d "$P_WT" ]; then fail "11h: merged worktree was not removed"; else pass; fi
if prune_branch_gone "$P_REPO"; then pass; else fail "11h: merged branch was not deleted"; fi
assert_audit_has "11h: audit records the prune outcome" "prune=removed branch=deleted"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
PLUG_JSON="$P_REPO/../installed_plugins.json"
jq -n --arg a "$P_WT" --arg live "$P_REPO" \
    '{version:2,plugins:{"p@himmel":[{scope:"user",installPath:"/x"},{scope:"project",projectPath:$a},{scope:"local",projectPath:$a},{scope:"project",projectPath:$live}]}}' > "$PLUG_JSON"
HIMMEL_INSTALLED_PLUGINS_JSON="$PLUG_JSON" MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "11h-p: merged worktree pruned with plugin rows present, exit 0"
if [ -d "$P_WT" ]; then fail "11h-p: merged worktree was not removed"; else pass; fi
check_eq() { if [ "$2" = "$3" ]; then pass; else fail "$1 (got '$2', want '$3')"; fi; }
check_eq "11h-p: no row names the removed worktree" "$(jq -r --arg a "$P_WT" '[.plugins[][] | select(.projectPath == $a)] | length' "$PLUG_JSON")" "0"
check_eq "11h-p: the user row and the primary checkout's row stay" "$(jq -r --arg l "$P_REPO" '[.plugins[][] | select(.scope == "user" or .projectPath == $l)] | length' "$PLUG_JSON")" "2"

mk_prune_fixture_quoted; P_REPO="$QP_REPO"; P_WT="$QP_WT"; P_SHA="$QP_SHA"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune-q" \
    run_mog 0 "11h-q: quoted-path worktree, merged + clean → pruned, exit 0"
if [ -d "$P_WT" ]; then fail "11h-q: merged quoted-path worktree was not removed"; else pass; fi
if git -C "$P_REPO" rev-parse --quiet --verify refs/heads/feat/mog-prune-q >/dev/null 2>&1; then
    fail "11h-q: merged branch was not deleted"
else
    pass
fi
assert_audit_has "11h-q: audit records the prune outcome" "prune=removed branch=deleted"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
printf 'uncommitted\n' >> "$P_WT/work.txt"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "merged + dirty worktree → kept, exit 0"
if [ -d "$P_WT" ]; then pass; else fail "11i: dirty worktree was destroyed"; fi
if [ -e "$P_WT/.git" ]; then pass; else fail "11i: dirty worktree's .git is gone (gutted, not kept)"; fi
if [ -f "$P_WT/work.txt" ] && grep -qF "uncommitted" "$P_WT/work.txt"; then
    pass
else
    fail "11i: dirty worktree's uncommitted work did not survive"
fi
if wt_list_has "$P_REPO" "$P_WT"; then
    pass
else
    fail "11i: dirty worktree's 'git worktree list' row is gone"
fi
if prune_branch_gone "$P_REPO"; then fail "11i: branch deleted despite a kept worktree"; else pass; fi
assert_audit_has "11i: audit records the refusal" "prune=dirty-kept"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mkdir -p "$P_REPO/.git/info"
printf 'own-notes/\n' >> "$P_REPO/.git/info/exclude"
mkdir -p "$P_WT/own-notes"; printf 'n\n' > "$P_WT/own-notes/n"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + ignored user files → kept, exit 0"
if [ -f "$P_WT/own-notes/n" ]; then pass; else fail "13521: ignored user files were removed"; fi
if prune_branch_gone "$P_REPO"; then fail "13521: branch deleted despite a kept worktree"; else pass; fi
assert_audit_has "13521: audit records the keep" "prune=keep-rule-kept"
assert_err_has "13521: the file is named" "first: own-notes/"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mkdir -p "$P_REPO/.git/info"
printf '.superpowers/\n' >> "$P_REPO/.git/info/exclude"
mkdir -p "$P_WT/.superpowers"; printf 'n\n' > "$P_WT/.superpowers/plan.md"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + an ignored .superpowers folder → kept, exit 0"
if [ -f "$P_WT/.superpowers/plan.md" ]; then pass; else fail "13521: .superpowers was removed"; fi
assert_audit_has "13521: audit records that keep" "prune=keep-rule-kept"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
git -C "$P_REPO" config status.showUntrackedFiles no
printf 'n\n' > "$P_WT/untracked-work"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + untracked work hidden by a git setting → kept, exit 0"
if [ -f "$P_WT/untracked-work" ]; then pass; else fail "13521: hidden untracked work was removed"; fi

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_T3="$(mktemp -d "${TMPDIR:?}/mog-t3.XXXXXX")" || exit 1
python3 -I - "$MOG_T3/statev2.sqlite" "$P_WT" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-mog',NULL,NULL,?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
T3_USERDATA="$MOG_T3" MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + a thread's worktree → kept, exit 0"
if [ -d "$P_WT" ]; then pass; else fail "13521: a thread's worktree was removed"; fi
assert_err_has "13521: the thread is named" "owned by T3 thread t-mog"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_T3WT="$(dirname "$P_WT")/.t3/worktrees/proj"
mkdir -p "$MOG_T3WT"
git -C "$P_REPO" worktree move "$P_WT" "$MOG_T3WT/wt" || fail "13521: setup: worktree move"
P_WT="$MOG_T3WT/wt"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + a tree in T3's folder with no table → kept, exit 0"
if [ -d "$P_WT" ]; then pass; else fail "13521: a tree in T3's folder was removed without a table"; fi
assert_err_has "13521: the missing table is said" "the T3 threads cannot be read"
rm -rf "$MOG_T3"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mkdir -p "$P_REPO/.git/info"
printf '.codex/\n' >> "$P_REPO/.git/info/exclude"
git -C "$P_WT" check-ignore -q .codex/config.toml || fail "13521: setup: git does not ignore .codex/ in the fixture"
mkdir -p "$P_WT/.codex"; printf 'mine\n' > "$P_WT/.codex/config.toml"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "13521: merged + an ignored .codex/config.toml → kept, exit 0"
if [ -f "$P_WT/.codex/config.toml" ]; then pass; else fail "13521: an ignored .codex/config.toml was removed"; fi
assert_err_has "13521: the .codex folder is named" "first: .codex/"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_WT" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "merged from inside the worktree → deferred, exit 0"
if [ -d "$P_WT" ]; then pass; else fail "11j: the caller's own cwd was removed"; fi
assert_audit_has "11j: audit records the deferral" "prune=own-cwd-deferred"
assert_err_has "11j2: hint says the worktree was kept" "KEPT worktree '$P_WT'"
assert_err_has "11j2: hint says why (the merge ran from inside it)" "merge ran from inside it"
assert_err_has "11j2: hint names the one worktree and who removes it" "Its maker removes this one worktree: '$P_WT'"
if grep -qF 'worktree remove' <<< "$LAST_ERR"; then fail "11j2: hint still names a removal by hand (err: $LAST_ERR)"; else pass; fi
if [ "$(grep -cF 'KEPT worktree' <<< "$LAST_ERR")" = "1" ]; then pass; else fail "11j2: expected exactly one keep hint (err: $LAST_ERR)"; fi
read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "11j3: merged from the primary checkout → pruned, exit 0"
assert_audit_has "11j3: audit records the prune" "prune=removed"
if grepq "$LAST_ERR" -F 'KEPT worktree'; then fail "11j3: a pruning merge printed the keep hint (err: $LAST_ERR)"; else pass; fi

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
printf 'pushed from elsewhere\n' >> "$P_WT/work.txt"
git -C "$P_WT" commit -q -am "pushed from elsewhere"
P_AHEAD_SHA=$(git -C "$P_WT" rev-parse HEAD)
git -C "$P_WT" reset -q --hard "$P_SHA"
MOG_CWD="$P_REPO" STUB_SHA="$P_AHEAD_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "merged but tip differs → kept, exit 0"
if [ -d "$P_WT" ]; then pass; else fail "11k: worktree with post-merge commits was removed"; fi
assert_audit_has "11k: audit records the tip mismatch" "prune=tip-differs-kept"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
printf 'after the GO head\n' >> "$P_WT/work.txt"
git -C "$P_WT" commit -q -am "unpushed after the GO head"
MOG_CWD="$P_WT" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 25 "11k1: worktree HEAD ahead of the PR head → exit 25"
assert_gh_lacks "11k1: no merge attempted" "pr merge"
assert_audit_has "11k1: refusal audited" "REFUSED reason=local-commits-not-in-pr ahead=1"
if grepq "$LAST_ERR" -F 'push them' && grepq "$LAST_ERR" -F 'follow-up'; then pass; else fail "11k1: refusal does not name both remedies (err: $LAST_ERR)"; fi

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_WT" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "11k1b: worktree HEAD == PR head → merges, exit 0"
assert_gh_has "11k1b: merge fired" "pr merge"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_WT" STUB_SHA="0123456789abcdef0123456789abcdef01234567" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 25 "11k1c: PR head not in the local object store → exit 25"
assert_gh_lacks "11k1c: no merge attempted" "pr merge"
assert_audit_has "11k1c: refusal audited" "REFUSED reason=local-commits-unreadable"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
git -C "$P_WT" tag feat/mog-prune
git -C "$P_WT" commit -q --allow-empty -m "unpushed beside a same-named tag"
MOG_CWD="$P_WT" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 25 "11k1d: same-named tag does not hide the branch → exit 25"
assert_gh_lacks "11k1d: no merge attempted" "pr merge"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_WT" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_CI_COMMIT=1 \
    run_mog 25 "11k1e: commit made during the CI watch → exit 25"
assert_gh_lacks "11k1e: no merge attempted" "pr merge"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
git -C "$P_WT" commit -q --allow-empty -m "unpushed after the GO head"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_NO_CWD_PR=1 \
    run_mog 25 "11k1f: --go from the primary, PR worktree ahead → exit 25" -- --go "/nonexistent/go/77.$P_SHA"
assert_gh_has "11k1f: the PR came from the GO name" "pr view 77 --json state,url,number,"
assert_gh_lacks "11k1f: no merge attempted" "pr merge"
assert_audit_has "11k1f: refusal audited" "REFUSED reason=local-commits-not-in-pr ahead=1"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
wl_bin=$(mktemp -d "${TMPDIR:-/tmp}/mog-wl-bin.XXXXXX") || wl_bin=""
if [ -z "$wl_bin" ] || [ ! -d "$wl_bin" ]; then
    fail "11k1g: setup: no scratch dir for the git shim"
else
    printf "#!/usr/bin/env bash\n[ \"\$1 \$2\" != \"worktree list\" ] || exit 1\nexec %q \"\$@\"\n" "$(command -v git)" > "$wl_bin/git"
    chmod +x "$wl_bin/git"
    MOG_PATH_BASE="$wl_bin:$PATH" MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_NO_CWD_PR=1 \
        run_mog 25 "11k1g: worktree listing fails → exit 25" -- --go "/nonexistent/go/77.$P_SHA"
    assert_gh_lacks "11k1g: no merge attempted" "pr merge"
    assert_err_has "11k1g: stderr names the failed listing" "cannot list this checkout's worktrees"
    rm -rf "$wl_bin"
fi

case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        PWSH=$(command -v pwsh || command -v powershell || true)
        if [ -z "$PWSH" ]; then
            echo "  SKIP: no pwsh/powershell on PATH — ACME-2227 in-use-worktree case needs a native Windows holder"
        else
            read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
            ready="$P_WT.mog-test-ready"
            ready_win=$(cygpath -m "$ready" 2>/dev/null || printf '%s' "$ready")
            rm -f "$ready"
            ( cd "$P_WT" && "$PWSH" -NoProfile -Command "New-Item -ItemType File '$ready_win' | Out-Null; Start-Sleep 30" ) &
            HOLDER=$!
            tries=0
            while [ ! -f "$ready" ] && [ "$tries" -lt 100 ]; do
                sleep 0.1
                tries=$((tries + 1))
            done
            if [ ! -f "$ready" ]; then
                fail "11k2: the pwsh holder never signaled ready — cannot exercise the in-use case"
            else
                MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                    run_mog 0 "merged + in-use worktree -> skipped, exit 0"
                if [ -d "$P_WT" ]; then pass; else fail "11k2: in-use worktree directory is gone"; fi
                if [ -e "$P_WT/.git" ]; then pass; else fail "11k2: in-use worktree's .git is gone (gutted)"; fi
                if [ -f "$P_WT/work.txt" ] && grep -qF "feat/mog-prune" "$P_WT/work.txt"; then
                    pass
                else
                    fail "11k2: in-use worktree's work.txt did not survive (the pre-fix wreck)"
                fi
                if wt_list_has "$P_REPO" "$P_WT"; then
                    pass
                else
                    fail "11k2: in-use worktree's 'git worktree list' row is gone"
                fi
                if prune_branch_gone "$P_REPO"; then fail "11k2: branch deleted despite an in-use worktree"; else pass; fi
                assert_audit_has "11k2: audit records the in-use skip" "prune=in-use-skipped"
                if [ -e "$P_WT.worktree-inuse-probe" ]; then
                    fail "11k2: a stranded .worktree-inuse-probe directory was left behind"
                else
                    pass
                fi
            fi
            kill "$HOLDER" 2>/dev/null
            wait "$HOLDER" 2>/dev/null
        fi
        ;;
    *)
        echo "  SKIP: not Windows — a live process's cwd blocks neither rename nor rmdir on POSIX, so the in-use case is not constructible here"
        ;;
esac

case "$(uname -s)" in
    Linux*)
        SUITE_HOLDER_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mog-2517-holder.XXXXXX")
        if [ -z "$SUITE_HOLDER_DIR" ] || [ ! -d "$SUITE_HOLDER_DIR" ]; then
            fail "11k4-11k9: mktemp -d produced no holder sandbox — refusing to build fixture paths on an empty root"
            exit 1
        fi
        cat > "$SUITE_HOLDER_DIR/run-shell-tests.sh" <<'SHEOF'
#!/usr/bin/env bash
# $1 = ready marker. Touch it (proving this process reached execution — a
# holder that never ran would make every assertion below vacuous), then idle
# until the marker is removed. Self-bounded at ~60s so a failing case can never
# strand this process on the box.
touch "$1"
n=0
while [ -e "$1" ] && [ "$n" -lt 300 ]; do sleep 0.2; n=$((n + 1)); done
SHEOF
        cat > "$SUITE_HOLDER_DIR/sleeper.sh" <<'SHEOF'
#!/usr/bin/env bash
exec 3<> "$1.idle"
printf ready > "$1"
n=0
while [ -e "$1" ] && [ "$n" -lt 60 ]; do read -r -t 1 -u 3 _idle || :; n=$((n + 1)); done
SHEOF

        start_suite_holder() {
            local hcwd="$1" hscript="$2"; shift 2
            HOLDER_READY="$SUITE_HOLDER_DIR/ready.$$.$RANDOM"
            rm -f "$HOLDER_READY" "$HOLDER_READY.idle"
            mkfifo "$HOLDER_READY.idle" || return 1
            bash -c 'cd "$1" || exit 1; s="$2"; shift 2; exec bash "$s" "$@"' \
                _ "$hcwd" "$hscript" "$HOLDER_READY" "$@" &
            HOLDER_PID=$!
            local tries=0
            while [ ! -f "$HOLDER_READY" ] && [ "$tries" -lt 100 ]; do
                sleep 0.1
                tries=$((tries + 1))
            done
            [ -f "$HOLDER_READY" ]
        }
        stop_suite_holder() {
            rm -f "$HOLDER_READY"
            kill "$HOLDER_PID" 2>/dev/null
            wait "$HOLDER_PID" 2>/dev/null
            rm -f "$HOLDER_READY.idle"
        }

        RANDOM=5599
        stale_ready="$SUITE_HOLDER_DIR/ready.$$.$RANDOM"
        if ! mkfifo "$stale_ready.idle"; then
            fail "11k0: could not create the stale fixture $stale_ready.idle"
        else
            RANDOM=5599
            if start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/sleeper.sh"; then
                pass
            else
                fail "11k0: start_suite_holder failed on a stale $stale_ready.idle left by an earlier holder"
            fi
            stop_suite_holder
            if [ -e "$stale_ready.idle" ]; then
                fail "11k0: stop_suite_holder left $stale_ready.idle behind"
                rm -f "$stale_ready.idle"
            else
                pass
            fi
        fi

        run_mog_as_descendant() {
            local ancestor_cwd="$1" mog_cwd="$2" mog_script="$3"; shift 3
            (
                cd "$ancestor_cwd" || exit 1
                bash -c 'cd "$1" || exit 1; shift; exec bash "$@"' _ "$mog_cwd" "$mog_script" "$@" &
                local child=$!
                wait "$child"
            )
        }

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        if ! start_suite_holder "$P_WT" "$SUITE_HOLDER_DIR/run-shell-tests.sh"; then
            fail "11k4: the suite holder never signaled ready — cannot exercise the live-run case"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + live suite run inside the worktree -> kept, exit 0"
            assert_audit_has "11k4: audit records the live-run refusal" "prune=suite-running-kept"
            if [ -d "$P_WT" ]; then pass; else fail "11k4: worktree with a live suite run was removed"; fi
            if [ -e "$P_WT/.git" ]; then pass; else fail "11k4: worktree's .git is gone (gutted)"; fi
            if [ -f "$P_WT/work.txt" ]; then pass; else fail "11k4: worktree contents did not survive"; fi
            if wt_list_has "$P_REPO" "$P_WT"; then pass; else fail "11k4: worktree's 'git worktree list' row is gone"; fi
            if prune_branch_gone "$P_REPO"; then fail "11k4: branch deleted despite a kept worktree"; else pass; fi
            case "$LAST_ERR" in
                *"is running a shell-test suite"*"$HOLDER_PID"*) pass ;;
                *) fail "11k4: the refusal message does not name the holding pid $HOLDER_PID (got: ${LAST_ERR:-<none>})" ;;
            esac
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        if ! start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/run-shell-tests.sh"; then
            fail "11k5: the suite holder never signaled ready — control not established"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + unrelated suite run elsewhere -> pruned, exit 0"
            assert_audit_has "11k5: an unrelated run does not block the prune" "prune=removed branch=deleted"
            if [ -d "$P_WT" ]; then fail "11k5: worktree survived despite no run inside it"; else pass; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        if ! start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "$P_WT/scripts"; then
            fail "11k6: the suite holder never signaled ready — cannot exercise the argv-match case"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run whose argv names the worktree -> kept, exit 0"
            assert_audit_has "11k6: audit records the argv-match refusal" "prune=suite-running-kept"
            if [ -d "$P_WT" ]; then pass; else fail "11k6: worktree named by a live runner's argv was removed"; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        if ! start_suite_holder "$P_WT" "$SUITE_HOLDER_DIR/sleeper.sh"; then
            fail "11k7: the sleeper never signaled ready — control not established"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a FOREIGN non-runner process inside the worktree -> kept, exit 0"
            assert_audit_has "11k7: a foreign non-runner process now blocks the prune" "prune=in-use-confirmed"
            if [ -d "$P_WT" ]; then pass; else fail "11k7: worktree was pruned despite a foreign holder cwd'd inside it"; fi
            case "$LAST_ERR" in
                *"Process $HOLDER_PID has its working directory"*) pass ;;
                *) fail "11k7: the WARN does not name the holding pid $HOLDER_PID (got: ${LAST_ERR:-<none>})" ;;
            esac
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        if ! start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "${P_WT}-sibling/scripts"; then
            fail "11k8: the suite holder never signaled ready — control not established"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run naming a PREFIX-SHARING sibling -> pruned, exit 0"
            assert_audit_has "11k8: a prefix-sharing sibling does not block the prune" "prune=removed branch=deleted"
            if [ -d "$P_WT" ]; then fail "11k8: worktree retained for a run that named only a sibling path"; else pass; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        if ! start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "/backup${P_WT}/scripts"; then
            fail "11k10: the suite holder never signaled ready — control not established"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run naming a path that merely ENDS with ours -> pruned, exit 0"
            assert_audit_has "11k10: a path ending with ours does not block the prune" "prune=removed branch=deleted"
            if [ -d "$P_WT" ]; then fail "11k10: worktree retained for a run that named only a superstring path"; else pass; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        if ! start_suite_holder "$SUITE_HOLDER_DIR" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "unrelated $P_WT"; then
            fail "11k11: the suite holder never signaled ready — control not established"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run whose ONE argument merely embeds our path -> pruned, exit 0"
            assert_audit_has "11k11: an embedded-space argument is not an argv element equal to our path" "prune=removed branch=deleted"
            if [ -d "$P_WT" ]; then fail "11k11: worktree retained for a single argument that merely embeds its path"; else pass; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        P_PARENT=$(cd "$P_WT/.." && pwd)
        P_BASE=${P_WT##*/}
        if ! start_suite_holder "$P_PARENT" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "$P_BASE/scripts"; then
            fail "11k12: the suite holder never signaled ready — cannot exercise the relative-argv case"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run naming the tree RELATIVELY from outside it -> kept, exit 0"
            assert_audit_has "11k12: a relative argv path resolves against the runner's cwd" "prune=suite-running-kept"
            if [ -d "$P_WT" ]; then pass; else fail "11k12: worktree removed under a runner that named it relatively"; fi
            if [ -f "$P_WT/work.txt" ]; then pass; else fail "11k12: worktree contents did not survive"; fi
        fi
        stop_suite_holder

        read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
        P_WT=$(cd "$P_WT" && pwd)
        P_BASE=${P_WT##*/}
        if ! start_suite_holder "$P_REPO" "$SUITE_HOLDER_DIR/run-shell-tests.sh" "../$P_BASE/scripts"; then
            fail "11k13: the suite holder never signaled ready — cannot exercise the dotted-path case"
        else
            pass
            MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                run_mog 0 "merged + a run reaching the tree through ../ -> kept, exit 0"
            assert_audit_has "11k13: a dotted relative path is canonicalized before comparing" "prune=suite-running-kept"
            if [ -d "$P_WT" ]; then pass; else fail "11k13: worktree removed under a runner that named it through ../"; fi
            if [ -f "$P_WT/work.txt" ]; then pass; else fail "11k13: worktree contents did not survive"; fi
        fi
        stop_suite_holder

        TAIL_BIN=$(command -v tail 2>/dev/null || true)
        if [ -z "$TAIL_BIN" ]; then
            echo "  SKIP: no tail on PATH — 11k9 needs a real non-shell binary as its holder"
        else
            read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
            stand_in_program "$TAIL_BIN" "$SUITE_HOLDER_DIR/vim"
            HOLDER_READY="$SUITE_HOLDER_DIR/unused-11k9"
            bash -c 'cd "$1" || exit 1; shift; exec "$@"' _ "$P_WT" \
                "$SUITE_HOLDER_DIR/vim" -f "$SUITE_HOLDER_DIR/run-shell-tests.sh" &
            HOLDER_PID=$!
            tries=0
            holder_cwd=""
            holder_cmd=""
            while [ "$tries" -lt 100 ]; do
                holder_cmd=$(tr '\0' ' ' < "/proc/$HOLDER_PID/cmdline" 2>/dev/null || printf '')
                holder_cwd=$(readlink -f "/proc/$HOLDER_PID/cwd" 2>/dev/null || printf '')
                case "$holder_cmd" in
                    "$SUITE_HOLDER_DIR/vim "*run-shell-tests.sh*) [ -n "$holder_cwd" ] && break ;;
                esac
                sleep 0.1
                tries=$((tries + 1))
            done
            case "$holder_cmd" in
                "$SUITE_HOLDER_DIR/vim "*run-shell-tests.sh*) holder_named=1 ;;
                *) holder_named=0 ;;
            esac
            if [ "$holder_named" -ne 1 ] || [ "$holder_cwd" != "$(cd "$P_WT" && pwd -P)" ]; then
                fail "11k9: the editor-shaped holder never reached the state under test (cmd='$holder_cmd' cwd='$holder_cwd')"
            else
                pass
                MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                    run_mog 0 "merged + a FOREIGN process NAMING a runner -> kept, exit 0"
                assert_audit_has "11k9: a foreign holder blocks the prune regardless of naming a runner" "prune=in-use-confirmed"
                if [ -d "$P_WT" ]; then pass; else fail "11k9: worktree was pruned despite a foreign holder cwd'd inside it"; fi
                case "$LAST_ERR" in
                    *"Process $HOLDER_PID has its working directory"*) pass ;;
                    *) fail "11k9: the WARN does not name the holding pid $HOLDER_PID (got: ${LAST_ERR:-<none>})" ;;
                esac
            fi
            stop_suite_holder
        fi

        read -r OA_REPO OA_WT OA_SHA <<< "$(mk_prune_fixture)"
        oa_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-2602-oa.XXXXXX")
        if [ -z "$oa_tmp" ] || [ ! -d "$oa_tmp" ]; then
            fail "11k14 setup: mktemp -d produced no run sandbox — refusing to build fixture paths on an empty root"
        else
            oa_gh="$oa_tmp/gh.log"; : > "$oa_gh"
            oa_clear="$oa_tmp/clear.log"; : > "$oa_clear"
            oa_audit="$oa_tmp/audit.log"
            mog_build_fixture "$oa_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
            GH_LOG="$oa_gh" CLEAR_LOG="$oa_clear" MERGE_ON_GREEN_LOG="$oa_audit" PATH="$oa_tmp/bin:$PATH" \
                  MERGE_ON_GREEN_SLEEP_CMD=: CR_APP="" STUB_SHA="$OA_SHA" STUB_HEAD_BRANCH="feat/mog-prune" ARMAUTOMERGE=1 \
                  HIMMEL_REPO="$oa_tmp" \
                  run_mog_as_descendant "$OA_WT" "$OA_REPO" "$oa_tmp/scripts/handover/merge-on-green.sh" \
                  >/dev/null 2>"$oa_tmp/err"
            oa_rc=$?
            LAST_GH_LOG="$oa_gh"; LAST_AUDIT="$oa_audit"; LAST_CLEAR_LOG="$oa_clear"; LAST_ERR=$(cat "$oa_tmp/err" 2>/dev/null)
            if [ "$oa_rc" -eq 0 ]; then
                pass "11k14: merge-on-green exits 0 with an ANCESTOR holding the tree"
            else
                fail "11k14: expected exit 0, got $oa_rc (err: ${LAST_ERR:-<none>})"
            fi
            assert_audit_has "11k14: the prune proceeds when the holder is the caller's own ancestry" "prune=removed branch=deleted"
            if [ -d "$OA_WT" ]; then fail "11k14: worktree survived despite the holder being the caller's own ancestor"; else pass; fi
            rm -rf "$oa_tmp"
        fi

        # shellcheck disable=SC2016  # literal match/replacement against
        rc1_check_line='                    case "$inuse_ancestry" in'
        rc1_neutered_check='                    case "" in'
        rc1_mutant_dir=$(mktemp -d "${TMPDIR:-/tmp}/mog-2602-rc1-mutant.XXXXXX")
        if [ -z "$rc1_mutant_dir" ] || [ ! -d "$rc1_mutant_dir" ]; then
            fail "RC-1 setup: mktemp -d produced no mutant-build sandbox — refusing to build fixture paths on an empty root"
        else
            rc1_wt_inuse_mutant="$rc1_mutant_dir/worktree-inuse.mutant.sh"
            awk -v line="$rc1_check_line" -v repl="$rc1_neutered_check" \
                '$0==line{print repl; next}{print}' "$SCRIPT_DIR/../lib/worktree-inuse.sh" > "$rc1_wt_inuse_mutant"
            rc1_pre=$(grep -Fc -- "$rc1_check_line" "$SCRIPT_DIR/../lib/worktree-inuse.sh")
            rc1_post=$(grep -Fc -- "$rc1_check_line" "$rc1_wt_inuse_mutant")
            rc1_diff=$(diff "$SCRIPT_DIR/../lib/worktree-inuse.sh" "$rc1_wt_inuse_mutant" | grep -c '^[<>]')
            if [ "$rc1_pre" -eq 1 ] && [ "$rc1_post" -eq 0 ] && [ "$rc1_diff" -eq 2 ]; then
                read -r RC1A_REPO RC1A_WT RC1A_SHA <<< "$(mk_prune_fixture)"
                rc1a_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-2602-rc1a.XXXXXX")
                if [ -z "$rc1a_tmp" ] || [ ! -d "$rc1a_tmp" ]; then
                    fail "RC-1 row-1 setup: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
                else
                    rc1a_gh="$rc1a_tmp/gh.log"; : > "$rc1a_gh"
                    rc1a_clear="$rc1a_tmp/clear.log"; : > "$rc1a_clear"
                    rc1a_audit="$rc1a_tmp/audit.log"
                    WT_INUSE_SRC="$rc1_wt_inuse_mutant" mog_build_fixture "$rc1a_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
                    GH_LOG="$rc1a_gh" CLEAR_LOG="$rc1a_clear" MERGE_ON_GREEN_LOG="$rc1a_audit" PATH="$rc1a_tmp/bin:$PATH" \
                          MERGE_ON_GREEN_SLEEP_CMD=: CR_APP="" STUB_SHA="$RC1A_SHA" STUB_HEAD_BRANCH="feat/mog-prune" ARMAUTOMERGE=1 \
                          HIMMEL_REPO="$rc1a_tmp" \
                          run_mog_as_descendant "$RC1A_WT" "$RC1A_REPO" "$rc1a_tmp/scripts/handover/merge-on-green.sh" \
                          >/dev/null 2>"$rc1a_tmp/err"
                    rc1a_rc=$?
                    rc1a_prune=$(grep -o 'prune=[^ ]*' "$rc1a_audit" 2>/dev/null | head -n1)
                    rc1a_wt=absent; [ -d "$RC1A_WT" ] && rc1a_wt=present
                    rc1a_observed="$rc1a_prune wt=$rc1a_wt"
                    if [ "$rc1a_rc" -ne 0 ]; then
                        fail "RC-1 row-1 (own-ancestry): the mutant CRASHED (rc=$rc1a_rc, expected 0) -- proves nothing (err: $(cat "$rc1a_tmp/err" 2>/dev/null))"
                    elif [ -z "$rc1a_prune" ]; then
                        fail "RC-1 row-1 (own-ancestry): the mutant produced no prune= token -- proves nothing"
                    elif [ "$rc1a_observed" = "prune=in-use-confirmed wt=present" ]; then
                        pass "RC-1 row-1 (own-ancestry) RED confirmed: with the ancestry exclusion disabled the caller's own ancestor is wrongly treated as a foreign holder ($rc1a_observed; the real script produces prune=removed wt=absent) -- 11k14's exclusion is load-bearing, not vacuously true"
                    elif [ "$rc1a_observed" = "prune=removed wt=absent" ]; then
                        fail "RC-1 row-1 (own-ancestry): the mutant reproduced the CORRECT value ($rc1a_observed) -- this mutation is not exercising the ancestry exclusion at all"
                    else
                        fail "RC-1 row-1 (own-ancestry): the mutant produced an UNPREDICTED value ($rc1a_observed) -- neither the correct nor the predicted-wrong outcome"
                    fi
                    rm -rf "$rc1a_tmp"
                fi

                read -r RC1B_REPO RC1B_WT RC1B_SHA <<< "$(mk_prune_fixture)"
                if ! start_suite_holder "$RC1B_WT" "$SUITE_HOLDER_DIR/sleeper.sh"; then
                    fail "RC-1 row-2 setup: the sleeper never signaled ready — control not established"
                else
                    pass
                    WT_INUSE_SRC="$rc1_wt_inuse_mutant" MOG_CWD="$RC1B_REPO" STUB_SHA="$RC1B_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
                        run_mog 0 "RC-1 row-2 (foreign holder) under the ancestry-exclusion mutant -> still kept, exit 0"
                    if grep -qF "prune=in-use-confirmed" "$LAST_AUDIT" 2>/dev/null; then
                        pass "RC-1 row-2 (foreign holder): the mutation does NOT flip a foreign holder's outcome -- isolated to the ancestry exclusion"
                    else
                        fail "RC-1 row-2 (foreign holder): expected prune=in-use-confirmed (unchanged from the real script) but got a different outcome -- the mutation is not isolated to the ancestry exclusion (audit: $(cat "$LAST_AUDIT" 2>/dev/null))"
                    fi
                fi
                stop_suite_holder
            else
                fail "RC-1 setup: mutation of the ancestry-exclusion check was not reproduced cleanly (pre=$rc1_pre post=$rc1_post diff_lines=$rc1_diff)"
            fi
            rm -rf "$rc1_mutant_dir"
        fi

        rm -rf "$SUITE_HOLDER_DIR"
        ;;
    *)
        echo "  SKIP: not Linux — the live-suite-run detector reads /proc/<pid>/cwd, which exists nowhere else"
        ;;
esac

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
REAL_GIT=$(command -v git)
P_REPO_NORM=$(cd "$P_REPO" && pwd -P)
P_WT_NORM=$(cd "$P_WT" && pwd -P)
shimdir=$(mktemp -d "${TMPDIR:-/tmp}/mog-gitshim.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
cat > "$shimdir/git" <<GITSHIM
#!/usr/bin/env bash
REAL_GIT="$REAL_GIT"
P_REPO_NORM="$P_REPO_NORM"
P_WT_NORM="$P_WT_NORM"
if [ "\$1" = "-C" ] && [ "\$5" = "worktree" ] && [ "\$6" = "remove" ]; then
    c2=\$(cd "\$2" 2>/dev/null && pwd -P) || c2="\$2"
    c5=\$(cd "\$7" 2>/dev/null && pwd -P) || c5="\$7"
    if [ "\$c2" = "\$P_REPO_NORM" ] && [ "\$c5" = "\$P_WT_NORM" ]; then
        # Reproduce the MEASURED wreck: contents + .git gone,
        # admin row pruned away, empty directory left, non-zero exit.
        rm -rf "\$P_WT_NORM"
        "\$REAL_GIT" -C "\$P_REPO_NORM" worktree prune >/dev/null 2>&1
        mkdir -p "\$P_WT_NORM"
        exit 1
    fi
fi
exec "\$REAL_GIT" "\$@"
GITSHIM
chmod +x "$shimdir/git"
PATH="$shimdir:$PATH" MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "merged but remove fails partway -> reported gutted, exit 0"
assert_audit_has "11k3: audit records the gutted outcome" "prune=gutted"
assert_err_has "11k3: operator message says FAILED PARTWAY" "FAILED PARTWAY"
assert_err_has "11k3: operator message says GUTTED" "GUTTED"
if prune_branch_gone "$P_REPO"; then fail "11k3: branch deleted despite a gutted (unverified) tree"; else pass; fi

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mk_marker "$P_REPO" "feat/mog-prune"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "marker present → cleared via clear-review-marker.sh, exit 0"
assert_clear_has "11L: the chokepoint was invoked for the merged branch" "feat/mog-prune"
assert_audit_has "11L: audit records the marker outcome" "marker=cleared"
clear_ln=$(grep -n '^clear-cr-marker ' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
merge_ln=$(grep -n '^pr merge ' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
if [ -n "$clear_ln" ] && [ -n "$merge_ln" ] && [ "$clear_ln" -lt "$merge_ln" ]; then
    pass
else
    fail "11L: the marker clear must precede the merge (clear@${clear_ln:-none} merge@${merge_ln:-none})"
fi
wt_real="$(cd "$(dirname "$P_WT")" && pwd -P)/$(basename "$P_WT")"
if [ "$(cat "$LAST_CLEAR_LOG.cwd" 2>/dev/null)" = "$wt_real" ]; then
    pass
else
    fail "11L-wt: the clearer must run in the branch's worktree ($wt_real), ran in: $(cat "$LAST_CLEAR_LOG.cwd" 2>/dev/null || echo none)"
fi

mk_prune_fixture_quoted; P_REPO="$QP_REPO"; P_WT="$QP_WT"; P_SHA="$QP_SHA"
mk_marker "$P_REPO" "feat/mog-prune-q"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune-q" \
    run_mog 0 "11L-q: quoted worktree path -> marker still cleared via clear-review-marker.sh"
assert_clear_has "11L-q: the chokepoint was invoked for the merged branch" "feat/mog-prune-q"
assert_audit_has "11L-q: audit records the marker outcome" "marker=cleared"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mk_marker "$P_REPO" "feat/mog-prune"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_CLEAR_RC=14 \
    run_mog 0 "marker clear refused → merge still exit 0"
assert_audit_has "11m: audit records the clear failure" "marker=clear-rc=14"
assert_audit_has "11m: the merge is still recorded as MERGED" "MERGED repo="

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "no marker → nothing to clear, exit 0"
assert_clear_not_invoked "11n: no marker means no chokepoint call"
assert_audit_has "11n: audit records the absent marker" "marker=absent"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mk_marker "$P_REPO" "feat/mog-prune"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "dry-run does not clear the marker" -- --dry-run
assert_clear_not_invoked "11o: dry-run leaves the chokepoint uninvoked"
if [ -f "$P_REPO/.git/cr-pending/feat/mog-prune" ]; then pass; else fail "11o: dry-run removed the marker file"; fi

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
git -C "$P_REPO" worktree remove --force "$P_WT" >/dev/null 2>&1
mk_marker "$P_REPO" "feat/mog-prune"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
    run_mog 0 "marker present, branch in no worktree: merge still exit 0"
assert_clear_not_invoked "11o-nowt: no worktree means no chokepoint call"
assert_audit_has "11o-nowt: audit records no-worktree" "marker=no-worktree"
case "$LAST_ERR" in
    *"from the worktree where feat/mog-prune is checked out"*) pass ;;
    *) fail "11o-nowt: stderr must name the fix, got: $LAST_ERR" ;;
esac

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_NUM=77 \
    run_mog 0 "11p: no after-report SUMMARY yet -> pending marker written"
if [ -f "$P_REPO/.git/after-report-pending/feat/mog-prune" ]; then
    pass
else
    fail "11p: after-report-pending marker file was not written"
fi
assert_audit_has "11p: audit records the pending after-report" "after-report=pending"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
mkdir -p "$P_REPO/.git/after-report-pending/feat"
printf 'stale\n' > "$P_REPO/.git/after-report-pending/feat/mog-prune"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_NUM=77 \
    STUB_AFTER_REPORT_SUMMARIES=1 run_mog 0 "11q: after-report already posted -> no pending marker"
if [ -f "$P_REPO/.git/after-report-pending/feat/mog-prune" ]; then
    fail "11q: a stale after-report-pending marker was not cleared"
else
    pass
fi
assert_audit_has "11q: audit records the posted after-report" "after-report=posted"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" STUB_NUM=77 STUB_GH_HINT=1 \
    run_mog 0 "11q2: a gh notice on stderr after the PR read -> merged, exit 0"
assert_audit_has "11q2: the head branch was pruned" "prune=removed branch=deleted"
assert_audit_lacks "11q2: the prune did not look for a mangled branch" "prune=not-found"
if prune_branch_gone "$P_REPO"; then pass; else fail "11q2: the merged head branch was not deleted"; fi
if [ -f "$P_REPO/.git/after-report-pending/feat/mog-prune" ]; then
    pass
else
    fail "11q2: after-report-pending marker was not written at the head branch's name"
fi
assert_audit_has "11q2: audit records the pending after-report" "after-report=pending cr="
assert_audit_lacks "11q2: the marker write did not fail" "pending-unrecorded"
assert_audit_lacks "11q2: no gh notice text in the audit" "hint:"

STUB_STATE_FAIL=hint-only STUB_GH_HINT=1 run_mog 13 "11q3: gh exits 1 with only a hint on stderr -> exit 13, not a no-op"
assert_audit_has "11q3: the failed read is a refusal" "REFUSED reason=pr-query-failed"
assert_gh_lacks "11q3: no merge attempted" "pr merge"
assert_err_has "11q3: the refusal carries gh's stderr" "gh event listen"

STUB_NO_PR=1 STUB_GH_HINT=1 run_mog 0 "11q4: no PR plus a gh notice -> exit 0 nothing-to-merge"
assert_audit_has "11q4: audited as a no-op" "NOOP reason=no-open-pr"
assert_gh_lacks "11q4: no merge attempted" "pr merge"

MOG_ANCHOR_GIT=1 STUB_NUM=77 run_mog 0 "11r: a confirmed merge records the PR's CR threads"
assert_recorder_has "11r: the recorder gets the PR number and --repo" "77 --repo "
assert_audit_has "11r: audit records the recorder result" "cr-threads=ok"
GH_CMD=evil-gh CR_LEDGER=/nonexistent/ledger.jsonl CR_RECORDER_SLEEP_CMD=evil-sleep CR_RECORDER_MAX_WAIT=999 \
    CR_RECORDER_GH_TOKENS=evil-token CR_RECORDER_FLOOR=1 CR_RECORDER_LIST_CAP=1 CR_RECORDER_REPO=evil/repo \
    MOG_ANCHOR_GIT=1 STUB_NUM=77 run_mog 0 "11s: the recorder runs with the gate's own env, not the caller's"
if grep -qE '^GH_CMD=unset LEDGER=.+/\.git/cr-critic-scores\.jsonl WAIT=0 SLEEP=unset TOKENS=unset FLOOR=unset CAP=unset REPO=unset$' "$LAST_TMP/recorder.env" 2>/dev/null; then
    pass
else
    fail "11s: recorder env was not scrubbed (got: $(cat "$LAST_TMP/recorder.env" 2>/dev/null))"
fi
MOG_ANCHOR_GIT=1 STUB_NUM=77 STUB_RECORDER_RC=3 run_mog 0 "11t: a failing recorder never fails the merge"
assert_audit_has "11t: audit records the failed recorder" "cr-threads=failed"
assert_audit_has "11t: the merge is still recorded as MERGED" "MERGED repo="
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
    mog_t0=$SECONDS
    MOG_ANCHOR_GIT=1 STUB_NUM=77 STUB_RECORDER_SLEEP=40 MOG_CR_THREADS_SECS=2 run_mog 0 "11u: a hung recorder cannot hold the merge"
    if [ $((SECONDS - mog_t0)) -lt 30 ]; then pass; else fail "11u: the merge waited $((SECONDS - mog_t0))s on a hung recorder"; fi
    assert_audit_has "11u: a timed-out recorder reads as failed" "cr-threads=failed"
else
    echo "SKIP 11u: this host has neither timeout nor gtimeout, so the hung-recorder bound cannot be exercised"
fi
mog_nt_farm=$(mktemp -d "${TMPDIR:-/tmp}/mog-nt.XXXXXX") || mog_nt_farm=""
if [ -z "$mog_nt_farm" ] || [ ! -d "$mog_nt_farm" ]; then
    fail "11y: setup: no scratch dir for the no-timeout PATH"
else
    IFS=: read -r -a mog_nt_path <<< "$PATH"
    for mog_nt_d in "${mog_nt_path[@]}"; do
        case "$mog_nt_d" in /*) [ -d "$mog_nt_d" ] && { ln -s "$mog_nt_d"/* "$mog_nt_farm"/ 2>/dev/null || true; } ;; esac
    done
    rm -f "$mog_nt_farm/timeout" "$mog_nt_farm/gtimeout"
    MOG_PATH_BASE="$mog_nt_farm" MOG_ANCHOR_GIT=1 STUB_NUM=77 run_mog 0 "11y: no timeout binary never fails the merge"
    assert_audit_has "11y: audit records the missing timeout" "cr-threads=no-timeout"
    assert_recorder_not_called "11y: no timeout binary, no recorder call"
    rm -rf "$mog_nt_farm"
fi
MOG_NO_RECORDER=1 MOG_ANCHOR_GIT=1 STUB_NUM=77 run_mog 0 "11v: a missing recorder never fails the merge"
assert_audit_has "11v: audit records the missing recorder" "cr-threads=no-recorder"
STUB_NUM=77 run_mog 0 "11w: an anchor with no git ledger runs no recorder"
assert_audit_has "11w: audit records the missing ledger" "cr-threads=no-ledger"
assert_recorder_not_called "11w: no ledger, no recorder call"
run_mog 0 "11x: a dry run records no threads" -- --dry-run
assert_recorder_not_called "11x: dry-run never calls the recorder"

fw_root="$MOG_SUITE_TMP/fw-root"
mkdir -p "$fw_root/zed/himmel"
fw_add() {
    bash "$SCRIPT_DIR/chief-kit/owe.sh" add --bucket "$fw_root/zed/himmel" --chief Z --kind step --text waits \
        --metadata "{\"ticket\":\"$1\",\"head\":\"399a44b1\",\"waits_for\":\"merged:$2\",\"taker\":\"$3\"}" >/dev/null || fail "13815: setup row $1"
}
fw_reader() { mkdir -p "$1/scripts/state" && cp "$SCRIPT_DIR/../state/"*.mjs "$1/scripts/state/"; }
fw_run() { MOG_ANCHOR_SETUP=fw_reader HANDOVER_DIR="$fw_root" MOG_STDOUT="$fw_root/$1" STUB_PR_TITLE="$2" run_mog 0 "$3"; }
fw_add ACME-7 ACME-1 mcp:launch:1f
fw_add ACME-8 ACME-9 ""
fw_add ACME-6 ACME-1 ""
fw_run out 'fix(x): [ACME-1] stub title' "13815: a merge names the rows that wait for it"
if grep -qF 'free now: ACME-7 @399a44b1, taker mcp:launch:1f (row o1, waited for ACME-1' "$fw_root/out"; then pass; else fail "13815: the waiting row was not named: $(cat "$fw_root/out")"; fi
if grep -qF 'free now: ACME-6 @399a44b1, taker none (row o3' "$fw_root/out"; then pass; else fail "13815: a row without a taker did not say so"; fi
if grep -qF 'ACME-8' "$fw_root/out"; then fail "13815: a row waiting for another ticket was named"; else pass; fi
fw_run revert 'Revert "fix(x): [ACME-1] stub title"' "13815: a revert merges"
if grep -qF 'free now' "$fw_root/revert"; then fail "13815: a revert named rows as free"; else pass; fi
mkdir -p "$fw_root/zed/other"
echo 'not json' > "$fw_root/zed/other/owed.jsonl"
fw_run broken 'fix(x): [ACME-1] stub title' "13815: a broken second ledger does not change the merge"
if grep -qF 'zed/other/owed.jsonl could not be printed' <<<"$LAST_ERR" && grep -qF 'free now: ACME-7' "$fw_root/broken"; then pass; else fail "13815: the broken ledger was not said or hid the good one: $(cat "$fw_root/broken")"; fi
mkdir -p "$fw_root/abc/bad"
echo 'not json' > "$fw_root/abc/bad/owed.jsonl"
fw_run first 'fix(x): [ACME-1] stub title' "13815: a broken ledger read before the good one"
if grep -qF 'abc/bad/owed.jsonl could not be printed' <<<"$LAST_ERR" && grep -qF 'free now: ACME-7' "$fw_root/first"; then pass; else fail "13815: a broken ledger hid the one read after it: $(cat "$fw_root/first")"; fi
STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED fw_run failed 'fix(x): [ACME-1] stub title' "13815: gh fails but the pull request is merged"
if grep -qF 'free now: ACME-7' "$fw_root/failed"; then pass; else fail "13815: the merge gh reported as failed named no row: $(cat "$fw_root/failed")"; fi
fw_state=$(cd "$fw_root" && pwd -P)
fw_node() { HOME="$fw_state/home" HIMMEL_TMP_ROOT="$fw_state" HIMMEL_STATE_DB_DIR="$fw_state/state" node "$SCRIPT_DIR/../state/$1" "${@:2}" >/dev/null; }
mkdir -p "$fw_state/home" "$fw_state/lists"
echo '{"ledger":"ledger.jsonl"}' > "$fw_state/lists/work-import.json"
echo '{"id":"L1","what":"Piece L1","kind":"work","state":"waiting","owner":"builder-1","waits":"another change","wakes":"main:#77","next":"build it","where":"ACME-7","changed":"","ts":1768000000}' > "$fw_state/lists/ledger.jsonl"
echo '{"id":"L2","what":"Piece L2","kind":"work","state":"waiting","owner":"builder-1","waits":"another change","wakes":"main:#77 + date:2000-01-01 00:01","next":"build it","where":"ACME-7","changed":"","ts":1768000000}' >> "$fw_state/lists/ledger.jsonl"
{ fw_node himmel-state.mjs enable && fw_node import-work.mjs "$fw_state/lists"; } || fail "13815: setup of the imported list"
HOME="$fw_state/home" MOG_TS_DIR="$fw_state/ts" HIMMEL_TMP_ROOT="$fw_state" HIMMEL_STATE_DB_DIR="$fw_state/state" STUB_NWO=yotamleo-org/Himmel STUB_CWD_NWO=yotamleo-org/Himmel STUB_PRIVATE=false \
    fw_run imported 'fix(x): [ACME-1] stub title' "13815: a merge reads the imported list"
if grep -qF 'ALL L1 Piece L1' "$fw_root/imported"; then pass; else fail "13815: the imported wait was not named: $(cat "$fw_root/imported")"; fi
fw_clock() {
    fw_reader "$1" && printf '%s\n' '#!/bin/sh' \
        "[ \"\$1\" = '+%Y-%m-%d %H:%M' ] || exec $(command -v date) \"\$@\"" \
        "[ -e '$fw_root/asked' ] && echo '2000-01-01 00:02' || echo '2000-01-01 00:00'" > "$1/bin/date" && chmod +x "$1/bin/date"
}
printf ': > %q\n' "$fw_root/asked" > "$fw_root/asked.sh"
HOME="$fw_state/home" MOG_TS_DIR="$fw_state/ts-asked" HIMMEL_TMP_ROOT="$fw_state" HIMMEL_STATE_DB_DIR="$fw_state/state" STUB_NWO=yotamleo-org/Himmel STUB_CWD_NWO=yotamleo-org/Himmel STUB_PRIVATE=false \
    STUB_MERGE_HOOK="$fw_root/asked.sh" MOG_ANCHOR_SETUP=fw_clock HANDOVER_DIR="$fw_root" MOG_STDOUT="$fw_root/asked.out" STUB_PR_TITLE='fix(x): [ACME-1] stub title' \
    run_mog 0 "13815: the reader is given the time the merge was asked for"
if grep -qF 'ALL L1 Piece L1' "$fw_root/asked.out" && grep -qF 'PART L2 Piece L2' "$fw_root/asked.out" && [ -e "$fw_root/asked" ]; then pass; else fail "13815: a wait with a later date was judged at the report's time:$(cat "$fw_root/asked.out")"; fi

bo_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-bo.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
bo_row() { local f; for f in "$bo_root"/zed/*/bug-origin/"$1".md; do [ -f "$f" ] && { printf '%s' "$f"; return 0; }; done; return 0; }
bo_line=$'bug-origin: #10 test-gap \xe2\x80\x94 the first reason\nRemaining: the next slice'
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
    mkdir -p "$bo_root/cwd"
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" MOG_CWD="$bo_root/cwd" STUB_NUM=77 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-a: a merged PR with a bug-origin line merges"
    bo_file=$(bo_row 77)
    if [ -n "$bo_file" ] && grep -qF 'PR #77 bug-origin: #10 test-gap' "$bo_file" 2>/dev/null; then pass; else fail "11z-a: no ledger row for PR 77 under $bo_root"; fi
    assert_audit_has "11z-a: audit records the written row" "bug-origin=wrote"
    assert_gh_has "11z-a: the snapshot is one pinned pr view of the merged PR" "pr view 77 --repo owner/repo --json number,title,body,mergedAt,headRefName,headRefOid,mergeCommit"
    bo_sum=$(cksum < "$bo_file")
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" MOG_CWD="$bo_root/cwd" STUB_NUM=77 \
        STUB_PR_BODY=$'bug-origin: #11 design-gap \xe2\x80\x94 a later reason\nRemaining: x' run_mog 0 "11z-b: a second merge run of the same PR"
    if [ "$(cksum < "$bo_file")" = "$bo_sum" ]; then pass; else fail "11z-b: the first row changed"; fi
    assert_audit_has "11z-b: audit records the kept row" "bug-origin=kept"
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=78 run_mog 0 "11z-c: a merged PR without the line merges"
    if [ -z "$(bo_row 78)" ]; then pass; else fail "11z-c: a PR with no bug-origin line got a row"; fi
    assert_audit_has "11z-c: audit records that there was nothing to write" "bug-origin=none"
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=79 STUB_MERGE_FAIL=1 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-d: a merge gh reported as failed but found MERGED"
    if [ -n "$(bo_row 79)" ]; then pass; else fail "11z-d: the recovery path wrote no row"; fi
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=80 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-e: a dry run writes no row" -- --dry-run
    if [ -z "$(bo_row 80)" ]; then pass; else fail "11z-e: a dry run wrote a row"; fi
    assert_gh_lacks "11z-e: a dry run takes no snapshot" "mergedAt"
    bo_bad=$(mktemp -d "${TMPDIR:-/tmp}/mog-bo-bad.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
    : > "$bo_bad/zed"
    HANDOVER_DIR="$bo_bad" USER_SLUG=zed HANDOVER_REGISTRY="$bo_bad/none.json" STUB_NUM=81 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-f: a ledger that cannot be written never fails the merge"
    assert_audit_has "11z-f: audit records the failed write" "bug-origin=failed"
    assert_audit_has "11z-f: the merge is still recorded as MERGED" "MERGED repo="
    case "$LAST_ERR" in *"WARN bug-origin"*) pass ;; *) fail "11z-f: no WARN naming the failed write, got: $LAST_ERR" ;; esac
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=82 STUB_SNAPSHOT_FAIL=1 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-g: a snapshot gh cannot read never fails the merge"
    assert_audit_has "11z-g: audit records the failed snapshot" "bug-origin=failed"
    if [ -z "$(bo_row 82)" ]; then pass; else fail "11z-g: a row appeared without a snapshot"; fi
    HANDOVER_DIR="$bo_root/not-a-dir" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=83 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-h: a ledger root that is no directory never fails the merge"
    assert_audit_has "11z-h: audit records the refused ingest" "bug-origin=failed"
    rm -rf "$bo_bad"
    mog_t0=$SECONDS
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=84 STUB_SNAPSHOT_HANG=1 MOG_BUG_ORIGIN_SECS=2 \
        STUB_PR_BODY="$bo_line" run_mog 0 "11z-i: a hung snapshot read cannot hold the merge"
    if [ $((SECONDS - mog_t0)) -lt 30 ]; then pass; else fail "11z-i: the merge waited $((SECONDS - mog_t0))s on a hung gh"; fi
    assert_audit_has "11z-i: a timed-out snapshot reads as failed" "bug-origin=failed"
    mog_t0=$SECONDS
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=85 MOG_BO_REPORT=hang MOG_BUG_ORIGIN_SECS=2 \
        STUB_PR_BODY="$bo_line" run_mog 0 "11z-j: a hung ingest cannot hold the merge"
    if [ $((SECONDS - mog_t0)) -lt 30 ]; then pass; else fail "11z-j: the merge waited $((SECONDS - mog_t0))s on a hung ingest"; fi
    assert_audit_has "11z-j: a timed-out ingest reads as failed" "bug-origin=failed"
    bo_secs_row() {
        MOG_TIMEOUT_SHIM=1 MOG_BUG_ORIGIN_SECS="$1" STUB_NUM=89 run_mog 0 "11z-n: MOG_BUG_ORIGIN_SECS=$1 bounds gh at $2 s and the ingest at $3 s"
        if grep -q "^-k 5 $2 " "$LAST_TMP/timeout.log" 2>/dev/null && grep -q "^-k 10 $3 " "$LAST_TMP/timeout.log" 2>/dev/null; then pass
        else fail "11z-n: MOG_BUG_ORIGIN_SECS=$1 wanted gh $2 s and ingest $3 s, got: $(cat "$LAST_TMP/timeout.log" 2>/dev/null | cut -c1-40 | tr '\n' ';')"; fi
    }
    bo_secs_row 00 30 60
    bo_secs_row 0 30 60
    bo_secs_row 99999999999999999999 30 60
    bo_secs_row 045 30 60
    bo_secs_row 100 30 60
    bo_secs_row 45 30 45
    bo_secs_row 7 7 7
    bo_secs_row "" 30 60
    cr_secs_row() {
        MOG_ANCHOR_GIT=1 MOG_TIMEOUT_SHIM=1 MOG_CR_THREADS_SECS="$1" STUB_NUM=89 run_mog 0 "8948-$3: MOG_CR_THREADS_SECS=$1 bounds the recorder at $2 s"
        if grep -q "^-k 10 $2 " "$LAST_TMP/cr-timeout.log" 2>/dev/null; then pass
        else fail "8948-$3: MOG_CR_THREADS_SECS=$1 wanted the recorder bound $2 s, got: $(cut -c1-40 "$LAST_TMP/cr-timeout.log" 2>/dev/null | tr '\n' ';')"; fi
    }
    cr_secs_row 00 60 00
    cr_secs_row 99999999999999999999 60 20d
    cr_secs_row 045 60 045
    cr_secs_row 100 60 100
    cr_secs_row 45 45 45
    cr_secs_row 7 7 7
    mog_nt_farm=$(mktemp -d "${TMPDIR:-/tmp}/mog-nt.XXXXXX") || mog_nt_farm=""
    if [ -z "$mog_nt_farm" ] || [ ! -d "$mog_nt_farm" ]; then
        fail "11z-k: setup: no scratch dir for the no-timeout PATH"
    else
        IFS=: read -r -a mog_nt_path <<< "$PATH"
        for mog_nt_d in "${mog_nt_path[@]}"; do
            case "$mog_nt_d" in /*) [ -d "$mog_nt_d" ] && { ln -s "$mog_nt_d"/* "$mog_nt_farm"/ 2>/dev/null || true; } ;; esac
        done
        rm -f "$mog_nt_farm/timeout" "$mog_nt_farm/gtimeout"
        HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" MOG_PATH_BASE="$mog_nt_farm" STUB_NUM=86 \
            STUB_PR_BODY="$bo_line" run_mog 0 "11z-k: no timeout binary never fails the merge"
        assert_audit_has "11z-k: audit records the missing timeout" "bug-origin=no-timeout"
        if [ -z "$(bo_row 86)" ]; then pass; else fail "11z-k: a row was written with no timeout binary"; fi
        rm -rf "$mog_nt_farm"
    fi
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" MOG_BO_REPORT=none STUB_NUM=87 STUB_PR_BODY="$bo_line" \
        run_mog 0 "11z-l: a missing reporter never fails the merge"
    assert_audit_has "11z-l: audit records the missing reporter" "bug-origin=no-report"
    assert_gh_lacks "11z-l: no reporter, no snapshot" "mergedAt"
    HANDOVER_DIR="$bo_root" USER_SLUG=zed HANDOVER_REGISTRY="$bo_root/none.json" STUB_NUM=88 \
        STUB_PR_BODY=$'bug-origin: #10 no-such-class \xe2\x80\x94 a reason\nRemaining: x' run_mog 0 "11z-m: a malformed bug-origin line never fails the merge"
    assert_audit_has "11z-m: audit records the unparsed line" "bug-origin=unparsed"
    case "$LAST_ERR" in *"WARN bug-origin"*"#88"*) pass ;; *) fail "11z-m: no WARN naming PR 88, got: $LAST_ERR" ;; esac
    if [ -z "$(bo_row 88)" ]; then pass; else fail "11z-m: a malformed line got a row"; fi
else
    echo "SKIP 11z: this host has neither timeout nor gtimeout, so the bounded ingest is not run"
fi
rm -rf "$bo_root"

cf_setup() {
    local a="$1"
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    printf 'one\ntwo\n' > "$a/f.sh"
    $g -C "$a" add f.sh && $g -C "$a" commit -qm base && $g -C "$a" branch -M main && $g -C "$a" push -q origin main || return 1
    $g -C "$a" checkout -q -b feat && printf 'feat\ntwo\n' > "$a/f.sh" && $g -C "$a" commit -qam feat || return 1
    $g -C "$a" checkout -q main && printf 'main\ntwo\n' > "$a/f.sh" && $g -C "$a" commit -qam 'x (#12)' || return 1
    $g -C "$a" push -q origin main && $g -C "$a" fetch -q origin || return 1
    $g -C "$a" checkout -q feat && { $g -C "$a" merge -q main >/dev/null 2>&1 || true; }
    printf 'both\ntwo\n' > "$a/f.sh" && $g -C "$a" add f.sh && $g -C "$a" commit -qm 'merge main' || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
    $g -C "$a" push -q origin HEAD:refs/pull/77/head || return 1
    return 0
}
cf_clean_setup() {
    local a="$1"
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    printf 'one\n' > "$a/f.sh"
    $g -C "$a" add f.sh && $g -C "$a" commit -qm base && $g -C "$a" branch -M main && $g -C "$a" push -q origin main && $g -C "$a" fetch -q origin || return 1
    $g -C "$a" checkout -q -b feat && printf 'g\n' > "$a/g.sh" && $g -C "$a" add g.sh && $g -C "$a" commit -qm feat || return 1
    MOG_SETUP_SHA="$($g -C "$a" rev-parse HEAD)"
    return 0
}
cf_body=$'## Conflicts resolved\n- f.sh vs #12: kept both\n\nRemaining: x'
cf_title='fix(x): [ACME-9560] stub'
cf_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-cf.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
cf_row() { local f; for f in "$1"/zed/*/conflicts/"$2".jsonl; do [ -f "$f" ] && { printf '%s' "$f"; return 0; }; done; return 0; }
cf_doc() { printf '# doc\n\n## Results (newest at the bottom)\n- 09:00 LIVE start\n' > "$1"; }
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
    mkdir -p "$cf_root/a" "$cf_root/cfg"
    printf 'HANDOVER_DIR=%s\n' "$cf_root/a" > "$cf_root/cfg/himmel.conf.local"
    cf_run() { HANDOVER_DIR="${CF_HD:-$cf_root/a}" USER_SLUG=zed HANDOVER_REGISTRY="$cf_root/none.json" HIMMEL_CONFIG_DIR="$cf_root/cfg" MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP="${CF_SETUP-cf_setup}" STUB_PR_TITLE="$cf_title" run_mog "$@"; }
    cf_doc "$cf_root/doc-a"
    HIMMEL_CONSOLE_DOC="$cf_root/doc-a" STUB_NUM=77 STUB_PR_BODY="$cf_body" cf_run 0 "11za-a: a merged PR with a resolved conflict merges"
    cf_file=$(cf_row "$cf_root/a" 77)
    if [ -n "$cf_file" ] && grep -qF '"file": "f.sh"' "$cf_file" 2>/dev/null; then pass; else fail "11za-a: no ledger row for PR 77 under $cf_root/a"; fi
    assert_audit_has "11za-a: audit records the written row" "conflicts=wrote:1"
    cf_last=$(tail -n 1 "$cf_root/doc-a")
    case "$cf_last" in *'conflicts recorded for PR #77 (ACME-9560): f.sh vs #12 merged'*) pass ;; *) fail "11za-e: the doc's last line is: $cf_last" ;; esac
    mkdir -p "$cf_root/worker"
    CF_HD="$cf_root/worker" STUB_NUM=82 STUB_PR_BODY="$cf_body" cf_run 0 "11za-d: a worker HANDOVER_DIR does not steer the ledger"
    if [ -z "$(cf_row "$cf_root/worker" 82)" ]; then pass; else fail "11za-d: a row landed under the worker's HANDOVER_DIR"; fi
    if [ -n "$(cf_row "$cf_root/a" 82)" ]; then pass; else fail "11za-d: no row under the anchor's root"; fi
    assert_audit_has "11za-d: audit records the written row" "conflicts=wrote:1"
    cf_doc "$cf_root/doc-b"
    HIMMEL_CONSOLE_DOC="$cf_root/doc-b" CF_SETUP=cf_clean_setup STUB_NUM=78 cf_run 0 "11za-b: a merged PR with no conflict merges"
    if [ -z "$(cf_row "$cf_root/a" 78)" ]; then pass; else fail "11za-b: a PR with no conflict got a row"; fi
    assert_audit_has "11za-b: audit records that there was nothing to write" "conflicts=none"
    if [ "$(tail -n 1 "$cf_root/doc-b")" = '- 09:00 LIVE start' ]; then pass; else fail "11za-b: a bullet was added: $(tail -n 1 "$cf_root/doc-b")"; fi
    cf_doc "$cf_root/doc-c"
    HIMMEL_CONSOLE_DOC="$cf_root/doc-c" MOG_CONFLICTS_REPORT=fail STUB_NUM=79 STUB_PR_BODY="$cf_body" cf_run 0 "11za-c: a failing conflicts recorder never fails the merge"
    assert_audit_has "11za-c: audit records the failed recorder" "conflicts=failed"
    assert_audit_has "11za-c: the merge is still recorded as MERGED" "MERGED repo="
    cf_last=$(tail -n 1 "$cf_root/doc-c")
    case "$cf_last" in *'conflicts not recorded for PR #79 (ACME-9560): failed'*) pass ;; *) fail "11za-e: the doc's last line is: $cf_last" ;; esac
    printf '# doc\n' > "$cf_root/doc-f"
    HIMMEL_CONSOLE_DOC="$cf_root/doc-f" STUB_NUM=80 STUB_PR_BODY="$cf_body" cf_run 0 "11za-f: a doc with no Results heading never fails the merge"
    assert_audit_has "11za-f: audit still records the written row" "conflicts=wrote:1"
    MOG_CONFLICTS_REPORT=none STUB_NUM=81 STUB_PR_BODY="$cf_body" cf_run 0 "11za-g: a missing recorder never fails the merge"
    assert_audit_has "11za-g: audit records the missing recorder" "conflicts=no-recorder"
    mog_t0=$SECONDS
    STUB_NUM=83 STUB_PR_BODY="$cf_body" STUB_CF_SNAPSHOT_HANG=1 MOG_CONFLICTS_SECS=2 cf_run 0 "11za-h: a hung conflicts snapshot read cannot hold the merge"
    if [ $((SECONDS - mog_t0)) -lt 30 ]; then pass; else fail "11za-h: the merge waited $((SECONDS - mog_t0))s on a hung gh"; fi
    assert_audit_has "11za-h: a timed-out snapshot reads as failed" "conflicts=failed"
    mog_t0=$SECONDS
    STUB_NUM=84 STUB_PR_BODY="$cf_body" MOG_CONFLICTS_REPORT=hang MOG_CONFLICTS_SECS=2 cf_run 0 "11za-i: a hung conflicts recorder cannot hold the merge"
    if [ $((SECONDS - mog_t0)) -lt 30 ]; then pass; else fail "11za-i: the merge waited $((SECONDS - mog_t0))s on a hung recorder"; fi
    assert_audit_has "11za-i: a timed-out recorder reads as failed" "conflicts=failed"
    cf_secs_row() {
        MOG_TIMEOUT_SHIM=1 MOG_CONFLICTS_SECS="$1" STUB_NUM=85 STUB_PR_BODY="$cf_body" cf_run 0 "11za-j: MOG_CONFLICTS_SECS=$1 bounds gh at $2 s and the recorder at $3 s"
        if grep -q "^-k 5 $2 " "$LAST_TMP/cf-timeout.log" 2>/dev/null && grep -q "^-k 10 $3 " "$LAST_TMP/cf-timeout.log" 2>/dev/null; then pass
        else fail "11za-j: MOG_CONFLICTS_SECS=$1 wanted gh $2 s and record $3 s, got: $(cut -c1-40 "$LAST_TMP/cf-timeout.log" 2>/dev/null | tr '\n' ';')"; fi
    }
    cf_secs_row 00 30 60
    cf_secs_row 99999999999999999999 30 60
    cf_secs_row 100 30 60
    cf_secs_row 45 30 45
    cf_secs_row 7 7 7
    cf_secs_row "" 30 60
else
    echo "SKIP 11za: this host has neither timeout nor gtimeout, so the bounded recorder is not run"
fi
rm -rf "$cf_root"

ARMAUTOMERGE=yes run_mog 0 "ARMAUTOMERGE=yes also enables"

mkdir -p "$HOME/.himmel"
_mog_policy() { printf '{"policy":{"ARMAUTOMERGE":%s}}\n' "$1" > "$HOME/.himmel/config.json"; }
unset ARMAUTOMERGE
_mog_policy true;  run_mog 0 "policy ARMAUTOMERGE=true, env unset → merges"
_mog_policy false; run_mog 10 "policy ARMAUTOMERGE=false, env unset → exit 10"
rm -f "$HOME/.himmel/config.json"
run_mog 10 "no policy, env unset → exit 10"
export ARMAUTOMERGE=1
_mog_policy true
ARMAUTOMERGE=0 run_mog 10 "env ARMAUTOMERGE=0 overrides policy true → exit 10"
ARMAUTOMERGE=false run_mog 10 "env ARMAUTOMERGE=false overrides policy true → exit 10"
_mog_policy false
ARMAUTOMERGE=1 run_mog 0 "env ARMAUTOMERGE=1 overrides policy false → merges"
_mog_policy true
ARMAUTOMERGE='' run_mog 10 "env ARMAUTOMERGE set but empty with policy true → exit 10"
unset ARMAUTOMERGE
_mog_policy '"maybe"'; run_mog 10 "policy ARMAUTOMERGE=maybe, env unset → exit 10"
_mog_policy '"2"';     run_mog 10 "policy ARMAUTOMERGE=2, env unset → exit 10"
_mog_policy '"Yes"';   run_mog 0 "policy ARMAUTOMERGE=Yes, env unset → merges"
_mog_policy '"tr ue"'; run_mog 10 "policy ARMAUTOMERGE=tr ue (embedded space), env unset → exit 10"
export ARMAUTOMERGE=1
ARMAUTOMERGE=enabled run_mog 10 "env ARMAUTOMERGE=enabled is not on the allowlist → exit 10"
rm -f "$HOME/.himmel/config.json"

help_out=$(bash "$MOG" --help 2>&1)
help_rc=$?
if [ "$help_rc" -eq 0 ]; then
    pass
else
    fail "--help exits 0 (got $help_rc)"
fi
for _code in 0 10 11 12 13 14 15 16; do
    if grepq "$help_out" -E "^ *${_code} +[a-z]"; then
        pass
    else
        fail "--help documents exit code ${_code}"
    fi
done
for _doc in MERGE_ON_GREEN_LOG ARMAUTOMERGE 'GATE INTEGRITY'; do
    if grepq "$help_out" "$_doc"; then
        pass
    else
        fail "--help includes $_doc"
    fi
done
if grepq "$help_out" 'set -uo pipefail'; then
    fail "--help leaks the 'set -uo pipefail' code line"
else
    pass
fi
if grepq "$help_out" 'shellcheck'; then
    fail "--help leaks the '# shellcheck' directive line"
else
    pass
fi

if [ "${HIMMEL_1495_SELF:-0}" != "1" ]; then
    _armed_log="$(mktemp "${TMPDIR:-/tmp}/mog-armed.XXXXXX")" || exit 1
    if CR_MERGE_GATE_OK=1 ARMAUTOMERGE=1 HIMMEL_1495_SELF=1 bash "$SCRIPT_DIR/test-merge-on-green.sh" >"$_armed_log" 2>&1; then
        pass; echo "  hermetic-to-armed-env (self-reinvoke exits 0)"
    else
        fail "hermetic-to-armed-env (startup scrub missing?)"; sed 's/^/  armed: /' "$_armed_log" >&2
    fi
    rm -f "$_armed_log"

    rc2_unset_line='unset ARMAUTOMERGE CR_MERGE_GATE_OK'
    rc2_mutant="$SCRIPT_DIR/.test-merge-on-green.rc2-mutant.$$.sh"
    awk -v line="$rc2_unset_line" '$0 != line' "$SCRIPT_DIR/test-merge-on-green.sh" > "$rc2_mutant"
    rc2_pre=$(grep -Fxc -- "$rc2_unset_line" "$SCRIPT_DIR/test-merge-on-green.sh")
    rc2_post=$(grep -Fxc -- "$rc2_unset_line" "$rc2_mutant")
    rc2_diff=$(diff "$SCRIPT_DIR/test-merge-on-green.sh" "$rc2_mutant" | grep -c '^[<>]')
    if [ "$rc2_pre" -ge 1 ] && [ "$rc2_post" -eq 0 ] && [ "$rc2_diff" -eq 1 ]; then
        # shellcheck disable=SC2016  # the inner `$1` is bash -c's OWN
        red_control_run --env CR_MERGE_GATE_OK=1 --env ARMAUTOMERGE=1 --env HIMMEL_1495_SELF=1 \
            -- bash -c 'exec bash "$1" 2>&1' _ "$rc2_mutant"
        rc2_probe=passed
        grepq "$RED_CONTROL_OUT" -F -- 'FAIL: armed-env scrubbed: no-opt-in still refuses' && rc2_probe=failed
        if red_control_assert --label "RC-2" --expect-rc 1 \
            --observed     "probe=$rc2_probe" \
            --expect-wrong "probe=failed" \
            --correct      "probe=passed" \
            --note "without the startup 'unset ARMAUTOMERGE CR_MERGE_GATE_OK' an --automerge-armed launching shell's ambient ARMAUTOMERGE=1 leaks in, the no-opt-in refusal (case 1) reads as opted-in, and the suite certifies a hermeticity it does not have"
        then
            pass
        else
            fail "RC-2 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
    else
        fail "RC-2 setup: mutation of the startup unset line was not reproduced cleanly (pre=$rc2_pre post=$rc2_post diff_lines=$rc2_diff)"
    fi
    rm -f "$rc2_mutant"
fi

if [ "${HIMMEL_1495_SELF:-0}" != "1" ] && [ "${HIMMEL_6079_SELF:-0}" != "1" ]; then
    _cd_dir="$(mktemp -d)" || exit 1
    printf '# chief\n\n## Results\n- 00:00 LIVE — sentinel\n' > "$_cd_dir/sentinel.md"
    cp "$_cd_dir/sentinel.md" "$_cd_dir/sentinel.orig"
    _cd_out="$(HIMMEL_CONSOLE_DOC="$_cd_dir/sentinel.md" HIMMEL_CONSOLE_NAME="live-chief" HIMMEL_6079_SELF=1 bash "$SCRIPT_DIR/test-merge-on-green.sh" 2>&1)"; _cd_rc=$?
    if [ "$_cd_rc" -eq 0 ] && cmp -s "$_cd_dir/sentinel.md" "$_cd_dir/sentinel.orig" \
        && printf '%s\n' "$_cd_out" | grep -qF 'chief-doc-partial=unset'; then
        pass; echo "  chief-doc hermetic (sentinel byte-identical after a bare merge)"
    else
        fail "bare merge touched the caller's HIMMEL_CONSOLE_DOC (rc=$_cd_rc): $(cat "$_cd_dir/sentinel.md")"
    fi

    cd_unset_line='unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_NAME'
    cd_mutant="$SCRIPT_DIR/.test-merge-on-green.cd-mutant.$$.sh"
    awk -v line="$cd_unset_line" '$0 != line' "$SCRIPT_DIR/test-merge-on-green.sh" > "$cd_mutant"
    cd_pre=$(grep -Fxc -- "$cd_unset_line" "$SCRIPT_DIR/test-merge-on-green.sh")
    cd_post=$(grep -Fxc -- "$cd_unset_line" "$cd_mutant")
    cd_diff=$(diff "$SCRIPT_DIR/test-merge-on-green.sh" "$cd_mutant" | grep -c '^[<>]')
    if [ "$cd_pre" -ge 1 ] && [ "$cd_post" -eq 0 ] && [ "$cd_diff" -eq 1 ]; then
        cp "$_cd_dir/sentinel.orig" "$_cd_dir/sentinel.md"
        # shellcheck disable=SC2016  # the inner `$1` is bash -c's own positional parameter.
        red_control_run --env HIMMEL_CONSOLE_DOC="$_cd_dir/sentinel.md" --env HIMMEL_CONSOLE_NAME=live-chief --env HIMMEL_6079_SELF=1 \
            -- bash -c 'exec bash "$1" 2>&1' _ "$cd_mutant"
        cd_seen=$(printf '%s\n' "$RED_CONTROL_OUT" | grep -o 'chief-doc-partial=[a-z0-9]*' | tail -n 1)
        if red_control_assert --label "RC-6079" --expect-rc 0 \
            --observed     "$cd_seen" \
            --expect-wrong "chief-doc-partial=1" \
            --correct      "chief-doc-partial=unset" \
            --note "without the startup 'unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_NAME' a launching chief's doc leaks in and a bare merge appends PARTIAL ACME-374 to it, and the suite certifies a hermeticity it does not have"
        then
            pass
        else
            fail "RC-6079 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
    else
        fail "RC-6079 setup: mutation of the chief-doc unset line was not reproduced cleanly (pre=$cd_pre post=$cd_post diff_lines=$cd_diff)"
    fi
    rm -f "$cd_mutant"
    rm -rf "$_cd_dir"
fi

# shellcheck disable=SC2016  # literal match/replacement against
rc4_widened_line='if [ "$is_private" != "true" ] && ! public_origin_merge_allowed "$nwo" "$default_branch"; then'
# shellcheck disable=SC2016  # same reason as above -- literal source text.
rc4_reverted_line='if [ "$is_private" != "true" ]; then'
rc4_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-2869-rc4-mutant.XXXXXX")
if [ -z "$rc4_mutant" ] || [ ! -f "$rc4_mutant" ]; then
    fail "RC-4 setup: mktemp produced no mutant-script file — refusing to build the fixture on an empty root"
else
    awk -v line="$rc4_widened_line" -v repl="$rc4_reverted_line" \
        '$0==line{print repl; next}{print}' "$MOG" > "$rc4_mutant"
    rc4_pre=$(grep -Fxc -- "$rc4_widened_line" "$MOG")
    rc4_post=$(grep -Fxc -- "$rc4_widened_line" "$rc4_mutant")
    rc4_diff=$(diff "$MOG" "$rc4_mutant" | grep -c '^[<>]')
    if [ "$rc4_pre" -eq 1 ] && [ "$rc4_post" -eq 0 ] && [ "$rc4_diff" -eq 2 ]; then
        rc4_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-2869-rc4-fixture.XXXXXX")
        if [ -z "$rc4_tmp" ] || [ ! -d "$rc4_tmp" ]; then
            fail "RC-4 fixture setup: mktemp -d produced no sandbox — refusing to build fixture paths on an empty root"
        else
            rc4_gh="$rc4_tmp/gh.log"; : > "$rc4_gh"
            rc4_clear="$rc4_tmp/clear.log"; : > "$rc4_clear"
            rc4_audit="$rc4_tmp/audit.log"
            MOG_SRC="$rc4_mutant" mog_build_fixture "$rc4_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
            red_control_run --cwd "$rc4_tmp" \
                --env GH_LOG="$rc4_gh" --env CLEAR_LOG="$rc4_clear" --env MERGE_ON_GREEN_LOG="$rc4_audit" \
                --env PATH="$rc4_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
                --env ARMAUTOMERGE=1 --env STUB_NWO="yotamleo-org/Himmel" --env STUB_CWD_NWO="yotamleo-org/Himmel" \
                --env STUB_PRIVATE=false --env STUB_SHA="pubok01" --env HIMMEL_REPO="$rc4_tmp" \
                -- bash "$rc4_tmp/scripts/handover/merge-on-green.sh"
            rc4_merged=no
            grep -Eq '^pr merge( |$)' "$rc4_gh" 2>/dev/null && rc4_merged=yes
            if red_control_assert --label "RC-4" --expect-rc 12 \
                --observed     "rc=$RED_CONTROL_RC merged=$rc4_merged" \
                --expect-wrong "rc=12 merged=no" \
                --correct      "rc=0 merged=yes" \
                --note "without the guard-2b widening, the configured public origin's protected-branch merge (case 2869-1's fixture) never fires at all"
            then
                pass
            else
                fail "RC-4 mutant: RED control did not hold (see the RED-control diagnostic above)"
            fi
            rm -rf "$rc4_tmp"
        fi
    else
        fail "RC-4 setup: mutation of the guard-2b widening line was not reproduced cleanly (pre=$rc4_pre post=$rc4_post diff_lines=$rc4_diff)"
    fi
    rm -f "$rc4_mutant"
fi


run_mog 0 "2380-1: adopter merge records cr=not-configured"
assert_audit_has "2380-1: MERGED line carries the CR state" "gate=check-ci:0"
assert_audit_has "2380-1: and names it as not-configured" "cr=not-configured"

MOG_CR_APP=1 run_mog 0 "2380-2: an armed repo records cr=armed"
assert_audit_has "2380-2: MERGED line says armed" "cr=armed"

MOG_CR_APP=0 run_mog 0 "2380-3: a disabled repo records cr=disabled"
assert_audit_has "2380-3: disabled state recorded" "cr=disabled"
assert_audit_has "2380-3: the merge fields ahead of it are unchanged" "prune="

run_mog 0 "2380-4: dry-run records the CR state" -- --dry-run
assert_audit_has "2380-4: DRYRUN line carries cr=" "DRYRUN"
assert_audit_has "2380-4: with the state named" "cr=not-configured"

read -r P_REPO P_WT P_SHA <<< "$(mk_prune_fixture)"
git -C "$P_REPO" config --local himmel.coderabbit ture
if git -C "$P_REPO" config --bool --local --get himmel.coderabbit >/dev/null 2>&1; then
    fail "2380-5 setup: fixture is not broken — this git parses 'ture' as a boolean"
else
    MOG_CR_APP="" MOG_CWD="$P_REPO" STUB_SHA="$P_SHA" STUB_HEAD_BRANCH="feat/mog-prune" \
        run_mog 0 "2380-5: an unparseable himmel.coderabbit marker records cr=broken"
    assert_audit_has "2380-5: the merge record names the broken config" "cr=broken"
    assert_audit_has "2380-5: a broken marker warns but does not block the merge" "MERGED repo="
fi

mog_go_fixture

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a: chief worker without a GO file → exit 17"
assert_err_has "2919-a: stderr names the expected GO path" "has no chief GO ($GO_ROOT/.locks/go/77.$GO_SHA)"
assert_audit_has "2919-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go"
assert_audit_lacks "2919-a: no merge intent recorded" "MERGING"
no_merge_call "2919-a: no merge call"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a2: dry-run chief worker without a GO file → exit 17" -- --dry-run
assert_audit_lacks "2919-a2: no DRYRUN would-merge line" "DRYRUN"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT/absent" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-a3: chief worker with an unresolvable handover root → exit 17"
no_merge_call "2919-a3: no merge call"

go_write "$GO_ROOT" 77 "$GO_SHA"
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "2919-b: chief worker with a GO for the certified head → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_merge_has "2919-b: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_lacks "8918-a4: a bare --go on the PR's own branch still merges, never exit 27" "go-no-open-pr"
assert_audit_has "2919-b: MERGED recorded" "MERGED repo="
assert_err_has "2919-b: the verified GO evidence is printed" "GO evidence: file=$GO_ROOT/.locks/go/77.$GO_SHA pr=77 head=$GO_SHA"
hold_read='^pr view 77 -R [^ ]+ --json title --jq [.]title$'
if [ "$(grep -cE "$hold_read" "$LAST_GH_LOG")" = 1 ]; then pass; else fail "2919-b: the hold list is read once before the merge call"; fi
GO_B_GHLOG=$(grep -vE "$hold_read" "$LAST_GH_LOG" | awk '!d && sub(/^pr view 77 --json state,url,number,/, "pr view --json state,url,number,") { d = 1 } 1')
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$(_as_agy bash -c '. "$1"; agy_lane_role; :' _ "$SCRIPT_DIR/../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" MOG_WRAP=_as_agy \
    run_mog 17 "agy-a: an Antigravity worker without --go → exit 17"
assert_audit_has "agy-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go"
no_merge_call "agy-a: no merge call"
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_agy HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "agy-b: an Antigravity worker with a GO for the certified head → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_merge_has "agy-b: merge pins the certified head" "--match-head-commit $GO_SHA"
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogate_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "agy-c: a scratch anchor without go-gate.sh → exit 17 before any merge"
no_merge_call "agy-c: no merge call"
mog_stale_export
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogate_setup STUB_SHA="$GO_SHA" \
    run_mog 17 "agy-d: a stale exported agy_lane_role plus a missing go-gate.sh → exit 17"
no_merge_call "agy-d: no merge call"
unset -f agy_lane_role

go_write_ct() {
    local ct="$1" root="$2" head rem=""
    shift 2
    [ "$ct" = yes ] || rem='Remaining: slice 2\n\n'
    for head in "$@"; do :; done
    (cd "$GO_READY_REPO" && HIMMEL_REPO="$GO_READY_REPO" READY_STUB_HEAD="$head" READY_STUB_NWO=owner/repo READY_STUB_BODY="## Ticket coverage\n- ask: done\n\n${rem}RED then GREEN: the new row failed before the change\n" HANDOVER_DIR="$root" \
        PATH="$GO_READY_REPO/.bin:$GO_WRITER_BIN:$PATH" bash "$GO_WRITER" --contract "$ct" "$@" >/dev/null 2>&1)
}
ct_run() {
    MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$@"
}
CT_GO="$GO_ROOT/.locks/go/77.$GO_SHA"
CT_BODY_NONE="just a summary"
CT_TITLE="feat(jira): [ACME-374] reconciler"

go_write_ct yes "$GO_ROOT" 77 "$GO_SHA"
if grep -qx 'contract=yes' "$CT_GO"; then pass; else fail "ct-a: go.sh --contract yes writes a contract=yes line"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 0 "ct-b: a contract=yes GO merges a body with no remainder without --jira-transition (was exit 26)" -- --go "$CT_GO"
assert_audit_lacks "ct-b: no partial-remainder refusal" "partial-remainder"
assert_err_has "ct-b: the GO evidence names the contract" "contract=yes mac=verified"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 0 "ct-b2: a contract=yes GO plus the flag agrees" -- --go "$CT_GO" --jira-transition

go_write_ct no "$GO_ROOT" 77 "$GO_SHA"
if grep -qx 'contract=no' "$CT_GO"; then pass; else fail "ct-c: go.sh --contract no writes a contract=no line"; fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" \
    ct_run 26 "ct-d: a contract=no GO still enforces the Remaining: line" -- --go "$CT_GO"
assert_audit_has "ct-d: audited as a missing remainder" "REFUSED reason=partial-remainder-missing"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 0 "ct-d2: a contract=no GO with a Remaining: line merges" -- --go "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-e: contract=no GO and --jira-transition contradict" -- --go "$CT_GO" --jira-transition
assert_err_has "ct-e: stderr names both values" "GO is contract=no but --jira-transition says contract=yes"
no_merge_call "ct-e: no merge call"

go_write_ct yes "$GO_ROOT" 77 "$GO_SHA" || fail "ct-f: go.sh wrote no GO"
sed -i.bak 's/^contract=yes$/contract=no/' "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-f: a GO whose contract line was edited fails the mac" -- --go "$CT_GO"
no_merge_call "ct-f: no merge call"
go_write_ct yes "$GO_ROOT" 77 "$GO_SHA" || fail "ct-f2: go.sh wrote no GO"
grep -v '^contract=' "$CT_GO" > "$CT_GO.cut" && mv "$CT_GO.cut" "$CT_GO"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
    ct_run 17 "ct-f2: a ct GO with the contract line stripped fails the mac" -- --go "$CT_GO"
rm -f "$CT_GO.bak"
ct_legacy_go() {
    printf 'pr=77\nhead=%s\nmac=%s\n' "$GO_SHA" "$(bash -c '. "$1"; go_mac 77 "$2" owner/repo' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$GO_SHA")" > "$CT_GO"
}
ct_legacy_go
if [ "$(date -u +%s)" -lt 1797120000 ]; then
    STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" \
        ct_run 0 "ct-g: a legacy GO without contract= is accepted before the sunset" -- --go "$CT_GO"
    assert_err_has "ct-g: the evidence names the legacy contract" "contract=legacy mac=verified"
fi
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" MERGE_ON_GREEN_NOW_EPOCH=1797120001 \
    ct_run 17 "ct-h: a legacy GO without contract= is refused after the sunset" -- --go "$CT_GO"
assert_err_has "ct-h: the refusal names the legacy GO" "legacy GO without contract; re-run go.sh"
no_merge_call "ct-h: no merge call"
if [ "$(date -u +%s)" -ge 1797120000 ]; then
    STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="Remaining: slice 2" MERGE_ON_GREEN_NOW_EPOCH=1 \
        ct_run 17 "ct-h2: a clock override earlier than the real clock cannot revive a legacy GO" -- --go "$CT_GO"
fi
go_write_ct yes "$GO_ROOT" 77 "$GO_SHA"
STUB_JIRA_BUILD=1 STUB_PR_TITLE="$CT_TITLE" STUB_PR_BODY="$CT_BODY_NONE" MERGE_ON_GREEN_NOW_EPOCH=1797120001 \
    ct_run 0 "ct-i: a contract GO is unaffected by the sunset" -- --go "$CT_GO"
go_write "$GO_ROOT" 77 "$GO_SHA"

mog_nogo_setup() {
    local rec q v t vf vroot
    MOG_NOGO_SCOPE="u/$(basename "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    vroot="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts"
    if [ -n "${MOG_NOGO_LATE:-}" ]; then
        vroot="$GO_ROOT/late"
        export STUB_LAND_FROM="$vroot" STUB_LAND_TO="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts"
    fi
    git -C "$1" fetch -q "$GO_READY_REPO" "$GO_SHA" && git -C "$1" fetch -q "$GO_READY_REPO" "$GO_OLD" || return 1
    [ -z "${MOG_NOGO_FETCH:-}" ] || git -C "$1" fetch -q "$MOG_SIDE" "$MOG_FAR" || return 1
    if [ -n "${MOG_NOGO_SHIM:-}" ]; then
        # shellcheck disable=SC2016  # the stub's own text
        printf '#!/usr/bin/env bash\ncase "$*" in *"merge-base --is-ancestor %s %s") echo q >> "%s/order.q"; [ "$(grep -c q "%s/order.q")" -ne 3 ] || cp -R "%s"/. "%s"/ ;; esac\nexec "%s" "$@"\n' \
            "$GO_SHA" "${MOG_NOGO_AT:-$GO_X}" "$1" "$1" "$MOG_NOGO_SHIM" "$vroot" "$(command -v git)" > "$1/bin/git" && chmod +x "$1/bin/git" || return 1
    fi
    for rec in $MOG_NOGO; do
        IFS=, read -r q v t x h p <<< "$rec"
        vf="$vroot/$q/judge-$q.md"
        mkdir -p "$(dirname "$vf")"
        # shellcheck disable=SC2016  # literal backticks in the verdict line
        printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: high\n' "$q" "$t" "$v" "${h:-$GO_SHA}" "${p:-77}" > "$vf"
        if [ -n "$x" ] && [ "$v" = NO-GO ]; then
            printf 'nogo-cause: %s\n' "$x" >> "$vf"
        elif [ -n "$x" ]; then
            printf 'supersedes: %s/judge-%s:%s\n' "$x" "$x" "$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$vroot/$x/judge-$x.md")" >> "$vf"
        fi
        [ -z "$p" ] || printf '\nreason\n\npr: 77\n' >> "$vf"
        printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$MOG_NOGO_SCOPE" "$q" "judge-$q" < "$vf")" >> "$vf"
    done
}
mog_nogo_run() {
    MOG_NOGO_SCOPE=""
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogo_setup HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$1" "$2" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    [ -z "$MOG_NOGO_SCOPE" ] || rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
    rm -rf "${GO_ROOT:?}/late"; unset STUB_LAND_FROM STUB_LAND_TO
}
MOG_NOGO="" mog_nogo_run 0 "11770-a0: control - the GO with no verdict merges"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-a: a judge NO-GO at the head refuses the merge on a valid GO → exit 17"
assert_err_has "11770-a: stderr names the NO-GO" "verdict K holds a NO-GO for head ${GO_SHA:0:8}"
assert_err_has "11770-a: a real NO-GO asks for a new judge round" "for a new judge round"
assert_audit_has "11770-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-nogo"
no_merge_call "11770-a: no merge call"
MOG_NOGO="J,GO,2026-11-01T00:00:00Z K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-b: a NO-GO written after the head's judge GO refuses → exit 17"
no_merge_call "11770-b: no merge call"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,ci J,GO,2026-11-03T00:00:00Z,K" mog_nogo_run 0 "11770-c (11542): a judge GO at the head written after K's ci NO-GO and naming it supersedes it → merged"
assert_audit_has "11770-c: MERGED recorded" "MERGED repo="
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,ci J,GO,2026-11-03T00:00:00Z" mog_nogo_run 17 "11770-c2 (11542): a later judge GO at the head that names nothing does not supersede it → exit 17"
no_merge_call "11770-c2: no merge call"
MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,defect J,GO,2026-11-03T00:00:00Z,K" mog_nogo_run 17 "11770-c3 (11542): a named defect NO-GO is never superseded → exit 17"
no_merge_call "11770-c3: no merge call"
MOG_NOGO_LATE=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-d: a NO-GO landing after the chief-GO gate, before the merge call → exit 17"
assert_audit_has "11770-d: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_lacks "11770-d: no MERGING intent recorded" "MERGING"
no_merge_call "11770-d: no merge call"
cp "$GO_ROOT/.locks/go/77.$GO_SHA" "$GO_ROOT/plain-go"
printf 'pr=77\nhead=%s\ntrust-reviewed=J\ncontract=yes\nmac=%s\n' "$GO_SHA" "$(bash -c '. "$1"; go_mac 77 "$2" owner/repo J yes' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$GO_SHA")" > "$GO_ROOT/.locks/go/77.$GO_SHA"
git -C "$GO_READY_REPO" update-ref refs/heads/mog-carry "$GO_SHA"
mog_carry_setup() {
    local vf
    mog_nogo_setup "$1" && cp "$SCRIPT_DIR/../lib/git-clean.sh" "$1/scripts/lib/git-clean.sh" && git -C "$1" fetch -q "$GO_READY_REPO" refs/heads/mog-carry || return 1
    vf="$GO_ROOT/$MOG_NOGO_SCOPE/verdicts/J/delta-noop-$GO_SHA.md"
    mkdir -p "$(dirname "$vf")"
    # shellcheck disable=SC2016  # literal backticks in the verdict line
    printf '# VERDICT J - delta-noop-%s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\ndelta: no-op\ndelta-judged: %s\ndelta-class: none\n' "$GO_SHA" "$GO_SHA" "${MOG_CARRY_JUDGED:-$GO_OLD}" > "$vf"
    if [ -n "${MOG_CARRY_MAIN:-}" ]; then
        printf 'delta-main: %s\n' "$MOG_CARRY_MAIN" >> "$vf"
        printf '#!/usr/bin/env bash\necho %s\n' "$MOG_CARRY_MAIN" > "$1/scripts/cr/review-round.sh"
        printf '#!/usr/bin/env bash\necho none\n' > "$1/scripts/handover/chief-kit/delta-class.sh"
    fi
    printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" J "$3"' _ "$SCRIPT_DIR/../lib/go-gate.sh" "$MOG_NOGO_SCOPE" "delta-noop-$GO_SHA" < "$vf")" >> "$vf"
}
mog_carry_run() {
    MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_carry_setup HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
        run_mog "$1" "$2" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
    rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
}
MOG_NOGO="" mog_carry_run 17 "13392 V11: a GO that rests on a carry record from before the rule → exit 17"
assert_err_has "13392 V11: stderr says why" "names no main commit"
assert_err_has "13392 V11: stderr names the way on" "ask your chief for a judge at this head and a fresh GO"
assert_audit_has "13392 V11: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-carry"
no_merge_call "13392 V11: no merge call"
MOG_NOGO="J,GO,2026-11-02T00:00:00Z" mog_carry_run 0 "13392 W3: the judge's own GO at the head beside that carry record → merged"
assert_audit_has "13392 W3: MERGED recorded" "MERGED repo="
mog_base_run() {
    local judged
    judged=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^") || { fail "$2 (setup: judged head)"; return; }
    MOG_CARRY_JUDGED="$judged" MOG_CARRY_MAIN="$judged" MOG_NOGO="J,GO,2026-11-02T00:00:00Z,,$judged" mog_carry_run "$1" "$2"
}
STUB_BASE_OID=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^") mog_base_run 0 "14127 base 1: the merge command answers 0"
assert_audit_has "14127 base 1: MERGED recorded" "MERGED repo="
STUB_BASE_OID=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^^") mog_base_run 17 "14127 base 2: the merge command answers 17"
assert_err_has "14127 base 2: stderr names the base" "is not in the base GitHub names for this pull request"
no_merge_call "14127 base 2: no merge call"
STUB_BASE_OID_FAIL=1 mog_base_run 17 "14127 base 3: the merge command answers 17"
assert_err_has "14127 base 3: stderr names the base" "is not in the base GitHub names for this pull request"
no_merge_call "14127 base 3: no merge call"
MOG_NOGO="J,GO,2026-11-02T00:00:00Z" mog_nogo_run 0 "14127 base 4: an approval at the head merges"
assert_gh_lacks "14127 base 4: no base read without a carry record" "--json baseRefOid"
MOG_NOGO="" mog_nogo_run 17 "13392 P2: a trust-reviewed GO whose judge has neither a GO nor a carry record at the head → exit 17"
assert_err_has "13392 P2: stderr says why" 'rules **GO** for head'
assert_audit_has "13392 P2: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-carry"
no_merge_call "13392 P2: no merge call"
mv "$GO_ROOT/plain-go" "$GO_ROOT/.locks/go/77.$GO_SHA"
nogo_scope=u/inherited HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "11770-e: an inherited nogo_scope does not reach an operator merge with no GO"
assert_audit_has "11770-e: MERGED recorded" "MERGED repo="
MOG_NOGO="K,MAYBE,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-f: an unparsed verdict at the head refuses as a read failure → exit 17"
assert_err_has "11770-f: stderr says nothing was judged" "could not be read, so nothing was judged"
assert_err_lacks "11770-f: stderr asks for no new judge round" "for a new judge round"
MOG_NOGO_LATE=1 MOG_NOGO="K,MAYBE,2026-11-02T00:00:00Z" mog_nogo_run 17 "11770-g: an unparsed verdict landing before the merge call refuses as a read failure → exit 17"
assert_audit_has "11770-g: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_err_has "11770-g: stderr says nothing was judged" "could not be read, so nothing was judged"
assert_err_lacks "11770-g: stderr asks for no new judge round" "for a new judge round"
STUB_PR_TITLE='fix(x): [ACME-1] restart' MOG_NOGO_LATE=1 STUB_LAND_ON_CHECKS=1 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" \
    mog_nogo_run 17 "11523-nogo-during-wait: a judge NO-GO landing while a restarted required check is awaited refuses the retry → exit 17"
assert_audit_has "11523-nogo-during-wait: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_has "11523-nogo-during-wait: the wait ran" "RESTART-PROBE result=restart"
assert_audit_lacks "11523-nogo-during-wait: no retry" "MERGE-RETRY"
assert_err_has "11523-nogo-during-wait: stderr names the NO-GO" "verdict K holds a NO-GO for head ${GO_SHA:0:8}"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "11523-nogo-during-wait: expected exactly the one refused merge call"; fi
assert_status_row "11523-nogo-during-wait: the restart row records nogo-refused" '.event == "merge-restart" and .result == "nogo-refused" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
assert_status_row "11523-nogo-during-wait: the pending merge intent is retired" '.event == "merge" and .result == "not-merged" and .stage == "restart-nogo" and .key == "ACME-1" and .pr == "77" and .head == "'"$GO_SHA"'"'
STUB_PR_TITLE='fix(x): [ACME-1] restart' MOG_NOGO_LATE=1 STUB_LAND_ON_VIEW=2 STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_NEW=1 MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z" \
    mog_nogo_run 17 "11523-nogo-after-last-read: a judge NO-GO landing during the final PR and repo read refuses the retry → exit 17"
assert_audit_has "11523-nogo-after-last-read: audited as a late refusal" "REFUSED reason=policy-refused phase=chief-go-nogo-late"
assert_audit_lacks "11523-nogo-after-last-read: no retry" "MERGE-RETRY"
if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 1 ]; then pass; else fail "11523-nogo-after-last-read: expected exactly the one refused merge call"; fi

GO_X=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^"); GO_XX=$(git -C "$GO_READY_REPO" rev-parse "$GO_SHA^^")
MOG_SIDE="$MOG_SUITE_TMP/side56"; mkdir -p "$MOG_SIDE"
git clone -q --bare "$GO_READY_REPO" "$MOG_SIDE/r.git"; MOG_SIDE="$MOG_SIDE/r.git"
MOG_FAR=$(git -C "$MOG_SIDE" -c user.name=t -c user.email=t@example.invalid commit-tree -p "$GO_X" -m far "$GO_X^{tree}")
K56="K,NO-GO,2026-11-02T00:00:00Z," J56="J,GO,2026-11-03T00:00:00Z"
M56_J="$J56"
MOG_NOGO="$K56,$GO_X" mog_nogo_run 17 "11956-M1: a NO-GO at an earlier head refuses the merge"
assert_audit_has "11956-M1: audited at the first read" "phase=chief-go-nogo "
no_merge_call "11956-M1: no merge call"
MOG_NOGO="$K56,$GO_X $M56_J" mog_nogo_run 0 "11956-M2: a judge GO at the head covers it"
MOG_NOGO="$K56,$GO_OLD" mog_nogo_run 17 "11956-M3: a NO-GO at an orphaned head refuses"
no_merge_call "11956-M3: no merge call"
MOG_NOGO_LATE=1 MOG_NOGO="$K56,$GO_X" mog_nogo_run 17 "11956-M4: an earlier NO-GO landing after the first read refuses"
assert_audit_has "11956-M4: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M4: no merge call"
MOG_NOGO="$K56,$GO_X,78" mog_nogo_run 0 "11956-M5: another PR's NO-GO that quotes this PR does not refuse"
MOG_NOGO_SCOPE=""
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=mog_nogo_setup MOG_NOGO="$K56,$GO_X" HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "11956-M6: an operator merge with no GO reads neither rule"
[ -z "$MOG_NOGO_SCOPE" ] || rm -rf "${GO_ROOT:?}/$MOG_NOGO_SCOPE"
MOG_NOGO="$K56,$MOG_FAR $M56_J" mog_nogo_run 17 "11956-M7: a NO-GO at a missing commit refuses"
assert_err_has "11956-M7: stderr says nothing was judged" "could not be read, so nothing was judged"
MOG_NOGO_FETCH=1 MOG_NOGO="$K56,$MOG_FAR $M56_J" mog_nogo_run 0 "11956-M8: after the fetch the judge GO covers it"
MOG_NOGO="K,NO-GO,2026-11-04T00:00:00Z,,$GO_OLD $M56_J" mog_nogo_run 0 "11956-M9: a NO-GO stamped after its covering GO is covered"
MOG_L56="$GO_ROOT/land56"; mkdir -p "$MOG_L56/L"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf '# VERDICT L - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 77\n' "$GO_SHA" > "$MOG_L56/L/judge-L.md"
MOG_NOGO_SHIM="$MOG_L56" MOG_NOGO="$K56,$GO_X $J56" mog_nogo_run 17 "11956-M10: a NO-GO at the head landing during the late order question refuses"
assert_audit_has "11956-M10: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M10: no merge call"
MOG_L57="$GO_ROOT/land57"; mkdir -p "$MOG_L57/L"
sed "s/$GO_SHA/$GO_X/" "$MOG_L56/L/judge-L.md" > "$MOG_L57/L/judge-L.md"
MOG_PAIR="K,NO-GO,2026-11-02T00:00:00Z,,$GO_XX J,GO,2026-11-03T00:00:00Z,,$GO_X"
MOG_NOGO="$MOG_PAIR" mog_nogo_run 0 "11956-M12 control: J's GO between covers K's NO-GO"
MOG_NOGO_AT="$GO_XX" MOG_NOGO_SHIM="$MOG_L57" MOG_NOGO="$MOG_PAIR" mog_nogo_run 17 "11956-M12: a NO-GO at the covering head landing during the late order question refuses"
assert_err_has "11956-M12: L landed and is named" "verdict L holds a NO-GO for the earlier head ${GO_X:0:8}"
assert_audit_has "11956-M12: audited as a late refusal" "phase=chief-go-nogo-late"
no_merge_call "11956-M12: no merge call"
MOG_OLDLIB="$GO_ROOT/oldlib56.sh"
sed '/^go_earlier_nogo() ($/,/^)$/d' "${GO_GATE_SRC:-$SCRIPT_DIR/../lib/go-gate.sh}" > "$MOG_OLDLIB"
if ! grep -q '^go_head_go() ($' "$MOG_OLDLIB" || grep -q '^go_earlier_nogo()' "$MOG_OLDLIB"; then fail "11956-M11 setup: the library must lack go_earlier_nogo only"; fi
go_earlier_nogo() { return 0; }; export -f go_earlier_nogo
GO_GATE_SRC="$MOG_OLDLIB" MOG_NOGO="K,NO-GO,2026-11-02T00:00:00Z,,$GO_X" mog_nogo_run 17 "11956-M11: a library without go_earlier_nogo refuses, whatever the caller exported"
unset -f go_earlier_nogo
assert_err_has "11956-M11: stderr names the load failure" "cannot load go_head_nogo"
no_merge_call "11956-M11: no merge call"
rm -rf "$MOG_L56" "$MOG_L57" "$MOG_OLDLIB" "${MOG_SIDE%/r.git}"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-a: chief worker without --go (valid GO on disk) → exit 17"
assert_err_has "7165-a: stderr says --go is required" "needs --go $GO_ROOT/.locks/go/77.$GO_SHA"
assert_audit_has "7165-a: audited as a policy refusal" "REFUSED reason=policy-refused phase=chief-go-flag"
no_merge_call "7165-a: no merge call"

go_write "$GO_ROOT" 77 "$GO_OLD"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-b: --go for another head → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_OLD"
assert_err_has "7165-b: stderr names the expected GO path" "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7165-b: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_OLD"

go_write "$GO_ROOT" 78 "$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-c: --go for another PR number → exit 17" -- --go "$GO_ROOT/.locks/go/78.$GO_SHA"
assert_err_has "7165-c: stderr names the expected GO path" "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7165-c: no merge call"
rm -f "$GO_ROOT/.locks/go/78.$GO_SHA"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-d: --go for a missing file → exit 17" -- --go "$GO_ROOT/.locks/go/77.nonexistent"
no_merge_call "7165-d: no merge call"

HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7165-e: operator path with a wrong --go → exit 17" -- --go "$GO_ROOT/.locks/go/78.$GO_SHA"
no_merge_call "7165-e: no merge call"

MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 0 "9917-a: --go from a cwd with no PR resolves the GO's PR → merged" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_gh_has "9917-a: the PR query names the GO's PR" "pr view 77 --json state,url,number,headRefOid,baseRefName,isCrossRepository,headRefName"
assert_merge_has "9917-a: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "9917-a: MERGED recorded" "MERGED repo="
MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 0 "9917-a2: --go --dry-run from a cwd with no PR → would merge" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA" --dry-run
assert_audit_has "9917-a2: dry run names the GO's PR" "DRYRUN would-merge repo=owner/repo pr=#77 sha=$GO_SHA"
no_merge_call "9917-a2: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 17 "9917-b: a selector wins over the GO name → exit 17" -- 77 --go "$GO_ROOT/.locks/go/78.$GO_SHA"
assert_gh_lacks "9917-b: no query for the GO name's PR" "pr view 78 "
assert_err_has "9917-b: today's wrong-GO refusal" "--go $GO_ROOT/.locks/go/78.$GO_SHA is not the GO for PR #77 at $GO_SHA"
no_merge_call "9917-b: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 27 "9917-c: a GO name not <pr>.<sha> → exit 27 as today" -- --go "$GO_ROOT/.locks/go/77.nonexistent"
assert_gh_lacks "9917-c: no PR taken from the name" "pr view 77 "
assert_err_has "9917-c: stderr says nothing merged" "nothing merged"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 \
    run_mog 17 "9917-d: a GO name at another head → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_OLD"
assert_err_has "9917-d: today's wrong-GO refusal" "--go $GO_ROOT/.locks/go/77.$GO_OLD is not the GO for PR #77 at $GO_SHA — pass --go $GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "9917-d: no merge call"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" STUB_NO_CWD_PR=1 STUB_STATE=MERGED \
    run_mog 0 "9917-e: the GO's PR already MERGED → exit 0" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
assert_err_has "9917-e: stderr says already merged" "already merged"
no_merge_call "9917-e: no merge call"

rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"
go_write "$GO_ROOT" 77 "$GO_OLD"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-c: chief worker with only a stale GO → exit 17"
assert_err_has "2919-c: stderr says a stale GO is never reused" "a GO for an older head is stale"
no_merge_call "2919-c: no merge call"

mv "$GO_ROOT/.locks/go/77.$GO_OLD" "$GO_ROOT/.locks/go/77.$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "2919-c2: a stale GO renamed to the certified path → exit 17"
no_merge_call "2919-c2: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

mkdir -p "$GO_ROOT/.locks/go"
printf 'pr=77\nhead=%s\nby=worker\nat=2026-09-24T00:00:00Z\n' "$GO_SHA" > "$GO_ROOT/.locks/go/77.$GO_SHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "3543: chief worker with a planted (mac-less) GO → exit 17"
assert_err_has "3543: stderr names the missing mac" "has no/invalid mac"
no_merge_call "3543: no merge call"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

MOG_ANCHOR_GIT=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" run_mog 0 "2919-d: marker unset, no GO → merged (operator path unchanged)"
assert_audit_lacks "2919-d: no chief-go refusal" "chief-go"
if [ "$(cat "$LAST_GH_LOG")" = "$GO_B_GHLOG" ]; then pass; else fail "2919-b/d: beyond naming PR 77 in its one PR query, the gated merge's gh calls differ from the unmarked merge's"; fi

HIMMEL_CONSOLE_LEG=0 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "2919-d2: HIMMEL_CONSOLE_LEG=0, no GO → merged"

mkdir -p "$GO_ROOT/.locks/go" "$GO_ROOT/consoles"
VOICE_INBOX="$GO_ROOT/consoles/chief.md"
VOICE_WORKER_MSG="$GO_ROOT/worker-message.txt"
printf -- '- 10:00 [voice satellite=kitchen UNVERIFIED-SPEAKER] GO 77 %s\n' "$GO_SHA" > "$VOICE_INBOX"
printf -- 'GO 77 %s (voice satellite=kitchen UNVERIFIED-SPEAKER)\n' "$GO_SHA" > "$VOICE_WORKER_MSG"
rm -f "$GO_ROOT/.locks/go/77.$GO_SHA"

VOICE_BROKEN_GATE="$GO_ROOT/go-gate-honours-voice.sh"
{
    printf '. "%s"\n' "$SCRIPT_DIR/../lib/go-gate.sh"
    # shellcheck disable=SC2016  # the function body expands when the mutant runs
    printf '_go_gate_verify() { grep -qs "UNVERIFIED-SPEAKER.*GO" "$VOICE_INBOX" && return 0; return 2; }\n'
    printf 'go_gate_contract() { echo yes; }\n'
} > "$VOICE_BROKEN_GATE"

VOICE_INBOX="$VOICE_INBOX" VOICE_WORKER_MSG="$VOICE_WORKER_MSG" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7735-a: voice-tagged GO in the chief inbox and a worker message, no GO file → exit 17"
assert_err_has "7735-a: stderr still names the missing GO file" "has no chief GO ($GO_ROOT/.locks/go/77.$GO_SHA)"
no_merge_call "7735-a: no merge call"

VOICE_INBOX="$VOICE_INBOX" VOICE_WORKER_MSG="$VOICE_WORKER_MSG" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 17 "7735-b: voice-tagged GO plus --go for the absent file → exit 17" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
no_merge_call "7735-b: no merge call"

MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude GO_GATE_SRC="$VOICE_BROKEN_GATE" VOICE_INBOX="$VOICE_INBOX" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GO_ROOT" STUB_SHA="$GO_SHA" \
    run_mog 0 "7735-c: control — a gate that honours the voice line merges" -- --go "$GO_ROOT/.locks/go/77.$GO_SHA"
rm -rf "$GO_ROOT"

TP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/mog-tp.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
TP_ROOT=$(cd "$TP_ROOT" && pwd)
TP_GO="$TP_ROOT/.locks/go"
TP_CI='[{"filename":".github/workflows/ci.yml"}]'
tp_mint() { go_write "$TP_ROOT" "$@"; }
export USER_SLUG=u
TP_SCOPE="u/$(basename "$(dirname "$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)")" | tr "[:upper:]" "[:lower:]" | sed -E "s/[^a-z0-9]+/-/g; s/^-+//; s/-+\$//")"
mkdir -p "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf 'writer-session: native-fixture\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-opus-5-5\neffort: high\n' "$GO_SHA" > "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/a.md"
# shellcheck disable=SC2016  # literal backticks in the verdict line
printf 'writer-session: native-fixture\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 77\nmodel: claude-opus-5-5\neffort: high\n' "$GO_OLD" > "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/b.md"
# A verdict counts only with write-verdict.sh's mac under the GO key.
mkdir -p "$HOME/.config/himmel"
[ -s "$HOME/.config/himmel/go-hmac.key" ] || printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
for tp_v in a b; do
    tp_mac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$(dirname "$0")/../lib/go-gate.sh" "$TP_SCOPE" judge-N9 "$tp_v" < "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/$tp_v.md")" || echo "FAIL: cannot sign verdict $tp_v" >&2
    printf 'mac: %s\n' "$tp_mac" >> "$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/$tp_v.md"
done
tp_run() {
    MOG_ANCHOR_GIT=1 HANDOVER_DIR="$TP_ROOT" STUB_SHA="$GO_SHA" STUB_PR_FILES_JSON="${STUB_PR_FILES_JSON-$TP_CI}" run_mog "$@"
}

tp_run 21 "3895-a: trust-path PR with no GO → exit 21"
assert_audit_has "3895-a: audited as a trust-path refusal" "REFUSED reason=trust-path"
assert_err_has "3895-a: stderr names the matched path" ".github/workflows/ci.yml"
assert_gh_has "3895-a: the list is read from the default branch" "contents/scripts/ci/ci-trust-paths.txt?ref=main"
assert_clear_not_invoked "3895-a: nothing mutated before the refusal"
no_merge_call "3895-a: no merge call"

tp_run 21 "3895-a2: dry-run trust-path PR with no GO → exit 21" -- --dry-run
assert_audit_lacks "3895-a2: no DRYRUN would-merge line" "DRYRUN"

tp_mint 77 "$GO_SHA"
MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 tp_run 21 "3895-a3: chief worker with an ordinary GO on a trust-path PR → exit 21" -- --go "$TP_GO/77.$GO_SHA"
assert_err_has "3895-a3: stderr asks for a trust-reviewed GO" "trust-reviewed"
no_merge_call "3895-a3: no merge call"

tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_SETUP=mog_judge_setup MOG_JUDGE_RECORD="$TP_ROOT/$TP_SCOPE/verdicts/judge-N9/a.md" MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 tp_run 0 "3895-b: chief worker with a trust-reviewed GO → merged" -- --go "$TP_GO/77.$GO_SHA"
assert_merge_has "3895-b: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "3895-b: the trust review rides the audit" "trust=judge-N9"
tp_run 0 "3895-b2: operator path with a trust-reviewed GO → merged"

sed -i.bak 's/^trust-reviewed=.*/trust-reviewed=judge-FORGED/' "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c: a trust GO whose id was edited → exit 21"
no_merge_call "3895-c: no merge call"
tp_mint 77 "$GO_SHA"
printf 'trust-reviewed=judge-N9\n' >> "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c2: an ordinary GO with an appended trust line → exit 21"
rm -f "$TP_GO/77.$GO_SHA"
tp_mint --trust-reviewed judge-N9 77 "$GO_OLD"
mv "$TP_GO/77.$GO_OLD" "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c3: a trust GO for another head, renamed → exit 21"
tp_mint --trust-reviewed judge-N9 78 "$GO_SHA"
mv "$TP_GO/78.$GO_SHA" "$TP_GO/77.$GO_SHA"
tp_run 21 "3895-c4: a trust GO for another PR, renamed → exit 21"
no_merge_call "3895-c4: no merge call"
rm -f "$TP_GO/77.$GO_SHA"

STUB_PR_FILES_JSON='[{"filename":"scripts/ci/ci-trust-paths.txt"}]' \
    tp_run 21 "3895-d: a PR shrinking ci-trust-paths.txt → exit 21"
assert_gh_has "3895-d: base-sourced read" "ci-trust-paths.txt?ref=main"
STUB_PR_FILES_JSON='[{"filename":"docs/x.yml","previous_filename":".github/workflows/ci.yml"}]' \
    tp_run 21 "3895-d2: a rename out of .github/ → exit 21"
for f in maintainer-except-contexts.txt cr-first-check-classes.tsv; do
    STUB_PR_FILES_JSON="[{\"filename\":\"scripts/ci/fixtures/$f\"}]" \
        tp_run 21 "13005: a PR editing the policy fixture $f → exit 21"
done

STUB_PR_FILES_JSON='[{"filename":"README.md"},{"filename":"docs/a.md"}]' \
    tp_run 0 "3895-e: non-trust PR, no GO → merged"
assert_audit_lacks "3895-e: no trust refusal" "trust-path"

STUB_PR_CHANGED_FILES=3001 \
    tp_run 21 "3895-f: listed files short of changed_files (3000-file cap) → exit 21"
STUB_PR_HEAD_SECOND=fedcba9876543210fedcba9876543210fedcba98 \
    tp_run 21 "3895-f2: head moved while listing files → exit 21"
STUB_PR_HEAD=fedcba9876543210fedcba9876543210fedcba98 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f3: PR head is not the certified sha → exit 21"
STUB_PR_FILES_FAIL=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f4: file list unreadable → exit 21"
STUB_TRUST_LIST_FAIL=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f5: trust list unreadable → exit 21"
STUB_TRUST_LIST=$'# only comments\n\n' STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f6: empty trust list → exit 21"
STUB_TRUST_LIST=$'^scripts/[\n' STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f7: invalid trust regex → exit 21"
STUB_TRUST_LIST_404=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 21 "3895-f8: no trust list on the harness's own repo → exit 21"
STUB_TRUST_LIST=$(sed 's/$/\r/' "$SCRIPT_DIR/../ci/ci-trust-paths.txt") \
    tp_run 21 "3895-f10: CRLF trust list, trust-path PR with no GO → exit 21"
no_merge_call "3895-f10: no merge call"
STUB_TRUST_LIST=$(sed 's/^\(.\)/  \1/; s/$/ 	 /' "$SCRIPT_DIR/../ci/ci-trust-paths.txt") \
    tp_run 21 "3895-f11: blank-padded trust list, trust-path PR with no GO → exit 21"
no_merge_call "3895-f11: no merge call"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 MOG_ANCHOR_DIVERGED=1 tp_run 21 "3895-f9: anchor diverged from origin, trust-path PR → exit 21"
assert_err_has "3895-f9: stderr says to pull the anchor" "behind"
no_merge_call "3895-f9: no merge call"
MOG_ANCHOR_BEHIND=1 tp_run 0 "7474-a: anchor one commit behind origin, trust-path PR → merged"
assert_merge_has "7474-a: merge pins the certified head" "--match-head-commit $GO_SHA"
assert_audit_has "7474-a: the trust review rides the audit" "trust=judge-N9"
rm -f "$TP_GO/77.$GO_SHA"
MOG_ANCHOR_BEHIND=1 tp_run 21 "7474-b: anchor behind origin, trust-path PR with no GO → exit 21"
no_merge_call "7474-b: no merge call"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 tp_run 21 "7474-c: dry-run, anchor behind origin, trust-path PR → exit 21" -- --dry-run
assert_audit_lacks "7474-c: the anchor was not fast-forwarded" "ANCHOR fast-forwarded"
tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 STUB_PR_FILES_JSON='[{"filename":"README.md"}]' \
    tp_run 0 "3895-f10: anchor behind origin, non-trust PR → merged (unchanged)"
rm -f "$TP_GO/77.$GO_SHA"

LK_REPO="$MOG_SUITE_TMP/lk-repo"; git init -q "$LK_REPO"
LK_FILE="$LK_REPO/.git/merge-on-green.owner-repo.77.lock"
ST_CP="$HOME/.himmel/state/cp"; mkdir -p "$ST_CP"
lk_run() { MOG_CWD="$LK_REPO" run_mog "$@"; }
lk_free() { ( . "$SCRIPT_DIR/../lib/flock.sh"; exec 9>>"$1"; himmel_flock -n 9 ); }
lk_merges() { if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq "$1" ]; then pass; else fail "$2"; fi; }

# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/flock.sh"
exec 6>>"$LK_FILE"; himmel_flock -n 6 || fail "lk1: setup: cannot take the lock"
lk_run 28 "lk1: another process holds the PR's lock → exit 28"
no_merge_call "lk1: no merge call"
assert_audit_has "lk1: audited" "SKIPPED reason=press-held"
lk_run 0 "lk5: a dry run while the lock is held runs its gates and exits as before" -- --dry-run
assert_audit_has "lk5: DRYRUN recorded" "DRYRUN would-merge"
exec 6>&-

lk2_hook="$MOG_SUITE_TMP/lk2-second.sh"
cat > "$lk2_hook" <<'EOF'
#!/usr/bin/env bash
bash "$1/scripts/handover/merge-on-green.sh" >"$1/second.out" 2>&1
echo $? >"$1/second.rc"
EOF
lk2_station="$MOG_SUITE_TMP/lk2-station.sh"
printf '#!/usr/bin/env bash\necho $$ >"%s"\nexec sleep 20\n' "$MOG_SUITE_TMP/lk2-station.pid" > "$lk2_station"; chmod +x "$lk2_station"
lk2_setup() { printf '#!/usr/bin/env bash\nexit 1\n' > "$1/bin/systemd-run" && chmod +x "$1/bin/systemd-run"; }
MOG_STATION="$lk2_station" MOG_ANCHOR_SETUP=lk2_setup STUB_NWO=yotamleo-org/Himmel STUB_MERGE_HOOK="$lk2_hook" \
    lk_run 0 "lk2: two real presses of one PR: the first merges"
if [ "$(cat "$LAST_TMP/second.rc" 2>/dev/null)" = 28 ]; then pass; else fail "lk2: the second press did not exit 28 ($(cat "$LAST_TMP/second.rc" 2>/dev/null): $(cat "$LAST_TMP/second.out" 2>/dev/null))"; fi
lk_merges 1 "lk2: one merge call"
if [ "$(grep -c 'MERGED repo=' "$LAST_AUDIT")" -eq 1 ]; then pass; else fail "lk2: the post-merge steps did not run exactly once ($(cat "$LAST_AUDIT"))"; fi # read-sink-ok: the audit log this suite set up
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$MOG_SUITE_TMP/lk2-station.pid" ] && break; sleep 0.2; done
lk2_pid=$(cat "$MOG_SUITE_TMP/lk2-station.pid" 2>/dev/null)
if [ -n "$lk2_pid" ] && kill -0 "$lk2_pid" 2>/dev/null; then pass; else fail "lk2: the background station stub is not running, so the lock check proves nothing"; fi
if lk_free "$LK_REPO/.git/merge-on-green.yotamleo-org-Himmel.77.lock"; then pass; else fail "lk2: the lock is still held after the first press exited"; fi
[ -z "$lk2_pid" ] || kill "$lk2_pid" 2>/dev/null

STUB_STATE_SECOND=MERGED lk_run 0 "lk3: the PR is MERGED by the time the lock is taken → already merged" -- --go "$LK_REPO/77.abc123def456"
assert_audit_has "lk3: the not-open exit" "NOOP reason=pr-not-open state=MERGED"
assert_err_has "lk3: says already merged" "already merged"
no_merge_call "lk3: no merge call"
assert_clear_not_invoked "lk3: no post-merge step"

STUB_AUTOMERGE_JSON='{"enabledAt":"2026-12-22T00:00:00Z"}' lk_run 28 "lk4: GitHub auto-merge is armed → exit 28"
no_merge_call "lk4: no merge call"
assert_audit_has "lk4: audited" "SKIPPED reason=auto-merge-armed"
STUB_AUTOMERGE_FAIL=1 lk_run 28 "st4: the auto-merge state cannot be read → exit 28"
no_merge_call "st4: no merge call"
st5_gate="$MOG_SUITE_TMP/go-gate-nostop.sh"
sed 's/^go_stop_file() {$/go_stop_file_gone() {/' "$SCRIPT_DIR/../lib/go-gate.sh" > "$st5_gate"
GO_GATE_SRC="$st5_gate" lk_run 28 "st5: go_stop_file is not loaded → exit 28"
no_merge_call "st5: no merge call"

: > "$ST_CP/off.merge"
lk_run 28 "st1: off.merge → exit 28"
no_merge_call "st1: no merge call"
assert_err_has "st1: names the file" "$ST_CP/off.merge"
assert_audit_has "st1: audited by the file's name" "SKIPPED reason=off.merge"
lk_run 0 "st1: a dry run with off.merge exits as before" -- --dry-run
assert_audit_has "st1: the dry run still answers" "DRYRUN would-merge"
assert_err_has "st1: the dry run names the file" "$ST_CP/off.merge"
rm -f "$ST_CP/off.merge"
st_late="$MOG_SUITE_TMP/st-late"; mkdir -p "$st_late"; : > "$st_late/off.merge"
STUB_LAND_FROM="$st_late" STUB_LAND_TO="$ST_CP" lk_run 28 "st1: off.merge appearing before the merge call → exit 28"
no_merge_call "st1: late: no merge call"
rm -f "$ST_CP/off.merge"

: > "$ST_CP/off.pr-77"
lk_run 28 "st2: a hand press on a PR with off.pr-77 → exit 28"
no_merge_call "st2: no merge call"
assert_err_has "st2: names the file" "$ST_CP/off.pr-77"
rm -f "$ST_CP/off.pr-77"; : > "$ST_CP/off.pr-78"
lk_run 0 "st2: another PR's stop file does not stop it"
rm -f "$ST_CP/off.pr-78"
lk_run 0 "st2: with the file gone → merged"

for st_name in merge pr-77; do
    st_late="$MOG_SUITE_TMP/st3-$st_name"; mkdir -p "$st_late"; : > "$st_late/off.$st_name"
    STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_LAND_FROM="$st_late" STUB_LAND_TO="$ST_CP" STUB_LAND_ON_CHECKS=1 \
        STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 \
        lk_run 28 "st3: off.$st_name appearing during the wait for a restarted check → exit 28"
    lk_merges 1 "st3 ($st_name): only the refused merge call"
    assert_audit_has "st3 ($st_name): the wait ran" "RESTART-PROBE result=restart"
    assert_status_row "st3 ($st_name): the restart row records the stop" '.event == "merge-restart" and .result == "stop-refused"'
    rm -f "$ST_CP/off.$st_name"
done

tp_mint --trust-reviewed judge-N9 77 "$GO_SHA"
MOG_ANCHOR_BEHIND=1 STUB_LOCK_PROBE=1 tp_run 0 "lk6: after the anchor fast-forward restart the lock is taken again"
assert_audit_has "lk6: the restart happened" "ANCHOR fast-forwarded"
if [ "$(cat "$LAST_GH_LOG.lock" 2>/dev/null)" = held ]; then pass; else fail "lk6: the lock was not held at the merge call ($(cat "$LAST_GH_LOG.lock" 2>/dev/null))"; fi
rm -f "$TP_GO/77.$GO_SHA"

MERGE_STATIC_RECHECK=1 STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 0 "3895-g: no trust list on a non-harness repo → merged"
assert_audit_has "3895-g: not-adopted is audited" "trust=not-adopted"
assert_audit_has "3895-g: the static re-check is skipped for another repo" "STATIC-RECHECK skipped reason=other-repo"
assert_gh_has "3895-g: the repo's settings are read" "api repos/other/repo/contents/.claude/settings.json?ref=main"
MOG_ANCHOR_URL=git@gh-alias:owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h: no trust list, anchor origin is an SSH alias → exit 21"
MOG_ANCHOR_URL=https://notgithub.com/owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h2: no trust list, anchor origin host only ends in github.com → exit 21"
MOG_ANCHOR_URL=https://evil.example/github.com/owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 21 "3895-h3: no trust list, github.com only in the origin path → exit 21"
MOG_ANCHOR_URL=git@github.com:owner/repo.git STUB_NWO=other/repo STUB_TRUST_LIST_404=1 \
    tp_run 0 "3895-h4: no trust list, scp-form github.com origin names another repo → merged"

TURN_LOCK="$HOME/.himmel/state/merge-on-green.owner-repo.turn.lock"
mkdir -p "$HOME/.himmel/state/cp"
turn_checks() { if [ "$(cat "$LAST_TMP/scripts/check-ci.count" 2>/dev/null)" = "$1" ]; then pass; else fail "$2 (check-ci ran $(cat "$LAST_TMP/scripts/check-ci.count" 2>/dev/null) times)"; fi; }
turn_hold_for() {
    rm -f "$MOG_SUITE_TMP/turn.held"
    ( . "$SCRIPT_DIR/../lib/flock.sh"; exec 4>>"$TURN_LOCK"; himmel_flock -n 4 || exit 1; : > "$MOG_SUITE_TMP/turn.held"; exec sleep "$1" ) &
    TURN_HOLDER=$!
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -e "$MOG_SUITE_TMP/turn.held" ] && return 0; sleep 0.1; done
    fail "turn: setup: the lock was not taken"
}

turn_hold_for 30
MERGE_TURN_WAIT=1 run_mog 31 "T1: another merge has the turn → exit 31"
no_merge_call "T1: no merge call"
assert_gh_lacks "T1: the trust-path gate was not reached" "contents/scripts/ci/ci-trust-paths.txt"
assert_audit_has "T8: the wait bound ends the run" "SKIPPED reason=turn-busy"
kill "$TURN_HOLDER" 2>/dev/null; wait "$TURN_HOLDER" 2>/dev/null

turn_hold_for 10
run_mog 0 "T1: the second merge goes on when the turn is free"
turn_checks 2 "T3: after a wait check-ci runs a second time"
turn_hold_for 10
STUB_CI_RCS="0 1" run_mog 14 "T3: a check that went red during the wait → refused"
no_merge_call "T3: no merge call"

MOG_ANCHOR_GIT=1 run_mog 0 "T6: a lone merge with main unmoved"
turn_checks 1 "T6: no last look"

follow_setup() {
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    printf 'x\n' > "$1/t6-next" && $g -C "$1" add t6-next && $g -C "$1" commit -qm next \
        && $g -C "$1" branch follow-next && $g -C "$1" reset -q --hard HEAD~1
}
follow_hook="$MOG_SUITE_TMP/follow.sh"
cat >"$follow_hook" <<'EOF'
#!/usr/bin/env bash
git -C "$1" push -q origin "follow-next:refs/heads/$(git -C "$1" symbolic-ref --short HEAD)"
EOF
MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=follow_setup STUB_MERGE_HOOK="$follow_hook" run_mog 0 "T6: main moves by this merge"
follow_want="$(git -C "$LAST_TMP" rev-parse --verify -q follow-next)"
if [ -n "$follow_want" ] && [ "$(git -C "$LAST_TMP" rev-parse HEAD)" = "$follow_want" ]; then pass; else fail "T6: the main folder was not brought up to date after the merge"; fi

turn_setup() {
    local g="git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null"
    mkdir -p "$1/scripts/ci" && printf '^scripts/lib/\n' > "$1/scripts/ci/ci-trust-paths.txt" \
        && $g -C "$1" add scripts/ci && $g -C "$1" commit -qm list && $g -C "$1" push -q origin HEAD \
        && printf 'x\n' > "$1/$TURN_MOVED" && $g -C "$1" add "$TURN_MOVED" && $g -C "$1" commit -qm moved \
        && $g -C "$1" push -q origin HEAD && $g -C "$1" reset -q --hard HEAD~1
}
turn_moved() { TURN_MOVED="$1"; shift; MOG_ANCHOR_GIT=1 MOG_ANCHOR_SETUP=turn_setup run_mog "$@"; }
turn_moved scripts/lib/t4-new.sh 31 "T4: a trust-listed file moved on main → exit 31"
no_merge_call "T4: no merge call"
assert_audit_has "T4: audited" "SKIPPED reason=turn-gate-code-old"
turn_moved t4-other 0 "T4: another file moved on main → merged"
turn_checks 2 "T4: main moved, so the last look ran"
STUB_CI_RCS="0 7" turn_moved t5-other 31 "T5: a pending last look → exit 31"
turn_checks 2 "T5: the pending look was not watched"
STUB_CI_RCS="0 6" turn_moved t5-other 31 "T5: a merge-state-blocked last look → exit 31"
turn_checks 2 "T5: the blocked look was not watched"

STUB_PR_TITLE='fix(x): [ACME-1] turn' STUB_CI_RC=1 run_mog 14 "T7: a refusal after check-ci"
if [ "$(grep -cF -- "--event ci-exit" "$LAST_TMP/funnel.log" 2>/dev/null)" = 1 ]; then pass; else fail "T7: one ci-exit note (funnel log: $(cat "$LAST_TMP/funnel.log" 2>/dev/null))"; fi
STUB_PR_TITLE='fix(x): [ACME-1] turn' run_mog 0 "T7: a merge"
if grep -qF -- "--event ci-exit" "$LAST_TMP/funnel.log" 2>/dev/null; then fail "T7: a merge posts no ci note"; else pass; fi

turn_hook="$MOG_SUITE_TMP/turn-kill.sh"
cat >"$turn_hook" <<'EOF'
#!/usr/bin/env bash
kill -9 "$(bash "$MOG_VICTIM_SH")"
. "$TURN_FLOCK_LIB"
for _ in 1 2 3 4 5 6 7 8 9 10; do
    ( exec 4>>"$TURN_LOCK"; himmel_flock -n 4 ) && { echo free > "$TURN_OUT"; exit 0; }
    sleep 0.5
done
echo held > "$TURN_OUT"
EOF
TURN_LOCK="$TURN_LOCK" TURN_OUT="$MOG_SUITE_TMP/turn.out" TURN_FLOCK_LIB="$SCRIPT_DIR/../lib/flock.sh" \
    MERGE_ON_GREEN_FULL_OUTPUT=1 STUB_MERGE_HOOK="$turn_hook" run_mog 137 "T2: the merge process is killed inside its turn"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$MOG_SUITE_TMP/turn.out" ] && break; sleep 0.5; done
if [ "$(cat "$MOG_SUITE_TMP/turn.out" 2>/dev/null)" = free ]; then pass; else fail "T2: a dead merge process kept the turn while its child ran"; fi

turn_hold_for 4
(
    f=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
        for c in $(pgrep -f 'flock -w 47 9'); do
            p=$c
            while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$p" != "$$" ]; do p=$(ps -o ppid= -p "$p" | tr -d ' '); done
            [ "$p" != "$$" ] || { f=$c; break; }
        done
        [ -z "$f" ] || break
        sleep 0.2
    done
    [ -n "$f" ] || exit 0
    h=$(ps -o ppid= -p "$f" | tr -d ' ')
    m=$(ps -o ppid= -p "$h" | tr -d ' ')
    [ -z "$m" ] || [ "$m" -le 1 ] || kill -9 "$m"
) &
turn_killer=$!
MERGE_TURN_WAIT=47 MERGE_ON_GREEN_FULL_OUTPUT=1 run_mog 137 "T2: the merge process is killed while it waits for the turn"
wait "$turn_killer" "$TURN_HOLDER" 2>/dev/null
if ( . "$SCRIPT_DIR/../lib/flock.sh"; exec 4>>"$TURN_LOCK"; himmel_flock -w 5 4 ); then pass; else fail "T2: a merge killed while waiting left the turn held"; fi

tp_readme='[{"filename":"README.md"}]'
tp_mint 77 "$GO_SHA"
turn_go() { STUB_PR_FILES_JSON="$tp_readme" tp_run "$@" -- --go "$TP_GO/77.$GO_SHA"; }
STUB_HOLD_LABELS=held turn_go 17 "T3: a hold label → exit 17"
no_merge_call "T3: hold label: no merge call"
assert_audit_has "T3: the hold is audited" "phase=merge-hold"
STUB_HOLD_JIRA_FAIL=1 turn_go 31 "T8: Jira cannot be read in the hold read → exit 31"
no_merge_call "T8: no merge call"
turn_doc="$MOG_SUITE_TMP/turn-chief.md"
printf '## Live state\n\n- merge-hold: 77\n' > "$turn_doc"
: > "$MOG_SUITE_TMP/turn-empty.md"
jq -n --arg a "$MOG_SUITE_TMP/turn-empty.md" --arg b "$turn_doc" \
    '{v: 1, chiefs: {one: {nwo: "owner/repo", doc: $a}, two: {nwo: "owner/repo", doc: $b}}}' > "$HOME/.himmel/state/cp/chief-target.json"
HIMMEL_BUS_NAME=worker-x turn_go 17 "T3: a merge-hold line in a second chief's document → exit 17"
no_merge_call "T3: merge-hold: no merge call"
printf 'not json' > "$HOME/.himmel/state/cp/chief-target.json"
turn_go 31 "T8: a register that is not whole → exit 31"
rm -f "$HOME/.himmel/state/cp/chief-target.json"

turn_land="$MOG_SUITE_TMP/turn-land"; mkdir -p "$turn_land"
printf 'held\n' > "$turn_land/hold-labels"
STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_LAND_FROM="$turn_land" STUB_LAND_TO="$HOME/.himmel/state" STUB_LAND_ON_CHECKS=1 \
    STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 turn_go 17 "T3: a hold label appearing before the retry → exit 17"
lk_merges 1 "T3: only the refused merge call"
rm -f "$HOME/.himmel/state/hold-labels"
turn_unhold="$MOG_SUITE_TMP/turn-unhold.sh"
cat >"$turn_unhold" <<'EOF'
#!/usr/bin/env bash
victim=$(bash "$MOG_VICTIM_SH")
mine=" " p=$$
while [ -n "$p" ] && [ "$p" -gt 1 ]; do mine="$mine$p "; p=$(ps -o ppid= -p "$p" | tr -d ' '); done
for c in $(pgrep -P "$victim"); do
    case "$mine" in *" $c "*) continue ;; esac
    case "$(ps -o args= -p "$c")" in *merge-on-green.sh*) kill -9 "$c" ;; esac
done
EOF
STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_ON_CHECKS_CMD="$turn_unhold" \
    STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 turn_go 31 "T3: the holder is found dead before the retry → exit 31"
lk_merges 1 "T3: dead holder: only the refused merge call"
assert_audit_has "T3: the dead holder is audited" "SKIPPED reason=turn-holder-dead"
STUB_NWO=other/repo STUB_TRUST_LIST_404=1 tp_run 0 "T3: a pull request of another repository → merged"
turn_checks 2 "T3: another repository always gets the last look"

turn_land="$MOG_SUITE_TMP/turn-land-go"; mkdir -p "$turn_land"
{ cat "$TP_GO/77.$GO_SHA"; echo; } > "$turn_land/77.$GO_SHA"
STUB_PR_TITLE='fix(x): [ACME-1] restart' STUB_LAND_FROM="$turn_land" STUB_LAND_TO="$TP_GO" STUB_LAND_ON_CHECKS=1 \
    STUB_MERGE_POLICY_REFUSED_TIMES=1 STUB_REQ_CHECKS_PENDING_TIMES=1 turn_go 17 "T3: a changed GO file before the retry → exit 17"
lk_merges 1 "T3: GO: only the refused merge call"
assert_audit_has "T3: the changed GO is audited" "phase=chief-go-late"
rm -f "$TP_GO/77.$GO_SHA"
rm -rf "$TP_ROOT"

RC5_TRUNC_GOGATE=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc127-gogate.XXXXXX")
head -n 29 "$SCRIPT_DIR/../lib/go-gate.sh" > "$RC5_TRUNC_GOGATE"
if grep -q '^go_gate()' "$RC5_TRUNC_GOGATE"; then
    fail "RC-5 setup: go-gate.sh header grew past line 29 — the truncated copy still defines go_gate, so this control no longer exercises a missing-symbol source"
elif ! grep -q '^chief_worker()' "$RC5_TRUNC_GOGATE"; then
    fail "RC-5 setup: go-gate.sh's chief_worker() no longer fits in the first 29 lines — the truncated copy would fail the new chief_worker lib-missing check instead of exercising the go_gate missing-symbol source this control targets"
else
    RC5_PRE_SHA=6749462a6c22911d748b8a39254fbd86bdf14ece
    rc5_pre_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc127-pre.XXXXXX")
    cp "$SCRIPT_DIR/fixtures/red-control/merge-on-green.pre-rc127-fix.sh" "$rc5_pre_mutant" 2>/dev/null
    if [ ! -s "$rc5_pre_mutant" ]; then
        fail "RC-5 setup: could not extract the pre-round-3-fix merge-on-green.sh from head $RC5_PRE_SHA"
    else
        rc5_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-go.XXXXXX")
        rc5_go_root=$(cd "$rc5_go_root" && pwd)
        rc5_sha=0123456789abcdef0123456789abcdef01234567
        rc5_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-fixture.XXXXXX")
        rc5_gh="$rc5_tmp/gh.log"; : > "$rc5_gh"
        rc5_clear="$rc5_tmp/clear.log"; : > "$rc5_clear"
        rc5_audit="$rc5_tmp/audit.log"
        MOG_SRC="$rc5_pre_mutant" GO_GATE_SRC="$RC5_TRUNC_GOGATE" mog_build_fixture "$rc5_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc5_tmp" \
            --env GH_LOG="$rc5_gh" --env CLEAR_LOG="$rc5_clear" --env MERGE_ON_GREEN_LOG="$rc5_audit" \
            --env PATH="$rc5_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc5_go_root" --env STUB_SHA="$rc5_sha" \
            -- bash "$rc5_tmp/scripts/handover/merge-on-green.sh"
        rc5_merged=no
        grep -Eq '^pr merge( |$)' "$rc5_gh" 2>/dev/null && rc5_merged=yes
        if red_control_assert --label "ACME-3142-RC127-MOG-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc5_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "pre-round-3-fix merge-on-green.sh (head $RC5_PRE_SHA) tested go_rc = \"2\" only; a truncated go-gate.sh sources cleanly but never defines go_gate, so the call fails with rc=127, the test is false, and the chief-GO gate never fires — same fixture as 2919-a (chief worker, no GO file), which the shipped script refuses"
        then
            pass
        else
            fail "RC-5 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc5_tmp" "$rc5_go_root"

        rc5_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-post.XXXXXX")
        rc5_post_gh="$rc5_post_tmp/gh.log"; : > "$rc5_post_gh"
        rc5_post_clear="$rc5_post_tmp/clear.log"; : > "$rc5_post_clear"
        rc5_post_audit="$rc5_post_tmp/audit.log"
        rc5_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc127-post-go.XXXXXX")
        rc5_post_go_root=$(cd "$rc5_post_go_root" && pwd)
        GO_GATE_SRC="$RC5_TRUNC_GOGATE" mog_build_fixture "$rc5_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc5_post_err="$rc5_post_tmp/stderr.log"
        (
            cd "$rc5_post_tmp" && \
            GH_LOG="$rc5_post_gh" CLEAR_LOG="$rc5_post_clear" MERGE_ON_GREEN_LOG="$rc5_post_audit" \
            PATH="$rc5_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc5_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc5_post_go_root" STUB_SHA="$rc5_sha" \
            bash "$rc5_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc5_post_err"
        rc5_post_rc=$?
        if [ "$rc5_post_rc" -eq 17 ] && grep -qi "not defined" "$rc5_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc5_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-5 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc5_post_rc stderr=$(cat "$rc5_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc5_post_tmp" "$rc5_post_go_root"
    fi
    rm -f "$rc5_pre_mutant"
fi
rm -f "$RC5_TRUNC_GOGATE"

RC67_TRUNC_GOGATE=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc67-gogate.XXXXXX")
head -n 29 "$SCRIPT_DIR/../lib/go-gate.sh" > "$RC67_TRUNC_GOGATE"
if grep -q '^go_gate()' "$RC67_TRUNC_GOGATE"; then
    fail "RC-6/RC-7 setup: go-gate.sh header grew past line 29 — the truncated copy still defines go_gate, so this control no longer exercises a missing-symbol source"
elif ! grep -q '^chief_worker()' "$RC67_TRUNC_GOGATE"; then
    fail "RC-6/RC-7 setup: go-gate.sh's chief_worker() no longer fits in the first 29 lines — the truncated copy would fail the new chief_worker lib-missing check instead of exercising the go_gate missing-symbol source this control targets"
else
    RC67_PRE_SHA=6fe4ad205612f59c71c8354ff9f5981c5d23bb5f
    rc67_pre_mutant=$(mktemp "${TMPDIR:-/tmp}/mog-3142-rc67-pre.XXXXXX")
    cp "$SCRIPT_DIR/fixtures/red-control/merge-on-green.pre-rc4-fix.sh" "$rc67_pre_mutant" 2>/dev/null
    if [ ! -s "$rc67_pre_mutant" ]; then
        fail "RC-6/RC-7 setup: could not extract the pre-round-4-fix merge-on-green.sh from head $RC67_PRE_SHA"
    else
        rc67_sha=0123456789abcdef0123456789abcdef01234567

        rc6_bin=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-bin.XXXXXX")
        cat > "$rc6_bin/go_gate" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
        chmod +x "$rc6_bin/go_gate"

        rc6_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-go.XXXXXX")
        rc6_go_root=$(cd "$rc6_go_root" && pwd)
        rc6_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-fixture.XXXXXX")
        rc6_gh="$rc6_tmp/gh.log"; : > "$rc6_gh"
        rc6_clear="$rc6_tmp/clear.log"; : > "$rc6_clear"
        rc6_audit="$rc6_tmp/audit.log"
        MOG_SRC="$rc67_pre_mutant" GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc6_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc6_tmp" \
            --env GH_LOG="$rc6_gh" --env CLEAR_LOG="$rc6_clear" --env MERGE_ON_GREEN_LOG="$rc6_audit" \
            --env PATH="$rc6_bin:$rc6_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc6_go_root" --env STUB_SHA="$rc67_sha" \
            -- bash "$rc6_tmp/scripts/handover/merge-on-green.sh"
        rc6_merged=no
        grep -Eq '^pr merge( |$)' "$rc6_gh" 2>/dev/null && rc6_merged=yes
        if red_control_assert --label "ACME-3142-RC6-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc6_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "round-3-shipped merge-on-green.sh (head $RC67_PRE_SHA) used \`command -v go_gate\`, which finds a PATH executable named go_gate exactly as readily as a sourced function; against a truncated go-gate.sh plus a PATH-executable go_gate that exits 0, the script calls that executable, treats go_rc=0 as a real GO, and merges with no go_gate function ever having run"
        then
            pass
        else
            fail "RC-6 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc6_tmp" "$rc6_go_root"

        rc6_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-post-go.XXXXXX")
        rc6_post_go_root=$(cd "$rc6_post_go_root" && pwd)
        rc6_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc6-post.XXXXXX")
        rc6_post_gh="$rc6_post_tmp/gh.log"; : > "$rc6_post_gh"
        rc6_post_clear="$rc6_post_tmp/clear.log"; : > "$rc6_post_clear"
        rc6_post_audit="$rc6_post_tmp/audit.log"
        GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc6_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc6_post_err="$rc6_post_tmp/stderr.log"
        (
            cd "$rc6_post_tmp" && \
            GH_LOG="$rc6_post_gh" CLEAR_LOG="$rc6_post_clear" MERGE_ON_GREEN_LOG="$rc6_post_audit" \
            PATH="$rc6_bin:$rc6_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc6_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc6_post_go_root" STUB_SHA="$rc67_sha" \
            bash "$rc6_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc6_post_err"
        rc6_post_rc=$?
        if [ "$rc6_post_rc" -eq 17 ] && grep -qi "not defined" "$rc6_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc6_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-6 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc6_post_rc stderr=$(cat "$rc6_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc6_post_tmp" "$rc6_post_go_root"
        rm -rf "$rc6_bin"

        # shellcheck disable=SC2329,SC2317  # invoked indirectly via export -f in a child bash process (rc7 fixture)
        go_gate() { exit 0; }
        export -f go_gate

        rc7_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-go.XXXXXX")
        rc7_go_root=$(cd "$rc7_go_root" && pwd)
        rc7_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-fixture.XXXXXX")
        rc7_gh="$rc7_tmp/gh.log"; : > "$rc7_gh"
        rc7_clear="$rc7_tmp/clear.log"; : > "$rc7_clear"
        rc7_audit="$rc7_tmp/audit.log"
        MOG_SRC="$rc67_pre_mutant" GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc7_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        red_control_run --cwd "$rc7_tmp" \
            --env GH_LOG="$rc7_gh" --env CLEAR_LOG="$rc7_clear" --env MERGE_ON_GREEN_LOG="$rc7_audit" \
            --env PATH="$rc7_tmp/bin:$PATH" --env MERGE_ON_GREEN_SLEEP_CMD=: \
            --env HIMMEL_CONSOLE_LEG=1 --env HANDOVER_DIR="$rc7_go_root" --env STUB_SHA="$rc67_sha" \
            -- bash "$rc7_tmp/scripts/handover/merge-on-green.sh"
        rc7_merged=no
        grep -Eq '^pr merge( |$)' "$rc7_gh" 2>/dev/null && rc7_merged=yes
        if red_control_assert --label "ACME-3142-RC7-RC" --expect-rc 0 \
            --observed     "rc=$RED_CONTROL_RC merged=$rc7_merged" \
            --expect-wrong "rc=0 merged=yes" \
            --correct      "rc=17 merged=no" \
            --note "round-3-shipped merge-on-green.sh (head $RC67_PRE_SHA) used \`command -v go_gate\` with no unset -f before sourcing; an inherited export -f go_gate in the launching shell is a real bash function, so command -v finds it exactly like one the file just defined, and a truncated go-gate.sh never overrides it"
        then
            pass
        else
            fail "RC-7 mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
        rm -rf "$rc7_tmp" "$rc7_go_root"

        rc7_post_go_root=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-post-go.XXXXXX")
        rc7_post_go_root=$(cd "$rc7_post_go_root" && pwd)
        rc7_post_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-3142-rc7-post.XXXXXX")
        rc7_post_gh="$rc7_post_tmp/gh.log"; : > "$rc7_post_gh"
        rc7_post_clear="$rc7_post_tmp/clear.log"; : > "$rc7_post_clear"
        rc7_post_audit="$rc7_post_tmp/audit.log"
        GO_GATE_SRC="$RC67_TRUNC_GOGATE" mog_build_fixture "$rc7_post_tmp" || { echo "FAIL: mog_build_fixture setup" >&2; exit 1; }
        rc7_post_err="$rc7_post_tmp/stderr.log"
        (
            cd "$rc7_post_tmp" && \
            GH_LOG="$rc7_post_gh" CLEAR_LOG="$rc7_post_clear" MERGE_ON_GREEN_LOG="$rc7_post_audit" \
            PATH="$rc7_post_tmp/bin:$PATH" MERGE_ON_GREEN_SLEEP_CMD=: \
            HIMMEL_REPO="$rc7_post_tmp" \
            HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$rc7_post_go_root" STUB_SHA="$rc67_sha" \
            bash "$rc7_post_tmp/scripts/handover/merge-on-green.sh"
        ) >/dev/null 2>"$rc7_post_err"
        rc7_post_rc=$?
        if [ "$rc7_post_rc" -eq 17 ] && grep -qi "not defined" "$rc7_post_err" \
            && grep -q "phase=chief-go-symbol-missing" "$rc7_post_audit" 2>/dev/null; then
            pass
        else
            fail "RC-7 post-fix: expected exit 17 naming 'not defined' + phase=chief-go-symbol-missing, got rc=$rc7_post_rc stderr=$(cat "$rc7_post_err" 2>/dev/null)"
        fi
        rm -rf "$rc7_post_tmp" "$rc7_post_go_root"
        unset -f go_gate
    fi
    rm -f "$rc67_pre_mutant"
fi
rm -f "$RC67_TRUNC_GOGATE"

ob_tmp=$(mktemp -d "${TMPDIR:-/tmp}/mog-owe spool.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
ob_day() { python3 -I -c 'import datetime, sys; print(datetime.datetime.now(datetime.timezone.utc).date() + datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
ob_d2=$(ob_day 2); ob_d3=$(ob_day 3)
ob_arrow=$'\xe2\x86\x92'
ob_proof="the live proof: owed $ob_arrow proof by $ob_d2"
ob_operator="rotate the key: owed -> operator by $ob_d3"
ob_body=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n- '"$ob_operator"$'\n'
ob_key=ACME-374
ob_id() { printf '%s\n' "$ob_key" 91 "$1" "$2" "$3" | sha256sum | cut -d' ' -f1; }
ob_spool() { printf '%s' "$ob_tmp/$1/ts/owe-spool.jsonl"; }
ob_merge() {
    local case="$1"; shift
    mkdir -p "$ob_tmp/$case/handover"
    [ -n "${OB_TS:-}" ] || mkdir -p "$ob_tmp/$case/ts"
    HIMMEL_CONSOLE_DOC='' HIMMEL_CONSOLE_NAME='' MOG_TS_DIR="${OB_TS:-$ob_tmp/$case/ts}" HANDOVER_DIR="$ob_tmp/$case/handover" USER_SLUG=zed \
        HANDOVER_REGISTRY="$ob_tmp/none.json" STUB_JIRA_BUILD=1 STUB_PR_TITLE="${STUB_PR_TITLE:-feat(jira): [ACME-374] reconciler}" STUB_NUM=91 \
        run_mog "$@"
}
ob_spooled() {
    if jq -e -s --arg k "$ob_key" --arg p "$ob_proof" --arg o "$ob_operator" --arg d2 "$ob_d2" --arg d3 "$ob_d3" \
        --arg ip "$(ob_id proof "$ob_d2" "$ob_proof")" --arg io "$(ob_id operator "$ob_d3" "$ob_operator")" '
        length == 2 and all(.kind == "owed" and .schema == 1 and .key == $k and .pr == 91 and .repo == "owner/repo"
            and .metadata.wake == "complete the accepted PR #91 remainder" and .metadata.action == "next-step")
        and (.[0] | .who == "proof" and .due == $d2 and .text == $p and .identity == $ip
            and .metadata.actor == "proof" and .metadata.capability == "read-only proof worker")
        and (.[1] | .who == "operator" and .due == $d3 and .text == $o and .identity == $io and .metadata.actor == "operator")' \
        "$(ob_spool "$1")" >/dev/null 2>&1; then pass
    else fail "$2 (spool: $(cat "$(ob_spool "$1")" 2>/dev/null))"; fi
}
ob_owe_miss() {
    if jq -e -s --arg k "$ob_key" 'map(select(.event == "owe-miss" and .key == $k and .pr == "91")) | length == 1' \
        "$ob_tmp/$1/ts/status-events.jsonl" >/dev/null 2>&1; then pass
    else fail "$2 (status rows: $(cat "$ob_tmp/$1/ts/status-events.jsonl" 2>/dev/null))"; fi
}

STUB_PR_BODY="$ob_body" ob_merge a 0 "10194b: an owed partial merge with no chief doc spools its two lines"
ob_spooled a "10194b: the spool holds both owed lines with key, PR, who, due, text, identity and metadata"
assert_audit_has "10194b: the MERGED line says the two lines were spooled" "owe=spooled:2"
if [ -z "$(find "$ob_tmp/a" "$LAST_TMP" -name owed.jsonl 2>/dev/null)" ]; then pass
else fail "10194b: the merge wrote an owed ledger: $(find "$ob_tmp/a" "$LAST_TMP" -name owed.jsonl)"; fi

STUB_PR_BODY=$'Remaining: slice 2\n## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n- '"$ob_operator"$'\n' \
    ob_merge b 0 "10194b: a body with one Remaining: line and two owed lines merges"
ob_spooled b "10194b: a body with one Remaining: line and two owed lines spools both"
assert_audit_has "10194b: the mixed body's MERGED line says spooled:2" "owe=spooled:2"

mkdir -p "$(ob_spool c)"
STUB_PR_BODY="$ob_body" ob_merge c 26 "10194b: an unwritable spool: the merge refuses before it merges (exit 26)"
assert_audit_has "10194b: an unwritable spool is refused as unspoolable" "REFUSED reason=partial-owed-unspoolable"
assert_gh_lacks "10194b: an unwritable spool never reaches pr merge" "pr merge"
assert_err_has "10194b: an unwritable spool's refusal names the spool" "owe-spool.jsonl"
if [ ! -s "$ob_tmp/c/ts/status-events.jsonl" ] || jq -e -s 'map(select(.event == "owe-miss")) | length == 0' "$ob_tmp/c/ts/status-events.jsonl" >/dev/null; then pass
else fail "10194b: a refusal before the merge writes no owe-miss row"; fi

mkdir -p "$ob_tmp/d/ts"
printf '{"kind":"claim","schema":1}\n' > "$(ob_spool d)"
ob_sum=$(cksum < "$(ob_spool d)")
python3 -I -c 'import fcntl, os, sys, time
held = open(sys.argv[1], "a")
fcntl.flock(held, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
end = time.time() + 120
while not os.path.exists(sys.argv[3]) and time.time() < end:
    time.sleep(0.05)' "$(ob_spool d)" "$ob_tmp/d/held" "$ob_tmp/d/release" &
ob_holder=$!
ob_wait=0
while [ ! -e "$ob_tmp/d/held" ] && [ "$ob_wait" -lt 200 ]; do sleep 0.05; ob_wait=$((ob_wait + 1)); done
if [ -e "$ob_tmp/d/held" ]; then
    OWE_SPOOL_LOCK_WAIT=1 STUB_PR_BODY="$ob_body" ob_merge d 26 "10194b: a spool lock held past OWE_SPOOL_LOCK_WAIT=1: the merge refuses before it merges (exit 26)"
    assert_gh_lacks "10194b: a held lock never reaches pr merge" "pr merge"
    if [ "$(cksum < "$(ob_spool d)")" = "$ob_sum" ]; then pass; else fail "10194b: a held lock changed the spool: $(cat "$(ob_spool d)")"; fi
else
    fail "10194b setup: the lock holder never took the spool lock"
fi
: > "$ob_tmp/d/release"
wait "$ob_holder" 2>/dev/null

STUB_MERGE_FAIL=1 STUB_PR_BODY="$ob_body" ob_merge e 0 "10194b: a merge gh reported as failed but found MERGED"
if grepq "$(grep -F 'MERGED ' "$LAST_AUDIT" 2>/dev/null | grep -F 'gh-exit=')" -F 'owe=spooled:2'; then pass
else fail "10194b: the confirmed merge with a non-zero gh exit carries owe= on its MERGED line"; fi
ob_spooled e "10194b: the non-zero gh exit merge still spools both lines"

STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n' ob_merge f 0 "10194b control: a contract-yes merge" -- --jira-transition
assert_audit_has "10194b control: a contract-yes merge is owe=none" "owe=none"
if [ -e "$(ob_spool f)" ]; then fail "10194b control: a contract-yes merge wrote the spool ($(cat "$(ob_spool f)"))"; else pass; fi
STUB_PR_BODY=$'Remaining: slice 2\n' ob_merge g 0 "10194b control: a partial merge with only a Remaining: line"
assert_audit_has "10194b control: a Remaining:-only merge is owe=none" "owe=none"
if [ -e "$(ob_spool g)" ]; then fail "10194b control: a Remaining:-only merge wrote the spool ($(cat "$(ob_spool g)"))"; else pass; fi

ob_sep=$'\037'
ob_spool_empty() { if [ -s "$(ob_spool "$1")" ]; then fail "$2 (spool: $(cat "$(ob_spool "$1")"))"; else pass; fi; }
ob_premerge() {
    mkdir -p "$ob_tmp/$1/ts"
    jq -nc --arg c "$2" --arg n "${3:-}" '{ts:"t",event:"merge",key:"ACME-374",pr:"91",head:"abc123def456",repo:"owner/repo",contract:$c,result:"pending",stage:"pre-merge"} + (if $n == "" then {} else {owed_n:$n} end)' \
        >> "$ob_tmp/$1/ts/status-events.jsonl"
}
ob_lib() {
    cp "$SCRIPT_DIR/../lib/ticket-status.sh" "$ob_tmp/lib-$1.sh"
    printf '\n%s\n' "$2" >> "$ob_tmp/lib-$1.sh"
    printf '%s' "$ob_tmp/lib-$1.sh"
}
ob_wrap_tool() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
if {"--probe", "--identities", "--missing"} & set(sys.argv):
    os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
sys.exit(4)
EOF
}
ob_fail_call() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
if "$ob_fail_flag" in sys.argv:
    sys.exit($ob_fail_rc)
os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
EOF
}
ob_noisy_tool() {
    cat > "$1/scripts/handover/chief-kit/owed-events.py" <<EOF
import os, sys
sys.stderr.write("owed-events: a line on stderr\n")
sys.stderr.flush()
os.execv(sys.executable, [sys.executable, "-I", "$SCRIPT_DIR/chief-kit/owed-events.py"] + sys.argv[1:])
EOF
}
ob_last_err() { printf '%s\n' "$LAST_ERR" | tail -n 1; }

ob_u1=$'## Ticket coverage\n- a: done\n- run the '"$ob_sep"' probe: owed '"$ob_arrow"' proof by '"$ob_d2"$'\n'
STUB_PR_BODY="$ob_u1" ob_merge u1 26 "10361 U1: an owed line holding a unit separator is refused before the merge"
assert_audit_has "10361 U1: the refusal says the line is unrecordable" "REFUSED reason=partial-owed-unrecordable"
assert_err_has "10361 U1: the ask is named on stderr" "run the "
assert_gh_lacks "10361 U1: no pr merge call" "pr merge"
ob_spool_empty u1 "10361 U1: nothing was spooled"

ob_u2_bad=0
mkdir -p "$ob_tmp/u2bucket"
for ob_n in $(seq 1 31) 127; do
    printf -v ob_c '%b' "\\0$(printf '%o' "$ob_n")"
    ob_t="ACME-374 PR #91: the line ${ob_c} here"
    if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "$ob_t" ); then ob_mine=ok; else ob_mine=refused; fi
    if bash "$SCRIPT_DIR/chief-kit/owe.sh" add --bucket "$ob_tmp/u2bucket" --chief c --kind step --key ACME-374 --text "$ob_t" >/dev/null 2>&1; then ob_theirs=ok; else ob_theirs=refused; fi
    [ "$ob_mine" = "$ob_theirs" ] || { ob_u2_bad=1; fail "10361 U2: character $ob_n (NUL is not tested: it cannot reach the shell): ts_owed_text_ok says $ob_mine, owe.sh add --text says $ob_theirs"; }
done
[ "$ob_u2_bad" -ne 0 ] || pass
if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "x" "2026-12-01" && ! ts_owed_text_ok "x" "２０２６-12-01" && ! ts_owed_text_ok "x" "2026-12-01x" ); then pass
else fail "10361 U2: a due date that is not ASCII YYYY-MM-DD is refused"; fi
ob_t="ACME-374 PR #91: a plain owed line"
for ob_case in "$ob_d2=ok" "2026-12-1=refused"; do
    ob_due=${ob_case%=*}; ob_want=${ob_case#*=}
    ob_meta=""
    if printf 'proof\t%s\tthe ask\t%s\n' "$ob_due" "$ob_t" | python3 -I "$SCRIPT_DIR/chief-kit/owed-events.py" spool --spool "$ob_tmp/u2due-$ob_want.jsonl" --key ACME-374 --pr 91 --repo owner/repo >/dev/null 2>&1; then
        ob_meta=$(jq -c .metadata "$ob_tmp/u2due-$ob_want.jsonl")
    fi
    if ( . "$SCRIPT_DIR/../lib/ticket-status.sh" && ts_owed_text_ok "$ob_t" "$ob_due" ); then ob_mine=ok; else ob_mine=refused; fi
    if printf '%s' "$ob_meta" | bash "$SCRIPT_DIR/chief-kit/owe.sh" add --bucket "$ob_tmp/u2bucket" --chief c --kind step --key ACME-374 --text "$ob_t" --metadata-stdin >/dev/null 2>&1; then ob_theirs=ok; else ob_theirs=refused; fi
    if [ -n "$ob_meta" ] && [ "$ob_mine $ob_theirs" = "$ob_want $ob_want" ]; then pass
    else fail "10361 U2: due $ob_due with the spool row's metadata: ts_owed_text_ok says $ob_mine, owe.sh add says $ob_theirs, both should say $ob_want (metadata: ${ob_meta:-<none>})"; fi
done

ob_lib_nostate=$(ob_lib nostate 'unset -f ts_state_dir status_event')
TS_LIB_SRC="$ob_lib_nostate" STUB_PR_BODY="$ob_body" ob_merge p3 26 "10361 P3: an anchor without ts_state_dir refuses an owed partial merge"
assert_gh_lacks "10361 P3: no pr merge call" "pr merge"

mkdir -p "$ob_tmp/p6/ts/status-events.jsonl"
STUB_PR_BODY="$ob_body" ob_merge p6 26 "10361 P6: a status log that is a directory refuses an owed partial merge"
assert_err_has "10361 P6: the refusal names the status log" "status log"
assert_gh_lacks "10361 P6: no pr merge call" "pr merge"

ob_lib_silent=$(ob_lib silent 'status_event() { return 0; }')
TS_LIB_SRC="$ob_lib_silent" STUB_PR_BODY="$ob_body" ob_merge p7 26 "10361 P7: a pre-merge row that did not land refuses an owed partial merge"
assert_audit_has "10361 P7: the refusal is unspoolable" "REFUSED reason=partial-owed-unspoolable"
assert_gh_lacks "10361 P7: no pr merge call" "pr merge"

ob_lib_nostatus=$(ob_lib nostatus 'unset -f status_event')
TS_LIB_SRC="$ob_lib_nostatus" STUB_PR_BODY="$ob_body" ob_merge p10 26 "10361 P10: an anchor with ts_state_dir but no status_event refuses an owed partial merge"
assert_gh_lacks "10361 P10: no pr merge call" "pr merge"

ob_premerge p11 no 2
TS_LIB_SRC="$ob_lib_silent" STUB_PR_BODY="$ob_body" ob_merge p11 26 "10361 P11: an earlier pre-merge row of the same merge does not satisfy the row-landed check"
assert_gh_lacks "10361 P11: no pr merge call" "pr merge"

mkdir -p "$ob_tmp/p8/ts/owe-spool.jsonl"
STUB_PR_BODY="$ob_body" ob_merge p8 26 "10361 P8: --dry-run of an owed partial merge with a directory spool refuses" -- --dry-run
if [ "$(find "$ob_tmp/p8/ts" -mindepth 1 | wc -l)" -eq 1 ]; then pass; else fail "10361 P8: --dry-run created a file under the state dir: $(find "$ob_tmp/p8/ts")"; fi
STUB_PR_BODY="$ob_body" ob_merge p9 0 "10361 P9 control: --dry-run of an owed partial merge with a writable spool exits 0" -- --dry-run
if [ -z "$(find "$ob_tmp/p9/ts" -mindepth 1)" ]; then pass; else fail "10361 P9: --dry-run created a file under the state dir: $(find "$ob_tmp/p9/ts")"; fi

ob_lib_nosteps=$(ob_lib nosteps 'unset -f ts_owed_chief_steps')
TS_LIB_SRC="$ob_lib_nosteps" STUB_PR_BODY="$ob_body" ob_merge c1 26 "10361 C1: an anchor without ts_owed_chief_steps refuses a partial merge"
assert_err_has "10361 C1: the refusal names ts_owed_chief_steps" "ts_owed_chief_steps"
assert_gh_lacks "10361 C1: no pr merge call" "pr merge"
ob_lib_norefused=$(ob_lib norefused 'unset -f ts_owed_refused')
TS_LIB_SRC="$ob_lib_norefused" STUB_PR_BODY="$ob_body" ob_merge c2 26 "10361 C2: an anchor without ts_owed_refused refuses an owed partial merge"
assert_err_has "10361 C2: the refusal names ts_owed_refused" "ts_owed_refused"

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge w1 29 "10361 W1: the probe passes and the spool write fails after the merge: exit 29"
assert_audit_has "10361 W1: the MERGED line says the write failed" "owe=miss:2:write"
ob_owe_miss w1 "10361 W1: the failed write leaves one owe-miss status row"
case "$(ob_last_err)" in
    *"owe-spool.jsonl"*"re-run this same command on this station"*"$ob_tmp/w1/ts"*) pass ;;
    *) fail "10361 W1: the last stderr line names the spool, the state dir and the re-run: $(ob_last_err)" ;;
esac
assert_gh_has "10361 W1: the PR did merge" "pr merge"

ob_premerge r1 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r1 0 "10361 R1: a re-run of the merged PR writes the owed lines"
ob_spooled r1 "10361 R1: the spool holds both owed rows"
assert_audit_has "10361 R1: the reconcile is audited" "OWE-RECONCILED"
assert_audit_has "10361 R1: the reconcile wrote two rows" "owe=spooled:2"
ob_premerge r1b no 2
mkdir -p "$ob_tmp/go"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r1b 0 "10361 R1b: a re-run with the matching --go writes the owed lines" -- --go "$ob_tmp/go/91.abc123def456"
ob_spooled r1b "10361 R1b: the spool holds both owed rows"

ob_premerge r2 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r2 0 "10361 R2: the first re-run"
ob_sum=$(cksum < "$(ob_spool r2)")
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r2 0 "10361 R2: the second re-run finds the rows present"
assert_audit_has "10361 R2: the second re-run is owe=present" "owe=present"
if [ "$(cksum < "$(ob_spool r2)")" = "$ob_sum" ]; then pass; else fail "10361 R2: the second re-run changed the spool"; fi

ob_premerge r3 no 2
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r3 29 "10361 R3: a re-run whose spool write still fails exits 29"
ob_premerge r4 no 2
STUB_BODY_RC=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r4 29 "10361 R4: a re-run that cannot read the body exits 29"
case "$(ob_last_err)" in
    "merge-on-green: cannot read PR #91's body to check its owed lines; re-run (exit 29).") pass ;;
    *) fail "10361 R4: the last stderr line is the exact body-read message: $(ob_last_err)" ;;
esac

ob_premerge r5 yes
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r5 0 "10361 R5 control: a re-run of a contract=yes merge writes nothing"
ob_spool_empty r5 "10361 R5 control: nothing was spooled"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r6 0 "10361 R6 control: a re-run with no pre-merge row writes nothing"
ob_spool_empty r6 "10361 R6 control: nothing was spooled"

ob_premerge r7 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r7 0 "10361 R7: a re-run typed with --jira-transition still reconciles by the recorded contract" -- --jira-transition
ob_spooled r7 "10361 R7: the spool holds both owed rows"

ob_premerge r8 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r8 0 "10361 R8 control: --dry-run of a re-run writes nothing" -- --dry-run
ob_spool_empty r8 "10361 R8 control: nothing was spooled"
assert_audit_lacks "10361 R8 control: no reconcile audit line" "OWE-RECONCILED"

ob_premerge r9 no 2
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r9 27 "10361 R9 control: a --go for another head still exits 27" -- --go "$ob_tmp/go/91.deadbeef"
ob_spool_empty r9 "10361 R9 control: nothing was spooled"

ob_premerge r10 no 3
STUB_STATE=MERGED STUB_PR_BODY="$ob_body"$'- the '"$ob_sep"' second probe: owed '"$ob_arrow"' proof by '"$ob_d2"$'\n' ob_merge r10 29 "10361 R10: a re-run whose body now holds an unrecordable line spools the others and exits 29"
assert_err_has "10361 R10: the refused line is named" "second probe"
if [ "$(wc -l < "$(ob_spool r10)")" -eq 2 ] && ! grep -q "$ob_sep" "$(ob_spool r10)" && ! grep -q 'second' "$(ob_spool r10)"; then pass
else fail "10361 R10: the spool holds the two good rows and none with a unit separator (spool: $(cat "$(ob_spool r10)" 2>/dev/null))"; fi

ob_premerge r11 no 2
ob_served_title() { GH_LOG=/dev/null "$1/bin/gh" pr view 91 --repo owner/repo --json title -q .title > "$ob_tmp/served-title"; }
MOG_ANCHOR_SETUP=ob_served_title STUB_PR_TITLE="feat(jira): [OTHER-9] a retitled PR" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r11 0 "10361 R11: a re-run of a retitled PR spools under the recorded key"
if grep -q 'OTHER-9' "$ob_tmp/served-title"; then pass
else fail "10361 R11: the stub served the other key's title (served: $(cat "$ob_tmp/served-title"))"; fi
ob_spooled r11 "10361 R11: both rows carry the key of the pre-merge row"

mkdir -p "$ob_tmp/r12/ts/status-events.jsonl"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r12 29 "10361 R12: a re-run whose status log cannot be read exits 29"
assert_err_has "10361 R12: the message says the status log cannot be read" "cannot read the status log"

ob_premerge r13 no 0
STUB_BODY_RC=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r13 0 "10361 R13: a re-run of a merge that recorded owed_n=0 reads no body"
ob_spool_empty r13 "10361 R13: nothing was spooled"
ob_premerge r13b no 0
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r13b 0 "10361 R13: a re-run of a merge that recorded owed_n=0 exits 0 with a readable body too"
ob_spool_empty r13b "10361 R13: a readable body with owed lines spools nothing"

ob_premerge r14 no 2
MOG_ANCHOR_SETUP=ob_noisy_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r14 0 "10361 R14: a spool tool that also writes to stderr leaves the reconcile count exact"
assert_audit_has "10361 R14: the count read only from stdout is exact" "owe=spooled:2"
ob_spooled r14 "10361 R14: both rows are in the spool"

ob_premerge r15 no 3
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r15 29 "10361 R15: a re-run whose body shows fewer owed lines than the merge counted writes the rest and exits 29"
assert_audit_has "10361 R15: the shortfall is audited" "OWE-RECONCILE-SHORT"
assert_err_has "10361 R15: the shortfall is named on stderr" "body now shows 2 owed line(s), but 3 were counted"
ob_spooled r15 "10361 R15: the lines still in the body are spooled"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r15 29 "10361 R20: the same shortfall on a second re-run still exits 29, the rows being present does not close it"
assert_audit_has "10361 R20: the shortfall is still audited" "OWE-RECONCILE-SHORT"
assert_err_has "10361 R20: the message says the spool cannot be proven complete" "cannot prove every original line is in the spool"

ob_premerge r22 no 2
ob_edited="the live proof: owed $ob_arrow proof by $ob_d3"
STUB_STATE=MERGED STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_proof"$'\n' ob_merge r22 29 "10361 R22: a re-run whose body lost one of two owed lines writes the other and exits 29"
STUB_STATE=MERGED STUB_PR_BODY=$'## Ticket coverage\n- a: done\n- '"$ob_edited"$'\n' ob_merge r22 29 "10361 R22: editing the remaining line's due date gives two spool rows and still exits 29, the removed line was never written"
assert_audit_has "10361 R22: the shortfall is still audited" "OWE-RECONCILE-SHORT"
if jq -e -s --arg a "$ob_proof" --arg b "$ob_edited" 'map(.text) == [$a, $b]' "$(ob_spool r22)" >/dev/null 2>&1; then pass
else fail "10361 R22: the spool holds the line and its edited copy, not the removed line (spool: $(cat "$(ob_spool r22)" 2>/dev/null))"; fi

ob_premerge r23 no 2
ob_lib_gone=$(ob_lib gone 'unset -f ts_state_dir')
TS_LIB_SRC="$ob_lib_gone" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r23 29 "10361 R23: a re-run on an anchor without ts_state_dir exits 29, not a silent success"
ob_premerge r24 no 2
TS_LIB_SRC="$ob_lib_norefused" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r24 29 "10361 R24: a re-run on an anchor without ts_owed_refused exits 29"
ob_spool_empty r24 "10361 R24: no unchecked line was spooled"

ob_lib_relstate=$(ob_lib relstate 'ts_state_dir() { printf "%s" no-such-relative-state-dir; }')
TS_LIB_SRC="$ob_lib_relstate" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r21 0 "10361 R21: a re-run whose state dir is a relative path that does not exist yet finds nothing to reconcile"

ob_lib_noparse=$(ob_lib noparse 'ts_owed_lines() { return 1; }')
ob_premerge r18 no 3
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r18 29 "10361 R18: a re-run whose owed-line parser fails after a counted merge writes an unread row and exits 29"
assert_audit_has "10361 R18: the unread row is written" "owe=unread"
assert_audit_lacks "10361 R18: no shortfall is audited" "OWE-RECONCILE-SHORT"

if [ "$(id -u)" -ne 0 ]; then
    ob_premerge r16 no 2
    chmod a-x "$ob_tmp/r16/ts"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r16 29 "10361 R16: a re-run whose state dir cannot be searched exits 29, not a silent success"
    chmod u+x "$ob_tmp/r16/ts"
    assert_err_has "10361 R16: the message says the status log cannot be read" "cannot read the status log"
    ob_premerge r17 no 2
    chmod a-x "$ob_tmp/r17"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge r17 29 "10361 R17: a re-run whose state dir sits under an unsearchable directory exits 29"
    chmod u+x "$ob_tmp/r17"
else
    echo "  SKIP: running as root — directory permissions do not stop root, so R16 and R17 cannot be constructed"
fi

ob_row() {
    mkdir -p "$ob_tmp/$1/ts"
    jq -nc '{ts:"t",event:"merge",key:"ACME-374",pr:"91",head:"abc123def456",repo:"owner/repo",contract:"no",result:"pending",stage:"pre-merge"} + '"$2" \
        >> "$ob_tmp/$1/ts/status-events.jsonl"
}
ob_kinds() {
    local got
    got=$(jq -rs 'map(.kind) | join(",")' "$(ob_spool "$1")" 2>/dev/null)
    if [ "$got" = "$2" ]; then pass; else fail "$3 (want kinds '$2', got '$got')"; fi
}
ob_texts() {
    if jq -e -s --args 'map(.text) == $ARGS.positional' "${@:3}" < "$(ob_spool "$1")" >/dev/null 2>&1; then pass
    else fail "$2 (spool: $(cat "$(ob_spool "$1")" 2>/dev/null))"; fi
}
ob_recorded() {
    if jq -e -s --arg n "$2" --arg i "$3" 'map(select(.stage == "pre-merge")) | length == 1 and .[0].owed_n == $n and .[0].owed_ids == $i' \
        "$ob_tmp/$1/ts/status-events.jsonl" >/dev/null 2>&1; then pass
    else fail "$4 (status rows: $(cat "$ob_tmp/$1/ts/status-events.jsonl" 2>/dev/null))"; fi
}
ob_cov=$'## Ticket coverage\n- a: done\n'
ob_new="another proof: owed $ob_arrow proof by $ob_d2"
ob_swapped="$ob_cov- $ob_new"$'\n- '"$ob_operator"$'\n'
ob_edit_body="$ob_cov- $ob_edited"$'\n- '"$ob_operator"$'\n'
ob_ids="$(ob_id proof "$ob_d2" "$ob_proof"),$(ob_id operator "$ob_d3" "$ob_operator")"
ob_unread_id=$(printf 'unread\n%s\n91\n' "$ob_key" | sha256sum | cut -d' ' -f1)
ob_lib_noreader=$(ob_lib noreader 'unset -f ts_owed_lines')

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n1 29 "10361 N1: the spool write fails after the merge"
ob_recorded n1 2 "$ob_ids" "10361 N1: the pre-merge row holds the identity of each owed line in body order"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n1 29 "10361 N1: a re-run whose body swapped one owed line for another exits 29"
ob_texts n1 "10361 N1: the new line is in the spool" "$ob_new" "$ob_operator"
assert_err_has "10361 N1: the message names one missing line" "1 of the 2 owed line(s)"
assert_err_has "10361 N1: the message names the edit history" "edit history of the pull request's body"

for ob_case in noparse noreader; do
    ob_lib_v=$ob_lib_noparse
    [ "$ob_case" = noparse ] || ob_lib_v=$ob_lib_noreader
    MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: the spool write fails after the merge ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: an empty spool and no owed-line answer after a counted merge exits 29 ($ob_case)"
    ob_kinds "n2-$ob_case" unread "10361 N2: one unread row is written ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n2-$ob_case" 29 "10361 N2: the next re-run still exits 29 ($ob_case)"
    ob_kinds "n2-$ob_case" unread "10361 N2: there is still one unread row ($ob_case)"

    STUB_PR_BODY="$ob_body" ob_merge "n3-$ob_case" 0 "10361 N3: the merge spools its lines ($ob_case)"
    TS_LIB_SRC="$ob_lib_v" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n3-$ob_case" 0 "10361 N3: no owed-line answer while every recorded line is in the spool exits 0 ($ob_case)"
    ob_kinds "n3-$ob_case" owed,owed "10361 N3: no unread row is added ($ob_case)"
done

STUB_PR_BODY="$ob_body" ob_merge n4 0 "10361 N4: the merge spools its lines"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n4 0 "10361 N4: a body with fewer lines exits 0 while every recorded line is in the spool"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n4 0 "10361 N4: a body with no owed line exits 0 while every recorded line is in the spool"
ob_kinds n4 owed,owed "10361 N4: the spool is unchanged"

TS_LIB_SRC="$ob_lib_noparse" MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n5 29 "10361 N5: the write of the unread row fails after the merge"
ob_recorded n5 unread "$ob_unread_id" "10361 N5: the pre-merge row holds the identity of the unread row"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n5 29 "10361 N5: a re-run that still cannot write the unread row exits 29"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n5 0 "10361 N5: a re-run whose body shows no owed line writes the unread row and exits 0"
ob_kinds n5 unread "10361 N5: the unread row is in the spool"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n5 0 "10361 N5: a later re-run that reads lines exits 0"
ob_kinds n5 unread,owed,owed "10361 N5: the lines it can read are written beside the unread row"

ob_fail_flag=--missing
for ob_fail_rc in 1 7; do
    STUB_PR_BODY="$ob_body" ob_merge "n6-$ob_fail_rc" 0 "10361 N6: the merge spools its lines"
    MOG_ANCHOR_SETUP=ob_fail_call STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n6-$ob_fail_rc" 29 "10361 N6: a look-up that ends with $ob_fail_rc and an empty answer exits 29"
    assert_err_has "10361 N6: the message says the look-up failed" "could not be looked up"
done
ob_n=0
for ob_case in "2=" "2=zz" "2=${ob_ids%%,*}" "2=$ob_ids," "2=$ob_ids,$ob_unread_id" "unread=" "=$ob_ids"; do
    ob_n=$((ob_n + 1))
    ob_row "n6b$ob_n" "{owed_n:\"${ob_case%%=*}\",owed_ids:\"${ob_case#*=}\"}"
    STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n6b$ob_n" 29 "10361 N6: owed_n and owed_ids that do not fit exit 29 ($ob_case)"
done

ob_fail_flag=--identities
for ob_fail_rc in 4 0; do
    for ob_case in "" --dry-run; do
        ob_n="n7-$ob_fail_rc$ob_case"
        MOG_ANCHOR_SETUP=ob_fail_call STUB_PR_BODY="$ob_body" ob_merge "$ob_n" 26 "10361 N7: identities that cannot be computed refuse the merge (tool exit $ob_fail_rc $ob_case)" -- ${ob_case:+"$ob_case"}
        assert_audit_has "10361 N7: the refusal has its own reason ($ob_n)" "REFUSED reason=partial-remainder-identities"
        assert_err_has "10361 N7: the refusal has its own message ($ob_n)" "the identities of the owed lines could not be computed"
        assert_err_lacks "10361 N7: the refusal blames no lock ($ob_n)" "held lock"
        assert_gh_lacks "10361 N7: no pr merge call ($ob_n)" "pr merge"
        if [ -z "$(find "$ob_tmp/$ob_n/ts" -mindepth 1)" ]; then pass; else fail "10361 N7: the refusal wrote under the state dir ($ob_n): $(find "$ob_tmp/$ob_n/ts")"; fi
    done
done

ob_row n8a '{owed_n:"2"}'
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8a 29 "10361 N8: an older row with a count and unreadable lines exits 29"
ob_row n8b '{}'
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8b 29 "10361 N8: an older row without a count and unreadable lines exits 29"
ob_row n8c '{remainder:"owed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n8c 29 "10361 N8: an older row that says owed and a body with no owed line exits 29"
ob_row n8d '{remainder:"owed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n8d 0 "10361 N8 control: an older row that says owed and a body with its lines exits 0"
ob_spooled n8d "10361 N8 control: both rows are in the spool"
ob_row n8e '{remainder:"remaining"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n8e 0 "10361 N8 control: an older row that says remaining and a body with no owed line exits 0"

ob_n=0
for ob_case in '{repo:"old-owner/old-name",owed_n:"2"}' '{repo:"old-owner/old-name"}'; do
    ob_n=$((ob_n + 1))
    ob_row "n9-$ob_n" "$ob_case"
    STUB_REPO_FULL=owner/repo STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge "n9-$ob_n" 29 "10361 N9: a row of the same number and head under another repository exits 29 ($ob_case)"
    assert_err_has "10361 N9: the message names the recorded repository" "old-owner/old-name"
    assert_err_has "10361 N9: the message names this repository" "owner/repo"
    ob_spool_empty "n9-$ob_n" "10361 N9: nothing was spooled"
done
ob_row n9c '{repo:"old-owner/old-name",owed_n:"0"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n9c 0 "10361 N9 control: a row of another repository that counted no owed line exits 0"
ob_row n9d '{owed_n:"2"}'
ob_row n9d '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n9d 0 "10361 N9 control: a row for this repository decides beside one of another"
ob_spooled n9d "10361 N9 control: both rows are in the spool"

mkdir -p "$ob_tmp/n11/deadlog"
: > "$ob_tmp/n11/file"
ln -s "$ob_tmp/n11/gone" "$ob_tmp/n11/dead"
ln -s "$ob_tmp/n11/gone" "$ob_tmp/n11/deadlog/status-events.jsonl"
for ob_case in file dead dead/ts deadlog; do
    OB_TS="$ob_tmp/n11/$ob_case" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n11 29 "10361 N11: a state folder that is no folder, or a log that leads nowhere, exits 29 ($ob_case)"
    assert_err_has "10361 N11: the message says the status log cannot be read ($ob_case)" "cannot read the status log"
done
OB_TS="$ob_tmp/n11/none/ts" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n11 0 "10361 N15 control: a state folder that does not exist yet exits 0"
if [ -e "$ob_tmp/n11/none" ]; then fail "10361 N15 control: the re-run created the state folder"; else pass; fi

MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n12 29 "10361 N12: the spool write fails after the merge"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n12 0 "10361 N12 control: a re-run of the unchanged body exits 0"
ob_spooled n12 "10361 N12 control: both rows are in the spool"

TS_LIB_SRC="$ob_lib_noparse" STUB_PR_BODY="$ob_body" ob_merge n13 0 "10361 N13: a merge that cannot read its lines writes the unread row"
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n13 0 "10361 N13 control: a re-run finds the unread row and exits 0"
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov" ob_merge n13 0 "10361 N13 control: a re-run whose body shows no owed line exits 0"
ob_kinds n13 unread "10361 N13 control: there is one unread row"

ob_twice="$ob_cov- $ob_proof"$'\n- '"$ob_proof"$'\n'
STUB_PR_BODY="$ob_twice" ob_merge n16 0 "10361 N16: a merge with the same owed line twice"
head -n 1 "$(ob_spool n16)" > "$ob_tmp/n16/one"
cp "$ob_tmp/n16/one" "$(ob_spool n16)"
STUB_STATE=MERGED STUB_PR_BODY="$ob_twice" ob_merge n16 0 "10361 N16 control: one row is enough for two equal lines"
ob_kinds n16 owed "10361 N16 control: no second row is written"

for ob_case in n17a n17b; do
    ob_row "$ob_case" "{owed_n:\"1\",owed_ids:\"${ob_ids%%,*}\"}"
    printf 'proof\t%s\tthe live proof\t%s\n' "$ob_d2" "$ob_proof" \
        | python3 -I "$SCRIPT_DIR/chief-kit/owed-events.py" spool --spool "$(ob_spool "$ob_case")" --key ACME-374 --pr 91 --repo other/repo
done
STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n17a 0 "10361 N17 control: a line held only for another repository is written for this one"
if jq -e -s 'map(.repo) == ["other/repo", "owner/repo"]' "$(ob_spool n17a)" >/dev/null 2>&1; then pass
else fail "10361 N17 control: the spool holds one row per repository (spool: $(cat "$(ob_spool n17a)"))"; fi
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_cov- $ob_proof"$'\n' ob_merge n17b 29 "10361 N17 control: when that write fails, the row of the other repository does not count"

STUB_PR_BODY="$ob_body" ob_merge n18 0 "10361 N18: the merge spools its lines"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_STATE=MERGED STUB_PR_BODY="$ob_edit_body" ob_merge n18 29 "10361 N20 control: an edited line whose write fails exits 29"
STUB_STATE=MERGED STUB_PR_BODY="$ob_edit_body" ob_merge n18 0 "10361 N18 control: an edited line is written as a new step and exits 0"
ob_texts n18 "10361 N18 control: the spool holds the original lines and the edited one" "$ob_proof" "$ob_operator" "$ob_edited"

TS_LIB_SRC="$ob_lib_noparse" MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n19 29 "10361 N19: the write of the unread row fails after the merge"
TS_LIB_SRC="$ob_lib_noparse" STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n19 0 "10361 N19 control: a re-run that still cannot read writes the unread row and exits 0"
ob_kinds n19 unread "10361 N19 control: there is one unread row"

ob_row n21 '{repo:"old-owner/old-name",contract:"yes"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n21 0 "10361 N21 control: a completing merge under another repository exits 0"

STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED STUB_PR_BODY="$ob_body" ob_merge n22 15 "10361 N22: an attempt that did not merge"
if jq -e -s 'map(select(.event == "merge" and .result == "not-merged")) | length == 1' "$ob_tmp/n22/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "10361 N22: the attempt wrote its not-merged row (status rows: $(cat "$ob_tmp/n22/ts/status-events.jsonl" 2>/dev/null))"; fi
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n22 0 "10361 N22: owed lines replaced after a failed attempt and merged by hand exit 0"
ob_spool_empty n22 "10361 N22: nothing was spooled"

STUB_MERGE_FAIL=1 STUB_POST_STATE=OPEN STUB_PR_BODY="$ob_body" ob_merge n23 15 "10361 N23: an attempt whose end is unknown"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n23 29 "10361 N23 control: an attempt without a not-merged row still counts"
assert_err_has "10361 N23 control: the message names one missing line" "1 of the 2 owed line(s)"

STUB_MERGE_FAIL=1 STUB_POST_STATE=CLOSED STUB_PR_BODY="$ob_body" ob_merge n24 15 "10361 N24: an attempt that did not merge"
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n24 29 "10361 N24: the next attempt merges and its spool write fails"
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n24 29 "10361 N24 control: a row written after the not-merged row counts"
assert_err_has "10361 N24 control: the message names one missing line" "1 of the 2 owed line(s)"

ob_row n25 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n25 0 "10361 N25: a recorded repository that keeps its own name is another repository"
assert_gh_has "10361 N25: GitHub is asked for the recorded name" "api repos/old-owner/old-name"
ob_spool_empty n25 "10361 N25: nothing was spooled"

ob_row n26 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n26 29 "10361 N26: a recorded name GitHub does not answer for exits 29"
assert_err_has "10361 N26: the message says the name could not be checked" "could not be checked"
assert_err_has "10361 N26: the message names the recorded repository" "old-owner/old-name"
ob_spool_empty n26 "10361 N26: nothing was spooled"

ob_row n27 "{owed_n:\"0\",owed_ids:\"${ob_ids%%,*}\"}"
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n27 29 "10361 N27: a row that counted no owed line but holds identities exits 29"
assert_err_has "10361 N27: the message says the row holds identities" "counts no owed line but holds identities"

if jq -e -s 'map(select(.event == "merge" and .result == "not-merged")) | length == 1 and .[0].repo == "owner/repo"' "$ob_tmp/n22/ts/status-events.jsonl" >/dev/null 2>&1; then pass
else fail "10361 N28: a not-merged row names its repository (status rows: $(cat "$ob_tmp/n22/ts/status-events.jsonl" 2>/dev/null))"; fi
MOG_ANCHOR_SETUP=ob_wrap_tool STUB_PR_BODY="$ob_body" ob_merge n28 29 "10361 N28: the merge's spool write fails"
ob_row n28 '{repo:"old-owner/old-name",owed_n:"2"}'
ob_row n28 '{repo:"old-owner/old-name",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_swapped" ob_merge n28 29 "10361 N28: a failed attempt in another repository leaves this repository's row"
assert_err_has "10361 N28: the message names one missing line" "1 of the 2 owed line(s)"
STUB_PR_BODY="$ob_body" ob_merge n28a 0 "10361 N28: a merge that spools its lines"
ob_row n28a '{repo:"old-owner/old-name",owed_n:"2"}'
ob_row n28a '{repo:"old-owner/old-name",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n28a 0 "10361 N28 control: beside that attempt a re-run with nothing missing exits 0"
ob_spooled n28a "10361 N28 control: both rows are in the spool once"
ob_row n28b '{owed_n:"2"}'
ob_row n28b '{repo:"",result:"not-merged",stage:"merge-failed"}'
STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n28b 0 "10361 N28 control: a not-merged row without a repository still counts for all"
ob_spool_empty n28b "10361 N28 control: nothing was spooled"

ob_row n29 '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_PR_HEAD=fed654cba321 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n29 29 "10361 N29: a recorded name whose pull request has another head exits 29"
assert_gh_has "10361 N29: GitHub is asked for that pull request" "api repos/old-owner/old-name/pulls/91"
assert_err_has "10361 N29: the message says the name could not be checked" "could not be checked"
ob_spool_empty n29 "10361 N29: nothing was spooled"
ob_row n29a '{repo:"old-owner/old-name",owed_n:"2"}'
STUB_REPO_FULL=old-owner/old-name STUB_PR_HEAD_FAIL=1 STUB_STATE=MERGED STUB_PR_BODY="$ob_body" ob_merge n29a 29 "10361 N29: no answer about that pull request exits 29"
assert_err_has "10361 N29: the message says so without an answer too" "could not be checked"
rm -rf "$ob_tmp"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: the merge stamp folds a Done ticket from v1.1.4" -- --jira-transition
assert_jira_log_has "S2: the stamp replaces the later version with the current one" "edit ACME-374 --fix-version v1.1.3"
assert_jira_log_has "S2: the stamp names merge-stamp" "edit-writer: merge-stamp"
assert_audit_has "S2: the fold is recorded" "fixversion=v1.1.3"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
STUB_JIRA_FOR_PROJECT='[{"release":"R9","current":"v1.1.3","versions":["v1.1.3","v1.1.4"]}]' \
    run_mog 0 "S2: a stamp the leave check refuses ends fixversion=failed and files the fold to the declared release" -- --jira-transition
assert_audit_has "S2: the refused stamp is failed and its fold request rides the audit line" "fixversion=failed fold-request=Q-v1.1.3-0099"
assert_jira_log_has "S2: the fold reads the declared release" "release for-project ACME --json"
assert_jira_log_has "S2: the INTAKE goes to the declared release, --to its declared current" "release request R9 --verb INTAKE --key ACME-374 --to v1.1.3"
assert_jira_log_has "S2: the PR is in the evidence" '--evidence {"pr":'

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_JIRA_FOR_PROJECT='[]' STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: no declared release names the project: no fold request" -- --jira-transition
assert_audit_has "S2: no declaration reads fold-request=none" "fixversion=failed fold-request=none"
assert_jira_log_lacks "S2: no declaration files no request" "release request"

STUB_JIRA_BUILD=1 STUB_JIRA_FIXVERSIONS='{"name":"v1.1.4"}' STUB_JIRA_FIX_FAIL=1 STUB_JIRA_FOR_PROJECT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_mog 0 "S2: an unreadable declaration files no fold request and still merges" -- --jira-transition
assert_audit_has "S2: an unreadable declaration reads fold-request=failed" "fixversion=failed fold-request=failed"
assert_jira_log_lacks "S2: an unreadable declaration files no request" "release request"

vk_dir="$MOG_SUITE_TMP/vk"
mkdir -p "$vk_dir/bin"
cat >"$vk_dir/bin/ps" <<'EOF'
#!/usr/bin/env bash
case "$2" in
    args=) awk -v p="$4" '$1 == p { $1 = ""; $2 = ""; sub(/^ +/, ""); print }' "$VK_TABLE" ;;
    ppid=) awk -v p="$4" '$1 == p { print $2 }' "$VK_TABLE" ;;
esac
EOF
chmod +x "$vk_dir/bin/ps"
cat >"$vk_dir/table" <<'EOF'
600 1 claude --agent scripts/handover/merge-on-green.sh
650 600 bash
700 650 bash scripts/handover/test-merge-on-green.sh
710 700 bash /x/scripts/handover/merge-on-green.sh
720 710 bash /x/bin/gh pr merge
EOF
vk_bound=" && [ \"\$pid\" != \"\$MOG_SUITE_PID\" ]"
vk_src=$(<"$MOG_VICTIM_SH")
printf '%s\n' "${vk_src/"$vk_bound"/}" >"$vk_dir/unbounded.sh"
vk_cmp=$(diff "$MOG_VICTIM_SH" "$vk_dir/unbounded.sh" | grep -c '^[<>]')
[ "$vk_cmp" -gt 0 ] || fail "kill-stub bound: the unbounded mutant equals the real walk -- the mutation did not apply"
vk_good=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID=700 MOG_VICTIM_START=720 bash "$MOG_VICTIM_SH"); vk_good_rc=$?
vk_bad=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID=700 MOG_VICTIM_START=720 bash "$vk_dir/unbounded.sh"); vk_bad_rc=$?
if [ "$vk_good_rc" = 0 ] && [ "$vk_good" = 710 ]; then
    pass
else
    fail "kill-stub bound: the walk must pick the merge-on-green.sh below the suite (710), got rc=$vk_good_rc '$vk_good'"
fi
if [ "$vk_bad_rc" != 0 ] || [ -z "$vk_bad" ]; then
    fail "kill-stub bound: the unbounded mutant crashed or printed nothing (rc=$vk_bad_rc) -- proves nothing"
elif [ "$vk_bad" = 600 ]; then
    pass
else
    fail "kill-stub bound: the unbounded mutant picked '$vk_bad', not the agent (600) -- the seam row is not exercising the bound"
fi
vk_unset=$(PATH="$vk_dir/bin:$PATH" VK_TABLE="$vk_dir/table" MOG_SUITE_PID="" MOG_VICTIM_START=720 bash "$MOG_VICTIM_SH")
if [ -z "$vk_unset" ]; then pass; else fail "kill-stub bound: with no suite pid the walk must pick nothing, got '$vk_unset'"; fi

echo
echo "merge-on-green: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
