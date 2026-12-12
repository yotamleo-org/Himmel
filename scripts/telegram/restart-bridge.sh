#!/usr/bin/env bash
# restart-bridge.sh. Launcher for the Telegram bun bridge.
# Safely (re)starts the Telegram bun bridge on Linux/macOS.
#
# PARITY HONESTY (spec-mandated, do not silently overclaim, and equally: do
# not keep disclaiming what we now have). This script ships happy-path
# start/run/stop/status, the stale-lock recovery flock gives for free (see
# below), AND a pidfile ledger consulted as an identity
# source WITH a staleness refusal: a recorded pid whose process started after
# the ledger was written is refused, the same class of guard as the PS1's
# Test-LedgerPidValid. That much is no longer a parity gap.
#
# Still NOT implemented, and tracked as a known gap (not silently
# dropped): the `-FromLedger` VERB itself (a ledger-driven dry-run/kill mode),
# orphan `bun server.ts` detection, and the offset/heartbeat progress-proof
# verify after launch, so this script still does not prove no-409/real
# progress once the supervisor is up.
#
# Usage:
#   restart-bridge.sh [start|stop|status|run] [--repo <path>]
#   restart-bridge.sh --print-lock-path      # print the lock path, do nothing else
#
# `run` is `start` without the detach: it takes the same lock and does the same
# instance-scoped stale sweep, then EXECs the supervisor in the foreground so a
# process supervisor (systemd Type=simple) tracks the supervisor itself as the
# unit's MAINPID and can restart it when it dies. `start` remains the detached
# launcher an interactive operator wants.
#
# LOCK PATH FORMULA (pinned, a sibling TypeScript consumer, onboard.ts task
# 10, cross-checks its own derivation against this exact formula):
#   ${BRIDGE_LOCK_DIR:-<bridgeRoot>}/bridge-<first 16 hex chars of sha256(token)>.lock
#   where <bridgeRoot> = ${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}
# The token is read from $TELEGRAM_BOT_TOKEN if set (test seam), else parsed
# from $HOME/.claude/channels/telegram/.env. The lock is TOKEN-scoped, never
# the raw token: only its hash appears on disk/in the path.
#
# STALE-LOCK RECOVERY: flock(2) ties a lock to the fd/process holding it. If
# that process is killed (even SIGKILL), the kernel closes its fds and the
# advisory lock is released immediately; the next start/stop's `flock 200`
# acquires it right away. Nothing here proactively unlinks the lock FILE
# (only the lock, not the file, matters), the leftover file is harmless
# (empty, no content, re-opened/re-locked next time) and unlinking it would
# open a create/flock race with a concurrent acquirer.
#
# flock ABSENCE (macOS ships none by default; also absent on this repo's
# Windows Git Bash dev host): degrades LOUDLY (one WARNING to stderr naming
# the limitation), never silently. Stale-proc kill and start/stop/status
# still work. Only the concurrent-start serialization is lost.
#
# Stale-PROC kill (INSTANCE-SCOPED): `start`/`run` sweep, and
# `stop` kills, ONLY processes belonging to THIS instance. Entrypoint-name
# matching (`supervisor.ts` / `poller.ts`) narrows the CANDIDATE set; it is not
# by itself an ownership test. Every himmel checkout on a machine runs the
# same two entrypoint names, so name-matching alone made a sandboxed test
# fixture's first `start` SIGKILL the operator's live production bridge (proven
# 2026-09-05: test-restart-bridge.sh killed supervisor/poller and still
# reported "17 passed, 0 failed"). A candidate is killed only when it is
# also OURS, by either of two independent identity sources:
#   1. the pidfile ledger <bridgeRoot>/supervisor.pid, which supervisor.ts
#      writes as {"supervisor":<pid>,"poller":<pid|null>}, honoured only when
#      the entry is not STALE (see ledger_entry_fresh);
#   2. its working directory == this instance's $BRIDGE_DIR (start/run launch
#      the supervisor with `cd "$BRIDGE_DIR"`, and the poller child inherits
#      that cwd), which is what preserves stale-ORPHAN recovery, since an
#      orphan predates the current pidfile but still carries the cwd.
# A candidate whose cwd cannot be read and which is not in the pidfile is NOT
# killed: it degrades LOUDLY (a named stderr WARNING), never silently, and
# never fails open.
#
# WHAT THIS COSTS. Read it off the rule, not off an intuition about
# "instances". A process is OURS iff its cwd is our $BRIDGE_DIR
# (= <repo>/scripts/telegram), OR it is recorded in our pidfile ledger (under
# bridgeRoot = ${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}) and that entry is
# not STALE. The process did not start after the pidfile was written. Three
# consequences, all of them intended:
#
#   * Same CHECKOUT (any roots) => one instance to each other, via the cwd.
#     They sweep each other; one-poller-per-token preserved.
#   * Same ROOT (any checkouts) => one instance to each other, via a live,
#     non-stale ledger entry. This is the ordinary local case: a git worktree
#     and the primary checkout under one $HOME have DIFFERENT bridge dirs but
#     ONE supervisor.pid. They sweep each other; one-poller-per-token
#     preserved.
#   * Only when the roots AND the checkouts BOTH differ are the two isolated.
#     They can then run concurrently, and on the SAME TELEGRAM_BOT_TOKEN both
#     will poll getUpdates and Telegram will return 409 Conflict to one of
#     them. That is a real, narrow behaviour change, and it is deliberate: the
#     only thing that previously "prevented" it was the indiscriminate
#     machine-wide kill this ticket removes, silently killing a process we
#     cannot attribute, to paper over an operator misconfiguration. Instead the
#     mutating verbs print ONE non-destructive WARNING naming how many foreign
#     bridge processes were left alone (see list_bridge_pids). The shared token
#     itself cannot be detected: there is no portable way to read another
#     process's environment.
#
# The STALENESS check is what makes both halves safe at once, and it is not
# novel here: the original Windows launcher already refused any
# ledger pid whose process was created after the ledger was written. Without
# it, honouring the ledger across checkouts would license SIGKILLing another
# checkout's supervisor that merely inherited a recycled pid; without honouring
# the ledger at all, a worktree and the primary checkout stop seeing each other
# and both poll one token. Staleness, not cwd, separates those two cases.
#
# LAUNCH HANDOFF. Why a marker file exists. The lock is
# released before the process we just launched is VISIBLE to process discovery,
# and closing that gap by holding the lock is not available: `run` execs into
# the supervisor (fd 200 must be closed first or a later blocking `stop`
# deadlocks, see run_verb), and `start`'s own lock dies with the script
# process milliseconds after `nohup … &`. During that interval the future
# supervisor is not yet a `bun supervisor.ts`, so list_bridge_pids, whose
# candidate set is `ps`-derived, cannot see it, and a concurrent `start` finds
# nothing to sweep and launches a DUPLICATE. Two pollers on one token means
# Telegram returns 409 Conflict to one of them.
#
# So both verbs write <bridgeRoot>/supervisor.launching = "<pid> <epoch>" while
# still under the lock, naming the pid that is ABOUT to become the supervisor
# (`$$` for `run`, which execs and keeps its pid; the backgrounded child's pid
# for `start`, which likewise keeps its pid through nohup's exec). A launcher
# that takes the lock and finds an ACTIVE marker neither sweeps nor launches:
# it reports the in-flight launch and exits rc=4.
#
# ACTIVE means all three, and each one is a way the marker refuses to wedge a
# later start (a marker that outlives its launch must never be able to lock the
# bridge out permanently):
#   * the pid is still alive (`ps -p`). A crashed launcher's marker is dead on
#     arrival;
#   * its age can be COMPUTED and is younger than LAUNCH_MARKER_MAX_AGE_SEC,
#     the backstop for a launcher that hangs before exec'ing, or a recycled
#     pid. An age that CANNOT be computed (a non-numeric epoch, an
#     unreadable clock, or a NEGATIVE age from a clock stepped backwards)
#     retires the marker rather than extending it: it reads INACTIVE, exactly
#     as if it had aged out, not active-forever (an
#     earlier version of this bound SKIPPED the test instead when it could
#     not be computed, which left the marker active for as long as its pid
#     stayed alive and undiscovered; that is precisely the hang-before-exec
#     case this bound exists to catch, since pid-liveness and the discovery
#     check both hold for a hung launcher too). The direction (INACTIVE, not
#     ACTIVE, when unboundable) is the same asymmetry this file has already
#     decided twice elsewhere (list_bridge_pids' mtime-before-contents read
#     order, the foreign-candidate refusal): a duplicate poller costs a
#     recoverable, visible `409`; a marker that can never age out could wedge
#     the bridge PERMANENTLY, which is worse and is not recoverable by
#     retrying. Degrades LOUDLY when it fires (one named WARNING), matching
#     write_launch_marker's own degrade below;
#   * the pid is NOT already in the discovery set. The moment the supervisor
#     is visible the marker has done its job and stops blocking, which is what
#     keeps `start` twice in a row still meaning "sweep and relaunch".
# An inactive marker is IGNORED and REMOVED by the next mutating verb. If the
# marker cannot be WRITTEN at all (an unwritable bridge root, a full disk),
# write_launch_marker degrades LOUDLY (one named WARNING) rather than
# silently: the launch still proceeds (this file never aborts a launch for a
# lost guard), but handoff protection is disabled for that one launch, so a
# concurrent start during the window could create a duplicate bridge.
#
# ORDERING, not just pid-liveness, is what keeps a REFUSED or FAILED launch
# from leaving an active marker sitting around for up to
# LAUNCH_MARKER_MAX_AGE_SEC. Both verbs write the marker AFTER every early
# `exit` they can still take (bun resolution, sweep_stale), so a launch that
# fails before that point never writes a marker at all, but the two verbs
# place the write differently, for a reason each one's own comment states:
#   * `start_verb` writes it immediately after the `nohup … &` line that
#     backgrounds the child, i.e. immediately AFTER the detach, with nothing
#     failable in between, since the detach already happened by the time the
#     write runs;
#   * `run_verb` writes it immediately BEFORE the lock fd is closed, i.e.
#     BEFORE, not adjacent to, its own `exec`, because that is the one point
#     still under the lock (fd 200 still open), which is what makes the
#     marker visible to a launcher that is *already blocked waiting* on that
#     same lock the instant it acquires it. Writing it later, after the fd
#     close, would release the lock BEFORE the marker exists, reopening
#     exactly the race this ticket closes, and widening it past the closed
#     `flock`'s own release, since a `run` that failed anywhere between the
#     fd close and the final `exec` would leave no marker at all for a
#     concurrent launcher already inside the (now unlocked) critical section.
# Pid-liveness (the ACTIVE rule's first bullet) alone does NOT substitute for
# either placement: a marker written before some in-between step that then
# fails would name a pid that stays alive but was never going to become a
# supervisor. Liveness alone would hold that marker ACTIVE, and therefore
# block launches, for the full age window. The ordering rule is what prevents
# such a marker from being written too early or too late; once a marker DOES
# exist, pid-liveness is what retires it promptly if its process dies outright
# (e.g. this shell dying between the marker write and the final `exec`, or a
# launch that failed AFTER exec, such as a bad `bun supervisor.ts`
# invocation), the two are complementary, not substitutes for each other.
# refuse_if_launch_in_progress itself never writes a marker on its own
# refusal path (only start_verb/run_verb do, around their own launch), so a
# launcher refused with rc=4 cannot disturb the very marker that caused the
# refusal.
#
# The marker is consulted by the VERBS, deliberately not folded into
# list_bridge_pids' output: that output feeds kill_bridge_pids, so a marker pid
# there would be a licence to SIGKILL a process we have not yet confirmed is a
# bridge at all. Refusing to launch is fail-safe; killing is not.
#
# Marker scope is the bridge ROOT, exactly like supervisor.pid, so two
# instances sharing a root serialise their handoffs, and two that share neither
# root nor checkout do not, which is the same isolation (and the same accepted
# 409) the ledger already documents above.
#
# Exit codes: 0 = ok · 1 = env/usage error · 2 = unknown argument ·
# 3 = refused under HIMMEL_TEST_FIXTURE=1, for EITHER of two reasons: no
#     BRIDGE_ROOT is set, or --repo points at a REAL checkout (any directory
#     inside a git work tree, the launcher's own included), see the guard
#     below. ·
# 4 = refused because another launcher's handoff is still in flight (see
#     LAUNCH HANDOFF above); nothing was swept and nothing was launched.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: restart-bridge.sh [start|stop|status|run] [--repo <path>]
       restart-bridge.sh --print-lock-path

  start   kill this instance's stale bridge procs, then launch ONE detached supervisor
  run     same, but exec the supervisor in the FOREGROUND (systemd Type=simple)
  stop    kill this instance's bridge procs
  status  report this instance's bridge procs; touches nothing

