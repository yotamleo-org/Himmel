#!/usr/bin/env bash
# PLATFORM GUARD: chief kit, Linux-only; Bash 3.2-compatible.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../../lib/flock.sh" || exit 1
REPO_ROOT="$(git rev-parse --show-toplevel)"
SUT="${SUT:-$HERE/red-main-postmortem.sh}"
IS="$REPO_ROOT/scripts/cr/impacted-suites.sh"
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
contains() {
    if grep -Fq -- "$3" <<< "$2"; then pass "$1"; else fail "$1 (wanted: $3; got: $2)"; fi
}
lacks() {
    if grep -Fq -- "$3" <<< "$2"; then fail "$1 (unwanted: $3; got: $2)"; else pass "$1"; fi
}

W="$(mktemp -d "${TMPDIR:-/tmp}/test-red-main-postmortem.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
FX="$W/repo"
mkdir -p "$FX/scripts/lib" "$W/bin"
git -C "$FX" init -q
git -C "$FX" config user.email t@e
git -C "$FX" config user.name t
for x in a b c; do
    printf '# lib %s\n' "$x" > "$FX/scripts/lib/$x.sh"
    # shellcheck disable=SC2016  # the fixture suite body keeps $d literal
    printf 'bash "$d/lib/%s.sh"\n' "$x" > "$FX/scripts/test-$x.sh"
done
git -C "$FX" add -A
git -C "$FX" commit -q -m "chore: base"
base="$(git -C "$FX" rev-parse HEAD)"
printf '# changed\n' >> "$FX/scripts/lib/a.sh"
git -C "$FX" add -A
git -C "$FX" commit -q -m "fix: touch a (#101)"
printf '# changed\n' >> "$FX/scripts/lib/b.sh"
git -C "$FX" add -A
git -C "$FX" commit -q -m "fix: touch b (#102)"
head="$(git -C "$FX" rev-parse HEAD)"

cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = run ] && [ "${2:-}" = list ]; then cat "$STUB_RUNS"; exit 0; fi
if [ "${1:-}" = run ] && [ "${2:-}" = download ]; then
    id="$3"; dir=""
    echo "$id" >> "$STUB_DIR/dl.log"
    case "${STUB_DL_FAIL:-}" in '') ;; 1 | "$id") echo 'connection reset by peer' >&2; exit 1 ;; esac
    case "${STUB_DL_ABSENT:-}" in
        '') ;;
        other) echo 'no artifact matches any of the names or patterns provided' >&2; exit 1 ;;
        *) echo 'no valid artifacts found to download' >&2; exit 1 ;;
    esac
    while [ "$#" -gt 0 ]; do [ "$1" = -D ] && dir="$2"; shift; done
    [ -f "$STUB_DIR/red-$id" ] && cp "$STUB_DIR/red-$id" "$dir/shard-red-suites.txt"
    [ -z "${STUB_DL_BLOCK:-}" ] || mkdir "$dir/lines"
    exit 0
fi
exit 1
STUB
chmod +x "$W/bin/gh"
unset STUB_DL_FAIL STUB_DL_ABSENT STUB_DL_BLOCK
export STUB_DIR="$W" STUB_RUNS="$W/runs"
export RED_MAIN_GH="$W/bin/gh" RED_MAIN_IMPACTED="$IS" RED_MAIN_REPO="$FX"
export RED_MAIN_MAX_RUNS=3 RED_MAIN_MAX_COMMITS=10
run_sut() { RED_MAIN_STATE="$W/seen" bash "$SUT" 2>/dev/null; echo "$?" > "$W/rc"; }
rc_zero() { [ "$(cat "$W/rc")" = 0 ]; }

printf '900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$base" > "$W/runs"

printf 'scripts/test-b.sh\n' > "$W/red-900"
out="$(run_sut)"
contains 'yes: the line names the run, the PR and the suite' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
lacks 'yes: a PR that did not select the suite gets no line' "$out" '#101'
lacks 'yes: no no-line for a suite some PR selected' "$out" 'impacted list: no'

out="$(run_sut)"
if [ -z "$out" ] && rc_zero; then pass 'a reported run prints nothing on the next call'; else fail "second call printed: $out (rc $(cat "$W/rc"))"; fi

rm -f "$W/seen"
printf 'scripts/test-b.sh' > "$W/red-900"
out="$(run_sut)"
contains 'a suite list without a final newline is still reported' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'

rm -f "$W/seen"
printf '\n' > "$W/red-900"
out="$(run_sut)"
contains 'a suite list of blank lines is reported as empty' "$out" 'red-main run 900 unknown: no failing-suite list'

