#!/usr/bin/env bash
# Promise: cgroup-run.sh is inert on an unarmed host (no systemd call, no row); on an armed host it scopes a suite in himmel-batch.slice.
# shellcheck disable=SC2016  # the stub bodies are written verbatim with single quotes
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
RUNNER="$HERE/cgroup-run.sh"
VALUES="$ROOT/scripts/station-ops/cgroup/values.json"
RST="$ROOT/scripts/ci/run-shell-tests.sh"
if [ "$(uname -s)" != Linux ]; then echo "SKIP - cgroup-run.sh runs on Linux only"; exit 0; fi
BASH_ABS="$(command -v bash)"
for _t in jq timeout; do
  command -v "$_t" >/dev/null 2>&1 || { echo "SKIP - no $_t"; exit 0; }
done
. "$HERE/himmel-tmp.sh"
T="$(himmel_tmp_mkdir cgroup-run-test)" || { echo "FAIL: himmel_tmp_mkdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

fails=0
row_ok()   { echo "ok - $1"; }
row_fail() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
chk() { if [ "$3" = "$4" ]; then row_ok "$1 $2"; else row_fail "$1" "$2: expected [$3] got [$4]"; fi; }
has() { if grep -qF -- "$4" "$3" 2>/dev/null; then row_ok "$1 $2"; else row_fail "$1" "$2: [$4] not in $3"; fi; }
hasnt() { if [ -e "$3" ] && grep -qF -- "$4" "$3" 2>/dev/null; then row_fail "$1" "$2: [$4] is in $3"; else row_ok "$1 $2"; fi; }
lines() { if [ -s "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }  # read-sink-ok: test helper reads only scratch fixture files created by this suite
rowcount() { if [ -s "$1" ]; then jq -s --arg c "$2" '[.[] | select(.cause == $c)] | length' "$1"; else echo 0; fi; }
rowval() { jq -r --arg c "$2" --arg k "$3" 'select(.cause == $c) | .[$k] | tostring' "$1" 2>/dev/null | head -n 1; }

UID_N="$(id -u)"
CALLER_USER="0::/user.slice/user-$UID_N.slice/user@$UID_N.service/app.slice/app-t3code.slice/t3code-claude-ab12.scope"
SCOPE_DIR="user.slice/user-$UID_N.slice/user@$UID_N.service/himmel.slice/himmel-batch.slice"

mk_stub() {
  { printf '#!%s\n' "$BASH_ABS"; printf 'D=%q\n' "$D"; printf '%s\n' "$2"; } > "$D/bin/$1"
  chmod 755 "$D/bin/$1"
}

mk_box() {
  D="$T/$1"
  mkdir -p "$D/bin" "$D/home/.config/systemd/user" "$D/home/.himmel/state" "$D/run" "$D/fs" "$D/runuser/$UID_N"
  local t p
  for t in bash jq timeout date cat mktemp rm sleep grep sed id uname hostname dirname basename mkdir tr head env wc tail chmod flock; do
    p="$(command -v "$t" 2>/dev/null)" && [ -n "$p" ] && ln -s "$p" "$D/bin/$t"
  done
  printf '%s\n' "$CALLER_USER" > "$D/cg"
  mk_stub busctl '
printf "%s\n" "$*" >> "$D/busctl.calls"
case "$*" in *StartTransientUnit*) ;; *) exit 0 ;; esac
[ "$(cat "$D/start_rc" 2>/dev/null || echo 0)" = 0 ] || exit "$(cat "$D/start_rc")"
set -- $*
unit=""; slice=""
while [ $# -gt 0 ]; do
  case "$1" in
    ssa\(sv\)a\(sa\(sv\)\)) unit="$2" ;;
    Slice) slice="$3" ;;
  esac
  shift
done
printf "0::/user.slice/user-'"$UID_N"'.slice/user@'"$UID_N"'.service/himmel.slice/%s/%s\n" "$slice" "$unit" > "$D/cg"
mkdir -p "$D/fs/'"$SCOPE_DIR"'/$unit"
[ ! -r "$D/peak" ] || cat "$D/peak" > "$D/fs/'"$SCOPE_DIR"'/$unit/memory.peak"
exit 0'
  mk_stub systemd-run '
printf "%s\n" "$*" >> "$D/systemd-run.calls"
printf "env DBUS=%s XDG=%s FOO=%s\n" "${DBUS_SESSION_BUS_ADDRESS-unset}" "${XDG_RUNTIME_DIR-unset}" "${FOO-unset}" >> "$D/systemd-run.calls"
if [ -e "$D/hang" ]; then
  sleep 30 & s=$!
  trap '\''kill "$s"; sleep 0.5; echo client-gone >> "$D/order"; exit 143'\'' TERM
  : > "$D/hang.ready"
  wait "$s"
  exit 0
fi
[ ! -e "$D/client_fail" ] || exit 1
unit=""; prev=""
unitenv=("PATH=$D/bin" "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR")
while [ $# -gt 0 ] && [ "$1" != -- ]; do
  case "$1" in --unit=*) unit="${1#--unit=}" ;; esac
  if [ "$prev" = -E ]; then
    case "$1" in
      *=*) unitenv+=("$1") ;;
      *) [ -z "${!1+x}" ] || unitenv+=("$1=${!1}") ;;
    esac
  fi
  prev="$1"
  shift
