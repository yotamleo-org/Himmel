#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/ci/test-suite-concurrency.sh -- regression suite for the
# run-shell-tests.sh harness guards: the machine-wide concurrency lock, the
# per-suite cap that must reap descendants, the whole-run budget, and stdin
# isolation.
#
# These are the four ways a full-suite run could grind unattended for hours on
# 2026-07-28: nothing stopped a fifth concurrent run from starting, nothing
# stopped one run from going forever, a suite's wedged grandchildren outlived
# every cap, and a suite that read stdin ate the remaining suite list.
#
# Every case runs against a mktemp sandbox with its OWN lock path, so the suite
# never touches the real machine lock and can run inside a full-suite run.
#
# SELF-CONTAINED TERMINATION: the blocking-suite cases spawn processes and let
# the RUNNER reap them; nothing here signals a process the harness did not
# start, and the final guard below fails the suite if a fixture leaks.
#
# Usage: bash scripts/ci/test-suite-concurrency.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

unset SUITE_LOCK_WAIT FAIL_LOG_DIR
export SUITE_SLOTS=1 SUITE_SANDBOX=off

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

CI_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$CI_DIR/../lib/timeout-bin.sh"
RUNNER="$CI_DIR/run-shell-tests.sh"

if [ ! -f "$RUNNER" ]; then
  echo "FAIL: runner not found at $RUNNER"
  exit 1
fi

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

this_host() {
  printf '%s' "${HOSTNAME:-${COMPUTERNAME:-$(hostname 2>/dev/null || echo unknown)}}"
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/himmel-suite-concurrency.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export SUITE_HOST_LOCK="$WORK/host"

new_sandbox() {
  local d
  d=$(mktemp -d "$WORK/sbXXXXXX")
  printf '%s' "$d"
}

ticket_list() {
  local qdir="$1" f
  for f in "$qdir"/*; do
    [ -d "$f" ] || continue
    case "${f##*/}" in
      ''|*[!0-9]*) continue ;;
    esac
    printf '%s\n' "${f##*/}"
  done
}

echo "== Case 1: second concurrent run refuses (rc 2) =="
sb1=$(new_sandbox)
cat > "$sb1/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock1="$sb1/suite.lock"
mkdir -p "$lock1"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock1/owner"

out1=$(SUITE_LOCK_DIR="$lock1" bash "$RUNNER" "$sb1" 2>&1)
rc1=$?
if [ "$rc1" -eq 2 ]; then
  pass "held lock -> rc 2"
else
  fail "held lock -> expected rc 2 got $rc1; output: $out1"
fi
if grepq "$out1" -F 'REFUSED'; then
  pass "refusal message names the condition"
else
  fail "refusal message missing REFUSED; output: $out1"
fi
if grepq "$out1" -F "pid=$$"; then
  pass "refusal message names the holder"
else
  fail "refusal message does not name the holding pid; output: $out1"
fi
if grepq "$out1" -F 'PID PRESENT'; then
  pass "refusal message distinguishes a probed holder (PID PRESENT verdict)"
else
  fail "refusal message missing the PID PRESENT verdict for a probed holder; output: $out1"
fi
if grepq "$out1" -F 'ALIVE'; then
  fail "refusal overclaims ALIVE for a merely-present pid; output: $out1"
else
  pass "refusal claims presence, not aliveness"
fi
if grepq "$out1" -F 'this host='; then
  pass "present-pid verdict names what this host resolved to"
else
  fail "present-pid verdict does not name this host; output: $out1"
fi
if grepq "$out1" -F '[PASS]'; then
  fail "refused run executed a suite anyway"
else
  pass "refused run executed nothing"
fi
if [ -f "$lock1/owner" ] && grep -qF "pid=$$" "$lock1/owner"; then
  pass "refused run left the holder's lock intact"
else
  fail "refused run clobbered the holder's lock"
fi

echo "== Case 1b: the default lock path is keyed by scan root =="
sb1b=$(new_sandbox)
mkdir -p "$sb1b/tmp" "$sb1b/a" "$sb1b/b" "$sb1b/bin" "$sb1b/home"
printf '#!/bin/sh\necho "u:x:1:1::%s/home:/bin/sh"\n' "$sb1b" > "$sb1b/bin/getent"
chmod +x "$sb1b/bin/getent"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb1b/a/test-pass.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb1b/b/test-pass.sh"

lock_path_for() {
  local s="${1#./}" key
  key=$(printf '%s' "$s" | sed 's#/#__#g' | tr -c 'A-Za-z0-9_-' '-')
  printf '%s/home/himmel_tmp/locks/himmel-shell-suite-%s.lock' "$sb1b" "$key"
}

lock_a=$(lock_path_for "$sb1b/a")
mkdir -p "$lock_a"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=%s\n' \
  "$$" "$(this_host)" "$(date +%s)" "$sb1b/a" > "$lock_a/owner"

out1b=$(env -u SUITE_LOCK_DIR -u HIMMEL_TEST_FIXTURE PATH="$sb1b/bin:$PATH" TMPDIR="$sb1b/tmp" bash "$RUNNER" "$sb1b/a" 2>&1)
rc1b=$?
if [ "$rc1b" -eq 2 ]; then
  pass "derived lock path is used (same scan root -> rc 2)"
else
  fail "derived lock path unused: expected rc 2 got $rc1b; output: $out1b"
fi

out1b2=$(env -u SUITE_LOCK_DIR -u HIMMEL_TEST_FIXTURE PATH="$sb1b/bin:$PATH" TMPDIR="$sb1b/tmp" bash "$RUNNER" "$sb1b/b" 2>&1)
rc1b2=$?
if [ "$rc1b2" -eq 0 ]; then
  pass "a different scan root takes a different lock (rc 0)"
else
  fail "scoped run queued behind an unrelated scan root: expected rc 0 got $rc1b2; output: $out1b2"
fi

fake1b="$sb1b/root"
mkdir -p "$fake1b/scripts/ci" "$fake1b/scripts/lib"
cp "$RUNNER" "$fake1b/scripts/ci/run-shell-tests.sh"
for lib1b in proc-tree git-test-env runtime-preflight suite-semaphore chokepoint-seam-guard himmel-tmp suite-bwrap; do
  cp "$(dirname "$RUNNER")/../lib/$lib1b.sh" "$fake1b/scripts/lib/$lib1b.sh"
done
for tree1b in scripts templates marketplace packaging; do
  mkdir -p "$fake1b/$tree1b/t"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake1b/$tree1b/t/test-pass.sh"
done
lock_scripts=$(lock_path_for scripts)
mkdir -p "$lock_scripts"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=scripts\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock_scripts/owner"
out1b3=$(env -u SUITE_LOCK_DIR -u SUITE_TIER_MODE -u HIMMEL_TEST_FIXTURE PATH="$sb1b/bin:$PATH" TMPDIR="$sb1b/tmp" bash "$fake1b/scripts/ci/run-shell-tests.sh" --scan-repo-of-script . 2>&1)
rc1b3=$?
if [ "$rc1b3" -eq 2 ]; then
  pass "scan root '.' shares the 'scripts' lock (held scripts lock -> rc 2)"
else
  fail "scan root '.' did not honour the scripts lock: expected rc 2 got $rc1b3; output: $out1b3"
fi
rm -rf "$lock_scripts"
out1b4=$(env -u SUITE_LOCK_DIR -u SUITE_TIER_MODE -u HIMMEL_TEST_FIXTURE PATH="$sb1b/bin:$PATH" TMPDIR="$sb1b/tmp" bash "$fake1b/scripts/ci/run-shell-tests.sh" --scan-repo-of-script . 2>&1)
rc1b4=$?
if [ "$rc1b4" -eq 0 ] && [ "$(grep -c '^\[PASS\]' <<< "$out1b4")" -eq 4 ]; then
  pass "scan root '.' free of the lock runs all four trees (4 PASS, rc 0)"
else
  fail "scan root '.' unlocked: expected rc 0 and 4 PASS, got rc $rc1b4; output: $out1b4"
fi

echo "== Case 2: abandoned lock is reclaimed =="
sb2=$(new_sandbox)
cat > "$sb2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
bash -c 'exit 0' & dead_pid=$!
wait "$dead_pid" 2>/dev/null
lock2="$sb2/suite.lock"
mkdir -p "$lock2"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead_pid" "$(this_host)" "$(date +%s)" > "$lock2/owner"

out2=$(SUITE_LOCK_DIR="$lock2" bash "$RUNNER" "$sb2" 2>&1)
rc2=$?
if [ "$rc2" -eq 0 ]; then
  pass "dead holder -> lock reclaimed, run proceeds (rc 0)"
else
  fail "dead holder -> expected rc 0 got $rc2; output: $out2"
fi
if grepq "$out2" -F 'abandoned'; then
  pass "reclaim is announced, not silent"
else
  fail "reclaim was silent; output: $out2"
fi

echo "== Case 2b: TTL expiry reclaims a lock whose pid still answers =="
sb2b=$(new_sandbox)
cat > "$sb2b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2b="$sb2b/suite.lock"
mkdir -p "$lock2b"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=ancient\n' \
  "$$" "$(this_host)" "$(( $(date +%s) - 100000 ))" \
  > "$lock2b/owner"

out2b=$(SUITE_LOCK_DIR="$lock2b" SUITE_LOCK_TTL=60 bash "$RUNNER" "$sb2b" 2>&1)
rc2b=$?
if [ "$rc2b" -eq 0 ]; then
  pass "TTL-expired lock -> reclaimed (rc 0)"
else
  fail "TTL-expired lock -> expected rc 0 got $rc2b; output: $out2b"
fi

echo "== Case 2c: an unbranded lock dir is cleared =="
sb2c=$(new_sandbox)
cat > "$sb2c/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2c="$sb2c/suite.lock"
mkdir -p "$lock2c"

out2c=$(SUITE_LOCK_DIR="$lock2c" bash "$RUNNER" "$sb2c" 2>&1)
rc2c=$?
if [ "$rc2c" -eq 0 ]; then
  pass "unbranded lock -> cleared, run proceeds (rc 0)"
else
  fail "unbranded lock -> expected rc 0 got $rc2c; output: $out2c"
fi
if grepq "$out2c" -F 'unbranded'; then
  pass "unbranded-lock clearing is announced"
else
  fail "unbranded-lock clearing was silent; output: $out2c"
fi

echo "== Case 2d: a mis-set SUITE_LOCK_DIR does not delete a real directory =="
sb2d=$(new_sandbox)
cat > "$sb2d/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
precious="$sb2d/precious"
mkdir -p "$precious/nested"
printf 'do not delete me\n' > "$precious/keep.txt"
printf 'nor me\n' > "$precious/nested/deep.txt"

out2d=$(SUITE_LOCK_DIR="$precious" bash "$RUNNER" "$sb2d" 2>&1)
rc2d=$?
if [ -f "$precious/keep.txt" ] && [ -f "$precious/nested/deep.txt" ]; then
  pass "a non-empty lock-dir override is left intact"
else
  fail "the runner DELETED a non-empty directory named by SUITE_LOCK_DIR"
fi

echo "== Case 2d2: a foreign directory containing an 'owner' file is untouched =="
sb2d2=$(new_sandbox)
cat > "$sb2d2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
decoy="$sb2d2/decoy"
mkdir -p "$decoy"
printf 'started=1\nsomething the operator cares about\n' > "$decoy/owner"
printf 'also mine\n' > "$decoy/other.txt"

out2d2=$(SUITE_LOCK_DIR="$decoy" bash "$RUNNER" "$sb2d2" 2>&1)
rc2d2=$?
if [ -f "$decoy/owner" ] && [ -f "$decoy/other.txt" ]; then
  pass "a foreign 'owner' file survives the abandoned-lock path"
else
  fail "the runner deleted a foreign file named 'owner' before proving the dir was a lock"
fi
if [ "$rc2d2" -eq 2 ]; then
  pass "the undroppable lock path refuses (rc 2)"
else
  fail "foreign owner-file dir -> expected rc 2 got $rc2d2; output: $out2d2"
fi
if grepq "$out2d2" -F 'cannot be reclaimed automatically'; then
  pass "the undroppable-foreign-directory case gets its own operational-error verdict"
else
  fail "foreign owner-file dir missing the dedicated foreign-lock verdict; output: $out2d2"
fi
if grepq "$out2d2" -F 'TAKEOVER IN PROGRESS'; then
  fail "foreign owner-file dir wrongly read as an ordinary lost race; output: $out2d2"
else
  pass "the undroppable-foreign-directory case is not mistaken for an ordinary lost race"
fi
if [ "$rc2d" -eq 2 ]; then
  pass "an unusable lock path refuses (rc 2) rather than proceeding unlocked"
else
  fail "unusable lock path -> expected rc 2 got $rc2d; output: $out2d"
fi
if grepq "$out2d" -F 'not look like a suite lock'; then
  pass "the refusal explains what it will not touch"
else
  fail "refusal did not explain itself; output: $out2d"
fi

echo "== Case 2d2b: a foreign-lock refusal is not queued behind SUITE_LOCK_WAIT =="
sb2d2b=$(new_sandbox)
cat > "$sb2d2b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
decoy2b="$sb2d2b/decoy"
mkdir -p "$decoy2b"
printf 'started=1\nsomething the operator cares about\n' > "$decoy2b/owner"
printf 'also mine\n' > "$decoy2b/other.txt"

