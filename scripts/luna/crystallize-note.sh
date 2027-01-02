#!/usr/bin/env bash
# billed-exempt: subscription claude -p behind a usage-preflight PROCEED on native auth (scripts/lib/native-auth-pin.sh); the API lane runs when CRYSTALLIZE_BACKEND=claude-api or HIMMEL_API_LANE=on, refuses unless HIMMEL_API_ACCOUNT names an account letter (never auto), and the API-credit ledger meters it
# crystallize-note.sh — upgrade a mechanical session note into an LLM synthesis via a bounded `claude` run (backend: CRYSTALLIZE_BACKEND).
# Usage: crystallize-note.sh <note_path> <transcript_path>. Best-effort: once launched, an unavailable backend exits 0 and leaves the mechanical note; a bad backend or lane refusal exits 2.
set -uo pipefail

NOTE_PATH="${1:-}"
TRANSCRIPT_PATH="${2:-}"
RULES_FILE="${CRYSTALLIZE_RULES_FILE:-${3:-}}"
[ -n "$NOTE_PATH" ] || exit 0

export CLAUDE_END_SESSION_WIKI=0
export HIMMEL_WHERE_ARE_WE=0

HIMMEL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
DEFAULT_BUDGET_USD="1.00"

# shellcheck source=../lib/llm-backend.sh
{ [ -r "$HIMMEL_ROOT/scripts/lib/llm-backend.sh" ] && . "$HIMMEL_ROOT/scripts/lib/llm-backend.sh"; } 2>/dev/null \
    || { echo "crystallize-note: refusing: scripts/lib/llm-backend.sh is missing -- note untouched" >&2; exit 2; }
if [ -n "${CRYSTALLIZE_BACKEND:-}" ]; then WANT_BACKEND="$CRYSTALLIZE_BACKEND"
elif [ "${HIMMEL_API_LANE:-}" = "on" ]; then WANT_BACKEND=claude-api
else WANT_BACKEND=claude-cli; fi
BACKEND="$(llm_backend_resolve "$WANT_BACKEND")" \
    || { echo "crystallize-note: refusing: CRYSTALLIZE_BACKEND='$WANT_BACKEND' is not accepted (claude-cli or claude-api) -- note untouched" >&2; exit 2; }
case "$BACKEND" in
    claude-api)
        llm_backend_api_ready \
            || { echo "crystallize-note: refusing claude-api: the API lane is off (HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT are required; auto is not accepted) -- note untouched, no claude-cli fallback" >&2; exit 2; }
        LAUNCHER="${CRYSTALLIZE_CLAUDE_BIN:-$HIMMEL_ROOT/scripts/api-lane/claude-api.sh}"
        [ -r "$LAUNCHER" ] \
            || { echo "crystallize-note: refusing claude-api: $LAUNCHER is missing -- note untouched" >&2; exit 2; }
        ;;
    claude-cli)
        LAUNCHER="${CRYSTALLIZE_CLAUDE_BIN:-$(command -v claude 2>/dev/null)}"
        ;;
    *)
        echo "crystallize-note: refusing: backend '$BACKEND' is not supported here (claude-cli or claude-api) -- note untouched" >&2
        exit 2
        ;;
esac

