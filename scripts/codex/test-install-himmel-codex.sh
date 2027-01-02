#!/usr/bin/env bash
# Hermetic tests for install-himmel-codex.sh.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER="$SCRIPT_DIR/install-himmel-codex.sh"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }
assert_log_has()  { if grep -qF -e "$2" "$1"; then pass "$3"; else fail "$3 (missing '$2' in call-log)"; fi; }
assert_log_lacks(){ if grep -qF -e "$2" "$1"; then fail "$3 (unexpected '$2' in call-log)"; else pass "$3"; fi; }
assert_count()    { local n; n="$(grep -cF -e "$2" "$1" || true)"; if [ "$n" = "$3" ]; then pass "$4"; else fail "$4 (count '$2' = $n, want $3)"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_CODEX_FLOOR_DIR="$TMP/nofloor"
export HOME="$TMP/home"
mkdir -p "$HOME"
unset QMD_HTTP_AUTH_FILE QMD_HTTP_TOKEN_FILE XDG_CONFIG_HOME

STUB="$TMP/codex-stub.sh"
cat > "$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
set -euo pipefail
S="${CODEX_STUB_STATE:?CODEX_STUB_STATE unset}"
log() { echo "$*" >> "$S/calls.log"; }
if [ "${1:-}" = "--version" ]; then echo "codex-cli ${CODEX_STUB_VERSION-0.173.0}"; exit 0; fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "list" ]; then
  echo "MARKETPLACE                  ROOT"
  if [ -f "$S/marketplaces.txt" ]; then
    while IFS= read -r m; do [ -n "$m" ] && printf '%-28s %s\n' "$m" "/fake/$m"; done < "$S/marketplaces.txt"
  fi
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "add" ]; then
  log "marketplace add ${4:-}"; exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "list" ]; then
  if [ "${3:-} ${4:-}" != "--disable remote_plugin" ]; then
    log "asked the online list"
    [ ! -f "$S/online-stuck" ] || exit 1
  elif [ -f "$S/old-codex" ]; then
    echo "Error: Unknown feature flag: ${4:-}" >&2; exit 1
  fi
  echo "PLUGIN                                   STATUS              VERSION  PATH"
  if [ -f "$S/plugins.txt" ]; then
    while IFS="$(printf '\t')" read -r sel status; do
      [ -n "$sel" ] && printf '%-40s %-19s local     /fake/%s\n' "$sel" "$status" "$sel"
    done < "$S/plugins.txt"
  fi
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "add" ]; then
  log "plugin add ${3:-}"
  if [ -n "${CODEX_STUB_REPO:-}" ]; then
    n="${3%@*}"
    v="$(jq -r .version "$CODEX_STUB_REPO/marketplace/plugins/$n/.claude-plugin/plugin.json")"
    if [ -f "$S/stale-add" ]; then
      [ ! -d "$CODEX_HOME/plugins/cache/himmel/$n/$v" ] || exit 0
      v=1.0.0
    fi
    rm -rf "$CODEX_HOME/plugins/cache/himmel/$n"
    if [ -f "$S/fail-add-once" ]; then rm -f "$S/fail-add-once"; exit 1; fi
    mkdir -p "$CODEX_HOME/plugins/cache/himmel/$n/$v"
    cp -R "$CODEX_STUB_REPO/marketplace/plugins/$n/." "$CODEX_HOME/plugins/cache/himmel/$n/$v/"
    printf '%s\tinstalled, enabled\n' "${3:-}" >> "$S/plugins.txt"
  fi
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "remove" ]; then
  log "plugin remove ${3:-}"
  [ -n "${CODEX_STUB_REPO:-}" ] && rm -rf "$CODEX_HOME/plugins/cache/himmel/${3%@*}"
  [ -f "$S/plugins.txt" ] && { grep -vF "${3:-}" "$S/plugins.txt" > "$S/plugins.new" || true; mv "$S/plugins.new" "$S/plugins.txt"; }
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "remove" ]; then
  log "marketplace remove ${4:-}"
  [ -f "$S/marketplaces.txt" ] && { grep -vxF "${4:-}" "$S/marketplaces.txt" > "$S/mk.new" || true; mv "$S/mk.new" "$S/marketplaces.txt"; }
  exit 0
fi
# mcp.txt: "name<TAB>url" per user-configured server ("-" url = stdio). The
# qmd@qmd plugin surfaces a stdio server also named "qmd" (real `codex mcp get
# qmd` output, codex-cli 0.165.0).
if [ "${1:-}" = "mcp" ] && [ "${2:-}" = "get" ]; then
  n="${3:-}"
  if [ "$n" = "qmd" ] && [ -f "$S/plugins.txt" ] && grep -qF 'qmd@qmd' "$S/plugins.txt"; then
    printf 'qmd\n  enabled: true\n  transport: stdio\n  command: qmd\n  args: mcp\n  cwd: -\n  env: -\n  remove: codex mcp remove qmd\n'; exit 0
  fi
  if [ -f "$S/mcp.txt" ]; then
    while IFS="$(printf '\t')" read -r name url flag; do
      [ "$name" = "$n" ] || continue
      if [ "$url" = "-" ]; then printf '%s\n  enabled: true\n  transport: stdio\n  command: qmd\n  args: mcp\n' "$n"
      elif [ "${flag:-}" = "disabled" ]; then printf '%s\n  enabled: false\n  transport: streamable_http\n  url: %s\n  bearer_token_env_var: QMD_HTTP_TOKEN\n' "$n" "$url"
      elif [ "${flag:-}" = "nobearer" ]; then printf '%s\n  enabled: true\n  transport: streamable_http\n  url: %s\n  bearer_token_env_var: -\n' "$n" "$url"
      else printf '%s\n  enabled: true\n  transport: streamable_http\n  url: %s\n  bearer_token_env_var: QMD_HTTP_TOKEN\n' "$n" "$url"; fi
      exit 0
    done < "$S/mcp.txt"
  fi
  echo "Error: No MCP server named '$n' found." >&2; exit 1
fi
if [ "${1:-}" = "mcp" ] && [ "${2:-}" = "add" ]; then
  log "mcp add $*"
  url=""; bearer=""; for a in "$@"; do
    [ "${prev:-}" = "--url" ] && url="$a"
    [ "${prev:-}" = "--bearer-token-env-var" ] && bearer="$a"
    prev="$a"
  done
  printf '%s\t%s\n' "$3" "$url" >> "$S/mcp.txt"
  mkdir -p "$CODEX_HOME"
  printf '\n[mcp_servers.%s]\nurl = "%s"\n' "$3" "$url" >> "$CODEX_HOME/config.toml"
  [ -z "$bearer" ] || printf 'bearer_token_env_var = "%s"\n' "$bearer" >> "$CODEX_HOME/config.toml"
  exit 0