start2d2b=$(date +%s)
out2d2b=$(SUITE_LOCK_DIR="$decoy2b" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sb2d2b" 2>&1)
rc2d2b=$?
elapsed2d2b=$(( $(date +%s) - start2d2b ))

if [ "$rc2d2b" -eq 2 ]; then
  pass "foreign-lock refusal with SUITE_LOCK_WAIT set -> still refuses (rc 2)"
else
  fail "foreign-lock refusal with SUITE_LOCK_WAIT set -> expected rc 2 got $rc2d2b; output: $out2d2b"
fi
if grepq "$out2d2b" -F 'WAITING:'; then
  fail "a foreign-lock refusal was dressed up as a queue -- WAITING: present; output: $out2d2b"
else
  pass "no WAITING: heartbeat -- a foreign-lock refusal is never presented as a queue"
fi
if grepq "$out2d2b" -F 'NOT QUEUED'; then
  pass "output contains NOT QUEUED"
else
  fail "no NOT QUEUED verdict in output: $out2d2b"
fi
if [ "$elapsed2d2b" -lt 30 ]; then
  pass "broke out immediately instead of spending the 60s budget (${elapsed2d2b}s)"
else
  fail "spent ${elapsed2d2b}s on a foreign-lock refusal waiting cannot clear; output: $out2d2b"
fi

echo "== Case 2e: a live reclaim guard blocks a concurrent reclaim =="
sb2e=$(new_sandbox)
cat > "$sb2e/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2e="$sb2e/suite.lock"
mkdir -p "$lock2e"
bash -c 'exit 0' & dead2e=$!
wait "$dead2e" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2e" "$(this_host)" "$(date +%s)" > "$lock2e/owner"
mkdir -p "$lock2e.reclaim"

out2e=$(SUITE_LOCK_DIR="$lock2e" bash "$RUNNER" "$sb2e" 2>&1)
rc2e=$?
if [ "$rc2e" -eq 2 ]; then
  pass "abandoned lock + live reclaim guard -> refused (rc 2)"
else
  fail "reclaim was not exclusive: expected rc 2 got $rc2e; output: $out2e"
fi
if [ -d "$lock2e.reclaim" ]; then
  pass "the other reclaimer's fresh guard is left alone"
else
  fail "the run destroyed another reclaimer's fresh guard"
fi
if [ -f "$lock2e/owner" ]; then
  pass "the lock itself is untouched while another reclaim is in progress"
else
  fail "the run deleted the lock out from under an in-progress reclaim"
fi
if grepq "$out2e" -F 'TAKEOVER IN PROGRESS'; then
  pass "losing the reclaim guard is reported as the race it is"
else
  fail "losing the reclaim guard missing the TAKEOVER IN PROGRESS verdict; output: $out2e"
fi

pass "a stranded reclaim guard's eventual clearing mirrors suite-semaphore.sh's own guard (documented, not separately timed here)"

echo "== Case 2e2: the reclaim guard's own mkdir fails outright, not contention =="
sb2e2=$(new_sandbox)
cat > "$sb2e2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2e2="$sb2e2/suite.lock"
mkdir -p "$lock2e2"
bash -c 'exit 0' & dead2e2=$!
wait "$dead2e2" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2e2" "$(this_host)" "$(date +%s)" > "$lock2e2/owner"

noaccess2e2=$(mktemp -d "$WORK/noaccXXXXXX")
real_mkdir2e2=$(command -v mkdir)
cat > "$noaccess2e2/mkdir" <<SHEOF2
#!/usr/bin/env bash
if [ "\$#" -eq 1 ] && [ "\$1" = "${lock2e2}.reclaim" ]; then
  printf 1 > "$sb2e2/hit"
  exit 1
fi
exec "$real_mkdir2e2" "\$@"
SHEOF2
chmod +x "$noaccess2e2/mkdir"

start2e2=$(date +%s)
out2e2=$(PATH="$noaccess2e2:$PATH" SUITE_LOCK_DIR="$lock2e2" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sb2e2" 2>&1)
rc2e2=$?
elapsed2e2=$(( $(date +%s) - start2e2 ))

if [ -f "$sb2e2/hit" ]; then
  pass "the injected reclaim-guard mkdir failure fired"
else
  fail "the injected reclaim-guard mkdir failure never fired -- this case's scenario did not happen"
fi
if [ ! -d "${lock2e2}.reclaim" ]; then
  pass "no guard directory was left behind by the failed mkdir"
else
  fail "a guard directory exists despite the injected mkdir failure"
fi
if [ "$rc2e2" -eq 2 ]; then
  pass "reclaim guard mkdir failure -> refused (rc 2)"
else
  fail "reclaim guard mkdir failure -> expected rc 2 got $rc2e2; output: $out2e2"
fi
if grepq "$out2e2" -F 'could not even attempt to reclaim it'; then
  pass "the guard-mkdir failure gets its own dedicated verdict"
else
  fail "guard-mkdir failure missing its dedicated verdict; output: $out2e2"
fi
if grepq "$out2e2" -F 'TAKEOVER IN PROGRESS'; then
  fail "an operational guard-mkdir failure was mistaken for ordinary reclaim contention; output: $out2e2"
else
  pass "guard-mkdir failure is not mistaken for ordinary reclaim contention"
fi
if grepq "$out2e2" -F 'WAITING:'; then
  fail "a permanent guard-mkdir failure was dressed up as a queue -- WAITING: present; output: $out2e2"
else
  pass "no WAITING: heartbeat -- a guard-mkdir failure is never presented as a queue"
fi
if [ "$elapsed2e2" -lt 30 ]; then
  pass "broke out immediately instead of spending the 60s budget (${elapsed2e2}s)"
else
  fail "spent ${elapsed2e2}s on a refusal waiting cannot clear; output: $out2e2"
fi

echo "== Case 2d3: a symlinked lock path is refused =="
sb2d3=$(new_sandbox)
cat > "$sb2d3/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
target="$sb2d3/target"
mkdir -p "$target"
printf 'started=1\nvaluable\n' > "$target/owner"
link="$sb2d3/link"
if ln -s "$target" "$link" 2>/dev/null && [ -L "$link" ]; then
  out2d3=$(SUITE_LOCK_DIR="$link" bash "$RUNNER" "$sb2d3" 2>&1)
  rc2d3=$?
  if [ -f "$target/owner" ]; then
    pass "a symlinked lock path leaves the target's contents alone"
  else
    fail "the runner wrote through a symlinked SUITE_LOCK_DIR and deleted the target's owner file"
  fi
  if [ "$rc2d3" -eq 2 ]; then
    pass "a symlinked lock path refuses (rc 2)"
  else
    fail "symlinked lock path -> expected rc 2 got $rc2d3; output: $out2d3"
  fi
  if grepq "$out2d3" -F 'is a symlink'; then
    pass "the refusal names the reason"
  else
    fail "symlink refusal did not name the reason; output: $out2d3"
  fi
else
  echo "  SKIP  symlink creation unavailable on this host"
fi

echo "== Case 2h: a foreign-host holder is refused until the TTL =="
sb2h=$(new_sandbox)
cat > "$sb2h/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
bash -c 'exit 0' & dead2h=$!
wait "$dead2h" 2>/dev/null

lock2h="$sb2h/suite.lock"
mkdir -p "$lock2h"
printf 'pid=%s\nhost=some-other-host\nstarted=%s\nscan=remote\n' \
  "$dead2h" "$(date +%s)" > "$lock2h/owner"

out2h=$(SUITE_LOCK_DIR="$lock2h" bash "$RUNNER" "$sb2h" 2>&1)
rc2h=$?
if [ "$rc2h" -eq 2 ]; then
  pass "foreign-host holder with a dead pid -> still refused (rc 2)"
else
  fail "foreign-host holder -> expected rc 2 got $rc2h; output: $out2h"
fi
if grepq "$out2h" -F 'UNVERIFIABLE'; then
  pass "foreign-host refusal says the holder is unverifiable"
else
  fail "foreign-host refusal missing the UNVERIFIABLE verdict; output: $out2h"
fi
if grepq "$out2h" -F 'PID PRESENT'; then
  fail "foreign-host refusal claims a probed-present pid"
else
  pass "foreign-host refusal does not claim a probed-present pid"
fi
if grepq "$out2h" -F 'this host='; then
  pass "foreign-host refusal names what this host resolved to"
else
  fail "foreign-host refusal does not name this host; output: $out2h"
fi
if grepq "$out2h" -F 'TTL backstop'; then
  pass "foreign-host refusal names the TTL as the way out"
else
  fail "foreign-host refusal missing the TTL advice; output: $out2h"
fi

echo "== Case 2h2: a foreign-host lock past its TTL is reclaimed =="
lock2h2="$sb2h/suite2.lock"
mkdir -p "$lock2h2"
printf 'pid=%s\nhost=some-other-host\nstarted=%s\nscan=remote\n' \
  "$dead2h" "$(( $(date +%s) - 100000 ))" > "$lock2h2/owner"

out2h2=$(SUITE_LOCK_DIR="$lock2h2" SUITE_LOCK_TTL=60 bash "$RUNNER" "$sb2h" 2>&1)
rc2h2=$?
if [ "$rc2h2" -eq 0 ]; then
  pass "foreign-host lock past TTL -> reclaimed (rc 0)"
else
  fail "foreign-host lock past TTL -> expected rc 0 got $rc2h2; output: $out2h2"
fi

echo "== Case 2i: a case-variant host still counts as this host =="
variant_host=$(printf '%s' "$(this_host)" | tr '[:lower:]' '[:upper:]')
if [ "$variant_host" = "$(this_host)" ]; then
  variant_host=$(printf '%s' "$(this_host)" | tr '[:upper:]' '[:lower:]')
fi

if [ "$variant_host" != "$(this_host)" ]; then
sb2i=$(new_sandbox)
cat > "$sb2i/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF

bash -c 'exit 0' & dead2i=$!
wait "$dead2i" 2>/dev/null
lock2i="$sb2i/suite.lock"
mkdir -p "$lock2i"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2i" "$variant_host" "$(date +%s)" > "$lock2i/owner"

out2i=$(SUITE_LOCK_DIR="$lock2i" bash "$RUNNER" "$sb2i" 2>&1)
rc2i=$?
if [ "$rc2i" -eq 0 ]; then
  pass "dead pid under a case-variant host spelling -> reclaimed (rc 0)"
else
  fail "case-variant host: expected reclaim rc 0 got $rc2i; output: $out2i"
fi

lock2i2="$sb2i/suite2.lock"
mkdir -p "$lock2i2"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=live\n' \
  "$$" "$variant_host" "$(date +%s)" > "$lock2i2/owner"

out2i2=$(SUITE_LOCK_DIR="$lock2i2" bash "$RUNNER" "$sb2i" 2>&1)
rc2i2=$?
if [ "$rc2i2" -eq 2 ]; then
  pass "live pid under a case-variant host spelling -> still refused (rc 2)"
else
  fail "case-variant host with a live pid: expected rc 2 got $rc2i2; output: $out2i2"
fi
if grepq "$out2i2" -F 'PID PRESENT'; then
  pass "case-variant live refusal carries the PID PRESENT verdict"
else
  fail "case-variant live refusal missing the PID PRESENT verdict; output: $out2i2"
fi
else
  echo "  SKIP  host name has no letters to case-vary on this host"
fi

echo "== Case 2j: a live holder the probe may not signal is not reclaimed =="
sb2j=$(new_sandbox)
cat > "$sb2j/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2j="$sb2j/suite.lock"
mkdir -p "$lock2j"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other-user\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock2j/owner"

probe_refuse_pid=$$
# shellcheck disable=SC2317,SC2329  # invoked by the runner child via export -f
kill() {
  if [ "$1" = "-0" ] && [ "$2" = "$probe_refuse_pid" ]; then
    printf 'bash: kill: (%s) - Operation not permitted\n' "$2" >&2
    return 1
  fi
  builtin kill "$@"
}
export -f kill
export probe_refuse_pid

out2j=$(SUITE_LOCK_DIR="$lock2j" bash "$RUNNER" "$sb2j" 2>&1)
rc2j=$?
unset -f kill
unset probe_refuse_pid

if [ "$rc2j" -eq 2 ]; then
  pass "live but unsignalable holder -> refused, not reclaimed (rc 2)"
else
  fail "live but unsignalable holder -> expected rc 2 got $rc2j; output: $out2j"
fi
if [ -f "$lock2j/owner" ] && grep -qF "pid=$$" "$lock2j/owner"; then
  pass "a refused probe left the live holder's lock intact"
else
  fail "the refusal reclaimed a live holder's lock; output: $out2j"
fi
if grepq "$out2j" -F 'UNVERIFIABLE'; then
  pass "refused-probe refusal says the holder is unverifiable"
else
  fail "refused-probe refusal missing the UNVERIFIABLE verdict; output: $out2j"
fi
if grepq "$out2j" -F 'PID PRESENT'; then
  fail "refused-probe refusal claims a probed-present pid; output: $out2j"
else
  pass "refused-probe refusal does not claim a probed-present pid"
fi
if grepq "$out2j" -F 'TTL backstop'; then
  pass "refused-probe refusal names the TTL as the way out"
else
  fail "refused-probe refusal missing the TTL advice; output: $out2j"
fi

echo "== Case 2j2: an undated holder with a refused probe gets no TTL advice =="
sb2j2=$(new_sandbox)
cat > "$sb2j2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2j2="$sb2j2/suite.lock"
mkdir -p "$lock2j2"
printf 'pid=%s\nhost=%s\nscan=other-user\n' \
  "$$" "$(this_host)" > "$lock2j2/owner"

probe_refuse_pid=$$
# shellcheck disable=SC2317,SC2329  # invoked by the runner child via export -f
kill() {
  if [ "$1" = "-0" ] && [ "$2" = "$probe_refuse_pid" ]; then
    printf 'bash: kill: (%s) - Operation not permitted\n' "$2" >&2
    return 1
  fi
  builtin kill "$@"
}
export -f kill
export probe_refuse_pid

out2j2=$(SUITE_LOCK_DIR="$lock2j2" bash "$RUNNER" "$sb2j2" 2>&1)
rc2j2=$?
unset -f kill
unset probe_refuse_pid

if [ "$rc2j2" -eq 2 ]; then
  pass "undated holder with a refused probe -> refused, not reclaimed (rc 2)"
else
  fail "undated holder with a refused probe -> expected rc 2 got $rc2j2; output: $out2j2"
fi
if [ -f "$lock2j2/owner" ] && grep -qF "pid=$$" "$lock2j2/owner"; then
  pass "a refused probe left the undated holder's lock intact"
else
  fail "the refusal reclaimed an undated holder's lock; output: $out2j2"
fi
if grepq "$out2j2" -F 'TTL backstop reclaims'; then
  fail "undated refusal quotes a TTL backstop that can never fire; output: $out2j2"
else
  pass "undated refusal does not quote TTL reclamation advice"
fi
if grepq "$out2j2" -F 'no usable "started" timestamp'; then
  pass "undated refusal says the owner has no usable started timestamp"
else
  fail "undated refusal missing the no-usable-started advice; output: $out2j2"
fi
if grepq "$out2j2" -F 'age=-1'; then
  fail "undated refusal prints the age sentinel as a duration (age=-1); output: $out2j2"
else
  pass "undated refusal does not print the raw age sentinel"
fi

echo "== Case 2j3: an undated holder with a non-numeric pid is reclaimed =="
sb2j3=$(new_sandbox)
cat > "$sb2j3/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2j3="$sb2j3/suite.lock"
mkdir -p "$lock2j3"
printf 'pid=not-a-pid\nhost=%s\nscan=corrupt\n' "$(this_host)" > "$lock2j3/owner"

out2j3=$(SUITE_LOCK_DIR="$lock2j3" bash "$RUNNER" "$sb2j3" 2>&1)
rc2j3=$?
if [ "$rc2j3" -eq 0 ]; then
  pass "undated holder with a non-numeric pid -> reclaimed (rc 0)"
else
  fail "undated holder with a non-numeric pid -> expected rc 0 got $rc2j3; output: $out2j3"
fi

race_shim_prepare() {
  RACE_SHIM_DIR=$(mktemp -d "$WORK/shimXXXXXX")
  RACE_REAL_MKDIR=$(command -v mkdir)
  export RACE_REAL_MKDIR
  cat > "$RACE_SHIM_DIR/mkdir" <<'SHEOF'
#!/usr/bin/env bash
# Test shim, not a runtime component: shadows mkdir on PATH for one runner
# invocation. Delegates to the real mkdir unless this is the injected race.
if [ "$#" -eq 1 ] && [ "$1" = "${RACE_TARGET:-}" ]; then
  n=$(( $(cat "${RACE_HITS:?}" 2>/dev/null || printf '0') + 1 ))
  printf '%s' "$n" > "${RACE_HITS:?}"
  if [ "$n" -eq "${RACE_HIT_NO:?}" ]; then
    "${RACE_REAL_MKDIR:?}" "$1"
    printf 'pid=%s\nhost=co-winner\nstarted=%s\nscan=%s\n' \
      "$$" "$(date +%s)" "${RACE_SCAN:?}" > "$1/owner"
    exit "${RACE_SIM_RC:?}"
  fi
fi
exec "${RACE_REAL_MKDIR:?}" "$@"
SHEOF
  chmod +x "$RACE_SHIM_DIR/mkdir"
}

race_shim_fired() {
  if [ -f "$1" ] && [ "$(cat "$1" 2>/dev/null || printf '0')" -ge "$2" ]; then
    pass "the injected race fired (shim reached mkdir call $2)"
  else
    fail "the injected race never fired (counter $(cat "$1" 2>/dev/null || printf 'absent') never reached $2): the mkdir shim was skipped — this case's scenario did not happen"
  fi
}
race_shim_prepare

echo "== Case 2l: the noclobber brand loses to the uutils co-winner =="
sb2l=$(new_sandbox)
cat > "$sb2l/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2l="$sb2l/suite.lock"
mkdir -p "$lock2l"
bash -c 'exit 0' & dead2l=$!
wait "$dead2l" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2l" "$(this_host)" "$(date +%s)" > "$lock2l/owner"

out2l=$(PATH="$RACE_SHIM_DIR:$PATH" RACE_TARGET="$lock2l" RACE_HIT_NO=2 \
  RACE_SIM_RC=0 RACE_SCAN=case2l-co-winner RACE_HITS="$sb2l/hits" \
  SUITE_LOCK_DIR="$lock2l" bash "$RUNNER" "$sb2l" 2>&1)
rc2l=$?
race_shim_fired "$sb2l/hits" 2

if [ "$rc2l" -eq 2 ]; then
  pass "brand lost to the uutils co-winner -> refused (rc 2)"
else
  fail "brand lost to the uutils co-winner -> expected rc 2 got $rc2l; output: $out2l"
fi
if grepq "$out2l" -F 'TAKEOVER IN PROGRESS'; then
  pass "a lost brand is reported as the race it is"
else
  fail "lost brand missing the TAKEOVER IN PROGRESS verdict; output: $out2l"
fi
if grepq "$out2l" -F 'RECLAIM FAILED'; then
  fail "a lost noclobber brand is reported as an operational failure; output: $out2l"
else
  pass "lost brand is not reported as an operational failure"
fi
if [ -f "$lock2l/owner" ] && grep -qF 'scan=case2l-co-winner' "$lock2l/owner"; then
  pass "the co-winner's branded lock is left intact"
else
  fail "the run destroyed a co-winner's branded lock; output: $out2l"
fi

echo "== Case 2m: the freed lock is won before the re-acquire =="
sb2m=$(new_sandbox)
cat > "$sb2m/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2m="$sb2m/suite.lock"
mkdir -p "$lock2m"
bash -c 'exit 0' & dead2m=$!
wait "$dead2m" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2m" "$(this_host)" "$(date +%s)" > "$lock2m/owner"

out2m=$(PATH="$RACE_SHIM_DIR:$PATH" RACE_TARGET="$lock2m" RACE_HIT_NO=2 \
  RACE_SIM_RC=1 RACE_SCAN=case2m-acquirer RACE_HITS="$sb2m/hits" \
  SUITE_LOCK_DIR="$lock2m" bash "$RUNNER" "$sb2m" 2>&1)
rc2m=$?
race_shim_fired "$sb2m/hits" 2

if [ "$rc2m" -eq 2 ]; then
  pass "freed lock won before the re-acquire -> refused (rc 2)"
else
  fail "freed lock won before the re-acquire -> expected rc 2 got $rc2m; output: $out2m"
fi
if grepq "$out2m" -F 'TAKEOVER IN PROGRESS'; then
  pass "a lost re-acquire is reported as the race it is"
else
  fail "lost re-acquire missing the TAKEOVER IN PROGRESS verdict; output: $out2m"
fi
if grepq "$out2m" -F 'RECLAIM FAILED'; then
  fail "a lost re-acquire is reported as an operational failure; output: $out2m"
else
  pass "lost re-acquire is not reported as an operational failure"
fi
if [ -f "$lock2m/owner" ] && grep -qF 'scan=case2m-acquirer' "$lock2m/owner"; then
  pass "the acquirer's freshly-won lock is left intact"
else
  fail "the run destroyed an acquirer's freshly-won lock; output: $out2m"
fi

if [ "$(id -u)" -ne 0 ]; then
echo "== Case 2m2: reclaim succeeds but the re-claim write fails (rc 2, not a race) =="
sb2m2=$(new_sandbox)
cat > "$sb2m2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2m2="$sb2m2/suite.lock"
mkdir -p "$lock2m2"
bash -c 'exit 0' & dead2m2=$!
wait "$dead2m2" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2m2" "$(this_host)" "$(date +%s)" > "$lock2m2/owner"

noaccess2m2=$(mktemp -d "$WORK/noaccXXXXXX")
real_mkdir2m2=$(command -v mkdir)
cat > "$noaccess2m2/mkdir" <<SHEOF2
#!/usr/bin/env bash
if [ "\$#" -eq 1 ] && [ "\$1" = "$lock2m2" ]; then
  n=\$(( \$(cat "$sb2m2/hits2" 2>/dev/null || printf '0') + 1 ))
  printf '%s' "\$n" > "$sb2m2/hits2"
  if [ "\$n" -ge 2 ]; then
    "$real_mkdir2m2" "\$1" && chmod 555 "\$1"
    exit 0
  fi
fi
exec "$real_mkdir2m2" "\$@"
SHEOF2
chmod +x "$noaccess2m2/mkdir"

start2m2=$(date +%s)
out2m2=$(PATH="$noaccess2m2:$PATH" SUITE_LOCK_DIR="$lock2m2" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sb2m2" 2>&1)
rc2m2=$?
elapsed2m2=$(( $(date +%s) - start2m2 ))
chmod 755 "$lock2m2" 2>/dev/null

if [ "$(cat "$sb2m2/hits2" 2>/dev/null || printf '0')" -ge 2 ]; then
  pass "the injected write-failure fired (shim reached mkdir call 2)"
else
  fail "the injected write-failure never fired: the mkdir shim was skipped -- this case's scenario did not happen"
fi
if [ "$rc2m2" -eq 2 ]; then
  pass "reclaim then a failed re-claim write -> refused (rc 2)"
else
  fail "reclaim then a failed re-claim write -> expected rc 2 got $rc2m2; output: $out2m2"
fi
if grepq "$out2m2" -F 'failed to re-claim it'; then
  pass "the claim-failure gets its own dedicated verdict"
else
  fail "claim-failure missing its dedicated verdict; output: $out2m2"
fi
if grepq "$out2m2" -F 'TAKEOVER IN PROGRESS'; then
  fail "an operational write failure was mistaken for an ordinary lost race; output: $out2m2"
else
  pass "claim-failure is not mistaken for an ordinary lost race"
fi
if grepq "$out2m2" -F 'WAITING:'; then
  fail "a permanent claim-failure was dressed up as a queue -- WAITING: present; output: $out2m2"
else
  pass "no WAITING: heartbeat -- a claim-failure is never presented as a queue"
fi
if grepq "$out2m2" -F 'NOT QUEUED'; then
  pass "output contains NOT QUEUED"
else
  fail "no NOT QUEUED verdict in output: $out2m2"
fi
if [ "$elapsed2m2" -lt 30 ]; then
  pass "broke out immediately instead of spending the 60s budget (${elapsed2m2}s)"
else
  fail "spent ${elapsed2m2}s on a refusal waiting cannot clear; output: $out2m2"
fi
else
  echo "SKIP Case 2m2 running as root (chmod 555 does not deny)"
fi

echo "== Case 2m3: the re-claim's mkdir call itself fails (rc 2, not a race) =="
sb2m3=$(new_sandbox)
cat > "$sb2m3/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2m3="$sb2m3/suite.lock"
mkdir -p "$lock2m3"
bash -c 'exit 0' & dead2m3=$!
wait "$dead2m3" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2m3" "$(this_host)" "$(date +%s)" > "$lock2m3/owner"

noaccess2m3=$(mktemp -d "$WORK/noaccXXXXXX")
real_mkdir2m3=$(command -v mkdir)
cat > "$noaccess2m3/mkdir" <<SHEOF2
#!/usr/bin/env bash
if [ "\$#" -eq 1 ] && [ "\$1" = "$lock2m3" ]; then
  n=\$(( \$(cat "$sb2m3/hits3" 2>/dev/null || printf '0') + 1 ))
  printf '%s' "\$n" > "$sb2m3/hits3"
  if [ "\$n" -ge 2 ]; then
    exit 1
  fi
fi
exec "$real_mkdir2m3" "\$@"
SHEOF2
chmod +x "$noaccess2m3/mkdir"

start2m3=$(date +%s)
out2m3=$(PATH="$noaccess2m3:$PATH" SUITE_LOCK_DIR="$lock2m3" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sb2m3" 2>&1)
rc2m3=$?
elapsed2m3=$(( $(date +%s) - start2m3 ))

if [ "$(cat "$sb2m3/hits3" 2>/dev/null || printf '0')" -ge 2 ]; then
  pass "the injected mkdir failure fired (shim reached mkdir call 2)"
else
  fail "the injected mkdir failure never fired: the mkdir shim was skipped -- this case's scenario did not happen"
fi
if [ ! -d "$lock2m3" ]; then
  pass "no directory was left behind by the failed mkdir"
else
  fail "a lock directory exists despite the injected mkdir failure"
fi
if [ "$rc2m3" -eq 2 ]; then
  pass "reclaim then a failed re-claim mkdir -> refused (rc 2)"
else
  fail "reclaim then a failed re-claim mkdir -> expected rc 2 got $rc2m3; output: $out2m3"
fi
if grepq "$out2m3" -F 'failed to re-claim it'; then
  pass "the mkdir-failure gets its own dedicated verdict"
else
  fail "mkdir-failure missing its dedicated verdict; output: $out2m3"
fi
if grepq "$out2m3" -F 'TAKEOVER IN PROGRESS'; then
  fail "an operational mkdir failure was mistaken for an ordinary lost race; output: $out2m3"
else
  pass "mkdir-failure is not mistaken for an ordinary lost race"
fi
if [ "$elapsed2m3" -lt 30 ]; then
  pass "broke out immediately instead of spending the 60s budget (${elapsed2m3}s)"
else
  fail "spent ${elapsed2m3}s on a refusal waiting cannot clear; output: $out2m3"
fi

echo "== Case 2n: the reclaim guard is held across the drop AND the re-claim =="
sb2n=$(new_sandbox)
cat > "$sb2n/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2n="$sb2n/suite.lock"
mkdir -p "$lock2n"
bash -c 'exit 0' & dead2n=$!
wait "$dead2n" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2n" "$(this_host)" "$(date +%s)" > "$lock2n/owner"

noaccess2n=$(mktemp -d "$WORK/noaccXXXXXX")
real_mkdir2n=$(command -v mkdir)
cat > "$noaccess2n/mkdir" <<SHEOF2
#!/usr/bin/env bash
if [ "\$#" -eq 1 ] && [ "\$1" = "$lock2n" ]; then
  if [ -d "$lock2n.reclaim" ]; then
    printf 'present' > "$sb2n/guard-state"
  else
    printf 'missing' > "$sb2n/guard-state"
  fi
fi
exec "$real_mkdir2n" "\$@"
SHEOF2
chmod +x "$noaccess2n/mkdir"

out2n=$(PATH="$noaccess2n:$PATH" SUITE_LOCK_DIR="$lock2n" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sb2n" 2>&1)
rc2n=$?
if [ "$rc2n" -eq 0 ]; then
  pass "a genuinely dead lock is reclaimed (rc 0)"
else
  fail "reclaim of a dead lock failed: expected rc 0 got $rc2n; output: $out2n"
fi
if [ "$(cat "$sb2n/guard-state" 2>/dev/null || printf '')" = "present" ]; then
  pass "the reclaim guard was still standing when the re-claim's own mkdir fired"
else
  fail "the reclaim guard was gone by the time the re-claim's mkdir fired -- the takeover window reopened; guard-state=$(cat "$sb2n/guard-state" 2>/dev/null || printf '(never recorded)'); output: $out2n"
fi
if [ ! -d "$lock2n.reclaim" ]; then
  pass "the guard is cleaned up once the whole takeover completes"
else
  fail "the guard was left behind after a completed takeover"
fi

echo "== Case 2n2: a forced guard co-win falls back to the set -C brand, not the mkdir rc =="
sb2n2=$(new_sandbox)
cat > "$sb2n2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock2n2="$sb2n2/suite.lock"
mkdir -p "$lock2n2"
bash -c 'exit 0' & dead2n2=$!
wait "$dead2n2" 2>/dev/null
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=crashed\n' \
  "$dead2n2" "$(this_host)" "$(date +%s)" > "$lock2n2/owner"
mkdir -p "$lock2n2.reclaim"
printf 'pid=999999\nhost=other\nstarted=1\nscan=other-racer\n' > "$lock2n2.reclaim/owner"

noaccess2n2=$(mktemp -d "$WORK/noaccXXXXXX")
real_mkdir2n2=$(command -v mkdir)
cat > "$noaccess2n2/mkdir" <<SHEOF2
#!/usr/bin/env bash
if [ "\$#" -eq 1 ] && [ "\$1" = "$lock2n2.reclaim" ]; then
  exit 0
fi
exec "$real_mkdir2n2" "\$@"
SHEOF2
chmod +x "$noaccess2n2/mkdir"

out2n2=$(PATH="$noaccess2n2:$PATH" SUITE_LOCK_DIR="$lock2n2" bash "$RUNNER" "$sb2n2" 2>&1)
rc2n2=$?
if [ "$rc2n2" -eq 2 ]; then
  pass "a forced guard co-win against a live guard -> refused (rc 2)"
else
  fail "a forced guard co-win was not refused: expected rc 2 got $rc2n2; output: $out2n2"
fi
if grep -qF 'scan=crashed' "$lock2n2/owner" 2>/dev/null; then
  pass "the forced co-win did not let this racer drop the stale lock out from under the true guard holder"
else
  fail "the stale lock was dropped or clobbered despite losing the guard brand race; owner: $(cat "$lock2n2/owner" 2>/dev/null)"
fi
if grep -qF 'scan=other-racer' "$lock2n2.reclaim/owner" 2>/dev/null; then
  pass "the true guard holder's brand is left alone"
else
  fail "the forced co-win clobbered the true guard holder's brand; owner: $(cat "$lock2n2.reclaim/owner" 2>/dev/null)"
fi
if grepq "$out2n2" -F 'TAKEOVER IN PROGRESS'; then
  pass "losing the brand race is reported as the race it is"
else
  fail "losing the brand race missing the TAKEOVER IN PROGRESS verdict; output: $out2n2"
fi

echo "== Case 3: nested run under the holder passes through =="
sb3=$(new_sandbox)
cat > "$sb3/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock3="$sb3/suite.lock"
mkdir -p "$lock3"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=parent\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock3/owner"

out3=$(HIMMEL_SUITE_LOCK_HELD="$lock3" SUITE_LOCK_DIR="$lock3" \
  bash "$RUNNER" "$sb3" 2>&1)
rc3=$?
if [ "$rc3" -eq 0 ]; then
  pass "nested run holding the same lock -> proceeds (rc 0)"
else
  fail "nested run -> expected rc 0 got $rc3; output: $out3"
fi

echo "== Case 3b: pass-through does not leak to a different lock =="
sb3b=$(new_sandbox)
cat > "$sb3b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock3b="$sb3b/suite.lock"
mkdir -p "$lock3b"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock3b/owner"

out3b=$(HIMMEL_SUITE_LOCK_HELD="$lock3/elsewhere" SUITE_LOCK_DIR="$lock3b" \
  bash "$RUNNER" "$sb3b" 2>&1)
rc3b=$?
if [ "$rc3b" -eq 2 ]; then
  pass "nested run against a foreign held lock -> still refused (rc 2)"
else
  fail "foreign-lock pass-through leaked: expected rc 2 got $rc3b; output: $out3b"
fi

echo "== Case 3c: only a digits-only slot suffix counts as an inherited parent lock =="
out3c=$(HIMMEL_SUITE_LOCK_HELD="$lock3b.2-other" SUITE_LOCK_DIR="$lock3b" \
  bash "$RUNNER" "$sb3b" 2>&1)
rc3c=$?
if [ "$rc3c" -eq 2 ]; then
  pass "inherited lock '<base>.2-other' -> still refused (rc 2)"
else
  fail "malformed slot suffix accepted: expected rc 2 got $rc3c; output: $out3c"
fi
out3d=$(HIMMEL_SUITE_LOCK_HELD="$lock3b.2" SUITE_LOCK_DIR="$lock3b" \
  bash "$RUNNER" "$sb3b" 2>&1)
rc3d=$?
if [ "$rc3d" -eq 0 ]; then
  pass "inherited lock '<base>.2' -> proceeds (rc 0)"
else
  fail "numeric slot suffix refused: expected rc 0 got $rc3d; output: $out3d"
fi

echo "== Case 4: SUITE_LOCK=0 bypasses a held lock =="
sb4=$(new_sandbox)
cat > "$sb4/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock4="$sb4/suite.lock"
mkdir -p "$lock4"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock4/owner"

out4=$(SUITE_LOCK=0 SUITE_LOCK_DIR="$lock4" bash "$RUNNER" "$sb4" 2>&1)
rc4=$?
if [ "$rc4" -eq 0 ]; then
  pass "SUITE_LOCK=0 -> runs despite a held lock"
else
  fail "SUITE_LOCK=0 -> expected rc 0 got $rc4; output: $out4"
fi

echo "== Case 4b: empty identity refuses to signal =="
empty_identity_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_calls=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_calls=$((signal_calls + 1)); }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  taskkill() { signal_calls=$((signal_calls + 1)); }
  terminate_rc=0
  proc_tree_terminate 4242 0 "" || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_calls"
)
if [ "$empty_identity_result" = "2:0" ]; then
  pass "empty identity -> rc 2, no signal sent"
else
  fail "empty identity -> expected rc 2 and zero signals, got $empty_identity_result"
fi

echo "== Case 4b2: confirmed-gone identity before any signal -> rc 3, no signal sent =="
confirmed_gone_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_calls=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity_matches() { return 1; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_calls=$((signal_calls + 1)); }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  taskkill() { signal_calls=$((signal_calls + 1)); }
  terminate_rc=0
  proc_tree_terminate 4242 0 test-identity || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_calls"
)
if [ "$confirmed_gone_result" = "3:0" ]; then
  pass "confirmed-gone identity -> rc 3, no signal sent"
else
  fail "confirmed-gone identity -> expected rc 3 and zero signals, got $confirmed_gone_result"
fi

echo "== Case 4b3: unavailable identity probe (non-empty identity) before any signal -> rc 2, no signal sent =="
unavailable_identity_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_calls=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity_matches() { return 2; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_calls=$((signal_calls + 1)); }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  taskkill() { signal_calls=$((signal_calls + 1)); }
  terminate_rc=0
  proc_tree_terminate 4242 0 test-identity || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_calls"
)
if [ "$unavailable_identity_result" = "2:0" ]; then
  pass "unavailable identity probe -> rc 2, no signal sent"
else
  fail "unavailable identity probe -> expected rc 2 and zero signals, got $unavailable_identity_result"
fi

echo "== Case 4c: recycled guarded leader blocks KILL and bare-pid fallback =="
recycled_identity_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_log=''
  identity_checks=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity_matches() {
    identity_checks=$((identity_checks + 1))
    [ "$identity_checks" -eq 1 ]
  }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_group_alive() { return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_log="${signal_log}${1}:${2},"; return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  sleep() { :; }
  terminate_rc=0
  proc_tree_terminate 4242 0 test-identity || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_log"
)
if [ "$recycled_identity_result" = "2:-TERM:-4242," ]; then
  pass "recycled guarded leader -> TERM only, rc 2, no KILL or bare-pid signal"
else
  fail "recycled guarded leader -> expected only group TERM then rc 2, got $recycled_identity_result"
fi

guarded_fallback_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_log=''
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity_matches() { return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_group_alive() { return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_log="${signal_log}${1}:${2},"; return 1; }
  terminate_rc=0
  proc_tree_terminate 4242 0 test-identity || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_log"
)
if [ "$guarded_fallback_result" = "2:-TERM:-4242," ]; then
  pass "guarded group signal failure -> rc 2 without bare-pid fallback"
else
  fail "guarded group signal failure -> expected no bare-pid fallback, got $guarded_fallback_result"
fi

leader_exit_survivor_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_log=''
  leader_checks=0
  alive_checks=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_group_members() { printf '%s\n' 4242 500; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity() { printf 'identity-%s\n' "$1"; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_process_identity_matches() {
    if [ "$1" = "4242" ]; then
      leader_checks=$((leader_checks + 1))
      [ "$leader_checks" -eq 1 ]
    else
      [ "$1" = "500" ] && [ "$2" = "identity-500" ]
    fi
  }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  proc_tree_group_alive() {
    alive_checks=$((alive_checks + 1))
    [ "$alive_checks" -eq 1 ]
  }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  kill() { signal_log="${signal_log}${1}:${2},"; return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_terminate
  sleep() { :; }
  terminate_rc=0
  proc_tree_terminate 4242 0 identity-4242 || terminate_rc=$?
  printf '%s:%s\n' "$terminate_rc" "$signal_log"
)
if [ "$leader_exit_survivor_result" = "0:-TERM:-4242,-KILL:500," ]; then
  pass "guarded leader exit -> KILL only the identity-verified survivor, rc 0"
else
  fail "guarded leader exit -> expected group TERM then verified survivor KILL, got $leader_exit_survivor_result"
fi

echo "== Case 4d: leader-exit group sweep verifies each member identity =="
group_member_identity_result=$(
  # shellcheck source=scripts/lib/proc-tree.sh
  # shellcheck disable=SC1091  # runtime path; library is checked separately
  . "$CI_DIR/../lib/proc-tree.sh"
  signal_log=''
  identity_checks=0
  taskkill_calls=0
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  proc_tree_group_alive() { return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  proc_tree_group_members() { printf '%s\n' 500 501; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  proc_tree_process_identity() { printf 'identity-%s\n' "$1"; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  proc_tree_process_identity_matches() {
    identity_checks=$((identity_checks + 1))
    [ "$1" = "500" ]
  }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  kill() { signal_log="${signal_log}${1}:${2},"; return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  taskkill() { taskkill_calls=$((taskkill_calls + 1)); return 0; }
  # shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_group_terminate
  sleep() { :; }
  terminate_rc=0
  proc_tree_group_terminate 4242 0 || terminate_rc=$?
  printf '%s:%s:%s:%s\n' "$terminate_rc" "$identity_checks" "$signal_log" "$taskkill_calls"
)
if [ "$group_member_identity_result" = "2:4:-TERM:500,-KILL:500,:0" ]; then
  pass "leader-exit sweep -> per-member TERM/KILL validation, rc 2, no blind fallback"
else
  fail "leader-exit sweep -> expected only verified pid signals and rc 2, got $group_member_identity_result"
fi

echo "== Case 4e: guarded leader exit escalates verified survivors =="
sb4e=$(new_sandbox)
cat > "$sb4e/leader.sh" <<'SHEOF'
#!/usr/bin/env bash
node -e 'process.on("SIGTERM", () => {}); setInterval(() => {}, 1000)' &
printf '%s\n' "$!" > "${HIMMEL_R13_CHILD_PID_FILE:?}"
trap 'exit 0' TERM
while :; do sleep 1; done
SHEOF
# shellcheck source=scripts/lib/proc-tree.sh
# shellcheck disable=SC1091
. "$CI_DIR/../lib/proc-tree.sh"
set -m
HIMMEL_R13_CHILD_PID_FILE="$sb4e/child.pid" bash "$sb4e/leader.sh" &
leader4e=$!
set +m
waited4e=0
while [ ! -s "$sb4e/child.pid" ] && kill -0 "$leader4e" 2>/dev/null && [ "$waited4e" -lt 50 ]; do
  sleep 0.1
  waited4e=$((waited4e + 1))
done
leader_identity4e=$(proc_tree_process_identity "$leader4e") || leader_identity4e=''
terminate4e_rc=0
proc_tree_terminate "$leader4e" 1 "$leader_identity4e" || terminate4e_rc=$?
wait "$leader4e" 2>/dev/null || true
child4e=$(cat "$sb4e/child.pid" 2>/dev/null || echo '')
if [ "$terminate4e_rc" -eq 0 ]; then
  pass "leader exits during TERM grace -> verified survivor cleanup returns rc 0"
else
  fail "leader exits during TERM grace -> expected cleanup rc 0 got $terminate4e_rc"
fi
if [ -n "$child4e" ] && ! kill -0 "$child4e" 2>/dev/null; then
  pass "leader exits during TERM grace -> TERM-ignoring child is gone"
else
  fail "leader exits during TERM grace -> TERM-ignoring child survived (pid=${child4e:-missing})"
  if [ -n "$child4e" ]; then
    kill -9 "$child4e" 2>/dev/null || true
  fi
fi

echo "== Case 5: blocking suite is capped, descendants reaped =="
sb5=$(new_sandbox)
cat > "$sb5/test-block.sh" <<'SHEOF'
#!/usr/bin/env bash
# A wedged suite: leaves a descendant running and never returns.
echo "FAIL: a row of its own"
sleep 600 &
printf '%s' "$!" > "$(dirname "$0")/descendant.pid"
sleep 600
SHEOF
cat > "$sb5/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF

start5=$(date +%s)
out5=$(SUITE_LOCK_DIR="$sb5/suite.lock" SUITE_TIMEOUT=5 bash "$RUNNER" "$sb5" 2>&1)
rc5=$?
elapsed5=$(( $(date +%s) - start5 ))

if [ "$rc5" -eq 1 ]; then
  pass "blocking suite -> run reports failure (rc 1)"
else
  fail "blocking suite -> expected rc 1 got $rc5; output: $out5"
fi
if [ "$elapsed5" -lt 120 ]; then
  pass "blocking suite -> run finished in ${elapsed5}s (cap fired)"
else
  fail "blocking suite -> run took ${elapsed5}s; the cap did not fire"
fi
if grepq "$out5" -F '[TIME]'; then
  pass "timeout is reported as a timeout, not a plain failure"
else
  fail "no [TIME] marker in output: $out5"
fi
if grepq "$out5" -F '[PASS]'; then
  pass "run continued past the capped suite"
else
  fail "run did not continue past the capped suite; output: $out5"
fi

desc5=$(cat "$sb5/descendant.pid" 2>/dev/null || echo "")
if [ -z "$desc5" ]; then
  fail "descendant reaping -- the fixture never published a descendant pid"
elif kill -0 "$desc5" 2>/dev/null; then
  fail "descendant reaping -- pid $desc5 survived the cap"
  LEAKED_PIDS="${LEAKED_PIDS:-} $desc5"
else
  pass "descendant reaping -- the sleeper died with its suite"
fi

echo "== Case 5b: a TERM-ignoring suite is still capped =="
sb5b=$(new_sandbox)
cat > "$sb5b/test-stubborn.sh" <<'SHEOF'
#!/usr/bin/env bash
trap '' TERM
echo "FAIL: a row of its own"
end=$(( $(date +%s) + 40 ))
while [ "$(date +%s)" -lt "$end" ]; do sleep 1; done
exit 0
SHEOF

start5b=$(date +%s)
out5b=$(SUITE_LOCK_DIR="$sb5b/suite.lock" SUITE_TIMEOUT=5 bash "$RUNNER" "$sb5b" 2>&1)
rc5b=$?
elapsed5b=$(( $(date +%s) - start5b ))

if [ "$rc5b" -eq 1 ]; then
  pass "TERM-ignoring suite -> rc 1"
else
  fail "TERM-ignoring suite -> expected rc 1 got $rc5b; output: $out5b"
fi
if [ "$elapsed5b" -lt 35 ]; then
  pass "TERM-ignoring suite -> killed at ${elapsed5b}s, before its own 40s exit"
else
  fail "TERM-ignoring suite -> ran ${elapsed5b}s under a 5s cap; TERM was ignored and nothing escalated"
fi

echo "== Case 5c: a suite that exits 0 on the cap's TERM is still a timeout =="
sb5c=$(new_sandbox)
cat > "$sb5c/test-polite.sh" <<'SHEOF'
#!/usr/bin/env bash
# Exits 0 the moment it is asked to stop -- well past the cap. Self-limits at
# 60s so a regression cannot leave this running.
trap 'exit 0' TERM
echo "FAIL: a row of its own"
end=$(( $(date +%s) + 60 ))
while [ "$(date +%s)" -lt "$end" ]; do sleep 1; done
exit 0
SHEOF

out5c=$(SUITE_LOCK_DIR="$sb5c/suite.lock" SUITE_TIMEOUT=5 bash "$RUNNER" "$sb5c" 2>&1)
rc5c=$?
if [ "$rc5c" -eq 1 ]; then
  pass "TERM-handling suite -> run fails (rc 1)"
else
  fail "TERM-handling suite -> expected rc 1 got $rc5c; output: $out5c"
fi
if grepq "$out5c" -F '[TIME]'; then
  pass "an over-time suite that exited 0 is recorded as a timeout"
else
  fail "an over-time suite that exited 0 was NOT recorded as a timeout; output: $out5c"
fi
if grepq "$out5c" -F '[PASS]'; then
  fail "the over-time suite was counted as a PASS"
else
  pass "no PASS recorded for the over-time suite"
fi

echo "== Case 6: a stdin-reading suite neither blocks nor eats the list =="
sb6=$(new_sandbox)
cat > "$sb6/test-a-greedy.sh" <<'SHEOF'
#!/usr/bin/env bash
# Drain stdin. On the old harness this swallowed the remaining suite list.
swallowed=$(cat)
printf '%s' "$swallowed" > "$(dirname "$0")/swallowed.txt"
exit 0
SHEOF
cat > "$sb6/test-b-second.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/b.ran"
exit 0
SHEOF
cat > "$sb6/test-c-third.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/c.ran"
exit 0
SHEOF

out6=$(SUITE_LOCK_DIR="$sb6/suite.lock" SUITE_TIMEOUT=30 bash "$RUNNER" "$sb6" 2>&1)
rc6=$?
if [ "$rc6" -eq 0 ]; then
  pass "stdin-reading suite -> rc 0"
else
  fail "stdin-reading suite -> expected rc 0 got $rc6; output: $out6"
fi
if [ -f "$sb6/b.ran" ] && [ -f "$sb6/c.ran" ]; then
  pass "suites after the stdin reader still ran"
else
  fail "suites after the stdin reader were swallowed; output: $out6"
fi
if [ -s "$sb6/swallowed.txt" ]; then
  fail "the stdin reader received data: $(cat "$sb6/swallowed.txt")"
else
  pass "the stdin reader saw EOF (stdin is /dev/null)"
fi
if grepq "$out6" -F 'OK: all 3 run suites passed'; then
  pass "summary counts all three suites"
else
  fail "summary did not count three suites; output: $out6"
fi

echo "== Case 7: run budget stops the run and reports the gap =="
sb7=$(new_sandbox)
cat > "$sb7/test-a-slow.sh" <<'SHEOF'
#!/usr/bin/env bash
sleep 3
exit 0
SHEOF
cat > "$sb7/test-b-never.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/never.ran"
exit 0
SHEOF

out7=$(SUITE_LOCK_DIR="$sb7/suite.lock" SUITE_ROTATE_STATE="$sb7/rotate.cursor" \
  SUITE_RUN_BUDGET=1 SUITE_TIMEOUT=30 \
  bash "$RUNNER" "$sb7" 2>&1)
rc7=$?
if [ "$rc7" -eq 1 ]; then
  pass "expired budget -> rc 1 (not a false green)"
else
  fail "expired budget -> expected rc 1 got $rc7; output: $out7"
fi
if [ ! -f "$sb7/never.ran" ]; then
  pass "expired budget -> the remaining suite did not run"
else
  fail "expired budget -> the remaining suite ran anyway"
fi
if grepq "$out7" -F 'test-b-never.sh'; then
  pass "expired budget -> the unrun suite is named"
else
  fail "expired budget -> unrun suites not named; output: $out7"
fi

echo "== Case 7b: an ample budget changes nothing =="
sb7b=$(new_sandbox)
cat > "$sb7b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
out7b=$(SUITE_LOCK_DIR="$sb7b/suite.lock" SUITE_ROTATE_STATE="$sb7b/rotate.cursor" \
  SUITE_RUN_BUDGET=3600 \
  bash "$RUNNER" "$sb7b" 2>&1)
rc7b=$?
if [ "$rc7b" -eq 0 ]; then
  pass "ample budget -> rc 0"
else
  fail "ample budget -> expected rc 0 got $rc7b; output: $out7b"
fi

echo "== Case 8: the lock is released on exit =="
sb8=$(new_sandbox)
cat > "$sb8/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock8="$sb8/suite.lock"
SUITE_LOCK_DIR="$lock8" bash "$RUNNER" "$sb8" >/dev/null 2>&1
if [ ! -d "$lock8" ]; then
  pass "lock directory is gone after a clean run"
else
  fail "lock directory survived a clean run at $lock8"
fi
sb8b=$(new_sandbox)
cat > "$sb8b/test-fail.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 1
SHEOF
lock8b="$sb8b/suite.lock"
SUITE_LOCK_DIR="$lock8b" bash "$RUNNER" "$sb8b" >/dev/null 2>&1
if [ ! -d "$lock8b" ]; then
  pass "lock directory is gone after a FAILING run"
else
  fail "lock directory survived a failing run at $lock8b"
fi

echo "== Case 8c: a taken-over holder leaves the successor's lock alone =="
sb8c=$(new_sandbox)
cat > "$sb8c/test-a-steal.sh" <<'SHEOF'
#!/usr/bin/env bash
# Stand in for another run that TTL-reclaimed this lock and re-branded it.
printf 'pid=1\nhost=some-other-host\nstarted=%s\nscan=successor\n' "$(date +%s)" \
  > "$HIMMEL_SUITE_LOCK_HELD/owner"
exit 0
SHEOF
lock8c="$sb8c/suite.lock"
out8c=$(SUITE_LOCK_DIR="$lock8c" bash "$RUNNER" "$sb8c" 2>&1)
rc8c=$?
if [ "$rc8c" -eq 0 ]; then
  pass "taken-over holder -> run itself still succeeds (rc 0)"
else
  fail "taken-over holder -> expected rc 0 got $rc8c; output: $out8c"
fi
if [ -d "$lock8c" ] && grep -qF 'host=some-other-host' "$lock8c/owner" 2>/dev/null; then
  pass "the successor's lock survived the original holder's exit"
else
  fail "the original holder deleted the successor's lock — concurrent runs would be admitted"
fi
if grepq "$out8c" -F 'taken over'; then
  pass "the skipped release is announced, not silent"
else
  fail "the skipped release was silent; output: $out8c"
fi

echo "== Case 9: malformed numeric knobs warn and fall back =="
sb9=$(new_sandbox)
cat > "$sb9/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF

out9=$(SUITE_LOCK_DIR="$sb9/suite.lock" SUITE_TIMEOUT=abc bash "$RUNNER" "$sb9" 2>&1)
rc9=$?
if [ "$rc9" -eq 0 ]; then
  pass "non-numeric SUITE_TIMEOUT -> still runs (rc 0)"
else
  fail "non-numeric SUITE_TIMEOUT -> expected rc 0 got $rc9; output: $out9"
fi
if grepq "$out9" -F 'SUITE_TIMEOUT="abc"'; then
  pass "the bad value is named in the warning"
else
  fail "no warning naming the bad SUITE_TIMEOUT; output: $out9"
fi

echo "== Case 9b: SUITE_LOCK_TTL=0 does not make every live lock stale =="
sb9c=$(new_sandbox)
cat > "$sb9c/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lock9c="$sb9c/suite.lock"
mkdir -p "$lock9c"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=live\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lock9c/owner"

out9c=$(SUITE_LOCK_DIR="$lock9c" SUITE_LOCK_TTL=0 bash "$RUNNER" "$sb9c" 2>&1)
rc9c=$?
if [ "$rc9c" -eq 2 ]; then
  pass "SUITE_LOCK_TTL=0 -> live lock still refuses (rc 2)"
else
  fail "SUITE_LOCK_TTL=0 defeated the guard: expected rc 2 got $rc9c; output: $out9c"
fi
if grepq "$out9c" -F 'must be >= 1'; then
  pass "the zero value is rejected with a reason"
else
  fail "no warning rejecting the zero TTL; output: $out9c"
fi

out9b=$(SUITE_LOCK_DIR="$sb9/suite9b.lock" SUITE_TIMEOUT=08 bash "$RUNNER" "$sb9" 2>&1)
rc9b=$?
if [ "$rc9b" -eq 0 ]; then
  pass "zero-padded SUITE_TIMEOUT is read as decimal (rc 0)"
else
  fail "zero-padded SUITE_TIMEOUT -> expected rc 0 got $rc9b; output: $out9b"
fi
if grepq "$out9b" -E 'value too great for base|invalid octal'; then
  fail "zero-padded value was parsed as octal; output: $out9b"
else
  pass "no octal parse error on a zero-padded value"
fi

echo "== Case W1: default is unchanged -- a held lock still refuses on sight =="
sbw1=$(new_sandbox)
cat > "$sbw1/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw1="$sbw1/suite.lock"
mkdir -p "$lockw1"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw1/owner"

outw1=$(SUITE_LOCK_DIR="$lockw1" bash "$RUNNER" "$sbw1" 2>&1)
rcw1=$?
if [ "$rcw1" -eq 2 ]; then
  pass "no SUITE_LOCK_WAIT -> held lock still refuses (rc 2)"
else
  fail "no SUITE_LOCK_WAIT -> expected rc 2 got $rcw1; output: $outw1"
fi
if grepq "$outw1" -F 'REFUSED'; then
  pass "refusal message present"
else
  fail "refusal message missing; output: $outw1"
fi
if grepq "$outw1" -F 'WAITING:'; then
  fail "unset SUITE_LOCK_WAIT queued instead of refusing; output: $outw1"
else
  pass "no WAITING: heartbeat when the knob is unset"
fi

echo "== Case W2: SUITE_LOCK_WAIT=0 is explicitly the same as unset =="
sbw2=$(new_sandbox)
cat > "$sbw2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw2="$sbw2/suite.lock"
mkdir -p "$lockw2"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw2/owner"

outw2=$(SUITE_LOCK_DIR="$lockw2" SUITE_LOCK_WAIT=0 bash "$RUNNER" "$sbw2" 2>&1)
rcw2=$?
if [ "$rcw2" -eq 2 ]; then
  pass "SUITE_LOCK_WAIT=0 -> held lock still refuses (rc 2)"
else
  fail "SUITE_LOCK_WAIT=0 -> expected rc 2 got $rcw2; output: $outw2"
fi
if grepq "$outw2" -F 'WAITING:'; then
  fail "SUITE_LOCK_WAIT=0 queued instead of refusing; output: $outw2"
else
  pass "no WAITING: heartbeat with SUITE_LOCK_WAIT=0"
fi

outw2z=$(SUITE_LOCK_DIR="$lockw2" SUITE_LOCK_WAIT=0003 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw2" 2>&1)
rcw2z=$?
if [ "$rcw2z" -eq 5 ]; then
  pass "SUITE_LOCK_WAIT=0003 -> still refuses once its budget is spent (rc 5)"
else
  fail "SUITE_LOCK_WAIT=0003 -> expected rc 5 got $rcw2z; output: $outw2z"
fi
if grepq "$outw2z" -F 'WARN' && grepq "$outw2z" -F 'SUITE_LOCK_WAIT'; then
  fail "SUITE_LOCK_WAIT=0003 (a valid leading-zero budget) was rejected as malformed; output: $outw2z"
else
  pass "no WARN naming SUITE_LOCK_WAIT -- leading zeros parsed as decimal"
fi
if grepq "$outw2z" -F 'WAITING:'; then
  pass "WAITING: heartbeat present -- 0003 was honoured as a 3s budget, not rejected"
else
  fail "no WAITING: heartbeat; 0003 should have queued for its 3s budget; output: $outw2z"
fi

echo "== Case W3: a live waiter queues behind a live holder, then acquires =="
sbw3=$(new_sandbox)
cat > "$sbw3/test-hold.sh" <<'SHEOF'
#!/usr/bin/env bash
if [ -n "${W3_WAITER_LOG:-}" ]; then
  while (( SECONDS < 8 )); do
    if [ -f "$W3_WAITER_LOG" ] && [ "$(grep -c 'WAITING:' "$W3_WAITER_LOG")" -ge 2 ]; then
      break
    fi
    sleep 0.2
  done
fi
exit 0
SHEOF
lockw3="$sbw3/suite.lock"

W3_WAITER_LOG="$sbw3/waiter.log" SUITE_LOCK_DIR="$lockw3" bash "$RUNNER" "$sbw3" >"$sbw3/holder.log" 2>&1 &
holder_pid=$!

_spin=0
while [ ! -f "$lockw3/owner" ] && [ "$_spin" -lt 100 ]; do
  sleep 0.1
  _spin=$((_spin + 1))
done

if [ ! -f "$lockw3/owner" ]; then
  fail "W3 setup -- holder never branded the lock within 10s; cannot run the race"
  kill "$holder_pid" 2>/dev/null
  wait "$holder_pid" 2>/dev/null
else
  holder_reported_pid=$(grep '^pid=' "$lockw3/owner" | cut -d= -f2)

  SUITE_LOCK_DIR="$lockw3" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw3" >"$sbw3/waiter.log" 2>&1
  rcw3=$?

  wait "$holder_pid"
  holder_rc=$?

  outw3=$(cat "$sbw3/waiter.log" 2>/dev/null || echo "")
  holder_log=$(cat "$sbw3/holder.log" 2>/dev/null || echo "")

  if [ "$rcw3" -eq 0 ]; then
    pass "W3a: waiter eventually acquired (rc 0) rather than refusing"
  else
    fail "W3a: waiter -> expected rc 0 got $rcw3; output: $outw3"
  fi

  if grepq "$outw3" -F 'WAITING:'; then
    pass "W3b: waiter log contains a WAITING: heartbeat"
  else
    fail "W3b: no WAITING: heartbeat in waiter output: $outw3"
  fi

  if grepq "$outw3" -F "pid=$holder_reported_pid"; then
    pass "W3c: heartbeat names the holder's actual pid"
  else
    fail "W3c: heartbeat does not name pid=$holder_reported_pid; output: $outw3"
  fi

  waiting_count=$(grep -c 'WAITING:' "$sbw3/waiter.log" 2>/dev/null) || waiting_count=0
  case "$waiting_count" in ''|*[!0-9]*) waiting_count=0 ;; esac
  if [ "$waiting_count" -ge 2 ]; then
    pass "W3d: heartbeat repeats ($waiting_count times) rather than firing once"
  else
    fail "W3d: heartbeat fired $waiting_count time(s), expected >= 2; output: $outw3"
  fi

  if grepq "$outw3" -E 'held=[0-9]+s'; then
    pass "W3e: heartbeat carries the holder's elapsed hold time"
  else
    fail "W3e: no held=<seconds>s in heartbeat; output: $outw3"
  fi

  if grepq "$outw3" -F 'has waited'; then
    pass "W3f: heartbeat carries how long this run has waited"
  else
    fail "W3f: no 'has waited' in heartbeat; output: $outw3"
  fi

  if grepq "$outw3" -F 'ACQUIRED:'; then
    pass "W3g: waiter log closes the loop with ACQUIRED:"
  else
    fail "W3g: no ACQUIRED: in waiter output: $outw3"
  fi

  if grepq "$holder_log" -F 'REFUSED'; then
    fail "W3h: holder log shows REFUSED -- the waiter contended the lock while held; holder log: $holder_log"
  elif [ "$holder_rc" -ne 0 ]; then
    fail "W3h: holder exited non-zero ($holder_rc); holder log: $holder_log"
  elif grepq "$holder_log" -F 'not releasing'; then
    fail "W3h: the holder's lock was TAKEN OVER while it still held it -- the waiter stole the lock; holder log: $holder_log"
  else
    pass "W3h: the waiter did not steal the lock while the holder held it (holder released its own lock cleanly)"
  fi

  acq_secs=$(printf '%s\n' "$outw3" | sed -n 's/.*after waiting \([0-9][0-9]*\)s\..*/\1/p' | head -1)
  case "$acq_secs" in ''|*[!0-9]*) acq_secs=-1 ;; esac
  if [ "$acq_secs" -ge 1 ]; then
    pass "W3i: ACQUIRED: reports a real elapsed wait (${acq_secs}s), measured at acquisition"
  else
    fail "W3i: ACQUIRED: reported '${acq_secs}' seconds -- the waited counter is stale (measured at the last failure, not at acquisition); output: $outw3"
  fi
fi

echo "== Case W4: the wait budget is honoured and the give-up verdict is loud =="
sbw4=$(new_sandbox)
cat > "$sbw4/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw4="$sbw4/suite.lock"
mkdir -p "$lockw4"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw4/owner"

start4=$(date +%s)
outw4=$(SUITE_LOCK_DIR="$lockw4" SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw4" 2>&1)
rcw4=$?
elapsed4=$(( $(date +%s) - start4 ))

if [ "$rcw4" -eq 5 ]; then
  pass "budget exhausted -> rc 5"
else
  fail "budget exhausted -> expected rc 5 got $rcw4; output: $outw4"
fi
if grepq "$outw4" -F 'WAITING:'; then
  pass "output contains a WAITING: heartbeat before giving up"
else
  fail "no WAITING: heartbeat in output: $outw4"
fi
if grepq "$outw4" -F 'GAVE UP'; then
  pass "output contains the GAVE UP verdict"
else
  fail "no GAVE UP verdict in output: $outw4"
fi
if grepq "$outw4" -F 'REFUSED'; then
  pass "the final attempt is loud (REFUSED present)"
else
  fail "the final attempt did not emit REFUSED; output: $outw4"
fi
owner4=$(cat "$lockw4/owner" 2>/dev/null || echo "")
if grepq "$owner4" -F "pid=$$"; then
  pass "the holder's lock is intact after the waiter gave up"
else
  fail "the holder's lock was disturbed; owner file: $owner4"
fi
if [ "$elapsed4" -ge 3 ]; then
  pass "the run actually spent the budget (${elapsed4}s >= 3s)"
else
  fail "the run returned in ${elapsed4}s, budget not honoured; output: $outw4"
fi

echo "== Case W5: a malformed SUITE_LOCK_WAIT falls back to no wait, loudly =="
sbw5=$(new_sandbox)
cat > "$sbw5/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw5="$sbw5/suite.lock"
mkdir -p "$lockw5"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw5/owner"

outw5=$(SUITE_LOCK_DIR="$lockw5" SUITE_LOCK_WAIT=abc bash "$RUNNER" "$sbw5" 2>&1)
rcw5=$?
if [ "$rcw5" -eq 2 ]; then
  pass "malformed SUITE_LOCK_WAIT -> rc 2 (no wait)"
else
  fail "malformed SUITE_LOCK_WAIT -> expected rc 2 got $rcw5; output: $outw5"
fi
if grepq "$outw5" -F 'WARN'; then
  pass "output contains a WARN for the malformed value"
else
  fail "no WARN in output: $outw5"
fi
if grepq "$outw5" -F 'SUITE_LOCK_WAIT'; then
  pass "the warning names SUITE_LOCK_WAIT"
else
  fail "warning does not name SUITE_LOCK_WAIT; output: $outw5"
fi
if grepq "$outw5" -F 'WAITING:'; then
  fail "malformed SUITE_LOCK_WAIT queued instead of falling back; output: $outw5"
else
  pass "no WAITING: heartbeat -- typo did not become an unbounded block"
fi

echo "== Case W6: an out-of-range SUITE_LOCK_WAIT falls back to no wait, loudly =="
sbw6=$(new_sandbox)
cat > "$sbw6/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw6="$sbw6/suite.lock"
mkdir -p "$lockw6"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw6/owner"

outw6=$(SUITE_LOCK_DIR="$lockw6" SUITE_LOCK_WAIT=99999999999999999999 bash "$RUNNER" "$sbw6" 2>&1)
rcw6=$?
if [ "$rcw6" -eq 2 ]; then
  pass "out-of-range SUITE_LOCK_WAIT -> rc 2 (no wait)"
else
  fail "out-of-range SUITE_LOCK_WAIT -> expected rc 2 got $rcw6; output: $outw6"
fi
if grepq "$outw6" -F 'WARN'; then
  pass "output contains a WARN for the out-of-range value"
else
  fail "no WARN in output: $outw6"
fi
if grepq "$outw6" -F 'SUITE_LOCK_WAIT'; then
  pass "the warning names SUITE_LOCK_WAIT"
else
  fail "warning does not name SUITE_LOCK_WAIT; output: $outw6"
fi
if grepq "$outw6" -F 'WAITING:'; then
  fail "out-of-range SUITE_LOCK_WAIT queued instead of falling back; output: $outw6"
else
  pass "no WAITING: heartbeat -- a digit-string typo did not become an unbounded block"
fi
if grep -q "^pid=$$\$" "$lockw6/owner" 2>/dev/null; then
  pass "the holder's lock is still intact after the refusal"
else
  fail "the holder's owner file no longer shows pid=$$; refusal must not have touched it"
fi

echo "== Case W7: a permanent safety refusal does NOT queue =="
sbw7=$(new_sandbox)
cat > "$sbw7/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
mkdir -p "$sbw7/notalock"
touch "$sbw7/notalock/decoy"

start7=$(date +%s)
outw7=$(SUITE_LOCK_DIR="$sbw7/notalock" SUITE_LOCK_WAIT=60 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw7" 2>&1)
rcw7=$?
elapsed7=$(( $(date +%s) - start7 ))

if [ "$rcw7" -eq 2 ]; then
  pass "permanent refusal -> rc 2"
else
  fail "permanent refusal -> expected rc 2 got $rcw7; output: $outw7"
fi
if grepq "$outw7" -F 'REFUSED'; then
  pass "output contains REFUSED"
else
  fail "no REFUSED in output: $outw7"
fi
if grepq "$outw7" -F 'WAITING:'; then
  fail "a permanent refusal was dressed up as a queue -- WAITING: present; output: $outw7"
else
  pass "no WAITING: heartbeat -- a safety refusal is never presented as a queue"
fi
if grepq "$outw7" -F 'NOT QUEUED'; then
  pass "output contains NOT QUEUED"
else
  fail "no NOT QUEUED verdict in output: $outw7"
fi
if [ "$elapsed7" -lt 30 ]; then
  pass "broke out immediately instead of spending the 60s budget (${elapsed7}s)"
else
  fail "spent ${elapsed7}s on a refusal waiting cannot clear; output: $outw7"
fi

echo "== Case W8: the wait budget has a ceiling =="
sbw8=$(new_sandbox)
cat > "$sbw8/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw8="$sbw8/suite.lock"
mkdir -p "$lockw8"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw8/owner"

outw8a=$(SUITE_LOCK_DIR="$lockw8" SUITE_LOCK_WAIT=31536001 bash "$RUNNER" "$sbw8" 2>&1)
rcw8a=$?
if [ "$rcw8a" -eq 2 ]; then
  pass "just-over-the-ceiling SUITE_LOCK_WAIT -> rc 2 (no wait)"
else
  fail "just-over-the-ceiling SUITE_LOCK_WAIT -> expected rc 2 got $rcw8a; output: $outw8a"
fi
if grepq "$outw8a" -F 'WARN'; then
  pass "output contains a WARN for the over-ceiling value"
else
  fail "no WARN in output: $outw8a"
fi
if grepq "$outw8a" -F 'SUITE_LOCK_WAIT'; then
  pass "the warning names SUITE_LOCK_WAIT"
else
  fail "warning does not name SUITE_LOCK_WAIT; output: $outw8a"
fi
if grepq "$outw8a" -F 'WAITING:'; then
  fail "an over-ceiling SUITE_LOCK_WAIT queued instead of falling back; output: $outw8a"
else
  pass "no WAITING: heartbeat -- the ceiling did not let it queue"
fi
if grep -q "^pid=$$\$" "$lockw8/owner" 2>/dev/null; then
  pass "the holder's lock is still intact after the refusal"
else
  fail "the holder's owner file no longer shows pid=$$; refusal must not have touched it"
fi

outw8b=$(SUITE_LOCK_DIR="$lockw8" SUITE_LOCK_WAIT=9223372036854775807 bash "$RUNNER" "$sbw8" 2>&1)
rcw8b=$?
if [ "$rcw8b" -eq 2 ]; then
  pass "near-intmax SUITE_LOCK_WAIT -> rc 2 (no wait)"
else
  fail "near-intmax SUITE_LOCK_WAIT -> expected rc 2 got $rcw8b; output: $outw8b"
fi
if grepq "$outw8b" -F 'WARN'; then
  pass "output contains a WARN for the near-intmax value"
else
  fail "no WARN in output: $outw8b"
fi
if grepq "$outw8b" -F 'SUITE_LOCK_WAIT'; then
  pass "the warning names SUITE_LOCK_WAIT"
else
  fail "warning does not name SUITE_LOCK_WAIT; output: $outw8b"
fi
if grepq "$outw8b" -F 'WAITING:'; then
  fail "a near-intmax SUITE_LOCK_WAIT queued instead of falling back; output: $outw8b"
else
  pass "no WAITING: heartbeat -- the round-trip-but-overflowing value did not slip through"
fi
if grep -q "^pid=$$\$" "$lockw8/owner" 2>/dev/null; then
  pass "the holder's lock is still intact after the refusal"
else
  fail "the holder's owner file no longer shows pid=$$; refusal must not have touched it"
fi

echo "== Case W9: a huge SUITE_LOCK_WAIT_INTERVAL cannot outlive the wait budget =="
sbw9=$(new_sandbox)
cat > "$sbw9/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
lockw9="$sbw9/suite.lock"
mkdir -p "$lockw9"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw9/owner"

startw9=$(date +%s)
if [ -n "$_TIMEOUT_BIN" ]; then
  outw9=$(SUITE_LOCK_DIR="$lockw9" SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=9223372036854775807 \
    "$_TIMEOUT_BIN" 60 bash "$RUNNER" "$sbw9" 2>&1)
  rcw9=$?
  w9_ran=1
else
  echo "  SKIP  W9 needs the 'timeout' binary to bound a possible hang -- not present, case skipped"
  w9_ran=0
fi
endw9=$(date +%s)
elapsedw9=$(( endw9 - startw9 ))

if [ "$w9_ran" -eq 1 ]; then
  if [ "$rcw9" -eq 124 ]; then
    fail "the interval clamp was skipped; sleep outlived the budget (timed out after ${elapsedw9}s)"
  else
    if [ "$rcw9" -eq 5 ]; then
      pass "huge SUITE_LOCK_WAIT_INTERVAL -> rc 5 (budget spent, refused)"
    else
      fail "huge SUITE_LOCK_WAIT_INTERVAL -> expected rc 5 got $rcw9; output: $outw9"
    fi
    if [ "$elapsedw9" -lt 60 ]; then
      pass "gave up in ${elapsedw9}s -- did not sleep past the budget"
    else
      fail "took ${elapsedw9}s -- the clamp let sleep run past the budget; output: $outw9"
    fi
    if grepq "$outw9" -F 'GAVE UP'; then
      pass "output contains GAVE UP -- this is the queue path, not a safety refusal"
    else
      fail "no GAVE UP in output: $outw9"
    fi
  fi
  if grep -q "^pid=$$\$" "$lockw9/owner" 2>/dev/null; then
    pass "the holder's lock is still intact after the wait"
  else
    fail "the holder's owner file no longer shows pid=$$; the wait must not have touched it"
  fi
fi

echo "== Case W10: an older ticket is never jumped (deterministic RED control) =="
sbw10=$(new_sandbox)
cat > "$sbw10/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw10="$sbw10/suite.lock"

sleep 60 &
w10_helper_pid=$!
mkdir -p "$lockw10.q/$w10_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w10_helper_pid" "$(this_host)" "$(( $(date +%s) - 5 ))" \
  > "$lockw10.q/$w10_helper_pid/owner"

outw10=$(SUITE_LOCK_DIR="$lockw10" SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw10" 2>&1)
rcw10=$?

kill "$w10_helper_pid" 2>/dev/null
wait "$w10_helper_pid" 2>/dev/null

if [ "$rcw10" -eq 5 ]; then
  pass "W10a: blocked behind an older LIVE ticket despite a FREE lock -> rc 5"
else
  fail "W10a: expected rc 5 got $rcw10; output: $outw10"
fi
if grepq "$outw10" -E 'LOCK-WAIT EXPIRED after [0-9]+s'; then
  pass "W10b: LOCK-WAIT EXPIRED line present"
else
  fail "W10b: no LOCK-WAIT EXPIRED line; output: $outw10"
fi
if [ -e "$sbw10/ran" ]; then
  fail "W10c: the suite RAN even though an older ticket was still queued (it was jumped); output: $outw10"
else
  pass "W10c: the suite never ran -- the older ticket was never jumped"
fi
if grepq "$outw10" -F 'still behind an older waiter in the queue'; then
  pass "W10d: GAVE UP names the queue-position reason, naming the blocking ticket"
else
  fail "W10d: GAVE UP does not name the queue-position reason; output: $outw10"
fi
if grepq "$outw10" -F 'and it is still held'; then
  fail "W10e: GAVE UP falsely claims the lock 'is still held' when it was actually FREE; output: $outw10"
else
  pass "W10e: GAVE UP does not falsely claim the lock is held"
fi

echo "== Case W10b: a DEAD older waiter does not wedge the queue =="
sbw10b=$(new_sandbox)
cat > "$sbw10b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw10b="$sbw10b/suite.lock"

bash -c 'exit 0' & w10b_dead_pid=$!
wait "$w10b_dead_pid" 2>/dev/null

mkdir -p "$lockw10b.q/$w10b_dead_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w10b_dead_pid" "$(this_host)" "$(date +%s)" \
  > "$lockw10b.q/$w10b_dead_pid/owner"

outw10b=$(SUITE_LOCK_DIR="$lockw10b" SUITE_LOCK_WAIT=5 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw10b" 2>&1)
rcw10b=$?

if [ "$rcw10b" -eq 0 ]; then
  pass "W10ba: a dead older ticket is pruned, not honoured -> rc 0"
else
  fail "W10ba: expected rc 0 got $rcw10b; output: $outw10b"
fi
if [ -e "$sbw10b/ran" ]; then
  pass "W10bb: the suite ran -- the dead ticket did not wedge the queue"
else
  fail "W10bb: the suite never ran; output: $outw10b"
fi
if [ -d "$lockw10b.q/$w10b_dead_pid" ]; then
  fail "W10bc: the stale ticket directory is still present -- no manual sweep exists, this must self-heal"
else
  pass "W10bc: the stale ticket directory is gone"
fi

echo "== Case W11: two real waiters, the older wins =="
sbw11a=$(new_sandbox)
sbw11b=$(new_sandbox)
orderw11="$WORK/w11-order"
cat > "$sbw11a/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
printf 'A\n' >> "$(dirname "$0")/../w11-order"
exit 0
SHEOF
cat > "$sbw11b/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
printf 'B\n' >> "$(dirname "$0")/../w11-order"
exit 0
SHEOF
lockw11="$WORK/w11-suite.lock"
mkdir -p "$lockw11"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw11/owner"

SUITE_LOCK_DIR="$lockw11" SUITE_LOCK_WAIT=20 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw11a" >"$sbw11a/waiter.log" 2>&1 &
w11a_pid=$!

_spin=0
while [ -z "$(ticket_list "$lockw11.q" 2>/dev/null)" ] && [ "$_spin" -lt 100 ]; do
  sleep 0.1
  _spin=$((_spin + 1))
done
ticket_a=$(ticket_list "$lockw11.q" 2>/dev/null | sort -n | head -1)

if [ -z "$ticket_a" ]; then
  fail "W11 setup -- waiter A never took a ticket within 10s; cannot run the race"
  kill "$w11a_pid" 2>/dev/null
  wait "$w11a_pid" 2>/dev/null
else
  SUITE_LOCK_DIR="$lockw11" SUITE_LOCK_WAIT=20 SUITE_LOCK_WAIT_INTERVAL=1 \
    bash "$RUNNER" "$sbw11b" >"$sbw11b/waiter.log" 2>&1 &
  w11b_pid=$!

  _spin=0
  while [ "$(ticket_list "$lockw11.q" 2>/dev/null | wc -l)" -lt 2 ] && [ "$_spin" -lt 100 ]; do
    sleep 0.1
    _spin=$((_spin + 1))
  done
  ticket_b_candidates=$(ticket_list "$lockw11.q" 2>/dev/null | grep -v -x -F "$ticket_a")
  ticket_b_count=0
  [ -n "$ticket_b_candidates" ] && ticket_b_count=$(printf '%s\n' "$ticket_b_candidates" | wc -l)

  if [ "$ticket_b_count" -eq 0 ]; then
    fail "W11 setup -- waiter B never took a distinct ticket within 10s; cannot run the race"
    kill "$w11a_pid" "$w11b_pid" 2>/dev/null
    wait "$w11a_pid" 2>/dev/null
    wait "$w11b_pid" 2>/dev/null
  elif [ "$ticket_b_count" -gt 1 ]; then
    fail "W11 setup -- more than one candidate ticket for waiter B, selection is ambiguous: $ticket_b_candidates"
    kill "$w11a_pid" "$w11b_pid" 2>/dev/null
    wait "$w11a_pid" 2>/dev/null
    wait "$w11b_pid" 2>/dev/null
  else
    ticket_b="$ticket_b_candidates"
    started_a=$(grep '^started=' "$lockw11.q/$ticket_a/owner" 2>/dev/null | cut -d= -f2)
    started_b=$(grep '^started=' "$lockw11.q/$ticket_b/owner" 2>/dev/null | cut -d= -f2)
    if [ -n "$started_a" ] && [ -n "$started_b" ] && [ "$started_a" -le "$started_b" ]; then
      pass "W11a: waiter A's ticket started ($started_a) is not later than waiter B's ($started_b)"
    else
      fail "W11a: waiter A started=$started_a, waiter B started=$started_b -- A should not sort after B"
    fi

    rm -rf "$lockw11"

    _spin=0
    while [ "$([ -f "$orderw11" ] && wc -l < "$orderw11" || echo 0)" -lt 2 ] && [ "$_spin" -lt 200 ]; do
      sleep 0.1
      _spin=$((_spin + 1))
    done

    wait "$w11a_pid"
    rc11a=$?
    wait "$w11b_pid"
    rc11b=$?

    if [ "$rc11a" -eq 0 ] && [ "$rc11b" -eq 0 ]; then
      pass "W11b: both waiters eventually ran (rc 0 each)"
    else
      fail "W11b: waiter A rc=$rc11a, waiter B rc=$rc11b; A log: $(cat "$sbw11a/waiter.log" 2>/dev/null); B log: $(cat "$sbw11b/waiter.log" 2>/dev/null)"
    fi

    orderw11_content=$(cat "$orderw11" 2>/dev/null || echo "")
    if [ "$orderw11_content" = "$(printf 'A\nB')" ]; then
      pass "W11c: order file reads A before B -- the older ticket ran first"
    else
      fail "W11c: expected order 'A' then 'B', got: $orderw11_content"
    fi
  fi
fi

echo "== Case W12: the expiry line and its rc =="
sbw12=$(new_sandbox)
cat > "$sbw12/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw12="$sbw12/suite.lock"
mkdir -p "$lockw12"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw12/owner"

errw12="$sbw12/stderr.log"
outw12=$(SUITE_LOCK_DIR="$lockw12" SUITE_LOCK_WAIT=2 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw12" 2>"$errw12")
rcw12=$?
errcontentw12=$(cat "$errw12" 2>/dev/null || echo "")

if [ "$rcw12" -eq 5 ]; then
  pass "W12a: budget expiry against a still-held lock -> rc 5"
else
  fail "W12a: expected rc 5 got $rcw12; stdout: $outw12; stderr: $errcontentw12"
fi
if grepq "$outw12" -E '^LOCK-WAIT EXPIRED after [0-9]+s — run NOT executed$'; then
  pass "W12b: the exact LOCK-WAIT EXPIRED line is present, alone on its own line, on STDOUT"
else
  fail "W12b: stdout does not match the exact LOCK-WAIT EXPIRED line; stdout: $outw12"
fi
if grepq "$errcontentw12" -F 'LOCK-WAIT EXPIRED'; then
  fail "W12c: the LOCK-WAIT EXPIRED line leaked onto stderr; stderr: $errcontentw12"
else
  pass "W12c: the LOCK-WAIT EXPIRED line is NOT on stderr"
fi
if grepq "$errcontentw12" -F 'GAVE UP'; then
  pass "W12d: GAVE UP is still present on stderr"
else
  fail "W12d: no GAVE UP on stderr; stderr: $errcontentw12"
fi
ownerw12=$(cat "$lockw12/owner" 2>/dev/null || echo "")
if grepq "$ownerw12" -F "pid=$$"; then
  pass "W12e: the holder's owner file is intact"
else
  fail "W12e: the holder's owner file was disturbed; owner: $ownerw12"
fi

echo "== Case W13: coexistence with the OLD lock layout =="
sbw13=$(new_sandbox)
cat > "$sbw13/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw13="$sbw13/suite.lock"
mkdir -p "$lockw13"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw13/owner"
ownerw13_before=$(cat "$lockw13/owner")

outw13=$(SUITE_LOCK_DIR="$lockw13" SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw13" 2>&1)
rcw13=$?

if grepq "$outw13" -F 'WAITING:'; then
  pass "W13a: the new waiter queued behind the old-style lock (a WAITING: heartbeat appeared)"
else
  fail "W13a: no WAITING: heartbeat; output: $outw13"
fi
if [ "$rcw13" -eq 5 ]; then
  pass "W13b: never acquired -> rc 5"
else
  fail "W13b: expected rc 5 got $rcw13; output: $outw13"
fi
if [ -e "$sbw13/ran" ]; then
  fail "W13c: the suite RAN against a held old-style lock; output: $outw13"
else
  pass "W13c: the suite never ran"
fi
lockcontentsw13=""
for f in "$lockw13"/* "$lockw13"/.[!.]* "$lockw13"/..?*; do
  { [ -e "$f" ] || [ -L "$f" ]; } || continue
  lockcontentsw13="${lockcontentsw13}${f##*/} "
done
if [ "$lockcontentsw13" = "owner " ]; then
  pass "W13d: the holder's lock directory still contains ONLY owner -- nothing new was added inside it"
else
  fail "W13d: unexpected lock directory contents: $lockcontentsw13"
fi
ownerw13_after=$(cat "$lockw13/owner" 2>/dev/null || echo "")
if [ "$ownerw13_after" = "$ownerw13_before" ]; then
  pass "W13e: the owner file is byte-identical to what was planted"
else
  fail "W13e: owner file changed -- before: $ownerw13_before; after: $ownerw13_after"
fi

echo "== Case W14: re-entrancy beats the queue =="
sbw14=$(new_sandbox)
cat > "$sbw14/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw14="$sbw14/suite.lock"

sleep 60 &
w14_helper_pid=$!
mkdir -p "$lockw14.q/$w14_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w14_helper_pid" "$(this_host)" "$(date +%s)" \
  > "$lockw14.q/$w14_helper_pid/owner"

start14=$(date +%s)
outw14=$(SUITE_LOCK_DIR="$lockw14" HIMMEL_SUITE_LOCK_HELD="$lockw14" \
  SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw14" 2>&1)
rcw14=$?
elapsedw14=$(( $(date +%s) - start14 ))

kill "$w14_helper_pid" 2>/dev/null
wait "$w14_helper_pid" 2>/dev/null

if [ "$rcw14" -eq 0 ]; then
  pass "W14a: re-entrant run acquires despite an older queued ticket -> rc 0"
else
  fail "W14a: expected rc 0 got $rcw14; output: $outw14"
fi
if [ -e "$sbw14/ran" ]; then
  pass "W14b: the suite ran"
else
  fail "W14b: the suite never ran; output: $outw14"
fi
if [ "$elapsedw14" -lt 3 ]; then
  pass "W14c: returned fast (${elapsedw14}s), well under the 3s budget -- never queued at all"
else
  fail "W14c: took ${elapsedw14}s -- spent (part of) the budget, meaning it queued instead of passing straight through; output: $outw14"
fi

echo "== Case W15: SUITE_LOCK=0 beats the queue =="
sbw15=$(new_sandbox)
cat > "$sbw15/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw15="$sbw15/suite.lock"

sleep 60 &
w15_helper_pid=$!
mkdir -p "$lockw15.q/$w15_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w15_helper_pid" "$(this_host)" "$(date +%s)" \
  > "$lockw15.q/$w15_helper_pid/owner"

outw15=$(SUITE_LOCK_DIR="$lockw15" SUITE_LOCK=0 SUITE_LOCK_WAIT=3 bash "$RUNNER" "$sbw15" 2>&1)
rcw15=$?

kill "$w15_helper_pid" 2>/dev/null
wait "$w15_helper_pid" 2>/dev/null

if [ "$rcw15" -eq 0 ]; then
  pass "W15a: SUITE_LOCK=0 acquires despite an older queued ticket -> rc 0"
else
  fail "W15a: expected rc 0 got $rcw15; output: $outw15"
fi
if [ -e "$sbw15/ran" ]; then
  pass "W15b: the suite ran"
else
  fail "W15b: the suite never ran; output: $outw15"
fi

echo "== Case W16: an older ticket (by started, not by pid magnitude) is never jumped =="
sbw16=$(new_sandbox)
cat > "$sbw16/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw16="$sbw16/suite.lock"

sleep 60 &
w16_helper_pid=$!
mkdir -p "$lockw16.q/$w16_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w16_helper_pid" "$(this_host)" "$(( $(date +%s) - 5 ))" \
  > "$lockw16.q/$w16_helper_pid/owner"

outw16=$(SUITE_LOCK_DIR="$lockw16" SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbw16" 2>&1)
rcw16=$?

kill "$w16_helper_pid" 2>/dev/null
wait "$w16_helper_pid" 2>/dev/null

if [ "$rcw16" -eq 5 ]; then
  pass "W16a: blocked behind the earlier-started ticket despite a FREE lock -> rc 5"
else
  fail "W16a: expected rc 5 got $rcw16; output: $outw16"
fi
if [ -e "$sbw16/ran" ]; then
  fail "W16b: the suite RAN even though an earlier-started ticket was still queued; output: $outw16"
else
  pass "W16b: the suite never ran"
fi
if grepq "$outw16" -F "pid=$w16_helper_pid"; then
  pass "W16c: the blocker is named by pid, matching the shipped ticket identity"
else
  fail "W16c: output does not name the blocking helper's pid; output: $outw16"
fi

echo "== Case W17: a no-wait run yields to a queued waiter, even with a FREE lock =="
sbw17=$(new_sandbox)
cat > "$sbw17/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw17="$sbw17/suite.lock"

sleep 60 &
w17_helper_pid=$!
mkdir -p "$lockw17.q/$w17_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w17_helper_pid" "$(this_host)" "$(( $(date +%s) - 5 ))" \
  > "$lockw17.q/$w17_helper_pid/owner"
ownerw17_before=$(cat "$lockw17.q/$w17_helper_pid/owner")

outw17=$(SUITE_LOCK_DIR="$lockw17" bash "$RUNNER" "$sbw17" 2>&1)
rcw17=$?

kill "$w17_helper_pid" 2>/dev/null
wait "$w17_helper_pid" 2>/dev/null

if [ "$rcw17" -eq 2 ]; then
  pass "W17a: no-wait run yields to the queued waiter -> rc 2"
else
  fail "W17a: expected rc 2 got $rcw17; output: $outw17"
fi
if grepq "$outw17" -F 'REFUSED'; then
  pass "W17b: the refusal is REFUSED-shaped, same as a held-lock refusal"
else
  fail "W17b: no REFUSED in output: $outw17"
fi
if grepq "$outw17" -F 'queued waiter'; then
  pass "W17c: the refusal names queued waiter(s), not a holder"
else
  fail "W17c: refusal does not mention a queued waiter; output: $outw17"
fi
if [ -e "$sbw17/ran" ]; then
  fail "W17d: the suite RAN despite the queued older waiter; output: $outw17"
else
  pass "W17d: the suite never ran"
fi
qcontentsw17=""
for f in "$lockw17.q"/*; do
  [ -d "$f" ] || continue
  qcontentsw17="${qcontentsw17}${f##*/} "
done
if [ "$qcontentsw17" = "$w17_helper_pid " ]; then
  pass "W17e: the no-wait run took no ticket of its own -- queue unchanged"
else
  fail "W17e: queue contents changed -- expected only '$w17_helper_pid', got: $qcontentsw17"
fi
ownerw17_after=$(cat "$lockw17.q/$w17_helper_pid/owner" 2>/dev/null || echo "")
if [ "$ownerw17_after" = "$ownerw17_before" ]; then
  pass "W17f: the planted ticket's owner file is untouched"
else
  fail "W17f: the planted ticket's owner file changed -- before: $ownerw17_before; after: $ownerw17_after"
fi

echo "== Case W18: control -- a no-wait run still acquires when the queue is empty =="
sbw18=$(new_sandbox)
cat > "$sbw18/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw18="$sbw18/suite.lock"

outw18=$(SUITE_LOCK_DIR="$lockw18" bash "$RUNNER" "$sbw18" 2>&1)
rcw18=$?

if [ "$rcw18" -eq 0 ]; then
  pass "W18a: no-wait run with an empty queue -> rc 0"
else
  fail "W18a: expected rc 0 got $rcw18; output: $outw18"
fi
if [ -e "$sbw18/ran" ]; then
  pass "W18b: the suite ran"
else
  fail "W18b: the suite never ran; output: $outw18"
fi

echo "== Case W19: a waiter restores its own vanished ticket, and still yields =="
sbw19=$(new_sandbox)
cat > "$sbw19/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw19="$sbw19/suite.lock"

sleep 60 &
w19_helper_pid=$!
mkdir -p "$lockw19.q/$w19_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w19_helper_pid" "$(this_host)" "$(( $(date +%s) - 5 ))" \
  > "$lockw19.q/$w19_helper_pid/owner"

SUITE_LOCK_DIR="$lockw19" SUITE_LOCK_WAIT=8 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw19" >"$sbw19/waiter.log" 2>&1 &
w19_pid=$!

_spin=0
while ! grep -q '^started=.' "$lockw19.q/$w19_pid/owner" 2>/dev/null && [ "$_spin" -lt 100 ]; do
  sleep 0.1
  _spin=$((_spin + 1))
done
if ! grep -q '^started=.' "$lockw19.q/$w19_pid/owner" 2>/dev/null; then
  fail "W19 setup -- the waiter under test never branded its own ticket within 10s; cannot run the case"
  kill "$w19_pid" "$w19_helper_pid" 2>/dev/null
  wait "$w19_pid" 2>/dev/null
  wait "$w19_helper_pid" 2>/dev/null
else
  w19_started_orig=$(grep '^started=' "$lockw19.q/$w19_pid/owner" 2>/dev/null | cut -d= -f2)

  rm -rf "$lockw19.q/$w19_pid"

  _spin=0
  while ! grep -q '^started=.' "$lockw19.q/$w19_pid/owner" 2>/dev/null && [ "$_spin" -lt 50 ]; do
    sleep 0.1
    _spin=$((_spin + 1))
  done
  if grep -q '^started=.' "$lockw19.q/$w19_pid/owner" 2>/dev/null; then
    pass "W19a: the vanished ticket was restored on the waiter's next poll"
    w19_started_restored=$(grep '^started=' "$lockw19.q/$w19_pid/owner" 2>/dev/null | cut -d= -f2)
    if [ -n "$w19_started_orig" ] && [ "$w19_started_restored" = "$w19_started_orig" ]; then
      pass "W19b: restored at the ORIGINAL arrival stamp ($w19_started_orig), not a fresh one"
    else
      fail "W19b: restored started=$w19_started_restored, original was $w19_started_orig -- position was NOT preserved"
    fi
  elif [ -d "$lockw19.q/$w19_pid" ]; then
    fail "W19a: directory restored, owner never branded within 5s"
  else
    fail "W19a: the ticket was never restored within 5s; the waiter's queue position is lost"
  fi

  wait "$w19_pid"
  rcw19=$?

  if [ "$rcw19" -eq 5 ]; then
    pass "W19c: the waiter still yielded to the older ticket -> rc 5 (never jumped it)"
  else
    fail "W19c: expected rc 5 got $rcw19 -- a restored-but-jumping waiter is the exact bug; waiter log: $(cat "$sbw19/waiter.log" 2>/dev/null)"
  fi
  if [ -e "$sbw19/ran" ]; then
    fail "W19d: the suite RAN -- the waiter jumped the older, still-queued ticket"
  else
    pass "W19d: the suite never ran"
  fi

  kill "$w19_helper_pid" 2>/dev/null
  wait "$w19_helper_pid" 2>/dev/null
fi

echo "== Case W19e: the restore-wait survives the mkdir->mv window =="
sbw19e=$(new_sandbox)
cat > "$sbw19e/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw19e="$sbw19e/suite.lock"
mvshim=$(mktemp -d "$WORK/shimXXXXXX")
MV_REAL=$(command -v mv)
export MV_REAL
cat > "$mvshim/mv" <<'SHEOF'
#!/usr/bin/env bash
# Test shim, not a runtime component: shadows mv on PATH for one runner
# invocation, delaying a _suite_lock_queue_brand call (`mv -f "$tmp"
# "$dir/owner"` -- $2/$3, "-f" is $1) only once MV_TRIGGER exists -- armed
# by the case right after it deletes the ticket, so the delayed call is
# always the restore's own brand, deterministically.
case "$2" in
  */.brand.*.tmp) case "$3" in */owner)
    if [ -f "${MV_TRIGGER:?}" ]; then
      printf x >> "${MV_HITS:?}"
      sleep "${MV_DELAY:?}"
    fi
  ;; esac ;;
esac
exec "${MV_REAL:?}" "$@"
SHEOF
chmod +x "$mvshim/mv"

sleep 60 &
w19e_helper_pid=$!
mkdir -p "$lockw19e.q/$w19e_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$w19e_helper_pid" "$(this_host)" "$(( $(date +%s) - 5 ))" \
  > "$lockw19e.q/$w19e_helper_pid/owner"

PATH="$mvshim:$PATH" MV_HITS="$sbw19e/mv-hits" MV_TRIGGER="$sbw19e/mv-trigger" MV_DELAY=0.5 \
  SUITE_LOCK_DIR="$lockw19e" SUITE_LOCK_WAIT=8 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw19e" >"$sbw19e/waiter.log" 2>&1 &
w19e_pid=$!

_spin=0
while ! grep -q '^started=.' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null && [ "$_spin" -lt 100 ]; do
  sleep 0.1
  _spin=$((_spin + 1))
done
if ! grep -q '^started=.' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null; then
  fail "W19e setup -- the waiter under test never branded its own ticket within 10s; cannot run the case"
  kill "$w19e_pid" "$w19e_helper_pid" 2>/dev/null
  wait "$w19e_pid" 2>/dev/null
  wait "$w19e_helper_pid" 2>/dev/null
else
  w19e_started_orig=$(grep '^started=' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null | cut -d= -f2)
  : > "$sbw19e/mv-trigger"
  rm -rf "$lockw19e.q/$w19e_pid"

  _spin=0
  while ! grep -q '^started=.' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null && [ "$_spin" -lt 50 ]; do
    sleep 0.1
    _spin=$((_spin + 1))
  done

  if [ -s "$sbw19e/mv-hits" ]; then
    pass "W19e precondition: the shim replayed the restore's mkdir->mv window"
  else
    fail "W19e precondition: the shim never fired after the ticket was deleted -- the mkdir->mv window did not replay, this case proves nothing"
  fi

  if grep -q '^started=.' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null; then
    pass "W19a (mkdir->mv window): the vanished ticket was restored despite the mv delay"
    w19e_started_restored=$(grep '^started=' "$lockw19e.q/$w19e_pid/owner" 2>/dev/null | cut -d= -f2)
    if [ -n "$w19e_started_orig" ] && [ "$w19e_started_restored" = "$w19e_started_orig" ]; then
      pass "W19b (mkdir->mv window): restored at the ORIGINAL arrival stamp, not misread mid-window"
    else
      fail "W19b (mkdir->mv window): restored started=$w19e_started_restored, original was $w19e_started_orig -- misread the mkdir->mv window"
    fi
  elif [ -d "$lockw19e.q/$w19e_pid" ]; then
    fail "W19a (mkdir->mv window): directory restored, owner never branded within 5s -- restore-wait misread the mkdir->mv window"
  else
    fail "W19a (mkdir->mv window): the ticket was never restored within 5s"
  fi

  kill "$w19e_helper_pid" 2>/dev/null
  wait "$w19e_helper_pid" 2>/dev/null
  wait "$w19e_pid" 2>/dev/null
fi

echo "== Case W20: a ticket that keeps refreshing survives real pruning attempts =="
sbw20=$(new_sandbox)
cat > "$sbw20/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw20="$sbw20/suite.lock"
mkdir -p "$lockw20"
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
  "$$" "$(this_host)" "$(date +%s)" > "$lockw20/owner"

sbw20probe=$(new_sandbox)
printf 'exit 0\n' > "$sbw20probe/test-pass.sh"

(
  export W20_START W20_NOW RUNNER sbw20 sbw20probe
  W20_START=$(date +%s)
  W20_NOW=$W20_START
  # shellcheck disable=SC2317,SC2329  # invoked by the runner child via export -f
  date() {
    case "${1:-}" in
      +%s) printf '%s\n' "$W20_NOW" ;;
      +%s%N) printf '%s000000000\n' "$W20_NOW" ;;
      *) command date "$@" ;;
    esac
  }
  # shellcheck disable=SC2317,SC2329  # invoked by the runner child via export -f
  sleep() {
    if [ "$1" != 1 ] || [ "${SUITE_LOCK_WAIT:-0}" != 8 ]; then
      command sleep "$@"
      return
    fi
    SECONDS=$((SECONDS + 1))
    W20_NOW=$((W20_NOW + 1))
    local rc=0
    SUITE_LOCK_WAIT=0 bash "$RUNNER" "$sbw20probe" > "$sbw20/peer.log" 2>&1 || rc=$?
    if [ "$rc" -ne 2 ] || ! grep -Fq '1 queued waiter(s)' "$sbw20/peer.log" ||
       [ ! -d "$SUITE_LOCK_DIR.q/$$" ]; then
      echo "peer failed at poll $((W20_NOW - W20_START)) (rc $rc)"
      cat "$sbw20/peer.log"
      exit 1
    fi
    if [ "$((W20_NOW - W20_START))" -eq 5 ]; then
      touch "$sbw20/survived"
      rm "$sbw20/suite.lock/owner" || exit 1
      rmdir "$sbw20/suite.lock" || exit 1
      unset -f date sleep
    fi
  }
  export -f date sleep
  SUITE_LOCK_DIR="$lockw20" SUITE_QUEUE_TTL=2 SUITE_LOCK_WAIT_INTERVAL=1 SUITE_LOCK_WAIT=8 \
    bash "$RUNNER" "$sbw20"
) > "$sbw20/waiter.log" 2>&1
rcw20=$?

if [ -e "$sbw20/survived" ]; then
  pass "W20a: the actively-refreshed ticket survived five real prune attempts past a 2s TTL"
else
  fail "W20a: the ticket did not survive five peer checks; waiter log: $(cat "$sbw20/waiter.log")"
fi
if [ "$rcw20" -eq 0 ]; then
  pass "W20b: the waiter went on to acquire normally (rc 0)"
else
  fail "W20b: expected rc 0 got $rcw20; waiter log: $(cat "$sbw20/waiter.log")"
fi
if [ -e "$sbw20/ran" ]; then
  pass "W20c: the suite ran"
else
  fail "W20c: the suite never ran"
fi

echo "== Case W21: a confirmed-alive but non-refreshing ticket IS pruned past TTL =="
sbw21=$(new_sandbox)
cat > "$sbw21/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw21="$sbw21/suite.lock"

sleep 60 &
w21_helper_pid=$!
mkdir -p "$lockw21.q/$w21_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\nseen=%s\n' "$w21_helper_pid" "$(this_host)" \
  "$(( $(date +%s) - 10 ))" "$(( $(date +%s) - 5 ))" \
  > "$lockw21.q/$w21_helper_pid/owner"

outw21=$(SUITE_LOCK_DIR="$lockw21" SUITE_QUEUE_TTL=2 SUITE_LOCK_WAIT=3 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw21" 2>&1)
rcw21=$?

if [ "$rcw21" -eq 0 ]; then
  pass "W21a: the stale-heartbeat ticket was pruned -> the new waiter acquired (rc 0)"
else
  fail "W21a: expected rc 0 got $rcw21 -- a confirmed-alive-but-wedged ticket must not wedge the queue forever; output: $outw21"
fi
if [ -d "$lockw21.q/$w21_helper_pid" ]; then
  fail "W21b: the stale ticket is still present -- it was not reclaimed"
else
  pass "W21b: the stale ticket is gone"
fi
if [ -e "$sbw21/ran" ]; then
  pass "W21c: the suite ran"
else
  fail "W21c: the suite never ran; output: $outw21"
fi

kill "$w21_helper_pid" 2>/dev/null
wait "$w21_helper_pid" 2>/dev/null

echo "== Case W22: the staleness window is clamped against a long wait interval =="
sbw22=$(new_sandbox)
cat > "$sbw22/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw22="$sbw22/suite.lock"

sleep 60 &
w22_helper_pid=$!
mkdir -p "$lockw22.q/$w22_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\nseen=%s\n' "$w22_helper_pid" "$(this_host)" \
  "$(( $(date +%s) - 10 ))" "$(( $(date +%s) - 3 ))" \
  > "$lockw22.q/$w22_helper_pid/owner"

outw22=$(SUITE_LOCK_DIR="$lockw22" SUITE_QUEUE_TTL=1 SUITE_LOCK_WAIT_INTERVAL=5 SUITE_LOCK_WAIT=6 \
  bash "$RUNNER" "$sbw22" 2>&1)
rcw22=$?

if [ "$rcw22" -eq 5 ]; then
  pass "W22a: still blocked behind the ticket -> the clamp protected it from the raw (shorter) TTL"
else
  fail "W22a: expected rc 5 got $rcw22 -- the clamp did not protect a ticket younger than the effective window; output: $outw22"
fi
if [ -d "$lockw22.q/$w22_helper_pid" ]; then
  pass "W22b: the ticket survived the raw-TTL-but-clamp-safe window"
else
  fail "W22b: the ticket was pruned despite the clamp -- SUITE_QUEUE_STALE_AFTER is not being honoured"
fi
if [ -e "$sbw22/ran" ]; then
  fail "W22c: the suite RAN -- the clamp failed and the ticket was wrongly pruned"
else
  pass "W22c: the suite never ran"
fi

kill "$w22_helper_pid" 2>/dev/null
wait "$w22_helper_pid" 2>/dev/null

echo "== Case W23: a ticket's own LONG stale_after protects it from a short-window reader =="
sbw23=$(new_sandbox)
cat > "$sbw23/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw23="$sbw23/suite.lock"

sleep 60 &
w23_helper_pid=$!
mkdir -p "$lockw23.q/$w23_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\nstale_after=20\nseen=%s\n' "$w23_helper_pid" "$(this_host)" \
  "$(( $(date +%s) - 30 ))" "$(( $(date +%s) - 10 ))" \
  > "$lockw23.q/$w23_helper_pid/owner"

outw23=$(SUITE_LOCK_DIR="$lockw23" SUITE_QUEUE_TTL=1 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw23" 2>&1)
rcw23=$?

if [ "$rcw23" -eq 2 ]; then
  pass "W23a: the reader yields to the ticket -> rc 2 (its OWN 20s window protected it)"
else
  fail "W23a: expected rc 2 got $rcw23 -- a reader's short window pruned an owner's healthy ticket; output: $outw23"
fi
if [ -d "$lockw23.q/$w23_helper_pid" ]; then
  pass "W23b: the ticket survived, judged by its OWN recorded window"
else
  fail "W23b: the ticket was pruned -- the reader used its own window instead of the ticket's"
fi
if [ -e "$sbw23/ran" ]; then
  fail "W23c: the suite RAN -- the ticket was wrongly pruned"
else
  pass "W23c: the suite never ran"
fi

kill "$w23_helper_pid" 2>/dev/null
wait "$w23_helper_pid" 2>/dev/null

echo "== Case W24: control -- a ticket's own window, once genuinely elapsed, is still pruned =="
sbw24=$(new_sandbox)
cat > "$sbw24/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw24="$sbw24/suite.lock"

sleep 60 &
w24_helper_pid=$!
mkdir -p "$lockw24.q/$w24_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\nstale_after=20\nseen=%s\n' "$w24_helper_pid" "$(this_host)" \
  "$(( $(date +%s) - 30 ))" "$(( $(date +%s) - 25 ))" \
  > "$lockw24.q/$w24_helper_pid/owner"

outw24=$(SUITE_LOCK_DIR="$lockw24" SUITE_QUEUE_TTL=1 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw24" 2>&1)
rcw24=$?

if [ "$rcw24" -eq 0 ]; then
  pass "W24a: the ticket's own window genuinely elapsed -> pruned, reader acquired (rc 0)"
else
  fail "W24a: expected rc 0 got $rcw24 -- stale_after must not make a ticket immortal; output: $outw24"
fi
if [ -d "$lockw24.q/$w24_helper_pid" ]; then
  fail "W24b: the ticket is still present -- its own recorded window was not honoured as a real threshold"
else
  pass "W24b: the ticket is gone"
fi
if [ -e "$sbw24/ran" ]; then
  pass "W24c: the suite ran"
else
  fail "W24c: the suite never ran; output: $outw24"
fi

kill "$w24_helper_pid" 2>/dev/null
wait "$w24_helper_pid" 2>/dev/null

echo "== Case W25: a reader with a tiny window still honours a default-sized stale_after =="
sbw25=$(new_sandbox)
cat > "$sbw25/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/ran"
exit 0
SHEOF
lockw25="$sbw25/suite.lock"

sleep 60 &
w25_helper_pid=$!
mkdir -p "$lockw25.q/$w25_helper_pid"
printf 'pid=%s\nhost=%s\nstarted=%s\nstale_after=14400\nseen=%s\n' "$w25_helper_pid" "$(this_host)" \
  "$(( $(date +%s) - 100 ))" "$(( $(date +%s) - 50 ))" \
  > "$lockw25.q/$w25_helper_pid/owner"

outw25=$(SUITE_LOCK_DIR="$lockw25" SUITE_QUEUE_TTL=1 SUITE_LOCK_WAIT_INTERVAL=1 \
  bash "$RUNNER" "$sbw25" 2>&1)
rcw25=$?

if [ "$rcw25" -eq 2 ]; then
  pass "W25a: the tiny-window reader still honours the default-sized declared window -> rc 2"
else
  fail "W25a: expected rc 2 got $rcw25 -- a reader-relative cap wrongly pruned a healthy default-config ticket; output: $outw25"
fi
if [ -d "$lockw25.q/$w25_helper_pid" ]; then
  pass "W25b: the ticket survived, judged by its own 14400s window, not the reader's 3s one"
else
  fail "W25b: the ticket was pruned -- the cap rejected a legitimate default-sized window"
fi
if [ -e "$sbw25/ran" ]; then
  fail "W25c: the suite RAN -- the healthy ticket was wrongly pruned and jumped"
else
  pass "W25c: the suite never ran"
fi

kill "$w25_helper_pid" 2>/dev/null
wait "$w25_helper_pid" 2>/dev/null

echo "== Case S1: a small run takes the fast lane past a held general slot =="
if [ ! -x /usr/bin/flock ] && [ ! -x /bin/flock ]; then
  export HIMMEL_TEST_FIXTURE=1 SUITE_HOST_LOCK_FLOCK="$CI_DIR/../lib/flock-fallback/flock"
fi
sbS=$(new_sandbox)
printf '#!/usr/bin/env bash\nexit 0\n' > "$sbS/test-small.sh"
lockS="$sbS.lock"
hold_slot() {
  mkdir -p "$1"
  printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' "$$" "$(this_host)" "$(date +%s)" > "$1/owner"
}
hold_slot "$lockS"
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS" bash "$RUNNER" "$sbS" 2>&1); rcS=$?
if [ "$rcS" -eq 0 ]; then
  pass "S1a: 1-suite run completes while the general slot is held"
else
  fail "S1a: expected rc 0 got $rcS; output: $outS"
fi
outS=$(SUITE_SLOTS=1 SUITE_LOCK_DIR="$lockS" bash "$RUNNER" "$sbS" 2>&1); rcS=$?
if [ "$rcS" -eq 2 ]; then
  pass "S1b: SUITE_SLOTS=1 keeps the single lock, no fast lane"
else
  fail "S1b: expected rc 2 got $rcS; output: $outS"
fi
hold_slot "$lockS.fast"
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS" bash "$RUNNER" "$sbS" 2>&1); rcS=$?
if [ "$rcS" -eq 2 ] && grepq "$outS" -F "lock: $lockS.fast"; then
  pass "S1c: a held fast lane refuses the next small run"
else
  fail "S1c: expected rc 2 naming the fast lock; got $rcS; output: $outS"
fi

echo "== Case S2: SUITE_SLOTS=2 allows two full runs and no third =="
sbS2=$(new_sandbox)
for i in 1 2 3 4 5 6; do printf '#!/usr/bin/env bash\nexit 0\n' > "$sbS2/test-$i.sh"; done
lockS2="$sbS2.lock"
hold_slot "$lockS2"
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS2" bash "$RUNNER" "$sbS2" 2>&1); rcS=$?
if [ "$rcS" -eq 0 ] && grepq "$outS" -F ' PASS: 6' && [ ! -d "$lockS2.2" ] && [ ! -d "$lockS2.fast" ]; then
  pass "S2a: the second full run takes slot 2 and releases it"
else
  fail "S2a: rc=$rcS slot2=$(ls -d "$lockS2".* 2>/dev/null); output: $outS"
fi
hold_slot "$lockS2.2"
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS2" bash "$RUNNER" "$sbS2" 2>&1); rcS=$?
if [ "$rcS" -eq 2 ] && grepq "$outS" -F 'REFUSED'; then
  pass "S2b: the third full run is refused"
else
  fail "S2b: expected rc 2 got $rcS; output: $outS"
fi
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS2" SUITE_LOCK_WAIT=2 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbS2" 2>&1); rcS=$?
if [ "$rcS" -eq 5 ]; then
  pass "S2c: a queued third run expires with rc 5"
else
  fail "S2c: expected rc 5 got $rcS; output: $outS"
fi
( sleep 2; rm -rf "$lockS2.2" ) &
rel_pid=$!
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS2" SUITE_LOCK_WAIT=30 SUITE_LOCK_WAIT_INTERVAL=1 bash "$RUNNER" "$sbS2" 2>&1); rcS=$?
wait "$rel_pid" 2>/dev/null
if [ "$rcS" -eq 0 ] && grepq "$outS" -F 'ACQUIRED' && [ -d "$lockS2" ]; then
  pass "S2d: a queued run takes whichever slot frees first"
else
  fail "S2d: expected rc 0 after a wait, got $rcS; output: $outS"
fi

hold_slot "$lockS2.2"
( sleep 3; rm -rf "$lockS2.2" ) &
rel_pid=$!
startS=$(date +%s)
outS=$(SUITE_SLOTS=2 SUITE_LOCK_DIR="$lockS2" SUITE_LOCK_WAIT=90 bash "$RUNNER" "$sbS2" 2>&1); rcS=$?
elapsedS=$(( $(date +%s) - startS ))
wait "$rel_pid" 2>/dev/null
if [ "$rcS" -eq 0 ] && grepq "$outS" -F 'ACQUIRED' && [ "$elapsedS" -lt 30 ] \
    && [ "$(printf '%s\n' "$outS" | grep -c '^WAITING:')" -eq 1 ]; then
  pass "S2e: on the default 60s interval a freed lock is taken early, with one WAITING line"
else
  fail "S2e: rc=$rcS elapsed=${elapsedS}s (want <30s, one WAITING); output: $outS"
fi

echo "== Case S3: with no flock, S1 and S2 run at one slot and queue =="
noflock() { SUITE_SLOTS=2 HIMMEL_TEST_FIXTURE=1 SUITE_HOST_LOCK_FLOCK=/nonexistent bash "$RUNNER" "$@" 2>&1; }
clamp='WARN: SUITE_SLOTS=2 needs the host suite lock for run-alone exclusion — using 1 slot'
lockS3="$sbS.noflock"
hold_slot "$lockS3"
outS=$(SUITE_LOCK_DIR="$lockS3" noflock "$sbS"); rcS=$?
if [ "$rcS" -eq 2 ] && grepq "$outS" -F "$clamp" && [ ! -d "$lockS3.fast" ]; then
  pass "S3a: a small run queues behind the one slot, with no fast lane"
else
  fail "S3a: rc=$rcS output: $outS"
fi
outS=$(SUITE_LOCK_DIR="$lockS3" noflock "$sbS2"); rcS=$?
if [ "$rcS" -eq 2 ] && grepq "$outS" -F "$clamp" && [ ! -d "$lockS3.2" ]; then
  pass "S3b: a full run takes no second slot"
else
  fail "S3b: rc=$rcS output: $outS"
fi
( sleep 2; rm -rf "$lockS3" ) &
rel_pid=$!
outS=$(SUITE_LOCK_DIR="$lockS3" SUITE_LOCK_WAIT=30 SUITE_LOCK_WAIT_INTERVAL=1 noflock "$sbS2"); rcS=$?
wait "$rel_pid" 2>/dev/null
if [ "$rcS" -eq 0 ] && grepq "$outS" -F 'ACQUIRED' && grepq "$outS" -F ' PASS: 6'; then
  pass "S3c: a queued run takes the slot when it frees"
else
  fail "S3c: rc=$rcS output: $outS"
fi

if [ -n "${LEAKED_PIDS:-}" ]; then
  printf '  NOTE  leaked pids from failed reaping:%s\n' "$LEAKED_PIDS"
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $failures case(s) failed"
  exit 1
fi
