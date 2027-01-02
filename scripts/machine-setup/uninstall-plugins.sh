#!/usr/bin/env bash
# uninstall-plugins.sh — remove installed Claude plugins and unused marketplaces named by settings-template.json or a ledger.
# Exit: 0 clean; 1 failed call or blocked removal; 2 bad usage.
set -euo pipefail

usage() {
  cat <<'EOF'
uninstall-plugins — remove installed Claude plugins named by
docs/setup/settings-template.json (or --ledger-owned).

WARNING: Uninstalls Claude plugins and removes registered marketplaces that no
installed plugin still needs. Use --dry-run to preview commands first (note:
--dry-run still writes --scope-map if passed; use an ephemeral path, never a
persisted retry cache).

Usage:
  bash uninstall-plugins.sh [--dry-run] [--scope SCOPE] [--template PATH]
       [--plugins-only | --marketplaces-only] [--scope-map PATH]
       [--ledger-owned FILE] [--report-kept] [--no-kept-notes]

Options:
  --dry-run            Print commands instead of running them.
  --scope SCOPE        Fallback scope: user (default), project, or local.
                       Installed plugins supply their own scope normally.
  --template PATH      Override default template path
                       (default: docs/setup/settings-template.json).
  --plugins-only       Run only the plugin phase (including repair cleanup).
  --marketplaces-only  Run only the marketplace phase.
  --scope-map PATH     Internal scope handoff file (<marketplace>\t<scope>
                       [\t<project path>] and plugin rows for previews).
  --ledger-owned FILE  Use provenance ledger rows instead of the template:
                       TAB-separated `plugin\t<id>\t<cli_scope>[\t<path>]` or
                       `marketplace\t<name>\t<cli_scope>` or
                       `marketplace-before\t<name>` (there before himmel: its
                       plugins are named, it stays); blank and #-lines
                       ignored; empty file means himmel owns nothing; unknown
                       row kind or unreadable file exits 2 (missing scope on a
                       known row kind is accepted). Removes each item only at
                       its recorded cli_scope.
  --report-kept        Write kept plugins as JSON on fd 3.
  --no-kept-notes      Do not list the plugins that stay.
  -h, --help           Show this help and exit 0.

Behaviour:
  Queries `claude plugin list --json` for each plugin's own scope (limiting
  project/local rows to cwd), falling back to the template's enabledPlugins
  true + onDemandPlugins keys at --scope when enumeration is unavailable.
  Repairs missing marketplaces transiently so a partial teardown can retry.

Exit codes: 0 = clean; 1 = failed call, missing prerequisite, or blocked removal; 2 = bad usage.
EOF
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

DRY_RUN=0
PLUGINS_ONLY=0
MARKETPLACES_ONLY=0
REPORT_KEPT=0
KEPT_NOTES=1
SCOPE="user"
SCOPE_MAP=""
TEMPLATE="$REPO_ROOT/docs/setup/settings-template.json"
LEDGER_OWNED=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --plugins-only)  PLUGINS_ONLY=1; shift ;;
    --marketplaces-only) MARKETPLACES_ONLY=1; shift ;;
    --report-kept) REPORT_KEPT=1; shift ;;
    --no-kept-notes) KEPT_NOTES=0; shift ;;
    --dry-run)       DRY_RUN=1; shift ;;
    --scope)         [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; exit 2; }; SCOPE="$2"; shift 2 ;;
    --template)      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; exit 2; }; TEMPLATE="$2"; shift 2 ;;
    --scope-map)     [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; exit 2; }; SCOPE_MAP="$2"; shift 2 ;;
    --ledger-owned)  [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; exit 2; }; LEDGER_OWNED="$2"; shift 2 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
  esac
done

if [[ $PLUGINS_ONLY -eq 1 && $MARKETPLACES_ONLY -eq 1 ]]; then
  echo "ERROR: --plugins-only and --marketplaces-only are mutually exclusive" >&2
  exit 2
fi

case "$SCOPE" in
  user|project|local) ;;
  *) echo "ERROR: invalid --scope: $SCOPE (expected user|project|local)" >&2; exit 2 ;;
esac

[[ -f "$TEMPLATE" ]] || { echo "ERROR: template missing: $TEMPLATE" >&2; exit 1; }
command -v jq      >/dev/null || { echo "ERROR: jq required" >&2; exit 1; }
command -v claude  >/dev/null || { echo "ERROR: claude CLI required on PATH" >&2; exit 1; }

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: $*"
  else
    "$@" 3>&-
  fi
}

