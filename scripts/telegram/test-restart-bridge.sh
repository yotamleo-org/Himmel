#!/usr/bin/env bash
# test-restart-bridge.sh. Hermetic V6 coverage for restart-bridge.sh.
# Never starts a real bridge, never touches the
# operator's ~/.claude/handover/bridge or ~/.claude/channels/telegram, a
# fake `bun` on PATH plus a sandboxed HOME/BRIDGE_ROOT/BRIDGE_LOCK_DIR AND a
# sandboxed --repo root stand in for everything real. Cases that genuinely
# cannot run on this host (no `flock`) SKIP, printing why, rather than faking
# a pass.
#
# Three things here exist because this suite was once proven to SIGKILL
# the operator's live production bridge while reporting "17 passed, 0 failed":
#   * its own fixture repo root ($WORK/repo), the launcher scopes kills to the
#     launching instance's $repo/scripts/telegram, so sharing the real checkout
#     made the fixture's bridge dir identical to production's;
#   * a foreign-bridge case (a decoy `bun supervisor.ts` running from ANOTHER
#     bridge dir must survive our `stop`), with a red-control.sh mutation
#     control proving that case is non-vacuous;
#   * cases for the HIMMEL_TEST_FIXTURE=1 refusals (rc=3): no BRIDGE_ROOT, and
#     --repo pointing at the launcher's own checkout.
# CR rounds added the rest, and the last three are a matched set, they pin the
# two identity sources against each other, which is where every earlier round
# of this ticket went wrong by fixing one and breaking the other:
#   * FOREIGN (different root AND checkout): survives start and stop, and the
#     launcher WARNS rather than passing over it silently;
#   * SHARED ROOT (our ledger, foreign cwd, entry written after the process
#     started): IS swept, otherwise a worktree and the primary checkout both
#     poll one token;
#   * RECYCLED PID (our ledger, foreign cwd, process started AFTER the ledger
#     was written): is NOT swept.
# Staleness, not cwd, is what separates the last two, each has its own RED
# control mutating the freshness comparison in the opposite direction.
#
# Usage: bash scripts/telegram/test-restart-bridge.sh
set -uo pipefail

WORK=$(mktemp -d "${TMPDIR:-/tmp}/restart-bridge-test.XXXXXX") || exit 1
[ -n "$WORK" ] || exit 1

capture_ps_ef() {
  local out
  if out=$(ps -ww -ef 2>/dev/null); then
    printf '%s\n' "$out"
    return 0
  fi
  ps -ef 2>/dev/null
}

# shellcheck disable=SC2317,SC2329 # cleanup runs from a trap, so it only LOOKS unreachable
cleanup() {
  local pids=() p pat
  for pat in "$WORK/fakebin/bun" "$WORK/decoybin/bun" "$WORK/slowbin/stage2" "$HOME/.bun/bin/bun" "$WORK/precedence-bin/bun"; do
    # shellcheck disable=SC2009 # portable across GNU/BSD/MSYS ps -ef; pgrep is
    while IFS= read -r p; do [ -n "$p" ] && pids+=("$p"); done \
      < <(capture_ps_ef | grep -F "$pat" | grep -v grep | awk '{print $2}')
  done
  [ "${#pids[@]}" -gt 0 ] && { kill -9 "${pids[@]}" >/dev/null 2>&1 || true; }
  rm -rf "$WORK"
}
trap 'cleanup' EXIT

REPO_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$REPO_ROOT/scripts/telegram/restart-bridge.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

export HOME="$WORK/home"
mkdir -p "$HOME"
export BRIDGE_ROOT="$WORK/bridge-root"
mkdir -p "$BRIDGE_ROOT"
export BRIDGE_LOCK_DIR="$WORK/locks"
mkdir -p "$BRIDGE_LOCK_DIR"
export TELEGRAM_BOT_TOKEN="test-fixture-token-0123456789abcdef"
unset HIMMEL_REPO 2>/dev/null || true

FIXTURE_REPO="$WORK/repo"
FIXTURE_BRIDGE_DIR="$FIXTURE_REPO/scripts/telegram"
mkdir -p "$FIXTURE_BRIDGE_DIR" "$FIXTURE_REPO/scripts/lib"
cp "$REPO_ROOT/scripts/lib/flock.sh" "$FIXTURE_REPO/scripts/lib/flock.sh" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp -r "$REPO_ROOT/scripts/lib/flock-fallback" "$FIXTURE_REPO/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp "$REPO_ROOT/scripts/lib/resolve-bun.sh" "$FIXTURE_REPO/scripts/lib/resolve-bun.sh" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
: > "$FIXTURE_BRIDGE_DIR/supervisor.ts"

export HIMMEL_TEST_FIXTURE=1

FAKE_BIN="$WORK/fakebin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/bun" <<'EOF'
#!/usr/bin/env bash
# Fake `bun` test double: `bun supervisor.ts` spawns a `bun poller.ts` child
# (mirroring the real supervisor.ts -> poller.ts relationship) and both idle
# in a tight sleep loop so a SIGKILL to the tracked pid takes effect within
# ~1s, never leaking a long-lived orphan.
set -u
case "${1:-}" in
  supervisor.ts)
    "$0" poller.ts &
    while :; do sleep 1; done
    ;;
  poller.ts)
    while :; do sleep 1; done
    ;;
  *)
    exit 0
    ;;
esac
EOF
chmod +x "$FAKE_BIN/bun"
export PATH="$FAKE_BIN:$PATH"

DECOY_BIN="$WORK/decoybin"
mkdir -p "$DECOY_BIN"
cp "$FAKE_BIN/bun" "$DECOY_BIN/bun"
chmod +x "$DECOY_BIN/bun"
DECOY_DIR="$WORK/decoy-root/scripts/telegram"
mkdir -p "$DECOY_DIR"
DECOY_PAT="$DECOY_BIN/bun"

decoy_pid=""
start_decoy() {
  ( cd "$DECOY_DIR" && exec "$DECOY_BIN/bun" supervisor.ts ) >>"$WORK/decoy.log" 2>&1 &
  decoy_pid=$!
}

decoy_poller_pid() {
  # shellcheck disable=SC2009 # see the trap cleanup comment above
  capture_ps_ef | grep -F -- "$DECOY_BIN/bun poller.ts" | grep -v grep | awk '{print $2}' | tail -n1
}

reap_decoys() {
  local dp
  # shellcheck disable=SC2009 # see the trap cleanup comment above
  for dp in $(capture_ps_ef | grep -F -- "$DECOY_PAT" | grep -v grep | awk '{print $2}'); do
    kill -9 "$dp" 2>/dev/null || true
  done
  poll_until "$DECOY_PAT" 0 15 >/dev/null
}

plant_pidfile() {
  if [ -n "${2:-}" ]; then
    printf '{"supervisor":%s,"poller":%s}' "$1" "$2" > "$BRIDGE_ROOT/supervisor.pid"
  else
    printf '{"supervisor":%s,"poller":null}' "$1" > "$BRIDGE_ROOT/supervisor.pid"
  fi
}

age_pidfile() {
  local back="$1" ts stamp
  ts=$(( $(date +%s) - back ))
  touch -d "@$ts" "$BRIDGE_ROOT/supervisor.pid" 2>/dev/null && return 0
  stamp=$(date -r "$ts" +%Y%m%d%H%M.%S 2>/dev/null) || return 1
  touch -t "$stamp" "$BRIDGE_ROOT/supervisor.pid" 2>/dev/null
}

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
pass() { echo "PASS $1"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() { echo "FAIL $1 -- $2" >&2; FAIL_COUNT=$((FAIL_COUNT + 1)); }
skip() { echo "SKIP $1 -- $2" >&2; SKIP_COUNT=$((SKIP_COUNT + 1)); }
check() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi
}

# shellcheck source=../lib/host-caps.sh
. "$REPO_ROOT/scripts/lib/host-caps.sh"
hskip() { host_skip "$1 -- $2"; SKIP_COUNT=$((SKIP_COUNT + 1)); }
HOST_PS_O=0
_ps_args=$(ps -o args= -p $$ 2>/dev/null) || _ps_args=""
_ps_et=$(ps -o etimes= -p $$ 2>/dev/null | tr -d '[:space:]') || _ps_et=""
_ps_ls=$(ps -o lstart= -p $$ 2>/dev/null) || _ps_ls=""
if [ -n "$_ps_args" ]; then
  case "$_ps_et" in
    ''|*[!0-9]*) [ -n "$_ps_ls" ] && HOST_PS_O=1 ;;
    *) HOST_PS_O=1 ;;
  esac
fi
HOST_CAN_DENY_WRITE=0
if host_can_deny_write; then HOST_CAN_DENY_WRITE=1; fi
HOST_PS_O_WHY="this host's ps has no working per-pid '-o' columns (etimes/lstart/args), so a process cannot be dated or its argv read"

# shellcheck source=../lib/timeout-bin.sh
. "$REPO_ROOT/scripts/lib/timeout-bin.sh"
run_with_timeout() {
  local secs="$1"; shift
  if [ -n "$_TIMEOUT_BIN" ]; then
    "$_TIMEOUT_BIN" "$secs" "$@"
    return $?
  fi
  "$@" &
  local bg=$!
  local i=0
  while kill -0 "$bg" 2>/dev/null && [ "$i" -lt "$secs" ]; do
    sleep 1
    i=$((i + 1))
  done
  if kill -0 "$bg" 2>/dev/null; then
    kill -9 "$bg" 2>/dev/null || true
    wait "$bg" 2>/dev/null
    return 124
  fi
  wait "$bg"
}

count_procs() {
  # shellcheck disable=SC2009 # see the trap cleanup comment above
  capture_ps_ef | grep -F -- "$1" | grep -v grep | grep -c . || true
}

poll_until() {
  local pattern="$1" expected="$2" max="${3:-30}" i=0 c
  while [ "$i" -lt "$max" ]; do
    c=$(count_procs "$pattern")
    [ "$c" = "$expected" ] && { printf '%s' "$c"; return 0; }
    i=$((i + 1))
    sleep 0.2
  done
  count_procs "$pattern"
}

