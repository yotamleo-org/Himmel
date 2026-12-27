#!/usr/bin/env bash
# Promise: the keep-floor tag mechanism reports XFAIL, OVERDUE, XPASS, a malformed line and a duplicate line exactly as the 12734 spec defines, so a flipped slice cannot hide behind a tag.
# Layer: table test on kf_judge, kf_load_slices and kf_tagged, plus runs of test-keep-floor.sh on a temporary slice file | Nearest test: test-keep-floor.sh reads only the real keep-floor-slice | Seen failing: swap OVERDUE and XFAIL in kf_judge and the S3 and S5 rows go red | Deterministic: a scratch dir, fake case functions, no network, no fixed wait
# selector: names keep-floor-slice test-keep-floor.sh
# shellcheck disable=SC2034,SC2153
set -uo pipefail

XF_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SUITE="$XF_HERE/test-keep-floor.sh"
# shellcheck source=scripts/lanes/test-keep-floor.sh
. "$SUITE"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$KF_REPO/scripts/lib/himmel-tmp.sh"

XF_PASS=0
XF_FAIL=0
t_ok() { XF_PASS=$((XF_PASS + 1)); printf 'ok   %s\n' "$1"; }
t_bad() { XF_FAIL=$((XF_FAIL + 1)); printf 'FAIL %s\n' "$1"; }
t_eq() {
  if [ "$2" = "$3" ]; then t_ok "$1"; else t_bad "$1: want [$2] got [$3]"; fi
}

