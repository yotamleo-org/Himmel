#!/usr/bin/env bash
# scripts/ci/home-canary.sh -- run the shell suites with HOME pointed at a
# sandbox that holds a honeytoken .env, and fail when a suite touches it.
#
# A suite that reads the real $HOME/.env (the PR 2883 shape) is caught only by
# judge luck today. Here HOME points at a mktemp -d directory
# whose .env carries a unique random token, so:
#   1. the token reaching the captured output is a leak           (log scan)
#   2. the .env being read at all is a leak, even a silent one    (atime check)
# The .env is pre-aged (atime 1970, mtime 1970+1000s) so a read moves its atime
# under relatime and strictatime mounts. A noatime mount cannot show a silent
# read; a probe file says whether this one can, and HOME_CANARY_REQUIRE_ATIME=1
# turns "cannot" into a failure so CI never degrades quietly.
#
# Usage: home-canary.sh [--runner <script>] [runner args...]
#   default runner: scripts/ci/run-shell-tests.sh (args pass through, e.g.
#   --impacted <base>..<head>). HOME_CANARY_TIMEOUT bounds the runner (seconds,
#   default 1500). HOME_CANARY_RUNNER_FAIL_OK=1 downgrades only a suite-failure
#   exit (rc 1) to a note, for a job that lacks the tools the real shard job
#   installs; a timeout (124, or 137 after timeout -k) before the runner's Summary
#   printed FAIL: 0 (after it, a CAP-ALERT line and exit 0, except on a pull-request
#   run, where SUITE_IMPACTED_FROM_BASE is set and it fails rc 1) and the runner's refused
#   or aborted codes (2-6, 96) still fail.
#   The sandbox is removed on every exit path.
#   PYTHONUSERBASE is pinned to the real home's Python user base before the swap,
#   so a `pip install --user` tool (pre-commit on a fork-PR runner, which has no CI
#   image) keeps its packages; a caller-set PYTHONUSERBASE is kept as is.
# Exit: 0 clean; 1 leak, runner failure or timeout; 2 usage / setup error.
#
# The runner also gets HIMMEL_CANARY_HOME=<the sandbox home>, which turns on its
# decoy-station-home witness (scripts/ci/live-witness.sh): a suite that writes the
# live-shaped paths under HOME fails. For the default runner the shard must print
# `live-witness: on, <n> suites watched, <h> hard, <w> warn` (HOME_CANARY_REQUIRE_WITNESS=0
# is ignored there); for a --runner stub HOME_CANARY_REQUIRE_WITNESS=1 asks for it
# (default 0). The account's passwd home, which no HOME change reaches, is watched
# around the runner on a GitHub-hosted runner (live_witness_account_begin / _end).
#
#
# Platform guard: POSIX bash 3.2+, GNU/BSD coreutils.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="$ROOT/scripts/ci/run-shell-tests.sh"
if [ "${1:-}" = "--runner" ]; then
  [ -n "${2:-}" ] || { echo "home-canary: --runner needs a script path" >&2; exit 2; }
  RUNNER="$2"
  shift 2
fi
[ -f "$RUNNER" ] || { echo "home-canary: runner not found: $RUNNER" >&2; exit 2; }

TIMEOUT_S="${HOME_CANARY_TIMEOUT:-1500}"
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

timeout -k 30 "$TIMEOUT_S" env -u USERPROFILE HOME="$FAKE_HOME" HIMMEL_CANARY_HOME="$FAKE_HOME" ${USER_BASE:+PYTHONUSERBASE="$USER_BASE"} bash "$RUNNER" "$@" > "$LOG" 2>&1
rc=$?
sed "s/$TOKEN/<honeytoken>/g" "$LOG"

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
   && ! grep -qE '^(ERROR|STOPPED): .*these suites never ran:$' "$LOG" && [ -z "${SUITE_IMPACTED_FROM_BASE:-}" ]; then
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
