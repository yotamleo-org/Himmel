#!/usr/bin/env bash
# billed-exempt: no model call of its own; it sources the backend resolver to decide whether crystallize-note.sh can run, and that script makes the billed call
# backfill-sessions.sh — Render old Claude transcripts into the luna vault.
#
# Usage: bash scripts/luna/backfill-sessions.sh [OPTIONS]
#
# Scope flags (default = current project):
#   --all                  Process every project under ~/.claude/projects
#   --project <path>       Process the project for the given repo path (repeatable)
#   --projects-dir <dir>   Override the projects root (default: ~/.claude/projects)
#
# Filter flags:
#   --include-orphaned     Also import sessions whose cwd no longer exists on disk
#   --only <glob>          Only process projects matching glob (repo path)
#   --exclude <glob>       Exclude projects matching glob (repo path)
#
# Output flags:
#   --dry-run              Print counts only; write nothing (no note, no ledger update)
#   --state-file <path>    Override ledger path (default: ~/.claude/luna-backfill-state.json)
#   --vault-registry <path>  Override vault registry (default: ~/.claude/luna-vaults.json)
#   --luna-vault-path <dir>  Override default vault path (sets LUNA_VAULT_PATH)
#
# Reheal mode:
#   --reheal               Instead of importing transcripts, scan the resolved
#                          vault's sessions/**/*.md for husk notes (crystallized
#                          != true AND "_Transcript unavailable._" AND Files
#                          Touched "_None._"), locate the matching transcript by
#                          session_id, and overwrite the note in place via the
#                          crystallizer (or a mechanical re-render when `claude`
#                          is unavailable). Inert husks (contentless / missing
#                          transcript) are left as-is. Idempotent. Honours
#                          --dry-run and --vault-registry/--luna-vault-path.
#
# Recrystallize mode:
#   --recrystallize        Like --reheal, but the broader predicate: crystallize
#                          ANY note with crystallized != true that has a
#                          recoverable (content-bearing) transcript — NOT just
#                          husks. Covers content-bearing-but-uncrystallized notes
#                          that --reheal skips (an F1-affected live note, or a
#                          backfilled prose-session note). LLM-only (no claude ->
#                          skip; a mechanical re-render does not crystallize).
#                          Idempotent; honours --dry-run + the vault flags.
#   --limit <N>            Cap real crystallizations per run (token-cost guard;
#                          0 = unbounded). --dry-run reports the FULL count so you
#                          can size batches. Remaining notes recover on a later run.
#                          RUN --recrystallize --dry-run FIRST to see the scale —
#                          it is one real `claude` run per note.
#   --refresh              (with --recrystallize ONLY; errors otherwise) Re-
#                          consolidate ALREADY-crystallized notes: bypass the
#                          crystallized:true skip and re-run the crystallizer in
#                          CONSOLIDATE mode (preserves prior synthesis, updates/
#                          extends the four sections). Success is counted by a
#                          note-content change (the flag is already true).
#                          --dry-run reports refresh-eligible notes (any note with
#                          a content-bearing transcript, crystallized or not).
#
# Rules injection:
#   --rules <file>         Operator rules/context file appended to the crystallizer
#                          prompt (applies to --reheal + --recrystallize). Validated
#                          readable; exported as CRYSTALLIZE_RULES_FILE.
#
# bash 3.2-safe; shellcheck-clean; cross-platform (Windows Git Bash / macOS / Linux).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 1

_ST_LIB="$SCRIPT_DIR/../lib/session-transcript.sh"
_SN_LIB="$SCRIPT_DIR/../lib/session-note.sh"
_VR_LIB="$SCRIPT_DIR/../lib/vault-resolve.sh"

for _lib in "$_ST_LIB" "$_SN_LIB" "$_VR_LIB"; do
    # shellcheck source=/dev/null
    . "$_lib" || { printf 'backfill: cannot source %s\n' "$_lib" >&2; exit 1; }
done

DRY_RUN=false
INCLUDE_ORPHANED=false
SCOPE_ALL=false
ONLY_GLOB=""
EXCLUDE_GLOB=""
REHEAL=false
RECRYSTALLIZE=false
RECRYS_LIMIT=0
RECRYS_STOPPED=false
BACKEND_WARNED=false
REFRESH=false
RULES_FILE=""

PROGRESS_EVERY="${BACKFILL_PROGRESS_EVERY:-50}"

