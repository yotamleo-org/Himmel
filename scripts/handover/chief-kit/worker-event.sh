#!/usr/bin/env bash
# scripts/handover/chief-kit/worker-event.sh - route one worker message to the
# one-shot that handles it, or say ESCALATE.
# Platform guard: Linux bash 3.2+ (wrap-merged.sh needs flock + jq).
set -uo pipefail

show_help() {
    cat <<'EOF'
worker-event.sh — route one worker message to its handler or escalate.

Usage:
  worker-event.sh --doc <chief-doc> --fleet <manifest> <message-file | ->
  worker-event.sh -h | --help

Options:
  --doc <path>      Chief handover document
  --fleet <path>    Fleet manifest file
  <message-file>    File containing the worker message, or "-" for stdin
  -h, --help        Show this help and exit

Routing:
  MERGED / WRAPPED  -> wrap-merged.sh (--doc, --fleet, worker doc, optional --pr).
    A WRAPPED line that mentions deferred, follow-up or residual with no ticket
    key or "no-ticket: <reason>" escalates (unfiled-residual) before wrapping.
    A WRAPPED worker with no PR in its doc or a sibling doc (or from a series "from" doc, or
    whose PR wrap-merged finds still OPEN) closes via close-wrapped-worker.sh.
    A WRAPPED message naming a proof handoff is checked via proof-validate.py.
  READY -> escalates marker-READY: the chief reads the change and rules.
  HALTED -> escalates halted-closable when the doc ends on a terminal tail
    (WRAPPED, or another one with a free queue lock), else marker-HALTED (or
    HANDLED noop if closed and no longer listed).
  Other markers escalate (marker-<X>).

When stacked_series is on, series-ledger.py routes "from" WRAPPED events to
close-wrapped-worker.sh. After a
handled wrap/close with a merged PR, station-sync.sh --pr runs detached; on
other wakes while station state is BEHIND:<components>, station-sync.sh --heal
runs detached on exit. After wrap/close, live-state.sh <doc> updates the doc.
Already-closed WRAPPED workers return HANDLED noop (unlisted) or HANDLED
closed-already (listed, lock free, session gone; also after a step timeout).

Output:
  HANDLED <kind> <label>[ ...]   (rc 0)
  ESCALATE <reason>              (rc 10)

Environment:
  LE_STEP_BOUND  Seconds for wrap and close together (default 200). Keep it well
                 below the waiter's 240 seconds (a stuck step gets 5 more), so
                 the verdict is still printed. Without a timeout program
                 (GNU timeout) there is no limit.

Exit codes:
  0   handled
  1   failed to load required library
  2   usage, help, or unreadable message file
  10  escalated to the chief
EOF
}

if [ "$#" -eq 1 ]; then
    case "$1" in
        -h|--help) show_help; exit 2 ;;
    esac
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/handover/residual-lines.sh
. "$HERE/../residual-lines.sh" || { echo "worker-event: cannot load $HERE/../residual-lines.sh" >&2; exit 1; }
# shellcheck source=scripts/lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
if [ -n "${LE_WRAP:-}" ]; then WRAP=("$LE_WRAP"); else WRAP=(bash "$HERE/wrap-merged.sh"); fi
if [ -n "${LE_CLOSE:-}" ]; then CLOSE=("$LE_CLOSE"); else CLOSE=(bash "$HERE/../close-wrapped-worker.sh"); fi
if [ -n "${LE_STATION:-}" ]; then STATION=("$LE_STATION"); else STATION=(bash "$HERE/station-sync.sh"); fi
if [ -n "${LE_LIVE:-}" ]; then LIVE=("$LE_LIVE"); else LIVE=(bash "$HERE/live-state.sh"); fi
if [ -n "${LE_LIST:-}" ]; then LIST=("$LE_LIST"); else LIST=(bash "$HERE/fleet-manifest.sh" list); fi
if [ -n "${LE_LOCK:-}" ]; then LOCK=("$LE_LOCK"); else LOCK=(bash "$HERE/../queue-lock.sh"); fi
# shellcheck disable=SC2016
if [ -n "${LE_SESSIONS:-}" ]; then SESSIONS=("$LE_SESSIONS"); else SESSIONS=(bash -c '. "$1/../../lanes/lib/claude-sessions.sh" && claude_sessions' _ "$HERE"); fi
stacked_series_state() { ( . "$HERE/../../lib/flags.sh" && himmel_flag stacked_series ) >/dev/null 2>&1; }

