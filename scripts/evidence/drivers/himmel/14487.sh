#!/usr/bin/env bash
# evidence: A merge that broke main can be taken back: the reversal of that one merge is proven from Git, also after a later merge, and a head that holds one thing more is refused.
# verify: feature
# mutate: scripts/handover/take-back.sh::[ "$got" = "$want" ] || refused not-exact
# not-shown: GitHub opening the reversal (https://docs.github.com/en/graphql/reference/mutations#revertpullrequest), the signed approval and the merge; GitHub's answers are a stand-in here.
# each A && B || fail below fails when either step fails, and the stand-in's $ is meant to stay literal
# shellcheck disable=SC2015,SC2016
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

prover="$PWD/scripts/handover/take-back.sh"
[ -f "$prover" ] || fail "no way to take a merge back at this ref"

mkdir -p "$w/bin" "$w/home" || fail "no scratch folders"
export HOME="$w/home"
export GIT_CONFIG_NOSYSTEM="1"
export GH_READ_ENV_ROOT="$w/home" GH_READ_QUIET=1
export GIT_AUTHOR_NAME="t" GIT_COMMITTER_NAME="t"
export GIT_AUTHOR_EMAIL="t" GIT_COMMITTER_EMAIL="t"
r="$w/repo"
git init -q --bare -b main "$w/origin.git" && git init -q -b main "$r" || fail "no repository"
g() { git -C "$r" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
put() { printf '%s\n' "$2" > "$r/$1" && g add -A && g commit -qm "$3"; }
g remote add origin "$w/origin.git" || fail "no origin"
mkdir -p "$r/scripts/ci" || fail "no folders"
printf '%s\n' '^scripts/ci/' > "$r/scripts/ci/ci-trust-paths.txt"
put app.txt works base || fail "no base commit"
put app.txt broken 'the change that breaks main' || fail "no broken merge"
merge="$(g rev-parse HEAD)"
put other.txt later 'a later merge' || fail "no later merge"

g checkout -qb rev && g revert --no-edit "$merge" > /dev/null || fail "no reversal"
exact="$(g rev-parse HEAD)"
put extra.txt more 'one thing more' || fail "no extra commit"
more="$(g rev-parse HEAD)"
g checkout -q main && g push -q origin main rev || fail "no push"

printf '#!/usr/bin/env bash\ncase "$1 $2" in\n "pr view") printf "ID\\tMERGED\\tmain\\t%s\\n" ;;\n "api "*) ;;\n *) exit 91 ;;\nesac\n' "$merge" > "$w/bin/gh"
chmod +x "$w/bin/gh" || fail "no stand-in"
ask() { PATH="$w/bin:$PATH" TAKE_BACK_DIR="$r" bash "$prover" prove 12 "$1" 2>&1; }

echo "1. the reversal of the broken merge, with a later merge on main"
got="$(ask "$exact")"
printf '%s\n' "${got%% *}"
[ "$got" = "ok $merge" ] || fail "the exact reversal is not proven: $got"

echo "2. the same reversal with one file more"
got="$(ask "$more")"
printf '%s\n' "${got%%:*}"
case "$got" in 'REFUSED not-exact:'*) ;; *) fail "a head that holds more is not refused: $got" ;; esac

echo "EVIDENCE-CLAIM holds"
