#!/usr/bin/env bash
#
# usage: fleet-slice-exec.sh <busctl> <timeout> <log> -- <command...>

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
    case "$line" in */himmel-fleet.slice/"$1") return 0 ;; esac
  done < "$f"
  return 1
}

main() {
  set +e
  local reasons="" rc epoch unit now i sleepbin="" s
  FS_BUSCTL="$1" FS_TIMEOUT="$2"
  local log="$3"
  shift 3
  [ "${1:-}" = -- ] && shift
  fs_secs FS_CALL_S "$FS_CALL_MS"
  fs_secs FS_KILL_S "$FS_KILL_MS"

  fs_call SetUnitProperties 'sba(sv)' himmel.slice true 1 CPUWeight t 30
  rc=$?
  [ "$rc" -eq 0 ] || reasons="weight rc=$rc"

  printf -v epoch '%(%s)T' -1
  unit="himmel-fleet-$$-$epoch.scope"
  fs_call StartTransientUnit 'ssa(sv)a(sa(sv))' "$unit" fail 3 PIDs au 1 "$$" Slice s himmel-fleet.slice CollectMode s inactive-or-failed 0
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
