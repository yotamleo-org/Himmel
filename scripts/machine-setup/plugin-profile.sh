#!/usr/bin/env bash
# plugin-profile — move a plugin between the ALWAYS and ON-DEMAND tiers of the
# himmel lean profile.
#
# WHY this exists: docs/setup/settings-template.json declares two tiers. The
# ALWAYS tier (`enabledPlugins` entries flagged `true`) is installed AND enabled
# on every machine. The ON-DEMAND tier (keys of `onDemandPlugins`, each also
# present in `enabledPlugins` as `false`) is INSTALLED but left DISABLED, so a
# session starts lean and the capability is still one command away. Reaching an
# on-demand plugin used to mean a manual `/plugin` toggle or — worse — a hand
# edit of a live settings.json, which is hook-blocked (block-edit-live-settings)
# precisely because a hand edit drifts from the template silently.
#
# This script is the ONLY sanctioned writer for that flip, via `claude plugin
# enable|disable`: `--scope local` in a given project, else `--scope user` while
# the plugin set is recorded there, else exit 2. It never writes settings.json.
#
# Cadences do NOT use this script: an unattended worker that needs an on-demand
# plugin force-enables it per run via a settings fragment
# (scripts/luna/pipeline-cadence.sh) so the machine's own profile
# stays lean between runs.
#
# Usage:
#   bash plugin-profile.sh list [--json]
#   bash plugin-profile.sh lean
#   bash plugin-profile.sh full
#   bash plugin-profile.sh enable  <spec>
#   bash plugin-profile.sh disable <spec>
#
# Verbs:
#   list              Print both tiers with each plugin's LIVE enabled/disabled
#                     state, and the `neededBy` line for every on-demand entry.
#   lean              Disable every on-demand plugin that is currently enabled.
#   full              Enable every installed on-demand plugin at user scope.
#   enable  <spec>    Enable one plugin at user scope.
#   disable <spec>    Disable one plugin at user scope.
#
# <spec> takes the full `plugin@marketplace` form, or a bare plugin name when
# that name is unambiguous across the template's two tiers.
#
# Flags:
#   --dry-run         Print the `claude plugin …` commands instead of running.
#   --json            `list` only: emit the tier table as JSON.
#   --template PATH   Override the template (default: repo settings-template.json).
#
# Exit codes:
#   0  the requested state was reached (including a no-op — already there)
#   1  a `claude plugin` call failed, or the live state could not be read, or a
#      write exited 0 but the post-write re-read of `claude plugin list` did not
#      show the requested USER-scope state (or could not be re-read); also the
#      bulk aggregate — lean/full: any per-plugin write refused (floor) or failed
#   2  usage error (unknown verb/flag, unknown or ambiguous <spec>), or a
#      single disable <spec> refused by the floor
#
# Bulk vs single: `lean`/`full` attempt every target and report "requested state
# not fully reached" as 1; a single `disable <spec>` is refused before any attempt
# and reports 2. Floor protection is identical either way: a floor plugin is never
# disabled and no write is issued for it.
#
# Post-write verification: after each `claude plugin enable|disable` the script
# re-reads `claude plugin list` and checks the USER-scope stanza only. It never
# reads project/local state as user state, so "user scope changed" is a verified
# claim about user scope alone; project/local settings may still override the
# effective state. --dry-run performs no write and no re-read.
#
# Pure bash + jq, bash 3.2-safe (no associative arrays, no mapfile).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

TEMPLATE="$REPO_ROOT/docs/setup/settings-template.json"
DRY_RUN=0
JSON=0
VERB=""
SPEC=""

FLOOR="handover@himmel himmel-ops@himmel qmd@himmel"

