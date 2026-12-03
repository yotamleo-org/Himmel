#!/usr/bin/env bash
# scripts/handover/chief-kit/test-worker-event.sh - suite for worker-event.sh, the
# marker router that sends a worker's MERGED / WRAPPED message to wrap-merged.sh
# and escalates everything else. Hermetic: wrap-merged.sh and the manifest
# listing are stubs (the LE_WRAP / LE_LIST seams).
#
# Cases:
#   1. usage: missing --doc / --fleet / message              -> rc 2
#   2. MERGED #<pr> N<k>: wrap-merged gets --doc --fleet <worker doc> --pr <pr> -> HANDLED, rc 0
#   3. WRAPPED N<k> with no PR: no --pr passed               -> HANDLED, rc 0
#   4. READY / FINDING / unknown marker                      -> ESCALATE, rc 10, wrap-merged not run
#   5. no worker label in the message                           -> ESCALATE, rc 10
#   6. label not in the manifest                             -> ESCALATE, rc 10
#   7. wrap-merged fails (rc 3)                              -> ESCALATE naming rc=3, rc 10
#   8. message on stdin ("-") and a leading "- " bullet marker
#   12. a WRAPPED message that mentions deferred / follow-up / residual with no key -> ESCALATE
#   13. a WRAPPED worker whose doc has no PR: close-wrapped-worker.sh runs, HANDLED close-wrapped; a refused close -> ESCALATE
#   14. a label already closed (wrap-merged's `<label> WRAPPED, window closed.` bullet in the chief doc) -> HANDLED noop
#   15. READY with the auto_go flag on: auto-go.sh runs live; a sent GO -> HANDLED auto-go and an AUTO-GO bullet,
#       an auto-go refusal -> passed on and an AUTO-GO-REFUSED bullet, GO written but not sent -> rc 11
#
# Platform guard: Linux bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/worker-event.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/le-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

cat > "$W/wrap" <<'EOF'
#!/usr/bin/env bash
echo "wrap $*" >> "$LE_CALLS"
[ -z "${LE_WRAP_ERR:-}" ] || echo "$LE_WRAP_ERR" >&2
if [ "${LE_WRAP_PRINT:-}" = 1 ]; then printf '%s\n' "wrap-merged: closing" "pr=999" "wrap-merged: merged pr=123 sha=abcdef12"; fi
exit "${LE_WRAP_RC:-0}"
EOF
cat > "$W/list" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' /h/HIMMEL-1-N2078-foo-2026-10-14.md /h/HIMMEL-2-N2088-bar-2026-10-14.md /h/HIMMEL-3-qux-2026-10-14.md
EOF
cat > "$W/live" <<'EOF2'
#!/usr/bin/env bash
echo "live $*" >> "$LE_LIVE_CALLS"
[ -z "${LE_LIVE_ERR:-}" ] || echo "$LE_LIVE_ERR" >&2
exit "${LE_LIVE_RC:-0}"
EOF2
chmod +x "$W/wrap" "$W/list" "$W/live"
export LE_STATION_LOG="$W/station.log" LE_WRAP="$W/wrap" LE_LIST="$W/list" LE_STATION="$W/station" LE_CALLS="$W/calls" LE_LIVE="$W/live" LE_LIVE_CALLS="$W/live-calls" LE_STATION_STATE="$W/no-state"
: > "$W/doc"
run() { : > "$LE_CALLS"; : > "$LE_LIVE_CALLS"; printf '%s\n' "$1" > "$W/msg"; out="$(bash "$SCRIPT" --doc "$W/doc" --fleet "$W/fleet.json" "$W/msg" 2>/dev/null)"; rc=$?; calls="$(cat "$LE_CALLS")"; }

bash "$SCRIPT" >/dev/null 2>&1; check "1 no args rc" "$?" 2
bash "$SCRIPT" --doc "$W/doc" "$W/msg" >/dev/null 2>&1; check "1 no fleet rc" "$?" 2

run "MERGED #2566 → abcdef01 (N2088)"
check "2 rc" "$rc" 0
contains "2 stdout" "$out" "HANDLED wrap-merged N2088"
contains "2 wrap args" "$calls" "wrap --doc $W/doc --fleet $W/fleet.json /h/HIMMEL-2-N2088-bar-2026-10-14.md --pr 2566"

run "WRAPPED N2078. Lock released."
check "3 rc" "$rc" 0
contains "3 worker doc" "$calls" "/h/HIMMEL-1-N2078-foo-2026-10-14.md"
lacks "3 no --pr" "$calls" "--pr"

# a worker message that leads with its label and ticket key still routes
run "N2088 HIMMEL-2 MERGED #2566 → abcdef01 WRAPPED: lock released"
check "3b label-first rc" "$rc" 0
contains "3b label-first args" "$calls" "--pr 2566"

for m in "READY 2553 0780b95dcad44fe293c7798066626cd52bb2dce N2088" "FINDING N2088 (token x): q" "PUSHED abc N2088"; do
    run "$m"
    check "4 rc [$m]" "$rc" 10
    contains "4 escalate [$m]" "$out" "ESCALATE"
    check "4 wrap not run [$m]" "$calls" ""
done

run "WRAPPED. All done."
check "5 rc" "$rc" 10
contains "5 reason" "$out" "no-label"

run "WRAPPED N9999"
check "6 rc" "$rc" 10
contains "6 reason" "$out" "not-in-manifest"
check "6 wrap not run" "$calls" ""

run "WRAPPED N2078 after N2088 merged"
check "6b two labels rc" "$rc" 10
contains "6b reason" "$out" "ambiguous-label"
check "6b wrap not run" "$calls" ""

run "WRAPPED N2078 (N2078 again)"
check "6c same label twice rc" "$rc" 0

run "WRAPPED N2078. RESUME brief /h/HIMMEL-1-N2078b-foo-2026-10-15-RESUME.md"
check "6e 11192 label plus resume path rc" "$rc" 0
contains "6e 11192 HANDLED" "$out" "HANDLED wrap-merged N2078"
contains "6e 11192 wrap gets the listed worker" "$calls" "/h/HIMMEL-1-N2078-foo-2026-10-14.md"
run "WRAPPED N2078 after N2088 merged, RESUME /h/HIMMEL-1-N2078b-foo-RESUME.md"
check "6f two listed labels plus a path rc" "$rc" 10
contains "6f two listed labels reason" "$out" "ambiguous-label"
check "6f wrap not run" "$calls" ""
cat > "$W/list-succ-and-listed" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' /h/HIMMEL-1-N2078-foo-2026-10-14.md /h/HIMMEL-8-N4304b-resumed-2026-10-31-RESUME.md
EOF
chmod +x "$W/list-succ-and-listed"
LE_LIST="$W/list-succ-and-listed" run "WRAPPED N4304 after N2078 merged"
check "6g a listed label plus a label listed only through its successor rc" "$rc" 10
contains "6g reason" "$out" "ambiguous-label"
check "6g wrap not run" "$calls" ""

# a MERGED/WRAPPED from N4304 finds the resumed manifest entry N4304b
cat > "$W/list-resume" <<'EOF'
#!/usr/bin/env bash
[ "$#" -eq 1 ] && [ "${1##*/}" = fleet.json ] || exit 1
echo ok >> "$0.ran"
printf '%s\n' /h/HIMMEL-1-N2078-foo-2026-10-14.md /h/HIMMEL-8-N4304b-resumed-2026-10-31-RESUME.md
EOF
chmod +x "$W/list-resume"
LE_LIST="$W/list-resume" run "MERGED #4400 → abcdef01 (N4304)"
check "6d 8424 N4304 message, N4304b manifest entry: rc" "$rc" 0
contains "6d 8424 HANDLED" "$out" "HANDLED wrap-merged N4304"
contains "6d 8424 wrap gets the resumed entry" "$calls" "/h/HIMMEL-8-N4304b-resumed-2026-10-31-RESUME.md --pr 4400"
cat > "$W/list-resume2" <<'EOF'
#!/usr/bin/env bash
[ "$#" -eq 1 ] && [ "${1##*/}" = fleet.json ] || exit 1
echo ok >> "$0.ran"
printf '%s\n' /h/HIMMEL-8-N4304b-resumed-2026-10-31-RESUME.md /h/HIMMEL-8-N4304c-resumed-2026-11-01-RESUME.md
EOF
chmod +x "$W/list-resume2"
LE_LIST="$W/list-resume2" run "MERGED #4400 → abcdef01 (N4304)"
check "6d2 8424 two resumed entries for one label: rc" "$rc" 10
contains "6d2 8424 reason" "$out" "ESCALATE ambiguous-label"
check "6d2 8424 wrap not run" "$calls" ""
# a replay of a label already recorded closed cannot tell the closed worker from its successor
printf '%s\n' '- 10:00 N4304 WRAPPED, window closed.' > "$W/doc"
LE_LIST="$W/list-resume" run "MERGED #4400 → abcdef01 (N4304)"
check "6d3 8424 closed label with a successor entry: rc" "$rc" 10
contains "6d3 8424 reason" "$out" "ESCALATE ambiguous-label"
check "6d3 8424 wrap not run" "$calls" ""
: > "$W/doc"
# the label must match the doc's file name, not a directory or slug that mentions it
cat > "$W/list-slug" <<'EOF'
#!/usr/bin/env bash
[ "$#" -eq 1 ] && [ "${1##*/}" = fleet.json ] || exit 1
echo ok >> "$0.ran"
printf '%s\n' /h/N4304b-dir/HIMMEL-8-N9000-check-status.md /h/HIMMEL-8-N9000-see-N4304b-note.md
EOF
chmod +x "$W/list-slug"
# a list stub that failed would read as an empty manifest and make the not-in-manifest rows pass: prove it listed
rm -f "$W/list-slug.ran" "$W/list-resume.ran"
LE_LIST="$W/list-slug" run "WRAPPED N4304"
check "6d4 8424 a directory or slug naming N4304b is not the worker: rc" "$rc" 10
contains "6d4 8424 reason" "$out" "not-in-manifest N4304"
check "6d4 8424 wrap not run" "$calls" ""
check "6d4 8424 the list stub ran and listed" "$(cat "$W/list-slug.ran" 2>/dev/null)" "ok"
LE_LIST="$W/list-resume" run "WRAPPED N43"
check "6e 8424 a shorter label never matches N4304b: rc" "$rc" 10
contains "6e 8424 reason" "$out" "not-in-manifest N43"
check "6e 8424 the list stub ran and listed" "$(cat "$W/list-resume.ran" 2>/dev/null)" "ok"
rm -f "$W/list-resume.ran"
LE_LIST="$W/list-resume" run "WRAPPED N4399"
check "6f 8424 an unrelated label still escalates: rc" "$rc" 10
contains "6f 8424 reason" "$out" "not-in-manifest N4399"
check "6f 8424 wrap not run" "$calls" ""
check "6f 8424 the list stub ran and listed" "$(cat "$W/list-resume.ran" 2>/dev/null)" "ok"

LE_WRAP_RC=3 LE_WRAP_ERR="wrap-merged: step pr-state failed: PR #2566 is 'OPEN'" run "MERGED #2566 N2088"
check "7 rc" "$rc" 10
contains "7 escalate rc" "$out" "ESCALATE wrap-merged-failed rc=3"
contains "7 step surfaced" "$out" "step pr-state failed"