T="$(himmel_tmp_mkdir keep-floor-xfail)" || { echo "keep-floor-xfail: no scratch dir" >&2; exit 1; }
T="$(cd "$T" && pwd -P)" && [ -n "$T" ] || { echo "keep-floor-xfail: cannot resolve the scratch dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

slice_file() {
  printf '%b' "$2" > "$T/$1"
  echo "$T/$1"
}

load_rc() {
  kf_load_slices "$1" > "$T/load.out"
  echo $?
}

t_eq "a single S0 line loads" 0 "$(load_rc "$(slice_file ok1 'S0\n')")"
t_eq "several lines load in any order" 0 "$(load_rc "$(slice_file ok2 'S5\nS0\nS12\nS3\n')")"
t_eq "a last line with no newline loads" 0 "$(load_rc "$(slice_file ok3 'S0\nS3')")"
t_eq "a lowercase line is malformed" 1 "$(load_rc "$(slice_file bad1 'S0\ns3\n')")"
t_eq "a line with no digits is malformed" 1 "$(load_rc "$(slice_file bad2 'S0\nS\n')")"
t_eq "a line with a trailing word is malformed" 1 "$(load_rc "$(slice_file bad3 'S0\nS3 done\n')")"
t_eq "a line with only digits is malformed" 1 "$(load_rc "$(slice_file bad4 'S0\n3\n')")"
t_eq "a blank line is malformed" 1 "$(load_rc "$(slice_file bad5 'S0\n\nS3\n')")"
t_eq "a trailing space is malformed" 1 "$(load_rc "$(slice_file bad6 'S0 \n')")"
t_eq "a duplicate line fails" 1 "$(load_rc "$(slice_file dup1 'S0\nS3\nS0\n')")"
t_eq "an empty file fails" 1 "$(load_rc "$(slice_file empty '')")"
t_eq "a missing file fails" 1 "$(load_rc "$T/absent")"
kf_load_slices "$(slice_file bad7 'S0\nbogus\n')" > "$T/load.out"
if grep -q 'line 2 is not S<digits>' "$T/load.out"; then t_ok "a malformed line is named with its number"; else t_bad "a malformed line is named with its number: $(cat "$T/load.out")"; fi
kf_load_slices "$(slice_file dup2 'S0\nS0\n')" > "$T/load.out"
if grep -q 'line 2 duplicates S0' "$T/load.out"; then t_ok "a duplicate line is named with its number"; else t_bad "a duplicate line is named with its number: $(cat "$T/load.out")"; fi

t_eq "a path outside the allowed roots fails" 1 "$(load_rc /etc/hosts)"
if grep -q 'outside the allowed roots' "$T/load.out"; then t_ok "the refusal names the allowed roots"; else t_bad "the refusal names the allowed roots: $(cat "$T/load.out")"; fi
ln -s "$KF_HERE/keep-floor-slice" "$T/link-to-a-valid-slice-file"
t_eq "a leaf symlink pointing outside the tmp root fails" 1 "$(load_rc "$T/link-to-a-valid-slice-file")"

kf_load_slices "$(slice_file set1 'S0\nS3\n')" > /dev/null
t_eq "XFAIL: the case shows today's outcome and its slice is not landed" XFAIL "$(kf_judge S5 10)"
t_eq "OVERDUE: the case shows today's outcome and its slice has landed" OVERDUE "$(kf_judge S3 10)"
t_eq "XPASS: the case passes and its slice is not landed" XPASS "$(kf_judge S5 0)"
t_eq "PASS: the case passes and its slice has landed" PASS "$(kf_judge S3 0)"
t_eq "FAIL: any other result of an unlanded tagged case is a real failure" FAIL "$(kf_judge S5 1)"
t_eq "FAIL: any other result of a landed tagged case is a real failure" FAIL "$(kf_judge S3 3)"
t_eq "FAIL: a missing command (127) is a real failure, never an XFAIL" FAIL "$(kf_judge S5 127)"

fake_pass() { return 0; }
fake_today() { KF_TODAY='fixture outcome'; return 10; }
fake_broken() { KF_DETAIL='harness crash'; return 3; }

drive() {
  KF_PASSED=0
  KF_FAILED=0
  KF_XFAILED=0
  kf_tagged X1 "$1" "fixture case" "$2" > "$T/drive.out"
}
kf_load_slices "$(slice_file set2 'S0\n')" > /dev/null
KF_SLICES_VALID=1
drive S3 fake_today
if [ "$KF_XFAILED" -eq 1 ] && [ "$KF_FAILED" -eq 0 ] && grep -q '^XFAIL X1 ' "$T/drive.out"; then t_ok "kf_tagged reports an XFAIL and does not fail"; else t_bad "kf_tagged reports an XFAIL and does not fail: $(cat "$T/drive.out")"; fi
drive S3 fake_pass
if [ "$KF_XFAILED" -eq 0 ] && [ "$KF_FAILED" -eq 1 ] && grep -q 'XPASS X1' "$T/drive.out"; then t_ok "kf_tagged fails an XPASS"; else t_bad "kf_tagged fails an XPASS: $(cat "$T/drive.out")"; fi
drive S3 fake_broken
if [ "$KF_XFAILED" -eq 0 ] && [ "$KF_FAILED" -eq 1 ] && grep -q 'harness crash' "$T/drive.out"; then t_ok "kf_tagged fails a harness error instead of hiding it as XFAIL"; else t_bad "kf_tagged fails a harness error instead of hiding it as XFAIL: $(cat "$T/drive.out")"; fi
drive S0 fake_today
if [ "$KF_XFAILED" -eq 0 ] && [ "$KF_FAILED" -eq 1 ] && grep -q 'OVERDUE X1' "$T/drive.out"; then t_ok "kf_tagged fails an OVERDUE"; else t_bad "kf_tagged fails an OVERDUE: $(cat "$T/drive.out")"; fi
drive S0 fake_pass
if [ "$KF_XFAILED" -eq 0 ] && [ "$KF_FAILED" -eq 0 ] && [ "$KF_PASSED" -eq 1 ]; then t_ok "kf_tagged passes a flipped case whose slice has landed"; else t_bad "kf_tagged passes a flipped case whose slice has landed: $(cat "$T/drive.out")"; fi
KF_SLICES_VALID=0
drive S3 fake_today
if [ "$KF_XFAILED" -eq 0 ] && [ "$KF_FAILED" -eq 1 ]; then t_ok "kf_tagged judges nothing while the slice file is invalid"; else t_bad "kf_tagged judges nothing while the slice file is invalid: $(cat "$T/drive.out")"; fi

suite_run() {
  KEEP_FLOOR_GROUPS=tagged KEEP_FLOOR_SLICE_FILE="$1" bash "$SUITE" > "$T/run.out" 2>&1
  echo $?
}
count_in_run() { grep -c "$1" "$T/run.out"; }

rc="$(suite_run "$(slice_file e2e-s0 'S0\n')")"
t_eq "the suite passes with S0 landed" 0 "$rc"
t_eq "S0 landed: no case is tagged, so no XFAIL" 0 "$(count_in_run '^XFAIL ')"
rc="$(suite_run "$(slice_file e2e-s3 'S0\nS3\n')")"
t_eq "the S3 controls pass after landing" 0 "$rc"
t_eq "S3 landed: no OVERDUE and no XFAIL" "0 0" "$(count_in_run 'OVERDUE ') $(count_in_run '^XFAIL ')"
rc="$(suite_run "$(slice_file e2e-s5 'S0\nS5\n')")"
t_eq "the suite passes once S5 is landed and K6 is a plain control" 0 "$rc"
t_eq "S5 landed: no OVERDUE and no XFAIL" "0 0" "$(count_in_run 'OVERDUE ') $(count_in_run '^XFAIL ')"
rc="$(suite_run "$(slice_file e2e-both 'S5\nS0\nS3\n')")"
t_eq "the suite passes with S3 and S5 landed, in any line order" 0 "$rc"
t_eq "S3 and S5 landed: no OVERDUE and no XFAIL" "0 0" "$(count_in_run 'OVERDUE ') $(count_in_run '^XFAIL ')"
rc="$(suite_run "$(slice_file e2e-bad 'S0\nbogus\n')")"
t_eq "the suite fails on a malformed slice line" 1 "$rc"
if grep -q 'is not S<digits>' "$T/run.out"; then t_ok "the malformed line is reported by the suite"; else t_bad "the malformed line is reported by the suite: $(head -c 300 "$T/run.out")"; fi
rc="$(suite_run "$(slice_file e2e-dup 'S0\nS0\n')")"
t_eq "the suite fails on a duplicate slice line" 1 "$rc"
rc="$(suite_run "$T/absent-slice-file")"
t_eq "the suite fails on a missing slice file" 1 "$rc"

matrix_rc() (
  KF_REPO="$T/matrix"
  mkdir -p "$KF_REPO/scripts/ci"
  printf 'cat plan\n' > "$KF_REPO/scripts/ci/run-shell-tests.sh"
  printf '[RUN ] %s\n' "${KF_G2_SUITES[@]}" > "$KF_REPO/plan"
  : > "$KF_REPO/scripts/ci/suite-tiers.tsv"
  [ "${3:-}" != quarantine ] || printf '%s\tquarantine\tfixture\n' "${KF_G2_SUITES[0]}" > "$KF_REPO/scripts/ci/suite-tiers.tsv"
  [ "${3:-}" != no-tiers ] || rm "$KF_REPO/scripts/ci/suite-tiers.tsv"
  if [ "$1" = full ]; then
    bash "$XF_HERE/../ci/impacted-selection.sh" "" > "$T/manifest" || exit 1
  else
    printf "mode %s\n" "$1" > "$T/manifest"
  fi
  case "$2" in
    selected) printf 'suite %s\n' "${KF_G2_SUITES[@]}" >> "$T/manifest" ;;
    partial) printf 'suite %s\n' "${KF_G2_SUITES[@]:1}" >> "$T/manifest" ;;
    skipped) printf '[RUN ] %s\n' "${KF_G2_SUITES[@]:1}" > "$KF_REPO/plan" ;;
    trust | trust-local | env-pr)
      [ "$2" = env-pr ] || printf 'tier pr\nsuite %s\n' "${KF_G2_SUITES[0]}" >> "$T/manifest"
      [ "$2" != env-pr ] || export SUITE_TIER_MODE=pr
      [ "$2" = trust ] || printf 'if printenv SUITE_TIER_MODE | grep -qx pr; then sed 2d plan; else cat plan; fi\n' > "$KF_REPO/scripts/ci/run-shell-tests.sh" ;;
  esac
  printf 'shard 8/20\nran 0 %s\n' "${KF_G2_SUITES[0]}" >> "$T/manifest"
  if out="$(kf_matrix_uncovered_group2 "$T/manifest")"; then printf '%s\n' "$out" > "$T/uncovered"; printf '%s' "$out" | grep -c .; else echo unusable; fi
)
t_eq "full matrix covers the floor" 0 "$(matrix_rc full all)"
t_eq "matrix selection covers the floor even when this shard runs only one member" 0 "$(matrix_rc impacted selected)"
t_eq "one unselected suite is the one left to run" 1 "$(matrix_rc impacted partial)"
t_eq "one filtered suite is the one left to run" 1 "$(matrix_rc full skipped)"
t_eq "a trust-path change: the matrix runs every pull request suite, so none is left" 0 "$(matrix_rc impacted trust)"
t_eq "a trust-path change: a suite the pull request tier leaves out is the one left to run" 1 "$(matrix_rc impacted trust-local)"
t_eq "a trust-path change: the one left to run is the suite left out" "${KF_G2_SUITES[1]}" "$(cat "$T/uncovered")"
t_eq "a full manifest under CI's pull request tier: the suite that tier leaves out is the one left to run" 1 "$(matrix_rc full env-pr)"
t_eq "invalid selection cannot stand in for the floor" unusable "$(matrix_rc unknown all)"
t_eq "full plan: a quarantined suite is not covered by the matrix" 1 "$(matrix_rc full all quarantine)"
t_eq "full plan: the one left to run is the quarantined suite" "${KF_G2_SUITES[0]}" "$(cat "$T/uncovered")"
t_eq "pull request plan: a quarantined suite is not covered by the matrix" 1 "$(matrix_rc impacted trust quarantine)"
t_eq "pull request plan: the one left to run is the quarantined suite" "${KF_G2_SUITES[0]}" "$(cat "$T/uncovered")"
t_eq "no tier list: the matrix cannot stand in for the floor" unusable "$(matrix_rc full all no-tiers)"