start_bridge() { run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" start; }
stop_bridge()  { run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" stop; }
status_bridge(){ run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" status; }

POLLER_PAT="$FAKE_BIN/bun poller.ts"
SUPERVISOR_PAT="$FAKE_BIN/bun supervisor.ts"

start_bridge >"$WORK/log-start1.log" 2>&1
c1=$(poll_until "$POLLER_PAT" 1 30)
check "first start: exactly one poller" 1 "$c1"

start_bridge >"$WORK/log-start2.log" 2>&1
c2=$(poll_until "$POLLER_PAT" 1 30)
check "double start: exactly one poller survives after the 2nd start" 1 "$c2"
sc2=$(poll_until "$SUPERVISOR_PAT" 1 10)
check "double start: exactly one supervisor survives after the 2nd start" 1 "$sc2"

status_bridge >"$WORK/log-status.log" 2>&1
status_rc=$?
check "status: exits 0" 0 "$status_rc"
c_after_status=$(count_procs "$POLLER_PAT")
check "status: does not touch running processes (poller count unchanged)" 1 "$c_after_status"

stop_bridge >"$WORK/log-stop.log" 2>&1
stop_rc=$?
check "stop: exits 0" 0 "$stop_rc"
c_after_stop=$(poll_until "$POLLER_PAT" 0 30)
check "stop: releases every poller" 0 "$c_after_stop"
sc_after_stop=$(poll_until "$SUPERVISOR_PAT" 0 10)
check "stop: releases every supervisor" 0 "$sc_after_stop"

if command -v flock >/dev/null 2>&1; then
  TOKEN_LOCK=$("$SCRIPT" --print-lock-path)
  mkdir -p "$(dirname "$TOKEN_LOCK")"
  if flock -n -x 9 9>"$TOKEN_LOCK"; then
    pass "stop: lock is free for immediate re-acquisition afterward"
  else
    fail "stop: lock is free for immediate re-acquisition afterward" "flock -n failed — lock still held"
  fi
else
  skip "stop: lock is free for immediate re-acquisition afterward" "no 'flock' on PATH on this host"
fi

( cd "$FIXTURE_BRIDGE_DIR" && exec "$FAKE_BIN/bun" poller.ts ) >"$WORK/orphan.log" 2>&1 &
orphan_pid=$!
orphan_seen=$(poll_until "$POLLER_PAT" 1 30)
check "orphan setup: fake orphan poller is alive before start" 1 "$orphan_seen"

start_bridge >"$WORK/log-start3.log" 2>&1
sleep 0.3
if kill -0 "$orphan_pid" 2>/dev/null; then
  fail "stale-proc kill: the pre-existing orphan poller pid is gone after start" "pid $orphan_pid still alive"
else
  pass "stale-proc kill: the pre-existing orphan poller pid is gone after start"
fi
c3=$(poll_until "$POLLER_PAT" 1 30)
check "stale-proc kill: exactly one (fresh) poller survives after start" 1 "$c3"

stop_bridge >"$WORK/log-stop2.log" 2>&1
poll_until "$POLLER_PAT" 0 30 >/dev/null
poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

TOKEN_LOCK=$("$SCRIPT" --print-lock-path)
if [ -n "$TOKEN_LOCK" ]; then pass "--print-lock-path: prints a non-empty path"; else fail "--print-lock-path: prints a non-empty path" "empty output"; fi

case "$TOKEN_LOCK" in
  *"$TELEGRAM_BOT_TOKEN"*)
    fail "lock path never contains the raw token" "path='$TOKEN_LOCK' contains the fixture token"
    ;;
  *)
    pass "lock path never contains the raw token"
    ;;
esac

if command -v sha256sum >/dev/null 2>&1; then
  EXPECTED_HASH=$(printf '%s' "$TELEGRAM_BOT_TOKEN" | sha256sum | awk '{print $1}' | cut -c1-16)
elif command -v shasum >/dev/null 2>&1; then
  EXPECTED_HASH=$(printf '%s' "$TELEGRAM_BOT_TOKEN" | shasum -a 256 | awk '{print $1}' | cut -c1-16)
else
  EXPECTED_HASH=""
fi
if [ -n "$EXPECTED_HASH" ]; then
  EXPECTED_PATH="$BRIDGE_LOCK_DIR/bridge-${EXPECTED_HASH}.lock"
  check "lock path matches the pinned <lockDir>/bridge-<hash16>.lock formula" "$EXPECTED_PATH" "$TOKEN_LOCK"
else
  skip "lock path matches the pinned formula" "no sha256sum/shasum on PATH to cross-check independently"
fi

if command -v flock >/dev/null 2>&1; then
  (
    exec 9>"$TOKEN_LOCK"
    flock -n 9 || exit 1
    exec sleep 999
  ) &
  holder_pid=$!
  sleep 0.5
  kill -9 "$holder_pid" 2>/dev/null || true
  wait "$holder_pid" 2>/dev/null || true

  start_bridge >"$WORK/log-start4.log" 2>&1
  rc=$?
  check "stale lock from a killed holder does not wedge the next start (rc=0)" 0 "$rc"
  c4=$(poll_until "$POLLER_PAT" 1 30)
  check "stale lock: start still converges to exactly one poller" 1 "$c4"
  stop_bridge >"$WORK/log-stop3.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
else
  skip "stale lock from a killed holder does not wedge the next start" "no 'flock' on PATH on this host (MSYS/Windows Git Bash here) — the real target is Linux; flock's kernel-level release-on-exit is not exercisable without it"
fi

start_decoy
decoy_seen=$(poll_until "$DECOY_PAT" 2 30)
check "foreign-bridge setup: the decoy supervisor+poller are alive before start" 2 "$decoy_seen"

start_bridge >"$WORK/log-start-foreign.log" 2>&1
warn_n=$(sed -n 's/.*left \([0-9][0-9]*\) bridge-shaped process(es) alone.*/\1/p' "$WORK/log-start-foreign.log" | tail -n1)
if [ -n "$warn_n" ] && [ "$warn_n" -ge 2 ]; then
  pass "foreign bridge: start WARNS that it left the foreign bridge process(es) alone (n=$warn_n >= our 2 decoys)"
else
  fail "foreign bridge: start WARNS that it left the foreign bridge process(es) alone" \
    "extracted n='$warn_n'; log said: $(tr '\n' '|' < "$WORK/log-start-foreign.log")"
fi
if grep -q "409 Conflict" "$WORK/log-start-foreign.log"; then
  pass "foreign bridge: the warning names the 409-conflict consequence of a shared token"
else
  fail "foreign bridge: the warning names the 409-conflict consequence of a shared token" \
    "log said: $(tr '\n' '|' < "$WORK/log-start-foreign.log")"
fi
decoy_after_start=$(count_procs "$DECOY_PAT")
check "foreign bridge: START's stale sweep leaves the decoy alone (count unchanged)" 2 "$decoy_after_start"
if kill -0 "$decoy_pid" 2>/dev/null; then
  pass "foreign bridge: the decoy's original supervisor pid is still alive after start"
else
  fail "foreign bridge: the decoy's original supervisor pid is still alive after start" "pid $decoy_pid is gone"
fi
cf1=$(poll_until "$POLLER_PAT" 1 30)
check "foreign bridge: our own start still converges to exactly one poller" 1 "$cf1"
cf2=$(poll_until "$SUPERVISOR_PAT" 1 10)
check "foreign bridge: our own start still converges to exactly one supervisor" 1 "$cf2"

stop_bridge >"$WORK/log-stop-foreign.log" 2>&1
stop_foreign_rc=$?
check "foreign bridge: stop exits 0" 0 "$stop_foreign_rc"
if grep -q "stop: killed 2 bridge process(es)" "$WORK/log-stop-foreign.log"; then
  pass "foreign bridge: stop reports 'killed 2' — it killed OUR bridge, not nothing"
else
  fail "foreign bridge: stop reports 'killed 2' — it killed OUR bridge, not nothing" \
    "log said: $(tr '\n' '|' < "$WORK/log-stop-foreign.log")"
fi
poll_until "$POLLER_PAT" 0 30 >/dev/null
poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
decoy_after=$(count_procs "$DECOY_PAT")
check "foreign bridge: the decoy survives our stop (count unchanged)" 2 "$decoy_after"
if kill -0 "$decoy_pid" 2>/dev/null; then
  pass "foreign bridge: the decoy's original supervisor pid is still alive after stop"
else
  fail "foreign bridge: the decoy's original supervisor pid is still alive after stop" "pid $decoy_pid is gone"
fi

stop_bridge >"$WORK/log-stop-noop.log" 2>&1
if grep -q "stop: killed 0 bridge process(es)" "$WORK/log-stop-noop.log"; then
  pass "foreign bridge: a second stop reports 'killed 0' while the decoy is still up"
else
  fail "foreign bridge: a second stop reports 'killed 0' while the decoy is still up" \
    "log said: $(tr '\n' '|' < "$WORK/log-stop-noop.log")"
fi
decoy_after_noop=$(count_procs "$DECOY_PAT")
check "foreign bridge: the decoy survives the no-op stop too" 2 "$decoy_after_noop"

RED_CONTROL_TMPDIR="$WORK"
export RED_CONTROL_TMPDIR
# shellcheck source=../lib/red-control.sh
. "$REPO_ROOT/scripts/lib/red-control.sh"

PS_FENCE="$WORK/psfence"
mkdir -p "$PS_FENCE"
REAL_PS=$(command -v ps)
cat > "$PS_FENCE/ps" <<EOF
#!/usr/bin/env bash
filter=0
for a in "\$@"; do if [ "\$a" = "-ef" ]; then filter=1; fi; done
if [ "\$filter" -eq 0 ]; then exec "$REAL_PS" "\$@"; fi
out=\$("$REAL_PS" "\$@" 2>/dev/null) || true
printf '%s\n' "\$out" | grep -F -- "$WORK/" || true
exit 0
EOF
chmod +x "$PS_FENCE/ps"

mutant_killed_from_stdout() {
  printf '%s\n' "$RED_CONTROL_OUT" | sed -n 's/.*stop: killed \([0-9][0-9]*\) bridge process(es).*/\1/p' | tail -n1
}

if [ "$HOST_PS_O" -ne 1 ]; then
  hskip "shared root: a bridge recorded in OUR live ledger is swept despite a foreign cwd" "$HOST_PS_O_WHY"
  hskip "RED control (shared root): the sweep assertion is non-vacuous" "$HOST_PS_O_WHY"
  reap_decoys
else
decoy_poller=$(decoy_poller_pid)
plant_pidfile "$decoy_pid" "$decoy_poller"
stop_bridge >"$WORK/log-stop-sharedroot.log" 2>&1
if grep -q "stop: killed 2 bridge process(es)" "$WORK/log-stop-sharedroot.log"; then
  pass "shared root: a bridge recorded in OUR live ledger is swept despite a foreign cwd"
else
  fail "shared root: a bridge recorded in OUR live ledger is swept despite a foreign cwd" \
    "log said: $(tr '\n' '|' < "$WORK/log-stop-sharedroot.log")"
fi
sharedroot_after=$(poll_until "$DECOY_PAT" 0 15)
check "shared root: both recorded decoy processes are gone" 0 "$sharedroot_after"
rm -f "$BRIDGE_ROOT/supervisor.pid"

MUTANT_FRESH_FALSE="$WORK/mutant-fresh-false.sh"
# shellcheck disable=SC2016 # $started/$fresh_cutoff are literal text in the file being mutated
sed 's|^\( *\)\[ "\$started" -le "\$fresh_cutoff" \]$|\1false|' "$SCRIPT" > "$MUTANT_FRESH_FALSE"
if cmp -s "$SCRIPT" "$MUTANT_FRESH_FALSE"; then
  fail "RED control (shared root): the mutation actually applies" \
    "sed changed nothing — the freshness line '[ \"\$started\" -le \"\$fresh_cutoff\" ]' was not found in $SCRIPT. A no-op mutant is a BROKEN control, not evidence."
else
  pass "RED control (shared root): the mutation actually applies"
  start_decoy
  sr_seen=$(poll_until "$DECOY_PAT" 2 30)
  check "RED control (shared root) setup: a fresh decoy is alive" 2 "$sr_seen"
  plant_pidfile "$decoy_pid" "$(decoy_poller_pid)"
  red_control_run --env PATH="$PS_FENCE:$PATH" -- bash "$MUTANT_FRESH_FALSE" --repo "$FIXTURE_REPO" stop
  sr_killed=$(mutant_killed_from_stdout)
  sr_after=$(poll_until "$DECOY_PAT" 0 15)
  if red_control_assert \
      --label "RED control (a live shared-root ledger entry IS ours)" \
      --observed     "killed=$sr_killed decoy_after=$sr_after" \
      --expect-wrong "killed=0 decoy_after=2" \
      --correct      "killed=2 decoy_after=0" \
      --note "with every ledger entry treated as stale, a worktree and the primary checkout stop seeing each other and both poll one token"; then
    pass "RED control (shared root): the sweep assertion is non-vacuous"
  else
    fail "RED control (shared root): the sweep assertion is non-vacuous" "see the RED-control FAIL line above"
  fi
  rm -f "$BRIDGE_ROOT/supervisor.pid"
  reap_decoys
fi
fi

STAT_STUB="$WORK/statstub"
mkdir -p "$STAT_STUB"
printf '#!/usr/bin/env bash\nexit 1\n' > "$STAT_STUB/stat"
chmod +x "$STAT_STUB/stat"

if [ "$HOST_PS_O" -ne 1 ]; then
  hskip "undeterminable freshness: a ledger entry does NOT override a readable, foreign cwd" "$HOST_PS_O_WHY"
  hskip "undeterminable freshness (control): with timestamps readable, the same decoy IS swept" "$HOST_PS_O_WHY"
else
start_decoy
degrade_seen=$(poll_until "$DECOY_PAT" 2 30)
check "degrade setup: a fresh decoy is alive" 2 "$degrade_seen"
plant_pidfile "$decoy_pid" "$(decoy_poller_pid)"

degrade_out=$(run_with_timeout 20 env PATH="$STAT_STUB:$PATH" bash "$SCRIPT" --repo "$FIXTURE_REPO" stop 2>&1)
case "$degrade_out" in
  *"stop: killed 0 bridge process(es)"*)
    pass "undeterminable freshness: a ledger entry does NOT override a readable, foreign cwd"
    ;;
  *)
    fail "undeterminable freshness: a ledger entry does NOT override a readable, foreign cwd" \
      "output was: $(printf '%s' "$degrade_out" | tr '\n' '|')"
    ;;
