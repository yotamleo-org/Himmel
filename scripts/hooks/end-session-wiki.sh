#!/usr/bin/env bash
# end-session-wiki.sh — session note capture (Linux/macOS bash)
#
# Epic #7 — end-session-wiki-hook, tasks #26 (vault-write-integration) +
# #27 (opt-out-and-failure-handling).
#
# Reads a SessionEnd or Stop JSON payload from stdin, gathers session metadata + a
# verbatim slice of the transcript, renders a Markdown note matching the
# schema in docs/luna/end-session-wiki-schema.md, and PUTs it into the
# Luna Obsidian vault via the Local REST API.
#
# Operational controls (#27): see docs/luna/end-session-wiki.md
#   - Env opt-out:  CLAUDE_END_SESSION_WIKI=0 (or "false") skips silently; =opt-in needs "enabled": true.
#   - Repo config:  $CLAUDE_PROJECT_DIR/.claude/end-session-wiki.json
#                   { enabled, dry_run, min_duration_seconds, write_order }
#   - Dry-run:      renders note to log file instead of vault HTTP PUT.
#   - Min duration: sessions shorter than min_duration_seconds are skipped.
#   - Error isol.:  set +e + EXIT trap; any failure logs + EXITS 0.
#   - Log:          ~/.claude/logs/end-session-wiki/<project-slug>.log
#                   (per-machine, OUTSIDE any repo). Rotates to
#                   .log.old at 1 MB.
#
# Failure policy (#27): hook MUST NEVER exit non-zero. See epic success
# criterion #5.

# Platform guard: this hook is the Linux/macOS variant; it is a no-op under a
# Windows shell (msys/cygwin/Windows_NT).
case "${OSTYPE:-}${OS:-}" in
    msys*|cygwin*|*Windows_NT*) exit 0 ;;
esac

set +e
set -u 2>/dev/null || true

umask 077

PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(pwd)}"
CONFIG_PATH="${PROJECT_DIR}/.claude/end-session-wiki.json"
PROJECT_SLUG="$(printf '%s' "$PROJECT_DIR" | sed 's/[\/\\:]/-/g')"
LOG_DIR="${HOME}/.claude/logs/end-session-wiki"
(umask 077; mkdir -p "$LOG_DIR") 2>/dev/null
chmod 700 "$LOG_DIR" 2>/dev/null
LOG_PATH="${LOG_DIR}/${PROJECT_SLUG}.log"
LOG_OLD_PATH="${LOG_DIR}/${PROJECT_SLUG}.log.old"
DEGRADED_MARKER_PATH="${LOG_DIR}/${PROJECT_SLUG}.degraded"
CAPTURED_DIR="${LOG_DIR}/captured"

log_msg() {
    local msg="$1"
    {
        (umask 077; mkdir -p "$LOG_DIR") 2>/dev/null
        if [ -f "$LOG_PATH" ]; then  # fail-open-ok: best-effort log rotation — an unreadable log yields an empty size, handled explicitly below; logging never breaks the hook
            local size
            size="$(wc -c < "$LOG_PATH" 2>/dev/null | tr -d ' ')"
            if [ -n "$size" ] && [ "$size" -gt 1048576 ] 2>/dev/null; then
                mv -f "$LOG_PATH" "$LOG_OLD_PATH" 2>/dev/null
            fi
        fi
        local stamp
        stamp="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
        printf '[%s] %s\n' "$stamp" "$msg" >> "$LOG_PATH" 2>/dev/null
        chmod 600 "$LOG_PATH" 2>/dev/null
    } 2>/dev/null
    return 0
}

flag_degraded_fallback() {
    local code="$1" rel="$2" target="$3" outcome="${4:-disk}" stamp line b2
    stamp="$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo '?')"
    if [ "$outcome" = "lost" ]; then
        line="[${stamp}] end-session-wiki DATA LOST: REST PUT (HTTP ${code}) AND the on-disk fallback BOTH failed — ${rel} (target ${target}) was written NOWHERE. See ${LOG_PATH}."
        b2="!! Session note ${rel} was saved NOWHERE — REST PUT (HTTP ${code}) AND the on-disk fallback FAILED. The note is LOST. See ${LOG_PATH}."
    else
        line="[${stamp}] end-session-wiki DEGRADED: note went to DISK ONLY (HTTP ${code}) — REST API unreachable or all vault keys rejected. ${rel} in ${target} did NOT reach the live vault."
        b2="!! Session note saved to DISK ONLY: ${rel} (in ${target}) — it did NOT sync through the live vault."
    fi
    {
        (umask 077; mkdir -p "$LOG_DIR") 2>/dev/null
        printf '%s\n' "$line" > "$DEGRADED_MARKER_PATH" 2>/dev/null
        chmod 600 "$DEGRADED_MARKER_PATH" 2>/dev/null
    } 2>/dev/null
    printf '!! end-session-wiki: Obsidian REST API unreachable / all vault keys rejected (HTTP %s).\n' "$code" >&2
    printf '%s\n' "$b2" >&2
    printf '!! Marker: %s\n' "$DEGRADED_MARKER_PATH" >&2
    return 0
}

