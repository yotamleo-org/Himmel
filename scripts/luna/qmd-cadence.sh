#!/usr/bin/env bash
# qmd-cadence.sh — arm/status/disarm the recurring qmd reindex cadence
#
# WHY: the qmd index goes stale SILENTLY. In one incident the luna
# collection sat five days stale (lastUpdated 2026-06-22, needsEmbedding 0) while
# notes written that week were simply not searchable — every qmd-backed workflow
# answered off a stale index and nothing signalled it. scripts/luna/qmd-reindex.sh
# is the RUNNER that refreshes it (`qmd update` + `qmd embed` + a completeness
# assert); what was missing is the scheduler. This is that layer: one daily
# OS-scheduler task that fires the runner off-peak.
#
# DESIGN: modelled on the sibling graphmap-cadence.sh, NOT on
# pipeline-cadence.sh. pipeline-cadence fires interactive `claude "<prompt>" < NUL`
# bounded sessions, each wired with a --settings auto-approve fragment. THIS
# scheduler fires a DETERMINISTIC SCRIPT — `bash <himmel>/scripts/luna/
# qmd-reindex.sh --qmd-bin <qmd>` — so it has NO claude SESSION, NO NUL-stdin, NO
# settings fragment and NO auto-approve hook. `qmd update` / `qmd embed` are plain
# CLI calls, so the deterministic shape is the correct precedent.
#
# Headless-claude billing does NOT apply here, not even indirectly.
# The graphmap sibling carries that caveat because its graphify backend shells the
# `claude` CLI underneath; nothing in the qmd path invokes claude at all. That says
# nothing about the network: the embed step uses the machine's CONFIGURED embed
# model, which may be remote (the station runs openai:qwen/qwen3-embedding-8b on
# OpenRouter). Read it with `bash scripts/luna/qmd-embed-model.sh check`; egress is
# governed by the egress matrix (docs/internals/qmd-embed-model.md).
#
# TWO tasks are registered:
#   HIMMEL-Qmd-Reindex   daily (default 05:00 local): qmd-reindex.sh --qmd-bin <qmd>
#   HIMMEL-Qmd-Mirror    hourly: `jira mirror`, quiet while there is no mirror
#
# WHY 05:00 LOCAL: it lands AFTER the whole pipeline-cadence chain has finished
# writing to the vault (HIMMEL-Pipeline-Harvest 02:00, -Synthesize 03:00,
# -Health 04:00), so the reindex actually picks up what those workers just wrote
# instead of racing them — a reindex scheduled before them would index the
# previous day's vault. It is also clear of the graphmap slots (13:00 / 13:20)
# and the 17:00 codex orphan sweep. Cost basis for daily: a full refresh
# measured 2026-07-25 ran in 16s (update) + 24s (embed) — daily is cheap, and
# daily is what bounds the observed five-day staleness to under 24h.
#
# WHY THE qmd BINARY IS PINNED AT ARM TIME: cron fires with a MINIMAL
# PATH that does not carry the bun bin dir where qmd installs (~/.bun/bin here).
# Resolving it HERE, at arm time, is what makes the failure visible — otherwise
# the arm "succeeds" and every unattended fire dies in a log nobody reads. The
# resolved ABSOLUTE invocation is passed to the runner as --qmd-bin (+ --qmd-js).
# Unlike the graphmap sibling (which must PATH-prepend, because graphify spawns
# `claude` itself), we invoke qmd directly, so passing the path is both simpler
# and stricter.
#
# HOW it is resolved, and why that matters: via
# scripts/lib/qmd-bin.sh's qmd_pinned_invocation, NOT a bare `command -v qmd`.
# The bare lookup finds the broken Claude-plugin stub
# (~/.claude/plugins/cache/qmd/qmd/<v>/bin/qmd) that shadows the bun shim on Git
# Bash $PATH inside a Claude Code session — which is exactly where an operator
# arms this from — and bakes THAT into the runner, so every fire dies with
# `Module not found "...plugins/cache/qmd/.../dist/cli/qmd.js"`. The shared
# resolver prefers the bun-served install, whose canonical invocation is
# `bun <…/dist/cli/qmd.js>`: TWO tokens, neither of them a `qmd` executable —
# which is why the runner grew a --qmd-js flag rather than the pin being
# squeezed into one path. (qmd_cmd itself is NOT usable here: it INVOKES, and a
# cadence needs a pinnable absolute invocation.)
#
# And the pin is LIVENESS-checked, not existence-checked: the resolved
# invocation is actually RUN once (`collection list`, which opens the index —
# `--version` does not, so it passes on an install whose better-sqlite3 binding
# is broken) and must exit 0 before it is written into a runner. An
# existence-only test passes on the broken stub, which is the whole failure
# class this closes.
#
# WITH --hourly the SAME single task fires every hour instead of
# once daily: the cron line is `MM * * * *`
# instead of `MM HH * * *`, using --time's minute as the fixed :MM past every
# hour — --time's hour is then irrelevant for scheduling, but the flag still
# validates as a full HH:MM so one flag serves both cadences.
#
# OPERATOR FLIP: this NEVER auto-arms. `arm` registers the task only when
# explicitly invoked, exactly like graphmap-cadence — arming is the operator's
# decision, not a side effect of installing the harness.
#
# Usage:
#   bash scripts/luna/qmd-cadence.sh arm [--time HH:MM] [--force] [--dry-run]
#   bash scripts/luna/qmd-cadence.sh status
#   bash scripts/luna/qmd-cadence.sh disarm [--dry-run]
#
# Test seams (used by test-qmd-cadence.sh):
#   QMD_CADENCE_CRONTAB   — command invoked instead of `crontab`
#   QMD_CADENCE_BAT_DIR   — where the persistent runner (.sh) lives
#
# Exit codes (mirrors graphmap-cadence.sh / pipeline-cadence.sh):
#   0  done (armed / status printed / disarmed / dry-run)
#   1  usage / input error
#   2  env unusable (no crontab; unsupported platform; runner or qmd
#      missing; query tool errored)
#   3  dedup block — a HIMMEL-Qmd-* task is already armed; use --force
#   4  scheduler invocation failed (crontab rewrite)
set -euo pipefail