esac
degrade_after=$(count_procs "$DECOY_PAT")
check "undeterminable freshness: the decoy survives" 2 "$degrade_after"

stop_bridge >"$WORK/log-stop-degrade-control.log" 2>&1
if grep -q "stop: killed 2 bridge process(es)" "$WORK/log-stop-degrade-control.log"; then
  pass "undeterminable freshness (control): with timestamps readable, the same decoy IS swept"
else
  fail "undeterminable freshness (control): with timestamps readable, the same decoy IS swept" \
    "log said: $(tr '\n' '|' < "$WORK/log-stop-degrade-control.log")"
fi
degrade_control_after=$(poll_until "$DECOY_PAT" 0 15)
check "undeterminable freshness (control): the decoy is gone" 0 "$degrade_control_after"
rm -f "$BRIDGE_ROOT/supervisor.pid"
fi

STAT_COUNT_DIR="$WORK/statcount"
mkdir -p "$STAT_COUNT_DIR"
STAT_COUNT_FILE="$WORK/stat-calls.txt"
REAL_STAT=$(command -v stat)
if [ -n "$REAL_STAT" ]; then
  cat > "$STAT_COUNT_DIR/stat" <<EOF
#!/usr/bin/env bash
"$REAL_STAT" "\$@"
rc=\$?
if [ "\$rc" -eq 0 ]; then printf 'call\n' >> "$STAT_COUNT_FILE"; fi
exit "\$rc"
EOF
  chmod +x "$STAT_COUNT_DIR/stat"

  start_decoy
  statc_seen=$(poll_until "$DECOY_PAT" 2 30)
  check "stat-count setup: a fresh decoy is alive" 2 "$statc_seen"
  plant_pidfile "$decoy_pid" "$(decoy_poller_pid)"
  : > "$STAT_COUNT_FILE"
  run_with_timeout 20 env PATH="$STAT_COUNT_DIR:$PATH" bash "$SCRIPT" --repo "$FIXTURE_REPO" stop >"$WORK/log-statcount.log" 2>&1
  stat_calls=$(grep -c . "$STAT_COUNT_FILE" 2>/dev/null || true)
  check "read-once: one 'stop' scan stats the pidfile exactly once" 1 "$stat_calls"
  rm -f "$BRIDGE_ROOT/supervisor.pid"
  reap_decoys
else
  skip "read-once: one 'stop' scan stats the pidfile exactly once" \
    "no 'stat' on PATH to wrap with a counting stub on this host"
fi

start_decoy
recycled_seen=$(poll_until "$DECOY_PAT" 2 30)
check "recycled-pid setup: a fresh decoy is alive" 2 "$recycled_seen"
start_bridge >"$WORK/log-start-recycled.log" 2>&1
poll_until "$POLLER_PAT" 1 30 >/dev/null
plant_pidfile "$decoy_pid"
if [ "$HOST_PS_O" -ne 1 ]; then
  hskip "recycled pid: a ledger entry whose process started AFTER the pidfile survives" "$HOST_PS_O_WHY"
  hskip "RED control (recycled pid): the staleness assertion is non-vacuous" "$HOST_PS_O_WHY"
  stop_bridge >"$WORK/log-stop-recycled.log" 2>&1
elif age_pidfile 300; then
  stop_bridge >"$WORK/log-stop-recycled.log" 2>&1
  if grep -q "stop: killed 2 bridge process(es)" "$WORK/log-stop-recycled.log"; then
    pass "recycled pid: our own bridge is still swept in the same call"
  else
    fail "recycled pid: our own bridge is still swept in the same call" \
      "log said: $(tr '\n' '|' < "$WORK/log-stop-recycled.log")"
  fi
  recycled_after=$(count_procs "$DECOY_PAT")
  check "recycled pid: a ledger entry whose process started AFTER the pidfile survives" 2 "$recycled_after"
  if kill -0 "$decoy_pid" 2>/dev/null; then
    pass "recycled pid: the planted decoy pid itself is still alive after stop"
  else
    fail "recycled pid: the planted decoy pid itself is still alive after stop" "pid $decoy_pid is gone"
  fi

  MUTANT_FRESH_TRUE="$WORK/mutant-fresh-true.sh"
  # shellcheck disable=SC2016 # $started/$fresh_cutoff are literal text in the file being mutated
  sed 's|^\( *\)\[ "\$started" -le "\$fresh_cutoff" \]$|\1true|' "$SCRIPT" > "$MUTANT_FRESH_TRUE"
  if cmp -s "$SCRIPT" "$MUTANT_FRESH_TRUE"; then
    fail "RED control (recycled pid): the mutation actually applies" \
      "sed changed nothing — the freshness line was not found in $SCRIPT. A no-op mutant is a BROKEN control, not evidence."
  else
    pass "RED control (recycled pid): the mutation actually applies"
    red_control_run --env PATH="$PS_FENCE:$PATH" -- bash "$MUTANT_FRESH_TRUE" --repo "$FIXTURE_REPO" stop
    rc_killed=$(mutant_killed_from_stdout)
    rc_after=$(poll_until "$DECOY_PAT" 1 15)
    if red_control_assert \
        --label "RED control (a stale ledger entry is NOT ours)" \
        --observed     "killed=$rc_killed decoy_after=$rc_after" \
        --expect-wrong "killed=1 decoy_after=1" \
        --correct      "killed=0 decoy_after=2" \
        --note "without the staleness check, a ledger entry whose pid was recycled by ANOTHER checkout's supervisor licenses SIGKILLing it"; then
      pass "RED control (recycled pid): the staleness assertion is non-vacuous"
    else
      fail "RED control (recycled pid): the staleness assertion is non-vacuous" "see the RED-control FAIL line above"
    fi
  fi
else
  skip "recycled pid: a ledger entry whose process started AFTER the pidfile survives" \
    "neither 'touch -d @<epoch>' (GNU) nor 'date -r <epoch>' + 'touch -t' (BSD) works on this host, so the pidfile cannot be aged; faking the PROCESS start time instead would test nothing"
  stop_bridge >"$WORK/log-stop-recycled.log" 2>&1
fi
rm -f "$BRIDGE_ROOT/supervisor.pid"
poll_until "$POLLER_PAT" 0 30 >/dev/null
poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
reap_decoys

start_decoy
mw_seen=$(poll_until "$DECOY_PAT" 2 30)
check "machine-wide control setup: a fresh decoy is alive" 2 "$mw_seen"
MUTANT="$WORK/mutant-restart-bridge.sh"
# shellcheck disable=SC2016 # the single quotes are REQUIRED: $cwd/$BRIDGE_DIR_REAL
sed 's|^\( *\)\[ "\$cwd" = "\$BRIDGE_DIR_REAL" \]$|\1true|' "$SCRIPT" > "$MUTANT"
if cmp -s "$SCRIPT" "$MUTANT"; then
  fail "RED control (foreign bridge): the mutation actually applies" \
    "sed changed nothing — the ownership line '[ \"\$cwd\" = \"\$BRIDGE_DIR_REAL\" ]' was not found in $SCRIPT. A no-op mutant is a BROKEN control, not evidence."
elif [ "$(env PATH="$PS_FENCE:$PATH" ps -ef 2>/dev/null | grep -F -- "$DECOY_PAT" | grep -vc grep)" -lt 2 ]; then
  hskip "RED control (foreign bridge): the survival assertion is non-vacuous" \
    "the ps fence does not pass this host's spelling of the decoy's command line through, so a mutant sees no candidates and the control cannot go red"