printf -- '- MERGED #2566 N2088\n' | bash "$SCRIPT" --doc "$W/doc" --fleet "$W/fleet.json" - >"$W/o" 2>&1; rc=$?
check "8 stdin bullet rc" "$rc" 0
contains "8 handled" "$(cat "$W/o")" "HANDLED wrap-merged N2088"

# 12. the station sync after a MERGED
cat > "$W/station" <<'EOF'
#!/usr/bin/env bash
echo "station $*" >> "$LE_CALLS"
echo "STEP marketplace rc=0"
echo "STATION=${LE_STATION_VAL:-OK}"
exit "${LE_STATION_RC:-0}"
EOF
chmod +x "$W/station"

# The sync runs detached (its --versions fetches and rebuilds are unbounded): the
# line comes back at once with station=pending, the sync's output lands in the log
# and its verdict in the state file tick.sh reads.
export LE_STATION_LOG="$W/station.log"
await() { local i=0; while [ "$i" -lt 50 ]; do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; i=$((i+1)); done; return 1; }

: > "$LE_STATION_LOG"
run "MERGED #2566 → abcdef01 (N2088)"
await "$LE_CALLS" "station --pr 2566"; check "12 station sync gets the PR" "$?" 0
contains "12 line says pending and names the log" "$out" "HANDLED wrap-merged N2088 station=pending log=$LE_STATION_LOG"
await "$LE_STATION_LOG" "STATION=OK"; check "12 sync output lands in the log" "$?" 0

cat > "$W/station-ld" <<'EOF'
#!/usr/bin/env bash
echo "LOCAL-DIFF luna_template scripts/foo.sh: echo local-patch"
echo "STATION=BEHIND:luna_template"
EOF
chmod +x "$W/station-ld"
: > "$LE_STATION_LOG"
LE_STATION="$W/station-ld" run "MERGED #2566 N2088"
await "$LE_STATION_LOG" "LOCAL-DIFF luna_template scripts/foo.sh: echo local-patch"; check "12 local-diff hunk reaches the log" "$?" 0

cat > "$W/station-hang" <<'EOF'
#!/usr/bin/env bash
sleep 6
EOF
chmod +x "$W/station-hang"
t0=$SECONDS
LE_STATION="$W/station-hang" run "MERGED #2566 N2088"
check "12 a hanging sync does not delay the handling" "$(( SECONDS - t0 < 4 ))" 1
check "12 hanging sync handled rc" "$rc" 0
contains "12 hanging sync still prints HANDLED" "$out" "HANDLED wrap-merged N2088 station=pending"
pkill -f "$W/station-hang" 2>/dev/null || true

run "WRAPPED N2078"
lacks "12 WRAPPED runs no station sync" "$calls" "station"

# 12e. a WRAPPED wrap starts the sync for the PR wrap-merged proved, not a bullet or other output
printf '%s\n' '# worker' '- PR 111 opened' '- READY 222 abcdef0123456789abcdef0123456789abcdef01 GREEN' '- WRAPPED — done' > "$W/HIMMEL-5-N5050-real-2026-11-04.md"
cat > "$W/list-real" <<'EOF3'
#!/usr/bin/env bash
printf '%s\n' "$LE_REAL_DOC"
EOF3
chmod +x "$W/list-real"
: > "$LE_STATION_LOG"
LE_REAL_DOC="$W/HIMMEL-5-N5050-real-2026-11-04.md" LE_LIST="$W/list-real" LE_WRAP_PRINT=1 run "WRAPPED N5050 done"
await "$LE_CALLS" "station --pr 123"; check "12e WRAPPED wrap starts station-sync with the PR wrap-merged proved" "$?" 0
contains "12e WRAPPED line says pending" "$out" "station=pending"
lacks "12e no --pr 111" "$(cat "$LE_CALLS")" "station --pr 111"
lacks "12e no --pr 222" "$(cat "$LE_CALLS")" "station --pr 222"
lacks "12e no --pr 999" "$(cat "$LE_CALLS")" "station --pr 999"
LE_WRAP_PRINT=1 run "MERGED #456 N2088"
await "$LE_CALLS" "station --pr 456"; check "12e a MERGED line keeps its own PR" "$?" 0
lacks "12e MERGED does not take the printed PR" "$(cat "$LE_CALLS")" "station --pr 123"

LE_WRAP_RC=3 run "MERGED #2566 N2088"
lacks "12 failed wrap runs no station sync" "$calls" "station"

# 9. the worker named only by its session name (the worker doc's stem) routes
run "WRAPPED HIMMEL-2-N2088-bar-2026-10-14 lock released"
check "9 session-name rc" "$rc" 0
contains "9 session-name worker doc" "$calls" "/h/HIMMEL-2-N2088-bar-2026-10-14.md"
run "WRAPPED HIMMEL-1-N2078-foo-2026-10-14 and HIMMEL-2-N2088-bar-2026-10-14"
check "9b two sessions rc" "$rc" 10
run "WRAPPED HIMMEL-3-qux-2026-10-14 lock released"
check "9d label-less session rc" "$rc" 0
contains "9d label-less session worker doc" "$calls" "/h/HIMMEL-3-qux-2026-10-14.md"
run "WRAPPED HIMMEL-3-qux-2026-10-14-retry lock released"
contains "9e longer unlisted session does not match a listed stem" "$out" "ESCALATE no-label"
run "WRAPPED HIMMEL-9-nobody-2026-10-14"
contains "9c unknown session still no-label" "$out" "ESCALATE no-label"

# 10. a handled event re-renders the workers line; an escalated one does not
run "WRAPPED N2078"
contains "10 live-state ran" "$(cat "$LE_LIVE_CALLS")" "live $W/doc"
run "READY 1 abc N2078"
check "10b no live-state on escalate" "$(cat "$LE_LIVE_CALLS")" ""
LE_WRAP_RC=3 run "WRAPPED N2078"
check "10c no live-state when wrap failed" "$(cat "$LE_LIVE_CALLS")" ""
LE_LIVE_RC=1 LE_LIVE_ERR="live-state: boom" run "WRAPPED N2078"
check "10d live-state failure rc" "$rc" 0
contains "10d live-state failure surfaced" "$out" "live-state=failed"

# 11. end to end with the real live-state.sh: the wrapped worker leaves the workers line
cat > "$W/c.md" <<'EOF2'
# chief

## Live state
legs: `N2078:nonce1:tok:11`
tick: x
EOF2
printf '{"legs":[]}\n' > "$W/c.fleet.json"
printf 'WRAPPED N2078\n' > "$W/msg"
out="$(LE_LIVE='' bash "$SCRIPT" --doc "$W/c.md" --fleet "$W/c.fleet.json" "$W/msg" 2>/dev/null)"; rc=$?
check "11 rc" "$rc" 0
lacks "11 workers line drops the wrapped worker" "$(cat "$W/c.md")" "N2078:"
contains "11 workers line is none" "$(cat "$W/c.md")" "workers: none"

# 12. a WRAPPED message that mentions deferred / follow-up / residual must name a ticket
run "WRAPPED N2078. Deferred: the retry path."
check "12a unkeyed deferred rc" "$rc" 10
contains "12a escalate reason" "$out" "ESCALATE unfiled-residual"
contains "12a names the line" "$out" "Deferred: the retry path."
check "12a wrap not run" "$calls" ""
run "$(printf 'WRAPPED N2078\n- follow-up: tighten the regex\n')"
check "12b unkeyed follow-up on a later line rc" "$rc" 10
run "WRAPPED N2078. Residual risk left for later."
check "12c unkeyed residual rc" "$rc" 10
run "WRAPPED N2078. Follow-up filed as HIMMEL-6200."
check "12d keyed follow-up rc" "$rc" 0
run "WRAPPED N2078. Deferred the retry path, no-ticket: operator accepted."
check "12e no-ticket reason rc" "$rc" 0
run "WRAPPED N2078. Deferred the retry path, no-ticket:"
check "12f empty no-ticket reason rc" "$rc" 10
run "WRAPPED N2078. No residuals, nothing deferred."
check "12g a negated mention rc" "$rc" 0
run "WRAPPED N2078. No residuals; follow-up: fix the retry path"
check "12g2 a negated mention does not hide an affirmative one on the same line rc" "$rc" 10
run "WRAPPED N2078. No residuals or follow-ups."
check "12g3 a coordinated negation rc" "$rc" 0
run "WRAPPED N2078 without fixing residuals"
check "12g4 an intervening non-modifier word is not a negation rc" "$rc" 10
run "WRAPPED N2078. No further follow-ups."
check "12g5 a modifier between the negator and the mention rc" "$rc" 0
run "WRAPPED N2078. Lock released."
check "12h a plain wrap rc" "$rc" 0
run "MERGED #2566 → abcdef01 N2088. Follow-up: x"
check "12i MERGED is not checked here rc" "$rc" 0

# 13. a WRAPPED worker whose doc names no PR (a research worker) is closed directly, not sent to wrap-merged
cat > "$W/close" <<'EOF3'
#!/usr/bin/env bash
echo "close $*" >> "$LE_CALLS"
[ -z "${LE_CLOSE_ERR:-}" ] || echo "$LE_CLOSE_ERR" >&2
exit "${LE_CLOSE_RC:-0}"
EOF3
chmod +x "$W/close"
export LE_CLOSE="$W/close"
printf '%s\n' '## Results' '- 10:00 LIVE - start' '- 10:30 WRAPPED research done' > "$W/HIMMEL-4-N3001-research-2026-10-14.md"
printf '%s\n' '## Results' '- 10:00 READY 2553 abc' > "$W/HIMMEL-5-N3002-shipped-2026-10-14.md"
cat > "$W/list13" <<EOF3
#!/usr/bin/env bash
printf '%s\n' $W/HIMMEL-4-N3001-research-2026-10-14.md $W/HIMMEL-5-N3002-shipped-2026-10-14.md
EOF3
chmod +x "$W/list13"

LE_LIST="$W/list13" run "WRAPPED N3001. Research only."
check "13 no-PR rc" "$rc" 0
contains "13 no-PR prints HANDLED" "$out" "HANDLED close-wrapped N3001"
contains "13 close gets the fleet and the worker doc" "$calls" "close --fleet $W/fleet.json $W/HIMMEL-4-N3001-research-2026-10-14.md"
lacks "13 wrap-merged not run" "$calls" "wrap --doc"
# read-sink-ok: LE_LIVE_CALLS is the suite's own scratch file under $W
contains "13 live-state ran" "$(cat "$LE_LIVE_CALLS")" "live $W/doc"

LE_LIST="$W/list13" run "WRAPPED N3002."
contains "13 a doc with a PR still goes to wrap-merged" "$calls" "wrap --doc"
lacks "13 a doc with a PR does not close directly" "$calls" "close"

LE_CLOSE_RC=3 LE_CLOSE_ERR="close-wrapped-worker: refusing - queue lock held" LE_LIST="$W/list13" run "WRAPPED N3001."
check "13 refused close rc" "$rc" 10
contains "13 refused close escalates" "$out" "ESCALATE close-wrapped-failed rc=3"
contains "13 refusal surfaced" "$out" "queue lock held"
# read-sink-ok: LE_LIVE_CALLS is the suite's own scratch file under $W
check "13 refused close runs no live-state" "$(cat "$LE_LIVE_CALLS")" ""