# shellcheck source=scripts/lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh" || exit 1
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
STEP_BOUND="${LE_STEP_BOUND:-200}"
STEP_T0=$SECONDS
bounded() { local left=$((STEP_BOUND - (SECONDS - STEP_T0))); [ "$left" -ge 1 ] || left=1; ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 "$left"} "$@"; }
worker_closed() {
    local lock_state=held wstem wsess
    [ -r "$worker" ] || return 1
    "${LOCK[@]}" status "$worker" >/dev/null 2>&1 && lock_state=free
    [ "$lock_state" = free ] || return 1
    worker_terminal_tail "$(results_tail "$worker")" "$lock_state" || return 1
    wstem="${worker##*/}"; wstem="${wstem%.md}"
    wsess="$("${SESSIONS[@]}")" || return 1
    ! printf '%s\n' "$wsess" | awk -F'\t' -v s="$wstem" '$2 == s { f = 1 } END { exit !f }'
}

usage() { echo "usage: worker-event.sh --doc <chief doc> --fleet <manifest> <message-file | ->" >&2; exit 2; }
escalate() { if [ -n "${halted:-}" ] && [ "${1%% *}" != halted-closable ]; then echo "ESCALATE marker-HALTED"; else echo "ESCALATE $1"; fi; exit 10; }
results_tail() {
    awk '/^## Results( |$)/ { seen = 1; r = 1; next } /^## / { r = seen && ($0 ~ /^## (Chief|Console) Rulings( |$)/); next } r && match($0, /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-BANK|PARKED-USAGE|RESUMED)([^A-Za-z0-9_]|$)/) { m = substr($0, RSTART, RLENGTH); sub(/^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?/, "", m); sub(/[^A-Za-z0-9_]$/, "", m); last = m } END { print last }' <(worker_doc_lines "$1")
}
listed_doc() {
    local cand
    while IFS= read -r cand; do
        [ -n "$cand" ] || continue
        [ "$(worker_label "$cand")" = "$1" ] && { printf '%s' "$cand"; return 0; }
    done <<EOF
$2
EOF
    return 1
}
successor_docs() {
    local cand
    while IFS= read -r cand; do
        [ -n "$cand" ] || continue
        [[ "$(worker_label "$cand")" =~ ^${1}[a-z]+$ ]] && printf '%s\n' "$cand"
    done <<EOF
$2
EOF
    return 0
}

DOC=""; FLEET=""; MSG=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) show_help; exit 2 ;;
        --doc|--fleet) [ "$#" -ge 2 ] || usage
            case "$1" in --doc) DOC="$2" ;; --fleet) FLEET="$2" ;; esac
            shift 2 ;;
        -) [ -z "$MSG" ] || usage; MSG="-"; shift ;;
        -*) usage ;;
        *) [ -z "$MSG" ] || usage; MSG="$1"; shift ;;
    esac
done
if [ -z "$DOC" ] || [ -z "$FLEET" ] || [ -z "$MSG" ]; then usage; fi

launch_station() {
    local log="$1" scope=()
    shift
    if command -v setsid >/dev/null 2>&1; then
        if ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 5} systemd-run --user --scope --quiet --collect true >/dev/null 2>&1 </dev/null; then
            scope=(systemd-run --user --scope --quiet --collect --slice=app.slice --)
        fi
        setsid ${scope[@]+"${scope[@]}"} "${STATION[@]}" "$@" >>"$log" 2>&1 </dev/null &
    else
        "${STATION[@]}" "$@" >>"$log" 2>&1 </dev/null &
    fi
}