MAX="${CRYSTALLIZE_MAX_CONCURRENCY:-2}"
PID_DIR="${CRYSTALLIZE_PID_DIR:-${TMPDIR:-/tmp}/himmel-crystallize}"
mkdir -p "$PID_DIR" 2>/dev/null || true
live=0
for pf in "$PID_DIR"/*.pid; do
    [ -e "$pf" ] || continue
    pid="$(cat "$pf" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        live=$((live + 1))
    else
        rm -f "$pf" 2>/dev/null || true
    fi
done
[ "$live" -ge "$MAX" ] && exit 0
MY_PID="$PID_DIR/$$.pid"
printf '%s' "$$" > "$MY_PID" 2>/dev/null || true
EDIT_DIR=""
TR_TMP=""
# shellcheck disable=SC2317,SC2329  # invoked via trap
_cleanup() {
    rm -f "$MY_PID" 2>/dev/null || true
    if [ -n "$EDIT_DIR" ]; then rm -rf "$EDIT_DIR" 2>/dev/null || true; fi
    if [ -n "$TR_TMP" ]; then rm -f "$TR_TMP" 2>/dev/null || true; fi
}
trap _cleanup EXIT

i=0
while [ ! -r "$NOTE_PATH" ] && [ "$i" -lt 3 ]; do
    sleep 1
    i=$((i + 1))
done
[ -r "$NOTE_PATH" ] || exit 0

if [ "${CRYSTALLIZE_REFRESH:-}" != "1" ]; then
    grep -q '^crystallized: true$' "$NOTE_PATH" 2>/dev/null && exit 0
fi

# shellcheck disable=SC2317,SC2329  # invoked only on the refresh path
_refresh_valid() {
    [ "$(head -n 1 "$1" 2>/dev/null)" = "---" ] || return 1
    [ "$(grep -c '^---$' "$1" 2>/dev/null)" -ge 2 ] || return 1
    grep -q '^## Summary$' "$1" 2>/dev/null || return 1
    grep -q '^## Decisions$' "$1" 2>/dev/null || return 1
    grep -q '^## Files Touched$' "$1" 2>/dev/null || return 1
    grep -q '^## Follow-ups$' "$1" 2>/dev/null || return 1
    grep -qF '> [!note]- Raw conversation' "$1" 2>/dev/null || return 1
    return 0
}

NOTE_DIR="$(cd "$(dirname "$NOTE_PATH")" 2>/dev/null && pwd)"
SESSION_DIR="$(sed -n 's/^worktree: //p' "$NOTE_PATH" | head -n 1)"
# shellcheck source=../lib/session-note.sh
if ! { . "$HIMMEL_ROOT/scripts/lib/session-note.sh" && TR_TMP="$(mktemp -t crystallize-tr.XXXXXX)" \
    && sed -E 's/R-[0-9a-fA-F]{32}/[nonce]/g' "$TRANSCRIPT_PATH" 2>/dev/null | without_left_out_paths "$SESSION_DIR" | without_secrets "$NOTE_DIR" > "$TR_TMP"; }; then
    echo "crystallize-note: skipped, no redacted copy of the transcript could be made -- note untouched" >&2
    exit 0
fi
TRANSCRIPT_PATH="$TR_TMP"

_hash() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null; } | awk '{print $1}'; }
VAULT_NOTE="$NOTE_DIR/$(basename "$NOTE_PATH")"
VAULT_DIR="$NOTE_DIR"
case "$VAULT_NOTE" in */sessions/*) NOTE_REL="sessions/${VAULT_NOTE##*/sessions/}" ;; *) NOTE_REL="${VAULT_NOTE##*/}" ;; esac
VAULT_HASH="$(_hash "$VAULT_NOTE")"
# shellcheck source=../lib/prim.sh
if ! { . "$HIMMEL_ROOT/scripts/lib/prim.sh" && EDIT_DIR="$(tmpdir)" && NOTE_DIR="$(cd "$EDIT_DIR" && pwd)" \
    && NOTE_PATH="$NOTE_DIR/${VAULT_NOTE##*/}" && without_left_out_paths "$SESSION_DIR" < "$VAULT_NOTE" | without_secrets "$VAULT_DIR" > "$NOTE_PATH"; }; then
    echo "crystallize-note: skipped, no copy of the note could be made -- note untouched" >&2
    exit 0
fi
grep -Fxq 'worktree: (folder left out)' "$NOTE_PATH" && exit 0

if [ "${CRYSTALLIZE_REFRESH:-}" = "1" ]; then
    PROMPT="You are re-consolidating an already-synthesized Claude Code session note for an Obsidian vault.
Read the session transcript at: ${TRANSCRIPT_PATH}
Read the note at: ${NOTE_PATH}
It is a copy; its vault-relative path is: ${NOTE_REL}
This note was already synthesized. Re-read the transcript and the existing sections;
UPDATE/EXTEND the four sections below, preserving prior synthesis content that is
still correct — do not discard it:
- ## Summary       (3-6 lines: what was done and the outcome)
- ## Decisions     (bullet list of decisions made, or _None._)
- ## Files Touched (keep the existing list; do not invent files)
- ## Follow-ups    (bullet list of open items, or _None._)
Do NOT touch the frontmatter or the Raw Conversation callout. Make the edit with
your file tools, then stop.

Optionally, ALSO append one more section after ## Follow-ups if the session
surfaced a genuine reusable lesson (a gotcha, decision, or fact worth
remembering beyond this session — skip the section entirely if there is no
genuine lesson):
- ## Lessons — a fenced code block labeled jsonl, one JSON object per line:
  {\"id\": \"YYYY-MM-DD-<kebab-slug>\", \"claim\": \"<the lesson, 1-3 lines, self-contained>\", \"source\": {\"type\": \"session\", \"ref\": \"<this note's vault-relative path>#Lessons\"}, \"captured_at\": \"<UTC ISO-8601 now>\", \"captured_by\": \"end-session-wiki\", \"confidence\": \"<see below>\", \"scope\": [\"<see below>\"], \"status\": \"<see below>\"}
  confidence is exactly one of: high (observed directly), medium (inferred from one occurrence), low (speculative).
  status is: active when confidence is high, unverified otherwise.
  scope is a list of one or more of ONLY these tags: guardrails, cr, lanes, jira, handover, telegram, vault, env-windows, env-macos, billing, harness.
This section is best-effort: a malformed line must never stop you from
finishing the required sections above. It is checked later by a lean-invoke
validation pass (scripts/lessons/validate-lesson.mjs --capture), not at capture time."
else
    PROMPT="You are crystallizing a Claude Code session note for an Obsidian vault.
Read the session transcript at: ${TRANSCRIPT_PATH}
Read the note at: ${NOTE_PATH}
It is a copy; its vault-relative path is: ${NOTE_REL}
Rewrite ONLY these sections of that note, in place, distilling the session:
- ## Summary       (3-6 lines: what was done and the outcome)
- ## Decisions     (bullet list of decisions made, or _None._)
- ## Files Touched (keep the existing list; do not invent files)
- ## Follow-ups    (bullet list of open items, or _None._)
Do NOT touch the frontmatter or the Raw Conversation callout. Make the edit with
your file tools, then stop.

Optionally, ALSO append one more section after ## Follow-ups if the session
surfaced a genuine reusable lesson (a gotcha, decision, or fact worth
remembering beyond this session — skip the section entirely if there is no
genuine lesson):
- ## Lessons — a fenced code block labeled jsonl, one JSON object per line:
  {\"id\": \"YYYY-MM-DD-<kebab-slug>\", \"claim\": \"<the lesson, 1-3 lines, self-contained>\", \"source\": {\"type\": \"session\", \"ref\": \"<this note's vault-relative path>#Lessons\"}, \"captured_at\": \"<UTC ISO-8601 now>\", \"captured_by\": \"end-session-wiki\", \"confidence\": \"<see below>\", \"scope\": [\"<see below>\"], \"status\": \"<see below>\"}
  confidence is exactly one of: high (observed directly), medium (inferred from one occurrence), low (speculative).
  status is: active when confidence is high, unverified otherwise.
  scope is a list of one or more of ONLY these tags: guardrails, cr, lanes, jira, handover, telegram, vault, env-windows, env-macos, billing, harness.
This section is best-effort: a malformed line must never stop you from
finishing the required sections above. It is checked later by a lean-invoke
validation pass (scripts/lessons/validate-lesson.mjs --capture), not at capture time."
fi

if [ -n "$RULES_FILE" ] && [ -r "$RULES_FILE" ]; then
    _rules_content="$(cat "$RULES_FILE" 2>/dev/null)"
    _rules_trimmed="${_rules_content//[$'\t\r\n ']/}"
    if [ -n "$_rules_trimmed" ]; then
        PROMPT="$PROMPT

Additionally apply these operator rules when synthesizing:
--- begin operator rules ---
${_rules_content}
--- end operator rules ---"
    fi
fi

MODEL="${CRYSTALLIZE_MODEL:-}"
[ -n "$MODEL" ] || MODEL="$(bash "$HIMMEL_ROOT/scripts/lib/supported-models.sh" resolve --model opus)" \
    || { echo "crystallize-note: refusing: the model list gives no current Opus -- note untouched" >&2; exit 2; }
BUDGET_USD="${CRYSTALLIZE_MAX_BUDGET_USD:-$DEFAULT_BUDGET_USD}"

HASH_BEFORE="$(_hash "$NOTE_PATH")"

launch_api_lane() {
    cd "$NOTE_DIR" 2>/dev/null || exit 0
    # launch-profile-ok: the API lane pins its own endpoint, allows no --settings, tools Read,Edit only
    CRYSTALLIZE_NOTE="$NOTE_PATH" CRYSTALLIZE_TRANSCRIPT="$TRANSCRIPT_PATH" \
        HIMMEL_API_TOOLS=Read,Edit HIMMEL_API_KIND=bulk \
        bash "$LAUNCHER" -p "$PROMPT" --model "$MODEL" \
        --permission-mode acceptEdits --max-budget-usd "$BUDGET_USD" </dev/null >/dev/null
}

crystallize_preflight() {
    if [ -n "${CRYSTALLIZE_PREFLIGHT_CMD:-}" ]; then
        env -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY \
            -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID -u WORKER_SESSION_LANE \
            CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER="crystallize:$$" \
            "$CRYSTALLIZE_PREFLIGHT_CMD" </dev/null 2>/dev/null | tail -n 1
    else
        env -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY \
            -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID -u WORKER_SESSION_LANE \
            CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER="crystallize:$$" \
            bash "$HIMMEL_ROOT/scripts/lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n 1
    fi
}

launch_subscription() {
    cd "$NOTE_DIR" 2>/dev/null || exit 0
    # shellcheck source=../lib/native-auth-pin.sh
    { [ -r "$HIMMEL_ROOT/scripts/lib/native-auth-pin.sh" ] && . "$HIMMEL_ROOT/scripts/lib/native-auth-pin.sh"; } 2>/dev/null \
        || { echo "crystallize-note: skipped, scripts/lib/native-auth-pin.sh is missing -- note untouched" >&2; exit 0; }
    native_auth_pin_env \
        || { echo "crystallize-note: skipped, native auth could not be pinned -- note untouched" >&2; exit 0; }
    local v out rc=0 secs="${CRYSTALLIZE_TIMEOUT_SECS:-600}"
    for v in $(compgen -e); do
        case "$v" in
            CLAUDE_CODE_OAUTH_TOKEN) ;;
            CLAUDECODE|AI_AGENT|CLAUDE_PID|CLAUDE_EFFORT|CLAUDE_JOB_DIR|CLAUDE_CONFIG_DIR|CLAUDE_CODE_*|HIMMEL_API_*|LQ_API_*) unset "$v" ;;
        esac
    done
    case "$secs" in ''|*[!0-9]*|0) secs=600 ;; esac
    local -a deadline=()
    if command -v timeout >/dev/null 2>&1; then deadline=(timeout -k 10 "$secs"); fi
    out="$(mktemp "${TMPDIR:-/tmp}/crystallize-cli.XXXXXX" 2>/dev/null)" || out=/dev/null
    # launch-profile-ok: a throwaway one-shot note edit, tools Read,Edit only, no plugin session needed
    local left="${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}${!LQ_API_*}"
    if [[ -n $left ]] && native_auth_pin_guest_key; then
        left=$(native_auth_pin_left) || left=unreadable
        left+="${!LQ_API_*}"
    fi
    if [[ -z $left ]]; then
        CRYSTALLIZE_NOTE="$NOTE_PATH" CRYSTALLIZE_TRANSCRIPT="$TRANSCRIPT_PATH" \
            ${deadline[@]+"${deadline[@]}"} "$LAUNCHER" -p "$PROMPT" --model "$MODEL" --output-format json \
            --permission-mode acceptEdits --tools Read,Edit --allowedTools Read,Edit --strict-mcp-config \
            --max-budget-usd "$BUDGET_USD" </dev/null >"$out" 2>/dev/null
        rc=$?
    else
        echo "crystallize-note: skipped, an API-key variable survived the native-auth pin -- note untouched" >&2
        [ "$out" = /dev/null ] || rm -f "$out" 2>/dev/null || true
        exit 0
    fi
    if [ "$rc" -ne 0 ]; then
        echo "crystallize-note: claude exited rc=$rc -- note left to the reheal sweep" >&2
    fi
    if grep -Eq '"is_error"[[:space:]]*:[[:space:]]*true' "$out" 2>/dev/null; then
        echo "crystallize-note: claude reported is_error=true -- note left to the reheal sweep" >&2
    fi
    [ "$out" = /dev/null ] || rm -f "$out" 2>/dev/null || true
}
if [ "$BACKEND" = "claude-cli" ]; then
    PREFLIGHT="$(crystallize_preflight)"
    case "$PREFLIGHT" in
        PROCEED*) ;;
        *) echo "crystallize-note: skipped, bank-preflight said: ${PREFLIGHT:-<nothing>} -- note untouched" >&2; exit 0 ;;
    esac
    if [ -z "$LAUNCHER" ] || { [ ! -x "$LAUNCHER" ] && ! command -v "$LAUNCHER" >/dev/null 2>&1; }; then
        echo "crystallize-note: skipped, claude not found -- note untouched" >&2
        exit 0
    fi
    ( launch_subscription ) || true