rm -f "$W/seen"
printf 'scripts/test-c.sh\n' > "$W/red-900"
out="$(run_sut)"
contains 'no: the first PR of the range is named' "$out" 'red-main run 900 #101 scripts/test-c.sh suite in its impacted list: no'
contains 'no: the second PR of the range is named' "$out" 'red-main run 900 #102 scripts/test-c.sh suite in its impacted list: no'
lacks 'no: no yes line' "$out" 'impacted list: yes'

rm -f "$W/seen"
printf 'scripts/test-a.sh\nscripts/test-c.sh\n' > "$W/red-900"
out="$(run_sut)"
contains 'mixed: the selected suite reads yes with its PR' "$out" '#101 scripts/test-a.sh suite in its impacted list: yes'
contains 'mixed: the missed suite reads no' "$out" 'scripts/test-c.sh suite in its impacted list: no'

rm -f "$W/seen" "$W/red-900"
out="$(run_sut)"
contains 'unknown: a missing failing-suite list is said, not guessed' "$out" 'red-main run 900 unknown: no failing-suite list'
if grep -Fxq 900 "$W/seen"; then pass 'unknown: the run is marked seen'; else fail 'unknown: run 900 not in the seen file'; fi

rm -f "$W/seen"
printf '900\t%s\tsuccess\n' "$head" > "$W/runs"
out="$(run_sut)"
if [ -z "$out" ] && rc_zero; then pass 'a green main prints nothing'; else fail "green main printed: $out (rc $(cat "$W/rc"))"; fi
out="$(RED_MAIN_GH=false run_sut)"
if [ "$out" = 'red-main run unknown: the run list could not be read' ] && [ "$(cat "$W/rc")" = 2 ]; then pass 'an unreadable run list is not a green main'; else fail "unreadable run list printed: $out (rc $(cat "$W/rc"))"; fi
out="$(RED_MAIN_GH=false run_sut)"
if [ -z "$out" ] && [ "$(cat "$W/rc")" = 2 ]; then pass 'an unreadable run list is said once in a row'; else fail "second unreadable run list printed: $out (rc $(cat "$W/rc"))"; fi
run_sut >/dev/null; out="$(RED_MAIN_GH=false run_sut)"
if [ -n "$out" ]; then pass 'and again after a read that worked'; else fail 'a new unreadable run list after a good read printed nothing'; fi

printf '900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$base" > "$W/runs"
printf 'scripts/test-b.sh\n' > "$W/red-900"
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
if [ -n "$_TIMEOUT_BIN" ]; then
    "$_TIMEOUT_BIN" -k 1 5 bash "$SUT" --repo >/dev/null 2>&1; rc=$?
    if [ "$rc" -eq 2 ]; then pass 'a trailing --repo is a usage error, not a hang'; else fail "trailing --repo exited $rc (124 = hang)"; fi
else
    pass 'a trailing --repo row skipped: no timeout binary to bound it'
fi

rm -f "$W/seen"
out="$(RED_MAIN_MAX_COMMITS=1 run_sut)"
contains 'a range longer than the commit cap says so' "$out" 'red-main run 900 unknown: range holds more than 1 commit'
lacks 'a range longer than the commit cap prints no no-line' "$out" 'impacted list: no'

rm -f "$W/seen"
printf 'scripts/test-c.sh\n' > "$W/red-900"
cat > "$W/bin/is" <<STUB
#!/usr/bin/env bash
case "\$2" in "$head"*) exit 2 ;; esac
exec bash "$IS" "\$@"
STUB
out="$(RED_MAIN_IMPACTED="$W/bin/is" run_sut)"
contains 'a commit whose selection cannot be read leaves the suite unknown' "$out" 'red-main run 900 scripts/test-c.sh unknown'
lacks 'an unchecked PR never lets a no-line print' "$out" 'impacted list: no'

rm -f "$W/seen"
printf 'scripts/test-b.sh\n' > "$W/red-900"
out="$(STUB_DL_FAIL=1 run_sut)"
if [ -z "$out" ] && rc_zero && ! grep -Fxq 900 "$W/seen"; then pass 'a failed artifact download prints nothing and the run is retried'; else fail "transient download failure: out=$out rc=$(cat "$W/rc") seen=$(cat "$W/seen")"; fi
out="$(run_sut)"
contains 'the retry after a failed download reports the run' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'

