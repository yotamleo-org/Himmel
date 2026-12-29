#!/usr/bin/env bash
# install-himmel-codex.sh
#
# Provision himmel under the Codex CLI by managing user-global plugin state in
# ~/.codex/config.toml the SAME way scripts/hermes/install-himmel-profile.sh
# provisions the hermes side. This is the codex-CLI half of the split:
#   hermes side : scripts/hermes/install-himmel-profile.{sh,ps1}  (CR/model profile)
#   codex side  : scripts/codex/install-himmel-codex.{sh,ps1}     (this file)
#
# It drives the `codex` CLI, so Codex owns the config writes (trust hashes, MCP
# secrets, long-path marketplace sources); the one line `codex mcp add` cannot set,
# http_headers_helper in the qmd entry, is written here. Idempotent: it only adds
# the himmel marketplace when absent and enables the himmel plugin set. The
# removals are upstream's qmd@qmd plugin + marketplace, replaced by an MCP entry for
# the shared qmd daemon (token read by the helper at connect, never in config), and
# the claude-obsidian-marketplace entry once no plugin uses it.
#
#   install-himmel-codex.sh                 # register marketplace + enable default set
#   install-himmel-codex.sh --all           # also enable luna-correlate
#   install-himmel-codex.sh --plugins=himmel-ops,handover
#   install-himmel-codex.sh --dry-run       # report intended changes, mutate nothing
#
# The default plugin set comes from himmel-plugin-set.conf, shared with startup-health.
# Env overrides: CODEX_BIN (codex CLI path).
set -euo pipefail

DRY_RUN=0
ALL=0
PLUGINS_OVERRIDE=""

for arg in "$@"; do
  case "$arg" in
    --dry-run)        DRY_RUN=1 ;;
    --all)            ALL=1 ;;
    --plugins=*)      PLUGINS_OVERRIDE="${arg#*=}" ;;
    -h|--help)        sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ERR: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MARKET_PATH="$REPO_ROOT/marketplace"

# shellcheck source=scripts/lib/claude-version.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/claude-version.sh"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh"
# shellcheck source=../lib/codex-qmd-signin.sh
. "$REPO_ROOT/scripts/lib/codex-qmd-signin.sh"
# shellcheck source=../lib/plugin-cache-drift.sh
. "$REPO_ROOT/scripts/lib/plugin-cache-drift.sh"

PLUGIN_SET_FILE="$SCRIPT_DIR/himmel-plugin-set.conf"
plugin_set_field() { tr -d '\r' < "$PLUGIN_SET_FILE" | awk -F': *' -v k="$1" '$1==k{print $2; exit}'; }
[ -r "$PLUGIN_SET_FILE" ] || { echo "ERR: plugin set file not found at $PLUGIN_SET_FILE" >&2; exit 1; }
MARKET="$(plugin_set_field marketplace)"
[ -n "$MARKET" ] || { echo "ERR: no 'marketplace:' in $PLUGIN_SET_FILE" >&2; exit 1; }

resolve_codex() {
  if [ -n "${CODEX_BIN:-}" ]; then
    [ -x "$CODEX_BIN" ] && { echo "$CODEX_BIN"; return 0; }
    return 1
  fi
  command -v codex 2>/dev/null && return 0
  return 1
}
CODEX="$(resolve_codex)" || { echo "ERR: codex CLI not found (set CODEX_BIN, or install Codex)" >&2; exit 1; }

[ -d "$MARKET_PATH" ] || { echo "ERR: himmel marketplace dir not found at $MARKET_PATH" >&2; exit 1; }

if [ -n "$PLUGINS_OVERRIDE" ]; then
  PLUGINS="$(printf '%s' "$PLUGINS_OVERRIDE" | tr ',' ' ')"
else
  PLUGINS="$(plugin_set_field default)"
  [ -n "$PLUGINS" ] || { echo "ERR: no 'default:' plugin set in $PLUGIN_SET_FILE" >&2; exit 1; }
  [ "$ALL" = "1" ] && PLUGINS="$PLUGINS $(plugin_set_field all-extra)"
fi

echo "codex CLI   : $CODEX"
echo "marketplace : $MARKET ($MARKET_PATH)"
[ "$DRY_RUN" = "1" ] && echo "mode        : DRY-RUN (no changes will be made)"

