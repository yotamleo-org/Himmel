#!/usr/bin/env bash
# billed-exempt: an operator one-shot wrapper; the billed call is refresh-graph-map.sh, which carries its own marker
# graph-refresh.sh — operator-invoked ONE-SHOT graphify refresh for the luna
# and/or himmel corpora.
#
# WHY: refresh-graph-map.sh is the fence-safe incremental refresh
# runner for ONE corpus, and graphmap-cadence.sh arms a DAILY
# scheduler that fires it per corpus. But an operator refreshing BOTH graphs on
# demand (off the cadence, ad hoc) had to reconstruct the canonical per-corpus
# argument sets by reading the cadence script — the title/slug/tag literals, the
# luna-vs-himmel corpus-root asymmetry (luna extracts the VAULT, himmel extracts
# the HIMMEL REPO, BOTH publish their curated MOC into the vault's 60-Maps/), and
# the fixed claude-api backend. This wrapper is that missing one-shot: it encodes
# the per-corpus argument sets ONCE (identical literals to the cadence's
# bat_payload/cron_payload) and fires refresh-graph-map.sh per corpus serially.
#
# This is a LEAN-INVOKE operator command (a slash command the operator runs on
# demand), NOT a hook and NOT a cadence. It owns NO safety itself — the runner
# (refresh-graph-map.sh) owns the fence (scratchpad copy, never a live vault),
# the per-out-dir promote lock, the freshness manifest,
# and the host-path guard. This wrapper just resolves the vault,
# builds the per-corpus argv, and fires.
#
# SERIAL, never concurrent: luna then himmel, mirroring the cadence's stagger
# rationale. The two corpora use different out-dirs, so no shared lock serializes
# them — a deliberate serial run here is the operator-side guard against two
# back-to-back extractions piling onto the backend at once.
#
# TIMEOUT CALIBRATION lives in refresh-graph-map.sh: this wrapper does NOT set GRAPHIFY_API_TIMEOUT itself — it forwards the
# caller's environment verbatim, so a sane default landed in the runner applies
# without a competing override here.
#
# Usage:
#   bash scripts/graphify/graph-refresh.sh [luna|himmel|both] [--vault <path>]
#                                          [--dry-run] [--backend claude-api|claude-cli]
#                                          [-h|--help]
#
# Args/flags:
#   luna|himmel|both   Which corpus(corpora) to refresh. Default: both.
#   --vault <path>     Luna vault root (default: $LUNA_VAULT_PATH if set, else
#                      <user-profile>/Documents/luna). The vault's 60-Maps/ is
#                      where BOTH curated MOCs are published; luna also extracts
#                      the vault as its corpus.
#   --dry-run          Print the exact refresh-graph-map.sh invocations (and the
#                      cadence status probe plan) without running them.
#   --backend <name>   claude-api (default) or claude-cli. claude-cli draws the
#                      subscription and runs only when passed here.
#   -h, --help         Show this help.
#
# Test seams (used by test-graph-refresh.sh):
#   GRAPH_REFRESH_RUNNER          refresh-graph-map.sh path (default: this
#                                 repo's scripts/graphify/refresh-graph-map.sh).
#   GRAPH_REFRESH_CADENCE_SCRIPT  graphmap-cadence.sh path (default: this
#                                 repo's scripts/luna/graphmap-cadence.sh),
#                                 whose `status` output is appended after the
#                                 refresh workers so cadence drift is visible.
#
# Exit codes:
#   0  all selected corpora refreshed successfully
#   1  usage error (unknown corpus / unknown flag)
#   2  environment error (refresh-graph-map.sh not found, the API lane is off, or --vault is not a
#      directory)
#   3  one or more corpus refresh workers FAILED (runner exited non-zero, not a
#      bank skip) -- investigate
#   4  no failures, but one or more workers were SKIPPED (runner exited 3: the bank
#      at/over threshold, or the station's graph role or choice; the SKIPPED line
#      quotes the runner's reason) and nothing else failed -- benign, retry later
#      (a skip is NOT success; it must never read as exit 0 "OK",
#      the false-clean an unattended cadence cannot tell from a real refresh)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HIMMEL_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 2
export HIMMEL_BILLED_OK=1
REFRESH_SCRIPT="${GRAPH_REFRESH_RUNNER:-$HIMMEL_ROOT/scripts/graphify/refresh-graph-map.sh}"
CADENCE_SCRIPT="${GRAPH_REFRESH_CADENCE_SCRIPT:-$HIMMEL_ROOT/scripts/luna/graphmap-cadence.sh}"
# shellcheck source=./graph-out-root.sh
# shellcheck disable=SC1091
. "$HIMMEL_ROOT/scripts/graphify/graph-out-root.sh"
PHI_EGRESS_LIB="$HIMMEL_ROOT/scripts/guardrails/phi-egress-lib.sh"
# shellcheck source=../guardrails/phi-egress-lib.sh
# shellcheck disable=SC1091
. "$PHI_EGRESS_LIB" || { echo "graph-refresh: cannot load $PHI_EGRESS_LIB (fail-closed)" >&2; exit 2; }
PHI_CONFIG_DIR="${CLAUDE_GLM_CONFIG_DIR:-$HOME/.config/claude-glm}"

