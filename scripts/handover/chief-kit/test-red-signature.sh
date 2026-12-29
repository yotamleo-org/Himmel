#!/usr/bin/env bash
# Promise: red-signature.sh never says SAME for two failed CI jobs whose normalized failure blocks differ or that it could not read.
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
kind="${url##*/}"
id="${url%/*}"
[ "$kind" = logs ] && kind=log
cat "$RS_JOBS/${id##*/}.$kind"
EOF
chmod +x "$T/bin/gh" || exit 1

bait=158912563948 bait2=158919974804 lock=158797219951 written=1
for id in $bait $bait2 $lock; do cp "$fix/job-$id.log" "$T/jobs/$id.log"; done
cp "$fix/written-40a-lock.log" "$T/jobs/$written.log"
suite=scripts/ci/test-run-shell-tests.sh

fails=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; printf '%s\n' "$out" | cut -c1-240 | sed 's/^/        /'; fails=$((fails + 1)); }
run() { out="$(PATH="$T/bin:$PATH" RS_JOBS="$T/jobs" TMPDIR="$T" RED_PART_STATE="$T/told" bash "$tool" "$@" 2>&1)"; rc=$?; }
is() {
  if [ "$rc" = "$2" ] && [ "$(printf '%s\n' "$out" | head -n 1)" = "$3" ]; then ok "$1"; else no "$1 (rc=$rc)"; fi
}
has() { if printf '%s\n' "$out" | grep -qF -- "$2"; then ok "$1"; else no "$1"; fi; }
starts() {
  if [ "$rc" = "$2" ] && [ "${out#"$3"}" != "$out" ]; then ok "$1"; else no "$1 (rc=$rc)"; fi
}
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
starts "control: a short dump with no count is read" 0 "24	$suite	1	1: a	#"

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
pair "a six-letter word after run. is content" 1 '  FAIL  9: empty /ci/run.status' '  FAIL  9: empty /ci/run.output'
pair "random folders at line end are SAME" 0 '  FAIL  9: left /ci/run.Abdefg' '  FAIL  9: left /ci/run.aBdefg'
pair "quoted and colon-delimited folders are SAME" 0 \
  '  FAIL  9: "/ci/stmp.Abdefg" /ci/prim.Abdefg: /ci/tmp.Abdefg' \
  '  FAIL  9: "/ci/stmp.aBdefg" /ci/prim.aBdefg: /ci/tmp.aBdefg'
pair "longer names stay different" 1 '  FAIL  9: /ci/run.Abdefg.log' '  FAIL  9: /ci/run.aBdefg.log'
for prefix in PASS SKIP ok; do
  pair "a different $prefix line changes the comparison" 1 \
    "$(printf '%s one\n  FAIL  9: x' "$prefix")" "$(printf '%s two\n  FAIL  9: x' "$prefix")"
done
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
starts "a capped suite with passing assertions names the cap" 0 "41	scripts/a/test-a.sh	-	CAP EXCEEDED, cap 600s, last: ok 2	#"
run 41 --against 42
is "another run time under the same cap is SAME" 0 SAME
run 41 --against 43
is "another cap is DIFFERENT" 1 DIFFERENT
capped 44 601 600 '' '    FAIL  1: a'
capped 45 301 300 '' '    FAIL  1: a'
run 44 --against 45
is "another cap with a case line is DIFFERENT" 1 DIFFERENT

printf '  FAIL  1: \033]52;c;QUJD\007a\033[31mb\033Pzz\033\\c\007d\re\302\233\063\061mf\342\200\256g\177\302\255h\033(B\n' > "$T/x"
echo 'FAIL: 1 case(s) failed' >> "$T/x"
joblog 61 "$T/x" "$(printf 'scripts/a/\033]0;t\007test-a.sh')"
clean() {
  python3 -I -c 'import sys,unicodedata
bad = [c for c in sys.stdin.buffer.read().decode() if c not in "\t\n" and unicodedata.category(c) in ("Cc", "Cf")]
sys.exit(1 if bad else 0)' <<< "$out"
}
run 61
starts "control bytes and escape sequences are removed whole" 0 "61	scripts/a/test-a.sh	1	1: abcdefgh	#"
if clean; then ok "nothing printed holds a control character"; else no "nothing printed holds a control character"; fi
mkdir "$T/err" "$T/nopy" || exit 1
printf '#!/usr/bin/env bash\nprintf "gh: \\033]0;owned\\007 not found\\n" >&2\nexit 1\n' > "$T/err/gh"
chmod +x "$T/err/gh" || exit 1
out="$(PATH="$T/err:$PATH" TMPDIR="$T" bash "$tool" 7 2>&1)"; rc=$?
exits "a failed fetch is exit 2" 2
has "the error text is kept" "not found"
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