OPEN_ERR="wrap-merged: step pr-state failed: PR #2553 is 'OPEN', not MERGED"
LE_WRAP_RC=3 LE_WRAP_ERR="$OPEN_ERR" LE_LIST="$W/list13" run "WRAPPED N3002. PR 2553 open."
check "13e open-PR wrap rc" "$rc" 0
contains "13e open-PR wrap prints HANDLED close-wrapped" "$out" "HANDLED close-wrapped N3002"
contains "13e wrap-merged ran first" "$calls" "wrap --doc"
contains "13e close gets the fleet and the worker doc" "$calls" "close --fleet $W/fleet.json $W/HIMMEL-5-N3002-shipped-2026-10-14.md"
lacks "13e open-PR wrap starts no station sync" "$out" "station=pending"
# read-sink-ok: LE_LIVE_CALLS is the suite's own scratch file under $W
contains "13e live-state ran" "$(cat "$LE_LIVE_CALLS")" "live $W/doc"
LE_WRAP_RC=3 LE_WRAP_ERR="$OPEN_ERR" LE_CLOSE_RC=4 LE_CLOSE_ERR="close-wrapped-worker: refusing - not WRAPPED" LE_LIST="$W/list13" run "WRAPPED N3002."
check "13e refused close rc" "$rc" 10
contains "13e refused close escalates" "$out" "ESCALATE close-wrapped-failed rc=4"
contains "13e refusal surfaced" "$out" "not WRAPPED"
LE_WRAP_RC=3 LE_WRAP_ERR="wrap-merged: step pr-state failed: gh pr view 2553: could not resolve" LE_LIST="$W/list13" run "WRAPPED N3002."
check "13e unreadable PR rc" "$rc" 10
contains "13e unreadable PR escalates wrap-merged-failed" "$out" "ESCALATE wrap-merged-failed rc=3"
lacks "13e unreadable PR: close not run" "$calls" "close"
LE_WRAP_RC=3 LE_WRAP_ERR="$OPEN_ERR" LE_LIST="$W/list13" run "MERGED #2553 N3002"
check "13e MERGED on an OPEN PR rc" "$rc" 10
contains "13e MERGED on an OPEN PR escalates" "$out" "ESCALATE wrap-merged-failed rc=3"
lacks "13e MERGED on an OPEN PR: close not run" "$calls" "close"

# 13b. a WRAPPED that resolves to a successor doc with no PR of its own, while the original sibling names one,
# takes wrap-merged's merge verification, never the direct close
printf '%s\n' '## Results' '- 10:00 READY 2553 abc' '- 10:30 WRAPPED hand-off' > "$W/HIMMEL-6-N5001-orig-2026-10-14.md"
printf '%s\n' '## Results' '- 11:00 WRAPPED done' > "$W/HIMMEL-6-N5001b-orig-2026-10-14-RESUME.md"
printf '%s\n' '## Results' '- 10:30 WRAPPED hand-off' > "$W/HIMMEL-7-N5002-plain-2026-10-14.md"
printf '%s\n' '## Results' '- 11:00 WRAPPED done' > "$W/HIMMEL-7-N5002b-plain-2026-10-14-RESUME.md"
cat > "$W/list13b" <<EOF3
#!/usr/bin/env bash
printf '%s\n' $W/HIMMEL-6-N5001b-orig-2026-10-14-RESUME.md $W/HIMMEL-7-N5002b-plain-2026-10-14-RESUME.md
EOF3
chmod +x "$W/list13b"
LE_LIST="$W/list13b" run "WRAPPED N5001."
check "13b successor with a PR-marked original: rc" "$rc" 0
contains "13b successor with a PR-marked original goes to wrap-merged" "$calls" "wrap --doc $W/doc --fleet $W/fleet.json $W/HIMMEL-6-N5001b-orig-2026-10-14-RESUME.md"
lacks "13b successor with a PR-marked original is not closed directly" "$calls" "close"
LE_LIST="$W/list13b" run "WRAPPED N5002."
contains "13b successor and original both without a PR: direct close" "$calls" "close --fleet $W/fleet.json $W/HIMMEL-7-N5002b-plain-2026-10-14-RESUME.md"
lacks "13b no PR anywhere: wrap-merged not run" "$calls" "wrap --doc"
# a legacy-named original (-leg<k>-) and a multi-letter successor (N5004bc) are still siblings of one worker
printf '%s\n' '## Results' '- 10:00 READY 2554 abc' '- 10:30 WRAPPED hand-off' > "$W/HIMMEL-8-legN5004-orig-2026-10-14.md"
printf '%s\n' '## Results' '- 11:00 WRAPPED done' > "$W/HIMMEL-8-N5004bc-orig-2026-10-14-RESUME.md"
cat > "$W/list13c" <<EOF3
#!/usr/bin/env bash
printf '%s\n' $W/HIMMEL-8-N5004bc-orig-2026-10-14-RESUME.md
EOF3
chmod +x "$W/list13c"
LE_LIST="$W/list13c" run "WRAPPED N5004."
contains "13b legacy-named original with a PR goes to wrap-merged" "$calls" "wrap --doc $W/doc --fleet $W/fleet.json $W/HIMMEL-8-N5004bc-orig-2026-10-14-RESUME.md"
lacks "13b legacy-named original with a PR is not closed directly" "$calls" "close"
# 13d. unrelated docs in the directory cost no worker_base call each (the live handovers dir holds thousands;
# worker_base forks sed, so a sed shim counts the calls): the count with 40 extra unrelated docs equals the count without
D13="$W/d13d"; mkdir -p "$D13" "$W/shim"
cat > "$W/shim/sed" <<EOF5
#!/usr/bin/env bash
echo x >> "$W/sedcalls"
exec $(command -v sed) "\$@"
EOF5
chmod +x "$W/shim/sed"
printf '%s\n' '## Results' '- 10:30 WRAPPED done' > "$D13/HIMMEL-12-N5010-plain-2026-10-14.md"
cat > "$W/list13d" <<EOF6
#!/usr/bin/env bash
printf '%s\n' $D13/HIMMEL-12-N5010-plain-2026-10-14.md
EOF6
chmod +x "$W/list13d"
: > "$W/sedcalls"
PATH="$W/shim:$PATH" LE_LIST="$W/list13d" run "WRAPPED N5010."
contains "13d sole doc: direct close" "$calls" "close --fleet $W/fleet.json $D13/HIMMEL-12-N5010-plain-2026-10-14.md"
# read-sink-ok: sedcalls is the suite's own scratch file under $W
sed_alone="$(wc -l < "$W/sedcalls" | tr -d ' ')"
for i in $(seq 1 40); do printf '%s\n' '## Results' '- 10:00 READY 9999 abc' > "$D13/HIMMEL-$((100 + i))-N$((7000 + i))-other-2026-10-14.md"; done
: > "$W/sedcalls"
PATH="$W/shim:$PATH" LE_LIST="$W/list13d" run "WRAPPED N5010."
contains "13d with unrelated PR-naming docs present: still a direct close" "$calls" "close --fleet $W/fleet.json $D13/HIMMEL-12-N5010-plain-2026-10-14.md"
# read-sink-ok: sedcalls is the suite's own scratch file under $W
check "13d unrelated docs add no worker_base calls" "$(wc -l < "$W/sedcalls" | tr -d ' ')" "$sed_alone"

LE_LIST="$W/list13" run "MERGED #2566 N3001"
contains "13 MERGED never takes the close path" "$calls" "wrap --doc"

# a worker already closed has left the manifest; wrap-merged's chief-doc bullet proves it
printf '%s\n' '- 10:00 MERGED #2566 → abcdef01 (N9999, HIMMEL-9 Done). N9999 WRAPPED, window closed.' > "$W/doc"
run "WRAPPED N9999"
check "14 re-run on a closed worker rc" "$rc" 0
check "14 re-run on a closed worker prints HANDLED noop" "$out" "HANDLED noop N9999"
check "14 nothing runs" "$calls" ""
run "MERGED #2566 N9999"
check "14 a MERGED re-run is a noop too" "$out" "HANDLED noop N9999"
run "WRAPPED N999"
contains "14 a label that is only a prefix of the closed one still escalates" "$out" "ESCALATE not-in-manifest N999"
: > "$W/doc"

