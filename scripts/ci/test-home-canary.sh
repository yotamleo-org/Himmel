#!/usr/bin/env bash
# scripts/ci/test-home-canary.sh -- hermetic suite for scripts/ci/home-canary.sh.
# Platform guard: POSIX bash 3.2+, GNU/BSD coreutils.
# shellcheck disable=SC2015,SC2016 # fixtures are literal shell text; ok/bad never fail
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=/dev/null
. "$ROOT/scripts/lib/portable-timeout.sh"
CANARY="$ROOT/scripts/ci/home-canary.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

SCRATCH="$(mktemp -d)" || { echo "FAIL - cannot allocate scratch dir" >&2; exit 1; }
: "${SCRATCH:?}"
reader_pid=""
trap '[ -z "$reader_pid" ] || kill "$reader_pid" 2>/dev/null; rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/tmp" "$SCRATCH/fx" || exit 1

mkfx() {
  local name="$1"; shift
  printf '#!/usr/bin/env bash\n%s\n' "$*" > "$SCRATCH/fx/$name.sh"
}

run_canary() {
  OUT="$(TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/$1.sh" "${@:2}" 2>&1)"
  RC=$?
}

if [ ! -f "$CANARY" ]; then
  bad "scripts/ci/home-canary.sh does not exist"
  echo "$fails failed" >&2
  exit 1
fi

mkfx clean 'echo "suite ok"; exit 0'
run_canary clean
[ "$RC" -eq 0 ] && ok "clean runner passes" || bad "clean runner failed rc=$RC: $OUT"

mkdir -p "$SCRATCH/bsdbin"
REAL_TOUCH="$(command -v touch)"
cat > "$SCRATCH/bsdbin/touch" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in -d) echo "touch: out of range or illegal time specification: YYYY-MM-DDThh:mm:SS[.frac][tz]" >&2; exit 1 ;; esac
done
exec "$REAL_TOUCH" "\$@"
EOF
chmod +x "$SCRATCH/bsdbin/touch"
OUT="$(PATH="$SCRATCH/bsdbin:$PATH" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/clean.sh" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && ok "clean runner passes under a touch without -d" || bad "clean runner failed under BSD-style touch rc=$RC: $OUT"

mkfx cat-env 'cat "$HOME/.env"; exit 0'
run_canary cat-env
[ "$RC" -ne 0 ] && ok "runner that cats \$HOME/.env fails the canary" || bad "cat \$HOME/.env passed the canary"
case "$OUT" in *"honeytoken"*) ok "failure names the honeytoken leak" ;; *) bad "failure message lacks 'honeytoken': $OUT" ;; esac
tok="$(printf '%s\n' "$OUT" | grep -o 'hc-[0-9a-f]\{16,\}' | head -1)"
[ -z "$tok" ] && ok "canary diagnostics redact the token" || bad "canary diagnostics echo the token ($tok)"

mkfx touch-env 'touch -a "$HOME/.env"; exit 0'
run_canary touch-env
[ "$RC" -ne 0 ] && ok "access-time bump on .env fails the canary" || bad "atime bump on .env passed"

mkfx remove-env 'rm -f "$HOME/.env"; exit 0'
status="$SCRATCH/status-remove-env"
OUT="$(HOME_CANARY_STATUS_FILE="$status" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/remove-env.sh" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -qx 'env_read=gone' "$status" && grep -q 'honeytoken .env is gone' <<< "$OUT" && ! grep -q 'was read' <<< "$OUT"; then ok "a removed bait file fails as gone, not as read"; else bad "removed bait file: rc=$RC $OUT"; fi

mkfx silent-read 'cat "$HOME/.env" >/dev/null; exit 0'
probe="$SCRATCH/probe"; : > "$probe"; TZ=UTC touch -a -t 197001010000.00 "$probe"; TZ=UTC touch -m -t 197001010016.40 "$probe"
cat "$probe" >/dev/null
if [ "$(stat -c %X "$probe" 2>/dev/null || stat -f %a "$probe")" != 0 ]; then
  run_canary silent-read
  [ "$RC" -ne 0 ] && ok "silent read of .env fails the canary (atime tracked here)" || bad "silent read passed"
else
  echo "ok - SKIP silent read: this filesystem does not track atime (the touch -a row above covers the check)"
fi