Exit codes: 0 ok · 1 env/usage error · 2 unknown argument · 3 refused under
HIMMEL_TEST_FIXTURE=1 (no BRIDGE_ROOT set, or --repo pointing at a real
checkout — any directory inside a git work tree) · 4 refused: another
launcher's handoff is in flight.
EOF
}

VERB="start"
REPO_OVERRIDE=""
PRINT_LOCK_PATH=0
while [ $# -gt 0 ]; do
  case "$1" in
    start|stop|status|run) VERB="$1"; shift ;;
    --repo) REPO_OVERRIDE="${2:-}"; shift 2 ;;
    --repo=*) REPO_OVERRIDE="${1#--repo=}"; shift ;;
    --print-lock-path) PRINT_LOCK_PATH=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[restart-bridge] unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

for _himmel_tool_dir in "$HOME/.local/bin" "$HOME/.bun/bin"; do
  [ -d "$_himmel_tool_dir" ] || continue
  case ":$PATH:" in
    *":$_himmel_tool_dir:"*) ;;
    *) PATH="$PATH:$_himmel_tool_dir" ;;
  esac
done
unset _himmel_tool_dir
export PATH

bridge_root() { printf '%s' "${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}"; }
lock_dir()    { printf '%s' "${BRIDGE_LOCK_DIR:-$(bridge_root)}"; }