# 15. READY: with the auto_go flag on it goes to auto-go.sh (a stub through LE_AUTOGO), live; the chief doc gets an AUTO-GO bullet
H40=0780b95dcad44fe293c7798066626cd52bb2dce0
wait_for_autogo_call() { local i=0; while [ ! -s "$LE_CALLS" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done; calls="$(cat "$LE_CALLS")"; }
pause_then_read_calls() { sleep 1; calls="$(cat "$LE_CALLS")"; }
cat > "$W/autogo" <<'EOF3'
#!/usr/bin/env bash
echo "autogo $*" >> "$LE_CALLS"
[ -z "${LE_AUTOGO_ERR:-}" ] || echo "$LE_AUTOGO_ERR" >&2
[ -z "${LE_AUTOGO_OUT:-}" ] || echo "$LE_AUTOGO_OUT"
exit "${LE_AUTOGO_RC:-0}"
EOF3
chmod +x "$W/autogo"
printf 'auto_go\toff\tfeature\tHIMMEL-8349\tHIMMEL-8404\t2099-01-01\tfixture\nstacked_series\toff\tfeature\tHIMMEL-8349\tHIMMEL-8349\t2099-01-01\tfixture\n' > "$W/flags.tsv"
export HIMMEL_FLAGS_TSV="$W/flags.tsv" HIMMEL_CONFIG_DIR="$W/no-conf" LE_AUTOGO="$W/autogo"
unset HIMMEL_FLAG_AUTO_GO

run "READY 2553 $H40 GREEN N2088"; wait_for_autogo_call
check "15a flag off: rc" "$rc" 10
check "15a flag off: ESCALATE marker-READY, as before" "$out" "ESCALATE marker-READY"
check "15a flag off: auto-go runs once, dry" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/fleet.json --worker N2088 2553 $H40"

LE_AUTOGO_RC=3 LE_AUTOGO_OUT="auto-go: refusing - chief relay" run "READY 2553 $H40 GREEN N2088"; wait_for_autogo_call
check "15a1 a failed dry run: rc unchanged" "$rc" 10
check "15a1 a failed dry run: ESCALATE marker-READY unchanged" "$out" "ESCALATE marker-READY"
LE_AUTOGO_RC=0 LE_AUTOGO_OUT="WOULD-GO 2553 $H40" run "READY 2553 $H40 GREEN N2088"; wait_for_autogo_call
check "15a2 a WOULD-GO dry run: still ESCALATE marker-READY" "$out" "ESCALATE marker-READY"
run "N2088 READY 2553 $H40 GREEN"; wait_for_autogo_call
check "15a3 a label-first READY dry-runs the same" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/fleet.json --worker N2088 2553 $H40"
run "READY 2553 abc N2088"; pause_then_read_calls
check "15a4 no full head: no dry run" "$calls" ""
run "READY 2553 $H40 GREEN"; pause_then_read_calls
check "15a5 no worker label: no dry run" "$calls" ""
check "15a5 no worker label: ESCALATE marker-READY unchanged" "$out" "ESCALATE marker-READY"
run "READY 2553 $H40 N2078 N2088"; pause_then_read_calls
check "15a6 two labels: no dry run" "$calls" ""

export HIMMEL_FLAG_AUTO_GO=1
printf '# chief\n\n## Results\n' > "$W/doc"
lastb() { tail -n 1 "$W/doc" | sed 's/^- [0-9][0-9]:[0-9][0-9] //'; }
LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N2088 bus=#7 qid=q1" run "READY 2553 $H40 GREEN N2088"
check "15b a sent GO is handled: rc" "$rc" 0
check "15b a sent GO is handled" "$out" "HANDLED auto-go N2088"
check "15b auto-go runs live (no --dry-run) for the worker" "$calls" "autogo --doc $W/doc --fleet $W/fleet.json --worker N2088 2553 $H40"
check "15b the chief doc carries the AUTO-GO bullet" "$(lastb)" "AUTO-GO #2553 0780b95d qid=q1 to N2088"

LE_AUTOGO_RC=10 LE_AUTOGO_OUT="ESCALATE auto-go 3 ready-go did not print READY-GO PASS" run "READY 2553 $H40 GREEN N2088"
check "15c an auto-go escalation is passed on: rc" "$rc" 10
check "15c an auto-go escalation is passed on" "$out" "ESCALATE auto-go 3 ready-go did not print READY-GO PASS"
check "15c the chief doc carries the AUTO-GO-REFUSED bullet" "$(lastb)" "AUTO-GO-REFUSED #2553 3"

LE_AUTOGO_RC=3 LE_AUTOGO_OUT="auto-go: refusing - chief relay" run "READY 2553 $H40 GREEN N2088"
check "15d another auto-go exit: rc" "$rc" 10
contains "15d another auto-go exit is an error, never a retryable -failed" "$out" "ESCALATE auto-go-error rc=3 auto-go: refusing"

LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N2088 bus=#7 qid=none" run "N2088 READY 2553 $H40 GREEN"
check "15e a label-first READY routes the same" "$out" "HANDLED auto-go N2088"
check "15e qid none in the bullet" "$(lastb)" "AUTO-GO #2553 0780b95d qid=none to N2088"

LE_AUTOGO_RC=11 LE_AUTOGO_OUT="GO-WRITTEN 2553 $H40 qid=q1 bus-failed: no live session
SENDMESSAGE to=HIMMEL-2-N2088-bar-2026-10-14 :: GO 2553 $H40 - merge with: bash m.sh --go f" run "READY 2553 $H40 GREEN N2088"
check "15g GO written, bus not delivered: rc 11" "$rc" 11
contains "15g the message for the chief to send is passed on" "$out" "SENDMESSAGE to=HIMMEL-2-N2088-bar-2026-10-14 :: GO 2553"
check "15g the chief doc carries the AUTO-GO bullet, bus failed" "$(lastb)" "AUTO-GO #2553 0780b95d qid=q1 to N2088 bus-failed"

LE_AUTOGO_OUT="WOULD-GO 2553 $H40" run "READY 2553 $H40 GREEN N2088"
contains "15h a WOULD-GO from a live run is an error" "$out" "ESCALATE auto-go-error rc=0 WOULD-GO"
LE_AUTOGO_OUT="GO-SENT 2554 $H40 to N2088 bus=#7 qid=q1" run "READY 2553 $H40 GREEN N2088"
contains "15h a GO-SENT for another PR is an error" "$out" "ESCALATE auto-go-error rc=0 GO-SENT 2554"

# a warning auto-go.sh prints on stderr before its answer does not hide the answer
WARN="auto-go: warning - the audit row could not be written to /x"
LE_AUTOGO_ERR="$WARN" LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N2088 bus=#7 qid=q1" run "READY 2553 $H40 GREEN N2088"
check "15j a sent GO behind a stderr warning is handled" "$out" "HANDLED auto-go N2088"
LE_AUTOGO_ERR="$WARN" LE_AUTOGO_RC=11 LE_AUTOGO_OUT="GO-WRITTEN 2553 $H40 qid=q1 bus-failed: no live session
SENDMESSAGE to=HIMMEL-2-N2088-bar-2026-10-14 :: GO 2553" run "READY 2553 $H40 GREEN N2088"
check "15j a GO-WRITTEN behind a stderr warning: rc 11" "$rc" 11
check "15j a GO-WRITTEN behind a stderr warning: its answer line comes first" "$(printf '%s\n' "$out" | head -n 1)" "GO-WRITTEN 2553 $H40 qid=q1 bus-failed: no live session"
contains "15j a GO-WRITTEN behind a stderr warning: the warning is still passed on" "$out" "$WARN"
LE_AUTOGO_ERR="$WARN" LE_AUTOGO_RC=10 LE_AUTOGO_OUT="ESCALATE auto-go 3 not ready" run "READY 2553 $H40 GREEN N2088"
check "15j a refusal behind a stderr warning is passed on" "$out" "ESCALATE auto-go 3 not ready"

printf '# chief\n' > "$W/doc"
LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N2088 bus=#7 qid=q1" run "READY 2553 $H40 GREEN N2088"
check "15i a bullet that cannot be written leaves the GO handled: rc" "$rc" 0
contains "15i a bullet that cannot be written is reported" "$out" "HANDLED auto-go N2088 doc-bullet=failed"
: > "$W/doc"

run "READY 2553 abc N2088"
contains "15f a READY with no full head" "$out" "ESCALATE ready-unparsed"
check "15f auto-go not run" "$calls" ""
unset HIMMEL_FLAG_AUTO_GO HIMMEL_FLAGS_TSV HIMMEL_CONFIG_DIR LE_AUTOGO

# 16. series routing (stacked_series): the REAL series-ledger.py find on a real ledger and manifest file, never a stub.
# N8 passed the series to N9 (the ledger writer); each doc names a PR, so at base a WRAPPED from either runs wrap-merged.
printf 'auto_go\toff\tfeature\tHIMMEL-8349\tHIMMEL-8404\t2099-01-01\tfixture\nstacked_series\toff\tfeature\tHIMMEL-8349\tHIMMEL-8349\t2099-01-01\tfixture\n' > "$W/flags16.tsv"
export HIMMEL_FLAGS_TSV="$W/flags16.tsv" HIMMEL_CONFIG_DIR="$W/no-conf" LE_AUTOGO="$W/autogo" HIMMEL_FLAG_AUTO_GO=1 HIMMEL_FLAG_STACKED_SERIES=1
SD="$W/ser-docs"; mkdir -p "$SD"
SA="$SD/HIMMEL-5-N8-ser-2026-11-05.md"; SW="$SD/HIMMEL-5-N9-ser-2026-11-05-RESUME.md"
printf '%s\n' '## Results' '- 10:00 READY 2553 abc' '- 10:30 WRAPPED hand-off' > "$SA"
printf '%s\n' '## Results' '- 10:00 READY 2553 abc' > "$SW"
cat > "$W/list16" <<EOF16
#!/usr/bin/env bash
printf '%s\n' $SA $SW /h/HIMMEL-1-N2078-foo-2026-10-14.md
EOF16
chmod +x "$W/list16"
# mkser <dir> <manifest workers json>: a bucket whose ledger s16 has writer N9 after N8 passed the series on
mkser() {
    mkdir -p "$1/series"
    python3 -I "$HERE/series-ledger.py" create --ledger "$1/series/s16.json" --sid s16 --completes-ticket no --writer "$SA" >/dev/null 2>&1
    python3 -I "$HERE/series-ledger.py" pass --ledger "$1/series/s16.json" --from "$SA" --to "$SW" >/dev/null 2>&1
    printf '{"schema":1,"workers":[%s]}\n' "$2" > "$1/fleet.json"
}
runf() { : > "$LE_CALLS"; : > "$LE_LIVE_CALLS"; printf '%s\n' "$2" > "$W/msg"; out="$(LE_LIST="$W/list16" bash "$SCRIPT" --doc "$W/doc" --fleet "$1" "$W/msg" 2>/dev/null)"; rc=$?; calls="$(cat "$LE_CALLS")"; }
ROW8="{\"doc\":\"$SA\",\"label\":\"N8\"}"; ROW9="{\"doc\":\"$SW\",\"label\":\"N9\"}"
mkser "$W/s-ok" "$ROW8,$ROW9"
printf '# chief\n\n## Results\n' > "$W/doc"

runf "$W/s-ok/fleet.json" "WRAPPED N8. Lock released."
check "16.1 a WRAPPED from a passes-from doc: rc" "$rc" 0
check "16.1 it is closed, not wrap-merged" "$out" "HANDLED close-wrapped N8"
contains "16.1 close-wrapped-worker runs on the doc" "$calls" "close --fleet $W/s-ok/fleet.json $SA"
lacks "16.1 wrap-merged does not run" "$calls" "wrap --doc"

HIMMEL_FLAG_STACKED_SERIES=0 runf "$W/s-ok/fleet.json" "WRAPPED N8. Lock released."
contains "16.1b stacked_series off: the same WRAPPED still reaches wrap-merged" "$calls" "wrap --doc $W/doc --fleet $W/s-ok/fleet.json $SA"
check "16.1b it finishes: rc" "$rc" 0
check "16.1b it finishes: HANDLED" "$out" "HANDLED wrap-merged N8"

runf "$W/s-ok/fleet.json" "WRAPPED N9. Lock released."
contains "16.1c a WRAPPED from the current writer still reaches wrap-merged" "$calls" "wrap --doc $W/doc --fleet $W/s-ok/fleet.json $SW"
check "16.1c it finishes: rc" "$rc" 0
check "16.1c it finishes: HANDLED" "$out" "HANDLED wrap-merged N9"

runf "$W/s-ok/fleet.json" "WRAPPED N2078. Lock released."
contains "16.4 a non-series WRAPPED still reaches wrap-merged" "$calls" "wrap --doc $W/doc --fleet $W/s-ok/fleet.json /h/HIMMEL-1-N2078-foo-2026-10-14.md"
check "16.4 it finishes: rc" "$rc" 0
check "16.4 it finishes: HANDLED" "$out" "HANDLED wrap-merged N2078"

LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N9 bus=#7 qid=q1" runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"
check "16.2 a READY from the passes-from doc N8: rc" "$rc" 0
check "16.2 the GO addressee is the writer" "$out" "HANDLED auto-go N9"
check "16.2 auto-go is called with the writer's label" "$calls" "autogo --doc $W/doc --fleet $W/s-ok/fleet.json --worker N9 2553 $H40"
LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N9 bus=#7 qid=q1" runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N9"
check "16.2b a READY from the writer itself keeps its own label" "$calls" "autogo --doc $W/doc --fleet $W/s-ok/fleet.json --worker N9 2553 $H40"

mkser "$W/s-zero" "$ROW8"
runf "$W/s-zero/fleet.json" "READY 2553 $H40 GREEN N8"
check "16.3 writer doc in no manifest entry: rc" "$rc" 10
check "16.3 writer doc in no manifest entry escalates" "$out" "ESCALATE series-writer-unlisted"
check "16.3 no auto-go call" "$calls" ""
mkser "$W/s-two" "$ROW8,$ROW9,{\"doc\":\"$SW\",\"label\":\"N9b\"}"
runf "$W/s-two/fleet.json" "READY 2553 $H40 GREEN N8"
check "16.3 writer doc in two manifest entries: rc" "$rc" 10
check "16.3 writer doc in two manifest entries escalates" "$out" "ESCALATE series-writer-unlisted"
check "16.3 no auto-go call (two entries)" "$calls" ""

mkser "$W/s sp" "$ROW8,$ROW9"
LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N9 bus=#7 qid=q1" runf "$W/s sp/fleet.json" "READY 2553 $H40 GREEN N8"
contains "16.2c a space in the bucket path does not shift the role and label fields" "$calls" "--worker N9 2553 $H40"
LE_CLOSE_RC=0 runf "$W/s sp/fleet.json" "WRAPPED N8. Lock released."
check "16.1d a space in the bucket path: a passes-from WRAPPED is still closed" "$out" "HANDLED close-wrapped N8"

HIMMEL_FLAG_STACKED_SERIES=0 LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N8 bus=#7 qid=q1" runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"
contains "16.5 stacked_series off: a READY keeps its own label" "$calls" "--worker N8 2553"

HIMMEL_FLAG_STACKED_SERIES=bogus LE_AUTOGO_OUT="GO-SENT 2553 $H40 to N8 bus=#7 qid=q1" runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"
check "16.7 a stacked_series flag that cannot be read: rc" "$rc" 10
contains "16.7 it escalates, never reads as off" "$out" "ESCALATE series-flag-unreadable rc=2"
check "16.7 no auto-go call" "$calls" ""

mkser "$W/s-bad" "$ROW8,$ROW9"; printf '{not json' > "$W/s-bad/series/zz.json"
runf "$W/s-bad/fleet.json" "WRAPPED N8. Lock released."
contains "16.6 an unreadable ledger escalates instead of guessing a route" "$out" "ESCALATE series-find-failed rc=1"
check "16.6 nothing ran" "$calls" ""

cat > "$W/autogo-sleep" <<'EOF17'
#!/usr/bin/env bash
echo $$ > "$LE_SLEEP_PID"
sleep 20
EOF17
chmod +x "$W/autogo-sleep"
export LE_SLEEP_PID="$W/sleep.pid"
t0=$SECONDS
HIMMEL_FLAG_AUTO_GO=0 LE_AUTOGO="$W/autogo-sleep" LE_DRYRUN_BOUND=2 runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N2078"
el=$((SECONDS - t0))
check "17.1 a hung dry run: rc" "$rc" 10
check "17.1 a hung dry run: ESCALATE marker-READY" "$out" "ESCALATE marker-READY"
check "17.1 a hung dry run: the escalation returns within the bound (elapsed under 6s)" "$([ "$el" -lt 6 ] && echo yes || echo "no ${el}s")" yes
if timeout --version >/dev/null 2>&1; then
    i=0; while [ "$i" -lt 50 ] && [ ! -s "$LE_SLEEP_PID" ]; do sleep 0.1; i=$((i+1)); done
    check "17.1b the sleeping dry run started" "$([ -s "$LE_SLEEP_PID" ] && echo yes || echo no)" yes
    i=0; while [ "$i" -lt 100 ] && [ -s "$LE_SLEEP_PID" ] && kill -0 "$(cat "$LE_SLEEP_PID")" 2>/dev/null; do sleep 0.1; i=$((i+1)); done
    check "17.1b the bounded dry run is gone once its bound passed" "$(kill -0 "$(cat "$LE_SLEEP_PID" 2>/dev/null)" 2>/dev/null && echo alive || echo gone)" gone
else
    echo "ok - 17.1b skipped: no GNU timeout on this host"
fi
[ ! -s "$LE_SLEEP_PID" ] || kill "$(cat "$LE_SLEEP_PID")" 2>/dev/null
pkill -f "$W/autogo-sleep" 2>/dev/null
unset LE_SLEEP_PID

HIMMEL_FLAG_AUTO_GO=0 runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"; wait_for_autogo_call
check "17.2 a series READY: ESCALATE marker-READY unchanged" "$out" "ESCALATE marker-READY"
check "17.2 a series READY dry-runs under the ledger's writer label, not the message's" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/s-ok/fleet.json --worker N9 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N2078"; wait_for_autogo_call
check "17.3 a non-series READY dry-runs under the message's label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/s-ok/fleet.json --worker N2078 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 HIMMEL_FLAG_STACKED_SERIES=0 runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"; wait_for_autogo_call
check "17.4 stacked_series off: the dry run keeps the message's label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/s-ok/fleet.json --worker N8 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 runf "$W/s-zero/fleet.json" "READY 2553 $H40 GREEN N8"; wait_for_autogo_call
check "17.5 the writer is in no manifest entry: the dry run keeps the message's label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/s-zero/fleet.json --worker N8 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 runf "$W/s-bad/fleet.json" "READY 2553 $H40 GREEN N8"; wait_for_autogo_call
check "17.6 an unreadable ledger: the dry run keeps the message's label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/s-bad/fleet.json --worker N8 2553 $H40"
check "17.6 an unreadable ledger: ESCALATE marker-READY, never series-find-failed" "$out" "ESCALATE marker-READY"
HIMMEL_FLAG_AUTO_GO=0 LE_AUTOGO_RC=3 LE_AUTOGO_OUT="auto-go: refusing" runf "$W/s-ok/fleet.json" "READY 2553 $H40 GREEN N8"; wait_for_autogo_call
check "17.7 a failing, printing dry run changes nothing: rc" "$rc" 10
check "17.7 a failing, printing dry run changes nothing: out" "$out" "ESCALATE marker-READY"
unset HIMMEL_FLAG_AUTO_GO HIMMEL_FLAG_STACKED_SERIES HIMMEL_FLAGS_TSV HIMMEL_CONFIG_DIR LE_AUTOGO

cat > "$W/list18" <<'EOF18'
#!/usr/bin/env bash
printf '%s\n' /h/HIMMEL-9564-N5765f-resumed-2026-11-10-RESUME.md /h/HIMMEL-9500-N5653b-other-2026-11-09-RESUME.md
EOF18
chmod +x "$W/list18"
export HIMMEL_FLAGS_TSV="$W/flags.tsv" HIMMEL_CONFIG_DIR="$W/no-conf" LE_AUTOGO="$W/autogo" HIMMEL_FLAG_AUTO_GO=1
GOOUT="GO-SENT 2553 $H40 to N5653b bus=#7 qid=q1"
LE_LIST="$W/list18" LE_AUTOGO_OUT="$GOOUT" run "READY 2553 $H40 GREEN N5653b"
check "18a a READY naming N5653b: HANDLED under that label" "$out" "HANDLED auto-go N5653b"
check "18a a READY naming N5653b: auto-go gets the suffixed label" "$calls" "autogo --doc $W/doc --fleet $W/fleet.json --worker N5653b 2553 $H40"
LE_LIST="$W/list18" LE_AUTOGO_OUT="$GOOUT" run "READY 2553 $H40 GREEN HIMMEL-9564-N5765f-resumed-2026-11-10-RESUME"
check "18b a READY naming only the session name: auto-go gets the stem's label N5765f" "$calls" "autogo --doc $W/doc --fleet $W/fleet.json --worker N5765f 2553 $H40"
LE_LIST="$W/list18" LE_AUTOGO_OUT="$GOOUT" run "READY 2553 $H40 GREEN N5653"
check "18c a READY naming the bare label of a resumed worker: auto-go gets the manifest's N5653b" "$calls" "autogo --doc $W/doc --fleet $W/fleet.json --worker N5653b 2553 $H40"
LE_LIST="$W/list18" LE_AUTOGO_OUT="$GOOUT" run "N5653b READY 2553 $H40 GREEN"
check "18d a label-first READY from a suffixed worker: auto-go gets N5653b" "$calls" "autogo --doc $W/doc --fleet $W/fleet.json --worker N5653b 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 LE_LIST="$W/list18" run "READY 2553 $H40 GREEN N5653b"; wait_for_autogo_call
check "18e flag off: the dry run gets the suffixed label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/fleet.json --worker N5653b 2553 $H40"
HIMMEL_FLAG_AUTO_GO=0 LE_LIST="$W/list18" run "READY 2553 $H40 GREEN N5653"; wait_for_autogo_call
check "18f flag off: the dry run for a bare label gets the manifest's label" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/fleet.json --worker N5653b 2553 $H40"
LE_LIST="$W/list-slug" LE_AUTOGO_OUT="$GOOUT" run "READY 2553 $H40 GREEN N4304b"
check "18g a slug that mentions N4304b is not its worker: rc" "$rc" 10
contains "18g a slug that mentions N4304b is not its worker: reason" "$out" "ESCALATE not-in-manifest N4304b"
check "18g auto-go not run" "$calls" ""
LE_LIST="$W/list-slug" run "WRAPPED N4304b"
contains "18h a WRAPPED naming N4304b: reason" "$out" "ESCALATE not-in-manifest N4304b"
check "18h wrap-merged not run" "$calls" ""
LE_LIST="$W/list18" LE_AUTOGO_OUT="$GOOUT" run "READY 2553 $H40 GREEN N565"
contains "18i a shorter label never matches N5653b: reason" "$out" "ESCALATE not-in-manifest N565"
check "18i auto-go not run" "$calls" ""
HIMMEL_FLAG_AUTO_GO=0 LE_LIST="$W/list-slug" run "READY 2553 $H40 GREEN N4304b"; wait_for_autogo_call
check "18j flag off: the dry run never takes a slug's doc for the worker" "$calls" "autogo --dry-run --doc $W/doc --fleet $W/fleet.json --worker N4304b 2553 $H40"
unset HIMMEL_FLAG_AUTO_GO HIMMEL_FLAGS_TSV HIMMEL_CONFIG_DIR LE_AUTOGO

unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY CHIEF_SESSION_NAME
AG="$W/ag"; mkdir -p "$AG/scripts/handover/chief-kit" "$AG/scripts/guardrails"
ln -s "$HERE/../../lib" "$AG/scripts/lib"; ln -s "$HERE/../../cr" "$AG/scripts/cr"
cp "$HERE/auto-go.sh" "$HERE/go-deliver.sh" "$HERE/close-facts.sh" "$AG/scripts/handover/chief-kit/"
printf '[]\n' > "$AG/scripts/guardrails/himmel-adapters.json"; printf '[]\n' > "$AG/scripts/guardrails/himmel-adopted.json"
printf '#!/usr/bin/env bash\nprintf "TRUST: hit scripts/ci/x.sh\\nREADY-GO PASS\\n"\n' > "$AG/scripts/handover/chief-kit/ready-go.sh"
git init -q "$AG"
cat > "$W/gh19" <<'EOF19'
#!/usr/bin/env bash
case "$*" in
    "repo view --json nameWithOwner"*) echo o/r ;;
    "repo view "*"--json defaultBranchRef"*) echo main ;;
    "pr view "*"--json state,headRefOid,baseRefName"*) printf '{"state":"OPEN","headRefOid":"%s","baseRefName":"main","title":"fix(x): [HIMMEL-1] t (#1)"}\n' "$LE_HEAD19" ;;
    "pr view "*"--json title"*) echo "fix(x): [HIMMEL-1] t (#1)" ;;
    "api repos/"*"/files"*) printf 'scripts/ci/x.sh\t\n' ;;
    *) exit 1 ;;
