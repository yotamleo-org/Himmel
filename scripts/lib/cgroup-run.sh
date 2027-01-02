#!/usr/bin/env bash
# usage: cgroup-run.sh --kind suite -- <command...> | --armed
# Runs a suite in a transient scope under himmel-batch.slice on an armed host; on any other host it execs the command untouched.
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

CR_SELF="${BASH_SOURCE[0]}"
case "$CR_SELF" in /*) ;; *) CR_SELF="$PWD/$CR_SELF" ;; esac
CR_HERE="$(cd "$(dirname "$CR_SELF")" && pwd -P)"
CR_STATE="${HOME:-}/.himmel/state"
CR_SLICE_FILE="${XDG_CONFIG_HOME:-${HOME:-}/.config}/systemd/user/himmel-batch.slice"
CR_EVENTS="${HIMMEL_CGROUP_EVENTS_LEDGER:-${HOME:-}/.himmel/cgroup-events.jsonl}"
CR_VALUES="${CGROUP_RUN_VALUES:-$CR_HERE/../station-ops/cgroup/values.json}"
CR_PROC_CGROUP="${CGROUP_RUN_PROC_CGROUP:-/proc/self/cgroup}"
CR_FS="${CGROUP_RUN_FS:-/sys/fs/cgroup}"
CR_OOM_ADJ="${CGROUP_RUN_OOM_ADJ:-/proc/self/oom_score_adj}"
CR_FSE="$CR_HERE/../handover/fleet-slice-exec.sh"
CR_META=""
CR_META_SC=""
CR_META_TMO=""

cr_meta_write() {
  local dir="${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}/cgroup-scopes"
  mkdir -p "$dir" 2>/dev/null || return 0
  CR_META="$dir/$CR_UNIT.meta"
  printf 'launcher_pid=%s\nparent_pid=%s\n' "$$" "$PPID" > "$CR_META" 2>/dev/null || CR_META=""
}

cr_meta_rm() {
  [ -n "$CR_META" ] || return 0
  if [ -n "$CR_META_SC" ] && [ -n "$CR_META_TMO" ] \
    && "$CR_META_TMO" -k 1 3 "$CR_META_SC" --user is-active --quiet "$CR_UNIT" 2>/dev/null; then
    return 0
  fi
  if [ -n "$CR_META_SC" ] && [ -z "$CR_META_TMO" ] \
    && "$CR_META_SC" --user is-active --quiet "$CR_UNIT" 2>/dev/null; then
    return 0
  fi
  rm -f "$CR_META"
}

cr_armed() {
  [ -z "${HIMMEL_BATCH_SCOPE:-}" ] && [ ! -e "$CR_STATE/cgroup-run.off" ] && [ -e "$CR_SLICE_FILE" ]
}

cr_warn() { printf 'cgroup-run: WARN %s\n' "$*" >&2; }

cr_cgroup_path() {
  local line
  [ -r "$CR_PROC_CGROUP" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in 0::*) printf '%s' "${line#0::}"; return 0 ;; esac
  done < "$CR_PROC_CGROUP"
  return 1
}

CR_TERM=0
CR_STOP_UNIT=""
CR_SC=""
CR_TMO=""

# shellcheck disable=SC2329  # run through the trap in cr_fg
cr_on_term() {
  CR_TERM=1
  kill -TERM "$1" 2>/dev/null || :
}

cr_stop_unit() {
  "$CR_TMO" -k 1 3 "$CR_SC" --user stop "$CR_STOP_UNIT" >/dev/null 2>&1 || :
}

cr_unit_gone() {
  local out
  cr_stop_unit
  out="$("$CR_TMO" -k 1 3 "$CR_SC" --user show -p ActiveState -p Job "$CR_STOP_UNIT" 2>/dev/null)" || return 1
  case "$out" in *Job=[1-9]*) return 1 ;; esac
  case $'\n'"$out"$'\n' in *$'\nActiveState=inactive\n'*|*$'\nActiveState=failed\n'*) return 0 ;; esac
  return 1
}

cr_fg() {
  "$@" 0<&0 &
  local p=$! r
  trap 'cr_on_term "$p"' TERM INT HUP
  wait "$p"
  r=$?
  while kill -0 "$p" 2>/dev/null; do
    wait "$p"
    r=$?
  done
  if [ "$CR_TERM" = 1 ] && [ -n "$CR_STOP_UNIT" ]; then
    cr_stop_unit
  fi
  trap - TERM INT HUP
  return "$r"
}

cr_ticket() {
  local key="${JIRA_PROJECT_KEY:-HIMMEL}" name="${HIMMEL_TICKET:-}"
  if [[ ! "$name" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; then
    name="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)" || return 0
    name="$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
    [[ "$name" =~ (^|[/_-])(${key}-[0-9]+)($|[/_-]) ]] || return 0
    name="${BASH_REMATCH[2]}"
  fi
  printf '%s' "$name"
}

cr_row() {
  local cause="$1" bound="$2" reason="${3:-}" peak="${4:-}" swap="${5:-}" stall="${6:-}" host ts
  command -v jq >/dev/null 2>&1 || return 0
  host="$(hostname 2>/dev/null || echo unknown)"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  local row
  row="$(jq -nc --arg ts "$ts" --arg host "$host" --arg unit "$CR_UNIT" --arg cause "$cause" --arg bound "$bound" --arg reason "$reason" --arg peak "$peak" --arg swap "$swap" --arg stall "$stall" --arg ticket "$(cr_ticket)" \
    '{v: 1, ts: $ts, host: $host, source: "result", kind: "cgroup-event", unit: $unit, class: "suite", cause: $cause, bound: ($bound == "true")}
     + (if $ticket != "" then {ticket: $ticket} else {} end)
     + (if $peak != "" then {peak_bytes: ($peak | tonumber)} else {} end)
     + (if $swap != "" then {swap_peak_bytes: ($swap | tonumber)} else {} end)
     + (if $stall != "" then {mem_full_stall_us: ($stall | tonumber)} else {} end)
     + (if $reason != "" then {reason: $reason} else {} end)' 2>/dev/null)" || return 0
  cr_append_event "$row" 2>/dev/null || cr_warn "cgroup-events row not written ($cause)"
}

cr_append_line() {
  if [ -s "$CR_EVENTS" ] && [ "$(tail -c 1 "$CR_EVENTS" | wc -l)" -eq 0 ]; then
    printf '\n' >> "$CR_EVENTS" || return 1
  fi
  printf '%s\n' "$1" >> "$CR_EVENTS" && chmod 600 "$CR_EVENTS"
}

cr_append_event() (
  umask 077
  dir="$(dirname "$CR_EVENTS")"
  [ -d "$dir" ] || { mkdir -p "$dir" && chmod 700 "$dir"; } || exit 1
  if command -v flock >/dev/null 2>&1; then
    exec 9>> "$CR_EVENTS.lock" || exit 1
    chmod 600 "$CR_EVENTS.lock" 2>/dev/null || :
    flock -x -w 30 9 || exit 1 # prim-ok: with_lock's noclobber fallback spins on the empty lock file flock leaves
  fi
  cr_append_line "$1" 9>&-
)

cr_child() {
  local res="$1" unit="$2" mode="$3" adj="$4" cpath scoped=no peak="" swap="" stall="" rc line=""
  shift 4
  [ "${1:-}" = -- ] && shift
  cpath="$(cr_cgroup_path)" || cpath=""
  [ "${cpath##*/}" = "$unit" ] && scoped=yes
  printf 'started=1\nscoped=%s\n' "$scoped" > "$res"
  if [ "$scoped" = yes ] && [ "$mode" = enforce ]; then
    printf '%s' "$adj" > "$CR_OOM_ADJ" 2>/dev/null || :
  fi
  export HIMMEL_BATCH_SCOPE=1
  cr_fg "$@"
  rc=$?
  if [ "$scoped" = yes ] && [ -r "$CR_FS$cpath/memory.peak" ]; then
    read -r peak < "$CR_FS$cpath/memory.peak" || peak=""
  fi
  if [ "$scoped" = yes ] && [ -r "$CR_FS$cpath/memory.swap.peak" ]; then
    read -r swap < "$CR_FS$cpath/memory.swap.peak" || swap=""
  fi
  if [ "$scoped" = yes ] && [ -r "$CR_FS$cpath/memory.pressure" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        "full "*total=*) stall="${line##*total=}"; stall="${stall%% *}" ;;
      esac
    done < "$CR_FS$cpath/memory.pressure"
  fi
  printf 'started=1\nscoped=%s\npeak=%s\nswap_peak=%s\nfull_stall_us=%s\n' "$scoped" "$peak" "$swap" "$stall" >> "$res"
  return "$rc"
}