done
shift
argv=()
for a in "$@"; do
  out=""
  while [[ "$a" == *\$* ]]; do
    out+="${a%%\$*}"; a="${a#*\$}"
    if [[ "$a" == \$* ]]; then out+="\$"; a="${a#?}"
    elif [[ "$a" =~ ^\{([A-Za-z_][A-Za-z0-9_]*)\}(.*)$ ]]; then
      n="${BASH_REMATCH[1]}"; a="${BASH_REMATCH[2]}"
      for e in "${unitenv[@]}"; do [ "${e%%=*}" != "$n" ] || out+="${e#*=}"; done
    else out+="\$"; fi
  done
  argv+=("$out$a")
done
printf "0::/user.slice/user-'"$UID_N"'.slice/user@'"$UID_N"'.service/himmel.slice/himmel-batch.slice/%s\n" "$unit" > "$D/cg"
mkdir -p "$D/fs/'"$SCOPE_DIR"'/$unit"
[ ! -r "$D/peak" ] || cat "$D/peak" > "$D/fs/'"$SCOPE_DIR"'/$unit/memory.peak"
env -i "${unitenv[@]}" "${argv[@]}"
exit $?'
  mk_stub systemctl '
printf "%s\n" "$*" >> "$D/systemctl.calls"
case "$*" in
  *is-system-running*) [ "$(cat "$D/sysrun_rc" 2>/dev/null || echo 0)" = 0 ] && { echo running; exit 0; }; exit 1 ;;
  *reset-failed*) exit 0 ;;
  *is-active*) [ "$(cat "$D/unit.ActiveState" 2>/dev/null || echo inactive)" = active ] || exit 3; exit 0 ;;
  "--user stop "*) echo stop >> "$D/order"; exit 0 ;;
  *ActiveState*) printf "ActiveState=%s\n" "$(cat "$D/unit.ActiveState" 2>/dev/null || echo inactive)"; exit 0 ;;
  *himmel-batch.slice*) printf "MemoryMax=%s\n" "$(cat "$D/slice_memmax" 2>/dev/null || echo 17179869184)"; exit 0 ;;
  *show*) [ ! -e "$D/unit.fail" ] || exit 1
          printf "LoadState=%s\nResult=%s\n" "$(cat "$D/unit.LoadState" 2>/dev/null || echo not-found)" "$(cat "$D/unit.Result" 2>/dev/null || echo success)"; exit 0 ;;
esac
exit 0'
  cat > "$D/cmd" <<CMD
#!$BASH_ABS
D=$D
printf 'ran argv=[%s] BATCH=%s FOO=%s\n' "\$*" "\${HIMMEL_BATCH_SCOPE-unset}" "\${FOO-unset}" >> "\$D/cmd.log"
rc=0; [ ! -r "\$D/cmd_rc" ] || read -r rc < "\$D/cmd_rc"
[ ! -e "\$D/kill_parent" ] || kill -KILL "\$PPID"
exit "\$rc"
CMD
  chmod 755 "$D/cmd"
}
arm() { : > "$D/home/.config/systemd/user/himmel-batch.slice"; }
observe() { : > "$D/home/.himmel/state/cgroup-run.observe"; }

run_in() {
  local extra=()
  while [ "$1" != -- ]; do extra+=("$1"); shift; done
  shift
  env -i HOME="$D/home" PATH="$D/bin" XDG_CONFIG_HOME="$D/home/.config" XDG_RUNTIME_DIR="$D/run" \
    CGROUP_RUN_PROC_CGROUP="$D/cg" FLEET_SLICE_PROC_CGROUP="$D/cg" CGROUP_RUN_FS="$D/fs" \
    CGROUP_RUN_OOM_ADJ="$D/oom_adj" CGROUP_RUN_VALUES="$VALUES" CGROUP_RUN_RUN_USER_DIR="$D/runuser" \
    HIMMEL_CGROUP_EVENTS_LEDGER="$D/events.jsonl" \
    ${extra[@]+"${extra[@]}"} "$BASH_ABS" "$RUNNER" "$@" > "$D/out" 2> "$D/err" < /dev/null
  RC=$?
}
LEDGER() { printf '%s' "$D/events.jsonl"; }
calls_empty() {
  local n
  n=$(( $(lines "$D/busctl.calls") + $(lines "$D/systemd-run.calls") + $(lines "$D/systemctl.calls") ))
  chk "$1" "no busctl, systemd-run or systemctl call" 0 "$n"
}

