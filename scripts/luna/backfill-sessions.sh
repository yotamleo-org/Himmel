#!/usr/bin/env bash
# billed-exempt: no model call of its own; it sources the backend resolver to decide whether crystallize-note.sh can run, and that script makes the billed call
# backfill-sessions.sh — Render past Claude, Codex, and Antigravity transcripts into the luna vault.
#
# Usage: bash scripts/luna/backfill-sessions.sh [OPTIONS]
#
# Source flags (default = claude):
#   --source <list>                Harnesses: claude, codex, antigravity, hermes, or all
#                                  (comma-separated or repeatable; default: claude)
#   --hermes-dir <dir>             Hermes root (default: ~/.hermes)
#   --hermes-profile <name>        Allow this Hermes profile (repeatable)
#   --hermes-finalize              Read one on_session_finalize shell-hook event from stdin
#   --codex-sessions-dir <dir>     Override Codex sessions root (default: ${CODEX_HOME:-~/.codex}/sessions)
#   --antigravity-dir <dir>        Override Antigravity homes root
#                                  (default: ${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity)
#   --antigravity-profiles <file>  Override Antigravity profile registry JSON
#
# Scope flags (default = current project):
#   --all                  Process every project under the selected source roots
#   --project <path>       Process the project for the given repo path (repeatable)
#   --projects-dir <dir>   Override the Claude projects root (default: ~/.claude/projects)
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

# Source shared libs
_ST_LIB="$SCRIPT_DIR/../lib/session-transcript.sh"
_SN_LIB="$SCRIPT_DIR/../lib/session-note.sh"
_VR_LIB="$SCRIPT_DIR/../lib/vault-resolve.sh"
_PHI_LIB="$SCRIPT_DIR/../guardrails/phi-egress-lib.sh"
_SALUS_MARKED_PY="$SCRIPT_DIR/../handover/chief-kit/salus_marked.py"

for _lib in "$_ST_LIB" "$_SN_LIB" "$_VR_LIB" "$_PHI_LIB"; do
    # shellcheck source=/dev/null
    . "$_lib" || { printf 'backfill: cannot source %s\n' "$_lib" >&2; exit 1; }
done

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
DRY_RUN=false
INCLUDE_ORPHANED=false
SCOPE_ALL=false
ONLY_GLOB=""
EXCLUDE_GLOB=""
REHEAL=false
RECRYSTALLIZE=false
RECRYS_LIMIT=0
RECRYS_STOPPED=false   # a real recrystallize run found the crystallizer unavailable: later notes skip with no preflight
BACKEND_WARNED=false   # the unknown-backend reason is printed once per run, not per note
REFRESH=false
RULES_FILE=""
SRC_CLAUDE=false
SRC_CODEX=false
SRC_ANTIGRAVITY=false
SRC_HERMES=false
SRC_EXPLICIT=false
HERMES_FINALIZE=false
HERMES_PROFILES=()

# Progress cadence: print a periodic scan heartbeat to stderr every
# N notes during the reheal/recrystallize loop so a long run on a large vault
# (~800+ candidate notes, each globbing ~188 project dirs in _find_transcript) is
# observably-working, not silent-for-minutes. Overridable for tests only.
PROGRESS_EVERY="${BACKFILL_PROGRESS_EVERY:-50}"

# Home resolution (cross-platform)
if [ -n "${HOME:-}" ]; then
    _HOME="$HOME"
elif [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
    _HOME="$(cygpath -u "$USERPROFILE" 2>/dev/null || printf '%s' "$USERPROFILE")"
else
    _HOME="${USERPROFILE:-/tmp}"
fi

PROJECTS_DIR="$_HOME/.claude/projects"
CODEX_SESSIONS_DIR="${CODEX_HOME:-$_HOME/.codex}/sessions"
CODEX_ARCHIVED_DIR="${CODEX_HOME:-$_HOME/.codex}/archived_sessions"
ANTIGRAVITY_DIR="${T3CODE_HOME:-$_HOME/.t3}/userdata/providers/antigravity"
T3_DB="${T3CODE_HOME:-$_HOME/.t3}/userdata/statev2.sqlite"
ANTIGRAVITY_PROFILES_JSON="$SCRIPT_DIR/../t3/antigravity-profiles.json"
HERMES_DIR="$_HOME/.hermes"
STATE_FILE="$_HOME/.claude/luna-backfill-state.json"
VAULT_REGISTRY="$_HOME/.claude/luna-vaults.json"

# Project paths to process (newline-separated absolute paths built during arg parse)
EXPLICIT_PROJECTS_LIST=""
PROJECTS_DIR_OVERRIDE=""

_add_sources() {
    local raw="${1:-}" item rest
    [ -n "$raw" ] || { printf 'backfill: --source needs a value\n' >&2; exit 1; }
    rest="$raw"
    while :; do
        case "$rest" in
            *,*) item="${rest%%,*}"; rest="${rest#*,}" ;;
            *)   item="$rest"; rest="" ;;
        esac
        case "$item" in
            claude)      SRC_CLAUDE=true ;;
            codex)       SRC_CODEX=true ;;
            antigravity) SRC_ANTIGRAVITY=true ;;
            hermes)      SRC_HERMES=true ;;
            all)         SRC_CLAUDE=true; SRC_CODEX=true; SRC_ANTIGRAVITY=true; SRC_HERMES=true ;;
            *)
                printf 'backfill: unknown --source value: %s (expected claude, codex, antigravity, hermes, or all)\n' "$item" >&2
                exit 1
                ;;
        esac
        [ -n "$rest" ] || break
    done
    SRC_EXPLICIT=true
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --source)
            shift
            _add_sources "${1:-}"
            shift ;;
        --codex-sessions-dir)
            shift
            case "${1:-}" in "") printf 'backfill: --codex-sessions-dir needs a value\n' >&2; exit 1 ;; *) CODEX_SESSIONS_DIR="$1" ;; esac
            CODEX_ARCHIVED_DIR=""
            shift ;;
        --antigravity-dir)
            shift
            case "${1:-}" in "") printf 'backfill: --antigravity-dir needs a value\n' >&2; exit 1 ;; *) ANTIGRAVITY_DIR="$1" ;; esac
            shift ;;
        --antigravity-profiles)
            shift
            case "${1:-}" in "") printf 'backfill: --antigravity-profiles needs a value\n' >&2; exit 1 ;; *) ANTIGRAVITY_PROFILES_JSON="$1" ;; esac
            shift ;;
        --hermes-dir|--hermes-profile)
            option="$1"
            [ -n "${2:-}" ] || { printf 'backfill: %s needs a value\n' "$option" >&2; exit 1; }
            if [ "$option" = "--hermes-dir" ]; then
                HERMES_DIR="$2"
            else
                if [[ ! "$2" =~ ^[a-zA-Z0-9_-]+$ ]]; then
                    printf 'backfill: --hermes-profile requires one profile name\n' >&2
                    exit 1
                fi
                HERMES_PROFILES+=("$2")
            fi
            shift 2 ;;
        --hermes-finalize)
            HERMES_FINALIZE=true; shift ;;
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

if [ "$HERMES_FINALIZE" = "true" ]; then
    if [ "$SRC_EXPLICIT" = "true" ] || [ "$REHEAL" = "true" ] || [ "$RECRYSTALLIZE" = "true" ]; then
        printf 'backfill: --hermes-finalize is a standalone capture mode\n' >&2
        exit 1
    fi
    SRC_HERMES=true
    SRC_EXPLICIT=true
    SCOPE_ALL=true
fi

[ -n "$PROJECTS_DIR_OVERRIDE" ] && PROJECTS_DIR="$PROJECTS_DIR_OVERRIDE"
[ "$SRC_EXPLICIT" = "true" ] || SRC_CLAUDE=true

_resolve_abs_preserve_link() {
    local p="$1"
    case "$p" in
        *$'\n'*|*$'\r'*)
            printf 'backfill: invalid path containing newline\n' >&2
            return 1
            ;;
    esac
    python3 -I -c '
import os, re, sys
pwd, raw = sys.argv[1], sys.argv[2]
if "\x00" in raw or "\n" in raw or "\r" in raw:
    sys.stderr.write("backfill: invalid path\n")
    sys.exit(1)
if raw.startswith("/"):
    acc = []
    segs = raw.split("/")
else:
    acc = [c for c in pwd.split("/") if c]
    segs = raw.split("/")
for c in segs:
    if c in ("", "."):
        continue
    if c == "..":
        if not acc:
            continue
        cur = "/" + "/".join(acc)
        if os.path.islink(cur):
            sys.stderr.write(f"backfill: ERROR: cannot collapse .. across symlink: {raw}\n")
            sys.exit(1)
        if not os.path.isdir(cur):
            sys.stderr.write(f"backfill: ERROR: cannot collapse .. across missing or non-directory component: {raw}\n")
            sys.exit(1)
        if re.search(r"(^|[/.\\_-])(salus|phi)($|[/.\\_-])", acc[-1], re.I):
            sys.stderr.write(f"backfill: ERROR: cannot collapse .. across restricted path component: {raw}\n")
            sys.exit(1)
        acc.pop()
    else:
        acc.append(c)
print("/" + "/".join(acc), end="")
' "$PWD" "$p"
}

if [ "$SRC_CLAUDE" = "true" ] || [ "$REHEAL" = "true" ] || [ "$RECRYSTALLIZE" = "true" ]; then
    PROJECTS_DIR="$(_resolve_abs_preserve_link "$PROJECTS_DIR")" || exit 1
fi
if [ "$SRC_CODEX" = "true" ]; then
    CODEX_SESSIONS_DIR="$(_resolve_abs_preserve_link "$CODEX_SESSIONS_DIR")" || exit 1
    if [ -n "$CODEX_ARCHIVED_DIR" ]; then
        CODEX_ARCHIVED_DIR="$(_resolve_abs_preserve_link "$CODEX_ARCHIVED_DIR")" || exit 1
    fi
fi
if [ "$SRC_ANTIGRAVITY" = "true" ]; then
    ANTIGRAVITY_DIR="$(_resolve_abs_preserve_link "$ANTIGRAVITY_DIR")" || exit 1
fi
if [ "$SRC_HERMES" = "true" ]; then
    HERMES_DIR="$(_resolve_abs_preserve_link "$HERMES_DIR")" || exit 1
fi

# --refresh is a recrystallize-only modifier (re-consolidate already-crystallized
# notes); it is meaningless without --recrystallize.
if [ "$REFRESH" = "true" ] && [ "$RECRYSTALLIZE" != "true" ]; then
    printf 'backfill: --refresh requires --recrystallize\n' >&2
    exit 1
