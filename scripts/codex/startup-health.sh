#!/usr/bin/env bash
# startup-health.sh — surface a DEGRADED Codex CLI startup.
#
# When himmel routes work to the Codex lane, a codex session can start degraded
# in ways that leave the lane LOOKING healthy to the orchestrator: skills/plugin
# prompts silently truncated, lifecycle hooks silently ignored, or an oversized
# _where-are-we context injection. This read-only detector inspects the
# MOST-RECENT codex session's own logs and reports each signal it finds.
#
# GROUNDING (real ~/.codex on the author's Win11 box, 2026-07-07):
#  - Codex writes a tracing DB at $CODEX_HOME/logs_2.sqlite (table `logs`; cols
#    level / target / feedback_log_body). Startup + plugin-load warnings live
#    THERE, not in the per-session rollout .jsonl (whose event_msg payloads are
#    only token_count / agent_message / task_* — no warning event type). The
#    relevant rows are level=WARN, target=codex_core_plugins::manifest, and are
#    re-emitted per-turn INSIDE the session_loop span, so the session thread_id
#    is embedded in the message text. Verified example bodies:
#      * hook-failure     "...load_plugins_from_layer_stack: ignoring hooks:
#                          expected a string, string array, object, or object
#                          array; found object"
#        The SPAN PREFIX is load-bearing. The identical "ignoring
#        hooks: ..." text is emitted from a SECOND span:
#          "...list_tool_suggest_discoverable_plugins: ignoring hooks: ..."
#        which is codex enumerating NON-INSTALLED marketplace plugins to build
#        "you might want to install this" cards. It parses each manifest with the
#        same code (same text) but throws the hooks away, so it is pure noise —
#        matching the bare string reports a healthy session as DEGRADED.
#      * skill-truncation "ignoring interface.defaultPrompt: maximum of 3 prompts
#                          is supported path=...\.codex-plugin/plugin.json"  and
#                          "ignoring interface.defaultPrompt[0]: prompt must be at
#                          most 128 characters path=..."
#  - The _where-are-we injection is a rollout-jsonl string value that begins
#    "<system-reminder>\n_where-are-we ...\n\n# Where are we\n..." (a healthy one
#    is ~4 KiB; e.g. rollout-2026-07-07T11-56-16-...jsonl was 4138 bytes).
#
# logs_2.sqlite is read WITHOUT a sqlite dependency (read-the-bytes
# approach): sqlite stores TEXT inline
# as UTF-8, so printable-run extraction (grep -aoE) + a thread_id filter scopes
# matches to the MOST-RECENT session. That scoping matters: the DB is append-only,
# so a since-FIXED misconfig's stale rows persist forever; filtering by the newest
# session's thread_id means a fixed config stops firing on the next launch.
#
# PRESENCE, not just complaints: everything above is read from what
# codex LOGGED, so a codex that lost the himmel marketplace/plugin registration
# entirely — nothing loads, nothing is logged — would read healthy. The
# `plugin-unregistered` signal reads $CODEX_HOME/config.toml and asserts the himmel
# plugin set (himmel-plugin-set.conf, shared with install-himmel-codex) is
# registered AND enabled.
#
# Output: one `WARN <signal>: <detail>` line per finding, on stdout.
# Exit:   0 = healthy (no findings)   1 = finding(s)   2 = cannot read codex logs.
# Env:    CODEX_HOME (default ~/.codex)
#         WHERE_ARE_WE_BUDGET_BYTES (default 8192 — ~2x a normal ~4 KiB injection)
#
# NON-FATAL by contract: callers (himmel-doctor, scripts/lanes) must treat any
# failure as "no signal". Internal errors degrade to a clean exit, never a crash.
set -uo pipefail

case "${1:-}" in
  -h|--help) sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
esac

ARG_TID=""; ARG_TID_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --thread-id) [ $# -ge 2 ] || { echo "startup-health: --thread-id needs a value" >&2; exit 2; }; ARG_TID="$2"; ARG_TID_SET=1; shift 2 ;;
    --thread-id=*) ARG_TID="${1#--thread-id=}"; ARG_TID_SET=1; shift ;;
    *) echo "startup-health: unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ "$ARG_TID_SET" = 1 ] && [ -z "$ARG_TID" ]; then echo "startup-health: --thread-id must not be empty" >&2; exit 2; fi
