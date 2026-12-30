#!/usr/bin/env bash
# billed-exempt: no model call of its own; it sources the backend resolver only to validate an API account name, and the runners it writes call the billed workers
# graphmap-cadence.sh — arm/status/disarm the recurring graphify curated-map
# cadence.
#
# WHY: graphify graphs are point-in-time snapshots that drift as the corpus
# changes. scripts/graphify/refresh-graph-map.sh is the schedulable
# RUNNER that does a fence-safe incremental refresh + republishes a curated MOC
# for ONE corpus. What was missing is the scheduler/arm layer. This is that
# layer: a SEPARATE OS-scheduler cadence (Option B) that bounds graph drift with
# TWO tiers:
#   - STRUCTURAL/AST (`graphify update <corpus> --force`): pure local parse, no
#     LLM, no API key, no bank, no egress. Cheap enough to run HOURLY.
#   - SEMANTIC (refresh-graph-map.sh: LLM extraction of markdown docs + curated
#     MOC/community naming): the only tier that costs anything. The himmel
#     row runs on the claude-api backend (see BACKEND below) with the lane env
#     baked in, only on a station that opted in; background LLM jobs never draw
#     the subscription. The Luna map row (opt-in, `arm --luna-only`) stays on
#     claude-cli: a Luna run never walks the auto account list.
# Cheap+free runs often, expensive+paid runs rarely: a daily semantic tier that
# bank-preflight silently no-ops whenever the 5h/weekly bank is tight would
# leave the structural graph, which needs no bank at all, stale for no reason.
#
# DESIGN DIFFERENCE from the sibling pipeline-cadence.sh: pipeline-cadence fires
# interactive `claude "<prompt>" < NUL` bounded sessions (each pipeline task = a
# claude session, wired with a --settings auto-approve fragment). THIS scheduler
# fires DETERMINISTIC commands directly — `bash <himmel>/scripts/graphify/
# refresh-graph-map.sh <args>` for the semantic pair, `bash <himmel>/scripts/
# graphify/ast-update.sh <corpus>` for the structural pair (routed
# through the promote-lock wrapper rather than a bare `graphify update` call)
# — so NEITHER pair ever opens a claude SESSION, NO NUL-stdin, NO settings
# fragment, and NO auto-approve hook.
# That keeps pipeline-cadence's "every task = a claude session" invariant
# clean, and makes this scheduler strictly simpler than its sibling.
#
# FENCE SAFETY: refresh-graph-map.sh never extracts on a live vault — it copies
# the corpus to a PID-owned scratchpad, carries the `.graphify-corpus` marker,
# and only publishes the curated MOC back into the vault's 60-Maps/. That
# discipline lives in the runner; this scheduler just fires it.
#
# OPERATOR FLIP: arming this cadence commits to an HOURLY free structural
# extraction per corpus (no bank, no egress) AND a semantic extraction
# per corpus (luna weekly, himmel daily): himmel on the claude-api backend with the lane
# env baked in (opted-in stations only), luna on claude-cli. It never auto-arms —
# `arm` registers the tasks only when explicitly invoked, so the
# operator decides.
#
# LUNA IS OFF BY DEFAULT (decision 449: graphify stays off Luna until it is proven
# better than qmd for the cost): a bare `arm` registers the HIMMEL rows only; the
# Luna rows exist only through `arm --luna-only`.
#
# Up to six tasks exist; the Luna ones are opt-in:
#   HIMMEL-GraphMap-Luna       weekly, semantic (default Sunday 13:00 local)
#       bash <himmel>/scripts/graphify/refresh-graph-map.sh --name luna ...
#   HIMMEL-GraphMap-Himmel     DAILY, semantic (default 13:20 local)
#       bash <himmel>/scripts/graphify/refresh-graph-map.sh --name himmel ...
#   HIMMEL-GraphMapAst-Luna    DAILY, structural, free (default 00:05 local)
#       bash <himmel>/scripts/graphify/ast-update.sh <vault>
#   HIMMEL-GraphMapAst-Himmel  hourly (:15), free; not armed beside the post-merge tick
#       bash <himmel>/scripts/graphify/ast-update.sh <himmel repo>
#   (ast-update.sh runs `graphify update <corpus> --force` itself, behind the
#   promote lock shared with the semantic pair -- see that
#   script's header.)
#   HIMMEL-GraphPublish-Himmel  every 6h, free (default :35 past)
#       bash <himmel>/scripts/graphify/graph-cadence.sh <himmel repo>
#   (graph-cadence.sh does NOT rebuild the himmel AST graph a second time: the
#   hourly HIMMEL-GraphMapAst-Himmel run above is the only rebuild per cycle.
#   With no tracked graph on origin/main and no --semantic it skips at once;
#   otherwise it measures staleness against origin/main and, above its
#   --threshold, refreshes + opens/refreshes a publish PR + auto-merges it
#   through merge-on-green.sh — see that script's own header for the full
#   design, including why it operates in a DEDICATED worktree rather than
#   this repo's own checkout. himmel-only in v1 — see docs/internals/
#   graph-cadence.md for the one-line note on adding a second corpus.)
#
# WHY SUNDAY 13:00 / 13:20 LOCAL for the semantic pair (staggered 20 min apart;
# luna weekly on Sunday, himmel daily at 13:20 so the doctor's 48h
# semantic-age bound holds): a quiet day/time
# default; the stagger REDUCES THE CHANCE of the two extraction jobs
# overlapping (it cannot guarantee no overlap — luna and himmel are different
# corpora / out dirs, so the per-out-dir promote lock does not serialize them).
#
# Usage:
#   bash scripts/luna/graphmap-cadence.sh arm [--himmel-time HH:MM]
#       [--vault PATH] [--force] [--dry-run]            (himmel rows only)
#   bash scripts/luna/graphmap-cadence.sh arm --luna-only [--luna-time HH:MM]
#       [--vault PATH] [--force] [--dry-run]            (the opt-in Luna rows)
#   bash scripts/luna/graphmap-cadence.sh status
#   bash scripts/luna/graphmap-cadence.sh disarm [--luna-only]
#   bash scripts/luna/graphmap-cadence.sh post-merge graph|search|both|off [--dry-run]
#                                                   (the post-merge tick's own row only)
#
# --luna-time/--himmel-time apply ONLY to the semantic rows; the
# structural pair's fire offsets are not
# operator-configurable (see WHY :05/:15 above).
#
# Test seams (used by test-graphmap-cadence.sh):
#   GRAPHMAP_CRONTAB   — command invoked instead of `crontab`
#   GRAPHMAP_BAT_DIR   — where the persistent runners (.sh) live
#
# Exit codes (mirrors pipeline-cadence.sh):
#   0  done (armed / status printed / disarmed / dry-run)
#   1  usage / input error (post-merge: a mode other than graph|search|both|off, or any flag but --dry-run)
#   2  env unusable (no crontab; unsupported platform; runner missing;
#      query tool errored; post-merge: graphify not an absolute executable on
#      PATH, the tick script missing; --rewrite-armed: a post-merge runner whose
#      mode line is absent, repeated or not graph|search|both)
#   3  dedup block — HIMMEL-GraphMap-* task(s) already armed; use --force
#      (never from post-merge, which re-arms its own row in place)
#   4  scheduler invocation failed (crontab rewrite), post-merge included
set -euo pipefail

TASK_PREFIX="HIMMEL-GraphMap-"
TASK_LUNA="${TASK_PREFIX}Luna"
TASK_HIMMEL="${TASK_PREFIX}Himmel"
TASK_AST_PREFIX="HIMMEL-GraphMapAst-"
TASK_AST_LUNA="${TASK_AST_PREFIX}Luna"
TASK_AST_HIMMEL="${TASK_AST_PREFIX}Himmel"
TASK_PUBLISH_PREFIX="HIMMEL-GraphPublish-"
TASK_PUBLISH_HIMMEL="${TASK_PUBLISH_PREFIX}Himmel"
TASK_SEMANTIC_LUNA="HIMMEL-GraphSemantic-Luna"
TASK_MATCH_RE="(${TASK_LUNA}|${TASK_HIMMEL}|${TASK_AST_LUNA}|${TASK_AST_HIMMEL}|${TASK_PUBLISH_HIMMEL}|${TASK_SEMANTIC_LUNA})"
TASK_LUNA_MATCH_RE="(${TASK_LUNA}|${TASK_AST_LUNA}|${TASK_SEMANTIC_LUNA})"
TASK_POST_MERGE="HIMMEL-PostMergeRefresh"
POST_MERGE_CADENCE_SECS=604800
POST_MERGE_STALL_SECS=3600
POST_MERGE_LOG_MAX_BYTES=1048576
CRONTAB_BIN="${GRAPHMAP_CRONTAB:-crontab}"

resolve_user_home() {
    printf '%s' "${HOME:-/tmp}"
}

SEMANTIC_API_SKIP_PREFIX="semantic skipped: API lane not opted in"
SEMANTIC_API_SKIP_TEXT="$SEMANTIC_API_SKIP_PREFIX; on this station the himmel graph comes from us with each update"
graph_role() {
    HOME="$(resolve_user_home)" node "$HIMMEL_ROOT/scripts/himmelctl/lib/graph-choices.js" role 2>/dev/null
}
semantic_api_opted_in() {
    [ "$(HOME="$(resolve_user_home)" node "$HIMMEL_ROOT/scripts/himmelctl/lib/graph-choices.js" role 2>/dev/null)" = publisher ]
}
KEPT_LANE_RUNNERS=""
keep_lane_runners_while_unreadable() {
    local gc="$HIMMEL_ROOT/scripts/himmelctl/lib/graph-choices.js" cause names fix leave
    [ "$LEAVE_PUBLISHER" -eq 0 ] || return 0
    [ "$(graph_role)" = unreadable ] || return 0
    names=$(HOME="$(resolve_user_home)" node "$gc" lane-runners 2>/dev/null | awk '{ printf "%s%s", (n++ ? " " : ""), $1 }')
    [ -n "$names" ] || return 0
    KEPT_LANE_RUNNERS=" $names "
    cause=$(HOME="$(resolve_user_home)" node "$gc" check 2>/dev/null | sed -n 's/^cause=//p' | head -n 1)
    fix=$(HOME="$(resolve_user_home)" node "$gc" alert-lines "$cause" 2>/dev/null | sed -n 2p)
    case "$fix" in
        *--leave-publisher*) leave="" ;;
        *) leave="; to drop their lane on purpose: bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed --leave-publisher" ;;
    esac
    echo "NOTE graphmap-cadence: the graph config is unreadable (cause=${cause:-unknown}), so the armed lane runners were left as they are: ${names% }; $fix$leave" >&2
}
lane_runner_kept() {
    case "$KEPT_LANE_RUNNERS" in *" $(basename "$1") "*) return 0 ;; esac
    return 1
}
note_semantic_api_off() {
    echo "NOTE graphmap-cadence: the API lane is not opted in on this station: it is not the graph publisher, so the semantic runners render without the lane and log a skip line on every fire; the himmel graph comes from us with each update" >&2
}

BAT_DIR="${GRAPHMAP_BAT_DIR:-$(resolve_user_home)/.claude/graphmap-cadence}"
SEMANTIC_PAUSE_MARKER="semantic.paused"

HIMMEL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
REFRESH_SCRIPT="$HIMMEL_ROOT/scripts/graphify/refresh-graph-map.sh"
# shellcheck source=../graphify/graph-out-root.sh
# shellcheck disable=SC1091
. "$HIMMEL_ROOT/scripts/graphify/graph-out-root.sh"
AST_UPDATE_SCRIPT="$HIMMEL_ROOT/scripts/graphify/ast-update.sh"
PUBLISH_CADENCE_SCRIPT="$HIMMEL_ROOT/scripts/graphify/graph-cadence.sh"
SEMANTIC_UPDATE_SCRIPT="$HIMMEL_ROOT/scripts/graphify/semantic-update.sh"
_publish_corpus_basename="$(basename "$HIMMEL_ROOT")"
PUBLISH_CORPUS_SLUG="$(printf '%s' "$_publish_corpus_basename" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/-\{2,\}/-/g' -e 's/^-//' -e 's/-$//')"
[ -n "$PUBLISH_CORPUS_SLUG" ] || PUBLISH_CORPUS_SLUG="repo"
PUBLISH_FLOW_NAME="graph-publish-${PUBLISH_CORPUS_SLUG}"

# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/cadence-format.sh"
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/crontab-locked-rmw.sh" || exit 4
# shellcheck source=../lib/observability-registry.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/observability-registry.sh"
# shellcheck source=../lib/macos-fda-warning.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/macos-fda-warning.sh"
# shellcheck source=../lib/llm-backend.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/llm-backend.sh"

LUNA_TIME="13:00"
HIMMEL_TIME="13:20"
WEEKLY_DAY_CRON="0"

AST_LUNA_TIME="00:05"
AST_HIMMEL_TIME="00:15"

GRAPH_PUBLISH_TIME="00:35"
LUNA_SEMANTIC_MINUTE="50"
LUNA_SEMANTIC_EVERY_HOURS=2
LUNA_SEMANTIC_MAX_FILES=20
LUNA_SEMANTIC_RUN_USD="2.00"
LUNA_SEMANTIC_PAUSE_MARKER="semantic-luna.paused"

default_vault() {
    if [ -n "${LUNA_VAULT_PATH:-}" ]; then
        printf '%s' "$LUNA_VAULT_PATH"
        return
    fi
    printf '%s/Documents/luna' "$(resolve_user_home)"
}
VAULT="$(default_vault)"
FORCE=0
REWRITE_ARMED=0
LEAVE_PUBLISHER=0
PUBLISH_EVERY_SET=0
DRY_RUN=0
AST_ONLY=0
LUNA_ONLY=0

WITH_PUBLISH=0
PUBLISH_EVERY_HOURS=6
PUBLISH_SEMANTIC=0
SEMANTIC_ACTIVE=0
WITH_LUNA_SEMANTIC=0
API_ACCOUNT=""

LUNA_TITLE="Graphify Luna Map"
LUNA_SLUG="graphify-luna-map"
LUNA_TAG="luna"
HIMMEL_TITLE="Graphify Himmel Map"
HIMMEL_SLUG="graphify-himmel-map"
HIMMEL_TAG="himmel"
BACKEND="claude-api"
LUNA_MAP_BACKEND="claude-cli"

GRAPHIFY_BIN=""
GRAPHIFY_DIR=""
CLAUDE_BIN=""
CLAUDE_DIR=""

usage() {
    cat <<'EOF'
Usage: graphmap-cadence.sh <arm|status|disarm|converge> [flags]
       graphmap-cadence.sh post-merge <graph|search|both|off> [--dry-run]

Arm the OS scheduler with the recurring graphify graph cadence for the himmel
corpus (the Luna corpus only via `arm --luna-only`): a free structural (AST)
refresh (`graphify update <corpus> --force`,
via the promote-lock wrapper — no bank, no claude session) AND a
semantic refresh per corpus (fence-safe incremental extraction + curated-MOC
republish, `bash refresh-graph-map.sh ...` on the claude-api backend with the
lane env baked in; the Luna map row stays on claude-cli, gated by
usage-preflight.sh inside refresh-graph-map.sh). The structural pair never
opens a claude session.

Subcommands:
  arm      Register the HIMMEL cadence tasks. The Luna graph tasks are off unless you
           run `arm --luna-only`; a bare arm neither adds nor replaces them.
           Dedup-guarded: refuses (rc=3) if a
           task in the scope being armed already exists; --force replaces.
  status   Show which cadence tasks are armed (+ next run time).
  converge Run every armed free runner (AST, publish) once, now; never a billed
           one. Used by himmelctl ensure. --dry-run lists them.
           Exit 5: an armed runner is missing or failed.
  disarm   Remove every cadence task (idempotent; rc=0 if nothing was armed).
           With --luna-only: remove only the Luna rows and runners and unregister
           only the Luna names from the observability registry (so doctor C24 stops
           expecting them); every himmel row stays armed and registered.
           A full disarm also removes the post-merge tick; --luna-only leaves it.
  post-merge graph|search|both|off
           Arm or remove ONLY the post-merge refresh tick (HIMMEL-PostMergeRefresh,
           every minute) and its bare runner: it refreshes the code graph after a
           merge (graph), only the himmel search index (search), or both (both). It adds no
           other row, and arm and arm --force leave it alone. The runner pins the
           arm-time PATH, runs from its own directory, moves its log aside once it
           passes 1 MB (checked before each fire) and
           raises post-merge-tick when the tick exits non-zero; it writes no flow
           rows. The mode sits in one `# himmel-post-merge-mode:` line in the runner,
           which arm --rewrite-armed keeps (and refuses any other form of).
           off removes the row, the runner and the registrations.

Flags (arm only, except --dry-run and --luna-only):
  --luna-time <HH:MM>    Weekly luna-map time, 24h local   (default 13:00,
                         semantic worker only; used by arm --luna-only)
  --himmel-time <HH:MM>  Daily himmel-map time, 24h local  (default 13:20,
                         semantic worker only; staggered 20min after luna to
                         reduce the chance of the two extraction jobs
                         overlapping — different corpora/out-dirs, so no
                         shared lock serializes them)
  --vault <PATH>         Luna vault root (default: $LUNA_VAULT_PATH if set,
                         else <user-profile>/Documents/luna). The vault's
                         60-Maps/ is where the curated MOCs are published.
  --force                Replace existing HIMMEL-GraphMap-* tasks
  --rewrite-armed        Regenerate ONLY the runner files that already exist, at the
                         current runner format. Touches no crontab row (nothing is
                         added, removed or rescheduled) and creates no runner. Use it
                         to pick up a runner-format bump on an armed station. Pass the
                         same --vault as when it was armed (the runners are rebuilt from
                         this invocation, as with arm --force). Refused
                         with --force, --ast-only, --with-publish, --publish-semantic,
                         --with-luna-semantic, --semantic-active, --publish-every-hours.
                         While the graph config reads unreadable (see
                         docs/internals/graph-cadence.md, "Repairing an unreadable
                         graph config"), arm --rewrite-armed and arm --force leave
                         every armed runner that holds HIMMEL_API_LANE=on as it is.
  --leave-publisher      With --rewrite-armed only: re-render those runners without the
                         lane even while the graph config reads unreadable. Refused
                         (exit 2) while graphify.semantic_api_ok is true: remove it first.
  --dry-run             Print what would happen, touch nothing
                         (honored by arm AND disarm)
  --luna-only            Scope arm or disarm to the Luna-corpus rows alone
                         (HIMMEL-GraphMap-Luna, HIMMEL-GraphMapAst-Luna and
                         HIMMEL-GraphSemantic-Luna). This is the ONLY way to arm
                         the Luna rows. arm --luna-only leaves the himmel rows
                         alone (its dedup guard and
                         --force look only at the Luna rows); combine with
                         --ast-only for the free structural row alone and
                         --with-luna-semantic to add the semantic worker. Refused
                         with --with-publish and --rewrite-armed.
  --ast-only             Arm/dedup-check ONLY the free structural (AST) row of the
                         scope being armed (himmel's, or Luna's with --luna-only).
                         That scope's semantic row is left
                         absent/untouched and its backend credential is not
                         required. Re-arm without --ast-only later to add the
                         semantic row back in (--force to replace).
  --with-publish         Also register the publish worker
                         (HIMMEL-GraphPublish-Himmel, every 6h). Opt-in:
                         arm leaves it out by default.
  --publish-every-hours N  Publish worker interval in hours (1,2,3,4,6,8,12;
                         default 6). Cron only.
  --publish-semantic     With --with-publish: the publish worker also runs the
                         claude-api semantic pass (graph-cadence --semantic).
                         Cron only. Arms PAUSED: arm writes the
                         semantic.paused marker; rm it to resume.
  --semantic-active      With --publish-semantic or --with-luna-semantic: arm
                         without the marker, so the semantic pass runs from the
                         first fire.
  --with-luna-semantic   With --luna-only: also register the luna semantic worker
                         (HIMMEL-GraphSemantic-Luna, every 2h): capped
                         claude-api semantic-update over the vault. Cron only.
                         Arms PAUSED: arm writes semantic-luna.paused; rm it
                         to resume. Needs --api-account.
  --api-account <letter> With --with-luna-semantic: the API account the luna
                         semantic runner names (never auto).
                         arm --rewrite-armed keeps the account the runner was
                         armed with, and refuses a runner armed with auto or
                         none (re-arm it with --force --api-account).

The two claude-api semantic runners above spend the station's own API key, so they
render the API lane only on the station that builds and publishes the himmel graph
(graphify.semantic_api_ok is the JSON literal true in ~/.himmel/config.json, an
operator edit no env var overrides). On every other station the runners still arm,
carry no HIMMEL_API_LANE and no claude-api backend, and log a "semantic skipped"
line on every fire: the himmel graph comes from us with each update.

The structural (AST) pair's offsets (luna daily 00:05, himmel hourly at :15)
are NOT flags — see WEEKLY_DAY_*/AST_*_TIME in this script.

WHY Sunday 13:00 / 13:20 local for the semantic pair: a quiet day/time
default, staggered 20min to reduce the chance of the two extraction jobs
overlapping (not a guarantee — they use different corpora/out-dirs, so no
shared lock serializes them). The times are a quiet-hours default, not a
provider off-peak window. The extraction backend is NOT a flag here — it is
fixed as BACKEND in this script (claude-api); a runner armed before that
default keeps its baked backend until `arm --rewrite-armed` regenerates it
(status flags a himmel runner still on claude-cli).
EOF
}

SUBCMD="${1:-}"
if [ -z "$SUBCMD" ]; then
    echo "ERR graphmap-cadence: subcommand required (arm|status|disarm|converge)" >&2
    usage >&2
    exit 1
fi
shift
PM_MODE=""
case "$SUBCMD" in
    arm|status|disarm|converge) ;;
    post-merge)
        PM_MODE="${1:-}"; [ $# -eq 0 ] || shift
        for _pm_arg in "$@"; do
            [ "$_pm_arg" = --dry-run ] || { echo "ERR graphmap-cadence: post-merge takes only --dry-run (got '$_pm_arg')" >&2; exit 1; }
        done ;;
    -h|--help) usage; exit 0 ;;
    *)
        echo "ERR graphmap-cadence: unknown subcommand: $SUBCMD" >&2
        usage >&2
        exit 1
        ;;
esac

while [ $# -gt 0 ]; do
    case "$1" in
        --luna-time)     LUNA_TIME="${2:-}"; shift 2 ;;
        --luna-time=*)   LUNA_TIME="${1#--luna-time=}"; shift ;;
        --himmel-time)   HIMMEL_TIME="${2:-}"; shift 2 ;;
        --himmel-time=*) HIMMEL_TIME="${1#--himmel-time=}"; shift ;;
        --vault)         VAULT="${2:-}"; shift 2 ;;
        --vault=*)       VAULT="${1#--vault=}"; shift ;;
        --force)         FORCE=1; shift ;;
        --rewrite-armed) REWRITE_ARMED=1; shift ;;
        --leave-publisher) LEAVE_PUBLISHER=1; shift ;;
        --dry-run)       DRY_RUN=1; shift ;;
        --ast-only)      AST_ONLY=1; shift ;;
        --luna-only)     LUNA_ONLY=1; shift ;;
        --with-publish)  WITH_PUBLISH=1; shift ;;
        --publish-every-hours)   PUBLISH_EVERY_HOURS="${2:-}"; PUBLISH_EVERY_SET=1; shift 2 ;;
        --publish-every-hours=*) PUBLISH_EVERY_HOURS="${1#--publish-every-hours=}"; PUBLISH_EVERY_SET=1; shift ;;
        --publish-semantic)      PUBLISH_SEMANTIC=1; shift ;;
        --semantic-active)       SEMANTIC_ACTIVE=1; shift ;;
        --with-luna-semantic)    WITH_LUNA_SEMANTIC=1; shift ;;
        --api-account)           API_ACCOUNT="${2:-}"; shift 2 ;;
        --api-account=*)         API_ACCOUNT="${1#--api-account=}"; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)
            echo "ERR graphmap-cadence: unknown arg: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    linux*|Linux*)               PLATFORM=linux ;;
    darwin*|Darwin*)             PLATFORM=macos ;;
    *)                           PLATFORM=unknown ;;
