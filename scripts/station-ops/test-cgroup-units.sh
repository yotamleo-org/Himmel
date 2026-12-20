#!/usr/bin/env bash
# Promise: cgroup-units.sh arm writes the observe form, --enforce adds the memory lines, disarm removes exactly what arm wrote.
# Usage: bash scripts/station-ops/test-cgroup-units.sh
# Exit: 0 all passed; 1 a check failed. HOME and XDG_CONFIG_HOME are temp dirs and systemctl is a stub: no host unit is touched.
# shellcheck disable=SC2016  # the stub body is written verbatim with single quotes
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
UNITS="$HERE/cgroup-units.sh"
VALUES="$HERE/cgroup/values.json"
RUNNER="$ROOT/scripts/lib/cgroup-run.sh"
if [ "$(uname -s)" != Linux ]; then echo "SKIP - cgroup-units.sh runs on Linux only"; exit 0; fi
command -v jq >/dev/null 2>&1 || { echo "SKIP - no jq"; exit 0; }
BASH_ABS="$(command -v bash)"
. "$ROOT/scripts/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir cgroup-units-test)" || { echo "FAIL: himmel_tmp_mkdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

fails=0
row_ok()   { echo "ok - $1"; }
row_fail() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
chk() { if [ "$3" = "$4" ]; then row_ok "$1 $2"; else row_fail "$1" "$2: expected [$3] got [$4]"; fi; }
has() { if grep -qxF -- "$4" "$3" 2>/dev/null; then row_ok "$1 $2"; else row_fail "$1" "$2: line [$4] not in $3"; fi; }
hasnt() { local g; grep -q -- "$4" "$3" 2>/dev/null; g=$?; if [ "$g" -eq 1 ]; then row_ok "$1 $2"; else row_fail "$1" "$2: [$4] is in $3, or grep could not check it (status $g)"; fi; }
absent() { if [ ! -e "$3" ]; then row_ok "$1 $2"; else row_fail "$1" "$2: $3 exists"; fi; }
present() { if [ -f "$3" ]; then row_ok "$1 $2"; else row_fail "$1" "$2: $3 is absent"; fi; }
tree() { (cd "$D" && find home cfg -type f -exec cksum {} + 2>/dev/null | sort -k3); }

UNIT_NAMES="himmel.slice himmel-batch.slice himmel-cgroup-sampler.service himmel-cgroup-warden.service"

mk_box() {
  D="$T/$1"
  mkdir -p "$D/bin" "$D/home" "$D/cfg/systemd/user"
  local t p
  for t in bash jq cat mkdir mktemp mv rm sed grep uname dirname basename head touch chmod flock cp; do
    p="$(command -v "$t" 2>/dev/null)" && [ -n "$p" ] && ln -s "$p" "$D/bin/$t"
  done
  { printf '#!%s\n' "$BASH_ABS"; printf 'D=%q\n' "$D"
    printf '%s\n' 'printf "%s\n" "$*" >> "$D/systemctl.calls"' \
      'case "$*" in *FragmentPath*) if [ -e "$D/fragment" ]; then cat "$D/fragment"; else printf "%s\n" "$D/cfg/systemd/user/himmel-batch.slice"; fi ;; esac' \
      'case "$*" in *FragmentPath*) [ ! -e "$D/show_rc" ] || exit "$(cat "$D/show_rc")" ;; esac' \
      'exit "$(cat "$D/sc_rc" 2>/dev/null || echo 0)"'
  } > "$D/bin/systemctl"
  chmod 755 "$D/bin/systemctl"
  UD="$D/cfg/systemd/user"
  OBS="$D/home/.himmel/state/cgroup-run.observe"
}

units() {
  env -i HOME="$D/home" XDG_CONFIG_HOME="$D/cfg" PATH="$D/bin" ${EXTRA[@]+"${EXTRA[@]}"} "$BASH_ABS" "$UNITS" "$@" > "$D/out" 2>&1
  RC=$?
}
EXTRA=()

mem() { jq -r ".class_values.batch_slice.$1" "$VALUES"; }

mk_box observe
units arm
chk arm "exit" 0 "$RC"
for u in $UNIT_NAMES; do
  present arm "$u is written" "$UD/$u"
  hasnt arm "$u has no unrendered placeholder" "$UD/$u" '@[A-Za-z_]*@'
done
has arm "batch weight" "$UD/himmel-batch.slice" "CPUWeight=10"
hasnt arm "batch observe form has no memory line" "$UD/himmel-batch.slice" '^Memory'
has arm "himmel.slice weight" "$UD/himmel.slice" "CPUWeight=30"
hasnt arm "himmel.slice has no memory line" "$UD/himmel.slice" '^Memory'
present arm "observe file" "$OBS"
has arm "daemon-reload" "$D/systemctl.calls" "--user daemon-reload"
hasnt arm "enables and starts nothing" "$D/systemctl.calls" 'enable\|start'
has arm "sampler memory cap" "$UD/himmel-cgroup-sampler.service" "MemoryMax=64M"
has arm "warden memory cap" "$UD/himmel-cgroup-warden.service" "MemoryMax=128M"
has arm "warden weight" "$UD/himmel-cgroup-warden.service" "CPUWeight=100"
has arm "sampler runs this checkout" "$UD/himmel-cgroup-sampler.service" "ExecStart=/usr/bin/env bun $ROOT/scripts/station-ops/cgroup-sampler.ts"
XDG_CONFIG_HOME="$D/cfg" HOME="$D/home" HIMMEL_BATCH_SCOPE='' bash "$RUNNER" --armed
chk arm "cgroup-run.sh reports armed" 0 "$?"
first="$(tree)"
units arm
chk arm "second arm exit" 0 "$RC"
chk arm "second arm changes nothing" "$first" "$(tree)"

units arm --enforce
chk enforce "exit" 0 "$RC"
has enforce "MemoryHigh" "$UD/himmel-batch.slice" "MemoryHigh=$(mem MemoryHigh)"
has enforce "MemoryMax" "$UD/himmel-batch.slice" "MemoryMax=$(mem MemoryMax)"
has enforce "MemorySwapMax" "$UD/himmel-batch.slice" "MemorySwapMax=$(mem MemorySwapMax)"
has enforce "weight kept" "$UD/himmel-batch.slice" "CPUWeight=10"
absent enforce "observe file removed" "$OBS"
units arm
chk observe-again "exit" 0 "$RC"
hasnt observe-again "memory lines gone" "$UD/himmel-batch.slice" '^Memory'
present observe-again "observe file back" "$OBS"

mk_box disarm
mkdir -p "$UD/himmel-batch.slice.d" "$D/cfg/systemd/user.control" "$D/home/.himmel/state"
echo keep > "$UD/other.service"
echo keep > "$UD/himmel-batch.slice.d/10-operator.conf"
echo keep > "$D/home/.himmel/state/cgroup-run.off"
before="$(tree)"
units arm
chk disarm "arm exit" 0 "$RC"
units arm --enforce
chk disarm "arm --enforce exit" 0 "$RC"
units disarm
chk disarm "exit" 0 "$RC"
chk disarm "tree equals the before-state" "$before" "$(tree)"
units disarm
chk disarm "second disarm exit" 0 "$RC"
chk disarm "second disarm changes nothing" "$before" "$(tree)"
units arm
chk disarm "round-trip arm exit" 0 "$RC"
units disarm
chk disarm "observe-form round trip" "$before" "$(tree)"

mk_box foreign
echo "[Slice]" > "$UD/himmel-batch.slice"
before="$(tree)"
units arm
chk foreign "arm refuses a file it did not write" 1 "$RC"
chk foreign "arm wrote nothing" "$before" "$(tree)"
units disarm
chk foreign "disarm reports the kept file" 1 "$RC"
chk foreign "disarm keeps it" "$before" "$(tree)"
mkdir -p "$D/home/.himmel/state"
: > "$OBS"
units disarm
present foreign "a refusing disarm keeps the observe file" "$OBS"

mk_box nevered
rmdir "$UD"
units disarm
chk nevered "disarm on a never-armed home exits 0" 0 "$RC"
absent nevered "and creates no unit dir" "$UD"

mk_box gone
units arm --enforce
chk gone "arm --enforce exit" 0 "$RC"
rm -rf "$UD"
: > "$D/systemctl.calls"
units disarm
chk gone "disarm after the unit dir was removed exits 0" 0 "$RC"
has gone "and still reloads the manager" "$D/systemctl.calls" "--user daemon-reload"
absent gone "and creates no unit dir" "$UD"

mk_box nojq
units arm
chk nojq "arm exit" 0 "$RC"
present nojq "a unit is installed" "$UD/himmel-batch.slice"
rm "$D/bin/jq"
chk nojq "the jq shim is removed" 0 "$?"
units disarm
chk nojq "disarm needs no jq" 0 "$RC"
absent nojq "units removed" "$UD/himmel-batch.slice"
units arm
chk nojq "arm without jq exits 1" 1 "$RC"
has nojq "and names the dependency" "$D/out" "cgroup-units: jq is required"

mk_box locked
exec 8< "$UD"
flock -n 8
chk locked "the fixture holds the lock" 0 "$?"
units arm
chk locked "arm refuses while another run holds the lock" 1 "$RC"
has locked "the refusal names the lock" "$D/out" "cgroup-units: another cgroup-units run holds $UD: nothing changed"
chk locked "nothing written" "" "$(tree)"
exec 8<&-

mk_box unseen
: > "$D/fragment"
units arm
chk unseen "arm fails when the user manager does not load the unit dir" 1 "$RC"
printf '%s\n' "$D/cfg/systemd/user/himmel-batch.slice" > "$D/fragment"
units arm
: > "$D/fragment"
units arm --enforce
chk unseen "enforce fails too" 1 "$RC"
present unseen "observe file stays" "$OBS"

mk_box showfail
echo 1 > "$D/show_rc"
units arm
chk showfail "arm exits 1" 1 "$RC"
has showfail "a failed query is not reported as a path mismatch" "$D/out" "cgroup-units: systemctl --user show himmel-batch.slice failed: run disarm"

mk_box symlink
echo "[Slice]" > "$D/target"
ln -s "$D/target" "$UD/himmel.slice"
units arm
chk symlink "arm refuses a symlinked unit" 1 "$RC"
chk symlink "target untouched" "[Slice]" "$(cat "$D/target")"
absent symlink "nothing else written" "$UD/himmel-batch.slice"

mk_box usage
for args in "" "bogus" "arm --bogus" "disarm --enforce" "arm --enforce extra"; do
  read -ra argv <<< "$args"
  units ${argv[@]+"${argv[@]}"}
  chk usage "[$args] exits 2" 2 "$RC"
done
chk usage "nothing written" "" "$(tree)"

mk_box badvalues
echo '{}' > "$D/values.json"
EXTRA=(CGROUP_UNITS_VALUES="$D/values.json")
units arm
chk badvalues "arm exits 1" 1 "$RC"
chk badvalues "nothing written" "" "$(tree)"

mk_box negative
jq '.class_values.batch_slice.MemorySwapMax = -1' "$VALUES" > "$D/values.json"
chk negative "the fixture is generated" 0 "$?"
EXTRA=(CGROUP_UNITS_VALUES="$D/values.json")
units arm --enforce
chk negative "a negative limit is refused" 1 "$RC"
has negative "the diagnostic names MemorySwapMax" "$D/out" "cgroup-units: no number of at least 0 at class_values.batch_slice.MemorySwapMax in $D/values.json: nothing written"
absent negative "nothing written" "$UD/himmel-batch.slice"

mk_box slash
EXTRA=(XDG_CONFIG_HOME="$D/cfg/")
units arm
chk slash "a trailing slash in XDG_CONFIG_HOME arms" 0 "$RC"
EXTRA=()

mk_box noswap
jq '.class_values.batch_slice.MemorySwapMax = 0' "$VALUES" > "$D/values.json"
EXTRA=(CGROUP_UNITS_VALUES="$D/values.json")
units arm --enforce
chk noswap "arm --enforce exit" 0 "$RC"
has noswap "a zero swap limit is rendered" "$UD/himmel-batch.slice" "MemorySwapMax=0"
EXTRA=()

mk_box scaled
jq '.class_values.batch_slice |= (.MemoryHigh = 1468006400 | .MemoryMax = 1677721600 | .MemorySwapMax = 419430400)' "$VALUES" > "$D/values.json"
EXTRA=(CGROUP_UNITS_VALUES="$D/values.json")
units arm --enforce
chk scaled "arm --enforce exit" 0 "$RC"
has scaled "profile override is rendered" "$UD/himmel-batch.slice" "MemoryMax=1677721600"
EXTRA=()

mk_box onevalues
jq '.class_values.batch_slice.MemoryMax = 1677721600' "$VALUES" > "$D/values.json"
EXTRA=(HIMMEL_CGROUP_VALUES="$D/values.json")
units arm --enforce
chk onevalues "arm --enforce exit" 0 "$RC"
has onevalues "arm reads the values file precheck reads" "$UD/himmel-batch.slice" "MemoryMax=1677721600"
EXTRA=()

for gone in cgroup-sampler.ts cgroup-warden.ts; do
  mk_box "noscript-$gone"
  mkdir -p "$D/tree/scripts/station-ops/cgroup" "$D/tree/scripts/lib"
  cp -R "$HERE/units" "$D/tree/scripts/station-ops/"
  cp "$UNITS" "$HERE/cgroup-sampler.ts" "$HERE/cgroup-warden.ts" "$D/tree/scripts/station-ops/"
  cp "$VALUES" "$D/tree/scripts/station-ops/cgroup/"
  cp "$ROOT/scripts/lib/prim.sh" "$D/tree/scripts/lib/"
  rm "$D/tree/scripts/station-ops/$gone"
  env -i HOME="$D/home" XDG_CONFIG_HOME="$D/cfg" PATH="$D/bin" "$BASH_ABS" "$D/tree/scripts/station-ops/cgroup-units.sh" arm > "$D/out" 2>&1
  chk "noscript-$gone" "arm refuses a unit whose script is missing" 1 "$?"
  absent "noscript-$gone" "nothing written" "$UD/himmel.slice"
done

mk_box reloadfail
units arm
echo 1 > "$D/sc_rc"
units arm --enforce
chk reloadfail "exit" 1 "$RC"
present reloadfail "observe file stays" "$OBS"

mk_box nice
units nice-recipe
chk nice "exit" 0 "$RC"
has nice "worker rule is nice 10" "$D/out" '{ "name": "claude", "type": "Himmel-worker", "nice": 10 }'
has nice "agy is a worker" "$D/out" '{ "name": "agy", "type": "Himmel-worker", "nice": 10 }'
has nice "copilot is a worker" "$D/out" '{ "name": "copilot", "type": "Himmel-worker", "nice": 10 }'
has nice "shell rules are neutralized" "$D/out" '# Neutralize the CachyOS default {bash,zsh,fish}.rules (Doc-View, negative nice) with name-only rules, no nice and no type:'
has nice "bash gets a name-only rule" "$D/out" '{ "name": "bash" }'
has nice "ananicy file is named" "$D/out" '# 1. Write /etc/ananicy.d/99-himmel-workers.rules with this content (kwin_wayland and plasmashell get no rule and are never downgraded):'
has nice "the check runs under node" "$D/out" '# 4. Check the host: node scripts/himmelctl/bin.js cgroup precheck --host'
hasnt nice "kwin_wayland gets no rule" "$D/out" '"name": "kwin_wayland"'
hasnt nice "plasmashell gets no rule" "$D/out" '"name": "plasmashell"'
hasnt nice "no negative nice is rendered" "$D/out" '"nice": -'
absent nice "systemctl is never called" "$D/systemctl.calls"
absent nice "nothing is written" "$UD/himmel-batch.slice"
units nice-recipe extra
chk nice "an extra argument is a usage error" 2 "$RC"

if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "FAILED: $fails"; exit 1; fi
