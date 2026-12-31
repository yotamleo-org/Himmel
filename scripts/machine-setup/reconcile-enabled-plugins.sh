#!/usr/bin/env bash
# reconcile-enabled-plugins.sh — reconcile enabledPlugins in settings.json to the lean floor while preserving settings.local.json overrides.
# Exit: 0 reconciled or unchanged or dry-run, 1 missing tool/template or JSON/write error, 2 usage or settings.local.json refused.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=plugin-ownership.sh
. "$SCRIPT_DIR/plugin-ownership.sh"

DRY_RUN=0
SCOPE="user"
SETTINGS=""
TEMPLATE="$REPO_ROOT/docs/setup/settings-template.json"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)   DRY_RUN=1; shift ;;
    --scope)     [[ $# -ge 2 ]] || { echo "ERROR: --scope requires a value" >&2; exit 2; }; SCOPE="$2"; shift 2 ;;
    --settings)  [[ $# -ge 2 ]] || { echo "ERROR: --settings requires a value" >&2; exit 2; }; SETTINGS="$2"; shift 2 ;;
    --template)  [[ $# -ge 2 ]] || { echo "ERROR: --template requires a value" >&2; exit 2; }; TEMPLATE="$2"; shift 2 ;;
    -h|--help)
      cat <<'EOF'
reconcile-enabled-plugins.sh — reconcile enabledPlugins in settings.json to the
lean floor while preserving settings.local.json overrides.

Usage:
  bash reconcile-enabled-plugins.sh [--dry-run] [--scope user|project]
                                    [--settings PATH] [--template PATH]

Options:
  --dry-run        Print the plan (what would flip) without writing.
  --scope SCOPE    Resolve the default settings file: user (~/.claude,
                   default) or project (./.claude/settings.json). Only the user
                   file is ever changed: for a project the script reports
                   the plugin set and leaves it alone. There is no
                   `local` scope: settings.local.json is the protected override
                   input and is refused as a target.
  --settings PATH  Target settings file directly (overrides --scope).
  --template PATH  Override the template (default: repo settings-template.json).
  -h, --help       Show this help and exit.

Environment:
  CLAUDE_CONFIG_DIR  Claude config directory for user scope (default: ~/.claude).

Exit codes:
  0  reconciled, unchanged, dry-run, missing settings file, or user plugin set
     not recorded
  1  missing jq/template, invalid JSON, non-boolean enabledPlugins, or write error
  2  usage error or refusal to target settings.local.json
EOF
      exit 0 ;;
    *) echo "reconcile-enabled-plugins: unknown flag: $1" >&2; exit 2 ;;
  esac
done

case "$SCOPE" in
  user|project) ;;
  *) echo "reconcile-enabled-plugins: invalid --scope: $SCOPE (expected user|project)" >&2; exit 2 ;;
esac

if [[ -z "$SETTINGS" ]]; then
  case "$SCOPE" in
    user)    SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" ;;
    project) SETTINGS="$PWD/.claude/settings.json" ;;
  esac
fi

SETTINGS_BASENAME_LC="$(basename "$SETTINGS" | tr '[:upper:]' '[:lower:]')"
if [[ "$SETTINGS_BASENAME_LC" == "settings.local.json" ]]; then
  echo "reconcile-enabled-plugins: refusing to target settings.local.json — it is the protected override input, not a reconcile target" >&2
  exit 2
fi

command -v jq >/dev/null 2>&1 || { echo "reconcile-enabled-plugins: jq required" >&2; exit 1; }
[[ -f "$TEMPLATE" ]] || { echo "reconcile-enabled-plugins: template not found: $TEMPLATE" >&2; exit 1; }
jq -e . "$TEMPLATE" >/dev/null 2>&1 || { echo "reconcile-enabled-plugins: template is not valid JSON: $TEMPLATE" >&2; exit 1; }

enabled_plugins_of() {
  local file="$1" label="$2" t bad
  t="$(jq -r '.enabledPlugins | type' "$file" 2>/dev/null)"
  case "$t" in
    null) echo '{}' ;;
    object)
      bad="$(jq -r '.enabledPlugins | to_entries[] | select((.value | type) != "boolean") | .key' "$file" 2>/dev/null | head -1)"
      if [ -n "$bad" ]; then
        echo "reconcile-enabled-plugins: $label ($file) enabledPlugins[\"$bad\"] is not a boolean — refusing" >&2; return 1
      fi
      jq -c '.enabledPlugins' "$file" ;;
    *) echo "reconcile-enabled-plugins: $label ($file) has a non-object enabledPlugins (type: $t) — refusing" >&2; return 1 ;;
  esac
}