fi
if [ "${1:-}" = "mcp" ] && [ "${2:-}" = "remove" ]; then
  log "mcp remove ${3:-}"
  if [ -f "$CODEX_HOME/config.toml" ]; then
    awk -v t="[mcp_servers.${3:-}]" '/^\[/{on=($0==t)} !on' "$CODEX_HOME/config.toml" > "$S/config.new"
    cat "$S/config.new" > "$CODEX_HOME/config.toml"
  fi
  [ -f "$S/mcp.txt" ] && { grep -v "^${3:-}$(printf '\t')" "$S/mcp.txt" > "$S/mcp.new" || true; mv "$S/mcp.new" "$S/mcp.txt"; }
  exit 0
fi
exit 0
STUB_EOF
chmod +x "$STUB"
mkdir -p "$TMP/bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\nexit "${PGREP_RC:-1}"\n' > "$TMP/bin/pgrep"
chmod +x "$TMP/bin/pgrep"
PATH="$TMP/bin:$PATH"

mk_state() {
  local s="$1"; rm -rf "$s"; mkdir -p "$s"
  : > "$s/marketplaces.txt"; : > "$s/plugins.txt"; : > "$s/calls.log"; : > "$s/mcp.txt"
  rm -f "$TMP/codex-home/config.toml"
}

REPO_PLUGINS="$SCRIPT_DIR/../../marketplace/plugins"
true_copies() {
  local home="$1" p v; shift
  local all
  [ "$#" -gt 0 ] || { read -r -a all <<< "$DEFAULT_SET"; set -- "${all[@]}"; }
  for p in "$@"; do
    v="$(jq -r .version "$REPO_PLUGINS/$p/.claude-plugin/plugin.json")"
    rm -rf "$home/plugins/cache/himmel/$p"
    mkdir -p "$home/plugins/cache/himmel/$p/$v"
    cp -R "$REPO_PLUGINS/$p/." "$home/plugins/cache/himmel/$p/$v/"
  done
}

run() {
  local s="$1"; shift
  CODEX_BIN="$STUB" CODEX_STUB_STATE="$s" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" "$@"
}

DEFAULT_SET="himmel-ops handover obsidian-triage lean-skills"

echo "== scenario A: fresh machine (no himmel marketplace, no plugins) =="
S="$TMP/A"; mk_state "$S"
printf 'openai-bundled\n' > "$S/marketplaces.txt"
printf 'browser@openai-bundled\tinstalled, enabled\n' > "$S/plugins.txt"
run "$S" >/dev/null
assert_log_has  "$S/calls.log" "marketplace add"           "registers himmel marketplace when absent"
assert_count    "$S/calls.log" "plugin add"              "4" "adds all 4 default plugins"
for p in $DEFAULT_SET; do assert_log_has "$S/calls.log" "plugin add $p@himmel" "adds $p"; done
assert_log_lacks "$S/calls.log" "plugin add telegram-himmel@himmel" "fresh install skips Telegram"

echo "== scenario B: idempotent (marketplace present, all targets installed+enabled) =="
S="$TMP/B"; mk_state "$S"
printf 'openai-bundled\nhimmel\n' > "$S/marketplaces.txt"
{ for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done; } > "$S/plugins.txt"
printf 'telegram-himmel@himmel\tinstalled, disabled\n' >> "$S/plugins.txt"
true_copies "$TMP/codex-home"
run "$S" >/dev/null
assert_log_lacks "$S/calls.log" "marketplace add" "no re-register when himmel marketplace present"
assert_log_lacks "$S/calls.log" "plugin add"      "re-provision leaves Telegram disabled"

echo "== scenario C: one target not installed (others enabled) =="
S="$TMP/C"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
{ printf 'himmel-ops@himmel\tnot installed\n';
  printf 'handover@himmel\tinstalled, enabled\n';
  printf 'obsidian-triage@himmel\tinstalled, enabled\n';
  printf 'lean-skills@himmel\tinstalled, enabled\n'; } > "$S/plugins.txt"
true_copies "$TMP/codex-home" handover obsidian-triage lean-skills
run "$S" >/dev/null
assert_count    "$S/calls.log" "plugin add" "1" "adds exactly the one missing plugin"
assert_log_has  "$S/calls.log" "plugin add himmel-ops@himmel" "adds the not-installed himmel-ops"
assert_log_lacks "$S/calls.log" "plugin add handover@himmel"  "leaves already-enabled handover untouched"

echo "== scenario D: --dry-run reports but does not mutate =="
S="$TMP/D"; mk_state "$S"
printf 'openai-bundled\n' > "$S/marketplaces.txt"; : > "$S/plugins.txt"
out="$(run "$S" --dry-run)"
assert_log_lacks "$S/calls.log" "marketplace add" "--dry-run issues no marketplace add"
assert_log_lacks "$S/calls.log" "plugin add"      "--dry-run issues no plugin add"
if grepq "$out" -iE 'would|dry'; then pass "--dry-run reports intended changes"; else fail "--dry-run gave no change report"; fi

echo "== scenario E: codex CLI missing -> exit 1, no calls =="
S="$TMP/E"; mk_state "$S"
rc=0; CODEX_BIN="$TMP/nope-not-a-codex" CODEX_STUB_STATE="$S" bash "$INSTALLER" >/dev/null 2>&1 || rc=$?
if [ "$rc" = "1" ]; then pass "missing codex CLI exits 1"; else fail "missing codex CLI exit=$rc (want 1)"; fi
assert_log_lacks "$S/calls.log" "add" "no calls when codex CLI missing"

echo "== scenario F: non-destructive (never removes/disables) =="
S="$TMP/F"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'himmel-ops@himmel\tnot installed\n' > "$S/plugins.txt"
run "$S" >/dev/null
assert_log_lacks "$S/calls.log" "remove"    "never calls plugin/marketplace remove"
assert_log_lacks "$S/calls.log" "--disable" "never disables a plugin"

echo "== scenario G: --plugins override =="
S="$TMP/G"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"; : > "$S/plugins.txt"
run "$S" --plugins=himmel-ops >/dev/null
assert_count   "$S/calls.log" "plugin add" "1" "--plugins restricts the set to one"
assert_log_has "$S/calls.log" "plugin add himmel-ops@himmel" "--plugins adds the named plugin"

echo "== scenario H: unknown argument -> exit 2, no calls =="
S="$TMP/H"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
rc=0; run "$S" --bogus >/dev/null 2>&1 || rc=$?
if [ "$rc" = "2" ]; then pass "unknown arg exits 2"; else fail "unknown arg exit=$rc (want 2)"; fi
assert_log_lacks "$S/calls.log" "add" "no calls on unknown arg"