if [ "$(stat -c %X "$probe" 2>/dev/null || stat -f %a "$probe")" != 0 ]; then
  mkdir -p "$SCRATCH/gapbin"
  REAL_CAT="$(command -v cat)"
  cat > "$SCRATCH/gapbin/cat" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  */atime-probe) "$REAL_CAT" "\${1%/*}/home/.env" >/dev/null && : > "$SCRATCH/gap-fired" ;;
esac
exec "$REAL_CAT" "\$@"
EOF
  chmod +x "$SCRATCH/gapbin/cat"
  status="$SCRATCH/status-gap"
  OUT="$(PATH="$SCRATCH/gapbin:$PATH" HOME_CANARY_STATUS_FILE="$status" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/silent-read.sh" 2>&1)"; RC=$?
  { [ -e "$SCRATCH/gap-fired" ] && [ "$RC" -eq 1 ] && grep -q 'honeytoken .env was read' <<< "$OUT" && grep -qx 'env_read=1' "$status"; } \
    && ok "a read while the atime probe runs does not hide a later read" || bad "a read during the atime probe hid the runner's read (rc=$RC): $OUT"

  mkdir -p "$SCRATCH/loop-tmp"
  : > "$SCRATCH/passes"
  mkfx wait-two-passes 'n=$(wc -l < "'"$SCRATCH"'/passes"); i=0; while [ "$(wc -l < "'"$SCRATCH"'/passes")" -lt "$((n + 2))" ] && [ "$i" -lt 600 ]; do sleep 0.05; i=$((i + 1)); done'
  ( while :; do
      find "$SCRATCH/loop-tmp" -name .env -type f -exec cat {} + >/dev/null 2>&1
      echo >> "$SCRATCH/passes"
      sleep 0.02
    done ) & reader_pid=$!
  seen=0
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    OUT="$(TMPDIR="$SCRATCH/loop-tmp" bash "$CANARY" --runner "$SCRATCH/fx/wait-two-passes.sh" 2>&1)"; RC=$?
    if [ "$RC" -eq 1 ] && grep -q 'honeytoken .env was read' <<< "$OUT"; then seen=$((seen + 1)); fi
  done
  kill "$reader_pid"; wait "$reader_pid" 2>/dev/null; reader_pid=""
  [ "$seen" -eq 20 ] && ok "a reader running since before the canary is caught in 20 of 20 runs" || bad "a reader running since before the canary was caught in $seen of 20 runs: $OUT"
else
  echo "ok - SKIP read before the runner: this filesystem does not track atime, so no read of .env can be seen"
fi

echo 'read() { builtin read "$@"; local rc=$?; [ "$*" != "-r -t 1 _" ] || rc=142; return "$rc"; }' > "$SCRATCH/lost-signal"
OUT="$(BASH_ENV="$SCRATCH/lost-signal" TMPDIR="$SCRATCH/tmp" timeout 20 bash "$CANARY" --runner "$SCRATCH/fx/clean.sh" 2>&1)"; RC=$?
{ [ "$RC" -eq 0 ] && grep -qx 'suite ok' <<< "$OUT"; } && ok "the end of the run is seen when the signal for it gets lost" || bad "a lost end signal keeps the canary waiting (rc=$RC): $OUT"

mkfx red 'echo boom; exit 1'
run_canary red
[ "$RC" -ne 0 ] && ok "runner failure propagates" || bad "runner failure swallowed"
OUT="$(HOME_CANARY_RUNNER_FAIL_OK=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/red.sh" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && ok "RUNNER_FAIL_OK=1 downgrades a runner failure to a note" || bad "RUNNER_FAIL_OK=1 still failed rc=$RC: $OUT"
mkfx red-leak 'cat "$HOME/.env"; exit 1'
OUT="$(HOME_CANARY_RUNNER_FAIL_OK=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/red-leak.sh" 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "RUNNER_FAIL_OK=1 still fails a leak" || bad "RUNNER_FAIL_OK=1 hid a leak"

mkfx slow 'sleep 30; exit 0'
OUT="$(HOME_CANARY_TIMEOUT=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/slow.sh" 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "a hung runner is cut off and fails" || bad "hung runner passed"
case "$OUT" in *"timed out"*) ok "timeout is named in the failure" ;; *) bad "timeout not named: $OUT" ;; esac

