#!/usr/bin/env bash
# test-profile-settings.sh -- profile-settings.sh names the generated
# settings file by a hash of the resolved JSON, so two checkouts whose
# plugin-profiles.json differ cannot rewrite a file an armed relaunch already
# points at. Scratch HOME/dir only; never touches ~/.himmel/launch-profiles.
# Usage: bash scripts/lanes/test-profile-settings.sh   (bash 3.2-safe)
# shellcheck disable=SC2015  # ok() cannot fail; A && ok || bad is the intended guard
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
PS="$HERE/profile-settings.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/profile-settings.XXXXXX") && [ -d "$TMP" ] || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/profiles"
FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

python3 - "$HERE/plugin-profiles.json" "$TMP/registry-b.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["user"]["enable"] = d["profiles"]["user"]["enable"] + ["hallmark@himmel"]
json.dump(d, open(sys.argv[2], "w"))
E

A1=$(bash "$PS" user); rc=$?
[ "$rc" = 0 ] && ok "T1 resolves rc=0" || bad "T1 rc=$rc"
case "$A1" in */user.json) ok "T1 basename stays <profile>.json" ;; *) bad "T1 basename: $A1" ;; esac
A1_BEFORE=$(cat "$A1")

A2=$(bash "$PS" user)
[ "$A1" = "$A2" ] && ok "T2 same content -> same path (stable)" || bad "T2 path moved: $A1 vs $A2"

B=$(PLUGIN_PROFILES_REGISTRY="$TMP/registry-b.json" bash "$PS" user); rc=$?
[ "$rc" = 0 ] && ok "T3 registry B resolves" || bad "T3 rc=$rc"
[ "$B" != "$A1" ] && ok "T3 different content -> different path" || bad "T3 same path for different content: $B"
[ "$(cat "$A1")" = "$A1_BEFORE" ] && ok "T4 first file untouched by the second resolution" || bad "T4 first file was rewritten"
cmp -s "$A1" "$B"; cmp_rc=$?
[ -f "$B" ] && [ "$cmp_rc" = 1 ] && ok "T4 second file holds the second content" || bad "T4 second file missing, equal or cmp error (rc=$cmp_rc)"

bash "$PS" no-such-profile >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "T5 unknown profile fails closed (rc=2)" || bad "T5 rc=$rc"

M=$(bash "$PS" chief --mcp-config); rc=$?
[ "$rc" = 0 ] && ok "T6 chief --mcp-config rc=0" || bad "T6 rc=$rc"
case "$M" in */chief.mcp.json) ok "T6 basename is <profile>.mcp.json" ;; *) bad "T6 basename: $M" ;; esac
if [ "$(python3 -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1]))["mcpServers"])))' "$M" 2>/dev/null)" = qmd ]; then
    ok "T6 file holds exactly the profile's servers (qmd)"
