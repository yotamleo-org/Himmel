#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the row helpers
# Promise: the wrapper runs the command exactly once, as the same pid, whatever the D-Bus calls do, and the suites never open a real scope.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
WRAP="$HERE/fleet-slice-exec.sh"
if [ "$(uname -s)" != Linux ]; then echo "SKIP - fleet-slice-exec.sh runs on Linux only"; exit 0; fi
BASH_ABS="$(command -v bash)"
TIMEOUT_ABS=""
for _t in /usr/bin/timeout /bin/timeout; do [ -x "$_t" ] && { TIMEOUT_ABS="$_t"; break; }; done
if [ -z "$TIMEOUT_ABS" ]; then echo "SKIP - no /usr/bin/timeout"; exit 0; fi
T="$(mktemp -d "${TMPDIR:-.}/fleet-slice-exec-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

fails=0
FAILED=" "
QUIET=0
row_ok()   { [ "$QUIET" = 1 ] || echo "ok - $1"; }
row_fail() { FAILED="$FAILED$1 "; [ "$QUIET" = 1 ] || { echo "FAIL - $1: $2"; fails=$((fails + 1)); }; }
chk() { if [ "$3" = "$4" ]; then row_ok "$1 $2"; else row_fail "$1" "$2: expected [$3] got [$4]"; fi; }
has() {
  if grep -qF -- "$4" "$3" 2>/dev/null; then row_ok "$1 $2"; else row_fail "$1" "$2: [$4] not in $3"; fi
}
hasnt() {
  if grep -qF -- "$4" "$3" 2>/dev/null; then row_fail "$1" "$2: [$4] is in $3"; else row_ok "$1 $2"; fi
}

mk_busctl() {
  local d="$1"
  mkdir -p "$d"
  mkfifo "$d/fifo"
  : > "$d/cg"
  {
    printf '#!%s -p\n' "$BASH_ABS"
    printf 'D=%q W_RC=%s S_RC=%s MOVE=%s MODE=%s\n' "$d" "$2" "$3" "$4" "$5"
    cat <<'STUB'
printf '%s\n' "$*" >> "$D/calls"
case "$MODE" in
  noisy) echo "REPLY-TEXT"; echo "ERROR-TEXT" >&2 ;;
  sleep) exec sleep 30 ;;
esac
method=""; stage=0; unit=""
for a in "$@"; do
  case "$stage" in
    0) case "$a" in SetUnitProperties|StartTransientUnit) method="$a"; stage=1 ;; esac ;;
    1) stage=2 ;;
    2) unit="$a"; stage=3 ;;
  esac
done
case "$method" in
  SetUnitProperties) exit "$W_RC" ;;
  StartTransientUnit)
    if [ "$S_RC" = 0 ]; then
      sl=himmel-fleet.slice
      case "$*" in *"Slice s himmel-batch.slice"*) sl=himmel-batch.slice ;; esac
      line="0::/user.slice/user-1000.slice/user@1000.service/himmel.slice/$sl/$unit"
      case "$MOVE" in
        now) printf '%s\n' "$line" >> "$D/cg" ;;
        late) ( exec 8<>"$D/fifo"; read -r -t 0.25 -u 8 _x; printf '%s\n' "$line" >> "$D/cg" ) & ;;
      esac
    fi
    exit "$S_RC" ;;
esac
exit 0
STUB
  } > "$d/busctl"
  chmod 755 "$d/busctl"
}

mk_cmd() {
  { printf '#!%s -p\n' "$BASH_ABS"; printf 'D=%q EXIT=%s\n' "$1" "$2"; cat <<'CMD'
printf x >> "$D/counter"
printf '%s\n' "$$"
exit "$EXIT"
CMD
  } > "$1/cmd"
  chmod 755 "$1/cmd"
}

