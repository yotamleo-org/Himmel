#!/usr/bin/env bash
# evidence: the real tick runs its resume scan and its pool scan one after the other, and with the station pulse's switch set it starts neither.
# verify: fix
# mutate: scripts/handover/chief-kit/tick.sh::flock -w 300 -E 75
set -u
export HIMMEL_SECRETS_KEYRING=off
# not-shown: a real next-dispatchable.sh (a stand-in that sleeps two seconds takes its place), the systemd unit that kills a detached scan (https://www.freedesktop.org/software/systemd/man/latest/systemd.kill.html), and a run on the station

body="$(cat <<'BODY'
if ! . "$(dirname "$0")/tick-test-fixture.sh" >/dev/null 2>&1; then
    echo "EVIDENCE-CLAIM fails: the tick fixture did not load"
    exit 1
fi
export HIMMEL_SUITE_SEMAPHORE_DIR="$W/suite-semaphore"
tq="$W/ev"; kit="$tq/scripts/handover/chief-kit"
mkdir -p "$kit" "$tq/mirror/HIMMEL" "$tq/state"
for f in "$HERE"/*; do ln -s "$f" "$kit/${f##*/}"; done
for f in "$HERE"/../*; do [ "${f##*/}" = chief-kit ] || ln -s "$f" "$tq/scripts/handover/${f##*/}"; done
for f in "$HERE"/../../*; do [ "${f##*/}" = handover ] || ln -s "$f" "$tq/scripts/${f##*/}"; done
rm -f "$kit/next-dispatchable.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nm=pool; case " $* " in *" --resume-only "*) m=resume ;; esac\necho "start $m" >> "$EV_ORDER"\nsleep 2\necho "end $m" >> "$EV_ORDER"\n' >"$kit/next-dispatchable.sh"
cp -r "$W/repo" "$tq/repo"
doc="$W/handover/ev-chief.md"
printf '# chief\n' >"$doc"
export EV_ORDER="$tq/order"

run_tick() {
    : >"$EV_ORDER"
    rm -f "$tq/state"/tick-pool-* "$tq/state"/tick-resume-*
    env -u WORKERS_FROM NEXT_DISPATCH_MIRROR="$tq/mirror/HIMMEL" TICK_STATE_DIR="$tq/state" REPO="$tq/repo" TICK_POOL_WAIT=60 TOKEN='' "$@" bash "$kit/tick.sh" --doc "$doc" >/dev/null 2>&1 || return 1
    sleep 1
    for l in "$tq/state"/tick-{pool,resume}-*.lock; do
        [ ! -e "$l" ] || flock -w 60 "$l" true || return 1 # prim-ok: Linux-only driver waits for the detached scan
    done
    tr '\n' ' ' <"$EV_ORDER" | sed 's/ $//'
}
plain="$(run_tick TICK_NO_SCAN=0 TICK_SECTION_WAIT=0)" || { echo "EVIDENCE-CLAIM fails: plain tick or scan wait failed"; exit 1; }
echo "plain tick: $plain"
pulse="$(run_tick TICK_NO_SCAN=1)" || { echo "EVIDENCE-CLAIM fails: pulse tick or scan wait failed"; exit 1; }
echo "tick with the pulse's switch: ${pulse:-no scan}"
bad=""
case "$plain" in
    'start resume end resume start pool end pool'|'start pool end pool start resume end resume') ;;
    *) bad="$bad scans-overlap-or-missing" ;;
esac
[ -z "$pulse" ] || bad="$bad switch-ignored"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
BODY
)"
exec bash -c "$body" "$PWD/scripts/handover/chief-kit/ev-13849"