G2="$T/g2"
mkdir -p "$G2/scripts/ci" "$G2/.github/workflows"
printf 'cat plan\n' > "$G2/scripts/ci/run-shell-tests.sh"
printf '  lanes-and-trust-suites:\n' > "$G2/.github/workflows/ci.yml"
for s in "${KF_G2_SUITES[@]}"; do
  mkdir -p "$G2/$(dirname "$s")"
  printf 'echo %s >> "%s"\n' "$s" "$G2/ran" > "$G2/$s"
done
LAST="${KF_G2_SUITES[11]}"

g2_run() (
  KF_REPO="$G2"
  KF_T="$T/g2-scratch"
  KF_FAILED=0
  export KEEP_FLOOR_GROUP2=names KEEP_FLOOR_MANIFEST="$T/g2-manifest"
  : > "$G2/ran"
  [ -e "$G2/scripts/ci/suite-tiers.tsv" ] || : > "$G2/scripts/ci/suite-tiers.tsv"
  kf_group2 > "$T/g2.out"
  printf 'ran=%s failed=%s' "$(grep -c . "$G2/ran")" "$KF_FAILED"
)
g2_setup() {
  printf '[RUN ] %s\n' "${KF_G2_SUITES[@]}" > "$G2/plan"
  { echo 'mode impacted'; printf 'suite %s\n' "$@"; } > "$T/g2-manifest"
}
all_but_last=()
for s in "${KF_G2_SUITES[@]}"; do [ "$s" = "$LAST" ] || all_but_last+=("$s"); done