unk() { printf '%s\t%s\tunknown: case cut off, read the failed-logs artifact' "$1" "$suite"; }
block() {
  printf '[FAIL] %s (rc=%s, 9s)\n----- last 100 lines -----\n' "$suite" "$1"
  shift
  printf '    %s\n' "$@" 'FAIL: 1 case(s) failed'
  printf '%s\n' '--------------------------'
}
summary() { printf '== Summary ==\nFailed suites:\n  %s (rc=1)\n' "$suite"; }

{ block 1 '  FAIL  1: a'; printf '[FAIL] %s (rc=1, 9s)\n' "$suite"; summary; } > "$T/jobs/71.log"
run 71
is "a second header without its dump is unknown" 2 "$(unk 71)"
{ block 1 '  FAIL  1: a'; block 1 '  FAIL  2: b'; block 1 '  FAIL  1: a'; summary; } > "$T/jobs/72.log"
run 72
is "dumps A, B, A stay unknown" 2 "$(unk 72)"

retried() {
  printf '[RETRY] %s failed (rc=%s); re-running it once\n----- first attempt, last 40 lines -----\n' "$suite" "$2"
  printf '    %s\n' "$3" 'FAIL: 1 case(s) failed'
  { printf '%s\n' '--------------------------'; block 1 '  FAIL  1: a'; summary; }
}
retried 73 1 '  FAIL  1: a' > "$T/jobs/73.log"
run 73
starts "two attempts that agree are read" 0 "73	$suite	1	1: a	#"
retried 74 1 '  PASS  9' > "$T/jobs/74.log"
run 74
starts "a first attempt whose case was cut leaves the last one" 0 "74	$suite	1	1: a	#"
retried 75 1 '  FAIL  2: b' > "$T/jobs/75.log"
run 75
is "a first attempt that failed another case is unknown" 2 "$(unk 75)"
retried 76 124 '  PASS  9' > "$T/jobs/76.log"
run 76
is "a first attempt with another exit code is unknown" 2 "$(unk 76)"

retried 77 1 '  home-canary: FAIL first only' > "$T/jobs/77.log"
run 77
is "a canary line only the first attempt shows is unknown" 2 "$(unk 77)"
retried 78 124 '  PASS  9' | sed '/^----- first attempt/,/^-\{26\}$/d' > "$T/jobs/78.log"
run 78
is "a retry line without its tail still counts its exit code" 2 "$(unk 78)"

pair "random ten-character folders after tmp. are SAME" 0 '  FAIL  9: left /ci/tmp.Ab3dE12f45/f' '  FAIL  9: left /ci/tmp.qy9wv87u65/f'
pair "an ordinary word after tmp. stays" 1 '  FAIL  9: left /ci/tmp.background/f' '  FAIL  9: left /ci/tmp.foreground/f'
pair "a numbered name after tmp. is content" 1 '  FAIL  9: left /ci/tmp.workspace1/f' '  FAIL  9: left /ci/tmp.workspace2/f'
pair "a capitalised numbered name after tmp. is content" 1 '  FAIL  9: left /ci/tmp.Workspace1/f' '  FAIL  9: left /ci/tmp.Workspace2/f'

pair "a name outside a path is content" 1 '  FAIL  9: run-lane01 lost' '  FAIL  9: run-lane02 lost'
pair "an arrow inside a canary reason is content" 1 \
  '  FAIL  9: x ==> /ci/a.out <== home-canary: FAIL old==> one' \
  '  FAIL  9: x ==> /ci/a.out <== home-canary: FAIL old==> two'