fi

# --rules <file>: operator rules/context appended to the crystallizer prompt.
# Validated readable; exported so the crystallize-note.sh calls in the reheal /
# recrystallize loops pick it up (env wins over any positional arg).
if [ -n "$RULES_FILE" ]; then
    [ -r "$RULES_FILE" ] || { printf 'backfill: --rules file not readable: %s\n' "$RULES_FILE" >&2; exit 1; }
    export CRYSTALLIZE_RULES_FILE="$RULES_FILE"
fi

# ---------------------------------------------------------------------------
# Temp files (cleaned up on exit)
# ---------------------------------------------------------------------------
# Per-vault session_id set cache: one file per resolved vault_hash,
# holding the session_id of every note already in that vault's sessions/ tree.
TMP_VAULTSETS_DIR="$(tmpdir 2>/dev/null)" || {
    printf 'backfill: cannot create private scratch directory\n' >&2
    exit 1
}
TMP_JSONL_LIST="$TMP_VAULTSETS_DIR/entries"
_cleanup() {
    rm -rf "$TMP_VAULTSETS_DIR" 2>/dev/null || true
}
trap _cleanup EXIT

# ---------------------------------------------------------------------------
# Path-to-project-slug (mirrors Claude Code's path->slug encoding)
# On Windows (cygpath available): convert POSIX -> Windows form first.
# Then replace EVERY non-alphanumeric char with - and strip leading -.
# Claude Code encodes a project dir as the cwd with every [^a-zA-Z0-9] char
# mapped to '-' (verified empirically against ~/.claude/projects: '.claude' ->
# '-claude', 'work_notes' -> 'work-notes'). Mapping only : \ / (the old
# behaviour) produced the wrong slug for any path containing a dot / underscore
# / space, so the project dir was never found and the whole project was silently
# skipped.
# ---------------------------------------------------------------------------
_path_to_slug() {
    local p="$1"
    if command -v cygpath >/dev/null 2>&1; then
        p="$(cygpath -w "$p" 2>/dev/null || printf '%s' "$p")"
    fi
    printf '%s' "$p" | awk '{gsub(/[^a-zA-Z0-9]/, "-"); gsub(/^-+/, ""); print}'
}

# ---------------------------------------------------------------------------
# Enumerate JSONL files in a project directory (portable glob)
# ---------------------------------------------------------------------------
_jsonl_in_dir() {
    local pd="$1"
    [ -d "$pd" ] || return 0
    if [ ! -r "$pd" ] || [ ! -x "$pd" ]; then
        printf 'backfill: ERROR: unreadable project dir: %s\n' "$pd" >&2
        return 1
    fi
    local f
    for f in "$pd"/*.jsonl; do
        if [ -f "$f" ]; then
            printf 'claude|%s\0' "$f" || return 1
        fi
    done
    return 0
}

# ---------------------------------------------------------------------------
# Collect all JSONL paths into TMP_JSONL_LIST (avoids pipe-subshell problem)
# ---------------------------------------------------------------------------
_collect_jsonl_paths() {
    if [ -n "$EXPLICIT_PROJECTS_LIST" ]; then
        local repo_path slug pdir
        while IFS= read -r repo_path; do
            [ -n "$repo_path" ] || continue
            slug="$(_path_to_slug "$repo_path")"
            pdir="${PROJECTS_DIR%/}/$slug"
            if [ -d "$pdir" ]; then
                _jsonl_in_dir "$pdir" || return 1
            else
                printf 'backfill: warning: no project dir for %s (slug=%s)\n' \
                    "$repo_path" "$slug" >&2
            fi
        done <<EOF
$EXPLICIT_PROJECTS_LIST
EOF
    elif [ "$SCOPE_ALL" = "true" ]; then
        [ -e "$PROJECTS_DIR" ] || return 0
        if [ ! -d "$PROJECTS_DIR" ] || [ ! -r "$PROJECTS_DIR" ] || [ ! -x "$PROJECTS_DIR" ]; then
            printf 'backfill: ERROR: unreadable projects dir: %s\n' "$PROJECTS_DIR" >&2
            return 1
        fi
        local d
        for d in "$PROJECTS_DIR"/*/; do
            [ -d "$d" ] || continue
            _jsonl_in_dir "${d%/}" || return 1
        done
    else
        local current_repo slug pdir
        current_repo="$(git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$PWD")"
        slug="$(_path_to_slug "$current_repo")"
        pdir="$PROJECTS_DIR/$slug"
        if [ -d "$pdir" ]; then
            _jsonl_in_dir "$pdir" || return 1
        else
            printf 'backfill: warning: no project dir for current repo (slug=%s)\n' \
                "$slug" >&2
        fi
    fi
    return 0
}