changed=0

if "$CODEX" plugin marketplace list 2>/dev/null | awk -v n="$MARKET" '$1==n{f=1} END{exit f?0:1}'; then
  echo "UNCHANGED   : marketplace '$MARKET' already registered"
else
  if [ "$DRY_RUN" = "1" ]; then
    echo "WOULD ADD   : marketplace '$MARKET' -> $MARKET_PATH"
  else
    "$CODEX" plugin marketplace add "$MARKET_PATH" >/dev/null
    echo "CHANGED     : registered marketplace '$MARKET' -> $MARKET_PATH"
  fi
  changed=$((changed + 1))
fi

MANIFEST="$MARKET_PATH/.claude-plugin/marketplace.json"
HAVE_JQ=0
if ! command -v jq >/dev/null 2>&1; then
  echo "NOTE        : jq not found; skipping the Codex cache refresh and the plugin prune"
elif [ -f "$MANIFEST" ]; then
  HAVE_JQ=1
fi
CODEX_ROOT="${CODEX_HOME:-$HOME/.codex}"
CODEX_CACHE="$CODEX_ROOT/plugins/cache/$MARKET"

configured_plugins() {
  [ -f "$CODEX_ROOT/config.toml" ] || return 0
  python3 -I - "$CODEX_ROOT/config.toml" "$MARKET" <<'PY'
import re, sys
try:
    import tomllib
except ImportError:
    import tomli as tomllib

with open(sys.argv[1], "rb") as config:
    plugins = tomllib.load(config).get("plugins", {})
for key in plugins:
    if re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*@" + re.escape(sys.argv[2]), key):
        print(key)
PY
}

plugin_repo_dir() {
  local src
  src="$(jq -r --arg n "$1" '[.plugins[]? | select(.name == $n) | .source | select(type == "string")][0] // empty' "$MANIFEST" 2>/dev/null)" || src=""
  [ -n "$src" ] || src="./plugins/$1"
  printf '%s\n' "$MARKET_PATH/$src"
}

plugin_repo_version() {
  jq -r '.version // empty' "$(plugin_repo_dir "$1")/.claude-plugin/plugin.json" 2>/dev/null || true
}

copy_matches() {
  local out
  out="$(plugin_cache_drift "$(plugin_repo_dir "$1")" "$CODEX_CACHE/$1/$2")" && [ -z "$out" ]
}

equal_copy_differs() {
  case " $3 " in
    *" $2 "*) ! copy_matches "$1" "$2" ;;
    "  ") [ -z "$(ls -A "$CODEX_CACHE/$1" 2>/dev/null)" ] ;;
    *) return 1 ;;
  esac
}

plugin_cached_versions() {
  local d="$CODEX_CACHE/$1" v out=""
  [ -d "$d" ] || return 0
  for v in "$d"/*/; do
    v="${v%/}"; v="${v##*/}"
    case "$v" in ''|*[!0-9.]*|.*) continue ;; esac
    out="$out $v"
  done
  printf '%s\n' "${out# }"
}

codex_runs() {
  local rc=0
  pgrep -x codex >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 1 ]
}

drop_old_versions() {
  local v
  ! codex_runs || return 0
  for v in $(plugin_cached_versions "$1"); do
    if claude_version_lt "$v" "$2"; then rm -rf "${CODEX_CACHE:?}/$1/$v"; fi
  done
}

refresh_plugin() {
  local p="$1" want="$2" have="$3" kept v rc=0
  mkdir -p "$CODEX_ROOT/plugins"
  kept="$(TMPDIR="$CODEX_ROOT/plugins" tmpdir)" || return 1
  for v in $have; do cp -Rp "$CODEX_CACHE/$p/$v" "$kept/$v" || rc=1; done
  [ "$rc" -ne 0 ] || "$CODEX" plugin add "$p@$MARKET" >/dev/null || rc=1
  for v in $have; do
    if [ -d "$kept/$v" ] && [ ! -e "$CODEX_CACHE/$p/$v" ] && claude_version_lt "$v" "$want"; then
      mkdir -p "$CODEX_CACHE/$p" && mv "$kept/$v" "$CODEX_CACHE/$p/$v" || rc=1
    fi
  done
  rm -rf "$kept"
  return "$rc"
}