is_search_index() {
  local f d
  [[ -z "${INDEX_PATH:-}" || ! "$1" -ef "$INDEX_PATH" ]] || return 0
  [[ -z "${QMD_INDEX_PATH:-}" || ! "$1" -ef "$QMD_INDEX_PATH" ]] || return 0
  for f in "${HOME:-}/.cache/qmd"/*.sqlite ${XDG_CACHE_HOME:+"$XDG_CACHE_HOME/qmd"/*.sqlite}; do
    [[ ! "$1" -ef "$f" ]] || return 0
  done
  d=$(pwd -P) || return 0
  while :; do
    [[ ! "$1" -ef "${d%/}/.qmd/index.sqlite" ]] || return 0
    [[ "$d" != / ]] || return 1
    d=$(dirname -- "$d")
  done
}

persist_scope_map() {
  if [[ -n "$SCOPE_MAP" && -n "$REMOVED_SCOPES" ]]; then
    _scope_records="$REMOVED_SCOPES"
    if is_search_index "$SCOPE_MAP"; then
      echo "WARN: kept $SCOPE_MAP, it is your search index; these rows were not written:" >&2
      printf '%s\n' "$_scope_records" >&2
      return 0
    fi
    if [[ -f "$SCOPE_MAP" ]]; then
      _prior_scopes=""
      if [[ -r "$SCOPE_MAP" ]] && _prior_scopes="$(cat -- "$SCOPE_MAP" 2>/dev/null)"; then
        if [[ -n "$_prior_scopes" ]]; then
          _scope_records="${_prior_scopes}"$'\n'"${REMOVED_SCOPES}"
        fi
      else
        if [[ $SCOPE_MAP_PERSIST_FAILED -eq 0 ]]; then
          SCOPE_MAP_PERSIST_FAILED=1
          FAILURES=$((FAILURES + 1))
        fi
        echo "WARN: could not read prior scopes from $SCOPE_MAP — prior scopes are lost from the handoff; recording this run's scopes only" >&2
      fi
    fi
    _scope_tmp=""
    if ! _scope_tmp="$(mktemp "${SCOPE_MAP}.XXXXXX")"; then
      echo "WARN: could not create temporary scope map for $SCOPE_MAP" >&2
      [[ -z "$_scope_tmp" ]] || rm -f -- "$_scope_tmp" || true
    else
      if printf '%s' "$_scope_records" | awk '!seen[$0]++' > "$_scope_tmp" &&
          mv -f -- "$_scope_tmp" "$SCOPE_MAP"; then
        return 0
      fi
      echo "WARN: could not replace scope map $SCOPE_MAP" >&2
      rm -f -- "$_scope_tmp" || true
    fi
    if [[ $SCOPE_MAP_PERSIST_FAILED -eq 0 ]]; then
      SCOPE_MAP_PERSIST_FAILED=1
      FAILURES=$((FAILURES + 1))
    fi
    echo "WARN: writing these rows to $SCOPE_MAP by hand restores the handoff:" >&2
    printf '%s' "$_scope_records" >&2
  fi
}

LEDGER_MKT_SCOPES=""
OWNED_PROJECTS=""
NOTED_MARKETPLACES=""
if [[ -n "$LEDGER_OWNED" ]]; then
  [[ -r "$LEDGER_OWNED" ]] || { echo "ERROR: cannot read --ledger-owned file: $LEDGER_OWNED" >&2; exit 2; }
  _LEDGER_PLUGIN_IDS=""
  _LEDGER_PLUGIN_PAIRS=""
  _LEDGER_MARKETPLACES=""
  _ledger_line_no=0
  while IFS=$'\t' read -r _lk _lname _lscope _lproject || [[ -n "$_lk" ]]; do
    _ledger_line_no=$((_ledger_line_no + 1))
    [[ -n "$_lk" ]] || continue
    case "$_lk" in
      \#*) continue ;;
      plugin)
        _LEDGER_PLUGIN_IDS="${_LEDGER_PLUGIN_IDS}${_lname}"$'\n'
        [[ -z "$_lscope" ]] || _LEDGER_PLUGIN_PAIRS="${_LEDGER_PLUGIN_PAIRS}${_lname}"$'\t'"${_lscope}"$'\n'
        if [[ -n "$_lproject" ]]; then
          OWNED_PROJECTS="${OWNED_PROJECTS}${_lname}"$'\t'"${_lscope}"$'\t'"${_lproject}"$'\n'
          if _lresolved="$(cd -- "$_lproject" 2>/dev/null && pwd -P)"; then
            OWNED_PROJECTS="${OWNED_PROJECTS}${_lname}"$'\t'"${_lscope}"$'\t'"${_lresolved}"$'\n'
          fi
        fi
        ;;
      marketplace)
        case $'\n'"$_LEDGER_MARKETPLACES" in
          *$'\n'"$_lname"$'\n'*) ;;
          *) _LEDGER_MARKETPLACES="${_LEDGER_MARKETPLACES}${_lname}"$'\n' ;;
        esac
        LEDGER_MKT_SCOPES="${LEDGER_MKT_SCOPES}${_lname}"$'\t'"${_lscope}"$'\n'
        ;;
      marketplace-before)
        NOTED_MARKETPLACES="${NOTED_MARKETPLACES}${_lname}"$'\n'
        ;;
      *)
        echo "ERROR: --ledger-owned $LEDGER_OWNED:$_ledger_line_no: unknown row kind \"$_lk\" (want plugin, marketplace or marketplace-before)" >&2
        exit 2
        ;;
    esac
  done < "$LEDGER_OWNED"
  OWNED_MARKETPLACES="$(printf '%s' "$_LEDGER_MARKETPLACES" | sort -u)"
  TEMPLATE_SPECS="$(printf '%s' "$_LEDGER_PLUGIN_IDS" | sort -u)"
  OWNED_SPECS="$(printf '%s' "$_LEDGER_PLUGIN_PAIRS" | sort -u)"
  EXCLUSIVE_MARKETPLACES=""
else
  OWNED_MARKETPLACES="$(jq -r '.extraKnownMarketplaces | keys[]' "$TEMPLATE")"
  TEMPLATE_SPECS="$(jq -r '
    ((.enabledPlugins | to_entries[] | select(.value == true) | .key)),
    ((.onDemandPlugins // {}) | keys[])
  ' "$TEMPLATE" | sort -u)"
  OWNED_SPECS="$(jq -r '
    (.enabledPlugins | keys[]), ((.onDemandPlugins // {}) | keys[])
  ' "$TEMPLATE" | sort -u)"
  EXCLUSIVE_MARKETPLACES="$(jq -r --arg root "$REPO_ROOT" '
    .extraKnownMarketplaces | to_entries[]
    | select(.value.source.source == "directory")
    | (.value.source.path | split("<himmel-path>") | join($root)) as $path
    | select($path == $root or ($path | startswith($root + "/")))
    | select(($path | split("/") | index("..")) == null)
    | .key' "$TEMPLATE")"
fi

ownership_jq() {
  local filter="$1"
  shift
  if [[ -n "$LEDGER_OWNED" ]]; then
    jq --arg owned "$OWNED_MARKETPLACES" --arg specs "$OWNED_SPECS" \
      --arg projects "$OWNED_PROJECTS" "$@" '
      def owned_row:
        (.id + "\t" + (.scope // "")) as $pair
        | (.projectPath // "") as $here
        | ([$projects | split("\n")[] | select(startswith($pair + "\t")) | .[($pair | length) + 1:]]) as $recorded
        | (($specs | split("\n") | index($pair)) != null)
          and (($recorded | length) == 0 or ($recorded | index($here)) != null);
      '"$filter"
  else
    jq --arg owned "$OWNED_MARKETPLACES" --arg specs "$OWNED_SPECS" \
      --arg exclusive "$EXCLUSIVE_MARKETPLACES" "$@" '
      def owned_row:
        .id as $id | (.id | split("@") | last) as $m
        | (($owned | split("\n") | index($m)) != null
          and (($specs | split("\n") | index($id)) != null
            or ($exclusive | split("\n") | index($m)) != null));
      '"$filter"
  fi
}
marketplace_source() {
  local name="$1" source_type source
  source_type="$(jq -r --arg m "$name" '.extraKnownMarketplaces[$m].source.source' "$TEMPLATE")"
  case "$source_type" in
    github) jq -r --arg m "$name" '.extraKnownMarketplaces[$m].source.repo' "$TEMPLATE" ;;
    directory)
      source="$(jq -r --arg m "$name" '.extraKnownMarketplaces[$m].source.path' "$TEMPLATE")"
      printf '%s\n' "${source//<himmel-path>/$REPO_ROOT}"
      ;;
    *)
      echo "WARN: cannot repair marketplace $name (unsupported source type \"$source_type\")" >&2
      return 1
      ;;
  esac
}

FAILURES=0
BLOCKED=0
MKT_JSON=""
RETRIED_MARKETPLACES=""
TRANSIENT_MARKETPLACES=""
REMOVED_SCOPES=""
SCOPE_MAP_PERSIST_FAILED=0

# shellcheck disable=SC2317,SC2329  # invoked by the EXIT trap
cleanup_transient() {
  local rc=$? name scope
  trap - EXIT
  while IFS=$'\t' read -r name scope; do
    [[ -n "$name" ]] || continue
    if run claude plugin marketplace remove "$name" --scope "$scope"; then
      echo "  repair: removed transient marketplace $name"
    else
      echo "WARN: could not remove transient marketplace $name" >&2
      if [[ $rc -eq 0 ]]; then rc=1; fi
    fi
  done <<EOF_TRANSIENT
$TRANSIENT_MARKETPLACES
EOF_TRANSIENT
  exit "$rc"
}
trap cleanup_transient EXIT

CURRENT_PROJECT="$(pwd -P)"
select_targets() {
  local ROWS ID PLUGIN_SCOPE PROJECT_PATH RESOLVED_PROJECT ROW_INDEX
  # shellcheck disable=SC2016  # ownership_jq takes a jq filter, not shell expansion.
  if ! ROWS="$(printf '%s\n' "$1" | ownership_jq '
    to_entries[] | .key as $i | .value
    | select(owned_row)
    | [.id, .scope, $i, (.projectPath // "")] | @tsv' -r)"; then
    return 1
  fi
  while IFS=$'\t' read -r ID PLUGIN_SCOPE ROW_INDEX PROJECT_PATH; do
    [[ -n "$ID" ]] || continue
    if [[ "$PLUGIN_SCOPE" == "project" || "$PLUGIN_SCOPE" == "local" ]]; then
      [[ -n "$PROJECT_PATH" ]] || continue
      PROJECT_PATH="$(printf '%b' "$PROJECT_PATH")"
      RESOLVED_PROJECT="$(cd -- "$PROJECT_PATH" 2>/dev/null && pwd -P)" || continue
      [[ "$RESOLVED_PROJECT" == "$CURRENT_PROJECT" ]] || continue
    fi
    if [[ ${2:-pairs} == indices ]]; then
      printf '%s\n' "$ROW_INDEX"
    else
      printf '%s\t%s\n' "$ID" "$PLUGIN_SCOPE"
    fi
  done <<EOF_ROWS
$ROWS
EOF_ROWS
}

if [[ $MARKETPLACES_ONLY -eq 0 ]]; then
  echo "──── Uninstalling installed plugins (fallback: $SCOPE scope) ────"
  INSTALLED_JSON="$(claude plugin list --json 2>/dev/null 3>&-)" || INSTALLED_JSON=""
  TARGETS=""
  if ! printf '%s\n' "$INSTALLED_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
    if [[ $REPORT_KEPT -eq 1 ]]; then
      echo "ERROR: cannot tell which plugins would be left installed — removing the recorded ones only, then halting before anything is unwired; re-run when \`claude plugin list --json\` works, or pass --skip-plugins to keep every plugin" >&2
      FAILURES=$((FAILURES + 1))
    fi
    echo "WARN: \`claude plugin list --json\` unavailable — falling back to the template set at scope $SCOPE" >&2
    if [[ -n "$LEDGER_OWNED" ]]; then
      while IFS=$'\t' read -r ID PLUGIN_SCOPE; do
        [[ -n "$ID" ]] || continue
        _pair="$ID"$'\t'"$PLUGIN_SCOPE"$'\t'
        [[ $'\n'"$OWNED_PROJECTS" != *$'\n'"$_pair"* || $'\n'"$OWNED_PROJECTS" == *$'\n'"$_pair$CURRENT_PROJECT"$'\n'* ]] || continue
        TARGETS="${TARGETS}${ID}"$'\t'"${PLUGIN_SCOPE}"$'\n'
      done <<EOF_OWNED
$OWNED_SPECS
EOF_OWNED
    else
      while IFS= read -r SPEC; do
        [[ -n "$SPEC" ]] || continue
        TARGETS="${TARGETS}${SPEC}"$'\t'"${SCOPE}"$'\n'
      done <<EOF_SPECS
$TEMPLATE_SPECS
EOF_SPECS
    fi
  else
    if ! TARGETS="$(select_targets "$INSTALLED_JSON")"; then
      echo "ERROR: could not determine which installed plugins are ours — halting before anything is removed or unwired" >&2
      exit 1
    fi
    TARGETS="$(printf '%s\n' "$TARGETS" | sort -u)"
    TARGET_COUNT=0
    while IFS=$'\t' read -r ID PLUGIN_SCOPE; do
      [[ -n "$ID" ]] || continue
      TARGET_COUNT=$((TARGET_COUNT + 1))
    done <<EOF_TARGETS
$TARGETS
EOF_TARGETS
    NOT_INSTALLED=0
    while IFS= read -r SPEC; do
      [[ -n "$SPEC" ]] || continue
      if ! printf '%s\n' "$INSTALLED_JSON" | jq -e --arg id "$SPEC" 'any(.[]; .id == $id)' >/dev/null; then
        echo "  note: $SPEC — not installed, nothing to remove"
        NOT_INSTALLED=$((NOT_INSTALLED + 1))
      fi
    done <<EOF_SPECS
$TEMPLATE_SPECS
EOF_SPECS
    echo "──── $TARGET_COUNT installed plugin(s) targeted; $NOT_INSTALLED template entry(ies) not installed (noted, not failures) ────"
    # shellcheck disable=SC2016  # ownership_jq takes a jq filter, not shell expansion.
    FOREIGN_ROWS="$(printf '%s\n' "$INSTALLED_JSON" | ownership_jq '
      [.[] | (.id | split("@") | last) as $m
      | select(($owned + "\n" + $noted | split("\n") | index($m)) != null)
      | select(owned_row | not)
      | {id, scope, projectPath, marketplace: $m}]' -c --arg noted "$NOTED_MARKETPLACES")"
    if [[ $REPORT_KEPT -eq 1 ]]; then
      printf '%s\n' "$FOREIGN_ROWS" >&3
    fi
    while IFS=$'\t' read -r ID M PLUGIN_SCOPE PROJECT_PATH; do
      [[ -n "$ID" && $KEPT_NOTES -eq 1 ]] || continue
      if [[ -n "$LEDGER_OWNED" ]]; then
        echo "  note: $ID — installed from $M but no ledger row claims it; left installed"
        case "$PLUGIN_SCOPE" in
          user) printf '    remove by hand: claude plugin uninstall %q --scope user\n' "$ID" ;;
          project|local)
            if [[ -n "$PROJECT_PATH" ]]; then
              printf '    remove by hand: (cd -- %q && claude plugin uninstall %q --scope %q)\n' \
                "$(printf '%b' "$PROJECT_PATH")" "$ID" "$PLUGIN_SCOPE"
            else
              printf '    in its project: claude plugin uninstall %q --scope %q\n' "$ID" "$PLUGIN_SCOPE"
            fi ;;
        esac
      else
        echo "  note: $ID — installed from $M but not named by himmel's template; left installed"
      fi
    done <<EOF_FOREIGN
$(jq -r '.[] | [.id, .marketplace, .scope, .projectPath] | @tsv' <<< "$FOREIGN_ROWS")
EOF_FOREIGN

    MKT_JSON="$(claude plugin marketplace list --json 2>/dev/null 3>&-)" || MKT_JSON=""
    if ! printf '%s\n' "$MKT_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
      echo "WARN: \`claude plugin marketplace list --json\` unavailable — skipping marketplace repair" >&2
    else
      while IFS= read -r M; do
        [[ -n "$M" ]] || continue
        if printf '%s\n' "$MKT_JSON" | jq -e --arg m "$M" 'any(.[]; .name == $m)' >/dev/null; then
          continue
        fi
        REPAIR_SCOPES=""
        while IFS=$'\t' read -r ID PLUGIN_SCOPE; do
          if [[ "${ID##*@}" == "$M" ]]; then
            case $'\n'"$REPAIR_SCOPES" in
              *$'\n'"$PLUGIN_SCOPE"$'\n'*) ;;
              *) REPAIR_SCOPES="${REPAIR_SCOPES}${PLUGIN_SCOPE}"$'\n' ;;
            esac
          fi
        done <<EOF_TARGETS
$TARGETS
EOF_TARGETS
        [[ -n "$REPAIR_SCOPES" ]] || continue
        SOURCE="$(marketplace_source "$M")" || continue
        echo "  repair: re-adding marketplace $M (installed plugins still reference it)"
        while IFS= read -r REPAIR_SCOPE; do
          [[ -n "$REPAIR_SCOPE" ]] || continue
          if run claude plugin marketplace add "$SOURCE" --scope "$REPAIR_SCOPE"; then
            TRANSIENT_MARKETPLACES="${TRANSIENT_MARKETPLACES}${M}"$'\t'"${REPAIR_SCOPE}"$'\n'
          else
            echo "WARN: could not repair marketplace $M" >&2
            FAILURES=$((FAILURES + 1))
          fi
        done <<EOF_REPAIR_SCOPES
$REPAIR_SCOPES
EOF_REPAIR_SCOPES
      done <<EOF_MARKETPLACES
$OWNED_MARKETPLACES
EOF_MARKETPLACES
    fi
  fi

  while IFS=$'\t' read -r ID PLUGIN_SCOPE; do
    [[ -n "$ID" ]] || continue
    echo "  uninstall: $ID"
    _rc=0
    run claude plugin uninstall "$ID" --scope "$PLUGIN_SCOPE" || _rc=$?
    if [[ $_rc -ne 0 ]] && printf '%s\n' "$MKT_JSON" | jq -e --arg m "${ID##*@}" 'type == "array" and any(.[]; .name == $m)' >/dev/null 2>&1; then
      REPAIR_PAIR="${ID##*@}"$'\t'"$PLUGIN_SCOPE"
      case $'\n'"$RETRIED_MARKETPLACES" in
        *$'\n'"$REPAIR_PAIR"$'\n'*) ;;
        *)
          RETRIED_MARKETPLACES="${RETRIED_MARKETPLACES}${REPAIR_PAIR}"$'\n'
          if SOURCE="$(marketplace_source "${ID##*@}")" &&
              run claude plugin marketplace add "$SOURCE" --scope "$PLUGIN_SCOPE"; then
            _rc=0
            run claude plugin uninstall "$ID" --scope "$PLUGIN_SCOPE" || _rc=$?
          fi
          ;;
      esac
    fi
    if [[ $_rc -ne 0 ]]; then
      echo "    WARN: uninstall failed (rc=$_rc) — not installed at scope $PLUGIN_SCOPE, or a transient failure" >&2
      FAILURES=$((FAILURES + 1))
    else
      SCOPE_ROW="$PLUGIN_SCOPE"
      if [[ "$PLUGIN_SCOPE" == "project" || "$PLUGIN_SCOPE" == "local" ]]; then
        SCOPE_ROW="${SCOPE_ROW}"$'\t'"$CURRENT_PROJECT"
      fi
      REMOVED_SCOPES="${REMOVED_SCOPES}${ID##*@}"$'\t'"${SCOPE_ROW}"$'\n'
      REMOVED_SCOPES="${REMOVED_SCOPES}${ID}"$'\t'"${SCOPE_ROW}"$'\n'
      persist_scope_map
    fi
  done <<EOF_TARGETS
$TARGETS
EOF_TARGETS
fi

if [[ $PLUGINS_ONLY -eq 0 ]]; then
  echo "──── Removing marketplaces (fallback: $SCOPE scope) ────"
  REMAINING_JSON="$(claude plugin list --json 2>/dev/null 3>&-)" || REMAINING_JSON=""
  VERIFIED=1
  if ! printf '%s\n' "$REMAINING_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
    echo "WARN: remaining-plugin enumeration failed — dependent plugins cannot be ruled out; removing marketplaces could strand them" >&2
    VERIFIED=0
  fi
  if [[ -n "$SCOPE_MAP" ]]; then
    _map_scopes=""
    if [[ -f "$SCOPE_MAP" && -r "$SCOPE_MAP" ]] && _map_scopes="$(cat "$SCOPE_MAP" 2>/dev/null)"; then
      if [[ -n "$_map_scopes" ]]; then
        if [[ $SCOPE_MAP_PERSIST_FAILED -eq 1 ]]; then
          _scope_records="${_map_scopes}"$'\n'"${REMOVED_SCOPES}"
          _merged_scopes=""
          if _merged_scopes="$(printf '%s' "$_scope_records" | awk '!seen[$0]++')"; then
            REMOVED_SCOPES="$_merged_scopes"
          else
            REMOVED_SCOPES="$_scope_records"
          fi
        else
          REMOVED_SCOPES="$_map_scopes"
        fi
      fi
    else
      echo "WARN: could not read scope map $SCOPE_MAP — using this run's scopes and fallback scope $SCOPE" >&2
    fi
  fi
  PREVIEW_TARGETS=""
  if [[ $DRY_RUN -eq 1 && $VERIFIED -eq 1 && ( $MARKETPLACES_ONLY -eq 0 || -n "$REMOVED_SCOPES" ) ]]; then
    if ! PREVIEW_TARGETS="$(select_targets "$REMAINING_JSON" indices)"; then
      echo "ERROR: could not compute the dry-run plugin subtraction — halting rather than previewing a marketplace removal against an unresolved plugin set" >&2
      exit 1
    fi
    if [[ $MARKETPLACES_ONLY -eq 1 ]]; then
      PREVIEW_TARGETS="$(printf '%s\n' "$REMAINING_JSON" | jq -r \
        --arg targets "$PREVIEW_TARGETS" --arg removed "$REMOVED_SCOPES" \
        --arg project "$CURRENT_PROJECT" '
        ($targets | split("\n") | map(select(length > 0) | tonumber)) as $targets
        | ($removed | split("\n") | map(split("\t"))) as $removed
        | to_entries[] | select(.key as $i | ($targets | index($i)) != null)
        | .value as $row
        | select(any($removed[]; .[0] == $row.id and .[1] == $row.scope
            and ($row.scope == "user" or .[2] == $project)))
        | .key')"
    fi
    REMAINING_JSON="$(printf '%s\n' "$REMAINING_JSON" | jq --arg targets "$PREVIEW_TARGETS" '
      ($targets | split("\n") | map(select(length > 0) | tonumber)) as $targets
      | to_entries | map(select(.key as $i | ($targets | index($i)) == null) | .value)')"
  fi
  MKT_JSON="$(claude plugin marketplace list --json 2>/dev/null 3>&-)" || MKT_JSON=""
  MKT_VERIFIED=1
  if ! printf '%s\n' "$MKT_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
    echo "WARN: cannot verify registered marketplaces — attempting removal subject to the remaining-plugin safety check" >&2
    MKT_VERIFIED=0
  fi
  while IFS= read -r M; do
    [[ -n "$M" ]] || continue
    TRANSIENT=0
    while IFS=$'\t' read -r NAME MKT_SCOPE; do
      if [[ "$NAME" == "$M" ]]; then
        TRANSIENT=1
      fi
    done <<EOF_TRANSIENT
$TRANSIENT_MARKETPLACES
EOF_TRANSIENT
    [[ $TRANSIENT -eq 0 ]] || continue
    if [[ $VERIFIED -eq 0 ]]; then
      echo "  SKIP: marketplace $M — cannot verify remaining plugins (enumeration unavailable); removing it could strand plugins"
      BLOCKED=$((BLOCKED + 1))
      continue
    else
      REMAINING="$(printf '%s\n' "$REMAINING_JSON" | jq --arg m "$M" '[.[] | select((.id | split("@") | last) == $m)] | length')"
      # shellcheck disable=SC2016  # ownership_jq takes a jq filter, not shell expansion.
      REMAINING_OWNED="$(printf '%s\n' "$REMAINING_JSON" | ownership_jq '
        [.[] | select((.id | split("@") | last) == $m)
          | select(owned_row)] | length' --arg m "$M")"
      if [[ $REMAINING_OWNED -gt 0 ]]; then
        echo "  SKIP: marketplace $M — $REMAINING plugin(s) sourced from it are still installed; removing it would strand them"
        BLOCKED=$((BLOCKED + 1))
        continue
      elif [[ $REMAINING -gt 0 ]]; then
        echo "  keep: marketplace $M — $REMAINING plugin(s) not managed by himmel are still installed from it; leaving the registration in place"
        while IFS=$'\t' read -r _lm _lscope; do
          [[ "$_lm" == "$M" && -n "$_lscope" ]] || continue
          _where=""; [[ "$_lscope" == user ]] || _where=", in the project that added it"
          printf '    after removing its plugins%s: claude plugin marketplace remove %q --scope %q\n' "$_where" "$M" "$_lscope"
        done <<< "$LEDGER_MKT_SCOPES"
        continue
      fi
    fi
    if [[ $MKT_VERIFIED -eq 1 ]] && ! printf '%s\n' "$MKT_JSON" | jq -e --arg m "$M" 'any(.[]; .name == $m)' >/dev/null; then
      echo "  note: marketplace $M — not registered, nothing to remove"
      continue
    fi
    MKT_SCOPES=""
    while IFS=$'\t' read -r NAME REMOVED_SCOPE ROW_PROJECT; do
      [[ "$NAME" == "$M" ]] || continue
      if [[ "$REMOVED_SCOPE" == "project" || "$REMOVED_SCOPE" == "local" ]] && [[ "$ROW_PROJECT" != "$CURRENT_PROJECT" ]]; then
        if [[ -z "$ROW_PROJECT" ]]; then
          echo "  note: marketplace $M — a persisted $REMOVED_SCOPE scope carries no recorded project; not replaying it"
        else
          echo "  note: marketplace $M — a persisted $REMOVED_SCOPE scope belongs to <$ROW_PROJECT> and this run is in <$CURRENT_PROJECT>; not replaying it"
        fi
        continue
      fi
      case $'\n'"$MKT_SCOPES" in
        *$'\n'"$REMOVED_SCOPE"$'\n'*) ;;
        *) MKT_SCOPES="${MKT_SCOPES}${REMOVED_SCOPE}"$'\n' ;;
      esac
    done <<EOF_SCOPES
$REMOVED_SCOPES
EOF_SCOPES
    if [[ -n "$LEDGER_OWNED" ]]; then
      MKT_SCOPES=""
    else
      case $'\n'"$MKT_SCOPES" in
        *$'\n'"$SCOPE"$'\n'*) ;;
        *) MKT_SCOPES="${MKT_SCOPES}${SCOPE}"$'\n' ;;
      esac
    fi
    if [[ -n "$LEDGER_OWNED" ]]; then
      while IFS=$'\t' read -r _lm _lscope; do
        [[ "$_lm" == "$M" ]] || continue
        [[ -n "$_lscope" ]] || continue
        case $'\n'"$MKT_SCOPES" in
          *$'\n'"$_lscope"$'\n'*) ;;
          *) MKT_SCOPES="${MKT_SCOPES}${_lscope}"$'\n' ;;
        esac
      done <<EOF_LEDGER_MKT_SCOPES
$LEDGER_MKT_SCOPES
EOF_LEDGER_MKT_SCOPES
    fi
    echo "  marketplace remove: $M"
    UNDECLARED=0
    while IFS= read -r MKT_SCOPE; do
      [[ -n "$MKT_SCOPE" ]] || continue
      _mrc=0
      _mout="$(run claude plugin marketplace remove "$M" --scope "$MKT_SCOPE" 2>&1)" || _mrc=$?
      if [[ -n "$LEDGER_OWNED" && $_mrc -ne 0 ]] && grep -qF "is not declared in $MKT_SCOPE settings" <<< "$_mout"; then
        echo "  note: marketplace $M — no longer declared in $MKT_SCOPE settings, nothing to remove there; skipped"
        UNDECLARED=1
        continue
      fi
      if [[ -n "$_mout" && $_mrc -ne 0 ]]; then printf '%s\n' "$_mout" >&2; elif [[ -n "$_mout" ]]; then printf '%s\n' "$_mout"; fi
      if [[ -n "$LEDGER_OWNED" && $_mrc -ne 0 ]]; then
        echo "    WARN: marketplace $M — removal at recorded scope $MKT_SCOPE failed (rc=$_mrc)" >&2
        FAILURES=$((FAILURES + 1))
      fi
    done <<EOF_MKT_SCOPES
$MKT_SCOPES
EOF_MKT_SCOPES
    if [[ $DRY_RUN -eq 0 && -z "$LEDGER_OWNED" ]] &&
        SWEEP_MKT_JSON="$(claude plugin marketplace list --json 2>/dev/null 3>&-)" &&
        printf '%s\n' "$SWEEP_MKT_JSON" | jq -e --arg m "$M" 'any(.[]; .name == $m)' >/dev/null 2>&1; then
      for SWEEP_SCOPE in project local; do
        case $'\n'"$MKT_SCOPES" in
          *$'\n'"$SWEEP_SCOPE"$'\n'*) continue ;;
        esac
        echo "  marketplace $M still registered — trying $SWEEP_SCOPE scope"
        run claude plugin marketplace remove "$M" --scope "$SWEEP_SCOPE" || true
      done
    fi
    if [[ $DRY_RUN -eq 0 ]]; then
      AFTER_MKT_JSON="$(claude plugin marketplace list --json 2>/dev/null 3>&-)" || AFTER_MKT_JSON=""
      if ! printf '%s\n' "$AFTER_MKT_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then
        echo "    WARN: cannot verify marketplace $M removal — marketplace enumeration unavailable" >&2
        FAILURES=$((FAILURES + 1))
      elif printf '%s\n' "$AFTER_MKT_JSON" | jq -e --arg m "$M" 'any(.[]; .name == $m)' >/dev/null; then
        if [[ $UNDECLARED -eq 1 ]]; then
          echo "    note: marketplace $M is still in Claude's list although the settings do not declare it; left in place, because it may be yours. If nothing of yours uses it, this removes it from every scope: claude plugin marketplace remove $M"
        elif [[ -n "$LEDGER_OWNED" ]]; then
          echo "    note: marketplace $M is still registered — a registration at a scope the ledger did not record is not himmel's; left in place"
        else
          echo "    WARN: marketplace $M is still registered after removal attempts" >&2
          FAILURES=$((FAILURES + 1))
        fi
      fi
    fi
  done <<EOF_MARKETPLACES
$OWNED_MARKETPLACES
EOF_MARKETPLACES
fi

echo "──── Done: $FAILURES failed call(s); $BLOCKED blocked marketplace removal(s) ────"
if [[ $FAILURES -gt 0 || $BLOCKED -gt 0 ]]; then
  exit 1
fi
exit 0
