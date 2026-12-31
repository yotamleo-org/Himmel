#!/usr/bin/env bash
# pipeline-cadence.sh — arm/status/disarm the recurring clip-pipeline
# cadence.
#
# The luna vault's runbooks table gives only loose guidance
# (/synthesize-clips = "after a clip batch", vault-lint = "after
# big ingests") — but nothing was scheduled; every run was operator-
# remembered. The pipeline is idempotent at every stage by design
# (markers: harvested_at, processed, synthesis dedup window, _done/
# move) — exactly the cron-safe shape. This script registers the four
# recurring jobs with the OS scheduler, following the
# scripts/handover/arm-resume.sh precedent:
#
#   HIMMEL-Pipeline-FetchHealth daily  (default 03:30, after the harvest, no LLM)
#       python fetch-health.py
#   HIMMEL-Pipeline-Harvest     daily   (default 02:00, model: routed)
#       claude --model <routed> "/harvest-clips ... then /triage-clips ... then /ig-media-enrich ..." < /dev/null
#   HIMMEL-Pipeline-Synthesize  daily   (default 03:05, model: routed)
#       claude --model <routed> "/synthesize-clips … then /archive-clips …" < /dev/null
#   HIMMEL-Pipeline-Health      weekly  (default Sunday 04:00, model: routed)
#       claude --model <routed> "vault-lint (obsidian-triage:vault-lint) …" < /dev/null
#
# Three more steps make no model call and run inside those runners, each bounded
# by a per-run limit and each printing exactly one `[nightly-...]` line to the log:
#   [nightly-feeds]    harvest runner, before the worker: feed-clip.mjs --cap N
#   [nightly-promote]  synthesize runner, after the worker: synthesize-stubs.mjs
#                      --apply --limit N (converging clips -> subject pages)
#   [nightly-actions]  synthesize runner, after the promotion: apply-clip-actions.mjs
#                      --apply --limit N (the daily note's fold/archive actions)
# A step that fails prints `failed rc=N: <last line>` and a step whose tool is
# not in the plugin prints `skipped: tool not installed`; neither changes the
# runner's rc or stops the next step. The two writers also run on a night the
# worker is skipped, and hold the vault's git index lock while they write so a
# git-based sync cannot commit a half-applied state (a lock someone else holds
# is waited for up to 120 s, then both steps skip with `vault sync busy`). Their ledgers are the tools' own
# (.synthesize-stubs.ledger.jsonl, .apply-clip-actions.ledger.jsonl): --revert undoes a run.
#
# Defaults:
# harvest+triage+ig-media-enrich daily at 02:00 (cheap, idempotent,
# keeps the Clippings/ inbox flowing and drains pending Instagram media
# across nights); synthesize+archive DAILY at 03:05 (off the vault sweep's */10 minute) — synthesis is now
# cheap enough to run nightly once pinned to a cheap model, so cross-clip
# themes surface without a week's lag (archive only graduates clips
# synthesis has wikilinked, so it follows synth in the SAME session);
# health WEEKLY on Sunday at 04:00 (the finding count barely moves week to
# week; --health-day daily runs it every night); machine assumed awake. Every worker
# launches with an explicit --model from route.mjs (kinds pipeline-harvest,
# pipeline-synthesize and pipeline-health) so the cadence never inherits the operator's saved
# default (the scarcest tier) — the cheap pins are what make the higher
# frequencies affordable. All overridable via flags.
#
# The armed command is interactive-claude shaped — `claude "<prompt>"`
# with stdin redirected from /dev/null (the bounded-run primitive: the session
# runs the full turn, then exits clean). NOT headless (`-p`/`--print`)
# (billing rule: headless invocations bill to a separate
# Agent SDK credit bucket from 2026-06-15; interactive stays on Max
# quota). Each task fires a runner .sh that
# cd's into the luna vault so the obsidian-triage skills operate on the
# right tree.
#
# macOS/Linux use crontab entries,
# following the arm-resume.sh crontab-fallback precedent: each entry
# fires a persistent runner .sh (log
# rotation + fire stamp + cd into the vault + bounded claude run) and
# carries a trailing `# HIMMEL-Pipeline-*` marker so dedup/status/
# disarm can find it (cron hands the whole line to /bin/sh, which reads
# the marker as a shell comment at fire time — same trick as
# arm-resume's crontab entry).
#
# Usage:
#   bash scripts/luna/pipeline-cadence.sh arm [--fetch-health-time HH:MM]
#       [--harvest-time HH:MM] [--ig-limit N] [--synth-time HH:MM]
#       [--health-time HH:MM] [--harvest-model M] [--synth-model M]
#       [--health-model M] [--feed-cap N] [--promote-limit N]
#       [--actions-limit N] [--x-media-limit N] [--vault PATH] [--force] [--dry-run]
#   bash scripts/luna/pipeline-cadence.sh status
#   bash scripts/luna/pipeline-cadence.sh disarm
#
# Test seams (used by test-pipeline-cadence.sh):
#   PIPELINE_CRONTAB   — command invoked instead of `crontab`
#   PIPELINE_BAT_DIR   — where the persistent runners (.sh) live
#   PIPELINE_TRIAGE_TOOLS_DIR — the obsidian-triage tools dir the nightly steps call
#
# Exit codes (mirrors arm-resume.sh):
#   0  done (armed / status printed / disarmed / dry-run)
#   1  usage / input error
#   2  env unusable (no crontab; unsupported platform; query tool errored)
#   3  dedup block — HIMMEL-Pipeline-* task(s) already armed; use --force
#   4  scheduler invocation failed (crontab rewrite)
set -euo pipefail

TASK_PREFIX="HIMMEL-Pipeline-"
TASK_FETCH_HEALTH="${TASK_PREFIX}FetchHealth"
TASK_HARVEST="${TASK_PREFIX}Harvest"
TASK_SYNTH="${TASK_PREFIX}Synthesize"
TASK_HEALTH="${TASK_PREFIX}Health"
CRONTAB_BIN="${PIPELINE_CRONTAB:-crontab}"

# shellcheck source=../lib/resolve-user-home.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/resolve-user-home.sh"

BAT_DIR="${PIPELINE_BAT_DIR:-$(resolve_user_home)/.claude/pipeline-cadence}"

HIMMEL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
AUTO_APPROVE_HOOK="$HIMMEL_ROOT/scripts/hooks/auto-approve-safe-bash.sh"
SETTINGS_FRAGMENT="$BAT_DIR/cadence-settings.json"

BANK_PREFLIGHT="$HIMMEL_ROOT/scripts/lib/usage-preflight.sh"

SYNTH_GATE="$HIMMEL_ROOT/scripts/luna/synth-input-check.sh"

CADENCE_ALERT="$HIMMEL_ROOT/scripts/luna/cadence-alert.sh"

JOB_STATUS="$HIMMEL_ROOT/scripts/lib/job-status.sh"

TRIAGE_TOOLS="${PIPELINE_TRIAGE_TOOLS_DIR:-$HIMMEL_ROOT/marketplace/plugins/obsidian-triage/tools}"

WORKER_SESSION_SKIPPED_MARKER="PIPELINE-WORKER-SKIPPED"
WORKER_SESSION_FAILED_MARKER="PIPELINE-WORKER-FAILED"

CADENCE_PERMISSION_MODE="acceptEdits"

# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/cadence-format.sh"
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/crontab-locked-rmw.sh" || exit 4

# shellcheck source=../lib/flow-run-ledger.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/flow-run-ledger.sh"

# shellcheck source=../lib/macos-fda-warning.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/macos-fda-warning.sh"
FETCH_HEALTH_TIME="03:30"
HARVEST_TIME="02:00"
IG_LIMIT="10"
SYNTH_TIME="03:05"
HEALTH_TIME="04:00"
HEALTH_DAY="SUN"
FEED_CAP="2"
THREAD_LIMIT=40
THREAD_BUDGET_S=300
PROMOTE_LIMIT="5"
ACTIONS_LIMIT="5"
HEALTH_CADENCE_LABEL="weekly  SUN 04:00"
HARVEST_MODEL="@route"
SYNTH_MODEL="@route"
HEALTH_MODEL="@route"
HARVEST_EFFORT=""
SYNTH_EFFORT=""
HEALTH_EFFORT=""