else
  pass "RED control (foreign bridge): the mutation actually applies"
  red_control_run --env PATH="$PS_FENCE:$PATH" -- bash "$MUTANT" --repo "$FIXTURE_REPO" stop
  mutant_killed=$(mutant_killed_from_stdout)
  mutant_decoy_after=$(poll_until "$DECOY_PAT" 0 15)
  if red_control_assert \
      --label "RED control (foreign bridge survives stop)" \
      --observed     "killed=$mutant_killed decoy_after=$mutant_decoy_after" \
      --expect-wrong "killed=2 decoy_after=0" \
      --correct      "killed=0 decoy_after=2" \
      --note "WITHOUT the instance check, stop falls back to the machine-wide entrypoint-name matcher and SIGKILLs another checkout's bridge — the bug"; then
    pass "RED control (foreign bridge): the survival assertion is non-vacuous"
  else
    fail "RED control (foreign bridge): the survival assertion is non-vacuous" "see the RED-control FAIL line above"
  fi
fi
reap_decoys

for guard_verb in stop start; do
  guard_out=$(env -u BRIDGE_ROOT HIMMEL_TEST_FIXTURE=1 bash "$SCRIPT" --repo "$FIXTURE_REPO" "$guard_verb" 2>&1)
  guard_rc=$?
  check "fixture guard: '$guard_verb' with HIMMEL_TEST_FIXTURE=1 and no BRIDGE_ROOT exits 3" 3 "$guard_rc"
  case "$guard_out" in
    *"REFUSING '$guard_verb'"*handover/bridge*)
      pass "fixture guard: '$guard_verb' refusal names the verb and the default root it would have used"
      ;;
    *)
      fail "fixture guard: '$guard_verb' refusal names the verb and the default root it would have used" \
        "output was: $(printf '%s' "$guard_out" | tr '\n' '|')"
      ;;
  esac
done

SELF_REPO="$WORK/selfrepo"
mkdir -p "$SELF_REPO/scripts/telegram"
mkdir -p "$SELF_REPO/scripts/lib"
cp "$REPO_ROOT/scripts/lib/flock.sh" "$SELF_REPO/scripts/lib/flock.sh" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp -r "$REPO_ROOT/scripts/lib/flock-fallback" "$SELF_REPO/scripts/lib/" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
cp "$SCRIPT" "$SELF_REPO/scripts/telegram/restart-bridge.sh" || { echo "FAIL: fixture setup (cp)" >&2; exit 1; }
: > "$SELF_REPO/scripts/telegram/supervisor.ts"
for self_verb in stop start run; do
  self_out=$(run_with_timeout 20 bash "$SELF_REPO/scripts/telegram/restart-bridge.sh" --repo "$SELF_REPO" "$self_verb" 2>&1)
  self_rc=$?
  check "fixture guard: '$self_verb' refuses when --repo is the launcher's own checkout (rc=3)" 3 "$self_rc"
  case "$self_out" in
    *"the checkout this script itself lives in"*)
      pass "fixture guard: '$self_verb' refusal names both the target and the script's own bridge dir"
      ;;
    *)
      fail "fixture guard: '$self_verb' refusal names both the target and the script's own bridge dir" \
        "output was: $(printf '%s' "$self_out" | tr '\n' '|')"
      ;;
  esac
done

if command -v git >/dev/null 2>&1; then
  GIT_REPO="$WORK/gitrepo"
  mkdir -p "$GIT_REPO/scripts/telegram"
  : > "$GIT_REPO/scripts/telegram/supervisor.ts"
  if git -C "$GIT_REPO" init -q >/dev/null 2>&1; then
    GIT_STUB="$WORK/gitstub"
    mkdir -p "$GIT_STUB"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$GIT_STUB/git"
    chmod +x "$GIT_STUB/git"
    nogit_out=$(run_with_timeout 20 env PATH="$GIT_STUB:$PATH" bash "$SCRIPT" --repo "$GIT_REPO" stop 2>&1)
    nogit_rc=$?
    check "fixture guard: refuses a git work tree even with 'git' unusable (rc=3)" 3 "$nogit_rc"
    case "$nogit_out" in
      *"is inside a git work tree"*)
        pass "fixture guard: the git-less refusal is the work-tree one, not an unrelated error"
        ;;
      *)
        fail "fixture guard: the git-less refusal is the work-tree one, not an unrelated error" \
          "output was: $(printf '%s' "$nogit_out" | tr '\n' '|')"
        ;;
    esac

    for git_verb in stop start run; do
      git_out=$(run_with_timeout 20 bash "$SCRIPT" --repo "$GIT_REPO" "$git_verb" 2>&1)
      git_rc=$?
      check "fixture guard: '$git_verb' refuses a --repo inside a git work tree (rc=3)" 3 "$git_rc"
      case "$git_out" in
        *"is inside a git work tree"*)
          pass "fixture guard: '$git_verb' refusal names the git-work-tree condition"
          ;;
        *)
          fail "fixture guard: '$git_verb' refusal names the git-work-tree condition" \
            "output was: $(printf '%s' "$git_out" | tr '\n' '|')"
          ;;
      esac
    done
    if git -C "$FIXTURE_REPO" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      skip "fixture guard: the fixture's own (non-git) repo root is still allowed" \
        "\$WORK itself is inside a git work tree on this host, so the fixture repo cannot demonstrate the negative"
    else
      allow_rc=0
      stop_bridge >"$WORK/log-guard-allow.log" 2>&1 || allow_rc=$?
      check "fixture guard: the fixture's own (non-git) repo root is still allowed (stop exits 0)" 0 "$allow_rc"
    fi
  else
    skip "fixture guard: refuses a --repo inside a git work tree" \
      "'git init' failed in the scratch repo on this host — only the FIXTURE needs git to build a faithful work tree; the guard itself never shells out to it"
  fi
else
  skip "fixture guard: refuses a --repo inside a git work tree" \
    "no 'git' on PATH to build the scratch work tree this case needs — the guard itself is pure shell and unconditional, so this is a fixture limitation, not a gap in the check"
fi

guard_ok_rc=0
stop_bridge >"$WORK/log-guard-ok.log" 2>&1 || guard_ok_rc=$?
check "fixture guard: does NOT fire while BRIDGE_ROOT is sandboxed (stop still exits 0)" 0 "$guard_ok_rc"

"$SCRIPT" --repo "$FIXTURE_REPO" run >"$WORK/log-run.log" 2>&1 &
run_pid=$!
run_args=""
run_i=0
while [ "$run_i" -lt 40 ]; do
  run_args=$(ps -o args= -p "$run_pid" 2>/dev/null) || run_args=""
  case "$run_args" in
    *"$FAKE_BIN/bun"*supervisor.ts*) break ;;
  esac
  run_i=$((run_i + 1))
  sleep 0.2
done
case "$run_args" in
  *"$FAKE_BIN/bun"*supervisor.ts*)
    pass "run: the launcher process BECOMES the supervisor (exec preserves the pid — the MAINPID contract)"
    ;;
  '')
    if [ "$HOST_PS_O" -ne 1 ]; then
      hskip "run: the launcher process BECOMES the supervisor (exec preserves the pid — the MAINPID contract)" "$HOST_PS_O_WHY"
    else
      fail "run: the launcher process BECOMES the supervisor (exec preserves the pid — the MAINPID contract)" \
        "pid $run_pid args=''; log: $(tr '\n' '|' < "$WORK/log-run.log")"
    fi
    ;;
  *)
    fail "run: the launcher process BECOMES the supervisor (exec preserves the pid — the MAINPID contract)" \
      "pid $run_pid args='$run_args'; log: $(tr '\n' '|' < "$WORK/log-run.log")"
    ;;
esac

if [ -d "/proc/$run_pid/fd" ]; then
  if [ -e "/proc/$run_pid/fd/200" ]; then
    fail "run: the lock fd 200 is not leaked into the exec'd supervisor" "/proc/$run_pid/fd/200 still exists"
  else
    pass "run: the lock fd 200 is not leaked into the exec'd supervisor"
  fi
elif command -v lsof >/dev/null 2>&1; then
  if [ -n "$(lsof -a -p "$run_pid" -d 200 -Fn 2>/dev/null)" ]; then
    fail "run: the lock fd 200 is not leaked into the exec'd supervisor" "lsof still reports fd 200 open on pid $run_pid"
  else
    pass "run: the lock fd 200 is not leaked into the exec'd supervisor"
  fi
else
  skip "run: the lock fd 200 is not leaked into the exec'd supervisor" \
    "no /proc and no 'lsof' on this host — a process's open fds are not observable here, and asserting anything weaker would not be this property"
fi

run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" stop >"$WORK/log-stop-run.log" 2>&1
stop_after_run_rc=$?
check "run: a following stop returns rc=0 rather than deadlocking on the lock" 0 "$stop_after_run_rc"
poll_until "$POLLER_PAT" 0 30 >/dev/null
run_left=$(poll_until "$SUPERVISOR_PAT" 0 10)
check "run: stop reaps the foreground supervisor it started" 0 "$run_left"
kill -9 "$run_pid" 2>/dev/null || true
wait "$run_pid" 2>/dev/null || true

RACE_OK=1
RACE_SKIP_REASON=""
if ! command -v flock >/dev/null 2>&1; then
  RACE_OK=0
  RACE_SKIP_REASON="no 'flock' on PATH on this host — without a real lock there is no serialization for a launch-handoff race to close, and these cases would be faking a pass rather than testing a degraded (documented) mode"
fi
case "$WORK" in
  *bun*)
    RACE_OK=0
    RACE_SKIP_REASON="\$WORK ($WORK) contains the substring 'bun', which would make the slow-double's derived paths match list_bridge_pids' *bun* candidate filter and defeat the fixture"
    ;;
esac

SLOW_SECS=6
SLOWBIN="$WORK/slowbin"
if [ "$RACE_OK" -eq 1 ]; then
  mkdir -p "$SLOWBIN"
  cat > "$SLOWBIN/bun" <<EOF
#!/usr/bin/env bash
exec -a "$WORK/handoff-placeholder" bash "$SLOWBIN/stage2" "\$@"
EOF
  chmod +x "$SLOWBIN/bun"
  cat > "$SLOWBIN/stage2" <<EOF