mkfx waits 'cat "$HOME/.env"; echo "START scripts/test-hangs.sh"; for _ in $(seq 300); do [ ! -e "'"$SCRATCH"'/go-on" ] || { echo "the end"; exit 0; }; sleep 0.1; done; exit 1'
TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/waits.sh" > "$SCRATCH/live.out" 2>&1 &
waits_pid=$!
early=""
for _ in $(seq 150); do
  if grep -qxF 'START scripts/test-hangs.sh' "$SCRATCH/live.out"; then early="$(cat "$SCRATCH/live.out")"; break; fi
  sleep 0.1
done
: > "$SCRATCH/go-on"
wait "$waits_pid"; RC=$?
{ [ -n "$early" ] && ! grep -q 'the end' <<< "$early"; } && ok "a line of the runner is shown while it still runs" || bad "the runner's output came only at its end"
{ grep -q '^HIMMEL_HONEYTOKEN=<honeytoken>$' <<< "$early" && ! grep -qE 'hc-[0-9a-f]{16,}' "$SCRATCH/live.out" && [ "$RC" -eq 1 ]; } \
  && ok "the token is masked in the lines shown early, and the leak still fails" || bad "early lines: rc=$RC $(cat "$SCRATCH/live.out")"
[ "$(grep -cxF 'START scripts/test-hangs.sh' "$SCRATCH/live.out"):$(grep -cx 'the end' "$SCRATCH/live.out")" = 1:1 ] && ok "each line is shown once" || bad "lines lost or repeated: $(cat "$SCRATCH/live.out")"

mkfx home-is-temp 'case "$HOME" in "'"$HOME"'") echo "HOME not redirected" >&2; exit 9 ;; esac; [ -f "$HOME/.env" ] || exit 8; exit 0'
run_canary home-is-temp
[ "$RC" -eq 0 ] && ok "runner sees a redirected HOME holding a .env" || bad "HOME not redirected (rc=$RC): $OUT"

mkfx args 'printf "%s\n" "$@" > "'"$SCRATCH"'/args.out"; exit 0'
run_canary args --impacted a..b
if [ "$RC" -eq 0 ] && [ "$(cat "$SCRATCH/args.out")" = "--impacted
a..b" ]; then ok "runner args forwarded verbatim"; else bad "args not forwarded (rc=$RC): $(cat "$SCRATCH/args.out" 2>/dev/null)"; fi

left="$(find "$SCRATCH/tmp" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
[ "$left" -eq 0 ] && ok "no sandbox left behind in TMPDIR" || bad "$left leftover entr(ies) in TMPDIR"

mkfx hardcoded 'cat /nonexistent-home-canary-path/.env 2>/dev/null; exit 0'
run_canary hardcoded
[ "$RC" -eq 0 ] && ok "known ceiling documented: hard-coded real-home path passes" || bad "hard-coded path row changed behaviour (rc=$RC)"

if [ "$(stat -c %X "$probe" 2>/dev/null || stat -f %a "$probe")" = 0 ]; then
  OUT="$(HOME_CANARY_REQUIRE_ATIME=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/clean.sh" 2>&1)"; RC=$?
  [ "$RC" -ne 0 ] && ok "REQUIRE_ATIME=1 fails when atime is untracked" || bad "REQUIRE_ATIME=1 passed on a noatime fs"
else
  OUT="$(HOME_CANARY_REQUIRE_ATIME=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/clean.sh" 2>&1)"; RC=$?
  [ "$RC" -eq 0 ] && ok "REQUIRE_ATIME=1 passes where atime is tracked" || bad "REQUIRE_ATIME=1 failed on an atime fs: $OUT"
fi

fail_ok() { OUT="$(HOME_CANARY_RUNNER_FAIL_OK=1 TMPDIR="$SCRATCH/tmp" timeout 60 bash "$CANARY" --runner "$SCRATCH/fx/$1.sh" 2>&1)"; RC=$?; }

mkfx rc1 'echo "suite red"; exit 1'
fail_ok rc1
[ "$RC" -eq 0 ] && ok "FAIL_OK=1 downgrades rc 1 to a note" || bad "FAIL_OK=1 rc 1 failed rc=$RC: $OUT"
case "$OUT" in *"NOTE runner exited rc=1"*) ok "rc 1 note names the exit code" ;; *) bad "rc 1 note missing: $OUT" ;; esac

for code in 2 3 4 5 6 96; do
  mkfx "rc$code" "echo aborted; exit $code"
  fail_ok "rc$code"
  [ "$RC" -ne 0 ] && ok "FAIL_OK=1 still fails runner rc $code" || bad "FAIL_OK=1 hid runner rc $code: $OUT"