echo "== scenario I: @marketplace discrimination (same plugin name, different marketplace) =="
S="$TMP/I"; mk_state "$S"
printf 'himmel\nopenai-bundled\n' > "$S/marketplaces.txt"
printf 'himmel-ops@openai-bundled\tinstalled, enabled\n' > "$S/plugins.txt"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_has "$S/calls.log" "plugin add himmel-ops@himmel" "still adds himmel-ops@himmel despite same name in another marketplace"

echo "== scenario J: marketplace name exact-match (near-miss must not satisfy) =="
S="$TMP/J"; mk_state "$S"
printf 'himmel-extra\n' > "$S/marketplaces.txt"
: > "$S/plugins.txt"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_has "$S/calls.log" "marketplace add" "registers 'himmel' when only 'himmel-extra' present (no substring false-match)"

echo "== scenario L: installer never rewrites external plugin hooks.json =="
S="$TMP/L"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"; : > "$S/plugins.txt"
HJ="$TMP/codex-home/plugins/cache/claude-plugins-official/ralph-loop/1.0.0/hooks/hooks.json"
mkdir -p "$(dirname "$HJ")"
# shellcheck disable=SC2016  # literal ${CLAUDE_PLUGIN_ROOT} is the fixture content
printf '%s\n' '{"description":"Ralph loop","hooks":{"Stop":[{"hooks":[{"type":"command","command":"bash \"${CLAUDE_PLUGIN_ROOT}/hooks/stop-hook.sh\""}]}]}}' > "$HJ"
before="$(cat "$HJ")"
out="$(run "$S" --plugins=himmel-ops 2>&1)"
if [ "$(cat "$HJ")" = "$before" ]; then pass "external plugin hooks.json left untouched"; else fail "installer rewrote an external plugin hooks.json"; fi
if grepq "$out" -iE '^--- 3\. sanitize|sanitize step'; then fail "installer still runs/announces a sanitize phase"; else pass "no sanitize phase in installer output"; fi
rm -rf "$TMP/codex-home/plugins"

echo "== scenario M: Codex searches through the shared qmd server, not upstream's stdio qmd =="
QMD_URL="http://localhost:8181/mcp"
unset QMD_MCP_URL
S="$TMP/M1"; mk_state "$S"
printf 'himmel\nqmd\n' > "$S/marketplaces.txt"
{ for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done; printf 'qmd@qmd\tinstalled, enabled\n'; } > "$S/plugins.txt"
true_copies "$TMP/codex-home"
run "$S" >/dev/null
assert_log_has   "$S/calls.log" "plugin remove qmd@qmd"  "M1 removes the upstream qmd@qmd plugin"
assert_log_has   "$S/calls.log" "marketplace remove qmd" "M1 removes the upstream qmd marketplace"
assert_log_has   "$S/calls.log" "mcp add qmd --url $QMD_URL" "M1 adds the 8181 entry"
assert_log_lacks "$S/calls.log" "--bearer-token-env-var" "M1 asks Codex for no sign-in variable"
CFG="$TMP/codex-home/config.toml"
HELPER_SH="$(cd "$SCRIPT_DIR/../.." && pwd)/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh"
HELPER_LINE="http_headers_helper = 'bash \"$HELPER_SH\"'"
assert_count     "$CFG" "$HELPER_LINE" "1" "M1 sets the headers helper on the qmd entry"
assert_log_lacks "$CFG" "bearer_token_env_var" "M1 leaves no sign-in variable in the entry"
assert_log_lacks "$S/calls.log" "remove himmel" "M1 never touches the himmel marketplace"
S="$TMP/M2"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
{ for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done; } > "$S/plugins.txt"
true_copies "$TMP/codex-home"
run "$S" >/dev/null
: > "$S/calls.log"; cp "$CFG" "$S/config.before"
run "$S" >/dev/null
assert_log_lacks "$S/calls.log" "remove"  "M2 re-run removes nothing"
assert_log_lacks "$S/calls.log" "mcp add" "M2 re-run adds nothing (idempotent)"
if cmp -s "$CFG" "$S/config.before"; then pass "M2 re-run leaves config.toml as it was"; else fail "M2 re-run rewrote config.toml"; fi
out="$(run "$S" --dry-run)"
if grepq "$out" 'WOULD ADD'; then fail "M2 --dry-run reports an add on a set-up computer: $out"; else pass "M2 --dry-run reports nothing to add"; fi
if grepq "$out" -F 'DRY-RUN: 0 change(s)'; then pass "M2 --dry-run counts no change"; else fail "M2 --dry-run counts a change: $out"; fi
S="$TMP/M3"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t-\n' > "$S/mcp.txt"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_has "$S/calls.log" "mcp remove qmd" "M3 drops a stdio qmd server"
assert_log_has "$S/calls.log" "mcp add qmd --url $QMD_URL" "M3 replaces it with the 8181 entry"
S="$TMP/M4"; mk_state "$S"
printf 'himmel\nqmd\n' > "$S/marketplaces.txt"; printf 'qmd@qmd\tinstalled, enabled\n' > "$S/plugins.txt"
out="$(run "$S" --dry-run --plugins=himmel-ops)"
assert_log_lacks "$S/calls.log" "qmd" "M4 --dry-run mutates no qmd state"
if grepq "$out" 'WOULD REMOVE: plugin qmd@qmd'; then pass "M4 --dry-run reports the plugin removal"; else fail "M4 --dry-run did not report the plugin removal"; fi
if grepq "$out" "WOULD REMOVE: marketplace 'qmd'"; then pass "M4 --dry-run reports the marketplace removal"; else fail "M4 --dry-run did not report the marketplace removal"; fi
if grepq "$out" 'WOULD ADD   : mcp server qmd'; then pass "M4 --dry-run reports the qmd entry add"; else fail "M4 --dry-run did not report the qmd entry add"; fi
S="$TMP/M5"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
QMD_MCP_URL="http://localhost:9999/mcp" run "$S" --plugins=himmel-ops >/dev/null
assert_log_has "$S/calls.log" "mcp add qmd --url http://localhost:9999/mcp" "M5 honours QMD_MCP_URL"
S="$TMP/M6"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home"
printf '[mcp_servers.qmd]\nurl = "%s"\nbearer_token_env_var = "QMD_HTTP_TOKEN"\ntool_timeout_sec = 90\nenabled_tools = ["query"]\n' "$QMD_URL" > "$CFG"
out="$(run "$S" --plugins=himmel-ops --dry-run)"
if grepq "$out" 'WOULD ADD   : mcp server qmd'; then pass "M6 --dry-run reports the old entry"; else fail "M6 --dry-run misses the old entry: $out"; fi
run "$S" --plugins=himmel-ops >/dev/null
assert_count   "$CFG" 'tool_timeout_sec = 90' "1" "M6 keeps the time limit of the entry"
assert_count   "$CFG" 'enabled_tools = ["query"]' "1" "M6 keeps the tool rule of the entry"
assert_count   "$CFG" "$HELPER_LINE" "1" "M6 sets the headers helper in its place"
assert_log_lacks "$CFG" "bearer_token_env_var" "M6 drops the sign-in variable"

