#!/usr/bin/env bash
# Hermetic tests for startup-health.sh.
# No real Codex install: each case builds a temp CODEX_HOME with a synthetic
# rollout .jsonl (names the session thread_id) + a synthetic logs_2.sqlite. The
# detector reads logs_2.sqlite by printable-run byte extraction (grep -aoE), NOT
# via a sqlite driver, so a plain text file carrying the real WARN message shapes
# is a faithful fixture. Asserts: healthy -> 0; each signal detected -> 1 + its
# WARN line; a marker under an OLD (non-current) thread_id does NOT fire (session
# scoping); oversized _where-are-we -> 1; missing CODEX_HOME -> 2; bad arg -> 2.
set -uo pipefail
export HIMMEL_USER_SCOPE_INSTALL=1

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DETECT="$SCRIPT_DIR/startup-health.sh"
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

NEW_TID="019f3c01-afbf-7ef3-a689-c5be6d9afde0"
OLD_TID="019f0000-0000-7000-8000-000000000000"

make_home() {
  local home="$TMP/$1" tid="$2" waw="$3"
  local dir="$home/sessions/2026/07/07"
  mkdir -p "$dir"
  local f="$dir/rollout-2026-07-07T11-56-16-$tid.jsonl"
  printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count"}}' > "$f"
  jq -cn --arg t "$waw" '{type:"response_item",payload:{type:"message",content:[{type:"text",text:$t}]}}' >> "$f"
  write_config "$home" all
  echo "$home"
}

PLUGIN_SET="$SCRIPT_DIR/himmel-plugin-set.conf"
set_field() { tr -d '\r' < "$1" | awk -F': *' -v k="$2" '$1==k{print $2; exit}'; }
MARKET="$(set_field "$PLUGIN_SET" marketplace)"
DEFAULT_PLUGINS="$(set_field "$PLUGIN_SET" default)"

write_config() {
  local home="$1" mode="$2" skip="${3:-}" cfg="$1/config.toml" p
  {
    printf 'model = "gpt-5"\n\n[marketplaces.openai-bundled]\nsource_type = "local"\n\n'
    printf '[plugins."browser@openai-bundled"]\nenabled = true\n\n'
    if [ "$mode" != empty ]; then
      [ "$mode" = nomarket ] || printf '[marketplaces.%s]\nsource_type = "local"\nsource = "/x/marketplace"\n\n' "$MARKET"
      for p in $DEFAULT_PLUGINS; do
        if [ "$mode" = skip ] && [ "$p" = "$skip" ]; then continue; fi
        printf '[plugins."%s@%s"]\n' "$p" "$MARKET"
        if [ "$mode" = disable ] && [ "$p" = "$skip" ]; then printf 'enabled = false\n\n'; else printf 'enabled = true\n\n'; fi
      done
    fi
  } > "$cfg"
}

db_hook_row()  { printf 'WARN codex_core_plugins::manifest session_loop{thread_id=%s}:submission_dispatch{}:turn: load_plugins_from_layer_stack: ignoring hooks: expected a string, string array, object, or object array; found object\n' "$1"; }
db_suggest_row() { printf 'WARN codex_core_plugins::manifest session_loop{thread_id=%s}:submission_dispatch{}:turn:built_tools.load_discoverable_tools:list_tool_suggest_discoverable_tools_with_auth:list_tool_suggest_discoverable_plugins: ignoring hooks: expected a string, string array, object, or object array; found object\n' "$1"; }
make_hooks() {
  local dir="$1/plugins/cache/$2"
  mkdir -p "$dir"
  if [ "$3" = "desc" ]; then
    printf '%s\n' '{"description":"x","hooks":{"SessionStart":[]}}' > "$dir/hooks.json"
  else
    printf '%s\n' '{"hooks":{"SessionStart":[]}}' > "$dir/hooks.json"
  fi
}
db_skill_row() { printf 'WARN codex_core_plugins::manifest session_loop{thread_id=%s}:built_tools: ignoring interface.defaultPrompt[0]: prompt must be at most 128 characters path=X/.codex-plugin/plugin.json\n' "$1"; }
db_noise_row() { printf 'INFO codex_core_skills::service session_loop{thread_id=%s}: skills cache cleared (0 entries)\n' "$1"; }

