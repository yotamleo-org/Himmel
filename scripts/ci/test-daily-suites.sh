#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# shellcheck source=../lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh" && git_env_scrub

tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT

fails=0
row() {
    local label="$1"
    shift
    if "$@"; then echo "PASS: $label"; else echo "FAIL: $label"; fails=$((fails + 1)); fi
}
has() { grep -Fq -- "$2" "$1"; }
lacks() { ! grep -Fq -- "$2" "$1"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
repo="$tmp/repo"
mkdir -p "$repo/scripts/ci" "$repo/scripts/luna" "$tmp/home" || exit 1
cp -R "$ROOT/scripts/lib" "$repo/scripts/lib" || exit 1
cp "$SCRIPT_DIR/daily-suites.sh" "$repo/scripts/ci/" || exit 1
cat >"$repo/scripts/luna/cadence-alert.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ALERTS"
EOF
printf 'scripts/a/test-one.sh\nscripts/a/test-two.sh\n' >"$repo/scripts/ci/full-run-leaves-out.txt"
git -c init.defaultBranch=main init -q "$repo" || exit 1
git -C "$repo" add -A || exit 1
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -qm fixture || exit 1
git clone -q --bare "$repo" "$tmp/origin.git" || exit 1
git -C "$repo" remote add origin "$tmp/origin.git" || exit 1
git -C "$repo" fetch -q origin || exit 1
sha="$(git -C "$repo" rev-parse HEAD)"

runner="$tmp/runner.sh"
cat >"$runner" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$RUNNER_ARGS"
cat "$RUNNER_OUT"
exit "$RUNNER_RC"
EOF
cat >"$tmp/crontab" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    -l) [ -f "$TABLE" ] || { echo "no crontab for t" >&2; exit 1; }; cat "$TABLE" ;;
    -) cat >"$TABLE" ;;
esac
EOF
chmod +x "$tmp/crontab"