write_note_to_file() {
    local path="$1" content="$2" dir prim_lib
    dir="$(dirname "$path")"
    mkdir -p "$dir" 2>/dev/null || return 1
    if [ -n "${STOP_NOTE_RECORD:-}" ]; then
        prim_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh"
        # shellcheck source=/dev/null
        { [ -r "$prim_lib" ] && . "$prim_lib"; } 2>/dev/null || return 1
        printf '%s' "$content" | atomic_write "$path"
        return $?
    fi
    printf '%s' "$content" > "$path" 2>/dev/null || return 1
    return 0
}

_esw_sid_slug() {
    local safe
    safe=$(printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_')
    printf '%s-%s' "$safe" "$(printf '%s' "$1" | cksum | awk '{print $1}')"
}

claim_capture() {
    local sid="$1" slot
    [ -n "$sid" ] || return 0
    (umask 077; mkdir -p "$CAPTURED_DIR") 2>/dev/null
    slot="${CAPTURED_DIR}/$(_esw_sid_slug "$sid")"
    mkdir "$slot" 2>/dev/null && return 0
    [ -e "$slot" ] && return 1
    return 0
}

release_capture() {
    local sid="$1"
    [ -n "$sid" ] || return 0
    rmdir "${CAPTURED_DIR}/$(_esw_sid_slug "$sid")" 2>/dev/null
    return 0
}

_esw_release_early() {
    release_capture "$1"
    CLAIMED=0
}

spawn_crystallizer() {
    [ -n "${STOP_NOTE_RECORD:-}" ] && return 0
    [ "${CFG_CRYSTALLIZE:-true}" = "false" ] && return 0
    write_note_to_file "$ABS_PATH" "$MARKDOWN" 2>/dev/null || return 0
    local crys
    crys="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../luna/crystallize-note.sh"
    [ -r "$crys" ] || return 0
    if [ -z "${CRYSTALLIZE_MODEL:-}" ] && [ -n "${CFG_CRYSTALLIZE_MODEL:-}" ]; then
        export CRYSTALLIZE_MODEL="$CFG_CRYSTALLIZE_MODEL"
    fi
    if [ -n "${CFG_CRYSTALLIZE_RULES:-}" ]; then
        local rules_expanded="$CFG_CRYSTALLIZE_RULES"
        # shellcheck disable=SC2088  # ~/ expansion handled explicitly below
        case "$rules_expanded" in "~/"*) rules_expanded="$HOME/${rules_expanded#\~/}" ;; esac
        [ -r "$rules_expanded" ] || \
            log_msg "crystallize_rules not readable (rules will NOT apply): $rules_expanded"
        export CRYSTALLIZE_RULES_FILE="$rules_expanded"
    fi
    local detach_lib
    detach_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/detach.sh"
    # shellcheck source=/dev/null
    [ -r "$detach_lib" ] && . "$detach_lib" || return 0
    local backend_lib
    backend_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/llm-backend.sh"
    # shellcheck source=/dev/null
    { [ -r "$backend_lib" ] && . "$backend_lib"; } 2>/dev/null \
        || { log_msg "crystallizer skipped: llm-backend.sh not loadable"; return 0; }
    llm_backend_api_ready \
        || { log_msg "crystallizer skipped: API lane not ready (llm_backend_api_ready) with HIMMEL_API_LANE=${HIMMEL_API_LANE:-<unset>}, HIMMEL_API_ACCOUNT=${HIMMEL_API_ACCOUNT:-<unset>}; accepted values: scripts/lib/llm-backend.sh; set them in the launching shell before claude starts"; return 0; }
    # shellcheck disable=SC2016  # the single-quoted body is the child shell's script
    detach_run bash -c 'log="$1"; shift; exec bash "$@" 2>>"$log" || exec bash "$@"' _ "$LOG_PATH" "$crys" "$ABS_PATH" "$TRANSCRIPT_PATH"
    return 0
}

