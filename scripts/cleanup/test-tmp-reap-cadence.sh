#!/usr/bin/env bash
# test-tmp-reap-cadence.sh - tmp-reap-cadence.sh: the hourly crontab line that runs
# scripts/tmp-reap.sh --apply, armed once and never twice.
# Hermetic: HOME, crontab, runner dir and the reaper are stubs inside a mktemp dir.
# Never touches the real crontab and never reaps anything.
# Exit: 0 = all pass, 1 = a case failed.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_ROOT="$(cd "$DIR/../.." && pwd)"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

W="$(mktemp -d "${TMPDIR:-/tmp}/tmpreap-cad.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_CRONTAB_LOCK="$W/crontab.lock"

P="$W/primary"
mkdir -p "$P/scripts/cleanup" "$P/scripts/lib"
git init -q "$P"
cp "$DIR/tmp-reap-cadence.sh" "$P/scripts/cleanup/" 2>/dev/null || true
for f in git-clean.sh crontab-locked-rmw.sh prim.sh canon-path.sh test-run-guard cadence-format.sh; do
    cp "$REAL_ROOT/scripts/lib/$f" "$P/scripts/lib/"
done
cat > "$P/scripts/tmp-reap.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >> "$STUB_DIR/reaper.log"
exit "$(cat "$STUB_DIR/reaper.rc" 2>/dev/null || echo 0)"
SH
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
CAD="$P/scripts/cleanup/tmp-reap-cadence.sh"
export STUB_DIR="$W"

TAB="$W/tab"
# shellcheck disable=SC2016  # the stub's own ${1:-} stays literal
printf '#!/usr/bin/env bash\nif [ "${1:-}" = "-l" ]; then cat "%s"; else cat > "%s"; fi\n' "$TAB" "$TAB" > "$W/crontab"
chmod +x "$W/crontab"
export TMPREAP_CRONTAB="$W/crontab"
export TMPREAP_RUNNER_DIR="$W/runner"
: > "$W/proc-self"
export TMPREAP_PROC_SELF="$W/proc-self"
rows() { grep -cE '^[[:space:]]*[^[:space:]#].*[[:space:]]# HIMMEL-TmpReap$' "$TAB"; }

