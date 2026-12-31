#!/usr/bin/env bash
# billed-opt-in: HIMMEL_BILLED_OK
# refresh-graph-map.sh — incremental graphify refresh + curated-MOC publish for
# one corpus. The schedulable core behind the interval refresh that
# bounds graph drift.
#
# WHY: graphify graphs are point-in-time snapshots that drift as the corpus
# changes. A full sync is ~$2 (measured 2026-07-09); `graphify --update` is
# INCREMENTAL (only changed files re-extracted) so a frequent (e.g. daily) run
# is cheap. This wraps the fence-safe refresh so a scheduler (or an operator)
# can call it per corpus.
#
# FENCE SAFETY: extraction never runs on a live vault — we operate on a
# scratchpad COPY carrying a `.graphify-corpus` marker (same discipline as the
# harvest tools + the egress matrix). The derived graph.json, full
# GRAPH_REPORT.md, and semantic cache artifacts land in the corpus's repo-local
# `graphify-out/` (the "latest in repo" substrate); only the curated MOC is
# published to the vault's
# 60-Maps/ (the tracked artifact that "moves" on update).
#
# Usage:
#   refresh-graph-map.sh --name luna --corpus-root <path> --backend deepseek \
#       --maps-dir <luna>/60-Maps --title "Graphify Luna Map" --slug graphify-luna-map \
#       [--corpus-tag luna] [--scratch <dir>] [--no-update]
#
#   refresh-graph-map.sh --name luna --corpus-root <path> --maps-dir <luna>/60-Maps \
#       --title "Graphify Luna Map" --slug graphify-luna-map \
#       --promote-only <scratch-workdir> [--publish] [--force] [--allow-unverified-corpus]
#
# --promote-only recovers an ORPHANED, finished extraction (a
# scratch workdir `graphify-refresh-<name>-*` holding graphify-out/, or a
# `graphify-refresh-<name>-*.quarantine` holding graph.json directly) without
# re-paying for it: validate -> extraction lock -> promote lock -> harden ->
# host-path leak scan -> promote + manifest stamp. No corpus copy, no
# extraction. The MOC is published ONLY with --publish. The workdir is never
# deleted or quarantined; success prints "promoted; safe to remove <dir>".
#
# Exit: 0 ok; 1 usage/IO; 2 fence/graphify failure; 3 extraction skipped, not a
# failure, graphify-out was left untouched (the bank is at/over threshold, or the
# station's graph role or choice sends no semantic pass here; the stderr line says
# which); 4 chunk cap reached; 5 hollow chunk failure (give-up or no-progress fallback).
# Exits 4/5 keep finished chunks cached without promoting a partial graph.
#
# Freshness guard: this script REBUILDS the graph. To CHECK whether an existing
# graphify-out/ is still fresh (and not orphaned from its corpus) before querying
# it, run check-graph-freshness.sh --out <graphify-out> [--max-age-days N]
# (companion script, same dir).
set -euo pipefail
_nc_fallback=0 _nc_pass=0 _nc_ok=0 _nc_verdict="" _nc_helper=""

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# shellcheck source=../guardrails/phi-egress-lib.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/guardrails/phi-egress-lib.sh"

NAME="" CORPUS_ROOT="" BACKEND="claude-api" MAPS_DIR="" TITLE="" SLUG="" CORPUS_TAG=""
SCRATCH="" DO_UPDATE=1 CORPUS_CLASS="luna-personal"
MERGE_INTO_LIVE=0 MERGED=0
OUT_ROOT=""
CORPUS_ID="" MAPS_ID="" MAPS_PARENT_ID=""
PROMOTE_ONLY="" PUBLISH=0 FORCE=0 ALLOW_UNVERIFIED=0 DO_EXTRACT=1
PROMOTE_ONLY_DIR="" PROMOTE_ONLY_SHAPE=""
usage() { echo "usage: refresh-graph-map.sh --name N --corpus-root P --maps-dir D --title T --slug S [--backend B] [--corpus-tag T] [--corpus-class C] [--corpus-id DEV:INODE] [--maps-id DEV:INODE] [--maps-parent-id DEV:INODE] [--out-root DIR] [--merge-into-live] [--scratch DIR] [--no-update] [--promote-only WORKDIR [--publish] [--force] [--allow-unverified-corpus]]" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="${2:-}"; shift 2 ;;
    --corpus-root) CORPUS_ROOT="${2:-}"; shift 2 ;;
    --corpus-id) CORPUS_ID="${2:-}"; shift 2 ;;
    --maps-id) MAPS_ID="${2:-}"; shift 2 ;;
    --maps-parent-id) MAPS_PARENT_ID="${2:-}"; shift 2 ;;
    --backend) BACKEND="${2:-}"; shift 2 ;;
    --maps-dir)
      MAPS_DIR="${2:-}"
      while [ -n "${MAPS_DIR%/}" ] && [ "${MAPS_DIR%/}" != "$MAPS_DIR" ]; do MAPS_DIR="${MAPS_DIR%/}"; done
      shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --slug) SLUG="${2:-}"; shift 2 ;;
    --corpus-tag) CORPUS_TAG="${2:-}"; shift 2 ;;
    --corpus-class) CORPUS_CLASS="${2:-}"; shift 2 ;;
    --out-root) OUT_ROOT="${2:-}"; shift 2 ;;
    --merge-into-live) MERGE_INTO_LIVE=1; shift ;;
    --scratch) SCRATCH="${2:-}"; shift 2 ;;
    --no-update) DO_UPDATE=0; shift ;;
    --promote-only) PROMOTE_ONLY="${2:-}"; shift 2 ;;
    --publish) PUBLISH=1; shift ;;
    --force) FORCE=1; shift ;;
    --allow-unverified-corpus) ALLOW_UNVERIFIED=1; shift ;;
    *) echo "refresh-graph-map: unknown flag: $1" >&2; usage ;;
  esac
done
OUT_ROOT="${OUT_ROOT:-${GRAPHIFY_OUT_ROOT-}}"
if [ -z "$NAME" ] || [ -z "$CORPUS_ROOT" ] || [ -z "$MAPS_DIR" ] || [ -z "$TITLE" ] || [ -z "$SLUG" ]; then usage; fi
[ -d "$CORPUS_ROOT" ] || { echo "refresh-graph-map: corpus root not found: $CORPUS_ROOT" >&2; exit 1; }
if [ -z "$PROMOTE_ONLY" ]; then
  if [ "$PUBLISH" -eq 1 ] || [ "$FORCE" -eq 1 ] || [ "$ALLOW_UNVERIFIED" -eq 1 ]; then
    echo "refresh-graph-map: --publish / --force / --allow-unverified-corpus are only valid with --promote-only" >&2; exit 2
  fi
else
  if [ "$DO_UPDATE" -eq 0 ]; then
    echo "refresh-graph-map: --promote-only cannot be combined with --no-update (promote-only IS the promote half of an update)" >&2; exit 2
  fi
fi
if [ "$DO_UPDATE" -eq 0 ] || [ -n "$PROMOTE_ONLY" ]; then DO_EXTRACT=0; fi

_fs_id() {
    local p="$1" id
    id=$(stat -L -c '%d:%i' "$p" 2>/dev/null) || id=""
    case "$id" in *:*) printf '%s' "$id"; return 0 ;; esac
    id=$(stat -L -f '%d:%i' "$p" 2>/dev/null) || id=""
    case "$id" in *:*) printf '%s' "$id"; return 0 ;; esac
    return 1
}
_verify_fs_id() {
    local label="$1" path="$2" expected="$3" now
    [ -n "$expected" ] || return 0
    now="$(_fs_id "$path")" || {
        echo "refresh-graph-map: TOCTOU guard: could not probe $label identity via stat at use-time ($path) -- refusing (fail-closed)" >&2
        return 1
    }
    if [ "$now" != "$expected" ]; then
        echo "refresh-graph-map: TOCTOU guard: $label identity changed between preflight and use ($path expected $expected, now $now) -- refusing" >&2
        return 1
    fi
    return 0
}

_endpoint_host() {
  _guard_endpoint_host "$1"
}

_endpoint_host_allowed() {
  local host allowed
  [ -n "$1" ] || return 0
  host="$(_endpoint_host "$1")" || return 1
  shift
  for allowed in "$@"; do
    [ "$host" = "$allowed" ] && return 0
  done
  return 1
}

_git_common_dir() { git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null; }
_corpus_is_himmel() {
  local own corpus
  own="$(_git_common_dir "$REPO_ROOT")" || own=""
  corpus="$(_git_common_dir "$CORPUS_ROOT")" || corpus=""
  [ -n "$own" ] && [ "$corpus" = "$own" ]
}
_GRAPH_CHOICES="$REPO_ROOT/scripts/himmelctl/lib/graph-choices.js"
_nc_alert() {
  local todo
  todo="$(node "$_GRAPH_CHOICES" sentence --fix "$1" 2>/dev/null)" || todo=""
  [ -n "$todo" ] || todo="run bash scripts/himmel-doctor.sh"
  bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" fail "graph-subscription-$NAME" "$2" \
    "stderr of refresh-graph-map.sh --name $NAME" "$3" "$todo" || true
}
_seeded_api_key_helper() {
  node -e 'try { const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(s !== null && typeof s === "object" && Object.prototype.hasOwnProperty.call(s, "apiKeyHelper") ? "set" : "none"); } catch (e) { process.stdout.write(e && e.code === "ENOENT" ? "none" : "unreadable"); }' \
    "$1" 2>/dev/null
}
_NC_CREDENTIAL_LINE="refresh-graph-map: no graph choice, and an Anthropic API credential or provider switch is set (ANTHROPIC_*, CLAUDE_CODE_USE_* or LQ_API_*); the subscription fallback refuses (graphify-out left untouched)"
_NC_STATE_UNREAD_LINE="refresh-graph-map: the graph choice state could not be read; no semantic call (graphify-out left untouched)"
_gc_alert() {
  local cause cl fl
  cause="$(node "$_GRAPH_CHOICES" check 2>/dev/null | sed -n 's/^cause=//p' | head -n 1)" || cause=""
  cl="$(node "$_GRAPH_CHOICES" alert-lines "$cause" 2>/dev/null | sed -n 1p)" || cl=""
  fl="$(node "$_GRAPH_CHOICES" alert-lines "$cause" 2>/dev/null | sed -n 2p)" || fl=""
  [[ -n $cl && -n $fl ]] || return 0
  bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" fail graph-config-unreadable "$cause" "stderr of refresh-graph-map.sh --name $NAME" "$cl" "$fl" >/dev/null 2>&1 || true
}
_nc_early_gate() {
  _nc_role="$(node "$_GRAPH_CHOICES" role 2>/dev/null)" || _nc_role=""
  [[ $_nc_role != publisher && $_nc_role != adopter ]] || bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" clear graph-config-unreadable >/dev/null 2>&1 || true
  [[ $_nc_role == publisher ]] || _nc_fallback=1
  if [[ $_nc_fallback == 1 ]]; then
    if [[ $_nc_role == unreadable ]]; then
      _gc_alert
      _nc_line="$(node "$_GRAPH_CHOICES" check 2>/dev/null | grep '^graph config unreadable' | head -n 1)" || _nc_line=""
      echo "refresh-graph-map: ${_nc_line:-graph config unreadable}; no semantic call (graphify-out left untouched)" >&2
      exit 3
    fi
    if [[ $_nc_role != adopter ]]; then echo "$_NC_STATE_UNREAD_LINE" >&2; exit 3; fi
    _nc_state="$(node "$_GRAPH_CHOICES" route --state 2>/dev/null)" || _nc_state=""
    case "$_nc_state" in
      default) ;;
      none|set|invalid)
        _nc_line="$(node "$_GRAPH_CHOICES" sentence --state "$_nc_state" 2>/dev/null)" || _nc_line=""
        echo "refresh-graph-map: ${_nc_line:-graph choice $_nc_state: no semantic call (graphify-out left untouched)}" >&2
        exit 3 ;;
      *) echo "$_NC_STATE_UNREAD_LINE" >&2; exit 3 ;;
    esac
    if _corpus_is_himmel || [[ $NAME == himmel ]]; then
      echo "refresh-graph-map: the himmel graph on this station comes from us with each update; no semantic pass runs on it here (graphify-out left untouched)" >&2
      exit 3
    fi
    if [[ $BACKEND != claude-cli ]]; then
      echo "refresh-graph-map: no API account is chosen on this station; with no graph choice the semantic pass runs only on the subscription (--backend claude-cli)" >&2
      exit 3
    fi
    if [[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}${!LQ_API_*}" ]]; then
      _nc_pass=1
    else
      echo "$_NC_CREDENTIAL_LINE" >&2
      _nc_alert credential "an API credential or provider switch is set in this job's environment" "the subscription fallback would bill it"
      exit 3
    fi
  fi
}
if [ "$DO_EXTRACT" -eq 1 ] && [ "${HIMMEL_BILLED_OK:-}" != 1 ]; then
  echo "refresh-graph-map: no schedule runs this any more, and it costs model usage: start it by hand with HIMMEL_BILLED_OK=1 (graphify-out left untouched)" >&2
  exit 3
fi
if [[ $DO_EXTRACT == 1 ]]; then _nc_early_gate; fi

GRAPHIFY_BACKEND="$BACKEND"
if [ "$BACKEND" = "claude-api" ] && [ "$DO_EXTRACT" -eq 1 ]; then
  # shellcheck source=../lib/llm-backend.sh
  . "$REPO_ROOT/scripts/lib/llm-backend.sh"
  if ! llm_backend_api_ready_graph; then
    echo "ERR refresh-graph-map: --backend claude-api needs HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT in the launching environment -- refusing, no claude-cli fallback" >&2
    exit 2
  fi
  if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
    echo "ERR refresh-graph-map: --backend claude-api refuses a caller ANTHROPIC_API_KEY; the lane reads its own per-account key file" >&2
    exit 2
  fi
  GRAPHIFY_MAP_LANE_BIN="${GRAPHIFY_MAP_LANE_BIN:-$REPO_ROOT/scripts/api-lane/claude-api.sh}"
  [ -f "$GRAPHIFY_MAP_LANE_BIN" ] || { echo "ERR refresh-graph-map: --backend claude-api needs $GRAPHIFY_MAP_LANE_BIN -- refusing" >&2; exit 2; }
  if [ "$HIMMEL_API_ACCOUNT" = auto ]; then
    _auto_repo="$(_git_common_dir "$CORPUS_ROOT")" || _auto_repo=""
    if ! _corpus_is_himmel; then
      echo "ERR refresh-graph-map: --backend claude-api: auto routing is for the himmel graph only (corpus repo ${_auto_repo:-none}); name HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT" >&2
      exit 2
    fi
    export HIMMEL_API_AUTO_REPO_DIR="$_auto_repo"
  fi
  GRAPHIFY_BACKEND="claude-cli"
fi