echo "== 1. unarmed host: nothing is called, nothing is written =="
mk_box 1a; echo 3 > "$D/cmd_rc"
run_in -- --kind suite -- "$D/cmd" "a b" c
chk 1a "the command's exit code comes back" 3 "$RC"
calls_empty 1a
chk 1a "no row" 0 "$(lines "$(LEDGER)")"
has 1a "the command ran with its argv" "$D/cmd.log" 'argv=[a b c] BATCH=unset'
chk 1a "the command ran once" 1 "$(lines "$D/cmd.log")"
chk 1a "no WARN" 0 "$(lines "$D/err")"
mk_box 1b; observe
run_in -- --kind suite -- "$D/cmd"
calls_empty 1b
chk 1b "observe file alone does not arm: no row" 0 "$(lines "$(LEDGER)")"
mk_box 1c
run_in -- --armed
chk 1c "--armed on an unarmed host" 1 "$RC"
mk_box 1d; arm
run_in -- --armed
chk 1d "--armed on an armed host" 0 "$RC"
run_in HIMMEL_BATCH_SCOPE=1 -- --armed
chk 1d "--armed inside a suite scope" 1 "$RC"
: > "$D/home/.himmel/state/cgroup-run.off"
run_in -- --armed
chk 1d "--armed with the kill switch" 1 "$RC"
calls_empty 1d

echo "== 2. kill switch and nesting: plain run, no call, no row =="
mk_box 2a; arm; : > "$D/home/.himmel/state/cgroup-run.off"; echo 5 > "$D/cmd_rc"
env -i HOME="$D/home" PATH="$D/bin" XDG_CONFIG_HOME="$D/home/.config" CGROUP_RUN_PROC_CGROUP="$D/cg" \
  HIMMEL_CGROUP_EVENTS_LEDGER="$D/events.jsonl" /bin/sh -c '"$0" --kind suite -- "$1"' "$RUNNER" "$D/cmd" > "$D/out" 2> "$D/err" < /dev/null
RC=$?
chk 2a "kill switch under plain sh: exit code" 5 "$RC"
calls_empty 2a
chk 2a "kill switch: no row" 0 "$(lines "$(LEDGER)")"
chk 2a "kill switch: the command ran" 1 "$(lines "$D/cmd.log")"
mk_box 2b; arm
run_in HIMMEL_BATCH_SCOPE=1 -- --kind suite -- "$D/cmd"
chk 2b "nested run: exit 0" 0 "$RC"
calls_empty 2b
chk 2b "nested run: no row" 0 "$(lines "$(LEDGER)")"
has 2b "nested run: the command ran" "$D/cmd.log" 'argv=[] BATCH=1'

echo "== 3. observe: scope with caller binding, no Memory property, peak in the row =="
mk_box 3a; arm; observe; echo 123456789 > "$D/peak"; echo 4 > "$D/cmd_rc"; echo 300 > "$D/oom_adj"
run_in -- --kind suite -- "$D/cmd" x
chk 3a "exit code comes back" 4 "$RC"
chk 3a "the command ran once" 1 "$(lines "$D/cmd.log")"
has 3a "nested guard is set for the command" "$D/cmd.log" 'BATCH=1'
has 3a "StartTransientUnit is called" "$D/busctl.calls" 'StartTransientUnit'
has 3a "unit name is himmel-batch-suite-<pid>-<epoch>.scope" "$D/busctl.calls" ' himmel-batch-suite-'
has 3a "scope lives in himmel-batch.slice" "$D/busctl.calls" 'Slice s himmel-batch.slice'
has 3a "BindsTo the caller's unit" "$D/busctl.calls" 'BindsTo as 1 t3code-claude-ab12.scope'
has 3a "After the caller's unit" "$D/busctl.calls" 'After as 1 t3code-claude-ab12.scope'
has 3a "TimeoutStopUSec=5s (the D-Bus property name)" "$D/busctl.calls" 'TimeoutStopUSec t 5000000'
has 3a "CollectMode=inactive" "$D/busctl.calls" 'CollectMode s inactive'
hasnt 3a "no Memory* property in the busctl call" "$D/busctl.calls" 'Memory'
hasnt 3a "no OOMPolicy in observe" "$D/busctl.calls" 'OOMPolicy'
chk 3a "oom_score_adj untouched" 300 "$(cat "$D/oom_adj")"
chk 3a "no systemd-run call" 0 "$(lines "$D/systemd-run.calls")"
chk 3a "one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 3a "scoped row: bound true" true "$(rowval "$(LEDGER)" scoped bound)"
chk 3a "scoped row: peak_bytes" 123456789 "$(rowval "$(LEDGER)" scoped peak_bytes)"
chk 3a "scoped row: class suite" suite "$(rowval "$(LEDGER)" scoped class)"
chk 3a "scoped row: source result" result "$(rowval "$(LEDGER)" scoped source)"
chk 3a "the ledger holds that one row only" 1 "$(lines "$(LEDGER)")"
chk 3a "row carries the registry envelope" 5 "$(jq -r '[.v, .ts, .host, .source, .kind] | map(select(. != null)) | length' "$(LEDGER)")"
mk_box 3b; arm; observe; echo 17179869184 > "$D/slice_memmax"
run_in -- --kind suite -- "$D/cmd"
chk 3b "observe never reads the batch slice: no systemctl call but the exit is-active" 0 "$(grep -vc is-active "$D/systemctl.calls" 2>/dev/null || true)"
chk 3b "observe: no batch-uncapped row" 0 "$(rowcount "$(LEDGER)" batch-uncapped)"