SMALL_WAW="<system-reminder>
_where-are-we

# Where are we

## In flight
(none)"

check_rc()   { if [ "$2" -eq "$1" ]; then pass "$3"; else fail "$3 (got exit $2)"; fi; }
want_line()  { if grepq "$2" "$1"; then pass "$3"; else fail "$3 (out: $2)"; fi; }

H="$(make_home healthy "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "healthy -> exit 0"
if [ -z "$out" ]; then pass "healthy -> no findings printed"; else fail "healthy printed: $out"; fi

H="$(make_home hookfail "$NEW_TID" "$SMALL_WAW")"
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "hook-failure -> exit 1"
want_line '^WARN hook-failure:' "$out" "hook-failure WARN line present"

H="$(make_home suggestnoise "$NEW_TID" "$SMALL_WAW")"
make_hooks "$H" "claude-plugins-official/hookify/local/hooks" desc
{ db_noise_row "$NEW_TID"; db_suggest_row "$NEW_TID"; db_suggest_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "suggestion-scan 'ignoring hooks' noise -> exit 0 (not a hook failure)"
if [ -z "$out" ]; then pass "suggestion-scan noise -> no findings printed"; else fail "suggestion noise printed: $out"; fi

H="$(make_home upstreamoffender "$NEW_TID" "$SMALL_WAW")"
make_hooks "$H" "claude-plugins-official/ralph-loop/1.0.0/hooks" desc
make_hooks "$H" "himmel/himmel-ops/0.4.0/hooks" clean
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "upstream candidate -> exit 1"
want_line 'ralph-loop' "$out" "upstream candidate names the plugin path"
want_line 'NOT correlated' "$out" "upstream candidate is not correlated to the failure"
if grepq "$out" 'safe to route'; then
  fail "upstream candidate must NOT declare the lane safe to route (out: $out)"
else
  pass "upstream candidate does not declare the lane safe (fail-closed)"
fi

H="$(make_home noscan "$NEW_TID" "$SMALL_WAW")"
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "unscannable cache -> exit 1"
want_line 'could NOT be scanned' "$out" "unscannable cache says so rather than asserting none found"

H="$(make_home casevariant "$NEW_TID" "$SMALL_WAW")"
mkdir -p "$H/plugins/cache/claude-plugins-official/casey/1.0.0/hooks"
printf '%s\n' '{"Description":"x","hooks":{"SessionStart":[]}}' > "$H/plugins/cache/claude-plugins-official/casey/1.0.0/hooks/hooks.json"
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "case-variant Description -> exit 1"
if grepq "$out" 'casey'; then
  fail "case-variant 'Description' must NOT be flagged as a description offender (out: $out)"
else
  pass "case-variant Description is not flagged (jq/serde case-sensitivity)"
fi

H="$(make_home badjson "$NEW_TID" "$SMALL_WAW")"
mkdir -p "$H/plugins/cache/himmel/himmel-ops/0.4.0/hooks"
printf '%s\n' '{"hooks":{ THIS IS NOT JSON' > "$H/plugins/cache/himmel/himmel-ops/0.4.0/hooks/hooks.json"
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "unparseable hooks.json -> exit 1"
want_line 'could NOT be scanned' "$out" "unparseable hooks.json marks the scan incomplete"

H="$(make_home partial "$NEW_TID" "$SMALL_WAW")"
make_hooks "$H" "claude-plugins-official/ralph-loop/1.0.0/hooks" desc
mkdir -p "$H/plugins/cache/claude-plugins-official/broken/1.0.0/hooks"
printf '%s\n' '{ nope' > "$H/plugins/cache/claude-plugins-official/broken/1.0.0/hooks/hooks.json"
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "candidate + unparseable file -> exit 1"
want_line 'ralph-loop' "$out" "still names the found candidate"
want_line 'INCOMPLETE' "$out" "admits the scan was incomplete alongside the candidate"

H="$(make_home himmeloffender "$NEW_TID" "$SMALL_WAW")"
make_hooks "$H" "himmel/himmel-ops/0.4.0/hooks" desc
{ db_noise_row "$NEW_TID"; db_hook_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "himmel-owned offender -> exit 1"
want_line 'GUARDRAILS MAY BE OFF' "$out" "himmel offender escalates the finding"
want_line 'himmel-ops' "$out" "himmel offender names the plugin path"

H="$(make_home skilltrunc "$NEW_TID" "$SMALL_WAW")"
{ db_skill_row "$NEW_TID"; db_skill_row "$NEW_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "skill-truncation -> exit 1"
want_line '^WARN skill-truncation:.*2 skill' "$out" "skill-truncation counts 2"

H="$(make_home scoping "$NEW_TID" "$SMALL_WAW")"
mkdir -p "$H/sessions/2026/07/01"
printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count"}}' > "$H/sessions/2026/07/01/rollout-2026-07-01T00-00-00-$OLD_TID.jsonl"
{ db_hook_row "$OLD_TID"; db_skill_row "$OLD_TID"; } > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "stale-only markers (old tid) -> exit 0 (scoped out)"

BIG_WAW="<system-reminder>
# Where are we
$(printf 'x%.0s' $(seq 1 400))"
H="$(make_home bigwaw "$NEW_TID" "$BIG_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" WHERE_ARE_WE_BUDGET_BYTES=200 bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "oversized where-are-we -> exit 1"
want_line '^WARN where-are-we-oversized:' "$out" "where-are-we-oversized line present"
rc=0; out="$(CODEX_HOME="$H" WHERE_ARE_WE_BUDGET_BYTES=100000 bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "big block under generous budget -> exit 0"

reg_case() {
  local h; h="$(make_home "$1" "$NEW_TID" "$SMALL_WAW")"
  db_noise_row "$NEW_TID" > "$h/logs_2.sqlite"
  write_config "$h" "$2" "${3:-}"
  rc=0; out="$(CODEX_HOME="$h" bash "$DETECT" 2>&1)" || rc=$?
}
reg_case regall all
check_rc 0 "$rc" "fully registered set -> exit 0"
reg_case regnotelegram skip telegram-himmel
check_rc 0 "$rc" "Telegram absent -> exit 0"

H="$(make_home regnocfg "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"; rm -f "$H/config.toml"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "no config.toml -> exit 1"
want_line '^WARN plugin-unregistered:' "$out" "no config.toml -> plugin-unregistered finding"
want_line 'config.toml' "$out" "no config.toml names the missing file"

reg_case regempty empty
check_rc 1 "$rc" "total registration loss -> exit 1"
want_line '^WARN plugin-unregistered:' "$out" "total loss -> plugin-unregistered finding"
for p in $DEFAULT_PLUGINS; do want_line "$p@$MARKET" "$out" "total loss names $p@$MARKET"; done
want_line "marketplace '$MARKET'" "$out" "total loss names the missing marketplace"
want_line 'GUARDRAILS MAY BE OFF' "$out" "total loss escalates to GUARDRAILS MAY BE OFF"
want_line 'codex CLI' "$out" "finding names the surface (codex CLI)"
want_line 'other lanes are separate surfaces' "$out" "finding scopes itself to the codex CLI"
if grepq "$out" 'luna-correlate'; then fail "the opt-in --all extras must NOT be required (out: $out)"; else pass "opt-in extras are not required"; fi

reg_case regnomarket nomarket
check_rc 1 "$rc" "marketplace missing -> exit 1"
want_line "marketplace '$MARKET'" "$out" "marketplace missing is named"
want_line 'GUARDRAILS MAY BE OFF' "$out" "marketplace missing escalates"

reg_case regdisabled disable himmel-ops
check_rc 1 "$rc" "himmel-ops disabled -> exit 1"
want_line "himmel-ops@$MARKET" "$out" "disabled himmel-ops is named"
want_line 'GUARDRAILS MAY BE OFF' "$out" "himmel-ops missing escalates (it carries the hooks)"
if grepq "$out" "handover@$MARKET"; then fail "a plugin that IS enabled must not be named missing (out: $out)"; else pass "only the missing plugin is named (per-plugin, not all-or-nothing)"; fi

reg_case regpartial skip handover
check_rc 1 "$rc" "handover absent -> exit 1"
want_line "handover@$MARKET" "$out" "absent handover is named"
if grepq "$out" 'GUARDRAILS MAY BE OFF'; then fail "a lost non-guardrail plugin must not claim guardrails are off (out: $out)"; else pass "non-guardrail loss does not cry GUARDRAILS MAY BE OFF"; fi

H="$(make_home regforeign "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
sed "s/\"himmel-ops@$MARKET\"/\"himmel-ops@other\"/" "$H/config.toml" > "$H/config.toml.new" && mv "$H/config.toml.new" "$H/config.toml"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "himmel-ops only under another marketplace -> exit 1"
want_line "himmel-ops@$MARKET" "$out" "foreign-marketplace himmel-ops does not satisfy the requirement"

mlno=0
for q in '"""' "'''"; do
  mlno=$((mlno + 1))
  reg_case "regml$mlno" skip himmel-ops
  printf 'note = %s\n[plugins."himmel-ops@%s"]\nenabled = true\n%s\n' "$q" "$MARKET" "$q" >> "$TMP/regml$mlno/config.toml"
  rc=0; out="$(CODEX_HOME="$TMP/regml$mlno" bash "$DETECT" 2>&1)" || rc=$?
  check_rc 1 "$rc" "himmel-ops registered only inside a $q string -> exit 1"
  want_line "himmel-ops@$MARKET" "$out" "himmel-ops inside a $q string is still reported missing"
done

for cm in '# stray """ in a full-line comment' 'x = "a" # trailing """ comment'; do
  H="$(make_home regcomment "$NEW_TID" "$SMALL_WAW")"
  db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
  { printf '%s\n' "$cm"; cat "$H/config.toml"; } > "$H/config.toml.new" && mv "$H/config.toml.new" "$H/config.toml"
  rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
  check_rc 0 "$rc" "triple quotes inside a comment ($cm) do not hide later registrations -> exit 0"
done

H="$(make_home regspacekey "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
sed "s/\"himmel-ops@$MARKET\"/\"himmel- ops@$MARKET\"/" "$H/config.toml" > "$H/config.toml.new" && mv "$H/config.toml.new" "$H/config.toml"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "whitespace inside a quoted key is not stripped -> himmel-ops reported missing"
want_line "himmel-ops@$MARKET" "$out" "space-in-key does not satisfy himmel-ops"

H="$(make_home regliteral "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
sed "s/\"himmel-ops@$MARKET\"/'himmel-ops@$MARKET'/" "$H/config.toml" > "$H/config.toml.new" && mv "$H/config.toml.new" "$H/config.toml"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "literal-quoted header is the same registration -> exit 0"

reg_case regqdotplug skip himmel-ops
printf '["plugins.himmel-ops@%s"]\nenabled = true\n' "$MARKET" >> "$TMP/regqdotplug/config.toml"
rc=0; out="$(CODEX_HOME="$TMP/regqdotplug" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "quoted-dotted top-level plugin key is not a registration -> exit 1"
want_line "himmel-ops@$MARKET" "$out" "quoted-dotted plugin key still reports himmel-ops missing"

reg_case regqdotmkt nomarket
printf '["marketplaces.%s"]\nsource_type = "local"\n' "$MARKET" >> "$TMP/regqdotmkt/config.toml"
rc=0; out="$(CODEX_HOME="$TMP/regqdotmkt" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "quoted-dotted top-level marketplace key is not a registration -> exit 1"
want_line "marketplace '$MARKET' is not registered" "$out" "quoted-dotted marketplace key still reports the marketplace missing"

reg_case regqseg skip himmel-ops
printf '["plugins"."himmel-ops@%s"]\nenabled = true\n' "$MARKET" >> "$TMP/regqseg/config.toml"
rc=0; out="$(CODEX_HOME="$TMP/regqseg" bash "$DETECT" 2>&1)" || rc=$?
check_rc 0 "$rc" "quoted segments around an unquoted dot are still the nested registration -> exit 0"

H="$TMP/regnosession"; mkdir -p "$H"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"; write_config "$H" empty
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?
check_rc 1 "$rc" "no session, lost registration -> exit 1"
want_line '^WARN plugin-unregistered:' "$out" "registration check does not depend on a session"

mkdir -p "$TMP/derive"
cp "$DETECT" "$TMP/derive/startup-health.sh"
printf 'marketplace: himmel\ndefault: zzz-only-plugin\nall-extra: x\n' > "$TMP/derive/himmel-plugin-set.conf"
H="$(make_home derived "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$TMP/derive/startup-health.sh" 2>&1)" || rc=$?
check_rc 1 "$rc" "custom data file: its plugin absent -> exit 1"
want_line 'zzz-only-plugin@himmel' "$out" "the finding names the plugin the DATA FILE requires"
if grepq "$out" 'himmel-ops'; then fail "detector still requires a plugin the data file does not list (out: $out)"; else pass "no second hardcoded copy of the plugin set"; fi
printf '[marketplaces.himmel]\nsource_type = "local"\n\n[plugins."zzz-only-plugin@himmel"]\nenabled = true\n' > "$H/config.toml"
rc=0; out="$(CODEX_HOME="$H" bash "$TMP/derive/startup-health.sh" 2>&1)" || rc=$?
check_rc 0 "$rc" "custom data file: its plugin present -> exit 0"

mkdir -p "$TMP/nodata"; cp "$DETECT" "$TMP/nodata/startup-health.sh"
H="$(make_home nodatafile "$NEW_TID" "$SMALL_WAW")"
db_noise_row "$NEW_TID" > "$H/logs_2.sqlite"
rc=0; out="$(CODEX_HOME="$H" bash "$TMP/nodata/startup-health.sh" 2>&1)" || rc=$?
check_rc 1 "$rc" "data file missing -> exit 1 (fail closed)"
want_line '^WARN plugin-presence-unchecked:' "$out" "data file missing -> plugin-presence-unchecked, not a clean pass"

rc=0; out="$(CODEX_HOME="$TMP/nope/.codex" bash "$DETECT" 2>&1)" || rc=$?
check_rc 2 "$rc" "missing CODEX_HOME -> exit 2"

rc=0; CODEX_HOME="$H" bash "$DETECT" --bogus >/dev/null 2>&1 || rc=$?
check_rc 2 "$rc" "unknown arg -> exit 2"

if command -v python3 >/dev/null 2>&1; then
  TID_A="019f3c01-aaaa-7ef3-a689-c5be6d9afde0"
  TID_B="019f3c01-bbbb-7ef3-a689-c5be6d9afde0"
  mkdb() { python3 -I - "$1" "$2" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
if sys.argv[2] == "good":
    con.execute("CREATE TABLE logs (level TEXT, target TEXT, feedback_log_body TEXT)")
else:
    con.execute("CREATE TABLE logs (msg TEXT)")
con.commit(); con.close()
PY
  }
  H="$(make_home sqlite2 "$TID_B" "$SMALL_WAW")"
  cp "$H/sessions/2026/07/07/rollout-2026-07-07T11-56-16-$TID_B.jsonl" "$H/sessions/2026/07/07/rollout-2026-07-07T11-50-00-$TID_A.jsonl"
  mkdb "$H/logs_2.sqlite" good
  python3 -I - "$H/logs_2.sqlite" "$(db_hook_row "$TID_A")" "$(db_skill_row "$TID_B")" <<'PY'
import os, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA journal_mode=WAL"); con.execute("PRAGMA wal_autocheckpoint=0")
con.execute("INSERT INTO logs VALUES ('WARN','codex_core_plugins::manifest',?)", (sys.argv[2],))
con.execute("INSERT INTO logs VALUES ('WARN','codex_core_plugins::manifest',?)", (sys.argv[3],))
con.commit()
os._exit(0)  # leave the WAL uncheckpointed
PY
  if [ -s "$H/logs_2.sqlite-wal" ]; then pass "fixture rows live only in an uncheckpointed -wal"; else fail "fixture has no -wal"; fi
  rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id "$TID_A" 2>&1)" || rc=$?
  want_line '^WARN hook-failure:' "$out" "WAL row found for session A via --thread-id"
  if grepq "$out" '^WARN skill-truncation:'; then fail "session A reported session B's warning (out: $out)"; else pass "session A does not see session B's warning"; fi
  rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id "$TID_B" 2>&1)" || rc=$?
  want_line '^WARN skill-truncation:' "$out" "WAL row found for session B via --thread-id"
  if grepq "$out" '^WARN hook-failure:'; then fail "session B reported session A's warning (out: $out)"; else pass "session B does not see session A's warning"; fi

  H="$(make_home sqlitebad "$TID_A" "$SMALL_WAW")"
  mkdb "$H/logs_2.sqlite" bad
  rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id "$TID_A" 2>&1)" || rc=$?
  want_line 'unknown' "$out" "wrong SQLite schema -> unknown"
  if grepq "$out" '^ok'; then fail "unreadable schema printed ok"; else pass "unreadable schema never ok"; fi
  check_rc 1 "$rc" "wrong SQLite schema -> exit 1 (not a clean pass)"
  printf 'SQLite format 3\0garbage-not-a-db' > "$H/logs_2.sqlite"
  rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id "$TID_A" 2>&1)" || rc=$?
  want_line 'unknown' "$out" "corrupt SQLite file -> unknown"