esac
EOF19
printf '#!/usr/bin/env bash\nprintf "HIMMEL-1\\tTask\\tIn Review\\tsummary\\n"\n' > "$W/jira19"
chmod +x "$W/gh19" "$W/jira19" "$AG/scripts/handover/chief-kit/auto-go.sh"
D19="$W/d19"; mkdir -p "$D19" "$W/root19"
BRIEF19="$D19/HIMMEL-9564-N5765f-resumed-2026-11-10-RESUME.md"
printf '> **Completes ticket:** no\n' > "$BRIEF19"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N5765f","lane":"native"}]}\n' "$BRIEF19" > "$D19/fleet.json"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\n' "$BRIEF19" > "$W/list19"; chmod +x "$W/list19"
printf '# chief\n\n## Live state\nlegs: none\n\n## Results\n' > "$W/doc19"
export HIMMEL_FLAGS_TSV="$W/flags.tsv" HIMMEL_CONFIG_DIR="$W/no-conf" HIMMEL_FLAG_AUTO_GO=1
export HANDOVER_DIR="$W/root19" USER_SLUG=u AUTO_GO_ANCHOR="$AG" GH_CMD="$W/gh19" JIRA_CMD="$W/jira19" LE_HEAD19="$H40"
for msg19 in "READY 2553 $H40 GREEN N5765f" "READY 2553 $H40 GREEN HIMMEL-9564-N5765f-resumed-2026-11-10-RESUME"; do
    out="$(LE_LIST="$W/list19" LE_AUTOGO="$AG/scripts/handover/chief-kit/auto-go.sh" bash "$SCRIPT" --doc "$W/doc19" --fleet "$D19/fleet.json" <(printf '%s\n' "$msg19") 2>&1)"; rc=$?
    check "19 [$msg19] a suffixed worker's READY on a trust-path hit: rc" "$rc" 10
    contains "19 [$msg19] it escalates at check 5" "$out" "ESCALATE auto-go 5 "
    contains "19 [$msg19] the refusal names the trust-path hit" "$out" "trust-path hit"