usage() { sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'; }

while [ $# -gt 0 ]; do
  case "$1" in
    list|lean|full|enable|disable)
      if [ -n "$VERB" ]; then
        echo "plugin-profile: one verb at a time — saw '$VERB' and '$1'" >&2; exit 2
      fi
      VERB="$1"; shift ;;
    --dry-run)  DRY_RUN=1; shift ;;
    --json)     JSON=1; shift ;;
    --template) TEMPLATE="${2:-}"; [ -n "$TEMPLATE" ] || { echo "plugin-profile: --template needs a path" >&2; exit 2; }; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    -*)         echo "plugin-profile: unknown flag: $1" >&2; exit 2 ;;
    *)
      if [ -z "$VERB" ]; then echo "plugin-profile: unknown verb: $1" >&2; exit 2; fi
      if [ -n "$SPEC" ]; then echo "plugin-profile: one <spec> at a time — saw '$SPEC' and '$1'" >&2; exit 2; fi
      SPEC="$1"; shift ;;
  esac
done

[ -n "$VERB" ] || { usage; exit 2; }

case "$VERB" in
  enable|disable) [ -n "$SPEC" ] || { echo "plugin-profile: $VERB needs a <spec>" >&2; exit 2; } ;;
  *)              [ -z "$SPEC" ] || { echo "plugin-profile: $VERB takes no <spec> (got '$SPEC')" >&2; exit 2; } ;;
esac
[ "$JSON" -eq 1 ] && [ "$VERB" != "list" ] && { echo "plugin-profile: --json is only valid for 'list'" >&2; exit 2; }

command -v jq     >/dev/null 2>&1 || { echo "plugin-profile: jq required" >&2; exit 1; }
command -v claude >/dev/null 2>&1 || { echo "plugin-profile: claude CLI required on PATH" >&2; exit 1; }
[ -f "$TEMPLATE" ] || { echo "plugin-profile: template missing: $TEMPLATE" >&2; exit 1; }
jq -e . "$TEMPLATE" >/dev/null 2>&1 || { echo "plugin-profile: template is not valid JSON: $TEMPLATE" >&2; exit 1; }

ALWAYS_SPECS="$(jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$TEMPLATE" | tr -d '\r')"
ONDEMAND_SPECS="$(jq -r '(.onDemandPlugins // {}) | keys[]' "$TEMPLATE" | tr -d '\r')"