TASK_PREFIX="HIMMEL-Qmd-"
TASK_REINDEX="${TASK_PREFIX}Reindex"
TASK_MIRROR="${TASK_PREFIX}Mirror"
CRONTAB_BIN="${QMD_CADENCE_CRONTAB:-crontab}"

resolve_user_home() {
    printf '%s' "${HOME:-/tmp}"
}

BAT_DIR="${QMD_CADENCE_BAT_DIR:-$(resolve_user_home)/.claude/qmd-cadence}"

HIMMEL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
REINDEX_SCRIPT="$HIMMEL_ROOT/scripts/luna/qmd-reindex.sh"
RUNNER_SCRIPT="$REINDEX_SCRIPT"

# shellcheck source=../lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/qmd-bin.sh"

# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/cadence-format.sh"

# shellcheck source=../lib/macos-fda-warning.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/macos-fda-warning.sh"

REINDEX_TIME="05:00"
FORCE=0
DRY_RUN=0
HOURLY=0
EVERY_HOURS=0

QMD_BIN=""
QMD_JS=""

usage() {
    cat <<'EOF'
Usage: qmd-cadence.sh <arm|status|disarm> [flags]

Arm the OS scheduler with the recurring qmd reindex cadence:
one daily `qmd update` + `qmd embed` + completeness assert over ALL
configured collections, fired as a DETERMINISTIC script
(bash qmd-reindex.sh ...) — NO claude session. A second, hourly task keeps the
Jira mirror current (`jira mirror`) and stays quiet while there is no mirror.

Subcommands:
  arm      Register both tasks. Dedup-guarded: refuses (rc=3) if a
           HIMMEL-Qmd-* task already exists; --force replaces.
  status   Show whether the cadence is armed (+ next run time + run log).
  disarm   Remove both tasks (idempotent; rc=0 if nothing was armed).

Flags (arm only, except --dry-run):
  --time <HH:MM>  Anchor time, 24h local (default 05:00). Daily cadence
                  (the default): fires once, at this time, every day. With
                  --hourly, only the minute is used — it becomes the fixed
                  :MM the hourly cadence fires past every hour.
  --hourly        Fire hourly instead of once daily (an hourly crontab
                  line `MM * * * *`).
  --every-hours N Fire every N hours (N divides 24; cron only). Each fire is
                  incremental (`qmd-reindex.sh --no-cleanup`) except the one
                  at --time's hour, the full run with cleanup. Not with
                  --hourly.
  --force         Replace an existing HIMMEL-Qmd-* task
  --dry-run       Print what would happen, touch nothing
                  (honored by arm AND disarm)

WHY 05:00 local: it runs AFTER the pipeline-cadence workers that WRITE to the
vault (Harvest 02:00, Synthesize 03:00, Health 04:00), so the reindex picks
up what they wrote rather than racing them; and it is clear of the graphmap
slots (13:00/13:20). A full refresh measured 16s + 24s, so daily is cheap.

Collection scope is ALL configured collections — `qmd update` / `qmd embed`
default to everything and take -c only to narrow, so nothing is hardcoded
here and a collection added later needs no edit.

This never auto-arms: arming is an explicit operator flip, and disarm is
always available:
    bash scripts/luna/qmd-cadence.sh disarm
EOF
}