resolve_token() {
  if [ -n "${TELEGRAM_BOT_TOKEN:-}" ]; then
    printf '%s' "$TELEGRAM_BOT_TOKEN"
    return 0
  fi
  local env_file="$HOME/.claude/channels/telegram/.env" line val
  [ -f "$env_file" ] || return 1
  line=$(grep -E '^TELEGRAM_BOT_TOKEN=' "$env_file" | tail -n1) || true
  [ -n "$line" ] || return 1
  val="${line#TELEGRAM_BOT_TOKEN=}"
  val="${val%\"}"; val="${val#\"}"
  val="${val%\'}"; val="${val#\'}"
  [ -n "$val" ] || return 1
  printf '%s' "$val"
  return 0
}

hash_token() {
  local token="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$token" | sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    printf '%s' "$token" | shasum -a 256 | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    printf '%s' "$token" | openssl dgst -sha256 -r | awk '{print $1}'
  else
    echo "[restart-bridge] FATAL: no sha256 utility found (sha256sum/shasum/openssl) — cannot derive the token-scoped lock path" >&2
    return 1
  fi
}

lock_path_for_token() {
  local token="$1" hash
  hash=$(hash_token "$token") || return 1
  printf '%s/bridge-%s.lock' "$(lock_dir)" "${hash:0:16}"
}