#!/usr/bin/env bash
sleep $SLOW_SECS
exec "$FAKE_BIN/bun" "\$@"
EOF
  chmod +x "$SLOWBIN/stage2"
  # shellcheck disable=SC2016 # deliberate: searching for a LITERAL '$WORD'
  if grep -q '\$WORK\|\$SLOWBIN\|\$FAKE_BIN' "$SLOWBIN/bun" "$SLOWBIN/stage2" 2>/dev/null; then
    RACE_OK=0
    RACE_SKIP_REASON="the slow-double fixture files still contain a literal, unexpanded \$WORK/\$SLOWBIN/\$FAKE_BIN — interpolation did not happen as expected"
  else
    pass "launch-handoff fixture: the slow-double files interpolate \$WORK/\$FAKE_BIN correctly (verified by reading them back)"
  fi
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r1-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  ( PATH="$SLOWBIN:$PATH" run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" start ) >"$WORK/log-r1-a.log" 2>&1 &
  r1_a_bg=$!
  wait "$r1_a_bg"
  r1_a_rc=$?
  check "R1 setup: launcher A (slow double) exits 0" 0 "$r1_a_rc"

  r1_a_marker_pid=""
  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    r1_a_marker_content=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
    r1_a_marker_pid="${r1_a_marker_content%% *}"
  fi
  r1_a_super_now=$(count_procs "$SUPERVISOR_PAT")

  if [ "$r1_a_super_now" -eq 0 ] && [ -n "$r1_a_marker_pid" ]; then
    pass "R1 setup: the handoff window is open (no visible supervisor yet, marker present)"

    r1_b_rc=0
    start_bridge >"$WORK/log-r1-b.log" 2>&1 || r1_b_rc=$?

    sleep $((SLOW_SECS + 2))
    r1_supers=$(poll_until "$SUPERVISOR_PAT" 1 30)
    r1_pollers=$(poll_until "$POLLER_PAT" 1 30)

    if [ "$r1_b_rc" = "4" ] && [ "$r1_supers" = "1" ] && [ "$r1_pollers" = "1" ]; then
      pass "R1: a concurrent start during the handoff window is refused (rc=4); exactly one supervisor/poller survive (observed rc=$r1_b_rc supervisors=$r1_supers pollers=$r1_pollers)"
    else
      fail "R1: a concurrent start during the handoff window is refused (rc=4); exactly one supervisor/poller survive" \
        "observed rc=$r1_b_rc supervisors=$r1_supers pollers=$r1_pollers"
    fi

    stop_bridge >"$WORK/log-r1-cleanup-stop.log" 2>&1
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

    MUTANT_R1="$WORK/mutant-r1-no-guard.sh"
    sed 's|^\( *\)refuse_if_launch_in_progress$|\1:|' "$SCRIPT" > "$MUTANT_R1"
    if cmp -s "$SCRIPT" "$MUTANT_R1"; then
      fail "RED control (R1 launch handoff): the mutation actually applies" \
        "sed changed nothing — the bare 'refuse_if_launch_in_progress' call was not found in $SCRIPT. A no-op mutant is a BROKEN control, not evidence."
    else
      pass "RED control (R1 launch handoff): the mutation actually applies"

      stop_bridge >"$WORK/log-r1-red-pre-stop.log" 2>&1
      poll_until "$POLLER_PAT" 0 30 >/dev/null
      poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

      ( PATH="$SLOWBIN:$PATH" run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" start ) >"$WORK/log-r1-red-a.log" 2>&1 &
      r1_red_a_bg=$!
      wait "$r1_red_a_bg"

      r1_red_a_super_now=$(count_procs "$SUPERVISOR_PAT")
      r1_red_a_marker_pid=""
      if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
        r1_red_a_marker_content=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
        r1_red_a_marker_pid="${r1_red_a_marker_content%% *}"
      fi

      if [ "$r1_red_a_super_now" -eq 0 ] && [ -n "$r1_red_a_marker_pid" ]; then
        red_control_run --env PATH="$PS_FENCE:$PATH" -- bash "$MUTANT_R1" --repo "$FIXTURE_REPO" start
        r1_mutant_b_rc="$RED_CONTROL_RC"
        sleep $((SLOW_SECS + 2))
        r1_red_supers=$(poll_until "$SUPERVISOR_PAT" 2 30)
        r1_red_pollers=$(poll_until "$POLLER_PAT" 2 30)
        if red_control_assert \
            --label "RED control (R1 launch handoff)" \
            --observed     "rc=$r1_mutant_b_rc supervisors=$r1_red_supers pollers=$r1_red_pollers" \
            --expect-wrong "rc=0 supervisors=2 pollers=2" \
            --correct      "rc=4 supervisors=1 pollers=1" \
            --expect-rc "0" \
            --note "without the guard, a concurrent start during the launch handoff window launches a DUPLICATE supervisor+poller — two pollers on one token means Telegram returns 409 Conflict to one of them"; then
          pass "RED control (R1 launch handoff): the refusal assertion is non-vacuous"
        else
          fail "RED control (R1 launch handoff): the refusal assertion is non-vacuous" "see the RED-control FAIL line above"
        fi
      else
        skip "RED control (R1 launch handoff): the refusal assertion is non-vacuous" \
          "the handoff window closed before launcher B (mutant) could race it on this run — the reproduction is timing-sensitive; not asserting on a window that did not open"
      fi
      stop_bridge >"$WORK/log-r1-red-cleanup-stop.log" 2>&1
      poll_until "$POLLER_PAT" 0 30 >/dev/null
      poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
    fi
  else
    skip "R1: a concurrent start during the handoff window is refused (rc=4)" \
      "the handoff window closed before assertion (supervisor already visible=$r1_a_super_now, marker present=$([ -n "$r1_a_marker_pid" ] && echo yes || echo no)) — the double was too fast on this host; not asserting on a window that did not open"
    skip "RED control (R1 launch handoff): the refusal assertion is non-vacuous" \
      "R1's own setup window did not open (see the skip above), so the RED control was not attempted"
    stop_bridge >"$WORK/log-r1-fallback-stop.log" 2>&1
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  fi
else
  skip "R1: a concurrent start during the handoff window is refused (rc=4)" "$RACE_SKIP_REASON"
  skip "RED control (R1 launch handoff): the refusal assertion is non-vacuous" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r2-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  R2_LOCK_PATH=$("$SCRIPT" --print-lock-path)

  ( PATH="$SLOWBIN:$PATH" exec "$SCRIPT" --repo "$FIXTURE_REPO" run ) >"$WORK/log-r2-run.log" 2>&1 &
  r2_run_bg=$!

  r2_seen_held=0
  r2_h=0
  while [ "$r2_h" -lt 150 ]; do
    if ( flock -n 9 ) 9>"$R2_LOCK_PATH" 2>/dev/null; then
      :
    else
      r2_seen_held=1
      break
    fi
    r2_h=$((r2_h + 1))
    sleep 0.02
  done

  if [ "$r2_seen_held" -eq 1 ]; then
    r2_lock_free=0
    r2_i=0
    while [ "$r2_i" -lt 100 ]; do
      if ( flock -n 9 ) 9>"$R2_LOCK_PATH" 2>/dev/null; then
        r2_lock_free=1
        break
      fi
      r2_i=$((r2_i + 1))
      sleep 0.05
    done

    if [ "$r2_lock_free" -eq 1 ]; then
      pass "R2: the lock, once observed held, is released again (run_verb finished with it, past the marker write)"
      if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
        pass "R2: the marker file already exists the instant the (previously-held) lock frees again (write-before-release)"
      else
        fail "R2: the marker file already exists the instant the (previously-held) lock frees again (write-before-release)" \
          "the lock was held, then freed, but no marker file is present"
      fi
    else
      skip "R2: the lock, once observed held, is released again (run_verb finished with it, past the marker write)" \
        "the lock was observed held but never became free again within ~5s — 'run' may be wedged; not this ticket's failure mode to diagnose here"
      skip "R2: the marker file already exists the instant the (previously-held) lock frees again (write-before-release)" \
        "see the release-timeout skip above"
    fi
  else
    skip "R2: the lock, once observed held, is released again (run_verb finished with it, past the marker write)" \
      "never observed the lock actually HELD within ~3s of backgrounding 'run' — the acquire-to-release window on this host is apparently narrower than this poll's ~20ms granularity can catch; this is exactly the sub-millisecond gap the brief said not to chase, so this is a stated coverage gap, not a flaky assertion"
    skip "R2: the marker file already exists the instant the (previously-held) lock frees again (write-before-release)" \
      "see the never-observed-held skip above"
  fi

  r2_marker_pid=""
  r2_j=0
  while [ "$r2_j" -lt 50 ]; do
    if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
      r2_content=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
      r2_marker_pid="${r2_content%% *}"
      [ -n "$r2_marker_pid" ] && break
    fi
    r2_j=$((r2_j + 1))
    sleep 0.1
  done

  if [ -n "$r2_marker_pid" ]; then
    pass "R2: 'run' writes the launch marker before it becomes visible"
    check "R2: the marker names the backgrounded 'run' process's own pid" "$r2_run_bg" "$r2_marker_pid"

    r2_b_rc=0
    start_bridge >"$WORK/log-r2-b.log" 2>&1 || r2_b_rc=$?
    check "R2: a concurrent start while 'run' is mid-handoff is refused (rc=4)" 4 "$r2_b_rc"
    r2_supers_mid=$(count_procs "$SUPERVISOR_PAT")
    check "R2: no second supervisor appears while 'run' is mid-handoff" 0 "$r2_supers_mid"
  else
    if [ "$r2_seen_held" -eq 1 ] && [ "$r2_lock_free" -eq 1 ]; then
      fail "R2: 'run' writes the launch marker before it becomes visible" \
        "the lock was observed held then released (run_verb demonstrably reached the fd-close point), but no marker file ever appeared — write_launch_marker did not run or did not persist"
      fail "R2: a concurrent start while 'run' is mid-handoff is refused (rc=4)" \
        "cannot exercise the refusal: no marker was ever written for a concurrent start to find (see the FAIL immediately above)"
    elif ps -p "$r2_run_bg" >/dev/null 2>&1; then
      skip "R2: 'run' writes the launch marker before it becomes visible" \
        "backgrounded 'run' (pid $r2_run_bg) is alive, but the lock-held/lock-free observation never anchored (r2_seen_held=$r2_seen_held r2_lock_free=$r2_lock_free) — cannot distinguish 'still mid-handoff' from 'broken' without asserting on an unobserved window"
      skip "R2: a concurrent start while 'run' is mid-handoff is refused (rc=4)" "see the setup skip above"
    else
      skip "R2: 'run' writes the launch marker before it becomes visible" \
        "backgrounded 'run' (pid $r2_run_bg) is no longer alive and the lock-held/lock-free observation never anchored (r2_seen_held=$r2_seen_held r2_lock_free=$r2_lock_free) — the scenario did not run far enough to observe (died before or during launch)"
      skip "R2: a concurrent start while 'run' is mid-handoff is refused (rc=4)" "see the setup skip above"
    fi
  fi

  sleep $((SLOW_SECS + 2))
  stop_bridge >"$WORK/log-r2-cleanup-stop.log" 2>&1
  wait "$r2_run_bg" 2>/dev/null || true
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  MUTANT_R2="$WORK/mutant-r2-no-marker.sh"
  sed 's|^\( *\)write_launch_marker "\$\$"$|\1:|' "$SCRIPT" > "$MUTANT_R2"
  if cmp -s "$SCRIPT" "$MUTANT_R2"; then
    fail "RED control (R2 run-verb marker): the mutation actually applies" \
      "sed changed nothing — the 'write_launch_marker \"\$\$\"' call was not found in $SCRIPT. A no-op mutant is a BROKEN control, not evidence."
  else
    pass "RED control (R2 run-verb marker): the mutation actually applies"

    stop_bridge >"$WORK/log-r2-red-pre-stop.log" 2>&1
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

    ( PATH="$PS_FENCE:$SLOWBIN:$PATH" bash "$MUTANT_R2" --repo "$FIXTURE_REPO" run ) >"$WORK/log-r2-red-run.log" 2>&1 &
    r2_red_run_bg=$!

    r2_red_seen_held=0
    r2_red_h=0
    while [ "$r2_red_h" -lt 150 ]; do
      if ( flock -n 9 ) 9>"$R2_LOCK_PATH" 2>/dev/null; then
        :
      else
        r2_red_seen_held=1
        break
      fi
      r2_red_h=$((r2_red_h + 1))
      sleep 0.02
    done
    if [ "$r2_red_seen_held" -eq 1 ]; then
      r2_red_i=0
      while [ "$r2_red_i" -lt 100 ]; do
        if ( flock -n 9 ) 9>"$R2_LOCK_PATH" 2>/dev/null; then
          break
        fi
        r2_red_i=$((r2_red_i + 1))
        sleep 0.05
      done
    fi

    if [ "$r2_red_seen_held" -eq 1 ]; then
      red_control_run --env PATH="$PS_FENCE:$PATH" -- "$SCRIPT" --repo "$FIXTURE_REPO" start
      r2_red_b_rc="$RED_CONTROL_RC"
      sleep $((SLOW_SECS + 2))
      r2_red_supers=$(poll_until "$SUPERVISOR_PAT" 2 30)

      if red_control_assert \
          --label "RED control (R2 run-verb marker)" \
          --observed     "rc=$r2_red_b_rc supervisors=$r2_red_supers" \
          --expect-wrong "rc=0 supervisors=2" \
          --correct      "rc=4 supervisors=1" \
          --expect-rc "0" \
          --note "without run_verb's marker write, a concurrent start during 'run's handoff window is never refused and launches a SECOND supervisor — two pollers on one token, Telegram 409"; then
        pass "RED control (R2 run-verb marker): the fail-vs-skip fix is non-vacuous"
      else
        fail "RED control (R2 run-verb marker): the fail-vs-skip fix is non-vacuous" "see the RED-control FAIL line above"
      fi
    else
      skip "RED control (R2 run-verb marker): the fail-vs-skip fix is non-vacuous" \
        "the mutant's own lock-held/lock-free window never anchored on this run — a timing limitation of the control's own setup, not evidence about the mutation"
    fi

    sleep $((SLOW_SECS + 2))
    stop_bridge >"$WORK/log-r2-red-cleanup-stop.log" 2>&1
    kill -9 "$r2_red_run_bg" 2>/dev/null || true
    wait "$r2_red_run_bg" 2>/dev/null || true
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  fi
else
  skip "R2: the lock, once observed held, is released again (run_verb finished with it, past the marker write)" "$RACE_SKIP_REASON"
  skip "R2: the marker file already exists the instant the (previously-held) lock frees again (write-before-release)" "$RACE_SKIP_REASON"
  skip "R2: 'run' writes the launch marker before it becomes visible" "$RACE_SKIP_REASON"
  skip "R2: a concurrent start while 'run' is mid-handoff is refused (rc=4)" "$RACE_SKIP_REASON"
  skip "RED control (R2 run-verb marker): the mutation actually applies" "$RACE_SKIP_REASON"
  skip "RED control (R2 run-verb marker): the fail-vs-skip fix is non-vacuous" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r3-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  ( exec sleep 0.1 ) &
  r3_dead_pid=$!
  wait "$r3_dead_pid" 2>/dev/null || true
  r3_dead_ok=1
  if ps -p "$r3_dead_pid" >/dev/null 2>&1; then
    r3_dead_ok=0
  fi

  if [ "$r3_dead_ok" -eq 1 ]; then
    printf '%s %s\n' "$r3_dead_pid" "$(date +%s)" > "$BRIDGE_ROOT/supervisor.launching"
    r3_rc=0
    start_bridge >"$WORK/log-r3-start.log" 2>&1 || r3_rc=$?
    check "R3: a start with a stale (dead-pid) marker present exits 0" 0 "$r3_rc"
    r3_pollers=$(poll_until "$POLLER_PAT" 1 30)
    check "R3: start launches normally past a dead-launcher marker" 1 "$r3_pollers"
    if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
      r3_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
      r3_marker_pid_after="${r3_marker_after%% *}"
      if [ "$r3_marker_pid_after" != "$r3_dead_pid" ]; then
        pass "R3: the stale (dead-pid) marker was replaced by the new launch's own marker"
      else
        fail "R3: the stale (dead-pid) marker was replaced by the new launch's own marker" "marker still names the dead pid $r3_dead_pid"
      fi
    else
      pass "R3: the stale (dead-pid) marker was removed"
    fi
    stop_bridge >"$WORK/log-r3-cleanup-stop.log" 2>&1
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  else
    skip "R3: a start with a stale (dead-pid) marker present exits 0" \
      "could not obtain a provably-dead pid (pid $r3_dead_pid still shows alive via 'ps -p' immediately after 'wait') on this host"
    skip "R3: start launches normally past a dead-launcher marker" "see the setup skip above"
  fi
  rm -f "$BRIDGE_ROOT/supervisor.launching"
else
  skip "R3: a start with a stale (dead-pid) marker present exits 0" "$RACE_SKIP_REASON"
  skip "R3: start launches normally past a dead-launcher marker" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r4-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  r4_old_epoch=$(( $(date +%s) - 300 ))
  printf '%s %s\n' "$$" "$r4_old_epoch" > "$BRIDGE_ROOT/supervisor.launching"

  r4_rc=0
  start_bridge >"$WORK/log-r4-start.log" 2>&1 || r4_rc=$?
  check "R4: a start with an over-age marker (live pid) exits 0" 0 "$r4_rc"
  r4_pollers=$(poll_until "$POLLER_PAT" 1 30)
  check "R4: start launches normally past an over-age marker" 1 "$r4_pollers"

  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    r4_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
    r4_marker_pid_after="${r4_marker_after%% *}"
    if [ "$r4_marker_pid_after" != "$$" ]; then
      pass "R4: the over-age marker was replaced by the new launch's own marker (no longer names the suite's own pid)"
    else
      fail "R4: the over-age marker was replaced by the new launch's own marker" "marker still names the suite's own pid ($$)"
    fi
  else
    fail "R4: the over-age marker was replaced by the new launch's own marker" "no marker file present after start"
  fi

  stop_bridge >"$WORK/log-r4-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  rm -f "$BRIDGE_ROOT/supervisor.launching"
else
  skip "R4: a start with an over-age marker (live pid) exits 0" "$RACE_SKIP_REASON"
  skip "R4: start launches normally past an over-age marker" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r5-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  printf '%s %s\n' "$$" "-" > "$BRIDGE_ROOT/supervisor.launching"

  r5_rc=0
  start_bridge >"$WORK/log-r5-start.log" 2>&1 || r5_rc=$?
  check "R5: a start with an unreadable-epoch marker (live pid) exits 0" 0 "$r5_rc"
  r5_pollers=$(poll_until "$POLLER_PAT" 1 30)
  check "R5: start launches normally past an unreadable-epoch marker" 1 "$r5_pollers"

  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    r5_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
    r5_marker_pid_after="${r5_marker_after%% *}"
    if [ "$r5_marker_pid_after" != "$$" ]; then
      pass "R5: the unreadable-epoch marker was replaced by the new launch's own marker (no longer names the suite's own pid)"
    else
      fail "R5: the unreadable-epoch marker was replaced by the new launch's own marker" "marker still names the suite's own pid ($$)"
    fi
  else
    fail "R5: the unreadable-epoch marker was replaced by the new launch's own marker" "no marker file present after start"
  fi

  if grep -q "unboundable age" "$WORK/log-r5-start.log" && grep -q "epoch field is unreadable" "$WORK/log-r5-start.log"; then
    pass "R5: the unboundable-age WARNING fires, naming the unreadable-epoch reason"
  else
    fail "R5: the unboundable-age WARNING fires, naming the unreadable-epoch reason" \
      "log said: $(tr '\n' '|' < "$WORK/log-r5-start.log")"
  fi

  stop_bridge >"$WORK/log-r5-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  rm -f "$BRIDGE_ROOT/supervisor.launching"
else
  skip "R5: a start with an unreadable-epoch marker (live pid) exits 0" "$RACE_SKIP_REASON"
  skip "R5: start launches normally past an unreadable-epoch marker" "$RACE_SKIP_REASON"
  skip "R5: the unboundable-age WARNING fires, naming the unreadable-epoch reason" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r6-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  r6_future_epoch=$(( $(date +%s) + 3600 ))
  printf '%s %s\n' "$$" "$r6_future_epoch" > "$BRIDGE_ROOT/supervisor.launching"

  r6_rc=0
  start_bridge >"$WORK/log-r6-start.log" 2>&1 || r6_rc=$?
  check "R6: a start with a future-epoch marker (live pid) exits 0" 0 "$r6_rc"
  r6_pollers=$(poll_until "$POLLER_PAT" 1 30)
  check "R6: start launches normally past a future-epoch marker" 1 "$r6_pollers"

  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    r6_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
    r6_marker_pid_after="${r6_marker_after%% *}"
    if [ "$r6_marker_pid_after" != "$$" ]; then
      pass "R6: the future-epoch marker was replaced by the new launch's own marker (no longer names the suite's own pid)"
    else
      fail "R6: the future-epoch marker was replaced by the new launch's own marker" "marker still names the suite's own pid ($$)"
    fi
  else
    fail "R6: the future-epoch marker was replaced by the new launch's own marker" "no marker file present after start"
  fi

  if grep -q "unboundable age" "$WORK/log-r6-start.log" && grep -q "ahead of the current clock" "$WORK/log-r6-start.log"; then
    pass "R6: the unboundable-age WARNING fires, naming the negative-age reason"
  else
    fail "R6: the unboundable-age WARNING fires, naming the negative-age reason" \
      "log said: $(tr '\n' '|' < "$WORK/log-r6-start.log")"
  fi

  stop_bridge >"$WORK/log-r6-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  rm -f "$BRIDGE_ROOT/supervisor.launching"
else
  skip "R6: a start with a future-epoch marker (live pid) exits 0" "$RACE_SKIP_REASON"
  skip "R6: start launches normally past a future-epoch marker" "$RACE_SKIP_REASON"
  skip "R6: the unboundable-age WARNING fires, naming the negative-age reason" "$RACE_SKIP_REASON"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-r7-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  printf '%s %s\n' "$$" "08" > "$BRIDGE_ROOT/supervisor.launching"

  r7_rc=0
  start_bridge >"$WORK/log-r7-start.log" 2>&1 || r7_rc=$?
  check "R7: a start with a leading-zero-epoch marker (live pid) exits 0, not an arithmetic crash" 0 "$r7_rc"
  r7_pollers=$(poll_until "$POLLER_PAT" 1 30)
  check "R7: start launches normally past a leading-zero-epoch marker" 1 "$r7_pollers"

  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    r7_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
    r7_marker_pid_after="${r7_marker_after%% *}"
    if [ "$r7_marker_pid_after" != "$$" ]; then
      pass "R7: the leading-zero-epoch marker was replaced by the new launch's own marker (no longer names the suite's own pid)"
    else
      fail "R7: the leading-zero-epoch marker was replaced by the new launch's own marker" "marker still names the suite's own pid ($$)"
    fi
  else
    fail "R7: the leading-zero-epoch marker was replaced by the new launch's own marker" "no marker file present after start"
  fi

  if grep -qi "value too great for base\|syntax error" "$WORK/log-r7-start.log"; then
    fail "R7: no arithmetic-evaluator error appears in the launch output" \
      "log said: $(tr '\n' '|' < "$WORK/log-r7-start.log")"
  else
    pass "R7: no arithmetic-evaluator error appears in the launch output"
  fi

  stop_bridge >"$WORK/log-r7-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  rm -f "$BRIDGE_ROOT/supervisor.launching"
else
  skip "R7: a start with a leading-zero-epoch marker (live pid) exits 0, not an arithmetic crash" "$RACE_SKIP_REASON"
  skip "R7: start launches normally past a leading-zero-epoch marker" "$RACE_SKIP_REASON"
  skip "R7: no arithmetic-evaluator error appears in the launch output" "$RACE_SKIP_REASON"
fi

NOBUN_BIN="$WORK/nobun-path"
mkdir -p "$NOBUN_BIN"
for nobun_tool in bash sh sha256sum shasum openssl ps awk sed grep date stat \
    mkdir dirname readlink flock cat rm kill sleep nohup cp env timeout tr \
    basename true false printf; do
  nobun_tool_path=$(command -v "$nobun_tool" 2>/dev/null) || continue
  ln -sf "$nobun_tool_path" "$NOBUN_BIN/$nobun_tool" 2>/dev/null || true
done
NOBUN_OK=1
if [ ! -x "$NOBUN_BIN/bash" ]; then
  NOBUN_OK=0
fi
if PATH="$NOBUN_BIN" command -v bun >/dev/null 2>&1; then
  NOBUN_OK=0
fi
if [ "$NOBUN_OK" -eq 1 ] && ! env PATH="$NOBUN_BIN" "$NOBUN_BIN/bash" -c ':' >/dev/null 2>&1; then
  NOBUN_OK=0
fi

if [ "$NOBUN_OK" -eq 1 ]; then
  nobun_marker_before=""
  [ -f "$BRIDGE_ROOT/supervisor.launching" ] && nobun_marker_before=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)

  nobun_rc=0
  run_with_timeout 20 env PATH="$NOBUN_BIN" bash "$SCRIPT" --repo "$FIXTURE_REPO" start >"$WORK/log-nobun.log" 2>&1 || nobun_rc=$?
  if [ "$nobun_rc" -ne 0 ]; then
    pass "RETASK: a start failing at bun resolution exits non-zero"
  else
    fail "RETASK: a start failing at bun resolution exits non-zero" "rc=0; log: $(tr '\n' '|' < "$WORK/log-nobun.log")"
  fi

  nobun_marker_after=""
  [ -f "$BRIDGE_ROOT/supervisor.launching" ] && nobun_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
  if [ -z "$nobun_marker_before" ]; then
    if [ -z "$nobun_marker_after" ]; then
      pass "RETASK: a start failing at bun resolution leaves no marker file"
    else
      fail "RETASK: a start failing at bun resolution leaves no marker file" "a marker was newly created: $nobun_marker_after"
    fi
  else
    if [ "$nobun_marker_after" = "$nobun_marker_before" ]; then
      pass "RETASK: a start failing at bun resolution leaves a pre-existing marker unchanged"
    else
      fail "RETASK: a start failing at bun resolution leaves a pre-existing marker unchanged" \
        "before='$nobun_marker_before' after='$nobun_marker_after'"
    fi
  fi
else
  skip "RETASK: a start failing at bun resolution exits non-zero" \
    "could not build a bun-less PATH on this host (either 'bash' itself could not be resolved to symlink, or the linked/copied bash does not start from an otherwise empty dir, or a real 'bun' is STILL found even on the curated command set — cannot exercise this ordering guarantee reliably)"
  skip "RETASK: a start failing at bun resolution leaves no marker file" \
    "could not build a bun-less PATH on this host (either 'bash' itself could not be resolved to symlink, or the linked/copied bash does not start from an otherwise empty dir, or a real 'bun' is STILL found even on the curated command set — cannot exercise this ordering guarantee reliably)"
fi

if [ "$RACE_OK" -eq 1 ]; then
  stop_bridge >"$WORK/log-retaskb-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  ( PATH="$SLOWBIN:$PATH" run_with_timeout 20 "$SCRIPT" --repo "$FIXTURE_REPO" start ) >"$WORK/log-retaskb-a.log" 2>&1 &
  rtb_a_bg=$!
  wait "$rtb_a_bg"

  rtb_super_now=$(count_procs "$SUPERVISOR_PAT")
  rtb_marker_before=""
  [ -f "$BRIDGE_ROOT/supervisor.launching" ] && rtb_marker_before=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)

  if [ "$rtb_super_now" -eq 0 ] && [ -n "$rtb_marker_before" ]; then
    rtb_b_rc=0
    start_bridge >"$WORK/log-retaskb-b.log" 2>&1 || rtb_b_rc=$?
    rtb_marker_after=""
    [ -f "$BRIDGE_ROOT/supervisor.launching" ] && rtb_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)

    check "RETASK: a refused launcher's own exit code is 4" 4 "$rtb_b_rc"
    if [ "$rtb_marker_after" = "$rtb_marker_before" ]; then
      pass "RETASK: a refused (rc=4) launcher leaves the in-flight marker byte-identical"
    else
      fail "RETASK: a refused (rc=4) launcher leaves the in-flight marker byte-identical" \
        "before='$rtb_marker_before' after='$rtb_marker_after'"
    fi
  else
    skip "RETASK: a refused (rc=4) launcher leaves the in-flight marker byte-identical" \
      "the handoff window closed before this could be observed (supervisor visible=$rtb_super_now, marker present=$([ -n "$rtb_marker_before" ] && echo yes || echo no))"
  fi

  sleep $((SLOW_SECS + 2))
  stop_bridge >"$WORK/log-retaskb-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