pair "an unfinished escape sequence drops no text" 1 "$(printf '  FAIL  9: got \033]one')" "$(printf '  FAIL  9: got \033]two')"
pair "a canary line above the case is read" 1 \
  "$(printf '  home-canary: FAIL one\n  PASS 8\n  FAIL  9: x')" "$(printf '  home-canary: FAIL two\n  PASS 8\n  FAIL  9: x')"

two() {
  local name=$1 want=$2 first=$3
  run 81 --against 82
  is "$name" "$want" "$first"
}
{ block 1 '  FAIL  1: a'; summary; } > "$T/jobs/81.log"
{ block 139 '  FAIL  1: a'; summary; } > "$T/jobs/82.log"
two "another exit code of the suite is DIFFERENT" 1 DIFFERENT
{ block 1 '  FAIL  1: a'; printf '[LIVE-STATE] %s — wrote the live ledger\n' "$suite"; summary; } > "$T/jobs/82.log"
two "a live-state line of one job is DIFFERENT" 1 DIFFERENT
{ block 1 '  FAIL  1: a'; summary; echo 'home-canary: FAIL honeytoken .env was read'; } > "$T/jobs/82.log"
two "a canary line of the whole shard is DIFFERENT" 1 DIFFERENT
has "the shard line is named" "honeytoken .env was read"
{ block 1 '  FAIL  1: a'; summary; printf '##[error]Process completed with exit code 1.\n%.0s' 1 2; } > "$T/jobs/82.log"
two "a job with a second failed step is not SAME" 2 "$cut_line"
{ block 1 '  FAIL  1: a'; summary; printf '%s\n' '##[error]Suite failed' '##[error]Process completed with exit code 1.'; } > "$T/jobs/82.log"
two "an annotation and the exit of one step are compared" 0 SAME
for next in '##[group]Run next step' 'Post job cleanup.'; do
  { block 1 '  FAIL  1: a'; summary; printf '%s\n' '##[error]Suite failed' "$next" '##[error]Other failure'; } > "$T/jobs/82.log"
  two "an error after '$next' is a second failed step" 2 "$cut_line"
done
{ block 1 '  FAIL  1: a'; summary; echo '  scripts/z/test-z.sh (killed)'; } > "$T/jobs/82.log"
two "an unreadable summary entry is not SAME" 2 "$cut_line"

inside() {
  printf '[FAIL] %s (rc=1, 9s)\n----- last 100 lines -----\n    FAIL  1: a\n%s\n    FAIL: 1 case(s) failed\n' "$suite" "$1"
  printf '%s\n' '--------------------------'
  summary
}
{ block 1 '  FAIL  1: a'; summary; } > "$T/jobs/81.log"
inside 'home-canary: FAIL honeytoken .env was read' > "$T/jobs/82.log"
two "a shard canary line inside a dump is read" 1 DIFFERENT
inside "[LIVE-STATE] $suite — wrote the live ledger" > "$T/jobs/82.log"
two "a live-state line inside a dump is read" 1 DIFFERENT
{ block 1 '  FAIL  1: a'; summary; echo 'home-canary: FAIL honeytoken .env was read'; } > "$T/jobs/81.log"
block 1 '  FAIL  1: a' > "$T/jobs/82.log"
two "a shard line a cut log may have lost is unknown" 2 "$cut_line"

{
  printf '[FAIL] %s (rc=1, 9s)\n----- last 100 lines -----\n' "$suite"
  echo '    FAIL  1: a'
  seq 1 98 | sed 's/^/      PASS  /'
  echo 'another stream'
  printf '%s\n' '--------------------------'
  summary
} > "$T/jobs/83.log"
run 83 --against 83
is "99 dump lines plus a foreign line can be compared" 0 SAME
sed 's/^another stream$/##[error]x/' "$T/jobs/83.log" > "$T/jobs/88.log"
run 88 --against 88
is "a runner command counts toward the 100-line cutoff" 2 "$cut_line"
sed '/^another stream/i\
    PASS  99
