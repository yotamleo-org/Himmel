#!/usr/bin/env bash
# tmp-reap-cadence.sh arm|status|disarm [--dry-run]
# Exit: 0 done; 1 bad argument or a file that could not be made; 2 a missing tool (bash, jq, crontab), a path holding a %, or arm on a paused job;
# 3 crontab unreadable; 4 crontab install failed (the rejected tab is left in the himmel temp root).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HIMMEL_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/cadence-format.sh
. "$HIMMEL_ROOT/scripts/lib/cadence-format.sh"
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$HIMMEL_ROOT/scripts/lib/crontab-locked-rmw.sh" || exit 4
# shellcheck source=../lib/himmel-tmp.sh
. "$HIMMEL_ROOT/scripts/lib/himmel-tmp.sh"

TASK="HIMMEL-TmpReap"
CRONTAB_BIN="${TMP_REAP_CADENCE_CRONTAB:-crontab}"
DEFAULT_LOG="$(cadence_user_home)/.himmel/tmp-reap.log"
LOG="${TMP_REAP_CADENCE_LOG:-$DEFAULT_LOG}"
REAPER="$HIMMEL_ROOT/scripts/tmp-reap.sh"
allow_hint() { bash "$REAPER" --allowed || echo "It only lists, and deletes nothing, until a person runs: bash $REAPER --allow"; }
MINUTE=17

MAX_REAP=5000
LOCK="${TMP_REAP_CADENCE_LOCK:-$(himmel_tmp_home_root)/locks/tmp-reap-cadence.lock}"

SUBCMD="${1:-}"
[ $# -eq 0 ] || shift
DRY_RUN=0
if [ "$SUBCMD" = log ]; then
  if [ $# -lt 2 ] || [ -z "$1" ]; then
    echo "usage: tmp-reap-cadence.sh log <path> <command> [args]" >&2
    exit 1
  fi
elif [ "$SUBCMD" = lock ]; then
  [ "${1:-}" != -- ] || shift
  [ $# -gt 0 ] || { echo "usage: tmp-reap-cadence.sh lock -- <command> [args]" >&2; exit 1; }
else
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) DRY_RUN=1; shift ;;
      *) echo "ERR tmp-reap-cadence: unknown argument: $1" >&2; exit 1 ;;
    esac
  done
fi
case "$SUBCMD" in arm | status | disarm | lock | log) ;; *) echo "usage: tmp-reap-cadence.sh arm|status|disarm [--dry-run] | lock -- <command> [args]" >&2; exit 1 ;; esac

prune_history() {
  local history="$1"
  mkdir -p "$history" && LC_ALL=C find "$history" -maxdepth 1 -type f \
    -name 'run.[a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9][a-zA-Z0-9].gz' -mmin +10080 -delete ||
    echo "tmp-reap-cadence: cannot prune $history; running anyway" >&2
}

