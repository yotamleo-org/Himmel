#!/usr/bin/env bash
# scripts/station-ops/retire-units.sh - disable and remove station user units whose source was deleted from the repo.
# standalone-cli: operator — run by periodic-state.sh each pass; safe to run by hand
# Usage: retire-units.sh [--dry-run]
set -uo pipefail

for ru_seam in PS_UNIT_DIR PS_SYSTEMCTL PS_OS; do
    if [ -n "${!ru_seam:-}" ] && [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ]; then
        echo "retire-units: $ru_seam is honoured only under HIMMEL_TEST_FIXTURE=1" >&2
        exit 2
    fi
done

dry=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) dry=1; shift ;;
        *) echo "retire-units: unknown arg: $1" >&2; exit 1 ;;
    esac
done

RETIRED_TIMERS=(himmel-pr-poll.timer himmel-pr-poll-watchdog.timer)
RETIRED_SERVICES=(himmel-pr-poll.service himmel-pr-poll-watchdog.service)

RETIRED_STATE_FILES=(enabled watchdog.P0.flag)
state_dir="${PR_POLL_STATE_DIR:-${HOME:?}/.himmel/state/pr-poll}"
stale=()
for f in "${RETIRED_STATE_FILES[@]}"; do
    if [ -e "$state_dir/$f" ] || [ -L "$state_dir/$f" ]; then stale+=("$f"); fi
done
if [ "${#stale[@]}" -gt 0 ]; then
    if [ "$dry" -eq 1 ]; then
        echo "DRY retire-units: would remove stale ${stale[*]} from the pr-poll state dir"
    else
        for f in "${stale[@]}"; do
            rm -f "$state_dir/$f" || { echo "retire-units: could not remove $f from $state_dir" >&2; exit 4; }
        done
        echo "retire-units: removed stale ${stale[*]} from the pr-poll state dir"
    fi
fi

os="${PS_OS:-$(uname -s 2>/dev/null)}"
case "$os" in
    Linux) ;;
    *) echo "retire-units: nothing to retire on $os"; exit 0 ;;
esac

dir="${PS_UNIT_DIR:-${HOME:?}/.config/systemd/user}"
sc="${PS_SYSTEMCTL:-systemctl}"

present=()
for u in "${RETIRED_TIMERS[@]}" "${RETIRED_SERVICES[@]}"; do
    if [ -e "$dir/$u" ] || [ -L "$dir/$u" ]; then present+=("$u"); continue; fi
    for w in "$dir"/*.wants/"$u"; do
        if [ -e "$w" ] || [ -L "$w" ]; then present+=("$u"); break; fi
    done
done

if [ "${#present[@]}" -eq 0 ]; then echo "retire-units: nothing to retire"; exit 0; fi
if [ "$dry" -eq 1 ]; then echo "DRY retire-units: would disable and remove ${present[*]} from $dir"; exit 0; fi

for t in "${RETIRED_TIMERS[@]}"; do
    "$sc" --user disable --now "$t" >/dev/null 2>&1 || true  # swallow-ok: an already-disabled timer, or no user manager, still gets its files removed
done
timeout -k 2 30 "$sc" --user stop "${RETIRED_SERVICES[@]}" >/dev/null 2>&1 || true  # swallow-ok: an inactive or unknown service, or no user manager, still gets its files removed
for u in "${RETIRED_TIMERS[@]}" "${RETIRED_SERVICES[@]}"; do
    rm -f "$dir/$u" "$dir"/*.wants/"$u" || { echo "retire-units: could not remove $u from $dir" >&2; exit 4; }
done
"$sc" --user daemon-reload >/dev/null 2>&1 || true  # t13b-ok: one-shot daemon-reload, no resident process # swallow-ok: no user manager means nothing is loaded
"$sc" --user reset-failed "${RETIRED_SERVICES[@]}" >/dev/null 2>&1 || true  # swallow-ok: a unit that never failed has no failed state to clear
echo "retire-units: retired ${present[*]}"