case "$ARG_TID" in
  *[!0-9A-Za-z-]*) echo "startup-health: invalid --thread-id: $ARG_TID" >&2; exit 2 ;;
esac

CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
BUDGET="${WHERE_ARE_WE_BUDGET_BYTES:-8192}"
LOGDB="$CODEX_HOME/logs_2.sqlite"
SESSIONS="$CODEX_HOME/sessions"

if [ ! -f "$LOGDB" ] && [ ! -d "$SESSIONS" ]; then
  echo "startup-health: no codex logs under $CODEX_HOME (logs_2.sqlite / sessions absent)" >&2
  exit 2
fi

findings=0
emit() { printf 'WARN %s: %s\n' "$1" "$2"; findings=$((findings + 1)); }
scope_note="Scope: the codex CLI only — other lanes are separate surfaces and are NOT implicated by this finding."

newest_jsonl=""
if [ -d "$SESSIONS" ]; then
  newest_jsonl="$(find "$SESSIONS" -name 'rollout-*.jsonl' -type f 2>/dev/null | sort | tail -1)"
fi
tid=""
if [ -n "$ARG_TID" ]; then
  tid="$ARG_TID"
  newest_jsonl=""
  [ -d "$SESSIONS" ] && newest_jsonl="$(find "$SESSIONS" -name "rollout-*-$tid.jsonl" -type f 2>/dev/null | sort | tail -1)"
elif [ -n "$newest_jsonl" ]; then
  tid="$(basename "$newest_jsonl" | sed -nE 's/.*-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$/\1/p')"
fi

scan_plugin_cache() {
  desc_offenders=""; desc_scan=ok
  local cache="$CODEX_HOME/plugins/cache" files f find_rc=0
  if [ ! -d "$cache" ] || ! command -v jq >/dev/null 2>&1; then
    desc_scan=incomplete; return 0
  fi
  files="$(find "$cache" -name hooks.json 2>/dev/null)" || find_rc=$?
  [ "$find_rc" -eq 0 ] || desc_scan=incomplete
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ ! -r "$f" ] || ! jq empty "$f" >/dev/null 2>&1; then
      desc_scan=incomplete; continue
    fi
    jq -e 'has("description")' "$f" >/dev/null 2>&1 && desc_offenders="${desc_offenders}${f}
"
  done <<EOF
$files
EOF
}

sqlite_rows() {
  python3 -I - "$LOGDB" "$tid" <<'PY'
import sqlite3, sys, urllib.parse
path, tid = sys.argv[1], sys.argv[2]
con = sqlite3.connect("file:" + urllib.parse.quote(path) + "?mode=ro", uri=True, timeout=5)
cols = {r[1] for r in con.execute("PRAGMA table_info(logs)")}
if not {"level", "target", "feedback_log_body"} <= cols:
    sys.exit(3)
for (b,) in con.execute("SELECT feedback_log_body FROM logs WHERE instr(feedback_log_body, ?) > 0", (tid,)):
    if b:
        print(str(b).replace("\n", " "))
PY
}
logdb_is_sqlite() { [ "$(head -c 15 "$LOGDB" 2>/dev/null)" = "SQLite format 3" ]; }