if [ "$PRINT_LOCK_PATH" -eq 1 ]; then
  token=$(resolve_token) || {
    echo "[restart-bridge] --print-lock-path: no TELEGRAM_BOT_TOKEN available (set TELEGRAM_BOT_TOKEN or populate \$HOME/.claude/channels/telegram/.env)" >&2
    exit 1
  }
  lock_path_for_token "$token"
  exit 0
fi

resolve_repo() {
  if [ -n "$REPO_OVERRIDE" ]; then printf '%s' "$REPO_OVERRIDE"; return 0; fi
  if [ -n "${HIMMEL_REPO:-}" ]; then printf '%s' "$HIMMEL_REPO"; return 0; fi
  local script_dir
  script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  (cd "$script_dir/../.." && pwd)
}

REPO=$(resolve_repo)
flock_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/flock.sh"
[ -r "$flock_lib" ] || flock_lib="$REPO/scripts/lib/flock.sh"
# shellcheck source=../lib/flock.sh
. "$flock_lib" || exit 2
BRIDGE_DIR="$REPO/scripts/telegram"
LOG="$HOME/.claude/channels/telegram/supervisor.log"

if [ ! -f "$BRIDGE_DIR/supervisor.ts" ]; then
  echo "[restart-bridge] supervisor.ts not found under $BRIDGE_DIR — pass --repo <himmel root>." >&2
  exit 1
fi

BRIDGE_DIR_REAL=$(cd "$BRIDGE_DIR" 2>/dev/null && pwd -P) || BRIDGE_DIR_REAL=""
[ -n "$BRIDGE_DIR_REAL" ] || BRIDGE_DIR_REAL="$BRIDGE_DIR"

