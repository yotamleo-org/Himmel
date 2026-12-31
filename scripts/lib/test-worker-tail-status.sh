#!/usr/bin/env bash
# scripts/lib/test-worker-tail-status.sh -- suite for worker_terminal_tail, the one rule that says
# whether a worker's newest status marker plus its queue-lock state mean the worker is finished.
#
# Rows: the truth table (WRAPPED finished; HALTED finished only with the lock free; every other
# marker, and an empty tail, never finished), then the real doc shapes the rule is read from
# (worker_tail_status on a doc that ends WRAPPED then HALTED).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$HERE/worker-tail-status.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/wts-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }

term() { bash -c '. "$1" && worker_terminal_tail "$2" "$3"' _ "$HELPER" "$1" "$2" >/dev/null 2>&1; echo $?; }

check "WRAPPED, lock free: finished" "$(term WRAPPED free)" 0
check "WRAPPED, lock held: finished (the worker wrote its own wrap)" "$(term WRAPPED held)" 0
check "HALTED, lock free: finished" "$(term HALTED free)" 0
check "HALTED, lock held: not finished" "$(term HALTED held)" 1
for m in LIVE READY BLOCKED FINDING RESOLVED RESUMED PARKED-USAGE ''; do
    check "[$m], lock free: not finished" "$(term "$m" free)" 1
done
check "HALTED with an unknown lock state: not finished" "$(term HALTED maybe)" 1

DOC="$W/doc.md"
printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n- 10:00 WRAPPED - done\n- 10:30 HALTED - fleet pause\n' > "$DOC"
tail_marker="$(bash -c '. "$1" && worker_tail_status "$2"' _ "$HELPER" "$DOC")"
check "WRAPPED then HALTED doc reads HALTED" "$tail_marker" HALTED
check "that doc's tail with the lock free is finished" "$(term "$tail_marker" free)" 0
check "that doc's tail with the lock held is not finished" "$(term "$tail_marker" held)" 1

LOW="$W/lower.md"
printf '# t\n\n- 09:00 live - go\n- 10:00 wrapped - done\n' > "$LOW"
check "nocasematch caller: lower-case markers are not markers" "$(bash -c 'shopt -s nocasematch; . "$1" && worker_tail_status "$2"' _ "$HELPER" "$LOW")" "" # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
check "nocasematch caller: the option is restored after a read" "$(bash -c 'shopt -s nocasematch; . "$1" && worker_tail_status "$2" >/dev/null; shopt -q nocasematch && echo on || echo off' _ "$HELPER" "$DOC")" on # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
check "nocasematch caller: the option is restored on a missing file" "$(bash -c 'shopt -s nocasematch; . "$1" && worker_tail_status "$2" >/dev/null; shopt -q nocasematch && echo on || echo off' _ "$HELPER" "$W/none.md")" on # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
check "a caller without nocasematch keeps it off" "$(bash -c '. "$1" && worker_tail_status "$2" >/dev/null; shopt -q nocasematch && echo on || echo off' _ "$HELPER" "$DOC")" off

check "a directory prints nothing, rc 0" "$(bash -c '. "$1" && worker_tail_status "$2"; echo "rc=$?"' _ "$HELPER" "$W")" "rc=0"
FIFO="$W/pipe.md"
if mkfifo "$FIFO" 2>/dev/null && [ -p "$FIFO" ]; then
    # shellcheck disable=SC2016
    check "a FIFO prints nothing, rc 0, and does not block" "$(timeout 5 bash -c '. "$1" && worker_tail_status "$2"; echo "rc=$?"' _ "$HELPER" "$FIFO")" "rc=0"
else echo "skip - no FIFO support on this filesystem"; fi
NOREAD="$W/noread.md"
printf -- '- 09:00 LIVE - go\n- 10:00 WRAPPED - x\n' > "$NOREAD"; chmod 000 "$NOREAD"
if [ -r "$NOREAD" ]; then echo "skip - unreadable file (this user reads mode 000)"
else check "an unreadable file prints nothing, rc 0" "$(bash -c '. "$1" && worker_tail_status "$2"; echo "rc=$?"' _ "$HELPER" "$NOREAD")" "rc=0"; fi

read_tail() { bash -c '. "$1" && worker_tail_status "$2"' _ "$HELPER" "$1"; }
RES="$W/resume.md"
printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n- 10:00 BLOCKED - need a ruling\n\n## Resume\n\n- wait for the WRAPPED bullet before closing\n' > "$RES"
check "a later section's bullet never masks the Results tail" "$(read_tail "$RES")" BLOCKED # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
RUL="$W/rulings.md"
printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n\n## Chief Rulings\n\n- 10:00 FINDING - ruled\n' > "$RUL"
check "a rulings section after Results is part of the tail" "$(read_tail "$RUL")" FINDING # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
FREE="$W/free.md"
printf '# t\n\n## Notes\n\n- 09:00 READY - no Results section\n' > "$FREE"
check "a doc with no Results section is read whole" "$(read_tail "$FREE")" READY # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
FENCE="$W/fence.md"
fence_row() { printf '%b' "$2" > "$FENCE"; check "$1" "$(read_tail "$FENCE")" "$3"; } # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
fence_row "an unclosed fence never hides a later BLOCKED" '## Results\n\n- 09:00 LIVE - go\n```\nout\n- 10:00 BLOCKED - x\n' BLOCKED
# shellcheck disable=SC2016  # literal code fences
fence_row "an unclosed fence before a closed one never hides a BLOCKED" '## Results\n\n- 09:00 LIVE - go\n```\n- 10:00 BLOCKED - x\n```\nout\n```\n' BLOCKED
# shellcheck disable=SC2016  # literal code fences
fence_row "a heading inside a closed fence does not end Results" '## Results\n\n- 09:00 LIVE - go\n```\n## Summary\n```\n- 10:00 BLOCKED - x\n' BLOCKED
fence_row "a heading after an unclosed fence still ends Results" '## Results\n\n- 10:00 BLOCKED - x\n```\n\n## Resume\n\n- wait for the WRAPPED bullet\n' BLOCKED
# shellcheck disable=SC2016  # literal code fences
fence_row "a Results heading only inside a closed fence: the doc is read whole" '# t\n\n```\n## Results\n```\n\n## Notes\n\n- 10:00 BLOCKED - x\n' BLOCKED
fence_row "a misspaced Results heading is no section: the doc is read whole" '# t\n\n##  Results\n\n- 10:00 BLOCKED - x\n' BLOCKED
ACT="$W/actionable.md"
printf '# t\n\n## Results\n\n- 10:00 BLOCKED - need a ruling\n\n## Resume\n\n- READY is what to write later\n' > "$ACT"
check "a later section's bullet is not counted as actionable" "$(bash -c '. "$1" && worker_actionable_status "$2"' _ "$HELPER" "$ACT")" "BLOCKED#1" # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test
check "a later section's bullet is not the actionable bullet" "$(bash -c '. "$1" && worker_actionable_bullet "$2"' _ "$HELPER" "$ACT")" "- 10:00 BLOCKED - need a ruling" # read-sink-ok: sources the repo's own worker-tail-status.sh helper under test

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all ok"
