#!/usr/bin/env bash
# install-plugins — install all true-flagged Claude Code plugins listed in
# docs/setup/settings-template.json.
#
# Reads `enabledPlugins` (plugin@marketplace keys, installing only entries
# flagged `true`) and `extraKnownMarketplaces` from the
# template, registers each marketplace
# via `claude plugin marketplace add`, sets `autoUpdate: true` on every
# template-flagged marketplace already registered in the scope's settings.json
# (the CLI has no auto-update flag, so this is patched straight into that file)
# then installs each plugin via `claude plugin install
# <plugin>@<marketplace> --scope <scope>`.
#
# Both CLI calls are idempotent — re-running this script on a fully
# installed machine is a no-op.
#
# Usage:
#   bash install-plugins.sh [--dry-run] [--scope SCOPE] [--template PATH] [--himmel-path PATH] [--plugin-set starter]
#
# Flags:
#   --dry-run            Print commands instead of running them.
#   --scope SCOPE        Where to declare the marketplaces + plugins:
#                        user (default, ~/.claude — every project),
#                        project (this repo's .claude/settings.json,
#                        shared on clone), or local (this repo's gitignored
#                        .claude/settings.local.json). For project/local the
#                        target is the CURRENT directory — run from the repo
#                        you want the plugins scoped to.
#   --template PATH      Override default template path.
#   --himmel-path PATH   Override $HIMMEL_PATH used for <himmel-path>
#                        placeholder expansion (defaults to repo root
#                        inferred from script location).
#   --strip-user-enable  With --scope project only (given scopes, spec A26): plugins
#                        are installed at USER scope (the one scope whose record counts in
#                        every worktree), and the user `enabledPlugins` keys this run added
#                        are removed again, so enablement lives only in project files. The
#                        template's true-flagged ids (the floor) go to the shared
#                        .claude/settings.json; the marketplace entries go to the gitignored
#                        .claude/settings.local.json. On-demand ids are not written.
#   --settings PATH      Override the scope-resolved settings.json target
#                        (used by the marketplace autoUpdate patch and the
#                        force-enable step below; a hermetic-test seam,
#                        mirrors reconcile-enabled-plugins.sh's own flag).
#
# Exit codes:
#   0  installed (or --dry-run completed)
#   1  install failure (missing prerequisite, marketplace/plugin step failed,
#      or a settings file that is not valid JSON)
#   2  usage error (unknown flag, invalid --scope)
#   3  refused: a settings file parses but its enabledPlugins /
#      extraKnownMarketplaces is not a JSON object — checked before
#      any install work, and the file is left untouched
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

DRY_RUN=0
SCOPE="user"
TEMPLATE="$REPO_ROOT/docs/setup/settings-template.json"
HIMMEL_PATH="$REPO_ROOT"
SETTINGS=""
STRIP_USER=0
PLUGIN_SET=""
ORIG_ARGS=("$@")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)       DRY_RUN=1; shift ;;
    --scope)         [[ $# -ge 2 ]] || { echo "ERROR: --scope requires a value" >&2; exit 2; }; SCOPE="$2"; shift 2 ;;
    --template)      [[ $# -ge 2 ]] || { echo "ERROR: --template requires a value" >&2; exit 2; }; TEMPLATE="$2"; shift 2 ;;
    --himmel-path)   [[ $# -ge 2 ]] || { echo "ERROR: --himmel-path requires a value" >&2; exit 2; }; HIMMEL_PATH="$2"; shift 2 ;;
    --strip-user-enable) STRIP_USER=1; shift ;;
    --plugin-set)    [[ $# -ge 2 ]] || { echo "ERROR: --plugin-set requires a value" >&2; exit 2; }; PLUGIN_SET="$2"; shift 2 ;;
    --settings)      [[ $# -ge 2 ]] || { echo "ERROR: --settings requires a value" >&2; exit 2; }; SETTINGS="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'
      exit 0
      ;;
    *) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
  esac
done

case "$SCOPE" in
  user|project|local) ;;
  *) echo "ERROR: invalid --scope: $SCOPE (expected user|project|local)" >&2; exit 2 ;;
esac
if [[ $STRIP_USER -eq 1 && "$SCOPE" != project ]]; then
  echo "ERROR: --strip-user-enable needs --scope project" >&2; exit 2
fi
case "$PLUGIN_SET" in
  "") ;;
  starter) [[ $STRIP_USER -eq 1 ]] || { echo "ERROR: --plugin-set starter needs --strip-user-enable" >&2; exit 2; } ;;
  *) echo "ERROR: invalid --plugin-set: $PLUGIN_SET (expected starter)" >&2; exit 2 ;;
esac
MKT_CLI_SCOPE="$SCOPE"; PLUGIN_CLI_SCOPE="$SCOPE"
if [[ $STRIP_USER -eq 1 ]]; then MKT_CLI_SCOPE=local; PLUGIN_CLI_SCOPE=user; fi

[[ -f "$TEMPLATE" ]] || { echo "ERROR: template missing: $TEMPLATE" >&2; exit 1; }
command -v jq      >/dev/null || { echo "ERROR: jq required" >&2; exit 1; }
command -v claude  >/dev/null || { echo "ERROR: claude CLI required on PATH" >&2; exit 1; }