esac
case "$PLATFORM" in
    linux|macos)
        command -v "$CRONTAB_BIN" >/dev/null 2>&1 || {
            echo "ERR graphmap-cadence: '$CRONTAB_BIN' not on PATH (required on $PLATFORM)" >&2
            exit 2
        }
        ;;
    *)
        echo "ERR graphmap-cadence: unsupported platform (OSTYPE=${OSTYPE:-})" >&2
        echo "    Supported: Linux/macOS (crontab)" >&2
        exit 2
        ;;
esac

case "$PUBLISH_EVERY_HOURS" in
    1|2|3|4|6|8|12) ;;
    *) echo "ERR graphmap-cadence: --publish-every-hours must be one of 1 2 3 4 6 8 12 (got '$PUBLISH_EVERY_HOURS')" >&2; exit 1 ;;
esac
if [ "$PUBLISH_SEMANTIC" -eq 1 ] && [ "$WITH_PUBLISH" -ne 1 ]; then
    echo "ERR graphmap-cadence: --publish-semantic needs --with-publish" >&2; exit 1
fi
if [ "$WITH_LUNA_SEMANTIC" -eq 1 ] && [ "$LUNA_ONLY" -ne 1 ]; then
    echo "ERR graphmap-cadence: --with-luna-semantic needs --luna-only (the Luna graph tasks are off unless arm --luna-only asks for them)" >&2; exit 1
fi
if [ "$LUNA_ONLY" -eq 1 ] && { [ "$WITH_PUBLISH" -eq 1 ] || [ "$REWRITE_ARMED" -eq 1 ]; }; then
    echo "ERR graphmap-cadence: --luna-only cannot combine with --with-publish or --rewrite-armed (the publish worker is himmel-only; --rewrite-armed rebuilds every runner)" >&2; exit 1
fi
if [ "$REWRITE_ARMED" -eq 1 ] && { [ "$FORCE" -eq 1 ] || [ "$AST_ONLY" -eq 1 ] || [ "$WITH_PUBLISH" -eq 1 ] \
        || [ "$PUBLISH_SEMANTIC" -eq 1 ] || [ "$WITH_LUNA_SEMANTIC" -eq 1 ] || [ "$SEMANTIC_ACTIVE" -eq 1 ] \
        || [ "$PUBLISH_EVERY_SET" -eq 1 ] || [ -n "$API_ACCOUNT" ]; }; then
    echo "ERR graphmap-cadence: --rewrite-armed cannot combine with --force, --ast-only, --with-publish, --publish-semantic, --with-luna-semantic, --semantic-active, --publish-every-hours or --api-account (it touches no crontab row; the account is read from the armed runner)" >&2; exit 1
fi
if [ "$LEAVE_PUBLISHER" -eq 1 ]; then
    if [ "$SUBCMD" != arm ] || [ "$REWRITE_ARMED" -ne 1 ]; then
        echo "ERR graphmap-cadence: --leave-publisher only combines with arm --rewrite-armed" >&2; exit 1
    fi
    if [ "$(graph_role)" = publisher ]; then
        echo "ERR graphmap-cadence: --leave-publisher refused: remove graphify.semantic_api_ok first (then bash scripts/lib/config-audit.sh accept); nothing was rewritten" >&2; exit 2
    fi
fi
if [ "$WITH_LUNA_SEMANTIC" -eq 1 ] && ! llm_backend_api_account_ok "$API_ACCOUNT"; then
    echo "ERR graphmap-cadence: --with-luna-semantic needs --api-account $LLM_API_ACCOUNTS_TEXT (got '${API_ACCOUNT:-}'): the luna semantic worker never runs on auto" >&2; exit 2
fi
if [ -n "$API_ACCOUNT" ] && [ "$WITH_LUNA_SEMANTIC" -eq 0 ]; then
    echo "ERR graphmap-cadence: --api-account only applies to --with-luna-semantic" >&2; exit 1
fi
if [ "$SUBCMD" = post-merge ]; then
    case "$PM_MODE" in
        graph|search|both|off) ;;
        *) echo "ERR graphmap-cadence: post-merge needs a mode: graph, search, both or off (got '$PM_MODE')" >&2; usage >&2; exit 1 ;;
    esac
fi

installed_semantic_backend() {
    local name="$1" fallback="${2:-$BACKEND}" runner match
    runner="$BAT_DIR/$name.sh"
    if [ -f "$runner" ]; then
        match=$(grep -o -- '--backend [^[:space:]]*' "$runner" | head -1 || true)
        if [ -n "$match" ]; then
            printf 'installed: %s' "${match#--backend }"
        else
            printf 'installed: no --backend flag in runner'
        fi
    else
        printf 'configured: %s' "$fallback"
    fi
}

task_summary() {
    case "$1" in
        "$TASK_LUNA")       printf ' -> refresh-graph-map luna (weekly, semantic, %s)' "$(installed_semantic_backend graphmap-luna "$LUNA_MAP_BACKEND")" ;;
        "$TASK_HIMMEL")     printf ' -> refresh-graph-map himmel (daily, semantic, %s)' "$(installed_semantic_backend graphmap-himmel)"
                            if [ "$(installed_semantic_backend graphmap-himmel)" = "installed: claude-cli" ]; then
                                printf ' -- armed on the old subscription backend: run bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed'
                            fi ;;
        "$TASK_AST_LUNA")   printf ' -> graphify update luna (daily, structural, free)' ;;
        "$TASK_AST_HIMMEL") printf ' -> graphify update himmel (hourly, structural, free)' ;;
        "$TASK_PUBLISH_HIMMEL") printf ' -> graph-cadence publish himmel (auto-merge; interval = cron schedule; --publish-semantic adds a billed claude-api pass)' ;;
        "$TASK_SEMANTIC_LUNA") printf ' -> semantic-update luna (every 2h, billed claude-api, capped; pause marker %s)' "$LUNA_SEMANTIC_PAUSE_MARKER" ;;
    esac
}

log_summary() {
    awk '
        { sub(/\r$/, "") }
        /returned a hollow response/ { hollow++ }
        /[[:space:]]tokens:[[:space:]]/ { tok = substr($0, index($0, "tokens:") + 8) }
        /chunk [0-9]+\/[0-9]+ done/ {
            if (match($0, /chunk [0-9]+\/[0-9]+/)) chunk = substr($0, RSTART, RLENGTH)
        }
        END {
            if (hollow == 0 && tok == "" && chunk == "") exit 0
            out = (tok != "" ? tok : "NO tokens summary (run did not finish)")
            if (chunk != "") out = out " | last " chunk
            n = hollow + 0
            out = out " | " n " hollow responses"
            if (hollow > 15) out = out " -- HOLLOW-BISECT STORM"
            print out
        }
    ' "$1" 2>/dev/null || true
}