if [ -n "${HOME:-}" ]; then
    _HOME="$HOME"
elif [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
    _HOME="$(cygpath -u "$USERPROFILE" 2>/dev/null || printf '%s' "$USERPROFILE")"
else
    _HOME="${USERPROFILE:-/tmp}"
fi

PROJECTS_DIR="$_HOME/.claude/projects"
STATE_FILE="$_HOME/.claude/luna-backfill-state.json"
VAULT_REGISTRY="$_HOME/.claude/luna-vaults.json"

EXPLICIT_PROJECTS_LIST=""
PROJECTS_DIR_OVERRIDE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --all)
            SCOPE_ALL=true; shift ;;
        --project)
            shift
            EXPLICIT_PROJECTS_LIST="${EXPLICIT_PROJECTS_LIST}${1}
"
            shift ;;
        --projects-dir)
            shift; PROJECTS_DIR_OVERRIDE="$1"; shift ;;
        --include-orphaned)
            INCLUDE_ORPHANED=true; shift ;;
        --only)
            shift; ONLY_GLOB="$1"; shift ;;
        --exclude)
            shift; EXCLUDE_GLOB="$1"; shift ;;
        --dry-run)
            DRY_RUN=true; shift ;;
        --reheal)
            REHEAL=true; shift ;;
        --recrystallize)
            RECRYSTALLIZE=true; shift ;;
        --refresh)
            REFRESH=true; shift ;;
        --rules)
            shift
            case "${1:-}" in "") printf 'backfill: --rules needs a value\n' >&2; exit 1 ;; *) RULES_FILE="$1" ;; esac
            shift ;;
        --limit)
            shift
            case "${1:-}" in [0-9]*) RECRYS_LIMIT="$1" ;; *) printf 'backfill: --limit needs a number\n' >&2; exit 1 ;; esac
            shift ;;
        --state-file)
            shift; STATE_FILE="$1"; shift ;;
        --vault-registry)
            shift; VAULT_REGISTRY="$1"; shift ;;
        --luna-vault-path)
            shift; LUNA_VAULT_PATH="$1"; export LUNA_VAULT_PATH; shift ;;
        --help|-h)
            grep '^#' "$0" | grep -v '^#!/' | sed 's/^# *//'
            exit 0
            ;;
        *)
            printf 'backfill: unknown argument: %s\n' "$1" >&2
            exit 1
            ;;
    esac
done

[ -n "$PROJECTS_DIR_OVERRIDE" ] && PROJECTS_DIR="$PROJECTS_DIR_OVERRIDE"

if [ "$REFRESH" = "true" ] && [ "$RECRYSTALLIZE" != "true" ]; then
    printf 'backfill: --refresh requires --recrystallize\n' >&2
    exit 1
fi

if [ -n "$RULES_FILE" ]; then
    [ -r "$RULES_FILE" ] || { printf 'backfill: --rules file not readable: %s\n' "$RULES_FILE" >&2; exit 1; }
    export CRYSTALLIZE_RULES_FILE="$RULES_FILE"
fi

TMP_JSONL_LIST="$(mktemp 2>/dev/null)" || TMP_JSONL_LIST="/tmp/backfill-jl-$$"
TMP_VAULTSETS_DIR="$(tmpdir 2>/dev/null)" || TMP_VAULTSETS_DIR="/tmp/backfill-vsets-$$"
[ -d "$TMP_VAULTSETS_DIR" ] || mkdir -p "$TMP_VAULTSETS_DIR" 2>/dev/null || true
_cleanup() {
    rm -f "$TMP_JSONL_LIST" 2>/dev/null || true
    rm -rf "$TMP_VAULTSETS_DIR" 2>/dev/null || true
}
trap _cleanup EXIT

_path_to_slug() {
    local p="$1"
    if command -v cygpath >/dev/null 2>&1; then
        p="$(cygpath -w "$p" 2>/dev/null || printf '%s' "$p")"
    fi
    printf '%s' "$p" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); gsub(/^-+/, ""); print}'
}