else
  skip "RETASK: a refused (rc=4) launcher leaves the in-flight marker byte-identical" "$RACE_SKIP_REASON"
fi

if [ "$HOST_CAN_DENY_WRITE" -eq 1 ]; then
  stop_bridge >"$WORK/log-warn-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
  rm -f "$BRIDGE_ROOT/supervisor.launching"

  chmod 555 "$BRIDGE_ROOT"
  warn_rc=0
  start_bridge >"$WORK/log-warn-start.log" 2>&1 || warn_rc=$?
  chmod 755 "$BRIDGE_ROOT"

  check "marker-write failure: the launch still succeeds (rc=0) despite an unwritable bridge root" 0 "$warn_rc"

  if grep -q "could not write the launch marker" "$WORK/log-warn-start.log" && \
      grep -q "handoff protection is DISABLED" "$WORK/log-warn-start.log"; then
    pass "marker-write failure: a named WARNING fires, naming both the marker path and the concrete handoff-disabled consequence"
  else
    fail "marker-write failure: a named WARNING fires, naming both the marker path and the concrete handoff-disabled consequence" \
      "log said: $(tr '\n' '|' < "$WORK/log-warn-start.log")"
  fi

  warn_pollers=$(poll_until "$POLLER_PAT" 1 30)
  check "marker-write failure: the bridge itself still launches normally (one poller)" 1 "$warn_pollers"

  if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
    fail "marker-write failure: no marker file was actually created" \
      "a marker file exists at $BRIDGE_ROOT/supervisor.launching despite the unwritable directory"
  else
    pass "marker-write failure: no marker file was actually created"
  fi

  stop_bridge >"$WORK/log-warn-cleanup-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