cr_plain() {
  export HIMMEL_BATCH_SCOPE=1
  cr_row unscoped false "$1"
  cr_warn "$1 - running unscoped"
  shift
  exec "$@"
}

cr_thrash() {
  local peak="$1" swap="$2" stall="$3" mh="$4" stall_cap="${HIMMEL_CGROUP_THRASH_STALL_US:-30000000}" swap_cap="${HIMMEL_CGROUP_THRASH_SWAP_BYTES:-268435456}"
  case "$stall_cap" in ''|*[!0-9]*) stall_cap=30000000 ;; esac
  case "$swap_cap" in ''|*[!0-9]*) swap_cap=268435456 ;; esac
  if [ "${stall:-0}" -ge "$stall_cap" ] \
    || { [ "${swap:-0}" -ge "$swap_cap" ] && [ -n "$peak" ] && [ "$peak" -ge "$mh" ]; }; then
    cr_warn "cgroup thrash detected in $CR_UNIT: peak=${peak:-?} memory.high=$mh swap_peak=${swap:-0} full_stall_us=${stall:-0}; set SHELLCHECK_RANGE_JOBS=1 and run fewer concurrent suites"
    cr_row cgroup-thrash "$CR_BOUND" "swap or reclaim stall over the thrash threshold" "$peak" "$swap" "$stall"
  fi
}