else bad "T6 file content wrong: $M"; fi
if [ "$(stat -c %a "$M" 2>/dev/null || stat -f %Lp "$M")" = 600 ] && [ "$(stat -c %a "${M%/*}" 2>/dev/null || stat -f %Lp "${M%/*}")" = 700 ]; then
    ok "T6 mcp file is 0600 in a 0700 dir (inline credentials)"
else bad "T6 mcp file/dir permissions are not 600/700: $M"; fi
N=$(bash "$PS" user --mcp-config); rc=$?
[ "$rc" = 0 ] && [ -z "$N" ] && ok "T7 profile without mcpServers: empty output, rc=0" || bad "T7 rc=$rc out=[$N]"
bash "$PS" no-such-profile --mcp-config >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "T8 unknown profile --mcp-config fails closed (rc=2)" || bad "T8 rc=$rc"

python3 - "$HERE/plugin-profiles.json" "$TMP/registry-c.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["chief"]["mcpServers"] = ["qmd", "no-such-server-5310"]
json.dump(d, open(sys.argv[2], "w"))
E
PLUGIN_PROFILES_REGISTRY="$TMP/registry-c.json" bash "$PS" chief >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "T9 undefined mcp server: settings still resolve (rc=0)" || bad "T9 settings rc=$rc"
O=$(PLUGIN_PROFILES_REGISTRY="$TMP/registry-c.json" bash "$PS" chief --mcp-config 2>/dev/null); rc=$?
[ "$rc" = 2 ] && [ -z "$O" ] && ok "T9 undefined mcp server: --mcp-config fails closed (rc=2, no path)" || bad "T9 mcp rc=$rc out=[$O]"

RH="$TMP/readiness-home"; mkdir -p "$RH/.claude"
rprof() { HOME="$RH" CLAUDE_CONFIG_DIR="$RH/.claude" bash "$PS" "$@"; }
R=$(rprof readiness); rc=$?
[ "$rc" = 0 ] && ok "T10 readiness resolves rc=0" || bad "T10 rc=$rc out=[$R]"
case "$R" in */readiness.json) ok "T10 basename is readiness.json" ;; *) bad "T10 basename: $R" ;; esac
if python3 - "$R" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
p = d["permissions"]
assert p["allow"] == ["mcp__readiness__inspect", "mcp__readiness__act"], p["allow"]
assert sorted(p["deny"]) == sorted(["Agent", "Artifact", "Bash", "Edit", "Glob", "Grep", "NotebookEdit", "Read", "WebFetch", "WebSearch", "Write"]), p["deny"]
assert not any(k in d for k in ("autoMode", "disableWorkflows")), list(d)
on = sorted(k for k, v in d["enabledPlugins"].items() if v)
assert on == ["handover@himmel", "himmel-ops@himmel", "qmd@himmel"], on
E
then ok "T10 settings: exactly the two grants, every native tool denied, floor plugins only"
else bad "T10 settings content wrong: $R"; fi
RM=$(rprof readiness --mcp-config); rc=$?
[ "$rc" = 0 ] && ok "T11 readiness --mcp-config rc=0" || bad "T11 rc=$rc out=[$RM]"
case "$RM" in */readiness.mcp.json) ok "T11 basename is readiness.mcp.json" ;; *) bad "T11 basename: $RM" ;; esac
[ "$(tr -d ' \n' < "$RM" 2>/dev/null)" = '{"mcpServers":{}}' ] && ok "T11 static config holds NO server (the adapter config is launcher-generated)" || bad "T11 config: $(cat "$RM" 2>/dev/null)"
python3 - "$HERE/plugin-profiles.json" "$TMP/registry-d.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
if "readiness" in d["profiles"]: d["profiles"]["readiness"]["gateAllow"] = True
json.dump(d, open(sys.argv[2], "w"))
E
E12=$(PLUGIN_PROFILES_REGISTRY="$TMP/registry-d.json" rprof readiness 2>&1 >/dev/null); rc=$?
case "$E12" in *'registry invalid'*readiness*gateAllow*) [ "$rc" = 2 ] && ok "T12 readiness widened with gateAllow fails closed (rc=2, names the registry error)" || bad "T12 rc=$rc" ;; *) bad "T12 wrong refusal reason (rc=$rc): $E12" ;; esac
python3 - "$HERE/plugin-profiles.json" "$TMP/registry-e.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
if "readiness" in d["profiles"]: d["profiles"]["readiness"]["mcpServers"] = ["qmd"]
json.dump(d, open(sys.argv[2], "w"))
E
E12=$(PLUGIN_PROFILES_REGISTRY="$TMP/registry-e.json" rprof readiness --mcp-config 2>&1 >/dev/null); rc=$?
case "$E12" in *'registry invalid'*readiness*mcpServers*) [ "$rc" = 2 ] && ok "T12 readiness with a named MCP server fails closed (rc=2, names the registry error)" || bad "T12 mcp rc=$rc" ;; *) bad "T12 mcp wrong refusal reason (rc=$rc): $E12" ;; esac
for list in readiness,worker-impl worker-impl,readiness; do
    E13=$(cd "$RH" && HOME="$RH" CLAUDE_CONFIG_DIR="$RH/.claude" node "$HERE/plugin-profiles.mjs" "$list" 2>&1 >/dev/null); rc=$?
    case "$E13" in *'cannot be composed'*) [ "$rc" = 2 ] && ok "T13 $list refuses to compose (rc=2)" || bad "T13 $list rc=$rc" ;; *) bad "T13 $list wrong refusal reason (rc=$rc): $E13" ;; esac
done

envof() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get("env"), sort_keys=True))' "$1"; }
for mode in '' --mcp-config; do
    E14=$(bash "$PS" maintainer-hooks ${mode:+"$mode"} 2>&1 >/dev/null); rc=$?
    case "$E14" in *'carries a maintainer grant'*) [ "$rc" = 4 ] && ok "T14 maintainer-hooks ${mode:-settings} refused rc=4" || bad "T14 ${mode:-settings} rc=$rc" ;;
        *) bad "T14 maintainer-hooks ${mode:-settings} not refused (rc=$rc): $E14" ;; esac
done
written=$(find "$HIMMEL_PROFILE_SETTINGS_DIR" -name 'maintainer-hooks.*' 2>/dev/null)
[ -z "$written" ] && ok "T14 no maintainer-hooks settings file written" || bad "T14 wrote $written"
WI=$(bash "$PS" worker-impl); rc=$?
[ "$rc" = 0 ] && [ "$(envof "$WI")" = null ] && ok "T14 worker-impl file carries no env block (control)" || bad "T14 worker-impl rc=$rc env=$(envof "$WI" 2>/dev/null)"