' "$T/jobs/83.log" > "$T/jobs/80.log"
run 80
is "100 dump lines plus a foreign line still need a failure count" 2 "$(unk 80)"
{ printf '%s\n' '  FAIL  1: a' '    FAIL  nested'; seq 1 98 | sed 's/^/  PASS  /'; echo 'FAIL: 1 case(s) failed'; } > "$T/x"
joblog 84 "$T/x" "$suite"
run 84
is "a full tail with another number of case lines than counted is unknown" 2 "$(unk 84)"

pair "other hit lines above the same fail line are DIFFERENT" 1 \
  "$(printf '  docs/a.md:3: hit\n  FAIL: hits in docs/ (listed above)')" \
  "$(printf '  docs/b.md:9: hit\n  FAIL: hits in docs/ (listed above)')"
pair "another summary of an inner run is DIFFERENT" 1 \
  '  FAIL  9: rc=1 ==> /ci/a.out <== == Summary ==  PASS: 1  FAIL: 0' \
  '  FAIL  9: rc=1 ==> /ci/a.out <== == Summary ==  PASS: 0  FAIL: 1 lock dir left behind'
pair "another detail line under the fail line is DIFFERENT" 1 \
  "$(printf "  FAIL: 3 keeps the header\n    got: 'b'")" "$(printf "  FAIL: 3 keeps the header\n    got: 'TypeError'")"
pair "another detail line under a bare not ok is DIFFERENT" 1 \
  "$(printf '  not ok\n  # disk full')" "$(printf '  not ok\n  # permission denied')"
has "the first line that differs is shown" '# disk full'

capped 46 601 600 ', assertions passing' '    TEST: waits for the lock'
sed -i.bak 's/^    ok 2$/    PASS: one/;s/^    ok 1$/    TEST: waits for the lock/' "$T/jobs/46.log"
sed 's/waits for the lock/talks to the network/' "$T/jobs/46.log" > "$T/jobs/47.log"
run 46 --against 47
is "a capped suite that hung in another test is DIFFERENT" 1 DIFFERENT
capped 48 601 600 ', assertions passing' '    PASS: two'
capped 49 601 600 ', assertions passing' '    PASS: three'
run 48 --against 49
is "a capped suite whose last test line differs is DIFFERENT" 1 DIFFERENT
capped 50 601 600 ', assertions passing' '    noise'
sed -i.bak '/^    ok 1$/d' "$T/jobs/50.log"
run 50
starts "a capped suite that shows no test line is unknown" 2 "50	scripts/a/test-a.sh	$cut_line"

{ seq 1 98 | sed 's/^/  hit /'; printf '%s\n' '  FAIL: hits (listed above)' 'FAIL: 1 case(s) failed'; } > "$T/x"
joblog 85 "$T/x" "$suite"
run 85
is "a full tail that starts inside the failing case is unknown" 2 "$(unk 85)"

{ block 1 '  FAIL  1: a'; summary; } > "$T/jobs/81.log"
inside '  PASS  a line of another stream' > "$T/jobs/82.log"
two "a foreign line inside a block is never skipped" 1 DIFFERENT

printf '%s\n' '  FAIL  1: a' '  detail one' 'FAIL: 1 case(s) failed' > "$T/x"
printf '%s\n' '  FAIL  1: a' '  detail two' 'FAIL: 1 case(s) failed' > "$T/y"
joblog 86 "$T/x" "$suite"
joblog 87 "$T/y" "$suite"
run 86
one=$(printf '%s\n' "$out" | cut -f3-)
run 87
if [ "$one" != "$(printf '%s\n' "$out" | cut -f3-)" ]; then ok "two signature lines differ when a detail line does"; else no "two signature lines differ when a detail line does"; fi

run 99 --against $bait
exits "an unreadable job is exit 2" 2
echo 'nothing failed here' > "$T/jobs/51.log"
run 51
exits "a log with no failed suite is exit 2" 2
run '1;id'
exits "a job id that is not a number is refused" 2

link() { printf 'https://github.com/o/r/actions/runs/%s/job/%s' "$1" "$2"; }
lacks() { if grep -qF -- "$2" <<< "$out"; then no "$1"; else ok "$1"; fi; }
quiet() { if [ "$rc" = 3 ] && ! grep -qv -e '^gh: ' -e '^$' <<< "$out"; then ok "$1"; else no "$1 (rc=$rc)"; fi; }

