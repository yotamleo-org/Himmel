#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+, GNU/BSD coreutils.
# Runs the shell suites with HOME at a sandbox holding a fake .env and fails when one touches it.
# Exit: 0 clean, 1 leak, runner failure or timeout, 2 usage or setup error.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
home-canary.sh: run the shell suites with HOME at a sandbox holding a fake .env, and fail when a
suite prints it or, where the file system keeps access times, reads it.
Usage: home-canary.sh [--runner <script>] [runner args...]    (default runner: run-shell-tests.sh)
Variables: HOME_CANARY_TIMEOUT (seconds, default 1500), HOME_CANARY_RUNNER_FAIL_OK=1 (a suite failure,
rc 1, is only a note), HOME_CANARY_REQUIRE_ATIME=1 (fail when a silent read cannot be seen),
HOME_CANARY_REQUIRE_WITNESS (ask a --runner stub for the live-witness line), PYTHONUSERBASE (kept if set).
A timeout passes with a CAP-ALERT line only when the runner had printed its `== Summary ==` with FAIL: 0,
its report names no suites that never ran, and the run is not one of a pull request (--only-list given, or
SUITE_IMPACTED_FROM_BASE set).
Exit: 0 clean, 1 leak, runner failure or timeout, 2 usage or setup error.
EOF
  exit 2 ;;
esac

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="$ROOT/scripts/ci/run-shell-tests.sh"
if [ "${1:-}" = "--runner" ]; then
  [ -n "${2:-}" ] || { echo "home-canary: --runner needs a script path" >&2; exit 2; }
  RUNNER="$2"
  shift 2
fi
[ -f "$RUNNER" ] || { echo "home-canary: runner not found: $RUNNER" >&2; exit 2; }

TIMEOUT_S="${HOME_CANARY_TIMEOUT:-1500}"
of_a_pr="${SUITE_IMPACTED_FROM_BASE:-}"
case " $* " in *" --only-list "*) of_a_pr=1 ;; esac
case "$TIMEOUT_S" in ''|*[!0-9]*) echo "home-canary: HOME_CANARY_TIMEOUT must be a positive integer" >&2; exit 2 ;; esac
[ "$((10#$TIMEOUT_S))" -gt 0 ] || { echo "home-canary: HOME_CANARY_TIMEOUT must be a positive integer" >&2; exit 2; }

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || { echo "home-canary: cannot load scripts/lib/prim.sh" >&2; exit 2; }
# shellcheck source=live-witness.sh
. "$ROOT/scripts/ci/live-witness.sh" || { echo "home-canary: cannot load scripts/ci/live-witness.sh" >&2; exit 2; }
SANDBOX="$(tmpdir)" || { echo "home-canary: cannot allocate sandbox" >&2; exit 2; }
: "${SANDBOX:?}"
trap 'rm -rf "$SANDBOX"' EXIT