if [ -f "$LOGDB" ] && [ -n "$tid" ]; then
  if logdb_is_sqlite; then
    if command -v python3 >/dev/null 2>&1 && runs="$(sqlite_rows 2>/dev/null)"; then :; else
      runs=""
      emit logs-db "unknown — $LOGDB is not readable as the expected SQLite schema (table logs: level/target/feedback_log_body); hook-failure / skill-truncation NOT verified, so this is NOT a clean pass. $scope_note"
    fi
  else
    runs="$(LC_ALL=C grep -aoE '[[:print:]]{20,}' "$LOGDB" 2>/dev/null | grep -F "$tid" 2>/dev/null || true)"
  fi
  hook_hits="$(printf '%s\n' "$runs" | grep -c 'load_plugins_from_layer_stack: ignoring hooks' 2>/dev/null || true)"
  skill_hits="$(printf '%s\n' "$runs" | grep -cE 'ignoring interface\.defaultPrompt|prompt must be at most|maximum of [0-9]+ prompts' 2>/dev/null || true)"
  hook_hits="${hook_hits//[^0-9]/}";  hook_hits="${hook_hits:-0}"
  skill_hits="${skill_hits//[^0-9]/}"; skill_hits="${skill_hits:-0}"
  if [ "$hook_hits" -gt 0 ]; then
    scan_plugin_cache
    himmel_hit=""; upstream_hit=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      rel="${f##*/plugins/cache/}"
      case "$f" in
        */plugins/cache/himmel/*|*/plugins/cache/qmd/*) himmel_hit="$himmel_hit $rel" ;;
        *)                                              upstream_hit="$upstream_hit $rel" ;;
      esac
    done <<EOF
$desc_offenders
EOF
    upgrade_note="Most likely fix: upgrade codex to >= rust-v0.143.0, which accepts a root-level 'description' (upstream PR #30229)."
    scan_note=""
    [ "$desc_scan" = "ok" ] || scan_note=" NOTE: the cache scan was INCOMPLETE (a hooks.json could not be enumerated, read, or parsed — jq may be absent), so candidates may be missing."
    if [ -n "$himmel_hit" ]; then
      emit hook-failure \
        "codex CLI ($CODEX_HOME) dropped a lifecycle hooks block, and a HIMMEL-OWNED plugin carries the root-level 'description' that triggers it —${himmel_hit} — GUARDRAILS MAY BE OFF, do not route work to the codex CLI lane until fixed. $upgrade_note $scope_note$scan_note"
    elif [ -n "$upstream_hit" ]; then
      emit hook-failure \
        "codex CLI ($CODEX_HOME) dropped a lifecycle hooks block. Upstream cache candidate(s) carrying a root-level 'description':${upstream_hit}. The log row names NO path, so this is NOT correlated to the failing manifest — himmel's guardrails are NOT proven unaffected. Do not route to the codex CLI lane until ownership is confirmed. $upgrade_note $scope_note$scan_note"
    elif [ "$desc_scan" != "ok" ]; then
      emit hook-failure \
        "codex CLI ($CODEX_HOME) dropped a lifecycle hooks block (codex_core_plugins::manifest 'load_plugins_from_layer_stack: ignoring hooks'), and the plugin cache could NOT be scanned (jq absent, no cache dir, or an unreadable/unparseable hooks.json) — offender unidentified. Do not route to the codex CLI lane until confirmed. $scope_note"
    else
      emit hook-failure \
        "codex CLI ($CODEX_HOME) dropped a lifecycle hooks block (codex_core_plugins::manifest 'load_plugins_from_layer_stack: ignoring hooks'), but no plugin-cache hooks.json carries a root-level 'description' — cause unidentified, inspect $CODEX_HOME/plugins/cache/**/hooks.json by hand. Do not route to the codex CLI lane until confirmed. $scope_note"
    fi
  fi
  [ "$skill_hits" -gt 0 ] && emit skill-truncation \
    "codex truncated $skill_hits skill/plugin prompt field(s) in the current session (codex_core_plugins::manifest 'defaultPrompt ... at most N chars / maximum of N prompts') — skill content silently dropped"
fi