RETRY_MAX_ATTEMPTS=3
RETRY_BACKOFF_1=60
RETRY_BACKOFF_2=180
NIGHTLY_LOCK_TRIES=24
NIGHTLY_LOCK_WAIT=5

VAULT="$(default_vault)"
FORCE=0
DRY_RUN=0

DAILY_CHAIN="/harvest-clips + /triage-clips + /ig-media-enrich + /x-media-enrich"
WORKER_SESSION_DONE_MARKER="PIPELINE-WORKER-DONE"
COMPLETION_INSTRUCTIONS="Run every command in the foreground. Never background a command or wait for a notification. Only if this cadence worker genuinely completed all of its work, print exactly PIPELINE-WORKER-DONE as the final line of your output, on its own line with no prefix, suffix, or punctuation. If it was blocked, parked, or bailed early, do not print the marker."
HARVEST_PROMPT=""
X_MEDIA_LIMIT=40
X_MEDIA_BUDGET_S=1200
X_MEDIA_TOOL_TIMEOUT_MS=1500000
X_MEDIA_DONE_LINE="X-MEDIA-ENRICH done:"
X_MEDIA_ALERT_KEY="pipeline-harvest-x-media"
SYNTH_PROMPT="Run /synthesize-clips to completion, then run /archive-clips. This is the scheduled daily pipeline cadence run - fully autonomous, no user prompts; report results and exit. For this worker, all of its work means both skills ran to completion and wrote their own output. When archive-clips reports clips as (stuck) in the inbox, those are structural backlog that triage owns and re-running cannot clear: report the stuck count and still print the marker. Withhold the marker when a step itself failed or aborted (a non-zero exit, a crash, a refused write) or the worker was blocked, parked, or bailed early; do not withhold it only because stuck clips remain. $COMPLETION_INSTRUCTIONS"
HEALTH_PROMPT="Use the Skill tool to run the obsidian-triage:vault-lint skill (not /obsidian-health) against this vault to completion. This is the scheduled pipeline cadence run - fully autonomous, no user prompts; report results and exit. $COMPLETION_INSTRUCTIONS"

usage() {
    cat <<'EOF'
Usage: pipeline-cadence.sh <arm|status|disarm> [flags]

Arm the OS scheduler with the recurring clip-pipeline cadence:
daily no-LLM source fetch-health probes,
daily /harvest-clips (+ /triage-clips and
/ig-media-enrich chained after in the same session), daily
/synthesize-clips (+ /archive-clips chained after) and weekly
vault-lint (obsidian-triage:vault-lint), run against the
luna vault as interactive bounded claude sessions. Each worker launches
with an explicit cheap --model pin so the cadence never
inherits the operator's saved default.

Subcommands:
  arm      Register all four recurring tasks. Dedup-guarded: refuses
           (rc=3) if any HIMMEL-Pipeline-* task already exists; --force
           replaces.
  status   Show which cadence tasks are armed (+ next run time + the
           pinned model parsed back out of each runner).
  disarm   Remove all tasks (idempotent; rc=0 if nothing was armed).

Flags (arm only, except --dry-run):
  --fetch-health-time <HH:MM> Daily no-LLM fetch-health time (default 03:30)
  --harvest-time <HH:MM> Daily harvest+triage+ig-media-enrich time,
                         24h local (default 02:00)
  --ig-limit <N>         Daily /ig-media-enrich --limit N (default 10;
                         0 = unlimited)
  --synth-time <HH:MM>   Daily synthesize time, 24h local (default 03:05)
  --health-time <HH:MM>  Health fire time, 24h local (default 04:00)
  --health-day <DOW>     Health day: MON..SUN, or DAILY (default SUN —
                         demoted from daily by the 2026-08-23 cadence
                         audit; the finding count barely moves week to
                         week and nobody reads a nightly report)
  --harvest-model <m>    claude --model for the harvest worker (default: route.mjs, kind pipeline-harvest)
  --synth-model <m>      claude --model for the synthesize worker (default: route.mjs, kind pipeline-synthesize)
  --health-model <m>     claude --model for the health worker (default: route.mjs, kind pipeline-health)
  --feed-cap <N>         New clips per feed per night, pulled before the harvest
                         (default 2)
  --x-media-limit <N>    Nightly /x-media-enrich --limit N (default 40)
  --promote-limit <N>    Subject pages created or extended per night after the
                         synthesis (default 5)
  --actions-limit <N>    Daily-note fold/archive actions applied per night
                         (default 5)
  --vault <PATH>         Luna vault root (default: $LUNA_VAULT_PATH if set,
                         else $HOME/Documents/luna)
  --force                Replace existing HIMMEL-Pipeline-* tasks
  --dry-run              Print what would happen, touch nothing
                         (honored by arm AND disarm)
EOF
}

SUBCMD="${1:-}"
if [ -z "$SUBCMD" ]; then
    echo "ERR pipeline-cadence: subcommand required (arm|status|disarm)" >&2
    usage >&2
    exit 1
fi
shift
case "$SUBCMD" in
    arm|status|disarm) ;;
    -h|--help) usage; exit 0 ;;
    *)
        echo "ERR pipeline-cadence: unknown subcommand: $SUBCMD" >&2
        usage >&2
        exit 1
        ;;
esac

while [ $# -gt 0 ]; do
    case "$1" in
        --fetch-health-time)   FETCH_HEALTH_TIME="${2:-}"; shift 2 ;;
        --fetch-health-time=*) FETCH_HEALTH_TIME="${1#--fetch-health-time=}"; shift ;;
        --harvest-time)   HARVEST_TIME="${2:-}"; shift 2 ;;
        --harvest-time=*) HARVEST_TIME="${1#--harvest-time=}"; shift ;;
        --ig-limit)      IG_LIMIT="${2:-}"; shift 2 ;;
        --ig-limit=*)    IG_LIMIT="${1#--ig-limit=}"; shift ;;
        --x-media-limit)   X_MEDIA_LIMIT="${2:-}"; shift 2 ;;
        --x-media-limit=*) X_MEDIA_LIMIT="${1#--x-media-limit=}"; shift ;;
        --synth-day|--synth-day=*)
            echo "ERR pipeline-cadence: --synth-day is no longer supported — synthesize is daily now; use --synth-time to set the time" >&2
            exit 1 ;;
        --synth-time)    SYNTH_TIME="${2:-}"; shift 2 ;;
        --synth-time=*)  SYNTH_TIME="${1#--synth-time=}"; shift ;;
        --health-day)    HEALTH_DAY="${2:-}"; shift 2 ;;
        --health-day=*)  HEALTH_DAY="${1#--health-day=}"; shift ;;
        --health-time)   HEALTH_TIME="${2:-}"; shift 2 ;;
        --health-time=*) HEALTH_TIME="${1#--health-time=}"; shift ;;
        --harvest-model)   HARVEST_MODEL="${2:-}"; shift 2 ;;
        --harvest-model=*) HARVEST_MODEL="${1#--harvest-model=}"; shift ;;
        --synth-model)   SYNTH_MODEL="${2:-}"; shift 2 ;;
        --synth-model=*) SYNTH_MODEL="${1#--synth-model=}"; shift ;;
        --health-model)  HEALTH_MODEL="${2:-}"; shift 2 ;;
        --health-model=*) HEALTH_MODEL="${1#--health-model=}"; shift ;;
        --feed-cap)        FEED_CAP="${2:-}"; shift 2 ;;
        --feed-cap=*)      FEED_CAP="${1#--feed-cap=}"; shift ;;
        --promote-limit)   PROMOTE_LIMIT="${2:-}"; shift 2 ;;
        --promote-limit=*) PROMOTE_LIMIT="${1#--promote-limit=}"; shift ;;
        --actions-limit)   ACTIONS_LIMIT="${2:-}"; shift 2 ;;
        --actions-limit=*) ACTIONS_LIMIT="${1#--actions-limit=}"; shift ;;
        --vault)        VAULT="${2:-}"; shift 2 ;;
        --vault=*)       VAULT="${1#--vault=}"; shift ;;
        --force)         FORCE=1; shift ;;
        --dry-run)       DRY_RUN=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)
            echo "ERR pipeline-cadence: unknown arg: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

