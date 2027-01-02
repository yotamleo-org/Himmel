#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
# test-stability-scorecard.sh — stability-scorecard.sh row writer: one row per UTC day,
# metrics parsed from fixtures, unknown on a failed source, cron arm/status/disarm.
# Hermetic: every source is a seam command; the real ledgers, gh and Jira are never touched.
KP=HIMMEL
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tool="$here/stability-scorecard.sh"
td="$(mktemp -d "${TMPDIR:-/tmp}/stability-scorecard.XXXXXX")" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$td"' EXIT
fails=0
ok(){ echo "ok - $1"; }
bad(){ echo "FAIL - $1"; fails=$((fails+1)); }
check(){ [ "$2" = "$3" ] && ok "$1" || bad "$1: [$2]!=[$3]"; }

[ -f "$tool" ] || { bad "stability-scorecard.sh exists"; echo "1 failed"; exit 1; }

cat >"$td/ci.md" <<'E'
| job queue wait p50 / p90 / max (s) | 978 / 3240 / 9499 |
| cancelled share of runner-min | 10.5% |
| workflow | runs | jobs | ok | fail | cancelled |
| CI | 401 | 12000 | 9103 | 120 | 1799 |
| Pages | 53 | 53 | 53 | 0 | 0 |
E
printf '%s\n' '#!/usr/bin/env bash' 'cat "$SCORECARD_FIX/ci.md"' >"$td/ci.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo 2' >"$td/redmain.sh"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *deferred-escape*) echo "'"${KP}"'-1 x" ;; *"resolution = Done"*) printf "'"${KP}"'-2 a\n'"${KP}"'-3 b\n'"${KP}"'-9 z\n" ;; *"resolved >="*) printf "'"${KP}"'-2 a\n'"${KP}"'-3 b\n'"${KP}"'-9 z\n'"${KP}"'-10 e\n'"${KP}"'-11 f\n'"${KP}"'-12 g\n" ;; *) printf "'"${KP}"'-2 a\n'"${KP}"'-3 b\n'"${KP}"'-4 c\n" ;; esac' >"$td/jira.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "'"${KP}"'-2\n'"${KP}"'-3\n'"${KP}"'-77\n"' >"$td/mainkeys.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 3' >"$td/fail.sh"
now=$(date -u +%s)
iso_of() { date -u -d "@$1" +%FT%TZ 2>/dev/null || date -u -r "$1" +%FT%TZ; }
printf '{"ts":"%s"}\n{"ts":"%s"}\n{"ts":"2020-01-01T00:00:00Z"}\n' \
  "$(iso_of $((now-3600)))" "$(iso_of $((now-7200)))" >"$td/den.jsonl"

export SCORECARD_FIX="$td" SCORECARD_CI_METRICS_CMD="bash $td/ci.sh" SCORECARD_RED_MAIN_CMD="bash $td/redmain.sh" \
  SCORECARD_JIRA_CMD="bash $td/jira.sh" SCORECARD_MAIN_KEYS_CMD="bash $td/mainkeys.sh" SCORECARD_DENIALS_FILE="$td/den.jsonl" SCORECARD_TSV="$td/s.tsv" HOME="$td/home" T3CODE_HOME="$td/t3"

out="$(bash "$tool" run --date 2026-10-18)"; rc=$?
check "run exits 0" "$rc" 0
case "$out" in *"no T3 Code record"*) ok "run updates the record of review findings first" ;; *) bad "run updates the record of review findings first: $out" ;; esac
check "header + one row" "$(wc -l <"$td/s.tsv" | tr -d ' ')" 2
row="$(sed -n 2p "$td/s.tsv")"
check "row cells" "$(printf '%s' "$row" | cut -f1,3-11)" "$(printf '2026-10-18\t978\t3240\t1.00\t2\t2\tn/a\t3\t1\t10.5')"

check "shipped_strict counts Done keys with a main squash subject, not a Done key without one" "$(printf '%s' "$row" | cut -f12)" 2
check "admin_closes is resolved minus shipped" "$(printf '%s' "$row" | cut -f13)" 4

bash "$tool" run --date 2026-10-18 >/dev/null; check "same date again appends nothing" "$(wc -l <"$td/s.tsv" | tr -d ' ')" 2
bash "$tool" run --date 2026-10-19 >/dev/null; check "next date appends a row" "$(wc -l <"$td/s.tsv" | tr -d ' ')" 3

SCORECARD_RED_MAIN_CMD="bash $td/fail.sh" bash "$tool" run --date 2026-10-20 >/dev/null 2>&1; rc=$?
check "failed source exits 1" "$rc" 1
check "failed source reads unknown, never 0" "$(sed -n 4p "$td/s.tsv" | cut -f6)" unknown