mkdir -p "$TMP/stub-lanes"
cp "$PS" "$TMP/stub-lanes/profile-settings.sh"
printf '%s\n' 'console.log("{\"env\":");' > "$TMP/stub-lanes/plugin-profiles.mjs"
O15=$(HIMMEL_PROFILE_SETTINGS_DIR="$TMP/stub-out" bash "$TMP/stub-lanes/profile-settings.sh" worker-impl 2>"$TMP/e15"); rc=$?
[ "$rc" = 2 ] && [ -z "$O15" ] && grep -q 'could not be checked for a maintainer grant' "$TMP/e15" && ok "T15 an uncheckable resolver output fails closed (rc=2, no path)" || bad "T15 rc=$rc out=[$O15]"

AM="$TMP/allow-maintainer"
AM_S=$(env -u CLAUDECODE HIMMEL_PROFILE_SETTINGS_DIR="$AM" bash "$PS" maintainer-hooks --allow-maintainer 2>"$TMP/e15a"); rc=$?
[ "$rc" = 0 ] && ok "T15a --allow-maintainer without CLAUDECODE: rc=0" || bad "T15a rc=$rc out=[$AM_S] err=$(cat "$TMP/e15a")"
case "$AM_S" in "$AM"/*/maintainer-hooks.json) [ -f "$AM_S" ] && ok "T15a prints the written settings path" || bad "T15a path not a file: $AM_S" ;; *) bad "T15a path: [$AM_S]" ;; esac
[ -f "$AM_S" ] && [ "$(envof "$AM_S" 2>/dev/null)" != null ] && ok "T15a the file carries the maintainer env block" || bad "T15a no env block in $AM_S"
AM_M=$(env -u CLAUDECODE HIMMEL_PROFILE_SETTINGS_DIR="$AM" bash "$PS" maintainer-hooks --mcp-config --allow-maintainer 2>/dev/null); rc=$?
case "$AM_M" in "$AM"/mcp-*/maintainer-hooks.mcp.json) [ "$rc" = 0 ] && [ -f "$AM_M" ] && ok "T15a --mcp-config --allow-maintainer writes the mcp file" || bad "T15a mcp rc=$rc" ;; *) bad "T15a mcp path: [$AM_M]" ;; esac
AMC="$TMP/allow-maintainer-claude"
AMC_O=$(CLAUDECODE=1 HIMMEL_PROFILE_SETTINGS_DIR="$AMC" bash "$PS" maintainer-hooks --allow-maintainer 2>"$TMP/e15b"); rc=$?
if [ "$rc" = 4 ] && [ -z "$AMC_O" ] && grep -q -- '--allow-maintainer refused inside a Claude session' "$TMP/e15b"; then ok "T15b --allow-maintainer with CLAUDECODE: rc=4, named refusal, no path"
else bad "T15b rc=$rc out=[$AMC_O] err=$(cat "$TMP/e15b")"; fi
AMC_O=$(CLAUDECODE=1 HIMMEL_PROFILE_SETTINGS_DIR="$AMC" bash "$PS" maintainer-hooks --mcp-config --allow-maintainer 2>/dev/null); rc=$?
[ "$rc" = 4 ] && [ -z "$AMC_O" ] && ok "T15b --mcp-config --allow-maintainer with CLAUDECODE: rc=4" || bad "T15b mcp rc=$rc out=[$AMC_O]"
[ -z "$(find "$AMC" -type f 2>/dev/null)" ] && ok "T15b no file written inside a Claude session" || bad "T15b wrote $(find "$AMC" -type f)"
CLAUDECODE=1 bash "$PS" maintainer-hooks >/dev/null 2>&1; rc=$?
[ "$rc" = 4 ] && ok "T15c without the flag the refusal is unchanged (rc=4)" || bad "T15c rc=$rc"

python3 - "$HERE/plugin-profiles.json" "$TMP/registry-f.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
for k in ("maintainer-hooks", "worker-impl"):
    d["profiles"][k]["_comment"] = "edited comment only"
json.dump(d, open(sys.argv[2], "w"))
E
P8_W=$(PLUGIN_PROFILES_REGISTRY="$TMP/registry-f.json" bash "$PS" worker-impl 2>/dev/null)
[ -n "$P8_W" ] && [ "$P8_W" = "$WI" ] && ok "P8 worker-impl resolves to the same path with an edited _comment" || bad "P8 worker-impl moved: [$P8_W] vs [$WI]"
P8_M=$(env -u CLAUDECODE PLUGIN_PROFILES_REGISTRY="$TMP/registry-f.json" HIMMEL_PROFILE_SETTINGS_DIR="$AM" bash "$PS" maintainer-hooks --allow-maintainer 2>/dev/null)
[ -n "$P8_M" ] && [ "$P8_M" = "$AM_S" ] && ok "P8 maintainer-hooks resolves to the same path with an edited _comment" || bad "P8 maintainer-hooks moved: [$P8_M] vs [$AM_S]"

if [ "$FAILED" -gt 0 ]; then echo "---"; echo "FAIL $FAILED case(s)"; exit 1; fi
echo "---"; echo "ALL PASS"
