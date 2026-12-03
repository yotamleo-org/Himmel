#!/usr/bin/env bash
# PreToolUse guard for the Claude Code auto-memory store.
#
# The always-loaded MEMORY.md index is O(themes), not O(facts): it carries one
# <=200-char ROUTING line per theme, and the facts live in the theme TOPIC FILES
# it names (natively lazy-loaded by the harness). This guard enforces ONLY the
# mechanically-decidable FORM rules on that index — line length, a hard pointer-
# line ceiling, and net growth — and logs a line-count tripwire + a deny record.
# Everything semantic (is this status-only? does a theme already cover it?) is
# NOT decidable here and is left to the model + the memory-compound skill.
#
# Design authority: the memory-strategy spec (Revision 2, D4 AMEND)
# and the 2026-07-17 Phase-0 spike (INDEX_APPEND_TOOL=Edit -> Write|Edit matcher +
# .new_string deny-log fallback are load-bearing, not optional).
#
# Scope: only files under */.claude/projects/*/memory/* (and
# $CLAUDE_CONFIG_DIR/projects/*/memory/* when CLAUDE_CONFIG_DIR is set).
#   MEMORY.md  -> line rule + ~60-line ceiling (himmel's routing rule, not the
#                 harness load limit; a write that does not ADD pointer lines
#                 passes even over it) + growth cap + tripwire log;
#                 Edit/MultiEdit are simulated against the on-disk file (via
#                 simulate-memory-edit.js) and the RESULT runs the same checks
#                 as Write; NotebookEdit still denied (payload doesn't reveal
#                 the resulting content).
#   topic file -> tier-2 landing spot; a write that leaves it over
#                 MEMORY_TOPIC_MAX (8192) bytes AND bigger than before gets a
#                 deny (MEMORY_TOPIC_MODE=deny, default) or a topic-cap advisory
#                 (=warn). Shrinking never fires. A write the guard cannot size
#                 is ALLOWED in both modes (topic-cap-undecidable warn row).
#   *.bak      -> exempt (compound writes a ~25KB backup by design).
#
# Adopter story is UNCONDITIONAL: no vault/qmd predicate. A machine with no
# substrate still gets index form-gating (the rules are pure form) and still
# captures freely into topic files.
#
# Exit semantics: 0 = allow (optional JSON advisory on stdout); 2 = deny, with a
# retry contract on stderr (shown to the model). deny != ask — `ask` hangs
# unattended sessions.
#
set -uo pipefail

export LC_ALL=C

LINE_MAX="${MEMORY_LINE_MAX:-200}"
LINE_CEIL="${MEMORY_LINE_CEIL:-60}"
GROWTH_MAX="${MEMORY_GROWTH_MAX:-400}"
TOPIC_MAX="${MEMORY_TOPIC_MAX:-8192}"
TOPIC_MODE="${MEMORY_TOPIC_MODE:-deny}"

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-memory-capture.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
payload="$(cat)"
tool="$(printf '%s' "$payload" | jq -r '.tool_name // ""')"
sid="$(printf '%s' "$payload" | jq -r '.session_id // ""')"
fp="$(printf '%s' "$payload"   | jq -r '.tool_input.file_path // ""')"
content="$(printf '%s' "$payload" | jq -r '.tool_input.content // .tool_input.new_string // ""')"

[ "${MEMORY_CAPTURE_OK:-0}" = "1" ] && exit 0

fp="$(printf '%s' "$fp" | tr '\134' '/')"

norm_path() {
    local IFS=/ seg out="" n=0
    local -a stack
    set -f
    for seg in $1; do
        case "$seg" in
            ""|.) ;;
            ..) if [ "$n" -gt 0 ]; then n=$((n - 1)); unset "stack[$n]"; fi ;;
            *) stack[n]="$seg"; n=$((n + 1)) ;;
        esac
    done
    set +f
    if [ "$n" -gt 0 ]; then
        for seg in "${stack[@]}"; do out="$out/$seg"; done
    fi
    printf '%s' "${out:-/}"
}
case "$fp" in */../*|*/./*|*/..|*/.) fp="$(norm_path "$fp")" ;; esac