if [ -n "$newest_jsonl" ] && command -v jq >/dev/null 2>&1; then
  waw_bytes="$(jq -rn '[inputs | .. | strings | select(test("# Where are we")) | utf8bytelength] | max // 0' "$newest_jsonl" 2>/dev/null || echo 0)"
  waw_bytes="${waw_bytes//[^0-9]/}"; waw_bytes="${waw_bytes:-0}"
  if [ "$waw_bytes" -gt "$BUDGET" ]; then
    emit where-are-we-oversized \
      "the _where-are-we context injected into the most recent codex session is ${waw_bytes} bytes (budget ${BUDGET})"
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_SET_FILE="$SCRIPT_DIR/himmel-plugin-set.conf"
plugin_set_field() { tr -d '\r' < "$PLUGIN_SET_FILE" 2>/dev/null | awk -F': *' -v k="$1" '$1==k{print $2; exit}'; }
config_state() {
  awk '
    function hdrkey(l,   i, n, c, q, o) {
      n = length(l); q = ""; o = ""
      for (i = 1; i <= n; i++) {
        c = substr(l, i, 1)
        if (q == "\"" && c == "\\") { o = o c substr(l, i + 1, 1); i++; continue }
        if (q == "" && (c == "\"" || c == "\047")) { q = c; continue }
        if (q != "" && c == q) { q = ""; continue }
        if (q == "" && c == ".") { o = o "\034"; continue }
        if (q == "" && c ~ /[[:space:]]/) continue
        o = o c
      }
      return o
    }
    function nocomment(l,   i, n, c, q, o) {
      n = length(l); q = ""; o = ""
      for (i = 1; i <= n; i++) {
        c = substr(l, i, 1)
        if (q == "" && c == "#") break
        if (q == "\"" && c == "\\") { o = o c substr(l, i + 1, 1); i++; continue }
        if (c == "\"" || c == "\047") { if (q == "") q = c; else if (q == c) q = "" }
        o = o c
      }
      return o
    }
    ml != "" { t = $0; if (gsub(ml, "", t) % 2) ml = ""; next }
    /^[[:space:]]*\[/ {
      s = $0; sub(/^[[:space:]]*\[/, "", s); sub(/\][[:space:]]*(#.*)?$/, "", s)
      cur = hdrkey(s)
      if (cur ~ /^marketplaces\034/) print "market " substr(cur, 14)
    }
    !/^[[:space:]]*\[/ && cur ~ /^plugins\034/ &&/^[[:space:]]*enabled[[:space:]]*=[[:space:]]*true[[:space:]]*(#.*)?$/ { print "enabled " substr(cur, 9) }
    { t = nocomment($0)
      if (gsub(/"""/, "", t) % 2) ml = "\"\"\""
      else { t = nocomment($0); if (gsub(/\047\047\047/, "", t) % 2) ml = "\047\047\047" } }
  ' "$1" 2>/dev/null
}

want_market="$(plugin_set_field marketplace)"
want_plugins="$(plugin_set_field default)"
project_only=0
plugin_dirs=("$CODEX_HOME/plugins/cache/${want_market:-none}"/*/*/)
if [ -n "$want_market" ] && [ ! -d "${plugin_dirs[0]}" ] && [ -f "$SCRIPT_DIR/../lib/user-scope-install.sh" ]; then
  scope_rc=0
  bash "$SCRIPT_DIR/../lib/user-scope-install.sh" || scope_rc=$?
  [ "$scope_rc" -ne 1 ] || project_only=1
fi
if [ -z "$want_market" ] || [ -z "$want_plugins" ]; then
  emit plugin-presence-unchecked \
    "codex CLI ($CODEX_HOME): cannot read the expected himmel plugin set from $PLUGIN_SET_FILE (missing, unreadable, or empty) — plugin registration NOT verified, so himmel's guardrails may not be loaded. $scope_note"
else
  cfg="$CODEX_HOME/config.toml"
  cfg_state=""; cfg_note=""
  if [ -r "$cfg" ]; then cfg_state="$(config_state "$cfg")"; else cfg_note=" $cfg is missing or unreadable."; fi
  market_missing=""; plugins_missing=""
  cfg_has() { grep -qxF "$1" <<< "$cfg_state"; }
  cfg_has "market $want_market" || market_missing=1
  if [ "$project_only" = 1 ] && [ -n "$market_missing" ] && ! grep -q "^enabled .*@$want_market\$" <<< "$cfg_state"; then
    want_plugins=""; market_missing=""
  fi
  for p in $want_plugins; do
    cfg_has "enabled $p@$want_market" || plugins_missing="$plugins_missing $p@$want_market"
  done
  if [ -n "$market_missing" ] || [ -n "$plugins_missing" ]; then
    what=""
    [ -z "$market_missing" ] || what="marketplace '$want_market' is not registered"
    [ -z "$plugins_missing" ] || what="${what:+$what; }plugin(s) not registered+enabled:${plugins_missing}"
    alarm=""
    if [ -n "$market_missing" ] || [ "${plugins_missing#*himmel-ops@}" != "$plugins_missing" ]; then
      alarm=" GUARDRAILS MAY BE OFF — himmel's hooks are not loaded; do not route work to the codex CLI lane until fixed."
    fi
    emit plugin-unregistered \
      "codex CLI ($CODEX_HOME) has lost part of its himmel plugin registration: $what.${cfg_note}${alarm} No log row is written for a plugin that never loads, so the checks above cannot see this. Fix: re-run scripts/codex/install-himmel-codex.sh (idempotent; only ever adds), then restart codex. $scope_note"
  fi
fi

[ "$findings" -gt 0 ] && exit 1
exit 0