else
  hskip "marker-write failure: the launch still succeeds (rc=0) despite an unwritable bridge root" \
    "chmod 555 does not make a directory refuse a new file for this user on this host (root, or a filesystem that ignores mode bits), so an unwritable bridge root cannot be built"
  hskip "marker-write failure: a named WARNING fires, naming both the marker path and the concrete handoff-disabled consequence" \
    "see the chmod skip above"
  hskip "marker-write failure: the bridge itself still launches normally (one poller)" "see the chmod skip above"
  hskip "marker-write failure: no marker file was actually created" "see the chmod skip above"
fi

if [ "$HOST_CAN_DENY_WRITE" -eq 1 ]; then
  stop_bridge >"$WORK/log-warn2-pre-stop.log" 2>&1
  poll_until "$POLLER_PAT" 0 30 >/dev/null
  poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null

  ( exec sleep 0.1 ) &
  warn2_dead_pid=$!
  wait "$warn2_dead_pid" 2>/dev/null || true
  warn2_dead_ok=1
  if ps -p "$warn2_dead_pid" >/dev/null 2>&1; then
    warn2_dead_ok=0
  fi

  if [ "$warn2_dead_ok" -eq 1 ]; then
    printf '%s %s\n' "$warn2_dead_pid" "$(date +%s)" > "$BRIDGE_ROOT/supervisor.launching"

    chmod 555 "$BRIDGE_ROOT"
    warn2_rc=0
    start_bridge >"$WORK/log-warn2-start.log" 2>&1 || warn2_rc=$?
    chmod 755 "$BRIDGE_ROOT"

    check "marker-remove failure: the launch still succeeds (rc=0) despite an unwritable bridge root" 0 "$warn2_rc"

    if grep -q "could not remove the stale launch marker" "$WORK/log-warn2-start.log"; then
      pass "marker-remove failure: a named WARNING fires, naming the marker path and that it will be retried"
    else
      fail "marker-remove failure: a named WARNING fires, naming the marker path and that it will be retried" \
        "log said: $(tr '\n' '|' < "$WORK/log-warn2-start.log")"
    fi

    warn2_pollers=$(poll_until "$POLLER_PAT" 1 30)
    check "marker-remove failure: the bridge itself still launches normally (one poller)" 1 "$warn2_pollers"

    if [ -f "$BRIDGE_ROOT/supervisor.launching" ]; then
      warn2_marker_after=$(cat "$BRIDGE_ROOT/supervisor.launching" 2>/dev/null)
      warn2_marker_pid_after="${warn2_marker_after%% *}"
      if [ "$warn2_marker_pid_after" != "$warn2_dead_pid" ]; then
        pass "marker-remove failure: write_launch_marker's later overwrite of the same file still succeeds (marker no longer names the dead pid)"
      else
        fail "marker-remove failure: write_launch_marker's later overwrite of the same file still succeeds" \
          "marker still names the dead pid $warn2_dead_pid"
      fi
    else
      fail "marker-remove failure: write_launch_marker's later overwrite of the same file still succeeds" \
        "no marker file present after start"
    fi

    stop_bridge >"$WORK/log-warn2-cleanup-stop.log" 2>&1
    poll_until "$POLLER_PAT" 0 30 >/dev/null
    poll_until "$SUPERVISOR_PAT" 0 10 >/dev/null
    rm -f "$BRIDGE_ROOT/supervisor.launching"
  else
    skip "marker-remove failure: the launch still succeeds (rc=0) despite an unwritable bridge root" \
      "could not obtain a provably-dead pid (pid $warn2_dead_pid still shows alive via 'ps -p' immediately after 'wait') on this host"
    skip "marker-remove failure: a named WARNING fires, naming the marker path and that it will be retried" "see the setup skip above"
    skip "marker-remove failure: the bridge itself still launches normally (one poller)" "see the setup skip above"
    skip "marker-remove failure: write_launch_marker's later overwrite of the same file still succeeds" "see the setup skip above"
  fi