path_inside_work_tree() {
  local d="$1" parent
  [ -n "$d" ] || return 1
  while [ -n "$d" ]; do
    if [ -e "$d/.git" ]; then return 0; fi
    parent=$(dirname "$d")
    if [ "$parent" = "$d" ]; then break; fi
    d="$parent"
  done
  return 1
}

SELF_BRIDGE_DIR_REAL=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || SELF_BRIDGE_DIR_REAL=""

if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ]; then
  case "$VERB" in
    start|stop|run)
      if [ -z "${BRIDGE_ROOT:-}" ]; then
        echo "[restart-bridge] REFUSING '$VERB': HIMMEL_TEST_FIXTURE=1 but BRIDGE_ROOT is unset, so this run would use the DEFAULT bridge root $HOME/.claude/handover/bridge — a real operator bridge, not a sandbox. A test fixture must export BRIDGE_ROOT (and HOME) to a scratch directory before invoking start/stop/run." >&2
        exit 3
      fi
      if [ -n "$SELF_BRIDGE_DIR_REAL" ] && [ "$BRIDGE_DIR_REAL" = "$SELF_BRIDGE_DIR_REAL" ]; then
        echo "[restart-bridge] REFUSING '$VERB': HIMMEL_TEST_FIXTURE=1 and the target bridge dir ($BRIDGE_DIR_REAL) is the checkout this script itself lives in ($SELF_BRIDGE_DIR_REAL) — a fixture pointing --repo at its own checkout would kill that checkout's REAL bridge processes, sandboxed BRIDGE_ROOT or not. Point --repo at a scratch repo root containing scripts/telegram/supervisor.ts instead." >&2
        exit 3
      fi
      if path_inside_work_tree "$BRIDGE_DIR_REAL"; then
        echo "[restart-bridge] REFUSING '$VERB': HIMMEL_TEST_FIXTURE=1 and the target bridge dir ($BRIDGE_DIR_REAL) is inside a git work tree, i.e. a real checkout — whose live bridge processes this run would match by working directory and kill. A fixture must point --repo at a scratch repo root (not a git repo) containing scripts/telegram/supervisor.ts." >&2
        exit 3
      fi
      ;;
  esac
fi

capture_ps_ef() {
  local out
  if out=$(ps -ww -ef 2>/dev/null); then
    printf '%s\n' "$out"
    return 0
  fi
  ps -ef 2>/dev/null
}

proc_cwd() {
  local pid="$1" cwd=""
  if [ -r "/proc/$pid/cwd" ]; then
    cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null) || cwd=""
    if [ -n "$cwd" ]; then printf '%s' "$cwd"; return 0; fi
  fi
  if command -v lsof >/dev/null 2>&1; then
    cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | tail -n1) || cwd=""
    if [ -n "$cwd" ]; then printf '%s' "$cwd"; return 0; fi
  fi
  return 1
}

INSTANCE_WARN_DONE=0

WARN_FOREIGN=0

proc_in_this_instance() {
  local pid="$1" cwd
  if ! cwd=$(proc_cwd "$pid"); then
    if [ "$INSTANCE_WARN_DONE" -eq 0 ]; then
      INSTANCE_WARN_DONE=1
      echo "[restart-bridge] WARNING: cannot read the working directory of bridge-shaped pid $pid (no readable /proc/<pid>/cwd and no 'lsof' on this host) — falling back to this instance's pidfile to decide whether it is ours. If it is not recorded there it is left ALONE rather than killed; stop a genuinely stale bridge process by hand." >&2
    fi
    return 2
  fi
  [ "$cwd" = "$BRIDGE_DIR_REAL" ]
}

pidfile_pids() {
  local pf content sup pol
  pf="$(bridge_root)/supervisor.pid"
  [ -f "$pf" ] || return 0
  content=$(cat "$pf" 2>/dev/null) || return 0
  sup=$(printf '%s\n' "$content" | sed -n 's/.*"supervisor"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p') || sup=""
  pol=$(printf '%s\n' "$content" | sed -n 's/.*"poller"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p') || pol=""
  if [ -n "$sup" ]; then printf '%s\n' "$sup"; fi
  if [ -n "$pol" ]; then printf '%s\n' "$pol"; fi
  return 0
}

LEDGER_FRESH_TOLERANCE_SEC=3

pidfile_mtime() {
  local f m=""
  f="$(bridge_root)/supervisor.pid"
  m=$(stat -c %Y "$f" 2>/dev/null) || m=""
  if [ -z "$m" ]; then m=$(stat -f %m "$f" 2>/dev/null) || m=""; fi
  case "$m" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$m"
}