SUBCMD="${1:-}"
if [ -z "$SUBCMD" ]; then
    echo "ERR qmd-cadence: subcommand required (arm|status|disarm)" >&2
    usage >&2
    exit 1
fi
shift
case "$SUBCMD" in
    arm|status|disarm) ;;
    -h|--help) usage; exit 0 ;;
    *)
        echo "ERR qmd-cadence: unknown subcommand: $SUBCMD" >&2
        usage >&2
        exit 1
        ;;
esac

while [ $# -gt 0 ]; do
    case "$1" in
        --time)
            if [ $# -lt 2 ]; then
                echo "ERR qmd-cadence: --time requires a value (HH:MM)" >&2
                usage >&2
                exit 1
            fi
            REINDEX_TIME="$2"; shift 2 ;;
        --time=*)   REINDEX_TIME="${1#--time=}"; shift ;;
        --hourly)   HOURLY=1; shift ;;
        --every-hours)
            if [ $# -lt 2 ]; then
                echo "ERR qmd-cadence: --every-hours requires a value (hours, divides 24)" >&2
                usage >&2
                exit 1
            fi
            EVERY_HOURS="$2"; shift 2 ;;
        --every-hours=*) EVERY_HOURS="${1#--every-hours=}"; shift ;;
        --force)   FORCE=1; shift ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)
            echo "ERR qmd-cadence: unknown arg: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

RUNNER_DESC="qmd update + qmd embed"
RUNNER_NAME=$(basename "$RUNNER_SCRIPT")
CADENCE_DESC="daily $REINDEX_TIME"
if [ "$HOURLY" -eq 1 ]; then
    CADENCE_DESC="hourly, :${REINDEX_TIME#*:} past the hour"
fi
case "$EVERY_HOURS" in
    0) ;;
    1|2|3|4|6|8|12)
        if [ "$HOURLY" -eq 1 ]; then
            echo "ERR qmd-cadence: --every-hours and --hourly are mutually exclusive" >&2
            exit 1
        fi
        CADENCE_DESC="every $EVERY_HOURS h, :${REINDEX_TIME#*:} past the hour (full run at ${REINDEX_TIME%:*}:${REINDEX_TIME#*:})"
        ;;
    *)
        echo "ERR qmd-cadence: --every-hours must be one of 1 2 3 4 6 8 12 (divides 24), got: $EVERY_HOURS" >&2
        exit 1
        ;;
esac

case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    linux*|Linux*)               PLATFORM=linux ;;
    darwin*|Darwin*)             PLATFORM=macos ;;
    *)                           PLATFORM=unknown ;;