if [ "${HOME_CANARY_STATUS_FILE+x}" = x ]; then
  validate_status_path() {
    local status_parent sandbox_real
    status_file="$HOME_CANARY_STATUS_FILE"
    case "$status_file" in /*) ;; *) echo "home-canary: status path must be absolute" >&2; return 2 ;; esac
    if [ -L "$status_file" ] || { [ -e "$status_file" ] && [ ! -f "$status_file" ]; }; then
      echo "home-canary: status path is not a regular non-symlink file" >&2; return 2
    fi
    status_parent=$(cd "$(dirname "$status_file")" && pwd -P) || return 2
    sandbox_real=$(cd "$SANDBOX" && pwd -P) || return 2
    case "$status_parent/" in "$sandbox_real/"*) echo "home-canary: status path must be outside the sandbox" >&2; return 2 ;; esac
  }
  validate_status_path || exit 2
fi

FAKE_HOME="$SANDBOX/home"
LOG="$SANDBOX/runner.log"
mkdir -p "$FAKE_HOME" || exit 2

rand="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
[ "${#rand}" -eq 24 ] || { echo "home-canary: cannot draw a random token" >&2; exit 2; }
TOKEN="hc-$rand"
printf 'HIMMEL_HONEYTOKEN=%s\n' "$TOKEN" > "$FAKE_HOME/.env"
chmod 600 "$FAKE_HOME/.env"

atime_of() { stat -c %X "$1" 2>/dev/null || stat -f %a "$1"; }
age() { TZ=UTC touch -m -t 197001010016.40 "$1" && TZ=UTC touch -a -t 197001010000.00 "$1"; }

probe="$SANDBOX/atime-probe"
{ : > "$probe" && age "$probe" && cat "$probe" > /dev/null; } || { echo "home-canary: cannot create the atime probe" >&2; exit 2; }
probe_atime="$(atime_of "$probe")"
case "$probe_atime" in ''|*[!0-9]*) echo "home-canary: cannot read the atime probe" >&2; exit 2 ;; esac
if [ "$probe_atime" = 0 ]; then
  ATIME_TRACKED=0
  echo "home-canary: NOTE this filesystem does not track atime; a silent read of .env is invisible, only the log scan applies"
  if [ "${HOME_CANARY_REQUIRE_ATIME:-}" = 1 ]; then
    echo "home-canary: FAIL HOME_CANARY_REQUIRE_ATIME=1 but atime is not tracked here" >&2
    exit 1
  fi
else
  ATIME_TRACKED=1
fi
age "$FAKE_HOME/.env" || { echo "home-canary: cannot age the honeytoken .env" >&2; exit 2; }
env_atime_before=0

USER_BASE="${PYTHONUSERBASE:-}"
if [ -z "$USER_BASE" ] && command -v python3 >/dev/null 2>&1; then
  USER_BASE="$(python3 -m site --user-base 2>/dev/null)" || USER_BASE="" # swallow-ok: empty leaves PYTHONUSERBASE unset, the pre-fix behaviour
fi

REQUIRE_WITNESS=0
if [ "$RUNNER" = "$ROOT/scripts/ci/run-shell-tests.sh" ]; then
  REQUIRE_WITNESS=1
  if [ "${HOME_CANARY_REQUIRE_WITNESS:-}" = 0 ]; then
    echo "home-canary: NOTE HOME_CANARY_REQUIRE_WITNESS=0 ignored for the default runner"
  fi
elif [ "${HOME_CANARY_REQUIRE_WITNESS:-0}" = 1 ]; then
  REQUIRE_WITNESS=1
else
  echo "home-canary: NOTE witness requirement off"
fi
live_witness_account_begin "$SANDBOX" home-canary || { echo "home-canary: cannot start the account-home watch" >&2; exit 2; }

show_log() {
  local shown=0 lines ended=0
  while [ "$ended" -eq 0 ] && kill -0 "$$" 2>/dev/null; do
    lines='$'
    if read -r -t 1 _ <&7 || [ -e "$SANDBOX/over" ]; then ended=1; else lines=$(wc -l < "$LOG" | tr -d ' '); fi
    [ "$lines" != "$shown" ] || continue
    sed -n -e "s/$TOKEN/<honeytoken>/g" -e "$((shown + 1)),${lines}p" -e "${lines}q" "$LOG"
    shown=$lines
  done
}
{ : > "$LOG" && mkfifo "$SANDBOX/ended" && exec 7<>"$SANDBOX/ended"; } || { echo "home-canary: cannot follow the runner's output" >&2; exit 2; }
show_log &
shower=$!
timeout -k 30 "$TIMEOUT_S" env -u USERPROFILE HOME="$FAKE_HOME" HIMMEL_CANARY_HOME="$FAKE_HOME" ${USER_BASE:+PYTHONUSERBASE="$USER_BASE"} bash "$RUNNER" "$@" > "$LOG" 2>&1 7>&-
rc=$?
: > "$SANDBOX/over"
echo >&7
wait "$shower"
exec 7>&-

fail=0
if ! live_witness_account_end "$SANDBOX"; then
  fail=1
  while IFS= read -r _hit; do
    [ -n "$_hit" ] || continue
    echo "home-canary: FAIL a suite wrote the account home $_hit (the passwd entry, not \$HOME); on the station this is the real ~/${_hit%%,*}" >&2
  done < "$SANDBOX/acct.hits"
fi
if [ "$REQUIRE_WITNESS" -eq 1 ] && [ "$rc" -eq 0 ] \
   && ! grep -qE '^live-witness: on, [0-9]+ suites watched, [0-9]+ hard, [0-9]+ warn$' "$LOG"; then
  fail=1
  echo "home-canary: FAIL the runner exited 0 without a 'live-witness: on, <n> suites watched, ...' line (the decoy-home witness did not run)" >&2
fi
if grep -qF "$TOKEN" "$LOG"; then
  fail=1
  echo "home-canary: FAIL honeytoken reached the runner output (a suite printed the sandbox .env); lines:" >&2
  grep -nF "$TOKEN" "$LOG" | sed "s/$TOKEN/<honeytoken>/g" | head -5 >&2
fi
env_gone=0
[ -e "$FAKE_HOME/.env" ] || env_gone=1
if [ "$env_gone" -eq 1 ]; then
  fail=1
  echo "home-canary: FAIL honeytoken .env is gone or cannot be reached -- a suite removed or replaced it, so a read cannot be ruled out" >&2
elif [ "$(atime_of "$FAKE_HOME/.env")" != "$env_atime_before" ]; then
  fail=1
  echo "home-canary: FAIL honeytoken .env was read (access time moved) -- a suite opened \$HOME/.env" >&2
fi
cap_alerts="$(grep -E '^CAP-ALERT ' "$LOG" || true)" # swallow-ok: no alert line is the common case
if { [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; } && grep -qx '== Summary ==' "$LOG" && grep -qx ' FAIL: 0' "$LOG" \
   && ! grep -qE '^(ERROR|STOPPED): .*these suites never ran:$' "$LOG" && [ -z "$of_a_pr" ]; then
  timeout_alert="CAP-ALERT home-canary: the runner was stopped by HOME_CANARY_TIMEOUT=${TIMEOUT_S}s (rc=$rc) after its Summary printed FAIL: 0; every suite ran, no FAIL row; not failing the run"
  echo "$timeout_alert"
  cap_alerts="${cap_alerts:+$cap_alerts
}$timeout_alert"
elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
  fail=1
  echo "home-canary: FAIL runner timed out after ${TIMEOUT_S}s (rc=$rc)" >&2
  running="$(sed -n 's/^\[STILL-RUNNING\] //p' "$LOG" | paste -sd';' -)"
  if grep -qx '== Stopped before every suite ended ==' "$LOG"; then
    never="$(grep -c '^\[NEVER-RAN\] ' "$LOG")"
    [ "${GITHUB_ACTIONS:-}" != true ] || printf '::error title=Shard ran out of time::still running: %s; never ran: %s suite(s), named in the log\n' "${running:-none}" "$never" | sed 's/%/%25/g'
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      { printf '### Ran out of time\n\n```\n'; grep -E '^\[(STILL-RUNNING|NEVER-RAN)\] ' "$LOG"; printf '```\n'; } >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
elif [ "$rc" -ne 0 ]; then
  if [ "$rc" -eq 1 ] && [ "${HOME_CANARY_RUNNER_FAIL_OK:-}" = 1 ]; then
    echo "home-canary: NOTE runner exited rc=$rc; suite results are gated by the shell-unit shards, only a leak, a read, a timeout or an aborted runner fails here"
  else
    fail=1
    echo "home-canary: FAIL runner exited rc=$rc" >&2
  fi
fi
if [ -n "$cap_alerts" ] && [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  # shellcheck disable=SC2016 # the summary's backticks are literal markdown
  printf '### CAP-ALERT\n\n```\n%s\n```\n' "$cap_alerts" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true # swallow-ok: an unwritable summary must not turn an alert into a red
fi

if [ "${HOME_CANARY_STATUS_FILE+x}" = x ]; then
  validate_status_path || exit 2
  runner_timeout=0 token_in_output=0 env_read=0 witness=not-required account_home=ok verdict=ok
  case "$rc" in 124|137) runner_timeout=1 ;; esac
  if grep -qF "$TOKEN" "$LOG"; then token_in_output=1; fi
  if [ "$env_gone" -eq 1 ]; then
    env_read=gone
  elif [ "$(atime_of "$FAKE_HOME/.env")" != "$env_atime_before" ]; then
    env_read=1
  elif [ "$ATIME_TRACKED" -eq 0 ]; then
    env_read=untracked
  fi
  if [ "$REQUIRE_WITNESS" -eq 1 ]; then
    witness=missing
    if grep -qE '^live-witness: on, [0-9]+ suites watched, [0-9]+ hard, [0-9]+ warn$' "$LOG"; then witness=ok; fi
  fi
  [ ! -s "$SANDBOX/acct.hits" ] || account_home=hit
  [ "$fail" -eq 0 ] || verdict=fail
  printf 'runner_rc=%s\nrunner_timeout=%s\ntoken_in_output=%s\nenv_read=%s\nwitness=%s\naccount_home=%s\nverdict=%s\nexit=%s\n' \
    "$rc" "$runner_timeout" "$token_in_output" "$env_read" "$witness" "$account_home" "$verdict" "$fail" |
    atomic_write "$status_file" || exit 2
fi

if [ "$fail" -eq 0 ]; then
  echo "home-canary: OK no honeytoken leak (atime tracked: $ATIME_TRACKED)"
  exit 0
fi
exit 1