if [ "$DO_EXTRACT" -eq 1 ]; then
  PHI_POLICY_UNREADABLE=""
  _corpus_is_salus_root() {
    local root="$1" canon cfg p d prev=""
    PHI_POLICY_UNREADABLE=""
    canon="$(cd "$root" 2>/dev/null && pwd -P)" || return 1
    d="$canon"
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
      if [ -e "$d/.salus" ]; then return 0; fi
      prev="$d"
      d="${d%/*}"
    done
    for cfg in "$HOME/.config/claude-glm/phi-roots" "$HOME/.config/claude-glm/egress-denylist"; do
      if ! _guard_phi_dir_provable "${cfg%/*}"; then
        PHI_POLICY_UNREADABLE="$cfg"
        return 1
      fi
      [ -e "$cfg" ] || [ -L "$cfg" ] || continue
      if ! _guard_file_readable "$cfg"; then
        PHI_POLICY_UNREADABLE="$cfg"
        return 1
      fi
      while IFS= read -r p || [ -n "$p" ]; do
        p="${p%$'\r'}"
        p="${p#"${p%%[![:space:]]*}"}"
        p="${p%"${p##*[![:space:]]}"}"
        [ -n "$p" ] || continue
        case "$p" in \#*) continue ;; esac
        p="${p//\\//}"
        p="${p%/}"
        case "$canon/" in "$p"/*) return 0 ;; esac
      done < "$cfg"
    done
    return 1
  }
  if _corpus_is_salus_root "$CORPUS_ROOT"; then
    echo "refresh-graph-map: corpus root classifies as SALUS by path (marker/phi-roots/denylist) — refusing scheduled egress (backend '$BACKEND') regardless of the asserted --corpus-class '$CORPUS_CLASS' (PHI hard deny, fail-closed)" >&2
    exit 2
  fi
  if [ -n "$PHI_POLICY_UNREADABLE" ]; then
    echo "refresh-graph-map: a PHI root list under $HOME/.config/claude-glm is not readable, or its folder cannot be proven (fail-closed)" >&2
    exit 2
  fi
  unset CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY
  unset CLAUDE_CODE_USE_GATEWAY CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS
  corpus_root_abs="$(cd "$CORPUS_ROOT" && pwd -P)" \
    || { echo "refresh-graph-map: cannot resolve corpus root for the egress preflight (fail-closed)" >&2; exit 2; }
  bash "$REPO_ROOT/scripts/guardrails/graphify-fence.sh" --eval "$CORPUS_CLASS" "$BACKEND" "$corpus_root_abs" refresh-graph-map \
    || { echo "refresh-graph-map: egress preflight refused $CORPUS_CLASS x backend '$BACKEND' (graphify-fence.sh --eval, reason above) - refusing scheduled extraction (fail-closed)" >&2; exit 2; }
fi

GRAPHIFY_MAP="${GRAPHIFY_MAP_BIN:-graphify}"

_ollama_is_local() {
  local m v
  m="$(printf '%s' "${OLLAMA_MODEL:-qwen3.6:27b}" | tr '[:upper:]' '[:lower:]')"
  case "$m" in *-cloud|*:cloud) return 1 ;; esac
  if [ "${OLLAMA_BASE_URL+set}" = set ]; then
    v="$(printf '%s' "$OLLAMA_BASE_URL" | tr '[:upper:]' '[:lower:]')"
    [[ "$v" =~ ^https?://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?(/[a-z0-9._/-]*)?$ ]]
  elif [ -n "${OLLAMA_HOST:-}" ]; then
    v="$(printf '%s' "$OLLAMA_HOST" | tr '[:upper:]' '[:lower:]')"
    [[ "$v" =~ ^((https?://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?|:?[0-9]{1,5})/?$ ]]
  else
    return 0
  fi
}
_default_concurrency=6
if [ "$BACKEND" = "ollama" ] && _ollama_is_local; then _default_concurrency=1; fi
GRAPHIFY_MAX_CONCURRENCY="${GRAPHIFY_MAX_CONCURRENCY-$_default_concurrency}"
if [ "$DO_EXTRACT" -eq 1 ]; then
  case "$GRAPHIFY_MAX_CONCURRENCY" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_MAX_CONCURRENCY must be a positive integer (got '$GRAPHIFY_MAX_CONCURRENCY')" >&2; exit 1 ;;
  esac
  [ "$GRAPHIFY_MAX_CONCURRENCY" -ge 1 ] || { echo "refresh-graph-map: GRAPHIFY_MAX_CONCURRENCY must be >= 1 (got '$GRAPHIFY_MAX_CONCURRENCY')" >&2; exit 1; }
  GRAPHIFY_MAP_ROUTED_EFFORT=high
  if [ "$BACKEND" != "claude-cli" ] || [ -z "${GRAPHIFY_CLAUDE_CLI_MODEL+x}" ]; then
    _route_record=()
    case "$BACKEND" in claude-cli|claude-api) _route_record=(--record) ;; esac
    if ! _route_out="$(node "${GRAPHIFY_MAP_ROUTE_MJS:-$REPO_ROOT/scripts/lanes/route.mjs}" ask --kind graph-map --no-lanes ${_route_record[@]+"${_route_record[@]}"})" \
      || ! _routed="$(printf '%s' "$_route_out" | node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8")),m=r[process.argv[1]];if(!m||!r.effort_sent)process.exit(1);process.stdout.write(m+" "+r.effort_sent)' alias)"; then
      echo "refresh-graph-map: route.mjs gave no model with an effort; refusing the semantic pass with no routed model" >&2
      exit 1
    fi
    read -r GRAPHIFY_MAP_ROUTED_MODEL GRAPHIFY_MAP_ROUTED_EFFORT <<< "$_routed"
    export GRAPHIFY_MAP_ROUTED_MODEL
  fi
fi

_TOKEN_BUDGET_ARGS=()
_GRAPHIFY_ENV=()
if [ "$DO_EXTRACT" -eq 1 ]; then
  if [ "$GRAPHIFY_BACKEND" = "claude-cli" ]; then
    GRAPHIFY_API_TIMEOUT="${GRAPHIFY_API_TIMEOUT-900}"
    export GRAPHIFY_API_TIMEOUT
    GRAPHIFY_CLAUDE_CLI_MODEL="${GRAPHIFY_CLAUDE_CLI_MODEL-$GRAPHIFY_MAP_ROUTED_MODEL}"
    export GRAPHIFY_CLAUDE_CLI_MODEL
    _GRAPHIFY_ENV=(CLAUDE_CODE_EFFORT_LEVEL="${CLAUDE_CODE_EFFORT_LEVEL:-$GRAPHIFY_MAP_ROUTED_EFFORT}")
    GRAPHIFY_TOKEN_BUDGET="${GRAPHIFY_TOKEN_BUDGET-8000}"
    if [ -n "$GRAPHIFY_TOKEN_BUDGET" ]; then
      case "$GRAPHIFY_TOKEN_BUDGET" in
        *[!0-9]*|0*) echo "refresh-graph-map: GRAPHIFY_TOKEN_BUDGET must be a positive integer (got '$GRAPHIFY_TOKEN_BUDGET')" >&2; exit 1 ;;
      esac
      _TOKEN_BUDGET_ARGS=(--token-budget "$GRAPHIFY_TOKEN_BUDGET")
    fi
  else
    GRAPHIFY_API_TIMEOUT="${GRAPHIFY_API_TIMEOUT-300}"
  fi
  case "$GRAPHIFY_API_TIMEOUT" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_API_TIMEOUT must be a positive integer (got '$GRAPHIFY_API_TIMEOUT')" >&2; exit 1 ;;
  esac
  [ "$GRAPHIFY_API_TIMEOUT" -ge 1 ] || { echo "refresh-graph-map: GRAPHIFY_API_TIMEOUT must be >= 1 (got '$GRAPHIFY_API_TIMEOUT')" >&2; exit 1; }
fi

if [ "$BACKEND" = "deepseek" ]; then
  H=$(date -u +%H)
  case "$H" in 01|02|03|06|07|08|09) echo "refresh-graph-map: WARN inside DeepSeek peak window (2x); off-peak resumes 10:00 UTC. Advisory." >&2 ;; esac
fi

GRAPHIFY_OUT_NAME="${GRAPHIFY_OUT-graphify-out}"
case "$GRAPHIFY_OUT_NAME" in
  /*|[A-Za-z]:[/\\]*)
    echo "refresh-graph-map: GRAPHIFY_OUT is an absolute path ('$GRAPHIFY_OUT_NAME'), which this script cannot honour -- it extracts into a scratch copy and promotes, and an absolute out dir bypasses both. Unset it, or set a plain relative directory NAME (ast-update.sh resolves the same value, so both workers stay serialized on one directory)." >&2
    exit 2 ;;
esac
if ! printf '%s' "$GRAPHIFY_OUT_NAME" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
  echo "refresh-graph-map: GRAPHIFY_OUT must be a single relative directory name matching [A-Za-z0-9][A-Za-z0-9._-]* (got '$GRAPHIFY_OUT_NAME')" >&2
  exit 2
fi
OUT_OF_CORPUS=0
if [ -n "$OUT_ROOT" ]; then
  case "$OUT_ROOT" in
    /*) : ;;
    *)
      echo "refresh-graph-map: --out-root/GRAPHIFY_OUT_ROOT must be an absolute path (got '$OUT_ROOT')" >&2
      exit 2 ;;
  esac
  CORPUS_ROOT_RESOLVED="$(cd "$CORPUS_ROOT" && pwd -P)"
  _or_input="$OUT_ROOT"
  _or_norm=""
  while [ -n "$_or_input" ]; do
    _or_seg="${_or_input%%/*}"
    case "$_or_input" in
      */*) _or_input="${_or_input#*/}" ;;
      *) _or_input="" ;;
    esac
    case "$_or_seg" in
      ''|'.') : ;;
      '..') _or_norm="${_or_norm%/*}" ;;
      *) _or_norm="$_or_norm/$_or_seg" ;;
    esac
  done
  [ -n "$_or_norm" ] || _or_norm="/"
  OUT_ROOT_RESOLVED="$_or_norm"
  _or_suffix=""
  _or_existing="$OUT_ROOT_RESOLVED"
  while [ ! -d "$_or_existing" ] && [ "$_or_existing" != "/" ]; do
    _or_part="${_or_existing##*/}"
    if [ -n "$_or_suffix" ]; then _or_suffix="$_or_part/$_or_suffix"; else _or_suffix="$_or_part"; fi
    _or_existing="${_or_existing%/*}"
    [ -n "$_or_existing" ] || _or_existing="/"
  done
  if [ -d "$_or_existing" ]; then
    _or_existing="$(cd "$_or_existing" && pwd -P)"
    if [ -n "$_or_suffix" ]; then
      OUT_ROOT_RESOLVED="${_or_existing%/}/$_or_suffix"
    else
      OUT_ROOT_RESOLVED="$_or_existing"
    fi
  fi
  if [ "$OUT_ROOT_RESOLVED" = "/" ]; then
    echo "refresh-graph-map: REFUSING --out-root=/ -- the promote step deletes cache/ and manifest.json under it." >&2
    exit 2
  fi
  if [ -n "${HOME:-}" ] && [ "$OUT_ROOT_RESOLVED" = "$(cd "$HOME" && pwd -P 2>/dev/null || printf '%s' "$HOME")" ]; then
    echo "refresh-graph-map: REFUSING --out-root=\$HOME ($OUT_ROOT) -- point it at a dedicated subdirectory, not the home directory itself." >&2
    exit 2
  fi
  if [ "$OUT_ROOT_RESOLVED" = "$CORPUS_ROOT_RESOLVED" ]; then
    echo "refresh-graph-map: REFUSING --out-root=<corpus root> ($OUT_ROOT) -- that is the in-corpus case; omit --out-root/GRAPHIFY_OUT_ROOT instead." >&2
    exit 2
  fi
  case "$OUT_ROOT_RESOLVED/" in
    "$CORPUS_ROOT_RESOLVED"/*)
      echo "refresh-graph-map: REFUSING --out-root inside the corpus ($OUT_ROOT) -- that still churns inside the watched corpus; point it at a directory outside $CORPUS_ROOT_RESOLVED." >&2
      exit 2 ;;
  esac
  OUT_OF_CORPUS=1
  OUT_DIR="$OUT_ROOT_RESOLVED/$GRAPHIFY_OUT_NAME"
else
  OUT_DIR="$CORPUS_ROOT/$GRAPHIFY_OUT_NAME"
fi
if { [ "$GRAPHIFY_OUT_NAME" != "graphify-out" ] || [ "$OUT_OF_CORPUS" -eq 1 ]; } && [ -L "$OUT_DIR" ]; then
  echo "refresh-graph-map: REFUSING to use $OUT_DIR as the graphify out dir -- that path is a SYMLINK, which would place the promote somewhere other than the validated out dir. Point it at a real directory." >&2
  exit 2
fi
if { [ "$GRAPHIFY_OUT_NAME" != "graphify-out" ] || [ "$OUT_OF_CORPUS" -eq 1 ]; } && [ -d "$OUT_DIR" ]; then
  _out_is_graphify=0
  for _marker in "$OUT_DIR"/.graphify_* "$OUT_DIR"/.promote* \
                 "$OUT_DIR"/.cache.previous.*; do
    if [ -e "$_marker" ]; then _out_is_graphify=1; break; fi
  done
  if ! _out_listing=$(ls -A "$OUT_DIR" 2>/dev/null); then
    echo "refresh-graph-map: REFUSING to use $OUT_DIR as the graphify out dir -- it exists but could not be listed (permissions?), so its contents cannot be checked before a destructive promote." >&2
    exit 2
  fi
  if [ "$_out_is_graphify" -eq 0 ] && [ -n "$_out_listing" ]; then
    echo "refresh-graph-map: REFUSING to use $OUT_DIR as the graphify out dir -- it is a non-empty directory carrying none of graphify's control files, so it is unrelated content, not a graph output. Promoting into it would destroy $OUT_DIR/cache and $OUT_DIR/manifest.json." >&2
    exit 2
  fi
fi
REPORT="$OUT_DIR/GRAPH_REPORT.md"

_door_rc=0
PATH="$PATH:/usr/local/bin:/usr/bin:/bin" bash "$REPO_ROOT/scripts/lib/test-run-guard" check refresh-graph-map "$OUT_DIR" ${MAPS_DIR:+"$MAPS_DIR"} || _door_rc=$?
[ "$_door_rc" -ne 77 ] || exit 77

_promote_lock_seconds() {
  local v="${!1-$2}"
  case "$v" in
    ''|*[!0-9]*|???????*)
      echo "refresh-graph-map: WARN $1='$v' is not a whole number of at most 6 digits -- using the default $2" >&2
      v="$2" ;;
  esac
  printf '%s' "$v"
}
PROMOTE_LOCK="$OUT_DIR/.promote.lock"
PROMOTE_LOCK_TIMEOUT_SECONDS=$(_promote_lock_seconds GRAPHIFY_PROMOTE_LOCK_TIMEOUT_SECONDS 120)
PROMOTE_LOCK_STALE_SECONDS=$(_promote_lock_seconds GRAPHIFY_PROMOTE_LOCK_STALE_SECONDS 600)
PROMOTE_LOCK_LIVE_WAIT_SECONDS=$(_promote_lock_seconds GRAPHIFY_PROMOTE_LOCK_LIVE_WAIT_SECONDS 2700)
PROMOTE_LOCK_HELD=0
PROMOTE_LOCK_TOKEN=""
PROMOTE_STAGE=""
CACHE_BACKUP=""

EXTRACTION_LOCK="$OUT_DIR/.extraction.lock"
EXTRACTION_LOCK_TIMEOUT_SECONDS="${GRAPHIFY_EXTRACTION_LOCK_TIMEOUT_SECONDS:-10}"
EXTRACTION_LOCK_STALE_SECONDS="${GRAPHIFY_EXTRACTION_LOCK_STALE_SECONDS:-7200}"
case "$EXTRACTION_LOCK_TIMEOUT_SECONDS" in ''|*[!0-9]*) EXTRACTION_LOCK_TIMEOUT_SECONDS=10 ;; esac
case "$EXTRACTION_LOCK_STALE_SECONDS" in ''|*[!0-9]*) EXTRACTION_LOCK_STALE_SECONDS=7200 ;; esac
EXTRACTION_LOCK_HELD=0
EXTRACTION_LOCK_TOKEN=""

: extraction_lock_protocol_begin
_extraction_lock_release() {
  local cur=""
  if [ "$EXTRACTION_LOCK_HELD" -eq 1 ]; then
    EXTRACTION_LOCK_HELD=0
    [ -d "$EXTRACTION_LOCK" ] || return 0
    cur=$(cat "$EXTRACTION_LOCK/owner" 2>/dev/null) || cur=""
    if [ "$cur" != "$EXTRACTION_LOCK_TOKEN" ]; then
      echo "refresh-graph-map: WARN extraction lock $EXTRACTION_LOCK was taken over by another refresh while we held it (owner token mismatch) -- not releasing the successor's lock" >&2
      return 0
    fi
    rm -rf "$EXTRACTION_LOCK" 2>/dev/null || true
  fi
}

_extraction_lock_test_seam() {
  local gate="${GRAPHIFY_EXTRACTION_TEST_TAKEOVER_GATE:-}" i=0
  [ -n "$gate" ] || return 0
  mkdir "$gate/first" 2>/dev/null || return 0
  : > "$gate/paused"
  while [ ! -e "$gate/go" ] && [ "$i" -lt 1500 ]; do
    sleep 0.01
    i=$((i + 1))
  done
  return 0
}

_extraction_lock_takeover() {
  local sideline="$EXTRACTION_LOCK.stale.$$.$RANDOM" got=""
  _extraction_lock_test_seam
  if mv "$EXTRACTION_LOCK" "$sideline" 2>/dev/null; then
    got=$(cat "$sideline/owner" 2>/dev/null) || got=""
    if [ "$got" != "$2" ]; then
      if [ ! -e "$EXTRACTION_LOCK" ] && mv "$sideline" "$EXTRACTION_LOCK" 2>/dev/null; then
        echo "refresh-graph-map: extraction lock $EXTRACTION_LOCK was replaced by a live holder before our takeover landed -- restored it, not proceeding with the takeover" >&2
      else
        rm -rf "$sideline" 2>/dev/null || true
        echo "refresh-graph-map: extraction lock $EXTRACTION_LOCK was replaced before our takeover landed and its slot is already re-taken -- dropped the sidelined copy, not proceeding with the takeover" >&2
      fi
      return 1
    fi
    echo "refresh-graph-map: WARN extraction lock $EXTRACTION_LOCK $1 -- taking over" >&2
    rm -rf "$sideline" 2>/dev/null || true
    return 0
  fi
  return 1
}

_extraction_lock_acquire() {
  local waited=0 missing_polls=0 held_at now age token judged_owner cur
  while :; do
    # prim-ok: bounded stale takeover and exclusive owner publication require this directory protocol, not with_lock's PID file.
    if mkdir "$EXTRACTION_LOCK" 2>/dev/null; then
      token="$$-$RANDOM"
      if ( set -C; printf '%s\n' "$token" > "$EXTRACTION_LOCK/owner" ) 2>/dev/null; then
        if date -u +%s > "$EXTRACTION_LOCK/acquired" 2>/dev/null; then
          cur=$(cat "$EXTRACTION_LOCK/owner" 2>/dev/null) || cur=""
          if [ "$cur" = "$token" ]; then
            EXTRACTION_LOCK_TOKEN="$token"
            EXTRACTION_LOCK_HELD=1
            return 0
          fi
          continue
        fi
        cur=$(cat "$EXTRACTION_LOCK/owner" 2>/dev/null) || cur=""
        if [ "$cur" = "$token" ]; then
          rm -rf "$EXTRACTION_LOCK" 2>/dev/null || true
          echo "refresh-graph-map: extraction lock $EXTRACTION_LOCK: could not write the acquired stamp -- refusing to start (out dir: $OUT_DIR)" >&2
          return 1
        fi
        continue
      fi
      continue
    fi
    judged_owner=$(cat "$EXTRACTION_LOCK/owner" 2>/dev/null) || judged_owner=""
    held_at=$(cat "$EXTRACTION_LOCK/acquired" 2>/dev/null) || held_at=""
    case "$held_at" in ''|*[!0-9]*) held_at="" ;; esac
    if [ -n "$held_at" ]; then
      missing_polls=0
      now=$(date -u +%s)
      age=$(( now - held_at ))
      if [ "$age" -ge "$EXTRACTION_LOCK_STALE_SECONDS" ]; then
        if _extraction_lock_takeover "is stale (age ${age}s >= ${EXTRACTION_LOCK_STALE_SECONDS}s)" "$judged_owner"; then
          continue
        fi
      fi
    else
      missing_polls=$((missing_polls + 1))
      if [ "$missing_polls" -ge 5 ]; then
        missing_polls=0
        if _extraction_lock_takeover "has no readable acquired stamp after a ~5s grace window (holder crashed between mkdir and stamp?)" "$judged_owner"; then
          continue
        fi
      fi
    fi
    if [ "$waited" -ge "$EXTRACTION_LOCK_TIMEOUT_SECONDS" ]; then
      echo "refresh-graph-map: extraction lock $EXTRACTION_LOCK held by another refresh-graph-map run -- another refresh is already extracting this corpus (out dir: $OUT_DIR); refusing to start a duplicate extraction. Wait for it to finish and retry, or override with GRAPHIFY_EXTRACTION_LOCK_TIMEOUT_SECONDS to wait longer." >&2
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}
: extraction_lock_protocol_end

_promote_stage_cleanup() {
  if [ -n "$CACHE_BACKUP" ] && { [ -e "$CACHE_BACKUP" ] || [ -L "$CACHE_BACKUP" ]; }; then
    if [ ! -e "$OUT_DIR/cache" ] && [ ! -L "$OUT_DIR/cache" ]; then
      mv "$CACHE_BACKUP" "$OUT_DIR/cache" 2>/dev/null || true
    else
      rm -rf "$CACHE_BACKUP" 2>/dev/null || true
    fi
  fi
  CACHE_BACKUP=""
  if [ -n "$PROMOTE_STAGE" ]; then
    rm -rf "$PROMOTE_STAGE" 2>/dev/null || true
    PROMOTE_STAGE=""
  fi
  if [ -n "$PROMOTE_ONLY" ] && [ -n "$SCRATCH" ]; then
    rm -f "$SCRATCH/.graph-structural-fields.$$" 2>/dev/null || true
  fi
}

_promote_lock_release() {
  local cur=""
  if [ "$PROMOTE_LOCK_HELD" -eq 1 ]; then
    PROMOTE_LOCK_HELD=0
    [ -d "$PROMOTE_LOCK" ] || return 0
    cur=$(cat "$PROMOTE_LOCK/owner" 2>/dev/null) || cur=""
    if [ "$cur" != "$PROMOTE_LOCK_TOKEN" ]; then
      echo "refresh-graph-map: WARN promote lock $PROMOTE_LOCK was taken over by another refresh while we held it (owner token mismatch) -- not releasing the successor's lock" >&2
      return 0
    fi
    rm -rf "$PROMOTE_LOCK" 2>/dev/null || true
  fi
}

_promote_lock_takeover() {
  local sideline="$PROMOTE_LOCK.stale.$$.$RANDOM"
  if mv "$PROMOTE_LOCK" "$sideline" 2>/dev/null; then
    echo "refresh-graph-map: WARN promote lock $PROMOTE_LOCK $1 -- taking over" >&2
    rm -rf "$sideline" 2>/dev/null || true
    return 0
  fi
  return 1
}

_promote_lock_acquire() {
  local waited=0 missing_polls=0 held_at now age token beat owner_pid live_holder=""
  local ceiling="${1:-$PROMOTE_LOCK_TIMEOUT_SECONDS}"
  while :; do
    # prim-ok: ast-update and semantic-update share this owner-token directory and stale-takeover protocol.
    if mkdir "$PROMOTE_LOCK" 2>/dev/null; then
      token="$$-$RANDOM"
      if ( set -C; printf '%s\n' "$token" > "$PROMOTE_LOCK/owner" ) 2>/dev/null; then
        date -u +%s > "$PROMOTE_LOCK/acquired" 2>/dev/null || true
        PROMOTE_LOCK_TOKEN="$token"
        PROMOTE_LOCK_HELD=1
        return 0
      fi
      continue
    fi
    held_at=$(cat "$PROMOTE_LOCK/acquired" 2>/dev/null) || held_at=""
    case "$held_at" in ''|*[!0-9]*) held_at="" ;; esac
    if [ -n "$held_at" ]; then
      missing_polls=0
      beat=$(cat "$PROMOTE_LOCK/heartbeat" 2>/dev/null) || beat=""
      case "$beat" in ''|*[!0-9]*) beat="" ;; esac
      if [ -n "$beat" ] && [ "$beat" -gt "$held_at" ]; then held_at="$beat"; fi
      now=$(date -u +%s)
      age=$(( now - held_at ))
      if [ "$age" -ge "$PROMOTE_LOCK_STALE_SECONDS" ]; then
        owner_pid=$(cat "$PROMOTE_LOCK/owner" 2>/dev/null) || owner_pid=""
        owner_pid="${owner_pid%%-*}"
        case "$owner_pid" in ''|*[!0-9]*) owner_pid="" ;; esac
        if [ -n "$owner_pid" ] && kill -0 "$owner_pid" 2>/dev/null; then
          if [ -z "$live_holder" ]; then
            live_holder="$owner_pid"
            [ "$PROMOTE_LOCK_LIVE_WAIT_SECONDS" -le "$ceiling" ] || ceiling="$PROMOTE_LOCK_LIVE_WAIT_SECONDS"
            echo "refresh-graph-map: promote lock $PROMOTE_LOCK is ${age}s old but its holder pid $owner_pid is alive -- waiting up to ${ceiling}s, no takeover" >&2
          fi
        elif _promote_lock_takeover "is stale (age ${age}s >= ${PROMOTE_LOCK_STALE_SECONDS}s)"; then
          continue
        fi
      fi
    else
      missing_polls=$((missing_polls + 1))
      if [ "$missing_polls" -ge 5 ]; then
        missing_polls=0
        if _promote_lock_takeover "has no readable acquired stamp after a ~5s grace window (holder crashed between mkdir and stamp?)"; then
          continue
        fi
      fi
    fi
    if [ "$waited" -ge "$ceiling" ]; then
      if [ -n "$live_holder" ]; then
        echo "refresh-graph-map: promote lock $PROMOTE_LOCK still held by live pid $live_holder after ${ceiling}s -- giving up, no takeover" >&2
        return 1
      fi
      echo "refresh-graph-map: promote lock $PROMOTE_LOCK held by another refresh-graph-map run after ${ceiling}s -- giving up (another refresh is in progress against this out dir)" >&2
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

_scratch_cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ -d "$SCRATCH/$GRAPHIFY_OUT_NAME" ] && [ -f "$SCRATCH/$GRAPHIFY_OUT_NAME/graph.json" ]; then
    local qdir="${SCRATCH}.quarantine" qn=0
    while [ -e "$qdir" ]; do qn=$((qn + 1)); qdir="${SCRATCH}.$qn.quarantine"; done
    if mv "$SCRATCH/$GRAPHIFY_OUT_NAME" "$qdir" 2>/dev/null; then
      echo "refresh-graph-map: promote did not complete -- preserved the extracted $GRAPHIFY_OUT_NAME (graph.json, GRAPH_REPORT.md, semantic cache) at $qdir for inspection/reuse; nothing under $CORPUS_ROOT was touched" >&2
    else
      echo "refresh-graph-map: WARN promote did not complete AND quarantining $SCRATCH/$GRAPHIFY_OUT_NAME to $qdir failed -- the extracted artifact may be lost on cleanup" >&2
    fi
  fi
  [ -z "${_PRE_SCRATCH:-}" ] || rm -rf "$_PRE_SCRATCH" 2>/dev/null || true
  [ -z "${_LANE_BIN_DIR:-}" ] || rm -rf "$_LANE_BIN_DIR" 2>/dev/null || true
  rm -rf "$SCRATCH" 2>/dev/null || true
}

_graph_structural_fields() {
  local graph_json="$1" out_txt="$2"
  if command -v jq >/dev/null 2>&1; then
    jq -r '
      ((.nodes // [])[]      | "node id=\(.id // "") source_file=\(.source_file // "") source_url=\(.source_url // "")"),
      ((((.links // []) + (.edges // []))[]) | "link source=\(.source // "") target=\(.target // "") source_file=\(.source_file // "")"),
      ((.hyperedges // [])[] | "hyperedge id=\(.id // "") source_file=\(.source_file // "") nodes=\(((.nodes // []) | join(",")))")
    ' "$graph_json" > "$out_txt" 2>/dev/null
    return $?
  fi
  python3 - "$graph_json" > "$out_txt" 2>/dev/null <<'PYEOF'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)
def s(v):
    return "" if v is None else str(v)
for n in data.get("nodes") or []:
    print("node id=%s source_file=%s source_url=%s" % (s(n.get("id")), s(n.get("source_file")), s(n.get("source_url"))))
for l in (data.get("links") or []) + (data.get("edges") or []):
    print("link source=%s target=%s source_file=%s" % (s(l.get("source")), s(l.get("target")), s(l.get("source_file"))))
for h in data.get("hyperedges") or []:
    nodes_field = ",".join(s(x) for x in (h.get("nodes") or []))
    print("hyperedge id=%s source_file=%s nodes=%s" % (s(h.get("id")), s(h.get("source_file")), nodes_field))
PYEOF
  return $?
}

_report_leftover_scratches() {
  local d
  for d in "$SCRATCH_PARENT/graphify-refresh-$NAME-"*; do
    if [ -f "$d/graphify-out/graph.json" ] || { [ -f "$d/graph.json" ] && [ "${d%.quarantine}" != "$d" ]; }; then
      echo "refresh-graph-map: NOTE leftover extraction artifact from an earlier run at $d holds a graph.json -- left untouched (not deleted); recover it before removing it" >&2
    fi
  done
}

: backup_prune_protocol_begin
_prune_graphify_backups() {
  local out="$1" keep="${GRAPHIFY_BACKUP_KEEP:-3}"
  local entry name pruned=0 total=0 drop idx=0
  local -a dirs=() sorted=()
  case "$keep" in
    ''|*[!0-9]*|?????*)
      echo "refresh-graph-map: WARN GRAPHIFY_BACKUP_KEEP must be a non-negative integer (got '$keep') -- using default 3" >&2
      keep=3
      ;;
  esac
  keep=$((10#$keep))
  [ "$keep" -gt 0 ] || return 0
  [ -n "$out" ] || return 0
  [ -d "$out" ] || return 0
  for entry in "$out"/*/; do
    [ -e "$entry" ] || continue
    entry="${entry%/}"
    name="${entry##*/}"
    case "$name" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
        [ -L "$entry" ] && continue
        [ -d "$entry" ] || continue
        dirs+=("$name")
        total=$((total + 1))
        ;;
    esac
  done
  [ "$total" -gt "$keep" ] || return 0
  while IFS= read -r name; do
    sorted+=("$name")
  done < <(printf '%s\n' "${dirs[@]}" | sort)
  drop=$(( total - keep ))
  for name in "${sorted[@]}"; do
    idx=$((idx + 1))
    [ "$idx" -le "$drop" ] || break
    if rm -rf -- "${out:?}/$name" 2>/dev/null; then
      pruned=$((pruned + 1))
    else
      echo "refresh-graph-map: WARN could not prune backup dir $out/$name" >&2
    fi
  done
  [ "$pruned" -gt 0 ] && echo "refresh-graph-map: pruned $pruned dated backup dir(s) under $out (kept newest $keep)" >&2
  return 0
}
: backup_prune_protocol_end