printf '30 3 * * 1 /usr/bin/other-job\n' > "$TAB"
bash "$CAD" arm --auto >"$W/arm1.out" 2>&1
check "arm --auto exits 0" 0 $?
check "arm --auto leaves one tagged row" 1 "$(rows)"
grep -Eq '^25 \* \* \* \* "' <<< "$(grep '# HIMMEL-TmpReap' "$TAB")" && pass "the row fires every hour at :25" || fail "row is not hourly: $(grep '# HIMMEL-TmpReap' "$TAB")"
grep -qF '/usr/bin/other-job' "$TAB" && pass "the operator's other job is kept" || fail "other job dropped"
[ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "the runner is written executable" || fail "no executable runner"
grep -qF 'himmel-cadence-runner-format:' "$W/runner/tmp-reap-cadence.sh" && pass "the runner carries the format stamp" || fail "runner has no format stamp"

cp "$TAB" "$W/tab.before"
bash "$CAD" arm --auto >"$W/arm2.out" 2>&1
check "second arm --auto exits 0" 0 $?
check "second arm --auto leaves one row" 1 "$(rows)"
cmp -s "$TAB" "$W/tab.before" && pass "second arm --auto leaves the crontab byte-identical" || fail "crontab changed on the second arm"

bash "$CAD" arm >"$W/arm3.out" 2>&1
check "plain arm over an armed row exits 3" 3 $?
check "refused arm leaves one row" 1 "$(rows)"
bash "$CAD" arm --force >"$W/arm4.out" 2>&1
check "arm --force exits 0" 0 $?
check "arm --force leaves one row" 1 "$(rows)"

: > "$W/reaper.log"
bash "$W/runner/tmp-reap-cadence.sh"
check "the runner exits 0" 0 $?
check "the reaper is called once, with --apply, in the primary checkout" "$P|--apply" "$(cat "$W/reaper.log")"
echo 3 > "$W/reaper.rc"
bash "$W/runner/tmp-reap-cadence.sh"
check "a failing reaper makes the runner fail with its code" 3 $?
rm -f "$W/reaper.rc"

bash "$CAD" disarm >/dev/null 2>&1
rm -rf "$W/runner"
cp "$TAB" "$W/tab.before"
bash "$CAD" arm --dry-run --force >"$W/dry.out" 2>&1
check "arm --dry-run exits 0" 0 $?
cmp -s "$TAB" "$W/tab.before" && pass "arm --dry-run leaves the crontab alone" || fail "dry-run changed the crontab"
[ ! -e "$W/runner/tmp-reap-cadence.sh" ] && pass "arm --dry-run writes no runner" || fail "dry-run wrote a runner"

bash "$CAD" arm >/dev/null 2>&1
check "arm after a disarm re-arms" 1 "$(rows)"
bash "$CAD" disarm >"$W/dis.out" 2>&1
check "disarm exits 0" 0 $?
check "disarm removes the row" 0 "$(rows)"
grep -qF '/usr/bin/other-job' "$TAB" && pass "disarm keeps the other job" || fail "disarm dropped the other job"
[ ! -e "$W/runner/tmp-reap-cadence.sh" ] && pass "disarm removes the runner" || fail "runner left behind"
bash "$CAD" arm --auto >"$W/auto-after.out" 2>&1
check "arm --auto after a disarm exits 0" 0 $?
check "arm --auto after an operator disarm adds no row" 0 "$(rows)"
bash "$CAD" arm >/dev/null 2>&1
check "a plain arm clears the disarm and arms" 1 "$(rows)"

bash "$CAD" status >"$W/st.out" 2>&1
grep -q '^ARMED  *HIMMEL-TmpReap' "$W/st.out" && pass "status reports ARMED" || fail "status: $(cat "$W/st.out")"
bash "$CAD" disarm >/dev/null 2>&1
bash "$CAD" status >"$W/st2.out" 2>&1
grep -q '^not armed  *HIMMEL-TmpReap' "$W/st2.out" && pass "status reports not armed" || fail "status: $(cat "$W/st2.out")"

rm -f "$W/runner/.operator-disarmed"
printf '#25 * * * * "/x/tmp-reap-cadence.sh" # HIMMEL-TmpReap\n0 1 * * * echo hi # HIMMEL-TmpReap in a note\n' > "$TAB"
bash "$CAD" arm --auto >/dev/null 2>&1
check "a commented-out row does not count as armed" 1 "$(rows)"
grep -qF 'echo hi # HIMMEL-TmpReap in a note' "$TAB" && pass "a job that only mentions the tag in a note is kept by arm" || fail "arm dropped an unrelated job"
bash "$CAD" disarm >/dev/null 2>&1
grep -qF 'echo hi # HIMMEL-TmpReap in a note' "$TAB" && pass "a job that only mentions the tag in a note is kept by disarm" || fail "disarm dropped an unrelated job"

cat > "$W/racecron" <<'SH'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/cnt" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_DIR/cnt"
if [ "${1:-}" = "-l" ]; then
    [ "$n" -lt 2 ] || : > "$STUB_DIR/runner/.operator-disarmed"
    cat "$STUB_DIR/tab"
else cat > "$STUB_DIR/tab"; fi
SH
chmod +x "$W/racecron"
rm -f "$W/runner/.operator-disarmed" "$W/cnt"; : > "$TAB"
mkdir -p "$W/runner"; printf '#!/bin/sh\n# seeded runner\n' > "$W/runner/tmp-reap-cadence.sh"; chmod 700 "$W/runner/tmp-reap-cadence.sh"
cp "$W/runner/tmp-reap-cadence.sh" "$W/runner-seed.sh"
TMPREAP_CRONTAB="$W/racecron" bash "$CAD" arm --auto >"$W/race.out" 2>&1
check "arm --auto exits 0 when a disarm lands while it waits for the lock" 0 $?
check "arm --auto adds no row when a disarm lands while it waits for the lock" 0 "$(rows)"
[ -f "$W/runner/.operator-disarmed" ] && pass "the operator's disarm marker survives that arm" || fail "the arm deleted the marker"
cmp -s "$W/runner/tmp-reap-cadence.sh" "$W/runner-seed.sh" && [ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "the skipped arm leaves the existing runner untouched" || fail "the skipped arm changed or deleted the runner"
if compgen -G "$W/runner/.prim-write.*" >/dev/null; then fail "staged runner left behind"; else pass "the skipped arm leaves no staged runner behind"; fi
grep -q 'operator disarmed' "$W/race.out" && pass "that arm says the operator disarmed it" || fail "race output: $(cat "$W/race.out")"
bash "$CAD" arm --auto >/dev/null 2>&1
check "a later arm --auto exits 0" 0 $?
check "a later arm --auto still adds no row" 0 "$(rows)"
rm -f "$W/runner/.operator-disarmed" "$W/cnt"
printf '  #25 * * * * "/x/tmp-reap-cadence.sh" # HIMMEL-TmpReap\n' > "$TAB"
check "an indented commented-out row is not counted as armed by the test" 0 "$(rows)"
bash "$CAD" status >"$W/st-indented.out" 2>&1
grep -q '^not armed' "$W/st-indented.out" && pass "status ignores an indented commented-out row" || fail "status: $(cat "$W/st-indented.out")"
bash "$CAD" arm --auto >/dev/null 2>&1
check "arm --auto beside an indented commented-out row adds one active row" 1 "$(rows)"

cat > "$W/failcron" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then cat "$STUB_DIR/tab"; else cat > /dev/null; exit 1; fi
SH
cat > "$W/rowcron" <<'SH'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/rowcnt" 2>/dev/null || echo 0)
if [ "${1:-}" = "-l" ]; then
    n=$((n+1)); echo "$n" > "$STUB_DIR/rowcnt"
    cat "$STUB_DIR/tab"
    [ "$n" -lt 3 ] || echo '25 * * * * "/x/tmp-reap-cadence.sh" # HIMMEL-TmpReap'
else cat > "$STUB_DIR/tab"; fi
SH
chmod +x "$W/failcron" "$W/rowcron"
rm -f "$W/runner/.operator-disarmed"; : > "$TAB"
bash "$CAD" arm >/dev/null 2>&1
check "setup arm for the disarm failure rows" 1 "$(rows)"
[ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "setup arm wrote the runner" || fail "setup arm wrote no runner"
TMPREAP_CRONTAB="$W/failcron" bash "$CAD" disarm >/dev/null 2>&1
check "disarm exits 4 when the crontab write fails" 4 $?
[ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "a failed crontab write leaves the runner the row names" || fail "disarm deleted the runner although the row stays"
cat > "$W/cleanfail" <<'SH'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/cfcnt" 2>/dev/null || echo 0)
if [ "${1:-}" = "-l" ]; then
    n=$((n+1)); echo "$n" > "$STUB_DIR/cfcnt"
    [ "$n" -lt 3 ] || { echo "boom" >&2; exit 1; }
    cat "$STUB_DIR/tab"
else cat > "$STUB_DIR/tab"; fi
SH
chmod +x "$W/cleanfail"
rm -f "$W/cfcnt"
if TMPREAP_CRONTAB="$W/cleanfail" bash "$CAD" disarm >/dev/null 2>&1; then fail "disarm reported success though cleanup failed"; else pass "disarm fails when the cleanup step cannot read the crontab"; fi
check "that failed disarm already removed the row" 0 "$(rows)"
[ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "that failed disarm left the runner for a retry" || fail "runner gone after a failed cleanup"
bash "$CAD" disarm >/dev/null 2>&1
check "the retry exits 0" 0 $?
[ ! -e "$W/runner/tmp-reap-cadence.sh" ] && pass "the retry of disarm removes the runner a failed cleanup left" || fail "runner still there after the retry"
rm -f "$W/runner/.operator-disarmed"; : > "$TAB"
bash "$CAD" arm >/dev/null 2>&1
rm -f "$W/rowcnt"
TMPREAP_CRONTAB="$W/rowcron" bash "$CAD" disarm >"$W/rowcron.out" 2>&1
check "disarm exits 0 when a row came back after its write" 0 $?
grep -q 'left armed' "$W/rowcron.out" && pass "disarm says a new row was left armed" || fail "rowcron output: $(cat "$W/rowcron.out")"
[ -x "$W/runner/tmp-reap-cadence.sh" ] && pass "disarm keeps the runner when an active row is back under the lock" || fail "disarm deleted the runner of a row that came back"
bash "$CAD" disarm >/dev/null 2>&1
check "a plain disarm removes the row" 0 "$(rows)"
[ ! -e "$W/runner/tmp-reap-cadence.sh" ] && pass "a plain disarm removes the runner" || fail "runner left after a plain disarm"
rm -f "$W/runner/.operator-disarmed"

rm -f "$W/runner/tmp-reap-cadence.sh"; mkdir "$W/runner/tmp-reap-cadence.sh" || fail "fixture: cannot create the runner directory"
: > "$TAB"
bash "$CAD" arm >"$W/dirrunner.out" 2>&1
check "arm refuses a directory at the runner path with exit 4" 4 $?
grep -q 'is a directory' "$W/dirrunner.out" && pass "arm names the directory at the runner path" || fail "directory refusal: $(cat "$W/dirrunner.out")"
check "arm refuses a directory at the runner path and adds no row" 0 "$(rows)"
rm -rf "$W/runner/tmp-reap-cadence.sh"

cp "$P/scripts/lib/test-run-guard" "$W/guard.bak"
printf '#!/usr/bin/env bash\nexit 3\n' > "$P/scripts/lib/test-run-guard"
: > "$TAB"
bash "$CAD" arm >/dev/null 2>&1
check "a crashed test-run guard stops arm with its code" 3 $?
check "a crashed test-run guard leaves no row" 0 "$(rows)"
cp "$W/guard.bak" "$P/scripts/lib/test-run-guard"

bash "$CAD" arm >/dev/null 2>&1
bash "$CAD" disarm "" >/dev/null 2>&1
check "disarm with an empty argument exits 1" 1 $?
check "disarm with an empty argument leaves the row" 1 "$(rows)"
bash "$CAD" disarm --dryrun >/dev/null 2>&1
check "disarm with a misspelled flag exits 1" 1 $?
check "disarm with a misspelled flag leaves the row" 1 "$(rows)"
[ ! -e "$W/runner/.operator-disarmed" ] && pass "disarm with a misspelled flag writes no marker" || fail "marker written by a refused disarm"
bash "$CAD" disarm >/dev/null 2>&1

TMPREAP_PROC_SELF="$W/no-proc" bash "$CAD" arm --auto >"$W/noproc-auto.out" 2>&1
check "arm --auto on a platform with no /proc exits 0" 0 $?
check "arm --auto on a platform with no /proc adds no row" 0 "$(rows)"
TMPREAP_PROC_SELF="$W/no-proc" bash "$CAD" arm >"$W/noproc.out" 2>&1
check "a plain arm on a platform with no /proc exits 2" 2 $?
check "a plain arm on a platform with no /proc adds no row" 0 "$(rows)"

bash "$CAD" bogus >/dev/null 2>&1
check "an unknown subcommand exits 1" 1 $?
bash "$CAD" arm --bogus >/dev/null 2>&1
check "an unknown arm flag exits 1" 1 $?

echo "test-tmp-reap-cadence: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