esac
case "$PLATFORM" in
    linux|macos)
        command -v "$CRONTAB_BIN" >/dev/null 2>&1 || {
            echo "ERR qmd-cadence: '$CRONTAB_BIN' not on PATH (required on $PLATFORM)" >&2
            exit 2
        }
        ;;
    *)
        echo "ERR qmd-cadence: unsupported platform (OSTYPE=${OSTYPE:-})" >&2
        echo "    Supported: Linux/macOS (crontab)" >&2
        exit 2
        ;;
esac

task_summary() {
    case "$1" in
        "$TASK_REINDEX") printf ' -> qmd-reindex (update + embed, all collections, daily)' ;;
        "$TASK_MIRROR") printf ' -> jira mirror (incremental, hourly)' ;;
    esac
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
        mtime=$(date -r "$log.prev" '+%Y-%m-%d %H:%M' 2>/dev/null \
            || stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$log.prev" 2>/dev/null \
            || echo '?')
        last=$(tail -n 1 "$log.prev" 2>/dev/null | tr -d '\r' || true)
        echo "  prev log   $log.prev (last write: $mtime)"
        if [ -n "$last" ]; then
            echo "             last line: $last"
        fi
    fi
}

validate_arm_inputs() {
    if ! [[ "$REINDEX_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
        echo "ERR qmd-cadence: --time must be HH:MM (24h), got: $REINDEX_TIME" >&2
        exit 1
    fi
    if [ ! -f "$RUNNER_SCRIPT" ]; then
        echo "ERR qmd-cadence: runner not found at $RUNNER_SCRIPT" >&2
        exit 2
    fi
    local _resolved
    if ! _resolved=$(qmd_pinned_invocation 2>/dev/null); then
        {
            echo "ERR qmd-cadence: no usable qmd found at arm time, but the cadence runs it at fire time."
            echo "    The scheduler fires with a minimal PATH, so this must resolve HERE — arming now"
            echo "    would produce a cadence that fails on every fire. Install qmd (or put it on PATH)"
            echo "    and re-arm."
        } >&2
        exit 2
    fi
    QMD_BIN=$(printf '%s\n' "$_resolved" | sed -n '1p')
    QMD_JS=$(printf '%s\n' "$_resolved" | sed -n '2p')
    case "$QMD_BIN" in
        /*) : ;;
        *)
            echo "ERR qmd-cadence: 'qmd' resolved to a non-absolute path ('$QMD_BIN') — a shell function/alias or a relative PATH entry cannot be pinned into a scheduled runner. Install qmd on PATH as a real executable and re-arm." >&2
            exit 2 ;;
    esac
    if [ ! -f "$QMD_BIN" ] || [ ! -x "$QMD_BIN" ]; then
        echo "ERR qmd-cadence: 'qmd' resolved to '$QMD_BIN', which is not an executable file — refusing to pin it into a scheduled runner." >&2
        exit 2
    fi
    if [ -n "$QMD_JS" ]; then
        case "$QMD_JS" in
            /*|[A-Za-z]:[/\\]*) : ;;
            *)
                echo "ERR qmd-cadence: qmd script path resolved non-absolute ('$QMD_JS') — cannot be pinned into a scheduled runner." >&2
                exit 2 ;;
        esac
        if [ ! -f "$QMD_JS" ]; then
            echo "ERR qmd-cadence: qmd script path '$QMD_JS' is not a file — refusing to pin it into a scheduled runner." >&2
            exit 2
        fi
    fi

    local probe_out probe_rc=0 probe_timeout="${QMD_PROBE_TIMEOUT_SECS:-60}"
    local probe_cmd=("$QMD_BIN")
    [ -n "$QMD_JS" ] && probe_cmd+=("$QMD_JS")
    probe_out=$(qmd_bounded "$probe_timeout" "${probe_cmd[@]}" collection list 2>&1) || probe_rc=$?
    if [ "$probe_rc" -ne 0 ]; then
        {
            case "$probe_rc" in
                124|137)
                    echo "ERR qmd-cadence: the resolved qmd HUNG (no answer in ${probe_timeout}s) — refusing to arm a cadence that would stall on every fire."
                    echo "    A hung probe usually means the index is locked by another qmd process"
                    echo "    (a resident 'qmd mcp' daemon, or a reindex still running)."
                    echo "    Raise the bound with QMD_PROBE_TIMEOUT_SECS if this machine is just slow."
                    ;;
                10)
                    echo "ERR qmd-cadence: the resolved qmd REFUSED the probe (rc=10: a maintenance marker is active or egress policy denied it; see the probe output below) — not arming."
                    ;;
                *)
                    echo "ERR qmd-cadence: the resolved qmd is NOT USABLE (rc=$probe_rc) — refusing to arm a cadence that would fail on every fire."
                    ;;
            esac
            echo "    invocation: $(qmd_invocation_desc)"
            echo "    probe:      <invocation> collection list"
            printf '%s\n' "$probe_out" | sed 's/^/    /'
            echo "    A qmd that exists but errors here is the whole point of this check: an"
            echo "    existence-only test passes on the broken Claude-plugin stub. Fix the install"
            echo "    (bash scripts/lib/qmd-bin.sh install) and re-arm."
        } >&2
        exit 2
    fi
}

qmd_invocation_desc() { qmd_bin_desc; }

CRON_RUNNER="$BAT_DIR/qmd-reindex.sh"
MIRROR_RUNNER="$BAT_DIR/qmd-mirror.sh"

cron_escape() {
    if printf '%s' "$1" | grep -qP '[[:cntrl:]]' 2>/dev/null \
       || printf '%s' "$1" | LC_ALL=C grep -q $'[\x01-\x1f\x7f]'; then
        echo "ERR qmd-cadence: cron_escape: argument contains control characters — rejected" >&2
        return 2
    fi
    local s
    s=$(printf '%q' "$1")
    printf '%s' "${s//%/\\%}"
}

CRON_TAB=""
cron_read() {
    local err_file rc
    err_file=$(mktemp -t qmd-cadence.err.XXXXXX)
    set +e
    CRON_TAB=$(LC_ALL=C "$CRONTAB_BIN" -l 2>"$err_file")
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 1 ] && { [ ! -s "$err_file" ] || grep -qi 'no crontab' "$err_file"; }; then
            CRON_TAB=""
        else
            echo "ERR qmd-cadence: crontab -l failed (rc=$rc) — refusing to treat as empty crontab:" >&2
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
    err_file=$(mktemp -t qmd-cadence.err.XXXXXX)
    if ! "$CRONTAB_BIN" - < "$tab_file" 2>"$err_file"; then
        echo "ERR qmd-cadence: crontab install failed:" >&2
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

# shellcheck disable=SC2016  # single-quoted $log/$(date)/_rc are emitted literally for the runner's own /bin/sh
emit_runner() {
    local name="$1" payload="$2" q_log="$3" q_himmel="$4" flow="$5"
    printf '#!/bin/sh\n'
    printf '# %s runner — generated by qmd-cadence.sh arm\n' "$name"
    printf '# %s %s\n' "$CADENCE_FORMAT_MARKER" "$CADENCE_RUNNER_FORMAT_VERSION"
    printf 'log=%s\n' "$q_log"
    printf 'lock="$log.lock"\n'
    # prim-ok: generated POSIX sh must skip live owners and report stale ones; with_lock requires bash and waits.
    printf 'if ! mkdir "$lock" 2>/dev/null; then\n'
    printf '    _prev=$(cat "$lock/pid" 2>/dev/null || echo "")\n'
    printf '    if [ -z "$_prev" ]; then\n'
    printf '        sleep 1\n'
    printf '        _prev=$(cat "$lock/pid" 2>/dev/null || echo "")\n'
    printf '    fi\n'
    printf '    if [ -n "$_prev" ] && kill -0 "$_prev" 2>/dev/null; then\n'
    printf '        echo "[skipped $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\''): pid $_prev still running]" >> "$log" 2>&1\n'
    printf '        exit 0\n'
    printf '    fi\n'
    printf '    echo "[BLOCKED $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\''): stale lock $lock (owner ${_prev:-unknown} is gone); this run did NOT fire. Remove that directory to resume the cadence.]" >> "$log" 2>&1\n'
    printf '    exit 75\n'
    printf 'fi\n'
    printf 'trap '\''rm -f "$lock/pid" 2>/dev/null; rmdir "$lock" 2>/dev/null'\'' EXIT\n'
    printf 'if ! echo $$ > "$lock/pid" 2>/dev/null; then\n'
    printf '    echo "[BLOCKED $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\''): could not write $lock/pid (read-only or full?); refusing to run un-stamped]" >> "$log" 2>&1\n'
    printf '    exit 75\n'
    printf 'fi\n'
    printf 'if [ -f "$log" ]; then\n'
    printf '    mv -f "$log" "$log.prev" || echo "[rotation failed: mv $log -> $log.prev]" >> "$log" 2>&1\n'
    printf 'fi\n'
    printf '{\n'
    printf '    echo "[fired $(date '\''+%%Y-%%m-%%d %%H:%%M:%%S'\'')]"\n'
    printf '    cd %s || exit 1\n' "$q_himmel"
    cadence_posix_worker_start "$(printf '%q' "$HIMMEL_ROOT/scripts/lib/flow-run-ledger.sh")" "$flow" "$name"
    printf '    _rc=0; %s || _rc=$?\n' "$payload"
    cadence_posix_worker_end "$(printf '%q' "$HIMMEL_ROOT/scripts/lib/flow-run-ledger.sh")" \
        "$(printf '%q' "$HIMMEL_ROOT/scripts/luna/cadence-alert.sh")" "$flow"
    printf '    if [ "$_rc" = 0 ]; then bash %q write %s 0 ok || true; else bash %q write %s "$_rc" failed "rc-$_rc" || true; fi\n' \
        "$HIMMEL_ROOT/scripts/lib/job-status.sh" "$flow" "$HIMMEL_ROOT/scripts/lib/job-status.sh" "$flow"
    printf '    echo "[exit rc=$_rc]"\n'
    printf '} >> "$log" 2>&1\n'
    printf 'exit "$_rc"\n'
}

status_task() {
    local task="$1" log="$2" entry sched n_entries dup=""
    entry=$(printf '%s\n' "$CRON_TAB" | grep -F "# $task" | head -1 || true)
    if [ -n "$entry" ]; then
        sched=$(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}')
        n_entries=$(printf '%s\n' "$CRON_TAB" | grep -cF "# $task" || true)
        [ "$n_entries" -gt 1 ] && dup=" [DUPLICATE: $n_entries cron entries]"
        echo "ARMED      $task (cron: $sched)$dup$(task_summary "$task")"
    else
        echo "not armed  $task$(task_summary "$task")"
    fi
    status_log "$log"
}

cmd_status() {
    cron_read
    echo "qmd-cadence status:"
    status_task "$TASK_REINDEX" "$BAT_DIR/qmd-reindex.log"
    status_task "$TASK_MIRROR" "$BAT_DIR/qmd-mirror.log"
}

cmd_disarm() {
    cron_read
    local existing
    existing=$(cron_existing)
    if [ -z "$existing" ]; then
        if [ "$DRY_RUN" -eq 0 ]; then
            rm -f "$CRON_RUNNER" "$MIRROR_RUNNER"
        fi
        echo "qmd-cadence: nothing armed — disarm is a no-op"
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        local line
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            echo "DRY qmd-cadence: would remove crontab entry: $line"
        done <<< "$existing"
        echo "DRY qmd-cadence: no changes made"
        return 0
    fi
    local newtab
    newtab=$(mktemp -t qmd-cadence.cron.XXXXXX)
    printf '%s\n' "$CRON_TAB" | grep -vF "$TASK_PREFIX" > "$newtab" || true
    cron_install "$newtab" || exit 4
    rm -f "$CRON_RUNNER" "$MIRROR_RUNNER"
    echo "qmd-cadence: cadence disarmed"
}

cmd_arm() {
    validate_arm_inputs

    local bash_bin
    if ! bash_bin=$(command -v bash 2>/dev/null); then
        echo "ERR qmd-cadence: 'bash' not on PATH at arm time" >&2
        exit 2
    fi

    cron_read
    local existing
    existing=$(cron_existing)
    if [ -n "$existing" ]; then
        if [ "$FORCE" -eq 1 ]; then
            echo "qmd-cadence: --force set; replacing existing cadence entry:" >&2
            local line
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                if [ "$DRY_RUN" -eq 0 ]; then
                    echo "  $line" >&2
                else
                    echo "DRY qmd-cadence: would remove crontab entry: $line"
                fi
            done <<< "$existing"
        else
            {
                echo "ERR qmd-cadence: HIMMEL-Qmd-* crontab entr(ies) already armed:"
                printf '%s\n' "$existing" | sed 's/^/    /'
                echo ""
                echo "Dedup safeguard — re-run with --force to replace, or inspect with:"
                echo "    bash scripts/luna/qmd-cadence.sh status"
            } >&2
            exit 3
        fi
    fi

    local q_bash q_script q_qmd q_himmel q_log q_qmd_js=""
    q_bash=$(printf '%q' "$bash_bin")
    q_script=$(printf '%q' "$RUNNER_SCRIPT")
    q_qmd=$(printf '%q' "$QMD_BIN")
    q_himmel=$(printf '%q' "$HIMMEL_ROOT")
    q_log=$(printf '%q' "$BAT_DIR/qmd-reindex.log")
    [ -n "$QMD_JS" ] && q_qmd_js=$(printf '%q' "$QMD_JS")

    local payload base
    base="$q_bash $q_script --qmd-bin $q_qmd"
    [ -n "$q_qmd_js" ] && base="$base --qmd-js $q_qmd_js"
    payload="$base"
    local hh mm
    hh="${REINDEX_TIME%:*}"; mm="${REINDEX_TIME#*:}"
    local q_runner entry
    q_runner=$(cron_escape "$CRON_RUNNER")
    if [ "$EVERY_HOURS" -ne 0 ]; then
        entry="$mm $((10#$hh % EVERY_HOURS))-23/$EVERY_HOURS * * * $q_runner # $TASK_REINDEX"
        payload="if [ \"\$(date +%H)\" = $hh ]; then $base; else $base --no-cleanup; fi"
    elif [ "$HOURLY" -eq 1 ]; then
        entry="$mm * * * * $q_runner # $TASK_REINDEX"
    else
        entry="$mm $hh * * * $q_runner # $TASK_REINDEX"
    fi

    local named_fires="" idx idx_payload idx_cfg
    for idx in salus gmail; do
        idx_payload="$base --index $idx"
        if [ "$EVERY_HOURS" -ne 0 ]; then
            idx_payload="if [ \"\$(date +%H)\" = $hh ]; then $idx_payload; else $idx_payload --no-cleanup; fi"
        fi
        # shellcheck disable=SC2016  # expanded by the runner's /bin/sh at fire time
        idx_cfg='"${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/'"$idx"'.yml"'
        named_fires="$named_fires if [ -f $idx_cfg ]; then $idx_payload || { _s=\$?; [ \"\$_m\" -ne 0 ] || _m=\$_s; }; fi;"
    done
    payload="( $payload; _m=\$?;$named_fires exit \"\$_m\" )"

    local node_bin mirror_payload="" mirror_entry="" mirror_banner="not armed (no node on PATH)" q_mirror_log q_node q_cli q_path
    q_mirror_log=$(printf '%q' "$BAT_DIR/qmd-mirror.log")
    if node_bin=$(command -v node 2>/dev/null); then
        q_node=$(printf '%q' "$node_bin")
        q_cli=$(printf '%q' "$HIMMEL_ROOT/scripts/jira/dist/index.js")
        q_path=$(printf '%q' "$PATH")
        # shellcheck disable=SC2016  # $HOME is expanded by the runner's /bin/sh at fire time
        local has_mirror='ls "$HOME"/.himmel/state/jira-mirror/*/.cursor.json >/dev/null 2>&1'
        mirror_payload="( if $has_mirror; then PATH=$q_path $q_node $q_cli mirror; fi )"
        mirror_entry="$mm * * * * $(cron_escape "$MIRROR_RUNNER") # $TASK_MIRROR"
        mirror_banner="hourly, :$mm past the hour -> jira mirror"
    else
        echo "qmd-cadence: node not on PATH; $TASK_MIRROR is not armed" >&2
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY qmd-cadence: would write $CRON_RUNNER:"
        emit_runner "$TASK_REINDEX" "$payload" "$q_log" "$q_himmel" qmd-reindex | sed 's/^/    /'
        echo "DRY qmd-cadence: would add crontab entry:"
        echo "    $entry"
        if [ -n "$mirror_entry" ]; then
            echo "DRY qmd-cadence: would write $MIRROR_RUNNER:"
            emit_runner "$TASK_MIRROR" "$mirror_payload" "$q_mirror_log" "$q_himmel" qmd-mirror | sed 's/^/    /'
            echo "DRY qmd-cadence: would add crontab entry:"
            echo "    $mirror_entry"
        fi
        echo "qmd-cadence: dry-run complete (no changes made)"
        return 0
    fi

    mkdir -p "$BAT_DIR"
    local tmp_runner="$CRON_RUNNER.tmp.$$"
    emit_runner "$TASK_REINDEX" "$payload" "$q_log" "$q_himmel" qmd-reindex > "$tmp_runner"
    chmod +x "$tmp_runner"
    local tmp_mirror="$MIRROR_RUNNER.tmp.$$"
    if [ -n "$mirror_entry" ]; then
        emit_runner "$TASK_MIRROR" "$mirror_payload" "$q_mirror_log" "$q_himmel" qmd-mirror > "$tmp_mirror"
        chmod +x "$tmp_mirror"
    fi

    local newtab
    newtab=$(mktemp -t qmd-cadence.cron.XXXXXX)
    {
        if [ -n "$CRON_TAB" ]; then
            printf '%s\n' "$CRON_TAB" | grep -vF "$TASK_PREFIX" || true
        fi
        printf '%s\n' "$entry"
        [ -z "$mirror_entry" ] || printf '%s\n' "$mirror_entry"
    } > "$newtab"
    if ! cron_install "$newtab"; then
        rm -f "$tmp_runner" "$tmp_mirror"
        echo "    existing runner file left untouched" >&2
        exit 4
    fi
    mv -f "$tmp_runner" "$CRON_RUNNER"  # prim-ok: publish the pre-chmod-ed runner after cron succeeds; atomic_write resets executable permissions.
    cadence_prov_record "$TASK_REINDEX"
    if [ -n "$mirror_entry" ]; then
        mv -f "$tmp_mirror" "$MIRROR_RUNNER"  # prim-ok: same publish as the reindex runner above.
        cadence_prov_record "$TASK_MIRROR"
    else
        rm -f "$MIRROR_RUNNER"
    fi

    cat <<EOF

================================================================
  QMD REINDEX CADENCE ARMED
  $TASK_REINDEX  $CADENCE_DESC  -> $RUNNER_DESC
  $TASK_MIRROR  $mirror_banner
  Scope:  all configured qmd collections, then the salus index
          (qmd --index salus) when ~/.config/qmd/salus.yml exists, then
          the gmail index (qmd --index gmail) when gmail.yml exists
  qmd:  $(qmd_invocation_desc)
  Himmel: $HIMMEL_ROOT
  Runner .sh: $BAT_DIR

  The entry fires bash + $RUNNER_NAME directly (no claude session).
  Disarm anytime:
      bash scripts/luna/qmd-cadence.sh disarm
================================================================
EOF
    macos_fda_warn_if_needed
}

case "$SUBCMD" in
    arm)    cmd_arm ;;
    status) cmd_status ;;
    disarm) cmd_disarm ;;
esac