rm -f "$W/seen" "$W/dl.log"
printf '901\t%s\tfailure\n900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$head" "$base" > "$W/runs"
printf 'scripts/test-b.sh\n' > "$W/red-901"
out="$(STUB_DL_FAIL=901 run_sut)"
contains 'a run whose download failed does not hold back the older run' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
if rc_zero && [ "$(head -n 1 "$W/dl.log")" = 901 ] && ! grep -Fxq 901 "$W/seen" && grep -Fxq 900 "$W/seen"; then pass 'the failed run is tried first, left unseen, and the older run is marked seen'; else fail "download order or seen file wrong: dl=$(cat "$W/dl.log") seen=$(cat "$W/seen")"; fi
rm -f "$W/seen" "$W/dl.log"
out="$(STUB_DL_FAIL=1 run_sut)"
if [ -z "$out" ] && rc_zero && [ "$(wc -l < "$W/dl.log")" -eq 2 ] && [ -f "$W/seen" ] && [ ! -s "$W/seen" ]; then pass 'when every download fails nothing is reported and nothing is marked seen'; else fail "all-failed downloads: out=$out downloads=$(cat "$W/dl.log") seen=$(cat "$W/seen")"; fi
rm -f "$W/seen" "$W/dl.log"
out="$(RED_MAIN_MAX_RUNS=1 STUB_DL_FAIL=1 run_sut)"
if [ -z "$out" ] && rc_zero && [ "$(cat "$W/dl.log")" = 901 ]; then pass 'a failed download spends the call budget, so only the newest run is tried at a budget of one'; else fail "budget of one: out=$out downloads=$(cat "$W/dl.log")"; fi
printf '900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$base" > "$W/runs"

rm -f "$W/seen"
out="$( ( exec 9>"$W/seen.lock"; himmel_flock -n 9 || { echo LOCKFAIL; exit 3; }; run_sut ) )"
if [ -z "$out" ] && rc_zero && ! grep -Fxq 900 "$W/seen"; then pass 'a second probe while one runs reports nothing and marks nothing'; else fail "probe ran under a held lock: out=$out"; fi
mkdir -p "$W/badlock"; printf '#!/bin/sh\nexit 65\n' > "$W/badlock/flock"; chmod +x "$W/badlock/flock"
out="$(PATH="$W/badlock:$PATH" run_sut)"
if [ "$out" = 'red-main run unknown: the probe lock could not be taken (lock call exit 65)' ] && [ "$(cat "$W/rc")" = 2 ] && ! grep -Fxq 900 "$W/seen"; then pass 'a lock call that fails is reported and exits 2'; else fail "failed lock call: out=$out rc=$(cat "$W/rc")"; fi

rm -f "$W/seen"
out="$(STUB_DL_ABSENT=1 run_sut)"
contains 'an artifact GitHub reports absent is unknown at once' "$out" 'red-main run 900 unknown: no failing-suite list'
if grep -Fxq 900 "$W/seen"; then pass 'an absent artifact marks the run seen'; else fail 'run 900 not marked seen for an absent artifact'; fi

rm -f "$W/seen"
out="$(STUB_DL_ABSENT=other run_sut)"
contains 'a run with other artifacts but not the ledger is unknown at once' "$out" 'red-main run 900 unknown: no failing-suite list'
if grep -Fxq 900 "$W/seen"; then pass 'a run with no ledger artifact is marked seen'; else fail 'run 900 not marked seen when gh finds no matching artifact'; fi

rm -f "$W/seen"
out="$(RED_MAIN_MAX_COMMITS=08 run_sut)"
contains 'a zero-padded commit cap is read as decimal' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'

rm -f "$W/seen"
out="$(RED_MAIN_MAX_COMMITS=18446744073709551615 run_sut)"
contains 'a commit cap past the integer range falls back to the default' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'

if [ -n "$_TIMEOUT_BIN" ]; then
    cat > "$W/bin/gh-slow" <<'STUB'