MADE_UP=made-up-value-8126
H="$TMP/M7home"; mkdir -p "$H/.config/qmd"
printf '%s\n' "$MADE_UP" > "$H/.config/qmd/http-token"; chmod 600 "$H/.config/qmd/http-token"
S="$TMP/M7"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
out="$(env -u QMD_HTTP_AUTH_FILE -u QMD_HTTP_TOKEN_FILE -u XDG_CONFIG_HOME HOME="$H" QMD_HTTP_TOKEN="$MADE_UP" CODEX_BIN="$STUB" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" --plugins=himmel-ops 2>&1)"
if grepq "$out" '^WARN .*cannot sign in'; then fail "M7 WARNs although the token file is there: $out"; else pass "M7 no sign-in WARN with a token file"; fi
if grepq "$out" -F "$MADE_UP" || grep -qF "$MADE_UP" "$S/calls.log" "$CFG"; then fail "M7 sign-in value leaked"; else pass "M7 sign-in value in no output, call or config"; fi
cmd="$(sed -n "s/^http_headers_helper = '\(.*\)'\$/\1/p" "$CFG")"
got="$(env -i HOME="$H" PATH="$PATH" sh -c "$cmd")"
if [ "$got" = "{\"Authorization\":\"Bearer $MADE_UP\"}" ]; then pass "M7 the command in the entry prints the header from a bare environment"; else fail "M7 the command in the entry gave no header"; fi

S="$TMP/M8"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\tnobearer\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home"; printf '[mcp_servers.qmd]\nurl = "%s"\n' "$QMD_URL" > "$CFG"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_lacks "$S/calls.log" "mcp remove" "M8 leaves in place a qmd entry that has the URL and no sign-in"
assert_count     "$CFG" "$HELPER_LINE" "1" "M8 gives it the headers helper"

S="$TMP/M9"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
out="$(env -u QMD_HTTP_AUTH_FILE -u QMD_HTTP_TOKEN_FILE -u XDG_CONFIG_HOME HOME="$TMP/M9home" CODEX_BIN="$STUB" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" --plugins=himmel-ops 2>&1)"
if grepq "$out" '^WARN .*cannot sign in.*Start a Claude Code session with the qmd plugin once.*run this installer again'; then pass "M9 WARNs that Codex cannot sign in and names the step"; else fail "M9 no such WARN: $out"; fi

S="$TMP/M8b"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s-old\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home"
printf '[mcp_servers.qmd]\nurl = "%s-old"\n%s\n' "$QMD_URL" "$HELPER_LINE" > "$CFG"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_has "$S/calls.log" "mcp add qmd --url $QMD_URL" "M8b replaces a qmd entry whose URL only starts with the 8181 URL"
S="$TMP/M8c"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\tdisabled\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home"
printf '[mcp_servers.qmd]\nurl = "%s"\nenabled=false # off for now\n%s\n' "$QMD_URL" "$HELPER_LINE" > "$CFG"
run "$S" --plugins=himmel-ops >/dev/null
assert_log_lacks "$CFG" "enabled=false" "M8c switches a disabled qmd entry on"
assert_count     "$CFG" "$HELPER_LINE" "1" "M8c keeps the entry and its helper"

spelled() {
  S="$TMP/$1"; mk_state "$S"
  printf 'himmel\n' > "$S/marketplaces.txt"
  printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
  mkdir -p "$TMP/codex-home"; printf '%s\n' "${@:2}" > "$CFG"
  env -u QMD_HTTP_AUTH_FILE -u QMD_HTTP_TOKEN_FILE -u XDG_CONFIG_HOME HOME="$H" CODEX_BIN="$STUB" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" --plugins=himmel-ops >/dev/null 2>&1 || fail "$1 the installer failed"
}
spelled M13 '[mcp_servers.qmd]' "url=\"$QMD_URL\" # mine" 'tool_timeout_sec = 90'
assert_log_lacks "$S/calls.log" "mcp remove" "M13 the same URL in another spelling is not removed"
assert_count "$CFG" 'tool_timeout_sec = 90' "1" "M13 keeps the time limit"
spelled M14 '  [mcp_servers."qmd"]' "  url = \"$QMD_URL\"" '  bearer_token_env_var = "QMD_HTTP_TOKEN"' '  "http_headers_helper" = "old"' '  enabled = false # off'
assert_count "$CFG" 'http_headers_helper' "1" "M14 leaves one headers helper on an indented entry"
assert_count "$CFG" "$HELPER_LINE" "1" "M14 the headers helper left is the new one"
assert_log_lacks "$CFG" 'bearer_token_env_var' "M14 drops an indented sign-in variable"
assert_log_lacks "$CFG" 'enabled' "M14 switches an indented disabled entry on"
spelled M15 '[mcp_servers.qmd]' "url = \"$QMD_URL\"" '  [mcp_servers.other]' 'bearer_token_env_var = "OTHER"' 'enabled = false'
assert_count "$CFG" 'bearer_token_env_var = "OTHER"' "1" "M15 leaves the next server's sign-in alone"
assert_count "$CFG" 'enabled = false' "1" "M15 leaves the next server switched off"
spelled M16 '[mcp_servers.qmd]' "url = \"$QMD_URL\"" 'enabled = false' "http_headers_helper = 'QMD_HTTP_AUTH_FILE=\"$TMP/M16own/token\" bash \"$HELPER_SH\"'"
assert_count "$CFG" "QMD_HTTP_AUTH_FILE=\"$TMP/M16own/token\"" "1" "M16 switching an entry on keeps its token file"
assert_log_lacks "$CFG" 'enabled = false' "M16 switches the entry on"
spelled M17 '[mcp_servers.qmd]' "url = \"$QMD_URL\"" 'own = [' '["a"],' ']' 'bearer_token_env_var = "QMD_HTTP_TOKEN"'
assert_log_lacks "$CFG" 'bearer_token_env_var' "M17 a list over several lines does not end the entry"
assert_count "$CFG" '["a"],' "1" "M17 keeps the list"
S="$TMP/M18"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
printf '[mcp_servers.qmd]\nurl = "%s"\nhttp_headers_helper = %s\n' "$QMD_URL" "'QMD_HTTP_AUTH_FILE=\"$TMP/M18own/token\" bash \"$HELPER_SH\"'" > "$CFG"
QMD_HTTP_AUTH_FILE="$H/.config/qmd/http-token" HOME="$H" run "$S" --plugins=himmel-ops >/dev/null 2>&1 || fail "M18 the installer failed"
assert_count "$CFG" "$HELPER_LINE" "1" "M18 naming the default token file replaces the entry's own"
spelled M19 '[mcp_servers.qmd]' 'url = "http://localhost:7777/mcp"' "http_headers_helper = 'QMD_HTTP_AUTH_FILE=\"$TMP/M19own/token\" bash \"$HELPER_SH\"'"
assert_count "$CFG" "$HELPER_LINE" "1" "M19 another URL gets the default token file"
assert_log_lacks "$CFG" "M19own" "M19 the old URL's token file is not sent to the new one"
S="$TMP/M20"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
printf '[mcp_servers]\nqmd = { url = "%s", tool_timeout_sec = 90 }\n' "$QMD_URL" > "$CFG"; cp "$CFG" "$S/config.before"
out="$(HOME="$H" run "$S" --plugins=himmel-ops 2>&1)" || fail "M20 the installer failed"
assert_log_lacks "$S/calls.log" "mcp " "M20 an inline table entry is not removed or added again"
if cmp -s "$CFG" "$S/config.before"; then pass "M20 an inline table entry is left as it is"; else fail "M20 config.toml was changed"; fi
if grepq "$out" '^WARN .*not written as a \[mcp_servers.qmd\] table'; then pass "M20 says why"; else fail "M20 no WARN: $out"; fi
spelled M20b "mcp_servers.qmd.url = \"$QMD_URL\""
assert_log_lacks "$S/calls.log" "mcp " "M20b a dotted key entry is not removed or added again"