_jsonl_in_dir() {
    local pd="$1"
    [ -d "$pd" ] || return 0
    local f
    for f in "$pd"/*.jsonl; do
        [ -f "$f" ] && printf '%s\n' "$f"
    done
}

_collect_jsonl_paths() {
    if [ -n "$EXPLICIT_PROJECTS_LIST" ]; then
        printf '%s' "$EXPLICIT_PROJECTS_LIST" | while IFS= read -r repo_path; do
            [ -n "$repo_path" ] || continue
            local slug pdir
            slug="$(_path_to_slug "$repo_path")"
            pdir="$PROJECTS_DIR/$slug"
            if [ -d "$pdir" ]; then
                _jsonl_in_dir "$pdir"
            else
                printf 'backfill: warning: no project dir for %s (slug=%s)\n' \
                    "$repo_path" "$slug" >&2
            fi
        done
    elif [ "$SCOPE_ALL" = "true" ]; then
        local d
        for d in "$PROJECTS_DIR"/*/; do
            [ -d "$d" ] && _jsonl_in_dir "${d%/}"
        done
    else
        local current_repo slug pdir
        current_repo="$(git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$PWD")"
        slug="$(_path_to_slug "$current_repo")"
        pdir="$PROJECTS_DIR/$slug"
        if [ -d "$pdir" ]; then
            _jsonl_in_dir "$pdir"
        else
            printf 'backfill: warning: no project dir for current repo (slug=%s)\n' \
                "$slug" >&2
        fi
    fi
}

_ts_to_epoch() {
    local ts="$1"
    [ -z "$ts" ] && { printf '0'; return; }
    printf '%s' "$ts" \
        | jq -Rr 'gsub("[.][0-9]+Z$";"Z") | strptime("%Y-%m-%dT%H:%M:%SZ") | mktime' \
        2>/dev/null \
    || printf '0'
}

_compute_backfill_duration() {
    local first_ts="$1" last_ts="$2"
    DURATION_SECONDS=0
    DURATION_MINUTES=0
    [ -z "$first_ts" ] && return
    [ -z "$last_ts" ]  && return
    local fe le delta
    fe="$(_ts_to_epoch "$first_ts")"
    le="$(_ts_to_epoch "$last_ts")"
    [ "$fe" = "0" ] && return
    [ "$le" = "0" ] && return
    delta=$(( le - fe ))
    [ "$delta" -lt 0 ] && delta=0
    DURATION_SECONDS="$delta"
    DURATION_MINUTES=$(( (delta + 30) / 60 ))
}

_sha256() {
    sha256sum "$@" 2>/dev/null || shasum -a 256 "$@" 2>/dev/null
}

_vault_hash() {
    local h
    h="$(printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | awk '{print substr($1,1,16)}')"
    if [ -z "$h" ]; then
        printf 'backfill: FATAL: no sha256 tool found (need sha256sum or shasum)\n' >&2
        exit 1
    fi
    printf '%s' "$h"
}

_ledger_has() {
    local vault_root="$1" session_id="$2"
    [ -f "$STATE_FILE" ] || return 1
    local vhash
    vhash="$(_vault_hash "$vault_root")"
    grep -qF "${vhash}:${session_id}" "$STATE_FILE" 2>/dev/null
}

_ledger_add() {
    local vault_root="$1" session_id="$2"
    [ "$DRY_RUN" = "true" ] && return
    local vhash
    vhash="$(_vault_hash "$vault_root")"
    printf '%s\n' "${vhash}:${session_id}" >> "$STATE_FILE"
}

_vault_set_file() {
    printf '%s/%s' "$TMP_VAULTSETS_DIR" "$1"
}

_vault_set_build() {
    local vault_root="$1" vhash="$2" setf
    setf="$(_vault_set_file "$vhash")"
    [ -e "$setf" ] && return 0
    : > "$setf"
    local sessions_dir="$vault_root/sessions"
    [ -d "$sessions_dir" ] || return 0
    { find "$sessions_dir" -type f -name '*.md' \
        -exec grep -h '^session_id: ' {} + ; } 2>/dev/null \
        | sed 's/^session_id: //' > "$setf"
    if [ ! -s "$setf" ] \
        && [ -n "$(find "$sessions_dir" -type f -name '*.md' 2>/dev/null | head -n 1)" ]; then
        printf 'backfill: warning: no session_id frontmatter found under %s — already-in-vault dedup inactive for this vault (duplicates possible)\n' \
            "$sessions_dir" >&2
    fi
    return 0
}

_vault_set_has() {
    local setf
    setf="$(_vault_set_file "$1")"
    [ -f "$setf" ] || return 1
    grep -qxF "$2" "$setf" 2>/dev/null
}

