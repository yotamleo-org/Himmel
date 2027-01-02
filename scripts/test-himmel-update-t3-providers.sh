#!/usr/bin/env bash
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }
src_scripts="$(dirname "$SCRIPT")"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-himmel-update-t3.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export CLAUDE_CONFIG_DIR="$TMP/no-claude-config"
export HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel"
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR" || exit 1
unset HIMMEL_UPDATE_CHANNEL HANDOVER_DIR HIMMEL_PROFILE T3CODE_HOME HIMMEL_CONFIG_DIR HIMMEL_FLAG_AGY_DESIGN_PROFILE HIMMEL_FLAGS_TSV
unset CODEX_HOME T3_PI_RESOLVER T3_PI_AGY_PROFILES T3_PI_CODEX_PROFILES T3_PI_EMPTY_OK PLUGIN_PROFILES_REGISTRY PLUGIN_PROFILES_ADAPTERS HIMMEL_PROFILE_REPO HIMMEL_REPO HIMMEL_PROFILE_SETTINGS_DIR T3_AP_REGISTRY T3_AP_PLUGIN_PROFILES T3_AP_ADAPTER T3_AP_BACKSTOP HIMMEL_AGY_SKILL_CACHE T3_CP_REGISTRY T3_CP_AGY_PROFILES HIMMEL_CODEX_PROFILE_ROOT HIMMEL_PROFILE_GC_DAYS HIMMEL_PROFILE_GC_REF_FILES

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }
has() { grep -q -- "$1" <<< "$2"; }
check_has() { if has "$2" "$3"; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got: $3"; fi; }
check_eq() { if [ "$2" = "$3" ]; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got '$3'"; fi; }

CLONE="$TMP/clone"
mkdir -p "$CLONE/scripts/guardrails" "$CLONE/scripts/lib" "$CLONE/scripts/t3/lib" "$CLONE/scripts/codex" "$CLONE/scripts/antigravity" "$CLONE/scripts/lanes" "$CLONE/scripts/himmelctl/lib" || exit 1
if ! { cp "$SCRIPT" "$CLONE/scripts/himmel-update.sh" \
    && cp "$src_scripts/guardrails/lib.sh"        "$CLONE/scripts/guardrails/lib.sh" \
    && cp "$src_scripts/lib/cadence-format.sh"    "$CLONE/scripts/lib/cadence-format.sh" \
    && cp "$src_scripts/lib/load-dotenv.sh"       "$CLONE/scripts/lib/load-dotenv.sh" \
    && cp "$src_scripts/lib/resolve-bun.sh"       "$CLONE/scripts/lib/resolve-bun.sh" \
    && cp "$src_scripts/lib/claude-version.sh"    "$CLONE/scripts/lib/claude-version.sh" \
    && cp "$src_scripts/lib/update-channel.sh"    "$CLONE/scripts/lib/update-channel.sh" \
    && cp "$src_scripts/lib/plugin-cache-drift.sh"    "$CLONE/scripts/lib/plugin-cache-drift.sh" \
    && cp "$src_scripts/t3/provider-instances.sh" "$CLONE/scripts/t3/provider-instances.sh" \
    && cp "$src_scripts/t3/thread-list.sh"          "$CLONE/scripts/t3/thread-list.sh" \
    && cp "$src_scripts/lib/redact.sh"              "$CLONE/scripts/lib/redact.sh" \
    && cp "$src_scripts/lib/handover-path.sh"       "$CLONE/scripts/lib/handover-path.sh" \
    && cp "$src_scripts/lib/subagent-caps.sh"     "$CLONE/scripts/lib/subagent-caps.sh" \
    && cp "$src_scripts/t3/antigravity-profiles.sh" "$CLONE/scripts/t3/antigravity-profiles.sh" \
    && cp "$src_scripts/t3/antigravity-profiles.json" "$CLONE/scripts/t3/antigravity-profiles.json" \
    && cp "$src_scripts/t3/lib/profile-skills.sh" "$CLONE/scripts/t3/lib/profile-skills.sh" \
    && cp "$src_scripts/himmelctl/lib/bypass-flags.json" "$CLONE/scripts/himmelctl/lib/bypass-flags.json" \
    && cp "$src_scripts/lib/flags.sh"             "$CLONE/scripts/lib/flags.sh" \
    && cp "$src_scripts/lib/flags.tsv"            "$CLONE/scripts/lib/flags.tsv" \
    && cp "$src_scripts/lib/prim.sh"              "$CLONE/scripts/lib/prim.sh" \
    && cp "$src_scripts/lib/sha256-bin.sh"        "$CLONE/scripts/lib/sha256-bin.sh" \
    && cp "$src_scripts/lib/chokepoint-seam-guard.sh" "$CLONE/scripts/lib/chokepoint-seam-guard.sh" \
    && cp "$src_scripts/chokepoints.json"         "$CLONE/scripts/chokepoints.json" \
    && cp "$src_scripts/lanes/plugin-profiles.json" "$CLONE/scripts/lanes/plugin-profiles.json" \
    && cp "$src_scripts/lanes/plugin-profiles.mjs" "$CLONE/scripts/lanes/plugin-profiles.mjs" \
    && cp "$src_scripts/lib/is-main.mjs"          "$CLONE/scripts/lib/is-main.mjs" \
    && git init --quiet "$CLONE"; }; then
    echo "FAIL: mock clone setup" >&2
    exit 1
fi

RESOLVER="$TMP/resolver.sh"
cat > "$RESOLVER" <<EOF
#!/bin/sh
[ "\${2:-}" = --mcp-config ] && exit 0
echo "$TMP/profiles/\$1.json"
EOF
chmod +x "$RESOLVER"
cp "$RESOLVER" "$CLONE/scripts/lanes/profile-settings.sh"
jq '.profiles = {"alpha": {}, "beta": {}}' "$src_scripts/lanes/plugin-profiles.json" > "$CLONE/scripts/lanes/plugin-profiles.json" || exit 1

EMPTY_PROFILES="$TMP/empty-list.sh"
cat > "$EMPTY_PROFILES" <<'STUB'
#!/bin/sh
[ "$1" = --list ] && exit 0
exit 2
STUB
chmod +x "$EMPTY_PROFILES"
AGY_REAL="$TMP/antigravity-profiles.real.sh"
cp "$CLONE/scripts/t3/antigravity-profiles.sh" "$AGY_REAL"
cp "$EMPTY_PROFILES" "$CLONE/scripts/t3/antigravity-profiles.sh"
cp "$EMPTY_PROFILES" "$CLONE/scripts/codex/codex-profiles.sh"

T3S="$HOME/.t3/userdata/settings.json"
seed() {
    mkdir -p "$(dirname "$1")"
    printf '%s\n' '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true}}}' > "$1"
}

run() {
    RC=0
    OUT="$(cd "$CLONE" && bash scripts/himmel-update.sh "$@" 2>&1)" || RC=$?
}
ids() { jq -r '.providerInstances | keys | join(",")' "$1"; }
baks() { find "$(dirname "$1")" -name 'settings.json.bak.*' | wc -l | tr -d ' '; }

echo "--only t3_providers: adds one claudeAgent_<profile> per profile"
seed "$T3S"
run --only t3_providers
check_eq  "exit 0" 0 "$RC"
check_eq  "one instance per profile, the hand-made one kept" "claudeAgent,claudeAgent_alpha,claudeAgent_beta" "$(ids "$T3S")"
check_eq  "launchArgs names the profile's settings file" "--settings $TMP/profiles/alpha.json" \
    "$(jq -r '.providerInstances.claudeAgent_alpha.config.launchArgs' "$T3S")"
check_has "status row reads updated" "t3_providers *updated" "$OUT"
check_eq  "a backup was written" 1 "$(baks "$T3S")"

echo "--only t3_providers: a second run changes nothing and says so"
before="$(cksum < "$T3S")"
run --only t3_providers
check_eq  "exit 0" 0 "$RC"
check_eq  "settings file bytes unchanged" "$before" "$(cksum < "$T3S")"
check_has "says no change" "no change" "$OUT"
check_has "status row reads up-to-date" "t3_providers *up-to-date" "$OUT"
check_eq  "no second backup" 1 "$(baks "$T3S")"

echo "--only t3_providers: T3CODE_HOME names the settings file"
seed "$TMP/t3alt/userdata/settings.json"
RC=0
OUT="$(cd "$CLONE" && T3CODE_HOME="$TMP/t3alt" \
    bash scripts/himmel-update.sh --only t3_providers 2>&1)" || RC=$?
check_eq  "exit 0" 0 "$RC"
check_eq  "the T3CODE_HOME file got the instances" "claudeAgent,claudeAgent_alpha,claudeAgent_beta" \
    "$(ids "$TMP/t3alt/userdata/settings.json")"

echo "--only t3_providers: no T3 settings file skips with one line"
rm -rf "$HOME/.t3"
run --only t3_providers
check_eq  "exit 0" 0 "$RC"
check_eq  "exactly one skip line" 1 "$(grep -c 'T3 provider instances: skipped' <<< "$OUT")"
check_has "status row reads skipped" "t3_providers *skipped" "$OUT"
check_eq  "no settings file created" no "$([ -e "$T3S" ] && echo yes || echo no)"

echo "--only t3_providers: jq missing skips with one line"
seed "$T3S"
NOJQ="$TMP/nojq-bin"
mkdir -p "$NOJQ"
for d in /usr/bin /bin; do
    for f in "$d"/*; do
        n="${f##*/}"
        [ "$n" = jq ] || [ -e "$NOJQ/$n" ] || ln -s "$f" "$NOJQ/$n" 2>/dev/null
    done
done
before="$(cksum < "$T3S")"
RC=0
OUT="$(cd "$CLONE" && PATH="$NOJQ" \
    bash scripts/himmel-update.sh --only t3_providers 2>&1)" || RC=$?
check_eq  "exit 0" 0 "$RC"
check_has "names jq in the skip line" "skipped (jq" "$OUT"
check_eq  "settings file untouched" "$before" "$(cksum < "$T3S")"

echo "--only t3_providers: a bypass-flag instance is refused, nothing written"
mkdir -p "$(dirname "$T3S")"
printf '%s\n' '{"providerInstances":{"x":{"driver":"claudeAgent","environment":{"EDIT_LIVE_SETTINGS_OK":"1"}}}}' > "$T3S"
before="$(cksum < "$T3S")"
run --only t3_providers
check_eq  "exit 1" 1 "$RC"
check_has "status row reads failed" "t3_providers *failed" "$OUT"
check_eq  "settings file untouched" "$before" "$(cksum < "$T3S")"

echo "--only t3_providers: exported T3_PI_PROFILES, T3_PI_RESOLVER and T3_PI_EMPTY_OK are ignored"
rm -rf "$HOME/.t3"
seed "$T3S"
RC=0
OUT="$(cd "$CLONE" && T3_PI_PROFILES="hijack" T3_PI_RESOLVER="$TMP/no-such-resolver.sh" T3_PI_EMPTY_OK="hijack" \
    bash scripts/himmel-update.sh --only t3_providers 2>&1)" || RC=$?
check_eq  "exit 0" 0 "$RC"
check_eq  "the live profile list was used, not the exported one" "claudeAgent,claudeAgent_alpha,claudeAgent_beta" "$(ids "$T3S")"

echo "U1 --only t3_providers: another settings folder is refused, nothing written"
rm -rf "$HOME/.t3"
seed "$T3S"
before="$(cksum < "$T3S")"
RC=0
OUT="$(cd "$CLONE" && HIMMEL_PROFILE_SETTINGS_DIR="$TMP/scratch-VALMARK" bash scripts/himmel-update.sh --only t3_providers 2>&1)" || RC=$?
check_eq  "U1 exit 1" 1 "$RC"
check_has "U1 status row reads failed" "t3_providers *failed" "$OUT"
check_has "U1 names the variable" "REFUSED - HIMMEL_PROFILE_SETTINGS_DIR " "$OUT"
check_eq  "U1 never prints its value" 0 "$(grep -c VALMARK <<< "$OUT")"
check_eq  "U1 settings file untouched" "$before" "$(cksum < "$T3S")"
check_eq  "U1 no backup" 0 "$(baks "$T3S")"
check_eq  "U1 the folder is not created" no "$([ -e "$TMP/scratch-VALMARK" ] && echo yes || echo no)"

cp "$AGY_REAL" "$CLONE/scripts/t3/antigravity-profiles.sh"
AGY_REG="$TMP/agy-registry.json"
printf '%s\n' '{"profiles":{"design":{"fromProfiles":[]}}}' > "$AGY_REG"
AGY_BACKSTOP="$TMP/agy-backstop.sh"
cat > "$AGY_BACKSTOP" <<'STUB'
#!/usr/bin/env bash
for d in "${T3CODE_HOME:-$HOME/.t3}"/userdata/providers/antigravity/*/; do
  [ -d "$d" ] || continue
  mkdir -p "$d/config"
  printf '{"himmel-antigravity-backstop":{}}' > "$d/config/hooks.json"
done
STUB
chmod +x "$AGY_BACKSTOP"
jq --slurpfile r "$AGY_REG" '.profiles = $r[0].profiles' "$src_scripts/t3/antigravity-profiles.json" > "$CLONE/scripts/t3/antigravity-profiles.json" || exit 1
cp "$AGY_BACKSTOP" "$CLONE/scripts/antigravity/install-antigravity-backstop.sh"
AGY_ROOT="$HOME/.t3/userdata/providers/antigravity"
runon() {
    RC=0
    OUT="$(cd "$CLONE" && HIMMEL_FLAG_AGY_DESIGN_PROFILE=1 bash scripts/himmel-update.sh "$@" 2>&1)" || RC=$?
}

echo "--only agy_profiles: the flag is off by default, one skipped line and nothing written"
rm -rf "$HOME/.t3"
seed "$T3S"
before="$(cksum < "$T3S")"
run --only agy_profiles
check_eq  "exit 0" 0 "$RC"
check_eq  "exactly one skip line" 1 "$(grep -c 'Antigravity profiles: skipped' <<< "$OUT")"
check_has "the skip line names the flag" "agy_design_profile" "$OUT"
check_has "status row reads skipped" "agy_profiles *skipped" "$OUT"
check_eq  "no provider home tree created" no "$([ -e "$AGY_ROOT" ] && echo yes || echo no)"
check_eq  "settings file untouched" "$before" "$(cksum < "$T3S")"

echo "--only agy_profiles: flag on, no T3 settings file skips with one line"
rm -rf "$HOME/.t3"
runon --only agy_profiles
check_eq  "exit 0" 0 "$RC"
check_eq  "exactly one skip line" 1 "$(grep -c 'Antigravity profiles: skipped' <<< "$OUT")"
check_eq  "no provider home tree created" no "$([ -e "$AGY_ROOT" ] && echo yes || echo no)"

echo "--only agy_profiles: flag on applies every registry profile and prints the lines missing from the operator's list"
seed "$T3S"
mkdir -p "$HOME/.himmel"; printf '{"t3":{"instance_narrow":["codex"]}}' > "$HOME/.himmel/config.json"
before="$(cksum < "$T3S")"
runon --only agy_profiles
check_eq  "exit 0" 0 "$RC"
homes=0
for h in "$AGY_ROOT"/*; do [ -d "$h" ] && homes=$((homes + 1)); done
check_eq  "one profile home exists" 1 "$homes"
RC=0
(cd "$CLONE" && bash scripts/t3/antigravity-profiles.sh --check --profile design >/dev/null 2>&1) || RC=$?
check_eq  "antigravity-profiles --check --profile design is rc 0" 0 "$RC"
check_has "the missing line is printed ready to paste" '"antigravity_design"' "$OUT"
check_has "the narrow list is the operator's to paste" "instance_narrow" "$OUT"
check_has "status row reads updated" "agy_profiles *updated" "$OUT"
check_eq  "the T3 settings file is not written by this step" "$before" "$(cksum < "$T3S")"

echo "--only agy_profiles: a second run changes nothing"
runon --only agy_profiles
check_eq  "exit 0" 0 "$RC"
check_has "status row reads up-to-date" "agy_profiles *up-to-date" "$OUT"
check_has "the list still lacks the id, so it is printed again" "instance_narrow" "$OUT"
for cfg in '{"t3":{"instance_narrow":["codex","antigravity_design"]}}' '{}'; do
    printf '%s' "$cfg" > "$HOME/.himmel/config.json"
    runon --only agy_profiles
    check_eq  "$cfg: exit 0" 0 "$RC"
    check_eq  "$cfg: nothing is said about the list" 0 "$(grep -c 'instance_narrow' <<< "$OUT")"
done
printf '{"t3":{"instance_narrow":[]}} {' > "$HOME/.himmel/config.json"
runon --only agy_profiles
check_eq  "a config that cannot be read: exit 0" 0 "$RC"
check_has "a config that cannot be read is named, not taken for no list" "config.json cannot be read, so the ids missing" "$OUT"
check_eq  "a config that cannot be read: no id is offered" 0 "$(grep -c 'add these ids' <<< "$OUT")"
rm -f "$HOME/.himmel/config.json"

echo "--only agy_profiles: flag off renews a home that exists and is out of date"
agy_skills="$(ls "$AGY_ROOT"/*/config/skills.json)"
agy_reg="$CLONE/scripts/t3/antigravity-profiles.json"
cp "$agy_reg" "$TMP/agy-registry.keep"
jq '.profiles += {"current":{"fromProfiles":[]},"missing":{"fromProfiles":[]}}' "$TMP/agy-registry.keep" > "$agy_reg"
(cd "$CLONE" && bash scripts/t3/antigravity-profiles.sh --apply --profile current >/dev/null 2>&1)
check_eq  "two homes are there, one current and one to be out of date" 2 "$(find "$AGY_ROOT" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
printf '{"entries":[]}\n' > "$agy_skills"
run --only agy_profiles
check_eq  "exit 0" 0 "$RC"
check_has "status row reads updated" "agy_profiles *updated" "$OUT"
check_has "only the home that is out of date is renewed" "renewing 1 home(s)" "$OUT"
check_has "it is the right one" "antigravity_design" "$OUT"
check_eq  "the current home is not named" 0 "$(grep -c 'antigravity_current' <<< "$OUT")"
check_eq  "the missing home is not made" 2 "$(find "$AGY_ROOT" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
RC=0
(cd "$CLONE" && bash scripts/t3/antigravity-profiles.sh --check --profile current >/dev/null 2>&1) || RC=$?
check_eq  "the current home still passes --check" 0 "$RC"
RC=0
(cd "$CLONE" && bash scripts/t3/antigravity-profiles.sh --check --profile design >/dev/null 2>&1) || RC=$?
check_eq  "the renewed home passes --check" 0 "$RC"
run --only agy_profiles
check_has "a current home is left alone" "agy_profiles *skipped" "$OUT"
cp "$TMP/agy-registry.keep" "$agy_reg"