echo "== 4. enforce: limits from cgroup/values.json, oom_score_adj 700 =="
mk_box 4a; arm; echo 987 > "$D/peak"; echo 300 > "$D/oom_adj"
run_in -- --kind suite -- "$D/cmd"
chk 4a "exit 0" 0 "$RC"
has 4a "MemoryHigh 6G" "$D/busctl.calls" 'MemoryHigh t 6442450944'
has 4a "MemoryMax 8G" "$D/busctl.calls" 'MemoryMax t 8589934592'
has 4a "MemorySwapMax 2G" "$D/busctl.calls" 'MemorySwapMax t 2147483648'
has 4a "OOMPolicy=kill" "$D/busctl.calls" 'OOMPolicy s kill'
has 4a "TimeoutStopUSec=5s (the D-Bus property name)" "$D/busctl.calls" 'TimeoutStopUSec t 5000000'
has 4a "BindsTo the caller" "$D/busctl.calls" 'BindsTo as 1 t3code-claude-ab12.scope'
chk 4a "oom_score_adj 700 in the scope" 700 "$(cat "$D/oom_adj")"
chk 4a "one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 4a "scoped row: peak_bytes" 987 "$(rowval "$(LEDGER)" scoped peak_bytes)"
chk 4a "capped batch slice: no batch-uncapped row" 0 "$(rowcount "$(LEDGER)" batch-uncapped)"
has 4a "the batch slice is read" "$D/systemctl.calls" 'himmel-batch.slice'
mk_box 4b; arm
jq '.class_values.suite.MemoryMax = 1234567' "$VALUES" > "$D/values.json"
run_in CGROUP_RUN_VALUES="$D/values.json" -- --kind suite -- "$D/cmd"
has 4b "MemoryMax follows the values file" "$D/busctl.calls" 'MemoryMax t 1234567'
mk_box 4c; arm; echo infinity > "$D/slice_memmax"
run_in -- --kind suite -- "$D/cmd"
chk 4c "uncapped batch slice: still scoped" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 4c "uncapped batch slice: one batch-uncapped row" 1 "$(rowcount "$(LEDGER)" batch-uncapped)"
has 4c "uncapped batch slice: a WARN" "$D/err" 'WARN'
mk_box 4d; arm
rm -f "$D/bin/jq"
run_in -- --kind suite -- "$D/cmd"
chk 4d "no jq: the command still runs" 1 "$(lines "$D/cmd.log")"
chk 4d "no jq: no scope call" 0 "$(lines "$D/busctl.calls")"
has 4d "no jq: a WARN" "$D/err" 'WARN'

mk_box 4e; arm
jq 'del(.class_values.suite.OOMPolicy)' "$VALUES" > "$D/values.json"
run_in CGROUP_RUN_VALUES="$D/values.json" -- --kind suite -- "$D/cmd"
chk 4e "no OOMPolicy: the command runs once" 1 "$(lines "$D/cmd.log")"
chk 4e "no OOMPolicy: no scope call" 0 "$(lines "$D/busctl.calls")"
chk 4e "no OOMPolicy: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
mk_box 4f; arm
jq '.class_values.suite.OOMPolicy = "bogus"' "$VALUES" > "$D/values.json"
run_in CGROUP_RUN_VALUES="$D/values.json" -- --kind suite -- "$D/cmd"
chk 4f "invalid OOMPolicy: no scope call" 0 "$(lines "$D/busctl.calls")"
chk 4f "invalid OOMPolicy: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
mk_box 4g; arm
run_in -- --kind suite -- "$D/cmd"
chk 4g "no memory.peak: still one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 4g "no memory.peak: stderr is clean" "" "$(cat "$D/err")"