ops_floor_rc=0
chain_floor_check codex "$CODEX" || ops_floor_rc=$?
refused=0
same_number=0

plugin_list="$("$CODEX" plugin list 2>/dev/null || true)"
for p in $PLUGINS; do
  sel="$p@$MARKET"
  if [ "$p" = himmel-ops ] && [ "$ops_floor_rc" -ne 0 ]; then
    if printf '%s\n' "$plugin_list" | awk -v s="$sel" '$1==s && index($0,"installed"){f=1} END{exit f?0:1}'; then
      echo "KEPT        : $sel stays at its installed version. $(chain_floor_message codex)"
    else
      echo "ERR: $sel was not installed. $(chain_floor_message codex)" >&2
      refused=1
    fi
    continue
  fi
  if printf '%s\n' "$plugin_list" | awk -v s="$sel" '$1==s && index($0,"installed, enabled"){f=1} END{exit f?0:1}'; then
    want=""; have=""
    if [ "$HAVE_JQ" = "1" ]; then
      want="$(plugin_repo_version "$p")"
      have="$(plugin_cached_versions "$p")"
    fi
    if [ -n "$want" ] && [ -n "$have" ] && ! grep -qF " $want " <<< " $have "; then
      if [ "$DRY_RUN" = "1" ]; then
        echo "WOULD REFRESH: $sel (cached $have, repo $want)"
      else
        refresh_plugin "$p" "$want" "$have" || { echo "ERR: refreshing $sel failed — run: codex plugin add $sel" >&2; exit 1; }
        if ! grep -qF " $want " <<< " $(plugin_cached_versions "$p") "; then
          echo "ERR: $sel cache still lacks $want after re-add. Check the registered marketplace path." >&2
          exit 1
        fi
        drop_old_versions "$p" "$want"
        echo "CHANGED     : refreshed $sel (cached $have -> repo $want)"
      fi
      changed=$((changed + 1))
    elif [ -n "$want" ] && equal_copy_differs "$p" "$want" "$have"; then
      if [ "$DRY_RUN" = "1" ]; then
        echo "WOULD REFRESH: $sel (copy differs from the checkout at $want)"
      else
        refresh_plugin "$p" "$want" "$have" || { echo "ERR: refreshing $sel failed — run: codex plugin add $sel" >&2; exit 1; }
        if ! copy_matches "$p" "$want"; then
          echo "ERR: $sel copy still differs from the checkout at $want after re-add. Check the registered marketplace path." >&2
          exit 1
        fi
        drop_old_versions "$p" "$want"
        echo "CHANGED     : refreshed $sel (copy differed at $want)"
        [ "$same_number" = 1 ] || echo "NOTE        : open Codex threads must be restarted, and the plugin approved."
        same_number=1
      fi
      changed=$((changed + 1))
    else
      [ "$DRY_RUN" = 1 ] || [ -z "$want" ] || drop_old_versions "$p" "$want"
      echo "UNCHANGED   : $sel (installed, enabled)"
    fi
  else
    if [ "$DRY_RUN" = "1" ]; then
      echo "WOULD ADD   : $sel"
    else
      "$CODEX" plugin add "$sel" >/dev/null
      echo "CHANGED     : enabled $sel"
    fi
    changed=$((changed + 1))
  fi
done

if [ "$HAVE_JQ" = "1" ]; then
  if known="$(jq -ers --arg market "$MARKET" '
      select(length == 1) | .[0] | select(.name == $market)
      | .plugins | select(type == "array" and all(.[]; .name | type == "string" and test("^[A-Za-z0-9_][A-Za-z0-9_.-]*\\z")))
      | .[].name' "$MANIFEST" 2>/dev/null)"; then
    if ! configured="$(configured_plugins 2>/dev/null)"; then
      echo "WARN        : cannot read plugin keys from config.toml (python3 -I needs tomllib or a system installation of tomli). Pruning listed plugins only." >&2
      configured=""
    fi
    gone="$(printf '%s\n' "$plugin_list" "$configured" | awk -v m="@$MARKET" 'length($1) > length(m) && substr($1, length($1) - length(m) + 1) == m && !seen[$1]++ {print $1}' \
      | while IFS= read -r sel; do grep -qxF -- "${sel%@"$MARKET"}" <<< "$known" || echo "$sel"; done)"
    for sel in $gone; do
      if [ "$DRY_RUN" = "1" ]; then
        echo "WOULD REMOVE: plugin $sel (absent from the $MARKET marketplace)"
      else
        "$CODEX" plugin remove "$sel" >/dev/null
        echo "CHANGED     : removed plugin $sel (absent from the $MARKET marketplace)"
      fi
      changed=$((changed + 1))
    done
  else
    echo "WARN        : incomplete marketplace manifest. Skipping plugin removal." >&2
  fi
