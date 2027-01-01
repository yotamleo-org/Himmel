#!/usr/bin/env bash
# Promise: a CI red is recorded even outside the impacted set, and a short scan the final check left out is named for the list.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
work=$(mktemp -d "${TMPDIR:?}/cifail.XXXXXX") || exit 1
htmp_clean=""
trap 'rm -rf "$work" ${htmp_clean:+"$htmp_clean"}' EXIT
work=$(cd -P "$work" && pwd -P) || exit 1
bad=0
no() { echo "FAIL $*"; bad=1; }

mkdir -p "$work/tree/scripts/handover" "$work/tree/scripts/cr" "$work/tree/scripts/ci" "$work/tree/scripts/lib" "$work/bin" "$work/repo" || exit 1
cp "$root/scripts/handover/ci-fail-record.sh" "$work/tree/scripts/handover/" &&
    cp "$root/scripts/cr/ci-fail-record.sh" "$work/tree/scripts/cr/" &&
    cp "$root/scripts/lib/gh-read.sh" "$root/scripts/lib/timeout-bin.sh" "$root/scripts/lib/git-clean.sh" "$root/scripts/lib/himmel-tmp.sh" "$root/scripts/lib/own-tree.sh" "$work/tree/scripts/lib/" || exit 1
printf 'scripts/t/test-listed.sh\trun\t1\nscripts/t/test-slowlisted.sh\tlong\t8\tfixture\n' > "$work/tree/scripts/ci/final-check-scans.txt"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *log-failed*) for s in $RED; do printf 'job\tstep\t2026-01-01T00:00:00Z [FAIL] scripts/t/test-%s.sh (rc=1, %ss)\n' "${s%:*}" "${s#*:}"; done ;;
    *api*) echo "$HEAD_SHA" ;;
    *"run download"*shell-unit*)
        while [ "$1" != -D ]; do shift; done
        for s in $RED; do echo "ran 1 scripts/t/test-${s%:*}.sh"; done > "$2/manifest-shard1.txt" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$work/bin/gh"
git init -q "$work/repo" || exit 1
head=1111111111111111111111111111111111111111
printf '%s\n' scripts/t/test-impacted.sh > "$work/imp"

listed_sum=$(cksum < "$work/tree/scripts/ci/final-check-scans.txt")
record() {
    [ -n "${2:-}" ] || rm -f "$work/ledger"
    out=$(cd "$work/repo" && PATH="$work/bin:$PATH" HEAD_SHA=$head RED="$1" READY_CHECK_FAIL_LEDGER="$work/ledger" \
        CI_FAIL_RECORD_IMPACTED="${selection-$work/imp}" bash "$work/tree/scripts/handover/ci-fail-record.sh" o/r 7 "$head" 42 2>&1)
    rc=$?
    [ "$rc" = 0 ] || no "exit $rc: $out"
    [ "$(cksum < "$work/tree/scripts/ci/final-check-scans.txt")" = "$listed_sum" ] || no "the scan list was changed"
}
row() { jq -e --arg s "scripts/t/test-$1.sh" "select(.suite == \$s) | $2" "$work/ledger" > /dev/null 2>&1; }
says() { grep -qxF "ci-fail-record: add to the list: scripts/t/test-$1.sh" <<< "$out"; }

mkdir -p "$work/repo/.git/cr-prepublish/fix"
printf '%s scripts/t/test-ran.sh 0\n' "$head" > "$work/repo/.git/cr-prepublish/fix/topic.suites"
record "impacted:3 short:19 long:20 ran:3 listed:3 slowlisted:8"
row impacted '.kind == "fail" and .secs == 3' || no "no fail row with seconds: $out"
row short '.kind == "unselected" and .left_out == true and .secs == 19' || no "a red outside the impacted set was not recorded: $out"
row ran '.left_out == false' || no "a suite the final check ran counts as left out"
says short || no "a short left-out scan is not named: $out"
says impacted || no "a short impacted scan left to CI is not named"
if says long; then no "a 20 s suite is named"; fi
if says ran; then no "a suite the final check ran is named"; fi
if says listed; then no "a listed scan is named"; fi
says slowlisted || no "a long row under 20 s that was left out is not named: $out"

rm -r "$work/repo/.git/cr-prepublish"
record "short:3"
if says short; then no "named without any record of a final check at this head"; fi
row short '.left_out == null' || no "no receipt should leave the final check unknown"

mkdir -p "$work/repo/.git/fast-local" || exit 1
printf 'scripts/t/test-quick.sh\tpass\t0\t1\t2\t3\n' > "$work/repo/.git/fast-local/$head.tsv" || exit 1
record "short:3"
row short '.left_out == null' || no "a standalone quick run counted as a final check"
if says short; then no "named after only a quick run: $out"; fi
record "quick:3"
row quick '.left_out == false' || no "a suite the quick run ran is not known as run: $out"

printf 'exit 0\n' > "$work/tree/scripts/cr/impacted-suites.sh" || exit 1
selection="" record "short:3"
row short '.kind == "unselected"' || no "an empty automatic selection lost the red"
printf 'exit 1\n' > "$work/tree/scripts/cr/impacted-suites.sh" || exit 1
selection="" record "short:3"
[ ! -s "$work/ledger" ] || no "a failed automatic selection recorded a row"

: > "$work/imp"
record "short:3"
row short '.kind == "unselected"' || no "with an empty selection a red was not recorded: $out"
printf '%s\n' scripts/t/test-short.sh > "$work/imp"
record "short:3" keep
row short '.kind == "fail"' || no "a replay with a corrected selection lost the fail row: $(cat "$work/ledger")"
record "short:3" keep
count=$(jq -s 'map(select(.suite == "scripts/t/test-short.sh")) | length' "$work/ledger")
[ "$count" = 2 ] || no "expected 2 rows after replay, got $count: $(cat "$work/ledger")"
rm "$work/imp"
record "short:3"
if row short 'true'; then no "a red was recorded though the selection could not be read"; fi