proc_start_epoch() {
  local pid="$1" et="" now="" lstart="" s=""
  et=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d '[:space:]') || et=""
  case "$et" in
    ''|*[!0-9]*) ;;
    *)
      now=$(date +%s 2>/dev/null) || now=""
      case "$now" in
        ''|*[!0-9]*) ;;
        *) printf '%s' "$((now - et))"; return 0 ;;
      esac
      ;;
  esac
  lstart=$(ps -o lstart= -p "$pid" 2>/dev/null) || lstart=""
  if [ -n "$lstart" ]; then
    s=$(date -j -f '%a %b %e %H:%M:%S %Y' "$lstart" +%s 2>/dev/null) || s=""
    case "$s" in
      ''|*[!0-9]*) ;;
      *) printf '%s' "$s"; return 0 ;;
    esac
  fi
  return 1
}

pid_in_ledger() {
  local pid="$1" recorded="$2" rec
  [ -n "$recorded" ] || return 1
  while IFS= read -r rec; do
    if [ "$rec" = "$pid" ]; then return 0; fi
  done <<EOF_REC
$recorded
EOF_REC
  return 1
}

ledger_entry_fresh() {
  local pid="$1" mtime="$2" started fresh_cutoff
  [ -n "$mtime" ] || return 2
  started=$(proc_start_epoch "$pid") || return 2
  fresh_cutoff=$((mtime + LEDGER_FRESH_TOLERANCE_SEC))
  [ "$started" -le "$fresh_cutoff" ]
}

pid_belongs_to_instance() {
  local pid="$1" recorded="$2" ledger_mtime="$3" rc=0 frc=0
  proc_in_this_instance "$pid" || rc=$?
  if [ "$rc" -eq 0 ]; then return 0; fi
  if pid_in_ledger "$pid" "$recorded"; then
    ledger_entry_fresh "$pid" "$ledger_mtime" || frc=$?
    if [ "$frc" -eq 0 ]; then return 0; fi
    if [ "$frc" -eq 2 ] && [ "$rc" -eq 2 ]; then return 0; fi
  fi
  if [ "$rc" -eq 1 ]; then return 1; fi
  return 2
}

list_bridge_pids() {
  local ef line pid role recorded ledger_mtime brc foreign=0
  ef=$(capture_ps_ef) || { return 0; }
  ledger_mtime=$(pidfile_mtime) || ledger_mtime=""
  recorded=$(pidfile_pids) || recorded=""
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      *bun*) ;;
      *) continue ;;
    esac
    pid=$(printf '%s\n' "$line" | awk '{print $2}')
    case "$pid" in
      ''|*[!0-9]*) continue ;;
    esac
    role=""
    if grep -qE '(^|[/\[:space:]])supervisor\.ts([[:space:]]|$)' <<< "$line"; then
      role="supervisor"
    elif grep -qE '(^|[/\[:space:]])poller\.ts([[:space:]]|$)' <<< "$line"; then
      role="poller"
    fi
    if [ -n "$role" ]; then
      brc=0
      pid_belongs_to_instance "$pid" "$recorded" "$ledger_mtime" || brc=$?
      if [ "$brc" -eq 0 ]; then
        printf '%s %s\n' "$pid" "$role"
      elif [ "$brc" -eq 1 ]; then
        foreign=$((foreign + 1))
      fi
    fi
  done <<EOF_PS
$ef
EOF_PS
  if [ "$foreign" -gt 0 ] && [ "${WARN_FOREIGN:-0}" = "1" ]; then
    echo "[restart-bridge] WARNING: left $foreign bridge-shaped process(es) alone — they run from a different bridge dir than this instance ($BRIDGE_DIR_REAL), so they are not ours to kill. If they are another checkout using the SAME bot token, both will poll it and Telegram will return 409 Conflict to one of them: run exactly one bridge per token." >&2
  fi
  return 0
}

kill_bridge_pids() {
  local recs pid role killed=0
  recs=$(list_bridge_pids) || true
  if [ -n "$recs" ]; then
    while IFS=' ' read -r pid role; do
      [ -n "$pid" ] || continue
      if kill -9 "$pid" 2>/dev/null; then
        echo "[restart-bridge] killed stale $role pid $pid" >&2
        killed=$((killed + 1))
      fi
    done <<EOF_K
$recs
EOF_K
  fi
  printf '%s' "$killed"
  return 0
}

