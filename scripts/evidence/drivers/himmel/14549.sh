#!/usr/bin/env bash
# evidence: one run of the certificate check asks the judge route check once for the same signed paper, and the suite coverage answers a planted runner as written
# not-shown: the time saved on a real branch, and the count of program starts
# verify: fix
# mutate: scripts/lib/tests-github.sh::[ -z "$tests_github_routed" ] || printf '%s' "$key" > "$tests_github_routed" || true
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14549.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "== the route check"
export tests_github_routed="$w/from-the-caller"
# shellcheck source=scripts/lib/tests-github.sh
. "$tree/scripts/lib/tests-github.sh" || fail "cannot load the judge check"
[ -z "$tests_github_routed" ] || fail "a value from the caller's environment names the memory file"

verdict=0
go_check_verdict_route() { echo "$3 $4 $1" >> "$w/asked"; [ "$verdict" = 0 ] || echo "route refused"; return "$verdict"; }
asked() {
    local rc=0 said before after
    before=$(wc -l < "$w/asked")
    said=$(tests_github_route "$1" anchor "$2" "$3" checkout) || rc=$?
    after=$(wc -l < "$w/asked")
    echo "$rc $((after - before)) $said"
}
expect() {
    local have
    have=$(asked "$2" "$3" "$4")
    echo "   $1: code, checks, text: $have"
    [ "$have" = "$5" ] || fail "$1 answered '$have', not '$5'"
}
: > "$w/asked"
expect "nothing remembered outside the certificate check" paper one q "0 1 "
expect "nothing remembered outside the certificate check, again" paper one q "0 1 "
tests_github_routed="$w/routed"
verdict=2
expect "a refused paper" paper one q "2 1 route refused"
expect "a refused paper again" paper one q "2 1 route refused"
verdict=0
expect "an accepted paper" paper one q "0 1 "
expect "the same paper again" paper one q "0 0 "
expect "a changed paper" "paper changed" one q "0 1 "
expect "another version" "paper changed" two q "0 1 "
expect "another judge folder" "paper changed" two r "0 1 "

echo "== suite coverage on a planted runner"
mkdir -p "$w/repo/scripts/ci" "$w/repo/scripts/a" || fail "no planted tree"
runner="$w/repo/scripts/ci/run-shell-tests.sh"
cat > "$runner" <<'EOF' || fail "no planted runner"
SUITE_TIMEOUT=$(_suite_num SUITE_TIMEOUT "${SUITE_TIMEOUT:-300}" 1)
_suite_timeout_for() {
  case "${1#./}" in
    scripts/a/test-one.sh|scripts/a/test-t*.sh)
      printf '7' ;;
    scripts/a/test-two.sh)
      printf '8' ;;
    *)
      printf '%s' "$SUITE_TIMEOUT" ;;
  esac
}
SKIP_LIST="
  scripts/a/test-skipped.sh # kept off
# a comment line
   test-tail.sh # by its name
"
SUITE_TIER_DEFAULT="
  scripts/a/test-two.sh extended
"
EOF
for s in one two three skipped tail; do : > "$w/repo/scripts/a/test-$s.sh"; done
: > "$w/repo/scripts/ci/suite-tiers.tsv"
have=$(bash "$tree/scripts/handover/suite-coverage.sh" --runner "$runner" --root "$w/repo" \
    scripts/a/test-one.sh scripts/a/test-two.sh scripts/a/test-three.sh scripts/a/test-skipped.sh scripts/a/test-tail.sh) || fail "the coverage script failed"
want='scripts/a/test-one.sh: runs in PR CI (cap 7s)
scripts/a/test-two.sh: runs in PR CI (extended tier, cap 7s)
scripts/a/test-three.sh: runs in PR CI (cap 7s)
scripts/a/test-skipped.sh: not run in CI (SKIP_LIST) — uncovered; never write "CI verifies" for it — kept off
scripts/a/test-tail.sh: not run in CI (SKIP_LIST) — uncovered; never write "CI verifies" for it — by its name'
printf '%s\n' "$have"
[ "$have" = "$want" ] || fail "the coverage answers differ"
echo "EVIDENCE-CLAIM holds"