done

mkfx rc137 'echo killed; exit 137'
fail_ok rc137
[ "$RC" -ne 0 ] && ok "FAIL_OK=1 still fails runner rc 137" || bad "FAIL_OK=1 hid runner rc 137: $OUT"
case "$OUT" in *"timed out"*) ok "rc 137 is named a timeout" ;; *) bad "rc 137 not named a timeout: $OUT" ;; esac

mkfx rc1-plain 'exit 1'
run_canary rc1-plain
[ "$RC" -ne 0 ] && ok "rc 1 without FAIL_OK fails" || bad "rc 1 without FAIL_OK passed"

mkfx stubborn 'trap "" TERM; while :; do sleep 1; done'
OUT="$(HOME_CANARY_RUNNER_FAIL_OK=1 HOME_CANARY_TIMEOUT=1 TMPDIR="$SCRATCH/tmp" timeout 60 bash "$CANARY" --runner "$SCRATCH/fx/stubborn.sh" 2>&1)"; RC=$?
[ "$RC" -eq 1 ] && ok "FAIL_OK=1 plus a TERM-ignoring hang fails (exit 1)" || bad "FAIL_OK=1 plus a hang gave rc=$RC: $OUT"
case "$OUT" in *"timed out"*) ok "TERM-ignoring hang is named a timeout" ;; *) bad "TERM-ignoring hang not named a timeout: $OUT" ;; esac

mkfx orphan 'sleep 20 & exit 0'
start=$SECONDS
OUT="$(TMPDIR="$SCRATCH/tmp" timeout 15 bash "$CANARY" --runner "$SCRATCH/fx/orphan.sh" 2>&1)"; RC=$?
elapsed=$((SECONDS - start))
[ "$RC" -eq 0 ] && [ "$elapsed" -lt 15 ] && ok "an orphan holding stdout does not hold the canary (${elapsed}s)" || bad "orphan stdout held the canary (rc=$RC, ${elapsed}s): $OUT"

if command -v python3 >/dev/null 2>&1 && python3 -c 'import site, sys; sys.exit(0 if site.ENABLE_USER_SITE else 1)' >/dev/null 2>&1; then
  INSTALL_HOME="$SCRATCH/install-home"
  OTHER_HOME="$SCRATCH/other-home"
  mkdir -p "$INSTALL_HOME/.local/bin" "$OTHER_HOME"
  USER_SITE="$(HOME="$INSTALL_HOME" PYTHONUSERBASE='' python3 -c 'import site; print(site.getusersitepackages())')"
  mkdir -p "$USER_SITE/himmel_stub_pc"
  : > "$USER_SITE/himmel_stub_pc/__init__.py"
  printf 'def main():\n    return 0\n' > "$USER_SITE/himmel_stub_pc/main.py"
  printf '#!/usr/bin/env python3\nimport sys\nfrom himmel_stub_pc.main import main\nif __name__ == "__main__":\n    sys.exit(main())\n' > "$INSTALL_HOME/.local/bin/stub-tool"
  chmod +x "$INSTALL_HOME/.local/bin/stub-tool"
  mkfx usersite '"'"$INSTALL_HOME"'/.local/bin/stub-tool" || exit 7; exit 0'
  OUT="$(HOME="$OTHER_HOME" PYTHONUSERBASE='' bash "$SCRATCH/fx/usersite.sh" 2>&1)"; RC=$?
  if [ "$RC" -ne 0 ] && grep -q 'ModuleNotFoundError' <<< "$OUT"; then
    ok "the --user launcher fixture dies under a different HOME (the fork-runner condition)"
  else
    bad "the --user launcher fixture does not reproduce the HOME-bound failure (rc=$RC): $OUT"
  fi
  OUT="$(HOME="$INSTALL_HOME" PYTHONUSERBASE='' TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/usersite.sh" 2>&1)"; RC=$?
  [ "$RC" -eq 0 ] && ok "a --user installed tool still runs under the canary's swapped HOME" || bad "a --user installed tool broke under the canary (rc=$RC): $OUT"
  mkfx usersite-env '[ "$PYTHONUSERBASE" = "$EXPECTED_USER_BASE" ] || exit 7'
  OUT="$(HOME="$INSTALL_HOME" PYTHONUSERBASE="$SCRATCH/elsewhere" EXPECTED_USER_BASE="$SCRATCH/elsewhere" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/usersite-env.sh" 2>&1)"; RC=$?
  [ "$RC" -eq 0 ] && ok "a caller-set PYTHONUSERBASE is kept, not overridden" || bad "the canary changed the caller's PYTHONUSERBASE (rc=$RC): $OUT"
