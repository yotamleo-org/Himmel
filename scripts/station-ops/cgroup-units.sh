#!/usr/bin/env bash
# standalone-cli: operator — install or remove the Himmel cgroup slice and service units in the user manager
# Usage: cgroup-units.sh arm [--enforce] | disarm | nice-recipe | Exit: 0 done; 1 refused or a step failed; 2 usage. arm writes the observe form (--enforce adds the batch slice memory lines); nothing is enabled or started.
set -uo pipefail

CU_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CU_ROOT="$(cd "$CU_HERE/../.." && pwd -P)"
CU_SRC="$CU_HERE/units"
CU_VALUES="${CGROUP_UNITS_VALUES:-${HIMMEL_CGROUP_VALUES:-$CU_HERE/cgroup/values.json}}"
CU_MARK="# himmel cgroup-units.sh: rendered file, removed by disarm"
CU_UNITS="himmel.slice himmel-batch.slice himmel-cgroup-sampler.service himmel-cgroup-warden.service"
# shellcheck source=../lib/prim.sh
. "$CU_ROOT/scripts/lib/prim.sh"

cu_say() { printf 'cgroup-units: %s\n' "$*" >&2; }
cu_die() { cu_say "$*"; exit 1; }
cu_usage() { cu_say "usage: cgroup-units.sh arm [--enforce] | disarm | nice-recipe"; exit 2; }

cu_ours() {
  local first=""
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  IFS= read -r first < "$1" || : # read-sink-ok: first line of one of the four unit files, only compared with the marker
  [ "$first" = "$CU_MARK" ]
}

cu_value() {
  local v
  v="$(jq -er ".class_values.$1 | numbers | floor | select(. >= ${2:-1})" "$CU_VALUES" 2>/dev/null)" || cu_die "no number of at least ${2:-1} at class_values.$1 in $CU_VALUES: nothing written"
  printf '%s' "$v"
}

cu_lock() {
  exec 9< "$CU_DIR" || cu_die "cannot open $CU_DIR"
  # prim-ok: non-blocking lock on the unit dir itself, held to exit; a lock file would be left behind after disarm
  flock -n 9 || cu_die "another cgroup-units run holds $CU_DIR: nothing changed"
}

cu_reload() { systemctl --user daemon-reload || cu_die "systemctl --user daemon-reload failed"; } # t13b-ok: operator-run arm or disarm reloads the user manager once, starts no process of its own

cu_arm() {
  local enforce="$1" u f line out batch_w himmel_w high="" max="" swap="" i=0
  local -a rendered=()
  command -v jq >/dev/null 2>&1 || cu_die "jq is required"
  case "$CU_ROOT" in *[!A-Za-z0-9/._-]*) cu_die "the checkout path '$CU_ROOT' cannot go into a unit file" ;; esac
  for f in cgroup-sampler.ts cgroup-warden.ts; do
    [ -r "$CU_HERE/$f" ] || cu_die "cannot read $CU_HERE/$f, which a unit runs: nothing written"
  done
  batch_w="$(cu_value batch_slice.CPUWeight)" || exit 1
  himmel_w="$(cu_value himmel_slice.CPUWeight)" || exit 1
  if [ "$enforce" = 1 ]; then
    high="$(cu_value batch_slice.MemoryHigh)" || exit 1
    max="$(cu_value batch_slice.MemoryMax)" || exit 1
    swap="$(cu_value batch_slice.MemorySwapMax 0)" || exit 1
  fi
  mkdir -p "$CU_DIR" || cu_die "cannot create $CU_DIR"
  cu_lock
  for u in $CU_UNITS; do
    f="$CU_DIR/$u"
    if { [ -e "$f" ] || [ -L "$f" ]; } && ! cu_ours "$f"; then
      cu_die "REFUSED: $f exists and arm did not write it: nothing written"
    fi
    [ -r "$CU_SRC/$u" ] || cu_die "cannot read the template $CU_SRC/$u: nothing written"
    out="$CU_MARK"$'\n'
    while IFS= read -r line || [ -n "$line" ]; do
      [ "$enforce" = 1 ] || case "$line" in *@Memory*) continue ;; esac
      line="${line//@HIMMEL_ROOT@/$CU_ROOT}"
      case "$u" in
        himmel.slice) line="${line//@CPUWeight@/$himmel_w}" ;;
        *) line="${line//@CPUWeight@/$batch_w}" ;;
      esac
      line="${line//@MemoryHigh@/$high}"
      line="${line//@MemoryMax@/$max}"
      line="${line//@MemorySwapMax@/$swap}"
      out+="$line"$'\n'
    done < "$CU_SRC/$u"
    rendered+=("$out")
  done

  mkdir -p "$CU_DIR" "$CU_STATE" || cu_die "cannot create $CU_DIR or $CU_STATE"
  if [ "$enforce" = 0 ]; then
    touch "$CU_OBSERVE" || cu_die "cannot write $CU_OBSERVE"
  fi
  for u in $CU_UNITS; do
    printf '%s' "${rendered[$i]}" | atomic_write "$CU_DIR/$u" || cu_die "cannot write $CU_DIR/$u"
    i=$((i + 1))
  done
  cu_reload
  out="$(systemctl --user show -p FragmentPath --value himmel-batch.slice)" || cu_die "systemctl --user show himmel-batch.slice failed: run disarm"
  [ "$out" -ef "$CU_DIR/himmel-batch.slice" ] \
    || cu_die "the user manager does not load himmel-batch.slice from $CU_DIR (XDG_CONFIG_HOME differs from the manager's?): run disarm"
  if [ "$enforce" = 1 ]; then
    rm -f "$CU_OBSERVE" || cu_die "cannot remove $CU_OBSERVE"
    echo "cgroup-units: armed (enforce), units in $CU_DIR"
  else
    echo "cgroup-units: armed (observe), units in $CU_DIR"
  fi
}