status_log() {
    local log="$1" kind="${2:-}" mtime last summary
    if [ -f "$log" ]; then
        mtime=$(date -r "$log" '+%Y-%m-%d %H:%M' 2>/dev/null \
            || stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$log" 2>/dev/null \
            || echo '?')
        last=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r' || true)
        echo "  run log    $log (last write: $mtime)"
        if [ -n "$last" ]; then
            echo "             last line: $last"
        fi
        if [ "$kind" = "partial" ] && [ "$last" = "[exit rc=4]" ]; then
            echo "             run outcome: partial progress - stopped at the chunk cap (exit 4, not a failure); the next run resumes from the kept cache"
        fi
        summary=$(log_summary "$log")
        if [ -n "$summary" ]; then
            echo "             run summary: $summary"
        fi
    elif [ -f "$log.prev" ]; then
        echo "  run log    $log (rotated — see .log.prev; no run since last rotation)"
    else
        echo "  run log    $log (absent — task has not fired yet)"
    fi
    if [ -f "$log.prev" ]; then
        mtime=$(date -r "$log.prev" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?')
        last=$(tail -n 1 "$log.prev" 2>/dev/null | tr -d '\r' || true)
        echo "  prev log   $log.prev (last write: $mtime)"
        if [ -n "$last" ]; then
            echo "             last line: $last"
        fi
        summary=$(log_summary "$log.prev")
        if [ -n "$summary" ]; then
            echo "             run summary: $summary"
        fi
    fi
}

validate_arm_inputs() {
    if ! [[ "$LUNA_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR graphmap-cadence: --luna-time must be HH:MM (24h), got: $LUNA_TIME" >&2
        exit 1
    fi
    if ! [[ "$HIMMEL_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR graphmap-cadence: --himmel-time must be HH:MM (24h), got: $HIMMEL_TIME" >&2
        exit 1
    fi
    if [ ! -d "$VAULT" ]; then
        echo "ERR graphmap-cadence: --vault is not a directory: $VAULT" >&2
        exit 1
    fi
    if [ ! -f "$REFRESH_SCRIPT" ]; then
        echo "ERR graphmap-cadence: refresh-graph-map.sh not found at $REFRESH_SCRIPT" >&2
        exit 2
    fi
    if [ ! -f "$AST_UPDATE_SCRIPT" ]; then
        echo "ERR graphmap-cadence: ast-update.sh not found at $AST_UPDATE_SCRIPT" >&2
        exit 2
    fi
    if [ ! -f "$PUBLISH_CADENCE_SCRIPT" ]; then
        echo "ERR graphmap-cadence: graph-cadence.sh not found at $PUBLISH_CADENCE_SCRIPT" >&2
        exit 2
    fi
    if ! GRAPHIFY_BIN=$(command -v graphify 2>/dev/null); then
        {
            echo "ERR graphmap-cadence: 'graphify' not on PATH at arm time, but every armed task shells it at fire time."
            echo "    The scheduler fires with a minimal PATH, so this must resolve HERE — arming now would"
            echo "    produce a cadence that fails on every fire. Install graphify (or put it on PATH)"
            echo "    and re-arm."
        } >&2
        exit 2
    fi
    case "$GRAPHIFY_BIN" in
        /*) : ;;
        *)
            echo "ERR graphmap-cadence: 'graphify' resolved to a non-absolute path ('$GRAPHIFY_BIN') — a shell function/alias or a relative PATH entry cannot be pinned into a scheduled runner. Install it on PATH as a real executable and re-arm." >&2
            exit 2 ;;
    esac
    if [ ! -f "$GRAPHIFY_BIN" ] || [ ! -x "$GRAPHIFY_BIN" ]; then
        echo "ERR graphmap-cadence: 'graphify' resolved to '$GRAPHIFY_BIN', which is not an executable file — refusing to pin it into a scheduled runner." >&2
        exit 2
    fi
    GRAPHIFY_DIR=$(dirname "$GRAPHIFY_BIN")
    local LUNA_MAP_NEEDS_CLAUDE=0
    if [ "$LUNA_ONLY" -eq 1 ] || { [ "$REWRITE_ARMED" -eq 1 ] && [ -f "$CRON_RUNNER_LUNA" ]; }; then LUNA_MAP_NEEDS_CLAUDE=1; fi
    if [ "$AST_ONLY" -eq 0 ] && { [ "$REWRITE_ARMED" -ne 1 ] || [ -f "$CRON_RUNNER_LUNA" ] \
            || [ -f "$CRON_RUNNER_HIMMEL" ] || [ -f "$CRON_RUNNER_SEMANTIC_LUNA" ]; }; then
        validate_backend_credential
        case "$LUNA_MAP_NEEDS_CLAUDE" in
            1)
                if ! CLAUDE_BIN=$(command -v claude 2>/dev/null); then
                    {
                        echo "ERR graphmap-cadence: 'claude' not on PATH at arm time, but the Luna map runner's claude-cli backend shells it at fire time."
                        echo "    The scheduler fires with a minimal PATH, so this must resolve HERE — arming now would"
                        echo "    produce a cadence that fails on every semantic fire. Install the claude CLI (or put it on"
                        echo "    PATH), or arm with --ast-only to skip the semantic pair."
                    } >&2
                    exit 2
                fi
                case "$CLAUDE_BIN" in
                    /*|[A-Za-z]:[/\\]*) : ;;
                    *)
                        echo "ERR graphmap-cadence: 'claude' resolved to a non-absolute path ('$CLAUDE_BIN') — a shell function/alias or a relative PATH entry cannot be pinned into a scheduled runner. Install it on PATH as a real executable and re-arm." >&2
                        exit 2 ;;
                esac
                if [ ! -f "$CLAUDE_BIN" ] || [ ! -x "$CLAUDE_BIN" ]; then
                    echo "ERR graphmap-cadence: 'claude' resolved to '$CLAUDE_BIN', which is not an executable file — refusing to pin it into a scheduled runner." >&2
                    exit 2
                fi
                CLAUDE_DIR=$(dirname "$CLAUDE_BIN")
                ;;
        esac
    fi
}

validate_backend_credential() {
    local key_var=""
    case "$BACKEND" in
        glm|zai-glm)   key_var="ZAI_API_KEY" ;;
        deepseek)      key_var="DEEPSEEK_API_KEY" ;;
        claude|claude-cli|ollama) return 0 ;;
        claude-api)    return 0 ;;
        *)
            {
                echo "ERR graphmap-cadence: backend '$BACKEND' is not classified by the arm-time credential check, so arming cannot verify it will reach its provider unattended."
                echo "    Add it to validate_backend_credential (with its API-key variable, or as credential-free) and re-arm."
            } >&2
            exit 2 ;;
    esac

    if credential_in_dotenv "$key_var"; then
        return 0
    fi

    {
        echo "ERR graphmap-cadence: the semantic pair runs on the '$BACKEND' backend, which needs $key_var, but it is not in the primary checkout's .env."
        echo "    Arming now would register tasks that report ARMED while every weekly semantic run fails unattended."
        echo "    A value exported in THIS shell is deliberately not accepted: the schedulers start with their own"
        echo "    environment and the generated runners carry no secrets, so it cannot be shown to reach the run."
        echo "    Put $key_var in .env — the source refresh-graph-map.sh reads at fire time — and re-arm."
        echo "    The structural/AST pair needs no credential."
    } >&2
    exit 2
}

credential_in_dotenv() {
    local key_var="$1"
    local dotenv_root=""
    if [ -n "${GRAPHMAP_DOTENV_ROOT:-}" ]; then
        if [ "${GRAPHMAP_TEST_MODE:-}" = "1" ] \
           && [ -f "${GRAPHMAP_CRONTAB:-}" ]; then
            dotenv_root="$GRAPHMAP_DOTENV_ROOT"
        else
            echo "WARN graphmap-cadence: GRAPHMAP_DOTENV_ROOT is set but IGNORED -- it is a test seam, honoured only alongside a fake scheduler (GRAPHMAP_CRONTAB). The credential check is reading the primary checkout's .env, as a real arm must." >&2
        fi
    fi
    (
        unset "$key_var"
        # shellcheck source=../lib/load-dotenv.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/load-dotenv.sh" >/dev/null 2>&1 || exit 1
        if [ -n "$dotenv_root" ]; then
            load_dotenv --root "$dotenv_root" "$key_var" >/dev/null 2>&1 || exit 1
        else
            load_dotenv "$key_var" >/dev/null 2>&1 || exit 1
        fi
        [ -n "${!key_var:-}" ]
    )
}

CRON_RUNNER_LUNA="$BAT_DIR/graphmap-luna.sh"
CRON_RUNNER_HIMMEL="$BAT_DIR/graphmap-himmel.sh"
CRON_RUNNER_AST_LUNA="$BAT_DIR/graphmap-ast-luna.sh"
CRON_RUNNER_AST_HIMMEL="$BAT_DIR/graphmap-ast-himmel.sh"
CRON_RUNNER_PUBLISH_HIMMEL="$BAT_DIR/graphmap-publish-himmel.sh"
CRON_RUNNER_SEMANTIC_LUNA="$BAT_DIR/graphmap-semantic-luna.sh"
CRON_RUNNER_POST_MERGE="$BAT_DIR/post-merge-refresh.sh"
POST_MERGE_SCRIPT="$HIMMEL_ROOT/scripts/luna/post-merge-refresh.sh"

cron_escape() {
    if printf '%s' "$1" | grep -qP '[[:cntrl:]]' 2>/dev/null \
       || printf '%s' "$1" | LC_ALL=C grep -q $'[\x01-\x1f\x7f]'; then
        echo "ERR graphmap-cadence: cron_escape: argument contains control characters — rejected" >&2
        return 2
    fi
    local s
    s=$(printf '%q' "$1")
    printf '%s' "${s//%/\\%}"
}

CRON_TAB=""
cron_read() {
    local err_file rc
    err_file=$(mktemp -t graphmap-cadence.err.XXXXXX)
    set +e
    CRON_TAB=$(LC_ALL=C "$CRONTAB_BIN" -l 2>"$err_file")
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 1 ] && { [ ! -s "$err_file" ] || grep -qi 'no crontab' "$err_file"; }; then
            CRON_TAB=""
        else
            echo "ERR graphmap-cadence: crontab -l failed (rc=$rc) — refusing to treat as empty crontab:" >&2
            cat "$err_file" >&2
            echo "    Non-vixie crons (busybox, Solaris) phrase 'no crontab yet' differently;" >&2
            echo "    if that is what tripped this, install an empty crontab to unblock:" >&2
            echo "        crontab - </dev/null" >&2
            rm -f "$err_file"
            exit 2
        fi
    fi
    rm -f "$err_file"
}

cron_install() {
    local tab_file="$1" err_file
    err_file=$(mktemp -t graphmap-cadence.err.XXXXXX)
    if ! crontab_write "$CRONTAB_BIN" < "$tab_file" 2>"$err_file"; then
        echo "ERR graphmap-cadence: crontab install failed:" >&2
        cat "$err_file" >&2
        rm -f "$err_file"
        echo "    rejected crontab left at: $tab_file" >&2
        return 4
    fi
    rm -f "$err_file" "$tab_file"
}

cron_existing() {
    printf '%s\n' "$CRON_TAB" | grep -E "# ${TASK_MATCH_RE}\$" || true
}

cron_payload() {
    local q_bash="$1" q_script="$2" name="$3" q_corpus="$4" q_maps="$5" q_title="$6" slug="$7" tag="$8" q_out_root="${9:-}"
    local backend="$LUNA_MAP_BACKEND" lane=""
    if [ "$name" = himmel ]; then
        if ! semantic_api_opted_in; then
            printf 'echo "[%s]"' "$SEMANTIC_API_SKIP_TEXT"
            return 0
        fi
        backend="claude-api" lane="HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto "
    fi
    if [ -z "$q_out_root" ]; then printf 'unset GRAPHIFY_OUT_ROOT; '; fi
    printf '%s%s %s --name %s --corpus-root %s --maps-dir %s --title %s --slug %s --backend %s --corpus-tag %s' \
        "$lane" "$q_bash" "$q_script" "$name" "$q_corpus" "$q_maps" "$q_title" "$slug" "$backend" "$tag"
    if [ -n "$q_out_root" ]; then printf ' --out-root %s' "$q_out_root"; fi
    if [ "$name" = himmel ]; then printf ' --merge-into-live'; fi
}

ast_cron_payload() {
    local q_bash="$1" q_script="$2" q_corpus="$3" q_out_dir="${4:-}"
    if [ -z "$q_out_dir" ]; then printf 'unset GRAPHIFY_OUT; '; fi
    if [ -n "$q_out_dir" ]; then printf 'GRAPHIFY_OUT=%s ' "$q_out_dir"; fi
    printf '%s %s %s' "$q_bash" "$q_script" "$q_corpus"
}

publish_cron_payload() {
    local q_bash="$1" q_script="$2" q_corpus="$3"
    local base
    base=$(printf '%s %s --corpus-root %s --flow-name %q' "$q_bash" "$q_script" "$q_corpus" "$PUBLISH_FLOW_NAME")
    if [ "$PUBLISH_SEMANTIC" -ne 1 ]; then
        printf '%s' "$base"
        return 0
    fi
    if ! semantic_api_opted_in; then
        printf 'echo "[%s]"; %s' "$SEMANTIC_API_SKIP_TEXT" "$base"
        return 0
    fi
    local q_pause
    q_pause=$(printf '%q' "$BAT_DIR/$SEMANTIC_PAUSE_MARKER")
    printf 'if [ -e %s ]; then echo "[semantic paused: marker present]"; %s; else echo "[semantic active]"; HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto GRAPH_CADENCE_SEMANTIC_BACKEND=claude-api %s --semantic; fi' "$q_pause" "$base" "$base"
}

armed_luna_semantic_account() {
    sed -n -e 's/.*HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=\([^ ]*\) .*/\1/p' -e 's/.*; api account \([^]]*\)\].*/\1/p' "$1" | head -n 1
}

luna_semantic_cron_payload() {
    local q_bash="$1" q_script="$2" q_corpus="$3" q_out_dir="${4:-}" q_account="${5:-}"
    local q_pause base
    if ! semantic_api_opted_in; then
        printf 'echo "[%s%s]"' "$SEMANTIC_API_SKIP_TEXT" "${q_account:+; api account $q_account}"
        return 0
    fi
    q_pause=$(printf '%q' "$BAT_DIR/$LUNA_SEMANTIC_PAUSE_MARKER")
    base=$(printf '%s %s --name luna --corpus-root %s --corpus-class luna-personal --backend claude-api --max-files %s --max-run-usd %s' \
        "$q_bash" "$q_script" "$q_corpus" "$LUNA_SEMANTIC_MAX_FILES" "$LUNA_SEMANTIC_RUN_USD")
    local env_prefix="HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=$q_account" unset_out=''
    if [ -n "$q_out_dir" ]; then env_prefix="$env_prefix GRAPHIFY_OUT=$q_out_dir"; else unset_out='unset GRAPHIFY_OUT; '; fi
    printf 'if [ -e %s ]; then echo "[semantic paused: marker present]"; else %s%s %s; fi' "$q_pause" "$unset_out" "$env_prefix" "$base"
}

# shellcheck disable=SC2016  # single-quoted $log/$(date)/_rc are emitted literally for the runner's own /bin/sh
emit_runner() {
    local name="$1" payload="$2" q_log="$3" q_himmel="$4" q_node_dir="${5:-}" q_graphify_dir="${6:-}" declare_ollama="${7:-0}" q_claude_dir="${8:-}" flow="${9:-}" skip_rcs="${10:-}"
    printf '#!/bin/sh\n'
    printf '# %s runner — generated by graphmap-cadence.sh arm\n' "$name"
    printf '# %s %s\n' "$CADENCE_FORMAT_MARKER" "$CADENCE_RUNNER_FORMAT_VERSION"
    if [ -n "$q_node_dir" ]; then
        printf 'export PATH=%s:$PATH\n' "$q_node_dir"
    fi
    if [ -n "$q_graphify_dir" ]; then
        printf 'export PATH=%s:$PATH\n' "$q_graphify_dir"
    fi
    if [ -n "$q_claude_dir" ]; then
        printf 'export PATH=%s:$PATH\n' "$q_claude_dir"
        cadence_oauth_token_lines
    fi
    if [ "$declare_ollama" -eq 1 ]; then
        printf 'export GRAPHIFY_DECLARED_BACKEND=ollama\n'
    fi
    printf 'log=%s\n' "$q_log"
    printf 'if [ -f "$log" ]; then\n'
    printf '    mv -f "$log" "$log.prev" || echo "[rotation failed: mv $log -> $log.prev]" >> "$log" 2>&1\n'
    printf 'fi\n'
    printf '{\n'
    printf '    echo "[fired $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\'')]"\n'
    printf '    cd %s || exit 1\n' "$q_himmel"
    local q_flow_lib q_alert_lib
    if [ -n "$flow" ]; then
        q_flow_lib=$(printf '%q' "$HIMMEL_ROOT/scripts/lib/flow-run-ledger.sh")
        q_alert_lib=$(printf '%q' "$HIMMEL_ROOT/scripts/luna/cadence-alert.sh")
        cadence_posix_worker_start "$q_flow_lib" "$flow" "$name"
    fi
    printf '    _rc=0; %s || _rc=$?\n' "$payload"
    if [ -n "$flow" ]; then
        cadence_posix_worker_end "$q_flow_lib" "$q_alert_lib" "$flow" 0 "$skip_rcs"
    fi
    printf '    echo "[exit rc=$_rc]"\n'
    printf '} >> "$log" 2>&1\n'
    [ -z "$flow" ] || printf 'exit "$_rc"\n'
}

status_freshness() {
    local mtime graph_age=unknown search=""
    if mtime=$(stat -c %Y "$HIMMEL_ROOT/graphify-out/graph.json" 2>/dev/null || stat -f %m "$HIMMEL_ROOT/graphify-out/graph.json" 2>/dev/null); then
        graph_age="$(( ($(date +%s) - mtime) / 60 ))m ago"
    fi
    if command -v qmd >/dev/null 2>&1; then
        search=$(cd "$HOME" && qmd collection list 2>/dev/null | awk '/\(qmd:\/\//{name=$1} /^ *Updated:/{printf "%s%s %s %s", sep, name, $2, $3; sep=", "}') || search=""
    fi
    echo "freshness: himmel code graph $graph_age | search: ${search:-unknown}"
}

cmd_status() {
    cron_read
    echo "graphmap-cadence status:"
    local name log entry sched n_entries dup
    for name in "$TASK_LUNA" "$TASK_HIMMEL" "$TASK_AST_LUNA" "$TASK_AST_HIMMEL" "$TASK_PUBLISH_HIMMEL" "$TASK_SEMANTIC_LUNA"; do
        case "$name" in
            "$TASK_LUNA")       log="$BAT_DIR/graphmap-luna.log" ;;
            "$TASK_HIMMEL")     log="$BAT_DIR/graphmap-himmel.log" ;;
            "$TASK_AST_LUNA")   log="$BAT_DIR/graphmap-ast-luna.log" ;;
            "$TASK_AST_HIMMEL") log="$BAT_DIR/graphmap-ast-himmel.log" ;;
            "$TASK_PUBLISH_HIMMEL") log="$BAT_DIR/graphmap-publish-himmel.log" ;;
            "$TASK_SEMANTIC_LUNA") log="$BAT_DIR/graphmap-semantic-luna.log" ;;
        esac
        entry=$(printf '%s\n' "$CRON_TAB" | grep -E "^[[:space:]]*[^#[:space:]].*# ${name}\$" | head -1 || true)
        if [ -n "$entry" ]; then
            sched=$(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}')
            n_entries=$(printf '%s\n' "$CRON_TAB" | grep -cE "^[[:space:]]*[^#[:space:]].*# ${name}\$" || true)
            dup=""
            [ "$n_entries" -gt 1 ] && dup=" [DUPLICATE: $n_entries cron entries]"
            echo "ARMED      $name (cron: $sched)$dup$(task_summary "$name")"
        else
            echo "not armed  $name$(task_summary "$name")"
        fi
        case "$name" in
            "$TASK_LUNA"|"$TASK_HIMMEL") status_log "$log" partial ;;
            *) status_log "$log" ;;
        esac
    done
    entry=$(printf '%s\n' "$CRON_TAB" | grep -E "^[[:space:]]*[^#[:space:]].*# ${TASK_POST_MERGE}\$" | head -1 || true)
    if [ -n "$entry" ]; then
        sched=$(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}')
        echo "ARMED      $TASK_POST_MERGE (cron: $sched) -> post-merge-refresh tick (mode: $(post_merge_armed_mode "$CRON_RUNNER_POST_MERGE" 2>/dev/null || echo unknown))"
    else
        echo "not armed  $TASK_POST_MERGE -> post-merge-refresh tick"
    fi
    status_log "$BAT_DIR/post-merge-refresh.log"
    status_freshness
}