echo "--only agy_profiles: a bad flag value is a failed row, not a silent off"
RC=0
OUT="$(cd "$CLONE" && HIMMEL_FLAG_AGY_DESIGN_PROFILE=maybe bash scripts/himmel-update.sh --only agy_profiles 2>&1)" || RC=$?
check_eq  "exit 1" 1 "$RC"
check_has "status row reads failed" "agy_profiles *failed" "$OUT"
check_has "names the bad value" "bad value" "$OUT"

echo "--only t3_providers after agy_profiles: the antigravity_design instance is added"
runon --only t3_providers
check_eq  "exit 0" 0 "$RC"
check_has "the profile instance is in T3's settings" "antigravity_design" "$(ids "$T3S")"

echo "full run order: agy_profiles runs before sync_t3_providers"
awk '/^ *"soft\|agy_profiles\|sync_agy_profiles\|/{a=NR} /^ *"soft\|t3_providers\|sync_t3_providers\|/{b=NR} END{exit !(a && b && a < b)}' "$SCRIPT"
check_eq  "the step is called before sync_t3_providers" 0 "$?"

echo "U2 full run order: the five plugin-changing calls come before sync_agy_profiles"
u2_target="$SCRIPT"
u2_agy="$(grep -n -E '^ *"soft\|agy_profiles\|sync_agy_profiles\|' "$u2_target" | head -n 1 | cut -d: -f1)"
for u2_name in sync_marketplaces install_missing_himmel_plugins update_installed_plugins refresh_drifted_plugin_caches reconcile_plugins; do
    u2_line="$(grep -n -E "^ *\"(hard|soft|chain|apart)\|[a-z_-]+\|$u2_name( apply)?\|" "$u2_target" | head -n 1 | cut -d: -f1)"
    check_eq "U2 $u2_name is called before sync_agy_profiles" yes \
        "$([ -n "$u2_line" ] && [ -n "$u2_agy" ] && [ "$u2_line" -lt "$u2_agy" ] && echo yes || echo no)"