_slugify() {
    printf '%s' "$1" | awk '{
        v = tolower($0)
        gsub(/[^a-z0-9]+/, "-", v)
        gsub(/^-+/, "", v)
        gsub(/-+$/, "", v)
        print v
    }'
}

_parse_first_cwd() {
    jq -r 'select(.cwd != null and .cwd != "") | .cwd' "$1" 2>/dev/null | head -n1
}

_norm_path() {
    printf '%s' "$1" | awk '{gsub(/\\/, "/"); print}'
}

_get_min_duration() {
    local config="$1"
    local val=60
    if [ -r "$config" ]; then
        local parsed
        parsed="$(jq -r 'if has("min_duration_seconds") then .min_duration_seconds else 60 end' \
            "$config" 2>/dev/null)"
        case "$parsed" in [0-9]*) val="$parsed" ;; esac
    fi
    printf '%s' "$val"
}

_should_include_repo() {
    local repo_path="$1"
    if [ -n "$ONLY_GLOB" ]; then
        # shellcheck disable=SC2254  # glob pattern — intentionally unquoted
        case "$repo_path" in $ONLY_GLOB) : ;; *) return 1 ;; esac
    fi
    if [ -n "$EXCLUDE_GLOB" ]; then
        # shellcheck disable=SC2254  # glob pattern — intentionally unquoted
        case "$repo_path" in $EXCLUDE_GLOB) return 1 ;; esac
    fi
    return 0
}

CNT_NEW=0
CNT_LEDGER=0
CNT_INVAULT=0
CNT_OPTOUT=0
CNT_ORPHANED=0
CNT_UNDERMIN=0
CNT_HUSK=0

