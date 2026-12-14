#!/usr/bin/env bash
# reconcile-enabled-plugins.sh — enforce the lean plugin floor.
#
# WHY this exists: the lean plugin profile was ADDITIVE-ONLY —
# install-plugins installs the template's `true`-flagged plugins but never
# writes the `false` ones, so nothing is ever subtractive. Once a plugin is
# enabled (a manual /plugin toggle, an older template, himmelctl full-set, a
# "turn it back on" doc step) it stays enabled forever, and /himmel-ops:himmel-update
# re-syncs + reports but never reconciles the live enabled-set DOWN to the
# template floor. Result: drift-back after every update (~44 plugins, ~10%
# context spent at session start).
#
# This is the plugin analog of `--strict-mcp-config`: it makes the template the
# authoritative floor and reconciles the live settings.json down to it.
#
# WHITELIST model: only plugins the template flags `true` survive. Every other
# spec — template `false` entries AND any live-enabled spec absent from the
# template (a future/unknown plugin that shipped enabled) — is forced `false`.
# The template's own true/false map is written verbatim, then unknown live
# specs are appended as false.
#
# settings.local.json is NEVER touched: Claude Code layers it OVER settings.json,
# so a per-machine `"<plugin>": true` there wins and is the intended escape hatch
# for a plugin you want on ONE machine (mirrors the operator's github:false).
#
# Idempotent + best-effort: re-running yields the same map; a missing/!JSON
# template or settings file is reported and skipped (exit non-zero standalone so
# a broken file is loud; himmel-update wraps this call non-fatally).
#
# Usage:
#   bash reconcile-enabled-plugins.sh [--dry-run] [--scope user|project]
#                                     [--settings PATH] [--template PATH]
#
#   --dry-run        Print the plan (what would flip) without writing.
#   --scope SCOPE    Resolve the default settings file: user (~/.claude,
#                    default) or project (./.claude/settings.json). NOTE: there
#                    is deliberately no `local` scope — settings.local.json is
#                    the protected OVERRIDE INPUT (it wins over the floor), never
#                    a reconcile TARGET; reconciling it would rewrite the
#                    operator's overrides down to the floor, destroying them.
#   --settings PATH  Target settings file directly (overrides --scope; used by
#                    himmel-update and the hermetic tests).
#   --template PATH  Override the template (default: repo settings-template.json).
#
# Pure bash + jq, matching install-plugins.sh.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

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
    -h|--help)   sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'; exit 0 ;;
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
if [[ "$SCOPE" == user ]] && { [[ "$SETTINGS" == "$USER_FILE" ]] || [[ "$SETTINGS" -ef "$USER_FILE" ]]; }; then
  STATE_JS="$REPO_ROOT/scripts/himmelctl/lib/state.js"
  if command -v node >/dev/null 2>&1 && [[ -f "$STATE_JS" ]]; then
    while IFS= read -r dir; do
      [[ -n "$dir" ]] || continue
      files=()
      for f in "$dir/.claude/settings.json" "$dir/.claude/settings.local.json"; do
        [[ -f "$f" ]] && files+=("$f")
      done
      drift=""
      if [[ ${#files[@]} -gt 0 ]]; then
        drift=$(jq -rs --argjson t "$TMPL_EP" 'map(.enabledPlugins // {}) | add // {} | to_entries[] | select(.value == true and $t[.key] != true) | .key' "${files[@]}" | tr -d '\r') \
          || { echo "reconcile-enabled-plugins: cannot read the settings of $dir" >&2; continue; }
      fi
      if [[ -n "$drift" ]]; then
        echo "==> $dir: enabled beyond the lean floor: $(printf '%s' "$drift" | tr '\n' ' ')"
      else
        echo "==> $dir: no drift."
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
NEW_EP=$(jq -cn --argjson tmpl "$TMPL_EP" --argjson live "$LIVE_EP" --argjson local "$LOCAL_OVERRIDES" '
  ($live | to_entries | map(. as $e | select(($tmpl | has($e.key)) | not) | {key: $e.key, value: false}) | from_entries) as $unknown
  | ($unknown + $tmpl + $local)
')

DISABLED=$(jq -rn --argjson b "$LIVE_EP" --argjson a "$NEW_EP" '
  [ $a | to_entries[] | select(.value == false) | select(($b[.key]) == true) | .key ] | .[]
' || true)
KEPT=$(jq -rn --argjson a "$NEW_EP" '[ $a | to_entries[] | select(.value == true) | .key ] | length')

echo "==> plugin-set reconcile ($SETTINGS)"
echo "    lean floor: $KEPT plugin(s) enabled."
if [[ -n "$DISABLED" ]]; then
  echo "    forcing OFF (drift cleared):"
  while IFS= read -r k; do [[ -n "$k" ]] && echo "      - $k"; done <<< "$DISABLED"
else
  echo "    no drift — already at the lean floor."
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