done

echo "codex role skills: update refreshes stale installed skills once for all roles, --check only reads"
CX_ROOT="$TMP/codex-roles"
CX_STUB="$TMP/codex-stub.sh"
cat > "$CX_STUB" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --list) echo design; echo creative ;;
  --purposes) echo '{}' ;;
  --instance) echo '{"launchArgs":""}' ;;
  --check) [ -e "$CX_ROOT/fresh" ] && { echo "OK codex_$3"; exit 0; }; echo "NOT OK codex_$3; installed; skill a differs"; exit 1 ;;
  --apply) echo "$*" >> "$CX_ROOT/applied"; [ -n "${CX_STUCK:-}" ] || : > "$CX_ROOT/fresh" ;;
esac
STUB
chmod +x "$CX_STUB"
cp "$CX_STUB" "$CLONE/scripts/codex/codex-profiles.sh"
export CX_ROOT
cxrun() {
    RC=0
    OUT="$(cd "$CLONE" && CODEX_HOME='' bash scripts/himmel-update.sh "$@" 2>&1)" || RC=$?
}
applied() { cat "$CX_ROOT/applied" 2>/dev/null; }
cx_stale() { rm -f "$CX_ROOT/fresh" "$CX_ROOT/applied"; }
rm -rf "$HOME/.t3" "$CX_ROOT"
seed "$T3S"
mkdir -p "$CX_ROOT"
before="$(cksum < "$T3S")"
cxrun --check
check_eq  "--check refreshes nothing" "" "$(applied)"
check_eq  "--check leaves the settings file" "$before" "$(cksum < "$T3S")"
cxrun --only t3_providers
check_eq  "exit 0" 0 "$RC"
check_eq  "the stale role skills are refreshed once" "--apply" "$(applied)"
check_has "and both roles get their instances" "codex_creative,codex_design" "$(ids "$T3S")"
cx_stale
cxrun --only t3_providers
check_eq  "a refresh with no settings change: exit 0" 0 "$RC"
check_eq  "the role skills are refreshed again" "--apply" "$(applied)"
check_has "status row reads updated" "t3_providers *updated" "$OUT"
cx_stale
export CX_STUCK=1
cxrun --only t3_providers
unset CX_STUCK
check_eq  "role skills that stay stale: exit 1" 1 "$RC"
check_has "status row reads failed" "t3_providers *failed" "$OUT"
STATE_PY="$src_scripts/t3/fixtures/t3-state.py"
UD="$HOME/.t3/userdata"
cx_stale
python3 -I "$STATE_PY" make "$UD" working@codex_creative
printf '{"pid":%s,"startedAt":"2099-01-01T00:00:00.000Z"}\n' "$$" > "$UD/server-runtime.json"
cxrun --only t3_providers
check_eq  "a working Codex role defers the refresh" "" "$(applied)"
check_has "status row names the shared skills" "t3_providers *waiting .*shared Codex role skills" "$OUT"
python3 -I "$STATE_PY" make "$UD" idle
cxrun --only t3_providers
check_eq  "the next idle update refreshes once" "--apply" "$(applied)"
cp "$EMPTY_PROFILES" "$CLONE/scripts/codex/codex-profiles.sh"