HOOK_OK=0
WROTE=0
CLAIMED=0
# shellcheck disable=SC2317,SC2329  # invoked indirectly via `trap ... EXIT`
__on_exit() {
    local rc=$?
    if [ "$HOOK_OK" -eq 0 ]; then
        log_msg "FAILED with exit $rc (unhandled - see prior log lines)"
    fi
    [ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && release_capture "${SESSION_ID:-}"
    exit 0
}
trap '__on_exit' EXIT

# shellcheck disable=SC2317,SC2329  # invoked indirectly via `trap ... TERM/INT/HUP`
__on_signal() {
    local sig="$1"
    log_msg "cancelled by signal $sig (session ${SESSION_ID:-unknown})"
    [ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && _esw_release_early "${SESSION_ID:-}"
    HOOK_OK=1
    exit 0
}
trap '__on_signal 15' TERM
trap '__on_signal 2' INT
trap '__on_signal 1' HUP


if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "end-session-wiki.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
for dep in jq curl git; do
    if ! command -v "$dep" >/dev/null 2>&1; then
        log_msg "ERROR: missing required dep: $dep"
        HOOK_OK=1
        exit 0
    fi
done

OPT_IN_MODE=0
if [ -n "${CLAUDE_END_SESSION_WIKI:-}" ]; then
    env_lower="$(printf '%s' "$CLAUDE_END_SESSION_WIKI" | tr '[:upper:]' '[:lower:]')"
    if [ "$env_lower" = "0" ] || [ "$env_lower" = "false" ]; then
        log_msg "skipped: env opt-out (CLAUDE_END_SESSION_WIKI=$CLAUDE_END_SESSION_WIKI)"
        HOOK_OK=1
        exit 0
    fi
    case "$env_lower" in opt-in|opt_in|optin|"opt in") OPT_IN_MODE=1 ;; esac
fi

CFG_OPTED_IN="false"
CFG_ENABLED="true"
CFG_DRY_RUN="false"
CFG_MIN_DUR=60
CFG_CRYSTALLIZE="true"
CFG_CRYSTALLIZE_MODEL=""
CFG_CRYSTALLIZE_RULES=""
CFG_WRITE_ORDER="rest-first"
if [ -r "$CONFIG_PATH" ]; then
    parsed="$(jq -r '
        [
            (if has("enabled") then .enabled else true end | tostring),
            (if has("dry_run") then .dry_run else false end | tostring),
            (if has("min_duration_seconds") then .min_duration_seconds else 60 end | tostring),
            (if has("crystallize") then .crystallize else true end | tostring),
            (if has("crystallize_model") then .crystallize_model else "" end | tostring),
            (if has("crystallize_rules") then .crystallize_rules else "" end | tostring),
            (if has("write_order") then .write_order else "rest-first" end | tostring),
            ((.enabled == true) | tostring)
        ] | @tsv
    ' "$CONFIG_PATH" 2>/dev/null)"
    if [ -n "$parsed" ]; then
        CFG_ENABLED="$(printf '%s' "$parsed" | cut -f1)"
        CFG_DRY_RUN="$(printf '%s' "$parsed" | cut -f2)"
        CFG_MIN_DUR="$(printf '%s' "$parsed" | cut -f3)"
        CFG_CRYSTALLIZE="$(printf '%s' "$parsed" | cut -f4)"
        CFG_CRYSTALLIZE_MODEL="$(printf '%s' "$parsed" | cut -f5)"
        CFG_CRYSTALLIZE_RULES="$(printf '%s' "$parsed" | cut -f6)"
        CFG_WRITE_ORDER="$(printf '%s' "$parsed" | cut -f7)"
        CFG_OPTED_IN="$(printf '%s' "$parsed" | cut -f8)"
    else
        log_msg "config parse failed (using defaults): $CONFIG_PATH"
    fi
fi

if [ "$CFG_ENABLED" = "false" ]; then
    log_msg "skipped: config disabled"
    HOOK_OK=1
    exit 0
fi

if [ "$OPT_IN_MODE" = "1" ] && [ "$CFG_OPTED_IN" != "true" ]; then
    log_msg "skipped: opt-in mode, repo not opted in"
    HOOK_OK=1
    exit 0
fi

PAYLOAD="$(cat)"
if [ -z "$PAYLOAD" ]; then
    log_msg "ERROR: empty stdin payload"
    HOOK_OK=1
    exit 0
fi

if ! echo "$PAYLOAD" | jq -e . >/dev/null 2>&1; then
    log_msg "ERROR: invalid JSON on stdin"
    HOOK_OK=1
    exit 0
fi

TRANSCRIPT_PATH="$(echo "$PAYLOAD" | jq -r '.transcript_path // empty')"
SESSION_CWD="$(echo "$PAYLOAD"     | jq -r '.cwd // empty')"
# shellcheck disable=SC2034
SESSION_ID="$(echo "$PAYLOAD"      | jq -r '.session_id // empty')"
# shellcheck disable=SC2034
REASON="$(echo "$PAYLOAD"          | jq -r '.reason // "other"')"
HOOK_EVENT="$(echo "$PAYLOAD"      | jq -r '.hook_event_name // "SessionEnd"')"

STOP_NOTE_RECORD=""
STOP_SUFFIX=""
if [ "$HOOK_EVENT" = "Stop" ] && [ -n "$SESSION_ID" ]; then
    SESSION_SLUG="$(_esw_sid_slug "$SESSION_ID")"
    LEGACY_CAPTURE_SLOT="$CAPTURED_DIR/$SESSION_SLUG"
    STOP_STATE="$LOG_DIR/updating"
    STOP_NOTE_RECORD="$STOP_STATE/$SESSION_SLUG.path"
    if [ "${1:-}" != "--locked-stop" ]; then
        if mkdir -p "$STOP_STATE"; then
            printf '%s' "$PAYLOAD" | python3 -B -c '
import fcntl
import hashlib
import os
import signal
import sys

with open(sys.argv[1], "a", encoding="utf-8") as lock:
    signal.signal(signal.SIGALRM, lambda *_: sys.exit(75))
    signal.alarm(10)
    fcntl.flock(lock, fcntl.LOCK_EX)
    signal.alarm(0)
    os.set_inheritable(lock.fileno(), True)
    digest = hashlib.sha256(sys.argv[3].encode()).hexdigest()[:20]
    os.execvp("bash", ["bash", sys.argv[2], "--locked-stop", digest])
            ' "$STOP_STATE/$SESSION_SLUG.lock" "${BASH_SOURCE[0]}" "$SESSION_ID"
            case "$?" in
                0) ;;
                75) log_msg "ERROR: timed out waiting for Stop capture lock for session $SESSION_ID" ;;
                *) log_msg "ERROR: could not lock Stop capture for session $SESSION_ID" ;;
            esac
        else
            log_msg "ERROR: could not lock Stop capture for session $SESSION_ID"
        fi
        HOOK_OK=1
        exit 0
    fi
    if [[ ! "${2:-}" =~ ^[0-9a-f]{20}$ ]]; then
        log_msg "ERROR: invalid suffix for Stop capture"
        HOOK_OK=1
        exit 0
    fi
    STOP_SUFFIX="-$2"