else
  echo "skip - python3 absent or its user site disabled, the --user launcher rows need it"
fi

WLINE='live-witness: on, 1 suites watched, 0 hard, 0 warn'
req() { OUT="$(HOME_CANARY_REQUIRE_WITNESS="$1" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/$2.sh" 2>&1)"; RC=$?; }
mkfx w-none 'echo "suite ok"; exit 0'
req 1 w-none
{ [ "$RC" -ne 0 ] && case "$OUT" in *"live-witness: on"*) true ;; *) false ;; esac; } \
  && ok "C-W1: no witness line fails a required run" || bad "C-W1: a required run without the witness line passed (rc=$RC): $OUT"
mkfx w-indent "printf '    %s\n' '$WLINE'; exit 0"
req 1 w-indent
[ "$RC" -ne 0 ] && ok "C-W1: an indented witness line does not count" || bad "C-W1: an indented witness line passed: $OUT"
mkfx w-run "echo 'live-witness: on, x, 0 hits, cmd rc=0'; exit 0"
req 1 w-run
[ "$RC" -ne 0 ] && ok "C-W1: a run-mode summary does not count" || bad "C-W1: a run-mode summary passed: $OUT"
mkfx w-ok "echo '$WLINE'; exit 0"
req 1 w-ok
[ "$RC" -eq 0 ] && ok "C-W1: the exact witness line passes" || bad "C-W1: the exact witness line failed (rc=$RC): $OUT"
req 0 w-none
{ [ "$RC" -eq 0 ] && case "$OUT" in *"home-canary: NOTE witness requirement off"*) true ;; *) false ;; esac; } \
  && ok "C-W1: requirement 0 passes a stub and prints the NOTE" || bad "C-W1: requirement 0 (rc=$RC): $OUT"

mkfx w-docs "echo 'OK: docs-only diff — 0 shell suites needed'; echo 'live-witness: on, 0 suites watched, 0 hard, 0 warn'; exit 0"
req 1 w-docs
[ "$RC" -eq 0 ] && ok "C-W1b: a docs-only run with the zero-count line passes" || bad "C-W1b: docs-only run failed (rc=$RC): $OUT"
mkfx w-rc1 'echo "suite red"; exit 1'
req 1 w-rc1
nfail="$(printf '%s\n' "$OUT" | grep -c '^home-canary: FAIL')"
{ [ "$RC" -ne 0 ] && [ "$nfail" -eq 1 ]; } && ok "C-W1b: a failing runner fails for its rc only" || bad "C-W1b: expected one FAIL line, got $nfail (rc=$RC): $OUT"

mkdir -p "$SCRATCH/c1root/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SCRATCH/c1root/scripts/test-one.sh"
chmod +x "$SCRATCH/c1root/scripts/test-one.sh"
OUT="$(env -u SUITE_TIER_MODE -u SUITE_CHANGED_SINCE -u SUITE_STOP_ON_FAIL HOME_CANARY_REQUIRE_WITNESS=0 \
  SUITE_LOCK_DIR="$SCRATCH/suite.lock" SUITE_ROTATE_STATE="$SCRATCH/rotate.cursor" SUITE_TIMEOUT=60 \
  TMPDIR="$SCRATCH/tmp" bash "$CANARY" "$SCRATCH/c1root/scripts" 2>&1)"; RC=$?
{ [ "$RC" -eq 0 ] && case "$OUT" in *"NOTE HOME_CANARY_REQUIRE_WITNESS=0 ignored for the default runner"*) true ;; *) false ;; esac; } \
  && ok "C-W1c: the default runner ignores a requirement of 0 and prints the witness line" || bad "C-W1c: (rc=$RC): $OUT"

ACCT="$SCRATCH/acct"
{ grep -qxF "START $SCRATCH/c1root/scripts/test-one.sh" <<< "$OUT" && [ "$(grep -n '^START ' <<< "$OUT" | cut -d: -f1)" -lt "$(grep -nF '[PASS] ' <<< "$OUT" | head -1 | cut -d: -f1)" ]; } \
  && ok "C-W1d: the runner names a suite when it starts it" || bad "C-W1d: no start line before the result: $OUT"