log_realpath() {
  set -P
  case "$1" in /*) canon_path_partial "$1" ;; *) canon_path_partial "./$1" ;; esac
}

rotate_log() {
  local configured path history archive=""
  # shellcheck source=../lib/canon-path.sh
  . "$HIMMEL_ROOT/scripts/lib/canon-path.sh" || return 1
  configured="$(log_realpath "$LOG")" || return 1
  path="$(log_realpath "$1")" || return 1
  history="$path.d"
  [ ! -L "$path" ] && [ ! -L "$history" ] || return 1
  case "$path" in "$configured") ;; *) return 1 ;; esac
  prune_history "$history"
  [ -f "$path" ] || return 0
  if ! { archive="$(mktemp "$history/run.XXXXXXXX")" && gzip -c <"$path" >"$archive" && touch -r "$path" "$archive" && mv "$archive" "$archive.gz"; }; then
    rm -f "$archive"
    return 1
  fi
}

cmd_log() {
  local path="$1"
  shift
  umask 077
  if [ -L "$path" ]; then
    "$@"
  elif rotate_log "$path"; then
    "$@" >"$path" 2>&1
  else
    "$@" >>"$path" 2>&1
  fi
}

cmd_lock() {
  local rc=0
  mkdir -p "$(dirname "$LOCK")" || exit 1
  if [ -z "${TMP_REAP_CADENCE_NO_FLOCK:-}" ] && command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK" || exit 1
    # prim-ok: a try-lock that skips the tick; with_lock would queue every hourly run behind a long one
    flock -n 9 || rc=$?
    [ "$rc" -ne 1 ] || { echo "tmp-reap-cadence: a previous run holds $LOCK; skipping this run"; exit 0; }
    [ "$rc" -eq 0 ] || { echo "ERR tmp-reap-cadence: cannot take $LOCK (lock call exit $rc)" >&2; exit 1; }
    "$@" 9>&-
    exit $?
  fi
  # prim-ok: a kernel try-lock through perl for hosts without flock (macOS), freed when the run dies; with_lock would queue every hourly run behind a long one
  command -v perl >/dev/null 2>&1 || { echo "ERR tmp-reap-cadence: neither flock nor perl is on PATH; refusing to run unlocked" >&2; exit 1; }
  exec perl -e '
    use Fcntl qw(:flock);
    $^F = 255;
    my $path = shift;
    open(my $fh, ">>", $path) or do { print STDERR "ERR tmp-reap-cadence: cannot open $path: $!\n"; exit 1 };
    flock($fh, LOCK_EX | LOCK_NB) or do {
      unless ($!{EWOULDBLOCK} || $!{EAGAIN}) { print STDERR "ERR tmp-reap-cadence: cannot take the lock: $!\n"; exit 1 }
      print "tmp-reap-cadence: a previous run holds the lock; skipping this run\n";
      exit 0
    };
    exec { $ARGV[0] } @ARGV or exit 126
  ' "$LOCK" "$@"
}

priority_prefix() {
  local os="${TMP_REAP_CADENCE_UNAME:-$(uname -s 2>/dev/null)}" nice_bin io_bin tp_bin
  nice_bin="$(command -v nice 2>/dev/null)" || return 0
  case "$os" in
    Darwin)
      if tp_bin="$(command -v taskpolicy 2>/dev/null)"; then printf '%q -b %q -n 19' "$tp_bin" "$nice_bin"; else printf '%q -n 19' "$nice_bin"; fi ;;
    *)
      if io_bin="$(command -v ionice 2>/dev/null)"; then printf '%q -c3 %q -n 19' "$io_bin" "$nice_bin"; else printf '%q -n 19' "$nice_bin"; fi ;;
  esac
}

scratch_file() {
  local root
  root="$(himmel_tmp_root)" || return 1
  (umask 077 && mkdir -p "$root") || return 1
  mktemp "$root/tmp-reap-cadence.$1.XXXXXX"
}

CRON_TAB=""
cron_read() {
  local err rc=0
  err="$(scratch_file err)" || { echo "ERR tmp-reap-cadence: cannot make a scratch file to read the crontab" >&2; exit 3; }
  CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>"$err")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ -z "$CRON_TAB" ] && crontab_is_empty "$rc" "$(cat "$err")"; then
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
  if ! crontab_write "$CRONTAB_BIN" <"$tab"; then # read-sink-ok: $tab is this script's own mktemp file, never argv or env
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
row_count() { printf '%s\n' "$CRON_TAB" | grep -cE "# ${TASK}\$" || true; }
row_live() { printf '%s\n' "$CRON_TAB" | grep -E "# ${TASK}\$" | grep -v '^[[:space:]]*#' | head -n 1 || true; }
paused() { [ -n "$(row_now)" ] && [ -z "$(row_live)" ]; }

dir_of() { local b; b="$(command -v "$1" 2>/dev/null)" || return 1; case "$b" in /*) dirname "$b" ;; *) return 1 ;; esac; }

cmd_arm() {
  local bash_bin jq_dir entry tab prefix cadence log_env="" sys_dirs=/usr/bin:/bin
  command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR tmp-reap-cadence: crontab is not on PATH at arm time" >&2; exit 2; }
  bash_bin="$(command -v bash 2>/dev/null)" || { echo "ERR tmp-reap-cadence: bash is not on PATH at arm time" >&2; exit 2; }
  jq_dir="$(dir_of jq)" || { echo "ERR tmp-reap-cadence: jq is not on PATH at arm time; the reaper needs it" >&2; exit 2; }
  prefix="$(priority_prefix)"
  case "$bash_bin$jq_dir$REAPER$LOG$prefix$HERE$LOCK" in *%*) echo "ERR tmp-reap-cadence: a path holds a % that cron would read as a newline" >&2; exit 2 ;; esac
  [ "${TMP_REAP_CADENCE_UNAME:-$(uname -s 2>/dev/null)}" != Darwin ] || sys_dirs=$sys_dirs:/usr/sbin:/sbin
  cadence="$(printf '%q %q' "$bash_bin" "$HERE/tmp-reap-cadence.sh")"
  if [ "$LOG" != "$DEFAULT_LOG" ]; then
    log_env="TMP_REAP_CADENCE_LOG=$(printf '%q' "$LOG") "
  fi
  entry="$MINUTE * * * * PATH=$(printf '%q' "$jq_dir"):$sys_dirs $log_env$cadence lock -- $cadence log $(printf '%q' "$LOG") ${prefix:+$prefix }$(printf '%q' "$bash_bin") $(printf '%q' "$REAPER") --apply --max-reap $MAX_REAP # $TASK"
  cron_read
  if paused; then
    echo "tmp-reap-cadence: $TASK is paused in the crontab, left alone; to switch it on again: disarm, then arm"
    return 2
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY tmp-reap-cadence: would install the cron row: $entry"
    echo "DRY tmp-reap-cadence: no changes made"
    return 0
  fi
  if [ "$(row_count)" -eq 1 ] && [ "$(row_now)" = "$entry" ]; then
    echo "tmp-reap-cadence: $TASK is already armed"
    allow_hint
    return 0
  fi
  mkdir -p "$(dirname "$LOG")" || exit 1
  tab="$(scratch_file cron)" || exit 1
  { strip_row && printf '%s\n' "$entry"; } >"$tab" || { rm -f "$tab"; echo "ERR tmp-reap-cadence: could not build the new crontab; nothing was installed" >&2; exit 1; }
  cron_install "$tab" || exit 4
  cadence_prov_record "$TASK"
  echo "tmp-reap-cadence: armed $TASK hourly at minute $MINUTE -> $REAPER --apply --max-reap $MAX_REAP (locked, idle priority)"
  allow_hint
  echo "Disarm anytime with: bash scripts/luna/tmp-reap-cadence.sh disarm"
}

cmd_status() {
  local entry last
  cron_read
  entry="$(row_live)"
  if paused; then
    echo "paused     $TASK (commented out in the crontab)"
  elif [ -n "$entry" ]; then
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
  tab="$(scratch_file cron)" || exit 1
  strip_row >"$tab" || { rm -f "$tab"; echo "ERR tmp-reap-cadence: could not build the new crontab; nothing was installed" >&2; exit 1; }
  cron_install "$tab" || exit 4
  echo "tmp-reap-cadence: $TASK disarmed (the log stays at $LOG)"
}

case "$SUBCMD" in
  arm) cmd_arm ;;
  status) cmd_status ;;
  disarm) cmd_disarm ;;
  lock) cmd_lock "$@" ;;
  log) cmd_log "$@" ;;
esac