cmd_converge() {
    cron_read
    local pair name runner rc last failed=0
    for pair in "$TASK_AST_LUNA|$CRON_RUNNER_AST_LUNA" "$TASK_AST_HIMMEL|$CRON_RUNNER_AST_HIMMEL" \
        "$TASK_PUBLISH_HIMMEL|$CRON_RUNNER_PUBLISH_HIMMEL"; do
        name="${pair%%|*}"
        runner="${pair#*|}"
        grep -qE "^[[:space:]]*[^#[:space:]].*# ${name}\$" <<< "$CRON_TAB" || continue
        if [ ! -x "$runner" ]; then
            echo "ERR graphmap-cadence: $name is armed but its runner is missing: $runner (re-arm with: graphmap-cadence.sh arm --force)" >&2
            failed=1
        elif grep -q 'HIMMEL_API_LANE=on' "$runner"; then
            echo "graphmap-cadence: converge skips $name (billed API lane); the scheduler runs it"
        elif [ "$DRY_RUN" -eq 1 ]; then
            echo "DRY graphmap-cadence: would run $runner"
        else
            echo "graphmap-cadence: converge runs $name"
            rc=0
            "$runner" || rc=$?
            last=$(tail -n 1 "${runner%.sh}.log" 2>/dev/null || true)
            case "$last" in '[exit rc=0]') ;; '[exit rc='*) rc=1 ;; esac
            [ "$rc" -eq 0 ] || { echo "ERR graphmap-cadence: $name failed; see its run log in $BAT_DIR" >&2; failed=1; }
        fi
    done
    [ "$failed" -eq 0 ] || exit 5
}

post_merge_armed_mode() {
    local lines
    lines=$(grep -E '^# himmel-post-merge-mode:' "$1" 2>/dev/null || true)
    case "$lines" in
        "# himmel-post-merge-mode: graph") printf 'graph' ;;
        "# himmel-post-merge-mode: search") printf 'search' ;;
        "# himmel-post-merge-mode: both")  printf 'both' ;;
        *) return 1 ;;
    esac
}

