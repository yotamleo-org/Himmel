#!/usr/bin/env bash
# tmp-reap-cadence.sh -- arm, report and disarm the HIMMEL-TmpReap cron row: an hourly run of
# scripts/tmp-reap.sh --apply, which removes the disk temp root's leaked test and worker scratch once
# no live process holds it and it has sat unused for two hours.
#
#   tmp-reap-cadence.sh arm|status|disarm [--dry-run]
#
# The row calls the reaper directly, so there is no runner script. Its last output is written to one log
# file that each run overwrites. `arm` installs the row, or replaces it when this checkout's path or the
# tools it needs have moved, and does nothing when the row is already right. `arm --dry-run` prints the row
# and writes nothing.
#
# Exit: 0 done (armed, already armed, status, disarmed, dry run); 1 a bad argument or a file that could not be
# made; 2 a missing tool (bash, jq or crontab) or a path holding a % at arm time; 3 a crontab that could not be
# read; 4 the crontab install failed, the rejected tab is left in TMPDIR.
#
# Seams (tests): TMP_REAP_CADENCE_CRONTAB (command invoked instead of `crontab`), TMP_REAP_CADENCE_LOG.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HIMMEL_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/cadence-format.sh
. "$HIMMEL_ROOT/scripts/lib/cadence-format.sh"

TASK="HIMMEL-TmpReap"
CRONTAB_BIN="${TMP_REAP_CADENCE_CRONTAB:-crontab}"
LOG="${TMP_REAP_CADENCE_LOG:-$(cadence_user_home)/.himmel/tmp-reap.log}"
REAPER="$HIMMEL_ROOT/scripts/tmp-reap.sh"
MINUTE=17

SUBCMD="${1:-}"
[ $# -eq 0 ] || shift
DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "ERR tmp-reap-cadence: unknown argument: $1" >&2; exit 1 ;;
  esac
done
case "$SUBCMD" in arm | status | disarm) ;; *) echo "usage: tmp-reap-cadence.sh arm|status|disarm [--dry-run]" >&2; exit 1 ;; esac

CRON_TAB=""
cron_read() {
  local err rc=0
  err="$(mktemp "${TMPDIR:-/tmp}/tmp-reap-cadence.err.XXXXXX")" || { echo "ERR tmp-reap-cadence: cannot make a scratch file to read the crontab" >&2; exit 3; }
  CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>"$err")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 1 ] && grep -qi 'no crontab' "$err"; then
      CRON_TAB=""
    else
      echo "ERR tmp-reap-cadence: crontab -l failed (rc=$rc); refusing to treat it as an empty crontab" >&2
      rm -f "$err"
      exit 3
    fi
  fi
  rm -f "$err"
}

cron_install() {
  local tab="$1"
  if ! "$CRONTAB_BIN" - <"$tab"; then # read-sink-ok: $tab is this script's own mktemp file, never argv or env
    echo "ERR tmp-reap-cadence: crontab install failed; the rejected tab is left at $tab" >&2
    return 4
  fi
  rm -f "$tab"
}

strip_row() {
  local rc=0
  printf '%s\n' "$CRON_TAB" | grep -vE "# ${TASK}\$" || rc=$?
  [ "$rc" -le 1 ]
}

row_now() { printf '%s\n' "$CRON_TAB" | grep -E "# ${TASK}\$" | head -n 1 || true; }

dir_of() { local b; b="$(command -v "$1" 2>/dev/null)" || return 1; case "$b" in /*) dirname "$b" ;; *) return 1 ;; esac; }

cmd_arm() {
  local bash_bin jq_dir entry tab
  command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR tmp-reap-cadence: crontab is not on PATH at arm time" >&2; exit 2; }
  bash_bin="$(command -v bash 2>/dev/null)" || { echo "ERR tmp-reap-cadence: bash is not on PATH at arm time" >&2; exit 2; }
  jq_dir="$(dir_of jq)" || { echo "ERR tmp-reap-cadence: jq is not on PATH at arm time; the reaper needs it" >&2; exit 2; }
  case "$bash_bin$jq_dir$REAPER$LOG" in *%*) echo "ERR tmp-reap-cadence: a path holds a % that cron would read as a newline" >&2; exit 2 ;; esac
  entry="$MINUTE * * * * PATH=$(printf '%q' "$jq_dir"):/usr/bin:/bin $(printf '%q' "$bash_bin") $(printf '%q' "$REAPER") --apply >$(printf '%q' "$LOG") 2>&1 # $TASK"
  cron_read
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY tmp-reap-cadence: would install the cron row: $entry"
    echo "DRY tmp-reap-cadence: no changes made"
    return 0
  fi
  if [ "$(row_now)" = "$entry" ]; then
    echo "tmp-reap-cadence: $TASK is already armed"
    return 0
  fi
  mkdir -p "$(dirname "$LOG")" || exit 1
  tab="$(mktemp "${TMPDIR:-/tmp}/tmp-reap-cadence.cron.XXXXXX")" || exit 1
  { strip_row && printf '%s\n' "$entry"; } >"$tab" || { rm -f "$tab"; echo "ERR tmp-reap-cadence: could not build the new crontab; nothing was installed" >&2; exit 1; }
  cron_install "$tab" || exit 4
  cadence_prov_record "$TASK"
  echo "tmp-reap-cadence: armed $TASK hourly at minute $MINUTE -> $REAPER --apply"
  echo "Disarm anytime with: bash scripts/luna/tmp-reap-cadence.sh disarm"
}

cmd_status() {
  local entry last
  cron_read
  entry="$(row_now)"
  if [ -n "$entry" ]; then
    echo "ARMED      $TASK (cron: $(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))"
  else
    echo "not armed  $TASK"
  fi
  if [ -f "$LOG" ]; then
    last="$(tail -n 1 "$LOG" 2>/dev/null || true)"
    echo "last run   ${last:-empty log}"
  fi
}

cmd_disarm() {
  local tab
  cron_read
  if [ -z "$(row_now)" ]; then
    echo "tmp-reap-cadence: $TASK is not armed; nothing to disarm"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY tmp-reap-cadence: would remove the cron row: $(row_now)"
    echo "DRY tmp-reap-cadence: no changes made"
    return 0
  fi
  tab="$(mktemp "${TMPDIR:-/tmp}/tmp-reap-cadence.cron.XXXXXX")" || exit 1
  strip_row >"$tab" || { rm -f "$tab"; echo "ERR tmp-reap-cadence: could not build the new crontab; nothing was installed" >&2; exit 1; }
  cron_install "$tab" || exit 4
  echo "tmp-reap-cadence: $TASK disarmed (the log stays at $LOG)"
}

case "$SUBCMD" in
  arm) cmd_arm ;;
  status) cmd_status ;;
  disarm) cmd_disarm ;;
esac