LAUNCH_MARKER_MAX_AGE_SEC=30

launch_marker_path() {
  printf '%s/supervisor.launching' "$(bridge_root)"
}

write_launch_marker() {
  local pid="$1" epoch marker mkdir_ok=1 write_ok=1
  marker="$(launch_marker_path)"
  mkdir -p "$(bridge_root)" 2>/dev/null || mkdir_ok=0
  epoch=$(date +%s 2>/dev/null) || epoch="-"
  if [ "$mkdir_ok" -eq 1 ]; then
    printf '%s %s\n' "$pid" "$epoch" > "$marker" 2>/dev/null || write_ok=0
  else
    write_ok=0
  fi
  if [ "$mkdir_ok" -eq 0 ] || [ "$write_ok" -eq 0 ]; then
    echo "[restart-bridge] WARNING: could not write the launch marker ($marker) — proceeding with the launch anyway, but handoff protection is DISABLED for this one launch: a concurrent start during the handoff window would find no marker there and could launch a DUPLICATE bridge (two pollers on one token → Telegram 409)." >&2
  fi
  return 0
}

_launch_marker_age_unbound_warn() {
  local marker="$1" reason="$2"
  echo "[restart-bridge] WARNING: the launch marker ($marker) has an unboundable age ($reason) — treating it as INACTIVE rather than leaving it active indefinitely: handoff protection for the launch that wrote it is disabled, so a concurrent start could now launch a duplicate bridge during that (unmeasurable) window. See the header's LAUNCH HANDOFF section for why an unboundable age retires the marker rather than extending it." >&2
}