TMPL_EP=$(enabled_plugins_of "$TEMPLATE" "template") || exit 1
if [[ "$TMPL_EP" == "{}" ]]; then
  echo "reconcile-enabled-plugins: template has no enabledPlugins — refusing to blank the live set" >&2
  exit 1
fi

USER_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
OWNERSHIP=""
if [[ "$SCOPE" == user ]] && { [[ "$SETTINGS" == "$USER_FILE" ]] || [[ "$SETTINGS" -ef "$USER_FILE" ]]; }; then
  STATE_JS="$REPO_ROOT/scripts/himmelctl/lib/state.js"
  if command -v node >/dev/null 2>&1 && [[ -f "$STATE_JS" ]]; then
    while IFS= read -r dir; do
      [[ -n "$dir" ]] || continue
      if [[ -z "$OWNERSHIP" ]]; then
        OWNERSHIP=$(plugin_ownership_json user)
        RECORD_WHY=$(jq -r '.why' <<<"$OWNERSHIP" | tr -d '\r')
      fi
      files=()
      for f in "$dir/.claude/settings.json" "$dir/.claude/settings.local.json"; do
        [[ -f "$f" ]] && files+=("$f")
      done
      drift=""
      if [[ ${#files[@]} -gt 0 ]]; then
        drift=$(jq -rs --argjson t "$TMPL_EP" --argjson own "$OWNERSHIP" 'map(.enabledPlugins // {}) | add // {} | to_entries[] | select(.value == true and $t[.key] != true) | select(.key as $k | $own.owned | index($k) != null) | .key' "${files[@]}" | tr -d '\r') \
          || { echo "reconcile-enabled-plugins: cannot read the settings of $dir" >&2; continue; }
      fi
      if [[ -n "$RECORD_WHY" ]]; then
        echo "==> $dir: drift not checked: $RECORD_WHY"
      elif [[ -n "$drift" ]]; then
        echo "==> $dir: enabled beyond the lean floor: $(printf '%s' "$drift" | tr '\n' ' ')"
      else
        echo "==> $dir: no drift among the plugins this run may switch."
      fi
    done <<< "$(node "$STATE_JS" list-targets --json | jq -r '.[].path' | tr -d '\r')"
  fi
  if ! { command -v node >/dev/null 2>&1 && node "$STATE_JS" user-records claude-plugins-pluginSet; }; then
    echo "reconcile-enabled-plugins: claude-plugins-pluginSet is not recorded at user scope — $SETTINGS is not written."
    exit 0
  fi
fi

if [[ ! -f "$SETTINGS" ]]; then
  echo "reconcile-enabled-plugins: settings file not found ($SETTINGS) — nothing to reconcile."
  exit 0
fi
if ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
  echo "reconcile-enabled-plugins: $SETTINGS is not valid JSON — refusing to patch" >&2
  exit 1
fi

LOCAL_OVERRIDES="{}"
if [[ "$SETTINGS_BASENAME_LC" == "settings.json" ]]; then
  LOCAL_FILE="$(dirname "$SETTINGS")/settings.local.json"
  if [[ -f "$LOCAL_FILE" ]]; then
    if ! jq -e . "$LOCAL_FILE" >/dev/null 2>&1; then
      echo "reconcile-enabled-plugins: $LOCAL_FILE exists but is not valid JSON — refusing to reconcile (its overrides would be lost, disabling wanted plugins)" >&2
      exit 1
    fi
    LOCAL_OVERRIDES=$(enabled_plugins_of "$LOCAL_FILE" "settings.local.json") || exit 1
  fi
fi

LIVE_EP=$(enabled_plugins_of "$SETTINGS" "settings") || exit 1
if [[ "$SCOPE" == user ]] && { [[ "$SETTINGS" == "$USER_FILE" ]] || [[ "$SETTINGS" -ef "$USER_FILE" ]]; }; then
  OWNERSHIP=$(plugin_ownership_json user)
  RECORD_WHY=$(jq -r '.why' <<<"$OWNERSHIP" | tr -d '\r')
else
  OWNERSHIP='{"owned":[],"other":{}}'
  RECORD_WHY="it is not the user settings file, and the install record cannot tell projects apart"
fi
NEW_EP=$(jq -cn --argjson tmpl "$TMPL_EP" --argjson live "$LIVE_EP" --argjson local "$LOCAL_OVERRIDES" \
  --argjson own "$OWNERSHIP" --arg why "$RECORD_WHY" '
  if $why != "" then $live
  else $live + ($live
    | with_entries(select(.key as $k | $own.owned | index($k) != null))
    | with_entries(.value = ($tmpl[.key] == true))) + $local
  end
')

DISABLED=$(jq -rn --argjson b "$LIVE_EP" --argjson a "$NEW_EP" '
  $a | to_entries[] | select(.value == false) | select(($b[.key]) == true) | .key
' | tr -d '\r')
ENABLED=$(jq -rn --argjson b "$LIVE_EP" --argjson a "$NEW_EP" '
  $a | to_entries[] | select(.value == true) | select(($b[.key]) != true) | .key
' | tr -d '\r')
LEFT=$(jq -rn --argjson tmpl "$TMPL_EP" --argjson live "$LIVE_EP" --argjson local "$LOCAL_OVERRIDES" \
  --argjson own "$OWNERSHIP" --arg why "$RECORD_WHY" '
  $live | to_entries[] | .key as $k
  | select(.value != ($tmpl[$k] == true))
  | select($why != "" or ((($local | has($k)) | not) and ($own.owned | index($k)) == null))
  | "\($k) (\(if .value then "on" else "off" end)): " + (if $why != "" then "the install record cannot be used here" else ($own.other[$k] // "no line in the install record") end)
' | tr -d '\r')
KEPT=$(jq -rn --argjson a "$NEW_EP" '[ $a | to_entries[] | select(.value == true) | .key ] | length')

echo "==> plugin-set reconcile ($SETTINGS)"
if [[ -n "$RECORD_WHY" ]]; then
  echo "    nothing is changed: $RECORD_WHY"
fi
echo "    lean floor: $KEPT plugin(s) enabled in this file."
if [[ -n "$DISABLED" ]]; then
  echo "    switching OFF (installed by himmel, not wanted by its list, or by settings.local.json):"
  while IFS= read -r k; do [[ -n "$k" ]] && echo "      - $k"; done <<< "$DISABLED"
  echo "      one you switched on by hand cannot be told apart; \"<plugin>\": true in settings.local.json keeps it on."
fi
if [[ -n "$ENABLED" ]]; then
  echo "    switching ON (wanted by himmel's list or by settings.local.json):"
  while IFS= read -r k; do [[ -n "$k" ]] && echo "      + $k"; done <<< "$ENABLED"
  echo "      one you switched off by hand cannot be told apart; \"<plugin>\": false in settings.local.json keeps it off."
fi
if [[ -z "$DISABLED$ENABLED$RECORD_WHY" ]]; then
  echo "    no drift among the plugins this run may switch."
fi
if [[ -n "$LEFT" ]]; then
  echo "    left alone:"
  while IFS= read -r k; do [[ -n "$k" ]] && echo "      = $k"; done <<< "$LEFT"
fi

if [[ "$(jq -n --argjson a "$LIVE_EP" --argjson b "$NEW_EP" '$a == $b')" == "true" ]]; then
  echo "    settings unchanged."
  exit 0
fi

if [[ $DRY_RUN -eq 1 ]]; then
  echo "    DRY: would write reconciled enabledPlugins to $SETTINGS"
  exit 0
fi

TMP="$(mktemp "$SETTINGS.reconcile.XXXXXX")" || {
  echo "reconcile-enabled-plugins: mktemp failed — $SETTINGS left unchanged" >&2
  exit 1
}
cp -p "$SETTINGS" "$TMP" 2>/dev/null || cp "$SETTINGS" "$TMP" || {
  rm -f "$TMP"
  echo "reconcile-enabled-plugins: cp failed — $SETTINGS left unchanged" >&2
  exit 1
}
if jq --argjson ep "$NEW_EP" '.enabledPlugins = $ep' "$SETTINGS" > "$TMP"; then
  # prim-ok: the temp is a cp -p copy of the target, so the replace keeps its mode; atomic_write would reset it to 0600
  mv "$TMP" "$SETTINGS"
  echo "    reconciled: enabledPlugins written to $SETTINGS"
else
  rm -f "$TMP"
  echo "reconcile-enabled-plugins: jq patch failed — $SETTINGS left unchanged" >&2
  exit 1
fi