printf 'not json\n' >"$td/bad.jsonl"
SCORECARD_DENIALS_FILE="$td/bad.jsonl" bash "$tool" run --date 2026-10-22 >/dev/null 2>&1; rc=$?
check "malformed denial ledger exits 1" "$rc" 1
check "malformed denial ledger reads unknown" "$(sed -n 5p "$td/s.tsv" | cut -f7)" unknown

printf '%s\n' '#!/usr/bin/env bash' 'echo 100' >"$td/sat.sh"
SCORECARD_RED_MAIN_CMD="bash $td/sat.sh" bash "$tool" run --date 2026-10-23 >/dev/null 2>&1; rc=$?
check "red main at the 100-run cap exits 1" "$rc" 1
check "red main at the cap reads unknown, never 100" "$(sed -n 6p "$td/s.tsv" | cut -f6)" unknown
printf '%s\n' '#!/usr/bin/env bash' 'seq 1 500' >"$td/jsat.sh"
SCORECARD_JIRA_CMD="bash $td/jsat.sh" bash "$tool" run --date 2026-10-24 >/dev/null 2>&1; rc=$?
check "jira list at the 500-row cap exits 1" "$rc" 1
check "jira list at the cap reads unknown" "$(sed -n 7p "$td/s.tsv" | cut -f9)" unknown
[ ! -d "$td/s.tsv.lock" ] && ok "no lock left behind" || bad "no lock left behind"

mkdir "$td/race.tsv.lock"
printf '%s\n' first > "$td/race.tsv.lock/owner"
export RACE_SCORE_LOCK="$td/race.tsv.lock"
(
    # shellcheck disable=SC2329
    mkdir() {
        if [ "$#" -eq 1 ] && [ "$1" = "$RACE_SCORE_LOCK" ]; then return 0; fi
        command mkdir "$@"
    }
    # shellcheck disable=SC2329
    sleep() { :; }
    export -f mkdir sleep
    SCORECARD_TSV="$td/race.tsv" bash "$tool" run --date 2026-10-25
) > "$td/race.log" 2>&1
check "race: a false mkdir success does not start the second writer" "$?" 1
[ ! -e "$td/race.tsv" ] && ok "race: no scorecard was written" || bad "race: no scorecard was written"
check "race: the second writer leaves the first claim" "$(cat "$td/race.tsv.lock/owner")" first

mkdir "$td/release.tsv.lock"
printf '%s\n' first > "$td/release.tsv.lock/owner"
RACE_SCORE_LOCK="$td/release.tsv.lock"
(
    # shellcheck disable=SC2329
    mkdir() {
        if [ "$#" -eq 1 ] && [ "$1" = "$RACE_SCORE_LOCK" ]; then echo try >> "$1.tries"; fi
        if [ "$#" -eq 1 ] && [ "$1" = "$RACE_SCORE_LOCK" ] && [ -f "$1/owner" ]; then
            rm "$1/owner" && rmdir "$1"
            return
        fi
        command mkdir "$@"
    }
    # shellcheck disable=SC2329
    sleep() { :; }
    export -f mkdir sleep
    SCORECARD_TSV="$td/release.tsv" bash "$tool" run --date 2026-10-25
) > "$td/race-release.log" 2>&1
check "race: the waiter succeeds if the holder releases after mkdir" "$?" 0
check "race: the waiter takes the lock on a second try" "$(grep -c try "$RACE_SCORE_LOCK.tries")" 2
[ -s "$td/release.tsv" ] && ok "race: the waiter writes its scorecard after release" || bad "race: the waiter writes its scorecard after release"

printf '%s\n' '#!/usr/bin/env bash' 'git rev-parse --git-common-dir >/dev/null 2>&1 || exit 7' 'echo "'"${KP}"'-9 z"' >"$td/jgit.sh"
mkdir "$td/nogit"
(cd "$td/nogit" && SCORECARD_JIRA_CMD="bash $td/jgit.sh" SCORECARD_TSV="$td/cwd.tsv" bash "$tool" run --date 2026-10-25 >/dev/null 2>&1); rc=$?
check "jira cells are numeric when run outside any repo" "$(sed -n 2p "$td/cwd.tsv" | cut -f9,10)" "$(printf '1\t1')"
check "run outside any repo exits 0" "$rc" 0

