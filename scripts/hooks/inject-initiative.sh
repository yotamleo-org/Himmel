#!/usr/bin/env bash
# inject-initiative.sh — SessionStart hook for opt-in initiative mode
#
# Gated by an initiative env var (must be set in the shell that LAUNCHED Claude
# — bypass convention per scripts/hooks/CLAUDE.md; a per-call prefix does NOT
# reach the hook process). When active, the session is given a scoped "drive to
# ship" directive so a normal session proactively advances the work through its
# active workers at natural completion points, without the operator saying "ship
# it" each time.
#
# Worker grammar (single source of truth: scripts/lib/initiative-workers.sh). The
# value is either a master switch (1/true/on/yes/all) or a comma-separated
# subset of the 8-worker vocabulary
# `plan,execute,prcheck,pr,ticket,merge,public,handover` (`plan` is a reserved
# token with no behavior yet). Parsing is case-insensitive, whitespace-tolerant,
# deduped; unknown tokens are ignored; steps always render in canonical order.
# The directive echoes the recognized tokens (`Active steps: …`) so a typo is
# visible.
#
# Profiles (selected by HIMMEL_AFK):
#   - interactive (default): var = HIMMEL_INITIATIVE,     `all` = prcheck,pr,ticket,handover
#   - afk (selector):        var = HIMMEL_INITIATIVE_AFK, `all` = execute,prcheck,pr,ticket,merge,handover
# A set falsy HIMMEL_AFK keeps the interactive profile.
#
# Default: OFF. Exit silently when the env is unset, falsy, or resolves to no
# recognized worker — behaviour then is byte-identical to a session without the
# directive.
#
# This is ADVISORY injected context, not a permission change: it cannot widen
# what the hooks allow. The safety rails still HARD-block (check-cr-marker-on-
# pr-create gates gh pr create; the persistence classifier vetoes reactive
# --amend and settings.json self-edits; the `merge` worker is advisory — branch
# protection still applies; the exfil classifier still blocks public push).
#
# Hook contract (SessionStart):
#   - Reads the SessionStart JSON payload from stdin. Only session_id is
#     consumed (per-session-start dedup below); no other field
#     is read.
#   - Exit 0 with stdout → stdout is injected as additional context.
#   - Non-zero exit → would surface an error; we never block, only ever exit 0.
#
# Double-fire dedup: this script is wired at BOTH user scope
# (~/.claude/settings.json) and project scope (.claude/settings.json), so a
# single SessionStart event fires it twice within seconds, doubling the
# directive. Dedup is keyed on session_id with a ~60s FRESHNESS WINDOW, not a
# once-per-session-id-ever marker: a resume/clear later in the SAME
# session_id fires SessionStart again, and compaction may have dropped the
# directive from context by then, so that later fire must still re-inject. A
# marker younger than the window means "this is the duplicate of the two
# near-simultaneous registrations for the same session-start event" (stay
# silent); a marker older than the window means "this is a later, distinct
# session-start event" (refresh + re-inject). See the marker/mkdir block
# below for the atomicity + timestamp-freshness mechanics. Missing or
# unparseable session_id skips dedup entirely and always injects (fail-open
# — this hook must never suppress its own output on its own bugs).
#
# Wiring (in .claude/settings.json):
#   {
#     "hooks": {
#       "SessionStart": [
#         { "hooks": [ { "type": "command",
#                        "command": "bash $CLAUDE_PROJECT_DIR/scripts/hooks/inject-initiative.sh"
#                      } ] }
#       ]
#     }
#   }

set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "inject-initiative.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

trap 'exit 0' ERR

_ii_payload=""
if [ -t 0 ]; then
    :
else
    _ii_payload=$(cat 2>/dev/null) || true
fi

_ii_root="${HIMMEL_REPO:-}"
if [ -z "$_ii_root" ]; then
    _ii_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel 2>/dev/null) || _ii_root=""