_collect_codex_paths() {
    local dir="$1"
    [ -n "$dir" ] && [ -e "$dir" ] || return 0
    if [ -L "$dir" ] || [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
        printf 'backfill: ERROR: unreadable or invalid codex sessions dir: %s\n' "$dir" >&2
        return 1
    fi
    local tmp_raw="$TMP_VAULTSETS_DIR/codex-raw.nul"
    if ! find "$dir" -type f \( -name 'rollout-*.jsonl' -o -name 'rollout-*.jsonl.zst' \) -print0 > "$tmp_raw"; then
        rm -f "$tmp_raw" 2>/dev/null || true
        printf 'backfill: ERROR: failed scanning codex sessions dir: %s\n' "$dir" >&2
        return 1
    fi
    if [ -s "$tmp_raw" ]; then
        python3 -I -c 'import sys; items = sorted(x for x in sys.stdin.buffer.read().split(b"\0") if x); sys.stdout.buffer.write(b"".join(b"codex|" + x + b"\0" for x in items))' < "$tmp_raw" || {
            rm -f "$tmp_raw" 2>/dev/null || true
            return 1
        }
    fi
    rm -f "$tmp_raw" 2>/dev/null || true
    return 0
}

_collect_antigravity_paths() {
    [ -e "$ANTIGRAVITY_DIR" ] || return 0
    if [ -L "$ANTIGRAVITY_DIR" ] || [ ! -d "$ANTIGRAVITY_DIR" ] || [ ! -r "$ANTIGRAVITY_DIR" ] || [ ! -x "$ANTIGRAVITY_DIR" ]; then
        printf 'backfill: ERROR: unreadable or invalid antigravity dir: %s\n' "$ANTIGRAVITY_DIR" >&2
        return 1
    fi
    local pdir acp brain conv sysgen logs pick
    for pdir in "$ANTIGRAVITY_DIR"/*; do
        [ -d "$pdir" ] && [ ! -L "$pdir" ] || continue
        if [ ! -r "$pdir" ] || [ ! -x "$pdir" ]; then
            printf 'backfill: ERROR: unreadable antigravity profile dir: %s\n' "$pdir" >&2
            return 1
        fi
        acp="$pdir/antigravity-acp"
        [ -d "$acp" ] && [ ! -L "$acp" ] || continue
        if [ ! -r "$acp" ] || [ ! -x "$acp" ]; then
            printf 'backfill: ERROR: unreadable antigravity acp dir: %s\n' "$acp" >&2
            return 1
        fi
        brain="$acp/brain"
        [ -d "$brain" ] && [ ! -L "$brain" ] || continue
        if [ ! -r "$brain" ] || [ ! -x "$brain" ]; then
            printf 'backfill: ERROR: unreadable antigravity brain dir: %s\n' "$brain" >&2
            return 1
        fi
        for conv in "$brain"/*; do
            [ -d "$conv" ] && [ ! -L "$conv" ] || continue
            if [ ! -r "$conv" ] || [ ! -x "$conv" ]; then
                printf 'backfill: ERROR: unreadable antigravity conversation dir: %s\n' "$conv" >&2
                return 1
            fi
            sysgen="$conv/.system_generated"
            [ -d "$sysgen" ] && [ ! -L "$sysgen" ] || continue
            if [ ! -r "$sysgen" ] || [ ! -x "$sysgen" ]; then
                printf 'backfill: ERROR: unreadable antigravity system dir: %s\n' "$sysgen" >&2
                return 1
            fi
            logs="$sysgen/logs"
            [ -d "$logs" ] && [ ! -L "$logs" ] || continue
            if [ ! -r "$logs" ] || [ ! -x "$logs" ]; then
                printf 'backfill: ERROR: unreadable antigravity logs dir: %s\n' "$logs" >&2
                return 1
            fi
            if [ -f "$logs/transcript_full.jsonl" ] && [ ! -L "$logs/transcript_full.jsonl" ]; then
                pick="$logs/transcript_full.jsonl"
            elif [ -f "$logs/transcript.jsonl" ] && [ ! -L "$logs/transcript.jsonl" ]; then
                pick="$logs/transcript.jsonl"
            else
                continue
            fi
            printf 'antigravity|%s\0' "$pick" || return 1
        done
    done
    return 0
}

_collect_all_entries() {
    if [ "$SRC_CLAUDE" = "true" ]; then
        _collect_jsonl_paths || return 1
    fi
    if [ "$SRC_CODEX" = "true" ]; then
        _collect_codex_paths "$CODEX_SESSIONS_DIR" || return 1
        _collect_codex_paths "$CODEX_ARCHIVED_DIR" || return 1
    fi
    if [ "$SRC_ANTIGRAVITY" = "true" ]; then
        _collect_antigravity_paths || return 1
    fi
}

# ---------------------------------------------------------------------------
# Cross-platform ISO 8601 -> Unix epoch (jq; bash 3.2-safe)
# ---------------------------------------------------------------------------
_ts_to_epoch() {
    local ts="$1"
    [ -z "$ts" ] && { printf '0'; return; }
    printf '%s' "$ts" \
        | jq -Rr 'sub("[.][0-9]+";"") | sub("\\+00:00$";"Z") | strptime("%Y-%m-%dT%H:%M:%SZ") | mktime' \
        2>/dev/null \
    || printf '0'
}

# Compute DURATION_SECONDS / DURATION_MINUTES from first+last timestamps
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

# ---------------------------------------------------------------------------
# Portable sha256 helper (sha256sum on Linux/Windows; shasum -a 256 on macOS)
# ---------------------------------------------------------------------------
_sha256() {
    sha256sum "$@" 2>/dev/null || shasum -a 256 "$@" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Ledger helpers — flat file: one "<vault_hash>:<session_id>" line per entry
# ---------------------------------------------------------------------------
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
    grep -qxF -- "${vhash}:${session_id}" "$STATE_FILE" 2>/dev/null
}

_ledger_add() {
    local vault_root="$1" session_id="$2"
    [ "$DRY_RUN" = "true" ] && return
    local vhash
    vhash="$(_vault_hash "$vault_root")"
    printf '%s\n' "${vhash}:${session_id}" >> "$STATE_FILE"
}

# ---------------------------------------------------------------------------
# Vault session_id set — dedup against live-captured notes.
# The ledger only tracks sessions backfill itself imported; a note written live
# by end-session-wiki.sh is invisible to it, and the filename-collision check in
# _process_one almost never fires because the live hook names notes by session-
# END time + repo-branch slug while backfill uses transcript-START time + repo-
# only slug. So we scan the resolved vault's existing notes' `session_id:`
# frontmatter into a per-vault set and skip a session already captured live.
# Lazily built (only when a session first reaches the check for that vault) and
# cached per run — existence of the set file == "already scanned".
# ---------------------------------------------------------------------------
_vault_set_file() { # <vault_hash>
    printf '%s/%s' "$TMP_VAULTSETS_DIR" "$1"
}

_vault_set_build() { # <vault_root> <vault_hash>
    local vault_root="$1" vhash="$2" setf
    setf="$(_vault_set_file "$vhash")"
    [ -e "$setf" ] && return 0   # already scanned this vault this run
    : > "$setf"
    local sessions_dir="$vault_root/sessions"
    [ -d "$sessions_dir" ] || return 0   # nothing to scan
    # session_id lines only appear in frontmatter in practice; bound the match to
    # lines starting exactly "session_id: " and strip that prefix. Portable
    # find -exec grep {} + (no GNU-only flags). Format contract: the single
    # emitter of this line is render_session_note (scripts/lib/session-note.sh),
    # column-0 `session_id: <id>` — the same shape the filename-collision check
    # in _process_one greps. If the note template ever changes that line, update
    # both call sites together.
    { find "$sessions_dir" -type f -name '*.md' \
        -exec grep -h '^session_id: ' {} + ; } 2>/dev/null \
        | sed 's/^session_id: //' > "$setf"
    # Broken-scan visibility: an EMPTY set for a vault
    # that visibly holds notes means the dedup is inactive for this vault
    # (failed/partial scan, or frontmatter drift) and duplicates are possible
    # again — say so instead of silently degrading. stderr advisory only.
    if [ ! -s "$setf" ] \
        && [ -n "$(find "$sessions_dir" -type f -name '*.md' 2>/dev/null | head -n 1)" ]; then
        printf 'backfill: warning: no session_id frontmatter found under %s — already-in-vault dedup inactive for this vault (duplicates possible)\n' \
            "$sessions_dir" >&2
    fi
    return 0
}

_vault_set_has() { # <vault_hash> <session_id>
    local setf
    setf="$(_vault_set_file "$1")"
    [ -f "$setf" ] || return 1
    grep -qxF "$2" "$setf" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Slugify for filenames (bash 3.2-safe via awk)
# ---------------------------------------------------------------------------
_slugify() {
    printf '%s' "$1" | awk '{
        v = tolower($0)
        gsub(/[^a-z0-9]+/, "-", v)
        gsub(/^-+/, "", v)
        gsub(/-+$/, "", v)
        print v
    }'
}

# Normalize path separators to /
_norm_path() {
    case "$1" in
        [A-Za-z]:\\*|\\\\*)
            printf '%s' "$1" | awk '{gsub(/\\/, "/"); print}'
            ;;
        *)
            printf '%s' "$1"
            ;;
    esac
}

# Get min_duration_seconds from config (default 60)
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

# --only / --exclude glob check (patterns are intentionally unquoted globs)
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

_name_is_restricted_scope() {
    local v="$1"
    [ -n "$v" ] || return 1
    printf '%s' "$v" | awk '{
        s = tolower($0)
        if (s ~ /(^|[\/\\._-])(salus|phi)($|[\/\\._-])/) exit 0
        exit 1
    }'
}

_path_is_valid_abs() {
    local p="$1"
    case "$p" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$p/" in
        */../*) return 1 ;;
    esac
    case "$p" in
        *$'\n'*|*$'\r'*) return 1 ;;
    esac
    return 0
}

_folder_is_allowed() {
    local p="$1" real_p="" common_git="" primary_dir="" phi_rc=0 salus_rc=0
    _path_is_valid_abs "$p" || return 1
    _name_is_restricted_scope "$p" && return 1
    real_p="$(_guard_phi_canon "$p")"
    [ -n "$real_p" ] && _name_is_restricted_scope "$real_p" && return 1
    [ -r "$_SALUS_MARKED_PY" ] || return 1
    command -v python3 >/dev/null 2>&1 || return 1
    if [ -d "$p" ]; then
        local git_out="" git_rc=0
        git_out="$(LC_ALL=C git -C "$p" rev-parse --git-common-dir 2>&1)" || git_rc=$?
        if [ "$git_rc" -eq 0 ] && [ -n "$git_out" ]; then
            case "$git_out" in
                /*) common_git="$git_out" ;;
                *)  common_git="$(_canon_dir "$p/$git_out")" ;;
            esac
            primary_dir="$(dirname "$common_git")"
            _name_is_restricted_scope "$primary_dir" && return 1
            if [ "$primary_dir" != "$p" ] && [ "$primary_dir" != "$real_p" ]; then
                local p_phi_rc=0 p_salus_rc=0
                _guard_phi_decision "$primary_dir" >/dev/null 2>&1 || p_phi_rc=$?
                case "$p_phi_rc" in
                    0|3) ;;
                    *) return 1 ;;
                esac
                python3 -I "$_SALUS_MARKED_PY" salus "$primary_dir" </dev/null >/dev/null 2>&1 || p_salus_rc=$?
                [ "$p_salus_rc" -eq 10 ] || return 1
            fi
        else
            case "$git_out" in
                *"not a git repository"*) ;;
                *) return 1 ;;
            esac
        fi
    fi
    _guard_phi_decision "$p" >/dev/null 2>&1 || phi_rc=$?
    case "$phi_rc" in
        0|3) ;;
        *) return 1 ;;
    esac
    python3 -I "$_SALUS_MARKED_PY" salus "$p" </dev/null >/dev/null 2>&1 || salus_rc=$?
    [ "$salus_rc" -eq 10 ] || return 1
    return 0
}

AGY_PROFILES_LOADED=0
AGY_PROFILES_OK=0
AGY_ALLOWED_HASHES=""

_load_agy_profiles() {
    [ "$AGY_PROFILES_LOADED" -eq 1 ] && return 0
    AGY_PROFILES_LOADED=1
    AGY_PROFILES_OK=0
    AGY_ALLOWED_HASHES=""
    [ ! -L "$ANTIGRAVITY_PROFILES_JSON" ] && [ -f "$ANTIGRAVITY_PROFILES_JSON" ] && [ -r "$ANTIGRAVITY_PROFILES_JSON" ] || return 1
    local names bare_h p h
    names="$(jq -r '
        if (type == "object") and (.profiles | type == "object") then
            if ([.profiles | keys[] | ((explode | index(0) != null) or test("[\\n\\r]"))] | any) then error("invalid")
            else .profiles | keys[] end
        else error("invalid") end
    ' "$ANTIGRAVITY_PROFILES_JSON" 2>/dev/null)" || return 1
    bare_h="$(printf '%s' "antigravity" | _sha256 | awk '{print $1}')"
    [ "${#bare_h}" -eq 64 ] || return 1
    AGY_ALLOWED_HASHES="${bare_h}:antigravity
"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        _name_is_restricted_scope "$p" && continue
        h="$(printf '%s' "antigravity_${p}" | _sha256 | awk '{print $1}')"
        [ "${#h}" -eq 64 ] || continue
        AGY_ALLOWED_HASHES="${AGY_ALLOWED_HASHES}${h}:${p}
"
    done <<EOF
$names
EOF
    AGY_PROFILES_OK=1
    return 0
}

_agy_profile_allowed() {
    local jl="$1" pdir phex
    _load_agy_profiles || return 1
    [ "$AGY_PROFILES_OK" -eq 1 ] || return 1
    case "$jl" in
        */antigravity-acp/brain/*/.system_generated/logs/*) ;;
        *) return 1 ;;
    esac
    pdir="${jl%%/antigravity-acp/brain/*}"
    phex="$(basename "$pdir")"
    case "$phex" in
        ''|*[!0-9a-f]*) return 1 ;;
    esac
    [ "${#phex}" -eq 64 ] || return 1
    case "
$AGY_ALLOWED_HASHES" in
        *"
${phex}:"*) ;;
        *) return 1 ;;
    esac
    _folder_is_allowed "$pdir" || return 1
    return 0
}

_agy_t3_folders() {
    local jl="$1" session_id="$2" pdir
    pdir="${jl%%/antigravity-acp/brain/*}"
    [ -f "$T3_DB" ] && [ ! -L "$T3_DB" ] || return 1
    python3 -I "$SCRIPT_DIR/t3-session-folders.py" "$T3_DB" "$(basename "$pdir")" "$session_id"
}

_canon_dir() {
    local p="$1" target="$1"
    [ -n "$p" ] || return 0
    case "$p" in
        *$'\n'*|*$'\r'*) return 1 ;;
        /*) ;;
        *) target="./$p" ;;
    esac
    if [ -d "$target" ]; then
        (CDPATH='' cd -P -- "$target" 2>/dev/null && pwd -P) || printf '%s' "${p%/}"
    else
        printf '%s' "${p%/}"
    fi
}

_path_within_target() {
    local p="$1" t="$2"
    [ "$p" = "$t" ] && return 0
    case "$t" in
        /) case "$p" in /*) ;; *) return 1 ;; esac ;;
        *) case "$p" in "$t"/*) ;; *) return 1 ;; esac ;;
    esac
    if [ -d "$p" ]; then
        local p_top="" t_top="" p_top_c="" t_top_c=""
        p_top="$(LC_ALL=C git -C "$p" rev-parse --show-toplevel 2>/dev/null || true)"
        if [ -z "$p_top" ] && [ "$(LC_ALL=C git -C "$p" rev-parse --is-bare-repository 2>/dev/null || true)" = "true" ]; then
            return 1
        fi
        if [ -n "$p_top" ]; then
            p_top_c="$(_canon_dir "$p_top")"
            if [ "$p_top_c" != "$t" ]; then
                t_top="$(LC_ALL=C git -C "$t" rev-parse --show-toplevel 2>/dev/null || true)"
                t_top_c="$(_canon_dir "$t_top")"
                [ -n "$t_top_c" ] && [ "$p_top_c" = "$t_top_c" ] || return 1
            fi
        fi
    fi
    return 0
}

_matches_project_scope() {
    local cwd_norm="$1" target target_canon cwd_canon
    [ "$SCOPE_ALL" = "true" ] && return 0
    cwd_canon="$(_canon_dir "$cwd_norm")"
    if [ -n "$EXPLICIT_PROJECTS_LIST" ]; then
        local matched=1
        while IFS= read -r target; do
            [ -n "$target" ] || continue
            target_canon="$(_canon_dir "$target")"
            if _path_within_target "$cwd_canon" "$target_canon"; then
                matched=0
                break
            fi
        done <<EOF
$EXPLICIT_PROJECTS_LIST
EOF
        return "$matched"
    fi
    target="$(git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$PWD")"
    target_canon="$(_canon_dir "$target")"
    _path_within_target "$cwd_canon" "$target_canon"
}

_snapshot_transcript() {
    local root_dir="$1" src="$2" dst="$3" expected_parent="$4"
    python3 -I -c '
import errno, os, shutil, stat, sys
root, src, dst, exp_parent = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
for v in (root, src):
    if "\x00" in v or "\n" in v or "\r" in v:
        sys.exit(2)
prefix = "/" if root == "/" else root.rstrip("/") + "/"
if not src.startswith(prefix):
    sys.exit(2)
rel = src[len(prefix):]
parts = rel.split("/")
if not parts or any(p in ("", ".", "..") for p in parts):
    sys.exit(2)
o_dir = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
o_leaf = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_BINARY", 0)
policy_errnos = {errno.ELOOP, errno.ENOTDIR, errno.ENOENT, errno.EISDIR, errno.EACCES, errno.EPERM}
if hasattr(errno, "ENXIO"):
    policy_errnos.add(errno.ENXIO)
def check_markers_fd(dfd):
    for m in (".salus", ".salus-profile"):
        try:
            os.stat(m, dir_fd=dfd, follow_symlinks=False)
            sys.exit(2)
        except OSError as e:
            if e.errno != errno.ENOENT:
                sys.exit(2)
use_dir_fd = (
    os.open in getattr(os, "supports_dir_fd", set())
    and os.stat in getattr(os, "supports_dir_fd", set())
    and os.stat in getattr(os, "supports_follow_symlinks", set())
)
if not use_dir_fd:
    sys.stderr.write("backfill: scope-skip: python3 lacks dir_fd/follow_symlinks support for safe transcript snapshot\n")
    sys.exit(2)
cur_fd = -1
leaf_fd = -1
try:
    try:
        cur_fd = os.open(root, o_dir)
    except OSError as e:
        if e.errno in policy_errnos:
            sys.exit(2)
        sys.stderr.write(f"backfill: ERROR: snapshot open root failed: {e}\n")
        sys.exit(1)
    check_markers_fd(cur_fd)
    for part in parts[:-1]:
        try:
            nxt = os.open(part, o_dir, dir_fd=cur_fd)
        except OSError as e:
            if e.errno in policy_errnos:
                sys.exit(2)
            sys.stderr.write(f"backfill: ERROR: snapshot open dir failed: {e}\n")
            sys.exit(1)
        os.close(cur_fd)
        cur_fd = nxt
        check_markers_fd(cur_fd)
    st_parent = os.fstat(cur_fd)
    if f"{st_parent.st_dev}:{st_parent.st_ino}" != exp_parent:
        sys.exit(2)
    try:
        leaf_fd = os.open(parts[-1], o_leaf, dir_fd=cur_fd)
    except OSError as e:
        if e.errno in policy_errnos:
            sys.exit(2)
        sys.stderr.write(f"backfill: ERROR: snapshot open file failed: {e}\n")
        sys.exit(1)
    st_leaf = os.fstat(leaf_fd)
    if not stat.S_ISREG(st_leaf.st_mode):
        sys.exit(2)
    try:
        with os.fdopen(leaf_fd, "rb") as fin, open(dst, "wb") as fout:
            leaf_fd = -1
            shutil.copyfileobj(fin, fout)
    except OSError as e:
        sys.stderr.write(f"backfill: ERROR: snapshot copy failed: {e}\n")
        sys.exit(1)
finally:
    if leaf_fd >= 0:
        os.close(leaf_fd)
    if cur_fd >= 0:
        os.close(cur_fd)
' "$root_dir" "$src" "$dst" "$expected_parent"
}

_cwd_is_opted_out() {
    local p="$1" cfg="" git_top="" enabled=""
    [ -n "$p" ] && [ -d "$p" ] || return 1
    cfg="$p/.claude/end-session-wiki.json"
    if [ -r "$cfg" ]; then
        enabled="$(jq -r 'if has("enabled") then .enabled else true end' "$cfg" 2>/dev/null)"
        [ "$enabled" = "false" ] && return 0
    fi
    git_top="$(git -C "$p" rev-parse --show-toplevel 2>/dev/null || true)"
    if [ -n "$git_top" ] && [ "$git_top" != "$p" ]; then
        cfg="$git_top/.claude/end-session-wiki.json"
        if [ -r "$cfg" ]; then
            enabled="$(jq -r 'if has("enabled") then .enabled else true end' "$cfg" 2>/dev/null)"
            [ "$enabled" = "false" ] && return 0
        fi
    fi
    return 1
}

_extract_session_meta() {
    local harness="$1" orig_jl="$2" snap_jl="$3" after_brain
    META_SESSION_ID=""
    META_PRIMARY_CWD=""
    META_ALL_CWDS=""
    META_ALL_PROFILES=""

    case "$harness" in
        claude)
            META_SESSION_ID="$(basename "$orig_jl" .jsonl)"
            case "$META_SESSION_ID" in
                *$'\n'*|*$'\r'*) META_SESSION_ID="" ;;
            esac
            if ! META_ALL_CWDS="$(jq -Rr '
                select(test("^\\s*$") | not)
                | (try fromjson catch "__BAD_JSON__")
                | if type != "object" then "__BAD_CWD__"
                  elif has("cwd") and .cwd != null and .cwd != "" then
                      (if (.cwd | type) == "string" and ((.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .cwd else "__BAD_CWD__" end)
                  else empty end
            ' "$snap_jl" 2>/dev/null | awk '!seen[$0]++')"; then
                META_ALL_CWDS="__BAD_CWD__"
            fi
            ;;
        codex)
            META_SESSION_ID="$(jq -Rnr '
                first(
                    inputs | select(test("^\\s*$") | not)
                    | (try fromjson catch empty) | objects
                    | select(.type == "session_meta" and (.payload | type) == "object")
                    | if (.payload | has("id")) and .payload.id != null and .payload.id != "" then
                          (if (.payload.id | type) == "string" and ((.payload.id | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.id else "__BAD_SESSION_ID__" end)
                      elif (.payload | has("session_id")) and .payload.session_id != null and .payload.session_id != "" then
                          (if (.payload.session_id | type) == "string" and ((.payload.session_id | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.session_id else "__BAD_SESSION_ID__" end)
                      else empty end
                ) // empty
            ' "$snap_jl" 2>/dev/null || true)"
            if [ "$META_SESSION_ID" = "__BAD_SESSION_ID__" ]; then
                META_SESSION_ID=""
            else
                [ -n "$META_SESSION_ID" ] || META_SESSION_ID="$(basename "${orig_jl%.zst}" .jsonl)"
                case "$META_SESSION_ID" in
                    *$'\n'*|*$'\r'*) META_SESSION_ID="" ;;
                esac
            fi
            if ! META_ALL_PROFILES="$(jq -Rr '
                select(test("^\\s*$") | not)
                | (try fromjson catch "__BAD_JSON__")
                | if type != "object" then "__BAD_PROFILE__"
                  else
                    (if (.payload | type) == "object" and (.payload | has("profile")) and .payload.profile != null and .payload.profile != "" then
                        (if (.payload.profile | type) == "string" and ((.payload.profile | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.profile else "__BAD_PROFILE__" end)
                     else empty end),
                    (if has("profile") and .profile != null and .profile != "" then
                        (if (.profile | type) == "string" and ((.profile | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .profile else "__BAD_PROFILE__" end)
                     else empty end)
                  end
            ' "$snap_jl" 2>/dev/null | awk '!seen[$0]++')"; then
                META_ALL_PROFILES="__BAD_PROFILE__"
            fi
            if ! META_ALL_CWDS="$(jq -Rr '
                select(test("^\\s*$") | not)
                | (try fromjson catch "__BAD_JSON__")
                | if type != "object" then "__BAD_CWD__"
                  else
                    (if (.payload | type) == "object" and (.payload | has("cwd")) and .payload.cwd != null and .payload.cwd != "" then
                        (if (.payload.cwd | type) == "string" and ((.payload.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.cwd else "__BAD_CWD__" end)
                     else empty end),
                    (if has("cwd") and .cwd != null and .cwd != "" then
                        (if (.cwd | type) == "string" and ((.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .cwd else "__BAD_CWD__" end)
                     else empty end)
                  end
            ' "$snap_jl" 2>/dev/null | awk '!seen[$0]++')"; then
                META_ALL_CWDS="__BAD_CWD__"
            fi
            ;;
        antigravity)
            after_brain="${orig_jl#*/antigravity-acp/brain/}"
            META_SESSION_ID="${after_brain%%/*}"
            case "$META_SESSION_ID" in
                ''|.|..|*/*|*$'\n'*|*$'\r'*) META_SESSION_ID="" ;;
            esac
            if ! META_ALL_PROFILES="$(jq -Rr '
                select(test("^\\s*$") | not)
                | (try fromjson catch "__BAD_JSON__")
                | if type != "object" then "__BAD_PROFILE__"
                  else
                    (if has("profile") and .profile != null and .profile != "" then
                        (if (.profile | type) == "string" and ((.profile | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .profile else "__BAD_PROFILE__" end)
                     else empty end),
                    (if (.metadata | type) == "object" and (.metadata | has("profile")) and .metadata.profile != null and .metadata.profile != "" then
                        (if (.metadata.profile | type) == "string" and ((.metadata.profile | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .metadata.profile else "__BAD_PROFILE__" end)
                     else empty end),
                    (if (.payload | type) == "object" and (.payload | has("profile")) and .payload.profile != null and .payload.profile != "" then
                        (if (.payload.profile | type) == "string" and ((.payload.profile | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.profile else "__BAD_PROFILE__" end)
                     else empty end)
                  end
            ' "$snap_jl" 2>/dev/null | awk '!seen[$0]++')"; then
                META_ALL_PROFILES="__BAD_PROFILE__"
            fi
            if ! META_ALL_CWDS="$(jq -Rr '
                select(test("^\\s*$") | not)
                | (try fromjson catch "__BAD_JSON__")
                | if type != "object" then "__BAD_CWD__"
                  else
                    (if has("cwd") and .cwd != null and .cwd != "" then
                        (if (.cwd | type) == "string" and ((.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .cwd else "__BAD_CWD__" end)
                     else empty end),
                    (if (.metadata | type) == "object" and (.metadata | has("cwd")) and .metadata.cwd != null and .metadata.cwd != "" then
                        (if (.metadata.cwd | type) == "string" and ((.metadata.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .metadata.cwd else "__BAD_CWD__" end)
                     else empty end),
                    (if (.payload | type) == "object" and (.payload | has("cwd")) and .payload.cwd != null and .payload.cwd != "" then
                        (if (.payload.cwd | type) == "string" and ((.payload.cwd | (explode | index(0) != null) or test("[\\n\\r]")) | not) then .payload.cwd else "__BAD_CWD__" end)
                     else empty end),
                    (if has("workspacePaths") and .workspacePaths != null then
                        (if (.workspacePaths | type) == "array" then
                            (.workspacePaths[] | if type == "string" and length > 0 and (((explode | index(0) != null) or test("[\\n\\r]")) | not) then . else "__BAD_CWD__" end)
                         else "__BAD_CWD__" end)
                     else empty end),
                    (if has("workspace_paths") and .workspace_paths != null then
                        (if (.workspace_paths | type) == "array" then
                            (.workspace_paths[] | if type == "string" and length > 0 and (((explode | index(0) != null) or test("[\\n\\r]")) | not) then . else "__BAD_CWD__" end)
                         else "__BAD_CWD__" end)
                     else empty end)
                  end
            ' "$snap_jl" 2>/dev/null | awk '!seen[$0]++')"; then
                META_ALL_CWDS="__BAD_CWD__"
            fi
            ;;
    esac

    META_PRIMARY_CWD="$(printf '%s\n' "$META_ALL_CWDS" | head -n1)"
}

_seen_in_run_file() {
    printf '%s/seen-%s' "$TMP_VAULTSETS_DIR" "$1"
}

_seen_in_run_has() {
    local sf
    sf="$(_seen_in_run_file "$1")"
    [ -f "$sf" ] || return 1
    grep -qxF -- "$2" "$sf" 2>/dev/null
}

_seen_in_run_add() {
    local sf
    sf="$(_seen_in_run_file "$1")"
    printf '%s\n' "$2" >> "$sf"
}

# ---------------------------------------------------------------------------
# Counters (must live in the main shell, not a pipe subshell)
# ---------------------------------------------------------------------------
CNT_NEW=0
CNT_LEDGER=0
CNT_INVAULT=0
CNT_OPTOUT=0
CNT_ORPHANED=0
CNT_UNDERMIN=0
CNT_HUSK=0
CNT_SCOPE=0

CNT_CLAUDE_NEW=0; CNT_CLAUDE_LEDGER=0; CNT_CLAUDE_INVAULT=0; CNT_CLAUDE_OPTOUT=0
CNT_CLAUDE_ORPHANED=0; CNT_CLAUDE_UNDERMIN=0; CNT_CLAUDE_HUSK=0; CNT_CLAUDE_SCOPE=0

CNT_CODEX_NEW=0; CNT_CODEX_LEDGER=0; CNT_CODEX_INVAULT=0; CNT_CODEX_OPTOUT=0
CNT_CODEX_ORPHANED=0; CNT_CODEX_UNDERMIN=0; CNT_CODEX_HUSK=0; CNT_CODEX_SCOPE=0

CNT_AGY_NEW=0; CNT_AGY_LEDGER=0; CNT_AGY_INVAULT=0; CNT_AGY_OPTOUT=0
CNT_AGY_ORPHANED=0; CNT_AGY_UNDERMIN=0; CNT_AGY_HUSK=0; CNT_AGY_SCOPE=0

CNT_HERMES_NEW=0; CNT_HERMES_LEDGER=0; CNT_HERMES_INVAULT=0; CNT_HERMES_OPTOUT=0
CNT_HERMES_ORPHANED=0; CNT_HERMES_UNDERMIN=0; CNT_HERMES_HUSK=0; CNT_HERMES_SCOPE=0

_bump_counter() {
    local h="$1" f="$2" d="${3:-1}"
    case "$f" in
        new)      CNT_NEW=$((CNT_NEW + d)) ;;
        ledger)   CNT_LEDGER=$((CNT_LEDGER + d)) ;;
        invault)  CNT_INVAULT=$((CNT_INVAULT + d)) ;;
        optout)   CNT_OPTOUT=$((CNT_OPTOUT + d)) ;;
        orphaned) CNT_ORPHANED=$((CNT_ORPHANED + d)) ;;
        undermin) CNT_UNDERMIN=$((CNT_UNDERMIN + d)) ;;
        husk)     CNT_HUSK=$((CNT_HUSK + d)) ;;
        scope)    CNT_SCOPE=$((CNT_SCOPE + d)) ;;
    esac
    case "${h}:${f}" in
        claude:new)      CNT_CLAUDE_NEW=$((CNT_CLAUDE_NEW + d)) ;;
        claude:ledger)   CNT_CLAUDE_LEDGER=$((CNT_CLAUDE_LEDGER + d)) ;;
        claude:invault)  CNT_CLAUDE_INVAULT=$((CNT_CLAUDE_INVAULT + d)) ;;
        claude:optout)   CNT_CLAUDE_OPTOUT=$((CNT_CLAUDE_OPTOUT + d)) ;;
        claude:orphaned) CNT_CLAUDE_ORPHANED=$((CNT_CLAUDE_ORPHANED + d)) ;;
        claude:undermin) CNT_CLAUDE_UNDERMIN=$((CNT_CLAUDE_UNDERMIN + d)) ;;
        claude:husk)     CNT_CLAUDE_HUSK=$((CNT_CLAUDE_HUSK + d)) ;;
        claude:scope)    CNT_CLAUDE_SCOPE=$((CNT_CLAUDE_SCOPE + d)) ;;
        codex:new)       CNT_CODEX_NEW=$((CNT_CODEX_NEW + d)) ;;
        codex:ledger)    CNT_CODEX_LEDGER=$((CNT_CODEX_LEDGER + d)) ;;
        codex:invault)   CNT_CODEX_INVAULT=$((CNT_CODEX_INVAULT + d)) ;;
        codex:optout)    CNT_CODEX_OPTOUT=$((CNT_CODEX_OPTOUT + d)) ;;
        codex:orphaned)  CNT_CODEX_ORPHANED=$((CNT_CODEX_ORPHANED + d)) ;;
        codex:undermin)  CNT_CODEX_UNDERMIN=$((CNT_CODEX_UNDERMIN + d)) ;;
        codex:husk)      CNT_CODEX_HUSK=$((CNT_CODEX_HUSK + d)) ;;
        codex:scope)     CNT_CODEX_SCOPE=$((CNT_CODEX_SCOPE + d)) ;;
        antigravity:new)      CNT_AGY_NEW=$((CNT_AGY_NEW + d)) ;;
        antigravity:ledger)   CNT_AGY_LEDGER=$((CNT_AGY_LEDGER + d)) ;;
        antigravity:invault)  CNT_AGY_INVAULT=$((CNT_AGY_INVAULT + d)) ;;
        antigravity:optout)   CNT_AGY_OPTOUT=$((CNT_AGY_OPTOUT + d)) ;;
        antigravity:orphaned) CNT_AGY_ORPHANED=$((CNT_AGY_ORPHANED + d)) ;;
        antigravity:undermin) CNT_AGY_UNDERMIN=$((CNT_AGY_UNDERMIN + d)) ;;
        antigravity:husk)     CNT_AGY_HUSK=$((CNT_AGY_HUSK + d)) ;;
        antigravity:scope)    CNT_AGY_SCOPE=$((CNT_AGY_SCOPE + d)) ;;
        hermes:new) CNT_HERMES_NEW=$((CNT_HERMES_NEW + d)) ;;
        hermes:ledger) CNT_HERMES_LEDGER=$((CNT_HERMES_LEDGER + d)) ;;
        hermes:invault) CNT_HERMES_INVAULT=$((CNT_HERMES_INVAULT + d)) ;;
        hermes:optout) CNT_HERMES_OPTOUT=$((CNT_HERMES_OPTOUT + d)) ;;
        hermes:orphaned) CNT_HERMES_ORPHANED=$((CNT_HERMES_ORPHANED + d)) ;;
        hermes:undermin) CNT_HERMES_UNDERMIN=$((CNT_HERMES_UNDERMIN + d)) ;;
        hermes:husk) CNT_HERMES_HUSK=$((CNT_HERMES_HUSK + d)) ;;
        hermes:scope) CNT_HERMES_SCOPE=$((CNT_HERMES_SCOPE + d)) ;;
    esac
}

# ---------------------------------------------------------------------------
# Process one JSONL file (called from main shell loop — counters propagate)
# ---------------------------------------------------------------------------
_process_one() {
    local harness="$1" jl="$2" root_dir="" jl_dir="" parent_id=""

    if ! _path_is_valid_abs "$jl"; then
        _bump_counter "$harness" scope 1
        return 0
    fi

    if [ -L "$jl" ] || [ ! -f "$jl" ] || [ ! -r "$jl" ]; then
        _bump_counter "$harness" scope 1
        return 0
    fi

    case "$harness" in
        claude)      root_dir="$PROJECTS_DIR" ;;
        codex)
            root_dir="$CODEX_SESSIONS_DIR"
            case "$jl" in "$CODEX_ARCHIVED_DIR"/*) [ -z "$CODEX_ARCHIVED_DIR" ] || root_dir="$CODEX_ARCHIVED_DIR" ;; esac
            ;;
        antigravity) root_dir="$ANTIGRAVITY_DIR" ;;
    esac

    jl_dir="${jl%/*}"
    [ -n "$jl_dir" ] || jl_dir="/"
    parent_id="$(python3 -I -c 'import os, stat, sys
st = os.lstat(sys.argv[1])
if not stat.S_ISDIR(st.st_mode):
    sys.exit(1)
print(f"{st.st_dev}:{st.st_ino}")' "$jl_dir" 2>/dev/null)" || {
        _bump_counter "$harness" scope 1
        return 0
    }

    if ! _folder_is_allowed "$jl_dir"; then
        _bump_counter "$harness" scope 1
        return 0
    fi

    if [ "$harness" = "antigravity" ]; then
        if ! _agy_profile_allowed "$jl"; then
            _bump_counter "$harness" scope 1
            return 0
        fi
    fi

    local snap="$TMP_VAULTSETS_DIR/snap.jsonl" snap_rc=0
    rm -f "$snap" 2>/dev/null || true
    _snapshot_transcript "$root_dir" "$jl" "$snap" "$parent_id" || snap_rc=$?
    if [ "$snap_rc" -eq 2 ]; then
        rm -f "$snap" 2>/dev/null || true
        _bump_counter "$harness" scope 1
        return 0
    elif [ "$snap_rc" -ne 0 ]; then
        rm -f "$snap" 2>/dev/null || true
        exit 1
    fi

    if [ "$harness" = "codex" ] && [[ "$jl" = *.jsonl.zst ]]; then
        if ! command -v zstd >/dev/null 2>&1; then
            printf 'backfill: zstd is required for compressed Codex archives\n' >&2
            exit 1
        fi
        if ! zstd -q -d -c -- "$snap" > "$snap.decoded"; then
            rm -f "$snap" "$snap.decoded"
            _bump_counter "$harness" scope 1
            return 0
        fi
        mv -f "$snap.decoded" "$snap" || exit 1
    fi

    _extract_session_meta "$harness" "$jl" "$snap"
    local session_id="$META_SESSION_ID"
    if [ -z "$session_id" ]; then
        rm -f "$snap" 2>/dev/null || true
        _bump_counter "$harness" scope 1
        return 0
    fi

    if [ "$harness" = "antigravity" ] && [ -z "$META_ALL_CWDS" ]; then
        META_ALL_CWDS="$(_agy_t3_folders "$jl" "$session_id")" || META_ALL_CWDS=""
        META_PRIMARY_CWD="$(printf '%s\n' "$META_ALL_CWDS" | head -n1)"
    fi

    if [ -n "$META_ALL_PROFILES" ]; then
        local prof_ok=1 prof_val
        while IFS= read -r prof_val; do
            [ -n "$prof_val" ] || continue
            if [ "$prof_val" = "__BAD_PROFILE__" ] || _name_is_restricted_scope "$prof_val"; then
                prof_ok=0
                break
            fi
        done <<EOF
$META_ALL_PROFILES
EOF
        if [ "$prof_ok" -ne 1 ]; then
            rm -f "$snap" 2>/dev/null || true
            _bump_counter "$harness" scope 1
            return 0
        fi
    fi

    local cwd_raw="$META_PRIMARY_CWD" cwd="" p_norm=""
    if [ -n "$META_ALL_CWDS" ]; then
        local scope_ok=1 p_raw
        while IFS= read -r p_raw; do
            [ -n "$p_raw" ] || continue
            if [ "$p_raw" = "__BAD_CWD__" ] || _name_is_restricted_scope "$p_raw"; then
                scope_ok=0
                break
            fi
            p_norm="$(_norm_path "$p_raw")"
            if ! _folder_is_allowed "$p_norm"; then
                scope_ok=0
                break
            fi
        done <<EOF
$META_ALL_CWDS
EOF
        if [ "$scope_ok" -ne 1 ]; then
            rm -f "$snap" 2>/dev/null || true
            _bump_counter "$harness" scope 1
            return 0
        fi
        cwd="$(_norm_path "$cwd_raw")"
    else
        if [ "$harness" != "claude" ]; then
            rm -f "$snap" 2>/dev/null || true
            _bump_counter "$harness" scope 1
            return 0
        fi
    fi

    if [ "$harness" != "claude" ]; then
        if ! _matches_project_scope "$cwd"; then
            rm -f "$snap" 2>/dev/null || true
            return 0
        fi
    fi

    _write_session "$harness" "$session_id" "$cwd" "$cwd_raw" "$META_ALL_CWDS" "$snap"
}

_write_session() {
    local harness="$1" session_id="$2" cwd="$3" cwd_raw="$4" all_cwds="$5" snap="$6"
    local source="${harness}-backfill"
    [ "$HERMES_FINALIZE" != true ] || source="hermes"
    # Parse transcript (sets FIRST_TS, LAST_TS, LAST_ASSISTANT, COMMANDS, TRANSCRIPT_READABLE)
    parse_session_transcript "$snap"
    rm -f "$snap" 2>/dev/null || true
    # shellcheck disable=SC2153  # globals set by the sourced session-transcript.sh lib
    local first_ts="$FIRST_TS" last_ts="$LAST_TS"
    # shellcheck disable=SC2153
    local last_assistant="$LAST_ASSISTANT" commands="$COMMANDS"
    # shellcheck disable=SC2153
    local transcript_readable="$TRANSCRIPT_READABLE"
    # shellcheck disable=SC2153
    local has_content="$HAS_CONTENT"

    # Husk-skip gate: a transcript with no salvageable content would
    # render a content-free "Transcript unavailable" husk note (FILES_COUNT is
    # always 0 in backfill, so the live hook's files_touched term doesn't apply).
    # Skip it — this is what kills the same-minute collision flood.
    if [ "${has_content:-0}" -eq 0 ]; then
        _bump_counter "$harness" husk 1
        return 0
    fi

    if [ -z "$cwd" ]; then
        _bump_counter "$harness" scope 1
        return 0
    fi

    # Resolve repo context
    local repo_path="" repo_config="" repo_name="" worktree_abs="" git_top=""
    if [ -n "$cwd" ] && [ -d "$cwd" ]; then
        repo_path="$cwd"
        git_top="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)"
        repo_name="$(git -C "$cwd" remote get-url origin 2>/dev/null \
            | awk -F'/' '{p=$NF; sub(/\.git$/, "", p); print p}' || true)"
        if [ -z "$repo_name" ]; then
            if [ -n "$git_top" ]; then
                repo_name="$(basename "$git_top")"
            else
                repo_name="$(basename "$cwd")"
            fi
        fi
        if [ -f "$cwd/.claude/end-session-wiki.json" ]; then
            repo_config="$cwd/.claude/end-session-wiki.json"
        elif [ -n "$git_top" ] && [ -f "$git_top/.claude/end-session-wiki.json" ]; then
            repo_config="$git_top/.claude/end-session-wiki.json"
        else
            repo_config="$cwd/.claude/end-session-wiki.json"
        fi
        worktree_abs="$cwd"
    else
        # Orphaned cwd
        if [ "$INCLUDE_ORPHANED" = "false" ]; then
            _bump_counter "$harness" orphaned 1
            return 0
        fi
        repo_name="$(printf '%s' "$cwd_raw" | awk -F'[/\\\\]' '{print $NF}')"
        [ -z "$repo_name" ] && repo_name="orphaned"
        repo_config=""
        worktree_abs=""
    fi

    # --only / --exclude
    if [ -n "$repo_path" ] && ! _should_include_repo "$repo_path"; then
        return 0
    fi

    # Opt-out: enabled:false
    local opted_out=0 opt_p_raw opt_p_norm
    while IFS= read -r opt_p_raw; do
        [ -n "$opt_p_raw" ] || continue
        opt_p_norm="$(_norm_path "$opt_p_raw")"
        if _cwd_is_opted_out "$opt_p_norm"; then
            opted_out=1
            break
        fi
    done <<EOF
$all_cwds
EOF
    if [ "$opted_out" -eq 1 ]; then
        _bump_counter "$harness" optout 1
        return 0
    fi

    # Vault resolution.
    # Pass the config path only when it points at a real readable file — the
    # resolver is fail-closed on a readable-but-empty path (like /dev/null).
    # For orphaned sessions (no config) use a non-existent path so the resolver
    # falls through to LUNA_VAULT_PATH / registry default.
    local cfg_arg="/backfill-no-config-placeholder"
    [ -n "$repo_config" ] && [ -r "$repo_config" ] && cfg_arg="$repo_config"
    local vault_root
    vault_root="$(resolve_vault_root "$cfg_arg" "$VAULT_REGISTRY" "$DRY_RUN")"
    if [ -z "$vault_root" ]; then
        printf 'backfill: skipped %s (vault unresolved)\n' "$session_id" >&2
        return 0
    fi
    # Expand leading ~/
    # shellcheck disable=SC2088
    case "$vault_root" in "~/"*) vault_root="$_HOME/${vault_root#\~/}" ;; esac

    local vhash
    vhash="$(_vault_hash "$vault_root")"

    # Idempotency
    if _ledger_has "$vault_root" "$session_id" || _seen_in_run_has "$vhash" "$session_id"; then
        _bump_counter "$harness" ledger 1
        return 0
    fi

    # Already-in-vault: a session captured live by end-session-wiki.sh
    # is absent from the (backfill-only) ledger, so it slips past the check above.
    # Scan the vault's existing notes once (lazy, cached per vault) and skip a
    # session already present. Self-healing: ledger the hit so a later run skips it
    # via the cheap ledger check without re-hitting the scan path (NOT under
    # --dry-run — _ledger_add is dry-run-guarded, but the read-only scan still runs
    # so --dry-run counts already-in-vault correctly).
    _vault_set_build "$vault_root" "$vhash"
    if _vault_set_has "$vhash" "$session_id"; then
        _bump_counter "$harness" invault 1
        _ledger_add "$vault_root" "$session_id"
        return 0
    fi

    # Min-duration
    local min_dur
    min_dur="$(_get_min_duration "${repo_config:-}")"
    _compute_backfill_duration "$first_ts" "$last_ts"
    if [ -n "$first_ts" ] && [ "$DURATION_SECONDS" -lt "$min_dur" ] 2>/dev/null; then
        _bump_counter "$harness" undermin 1
        return 0
    fi

    # Count new
    _bump_counter "$harness" new 1
    if [ "$DRY_RUN" = "true" ]; then
        _seen_in_run_add "$vhash" "$session_id"
        return 0
    fi

    # Compute output path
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

    # CREATE-only — resolve filename collision with suffix-dedup loop.
    local suffix=2
    while [ -e "$abs_path" ]; do
        if grep -Fxq -- "session_id: ${session_id}" "$abs_path" 2>/dev/null; then
            _ledger_add "$vault_root" "$session_id"
            _seen_in_run_add "$vhash" "$session_id"
            _bump_counter "$harness" new -1
            _bump_counter "$harness" ledger 1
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
            _bump_counter "$harness" new -1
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
        SOURCE="$source" \
        LAST_ASSISTANT="$last_assistant" \
        TRANSCRIPT_READABLE="$transcript_readable" \
        KEPT_COMMANDS="${KEPT_COMMANDS:-}" \
        render_session_note
    )"

    mkdir -p "${vault_root}/${rel_dir}" 2>/dev/null || true
    local written=false staged
    if [ "$harness" = hermes ]; then
        if staged="$(mktemp "${vault_root}/${rel_dir}/.hermes-note.XXXXXXXX")"; then
            if printf '%s' "$markdown" > "$staged" &&
                python3 -I -c 'import os, sys; os.link(*sys.argv[1:])' "$staged" "$abs_path"; then
                written=true
            fi
            rm -f "$staged"
        fi
    elif printf '%s' "$markdown" > "$abs_path"; then
        written=true
    fi
    if [ "$written" = true ]; then
        _ledger_add "$vault_root" "$session_id"
        _seen_in_run_add "$vhash" "$session_id"
    else
        printf 'backfill: ERROR: write failed: %s\n' "$abs_path" >&2
        _bump_counter "$harness" new -1
    fi
}

_hermes_store() {
    local profile="$1" home="$2" requested_id="${3:-}" row id cwd repo owner
    local store_dir parent_id allowed
    local rows="$TMP_VAULTSETS_DIR/hermes-rows"
    local snap="$TMP_VAULTSETS_DIR/snap.jsonl"
    local helper="$SCRIPT_DIR/hermes-session-store.py"
    for allowed in ${HERMES_PROFILES[@]+"${HERMES_PROFILES[@]}"}; do
        [ "$allowed" != "$profile" ] || break
    done
    parent_id="$(python3 -I -c 'import os, stat, sys
st = os.lstat(sys.argv[1])
if not stat.S_ISDIR(st.st_mode):
    sys.exit(1)
print(f"{st.st_dev}:{st.st_ino}")' "$home" 2>/dev/null)" || parent_id=""
    if [ "${allowed:-}" != "$profile" ] || _name_is_restricted_scope "$profile" ||
        [ -z "$parent_id" ] || ! _folder_is_allowed "$home"; then
        _bump_counter hermes scope
        return 0
    fi
    store_dir="$TMP_VAULTSETS_DIR/hermes-store"
    mkdir -m 700 "$store_dir" || exit 1
    local db="$store_dir/state.db"
    if ! python3 -I "$helper" snapshot "$home" "$store_dir" "$parent_id" ||
        ! python3 -I "$helper" list "$db" "$requested_id" > "$rows"; then
        printf 'backfill: Hermes store unavailable for profile %s\n' "$profile" >&2
        rm -rf "$store_dir"
        _bump_counter hermes scope
        return 0
    fi
    if [ -n "$requested_id" ] && [ ! -s "$rows" ]; then
        rm -rf "$store_dir"
        _bump_counter hermes scope
        return 0
    fi
    while IFS= read -r row; do
        id="$(jq -er '.[0] | strings | select(test("^[-a-zA-Z0-9_:.]+\\z"))' <<< "$row")" || id=""
        cwd="$(jq -er '.[1] | strings | select(test("[[:cntrl:]]") | not)' <<< "$row")" || cwd=""
        owner="$(jq -er '.[2] | strings | select(test("^[-a-zA-Z0-9_]+\\z"))' <<< "$row")" || owner=""
        repo="$(jq -er '.[5] | if . == null then "" else strings end | select(test("[[:cntrl:]]") | not)' <<< "$row")" || repo="__BAD_CWD__"
        if [ -z "$id" ] || [ "$owner" != "$profile" ] || [ ! -d "$cwd" ] ||
            ! _folder_is_allowed "$cwd" ||
            { [ -n "$repo" ] && { [ ! -d "$repo" ] || ! _folder_is_allowed "$repo"; }; }; then
            _bump_counter hermes scope
            continue
        fi
        _matches_project_scope "$cwd" || continue
        if _cwd_is_opted_out "$cwd" || { [ -n "$repo" ] && _cwd_is_opted_out "$repo"; }; then
            _bump_counter hermes optout
            continue
        fi
        if ! python3 -I "$helper" reply "$db" "$row" > "$snap"; then
            _bump_counter hermes scope
            continue
        fi
        _write_session hermes "$id" "$cwd" "$cwd" "$cwd" "$snap"
    done < "$rows"
    rm -f "$rows" "$snap"
    rm -rf "$store_dir"
}

_process_hermes() {
    local profile home session event routed_home="${HERMES_HOME:-}"
    if [ "$HERMES_FINALIZE" = true ]; then
        if ! event="$(jq -s -e -r '
            if length == 1 then .[0] else empty end
            | select(.hook_event_name == "on_session_finalize")
            | select((.profile | strings | test("^[-a-zA-Z0-9_]+\\z"))
                 and (.session_id | strings | test("^[-a-zA-Z0-9_:.]+\\z")))
            | [.profile, .session_id] | @tsv
        ')"; then
            _bump_counter hermes scope
            return 0
        fi
        IFS=$'\t' read -r profile session <<< "$event"
        home="$HERMES_DIR"
        [ "$profile" = default ] || home="$home/profiles/$profile"
        if [ "${routed_home%/}" != "$home" ]; then
            _bump_counter hermes scope
            return 0
        fi
        _hermes_store "$profile" "$home" "$session"
        return
    fi
    if [ -e "$HERMES_DIR/state.db" ] || [ -L "$HERMES_DIR/state.db" ]; then
        _hermes_store default "$HERMES_DIR"
    fi
    for home in "$HERMES_DIR"/profiles/*; do
        if [ -e "$home/state.db" ] || [ -L "$home/state.db" ]; then
            _hermes_store "${home##*/}" "$home"
        fi
    done
}