# shellcheck source=../lib/provenance.sh
. "$REPO_ROOT/scripts/lib/provenance.sh"
# shellcheck source=../lib/provenance-identity.sh
. "$REPO_ROOT/scripts/lib/provenance-identity.sh"
PROV_STEP="preflight"
prov_finish() {
  local rc=$?
  if [[ $DRY_RUN -eq 0 ]]; then
    local only_false=true
    if [[ -n "${SHARED_PRE_ENABLED_JSON:-}" ]]; then
      PROV_SETTINGS_FILE="$SETTINGS_FILE"; PROV_SCOPE=project; only_false=false
      PROV_PRE_ENABLED_JSON="$SHARED_PRE_ENABLED_JSON"; EP_CONTAINER_ABSENT="$SHARED_EP_ABSENT"
    fi
    if [[ -n "${PROV_PRE_ENABLED_JSON:-}" ]]; then
      local keys spec ptr
      keys=$(jq -r --argjson pre "$PROV_PRE_ENABLED_JSON" --argjson onlyFalse "$only_false" \
        '(.enabledPlugins // {}) | to_entries[] | select((($onlyFalse | not) or .value == false) and (.key as $k | $pre | has($k) | not)) | .key' \
        "$PROV_SETTINGS_FILE" 2>/dev/null) || keys=""
      while IFS= read -r spec; do
        [[ -n "$spec" ]] || continue
        ptr=${spec//\~/\~0}; ptr=${ptr//\//\~1}
        # shellcheck disable=SC2016  # $n is a jq variable
        prov_settings_created "/enabledPlugins/$ptr" '.enabledPlugins[$n]' "$spec"
      done <<< "$keys"
    fi
    [[ "${MKT_CONTAINER_ABSENT:-false}" == true ]] && prov_settings_created /extraKnownMarketplaces .extraKnownMarketplaces
    [[ "${EP_CONTAINER_ABSENT:-false}" == true ]] && prov_settings_created /enabledPlugins .enabledPlugins
  fi
  if [[ -n "${RECONCILE_TEMPLATE:-}" && "$RECONCILE_TEMPLATE" != "$TEMPLATE" ]]; then rm -f "$RECONCILE_TEMPLATE"; fi
  if [[ $rc -eq 0 ]]; then prov_end ok || true; else prov_end failed "$PROV_STEP" || true; fi
}
trap prov_finish EXIT
prov_begin --writer install-plugins.sh --target "$PWD" -- ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"} \
  || echo "  warn: provenance session not opened (non-fatal)" >&2
prov_note() { prov_record "$@" || echo "  warn: provenance record failed (non-fatal)" >&2; }

prov_settings_created() {
  local post
  post=$(jq -c --arg n "${3:-}" "$2" "$PROV_SETTINGS_FILE" 2>/dev/null) || return 0
  [[ -n "$post" && "$post" != null ]] || return 0
  prov_note create json-key "$PROV_SETTINGS_FILE" --unit "$1" --pre-absent --post-json "$post" \
    --scope "$PROV_SCOPE" --class code --row "$PROV_SCOPE-settings" --writer install-plugins.sh
}

run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: $*"
  else
    "$@"
  fi
}

RUN_STEP_OUT=""
run_step() {
  RUN_STEP_OUT=""
  if [[ $DRY_RUN -eq 1 ]]; then echo "DRY: $*"; return 0; fi
  local out rc=0
  out=$("$@" 2>&1 </dev/null) || rc=$?
  RUN_STEP_OUT="$out"
  [[ $rc -eq 0 ]] && return 0
  if [[ "$3" == install ]] && grep -qiE 'already (installed|registered|exists)' <<< "$out"; then
    echo "    (already present, skipping): $*"
    return 0
  fi
  echo "    !! step FAILED (exit $rc): $*" >&2
  printf '%s\n' "$out" | sed 's/^/       | /' >&2
  return "$rc"
}

EXPANDED=$(sed "s|<himmel-path>|$HIMMEL_PATH|g" "$TEMPLATE")
if [[ "$PLUGIN_SET" == starter ]]; then
  EXPANDED=$(jq '(.starterPlugins // []) as $s | .enabledPlugins |= with_entries(.value = (.value == true and (.key as $k | $s | index($k) != null)))' <<< "$EXPANDED") \
    || { echo "ERROR: cannot read the starterPlugins list from $TEMPLATE" >&2; exit 1; }
fi

case "$SCOPE" in
  user)    SETTINGS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" ;;
  project) SETTINGS_FILE="$PWD/.claude/settings.json" ;;
  local)   SETTINGS_FILE="$PWD/.claude/settings.local.json" ;;
esac
PROV_SETTINGS_FILE="$SETTINGS_FILE"
[[ -n "$SETTINGS" ]] && SETTINGS_FILE="$SETTINGS"
LOCAL_FILE="$PWD/.claude/settings.local.json"
USER_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
MKT_FILE="$SETTINGS_FILE"
[[ $STRIP_USER -eq 1 ]] && MKT_FILE="$LOCAL_FILE"