ENVV=()
OPTS=()
fse() {
  local w="$1" d="$2"
  env "FLEET_SLICE_PROC_CGROUP=$d/cg" "XDG_RUNTIME_DIR=$d" "XDG_CONFIG_HOME=$d/xdg" ${ENVV[@]+"${ENVV[@]}"} \
    "$BASH_ABS" -p "$w" "$d/busctl" "$TIMEOUT_ABS" "${LOGF:-$d/log}" ${OPTS[@]+"${OPTS[@]}"} -- "$d/cmd" > "$d/out" 2> "$d/err" < /dev/null &
  WPID=$!
  wait "$WPID"
  WRC=$?
}
counter() { local n; n="$(cat "$1/counter" 2>/dev/null)"; printf '%s' "${#n}"; }
newdir() { mkdir -p "$T/$RUN/$1"; printf '%s' "$T/$RUN/$1"; }

rows() {
  local w="$1" d
  RUN="$2"
  FAILED=" "
  ENVV=(); LOGF=""

  d="$(newdir 6a)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  fse "$w" "$d"
  chk 6a "success: the command runs once" 1 "$(counter "$d")"
  chk 6a "success: exit 0" 0 "$WRC"
  hasnt 6a "success: no WARN" "$d/log" "WARN"
  has 6a "stub busctl was called (not the system one)" "$d/calls" "StartTransientUnit"
  has 6a "StartTransientUnit holds the wrapper's own pid" "$d/calls" " PIDs au 1 $WPID "
  has 6a "StartTransientUnit names himmel-fleet.slice" "$d/calls" "Slice s himmel-fleet.slice"
  has 6a "SetUnitProperties sets CPUWeight 30" "$d/calls" "CPUWeight t 30"
  has 6a "SetUnitProperties is runtime only" "$d/calls" "himmel.slice true 1 CPUWeight t 30"

  d="$(newdir 6b)"; mk_busctl "$d" 0 1 never plain; mk_cmd "$d" 0
  fse "$w" "$d"
  chk 6b "StartTransientUnit rc 1: the command runs once" 1 "$(counter "$d")"
  has 6b "WARN scope rc=1" "$d/log" "WARN cpuslice=FAIL:scope rc=1 - launching unthrottled"
  [ -s "$d/calls" ] && row_ok "6b stub busctl log non-empty" || row_fail 6b "stub busctl log empty"

  d="$(newdir 6c)"; mk_busctl "$d" 0 0 never plain; mk_cmd "$d" 0
  fse "$w" "$d"
  chk 6c "rc 0 but no move: the command runs once" 1 "$(counter "$d")"
  has 6c "WARN scope not entered" "$d/log" "WARN cpuslice=FAIL:scope not entered - launching unthrottled"
  [ -s "$d/calls" ] && row_ok "6c stub busctl log non-empty" || row_fail 6c "stub busctl log empty"

  d="$(newdir 6d)"; mk_busctl "$d" 1 0 now plain; mk_cmd "$d" 0
  fse "$w" "$d"
  chk 6d "SetUnitProperties rc 1: the command runs once" 1 "$(counter "$d")"
  has 6d "StartTransientUnit is still called" "$d/calls" "StartTransientUnit"
  chk 6d "StartTransientUnit is called once" 1 "$(grep -c StartTransientUnit "$d/calls" 2>/dev/null)"
  has 6d "WARN weight rc=1" "$d/log" "WARN cpuslice=FAIL:weight rc=1 - launching unthrottled"

  d="$(newdir 6e)"; mk_busctl "$d" 0 0 never sleep; mk_cmd "$d" 0
  local t0 t1
  t0="$(date +%s%N)"
  fse "$w" "$d"
  t1="$(date +%s%N)"
  chk 6e "hung busctl: the command runs once" 1 "$(counter "$d")"
  chk 6e "hung busctl: within 3 s" yes "$([ $(( (t1 - t0) / 1000000 )) -lt 3000 ] && echo yes || echo "no ($(( (t1 - t0) / 1000000 )) ms)")"
  has 6e "hung busctl: WARN" "$d/log" "WARN cpuslice=FAIL:"
  [ -s "$d/calls" ] && row_ok "6e stub busctl log non-empty" || row_fail 6e "stub busctl log empty"

  d="$(newdir 6f)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 3
  fse "$w" "$d"
  chk 6f "the command exits 3: the wrapper's pid exits 3" 3 "$WRC"
  chk 6f "the command exits 3: it ran once" 1 "$(counter "$d")"
  [ -s "$d/calls" ] && row_ok "6f stub busctl log non-empty" || row_fail 6f "stub busctl log empty"

  d="$(newdir 6g)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  fse "$w" "$d"
  chk 6g "the command's \$\$ is the wrapper's pid" "$WPID" "$(head -n 1 "$d/out")"
  [ -s "$d/calls" ] && row_ok "6g stub busctl log non-empty" || row_fail 6g "stub busctl log empty"

  d="$(newdir 6h)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  printf 'touch %q\n' "$d/bash-env-ran" > "$d/benv"
  # shellcheck disable=SC2154  # the exported functions are expanded by the child shell, not here
  ENVV=("BASH_ENV=$d/benv" "BASH_FUNC_busctl%%=() { touch $d/fn-busctl; }" "BASH_FUNC_sleep%%=() { touch $d/fn-sleep; }" "BASH_FUNC_timeout%%=() { touch $d/fn-timeout; }")
  fse "$w" "$d"
  ENVV=()
  chk 6h "bash -p: the BASH_ENV file is not read" no "$([ -e "$d/bash-env-ran" ] && echo yes || echo no)"
  chk 6h "bash -p: no imported function is used" none "$(find "$d" -maxdepth 1 -name 'fn-*' | head -n 1 | grep . || echo none)"
  chk 6h "bash -p: the command runs once" 1 "$(counter "$d")"
  [ -s "$d/calls" ] && row_ok "6h stub busctl log non-empty" || row_fail 6h "stub busctl log empty"

  d="$(newdir 6i)"; mk_busctl "$d" 0 1 never plain; mk_cmd "$d" 0
  LOGF="$d/no-such-dir/log"
  fse "$w" "$d"
  LOGF=""
  chk 6i "unwritable log: the command runs once" 1 "$(counter "$d")"
  chk 6i "unwritable log: the wrapper's stderr is empty" 0 "$(wc -c < "$d/err" | tr -d ' ')"
  [ -s "$d/calls" ] && row_ok "6i stub busctl log non-empty" || row_fail 6i "stub busctl log empty"

  d="$(newdir 6j)"; mk_busctl "$d" 0 0 late noisy; mk_cmd "$d" 0
  ENVV=("PATH=")
  fse "$w" "$d"
  ENVV=()
  chk 6j "the command runs once" 1 "$(counter "$d")"
  hasnt 6j "no busctl reply text reaches the command's stdout" "$d/out" "REPLY-TEXT"
  hasnt 6j "no busctl error text reaches the command's stderr" "$d/err" "ERROR-TEXT"
  hasnt 6j "an empty PATH does not stop the poll (the late move is seen: no WARN)" "$d/log" "WARN"
  [ -s "$d/calls" ] && row_ok "6j stub busctl log non-empty" || row_fail 6j "stub busctl log empty"
}