echo "== 5. OOM rows: only a Result of oom-kill is an OOM =="
mk_box 5a; arm; echo 137 > "$D/cmd_rc"; echo loaded > "$D/unit.LoadState"; echo oom-kill > "$D/unit.Result"
run_in -- --kind suite -- "$D/cmd"
chk 5a "exit code 137 comes back" 137 "$RC"
chk 5a "Result=oom-kill: one cgroup-oom row" 1 "$(rowcount "$(LEDGER)" cgroup-oom)"
chk 5a "also one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
has 5a "the failed unit is reset" "$D/systemctl.calls" 'reset-failed'
mk_box 5b; arm; echo 137 > "$D/cmd_rc"
run_in -- --kind suite -- "$D/cmd"
chk 5b "exit 137 with no unit: exit code" 137 "$RC"
chk 5b "exit 137 with no unit: no cgroup-oom row" 0 "$(rowcount "$(LEDGER)" cgroup-oom)"
chk 5b "exit 137 with no unit: no oom-evidence-unavailable row" 0 "$(rowcount "$(LEDGER)" oom-evidence-unavailable)"
mk_box 5c; arm; echo 1 > "$D/cmd_rc"; echo loaded > "$D/unit.LoadState"; echo exit-code > "$D/unit.Result"
run_in -- --kind suite -- "$D/cmd"
chk 5c "plain failure: no cgroup-oom row" 0 "$(rowcount "$(LEDGER)" cgroup-oom)"
mk_box 5d; arm; echo 1 > "$D/cmd_rc"; : > "$D/unit.fail"
run_in -- --kind suite -- "$D/cmd"
chk 5d "unreadable unit: one oom-evidence-unavailable row" 1 "$(rowcount "$(LEDGER)" oom-evidence-unavailable)"
mk_box 5e; arm; echo 0 > "$D/cmd_rc"; echo loaded > "$D/unit.LoadState"; echo oom-kill > "$D/unit.Result"
run_in -- --kind suite -- "$D/cmd"
chk 5e "a clean exit reads no unit" 0 "$(rowcount "$(LEDGER)" cgroup-oom)"
mk_box 5f; arm; echo loaded > "$D/unit.LoadState"; echo oom-kill > "$D/unit.Result"; : > "$D/kill_parent"
run_in -- --kind suite -- "$D/cmd"
chk 5f "group kill takes the scope's launcher too: exit code" 137 "$RC"
chk 5f "group kill: still one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 5f "group kill: no unscoped row" 0 "$(rowcount "$(LEDGER)" unscoped)"
chk 5f "group kill: one cgroup-oom row" 1 "$(rowcount "$(LEDGER)" cgroup-oom)"
chk 5f "group kill: the command is not run again" 1 "$(lines "$D/cmd.log")"

echo "== 6. caller outside the user manager: a transient service, no BindsTo =="
mk_box 6a; arm; observe; echo 555 > "$D/peak"; echo 2 > "$D/cmd_rc"; echo 'x' > "$D/runuser/$UID_N/bus"
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
env -i HOME="$D/home" PATH="$D/bin" XDG_CONFIG_HOME="$D/home/.config" FOO=bar \
  CGROUP_RUN_PROC_CGROUP="$D/cg" FLEET_SLICE_PROC_CGROUP="$D/cg" CGROUP_RUN_FS="$D/fs" CGROUP_RUN_OOM_ADJ="$D/oom_adj" \
  CGROUP_RUN_VALUES="$VALUES" CGROUP_RUN_RUN_USER_DIR="$D/runuser" HIMMEL_CGROUP_EVENTS_LEDGER="$D/events.jsonl" \
  "$BASH_ABS" "$RUNNER" --kind suite -- "$D/cmd" y > "$D/out" 2> "$D/err" < /dev/null