old_entry() { printf '[mcp_servers.qmd]\nurl = "%s"\nbearer_token_env_var = "QMD_HTTP_TOKEN"\n' "$QMD_URL"; }
S="$TMP/M10"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
mkdir -p "$TMP/codex-home" "$TMP/M10real"
old_entry > "$TMP/M10real/config.toml"
ln -s "$TMP/M10real/config.toml" "$CFG"
printf 'another writer\n' > "$CFG.himmel-new"
ln "$TMP/M10real/config.toml" "$TMP/M10real/first"
run "$S" --plugins=himmel-ops >/dev/null
if [ -L "$CFG" ]; then pass "M10 a linked config.toml stays a link"; else fail "M10 the link is gone"; fi
assert_count "$TMP/M10real/config.toml" "$HELPER_LINE" "1" "M10 the helper is in the target of the link"
if [ -f "$TMP/M10real/first" ] && [ ! "$TMP/M10real/config.toml" -ef "$TMP/M10real/first" ]; then pass "M10 the target is replaced by rename, never cut short in place"; else fail "M10 the target was rewritten in place"; fi
if grep -qx 'another writer' "$CFG.himmel-new" 2>/dev/null; then pass "M10 another writer's staging file is left alone"; else fail "M10 another writer's staging file was taken"; fi
rm -f "$CFG" "$CFG.himmel-new"

S="$TMP/M11"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home"; old_entry > "$CFG"; cp "$CFG" "$S/config.before"
rc=0; QMD_HTTP_AUTH_FILE="/x/it's/token" run "$S" --plugins=himmel-ops >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ] && cmp -s "$CFG" "$S/config.before"; then pass "M11 a path the helper cannot carry leaves the working entry alone"; else fail "M11 rc=$rc, the entry was changed"; fi

S="$TMP/M21"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
printf 'qmd\t%s\n' "$QMD_URL" > "$S/mcp.txt"
mkdir -p "$TMP/codex-home" "$TMP/race-bin"; old_entry > "$CFG"
cat > "$TMP/race-bin/cp" <<EOF
#!/bin/sh
"$(command -v cp)" "\$@" || exit 1
if [ "\$1" = -p ] && [ "\$2" = "$CFG" ] && [ ! -e "$S/saved" ]; then
  : > "$S/saved"
  printf '# saved meanwhile\n%s\n' "\$(cat "$CFG")" > "$CFG"
fi
EOF
chmod +x "$TMP/race-bin/cp"
rc=0; HOME="$H" PATH="$TMP/race-bin:$PATH" run "$S" --plugins=himmel-ops >/dev/null 2>&1 || rc=$?
if [ -e "$S/saved" ]; then pass "M21 control: a save happened during the rewrite"; else fail "M21 the save never happened"; fi
assert_count "$CFG" '# saved meanwhile' "1" "M21 a save during the rewrite is kept"
if [ "$rc" -ne 0 ]; then pass "M21 the installer stops instead of writing over the save"; else fail "M21 the installer reported success"; fi
HOME="$H" run "$S" --plugins=himmel-ops >/dev/null 2>&1 || fail "M21 the second run failed"
assert_count "$CFG" '# saved meanwhile' "1" "M21 the second run keeps the saved line"
assert_count "$CFG" "url = \"$QMD_URL\"" "1" "M21 a save during the rewrite costs no other setting"
assert_log_lacks "$CFG" "bearer_token_env_var" "M21 the sign-in variable is the line dropped"

S="$TMP/M12"; mk_state "$S"
printf 'himmel\n' > "$S/marketplaces.txt"
mkdir -p "$TMP/codex-home"
printf '[mcp_servers.qmd]\nurl = "%s"\nhttp_headers_helper = %s\n' "$QMD_URL" "'QMD_HTTP_AUTH_FILE=\"$TMP/M12gone/token\" bash \"$HELPER_SH\"'" > "$CFG"
out="$(env -u QMD_HTTP_AUTH_FILE -u QMD_HTTP_TOKEN_FILE -u XDG_CONFIG_HOME HOME="$H" CODEX_BIN="$STUB" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" --plugins=himmel-ops 2>&1)"
if grepq "$out" -F "no usable token in $TMP/M12gone/token"; then pass "M12 WARNs about the token file the entry really names"; else fail "M12 no WARN about the entry's token file: $out"; fi

