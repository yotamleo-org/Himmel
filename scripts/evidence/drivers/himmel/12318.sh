#!/usr/bin/env bash
# evidence: when a caller's pre-merge hook refuses, gh_forge_pr_merge returns 10 and issues no gh pr merge call; without a hook the merge still runs (https://cli.github.com/manual/gh_pr_merge)
# not-shown: the interaction gate itself, the pr-merge and sweep callers, a live GitHub merge, and a mutant of the hook's refusal; only the forge seam is driven, with a stub gh
# verify: feature
# mutate: scripts/lib/forge-github.sh::out=$(_gh pr merge "$number" --squash --delete-branch
set -u
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

lib="$PWD/scripts/lib/forge-github.sh"
[ -f "$lib" ] || fail "scripts/lib/forge-github.sh is absent"

scratch=$(mktemp -d "${TMPDIR:?}/ev12318.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$scratch"' EXIT
log="$scratch/gh.log"
: > "$log"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 0\n' "$log" > "$scratch/gh"
chmod +x "$scratch/gh"

export GH_CMD="$scratch/gh" CR_APP=0
# shellcheck disable=SC1090
. "$lib"

head=0123456789abcdef0123456789abcdef01234567

rc=0
gh_forge_pr_merge 42 "$head" > /dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] || fail "a merge with no hook failed (exit $rc)"
[ "$(grep -c 'pr merge' "$log")" = 1 ] || fail "a merge with no hook did not issue one gh pr merge"

: > "$log"
forge_pre_merge_attempt() { return 1; }
rc=0
gh_forge_pr_merge 42 "$head" > /dev/null 2>&1 || rc=$?
[ "$rc" = 10 ] || fail "a refusing pre-merge hook returned $rc, not 10"
[ "$(grep -c 'pr merge' "$log")" = 0 ] || fail "gh pr merge ran after the pre-merge hook refused"

echo "EVIDENCE-CLAIM holds"