#!/usr/bin/env bash
[ "${2:-}" = list ] && { cat "$STUB_RUNS"; exit 0; }
exec sleep 5
STUB
    chmod +x "$W/bin/gh-slow"
    mkdir -p "$W/tmp" "$W/killed"
    rcs=""
    for _ in 1 2; do
        TMPDIR="$W/tmp" RED_MAIN_GH="$W/bin/gh-slow" RED_MAIN_STATE="$W/killed/seen" "$_TIMEOUT_BIN" --preserve-status -s KILL 2 bash "$SUT" >/dev/null 2>&1
        rcs="$rcs $?"
    done
    if [ "$rcs" = " 137 137" ]; then pass 'both probes were killed at their bound'; else fail "probe exits:$rcs"; fi
    left="$(ls -A "$W/tmp")"
    if [ -z "$left" ]; then pass 'a probe killed at its bound leaves nothing in the temp folder'; else fail "killed probes left in TMPDIR: $left"; fi
    TMPDIR="$W/tmp" RED_MAIN_STATE="$W/killed/seen" bash "$SUT" >/dev/null 2>&1; rc=$?
    left="$(find "$W/killed" -mindepth 1 ! -name seen ! -name seen.lock)"
    if [ "$rc" = 0 ] && [ -z "$left" ]; then pass 'the next full run removes what a killed probe left'; else fail "full run exit $rc, scratch beside the seen file: $left"; fi
    mkdir -p "$W/killed/seen.work" && : > "$W/killed/seen.work/keep"
    TMPDIR="$W/tmp" RED_MAIN_STATE="$W/killed/seen" bash "$SUT" >/dev/null 2>&1
    if [ -f "$W/killed/seen.work/keep" ]; then pass 'a file the probe did not write is left alone'; else fail 'the probe removed a file it did not write'; fi
    rm -rf "$W/killed/seen.work"
    mkdir -p "$W/other/dl-keep" && ln -s "$W/other" "$W/killed/seen.work"
    TMPDIR="$W/tmp" RED_MAIN_STATE="$W/killed/seen" bash "$SUT" >/dev/null 2>&1
    if [ -d "$W/other/dl-keep" ] && [ ! -L "$W/killed/seen.work" ]; then pass 'a linked work folder is unlinked, never followed'; else fail 'the probe followed a linked work folder'; fi
else
    pass 'the killed-probe row skipped: no timeout binary to bound it'
fi

rm -f "$W/seen"
RED_MAIN_STATE="$W/seen" bash "$SUT" 1</dev/null 2>/dev/null; rc=$?
if [ "$rc" -ne 0 ] && [ -f "$W/seen" ] && ! grep -Fxq 900 "$W/seen"; then pass 'an output that cannot be written exits non-zero and leaves the run unseen'; else fail "unwritable output: rc=$rc seen=$(cat "$W/seen")"; fi
out="$(run_sut)"
contains 'the call after a failed print reports the run again' "$out" 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
out="$(run_sut)"
if [ -z "$out" ] && rc_zero; then pass 'once printed the run is not reported again'; else fail "after the retry: out=$out rc=$(cat "$W/rc")"; fi

rm -f "$W/seen" "$W/dl.log"
printf '901\t%s\tfailure\n900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$head" "$base" > "$W/runs"
RED_MAIN_STATE="$W/seen" bash "$SUT" 1</dev/null 2>/dev/null; rc=$?
if [ "$rc" -ne 0 ] && [ -f "$W/seen" ] && [ ! -s "$W/seen" ] && [ "$(cat "$W/dl.log")" = 901 ]; then pass 'after a failed print no later run is tried or marked'; else fail "two runs, unwritable output: rc=$rc downloads=$(cat "$W/dl.log") seen=$(cat "$W/seen")"; fi
printf '900\t%s\tfailure\n899\t%s\tsuccess\n' "$head" "$base" > "$W/runs"

rm -f "$W/seen"
out="$(STUB_DL_BLOCK=1 run_sut)"
if [ -z "$out" ] && ! rc_zero && ! grep -Fxq 900 "$W/seen"; then pass 'lines that cannot be collected leave the run unseen'; else fail "uncollected lines: out=$out rc=$(cat "$W/rc") seen=$(cat "$W/seen")"; fi

mkdir "$W/seen-dir"
RED_MAIN_STATE="$W/seen-dir" bash "$SUT" >/dev/null 2>"$W/err"; rc=$?
if [ "$rc" -ne 0 ] && grep -Fq 'cannot write the seen file' "$W/err"; then pass 'a seen file that cannot be appended to is said on stderr and exits non-zero'; else fail "seen file is a folder: rc=$rc err=$(cat "$W/err")"; fi
: > "$W/plain"
RED_MAIN_STATE="$W/plain/seen" bash "$SUT" >/dev/null 2>"$W/err"; rc=$?
if [ "$rc" -ne 0 ] && grep -Fq 'cannot write the seen file' "$W/err"; then pass 'a seen file that cannot be created is said on stderr and exits non-zero'; else fail "seen file under a plain file: rc=$rc err=$(cat "$W/err")"; fi

if [ "$failures" -gt 0 ]; then printf 'FAIL: %s case(s) failed\n' "$failures"; exit 1; fi
printf 'OK: all red-main-postmortem cases passed\n'
