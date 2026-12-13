#!/usr/bin/env bash
# usage: fleet-slice-exec.sh <busctl> <timeout> <log> [--unit NAME] [--slice SLICE] [--collect MODE] [--prop "NAME SIG VALUE"]... [--caller UNIT] -- <command...>

# shellcheck disable=SC2034,SC2153  # FS_BUDGET_MS is read by the suites; FS_CALL_S, FS_KILL_S and FS_POLL_S are set by fs_secs
FS_CALL_MS=800
FS_KILL_MS=200
FS_POLLS=5
FS_POLL_MS=100
FS_BUDGET_MS=$(( 2*(FS_CALL_MS+FS_KILL_MS) + FS_POLLS*FS_POLL_MS ))

fs_secs() {
  printf -v "$1" '%d.%03d' $(( $2 / 1000 )) $(( $2 % 1000 ))
}

fs_call() {
  XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$UID} "$FS_TIMEOUT" -k "$FS_KILL_S" "$FS_CALL_S" "$FS_BUSCTL" --quiet --timeout=700ms --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager "$@" >/dev/null 2>&1
}

fs_entered() {
  local line f="${FLEET_SLICE_PROC_CGROUP:-/proc/self/cgroup}"
  [ -r "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in */"$FS_SLICE"/"$1") return 0 ;; esac
  done < "$f"
  return 1
}

main() {
  set +e
  local reasons="" rc epoch unit="" now i sleepbin="" s caller="" collect=inactive-or-failed nprops=3
  local -a words extra=()
  FS_BUSCTL="$1" FS_TIMEOUT="$2" FS_SLICE=himmel-fleet.slice
  local log="$3"
  shift 3
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --unit) unit="$2"; shift 2 ;;
      --slice) FS_SLICE="$2"; shift 2 ;;
      --collect) collect="$2"; shift 2 ;;
      --caller) caller="$2"; shift 2 ;;
      --prop) read -r -a words <<< "$2"; extra+=("${words[@]}"); nprops=$((nprops + 1)); shift 2 ;;
      *) break ;;
    esac
  done
  [ "${1:-}" = -- ] && shift
  fs_secs FS_CALL_S "$FS_CALL_MS"
  fs_secs FS_KILL_S "$FS_KILL_MS"

  if [ ! -e "${XDG_CONFIG_HOME:-${HOME:-}/.config}/systemd/user/himmel.slice" ]; then
    fs_call SetUnitProperties 'sba(sv)' himmel.slice true 1 CPUWeight t 30
    rc=$?
    [ "$rc" -eq 0 ] || reasons="weight rc=$rc"
  fi

  printf -v epoch '%(%s)T' -1
  [ -n "$unit" ] || unit="himmel-fleet-$$-$epoch.scope"
  [ -z "$caller" ] || { extra+=(BindsTo as 1 "$caller" After as 1 "$caller"); nprops=$((nprops + 2)); }
  fs_call StartTransientUnit 'ssa(sv)a(sa(sv))' "$unit" fail "$nprops" PIDs au 1 "$$" Slice s "$FS_SLICE" CollectMode s "$collect" ${extra[@]+"${extra[@]}"} 0
  rc=$?
  if [ "$rc" -ne 0 ]; then
    reasons="${reasons:+$reasons; }scope rc=$rc"
  else
    for s in /usr/bin/sleep /bin/sleep; do [ -x "$s" ] && { sleepbin="$s"; break; }; done
    fs_secs FS_POLL_S "$FS_POLL_MS"
    rc=1
    for (( i = 0; i < FS_POLLS; i++ )); do
      if fs_entered "$unit"; then rc=0; break; fi
      [ -n "$sleepbin" ] || break
      "$sleepbin" "$FS_POLL_S"
    done
    if [ "$rc" -ne 0 ]; then
      if [ -n "$sleepbin" ]; then reasons="${reasons:+$reasons; }scope not entered"; else reasons="${reasons:+$reasons; }scope not checked"; fi
    fi
  fi

  if [ -n "$reasons" ]; then
    printf -v now '%(%F_%T)T' -1
    printf '%s fleet-slice-exec: WARN cpuslice=FAIL:%s - launching unthrottled\n' "$now" "$reasons" 2>/dev/null >> "$log"  # swallow-ok: a missing log must not stop the launch
  fi
  exec "$@"
}

main "$@"