elif claim_capture "$SESSION_ID"; then
    CLAIMED=1
else
    log_msg "skipped: session $SESSION_ID already captured"
    HOOK_OK=1
    exit 0
fi

if [ -z "$SESSION_CWD" ]; then
    log_msg "ERROR: payload missing 'cwd'"
    _esw_release_early "$SESSION_ID"
    HOOK_OK=1
    exit 0
fi

git_or_empty() { git -C "$SESSION_CWD" "$@" 2>/dev/null || true; }

REPO_TOPLEVEL="$(git_or_empty rev-parse --show-toplevel)"
[ -z "$REPO_TOPLEVEL" ] && REPO_TOPLEVEL="$SESSION_CWD"

REMOTE_URL="$(git_or_empty remote get-url origin)"
if [ -n "$REMOTE_URL" ]; then
    REPO_NAME="$(basename "$REMOTE_URL" .git)"
else
    REPO_NAME="$(basename "$SESSION_CWD")"
fi
[ -z "$REPO_NAME" ] && REPO_NAME="unknown-repo"

BRANCH="$(git_or_empty branch --show-current)"
[ -z "$BRANCH" ] && BRANCH="detached"

_ST_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/session-transcript.sh"
# shellcheck source=/dev/null
. "$_ST_LIB"

parse_session_transcript "$TRANSCRIPT_PATH"

FILES_RAW=""
COMMITS_RAW=""
case "$TRANSCRIPT_FORMAT" in
    codex|antigravity)
        FILES_RAW="$(git_or_empty diff --name-only HEAD)"
        ;;
    *)
        while IFS= read -r _edited; do
            [ -n "$_edited" ] || continue
            _edited="${_edited#"$REPO_TOPLEVEL"/}"
            _edited="${_edited#"$SESSION_CWD"/}"
            FILES_RAW="${FILES_RAW:+$FILES_RAW
}$_edited"
        done <<EOF
$EDITED_PATHS
EOF
        FILES_RAW="$(printf '%s\n' "$FILES_RAW" | awk 'NF && !seen[$0]++')"
        if [ -n "$FIRST_TS" ]; then
            COMMITS_RAW="$(git_or_empty log -n 20 --first-parent --since="$FIRST_TS" --format='%h %s')"
        fi
        ;;
esac
FILES_COUNT=0
if [ -n "$FILES_RAW" ]; then
    FILES_COUNT="$(printf '%s\n' "$FILES_RAW" | grep -c '.')"
fi