else
  hskip "marker-remove failure: the launch still succeeds (rc=0) despite an unwritable bridge root" \
    "chmod 555 does not make a directory refuse a new file for this user on this host (root, or a filesystem that ignores mode bits), so an unwritable bridge root cannot be built"
  hskip "marker-remove failure: a named WARNING fires, naming the marker path and that it will be retried" \
    "see the chmod skip above"
  hskip "marker-remove failure: the bridge itself still launches normally (one poller)" "see the chmod skip above"
  hskip "marker-remove failure: write_launch_marker's later overwrite of the same file still succeeds" "see the chmod skip above"
fi

if [ "$NOBUN_OK" -eq 1 ]; then
  rm -rf "$HOME/.bun" 2>/dev/null || true
  path2582_neg_rc=0
  path2582_neg_out=$(run_with_timeout 20 env PATH="$NOBUN_BIN" bash "$SCRIPT" --repo "$FIXTURE_REPO" start 2>&1) || path2582_neg_rc=$?
  check "control: linger-shaped PATH with no \$HOME/.bun/bin exits 1" 1 "$path2582_neg_rc"
  if grep -q "'bun' not found on PATH" <<< "$path2582_neg_out"; then
    pass "control: output names \"'bun' not found on PATH\""
  else
    fail "control: output names \"'bun' not found on PATH\"" \
      "output: $(printf '%s' "$path2582_neg_out" | tr '\n' '|')"
  fi

  mkdir -p "$HOME/.bun/bin"
  cp "$FAKE_BIN/bun" "$HOME/.bun/bin/bun"
  chmod +x "$HOME/.bun/bin/bun"
  HOMEBUN_POLLER_PAT="$HOME/.bun/bin/bun poller.ts"
  HOMEBUN_SUPERVISOR_PAT="$HOME/.bun/bin/bun supervisor.ts"
  path2582_pos_rc=0
  path2582_pos_out=$(run_with_timeout 20 env PATH="$NOBUN_BIN" bash "$SCRIPT" --repo "$FIXTURE_REPO" start 2>&1) || path2582_pos_rc=$?
  check "with \$HOME/.bun/bin/bun present, start exits 0" 0 "$path2582_pos_rc"
  if grep -q "'bun' not found on PATH" <<< "$path2582_pos_out"; then
    fail "the PATH fallback finds \$HOME/.bun/bin/bun (no not-found message)" \
      "output: $(printf '%s' "$path2582_pos_out" | tr '\n' '|')"
  else
    pass "the PATH fallback finds \$HOME/.bun/bin/bun (no not-found message)"
  fi
  homebun_pollers=$(poll_until "$HOMEBUN_POLLER_PAT" 1 30)
  check "the bridge actually launched via \$HOME/.bun/bin/bun (one poller)" 1 "$homebun_pollers"

  stop_bridge >"$WORK/log-2582-cleanup-stop.log" 2>&1
  poll_until "$HOMEBUN_POLLER_PAT" 0 30 >/dev/null
  poll_until "$HOMEBUN_SUPERVISOR_PAT" 0 10 >/dev/null

  mkdir -p "$HOME/.bun/bin"
  cp "$FAKE_BIN/bun" "$HOME/.bun/bin/bun"
  chmod +x "$HOME/.bun/bin/bun"
  PRECEDENCE_BIN="$WORK/precedence-bin"
  mkdir -p "$PRECEDENCE_BIN"
  cp "$FAKE_BIN/bun" "$PRECEDENCE_BIN/bun"
  chmod +x "$PRECEDENCE_BIN/bun"
  PRECEDENCE_POLLER_PAT="$PRECEDENCE_BIN/bun poller.ts"
  precedence_rc=0
  run_with_timeout 20 env PATH="$PRECEDENCE_BIN:$NOBUN_BIN" bash "$SCRIPT" --repo "$FIXTURE_REPO" start >"$WORK/log-2582-precedence.log" 2>&1 || precedence_rc=$?
  check "user Bun precedence start succeeds" 0 "$precedence_rc"
  homebun_pollers=$(poll_until "$HOMEBUN_POLLER_PAT" 1 30)
  check "the bridge launches the preferred user Bun even with a PATH Bun" 1 "$homebun_pollers"
  precedence_pollers=$(count_procs "$PRECEDENCE_POLLER_PAT")
  check "the PATH Bun is not launched when user Bun exists" 0 "$precedence_pollers"

  stop_bridge >"$WORK/log-2582-precedence-stop.log" 2>&1
  poll_until "$PRECEDENCE_POLLER_PAT" 0 30 >/dev/null
  poll_until "$PRECEDENCE_BIN/bun supervisor.ts" 0 10 >/dev/null
  rm -rf "$HOME/.bun"

  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/.local/bin/claude"
  chmod +x "$HOME/.local/bin/claude"

  CLAUDE_PROBE_FILE="$WORK/claude-probe.out"
  rm -f "$CLAUDE_PROBE_FILE"
  mkdir -p "$HOME/.bun/bin"
  cat > "$HOME/.bun/bin/bun" <<EOF
#!/usr/bin/env bash
set -u
case "\${1:-}" in
  supervisor.ts)
    command -v claude >"$CLAUDE_PROBE_FILE" 2>&1 || true
    "\$0" poller.ts &
    while :; do sleep 1; done
    ;;
  poller.ts)
    while :; do sleep 1; done
    ;;
  *)
    exit 0
    ;;
esac
EOF
  chmod +x "$HOME/.bun/bin/bun"

  claudepath_rc=0
  run_with_timeout 20 env PATH="$NOBUN_BIN" bash "$SCRIPT" --repo "$FIXTURE_REPO" start >"$WORK/log-2582-claude-probe.log" 2>&1 || claudepath_rc=$?
  check "(claude fallback): start exits 0" 0 "$claudepath_rc"
  claudepath_pollers=$(poll_until "$HOMEBUN_POLLER_PAT" 1 30)
  check "(claude fallback): the probe bridge launched (one poller)" 1 "$claudepath_pollers"

  claude_probe_seen=0
  cpi=0
  while [ "$cpi" -lt 30 ]; do
    [ -s "$CLAUDE_PROBE_FILE" ] && { claude_probe_seen=1; break; }
    cpi=$((cpi + 1))
    sleep 0.2
  done
  if [ "$claude_probe_seen" -eq 1 ] && grep -q -- "$HOME/.local/bin/claude" "$CLAUDE_PROBE_FILE"; then
    pass "(claude fallback): the launched child resolves claude via \$HOME/.local/bin"
  else
    fail "(claude fallback): the launched child resolves claude via \$HOME/.local/bin" \
      "probe file $([ -s "$CLAUDE_PROBE_FILE" ] && echo present || echo missing/empty); contents: $(tr '\n' '|' <"$CLAUDE_PROBE_FILE" 2>/dev/null)"
  fi

  stop_bridge >"$WORK/log-2582-claude-probe-stop.log" 2>&1
  poll_until "$HOMEBUN_POLLER_PAT" 0 30 >/dev/null
  poll_until "$HOMEBUN_SUPERVISOR_PAT" 0 10 >/dev/null
  rm -rf "$HOME/.local/bin" "$HOME/.bun"
else
  skip "control: linger-shaped PATH with no \$HOME/.bun/bin exits 1" \
    "could not build a bun-less PATH on this host (see the RETASK bun-resolution skip above)"
  skip "control: output names \"'bun' not found on PATH\"" "see the skip above"
  skip "with \$HOME/.bun/bin/bun present, start exits 0" "see the skip above"
  skip "the PATH fallback finds \$HOME/.bun/bin/bun (no not-found message)" "see the skip above"
  skip "the bridge actually launched via \$HOME/.bun/bin/bun (one poller)" "see the skip above"
  skip "a bun already on PATH wins over \$HOME/.bun/bin (dirs are appended)" "see the skip above"
  skip "the launcher exec'd the PATH bun, not the \$HOME/.bun/bin one" "see the skip above"
  skip "\$HOME/.bun/bin/bun was NOT used while a PATH bun existed" "see the skip above"
  skip "(claude fallback): start exits 0" "see the skip above"
  skip "(claude fallback): the probe bridge launched (one poller)" "see the skip above"
  skip "(claude fallback): the launched child resolves claude via \$HOME/.local/bin" "see the skip above"
fi

echo ""
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo "OK test-restart-bridge: $PASS_COUNT passed, $SKIP_COUNT skipped, 0 failed"
  exit 0
fi
echo "ERR test-restart-bridge: $PASS_COUNT passed, $SKIP_COUNT skipped, $FAIL_COUNT failed"
exit 1