_corpus_root_marker() { ( cd "$CORPUS_ROOT" 2>/dev/null && pwd -P ); }

_promote_only_prepare() {
  local dir="$PROMOTE_ONLY" base have want
  while [ -n "${dir%/}" ] && [ "${dir%/}" != "$dir" ]; do dir="${dir%/}"; done
  case "$dir" in
    /*|[A-Za-z]:[/\\]*) ;;
    *) dir="$PWD/$dir" ;;
  esac
  [ -d "$dir" ] || { echo "refresh-graph-map: --promote-only refused: not an existing directory: $PROMOTE_ONLY" >&2; exit 2; }
  base="${dir##*/}"
  case "$base" in
    "graphify-refresh-$NAME-"*.quarantine) PROMOTE_ONLY_SHAPE=quarantine ;;
    "graphify-refresh-$NAME-"*) PROMOTE_ONLY_SHAPE=workdir ;;
    *) echo "refresh-graph-map: --promote-only refused: '$base' is not a scratch workdir for --name $NAME (expected graphify-refresh-$NAME-* or graphify-refresh-$NAME-*.quarantine)" >&2; exit 2 ;;
  esac
  if [ "$PROMOTE_ONLY_SHAPE" = workdir ]; then
    SCRATCH_OUT="$dir/$GRAPHIFY_OUT_NAME"
    [ -d "$SCRATCH_OUT" ] || { echo "refresh-graph-map: --promote-only refused: $base holds no $GRAPHIFY_OUT_NAME/ (nothing was extracted there)" >&2; exit 2; }
  else
    SCRATCH_OUT="$dir"
  fi
  command -v python3 >/dev/null 2>&1 || { echo "refresh-graph-map: python3 not found (needed to validate and promote)" >&2; exit 2; }
  python3 - "$SCRATCH_OUT/graph.json" <<'PYEOF' || { echo "refresh-graph-map: --promote-only refused: $base graph.json is missing, does not parse, or has no nodes" >&2; exit 2; }
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)
nodes = data.get("nodes") if isinstance(data, dict) else None
sys.exit(0 if isinstance(nodes, list) and len(nodes) > 0 else 1)
PYEOF
  have="$(head -n 1 "$SCRATCH_OUT/GRAPH_REPORT.md" 2>/dev/null)" || have=""
  case "$have" in
    '# Graph Report - '*) ;;
    *) echo "refresh-graph-map: --promote-only refused: $base GRAPH_REPORT.md is missing or has no parseable '# Graph Report - ' header" >&2; exit 2 ;;
  esac
  want="$CORPUS_CLASS"
  if [ -f "$dir/.graphify-corpus" ]; then
    have="$(head -n 1 "$dir/.graphify-corpus" 2>/dev/null)" || have=""
    [ "$have" = "$want" ] || { echo "refresh-graph-map: --promote-only refused: $base was extracted as corpus class '$have', this run is '$want'" >&2; exit 2; }
  elif [ "$ALLOW_UNVERIFIED" -ne 1 ]; then
    echo "refresh-graph-map: --promote-only refused: $base carries no .graphify-corpus marker, so its corpus class cannot be verified (pass --allow-unverified-corpus if you know it was extracted from this corpus)" >&2; exit 2
  fi
  want="$(_corpus_root_marker)" || want=""
  if [ -f "$dir/.graphify-source-root" ]; then
    have="$(head -n 1 "$dir/.graphify-source-root" 2>/dev/null)" || have=""
    [ "$have" = "$want" ] || { echo "refresh-graph-map: --promote-only refused: $base was extracted from a different corpus root than --corpus-root" >&2; exit 2; }
  elif [ "$ALLOW_UNVERIFIED" -ne 1 ]; then
    echo "refresh-graph-map: --promote-only refused: $base carries no .graphify-source-root marker, so its corpus root cannot be verified (pass --allow-unverified-corpus if you know it was extracted from this corpus)" >&2; exit 2
  fi
  SCRATCH="$dir"
  PROMOTE_ONLY_DIR="$dir"
  mkdir -p "$OUT_DIR"
  trap '_promote_stage_cleanup; _promote_lock_release; _extraction_lock_release' EXIT
  _extraction_lock_acquire || exit 2
}

