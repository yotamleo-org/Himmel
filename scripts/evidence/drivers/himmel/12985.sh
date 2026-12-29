#!/usr/bin/env bash
# evidence: the legacy PR poller and its watchdog are gone from the tree with nothing left referring to them, and an armed station's leftover poller and watchdog user units are disabled and removed together with the stale pr-poll enabled and watchdog flag files while its other units stay
# not-shown: a real systemd user manager stopping the timers and a live station carrying the old units; the unit directory and systemctl are fixtures (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html)
# verify: feature
# mutate: scripts/station-ops/retire-units.sh::RETIRED_SERVICES=(himmel-pr-poll.service himmel-pr-poll-watchdog.service)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

legacy="scripts/t3/pr-transition-poll.mjs scripts/t3/pr-transition-poll.test.mjs scripts/t3/pr-poll-watchdog.sh scripts/t3/test-pr-poll-watchdog.sh
scripts/station-ops/units/himmel-pr-poll.service scripts/station-ops/units/himmel-pr-poll.timer
scripts/station-ops/units/himmel-pr-poll-watchdog.service scripts/station-ops/units/himmel-pr-poll-watchdog.timer"

echo "1. the legacy poller and watchdog files"
for f in $legacy; do
    if [ -e "$f" ]; then echo "   still present: ${f##*/} at this ref"; fail "the legacy PR poller file ${f##*/} still exists"; fi
done
echo "   all 8 files are gone"

echo "2. a search for the poller names across the tree"
refs="$(grep -rIl -E 'pr-transition-poll|pr-poll-watchdog|himmel-pr-poll' . \
    --exclude-dir=node_modules --exclude-dir=.git 2>/dev/null \
    | grep -v -E '^\./scripts/(station-ops/(retire-units|test-retire-units|test-periodic-state)\.sh|evidence/drivers/himmel/12985\.sh)$')"
if [ -n "$refs" ]; then printf '%s\n' "$refs" | sed 's/^/   /'; fail "files outside the retirement code still name the poller"; fi
echo "   only the retirement script, its tests and this driver name them"

echo "3. retiring the units an armed station still carries"
[ -f scripts/station-ops/retire-units.sh ] || fail "no retire-units.sh at this ref"
grep -q 'retire-units.sh' scripts/station-ops/periodic-state.sh || fail "the periodic run does not call retire-units.sh"
. scripts/lib/prim.sh || fail "no prim.sh"
w=$(tmpdir) || fail "no scratch dir"
trap 'rm -rf "$w"' EXIT
ud="$w/units"
mkdir -p "$ud/timers.target.wants"
for u in himmel-pr-poll.service himmel-pr-poll.timer himmel-pr-poll-watchdog.service himmel-pr-poll-watchdog.timer himmel-station-periodic.service himmel-station-periodic.timer; do
    printf '[Unit]\nDescription=%s\n' "$u" > "$ud/$u"
done
for t in himmel-pr-poll.timer himmel-pr-poll-watchdog.timer himmel-station-periodic.timer; do
    ln -s "$ud/$t" "$ud/timers.target.wants/$t"
done
cat > "$w/systemctl" <<'SH'
#!/usr/bin/env bash
echo "systemctl $*" >> "$RU_CALLS"
SH
chmod +x "$w/systemctl"
export HOME="$w/home" RU_CALLS="$w/calls" HIMMEL_TEST_FIXTURE=1 PS_UNIT_DIR="$ud" PS_SYSTEMCTL="$w/systemctl" PS_OS=Linux
export PR_POLL_STATE_DIR="$w/poll"
mkdir -p "$PR_POLL_STATE_DIR"
for f in enabled watchdog.P0.flag; do : > "$PR_POLL_STATE_DIR/$f"; done
: > "$RU_CALLS"

out="$(bash scripts/station-ops/retire-units.sh 2>&1)"; rc=$?
while IFS= read -r line; do echo "   $line (ok)"; done <<<"$out"
[ "$rc" -eq 0 ] || fail "retire-units.sh exited $rc"
for u in himmel-pr-poll.service himmel-pr-poll.timer himmel-pr-poll-watchdog.service himmel-pr-poll-watchdog.timer; do
    if [ -e "$ud/$u" ] || [ -L "$ud/$u" ]; then fail "$u was not removed"; fi
done
for t in himmel-pr-poll.timer himmel-pr-poll-watchdog.timer; do
    if [ -L "$ud/timers.target.wants/$t" ]; then fail "the $t wants link was not removed"; fi
    grep -q "systemctl --user disable --now $t" "$RU_CALLS" || fail "$t was not disabled"
done
echo "   the poller and watchdog service and timer files and wants links are removed, both timers disabled"
[ -f "$ud/himmel-station-periodic.service" ] && [ -f "$ud/himmel-station-periodic.timer" ] && [ -L "$ud/timers.target.wants/himmel-station-periodic.timer" ] \
    || fail "the periodic units were not left alone"
echo "   the station periodic units are untouched"
for f in enabled watchdog.P0.flag; do
    if [ -e "$PR_POLL_STATE_DIR/$f" ]; then fail "the stale pr-poll $f was not removed"; fi
done
echo "   the stale pr-poll enabled file and watchdog P0 flag are removed"

: > "$RU_CALLS"
out="$(bash scripts/station-ops/retire-units.sh 2>&1)"; rc=$?
echo "   second run: $out"
if [ "$rc" -ne 0 ] || [ -s "$RU_CALLS" ]; then fail "a second run was not a no-op"; fi

echo "4. bash scripts/station-ops/test-retire-units.sh"
export TMPDIR="$w"
suite="$(bash scripts/station-ops/test-retire-units.sh 2>&1)"; rc=$?
printf '%s\n' "$suite" | grep -E '^FAIL' || true
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the retire-units suite failed"
echo "EVIDENCE-CLAIM holds"