fi

QMD_URL="${QMD_MCP_URL:-http://localhost:8181/mcp}"
QMD_PLUGIN="qmd@qmd"
QMD_MARKET="qmd"
if printf '%s\n' "$plugin_list" | awk -v s="$QMD_PLUGIN" '$1==s{f=1} END{exit f?0:1}'; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "WOULD REMOVE: plugin $QMD_PLUGIN (upstream stdio qmd)"
  else
    "$CODEX" plugin remove "$QMD_PLUGIN" >/dev/null
    echo "CHANGED     : removed plugin $QMD_PLUGIN (upstream stdio qmd)"
  fi
  changed=$((changed + 1))
fi
if "$CODEX" plugin marketplace list 2>/dev/null | awk -v n="$QMD_MARKET" '$1==n{f=1} END{exit f?0:1}'; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "WOULD REMOVE: marketplace '$QMD_MARKET' (upstream tobi/qmd)"
  else
    "$CODEX" plugin marketplace remove "$QMD_MARKET" >/dev/null
    echo "CHANGED     : removed marketplace '$QMD_MARKET' (upstream tobi/qmd)"
  fi
  changed=$((changed + 1))
fi
QMD_HELPER="$REPO_ROOT/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh"
QMD_TOKEN_FILE="$(codex_qmd_token_file)"
CODEX_CONFIG="$CODEX_ROOT/config.toml"

qmd_have="$(codex_qmd_helper "$CODEX_CONFIG")"
qmd_have_file=""
case "$qmd_have" in *$'\n'*) qmd_have_file="${qmd_have#*$'\n'}" ;; esac
if [ -n "$qmd_have_file" ] && [ -z "${QMD_HTTP_AUTH_FILE:-${QMD_HTTP_TOKEN_FILE:-}}" ] \
  && [ "$QMD_TOKEN_FILE" = "$(codex_qmd_token_file_default)" ] && [ "$(codex_qmd_get "$CODEX_CONFIG" url)" = "$QMD_URL" ]; then
  QMD_TOKEN_FILE="$qmd_have_file"
fi

qmd_entry_is_set() {
  [ "$(codex_qmd_get "$CODEX_CONFIG" url)" = "$QMD_URL" ] || return 1
  [ "$(codex_qmd_get "$CODEX_CONFIG" enabled)" != false ] || return 1
  ! codex_qmd_keys "$CODEX_CONFIG" | grep -x bearer_token_env_var >/dev/null || return 1
  [ "${qmd_have%%$'\n'*}" = "$QMD_HELPER" ] || return 1
  [ "${qmd_have_file:-$(codex_qmd_token_file_default)}" = "$QMD_TOKEN_FILE" ]
}