load_live() {
  LIVE_JSON="$(claude plugin list --json 2>/dev/null | tr -d '\r')" || LIVE_JSON=""
  if [ -n "$LIVE_JSON" ] && printf '%s\n' "$LIVE_JSON" | jq -e 'type == "array" and all(.[]; (.id | type) == "string" and (.scope | type) == "string" and (.enabled | type) == "boolean")' >/dev/null 2>&1; then
    if ! LIVE="$(printf '%s\n' "$LIVE_JSON" | jq -r --arg scope "$TARGET_SCOPE" --arg dir "$PROJECT_DIR" '
        [ .[] | select(.scope == "user") ] as $u
        | [ .[] | select($scope == "local" and .projectPath == $dir) ] as $p
        | if ($u | map(.id) | unique | length) != ($u | length) then error("duplicate user row")
          else reduce ($u + ($p | map(select(.scope == "project"))) + ($p | map(select(.scope == "local"))))[] as $r
                 ({}; .[$r.id] = (if $r.enabled then "enabled" else "disabled" end))
               | to_entries[] | "\(.key)\t\(.value)" end' | sort)"; then
      echo "plugin-profile: 'claude plugin list --json' returned an unrecognized response — cannot read live plugin state" >&2
      return 1
    fi
    return 0
  fi
  if ! LIVE_RAW="$(claude plugin list 2>&1)"; then
    echo "plugin-profile: 'claude plugin list' failed — cannot read live plugin state:" >&2
    printf '%s\n' "$LIVE_RAW" | sed 's/^/    /' >&2
    return 1
  fi
  LIVE_NORMALIZED="$(printf '%s\n' "$LIVE_RAW" | tr -d '\r')"
  EMPTY_LIST_RESPONSE="No plugins installed. Use \`claude plugin install\` to install a plugin."
  if [ "$LIVE_NORMALIZED" = "$EMPTY_LIST_RESPONSE" ]; then
    LIVE=""
  elif ! LIVE="$(printf '%s\n' "$LIVE_NORMALIZED" | awk -v target="$TARGET_SCOPE" '
    function invalid() { bad = 1; exit 1 }
    NR == 1 {
      if ($0 != "Installed plugins:") invalid()
      next
    }
    /^[[:space:]]*$/ {
      if (stage != 0) invalid()
      next
    }
    /^[[:space:]]*❯[[:space:]]+/ {
      if (stage != 0 || $0 !~ /^[[:space:]]*❯[[:space:]]+[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+[[:space:]]*$/) invalid()
      spec = $2
      scope = ""
      stage = 1
      count++
      next
    }
    /^[[:space:]]*Version:/ {
      if (stage != 1 || $0 !~ /^[[:space:]]*Version:[[:space:]]+[^[:space:]]+[[:space:]]*$/) invalid()
      stage = 2
      next
    }
    /^[[:space:]]*Scope:/ {
      if (stage != 2 || $0 !~ /^[[:space:]]*Scope:[[:space:]]+(user|project|local)[[:space:]]*$/) invalid()
      scope = $2
      stage = 3
      next
    }
    /^[[:space:]]*Status:/ {
      if (stage != 3 || $0 !~ /^[[:space:]]*Status:[[:space:]]+[^[:space:]]+[[:space:]]+(enabled|disabled)[[:space:]]*$/) invalid()
      if (scope == "user") {
        key = spec "\t" scope
        if (key in seen) invalid()
        seen[key] = 1
      }
      r = scope == "local" ? 3 : scope == "project" ? 2 : 1
      if ((scope == "user" || target == "local") && r >= rank[spec]) { rank[spec] = r; live[spec] = $3 }
      stage = 0
      next
    }
    { invalid() }
    END {
      if (bad || stage != 0 || count == 0) exit 1
      for (k in live) print k "\t" live[k]
    }
  ' | sort)"; then
    echo "plugin-profile: 'claude plugin list' returned an unrecognized response — cannot read live plugin state" >&2
    return 1
  fi
}

TARGET_SCOPE=user
PROJECT_DIR="$PWD"
STATE_JS="$REPO_ROOT/scripts/himmelctl/lib/state.js"
if [ "$VERB" != "list" ]; then
  command -v node >/dev/null 2>&1 || { echo "plugin-profile: node required" >&2; exit 1; }
  LISTED="$(node "$STATE_JS" list-targets --json --for "$PWD")" || { echo "plugin-profile: cannot read the given projects" >&2; exit 1; }
  N_LISTED="$(printf '%s' "$LISTED" | jq 'length')" || { echo "plugin-profile: cannot read the given projects" >&2; exit 1; }
  if [ "$N_LISTED" != "0" ]; then
    TARGET_SCOPE=local
    PROJECT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
    PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd -P)"
    cd "$PROJECT_DIR"
  elif ! node "$STATE_JS" user-records claude-plugins-pluginSet; then
    echo "plugin-profile: $PWD is not a given scope, and the plugin set is no longer recorded at user scope." >&2
    exit 2
  fi
fi
load_live || exit 1

settings_state() {
  for _f in "$PROJECT_DIR/.claude/settings.local.json" "$PROJECT_DIR/.claude/settings.json"; do
    [ -f "$_f" ] || continue
    _v="$(jq -r --arg k "$1" '.enabledPlugins[$k] | if . == true then "enabled" elif . == false then "disabled" else empty end' "$_f" | tr -d '\r')"
    if [ -n "$_v" ]; then printf '%s' "$_v"; return 0; fi
  done
  return 1
}

live_state() {
  _s="$(printf '%s\n' "$LIVE" | awk -F'\t' -v k="$1" '$1 == k { print $2; exit }')"
  [ -n "$_s" ] || { printf 'absent'; return 0; }
  if [ "$TARGET_SCOPE" = local ] && settings_state "$1"; then return 0; fi
  printf '%s' "$_s"
}