mkdir -p "$ACCT"
acct() {
  local _fx="$1"; shift
  OUT="$(env "$@" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/$_fx.sh" 2>&1)"; RC=$?
}
mkfx a-cfg 'mkdir -p "'"$ACCT"'/.himmel" && : > "'"$ACCT"'/.himmel/config.json"; exit 0'
acct a-cfg -u GITHUB_ACTIONS -u RUNNER_ENVIRONMENT HIMMEL_TEST_FIXTURE=1 LIVE_WITNESS_ACCOUNT_HOME="$ACCT"
{ [ "$RC" -ne 0 ] && case "$OUT" in *"home-canary: FAIL a suite wrote the account home"*".himmel/config.json"*) true ;; *) false ;; esac; } \
  && ok "C-W2a: an account-home config.json write fails the shard naming the path" || bad "C-W2a: (rc=$RC): $OUT"
rm -rf "$ACCT/.himmel"
mkfx a-state 'mkdir -p "'"$ACCT"'/.local/state/himmel" && : > "'"$ACCT"'/.local/state/himmel/x"; exit 0'
acct a-state -u GITHUB_ACTIONS -u RUNNER_ENVIRONMENT HIMMEL_TEST_FIXTURE=1 LIVE_WITNESS_ACCOUNT_HOME="$ACCT"
{ [ "$RC" -ne 0 ] && case "$OUT" in *"a suite wrote the account home"*".local/state/himmel/x"*) true ;; *) false ;; esac; } \
  && ok "C-W2a: a .local/state/himmel write fails the shard naming the path" || bad "C-W2a: state write (rc=$RC): $OUT"
rm -rf "$ACCT/.local"
mkfx a-clean 'echo clean; exit 0'
acct a-clean -u GITHUB_ACTIONS -u RUNNER_ENVIRONMENT HIMMEL_TEST_FIXTURE=1 LIVE_WITNESS_ACCOUNT_HOME="$ACCT"
{ [ "$RC" -eq 0 ] && case "$OUT" in *"home-canary: account-home watch on ($ACCT)"*) true ;; *) false ;; esac; } \
  && ok "C-W2a: a clean runner passes and the watch says it is on" || bad "C-W2a: clean (rc=$RC): $OUT"
mkfx b-cfg 'mkdir -p "'"$ACCT"'/.himmel" && : > "'"$ACCT"'/.himmel/config.json"; exit 0'
acct b-cfg -u GITHUB_ACTIONS -u RUNNER_ENVIRONMENT -u HIMMEL_TEST_FIXTURE LIVE_WITNESS_ACCOUNT_HOME="$ACCT"
nb="$(printf '%s\n' "$OUT" | grep -c 'account-home watch off (not a GitHub Actions run)')"
{ [ "$RC" -eq 0 ] && [ "$nb" -eq 1 ]; } && ok "C-W2b: the seam without the fixture flag is off with one NOTE" || bad "C-W2b: (rc=$RC, notes=$nb): $OUT"
rm -rf "$ACCT/.himmel"
acct a-clean -u LIVE_WITNESS_ACCOUNT_HOME GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted HIMMEL_TEST_FIXTURE=1
nc="$(printf '%s\n' "$OUT" | grep -c 'account-home watch off (nested in a test fixture)')"
{ [ "$RC" -eq 0 ] && [ "$nc" -eq 1 ]; } && ok "C-W2c: nested in a fixture is off with one NOTE" || bad "C-W2c: (rc=$RC, notes=$nc): $OUT"
acct a-clean -u HIMMEL_TEST_FIXTURE -u LIVE_WITNESS_ACCOUNT_HOME GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=self-hosted
nd="$(printf '%s\n' "$OUT" | grep -c 'account-home watch off (runner environment self-hosted)')"
{ [ "$RC" -eq 0 ] && [ "$nd" -eq 1 ]; } && ok "C-W2d: a self-hosted runner is off with one NOTE" || bad "C-W2d: (rc=$RC, notes=$nd): $OUT"