cr_unit_evidence() {
  local unit="$1" sc="$2" tmo="$3" out load="" result="" k v
  if [ -z "$sc" ] || ! out="$("$tmo" -k 1 3 "$sc" --user show -p LoadState -p Result "$unit" 2>/dev/null)"; then
    cr_row oom-evidence-unavailable "$CR_BOUND" "unit state unreadable"
    return 0
  fi
  while IFS='=' read -r k v; do
    case "$k" in LoadState) load="$v" ;; Result) result="$v" ;; esac
  done <<< "$out"
  [ "$load" = loaded ] || return 0
  [ "$result" != oom-kill ] || cr_row cgroup-oom "$CR_BOUND" "Result=oom-kill"
  "$tmo" -k 1 3 "$sc" --user reset-failed "$unit" >/dev/null 2>&1 || :
}

cr_run() {
  local mode=enforce reason="" busctl="" tmo="" sc="" sdrun="" vals mh mx ms oom tso adj
  local slice_max cpath="" caller="" usermgr=no rt res epoch rc k v name started=no scoped=no peak="" swap="" stall=""
  local -a opts envargs
  [ ! -e "$CR_STATE/cgroup-run.observe" ] || mode=observe
  CR_BOUND=false
  epoch="$(date +%s)"
  CR_UNIT="himmel-batch-suite-$$-$epoch"

  [ "$(uname -s)" = Linux ] || reason="not a Linux host"
  command -v jq >/dev/null 2>&1 || reason="no jq"
  tmo="$(command -v timeout)" || reason="no timeout"
  sc="$(command -v systemctl)" || sc=""
  if [ -z "$reason" ]; then
    vals="$(jq -r '.class_values.suite | [.MemoryHigh, .MemoryMax, .MemorySwapMax, .OOMPolicy, .TimeoutStopSec_us, .oom_score_adj] | map(tostring) | join(" ")' "$CR_VALUES" 2>/dev/null)" || vals=""
    read -r mh mx ms oom tso adj <<< "$vals"
    case "$mh$mx$ms$tso$adj" in ''|*[!0-9]*) reason="no readable suite values" ;; esac
    case "$oom" in continue|stop|kill) ;; *) reason="no readable suite values" ;; esac
  fi

  cpath="$(cr_cgroup_path)" || cpath=""
  case "$cpath" in */user@"$UID".service/*) usermgr=yes ;; esac
  caller="${cpath##*/}"
  case "$caller" in init.scope|user@*) caller="" ;; *.scope|*.service) ;; *) caller="" ;; esac

  if [ -z "$reason" ]; then
    mkdir -p "$CR_STATE" 2>/dev/null || :
    res="$(mktemp "$CR_STATE/cgroup-run.XXXXXX")" || { reason="no result file"; res=""; }
  fi

  if [ -z "$reason" ] && [ "$usermgr" = yes ]; then
    busctl="$(command -v busctl)" || reason="no busctl"
  elif [ -z "$reason" ]; then
    sdrun="$(command -v systemd-run)" || reason="no systemd-run"
    rt="${XDG_RUNTIME_DIR:-${CGROUP_RUN_RUN_USER_DIR:-/run/user}/$UID}"
    if [ -z "$reason" ]; then
      [ -e "$rt/bus" ] || reason="no user manager bus"
    fi
    if [ -z "$reason" ]; then
      [ -n "$sc" ] && [ -n "$("$tmo" -k 1 3 "$sc" --user is-system-running 2>/dev/null)" ] || reason="user manager does not answer"
    fi
  fi
  [ -z "$reason" ] || { [ -z "${res:-}" ] || rm -f "$res"; cr_plain "$reason" "$@"; }
  if [ "$usermgr" = yes ]; then CR_UNIT="$CR_UNIT.scope"; else CR_UNIT="$CR_UNIT.service"; fi
  cr_meta_write
  CR_META_SC="$sc" CR_META_TMO="$tmo"
  trap cr_meta_rm EXIT

  if [ "$mode" = enforce ] && [ -n "$sc" ]; then
    slice_max="$("$tmo" -k 1 3 "$sc" --user show -p MemoryMax himmel-batch.slice 2>/dev/null)" || slice_max=""
    if [ "$slice_max" = MemoryMax=infinity ]; then
      [ "$usermgr" = yes ] && [ -n "$caller" ] && CR_BOUND=true
      cr_warn "himmel-batch.slice has no MemoryMax; per-scope caps still hold"
      cr_row batch-uncapped "$CR_BOUND"
      CR_BOUND=false
    fi
  fi

  if [ "$usermgr" = yes ]; then
    opts=(--unit "$CR_UNIT" --slice himmel-batch.slice --collect inactive --prop "TimeoutStopUSec t $tso")
    if [ "$mode" = enforce ]; then
      opts+=(--prop "MemoryHigh t $mh" --prop "MemoryMax t $mx" --prop "MemorySwapMax t $ms" --prop "OOMPolicy s $oom")
    fi
    [ -z "$caller" ] || { opts+=(--caller "$caller"); CR_BOUND=true; }
    mkdir -p "$CR_STATE" 2>/dev/null || :
    cr_fg "$BASH" -p "$CR_FSE" "$busctl" "$tmo" "$CR_STATE/cgroup-run.log" "${opts[@]}" -- "$BASH" "$CR_SELF" --child "$res" "$CR_UNIT" "$mode" "$adj" -- "$@"
    rc=$?
  else
    export XDG_RUNTIME_DIR="$rt"
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || export DBUS_SESSION_BUS_ADDRESS="unix:path=$rt/bus"
    envargs=()
    for name in $(compgen -e); do
      case "$name" in
        XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS|PWD|OLDPWD|SHLVL|_|HIMMEL_BATCH_SCOPE|BASH_*|BASHOPTS|SHELLOPTS) continue ;;
        [A-Za-z_]*) ;;
        *) continue ;;
      esac
      case "$name" in *[!A-Za-z0-9_]*) continue ;; esac
      envargs+=(-E "$name")
    done
    opts=(-p "TimeoutStopSec=$((tso / 1000000))s" -p CollectMode=inactive)
    if [ "$mode" = enforce ]; then
      opts+=(-p "MemoryHigh=$mh" -p "MemoryMax=$mx" -p "MemorySwapMax=$ms" -p "OOMPolicy=$oom")
    fi
    CR_STOP_UNIT="$CR_UNIT" CR_SC="$sc" CR_TMO="$tmo"
    local arg d='$' dd='$$'
    local -a cmd=()
    for arg in "$BASH" "$CR_SELF" --child "$res" "$CR_UNIT" "$mode" "$adj" -- "$@"; do
      cmd+=("${arg//"$d"/"$dd"}")
    done
    cr_fg "$sdrun" --user --wait --pipe --quiet --slice=himmel-batch.slice "--unit=$CR_UNIT" "--working-directory=$PWD" \
      "${opts[@]}" ${envargs[@]+"${envargs[@]}"} -- "${cmd[@]}"
    rc=$?
    if [ "$rc" -ne 0 ] && [ "$CR_TERM" != 1 ] && ! grep -q '^started=1$' "$res" && ! cr_unit_gone; then
      rm -f "$res"
      cr_warn "$CR_UNIT is not confirmed stopped - not running the command unscoped"
      exit "$rc"
    fi
  fi

  while IFS='=' read -r k v; do
    case "$k" in started) started=yes ;; scoped) scoped="$v" ;; peak) peak="$v" ;; swap_peak) swap="$v" ;; full_stall_us) stall="$v" ;; esac
  done < "$res"
  rm -f "$res"

  if [ "$started" != yes ]; then
    [ "${CR_TERM:-}" != 1 ] || exit 143
    CR_BOUND=false
    cr_warn "the scope did not start the command - running unscoped"
    cr_row unscoped false "the scope did not start the command"
    export HIMMEL_BATCH_SCOPE=1
    cr_meta_rm
    exec "$@"
  fi
  if [ "$scoped" = yes ]; then
    case "$peak" in ''|*[!0-9]*) peak="" ;; esac
    case "$swap" in ''|*[!0-9]*) swap="" ;; esac
    case "$stall" in ''|*[!0-9]*) stall="" ;; esac
    cr_row scoped "$CR_BOUND" "" "$peak" "$swap" "$stall"
    cr_thrash "$peak" "$swap" "$stall" "$mh"
    [ "$rc" -eq 0 ] || cr_unit_evidence "$CR_UNIT" "$sc" "$tmo"
  else
    CR_BOUND=false
    cr_warn "the command ran outside its scope"
    cr_row unscoped false "scope not entered"
  fi
  exit "$rc"
}

main() {
  case "${1:-}" in
    --armed) cr_armed; exit $? ;;
    --child) shift; cr_child "$@"; exit $? ;;
    --kind)
      [ "${2:-}" = suite ] || { echo "cgroup-run: --kind must be suite" >&2; exit 2; }
      shift 2
      [ "${1:-}" = -- ] && shift
      [ "$#" -gt 0 ] || { echo "cgroup-run: no command" >&2; exit 2; }
      cr_armed || exec "$@"
      cr_run "$@"
      ;;
    *) echo "usage: cgroup-run.sh --kind suite -- <command...> | --armed" >&2; exit 2 ;;
  esac
}

main "$@"