SUBAGENT_CAPS_ENV=()
if [ "$DRY_RUN" = 1 ] || [ "$SUBCMD" = status ] || [ "$SUBCMD" = disarm ]; then export SUBAGENT_CAPS_LAZY=1; fi
_caps_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/subagent-caps.sh"
[ "$SUBCMD" != arm ] || unset TMPDIR CLAUDE_CODE_TMPDIR
# shellcheck source=../lib/subagent-caps.sh
# shellcheck disable=SC1091
if ! { [ -r "$_caps_lib" ] && . "$_caps_lib"; }; then
    echo "WARN pipeline-cadence: $_caps_lib did not load; the runners carry no subagent caps" >&2
fi

HARVEST_PROMPT="Run /harvest-clips to completion, then run /triage-clips, then run /ig-media-enrich --limit $IG_LIMIT --include-evidence. The /ig-media-enrich step uses --limit $IG_LIMIT --include-evidence (triage moves finished clips into Clippings/_evidence/, which the default selection skips); 0 means unlimited, otherwise one night's batch is bounded and the ig_media_pending backlog drains across nights. If /ig-media-enrich fails due to missing ffmpeg/whisper, expired IG cookies, or media download errors, report the failure but it must not abort or fail the harvest+triage worker; finish the session normally. Then run /x-media-enrich --limit $X_MEDIA_LIMIT --include-evidence. Run its x-media-fetch.py command as one foreground Bash call with the Bash tool timeout parameter set to $X_MEDIA_TOOL_TIMEOUT_MS (milliseconds), in exactly this form: PYTHONUTF8=1 uv run --python 3.12 python <plugin>/tools/x-media-fetch.py <vault> --limit $X_MEDIA_LIMIT --include-evidence with no timeout, env or other prefix, no pipe and no redirect. The tool stops starting clips once its $X_MEDIA_BUDGET_S s run budget is spent and caps each download and transcription at the time left, so the call ends inside the tool timeout; a clip it did not reach stays pending for the next night. When the call has printed its x-media-fetch summary line, run the digest and re-scan steps for the clips it wrote, then print one line in exactly this form: $X_MEDIA_DONE_LINE <E> enriched, <F> failed, <P> pending, with E and F from the summary line and P every clip still pending: the sum of its partial and failed counts and its remaining and not started counts, plus its held count. If the call hits the Bash tool timeout anyway, or /x-media-enrich fails due to missing ffmpeg/whisper, expired X cookies or credentials, or media download errors: do not retry or background it, stop it, still run the digest and re-scan steps for the clips it wrote, and print one line X-MEDIA-ENRICH unfinished: <reason>. Either line is a reported result, and it must not abort or fail the harvest+triage worker; finish the session normally. This is the scheduled daily pipeline cadence run - fully autonomous, no user prompts; report results and exit. For this worker, all of its work means every step above ran to its budget or --limit and wrote its own completion output. A backlog left for later runs is not unfinished work (X or IG media still pending, slides-pending-digest clips, deferred harvest partials): report the remaining counts and still print the marker. Withhold the marker only when a step itself failed or aborted (a non-zero exit, a crash, a refused write), not because items remain; the /ig-media-enrich and /x-media-enrich failures named above are reported and do not withhold it. $COMPLETION_INSTRUCTIONS"

case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    linux*|Linux*)               PLATFORM=linux ;;
    darwin*|Darwin*)             PLATFORM=macos ;;
    *)                           PLATFORM=unknown ;;
esac
case "$PLATFORM" in
    linux|macos)
        command -v "$CRONTAB_BIN" >/dev/null 2>&1 || {
            echo "ERR pipeline-cadence: '$CRONTAB_BIN' not on PATH (required on $PLATFORM — cron port)" >&2
            exit 2
        }
        ;;
    *)
        echo "ERR pipeline-cadence: unsupported platform (OSTYPE=${OSTYPE:-})" >&2
        echo "    Supported: Linux/macOS (crontab)" >&2
        exit 2
        ;;
esac

task_summary() {
    case "$1" in
        "$TASK_FETCH_HEALTH") printf ' -> clip-source fetch probes [no LLM]' ;;
        "$TASK_HARVEST") printf ' -> %s' "$DAILY_CHAIN" ;;
    esac
}

runner_for_name() {
    local base
    case "$1" in
        "$TASK_FETCH_HEALTH") base="pipeline-fetch-health" ;;
        "$TASK_HARVEST") base="pipeline-harvest" ;;
        "$TASK_SYNTH")   base="pipeline-synthesize" ;;
        "$TASK_HEALTH")  base="pipeline-health" ;;
        *) return 1 ;;
    esac
    printf '%s/%s.sh' "$BAT_DIR" "$base"
}

runner_model() {
    local f="$1"
    [ -f "$f" ] || return 1
    grep -oE -- '--model[[:space:]]+[^[:space:]]+' "$f" 2>/dev/null \
        | head -1 | sed 's/^--model[[:space:]]*//' | tr -d '"' || true
}

model_suffix() {
    local runner model
    runner=$(runner_for_name "$1" 2>/dev/null) || return 0
    [ -f "$runner" ] || { printf ' [runner missing]'; return 0; }
    model=$(runner_model "$runner") || return 0
    [ -n "$model" ] && printf ' [model: %s]' "$model"
    return 0
}

status_log() {
    local log="$1" mtime last
    if [ -f "$log" ]; then
        mtime=$(date -r "$log" '+%Y-%m-%d %H:%M' 2>/dev/null \
            || stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$log" 2>/dev/null \
            || echo '?')
        last=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r' || true)
        echo "  run log    $log (last write: $mtime)"
        if [ -n "$last" ]; then
            echo "             last line: $last"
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
    fi
}

emit_settings_fragment() {
    local hook_path="$1"
    local hooks_dir="${hook_path%/*}"
    local deny_bg_hook="$hooks_dir/cadence-deny-background.sh"
    local approve_engines_hook="$hooks_dir/cadence-approve-engines.sh"
    local deny_pwsh_hook="$hooks_dir/cadence-deny-powershell.sh"
    local bash_cmd="${BASH:-}"
    [ -n "$bash_cmd" ] || bash_cmd=$(command -v bash 2>/dev/null) || bash_cmd="/usr/bin/bash"
    cat <<JSON
{
  "enabledPlugins": {
    "obsidian-triage@himmel": true
  },
  "permissions": {
    "allow": [
      "Skill(obsidian-triage:harvest-clips)",
      "Skill(obsidian-triage:triage-clips)",
      "Skill(obsidian-triage:ig-media-enrich)",
      "Skill(obsidian-triage:x-media-enrich)",
      "Skill(obsidian-triage:synthesize-clips)",
      "Skill(obsidian-triage:archive-clips)",
      "Skill(obsidian-triage:vault-lint)",
      "Read(~/.claude/plugins/cache/himmel/obsidian-triage/*/commands/*.md)"
    ]
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "\"${bash_cmd}\" \"${deny_bg_hook}\"" },
          { "type": "command", "command": "\"${bash_cmd}\" \"${approve_engines_hook}\"" },
          { "type": "command", "command": "\"${bash_cmd}\" \"${hook_path}\"" }
        ]
      },
      {
        "matcher": "PowerShell",
        "hooks": [
          { "type": "command", "command": "\"${bash_cmd}\" \"${deny_pwsh_hook}\"" }
        ]
      }
    ]
  }
}
JSON
}

cron_dow() {
    case "$1" in
        MON) printf '1' ;; TUE) printf '2' ;; WED) printf '3' ;;
        THU) printf '4' ;; FRI) printf '5' ;; SAT) printf '6' ;;
        *)   printf '0' ;;
    esac
}

validate_model_name() {
    local flag="$1" val="$2"
    case "$val" in
        ""|*[!A-Za-z0-9._:-]*|[._:-]*)
            echo "ERR pipeline-cadence: $flag must match [A-Za-z0-9][A-Za-z0-9._:-]* (empty, whitespace, and shell/CMD metacharacters are rejected), got: $val" >&2
            return 1
            ;;
    esac
    case "$val" in
        sonnet|opus|haiku|fable) return 0 ;;
        *.*|claude-*) return 0 ;;
        *)
            echo "WARN pipeline-cadence: $flag '$val' is not a known alias (sonnet|opus|haiku|fable) or dotted full id; arming anyway - verify the model name" >&2
            return 0
            ;;
    esac
}