_promote_only_post_lock() {
  if [ -f "$OUT_DIR/manifest.json" ] && [ "$OUT_DIR/manifest.json" -nt "$SCRATCH_OUT/graph.json" ]; then
    if [ "$FORCE" -eq 1 ]; then
      echo "refresh-graph-map: --force: promoting $PROMOTE_ONLY_DIR although $OUT_DIR holds a promoted manifest newer than its graph.json" >&2
    else
      echo "refresh-graph-map: --promote-only refused: $OUT_DIR holds a promoted manifest newer than $PROMOTE_ONLY_DIR's graph.json -- promoting it would regress a newer graph (pass --force to override)" >&2
      exit 2
    fi
  fi
  python3 "$HERE/harden-graph.py" --out "$SCRATCH_OUT" --root "$CORPUS_ROOT" >&2 \
    || { echo "refresh-graph-map: harden-graph failed -- $PROMOTE_ONLY_DIR left unpromoted (and untouched)" >&2; exit 2; }
}

_merge_staged_graph() {
  local OUT_DIR="$1"
  python3 "$HERE/semantic-merge.py" merge --name "$NAME" --out "$OUT_DIR" --scratch "$SCRATCH" --plan "$OUT_DIR/plan.json" \
    --evict-cache "$OUT_DIR/cache/semantic" >&2
}

if [ "$DO_UPDATE" -eq 1 ]; then
  GRAPHIFY_PROMOTE_MIN_RETAIN_PCT="${GRAPHIFY_PROMOTE_MIN_RETAIN_PCT:-90}"
  case "$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_PROMOTE_MIN_RETAIN_PCT must be a non-negative integer <= 100 (got '$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT')" >&2; exit 1 ;;
  esac
  [ "$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT" -le 100 ] || { echo "refresh-graph-map: GRAPHIFY_PROMOTE_MIN_RETAIN_PCT must be a non-negative integer <= 100 (got '$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT')" >&2; exit 1; }
fi

if [ -n "$PROMOTE_ONLY" ]; then
  _promote_only_prepare
fi