in_list() {
  case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

resolve_spec() {
  _want="$1"
  case "$_want" in
    *@*) printf '%s' "$_want"; return 0 ;;
  esac
  _hits="$(printf '%s\n%s\n' "$ALWAYS_SPECS" "$ONDEMAND_SPECS" \
    | grep -v '^$' | awk -F'@' -v n="$_want" '$1 == n' | sort -u)"
  _n="$(printf '%s' "$_hits" | grep -c . || true)"
  if [ "$_n" -eq 0 ]; then
    echo "plugin-profile: '$_want' is in neither tier of $TEMPLATE." >&2
    echo "  Run 'plugin-profile.sh list' to see both tiers, or pass the full plugin@marketplace spec." >&2
    return 2
  fi
  if [ "$_n" -gt 1 ]; then
    echo "plugin-profile: '$_want' is ambiguous — pass the full plugin@marketplace spec. Candidates:" >&2
    printf '%s\n' "$_hits" | sed 's/^/    /' >&2
    return 2
  fi
  printf '%s' "$_hits"
}

apply() {
  if [ "$1" = "disable" ] && in_list "$2" "$FLOOR"; then
    echo "plugin-profile: refusing to disable $2 — it is harness-operational (floor)." >&2
    echo "  The floor is $FLOOR; disabling one breaks the session running this command." >&2
    return 1
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: claude plugin $1 $2 --scope $TARGET_SCOPE"
    return 0
  fi
  if ! _out="$(claude plugin "$1" "$2" --scope "$TARGET_SCOPE" 2>&1)"; then
    echo "plugin-profile: 'claude plugin $1 $2 --scope $TARGET_SCOPE' failed:" >&2
    printf '%s\n' "$_out" | sed 's/^/    /' >&2
    return 1
  fi
  _wst="enabled"; [ "$1" = "disable" ] && _wst="disabled"
  if ! load_live; then
    echo "plugin-profile: 'claude plugin $1 $2 --scope $TARGET_SCOPE' exited 0 but could not verify the change: 'claude plugin list' could not be re-read; $TARGET_SCOPE-scope state of $2 is unknown." >&2
    return 1
  fi
  _got="$(live_state "$2")"
  if [ "$_got" != "$_wst" ]; then
    echo "plugin-profile: 'claude plugin $1 $2 --scope $TARGET_SCOPE' exited 0 but $2 is still $_got at $TARGET_SCOPE scope (wanted $_wst)." >&2
    return 1
  fi
  echo "  $TARGET_SCOPE scope changed: $1 $2 (re-read: $_got); project/local settings may override effective state"
}