# ===========================================================================
# Reheal mode — recover husk notes already in the vault.
# ===========================================================================
CNT_REHEAL=0
CNT_REHEAL_INERT=0
CNT_REHEAL_SKIP=0
CNT_RECRYS=0
CNT_RECRYS_SKIP=0

# Read a frontmatter field's value from a note (between the first two `---`
# lines). Echoes the value (may be empty); nothing if the key is absent.
_note_fm() { # <field> <note>
    awk -v key="$1" '
        /^---$/ { c++; if (c==2) exit; next }
        c==1 && $0 ~ "^"key":" { sub("^"key": ?", "", $0); print; exit }
    ' "$2" 2>/dev/null
}

# Husk-note predicate (note-level, distinct from the transcript-level
# HAS_CONTENT gate): crystallized is NOT true AND the Raw Conversation carries
# the literal "_Transcript unavailable._" AND the Files Touched section is
# exactly "_None._".  Returns 0 (husk) / 1 (not a husk).
_is_husk_note() { # <note>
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

# Locate the transcript JSONL for a session_id under PROJECTS_DIR/*/<id>.jsonl.
# Echoes the first match; nothing if none.
_find_transcript() { # <session_id>
    local sid="$1" d cand
    [ -n "$sid" ] || return 1
    for d in "$PROJECTS_DIR"/*/; do
        cand="${d}${sid}.jsonl"
        [ -f "$cand" ] && { printf '%s' "$cand"; return 0; }
    done
    return 1
}

# Can crystallize-note.sh launch?  It follows the crystallizer's backend rule: an
# explicit CRYSTALLIZE_BACKEND wins, else HIMMEL_API_LANE=on means claude-api, else
# claude-cli. A launcher (the test override or a `claude` binary) is needed either way.
# The subscription path also needs a passing bank preflight, pinned to the native bank
# as crystallize-note.sh pins it; `--no-preflight` (a dry run only counts) skips that
# call, so a dry run never runs one per note. claude-api needs the lane on with a named account (never auto).
_claude_available() { # [--no-preflight]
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

# Mechanical re-render fallback (no claude): overwrite the husk note in place
# from the now-content-bearing transcript, preserving the note's identity
# frontmatter.  Stays crystallized: false (no LLM synthesis).
_mechanical_reheal() { # <note> <transcript>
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
    # Guarded, atomic overwrite (this clobbers an existing note, unlike the
    # create path): refuse an empty render, write to a temp, and promote with
    # mv only on success — a failed/partial write never truncates the husk.
    [ -n "$markdown" ] || return 1
    local tmp="${note}.reheal.$$"
    # prim-ok: the temp is named by PID and takes the umask mode; atomic_write would reset it to 0600
    if printf '%s' "$markdown" > "$tmp" 2>/dev/null && mv -f "$tmp" "$note" 2>/dev/null; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null || true
    return 1
}

# Reheal one note: skip non-husks; for a husk, find its transcript, and if that
# transcript now has content, heal it (crystallizer or mechanical re-render);
# otherwise leave it as-is (inert).
_reheal_one() { # <note>
    local note="$1"
    if ! _is_husk_note "$note"; then
        CNT_REHEAL_SKIP=$((CNT_REHEAL_SKIP + 1))
        return 0
    fi

    local sid jl
    sid="$(_note_fm session_id "$note")"
    jl="$(_find_transcript "$sid")"
    if [ -z "$jl" ]; then
        # Transcript gone — cannot recover.
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
        return 0
    fi

    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # global set by the sourced lib
    if [ "${HAS_CONTENT:-0}" -eq 0 ]; then
        # Genuinely contentless transcript — leave the husk as-is.
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
        return 0
    fi

    # Recoverable in principle (a content-bearing transcript). In dry-run this is
    # the count the operator wants — how many husks could be lifted.
    if [ "$DRY_RUN" = "true" ]; then
        CNT_REHEAL=$((CNT_REHEAL + 1))
        return 0
    fi

    # Apply. The husk predicate clears only two ways:
    #   * the LLM crystallizer sets `crystallized: true`, OR
    #   * a mechanical re-render produces a real Raw Conversation, which needs a
    #     non-empty final assistant turn (a tool/thinking-only transcript still
    #     renders "_Transcript unavailable._", so a mechanical pass cannot lift
    #     it out of husk-hood — only the crystallizer can).
    local healed=0
    # shellcheck disable=SC2153  # LAST_ASSISTANT set by parse_session_transcript
    if _claude_available; then
        # Trust the crystallizer when claude is available. Synchronous (not
        # detached): reheal is a batch op, one note at a time; crystallize-note.sh
        # is idempotent and fail-open. If it does NOT clear the husk (cap / race /
        # error), LEAVE the note as-is for a later run — never mechanically
        # overwrite after a claude attempt, which could clobber a partial LLM edit.
        bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        _is_husk_note "$note" || healed=1
    elif [ -n "${LAST_ASSISTANT:-}" ]; then
        # No claude: a mechanical re-render recovers a real Summary/Commands and
        # clears the husk (the prose turn fills Raw Conversation). Guarded write —
        # only counts healed when the overwrite actually succeeds.
        if _mechanical_reheal "$note" "$jl"; then healed=1; fi
    fi
    if [ "$healed" -eq 1 ]; then
        CNT_REHEAL=$((CNT_REHEAL + 1))
        # Per-note line: show each heal as it lands on a real run.
        printf 'reheal: healed %s (%d)\n' "$(basename "$note")" "$CNT_REHEAL" >&2
    else
        # Couldn't clear the husk this run (crystallizer unavailable/failed, or
        # no claude AND no prose turn). Left byte-unchanged — idempotent; a later
        # run with claude available can still crystallize it.
        CNT_REHEAL_INERT=$((CNT_REHEAL_INERT + 1))
    fi
}

# ===========================================================================
# Recrystallize mode — crystallize ANY note with crystallized != true
# that has a recoverable (content-bearing) transcript, NOT just husks. --reheal is
# husk-only (crystallized!=true AND "_Transcript unavailable._" AND Files None), so
# it SKIPS content-bearing-but-uncrystallized notes — which is the common shape of
# both an F1-affected live note and a backfilled prose-session note. This mode
# closes that gap. Crystallization needs the LLM (a mechanical re-render stays
# crystallized:false), so a missing `claude` skips rather than degrades.
# ===========================================================================
_recrystallize_one() { # <note>
    local note="$1"
    # Already crystallized -> nothing to do (idempotent), UNLESS --refresh
    # re-consolidates already-crystallized notes too.
    if [ "$REFRESH" != "true" ] && grep -q '^crystallized: true$' "$note" 2>/dev/null; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
        return 0
    fi
    local sid jl
    sid="$(_note_fm session_id "$note")"
    jl="$(_find_transcript "$sid")"
    if [ -z "$jl" ]; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))   # transcript gone — can't crystallize
        return 0
    fi
    parse_session_transcript "$jl"
    # shellcheck disable=SC2153  # global set by the sourced lib
    if [ "${HAS_CONTENT:-0}" -eq 0 ]; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))   # no salvageable content to distil
        return 0
    fi
    local avail_arg=""
    if [ "$DRY_RUN" = "true" ]; then
        avail_arg="--no-preflight"   # a dry run only counts: no preflight per note
    else
        # A real run tests --limit (the token-cost guard; remaining notes are recoverable
        # on a later run) and a stopped run BEFORE the availability check, because each
        # real preflight is a live usage fetch and a note past the limit must cost none.
        if [ "$RECRYS_STOPPED" = "true" ] || { [ "$RECRYS_LIMIT" -gt 0 ] && [ "$CNT_RECRYS" -ge "$RECRYS_LIMIT" ]; }; then
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))
            return 0
        fi
    fi
    if ! _claude_available $avail_arg; then
        CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))   # recrystallize is LLM-only
        if [ "$DRY_RUN" != "true" ]; then
            RECRYS_STOPPED=true   # the bank or backend said no: do not ask again for every remaining note
            printf 'recrystallize: stopped, the crystallizer is unavailable (bank preflight, backend or launcher); the remaining notes are left for a later run\n' >&2
        fi
        return 0
    fi
    # Dry-run reports the FULL recoverable count (limit not applied) so the operator
    # can size --limit batches against the real token cost.
    if [ "$DRY_RUN" = "true" ]; then
        CNT_RECRYS=$((CNT_RECRYS + 1))
        return 0
    fi
    # Synchronous (not detached): batch op, one note at a time; crystallize-note.sh
    # is idempotent + fail-open.
    if [ "$REFRESH" = "true" ]; then
        # Refresh re-runs an already-crystallized note, so the "did the flag flip"
        # test can't detect success (it was already true). Count a real run by a
        # note-content-hash change instead (same portable _sha256 helper).
        local h_before h_after
        h_before="$(_sha256 "$note" | awk '{print $1}')"
        CRYSTALLIZE_REFRESH=1 bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        h_after="$(_sha256 "$note" | awk '{print $1}')"
        # Benign race: a concurrent live-hook crystallization of the SAME note
        # could flip the hash between these two reads and get counted as a refresh
        # here. Acceptable for a batch op — worst case a +1 miscount in the summary,
        # never data loss (the crystallizer is idempotent + snapshot-restoring).
        if [ -n "$h_before" ] && [ -n "$h_after" ] && [ "$h_before" != "$h_after" ]; then
            CNT_RECRYS=$((CNT_RECRYS + 1))
            printf 'recrystallize: refreshed %s (%d)\n' "$(basename "$note")" "$CNT_RECRYS" >&2
        else
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))   # no-op/cap/error — left for a later run
        fi
    else
        # Count crystallized only when the flag actually flips (false -> true).
        bash "$SCRIPT_DIR/crystallize-note.sh" "$note" "$jl" || true
        if grep -q '^crystallized: true$' "$note" 2>/dev/null; then
            CNT_RECRYS=$((CNT_RECRYS + 1))
            # Per-note line: on a real run, show each crystallization as
            # it lands so --limit chunk progress is visible note-by-note. stderr only;
            # the machine-parseable summary stays on stdout.
            printf 'recrystallize: crystallized %s (%d)\n' "$(basename "$note")" "$CNT_RECRYS" >&2
        else
            CNT_RECRYS_SKIP=$((CNT_RECRYS_SKIP + 1))   # cap/race/error — left for a later run
        fi
    fi
}

# Enumerate husk-candidate notes (all sessions/**/*.md) into TMP_JSONL_LIST.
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

    # Collect note paths first (avoid the pipe-subshell counter problem).
    find "$sessions_dir" -type f -name '*.md' 2>/dev/null > "$TMP_JSONL_LIST"

    # Total candidate count drives the X/total heartbeat below. Perf follow-up
    # (NOT built here): _find_transcript globs all ~188 project dirs
    # per note -> the scan is O(notes * projectdirs); a one-time project-dir index
    # (session_id -> path) would cut it to O(N + projectdirs).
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
        # Periodic heartbeat to stderr: every PROGRESS_EVERY notes,
        # report scanned X/total + running counts so a multi-minute run is
        # observably alive. Summary line (stdout) is unaffected.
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

# ---------------------------------------------------------------------------
# Main: collect paths to temp file, then loop in main shell (no pipe!)
# ---------------------------------------------------------------------------
_collect_all_entries > "$TMP_JSONL_LIST" || exit 1

while IFS= read -r -d '' entry; do
    [ -n "$entry" ] || continue
    _entry_harness="${entry%%|*}"
    _entry_path="${entry#*|}"
    [ -n "$_entry_path" ] || continue
    _process_one "$_entry_harness" "$_entry_path"
done < "$TMP_JSONL_LIST"

if [ "$SRC_HERMES" = true ]; then
    _process_hermes
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if [ "$SRC_CLAUDE" = "true" ]; then
    printf 'backfill[claude]: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d scope-skip=%d\n' \
        "$CNT_CLAUDE_NEW" "$CNT_CLAUDE_LEDGER" "$CNT_CLAUDE_INVAULT" "$CNT_CLAUDE_OPTOUT" "$CNT_CLAUDE_ORPHANED" "$CNT_CLAUDE_UNDERMIN" "$CNT_CLAUDE_HUSK" "$CNT_CLAUDE_SCOPE"
fi
if [ "$SRC_CODEX" = "true" ]; then
    printf 'backfill[codex]: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d scope-skip=%d\n' \
        "$CNT_CODEX_NEW" "$CNT_CODEX_LEDGER" "$CNT_CODEX_INVAULT" "$CNT_CODEX_OPTOUT" "$CNT_CODEX_ORPHANED" "$CNT_CODEX_UNDERMIN" "$CNT_CODEX_HUSK" "$CNT_CODEX_SCOPE"
fi
if [ "$SRC_ANTIGRAVITY" = "true" ]; then
    printf 'backfill[antigravity]: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d scope-skip=%d\n' \
        "$CNT_AGY_NEW" "$CNT_AGY_LEDGER" "$CNT_AGY_INVAULT" "$CNT_AGY_OPTOUT" "$CNT_AGY_ORPHANED" "$CNT_AGY_UNDERMIN" "$CNT_AGY_HUSK" "$CNT_AGY_SCOPE"
fi
if [ "$SRC_HERMES" = "true" ]; then
    printf 'backfill[hermes]: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d scope-skip=%d\n' \
        "$CNT_HERMES_NEW" "$CNT_HERMES_LEDGER" "$CNT_HERMES_INVAULT" "$CNT_HERMES_OPTOUT" "$CNT_HERMES_ORPHANED" "$CNT_HERMES_UNDERMIN" "$CNT_HERMES_HUSK" "$CNT_HERMES_SCOPE"
fi
printf 'backfill: new=%d already-in-ledger=%d already-in-vault=%d opt-out-skip=%d orphaned-skip=%d under-min=%d husk-skip=%d scope-skip=%d\n' \
    "$CNT_NEW" "$CNT_LEDGER" "$CNT_INVAULT" "$CNT_OPTOUT" "$CNT_ORPHANED" "$CNT_UNDERMIN" "$CNT_HUSK" "$CNT_SCOPE"

# Crystallization nudge: plain backfill writes
# MECHANICAL notes (crystallized: false) — only the live end-session hook and the
# crystallize passes run the LLM crystallizer. Auto-spawning it per imported note
# during a bulk `--all` import would fan out an unbounded number of billed
# `claude` runs, so backfill deliberately does NOT; instead it points the operator
# at the explicit, concurrency-capped, idempotent pass. A backfilled prose-session
# note is content-bearing (NOT a husk), so `--recrystallize` (not `--reheal`,
# which is husk-only) is the mode that crystallizes it. Printed only when notes
# landed.
if [ "$HERMES_FINALIZE" != true ] && [ "$DRY_RUN" != "true" ] && [ "$CNT_NEW" -gt 0 ]; then
    printf '\nbackfill: %d new note(s) are mechanical (crystallized: false).\n' "$CNT_NEW"
    printf 'backfill: preview the crystallize cost, then run it (one real claude run per note):\n'
    printf '    bash scripts/luna/backfill-sessions.sh --recrystallize --dry-run   # count\n'
    printf '    bash scripts/luna/backfill-sessions.sh --recrystallize [--limit N] # apply\n'
    printf 'backfill: (add the same --all / --luna-vault-path / --vault-registry scope you used here).\n'
fi