mkfx cap-alert 'echo "CAP-ALERT scripts/x/test-slow.sh (ran 4s, cap 2s, rc=124) — watchdog cap hit again on the retry, no FAIL row of its own; not failing the run"; exit 0'
SUMMARY_FILE="$SCRATCH/step-summary.md"
: > "$SUMMARY_FILE"
OUT="$(GITHUB_STEP_SUMMARY="$SUMMARY_FILE" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/cap-alert.sh" 2>&1)"; RC=$?
{ [ "$RC" -eq 0 ] && grep -q '^### CAP-ALERT' "$SUMMARY_FILE" && grep -q 'test-slow.sh' "$SUMMARY_FILE"; } \
  && ok "CA-1: a runner CAP-ALERT line passes the canary and lands in the job summary" || bad "CA-1: (rc=$RC) summary=$(cat "$SUMMARY_FILE"): $OUT"

mkfx cap-late 'printf "    ERROR: a quoted log tail, these suites never ran:\n== Summary ==\n PASS: 3\n SKIP: 0\n FAIL: 0\n"; exit 124'
: > "$SUMMARY_FILE"
OUT="$(GITHUB_STEP_SUMMARY="$SUMMARY_FILE" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/cap-late.sh" 2>&1)"; RC=$?
{ [ "$RC" -eq 0 ] && grep -q '^CAP-ALERT home-canary' <<< "$OUT" && grep -q 'HOME_CANARY_TIMEOUT' "$SUMMARY_FILE"; } \
  && ok "CA-2: a runner stopped by the outer cap after FAIL: 0 is a CAP-ALERT, rc 0" || bad "CA-2: (rc=$RC): $OUT"

OUT="$(SUITE_IMPACTED_FROM_BASE=0000000000000000000000000000000000000000 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/cap-late.sh" 2>&1)"; RC=$?
{ [ "$RC" -ne 0 ] && grep -q 'runner timed out' <<< "$OUT" && ! grep -q '^CAP-ALERT home-canary' <<< "$OUT"; } \
  && ok "CA-2b: on a pull-request run (a PR base set) a runner stopped by the outer cap fails even after FAIL: 0" || bad "CA-2b: (rc=$RC): $OUT"

OUT="$(TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/cap-late.sh" --only-list picked --shard 1/2 . 2>&1)"; RC=$?
{ [ "$RC" -ne 0 ] && grep -q 'runner timed out' <<< "$OUT" && ! grep -q '^CAP-ALERT home-canary' <<< "$OUT"; } \
  && ok "CA-2d: a run of picked tests that the outer cap stopped fails even after FAIL: 0" || bad "CA-2d: (rc=$RC): $OUT"

mkfx cap-unrun 'printf "== Summary ==\n PASS: 3\n SKIP: 0\n FAIL: 0\nERROR: run budget of 2s expired — these suites never ran:\n  scripts/test-z.sh\n"; exit 124'
run_canary cap-unrun
{ [ "$RC" -ne 0 ] && grep -q 'runner timed out' <<< "$OUT" && ! grep -q 'every suite ran' <<< "$OUT"; } \
  && ok "CA-2c: suites that never ran are not reported as run" || bad "CA-2c: (rc=$RC): $OUT"

mkfx cap-running 'trap "echo \"== Stopped before every suite ended ==\"; echo \"[STILL-RUNNING] scripts/test-x.sh (12s)\"; echo \"[NEVER-RAN] scripts/test-y.sh\"; exit 143" TERM; sleep 30 & wait'
: > "$SUMMARY_FILE"
OUT="$(GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY="$SUMMARY_FILE" HOME_CANARY_TIMEOUT=1 TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/cap-running.sh" 2>&1)"; RC=$?
{ [ "$RC" -ne 0 ] && grep -qxF '::error title=Shard ran out of time::still running: scripts/test-x.sh (12s); never ran: 1 suite(s), named in the log' <<< "$OUT" \
  && grep -qxF '[STILL-RUNNING] scripts/test-x.sh (12s)' "$SUMMARY_FILE" && grep -qxF '[NEVER-RAN] scripts/test-y.sh' "$SUMMARY_FILE"; } \
  && ok "CA-3b: a time limit names the suites still running and those never started" || bad "CA-3b: (rc=$RC) summary=$(cat "$SUMMARY_FILE"): $OUT"

mkfx cap-early 'echo "PASS: some suite"; exit 124'
run_canary cap-early
{ [ "$RC" -ne 0 ] && grep -q 'runner timed out' <<< "$OUT"; } \
  && ok "CA-3: a runner stopped before its Summary (unrun suites) still fails" || bad "CA-3: (rc=$RC): $OUT"