NOW_EPOCH="$(date -u +%s)"
NOW_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

compute_duration "$FIRST_TS" "$NOW_EPOCH"

if [ -n "$FIRST_TS" ] && [ "$DURATION_SECONDS" -lt "$CFG_MIN_DUR" ] 2>/dev/null; then
    log_msg "skipped: duration ${DURATION_SECONDS}s < min ${CFG_MIN_DUR}s"
    _esw_release_early "$SESSION_ID"
    HOOK_OK=1
    exit 0
fi

if [ "${HAS_CONTENT:-0}" -eq 0 ] && [ "${FILES_COUNT:-0}" -eq 0 ]; then
    log_msg "skipped: husk (no content)"
    _esw_release_early "$SESSION_ID"
    HOOK_OK=1
    exit 0
fi

filter_commands "$COMMANDS"

scrub_opaque_tokens() {
    local text="$1"
    printf '%s\n' "$text" | awk '
    function shannon_entropy(s,    i, c, n, counts, ent, p) {
        n = length(s)
        if (n == 0) return 0
        delete counts
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            counts[c]++
        }
        ent = 0
        for (c in counts) {
            p = counts[c] / n
            ent -= p * log(p) / log(2)
        }
        return ent
    }
    function is_opaque(tok,    n) {
        n = length(tok)
        if (n < 20) return 0
        if (tok !~ /^[A-Za-z0-9_.\/+=-]+$/) return 0
        if (tok !~ /[a-z]/ || tok !~ /[A-Z]/) return 0
        if (shannon_entropy(tok) < 3.8) return 0
        return 1
    }
    function scrub_word(w,    eq, prefix, val, q, first, last, vlen, keypart, suffix) {
        prefix = ""
        val = w
        eq = index(val, "=")
        if (eq > 0) {
            keypart = substr(val, 1, eq - 1)
            suffix = substr(val, eq + 1)
            if (keypart ~ /^(--)?[A-Za-z0-9_.-]+$/ \
                && !is_opaque(keypart) \
                && suffix != "" && suffix !~ /^=+$/) {
                prefix = substr(val, 1, eq)
                val = suffix
            }
        }
        q = ""
        vlen = length(val)
        if (vlen >= 2) {
            first = substr(val, 1, 1)
            last = substr(val, vlen, 1)
            if ((first == "\"" || first == SQ) && first == last) {
                q = first
                val = substr(val, 2, vlen - 2)
            }
        }
        if (is_opaque(val)) {
            val = "<elided>"
            CHANGED = 1
        }
        return prefix q val q
    }
    BEGIN { SQ = sprintf("%c", 39) }
    {
        CHANGED = 0
        sub(/\r$/, "")
        n = split($0, words, /[ \t]+/)
        out = ""
        for (i = 1; i <= n; i++) {
            if (words[i] == "") continue
            piece = scrub_word(words[i])
            out = (out == "" ? piece : out " " piece)
        }
        if (CHANGED) {
            print out
        } else {
            print $0
        }
    }
    '
}
KEPT_COMMANDS="$(scrub_opaque_tokens "$KEPT_COMMANDS")"

slugify() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