heal_station() {
    [ -z "${station_started:-}" ] || return 0
    local st="${LE_STATION_STATE:-${SS_STATE:-$HOME/.himmel/state/station-sync.state}}" cur hlog
    [ -f "$st" ] || return 0
    cur="$(cat "$st")" || return 0
    case "$cur" in BEHIND:pending|BEHIND:) return 0 ;; BEHIND:*) ;; *) return 0 ;; esac
    hlog="${LE_STATION_LOG:-$HOME/.himmel/state/station-sync.out}"
    mkdir -p "$(dirname "$hlog")" || return 0
    launch_station "$hlog" --heal --bucket "${DOC%/*}" --chief "$(basename "$DOC" .md)"
    return 0
}
trap heal_station EXIT

if [ "$MSG" = "-" ]; then body="$(cat)"; else body="$(cat "$MSG")" || usage; fi  # read-sink-ok: MSG is the message file the caller asks to post
line="$(grep -m1 -E '[^[:space:]]' <<< "$body")" || line=""
line="${line#- }"
while [[ "$line" =~ ^(N[0-9]+[a-z]*|[A-Z]+-[0-9]+)[[:space:]]+ ]]; do line="${line#"${BASH_REMATCH[0]}"}"; done
marker="${line%%[^A-Za-z-]*}"

halted=""
case "$marker" in
    MERGED|WRAPPED) ;;
    HALTED) halted=1 ;;
    *) escalate "marker-${marker:-none}" ;;
esac

if [ "$marker" = WRAPPED ]; then
    mf="$(mktemp "${TMPDIR:-/tmp}/worker-event-msg.XXXXXX")" || escalate "wrap-merged-failed rc=1 mktemp"
    printf '%s\n' "$body" > "$mf"
    unfiled="$(unfiled_residual_mention_lines "$mf")"
    rm -f "$mf"
    if [ -n "$unfiled" ]; then
        escalate "unfiled-residual: $(printf '%s' "$unfiled" | tr '\n' ' ')"
    fi
fi

labels="$(printf '%s\n' "$body" | grep -oE '\<N[0-9]+[a-z]*\>' | sort -u)" || labels=""
if [ -n "$labels" ]; then
    listing="$("${LIST[@]}" "$FLEET" 2>/dev/null)" || listing=""
    if [ "$(printf '%s\n' "$labels" | wc -l)" -ne 1 ]; then
        listed_labels=""
        while IFS= read -r cand_label; do
            if listed_doc "$cand_label" "$listing" >/dev/null || [ -n "$(successor_docs "$cand_label" "$listing")" ]; then
                listed_labels="$listed_labels$cand_label"$'\n'
            fi
        done <<EOF
$labels
EOF
        [ "$(printf '%s' "$listed_labels" | grep -c .)" -eq 1 ] || escalate "ambiguous-label"
        labels="${listed_labels%$'\n'}"
    fi
    label="$labels"
    worker="$(listed_doc "$label" "$listing")" || worker=""
    if [ -z "$worker" ]; then
        succ="$(successor_docs "$label" "$listing")"
        [ "$(printf '%s' "$succ" | grep -c .)" -le 1 ] || escalate "ambiguous-label"
        if [ -n "$succ" ] && grep -qE "(^|[^A-Za-z0-9_])$label WRAPPED, window closed\." "$DOC" 2>/dev/null; then
            escalate "ambiguous-label"
        fi
        worker="$succ"
    fi
    if [ -z "$worker" ] && [ "$marker" = WRAPPED ] && [[ $body =~ proof[[:space:]]+[A-Z]+-[0-9]+ ]]; then
        proof_out=$(printf '%s\n' "$body" | python3 "$HERE/proof-validate.py" --bucket "$(dirname "$FLEET")" --label "$label" --message-stdin 2>&1); proof_rc=$?
        [ "$proof_rc" -eq 0 ] || escalate "proof-handoff-failed $proof_out"
        if [ -n "$proof_out" ]; then echo "HANDLED proof-handoff $label"; exit 0; fi
    fi
    if [ -z "$worker" ] && grep -qE "(^|[^A-Za-z0-9_])$label WRAPPED, window closed\." "$DOC" 2>/dev/null; then
        echo "HANDLED noop $label"; exit 0
    fi
    [ -n "$worker" ] || escalate "not-in-manifest $label"
