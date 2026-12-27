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
later() { echo $(($(date +%s) + 2 * 86400)); }
run_job() {
    : >"$ALERTS"
    bash "$job" "$@" >"$tmp/said" 2>&1
    rc=$?
}
rc_is() { [ "$rc" = "$1" ]; }
verdict_of() { awk -F'\t' -v s="$1" '$1 == s { print $2 }' "$state"; }
verdict_is() { [ "$(verdict_of "$1")" = "$2" ]; }

run_job check
row "no run ever: the check fails" rc_is 1
row "no run ever: every listed suite is reported" has "$ALERTS" "fail daily-suites-missed no result in a day for 2 suites: test-one.sh test-two.sh"

printf '[PASS] scripts/a/test-one.sh (1s)\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
run_job run --runner "$runner" --ticket TEST-1
row "green run: exit 0" rc_is 0
row "green run: the alert is cleared" has "$ALERTS" "clear daily-suites"
row "green run: the runner got main and the listed suites" has "$RUNNER_ARGS" "--ticket TEST-1 --commit $sha scripts/a/test-one.sh scripts/a/test-two.sh"
row "green run: a result per suite is kept" verdict_is scripts/a/test-two.sh pass

run_job check
row "fresh results: the check is green" rc_is 0
DAILY_SUITES_NOW="$(later)" run_job check
row "a day without a run: the check fails" rc_is 1
row "a day without a run: it is reported" has "$ALERTS" "fail daily-suites-missed"

printf '[FAIL] scripts/a/test-one.sh (rc=1, 1s) log x\n[PASS] scripts/a/test-two.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=1 run_job run --runner "$runner" --ticket TEST-1
row "red suite: exit 1" rc_is 1
row "red suite: it is reported by name" has "$ALERTS" "fail daily-suites 1 red: test-one.sh"
row "red suite: it is kept as red" verdict_is scripts/a/test-one.sh red

cp "$state" "$tmp/before"
printf 'no machine\n[PASS] scripts/a/test-one.sh (1s)\n' >"$RUNNER_OUT"
RUNNER_RC=125 run_job run --runner "$runner" --ticket TEST-1
row "broken runner: exit 2" rc_is 2
row "broken runner: it is reported" has "$ALERTS" "2 without a result (runner exit 125)"
row "broken runner: the old results stay" cmp -s "$state" "$tmp/before"

printf 'ALREADY GREEN at %s, not started again: scripts/a/test-one.sh, run 1, log x, sha256 y\nLEFT TO GITHUB, not run here: scripts/a/test-two.sh\n' "$sha" >"$RUNNER_OUT"
run_job run --runner "$runner" --ticket TEST-1
row "a suite the runner did not start is reported" has "$ALERTS" "1 without a result (runner exit 0): test-two.sh"
row "a suite proven green at this commit counts" verdict_is scripts/a/test-one.sh pass

printf '0 1 * * * true # other\n' >"$TABLE"
run_job arm --runner "$runner" --ticket TEST-1
run_job arm --runner "$runner" --ticket TEST-1
row "arm: exit 0" rc_is 0
row "arm twice: one run line, one check line, the other line stays" [ "$(wc -l <"$TABLE" | tr -d ' ')" = 3 ]
row "arm: the run line is there" has "$TABLE" "40 2 * * *"
row "arm: the check line is there" has "$TABLE" "40 8 * * *"
rm -f "$state"
bash "$HOME/.claude/daily-suites-cadence/daily-suites.sh" check
row "arm: the installed script runs the job" has "$HOME/.claude/daily-suites-cadence/cron.log" "daily-suites: no result in a day for test-one.sh test-two.sh"
run_job disarm
row "disarm: our lines are gone" lacks "$TABLE" "HIMMEL-DailySuites"
row "disarm: the other line stays" has "$TABLE" "# other"

plan="$tmp/plan"
mkdir -p "$plan/scripts/a" || exit 1
printf '#!/usr/bin/env bash\n' >"$plan/scripts/a/test-one.sh"
printf '#!/usr/bin/env bash\n' >"$plan/scripts/a/test-two.sh"
printf 'scripts/a/test-one.sh\n' >"$plan/list"
planned() {
    (cd "$plan" && env -u SUITE_TIER_MODE SUITE_LEAVE_OUT_LIST="$1" bash "$ROOT/scripts/ci/run-shell-tests.sh" --list "$plan/scripts") >"$tmp/said" 2>&1
    rc=$?
}
planned "$plan/list"
row "full run: a listed suite is left out" has "$tmp/said" "a/test-one.sh — full run: left to the daily job"
row "full run: an unlisted suite still runs" has "$tmp/said" "[RUN ] $plan/scripts/a/test-two.sh"
planned ""
row "no list: the listed suite runs" has "$tmp/said" "[RUN ] $plan/scripts/a/test-one.sh"
planned "$plan/nothing"
row "an unreadable list stops the run" rc_is 2

wired="SUITE_LEAVE_OUT_LIST: \${{ github.event_name != 'pull_request' && 'scripts/ci/full-run-leaves-out.txt' || '' }}"
row "ci: the run step and its check both get the list outside pull requests" [ "$(grep -cF -- "$wired" "$ROOT/.github/workflows/ci.yml")" = 2 ]
absent=""
while IFS= read -r suite; do
    [ -f "$ROOT/$suite" ] || absent="$absent $suite"
done < <(grep -vE '^[[:space:]]*(#|$)' "$ROOT/scripts/ci/full-run-leaves-out.txt")
row "every listed suite exists" [ -z "$absent" ]

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
