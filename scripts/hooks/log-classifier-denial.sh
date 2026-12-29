#!/usr/bin/env bash
# PermissionDenied hook: appends one redacted JSON line per
# denial to ~/.himmel/state/classifier-denials.jsonl, so tick.sh can surface a
# classifier denial as an operator-visible event instead of a silent
# re-dispatch.
#
# WHY: classifier denials currently surface only when a worker happens to report
# them, and chiefs were re-dispatching fresh workers on the same denial
# repeatedly. This is the capture half of §4c; detection (tick.sh `denials=`)
# and action (page + re-dispatch refusal) are separate, later steps.
#
# This is an OBSERVABILITY TAP, same contract as scripts/trust/shadow-ledger.mjs
# on the same event: it must NEVER block, delay, or `ask` on a tool call, so it
# fails open on every error path (missing jq, unparseable JSON, unwritable
# state dir) and always exits 0. A hook bug here must never park a worker.
#
# HARD RULE: input_head and reason_tag NEVER leave this host. They are
# redacted best-effort, not scrubbed -- tick.sh reads them locally only to
# classify (SHIP-STEP / REPEAT / PAUSE-RISK) and prints just worker:count:class.
# The later Telegram page must obey the same rule; test-log-classifier-denial.sh
# pins the set of files allowed to name either field.
#
# Hook input arrives on stdin as JSON (session_id, cwd, tool_name, tool_input,
# denial_reason, ...). Nothing here writes unredacted command text: input_head
# is capped to 200 chars and passed through redact() first, and input_sha
# hashes a NORMALISED copy (SHAs collapsed, whitespace squeezed) rather than
# the raw bytes.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "log-classifier-denial.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
trap 'exit 0' EXIT
umask 077

OUT="${HIMMEL_CLASSIFIER_DENIALS_LOG:-$HOME/.himmel/state/classifier-denials.jsonl}"

command -v jq >/dev/null 2>&1 || exit 0

input=""
IFS= read -r -d '' input 2>/dev/null || true
[ -n "$input" ] || exit 0

session_id=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null) || exit 0
tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null) || exit 0
denial_reason=$(printf '%s' "$input" | jq -r '.reason // .denial_reason // ""' 2>/dev/null) || exit 0
tool_input_flat=$(printf '%s' "$input" | jq -r '
    if .tool_name == "WebFetch" then [.tool_input.url? | strings]
    elif .tool_name == "Agent" or .tool_name == "Task" then [(.tool_input.subagent_type? | strings), (.tool_input.description? | strings)]
    else [.tool_input // {} | .. | strings] end | join(" ")' 2>/dev/null) || exit 0

[ -n "$tool" ] || exit 0

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 0
{ [ -r "$here/../lib/redact.sh" ] && . "$here/../lib/redact.sh"; } 2>/dev/null || exit 0  # swallow-ok: fail-open tap, a missing lib logs nothing

denial_reason_redacted=$(redact "$denial_reason")
reason_tag=$(printf '%s' "$denial_reason_redacted" | grep -oE '\[[^]]+\]' | head -1)
if [ -z "$reason_tag" ]; then
    reason_tag="$denial_reason_redacted"
fi
if [ -z "$reason_tag" ]; then
    reason_tag="unknown"
fi
capped() {
    local r
    r=$(redact "$2")
    printf '%s' "$r" | tr '\n\r' '  ' | cut -c1-"$1"
}
reason_tag=$(printf '%s' "$reason_tag" | tr '\n\r' '  ' | cut -c1-200)
cwd=$(capped 400 "$cwd")
session_id=$(capped 200 "$session_id")
tool=$(capped 200 "$tool")

normalize() {
    printf '%s' "$1" | perl -pe 's/(?<![A-Za-z0-9_])[0-9a-f]{40}(?![A-Za-z0-9_])/<SHA>/g' | tr -s '[:space:]' ' '
}

normalized=$(normalize "$tool_input_flat")
redacted=$(redact "$tool_input_flat")
input_head=$(printf '%s' "$redacted" | tr '\n\r' '  ' | cut -c1-200)

input_sha=$(printf '%s' "$normalized" | sha256sum 2>/dev/null | cut -d' ' -f1)
[ -n "$input_sha" ] || exit 0

case "$cwd" in
    */worktrees/*)
        session_title=$(printf '%s' "${cwd##*/worktrees/}" | cut -d/ -f1)
        ;;
    *)
        session_title=$(basename "$cwd" 2>/dev/null || printf '')
        ;;
esac

ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)

mkdir -p "$(dirname "$OUT")" 2>/dev/null || exit 0

chmod 600 "$OUT" "$OUT.1" 2>/dev/null || true

max_bytes="${HIMMEL_CLASSIFIER_DENIALS_MAX_BYTES:-1048576}"
case "$max_bytes" in ''|*[!0-9]*) max_bytes=1048576 ;; esac
if [ -f "$OUT" ]; then  # fail-open-ok: observability tap, not a guard; an unreadable log reads size 0 so it only skips rotation
    size=$(wc -c <"$OUT" 2>/dev/null | tr -d '[:space:]')
    case "$size" in ''|*[!0-9]*) size=0 ;; esac
    if [ "$size" -gt "$max_bytes" ]; then
        mv -f "$OUT" "$OUT.1" 2>/dev/null || true
    fi
fi

jq -n -c \
    --arg ts "$ts" \
    --arg session_id "$session_id" \
    --arg session_title "$session_title" \
    --arg cwd "$cwd" \
    --arg tool "$tool" \
    --arg reason_tag "$reason_tag" \
    --arg input_sha "$input_sha" \
    --arg input_head "$input_head" \
    '{ts:$ts, session_id:$session_id, session_title:$session_title, cwd:$cwd, tool:$tool, reason_tag:$reason_tag, input_sha:$input_sha, input_head:$input_head}' \
    >> "$OUT" 2>/dev/null || exit 0

exit 0
