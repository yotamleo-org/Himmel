#!/usr/bin/env bash
# evidence: A full run leaves 18 slow suites to a daily job, a pull request that touches one still runs it, and the job reports a listed suite that turns red on main (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/ci/daily-suites.sh::named no red suite
# not-shown: scripts/ci/full-run-leaves-out.txt changes its header lines only
# not-shown: the missed-day check reading the run time, which rows of scripts/ci/test-daily-suites.sh cover
# not-shown: the rented machine, the crontab and the Telegram message, where stand-ins take their place
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/13437.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

# shellcheck source=/dev/null
. scripts/lib/git-clean.sh || fail "no git cleaner"
git_env_scrub || fail "the git environment cannot be cleared"

repo="$w/repo"
mkdir -p "$repo/scripts/ci" "$repo/scripts/luna" "$repo/scripts/a" "$w/home" || fail "no stand-in repository"
cp -R scripts/lib "$repo/scripts/lib" || fail "no shared code"
cp scripts/ci/daily-suites.sh "$repo/scripts/ci/" || fail "no daily job"
cat >"$repo/scripts/luna/cadence-alert.sh" <<'EOF'
printf 'alert %s %s: %s\n' "$1" "$2" "${3:-}" >>"$SEEN"
EOF
printf 'exit 1\n' >"$repo/scripts/a/test-red.sh"
printf 'exit 0\n' >"$repo/scripts/a/test-green.sh"
printf 'scripts/a/test-red.sh\nscripts/a/test-green.sh\n' >"$repo/scripts/ci/full-run-leaves-out.txt"
cat >"$w/runner.sh" <<'EOF'
while [ $# -gt 0 ]; do case "$1" in --for | --ticket) shift 2 ;; --commit) c=$2; shift 2 ;; *) break ;; esac; done
rc=0
for s in "$@"; do
    if git -C "$REPO" show "$c:$s" | bash; then echo "[PASS] $s"; else echo "[FAIL] $s"; rc=1; fi
done
exit "$rc"
EOF
cat >"$w/quiet.sh" <<'EOF'
while [ $# -gt 0 ]; do case "$1" in --for | --ticket | --commit) shift 2 ;; *) break ;; esac; done
for s in "$@"; do echo "[PASS] $s"; done
exit 1
EOF
(
    git -c init.defaultBranch=main init -q "$repo" && git -C "$repo" add -A &&
        git -C "$repo" -c user.name=d -c user.email=d commit -qm main &&
        git clone -q --bare "$repo" "$w/origin.git" && git -C "$repo" remote add origin "$w/origin.git"
) >/dev/null 2>&1 || fail "no stand-in repository"

daily() {
    : >"$2"
    HOME="$w/home" SEEN="$2" REPO="$repo" bash "$repo/scripts/ci/daily-suites.sh" run --runner "$1" --ticket TEST-1 >"$w/said" 2>&1
}
daily "$w/runner.sh" "$w/seen-red"
red_rc=$?
daily "$w/quiet.sh" "$w/seen-quiet"
quiet_rc=$?

slow="next-dispatchable chief chief-b chief-c tick-b tick-rmqueue tick-state-db chief-wait-stream chief-wait-r0 chief-wait-duty-b headed-arm adopt adopt-features adopt-sequences adopt-provenance adopt-adopted-cmds adopt-native-gates wizard-save-profile"
list="$(sed -n "s/^ *SUITE_LEAVE_OUT_LIST: .*!= 'pull_request' && '\([^']*\)'.*/\1/p" .github/workflows/ci.yml)"
[ "$(grep -c . <<<"$list")" -eq 2 ] || list=""
list="$(sort -u <<<"$list")"

plan() { HIMMEL_RUNTIME_PREFLIGHT=0 SUITE_TIER_MODE="$1" SUITE_LEAVE_OUT_LIST="$2" SUITE_CHANGED_SINCE="$3" bash scripts/ci/run-shell-tests.sh --list scripts 2>&1; }
starts() { grep -cE "^\[RUN \] (.*/)?test-$2\.sh$" <<<"$1"; }

full="$(plan all "$list" "")" || fail "the full run could not be planned"
started=0 left=0 total=0
for n in $slow; do
    total=$((total + 1))
    started=$((started + $(starts "$full" "$n")))
    left=$((left + $(grep -cE "/test-$n\.sh .*full run: left to the daily job" <<<"$full")))
done
echo "full run: of $total slow suites it starts $started and leaves $left to the daily job"
[ "$started" -eq 0 ] && [ "$left" -eq "$total" ] || fail "the full run still starts slow suites"

mkdir "$w/tree" || fail "no folder for the copy"
(set -o pipefail; tar -cf - --exclude=./.git . | tar -xf - -C "$w/tree") || fail "no copy of the tree"
(
    cd "$w/tree" || exit 1
    git -c init.defaultBranch=main init -q . && git add -A &&
        git -c user.name=d -c user.email=d commit -qm base &&
        echo true >>scripts/handover/chief/test-chief.sh &&
        git -c user.name=d -c user.email=d commit -qam change
) >/dev/null 2>&1 || fail "no stand-in pull request"
pull="$(cd "$w/tree" && plan impacted "" HEAD~1)" || fail "the pull request run could not be planned"
echo "pull request that touches the chief suite: it starts it $(starts "$pull" chief) time(s)"
[ "$(starts "$pull" chief)" -eq 1 ] || fail "a pull request that touches the suite does not run it"

cat "$w/seen-red"
echo "daily job ended with $red_rc"
if [ "$red_rc" -ne 1 ] || ! grep -qx "alert fail daily-suites: 1 red: test-red.sh" "$w/seen-red"; then
    fail "the red suite on main was not reported"
fi
cat "$w/seen-quiet"
echo "runner ends red with only green lines: daily job ended with $quiet_rc"
if [ "$quiet_rc" -ne 2 ] || ! grep -q "^alert fail daily-suites: the runner ended with 1" "$w/seen-quiet"; then
    fail "a runner that ended red left no alert"
fi

echo "EVIDENCE-CLAIM holds"