done
row19="$(tail -n 1 "$W/root19/u/"*/auto-go.jsonl 2>/dev/null)"
check "19 the audit row: checks 1-4 pass, 5 fails" "$(printf '%s' "$row19" | jq -r '[.checks[] | "\(.n)=\(.result)"] | join(",")' 2>/dev/null)" "1=pass,2=pass,3=pass,4=pass,5=fail"
check "19 the audit row: outcome escalate for the suffixed worker" "$(printf '%s' "$row19" | jq -r '"\(.worker) \(.outcome)"' 2>/dev/null)" "N5765f escalate"
check "19 no GO file is written" "$(find "$W/root19" -iname '*go*' -not -name 'auto-go.jsonl' -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
unset HIMMEL_FLAG_AUTO_GO HIMMEL_FLAGS_TSV HIMMEL_CONFIG_DIR AUTO_GO_ANCHOR GH_CMD JIRA_CMD LE_HEAD19

# The actual event route must persist before even a stub close.
PKEY=HIMMEL-9848
PDOC="$W/$PKEY-N42-proof.md"
printf '# proof\n## Results\n- 10:00 WRAPPED — proof %s verdict=CLOSE evidence=%s\n' "$PKEY" "$W/absent.md" > "$PDOC"
printf '#!/bin/bash\nprintf "%%s\\n" "%s"\n' "$PDOC" > "$W/proof-list"
cat > "$W/proof-close" <<'EOF'
#!/usr/bin/env bash
jq -e 'select(.action == "validate-proof" and .validation == "pending")' "$PROOF_TEST_BUCKET/owed.jsonl" >/dev/null || exit 77
echo close-after-proof >> "$LE_CALLS"
EOF
chmod +x "$W/proof-list" "$W/proof-close"
export PROOF_TEST_BUCKET="$W" PROOF_MIRROR_DIR="$W/no-mirror"
LE_LIST="$W/proof-list" LE_CLOSE="$W/proof-close" run "WRAPPED — proof $PKEY verdict=CLOSE evidence=$W/absent.md N42"
check "9848 proof event rc" "$rc" 0
contains "9848 close observes persisted pending obligation" "$calls" close-after-proof
before_proof="$(cat "$W/owed.jsonl" 2>/dev/null)"
LE_LIST="$W/proof-list" LE_CLOSE="$W/proof-close" run "WRAPPED — proof $PKEY verdict=CLOSE evidence=$W/absent.md N42"
check "9848 event replay appends nothing" "$(cat "$W/owed.jsonl" 2>/dev/null)" "$before_proof"
PROOF_OWE_BIN=/bin/false LE_LIST="$W/proof-list" LE_CLOSE="$W/proof-close" run "WRAPPED — proof $PKEY verdict=CLOSE evidence=$W/absent.md N42"
check "9848 writer failure event escalates" "$rc" 10
check "9848 writer failure never invokes close" "$calls" ""
printf '#!/bin/bash\nexit 0\n' > "$W/proof-list"
LE_LIST="$W/proof-list" LE_CLOSE="$W/proof-close" run "WRAPPED — proof $PKEY verdict=CLOSE evidence=$W/absent.md N42"
check "9848 vanished manifest replay succeeds" "$rc" 0
check "9848 vanished manifest replay retains one obligation" "$(wc -l < "$W/owed.jsonl" 2>/dev/null | tr -d ' ')" 1
unset PROOF_TEST_BUCKET PROOF_MIRROR_DIR

D16="$W/d16"; mkdir -p "$D16"
W16="$D16/HIMMEL-16-N6016-closed-2026-10-14.md"
printf '%s\n' '## Results' '- 10:00 LIVE — x' '- 10:30 WRAPPED — done' > "$W16"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\n' "$W16" > "$W/list16"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nsleep 10\necho slow-wrap >> "$LE_CALLS"\n' > "$W/slowwrap"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/lockfree"
printf '#!/usr/bin/env bash\nexit 3\n' > "$W/lockheld"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/nosessions"
printf '#!/usr/bin/env bash\nprintf "4242\\tHIMMEL-16-N6016-closed-2026-10-14\\tm\\t1\\n"\n' > "$W/livesession"
chmod +x "$W/list16" "$W/slowwrap" "$W/lockfree" "$W/lockheld" "$W/nosessions" "$W/livesession"
printf '%s\n' '- 10:40 MERGED #77 (N6016). N6016 WRAPPED, window closed.' > "$W/doc"
t0=$SECONDS
LE_LIST="$W/list16" LE_WRAP="$W/slowwrap" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6016"
check "16 closed worker rc" "$rc" 0
contains "16 closed worker is done, not escalated" "$out" "HANDLED closed-already N6016"
lacks "16 no ESCALATE" "$out" "ESCALATE"
check "16 returns within 5 s" "$([ $((SECONDS - t0)) -lt 5 ] && echo fast || echo slow)" fast
check "16 nothing ran" "$calls" ""
LE_LIST="$W/list16" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/livesession" run "WRAPPED N6016"
contains "16 live session: the normal path still runs" "$calls" "close --fleet"
LE_LIST="$W/list16" LE_LOCK="$W/lockheld" LE_SESSIONS="$W/nosessions" run "WRAPPED N6016"
contains "16 held lock: the normal path still runs" "$calls" "close --fleet"
: > "$W/doc"
LE_LIST="$W/list16" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6016"
contains "16 not yet closed by the chief: the normal path still runs" "$calls" "close --fleet"

cat > "$W/gh" <<'EOF4'
#!/usr/bin/env bash
echo "gh $*" >> "$LE_CALLS"
[ "${LE_GH_RC:-0}" -eq 0 ] || exit "$LE_GH_RC"
echo "${LE_GH_STATE:-OPEN} ${LE_GH_HEAD:-0780b95dcad44fe293c7798066626cd52bb2dce0}"
EOF4
chmod +x "$W/gh"
export LE_GH="$W/gh" HIMMEL_FLAGS_TSV="$W/flags.tsv" HIMMEL_CONFIG_DIR="$W/no-conf" LE_AUTOGO="$W/autogo" HIMMEL_FLAG_AUTO_GO=1
printf '# chief\n\n## Results\n' > "$W/doc"
STALE="ESCALATE auto-go 2 PR 2553 is MERGED, not OPEN"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="$STALE" LE_GH_STATE=MERGED run "READY 2553 $H40 GREEN N2088"
check "17a a stale READY for a MERGED PR: rc" "$rc" 0
contains "17a a stale READY for a MERGED PR is handled" "$out" "HANDLED stale-ready N2088"
lacks "17a no ESCALATE" "$out" "ESCALATE"
contains "17a the PR state is read through gh" "$calls" "gh pr view 2553 --json state"
check "17a the chief doc names the worker as closed, not escalated" "$(lastb)" "STALE-READY PR 2553 0780b95d MERGED, N2088 closed, not escalated"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="ESCALATE auto-go 2 PR 2553 is CLOSED, not OPEN" LE_GH_STATE=CLOSED run "READY 2553 $H40 GREEN N2088"
check "17a2 a CLOSED PR never landed its work, so it still escalates: rc" "$rc" 10
contains "17a2 a CLOSED PR still escalates" "$out" "ESCALATE auto-go 2 PR 2553 is CLOSED, not OPEN"
lacks "17a2 a CLOSED PR is not handled" "$out" "HANDLED"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="$STALE" LE_GH_STATE=MERGED LE_GH_HEAD=1111111111111111111111111111111111111111 run "READY 2553 $H40 GREEN N2088"
check "17a3 a MERGED PR at another head (a fix pushed after the merge) still escalates: rc" "$rc" 10
contains "17a3 a MERGED PR at another head still escalates" "$out" "ESCALATE auto-go 2 PR 2553 is MERGED, not OPEN"
lacks "17a3 a MERGED PR at another head is not handled" "$out" "HANDLED"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="$STALE" LE_GH_STATE=OPEN run "READY 2553 $H40 GREEN N2088"
check "17b the refusal text for a PR that is OPEN still escalates: rc" "$rc" 10
contains "17b the refusal text for a PR that is OPEN still escalates" "$out" "ESCALATE auto-go 2 PR 2553 is MERGED, not OPEN"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="$STALE" LE_GH_RC=1 run "READY 2553 $H40 GREEN N2088"
check "17b2 a PR state that cannot be read still escalates: rc" "$rc" 10
lacks "17b2 a PR state that cannot be read is not handled" "$out" "HANDLED"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="ESCALATE auto-go 2 PR 2553's head is now abc, not $H40" LE_GH_STATE=MERGED run "READY 2553 $H40 GREEN N2088"
contains "17c a head mismatch still escalates" "$out" "ESCALATE auto-go 2 PR 2553's head is now abc"
LE_AUTOGO_RC=10 LE_AUTOGO_OUT="ESCALATE auto-go 2 PR 9999 is MERGED, not OPEN" LE_GH_STATE=MERGED run "READY 2553 $H40 GREEN N2088"
contains "17c a refusal for another PR still escalates" "$out" "ESCALATE auto-go 2 PR 9999 is MERGED"
LE_AUTOGO_RC=3 LE_AUTOGO_OUT="auto-go: refusing - chief relay" LE_GH_STATE=MERGED run "READY 2553 $H40 GREEN N2088"
contains "17d an auto-go failure with no such text still escalates auto-go-error" "$out" "ESCALATE auto-go-error rc=3"
unset LE_GH HIMMEL_FLAG_AUTO_GO HIMMEL_FLAGS_TSV HIMMEL_CONFIG_DIR LE_AUTOGO
: > "$W/doc"

