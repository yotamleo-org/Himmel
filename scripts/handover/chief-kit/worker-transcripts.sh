#!/usr/bin/env bash
# scripts/handover/chief-kit/worker-transcripts.sh - sourced library: resolve a
# worker's transcript by its session names, shared by close-wrapped-worker.sh and the
# worker-digest-step --doc fallback so both use one matcher.
#
#   match_transcripts <files> <head-window> <candidates>
#       Every file (newline list) whose `"customTitle":"<candidate>"` appears in
#       its first <head-window> lines (0 = the whole file), sorted and unique.
#   resolve_worker_transcripts <dir> <candidates> [mtime-days] [head-window]
#       The two-pass search close-wrapped-worker.sh has always used: *.jsonl under
#       <dir> changed in the last [mtime-days] (default 1), first [head-window]
#       lines (default 40); on no MATCH, the whole tree, whole files.
#   transcript_sid <journal>
#       The session id a journal belongs to: its basename without .jsonl
#       (close-wrapped-worker.sh's cap_sid and the digest step's members).
#
# <candidates> is a newline list of session names. Never guesses: callers
# treat anything but exactly one match as unresolved.
#
# Platform guard: Linux bash 3.2+ (chief kit).

match_transcripts() {
    local files="$1" hw="$2" candidates="$3" matches="" f hit cand
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if [ "$hw" -eq 0 ]; then
            while IFS= read -r cand; do
                [ -n "$cand" ] || continue
                if grep -qF "\"customTitle\":\"$cand\"" "$f" 2>/dev/null; then
                    matches="${matches}
${f}"
                    break
                fi
            done <<EOF
$candidates
EOF
        else
            hit=$(head -n "$hw" "$f" 2>/dev/null)
            while IFS= read -r cand; do
                [ -n "$cand" ] || continue
                if printf '%s' "$hit" | grep -qF "\"customTitle\":\"$cand\""; then  # pipefail-ok: no pipefail here (set -u only); $hit is an already-captured small string, not a live producer
                    matches="${matches}
${f}"
                    break
                fi
            done <<EOF
$candidates
EOF
        fi
    done <<EOF
$files
EOF
    printf '%s\n' "$matches" | sed '/^$/d' | sort -u
}

resolve_worker_transcripts() {
    local dir="$1" candidates="$2" mtime_window="${3:-1}" head_window="${4:-40}" scan_files found
    scan_files=$(find "$dir" -type f -name '*.jsonl' -mtime "-${mtime_window}" 2>/dev/null)
    found=$(match_transcripts "$scan_files" "$head_window" "$candidates")
    if [ -z "$found" ]; then
        scan_files=$(find "$dir" -type f -name '*.jsonl' 2>/dev/null)
        found=$(match_transcripts "$scan_files" 0 "$candidates")
    fi
    [ -z "$found" ] || printf '%s\n' "$found"
}

transcript_sid() {
    basename "$1" .jsonl
}