if [ "$DO_UPDATE" -eq 1 ]; then
if [ "$DO_EXTRACT" -eq 1 ]; then
  command -v "$GRAPHIFY_MAP" >/dev/null 2>&1 || { echo "refresh-graph-map: '$GRAPHIFY_MAP' not on PATH (needed for --update; use --no-update to publish from an existing report)" >&2; exit 2; }
  command -v python3 >/dev/null 2>&1 || { echo "refresh-graph-map: python3 not found (needed to write manifest.json for freshness verification)" >&2; exit 2; }
  SCRATCH_PARENT="${SCRATCH:-${TMPDIR:-/tmp}}"
  mkdir -p "$SCRATCH_PARENT" || { echo "refresh-graph-map: cannot create scratch parent: $SCRATCH_PARENT" >&2; exit 1; }
  _report_leftover_scratches
  # prim-ok: recovery scans and quarantine identify these corpus-named scratch directories; tmpdir's generic prefix would hide them.
  SCRATCH="$(mktemp -d "$SCRATCH_PARENT/graphify-refresh-$NAME-XXXXXX")" \
    || { echo "refresh-graph-map: cannot create a scratch workdir under $SCRATCH_PARENT" >&2; exit 1; }
  trap '_scratch_cleanup; _promote_stage_cleanup; _promote_lock_release; _extraction_lock_release' EXIT
  mkdir -p "$OUT_DIR"
  _extraction_lock_acquire || exit 2
  if [ -n "${GRAPHIFY_EXTRACTION_TEST_HOLD_SECONDS:-}" ]; then
    sleep "$GRAPHIFY_EXTRACTION_TEST_HOLD_SECONDS"
  fi
  _corpus_clean() {
    local out
    out="$(git -C "$CORPUS_ROOT" status --porcelain \
             --untracked-files=normal --ignore-submodules=none \
             -- . ":(exclude)$GRAPHIFY_OUT_NAME" 2>/dev/null)" || return 1
    [ -z "$out" ]
  }
  corpus_pullable=0
  if git -C "$CORPUS_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if prefix_out="$(git -C "$CORPUS_ROOT" rev-parse --show-prefix 2>/dev/null)" \
       && [ -z "$prefix_out" ]; then
      timeout_bin=""
      for _t in timeout gtimeout; do
        if command -v "$_t" >/dev/null 2>&1 && "$_t" -k 1 1 true >/dev/null 2>&1; then
          timeout_bin="$_t"; break
        fi
      done
      if [ -f "$CORPUS_ROOT/.single-writer" ] && ! _corpus_clean; then
        corpus_branch="$(git -C "$CORPUS_ROOT" branch --show-current 2>/dev/null)"
        if [ "$corpus_branch" != "main" ] && [ "$corpus_branch" != "master" ]; then
          echo "refresh-graph-map: single-writer corpus is on branch '${corpus_branch:-<detached>}', not its default — pre-pull auto-commit skipped; freshness pull skipped as before" >&2
        elif ! git -C "$CORPUS_ROOT" diff --cached --quiet; then
          echo "refresh-graph-map: single-writer index already has staged work — not auto-committing over it; freshness pull skipped as before" >&2
        elif [ -z "$timeout_bin" ]; then
          echo "refresh-graph-map: single-writer pre-pull auto-commit SKIPPED — no 'timeout'/'gtimeout' supporting GNU -k is available to bound the vault hooks; freshness pull skipped as before" >&2
        elif git -C "$CORPUS_ROOT" add -A >/dev/null 2>&1; then
          if "$timeout_bin" -k 5 60 git -C "$CORPUS_ROOT" commit -q -m "chore: pre-pull auto-commit (refresh-graph-map)" >/dev/null 2>&1; then
            echo "refresh-graph-map: single-writer corpus was dirty — auto-committed before the freshness pull" >&2
          else
            git -C "$CORPUS_ROOT" reset -q
            echo "refresh-graph-map: single-writer pre-pull auto-commit failed — restored the clean index; freshness pull skipped as before" >&2
          fi
        else
          git -C "$CORPUS_ROOT" reset -q
          echo "refresh-graph-map: single-writer pre-pull add -A failed — restored the clean index; freshness pull skipped as before" >&2
        fi
      fi
      _corpus_clean && corpus_pullable=1
    fi
  fi
  if [ "$corpus_pullable" = 1 ]; then
    pull_t="${GRAPHIFY_PULL_TIMEOUT_SECONDS:-60}"
    case "$pull_t" in ''|*[!0-9]*) pull_t=0 ;; esac
    pull_ok=0
    if [ "$pull_t" -le 0 ]; then
      echo "refresh-graph-map: pull-before-regenerate disabled (GRAPHIFY_PULL_TIMEOUT_SECONDS not a positive integer); regenerating from the current checkout" >&2
    elif [ -z "$timeout_bin" ]; then
      echo "refresh-graph-map: pull-before-regenerate SKIPPED — no 'timeout'/'gtimeout' supporting GNU -k is available to bound the fetch (macOS: brew install coreutils provides gtimeout); refusing to fetch unbounded, regenerating from the current checkout" >&2
    else
      if GIT_TERMINAL_PROMPT=0 "$timeout_bin" -k 5 "$pull_t" \
           git -C "$CORPUS_ROOT" \
             -c http.lowSpeedLimit=1000 -c "http.lowSpeedTime=$pull_t" \
             -c "core.sshCommand=ssh -o ConnectTimeout=$pull_t -o BatchMode=yes" \
             fetch --quiet >/dev/null 2>&1; then
        if _corpus_clean; then
          git -C "$CORPUS_ROOT" -c core.hooksPath=/dev/null merge --ff-only '@{u}' >/dev/null 2>&1 && pull_ok=1
        fi
      fi
      if [ "$pull_ok" = 1 ]; then
        echo "refresh-graph-map: fast-forwarded $CORPUS_ROOT to its upstream before regenerating" >&2
      else
        echo "refresh-graph-map: WARN could not fast-forward $CORPUS_ROOT (no upstream, offline, fetch timed out, diverged, or the tree went dirty during the fetch); regenerating from the current checkout" >&2
      fi
    fi
  else
    echo "refresh-graph-map: pull-before-regenerate skipped for $CORPUS_ROOT (not a clean git toplevel); regenerating from the current checkout" >&2
  fi
  _abs_path() {
    case "$1" in
      /*) printf '%s\n' "$1" ;;
      *) printf '%s\n' "$PWD/$1" ;;
    esac
  }
  _canon_path() {
    (
      local abs suffix comp new resolved
      abs="$(_abs_path "$1")"
      suffix=""
      while [ ! -d "$abs" ] && [ "$abs" != "/" ] && [ -n "$abs" ]; do
        new="${abs%/*}"
        if [ "$new" = "$abs" ]; then
          break
        fi
        comp="${abs##*/}"
        if [ -n "$suffix" ]; then suffix="$comp/$suffix"; else suffix="$comp"; fi
        abs="$new"
        [ -n "$abs" ] || abs="/"
      done
      if [ -d "$abs" ]; then
        if resolved="$(cd "$abs" 2>/dev/null && pwd -P)" && [ -n "$resolved" ]; then
          abs="$resolved"
        else
          echo "refresh-graph-map: WARN canonicalizing '$abs' via cd/pwd failed -- keeping the original path spelling" >&2
        fi
      fi
      if [ -n "$suffix" ]; then
        printf '%s/%s\n' "${abs%/}" "$suffix"
      else
        printf '%s\n' "$abs"
      fi
    )
  }
  _lc() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }
  _fs_case_insensitive() {
    case "${GRAPHIFY_FS_CASE_INSENSITIVE:-}" in
      1) return 0 ;;
      0) return 1 ;;
    esac
    if [ -n "${_GRAPHIFY_FS_CASE:+x}" ]; then
      [ "$_GRAPHIFY_FS_CASE" -eq 1 ] && return 0 || return 1
    fi
    local probe_lo probe_up i
    for i in 0 1 2 3 4 5 6 7 8 9; do
      probe_lo="$CORPUS_ROOT_CANON/.graphify-fs-probe-$$-$i-x"
      probe_up="$CORPUS_ROOT_CANON/$(printf '%s' ".graphify-fs-probe-$$-$i-x" | tr '[:lower:]' '[:upper:]')"
      if [ -e "$probe_lo" ] || [ -L "$probe_lo" ] \
         || [ -e "$probe_up" ] || [ -L "$probe_up" ]; then
        continue
      fi
      if ( umask 077; set -C; printf 'x' > "$probe_lo" ) 2>/dev/null; then
        if [ -e "$probe_up" ]; then
          _GRAPHIFY_FS_CASE=1
        else
          _GRAPHIFY_FS_CASE=0
        fi
        rm -f "$probe_lo" 2>/dev/null || true
        break
      fi
    done
    if [ -z "${_GRAPHIFY_FS_CASE:+x}" ]; then
      echo "WARN refresh-graph-map: case-sensitivity probe could not run in $CORPUS_ROOT_CANON (unwritable, or all candidate names occupied) -- falling back to the case-sensitive default, which can misread e.g. macOS/APFS as case-sensitive. Pin with GRAPHIFY_FS_CASE_INSENSITIVE=1/0 if the exclusion misbehaves." >&2
      _GRAPHIFY_FS_CASE=0
    fi
    [ "$_GRAPHIFY_FS_CASE" -eq 1 ] && return 0 || return 1
  }
  CORPUS_ROOT_CANON="$(_canon_path "$CORPUS_ROOT")"
  MAPS_DIR_CANON="$(_canon_path "$MAPS_DIR")"
  MAPS_EXCL_REL=""
  CORPUS_ROOT_TRIMMED="${CORPUS_ROOT_CANON%/}"
  if _fs_case_insensitive; then
    CORPUS_ROOT_FOLD="$(_lc "$CORPUS_ROOT_TRIMMED")"
    MAPS_DIR_FOLD="$(_lc "$MAPS_DIR_CANON")"
  else
    CORPUS_ROOT_FOLD="$CORPUS_ROOT_TRIMMED"
    MAPS_DIR_FOLD="$MAPS_DIR_CANON"
  fi
  case "$MAPS_DIR_FOLD" in
    "$CORPUS_ROOT_FOLD"/*) MAPS_EXCL_REL="${MAPS_DIR_CANON:$(( ${#CORPUS_ROOT_FOLD} + 1 ))}" ;;
    "$CORPUS_ROOT_FOLD") MAPS_EXCL_REL="." ;;
  esac
  if [ -z "$MAPS_EXCL_REL" ]; then
    case "$CORPUS_ROOT" in
      /*|[A-Za-z]:[/\\]*) CORPUS_ROOT_WAS_ABS=1 ;;
      *) CORPUS_ROOT_WAS_ABS=0 ;;
    esac
    case "$MAPS_DIR" in
      /*|[A-Za-z]:[/\\]*) MAPS_DIR_WAS_ABS=1 ;;
      *) MAPS_DIR_WAS_ABS=0 ;;
    esac
    if [ "$CORPUS_ROOT_WAS_ABS" != "$MAPS_DIR_WAS_ABS" ]; then
      echo "refresh-graph-map: WARN --corpus-root and --maps-dir share no common path after canonicalization (resolved to '$CORPUS_ROOT_TRIMMED' and '$MAPS_DIR_CANON') and were passed in different forms (one relative, one absolute) -- treating maps-dir as outside the corpus (no derived-page exclusion applied); pass both in the same form if maps-dir is meant to live inside corpus-root" >&2
    fi
  fi
  while [ "${MAPS_EXCL_REL#/}" != "$MAPS_EXCL_REL" ]; do MAPS_EXCL_REL="${MAPS_EXCL_REL#/}"; done
  _find_glob_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\*/\\*}"
    s="${s//\?/\\?}"
    s="${s//\[/\\[}"
    printf '%s' "$s"
  }
  CORPUS_FIND_EXCLUDES=(-not -path "./$GRAPHIFY_OUT_NAME/*" -not -path './graphify-out/*')
  CORPUS_IGNORE_FILE="$CORPUS_ROOT/.graphify-corpus-ignore"
  CORPUS_IGNORE_ENTRIES=()
  if [ -f "$CORPUS_IGNORE_FILE" ]; then
    if [ ! -r "$CORPUS_IGNORE_FILE" ]; then
      echo "refresh-graph-map: .graphify-corpus-ignore exists but is not readable; refusing to guess exclusions" >&2
      exit 1
    fi
    while IFS= read -r _ig_line || [ -n "$_ig_line" ]; do
      _ig_line="${_ig_line%$'\r'}"
      _ig_line="${_ig_line#"${_ig_line%%[![:space:]]*}"}"
      _ig_line="${_ig_line%"${_ig_line##*[![:space:]]}"}"
      case "$_ig_line" in
        ''|'#'*) continue ;;
      esac
      _ig_dotted=0
      case "$_ig_line" in ./*) _ig_dotted=1 ;; esac
      if [ "$_ig_dotted" = 1 ]; then
        while :; do
          case "$_ig_line" in
            ./*) _ig_line="${_ig_line#./}" ;;
            /*) _ig_line="${_ig_line#/}" ;;
            *) break ;;
          esac
        done
      fi
      case "$_ig_line" in
        /*|..|../*|*/..|*/../*)
          echo "refresh-graph-map: ignoring unsafe .graphify-corpus-ignore entry '$_ig_line' (must be a corpus-relative path without '..' as a path component)" >&2
          continue
          ;;
      esac
      _ig_line="${_ig_line%/}"
      if [ -z "$_ig_line" ] || [ "$_ig_line" = "." ]; then
        echo "refresh-graph-map: ignoring unsafe .graphify-corpus-ignore entry '$_ig_line' (names the corpus root)" >&2
        continue
      fi
      _ig_esc="$(_find_glob_escape "$_ig_line")"
      CORPUS_FIND_EXCLUDES+=(-not -path "./$_ig_esc/*")
      CORPUS_IGNORE_ENTRIES+=("$_ig_line")
      echo "refresh-graph-map: corpus exclusion from .graphify-corpus-ignore: $_ig_line/" >&2
    done < "$CORPUS_IGNORE_FILE"
  fi
  if [ -n "$MAPS_EXCL_REL" ]; then
    MAPS_EXCL_PREFIX="./$MAPS_EXCL_REL"
    [ "$MAPS_EXCL_REL" = "." ] && MAPS_EXCL_PREFIX="."
    MAPS_EXCL_PREFIX_ESC="$(_find_glob_escape "$MAPS_EXCL_PREFIX")"
    SLUG_ESC="$(_find_glob_escape "$SLUG")"
    CORPUS_FIND_EXCLUDES+=(-not -path "$MAPS_EXCL_PREFIX_ESC/graph/*" -not -path "$MAPS_EXCL_PREFIX_ESC/$SLUG_ESC.md")
  fi
  TRACKED_LIST=""
  if git -C "$CORPUS_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    TRACKED_LIST="$SCRATCH/.graphify-tracked-list"
    git -C "$CORPUS_ROOT" ls-files -z > "$TRACKED_LIST" \
      || { echo "refresh-graph-map: git ls-files failed in $CORPUS_ROOT" >&2; exit 1; }
  fi
  ( cd "$CORPUS_ROOT" && _verify_fs_id "corpus-root" "." "$CORPUS_ID" \
      && find . -type f -name '*.md' "${CORPUS_FIND_EXCLUDES[@]}" -print0 \
      | if [ -n "$TRACKED_LIST" ]; then
          python3 -c 'import sys
t = set(open(sys.argv[1], "rb").read().split(b"\0"))
out = sys.stdout.buffer
for p in sys.stdin.buffer.read().split(b"\0"):
    if p and p[2:] in t:
        out.write(p + b"\0")' "$TRACKED_LIST"
        else cat; fi \
      | python3 "$HERE/semantic-merge.py" noncontent-filter --root "$CORPUS_ROOT" \
      | tar --null -T - -cf - ) | ( cd "$SCRATCH" && tar -xf - ) \
    || { echo "refresh-graph-map: corpus scan/copy failed or refused (see output above)" >&2; exit 1; }
  if [ -n "$TRACKED_LIST" ]; then rm -f "$TRACKED_LIST"; fi
  SCRATCH_OUT="$SCRATCH/$GRAPHIFY_OUT_NAME"
  if [ -d "$OUT_DIR/cache" ] || [ -f "$OUT_DIR/.graphify_semantic_marker" ] \
     || [ -f "$OUT_DIR/.graphify_analysis.json" ]; then
    mkdir -p "$SCRATCH_OUT"
    if [ -d "$OUT_DIR/cache" ]; then
      cp -R "$OUT_DIR/cache" "$SCRATCH_OUT/cache" \
        || { echo "refresh-graph-map: graphify cache seed failed" >&2; exit 1; }
    fi
    for semantic_artifact in .graphify_semantic_marker .graphify_analysis.json; do
      if [ -f "$OUT_DIR/$semantic_artifact" ]; then
        cp "$OUT_DIR/$semantic_artifact" "$SCRATCH_OUT/$semantic_artifact" \
          || { echo "refresh-graph-map: graphify cache seed failed" >&2; exit 1; }
      fi
    done
  fi
  printf '%s\n' "$CORPUS_CLASS" > "$SCRATCH/.graphify-corpus"
  _corpus_root_marker > "$SCRATCH/.graphify-source-root" \
    || { echo "refresh-graph-map: could not record the corpus root marker in $SCRATCH" >&2; exit 1; }

  GRAPHIFY_RUN_DEADLINE_SECONDS="${GRAPHIFY_RUN_DEADLINE_SECONDS:-7200}"
  case "$GRAPHIFY_RUN_DEADLINE_SECONDS" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_RUN_DEADLINE_SECONDS must be a non-negative integer (got '$GRAPHIFY_RUN_DEADLINE_SECONDS')" >&2; exit 1 ;;
  esac
  GRAPHIFY_RUN_DEADLINE_SECONDS=$((10#$GRAPHIFY_RUN_DEADLINE_SECONDS))
  _deadline_bin=""
  if [ "$GRAPHIFY_RUN_DEADLINE_SECONDS" -gt 0 ]; then
    for _t in timeout gtimeout; do
      if command -v "$_t" >/dev/null 2>&1 && "$_t" -k 1 1 true >/dev/null 2>&1; then
        _deadline_bin="$_t"; break
      fi
    done
    [ -n "$_deadline_bin" ] || echo "refresh-graph-map: no functional timeout(1) — run deadline DISABLED, extraction is unbounded (macOS: brew install coreutils provides gtimeout)" >&2
  fi

  case "$BACKEND" in
    claude|claude-cli)
      _bank_preflight="$REPO_ROOT/scripts/lib/usage-preflight.sh"
      if [[ $_nc_fallback == 1 ]]; then
        if [[ -f $_bank_preflight && -n $_deadline_bin ]]; then
          _nc_verdict="$(env -u WORKER_SESSION_LANE -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID CADENCE_USAGE_LANE=native \
            CADENCE_USAGE_WORKER="graphmap-$NAME" "$_deadline_bin" -k 10 120 bash "$_bank_preflight" || true)"
        elif [[ -f $_bank_preflight ]]; then
          _nc_verdict="$(env -u WORKER_SESSION_LANE -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID CADENCE_USAGE_LANE=native \
            CADENCE_USAGE_WORKER="graphmap-$NAME" bash "$_bank_preflight" || true)"
        fi
        if [[ $_nc_verdict == PROCEED ]]; then
          echo "refresh-graph-map: no graph choice: semantic pass on this machine's Claude subscription (usage checked: PROCEED)" >&2
        elif [[ $_nc_verdict == SKIPPED-BANK ]]; then
          echo "refresh-graph-map: bank at/over threshold — extraction SKIPPED for corpus '$NAME' (graphify-out left untouched, no graph was refreshed)" >&2
          exit 3
        else
          case "$_nc_verdict" in SKIPPED-FLEET|BANK-STALE|BANK-UNKNOWN) _nc_token="$_nc_verdict" ;; *) _nc_token=none ;; esac
          echo "refresh-graph-map: no graph choice, and the subscription usage check answered $_nc_token; semantic pass skipped (graphify-out left untouched)" >&2
          _nc_alert preflight "subscription usage could not be checked ($_nc_token)" "the usage preflight did not answer PROCEED"
          exit 3
        fi
      elif [ -f "$_bank_preflight" ]; then
        if [ -n "$_deadline_bin" ]; then
          _bank_verdict="$(CADENCE_USAGE_WORKER="graphmap-$NAME" "$_deadline_bin" -k 10 120 bash "$_bank_preflight" || true)"
        else
          _bank_verdict="$(CADENCE_USAGE_WORKER="graphmap-$NAME" bash "$_bank_preflight" || true)"
        fi
        if [ -z "$_bank_verdict" ]; then
          echo "refresh-graph-map: bank preflight produced no verdict (timed out or failed) -- proceeding UNGUARDED for corpus '$NAME'" >&2
        fi
        if [ "$_bank_verdict" = "SKIPPED-BANK" ]; then
          echo "refresh-graph-map: bank at/over threshold — extraction SKIPPED for corpus '$NAME' (graphify-out left untouched, no graph was refreshed)" >&2
          exit 3
        fi
      else
        echo "refresh-graph-map: usage-preflight.sh not found at $_bank_preflight — proceeding UNGUARDED (checkout may be behind main)" >&2
      fi
      ;;
  esac

  if [ "$GRAPHIFY_BACKEND" = "claude-cli" ]; then
    GRAPHIFY_CLAUDE_CONFIG_DIR="${GRAPHIFY_CLAUDE_CONFIG_DIR:-$HOME/.claude-graphify}"
    export GRAPHIFY_CLAUDE_CONFIG_DIR
    if bash "$HERE/seed-claude-config.sh"; then
      CLAUDE_CONFIG_DIR="$GRAPHIFY_CLAUDE_CONFIG_DIR"
      export CLAUDE_CONFIG_DIR
    else
      echo "refresh-graph-map: failed to seed the hook-free Claude config dir; refusing claude-cli extraction" >&2
      exit 2
    fi
    if [[ $_nc_fallback == 1 ]]; then
      _nc_helper="$(_seeded_api_key_helper "$GRAPHIFY_CLAUDE_CONFIG_DIR/settings.json")" || _nc_helper=""
      if [[ $_nc_helper == set ]]; then
        echo "refresh-graph-map: no graph choice, and the Claude settings the run copies set apiKeyHelper; the subscription fallback refuses (graphify-out left untouched)" >&2
        _nc_alert helper "an apiKeyHelper is set in the Claude settings the graph run copies" "the subscription fallback would bill it"
        exit 3
      fi
      [[ $_nc_pass == 1 && $_nc_verdict == PROCEED && $_nc_helper == none ]] && _nc_ok=1
    fi
  fi

  if [ "$BACKEND" = "claude-api" ]; then
    GRAPHIFY_MAP_SHIM_ACCOUNTS=1
    # shellcheck source=../lib/llm-backend.sh
    . "$REPO_ROOT/scripts/lib/llm-backend.sh"
    if [ "${HIMMEL_API_ACCOUNT:-}" = auto ]; then
      _walk_rc=0
      _walk="$(node "$REPO_ROOT/scripts/lib/api-roles.mjs" walk graphify)" || _walk_rc=$?
      if [ "$_walk_rc" -eq 3 ]; then
        echo "refresh-graph-map: refusing the semantic pass: graph role map broken (${_walk#refuse }); fix or remove roles.json" >&2
        exit 2
      fi
      if [ "$_walk_rc" -ne 0 ] || ! llm_backend_api_account_list_ok "$_walk"; then
        echo "refresh-graph-map: refusing the semantic pass: the graph walk cannot be read (api-roles.mjs walk graphify exit $_walk_rc)" >&2
        exit 2
      fi
      _roster="$(node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" accounts 2>/dev/null)" || _roster=""
      _n=0
      for _a in $(printf '%s' "$_walk" | tr ',' ' '); do
        case "$_roster" in *"\"account\":\"$_a\",\"configured\":true"*) _n=$((_n + 1)) ;; esac
      done
      if [ "$_n" -gt 0 ]; then GRAPHIFY_MAP_SHIM_ACCOUNTS="$_n"; fi
    fi
    # shellcheck source=../lib/prim.sh
    . "$REPO_ROOT/scripts/lib/prim.sh"
    _LANE_BIN_DIR="$(tmpdir)" || { echo "refresh-graph-map: cannot create the API-lane shim dir" >&2; exit 1; }
    cat > "$_LANE_BIN_DIR/claude" <<'SHIM'
#!/usr/bin/env bash
case "${1:-}" in
  --help|-h) echo "claude (himmel API-lane shim): -p [--model M] [--output-format json]; the prompt is read from stdin"; exit 0 ;;
esac
model=""
while [ $# -gt 0 ]; do
  case "$1" in
    -p|--no-session-persistence) shift ;;
    --output-format|--json-schema) [ $# -ge 2 ] || exit 2; shift 2 ;;
    --model) [ $# -ge 2 ] || exit 2; model="$2"; shift 2 ;;
    *) echo "claude-api shim: refusing unexpected argument '$1'" >&2; exit 2 ;;
  esac
done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
newpath=""
IFS=: read -ra parts <<< "$PATH"
for d in "${parts[@]}"; do [ "$d" = "$here" ] || newpath="${newpath:+$newpath:}$d"; done
export PATH="$newpath"
cd "$here" || exit 2
limit=1; [ "${HIMMEL_API_ACCOUNT:-}" != auto ] || limit="$GRAPHIFY_MAP_SHIM_ACCOUNTS"
if [ "$(cat "$here/rejected" 2>/dev/null | wc -l)" -ge "$limit" ]; then
  echo "claude-api shim: the lane has rejected the account's credit or key $limit time(s) this run; not dispatching this chunk" >&2
  exit 6
fi
export HIMMEL_API_TOOLS=""
export HIMMEL_API_FALLBACK=off
out="$here/lane-out.$$"
HIMMEL_API_KIND=graphify "$GRAPHIFY_MAP_LANE_BIN" -p --model "${model:-${GRAPHIFY_MAP_ROUTED_MODEL:?claude-api shim: no routed model}}" --permission-mode default \
  --max-budget-usd "$GRAPHIFY_MAP_LANE_BUDGET" --effort "$GRAPHIFY_MAP_LANE_EFFORT" > "$out"
rc=$?
[ "$rc" -ne 6 ] || echo rejected >> "$here/rejected"
[ "$rc" -eq 0 ] || echo "claude-api shim: lane exited $rc; result: $(tail -c 400 "$out" | tr '\n' ' ')" >&2
cat "$out"; rm -f "$out"
exit "$rc"
SHIM
    chmod +x "$_LANE_BIN_DIR/claude"
    export GRAPHIFY_MAP_LANE_BIN GRAPHIFY_MAP_SHIM_ACCOUNTS GRAPHIFY_MAP_LANE_BUDGET="${GRAPHIFY_API_CALL_BUDGET_USD:-1.00}" \
      GRAPHIFY_MAP_LANE_EFFORT="${CLAUDE_CODE_EFFORT_LEVEL:-$GRAPHIFY_MAP_ROUTED_EFFORT}"
    export PATH="$_LANE_BIN_DIR:$PATH"
  fi

  _deadline_start="$(date +%s)"
  _deadline_left() {
    [ -n "$_deadline_bin" ] || { printf 'unbounded\n'; return; }
    _left=$(( GRAPHIFY_RUN_DEADLINE_SECONDS - ( $(date +%s) - _deadline_start ) ))
    [ "$_left" -gt 0 ] || _left=0
    printf '%s\n' "$_left"
  }
  _NC_LAUNCH_REFUSED="refresh-graph-map: no graph choice: the subscription fallback refused this launch (no PROCEED, or a credential or apiKeyHelper in reach)"
  _run_bounded() {
    if [[ $_nc_fallback != 1 ]] || [[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}${!LQ_API_*}" && $_nc_ok == 1 ]]; then
      _rem="$(_deadline_left)"
      if [ "$_rem" = unbounded ]; then
        env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$@"
        return $?
      fi
      if [ "$_rem" -eq 0 ]; then
        echo "refresh-graph-map: run deadline ${GRAPHIFY_RUN_DEADLINE_SECONDS}s exhausted before this stage" >&2
        return 124
      fi
      "$_deadline_bin" -k 30 "$_rem" env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$@"
    else
      echo "$_NC_LAUNCH_REFUSED" >&2
      return 2
    fi
  }

  GRAPHIFY_SECONDS_PER_CHUNK="${GRAPHIFY_SECONDS_PER_CHUNK:-130}"
  GRAPHIFY_HOLLOW_RETRY_MAX="${GRAPHIFY_HOLLOW_RETRY_MAX:-5}"
  case "$GRAPHIFY_SECONDS_PER_CHUNK" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_SECONDS_PER_CHUNK must be a positive integer (got '$GRAPHIFY_SECONDS_PER_CHUNK')" >&2; exit 1 ;;
  esac
  case "$GRAPHIFY_HOLLOW_RETRY_MAX" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_HOLLOW_RETRY_MAX must be a positive integer (got '$GRAPHIFY_HOLLOW_RETRY_MAX')" >&2; exit 1 ;;
  esac
  if [ "$((10#$GRAPHIFY_SECONDS_PER_CHUNK))" -eq 0 ]; then
    echo "refresh-graph-map: GRAPHIFY_SECONDS_PER_CHUNK must be a positive integer (got '$GRAPHIFY_SECONDS_PER_CHUNK')" >&2; exit 1
  fi
  if [ "$((10#$GRAPHIFY_HOLLOW_RETRY_MAX))" -eq 0 ]; then
    echo "refresh-graph-map: GRAPHIFY_HOLLOW_RETRY_MAX must be a positive integer (got '$GRAPHIFY_HOLLOW_RETRY_MAX')" >&2; exit 1
  fi
  if [ -z "${GRAPHIFY_MAX_CHUNKS_PER_RUN:-}" ]; then
    if [ -n "$_deadline_bin" ]; then
      GRAPHIFY_MAX_CHUNKS_PER_RUN=$(( GRAPHIFY_RUN_DEADLINE_SECONDS / 10#$GRAPHIFY_SECONDS_PER_CHUNK ))
      [ "$GRAPHIFY_MAX_CHUNKS_PER_RUN" -ge 1 ] || GRAPHIFY_MAX_CHUNKS_PER_RUN=1
    else
      GRAPHIFY_MAX_CHUNKS_PER_RUN=0
    fi
  fi
  case "$GRAPHIFY_MAX_CHUNKS_PER_RUN" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_MAX_CHUNKS_PER_RUN must be a non-negative integer (got '$GRAPHIFY_MAX_CHUNKS_PER_RUN')" >&2; exit 1 ;;
  esac
  GRAPHIFY_MAX_CHUNKS_PER_RUN=$((10#$GRAPHIFY_MAX_CHUNKS_PER_RUN))
  GRAPHIFY_HOLLOW_RETRY_MAX=$((10#$GRAPHIFY_HOLLOW_RETRY_MAX))
  _hollow_workers=$((10#$GRAPHIFY_MAX_CONCURRENCY))
  if [ "$GRAPHIFY_BACKEND" = "claude-cli" ] && [ "${GRAPHIFY_CLAUDE_CLI_PARALLEL:-}" != "1" ]; then _hollow_workers=1; fi
  _HOLLOW_STOP_AT=$((GRAPHIFY_HOLLOW_RETRY_MAX * _hollow_workers))
  _STOP_FILE="$SCRATCH/.graphify-extract-stop"
  _FAILED_FILE="$SCRATCH/.graphify-extract-failed"
  _CKPT_FILE="$SCRATCH/.graphify-extract-ckpt-failed"
  _DONE_FILE="$SCRATCH/.graphify-extract-done"
  _TRUST_FILE="$SCRATCH/.graphify-extract-trust"
  _LAST_FILE="$SCRATCH/.graphify-extract-last"
  _CAP_LEFT="$GRAPHIFY_MAX_CHUNKS_PER_RUN"
  _PRE_DONE=0
  _PRE_CKPT_FAILED=0
  _PRE_SCRATCH=""
  _STOP_KILL_GRACE="${GRAPHIFY_STOP_KILL_GRACE_SECONDS:-30}"
  case "$_STOP_KILL_GRACE" in
    ''|*[!0-9]*) echo "refresh-graph-map: GRAPHIFY_STOP_KILL_GRACE_SECONDS must be a non-negative integer (got '$_STOP_KILL_GRACE')" >&2; exit 1 ;;
  esac
  _STOP_KILL_GRACE=$((10#$_STOP_KILL_GRACE))

  _probe_claude_auth() {
    local verdict out left t
    _AUTH_CAUSE=""
    if [[ $_nc_fallback != 1 ]]; then
      [ -n "$_deadline_bin" ] || return 0
      left="$(_deadline_left)"
      t=60
      if [ "$left" != unbounded ]; then
        [ "$left" -gt 31 ] || return 0
        [ $((left - 30)) -ge 60 ] || t=$((left - 30))
      fi
      if [ -f "${_bank_preflight:-}" ]; then
        verdict="$(CADENCE_USAGE_WORKER="graphmap-$NAME" "$_deadline_bin" -k 5 20 bash "$_bank_preflight" || true)"
        [ "$verdict" != "SKIPPED-BANK" ] || return 0
      fi
      # launch-profile-ok: a one-word auth probe under the dedicated config dir that runs no tools
      out="$(printf 'ok\n' | "$_deadline_bin" -k 5 "$t" claude -p --output-format json --permission-mode default 2>/dev/null || true)"
      _AUTH_CAUSE="$(printf '%s' "$out" | python3 -I -c 'import json,sys
try:
    d=json.loads(sys.stdin.read())
except Exception:
    sys.exit(0)
if isinstance(d,dict) and d.get("is_error"):
    print(str(d.get("result",""))[:300].replace("\n"," "))' || true)"
    fi
  }
  _extract_monitor() {
    local gpid="$1" line done_n=0 hollow_n=0 giveup_n=0 pending_g=0 k n probed=0
    while IFS= read -r line; do
      printf '%s\n' "$line" >&2
      case "$line" in
        *[![:space:]]*) printf '%s\n' "$line" > "$_LAST_FILE" ;;
      esac
      case "$line" in
        *'has not been trusted'*|*'workspace trust'*)
          [ -s "$_TRUST_FILE" ] || printf '%s\n' "$line" > "$_TRUST_FILE" ;;
      esac
      case "$line" in
        '[graphify] chunk '*' failed: '*)
          if [ "$probed" -eq 0 ] && [ "$GRAPHIFY_BACKEND" = "claude-cli" ]; then
            probed=1
            ( _probe_claude_auth
              [ -z "$_AUTH_CAUSE" ] || printf 'refresh-graph-map: chunk failed: the Claude call reports: %s\n' "$_AUTH_CAUSE" >&2 ) < /dev/null &
          fi ;;
      esac
      case "$line" in
        '[graphify] chunk of '*' still hollow after '*' giving up on this chunk'*)
          printf '%s\n' "$line" >> "$_FAILED_FILE" ;;
        '[graphify] incremental cache checkpoint failed'*)
          printf '%s\n' "$line" >> "$_CKPT_FILE" ;;
      esac
      [ -s "$_STOP_FILE" ] && continue
      case "$line" in
        '[graphify extract] chunk '*' done'*)
          done_n=$((done_n + 1)); hollow_n=0
          if [ "$pending_g" -gt 0 ]; then pending_g=$((pending_g - 1)); else giveup_n=0; fi
          k="${line#'[graphify extract] chunk '}"; n="${k#*/}"; k="${k%%/*}"; n="${n%% *}"
          case "$k$n" in ''|*[!0-9]*) continue ;; esac
          printf '%s\n' "$done_n" > "$_DONE_FILE"
          if [ "$_CAP_LEFT" -gt 0 ] && [ "$done_n" -ge "$_CAP_LEFT" ] && [ "$done_n" -lt "$n" ]; then
            printf 'cap %s\n' "$((done_n + _PRE_DONE))" > "$_STOP_FILE"
            kill -TERM "$gpid" 2>/dev/null || true
          fi ;;
        '[graphify] chunk of '*' still hollow after '*' giving up on this chunk'*)
          giveup_n=$((giveup_n + 1)); pending_g=$((pending_g + 1))
          if [ "$giveup_n" -ge "$GRAPHIFY_HOLLOW_RETRY_MAX" ]; then
            printf 'hollow %s %s\n' "$done_n" "$giveup_n" > "$_STOP_FILE"
            kill -TERM "$gpid" 2>/dev/null || true
          fi ;;
        *'after a hollow response'*)
          hollow_n=$((hollow_n + 1))
          if [ "$hollow_n" -ge "$_HOLLOW_STOP_AT" ]; then
            printf 'hollow %s %s\n' "$done_n" "$hollow_n" > "$_STOP_FILE"
            kill -TERM "$gpid" 2>/dev/null || true
          fi ;;
      esac
    done
    wait
  }

  _run_extract() {
    local rem fifo="$SCRATCH/.graphify-extract.fifo" gpid mpid rc=0 i stop_at="" killed=0
    rm -f "$fifo" "$_STOP_FILE" "$_FAILED_FILE" "$_CKPT_FILE" "$_DONE_FILE" "$_TRUST_FILE" "$_LAST_FILE"
    rem="$(_deadline_left)"
    if [ "$rem" != unbounded ] && [ "$rem" -eq 0 ]; then
      echo "refresh-graph-map: run deadline ${GRAPHIFY_RUN_DEADLINE_SECONDS}s exhausted before this stage" >&2
      return 124
    fi
    mkfifo "$fifo" || return 1
    if [[ $_nc_fallback != 1 ]] || [[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}${!LQ_API_*}" && $_nc_ok == 1 ]]; then
      if [ "$rem" = unbounded ]; then
        env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$@" > "$fifo" 2>&1 &
      else
        "$_deadline_bin" -k 30 "$rem" env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$@" > "$fifo" 2>&1 &
      fi
    else
      ( echo "$_NC_LAUNCH_REFUSED"; false ) > "$fifo" 2>&1 &
    fi
    gpid=$!
    _extract_monitor "$gpid" < "$fifo" &
    mpid=$!
    while kill -0 "$gpid" 2>/dev/null; do
      if [ -s "$_STOP_FILE" ]; then
        [ -n "$stop_at" ] || stop_at=$SECONDS
        if [ "$killed" -eq 0 ] && [ $((SECONDS - stop_at)) -ge "$_STOP_KILL_GRACE" ]; then
          pkill -KILL -P "$gpid" 2>/dev/null || true
          kill -KILL "$gpid" 2>/dev/null || true
          killed=1
        fi
      fi
      sleep 0.2
    done
    wait "$gpid" || rc=$?
    for i in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$mpid" 2>/dev/null || break
      sleep 0.5
    done
    kill "$mpid" 2>/dev/null || true
    wait "$mpid" 2>/dev/null || true
    rm -f "$fifo"
    return "$rc"
  }

  _KEEP_FAILED=0
  _keep_finished_chunks() {
    local note="${1:-}"
    [ -d "$SCRATCH_OUT/cache" ] || [ -n "$note" ] || return 0
    _promote_lock_acquire "$PROMOTE_LOCK_LIVE_WAIT_SECONDS" || exit 2
    if mkdir -p "$OUT_DIR/cache" \
       && { [ ! -d "$SCRATCH_OUT/cache" ] || cp -R "$SCRATCH_OUT/cache/." "$OUT_DIR/cache/"; } \
       && : > "$OUT_DIR/.graphify_resume_cache"; then
      echo "refresh-graph-map: finished chunks kept in $OUT_DIR/cache (graph NOT promoted); the next run resumes from them" >&2
    else
      _KEEP_FAILED=1
      echo "refresh-graph-map: WARN could not keep the finished chunks in $OUT_DIR/cache -- the next run restarts from the last promoted cache" >&2
    fi
    if [ -n "$note" ]; then
      printf '%s %s\n' "$(date +%s)" "$note" >> "$OUT_DIR/.graphify_failed_chunks" || true
    fi
    _promote_lock_release
  }

  echo "refresh-graph-map: chunk cap=$GRAPHIFY_MAX_CHUNKS_PER_RUN per run (deadline ${GRAPHIFY_RUN_DEADLINE_SECONDS}s / ${GRAPHIFY_SECONDS_PER_CHUNK}s per chunk; 0 = uncapped), hollow no-progress limit=$GRAPHIFY_HOLLOW_RETRY_MAX per worker" >&2
  echo "refresh-graph-map: incremental update on scratchpad copy ($SCRATCH) backend=$BACKEND deadline=${GRAPHIFY_RUN_DEADLINE_SECONDS}s" >&2
  _RECENT_DAYS=7
  _SKIP_MAIN=0
  _prepass_recent() {
    local pre="" n total
    [ "$GRAPHIFY_MAX_CHUNKS_PER_RUN" -gt 0 ] || return 0
    n="$( cd "$SCRATCH" && find . -type f -name '*.md' -mtime "-$_RECENT_DAYS" -not -path "./$GRAPHIFY_OUT_NAME/*" | wc -l )"
    total="$( cd "$SCRATCH" && find . -type f -name '*.md' -not -path "./$GRAPHIFY_OUT_NAME/*" | wc -l )"
    n="${n//[[:space:]]/}"; total="${total//[[:space:]]/}"
    [ "$n" -gt 0 ] && [ "$n" -lt "$total" ] || return 0
    # prim-ok: a sibling of the scratch, not named graphify-refresh-<name>-* so leftover scans and --promote-only never mistake it for a run workdir.
    pre="$(mktemp -d "$SCRATCH_PARENT/graphify-recent-$NAME-XXXXXX")" || { echo "refresh-graph-map: WARN cannot create the recent-notes scratch -- skipping the pre-pass" >&2; return 0; }
    _PRE_SCRATCH="$pre"
    ( cd "$SCRATCH" && find . -type f -name '*.md' -mtime "-$_RECENT_DAYS" -not -path "./$GRAPHIFY_OUT_NAME/*" -print0 \
        | tar --null -T - -cf - ) | ( cd "$pre" && tar -xf - ) \
      || { echo "refresh-graph-map: WARN could not copy the recent notes -- skipping the pre-pass" >&2; return 0; }
    if [ -d "$SCRATCH_OUT" ]; then
      cp -R "$SCRATCH_OUT" "$pre/$GRAPHIFY_OUT_NAME" \
        || { echo "refresh-graph-map: graphify cache seed failed" >&2; exit 1; }
    fi
    cp "$SCRATCH/.graphify-corpus" "$SCRATCH/.graphify-source-root" "$pre/" \
      || { echo "refresh-graph-map: could not record the corpus markers in the recent-notes scratch" >&2; exit 1; }
    echo "refresh-graph-map: pre-pass: ${n//[[:space:]]/} notes modified in the last $_RECENT_DAYS days, extracted first (uncached ones only) within the chunk cap ($pre)" >&2
    _rc=0
    _run_extract "$GRAPHIFY_MAP" "$pre" --update --backend "$GRAPHIFY_BACKEND" ${_TOKEN_BUDGET_ARGS[@]+"${_TOKEN_BUDGET_ARGS[@]}"} --max-concurrency "$GRAPHIFY_MAX_CONCURRENCY" --api-timeout "$GRAPHIFY_API_TIMEOUT" || _rc=$?
    [ ! -s "$_DONE_FILE" ] || _PRE_DONE="$(cat "$_DONE_FILE")"
    [ ! -s "$_CKPT_FILE" ] || _PRE_CKPT_FAILED=1
    if [ -d "$pre/$GRAPHIFY_OUT_NAME/cache" ]; then
      { mkdir -p "$SCRATCH_OUT/cache" && cp -R "$pre/$GRAPHIFY_OUT_NAME/cache/." "$SCRATCH_OUT/cache/"; } \
        || { echo "refresh-graph-map: could not merge the pre-pass cache" >&2; exit 2; }
    fi
    rm -rf "$pre"; _PRE_SCRATCH=""
    if [ -s "$_FAILED_FILE" ] || [ -s "$_STOP_FILE" ] || [ "$_rc" -eq 124 ] || [ "$_rc" -eq 137 ]; then _SKIP_MAIN=1; return 0; fi
    [ "$_rc" -eq 0 ] || echo "refresh-graph-map: WARN the recent-notes pre-pass failed (rc $_rc) -- continuing with the full run" >&2
    _CAP_LEFT=$((GRAPHIFY_MAX_CHUNKS_PER_RUN - _PRE_DONE))
    if [ "$_CAP_LEFT" -le 0 ]; then
      printf 'cap %s\n' "$_PRE_DONE" > "$_STOP_FILE"; _SKIP_MAIN=1
    fi
    _rc=0
  }
  _rc=0
  _prepass_recent
  if [ "$_SKIP_MAIN" -eq 0 ]; then
    _run_extract "$GRAPHIFY_MAP" "$SCRATCH" --update --backend "$GRAPHIFY_BACKEND" ${_TOKEN_BUDGET_ARGS[@]+"${_TOKEN_BUDGET_ARGS[@]}"} --max-concurrency "$GRAPHIFY_MAX_CONCURRENCY" --api-timeout "$GRAPHIFY_API_TIMEOUT" || _rc=$?
  fi
  _AUTH_CAUSE=""
  _cred_sum() { { cksum < "$GRAPHIFY_CLAUDE_CONFIG_DIR/.credentials.json"; } 2>/dev/null || true; }
  if [ "$_SKIP_MAIN" -eq 0 ] && [ "$_rc" -ne 0 ] && [ "$GRAPHIFY_BACKEND" = "claude-cli" ] \
     && [ ! -s "$_FAILED_FILE" ] && [ ! -s "$_STOP_FILE" ] \
     && [ "$_rc" -ne 124 ] && [ "$_rc" -ne 137 ]; then
    _probe_claude_auth
    case "$_AUTH_CAUSE" in
      *[Aa]uthenticat*|*OAuth*|*[Ll]ogin*|*expired*)
        _done=0
        [ ! -s "$_DONE_FILE" ] || _done="$(cat "$_DONE_FILE")"
        _PRE_DONE=$((_PRE_DONE + _done))
        _CAP_LEFT=$((GRAPHIFY_MAX_CHUNKS_PER_RUN - _PRE_DONE))
        if [ "$GRAPHIFY_MAX_CHUNKS_PER_RUN" -gt 0 ] && [ "$_CAP_LEFT" -le 0 ]; then
          printf 'cap %s\n' "$_PRE_DONE" > "$_STOP_FILE"
        else
          echo "refresh-graph-map: the Claude login copy was not accepted ($_AUTH_CAUSE) -- reseeding $GRAPHIFY_CLAUDE_CONFIG_DIR once and retrying" >&2
          _cred_before="$(_cred_sum)"
          if bash "$HERE/seed-claude-config.sh" && [ "$(_cred_sum)" != "$_cred_before" ]; then
            _rc=0
            _run_extract "$GRAPHIFY_MAP" "$SCRATCH" --update --backend "$GRAPHIFY_BACKEND" ${_TOKEN_BUDGET_ARGS[@]+"${_TOKEN_BUDGET_ARGS[@]}"} --max-concurrency "$GRAPHIFY_MAX_CONCURRENCY" --api-timeout "$GRAPHIFY_API_TIMEOUT" || _rc=$?
            [ "$_rc" -eq 0 ] || _probe_claude_auth
          else
            echo "refresh-graph-map: the reseed failed or left the login copy unchanged -- not retrying" >&2
          fi
        fi ;;
    esac
  fi
  if [ -s "$_FAILED_FILE" ]; then
    echo "refresh-graph-map: hollow chunks failed after bounded retries -- finished chunks cached, graphify-out left unpromoted (exit 5)" >&2
    _keep_finished_chunks "$(cat "$_FAILED_FILE")"
    exit 5
  fi
  _stop=""
  [ ! -s "$_STOP_FILE" ] || _stop="$(cat "$_STOP_FILE")"
  case "$_stop" in
    cap*)
      echo "refresh-graph-map: chunk cap ${_stop#cap } reached -- graphify-out left unpromoted, resumable (exit 4)" >&2
      _keep_finished_chunks
      if [ "$_KEEP_FAILED" -eq 1 ] || [ -s "$_CKPT_FILE" ] || [ "$_PRE_CKPT_FAILED" -eq 1 ]; then
        echo "refresh-graph-map: the chunk cap stop is NOT resumable (finished chunks were not all kept: cache copy or graphify checkpoint failed) -- failing (exit 2)" >&2
        exit 2
      fi
      exit 4 ;;
    hollow*)
      read -r _ _fin _ret <<< "$_stop"
      echo "refresh-graph-map: a chunk came back hollow $_ret times after $_fin finished chunks -- marked failed, graphify-out left unpromoted (exit 5)" >&2
      _keep_finished_chunks "hollow chunk failed after $_fin finished chunks ($_ret hollow retries)"
      exit 5 ;;
  esac
  if [ "$_rc" -ne 0 ]; then
    if [ "$_rc" -eq 124 ] || [ "$_rc" -eq 137 ]; then
      echo "refresh-graph-map: graphify --update exceeded the ${GRAPHIFY_RUN_DEADLINE_SECONDS}s run deadline -- graphify-out left unpromoted" >&2
      _keep_finished_chunks
    else
      if [ -n "$_AUTH_CAUSE" ]; then
        case "$_AUTH_CAUSE" in
          *[Aa]uthenticat*|*OAuth*|*[Ll]ogin*|*expired*)
            echo "refresh-graph-map: graphify --update failed: the Claude auth probe reports, cause: $_AUTH_CAUSE (re-login with Claude Code, then rerun)" >&2 ;;
          *)
            echo "refresh-graph-map: graphify --update failed: the Claude auth probe reports, cause: $_AUTH_CAUSE" >&2 ;;
        esac
      elif [ -s "$_TRUST_FILE" ]; then
        echo "refresh-graph-map: graphify --update failed: workspace not trusted, cause: $(cat "$_TRUST_FILE")" >&2
      elif [ -s "$_LAST_FILE" ]; then
        echo "refresh-graph-map: graphify --update failed (rc $_rc), last line seen: $(cat "$_LAST_FILE")" >&2
      else
        echo "refresh-graph-map: graphify --update failed (rc $_rc), graphify printed nothing" >&2
      fi
      _keep_finished_chunks
    fi
    exit 2
  fi
  _rc=0
  python3 "$HERE/harden-graph.py" --out "$SCRATCH_OUT" --root "$CORPUS_ROOT" >&2 || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    echo "refresh-graph-map: harden-graph failed -- graphify-out left unpromoted" >&2
    _keep_finished_chunks
    exit 2
  fi
  _rc=0
  _run_bounded "$GRAPHIFY_MAP" cluster-only "$SCRATCH" --backend "$GRAPHIFY_BACKEND" --max-concurrency "$GRAPHIFY_MAX_CONCURRENCY" >&2 || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    if [ "$_rc" -eq 124 ] || [ "$_rc" -eq 137 ]; then
      echo "refresh-graph-map: cluster-only exceeded the ${GRAPHIFY_RUN_DEADLINE_SECONDS}s run deadline -- graphify-out left unpromoted" >&2
    else
      echo "refresh-graph-map: cluster-only failed" >&2
    fi
    _keep_finished_chunks
    exit 2
  fi
fi
  mkdir -p "$OUT_DIR"
  SCRATCH_ABS="$(cd "$SCRATCH" && pwd)"
  MANIFEST_ROOT="$SCRATCH_ABS"
  if [ "$PROMOTE_ONLY_SHAPE" = quarantine ]; then
    MANIFEST_ROOT="$(cd "$CORPUS_ROOT" && pwd)"
  fi
  _promote_lock_acquire || exit 2
  if [ -e "$OUT_DIR/.graph.pre-ast.json" ]; then
    _ast_out=""
    if [ "$OUT_OF_CORPUS" -eq 1 ]; then _ast_out="GRAPHIFY_OUT='$OUT_DIR' "
    elif [ "$GRAPHIFY_OUT_NAME" != graphify-out ]; then _ast_out="GRAPHIFY_OUT='$GRAPHIFY_OUT_NAME' "; fi
    echo "refresh-graph-map: REFUSING to merge or promote: $OUT_DIR/.graph.pre-ast.json is left by a code-graph rebuild that did not finish, so graph.json may lack facts -- graph.json untouched. Recover: ${_ast_out}bash '$HERE/ast-update.sh' '$CORPUS_ROOT' (the next AST run restores it), then rerun" >&2
    exit 2
  fi
  if [ -n "${GRAPHIFY_PROMOTE_TEST_HOLD_SECONDS:-}" ]; then
    sleep "$GRAPHIFY_PROMOTE_TEST_HOLD_SECONDS"
  fi
  if [ -n "$PROMOTE_ONLY" ]; then
    _promote_only_post_lock
  fi
  SCRATCH_REPORT="$SCRATCH_OUT/GRAPH_REPORT.md"
  SCRATCH_GRAPH="$SCRATCH_OUT/graph.json"
  for required_artifact in "$SCRATCH_REPORT" "$SCRATCH_GRAPH"; do
    if [ ! -f "$required_artifact" ]; then
      echo "refresh-graph-map: missing required scratch artifact ${required_artifact##*/}" >&2
      exit 2
    fi
  done
  if ! report_line1="$(head -n 1 "$SCRATCH_REPORT" 2>/dev/null)"; then
    echo "refresh-graph-map: failed to read report header" >&2
    exit 2
  fi
  case "$report_line1" in
    '# Graph Report - '*)
      report_date="$(printf '%s\n' "$report_line1" | grep -oE '\([0-9]{4}-[0-9]{2}-[0-9]{2}\)$' || true)"
      if [ -n "$report_date" ]; then
        report_header="# Graph Report - $NAME  $report_date"
      else
        report_header="# Graph Report - $NAME"
      fi
      if tr -d '\0' < "$SCRATCH_REPORT" | awk -v h="$report_header" 'NR==1 { print h; next } { print }' > "$SCRATCH_REPORT.tmp"; then
        if ! mv "$SCRATCH_REPORT.tmp" "$SCRATCH_REPORT"; then
          echo "refresh-graph-map: failed to install sanitized report header" >&2
          rm -f "$SCRATCH_REPORT.tmp"
          exit 2
        fi
      else
        echo "refresh-graph-map: failed to sanitize report header (awk)" >&2
        rm -f "$SCRATCH_REPORT.tmp"
        exit 2
      fi
      ;;
    *)
      echo "refresh-graph-map: failed to sanitize report header (unexpected format)" >&2
      exit 2
      ;;
  esac
  leak_pattern='(/Users/|[A-Za-z]:\\Users\\|[A-Za-z]:/Users/|\\Users\\|[A-Za-z]:\\\\Users\\\\|\\\\Users\\\\|/home/[^/]+/|(^|[/\\])AppData([/\\]|$))'
  for leak_artifact in "$SCRATCH_REPORT" "$SCRATCH_GRAPH"; do
    leak_artifact_name="${leak_artifact##*/}"
    scan_target="$leak_artifact"
    scan_target_note=""
    if [ "$leak_artifact" = "$SCRATCH_GRAPH" ]; then
      scan_target="$SCRATCH/.graph-structural-fields.$$"
      if ! _graph_structural_fields "$SCRATCH_GRAPH" "$scan_target"; then
        echo "refresh-graph-map: REFUSING to promote -- leak SCAN FAILED for $leak_artifact_name (could not extract structural fields for the scoped host-path scan)" >&2
        exit 2
      fi
      scan_target_note=" (structural field; line number refers to the scoped extract, not the raw file -- see the quarantined copy for the full artifact)"
    fi
    leak_line=""
    grep_rc=0
    scan_nonul="$SCRATCH_OUT/.leak-scan-nonul"
    if tr -d '\0' < "$scan_target" > "$scan_nonul" 2>/dev/null; then
      leak_line="$(grep -a -m1 -inE "$leak_pattern" "$scan_nonul")" || grep_rc=$?
    else
      grep_rc=2
    fi
    rm -f "$scan_nonul"
    if [ "$grep_rc" -eq 0 ]; then
      leak_line_number="${leak_line%%:*}"
      leak_context_file="$SCRATCH_OUT/.leak-context-${leak_artifact_name}.txt"
      leak_ctx_start=$(( leak_line_number > 2 ? leak_line_number - 2 : 1 ))
      leak_ctx_end=$(( leak_line_number + 2 ))
      sed -n "${leak_ctx_start},${leak_ctx_end}p" "$scan_target" > "$leak_context_file" 2>/dev/null || true
      echo "refresh-graph-map: REFUSING to promote -- host path detected in $leak_artifact_name at line $leak_line_number${scan_target_note} (context saved to graphify-out/${leak_context_file##*/} in the quarantined copy -- not printed here to avoid leaking the path into logs)" >&2
      exit 2
    elif [ "$grep_rc" -gt 1 ]; then
      echo "refresh-graph-map: REFUSING to promote -- leak SCAN FAILED for $leak_artifact_name (grep rc=$grep_rc)" >&2
      exit 2
    fi
  done
  PROMOTE_STAGE="$OUT_DIR/.promote-stage.$$.$RANDOM"
  rm -rf "$PROMOTE_STAGE"
  mkdir "$PROMOTE_STAGE"
  if [ "$MERGE_INTO_LIVE" -eq 1 ] && [ -f "$OUT_DIR/graph.json" ]; then
    if [ "$SCRATCH_GRAPH" != "$SCRATCH/graphify-out/graph.json" ]; then
      echo "refresh-graph-map: REFUSING to merge -- --merge-into-live needs the extraction at graphify-out/graph.json (got $SCRATCH_GRAPH)" >&2
      exit 2
    fi
    cp "$OUT_DIR/graph.json" "$PROMOTE_STAGE/graph.json"
    if [ -d "$OUT_DIR/cache" ]; then
      mkdir "$PROMOTE_STAGE/cache"
      cp -Rp "$OUT_DIR/cache/." "$PROMOTE_STAGE/cache/"
    fi
    MERGED=1
  else
    cp "$SCRATCH_GRAPH" "$PROMOTE_STAGE/graph.json"
  fi
  if [ -d "$SCRATCH_OUT/cache" ]; then
    if [ -d "$PROMOTE_STAGE/cache" ]; then
      cp -R "$SCRATCH_OUT/cache/." "$PROMOTE_STAGE/cache/"
    else
      cp -R "$SCRATCH_OUT/cache" "$PROMOTE_STAGE/cache"
    fi
  fi
  cp "$SCRATCH_REPORT" "$PROMOTE_STAGE/GRAPH_REPORT.md"
  for semantic_artifact in .graphify_semantic_marker .graphify_analysis.json; do
    if [ -f "$SCRATCH_OUT/$semantic_artifact" ]; then
      cp "$SCRATCH_OUT/$semantic_artifact" "$PROMOTE_STAGE/$semantic_artifact"
    fi
  done
  python3 - "$MANIFEST_ROOT" "$PROMOTE_STAGE/manifest.json" "$GRAPHIFY_OUT_NAME" <<'PYEOF'