export HOME="$tmp/home" ALERTS="$tmp/alerts" RUNNER_ARGS="$tmp/args" RUNNER_OUT="$tmp/out" RUNNER_RC=0
export DAILY_SUITES_CRONTAB="$tmp/crontab" TABLE="$tmp/table"
unset DAILY_SUITES_NOW
job="$repo/scripts/ci/daily-suites.sh"
state="$HOME/.himmel/state/daily-suites.tsv"
cad="$HOME/.claude/daily-suites-cadence"
later() { echo $(($(date +%s) + 2 * 86400)); }
run_job() {
    : >"$ALERTS"
    bash "$job" "$@" >"$tmp/said" 2>&1
    rc=$?
}
green_run() {
    printf '[PASS] scripts/a/test-one.sh (1s)\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
    run_job run --runner "$runner" --ticket TEST-1
}
rc_is() { [ "$rc" = "$1" ]; }
verdict_of() { awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$state"; }
verdict_is() { [ "$(verdict_of "$1")" = "$2" ]; }
no_green() { [ -z "$(awk -F'\t' '$2 == "pass"' "$state" 2>/dev/null)" ]; }

run_job check
row "no run ever: the check fails" rc_is 1
row "no run ever: every listed suite is reported" has "$ALERTS" "fail daily-suites-missed no result in a day for 2 suites: test-one.sh test-two.sh"

green_run
row "green run: exit 0" rc_is 0
row "green run: the alert is cleared" has "$ALERTS" "clear daily-suites"
row "green run: the runner got main and the listed suites" has "$RUNNER_ARGS" "--ticket TEST-1 --commit $sha scripts/a/test-one.sh scripts/a/test-two.sh"
row "green run: a result per suite is kept" verdict_is scripts/a/test-two.sh pass

run_job check
row "fresh results: the check is green" rc_is 0
DAILY_SUITES_NOW="$(later)" run_job check
row "a day without a run: the check fails" rc_is 1
row "a day without a run: it is reported" has "$ALERTS" "fail daily-suites-missed"

due=$((1728000000 + 9600))
seen_at() { printf 'scripts/a/test-one.sh\tpass\t%s\t%s\nscripts/a/test-two.sh\tpass\t%s\t%s\n' "$1" "$sha" "$1" "$sha" >"$state"; }
check_at() { TZ=UTC0 DAILY_SUITES_NOW="$1" run_job check; }
printf '40 2 * * * "x" run --runner "r" # HIMMEL-DailySuites\n40 8 * * * "x" check # HIMMEL-DailySuitesCheck\n' >"$TABLE"
seen_at $((due - 86400 + 15600))
check_at $((due + 21600))
row "a late result yesterday does not hide today's missed run" rc_is 1
seen_at $((due - 86400 + 26400))
check_at $((due + 21600))
row "a hand run yesterday does not hide today's missed run" rc_is 1
seen_at $((due + 1800))
check_at $((due + 21600))
row "a result of today's run: the check is green" rc_is 0
seen_at $((due - 86400 + 1800))
check_at $((due - 7800))
row "before today's run: yesterday's result counts" rc_is 0
seen_at $((due - 1500))
check_at $((due + 21600))
row "a hand run shortly before today's time does not hide a missed run" rc_is 1
seen_at $((due + 1800))
{ printf '# 55 4 * * * "x" run --runner "r" # HIMMEL-DailySuites\n'; cat "$TABLE"; } >"$tmp/commented" && cp "$tmp/commented" "$TABLE"
check_at $((due + 21600))
row "a commented line is no schedule" rc_is 0
printf '40 2 * * * "x" run --runner "r" # HIMMEL-DailySuites\n' >"$TABLE"
check_in() { TZ='CET-1CEST,M3.5.0,M10.5.0/3' DAILY_SUITES_NOW="$1" run_job check; }
seen_at 1711844700
check_in 1711867200
row "the day the clocks go forward: a hand run before the jump does not hide a missed run" rc_is 1
seen_at 1711847400
check_in 1711867200
row "the day the clocks go forward: today's run counts" rc_is 0
seen_at 1729989900
check_in 1730014800
row "the day the clocks go back: the hour is allowed" rc_is 0
rm "$TABLE"

printf '[PASS] scripts/a/test-one.sh (1s)\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
row "runner ends red with only green lines: exit 2" rc_is 2
row "runner ends red with only green lines: it is reported, not cleared" has "$ALERTS" "fail daily-suites the runner ended with 1 and named no red suite"

printf '[FAIL] scripts/a/test-one.sh (rc=1, 1s) log x\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
row "red suite: exit 1" rc_is 1
row "red suite: it is reported by name" has "$ALERTS" "fail daily-suites 1 red: test-one.sh"
row "red suite: it is kept as red" verdict_is scripts/a/test-one.sh red

printf '[FLAKE] scripts/a/test-one.sh (first run rc=1, passed on retry, 1s)\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
row "passed only on the second try: reported by name" has "$ALERTS" "fail daily-suites 1 red: test-one.sh"

printf 'no machine\n[PASS] scripts/a/test-one.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=125 run_job run --runner "$runner" --ticket TEST-1
row "broken runner: exit 2" rc_is 2
row "broken runner: it is reported" has "$ALERTS" "2 without a result (runner exit 125)"
row "broken runner: a red stays red" verdict_is scripts/a/test-one.sh red
row "broken runner: no old green is left" no_green

printf 'ALREADY GREEN at %s, not started again: scripts/a/test-one.sh, run 1, log x, sha256 y\nLEFT TO GITHUB, not run here: scripts/a/test-two.sh\n' "$sha" >"$RUNNER_OUT"
run_job run --runner "$runner" --ticket TEST-1
row "a suite the runner did not start is reported" has "$ALERTS" "1 without a result (runner exit 0): test-two.sh"
row "a suite proven green at this commit counts" verdict_is scripts/a/test-one.sh pass

printf 'ALREADY GREEN at %040d, not started again: scripts/a/test-one.sh, run 1, log x, sha256 y\n' 0 >"$RUNNER_OUT"
run_job run --runner "$runner" --ticket TEST-1
row "a suite proven green at another commit does not count" no_green

green_run
run_job run --runner "$tmp/gone.sh" --ticket TEST-1
row "the runner file is gone: exit 2" rc_is 2
row "the runner file is gone: it is reported" has "$ALERTS" "fail daily-suites no run: no runner at $tmp/gone.sh"
row "the runner file is gone: no old green is left" no_green

printf '[FAIL] scripts/a/test-one.sh (rc=1, 1s) log x\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
mkdir "$tmp/noawk" && printf '#!/bin/sh\nexit 2\n' >"$tmp/noawk/awk" && chmod +x "$tmp/noawk/awk" || exit 1
PATH="$tmp/noawk:$PATH" run_job run --runner "$runner" --ticket TEST-1
row "the old results cannot be read: exit 2" rc_is 2
row "the old results cannot be read: a saved red stays" verdict_is scripts/a/test-one.sh red

green_run
cp "$RUNNER_OUT" "$cad/daily-suites.log" && chmod 400 "$cad/daily-suites.log"
: >"$tmp/empty"
RUNNER_OUT="$tmp/empty" RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
row "an old green log: it is not read" has "$ALERTS" "2 without a result (runner exit 1)"
row "an old green log: no old green is left" no_green
rm -f "$cad/daily-suites.log"

green_run
git -C "$repo" remote set-url origin "$tmp/nothing.git"
run_job run --runner "$runner" --ticket TEST-1
row "a run that cannot start: exit 2" rc_is 2
row "a run that cannot start: no old green is left" no_green
run_job check
row "a run that cannot start: the check reports it" has "$ALERTS" "fail daily-suites-missed no result in a day for 2 suites"
git -C "$repo" remote set-url origin "$tmp/origin.git"

cat >"$tmp/slow.sh" <<'EOF'
#!/usr/bin/env bash
mkdir "$BUSY" 2>/dev/null || echo overlap >>"$BUSY.seen"
sleep 2
cat "$RUNNER_OUT"
rmdir "$BUSY" 2>/dev/null
EOF
export BUSY="$tmp/busy"
green_run
bash "$job" run --runner "$tmp/slow.sh" --ticket TEST-1 >"$tmp/first" 2>&1 &
bash "$job" run --runner "$tmp/slow.sh" --ticket TEST-1 >"$tmp/second" 2>&1
second=$?
wait "$!"
first=$?
row "two runs at once: one waits for the other" [ ! -e "$BUSY.seen" ]
row "two runs at once: both are green" [ "$first$second" = 00 ]
logs=("$cad"/run-log.*)
row "each run writes its own log" [ "${#logs[@]}" -gt 1 ]

git -C "$repo" config remote.origin.fetch '+refs/heads/other:refs/remotes/origin/other'
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m next || exit 1
git -C "$repo" push -q origin HEAD:main || exit 1
git -C "$repo" update-ref refs/remotes/origin/main "$sha"
next="$(git -C "$repo" rev-parse HEAD)"
green_run
row "the commit this run fetched is the one that runs" has "$RUNNER_ARGS" "--commit $next "

printf '0 1 * * * true # other\n' >"$TABLE"
run_job arm --runner "$runner" --ticket TEST-1
run_job arm --runner "$runner" --ticket TEST-1
row "arm: exit 0" rc_is 0
row "arm twice: one run line, one check line, the other line stays" [ "$(wc -l <"$TABLE" | tr -d ' ')" = 3 ]
row "arm: the run line is there" has "$TABLE" "40 2 * * *"
row "arm: the check line is there" has "$TABLE" "40 8 * * *"
rm -f "$state"
bash "$cad/daily-suites.sh" check
row "arm: the installed script runs the job" has "$cad/cron.log" "daily-suites: no result in a day for test-one.sh test-two.sh"
real="$(cd "$tmp" && pwd -P)"
(cd "$tmp" && bash "$job" arm --runner ./runner.sh --ticket TEST-1) >"$tmp/said" 2>&1
row "arm: a relative runner path is stored absolute" has "$TABLE" "run --runner \"$real/runner.sh\""
run_job disarm
row "disarm: our lines are gone" lacks "$TABLE" "HIMMEL-DailySuites"
row "disarm: the other line stays" has "$TABLE" "# other"

git -C "$repo" worktree add -q --detach "$tmp/linked" || exit 1
rm "$job"
bash "$tmp/linked/scripts/ci/daily-suites.sh" arm --runner "$runner" --ticket TEST-1 >"$tmp/said" 2>&1
rc=$?
row "arm: refused when the scheduled checkout has no job" rc_is 1
row "arm: nothing is scheduled then" lacks "$TABLE" "HIMMEL-DailySuites"

listed_one=scripts/lint/test-check-go-hygiene.sh
printf '%s\n' "$listed_one" >"$tmp/list"
planned() {
    env -u SUITE_TIER_MODE -u SUITE_CHANGED_SINCE SUITE_LEAVE_OUT_LIST="$1" bash "$ROOT/scripts/ci/run-shell-tests.sh" --list "$ROOT/scripts/lint" >"$tmp/said" 2>&1
    rc=$?
}
planned "$tmp/list"
row "full run: a listed suite is left out" has "$tmp/said" "test-check-go-hygiene.sh — full run: left to the daily job"
row "full run: an unlisted suite still runs" has "$tmp/said" "[RUN ] $ROOT/scripts/lint/test-shell-lint.sh"
planned ""
row "no list: the listed suite runs" has "$tmp/said" "[RUN ] $ROOT/$listed_one"
planned "$tmp/nothing"
row "an unreadable list stops the run" rc_is 2

wired="SUITE_LEAVE_OUT_LIST: \${{ github.event_name != 'pull_request' && 'scripts/ci/full-run-leaves-out.txt' || '' }}"
row "ci: the run step and its check both get the list outside pull requests" [ "$(grep -cF -- "$wired" "$ROOT/.github/workflows/ci.yml")" = 2 ]
listed_text="$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/scripts/ci/full-run-leaves-out.txt")" || listed_text=""
row "the list of suites is read" [ -n "$listed_text" ]
absent=""
while IFS= read -r suite; do
    [ -f "$ROOT/$suite" ] || absent="$absent $suite"
done <<<"$listed_text"
row "every listed suite exists" [ -z "$absent" ]

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
