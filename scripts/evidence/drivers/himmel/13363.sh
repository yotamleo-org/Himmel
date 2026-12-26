#!/usr/bin/env bash
# evidence: a change that moves the line a numbered mutation target selects fails the target check, which names the driver and the line's new place, while lines added below it pass.
# verify: fix
# mutate: scripts/evidence/test-mutate-targets.sh::[[ -z $base ]] || while IFS= read -r value; do drift_check
# not-shown: the CI checkout itself (https://github.com/actions/checkout) and the drivers rewritten to the text form, whose lines are compared in the pull request body
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
check="$PWD/scripts/evidence/test-mutate-targets.sh"
[ -f "$check" ] || fail "no target check at this ref"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
g() { HOME="$w" XDG_CONFIG_HOME="$w" GIT_CONFIG_NOSYSTEM=1 git -C "$w/repo" -c user.name=Fixture -c user.email=fixture "$@"; }
mkdir -p "$w/repo/scripts/evidence/drivers/x" || exit 2
printf '#!/usr/bin/env bash\n# evidence: x\n# verify: fix\n# mutate: src.sh:2\n' > "$w/repo/scripts/evidence/drivers/x/1.sh"
printf 'a=1\necho target\n' > "$w/repo/src.sh"
g init -q && g add -A && g commit -q -m base && g update-ref refs/remotes/origin/main HEAD || exit 2
seven="$(printf 'x%s=1\n' 1 2 3 4 5 6 7)"

echo "seven lines added above the named line"
printf '%s\n' "$seven" 'a=1' 'echo target' > "$w/repo/src.sh"
out="$(MUTATE_TARGETS_ROOT="$w/repo" bash "$check" 2>&1)"
rc=$?
printf '%s\n' "$out" | sed 's/^/   /'
[ "$rc" -ne 0 ] || fail "the moved line passed"
grep -qF 'FAIL scripts/evidence/drivers/x/1.sh -> src.sh:2 (drifted: was "echo target", now at line 9)' <<<"$out" || fail "the driver and the new line are not named"

echo "control: seven lines added below the named line"
printf '%s\n' 'a=1' 'echo target' "$seven" > "$w/repo/src.sh"
out="$(MUTATE_TARGETS_ROOT="$w/repo" bash "$check" 2>&1)" || { printf '%s\n' "$out"; fail "lines added below failed the check"; }
printf '%s\n' "$out" | sed 's/^/   /'

echo "EVIDENCE-CLAIM holds"