echo "== scenario N: a user's claude-obsidian marketplace is left alone =="
OBS="claude-obsidian-marketplace"
for case_plugins in without with; do
  S="$TMP/N-$case_plugins"; mk_state "$S"
  printf 'himmel\n%s\n' "$OBS" > "$S/marketplaces.txt"
  { for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done
    if [ "$case_plugins" = with ]; then printf 'claude-obsidian@%s\tinstalled, enabled\n' "$OBS"; fi; } > "$S/plugins.txt"
  true_copies "$TMP/codex-home"
  out="$(QMD_HTTP_TOKEN=x run "$S")"
  dry="$(QMD_HTTP_TOKEN=x run "$S" --dry-run)"
  assert_log_lacks "$S/calls.log" "claude-obsidian" "N ($case_plugins plugin) no codex call names it"
  if grepq "$out$dry" "claude-obsidian"; then fail "N ($case_plugins plugin) the output names it"; else pass "N ($case_plugins plugin) no message about it"; fi
done

echo "== scenario O: a plugin.json version bump refreshes the stale Codex plugin cache =="
FIX="$TMP/fixrepo"
mkdir -p "$FIX/scripts/codex" "$FIX/scripts/lib" "$FIX/marketplace/.claude-plugin"
cp "$SCRIPT_DIR/../lib/claude-version.sh" "$FIX/scripts/lib/claude-version.sh"
cp "$SCRIPT_DIR/../lib/prim.sh" "$FIX/scripts/lib/prim.sh"
cp "$SCRIPT_DIR/../lib/plugin-cache-drift.sh" "$FIX/scripts/lib/plugin-cache-drift.sh"
cp "$SCRIPT_DIR/../lib/codex-qmd-signin.sh" "$FIX/scripts/lib/codex-qmd-signin.sh"
mkdir -p "$FIX/marketplace/plugins/qmd/scripts"
cp "$SCRIPT_DIR/../../marketplace/plugins/qmd/scripts/qmd-auth-headers.sh" "$FIX/marketplace/plugins/qmd/scripts/"
cp "${INSTALLER_UNDER_TEST:-$INSTALLER}" "$FIX/scripts/codex/install-himmel-codex.sh"
cp "$SCRIPT_DIR/himmel-plugin-set.conf" "$FIX/scripts/codex/himmel-plugin-set.conf"
printf '%s\n' '{"name":"himmel","plugins":[{"name":"himmel-ops","source":"./plugins/himmel-ops"},{"name":"handover","source":"./plugins/handover"},{"name":"obsidian-triage","source":"./plugins/obsidian-triage"},{"name":"lean-skills","source":"./plugins/lean-skills"},{"name":"remote-one","source":{"source":"url","url":"https://example.invalid/r.git"}}]}' > "$FIX/marketplace/.claude-plugin/marketplace.json"
for p in himmel-ops handover obsidian-triage lean-skills; do
  mkdir -p "$FIX/marketplace/plugins/$p/.claude-plugin"
  printf '{"name":"%s","version":"2.0.0"}\n' "$p" > "$FIX/marketplace/plugins/$p/.claude-plugin/plugin.json"
  mkdir -p "$FIX/marketplace/plugins/$p/hooks"
  echo new > "$FIX/marketplace/plugins/$p/hooks/guard.sh"
done
frun() {
  local s="$1"; shift
  CODEX_BIN="$STUB" CODEX_STUB_STATE="$s" CODEX_STUB_REPO="$FIX" CODEX_HOME="$TMP/fix-codex-home" QMD_HTTP_TOKEN=x bash "$FIX/scripts/codex/install-himmel-codex.sh" "$@"
}
fix_state() {
  mk_state "$1"
  printf 'himmel\n' > "$1/marketplaces.txt"
  { for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done; } > "$1/plugins.txt"
  printf 'qmd\t%s\n' "http://localhost:8181/mcp" > "$1/mcp.txt"
  rm -rf "$TMP/fix-codex-home"
  local p d
  for p in $DEFAULT_SET; do
    d="$TMP/fix-codex-home/plugins/cache/himmel/$p/$2"
    mkdir -p "$d"
    [ "$2" != 2.0.0 ] || cp -R "$FIX/marketplace/plugins/$p/." "$d/"
  done
  printf '[mcp_servers.qmd]\nurl = "http://localhost:8181/mcp"\nhttp_headers_helper = %s\n' \
    "'bash \"$FIX/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh\"'" > "$TMP/fix-codex-home/config.toml"
}
S="$TMP/O1"; fix_state "$S" 1.0.0
out="$(frun "$S")"
for p in $DEFAULT_SET; do
  assert_log_lacks "$S/calls.log" "plugin remove $p@himmel" "O1 never takes $p out, so a new session always finds one"
  assert_log_has "$S/calls.log" "plugin add $p@himmel"    "O1 adds the new $p"
  if [ -d "$TMP/fix-codex-home/plugins/cache/himmel/$p/2.0.0" ] && [ ! -d "$TMP/fix-codex-home/plugins/cache/himmel/$p/1.0.0" ]; then pass "O1 $p cache now holds only the repo version"; else fail "O1 $p cache does not match the repo version"; fi
done
if grepq "$out" -F 'refreshed himmel-ops@himmel (cached 1.0.0 -> repo 2.0.0)'; then pass "O1 reports the refresh"; else fail "O1 did not report the refresh: $out"; fi
if grepq "$out" 'UNCHANGED   : himmel-ops@himmel'; then fail "O1 still prints UNCHANGED for a stale plugin"; else pass "O1 never prints UNCHANGED for a stale plugin"; fi
: > "$S/calls.log"
out="$(frun "$S")"
assert_log_lacks "$S/calls.log" "plugin" "O1 second run is a no-op once the cache matches"
if grepq "$out" 'OK: himmel already provisioned'; then pass "O1 second run reports nothing to do"; else fail "O1 second run not clean: $out"; fi

ops_cache="$TMP/fix-codex-home/plugins/cache/himmel/himmel-ops"
S="$TMP/O5"; fix_state "$S" 1.0.0; echo old > "$ops_cache/1.0.0/used-by-a-thread"
PGREP_RC=0 frun "$S" >/dev/null
if [ "$(cat "$ops_cache/1.0.0/used-by-a-thread" 2>&1)" = old ] && [ -d "$ops_cache/2.0.0" ]; then pass "O5 a running Codex keeps its old version beside the new one"; else fail "O5 the old version is gone: $(ls "$ops_cache")"; fi
if compgen -G "$TMP/fix-codex-home/plugins/himmel-kept.*" >/dev/null; then fail "O5 leaves its copy behind"; else pass "O5 leaves no copy behind"; fi
PGREP_RC=2 frun "$S" >/dev/null
if [ -d "$ops_cache/1.0.0" ]; then pass "O5 an unreadable process list keeps the old version"; else fail "O5 dropped the old version without knowing"; fi
frun "$S" >/dev/null
if [ ! -d "$ops_cache/1.0.0" ] && [ -d "$ops_cache/2.0.0" ]; then pass "O5 the old version goes when no Codex runs"; else fail "O5 cache after the last run: $(ls "$ops_cache")"; fi