echo "a working T3 session makes the step wait"
rm -rf "$HOME/.t3"
seed "$T3S"
python3 -I "$STATE_PY" make "$UD" working@claudeAgent
printf '{"pid":%s,"startedAt":"2099-01-01T00:00:00.000Z"}\n' "$$" > "$UD/server-runtime.json"
before="$(jq -cS .providerInstances.claudeAgent "$T3S")"
run --only t3_providers
check_eq  "exit 0, as for a skipped step" 0 "$RC"
check_eq  "the profile that works keeps its entry" "$before" "$(jq -cS .providerInstances.claudeAgent "$T3S")"
check_eq  "one backup for the others" 1 "$(baks "$T3S")"
check_has "status row reads waiting and names both groups" "t3_providers  *waiting  *2 profiles are written: claudeAgent_alpha, claudeAgent_beta\. 1 waits, because its sessions work: claudeAgent (1)\." "$OUT"
check_has "status row names the command" "t3_providers  *waiting .*provider-instances.sh --apply --close-working-sessions --only claudeAgent --settings-file" "$OUT"
run --only t3_providers
check_eq  "still waiting, nothing else to write: exit 0" 0 "$RC"
check_has "status row stays waiting" "t3_providers  *waiting  *No profile is written\. 1 waits, because" "$OUT"
awkp="$TMP/digest.awk"
sed -n "/^read -r -d '' UPD_AWK_PROG/,/^AWK\$/p" "$SCRIPT" | sed '1d;$d' > "$awkp"
row='    t3_providers   waiting        No profile is written. 1 waits, because its sessions work: claudeAgent (1).'
digest="$(printf '==> update chain status\n%s\n' "$row" | awk -v mode=out -v color=1 -v full=0 -v logfile= -v sent=x -v ack=/dev/null -f "$awkp")"
check_eq  "the short output shows the waiting row in yellow" "$(printf '\033[33m%s\033[0m' "$row")" "$(tail -n 1 <<< "$digest")"
python3 -I "$STATE_PY" make "$UD" idle
rm -f "$UD"/settings.json.bak.*
run --only t3_providers
check_has "no session works any more: updated" "t3_providers *updated" "$OUT"
check_eq  "with a backup" 1 "$(baks "$T3S")"