else
    workers=""
    while IFS= read -r cand; do
        [ -n "$cand" ] || continue
        stem="${cand##*/}"; stem="${stem%.md}"
        [[ $body =~ (^|[^A-Za-z0-9_-])"$stem"([^A-Za-z0-9_-]|$) ]] && workers="$workers$cand"$'\n'
    done <<EOF
$("${LIST[@]}" "$FLEET" 2>/dev/null)
EOF
    [ -n "$workers" ] || escalate "no-label"
    [ "$(printf '%s' "$workers" | wc -l)" -eq 1 ] || escalate "ambiguous-label"
    worker="${workers%$'\n'}"
    stem="${worker##*/}"; stem="${stem%.md}"
    label="$stem"
    [[ $stem =~ -(N[0-9]+)- ]] && label="${BASH_REMATCH[1]}"
fi

if [ -n "$halted" ]; then
    if [ -r "$worker" ]; then
        lock_state=held
        "${LOCK[@]}" status "$worker" >/dev/null 2>&1 && lock_state=free
        if worker_terminal_tail "$(results_tail "$worker")" "$lock_state"; then escalate "halted-closable $label doc=$worker"; fi
    fi
    escalate "marker-HALTED"
fi

if [ "$marker" = WRAPPED ] && [ -r "$worker" ] \
    && grep -qE "(^|[^A-Za-z0-9_])$label WRAPPED, window closed\." "$DOC" 2>/dev/null \
    && "${LOCK[@]}" status "$worker" >/dev/null 2>&1 \
    && [ "$(results_tail "$worker")" = WRAPPED ]; then
    gstem="${worker##*/}"; gstem="${gstem%.md}"
    if gsess="$("${SESSIONS[@]}")" && ! printf '%s\n' "$gsess" | awk -F'\t' -v s="$gstem" '$2 == s { f = 1 } END { exit !f }'; then
        echo "HANDLED closed-already $label"; exit 0
    fi
fi

if [ "$marker" = WRAPPED ] && { [ -r "$worker" ] || [[ $body =~ proof[[:space:]]+[A-Z]+-[0-9]+ ]]; }; then
    proof_out=$(printf '%s\n' "$body" | python3 "$HERE/proof-validate.py" --bucket "$(dirname "$FLEET")" --doc "$worker" --label "$(worker_label "$worker")" --message-stdin 2>&1); proof_rc=$?
    [ "$proof_rc" -eq 0 ] || escalate "proof-handoff-failed $proof_out"
fi

series_role=""
series_flag=0; stacked_series_state || series_flag=$?
[ "$series_flag" -le 1 ] || escalate "series-flag-unreadable rc=$series_flag"
if [ "$series_flag" -eq 0 ] && [ -n "$worker" ]; then
    fout="$(python3 -I "$HERE/series-ledger.py" find --bucket "$(dirname "$FLEET")" --doc "$worker" --manifest "$FLEET" 2>&1)"; frc=$?
    [ "$frc" -eq 0 ] || escalate "series-find-failed rc=$frc $(printf '%s' "$fout" | tr '\n' ' ')"
    if [ -n "$fout" ]; then
        fout="${fout% *}"; series_role="${fout##* }"
    fi
fi

pr=""
if [ "$marker" = MERGED ]; then
    pr="$(printf '%s\n' "$line" | grep -oE 'MERGED #?[0-9]+' | grep -oE '[0-9]+' | head -n 1)" || pr=""
fi

close_only=""
if [ "$marker" = WRAPPED ] && [ "$series_role" = from ]; then
    close_only=1