import json, os, sys
root, manifest_path = sys.argv[1], sys.argv[2]
out_names = {sys.argv[3], "graphify-out"} if len(sys.argv) > 3 else {"graphify-out"}
scratch_outs = {os.path.join(root, n) for n in out_names}
manifest = {}
for dirpath, dirs, files in os.walk(root):
    # prune the derived out dir graphify wrote into the scratch so it doesn't
    # leak GRAPH_REPORT.md into the manifest keys.
    dirs[:] = [d for d in dirs if os.path.join(dirpath, d) not in scratch_outs]
    for fn in files:
        if not fn.endswith(".md"):
            continue
        full = os.path.join(dirpath, fn)
        rel = os.path.relpath(full, root).replace(os.sep, "/")
        try:
            mtime = int(os.path.getmtime(full))
        except OSError:
            mtime = 0
        manifest[rel] = {"mtime": mtime}
with open(manifest_path, "w") as fh:
    json.dump(manifest, fh, sort_keys=True)
    fh.write("\n")
PYEOF
  if [ "$OUT_OF_CORPUS" -eq 1 ]; then
    printf '%s\n' "$CORPUS_ROOT_RESOLVED" > "$PROMOTE_STAGE/.graphify_root"
  else
    printf '%s\n' "." > "$PROMOTE_STAGE/.graphify_root"
  fi
  _graphify_version=""
  if [ -n "$PROMOTE_ONLY" ]; then
    :
  elif [ -n "$_deadline_bin" ]; then
    _graphify_version="$("$_deadline_bin" -k 2 5 env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$GRAPHIFY_MAP" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | tail -n1)" || _graphify_version=""
  else
    _graphify_version="$(env ${_GRAPHIFY_ENV[@]+"${_GRAPHIFY_ENV[@]}"} "$GRAPHIFY_MAP" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | tail -n1)" || _graphify_version=""
  fi
  printf '%s\n' "$_graphify_version" > "$PROMOTE_STAGE/.graphify_promoted_version"
  _scope_changed=0
  if [ -z "$PROMOTE_ONLY" ]; then
    printf '%s\n' ${CORPUS_IGNORE_ENTRIES[@]+"${CORPUS_IGNORE_ENTRIES[@]}"} > "$PROMOTE_STAGE/.graphify_scope_entries"
    python3 -c 'import hashlib,sys; print(hashlib.sha256("\n".join(sorted(set(sys.argv[1:]))).encode("utf-8")).hexdigest())' \
      ${CORPUS_IGNORE_ENTRIES[@]+"${CORPUS_IGNORE_ENTRIES[@]}"} > "$PROMOTE_STAGE/.graphify_scope_hash"
    if [ ! -f "$OUT_DIR/.graphify_scope_hash" ] || ! cmp -s "$PROMOTE_STAGE/.graphify_scope_hash" "$OUT_DIR/.graphify_scope_hash"; then
      _scope_changed=1
    fi
  fi
  if [ "$MERGED" -eq 1 ]; then
    mkdir "$PROMOTE_STAGE/merge-empty"
    for _merge_state in semantic-manifest.json semantic-runs.jsonl; do
      if [ -f "$OUT_DIR/$_merge_state" ]; then cp "$OUT_DIR/$_merge_state" "$PROMOTE_STAGE/$_merge_state"; fi
    done
    _merge_rc=0
    python3 "$HERE/semantic-merge.py" plan --listing --root "$SCRATCH" --out "$PROMOTE_STAGE/merge-empty" --max-files 1000000 --plan "$PROMOTE_STAGE/plan.json" >/dev/null || _merge_rc=$?
    if [ "$_merge_rc" -eq 0 ]; then
      python3 - "$PROMOTE_STAGE" <<'MERGEPLANEOF' || _merge_rc=$?