RC=$?
chk 6a "exit code comes back through systemd-run" 2 "$RC"
chk 6a "no busctl call (no cgroup move)" 0 "$(lines "$D/busctl.calls")"
has 6a "systemd-run --user --wait --pipe --quiet" "$D/systemd-run.calls" '--user --wait --pipe --quiet'
has 6a "the service is in himmel-batch.slice" "$D/systemd-run.calls" '--slice=himmel-batch.slice'
has 6a "the service is named himmel-batch-suite-*.service" "$D/systemd-run.calls" '--unit=himmel-batch-suite-'
has 6a "the working directory is passed" "$D/systemd-run.calls" "--working-directory="
has 6a "the environment is passed by name" "$D/systemd-run.calls" '-E FOO'
has 6a "TimeoutStopSec" "$D/systemd-run.calls" 'TimeoutStopSec=5s'
has 6a "CollectMode=inactive" "$D/systemd-run.calls" 'CollectMode=inactive'
hasnt 6a "no BindsTo (the caller is not a user unit)" "$D/systemd-run.calls" 'BindsTo'
hasnt 6a "observe: no Memory* property" "$D/systemd-run.calls" 'Memory'
has 6a "XDG_RUNTIME_DIR is derived" "$D/systemd-run.calls" "XDG=$D/runuser/$UID_N"
has 6a "DBUS_SESSION_BUS_ADDRESS is derived" "$D/systemd-run.calls" "DBUS=unix:path=$D/runuser/$UID_N/bus"
has 6a "the job's variable reached the command" "$D/cmd.log" 'FOO=bar'
chk 6a "one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
chk 6a "bound false" false "$(rowval "$(LEDGER)" scoped bound)"
chk 6a "peak_bytes through the result file" 555 "$(rowval "$(LEDGER)" scoped peak_bytes)"
mk_box 6b; arm; echo 'x' > "$D/run/bus"
printf '%s\n' "0::/user.slice/user-$UID_N.slice/session-3.scope" > "$D/cg"
run_in -- --kind suite -- "$D/cmd"
has 6b "an ssh session scope takes the service route" "$D/systemd-run.calls" '--user --wait --pipe --quiet'
has 6b "enforce: MemoryMax in the service" "$D/systemd-run.calls" 'MemoryMax=8589934592'
has 6b "enforce: OOMPolicy=kill" "$D/systemd-run.calls" 'OOMPolicy=kill'
chk 6b "bound false" false "$(rowval "$(LEDGER)" scoped bound)"
mk_box 6c; arm
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
run_in -- --kind suite -- "$D/cmd"
chk 6c "no bus socket: the command runs once" 1 "$(lines "$D/cmd.log")"
chk 6c "no bus socket: no systemd-run call" 0 "$(lines "$D/systemd-run.calls")"
chk 6c "no bus socket: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
chk 6c "no bus socket: no scoped row" 0 "$(rowcount "$(LEDGER)" scoped)"
has 6c "no bus socket: a WARN" "$D/err" 'WARN'
mk_box 6d; arm; echo 'x' > "$D/run/bus"; echo 1 > "$D/sysrun_rc"
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
run_in -- --kind suite -- "$D/cmd"
chk 6d "user manager not running: no systemd-run call" 0 "$(lines "$D/systemd-run.calls")"
chk 6d "user manager not running: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
chk 6d "user manager not running: the command ran" 1 "$(lines "$D/cmd.log")"
mk_box 6e; arm; echo 'x' > "$D/run/bus"
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
run_in -- --kind suite -- "$D/bin/bash" -c 'label=ok; printf "%s\n" "${label}"'
chk 6e "a literal \${label} reaches the command through systemd-run" ok "$(cat "$D/out")"
mk_box 6f
FOO=bar BAZ=qux XDG_RUNTIME_DIR="$D/run" "$D/bin/systemd-run" -E FOO -E BAZ= -E NOPE -- \
  "$D/bin/bash" -c 'printf "%s|%s|%s|%s" "${FOO-unset}" "${BAZ-unset}" "${NOPE-unset}" "${HOME-unset}"' > "$D/out"
chk 6f "the service stub builds the environment from -E only" "bar||unset|unset" "$(cat "$D/out")"
mk_box 6g; arm; echo 'x' > "$D/run/bus"; : > "$D/client_fail"
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
run_in -- --kind suite -- "$D/cmd"
chk 6g "client failed, unit confirmed inactive: exit 0" 0 "$RC"
has 6g "the unit is stopped before the fallback" "$D/systemctl.calls" '--user stop himmel-batch-suite-'
chk 6g "the unscoped fallback runs once" 1 "$(lines "$D/cmd.log")"
chk 6g "one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
for st in active activating deactivating; do
  mk_box "6h-$st"; arm; echo 'x' > "$D/run/bus"; : > "$D/client_fail"; echo "$st" > "$D/unit.ActiveState"
  printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
  run_in -- --kind suite -- "$D/cmd"
  chk 6h "unit $st after stop: failure comes back" 1 "$RC"
  chk 6h "unit $st after stop: the command is not run unscoped" 0 "$(lines "$D/cmd.log")"
  has 6h "unit $st after stop: a WARN" "$D/err" 'WARN'