for v in 0.172.9 ""; do
  S="$TMP/O6"; fix_state "$S" 1.0.0; rc=0
  out="$(CODEX_STUB_VERSION="$v" frun "$S" 2>&1)" || rc=$?
  assert_log_lacks "$S/calls.log" "himmel-ops@himmel" "O6 Codex '$v' leaves the installed himmel-ops alone"
  assert_log_has "$S/calls.log" "plugin add handover@himmel" "O6 Codex '$v' still refreshes the other plugins"
  if [ "$rc" -eq 0 ] && [ -d "$ops_cache/1.0.0" ] && [ ! -d "$ops_cache/2.0.0" ] && grepq "$out" -F '0.173.0'; then pass "O6 Codex '$v' keeps 1.0.0 and names the version needed"; else fail "O6 Codex '$v' rc=$rc: $out"; fi
done
S="$TMP/O7"; mk_state "$S"; printf 'himmel\n' > "$S/marketplaces.txt"; rc=0
out="$(CODEX_STUB_VERSION=0.172.9 run "$S" 2>&1)" || rc=$?
assert_log_lacks "$S/calls.log" "plugin add himmel-ops@himmel" "O7 a first installation on an old Codex leaves himmel-ops out"
if [ "$rc" -ne 0 ] && grepq "$out" -F 'was not installed'; then pass "O7 says so and fails"; else fail "O7 rc=$rc: $out"; fi

S="$TMP/O2"; fix_state "$S" 2.0.0
frun "$S" >/dev/null
assert_log_lacks "$S/calls.log" "plugin remove" "O2 an up-to-date cache is left alone"
assert_log_lacks "$S/calls.log" "plugin add" "O2 an up-to-date cache is not added again"
S="$TMP/O3"; fix_state "$S" 1.0.0
rm -rf "$TMP/fix-codex-home/plugins/cache/himmel/handover"; mkdir -p "$TMP/fix-codex-home/plugins/cache/himmel/handover/local"
frun "$S" >/dev/null
assert_log_lacks "$S/calls.log" "plugin add handover@himmel" "O3 a cache dir with no numeric version is not treated as stale"
assert_log_has  "$S/calls.log" "plugin add himmel-ops@himmel" "O3 other stale plugins still refresh"
S="$TMP/O4"; fix_state "$S" 1.0.0
out="$(frun "$S" --dry-run)"
assert_log_lacks "$S/calls.log" "plugin" "O4 --dry-run refreshes nothing"
if grepq "$out" -F 'WOULD REFRESH: himmel-ops@himmel (cached 1.0.0, repo 2.0.0)'; then pass "O4 --dry-run reports the refresh"; else fail "O4 --dry-run did not report the refresh: $out"; fi

S="$TMP/O5"; fix_state "$S" 1.0.0
touch "$S/stale-add"
if out="$(frun "$S" --plugins=himmel-ops 2>&1)"; then
  fail "O5 successful re-add with stale bytes reported success"
elif grepq "$out" -F 'himmel-ops@himmel' && grepq "$out" -F '2.0.0'; then
  pass "O5 stale re-add fails with the plugin and required version"
else
  fail "O5 stale re-add gave no recovery context: $out"
fi

echo "== scenario X: at an equal number the files are compared =="
ops_copy="$ops_cache/2.0.0/hooks/guard.sh"
S="$TMP/X1"; fix_state "$S" 2.0.0; echo old > "$ops_copy"
out="$(frun "$S")"
if [ "$(cat "$ops_copy")" = new ]; then pass "X1 a changed file at an equal number reaches Codex's copy"; else fail "X1 Codex's copy still holds the old file: $out"; fi
assert_count "$S/calls.log" "plugin add" 1 "X1 adds only the plugin that differs"
if grepq "$out" -F 'open Codex threads must be restarted'; then pass "X1 says what an open thread needs"; else fail "X1 says nothing about open threads: $out"; fi

S="$TMP/X2"; fix_state "$S" 2.0.0
frun "$S" >/dev/null
assert_log_lacks "$S/calls.log" "plugin add" "X2 equal files add nothing"
mkdir -p "$ops_cache/2.0.0/.codex-plugin/migrated-command-skills/c"
: > "$ops_cache/2.0.0/.codex-plugin/migrated-command-skills/c/SKILL.md"
frun "$S" >/dev/null
assert_log_lacks "$S/calls.log" "plugin add" "X2 the skills Codex writes into its copy add nothing"
echo old > "$ops_copy"
out="$(frun "$S" --dry-run)"
assert_log_lacks "$S/calls.log" "plugin" "X2 --dry-run changes nothing"
if grepq "$out" -F 'WOULD REFRESH: himmel-ops@himmel'; then pass "X2 --dry-run says it"; else fail "X2 --dry-run did not say it: $out"; fi

S="$TMP/X3"; fix_state "$S" 2.0.0; echo old > "$ops_copy"; touch "$S/stale-add"; rc=0
out="$(frun "$S" 2>&1)" || rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'still differs'; then pass "X3 a copy that still differs ends with 1"; else fail "X3 rc=$rc: $out"; fi

S="$TMP/X5"; fix_state "$S" 2.0.0; echo old > "$ops_copy"
PGREP_RC=0 frun "$S" >/dev/null
if [ "$(cat "$ops_copy")" = new ]; then pass "X5 at an equal number the old folder is not put back"; else fail "X5 the old file is there again"; fi
S="$TMP/X5b"; fix_state "$S" 1.0.0; echo old > "$ops_cache/1.0.0/used-by-a-thread"
PGREP_RC=0 frun "$S" >/dev/null
if [ -f "$ops_cache/1.0.0/used-by-a-thread" ]; then pass "X5 at a lower number the old folder is put back"; else fail "X5 the lower folder is gone"; fi

S="$TMP/X6"; fix_state "$S" 2.0.0; echo old > "$ops_copy"; touch "$S/fail-add-once"; rc=0
frun "$S" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 1 ]; then pass "X6 an add that broke off ends with 1"; else fail "X6 rc=$rc"; fi
: > "$S/calls.log"
frun "$S" >/dev/null
assert_log_has "$S/calls.log" "plugin add himmel-ops@himmel" "X6 the next run adds it again"
if [ "$(cat "$ops_copy" 2>/dev/null)" = new ]; then pass "X6 the copy is back"; else fail "X6 no copy after the second run"; fi

echo "== scenario P: plugin entries the marketplace no longer lists are pruned =="
S="$TMP/P1"; fix_state "$S" 2.0.0
{ for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done
  printf 'pr-review-toolkit-himmel@himmel\tinstalled, enabled\n'
  printf 'remote-one@himmel\tinstalled, enabled\n'
  printf 'pr-review-toolkit@other-market\tinstalled, enabled\n'; } > "$S/plugins.txt"
