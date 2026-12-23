#!/usr/bin/env bash
# Promise: red-signature.sh never says SAME for two failed CI jobs whose fail lines or canary lines differ, or for a case it did not read.
set -u

here="$(cd "$(dirname "$0")" && pwd)"
tool="$here/red-signature.sh"
fix="$here/fixtures/red-signature"
if [ -n "${TMPDIR:-}" ]; then
  T="$(mktemp -d "$TMPDIR/test-red-signature.XXXXXX")" || exit 1
else
  . "$here/../../lib/himmel-tmp.sh" && T="$(himmel_tmp_mkdir test-red-signature)" || exit 1
fi
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin" "$T/jobs"

cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url="$a"; done
id="${url%/logs}"
cat "$RS_JOBS/${id##*/}.log"
EOF
chmod +x "$T/bin/gh"

bait=158912563948 bait2=158919974804 lock=158797219951 written=1
for id in $bait $bait2 $lock; do cp "$fix/job-$id.log" "$T/jobs/$id.log"; done
cp "$fix/written-40a-lock.log" "$T/jobs/$written.log"
suite=scripts/ci/test-run-shell-tests.sh

fails=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; printf '%s\n' "$out" | cut -c1-240 | sed 's/^/        /'; fails=$((fails + 1)); }
run() { out="$(PATH="$T/bin:$PATH" RS_JOBS="$T/jobs" TMPDIR="$T" bash "$tool" "$@" 2>&1)"; rc=$?; }
is() {
  if [ "$rc" = "$2" ] && [ "$(printf '%s\n' "$out" | head -n 1)" = "$3" ]; then ok "$1"; else no "$1 (rc=$rc)"; fi
}
has() { if printf '%s\n' "$out" | grep -qF -- "$2"; then ok "$1"; else no "$1"; fi; }
exits() { if [ "$rc" = "$2" ]; then ok "$1"; else no "$1 (rc=$rc)"; fi; }
cut_line='unknown: case cut off, read the failed-logs artifact'

joblog() {
  local id=$1 body=$2 s
  shift 2
  {
    for s in "$@"; do
      printf '[FAIL] %s (rc=1, 9s)\n----- last 100 lines -----\n' "$s"
      sed 's/^/    /' "$body"
      printf '%s\n' '--------------------------'
    done
    printf '== Summary ==\nFailed suites:\n'
    for s in "$@"; do printf '  %s (rc=1)\n' "$s"; done
  } > "$T/jobs/$id.log"
}

run $bait
has "one job: suite, case and failing line" "$bait	$suite	40a(b)	40a(b): queued=1 rc=0/1	home-canary: FAIL honeytoken .env was read"

run $bait --against $bait2
is "the same fault in two pull requests is SAME" 0 SAME

run $bait --against $lock
is "the bait-file failure against the older lock failure is DIFFERENT" 1 DIFFERENT
has "the canary line is named" "home-canary: FAIL honeytoken .env was read (access time moved)"
has "the older failure's line is shown" "40: two lanes, W-first rc=0/0"
if printf '%s\n' "$out" | grep -q 'runner exited'; then no "another stream's line is not a reason"; else ok "another stream's line is not a reason"; fi

run $bait --against $written
is "the same case number with another failure is DIFFERENT" 1 DIFFERENT
if [ "$(printf '%s\n' "$out" | awk -F'\t' -v a="$bait" -v b="$written" '$1==a||$1==b {print $3}' | uniq)" = '40a(b)' ]; then
  ok "control: a comparison by case label alone says SAME"
else
  no "control: a comparison by case label alone says SAME"
fi
has "the first differing part is the line" "DIFFERENT	$suite	line:"

printf '%s\n' '  FAIL  9: gave up after 12.5s at 10:00:01, pid 4411, /ci-tmp/a/tmp.AbC123/f, head 1a2b3c4d9, run 51404871309' 'FAIL: 1 case(s) failed' > "$T/x"
printf '%s\n' '  FAIL  9: gave up after 31s at 11:22:59, pid 7, /other/z/tmp.Zz9yXw/f, head 99ff00ee1, run 51404999999' 'FAIL: 1 case(s) failed' > "$T/y"
printf '%s\n' '  FAIL  9: gave up after 12.5s at 10:00:01, pid 4411, /ci-tmp/a/tmp.AbC123/g, head 1a2b3c4d9, run 51404871309' 'FAIL: 1 case(s) failed' > "$T/z"
joblog 11 "$T/x" "$suite"
joblog 12 "$T/y" "$suite"
joblog 13 "$T/z" "$suite"
run 11 --against 12
is "only times, folder names and hashes differ: SAME" 0 SAME
run 11 --against 13
is "control: another file name is DIFFERENT" 1 DIFFERENT

printf '%s\n' '  PASS  50b' 'FAIL: 1 case(s) failed' > "$T/x"
joblog 21 "$T/x" "$suite"
run 21
is "a cut-off case is unknown" 2 "21	$suite	$cut_line"
run 21 --against 21
is "two cut-off cases are not SAME" 2 "$cut_line"

printf '%s\n' '  FAIL  1: a' 'FAIL: 2 case(s) failed' > "$T/x"
joblog 22 "$T/x" "$suite"
run 22
is "fewer case lines than the suite counted is unknown" 2 "22	$suite	$cut_line"

{ echo '  FAIL  1: a'; seq 1 99 | sed 's/^/  PASS  /'; } > "$T/x"
joblog 23 "$T/x" "$suite"
run 23
is "a full tail with no failure count is unknown" 2 "23	$suite	$cut_line"
sed -i.bak '$d' "$T/x"
joblog 24 "$T/x" "$suite"
run 24
is "control: a short dump with no count is read" 0 "24	$suite	1	1: a	-"

printf '%s\n' '  FAIL  1: a' 'FAIL: 1 case(s) failed' > "$T/x"
joblog 31 "$T/x" scripts/a/test-a.sh scripts/b/test-b.sh
joblog 32 "$T/x" scripts/a/test-a.sh scripts/c/test-c.sh
run 31 --against 32
is "one shared and one other failure is not SAME" 1 DIFFERENT
has "the shared suite is named as same" "SAME	scripts/a/test-a.sh"
has "the other suite is named" "DIFFERENT	scripts/b/test-b.sh	suite: failed in job 31, not in job 32"

sed '/^== Summary ==/,$d' "$T/jobs/31.log" > "$T/jobs/33.log"
run 33 --against 33
is "a log with no summary is not SAME" 2 "$cut_line"

printf '%s\n' '[CAP EXCEEDED] scripts/a/test-a.sh (ran 601s, cap 600s) — killed by the runner, no exit status observed, assertions passing' \
  '----- last 100 lines (output at termination) -----' '    ok 1' '--------------------------' 'Failed suites:' \
  '  scripts/a/test-a.sh (CAP EXCEEDED after 601s, cap 600s — no exit status observed, assertions passing)' > "$T/jobs/41.log"
run 41
is "a capped suite with passing assertions names the cap" 0 "41	scripts/a/test-a.sh	-	CAP EXCEEDED, assertions passing	-"

run 99 --against $bait
exits "an unreadable job is exit 2" 2
echo 'nothing failed here' > "$T/jobs/51.log"
run 51
exits "a log with no failed suite is exit 2" 2
run '1;id'
exits "a job id that is not a number is refused" 2

if [ "$fails" -eq 0 ]; then echo "OK: all red-signature cases passed"; else echo "FAIL: $fails case(s) failed"; fi
[ "$fails" -eq 0 ]