done
mk_box 6i
"$D/bin/bash" "$RUNNER" --child "$D/res" u observe 0 -- "$D/bin/bash" -c 'echo marker >> "$0"' "$D/res"
has 6i "the child appends to the result file, never truncates it after the start" "$D/res" 'marker'

echo "== 7. fail open: no scope means a plain run and an unscoped row =="
mk_box 7a; arm; echo 1 > "$D/start_rc"; echo 6 > "$D/cmd_rc"
run_in -- --kind suite -- "$D/cmd"
chk 7a "scope refused: exit code" 6 "$RC"
chk 7a "scope refused: the command ran once" 1 "$(lines "$D/cmd.log")"
chk 7a "scope refused: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
chk 7a "scope refused: no scoped row" 0 "$(rowcount "$(LEDGER)" scoped)"
chk 7a "scope refused: bound false" false "$(rowval "$(LEDGER)" unscoped bound)"
mk_box 7b; arm; rm -f "$D/bin/busctl"
run_in -- --kind suite -- "$D/cmd"
chk 7b "no busctl: the command ran once" 1 "$(lines "$D/cmd.log")"
chk 7b "no busctl: one unscoped row" 1 "$(rowcount "$(LEDGER)" unscoped)"
has 7b "no busctl: a WARN" "$D/err" 'WARN'
mk_box 7e; arm; echo 'x' > "$D/run/bus"; : > "$D/hang"
printf '%s\n' '0::/system.slice/cronie.service' > "$D/cg"
env -i HOME="$D/home" PATH="$D/bin" XDG_CONFIG_HOME="$D/home/.config" XDG_RUNTIME_DIR="$D/run" \
  CGROUP_RUN_PROC_CGROUP="$D/cg" CGROUP_RUN_VALUES="$VALUES" HIMMEL_CGROUP_EVENTS_LEDGER="$D/events.jsonl" \
  "$BASH_ABS" "$RUNNER" --kind suite -- "$D/cmd" > "$D/out" 2> "$D/err" < /dev/null &
WP=$!
for _i in $(seq 1 100); do [ -e "$D/hang.ready" ] && break; sleep 0.1; done
[ -e "$D/hang.ready" ] || row_fail 7e "systemd-run was never reached, so the launch trap was not exercised"
kill -TERM "$WP"
wait "$WP"
RC=$?
has 7e "TERM while the service is launching: the unit is stopped in the user manager" "$D/systemctl.calls" '--user stop himmel-batch-suite-'
chk 7e "TERM while the service is launching: exit 143" 143 "$RC"
chk 7e "the unit is stopped once, after the client has exited" "client-gone stop " "$(tr '\n' ' ' < "$D/order")"
chk 7e "TERM while the service is launching: the suite is not started unscoped" 0 "$(lines "$D/cmd.log")"
chk 7e "TERM while the service is launching: no unscoped row" 0 "$(rowcount "$(LEDGER)" unscoped)"
mk_box 7c; arm
run_in -- --kind suite
chk 7c "no command is refused" 2 "$RC"
mk_box 7d; arm
run_in -- --kind other -- "$D/cmd"
chk 7d "an unknown kind is refused" 2 "$RC"
chk 7d "an unknown kind does not run the command" 0 "$(lines "$D/cmd.log")"

echo "== 8. run-shell-tests.sh re-execs only on an armed host =="
rst_run() {
  mkdir -p "$D/suites"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$D/suites/test-noop.sh"
  (cd "$ROOT" && env -i HOME="$D/home" PATH="$D/bin:/usr/bin:/bin" XDG_CONFIG_HOME="$D/home/.config" XDG_RUNTIME_DIR="$D/run" \
    CGROUP_RUN_PROC_CGROUP="$D/cg" FLEET_SLICE_PROC_CGROUP="$D/cg" CGROUP_RUN_FS="$D/fs" CGROUP_RUN_OOM_ADJ="$D/oom_adj" \
    CGROUP_RUN_VALUES="$VALUES" CGROUP_RUN_RUN_USER_DIR="$D/runuser" HIMMEL_CGROUP_EVENTS_LEDGER="$D/events.jsonl" \
    HIMMEL_SUITE_SEMAPHORE_DIR="$D/sem" SUITE_SANDBOX=off SUITE_LOCK=0 "$BASH_ABS" "$RST" --scan-repo-of-script "$@" > "$D/out" 2> "$D/err" < /dev/null)
  RC=$?
}
mk_box 8a
rst_run "$D/suites"
chk 8a "unarmed host: a run exits 0" 0 "$RC"
calls_empty 8a
chk 8a "unarmed host: no row" 0 "$(lines "$(LEDGER)")"
mk_box 8b; arm; observe
rst_run "$D/suites"
chk 8b "armed host: a run exits 0" 0 "$RC"
has 8b "armed host: the runner re-ran through the scope" "$D/busctl.calls" 'StartTransientUnit'
chk 8b "armed host: one scoped row" 1 "$(rowcount "$(LEDGER)" scoped)"
mk_box 8c; arm; observe; : > "$D/home/.himmel/state/cgroup-run.off"
rst_run "$D/suites"
chk 8c "kill switch: a run exits 0" 0 "$RC"
calls_empty 8c
mk_box 8d; arm; observe
rst_run --list "$D/suites"
chk 8d "armed host: --list exits 0" 0 "$RC"
calls_empty 8d
chk 8d "armed host: --list leaves no scoped row" 0 "$(rowcount "$(LEDGER)" scoped)"