fi
if [ -n "$_ii_root" ]; then
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/load-dotenv.sh"
    load_dotenv --root "$_ii_root" HIMMEL_INITIATIVE HIMMEL_AFK HIMMEL_INITIATIVE_AFK || true
fi

# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/../lib/initiative-workers.sh"

active=$(resolve_workers_env)
[ -n "$active" ] || exit 0

_ii_extract_session_id() {
    local input="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -r '.session_id // empty' <<<"$input" 2>/dev/null
        return
    fi
    echo "$input" | grep -oP '"session_id"\s*:\s*"(\\.|[^"\\])*"' \
        | head -1 \
        | sed -E 's/^"session_id"\s*:\s*"(.*)"$/\1/' \
        | sed 's/\\"/"/g'
}

_ii_sid=$(_ii_extract_session_id "$_ii_payload" || true)
_ii_sid_safe=$(printf '%s' "$_ii_sid" | tr -c 'A-Za-z0-9._-' '-')

if [ -n "$_ii_sid_safe" ]; then
    _ii_window=60
    _ii_now=$(date +%s)
    _ii_tlib="$(dirname "${BASH_SOURCE[0]}")/../lib/himmel-tmp.sh"
    if [ -z "${TMPDIR:-}" ] && [ -r "$_ii_tlib" ]; then
        # shellcheck source=/dev/null
        TMPDIR="$(. "$_ii_tlib" && _root="$(himmel_tmp_root)" && umask 077 && mkdir -p "$_root" && printf '%s\n' "$_root")" || TMPDIR=""
    fi
    _ii_marker_dir="${TMPDIR:-/tmp}/himmel-inject-initiative-${_ii_sid_safe}"
    _ii_ts_file="$_ii_marker_dir/ts"

    if mkdir "$_ii_marker_dir" 2>/dev/null; then
        printf '%s\n' "$_ii_now" >"$_ii_ts_file" 2>/dev/null || true
    else
        _ii_ts=$(head -1 "$_ii_ts_file" 2>/dev/null || true)
        case "$_ii_ts" in
            ''|*[!0-9]*)
                sleep 1
                _ii_ts=$(head -1 "$_ii_ts_file" 2>/dev/null || true)
                ;;
        esac
        case "$_ii_ts" in
            ''|*[!0-9]*)
                printf '%s\n' "$_ii_now" >"$_ii_ts_file" 2>/dev/null || true
                ;;
            *)
                _ii_age=$(( _ii_now - _ii_ts ))
                if [ "$_ii_age" -ge 0 ] && [ "$_ii_age" -lt "$_ii_window" ]; then
                    exit 0
                fi
                printf '%s\n' "$_ii_now" >"$_ii_ts_file" 2>/dev/null || true
                ;;
        esac
    fi
fi

if il_afk_active; then
    _var="HIMMEL_INITIATIVE_AFK"
else
    _var="HIMMEL_INITIATIVE"
fi

has_worker() { case " $active " in *" $1 "*) return 0;; *) return 1;; esac; }

_steps_csv=$(printf '%s' "$active" | tr ' ' ',')

_ii_rb_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || _ii_rb_dir=""
if [ -n "$_ii_rb_dir" ]; then
    _ii_runbook="$_ii_rb_dir/initiative-runbook.md"
elif [ -n "$_ii_root" ]; then
    _ii_runbook="$_ii_root/scripts/hooks/initiative-runbook.md"
else
    _ii_runbook="scripts/hooks/initiative-runbook.md"
fi
printf '<system-reminder>\n%s is active. Active steps: %s\n' "$_var" "$_steps_csv"
printf 'At a completion point (work finished AND verified), run them unasked.\n'
printf 'Step bodies (read then; or now if handover-resumed): %s\n' "$_ii_runbook"
has_worker merge || printf 'Do NOT merge.\n'
printf 'This directive does NOT relax any safety rail.\n'
printf '</system-reminder>\n'

exit 0