else
    ( launch_api_lane ) || true
fi

HASH_AFTER="$(_hash "$NOTE_PATH")"
if [ -n "$HASH_BEFORE" ] && [ -n "$HASH_AFTER" ] && [ "$HASH_BEFORE" != "$HASH_AFTER" ]; then
    if [ "${CRYSTALLIZE_REFRESH:-}" != "1" ] || _refresh_valid "$NOTE_PATH"; then
        NOW="${CRYSTALLIZE_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
        STAMP_TMP="${VAULT_NOTE}.stamp.$$"
        if sed -E 's/R-[0-9a-fA-F]{32}/[nonce]/g' "$NOTE_PATH" 2>/dev/null | without_left_out_paths "$SESSION_DIR" | without_secrets "$VAULT_DIR" > "$EDIT_DIR/scanned" && awk -v now="$NOW" '
            /^---$/ { fmc++; print; next }
            fmc==1 && /^crystallized: / { print "crystallized: true"; next }
            fmc==1 && /^crystallized_at:/ { print "crystallized_at: " now; next }
            { print }
        ' "$EDIT_DIR/scanned" > "$STAMP_TMP" 2>/dev/null && grep -q '^---$' "$STAMP_TMP" && [ "$(_hash "$VAULT_NOTE")" = "$VAULT_HASH" ]; then
            # prim-ok: publish the completed stamp without another allocation and retain its umask-derived mode.
            mv -f "$STAMP_TMP" "$VAULT_NOTE" 2>/dev/null || rm -f "$STAMP_TMP" 2>/dev/null || true
        else
            rm -f "$STAMP_TMP" 2>/dev/null || true
        fi
    fi
fi

exit 0