g2_setup "${all_but_last[@]}"
t_eq "17 of 18 in the manifest: exactly one suite runs" "ran=1 failed=0" "$(g2_run)"
t_eq "17 of 18: the one that runs is the missing one" "$LAST" "$(cat "$G2/ran")"
g2_setup "${KF_G2_SUITES[@]:2}"
t_eq "16 of 18 in the manifest: both missing suites run" "ran=2 failed=0" "$(g2_run)"
t_eq "16 of 18: the two that run are the missing ones" "$(printf '%s\n' "${KF_G2_SUITES[@]:0:2}" | sort)" "$(sort "$G2/ran")"
g2_setup "${KF_G2_SUITES[@]}"
t_eq "18 of 18 in the manifest: none runs" "ran=0 failed=0" "$(g2_run)"
printf '%s\tquarantine\tfixture\n' "$LAST" > "$G2/scripts/ci/suite-tiers.tsv"
t_eq "18 of 18, one of them quarantined: that one runs here" "ran=1 failed=0" "$(g2_run)"
printf 'exit 1\n' > "$G2/$LAST"
t_eq "a quarantined suite that fails turns the test red" "ran=0 failed=1" "$(g2_run)"
printf 'echo %s >> "%s"\n' "$LAST" "$G2/ran" > "$G2/$LAST"
: > "$G2/scripts/ci/suite-tiers.tsv"
grep -v -F "[RUN ] $LAST" "$G2/plan" > "$G2/plan.cut" && mv "$G2/plan.cut" "$G2/plan"
t_eq "a suite the manifest names but the plan skips still runs here" "ran=1 failed=0" "$(g2_run)"
rm -f "$T/g2-manifest"
t_eq "a missing manifest: all 18 run" "ran=18 failed=0" "$(g2_run)"
mkdir "$T/g2-manifest"
t_eq "an unreadable manifest: all 18 run" "ran=18 failed=0" "$(g2_run)"
rmdir "$T/g2-manifest"
g2_setup "${all_but_last[@]}"
printf 'exit 1\n' > "$G2/$LAST"
t_eq "a missing suite that fails turns the test red" "ran=0 failed=1" "$(g2_run)"