echo "a size written before is taken out again"
win() { jq -r '[.providerInstances.claudeAgent_alpha.environment // [] | .[] | select(.name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW") | .value] | join(",")' "$T3S"; }
rm -rf "$HOME/.t3"; seed "$T3S"
jq '.providerInstances["claudeAgent_worker-impl"] = {driver:"claudeAgent",enabled:true,environment:[{name:"CLAUDE_CODE_AUTO_COMPACT_WINDOW",value:"400000"}]}' "$T3S" > "$T3S.new" && mv "$T3S.new" "$T3S" || exit 1
check_eq  "the old size is planted" 400000 "$(jq -r '.providerInstances["claudeAgent_worker-impl"].environment[0].value' "$T3S")"
run --only t3_providers
check_eq  "the instance stays" true "$(jq '.providerInstances | has("claudeAgent_worker-impl")' "$T3S")"
check_eq  "the old size is gone" 0 "$(jq '[.providerInstances["claudeAgent_worker-impl"].environment // [] | .[] | select(.name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW")] | length' "$T3S")"
check_eq  "and a new instance gets none" "" "$(win)"

echo "a full update after a project install leaves T3's menu alone until somebody asks"
cp "$src_scripts/lib/user-scope-install.sh" "$CLONE/scripts/lib/user-scope-install.sh" || exit 1
cp "$src_scripts/t3/harness-links.sh" "$CLONE/scripts/t3/harness-links.sh" || exit 1
unset HIMMEL_USER_SCOPE_INSTALL
step() {
    OUT="$(cd "$CLONE" && HIMMEL_UPDATE_LIB=1 bash -c '. scripts/himmel-update.sh; "$1"; printf "row %s\n" "$STATUS_t3_providers$STATUS_harness_links"' step "$1" 2>&1)" || true
}
rm -rf "$HOME/.t3"; seed "$T3S"
before="$(cksum < "$T3S")"
step sync_t3_providers
check_has "says that it was left out" "row skipped" "$OUT"
check_has "and names the command" "--only t3_providers" "$OUT"
check_eq  "the settings file is byte for byte the same" "$before" "$(cksum < "$T3S")"
step sync_harness_links
check_has "the skill folders of other agents are left out too" "installed in projects only" "$OUT"
for f in t3/harness-setup.sh t3/harness-homes.json t3/test-antigravity-design-manifest.sh lib/approved-user-scope.json; do
    cp "$src_scripts/$f" "$CLONE/scripts/$f" || exit 1