BACKEND="claude-api"
LUNA_TITLE="Graphify Luna Map"
LUNA_SLUG="graphify-luna-map"
LUNA_TAG="luna"
HIMMEL_TITLE="Graphify Himmel Map"
HIMMEL_SLUG="graphify-himmel-map"
HIMMEL_TAG="himmel"

resolve_user_home() {
    if [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
        cygpath -u "$USERPROFILE" 2>/dev/null || printf '%s' "$USERPROFILE"
    else
        printf '%s' "${HOME:-${USERPROFILE:-/tmp}}"
    fi
}

default_vault() {
    if [ -z "${LUNA_VAULT_PATH:-}" ] && . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then
        load_dotenv --no-env LUNA_VAULT_PATH || true
    fi
    if [ -n "${LUNA_VAULT_PATH:-}" ]; then
        printf '%s' "$LUNA_VAULT_PATH"
        return
    fi
    printf '%s/Documents/luna' "$(resolve_user_home)"
}

_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

_abs() {
    local p="$1"
    p="${p//\\//}"
    # shellcheck disable=SC2088 # the "~/" is a literal case-pattern, not an expansion
    case "$p" in
        "~")   p="$HOME" ;;
        "~/"*) p="$HOME/${p#\~/}" ;;
    esac
    case "$p" in
        /*)          ;;
        [A-Za-z]:/*) ;;
        [A-Za-z]:*)  p="$PWD/${p#?:}" ;;
        *)           p="$PWD/$p" ;;
    esac
    printf '%s' "$p"
}

_normalize() {
    local p="$1" prefix="" seg result="" oldIFS="$IFS" was_noglob=0
    p="${p//\\//}"
    case "$p" in
        /[A-Za-z]/*) p="${p:1:1}:/${p:3}" ;;
        /[A-Za-z])   p="${p:1:1}:/" ;;
    esac
    case "$p" in
        [A-Za-z]:/*) prefix="${p%%:*}:"; p="${p#[A-Za-z]:}" ;;
    esac
    case "$-" in *f*) was_noglob=1 ;; esac
    set -f
    IFS='/'
    # shellcheck disable=SC2086 # intentional split on '/'
    set -- $p
    IFS="$oldIFS"
    [ "$was_noglob" -eq 0 ] && set +f
    for seg in "$@"; do
        case "$seg" in
            ''|.) : ;;
            ..)   result="${result%/*}" ;;
            *)    result="$result/$seg" ;;
        esac
    done
    printf '%s%s' "$prefix" "${result:-/}"
}

_under_root() {
    local p r
    p="$(_lc "$(_normalize "$1")")"
    r="$(_lc "$(_normalize "$2")")"
    [ -n "$r" ] || return 1
    r="${r%/}"
    case "$p/" in "$r/"*) return 0 ;; esac
    return 1
}

_salus_marked() {
    local d="$1" prev=""
    [ -d "$d" ] || d="${d%/*}"
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        if [ -e "$d/.salus" ]; then return 0; fi
        prev="$d"
        d="${d%/*}"
    done
    return 1
}

_under_any_list() {
    local p="$1" listfile="$2" root
    if [ ! -e "$listfile" ] && [ ! -L "$listfile" ]; then
        if _guard_phi_dir_provable "${listfile%/*}"; then echo miss; else echo unreadable; fi
        return
    fi
    _guard_file_readable "$listfile" || { echo unreadable; return; }
    while IFS= read -r root || [ -n "$root" ]; do
        root="${root%$'\r'}"
        root="${root#"${root%%[![:space:]]*}"}"
        root="${root%"${root##*[![:space:]]}"}"
        [ -n "$root" ] || continue
        case "$root" in \#*) continue ;; esac
        root="${root%/}"; root="${root%\\}"
        [ -n "$root" ] || continue
        if _under_root "$p" "$root"; then echo hit; return; fi
    done < "$listfile"
    echo miss
}

_resolve_symlinks() {
    local p="$1" r
    if command -v realpath >/dev/null 2>&1; then
        # prim-ok: preflight also resolves file paths; canon_path accepts existing directories only.
        r="$(realpath "$p" 2>/dev/null)" && [ -n "$r" ] && { printf '%s' "$r"; return 0; }
        # prim-ok: configured roots may not exist; preserve lenient resolution before the directory-only fallback.
        r="$(realpath -m "$p" 2>/dev/null)" && [ -n "$r" ] && { printf '%s' "$r"; return 0; }
    fi
    r="$(canon_path "$p" 2>/dev/null)" && [ -n "$r" ] && { printf '%s' "$r"; return 0; }
    return 1
}

_fs_id() {
    local p="$1" id
    id=$(stat -L -c '%d:%i' "$p" 2>/dev/null) || id=""
    case "$id" in *:*) printf '%s' "$id"; return 0 ;; esac
    id=$(stat -L -f '%d:%i' "$p" 2>/dev/null) || id=""
    case "$id" in *:*) printf '%s' "$id"; return 0 ;; esac
    return 1
}

_fs_dir_id() {
    local p="$1" out
    out=$(stat -L -c '%F|%d:%i' "$p" 2>/dev/null) || out=""
    case "$out" in
        directory\|*:*) printf '%s' "${out#*|}"; return 0 ;;
    esac
    out=$(stat -L -f '%HT|%d:%i' "$p" 2>/dev/null) || out=""
    case "$out" in
        Directory\|*:*) printf '%s' "${out#*|}"; return 0 ;;
    esac
    return 1
}

preflight_refuse() {
    echo "ERR graph-refresh: vault preflight refused: $1 (override with --vault or LUNA_VAULT_PATH)" >&2
    exit 2
}

preflight_vault() {
    local canon ap home_canon name rc resolved class_path configured_root resolved_root vault_id home_id
    canon="$(_abs "$VAULT")"
    if resolved="$(_resolve_symlinks "$canon")"; then
        class_path="$resolved"
    else
        echo "WARN graph-refresh: no symlink resolver available (realpath missing and cd/pwd -P fallback failed) -- preflight classifies the LEXICAL vault path; a symlinked vault into a salus/PHI/denylisted tree may not be refused" >&2
        class_path="$canon"
    fi
    ap="$(_normalize "$class_path")"
    case "$ap" in
        "/"|[A-Za-z]:/) preflight_refuse "vault is a filesystem root ($ap)" ;;
    esac
    home_canon="$(_abs "$(resolve_user_home)")"
    home_canon="$(_resolve_symlinks "$home_canon")" || \
        preflight_refuse "operator HOME could not be symlink-resolved ($(_abs "$(resolve_user_home)")) -- fail-closed, cannot prove vault is not HOME"
    vault_id="$(_fs_id "$class_path")" || \
        preflight_refuse "vault identity could not be probed via stat ($VAULT -> $class_path) -- fail-closed"
    home_id="$(_fs_id "$home_canon")" || \
        preflight_refuse "operator HOME identity could not be probed via stat ($home_canon) -- fail-closed, cannot prove vault is not HOME"
    if [ "$vault_id" = "$home_id" ]; then
        preflight_refuse "vault is the operator HOME ($VAULT -> $class_path)"
    fi
    if _salus_marked "$class_path"; then
        preflight_refuse "vault ($VAULT -> $class_path) is inside a salus/PHI tree (a .salus marker sits on an ancestor)"
    fi
    for name in phi-roots egress-denylist; do
        rc="$(_under_any_list "$ap" "$PHI_CONFIG_DIR/$name")"
        if [ "$rc" = unreadable ]; then
            preflight_refuse "$PHI_CONFIG_DIR/$name is unreadable or unreachable (fail-closed)"
        fi
        if [ "$rc" = hit ]; then
            preflight_refuse "vault ($VAULT -> $class_path) is under a $name entry (PHI/denylisted)"
        fi
    done
    case "$CORPUS" in
        luna|both)
            if ! PREFLIGHT_MAPS_ID="$(_fs_dir_id "$class_path/60-Maps")" || [ ! -d "$class_path/.obsidian" ]; then
                preflight_refuse "vault is not a plausible luna vault (needs both a 60-Maps/ and an .obsidian/ directory): $VAULT"
            fi
            configured_root="$(_abs "$(default_vault)")"
            if resolved_root="$(_resolve_symlinks "$configured_root")"; then
                configured_root="$resolved_root"
            fi
            if ! _under_root "$ap" "$configured_root"; then
                preflight_refuse "vault ($VAULT -> $class_path) is not at/under the configured luna root ($configured_root); set LUNA_VAULT_PATH to ratify a different vault location"
            fi
            ;;
    esac
    PREFLIGHT_CANONICAL_VAULT="$class_path"
    PREFLIGHT_VAULT_ID="$vault_id"
    if [ -z "${PREFLIGHT_MAPS_ID:-}" ]; then
        if PREFLIGHT_MAPS_ID="$(_fs_dir_id "$class_path/60-Maps")"; then
            :
        elif [ -e "$class_path/60-Maps" ]; then
            preflight_refuse "maps-dir exists but could not be identity-probed as a directory ($class_path/60-Maps) -- fail-closed"
        else
            PREFLIGHT_MAPS_ID=""
        fi
    fi
}

CORPUS="both"
VAULT="$(default_vault)"
DRY_RUN=0

usage() {
    cat <<EOF
usage: graph-refresh.sh [luna|himmel|both] [--vault <path>] [--dry-run] [--backend claude-api|claude-cli] [-h|--help]

Operator one-shot graphify refresh for the luna and/or himmel corpora
Fires refresh-graph-map.sh per corpus SERIALLY (luna then
himmel), with the SAME per-corpus argument sets the daily cadence uses. The
runner owns all safety (fence, promote lock, manifest, host-path guard).

Args/flags:
  luna|himmel|both   Which corpus(corpora) to refresh. Default: both.
  --vault <path>     Luna vault root (default: \$LUNA_VAULT_PATH if set, else
                     <user-profile>/Documents/luna). The vault's 60-Maps/ is
                     where BOTH curated MOCs are published.
  --dry-run          Print the exact refresh-graph-map.sh invocations without
                     running them.
  --backend <name>   claude-api (default) or claude-cli. claude-cli draws the
                     subscription and runs only when passed here.
  -h, --help         Show this help.

Test seams:
  GRAPH_REFRESH_RUNNER          refresh-graph-map.sh path
  GRAPH_REFRESH_CADENCE_SCRIPT  graphmap-cadence.sh path (status appended)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        luna|himmel|both) CORPUS="$1"; shift ;;
        --vault)          VAULT="${2:?--vault requires a value}"; shift 2 ;;
        --vault=*)        VAULT="${1#--vault=}"; shift ;;
        --dry-run)        DRY_RUN=1; shift ;;
        --backend)        BACKEND="${2:?--backend requires a value}"; shift 2 ;;
        --backend=*)      BACKEND="${1#--backend=}"; shift ;;
        -h|--help)        usage; exit 0 ;;
        *) echo "ERR graph-refresh: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$CORPUS" in
    luna)   CORPORA=(luna) ;;
    himmel) CORPORA=(himmel) ;;
    both)   CORPORA=(luna himmel) ;;
esac

if [ ! -f "$REFRESH_SCRIPT" ]; then
    echo "ERR graph-refresh: refresh-graph-map.sh not found at $REFRESH_SCRIPT" >&2
    exit 2
fi
case "$VAULT" in
    [A-Za-z]:|[A-Za-z]:[!/\\]*)
        preflight_refuse "drive-relative vault path '$VAULT' resolves against Windows' per-drive current directory and cannot be classified safely (fail-closed) -- use an absolute path"
        ;;
esac
if [ ! -d "$VAULT" ]; then
    echo "ERR graph-refresh: vault is not a directory: $VAULT (override with --vault or LUNA_VAULT_PATH)" >&2
    exit 2
fi

preflight_vault
VAULT="${PREFLIGHT_CANONICAL_VAULT:-$VAULT}"

resolve_corpus_args() {
    case "$1" in
        luna)
            R_NAME="luna"
            R_CORPUS_ROOT="$VAULT"
            R_TITLE="$LUNA_TITLE"
            R_SLUG="$LUNA_SLUG"
            R_TAG="$LUNA_TAG"
            ;;
        himmel)
            R_NAME="himmel"
            R_CORPUS_ROOT="$HIMMEL_ROOT"
            R_TITLE="$HIMMEL_TITLE"
            R_SLUG="$HIMMEL_SLUG"
            R_TAG="$HIMMEL_TAG"
            ;;
    esac
}

print_argv() {
    local first=1
    for a in "$@"; do
        if [ "$first" -eq 1 ]; then first=0; else printf ' '; fi
        printf '%q' "$a"
    done
}

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY graph-refresh: would refresh ${#CORPORA[@]} corpus(corpora) serially (${CORPORA[*]// / -> }) on backend $BACKEND"
    for c in "${CORPORA[@]}"; do
        resolve_corpus_args "$c"
        RUNNER_ARGV=(bash "$REFRESH_SCRIPT" \
            --name "$R_NAME" --corpus-root "$R_CORPUS_ROOT" --maps-dir "$VAULT/60-Maps" \
            --title "$R_TITLE" --slug "$R_SLUG" --backend "$BACKEND" --corpus-tag "$R_TAG")
        if [ "$c" = "luna" ] && [ -n "$PREFLIGHT_VAULT_ID" ]; then RUNNER_ARGV+=(--corpus-id "$PREFLIGHT_VAULT_ID"); fi
        if [ -n "$PREFLIGHT_MAPS_ID" ]; then RUNNER_ARGV+=(--maps-id "$PREFLIGHT_MAPS_ID"); fi
        if [ -n "$PREFLIGHT_VAULT_ID" ]; then RUNNER_ARGV+=(--maps-parent-id "$PREFLIGHT_VAULT_ID"); fi
        if [ "$c" = "luna" ]; then RUNNER_ARGV+=(--corpus-class luna-personal); fi
        if [ "$c" = "himmel" ]; then RUNNER_ARGV+=(--merge-into-live); fi
        R_OUT_ROOT="$(graphify_out_root_for "$c")"
        if [ -n "$R_OUT_ROOT" ]; then RUNNER_ARGV+=(--out-root "$R_OUT_ROOT"); fi
        if [ -z "$R_OUT_ROOT" ]; then
            RUNNER_CMD=(env -u GRAPHIFY_OUT_ROOT "${RUNNER_ARGV[@]}")
        else
            RUNNER_CMD=("${RUNNER_ARGV[@]}")
        fi
        printf 'DRY graph-refresh: [%s] ' "$c"
        print_argv "${RUNNER_CMD[@]}"
        printf '\n'
    done
    echo "DRY graph-refresh: would then print \`$(basename "$CADENCE_SCRIPT") status\` for cadence-drift visibility (advisory)."
    echo "DRY graph-refresh: no refreshes run, nothing published."
    exit 0
fi

# shellcheck source=../lib/llm-backend.sh
. "$HIMMEL_ROOT/scripts/lib/llm-backend.sh"
if [ "$BACKEND" = "claude-api" ] \
    && ! { if [ "$CORPUS" = "himmel" ]; then llm_backend_api_ready_graph; else llm_backend_api_ready; fi; }; then
    echo "ERR graph-refresh: backend claude-api needs HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT in the launching environment (auto only for the himmel corpus) -- refusing, no claude-cli fallback" >&2
    exit 2
fi
echo "graph-refresh: refreshing $CORPUS serially on backend $BACKEND (vault: $VAULT)" >&2
FAILURES=0
SKIPPED=0
LOG_DIR="$(tmpdir)" || { echo "ERR graph-refresh: could not create the per-corpus log directory" >&2; exit 2; }
FAILED_WORKERS=()
for c in "${CORPORA[@]}"; do
    resolve_corpus_args "$c"
    RUNNER_ARGV=(bash "$REFRESH_SCRIPT" \
            --name "$R_NAME" \
            --corpus-root "$R_CORPUS_ROOT" \
            --maps-dir "$VAULT/60-Maps" \
            --title "$R_TITLE" \
            --slug "$R_SLUG" \
            --backend "$BACKEND" \
            --corpus-tag "$R_TAG")
    if [ "$c" = "luna" ] && [ -n "$PREFLIGHT_VAULT_ID" ]; then RUNNER_ARGV+=(--corpus-id "$PREFLIGHT_VAULT_ID"); fi
    if [ -n "$PREFLIGHT_MAPS_ID" ]; then RUNNER_ARGV+=(--maps-id "$PREFLIGHT_MAPS_ID"); fi
    if [ -n "$PREFLIGHT_VAULT_ID" ]; then RUNNER_ARGV+=(--maps-parent-id "$PREFLIGHT_VAULT_ID"); fi
    if [ "$c" = "luna" ]; then RUNNER_ARGV+=(--corpus-class luna-personal); fi
    if [ "$c" = "himmel" ]; then RUNNER_ARGV+=(--merge-into-live); fi
    R_OUT_ROOT="$(graphify_out_root_for "$c")"
    if [ -n "$R_OUT_ROOT" ]; then RUNNER_ARGV+=(--out-root "$R_OUT_ROOT"); fi
    echo "graph-refresh: [$c] refreshing (corpus-root $R_CORPUS_ROOT -> $VAULT/60-Maps/$R_SLUG.md)" >&2
    if [ -z "$R_OUT_ROOT" ]; then
        RUNNER_CMD=(env -u GRAPHIFY_OUT_ROOT "${RUNNER_ARGV[@]}")
    else
        RUNNER_CMD=("${RUNNER_ARGV[@]}")
    fi
    WORKER_SESSION_LOG="$LOG_DIR/$c.log"
    if ( "${RUNNER_CMD[@]}" 2>&1 | tee "$WORKER_SESSION_LOG"; exit "${PIPESTATUS[0]}" ); then
        echo "graph-refresh: [$c] OK -- published $VAULT/60-Maps/$R_SLUG.md"
        if [ "$c" = "himmel" ]; then
            echo "graph-refresh: [$c] NEXT -- run /graph-publish to ship the refreshed graphify-out/"
        fi
    else
        worker_rc=$?
        if [ "$worker_rc" -eq 3 ]; then
            worker_reason="$(grep -E '^(ERR )?refresh-graph-map:' "$WORKER_SESSION_LOG" | tail -n 1 || true)"
            echo "graph-refresh: [$c] SKIPPED -- ${worker_reason:-refresh-graph-map.sh exited 3 and gave no reason} (refresh-graph-map.sh exited 3; graphify-out left untouched, nothing published)" >&2
            SKIPPED=$((SKIPPED + 1))
        else
            worker_reason="$(grep -E '^(ERR )?refresh-graph-map:' "$WORKER_SESSION_LOG" | tail -n 1 || true)"
            echo "graph-refresh: [$c] FAIL -- ${worker_reason:-refresh-graph-map.sh exited $worker_rc} (log: $WORKER_SESSION_LOG)" >&2
            FAILURES=$((FAILURES + 1))
            FAILED_WORKERS+=("$c $WORKER_SESSION_LOG")
        fi
    fi
done

echo
echo "graph-refresh: cadence status -- advisory:"
if [ -f "$CADENCE_SCRIPT" ]; then
    cadence_out=$(bash "$CADENCE_SCRIPT" status 2>&1) || true
    if [ -n "$cadence_out" ]; then
        printf '%s\n' "$cadence_out" | sed 's/^/  /'
    else
        echo "  (cadence status produced no output)"
    fi
else
    echo "  (cadence script not found at $CADENCE_SCRIPT)"
fi

REFRESHED=$(( ${#CORPORA[@]} - FAILURES - SKIPPED ))
echo
SUMMARY=""
[ "$REFRESHED" -gt 0 ] && SUMMARY="$REFRESHED refreshed"
[ "$SKIPPED" -gt 0 ] && SUMMARY="${SUMMARY:+$SUMMARY, }$SKIPPED skipped"
[ "$FAILURES" -gt 0 ] && SUMMARY="${SUMMARY:+$SUMMARY, }$FAILURES failed"
if [ "$FAILURES" -gt 0 ]; then
    echo "graph-refresh: $SUMMARY (of ${#CORPORA[@]} corpus(corpora)) -- FAILED" >&2
    for worker in "${FAILED_WORKERS[@]}"; do
        echo "graph-refresh: failed corpus: ${worker%% *} (log: ${worker#* })" >&2
    done
    exit 3
fi
if [ "$SKIPPED" -gt 0 ]; then
    echo "graph-refresh: $SUMMARY (of ${#CORPORA[@]} corpus(corpora)) -- SKIPPED" >&2
    exit 4
fi
echo "graph-refresh: $SUMMARY (of ${#CORPORA[@]} corpus(corpora)) OK"
exit 0
