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
chmod +x "$T/bin/gh" || exit 1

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
has "one job: suite, case and failing line" "$bait	$suite	40a(b)	40a(b): queued=1 rc=0/1 ev: alone marker=2:x:"
has "one job: the events keep their order" "alone start;alone end;normal marker="

run $bait --against $bait2
is "the same fault in two pull requests is SAME" 0 SAME

run $bait --against $lock
is "the bait-file failure against the older lock failure is DIFFERENT" 1 DIFFERENT
has "the canary line is named" "home-canary: FAIL honeytoken .env was read (access time moved)"
has "the older failure's line is shown" "40: two lanes, W-first rc=0/0"
grep -q 'runner exited' <<< "$out"
if [ "$?" -eq 1 ]; then ok "another stream's line is not a reason"; else no "another stream's line is not a reason"; fi

run $bait --against $written
is "the same case number with another failure is DIFFERENT" 1 DIFFERENT
if [ "$(printf '%s\n' "$out" | awk -F'\t' -v a="$bait" -v b="$written" '$1==a||$1==b {print $3}' | uniq)" = '40a(b)' ]; then
  ok "control: a comparison by case label alone says SAME"
else
  no "control: a comparison by case label alone says SAME"
fi
has "the first differing part is the line" "DIFFERENT	$suite	line:"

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

pair() {
  local name=$1 want=$2 verdict=DIFFERENT
  printf '%s\n' "$3" 'FAIL: 1 case(s) failed' > "$T/x"
  printf '%s\n' "$4" 'FAIL: 1 case(s) failed' > "$T/y"
  joblog 11 "$T/x" "$suite"
  joblog 12 "$T/y" "$suite"
  run 11 --against 12
  [ "$want" -ne 0 ] || verdict=SAME
  is "$name" "$want" "$verdict"
}

pair "only clock readings, random folders, pids and hashes differ: SAME" 0 \
  '  FAIL  9: at 1798047738.187157401 2026-12-23T10:00:01.5Z pid 4411 /ci/run.3Zf7z6/stmp.H0jqN4/f /ci/tmp.AbC123 head 1a2b3c4d9' \
  '  FAIL  9: at 1798057309.739127369 2026-12-24T11:22:59.25Z pid 9127 /ci/run.CwO42M/stmp.E0YrNz/f /ci/tmp.Zz9yXw head 99ff00ee1'
pair "another file name is DIFFERENT" 1 '  FAIL  9: left /ci/tmp.AbC123/f' '  FAIL  9: left /ci/tmp.AbC123/g'
pair "another fixed folder is DIFFERENT" 1 '  FAIL  9: read /home/runner/.env' '  FAIL  9: read /workspace/.env'
pair "a file that only looks random is DIFFERENT" 1 '  FAIL  9: empty /ci/run.stderr' '  FAIL  9: empty /ci/run.stdout'
pair "seconds in the failure text are content" 1 '  FAIL  9: waited 0s, want 5s' '  FAIL  9: waited 4s, want 5s'
pair "a long number is content" 1 '  FAIL  9: got 1000000000 bytes' '  FAIL  9: got 2000000000 bytes'
pair "a date is content" 1 '  FAIL  9: expiry 2026-01-01' '  FAIL  9: expiry 2027-01-01'
pair "a low pid is content" 1 '  FAIL  9: parent is pid 1' '  FAIL  9: parent is pid 2'
pair "two equal hashes are not two different ones" 1 '  FAIL  9: got 1a2b3c4d9 want 1a2b3c4d9' '  FAIL  9: got 1a2b3c4d9 want 99ff00ee1'
pair "spaces inside the text are content" 1 "  FAIL  9: got 'a  b'" "  FAIL  9: got 'a b'"
pair "an arrow inside the text is content" 1 '  FAIL  9: got ==> one' '  FAIL  9: got ==> two'
pair "another event order is DIFFERENT" 1 \
  '  FAIL  9: ev: 1798000000.1 a start;1798000001.1 b start; | ==> /ci/a.out <== x' \
  '  FAIL  9: ev: 1798000000.1 b start;1798000001.1 a start; | ==> /ci/a.out <== x'
pair "only the canary reason differs" 1 \
  '  FAIL  9: rc=1 ==> /ci/a.out <== home-canary: FAIL honeytoken .env was read  ==> /ci/b.out <==' \
  '  FAIL  9: rc=1 ==> /ci/a.out <== home-canary: FAIL the key file was written  ==> /ci/b.out <=='