import json, os, sys
work = sys.argv[1]
plan_path = os.path.join(work, "plan.json")
plan = json.load(open(plan_path))
manifest = os.path.join(work, "semantic-manifest.json")
known = json.load(open(manifest)).get("files", {}) if os.path.exists(manifest) else {}
plan["deleted"] = sorted(set(known) - set(plan["batch"]))
json.dump(plan, open(plan_path, "w"))
MERGEPLANEOF
    fi
    if [ "$_merge_rc" -eq 0 ]; then
      _merge_staged_graph "$PROMOTE_STAGE" || _merge_rc=$?
    fi
    if [ "$_merge_rc" -ne 0 ]; then
      echo "refresh-graph-map: REFUSING to promote -- merging the extraction into the live graph failed (rc=$_merge_rc, reason above); the existing graph at $OUT_DIR/graph.json was left in place" >&2
      exit 2
    fi
  fi
  _gone_sources="$PROMOTE_STAGE/.graphify_gone_sources"
  : > "$_gone_sources"
  if ! python3 "$HERE/semantic-merge.py" prune --root "$CORPUS_ROOT" --out "$PROMOTE_STAGE" >&2; then
    echo "refresh-graph-map: REFUSING to promote -- could not prune the staged graph of untracked source files (reason above); the existing graph at $OUT_DIR/graph.json was left in place" >&2
    exit 2
  fi
  python3 "$HERE/semantic-merge.py" untracked --root "$CORPUS_ROOT" --graph "$OUT_DIR/graph.json" > "$_gone_sources" 2>/dev/null || : > "$_gone_sources"
  if [ "$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT" -gt 0 ]; then
    _prior_version=""
    if [ -f "$OUT_DIR/.graphify_promoted_version" ]; then
      _prior_version="$(cat "$OUT_DIR/.graphify_promoted_version" 2>/dev/null)" || _prior_version=""
    fi
    _version_note=""
    if [ -n "$_prior_version" ] && [ -n "$_graphify_version" ] && [ "$_prior_version" != "$_graphify_version" ]; then
      _version_note=" -- the graphify version changed ($_prior_version -> $_graphify_version), which does not lift the floor: if this drop is expected, rerun once with a lower GRAPHIFY_PROMOTE_MIN_RETAIN_PCT"
    fi
    _rc=0
    IFS= read -r -d '' _guard_py <<'PYEOF' || true
import json, sys
staged_path, prior_path, pct_s = sys.argv[1], sys.argv[2], sys.argv[3]
pct = int(pct_s)
# Optional 4th arg: the ignore entries (one per line) of a scope change. Prior nodes and links
# under them are out of scope and do not count toward the floor.
entries = []
if len(sys.argv) > 4 and sys.argv[4]:
    with open(sys.argv[4], encoding="utf-8") as fh:
        entries = [l for l in fh.read().split("\n") if l]
# Optional 5th arg: source files the prior graph holds that the corpus no longer tracks (a deleted or
# renamed file), one per line. Their nodes are an explained loss, like an ignored path.
gone = set()
if len(sys.argv) > 5 and sys.argv[5]:
    with open(sys.argv[5], encoding="utf-8") as fh:
        gone = {l for l in fh.read().split("\n") if l}