done
real_home="$(cd -P "$HOME" && pwd -P)"
mkdir -p "$HOME/.gemini/config" "$HOME/.codex" "$HOME/.cursor" "$HOME/.agents/skills/mine" && echo mine > "$HOME/.agents/skills/mine/SKILL.md" || exit 1
step sync_harness_links
check_has "a skill folder that Himmel never linked is left out" "installed in projects only" "$OUT"
check_eq  "and no link is made" no "$([ -L "$HOME/.gemini/config/skills" ] && echo yes || echo no)"
ln -s "$real_home/.agents/skills" "$HOME/.gemini/config/skills" || exit 1
step sync_harness_links
check_has "linked on request before: the next update looks after the links" "UNCHANGED antigravity" "$OUT"
rm "$HOME/.gemini/config/skills" && rm -r "$HOME/.agents" "$HOME/.gemini" "$HOME/.codex" "$HOME/.cursor" || exit 1
HIMMEL_USER_SCOPE_INSTALL=1 step sync_t3_providers
check_has "a user-wide install: the entries are added" "row updated" "$OUT"
seed "$T3S"
sed "s|$TMP/profiles/|$HOME/.himmel/launch-profiles/0123456789ab/|" "$RESOLVER" > "$CLONE/scripts/lanes/profile-settings.sh" || exit 1
run --only t3_providers
check_has "asked for: the entries are added" "t3_providers *updated" "$OUT"
step sync_t3_providers
check_has "asked for before: the next update looks after them" "row up-to-date" "$OUT"
asked_before() {
    seed "$T3S"
    jq --arg id "$1" --arg d "${1%%_*}" '.providerInstances[$id] = {driver: $d, enabled: true}' "$T3S" > "$T3S.new" && mv "$T3S.new" "$T3S" || exit 1
    OUT="$(cd "$CLONE" && HIMMEL_UPDATE_LIB=1 bash -c '. scripts/himmel-update.sh; if _t3_left_alone "$1"; then echo left; else echo refreshed; fi' _ "$T3S" 2>&1)" || true
    check_eq "$1 in the menu: $2" "$2" "$OUT"
}
cp "$src_scripts/codex/codex-profiles.json" "$CLONE/scripts/codex/codex-profiles.json" || exit 1
cp "$src_scripts/t3/antigravity-profiles.json" "$CLONE/scripts/t3/antigravity-profiles.json" || exit 1
asked_before antigravity_worker refreshed
step sync_t3_providers
check_eq  "and the next update does not leave the menu out" 0 "$(grep -c "installed in projects only" <<< "$OUT")"
asked_before codex_design refreshed
asked_before codex_second-account left
asked_before grok_worker left

echo "usage and unknown-item texts name t3_providers"
run --help
check_has "usage lists the item" "t3_providers" "$OUT"
check_has "usage lists agy_profiles" "agy_profiles" "$OUT"
run --only no_such_item
check_eq  "unknown item exits 2" 2 "$RC"
check_has "unknown-item list names t3_providers" "env_migration t3_providers" "$OUT"

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