bad_settings_shape() {
  [[ -f "$1" ]] || return 0
  jq empty "$1" >/dev/null 2>&1 || return 0
  jq -r 'first(
    if type != "object" then "<top level>"
    else ("enabledPlugins", "extraKnownMarketplaces") as $k
         | select(.[$k] != null and (.[$k] | type) != "object") | $k
    end)' "$1" | tr -d '\r'
}
SHAPE_FILES=("$PROV_SETTINGS_FILE" "$SETTINGS_FILE")
[[ $STRIP_USER -eq 1 ]] && SHAPE_FILES+=("$LOCAL_FILE" "$USER_FILE")
for SHAPE_FILE in "${SHAPE_FILES[@]}"; do
  SHAPE_BAD=$(bad_settings_shape "$SHAPE_FILE")
  if [[ -n "$SHAPE_BAD" ]]; then
    echo "ERROR: $SHAPE_FILE has a wrong-shape \"$SHAPE_BAD\" (expected a JSON object) — refusing to install; nothing was changed." >&2
    echo "       Fix or remove that key, then re-run." >&2
    exit 3
  fi
done

PROV_CFG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
PROV_SCOPE="$SCOPE"; [[ "$SCOPE" == local ]] && PROV_SCOPE=project
PROV_PROJECT_PATH=""; [[ "$SCOPE" == project || "$SCOPE" == local ]] && PROV_PROJECT_PATH="$PWD"
REG_SCOPE="$SCOPE"
prov_phase() {
  [[ $STRIP_USER -eq 1 ]] || return 0
  case "$1" in
    marketplaces) PROV_SETTINGS_FILE="$LOCAL_FILE"; PROV_SCOPE=project; REG_SCOPE=local; PROV_PROJECT_PATH="$PWD" ;;
    plugins)      PROV_SETTINGS_FILE="$USER_FILE";  PROV_SCOPE=user;    REG_SCOPE=user;  PROV_PROJECT_PATH="" ;;
  esac
}