if [ "$VERB" = "list" ]; then
  if [ "$JSON" -eq 1 ]; then
    printf '%s\n' "$LIVE" | jq -R -s --slurpfile t "$TEMPLATE" '
      ( split("\n") | map(select(length > 0) | split("\t")) | map({key: .[0], value: .[1]}) | from_entries ) as $live
      | $t[0] as $tmpl
      | {
          always: [ ($tmpl.enabledPlugins // {}) | to_entries[] | select(.value == true)
                    | { spec: .key, state: ($live[.key] // "absent") } ],
          onDemand: [ ($tmpl.onDemandPlugins // {}) | to_entries[]
                      | { spec: .key, state: ($live[.key] // "absent"), neededBy: (.value.neededBy // null) } ],
          connectors: [ ($tmpl.onDemandConnectors // {}) | to_entries[]
                        | { name: .key, neededBy: (.value.neededBy // null), enableVia: (.value.enableVia // null) } ]
        }'
    exit 0
  fi
  echo "──── ALWAYS tier (installed + enabled on every himmel machine) ────"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    printf '  [%s] %s\n' "$(live_state "$s")" "$s"
  done <<EOF
$ALWAYS_SPECS
EOF
  echo
  echo "──── ON-DEMAND tier (installed, disabled — enable when you need it) ────"
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    printf '  [%s] %s\n' "$(live_state "$s")" "$s"
    printf '        needed by: %s\n' "$(jq -r --arg k "$s" '(.onDemandPlugins[$k].neededBy // "(unrecorded)")' "$TEMPLATE" | tr -d '\r')"
  done <<EOF
$ONDEMAND_SPECS
EOF
  echo
  echo "  enable one:  bash scripts/machine-setup/plugin-profile.sh enable <spec>"
  echo "  back to lean: bash scripts/machine-setup/plugin-profile.sh lean"
  CONNECTORS="$(jq -r '(.onDemandConnectors // {}) | keys[]' "$TEMPLATE" | tr -d '\r')"
  if [ -n "$CONNECTORS" ]; then
    echo
    echo "──── On-demand CONNECTORS (himmel does not install these) ────"
    printf '%s\n' "$CONNECTORS" | grep -v '^$' | while IFS= read -r c; do
      printf '  %s\n        needed by: %s\n        enable via: %s\n' "$c" \
        "$(jq -r --arg k "$c" '(.onDemandConnectors[$k].neededBy // "(unrecorded)")' "$TEMPLATE" | tr -d '\r')" \
        "$(jq -r --arg k "$c" '(.onDemandConnectors[$k].enableVia // "(unrecorded)")' "$TEMPLATE" | tr -d '\r')"
    done
  fi
  exit 0
fi

if [ "$VERB" = "lean" ] || [ "$VERB" = "full" ]; then
  [ "$VERB" = "lean" ] && WANT="disabled" || WANT="enabled"
  [ "$VERB" = "lean" ] && ACT="disable"   || ACT="enable"
  echo "──── $VERB: bringing installed on-demand plugins to '$WANT' (user scope) ────"
  installed=0
  touched=0
  rc=0
  while IFS= read -r s; do
    [ -z "$s" ] && continue
    st="$(live_state "$s")"
    if [ "$st" = "absent" ]; then
      echo "  skip: $s (not installed at user scope — run install-plugins.sh)"
      continue
    fi
    installed=$((installed + 1))
    if [ "$st" = "$WANT" ]; then continue; fi
    apply "$ACT" "$s" || rc=1
    touched=$((touched + 1))
  done <<EOF
$ONDEMAND_SPECS
EOF
  if [ "$installed" -eq 0 ]; then
    echo "  (no on-demand plugins installed at user scope — nothing to change; project/local installs are outside this user-scope toggle)"
  elif [ "$touched" -eq 0 ]; then
    echo "  (installed on-demand plugins at user scope already $VERB — nothing to change; project/local settings may override effective state)"
  fi
  exit "$rc"
fi

RESOLVED="$(resolve_spec "$SPEC")" || exit 2

if [ "$VERB" = "disable" ] && in_list "$RESOLVED" "$FLOOR"; then
  echo "plugin-profile: refusing to disable $RESOLVED — it is harness-operational (floor)." >&2
  echo "  The floor is $FLOOR; disabling one breaks the session running this command." >&2
  exit 2
fi

STATE="$(live_state "$RESOLVED")"
if [ "$STATE" = "absent" ]; then
  _where="at user scope"; [ "$TARGET_SCOPE" = local ] && _where="at user scope or in this project"
  echo "plugin-profile: $RESOLVED is not installed $_where." >&2
  echo "  Install it first: bash scripts/machine-setup/install-plugins.sh --scope user" >&2
  exit 1
fi

WANT="disabled"; [ "$VERB" = "enable" ] && WANT="enabled"
if [ "$STATE" = "$WANT" ]; then
  echo "  $TARGET_SCOPE scope already $WANT: $RESOLVED; project/local settings may override effective state"
  exit 0
fi

apply "$VERB" "$RESOLVED"

if [ "$VERB" = "enable" ] && in_list "$RESOLVED" "$(printf '%s' "$ONDEMAND_SPECS" | tr '\n' ' ')"; then
  echo "  note: this is an ON-DEMAND plugin. An opt-in reconcile"
  echo "        (HIMMEL_RECONCILE_PLUGINS=1, e.g. via /himmel-ops:himmel-update) writes the template"
  echo "        map verbatim and will turn it back off. To keep it on permanently on THIS"
  echo "        machine, record \"$RESOLVED\": true in ~/.claude/settings.local.json as"
  echo "        reconciliation input. The next opt-in reconcile copies it into settings.json;"
  echo "        the user sibling is not a Claude Code runtime settings layer."
fi