else
  echo "  skip: python3 absent (SQLite cases)"
fi

H="$(make_home emptytid "$NEW_TID" "$SMALL_WAW")"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id= 2>&1)" || rc=$?
check_rc 2 "$rc" "empty --thread-id= on a valid home -> exit 2 (never the newest session)"
want_line 'must not be empty' "$out" "empty --thread-id= names the rejection"
rc=0; out="$(CODEX_HOME="$H" bash "$DETECT" --thread-id "" 2>&1)" || rc=$?
check_rc 2 "$rc" "empty --thread-id '' on a valid home -> exit 2 (never the newest session)"
want_line 'must not be empty' "$out" "empty --thread-id '' names the rejection"

H="$(make_home projonly "$NEW_TID" "$SMALL_WAW")"
mkdir -p "$TMP/projhome"
printf '[marketplaces.other]\nsource = "x"\n' > "$H/config.toml"
health() { rc=0; out="$(unset HIMMEL_USER_SCOPE_INSTALL HIMMELCTL_CACHE_DIR CLAUDE_CONFIG_DIR; HOME="$TMP/projhome" CODEX_HOME="$H" bash "$DETECT" 2>&1)" || rc=$?; }
health
check_rc 0 "$rc" "project install, Codex never set up for every project -> exit 0"
mkdir -p "$H/plugins/cache/$MARKET/himmel-ops"
health
check_rc 0 "$rc" "project install, only an empty plugin folder is there -> exit 0"
mkdir -p "$H/plugins/cache/$MARKET/himmel-ops/1.0.0"
health
check_rc 1 "$rc" "project install, but the plugins were set up once and are lost -> exit 1"
want_line '^WARN plugin-unregistered:' "$out" "the lost set-up is named"

echo ""
if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "FAIL ($fails)"; exit 1; fi
