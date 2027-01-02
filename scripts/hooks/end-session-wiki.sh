#!/usr/bin/env bash
# end-session-wiki.sh — session note capture (Linux/macOS bash)
#
# Epic #7 — end-session-wiki-hook, tasks #26 (vault-write-integration) +
# #27 (opt-out-and-failure-handling).
#
# Reads a SessionEnd or Stop JSON payload from stdin, gathers session metadata + a
# verbatim slice of the transcript, renders a Markdown note matching the
# schema in docs/luna/end-session-wiki-schema.md, and writes it into the
# Luna vault folder on disk.
#
# Operational controls (#27): see docs/luna/end-session-wiki.md
#   - Env opt-out:  CLAUDE_END_SESSION_WIKI=0 (or "false") skips silently. opt-in uses the user registry.
#   - Repo config:  $CLAUDE_PROJECT_DIR/.claude/end-session-wiki.json
#                   { enabled, dry_run, min_duration_seconds }
#   - Dry-run:      renders note to log file instead of the vault.
#   - Min duration: sessions shorter than min_duration_seconds are skipped; without the setting none is.
#   - Error isol.:  set +e + EXIT trap; any failure logs + EXITS 0.
#   - Log:          ~/.claude/logs/end-session-wiki/<project-slug>.log
#                   (per-machine, OUTSIDE any repo). Rotates to
#                   .log.old at 1 MB.
#
# Failure policy (#27): hook MUST NEVER exit non-zero. See epic success
# criterion #5.

set +e
set -u 2>/dev/null || true

umask 077

IFS= read -r -d '' PAYLOAD || true
while [ "${PAYLOAD%$'\n'}" != "$PAYLOAD" ]; do PAYLOAD="${PAYLOAD%$'\n'}"; done
if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [[ "$PAYLOAD" == *SessionEnd* ]] && command -v node >/dev/null 2>&1; then
    node "${BASH_SOURCE[0]%/*}/end-session-look.mjs" <<< "$PAYLOAD"
    [ "$?" -ne 10 ] || exit 0
fi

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
for dep in jq git; do
    if ! command -v "$dep" >/dev/null 2>&1; then
        log_msg "ERROR: missing required dep: $dep"
        HOOK_OK=1
        exit 0
    fi
done

if [ -z "${CLAUDE_END_SESSION_WIKI:-}" ]; then
    esw_loader="${BASH_SOURCE[0]%/*}/../lib/load-dotenv.sh"
    esw_unread="$esw_loader"
    # shellcheck source=../lib/load-dotenv.sh
    if [ -r "$esw_loader" ] && . "$esw_loader" && load_dotenv --root "${BASH_SOURCE[0]%/*}/../.." CLAUDE_END_SESSION_WIKI; then
        esw_unread=""
        esw_conf="${HIMMEL_CONFIG_DIR:-$HOME/.himmel}"
        if { [ -d "$esw_conf" ] || [ -L "$esw_conf" ]; } && [ ! -x "$esw_conf" ]; then esw_unread="$esw_conf"; fi
        for esw_file in "$esw_conf/himmel.conf.local" "$esw_conf/himmel.conf" "$(_himmel_profile_conf)" "${BASH_SOURCE[0]%/*}/../../.env"; do
            { [ ! -e "$esw_file" ] && [ ! -L "$esw_file" ]; } || { [ -f "$esw_file" ] && [ -r "$esw_file" ]; } || esw_unread="$esw_file"
        done
    fi
    if [ -n "$esw_unread" ]; then
        unknown="nothing captured: the capture setting could not be read from $esw_unread"
        log_msg "skipped: $unknown"
        echo "end-session-wiki: $unknown" >&2
        HOOK_OK=1
        exit 0
    fi
fi