launch_marker_active() {
  local f content pid epoch now age recs rec role
  f="$(launch_marker_path)"
  [ -f "$f" ] || return 1
  content=$(cat "$f" 2>/dev/null) || return 1
  pid="${content%% *}"
  epoch="${content#* }"
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  ps -p "$pid" >/dev/null 2>&1 || return 1
  case "$epoch" in
    ''|*[!0-9]*)
      _launch_marker_age_unbound_warn "$f" "the marker's epoch field is unreadable"
      return 1
      ;;
  esac
  now=$(date +%s 2>/dev/null) || now=""
  case "$now" in
    ''|*[!0-9]*)
      _launch_marker_age_unbound_warn "$f" "the current clock could not be read"
      return 1
      ;;
  esac
  age=$((now - 10#$epoch))
  if [ "$age" -lt 0 ]; then
    _launch_marker_age_unbound_warn "$f" "the marker's epoch is ahead of the current clock, which would make the age negative"
    return 1
  fi
  if [ "$age" -gt "$LAUNCH_MARKER_MAX_AGE_SEC" ]; then return 1; fi
  recs=$(list_bridge_pids) || recs=""
  if [ -n "$recs" ]; then
    while IFS=' ' read -r rec role; do
      [ -n "$rec" ] || continue
      if [ "$rec" = "$pid" ]; then return 1; fi
    done <<EOF_LM
$recs
EOF_LM
  fi
  printf '%s %s\n' "$pid" "$age"
  return 0
}

prune_launch_marker() {
  local f
  f="$(launch_marker_path)"
  [ -f "$f" ] || return 0
  if ! launch_marker_active >/dev/null 2>&1; then
    rm -f "$f" 2>/dev/null || echo "[restart-bridge] WARNING: could not remove the stale launch marker ($f) — leaving it in place and proceeding with the launch anyway; it will be retried by the next mutating verb (start/run/stop)." >&2
  fi
  return 0
}

refuse_if_launch_in_progress() {
  local info pid age
  if info=$(launch_marker_active); then
    pid="${info%% *}"
    age="${info#* }"
    echo "[restart-bridge] REFUSING '$VERB': a bridge launch is already in progress (launcher pid $pid, started ${age}s ago) and is not yet visible to process discovery — sweeping or launching now would create a duplicate bridge (two pollers on one token → Telegram 409). Retry in a few seconds; if this persists past ~30s the marker ages out on its own." >&2
    exit 4
  fi
  prune_launch_marker
  return 0
}

ACQUIRED_LOCK=""
acquire_lock() {
  local token lock lockdir
  token=$(resolve_token) || {
    echo "[restart-bridge] FATAL: no TELEGRAM_BOT_TOKEN available (set TELEGRAM_BOT_TOKEN or populate \$HOME/.claude/channels/telegram/.env)" >&2
    exit 1
  }
  lock=$(lock_path_for_token "$token") || exit 1
  lockdir=$(dirname "$lock")
  mkdir -p "$lockdir"
  if command -v himmel_flock >/dev/null 2>&1; then
    exec 200>"$lock"
    # prim-ok: the lock is held on fd 200 for the rest of the process (start/stop span many commands); with_lock releases when its one command returns
    himmel_flock 200
  else
    echo "[restart-bridge] WARNING: 'flock' not found on this host — cannot serialize concurrent start/stop (documented Stage-1 limitation, see this script's header). Proceeding WITHOUT the lock." >&2
  fi
  ACQUIRED_LOCK="$lock"
}

sweep_stale() {
  local existing_count
  WARN_FOREIGN=1
  existing_count=$(list_bridge_pids | { grep -c . || true; })
  WARN_FOREIGN=0
  if [ "$existing_count" -gt 0 ]; then
    echo "[restart-bridge] found $existing_count bridge process(es) — stopping before relaunch" >&2
    kill_bridge_pids >/dev/null
    sleep 1
  fi
}

prepare_bridge_bun() {
  # shellcheck source=../lib/resolve-bun.sh
  . "$REPO/scripts/lib/resolve-bun.sh"
  warn_bun_versions
  prefer_bun_on_path
}

start_verb() {
  local lock bun_bin
  acquire_lock
  lock="$ACQUIRED_LOCK"

  refuse_if_launch_in_progress

  sweep_stale

  prepare_bridge_bun
  bun_bin=$(resolve_bun) || { echo "[restart-bridge] 'bun' not found on PATH" >&2; exit 1; }
  mkdir -p "$(dirname "$LOG")"
  (
    cd "$BRIDGE_DIR"
    nohup "$bun_bin" supervisor.ts >"$LOG" 2>&1 </dev/null 200>&- &
    child=$!
    write_launch_marker "$child"
    echo "[restart-bridge] launched supervisor (pid $child)"
  )
  echo "[restart-bridge] start complete; lock=$lock"
}

run_verb() {
  local bun_bin
  acquire_lock

  refuse_if_launch_in_progress

  sweep_stale

  prepare_bridge_bun
  bun_bin=$(resolve_bun) || { echo "[restart-bridge] 'bun' not found on PATH" >&2; exit 1; }
  cd "$BRIDGE_DIR"
  write_launch_marker "$$"
  if command -v himmel_flock >/dev/null 2>&1; then
    exec 200>&-
  fi
  echo "[restart-bridge] run: exec'ing supervisor in the foreground from $BRIDGE_DIR" >&2
  exec "$bun_bin" supervisor.ts
}

stop_verb() {
  local lock killed info pid age
  acquire_lock
  lock="$ACQUIRED_LOCK"
  if info=$(launch_marker_active); then
    pid="${info%% *}"
    age="${info#* }"
    echo "[restart-bridge] WARNING: a bridge launch is in progress (launcher pid $pid, started ${age}s ago) and is not yet visible to process discovery — this stop cannot reap it, so a bridge may come up right after this stop returns." >&2
  else
    prune_launch_marker
  fi
  WARN_FOREIGN=1
  killed=$(kill_bridge_pids)
  WARN_FOREIGN=0
  echo "[restart-bridge] stop: killed $killed bridge process(es); lock=$lock"
}

status_verb() {
  local recs count info pid age
  recs=$(list_bridge_pids) || true
  if info=$(launch_marker_active); then
    pid="${info%% *}"
    age="${info#* }"
    echo "[restart-bridge] status: a bridge launch is in progress (launcher pid $pid, ${age}s ago), not yet visible to process discovery"
  fi
  if [ -z "$recs" ]; then
    echo "[restart-bridge] status: no bridge process(es) found"
    return 0
  fi
  count=$(printf '%s\n' "$recs" | grep -c . || true)
  echo "[restart-bridge] status: $count bridge process(es):"
  printf '%s\n' "$recs" | while IFS=' ' read -r pid role; do
    [ -n "$pid" ] && echo "  $role pid $pid"
  done
  return 0
}

case "$VERB" in
  start) start_verb ;;
  run) run_verb ;;
  stop) stop_verb ;;
  status) status_verb ;;
esac
exit 0