# shellcheck source=scripts/lib/git-clean.sh
. "$XF_HERE/../lib/git-clean.sh"
printf 'echo %s >> "%s"\n' "$LAST" "$G2/ran" > "$G2/$LAST"
git_clean -C "$G2" init -q -b main
printf 'ran\n' > "$G2/.gitignore"
git_clean -C "$G2" add -A
git_clean -C "$G2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm base
G2_TREE="$(git_clean -C "$G2" rev-parse 'HEAD^{tree}')"

passed_list() {
  { printf 'run %s\ntree %s\n' "$1" "$2"; shift 2; printf 'suite %s\n' "$@"; } > "$T/keep-floor-passed.now"
}
passed_run() (
  unset KEEP_FLOOR_GROUP2 KEEP_FLOOR_MANIFEST KEEP_FLOOR_PASSED KEEP_FLOOR_PASSED_RUN
  KF_REPO="$G2"
  KF_T="$T/g2-scratch"
  KF_FAILED=0
  [ -z "$1" ] || export KEEP_FLOOR_PASSED="$1"
  [ -z "$2" ] || export KEEP_FLOOR_PASSED_RUN="$2"
  : > "$G2/ran"
  kf_group2 > "$T/g2.out"
  printf 'ran=%s failed=%s' "$(grep -c . "$G2/ran")" "$KF_FAILED"
)

passed_list now "$G2_TREE" "${KF_G2_SUITES[@]}"
t_eq "all 18 passed in this check: none runs again" "ran=0 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
if grep -qF 'group 2 all 18 named suites passed earlier in this check' "$T/g2.out"; then t_ok "the number of suites left out is said"; else t_bad "the number of suites left out is said: $(cat "$T/g2.out")"; fi
passed_list now "$G2_TREE" "${all_but_last[@]}"
t_eq "one that did not pass: exactly one runs" "ran=1 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
t_eq "the one that runs is the one that did not pass" "$LAST" "$(cat "$G2/ran")"
passed_list now "$G2_TREE" "${KF_G2_SUITES[@]}"
printf '%s\tquarantine\tfixture\n' "$LAST" > "$G2/scripts/ci/suite-tiers.tsv"
git_clean -C "$G2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qam quarantine
passed_list now "$(git_clean -C "$G2" rev-parse 'HEAD^{tree}')" "${KF_G2_SUITES[@]}"
t_eq "a passed suite in quarantine still runs" "ran=1 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
: > "$G2/scripts/ci/suite-tiers.tsv"
git_clean -C "$G2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qam restored
passed_list now "$G2_TREE" "${KF_G2_SUITES[@]}"
t_eq "no list: all 18 run" "ran=18 failed=0" "$(passed_run "" now)"
t_eq "a missing list: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.absent" now)"
t_eq "an unreadable list: all 18 run" "ran=18 failed=0" "$(passed_run "$T" now)"
cp "$T/keep-floor-passed.now" "$T/other-name"
t_eq "a list under another name: all 18 run" "ran=18 failed=0" "$(passed_run "$T/other-name" now)"
t_eq "a list from an earlier check: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" later)"
t_eq "a list with no run named by the caller: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" "")"
printf 'garbage' >> "$T/keep-floor-passed.now"
t_eq "a truncated list: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
printf '\n' >> "$T/keep-floor-passed.now"
t_eq "a broken list: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
passed_list now 0000000000000000000000000000000000000000 "${KF_G2_SUITES[@]}"
t_eq "a list of another tree: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"
passed_list now "$G2_TREE" "${KF_G2_SUITES[@]}"
printf '# changed\n' >> "$G2/$LAST"
t_eq "files that differ from the tree: all 18 run" "ran=18 failed=0" "$(passed_run "$T/keep-floor-passed.now" now)"

printf 'keep-floor-xfail: pass=%d fail=%d\n' "$XF_PASS" "$XF_FAIL"
[ "$XF_FAIL" -eq 0 ]