json_declares() {
  [[ -f "$1" ]] || return 1
  local rc=0
  jq -e --arg a "$3" --arg b "${4:-}" "$2" "$1" >/dev/null 2>&1 || rc=$?
  [[ $rc -eq 1 ]] && return 1
  return 0
}
settings_declares() {
  # shellcheck disable=SC2016  # $a/$b are jq variables (--arg), not shell expansions
  json_declares "$PROV_SETTINGS_FILE" '(.[$a] // {}) | has($b)' "$1" "$2"
}
plugin_preexisted() {
  settings_declares enabledPlugins "$1" && return 0
  [[ "$REG_SCOPE" == user ]] || return 1
  # shellcheck disable=SC2016  # $a is a jq variable (--arg), not a shell expansion
  json_declares "$PROV_CFG_DIR/plugins/installed_plugins.json" \
    '(.plugins[$a] // []) | any(.scope == "user")' "$1"
}
settings_declares_top() {
  # shellcheck disable=SC2016  # $a is a jq variable (--arg), not a shell expansion
  json_declares "$PROV_SETTINGS_FILE" 'has($a)' "$1"
}
marketplace_preexisted() {
  settings_declares extraKnownMarketplaces "$1" && return 0
  prov_ledger_registered_ours marketplace "$1" && return 1
  [[ -d "$PROV_CFG_DIR/plugins/marketplaces/$1" ]] && return 0
  # shellcheck disable=SC2016  # $a/$b are jq variables (--arg), not shell expansions
  json_declares "$PROV_CFG_DIR/plugins/known_marketplaces.json" 'has($a)' "$1"
}
prov_register() {
  local kind="$1" unit="$2" pre="$3" row=plugins
  shift 3
  [[ "$kind" == marketplace ]] && row=marketplaces
  local -a args=("$@") idargs=()
  local i=0 n=${#args[@]} fk fv fields_json token unit_json
  fields_json=$(jq -nc --arg s "$REG_SCOPE" '{cli_scope:$s}')
  while [ "$i" -lt "$n" ]; do
    if [ "${args[$i]}" = "--field" ]; then
      fk="${args[$((i + 1))]%%=*}"; fv="${args[$((i + 1))]#*=}"
      fields_json=$(jq -c --arg k "$fk" --argjson v "$fv" '.[$k]=$v' <<<"$fields_json" 2>/dev/null) || fields_json='{}'
      i=$((i + 2))
    else
      i=$((i + 1))
    fi
  done
  unit_json=$(jq -nc --arg u "$unit" --argjson f "$fields_json" '{unit:$u, fields:$f}')
  token=$(prov_identity_live "$kind" "$unit_json" 2>/dev/null) || token=""
  case "$token" in
    *[!0-9a-f]*) token="" ;;
    *) [[ ${#token} -eq 64 ]] || token="" ;;
  esac
  [[ -n "$token" ]] && idargs=(--post-text "$token" --field identity_v=1)
  prov_note register "$kind" "$PROV_SETTINGS_FILE" --unit "$unit" --scope "$PROV_SCOPE" --class code --row "$row" \
    --field "cli_scope=\"$REG_SCOPE\"" --field "preexisted=$pre" --writer install-plugins.sh "$@" \
    ${idargs[@]+"${idargs[@]}"}
}

echo "──── Registering marketplaces ────"
PROV_STEP="marketplaces"
prov_phase marketplaces
SOURCES=$(echo "$EXPANDED" | jq -r '
  .extraKnownMarketplaces
  | to_entries[]
  | .key + "\t" + (.value.source
    | if .source == "github"    then .repo
      elif .source == "directory" then .path
      elif .source == "url"       then .url
      else "UNKNOWN:" + (.|tostring)
      end)
' | tr -d '\r')
FAILED_MARKETPLACES=()
MKT_DRIFT=()
AU_PRE_JSON=$(jq -c '(.extraKnownMarketplaces // {}) | map_values(if type == "object" then .autoUpdate else null end)' "$MKT_FILE" 2>/dev/null | tr -d '\r') || AU_PRE_JSON=""
[[ -n "$AU_PRE_JSON" ]] || AU_PRE_JSON='{}'
MKT_CONTAINER_ABSENT=true; settings_declares_top extraKnownMarketplaces && MKT_CONTAINER_ABSENT=false
EP_CONTAINER_ABSENT=true; settings_declares_top enabledPlugins && EP_CONTAINER_ABSENT=false
PROV_PRE_ENABLED_JSON='{}'
if [[ -f "$PROV_SETTINGS_FILE" ]]; then
  PROV_PRE_ENABLED_JSON=$(jq -c '.enabledPlugins // {}' "$PROV_SETTINGS_FILE" 2>/dev/null) || PROV_PRE_ENABLED_JSON=""
fi
MKT_SCOPE_ENTRY_NAMES=()
while IFS= read -r MKT_LINE; do
  MKT_NAME="${MKT_LINE%%$'\t'*}"; SRC="${MKT_LINE#*$'\t'}"
  [[ -z "$SRC" || "$SRC" == UNKNOWN:* ]] && { echo "  skip: $SRC"; continue; }
  MKT_PRE=false; marketplace_preexisted "$MKT_NAME" && MKT_PRE=true
  if [[ "$MKT_PRE" == true ]] && ! settings_declares extraKnownMarketplaces "$MKT_NAME"; then
    MKT_SCOPE_ENTRY_NAMES+=("$MKT_NAME")
  fi
  EXISTING_SRC=$(jq -r --arg n "$MKT_NAME" '
    (.extraKnownMarketplaces // {})[$n].source // empty
    | if type != "object" then empty
      elif .source == "github"    then .repo
      elif .source == "directory" then .path
      elif .source == "url"       then .url
      else empty end' "$PROV_SETTINGS_FILE" 2>/dev/null | tr -d '\r') || EXISTING_SRC=""
  # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
  SRC_TYPE=$(echo "$EXPANDED" | jq -r --arg n "$MKT_NAME" '.extraKnownMarketplaces[$n].source | if type == "object" then .source // empty else empty end' 2>/dev/null | tr -d '\r') || SRC_TYPE=""
  # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
  EXISTING_TYPE=$(jq -r --arg n "$MKT_NAME" '(.extraKnownMarketplaces // {})[$n].source | if type == "object" then .source // empty else empty end' "$PROV_SETTINGS_FILE" 2>/dev/null | tr -d '\r') || EXISTING_TYPE=""
  if [[ -n "$EXISTING_SRC" && ( "$EXISTING_SRC" != "$SRC" || "$EXISTING_TYPE" != "$SRC_TYPE" ) ]]; then
    MKT_DRIFT+=("$MKT_NAME")
    RECONCILE="claude plugin marketplace remove $(printf '%q' "$MKT_NAME") --scope $MKT_CLI_SCOPE && claude plugin marketplace add $(printf '%q' "$SRC") --scope $MKT_CLI_SCOPE"
    echo "  DRIFT: marketplace '$MKT_NAME' source mismatch — settings has '$EXISTING_SRC', template wants '$SRC' ($PROV_SETTINGS_FILE) [source type: settings ${EXISTING_TYPE:-unknown}, template ${SRC_TYPE:-unknown}]" >&2
    if [[ "$MKT_NAME" == himmel ]]; then
      echo "         himmel's own manifest is right; reconcile: $RECONCILE" >&2
    else
      echo "         third-party marketplace: keeping the settings source is recommended, so set the template's entry to '$EXISTING_SRC'; to adopt the template's source instead: $RECONCILE" >&2
    fi
    continue
  fi
  echo "  marketplace add: $SRC"
  if ! run_step claude plugin marketplace add "$SRC" --scope "$MKT_CLI_SCOPE"; then
    echo "  marketplace retry in 2 seconds: $SRC" >&2
    sleep 2
    if ! run_step claude plugin marketplace add "$SRC" --scope "$MKT_CLI_SCOPE"; then
      echo "  ERROR: marketplace registration failed: $SRC" >&2
      FAILED_MARKETPLACES+=("$SRC")
      continue
    fi
  fi
  prov_register marketplace "$MKT_NAME" "$MKT_PRE"
  if [[ $DRY_RUN -eq 0 ]]; then echo "  marketplace registered: $SRC"; fi
done <<< "$SOURCES"
if [[ ${#FAILED_MARKETPLACES[@]} -gt 0 ]]; then
  echo "ERROR: ${#FAILED_MARKETPLACES[@]} marketplace registration(s) failed; plugin installs not attempted:" >&2
  printf '    %s\n' "${FAILED_MARKETPLACES[@]}" >&2
  exit 1
fi

echo "──── Enabling marketplace auto-update ($MKT_FILE) ────"
# shellcheck disable=SC2016  # $pre is a jq variable (--argjson), not a shell expansion
AUTO_NAMES=$(echo "$EXPANDED" | jq -r --argjson pre "$AU_PRE_JSON" '
  .extraKnownMarketplaces // {}
  | to_entries[]
  | select(.value.autoUpdate == true or $pre[.key] != null)
  | .key
' | tr -d '\r')
while IFS= read -r NAME; do
  [[ -z "$NAME" ]] && continue
  # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
  AU_WANT=$(jq -r --arg n "$NAME" 'if has($n) then .[$n] else true end' <<<"$AU_PRE_JSON" | tr -d '\r')
  # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
  AU_NOW=$(jq -r --arg n "$NAME" '(.extraKnownMarketplaces // {})[$n].autoUpdate' "$MKT_FILE" 2>/dev/null | tr -d '\r') || AU_NOW=""
  # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
  AU_HAD=$(jq -r --arg n "$NAME" 'has($n)' <<<"$AU_PRE_JSON" | tr -d '\r')
  if [[ "$AU_WANT" == null || "$AU_NOW" == "$AU_WANT" || ( "$AU_HAD" == true && -n "$AU_NOW" && "$AU_NOW" != null ) ]]; then
    echo "  skip: '$NAME' was already declared in $MKT_FILE — left as it is"
    continue
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: set autoUpdate=$AU_WANT for '$NAME' in $MKT_FILE"
    continue
  fi
  [[ -f "$MKT_FILE" ]] || { echo "  skip: $NAME (no $MKT_FILE)"; continue; }
  if ! jq -e . "$MKT_FILE" >/dev/null 2>&1; then
    echo "  skip: $MKT_FILE not valid JSON — refusing to patch" >&2
    continue
  fi
  if [[ "$(jq --arg n "$NAME" '(.extraKnownMarketplaces // {}) | has($n)' "$MKT_FILE")" != "true" ]]; then
    echo "  skip: '$NAME' not registered in $MKT_FILE"
    continue
  fi
  AUTOUPDATE_TMP="$(mktemp "$MKT_FILE.autoupdate.XXXXXX")" || {
    echo "  skip: $NAME (mktemp failed — $MKT_FILE left unchanged)" >&2
    continue
  }
  cp -p "$MKT_FILE" "$AUTOUPDATE_TMP" 2>/dev/null || cp "$MKT_FILE" "$AUTOUPDATE_TMP" || {
    rm -f "$AUTOUPDATE_TMP"
    echo "  skip: $NAME (cp failed — $MKT_FILE left unchanged)" >&2
    continue
  }
  if jq --arg n "$NAME" --argjson v "$AU_WANT" '.extraKnownMarketplaces[$n].autoUpdate = $v' \
       "$MKT_FILE" > "$AUTOUPDATE_TMP"; then
    # prim-ok: the temp is a cp -p copy of the target, so the replace keeps its mode; atomic_write would reset it to 0600
    mv "$AUTOUPDATE_TMP" "$MKT_FILE"
    echo "  autoUpdate=$AU_WANT: $NAME"
  else
    rm -f "$AUTOUPDATE_TMP"
    echo "  skip: $NAME (jq patch failed — $MKT_FILE left unchanged)" >&2
  fi
done <<< "$AUTO_NAMES"

if [[ $DRY_RUN -eq 0 ]]; then
  for MKT_NAME in ${MKT_SCOPE_ENTRY_NAMES[@]+"${MKT_SCOPE_ENTRY_NAMES[@]}"}; do
    MKT_PTR=${MKT_NAME//\~/\~0}; MKT_PTR=${MKT_PTR//\//\~1}
    # shellcheck disable=SC2016  # $n is a jq variable (--arg), not a shell expansion
    prov_settings_created "/extraKnownMarketplaces/$MKT_PTR" '.extraKnownMarketplaces[$n]' "$MKT_NAME"
  done
  if [[ $STRIP_USER -eq 1 ]]; then
    [[ "$MKT_CONTAINER_ABSENT" == true ]] && prov_settings_created /extraKnownMarketplaces .extraKnownMarketplaces
    MKT_CONTAINER_ABSENT=false; EP_CONTAINER_ABSENT=false; PROV_PRE_ENABLED_JSON=""
  fi
fi

PRE_INSTALL_ENABLED_JSON='{}'
if [[ -f "$SETTINGS_FILE" ]] && jq -e . "$SETTINGS_FILE" >/dev/null 2>&1; then
  PRE_INSTALL_ENABLED_JSON=$(jq -c '.enabledPlugins // {}' "$SETTINGS_FILE")
fi
if [[ $STRIP_USER -eq 1 ]]; then
  SHARED_PRE_ENABLED_JSON="$PRE_INSTALL_ENABLED_JSON"; SHARED_EP_ABSENT=true
  jq -e 'has("enabledPlugins")' "$SETTINGS_FILE" >/dev/null 2>&1 && SHARED_EP_ABSENT=false
fi

echo "──── Installing plugins ($PLUGIN_CLI_SCOPE scope) ────"
PROV_STEP="install"
prov_phase plugins
USER_PRE_ENABLED_JSON='{}'; USER_EP_ABSENT=true
if [[ $STRIP_USER -eq 1 && -f "$USER_FILE" ]] && jq -e . "$USER_FILE" >/dev/null 2>&1; then
  USER_PRE_ENABLED_JSON=$(jq -c '.enabledPlugins // {}' "$USER_FILE")
  jq -e 'has("enabledPlugins")' "$USER_FILE" >/dev/null 2>&1 && USER_EP_ABSENT=false
fi
SPECS=$(echo "$EXPANDED" | jq -r '
  ((.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key),
  ((.onDemandPlugins // {}) | keys[])
' | tr -d '\r' | sort -u)
INSTALL_SPEC_LIST=()
INSTALL_OUT_LIST=()
while IFS= read -r SPEC; do
  [[ -z "$SPEC" ]] && continue
  echo "  install: $SPEC"
  PLUGIN_PRE=false; plugin_preexisted "$SPEC" && PLUGIN_PRE=true
  if run_step claude plugin install "$SPEC" --scope "$PLUGIN_CLI_SCOPE"; then
    prov_register plugin "$SPEC" "$PLUGIN_PRE" \
      --field "marketplace=$(jq -nc --arg v "${SPEC##*@}" '$v')" \
      --field "project_path=$(jq -nc --arg v "$PROV_PROJECT_PATH" '$v')"
  fi
  INSTALL_SPEC_LIST+=("$SPEC")
  INSTALL_OUT_LIST+=("$RUN_STEP_OUT")
done <<< "$SPECS"

if [[ $DRY_RUN -eq 1 ]]; then
  echo "──── Done (dry-run; verify skipped) ────"
  exit 0
fi

if [[ $STRIP_USER -eq 1 && -f "$USER_FILE" ]]; then
  echo "──── Stripping the user-scope enablement this run wrote ($USER_FILE) ────"
  if ! USER_STRIP_TMP="$(mktemp "$USER_FILE.strip.XXXXXX")"; then
    echo "  ERROR: mktemp failed — $USER_FILE left unchanged" >&2; exit 1
  fi
  cp -p "$USER_FILE" "$USER_STRIP_TMP" 2>/dev/null || cp "$USER_FILE" "$USER_STRIP_TMP" || {
    rm -f "$USER_STRIP_TMP"; echo "  ERROR: strip cp failed — $USER_FILE left unchanged" >&2; exit 1; }
  USER_SPECS_JSON=$(printf '%s\n' "$SPECS" | jq -R . | jq -sc 'map(select(length > 0))')
  if jq --argjson pre "$USER_PRE_ENABLED_JSON" --argjson absent "$USER_EP_ABSENT" --argjson specs "$USER_SPECS_JSON" '
       reduce $specs[] as $k (.;
         if ($pre | has($k)) then .enabledPlugins[$k] = $pre[$k] else del(.enabledPlugins[$k]) end)
       | if $absent and ((.enabledPlugins // {}) | length) == 0 then del(.enabledPlugins) else . end
     ' "$USER_FILE" > "$USER_STRIP_TMP"; then
    if [[ "$(jq -cS . "$USER_FILE")" == "$(jq -cS . "$USER_STRIP_TMP")" ]]; then
      rm -f "$USER_STRIP_TMP"
    else
      # prim-ok: the temp is a cp -p copy of the target, so the replace keeps its mode; atomic_write would reset it to 0600
      mv "$USER_STRIP_TMP" "$USER_FILE"
    fi
    USER_POST_ENABLED_JSON=$(jq -c '.enabledPlugins // {}' "$USER_FILE")
    prov_note noop json-key "$USER_FILE" --unit /enabledPlugins --scope user --class code --row user-settings \
      --writer install-plugins.sh --pre-json "$USER_PRE_ENABLED_JSON" --post-json "$USER_POST_ENABLED_JSON"
  else
    rm -f "$USER_STRIP_TMP"
    echo "  ERROR: user-scope strip failed — $USER_FILE left unchanged" >&2
    exit 1
  fi
fi

SETTINGS_FILE_BASENAME_LC="$(basename "$SETTINGS_FILE" | tr '[:upper:]' '[:lower:]')"
ONDEMAND_KEYS_JSON=$(echo "$EXPANDED" | jq -c '[(.onDemandPlugins // {}) | keys[]]')
ONDEMAND_KEYS_COUNT=$(jq 'length' <<< "$ONDEMAND_KEYS_JSON")
if [[ $STRIP_USER -eq 0 && "$ONDEMAND_KEYS_COUNT" -gt 0 && -f "$SETTINGS_FILE" ]]; then
  if jq -e . "$SETTINGS_FILE" >/dev/null 2>&1; then
    NONOVERRIDE_ONDEMAND_JSON=$(jq -cn --argjson keys "$ONDEMAND_KEYS_JSON" --argjson pre "$PRE_INSTALL_ENABLED_JSON" '
      [$keys[] | select(. as $k | ($pre[$k] // false) != true)]
    ')
    if jq -e 'length > 0' <<< "$NONOVERRIDE_ONDEMAND_JSON" >/dev/null; then
      echo "──── Registering on-demand plugins as disabled (installed, not enabled) ────"
      jq -r '.[]' <<< "$NONOVERRIDE_ONDEMAND_JSON" | tr -d '\r' | while IFS= read -r SPEC; do
        [[ -n "$SPEC" ]] && echo "  disable (on-demand): $SPEC"
      done
      if ! ONDEMAND_TMP="$(mktemp "$SETTINGS_FILE.ondemand.XXXXXX")"; then
        echo "  ERROR: mktemp failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      fi
      cp -p "$SETTINGS_FILE" "$ONDEMAND_TMP" 2>/dev/null || cp "$SETTINGS_FILE" "$ONDEMAND_TMP" || {
        rm -f "$ONDEMAND_TMP"
        echo "  ERROR: on-demand cp failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      }
      if jq --argjson nonoverride "$NONOVERRIDE_ONDEMAND_JSON" \
           '.enabledPlugins = ((.enabledPlugins // {}) + ($nonoverride | map({(.): false}) | add))' \
           "$SETTINGS_FILE" > "$ONDEMAND_TMP"; then
        # prim-ok: the temp is a cp -p copy of the target, so the replace keeps its mode; atomic_write would reset it to 0600
        mv "$ONDEMAND_TMP" "$SETTINGS_FILE"
      else
        rm -f "$ONDEMAND_TMP"
        echo "  ERROR: on-demand jq patch failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      fi
    fi
  else
    echo "  ERROR: $SETTINGS_FILE is not valid JSON — refusing to register on-demand plugins" >&2
    exit 1
  fi
fi

echo "──── Verifying installed plugins ────"
PROV_STEP="verify"
if ! INSTALLED=$(claude plugin list 2>&1); then
  echo "ERROR: 'claude plugin list' failed — cannot verify plugin installs:" >&2
  # shellcheck disable=SC2001
  echo "$INSTALLED" | sed 's/^/    /' >&2
  exit 1
fi
INSTALLED_SPECS=$(echo "$INSTALLED" | grep -oE '[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+' || true)

MISSING=()
while IFS= read -r SPEC; do
  [[ -z "$SPEC" ]] && continue
  grep -qxF "$SPEC" <<< "$INSTALLED_SPECS" || MISSING+=("$SPEC")
done <<< "$SPECS"

if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo "ERROR: ${#MISSING[@]} plugin(s) not present after install:" >&2
  MARKETPLACES_VALID=0
  if MARKETPLACES=$(claude plugin marketplace list --json 2>&1 </dev/null); then
    if jq -e 'type == "array" and all(.[]; type == "object" and (.name | type == "string"))' \
         <<< "$MARKETPLACES" >/dev/null 2>&1; then
      MARKETPLACES_VALID=1
    fi
  fi
  MISSING_MARKETPLACES=$(printf '%s\n' "${MISSING[@]}" | sed 's/.*@//' | sort -u)
  while IFS= read -r NAME; do
    COUNT=0
    for SPEC in "${MISSING[@]}"; do
      if [[ "${SPEC##*@}" == "$NAME" ]]; then COUNT=$((COUNT + 1)); fi
    done
    STATUS="registration UNKNOWN (marketplace list unavailable or invalid)"
    if [[ $MARKETPLACES_VALID -eq 1 ]]; then
      if jq -e --arg name "$NAME" 'any(.[]; .name == $name)' <<< "$MARKETPLACES" >/dev/null; then
        STATUS="registered"
      else
        STATUS="NOT registered"
      fi
    fi
    echo "    $COUNT missing plugin(s) from marketplace '$NAME': $STATUS" >&2
    for SPEC in "${MISSING[@]}"; do
      [[ "${SPEC##*@}" == "$NAME" ]] || continue
      echo "      $SPEC — retry: claude plugin install $SPEC --scope $PLUGIN_CLI_SCOPE" >&2
      for ((i = 0; i < ${#INSTALL_SPEC_LIST[@]}; i++)); do
        [[ "${INSTALL_SPEC_LIST[$i]}" == "$SPEC" && -n "${INSTALL_OUT_LIST[$i]}" ]] || continue
        echo "      install output for $SPEC:" >&2
        printf '%s\n' "${INSTALL_OUT_LIST[$i]}" | sed 's/^/        | /' >&2
      done
    done
  done <<< "$MISSING_MARKETPLACES"
  exit 1
fi

echo "  All $(grep -c . <<< "$SPECS") enabled plugins present."

if [[ $STRIP_USER -eq 1 && ! -e "$SETTINGS_FILE" ]]; then
  if ! { mkdir -p "$(dirname "$SETTINGS_FILE")" && printf '{}\n' > "$SETTINGS_FILE"; }; then
    echo "  ERROR: cannot create $SETTINGS_FILE" >&2; exit 1
  fi
fi
if [[ -f "$SETTINGS_FILE" && "$SETTINGS_FILE_BASENAME_LC" != "settings.local.json" ]]; then
  if jq -e . "$SETTINGS_FILE" >/dev/null 2>&1; then
    TRUE_SPECS_JSON=$(echo "$EXPANDED" | jq -c '[.enabledPlugins | to_entries[] | select(.value == true) | .key]')
    DRIFTED=$(jq -r --argjson trueSpecs "$TRUE_SPECS_JSON" '
      (.enabledPlugins // {}) as $live | $trueSpecs[] | select(($live[.] // false) != true)
    ' "$SETTINGS_FILE")
    if [[ -n "$DRIFTED" ]]; then
      echo "──── Force-enabling drifted plugins (installed but disabled) ────"
      while IFS= read -r SPEC; do [[ -n "$SPEC" ]] && echo "  enable: $SPEC"; done <<< "$DRIFTED"
      if ! ENABLE_TMP="$(mktemp "$SETTINGS_FILE.enable.XXXXXX")"; then
        echo "  ERROR: mktemp failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      fi
      cp -p "$SETTINGS_FILE" "$ENABLE_TMP" 2>/dev/null || cp "$SETTINGS_FILE" "$ENABLE_TMP" || {
        rm -f "$ENABLE_TMP"
        echo "  ERROR: force-enable cp failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      }
      if jq --argjson trueSpecs "$TRUE_SPECS_JSON" \
           '.enabledPlugins = ((.enabledPlugins // {}) + ($trueSpecs | map({(.): true}) | add))' \
           "$SETTINGS_FILE" > "$ENABLE_TMP"; then
        # prim-ok: the temp is a cp -p copy of the target, so the replace keeps its mode; atomic_write would reset it to 0600
        mv "$ENABLE_TMP" "$SETTINGS_FILE"
      else
        rm -f "$ENABLE_TMP"
        echo "  ERROR: force-enable jq patch failed — $SETTINGS_FILE left unchanged" >&2
        exit 1
      fi
    fi
  else
    echo "  ERROR: $SETTINGS_FILE is not valid JSON — refusing to force-enable" >&2
    exit 1
  fi
fi

RECONCILE="$SCRIPT_DIR/reconcile-enabled-plugins.sh"
case "${HIMMEL_RECONCILE_PLUGINS:-}" in
  1|all|true|yes)
    if [[ -f "$RECONCILE" ]]; then
      echo "──── Reconciling enabledPlugins to lean floor (HIMMEL_RECONCILE_PLUGINS) ────"
      RECONCILE_TEMPLATE="$TEMPLATE"
      if [[ "$PLUGIN_SET" == starter ]]; then
        if ! { RECONCILE_TEMPLATE=$(mktemp -t starter-floor.XXXXXX) \
            && jq --argjson pre "$PRE_INSTALL_ENABLED_JSON" --slurpfile full "$TEMPLATE" \
                 '.enabledPlugins |= with_entries(.key as $k | .value = (.value or ($pre[$k] == true and $full[0].enabledPlugins[$k] == true)))' \
                 <<< "$EXPANDED" > "$RECONCILE_TEMPLATE"; }; then
          echo "  ERROR: cannot write the starter floor for the reconcile" >&2; exit 1
        fi
      fi
      bash "$RECONCILE" --settings "$SETTINGS_FILE" --template "$RECONCILE_TEMPLATE" \
        || echo "  warn: plugin-set reconcile failed (non-fatal)." >&2
    else
      echo "  warn: HIMMEL_RECONCILE_PLUGINS is set but reconcile-enabled-plugins.sh not found ($RECONCILE) — lean floor NOT enforced." >&2
    fi ;;
  *)
    echo "  (install is additive-only; set HIMMEL_RECONCILE_PLUGINS=1 to also disable drifted plugins down to the lean floor)" ;;
esac

ONDEMAND_SUMMARY=$(echo "$EXPANDED" | jq -r '
  (.onDemandPlugins // {}) | to_entries[] | "  " + .key + " — " + .value.neededBy
')
if [[ -n "$ONDEMAND_SUMMARY" ]]; then
  echo "──── On-demand tier (installed, disabled by default) ────"
  echo "$ONDEMAND_SUMMARY"
  if [[ "$SCOPE" == "user" ]]; then
    echo "  Enable one:  /profile enable <spec>     (or: claude plugin enable <spec> --scope user)"
  else
    echo "  Enable one:  claude plugin enable <spec> --scope $SCOPE"
  fi
fi
CONNECTOR_NAMES=$(echo "$EXPANDED" | jq -r '(.onDemandConnectors // {}) | keys | join(", ")')
if [[ -n "$CONNECTOR_NAMES" ]]; then
  echo "  Not installed by himmel — enable in the Chrome extension / claude.ai connectors: $CONNECTOR_NAMES"
fi

echo "──── Done ────"