SCORECARD_MAIN_KEYS_CMD="bash $td/fail.sh" bash "$tool" run --date 2026-10-26 >/dev/null 2>&1; rc=$?
check "failed git source exits 1" "$rc" 1
check "failed git source reads unknown shipped, never 0" "$(sed -n 8p "$td/s.tsv" | cut -f12,13)" "$(printf 'unknown\tunknown')"

legacy="$(sed -n 1p "$td/s.tsv" | cut -f1-11,14)"
printf '%s\n%s\n' "$legacy" "$(printf '2026-10-01\tt\t1\t2\t3\t4\t5\tn/a\t6\t7\t8\told')" >"$td/legacy.tsv"
SCORECARD_TSV="$td/legacy.tsv" bash "$tool" run --date 2026-10-27 >/dev/null 2>&1; rc=$?
check "legacy header is migrated, run exits 0" "$rc" 0
check "migrated header carries the shipped columns" "$(sed -n 1p "$td/legacy.tsv" | cut -f12,13)" "$(printf 'shipped_strict\tadmin_closes')"
check "migrated old row is padded with n/a" "$(sed -n 2p "$td/legacy.tsv" | cut -f11-14)" "$(printf '8\tn/a\tn/a\told')"
check "migrated file gains the new row" "$(sed -n 3p "$td/legacy.tsv" | cut -f1,12)" "$(printf '2026-10-27\t2')"

cat >"$td/jesc.sh" <<'E'
#!/usr/bin/env bash
case "$*" in
  *"priority = Highest"*) : ;;
  *"priority = High"*) echo "@@KP@@-1 x" ;;
  *"priority = Medium"*) printf '@@KP@@-5 y\n@@KP@@-6 z\n' ;;
  *"priority ="*) : ;;
  *deferred-escape*--labels*) printf '@@KP@@-1\tBug\tDone\tx\tdeferred-escape,class-fail-open\n@@KP@@-5\tBug\tDone\ty\tclass-fail-open,deferred-escape\n@@KP@@-6\tBug\tDone\tz\tdeferred-escape\n@@KP@@-7\tBug\tDone\tw\tdeferred-escape\n' ;;
  *deferred-escape*) : ;;
  *) echo "@@KP@@-2 a" ;;
esac
E
SCORECARD_JIRA_CMD="bash $td/jesc.sh" SCORECARD_TSV="$td/esc.tsv" bash "$tool" run --date 2026-10-28 >/dev/null 2>&1; rc=$?
check "escape split run exits 0" "$rc" 0
check "deferred_escapes still counts every escape" "$(sed -n 2p "$td/esc.tsv" | cut -f10)" 4
sed -n 2p "$td/esc.tsv" | cut -f14 | grep -qF 'escapes by class: class-fail-open=2 unclassified=2; by priority: High=1 Medium=2 unprioritized=1' \
  && ok "note carries the per-class and per-priority split" || bad "note carries the per-class and per-priority split: $(sed -n 2p "$td/esc.tsv" | cut -f14)"
sed -n 2p "$td/s.tsv" | cut -f14 | grep -q 'unclassified=1' && ok "an escape row with no labels column reads unclassified" || bad "an escape row with no labels column reads unclassified"

printf 'wrong\theader\n' >"$td/bad.tsv"
SCORECARD_TSV="$td/bad.tsv" bash "$tool" run --date 2026-10-21 >/dev/null 2>&1; rc=$?
check "foreign header is refused" "$rc" 1

printf '#!/usr/bin/env bash\ncase "$1" in -l) [ -f "%s/tab" ] && cat "%s/tab" || { echo "no crontab for x" >&2; exit 1; };; -) cat >"%s/tab";; esac\n' "$td" "$td" "$td" >"$td/crontab"
chmod +x "$td/crontab"
export SCORECARD_CRONTAB="$td/crontab" SCORECARD_RUNNER_DIR="$td/runner" HIMMEL_CRONTAB_LOCK="$td/crontab.lock"
HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" arm --dry-run | grep -q "HIMMEL-StabilityScorecard" && ok "arm --dry-run names the task" || bad "arm --dry-run names the task"
[ ! -f "$td/tab" ] && ok "dry-run installs nothing" || bad "dry-run installs nothing"