RAW_SLUG="$(slugify "${REPO_NAME}-${BRANCH}")"
MAX_RAW_SLUG=$(( 80 - ${#STOP_SUFFIX} ))
if [ "${#RAW_SLUG}" -gt "$MAX_RAW_SLUG" ]; then
    CUT="${RAW_SLUG:0:$MAX_RAW_SLUG}"
    LAST_DASH="${CUT%-*}"
    if [ -n "$LAST_DASH" ] && [ "${#LAST_DASH}" -gt 0 ] && [ "${#LAST_DASH}" -lt "$MAX_RAW_SLUG" ]; then
        RAW_SLUG="$LAST_DASH"
    else
        RAW_SLUG="$CUT"
    fi
fi

DATE_STR="$(date -u +%Y-%m-%d)"
HHMM="$(date -u +%H%M)"
YEAR="$(date -u +%Y)"
MONTH="$(date -u +%m)"

_VR_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/vault-resolve.sh"
# shellcheck source=/dev/null
. "$_VR_LIB"
VAULT_ROOT="$(resolve_vault_root "$CONFIG_PATH" "$HOME/.claude/luna-vaults.json" "$CFG_DRY_RUN")"
if [ -z "$VAULT_ROOT" ]; then
    log_msg "skipped: vault unresolved (invalid name / no real vault / unparseable config) — no write"
    _esw_release_early "$SESSION_ID"
    HOOK_OK=1
    exit 0
fi
if [ ! -d "$VAULT_ROOT" ] && [ "$VAULT_ROOT" = "$HOME/Documents/luna" ] && [ -n "${USERPROFILE:-}" ]; then
    VAULT_ROOT_WIN="$(cygpath -u "$USERPROFILE" 2>/dev/null)/Documents/luna"
    [ -d "$VAULT_ROOT_WIN" ] && VAULT_ROOT="$VAULT_ROOT_WIN"
fi
# shellcheck disable=SC2088  # the "~/" here is a literal case-pattern match, not an expansion
case "$VAULT_ROOT" in "~/"*) VAULT_ROOT="$HOME/${VAULT_ROOT#\~/}" ;; esac

REL_DIR="sessions/${YEAR}/${MONTH}"
BASE_NAME="${DATE_STR}-${HHMM}-${RAW_SLUG}${STOP_SUFFIX}"
REL_PATH="${REL_DIR}/${BASE_NAME}.md"
ABS_PATH="${VAULT_ROOT}/${REL_PATH}"

note_matches_session() {
    local note_path="$1"
    [ -f "$note_path" ] || return 1
    require_ok "end-session-wiki: read note frontmatter" sed -n '1{/^---$/!q;d;}; /^---$/q; p' "$note_path" || return 2
    printf '%s\n' "$RESULT_OUT" | grep -Fx -- "session_id: $SESSION_ID" >/dev/null
}

STOP_NOTE_PATH=""
if [ -n "$STOP_NOTE_RECORD" ] && [ "$CFG_DRY_RUN" != "true" ]; then
    _RESULT_LIB="$(dirname "${BASH_SOURCE[0]}")/../lib/result.sh"
    # shellcheck source=/dev/null
    if ! { [ -r "$_RESULT_LIB" ] && . "$_RESULT_LIB"; }; then
        log_msg "ERROR: could not load note read helper"
        HOOK_OK=1
        exit 0
    fi
    NOTE_PATH_PATTERN='^sessions/[0-9]{4}/[0-9]{2}/[0-9-]+[a-z0-9-]*\.md$'
    if [ -e "$STOP_NOTE_RECORD" ]; then
        if ! STOP_NOTE_PATH="$(cat "$STOP_NOTE_RECORD")"; then
            log_msg "ERROR: could not read note path for session $SESSION_ID"
            HOOK_OK=1
            exit 0
        fi
        if [[ ! "$STOP_NOTE_PATH" =~ $NOTE_PATH_PATTERN ]]; then
            STOP_NOTE_PATH=""
        elif [ -e "$VAULT_ROOT/$STOP_NOTE_PATH" ]; then
            note_matches_session "$VAULT_ROOT/$STOP_NOTE_PATH"
            case "$?" in
                0) ;;
                1) STOP_NOTE_PATH="" ;;
                *)
                    log_msg "ERROR: could not read saved note for session $SESSION_ID"
                    HOOK_OK=1
                    exit 0
                    ;;
            esac
        fi
    fi
    if [ -z "$STOP_NOTE_PATH" ] && { [ -e "$LEGACY_CAPTURE_SLOT" ] || [ -e "$STOP_NOTE_RECORD" ]; }; then
        while IFS= read -r -d '' candidate; do
            candidate_path="${candidate#"$VAULT_ROOT"/}"
            [[ "$candidate_path" =~ $NOTE_PATH_PATTERN ]] || continue
            note_matches_session "$candidate" || continue
            STOP_NOTE_PATH="$candidate_path"
            break
        done < <(find "${VAULT_ROOT}/sessions" -type f -name '*.md' -print0 2>/dev/null)
    fi
fi

if [ -n "$STOP_NOTE_PATH" ]; then
    REL_PATH="$STOP_NOTE_PATH"
    ABS_PATH="${VAULT_ROOT}/${REL_PATH}"
