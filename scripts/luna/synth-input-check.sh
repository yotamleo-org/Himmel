#!/usr/bin/env bash
# synth-input-check.sh — free precondition for the nightly Pipeline-Synthesize step: prints one token, NEW or NONE (fail-open to NEW), always exit 0.
# Usage: synth-input-check.sh [vault-root] [stamp-file] | --stamp [vault-root] [stamp-file] (records that a worker completed).
set -u

STAMP_MODE=0
if [ "${1:-}" = "--stamp" ]; then
    STAMP_MODE=1
    shift
fi

VAULT="${1:-.}"
STAMP="${2:-$VAULT/Clippings/_synthesis/.cadence-last-synth}"
PENDING="$STAMP.pending"

emit() { printf '%s\n' "$1"; exit 0; }

_stamp_dir() {
    _dir=${STAMP%/*}
    [ "$_dir" = "$STAMP" ] || mkdir -p "$_dir" 2>/dev/null
}

promote_pending_mark() { [ -f "$PENDING" ] && mv -f "$PENDING" "$STAMP" 2>/dev/null; }

write_pending_mark() { date -u +%Y-%m-%dT%H:%M:%SZ > "$PENDING" 2>/dev/null || true; }

if [ "$STAMP_MODE" -eq 1 ]; then
    _stamp_dir
    if promote_pending_mark; then
        echo "synth-input-check: stamped $STAMP (at the gate instant, not worker end)" >&2
    else
        echo "synth-input-check: no pending gate mark — reference left unchanged (next run re-checks against the previous stamp / newest synthesis page)" >&2
    fi
    exit 0
fi

_stamp_dir
write_pending_mark

command -v find >/dev/null 2>&1 || {
    echo "synth-input-check: find(1) missing — cannot decide, proceeding" >&2
    emit NEW
}

CLIPS="$VAULT/Clippings"
if [ ! -d "$CLIPS" ]; then
    echo "synth-input-check: no $CLIPS — nothing to synthesize" >&2
    emit NONE
fi

REF=""
REF_KIND=""
if [ -f "$STAMP" ]; then
    REF="$STAMP"
    REF_KIND="last completed worker"
else
    # shellcheck disable=SC2012  # a newline in a synthesis filename would make
    _newest=$(ls -t "$CLIPS/_synthesis"/*.md 2>/dev/null | head -1)
    if [ -n "$_newest" ] && [ -f "$_newest" ]; then
        REF="$_newest"
        REF_KIND="newest synthesis page"
    fi
fi

_find_rc=0
if [ -n "$REF" ]; then
    _candidates=$(find "$CLIPS" -maxdepth 1 -type f -name '*.md' -newer "$REF" 2>/dev/null) || _find_rc=$?
else
    REF_KIND="no reference — every triaged clip counts"
    _candidates=$(find "$CLIPS" -maxdepth 1 -type f -name '*.md' 2>/dev/null) || _find_rc=$?
fi
if [ "$_find_rc" -ne 0 ]; then
    echo "synth-input-check: find failed (rc=$_find_rc) — cannot decide, proceeding" >&2
    emit NEW
fi

evidence_since() {
    find "$CLIPS/_evidence" -maxdepth 1 -type f -name '*.md' -exec awk -v ref="$1" '
        FNR == 1 { fm = /^---[[:space:]]*$/; next }
        !fm { next }
        /^---[[:space:]]*$/ { fm = 0; next }
        /^triaged_at:/ {
            fm = 0
            if (!match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) next
            day = substr($0, RSTART, RLENGTH)
            if (day > ref) print "after " FILENAME
            else if (day == ref) print "same-day " FILENAME
        }
    ' {} + 2>/dev/null
}

if [ -d "$CLIPS/_evidence" ]; then
    _ref_day=""
    if [ -n "$REF" ] && ! _ref_day=$(date -r "$REF" +%Y-%m-%d 2>/dev/null); then
        echo "synth-input-check: could not read the date of $REF — cannot decide, proceeding" >&2
        emit NEW
    fi
    _evidence=$(evidence_since "$_ref_day") || {
        echo "synth-input-check: could not inspect every clip in $CLIPS/_evidence — cannot decide, proceeding" >&2
        emit NEW
    }
    while IFS= read -r _row; do
        _clip=${_row#* }
        case "$_row" in
            "after "*) ;;
            "same-day "*) [ "$_clip" -nt "$REF" ] || continue ;;
            *) continue ;;
        esac
        echo "synth-input-check: new triaged evidence since the reference ${REF:-none} (first: $_clip)" >&2
        emit NEW
    done <<EOF
$_evidence
EOF
fi

TRIAGED=0 NOT_TRIAGED=1 COULD_NOT_INSPECT=2
is_triaged() {
    [ -r "$1" ] || return "$COULD_NOT_INSPECT"
    awk '
        NR == 1 { if ($0 ~ /^---[[:space:]]*$/) { n = 1; next } exit }
        n == 1 && /^---[[:space:]]*$/ { exit }
        n == 1 && /^triaged_at:/ { found = 1; exit }
        END { exit !found }
    ' "$1" 2>/dev/null
    _awk_rc=$?
    [ "$_awk_rc" -le "$NOT_TRIAGED" ] || return "$COULD_NOT_INSPECT"
    return "$_awk_rc"
}
_found=""
_unreadable=""
while IFS= read -r _clip; do
    [ -n "$_clip" ] || continue
    is_triaged "$_clip"
    case $? in
        "$TRIAGED") _found="$_clip"; break ;;
        "$COULD_NOT_INSPECT") _unreadable="$_clip"; break ;;
    esac
done <<EOF
$_candidates
EOF
if [ -n "$_unreadable" ]; then
    echo "synth-input-check: could not inspect $_unreadable — cannot decide, proceeding" >&2
    emit NEW
fi

echo "synth-input-check: reference=${REF:-none} (${REF_KIND})" >&2
if [ -n "$_found" ]; then
    echo "synth-input-check: new triaged input since the reference (first: $_found)" >&2
    emit NEW
fi
echo "synth-input-check: no triaged clip newer than the reference — skipping the worker" >&2
emit NONE