cu_disarm() {
  local u f rc=0
  [ -d "$CU_DIR" ] || [ -e "$CU_OBSERVE" ] || { cu_reload; echo "cgroup-units: disarmed"; return 0; }
  mkdir -p "$CU_DIR" || cu_die "cannot create $CU_DIR"
  cu_lock
  for u in $CU_UNITS; do
    f="$CU_DIR/$u"
    [ -e "$f" ] || [ -L "$f" ] || continue
    if cu_ours "$f"; then
      rm -f "$f" || cu_die "cannot remove $f"
    else
      cu_say "kept $f: arm did not write it"
      rc=1
    fi
  done
  if [ "$rc" -eq 0 ]; then rm -f "$CU_OBSERVE" || cu_die "cannot remove $CU_OBSERVE"; fi
  cu_reload
  [ "$rc" -ne 0 ] || echo "cgroup-units: disarmed"
  return "$rc"
}

cu_nice_recipe() {
  cat <<'RECIPE'
# Operator recipe: workers run at nice 10 so they never outrank KWin, Plasma or Chrome.
# systemd ignores Nice= in a slice or scope unit, so the nice goes through ananicy-cpp. Nothing here is applied for you.
# 1. Write /etc/ananicy.d/99-himmel-workers.rules with this content (kwin_wayland and plasmashell get no rule and are never downgraded):
{ "name": "claude", "type": "Himmel-worker", "nice": 10 }
{ "name": "codex", "type": "Himmel-worker", "nice": 10 }
{ "name": "agy", "type": "Himmel-worker", "nice": 10 }
{ "name": "copilot", "type": "Himmel-worker", "nice": 10 }
# Neutralize the CachyOS default {bash,zsh,fish}.rules (Doc-View, negative nice) with name-only rules, no nice and no type:
# a worker subshell then inherits its parent's nice 10. Never force nice 0 on a shell.
{ "name": "bash" }
{ "name": "zsh" }
{ "name": "fish" }
# 2. Then run: sudo systemctl restart ananicy-cpp.service
# Caveat: ananicy matches by process name, so an interactive claude or codex session outside a worker scope is reniced too; drop a rule you do not want.
# 3. Check the rule took: ps -o ni=,comm= -C claude   (expect 10)
# 4. Check the host: node scripts/himmelctl/bin.js cgroup precheck --host
RECIPE
}

main() {
  local verb="${1:-}" enforce=0
  case "$verb" in
    nice-recipe) [ "$#" -eq 1 ] || cu_usage; cu_nice_recipe; return 0 ;;
    arm)
      if [ "$#" -eq 2 ] && [ "$2" = --enforce ]; then enforce=1; elif [ "$#" -ne 1 ]; then cu_usage; fi
      ;;
    disarm) [ "$#" -eq 1 ] || cu_usage ;;
    *) cu_usage ;;
  esac
  [ "$(uname -s)" = Linux ] || cu_die "not a Linux host: nothing to do"
  command -v systemctl >/dev/null 2>&1 || cu_die "systemctl is required"
  [ -n "${HOME:-}" ] || cu_die "HOME is not set"
  CU_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  CU_STATE="$HOME/.himmel/state"
  CU_OBSERVE="$CU_STATE/cgroup-run.observe"
  if [ "$verb" = arm ]; then cu_arm "$enforce"; else cu_disarm; fi
}

main "$@"