OPT_IN=0
if [ -n "${CLAUDE_END_SESSION_WIKI:-}" ]; then
    env_lower="$(printf '%s' "$CLAUDE_END_SESSION_WIKI" | tr '[:upper:]' '[:lower:]')"
    case "$env_lower" in
        1|true) ;;
        0|false)
            log_msg "skipped: env opt-out (CLAUDE_END_SESSION_WIKI=$CLAUDE_END_SESSION_WIKI)"
            HOOK_OK=1
            exit 0
            ;;
        opt-in|opt_in|optin|"opt in")
            verdict="$( (
                CDPATH='' cd -P -- "$PROJECT_DIR" || exit 1
                project="$PWD"
                CDPATH='' cd -P -- "$HOME" || exit 1
                jq -rs --arg project "$project" --arg home "$PWD" '
                    if length != 1 or (.[0].opt_in | type) != "array" then "no opt_in list"
                    else .[0].opt_in
                        | map(if type == "string" and test("[^~/]/+$") then sub("/+$"; "") else . end)
                        | map(if type == "string" and startswith("~/") then $home + .[1:] else . end)
                        | if all(.[]; type == "string" and startswith("/")) | not
                          then "an opt_in entry is not an absolute or ~/ path"
                          else map(select((. + "/") as $e | ($project + "/") | startswith($e))) | min_by(length) // ""
                          end
                    end
                ' "$HOME/.claude/luna-vaults.json"
            ) 2>/dev/null )"
            case "$verdict" in
                /*) OPT_IN=1; OPT_IN_ROOT="$verdict" ;;
                *)
                    log_msg "skipped: opt-in mode, project not selected${verdict:+: $verdict}"
                    HOOK_OK=1
                    exit 0
                    ;;
            esac
            ;;
        *)
            unknown="nothing captured: CLAUDE_END_SESSION_WIKI=$CLAUDE_END_SESSION_WIKI is not a known value; use 1, true, 0, false or opt-in, or leave it unset"
            log_msg "skipped: $unknown"
            echo "end-session-wiki: $unknown" >&2
            HOOK_OK=1
            exit 0
            ;;
    esac
fi

if [ "$OPT_IN" = "1" ]; then
    dir="$(CDPATH='' cd -P -- "$PROJECT_DIR" && pwd)"
    found=""
    stop="$OPT_IN_ROOT"
    top="$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null)"
    if [ -n "$top" ]; then
        case "$stop/" in "$top"/*) stop="$top" ;; esac
    fi
    while [ -n "$dir" ]; do
        candidate="$dir/.claude/end-session-wiki.json"
        if [ -r "$candidate" ]; then
            if [ -z "$found" ]; then
                case "$dir/" in "$top"/*) found="$candidate" ;; esac
            fi
            if jq -e '(.enabled | tostring) == "false"' "$candidate" >/dev/null 2>&1; then
                found="$candidate"
                break
            fi
        fi
        [ "$dir" = "$stop" ] && break
        dir="${dir%/*}"
    done
    [ -z "$found" ] || CONFIG_PATH="$found"
fi

CFG_ENABLED="true"
CFG_DRY_RUN="false"
CFG_MIN_DUR=0
CFG_CRYSTALLIZE="true"
CFG_CRYSTALLIZE_MODEL=""
CFG_CRYSTALLIZE_RULES=""
if [ -r "$CONFIG_PATH" ]; then
    parsed="$(jq -r '
        [
            (if has("enabled") then .enabled else true end | tostring),
            (if has("dry_run") then .dry_run else false end | tostring),
            (if has("min_duration_seconds") then .min_duration_seconds else 0 end | tostring),
            (if has("crystallize") then .crystallize else true end | tostring),
            (if has("crystallize_model") then .crystallize_model else "" end | tostring),
            (if has("crystallize_rules") then .crystallize_rules else "" end | tostring)
        ] | @tsv
    ' "$CONFIG_PATH" 2>/dev/null)"
    if [ -n "$parsed" ]; then
        CFG_ENABLED="$(printf '%s' "$parsed" | cut -f1)"
        CFG_DRY_RUN="$(printf '%s' "$parsed" | cut -f2)"
        CFG_MIN_DUR="$(printf '%s' "$parsed" | cut -f3)"
        CFG_CRYSTALLIZE="$(printf '%s' "$parsed" | cut -f4)"
        CFG_CRYSTALLIZE_MODEL="$(printf '%s' "$parsed" | cut -f5)"
        CFG_CRYSTALLIZE_RULES="$(printf '%s' "$parsed" | cut -f6)"
    else
        log_msg "config parse failed (using defaults): $CONFIG_PATH"
    fi
fi

if [ "$CFG_ENABLED" = "false" ]; then
    log_msg "skipped: config disabled"
    HOOK_OK=1
    exit 0
fi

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

if [ "$OPT_IN" -eq 1 ] && ! (
    [[ "$SESSION_CWD" = /* ]] || exit 1
    CDPATH='' cd -P -- "$PROJECT_DIR" || exit 1
    project="${PWD%/}/"
    CDPATH='' cd -P -- "$SESSION_CWD" || exit 1
    [[ "${PWD%/}/" = "$project"* ]]
) >/dev/null 2>&1; then
    log_msg "skipped: opt-in mode, session folder outside the selected project"
    HOOK_OK=1
    exit 0
fi

_SN_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/session-note.sh"
# shellcheck source=/dev/null
. "$_SN_LIB"

for _folder in "$SESSION_CWD" "$PROJECT_DIR"; do
    if without_left_out_paths "$_folder" inside </dev/null; then
        none="no session note: this session ran inside a folder marked to stay out of the notes"
        log_msg "skipped: $none"
        echo "end-session-wiki: $none" >&2
        HOOK_OK=1
        exit 0
    fi
done

t3_job_reads_it() {
    local starter main list="$HOME/.himmel/state/t3-session-notes/covered"
    [ -f "$list" ] && [ -r "$list" ] && [ -n "$(find "$list" -mmin -60)" ] || return 1
    if [ "${CLAUDE_CODE_ENTRYPOINT:-}" != t3-code ]; then
        [ -r "$TRANSCRIPT_PATH" ] || return 1
        starter="$(head -n 1 "$TRANSCRIPT_PATH" | jq -Rr 'fromjson? | .payload?.originator? // empty')"
        [ "$starter" = "T3 Code" ] || return 1
    fi
    main="$SESSION_CWD"
    if git -C "$SESSION_CWD" rev-parse --git-dir >/dev/null 2>&1; then
        main="$(git -C "$SESSION_CWD" rev-parse --path-format=absolute --git-common-dir)" || return 1
        main="${main%/.git}"
    fi
    [ -d "$main" ] || return 1
    main="$(CDPATH='' cd -P -- "$main" && pwd)" || return 1
    grep -qxF -- "$main" "$list"
}
if t3_job_reads_it; then
    log_msg "skipped: the T3 Code job writes the note of this thread"
    HOOK_OK=1
    exit 0
fi

STOP_NOTE_RECORD=""
STOP_SUFFIX=""
if [ "$HOOK_EVENT" = "Stop" ] && [ -n "$SESSION_ID" ]; then
    SESSION_SLUG="$(_esw_sid_slug "$SESSION_ID")"
    LEGACY_CAPTURE_SLOT="$CAPTURED_DIR/$SESSION_SLUG"
    STOP_STATE="$LOG_DIR/updating"
    STOP_NOTE_RECORD="$STOP_STATE/$SESSION_SLUG.path"
    if [ "${1:-}" != "--locked-stop" ]; then
        if mkdir -p "$STOP_STATE"; then
            printf '%s' "$PAYLOAD" | python3 -I -B -c '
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
    codex|antigravity|t3)
        FILES_RAW="$(git_or_empty diff --name-only HEAD)"
        if [ "$TRANSCRIPT_FORMAT" = t3 ] && [ -n "$FIRST_TS" ]; then
            COMMITS_RAW="$(git_or_empty log -n 20 --first-parent --since="$FIRST_TS" --format='%h %s')"
        fi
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

ENDED="$NOW_EPOCH"
if [ "$TRANSCRIPT_FORMAT" != claude ] && [ -n "$LAST_TS" ]; then
    ENDED="$(jq -rn --arg t "$LAST_TS" '$t | sub("\\.[0-9]+"; "") | fromdate')" || ENDED="$NOW_EPOCH"
fi
compute_duration "$FIRST_TS" "$ENDED"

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

WORKTREE_ABS="${SESSION_CWD//\\//}"

SCAN_SAID="$(mktemp -t end-session-scan.XXXXXX)" || SCAN_SAID=""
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
    NOTE_VAULT="$VAULT_ROOT" \
    render_session_note 2>"${SCAN_SAID:-/dev/null}"
)" || {
    case "$?" in
        4) NOT_SAVED="the report of the secret scan cannot be read" ;;
        5) NOT_SAVED="the check for folders to leave out failed" ;;
        *) NOT_SAVED="the secret scan by gitleaks failed"; command -v gitleaks >/dev/null || NOT_SAVED="gitleaks is not installed, so the secret scan did not run"
            [ -n "$SCAN_SAID" ] && grep -q "unable to load gitleaks config" "$SCAN_SAID" && log_msg "gitleaks cannot load its rules file" ;;
    esac
    MARKDOWN=""
    log_msg "ERROR: $NOT_SAVED"
}
[ -z "$SCAN_SAID" ] || rm -f "$SCAN_SAID"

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

if [ -n "$MARKDOWN" ] && write_note_to_file "$ABS_PATH" "$MARKDOWN"; then
    log_msg "wrote (local fs) ${REL_PATH}"
    WROTE=1
    spawn_crystallizer
    rm -f "$DEGRADED_MARKER_PATH" 2>/dev/null || true
else
    [ -z "$MARKDOWN" ] || log_msg "ERROR: local fs write failed: $ABS_PATH"
    printf '!! end-session-wiki: session note was NOT saved: %s (see %s)\n' "${NOT_SAVED:-$ABS_PATH}" "$LOG_PATH" >&2
    _esw_release_early "$SESSION_ID"
fi
HOOK_OK=1
exit 0