in_scope=0
case "$fp" in */.claude/projects/*/memory/*) in_scope=1 ;; esac
if [ "$in_scope" = 0 ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    case "$fp" in "${CLAUDE_CONFIG_DIR%/}"/projects/*/memory/*) in_scope=1 ;; esac
fi
[ "$in_scope" = 1 ] || exit 0

case "$fp" in *.bak) exit 0 ;; esac

MEMDIR="$(dirname "$fp")"
LOG="${MEMORY_CAPTURE_LOG:-$MEMDIR/.capture-log.jsonl}"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
lane="$(hostname 2>/dev/null || echo unknown)"

LOG_OLD=""; LOG_NEW=""
log_rec() {
    hash="$(printf '%s' "$content" | sha256sum 2>/dev/null | cut -d' ' -f1)"
    excerpt="$(printf '%s' "$content" | tr '\n' ' ' | cut -c1-120)"
    jq -nc --arg ts "$now" --arg e "$1" --arg r "$2" --arg h "${hash:-}" \
           --arg x "$excerpt" --arg t "$MEMDIR" --arg l "$lane" \
           --argjson d "${3:-0}" --arg s "$sid" --arg o "$LOG_OLD" --arg n "$LOG_NEW" \
      '{ts:$ts,event:$e,rule:$r,hash:$h,excerpt:$x,target:$t,lines_delta:$d,lane:$l,session_id:$s}
       + (if $o == "" or $n == "" or $e == "write" then {} else {old:($o|tonumber),new:($n|tonumber)} end)' \
      >> "$LOG" 2>/dev/null || true
}

deny() {
    log_rec deny "$1" 0
    printf 'MEMORY CAPTURE DENIED (%s)\n\n%s\n\n' "$1" "$2" >&2
    if [ "$1" != topic-cap ]; then
        printf 'Remedy, in this session: append the durable body to the theme topic\n' >&2
        printf 'file named by a routing line in this index\n' >&2
        printf '(if none fits, add a sub-file linked from the nearest hub), then retry this\n' >&2
        printf 'write with a <=%s-char routing line:\n' "$LINE_MAX" >&2
        printf '"<keyword hook> -> luna [[note]]".\n' >&2
    fi
    exit 2
}

base="$(basename "$fp")"

if [ "$base" = "MEMORY.md" ]; then
    case "$tool" in
        NotebookEdit)
            deny "undecidable-payload" "$tool payloads do not reveal MEMORY.md's resulting line length or count. Write the whole file with Write instead." ;;
        Edit|MultiEdit)
            hookdir="$(cd "$(dirname "$0")" && pwd)"
            sim="$(printf '%s' "$payload" | node "$hookdir/simulate-memory-edit.js")"
            sim_rc=$?
            case "$sim_rc" in
                0) content="${sim%$'\004'}" ;;
                3) exit 0 ;;
                *) deny "undecidable-payload" "$tool payload could not be simulated against MEMORY.md. Write the whole file with Write instead." ;;
            esac
            ;;
    esac

    old_lines=0; [ -f "$fp" ] && old_lines="$(awk '/^- /{n++} END{print n+0}' "$fp")"  # fail-open-ok: gawk prints nothing for an unreadable file; the next line coerces that to a 0 baseline, so the growth/ceiling caps get STRICTER, not looser
    [ -n "$old_lines" ] || old_lines=0
    new_lines="$(printf '%s\n' "$content" | awk '/^- /{n++} END{print n+0}')"
    lines_delta="$((new_lines - old_lines))"
    LOG_OLD="$old_lines"; LOG_NEW="$new_lines"

    old_pointer_lines=""
    if [ -f "$fp" ]; then
        old_pointer_lines="$(awk '{sub(/\r$/,"")} /^- /' "$fp")" ||
            deny "diff-failed" "Could not extract existing pointer lines from $fp — denying rather than silently skipping the line-length check."
    fi
    new_pointer_lines="$(printf '%s\n' "$content" | awk '{sub(/\r$/,"")} /^- /')" ||
        deny "diff-failed" "Could not extract proposed pointer lines from the write payload — denying rather than silently skipping the line-length check."
    added_lines="$(awk '
        FNR==NR { count[$0]++; next }
        { if (count[$0] > 0) { count[$0]--; } else { print } }
    ' <(printf '%s\n' "$old_pointer_lines") <(printf '%s\n' "$new_pointer_lines") 2>/dev/null)" ||
        deny "diff-failed" "The multiset diff between old and new pointer lines failed to compute — denying rather than silently skipping the line-length check."
    if printf '%s\n' "$added_lines" | MEMORY_LINE_MAX="$LINE_MAX" bash "$(dirname "$0")/memory-line-check.sh" >/dev/null; then :; else
        deny "line-too-long" "An added/changed pointer line exceeds ${LINE_MAX} chars. The index routes; it does not store — split the fact into its theme topic file."
    fi

    if [ "$new_lines" -gt "$LINE_CEIL" ] && [ "$new_lines" -gt "$old_lines" ]; then
        deny "line-ceiling" "MEMORY.md would carry ${new_lines} pointer lines (ceiling ${LINE_CEIL}). Themes are degenerating into per-fact lines — evict facts to their topic files."
    fi

    old_b=0; [ -f "$fp" ] && old_b="$(wc -c < "$fp" | tr -d ' ')"
    if [ "$tool" = Write ]; then
        new_b="$(printf '%s' "$payload" | jq -j '.tool_input.content // ""' | wc -c | tr -d ' ')"
    else
        new_b="$(printf '%s' "$content" | wc -c | tr -d ' ')"
    fi
    if [ "$((new_b - old_b))" -gt "$GROWTH_MAX" ]; then
        deny "growth-cap" "This write grows MEMORY.md by $((new_b - old_b))B (cap ${GROWTH_MAX}B)."
    fi

    log_rec write "line-delta" "$lines_delta"
fi

case "$base" in
*.md) [ "$base" = "MEMORY.md" ] || {
    old_t=0; new_t=""
    old_t="$(wc -c 2>/dev/null < "$fp" | tr -d ' ')"; [ -n "$old_t" ] || old_t=0   # swallow-ok: an unreadable old file counts as 0 bytes, so a Write still sizes against 0
    case "$tool" in
        Write)
            new_t="$(printf '%s' "$payload" | jq -j '.tool_input.content // ""' | wc -c | tr -d ' ')" ;;
        Edit|MultiEdit)
            hookdir="$(cd "$(dirname "$0")" && pwd)"
            sim="$(printf '%s' "$payload" | node "$hookdir/simulate-memory-edit.js" 2>/dev/null)"  # swallow-ok: sim_rc is read next; a crash fails open on topic files
            sim_rc=$?
            case "$sim_rc" in
                0) sim="${sim%$'\004'}"; new_t="$(printf '%s' "$sim" | wc -c | tr -d ' ')" ;;
                3) exit 0 ;;
                *) new_t="" ;;
            esac ;;
    esac
    if [ -z "$new_t" ]; then
        case "$tool" in Write|Edit|MultiEdit) log_rec warn topic-cap-undecidable 0 ;; esac
    elif [ "$new_t" -gt "$TOPIC_MAX" ] && [ "$new_t" -gt "$old_t" ]; then
        LOG_OLD="$old_t"; LOG_NEW="$new_t"
        tc_msg="$base would be ${new_t}B (cap ${TOPIC_MAX}B, was ${old_t}B). Run himmel-ops:memory-compound to split the theme into a hub plus sub-files of at most about 5 KB; mid-task, add the new fact to a new sub-file linked from its hub (a link line in the hub file, not a new index line: the index is near its ${LINE_CEIL}-line ceiling, so an unlinked new file is unreachable and fails --structure)."
        if [ "$TOPIC_MODE" = deny ]; then
            deny "topic-cap" "$tc_msg Bypass: MEMORY_CAPTURE_OK=1 in the launching shell."
        fi
        log_rec warn topic-cap 0
        jq -nc --arg m "Memory topic-cap advisory (warn-only): $tc_msg" \
          '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$m}}'
        exit 0
    fi
} ;;
esac

if [ "${MEMORY_GUARD_ADVISORY:-0}" = "1" ]; then
    jq -nc '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"allow",additionalContext:"Memory capture contract: the durable body belongs in the theme topic file the index routes to (append there); the MEMORY.md line stays a <=200-char route. Status-only facts (PR numbers, dates, \"merged\") do not belong in memory at all."}}'
fi
exit 0