route_worker() {
    local out routed
    local -a record=(--record)
    [ "$DRY_RUN" -eq 0 ] || record=()
    if ! out="$(node "${PIPELINE_ROUTE_MJS:-$HIMMEL_ROOT/scripts/lanes/route.mjs}" ask --kind "$1" --no-lanes ${record[@]+"${record[@]}"})" \
        || ! routed="$(printf '%s' "$out" | node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8")),m=r[process.argv[1]];if(!m)process.exit(1);process.stdout.write([m,r.effort_sent].filter(Boolean).join(" "))' model)"; then
        echo "ERR pipeline-cadence: route.mjs gave no model for kind $1; nothing armed" >&2
        return 1
    fi
    printf '%s\n' "$routed"
}

validate_arm_inputs() {
    local routed
    if ! [[ "$FETCH_HEALTH_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR pipeline-cadence: --fetch-health-time must be HH:MM (24h), got: $FETCH_HEALTH_TIME" >&2
        exit 1
    fi
    if ! [[ "$HARVEST_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR pipeline-cadence: --harvest-time must be HH:MM (24h), got: $HARVEST_TIME" >&2
        exit 1
    fi
    if ! [[ "$SYNTH_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR pipeline-cadence: --synth-time must be HH:MM (24h), got: $SYNTH_TIME" >&2
        exit 1
    fi
    if ! [[ "$IG_LIMIT" =~ ^[0-9]+$ ]]; then
        echo "ERR pipeline-cadence: --ig-limit must be a non-negative integer, got: $IG_LIMIT" >&2
        exit 1
    fi
    local _lim
    for _lim in "--feed-cap:$FEED_CAP" "--promote-limit:$PROMOTE_LIMIT" "--actions-limit:$ACTIONS_LIMIT" "--x-media-limit:$X_MEDIA_LIMIT"; do
        if ! [[ "${_lim#*:}" =~ ^[1-9][0-9]*$ ]]; then
            echo "ERR pipeline-cadence: ${_lim%%:*} must be a positive integer, got: ${_lim#*:}" >&2
            exit 1
        fi
    done
    HEALTH_DAY=$(printf '%s' "$HEALTH_DAY" | tr '[:lower:]' '[:upper:]')
    case "$HEALTH_DAY" in
        MON|TUE|WED|THU|FRI|SAT|SUN|DAILY) ;;
        *)
            echo "ERR pipeline-cadence: --health-day must be one of MON TUE WED THU FRI SAT SUN DAILY, got: $HEALTH_DAY" >&2
            exit 1 ;;
    esac
    if [ "$HEALTH_DAY" = DAILY ]; then
        HEALTH_CADENCE_LABEL="daily   $HEALTH_TIME"
    else
        HEALTH_CADENCE_LABEL="weekly  $HEALTH_DAY $HEALTH_TIME"
    fi
    if ! [[ "$HEALTH_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR pipeline-cadence: --health-time must be HH:MM (24h), got: $HEALTH_TIME" >&2
        exit 1
    fi
    [ "$HARVEST_MODEL" != "@route" ] || { routed="$(route_worker pipeline-harvest)" && read -r HARVEST_MODEL HARVEST_EFFORT <<< "$routed"; } || exit 1
    [ "$SYNTH_MODEL" != "@route" ] || { routed="$(route_worker pipeline-synthesize)" && read -r SYNTH_MODEL SYNTH_EFFORT <<< "$routed"; } || exit 1
    [ "$HEALTH_MODEL" != "@route" ] || { routed="$(route_worker pipeline-health)" && read -r HEALTH_MODEL HEALTH_EFFORT <<< "$routed"; } || exit 1
    validate_model_name "--harvest-model" "$HARVEST_MODEL" || exit 1
    validate_model_name "--synth-model"  "$SYNTH_MODEL"  || exit 1
    validate_model_name "--health-model" "$HEALTH_MODEL" || exit 1
    if [ ! -d "$VAULT" ]; then
        echo "ERR pipeline-cadence: --vault is not a directory: $VAULT" >&2
        exit 1
    fi
}

CRON_RUNNER_FETCH_HEALTH="$BAT_DIR/pipeline-fetch-health.sh"
CRON_RUNNER_HARVEST="$BAT_DIR/pipeline-harvest.sh"
CRON_RUNNER_SYNTH="$BAT_DIR/pipeline-synthesize.sh"
CRON_RUNNER_HEALTH="$BAT_DIR/pipeline-health.sh"

cron_escape() {
    if printf '%s' "$1" | grep -qP '[[:cntrl:]]' 2>/dev/null \
       || printf '%s' "$1" | LC_ALL=C grep -q $'[\x01-\x1f\x7f]'; then
        echo "ERR pipeline-cadence: cron_escape: argument contains control characters — rejected" >&2
        return 2
    fi
    local s
    s=$(printf '%q' "$1")
    printf '%s' "${s//%/\\%}"
}

CRON_TAB=""
cron_read() {
    local err_file rc
    err_file=$(mktemp -t pipeline-cadence.err.XXXXXX)
    set +e
    CRON_TAB=$(LC_ALL=C "$CRONTAB_BIN" -l 2>"$err_file")
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 1 ] && { [ ! -s "$err_file" ] || grep -qi 'no crontab' "$err_file"; }; then
            CRON_TAB=""
        else
            echo "ERR pipeline-cadence: crontab -l failed (rc=$rc) — refusing to treat as empty crontab:" >&2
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
    err_file=$(mktemp -t pipeline-cadence.err.XXXXXX)
    if ! crontab_write "$CRONTAB_BIN" < "$tab_file" 2>"$err_file"; then
        echo "ERR pipeline-cadence: crontab install failed:" >&2
        cat "$err_file" >&2
        rm -f "$err_file"
        echo "    rejected crontab left at: $tab_file" >&2
        return 4
    fi
    rm -f "$err_file" "$tab_file"
}

cron_existing() {
    printf '%s\n' "$CRON_TAB" | grep -F "$TASK_PREFIX" || true
}

runner_path_snapshot() {
    local path="" node_dir="$2" entry full
    local IFS=:
    for entry in $1; do
        case "$entry" in */.claude/rm-guard/*|*/.claude/plugins/cache/*) ;; *) path="$path${path:+:}$entry" ;; esac
    done
    full="$path"
    if [ -n "$node_dir" ]; then
        case ":$path:" in
            *":$node_dir:"*) ;;
            *) full="$node_dir:$path" ;;
        esac
    fi
    printf '%q' "$full"
}

emit_nightly_step_helper() {
    cat <<'SH'
    _nightly_step() {
        _ns_label=$1; _ns_tool=$2; shift 2
        if [ ! -f "$_ns_tool" ]; then echo "[$_ns_label] skipped: tool not installed"; return 0; fi
        _ns_rc=0; _ns_out=$(node "$_ns_tool" "$@" 2>&1 < /dev/null) || _ns_rc=$?
        _ns_last=$(printf '%s\n' "$_ns_out" | grep . | tail -n 1 | tr -d '\000-\010\013-\037\177' | cut -c1-300)
        if [ "$_ns_rc" = 0 ]; then echo "[$_ns_label] ${_ns_last:-no output}"; else echo "[$_ns_label] failed rc=$_ns_rc: ${_ns_last:-no output}"; fi
        return 0
    }
SH
}

# shellcheck disable=SC2016  # the runner's own $vars are emitted literally
emit_nightly_writers() {
    local q_vault="$1" q_promote_tool="$2" q_actions_tool="$3" q_alert_lib="$4"
    cat <<'SH'
    _nightly_lock_take() {
        ( set -C; printf 'himmel-nightly %s\n' "$$" > "$1" ) 2>/dev/null && return 0
        _nl_pid=$(sed -n 's/^himmel-nightly //p' "$1" 2>/dev/null)
        case "$_nl_pid" in ''|*[!0-9]*) return 1 ;; esac
        kill -0 "$_nl_pid" 2>/dev/null || _nl_stale=$_nl_pid
        return 1
    }
    _nightly_lock_wait() {
        _nl_try=0
        until _nightly_lock_take "$1"; do
SH
    printf '            if [ -n "$_nl_stale" ] || [ "$_nl_try" -ge %s ]; then return 1; fi\n' "$NIGHTLY_LOCK_TRIES"
    printf '            _nl_try=$((_nl_try + 1)); ${PIPELINE_CADENCE_SLEEP_CMD:-sleep} %s\n' "$NIGHTLY_LOCK_WAIT"
    cat <<'SH'
        done
    }
    _nightly_writers() {
        _nw_hold=$(git rev-parse --git-path index.lock 2>/dev/null) || _nw_hold=
        _nw_held=0; _nl_stale=
        if [ -n "$_nw_hold" ]; then
            if _nightly_lock_wait "$_nw_hold"; then
                _nw_held=1
                trap 'rm -f "$_nw_hold"' EXIT
                trap 'exit 1' INT TERM
SH
    if [ -n "$q_alert_lib" ]; then printf '                %s clear pipeline-synthesize-index-lock || true\n' "$q_alert_lib"; fi
    cat <<'SH'
            else
                _nw_why="vault sync busy (git index lock held)"
                if [ -n "$_nl_stale" ]; then
                    _nw_why="vault sync busy (stale himmel-nightly lock of dead pid $_nl_stale, remove $_nw_hold)"
SH
    if [ -n "$q_alert_lib" ]; then printf '                    %s fail pipeline-synthesize-index-lock stale-lock "$log" || true\n' "$q_alert_lib"; fi
    cat <<'SH'
                fi
                echo "[nightly-promote] skipped: $_nw_why"
                echo "[nightly-actions] skipped: $_nw_why"
                return 0
            fi
        fi
SH
    printf '        _nightly_step nightly-promote %s %s --apply --limit %s --no-telegram-digest\n' "$q_promote_tool" "$q_vault" "$PROMOTE_LIMIT"
    printf '        _nightly_step nightly-actions %s --vault %s --apply --limit %s\n' "$q_actions_tool" "$q_vault" "$ACTIONS_LIMIT"
    cat <<'SH'
        if [ "$_nw_held" = 1 ]; then rm -f "$_nw_hold"; trap - EXIT INT TERM; fi
        return 0
    }
SH
}

# shellcheck disable=SC2016
emit_day_note_refresh() {
    local q_timeline="$1" q_vault="$2" indent="$3"
    [ -n "$q_timeline" ] || return 0
    printf '%s_tl_rc=0; node %s --vault %s --date "$(date +%%Y-%%m-%%d)" || _tl_rc=$?\n' "$indent" "$q_timeline" "$q_vault"
    printf '%sif [ "$_tl_rc" != 0 ]; then echo "[daily-timeline failed rc=$_tl_rc - continuing]"; fi\n' "$indent"
}

# shellcheck disable=SC2016  # single-quoted $log/$(date)/_rc are emitted literally for the runner's own /bin/sh to expand at fire time
emit_runner() {
    local name="$1" q_vault="$2" q_claude="$3" q_prompt="$4" q_log="$5" q_settings="$6" q_path="${7:-}" q_model="${8:-}" flow="${9:-}" q_flow_lib="${10:-}" q_bank_lib="${11:-}" q_gate_lib="${12:-}" q_alert_lib="${13:-}" q_timeline="${14:-}" effort="${15:-}"
    local q_task q_flow
    q_task=$(printf '%q' "$name")
    q_flow=$(printf '%q' "$flow")
    printf '#!/bin/sh\n'
    printf '# %s runner — generated by pipeline-cadence.sh arm\n' "$name"
    printf '# %s %s\n' "$CADENCE_FORMAT_MARKER" "$CADENCE_RUNNER_FORMAT_VERSION"
    printf 'PATH=%s; export PATH\n' "$q_path"
    printf 'export BASH_DEFAULT_TIMEOUT_MS=600000 CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1\n'
    if [ "$flow" = pipeline-harvest ]; then
        printf 'export X_MEDIA_BUDGET_S=%s BASH_MAX_TIMEOUT_MS=%s\n' "$X_MEDIA_BUDGET_S" "$X_MEDIA_TOOL_TIMEOUT_MS"
    fi
    cadence_oauth_token_lines
    printf 'log=%s\n' "$q_log"
    printf '# Test log existence BEFORE the capture redirect opens $log.\n'
    printf '# The old brace-group form (`{ [ -f ] && mv; } >> "$log"`) created\n'
    printf '# $log before the test ran, so an absent .log clobbered .log.prev\n'
    printf '# with an empty file (PR430 CR regression).\n'
    printf 'if [ -f "$log" ]; then\n'
    printf '    mv -f "$log" "$log.prev" || echo "[rotation failed: mv $log -> $log.prev]" >> "$log" 2>&1\n'
    printf 'fi\n'
    printf '{\n'
    printf '    echo "[fired $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\'')]"\n'
    if [ -n "$q_alert_lib" ]; then
        printf '    cd %s || { echo "[%s cd-vault]"; %s fail %s cd-vault "$log" || true; exit 1; }\n' "$q_vault" "$WORKER_SESSION_FAILED_MARKER" "$q_alert_lib" "$q_flow"
    else
        printf '    cd %s || exit 1\n' "$q_vault"
    fi
    if [ "$flow" = pipeline-harvest ] || [ "$flow" = pipeline-synthesize ]; then
        emit_nightly_step_helper
    fi
    if [ "$flow" = pipeline-harvest ]; then
        printf '    _nightly_step nightly-feeds %s --vault %s --cap %s\n' "$NIGHTLY_FEED_TOOL" "$q_vault" "$FEED_CAP"
        if [ -n "$q_alert_lib" ]; then
            printf '    bash %q %s || echo "[enrich-queue] check failed"\n' "$HIMMEL_ROOT/scripts/luna/enrich-queue-alert.sh" "$q_vault"
        fi
        printf '    _nightly_step nightly-threads %s --vault %s --needs-thread --apply --limit %s --budget-s %s\n' "$NIGHTLY_THREAD_TOOL" "$q_vault" "$THREAD_LIMIT" "$THREAD_BUDGET_S"
    fi
    if [ "$flow" = pipeline-synthesize ]; then
        emit_nightly_writers "$q_vault" "$NIGHTLY_PROMOTE_TOOL" "$NIGHTLY_ACTIONS_TOOL" "$q_alert_lib"
    fi
    if [ -n "$q_gate_lib" ]; then
        printf '    _gate=$(%s .) || _gate=\n' "$q_gate_lib"
        printf '    if [ "$_gate" = NONE ]; then\n'
        printf '        echo "[%s no-new-input]"\n' "$WORKER_SESSION_SKIPPED_MARKER"
        printf '        _sid=$(%s --append-start %s "" "" claude %s %s "$log" "$$" 2>/dev/null) || _sid=\n' "$q_flow_lib" "$q_flow" "$q_model" "$q_task"
        printf '        test "$_sid" != "" && %s --append-end %s "$_sid" "" 0 skipped 0 no-new-input >/dev/null 2>&1 || true\n' "$q_flow_lib" "$q_flow"
        printf '        bash %q write %s 0 skipped no-new-input || true\n' "$JOB_STATUS" "$q_flow"
        if [ "$flow" = pipeline-synthesize ]; then printf '        _nightly_writers\n'; fi
        emit_day_note_refresh "$q_timeline" "$q_vault" '        '
        printf '        exit 0\n'
        printf '    fi\n'
    fi
    if [ -n "$q_bank_lib" ]; then
        printf '    _bank=$(CADENCE_USAGE_WORKER=%s %s) || _bank=\n' "$q_flow" "$q_bank_lib"
        printf '    if [ "$_bank" = SKIPPED-BANK ]; then\n'
        printf '        echo "[%s bank-at-threshold]"\n' "$WORKER_SESSION_SKIPPED_MARKER"
        if [ -n "$q_alert_lib" ]; then
            printf '        if grep -qF "[%s bank-at-threshold]" "$log.prev" 2>/dev/null; then %s fail %s bank-skip-2-nights "$log" || true; fi\n' "$WORKER_SESSION_SKIPPED_MARKER" "$q_alert_lib" "$q_flow"
        fi
        printf '        _sid=$(%s --append-start %s "" "" claude %s %s "$log" "$$" 2>/dev/null) || _sid=\n' "$q_flow_lib" "$q_flow" "$q_model" "$q_task"
        printf '        test "$_sid" != "" && %s --append-end %s "$_sid" "" 0 skipped 0 bank-at-threshold >/dev/null 2>&1 || true\n' "$q_flow_lib" "$q_flow"
        printf '        bash %q write %s 0 skipped bank-at-threshold || true\n' "$JOB_STATUS" "$q_flow"
        if [ "$flow" = pipeline-synthesize ]; then printf '        _nightly_writers\n'; fi
        emit_day_note_refresh "$q_timeline" "$q_vault" '        '
        printf '        exit 0\n'
        printf '    fi\n'
    fi
    printf '    _attempt=1\n'
    printf '    while :; do\n'
    printf '        echo "[%s $_attempt/%s]"\n' "$FLOW_RUN_ATTEMPT_MARKER" "$RETRY_MAX_ATTEMPTS"
    printf '        _flow_run_id=$(%s --append-start %s "" "" claude %s %s "$log" "$$" 2>/dev/null) || _flow_run_id=\n' "$q_flow_lib" "$q_flow" "$q_model" "$q_task"
    local q_caps=""
    [ -z "${SUBAGENT_CAPS_ENV[0]:-}" ] || q_caps="env ${SUBAGENT_CAPS_ENV[*]} "
    printf '        _rc=0; %s%s --model %s%s --permission-mode %s --settings %s %s < /dev/null || _rc=$?\n' "$q_caps" "$q_claude" "$q_model" "${effort:+ --effort $(printf '%q' "$effort")}" "$CADENCE_PERMISSION_MODE" "$q_settings" "$q_prompt"
    printf '        _flow_outcome=$(%s --classify "$_rc" "$log" "" %s 2>/dev/null) || _flow_outcome=\n' "$q_flow_lib" "$WORKER_SESSION_DONE_MARKER"
    printf '        if [ "$_flow_outcome" = "" ]; then if [ "$_rc" = 0 ]; then _flow_outcome=parked; else _flow_outcome=error; fi; fi\n'
    printf '        test "$_flow_run_id" != "" && %s --append-end %s "$_flow_run_id" "" "$_rc" "$_flow_outcome" "" "attempt=$_attempt/%s" >/dev/null 2>&1 || true\n' "$q_flow_lib" "$q_flow" "$RETRY_MAX_ATTEMPTS"
    printf '        [ "$_rc" = 0 ] && break\n'
    printf '        [ "$_attempt" -ge %s ] && break\n' "$RETRY_MAX_ATTEMPTS"
    printf '        %s --is-transient "$_rc" "$log" || break\n' "$q_flow_lib"
    printf '        _delay=%s; [ "$_attempt" -ge 2 ] && _delay=%s\n' "$RETRY_BACKOFF_1" "$RETRY_BACKOFF_2"
    printf '        echo "[retry $_attempt/%s after transient upstream API error - sleeping ${_delay}s]"\n' "$((RETRY_MAX_ATTEMPTS - 1))"
    printf '        ${PIPELINE_CADENCE_SLEEP_CMD:-sleep} "$_delay"\n'
    printf '        _attempt=$((_attempt + 1))\n'
    printf '    done\n'
    printf '    echo "[exit rc=$_rc]"\n'
    printf '    if [ "$_rc" != 0 ]; then _fail="rc-$_rc"; echo "[%s rc=$_rc]"\n' "$WORKER_SESSION_FAILED_MARKER"
    printf '    elif [ "$_flow_outcome" != complete ]; then _fail=no-completion-marker; echo "[%s no-completion-marker]"\n' "$WORKER_SESSION_FAILED_MARKER"
    printf '    else _fail=; fi\n'
    printf '    if [ "$_fail" = "" ]; then bash %q write %s 0 ok || true; else _jrc=$_rc; [ "$_jrc" != 0 ] || _jrc=3; bash %q write %s "$_jrc" failed "$_fail" || true; fi\n' "$JOB_STATUS" "$q_flow" "$JOB_STATUS" "$q_flow"
    if [ -n "$q_alert_lib" ]; then
        printf '    if [ "$_fail" != "" ]; then %s fail %s "$_fail" "$log" || true; else %s clear %s || true; fi\n' "$q_alert_lib" "$q_flow" "$q_alert_lib" "$q_flow"
        if [ "$flow" = pipeline-harvest ]; then
            printf '    if [ "$_fail" = "" ]; then if grep -qF %s "$log"; then %s clear %s || true; else %s fail %s x-media-unfinished "$log" || true; fi; fi\n' "$(printf '%q' "$X_MEDIA_DONE_LINE")" "$q_alert_lib" "$X_MEDIA_ALERT_KEY" "$q_alert_lib" "$X_MEDIA_ALERT_KEY"
        fi
    fi
    if [ -n "$q_gate_lib" ]; then
        printf '    { [ "$_flow_outcome" = complete ] && %s --stamp .; } || true\n' "$q_gate_lib"
    fi
    if [ "$flow" = pipeline-synthesize ]; then printf '    _nightly_writers\n'; fi
    emit_day_note_refresh "$q_timeline" "$q_vault" '    '
    printf '} >> "$log" 2>&1\n'
    printf 'if [ "$_rc" = 0 ] && [ "$_flow_outcome" != complete ]; then exit 3; fi\n'
    printf 'exit "$_rc"\n'
}

# shellcheck disable=SC2016  # single-quoted $log/$(date)/_rc are emitted literally for the runner's own /bin/sh to expand at fire time
emit_fetch_health_runner() {
    local q_python="$1" q_script="$2" q_log="$3" q_path="$4" q_env_file="$5" q_flow_lib="$6" q_alert_lib="${7:-}"
    local q_task q_flow
    q_task=$(printf '%q' "$TASK_FETCH_HEALTH")
    q_flow=$(printf '%q' "pipeline-fetch-health")
    printf '#!/bin/sh\n'
    printf '# %s runner — generated by pipeline-cadence.sh arm\n' "$TASK_FETCH_HEALTH"
    printf '# %s %s\n' "$CADENCE_FORMAT_MARKER" "$CADENCE_RUNNER_FORMAT_VERSION"
    printf 'PATH=%s; export PATH\n' "$q_path"
    printf '[ -f %s ] && . %s\n' "$q_env_file" "$q_env_file"
    printf 'log=%s\n' "$q_log"
    printf 'if [ -f "$log" ]; then mv -f "$log" "$log.prev" || exit 1; fi\n'
    printf '{\n'
    printf '    echo "[fired $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\'')]"\n'
    printf '    _flow_run_id=$(%s --append-start %s "" "" python "" %s "$log" "$$" 2>/dev/null) || _flow_run_id=\n' "$q_flow_lib" "$q_flow" "$q_task"
    printf '    _rc=0; %s %s || _rc=$?\n' "$q_python" "$q_script"
    printf '    _flow_outcome=complete; [ "$_rc" = 0 ] || _flow_outcome=error\n'
    printf '    test "$_flow_run_id" != "" && %s --append-end %s "$_flow_run_id" "" "$_rc" "$_flow_outcome" "" "" >/dev/null 2>&1 || true\n' "$q_flow_lib" "$q_flow"
    printf '    echo "[exit rc=$_rc]"\n'
    if [ -n "$q_alert_lib" ]; then
        printf '    if [ "$_rc" != 0 ]; then %s fail %s probe-bad "$log" || true; else %s clear %s || true; fi\n' "$q_alert_lib" "$q_flow" "$q_alert_lib" "$q_flow"
    fi
    printf '    exit "$_rc"\n'
    printf '} >> "$log" 2>&1\n'
}

cmd_status() {
    cron_read
    echo "pipeline-cadence status:"
    local name log entry sched n_entries dup
    for name in "$TASK_FETCH_HEALTH" "$TASK_HARVEST" "$TASK_SYNTH" "$TASK_HEALTH"; do
        case "$name" in
            "$TASK_FETCH_HEALTH") log="$BAT_DIR/pipeline-fetch-health.log" ;;
            "$TASK_HARVEST") log="$BAT_DIR/pipeline-harvest.log" ;;
            "$TASK_SYNTH")  log="$BAT_DIR/pipeline-synthesize.log" ;;
            *)              log="$BAT_DIR/pipeline-health.log" ;;
        esac
        entry=$(printf '%s\n' "$CRON_TAB" | grep -F "# $name" | head -1 || true)
        if [ -n "$entry" ]; then
            sched=$(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}')
            n_entries=$(printf '%s\n' "$CRON_TAB" | grep -cF "# $name" || true)
            dup=""
            [ "$n_entries" -gt 1 ] && dup=" [DUPLICATE: $n_entries cron entries]"
            echo "ARMED      $name (cron: $sched)$dup$(task_summary "$name")$(model_suffix "$name")"
        else
            echo "not armed  $name$(task_summary "$name")"
        fi
        status_log "$log"
    done
}

cmd_disarm() {
    cron_read
    local existing
    existing=$(cron_existing)
    if [ -z "$existing" ]; then
        if [ "$DRY_RUN" -eq 0 ]; then
            rm -f "$CRON_RUNNER_FETCH_HEALTH" "$CRON_RUNNER_HARVEST" "$CRON_RUNNER_SYNTH" "$CRON_RUNNER_HEALTH" "$SETTINGS_FRAGMENT"
        fi
        echo "pipeline-cadence: nothing armed — disarm is a no-op"
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        local line
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            echo "DRY pipeline-cadence: would remove crontab entry: $line"
        done <<< "$existing"
        echo "DRY pipeline-cadence: no changes made"
        return 0
    fi
    local newtab
    newtab=$(mktemp -t pipeline-cadence.cron.XXXXXX)
    printf '%s\n' "$CRON_TAB" | grep -vF "$TASK_PREFIX" > "$newtab" || true
    cron_install "$newtab" || exit 4
    rm -f "$CRON_RUNNER_FETCH_HEALTH" "$CRON_RUNNER_HARVEST" "$CRON_RUNNER_SYNTH" "$CRON_RUNNER_HEALTH" "$SETTINGS_FRAGMENT"
    echo "pipeline-cadence: cadence disarmed"
}

cmd_arm() {
    validate_arm_inputs

    local claude_bin node_dir python_bin
    if ! claude_bin=$(command -v claude 2>/dev/null); then
        echo "ERR pipeline-cadence: 'claude' not on PATH at arm time" >&2
        exit 2
    fi
    if python_bin=$(command -v python3 2>/dev/null); then
        :
    elif python_bin=$(command -v python 2>/dev/null); then
        :
    else
        echo "ERR pipeline-cadence: python3/python not on PATH at arm time (required for fetch-health)" >&2
        exit 2
    fi
    node_dir=""
    if node_bin=$(command -v node 2>/dev/null); then
        node_dir=$(dirname "$node_bin")
    fi

    local _pc_lib
    _pc_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/ensure-workspace-trust.sh"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY pipeline-cadence: would pre-trust workspace '$VAULT' in ~/.claude.json"
    else
        "$_pc_lib" "$VAULT" \
            || echo "WARN pipeline-cadence: workspace-trust pre-seed failed for '$VAULT' (arm continues; first run may prompt to trust the folder)" >&2
    fi

    cron_read
    local existing
    existing=$(cron_existing)
    if [ -n "$existing" ]; then
        if [ "$FORCE" -eq 1 ]; then
            echo "pipeline-cadence: --force set; replacing existing cadence entries:" >&2
            local line
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                if [ "$DRY_RUN" -eq 0 ]; then
                    echo "  $line" >&2
                else
                    echo "DRY pipeline-cadence: would remove crontab entry: $line"
                fi
            done <<< "$existing"
        else
            {
                echo "ERR pipeline-cadence: HIMMEL-Pipeline-* crontab entries already armed:"
                printf '%s\n' "$existing" | sed 's/^/    /'
                echo ""
                echo "Dedup safeguard — re-run with --force to replace, or inspect with:"
                echo "    bash scripts/luna/pipeline-cadence.sh status"
            } >&2
            exit 3
        fi
    fi

    local q_vault q_claude q_python q_fetch_script q_runner_path q_flow_lib q_bank_lib q_gate_lib q_alert_lib q_timeline q_harvest_prompt q_synth_prompt q_health_prompt q_log_fetch_health q_log_harvest q_log_synth q_log_health q_harvest_model q_synth_model q_health_model
    q_vault=$(printf '%q' "$VAULT")
    q_claude=$(printf '%q' "$claude_bin")
    q_python=$(printf '%q' "$python_bin")
    q_fetch_script=$(printf '%q' "$HIMMEL_ROOT/scripts/luna/fetch-health.py")
    q_flow_lib=$(printf '%q' "$HIMMEL_ROOT/scripts/lib/flow-run-ledger.sh")
    q_bank_lib=$(printf '%q' "$BANK_PREFLIGHT")
    q_gate_lib=$(printf '%q' "$SYNTH_GATE")
    q_alert_lib=$(printf '%q' "$CADENCE_ALERT")
    q_timeline=$(printf '%q' "$HIMMEL_ROOT/marketplace/plugins/obsidian-triage/tools/daily-timeline.mjs")
    NIGHTLY_FEED_TOOL=$(printf '%q' "$TRIAGE_TOOLS/feed-clip.mjs")
    NIGHTLY_THREAD_TOOL=$(printf '%q' "$TRIAGE_TOOLS/x-thread-backfill.mjs")
    NIGHTLY_PROMOTE_TOOL=$(printf '%q' "$TRIAGE_TOOLS/synthesize-stubs.mjs")
    NIGHTLY_ACTIONS_TOOL=$(printf '%q' "$TRIAGE_TOOLS/apply-clip-actions.mjs")
    q_runner_path=$(runner_path_snapshot "$PATH" "$node_dir")
    q_harvest_prompt=$(printf '%q' "$HARVEST_PROMPT")
    q_synth_prompt=$(printf '%q' "$SYNTH_PROMPT")
    q_health_prompt=$(printf '%q' "$HEALTH_PROMPT")
    q_log_fetch_health=$(printf '%q' "$BAT_DIR/pipeline-fetch-health.log")
    q_log_harvest=$(printf '%q' "$BAT_DIR/pipeline-harvest.log")
    q_log_synth=$(printf '%q' "$BAT_DIR/pipeline-synthesize.log")
    q_log_health=$(printf '%q' "$BAT_DIR/pipeline-health.log")
    q_harvest_model=$(printf '%q' "$HARVEST_MODEL")
    q_synth_model=$(printf '%q' "$SYNTH_MODEL")
    q_health_model=$(printf '%q' "$HEALTH_MODEL")
    local q_settings
    q_settings=$(printf '%q' "$SETTINGS_FRAGMENT")
    local q_env_file
    q_env_file=$(printf '%q' "$HIMMEL_ROOT/.env")
    [ -r "$AUTO_APPROVE_HOOK" ] || \
        echo "WARN pipeline-cadence: auto-approve hook not readable at $AUTO_APPROVE_HOOK (cadence runs may stall on compound-bash prompts)" >&2
    local hooks_dir_check="${AUTO_APPROVE_HOOK%/*}"
    [ -r "$hooks_dir_check/cadence-deny-background.sh" ] || \
        echo "WARN pipeline-cadence: deny-background hook not readable at $hooks_dir_check/cadence-deny-background.sh (background-command denies will be silently absent)" >&2
    [ -r "$hooks_dir_check/cadence-approve-engines.sh" ] || \
        echo "WARN pipeline-cadence: approve-engines hook not readable at $hooks_dir_check/cadence-approve-engines.sh (engine calls will prompt or stall)" >&2
    [ -r "$hooks_dir_check/cadence-deny-powershell.sh" ] || \
        echo "WARN pipeline-cadence: deny-powershell hook not readable at $hooks_dir_check/cadence-deny-powershell.sh (PowerShell-tool calls will bypass every cadence guardrail)" >&2

    local fetch_health_hh fetch_health_mm harvest_hh harvest_mm synth_hh synth_mm health_hh health_mm
    fetch_health_hh="${FETCH_HEALTH_TIME%:*}"; fetch_health_mm="${FETCH_HEALTH_TIME#*:}"
    harvest_hh="${HARVEST_TIME%:*}"; harvest_mm="${HARVEST_TIME#*:}"
    synth_hh="${SYNTH_TIME%:*}"; synth_mm="${SYNTH_TIME#*:}"
    health_hh="${HEALTH_TIME%:*}"; health_mm="${HEALTH_TIME#*:}"
    local entry_fetch_health entry_harvest entry_synth entry_health
    entry_fetch_health="$fetch_health_mm $fetch_health_hh * * * $(cron_escape "$CRON_RUNNER_FETCH_HEALTH") # $TASK_FETCH_HEALTH"
    entry_harvest="$harvest_mm $harvest_hh * * * $(cron_escape "$CRON_RUNNER_HARVEST") # $TASK_HARVEST"
    entry_synth="$synth_mm $synth_hh * * * $(cron_escape "$CRON_RUNNER_SYNTH") # $TASK_SYNTH"
    local health_dow='*'
    [ "$HEALTH_DAY" = DAILY ] || health_dow=$(cron_dow "$HEALTH_DAY")
    entry_health="$health_mm $health_hh * * $health_dow $(cron_escape "$CRON_RUNNER_HEALTH") # $TASK_HEALTH"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY pipeline-cadence: would write $SETTINGS_FRAGMENT:"
        emit_settings_fragment "$AUTO_APPROVE_HOOK" | sed 's/^/    /'
        echo "DRY pipeline-cadence: would write $CRON_RUNNER_FETCH_HEALTH:"
        emit_fetch_health_runner "$q_python" "$q_fetch_script" "$q_log_fetch_health" "$q_runner_path" "$q_env_file" "$q_flow_lib" "$q_alert_lib" | sed 's/^/    /'
        echo "DRY pipeline-cadence: would write $CRON_RUNNER_HARVEST:"
        emit_runner "$TASK_HARVEST" "$q_vault" "$q_claude" "$q_harvest_prompt" "$q_log_harvest" "$q_settings" "$q_runner_path" "$q_harvest_model" "pipeline-harvest" "$q_flow_lib" "$q_bank_lib" "" "$q_alert_lib" "$q_timeline" "$HARVEST_EFFORT" | sed 's/^/    /'
        echo "DRY pipeline-cadence: would write $CRON_RUNNER_SYNTH:"
        emit_runner "$TASK_SYNTH" "$q_vault" "$q_claude" "$q_synth_prompt" "$q_log_synth" "$q_settings" "$q_runner_path" "$q_synth_model" "pipeline-synthesize" "$q_flow_lib" "$q_bank_lib" "$q_gate_lib" "$q_alert_lib" "$q_timeline" "$SYNTH_EFFORT" | sed 's/^/    /'
        echo "DRY pipeline-cadence: would write $CRON_RUNNER_HEALTH:"
        emit_runner "$TASK_HEALTH" "$q_vault" "$q_claude" "$q_health_prompt" "$q_log_health" "$q_settings" "$q_runner_path" "$q_health_model" "pipeline-health" "$q_flow_lib" "$q_bank_lib" "" "$q_alert_lib" "" "$HEALTH_EFFORT" | sed 's/^/    /'
        echo "DRY pipeline-cadence: would add crontab entries:"
        echo "    $entry_fetch_health"
        echo "    $entry_harvest"
        echo "    $entry_synth"
        echo "    $entry_health"
        echo "pipeline-cadence: dry-run complete (no changes made)"
        return 0
    fi

    mkdir -p "$BAT_DIR"
    local tmp_fetch_health="$CRON_RUNNER_FETCH_HEALTH.tmp.$$" tmp_harvest="$CRON_RUNNER_HARVEST.tmp.$$" tmp_synth="$CRON_RUNNER_SYNTH.tmp.$$" tmp_health="$CRON_RUNNER_HEALTH.tmp.$$"
    local tmp_settings="$SETTINGS_FRAGMENT.tmp.$$"
    emit_settings_fragment "$AUTO_APPROVE_HOOK" > "$tmp_settings"
    emit_fetch_health_runner "$q_python" "$q_fetch_script" "$q_log_fetch_health" "$q_runner_path" "$q_env_file" "$q_flow_lib" "$q_alert_lib" > "$tmp_fetch_health"
    emit_runner "$TASK_HARVEST" "$q_vault" "$q_claude" "$q_harvest_prompt" "$q_log_harvest" "$q_settings" "$q_runner_path" "$q_harvest_model" "pipeline-harvest" "$q_flow_lib" "$q_bank_lib" "" "$q_alert_lib" "$q_timeline" "$HARVEST_EFFORT" > "$tmp_harvest"
    emit_runner "$TASK_SYNTH"  "$q_vault" "$q_claude" "$q_synth_prompt"  "$q_log_synth"  "$q_settings" "$q_runner_path" "$q_synth_model"   "pipeline-synthesize" "$q_flow_lib" "$q_bank_lib" "$q_gate_lib" "$q_alert_lib" "$q_timeline" "$SYNTH_EFFORT" > "$tmp_synth"
    emit_runner "$TASK_HEALTH" "$q_vault" "$q_claude" "$q_health_prompt" "$q_log_health" "$q_settings" "$q_runner_path" "$q_health_model"  "pipeline-health" "$q_flow_lib" "$q_bank_lib" "" "$q_alert_lib" "" "$HEALTH_EFFORT" > "$tmp_health"
    chmod +x "$tmp_fetch_health" "$tmp_harvest" "$tmp_synth" "$tmp_health"

    local newtab
    newtab=$(mktemp -t pipeline-cadence.cron.XXXXXX)
    {
        if [ -n "$CRON_TAB" ]; then
            printf '%s\n' "$CRON_TAB" | grep -vF "$TASK_PREFIX" || true
        fi
        printf '%s\n' "$entry_fetch_health" "$entry_harvest" "$entry_synth" "$entry_health"
    } > "$newtab"
    if ! cron_install "$newtab"; then
        rm -f "$tmp_fetch_health" "$tmp_harvest" "$tmp_synth" "$tmp_health" "$tmp_settings"
        echo "    existing runner files left untouched" >&2
        exit 4
    fi
    mv -f "$tmp_fetch_health" "$CRON_RUNNER_FETCH_HEALTH"  # prim-ok: publish the pre-chmod-ed runner after cron succeeds; atomic_write resets executable permissions.
    mv -f "$tmp_harvest" "$CRON_RUNNER_HARVEST"  # prim-ok: preserve the staged executable mode at publication.
    mv -f "$tmp_synth"  "$CRON_RUNNER_SYNTH"  # prim-ok: preserve the staged executable mode at publication.
    mv -f "$tmp_health" "$CRON_RUNNER_HEALTH"  # prim-ok: preserve the staged executable mode at publication.
    mv -f "$tmp_settings" "$SETTINGS_FRAGMENT"  # prim-ok: promote the prepared fragment with its runners only after cron succeeds, without another allocation.
    for _t in "$TASK_FETCH_HEALTH" "$TASK_HARVEST" "$TASK_SYNTH" "$TASK_HEALTH"; do
        cadence_prov_record "$_t"
    done

    cat <<EOF

================================================================
  PIPELINE CADENCE ARMED
  $TASK_FETCH_HEALTH  daily   $FETCH_HEALTH_TIME  [no LLM]  -> clip-source fetch probes
  $TASK_HARVEST  daily   $HARVEST_TIME  [model: $HARVEST_MODEL]  -> $DAILY_CHAIN
  $TASK_SYNTH    daily   $SYNTH_TIME    [model: $SYNTH_MODEL]    -> /synthesize-clips + /archive-clips
  $TASK_HEALTH   $HEALTH_CADENCE_LABEL   [model: $HEALTH_MODEL]   -> vault-lint (obsidian-triage:vault-lint)
  No-model steps inside them, one log line each:
    [nightly-feeds]    before the harvest: feed pull, at most $FEED_CAP new clips per feed
    [nightly-threads]  before the harvest: missing X threads, at most $THREAD_LIMIT clips, none started after $THREAD_BUDGET_S s
    [nightly-promote]  after the synthesis: subject promotion, at most $PROMOTE_LIMIT pages
    [nightly-actions]  after the promotion: daily-note actions, at most $ACTIONS_LIMIT
  Vault: $VAULT
  Runner .sh: $BAT_DIR

  Sessions launch as bounded interactive claude runs (stdin from
  /dev/null) in the vault directory. Disarm anytime with:
      bash scripts/luna/pipeline-cadence.sh disarm
================================================================
EOF
    macos_fda_warn_if_needed "$VAULT"
}

case "$SUBCMD" in
    arm)    cmd_arm ;;
    status) cmd_status ;;
    disarm) cmd_disarm ;;
esac