printf 'MAILTO=x\n\n0 1 * * * other-job\n' >"$td/tab"
HANDOVER_DIR="" USER_SLUG=tester bash "$tool" arm >/dev/null 2>&1; rc=$?
check "arm refuses an empty HANDOVER_DIR" "$rc" 1
HANDOVER_DIR="$td/ho" USER_SLUG="" USER="" bash "$tool" arm >/dev/null 2>&1; rc=$?
check "arm refuses an empty USER_SLUG" "$rc" 1
env -u USER_SLUG HANDOVER_DIR="$td/ho" USER=someone bash "$tool" arm >/dev/null 2>&1; rc=$?
check "arm refuses an unset USER_SLUG even when USER is set" "$rc" 1
check "refused arm leaves the crontab alone" "$(wc -l <"$td/tab" | tr -d ' ')" 3
[ ! -f "$td/runner/stability-scorecard.sh" ] && ok "refused arm writes no runner" || bad "refused arm writes no runner"

HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" arm >/dev/null 2>&1; rc=$?
check "arm exits 0" "$rc" 0
grep -q '^USER_SLUG=tester$' "$td/runner/stability-scorecard.sh" && ok "runner freezes USER_SLUG" || bad "runner freezes USER_SLUG"
grep -q '^HANDOVER_DIR=' "$td/runner/stability-scorecard.sh" && ok "runner freezes HANDOVER_DIR" || bad "runner freezes HANDOVER_DIR"
check "arm installs one entry" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 1
check "arm keeps the other job and the blank line" "$(grep -c -e 'other-job' -e '^$' "$td/tab")" 2
bash "$tool" status | grep -q '^ARMED' && ok "status reads ARMED" || bad "status reads ARMED"
cp "$td/tab" "$td/tab.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-StabilityScorecard' "$td/tab.live" | head -1)" >"$td/tab"
bash "$tool" status | grep -q '^not armed' && ok "commented-out row reads not armed" || bad "commented-out row reads not armed"
cp "$td/tab.live" "$td/tab"
HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" arm >/dev/null 2>&1; rc=$?
check "arm twice refuses" "$rc" 3
HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" arm --force --hour 7 >/dev/null 2>&1; rc=$?
check "arm --force exits 0" "$rc" 0
check "arm --force replaces, never duplicates" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 1
grep -q '^20 7 ' "$td/tab" && ok "arm --force takes the new hour" || bad "arm --force takes the new hour"
check "arm --force keeps the blank line" "$(grep -c '^$' "$td/tab")" 1
bash "$tool" disarm >/dev/null 2>&1; rc=$?
check "disarm exits 0" "$rc" 0
check "disarm removes the entry" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 0
check "disarm keeps the other job" "$(grep -c 'other-job' "$td/tab")" 1
[ ! -f "$td/runner/stability-scorecard.sh" ] && ok "disarm removes the runner" || bad "disarm removes the runner"
bash "$tool" status | grep -q '^not armed' && ok "status reads not armed" || bad "status reads not armed"

two_words() { SCORECARD_CRONTAB="env $td/crontab" HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" "$@" 2>&1; }
two_words arm >/dev/null; check "two-word crontab command: arm exits 0" "$?" 0
check "two-word crontab command: the entry is installed once" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 1
two_words status | grep -q '^ARMED' && ok "two-word crontab command: status reads ARMED" || bad "two-word crontab command: status reads ARMED"
two_words disarm >/dev/null; check "two-word crontab command: disarm exits 0" "$?" 0
check "two-word crontab command: the entry is removed" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 0
check "two-word crontab command: the other job is kept" "$(grep -c 'other-job' "$td/tab")" 1

cp "$td/tab" "$td/tab.before"
SCORECARD_CRONTAB=" " bash "$tool" status 2>&1 | grep -q "names no command" && ok "a blank crontab setting is named" || bad "a blank crontab setting is named"
SCORECARD_CRONTAB="$td/cront*" HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" arm >/dev/null 2>&1
cmp -s "$td/tab" "$td/tab.before" && ok "a crontab name with a wildcard is taken literally and writes nothing" || bad "a crontab name with a wildcard is taken literally and writes nothing"

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$here/../lib/crontab-locked-rmw.sh"
printf '#!/usr/bin/env bash\n[ "$1" != - ] || { : >"%s/writing"; sleep 3; }\nexec "%s/crontab" "$@"\n' "$td" "$td" >"$td/slow"
chmod +x "$td/slow"
# shellcheck disable=SC2329  # called by name from crontab_locked_rmw
late_writer() { printf '%s\n' "$CRON_TAB"; echo '0 5 * * * late-writer'; }
two_writers() {
  local p n=0
  rm -f "$td/writing"
  SCORECARD_CRONTAB="$td/slow" HANDOVER_DIR="$td/ho" USER_SLUG=tester bash "$tool" "$1" >/dev/null 2>&1 & p=$!
  while [ ! -e "$td/writing" ] && [ "$n" -lt 300 ] && kill -0 "$p" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
  crontab_locked_rmw "$td/crontab" late_writer; check "$1 two writers: the other writer succeeds" "$?" 0
  wait "$p"; check "$1 two writers: $1 succeeds" "$?" 0
  check "$1 two writers: the other writer's line is kept" "$(grep -c 'late-writer' "$td/tab")" 1
  check "$1 two writers: the unrelated job is kept" "$(grep -c 'other-job' "$td/tab")" 1
}
printf '0 1 * * * other-job\n' >"$td/tab"
two_writers arm
check "arm two writers: the entry is installed once" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 1
printf '0 1 * * * other-job\n20 6 * * * x # HIMMEL-StabilityScorecard\n' >"$td/tab"
two_writers disarm
check "disarm two writers: the entry is removed" "$(grep -c 'HIMMEL-StabilityScorecard' "$td/tab")" 0

FX="$td/fx"; mkdir -p "$FX/scripts/eval" "$FX/scripts/lib" "$td/pbin" "$td/noenv" "$td/quota"
git -C "$FX" init -q
cp "$tool" "$FX/scripts/eval/stability-scorecard.sh"
ln -s "$here/../cadence-cron.sh" "$FX/scripts/cadence-cron.sh"
for lib in "$here"/../lib/*.sh; do
  [ "${lib##*/}" != gh-read.sh ] || continue
  ln -s "$lib" "$FX/scripts/lib/${lib##*/}"