run --tell 'shell-unit (3)' "$(link 7 $bait)"
is "the first red part of a run is told" 0 'RED on GitHub, run 7:'
has "the part and its link are named" "shell-unit (3)  $(link 7 $bait)"
has "the test and the line are named" "  $suite: 40a(b): queued=1"
run --tell 'shell-unit (5)' "$(link 7 $lock)"
quiet "a second red of the run is not told at once"
run --tell --end 'shell-unit (3)' "$(link 7 $bait)" 'shell-unit (5)' "$(link 7 $lock)"
is "the later reds come at the end" 0 'RED on GitHub, run 7, further parts:'
has "the later part is named" "shell-unit (5)  "
lacks "the part already told is left out" "shell-unit (3)  "
run --tell --end 'shell-unit (3)' "$(link 7 $bait)" 'shell-unit (5)' "$(link 7 $lock)"
quiet "the end of a run is told once"

run --tell capped "$(link 8 41)"
has "a suite at its cap is out of time" "  scripts/a/test-a.sh: out of time, "
{ block 124 '  PASS  9'; summary; } > "$T/jobs/91.log"
run --tell killed "$(link 9 91)"
has "a suite killed by the clock is out of time" "  $suite: out of time, line not read"

run --tell 'lint (cancelled)' "$(link 10 $bait)"
quiet "a cancelled part brings no message"
stopped='2026-01-01T00:00:00.0Z ##[error]The operation was canceled.'
echo "$stopped" > "$T/jobs/92.log"
printf '[{"message":"%s"},{"message":"The operation was canceled."}]' 'The job has exceeded the maximum execution time of 15m0s' > "$T/jobs/92.annotations"
run --tell 'lanes (cancelled)' "$(link 11 92)"
has "a part stopped at its own limit is out of time" "  out of time: the part reached its own limit"
echo "$stopped" > "$T/jobs/94.log"
echo '[{"message":"The operation was canceled."}]' > "$T/jobs/94.annotations"
run --tell 'lanes (cancelled)' "$(link 17 94)"
quiet "a cancelled part that reached no limit stays quiet"
cp "$T/jobs/92.annotations" "$T/jobs/996.annotations"
run --tell 'lanes (cancelled)' "$(link 18 996)"
has "a part at its limit with no log is still out of time" "  out of time: the part reached its own limit"
echo "##[error]The action 'Run tests' has timed out after 5 minutes." > "$T/jobs/95.log"
run --tell lanes "$(link 19 95)"
has "a step stopped at its own limit is out of time" "  out of time: the part reached its own limit"

printf '%s\n' 'ok 1 - reads' 'not ok 2 - writes the row' > "$T/jobs/93.log"
run --tell jira-node "$(link 12 93)"
has "a part that is no shell suite shows its failing line" "  not ok 2 - writes the row"
run --tell gone "$(link 13 999)"
has "a log that cannot be fetched is still told" "  test and line not read: the log could not be fetched"
cp "$T/jobs/93.log" "$T/jobs/999.log"
run --tell --end gone "$(link 13 999)"
has "a log that came later is told at the end" "  not ok 2 - writes the row"
run --tell --end lost "$(link 16 997)"
has "a log that never comes is named once at the end" "  test and line not read: the log could not be fetched"
run --tell --end lost "$(link 16 997)"
quiet "and not a second time"
run --tell 'gone (cancelled)' "$(link 14 998)"
quiet "a cancelled part with no log brings no message"
run --tell jira-node "$(link 15 93)#step:4:1"
has "a link with a step on it is read" "  not ok 2 - writes the row"
run --tell odd https://example.invalid/check/1
is "a check that is no part of a run is named as not read" 0 'not read, not a part of a run: https://example.invalid/check/1'
run --tell odd
exits "a part without its link is refused" 2

if [ "$fails" -eq 0 ]; then echo "OK: all red-signature cases passed"; else echo "FAIL: $fails case(s) failed"; fi
[ "$fails" -eq 0 ]