echo "== 9. the ledger append: shared lock, torn tail, modes =="
mk_box 9a; arm; observe
printf '{"ts":"torn' > "$D/events.jsonl"
umask_was="$(umask)"; umask 022
run_in -- --kind suite -- "$D/cmd"
umask "$umask_was"
chk 9a "torn tail: the new row is on its own line" 1 "$(tail -n 1 "$D/events.jsonl" | jq -r 'select(.cause == "scoped") | 1')"
chk 9a "torn tail: two lines" 2 "$(lines "$D/events.jsonl")"
chk 9a "ledger and lock are mode 600" 2 "$(find "$D/events.jsonl" "$D/events.jsonl.lock" -perm 600 | wc -l | tr -d ' ')"
if command -v flock >/dev/null 2>&1; then
  mk_box 9b; arm; observe
  : > "$D/events.jsonl"
  exec 8>>"$D/events.jsonl.lock"
  flock -x 8
  run_in -- --kind suite -- "$D/cmd" 8>&- &
  runner=$!
  n=0
  while [ ! -s "$D/cmd.log" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  sleep 0.5
  chk 9b "no row is written while the lock is held" 0 "$(lines "$D/events.jsonl")"
  mv "$D/events.jsonl" "$D/events.jsonl.gone"; : > "$D/events.jsonl"
  exec 8>&-
  wait "$runner"
  chk 9b "the row lands in the rotated-in file" 1 "$(rowcount "$D/events.jsonl" scoped)"
  chk 9b "the replaced file got nothing" 0 "$(lines "$D/events.jsonl.gone")"
fi

mk_box 9c; arm; observe
rm -f "$D/bin/flock"
ln -s "$(command -v sh)" "$D/bin/sh"
: > "$D/events.jsonl.lock"
run_in timeout 5 -- --kind suite -- "$D/cmd"
chk 9c "no flock, leftover empty lock: the runner does not hang" 0 "$RC"
chk 9c "the row is written" 1 "$(rowcount "$D/events.jsonl" scoped)"

echo "== 10. the row names the ticket =="
mk_box 10a; arm; observe
run_in HIMMEL_TICKET=FIXTURE-99 -- --kind suite -- "$D/cmd"
chk 10a "HIMMEL_TICKET wins" FIXTURE-99 "$(rowval "$(LEDGER)" scoped ticket)"
mk_box 10b; arm; observe
mk_stub git 'echo feat/fixture-7-s3-warden'
run_in JIRA_PROJECT_KEY=FIXTURE -- --kind suite -- "$D/cmd"
chk 10b "the branch names the ticket" FIXTURE-7 "$(rowval "$(LEDGER)" scoped ticket)"
mk_box 10c; arm; observe
mk_stub git 'echo t3/92adaec0-85f5'
run_in HIMMEL_TICKET=nonsense -- --kind suite -- "$D/cmd"
chk 10c "no ticket is invented" null "$(rowval "$(LEDGER)" scoped ticket)"

echo "== 11. the scope meta survives an exit while the unit is still active =="
mk_box 11a; arm; observe
run_in -- --kind suite -- "$D/cmd"
chk 11a "unit gone: the meta is removed on exit" 0 "$(find "$D/home/.himmel/state/cgroup-scopes" -name '*.meta' 2>/dev/null | wc -l | tr -d ' ')"
mk_box 11b; arm; observe; echo active > "$D/unit.ActiveState"
run_in -- --kind suite -- "$D/cmd"
chk 11b "unit still active: the meta is retained" 1 "$(find "$D/home/.himmel/state/cgroup-scopes" -name '*.meta' 2>/dev/null | wc -l | tr -d ' ')"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$fails FAILED"; exit 1; fi