echo "== rows 6a-6j =="
rows "$WRAP" real

HIM_CALL='--quiet --timeout=700ms --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager'

ext_rows() {
  local w="$1" d want got
  RUN="$2"
  ENVV=(); LOGF=""; OPTS=()

  d="$(newdir 7a)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  fse "$w" "$d"
  want="$HIM_CALL SetUnitProperties sba(sv) himmel.slice true 1 CPUWeight t 30
$HIM_CALL StartTransientUnit ssa(sv)a(sa(sv)) himmel-fleet-$WPID-EPOCH.scope fail 3 PIDs au 1 $WPID Slice s himmel-fleet.slice CollectMode s inactive-or-failed 0"
  got="$(sed -E 's/(himmel-fleet-[0-9]+-)[0-9]+\.scope/\1EPOCH.scope/' "$d/calls")"
  chk 7a "no unit name, no property list, no caller: the busctl calls are today's, byte for byte" "$want" "$got"

  d="$(newdir 7b)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  mkdir -p "$d/xdg/systemd/user"; : > "$d/xdg/systemd/user/himmel.slice"
  fse "$w" "$d"
  hasnt 7b "himmel.slice installed: no runtime weight call" "$d/calls" "SetUnitProperties"
  has 7b "himmel.slice installed: the scope call is unchanged" "$d/calls" "Slice s himmel-fleet.slice CollectMode s inactive-or-failed 0"
  chk 7b "himmel.slice installed: the command runs once" 1 "$(counter "$d")"
  hasnt 7b "himmel.slice installed: no WARN" "$d/log" "WARN"

  d="$(newdir 7c)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  mkdir -p "$d/xdg/systemd/user"; : > "$d/xdg/systemd/user/himmel.slice"
  OPTS=(--unit himmel-batch-suite-9-9.scope --slice himmel-batch.slice --collect inactive --prop "MemoryHigh t 100" --caller t3code-claude-ab.scope)
  fse "$w" "$d"
  OPTS=()
  want="$HIM_CALL StartTransientUnit ssa(sv)a(sa(sv)) himmel-batch-suite-9-9.scope fail 6 PIDs au 1 $WPID Slice s himmel-batch.slice CollectMode s inactive MemoryHigh t 100 BindsTo as 1 t3code-claude-ab.scope After as 1 t3code-claude-ab.scope 0"
  chk 7c "unit, slice, collect mode, property and caller reach the scope call" "$want" "$(cat "$d/calls")"
  chk 7c "the command runs once" 1 "$(counter "$d")"
  hasnt 7c "the scope is seen in the named slice: no WARN" "$d/log" "WARN"

  d="$(newdir 7d)"; mk_busctl "$d" 0 0 now plain; mk_cmd "$d" 0
  OPTS=(--unit himmel-batch-suite-9-9.scope --slice himmel-batch.slice)
  fse "$w" "$d"
  OPTS=()
  has 7d "a unit name alone still sets the weight when no himmel.slice file exists" "$d/calls" "CPUWeight t 30"
  has 7d "a unit name alone: the name is used" "$d/calls" "himmel-batch-suite-9-9.scope fail 3 PIDs"
}
ext_rows "$WRAP" ext