def links_of(data):
    v = data.get("links")
    if not isinstance(v, list):
        v = data.get("edges")
    return v if isinstance(v, list) else []

# Optional 6th arg: the last good node count. The floor follows the larger of it and the live graph,
# so a live graph that already shrank does not lower the floor. Explained nodes come off both.
last = int(sys.argv[6]) if len(sys.argv) > 6 and sys.argv[6] else 0

def load(path, require_nodes_list):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception:
        return None
    if not isinstance(data, dict):
        return None
    nodes = data.get("nodes")
    if require_nodes_list and not isinstance(nodes, list):
        return None
    if not isinstance(nodes, list):
        nodes = []
    hyperedges = data.get("hyperedges")
    hyperedges = hyperedges if isinstance(hyperedges, list) else []
    return (nodes, links_of(data), hyperedges)

def rel(item):
    p = (item.get("source_file") or "") if isinstance(item, dict) else ""
    while p.startswith("./"):
        p = p[2:]
    return p

def explained(p):
    return p in gone or any(p == e or p.startswith(e + "/") for e in entries)

def ignored(item):
    return explained(rel(item))

def area_counts(nodes):
    areas = {}
    for n in nodes:
        p = rel(n)
        a = p.split("/", 1)[0] if "/" in p else "(root)"
        areas[a] = areas.get(a, 0) + 1
    return areas

staged_data = load(staged_path, False)
if staged_data is None:
    print("STAGED_UNPARSEABLE")
    sys.exit(2)
staged_nodes, staged_links, staged_hyper = len(staged_data[0]), len(staged_data[1]), len(staged_data[2])

try:
    open(prior_path, encoding="utf-8").close()
    has_prior = True
except OSError:
    has_prior = False
def below_last_without_prior():
    if not last or staged_nodes >= max(1, last * pct // 100):
        return
    print("SHRINK 0 0 0 %d %d %d" % (staged_nodes, staged_links, staged_hyper))
    print("LAST %d unreadable" % last)
    sys.exit(2)

if not has_prior:
    below_last_without_prior()
    print("NO_PRIOR 0 0 0 %d %d %d" % (staged_nodes, staged_links, staged_hyper))
    sys.exit(0)

prior_data = load(prior_path, True)
if prior_data is None:
    below_last_without_prior()
    print("PRIOR_UNPARSEABLE 0 0 0 %d %d %d" % (staged_nodes, staged_links, staged_hyper))
    sys.exit(0)
prior_nodes, prior_links, prior_hyper = len(prior_data[0]), len(prior_data[1]), len(prior_data[2])

# A scope change counts only the prior sources still in scope: a node under an ignored path is
# out, and so is a link of one (by its own source_file or by an endpoint).
gone_ids = set()
cmp_nodes, cmp_links = prior_nodes, prior_links
if entries or gone:
    gone_ids = {n.get("id") for n in prior_data[0] if ignored(n)}
    cmp_nodes = prior_nodes - len(gone_ids)
    kept = [l for l in prior_data[1]
            if not ignored(l) and l.get("source") not in gone_ids and l.get("target") not in gone_ids]
    cmp_links = len(kept)

# Missing links/edges keys on either side fall back to an empty list above,
# which floors prior_links at 0 -- link_floor is then 0 too, so a prior with
# no readable edge data never gates (the spec's "no prior signal" case falls
# out for free; it never needs special-casing here).
last_nodes = last - len(gone_ids)
node_base = max(cmp_nodes, last_nodes)
node_floor = max(min(node_base, 1), node_base * pct // 100)
link_floor = cmp_links * pct // 100
shrunk = staged_nodes < node_floor or staged_links < link_floor
print("%s %d %d %d %d %d %d" % ("SHRINK" if shrunk else "OK", prior_nodes, prior_links, prior_hyper, staged_nodes, staged_links, staged_hyper))
if entries:
    print("SCOPE %d %d" % (cmp_nodes, cmp_links))
if last_nodes > cmp_nodes:
    print("LAST %d live" % last)
prior_areas, staged_areas = area_counts(prior_data[0]), area_counts(staged_data[0])
for a in sorted(prior_areas):
    if staged_areas.get(a, 0) < prior_areas[a]:
        print("AREA %s %d %d" % (a, prior_areas[a], staged_areas.get(a, 0)))
# Every source file that lost nodes, the biggest loss first: E = explained (the corpus no longer tracks
# it, or it left the scope), U = unexplained. A refusal names the U files.
prior_files, staged_files = {}, {}
for counts, nodes in ((prior_files, prior_data[0]), (staged_files, staged_data[0])):
    for n in nodes:
        counts[rel(n)] = counts.get(rel(n), 0) + 1
lost = sorted((p for p in prior_files if staged_files.get(p, 0) < prior_files[p]),
              key=lambda p: (staged_files.get(p, 0) - prior_files[p], p))
for p in lost[:200]:
    print("FILE %d %d %s %s" % (prior_files[p], staged_files.get(p, 0), "E" if explained(p) else "U", p or "(no source_file)"))
if len(lost) > 200:
    print("FILE_MORE %d" % (len(lost) - 200))
sys.exit(2 if shrunk else 0)
PYEOF
    _scope_entries_file=""
    if [ "$_scope_changed" -eq 1 ]; then _scope_entries_file="$PROMOTE_STAGE/.graphify_scope_entries"; fi
    if ! _last_nodes="$(python3 "$HERE/graph-size.py" last "$OUT_DIR")"; then
      echo "refresh-graph-map: REFUSING to promote -- the size record in $OUT_DIR cannot be read; to replace it, run: bash $(printf '%q' "$HERE")/check-graph-freshness.sh --out $(printf '%q' "$OUT_DIR") --accept-size  and then rerun; with no readable graph to accept, remove $OUT_DIR/.graphify_size.json" >&2
      exit 2
    fi
    _guard_out="$(python3 -c "$_guard_py" "$PROMOTE_STAGE/graph.json" "$OUT_DIR/graph.json" "$GRAPHIFY_PROMOTE_MIN_RETAIN_PCT" "$_scope_entries_file" "$_gone_sources" "$_last_nodes")" || _rc=$?
    _unexplained="" _unexplained_n=0 _last_note=""
    while IFS= read -r _guard_line; do
      case "$_guard_line" in
        LAST\ *)
          read -r _guard_tag _last_n _last_live <<< "$_guard_line"
          if [ "$_last_live" = "live" ]; then
            _last_note=" -- nodes are compared with the last good size, $_last_n, which is larger than the live graph: if the live graph's smaller size is wanted, run: bash $(printf '%q' "$HERE")/check-graph-freshness.sh --out $(printf '%q' "$OUT_DIR") --accept-size  and then rerun"
          else
            _last_note=" -- there is no readable live graph, so nodes are compared with the last good size, $_last_n: if a smaller graph is wanted, rerun once with a lower GRAPHIFY_PROMOTE_MIN_RETAIN_PCT"
          fi
          ;;
        SCOPE\ *)
          read -r _guard_tag _scope_n _scope_l <<< "$_guard_line"
          echo "refresh-graph-map: ignore rules changed since the last promote -- retain check over in-scope sources only (prior in scope: nodes $_scope_n, links $_scope_l)" >&2
          ;;
        AREA\ *)
          _guard_line="${_guard_line#AREA }"
          _guard_rest="${_guard_line% *}"
          echo "refresh-graph-map: area ${_guard_rest% *}: nodes ${_guard_rest##* } -> ${_guard_line##* }" >&2
          ;;
        FILE\ *)
          read -r _guard_tag _file_prior _file_staged _file_kind _file_path <<< "$_guard_line"
          if [ "$_file_kind" = "E" ]; then
            echo "refresh-graph-map: file $_file_path: nodes $_file_prior -> $_file_staged (explained: the corpus no longer tracks it, or it left the scope)" >&2
          else
            echo "refresh-graph-map: file $_file_path: nodes $_file_prior -> $_file_staged (UNEXPLAINED)" >&2
            _unexplained_n=$((_unexplained_n + 1))
            if [ "$_unexplained_n" -le 10 ]; then _unexplained="$_unexplained $_file_path ($_file_prior -> $_file_staged);"; fi
          fi
          ;;
      esac
    done <<< "$_guard_out"
    case "$_guard_out" in
      STAGED_UNPARSEABLE*)
        echo "refresh-graph-map: REFUSING to promote -- staged graph $PROMOTE_STAGE/graph.json is missing or unparseable JSON; refusing to promote something we cannot verify" >&2
        exit 2
        ;;
      PRIOR_UNPARSEABLE*)
        echo "refresh-graph-map: WARN existing graph $OUT_DIR/graph.json is unreadable or has no node array -- shrink guard skipped for this promote (proceeding)" >&2
        ;;
      SHRINK*)
        read -r _guard_tag _prior_n _prior_l _prior_h _staged_n _staged_l _staged_h <<< "$_guard_out"
        echo "refresh-graph-map: REFUSING to promote -- staged graph is below ${GRAPHIFY_PROMOTE_MIN_RETAIN_PCT}% of the existing graph (nodes $_prior_n -> $_staged_n, links $_prior_l -> $_staged_l; override via GRAPHIFY_PROMOTE_MIN_RETAIN_PCT) -- the existing graph at $OUT_DIR/graph.json was left in place; unexplained loss in ${_unexplained_n} file(s):${_unexplained:- none listed}${_version_note}${_last_note}" >&2
        exit 2
        ;;
      NO_PRIOR*|OK*)
        read -r _guard_tag _prior_n _prior_l _prior_h _staged_n _staged_l _staged_h <<< "$_guard_out"
        echo "refresh-graph-map: promote graph nodes $_prior_n -> $_staged_n, links $_prior_l -> $_staged_l (hyperedges $_prior_h -> $_staged_h, informational only)" >&2
        ;;
      *)
        echo "refresh-graph-map: REFUSING to promote -- shrink guard produced unexpected output (rc=$_rc): $_guard_out" >&2
        exit 2
        ;;
    esac
  fi
  rm -f "$OUT_DIR/manifest.json" "$OUT_DIR/.graphify_root"
  mv "$PROMOTE_STAGE/graph.json" "$OUT_DIR/graph.json"
  if [ "$MERGED" -eq 1 ] && [ -f "$REPORT" ]; then :; else mv "$PROMOTE_STAGE/GRAPH_REPORT.md" "$REPORT"; fi
  if [ "$MERGED" -eq 1 ]; then
    rm -f "$PROMOTE_STAGE/.graphify_analysis.json"
  fi
  if [ -d "$PROMOTE_STAGE/cache" ]; then
    CACHE_BACKUP="$OUT_DIR/.cache.previous.$$.$RANDOM"
    rm -rf "$CACHE_BACKUP"
    if [ -e "$OUT_DIR/cache" ] || [ -L "$OUT_DIR/cache" ]; then
      if ! mv "$OUT_DIR/cache" "$CACHE_BACKUP"; then
        echo "refresh-graph-map: failed to sideline existing cache" >&2
        CACHE_BACKUP=""
        exit 2
      fi
    else
      CACHE_BACKUP=""
    fi
    if ! mv "$PROMOTE_STAGE/cache" "$OUT_DIR/cache"; then
      echo "refresh-graph-map: failed to install staged semantic cache" >&2
      exit 2
    fi
    if [ -n "$CACHE_BACKUP" ]; then
      rm -rf "$CACHE_BACKUP"
      CACHE_BACKUP=""
    fi
  else
    if [ -n "$OUT_DIR" ]; then
      rm -rf "$OUT_DIR/cache"
    fi
  fi
  for semantic_artifact in .graphify_semantic_marker .graphify_analysis.json; do
    if [ -f "$PROMOTE_STAGE/$semantic_artifact" ]; then
      mv "$PROMOTE_STAGE/$semantic_artifact" "$OUT_DIR/$semantic_artifact"
    elif [ "$MERGED" -eq 0 ]; then
      rm -f "$OUT_DIR/$semantic_artifact"
    fi
  done
  if [ "$MERGED" -eq 1 ]; then
    for _merge_state in semantic-manifest.json semantic-runs.jsonl; do
      if [ -f "$PROMOTE_STAGE/$_merge_state" ]; then mv "$PROMOTE_STAGE/$_merge_state" "$OUT_DIR/$_merge_state"; fi
    done
  fi
  mv "$PROMOTE_STAGE/manifest.json" "$OUT_DIR/manifest.json"
  mv "$PROMOTE_STAGE/.graphify_root" "$OUT_DIR/.graphify_root"
  mv "$PROMOTE_STAGE/.graphify_promoted_version" "$OUT_DIR/.graphify_promoted_version"
  if [ -f "$PROMOTE_STAGE/.graphify_scope_hash" ]; then
    mv "$PROMOTE_STAGE/.graphify_scope_hash" "$OUT_DIR/.graphify_scope_hash"
  fi
  python3 "$HERE/graph-size.py" record "$OUT_DIR" >&2 \
    || echo "refresh-graph-map: WARN could not record the graph size in $OUT_DIR; the promoted graph stands" >&2
  rm -rf "$PROMOTE_STAGE"
  PROMOTE_STAGE=""
  if [ "$DO_EXTRACT" -eq 1 ]; then rm -rf "$SCRATCH"; fi
  _prune_graphify_backups "$OUT_DIR"
  if [ -n "${GRAPHIFY_PUBLISH_TEST_HOLD_SECONDS:-}" ]; then
    sleep "$GRAPHIFY_PUBLISH_TEST_HOLD_SECONDS"
  fi
fi

if [ -n "$PROMOTE_ONLY" ]; then
  echo "refresh-graph-map: promoted; safe to remove $PROMOTE_ONLY_DIR" >&2
  if [ "$PUBLISH" -eq 0 ]; then
    echo "refresh-graph-map: MOC not published (pass --publish next time; to publish this already-promoted graph now, run with --no-update -- a second --promote-only is refused as stale without --force)" >&2
    exit 0
  fi
fi

if [ "$DO_UPDATE" -eq 0 ]; then
  mkdir -p "$OUT_DIR"
  trap '_promote_lock_release' EXIT
  _promote_lock_acquire || exit 2
fi

[ -f "$REPORT" ] || { echo "refresh-graph-map: no GRAPH_REPORT.md at $REPORT (run without --no-update, or generate one first)" >&2; exit 1; }

OUT_NOTE="$MAPS_DIR/$SLUG.md"
case "$REPORT" in
  /*|[A-Za-z]:[/\\]*) REPORT_ABS="$REPORT" ;;
  *) REPORT_ABS="$PWD/$REPORT" ;;
esac
SOURCE_GRAPH="$GRAPHIFY_OUT_NAME/graph.json"
if [ -n "$MAPS_ID" ]; then
  ( cd "$MAPS_DIR" && _verify_fs_id "maps-dir" "." "$MAPS_ID" \
      && node "$REPO_ROOT/scripts/graphify/publish-graph-map.mjs" \
           --report "$REPORT_ABS" --out "./$SLUG.md" --title "$TITLE" --slug "$SLUG" \
           ${CORPUS_TAG:+--corpus "$CORPUS_TAG"} --source-graph "$SOURCE_GRAPH" ) \
    || { echo "refresh-graph-map: publish failed or refused (see output above)" >&2; exit 1; }
elif [ -n "$MAPS_PARENT_ID" ]; then
  MAPS_LEAF="${MAPS_DIR##*/}"
  VAULT_DIR="${MAPS_DIR%/*}"
  if [ "$VAULT_DIR" = "$MAPS_DIR" ] || [ -z "$MAPS_LEAF" ]; then
    echo "refresh-graph-map: TOCTOU guard: --maps-dir '$MAPS_DIR' has no parent/leaf to split for the first-publish identity check -- refusing" >&2
    exit 1
  fi
  ( cd "$VAULT_DIR" && _verify_fs_id "maps-dir parent" "." "$MAPS_PARENT_ID" \
      && mkdir "$MAPS_LEAF" \
      && cd "$MAPS_LEAF" \
      && [ -z "$(ls -A . 2>/dev/null)" ] \
      && node "$REPO_ROOT/scripts/graphify/publish-graph-map.mjs" \
           --report "$REPORT_ABS" --out "./$SLUG.md" --title "$TITLE" --slug "$SLUG" \
           ${CORPUS_TAG:+--corpus "$CORPUS_TAG"} --source-graph "$SOURCE_GRAPH" ) \
    || { echo "refresh-graph-map: publish failed or refused -- maps-dir did not exist at preflight and could not be safely created (see output above)" >&2; exit 1; }
else
  node "$REPO_ROOT/scripts/graphify/publish-graph-map.mjs" \
    --report "$REPORT" --out "$OUT_NOTE" --title "$TITLE" --slug "$SLUG" \
    ${CORPUS_TAG:+--corpus "$CORPUS_TAG"} --source-graph "$GRAPHIFY_OUT_NAME/graph.json"
fi

_promote_lock_release
echo "refresh-graph-map: published $OUT_NOTE" >&2
if [[ $_nc_fallback == 1 && $_nc_ok == 1 ]]; then
  bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" clear "graph-subscription-$NAME" || true
fi