done
printf '. %q\n_ghr_fetch() { printf "fixture_read\\nfixture_read2\\nend"; }\n' "$here/../lib/gh-read.sh" > "$FX/scripts/lib/gh-read.sh"
cat >"$td/pbin/gh" <<'GH'
#!/usr/bin/env bash
if [ "${GH_TOKEN:-}" = fixture_main ] || [ -f "$HIMMEL_QUOTA_DIR/quota.tsv" ]; then echo "gh: API rate limit exceeded for user ID 1." >&2; exit 1; fi
echo 4
GH
chmod +x "$td/pbin/gh"
printf '#!/bin/sh\necho "$1" >> "%s/slept"\nrm -f "%s/quota/quota.tsv"\n' "$td" "$td" >"$td/qsleep.sh"; chmod +x "$td/qsleep.sh"
pool_run() {
  env -u SCORECARD_RED_MAIN_CMD PATH="$td/pbin:$PATH" GH_TOKEN=fixture_main GH_READ_ENV_ROOT="$td/noenv" GH_READ_QUIET=1 HIMMEL_QUOTA_DIR="$td/quota" \
    SCORECARD_TSV="$td/pool.tsv" SCORECARD_SLEEP="$td/qsleep.sh" bash "$FX/scripts/eval/stability-scorecard.sh" run --date "$1" >/dev/null 2>&1
}
pool_run 2026-11-01; rc=$?
check "pool: a refused main token still completes the row" "$rc" 0
check "pool: red main is read through the pool" "$(sed -n 2p "$td/pool.tsv" | cut -f6)" 4
now=$(date +%s)
printf 'main\tcore\t0\t5000\t%s\t%s\tok\nread\tcore\t0\t5000\t%s\t%s\tok\nread2\tcore\t0\t5000\t%s\t%s\tok\n' \
  "$((now + 600))" "$now" "$((now + 700))" "$now" "$((now + 800))" "$now" >"$td/quota/quota.tsv"
pool_run 2026-11-02; rc=$?
check "quota low: the run waits and completes, not dying" "$rc" 0
check "quota low: red main is read after the wait" "$(sed -n 3p "$td/pool.tsv" | cut -f6)" 4
check "quota low: the wait is the earliest reset (about 600 s)" "$(awk 'NR == 1 && $1 >= 590 && $1 <= 610 { print "ok" }' "$td/slept")" ok

now=$(date +%s)
printf 'main\tcore\t300\t5000\t%s\t%s\tok\nread\tcore\t300\t5000\t%s\t%s\tok\nread2\tcore\t300\t5000\t%s\t%s\tok\n' \
  "$((now + 600))" "$now" "$((now + 700))" "$now" "$((now + 800))" "$now" >"$td/quota/quota.tsv"
rm -f "$td/slept"
GHQ_SCAN_FLOOR=abc pool_run 2026-11-03; rc=$?
check "a non-numeric GHQ_SCAN_FLOOR: the row completes" "$rc" 0
check "a non-numeric GHQ_SCAN_FLOOR reads as 500: 300 waits for the reset (about 600 s)" "$(awk 'NR == 1 && $1 >= 590 && $1 <= 610 { print "ok" }' "$td/slept")" ok

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed"; exit 1