_process_one() {
    local jl="$1"
    local session_id
    session_id="$(basename "$jl" .jsonl)"

    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # globals set by the sourced session-transcript.sh lib
    local first_ts="$FIRST_TS" last_ts="$LAST_TS"
    # shellcheck disable=SC2153
    local last_assistant="$LAST_ASSISTANT" commands="$COMMANDS"
    # shellcheck disable=SC2153
    local transcript_readable="$TRANSCRIPT_READABLE"
    # shellcheck disable=SC2153
    local has_content="$HAS_CONTENT"

    if [ "${has_content:-0}" -eq 0 ]; then
        CNT_HUSK=$((CNT_HUSK + 1))
        return 0
    fi

    local cwd_raw cwd
    cwd_raw="$(_parse_first_cwd "$jl")"
    cwd="$(_norm_path "$cwd_raw")"

    local repo_path="" repo_config="" repo_name="" worktree_abs=""
    if [ -n "$cwd" ] && [ -d "$cwd" ]; then
        repo_path="$cwd"
        repo_name="$(git -C "$cwd" remote get-url origin 2>/dev/null \
            | awk -F'/' '{p=$NF; sub(/\.git$/, "", p); print p}' || true)"
        [ -z "$repo_name" ] && repo_name="$(basename "$cwd")"
        repo_config="$cwd/.claude/end-session-wiki.json"
        worktree_abs="$cwd"
    else
        if [ "$INCLUDE_ORPHANED" = "false" ]; then
            CNT_ORPHANED=$((CNT_ORPHANED + 1))
            return 0
        fi
        repo_name="$(printf '%s' "$cwd_raw" | awk -F'[/\\\\]' '{print $NF}')"
        [ -z "$repo_name" ] && repo_name="orphaned"
        repo_config=""
        worktree_abs=""
    fi

    if [ -n "$repo_path" ] && ! _should_include_repo "$repo_path"; then
        return 0
    fi

    if [ -n "$repo_config" ] && [ -r "$repo_config" ]; then
        local enabled
        enabled="$(jq -r 'if has("enabled") then .enabled else true end' \
            "$repo_config" 2>/dev/null)"
        if [ "$enabled" = "false" ]; then
            CNT_OPTOUT=$((CNT_OPTOUT + 1))
            return 0
        fi
    fi

    local cfg_arg="/backfill-no-config-placeholder"
    [ -n "$repo_config" ] && [ -r "$repo_config" ] && cfg_arg="$repo_config"
    local vault_root
    vault_root="$(resolve_vault_root "$cfg_arg" "$VAULT_REGISTRY" "$DRY_RUN")"
    if [ -z "$vault_root" ]; then
        printf 'backfill: skipped %s (vault unresolved)\n' "$session_id" >&2
        return 0
    fi
    # shellcheck disable=SC2088
    case "$vault_root" in "~/"*) vault_root="$_HOME/${vault_root#\~/}" ;; esac

    if _ledger_has "$vault_root" "$session_id"; then
        CNT_LEDGER=$((CNT_LEDGER + 1))
        return 0
    fi

    local vhash
    vhash="$(_vault_hash "$vault_root")"
    _vault_set_build "$vault_root" "$vhash"
    if _vault_set_has "$vhash" "$session_id"; then
        CNT_INVAULT=$((CNT_INVAULT + 1))
        _ledger_add "$vault_root" "$session_id"
        return 0
    fi

    local min_dur
    min_dur="$(_get_min_duration "${repo_config:-}")"
    _compute_backfill_duration "$first_ts" "$last_ts"
    if [ -n "$first_ts" ] && [ "$DURATION_SECONDS" -lt "$min_dur" ] 2>/dev/null; then
        CNT_UNDERMIN=$((CNT_UNDERMIN + 1))
        return 0
    fi

    CNT_NEW=$((CNT_NEW + 1))
    [ "$DRY_RUN" = "true" ] && return 0

    local date_str year_str month_str hhmm_str
    date_str="$(printf '%s' "$first_ts" | awk -F'T' '{print $1}')"
    year_str="$(printf '%s' "$date_str" | awk -F'-' '{print $1}')"
    month_str="$(printf '%s' "$date_str" | awk -F'-' '{print $2}')"
    hhmm_str="$(printf '%s' "$first_ts" | awk -F'T' '{print $2}' | awk -F':' '{print $1$2}')"
    if [ -z "$year_str" ] || [ -z "$month_str" ]; then
        date_str="$(date -u +%Y-%m-%d)"
        year_str="$(date -u +%Y)"
        month_str="$(date -u +%m)"
        hhmm_str="$(date -u +%H%M)"
    fi

    local raw_slug
    raw_slug="$(_slugify "$repo_name")"
    if [ "${#raw_slug}" -gt 80 ]; then
        local cut
        cut="$(printf '%s' "$raw_slug" | awk '{print substr($0,1,80)}')"
        local last_dash="${cut%-*}"
        if [ -n "$last_dash" ] && [ "${#last_dash}" -gt 0 ]; then
            raw_slug="$last_dash"
        else
            raw_slug="$cut"
        fi
    fi

    local rel_dir="sessions/${year_str}/${month_str}"
    local base_name="${date_str}-${hhmm_str}-${raw_slug}"
    local abs_path="${vault_root}/${rel_dir}/${base_name}.md"

    local suffix=2
    while [ -e "$abs_path" ]; do
        if grep -q "^session_id: ${session_id}$" "$abs_path" 2>/dev/null; then
            _ledger_add "$vault_root" "$session_id"
            CNT_NEW=$((CNT_NEW - 1))
            CNT_LEDGER=$((CNT_LEDGER + 1))
            return 0
        fi
        local suffix_str="-${suffix}"
        local max_slug
        max_slug=$(( 80 - ${#suffix_str} ))
        local slug_c="$raw_slug"
        if [ "${#slug_c}" -gt "$max_slug" ]; then
            local cut_c
            cut_c="$(printf '%s' "$slug_c" | awk -v n="$max_slug" '{print substr($0,1,n)}')"
            local last_dash="${cut_c%-*}"
            if [ -n "$last_dash" ] && [ "${#last_dash}" -lt "$max_slug" ]; then
                slug_c="$last_dash"
            else
                slug_c="$cut_c"
            fi
        fi
        abs_path="${vault_root}/${rel_dir}/${date_str}-${hhmm_str}-${slug_c}${suffix_str}.md"
        suffix=$((suffix + 1))
        if [ "$suffix" -gt 100 ]; then
            printf 'backfill: ERROR: >100 collisions for %s, skipping\n' "$session_id" >&2
            CNT_NEW=$((CNT_NEW - 1))
            return 0
        fi
    done

    filter_commands "$commands"

    local markdown
    markdown="$(
        REPO_NAME="$repo_name" \
        BRANCH="" \
        WORKTREE_ABS="$worktree_abs" \
        FILES_COUNT=0 \
        FILES_RAW="" \
        NOW_ISO="${first_ts}" \
        DURATION_MINUTES="$DURATION_MINUTES" \
        SESSION_ID="$session_id" \
        SOURCE="claude-backfill" \
        LAST_ASSISTANT="$last_assistant" \
        TRANSCRIPT_READABLE="$transcript_readable" \
        KEPT_COMMANDS="${KEPT_COMMANDS:-}" \
        render_session_note
    )"

    mkdir -p "${vault_root}/${rel_dir}" 2>/dev/null || true
    if printf '%s' "$markdown" > "$abs_path"; then
        _ledger_add "$vault_root" "$session_id"
    else
        printf 'backfill: ERROR: write failed: %s\n' "$abs_path" >&2
        CNT_NEW=$((CNT_NEW - 1))
    fi
}

CNT_REHEAL=0
CNT_REHEAL_INERT=0
CNT_REHEAL_SKIP=0
CNT_RECRYS=0
CNT_RECRYS_SKIP=0

_note_fm() {
    awk -v key="$1" '
        /^---$/ { c++; if (c==2) exit; next }
        c==1 && $0 ~ "^"key":" { sub("^"key": ?", "", $0); print; exit }
    ' "$2" 2>/dev/null
}

_is_husk_note() {
    local f="$1"
    grep -q '^crystallized: true$' "$f" 2>/dev/null && return 1
    grep -qF '_Transcript unavailable._' "$f" 2>/dev/null || return 1
    local files_body
    files_body="$(awk '
        /^## / { if (ins) exit; if ($0 == "## Files Touched") ins=1; next }
        ins { print }
    ' "$f" 2>/dev/null | awk 'NF')"
    [ "$files_body" = "_None._" ] || return 1
    return 0
}

_find_transcript() {
    local sid="$1" d cand
    [ -n "$sid" ] || return 1
    for d in "$PROJECTS_DIR"/*/; do
        cand="${d}${sid}.jsonl"
        [ -f "$cand" ] && { printf '%s' "$cand"; return 0; }
    done
    return 1
}

_claude_available() {
    local backend want pf
    [ -n "${CRYSTALLIZE_CLAUDE_BIN:-}" ] || command -v claude >/dev/null 2>&1 || return 1
    # shellcheck source=../lib/llm-backend.sh
    . "$SCRIPT_DIR/../lib/llm-backend.sh" 2>/dev/null || return 1
    if [ -n "${CRYSTALLIZE_BACKEND:-}" ]; then want="$CRYSTALLIZE_BACKEND"
    elif [ "${HIMMEL_API_LANE:-}" = "on" ]; then want=claude-api
    else want=claude-cli; fi
    backend="$(llm_backend_resolve "$want")" || {
        if [ "$BACKEND_WARNED" != "true" ]; then
            BACKEND_WARNED=true
            printf "backfill: CRYSTALLIZE_BACKEND='%s' is not accepted (claude-cli or claude-api); the crystallizer is skipped\n" "$want" >&2
        fi
        return 1
    }
    case "$backend" in
        claude-api)
            llm_backend_api_ready || return 1
            ;;
        claude-cli)
            [ "${1:-}" = "--no-preflight" ] && return 0
            if [ -n "${CRYSTALLIZE_PREFLIGHT_CMD:-}" ]; then
                pf="$(env -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY \
                    -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID -u WORKER_SESSION_LANE \
                    CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER="backfill:$$" \
                    "$CRYSTALLIZE_PREFLIGHT_CMD" </dev/null 2>/dev/null | tail -n 1)"
            else
                pf="$(env -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY \
                    -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID -u WORKER_SESSION_LANE \
                    CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER="backfill:$$" \
                    bash "$SCRIPT_DIR/../lib/usage-preflight.sh" </dev/null 2>/dev/null | tail -n 1)"
            fi
            case "$pf" in PROCEED*) ;; *) return 1 ;; esac
            ;;
        *) return 1 ;;
    esac
    return 0
}

_mechanical_reheal() {
    local note="$1" jl="$2"
    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # globals set by the sourced session-transcript.sh lib
    filter_commands "$COMMANDS"

    local repo branch worktree date_iso src dur sid
    repo="$(_note_fm repo "$note")"
    branch="$(_note_fm branch "$note")"
    worktree="$(_note_fm worktree "$note")"
    date_iso="$(_note_fm date "$note")"
    src="$(_note_fm source "$note")"
    dur="$(_note_fm duration_minutes "$note")"
    sid="$(_note_fm session_id "$note")"
    [ -n "$dur" ] || dur=0

    local markdown
    markdown="$(
        REPO_NAME="$repo" \
        BRANCH="$branch" \
        WORKTREE_ABS="$worktree" \
        FILES_COUNT=0 \
        FILES_RAW="" \
        NOW_ISO="$date_iso" \
        DURATION_MINUTES="$dur" \
        SESSION_ID="$sid" \
        SOURCE="$src" \
        LAST_ASSISTANT="$LAST_ASSISTANT" \
        TRANSCRIPT_READABLE="$TRANSCRIPT_READABLE" \
        KEPT_COMMANDS="${KEPT_COMMANDS:-}" \
        CRYSTALLIZED="false" \
        CRYSTALLIZED_AT="" \
        render_session_note
    )"
    [ -n "$markdown" ] || return 1
    local tmp="${note}.reheal.$$"
    # prim-ok: the temp is named by PID and takes the umask mode; atomic_write would reset it to 0600
    if printf '%s' "$markdown" > "$tmp" 2>/dev/null && mv -f "$tmp" "$note" 2>/dev/null; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null || true
    return 1
}

_reheal_one() {
    local note="$1"
    if ! _is_husk_note "$note"; then
        CNT_REHEAL_SKIP=$((CNT_REHEAL_SKIP + 1))
        return 0
    fi

    local sid jl
    sid="$(_note_fm session_id "$note")"
    jl="$(_find_transcript "$sid")"
    if [ -z "$jl" ]; then
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
        return 0
    fi

    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # global set by the sourced lib
    if [ "${HAS_CONTENT:-0}" -eq 0 ]; then
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        CNT_REHEAL=$((CNT_REHEAL + 1))
        return 0
    fi

    local healed=0
    # shellcheck disable=SC2153  # LAST_ASSISTANT set by parse_session_transcript
    if _claude_available; then
        bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        _is_husk_note "$note" || healed=1
    elif [ -n "${LAST_ASSISTANT:-}" ]; then
        if _mechanical_reheal "$note" "$jl"; then healed=1; fi
    fi
    if [ "$healed" -eq 1 ]; then
        CNT_REHEAL=$((CNT_REHEAL + 1))
        printf 'reheal: healed %s (%d)\n' "$(basename "$note")" "$CNT_REHEAL" >&2
    else
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
    fi
}

_recrystallize_one() {
    local note="$1"
    if [ "$REFRESH" != "true" ] && grep -q '^crystallized: true$' "$note" 2>/dev/null; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        return 0
    fi
    local sid jl
    sid="$(_note_fm session_id "$note")"
    jl="$(_find_transcript "$sid")"
    if [ -z "$jl" ]; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        return 0
    fi
    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # global set by the sourced lib
    if [ "${HAS_CONTENT:-0}" -eq 0 ]; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        return 0
    fi
    local avail_arg=""
    if [ "$DRY_RUN" = "true" ]; then
        avail_arg="--no-preflight"
    else
        if [ "$RECRYS_STOPPED" = "true" ] || { [ "$RECRYS_LIMIT" -gt 0 ] && [ "$CNT_RECRYS" -ge "$RECRYS_LIMIT" ]; }; then
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
            return 0
        fi
    fi
    if ! _claude_available $avail_arg; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        if [ "$DRY_RUN" != "true" ]; then
            RECRYS_STOPPED=true
            printf 'recrystallize: stopped, the crystallizer is unavailable (bank preflight, backend or launcher); the remaining notes are left for a later run\n' >&2
        fi
        return 0
    fi
    if [ "$DRY_RUN" = "true" ]; then
        CNT_RECRYS=$((CNT_RECRYS + 1))
        return 0
    fi
    if [ "$REFRESH" = "true" ]; then
        local h_before h_after
        h_before="$(_sha256 "$note" | awk '{print $1}')"
        CRYSTALLIZE_REFRESH=1 bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        h_after="$(_sha256 "$note" | awk '{print $1}')"
        if [ -n "$h_before" ] && [ -n "$h_after" ] && [ "$h_before" != "$h_after" ]; then
            CNT_RECRYS=$((CNT_RECRYS + 1))
            printf 'recrystallize: refreshed %s (%d)\n' "$(basename "$note")" "$CNT_RECRYS" >&2
        else
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        fi
    else
        bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        if grep -q '^crystallized: true$' "$note" 2>/dev/null; then
            CNT_RECRYS=$((CNT_RECRYS + 1))
            printf 'recrystallize: crystallized %s (%d)\n' "$(basename "$note")" "$CNT_RECRYS" >&2
        else
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        fi
    fi
}

_run_reheal() {
    local vault_root
    vault_root="$(resolve_vault_root "/reheal-no-config-placeholder" "$VAULT_REGISTRY" "$DRY_RUN")"
    if [ -z "$vault_root" ]; then
        printf 'backfill: reheal: vault unresolved (set --luna-vault-path or a registry default)\n' >&2
        exit 1
    fi
    # shellcheck disable=SC2088
    case "$vault_root" in "~/"*) vault_root="$_HOME/${vault_root#\~/}" ;; esac

    local mode="reheal"
    [ "$RECRYSTALLIZE" = "true" ] && mode="recrystallize"

    local sessions_dir="$vault_root/sessions"
    if [ ! -d "$sessions_dir" ]; then
        printf 'backfill: %s: no sessions/ under %s\n' "$mode" "$vault_root" >&2
        if [ "$mode" = "recrystallize" ]; then
            printf 'recrystallize: crystallized=0 skipped=0\n'
        else
            printf 'reheal: healed=0 inert=0 non-husk-skip=0\n'
        fi
        return 0
    fi

    find "$sessions_dir" -type f -name '*.md' 2>/dev/null > "$TMP_JSONL_LIST"

    local total scanned=0
    total="$(awk 'END{print NR}' "$TMP_JSONL_LIST" 2>/dev/null)"
    [ -n "$total" ] || total=0

    while IFS= read -r note; do
        [ -n "$note" ] || continue
        scanned=$((scanned + 1))
        if [ "$mode" = "recrystallize" ]; then
            _recrystallize_one "$note"
        else
            _reheal_one "$note"
        fi
        if [ "$PROGRESS_EVERY" -gt 0 ] && [ $((scanned % PROGRESS_EVERY)) -eq 0 ]; then
            if [ "$mode" = "recrystallize" ]; then
                printf 'recrystallize: scanned %d/%d (crystallized %d, skipped %d)\n' \
                    "$scanned" "$total" "$CNT_RECRYS" "$CNT_RECRYS_SKIP" >&2
            else
                printf 'reheal: scanned %d/%d (healed %d, inert %d, non-husk-skip %d)\n' \
                    "$scanned" "$total" "$CNT_REHEAL" "$CNT_REHEAL_INERT" "$CNT_REHEAL_SKIP" >&2
            fi
        fi
    done < "$TMP_JSONL_LIST"

    if [ "$mode" = "recrystallize" ]; then
        printf 'recrystallize: crystallized=%d skipped=%d' "$CNT_RECRYS" "$CNT_RECRYS_SKIP"
        [ "$RECRYS_LIMIT" -gt 0 ] && printf ' (--limit %d)' "$RECRYS_LIMIT"
        [ "$REFRESH" = "true" ] && printf ' (--refresh)'
        printf '\n'
    else
        printf 'reheal: healed=%d inert=%d non-husk-skip=%d\n' \
            "$CNT_REHEAL" "$CNT_REHEAL_INERT" "$CNT_REHEAL_SKIP"
    fi
}

if [ "$REHEAL" = "true" ] || [ "$RECRYSTALLIZE" = "true" ]; then
    _run_reheal
    exit 0
fi

_collect_jsonl_paths > "$TMP_JSONL_LIST"

while IFS= read -r jl; do
    [ -n "$jl" ] || continue
    _process_one "$jl"
done < "$TMP_JSONL_LIST"

printf 'backfill: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d\n' \
    "$CNT_NEW" "$CNT_LEDGER" "$CNT_INVAULT" "$CNT_OPTOUT" "$CNT_ORPHANED" "$CNT_UNDERMIN" "$CNT_HUSK"

if [ "$DRY_RUN" != "true" ] && [ "$CNT_NEW" -gt 0 ]; then
    printf '\nbackfill: %d new note(s) are mechanical (crystallized: false).\n' "$CNT_NEW"
    printf 'backfill: preview the crystallize cost, then run it (one real claude run per note):\n'
    printf '    bash scripts/luna/backfill-sessions.sh --recrystallize --dry-run   # count\n'
    printf '    bash scripts/luna/backfill-sessions.sh --recrystallize [--limit N] # apply\n'
    printf 'backfill: (add the same --all / --luna-vault-path / --vault-registry scope you used here).\n'
fi
