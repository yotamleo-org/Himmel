#!/usr/bin/env bash
# test-wizard-config.sh: hermetic tests for the himmelctl `config` subcommand.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
resolve_mjs="$repo_root/scripts/lanes/resolve.mjs"
probe_mjs="$repo_root/scripts/lanes/probe.mjs"
bank_status_core_mjs="$repo_root/scripts/lanes/bank-status-core.mjs"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }
lacks_line() { local rc=0; grep -qE "$2" "$1" || rc=$?; [ "$rc" -eq 1 ] || fail "$3 (grep rc=$rc)"; }

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
export HOME="$work" HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"

build_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/lib" "$_d/scripts/lanes" "$_d/scripts/machine-setup"
  cp "$repo_root/scripts/lanes/set-lane-override.mjs" "$_d/scripts/lanes/set-lane-override.mjs"
  cp "$repo_root/scripts/lanes/profile-managed.cjs" "$_d/scripts/lanes/profile-managed.cjs"
  cp "$repo_root/scripts/lanes/lanes.json" "$_d/scripts/lanes/lanes.json"
  cp "$repo_root/scripts/machine-setup/full-plugin-enable.json" "$_d/scripts/machine-setup/full-plugin-enable.json"
}

run_cfg() {
  local _fixture="$1"; shift
  local _h="${CFG_HOME:-$work/home-$$-$RANDOM}"; mkdir -p "$_h"
  set +e
  CFG_OUT=$(HOME="$_h" HIMMELCTL_CACHE_DIR="$_h.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_h.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$_fixture" \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
}

fxA="$work/fixtureA"; build_fixture "$fxA"
CFG_HOME="$work/homeA"
confA="$CFG_HOME/.himmel/himmel.conf"
run_cfg "$fxA" set initiative.execute on
[ "$CFG_RC" -eq 0 ] || fail "caseA: set initiative.execute on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'HIMMEL_INITIATIVE -> execute' \
  || fail "caseA: expected the 'HIMMEL_INITIATIVE -> execute' summary (got: $CFG_OUT)"
grep -qE '^HIMMEL_INITIATIVE=execute$' "$confA" \
  || fail "caseA: himmel.conf should carry HIMMEL_INITIATIVE=execute (got: $(cat "$confA" 2>&1))"
[ -f "$fxA/.env" ] \
  && fail "caseA: a behaviour key must not be written to the fixture .env (got: $(cat "$fxA/.env" 2>&1))"
run_cfg "$fxA" set initiative.pr on
grep -qE '^HIMMEL_INITIATIVE=execute,pr$' "$confA" \
  || fail "caseA: a second worker should APPEND, not replace (got: $(cat "$confA" 2>&1))"
run_cfg "$fxA" set initiative.execute off
grep -qE '^HIMMEL_INITIATIVE=pr$' "$confA" \
  || fail "caseA: toggling execute off should remove ONLY execute (got: $(cat "$confA" 2>&1))"
run_cfg "$fxA" set initiative.bogus on
[ "$CFG_RC" -eq 2 ] || fail "caseA: unknown step should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'unknown initiative step' \
  || fail "caseA: expected 'unknown initiative step' message (got: $CFG_OUT)"
grep -qE '^HIMMEL_INITIATIVE=pr$' "$confA" \
  || fail "caseA: an unknown-worker rejection must not touch himmel.conf (got: $(cat "$confA" 2>&1))"
echo "ok: caseA initiative.<step> set on/off toggles HIMMEL_INITIATIVE in himmel.conf; unknown step rejected without a write"

fxA2="$work/fixtureA2"; build_fixture "$fxA2"
printf 'HIMMEL_INITIATIVE=execute\n' > "$fxA2/.env"
CFG_HOME="$work/homeA2"
confA2="$CFG_HOME/.himmel/himmel.conf"
run_cfg "$fxA2" get initiative.execute
grepq "$CFG_OUT" -F 'initiative.execute: on' \
  || fail "caseA2: a legacy .env value should still read as on (got: $CFG_OUT)"
run_cfg "$fxA2" set initiative.pr on
grep -qE '^HIMMEL_INITIATIVE=execute,pr$' "$confA2" \
  || fail "caseA2: set should carry the legacy tokens into himmel.conf (got: $(cat "$confA2" 2>&1))"
echo "ok: caseA2 a legacy .env value still reads, and a set moves it into himmel.conf"

fxA3="$work/fixtureA3"; build_fixture "$fxA3"
printf 'HIMMEL_INITIATIVE=execute\n' > "$fxA3/.env"
CFG_HOME="$work/homeA3"
run_cfg "$fxA3" set initiative.execute off
[ "$CFG_RC" -eq 0 ] || fail "caseA3: set initiative.execute off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA3" get initiative.execute
grepq "$CFG_OUT" -F 'initiative.execute: off' \
  || fail "caseA3: the last legacy worker should read off after set off (got: $CFG_OUT)"
echo "ok: caseA3 turning off the last worker also clears the lower layer that carried it"

fxA4="$work/fixtureA4"; build_fixture "$fxA4"
CFG_HOME="$work/homeA4"
mkdir -p "$CFG_HOME/.himmel"
printf 'HIMMEL_INITIATIVE=execute\n' > "$CFG_HOME/.himmel/himmel.conf.local"
run_cfg "$fxA4" set initiative.pr on
[ "$CFG_RC" -eq 0 ] || fail "caseA4: set initiative.pr on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA4" get initiative.pr
grepq "$CFG_OUT" -F 'initiative.pr: on' \
  || fail "caseA4: a set under a himmel.conf.local override must take effect (got: $CFG_OUT)"
echo "ok: caseA4 a set writes the himmel.conf.local layer that overrides himmel.conf"

fxA6="$work/fixtureA6"; build_fixture "$fxA6"
CFG_HOME="$work/homeA6"
station="$work/stationA6"
mkdir -p "$CFG_HOME/.himmel" "$station/profiles"
printf 'HIMMEL_INITIATIVE=execute,pr\nOTHER=keep\n' > "$station/profiles/lab.conf"
: > "$station/himmel.conf"
ln -s "$station/himmel.conf" "$CFG_HOME/.himmel/himmel.conf"
printf 'HIMMEL_PROFILE=lab\n' > "$CFG_HOME/.himmel/himmel.conf.local"
profile_before=$(cksum < "$station/profiles/lab.conf")
shared_before=$(cksum < "$station/himmel.conf")
shell_workers() {
  HOME="$CFG_HOME" bash -c '. "$1/scripts/lib/load-dotenv.sh" && . "$1/scripts/lib/initiative-workers.sh" && unset HIMMEL_CONFIG_DIR && load_dotenv --no-env --root "$2" HIMMEL_INITIATIVE && resolve_workers_env' _ "$repo_root" "$fxA6"
}
eff=$(shell_workers) || fail "caseA6: the shell resolver failed before the clear"
[ "$eff" = "execute pr" ] || fail "caseA6: the shell resolver must see the profile workers before the clear (got: $eff)"
run_cfg "$fxA6" set initiative.execute off
[ "$CFG_RC" -eq 0 ] || fail "caseA6: set initiative.execute off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA6" set initiative.pr off
[ "$CFG_RC" -eq 0 ] || fail "caseA6: set initiative.pr off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ "$(cksum < "$station/profiles/lab.conf")" = "$profile_before" ] \
  || fail "caseA6: clearing the last worker rewrote the shared profile (got: $(cat "$station/profiles/lab.conf"))"
[ "$(cksum < "$station/himmel.conf")" = "$shared_before" ] \
  || fail "caseA6: clearing the last worker rewrote the shared himmel.conf"
run_cfg "$fxA6" get initiative
grepq "$CFG_OUT" -F 'active workers: (none)' \
  || fail "caseA6: the cleared initiative must read as no workers (got: $CFG_OUT)"
eff=$(shell_workers) || fail "caseA6: the shell resolver failed after the clear"
[ -z "$eff" ] || fail "caseA6: the shell resolver still sees workers after the clear (got: $eff)"
run_cfg "$fxA6" set initiative.ticket on
[ "$CFG_RC" -eq 0 ] || fail "caseA6: set initiative.ticket on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$(cat "$CFG_HOME/.himmel/himmel.conf.local")" -Fx 'HIMMEL_INITIATIVE=ticket' \
  || fail "caseA6: turning a worker back on must replace the mask (got: $(cat "$CFG_HOME/.himmel/himmel.conf.local"))"
[ "$(cksum < "$station/profiles/lab.conf")" = "$profile_before" ] \
  || fail "caseA6: turning a worker back on rewrote the shared profile"
echo "ok: caseA6 clearing the last worker masks the shared profile in himmel.conf.local and leaves it byte-identical"

fxA5="$work/fixtureA5"; build_fixture "$fxA5"
CFG_HOME="$work/homeA5"
mkdir -p "$CFG_HOME/.himmel"
printf 'HIMMEL_INITIATIVE=execute\n  HIMMEL_INITIATIVE=pr\n' > "$CFG_HOME/.himmel/himmel.conf"
run_cfg "$fxA5" set initiative.ticket on
[ "$CFG_RC" -eq 0 ] || fail "caseA5: set initiative.ticket on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ "$(grep -cE '^[[:space:]]*HIMMEL_INITIATIVE=' "$CFG_HOME/.himmel/himmel.conf")" -eq 1 ] \
  || fail "caseA5: a stale indented duplicate was left behind (got: $(cat "$CFG_HOME/.himmel/himmel.conf"))"
echo "ok: caseA5 a set replaces an indented duplicate assignment"
CFG_HOME="$work/homeA"

run_cfg "$fxA" get initiative
[ "$CFG_RC" -eq 0 ] || fail "caseB: get initiative should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'active workers: pr' \
  || fail "caseB: expected 'active workers: pr' (got: $CFG_OUT)"
run_cfg "$fxA" get initiative.pr
grepq "$CFG_OUT" -F 'initiative.pr: on' \
  || fail "caseB: expected 'initiative.pr: on' (got: $CFG_OUT)"
run_cfg "$fxA" get initiative.execute
grepq "$CFG_OUT" -F 'initiative.execute: off' \
  || fail "caseB: expected 'initiative.execute: off' (got: $CFG_OUT)"
echo "ok: caseB initiative get (whole + single worker) reports the persisted himmel.conf state"
CFG_HOME=""

fxC="$work/fixtureC"; build_fixture "$fxC"
lanes_json_before=$(cat "$fxC/scripts/lanes/lanes.json")
run_cfg "$fxC" set lanes.haiku off
[ "$CFG_RC" -eq 0 ] || fail "caseC: set lanes.haiku off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ -f "$fxC/scripts/lanes/lanes.local.json" ] \
  || fail "caseC: expected lanes.local.json to be created (out: $CFG_OUT)"
grep -qF '"kind": "never"' "$fxC/scripts/lanes/lanes.local.json" \
  || fail "caseC: expected probe.kind=never for haiku (got: $(cat "$fxC/scripts/lanes/lanes.local.json"))"
lanes_json_after=$(cat "$fxC/scripts/lanes/lanes.json")
[ "$lanes_json_before" = "$lanes_json_after" ] \
  || fail "caseC: scripts/lanes/lanes.json must NEVER be modified by config set lanes.*"
run_cfg "$fxC" set lanes.sonnet on
grep -qF '"kind": "always"' "$fxC/scripts/lanes/lanes.local.json" \
  || fail "caseC: expected probe.kind=always for sonnet (got: $(cat "$fxC/scripts/lanes/lanes.local.json"))"
grep -qF '"id": "haiku"' "$fxC/scripts/lanes/lanes.local.json" \
  || fail "caseC: a second lane's override must not drop the first (got: $(cat "$fxC/scripts/lanes/lanes.local.json"))"
run_cfg "$fxC" set lanes.bogus-lane on
[ "$CFG_RC" -eq 2 ] || fail "caseC: unknown lane id should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'unknown lane id' \
  || fail "caseC: expected 'unknown lane id' message (got: $CFG_OUT)"
echo "ok: caseC lanes.<id> set on/off writes ONLY lanes.local.json (repo lanes.json byte-unchanged); unknown id rejected"

run_cfg "$fxC" get lanes.haiku
grepq "$CFG_OUT" -F 'probe.kind=never' \
  || fail "caseD: expected haiku override to report probe.kind=never (got: $CFG_OUT)"
run_cfg "$fxC" get lanes.opus
grepq "$CFG_OUT" -F 'no override' \
  || fail "caseD: opus has no override -- expected 'no override' (got: $CFG_OUT)"
run_cfg "$fxC" get lanes
grepq "$CFG_OUT" -F '"id": "sonnet"' \
  || fail "caseD: whole-namespace get should print the full overlay file (got: $CFG_OUT)"
cat > "$fxC/scripts/lanes/lanes.local.json" <<'PROFILE'
{
  "lanes": [],
  "profileAllowlist": ["ollama-local"],
  "profileAllowlistScope": ["ollama-local", "copilot-cli"]
}
PROFILE
run_cfg "$fxC" get lanes.copilot-cli
grepq "$CFG_OUT" -F 'suppressed-by-profile' \
  || fail "caseD: config get must report a profile-suppressed lane honestly (got: $CFG_OUT)"
run_cfg "$fxC" get lanes.ollama-cloud
grepq "$CFG_OUT" -F 'not constrained by adopter profile' \
  || fail "caseD: a lane outside the wizard-owned scope must report unconstrained (got: $CFG_OUT)"
run_cfg "$fxC" get lanes.ollama-local
if grepq "$CFG_OUT" -F 'suppressed-by-profile'; then
  fail "caseD: allowlisted selected lane ollama-local must stay routable, not be suppressed-by-profile (got: $CFG_OUT)"
fi
run_cfg "$fxC" get lanes
grepq "$CFG_OUT" -F 'profile policy suppresses when base probes pass: copilot-cli' \
  || fail "caseD: whole-namespace get must summarize profile suppression (got: $CFG_OUT)"
printf '%s\n' '{"lanes": [], "defaultImplLane": "hermes-oneshot"}' > "$fxC/scripts/lanes/lanes.local.json"
run_cfg "$fxC" get lanes
if grepq "$CFG_OUT" -F 'hermes'; then
  fail "caseD: a saved retired default lane must not be printed (got: $CFG_OUT)"
fi
echo "ok: caseD lanes get reports overrides and adopter-profile suppression without constraining out-of-scope lanes"

fxE="$work/fixtureE"; build_fixture "$fxE"
run_cfg "$fxE" set initiative.execute on --dry-run
[ "$CFG_RC" -eq 0 ] || fail "caseE: dry-run initiative set should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'DRY:' \
  || fail "caseE: expected a DRY: preview line (got: $CFG_OUT)"
[ -f "$fxE/.env" ] \
  && fail "caseE: --dry-run must not create/write the fixture .env (got: $(cat "$fxE/.env" 2>&1))"
run_cfg "$fxE" set lanes.haiku off --dry-run
[ "$CFG_RC" -eq 0 ] || fail "caseE: dry-run lanes set should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ -f "$fxE/scripts/lanes/lanes.local.json" ] \
  && fail "caseE: --dry-run must not create lanes.local.json (got: $(cat "$fxE/scripts/lanes/lanes.local.json" 2>&1))"
echo "ok: caseE --dry-run makes ZERO writes for both initiative and lanes surfaces"

fxL="$work/fixtureL"; build_fixture "$fxL"
_hL="$work/home-L-$$-$RANDOM"; mkdir -p "$_hL"
set +e
outL=$(HOME="$_hL" HIMMELCTL_CACHE_DIR="$_hL.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hL.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxL" \
  "$node_bin" "$wizard" --dry-run config set initiative.execute on 2>&1)
rcL=$?
set -e
[ "$rcL" -eq 0 ] || fail "caseL: '--dry-run config set …' should exit 0 (got rc=$rcL): $outL"
grepq "$outL" -F 'DRY:' \
  || fail "caseL: leading --dry-run must reach config AND be honored — expected a DRY: line (got: $outL)"
[ -f "$fxL/.env" ] \
  && fail "caseL: --dry-run before config must not write the fixture .env (got: $(cat "$fxL/.env" 2>&1))"
echo "ok: caseL a global flag before 'config' (--dry-run config set …) routes to config and is honored"

fxM="$work/fixtureM"; build_fixture "$fxM"
mkdir -p "$fxM/scripts/install"
cp "$repo_root/scripts/install/manifest.json" "$fxM/scripts/install/manifest.json"
_hM="$work/home-M-$$-$RANDOM"; mkdir -p "$_hM/.claude/himmel"
cat > "$_hM/.claude/himmel/install-profile.json" <<'JSON'
{"role":"adopter","tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
set +e
outM=$(HOME="$_hM" HIMMELCTL_CACHE_DIR="$_hM/.claude/himmel" HIMMEL_LUNA_CONFIG_PATH="$_hM/.himmel/config.json" HIMMELCTL_REPO_ROOT="$fxM" \
  "$node_bin" "$wizard" --items config status 2>&1)
rcM=$?
set -e
grepq "$outM" -F 'config: unknown argument' \
  && fail "caseM: '--items config status' misrouted to cmdConfig (got: $outM)"
grepq "$outM" -F 'what would you like to configure' \
  && fail "caseM: '--items config status' wrongly entered the config TUI (got: $outM)"
[ "$rcM" -eq 2 ] || fail "caseM: '--items config status' should reach cmdStatus's own --items validation and exit 2 (got rc=$rcM): $outM"
grepq "$outM" -F 'unknown --items id: config' \
  || fail "caseM: expected cmdStatus's own diagnostic 'unknown --items id: config' (got: $outM)"
echo "ok: caseM an --items VALUE of 'config' routes to status, never the config subcommand"

fxF="$work/fixtureF"; build_fixture "$fxF"
run_cfg "$fxF" set hooks.improveOnSubmit on
[ "$CFG_RC" -eq 2 ] || fail "caseF: set hooks.improveOnSubmit must exit 2 (no-op write), got rc=$CFG_RC: $CFG_OUT"
grepq "$CFG_OUT" -F 'not settable via config' \
  || fail "caseF: expected the 'not settable via config' rejection (got: $CFG_OUT)"
grepq "$CFG_OUT" -F 'export IMPROVE_ON_SUBMIT=1' \
  || fail "caseF: expected the manual enable instruction (got: $CFG_OUT)"
[ -f "$fxF/.env" ] \
  && fail "caseF: hooks.improveOnSubmit must NEVER write the fixture .env (got: $(cat "$fxF/.env" 2>&1))"
run_cfg "$fxF" set hooks.improveOnSubmit off
[ "$CFG_RC" -eq 2 ] || fail "caseF: set hooks.improveOnSubmit off must exit 2, got rc=$CFG_RC: $CFG_OUT"
grepq "$CFG_OUT" -F 'unset IMPROVE_ON_SUBMIT' \
  || fail "caseF: expected the manual disable instruction (got: $CFG_OUT)"
run_cfg "$fxF" get hooks.improveOnSubmit
[ "$CFG_RC" -eq 2 ] || fail "caseF: get hooks.improveOnSubmit must exit 2 (not a readable value), got rc=$CFG_RC: $CFG_OUT"
grepq "$CFG_OUT" -F 'does not report hook state' \
  || fail "caseF: get hooks.* must reject with the 'no hook state' message (got: $CFG_OUT)"
run_cfg "$fxF" get hooks
[ "$CFG_RC" -eq 2 ] || fail "caseF: get hooks (whole) must exit 2, got rc=$CFG_RC: $CFG_OUT"
echo "ok: caseF hooks.improveOnSubmit set/get reject with rc 2 (no-op write / unreadable), guidance still printed"

stubG="$work/stubG"; mkdir -p "$stubG"
callsG="$work/plugin-calls.log"
cat > "$stubG/claude" <<STUB
#!/usr/bin/env bash
printf 'claude: %s\n' "\$*" >> "$callsG"
exit 0
STUB
chmod +x "$stubG/claude"
fxG="$work/fixtureG"; build_fixture "$fxG"
_hG="$work/homeG"; mkdir -p "$_hG"
_pathG="$stubG:$PATH"
set +e
outG=$(PATH="$_pathG" HOME="$_hG" HIMMELCTL_CACHE_DIR="$_hG.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hG.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxG" \
  "$node_bin" "$wizard" config set hooks.plugin.github on 2>&1); rcG=$?
set -e
[ "$rcG" -eq 0 ] || fail "caseG: hooks.plugin.github on should exit 0 (got rc=$rcG): $outG"
[ -f "$callsG" ] || fail "caseG: expected claude to be invoked (out: $outG)"
grep -qF 'claude: plugin enable github' "$callsG" \
  || fail "caseG: expected 'plugin enable github' (got: $(cat "$callsG"))"
: > "$callsG"
set +e
outG=$(PATH="$_pathG" HOME="$_hG" HIMMELCTL_CACHE_DIR="$_hG.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hG.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxG" \
  "$node_bin" "$wizard" config set hooks.plugin.github off 2>&1); rcG=$?
set -e
[ "$rcG" -eq 0 ] || fail "caseG: hooks.plugin.github off should exit 0 (got rc=$rcG): $outG"
grep -qF 'claude: plugin disable github' "$callsG" \
  || fail "caseG: expected 'plugin disable github' (got: $(cat "$callsG"))"
: > "$callsG"
set +e
outG=$(PATH="$_pathG" HOME="$_hG" HIMMELCTL_CACHE_DIR="$_hG.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hG.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxG" \
  "$node_bin" "$wizard" config set hooks.plugin.github on --dry-run 2>&1); rcG=$?
set -e
[ "$rcG" -eq 0 ] || fail "caseG: dry-run hooks.plugin should exit 0 (got rc=$rcG): $outG"
[ -s "$callsG" ] \
  && fail "caseG: --dry-run must NOT invoke claude (got: $(cat "$callsG"))"
run_cfg "$fxG" set hooks.plugin.bogus-plugin on
[ "$CFG_RC" -eq 2 ] || fail "caseG: unknown plugin name should exit 2 (got rc=$CFG_RC): $CFG_OUT"
echo "ok: caseG hooks.plugin.<name> invokes 'claude plugin enable/disable <name>'; --dry-run invokes nothing; unknown name rejected"

run_cfg "$fxA" set initiative.execute maybe
[ "$CFG_RC" -eq 2 ] || fail "caseH: non on/off value should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F "must be 'on' or 'off'" \
  || fail "caseH: expected the on/off validation message (got: $CFG_OUT)"
run_cfg "$fxA" set bogus.path on
[ "$CFG_RC" -eq 2 ] || fail "caseH: unknown top-level path should exit 2 (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA" get bogus.path
[ "$CFG_RC" -eq 2 ] || fail "caseH: unknown top-level get path should exit 2 (got rc=$CFG_RC): $CFG_OUT"
echo "ok: caseH invalid value / unknown path both rejected with rc=2"

run_cfg_noargs() {
  local _h="$1" _in="$2"
  set +e
  CFG_OUT=$(HOME="$_h" HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$_h/units" HIMMELCTL_CACHE_DIR="$_h.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_h.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxA" \
    "$node_bin" "$wizard" config <"$_in" 2>&1)
  CFG_RC=$?
  set -e
}
homeI="$work/homeI"; mkdir -p "$homeI/units" "$homeI/.himmel/state"
tokI=$(printf 'ab%.0s' $(seq 1 32))
printf '%s\n' "$tokI" > "$homeI/.himmel/state/ui-token"; chmod 600 "$homeI/.himmel/state/ui-token"
printf 'ExecStart="/usr/bin/bun" "/x/server.ts" --service --port 47391\n' > "$homeI/units/himmel-ui.service"
echo "n" > "$work/stdinI"
run_cfg_noargs "$homeI" "$work/stdinI"
[ "$CFG_RC" -eq 0 ] || fail "caseI: bare config should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F "http://127.0.0.1:47391/#t=${tokI}&page=config" \
  || fail "caseI: expected the UI Configure link (got: $CFG_OUT)"
grepq "$CFG_OUT" -F 'what would you like to configure' \
  && fail "caseI: bare config must not ask a question (got: $CFG_OUT)"
echo "ok: caseI bare config prints the UI Configure link and asks nothing"

homeI2="$work/homeI2"; mkdir -p "$homeI2/units"
run_cfg_noargs "$homeI2" /dev/null
[ "$CFG_RC" -eq 0 ] || fail "caseI2: bare config without a UI service should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'himmelctl ui' \
  || fail "caseI2: expected how to open the UI (got: $CFG_OUT)"
grepq "$CFG_OUT" -F 'what would you like to configure' \
  && fail "caseI2: bare config must not ask a question (got: $CFG_OUT)"
echo "ok: caseI2 bare config without a UI service says how to open it, asks nothing"

fxI3="$work/fixtureI3"; build_fixture "$fxI3"
mkdir -p "$fxI3/scripts/install"; cp "$repo_root/scripts/install/manifest.json" "$fxI3/scripts/install/manifest.json"
CFG_HOME="$homeI2"
run_cfg "$fxI3" set initiative.handover on
CFG_HOME=""
[ "$CFG_RC" -eq 0 ] || fail "caseI3: set initiative.handover on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
set +e
outI3=$(HOME="$homeI2" HIMMELCTL_CACHE_DIR="$homeI2.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$homeI2.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxI3" \
  "$node_bin" "$wizard" report --json --items initiative:handover 2>&1)
rcI3=$?
set -e
[ "$rcI3" -eq 0 ] || fail "caseI3: report --json should exit 0 (got rc=$rcI3): $outI3"
printf '%s' "$outI3" | jq -e '[.rows[]|select(.id=="initiative:handover")|.installed.state=="present" and .installed.detail=="on"]==[true]' >/dev/null \
  || fail "caseI3: the feed should read initiative.handover as on after the CLI set (got: $outI3)"
echo "ok: caseI3 a CLI config set reads back as on in the report feed the UI draws"

fxJ="$work/fixtureJ"; mkdir -p "$fxJ"
cp "$resolve_mjs" "$fxJ/resolve.mjs"
cp "$repo_root/scripts/lanes/profile-managed.cjs" "$fxJ/profile-managed.cjs"
cp "$probe_mjs" "$fxJ/probe.mjs"
cp "$bank_status_core_mjs" "$fxJ/bank-status-core.mjs"
cat > "$fxJ/lanes.json" <<'JSON'
{ "lanes": [
  { "id": "always-on", "label": "AlwaysOn", "class": "test", "probe": { "kind": "always" } },
  { "id": "other", "label": "Other", "class": "test", "probe": { "kind": "always" } }
] }
JSON
lanes_before=$(cat "$fxJ/lanes.json")
cat > "$fxJ/lanes.local.json" <<'JSON'
{ "lanes": [ { "id": "always-on", "probe": { "kind": "never" } } ] }
JSON
set +e
outJ=$(HOME="$work" "$node_bin" "$fxJ/resolve.mjs" --json 2>&1); rcJ=$?
set -e
[ "$rcJ" -eq 0 ] || fail "caseJ: resolve.mjs --json should exit 0 (got rc=$rcJ): $outJ"
grepq "$outJ" '"id": "other"' \
  || fail "caseJ: the un-overridden lane should still resolve (got: $outJ)"
grepq "$outJ" '"id": "always-on"' \
  && fail "caseJ: the never-overridden lane must NOT resolve despite its base probe being 'always' (got: $outJ)"
lanes_after=$(cat "$fxJ/lanes.json")
[ "$lanes_before" = "$lanes_after" ] \
  || fail "caseJ: resolve.mjs must never modify the base lanes.json"
echo "ok: caseJ lanes.local.json overlay (base + local, local wins) actually suppresses the overridden lane in resolve.mjs; base lanes.json unchanged"

fxN="$work/fixtureN"; build_fixture "$fxN"
mkdir "$fxN/.env"
run_cfg "$fxN" set initiative.ticket on
[ "$CFG_RC" -ne 0 ] \
  || fail "caseN: an unreadable .env must abort (non-zero), not treat it as unset (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -iE 'EISDIR|EACCES' \
  || fail "caseN: expected the underlying read error to surface (got: $CFG_OUT)"
echo "ok: caseN a non-ENOENT .env read error aborts before any write (no silent token drop)"

fxO="$work/fixtureO"; build_fixture "$fxO"
printf '%s' '{"lanes":{}}' > "$fxO/scripts/lanes/lanes.local.json"
run_cfg "$fxO" get lanes.haiku
[ "$CFG_RC" -ne 0 ] \
  || fail "caseO: a wrong-shape lanes overlay must abort, not report empty (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'malformed lanes overlay' \
  || fail "caseO: expected the 'malformed lanes overlay' message (got: $CFG_OUT)"
printf 'not json' > "$fxO/scripts/lanes/lanes.local.json"
run_cfg "$fxO" get lanes.haiku
[ "$CFG_RC" -ne 0 ] \
  || fail "caseO: invalid-JSON lanes overlay must abort, not be silently empty (got rc=$CFG_RC): $CFG_OUT"
echo "ok: caseO a malformed lanes overlay (bad JSON or wrong shape) aborts instead of reporting empty/crashing"

fxP="$work/fixtureP"; build_fixture "$fxP"
mkdir -p "$fxP/scripts/machine-setup"
cat > "$fxP/scripts/machine-setup/plugin-profile.sh" <<'STUB'
#!/usr/bin/env bash
printf 'plugin-profile.sh: %s\n' "$*" >> "$(dirname "$0")/../../profile-calls.log"
{ printf 'argc:%s\n' "$#"; for a in "$@"; do printf '%s\n' "$a"; done; } >> "$(dirname "$0")/../../profile-args.log"
exit 17
STUB
chmod +x "$fxP/scripts/machine-setup/plugin-profile.sh"
_hP="$work/home-P-$$-$RANDOM"; mkdir -p "$_hP" "$_hP.himmelctl-cache" "$fxP/.claude" "$fxP/scripts/trust"
cat > "$_hP.himmelctl-cache/install-profile.json" <<'JSON'
{"role":"adopter","tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
printf '{}\n' > "$fxP/.claude/settings.json"
cp "$repo_root/scripts/trust/wire-trust-hooks.mjs" "$fxP/scripts/trust/wire-trust-hooks.mjs"
cp "$repo_root/scripts/trust/shadow-ledger.mjs" "$fxP/scripts/trust/shadow-ledger.mjs"
cp "$repo_root/scripts/lib/settings-lock.mjs" "$fxP/scripts/lib/settings-lock.mjs"
cp "$repo_root/scripts/lib/config-audit.cjs" "$fxP/scripts/lib/config-audit.cjs"
cp "$repo_root/scripts/lib/is-main.mjs" "$fxP/scripts/lib/is-main.mjs"

set +e
outP1=$(HOME="$_hP" HIMMELCTL_CACHE_DIR="$_hP.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hP.himmelctl-cache/luna-config.json" HIMMELCTL_BASH=bash \
  HIMMELCTL_REPO_ROOT="$fxP" \
  "$node_bin" "$wizard" profile list </dev/null 2>&1)
rcP1=$?
set -e
[ "$rcP1" -eq 17 ] || fail "caseP1: 'profile list' should propagate the stub's exact exit code 17 (got rc=$rcP1): $outP1"
[ -f "$fxP/profile-args.log" ] || fail "caseP1: expected plugin-profile.sh to be invoked (out: $outP1)"
args_loggedP1=$(cat "$fxP/profile-args.log")
[ "$args_loggedP1" = "$(printf 'argc:1\nlist')" ] \
  || fail "caseP1: expected plugin-profile.sh invoked with exactly ['list'] (got: '$args_loggedP1')"
echo "ok: caseP1 'himmelctl profile list' parses to subcommand profile — exact args forwarded, exact exit code (17) propagated"
rm -f "$fxP/profile-calls.log" "$fxP/profile-args.log"

run_cfg "$fxP" get initiative
[ "$CFG_RC" -eq 0 ] || fail "caseP2: 'config get initiative' should still work on a fixture that ALSO carries the profile stub (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'what would you like to configure' \
  && fail "caseP2: 'config get initiative' wrongly entered the config TUI (got: $CFG_OUT)"
[ -f "$fxP/profile-calls.log" ] \
  && fail "caseP2: 'config get initiative' must never invoke plugin-profile.sh (got: $(cat "$fxP/profile-calls.log")))"

for verb_pair in "scope status" "trust status"; do
  read -r -a verb_argv <<< "$verb_pair"
  set +e
  outP2=$(HOME="$_hP" HIMMELCTL_CACHE_DIR="$_hP.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hP.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxP" CLAUDE_PROJECT_DIR="$fxP" \
    "$node_bin" "$wizard" "${verb_argv[@]}" </dev/null 2>&1)
  rcP2=$?
  set -e
  [ "$rcP2" -eq 0 ] \
    || fail "caseP2: '$verb_pair' should reach its handler and exit 0 (got rc=$rcP2): $outP2"
  case "$verb_pair" in
    "scope status")
      [ "$outP2" = "project" ] \
        || fail "caseP2: 'scope status' should print the cached scope exactly (got: $outP2)" ;;
    "trust status")
      grepq "$outP2" -F 'wire-trust-hooks: 0/7 entries wired' \
        || fail "caseP2: 'trust status' should print the handler's concrete status (got: $outP2)" ;;
  esac
  [ -f "$fxP/profile-calls.log" ] \
    && fail "caseP2: '$verb_pair' must never invoke plugin-profile.sh (got: $(cat "$fxP/profile-calls.log"))"
done
echo "ok: caseP2 config/scope/trust verb handling is unaffected by the new 'profile' dispatch — never misrouted, never touch the profile stub"

_cwdQ=$PWD; cd "$work" || fail "caseQ: cannot enter $work"
fxQ="$work/fixtureQ"; build_fixture "$fxQ"
_hQ="$work/home-Q-$$-$RANDOM"; mkdir -p "$_hQ"
confQ="$_hQ/.himmel/himmel.conf"
run_cfg_q() {
  set +e
  CFG_OUT=$(HOME="$_hQ" HIMMELCTL_CACHE_DIR="$_hQ.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ" JIRA_PROJECT_KEY='' \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
}
run_cfg_q set commit.tracker jira --dry-run
[ "$CFG_RC" -eq 0 ] || fail "caseQ: --dry-run should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ -e "$confQ" ] && fail "caseQ: --dry-run must write nothing (got: $(cat "$confQ"))"
run_cfg_q set commit.tracker jira
[ "$CFG_RC" -eq 0 ] || fail "caseQ: set commit.tracker jira should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^TRACKER=jira$' "$confQ" || fail "caseQ: himmel.conf should carry TRACKER=jira (got: $(cat "$confQ" 2>&1))"
run_cfg_q set commit.ticketIdRequired on
[ "$CFG_RC" -eq 0 ] || fail "caseQ: set commit.ticketIdRequired on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^TICKET_ID_REQUIRED=1$' "$confQ" || fail "caseQ: himmel.conf should carry TICKET_ID_REQUIRED=1 (got: $(cat "$confQ" 2>&1))"
printf 'OTHER_KEY=keepme\n' >> "$confQ"
run_cfg_q set commit.tracker none
[ "$CFG_RC" -eq 0 ] || fail "caseQ: set commit.tracker none should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^TRACKER=none$' "$confQ" || fail "caseQ: himmel.conf should carry TRACKER=none (got: $(cat "$confQ" 2>&1))"
lacks_line "$confQ" '^TICKET_ID_REQUIRED=' "caseQ: tracker none must drop TICKET_ID_REQUIRED (got: $(cat "$confQ"))"
grep -qE '^OTHER_KEY=keepme$' "$confQ" || fail "caseQ: a line other than the commit rules must survive (got: $(cat "$confQ" 2>&1))"
cp "$confQ" "$confQ.before"
run_cfg_q set commit.ticketIdRequired on
[ "$CFG_RC" -eq 2 ] || fail "caseQ: ticketIdRequired with tracker none should exit 2 (got rc=$CFG_RC): $CFG_OUT"
run_cfg_q set commit.tracker gitlab
[ "$CFG_RC" -eq 2 ] || fail "caseQ: an unknown tracker should exit 2 (got rc=$CFG_RC): $CFG_OUT"
run_cfg_q set commit.tracker github
[ "$CFG_RC" -eq 2 ] || fail "caseQ: github outside a project should exit 2 (got rc=$CFG_RC): $CFG_OUT"
run_cfg_q set commit.ticketIdPattern '^X-1$'
[ "$CFG_RC" -eq 2 ] || fail "caseQ: the ticket pattern is never settable through config (got rc=$CFG_RC): $CFG_OUT"
cmp -s "$confQ.before" "$confQ" || fail "caseQ: a refused set must leave himmel.conf untouched (got: $(cat "$confQ" 2>&1))"
echo "ok: caseQ commit.tracker / commit.ticketIdRequired reuse the commit-rules writer; refusals write nothing"

_hQ="$work/home-Qoff-$$-$RANDOM"; mkdir -p "$_hQ"
printf 'docs: a commit without a ticket\n' > "$work/msgQ"
gate_q() {
  (cd "$fxQ" && unset TICKET_ID_REQUIRED TICKET_ID_PATTERN TICKET_ID_EXEMPT_AUTHORS JIRA_PROJECT_KEY TRACKER \
    && HOME="$_hQ" bash "$repo_root/scripts/hooks/check-commit-msg.sh" "$work/msgQ" >/dev/null 2>&1)
}
gate_q || fail "caseQ off: with nothing chosen a commit without a ticket should pass"
mkdir "$_hQ/.himmel"; printf 'TRACKER=local\n' > "$_hQ/.himmel/himmel.conf"
gate_q && fail "caseQ off: control: with the local list the commit check should ask for a ticket"
rm "$_hQ/.himmel/himmel.conf"
run_cfg_q set commit.ticketIdRequired off
[ "$CFG_RC" -eq 0 ] || fail "caseQ off: in a fresh home, off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
gate_q || fail "caseQ off: in a fresh home, a commit without a ticket should pass after off (got: $(cat "$_hQ/.himmel/himmel.conf" 2>&1))"
printf 'TRACKER=local\n' >> "$_hQ/.himmel/himmel.conf"
gate_q || fail "caseQ off: off should hold after the local list was chosen (got: $(cat "$_hQ/.himmel/himmel.conf" 2>&1))"
printf 'TRACKER=none\nTICKET_ID_REQUIRED=1\nTICKET_ID_PATTERN=^ABC-[0-9]+$\n' > "$_hQ/.himmel/himmel.conf"
gate_q && fail "caseQ off: control: a required own pattern should refuse a commit without a ticket"
run_cfg_q set commit.ticketIdRequired off
[ "$CFG_RC" -eq 0 ] || fail "caseQ off: with no tracker and an own pattern, off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
gate_q || fail "caseQ off: a commit without a ticket should pass after off (got: $(cat "$_hQ/.himmel/himmel.conf" 2>&1))"
grep -qxF 'TICKET_ID_PATTERN=^ABC-[0-9]+$' "$_hQ/.himmel/himmel.conf" || fail "caseQ off: the user's own pattern must stay (got: $(cat "$_hQ/.himmel/himmel.conf"))"
echo "ok: caseQ the ticket rule goes off without a tracker"

fxQ2="$work/fixtureQ2"; build_fixture "$fxQ2"
printf 'TRACKER=jira\n' > "$fxQ2/.env"
_hQ2="$work/home-Q2-$$-$RANDOM"; mkdir -p "$_hQ2"
set +e
CFG_OUT=$(HOME="$_hQ2" HIMMELCTL_CACHE_DIR="$_hQ2.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ2.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ2" JIRA_PROJECT_KEY='' \
  "$node_bin" "$wizard" config set commit.ticketIdRequired on 2>&1)
CFG_RC=$?
set -e
[ "$CFG_RC" -eq 0 ] || fail "caseQ2: a tracker set only in the legacy .env must count (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^TRACKER=jira$' "$_hQ2/.himmel/himmel.conf" || fail "caseQ2: himmel.conf should carry TRACKER=jira (got: $(cat "$_hQ2/.himmel/himmel.conf" 2>&1))"
grep -qE '^TICKET_ID_REQUIRED=1$' "$_hQ2/.himmel/himmel.conf" || fail "caseQ2: himmel.conf should carry TICKET_ID_REQUIRED=1 (got: $(cat "$_hQ2/.himmel/himmel.conf" 2>&1))"
echo "ok: caseQ2 commit-rule reads keep the legacy .env fallback"

fxQ3="$work/fixtureQ3"; build_fixture "$fxQ3"
_hQ3="$work/home-Q3-$$-$RANDOM"; _vQ3="$work/vault-Q3-$$-$RANDOM"; mkdir -p "$_hQ3" "$_vQ3"
printf 'TRACKER=jira\n' > "$work/envQ3"
HOME="$_hQ3" bash "$repo_root/scripts/setup/migrate-env-config.sh" --env "$work/envQ3" --vault "$_vQ3" >/dev/null 2>&1 \
  || fail "caseQ3: migrate-env-config.sh --vault should build the linked layout"
[ -L "$_hQ3/.himmel/himmel.conf" ] || fail "caseQ3: the fixture himmel.conf should start as a link"
set +e
CFG_OUT=$(HOME="$_hQ3" HIMMELCTL_CACHE_DIR="$_hQ3.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ3.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ3" JIRA_PROJECT_KEY='' \
  "$node_bin" "$wizard" config set commit.ticketIdRequired on 2>&1)
CFG_RC=$?
set -e
[ "$CFG_RC" -eq 0 ] || fail "caseQ3: set commit.ticketIdRequired on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ -L "$_hQ3/.himmel/himmel.conf" ] || fail "caseQ3: the write must keep ~/.himmel/himmel.conf a link into the vault"
grep -qE '^TICKET_ID_REQUIRED=1$' "$_vQ3/.himmel/himmel.conf" || fail "caseQ3: the vault file should carry TICKET_ID_REQUIRED=1 (got: $(cat "$_vQ3/.himmel/himmel.conf" 2>&1))"
grep -qE '^TRACKER=jira$' "$_vQ3/.himmel/himmel.conf" || fail "caseQ3: the vault file should keep TRACKER=jira (got: $(cat "$_vQ3/.himmel/himmel.conf" 2>&1))"
echo "ok: caseQ3 a commit-rules write goes through the vault link"

fxQ4="$work/fixtureQ4"; build_fixture "$fxQ4"
_hQ4="$work/home-Q4-$$-$RANDOM"; _vQ4="$work/vault-Q4-$$-$RANDOM"; mkdir -p "$_hQ4/.himmel" "$_vQ4"
ln -s "$_vQ4/.himmel/himmel.conf" "$work/hopQ4"
ln -s "$work/hopQ4" "$_hQ4/.himmel/himmel.conf"
set +e
CFG_OUT=$(HOME="$_hQ4" HIMMELCTL_CACHE_DIR="$_hQ4.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ4.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ4" JIRA_PROJECT_KEY='' \
  "$node_bin" "$wizard" config set commit.tracker jira 2>&1)
CFG_RC=$?
set -e
[ "$CFG_RC" -eq 0 ] || fail "caseQ4: set commit.tracker jira should exit 0 (got rc=$CFG_RC): $CFG_OUT"
[ -L "$_hQ4/.himmel/himmel.conf" ] || fail "caseQ4: ~/.himmel/himmel.conf must stay a link"
[ -L "$work/hopQ4" ] || fail "caseQ4: the middle hop must stay a link"
grep -qE '^TRACKER=jira$' "$_vQ4/.himmel/himmel.conf" || fail "caseQ4: the chain's end file should carry TRACKER=jira"
echo "ok: caseQ4 a write through a dangling two-hop chain keeps both links"

fxQ5="$work/fixtureQ5"; build_fixture "$fxQ5"
cp "$repo_root/.env.example" "$fxQ5/.env"
cp "$fxQ5/.env" "$work/envQ5.expected"
printf 'TICKET_ID_REQUIRED=1\nTICKET_ID_PATTERN=^Q5-[0-9]+$\n' >> "$fxQ5/.env"
chmod 600 "$fxQ5/.env"
_hQ5="$work/home-Q5-$$-$RANDOM"; mkdir -p "$_hQ5"
set +e
CFG_OUT=$(HOME="$_hQ5" HIMMELCTL_CACHE_DIR="$_hQ5.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ5.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ5" JIRA_PROJECT_KEY='' \
  "$node_bin" "$wizard" config set commit.tracker none 2>&1)
CFG_RC=$?
set -e
[ "$CFG_RC" -eq 0 ] || fail "caseQ5: set commit.tracker none should exit 0 (got rc=$CFG_RC): $CFG_OUT"
lacks_line "$fxQ5/.env" '^[[:space:]]*TICKET_ID_(REQUIRED|PATTERN)=' "caseQ5: tracker none must drop the legacy .env TICKET_ID_* lines"
cmp -s "$work/envQ5.expected" "$fxQ5/.env" || fail "caseQ5: every other legacy .env line must survive unchanged"
_mQ5=$(stat -c %a "$fxQ5/.env" 2>/dev/null || stat -f %Lp "$fxQ5/.env")
[ "$_mQ5" = 600 ] || fail "caseQ5: the legacy .env must keep mode 600 (got $_mQ5)"
echo "ok: caseQ5 tracker none drops the legacy .env ticket keys and keeps the rest"

fxQ6="$work/fixtureQ6"; build_fixture "$fxQ6"
_hQ6="$work/home-Q6-$$-$RANDOM"; mkdir -p "$_hQ6"
run_cfg_q6() {
  set +e
  CFG_OUT=$(HOME="$_hQ6" HIMMELCTL_CACHE_DIR="$_hQ6.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ6.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ6" \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
}
run_cfg_q6 get tracker.teamMode
[ "$CFG_RC" -eq 0 ] && [ "$CFG_OUT" = off ] || fail "caseQ6: an unset tracker.teamMode reads off (got rc=$CFG_RC: $CFG_OUT)"
run_cfg_q6 set tracker.teamMode on
[ "$CFG_RC" -eq 0 ] || fail "caseQ6: set tracker.teamMode on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^HIMMEL_TRACKER_TEAM_MODE=on$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ6: himmel.conf should carry HIMMEL_TRACKER_TEAM_MODE=on (got: $(cat "$_hQ6/.himmel/himmel.conf" 2>&1))"
run_cfg_q6 get tracker.teamMode
[ "$CFG_OUT" = on ] || fail "caseQ6: tracker.teamMode reads back on (got: $CFG_OUT)"
run_cfg_q6 set tracker.teamMode off
grep -qE '^HIMMEL_TRACKER_TEAM_MODE=off$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ6: himmel.conf should carry HIMMEL_TRACKER_TEAM_MODE=off"
run_cfg_q6 set tracker.teamMode maybe
[ "$CFG_RC" -eq 2 ] || fail "caseQ6: a value other than on/off is refused with rc 2 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^HIMMEL_TRACKER_TEAM_MODE=off$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ6: a refused set leaves himmel.conf as it was"
echo "ok: caseQ6 tracker.teamMode set/get round-trips HIMMEL_TRACKER_TEAM_MODE and refuses other values"

run_cfg_q6 get status.operatorView
[ "$CFG_RC" -eq 0 ] && [ "$CFG_OUT" = off ] || fail "caseQ7: an unset status.operatorView reads off (got rc=$CFG_RC: $CFG_OUT)"
run_cfg_q6 set status.operatorView on
[ "$CFG_RC" -eq 0 ] || fail "caseQ7: set status.operatorView on should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^HIMMEL_STATUS_OPERATOR_VIEW=on$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ7: himmel.conf should carry HIMMEL_STATUS_OPERATOR_VIEW=on (got: $(cat "$_hQ6/.himmel/himmel.conf" 2>&1))"
run_cfg_q6 get status.operatorView
[ "$CFG_OUT" = on ] || fail "caseQ7: status.operatorView reads back on (got: $CFG_OUT)"
run_cfg_q6 set status.operatorView off
grep -qE '^HIMMEL_STATUS_OPERATOR_VIEW=off$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ7: himmel.conf should carry HIMMEL_STATUS_OPERATOR_VIEW=off"
run_cfg_q6 set status.operatorView maybe
[ "$CFG_RC" -eq 2 ] || fail "caseQ7: a value other than on/off is refused with rc 2 (got rc=$CFG_RC): $CFG_OUT"
grep -qE '^HIMMEL_STATUS_OPERATOR_VIEW=off$' "$_hQ6/.himmel/himmel.conf" || fail "caseQ7: a refused set leaves himmel.conf as it was"
run_cfg_q6 reset status.operatorView
[ "$CFG_RC" -eq 0 ] || fail "caseQ7: reset status.operatorView should exit 0 (got rc=$CFG_RC): $CFG_OUT"
lacks_line "$_hQ6/.himmel/himmel.conf" 'HIMMEL_STATUS_OPERATOR_VIEW' "caseQ7: reset takes the key out of himmel.conf"
echo "ok: caseQ7 status.operatorView set/get/reset round-trips HIMMEL_STATUS_OPERATOR_VIEW and refuses other values"

fxQ8="$work/fixtureQ8"; build_fixture "$fxQ8"
_hQ8="$work/home-Q8-$$-$RANDOM"; mkdir -p "$_hQ8/.himmel"
printf 'TRACKER=jira\nTICKET_ID_REQUIRED=1\nTICKET_ID_PATTERN=ABC-[0-9]+\n' > "$_hQ8/.himmel/himmel.conf"
cp "$_hQ8/.himmel/himmel.conf" "$work/confQ8.before"
for _pQ8 in game shed cellar; do git init -q "$work/$_pQ8" || fail "caseQ8: git init $_pQ8"; done
git -C "$work/game" remote add origin https://github.com/someone/game.git
git -C "$work/shed" remote add origin https://github.com/someone/shed.git
git -C "$work/cellar" remote add origin https://example.invalid/someone/cellar.git
in_q8() {
  local _dir="$work/$1"; shift
  set +e
  CFG_OUT=$(cd "$_dir" && HOME="$_hQ8" HIMMELCTL_CACHE_DIR="$_hQ8.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hQ8.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxQ8" JIRA_PROJECT_KEY='' TRACKER='' \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
}
gate_q8() {
  printf '%s\n' "$2" > "$work/msgQ8"
  (cd "$work/$1" && unset TICKET_ID_REQUIRED TICKET_ID_PATTERN TICKET_ID_EXEMPT_AUTHORS TRACKER CLAUDECODE && export JIRA_PROJECT_KEY=ABC \
    && HOME="$_hQ8" bash "$repo_root/scripts/hooks/check-commit-msg.sh" "$work/msgQ8" 2>&1)
}
in_q8 game set commit.tracker github
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: github in a project on GitHub should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qxF 'TRACKER=github' "$work/game/.himmel/project.conf" || fail "caseQ8: the choice should stand in the project (got: $(cat "$work/game/.himmel/project.conf" 2>&1))"
[ "$(ls -A "$work/game/.himmel")" = project.conf ] || fail "caseQ8: the project should get one file only (got: $(ls -A "$work/game/.himmel"))"
in_q8 game get commit.tracker
case "$CFG_OUT" in *github*project.conf*) ;; *) fail "caseQ8: get should name github and project.conf (got: $CFG_OUT)" ;; esac
gate_q8 game 'fix: the player no longer falls through the floor (#12)' >/dev/null || fail "caseQ8: a commit with #12 should pass in game"
_gQ8=$(gate_q8 game 'fix: the player no longer falls through the floor ABC-12') && fail "caseQ8: the Jira form should be refused in game"
case "$_gQ8" in *'Commit refused: it names no ticket.'*'(#12)'*) ;; *) fail "caseQ8: the refusal should show the GitHub form (got: $_gQ8)" ;; esac
gate_q8 shed 'fix: new lock ABC-12' >/dev/null || fail "caseQ8: the other project should keep the computer's Jira form"
gate_q8 shed 'fix: new lock (#12)' >/dev/null && fail "caseQ8: the other project should refuse the GitHub form"
in_q8 cellar set commit.tracker github
[ "$CFG_RC" -eq 2 ] || fail "caseQ8: github in a project elsewhere should exit 2 (got rc=$CFG_RC): $CFG_OUT"
[ ! -e "$work/cellar/.himmel" ] || fail "caseQ8: a refused set must write nothing"
in_q8 game set commit.tracker none
gate_q8 game 'fix: the player no longer falls through the floor' >/dev/null || fail "caseQ8: with none a commit needs no ticket, whatever the computer asks"
in_q8 game set commit.tracker github
gate_q8 game 'fix: the player no longer falls through the floor' >/dev/null && fail "caseQ8: back on github a commit without a ticket should be refused"
in_q8 game reset commit.tracker
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: reset should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -q '^TRACKER=' "$work/game/.himmel/project.conf" && fail "caseQ8: reset should take the choice out of the project"
gate_q8 game 'fix: new lock ABC-12' >/dev/null || fail "caseQ8: after the reset the computer's ticket form should count again"
in_q8 shed reset commit.tracker
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: reset in a project that chose nothing should exit 0 (got rc=$CFG_RC): $CFG_OUT"
cmp -s "$work/confQ8.before" "$_hQ8/.himmel/himmel.conf" || fail "caseQ8: reset in a project must leave the computer's choice, the other projects use it"
in_q8 game set commit.tracker local
[ "$(git -C "$work/game" config himmel.trackerPrefix)" = GAME ] || fail "caseQ8: a local list should be named after the project (got: $CFG_OUT)"
gate_q8 game 'fix: a softer jump GAME-3' >/dev/null || fail "caseQ8: a commit with GAME-3 should pass"
gate_q8 game 'fix: a softer jump (#3)' >/dev/null && fail "caseQ8: #3 stays for GitHub, a list with its own name refuses it"
gate_q8 game 'a softer jump GAME-3' >/dev/null && fail "caseQ8: Conventional Commits should be on at first"
in_q8 game
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: config alone should exit 0 (got rc=$CFG_RC): $CFG_OUT"
for _wQ8 in 'commit.tracker: local (layer: project.conf)' 'Where the tickets are: jira, github' 'commit.conventional: (unset)' '(Conventional Commits). pull-requests: only the titles of pull requests do. off (0): any title is fine.'; do
  grepq "$CFG_OUT" -F "$_wQ8" || fail "caseQ8: config alone should list and explain the choices of the project: [$_wQ8] is missing (got: $CFG_OUT)"
done
in_q8 game help
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: config help should exit 0 (got rc=$CFG_RC): $CFG_OUT"
for _wQ8 in 'himmelctl config set <name> <value>' 'commit.tracker: local (layer: project.conf)' 'commit.conventional: (unset)'; do
  grepq "$CFG_OUT" -F "$_wQ8" || fail "caseQ8: config help should name the commands and the choices: [$_wQ8] is missing (got: $CFG_OUT)"
done
in_q8 game set commit.conventional off
gate_q8 game 'a softer jump GAME-3' >/dev/null || fail "caseQ8: switched off, any form should pass"
in_q8 game set commit.conventional pull-requests
gate_q8 game 'a softer jump GAME-3' >/dev/null || fail "caseQ8: only pull requests are checked, a commit may have any title (got: $CFG_OUT)"
in_q8 game get commit.conventional
grepq "$CFG_OUT" -F 'pull-requests' || fail "caseQ8: get should show the choice pull-requests (got: $CFG_OUT)"
in_q8 game set commit.conventional sometimes
[ "$CFG_RC" -ne 0 ] || fail "caseQ8: an unknown value for commit.conventional should be refused"
in_q8 game reset commit.conventional
printf 'module.exports = {};\n' > "$work/game/commitlint.config.js"
gate_q8 game 'a softer jump GAME-3' >/dev/null || fail "caseQ8: a project's own commit rule should be kept"
in_q8 game set commit.conventional on
gate_q8 game 'a softer jump GAME-3' >/dev/null && fail "caseQ8: turned on by hand it should count beside the project's own rule"
cmp -s "$work/confQ8.before" "$_hQ8/.himmel/himmel.conf" || fail "caseQ8: a project's choice must leave himmel.conf as it was"
printf 'TRACKER=local\n' > "$_hQ8/.himmel/himmel.conf"
git init -q "$work/toys" || fail "caseQ8: git init toys"
git init -q "$work/attic" || fail "caseQ8: git init attic"
mkdir -p "$work/stateQ8"
in_q8 toys set commit.tracker local
[ "$(git -C "$work/toys" config himmel.trackerPrefix)" = TOYS ] || fail "caseQ8: a new list gets its own name, also when the computer keeps local lists (got: $CFG_OUT)"
(cd "$work/attic" && HOME="$_hQ8" HANDOVER_DIR="$work/stateQ8" USER_SLUG=kim TRACKER=local bash "$repo_root/scripts/ticket.sh" new 'Sweep the floor') > "$work/newQ8" 2>&1 || fail "caseQ8: cannot make a ticket in attic: $(cat "$work/newQ8")"
HANDOVER_DIR="$work/stateQ8" USER_SLUG=kim in_q8 attic set commit.tracker local
[ "$CFG_RC" -eq 0 ] || fail "caseQ8: local in attic should exit 0 (got rc=$CFG_RC): $CFG_OUT"
git -C "$work/attic" config --get himmel.trackerPrefix >/dev/null && fail "caseQ8: a list that holds LOCAL-1 keeps its name (got: $CFG_OUT)"
gate_q8 attic 'fix: a clean floor LOCAL-1' >/dev/null || fail "caseQ8: LOCAL-1 should still pass in attic"
echo "ok: caseQ8 a project's ticket system stands in the project, the others keep theirs"
cd "$_cwdQ" || fail "caseQ: cannot return to $_cwdQ"

fxR="$work/fixtureR"; build_fixture "$fxR"
_hR="$work/home-R-$$-$RANDOM"; mkdir -p "$_hR"
confR="$_hR/.himmel/himmel.conf"
hdR="$work/state R/handovers"; vR="$work/vault-R"; mkdir -p "$vR"
run_cfg_r() {
  set +e
  CFG_OUT=$(cd "$work" && HOME="$_hR" HIMMELCTL_CACHE_DIR="$_hR.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hR.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxR" \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
}
run_cfg_r set handover.root "$hdR" --dry-run
[ "$CFG_RC" -eq 0 ] || fail "caseR: handover.root --dry-run should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F "DRY: HANDOVER_DIR=$hdR" || fail "caseR: the dry run should name the line it would write (got: $CFG_OUT)"
[ -e "$confR" ] && fail "caseR: --dry-run must write nothing (got: $(cat "$confR"))"
[ -e "$hdR" ] && fail "caseR: --dry-run must not create the handover directory"
run_cfg_r set handover.root "$hdR"
[ "$CFG_RC" -eq 0 ] || fail "caseR: set handover.root should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qxF "HANDOVER_DIR=$hdR" "$confR" || fail "caseR: himmel.conf should carry HANDOVER_DIR (got: $(cat "$confR" 2>&1))"
[ -d "$hdR" ] || fail "caseR: set handover.root should create the directory"
run_cfg_r set luna.vaultPath "$vR"
[ "$CFG_RC" -eq 0 ] || fail "caseR: set luna.vaultPath should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qxF "LUNA_VAULT_PATH=$vR" "$confR" || fail "caseR: himmel.conf should carry LUNA_VAULT_PATH (got: $(cat "$confR" 2>&1))"
grep -qxF "HANDOVER_DIR=$hdR" "$confR" || fail "caseR: the vault write must keep HANDOVER_DIR"
cp "$confR" "$confR.before"
run_cfg_r set luna.vaultPath "$work/no-such-vault"
[ "$CFG_RC" -eq 2 ] || fail "caseR: a vault path that is not a directory should exit 2 (got rc=$CFG_RC): $CFG_OUT"
nl='
'
# shellcheck disable=SC2016,SC2088 # the literal '$HOME' and '~' are the refused values
for bad in "/a${nl}HIMMEL_INITIATIVE=merge" "/a$(printf '\r')b" "/a$(printf '\t')b" "/a'b" '/a"b' '/a`b' '/a #b' '/a$HOME' '/a\b' 'a/b' '~/a' '/a/../b' '/a/./b' '/a//b' '/a/' '/' ' /a' '/a '; do
  for key in handover.root luna.vaultPath; do
    run_cfg_r set "$key" "$bad"
    [ "$CFG_RC" -eq 2 ] || fail "caseR: $key must refuse '$bad' with rc 2 (got rc=$CFG_RC): $CFG_OUT"
  done
done
run_cfg_r set handover.root
[ "$CFG_RC" -eq 2 ] || fail "caseR: handover.root without a value should exit 2 (got rc=$CFG_RC)"
cmp -s "$confR.before" "$confR" || fail "caseR: a refused path must leave himmel.conf untouched (got: $(cat "$confR" 2>&1))"
[ -e "$work/a" ] && fail "caseR: a refused relative path must create nothing"
echo "ok: caseR handover.root / luna.vaultPath write an absolute path to himmel.conf; refusals write nothing"

fxS="$work/fixtureS"; build_fixture "$fxS"
stubS="$work/jira-stub-S.js"
cat > "$stubS" <<'STUB'
const fs = require('fs'), path = require('path');
const dir = process.env.STUB_DIR, nf = path.join(dir, 'n');
const n = (fs.existsSync(nf) ? Number(fs.readFileSync(nf, 'utf8')) : 0) + 1;
fs.writeFileSync(nf, String(n));
fs.writeFileSync(path.join(dir, `argv.${n}`), process.argv.slice(2).join(' '));
const f = [`out.${n}`, 'out.1'].map((x) => path.join(dir, x)).find((x) => fs.existsSync(x));
process.stdout.write(fs.readFileSync(f, 'utf8'));
STUB
fixturesS="$repo_root/scripts/jira/src/fixtures"
S_N=0
run_cfg_s() {
  S_N=$((S_N + 1))
  _hS="$work/home-S-$S_N"; mkdir -p "$_hS/.himmel"; confS="$_hS/.himmel/himmel.conf"
  _dS="$work/stub-S-$S_N"; mkdir -p "$_dS"
  cp "$fixturesS/$1" "$_dS/out.1"; [ "$2" = "-" ] || cp "$fixturesS/$2" "$_dS/out.2"
  shift 2
  S_CLI=${S_CLI-"$stubS"}
  set +e
  CFG_OUT=$(HOME="$_hS" HIMMELCTL_CACHE_DIR="$_hS.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hS.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxS" STUB_DIR="$_dS" HIMMELCTL_JIRA_CLI="$S_CLI" \
    "$node_bin" "$wizard" config "$@" 2>&1)
  CFG_RC=$?
  set -e
  S_CLI=
  unset S_CLI
}
run_cfg_s live-test-ok.json live-test-ok.json set jira.testProject HTEST
[ "$CFG_RC" -eq 0 ] || fail "caseS: a valid test project should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -qxF 'JIRA_TEST_PROJECT=HTEST' "$confS" || fail "caseS: himmel.conf should carry JIRA_TEST_PROJECT=HTEST (got: $(cat "$confS" 2>&1))"
grepq "$(cat "$_dS/argv.1")" -F 'live-test --json --candidate HTEST' || fail "caseS: the validation call should be 'live-test --json --candidate HTEST' (got: $(cat "$_dS/argv.1"))"
[ -e "$_dS/argv.2" ] || fail "caseS: the setter must re-run the verb after writing"

run_cfg_s live-test-ok.json - set jira.testProject HTEST --dry-run
[ "$CFG_RC" -eq 0 ] || fail "caseS: --dry-run should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'DRY: JIRA_TEST_PROJECT=HTEST' || fail "caseS: the dry run should name the line it would write (got: $CFG_OUT)"
[ -e "$confS" ] && fail "caseS: --dry-run must write nothing (got: $(cat "$confS"))"

run_cfg_s live-test-work.json - set jira.testProject HIMMEL
[ "$CFG_RC" -eq 2 ] || fail "caseS: a work project should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'HIMMEL is a work project' || fail "caseS: the refusal should carry the verb's problem (got: $CFG_OUT)"
[ -e "$confS" ] && fail "caseS: a refused work project must write nothing (got: $(cat "$confS"))"

run_cfg_s live-test-none.json - set jira.testProject h_test
[ "$CFG_RC" -eq 2 ] || fail "caseS: a key the verb does not resolve to itself should exit 2 (got rc=$CFG_RC): $CFG_OUT"
[ -e "$confS" ] && fail "caseS: a refused key must write nothing (got: $(cat "$confS"))"

_hS="$work/home-S-local"; mkdir -p "$_hS/.himmel"; printf 'JIRA_TEST_PROJECT=X\n' > "$_hS/.himmel/himmel.conf.local"
printf 'JIRA_EMAIL=keep@example.invalid\n' > "$_hS/.himmel/himmel.conf"
_dS="$work/stub-S-local"; mkdir -p "$_dS"; cp "$fixturesS/live-test-ok.json" "$_dS/out.1"
set +e
CFG_OUT=$(HOME="$_hS" HIMMELCTL_CACHE_DIR="$_hS.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$_hS.himmelctl-cache/luna-config.json" HIMMELCTL_REPO_ROOT="$fxS" STUB_DIR="$_dS" HIMMELCTL_JIRA_CLI="$stubS" \
  "$node_bin" "$wizard" config set jira.testProject HTEST 2>&1)
CFG_RC=$?
set -e
[ "$CFG_RC" -eq 0 ] || fail "caseS: a local override should still take the write (got rc=$CFG_RC): $CFG_OUT"
grep -qxF 'JIRA_TEST_PROJECT=HTEST' "$_hS/.himmel/himmel.conf.local" || fail "caseS: himmel.conf.local should carry JIRA_TEST_PROJECT=HTEST (got: $(cat "$_hS/.himmel/himmel.conf.local"))"
lacks_line "$_hS/.himmel/himmel.conf" '^JIRA_TEST_PROJECT=' "caseS: himmel.conf must not gain the key when the override file owns it"
grep -qxF 'JIRA_EMAIL=keep@example.invalid' "$_hS/.himmel/himmel.conf" || fail "caseS: himmel.conf must keep its other lines"

run_cfg_s live-test-ok.json live-test-none.json set jira.testProject HTEST
[ "$CFG_RC" -eq 1 ] || fail "caseS: a post-write mismatch should exit 1 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'no JIRA_TEST_PROJECT is set' || fail "caseS: the mismatch should carry the verb's problem (got: $CFG_OUT)"

stubSE="$work/stub-jira-cli-echo.js"
cat > "$stubSE" <<'STUB'
const i = process.argv.indexOf('--candidate');
const c = i >= 0 ? process.argv[i + 1] : null;
process.stdout.write(JSON.stringify({ context: false, own_keys: [], test_project: c, problem: null, jira_configured: true }));
STUB
for bad in $'HTEST\nJIRA_BASE_URL=http://evil.invalid' 'HTEST#x'; do
  S_CLI="$stubSE"
  run_cfg_s live-test-ok.json - set jira.testProject "$bad"
  [ "$CFG_RC" -eq 2 ] || fail "caseS: a value that is not a bare project key should exit 2 even when the verb echoes it back (got rc=$CFG_RC for $(printf %q "$bad")): $CFG_OUT"
  [ -e "$confS" ] && fail "caseS: a value that is not a bare project key must write nothing (got: $(cat "$confS"))"
done

stubSF="$work/stub-jira-cli-fails.js"
cat > "$stubSF" <<'STUB'
const fs = require('fs'), path = require('path');
process.stdout.write(fs.readFileSync(path.join(process.env.STUB_DIR, 'out.1'), 'utf8'));
process.exit(1);
STUB
S_CLI="$stubSF"
run_cfg_s live-test-ok.json - set jira.testProject HTEST
[ "$CFG_RC" -eq 2 ] || fail "caseS: a verb that exits non-zero should exit 2 even with parseable output (got rc=$CFG_RC): $CFG_OUT"
[ -e "$confS" ] && fail "caseS: a verb that exits non-zero must write nothing (got: $(cat "$confS"))"

S_CLI="$work/no-such-jira-cli.js"
run_cfg_s live-test-ok.json - set jira.testProject HTEST
[ "$CFG_RC" -eq 2 ] || fail "caseS: an absent verb should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'npm --prefix scripts/jira run build' || fail "caseS: an absent verb should name the build command (got: $CFG_OUT)"
[ -e "$confS" ] && fail "caseS: an absent verb must write nothing (got: $(cat "$confS"))"
echo "ok: caseS jira.testProject validates through the verb, writes the owning file, verifies after, and refuses without a verb"

CFG_HOME="$work/homeT"
jsonT="$CFG_HOME.himmelctl-cache/luna-config.json"
run_cfg "$fxA" set station.heal off
[ "$CFG_RC" -eq 0 ] || fail "caseT: set station.heal off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
grep -q '"heal": "off"' "$jsonT" || fail "caseT: config.json should hold heal off (got: $(cat "$jsonT" 2>&1))"
run_cfg "$fxA" get station.heal
grepq "$CFG_OUT" -F 'off' || fail "caseT: get should read off (got: $CFG_OUT)"
run_cfg "$fxA" set station.heal maybe
[ "$CFG_RC" -eq 2 ] || fail "caseT: a value other than on or off should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'must be one of [on, off]' || fail "caseT: the refusal should name the two values (got: $CFG_OUT)"
grep -q '"heal": "off"' "$jsonT" || fail "caseT: a refused value must not be written"
run_cfg "$fxA" reset station.heal
[ "$CFG_RC" -eq 0 ] || fail "caseT: reset should exit 0 (got rc=$CFG_RC): $CFG_OUT"
jq -e '(has("station") | not) or (.station | type == "object" and (has("heal") | not))' "$jsonT" >/dev/null || fail "caseT: after reset config.json should be readable with no heal leaf (got: $(cat "$jsonT" 2>&1))"
echo "ok: caseT station.heal is set, read, refused and reset"

CFG_HOME="$work/homeU"; vaultU="$work/vaultU"; mkdir -p "$vaultU"
run_cfg "$fxA" set clips.x off
[ "$CFG_RC" -eq 2 ] || fail "caseU: without a vault a set should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F 'No vault is set' || fail "caseU: the refusal should say that no vault is set (got: $CFG_OUT)"
run_cfg "$repo_root" list --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '[.rows[] | select(.path | startswith("clips."))] | length == 10 and all(.[].page; .blocked // all(.options[]; .blocked))' <<< "$CFG_OUT" >/dev/null \
  || fail "caseU: without a vault the switches and forms should be listed as blocked (got: $CFG_OUT)"
run_cfg "$repo_root" list clips.form.x
{ [ "$CFG_RC" -eq 0 ] && grepq "$CFG_OUT" -F 'No vault is set'; } || fail "caseU: list of one form should say that no vault is set (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$repo_root" help
grepq "$CFG_OUT" -F 'Links and clips, for every project that uses your vault' || fail "caseU: help should not call clips a setting of the project (got: $CFG_OUT)"
run_cfg "$fxA" set luna.vaultPath "$vaultU"
printf '{"note": "mine", "sources": {"reddit": false}}\n' > "$vaultU/.clip-settings.json"
run_cfg "$fxA" set clips.x off
[ "$CFG_RC" -eq 0 ] || fail "caseU: set clips.x off should exit 0 (got rc=$CFG_RC): $CFG_OUT"
jq -e '. == {note: "mine", sources: {reddit: false, x: false}}' "$vaultU/.clip-settings.json" >/dev/null || fail "caseU: only clips.x may change (got: $(cat "$vaultU/.clip-settings.json"))"
run_cfg "$fxA" get clips.x
[ "$CFG_OUT" = 'clips.x: off (layer: vault)' ] || fail "caseU: get should read off (got: $CFG_OUT)"
run_cfg "$fxA" reset clips.x
jq -e '. == {note: "mine", sources: {reddit: false}}' "$vaultU/.clip-settings.json" >/dev/null || fail "caseU: reset may take out only clips.x (got: $(cat "$vaultU/.clip-settings.json"))"
run_cfg "$fxA" set clips.x maybe
[ "$CFG_RC" -eq 2 ] || fail "caseU: a value other than on or off should exit 2 (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA" set clips.form.x $'---\r\n# {{title}}\r\n-- {{link}}\r\n'
[ "$CFG_RC" -eq 0 ] || fail "caseU: a form that starts with --- should be saved (got rc=$CFG_RC): $CFG_OUT"
[ "$(cat "$vaultU/.clip-templates/x.md")" = $'---\n# {{title}}\n-- {{link}}' ] || fail "caseU: the form should be saved with plain line ends (got: $(cat "$vaultU/.clip-templates/x.md"))"
run_cfg "$repo_root" list --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '.rows[] | select(.path == "clips.form.x") | .choice == "---\n# {{title}}\n-- {{link}}" and .layer == "vault"' <<< "$CFG_OUT" >/dev/null || fail "caseU: list should hold the form (got: $CFG_OUT)"
run_cfg "$fxA" set clips.form.x 'See {{titel}}'
[ "$CFG_RC" -eq 2 ] || fail "caseU: a form with an unknown word should exit 2 (got rc=$CFG_RC): $CFG_OUT"
grepq "$CFG_OUT" -F '{{titel}} is not known' || fail "caseU: the refusal should name the word (got: $CFG_OUT)"
ln -sf x.md "$vaultU/.clip-templates/x.md"
run_cfg "$fxA" set clips.form.x '# {{title}}'
[ "$CFG_RC" -eq 2 ] && [ -L "$vaultU/.clip-templates/x.md" ] || fail "caseU: a form that cannot be read must stay as it is (got rc=$CFG_RC): $CFG_OUT"
rm "$vaultU/.clip-templates/x.md"
run_cfg "$fxA" set clips.form.x '# {{title}}'
run_cfg "$fxA" reset clips.form.x
printf 'mine: {{title}}\n' > "$vaultU/.clip-template.md"
run_cfg "$fxA" set clips.form.x '# {{title}}'
run_cfg "$repo_root" list clips.form.x --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '.rows[0].page | [.default, .from] == ["mine: {{title}}", ".clip-template.md"]' <<< "$CFG_OUT" >/dev/null || fail "caseU: a reset leads to the form for all kinds, and the list should say so (got: $CFG_OUT)"
printf '{{nope}}\n' > "$vaultU/.clip-template.md"
run_cfg "$fxA" reset clips.form.x
[ "$CFG_RC" -eq 0 ] || fail "caseU: a broken form for all kinds should not stop a reset (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$repo_root" history --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '.rows[0] | .path == "clips.form.x" and .from == "# {{title}}" and .to == null and .canPutBack' <<< "$CFG_OUT" >/dev/null || fail "caseU: the form that was reset should stand in the history (got: $CFG_OUT)"
run_cfg "$fxA" set clips.form.x '# {{title}}'
[ "$CFG_RC" -eq 0 ] || fail "caseU: a broken form for all kinds should not stop a set (got rc=$CFG_RC): $CFG_OUT"
printf 'See {{titel}}\n' > "$vaultU/.clip-templates/x.md"
run_cfg "$fxA" get clips.form.x
grepq "$CFG_OUT" -F '{{titel}} is not known' || fail "caseU: get should name what is wrong with a form written by hand (got: $CFG_OUT)"
run_cfg "$repo_root" list clips.form.x --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '.rows[0] | .choice == "See {{titel}}" and (.page.broken | contains("{{titel}} is not known")) and .page.blocked == null' <<< "$CFG_OUT" >/dev/null || fail "caseU: a broken form should be shown with what is wrong (got: $CFG_OUT)"
printf ' \n' > "$vaultU/.clip-templates/x.md"
run_cfg "$repo_root" list clips.form.x
grepq "$CFG_OUT" -F 'x.md is empty' || fail "caseU: an empty form should be named (got: $CFG_OUT)"
run_cfg "$fxA" reset clips.form.x
[ "$CFG_RC" -eq 0 ] && [ ! -e "$vaultU/.clip-templates/x.md" ] || fail "caseU: an empty form should go with a reset (got rc=$CFG_RC): $CFG_OUT"
printf 'kept {{title}}\n' > "$work/kept.md"
for target in "$work/kept.md" "$work/not-there.md"; do
  ln -s "$target" "$vaultU/.clip-templates/x.md"
  for act in "set clips.form.x {{title}}" "reset clips.form.x"; do
    # shellcheck disable=SC2086 # the words are the arguments
    run_cfg "$fxA" $act
    [ "$CFG_RC" -eq 2 ] && [ -L "$vaultU/.clip-templates/x.md" ] || fail "caseU: a link should stay as it is for $act (got rc=$CFG_RC): $CFG_OUT"
  done
  rm "$vaultU/.clip-templates/x.md"
done
[ "$(cat "$work/kept.md")" = 'kept {{title}}' ] || fail "caseU: the file behind a link should stay as it is"
mv "$vaultU/.clip-settings.json" "$work/sources.json"; ln -s "$work/sources.json" "$vaultU/.clip-settings.json"
run_cfg "$fxA" set clips.x off --dry-run
[ "$CFG_RC" -eq 2 ] || fail "caseU: a dry run should refuse a linked file of switches too (got rc=$CFG_RC): $CFG_OUT"
run_cfg "$fxA" set clips.x off
[ "$CFG_RC" -eq 2 ] && [ -L "$vaultU/.clip-settings.json" ] || fail "caseU: a linked file of switches should stay as it is (got rc=$CFG_RC): $CFG_OUT"
rm "$vaultU/.clip-settings.json"; mv "$work/sources.json" "$vaultU/.clip-settings.json"
mkdir -p "$work/otherU"
run_cfg "$fxA" set luna.vaultPath "$work/otherU"
run_cfg "$repo_root" history --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '[.rows[] | select(.layer == "vault") | .canPutBack] | length > 0 and all(not)' <<< "$CFG_OUT" >/dev/null || fail "caseU: a change of another vault should not be put back into this one (got: $CFG_OUT)"
run_cfg "$fxA" set luna.vaultPath "$vaultU"
printf 'mine: {{title}}\n' > "$vaultU/.clip-template.md"
run_cfg "$repo_root" list --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '[.rows[] | select(.path | startswith("clips.form.")) | [.choice, .page.default, .page.from]] == [range(4) | [null, "mine: {{title}}", ".clip-template.md"]]' <<< "$CFG_OUT" >/dev/null || fail "caseU: the form for all kinds should show as the one that holds (got: $CFG_OUT)"
rm "$vaultU/.clip-template.md"
run_cfg "$repo_root" list --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '[.rows[] | select(.path | startswith("clips.form.")) | .page.default | contains("{{link}}")] == [true, true, true, true]' <<< "$CFG_OUT" >/dev/null || fail "caseU: Himmel's own forms should show (got: $CFG_OUT)"
[ ! -e "$vaultU/.clip-templates/x.md" ] || fail "caseU: reset should bring the built-in form back"
printf '{' > "$vaultU/.clip-settings.json"
run_cfg "$repo_root" list --json; CFG_OUT=$(grep "^{" <<< "$CFG_OUT")
jq -e '.rows[] | select(.path == "clips.x") | .page.options | all(.blocked | contains("not valid JSON"))' <<< "$CFG_OUT" >/dev/null || fail "caseU: a broken file should block the switches and say why (got: $CFG_OUT)"
run_cfg "$fxA" set clips.x on
[ "$CFG_RC" -eq 2 ] && [ "$(cat "$vaultU/.clip-settings.json")" = '{' ] || fail "caseU: a broken file must stay as it is (got rc=$CFG_RC): $CFG_OUT"
echo "ok: caseU clips.* is set, read and reset in the vault's own files"

echo "PASS"