export LE_STATION_STATE="$W/station.state"
printf '%s\n' "BEHIND:plugins,hermes" > "$LE_STATION_STATE"
run "WRAPPED N2078"
await "$LE_CALLS" "station --heal --bucket $W --chief doc"; check "18 a wake while BEHIND starts the heal" "$?" 0
check "18 the wake itself is still handled" "$rc" 0
printf '%s\n' "BEHIND:codex" > "$LE_STATION_STATE"
run "FINDING N2088 (token x): q"
await "$LE_CALLS" "station --heal"; check "18 an escalated wake heals too" "$?" 0
check "18 and keeps its escalation rc" "$rc" 10
printf '%s\n' "ok" > "$LE_STATION_STATE"
run "WRAPPED N2078"; sleep 0.4
lacks "18 an ok station is not healed" "$(cat "$LE_CALLS")" "--heal"
printf '%s\n' "BEHIND:pending" > "$LE_STATION_STATE"
run "WRAPPED N2078"; sleep 0.4
lacks "18 a sync in flight is not healed" "$(cat "$LE_CALLS")" "--heal"
rm -f "$LE_STATION_STATE"
run "WRAPPED N2078"; sleep 0.4
lacks "18 no state file is not healed" "$(cat "$LE_CALLS")" "--heal"
printf '%s\n' "BEHIND:plugins" > "$LE_STATION_STATE"
run "MERGED #77 N2088"
await "$LE_CALLS" "station --pr 77"; check "18 a MERGED wake starts its own sync" "$?" 0
sleep 0.4
lacks "18 and no second, heal run beside it" "$(cat "$LE_CALLS")" "--heal"

mkdir -p "$W/hhome/vault"
export LE_HOME="$W/hhome" LE_VERS="$W/vers" LE_UCALLS="$W/ucalls" LE_UPDATE="$W/update-w" LE_SS="$HERE/station-sync.sh"
cat > "$W/vers" <<'EOF2'
==> himmel ecosystem versions
    component      state    installed   available   note
    himmel         current  v1          v1
    plugins        behind   1/2         2 declared  version drift: a
    jira_cli       behind   built       source
    2 behind, 0 undetermined.
EOF2
cat > "$W/update-w" <<'EOF2'
#!/usr/bin/env bash
echo "update $*" >> "$LE_UCALLS"
case "$1" in
    --only) c="$2"; [ "$c" != marketplace ] || c=plugins
        sed "s/^\\(    $c  *\\)behind/\\1current/" "$LE_VERS" > "$LE_VERS.n" && mv "$LE_VERS.n" "$LE_VERS"; exit 0 ;;
    --versions) cat "$LE_VERS"; ! grep -qw behind "$LE_VERS"; exit ;;
esac
exit 0
EOF2
cat > "$W/station-real" <<'EOF2'
#!/usr/bin/env bash
echo "station $*" >> "$LE_CALLS"
export HOME="$LE_HOME" SS_UPDATE="$LE_UPDATE" SS_STATE="$LE_STATION_STATE" SS_PRIMARY="$LE_HOME" SS_QMD_CLONE="$LE_HOME/none" SS_VAULT="$LE_HOME/vault"
exec bash "$LE_SS" "$@"
EOF2
chmod +x "$W/update-w" "$W/station-real"
: > "$LE_UCALLS"; printf '%s\n' "BEHIND:plugins,jira_cli" > "$LE_STATION_STATE"
LE_STATION="$W/station-real" run "WRAPPED N2078"
LE_STATION="$W/station-real" run "WRAPPED N2078"
LE_STATION="$W/station-real" run "WRAPPED N2078"
await "$LE_STATION_STATE" "ok"; check "18f the three wakes leave the station ok" "$?" 0
sleep 0.5
check "18f the marketplace step ran once" "$(grep -c 'update --only marketplace' "$LE_UCALLS")" 1
check "18f the jira_cli step ran once" "$(grep -c 'update --only jira_cli' "$LE_UCALLS")" 1
check "18f --versions then shows none behind" "$(grep -cE '^ +(plugins|jira_cli) +behind' "$LE_VERS")" 0

HDOC="$W/HIMMEL-5-N5555-halt-2026-11-26.md"
cat > "$W/list-halt" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$LE_HDOC"
EOF
cat > "$W/lock-halt" <<'EOF'
#!/usr/bin/env bash
[ "${LE_LOCK_HELD:-0}" != 1 ]
EOF
chmod +x "$W/list-halt" "$W/lock-halt"
export LE_HDOC="$HDOC"
printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n- 10:30 HALTED - fleet pause\n' > "$HDOC"
: > "$W/doc"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N5555 fleet pause"
check "19a HALTED tail, lock free: rc" "$rc" 10
check "19a HALTED tail, lock free: one wake naming the worker and its doc" "$out" "ESCALATE halted-closable N5555 doc=$HDOC"
check "19a nothing was wrapped or closed" "$calls" ""
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" LE_LOCK_HELD=1 run "HALTED N5555 fleet pause"
check "19b HALTED tail, lock held: rc" "$rc" 10
check "19b HALTED tail, lock held: not closable" "$out" "ESCALATE marker-HALTED"
printf '# t\n\n## Results\n\n- 10:30 HALTED - fleet pause\n- 10:45 LIVE - resumed\n' > "$HDOC"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N5555 fleet pause"
check "19c HALTED message but the doc resumed: not closable" "$out" "ESCALATE marker-HALTED"
printf '# t\n\n## Results\n\n- 10:30 HALTED - fleet pause\n' > "$HDOC"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED fleet pause, no label"
check "19d HALTED with no worker named: the old escalation" "$out" "ESCALATE marker-HALTED"
printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n\n## Chief Rulings\n\n- 10:30 HALTED - fleet pause\n' > "$HDOC"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N5555 fleet pause"
check "19f a HALTED bullet below a Chief Rulings section is the tail: one wake" "$out" "ESCALATE halted-closable N5555 doc=$HDOC"
printf '# t\n\n## Results\n\n- 10:30 HALTED - fleet pause\n\n## Chief Rulings\n\n- 10:45 LIVE - resumed\n' > "$HDOC"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N5555 fleet pause"
check "19g a LIVE below the rulings section after the halt: not closable" "$out" "ESCALATE marker-HALTED"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N9999 fleet pause"
check "19e HALTED for a worker not in the manifest: the old escalation" "$out" "ESCALATE marker-HALTED"
printf '%s\n' '- 10:00 N9999 WRAPPED, window closed.' > "$W/doc"
LE_LIST="$W/list-halt" LE_LOCK="$W/lock-halt" run "HALTED N9999 fleet pause"
check "19h HALTED for a worker already closed and gone from the manifest: noop" "$out" "HANDLED noop N9999"
: > "$W/doc"

D20="$W/d20"; mkdir -p "$D20"
W20="$D20/HIMMEL-20-N6020-closed-by-hand-2026-10-14.md"
printf '%s\n' '## Results' '- 10:00 LIVE — x' '- 10:20 READY #77 abc' '- 10:30 WRAPPED — done' > "$W20"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\n' "$W20" > "$W/list20"
chmod +x "$W/list20"
printf '# chief\n\n## Results\n' > "$W/doc"
t0=$SECONDS
LE_STEP_BOUND=1 LE_LIST="$W/list20" LE_WRAP="$W/slowwrap" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6020"
check "20a a closed worker whose wrap outlives its bound: rc" "$rc" 0
contains "20a it is done, not escalated" "$out" "HANDLED closed-already N6020"
lacks "20a no ESCALATE" "$out" "ESCALATE"
check "20a returns within 5 s" "$([ $((SECONDS - t0)) -lt 5 ] && echo fast || echo slow)" fast
check "20a the chief doc names the worker as closed, not escalated" "$(lastb)" "CLOSED-ALREADY N6020 WRAPPED, window closed, relay step outlived 1s, not escalated"
printf '# chief\n\n## Results\n' > "$W/doc"
printf '#!/usr/bin/env bash\nprintf "4242\\tHIMMEL-20-N6020-closed-by-hand-2026-10-14\\tm\\t1\\n"\n' > "$W/livesession20"
chmod +x "$W/livesession20"
LE_STEP_BOUND=1 LE_LIST="$W/list20" LE_WRAP="$W/slowwrap" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/livesession20" run "WRAPPED N6020"
check "20b a live session: rc" "$rc" 10
check "20b a live session escalates relay-timeout" "$out" "ESCALATE relay-timeout N6020 rc=124 limit=1s"
LE_STEP_BOUND=1 LE_LIST="$W/list20" LE_WRAP="$W/slowwrap" LE_LOCK="$W/lockheld" LE_SESSIONS="$W/nosessions" run "WRAPPED N6020"
check "20c a held queue lock escalates relay-timeout" "$out" "ESCALATE relay-timeout N6020 rc=124 limit=1s"
printf '%s\n' '## Results' '- 10:00 LIVE — x' '- 10:20 READY #77 abc' > "$W20"
LE_STEP_BOUND=1 LE_LIST="$W/list20" LE_WRAP="$W/slowwrap" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6020"
check "20d a worker whose doc is not terminal escalates relay-timeout" "$out" "ESCALATE relay-timeout N6020 rc=124 limit=1s"
printf '%s\n' '## Results' '- 10:00 LIVE — x' '- 10:20 READY #77 abc' '- 10:30 WRAPPED — done' > "$W20"
printf '#!/usr/bin/env bash\nsleep 3\necho "wrap-merged: step pr-state failed: PR #77 is '"'"'OPEN'"'"'" >&2\nexit 3\n' > "$W/slowopen"
printf '#!/usr/bin/env bash\nsleep 20\n' > "$W/slowclose"
chmod +x "$W/slowopen" "$W/slowclose"
printf '# chief\n\n## Results\n' > "$W/doc"
t0=$SECONDS
LE_STEP_BOUND=4 LE_LIST="$W/list20" LE_WRAP="$W/slowopen" LE_CLOSE="$W/slowclose" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6020"
contains "20e a slow wrap then a slow close share one bound: closed, not escalated" "$out" "HANDLED closed-already N6020"
check "20e both steps together stay under one bound" "$([ $((SECONDS - t0)) -lt 6 ] && echo fast || echo slow)" fast
printf '%s\n' '# chief' '' '## Results' '- 22:56 LIVE — wrapped worker HIMMEL-20-N6020-closed-by-hand-2026-10-14 was WRAPPED and lock-free; the waiter closed its window' > "$W/doc"
LE_LIST="$W/list20" LE_LOCK="$W/lockfree" LE_SESSIONS="$W/nosessions" run "WRAPPED N6020"
contains "20f a sweep close bullet naming the stem still runs wrap-merged: the merge record and retirement are not skipped" "$calls" "wrap --doc"
contains "20f it is handled by wrap-merged" "$out" "HANDLED wrap-merged N6020"
: > "$W/doc"