out="$(frun "$S")"
assert_log_has   "$S/calls.log" "plugin remove pr-review-toolkit-himmel@himmel" "P1 removes the plugin absent from marketplace.json"
assert_count     "$S/calls.log" "plugin remove" "1" "P1 removes only that one plugin"
assert_log_lacks "$S/calls.log" "plugin remove remote-one@himmel" "P1 keeps a remote-sourced plugin the manifest lists"
assert_log_lacks "$S/calls.log" "other-market" "P1 never touches another marketplace"
S="$TMP/P2"; fix_state "$S" 2.0.0
printf 'pr-review-toolkit-himmel@himmel\tinstalled, enabled\n' >> "$S/plugins.txt"
out="$(frun "$S" --dry-run)"
assert_log_lacks "$S/calls.log" "plugin" "P2 --dry-run prunes nothing"
if grepq "$out" -F 'WOULD REMOVE: plugin pr-review-toolkit-himmel@himmel'; then pass "P2 --dry-run reports the prune"; else fail "P2 --dry-run did not report the prune: $out"; fi

S="$TMP/P3"; fix_state "$S" 2.0.0
cat > "$TMP/fix-codex-home/config.toml" <<'TOML'
[plugins."retired@himmel"]
enabled = false
[plugins."listed-gone@himmel"]
enabled = true
[plugins."remote-one@himmel"]
enabled = true
[plugins."retired@other"]
enabled = true
TOML
printf 'listed-gone@himmel\tinstalled, enabled\n' >> "$S/plugins.txt"
out="$(frun "$S" --dry-run)"
assert_log_lacks "$S/calls.log" "plugin remove" "P3 dry-run keeps config-only entries"
if grepq "$out" -F 'WOULD REMOVE: plugin retired@himmel'; then pass "P3 dry-run reports config-only entry"; else fail "P3 missed config-only entry"; fi
frun "$S" >/dev/null
assert_log_has "$S/calls.log" "plugin remove retired@himmel" "P3 removes obsolete config entry missing from plugin list"
assert_count "$S/calls.log" "plugin remove listed-gone@himmel" 1 "P3 removes a listed config entry only once"
assert_count "$S/calls.log" "plugin remove" 2 "P3 keeps known and other-market config entries"

S="$TMP/P4"; fix_state "$S" 2.0.0
printf '[plugins."retired@himmel"]\nenabled = true\n' > "$TMP/fix-codex-home/config.toml"
manifest="$FIX/marketplace/.claude-plugin/marketplace.json"
cp "$manifest" "$manifest.saved"
for entry in 'null' '{"name":"himmel-ops "}'; do
  printf '{"name":"himmel","plugins":[{"name":"handover"},%s]}\n' "$entry" > "$manifest"
  if out="$(frun "$S" 2>&1)" && grepq "$out" -F 'incomplete marketplace manifest'; then
    pass "P4 warns and completes with invalid entry $entry"
  else
    fail "P4 expected a warning and successful exit for $entry: $out"
  fi
  assert_log_lacks "$S/calls.log" "plugin remove" "P4 invalid entry $entry never authorizes plugin removal"
done
mv "$manifest.saved" "$manifest"

echo "== scenario Q: without jq the installer says so once and skips the refresh and prune =="
NOJQ="$TMP/nojq-bin"; mkdir -p "$NOJQ"
for t in bash env awk grep tr dirname basename cat mv rm mkdir sed head mktemp date uname sort; do
  tp="$(command -v "$t" 2>/dev/null || true)"; [ -n "$tp" ] && ln -s "$tp" "$NOJQ/$t"
done
S="$TMP/Q1"; fix_state "$S" 1.0.0
printf 'pr-review-toolkit-himmel@himmel\tinstalled, enabled\n' >> "$S/plugins.txt"
out="$(PATH="$NOJQ" CODEX_BIN="$STUB" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/fix-codex-home" QMD_HTTP_TOKEN=x bash "$FIX/scripts/codex/install-himmel-codex.sh" 2>&1)"
assert_log_lacks "$S/calls.log" "plugin remove" "Q1 no refresh or prune without jq"
if [ "$(grep -c 'jq not found' <<< "$out")" = 1 ]; then pass "Q1 prints one jq note"; else fail "Q1 jq note count wrong: $out"; fi

echo "== scenario R: the installer ends with the Codex floor report =="
mkdir -p "$TMP/r-bin"
cp "$STUB" "$TMP/r-bin/codex"
S="$TMP/R1"; mk_state "$S"
out="$(PATH="$TMP/r-bin:$PATH" CODEX_BIN="$TMP/r-bin/codex" CODEX_STUB_STATE="$S" CODEX_HOME="$TMP/codex-home" bash "$INSTALLER" --plugins=himmel-ops 2>&1)"
if grepq "$out" -F 'Codex floor NOT INSTALLED'; then pass "R1 prints the floor report"; else fail "R1 printed no floor report"; fi
S="$TMP/R2"; fix_state "$S" 2.0.0
if out="$(frun "$S" 2>&1)" && grepq "$out" -F 'Codex floor report failed'; then pass "R2 a failing floor report never fails the install"; else fail "R2 missing report was fatal or silent: $out"; fi

echo "== scenario S: the installed plugins are read without Codex's online list =="
for kind in online-stuck old-codex; do
  S="$TMP/S-$kind"; mk_state "$S"; : > "$S/$kind"
  printf 'himmel\n' > "$S/marketplaces.txt"
  for p in $DEFAULT_SET; do printf '%s@himmel\tinstalled, enabled\n' "$p"; done > "$S/plugins.txt"
  true_copies "$TMP/codex-home"
  run "$S" >/dev/null
  assert_log_lacks "$S/calls.log" "plugin add" "S $kind: the plugins count as installed"
done
assert_log_lacks "$TMP/S-online-stuck/calls.log" "asked the online list" "S the online list is not asked"
S="$TMP/S-no-answer"; mk_state "$S"; : > "$S/online-stuck"; : > "$S/old-codex"
printf 'himmel\n' > "$S/marketplaces.txt"
rc=0; out="$(run "$S" 2>&1)" || rc=$?
if [ "$rc" = 1 ] && grepq "$out" -F 'Codex does not name its plugins'; then pass "S without any list the installer stops and says so"; else fail "S no list: rc=$rc, $out"; fi
assert_log_lacks "$S/calls.log" "plugin add" "S without any list no plugin is added"

echo ""
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED" >&2; exit 1; fi