pair "a reason that differs after a double space is DIFFERENT" 1 \
  '  FAIL  9: rc=1 ==> /ci/a.out <== home-canary: FAIL moved:  one' \
  '  FAIL  9: rc=1 ==> /ci/a.out <== home-canary: FAIL moved:  two'

printf '%s\n' '  FAIL  1: a' '  home-canary: FAIL x' '  FAIL  2: b' 'FAIL: 2 case(s) failed' > "$T/x"
printf '%s\n' '  FAIL  1: a' '  FAIL  2: b' '  home-canary: FAIL x' 'FAIL: 2 case(s) failed' > "$T/y"
joblog 11 "$T/x" "$suite"
joblog 12 "$T/y" "$suite"
run 11 --against 12
is "a reason under another case is DIFFERENT" 1 DIFFERENT

capped() {
  printf '%s\n' "[CAP EXCEEDED] scripts/a/test-a.sh (ran ${2}s, cap ${3}s) — killed by the runner, no exit status observed${4}" \
    '----- last 100 lines (output at termination) -----' '    ok 1' "${5:-    ok 2}" '--------------------------' 'Failed suites:' \
    "  scripts/a/test-a.sh (CAP EXCEEDED after ${2}s, cap ${3}s — no exit status observed${4})" > "$T/jobs/$1.log"
}
capped 41 601 600 ', assertions passing'
capped 42 605 600 ', assertions passing'
capped 43 301 300 ', assertions passing'
run 41
is "a capped suite with passing assertions names the cap" 0 "41	scripts/a/test-a.sh	-	CAP EXCEEDED, cap 600s, assertions passing	-"
run 41 --against 42
is "another run time under the same cap is SAME" 0 SAME
run 41 --against 43
is "another cap is DIFFERENT" 1 DIFFERENT
capped 44 601 600 '' '    FAIL  1: a'
capped 45 301 300 '' '    FAIL  1: a'
run 44 --against 45
is "another cap with a case line is DIFFERENT" 1 DIFFERENT

printf '  FAIL  1: \033]52;c;QUJD\007a\033[31mb\033Pzz\033\\c\007d\re\302\233\063\061mf\342\200\256g\177h\033(B\n' > "$T/x"
echo 'FAIL: 1 case(s) failed' >> "$T/x"
joblog 61 "$T/x" "$(printf 'scripts/a/\033]0;t\007test-a.sh')"
clean() {
  python3 -I -c 'import sys,unicodedata
bad = [c for c in sys.stdin.buffer.read().decode() if c not in "\t\n" and unicodedata.category(c) in ("Cc", "Cf")]
sys.exit(1 if bad else 0)' <<< "$out"
}
run 61
is "control bytes and escape sequences are removed whole" 0 "61	scripts/a/test-a.sh	1	1: abcdefgh	-"
if clean; then ok "nothing printed holds a control character"; else no "nothing printed holds a control character"; fi
mkdir "$T/err" "$T/nopy" || exit 1
printf '#!/usr/bin/env bash\nprintf "gh: \\033]0;owned\\007 not found\\n" >&2\nexit 1\n' > "$T/err/gh"
chmod +x "$T/err/gh" || exit 1
out="$(PATH="$T/err:$PATH" TMPDIR="$T" bash "$tool" 7 2>&1)"; rc=$?
exits "a failed fetch is exit 2" 2
if clean; then ok "the error text holds no control character"; else no "the error text holds no control character"; fi

cp "$T/bin/gh" "$T/nopy/gh" || exit 1
out="$(PATH="$T/nopy" RS_JOBS="$T/jobs" "$BASH" "$tool" "$bait" 2>&1)"; rc=$?
exits "no python3 is exit 2" 2

printf '%s\n' '  FAIL  1: a' 'FAIL: 1 case(s) failed' > "$T/x"
printf '%s\n' '  FAIL  2: b' 'FAIL: 1 case(s) failed' > "$T/y"
joblog 62 "$T/x" "$suite"
joblog 63 "$T/y" "$suite"
cat "$T/jobs/62.log" "$T/jobs/63.log" > "$T/jobs/64.log"
run 64
is "one suite with two different dumps is unknown" 2 "64	$suite	$cut_line"

run 99 --against $bait
exits "an unreadable job is exit 2" 2
echo 'nothing failed here' > "$T/jobs/51.log"
run 51
exits "a log with no failed suite is exit 2" 2
run '1;id'
exits "a job id that is not a number is refused" 2

if [ "$fails" -eq 0 ]; then echo "OK: all red-signature cases passed"; else echo "FAIL: $fails case(s) failed"; fi
[ "$fails" -eq 0 ]