mutant() {
  mkdir -p "$T/mut/$1"
  sed -e "$2" "$WRAP" > "$T/mut/$1/fleet-slice-exec.sh"
  if cmp -s "$WRAP" "$T/mut/$1/fleet-slice-exec.sh"; then echo "FAIL - mutation $1 changed nothing"; fails=$((fails + 1)); fi
}
all_in() { local f="$1" r; shift; for r in "$@"; do case "$f" in *" $r "*) ;; *) return 1 ;; esac; done; return 0; }

echo "== mutations of the wrapper =="
QUIET=1
mutant twice 's/^\( *\)exec "\$@"$/\1"$@"; exec "$@"/'
rows "$T/mut/twice/fleet-slice-exec.sh" mut-twice
M1="$FAILED"
mutant noexec 's/^\( *\)exec "\$@"$/\1"$@"/'
rows "$T/mut/noexec/fleet-slice-exec.sh" mut-noexec
M2="$FAILED"
mutant persist 's/himmel\.slice true 1/himmel.slice false 1/'
rows "$T/mut/persist/fleet-slice-exec.sh" mut-persist
M3="$FAILED"
QUIET=0
all_in "$M1" 6a 6b 6c 6d 6e 6f && echo "ok - mutation \"\$@\"; exec \"\$@\" turns 6a-6f RED (counter 2): $M1" || { echo "FAIL - mutation \"\$@\"; exec \"\$@\" did not turn 6a-6f RED: [$M1]"; fails=$((fails + 1)); }
all_in "$M2" 6g && echo "ok - mutation exec \"\$@\" -> \"\$@\" turns 6g RED (the pid differs): $M2" || { echo "FAIL - mutation without exec did not turn 6g RED: [$M2]"; fails=$((fails + 1)); }
all_in "$M3" 6a && echo "ok - mutation (iii) runtime true -> false turns 6a RED: $M3" || { echo "FAIL - mutation (iii) did not turn 6a RED: [$M3]"; fails=$((fails + 1)); }