elif [ "$marker" = WRAPPED ] && [ -r "$worker" ] \
    && ! grep -qE '^- .*(READY|PR) #?[0-9]+' "$worker"; then
    close_only=1
    wk_base="$(worker_base "$worker")"
    sib_key=""
    if [[ $wk_base =~ ^N[0-9]+$ ]]; then sib_key="${wk_base#N}"; fi
    if ! sibs="$(find "$(dirname "$worker")" -maxdepth 1 -type f -name '*.md')"; then
        close_only=""
    else
        while IFS= read -r sib; do
            [ -n "$sib" ] && [ "$sib" != "$worker" ] || continue
            if [ -n "$sib_key" ]; then case "${sib##*/}" in *"$sib_key"*) ;; *) continue ;; esac; fi
            [ "$(worker_base "$sib")" = "$wk_base" ] || continue
            sib_rc=0; grep -qE '^- .*(READY|PR) #?[0-9]+' "$sib" || sib_rc=$?
            if [ "$sib_rc" -ne 1 ]; then close_only=""; break; fi
        done <<EOF
$sibs
EOF
    fi
fi

errf="$(mktemp "${TMPDIR:-/tmp}/worker-event.XXXXXX")" || escalate "wrap-merged-failed rc=1 mktemp"
if [ -n "$close_only" ]; then
    bounded "${CLOSE[@]}" --fleet "$FLEET" "$worker" >/dev/null 2>"$errf"; rc=$?
    what="close-wrapped"
else
    args=(--doc "$DOC" --fleet "$FLEET" "$worker")
    [ -z "$pr" ] || args+=(--pr "$pr")
    outf="$(mktemp "${TMPDIR:-/tmp}/worker-event-out.XXXXXX")" || { rm -f "$errf"; escalate "wrap-merged-failed rc=1 mktemp"; }
    bounded "${WRAP[@]}" "${args[@]}" >"$outf" 2>"$errf"; rc=$?
    what=wrap-merged
    if [ "$rc" -eq 3 ] && [ "$marker" = WRAPPED ] && grep -qE "step pr-state failed: PR #[0-9]+ is 'OPEN'" "$errf"; then
        rm -f "$outf"; outf=""
        bounded "${CLOSE[@]}" --fleet "$FLEET" "$worker" >/dev/null 2>"$errf"; rc=$?
        what="close-wrapped"
    fi
fi
if { [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; } && [ -n "${_TIMEOUT_BIN:-}" ]; then
    rm -f "$errf" "${outf:-}"
    if worker_closed; then
        if cerr="$(bash "$HERE/append-results.sh" "$DOC" "CLOSED-ALREADY $label WRAPPED, window closed, relay step outlived ${STEP_BOUND}s, not escalated" 2>&1)"; then cbul=""
        else cbul=" doc-bullet=failed $(printf '%s' "$cerr" | tr '\n' ' ')"; fi
        echo "HANDLED closed-already $label$cbul"; exit 0
    fi
    escalate "relay-timeout $label rc=$rc limit=${STEP_BOUND}s"
fi
if [ "$rc" -ne 0 ]; then
    msg="$(tr '\n' ' ' <"$errf")"
    rm -f "$errf" "${outf:-}"
    escalate "$what-failed rc=$rc $msg"
fi
if [ -z "$pr" ] && [ -n "${outf:-}" ]; then
    pr="$(sed -n 's/^wrap-merged: merged pr=\([0-9][0-9]*\) sha=.*/\1/p' "$outf" | head -n 1)" || pr=""
fi
rm -f "$errf" "${outf:-}"
station=""
if [ -n "$pr" ]; then
    station_started=1
    slog="${LE_STATION_LOG:-$HOME/.himmel/state/station-sync.out}"
    mkdir -p "$(dirname "$slog")" 2>/dev/null || true
    launch_station "$slog" --pr "$pr"
    station=" station=pending log=$slog"
fi
live=""
if ! lerr="$("${LIVE[@]}" "$DOC" 2>&1 >/dev/null)"; then
    live=" live-state=failed $(printf '%s' "$lerr" | tr '\n' ' ')"
fi
echo "HANDLED $what $label$station$live"