D21="$W/d21"; mkdir -p "$D21"
chief21="$D21/chief-ZZ.md"
w21="$D21/HIMMEL-21-N6021-next-step-2026-11-27.md"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\n' "$w21" > "$W/list21"
chmod +x "$W/list21"
doc21() {
    local flag=$1; shift
    rm -f "$D21/owed.jsonl"
    printf '# chief\n\n## Results\n' > "$chief21"
    { printf '# worker\n\n> **Completes ticket:** %s\n\n## Results (newest at the bottom)\n' "$flag"; printf '%s\n' "$@"; } > "$w21"
}
mkdir -p "$D21/mirror"
run21() { : > "$LE_CALLS"; : > "$LE_LIVE_CALLS"; printf '%s\n' "$1" > "$W/msg"; out="$(PROOF_MIRROR_DIR="$D21/mirror" LE_LIST="$W/list21" bash "$SCRIPT" --doc "$chief21" --fleet "$D21/chief.fleet.json" "$W/msg" 2>/dev/null)"; rc=$?; }
owed21() {
    if [ -f "$D21/owed.jsonl" ]; then jq -rs "[.[] | select(.op == \"add\")] | $1" "$D21/owed.jsonl"; else echo none; fi
}
step21='map(select(.kind == "step")) | .[0]'

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: spec rev 2 sha256 260e1fdf724eae75e28fbf75b472c0f4 and a plan' '- 10:10 WRAPPED — design leg, no PR'
run21 "WRAPPED N6021"
check "21a design wrap: still handled" "$rc/${out%% *}" "0/HANDLED"
check "21a design wrap: one owed step row for the ticket, a chief sign" "$(owed21 "$step21 | .key + \"/\" + .actor + \"/\" + .chief")" "HIMMEL-21/chief/chief-ZZ"
contains "21a the row names the sign step and the spec" "$(owed21 "$step21 | .text")" "sign the design (last spec hash named: 260e1fdf724e) if it is not signed yet"
check "21a the row carries a due date" "$(owed21 "$step21 | .due | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}\$\")")" true
check "21a the step is the only row: no notice row points at it" "$(owed21 'length')" 1
run21 "WRAPPED N6021"
check "21b a replayed wrap adds no second row" "$(owed21 'length')" 1

doc21 no '- 10:00 LIVE — READY 77 abc' '- 10:10 WRAPPED — PR #77 partial merge, ticket stays open'
run21 "WRAPPED N6021"
contains "21c partial merge wrap: the owed row names the next slice" "$(owed21 "$step21 | .text")" "launch the next slice"
lacks "21c and asks for no signature" "$(owed21 "$step21 | .text")" "sign the design"
check "WE1 the step row's identity is sha256 of 'worker-event-next-step <stem>'" "$(owed21 "$step21 | .identity")" "$(printf '%s' "worker-event-next-step ${w21##*/}" | sed 's/\.md$//' | python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"
contains "WE1 the step row's text holds the full phrase" "$(owed21 "$step21 | .text")" "HIMMEL-21 next step: launch the next slice, or close HIMMEL-21 by hand when nothing remains"
check "WE1 the step row carries its source doc and the worker label" "$(owed21 "$step21 | .source_doc + \"|\" + .source_label")" "$w21|N6021"

w21two="$D21/HIMMEL-21-N6022-second-slice-2026-11-28.md"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s\n' "$w21two" > "$W/list21two"
chmod +x "$W/list21two"
printf '%s\n' '# worker' '' '> **Completes ticket:** no' '' '## Results (newest at the bottom)' '- 11:00 WRAPPED — second slice' > "$w21two"
run21two() { : > "$LE_CALLS"; : > "$LE_LIVE_CALLS"; printf '%s\n' 'WRAPPED N6022' > "$W/msg"; out="$(PROOF_MIRROR_DIR="$D21/mirror" LE_LIST="$W/list21two" bash "$SCRIPT" --doc "$chief21" --fleet "$D21/chief.fleet.json" "$W/msg" 2>/dev/null)"; rc=$?; }
openrows21() { bash "$HERE/owe.sh" list --bucket "$D21" --json | jq 'length'; }
run21two
check "21h two workers wrap on one ticket: both handled, one open row" "$rc/${out%% *}/$(openrows21)" "0/HANDLED/1"
bash "$HERE/owe.sh" close --bucket "$D21" --id o1 --key HIMMEL-21 >/dev/null
run21 "WRAPPED N6021"
check "21i a replayed wrap whose step was closed adds none" "$rc/$(openrows21)" "0/0"
run21two
check "21i after the close, a later worker's wrap writes a new step" "$rc/$(openrows21)/$(owed21 'map(select(.kind == "step")) | length')" "0/1/2"

for state21 in 'status: "Done"' 'statusCategory: "Done"'; do
    doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
    printf '%s\n' '---' "$state21" '---' '# t' > "$D21/mirror/HIMMEL-21.md"
    run21 "WRAPPED N6021"
    check "21j a ticket already Done ($state21) gets no wrap step" "$rc/$(owed21 'length')" "0/none"
done
printf '%s\n' '---' 'status: "In Progress"' '---' '# t' 'status: "Done"' > "$D21/mirror/HIMMEL-21.md"
doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
check "21j control: an open ticket whose body says Done still gets the step" "$rc/$(owed21 'length')" "0/1"
rm -f "$D21/mirror/HIMMEL-21.md"

doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
sed -i 's/^> \*\*Completes ticket:\*\* no$/&\n> **Proof leg:** HIMMEL-21/' "$w21" # gnu-ok: the chief kit is Linux-only
run21 "WRAPPED N6021"
check "21k a proof worker by its brief header writes no wrap step" "$(owed21 'map(select(.kind == "step")) | length' | sed 's/^none$/0/')" 0
doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — proof HIMMEL-21 verdict=KEEP'
run21 "WRAPPED N6021"
check "21k a proof worker by its wrap tail writes no wrap step" "$(owed21 'map(select(.kind == "step")) | length' | sed 's/^none$/0/')" 0
doc21 no '- 10:10 WRAPPED — proof HIMMEL-21 verdict=KEEP' '- 10:12 LIVE — the chief read the WRAPPED bullet'
run21 "WRAPPED N6021"
check "21k a later note that only quotes the wrap does not hide the proof tail" "$(owed21 'map(select(.kind == "step")) | length' | sed 's/^none$/0/')" 0
doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — the proof HIMMEL-21 asked for is owed'
run21 "WRAPPED N6021"
check "21k control: prose that mentions a proof still writes the step" "$(owed21 'map(select(.kind == "step")) | length')" 1
doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — design leg; the sibling doc reads WRAPPED — proof HIMMEL-21'
run21 "WRAPPED N6021"
check "21k control: a quoted proof tail inside an ordinary wrap still writes the step" "$(owed21 'map(select(.kind == "step")) | length')" 1

doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
printf '%s\n' 'WRAPPED N6021' > "$W/msg"
PROOF_MIRROR_DIR="$D21/mirror" LE_LIST="$W/list21" flock -o "$D21" timeout 5 bash "$SCRIPT" --doc "$chief21" --fleet "$D21/chief.fleet.json" "$W/msg" >/dev/null 2>&1; rc=$?
check "21l while another wrap holds the bucket, this one waits and writes nothing" "$rc/$(owed21 'length')" "124/none"
doc21 yes '- 10:00 LIVE — x' '- 10:10 WRAPPED — done'
PROOF_MIRROR_DIR="$D21/mirror" LE_LIST="$W/list21" flock -o "$D21" timeout 5 bash "$SCRIPT" --doc "$chief21" --fleet "$D21/chief.fleet.json" "$W/msg" >/dev/null 2>&1; rc=$?
check "21l a wrap that owes no step never waits for the bucket" "$rc/$(owed21 'length')" "0/none"
doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
check "21l once the bucket is free it writes the step" "$rc/$(owed21 'length')" "0/1"

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: spec sha256 abcdef0123456789, the operator signs this one' '- 10:10 WRAPPED — design leg'
run21 "WRAPPED N6021"
check "21d an operator-signed design: the row is the operator's" "$(owed21 "$step21 | .actor")" operator
contains "21d and names the operator ask" "$(owed21 "$step21 | .text")" "ask the operator to sign the design (last spec hash named: abcdef012345)"

conditional='if it is not signed yet, then dispatch the build'
doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: spec sha256 abcdef0123456789' '- 10:10 WRAPPED — design signed by chief DY; build legs in order'
run21 "WRAPPED N6021"
contains "21e a wrap that records a signature still owes the build, and asks to sign only if unsigned" "$(owed21 "$step21 | .text")" "$conditional"

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: spec rev 1 sha256 1111111111111111' '- 10:02 LIVE — design signed by chief DY' '- 10:05 LIVE — READY-TO-SIGN sent: spec rev 2 sha256 2222222222222222' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
contains "21e2 an earlier revision's signature never drops the sign step, and the last hash named wins" "$(owed21 "$step21 | .text")" "sign the design (last spec hash named: 222222222222) $conditional"

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: the design is up' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
contains "21e3 a request with no hash names none" "$(owed21 "$step21 | .text")" "sign the design $conditional"

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: rev 1, the operator signs this one' '- 10:05 LIVE — READY-TO-SIGN sent: rev 2, the chief signs this one' '- 10:10 WRAPPED — READY-TO-SIGN sent, ticket left open'
run21 "WRAPPED N6021"
check "21e5 the last request that names a signer wins" "$(owed21 "$step21 | .actor")" chief

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: the operator signs this one; no chief sign-off needed' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
check "21e6 within the deciding line the operator wins over a later chief phrase" "$(owed21 "$step21 | .actor")" operator

doc21 no '- 10:00 LIVE — READY-TO-SIGN sent: no operator sign-off needed; the chief signs this one' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021"
check "21e7 a negated operator sign-off is not an operator request" "$(owed21 "$step21 | .actor")" chief

doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — lock released'
run21 "WRAPPED N6021 READY-TO-SIGN sent: spec sha256 3333333333333333"
contains "21e4 a request only in the event message is a sign step" "$(owed21 "$step21 | .text")" "sign the design (last spec hash named: 333333333333)"

doc21 yes '- 10:00 LIVE — x' '- 10:10 WRAPPED — done'
run21 "WRAPPED N6021"
check "21f control: Completes ticket yes writes no owed row" "$(owed21 'length')" none

doc21 no '- 10:00 LIVE — x' '- 10:10 WRAPPED — design leg'
printf 'not json\n' > "$D21/owed.jsonl"
run21 "WRAPPED N6021"
check "21g an owed row that cannot be written refuses the cleanup" "$rc/$(cat "$LE_CALLS")" "10/"
contains "21g and says why" "$out" "ESCALATE next-step-owe-failed"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
