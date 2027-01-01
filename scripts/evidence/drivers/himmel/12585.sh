#!/usr/bin/env bash
# evidence: a bad station pulse unit template leaves the installed units as they were, and doctor C129 does not run a heal script that is a symlink out of scripts/.
# not-shown: a real systemd user manager (a recording stand-in answers), the 24 h run on the station and the other findings of the ticket
# not-shown: macOS
set -u
unset DBUS_SESSION_BUS_ADDRESS PULSE_REPO

repo="$PWD"
# shellcheck source=../../../lib/portable-time.sh
. "$repo/scripts/lib/portable-time.sh" || exit 1
w="$(mktemp -d "${TMPDIR:?}/ev-pulse.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/home"
bad=""

shown() {
    local t
    t="$(cat "$1" 2>/dev/null)" # read-sink-ok: only called on the two unit files this driver wrote in its own scratch dir
    if [ -z "$t" ]; then echo "EMPTY"; else printf '%s' "${t%%$'\n'*}"; fi
}

ft="$w/ft"
units="$w/units"
mkdir -p "$ft/scripts/observability" "$ft/scripts/station-ops/units" "$units" "$w/bin"
cp scripts/observability/station-state-pulse.sh "$ft/scripts/observability/"
ln -s "$repo/scripts/cadence-cron.sh" "$ft/scripts/cadence-cron.sh"
ln -s "$repo/scripts/lib" "$ft/scripts/lib"
ln -s "$repo/scripts/luna" "$ft/scripts/luna"
cp scripts/station-ops/units/himmel-station-pulse.service "$ft/scripts/station-ops/units/"
ln -s "$repo/scripts/station-ops/units/himmel-station-pulse.timer" "$ft/scripts/station-ops/units/himmel-station-pulse.timer"
git -C "$ft" init -q . || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/systemctl"
printf '#!/usr/bin/env bash\necho "no crontab for evidence" >&2\nexit 1\n' > "$w/bin/crontab"
chmod +x "$w/bin/systemctl" "$w/bin/crontab"
echo OLD-SERVICE > "$units/himmel-station-pulse.service"
echo OLD-TIMER > "$units/himmel-station-pulse.timer"

echo "1. arm the station pulse with a timer template that is a symlink"
out="$(PATH="$w/bin:$PATH" PULSE_STATE_DIR="$w/state" PULSE_UNIT_DIR="$units" PULSE_SYSTEMCTL="$w/bin/systemctl" bash "$ft/scripts/observability/station-state-pulse.sh" arm 2>&1)"
rc=$?
printf '%s\n' "${out//"$w"/<scratch>}" | head -n 3
echo "   arm exit code: $rc"
echo "   installed service unit, first line: $(shown "$units/himmel-station-pulse.service")"
echo "   installed timer unit, first line:   $(shown "$units/himmel-station-pulse.timer")"
case "$out" in *"is a symlink"*) ;; *) bad="$bad template-not-judged" ;; esac
[ "$rc" -ne 0 ] || bad="$bad bad-template-accepted"
[ "$(cat "$units/himmel-station-pulse.service")" = OLD-SERVICE ] || bad="$bad service-unit-overwritten"
[ "$(cat "$units/himmel-station-pulse.timer")" = OLD-TIMER ] || bad="$bad timer-unit-emptied"

echo "2. doctor C129 --fix with a heal script that is a symlink out of scripts/"
mkdir -p "$w/healroot/scripts" "$w/health" "$HOME/st"
printf '#!/usr/bin/env bash\n: > "%s"\n' "$w/outside-ran" > "$w/outside.sh"
ln -s "$w/outside.sh" "$w/healroot/scripts/link-out.sh"
[ -L "$w/healroot/scripts/link-out.sh" ] && [ -s "$w/healroot/scripts/link-out.sh" ] || { echo "EVIDENCE-CLAIM fails: no out-of-tree heal script fixture"; exit 1; }
: > "$HOME/st/old.json"
portable_touch_ago 4320 "$HOME/st/old.json"
printf 'old\tactive\t600\t3600\t~/st/old.json\told\tw\tbash scripts/link-out.sh\to\n' > "$w/reg.tsv"
out="$(HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" HIMMEL_STATE_HEALTH_HEAL_ROOT="$w/healroot" HIMMEL_STATE_HEALTH_REGISTRY="$w/reg.tsv" HIMMEL_STATE_HEALTH_DIR="$w/health" bash scripts/himmel-doctor.sh --root "$repo" --only C129 --fix --no-color 2>&1)"
line="$(printf '%s\n' "$out" | grep -E 'C129 --fix' | head -n 1)"
echo "   ${line//"$w"/<scratch>}"
if [ -e "$w/outside-ran" ]; then ran=yes; else ran=no; fi
echo "   the script outside scripts/ ran: $ran"
[ -n "$line" ] || bad="$bad heal-not-reached"
[ "$ran" = no ] || bad="$bad outside-script-ran"
case "$line" in *"refusing the heal"*) ;; *) bad="$bad heal-not-refused" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