elif [ "$CFG_DRY_RUN" != "true" ]; then
    SUFFIX=2
    while [ -e "$ABS_PATH" ]; do
        SUFFIX_STR="-${SUFFIX}"
        MAX_SLUG=$(( MAX_RAW_SLUG - ${#SUFFIX_STR} ))
        SLUG_C="$RAW_SLUG"
        if [ "${#SLUG_C}" -gt "$MAX_SLUG" ]; then
            CUT="${SLUG_C:0:$MAX_SLUG}"
            LAST_DASH="${CUT%-*}"
            if [ -n "$LAST_DASH" ] && [ "${#LAST_DASH}" -lt "$MAX_SLUG" ]; then
                SLUG_C="$LAST_DASH"
            else
                SLUG_C="$CUT"
            fi
        fi
        BASE_NAME="${DATE_STR}-${HHMM}-${SLUG_C}${STOP_SUFFIX}${SUFFIX_STR}"
        REL_PATH="${REL_DIR}/${BASE_NAME}.md"
        ABS_PATH="${VAULT_ROOT}/${REL_PATH}"
        SUFFIX=$((SUFFIX + 1))
        [ "$SUFFIX" -gt 100 ] && break
    done
fi
if [ -n "$STOP_NOTE_RECORD" ] && [ "$CFG_DRY_RUN" != "true" ] &&
    { [ "$REL_PATH" != "$STOP_NOTE_PATH" ] || [ ! -e "$STOP_NOTE_RECORD" ]; }; then
    if ! write_note_to_file "$STOP_NOTE_RECORD" "$REL_PATH"; then
        log_msg "ERROR: could not reserve note path for session $SESSION_ID"
        _esw_release_early "$SESSION_ID"
        HOOK_OK=1
        exit 0
    fi
fi

_SN_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/session-note.sh"
# shellcheck source=/dev/null
. "$_SN_LIB"

WORKTREE_ABS="${SESSION_CWD//\\//}"

MARKDOWN="$(
    REPO_NAME="$REPO_NAME" \
    BRANCH="$BRANCH" \
    WORKTREE_ABS="$WORKTREE_ABS" \
    FILES_COUNT="$FILES_COUNT" \
    FILES_RAW="$FILES_RAW" \
    COMMITS_RAW="$COMMITS_RAW" \
    NOW_ISO="$NOW_ISO" \
    DURATION_MINUTES="$DURATION_MINUTES" \
    SESSION_ID="$SESSION_ID" \
    SOURCE="live" \
    LAST_ASSISTANT="$LAST_ASSISTANT" \
    TRANSCRIPT_READABLE="$TRANSCRIPT_READABLE" \
    KEPT_COMMANDS="$KEPT_COMMANDS" \
    render_session_note
)"

if [ "$CFG_DRY_RUN" = "true" ]; then
    RENDERED_LEN=${#MARKDOWN}
    log_msg "dry_run: rendered ${RENDERED_LEN} chars (path=${REL_PATH})"
    SEP="=============================================================================="
    {
        printf '%s\n' "$SEP"
        printf 'DRY-RUN RENDERED NOTE  path=%s  bytes=%d\n' "$REL_PATH" "$RENDERED_LEN"
        printf '%s\n' "$SEP"
        printf '%s\n' "$MARKDOWN"
        printf '%s\n' "$SEP"
    } >> "$LOG_PATH" 2>/dev/null
    _esw_release_early "$SESSION_ID"
    HOOK_OK=1
    exit 0
fi

_esw_read_apikey() {
    [ -r "$1" ] || { printf ''; return 0; }
    jq -r '.apiKey // empty' "$1" 2>/dev/null || true
}

SIBLING_KEYS=()
ESW_PRIMARY_KEY=""
_esw_sib_add() {
    local k="$1" e
    [ -n "$k" ] || return 0
    [ "$k" = "$ESW_PRIMARY_KEY" ] && return 0
    if [ "${#SIBLING_KEYS[@]}" -gt 0 ]; then
        for e in "${SIBLING_KEYS[@]}"; do [ "$e" = "$k" ] && return 0; done
    fi
    SIBLING_KEYS+=("$k")
}

_esw_collect_sibling_keys() {
    SIBLING_KEYS=()
    ESW_PRIMARY_KEY="$1"
    local vals vp base up d
    if [ -r "${HOME}/.claude/luna-vaults.json" ]; then
        vals="$(jq -r '(.vaults // {}) | to_entries[] | .value | select(type == "string")' "${HOME}/.claude/luna-vaults.json" 2>/dev/null || true)"
        if [ -n "$vals" ]; then
            while IFS= read -r vp; do
                [ -n "$vp" ] || continue
                # shellcheck disable=SC2088
                case "$vp" in "~/"*) vp="$HOME/${vp#\~/}" ;; esac
                _esw_sib_add "$(_esw_read_apikey "${vp}/.obsidian/plugins/obsidian-local-rest-api/data.json")"
            done <<< "$vals"
        fi
    fi
    base="${HOME}/Documents"
    if [ ! -d "$base" ] && [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
        up="$(cygpath -u "$USERPROFILE" 2>/dev/null)"
        [ -n "$up" ] && [ -d "$up/Documents" ] && base="$up/Documents"
    fi
    if [ -d "$base" ]; then
        for d in "$base"/*/; do
            [ -d "$d" ] || continue
            _esw_sib_add "$(_esw_read_apikey "${d}.obsidian/plugins/obsidian-local-rest-api/data.json")"
        done
    fi
}

case "$CFG_WRITE_ORDER" in
    disk-first)
        if write_note_to_file "$ABS_PATH" "$MARKDOWN"; then
            log_msg "wrote (local fs, disk-first) ${REL_PATH}"
            WROTE=1
            spawn_crystallizer
            rm -f "$DEGRADED_MARKER_PATH" 2>/dev/null || true
        else
            log_msg "ERROR: local fs write failed: $ABS_PATH"
            _esw_release_early "$SESSION_ID"
        fi
        HOOK_OK=1
        exit 0
        ;;
    rest-first) ;;
    *) log_msg "unknown write_order '${CFG_WRITE_ORDER}' (using rest-first)" ;;
esac

API_KEY="${OBSIDIAN_API_KEY:-}"
if [ -z "$API_KEY" ]; then
    PLUGIN_DATA="${VAULT_ROOT}/.obsidian/plugins/obsidian-local-rest-api/data.json"
    if [ -r "$PLUGIN_DATA" ]; then
        API_KEY="$(jq -r '.apiKey // empty' "$PLUGIN_DATA" 2>/dev/null || true)"
    fi
fi
if [ -z "$API_KEY" ]; then
    if write_note_to_file "$ABS_PATH" "$MARKDOWN"; then
        log_msg "wrote (local fs, no api key) ${REL_PATH}"
        WROTE=1
        spawn_crystallizer
    else
        log_msg "ERROR: local fs write failed: $ABS_PATH"
        _esw_release_early "$SESSION_ID"
    fi
    HOOK_OK=1
    exit 0
fi

BASE_URL="${OBSIDIAN_API_URL:-https://127.0.0.1:27124}"

ENCODED_REL=""
IFS='/' read -ra SEGMENTS <<< "$REL_PATH"
for seg in "${SEGMENTS[@]}"; do
    enc="$(jq -rn --arg v "$seg" '$v|@uri')"
    if [ -z "$ENCODED_REL" ]; then
        ENCODED_REL="$enc"
    else
        ENCODED_REL="${ENCODED_REL}/${enc}"
    fi
done
ENDPOINT="${BASE_URL}/vault/${ENCODED_REL}"

CURL_TIMEOUT_OPTS=(--connect-timeout 5 --max-time 30)

_esw_put_note() {
    curl -sk "${CURL_TIMEOUT_OPTS[@]}" -o /dev/null -w '%{http_code}' \
        -X PUT \
        -H "Authorization: Bearer $1" \
        -H "Content-Type: text/markdown" \
        --data-binary "$MARKDOWN" \
        "$ENDPOINT" 2>/dev/null || echo "000"
}

START_MS="$(date +%s%3N 2>/dev/null || echo 0)"
HTTP_CODE="$(_esw_put_note "$API_KEY")"

if [ "$HTTP_CODE" = "401" ]; then
    _esw_collect_sibling_keys "$API_KEY"
    if [ "${#SIBLING_KEYS[@]}" -gt 0 ]; then
        SIB_IDX=0
        for _sk in "${SIBLING_KEYS[@]}"; do
            SIB_IDX=$((SIB_IDX + 1))
            HTTP_CODE="$(_esw_put_note "$_sk")"
            case "$HTTP_CODE" in
                200|201|204) log_msg "PUT recovered with a sibling vault key (candidate ${SIB_IDX}/${#SIBLING_KEYS[@]})"; break ;;
                401) continue ;;
                *) break ;;
            esac
        done
    fi
fi
END_MS="$(date +%s%3N 2>/dev/null || echo 0)"
case "${START_MS}:${END_MS}" in
    *[!0-9:]*) ELAPSED=0 ;;
    *) ELAPSED=$((END_MS - START_MS)) ;;
esac

if [ "$HTTP_CODE" != "200" ] && [ "$HTTP_CODE" != "201" ] && [ "$HTTP_CODE" != "204" ]; then
    if write_note_to_file "$ABS_PATH" "$MARKDOWN"; then
        log_msg "PUT $ENDPOINT returned HTTP $HTTP_CODE; wrote (local fs fallback) ${REL_PATH}"
        flag_degraded_fallback "$HTTP_CODE" "$REL_PATH" "$VAULT_ROOT" disk
        WROTE=1
        spawn_crystallizer
    else
        log_msg "ERROR: PUT $ENDPOINT HTTP $HTTP_CODE and local fs fallback failed: $ABS_PATH"
        flag_degraded_fallback "$HTTP_CODE" "$REL_PATH" "$VAULT_ROOT" lost
        _esw_release_early "$SESSION_ID"
    fi
    HOOK_OK=1
    exit 0
fi

rm -f "$DEGRADED_MARKER_PATH" 2>/dev/null || true
log_msg "wrote ${REL_PATH} (${ELAPSED}ms)"
WROTE=1
spawn_crystallizer
HOOK_OK=1
exit 0
