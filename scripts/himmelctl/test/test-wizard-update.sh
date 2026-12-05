#!/usr/bin/env bash
# test-wizard-update.sh: hermetic tests for the himmelctl `update` subcommand
# Mirrors test-wizard-uninstall.sh's conventions: a stub PATH
# via scripts/lib/hermetic-path.sh, a fake HOME, node launched by absolute
# path, HIMMELCTL_REPO_ROOT pointed at a throwaway fixture carrying a no-op
# himmel-update.sh stub so a real update (git pull, marketplace re-sync,
# jira/qmd/hermes/luna chain) is never triggered against the real machine.
#
# Covers:
#   A. --dry-run -> prints the derived plan (bash .../scripts/himmel-update.sh)
#      without executing anything (the stub's call log stays absent).
#   B. no --dry-run -> the derived command IS invoked verbatim, no confirm
#      prompt (unlike uninstall: update has none, matching /himmel-ops:himmel-update's
#      own established no-confirm behavior), its exit code propagates, and
#      it is invoked with EXACTLY the expected args (none: deriveUpdateCommand
#      passes only [<bash>, script], nothing extra).
#   C. a failing update propagates its exact (non-standard) exit code
#      unchanged back through himmelctl, not just "any" non-zero.
#   D. `update` rejects options not in its own whitelist (e.g. --items),
#      same validation posture as every other subcommand.
#   F. resolveBash() falls through to bare `bash` when HIMMELCTL_BASH is unset.
#
# Cases A–D pin HIMMELCTL_BASH=bash so they exercise the update WRAPPER
# in isolation: argv[0] stays the bare 'bash' those assertions
# expect, independent of whichever bash resolveBash would pick on the host.
# Case F drops the pin to exercise resolveBash()'s real resolution.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

HIMMELCTL_BIN_DIR="$(winpath "$work/isolated-bin")"
export HIMMELCTL_BIN_DIR

build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  for _t in "${_present[@]}"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

build_fixture() {
  local _d="$1" _rc="${2:-0}"
  mkdir -p "$_d/scripts"
  cat > "$_d/scripts/himmel-update.sh" <<STUB
#!/usr/bin/env bash
printf 'himmel-update.sh: %s\n' "\$*" >> "$_d/update-calls.log"
{ printf 'argc:%s\n' "\$#"; for a in "\$@"; do printf '%s\n' "\$a"; done; } >> "$_d/update-args.log"
exit $_rc
STUB
  chmod +x "$_d/scripts/himmel-update.sh"
}

