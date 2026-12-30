#!/usr/bin/env bash
# evidence: a red night, an unreached machine and a night without a run are each reported, a repeat adds to the same report, and none reads as green.
# verify: feature
# mutate: scripts/vm/nightly-machine-tests.sh::| 3 | 255) ANY_MISSING=1
# not-shown: a real test machine, the two real tests, a real pool program, the real Telegram sender and a real cron firing (https://man7.org/linux/man-pages/man5/crontab.5.html)
set -u

tree=$PWD
w="${TMPDIR:?}/ev-14198.$$"
mkdir "$w" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; }
trap 'rm -rf "$w"' EXIT
script="$tree/scripts/vm/nightly-machine-tests.sh"
[ -f "$script" ] || { echo "EVIDENCE-CLAIM fails: there is no nightly run of the two real-machine tests"; exit 1; }

export HOME="$w/home"
mkdir -p "$HOME" "$w/src" || exit 1
git -C "$w/src" init -q -b main
echo seed >"$w/src/file" && git -C "$w/src" add file && git -C "$w/src" -c user.email=evidence-driver -c user.name=ev commit -qm seed
git clone -q "$w/src" "$w/repo"

cat >"$w/machine" <<'STUB'
#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
commit=$4
read -r first second <"$STUB_ANSWER"
[ "$first" != off ] || { echo "the machine does not answer"; exit 125; }
echo "NIGHTLY-TEST $commit test-install-symmetry-vm.sh $first"
echo "NIGHTLY-TEST $commit test-luna-upgrade-vm.sh $second"
STUB
cat >"$w/sender" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$STUB_SENT"
STUB
cat >"$w/crontab" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    -l) [ -s "$STUB_CRON" ] || { echo "no crontab for evidence" >&2; exit 1; }; cat "$STUB_CRON" ;;
    -) cat >"$STUB_CRON" ;;
esac
STUB
chmod +x "$w/machine" "$w/sender" "$w/crontab"
: >"$w/sent"

bad=""
run() {
    TZ=UTC0 STUB_ANSWER="$w/answer" STUB_SENT="$w/sent" STUB_CRON="$w/cron" NIGHTLY_CRONTAB="$w/crontab" NIGHTLY_PRIMARY="$tree" NIGHTLY_REPO="$w/repo" \
        NIGHTLY_MACHINE_ID="station" NIGHTLY_STATE_DIR="$w/state" NIGHTLY_NOW="$now" \
        CADENCE_ALERT_SEND_CMD="$w/sender" bash "$script" "$@" --pool "$w/machine" >"$w/out" 2>&1
    rc=$?
}
lines() { grep -c '^- ' "$w/state/report-$1.md" 2>/dev/null || true; }
step() {
    local name="$1" want_rc="$2" kind="$3" want_lines="$4" want_sent="$5" got_lines got_sent
    got_lines="$(lines "$kind")"
    got_sent="$(grep -c . "$w/sent" || true)"
    echo "$name: exit $rc, ${got_lines:-0} line(s) in the $kind report, $got_sent message(s) so far"
    { [ "$rc" = "$want_rc" ] && [ "${got_lines:-0}" = "$want_lines" ] && [ "$got_sent" = "$want_sent" ]; } || bad="$bad $name"
}

now=1000000
run arm
[ "$rc" = 0 ] || bad="$bad arm"
echo "0 0" >"$w/answer"
run run --night
step green 0 red 0 0
echo "0 1" >"$w/answer"
run run --night
step red 1 red 1 1
run run --night
step red-again 1 red 2 1
echo off >"$w/answer"
run run --night
step machine-off 3 missing 1 2
echo "3 0" >"$w/answer"
run run --night
step test-exit-3 3 missing 2 2
now=1100000
run check
step no-run 3 no-run 1 3
now=1190000
run check
step no-run-again 3 no-run 2 3

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