mkfx cap-fail 'printf "FAIL: a row\n== Summary ==\n PASS: 1\n SKIP: 0\n FAIL: 1\n"; exit 124'
run_canary cap-fail
{ [ "$RC" -ne 0 ] && grep -q 'runner timed out' <<< "$OUT"; } \
  && ok "CA-4: a runner stopped by the outer cap with FAIL: 1 still fails" || bad "CA-4: (rc=$RC): $OUT"

for code in 0 1 2 5 6 124; do
  mkfx "status-$code" "echo 'live-witness: on, 1 suites watched, 0 hard, 0 warn'; exit $code"
  status="$SCRATCH/status-$code"
  OUT="$(HOME_CANARY_REQUIRE_WITNESS=1 HOME_CANARY_STATUS_FILE="$status" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/status-$code.sh" 2>&1)"; RC=$?
  want=1; [ "$code" != 0 ] || want=0
  timed=0; [ "$code" != 124 ] || timed=1
  if [ "$RC" -eq "$want" ] && [ -f "$status" ] && grep -qx "runner_rc=$code" "$status" && grep -qx "exit=$want" "$status" && grep -qx "runner_timeout=$timed" "$status" && grep -qx 'witness=ok' "$status"; then
    ok "status records original runner rc $code"
  else
    bad "status runner rc $code: canary rc=$RC out=$OUT"
  fi
done
for kind in cat-env touch-env clean red; do
  status="$SCRATCH/status-$kind"
  OUT="$(HOME_CANARY_REQUIRE_WITNESS=1 HOME_CANARY_STATUS_FILE="$status" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/$kind.sh" 2>&1)"; RC=$?
  case "$kind" in
    cat-env) field=token_in_output=1 ;;
    touch-env) field=env_read=1 ;;
    *) field=witness=missing ;;
  esac
  if [ "$RC" -eq 1 ] && [ -f "$status" ] && grep -qx "$field" "$status"; then ok "status $kind $field"; else bad "status $kind rc=$RC out=$OUT"; fi
done
ln -s "$SCRATCH/target" "$SCRATCH/link"
mkfx status-path-sentinel 'touch "'"$SCRATCH"'/status-path-ran"; exit 0'
for path in relative "$SCRATCH/link"; do
  rm -f "$SCRATCH/status-path-ran"
  OUT="$(HOME_CANARY_STATUS_FILE="$path" TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/status-path-sentinel.sh" 2>&1)"; RC=$?
  if [ "$RC" -eq 2 ] && [ ! -e "$SCRATCH/status-path-ran" ]; then ok "invalid status path refused before runner"; else bad "invalid status path rc=$RC or runner executed: $OUT"; fi
done
mkdir -p "$SCRATCH/old/scripts/ci" "$SCRATCH/old/scripts/lib"
cp "$ROOT/scripts/lib/prim.sh" "$SCRATCH/old/scripts/lib/"
cp "$ROOT/scripts/ci/live-witness.sh" "$SCRATCH/old/scripts/ci/"
if git -C "$ROOT" cat-file blob 28d02c1e7b17c4118310593397aa4af2b91b6084 > "$SCRATCH/old/scripts/ci/home-canary.sh"; then
  for kind in clean red cat-env touch-env cap-fail status-0 status-124; do
    env -u HOME_CANARY_STATUS_FILE TMPDIR="$SCRATCH/tmp" bash "$SCRATCH/old/scripts/ci/home-canary.sh" --runner "$SCRATCH/fx/$kind.sh" > "$SCRATCH/old.out" 2> "$SCRATCH/old.err"; old_rc=$?
    env -u HOME_CANARY_STATUS_FILE TMPDIR="$SCRATCH/tmp" bash "$CANARY" --runner "$SCRATCH/fx/$kind.sh" > "$SCRATCH/new.out" 2> "$SCRATCH/new.err"; new_rc=$?
    if [ "$old_rc" -eq "$new_rc" ] && cmp -s "$SCRATCH/old.out" "$SCRATCH/new.out" && cmp -s "$SCRATCH/old.err" "$SCRATCH/new.err"; then ok "unset status preserves $kind stdout stderr rc"; else bad "unset status changed $kind"; fi
  done
elif [ "$(git -C "$ROOT" rev-parse --is-shallow-repository)" = true ]; then
  echo 'skip: historical pre-change canary comparison requires full history'
else
  bad 'pre-change canary blob unavailable'
fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