stubA="$work/caseA"; mkdir -p "$stubA"
cA=$(build_path "$stubA" bash git jq python3 npm -- )
hA="$work/hA"; mkdir -p "$hA"
fixtureA="$work/caseA-fixture"; build_fixture "$fixtureA" 0
set +e
out=$(PATH="$cA" HOME="$hA" USERPROFILE="$(winpath "$hA")" HIMMELCTL_CACHE_DIR="$(winpath "$hA.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hA.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureA")" \
      "$node_bin" "$wizard" update --dry-run \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA: dry-run should exit 0 (got rc=$rc): $out"
grepq "$out" -E 'derived:.*bash .*himmel-update\.sh$' \
  || fail "caseA: expected 'derived: bash .../himmel-update.sh' (got: $out)"
[ -f "$fixtureA/update-calls.log" ] \
  && fail "caseA: --dry-run must NOT execute himmel-update.sh (got: $(cat "$fixtureA/update-calls.log"))"
echo "ok: caseA --dry-run -> derived plan printed, nothing executed"

stubB="$work/caseB"; mkdir -p "$stubB"
cB=$(build_path "$stubB" bash git jq python3 npm -- )
hB="$work/hB"; mkdir -p "$hB"
fixtureB="$work/caseB-fixture"; build_fixture "$fixtureB" 0
set +e
out=$(PATH="$cB" HOME="$hB" USERPROFILE="$(winpath "$hB")" HIMMELCTL_CACHE_DIR="$(winpath "$hB.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hB.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureB")" \
      "$node_bin" "$wizard" update \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseB: exit 0 on a successful update (got rc=$rc): $out"
grepq "$out" 'Proceed?' \
  && fail "caseB: update must NOT show a confirm prompt (got: $out)"
[ -f "$fixtureB/update-calls.log" ] \
  || fail "caseB: expected himmel-update.sh to be invoked (out: $out)"
args_logged=$(cat "$fixtureB/update-args.log")
[ "$args_logged" = "argc:0" ] \
  || fail "caseB: expected himmel-update.sh invoked with exactly zero args (got: '$args_logged')"
echo "ok: caseB no --dry-run -> himmel-update.sh invoked verbatim with exact (zero) args, no confirm prompt"

stubOut="$work/caseOut"; mkdir -p "$stubOut"
cOut=$(build_path "$stubOut" bash git jq python3 npm -- )
hOut="$work/hOut"; mkdir -p "$hOut"
fixtureOut="$work/caseOut-fixture"; build_fixture "$fixtureOut" 0
set +e
out=$(PATH="$cOut" HOME="$hOut" USERPROFILE="$(winpath "$hOut")" HIMMELCTL_CACHE_DIR="$(winpath "$hOut.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hOut.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureOut")" \
      "$node_bin" "$wizard" update -vvv --no-color --no-sudo \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseOut: exit 0 with the output flags (got rc=$rc): $out"
args_logged=$(tr '\n' ' ' < "$fixtureOut/update-args.log")
[ "$args_logged" = "argc:3 -vvv --no-color --no-sudo " ] \
  || fail "caseOut: expected -vvv --no-color --no-sudo passed through to himmel-update.sh (got: '$args_logged')"
echo "ok: caseOut update -vvv --no-color --no-sudo -> the flags reach himmel-update.sh"

stubC="$work/caseC"; mkdir -p "$stubC"
cC=$(build_path "$stubC" bash git jq python3 npm -- )
hC="$work/hC"; mkdir -p "$hC"
fixtureC="$work/caseC-fixture"; build_fixture "$fixtureC" 42
set +e
out=$(PATH="$cC" HOME="$hC" USERPROFILE="$(winpath "$hC")" HIMMELCTL_CACHE_DIR="$(winpath "$hC.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hC.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureC")" \
      "$node_bin" "$wizard" update \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 42 ] || fail "caseC: expected rc=42 to propagate unchanged from a failing update (got rc=$rc): $out"
[ -f "$fixtureC/update-calls.log" ] \
  || fail "caseC: expected himmel-update.sh to still be invoked (out: $out)"
echo "ok: caseC failing update -> exact non-standard rc (42) propagates through himmelctl"

stubD="$work/caseD"; mkdir -p "$stubD"
cD=$(build_path "$stubD" bash git jq python3 npm -- )
hD="$work/hD"; mkdir -p "$hD"
fixtureD="$work/caseD-fixture"; build_fixture "$fixtureD" 0
set +e
out=$(PATH="$cD" HOME="$hD" USERPROFILE="$(winpath "$hD")" HIMMELCTL_CACHE_DIR="$(winpath "$hD.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hD.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureD")" \
      "$node_bin" "$wizard" update --items foo \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "caseD: expected rc=2 for an unsupported option (got rc=$rc): $out"
grepq "$out" -- '--items is not valid' \
  || fail "caseD: expected an option-not-valid diagnostic naming --items (got: $out)"
[ -f "$fixtureD/update-args.log" ] \
  && fail "caseD: --items rejection must NOT invoke himmel-update.sh (got: $(cat "$fixtureD/update-args.log"))"
echo "ok: caseD update rejects options outside its whitelist (--items), stub never invoked"

stubF="$work/caseF"; mkdir -p "$stubF"
cF=$(build_path "$stubF" bash git jq python3 npm -- )
hF="$work/hF"; mkdir -p "$hF"
fixtureF="$work/caseF-fixture"; build_fixture "$fixtureF" 0
set +e
out=$(PATH="$cF" HOME="$hF" USERPROFILE="$(winpath "$hF")" HIMMELCTL_CACHE_DIR="$(winpath "$hF.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hF.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureF")" \
      "$node_bin" "$wizard" update --dry-run \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseF: dry-run should exit 0 (got rc=$rc): $out"
derived_lineF=$(printf '%s\n' "$out" | grep 'derived:')
grepq "$derived_lineF" -E 'derived: bash .*himmel-update\.sh$' \
  || fail "caseF: resolveBash should fall through to bare 'bash' (got: $derived_lineF)"
[ -f "$fixtureF/update-calls.log" ] \
  && fail "caseF: --dry-run must NOT execute himmel-update.sh (got: $(cat "$fixtureF/update-calls.log"))"
echo "ok: caseF resolveBash -> bare 'bash' fallback"

stubG="$work/caseG"; mkdir -p "$stubG"
cG=$(build_path "$stubG" bash git jq python3 npm -- )
hG="$work/hG"; mkdir -p "$hG"
fixtureG="$work/caseG-fixture"; build_fixture "$fixtureG" 0
printf 'third-party\n' > "$work/isolated-bin/himmelctl.js"
set +e
out=$(PATH="$cG" HOME="$hG" USERPROFILE="$(winpath "$hG")" HIMMELCTL_CACHE_DIR="$(winpath "$hG.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hG.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureG")" \
      "$node_bin" "$wizard" update \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseG: launcher failure must NOT mask a successful update (got rc=$rc): $out"
[ -f "$fixtureG/update-calls.log" ] \
  || fail "caseG: the update engine must still run on a successful update (out: $out)"
grepq "$out" 'WARN: update succeeded' \
  || fail "caseG: expected a LOUD warning that the launcher could not be written (got: $out)"
grepq "$out" 'refusing to overwrite' \
  || fail "caseG: expected the specific refusal from applyHimmelctlPathShim (got: $out)"
[ "$(cat "$work/isolated-bin/himmelctl.js")" = 'third-party' ] \
  || fail "caseG: the refused unmarked file must be left untouched"
echo "ok: caseG launcher failure on a successful update -> rc 0 + LOUD warning (best-effort rider)"

echo "PASS"