printf '%s\n' scripts/t/test-impacted.sh > "$work/imp"
mkdir -p "$work/repo/.git/cr-prepublish-google/fix"
printf '%s scripts/t/test-away.sh 0 google\n' "$head" > "$work/repo/.git/cr-prepublish-google/fix/topic"
record "away:3 quick:3 short:3"
row away '.left_out == false' || no "a suite a test machine ran counts as left out: $out"
row quick '.left_out == false' || no "a quick suite counts as left out: $out"
says short || no "a remote final check did not name the missing scan: $out"
if says away; then no "a suite a test machine ran is named"; fi

rm -r "$work/repo/.git/cr-prepublish-google"
mkdir -p "$work/repo/scripts/ci"
printf 'scripts/t/test-athead.sh\trun\t1\n' > "$work/repo/scripts/ci/final-check-scans.txt"
git -C "$work/repo" add scripts/ci/final-check-scans.txt || no "the list was not added"
git -C "$work/repo" -c user.name=t -c user.email=t@localhost -c core.hooksPath=/dev/null commit -qm list || no "no commit for the list at the head"
head=$(git -C "$work/repo" rev-parse HEAD) || no "no head for the list"
mkdir -p "$work/repo/.git/cr-prepublish/fix"
printf '%s scripts/t/test-ran.sh 0\n' "$head" > "$work/repo/.git/cr-prepublish/fix/topic.suites"
record "athead:3 listed:3"
if says athead; then no "a scan listed at the head is named: $out"; fi
says listed || no "a scan the list at the head lacks is not named: $out"

rm -f "$work/ledger"
mkdir -p "$work/htmp" || exit 1
htmp="$work/htmp"
if ! HIMMEL_TMP_ROOT="$htmp" bash -c '. "$1" && himmel_tmp_root >/dev/null' _ "$root/scripts/lib/himmel-tmp.sh"; then
    htmp=$(bash -c '. "$1" && himmel_tmp_mkdir cifail-htmp' _ "$root/scripts/lib/himmel-tmp.sh") || exit 1
    htmp_clean="$htmp"
fi
rc=0
out=$(cd "$work/repo" && env -u TMPDIR PATH="$work/bin:$PATH" HIMMEL_TMP_ROOT="$htmp" HEAD_SHA="$head" RED="listed:3" READY_CHECK_FAIL_LEDGER="$work/ledger" \
    CI_FAIL_RECORD_IMPACTED="$work/imp" bash "$work/tree/scripts/handover/ci-fail-record.sh" o/r 7 "$head" 42 2>&1) || rc=$?
if [ "$rc" != 0 ] || ! row listed '.kind == "unselected"'; then no "unset TMPDIR fallback failed ($rc): $out"; fi

rm -f "$work/gh-called"
mkdir -p "$work/bin-probe" || exit 1
cat > "$work/bin-probe/gh" <<'PROBE'
#!/usr/bin/env bash
echo called > "$GH_PROBE_LOG"
exit 1
PROBE
chmod +x "$work/bin-probe/gh" || exit 1
rc=0
out=$(cd "$work/repo" && env -u READY_CHECK_FAIL_LEDGER -u HOME PATH="$work/bin-probe:$PATH" GH_PROBE_LOG="$work/gh-called" HEAD_SHA="$head" RED="listed:3" \
    CI_FAIL_RECORD_IMPACTED="$work/imp" bash "$work/tree/scripts/handover/ci-fail-record.sh" o/r 7 "$head" 42 2>&1) || rc=$?
if [ "$rc" != 0 ] || [ -n "$out" ] || [ -e "$work/gh-called" ]; then
    no "unset HOME and ledger should exit 0 silently before calling gh (rc=$rc): $out"
fi

rm -f "$work/ledger"
rc=0
out=$(cd "$work/repo" && PATH="$work/bin:$PATH" HEAD_SHA="$head" RED="listed:3" READY_CHECK_FAIL_LEDGER="$work/ledger" \
    CI_FAIL_RECORD_IMPACTED="$work/imp" bash "$work/tree/scripts/cr/ci-fail-record.sh" o/r 7 "$head" 42 2>&1) || rc=$?
if [ "$rc" != 0 ] || ! row listed '.kind == "unselected"'; then no "old scripts/cr/ci-fail-record.sh forwarder did not record row ($rc): $out"; fi

mkdir -p "$work/fwd/scripts/cr" "$work/fwd/scripts/handover" || exit 1
cp "$root/scripts/cr/ci-fail-record.sh" "$work/fwd/scripts/cr/ci-fail-record.sh" || exit 1
cat > "$work/fwd/scripts/handover/ci-fail-record.sh" <<'SENTINEL'
#!/usr/bin/env bash
IFS='|'; printf 'forwarded:%s\n' "$*"
exit 42
SENTINEL
chmod +x "$work/fwd/scripts/handover/ci-fail-record.sh" || exit 1
fwd_rc=0
fwd_out=$(bash "$work/fwd/scripts/cr/ci-fail-record.sh" "o/r" "7" "arg with space" 2>&1) || fwd_rc=$?
[ "$fwd_rc:$fwd_out" = "42:forwarded:o/r|7|arg with space" ] || no "old scripts/cr/ci-fail-record.sh did not delegate to ../handover/ci-fail-record.sh (got $fwd_rc:$fwd_out)"

[ "$bad" = 0 ] && echo "PASS ci-fail-record"
exit "$bad"
