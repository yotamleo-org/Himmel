#!/usr/bin/env bash
# synth-input-check.sh — free precondition for the nightly
# Pipeline-Synthesize cadence step: is there anything new to synthesize?
#
# WHY: /synthesize-clips wrote 0, 1, 0 pages on 2026-08-21/22/23 — two of three
# sonnet sessions bought nothing. The decision "is there new triaged input?" is
# a filesystem question, so it must never cost a model call. This script answers
# it; the generated runner branches on the token and skips the claude launch.
#
# CONTRACT (deliberately the usage-preflight.sh shape — the cadence already has
# one verdict-token helper and a second dialect would be a trap):
#   * Prints exactly ONE token to stdout: NEW or NONE.
#   * Diagnostics to stderr.
#   * ALWAYS exits 0. Callers branch on the TOKEN, never the exit code — a
#     non-zero exit is indistinguishable from a crash to the cron
#     wrapper.
#   * FAIL-OPEN: anything this script cannot determine yields NEW. A broken
#     checker must never be the reason the pipeline silently stops
#     synthesizing; the cost of a wrong NEW is one session, the cost of a
#     wrong NONE is unbounded silence.
#
# REFERENCE POINT, in order of preference:
#   1. <stamp-file>, written by the runner ONLY after a worker that actually
#      completed. This is the load-bearing one: on a night where synthesis
#      legitimately wrote 0 pages, the newest _synthesis/ page does NOT move,
#      so keying off that page alone would re-fire every night forever on the
#      same already-considered clips — the exact waste this script exists to
#      stop.
#   2. the newest Clippings/_synthesis/*.md page, when no stamp exists yet
#      (a freshly armed cadence that has never completed a worker).
#   3. nothing — then any triaged clip at all counts as new.
#
# WHAT COUNTS AS INPUT: a top-level Clippings/*.md carrying `triaged_at:` and
# newer than the reference. Top-level only (-maxdepth 1): _synthesis/ is the
# output and _done/ is the archive, and a clip graduating into _done/ is not
# new input. The `triaged_at:` filter is what keeps the daily byte-identical
# _deferred.md regeneration from reading as new work.
#
# Usage:
#   synth-input-check.sh [vault-root] [stamp-file]   -> print NEW | NONE
#   synth-input-check.sh --stamp [vault-root] [stamp-file]
#                                                   -> record "a worker completed"
#
# The runner calls it as `synth-input-check.sh .` because it has already cd'd
# into the vault. The stamp defaults inside the vault too.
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