echo "== the wrapper's budget =="
eval "$(grep -E '^FS_(CALL_MS|KILL_MS|POLLS|POLL_MS)=[0-9]+$' "$WRAP")"
eval "$(grep -E '^FS_BUDGET_MS=' "$WRAP")"
chk budget "the pre-exec budget is 2.5 s" 2500 "${FS_BUDGET_MS:-unset}"

echo "== isolation list: every suite that builds a launch sets the off switch before its first assertion =="
cd "$ROOT" || exit 1
iso_pat='HEADED_ARM_CPUSLICE'
iso_sh() {
  local f="$1" n_exp n_first
  n_exp="$(grep -nE "^[[:space:]]*export ${iso_pat}=off([[:space:]]|\$)" "$f" | head -n 1 | cut -d: -f1)"
  if [ -z "$n_exp" ] && grep -qE '^[[:space:]]*\.[[:space:]]+.*testlib-headed-arm-worker\.sh' "$f"; then
    n_exp="$(grep -nE '^[[:space:]]*\.[[:space:]]+.*testlib-headed-arm-worker\.sh' "$f" | head -n 1 | cut -d: -f1)"
    iso_sh scripts/handover/chief-kit/tests/testlib-headed-arm-worker.sh || return 1
  fi
  [ -n "$n_exp" ] || return 1
  n_first="$(grep -nE '^[[:space:]]*(check|contains|not_contains|ends_with|assert[A-Za-z_]*|pass|fail|expect[A-Za-z_]*)[[:space:]]+["'"'"'$]' "$f" | head -n 1 | cut -d: -f1)"
  [ -z "$n_first" ] || [ "$n_exp" -lt "$n_first" ]
}
iso_other() { grep -qE "${iso_pat}['\"]?[:=,]?[[:space:]]*['\"]off['\"]" "$1"; }
konsole_word="KONSOLE_""CMD"
iso_list="$( { git grep -l -e "$konsole_word" -- '*test*' ; ls scripts/handover/test-arm-resume*.sh; } | sort -u )"
iso_bad=""
iso_n=0
for f in $iso_list; do
  iso_n=$((iso_n + 1))
  case "$f" in
    *.sh) iso_sh "$f" || iso_bad="$iso_bad $f" ;;
    *.py|*.mjs) iso_other "$f" || iso_bad="$iso_bad $f" ;;
    *) iso_bad="$iso_bad $f" ;;
  esac
done
chk iso "every listed suite ($iso_n files) sets HEADED_ARM_CPUSLICE=off" "" "$iso_bad"
iso_has_base=no
case "$iso_list" in *scripts/handover/test-arm-resume-base.sh*) iso_has_base=yes ;; esac
chk iso "the list holds the arm-resume suites" yes "$iso_has_base"
mkdir -p "$T/iso-mut"
sed -e "s/^export ${iso_pat}=off/${iso_pat}=off/" scripts/handover/test-headed-arm.sh > "$T/iso-mut/test-headed-arm.sh"
chk iso "mutation: an unexported assignment is not accepted" no "$(iso_sh "$T/iso-mut/test-headed-arm.sh" && echo yes || echo no)"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$fails FAILED"; exit 1; fi