post_merge_path_dirs() {
    local tool bin dir dirs=""
    for tool in graphify bun qmd node; do
        bin=$(command -v "$tool" 2>/dev/null) || continue
        case "$bin" in /*) : ;; *) continue ;; esac
        [ -f "$bin" ] && [ -x "$bin" ] || continue
        dir=$(dirname "$bin")
        case ":$dirs:" in *":$dir:"*) : ;; *) dirs="${dirs:+$dirs:}$dir" ;; esac
    done
    printf '%s' "$dirs"
}

# shellcheck disable=SC2016  # single-quoted $log/$_rc/$(date) are emitted literally for the runner's own /bin/sh
emit_post_merge_runner() {
    local mode="$1" dirs="$2" bash_bin="$3" q_log
    q_log=$(printf '%q' "$BAT_DIR/post-merge-refresh.log")
    printf '#!/bin/sh\n'
    printf '# %s runner — generated by graphmap-cadence.sh post-merge\n' "$TASK_POST_MERGE"
    printf '# himmel-post-merge-mode: %s\n' "$mode"
    printf 'export PATH=%s:$PATH\n' "$(printf '%q' "$dirs")"
    printf 'export PMR_LOG=%s\n' "$q_log"
    printf 'export PMR_ARMED_PID=$$\n'
    printf 'log=%s\n' "$q_log"
    printf 'if [ -f "$log" ] && [ "$(wc -c < "$log" | tr -d " ")" -gt %s ]; then\n' "$POST_MERGE_LOG_MAX_BYTES"
    printf '    mv -f "$log" "$log.prev"\n'
    printf 'fi\n'
    printf '{\n'
    printf '    echo "[fired $(date "+%%Y-%%m-%%d %%H:%%M:%%S")]"\n'
    printf '    cd %s || exit 1\n' "$(printf '%q' "$BAT_DIR")"
    printf '    _rc=0; %s %s --halves %s || _rc=$?\n' "$(printf '%q' "$bash_bin")" "$(printf '%q' "$POST_MERGE_SCRIPT")" "$mode"
    printf '    echo "[exit rc=$_rc]"\n'
    printf '    if [ "$_rc" -ne 0 ]; then\n'
    printf '        %s fail post-merge-tick "rc-$_rc" "$log" "the post-merge refresh tick exited $_rc" "read $log" || true\n' "$(printf '%q' "$HIMMEL_ROOT/scripts/luna/cadence-alert.sh")"
    printf '    fi\n'
    printf '} >> "$log" 2>&1\n'
}

post_merge_unregister() {
    observability_unregister_cadence post-merge-graph "$TASK_POST_MERGE"
    observability_unregister_cadence post-merge-keyword ""
}

note_no_graph_refresh() {
    grep -qE "^[[:space:]]*[^#[:space:]].*# ${TASK_AST_HIMMEL}\$" <<< "$CRON_TAB" && [ -x "$CRON_RUNNER_AST_HIMMEL" ] \
        || echo "graphmap-cadence: nothing now refreshes the himmel code graph; for the hourly run: graphmap-cadence.sh arm --ast-only --force"
}

cmd_post_merge() {
    cron_read
    local newtab entry q_runner bash_bin dirs tmp graphify_bin
    if [ "$PM_MODE" = off ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "DRY graphmap-cadence: would remove the $TASK_POST_MERGE row, runner and registrations"
            echo "DRY graphmap-cadence: no changes made"
            return 0
        fi
        if grep -qE "# ${TASK_POST_MERGE}\$" <<< "$CRON_TAB"; then
            newtab=$(mktemp -t graphmap-cadence.cron.XXXXXX) || exit 1
            printf '%s\n' "$CRON_TAB" | grep -vE "# ${TASK_POST_MERGE}\$" > "$newtab" || true
            cron_install "$newtab" || exit 4
        fi
        rm -f "$CRON_RUNNER_POST_MERGE"
        post_merge_unregister
        echo "graphmap-cadence: post-merge tick off"
        note_no_graph_refresh
        return 0
    fi

    if [ "$PM_MODE" != search ] && { ! graphify_bin=$(command -v graphify 2>/dev/null) || [ "${graphify_bin#/}" = "$graphify_bin" ] \
            || [ ! -f "$graphify_bin" ] || [ ! -x "$graphify_bin" ]; }; then
        echo "ERR graphmap-cadence: 'graphify' is not an absolute executable on PATH at arm time, but the post-merge tick runs it at fire time under the scheduler's minimal PATH. Install it on PATH and re-arm." >&2
        exit 2
    fi
    if [ ! -f "$POST_MERGE_SCRIPT" ]; then
        echo "ERR graphmap-cadence: post-merge-refresh.sh not found at $POST_MERGE_SCRIPT" >&2
        exit 2
    fi
    if ! bash_bin=$(command -v bash 2>/dev/null); then
        echo "ERR graphmap-cadence: 'bash' not on PATH at arm time" >&2
        exit 2
    fi
    dirs=$(post_merge_path_dirs)
    q_runner=$(cron_escape "$CRON_RUNNER_POST_MERGE")
    entry="* * * * * $q_runner # $TASK_POST_MERGE"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY graphmap-cadence: would write $CRON_RUNNER_POST_MERGE:"
        emit_post_merge_runner "$PM_MODE" "$dirs" "$bash_bin" | sed 's/^/    /'
        echo "DRY graphmap-cadence: would set the crontab entry (every other row untouched):"
        echo "    $entry"
        echo "graphmap-cadence: dry-run complete (no changes made)"
        return 0
    fi
    mkdir -p "$BAT_DIR"
    tmp="$CRON_RUNNER_POST_MERGE.tmp.$$"
    emit_post_merge_runner "$PM_MODE" "$dirs" "$bash_bin" > "$tmp"
    chmod +x "$tmp"
    newtab=$(mktemp -t graphmap-cadence.cron.XXXXXX) || exit 1
    {
        if [ -n "$CRON_TAB" ]; then
            printf '%s\n' "$CRON_TAB" | grep -vE "# ${TASK_POST_MERGE}\$" || true
        fi
        printf '%s\n' "$entry"
    } > "$newtab"
    if ! cron_install "$newtab"; then
        rm -f "$tmp"
        echo "    existing runner file left untouched" >&2
        exit 4
    fi
    mv -f "$tmp" "$CRON_RUNNER_POST_MERGE"  # prim-ok: publish the pre-chmod-ed runner after cron succeeds, as the sibling runners do
    if [ "$PM_MODE" = search ]; then
        observability_unregister_cadence post-merge-graph ""
    else
        observability_register_cadence post-merge-graph "$POST_MERGE_CADENCE_SECS" "$TASK_POST_MERGE" "$POST_MERGE_STALL_SECS"
    fi
    if [ "$PM_MODE" != graph ]; then
        observability_register_cadence post-merge-keyword "$POST_MERGE_CADENCE_SECS" "$TASK_POST_MERGE" "$POST_MERGE_STALL_SECS"
    else
        observability_unregister_cadence post-merge-keyword ""
    fi
    cadence_prov_record "$TASK_POST_MERGE"
    echo "graphmap-cadence: post-merge tick armed ($PM_MODE): every minute -> $CRON_RUNNER_POST_MERGE"
    [ "$PM_MODE" != search ] || note_no_graph_refresh
}

disarm_remove_runners() {
    rm -f "$CRON_RUNNER_LUNA" "$CRON_RUNNER_AST_LUNA" "$CRON_RUNNER_SEMANTIC_LUNA"
    [ "$LUNA_ONLY" -eq 1 ] || rm -f "$CRON_RUNNER_HIMMEL" "$CRON_RUNNER_AST_HIMMEL" "$CRON_RUNNER_PUBLISH_HIMMEL" "$CRON_RUNNER_POST_MERGE"
}

disarm_unregister() {
    observability_unregister_cadence graphmap-luna "$TASK_LUNA"
    observability_unregister_cadence graphmap-ast-luna "$TASK_AST_LUNA"
    observability_unregister_cadence graphmap-semantic-luna "$TASK_SEMANTIC_LUNA"
    [ "$LUNA_ONLY" -eq 0 ] || return 0
    observability_unregister_cadence graphmap-himmel "$TASK_HIMMEL"
    observability_unregister_cadence graphmap-ast-himmel "$TASK_AST_HIMMEL"
    observability_unregister_cadence "$PUBLISH_FLOW_NAME" "$TASK_PUBLISH_HIMMEL"
    post_merge_unregister
}

cmd_disarm() {
    cron_read
    local existing scope_re="(${TASK_MATCH_RE}|${TASK_POST_MERGE})"
    [ "$LUNA_ONLY" -eq 0 ] || scope_re="$TASK_LUNA_MATCH_RE"
    existing=$(printf '%s\n' "$CRON_TAB" | grep -E "# ${scope_re}\$" || true)
    if [ -z "$existing" ]; then
        if [ "$LUNA_ONLY" -eq 1 ]; then
            if [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY graphmap-cadence: no Luna crontab entry armed; would remove any Luna runners and unregister the Luna names from the registry"
                echo "DRY graphmap-cadence: no changes made"
            else
                disarm_remove_runners
                disarm_unregister
                echo "graphmap-cadence: no Luna crontab entry armed; removed any Luna runners and unregistered the Luna names (himmel rows untouched)"
            fi
            return 0
        fi
        if [ "$DRY_RUN" -eq 0 ]; then
            disarm_remove_runners
        fi
        echo "graphmap-cadence: nothing armed — disarm is a no-op"
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        local line
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            echo "DRY graphmap-cadence: would remove crontab entry: $line"
        done <<< "$existing"
        echo "DRY graphmap-cadence: no changes made"
        return 0
    fi
    local newtab
    newtab=$(mktemp -t graphmap-cadence.cron.XXXXXX)
    printf '%s\n' "$CRON_TAB" | grep -vE "# ${scope_re}\$" > "$newtab" || true
    cron_install "$newtab" || exit 4
    disarm_remove_runners
    disarm_unregister
    if [ "$LUNA_ONLY" -eq 1 ]; then
        echo "graphmap-cadence: Luna cadence disarmed (himmel rows untouched)"
    else
        echo "graphmap-cadence: cadence disarmed"
    fi
}

cmd_arm() {
    validate_arm_inputs

    local bash_bin node_dir node_bin
    if ! bash_bin=$(command -v bash 2>/dev/null); then
        echo "ERR graphmap-cadence: 'bash' not on PATH at arm time" >&2
        exit 2
    fi
    node_dir=""
    if node_bin=$(command -v node 2>/dev/null); then
        node_dir=$(dirname "$node_bin")
    fi

    cron_read
    local existing
    existing=$(cron_existing)
    if [ "$AST_ONLY" -eq 1 ]; then
        local ast_scope_re="${TASK_AST_HIMMEL}"
        [ "$LUNA_ONLY" -ne 1 ] || ast_scope_re="${TASK_AST_LUNA}"
        [ "$WITH_PUBLISH" -ne 1 ] || ast_scope_re="${ast_scope_re}|${TASK_PUBLISH_HIMMEL}"
        [ "$WITH_LUNA_SEMANTIC" -ne 1 ] || ast_scope_re="${ast_scope_re}|${TASK_SEMANTIC_LUNA}"
        existing=$(printf '%s\n' "$existing" | grep -E "# (${ast_scope_re})\$" || true)
    fi
    if [ "$LUNA_ONLY" -eq 1 ]; then
        existing=$(printf '%s\n' "$existing" | grep -E "# ${TASK_LUNA_MATCH_RE}\$" || true)
    else
        existing=$(printf '%s\n' "$existing" | grep -vE "# ${TASK_LUNA_MATCH_RE}\$" || true)
    fi
    if [ -n "$existing" ] && [ "$REWRITE_ARMED" -ne 1 ]; then
        if [ "$FORCE" -eq 1 ]; then
            echo "graphmap-cadence: --force set; replacing existing cadence entries:" >&2
            local line
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                if [ "$DRY_RUN" -eq 0 ]; then
                    echo "  $line" >&2
                else
                    echo "DRY graphmap-cadence: would remove crontab entry: $line"
                fi
            done <<< "$existing"
        else
            {
                echo "ERR graphmap-cadence: HIMMEL-GraphMap-* crontab entries already armed:"
                printf '%s\n' "$existing" | sed 's/^/    /'
                echo ""
                echo "Dedup safeguard — re-run with --force to replace, or inspect with:"
                echo "    bash scripts/luna/graphmap-cadence.sh status"
            } >&2
            exit 3
        fi
    fi

    if [ "$REWRITE_ARMED" -eq 1 ] || [ "$FORCE" -eq 1 ]; then keep_lane_runners_while_unreadable; fi

    local q_bash q_script q_ast_script q_publish_script q_node_dir q_graphify_dir q_claude_dir q_vault q_himmel q_maps q_luna_title q_himmel_title q_log_luna q_log_himmel q_log_ast_luna q_log_ast_himmel q_log_publish_himmel q_semantic_script q_log_semantic_luna
    q_bash=$(printf '%q' "$bash_bin")
    q_script=$(printf '%q' "$REFRESH_SCRIPT")
    q_ast_script=$(printf '%q' "$AST_UPDATE_SCRIPT")
    q_publish_script=$(printf '%q' "$PUBLISH_CADENCE_SCRIPT")
    q_semantic_script=$(printf '%q' "$SEMANTIC_UPDATE_SCRIPT")
    q_node_dir=$([ -n "$node_dir" ] && printf '%q' "$node_dir" || printf '')
    q_graphify_dir=$(printf '%q' "$GRAPHIFY_DIR")
    q_claude_dir=$([ -n "$CLAUDE_DIR" ] && printf '%q' "$CLAUDE_DIR" || printf '')
    q_vault=$(printf '%q' "$VAULT")
    q_himmel=$(printf '%q' "$HIMMEL_ROOT")
    q_maps=$(printf '%q' "$VAULT/60-Maps")
    q_luna_title=$(printf '%q' "$LUNA_TITLE")
    q_himmel_title=$(printf '%q' "$HIMMEL_TITLE")
    q_log_luna=$(printf '%q' "$BAT_DIR/graphmap-luna.log")
    q_log_himmel=$(printf '%q' "$BAT_DIR/graphmap-himmel.log")
    q_log_ast_luna=$(printf '%q' "$BAT_DIR/graphmap-ast-luna.log")
    q_log_ast_himmel=$(printf '%q' "$BAT_DIR/graphmap-ast-himmel.log")
    q_log_publish_himmel=$(printf '%q' "$BAT_DIR/graphmap-publish-himmel.log")
    q_log_semantic_luna=$(printf '%q' "$BAT_DIR/graphmap-semantic-luna.log")

    local luna_out_root q_out_root_luna q_out_dir_ast_luna
    luna_out_root="$(graphify_out_root_for luna)"
    q_out_root_luna=""
    q_out_dir_ast_luna=""
    if [ -n "$luna_out_root" ]; then
        q_out_root_luna=$(printf '%q' "$luna_out_root")
        q_out_dir_ast_luna=$(printf '%q' "$luna_out_root/graphify-out")
    fi

    local payload_luna payload_himmel payload_ast_luna payload_ast_himmel payload_publish_himmel payload_semantic_luna
    payload_luna=$(cron_payload "$q_bash" "$q_script" luna "$q_vault" "$q_maps" "$q_luna_title" "$LUNA_SLUG" "$LUNA_TAG" "$q_out_root_luna")
    payload_himmel=$(cron_payload "$q_bash" "$q_script" himmel "$q_himmel" "$q_maps" "$q_himmel_title" "$HIMMEL_SLUG" "$HIMMEL_TAG")
    payload_ast_luna=$(ast_cron_payload "$q_bash" "$q_ast_script" "$q_vault" "$q_out_dir_ast_luna")
    payload_ast_himmel=$(ast_cron_payload "$q_bash" "$q_ast_script" "$q_himmel")
    payload_publish_himmel=$(publish_cron_payload "$q_bash" "$q_publish_script" "$q_himmel")
    if [ "$REWRITE_ARMED" -eq 1 ] && [ -f "$CRON_RUNNER_SEMANTIC_LUNA" ]; then
        API_ACCOUNT=$(armed_luna_semantic_account "$CRON_RUNNER_SEMANTIC_LUNA")
        if ! llm_backend_api_account_ok "$API_ACCOUNT"; then
            if semantic_api_opted_in; then
                echo "ERR graphmap-cadence: $CRON_RUNNER_SEMANTIC_LUNA was armed with account '${API_ACCOUNT:-none}', not $LLM_API_ACCOUNTS_TEXT: re-arm it with bash scripts/luna/graphmap-cadence.sh arm --luna-only --ast-only --with-luna-semantic --api-account A --force (any other account letter also works); nothing was rewritten" >&2
                exit 2
            fi
            API_ACCOUNT=""
        fi
    fi
    payload_semantic_luna=$(luna_semantic_cron_payload "$q_bash" "$q_semantic_script" "$q_vault" "$q_out_dir_ast_luna" "$API_ACCOUNT")
    if { [ "$PUBLISH_SEMANTIC" -eq 1 ] || [ "$WITH_LUNA_SEMANTIC" -eq 1 ] \
            || { [ "$REWRITE_ARMED" -ne 1 ] && [ "$AST_ONLY" -eq 0 ] && [ "$LUNA_ONLY" -eq 0 ]; }; } && ! semantic_api_opted_in; then
        note_semantic_api_off
    fi

    if [ "$REWRITE_ARMED" -eq 1 ]; then
        local rw_name rw_runner rw_tmp rw_n=0 rw_noted=0 pm_mode="" pm_dirs=""
        if [ -f "$CRON_RUNNER_POST_MERGE" ]; then
            if ! pm_mode=$(post_merge_armed_mode "$CRON_RUNNER_POST_MERGE"); then
                echo "ERR graphmap-cadence: $CRON_RUNNER_POST_MERGE has no single '# himmel-post-merge-mode: graph', 'search' or 'both' line: re-arm it with bash scripts/luna/graphmap-cadence.sh post-merge graph (or search, or both); nothing was rewritten" >&2
                exit 2
            fi
            pm_dirs=$(post_merge_path_dirs)
        fi
        for rw_name in luna himmel ast-luna ast-himmel publish-himmel semantic-luna post-merge; do
            case "$rw_name" in
                luna)           rw_runner="$CRON_RUNNER_LUNA" ;;
                himmel)         rw_runner="$CRON_RUNNER_HIMMEL" ;;
                ast-luna)       rw_runner="$CRON_RUNNER_AST_LUNA" ;;
                ast-himmel)     rw_runner="$CRON_RUNNER_AST_HIMMEL" ;;
                publish-himmel) rw_runner="$CRON_RUNNER_PUBLISH_HIMMEL" ;;
                semantic-luna)  rw_runner="$CRON_RUNNER_SEMANTIC_LUNA" ;;
                post-merge)     rw_runner="$CRON_RUNNER_POST_MERGE" ;;
            esac
            if [ ! -f "$rw_runner" ]; then
                echo "graphmap-cadence: $rw_runner not armed; left absent"
                continue
            fi
            if lane_runner_kept "$rw_runner"; then
                echo "graphmap-cadence: $rw_runner kept as it is (graph config unreadable)"
                continue
            fi
            if [ "$DRY_RUN" -eq 1 ]; then
                echo "DRY graphmap-cadence: would rewrite $rw_runner"
                continue
            fi
            rw_tmp="$rw_runner.tmp.$$"
            if [ "$rw_name" = publish-himmel ] && grep -qF -e 'GRAPH_CADENCE_SEMANTIC_BACKEND' -e "[$SEMANTIC_API_SKIP_PREFIX" "$rw_runner"; then
                PUBLISH_SEMANTIC=1
                payload_publish_himmel=$(publish_cron_payload "$q_bash" "$q_publish_script" "$q_himmel")
            fi
            if [ "$rw_noted" -eq 0 ] && { [ "$rw_name" = semantic-luna ] || [ "$rw_name" = himmel ] || { [ "$rw_name" = publish-himmel ] && [ "$PUBLISH_SEMANTIC" -eq 1 ]; }; } && ! semantic_api_opted_in; then
                note_semantic_api_off
                rw_noted=1
            fi
            if ! {
            case "$rw_name" in
                luna)           emit_runner "$TASK_LUNA" "$payload_luna" "$q_log_luna" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-luna "3 4" > "$rw_tmp" ;;
                himmel)         emit_runner "$TASK_HIMMEL" "$payload_himmel" "$q_log_himmel" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-himmel "3 4" > "$rw_tmp" ;;
                ast-luna)       emit_runner "$TASK_AST_LUNA" "$payload_ast_luna" "$q_log_ast_luna" "$q_himmel" "" "$q_graphify_dir" 1 "" graphmap-ast-luna 4 > "$rw_tmp" ;;
                ast-himmel)     emit_runner "$TASK_AST_HIMMEL" "$payload_ast_himmel" "$q_log_ast_himmel" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-ast-himmel 4 > "$rw_tmp" ;;
                publish-himmel) emit_runner "$TASK_PUBLISH_HIMMEL" "$payload_publish_himmel" "$q_log_publish_himmel" "$q_himmel" "" "$q_graphify_dir" > "$rw_tmp" ;;
                semantic-luna)  emit_runner "$TASK_SEMANTIC_LUNA" "$payload_semantic_luna" "$q_log_semantic_luna" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-semantic-luna "3 4" > "$rw_tmp" ;;
                post-merge)     emit_post_merge_runner "$pm_mode" "$pm_dirs" "$bash_bin" > "$rw_tmp" ;;
            esac
            } || ! chmod +x "$rw_tmp" || ! mv -f "$rw_tmp" "$rw_runner"; then  # prim-ok: same temp-then-mv promote as the normal arm path above
                rm -f "$rw_tmp"
                echo "ERR graphmap-cadence: could not rewrite $rw_runner; the existing runner is left as it was" >&2
                exit 4
            fi
            echo "graphmap-cadence: rewrote $rw_runner"
            rw_n=$((rw_n + 1))
        done
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "graphmap-cadence: dry-run complete (no changes made)"
        else
            echo "graphmap-cadence: --rewrite-armed rewrote $rw_n runner(s); crontab untouched"
        fi
        return 0
    fi

    local luna_hh luna_mm himmel_hh himmel_mm
    luna_hh="${LUNA_TIME%:*}"; luna_mm="${LUNA_TIME#*:}"
    himmel_hh="${HIMMEL_TIME%:*}"; himmel_mm="${HIMMEL_TIME#*:}"
    local ast_luna_hh ast_luna_mm ast_himmel_mm
    ast_luna_hh="${AST_LUNA_TIME%:*}"; ast_luna_mm="${AST_LUNA_TIME#*:}"
    ast_himmel_mm="${AST_HIMMEL_TIME#*:}"
    local publish_himmel_mm
    publish_himmel_mm="${GRAPH_PUBLISH_TIME#*:}"
    local q_runner_luna q_runner_himmel q_runner_ast_luna q_runner_ast_himmel q_runner_publish_himmel q_runner_semantic_luna
    q_runner_luna=$(cron_escape "$CRON_RUNNER_LUNA")
    q_runner_himmel=$(cron_escape "$CRON_RUNNER_HIMMEL")
    q_runner_ast_luna=$(cron_escape "$CRON_RUNNER_AST_LUNA")
    q_runner_ast_himmel=$(cron_escape "$CRON_RUNNER_AST_HIMMEL")
    q_runner_publish_himmel=$(cron_escape "$CRON_RUNNER_PUBLISH_HIMMEL")
    q_runner_semantic_luna=$(cron_escape "$CRON_RUNNER_SEMANTIC_LUNA")
    local entry_luna entry_himmel entry_ast_luna entry_ast_himmel entry_publish_himmel entry_semantic_luna
    entry_luna="$luna_mm $luna_hh * * $WEEKLY_DAY_CRON $q_runner_luna # $TASK_LUNA"
    entry_himmel="$himmel_mm $himmel_hh * * * $q_runner_himmel # $TASK_HIMMEL"
    entry_ast_luna="$ast_luna_mm $ast_luna_hh * * * $q_runner_ast_luna # $TASK_AST_LUNA"
    entry_ast_himmel="$ast_himmel_mm * * * * $q_runner_ast_himmel # $TASK_AST_HIMMEL"
    entry_publish_himmel="$publish_himmel_mm */$PUBLISH_EVERY_HOURS * * * $q_runner_publish_himmel # $TASK_PUBLISH_HIMMEL"
    entry_semantic_luna="$LUNA_SEMANTIC_MINUTE */$LUNA_SEMANTIC_EVERY_HOURS * * * $q_runner_semantic_luna # $TASK_SEMANTIC_LUNA"

    local hourly_covered=0
    if [ "$LUNA_ONLY" -ne 1 ] && grep -qE "^[[:space:]]*[^#[:space:]].*# ${TASK_POST_MERGE}\$" <<< "$CRON_TAB" && [ -x "$CRON_RUNNER_POST_MERGE" ] \
            && [ "$(post_merge_armed_mode "$CRON_RUNNER_POST_MERGE")" != search ]; then
        hourly_covered=1
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        if [ "$AST_ONLY" -eq 1 ]; then
            echo "DRY graphmap-cadence: --ast-only set; the semantic pair ($TASK_LUNA / $TASK_HIMMEL) is skipped entirely"
        else
            if [ "$LUNA_ONLY" -eq 1 ]; then
                echo "DRY graphmap-cadence: would write $CRON_RUNNER_LUNA:"
                emit_runner "$TASK_LUNA" "$payload_luna" "$q_log_luna" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-luna "3 4" | sed 's/^/    /'
            else
                echo "DRY graphmap-cadence: would write $CRON_RUNNER_HIMMEL:"
                emit_runner "$TASK_HIMMEL" "$payload_himmel" "$q_log_himmel" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-himmel "3 4" | sed 's/^/    /'
            fi
        fi
        if [ "$LUNA_ONLY" -eq 1 ]; then
            echo "DRY graphmap-cadence: would write $CRON_RUNNER_AST_LUNA:"
            emit_runner "$TASK_AST_LUNA" "$payload_ast_luna" "$q_log_ast_luna" "$q_himmel" "" "$q_graphify_dir" 1 "" graphmap-ast-luna 4 | sed 's/^/    /'
        elif [ "$hourly_covered" -eq 1 ]; then
            echo "DRY graphmap-cadence: $TASK_POST_MERGE is armed; $TASK_AST_HIMMEL is skipped (and removed if armed)"
        else
            echo "DRY graphmap-cadence: would write $CRON_RUNNER_AST_HIMMEL:"
            emit_runner "$TASK_AST_HIMMEL" "$payload_ast_himmel" "$q_log_ast_himmel" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-ast-himmel 4 | sed 's/^/    /'
        fi
        if [ "$WITH_PUBLISH" -eq 1 ]; then
            echo "DRY graphmap-cadence: would write $CRON_RUNNER_PUBLISH_HIMMEL:"
            emit_runner "$TASK_PUBLISH_HIMMEL" "$payload_publish_himmel" "$q_log_publish_himmel" "$q_himmel" "" "$q_graphify_dir" | sed 's/^/    /'
        else
            echo "DRY graphmap-cadence: --with-publish not set; $TASK_PUBLISH_HIMMEL is skipped entirely"
        fi
        if [ "$WITH_LUNA_SEMANTIC" -eq 1 ]; then
            echo "DRY graphmap-cadence: would write $CRON_RUNNER_SEMANTIC_LUNA:"
            emit_runner "$TASK_SEMANTIC_LUNA" "$payload_semantic_luna" "$q_log_semantic_luna" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-semantic-luna "3 4" | sed 's/^/    /'
        elif [ "$LUNA_ONLY" -eq 1 ]; then
            echo "DRY graphmap-cadence: --with-luna-semantic not set; $TASK_SEMANTIC_LUNA is skipped entirely"
        fi
        echo "DRY graphmap-cadence: would add crontab entries:"
        if [ "$AST_ONLY" -eq 0 ]; then
            if [ "$LUNA_ONLY" -eq 1 ]; then echo "    $entry_luna"; else echo "    $entry_himmel"; fi
        fi
        if [ "$LUNA_ONLY" -eq 1 ]; then echo "    $entry_ast_luna"; elif [ "$hourly_covered" -eq 0 ]; then echo "    $entry_ast_himmel"; fi
        if [ "$WITH_PUBLISH" -eq 1 ]; then
            echo "    $entry_publish_himmel"
        fi
        if [ "$WITH_LUNA_SEMANTIC" -eq 1 ]; then
            echo "    $entry_semantic_luna"
        fi
        echo "graphmap-cadence: dry-run complete (no changes made)"
        return 0
    fi

    mkdir -p "$BAT_DIR"
    if [ "$PUBLISH_SEMANTIC" -eq 1 ] && [ "$SEMANTIC_ACTIVE" -ne 1 ]; then
        : > "$BAT_DIR/$SEMANTIC_PAUSE_MARKER"
        echo "graphmap-cadence: semantic armed PAUSED ($BAT_DIR/$SEMANTIC_PAUSE_MARKER); rm it to resume"
    fi
    if [ "$WITH_LUNA_SEMANTIC" -eq 1 ] && [ "$SEMANTIC_ACTIVE" -ne 1 ]; then
        : > "$BAT_DIR/$LUNA_SEMANTIC_PAUSE_MARKER"
        echo "graphmap-cadence: luna semantic armed PAUSED ($BAT_DIR/$LUNA_SEMANTIC_PAUSE_MARKER); rm it to resume"
    fi
    local tmp_ast_luna="" tmp_ast_himmel=""
    local tmp_publish_himmel="" tmp_semantic_luna=""
    local own_match_re new_entries
    if [ "$LUNA_ONLY" -eq 1 ]; then
        tmp_ast_luna="$CRON_RUNNER_AST_LUNA.tmp.$$"
        emit_runner "$TASK_AST_LUNA" "$payload_ast_luna" "$q_log_ast_luna" "$q_himmel" "" "$q_graphify_dir" 1 "" graphmap-ast-luna 4 > "$tmp_ast_luna"
        chmod +x "$tmp_ast_luna"
        own_match_re="(${TASK_AST_LUNA})"
        new_entries="$entry_ast_luna"
    elif [ "$hourly_covered" -eq 1 ]; then
        own_match_re="(${TASK_AST_HIMMEL})"
        new_entries=""
    else
        tmp_ast_himmel="$CRON_RUNNER_AST_HIMMEL.tmp.$$"
        emit_runner "$TASK_AST_HIMMEL" "$payload_ast_himmel" "$q_log_ast_himmel" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-ast-himmel 4 > "$tmp_ast_himmel"
        chmod +x "$tmp_ast_himmel"
        own_match_re="(${TASK_AST_HIMMEL})"
        new_entries="$entry_ast_himmel"
    fi
    if [ "$WITH_PUBLISH" -eq 1 ]; then
        tmp_publish_himmel="$CRON_RUNNER_PUBLISH_HIMMEL.tmp.$$"
        emit_runner "$TASK_PUBLISH_HIMMEL" "$payload_publish_himmel" "$q_log_publish_himmel" "$q_himmel" "" "$q_graphify_dir" > "$tmp_publish_himmel"
        chmod +x "$tmp_publish_himmel"
        own_match_re="(${own_match_re}|${TASK_PUBLISH_HIMMEL})"
        new_entries="$new_entries"$'\n'"$entry_publish_himmel"
    fi
    if [ "$WITH_LUNA_SEMANTIC" -eq 1 ]; then
        tmp_semantic_luna="$CRON_RUNNER_SEMANTIC_LUNA.tmp.$$"
        emit_runner "$TASK_SEMANTIC_LUNA" "$payload_semantic_luna" "$q_log_semantic_luna" "$q_himmel" "" "$q_graphify_dir" 0 "" graphmap-semantic-luna "3 4" > "$tmp_semantic_luna"
        chmod +x "$tmp_semantic_luna"
        own_match_re="(${own_match_re}|${TASK_SEMANTIC_LUNA})"
        new_entries="$new_entries"$'\n'"$entry_semantic_luna"
    fi
    local tmp_luna="" tmp_himmel=""
    if [ "$AST_ONLY" -eq 0 ]; then
        if [ "$LUNA_ONLY" -eq 1 ]; then
            tmp_luna="$CRON_RUNNER_LUNA.tmp.$$"
            emit_runner "$TASK_LUNA" "$payload_luna" "$q_log_luna" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-luna "3 4" > "$tmp_luna"
            chmod +x "$tmp_luna"
            own_match_re="(${own_match_re}|${TASK_LUNA})"
            new_entries="$entry_luna"$'\n'"$new_entries"
        else
            tmp_himmel="$CRON_RUNNER_HIMMEL.tmp.$$"
            emit_runner "$TASK_HIMMEL" "$payload_himmel" "$q_log_himmel" "$q_himmel" "$q_node_dir" "$q_graphify_dir" 0 "$q_claude_dir" graphmap-himmel "3 4" > "$tmp_himmel"
            chmod +x "$tmp_himmel"
            own_match_re="(${own_match_re}|${TASK_HIMMEL})"
            new_entries="$entry_himmel"$'\n'"$new_entries"
        fi
    fi

    if [ -n "$tmp_luna" ] && lane_runner_kept "$CRON_RUNNER_LUNA"; then rm -f "$tmp_luna"; tmp_luna=""; fi
    if [ -n "$tmp_himmel" ] && lane_runner_kept "$CRON_RUNNER_HIMMEL"; then rm -f "$tmp_himmel"; tmp_himmel=""; fi
    if [ -n "$tmp_ast_luna" ] && lane_runner_kept "$CRON_RUNNER_AST_LUNA"; then rm -f "$tmp_ast_luna"; tmp_ast_luna=""; fi
    if [ -n "$tmp_ast_himmel" ] && lane_runner_kept "$CRON_RUNNER_AST_HIMMEL"; then rm -f "$tmp_ast_himmel"; tmp_ast_himmel=""; fi
    if [ -n "$tmp_publish_himmel" ] && lane_runner_kept "$CRON_RUNNER_PUBLISH_HIMMEL"; then rm -f "$tmp_publish_himmel"; tmp_publish_himmel=""; fi
    if [ -n "$tmp_semantic_luna" ] && lane_runner_kept "$CRON_RUNNER_SEMANTIC_LUNA"; then rm -f "$tmp_semantic_luna"; tmp_semantic_luna=""; fi

    local newtab
    newtab=$(mktemp -t graphmap-cadence.cron.XXXXXX)
    {
        if [ -n "$CRON_TAB" ]; then
            printf '%s\n' "$CRON_TAB" | grep -vE "# ${own_match_re}\$" || true
        fi
        [ -z "$new_entries" ] || printf '%s\n' "${new_entries#$'\n'}"
    } > "$newtab"
    if ! cron_install "$newtab"; then
        rm -f "$tmp_luna" "$tmp_himmel" "$tmp_ast_luna" "$tmp_ast_himmel" "$tmp_publish_himmel" "$tmp_semantic_luna"
        echo "    existing runner files left untouched" >&2
        exit 4
    fi
    if [ "$SEMANTIC_ACTIVE" -eq 1 ]; then
        [ "$PUBLISH_SEMANTIC" -eq 1 ] && rm -f "$BAT_DIR/$SEMANTIC_PAUSE_MARKER"
        [ "$WITH_LUNA_SEMANTIC" -eq 1 ] && rm -f "$BAT_DIR/$LUNA_SEMANTIC_PAUSE_MARKER"
    fi
    if [ -n "$tmp_luna" ]; then
        mv -f "$tmp_luna" "$CRON_RUNNER_LUNA"  # prim-ok: publish the pre-chmod-ed runner after cron succeeds; atomic_write resets executable permissions.
        observability_register_cadence graphmap-luna 604800 "$TASK_LUNA"
        cadence_prov_record "$TASK_LUNA"
    fi
    if [ -n "$tmp_himmel" ]; then
        mv -f "$tmp_himmel" "$CRON_RUNNER_HIMMEL"  # prim-ok: preserve the staged executable mode at publication.
        observability_register_cadence graphmap-himmel 86400 "$TASK_HIMMEL"
        cadence_prov_record "$TASK_HIMMEL"
    fi
    if [ -n "$tmp_ast_luna" ]; then
        mv -f "$tmp_ast_luna" "$CRON_RUNNER_AST_LUNA"  # prim-ok: preserve the staged executable mode at publication.
        observability_register_cadence graphmap-ast-luna 86400 "$TASK_AST_LUNA"
        cadence_prov_record "$TASK_AST_LUNA"
    fi
    if [ -n "$tmp_ast_himmel" ]; then
        mv -f "$tmp_ast_himmel" "$CRON_RUNNER_AST_HIMMEL"  # prim-ok: preserve the staged executable mode at publication.
        observability_register_cadence graphmap-ast-himmel 3600 "$TASK_AST_HIMMEL"
        cadence_prov_record "$TASK_AST_HIMMEL"
    fi
    if [ "$hourly_covered" -eq 1 ]; then
        rm -f "$CRON_RUNNER_AST_HIMMEL"
        observability_unregister_cadence graphmap-ast-himmel "$TASK_AST_HIMMEL"
    fi
    if [ "$WITH_PUBLISH" -eq 1 ]; then
        if [ -n "$tmp_publish_himmel" ]; then mv -f "$tmp_publish_himmel" "$CRON_RUNNER_PUBLISH_HIMMEL"; fi  # prim-ok: preserve the staged executable mode at publication.
        observability_register_cadence "$PUBLISH_FLOW_NAME" $((PUBLISH_EVERY_HOURS * 3600)) "$TASK_PUBLISH_HIMMEL"
        cadence_prov_record "$TASK_PUBLISH_HIMMEL"
    fi
    if [ "$WITH_LUNA_SEMANTIC" -eq 1 ]; then
        if [ -n "$tmp_semantic_luna" ]; then mv -f "$tmp_semantic_luna" "$CRON_RUNNER_SEMANTIC_LUNA"; fi  # prim-ok: same stage-then-promote as the sibling runners above
        observability_register_cadence graphmap-semantic-luna $((LUNA_SEMANTIC_EVERY_HOURS * 3600)) "$TASK_SEMANTIC_LUNA"
        cadence_prov_record "$TASK_SEMANTIC_LUNA"
    fi

    local semantic_lines arming_note
    if [ "$AST_ONLY" -eq 1 ]; then
        cron_read
        local luna_line himmel_line
        if printf '%s\n' "$CRON_TAB" | grep -q -E "# ${TASK_LUNA}\$"; then
            luna_line="  $TASK_LUNA       already armed (pre-existing, unaffected by this --ast-only run — see \`status\` for its schedule/backend)"
        else
            luna_line="  $TASK_LUNA       NOT armed (--ast-only)"
        fi
        if printf '%s\n' "$CRON_TAB" | grep -q -E "# ${TASK_HIMMEL}\$"; then
            himmel_line="  $TASK_HIMMEL     already armed (pre-existing, unaffected by this --ast-only run — see \`status\` for its schedule/backend)"
        else
            himmel_line="  $TASK_HIMMEL     NOT armed (--ast-only)"
        fi
        semantic_lines="$himmel_line"
        arming_note="  No task ever opens a claude session. --ast-only arms/replaces only the
  free structural row; a pre-existing semantic row (if shown above) is
  left byte-identical. Re-arm without --ast-only to add a missing
  semantic row (--force to replace). Disarm anytime with:"
    else
        if semantic_api_opted_in; then
            semantic_lines="  $TASK_HIMMEL     daily $HIMMEL_TIME   -> refresh-graph-map himmel (semantic, claude-api auto)"
        else
            semantic_lines="  $TASK_HIMMEL     daily $HIMMEL_TIME   -> refresh-graph-map himmel (semantic SKIPPED: API lane not opted in)"
        fi
        arming_note="  No task ever opens a claude session. Arming = semantic graphify (himmel daily)
  extraction on the API lane (off the interactive Anthropic bank)
  + free structural refresh (himmel hourly); disarm anytime:"
    fi
    local publish_lines=""
    if [ "$WITH_PUBLISH" -eq 1 ]; then
        publish_lines="  $TASK_PUBLISH_HIMMEL  every ${PUBLISH_EVERY_HOURS}h at :$publish_himmel_mm   -> graph-cadence publish himmel (free, auto-merge)"
        if [ "$PUBLISH_SEMANTIC" -eq 1 ]; then
            if semantic_api_opted_in; then
                publish_lines="  $TASK_PUBLISH_HIMMEL  every ${PUBLISH_EVERY_HOURS}h at :$publish_himmel_mm   -> graph-cadence publish himmel (+ claude-api semantic, auto-merge)"
            else
                publish_lines="  $TASK_PUBLISH_HIMMEL  every ${PUBLISH_EVERY_HOURS}h at :$publish_himmel_mm   -> graph-cadence publish himmel (semantic SKIPPED: API lane not opted in, auto-merge)"
            fi
        fi
    fi
    if [ "$WITH_LUNA_SEMANTIC" -eq 1 ]; then
        if semantic_api_opted_in; then
            publish_lines="$publish_lines
  $TASK_SEMANTIC_LUNA  every ${LUNA_SEMANTIC_EVERY_HOURS}h at :$LUNA_SEMANTIC_MINUTE   -> semantic-update luna (claude-api, max ${LUNA_SEMANTIC_MAX_FILES} files / ${LUNA_SEMANTIC_RUN_USD} USD per fire)"
        else
            publish_lines="$publish_lines
  $TASK_SEMANTIC_LUNA  every ${LUNA_SEMANTIC_EVERY_HOURS}h at :$LUNA_SEMANTIC_MINUTE   -> semantic SKIPPED: API lane not opted in (no semantic-update call)"
        fi
    fi
    local ast_lines luna_hint="" ast_himmel_line disarm_cmd="disarm"
    ast_himmel_line="  $TASK_AST_HIMMEL  hourly at :$ast_himmel_mm   -> graphify update himmel (structural, free)"
    [ "$hourly_covered" -eq 0 ] || ast_himmel_line="  $TASK_AST_HIMMEL  not armed: $TASK_POST_MERGE refreshes himmel after each merge"
    ast_lines="$ast_himmel_line"
    if [ "$LUNA_ONLY" -eq 0 ]; then
        luna_hint="  The Luna graph tasks are off unless you arm them with --luna-only:
      bash scripts/luna/graphmap-cadence.sh arm --luna-only"
    else
        if [ "$AST_ONLY" -eq 1 ]; then
            semantic_lines="$luna_line"
        else
            semantic_lines="  $TASK_LUNA       weekly (dow $WEEKLY_DAY_CRON) $LUNA_TIME   -> refresh-graph-map luna (semantic, $LUNA_MAP_BACKEND)"
        fi
        ast_lines="  $TASK_AST_LUNA    daily at $AST_LUNA_TIME   -> graphify update luna (structural, free)
  himmel rows: untouched by --luna-only (see \`status\`)"
        arming_note="  --luna-only armed the Luna rows alone; no task ever opens a claude
  session. Disarm the Luna rows alone anytime with:"
        disarm_cmd="disarm --luna-only"
    fi
    cat <<EOF

================================================================
  GRAPHMAP CADENCE ARMED
$semantic_lines
$ast_lines
$publish_lines
  Vault: $VAULT   (maps -> 60-Maps/)
  Himmel: $HIMMEL_ROOT
  Runner .sh: $BAT_DIR

$arming_note
      bash scripts/luna/graphmap-cadence.sh $disarm_cmd
$luna_hint
================================================================
EOF
    macos_fda_warn_if_needed "$VAULT" "$HIMMEL_ROOT"
}

if [ "$SUBCMD" = "arm" ]; then
    # shellcheck source=../lib/runtime-preflight.sh
    # shellcheck disable=SC1091
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-preflight.sh"
    runtime_preflight "graphmap-cadence arm" || exit 1
fi

case "$SUBCMD" in
    arm)        cmd_arm ;;
    status)     cmd_status ;;
    disarm)     cmd_disarm ;;
    converge)   cmd_converge ;;
    post-merge) cmd_post_merge ;;
esac