set_qmd_helper() {
  local target="$CODEX_CONFIG" link new src at="" drop=""
  while [ -L "$target" ]; do
    link="$(readlink "$target")" || return 1
    case "$link" in /*) target="$link" ;; *) target="$(dirname "$target")/$link" ;; esac
  done
  new="$(mktemp "$target.himmel-XXXXXX")" || return 1
  src="$(mktemp "$target.himmel-XXXXXX")" || { rm -f "$new"; return 1; }
  if cp -p "$target" "$src"; then
    at="$(codex_qmd_parse "$src" | awk -F'\t' '$2=="table" && !n++ {print $1}')"
    drop="$(codex_qmd_parse "$src" | awk -F'\t' '
      (($2=="key" || $2=="more") && ($3=="bearer_token_env_var" || $3=="http_headers_helper")) || ($2=="key" && $3=="enabled" && $4=="false") {printf "%s ", $1}')"
  fi
  if [ -n "$at" ] && cp -p "$src" "$new" && awk -v line="http_headers_helper = '$1'" -v at="$at" -v drop=" $drop" '
      index(drop, " " NR " ") { next }
      { print }
      NR == at { print line }' "$src" > "$new" && cmp -s "$src" "$target" && mv "$new" "$target"; then
    rm -f "$src"
    return 0
  fi
  rm -f "$new" "$src"
  echo "ERR: could not set the headers helper on [mcp_servers.qmd] in $CODEX_CONFIG" >&2
  return 1
}

qmd_how="sign-in read from the token file when Codex connects"
qmd_other=0
if codex_qmd_parse "$CODEX_CONFIG" | awk -F'\t' '$2=="other"{f=1} END{exit !f}'; then
  qmd_other=1
  echo "WARN        : the qmd server in $CODEX_CONFIG is not written as a [mcp_servers.qmd] table; left as it is. Write it as that table and run this again."
elif qmd_entry_is_set; then
  echo "UNCHANGED   : mcp server qmd -> $QMD_URL"
else
  if [ "$DRY_RUN" = "1" ]; then
    echo "WOULD ADD   : mcp server qmd -> $QMD_URL ($qmd_how)"
  else
    command="$(codex_qmd_helper_command "$QMD_HELPER" "$QMD_TOKEN_FILE")" \
      || { echo "ERR: a quote, \$ or backslash in $QMD_HELPER or $QMD_TOKEN_FILE keeps it out of config.toml" >&2; exit 1; }
    if [ "$(codex_qmd_get "$CODEX_CONFIG" url)" != "$QMD_URL" ]; then
      if "$CODEX" mcp get qmd >/dev/null 2>&1; then "$CODEX" mcp remove qmd >/dev/null; fi
      "$CODEX" mcp add qmd --url "$QMD_URL" >/dev/null
    fi
    set_qmd_helper "$command"
    echo "CHANGED     : mcp server qmd -> $QMD_URL ($qmd_how)"
  fi
  changed=$((changed + 1))
fi

if [ "$qmd_other" = 0 ] && ! codex_qmd_can_sign "$QMD_HELPER" "$QMD_TOKEN_FILE"; then
  echo "WARN        : Codex cannot sign in to the qmd server: no usable token in $QMD_TOKEN_FILE (mode 600). Start a Claude Code session with the qmd plugin once, so that the qmd server writes that file, then run this installer again."
fi

OBS_MARKET="claude-obsidian-marketplace"
if "$CODEX" plugin marketplace list 2>/dev/null | awk -v n="$OBS_MARKET" '$1==n{f=1} END{exit f?0:1}'; then
  obs_plugins="$(printf '%s\n' "$plugin_list" | awk -v m="@$OBS_MARKET" 'length($1) > length(m) && substr($1, length($1) - length(m) + 1) == m {printf "%s ", $1}')"
  if [ -n "$obs_plugins" ]; then
    echo "WARN        : marketplace '$OBS_MARKET' can no longer update but still serves: ${obs_plugins% }"
    echo "              To drop it: $(for p in $obs_plugins; do printf 'codex plugin remove %s && ' "$p"; done)codex plugin marketplace remove $OBS_MARKET"
  else
    if [ "$DRY_RUN" = "1" ]; then
      echo "WOULD REMOVE: marketplace '$OBS_MARKET' (claude-obsidian is served @$MARKET)"
    else
      "$CODEX" plugin marketplace remove "$OBS_MARKET" >/dev/null
      echo "CHANGED     : removed marketplace '$OBS_MARKET' (claude-obsidian is served @$MARKET)"
    fi
    changed=$((changed + 1))
  fi
fi

echo ""
if [ "$DRY_RUN" = "1" ]; then
  echo "DRY-RUN: $changed change(s) would be made. Re-run without --dry-run to apply."
elif [ "$changed" -eq 0 ]; then
  echo "OK: himmel already provisioned under Codex (nothing to do)."
else
  echo "OK: himmel provisioned under Codex ($changed change(s))."
  echo "    Restart Codex so the newly-enabled plugins load; new project hooks are"
  echo "    trust-hashed on first use (interactive Codex prompts once)."
fi

HIMMEL_PATH="$REPO_ROOT" bash "$SCRIPT_DIR/../machine-setup/codex-floor-advisory.sh" || echo "WARN        : Codex floor report failed; the install itself is done"
exit "$refused"
